#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Verify boards/zynq/dvb_axis.vhd (SOFT_MODE=true) against the C++ model across multiple modes (QPSK, 8PSK, 16APSK, 32APSK)."""
import os, subprocess, sys, tempfile
import numpy as np

REPO = os.path.dirname(os.path.abspath(__file__)) + "/../.."
SCRATCH = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, REPO + "/demod/sim")
from signals import frames, channel

SIM = sys.argv[1]
PLS = [int(v) for v in sys.argv[2].split(",")]
ESNO = float(sys.argv[3])
NFRAMES = int(sys.argv[4]) if len(sys.argv) > 4 else 12
PER = float(sys.argv[5]) if len(sys.argv) > 5 else 24.0  # aclk cycles per sample

k = -(-NFRAMES // len(PLS))
S = {p: frames(p, k) for p in PLS}
seq = [(p, i) for i in range(k) for p in PLS][:NFRAMES]
sig = np.concatenate([S[p][0][i] for p, i in seq])
sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]

with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    channel(sig, ESNO, cfo=0.01, ppm=30.0, pn=0.0015).tofile(d + "/x.iq")
    r = subprocess.run([SIM, d + "/x.iq", d + "/o.txt", str(int(PER * 100)), "25", d + "/ts.bin", d + "/soft.bin"],
                       capture_output=True, text=True, check=True)
    print(r.stdout.strip())
    L = [l.split() for l in open(d + "/o.txt")]
    soft = open(d + "/soft.bin", "rb").read()
    best = None
    for late, lag in ((0, b) for b in range(int(60 / PER) + 3)):
        subprocess.run([REPO + "/decoder/work/model", d + "/x.iq", d + "/m",
                        f"deaf={int(5361 / PER / 2)}", f"late={late}", f"lag={lag}"],
                       check=True, capture_output=True)
        m = open(d + "/m.llr", "rb").read()
        differ = sum(p != q for p, q in zip(soft, m)) + max(len(m) - len(soft), 0)
        if best is None or differ < best[0]:
            best = (differ, late, len(m), lag)
    got = [bytes.fromhex(l[6]) for l in L if l[1] == "1" and l[2] == "1"]
    right = sum(b in sent for b in got)
    print(f"PLS {sys.argv[2]} @ {ESNO} dB ({PER} aclk/samp): {len(L)} frames, {len(got)} ok, {right} exact match to sent; "
          f"{best[0]} / {best[2]} soft bits differ vs C++ model (late={best[1]}, lag={best[3]})")
    sys.exit(0 if (got and right == len(got) and best[0] == 0 and best[2] > 0) else 1)
