#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Opulent Voice frames without the headers that repeat: 84 bytes instead of 134, and out again byte for byte.
Packets of protocol type 0x88B6, told apart by their first byte:
  0vcccccc check(2) seq sound(80)   voice frame of channel c: the headers follow from the last whole frame with the same v
  10cccccc v frame(134)            whole frame; starts or renews what the receiver knows of the channel
  11000000 ...                     directory of the stations
  11000001 c n at(2) size(2) ...   piece of picture n of channel c, from byte `at` on (pictures.py)
check: CRC-16 (0x1021, begins with 0xFFFF) of the 52 rebuilt header bytes.  seq: low byte of the RTP sequence number.  The sender rebuilds each frame itself and sends it whole if one byte differs (text, data, another codec), so nothing is ever changed on the way."""
import struct
from gse import _table
T16 = _table(0x1021, 16)
def crc16(b):
    c = 0xFFFF
    for x in b: c = (c << 8 & 0xFFFF) ^ T16[c >> 8 ^ x]
    return c
# A frame: station 6 bytes, token 3, reserve 3, then COBS of 120 bytes: IP 20, UDP 8, RTP 12, sound 80
def cobs(b):
    out = bytearray()
    for part in b.split(b"\0"): out += bytes([len(part) + 1]) + part
    return bytes(out) + b"\0"
def uncobs(b):                                                     # None if it is not one packet of 120 bytes that fills the frame
    out = bytearray(); i = 0
    if len(b) != 122 or b[121] or 0 in b[:121]: return None
    while i < 121:
        k = b[i]; out += b[i + 1:i + k]; i += k
        if i < 121: out += b"\0"
    return bytes(out) if i == 121 else None
def opened(f):
    """(12 header bytes, 40 bytes IP + UDP + RTP, sound) or None"""
    if len(f) != 134: return None
    d = uncobs(f[12:]); return (f[:12], d[:40], d[40:]) if d and d[0] == 0x45 and d[9] == 17 else None
def ip_sum(h): s = sum(struct.unpack(">10H", h)); s = (s & 0xFFFF) + (s >> 16); return ~(s + (s >> 16)) & 0xFFFF
def rebuild(head, h, seq, sound):
    """The frame number `seq`, from the headers of an earlier one: sequence, time (1920 samples per frame) and IP number count on, the checksum follows."""
    k = seq - struct.unpack(">H", h[30:32])[0] & 0xFFFF; ts = struct.unpack(">I", h[32:36])[0] + 1920 * (k - 65536 if k > 32767 else k) & 0xFFFFFFFF; ip = h[:4] + struct.pack(">H", struct.unpack(">H", h[4:6])[0] + k & 0xFFFF) + h[6:10] + b"\0\0" + h[12:20]
    n = ip[:10] + struct.pack(">H", ip_sum(ip)) + ip[12:] + h[20:30] + struct.pack(">HI", seq, ts) + h[36:]; return head + cobs(n + sound), crc16(head + n)
class Packer:
    def __init__(s, every=25, again=(3, 8)): s.every, s.again = every, again; s.c = {}
    def pack(s, ch, f):
        """The packet for a voice frame of channel ch (0 to 63).  A whole one every `every` frames, at a change, and again some frames after it, not in a row, so that one gap does not take them all."""
        o = opened(f); c = s.c.setdefault(ch, dict(v=0, n=ch * s.every // 64, h=None, due=()))
        c["n"] += 1; seq = o and struct.unpack(">H", o[1][30:32])[0]
        r = rebuild(c["h"][0], c["h"][1], seq, o[2]) if o and c["h"] else None
        if r and r[0] == f and (seq - struct.unpack(">H", c["h"][1][30:32])[0]) & 0xFFFF < 256:      # the receiver only gets the low byte of the number
            if c["n"] % s.every and c["n"] not in c["due"]: c["h"] = o[:2]; return struct.pack(">BHB", c["v"] << 6 | ch, r[1], seq & 255) + o[2]
        elif o: c["v"] ^= 1; c["due"] = [c["n"] + k for k in s.again]
        if o: c["h"] = o[:2]
        return bytes([0x80 | ch, c["v"] if o else 255]) + f        # 255: only this frame, nothing to remember
class Unpacker:
    """packet -> voice frame, or None as long as the channel's headers are not known"""
    def __init__(s): s.c = {}; s.waiting = s.wrong = 0
    def unpack(s, p):
        if len(p) == 136 and p[0] >> 6 == 2:
            f = p[2:]; o = opened(f)
            if o and p[1] < 2: s.c[p[0] & 63] = [p[1], o[0], o[1], struct.unpack(">H", o[1][30:32])[0]]
            return f
        if len(p) != 84 or p[0] >> 7: s.wrong += 1; return None
        c = s.c.get(p[0] & 63)
        if c is None or c[0] != p[0] >> 6: s.waiting += 1; return None
        seq = c[3] + (p[3] - c[3] & 255) & 0xFFFF; f, check = rebuild(c[1], c[2], seq, p[4:])
        if check != p[1] << 8 | p[2]: s.wrong += 1; return None
        c[3] = seq; return f
