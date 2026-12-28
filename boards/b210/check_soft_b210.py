#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The version with soft bits over USB (dvb_soft_b210.vhd), simulated at the speed of the radio: are the soft bits that the host gets exactly those of the C++ model, and the packets those that were sent?   check_soft_b210.py PLS[,PLS..] ES/N0 [frames=12] [clocks per sample=84]
Needs the model, and sim_b210_soft:  cd demod; CXX=clang++ OPT=-O2 sim/fast.sh dvb_rx_b210 ../boards/b210/sim_b210.cpp ../decoder/work/sim_b210_soft "" $(sim/files.sh soft) ../boards/b210/dvb_soft_b210.vhd"""
import os, subprocess, sys, tempfile; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); W = H + "/../../decoder/work/"; sys.path.insert(0, H + "/../../demod/sim"); from signals import frames, channel
P = [int(v) for v in sys.argv[1].split(",")]; e = float(sys.argv[2]); F = int(sys.argv[3]) if len(sys.argv) > 3 else 12; per = float(sys.argv[4]) if len(sys.argv) > 4 else 84
k = -(-F // len(P)); S = {p: frames(p, k) for p in P}; seq = [(p, i) for i in range(k) for p in P][:F]; s = np.concatenate([S[p][0][i] for p, i in seq]); sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    channel(s, e, cfo=.01, ppm=30., pn=.0015).tofile(d + "/x"); r = subprocess.run([W + "sim_b210_soft", d + "/x", d + "/o", str(int(per * 100)), "25", d + "/ts", d + "/soft"], capture_output=True, text=True); print(r.stdout.strip(), r.stderr.strip())
    L = [l.split() for l in open(d + "/o")]; soft = open(d + "/soft", "rb").read(); best = None
    D = int(5361 / per / 2)      # the receiver looks at a header for 5361 clocks, D symbols; what comes meanwhile still gets the old frequency, as in the model, and a few samples more do.  At higher speeds the corrections in every frame also come a few samples later
    for deaf, late, lag in ((c, a, b) for b in range(int(40 / per) + 2) for c in (D, max(D - 1, 0)) for a in range(int(40 / per) + 5)):
        subprocess.run([W + "model", d + "/x", d + "/m", f"deaf={deaf}", f"late={late}", f"lag={lag}"], check=True, capture_output=True); m = open(d + "/m.llr", "rb").read(); differ = sum(p != q for p, q in zip(soft, m)) + max(len(m) - len(soft), 0)
        if best is None or differ < best[0]: best = differ, 2 * deaf + late, len(m), lag      # after the signal the receiver goes on for a while with noise, the model stops with the file
got = [bytes.fromhex(l[6]) for l in L if l[1] == "1" and l[2] == "1"]; right = sum(b in sent for b in got); print(f"PLS {sys.argv[1]}, {e} dB: {len(L)} frames, {len(got)} called right, {right} exactly as sent; {best[0]} of the model's {best[2]} soft bits are different (new frequency {best[1]} samples late, corrections {best[3]})")
sys.exit(not got or right != len(got) or best[0] != 0 or not best[2])
