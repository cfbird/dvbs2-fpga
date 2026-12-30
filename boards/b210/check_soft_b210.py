#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The version with soft bits over USB (dvb_soft_b210.vhd), simulated at the speed of the radio: are the soft bits that the host gets exactly those of the C++ model, and the packets those that were sent?   check_soft_b210.py PLS[,PLS..] ES/N0 [frames=12] [clocks per sample=84] [gaps]
Optional 'gaps': inserts a notched header (single missed header), a short gap (1200 syms -> background jump), and long noise (50000 syms -> re-acquisition with timing leak) to check bit-exact closed-loop alignment across all transitions.
Needs the model, and sim_b210_soft:  cd demod; CXX=clang++ OPT=-O2 sim/fast.sh dvb_rx_b210 ../boards/b210/sim_b210.cpp ../decoder/work/sim_b210_soft "" $(sim/files.sh soft) ../boards/b210/dvb_soft_b210.vhd"""
import os, subprocess, sys, tempfile; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); W = H + "/../../decoder/work/"; sys.path.insert(0, H + "/../../demod/sim"); from signals import frames, channel
P = [int(v) for v in sys.argv[1].split(",")]; e = float(sys.argv[2]); F = int(sys.argv[3]) if len(sys.argv) > 3 else 12; per = float(sys.argv[4]) if len(sys.argv) > 4 else 84; gaps = len(sys.argv) > 5 and sys.argv[5] == "gaps"
k = -(-F // len(P)); S = {p: frames(p, k) for p in P}; seq = [(p, i) for i in range(k) for p in P][:F]; sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]
if gaps:
    g = np.random.default_rng(7)
    b1 = [S[p][0][i].copy() for p, i in seq[:max(5, F // 3)]]
    if len(b1) >= 4: b1[3][:90] = np.exp(2j * np.pi * g.random(90))
    n1 = len(b1); n2 = max(4, (F - n1) // 2)
    b2 = [S[p][0][i] * np.exp(1j * 1.23) for p, i in seq[n1:n1 + n2]]
    b3 = [S[p][0][i] * np.exp(1j * 2.45) for p, i in seq[n1 + n2:]]
    s = np.concatenate(b1 + [np.zeros(1200)] + b2 + [np.zeros(50000)] + b3 + [np.zeros(300)])
else:
    s = np.concatenate([S[p][0][i] for p, i in seq])
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    channel(s, e, cfo=.01, ppm=30., pn=.0015).tofile(d + "/x"); r = subprocess.run([W + "sim_b210_soft", d + "/x", d + "/o", str(int(round(per * 100))), "25", d + "/ts", d + "/soft"], capture_output=True, text=True, check=True); print(r.stdout.strip(), r.stderr.strip())
    L = [l.split() for l in open(d + "/o")]; soft = open(d + "/soft", "rb").read(); best = None
    D = int(5361 / per / 2)      # the receiver looks at a header for 5361 clocks, D symbols; coarse & fine frequency changes and timing leak all fire at fixed symbols, with only front-end pipeline lag
    for lag in range(int(40 / per) + 3):
        for deaf in (D, max(D - 1, 0), D + 1):
            subprocess.run([W + "model", d + "/x", d + "/m", f"deaf={deaf}", "late=0", f"lag={lag}"], check=True, capture_output=True); m = open(d + "/m.llr", "rb").read(); differ = sum(p != q for p, q in zip(soft, m)) + max(len(m) - len(soft), 0)
            if best is None or differ < best[0]: best = differ, deaf, len(m), lag      # after the signal the receiver goes on for a while with noise, the model stops with the file
            if differ == 0: break
        if best and best[0] == 0: break
got = [bytes.fromhex(l[6]) for l in L if l[1] == "1" and l[2] == "1"]; right = sum(b in sent for b in got); print(f"PLS {sys.argv[1]}, {e} dB{' (gaps)' if gaps else ''}: {len(L)} frames, {len(got)} called right, {right} exactly as sent; {best[0]} of the model's {best[2]} soft bits are different (deaf {best[1]}, lag {best[3]})")
sys.exit(not got or right != len(got) or best[0] != 0 or not best[2])
