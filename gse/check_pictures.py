#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Tests of the pictures beside the voices.   check_pictures.py SPEECH.opv PICTURES.pic        (from speech.py make and pictures.py make; build/unpack from unpack.cpp)"""
import os, struct, subprocess, sys
import numpy as np
D = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, D); import gse, listen, pictures, speech, through, voices as v
bad = 0; g = np.random.default_rng(7)
def report(what, ok, note=""):
    global bad; bad += not ok; print("ok   " if ok else "WRONG", what, note, flush=True)
v.SPEECH, v.PICS = speech.load(sys.argv[1]), pictures.load(sys.argv[2]); n = len(v.PICS); small = dict(channels=n, small=True, rolloff=.05)
def packets(F): u = gse.Unpacker(); return [x[:3] for f in F for x in u.frame(f)]
def seen(P):
    """(channel, number, right?) of every picture that comes out"""
    u = pictures.Pieces(); out = []
    for p, _, d in P:
        x = u.put(d) if p == gse.OPV_LIST and d[:1] == b"\xc1" else None
        if x: c, k, who, w, h, b = x; out.append((c, k, who == v.station(v.call(c)) and (w, h) == (160, 120) and b == v.PICS[c][k % len(v.PICS[c])]))
    return out, u
F, d, m = v.run("32APSK-3_4", 326e3, 20, **small); P = packets(F); q, u = seen(P); report(f"{n} stations: every picture once and right", len(q) == len(m.waits) and all(x[2] for x in q) and len({x[:2] for x in q}) == len(q) and not u.lost and not m.late, f"{len(q)} pictures; {100 * m.used / (m.used + m.pad):.0f} % full; a picture waits {1e3 * np.mean(m.waits):.0f} ms on average, {1e3 * max(m.waits):.0f} at most")
v.PICS, keep = None, v.PICS; _, e, _ = v.run("32APSK-3_4", 326e3, 20, **small); v.PICS = keep; report("  the voices do not wait longer because of them", abs(d.mean() - e.mean()) < .003 and d.max() < e.max() + .005, f"{1e3 * d.mean():.0f} ms on average, {1e3 * d.max():.0f} at most; without pictures {1e3 * e.mean():.0f} and {1e3 * e.max():.0f}")
G, d, m = v.run("32APSK-3_4", 270e3, 20, **small); q, u = seen(packets(G)); a = sum(p == gse.OPV_LIST and x[0] < 0xC0 for p, _, x in packets(G)); report("  carrier 14 % too slow: the voices are all there, some pictures give way", a == len(d) and d.max() < .11 and m.late > 0 and all(x[2] for x in q), f"{len(q)} pictures shown, {m.late} gave way; voices wait {1e3 * d.max():.0f} ms at most")
G, d, m = v.run("32APSK-3_4", 210e3, 60, **small); q, u = seen(packets(G)); a = [sum(x[0] == c for x in q) for c in range(n)]; report("  carrier a third too slow, a minute: every station has its turn", max(a) - min(a) <= 3 and all(x[2] for x in q), f"{min(a)} to {max(a)} pictures from each")
for much in (.01, .1, .4):
    q, u = seen(packets([None if g.random() < much else f for f in F])); report(f"{100 * much:.0f} % of the baseband frames lost: no picture is wrong", all(x[2] for x in q) and len(q) + u.lost <= len(m.waits) + 640, f"{len(q)} of 608 arrive, {u.lost} counted as missing")
u = pictures.Pieces(); wrong = 0; T = [x for p, _, x in P if p == gse.OPV_LIST and x[0] == 0xC1]
for i in range(20000):
    x = bytearray(T[int(g.integers(len(T)))] if i % 3 else T[i % len(T)]); k = i % 5
    if k == 1: x[int(g.integers(len(x)))] ^= 1 << int(g.integers(8))
    if k == 2: x = x[:int(g.integers(len(x) + 1))]
    if k == 3: x = bytearray(b"\xc1" + g.bytes(int(g.integers(0, 60))))
    y = u.put(bytes(x)); wrong += y is not None and not (y[2] == v.station(v.call(y[0])) and y[5] in v.PICS[y[0]])
report("20000 pieces mixed up, damaged, cut and made up: none gives a wrong picture", not wrong, f"{u.good} right by chance, {u.bad} refused, {len(u.c)} begun")
C = D + "/../build/unpack"
if os.path.exists(C):
    f = "/dev/shm/check_pictures.bb"; open(f, "wb").write(b"".join(F)); r = subprocess.run([C, f, str(len(F[0])), "-", "whole"], capture_output=True, text=True).stdout.split("\n"); os.remove(f)
    a = [x.split()[-1] for x in r if " 88b6 " in x]; b = [d.hex() for p, _, d in P if p == gse.OPV_LIST and d[0] >= 0xC0]; report("the C++ program passes pictures and directories on as they are", a == b, f"{len(a)} packets")
T1 = [x for x in T if struct.unpack(">HH", x[3:7]) == (0, len(x) - 7)][:40]; hit = 0
for x in T1:
    for k in range(8, 24): y = bytearray(x); y[k // 8] ^= 1 << k % 8; hit += pictures.Pieces().put(bytes(y)) is not None
report("one wrong bit in the channel or the number: refused", len(T1) > 10 and not hit, f"{len(T1)} pictures in one piece, each bit")
b = v.PICS[0][0]; X = [b"", b[:-1], b"\x12\0" + b, b + b"\x0a\1\0", b[:14], b"\x0a\x06" + bytes([0x18, 0x3F, 0xFF, 0xFF, 0xFF, 0xFF]) + b[8:]]
report("AV1 data that is not one still of the size it says: refused", pictures.header(b)[:2] == (160, 120) and all((pictures.header(x) or (0,))[0] != 160 for x in X) and pictures.unwrap(0, 0, pictures.wrap(0, 0, v.station("A"), b, 640, 480)) is None)
s = listen.Player(); s.save = "/dev/shm/check_save"; os.makedirs(s.save, exist_ok=True)
for i, who in enumerate((b"\0\0\0\0\0\x28", bytes(6), v.station(".."), v.station("-A/B"), b"\xff" * 6)): s.packet(gse.OPV_LIST, pictures.piece(i, 1, pictures.wrap(i, 1, who, b), 0, 9000))
a = sorted(os.listdir(s.save)); [os.remove(s.save + "/" + x) for x in a]; os.rmdir(s.save); report("odd callsigns: no crash, harmless file names", len(a) == 3 and all(set(x[:-5]) <= set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_") and x[0] == "0" for x in a), str(a))
p = listen.Player()
for x, _, y in P[:6000]: p.packet(x, y)
s = p.state(); report("the player has a picture for each station", len(p.pics) == n and all(z["pic"] for z in s["stations"]) and all(b[4:12] == b"ftypavif" for _, b in p.pics.values()))
open("/dev/shm/check.avif", "wb").write(p.pics[v.call(0)][1]); a = np.frombuffer(pictures.ffmpeg(["-i", "/dev/shm/check.avif", "-f", "rawvideo", "-pix_fmt", "gray", "-"]), np.uint8); os.remove("/dev/shm/check.avif"); report("  and it is a file that others can read", len(a) == 160 * 120 and a.std() > 20)
print("all right" if not bad else f"{bad} WRONG"); sys.exit(bad > 0)
