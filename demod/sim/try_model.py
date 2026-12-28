#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The demodulator model on a made-up channel, down to the decoded frames.   try_model.py PLS[,PLS..] ES/N0[,..] [frames=20] [cfo=0.01] [ppm=30] [pn=0.0015] [drift=0] [rms=1500] [seed=1] [nodec] [key=value for the model]
Several PLS codes: one frame of each in turn, `frames` in all."""
import os, subprocess, sys, tempfile, time; import numpy as np
from signals import *
a = [v for v in sys.argv[1:] if "=" not in v and v != "nodec"]; kw = {k: float(v) for k, v in (w.split("=") for w in sys.argv[1:] if "=" in w)}; F = int(kw.pop("frames", 20)); seed = int(kw.pop("seed", 1)); ori = bool(int(kw.pop("ori", 0))); ch = dict(cfo=.01, ppm=30., pn=.0015, drift=0., rms=1500.); ch.update({k: kw.pop(k) for k in list(kw) if k in ch})
P = [int(v) for v in a[0].split(",")]; B = os.path.dirname(os.path.abspath(__file__)) + "/../../decoder/work/model"; per = {p: -(-F // len(P)) for p in P}; S = {p: frames(p, per[p]) for p in P}; seq = [(p, i) for i in range(per[P[0]]) for p in P][:F]; s = np.concatenate([(ori_scale(p, S[p][0][i]) if ori else S[p][0][i]) for p, i in seq])
for e in map(float, a[1].split(",")):
    t0 = time.time(); x = channel(s, e, seed=seed, **ch)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/i"); r = subprocess.run([B, d + "/i", d + "/o"] + [f"{k}={v}" for k, v in kw.items()], capture_output=True, text=True); print(f"Es/N0 {e:5.1f} dB: {r.stdout.strip()} {r.stderr.strip()[-1500:]}"); R = read(d + "/o")
    ends = np.cumsum([0] + [T[p][3] for p, _ in seq]); res = {}
    for p, at, kq, fc, mt, q in R:
        j = int(np.argmin(abs(ends[:-1] + 1000 - at))); w, i = seq[j]; ok = w == p and abs(ends[j] + 1000 - at) < 30
        if not ok: print("   a frame that was not sent:", p, at, mt); continue
        c = S[p][1][i][order(p)]; ber = np.mean((q < 0) != c); L = np.abs(q.astype(float)) / 3; res.setdefault(p, []).append((i, j, q, ber, np.mean(np.log2(1 + np.exp(-np.where(c, -1, 1) * q / 3.)))))
    for p, v in res.items():
        q = np.array([z[2] for z in v]); f, rt, b, pi = M[p]; nm = {2: "QPSK", 3: "8PSK", 4: "16APSK", 5: "32APSK"}[b]; gm = G16[rt] if b == 4 else (G32[rt] if b == 5 else 2.85); line = f"   PLS {p} {nm} {f} {rt.replace('_', '/')}{' pilots' if pi else ''}: {len(v)} frames out (first: number {min(z[1] for z in v)}), bit errors before decoding {np.mean([z[3] for z in v]):.4f}, soft bits as good as at {equiv(b, 1 - np.mean([z[4] for z in v[len(v) // 3:]]), gm):.2f} dB with a perfect receiver"
        if "nodec" not in sys.argv: o, good, it, _ = decode(p, q); right = np.array([(o[n] == S[p][2][z[0]]).all() for n, z in enumerate(v)]); line += f"; decoded right {right.sum()}/{len(v)}, wrong but called right {int((good & ~right).sum())}, lost: {[v[n][1] for n in np.flatnonzero(~right)][:12]}"
        print(line, f"[{time.time() - t0:.0f} s]", flush=True)
