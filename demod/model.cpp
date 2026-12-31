// SPDX-License-Identifier: CERN-OHL-W-2.0
// DVB-S2 / S2X demodulator for QPSK, 8PSK, 16APSK and 32APSK, integers only: the exact model of the VHDL in rtl/.
//   model IN OUT [key=value ..]     IN: 16-bit I/Q pairs, 2 samples per symbol.  OUT.llr, OUT.frames; dump=1: also what goes between the blocks
// Chain: carrier NCO -> matched filter and resampler -> level control -> symbol timing -> frame search -> header decoder -> pilots -> phase -> soft bits
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <cmath>
#include <string>
#include <vector>
#include <map>
#include <algorithm>
#include "tables.h"            // written by gen_tables.py: RRC[32][25], ATAN[], PLS modes
typedef int64_t i64; typedef int32_t i32;
struct C { i64 re, im; };
static std::map<std::string, double> opt; static double par(const char* k, double d) { auto i = opt.find(k); return i == opt.end() ? d : i->second; }
static i64 clampi(i64 x, i64 m) { return x > m ? m : x < -m - 1 ? -m - 1 : x; }
static i64 rsh(i64 x, int s) { return (x + (1ll << (s - 1))) >> s; }        // rounding shift

// ---------------------------------------------------------------- CORDIC
// rotate by ang / 65536 of a turn; gain 1.16443; 2 extra bits inside
static C rot(C a, i64 ang) {
    ang &= 0xFFFF; int q = ((ang + 0x2000) >> 14) & 3; i64 z = (int16_t)(uint16_t)(ang - (q << 14)); z *= 4; i64 x, y;
    switch (q) { case 0: x = a.re; y = a.im; break; case 1: x = -a.im; y = a.re; break; case 2: x = -a.re; y = -a.im; break; default: x = a.im; y = -a.re; }
    x *= 4; y *= 4;
    for (int i = 1; i <= NROT; i++) { i64 dx = y >> i, dy = x >> i; if (z >= 0) { x -= dx; y += dy; z -= ATAN[i]; } else { x += dx; y -= dy; z += ATAN[i]; } }
    return { rsh(x, 2), rsh(y, 2) };
}
// angle of a vector, 65536 = one turn; the vector is first shifted up to 17 bits
static i64 angle(C a) {
    i64 x = llabs(a.re), y = llabs(a.im), m = std::max(x, y); if (m == 0) return 0; while (m >= (1 << 17)) { x >>= 1; y >>= 1; m >>= 1; } while (m < (1 << 16)) { x *= 2; y *= 2; m *= 2; }
    i64 z = a.re < 0 ? 1 << 17 : 0; if ((a.re < 0) != (a.im < 0)) y = -y;          // z: 2^18 = one turn
    for (int i = 0; i <= NVEC; i++) { i64 dx = y >> i, dy = x >> i; if (y >= 0) { x += dx; y -= dy; z += ATAN[i]; } else { x -= dx; y += dy; z -= ATAN[i]; } }
    return ((z + 2) >> 2) & 0xFFFF;
}
static i64 wrap16(i64 a) { return (int16_t)(uint16_t)(a & 0xFFFF); }

// ---------------------------------------------------------------- front end: samples in, symbols out
struct Front {
    uint32_t ph = 0; i32 fcw = 0;                              // NCO, 2^32 = one turn per sample
    C dl[TAPS] = {}; i64 nxt = 0, tint = 0; bool mid = true;     // resampler: time to the next output in 2^-24 samples; timing integrator
    i64 gacc = 1 << 27; C ym{0, 0}, yk1{0, 0}; i64 corr1 = 0;
    int k2 = 12; i64 lasterr = 0; bool leak = false;           // leak: not locked yet, so a fast loop that forgets; once locked a slow and well damped one (steep edges give the timing detector little to go by)
    i32 nextf = 0; int wait = -1;                              // a frequency on its way: samples until it is used
    template <class F> void sample(C x, F out) {
        if (wait >= 0 && wait-- == 0) fcw = nextf;
        C r = rot(x, ph >> 16); ph += (uint32_t)fcw; for (int i = TAPS - 1; i; i--) dl[i] = dl[i - 1]; dl[0] = r;
        nxt -= 1 << 24;
        while (nxt < 0) {
            int p = ((nxt + (1 << 24)) >> 19) & 31; i64 ar = 0, ai = 0; for (int i = 0; i < TAPS; i++) { ar += dl[i].re * RRC[p][i]; ai += dl[i].im * RRC[p][i]; }
            i64 g = gacc >> 12; C y = { clampi(rsh(clampi(rsh(ar, 11), 131071) * g, 15), 2047), clampi(rsh(clampi(rsh(ai, 11), 131071) * g, 15), 2047) };
            nxt += (1 << 24) + (tint >> k2) - corr1; corr1 = 0;                         // the correction from the symbol before takes effect here
            if (mid) ym = y;
            else {
                i64 e = (y.re - yk1.re) * ym.re + (y.im - yk1.im) * ym.im; e = clampi(e, (1 << 20) - 1); corr1 = leak ? e : e >> 2; i64 tn = tint - (leak ? e + (tint >> 12) : e >> 3); tint = std::max<i64>(-(1 << 24), std::min<i64>(1 << 24, tn)); yk1 = y; lasterr = e;
                i64 pw = y.re * y.re + y.im * y.im, er = (1 << 18) - std::min<i64>(pw, 1 << 20); gacc += (g * (er >> 4)) >> 12; gacc = std::max<i64>(1 << 17, std::min<i64>((1 << 29) - 1, gacc));
                out(y);
            }
            mid = !mid;
        }
    }
};

