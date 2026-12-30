#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Writes the file fer.cpp reads: code words (from the model, equal to GNU Radio's), constellation points (taken from GNU Radio's modulator) and the scale of the soft bits (the receiver's table).   cases.py OUT [WORDS per code] [scale=3: the same for all modes]"""
import os, struct, sys; import numpy as np
R = os.path.dirname(os.path.abspath(__file__)) + "/../../decoder"; sys.path[:0] = [R, R + "/../demod"]; from gen_tables import STEPS; from gen_pkg import codes; from bch import Bch, prbs, crc8
from gnuradio import gr, blocks, dtv
one = [float(v[6:]) for v in sys.argv if v.startswith("scale=")]; passes = ([int(v[7:]) for v in sys.argv if v.startswith("passes=")] or [25])[0]; sys.argv = [v for v in sys.argv if "=" not in v]; out, W = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 32; g = np.random.default_rng(20261229); C = codes("all"); num = {c.name: i for i, c in enumerate(C)}
def points(frame, rate, bps):
    con = {2: dtv.MOD_QPSK, 3: dtv.MOD_8PSK, 4: dtv.MOD_16APSK, 5: dtv.MOD_32APSK}[bps]; fs = dtv.FECFRAME_SHORT if frame == "short" else dtv.FECFRAME_NORMAL; n = (16200 if frame == "short" else 64800) // bps; idx = (np.arange(2 * n) % (1 << bps)).astype(np.uint8)
    tb = gr.top_block(); s = blocks.vector_source_b(idx.tolist()); m = dtv.dvbs2_modulator_bc(fs, getattr(dtv, "C" + rate), con, dtv.INTERPOLATION_OFF); k = blocks.vector_sink_c(); tb.connect(s, m, k); tb.run(); y = np.array(k.data()); p = y[:1 << bps]; assert len(y) >= n and np.allclose(y[:n], p[idx[:n]]); return p / np.sqrt((abs(p) ** 2).mean())
N2 = "1_4 1_3 2_5 1_2 3_5 2_3 3_4 4_5 5_6 8_9 9_10".split(); N3 = "3_5 2_3 3_4 5_6 8_9 9_10".split(); N4 = "2_3 3_4 4_5 5_6 8_9 9_10".split(); N5 = "3_4 4_5 5_6 8_9 9_10".split()
L = [("normal", r, b) for b, v in ((2, N2 + ["13_45", "9_20", "11_20"]), (3, N3 + ["23_36", "25_36", "13_18"]), (4, N4), (5, N5)) for r in v] + [("short", r, b) for b, v in ((2, N2[:-1] + "11_45 4_15 14_45 7_15 8_15 32_45".split()), (3, N3[:-1] + "7_15 8_15 26_45 32_45".split()), (4, N4[:-1]), (5, N5[:-1])) for r in v]
def capacity(p, e, n=20000, r=np.random.default_rng(3)):         # bits per symbol a perfect code could carry
    M = len(p); s = r.integers(0, M, n); n0 = 10 ** (-e / 10); y = p[s] + np.sqrt(n0 / 2) * (r.standard_normal(n) + 1j * r.standard_normal(n)); d = abs(y[:, None] - p[None]) ** 2 / n0; d -= d[np.arange(n), s][:, None]; return np.log2(M) - np.log2(np.exp(-d).sum(1)).mean()
with open(out, "wb") as f:
    f.write(struct.pack("<i", len(C)))
    for i, c in enumerate(C):
        b = Bch(*c.name.split(), c.k); raw = g.integers(0, 256, (W, b.k // 8), dtype=np.uint8); X = []
        for v in raw: v[9] = crc8(v[:9]); X.append(b.encode(np.unpackbits(v ^ prbs(b.k // 8))))
        f.write(struct.pack("<iii", i, W, c.n) + np.packbits(c.encode(np.array(X)), axis=1).tobytes())
    f.write(struct.pack("<i", len(L))); E = np.arange(-6, 20, .5)
    for fr, r, b in L:
        p = points(fr, r, b); c = C[num[f"{fr} {r}"]]; k = Bch(fr, r, c.k).k / c.n * b; cap = np.maximum.accumulate([capacity(p, e) for e in E]); lim = float(np.interp(k, cap, E)); start = round(np.floor((lim + (.5 if fr == "normal" else .7)) * 10) / 10, 1); nm = f"{ {2: 'QPSK', 3: '8PSK', 4: '16APSK', 5: '32APSK'}[b]} {r.replace('_', '/')} {fr}"
        f.write(nm.encode().ljust(48, b"\0") + struct.pack("<iiiff", num[f"{fr} {r}"], b, passes, one[0] if one else STEPS.get((b, fr, r), 3.), start) + np.stack([p.real, p.imag], 1).astype("<f4").tobytes()); print(f"{nm:22s} {k:.4f} bits per symbol, limit {lim:6.2f} dB, first point {start:5.1f} dB", flush=True)
