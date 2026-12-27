#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""BCH decoder and descrambler in VHDL against the model.  check_bch.py short|normal|all RATE,RATE|all ERRORS,ERRORS [stall] [seed=1]     Errors per frame: a number, or t, t-1, t+1"""
import os, subprocess, sys, tempfile, time; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from gen_pkg import codes; from bch import Bch, prbs, crc8
a = [v for v in sys.argv[1:] if "=" not in v and v != "stall"]; kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); stall = int("stall" in sys.argv); W = os.path.dirname(os.path.abspath(__file__)) + "/../work/" + a[0]; g = np.random.default_rng(int(kw.get("seed", 1))); jobs = []
for ci, c in enumerate(codes(a[0])):
    if a[1] != "all" and c.name.split()[1] not in a[1].split(","): continue
    b = Bch(*c.name.split(), c.k)
    for e in a[2].split(","):
        n = eval(e, {"t": b.t}); u = g.integers(0, 256, b.k // 8, dtype=np.uint8); u[9] = crc8(u[:9]); wrong = g.random() < .3; u[9] ^= wrong; x = b.encode(np.unpackbits(u ^ prbs(b.k // 8))); p = g.choice(b.n, n, replace=False)
        if n > 2 and g.random() < .5: p[:3] = [0, 1, b.n - 1] if g.random() < .5 else [8, 9, 15]                  # corners, several in one byte
        x[np.unique(p)] ^= 1; y, ok, cnt = b.decode(x); jobs.append((ci, c, n, x, np.packbits(y[:b.k]) ^ prbs(b.k // 8), ok, cnt))
jobs = [jobs[i] for i in g.permutation(len(jobs))]; bad = 0
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    open(T + "/i", "w").write("".join(f"{j[0]} {len(j[3]) // 8}\n{np.packbits(j[3]).tobytes().hex(' ')}\n" for j in jobs)); t0 = time.time()
    p = subprocess.run(["ghdl", "-r", "--std=08", "-O2", "--workdir=" + W, "tb_bch", f"-gSTALL={stall}", f"-gFRAMES={len(jobs)}", f"-gFIN={T}/i", f"-gFOUT={T}/o", "--ieee-asserts=disable"], capture_output=True, text=True); print((p.stdout + p.stderr)[:500], end=""); L = open(T + "/o").read().split("\n")[:-1]; prev = 0
for i, (ci, c, n, x, y, ok, cnt) in enumerate(jobs):
    if i >= len(L): print("  missing", c.name, n); bad += 1; continue
    h, rok, fx, hok, cyc = L[i].split(); r = bytes.fromhex(h); same = r == y.tobytes() and int(rok) == ok and (int(fx) == cnt) and int(hok) == (crc8(y[:10]) == 0); bad += not same; clk = int(cyc) - prev; prev = int(cyc)
    if not same or len(jobs) < 13: print(f"  {c.name}, {n} errors: model ok {ok} fixed {cnt}; VHDL ok {rok} fixed {fx} header {hok}, {'same bytes' if r == y.tobytes() else 'BYTES DIFFER'}, {clk} clocks")
print(f"{len(jobs)} frames, {sum(j[5] for j in jobs)} corrected, {sum(not j[5] for j in jobs)} refused, stalls {stall}: {bad} different from the model; {time.time() - t0:.0f} s"); sys.exit(bool(bad) or not jobs)
