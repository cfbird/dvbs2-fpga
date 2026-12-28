#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""After rst in the middle of a signal or of noise the receiver must behave as after power-up: every soft bit the same.   check_restart.py [runs per case, default 12]"""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]; N = int(sys.argv[1]) if len(sys.argv) > 1 else 12
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_restart.cpp", W + "/run_restart", "", *R], check=True, stderr=subprocess.DEVNULL)
def symbols(d, name, s, e, cfo, seed):                    # through the model's front end
    channel(s, e, cfo=cfo, ppm=20., pn=.0015, seed=seed).tofile(f"{d}/{name}x"); subprocess.run([W + "/model", f"{d}/{name}x", f"{d}/{name}a", "dump=1", "tu=100000"], check=True, capture_output=True); np.loadtxt(f"{d}/{name}a.symbols", np.int16).tofile(f"{d}/{name}")
def one(j):
    before, pls, e, i = j; g = np.random.default_rng(1000 * i + pls); s = frames(pls, 4)[0].ravel(); L = T[pls][3]
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        symbols(d, "s", s, e, .0015, i); n = int(g.integers(3000, 3 * L)); b = frames(before, 4)[0].ravel()[:n] if before else np.zeros(n, complex); symbols(d, "b", b, e if before else -60, -.0014, i + 50); open(d + "/none", "wb").close()
        run = lambda b, o: int(subprocess.run([W + "/run_restart", d + b, d + "/s", d + o, "127"], capture_output=True, text=True, check=True).stdout.split()[0]); h0, h1 = run("/none", "/v0"), run("/b", "/v1"); a, c = np.fromfile(d + "/v0", np.int8), np.fromfile(d + "/v1", np.int8)
    return len(a) == len(c) and (a == c).all() and len(a) > 0, h0, h1
bad = 0
for before, pls, e in ((0, 19, 10), (0, 18, 6), (19, 19, 10), (18, 18, 6), (67, 66, 12), (18, 19, 3)):
    frames(pls, 4); before and frames(before, 4)
    with ThreadPoolExecutor(8) as ex: Q = list(ex.map(one, [(before, pls, e, i) for i in range(N)]))
    k = sum(not q[0] for q in Q); bad += k; print(f"after {'PLS %d' % before if before else 'noise'}, then PLS {pls} at {e} dB: {N - k} of {N} as after power-up; headers {Q[0][1]} after power-up, after the restart {sorted(q[2] for q in Q)}", flush=True)
print(bad, "runs different"); sys.exit(bad > 0)
