#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The whole decoder chain on frames made by GNU Radio (gr-dtv), QPSK with noise: baseband frames must come out as they went in, and all flags as in the models.
check_fec.py short|normal|all "short 1_2,normal 8_9" OFFSET,OFFSET [frames=2] [iters=25] [stall]     offsets in dB from each code's rough threshold"""
import os, subprocess, sys, tempfile, time; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from gen_pkg import codes; from model import Dec; from bch import Bch, prbs, crc8; from gnuradio import gr, blocks, dtv as D
a = [v for v in sys.argv[1:] if "=" not in v and v != "stall"]; kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v); stall = int("stall" in sys.argv); W = os.path.dirname(os.path.abspath(__file__)) + "/../work/" + a[0]; F, iters = int(kw.get("frames", 2)), int(kw.get("iters", 25)); g = np.random.default_rng(int(kw.get("seed", 1))); jobs = []
def frames(name):                                          # baseband frames and code words of gr-dtv
    f, r = name.split(); fs = D.FECFRAME_SHORT if f == "short" else D.FECFRAME_NORMAL; cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2; ts = b"".join(b"\x47" + g.integers(0, 256, 187, dtype=np.uint8).tobytes() for i in range(40 * (F + 1))); k1, k2 = blocks.vector_sink_b(), blocks.vector_sink_b(); con = D.MOD_8PSK if r in ("23_36", "25_36", "13_18", "26_45") else D.MOD_QPSK
    tb = gr.top_block(); bb = D.dvb_bbheader_bb(S, fs, cr, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000); tb.connect(blocks.vector_source_b(list(ts), False), bb, D.dvb_bbscrambler_bb(S, fs, cr), D.dvb_bch_bb(S, fs, cr), D.dvb_ldpc_bb(S, fs, cr, con), k2); tb.connect(bb, k1); tb.run(); return np.array(k1.data(), np.uint8), np.array(k2.data(), np.uint8)
for ci, c in enumerate(codes(a[0])):
    if c.name not in a[1].split(","): continue
    b = Bch(*c.name.split(), c.k); u, x = frames(c.name); u = np.packbits(u[:F * b.k].reshape(F, b.k), 1); x = x[:F * c.n].reshape(F, c.n); rate = c.k / c.n
    for o in map(float, a[2].split(",")):
        s2 = 10 ** (-(10 * np.log10(2 ** (2 * rate) - 1) + (.6 if rate < .8 else .9) + o) / 10) / 2; q = Dec(c, iters=iters).quant((1 - 2. * x) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal(x.shape), s2); y, it, lok = Dec(c, iters=iters).run(q)
        for f in range(F): z, ok, cnt = b.decode(y[f, :c.k]); r = np.packbits(z[:b.k]) ^ prbs(b.k // 8); jobs.append((ci, c, o, q[f], r, ok, cnt, it[f], (r == u[f]).all(), int((y[f, :c.k] != x[f, :c.k]).sum())))
jobs = [jobs[i] for i in g.permutation(len(jobs))]; bad = 0
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    open(T + "/i", "w").write("".join(f"{j[0]} {iters} {j[1].n}\n" + "\n".join(map(str, j[3])) + "\n" for j in jobs)); t0 = time.time()
    p = subprocess.run(["ghdl", "-r", "--std=08", "-O2", "--workdir=" + W, "tb_fec", f"-gSTALL={stall}", f"-gFRAMES={len(jobs)}", f"-gFIN={T}/i", f"-gFOUT={T}/o", "--ieee-asserts=disable"], capture_output=True, text=True); print((p.stdout + p.stderr)[:500], end=""); L = open(T + "/o").read().split("\n")[:-1]; prev = 0
for i, (ci, c, o, q, r, ok, cnt, it, right, ne) in enumerate(jobs):
    if i >= len(L): print("  missing", c.name, o); bad += 1; continue
    h, rok, hok, fx, rit, rc, cyc = L[i].split(); same = bytes.fromhex(h) == r.tobytes() and int(rok) == ok and int(fx) == cnt and int(rit) == it and int(rc) == ci and int(hok) == (crc8(r[:10]) == 0); bad += not same; clk = int(cyc) - prev; prev = int(cyc)
    print(f"  {c.name} {o:+.1f} dB: {ne} wrong bits after LDPC ({it} passes); VHDL ok {rok}, corrected {fx}, header {'right' if hok == '1' else 'wrong'}; {'baseband frame as sent' if right and same else 'not as sent' if same else 'DIFFERENT FROM MODEL'}; {clk} clocks")
print(f"{len(jobs)} frames, {sum(j[8] for j in jobs)} as sent, {sum(j[5] and not j[8] for j in jobs)} wrong but called right, stalls {stall}: {bad} different from the models; {time.time() - t0:.0f} s"); sys.exit(bool(bad) or not jobs)
