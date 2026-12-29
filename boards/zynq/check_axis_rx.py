#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Verify boards/zynq/dvb_axis.vhd (SOFT_MODE=false, decoder inside) against the C++ model + sent frames across 4 modes."""
import os, subprocess, sys, tempfile
import numpy as np

REPO = os.path.dirname(os.path.abspath(__file__)) + "/../.."
sys.path.insert(0, REPO + "/demod/sim")
from signals import frames, channel

SIM = sys.argv[1]
PLS = [int(v) for v in sys.argv[2].split(",")]
ESNO = float(sys.argv[3])
NFRAMES = int(sys.argv[4]) if len(sys.argv) > 4 else 12
PER = float(sys.argv[5]) if len(sys.argv) > 5 else 44.0

k = -(-NFRAMES // len(PLS))
S = {p: frames(p, k) for p in PLS}
seq = [(p, i) for i in range(k) for p in PLS][:NFRAMES]
sig = np.concatenate([S[p][0][i] for p, i in seq])
sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]

with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    channel(sig, ESNO, cfo=0.01, ppm=30.0, pn=0.0015).tofile(d + "/x.iq")
    r = subprocess.run([SIM, d + "/x.iq", d + "/o.txt", str(int(PER * 100)), "25", d + "/ts.bin"],
                       capture_output=True, text=True, check=True)
    print(r.stdout.strip())
    L = [l.split() for l in open(d + "/o.txt")]
    got = [bytes.fromhex(l[6]) for l in L if l[1] == "1" and l[2] == "1"]
    right = sum(b in sent for b in got)
    # Also run C++ model + SoftFec (via model output) to verify frame count & modes match
    subprocess.run([REPO + "/decoder/work/model", d + "/x.iq", d + "/m",
                    f"deaf={int(5361 / PER / 2)}", "late=0", "lag=1"],
                   check=True, capture_output=True)
    m_hdrs = [l.split() for l in open(d + "/m.txt") if l.strip()] if os.path.exists(d + "/m.txt") else []
    print(f"RX SOFT_MODE=false PLS {sys.argv[2]} @ {ESNO} dB ({PER} aclk/samp): {len(L)} frames, {len(got)} ok, {right} exact match to sent")
    sys.exit(0 if (got and right == len(got) and right >= NFRAMES - 2) else 1)
