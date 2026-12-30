#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Demodulator in VHDL whose output is blocked now and then: frames may be lost, but each one that comes out from first to last must be a frame that was sent, complete, and work must go on afterwards."""
import re, subprocess, tempfile; import numpy as np
from signals import *
D = H + "/../rtl/"; W = H + "/../../decoder/work/run_demod"; subprocess.run(["sh", H + "/fast.sh", "dvb_demod", H + "/run_demod.cpp", W, ""] + [D + f + ".vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_front dvb_header dvb_blind dvb_track dvb_soft dvb_symbols dvb_demod".split()], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
g = np.random.default_rng(5)
import sys; from concurrent.futures import ThreadPoolExecutor
def one(j):
    pls, F, x, o, sent, block, at = j
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/x"); r = subprocess.run([W, d + "/x", d + "/o", "4000"] + ([str(at), str(block)] if block else []), capture_output=True, text=True, check=True); q = np.fromfile(d + "/o.llr", np.int8); ev = [l.split() for l in open(d + "/o.frames") if l[0] in "fl"]
    start = None; whole = []; cut = 0; wrong = 0
    for v in ev:
        if v[0] == "first": cut += start is not None; start = int(v[1])
        elif start is None: wrong += 1
        else:
            b = (q[start:int(v[1]) + 1] < 0).astype(np.uint8); start = None; hit = [i for i, s in enumerate(sent) if len(b) == len(s) and np.mean(b != s) < .02]; wrong += not hit; whole += hit[:1]
    n = int(re.search(r"overruns (\d+)", r.stdout)[1]); ok = not wrong and whole == sorted(set(whole)) and F - 1 in whole
    return not ok, f"PLS {pls}, output blocked for {block} clocks: overruns {n}, frames {whole}, cut off {cut}, wrong {wrong}: {'good' if ok else 'BAD'}"
J = []
for pls, F, e in ((19, 14, 12.), (67, 20, 18.), (143, 8, 18.), (18, 14, 12.), (66, 20, 18.), (142, 8, 18.)):
    S = frames(pls, F); x = channel(S[0].ravel(), e, cfo=.01, ppm=20., pn=.001, seed=3); L = S[0].shape[1]; o = order(pls); sent = [np.asarray(b)[o] if len(np.asarray(b)) == len(o) else None for b in S[1]]
    for block in (0, 40000, 60000, 200000, 700000):
        for trial in range(1 if block == 0 else 3): J.append((pls, F, x, o, sent, block, int(g.integers(L * 80 * 2, L * 80 * (F - 5)))))
if len(sys.argv) > 1: J = [j for j in J if str(j[0]) in sys.argv[1:]]
bad = 0
with ThreadPoolExecutor(8) as ex:
    for b, t in ex.map(one, J): bad += b; print(t, flush=True)
print(bad, "bad runs"); sys.exit(bad != 0)
