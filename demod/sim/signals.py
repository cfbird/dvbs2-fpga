#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Test signals made with GNU Radio's DVB-S2 blocks (gr-dtv) and a made-up channel; and the check of what the demodulator puts out."""
import os, sys, functools; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [H + "/..", H + "/../../decoder"]
from gen_tables import modes, table, rrc; from gen_pkg import codes; from model import Dec; from bch import Bch, prbs
M, T = modes(), table()
@functools.lru_cache(None)
def frames(pls, F, seed=1):
    """F frames: symbols (F x length), code words, baseband frames before scrambling (bits)."""
    from gnuradio import gr, blocks, dtv as D
    f, r, b, p = M[pls]; fs = D.FECFRAME_SHORT if f == "short" else D.FECFRAME_NORMAL; cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2; con = D.MOD_QPSK if b == 2 else D.MOD_8PSK; g = np.random.default_rng(seed)
    n = 16200 if f == "short" else 64800; ts = b"".join(b"\x47" + g.integers(0, 256, 187, dtype=np.uint8).tobytes() for _ in range((F + 2) * n // 1504 + 10))
    tb = gr.top_block(); bb = D.dvb_bbheader_bb(S, fs, cr, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000); ld = D.dvb_ldpc_bb(S, fs, cr, con); k = [blocks.vector_sink_b(), blocks.vector_sink_b(), blocks.vector_sink_c()]
    tb.connect(blocks.vector_source_b(list(ts), False), bb, D.dvb_bbscrambler_bb(S, fs, cr), D.dvb_bch_bb(S, fs, cr), ld, D.dvbs2_interleaver_bb(fs, cr, con), D.dvbs2_modulator_bc(fs, cr, con, D.INTERPOLATION_OFF), D.dvbs2_physical_cc(fs, cr, con, D.PILOTS_ON if p else D.PILOTS_OFF, 0), k[2])
    tb.connect(bb, k[0]); tb.connect(ld, k[1]); tb.run(); L = T[pls][3]; s = np.array(k[2].data(), np.complex64)[::2]; assert len(s) >= F * L, (len(s), F * L)
    x = np.array(k[1].data(), np.uint8)[:F * n].reshape(F, n); u = np.array(k[0].data(), np.uint8); K = len(u) // (len(np.array(k[1].data())) // n); return s[:F * L].reshape(F, L), x, u[:F * K].reshape(F, K)
ROLL = float(open(H + "/../tables.h").readline().split()[-1])      # what gen_tables.py was called with
def channel(s, esn0, cfo=0., ppm=0., pn=0., drift=0., rms=1500., lead=1000, seed=1, roll=ROLL):
    """Symbols -> 16-bit samples, 2 per symbol.  cfo and drift in turns per symbol (per symbol); pn: phase walk in rad per root symbol."""
    from scipy.signal import upfirdn
    g = np.random.default_rng(seed); s = np.concatenate([g.choice([1, 1j, -1, -1j], lead), s, g.choice([1, 1j, -1, -1j], 300)]); t = np.arange(-24 * 4, 24 * 4 + 1) / 4; h = rrc(t, roll); h /= np.sqrt((h ** 2).sum() / 2)    # so that the matched filter at 2 samples per symbol sees Es = 1 for unit symbols
    x = upfirdn(h, s, 4); n = np.arange(int((len(x) - 8) / 2)); t = 2 * n * (1 + ppm * 1e-6) + 2 + g.random(); t = t[t < len(x) - 4]; k = np.floor(t).astype(int); d = t - k; n = n[:len(t)]
    y = -d * (d - 1) * (d - 2) / 6 * x[k - 1] + (d + 1) * (d - 1) * (d - 2) / 2 * x[k] - (d + 1) * d * (d - 2) / 2 * x[k + 1] + (d + 1) * d * (d - 1) / 6 * x[k + 2]
    ph = 2 * np.pi * ((cfo * n / 2 + drift * (n / 2) ** 2 / 2) % 1) + g.random() * 6; ph = ph + np.cumsum(g.standard_normal(len(n))) * pn / np.sqrt(2) if pn else ph; y = y * np.exp(1j * ph); P = np.mean(abs(y[2 * lead:-2 * lead or None]) ** 2)
    N = P * 2 / 10 ** (esn0 / 10); y = y + np.sqrt(N / 2) * (g.standard_normal(len(y)) + 1j * g.standard_normal(len(y)))        # noise over the whole 2 samples per symbol
    y *= rms / np.sqrt(np.mean(abs(y) ** 2)); return np.clip(np.rint(np.stack([y.real, y.imag], 1)), -32768, 32767).astype(np.int16)
def order(pls):                                            # code bit carried by each soft bit, in sending order
    f, r, b, _ = M[pls]; n = 16200 if f == "short" else 64800
    if b == 2: return np.arange(n)
    c = (2, 1, 0) if r == "3_5" else (1, 0, 2) if r in ("25_36", "13_18", "7_15", "8_15", "26_45") else (0, 1, 2); R = n // 3; return (np.array(c)[None] * R + np.arange(R)[:, None]).ravel()
CODES = {c.name.lower(): c for c in codes("all")}
def decode(pls, q, iters=25):
    """Soft bits (frames x n, sending order) -> baseband frames, "BCH says right"."""
    f, r, _, _ = M[pls]; c = CODES[f"{f} {r}"]; x = np.empty_like(q); x[:, order(pls)] = q; y, it, ok = Dec(c, iters=iters).run(x.astype(np.int16)); b = Bch(f, r, c.k); out = []; good = []
    for w in y: z, k, _ = b.decode(w[:c.k]); out.append(np.unpackbits(np.packbits(z[:b.k]) ^ prbs(b.k // 8))); good.append(k)
    return np.array(out), np.array(good, bool), it, x
def read(o):                                               # what the model wrote: list of (pls, first symbol, scale, frequency, metric, soft bits)
    d = np.fromfile(o + ".llr", np.int8); r = []; a = 0
    for l in open(o + ".frames"): v = l.split(); n = int(v[2]); r.append((int(v[0]), int(v[3]), int(v[4]), int(v[5]), float(v[6]), d[a:a + n])); a += n
    return r

@functools.lru_cache(None)
def curve(bps):                                            # information per bit of a perfect receiver (known phase, exact two-nearest-points soft bits) over Es/N0
    g = np.random.default_rng(5); n = 60000; b = g.integers(0, 2, (n, bps)); w = (g.standard_normal(n) + 1j * g.standard_normal(n)) / np.sqrt(2); e = np.arange(-6, 20, .25)
    pts = np.exp(1j * np.pi / 4 * (np.array([1, 7, 3, 5]) if bps == 2 else np.array([1, 0, 4, 5, 2, 7, 3, 6]))); lab = (np.arange(2 ** bps)[:, None] >> np.arange(bps - 1, -1, -1)) & 1; x = pts[(b << np.arange(bps - 1, -1, -1)).sum(1)]; r = []
    for v in e:
        s = 10 ** (-v / 20); D = abs((x + s * w)[:, None] - pts) ** 2 / s ** 2; L = np.stack([np.min(np.where(lab[:, i] == 1, D, 1e9), 1) - np.min(np.where(lab[:, i] == 0, D, 1e9), 1) for i in range(bps)], 1); r.append(1 - np.mean(np.log2(1 + np.exp(-np.where(b, -1, 1) * L))))
    return e, np.maximum.accumulate(r)
def equiv(bps, info): e, r = curve(bps); return float(np.interp(info, r, e))
