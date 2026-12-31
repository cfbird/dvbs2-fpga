#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Tests of film.py without CyberEther: a made-up film of its window stands in.   check_film.py SPEECH.opv PICTURES.pic      DVB as for through.py"""
import contextlib, io, json, os, subprocess, sys, tempfile
H = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, H)
import numpy as np, film, pictures, speech, through, voices as v; from signals import M, ROLL, channel
v.SPEECH = speech.load(sys.argv[1]); v.PICS = pictures.load(sys.argv[2]); bad = 0
def report(what, ok, more=""): global bad; bad += not ok; print("ok   " if ok else "WRONG", what, more, flush=True)
def recording(d, mode, rate, seconds, esn0, change=lambda x: x, noise=1., short=False, **k):
    """A recording and what CyberEther would show of it (only the mark); gives the number of frames, voice frames and pictures sent"""
    con, r = mode.split("-"); pls = next(p for p, m in M.items() if m == ("short" if short else "normal", r, {"QPSK": 2, "8PSK": 3, "16APSK": 4, "32APSK": 5}[con], 1)); F, sent, m = v.run(mode, rate, seconds, label=0, rolloff=ROLL, small=True, **k)
    x = channel(through.modulate(pls, F[:1] + F), esn0).reshape(-1, 2).astype(float); x = change(x); g = np.random.default_rng(3); s = np.sqrt(np.mean(x[-20000:] ** 2) / (1 + 10 ** (esn0 / 10) / 2)); q = g.normal(size=(int(noise * 2 * rate), 2)) * s; np.concatenate([q, x]).round().clip(-32768, 32767).astype(np.int16).tofile(d + "/x.i16")
    subprocess.run([sys.executable, H + "/film.py", "prepare", d + "/x.i16", d, f"rate={2 * rate}"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); J = json.load(open(d + "/times.json")); a, b, w, h = film.CONS; t0 = film.MARK + 1.2
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"color=black:s={film.WIN[0]}x{film.WIN[1]}:r={film.FPS}", "-vf", f"drawbox=x={a + w // 3}:y={b + h // 3}:w={w // 3}:h={h // 3}:color=white:t=fill:enable='between(t,{t0 - .001},{t0 + .4})'", "-t", f"{film.PRE + J['seconds'] + 2}", "-c:v", "libx264", "-preset", "ultrafast", d + "/grab.mkv"], check=True); return len(F), len(sent), len(m.waits)
def make(d, *o): r = subprocess.run([sys.executable, H + "/film.py", "make", d, d + "/o.mp4", *o], capture_output=True, text=True); return r.returncode, (r.stdout + r.stderr).strip()
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    f, s, p = recording(d, "32APSK-3_4", 326e3, 6, 24, channels=32); c, out = make(d, "every=1"); report("everything arrives: nothing is lost", c == 0 and f"{f} frames, 0 lost; {s} voice frames, 0 lost; {p} pictures, 0 lost" in out, out.partition(": ")[2])
    y = np.fromfile(d + "/points.cf32", np.complex64); q = film.frames(d); a = int(film.PRE * 326e3); k = np.array([a + s0 for s0, _ in q[2]]); on = y.real < 8
    report("  the points stand where their frames are", all(on[i + 90:i + 1500].all() and not on[i + 1:i + 89].any() for i in k[1:-1]), f"{len(k)} frames"); report("  the mark is found", abs(film.zero(d)[0] - film.PRE - 1.2) < .05)
    V, P, Q, L, dt = film.received(d, json.load(open(d + "/times.json"))); names = list(V)
    for h, n in (("1, 2", {"TEST-01", "TEST-02"}), ("test-03", {"TEST-03"}), (" 4 ,5", {"TEST-04", "TEST-05"})):
        seen = set(); im = film.image; who = {b: k for k, x in P.items() for _, b in x}; film.image = lambda b: (seen.add(who[b]), im(b))[1]; 
        with contextlib.redirect_stdout(io.StringIO()): film.make(d, d + "/o.mp4", {"hide": h, "listen": "20"})
        film.image = im; report(f"hide={h}: no picture of them is even opened", not seen & n and len(seen) == 32 - len(n))
    for o in (["hide=77"], ["hide=1", "listen=1"], ["hide=1", "tracks=" + d + "/o.mkv"], ["listen=99"], ["listen=1:0"]): c, out = make(d, *o); report(" ".join(o).replace(d + "/", "") + ": refused", c != 0 and "Traceback" not in out, out)
    a = speech.file(d + "/o.mp4", trim=False); report("the sound is there", np.abs(a.astype(int)).max() > 3000)
    def fade(x): g = np.random.default_rng(4); a, b = int(2.5 * 652e3), int(4.5 * 652e3); x[a:b] = g.normal(size=(b - a, 2)) * 100; return x
    f, s, p = recording(d, "32APSK-3_4", 326e3, 7, 24, fade, channels=32); V, P, Q, L, dt = film.received(d, json.load(open(d + "/times.json"))); c, out = make(d, "listen=20"); n = [int(x.split()[0]) for x in out.partition("s; ")[2].replace(";", ",").split(", ")] if c == 0 else [0] * 6; report("two seconds without a signal, the receiver has to start again: all counts are right", c == 0 and n[0] + n[1] == f and n[2] + n[3] == s and n[4] + n[5] == p and n[1] > 40, f"{out.partition(': ')[2]}; sent {f}, {s}, {p}")
    t = [x for x, g in L if not g]; report("  and the losses stand where they were", 3.3 < min(t) < 3.7 and 5.3 < max(t) < 6, f"{min(t):.2f} to {max(t):.2f} s")
    recording(d, "32APSK-3_4", 326e3, 3, 24, noise=0, channels=32); c, out = make(d); report("no noise in front", c == 0, out.partition(": ")[2])
    f, s, p = recording(d, "QPSK-3_4", 100e3, 6, 6, channels=2, noise=8); c, out = make(d, "every=1"); report("QPSK 3/4 at 6 dB, 100,000 symbols a second, two stations, more noise than signal", c == 0 and f"{s} voice frames, 0 lost" in out, out.partition(": ")[2] + f"; sent {f}, {s}, {p}")
b = v.PICS[0][0]; report("bytes that are no picture: no crash", film.image(b"") is None and film.image(pictures.avif(b[:8] + b"\x32\x01\0")) is None and film.image(pictures.avif(b)).size == (160, 120))
print("all right" if not bad else f"{bad} WRONG"); sys.exit(bad > 0)
