#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Dummy PLFRAMEs of ORI's encoder against EN 302 307-1 (5.5.1, 5.5.4): header for mode 0, then 36 slots of (1+j)/sqrt2, scrambled.  dummy_test.py GHDL_WORK STALL(0/1)
The scrambling sequence and the header mapping are first checked against, or taken from, a frame made by gr-dtv."""
import os, subprocess, sys, tempfile, numpy as np
from gnuradio import gr, dtv as D, blocks
W, stall = sys.argv[1], int(sys.argv[2]); S = D.STANDARD_DVBS2
def chain(fs, r, npk=60):
    g = np.random.default_rng(3); ts = b"".join(b"\x47" + g.integers(0, 256, 187, dtype=np.uint8).tobytes() for _ in range(npk)); c = D.MOD_QPSK
    tb = gr.top_block(); bb = D.dvb_bbheader_bb(S, fs, r, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000); md = D.dvbs2_modulator_bc(fs, r, c, D.INTERPOLATION_OFF); k1, k2, k3 = blocks.vector_sink_b(), blocks.vector_sink_c(), blocks.vector_sink_c()
    tb.connect(blocks.vector_source_b(list(ts), False), bb, D.dvb_bbscrambler_bb(S, fs, r), D.dvb_bch_bb(S, fs, r), D.dvb_ldpc_bb(S, fs, r, c), D.dvbs2_interleaver_bb(fs, r, c), md, D.dvbs2_physical_cc(fs, r, c, D.PILOTS_OFF, 0), k2); tb.connect(bb, k1); tb.connect(md, k3); tb.run()
    return np.array(k1.data(), np.uint8), np.array(k3.data(), np.complex64), np.array(k2.data(), np.complex64)[::2]
SOF = [int(b) for b in f"{0x18D2E82:026b}"]; SCR = [int(b) for b in f"{0x719D83C953422DFA:064b}"]
def header(modcod, typ):
    G = [0x55555555, 0x33333333, 0x0F0F0F0F, 0x00FF00FF, 0x0000FFFF, 0xFFFFFFFF]; v = modcod << 1 | typ >> 1; x = 0
    for i in range(6): x ^= G[i] if v >> (5 - i) & 1 else 0
    c = []
    for k in range(31, -1, -1): b = x >> k & 1; c += [b, b ^ (typ & 1)]
    b = np.array(SOF + [p ^ q for p, q in zip(c, SCR)]); s = (1 - 2 * b) / np.sqrt(2); return np.where(np.arange(90) % 2 == 0, s * (1 + 1j), s * (-1 + 1j))
_, mo, y = chain(D.FECFRAME_NORMAL, D.C1_2, 40); R = np.round(y[90:90 + 32400] / mo[:32400]); assert set(np.round(R).tolist()) <= {1, -1, 1j, -1j}      # scrambling sequence, 32400 long
bits, _, ys = chain(D.FECFRAME_SHORT, D.C1_2); real = ys[:90 * 91]; K = 7032; h = {o: float(abs(header(4, 2) - real[:90]).max()) for o in (0,)}; assert h[0] < 1e-3, ("header mapping differs from gr-dtv", h)
dummy = np.concatenate([header(0, 0), (1 + 1j) / np.sqrt(2) * R[:3240]]); plain = np.concatenate([header(0, 0), np.full(3240, (1 + 1j) / np.sqrt(2))]); T = 5 * 3330 + len(real)
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    open(d + "/i", "w").write("".join(f"{b:02X}\n" for b in np.packbits(bits[:K])))
    p = subprocess.run(["ghdl", "-r", "--work=work", "--std=08", "-frelaxed", "--workdir=" + W, "-P" + W, "tb_dummy", f"-gSTALL={stall}", f"-gBYTES={K // 8}", f"-gTOTAL={T}", f"-gFIN={d}/i", f"-gFOUT={d}/o", "--ieee-asserts=disable"], capture_output=True, text=True); o = np.loadtxt(d + "/o", ndmin=2)
x = (o[:, 0] + 1j * o[:, 1]) / 32767; ends = np.flatnonzero(o[:, 2] == o[:, 2].max()) + 1; at = 0; bad = 0; nr = 0
print(f"{os.path.basename(W)}, stalls {stall}: {len(x)} symbols of {T}")
for e in ends[:8]:
    f = x[at:e]; at = e
    def diff(r): return int((abs(f - r) > .01).sum()) if len(f) == len(r) else None
    if diff(real) is not None: nr += 1; w = diff(real); print(f"  real frame, {len(f)} symbols: {w} wrong"); bad += w > 0; continue
    a = [int((abs(f[:90] - dummy[:90]) > .01).sum()), diff(dummy), diff(plain)] if len(f) >= 90 else ["-"] * 3; bad += a[1] != 0
    print(f"  dummy frame, {len(f)} symbols (3330 expected): header {a[0]} wrong of 90; whole frame {a[1]} wrong as the standard has it (scrambled), {a[2]} wrong if unscrambled were meant; I/Q swapped header: {int((abs(f[:90].imag + 1j * f[:90].real - dummy[:90]) > .01).sum()) if len(f) >= 90 else '-'} wrong")
print("  RESULT:", "all right" if not bad and nr == 1 else f"{bad} bad frames, {nr} real frame(s)", *[l for l in (p.stdout + p.stderr).split("\n") if "error" in l.lower()][:2]); sys.exit(bool(bad))
