#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Tests of the player (listen.py) without a loudspeaker.   check_sound.py SPEECH.opv        (from: speech.py make SPEECH.opv)"""
import os, struct, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import compact, gse, listen, speech, through, voices as v
bad = 0
def report(what, ok, note=""):
    global bad; bad += not ok; print("ok   " if ok else "WRONG", what, note, flush=True)
v.SPEECH = L = speech.load(sys.argv[1]); name = lambda c: v.call(c)
def direct(c, a, b): d = speech.Decoder(); return np.concatenate([d.decode(L[c][n % len(L[c])]) for n in range(a, b)])
def rec(d, p=gse.OPV_VOICE): return struct.pack(">HHB", len(d), p, 0) + d
def play(steps, pick=0, depth=3):
    """steps: for every 40 ms the packets that come in"""
    p = listen.Player(depth); p.pick = name(pick); out = []
    for s in steps:
        for r in p.records(b"".join(s)): p.packet(*r)
        out.append(p.tick())
    return p, np.concatenate(out)
one = lambda c, n: rec(v.voice(c, n))
F, d, _ = v.run("32APSK-3_4", 326e3, 6, small=True, rolloff=.05); u = gse.Unpacker(); P = [x[:3] for f in F for x in u.frame(f)]
path = "/dev/shm/check_sound.gse"; open(path, "wb").write(through.records(P))
for c in (0, 17, 63):
    p = listen.Player(); p.pick = name(c); s = listen.Recorded(p, path); out = []; k = 0
    while s.feed(k * .04) or any(z.run for z in p.stations.values()): out.append(p.tick()); k += 1
    x = np.concatenate(out); want = direct(c, 0, 149); i = np.flatnonzero(np.any(x.reshape(-1, 1920), 1))[0]; got = x[1920 * i:1920 * i + len(want)]; lead = next(k for k in range(149) if np.any(want[1920 * k:1920 * k + 1920])); want = want[1920 * lead:]
    report(f"{name(c)} out of 64 in one carrier: sound the same as decoded directly", np.array_equal(got[:len(want)], want), f"{len(want) / 48000:.1f} s; {len(p.stations)} stations, {sum(z.good for z in p.stations.values())} frames, {sum(z.lost for z in p.stations.values())} lost")
os.remove(path)
p, x = play([[one(0, n)] for n in range(65500, 65700)] + [[]] * 10); z = p.stations[name(0)]; report("the number passes 65535", z.good == 200 and not z.lost and not z.run, f"{z.good} good, {z.lost} lost")
p, x = play([[one(0, n)] for n in range(100)] + [[]] * 50 + [[one(0, n)] for n in range(5000, 5100)] + [[]] * 10); z = p.stations[name(0)]; report("stops for 2 s and begins with another number", z.good == 200 and not z.lost, f"{z.good} good, {z.lost} lost"); q = x.reshape(-1, 1920)[112:148]; report("  silent in between", not q.any())
p, x = play([[one(0, n)] for n in range(100)] + [[]] * 10 + [[one(0, n)] for n in range(110, 200)] + [[]] * 10); z = p.stations[name(0)]; report("nothing for 0.4 s, then the same station goes on", z.good == 190 and z.lost == 10 and not z.late, f"{z.good} good, {z.lost} lost, {z.late} late, {z.skipped} skipped")
p, x = play([[one(0, 3 * k + j) for j in range(3)] if i % 3 == 0 else [] for k in range(60) for i in range(3)] + [[]] * 10, depth=3); z = p.stations[name(0)]; report("always three frames at once", z.good == 180 and not z.lost, f"{z.good} good, {z.lost} lost")
p, x = play([[one(0, n ^ 1)] for n in range(200)] + [[]] * 10); z = p.stations[name(0)]; report("every two frames changed over", z.good == 200 and not z.lost, f"{z.good} good, {z.lost} lost")
p, x = play([[one(0, n) for n in range(int(k * 1.01), int(k * 1.01 + 1.01))] for k in range(1000)]); z = p.stations[name(0)]; report("the sender's clock 1 % too fast", not z.lost and z.skipped <= 10 and len(z.buf) <= 8, f"{z.good} good, {z.lost} lost, {z.skipped} skipped, {len(z.buf)} waiting")
n = 0; S = []
for k in range(1000): S.append([one(0, n)] if k % 100 else []); n += bool(k % 100)
p, x = play(S); z = p.stations[name(0)]; report("the sender's clock 1 % too slow", z.good >= 987 and not z.lost and not z.late, f"{z.good} good, {z.lost} lost, {z.late} late")
g = np.random.default_rng(1); S = []
for n in range(400):
    k = int(g.integers(0, 60)); f = v.voice(0, n); e = bytearray(v.voice(1, n)); e[int(g.integers(0, 134))] ^= 1 << int(g.integers(0, 8))
    S.append([rec(f), rec(bytes(e)), rec(g.bytes(k), int(g.choice([gse.OPV_VOICE, gse.OPV_LIST, 0x800]))), rec(b"\xc0" + g.bytes(k), gse.OPV_LIST), rec(b"\x80\x01" + g.bytes(134), gse.OPV_LIST)])
