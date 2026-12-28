#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The decoder in software (soft_fec.hpp) against the models of the hardware decoder: the same bytes, flags, corrected bits and passes, also in frames that are too noisy.   check_soft.py [short|normal|all] [FRAMES per code] [seed]
Then the time it takes."""
import os, subprocess, sys, tempfile; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, H + "/.."); from gen_pkg import codes, ORDER; from model import Dec; from bch import Bch, prbs, crc8
which = sys.argv[1] if len(sys.argv) > 1 else "short"; F = int(sys.argv[2]) if len(sys.argv) > 2 else 8; g = np.random.default_rng(int(sys.argv[3]) if len(sys.argv) > 3 else 1); P = H + "/../work/run_soft"; os.makedirs(H + "/../work", exist_ok=True); bad = tot = 0; seen = dict(sent=0, fixed=0, refused=0, false=0)
subprocess.run(["g++", "-std=c++17", "-O3", "-march=native", "-Wall", "-Wno-misleading-indentation", "-o", P, H + "/run_soft.cpp"], check=True)
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    for ci, c in enumerate(codes("all")):
        if which not in ("all", c.name.split()[0]): continue
        b = Bch(*c.name.split(), c.k); raw = g.integers(0, 256, (F, b.k // 8), dtype=np.uint8); X = []; r_ = c.k / c.n
        for i in range(F): raw[i, 9] = crc8(raw[i, :9]); X.append(b.encode(np.unpackbits(raw[i] ^ prbs(b.k // 8))))
        x = c.encode(np.array(X)); off = np.linspace(-1.2, .8, F)[:, None]; s2 = 10 ** (-(10 * np.log10(2 ** (2 * r_) - 1) + (.6 if r_ < .8 else .9) + off) / 10) / 2; q = Dec(c).quant((1 - 2. * x) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal(x.shape), s2)
        most = np.full(F, 25)
        for i in range(1, F, 3): most[i] = 0; q[i] = np.where(x[i], -9, 9); q[i, g.choice(c.k, (0, 1, b.t - 1, b.t, b.t + 1, 30)[(ci + i // 3) % 6], replace=False)] *= -1      # without LDPC passes, so that the BCH code has something to do ..
        for i in range(2, F, 3): q[i] = g.integers(-31, 32, c.n)                                                              # .. and frames with nothing in them
        y = np.zeros((F, c.n), np.uint8); it, lok = np.zeros(F, int), np.zeros(F, bool)
        for n in (0, 25): w = most == n; y[w], it[w], lok[w] = Dec(c, iters=n).run(q[w].astype(np.int16))
        f = open(T + "/i", "wb"); want = []
        for i in range(F):
            z, ok, cnt = b.decode(y[i, :c.k]); o = np.packbits(z[:b.k]) ^ prbs(b.k // 8); want.append(f"{int(lok[i])} {int(ok)} {int(crc8(o[:10]) == 0)} {cnt} {it[i]} {o.tobytes().hex()}"); same = (o == raw[i]).all(); seen["sent"] += bool(ok and same); seen["fixed"] += bool(ok and cnt); seen["refused"] += not ok; seen["false"] += bool(ok and not same)
            bps = 2 + i % 4; t = q[i]
            if bps > 2: cols = [(0, 1, 2), (2, 1, 0), (1, 0, 2)][ORDER.get(c.name.split()[1], 0)] if bps == 3 else range(bps); t = q[i].reshape(bps, -1)[list(cols)].T.ravel()
            f.write(bytes([ci, bps, most[i]]) + t.astype(np.int8).tobytes())
        f.close(); r = subprocess.run([P, T + "/i", T + "/o"]); L = open(T + "/o").read().split("\n")[:-1]; n = sum(p != w for p, w in zip(L, want)) + abs(len(L) - F) + (r.returncode != 0); bad += n; tot += F; print(f"{c.name}: {F} frames, {n} different from the models", flush=True)
    print(f"{tot} frames ({seen['sent']} as sent, {seen['fixed']} repaired by the BCH code, {seen['refused']} refused, {seen['false']} wrong but called right), {bad} different from the models")
    subprocess.run([P, T + "/i", T + "/o", "50"])
sys.exit(bad > 0 or not tot)
