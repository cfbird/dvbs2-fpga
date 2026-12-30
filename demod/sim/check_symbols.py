#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Frame search, header, phase, frequency, level and soft bits in VHDL against the model: every soft bit and the frequency word.   check_symbols.py [quick]
Symbols come from the model's front end; nothing is fed back to it, so the carrier stays near one of the search steps."""
import subprocess, sys, tempfile; import numpy as np
from concurrent.futures import ThreadPoolExecutor
from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_symbols.cpp", W + "/run_symbols", "", *R], check=True, stderr=subprocess.DEVNULL)
def one(j):
    pls, F, e, cfo, stall, cut = j[:6]; gone, force = (j[6:] + (0, 0))[:2]; per = -(-F // len(pls)); s = np.concatenate([frames(p, per)[0][i] for i in range(per) for p in pls][:F])
    if cut: s = s.copy(); a = int(len(s) * .4); s[a:a + cut] = 0                          # the signal is gone for a while
    if gone: s = s.copy(); a = sum(T[pls[i % len(pls)]][3] for i in range(gone)); s[a:a + 90] = np.exp(2j * np.pi * np.random.default_rng(1).random(90))      # one header gone
    if force: s = s.copy(); a = sum(T[pls[i % len(pls)]][3] for i in range(force)); s[a:] = np.where(np.arange(len(s) - a) % T[pls[0]][3] < 90, s[a:], np.exp(2j * np.pi * np.random.default_rng(2).random(len(s) - a)))      # from here on only headers, noise between them
    x = channel(s, e, cfo=cfo, ppm=20., pn=.0015, seed=len(s) % 1000)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/x"); subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1", "tu=100000"], check=True, capture_output=True); np.loadtxt(d + "/a.symbols", np.int16).tofile(d + "/s")
        m = subprocess.run([W + "/model", d + "/s", d + "/m", "open=1"], capture_output=True, text=True, check=True).stdout.strip(); v = subprocess.run([W + "/run_symbols", d + "/s", d + "/v", str(stall)], capture_output=True, text=True, check=True).stdout.strip(); a, b = np.fromfile(d + "/m.llr", np.int8), np.fromfile(d + "/v", np.int8)
    n = min(len(a), len(b)); diff = int((a[:n] != b[:n]).sum()); fw = m.split("frequency word ")[1].split(",")[0] == v.split("frequency word ")[1].split(",")[0]; bad = diff > 0 or len(a) != len(b) or not fw or "LOST" in v or " 0 frame marks" not in v or (len(a) == 0 and cfo != .003)      # .003: a whole step off, and no feedback here: only the frequency word counts
    bad = bad
    return bad, f"PLS {'+'.join(map(str, pls))}, Es/N0 {e} dB, offset {cfo}{', signal gone for %d symbols' % cut if cut else ''}, output stopped {stall} %: {'DIFFERENT' if bad else 'same'}: {len(a)} soft bits, {diff} different ({len(b)} from VHDL)\n     model: {m}\n     VHDL:  {v}"
J = [((19,), 14, 10, .0015, 0, 0), ((19,), 24, 0, -.0014, 30, 0), ((7,), 20, -2.35, .0015, 0, 0), ((143,), 9, 6.5, .0016, 0, 0), ((5,), 7, -2, .0015, 10, 0), ((143, 19, 137, 51, 230), 25, 9, .0045, 0, 0), ((19, 67, 0 + 217), 24, 12, .0015, 20, 0), ((19,), 40, 8, .0015, 0, 12000), ((19,), 40, 8, .0015, 0, 60000),
     # without pilots
     ((18,), 14, 3, .0015, 0, 0), ((6,), 24, -2.35, -.0014, 20, 0), ((4,), 8, -2, .0016, 0, 0), ((142,), 9, 6.3, .0012, 0, 0), ((54,), 12, 5.5, .0017, 0, 0), ((66, 18), 24, 12, .0018, 10, 0), ((18, 19, 142, 143, 56, 4), 24, 9, .0045, 0, 0), ((18, 10, 6), 24, 12, .0015, 0, 0), ((18,), 40, 8, .0015, 0, 12000), ((56,), 12, 10, .0015, 0, 60000), ((18,), 14, 6, .0015, 0, 0, 5), ((57,), 8, 12, .0012, 0, 0, 4), ((50,), 14, 9, .0015, 0, 0, 5), ((6,), 24, -2.35, .0030, 0, 0), ((18,), 24, 6, .0015, 0, 0, 0, 6), ((56,), 12, 10, .0015, 0, 0, 0, 4)]
if "quick" in sys.argv: J = J[:4] + J[9:12]
for j in J: [frames(p, -(-j[1] // len(j[0]))) for p in j[0]]
with ThreadPoolExecutor(8) as ex: Q = list(ex.map(one, J))
for _, t in Q: print(t)
print(sum(b for b, _ in Q), "of", len(Q), "runs different"); sys.exit(any(b for b, _ in Q))
