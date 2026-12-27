#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Layered min-sum decoder with the word lengths of the hardware (integers only).  model.py FRAME RATE ESN0,ESN0,.. [FRAMES] [key=value ..]   QPSK in noise.
Repeated groups in a layer: all connections of the layer read first, then each adds its CHANGE, so none is lost."""
import sys, time
import numpy as np
from codes import Code
class Dec:
    def __init__(s, c, llr=6, app=8, msg=6, norm=-1, iters=25, scale=3, clash="change"): s.c, s.llr, s.app, s.msg, s.norm, s.iters, s.scale, s.clash = c, llr, app, msg, norm, iters, scale, clash
    def quant(s, y, sig2):                                 # y: +-1/sqrt2 plus noise per component (sig2 = noise power per component)
        L = 2 * y / np.sqrt(2) / sig2; m = 2 ** (s.llr - 1) - 1; f = s.scale or m / (2.2 * 2 * .5 / sig2); return np.clip(np.rint(L * f), -m, m).astype(np.int16)
    def run(s, x):                                         # x: frames x n integers, positive = bit 0.  Returns decided bits, passes, "all checks right"
        c = s.c; A = c.group(x); F = len(x); ma, mm = 2 ** (s.app - 1) - 1, 2 ** (s.msg - 1) - 1; R = [np.zeros((len(l), F, 360), np.int16) for l in c.layers]; live = np.arange(F); out = np.zeros((F, c.n), np.uint8); its = np.full(F, s.iters); ok = np.zeros(F, bool); clean = np.zeros(F, int)
        for it in range(s.iters):
            for i, l in enumerate(c.layers):
                a0 = np.stack([np.roll(A[:, g], sh, 1) for g, sh in l]); d = len(l)
                if i == 0: a0[c.wrap, :, 0] = ma            # the connection that does not exist: certain and zero
                syn = np.logical_xor.reduce(a0 < 0, 0).any(1); Q = a0 - R[i]; a = np.minimum(abs(Q), mm); sg = Q < 0; ps = np.logical_xor.reduce(sg, 0)
                k = a.argmin(0); m1 = np.take_along_axis(a, k[None], 0)[0]; b = a.copy(); np.put_along_axis(b, k[None], 32000, 0); m2 = b.min(0)
                n1, n2 = ((m * int(s.norm * 16) + 8) >> 4 if s.norm > 0 else np.maximum(m - int(-s.norm), 0) for m in (m1, m2))      # norm < 0: offset
                new = np.where(np.arange(d)[:, None, None] == k, n2, n1); new = np.where(sg ^ ps, -new, new).astype(np.int16)
                if i == 0: new[c.wrap, :, 0] = 0
                D = new - R[i]; R[i] = new; flip = np.zeros(len(A), bool)
                for j, (g, sh) in enumerate(l):
                    old = A[:, g].copy(); A[:, g] = np.clip(old + np.roll(D[j], -sh, 1), -ma, ma) if s.clash == "change" else np.clip(np.roll(np.clip(Q[j], -ma, ma) + new[j], -sh, 1), -ma, ma); flip |= ((A[:, g] < 0) != (old < 0)).any(1)
                clean = np.where(syn | flip, 0, clean + 1); stop = clean == c.q      # q layers in a row found right and nothing changed: every check holds
                if stop.any(): out[live[stop]] = c.ungroup((A[stop] < 0).astype(np.uint8)); its[live[stop]] = it + 1; ok[live[stop]] = True; A = A[~stop]; R = [r[:, ~stop] for r in R]; live = live[~stop]; clean = clean[~stop]
                if not len(live): return out, its, ok
        out[live] = c.ungroup((A < 0).astype(np.uint8)); return out, its, ok
def trial(c, dec, esn0, F, seed=1):
    g = np.random.default_rng(seed); u = g.integers(0, 2, (F, c.k), dtype=np.uint8); x = c.encode(u); s2 = 10 ** (-esn0 / 10) / 2; y = (1 - 2. * x) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal(x.shape); o, it, ok = dec.run(dec.quant(y, s2)); e = (o[:, :c.k] != u).sum(1); t = {"8_9": 8, "9_10": 8, "2_3": 10, "5_6": 10}.get(c.name.split()[1], 12) if c.n == 64800 else 12; return (e > t).mean(), (e > 0).mean(), e.sum() / u.size, it.mean()
if __name__ == "__main__":
    a = [v for v in sys.argv[1:] if "=" not in v]; kw = {k: (v if k == "clash" else float(v) if k in ("norm", "scale") else int(v)) for k, v in (w.split("=") for w in sys.argv[1:] if "=" in w)}; c = Code(a[0], a[1]); F = int(a[3]) if len(a) > 3 else 200
    for e in a[2].split(","): t = time.time(); f, f0, b, i = trial(c, Dec(c, **kw), float(e), F); print(f"{c.name} Es/N0 {float(e):5.2f} dB {kw}: lost after BCH {100 * f:5.1f} % (with any error {100 * f0:5.1f} %), bit errors {b:.1e}, {i:.1f} passes, {time.time() - t:.0f} s", flush=True)