// ---------------------------------------------------------------- frame search: products of neighbouring symbols, so the frequency does not matter
static const uint32_t SOF = 0x18D2E82; static const uint64_t SCR = 0x719D83C953422DFAull;
static int sofb(int k) { return SOF >> (25 - k) & 1; } static int scrb(int k) { return SCR >> (63 - k) & 1; }
struct Sync {
    C d[90] = {}; i64 p[90] = {}; C last{0, 0}; i64 ps = 0; int n = 0;
    i64 mag = 0, thr = 0;
    void symbol(C r) {                                         // r: 9 bits
        C q = { (r.re * last.re + r.im * last.im + 16) >> 5, (r.im * last.re - r.re * last.im + 16) >> 5 }; last = r;
        memmove(d, d + 1, sizeof(C) * 89); d[89] = q; ps -= p[0]; memmove(p, p + 1, 8 * 89); p[89] = (r.re * r.re + r.im * r.im + 16) >> 5; ps += p[89];
        i64 ar = 0, ai = 0, br = 0, bi = 0;
        for (int k = 1; k < 26; k++) { int s = sofb(k) ^ sofb(k - 1) ^ !(k & 1); ar += s ? -d[k].re : d[k].re; ai += s ? -d[k].im : d[k].im; }
        for (int m = 0; m < 32; m++) { int k = 27 + 2 * m; int s = scrb(2 * m) ^ scrb(2 * m + 1); br += s ? -d[k].re : d[k].re; bi += s ? -d[k].im : d[k].im; }
        auto M = [](i64 a, i64 b) { a = llabs(a); b = llabs(b); i64 x = std::max(a, b), y = std::min(a, b); return std::max(x, ((7 * x) >> 3) + (y >> 1)); };
        mag = std::max(M(ar + br, ai + bi), M(ar - br, ai - bi));
    }
    bool over(int tq) { thr = (ps * tq) >> 8; return mag > thr; }      // tq = threshold * 256 / 90
};

// ---------------------------------------------------------------- header decoder
static const uint32_t G7[7] = { 0x90AC2DDD, 0x55555555, 0x33333333, 0x0F0F0F0F, 0x00FF00FF, 0x0000FFFF, 0xFFFFFFFF };
static int plsbit(int code, int k) { uint32_t t = 0; for (int i = 0; i < 7; i++) if (code >> (7 - i) & 1) t ^= G7[i]; int b = t >> (31 - k / 2) & 1; return b ^ (k & 1 & code) ^ scrb(k); }
static int hdrbit(int code, int k) { return k < 26 ? sofb(k) : plsbit(code, k - 26); }
struct Hdr { int pls; int bin; i64 m2, pw; C s1, s3, z; i64 ang; };
static C derot(C r, int k, i64 f20) { i64 a = -((2 * k - 89) * f20 >> 1); C v = rot({ r.re * 4, r.im * 4 }, (a >> 4) & 0xFFFF); return k & 1 ? C{ v.im, -v.re } : v; }      // frequency off, then pi/2-BPSK to BPSK (times -j for odd k)
// f20: frequency of bin b is (2 b + 1) / 2 * step, 2^20 = one turn per symbol
static const int BINSTEP = 3146;
static FILE* fh = nullptr;
static Hdr header(const C* r, bool search) {
    Hdr h; h.m2 = -1; h.pw = 0; for (int k = 0; k < 90; k++) h.pw += r[k].re * r[k].re + r[k].im * r[k].im;
    int n = search ? 18 : 1; i64 bf = 0;
    for (int b = 0; b < n; b++) {
        i64 f = search ? (2 * (b - 9) + 1) * BINSTEP / 2 : 0; C v[90]; C zs{0, 0}; for (int k = 0; k < 90; k++) { v[k] = derot(r[k], k, f); if (k < 26) { if (sofb(k)) { zs.re -= v[k].re; zs.im -= v[k].im; } else { zs.re += v[k].re; zs.im += v[k].im; } } }
        for (int b7 = 0; b7 < 2; b7++) for (int s2x = 0; s2x < 2; s2x++) {
            C u[32]; for (int m = 0; m < 32; m++) {
                C a = v[26 + 2 * m], c = v[27 + 2 * m]; int sa = scrb(2 * m), sc = scrb(2 * m + 1) ^ b7; if (s2x) { sa ^= G7[0] >> (31 - m) & 1; sc ^= G7[0] >> (31 - m) & 1; }
                C w = { (sa ? -a.re : a.re) + (sc ? -c.re : c.re), (sa ? -a.im : a.im) + (sc ? -c.im : c.im) }; u[m] = s2x ? C{ w.im, -w.re } : w; }      // S2X: the PLS part is turned by +90 degrees
            for (int l = 1; l < 32; l *= 2) for (int i = 0; i < 32; i++) if (!(i & l)) { C a = u[i], c = u[i + l]; u[i] = { a.re + c.re, a.im + c.im }; u[i + l] = { a.re - c.re, a.im - c.im }; }
            for (int k = 0; k < 32; k++) for (int s = 0; s < 2; s++) {
                i64 x = clampi(zs.re + (s ? -u[k].re : u[k].re), 131071), y = clampi(zs.im + (s ? -u[k].im : u[k].im), 131071), m2 = x * x + y * y;
                if (m2 > h.m2) { h.m2 = m2; h.bin = b; bf = f; int c = 0; for (int i = 0; i < 5; i++) c |= (k >> i & 1) << (6 - i); h.pls = s2x << 7 | c | s << 1 | b7; }
            }
        }
    }
    C s[3] = {}; for (int k = 0; k < 90; k++) { C v = derot(r[k], k, bf); if (k >= 26 && h.pls >> 7) v = { v.im, -v.re }; if (hdrbit(h.pls, k)) v = { -v.re, -v.im }; s[k / 30].re += v.re; s[k / 30].im += v.im; }
    h.s1 = s[0]; h.s3 = s[2]; h.z = { s[0].re + s[1].re + s[2].re, s[0].im + s[1].im + s[2].im }; h.ang = angle(h.z);
    if (fh) { fprintf(fh, "%d", search); for (int k = 0; k < 90; k++) fprintf(fh, " %ld %ld", (long)r[k].re, (long)r[k].im); fprintf(fh, " %d %d %ld %ld %ld %ld %ld %ld %ld %ld\n", h.pls, h.bin, (long)h.m2, (long)h.pw, (long)h.s1.re, (long)h.s1.im, (long)h.s3.re, (long)h.s3.im, (long)h.z.re, (long)h.z.im); }
    return h;
}

