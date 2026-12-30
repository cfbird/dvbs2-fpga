#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Front end in VHDL against the model, symbol by symbol.   check_front.py [samples=20000]     Short frames in noise, levels from very weak to clipping, frequency and clock errors, input pauses, 1, 5 and 25 (or 10) lanes."""
import os, re, subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; N = int(dict(v.split("=") for v in sys.argv[1:]).get("samples", 200000)); s = frames(19, 14)[0].ravel()
def one(j):
    esn0, cfo, ppm, rms, fcw, gap, lanes, leak = j; x = channel(s, esn0, cfo=cfo, ppm=ppm, rms=rms, seed=int(rms) + gap + leak)[:N]
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/b"); subprocess.run([W + "/model", d + "/b", d + "/o", "dump=1", f"fcw={fcw}", "tu=10000", f"leak={leak}"], capture_output=True, check=True)
        r = subprocess.run([f"{W}/run_front{lanes}", d + "/b", d + "/v", str(fcw), str(gap), str(leak)], capture_output=True, text=True)
        m = np.loadtxt(d + "/o.symbols", int); v = np.loadtxt(d + "/v", int); n = min(len(m), len(v)); bad = int((m[:n] != v[:n]).any(1).sum()); p = np.mean((m[-2000:] ** 2).sum(1)) / 2 ** 18
    return bad or r.returncode != 0 or abs(len(m) - len(v)) > 1, f"Es/N0 {esn0} dB, offset {cfo}, {ppm} ppm, level {rms}, frequency word {fcw}, pauses {gap}, {lanes} lanes, leak {leak}: {len(v)} symbols ({len(m)} in the model), {bad} different; level {p:.2f} {r.stdout.strip()} {r.stderr[-300:]}"
J = [(10, .01, 30, 1500, 0, 0, 5, 0), (10, .01, 30, 1500, 21474836, 0, 5, 0), (-2.5, .025, -50, 1500, 50000000, 0, 5, 0), (3, -.02, 200, 100, -40000000, 0, 5, 0), (20, 0, -200, 15000, 0, 0, 5, 0), (10, .005, 30, 32000, 5, 0, 5, 0), (30, 0, 0, 30, 0, 0, 5, 0), (3, .01, 60, 1500, 21474836, 70, 5, 0), (3, .01, 60, 1500, 21474836, 0, 1, 0), (3, .01, 60, 1500, 21474836, 0, 25, 0), (-2.5, .025, -50, 1500, 50000000, 0, 5, 1), (3, -.02, 200, 100, -40000000, 70, 5, 1)]
TAPS = int(re.search(r"TAPS = (\d+)", open(H + "/../tables.h").read())[1]); FAST = {25: 25, 50: 10}[TAPS]; J = [j[:6] + (FAST if j[6] == 25 else j[6],) + j[7:] for j in J]
for l in (1, 5, FAST): subprocess.run(["sh", H + "/fast.sh", "dvb_front", H + "/run_front.cpp", f"{W}/run_front{l}", f"-gLANES={l}", *[f"{H}/../rtl/{f}.vhd" for f in ("dvb_demod_pkg", "cordic_rot", "dvb_front")]], check=True, stderr=subprocess.DEVNULL)
with ThreadPoolExecutor(8) as ex: R = list(ex.map(one, J))
for _, t in R: print(t)
print(sum(bool(b) for b, _ in R), "of", len(R), "runs with a difference"); sys.exit(any(b for b, _ in R))
