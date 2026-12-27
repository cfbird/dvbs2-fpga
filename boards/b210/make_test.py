#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Samples for the test mode of dvb_b210_rx, and the check of what came out.
  make_test.py make FILE.i16 [PLS,PLS.. ES/N0 FRAMES]      default: 19,18,143,142 at 11 dB, 12 frames
  make_test.py check FILE.ts                               are the packets exactly those that were sent?"""
import os, sys; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/../../demod/sim")
def packets(n): g = np.random.default_rng(1); return [g.integers(0, 256, 187, dtype=np.uint8).tobytes() for _ in range(n)]      # those that signals.frames() sends
if sys.argv[1] == "make":
    from signals import frames, channel
    P = [int(v) for v in (sys.argv[3] if len(sys.argv) > 3 else "19,18,143,142").split(",")]; e = float(sys.argv[4]) if len(sys.argv) > 4 else 11.; F = int(sys.argv[5]) if len(sys.argv) > 5 else 12
    k = -(-F // len(P)); S = {p: frames(p, k) for p in P}; s = np.concatenate([S[p][0][i] for i in range(k) for p in P][:F]); x = channel(s, e, cfo=.01, ppm=30., pn=.0015); x.tofile(sys.argv[2]); print(os.path.getsize(sys.argv[2]) // 4, "samples")
else:
    t = open(sys.argv[2], "rb").read(); n = len(t) // 188; want = {p: i for i, p in enumerate(packets(4000))}; got = [want.get(t[j * 188 + 1:j * 188 + 188], -1) for j in range(n)]
    print(f"{n} packets, {sum(g >= 0 for g in got)} exactly as sent"); sys.exit(not n or min(got) < 0)
