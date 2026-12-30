#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Bursts with noise between them (long, short and hardly any), at the speed of the radio: dvb_symbols (VHDL) against the model, every soft bit, and how many frames each burst loses at its start.   check_burst.py [quick]
The receiver has to find every burst anew.  While it looks at one possible header (5361 clocks) it is blind for others, apart from the strongest one, which it notes and looks at next."""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_symbols.cpp", W + "/run_symbols", "", *R], check=True, stderr=subprocess.DEVNULL)
F, B = 4, 4                                                # frames in a burst, bursts in a run
def one(j):
    pls, e, pace, seed = j; g = np.random.default_rng(seed); S = frames(pls, F * B)[0]; L = T[pls][3]; x = []; at = []; n = 0
    for b in range(B):
        gap = int(g.choice([200, 700, 1500, 9000, 25000])) + int(g.integers(0, 90)); f = S[b * F:(b + 1) * F].ravel() * np.exp(1j * g.uniform(0, 6.28)); x += [np.zeros(gap), f]; at.append(n + gap); n += gap + len(f)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        channel(np.concatenate(x + [np.zeros(300)]), e, cfo=float(g.uniform(-.0015, .0015)), ppm=float(g.uniform(-20, 20)), pn=.0005, seed=seed).tofile(d + "/x")
        subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1", "tu=100000"], check=True, capture_output=True); np.loadtxt(d + "/a.symbols", np.int16).tofile(d + "/s")
        subprocess.run([W + "/model", d + "/s", d + "/m", "open=1", f"deaf={5361 // pace}"], check=True, capture_output=True)
        v = subprocess.run([W + "/run_symbols", d + "/s", d + "/v", "0", str(pace)], capture_output=True, text=True, check=True).stdout
        a, b = np.fromfile(d + "/m.llr", np.int8), np.fromfile(d + "/v", np.int8); q = [int(l.split()[3]) for l in open(d + "/m.frames")]
    k = min(len(a), len(b)); diff = int((a[:k] != b[:k]).sum()); nv = int(v.split(" frames,")[0].split()[-1]); bad = diff > 0 or len(a) != len(b) or nv != len(q) or not q or "LOST" in v
    lost = [F - sum(any(abs(h - 1000 - s - i * L) < 60 for h in q) for i in range(F)) for s in at]      # 1000: symbols before the signal
    gaps = [at[0]] + [at[b] - at[b - 1] - F * L for b in range(1, B)]
    return bad, f"PLS {pls}, {e} dB, {pace} clocks per symbol, start {seed}: {'DIFFERENT' if bad else 'same'}: {len(q)} frames, {nv} from VHDL, {diff} of {len(a)} soft bits different; frames lost after gaps of " + ", ".join(f"{g_}: {l}" for g_, l in zip(gaps, lost))
J = [(p, e, c, s) for p, e, C in ((19, 8, (16, 28, 41)), (59, 12, (16, 28, 41)), (79, 14, (16, 28)), (99, 17, (16, 28)), (17, 6, (16, 28)), (18, 3, (41, 64)), (7, 0, (20, 41))) for c in C for s in range(1 if "quick" in sys.argv else 5)]
for p in {j[0] for j in J}: frames(p, F * B)
with ThreadPoolExecutor(8) as ex: Q = list(ex.map(one, J))
for _, t in Q: print(t)
print(sum(b for b, _ in Q), "of", len(Q), "runs different"); sys.exit(any(b for b, _ in Q))
