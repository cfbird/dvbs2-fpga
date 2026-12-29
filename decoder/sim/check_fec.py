#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The whole decoder chain on frames made by GNU Radio (gr-dtv, or the Python encoders if absent), QPSK, 8PSK, 16APSK or 32APSK with noise: baseband frames must come out as they went in, and all flags as in the models.
check_fec.py short|normal|all "short 1_2,normal 8_9"|all OFFSET,OFFSET [frames=2] [iters=25] [stall] [mod=qpsk|8psk|16|32|apsk|mix] [psk8|psk8=mix] [hurry] [seed=1]     offsets in dB from each code's rough threshold"""
import os, subprocess, sys, tempfile, time; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from gen_pkg import codes, ORDER; from model import Dec; from bch import Bch, prbs, crc8
try: from gnuradio import gr, blocks, dtv as D
except ImportError: D = None
FLAGS = {"stall", "psk8", "hurry"}
MODS = {"0": [2], "2": [2], "qpsk": [2], "1": [3], "3": [3], "8": [3], "8psk": [3], "4": [4], "16": [4], "16apsk": [4], "5": [5], "32": [5], "32apsk": [5], "apsk": [4, 5], "all": [2, 3, 4, 5]}
S2X_16 = {("short", "7_15"), ("short", "8_15"), ("short", "26_45"), ("short", "3_5"), ("normal", "3_5"), ("normal", "23_36"), ("normal", "25_36"), ("normal", "13_18")}      # gr-dtv uses EN 302 307-2 (S2X) 16APSK column orders on these; decoder implements EN 302 307-1
def parse_mods(spec, mix):
    r = []
    for tok in spec.lower().split(","): r += mix if tok == "mix" else MODS[tok]
    return list(dict.fromkeys(r))
a = [v for v in sys.argv[1:] if "=" not in v and v not in FLAGS]; kw = dict(v.split("=") for v in sys.argv[1:] if "=" in v)
stall = int("stall" in sys.argv); hurry = "hurry" in sys.argv
mods = parse_mods(kw["mod"], [2, 3, 4, 5]) if "mod" in kw else parse_mods(kw["psk8"], [2, 3]) if "psk8" in kw else ([3] if "psk8" in sys.argv else [2])
W = os.path.dirname(os.path.abspath(__file__)) + "/../work/" + a[0]; F, iters = int(kw.get("frames", 2)), int(kw.get("iters", 25)); g = np.random.default_rng(int(kw.get("seed", 1)))
def order_idx(c, bps):
    if bps <= 2: return np.arange(c.n)
    cols = ((2, 1, 0) if ORDER.get(c.name.split()[1], 0) == 1 else (1, 0, 2) if ORDER.get(c.name.split()[1], 0) == 2 else (0, 1, 2)) if bps == 3 else tuple(range(bps))
    R = c.n // bps
    return (np.array(cols)[None] * R + np.arange(R)[:, None]).ravel()
