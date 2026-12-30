#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""General framing-integrity stress check on dvb_symbols: over random gaps, deep fades, header notches and mode changes (piloted, pilotless, 16/32APSK, dummy),
no frame may begin without ending or end without beginning, the next frame's first must come after the last one's last, and every emitted frame must have exact codeword length (16200 or 64800)."""
import os, subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *

W = H + "/../../decoder/work"
R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_symbols.cpp", W + "/run_symbols", "", *R], check=True, stderr=subprocess.DEVNULL)

def dummy_frame(seed=1):
    SOF = 0x18D2E82; SCR = 0x719D83C953422DFA
    hdr = np.empty(90, np.complex64)
    for k in range(90):
        b = ((SOF >> (25 - k)) & 1) if k < 26 else ((SCR >> (63 - (k - 26))) & 1)
        hdr[k] = np.exp(1j * ((np.pi / 4) * (1 + 2 * (k & 1)) + (np.pi if b else 0.0)))
    g = np.random.default_rng(seed)
    return np.concatenate([hdr, np.exp(1j * (np.pi / 4 + np.pi / 2 * g.integers(0, 4, 3240))).astype(np.complex64)])

def one(job):
    seed, pool, pace, stall, esn0 = job
    g = np.random.default_rng(seed)
    segs = []; n_frames = 14
    for i in range(n_frames):
        p = int(g.choice(pool))
        fr = dummy_frame(seed * 100 + i) if p == 0 else frames(p, n_frames)[0][i].copy()
        ev = int(g.integers(0, 6))
        if i >= 2 and ev == 0:                      # random gap (short to long) + phase jump
            gap = int(g.choice([20, 60, 150, 400, 900, 1200, 1500, 3000, 12000])) + int(g.integers(0, 90))
            segs.append(np.zeros(gap, np.complex64))
            fr = fr * np.exp(1j * g.uniform(0, 2 * np.pi))
        elif i >= 2 and ev == 1:                    # header notch (single missed header, signal stays on)
            fr[:90] = np.exp(2j * np.pi * g.random(90)).astype(np.complex64)
        elif i >= 2 and ev == 2:                    # partial fade covering header + part of payload / pilot 0
            fl = int(g.choice([120, 400, 1400, 1650, 2200]))
            a = int(g.integers(0, max(1, len(fr) - fl)))
            fr[a:a + fl] *= float(g.choice([0.0, 0.05, 0.15]))
        segs.append(fr)
    # Long trailing silence so any started frame finishes its header/tail before EOF
    segs.append(np.zeros(12000, np.complex64))
    sig = np.concatenate(segs)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        channel(sig, esn0, cfo=float(g.uniform(-.0014, .0014)), ppm=float(g.uniform(-20, 20)), pn=.0008, seed=seed).tofile(d + "/x")
        subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1", "tu=100000"], check=True, capture_output=True)
        np.loadtxt(d + "/a.symbols", np.int16).tofile(d + "/s")
        env = dict(os.environ, MARKS=d + "/marks")
        v = subprocess.run([W + "/run_symbols", d + "/s", d + "/v", str(stall), str(pace)], capture_output=True, text=True, check=True, env=env).stdout.strip()
        marks = [l.split() for l in open(d + "/marks")]
    err = []; opened = None; n_ok = 0
    for m in marks:
        if m[0] == "F":
            if opened is not None: err.append(f"nested F at {m[1]} while open at {opened}")
            opened = (int(m[1]), int(m[2]))
        elif m[0] == "L":
            if opened is None: err.append(f"L without F at {m[1]}")
            else:
                ln = int(m[1]) - opened[0] + 1; code = int(m[2]); want = 16200 if code <= 16 else 64800
                if code != opened[1] or ln != want: err.append(f"bad frame code {opened[1]}->{code} len {ln}!={want}")
                else: n_ok += 1
                opened = None
        elif m[0] == "E":
            if int(m[1]) != 0 or int(m[2]) != 0: err.append(f"EOF inframe={m[1]} bad={m[2]}")
    if "RUNS LOST" in v or " 0 frame marks" not in v: err.append("VHDL error: " + v)
    if n_ok == 0: err.append("0 complete frames")
    bad = bool(err)
    return bad, f"seed {seed:2d} pace {pace:2d} stall {stall:2d}% pool {pool}: {'BAD ' + '; '.join(err[:3]) if bad else 'good'} ({n_ok} whole frames, {v.split(',')[0]})"

PIL_POOL = (19, 59, 75, 79, 99, 107, 0)
MIX_POOL = (18, 19, 50, 59, 79, 99, 6, 0)
NP_POOL  = (18, 6, 50, 58)
JOBS = (
    [(10 + i, PIL_POOL, 16, (i % 3) * 10, 14.0) for i in range(6)]
    + [(20 + i, PIL_POOL, 20, (i % 3) * 10, 13.0) for i in range(4)]
    + [(30 + i, MIX_POOL, 41, (i % 3) * 10, 13.0) for i in range(6)]
    + [(40 + i, NP_POOL,  41, (i % 3) * 10,  7.0) for i in range(4)]
    + [(50 + i, MIX_POOL, 64, 20,           12.0) for i in range(4)]
)
for p in sorted({p for j in JOBS for p in j[1] if p != 0}): frames(p, 14)
with ThreadPoolExecutor(6) as ex: R = list(ex.map(one, JOBS))
for _, t in R: print(t)
bad = sum(b for b, _ in R)
print(f"{len(R) - bad}/{len(R)} framing stress runs clean ({bad} bad)")
sys.exit(bad != 0)
