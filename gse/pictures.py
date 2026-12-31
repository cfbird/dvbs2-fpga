#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Small monochrome pictures beside the voices: a still of 160 x 120 every second, AV1, at most 2250 bytes.  Needs ffmpeg with libaom and Pillow.
  pictures.py make OUT.pic SPEECH.opv [channels=32] [limit=2250] [CHANNEL=VIDEO ...]      a picture for each second of each station's speech: from VIDEO (any format ffmpeg reads), or drawn: somebody who moves the mouth when the station speaks
  pictures.py show OUT.pic CHANNEL NUMBER PICTURE.avif
OUT.pic: number of channels (1 byte); for each channel the number of pictures (1 byte) and for each picture its length (2 bytes, high byte first) and itself.
A picture on the way: station (6 bytes), width / 8, height / 8, CRC-32 of channel, number and all the rest (4 bytes, high byte first), and the bare AV1 data.  The 248 bytes around it that make an AVIF file are nearly always the same, and the receiver adds them."""
import math, os, struct, subprocess, sys, tempfile, zlib
from concurrent.futures import ThreadPoolExecutor
import numpy as np
W, H, LIMIT = 160, 120, 2250
def ffmpeg(args, data=None): return subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin" if data is None else "-y", *args], input=data, check=True, stdout=subprocess.PIPE).stdout
def av1(img, crf):
    """One grey picture (rows of bytes) as an AV1 still"""
    h, w = img.shape; b = ffmpeg(["-f", "rawvideo", "-pix_fmt", "gray", "-s", f"{w}x{h}", "-color_range", "pc", "-i", "-", "-c:v", "libaom-av1", "-still-picture", "1", "-crf", str(crf), "-b:v", "0", "-cpu-used", "3", "-color_range", "pc", "-f", "obu", "-"], img.tobytes())
    return b[2:] if b[:2] == b"\x12\0" else b                       # without the mark that begins a frame in a film
def encode(img, limit=LIMIT):
    """The best quality that fits"""
    lo, hi, best = 8, 63, None
    while lo <= hi:
        q = (lo + hi) // 2; b = av1(img, q)
        if len(b) <= limit: best = b; hi = q - 1
        else: lo = q + 1
    if best is None: raise RuntimeError("the picture does not fit")
    return best
def box(kind, *parts): b = b"".join(parts); return struct.pack(">I4s", 8 + len(b), kind) + b
def header(b):
    """(width, height, level) of an AV1 still, or None if it is anything else: one short sequence header and then only frame data, so that nobody can make a browser unpack a giant"""
    i = 0; kinds = []; out = None
    while i < len(b):
        t = b[i]; n = k = 0; i += 1
        if t & 0x87 != 2: return None                              # each part says how long it is, and has no extension
        while True:
            if i >= len(b) or k > 3: return None
            n |= (b[i] & 127) << 7 * k; k += 1; i += 1
            if not b[i - 1] & 128: break
        if i + n > len(b): return None
        kinds.append(t >> 3 & 15)
        if len(kinds) == 1:
            x = int.from_bytes(b[i:i + min(n, 8)].ljust(8, b"\0"), "big"); at = 64
            def bits(m): nonlocal at; at -= m; return x >> at & (1 << m) - 1
            if kinds != [1] or bits(3) or bits(2) != 3: return None      # profile 0, a still, the short header
            level = bits(5); nw, nh = bits(4) + 1, bits(4) + 1; out = bits(nw) + 1, bits(nh) + 1, level
        i += n
    return out if len(kinds) > 1 and all(k in (3, 4, 6) for k in kinds[1:]) else None
def avif(b, w=W, h=H):
    """The AV1 data as a file that browsers show (AVIF, one grey picture of 8 bits)"""
    full = lambda kind, *p, v=0: box(kind, bytes([v, 0, 0, 0]), *p); level = (header(b) or (0, 0, 0))[2]
    def meta(at): return full(b"meta", full(b"hdlr", bytes(4), b"pict", bytes(13)), full(b"pitm", b"\0\1"), full(b"iloc", b"\x44\0\0\1\0\1\0\0\0\1", struct.pack(">II", at, len(b))), full(b"iinf", b"\0\1", full(b"infe", b"\0\1\0\0av01\0", v=2)),
        box(b"iprp", box(b"ipco", full(b"ispe", struct.pack(">II", w, h)), full(b"pixi", b"\1\x08"), box(b"av1C", bytes([0x81, level, 0x1C, 0]))), full(b"ipma", b"\0\0\0\1\0\1\3\1\2\x83")))
    head = box(b"ftyp", b"avif", bytes(4), b"avifmif1miafMA1B"); return head + meta(len(head) + len(meta(0)) + 8) + box(b"mdat", b)
def wrap(ch, number, station, b, w=W, h=H): a = station + bytes([w // 8, h // 8]); return a + struct.pack(">I", zlib.crc32(bytes([ch, number & 255]) + a + b)) + b
def unwrap(ch, number, p):
    """(station, width, height, AV1 data), or None if it is damaged"""
    if len(p) < 16 or zlib.crc32(bytes([ch, number]) + p[:8] + p[12:]) != struct.unpack(">I", p[8:12])[0]: return None
    w, h = 8 * p[6], 8 * p[7]; x = header(p[12:]); return (p[:6], w, h, p[12:]) if x and x[:2] == (w, h) and w <= 640 and h <= 480 else None
def piece(ch, number, data, at, n): return struct.pack(">BBBHH", 0xC1, ch, number & 255, at, len(data)) + data[at:at + n]
class Pieces:
    """Puts pictures together again.  Pieces come in order; if one is missing, the picture is dropped and the next one counts."""
    def __init__(s): s.c = {}; s.last = {}; s.good = s.lost = s.bad = 0
    def put(s, p):
        """A packet that begins with 0xC1 -> None or (channel, number, station, width, height, AV1 data)"""
        if len(p) < 8 or p[1] > 63: s.bad += 1; return None
        _, ch, number, at, size = struct.unpack(">BBBHH", p[:7])
        if at == 0: s.c[ch] = (number, size, bytearray())
        x = s.c.get(ch)
        if x is None: return None
        if x[:2] != (number, size) or len(x[2]) != at or at + len(p) - 7 > min(size, 20000): del s.c[ch]; return None
        x[2].extend(p[7:])
        if len(x[2]) < size: return None
        del s.c[ch]; u = unwrap(ch, number, bytes(x[2]))
        if u is None: s.bad += 1; return None
        gap = number - s.last.get(ch, number - 1) - 1 & 255; s.last[ch] = number
        if gap == 255: return None                                 # the same one again
        s.lost += gap if gap < 200 else 0; s.good += 1; return ch, number, *u
def draw(ch, t, loud, name):
    """Station ch at second t; loud: 0 to 1, how wide the mouth is open"""
    from PIL import Image, ImageDraw, ImageFont
    g = np.random.default_rng(ch); S = 4; im = Image.new("L", (W * S, H * S), 0); d = ImageDraw.Draw(im); P = lambda *a: [S * x for x in a]; font = lambda n: ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", n * S)
    place = ch % 4; sky = np.linspace((70, 25, 150, 8)[place], (190, 90, 215, 40)[place], H * S)[:, None] * np.ones(W * S); im.paste(Image.fromarray(sky.astype(np.uint8)))
    if place == 0:                                                 # mountains, a mast, clouds that move
        for k in range(3): x = (g.uniform(0, 200) + 3 * t * (1 + k)) % 220 - 30; d.ellipse(P(x, 10 + 9 * k, x + 34, 20 + 9 * k), fill=200)
        top = [(x, 62 - 22 * abs(math.sin(x * .031 + ch)) - 6 * math.sin(x * .11 + ch)) for x in range(0, 165, 5)]; d.polygon([(S * x, S * y) for x, y in top] + P(160, 120) + P(0, 120), fill=60)
        d.line(P(136, 100, 136, 22), fill=230, width=S); [d.line(P(124 + k, 30 + 5 * k, 148 - k, 30 + 5 * k), fill=230, width=S) for k in range(3)]
    elif place == 1:                                               # a shack with receivers; the needles move
        for k in range(3):
            y = 8 + 30 * k; d.rounded_rectangle(P(112, y, 156, y + 25), 3 * S, fill=45, outline=150, width=S); d.pieslice(P(116, y + 5, 138, y + 27), 180, 360, fill=225); a = math.pi * (.15 + .7 * abs(math.sin(ch + k + 1.3 * t))); d.line(P(127, y + 16, 127 - 9 * math.cos(a), y + 16 - 9 * math.sin(a)), fill=20, width=S); d.ellipse(P(143, y + 8, 152, y + 17), fill=170)
    elif place == 2:                                               # a window with snow
        d.rectangle(P(96, 6, 154, 66), fill=60, outline=245, width=2 * S); [d.ellipse(P(x, y, x + 2, y + 2), fill=250) for x, y in ((98 + g.uniform(0, 52), 8 + (g.uniform(0, 54) + 13 * t) % 54) for _ in range(40))]; d.line(P(125, 6, 125, 66), fill=245, width=S); d.line(P(96, 36, 154, 36), fill=245, width=S)
    else:                                                          # stars and a satellite
        [d.point(P(*g.uniform(0, (160, 100))), fill=int(g.uniform(120, 255))) for _ in range(300)]; x, y = (20 * ch + 17 * t) % 180 - 10, 14 + 5 * math.sin(t); d.rectangle(P(x - 3, y - 3, x + 3, y + 3), fill=220); d.rectangle(P(x - 14, y - 2, x - 5, y + 2), fill=140); d.rectangle(P(x + 5, y - 2, x + 14, y + 2), fill=140)
    if ch == 19:                                                   # twenty minutes into the future: a head that only exists in the computer, before turning stripes
        im.paste(Image.fromarray(np.where((np.add.outer(np.arange(H * S) * math.cos(t), np.arange(W * S) * math.sin(t + .6)) // (7 * S)) % 2, 215, 70).astype(np.uint8))); x, y = 80 + (0, 7, -5)[int(t) % 3], 56; d.polygon(P(x - 44, 120, x - 34, 88, x + 34, 88, x + 44, 120), fill=235); d.polygon(P(x - 6, 88, x + 6, 88, x + 3, 118, x - 3, 118), fill=20)
        d.polygon(P(x - 22, y - 26, x + 22, y - 26, x + 21, y + 12, x + 11, y + 30, x - 11, y + 30, x - 21, y + 12), fill=185); d.polygon(P(x - 24, y - 20, x - 20, y - 40, x + 12, y - 44, x + 25, y - 32, x + 23, y - 20), fill=245); d.polygon(P(x - 21, y - 10, x + 21, y - 10, x + 17, y + 3, x + 3, y + 3, x, y - 4, x - 3, y + 3, x - 17, y + 3), fill=8); m = 1 + 5 * loud; d.rectangle(P(x - 10, y + 17 - m, x + 10, y + 17 + m), fill=30); d.rectangle(P(x - 9, y + 17 - m * .6, x + 9, y + 17), fill=250)
        d.rectangle(P(0, 105, 160, 120), fill=10); d.text(P(4, 106), name, fill=255, font=font(10)); d.text(P(156, 106), f"{int(t):02d} s", fill=200, font=font(10), anchor="ra"); a = np.array(im.resize((W, H), Image.LANCZOS)); k = 20 + 23 * int(t) % 60; a[k:k + 9] = np.roll(a[k:k + 9], 11, 1); return a      # one stripe out of place
    x, y = 62 + 3 * math.sin(.9 * t + ch), 60 + 1.5 * math.sin(1.7 * t + ch); skin = int(g.uniform(95, 225)); hair = int(g.uniform(15, 240)); look = ch // 4 % 4      # the operator
    d.rounded_rectangle(P(x - 38, 92, x + 38, 140), 14 * S, fill=int(g.uniform(40, 200))); d.rectangle(P(x - 8, y + 20, x + 8, y + 38), fill=int(skin * .85)); d.ellipse(P(x - 23, y - 31, x + 23, y + 17), fill=hair); d.ellipse(P(x - 20, y - 26, x + 20, y + 28), fill=skin)
    if look == 1: d.rectangle(P(x - 22, y - 27, x + 22, y - 18), fill=30); d.rectangle(P(x - 15, y - 42, x + 15, y - 24), fill=30)
    if look == 2: d.arc(P(x - 25, y - 34, x + 25, y + 16), 180, 360, fill=15, width=3 * S); [d.ellipse(P(x + s - 5, y - 10, x + s + 5, y + 8), fill=15) for s in (-24, 24)]
    if look == 3: d.ellipse(P(x - 16, y + 12, x + 16, y + 38), fill=hair)
    for s in (-8, 8):
        if (t + ch) % 5: d.ellipse(P(x + s - 4, y - 7, x + s + 4, y + 1), fill=250); d.ellipse(P(x + s - 2, y - 5, x + s + 2, y - 1), fill=10)
        else: d.line(P(x + s - 4, y - 3, x + s + 4, y - 3), fill=20, width=S)
        if ch % 3 == 0: d.ellipse(P(x + s - 7, y - 10, x + s + 7, y + 4), outline=20, width=S)
    d.line(P(x, y, x - 2, y + 7, x + 1, y + 7), fill=int(skin * .6), width=S); m = 1 + 7 * loud; d.ellipse(P(x - 8, y + 15 - m, x + 8, y + 15 + m), fill=35)
    d.rectangle(P(0, 105, 160, 120), fill=10); d.text(P(4, 106), name, fill=255, font=font(10)); d.text(P(156, 106), f"{int(t):02d} s", fill=200, font=font(10), anchor="ra")
    a = np.asarray(im.resize((W, H), Image.LANCZOS), np.float32) + np.random.default_rng((ch, int(t))).normal(0, 2, (H, W)); return np.clip(a, 0, 255).astype(np.uint8)
def film(path, seconds):
    """A picture a second out of a video, cut to 4:3"""
    b = ffmpeg(["-i", path, "-an", "-vf", f"fps=1:round=near,scale={W}:{H}:force_original_aspect_ratio=increase:flags=lanczos,crop={W}:{H}", "-frames:v", str(seconds), "-pix_fmt", "gray", "-f", "rawvideo", "-"]); return np.frombuffer(b, np.uint8).reshape(-1, H, W)
def make(out, speech_file, given={}, channels=32, limit=LIMIT):
    import speech, voices; L = speech.load(speech_file); jobs = []
    for ch in range(channels):
        n = max(1, round(len(L[ch]) / 25))
        if ch in given: p = list(film(given[ch], n)); jobs.append(p + p[-1:] * (n - len(p))); continue      # the last one stays during the pause
        dec = speech.Decoder(); r = np.array([np.sqrt(np.mean(dec.decode(f).astype(np.float32) ** 2)) for f in L[ch]]); jobs.append([(ch, k, float(np.clip(r[min(25 * k + 2, len(r) - 1)] / (r.max() * .6), 0, 1)), voices.call(ch)) for k in range(n)])
    one = lambda a: encode(draw(*a) if isinstance(a, tuple) else a, limit)
    with ThreadPoolExecutor(os.cpu_count()) as pool: done = list(pool.map(one, [a for j in jobs for a in j]))
    d = bytes([channels]); i = 0
    for j in jobs: d += bytes([len(j)]) + b"".join(struct.pack(">H", len(x)) + x for x in done[i:i + len(j)]); i += len(j)
    open(out, "wb").write(d)
def load(path):
    """For each channel the list of its pictures"""
    b = open(path, "rb").read(); i = 1; out = []
    for _ in range(b[0]):
        n = b[i]; i += 1; out.append([])
        for _ in range(n): k, = struct.unpack(">H", b[i:i + 2]); out[-1].append(b[i + 2:i + 2 + k]); i += 2 + k
    if i != len(b) or not all(out): raise RuntimeError(f"{path} is damaged")
    return out
if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if "=" not in x]; o = dict(x.split("=", 1) for x in sys.argv[1:] if "=" in x)
    if a[:1] == ["make"] and len(a) == 3:
        make(a[1], a[2], {int(k) - 1: f for k, f in o.items() if k.isdigit()}, int(o.get("channels", 32)), int(o.get("limit", LIMIT))); L = load(a[1]); n = [len(x) for p in L for x in p]; print(f"{len(L)} channels, {len(n)} pictures of {min(n)} to {max(n)} bytes, {np.mean(n):.0f} on average")
    elif a[:1] == ["show"] and len(a) == 5: open(a[4], "wb").write(avif(load(a[1])[int(a[2]) - 1][int(a[3])]))
    else: sys.exit(__doc__)