// ---------------------------------------------------------------- scrambling sequence of the physical layer (code number 0)
struct Gold { uint32_t x, y; Gold() { reset(); } void reset() { x = 1; y = 0x3FFFF; } static int par(uint32_t v) { return __builtin_parity(v); }
    int next() { int a = (x ^ y) & 1, b = par(x & 0x8050) ^ par(y & 0xFF60); int fx = par(x & 0x81), fy = par(y & 0x4A1); x = x >> 1 | fx << 17; y = y >> 1 | fy << 17; return b << 1 | a; } };
static i64 neg9(i64 v) { return v == -256 ? 255 : -v; }
static C unscramble(C r, int n) { switch (n) { case 0: return r; case 1: return { r.im, neg9(r.re) }; case 2: return { neg9(r.re), neg9(r.im) }; default: return { neg9(r.im), r.re }; } }

// ---------------------------------------------------------------- soft bits
static i64 sat6(i64 x) { return x > 31 ? 31 : x < -31 ? -31 : x; }
// Bit-by-bit restoring integer square root: round(sqrt(x)) for x < 2^(2*W).  W=13: 13 clocks, zero multipliers.
static i64 isqrt_bits(i64 x, int W) {
    i64 q = 0, rem = 0;                                         // q: W-bit unsigned, rem: (W+2)-bit unsigned
    for (int i = W - 1; i >= 0; i--) {
        rem = (rem << 2) | ((x >> (2 * i)) & 3);
        i64 trial = (q << 2) | 1;                               // (W+2)-bit unsigned
        if (rem >= trial) { rem -= trial; q = (q << 1) | 1; } else q <<= 1;
    }
    if (rem > q && q < (1ll << W) - 1) q++;
    return q;
}
static void demap(C y, const Mode& md, i64 kq, const i64* E_ring, i64* q) {     // y: 13 bits, already turned (8PSK: by another -22.5 degrees); kq: steps * 2^14
    auto S = [&](i64 v) { return sat6(rsh(v * kq, 14)); };
    if (md.bps == 2) { q[0] = S(y.re); q[1] = S(y.im); return; }
    if (md.bps == 3) {
        i64 u = llabs(y.re), v = llabs(y.im); i64 b0 = (392 * (u - v)) >> 10, b1, b2;
        b1 = u < v ? (554 * u) >> 10 : (946 * u - 392 * v) >> 10; b2 = v < u ? (554 * v) >> 10 : (946 * v - 392 * u) >> 10;
        q[0] = S(b0); q[1] = S(y.re < 0 ? -b1 : b1); q[2] = S(y.im < 0 ? -b2 : b2); return;
    }
    // Exact 2D max-log over antipodal pairs: M(i) = rsh(y.re*cx + y.im*cy - E_ring[r], 9), M(i^mask) = rsh(-p - E_ring[r], 9)
    i64 m0[5], m1[5]; for (int b = 0; b < md.bps; b++) m0[b] = m1[b] = -16384;     // 15-bit signed
    int np = 1 << (md.bps - 1);                                 // 8 pairs for 16APSK, 16 pairs for 32APSK
    for (int k = 0; k < np; k++) {
        const ApskPair& P = APSK_P[md.ring][k];
        i64 p = y.re * P.cx + y.im * P.cy;                      // 23-bit signed (13b * 10b + 13b * 10b)
        i64 er = E_ring[P.ring];                                // 20-bit unsigned (9b * 11b)
        i64 M0 = rsh(p - er, 9), M1 = rsh(-p - er, 9);          // 15-bit signed (from 24-bit signed)
        for (int b = 0; b < md.bps; b++) {
            int sh = md.bps - 1 - b;
            if ((P.i0 >> sh) & 1) { if (M0 > m1[b]) m1[b] = M0; } else { if (M0 > m0[b]) m0[b] = M0; }
            if ((P.i1 >> sh) & 1) { if (M1 > m1[b]) m1[b] = M1; } else { if (M1 > m0[b]) m0[b] = M1; }
        }
    }
    for (int b = 0; b < md.bps; b++) q[b] = S(clampi(m0[b] - m1[b], 8191));        // diff: 14-bit signed -> 31-bit product -> 6-bit LLR
}

