#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The whole receiver in VHDL: samples in, baseband frames out, compared with what was sent.   check_rx.py PLS[,PLS..] ES/N0 [frames=20] [clocks=80 per symbol] [iters=25] [ori=1] [each=1] [cfo=] [ppm=] [pn=] [seed=]
Needs run_rx:  CXX=clang++ OPT=-O2 sim/fast.sh dvb_rx sim/run_rx.cpp ../decoder/work/run_rx "" $(sim/files.sh all)
For 16APSK / 32APSK:  CXX=clang++ OPT=-O2 sim/fast.sh dvb_rx sim/run_rx.cpp ../decoder/work/run_rx_apsk "-gAPSK=true -gFIFO_AB=14" $(sim/files.sh all)   and RX=run_rx_apsk"""
import subprocess, sys, tempfile, time; import numpy as np
from signals import *
kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); a = [v for v in sys.argv[1:] if "=" not in v]; P = [int(v) for v in a[0].split(",")]; F = int(kw.pop("frames", 20)); clk = float(kw.pop("clocks", 80)); it = kw.pop("iters", "25"); block = kw.pop("block", "").split(":") if "block" in kw else []; seed = int(kw.pop("seed", 1)); ori = int(kw.pop("ori", 0)); each = int(kw.pop("each", 0)); ch = dict(cfo=.01, ppm=30., pn=.0015); ch.update({k: float(v) for k, v in kw.items()})
per = -(-F // len(P)); S = {p: frames(p, per, 1 if len(P) == 1 else p + 1) for p in dict.fromkeys(P)}; seq = [(p, i) for i in range(per) for p in P][:F]; s = np.concatenate([ori_scale(p, S[p][0][i]) if ori else S[p][0][i] for p, i in seq]); sent = [np.packbits(S[p][2][i]).tobytes() for p, i in seq]; N = [c.name.lower() for c in codes("all")]
bad = 0
for e in map(float, a[1].split(",")):
    t0 = time.time(); x = channel(s, e, seed=seed, **ch)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/x"); r = subprocess.run([H + "/../../decoder/work/" + os.environ.get("RX", "run_rx"), d + "/x", d + "/o", str(int(clk * 50)), it, *block], capture_output=True, text=True, check=True); L = [l.split() for l in open(d + "/o")]
    ok = [l for l in L if l[1] == "1"]; got = [bytes.fromhex(l[6]) for l in ok]; right = [sent.index(g) if g in sent else -1 for g in got]; hd = sum(l[2] == "1" for l in ok)
    code_bad = sum(i >= 0 and int(l[0]) != T[seq[i][0]][4] for l, i in zip(ok, right))
    by_p = {p: sum(i >= 0 and seq[i][0] == p for i in right) for p in dict.fromkeys(P)}
    pm = f"; per PLS {' '.join(f'{p}:{by_p[p]}' for p in by_p)}" if len(by_p) > 1 else ""
    print(f"PLS {a[0]} Es/N0 {e} dB, {clk:g} clocks per symbol: {r.stdout.strip()} {r.stderr.strip()}")
    print(f"   {len(L)} baseband frames out, {len(ok)} called right, {sum(i >= 0 for i in right)} exactly as sent (numbers {right[0] if right else '-'}..{right[-1] if right else '-'} of 0..{F - 1}), {sum(i < 0 for i in right)} wrong but called right, {code_bad} wrong code, header check right in {hd}{pm}; LDPC passes {' '.join(l[4] + ('' if l[1] == '1' else '!') for l in L)}; {time.time() - t0:.0f} s", flush=True)
    bad += not right or -1 in right or code_bad > 0 or (each and any(v == 0 for v in by_p.values()))
sys.exit(bad != 0)      # nothing came out, or something wrong was called right
