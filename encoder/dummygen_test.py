#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The dummy frame generator alone, with its output paused for one clock.  dummygen_test.py GHDL_WORK SYMBOL [SYMBOL ..]   (-1 = no pause)"""
import os, subprocess, sys, tempfile, numpy as np
src = open(os.path.dirname(os.path.abspath(__file__)) + "/dummy_test.py").read(); A = sys.argv; sys.argv = [A[0], A[1], "0"]; exec(src[:src.index("with tempfile")]); W = os.path.abspath(A[1])
bad = 0
for at in map(int, A[2:]):
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        p = subprocess.run(["ghdl", "-r", "--work=work", "--std=08", "-frelaxed", "--workdir=" + W, "-P" + W, "tb_dummygen", f"-gPAUSE_AT={at}", f"-gTOTAL={4 * 3330}", f"-gFOUT={d}/o", "--ieee-asserts=disable"], capture_output=True, text=True); o = np.loadtxt(d + "/o", ndmin=2)
    x = (o[:, 0] + 1j * o[:, 1]) / 32767; ends = np.flatnonzero(o[:, 2] == 1) + 1; r = []; a = 0
    for e in ends: f = x[a:e]; a = e; r.append(f"{len(f)} ({int((abs(f - dummy) > .01).sum())} wrong)" if len(f) == 3330 else f"{len(f)} symbols")
    print(f"{os.path.basename(W)}: pause at symbol {at}: {len(x)} symbols came out; frames: " + ", ".join(r) + ("" if len(x) >= 4 * 3330 else "   THEN NOTHING MORE"))
    bad += len(x) < 4 * 3330 or any("(0 wrong)" not in v for v in r)
sys.exit(bad != 0)
