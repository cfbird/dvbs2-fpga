#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Up to 64 Opulent Voice channels in one DVB-S2 carrier: made-up voice frames, and the multiplexer that puts them into baseband frames.
  voices.py OUT.bb MODE SYMBOL_RATE SECONDS [channels=64] [label=6|0] [small=0|1] [list=1|0] [seed=1] [rolloff=0.2] [speech=FILE.opv] [pictures=FILE.pic]        MODE like 32APSK-9_10
small: without the headers that repeat (compact.py).  speech: sound from speech.py, over and over, in place of made-up bytes.  pictures: a picture a second for each channel (pictures.py; not more than 32 channels then).
The contents of each voice frame follow from its channel and its number, so a receiver can check it without the original (with speech it needs the same FILE)."""
import os, struct, sys
import numpy as np
import compact, pictures
from gse import whole, Fragments, bbframe, OPV_VOICE, OPV_LIST
A = "\0ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-/."; T = .04
KBCH = {"1_4": 16008, "1_3": 21408, "2_5": 25728, "1_2": 32208, "3_5": 38688, "2_3": 43040, "3_4": 48408, "4_5": 51648, "5_6": 53840, "8_9": 57472, "9_10": 58192}
def station(call): return sum(A.index(c) * 40 ** i for i, c in enumerate(call)).to_bytes(6, "big")
def name(b):
    v = int.from_bytes(b, "big"); s = ""
    while v: s += A[v % 40]; v //= 40
    return s
def call(ch): return f"TEST-{ch + 1:02d}"                         # no real callsigns
SPEECH = None                                                     # or what speech.load() returns
def sound(ch, n): return SPEECH[ch][n % len(SPEECH[ch])] if SPEECH else struct.pack(">BI", ch, n) + np.random.default_rng((ch, n)).bytes(75)       # stands for 80 bytes of Opus, 16 kbit/s
PICS = None                                                       # or what pictures.load() returns: a picture a second for each channel
def cobs(b):
    out = bytearray()
    for part in b.split(b"\0"):
        while len(part) >= 254: out += b"\xff" + part[:254]; part = part[254:]
        out += bytes([len(part) + 1]) + part
    return bytes(out) + b"\0"
def uncobs(b):
    out = bytearray(); i = 0; b = b[:b.index(0)]
    while i < len(b): k = b[i]; out += b[i + 1:i + k]; i += k; out += b"\0" if k < 255 and i < len(b) else b""
    return bytes(out)
def checksum(b): s = sum(struct.unpack(f">{len(b) // 2}H", b)); s = (s & 0xFFFF) + (s >> 16); return ~(s + (s >> 16)) & 0xFFFF
def voice(ch, n):
    """A voice frame of 134 bytes as in the Opulent Voice protocol 1.1: station, token, 3 bytes in reserve; then COBS(IP(UDP(RTP(80 bytes of sound))))."""
    s = station(call(ch)); rtp = struct.pack(">BBHII", 0x80, 96, n & 0xFFFF, 1920 * n & 0xFFFFFFFF, int.from_bytes(s[2:], "big")) + sound(ch, n)
    udp = struct.pack(">HHHH", 57373, 57373, 8 + len(rtp), 0) + rtp; ip = struct.pack(">BBHHHBBH4s4s", 0x45, 0xB8, 20 + len(udp), n & 0xFFFF, 0x4000, 64, 17, 0, bytes([192, 0, 2, ch + 1]), bytes([192, 0, 2, 255]))
    ip = ip[:10] + struct.pack(">H", checksum(ip)) + ip[12:]; f = s + b"\xBB\xAA\xDD\0\0\0" + cobs(ip + udp); assert len(f) == 134; return f
def check(f):
    """(channel, number) of an undamaged voice frame, else None"""
    try: d = uncobs(f[12:]); ch, n = d[15] - 1, struct.unpack(">I", d[32:36])[0] // 1920; return (ch, n) if len(f) == 134 and f == voice(ch, n) else None
    except Exception: return None
def directory(t, channels):                                       # who is on: station, kind of traffic, locator, signal level, frequency offset; 14 bytes each
    return struct.pack(">BIB", 0xC0, int(t), len(channels)) + b"".join(station(call(c)) + struct.pack(">B4sbh", 1, b"AA00", 10, 0) for c in channels)
class Mux:
    """Fills a baseband frame at the moment its transmission begins: voice first, oldest first, the last one split; then the directory; then padding.
    A directory that has waited for 8 frames gets 100 bytes of each frame before the voice, because receivers give up a split packet after 255 frames.
    Pictures get what is left after voice and directory, in pieces that fit; one that has not begun gives way to the next of the same channel.
    limit: so many voice frames may wait; if the carrier is too slow, the oldest are thrown away and counted in `dropped`."""
    def __init__(s, kbch, label=6, rolloff=.2, split=True, limit=256):
        s.k, s.lab, s.split, s.limit = kbch, label, split, limit; s.ro = {.35: (0,), .25: (1,), .2: (2,), .15: (0, 3), .1: (1, 3), .05: (2, 3)}[rolloff]; s.queue = []; s.list = s.next_list = s.now = None; s.age = s.fid = s.n = s.used = s.pad = s.dropped = s.late = 0; s.pics = []
    def voice(s, frame, tag=None, protocol=OPV_VOICE):
        s.queue.append((frame, tag, protocol))
        if len(s.queue) > s.limit: s.queue.pop(0); s.dropped += 1
    def directory(s, data): s.next_list = data                     # takes the place of one that has not begun yet
    def picture(s, ch, number, data, tag=None): 
        new = [ch, number, data, 0, tag]; k = next((k for k, p in enumerate(s.pics) if p[0] == ch and not p[3]), None)
        if k is None: s.pics.append(new)
        else: s.pics[k] = new; s.late += 1                         # it keeps the place in the queue, so that every channel has its turn
    def frame(s, sent=None, shown=None):
        size = room = s.k // 8 - 10; out = []
        def go(cur, most=1 << 16):
            nonlocal room
            b, end = cur[0].take(min(room, most)); out.append(b); room -= len(b)
            if end and sent is not None: sent.append(cur[1])
            return None if end else cur
        def slow(most=1 << 16):
            nonlocal room
            if s.list is None and s.next_list is not None:
                p = s.next_list
                if len(p) + 4 <= min(room, most, 4000): out.append(whole(OPV_LIST, b"", p)); room -= len(p) + 4; s.next_list = None; return
                s.list = (Fragments(255, OPV_LIST, b"", p), None); s.next_list = None
            if s.list and min(room, most) >= s.list[0].least(): s.list = go(s.list, most)
        if s.now and room >= s.now[0].least(): s.now = go(s.now)
        s.age += 1
        early = (s.list or s.next_list) and s.age > 8                    # one piece of a directory in each frame, not two
        if early: slow(100)
        while s.queue and not s.now:
            p, tag, kind = s.queue[0]; lab = p[:s.lab]; n = 4 + len(lab) + len(p); never = n > min(size, 4097)
            if n <= room and not never: s.queue.pop(0); out.append(whole(kind, lab, p)); room -= n; sent is not None and sent.append(tag)
            elif (s.split or never) and room >= 27 + len(lab): s.queue.pop(0); s.fid = (s.fid + 1) % 255; s.now = go((Fragments(s.fid, kind, lab, p), tag)); break
            else: break
        if not (s.list or s.next_list): s.age = 0
        elif room >= 16 and not early: slow()
        while s.pics and room >= 11 + min(40, len(s.pics[0][2]) - s.pics[0][3]):
            ch, number, data, at, tag = p = s.pics[0]; n = min(len(data) - at, room - 11, 4000); out.append(whole(OPV_LIST, b"", pictures.piece(ch, number, data, at, n))); room -= 11 + n; p[3] += n
            if p[3] == len(data): s.pics.pop(0); shown is not None and shown.append(tag)
        s.used += size - room; s.pad += room; s.n += 1; return bbframe(b"".join(out), s.k, s.ro[(s.n - 1) % len(s.ro)])
def symbols(mode, short=False): b = {"QPSK": 2, "8PSK": 3, "16APSK": 4, "32APSK": 5}[mode.split("-")[0]]; s = 64800 // b; return 90 + s + 36 * ((s // 90 - 1) // 16)
def run(mode, rate, seconds, channels=64, label=6, with_list=True, seed=1, contents=True, ppm=50, split=True, rolloff=.2, small=False):
    """Baseband frames, delays of the voice frames (arrival to end of the frame with the last byte), the multiplexer."""
    g = np.random.default_rng(seed); dt = symbols(mode) / rate; label = 0 if small else label; m = Mux(KBCH[mode.split("-")[1]], label, rolloff, split); start = g.random(channels) * T; step = T * (1 + g.uniform(-ppm, ppm, channels) * 1e-6)
    ev = sorted((start[c] + n * step[c], c, n) for c in range(channels) for n in range(int(seconds / T) - 1)); k = 0; t = 0.; press = compact.Packer(); frames = []; delay = []; beat = 1.; m.waits = []
    pic = sorted((o + k, c, k) for c, o in enumerate(g.random(channels)) for k in range(int(seconds - o))) if PICS else []; i = 0
    while k < len(ev) or m.queue or m.now or m.list or m.next_list or m.pics or i < len(pic):
        while i < len(pic) and pic[i][0] <= t: a, c, n = pic[i]; m.picture(c, n, pictures.wrap(c, n, station(call(c)), PICS[c][n % len(PICS[c])]), a); i += 1
        while k < len(ev) and ev[k][0] <= t: a, c, n = ev[k]; f = voice(c, n) if contents or small else bytes(134); m.voice(press.pack(c, f) if small else f, a, OPV_LIST if small else OPV_VOICE); k += 1
        if with_list and t >= beat: beat += 1; m.directory(directory(t, list(range(channels))))
        sent = []; shown = []; frames.append(m.frame(sent, shown)); t += dt; m.waits += [t - a for a in shown]; delay += [t - a for a in sent if a is not None]
        if m.dropped: raise OverflowError("the carrier is too slow for this many channels")
    return frames, np.array(delay), m
if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if "=" not in x]; o = dict(x.split("=") for x in sys.argv[1:] if "=" in x)
    if len(a) != 4: sys.exit(__doc__)
    if "speech" in o: import speech; SPEECH = speech.load(o["speech"])
    if "pictures" in o: PICS = pictures.load(o["pictures"])
    F, d, m = run(a[1], float(a[2]), float(a[3]), int(o.get("channels", 64)), int(o.get("label", 6)), o.get("list", "1") == "1", int(o.get("seed", 1)), rolloff=float(o.get("rolloff", .2)), small=o.get("small") == "1"); open(a[0], "wb").write(b"".join(F))
    print(f"{len(F)} baseband frames of {len(F[0])} bytes, {len(d)} voice frames, {100 * m.used / (m.used + m.pad):.1f} % full; delay {1e3 * d.mean():.0f} ms on average, {1e3 * d.max():.0f} ms at most")
