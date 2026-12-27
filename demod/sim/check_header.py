#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Header decoder in VHDL against the model, on headers and on false alarms, and how often the PLS code is right.   check_header.py"""
import subprocess, sys, tempfile; import numpy as np
from signals import *
W = H + "/../../decoder/work"; subprocess.run(["sh", H + "/fast.sh", "dvb_header", H + "/run_header.cpp", W + "/run_header", "", *[f"{H}/../rtl/{f}.vhd" for f in ("dvb_demod_pkg", "cordic_rot", "dvb_header")]], check=True); bad = 0
def header(pls):                                           # 90 symbols of any PLS code, from the text of the standard
    G = [0x90AC2DDD, 0x55555555, 0x33333333, 0x0F0F0F0F, 0x00FF00FF, 0x0000FFFF, 0xFFFFFFFF]; t = 0
    for i in range(7): t ^= G[i] if pls >> (7 - i) & 1 else 0
    b = [0x18D2E82 >> (25 - k) & 1 for k in range(26)] + [(t >> (31 - k // 2) & 1) ^ (k & pls & 1) ^ (0x719D83C953422DFA >> (63 - k) & 1) for k in range(64)]
    s = (1 - 2 * np.array(b)) / np.sqrt(2) * np.where(np.arange(90) % 2, -1 + 1j, 1 + 1j); s[26:] *= 1j if pls & 128 else 1; return s
for p in (19, 5, 143, 230, 57, 137): assert abs(frames(p, 2)[0][0][:90] - header(p)).max() < 1e-3, ("not as GNU Radio has it", p)
g = np.random.default_rng(3)
for e, search, cfo in ((10, 1, .025), (0, 1, .025), (-2.5, 1, .025), (0, 0, .0015), (-2.5, 0, .0015)):
    n = 1500 if search else 6000; code = g.integers(0, 256, n); k = np.arange(90); s = np.array([header(c) for c in code]) * np.exp(2j * np.pi * (g.uniform(-cfo, cfo, (n, 1)) * k + g.random((n, 1)))); N = 10 ** (-e / 10); r = (s + np.sqrt(N / 2) * (g.standard_normal(s.shape) + 1j * g.standard_normal(s.shape))) * 64 / np.sqrt(1 + N)
    r = np.clip(np.rint(np.stack([r.real, r.imag], -1)), -256, 255).astype(np.int16)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        r.tofile(d + "/b"); subprocess.run([W + "/model", d + "/b", d + "/o", f"headers={1 + search}"], check=True, stdout=subprocess.DEVNULL); q = subprocess.run([W + "/run_header", d + "/o.headers"], capture_output=True, text=True); bad += q.returncode != 0
        o = np.loadtxt(d + "/o.headers", int); pls = o[:, 181]; like = 20 * o[:, 183] / (o[:, 184] * 434.)
    print(f"{'any frequency within' if search else 'frequency within'} {cfo}, Es/N0 {e} dB: {q.stdout.strip()}; wrong PLS code {np.sum(pls != code)} of {n}; likeness {np.percentile(like, 1):.1f} (1 %) .. {np.median(like):.1f} (middle)")
r = np.rint(g.standard_normal((3000, 90, 2)) * 45).clip(-256, 255).astype(np.int16)
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    r.tofile(d + "/b"); subprocess.run([W + "/model", d + "/b", d + "/o", "headers=2"], check=True, stdout=subprocess.DEVNULL); q = subprocess.run([W + "/run_header", d + "/o.headers"], capture_output=True, text=True); bad += q.returncode != 0; o = np.loadtxt(d + "/o.headers", int); like = 20 * o[:, 183] / (o[:, 184] * 434.); print(f"noise only: {q.stdout.strip()}; likeness {np.median(like):.1f} (middle), {np.percentile(like, 99):.1f} (99 %), most {like.max():.1f}")
sys.exit(bool(bad))