// ---------------------------------------------------------------- everything behind the symbols
struct Tracker {
    FILE *fl, *ff, *fd = nullptr, *fy = nullptr; Front* fe; Sync sy; C ring[2048]; i64 n = 0;                    // symbols so far
    enum { SEARCH, VERIFY, LOCKED } st = SEARCH; i64 h0 = 0; int miss = 0; i64 frames = 0, triggers = 0, accepted = 0, locks = 0;
    Mode md{}, cur{}; Gold g; int pos = 0;                                          // position in the frame being received
    // pilots
    C ps[3]; i64 pp = 0; C ph13{0, 0}, pp13{0, 0}; int seen = 0;                    // products of thirds: header, pilots
    i64 lastang = 0, lastang0 = 0, lastpos2 = 0, slope = 0; C cp{0, 0}, zl{0, 0};  i64 SM = 0, RS = 0, nk = 0; i64 segstart = 0; Gold gr; i64 kq = 0; bool haveK = false; std::vector<int8_t> out;
    // APSK payload amplitude & scale: pd (32u), nd (15u), p_pay (22u Q4), amp (11u), kq_pay (16u), E_ring[3] (20u)
    i64 pd = 0, nd = 0, p_pay = 0, amp = 0, kq_pay = 0, E_ring[3] = { 0, 0, 0 }; bool haveP = false; int pay_pls = -1;
    int fineage = 0; bool good = false, loud = false; i64 pw1 = 0; const int ND = 64, JD = ND + (int)par("jd", 45 + (TAPS + 1) / 4);     // a new frequency is used from symbol ND after a header on: that is JD symbols after the middle of the header, with the delay of the front end
    int TU = (int)par("tu", 57), TC = (int)par("tc", 434), TL = (int)par("tl", 260), TJ = (int)par("tj", 608), DEAF = (int)par("deaf", 0), LATE = (int)par("late", 0), LAG = (int)par("lag", 0), SHOW = (int)par("show", 0);      // deaf: symbols after a possible header in which the header decoder is busy (5361 clocks); late: samples more that still get the old frequency; lag: the same for the corrections in every frame, 1 at 42 clocks per symbol, 0 at 84; show=1: the numbers of every header, as the chip reports them
    bool h_busy = false, pend = false, v_busy = false, bg_allow = false, f_leak = true, lset = false, lval = false, fset = false; i64 h_done_n = 0, h_hstart = 0, pend_hstart = 0, pend_mag = 0, v_done_n = 0, f_due = 0, f_df = 0; int leak_opt = -1; Hdr h_res{};
    i32 fw = 0; bool openloop = false;
    i64 jump = 0; bool fresh = false;                                                // last change; no phase to go by at the beginning of this frame
    void nco(i64 df32, bool now = false) { jump = df32; fw = (i32)(fw - df32); if (now && !openloop) { fe->nextf = fw; fe->wait = LATE; if (!LATE) fe->fcw = fw; } }        // df32: 2^32 = one turn per SAMPLE
    void level(C z, i64 p, bool hdr) {                                              // amplitude and noise from a known block: z = sum of its symbols (header: times 1.16443), p = sum |r|^2
        i64 m2 = z.re * z.re + z.im * z.im, rs = p - (hdr ? (std::min<i64>(m2 >> 9, 131071) * 34371) >> 13 : (std::min<i64>(m2 >> 6, 131071) * 116508) >> 16); if (rs < 1) rs = 1;     // 2^22 / (90 * 1.16443^2), 2^22 / 36
        i64 a = llabs(z.re), b = llabs(z.im), x = std::max(a, b), y = std::min(a, b), m = std::max(x, ((7 * x) >> 3) + (y >> 1)); SM += hdr ? (m * 879) >> 10 : m; RS += rs; nk += (hdr ? 90 : 36) << 4; }
    void setk() { i64 num = SM * 14625; kq = RS ? std::min<i64>(65535, num / RS) : 65535; haveK = true; }      // steps * 2^14 for the turned symbol, see docs/receiver.md
    void setpay() {                                                                 // APSK payload amplitude Ay (11u) and scale kq_pay (16u), computed once per frame
        if (md.bps < 4 || md.ring < 0 || !haveP) return;
        i64 rsc = std::min<i64>(RS, (1ll << 28) - 1);                               // 28-bit unsigned -> (rsc << 8) fits in 36-bit divider
        i64 n0_q4 = nk ? std::max<i64>(1, (rsc << 8) / nk) : 1;                     // 22-bit unsigned (Q4 noise power per symbol in r^2 units)
        i64 es_q4 = p_pay > n0_q4 + 16 ? p_pay - n0_q4 : 16;                        // 22-bit unsigned (Q4 signal power)
        i64 es_q8 = std::min<i64>(es_q4 << 4, (1ll << 26) - 1);                     // 26-bit unsigned
        i64 ar_q4 = isqrt_bits(es_q8, 13);                                          // 13-bit unsigned (Q4 payload amplitude on 9-bit r grid)
        amp = std::min<i64>(2047, (ar_q4 * 2385 + 2048) >> 12);                     // 11-bit unsigned (8 * 1.16443534 / 16 = 0.582218 ≈ 2385 / 4096)
        kq_pay = std::min<i64>(65535, (ar_q4 * 14928) / n0_q4);                     // 16-bit unsigned (3 * 2^14 * sqrt(2) / (4 * 1.16443534) = 14928.4)
        for (int r = 0; r < 3; r++) E_ring[r] = APSK_E[md.ring][r] * amp;           // 20-bit unsigned (computed in dvb_soft at EMPTY)
    }
    void segment(i64 first, int count, int posfirst, i64 phi, i64 dphi, int D, i64 lead2) {   // data symbols first .. first+count-1; phi: phase at the known block before; dphi over D symbols; lead2: 2 * distance from there to the first
        i64 sl = D ? (dphi < 0 ? -((-dphi << 16) / D) : (dphi << 16) / D) : slope; slope = sl; i64 a = (phi << 16) + (sl * lead2 >> 1); int extra = md.bps == 3 ? 4096 : 0; (void)posfirst;     // sl: 2^32 = one turn per symbol
        i64 ks = std::min<i64>(65535, rsh((md.bps >= 4 ? kq_pay : kq) * md.scale, 6));                  // the scale that suits the code
        for (int i = 0; i < count; i++) {
            C r = unscramble(ring[(first + i) & 2047], gr.next()); i64 an = ((a + 32768) >> 16); C y = rot({ r.re * 8, r.im * 8 }, (8192 - an - extra) & 0xFFFF); a += sl;
            i64 q[5]; demap(y, md, ks, E_ring, q); for (int b = 0; b < md.bps; b++) out.push_back((int8_t)q[b]);
            if (fd) fprintf(fd, "%ld %ld %ld\n", (long)y.re, (long)y.im, (long)(first + i));
        }
    }
    void known(i64 ang, i64 pos2, i64 firstdata, int count) {      // a known block with its middle at pos2 / 2 has been seen: the data before it can go out
        i64 dl = wrap16(ang - lastang); int D = (int)((pos2 - lastpos2) / 2); if (count) segment(firstdata, count, 0, lastang, dl, D, 2 * (firstdata - h0) - lastpos2); lastang = ang; lastpos2 = pos2; }
    // Frequency, once per frame.  a: phase step from pilot block to pilot block, very exact but only up to whole turns.  How many turns: from the coarse frequency (first against last third of the known blocks)
    // and from the last run of data, which has another length than the others: a wrong number of turns gives a wrong phase at the next header.
    void frequency(const Hdr& h, bool ok, int left) {
        if (!ok || md.pilots < 2) { if (!ok) { ph13 = pp13 = { 0, 0 }; seen = 0; } return; }
        i64 a = wrap16(angle(cp)), rho = ((left + 63) * 45466) >> 10; seen++;                     // rho: turns of the last run per step, 65536 = one turn; 45466 / 1024 = 65536 / 1476
        static const int WIN[4] = { 1, 4, 8, 16 }, SHIFT[4] = { 0, 2, 3, 4 }; if (seen < WIN[fineage]) { nco((a * 45466) >> 12); return; }      // half of what is left
        i64 aH = wrap16(angle(ph13)), aP = wrap16(angle(pp13)); int w = fineage ? (md.pilots >= 20 ? 599 : md.pilots >= 12 ? 484 : md.pilots >= 4 ? 248 : 165) : md.pilots >= 20 ? 423 : md.pilots >= 12 ? 317 : md.pilots >= 4 ? 141 : 90;     // weight of the pilots / 1024; the first time there are two headers
        i64 fc = (aH * (1024 - w) * 1092 + aP * w * 2731) >> 10, fa = (a * 45466) >> 10;           // 2^32 = one turn per symbol;  1/60 = 1092/65536, 1/24 = 2731/65536
        i64 e = wrap16(wrap16(h.ang - lastang0) - ((a * rho) >> 16)), kc = clampi(((fc - fa) * 1476) >> 24, 2047), best = 1ll << 40; int bk = 0;      // kc: steps, 256 = one
        for (int k = -4; k <= 4; k++) { i64 ek = wrap16(e - k * rho) >> 4, d = kc - 256 * k, c = ((ek * ek << 1) >> SHIFT[fineage]) + d * d + (fineage && k ? 24576 : 0); if (c < best) { best = c; bk = k; } }
        if (fd) fprintf(stderr, "frame at %ld: a %ld e %ld kc %.2f -> %d\n", (long)h0, (long)a, (long)e, kc / 256., bk);
        if (fineage == 0 || bk) nco((fa + bk * 2909846ll) >> 1); else nco((a * 45466) >> 12);
        ph13 = pp13 = { 0, 0 }; seen = 0; if (fineage == 0) np_clear(); if (fineage < 3) fineage++;
    }
    // ------------------------------------------------ frames without pilots
    // Blocks of 128 symbols, each symbol to the power M (4 or 8, by angle; weight |r|^2): what is left turns with M times the phase.  A loop follows it from the header on (phc, 2^24 = one turn);
    // the phase used for block b also knows the 12 blocks after it, or the next header.  The symbol memory (2048) is just long enough for that.
    static constexpr int NB = 128, NK = 12; C V{0, 0}, VA{0, 0}; i64 phc = 0, phs = 0, df = 0, phf[16], dph[16]; int blk = 0; i64 agree = 0, doubt = 0;
    void np_begin(i64 ang) { V = VA = { 0, 0 }; phc = phs = ang << 8; df = 0; blk = 0; achunk = 0; agree = 0; }
    void np_symbol(C r, int k) {
        int M = 1 << md.bps; i64 pw = (r.re * r.re + r.im * r.im) >> 5; C v = rot({ pw, 0 }, M * angle(r)); V.re += v.re; V.im += v.im; bool end = k == md.data - 1;
        if (fineage == 0) np_search(v, k, M);
        if ((k & (NB - 1)) == NB - 1 || end) {
            C u = rot(V, -M * rsh(phc, 8)); agree += u.re; i64 step = clampi(u.im * 24, (1 << 22) / M - 1); df = clampi(df + rsh(step, 6), 39999); phc += step + df; phf[blk & 15] = phc; dph[blk & 15] = step; V = { 0, 0 }; blk++;
            if (blk > NK) { if (st == LOCKED && miss == 1 && bg_allow && blk == NK + 1) { if (agree > 10000) { bg_allow = false; h_busy = false; pend = false; } else good = false; } np_emit(blk - 1 - NK, 0); }
        }
    }
    void np_emit(int b, i64 corr) {
        int sh = kq >= (md.bps == 2 ? 320 : 1000) ? 3 : 4; for (int j = std::min(blk - 1, b + NK); j > b; j--) { corr += dph[j & 15]; corr -= rsh(corr, sh); }
        int at = b * NB, len = std::min(NB, md.data - at); known(rsh(phf[b & 15] + corr, 8) & 0xFFFF, 2 * (90 + at) + len - 1, h0 + 90 + (b ? at - NB / 2 : 0), b ? (NB + len) / 2 : len / 2);
    }
    // Start: 75 frequencies 1/16384 turn per symbol apart, coherent over 8192 / M symbols, powers added; with the phase step from piece to piece the frequency is good enough to count the turns from header to header.
    static constexpr int NEED[64] = { 264, 387, 438, 478, 511, 540, 566, 590, 613, 634, 654, 673, 691, 709, 725, 742, 757, 772, 787, 802, 816, 829, 842, 855, 868, 881, 893, 905, 917, 928, 939, 951, 962, 972, 983, 994, 1004, 1014, 1024, 1034, 1044, 1054, 1063, 1073, 1082, 1091, 1100, 1109, 1118, 1127, 1136, 1145, 1153, 1162, 1170, 1179, 1187, 1195, 1203, 1211, 1219, 1227, 1235, 1243 };
    static constexpr int NF = 75; C va[64], ul[NF], rl[NF]; i64 score[NF] = {}; int achunk = 0, chunks = 0, weight = 2;
    void np_clear() { for (int b = 0; b < NF; b++) { score[b] = 0; rl[b] = { 0, 0 }; } chunks = 0; weight = 2; }
    void np_search(C v, int k, int M) {
        int BA = 128 / M, W = 8192 / M; VA.re += v.re; VA.im += v.im; if (k % BA != BA - 1) return; va[(k % W) / BA] = VA; VA = { 0, 0 }; if (k % W != W - 1) return;
        for (int b = 0; b < NF; b++) {
            C u{0, 0}; for (int j = 0; j < 64; j++) { C t = rot(va[j], -512 * (b - 37) * j); u.re += t.re; u.im += t.im; } u = { clampi(u.re >> 6, 32767), clampi(u.im >> 6, 32767) };
            score[b] += u.re * u.re + u.im * u.im; if (achunk) { rl[b].re += u.re * ul[b].re + u.im * ul[b].im; rl[b].im += u.im * ul[b].re - u.re * ul[b].im; } ul[b] = u;
        }
        weight += achunk ? 3 : 1; achunk++; chunks++;
    }
    static i64 per_symbol(i64 turns16, int len) { return (turns16 * ((1ll << 32) / len)) >> 16; }      // phase over a frame -> 2^32 = one turn per symbol
    void np_frequency(const Hdr& h, bool ok) {
        if (!ok) return; i64 dh = wrap16(h.ang - rsh(phs, 8));
        if (fineage) {
            // Does the loop hold anything?  agree: how much the symbols point where the loop was before they came; nothing but noise gives 0 +- 173 * sqrt(symbols).  Half of what the weakest usable signal gives is expected.
            doubt = std::max<i64>(doubt + (md.bps == 2 ? (md.data > 8100 ? 137500 : 34400) : (md.data > 5400 ? 81600 : 20400)) - agree, 0); if (fd) fprintf(stderr, "agree %ld doubt %ld\n", (long)agree, (long)doubt);
            if (doubt > 60000) { fineage = 0; doubt = 0; np_clear(); return; }
            i64 k = ((phc - phs) - (dh * 256) + (1 << 23)) >> 24; ph13 = pp13 = { 0, 0 }; seen = 0; nco(per_symbol(dh + k * 65536, md.len) >> 2); return;
        }
        // Power, and twice the turn from piece to piece as far as it fits the frequency: together against the mean power.  Odd frequencies turn by half a turn from piece to piece.
        if (!chunks) return; i64 sum = 0, best = -1; int m = 0;
        for (int b = 0; b < NF; b++) {
            i64 rr = b & 1 ? rl[b].re : -rl[b].re, ri = llabs(rl[b].im), x = std::max(rr, ri), y = std::min(rr, ri), v = score[b] + (rr < 0 ? 0 : 2 * std::max(x, x - ((x + 7) >> 3) + (y >> 1))); sum += score[b]; if (v > best) { best = v; m = b; } }
        i64 need = NEED[std::min(weight / 3, 63)];                  // in 1/16 of the mean of one piece: 16.5 + 4.45 * sqrt(pieces + 2 * pairs of pieces); noise alone gets over it once in some hundred searches
        if (fd) fprintf(stderr, "search: %d pieces, best %d, over the mean %.1f, needed %.1f\n", chunks, m - 37, double(best * NF - sum) / std::max<i64>(sum, 1) * chunks, need / 16.);
        if ((best * NF - sum) * chunks * 16 <= need * sum) {                    // not yet.  Nothing for a long time, or the headers together say it is outside: the header search was a step off, start over from what the headers say
            i64 aH = wrap16(angle(ph13)); if (chunks >= 60 || (chunks >= 9 && llabs(aH) > 7200)) { nco((aH * 1092) >> 1); ph13 = pp13 = { 0, 0 }; seen = 0; np_clear(); } return; }
        if (par("wrong", 0) && n < 60000) m = (m + 23) % NF;       // for tests
        i64 f = (i64)(m - 37) * 262144 + wrap16(angle(rl[m]) + ((m - 37) & 1) * 32768) * 8, k = (((f * md.len) >> 16) - dh + 32768) >> 16; nco(fresh ? f >> 1 : per_symbol(dh + k * 65536, md.len) >> 1); np_clear(); ph13 = pp13 = { 0, 0 }; seen = 0; fineage = 1; doubt = 0;
    }
    i64 onward = 0;                                                 // phase at the next header if that is not there
    void endframe(const Hdr& h, bool ok) {                         // header of the next frame has been decoded
        int left = md.data - md.pilots * 1440; lastang0 = lastang;
        if (!md.pilots && md.code >= 0) {
            i64 e = ok ? wrap16(h.ang - rsh(phc, 8)) : 0; bool sl = llabs(e) >= (32768 >> md.bps); for (int b = std::max(blk - NK, 0); b < blk; b++) np_emit(b, sl ? 0 : e * 256);
            int at = (blk - 1) * NB, len = md.data - at; if (ok && !sl) known(h.ang, 2 * md.len + 89, h0 + 90 + at + len / 2, len / 2); else segment(h0 + 90 + at + len / 2, len / 2, 0, lastang, 0, 0, 1);
            if (good) { fprintf(ff, "%d %d %zu %ld %ld %ld %.1f %d\n", md.pls, md.code, out.size(), (long)h0, (long)kq, (long)fw, 100. * h.m2 / (std::max<i64>(h.pw, 1) * 434.), (int)st); fwrite(out.data(), 1, out.size(), fl); frames++; }
        }
        if (md.pilots) {
            if (ok) known(h.ang, 2 * md.len + 89, h0 + 90 + md.pilots * 1476, left);
            else segment(h0 + 90 + md.pilots * 1476, left, 0, lastang, 0, 0, 37);        // no header found: the phase goes on turning as before
            if (good) { fprintf(ff, "%d %d %zu %ld %ld %ld %.1f %d\n", md.pls, md.code, out.size(), (long)h0, (long)(md.bps >= 4 ? kq_pay : kq), (long)fw, 100. * h.m2 / (std::max<i64>(h.pw, 1) * 434.), (int)st); fwrite(out.data(), 1, out.size(), fl); frames++; }
        }
        if (ok && !loud && md.bps >= 4 && nd > 0) {                                          // update 4-frame IIR of per-symbol payload power (Q4)
            i64 pf = (pd << 4) / nd;                                                // 22-bit unsigned (36-bit / 15-bit)
            if (haveP && pay_pls == md.pls) p_pay = (p_pay * 3 + pf + 2) >> 2; else { p_pay = pf; haveP = true; pay_pls = md.pls; }
        }
        out.clear(); if (ok) thirds(h);
        if (md.pilots || md.code >= 0) onward = (lastang + ((slope * (md.pilots ? left + 63 : 45 + (md.data - (blk - 1) * NB) / 2)) >> 16)) & 0xFFFF; else onward = h.ang;
        jump = 0;
        if (md.pilots) frequency(h, ok, left); else if (md.code >= 0) np_frequency(h, ok);
        good = fineage > 0; fresh = false;                          // the frame that begins now
    }
    void begin(const Hdr& h, i64 start, bool ok = true) {
        md = MODES[h.pls]; h0 = start; good = good && md.code >= 0; g.reset(); gr.reset(); i64 a0 = (h.ang + ((jump * JD) >> 15)) & 0xFFFF; lastang = a0; lastpos2 = 89;      // the frequency changes JD symbols after the middle of the header: phase as if it had been so already then
        if (st == LOCKED) { lset = true; lval = !ok; }
        if (ok) { SM -= SM >> 2; RS -= RS >> 2; nk -= nk >> 2; level({ h.z.re >> 2, h.z.im >> 2 }, h.pw, true); setk(); if (md.bps >= 4 && haveP && pay_pls == md.pls) setpay(); if (SHOW) printf("header: power %ld likeness %ld frequency %06x scale %ld\n", (long)h.pw, (long)(h.m2 >> 12), (unsigned)(fw >> 8) & 0xFFFFFF, (long)(md.bps >= 4 ? kq_pay : kq)); } ps[0] = ps[1] = ps[2] = { 0, 0 }; pp = 0; pd = 0; nd = 0;
        pos = 90; if (!md.pilots) np_begin(a0); }
    void thirds(const Hdr& h) { i64 a = h.s1.re >> 3, b = h.s1.im >> 3, c = h.s3.re >> 3, d = h.s3.im >> 3; ph13.re += c * a + d * b; ph13.im += d * a - c * b; }
    void frame_symbol(C r) {
        int p = pos++; int dn = g.next(); int k = p - 90;
        if (!md.pilots && md.code >= 0) np_symbol(r, k);
        bool in_pil = md.pilots && k % 1476 >= 1440 && k / 1476 < md.pilots;
        if (!in_pil && md.bps >= 4) { pd += r.re * r.re + r.im * r.im; nd++; }
        if (in_pil) {
            int j = k % 1476 - 1440; C v = unscramble(r, dn); ps[j / 12].re += v.re; ps[j / 12].im += v.im; pp += r.re * r.re + r.im * r.im;
            if (j == 35) {
                C z = { ps[0].re + ps[1].re + ps[2].re, ps[0].im + ps[1].im + ps[2].im }; pp13.re += ps[2].re * ps[0].re + ps[2].im * ps[0].im; pp13.im += ps[2].im * ps[0].re - ps[2].re * ps[0].im;
                int b = k / 1476; if (b) { cp.re += z.re * zl.re + z.im * zl.im; cp.im += z.im * zl.re - z.re * zl.im; } else cp = { 0, 0 }; zl = z;
                if (st == LOCKED && miss == 1 && b == 0 && bg_allow) { if (z.re * z.re + z.im * z.im > pp * 6) { bg_allow = false; h_busy = false; pend = false; } else good = false; }
                if (good && b == 0 && md.bps >= 4 && (!haveP || pay_pls != md.pls) && nd > 0) { p_pay = (pd << 4) / nd; haveP = true; pay_pls = md.pls; setpay(); }
                known(angle(z), 2 * p - 35, h0 + 90 + b * 1476, 1440); for (int i = 0; i < 36; i++) gr.next();
                level(z, pp, false); ps[0] = ps[1] = ps[2] = { 0, 0 }; pp = 0;
            }
        }
    }
    void rest() { if (good && !out.empty()) fwrite(out.data(), 1, out.size(), fl); }      // at the end of the file: the soft bits of a frame that is not finished, as the VHDL has sent them
    void start_search(i64 hs) {
        triggers++; C w[90]; for (int k = 0; k < 90; k++) w[k] = ring[(hs + k) & 2047];
        h_res = header(w, true); h_hstart = hs; h_done_n = n + DEAF; h_busy = true;
    }
    void accept_search() {
        Hdr& h = h_res; accepted++; i64 f20 = (2 * (h.bin - 9) + 1) * BINSTEP / 2;
        f_df = f20 << 11; f_due = h_hstart + ((!MODES[h.pls].pilots && MODES[h.pls].code >= 0) ? 480 : 1400);
        if (n >= f_due) { fset = false; fw = (i32)(fw - f_df); if (!openloop) { fe->nextf = fw; fe->wait = LAG; if (!LAG) fe->fcw = fw; } }
        else fset = true;
        SM = RS = nk = 0; haveP = false; pay_pls = -1; ph13 = pp13 = { 0, 0 }; seen = 0; fineage = 0; good = false; np_clear(); doubt = 0; thirds(h); jump = 0; pw1 = h.pw;
        st = VERIFY; lset = false; f_leak = true; if (leak_opt < 0 && !openloop) fe->leak = true;
        begin(h, h_hstart); fresh = true; miss = 0; pend = false; v_busy = false; bg_allow = false;
        for (i64 idx = h_hstart + 90; idx < n; idx++) frame_symbol(ring[idx & 2047]);
    }
    void symbol(C y12) {
        C r = { clampi(rsh(y12.re, 3), 255), clampi(rsh(y12.im, 3), 255) }; ring[n & 2047] = r; sy.symbol(r); n++; if (fy) { bool o = sy.over(TU); fprintf(fy, "%ld %ld %ld %ld %d\n", (long)r.re, (long)r.im, (long)sy.mag, (long)sy.ps, o); }
        bool trig = n > 90 && sy.over(TU);
        if (fset && n >= f_due) { fset = false; fw = (i32)(fw - f_df); if (!openloop) { fe->nextf = fw; fe->wait = LAG; if (!LAG) fe->fcw = fw; } }
        if (st == SEARCH) {
            if (h_busy && n > h_done_n) {
                h_busy = false;
                if (h_res.m2 > h_res.pw * TC && MODES[h_res.pls].len) { accept_search(); return; }
            }
            if (!h_busy) {
                bool use_p = pend && (n - pend_hstart < 1024) && (!trig || sy.mag <= pend_mag);
                if (use_p) { i64 hs = pend_hstart; pend = trig; if (trig) { pend_hstart = n - 90; pend_mag = sy.mag; } start_search(hs); }
                else if (trig) { pend = false; start_search(n - 90); }
                if (h_busy && DEAF == 0) {
                    h_busy = false;
                    if (h_res.m2 > h_res.pw * TC && MODES[h_res.pls].len) { accept_search(); return; }
                }
            } else if (trig && (!pend || sy.mag > pend_mag)) { pend = true; pend_hstart = n - 90; pend_mag = sy.mag; }
            return;
        }
        if (st == VERIFY && v_busy) {
            if (n > v_done_n) {
                v_busy = false; st = SEARCH; h_busy = false;
                bool use_p = pend && (n - pend_hstart < 1024) && (!trig || sy.mag <= pend_mag);
                if (use_p) { i64 hs = pend_hstart; pend = trig; if (trig) { pend_hstart = n - 90; pend_mag = sy.mag; } start_search(hs); }
                else if (trig) { pend = false; start_search(n - 90); }
            } else if (trig && (!pend || sy.mag > pend_mag)) { pend = true; pend_hstart = n - 90; pend_mag = sy.mag; }
            return;
        }
        if (n - h0 == 90 + ND) {
            if (lset) { f_leak = lval; lset = false; if (leak_opt < 0 && !openloop) fe->leak = f_leak; }
            if (!openloop && fe->wait < 0) { fe->nextf = fw; fe->wait = LAG; if (!LAG) fe->fcw = fw; }
        }
        if (st == LOCKED && bg_allow) {
            i64 since = n - h0; bool in_win = since >= 154 && since <= md.len - 300;
            if (h_busy && n > h_done_n) {
                h_busy = false;
                if (h_res.m2 > h_res.pw * TJ && MODES[h_res.pls].len) { out.clear(); accept_search(); return; }
            }
            if (!h_busy && in_win) {
                bool use_p = pend && (n - pend_hstart < 1024) && (!trig || sy.mag <= pend_mag);
                if (use_p) { i64 hs = pend_hstart; pend = trig; if (trig) { pend_hstart = n - 90; pend_mag = sy.mag; } start_search(hs); }
                else if (trig) { pend = false; start_search(n - 90); }
                if (h_busy && DEAF == 0) {
                    h_busy = false;
                    if (h_res.m2 > h_res.pw * TJ && MODES[h_res.pls].len) { out.clear(); accept_search(); return; }
                }
            } else if (trig && since < md.len + 90 && (!pend || sy.mag > pend_mag)) { pend = true; pend_hstart = n - 90; pend_mag = sy.mag; }
        }
        if (st == VERIFY && n - h0 >= md.len && trig && (!pend || sy.mag > pend_mag)) { pend = true; pend_hstart = n - 90; pend_mag = sy.mag; }
        if (n - 1 - h0 < md.len) { frame_symbol(r); return; }
        if (n - h0 == md.len + 90) {                                // the next header should be complete now
            h_busy = false;
            C w[90]; for (int k = 0; k < 90; k++) w[k] = ring[(n - 90 + k) & 2047]; Hdr h = header(w, false); bool ok = h.m2 > h.pw * TL && MODES[h.pls].len;
            if (fd) fprintf(stderr, "header at %ld: pls %d metric %.1f\n", (long)(n - 90), h.pls, 20. * h.m2 / (h.pw * 434.));
            if (st == VERIFY) { if (ok) { st = LOCKED; locks++; pend = false; loud = pw1 > 2 * h.pw && !par("noloud", 0); if (loud) { SM = RS = nk = 0; ph13 = { 0, 0 }; } }      // the first header of a burst came before the level control had settled: all averages begin with the second
                 else { int dv = (DEAF * 409) / 5361; if (dv > 0) { v_busy = true; v_done_n = n + dv; } else { st = SEARCH; h_busy = false; } return; } }
            endframe(h, ok);
            if (ok) { miss = 0; pend = false; bg_allow = false; }
            else { h.pls = md.pls; h.ang = onward; if (++miss >= 5) { st = SEARCH; h_busy = false; pend = false; bg_allow = false; lset = false; f_leak = true; if (leak_opt < 0 && !openloop) fe->leak = true; return; } bg_allow = true; }
            begin(h, n - 90, ok); loud = false;
            if (st == LOCKED && miss >= 2) good = false;
        }
    }
};
int main(int ac, char** av) {
    if (ac < 3) return 1; for (int i = 3; i < ac; i++) { char* e = strchr(av[i], '='); if (e) opt[std::string(av[i], e - av[i])] = atof(e + 1); }
    if (int hm = (int)par("headers", 0)) {                       // only the header decoder: IN has blocks of 90 I/Q pairs, headers=1: frequency known, 2: search
        FILE* g = fopen(av[1], "rb"); fh = fopen((std::string(av[2]) + ".headers").c_str(), "w"); int16_t b[180]; while (g && fread(b, 2, 180, g) == 180) { C r[90]; for (int k = 0; k < 90; k++) r[k] = { b[2 * k], b[2 * k + 1] }; header(r, hm == 2); } return 0; }
    FILE* f = fopen(av[1], "rb"); if (!f) return 1; std::string o = av[2]; Front fe; Tracker t; t.fe = &fe; t.fl = fopen((o + ".llr").c_str(), "wb"); t.ff = fopen((o + ".frames").c_str(), "w"); if (par("dump", 0)) { t.fd = fopen((o + ".points").c_str(), "w"); t.fy = fopen((o + ".sync").c_str(), "w"); fh = fopen((o + ".headers").c_str(), "w"); }
    FILE* fs = par("dump", 0) ? fopen((o + ".symbols").c_str(), "w") : nullptr; int16_t b[2 * 4096]; size_t k; fe.fcw = t.fw = (i32)par("fcw", 0);
    if (par("open", 0)) {                                         // IN has symbols, not samples; nothing is fed back
        t.openloop = true; t.fw = 0; while (fread(b, 4, 1, f) == 1) t.symbol({ b[0], b[1] }); t.rest(); printf("%ld triggers, %ld accepted, %ld locked, %ld frames, frequency word %d, %s\n", (long)t.triggers, (long)t.accepted, (long)t.locks, (long)t.frames, t.fw, t.st == 2 ? "locked" : "searching"); return 0; } i64 ns = 0, e2 = 0;
    t.leak_opt = (int)par("leak", -1); fe.leak = t.leak_opt >= 0 ? (t.leak_opt != 0) : t.f_leak;
    while ((k = fread(b, 4, 4096, f))) for (size_t i = 0; i < k; i++) { fe.sample({ b[2 * i], b[2 * i + 1] }, [&](C y) { if (fs) fprintf(fs, "%ld %ld\n", (long)y.re, (long)y.im); ns++; e2 += llabs(fe.lasterr); t.symbol(y); }); }
    t.rest(); printf("%ld symbols, %ld triggers, %ld headers accepted, %ld times locked, %ld frames out, now %s, frequency %.6f per symbol, rate %+.1f ppm\n", (long)ns, (long)t.triggers, (long)t.accepted, (long)t.locks, (long)t.frames, t.st == 2 ? "locked" : "searching", -2. * fe.fcw / 4294967296., -(fe.tint / 4096.) / 16.777216);
}