p, x = play(S); z = p.stations[name(0)]; report("garbage and damaged frames beside a good station", z.good == 398 and not z.lost and len(p.stations) <= 256, f"{z.good} good, {z.lost} lost, {len(p.stations)} names seen, {p.other} refused")
for much in (.05, .3):
    F, d, _ = v.run("32APSK-3_4", 326e3, 12, small=True, rolloff=.05); u = gse.Unpacker(); p = listen.Player(); there = {}; k = 0                                  # as it comes from the receiver, frame by frame
    for i, f in enumerate(F + [None] * 9):
        for q in u.frame(None if f is None or i > 4 and i < 280 and g.random() < much else f): r = p.packet(q[0], q[2]); r and there.setdefault(r[0], set()).add(r[1])
        while k * .04 < i * 13338 / 326e3: p.tick(); k += 1
    good, want = (sum(z.good for z in p.stations.values()), sum(map(len, there.values()))); lost, hole = sum(z.lost for z in p.stations.values()), sum(max(x) - min(x) + 1 - len(x) for x in there.values())
    report(f"{100 * much:.0f} % of the baseband frames lost: every voice frame that arrives is played", good > .995 * want and abs(lost - hole) < .01 * want, f"{good} of {want}; {lost} filled in of {hole} missing, {sum(z.late for z in p.stations.values())} late, {sum(z.skipped for z in p.stations.values())} skipped")
b = through.records(P[:3000]); p = listen.Player(); got = []; i = 0
while i < len(b): k = int(g.integers(1, 700)); got += p.records(b[i:i + k]); i += k
report("the stream cut at any place", got == [(a, c) for a, _, c in P[:3000]])
class Echo:                                                        # in place of the decoder: tells which frame was played
    def __init__(s): s.out = []
    def decode(s, x): s.out.append(x); return np.zeros(4, np.int16)
def alone(steps, depth=3, more=0):
    """steps: for every 40 ms the numbers of the frames that come in; what is played, and the station"""
    z = listen.Station(); z.dec = Echo()
    for s in list(steps) + [[]] * more:
        for n in s: z.put(n & 65535, n)
        z.tick(depth)
    return [x for x in z.dec.out if x is not None], z
each = lambda *r: [[n] for n in range(*r)]
x, z = alone([[(65535 - k) & 65535 for k in range(65536)]]); y, w = alone([[-49 * k for k in range(670)]], more=100); report("numbers that run backwards: no more than 50 wait, and it ends", len(z.buf) <= 50 and len(w.buf) <= 50 and not w.run, f"{len(z.buf)} {len(w.buf)}")
x, z = alone(each(5) + [[]] * 8 + [[4]] + each(5, 40), more=9); y, w = alone(each(10) + [[k] for k in range(2, 8)] + each(8, 60), more=9); report("late frames after a stop: none twice", x == list(range(40)) and all(b > a for a, b in zip(y[-40:], y[-39:])), f"{len(x)} {len(y)}")
x, z = alone(each(10) + [[]] * 10 + [[11], [10]] + each(12, 40), more=9); report("changed over after a pause: nothing counted as lost", x == list(range(40)) and not z.lost)
x, z = alone(each(10) + [[68]] + each(10, 40), more=9); report("a single wrong number", len(x) >= 38 and z.lost <= 2, f"{len(x)} of 40 played, {z.lost} lost")
x, z = alone([[k, k + 1000] for k in range(200)], more=9); report("two senders with one name: the first is heard", x == list(range(200)))
x, z = alone([[0], [1]] + [[]] * 1000 + each(2, 40), more=9); report("frames too old are not played", x == list(range(2, 40)), f"{x[:3]}")
x, z = alone(each(10) + [[]] * 7 + [list(range(10, 18))] + each(18, 500)); report("after a stall of 0.3 s the delay goes back", len(z.buf) <= 3, f"{len(z.buf)} waiting, {z.skipped} skipped")
x, z = alone([[k] if k % 2 == 0 else [] for k in range(400)], more=9); report("every other frame lost", len(x) == 200 and z.span() <= 5, f"{len(x)} played, {z.lost} lost")
p = listen.Player(); p.pick = name(5)
for k in range(300): p.packet(gse.OPV_VOICE, v.station(f"X{k}") + v.voice(0, 0)[6:])
p, n = p, len(p.stations)
for k in range(60): p.packet(gse.OPV_VOICE, v.voice(5, k)); p.tick()
report("300 names with one frame each do not keep a station out", n <= 256 and p.stations[name(5)].good >= 57 and len(p.stations) == 1, f"{n} at first, {len(p.stations)} later")
for ppm in (0, 100, -100):                                         # an hour of 24 stations that arrive with the baseband frames of 40.9 ms
    B = 13338 / 326e3; start = g.random(24) * .04; Z = [listen.Station() for _ in start]; k = 0; gaps = 0; delay = []; n = [0] * 24
    for z in Z: z.dec = Echo()
    for i in range(1, int(3600 / B)):
        while k * .04 < i * B:
            for c, z in enumerate(Z):
                a = z.good; z.tick(3); gaps += z.held > 0
                if z.good > a: delay.append(k * .04 - start[c] - z.dec.out[-1] * .04 / (1 + ppm * 1e-6)); z.dec.out.clear()
            k += 1
        for c, z in enumerate(Z):                                  # what came to the sender during one baseband frame is there at the end of the next
            while start[c] + n[c] * .04 / (1 + ppm * 1e-6) <= (i - 1) * B: z.put(n[c] & 65535, n[c]); n[c] += 1
    report(f"an hour with the sender's clock {ppm:+d} millionths off", gaps <= 24 * (0, 1, 10)[(ppm > 0) + 2 * (ppm < 0)] and sum(z.lost for z in Z) == 0 and max(delay) < .26, f"in 24 stations {gaps} filled in, {sum(z.skipped for z in Z)} left out; from the multiplexer to the player's output {1e3 * np.mean(delay):.0f} ms on average, {1e3 * max(delay):.0f} at most")
print("all right" if not bad else f"{bad} WRONG"); sys.exit(bad > 0)
