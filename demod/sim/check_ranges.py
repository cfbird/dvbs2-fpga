#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""dvb_symbols in GHDL itself, which stops when a number leaves its range (the fast simulation goes on with the lowest bits), against the model.  About an hour and a half on a busy laptop.   check_ranges.py [PLS ..]"""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()] + [H + "/tb_symbols.vhd"]
def one(pls):
    s = frames(pls, 4)[0].ravel()
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        channel(s, 12., cfo=.0015, ppm=20., pn=.0015, seed=pls).tofile(d + "/x"); subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1"], check=True, capture_output=True); y = np.loadtxt(d + "/a.symbols", np.int16); y[3000::997] = 0; np.savetxt(d + "/s.txt", y, "%d"); y.tofile(d + "/s")
        subprocess.run([W + "/model", d + "/s", d + "/m", "open=1", f"deaf={5361 // 41}"], check=True, capture_output=True); a = np.fromfile(d + "/m.llr", np.int8)
        subprocess.run(["ghdl", "-a", "--std=93", "--workdir=" + d, *R], check=True, stderr=subprocess.DEVNULL); r = subprocess.run(["ghdl", "-r", "--std=93", "--workdir=" + d, "tb_symbols", f"-gFIN={d}/s.txt", f"-gFOUT={d}/o", "--ieee-asserts=disable"], capture_output=True, text=True, cwd=d); b = np.loadtxt(d + "/o", np.int8, ndmin=1)
    bad = r.returncode != 0 or len(a) == 0 or len(a) != len(b) or (a != b).any(); return bad, f"PLS {pls}: {'BAD' if bad else 'good'}: {len(a)} soft bits, {len(b)} from GHDL {(r.stdout + r.stderr).strip()[-300:]}"
P = [int(v) for v in sys.argv[1:]] or [18, 6, 142, 19]
for p in P: frames(p, 4)
with ThreadPoolExecutor(4) as ex: Q = list(ex.map(one, P))
for _, t in Q: print(t)
sys.exit(any(b for b, _ in Q))
