#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Tests the packing and both unpackers (gse.py, gse.hpp) against each other, and against Wireshark's GSE decoder if tshark is there.
Build first: g++ -O1 -g -fsanitize=address,undefined -std=c++17 -o build/unpack_san gse/unpack.cpp"""
import os, shutil, struct, subprocess, sys, tempfile
import numpy as np
import compact, gse, voices as v
H = os.path.dirname(os.path.abspath(__file__)); U = H + "/../build/unpack_san"; bad = 0
def report(name, ok, more=""): global bad; bad += not ok; print("ok   " if ok else "WRONG", name, more, flush=True)
def cpp(frames, K, whole=False):
    with tempfile.NamedTemporaryFile(suffix=".bb") as t:
        t.write(b"".join(f if f is not None else bytes(K) for f in frames)); t.flush(); lost = ",".join(str(i) for i, f in enumerate(frames) if f is None); r = subprocess.run([U, t.name, str(K)] + ([lost or "-"] if lost or whole else []) + ["whole"] * whole, capture_output=True, text=True)
    if r.returncode: print(r.stderr[:2000]); return None, None
    return [l for l in r.stdout.splitlines()], dict(zip(r.stderr.split()[::2], map(int, r.stderr.split()[1::2])))
def py(frames, whole=False):
    u = gse.Unpacker(); z = compact.Unpacker(); out = []
    for k, f in enumerate(frames):
        for p, l, d, n in u.frame(f):
            if whole and p == gse.OPV_LIST and d and d[0] != 0xC0: p, d = gse.OPV_VOICE, z.unpack(d)
            if d is not None: out.append(f"{k} {p:04x} {l.hex()} {n} {d.hex()}")
    return out, dict(waiting=z.waiting, wrong=z.wrong, frames=u.n, packets=u.packets, bad_header=u.bad_header, bad_packet=u.bad_packet, crc_errors=u.crc_errors, dropped=u.dropped, padding=u.padding)
def same(frames, whole=False): a, b = py(frames, whole), cpp(frames, len(next(f for f in frames if f is not None)), whole); return a == b, a
def voices_in(out):
    r = []
    for l in out:
        _, p, _, _, d = l.split(" ") if l.count(" ") == 4 else (0, "", 0, 0, ""); r += [v.check(bytes.fromhex(d))] if p == "88b5" else []
    return r
g = np.random.default_rng(1)
for mode, rate, label in (("32APSK-9_10", 425e3, 6), ("32APSK-9_10", 425e3, 0), ("16APSK-3_4", 660e3, 6), ("QPSK-1_2", 1.95e6, 6), ("QPSK-1_4", 4e6, 6)):
    F, d, m = v.run(mode, rate, 4, label=label); ok, (out, n) = same(F); got = voices_in(out); want = {(c, k) for c in range(64) for k in range(99)}
    report(f"{mode} at {rate / 1e3:.0f} ksym/s, label of {label} bytes: {len(F)} frames, all {len(want)} voice frames once and right, both unpackers equal", ok and None not in got and set(got) == want and len(got) == len(want) and not (n["bad_packet"] | n["dropped"] | n["crc_errors"]), f"split: {sum(l.split(' ')[3] != '1' for l in out)}, directories: {sum(l.split(' ')[1] == '88b6' for l in out)}")
    if shutil.which("tshark"):
        from scapy.all import Ether, IP, UDP, Raw, wrpcap
        with tempfile.TemporaryDirectory() as t:
            wrpcap(t + "/a.pcap", [Ether(src="02:00:00:00:00:01", dst="02:00:00:00:00:02") / IP(src="192.0.2.1", dst="192.0.2.2") / UDP(sport=5000, dport=5001) / Raw(bytes([0xB8, 0x5D, 200, i & 255]) + f) for i, f in enumerate(F)])
            r = subprocess.run(["tshark", "-r", t + "/a.pcap", "--enable-heuristic", "dvb_s2_udp", "-o", "dvb-s2_modeadapt.decode_df:TRUE", "-T", "fields"] + sum((["-e", "dvb-s2_gse." + e] for e in ("data", "reassembled.data", "crc.status", "hdr.length_invalid", "totlength_invalid", "hdr.start", "hdr.stop")), []), capture_output=True, text=True).stdout
        w = [l.split("\t") for l in r.split("\n") if l]; data = [x for l in w for x in l[0].split(",") if x]; crc = [x for l in w for x in l[2].split(",") if x]; whole = [l.split(" ")[4] for l in out if l.split(" ")[3] == "1"]; split = [l.split(" ")[4] for l in out if l.split(" ")[3] != "1"]
        report("  Wireshark", len(w) == len(F) and all(x in ("1", "Good") for x in crc) and len(crc) == len(split) and not any(l[3] or l[4] for l in w) and set(whole) <= set(data), f"{len(data)} pieces of data, {len(crc)} checksums right, every unsplit packet the same")
# the multiplexer close to its limit: every rate leaves another remainder in each frame
bad_ = []; n = 0; longest = 0
for mode in ("32APSK-9_10", "16APSK-3_4", "8PSK-5_6", "QPSK-1_2", "QPSK-1_4"):
    for label in (6, 0):
        size = v.KBCH[mode.split("-")[1]] // 8 - 10; least = (1600 * (138 + label) + 1000) / (size - 17) * v.symbols(mode)      # symbols per second for voice, one split in each frame and the directory
        for k in range(12):
            u = gse.Unpacker(); F, d, m = v.run(mode, least * (1.004 + .006 * k), 6, label=label, contents=False, seed=k, rolloff=(.05, .1, .2)[k % 3]); got = [(p, len(x), c) for f in F for p, l, x, c in u.frame(f)]; n += 1; longest = max(longest, d.max())
            if sum(g[0] == gse.OPV_VOICE and g[1] == 134 for g in got) != 64 * 149 or sum(g[0] == gse.OPV_LIST for g in got) != 5 or u.dropped or u.crc_errors or u.bad_packet or u.bad_header: bad_.append((mode, label, k, len(got), u.dropped))
report(f"multiplexer at {n} rates from 0.4 to 7 % above the least: all voice frames and directories arrive", not bad_, f"longest delay {1e3 * longest:.0f} ms {bad_[:3]}")
m = v.Mux(58192, label=0); u = gse.Unpacker(); got = 0                                     # 60 voice frames for each frame that holds 52
for i in range(300): [m.voice(v.voice(j, i)) for j in range(60)]; m.directory(bytes(901)); got += len([1 for p, l, x, c in u.frame(m.frame()) if p == gse.OPV_LIST or v.check(x)])
report("too many voices: the oldest are thrown away, the rest is right", m.dropped > 1000 and len(m.queue) <= 256 and not u.dropped and not u.crc_errors and got > 300 * 50, f"{got} packets, {m.dropped} thrown away")
# lost frames
F, _, _ = v.run("32APSK-9_10", 425e3, 8); lost = set(g.choice(len(F), len(F) // 10, replace=False)); L = [None if i in lost else f for i, f in enumerate(F)]; ok, (out, n) = same(L); got = voices_in(out); a = {l.split(" ", 1)[1] for l in py(F)[0]}
report(f"{len(lost)} of {len(F)} frames lost", ok and None not in got and {l.split(" ", 1)[1] for l in out} <= a, f"{len(got)} voice frames of {64 * 199} arrive, all right; at most {max(np.bincount([int(l.split(' ')[0]) for l in py(F)[0]]))} packets end in one frame")
# bit errors, with the header left alone or made valid again; the voice frames that come out wrong are those without a CRC
worst = 0
for r in range(40):
    X = []
    for f in F[:60]:
        b = bytearray(f)
        for i in g.integers(80, 8 * len(b), g.integers(0, 30)): b[i // 8] ^= 128 >> i % 8
        if r % 4 == 1: b[4:6] = struct.pack(">H", int(g.integers(0, 8193)) * 8 & 0xFFFF); b[9] = gse.crc8(b[:9])
        X.append(bytes(b))
    ok, (out, n) = same(X); worst += not ok
report("40 x 60 frames with bit errors and wrong lengths: both unpackers equal, no step outside the memory", not worst)
worst = 0; made = 0
for r in range(60):                                                # random packets: all label types, re-use, few fragment IDs
    X = []
    for _ in range(80):
        d = b""
        for _ in range(g.integers(0, 40)): n = int(g.integers(0, 60)); d += struct.pack(">H", int(g.integers(0, 16)) << 12 | (n if g.random() < .97 else int(g.integers(0, 4096)))) + (bytes([int(g.integers(0, 4))]) + struct.pack(">H", n + int(g.integers(-4, 40)) & 0xFFFF) + g.bytes(60))[:n]
        X.append(gse.bbframe(d[:1990], 16008) if g.random() < .95 else g.bytes(2001))
    ok, (out, n) = same(X); worst += not ok; made += len(out)
report("60 x 80 frames of random packets: both unpackers equal, no step outside the memory", not worst, f"{made} packets")
# many PDUs open at once, in many pieces, mixed, with label re-use between them
pd = [(int(g.integers(0x600, 65536)), g.bytes((0, 3, 6)[i % 3]), g.bytes(int(g.integers(1, 2500)))) for i in range(256)]; q = [gse.Fragments(i, *p) for i, p in enumerate(pd)]; X = []; done = []
while q:
    room = 1991; d = b""
    while q and room > 60:
        i = int(g.integers(0, len(q))); b, end = q[i].take(min(room, int(g.integers(20, 700)))); d += b; room -= len(b)
        if end: done.append(q.pop(i).fid)
    X.append(gse.bbframe(d, 16008))
ok, (out, n) = same(X); report(f"256 PDUs open at once, mixed over {len(X)} frames", len(X) <= 256 and ok and [tuple(l.split(" ")[1:3]) + (l.split(" ")[4],) for l in out] == [(f"{pd[i][0]:04x}", pd[i][1].hex(), pd[i][2].hex()) for i in done], f"{len(out)} arrive")
# without the headers that repeat
F, _, m = v.run("32APSK-9_10", 272e3, 12, small=True, rolloff=.05); ok, (out, n) = same(F, True); got = voices_in(out)
report(f"short voice frames at 272 ksym/s: {len(F)} frames, {100 * m.used / (m.used + m.pad):.1f} % full, both unpackers equal", ok and None not in got and len(got) == len(set(got)) == 64 * 299 and not n["waiting"] and not n["wrong"], f"{len(got)} voice frames, all right")
lost = set(g.choice(len(F), len(F) // 10, replace=False)); ok, (out, n) = same([None if i in lost else f for i, f in enumerate(F)], True); got = voices_in(out); there = len(py([None if i in lost else f for i, f in enumerate(F)])[0])
report(f"  with {len(lost)} frames lost, the first {'too' if 0 in lost else 'not'}", ok and None not in got and not n["wrong"], f"{len(got)} right, {n['waiting']} without known headers, of {there} packets with directories")
F2 = F[len(F) // 3:]; ok, (out, n) = same(F2, True); first = {}; [first.setdefault(v.check(bytes.fromhex(l.split(" ")[4]))[0], int(l.split(" ")[0])) for l in out if l.split(" ")[1] == "88b5"]
report("  a receiver that tunes in later", ok and len(first) == 64 and None not in voices_in(out), f"has the last of the 64 stations after {max(first.values()) * 13338 / 272e3:.2f} s")
a, b = compact.Packer(), compact.Unpacker(); wrong = whole_ = 0; r = v.voice(5, 0)                       # changes of all kinds: each frame must come out as it went in, or not at all
for i in range(40000):
    k = g.random(); f = v.voice(int(g.integers(0, 3)), i & 0xFFFF) if k < .02 else v.voice(5, i & 0xFFFF)
    if .02 < k < .05: f = bytes(f[:12]) + g.bytes(122)
    if .05 < k < .08: d = bytearray(f); d[int(g.integers(0, 134))] ^= 1 << int(g.integers(0, 8)); f = bytes(d)
    if .08 < k < .1: f = f[:12] + v.cobs(b"some text \0 and more".ljust(int(g.integers(20, 118)), b"\0")).ljust(122, b"\0")[:122]
    q = a.pack(5, f); whole_ += len(q) == 136
    if (i // 50) % 4 == 3 and g.random() < .7: continue            # lost
    z = b.unpack(q); wrong += z is not None and z != f
report("  40000 frames with changes, text, garbage, bit errors and losses: none changed on the way", not wrong, f"{whole_} sent whole, {b.waiting} without known headers, {b.wrong} refused")
def through(frames, lost=()):                                      # packed, some lost, unpacked: (what came out wrong, how many came out)
    p, u = compact.Packer(), compact.Unpacker(); r = [(f, u.unpack(q)) for i, f in enumerate(frames) for q in [p.pack(0, f)] if i not in lost]; return sum(z not in (None, f) for f, z in r), sum(z is not None for _, z in r)
other = lambda f, i, x: f[:i] + bytes([f[i] ^ x]) + f[i + 1:]
a = through([v.voice(0, n) for n in (0, 1, 2, 23554, 23555)]); b = through([v.voice(0, n) for n in range(14300)], set(range(1, 14200)))
c = through([v.voice(0, n) for n in range(60)] + [other(v.voice(0, n), 0, 1) for n in range(60, 61)] + [other(other(v.voice(0, n), 0, 1), 1, 0xD5) for n in range(61, 120)], set(range(60, 75)))
report("  number jumps, 14199 frames lost in a row, two changes lost in a row", a == (0, 5) and not b[0] and not c[0], f"{a} {b} {c}")
wrong = seen = 0
for r in range(3000):                                              # two changes, both lost: what the version bit cannot see must fail at the checksum
    x, y = (bytes(g.integers(0, 256, 6, dtype=np.uint8)) for _ in range(2)); k = int(g.integers(0, 60000)); f = [x + v.voice(0, n)[6:] for n in range(3)] + [bytes(6) + v.voice(0, 3)[6:]] + [y + v.voice(0, k + n)[6:] for n in range(25)]; w, n = through(f, {3, 4, 7, 12}); wrong += w; seen += n
report("  3000 times both changes lost", wrong < 60, f"{wrong} frames wrong of {seen}")
m = v.Mux(58192, label=0); u = gse.Unpacker(); m.directory(b"\xC0" + bytes(8999)); a = [p for _ in range(4) for p in u.frame(m.frame())]
m = v.Mux(16008, label=0); m.voice(b"A" * 3965); m.frame(); m.age = 8; m.directory(b"X"); [m.frame() for _ in range(4)]
F, _, _ = v.run("32APSK-9_10", 268e3, 15, small=True, rolloff=.05); two = 0
for f in F:
    d = f[10:10 + struct.unpack(">H", f[4:6])[0] // 8]; i = k = 0
    while i + 2 <= len(d): w = struct.unpack(">H", d[i:i + 2])[0]; k += w >> 14 != 3 and d[i + 2] == 255; i += 2 + (w & 4095)
    two += k > 1
report("  long and very short packets; never two pieces of a directory in one frame", len(a) == 1 and len(a[0][2]) == 9000 and not u.crc_errors and not two)
print("all right" if not bad else f"{bad} WRONG"); sys.exit(bad > 0)
