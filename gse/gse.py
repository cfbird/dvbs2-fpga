#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""GSE (Generic Stream Encapsulation, ETSI TS 102 606-1) in DVB-S2 baseband frames: packing and unpacking.
Packets never cross a baseband frame; what does not fit is split into fragments with a fragment ID, a total length and a CRC-32."""
import struct
OPV_VOICE, OPV_LIST = 0x88B5, 0x88B6        # protocol types: "local experimental" EtherTypes of IEEE 802, as no numbers are assigned for this
def _table(poly, bits):
    t = []
    for i in range(256):
        c = i << (bits - 8)
        for _ in range(8): c = (c << 1 ^ (poly if c >> (bits - 1) else 0)) & ((1 << bits) - 1)
        t.append(c)
    return t
T8, T32 = _table(0xD5, 8), _table(0x04C11DB7, 32)
def crc8(b):
    c = 0
    for x in b: c = T8[c ^ x]
    return c
def crc32(b):
    c = 0xFFFFFFFF
    for x in b: c = (c << 8 & 0xFFFFFFFF) ^ T32[c >> 24 ^ x]
    return c
LT = {6: 0, 3: 1, 0: 2}
def whole(protocol, label, pdu): d = struct.pack(">H", protocol) + label + pdu; assert len(d) < 4096; return struct.pack(">H", 0xC000 | LT[len(label)] << 12 | len(d)) + d
class Fragments:
    """One PDU that goes out in pieces."""
    def __init__(s, fid, protocol, label, pdu):
        s.fid, s.lt = fid, LT[len(label)]; total = struct.pack(">H", 2 + len(label) + len(pdu)); s.head = total + struct.pack(">H", protocol) + label; s.pdu = pdu; s.crc = struct.pack(">I", crc32(s.head + pdu)); s.at = 0; s.first = True
    def least(s): return 4 + len(s.head) if s.first else 8 if len(s.pdu) - s.at == 1 else 4      # the least room for a piece; the last byte only goes together with the CRC
    def take(s, room):
        """The next piece, at most `room` bytes long; (bytes, was it the last?)"""
        left = len(s.pdu) - s.at
        if not s.first and left + 7 <= min(room, 4097): d = s.pdu[s.at:] + s.crc; return struct.pack(">HB", 0x7000 | len(d) + 1, s.fid) + d, True
        n = min(room - 3 - (len(s.head) if s.first else 0), left - 1, 4094 - len(s.head)); assert n >= 1 or (s.first and left == 1); d = (s.head if s.first else b"") + s.pdu[s.at:s.at + n]      # the last byte stays for the last piece, which also has the CRC
        s.at += n; out = struct.pack(">HB", (0x8000 | s.lt << 12 if s.first else 0x3000) | len(d) + 1, s.fid) + d; s.first = False; return out, False
def bbframe(data, kbch, rolloff=2):
    """Baseband frame of kbch bits: header for one continuous generic stream, constant coding, no ISSY, no null packets taken out.  rolloff: 0, 1, 2 = 0.35, 0.25, 0.20; for 0.15, 0.10, 0.05 the same numbers in turn with 3 (EN 302 307-2)"""
    assert len(data) <= kbch // 8 - 10; h = struct.pack(">BBHHBH", 0x70 | rolloff, 0, 0, 8 * len(data), 0, 0); return h + bytes([crc8(h)]) + data + bytes(kbch // 8 - 10 - len(data))
class Unpacker:
    """Takes baseband frames (bytes, or None for a lost one), gives the PDUs.  Never trusts a length."""
    def __init__(s): s.open = {}; s.n = s.packets = 0; s.bad_header = s.bad_packet = s.crc_errors = s.dropped = s.padding = 0
    def frame(s, f):
        s.n += 1; out = []
        for k in [k for k, v in s.open.items() if s.n - v["n"] > 255]: del s.open[k]; s.dropped += 1
        if f is None: return out
        if len(f) < 10 or crc8(f[:9]) != f[9] or f[0] & 0xCC != 0x40 or f[2] | f[3] or f[5] & 7: s.bad_header += 1; return out
        n = struct.unpack(">H", f[4:6])[0] // 8
        if n + 10 > len(f): s.bad_header += 1; return out
        d = f[10:10 + n]; i = 0; label = None
        while i + 2 <= len(d):
            w = struct.unpack(">H", d[i:i + 2])[0]; S, E, lt, L = w >> 15, w >> 14 & 1, w >> 12 & 3, w & 4095
            if not w & 0xF000: s.padding += len(d) - i; break                 # S = E = 0 and label type 0: the rest is padding
            p = d[i + 2:i + 2 + L]; i += 2 + L
            if len(p) < L: s.bad_packet += 1; break
            ll = (6, 3, 0, 0)[lt]
            if S and E:
                if L < 2 + ll or (lt == 3 and label is None): s.bad_packet += 1; continue
                label = label if lt == 3 else p[2:2 + ll] if ll else None      # "as before" only means a label in the same frame, with no packet without a label in between
                out.append((struct.unpack(">H", p[:2])[0], label or b"", p[2 + ll:], 1)); continue
            if L < (5 if E else 1) or (not S and lt != 3): s.bad_packet += 1; continue
            fid = p[0]; p = p[1:]
            if S:
                if len(p) < 4 + ll or not 2 + ll <= struct.unpack(">H", p[:2])[0] >= len(p) - 2 or (lt == 3 and label is None): s.bad_packet += 1; continue
                if fid in s.open: del s.open[fid]; s.dropped += 1
                label = label if lt == 3 else p[4:4 + ll] if ll else None
                s.open[fid] = dict(n=s.n, total=struct.unpack(">H", p[:2])[0], protocol=struct.unpack(">H", p[2:4])[0], label=label or b"", b=bytearray(p), skip=4 + ll, k=1); continue
            v = s.open.get(fid)
            if v is None: s.dropped += 1; continue
            if len(v["b"]) + len(p) > v["total"] + 2 + 4 * E: del s.open[fid]; s.dropped += 1; continue
            v["b"] += p; v["k"] += 1
            if E:
                del s.open[fid]; b = bytes(v["b"])
                if len(b) != v["total"] + 6 or crc32(b): s.crc_errors += 1; continue       # with its own CRC behind it, the CRC of the whole is 0
                out.append((v["protocol"], v["label"], b[v["skip"]:-4], v["k"]))
        s.packets += len(out); return out
