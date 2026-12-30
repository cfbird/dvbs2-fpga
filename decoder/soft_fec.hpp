// SPDX-License-Identifier: CERN-OHL-W-2.0
// The decoder (LDPC, BCH, baseband scrambling) in software, for receivers that hand over soft bits.  The same whole numbers as model.py and ldpc_dec.vhd: 6-bit soft bits, 9-bit sums, layered min-sum with offset 1.
#pragma once
#include "soft_tables.h"
#include <algorithm>
#include <cstring>
#include <vector>
class SoftFec {
    typedef int16_t vec __attribute__((vector_size(32))); static constexpr int Z = 360, V = 23, MAX_DEGREE = 40;      // 360 checks at a time, in 23 groups of 16 (the last one half empty); GCC and Clang turn this into what the processor has
    union row_t { vec v[V]; int16_t s[16 * V]; }; const vec half = {-1, -1, -1, -1, -1, -1, -1, -1};
    static void load(row_t& x, const int16_t* A, uint32_t w) { const int g = w / Z, s = w % Z; memcpy(x.s + s, A + g * Z, (Z - s) * 2); memcpy(x.s, A + g * Z + Z - s, s * 2); }      // turned by s places
    static void store(int16_t* A, const row_t& x, uint32_t w) { const int g = w / Z, s = w % Z; memcpy(A + g * Z, x.s + s, (Z - s) * 2); memcpy(A + g * Z + Z - s, x.s, s * 2); }
    struct Field { int n; std::vector<int> exp, log; Field(int m, int poly) : n((1 << m) - 1), exp(2 * n + 2), log(n + 1) { for (int i = 0, x = 1; i < n; i++) { exp[i] = exp[i + n] = x; log[x] = i; x <<= 1; if (x >> m) x ^= poly; } } int mul(int a, int b) const { return a && b ? exp[log[a] + log[b]] : 0; } };
    struct Rest { std::vector<std::vector<uint8_t>> table; };      // table[byte] = byte * x^r mod generator, highest power first
    const Field f14{14, 0x402B}, f16{16, 0x1002D}; Rest rest[2][13]; std::vector<int16_t> sums; std::vector<row_t> msgs; std::vector<uint8_t> noise;
    const Field& field(int m) const { return m == 14 ? f14 : f16; }
    const Rest& remainder(int m, int t) {
        Rest& R = rest[m == 16][t]; if (!R.table.empty()) return R; const Field& f = field(m); std::vector<uint8_t> g{1};
        for (int i = 1; i < 2 * t; i += 2) { std::vector<int> p{1}; int e = i; do { std::vector<int> q(p.size() + 1); for (size_t j = 0; j < p.size(); j++) { q[j + 1] ^= p[j]; q[j] ^= f.mul(f.exp[e], p[j]); } p = q; e = 2 * e % f.n; } while (e != i); std::vector<uint8_t> h(g.size() + p.size() - 1); for (size_t a = 0; a < g.size(); a++) if (g[a]) for (size_t b = 0; b < p.size(); b++) h[a + b] ^= p[b]; g = h; }      // lowest power first
        const int r = m * t; R.table.assign(256, std::vector<uint8_t>(r / 8));
        for (int v = 0; v < 256; v++) { std::vector<uint8_t> a(r + 8); for (int b = 0; b < 8; b++) a[r + b] = v >> b & 1; for (int p = r + 7; p >= r; p--) if (a[p]) for (int j = 0; j <= r; j++) a[p - r + j] ^= g[j]; for (int j = 0; j < r; j++) R.table[v][j / 8] |= a[r - 1 - j] << (7 - j % 8); }
        return R;
    }
public:
    static constexpr int CODES = sizeof SOFT_CODES / sizeof *SOFT_CODES;
    struct Result { std::vector<uint8_t> bytes; bool ok = false, header_ok = false, checks = false; int fixed = 0, passes = 0; };
    // llr: n soft bits (positive = 0) in the order of the code word.  bits: n bytes of 0 or 1.  Returns "all checks hold"
    bool ldpc(int code, const int8_t* llr, uint8_t* bits, int& passes, int most = 25) {
        const SoftCode& c = SOFT_CODES[code]; const int G = c.info + c.layers, k = c.info * Z; int edges = 0, clean = 0; bool done = false; for (int l = 0; l < c.layers; edges++) l += SOFT_EDGES[c.first + edges] & 1;
        sums.assign(G * Z, 0); msgs.assign(edges, row_t{}); int16_t* A = sums.data(); passes = most;
        for (int i = 0; i < k; i++) A[i] = llr[i];
        for (int l = 0; l < c.layers; l++) for (int i = 0; i < Z; i++) A[k + l * Z + i] = llr[k + i * c.layers + l];
        const vec one = vec{} + 1, top = vec{} + 31, most_sum = vec{} + 255;
        for (int it = 0; it < most && !done; it++) {
            row_t* R = msgs.data(); const uint32_t* e = SOFT_EDGES + c.first;
            for (int l = 0; l < c.layers && !done; l++) {
                row_t q[MAX_DEGREE], low, second, where, sign{}, parity{}; int d = 0;      // sums without the last message of this check; the two smallest, the place of the smallest
                for (int i = 0; i < V; i++) { low.v[i] = second.v[i] = top + 1; where.v[i] = vec{} - 1; }
                do {
                    row_t& x = q[d]; const row_t& r = R[d]; x.v[V - 1] = vec{}; load(x, A, e[d] >> 1); if (!l && d == c.wrap) x.s[0] = 127; const vec here = vec{} + int16_t(d);
                    for (int i = 0; i < V; i++) {
                        parity.v[i] ^= x.v[i]; const vec v = x.v[i] - r.v[i], a = v < 0 ? -v : v, m = a < top ? a : top; x.v[i] = v; sign.v[i] ^= v;
                        const vec less = m < low.v[i], s2 = second.v[i] < m ? second.v[i] : m; second.v[i] = less ? low.v[i] : s2; where.v[i] = less ? here : where.v[i]; low.v[i] = less ? m : low.v[i];
                    }
                } while (!(e[d++] & 1));
                vec wrong{};
                for (int i = 0; i < V; i++) { wrong |= parity.v[i]; low.v[i] -= low.v[i] > 0 ? one : vec{}; second.v[i] -= second.v[i] > 0 ? one : vec{}; }
                for (int j = 0; j < d; j++) {
                    row_t &x = q[j], &r = R[j], old; const vec here = vec{} + int16_t(j); old.v[V - 1] = vec{}; load(old, A, e[j] >> 1);
                    for (int i = 0; i < V; i++) { const vec m = where.v[i] == here ? second.v[i] : low.v[i], neg = (x.v[i] ^ sign.v[i]) >> 15; x.v[i] = (m ^ neg) - neg; }
                    x.v[V - 1] &= half; if (!l && j == c.wrap) x.s[0] = 0;
                    for (int i = 0; i < V; i++) { vec n = old.v[i] + x.v[i] - r.v[i]; r.v[i] = x.v[i]; n = n > most_sum ? most_sum : n; n = n < -most_sum ? -most_sum : n; wrong |= n ^ old.v[i]; old.v[i] = n; }
                    store(A, old, e[j] >> 1);
                }
                bool no = false; for (int i = 0; i < 16; i++) no |= wrong[i] < 0;
                clean = no ? 0 : clean + 1; if (clean == c.layers) { done = true; passes = it + 1; }      // as many layers in a row right, and nothing changed in them: every check holds
                R += d; e += d;
            }
        }
        for (int i = 0; i < k; i++) bits[i] = A[i] < 0;
        for (int l = 0; l < c.layers; l++) for (int i = 0; i < Z; i++) bits[k + i * c.layers + l] = A[k + l * Z + i] < 0;
        return done;
    }
    // b: the bytes of a BCH code word.  Returns the number of bits corrected, -1: too many wrong
    int bch(int code, std::vector<uint8_t>& b) {
        const SoftCode& c = SOFT_CODES[code]; const Field& f = field(c.m); const int r = c.m * c.t / 8, n = c.info * Z, T = c.t; const Rest& R = remainder(c.m, T); std::vector<uint8_t> x(r + 1);
        for (int i = 0; i < n / 8 - r; i++) { const auto& t = R.table[x[0] ^ b[i]]; for (int j = 0; j < r; j++) x[j] = (j < r - 1 ? x[j + 1] : 0) ^ t[j]; } bool zero = true; for (int j = 0; j < r; j++) zero &= !(x[j] ^= b[n / 8 - r + j]); if (zero) return 0;
        std::vector<int> S(2 * T + 1), C(T + 1), B(T + 1), N(T + 1); for (int p = 0; p < 8 * r; p++) if (x[r - 1 - p / 8] >> p % 8 & 1) for (int i = 1; i < 2 * T; i += 2) S[i] ^= f.exp[(long)p * i % f.n]; for (int i = 2; i < 2 * T; i += 2) S[i] = f.mul(S[i / 2], S[i / 2]);
        C[0] = 1; B[1] = 1; int last = 1, L = 0; auto up = [T](const std::vector<int>& v) { std::vector<int> o(T + 1); for (int i = 2; i <= T; i++) o[i] = v[i - 2]; return o; };
        for (int k = 0; k < 2 * T; k += 2) { int d = 0; for (int i = 0; i <= std::min(k, T); i++) d ^= f.mul(C[i], S[k + 1 - i]); for (int i = 0; i <= T; i++) N[i] = f.mul(last, C[i]) ^ f.mul(d, B[i]); if (d && 2 * L <= k) { L = k + 1 - L; B = up(C); last = d; } else B = up(B); C = N; }
        if (L > T) return -1; std::vector<int> at; std::vector<int> lg(T + 1, -1); for (int i = 0; i <= T; i++) if (C[i]) lg[i] = f.log[C[i]];      // roots: C(alpha^-p) = 0 for a wrong bit at power p
        for (int p = 0; p < n; p++) { int v = 0; for (int i = 0; i <= T; i++) if (lg[i] >= 0) { v ^= f.exp[lg[i]]; if ((lg[i] -= i) < 0) lg[i] += f.n; } if (!v) at.push_back(p); }
        if (int(at.size()) != L) return -1; for (int p : at) b[(n - 1 - p) / 8] ^= 128 >> (n - 1 - p) % 8; return L;
    }
    // llr as received, bits_per_symbol soft bits for each symbol
    Result decode(int code, int bits_per_symbol, const std::vector<int8_t>& llr, int most = 25) {
        Result o; if (code < 0 || code >= CODES || bits_per_symbol < 1 || bits_per_symbol > 5) return o; const SoftCode& c = SOFT_CODES[code]; if (int(llr.size()) != c.n) return o; std::vector<int8_t> x(c.n); const int part = c.n / std::max(bits_per_symbol, 1);
        if (bits_per_symbol < 3) x = llr; else { static const int ORDER[3][3] = { {0, 1, 2}, {2, 1, 0}, {1, 0, 2} }; for (int b = 0; b < bits_per_symbol; b++) { const int to = bits_per_symbol == 3 ? ORDER[c.order][b] : b; for (int i = 0; i < part; i++) x[to * part + i] = llr[i * bits_per_symbol + b]; } }
        std::vector<uint8_t> bits(c.n); o.checks = ldpc(code, x.data(), bits.data(), o.passes, most); std::vector<uint8_t> b(c.info * Z / 8); for (size_t i = 0; i < b.size(); i++) for (int j = 0; j < 8; j++) b[i] |= bits[8 * i + j] << (7 - j);
        o.fixed = bch(code, b); o.ok = o.fixed >= 0; if (o.fixed < 0) o.fixed = 0; b.resize(c.bch_k / 8);
        if (noise.empty()) { noise.resize(8100); unsigned r = 0x4A80; for (auto& v : noise) for (int j = 0; j < 8; j++) { const unsigned t = (r ^ r >> 1) & 1; v = v << 1 | t; r = r >> 1 | t << 14; } }      // 1 + x^14 + x^15
        for (size_t i = 0; i < b.size(); i++) b[i] ^= noise[i]; uint8_t s = 0; for (int i = 0; i < 9; i++) { s ^= b[i]; for (int k = 0; k < 8; k++) s = s & 128 ? s << 1 ^ 0xD5 : s << 1; } o.header_ok = s == b[9]; o.bytes = b; return o;
    }
};
