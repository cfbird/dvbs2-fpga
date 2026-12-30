#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""dvb_symbols with symbols at the speed of the radio (check_symbols.py waits after each one), and with symbols that are exactly zero where they hurt most: every soft bit as in the model, which is told how long the VHDL looks at one possible header (deaf).  The model does not know the 410 clocks for the header after a frame: a search that begins again there may start a little later in the VHDL.   check_pace.py"""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_symbols.cpp", W + "/run_symbols", "", *R], check=True, stderr=subprocess.DEVNULL)
def one(j):
    pls, F, e, pace, zeros = j; s = frames(pls, F)[0].ravel(); L = T[pls][3]
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        channel(s, e, cfo=.0015, ppm=20., pn=.0015, seed=pls).tofile(d + "/x"); subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1", "tu=100000"], check=True, capture_output=True); y = np.loadtxt(d + "/a.symbols", np.int16)
        if zeros:                                        # where the frames begin: from the model itself
            y.tofile(d + "/s"); subprocess.run([W + "/model", d + "/s", d + "/m", "open=1"], capture_output=True, check=True); q = [int(l.split()[3]) for l in open(d + "/m.frames")]
            for h in q:
                for k in zeros:
                    if h + 90 + k < len(y): y[h + 90 + k] = 0
        y.tofile(d + "/s"); m = subprocess.run([W + "/model", d + "/s", d + "/m", "open=1", f"deaf={5361 // pace}"], capture_output=True, text=True, check=True).stdout.strip(); v = subprocess.run([W + "/run_symbols", d + "/s", d + "/v", "0", str(pace)], capture_output=True, text=True, check=True).stdout.strip(); a, b = np.fromfile(d + "/m.llr", np.int8), np.fromfile(d + "/v", np.int8)
    n = min(len(a), len(b)); diff = int((a[:n] != b[:n]).sum()); bad = diff > 0 or len(a) != len(b) or len(a) == 0 or " 0 frame marks" not in v or "LOST" in v
    return bad, f"PLS {pls}, {e} dB, {pace} clocks per symbol, zeros at {zeros or 'no place'}: {'DIFFERENT' if bad else 'same'}: {len(a)} soft bits, {len(b)} from VHDL, {diff} different"
J = [(p, F, e, c, z) for p, F, e in ((18, 14, 6), (6, 14, 0), (142, 6, 9), (66, 14, 12), (19, 14, 10), (143, 6, 9)) for c in (41, 64) for z in ((), (1,), (1, 2, 3, 16, 32, 64), (127, 128), (128, 129))]
J += [(p, F, e, c, z) for p, F, e in ((19, 14, 10), (7, 14, 0), (143, 6, 9), (79, 10, 12), (99, 10, 14.5), (97, 5, 14.5)) for c in (20, 16) for z in ((), (1, 2, 3, 16, 32, 64))]
for p, F, e, _, _ in J: frames(p, F)
with ThreadPoolExecutor(8) as ex: Q = list(ex.map(one, J))
for _, t in Q: print(t)
print(sum(b for b, _ in Q), "of", len(Q), "runs different"); sys.exit(any(b for b, _ in Q))
