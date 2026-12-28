#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Samples for the test mode of dvb_b210_rx, and the check of what came out.
  make_test.py make FILE.i16 [PLS,PLS.. ES/N0 FRAMES]      default: 19,18,143,142 at 11 dB, 12 frames
  make_test.py restart FILE.i16 [PLS ES/N0]                the same piece of signal four times, with noise after each: for the RESTART option; the number of right frames must be the same each time
  make_test.py bursts FILE.i16 [PLS ES/N0 FRAMES GAP]      three bursts out of silence; GAP: symbols of silence before each and at the end
  make_test.py check FILE.ts                               are the packets exactly those that were sent?
  make_test.py numbers FILE.i16 LOG                        LOG: what dvb_b210_rx test FILE.i16 printed.  Are power, likeness, frequency and scale of the headers exactly those of the model?  FILE must be a signal without a restart and without lost headers; needs decoder/work/model"""
import os, sys; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/../../demod/sim")
def packets(n): g = np.random.default_rng(1); return [g.integers(0, 256, 187, dtype=np.uint8).tobytes() for _ in range(n)]      # those that signals.frames() sends
if sys.argv[1] == "make":
    from signals import frames, channel
    P = [int(v) for v in (sys.argv[3] if len(sys.argv) > 3 else "19,18,143,142").split(",")]; e = float(sys.argv[4]) if len(sys.argv) > 4 else 11.; F = int(sys.argv[5]) if len(sys.argv) > 5 else 12
    k = -(-F // len(P)); S = {p: frames(p, k) for p in P}; s = np.concatenate([S[p][0][i] for i in range(k) for p in P][:F]); x = channel(s, e, cfo=.01, ppm=30., pn=.0015); x.tofile(sys.argv[2]); print(os.path.getsize(sys.argv[2]) // 4, "samples")
elif sys.argv[1] == "bursts":
    from signals import frames, channel
    v = sys.argv[3:] + ["99", "14", "10", "60000"][len(sys.argv) - 3:]; gap = np.zeros(int(v[3])); x = channel(np.concatenate([gap] + [np.concatenate(list(frames(int(v[0]), int(v[2]))[0]) + [gap]) for _ in range(3)]), float(v[1]), cfo=.0015, ppm=20., pn=.0015, seed=5); x.tofile(sys.argv[2]); print(len(x) // 2, "samples")
elif sys.argv[1] == "restart":
    from signals import frames, channel
    p = int(sys.argv[3]) if len(sys.argv) > 3 else 6; e = float(sys.argv[4]) if len(sys.argv) > 4 else 14.; s = frames(p, 14)[0].ravel(); x = channel(s, e, cfo=.01, ppm=20., pn=.0015, seed=p); g = np.random.default_rng(3); r = np.sqrt((x.astype(float) ** 2).mean())
    x = x.reshape(-1, 2)[len(x) // 28 // 2:]; x = x[:len(x) // 1000 * 1000]; noise = lambda: np.rint(g.standard_normal((25000, 2)) * r).clip(-32768, 32767).astype(np.int16); np.concatenate([x, noise(), x, noise(), x, noise(), x, noise(), noise()[:2000]]).tofile(sys.argv[2])
    print(f"dvb_b210_rx IMAGE test {sys.argv[2]} OUT.ts {len(x) + 25000}      # load another image first: only then is the first of the four a fresh start")
elif sys.argv[1] == "numbers":
    import shutil, subprocess, tempfile; chip = [l.strip() for l in open(sys.argv[3]) if l.startswith("header: ")]; best = (-1, 0, 0, 0)
    d = tempfile.mkdtemp(dir="/dev/shm")
    for deaf, late in ((a, b) for a in range(3) for b in range(5)):      # how many symbols the search takes (deaf) and how many samples more get the old frequency (late) depends on how fast the samples come over USB
        r = subprocess.run([os.path.dirname(os.path.abspath(__file__)) + "/../../decoder/work/model", sys.argv[2], d + "/o", "show=1", f"deaf={deaf}", f"late={late}"], capture_output=True, text=True).stdout; m = [l for l in r.splitlines() if l.startswith("header: ")][1:]      # the chip counts from the second header on
        k = next((i for i in range(min(len(m), len(chip))) if m[i] != chip[i]), min(len(m), len(chip))); best = max(best, (k, -deaf, -late, len(m)))
    shutil.rmtree(d)
    k, deaf, late, n = best; print(f"{k} of {n} headers with the same numbers in chip and model (frequency {-2 * deaf - late} samples late)" + ("" if k >= n else f"; first difference:\n  chip  {chip[k] if k < len(chip) else '-'}")); sys.exit(k < n or not n)
else:
    t = open(sys.argv[2], "rb").read(); n = len(t) // 188; want = {p: i for i, p in enumerate(packets(4000))}; got = [want.get(t[j * 188 + 1:j * 188 + 188], -1) for j in range(n)]
    print(f"{n} packets, {sum(g >= 0 for g in got)} exactly as sent"); sys.exit(not n or min(got) < 0)