def frames(c, b, n_fr, bps):                               # baseband frames (bytes), code words, and sending-order bits
    if D is not None:
        f, r = c.name.split(); fs = D.FECFRAME_SHORT if f == "short" else D.FECFRAME_NORMAL; cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2
        ts = b"".join(b"\x47" + g.integers(0, 256, 187, dtype=np.uint8).tobytes() for _ in range((n_fr + 2) * (b.k // 1504 + 2)))
        k1, k2, k3 = blocks.vector_sink_b(), blocks.vector_sink_b(), blocks.vector_sink_b(); con = D.MOD_8PSK if r in ("23_36", "25_36", "13_18", "26_45") else D.MOD_QPSK
        tb = gr.top_block(); bb = D.dvb_bbheader_bb(S, fs, cr, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000); ld = D.dvb_ldpc_bb(S, fs, cr, con)
        tb.connect(blocks.vector_source_b(list(ts), False), bb, D.dvb_bbscrambler_bb(S, fs, cr), D.dvb_bch_bb(S, fs, cr), ld, k2); tb.connect(bb, k1)
        use_gr_ilv = bps > 2 and not (bps == 4 and (f, r) in S2X_16)
        if use_gr_ilv: tb.connect(ld, D.dvbs2_interleaver_bb(fs, cr, {3: D.MOD_8PSK, 4: D.MOD_16APSK, 5: D.MOD_32APSK}[bps]), k3)
        tb.run(); u = np.packbits(np.array(k1.data(), np.uint8)[:n_fr * b.k].reshape(n_fr, b.k), 1); x = np.array(k2.data(), np.uint8)[:n_fr * c.n].reshape(n_fr, c.n)
        if use_gr_ilv: tx = ((np.array(k3.data(), np.uint8)[:n_fr * (c.n // bps), None] >> np.arange(bps - 1, -1, -1, dtype=np.uint8)) & 1).reshape(n_fr, c.n)
        elif bps > 2: tx = x[:, order_idx(c, bps)]
        else: tx = x
        return u, x, tx
    u = g.integers(0, 256, (n_fr, b.k // 8), dtype=np.uint8)
    for i in range(n_fr): u[i, 9] = crc8(u[i, :9])
    x = np.array([c.encode(b.encode(np.unpackbits(u[i] ^ prbs(b.k // 8)))[None])[0] for i in range(n_fr)], np.uint8)
    return u, x, (x[:, order_idx(c, bps)] if bps > 2 else x)
def make_job(ci, c, b, o, u_f, x_f, tx_f, bps, mi, hon=-1, hoff=-1, tag="", must_right=False):
    rate = c.k / c.n; s2 = 10 ** (-(10 * np.log10(2 ** (2 * rate) - 1) + (.6 if rate < .8 else .9) + o) / 10) / 2
    q_tx = Dec(c, iters=mi).quant((1 - 2. * tx_f[None]) / np.sqrt(2) + np.sqrt(s2) * g.standard_normal((1, c.n)), s2)[0]
    if bps > 2: q_c = np.empty_like(q_tx); q_c[order_idx(c, bps)] = q_tx
    else: q_c = q_tx
    M = 2 * (360 // 18) * sum(len(l) for l in c.layers)    # clocks per LDPC iteration at default P = 18
    cap = mi if hon < 0 else min((k for k in range(1, mi + 1) if hon <= k * M - 1 and (hoff < 0 or k * M - 1 < hoff)), default=mi)
    y, it, lok = Dec(c, iters=cap).run(q_c[None]); z, ok, cnt = b.decode(y[0, :c.k]); r = np.packbits(z[:b.k]) ^ prbs(b.k // 8)
    return (ci, c, o, q_tx, r, ok, cnt, int(it[0]), (r == u_f).all(), int((y[0, :c.k] != x_f[:c.k]).sum()), bps, mi, hon, hoff, tag, must_right)
sel = [(ci, c) for ci, c in enumerate(codes(a[0])) if a[1] == "all" or c.name in a[1].split(",")]
offs = [float(v) for v in a[2].split(",")]; jobs = []
if not hurry:
    for ci, c in sel:
        b = Bch(*c.name.split(), c.k)
        for bps in mods:
            u, x, tx = frames(c, b, F, bps)
            for o in offs:
                for f in range(F): jobs.append(make_job(ci, c, b, o, u[f], x[f], tx[f], bps, iters))
    jobs = [jobs[i] for i in g.permutation(len(jobs))]
elif sel:                                                  # exercise hurry at all key moments, each held hurry followed by a clean frame that must decode right
    moments = [("load", 0, -1, 0), ("load_off", 0, 0, 0), ("iter1", "m3", -1, 0), ("pulse", "m4", "m2", 0), ("edge1", "m-1", -1, 0), ("edge2", "m", -1, 0), ("mid3", "2m5", -1, 0), ("drain", "2m+5", -1, 2), ("unload", "2m+100", -1, 2)]
    nc = len(sel); need = max(len(moments), nc * F)
    for k in range(need):
        ci, c = sel[k % nc]; b = Bch(*c.name.split(), c.k); bps = mods[k % len(mods)]; o = offs[k % len(offs)]
        name, hon_s, hoff_s, mi_ov = moments[k % len(moments)]; mi = min(mi_ov, iters) if mi_ov else iters
        M = 2 * (360 // 18) * sum(len(l) for l in c.layers)
        ev = lambda v: {"m3": M // 3, "m4": M // 4, "m2": M // 2, "m-1": M - 1, "m": M, "2m5": 2 * M + M // 2, "2m+5": mi * M + 5, "2m+100": mi * M + 100}.get(v, v)
        hon, hoff = ev(hon_s), ev(hoff_s); paired = hoff < 0
        u, x, tx = frames(c, b, 2 if paired else 1, bps)
        jobs.append(make_job(ci, c, b, o, u[0], x[0], tx[0], bps, mi, hon, hoff, name))
        if paired: jobs.append(make_job(ci, c, b, max(o, 2.0), u[1], x[1], tx[1], bps, iters, -1, -1, "next", True))
bad = 0
with tempfile.TemporaryDirectory(dir="/dev/shm") as T:
    open(T + "/i", "w").write("".join(f"{j[0]} {j[11]} {j[1].n} {j[10]} {j[12]} {j[13]}\n" + "\n".join(map(str, j[3])) + "\n" for j in jobs)); t0 = time.time()
    p = subprocess.run(["ghdl", "-r", "--std=08", "-O2", "--workdir=" + W, "tb_fec", f"-gSTALL={stall}", f"-gFRAMES={len(jobs)}", f"-gFIN={T}/i", f"-gFOUT={T}/o", "--ieee-asserts=disable"], capture_output=True, text=True); print((p.stdout + p.stderr)[:500], end=""); L = open(T + "/o").read().split("\n")[:-1]; prev = 0
for i, (ci, c, o, q, r, ok, cnt, it, right, ne, bps, mi, hon, hoff, tag, must_right) in enumerate(jobs):
    if i >= len(L): print("  missing", c.name, o, tag); bad += 1; continue
    fs = L[i].split()
    if len(fs) != 7: print("  malformed", c.name, o, tag); bad += 1; continue
    h, rok, hok, fx, rit, rc, cyc = fs; same = bytes.fromhex(h) == r.tobytes() and int(rok) == ok and int(fx) == cnt and int(rit) == it and int(rc) == ci and int(hok) == (crc8(r[:10]) == 0)
    if must_right and not (right and ok and hok == "1"): same = False
    bad += not same; clk = int(cyc) - prev; prev = int(cyc); m = "QPSK" if bps == 2 else f"8PSK(o{ORDER.get(c.name.split()[1], 0)})" if bps == 3 else f"{2 ** bps}APSK"; tg = f" [{tag}]" if tag else ""
    print(f"  {c.name} {m} {o:+.1f} dB{tg}: {ne} wrong bits after LDPC ({it} passes); VHDL ok {rok}, corrected {fx}, header {'right' if hok == '1' else 'wrong'}; {'baseband frame as sent' if right and same else 'not as sent' if same else 'DIFFERENT FROM MODEL'}; {clk} clocks")
print(f"{len(jobs)} frames, {sum(j[8] for j in jobs)} as sent, {sum(j[5] and not j[8] for j in jobs)} wrong but called right, stalls {stall}: {bad} different from the models; {time.time() - t0:.0f} s"); sys.exit(bool(bad) or not jobs or bool(p.returncode))
