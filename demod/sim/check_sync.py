#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Frame search in VHDL against the model, and how often it finds a header or something that is none.   check_sync.py"""
import subprocess, sys, tempfile; import numpy as np
from signals import *
W = H + "/../../decoder/work"; subprocess.run(["sh", H + "/fast.sh", "dvb_sync", H + "/run_sync.cpp", W + "/run_sync", "", H + "/../rtl/dvb_sync.vhd"], check=True, stderr=subprocess.DEVNULL); bad = 0
for pls, F, esn0, cfo, gap in ((19, 40, 10, .01, 0), (5, 12, -2.5, .025, 7), (143, 12, 6, -.025, 0), (19, 40, 0, .02, 30), (230, 40, 3, 0, 0)):
    s = frames(pls, F)[0].ravel(); x = channel(s, esn0, cfo=cfo, ppm=30.)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/b"); subprocess.run([W + "/model", d + "/b", d + "/o", "dump=1"], capture_output=True, check=True); r = subprocess.run([W + "/run_sync", d + "/o.sync", str(gap)], capture_output=True, text=True); bad += r.returncode != 0; y = np.loadtxt(d + "/o.sync", int)
    L = T[pls][3]; h = np.flatnonzero(y[:, 4]); q = (h - 89 - 1000 + 60) % L - 60; j = (h - 89 - 1000 + 60) // L; near = abs(q) < 60; late = h > 6000; true = set(j[near & late]); n = len([i for i in range(F) if 1000 + i * L + 89 > 6000])
    print(f"PLS {pls}, Es/N0 {esn0} dB, offset {cfo}: {r.stdout.strip()}; headers found {len(true)} of {n}, elsewhere {np.sum(late & ~near) / (len(y) - 6000):.5f} per symbol")
sys.exit(bool(bad))
