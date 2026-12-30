#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Receive filters at 2 samples per symbol for a sender with an ideal root-raised cosine: what do they cost?     rate_filters.py [ROLL=0.05] [ES/N0=16] [TAPS,TAPS..]
Three filters of each length, 32 positions, 12-bit coefficients: cut off, best (least squares) without neighbours, best with neighbours (the receiver's own, taps() in demod/gen_tables.py).
Printed for the worst position: self-interference below the signal; loss against a perfect matched filter; the same with two carriers 10 dB stronger at 1.05 and 1.10 x symbol rate on both sides."""
import os, sys; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/../../demod"); import gen_tables as G
b = float(sys.argv[1]) if len(sys.argv) > 1 else .05; es = float(sys.argv[2]) if len(sys.argv) > 2 else 16.; L = [int(v) for v in (sys.argv[3] if len(sys.argv) > 3 else "25,33,41,49,50").split(",")]
k = np.arange(-200, 201); f = (np.arange(8000) + .5) / 4000 - 1; E = (G.rrc(np.arange(-400, 401) / 2, b) ** 2).sum() / 2      # f in symbol rates, up to half the sample rate: beyond that the radio's own filters must have removed everything
def rc(u): u = abs(u); return np.where(u <= (1 - b) / 2, 1., np.where(u < (1 + b) / 2, .5 * (1 + np.cos(np.pi * (u - (1 - b) / 2) / b)), 0.))
def judge(C, t0):
    r = []
    for p in range(32):
        t = (np.arange(C.shape[1]) + t0(p)) / 2; y = C[p] @ G.rrc(t[:, None] - k[None], b); g = y[200] ** 2; own = (y ** 2).sum() - g; noise = 2 * E * (C[p] ** 2).sum() / 10 ** (es / 10); H = abs(np.exp(-2j * np.pi * f[:, None] * t[None]) @ C[p]) ** 2 * E / 4000
        r.append([10 * np.log10(own / g)] + [es + 10 * np.log10((own + noise + 10 * (H * (rc(f - d) + rc(f + d))).sum() * (d > 0)) / g) for d in (0, 1.05, 1.1)])
    return np.max(r, 0)
print(f"roll-off {b}, Es/N0 {es} dB\ntaps  filter                    self-interference    loss   neighbours +10 dB at 1.05    at 1.10")
for N in L:
    G.TAPS = N; mid = lambda p: p / 32 - (N - 1) / 2 - .5 + .5 / 32; cut = np.array([G.rrc((np.arange(N) + mid(p)) / 2, b) for p in range(32)]); cut = np.rint(cut * 2047 / abs(cut).max())
    for name, C in (("cut off", cut), ("best without neighbours", G.taps(b, 16., -99.)), ("best with neighbours", G.taps(b))): v = judge(C, mid); print(f"{N:4d}  {name:24s} {v[0]:10.1f} dB {v[1]:12.3f} dB {v[2]:12.3f} dB {v[3]:15.3f} dB", flush=True)
