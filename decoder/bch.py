# SPDX-License-Identifier: CERN-OHL-W-2.0
"""BCH outer code of DVB-S2/S2X (t = 8, 10 or 12): encoder, exact model of the decoder, and the numbers the VHDL needs."""
import sys; import numpy as np
POLY = {16: 0x1002D, 14: 0x402B}                           # field of the normal / short frames: first minimal polynomial of table 6a / 6b
K = {("normal", r): k for r, k in {"1_4": 16008, "1_3": 21408, "2_5": 25728, "1_2": 32208, "3_5": 38688, "2_3": 43040, "3_4": 48408, "4_5": 51648, "5_6": 53840, "8_9": 57472, "9_10": 58192, "13_45": 18528, "9_20": 28968, "11_20": 35448, "23_36": 41208, "25_36": 44808, "13_18": 46608}.items()}
K.update({("short", r): k for r, k in {"1_4": 3072, "1_3": 5232, "2_5": 6312, "1_2": 7032, "3_5": 9552, "2_3": 10632, "3_4": 11712, "4_5": 12432, "5_6": 13152, "8_9": 14232, "11_45": 3792, "4_15": 4152, "14_45": 4872, "7_15": 7392, "8_15": 8472, "26_45": 9192, "32_45": 11352}.items()})
class Field:
    def __init__(s, m):
        s.m, s.n = m, 2 ** m - 1; s.exp = np.zeros(2 * s.n + 2, int); s.log = np.zeros(s.n + 1, int); x = 1
        for i in range(s.n): s.exp[i] = x; s.log[x] = i; x <<= 1; x ^= POLY[m] if x >> m else 0
        s.exp[s.n:2 * s.n] = s.exp[:s.n]
    def mul(s, a, b): return 0 if a == 0 or b == 0 else int(s.exp[s.log[a] + s.log[b]])
FIELDS = {}
def field(m):
    if m not in FIELDS: FIELDS[m] = Field(m)
    return FIELDS[m]
class Bch:
    def __init__(s, frame, rate, n):
        s.m = 16 if frame.lower() == "normal" else 14; s.f = field(s.m); s.n = n; s.k = K[frame.lower(), rate]; s.t = (n - s.k) // s.m; assert s.t in (8, 10, 12) and (n - s.k) % s.m == 0; s.beta = int(s.f.exp[(-(n - 1)) % s.f.n]); s.g = None
    def gen(s):                                            # generator polynomial, highest power first
        if s.g is None:
            g = np.array([1], np.uint8)
            for i in range(1, 2 * s.t, 2):
                c = []; e = i
                while e not in c: c.append(e); e = 2 * e % s.f.n
                p = [1]                                    # product of (x + alpha^e), lowest power first
                for e in c: a = int(s.f.exp[e]); p = [s.f.mul(a, p[0])] + [p[j - 1] ^ s.f.mul(a, p[j]) for j in range(1, len(p))] + [p[-1]]
                g = np.convolve(g, np.array(p[::-1], np.uint8)) & 1
            assert len(g) == s.t * s.m + 1; s.g = g.astype(np.uint8)
        return s.g
    def encode(s, u):                                      # u: k bits
        g = s.gen(); r = len(g) - 1; a = np.concatenate([u, np.zeros(r, np.uint8)])
        for i in range(s.k):
            if a[i]: a[i:i + r + 1] ^= g
        return np.concatenate([u, a[s.k:]])
    def decode(s, x):                                      # x: n bits.  Returns bits, ok, number corrected; bits stay as they are when not ok
        f = s.f; pos = s.n - 1 - np.flatnonzero(x); S = [0] * (2 * s.t + 1)
        for i in range(1, 2 * s.t, 2): S[i] = int(np.bitwise_xor.reduce(f.exp[pos * i % f.n])) if len(pos) else 0
        for i in range(2, 2 * s.t, 2): S[i] = f.mul(S[i // 2], S[i // 2])
        if not any(S): return x, True, 0
        T = s.t + 1; C = [1] + [0] * s.t; B = [0, 1] + [0] * (s.t - 1); b = 1; L = 0                                     # B already times x
        for N in range(0, 2 * s.t, 2):
            d = 0
            for i in range(min(N, s.t) + 1): d ^= f.mul(C[i], S[N + 1 - i])
            new = [f.mul(b, c) ^ f.mul(d, e) for c, e in zip(C, B)]
            if d and 2 * L <= N: L = N + 1 - L; B = ([0, 0] + C)[:T]; b = d
            else: B = ([0, 0] + B)[:T]
            C = new
            if 0: print(N, d, L)
        j = np.arange(s.n); v = np.full(s.n, C[0])
        for i in range(1, T):
            if C[i]: v ^= f.exp[(f.log[C[i]] + i * (j - (s.n - 1))) % f.n]
        e = np.flatnonzero(v == 0)
        if L > s.t or len(e) != L: return x, False, 0
        y = x.copy(); y[e] ^= 1; return y, True, L
def prbs(nbytes):                                          # baseband scrambling, 1 + x^14 + x^15
    r = [1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0]; o = []
    for _ in range(8 * nbytes): b = r[13] ^ r[14]; o.append(b); r = [b] + r[:-1]
    return np.packbits(np.array(o, np.uint8))
def crc8(b):                                               # BBHEADER, x^8+x^7+x^6+x^4+x^2+1
    c = 0
    for v in b:
        c ^= int(v)
        for _ in range(8): c = (c << 1 ^ 0xD5) & 255 if c & 128 else c << 1
    return c
if __name__ == "__main__":                                 # against gr-dtv, then with errors
    from gnuradio import gr, blocks, dtv as D; g = np.random.default_rng(1); bad = 0
    for (fr, r), k in K.items():
        fs = D.FECFRAME_SHORT if fr == "short" else D.FECFRAME_NORMAL; cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2; ts = b"".join(b"\x47" + g.integers(0, 256, 187, dtype=np.uint8).tobytes() for i in range(90)); a, b = blocks.vector_sink_b(), blocks.vector_sink_b(); h = blocks.vector_sink_b()
        tb = gr.top_block(); sc = D.dvb_bbscrambler_bb(S, fs, cr); bb = D.dvb_bbheader_bb(S, fs, cr, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000); tb.connect(blocks.vector_source_b(list(ts), False), bb, sc, D.dvb_bch_bb(S, fs, cr), b); tb.connect(sc, a); tb.connect(bb, h); tb.run()
        y = np.array(b.data(), np.uint8); n = len(y) // (len(np.array(a.data())) // k); c = Bch(fr, r, n); x = y[:n]; raw = np.packbits(np.array(h.data(), np.uint8)[:k]); ok = (c.encode(np.array(a.data(), np.uint8)[:k]) == x).all() and (np.packbits(x[:k]) ^ prbs(k // 8) == raw).all() and crc8(raw[:9]) == raw[9]; res = []
        for e in (0, 1, 2, c.t - 1, c.t, c.t + 1, 40): z = x.copy(); z[g.choice(n, e, replace=False)] ^= 1; o, good, cnt = c.decode(z); res.append(good and (o == x).all() and cnt == e if e <= c.t else not good)
        bad += not (ok and all(res)); print(f"{fr} {r}: n {n} k {k} t {c.t}: {'code word, scrambling and header as gr-dtv' if ok else 'DIFFERENT from gr-dtv'}; 0, 1, 2, t-1, t errors corrected, t+1 and 40 refused: {res}")
    print(bad, "codes with a fault"); sys.exit(bad != 0)
