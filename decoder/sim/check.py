#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""VHDL decoder against the exact model, bit for bit.  check.py short|normal|all RATE,RATE|all OFFSET,OFFSET FRAMES [stall] [iters=25] [P=18] [reset=CLOCK]   
Offsets: dB from each code's rough threshold (0 = most frames cannot be decoded, 2 = all can).  Run build.sh with the same first word before.  Slow: about 1 minute per 100,000 clocks."""
import os, subprocess, sys, tempfile, time
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from gen_pkg import codes; from model import Dec
a = [v for v in sys.argv[1:] if "=" not in v and v != "stall"]; kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); which, rates = a[0], a[1]; offs = [float(v) for v in a[2].split(",")]; F = int(a[3]); W = os.path.dirname(os.path.abspath(__file__)) + "/../work/" + which; iters = int(kw.get("iters", 25)); P = int(kw.get("P", 18)); stall = int("stall" in sys.argv); g = np.random.default_rng(int(kw.get("seed", 1)))
def limit(r): return 10 * np.log10(2 ** (2 * r) - 1) + (.6 if r < .8 else .9)      # rough: QPSK capacity (Gaussian) plus a bit
allc = codes(which); jobs = []; bad = 0
for ci, c in enumerate(allc):
    if rates != "all" and c.name.split()[1] not in rates.split(","): continue
    for o in offs:
        s2 = 10 ** (-(limit(c.k / c.n) + o) / 10) / 2; u = g.integers(0, 2, (F, c.k), dtype=np.uint8); x = c.encode(u); y = (1 - 2. * x) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal(x.shape); d = Dec(c, iters=max(iters, 1)); q = d.quant(y, s2); out, it, ok = d.run(q); jobs += [(ci, c, o, q[f], np.packbits(out[f, :c.k]), it[f], ok[f], (out[f, :c.k] != u[f]).sum()) for f in range(F)]
jobs = [jobs[i] for i in g.permutation(len(jobs))]
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    with open(T + "/i", "w") as f:
        for ci, c, o, q, *_ in jobs: f.write(f"{ci} {iters} {c.n}\n" + "\n".join(map(str, q)) + "\n")
    t = time.time(); p = subprocess.run(["ghdl", "-r", "--std=08", "-O2", "--workdir=" + W, "tb_ldpc", f"-gSTALL={stall}", f"-gFRAMES={len(jobs)}", f"-gP={P}", f"-gRESET_AT={kw.get('reset', 2000000000)}", f"-gFIN={T}/i", f"-gFOUT={T}/o", "--ieee-asserts=disable"], capture_output=True, text=True); L = open(T + "/o").read().split("\n")[:-1]; prev = 0
    if p.stderr.strip() or "error" in p.stdout: print((p.stdout + p.stderr)[:600])
for i, (ci, c, o, q, b, it, ok, ne) in enumerate(jobs):
    if i >= len(L): print("  missing frame", i, c.name); bad += 1; continue
    h, rok, rit, cyc = L[i].split(); r = np.frombuffer(bytes.fromhex(h), np.uint8); same = len(r) == len(b) and (r == b).all() and int(rok) == ok and int(rit) == it; bad += not same; clk = int(cyc) - prev; prev = int(cyc)
    if not same or len(jobs) <= 12: print(f"  {c.name} {o:+.1f} dB: model {it} passes, checks {'right' if ok else 'WRONG'}, {ne} wrong bits; VHDL {rit}, {rok}, {'same bytes' if len(r) == len(b) and (r == b).all() else f'{int((r != b).sum()) if len(r) == len(b) else len(r)} BYTES DIFFER'}; {clk} clocks")
print(f"{len(jobs)} frames, {len({j[0] for j in jobs})} codes, {sum(j[6] for j in jobs)} decoded, {sum(not j[6] for j in jobs)} given up, stalls {stall}: {bad} different from the model; {time.time() - t:.0f} s"); sys.exit(bool(bad))
