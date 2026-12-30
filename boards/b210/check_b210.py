#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The receiver as it sits in the B210 image, simulated with the host program's own reading code: do the packets come out as sent?   check_b210.py PLS[,PLS..] ES/N0 [frames] [clocks per sample]
Needs sim_b210:  cd demod; CXX=clang++ OPT=-O2 sim/fast.sh dvb_rx_b210 ../boards/b210/sim_b210.cpp ../decoder/work/sim_b210 "" $(sim/files.sh all) ../boards/b210/dvb_rx_b210.vhd
With 16APSK and 32APSK: ../decoder/work/sim_b210_apsk "-gAPSK=true -gFIFO_AB=14" instead, and SIM=sim_b210_apsk"""
import os, subprocess, sys, tempfile; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, H + "/../../demod/sim"); from signals import frames, channel
P = [int(v) for v in sys.argv[1].split(",")]; e = float(sys.argv[2]); F = int(sys.argv[3]) if len(sys.argv) > 3 else 12; per = float(sys.argv[4]) if len(sys.argv) > 4 else 84
k = -(-F // len(P)); S = {p: frames(p, k) for p in P}; seq = [(p, i) for i in range(k) for p in P][:F]; s = np.concatenate([S[p][0][i] for p, i in seq]); sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]
g = np.random.default_rng(1); ts = {g.integers(0, 256, 187, dtype=np.uint8).tobytes(): j for j in range((k + 2) * 64800 // 1504 + 10)}      # the packets signals.frames() sends
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    channel(s, e, cfo=.01, ppm=30., pn=.0015).tofile(d + "/x"); r = subprocess.run([H + "/../../decoder/work/" + os.environ.get("SIM", "sim_b210"), d + "/x", d + "/o", str(int(per * 100)), "25", d + "/ts"], capture_output=True, text=True, check=True); L = [l.split() for l in open(d + "/o")]; t = open(d + "/ts", "rb").read()
got = [bytes.fromhex(l[6]) for l in L if l[1] == "1" and l[2] == "1"]; pk = [ts.get(t[j + 1:j + 188], -1) for j in range(0, len(t), 188)]
print(r.stdout.strip(), r.stderr.strip()); print(f"PLS {sys.argv[1]}, {e} dB: {len(L)} frames, {len(got)} called right, {sum(b in sent for b in got)} exactly as sent; {len(pk)} packets, {sum(j >= 0 for j in pk)} exactly as sent, {'without a gap' if len(P) == 1 and pk and pk == list(range(pk[0], pk[0] + len(pk))) else 'order not checked' if len(P) > 1 else 'WITH GAPS'}")
sys.exit(not got or not all(b in sent for b in got) or not pk or -1 in pk)
