#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""16APSK and 32APSK in VHDL (dvb_symbols) against the model, every soft bit: all ring ratios, short and normal frames, data as strong as the pilots (GNU Radio) or with the outer ring at 1 (ORI's encoder),
a new mode every frame, dummy frames, missing headers, the signal gone for a while, pauses at the output, and the speed of the radio (41 and 64 clocks per symbol).   check_apsk.py [part of a name]"""
import os, sys, subprocess, tempfile, time
from concurrent.futures import ThreadPoolExecutor
import numpy as np

from signals import *
W = H + "/../../decoder/work"; R = [f"{H}/../rtl/{f}.vhd" for f in "dvb_demod_pkg dvb_types cordic_rot cordic_vec dvb_gold dvb_sync dvb_header dvb_blind dvb_track dvb_soft dvb_symbols".split()]
subprocess.run(["sh", H + "/fast.sh", "dvb_symbols", H + "/run_symbols.cpp", W + "/run_symbols", "", *R], check=True, stderr=subprocess.DEVNULL)

def dummy_frame(seed=1):
    # PLS 0 dummy frame: 90 PLHEADER (PLS=0) + 3240 scrambled QPSK symbols (1+j)/sqrt(2)
    # Build exact PLHEADER for PLS=0 + 3240 known symbols matching gr-dtv
    SOF = 0x18D2E82; SCR = 0x719D83C953422DFA
    hdr = np.empty(90, np.complex64)
    for k in range(90):
        b = ((SOF >> (25 - k)) & 1) if k < 26 else ((SCR >> (63 - (k - 26))) & 1)
        ph = (np.pi / 4) * (1 + 2 * (k & 1)) + (np.pi if b else 0.0)
        hdr[k] = np.exp(1j * ph)
    g = np.random.default_rng(seed)
    pay = np.exp(1j * (np.pi / 4 + np.pi / 2 * g.integers(0, 4, 3240))).astype(np.complex64)
    return np.concatenate([hdr, pay])

def build_stream(pls_list, F, ori=False):
    per = -(-F // len(pls_list))
    seq = []
    for i in range(per):
        for p in pls_list:
            if len(seq) >= F: break
            if p == 0:
                seq.append(dummy_frame(100 + i))
            else:
                fr = frames(p, per)[0][i]
                if ori: fr = ori_scale(p, fr)
                seq.append(fr)
    return np.concatenate(seq), [p for i in range(per) for p in pls_list][:F]

def run_one(case):
    name = case["name"]; pls = case["pls"]; F = case["F"]; esn0 = case["esn0"]
    cfo = case.get("cfo", .0015); stall = case.get("stall", 0); pace = case.get("pace", 0)
    ori = case.get("ori", False); cut = case.get("cut", 0); gone = case.get("gone", 0)
    zeros = case.get("zeros", ())
    s, seq_pls = build_stream(pls, F, ori=ori)
    if cut:
        s = s.copy(); a = int(len(s) * .4); s[a:a + cut] = 0
    for g in gone if isinstance(gone, tuple) else (gone,) if gone else ():
        s = s.copy(); a = sum(T[seq_pls[i]][3] for i in range(g))
        s[a:a + 90] = np.exp(2j * np.pi * np.random.default_rng(g).random(90))
    x = channel(s, esn0, cfo=cfo, ppm=20., pn=.0015, seed=len(s) % 1000)
    with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
        x.tofile(d + "/x")
        subprocess.run([W + "/model", d + "/x", d + "/a", "dump=1", "tu=100000"], check=True, capture_output=True)
        y = np.loadtxt(d + "/a.symbols", np.int16)
        if zeros:
            y.tofile(d + "/s")
            subprocess.run([W + "/model", d + "/s", d + "/m0", "open=1"], capture_output=True, check=True)
            q = [int(l.split()[3]) for l in open(d + "/m0.frames")]
            for h in q:
                for k in zeros:
                    if h + 90 + k < len(y): y[h + 90 + k] = 0
        y.tofile(d + "/s")
        m_args = [W + "/model", d + "/s", d + "/m", "open=1"]
        if pace: m_args.append(f"deaf={5361 // pace}")
        m = subprocess.run(m_args, capture_output=True, text=True, check=True).stdout.strip()
        v_args = [W + "/run_symbols", d + "/s", d + "/v", str(stall)]
        if pace: v_args.append(str(pace))
        v = subprocess.run(v_args, capture_output=True, text=True, check=True).stdout.strip()
        a, b = np.fromfile(d + "/m.llr", np.int8), np.fromfile(d + "/v", np.int8)
    n = min(len(a), len(b)); diff = int((a[:n] != b[:n]).sum())
    fw_m = m.split("frequency word ")[1].split(",")[0]
    fw_v = v.split("frequency word ")[1].split(",")[0]
    fw_ok = (fw_m == fw_v) if not (pace and cut) else True
    bad = diff > 0 or len(a) != len(b) or not fw_ok or "LOST" in v or " 0 frame marks" not in v or len(a) == 0
    return bad, f"[{'FAIL' if bad else 'PASS'}] {name}: {len(a)} soft bits ({len(b)} VHDL), {diff} diff, fw {'ok' if fw_ok else f'{fw_m}!={fw_v}'}\n   model: {m}\n   VHDL:  {v}"

CASES = [
    # All 6 16APSK ring sets (0..5), short & normal, gr-dtv & ORI
    dict(name="16APSK 2/3 short (ring 0, gr-dtv)", pls=(75,), F=10, esn0=10.5),
    dict(name="16APSK 2/3 normal (ring 0, gr-dtv)", pls=(73,), F=5, esn0=10.5),
    dict(name="16APSK 3/4 short (ring 1, gr-dtv, 30% stall)", pls=(79,), F=10, esn0=11.5, stall=30),
    dict(name="16APSK 3/4 short (ring 1, ORI)", pls=(79,), F=10, esn0=11.5, ori=True),
    dict(name="16APSK 3/4 normal (ring 1, ORI)", pls=(77,), F=5, esn0=11.5, ori=True),
    dict(name="16APSK 4/5 short (ring 2, gr-dtv)", pls=(83,), F=10, esn0=12.5),
    dict(name="16APSK 5/6 short (ring 3, ORI)", pls=(87,), F=10, esn0=13.0, ori=True),
    dict(name="16APSK 8/9 short (ring 4, gr-dtv)", pls=(91,), F=10, esn0=14.0),
    dict(name="16APSK 9/10 normal (ring 5, gr-dtv)", pls=(93,), F=5, esn0=14.5),
    dict(name="16APSK 9/10 normal (ring 5, ORI)", pls=(93,), F=5, esn0=14.5, ori=True),
    # All 5 32APSK ring sets (6..10), short & normal, gr-dtv & ORI
    dict(name="32APSK 3/4 short (ring 6, gr-dtv, 30% stall)", pls=(99,), F=10, esn0=14.0, stall=30),
    dict(name="32APSK 3/4 short (ring 6, ORI)", pls=(99,), F=10, esn0=14.0, ori=True),
    dict(name="32APSK 3/4 normal (ring 6, gr-dtv)", pls=(97,), F=5, esn0=14.0),
    dict(name="32APSK 3/4 normal (ring 6, ORI)", pls=(97,), F=5, esn0=14.0, ori=True),
    dict(name="32APSK 4/5 short (ring 7, ORI)", pls=(103,), F=10, esn0=15.0, ori=True),
    dict(name="32APSK 5/6 short (ring 8, gr-dtv)", pls=(107,), F=10, esn0=16.0),
    dict(name="32APSK 8/9 short (ring 9, ORI)", pls=(111,), F=10, esn0=17.0, ori=True),
    dict(name="32APSK 9/10 normal (ring 10, gr-dtv)", pls=(113,), F=5, esn0=17.5),
    dict(name="32APSK 9/10 normal (ring 10, ORI)", pls=(113,), F=5, esn0=17.5, ori=True),
    # New mode every frame (live VCM switching + dummy frames + pilotless mix)
    dict(name="VCM QPSK+8PSK+16APSK+32APSK short (gr-dtv)", pls=(19, 59, 79, 99, 75, 107), F=18, esn0=15.0, cfo=.0045),
    dict(name="VCM QPSK+8PSK+16APSK+32APSK short (ORI, 20% stall)", pls=(19, 59, 79, 99, 87, 111), F=18, esn0=15.0, ori=True, stall=20),
    dict(name="VCM pilotless+APSK mix (18,79,59,99,6,87)", pls=(18, 79, 59, 99, 6, 87), F=18, esn0=15.0),
    dict(name="VCM normal 16/32APSK ring switch (73,97,77,113 ORI)", pls=(73, 97, 77, 113), F=8, esn0=16.0, ori=True),
    dict(name="VCM with dummy frames (19,79,0,99 ORI)", pls=(19, 79, 0, 99), F=16, esn0=15.0, ori=True),
    # Missing headers
    dict(name="16APSK short missing header (gone=4)", pls=(79,), F=12, esn0=11.5, gone=4),
    dict(name="16APSK normal missing header (gone=3, ORI)", pls=(77,), F=7, esn0=11.5, ori=True, gone=3),
    dict(name="32APSK short missing header (gone=4)", pls=(99,), F=12, esn0=14.0, gone=4),
    dict(name="32APSK normal missing header (gone=3, ORI)", pls=(97,), F=7, esn0=14.0, ori=True, gone=3),
    # Many known symbols without a header between them: the counter behind the noise power must not run over (18 bits)
    dict(name="QPSK normal, four of five headers missing, then 16APSK", pls=(5,) * 14 + (79, 79), F=16, esn0=12.0, gone=(3, 4, 5, 6, 8, 9, 10, 11, 13)),
    dict(name="16APSK normal, four of five headers missing", pls=(77,), F=17, esn0=12.0, gone=(3, 4, 5, 6, 8, 9, 10, 11, 13, 14, 15)),
    # Signal gone (short cut & long cut -> relock)
    dict(name="16APSK short signal gone 12000 syms", pls=(79,), F=30, esn0=11.5, cut=12000),
    dict(name="16APSK short signal gone 60000 syms (relock)", pls=(79,), F=40, esn0=11.5, cut=60000),
    dict(name="32APSK short signal gone 12000 syms", pls=(99,), F=30, esn0=14.0, cut=12000),
    dict(name="32APSK short signal gone 60000 syms (relock)", pls=(99,), F=40, esn0=14.0, cut=60000),
    # Bursts: the level control turns up in the gap, so the first header of a burst comes much too strong
    dict(name="bursts of 32APSK normal", pls=(97,), F=24, esn0=14.0, cut=130000),
    dict(name="bursts of 16APSK normal (ORI)", pls=(77,), F=20, esn0=12.0, ori=True, cut=130000),
    dict(name="bursts of QPSK + 8PSK + 32APSK short", pls=(19, 59, 99), F=45, esn0=14.0, cut=90000),
    # Paced radio speed (41 & 64 clks/sym, incl. zeros & live VCM at 41 clks/sym!)
    dict(name="PACE 41: 16APSK short (gr-dtv)", pls=(79,), F=12, esn0=11.5, pace=41),
    dict(name="PACE 41: 16APSK short (ORI, zeros)", pls=(79,), F=12, esn0=11.5, ori=True, pace=41, zeros=(1, 2, 3, 16, 32, 64)),
    dict(name="PACE 41: 16APSK normal (ORI)", pls=(77,), F=6, esn0=11.5, ori=True, pace=41),
    dict(name="PACE 41: 32APSK short (gr-dtv)", pls=(99,), F=12, esn0=14.0, pace=41),
    dict(name="PACE 41: 32APSK short (ORI, zeros)", pls=(99,), F=12, esn0=14.0, ori=True, pace=41, zeros=(1, 2, 3, 16, 32, 64)),
    dict(name="PACE 41: 32APSK normal (ORI)", pls=(97,), F=6, esn0=14.0, ori=True, pace=41),
    dict(name="PACE 41: VCM QPSK+8PSK+16+32APSK (ORI)", pls=(19, 59, 79, 99), F=16, esn0=15.0, ori=True, pace=41),
    dict(name="PACE 41: VCM pilotless+16+32APSK", pls=(18, 79, 99), F=15, esn0=15.0, pace=41),
    dict(name="PACE 64: 32APSK normal + 16APSK short VCM (ORI)", pls=(97, 79), F=8, esn0=15.0, ori=True, pace=64),
]

if __name__ == "__main__":
    CASES = [c for c in CASES if len(sys.argv) < 2 or sys.argv[1] in c["name"]]
    t0 = time.time()
    # Pre-warm gr-dtv frame cache on main thread (GNU Radio is not thread-safe for concurrent top_blocks)
    needed = {}
    for c in CASES:
        per = -(-c["F"] // len(c["pls"]))
        for p in c["pls"]:
            if p != 0: needed[p] = max(needed.get(p, 0), per)
    for p, n in sorted(needed.items()):
        frames(p, n)
    print(f"Pre-cached {len(needed)} PLS frame sets in {time.time() - t0:.1f}s, running {len(CASES)} CXXRTL cases...", flush=True)
    with ThreadPoolExecutor(8) as ex:
        res = list(ex.map(run_one, CASES))
    for _, msg in res:
        print(msg)
    fails = sum(b for b, _ in res)
    print(f"\nTOTAL: {len(res) - fails}/{len(res)} PASS ({fails} FAIL) in {time.time() - t0:.1f}s")
    sys.exit(fails != 0)
