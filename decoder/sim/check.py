#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""VHDL decoder against the exact model, bit for bit.  check.py short|normal|all RATE,RATE|all OFFSET,OFFSET FRAMES [stall] [psk8|psk8=mix] [hurry] [iters=25] [P=18] [reset=CLOCK]
Offsets: dB from each code's rough threshold (0 = most frames cannot be decoded, 2 = all can).  Run build.sh with the same first word before.  Slow: about 1 minute per 100,000 clocks."""
import os, subprocess, sys, tempfile, time
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from gen_pkg import codes, ORDER; from model import Dec
FLAGS = {"stall", "psk8", "hurry"}
a = [v for v in sys.argv[1:] if "=" not in v and v not in FLAGS]; kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); which, rates = a[0], a[1]; offs = [float(v) for v in a[2].split(",")]; F = int(a[3]); W = os.path.dirname(os.path.abspath(__file__)) + "/../work/" + which; iters = int(kw.get("iters", 25)); P = int(kw.get("P", 18)); stall = int("stall" in sys.argv); hurry = "hurry" in sys.argv; pm = kw.get("psk8", "1" if "psk8" in sys.argv else "0"); g = np.random.default_rng(int(kw.get("seed", 1)))
def limit(r): return 10 * np.log10(2 ** (2 * r) - 1) + (.6 if r < .8 else .9)      # rough: QPSK capacity (Gaussian) plus a bit
def order_idx(c):
    o = ORDER.get(c.name.split()[1], 0); cols = (2, 1, 0) if o == 1 else (1, 0, 2) if o == 2 else (0, 1, 2); R = c.n // 3
    return (np.array(cols)[None] * R + np.arange(R)[:, None]).ravel()
def make_job(ci, c, o, p8, mi, hon=-1, hoff=-1, tag=""):
    s2 = 10 ** (-(limit(c.k / c.n) + o) / 10) / 2; u = g.integers(0, 2, (1, c.k), dtype=np.uint8); x = c.encode(u); y = (1 - 2. * x) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal(x.shape); q = Dec(c, iters=max(mi, 1)).quant(y, s2)[0]
    M = 2 * (360 // P) * sum(len(l) for l in c.layers); emi = max(mi, 1)
    cap = emi if hon < 0 else min((k for k in range(1, emi + 1) if hon <= k * M - 1 and (hoff < 0 or k * M - 1 < hoff)), default=emi)
    out, it, ok = Dec(c, iters=cap).run(q[None]); q_tx = q[order_idx(c)] if p8 else q
    return (ci, c, o, q_tx, np.packbits(out[0, :c.k]), int(it[0]), bool(ok[0]), int((out[0, :c.k] != u[0]).sum()), p8, mi, hon, hoff, tag)
allc = codes(which); sel = [(ci, c) for ci, c in enumerate(allc) if rates == "all" or c.name.split()[1] in rates.split(",")]; jobs = []; bad = 0
if not hurry:
    for ci, c in sel:
        for p8 in ([0, 1] if pm == "mix" else [int(pm)]):
            for o in offs:
                for _ in range(F): jobs.append(make_job(ci, c, o, p8, iters))
    jobs = [jobs[i] for i in g.permutation(len(jobs))]
elif sel:
    moments = [("load", 0, -1, 0), ("load_off", 0, 0, 0), ("iter1", "m3", -1, 0), ("pulse", "m4", "m2", 0), ("edge1", "m-1", -1, 0), ("edge2", "m", -1, 0), ("drain", "2m+5", -1, 2)]
    nc = len(sel)
    for k in range(max(len(moments), nc * F)):
        ci, c = sel[k % nc]; p8 = k % 2 if pm == "mix" else int(pm); o = offs[k % len(offs)]
        name, hon_s, hoff_s, mi_ov = moments[k % len(moments)]; mi = min(mi_ov, iters) if mi_ov else iters; M = 2 * (360 // P) * sum(len(l) for l in c.layers)
        ev = lambda v: {"m3": M // 3, "m4": M // 4, "m2": M // 2, "m-1": M - 1, "m": M, "2m+5": mi * M + 5}.get(v, v)
        hon, hoff = ev(hon_s), ev(hoff_s); jobs.append(make_job(ci, c, o, p8, mi, hon, hoff, name))
        if hoff < 0: jobs.append(make_job(ci, c, max(o, 2.0), p8, iters, -1, -1, "next"))
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    with open(T + "/i", "w") as f:
        for ci, c, o, q, b, it, ok, ne, p8, mi, hon, hoff, tag in jobs: f.write(f"{ci} {mi} {c.n} {p8} {hon} {hoff}\n" + "\n".join(map(str, q)) + "\n")
    t = time.time(); p = subprocess.run(["ghdl", "-r", "--std=08", "-O2", "--workdir=" + W, "tb_ldpc", f"-gSTALL={stall}", f"-gFRAMES={len(jobs)}", f"-gP={P}", f"-gRESET_AT={kw.get('reset', 2000000000)}", f"-gFIN={T}/i", f"-gFOUT={T}/o", "--ieee-asserts=disable"], capture_output=True, text=True); L = open(T + "/o").read().split("\n")[:-1]; prev = 0
    if p.stderr.strip() or "error" in p.stdout: print((p.stdout + p.stderr)[:600])
for i, (ci, c, o, q, b, it, ok, ne, p8, mi, hon, hoff, tag) in enumerate(jobs):
    if i >= len(L): print("  missing frame", i, c.name); bad += 1; continue
    h, rok, rit, cyc = L[i].split(); r = np.frombuffer(bytes.fromhex(h), np.uint8); same = len(r) == len(b) and (r == b).all() and int(rok) == ok and int(rit) == it; bad += not same; clk = int(cyc) - prev; prev = int(cyc)
    if not same or len(jobs) <= 16:
        m = f" 8PSK(o{ORDER.get(c.name.split()[1], 0)})" if p8 else ""; tg = f" [{tag}]" if tag else ""
        print(f"  {c.name}{m} {o:+.1f} dB{tg}: model {it} passes, checks {'right' if ok else 'WRONG'}, {ne} wrong bits; VHDL {rit}, {rok}, {'same bytes' if len(r) == len(b) and (r == b).all() else f'{int((r != b).sum()) if len(r) == len(b) else len(r)} BYTES DIFFER'}; {clk} clocks")
print(f"{len(jobs)} frames, {len({j[0] for j in jobs})} codes, {sum(j[6] for j in jobs)} decoded, {sum(not j[6] for j in jobs)} given up, stalls {stall}: {bad} different from the model; {time.time() - t:.0f} s"); sys.exit(bool(bad) or not jobs or bool(p.returncode))
