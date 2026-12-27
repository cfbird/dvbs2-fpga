#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""How fast and how surely the model gets going: many starts with random frequency, clock, phase and noise.   start_model.py PLS ES/N0 [starts=200] [frames=12]
A start is good when the soft bits of a frame agree with what was sent about as well as the noise allows."""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); a = [v for v in sys.argv[1:] if "=" not in v]; n = int(kw.get("starts", 200)); F = int(kw.get("frames", 12))
for pls, e in zip(a[0::2], map(float, a[1::2])):
    pls = int(pls); S = frames(pls, F); s = S[0].ravel(); L = T[pls][3]; o = order(pls); b = T[pls][0]; g = np.random.default_rng(1); par = [(g.uniform(-.025, .025), g.uniform(-60, 60), i) for i in range(n)]
    sg = 10 ** (-e / 20); w = (g.standard_normal(200000) + 1j * g.standard_normal(200000)) / np.sqrt(2) * sg; limit = None
    def one(q):
        cfo, ppm, seed = q; x = channel(s, e, cfo=cfo, ppm=ppm, pn=.0015, seed=seed + 10)
        with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
            x.tofile(d + "/i"); subprocess.run([W, d + "/i", d + "/o"], capture_output=True); r = np.ones(F)
            for p, at, kq, fc, mt, q in read(d + "/o"):
                j = round((at - 1000) / L)
                if 0 <= j < F and p == pls and abs(at - 1000 - j * L) < 60: r[j] = np.mean((q < 0) != S[1][j][o])
        return r
    W = H + "/../../decoder/work/model"
    with ThreadPoolExecutor(14) as ex: R = np.array(list(ex.map(one, par)))
    ber = np.median(R[:, -2]); good = R < ber * 1.25 + .004; first = np.array([np.argmax(v) if v.any() else F for v in good]); after = [int((~v[f:F - 1]).sum()) for v, f in zip(good, first)]
    print(f"PLS {pls}, Es/N0 {e} dB, {n} starts within +-2.5 %: bit errors before decoding {ber:.3f}; first good frame: " + ", ".join(f"{k}: {np.sum(first == k)}" for k in range(F + 1) if np.sum(first == k)) + f"; bad frames after the first good one: {sum(after)} of {int(sum(F - 1 - f for f in first))}", flush=True)
