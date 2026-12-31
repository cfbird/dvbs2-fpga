#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""A recording off the air -> a video: spectrum, waterfall and constellation, drawn by CyberEther (https://cyberether.org), and beside them the 32 stations with pictures and sound, all at the time they came in.
  film.py prepare SAMPLES.i16 FOLDER [rate=652e3] [freq=925.1e6] [min=-110] [max=-65]      runs the receiver's model over the samples (2 per symbol, as `dvb_b210_rx IMAGE raw` records them) and writes what CyberEther shows
  film.py grab FOLDER                                               plays that in CyberEther and films its window, in real time.  X11 only; the window must stay open and as it is
  film.py make FOLDER OUT.mp4 [title=TEXT] [note=TEXT] [listen=20,4,11:6] [every=4] [hide=1] [tracks=OUT.mkv]
min, max: range of the spectrum in dB.
listen: whose voice is heard, in turn, `every` seconds each or as many as after the colon.  hide: these stations stay dark and are never heard; only the sums still count them, and FOLDER has everything that was received.  tracks: the same video with the sound of every station on a track of its own.
For stations that talk all the time.  What is lost shows in the numbers of what comes before and after it; so a loss at the very beginning or end is not counted.
Needs CyberEther 2.1 (CYBERETHER=PATH if it is not called cyberether), ffmpeg, xwininfo and Pillow; DVB as for through.py."""
import bisect, io, json, os, signal, struct, subprocess, sys, tempfile, time
H = os.path.dirname(os.path.abspath(__file__)); R = os.environ.get("DVB", H + "/.."); sys.path[:0] = [H, R + "/demod/sim"]
import numpy as np
FPS = 30; WIN = (900, 1300); SPEC = (40, 196, 700, 468); CONS = (40, 750, 436, 436); # the window of CyberEther; x, y, width, height of the two plots in it
SPS = 2; NFFT = 4096; PRE, MARK = 2, 1      # seconds in front of the recording, and when in them the mark comes by which film and recording are brought together
def flow(d, rate, freq, low, high):
    """The flowgraph"""
    def block(name, module, config, source=None, x=0, y=0, width=300, height=None):
        port = "signal" if module == "constellation" else "buffer"; out = "signal" if source and "rate" not in source and "pace" not in source else "buffer"
        s = f"  - name: {name}\n    module: {module}\n    device: cpu\n    runtime: native\n    provider: generic\n    config:" + ("".join(f"\n      {k}: {json.dumps(v)}" for k, v in config.items()) or " {}") + "\n"
        if source: s += f"    input:\n      {port}: '${{graph.{source}.output.{out}}}'\n"
        return s + f"    meta:\n      node: {{x: {x}, y: {y}, width: {width}}}\n" + (f"      surface_default: {{attachedHeight: {height}, detached: false}}\n" if height else "")
    reader = lambda f, n: {"filepath": f"{d}/{f}", "fileFormat": "raw", "dataType": "CF32", "batchSize": n, "loop": False, "playing": True}
    return "---\nversion: 2\ntitle: Voices and pictures in one carrier\ngraph:\n" + "".join((
        block("radio", "file_reader", reader("samples.cf32", NFFT), y=1600), block("radio_rate", "signal_attributes", {"sampleRate": rate, "frequency": freq}, "radio", 350, 1600), block("radio_pace", "throttle", {"pacing": "sampleRate"}, "radio_rate", 700, 1600),
        block("spectrum", "spectrum_analyzer", {"rangeMin": low, "rangeMax": high, "lineplotAveraging": 12, "waterfallAveraging": 2, "waterfallHeight": 512}, "radio_pace", 0, 0, 760, 505),
        block("symbols", "file_reader", reader("points.cf32", min(max(int(rate / SPS / 40), 256), 8192)), y=2100), block("symbols_rate", "signal_attributes", {"sampleRate": rate / SPS}, "symbols", 350, 2100), block("symbols_pace", "throttle", {"pacing": "sampleRate"}, "symbols_rate", 700, 2100),
        block("constellation", "constellation", {}, "symbols_pace", 0, 664, 478, 468)))
def frames(d):
    """What the receiver's model gave: the mode, symbols per frame, and of each frame the first symbol and the soft bits"""
    from signals import read, T
    q = read(d + "/m")
    if not q: sys.exit("the receiver found no signal")
    k = [z[0] for z in q]; pls = max(set(k), key=k.count); return pls, T[pls][3], [(z[1], z[5]) for z in q if z[0] == pls]
def prepare(samples, d, o):
    os.makedirs(d, exist_ok=True); rate = float(o.get("rate", 652e3)); subprocess.run([R + "/decoder/work/model", samples, d + "/m", "dump=1"], check=True, stderr=subprocess.DEVNULL); g = np.random.default_rng(1)
    x = np.fromfile(samples, np.int16).astype(np.float32); x = (x[0::2] + 1j * x[1::2]).astype(np.complex64) / 32768; n = int(PRE * rate / SPS)
    np.concatenate([(g.normal(size=(n * SPS, 2)) * 1e-7).astype(np.float32).view(np.complex64)[:, 0], x]).tofile(d + "/samples.cf32"); y = np.full(n + len(x) // SPS, 9 + 9j, np.complex64)      # 9: outside the picture, no signal
    p = np.loadtxt(d + "/m.points", dtype=np.int64, ndmin=2)
    if len(p): z = p[:, 0] + 1j * p[:, 1]; b = np.arange(0, len(z), 8192); s = np.sqrt(np.add.reduceat(abs(z) ** 2, b) / np.diff(np.append(b, len(z)))); k = p[:, 2] < len(x) // SPS; y[n + p[k, 2]] = (z / np.repeat(np.maximum(s, 1), np.diff(np.append(b, len(z)))) * .62)[k]
    a, m = int(MARK * rate / SPS), int(.4 * rate / SPS); y[a:a + m] = g.uniform(-.3, .3, (m, 2)) @ (1, 1j); y.tofile(d + "/points.cf32")
    json.dump({"seconds": len(x) / rate, "rate": rate}, open(d + "/times.json", "w")); open(d + "/flow.yml", "w").write(flow(os.path.abspath(d), rate, float(o.get("freq", 925.1e6)), float(o.get("min", -110)), float(o.get("max", -65)))); print(f"{len(x) / rate:.1f} s, {len(frames(d)[2])} frames")
def grab(d):
    T = json.load(open(d + "/times.json"))["seconds"]; log = open(d + "/cyberether.log", "w")
    old = windows(); p = subprocess.Popen([os.environ.get("CYBERETHER", "cyberether"), "run", "--dependency-policy", "deny", "--size", "%dx%d" % WIN, "--framerate", "60", d + "/flow.yml"], stdout=log, stderr=log, start_new_session=True)
    try:
        for _ in range(300):
            w = [x for x in windows() if x not in old]
            if w or p.poll() is not None: break
            time.sleep(.1)
        if not w: sys.exit("no window of CyberEther; see cyberether.log")
        time.sleep(.5); subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "x11grab", "-draw_mouse", "0", "-framerate", str(FPS), "-window_id", w[0], "-i", os.environ.get("DISPLAY", ":0"), "-t", f"{PRE + T + 3:.1f}", "-c:v", "libx264rgb", "-preset", "ultrafast", "-crf", "10", d + "/grab.mkv"], check=True)
    finally:
        if p.poll() is None: os.killpg(p.pid, signal.SIGTERM); p.wait()
def windows(): return [l.split()[0] for l in subprocess.run(["xwininfo", "-root", "-tree"], capture_output=True, text=True, check=True).stdout.splitlines() if '("cyberether"' in l]
def zero(d):
    """Where in the film the recording begins, in seconds"""
    x, y, w, h = CONS; g = subprocess.run(["ffmpeg", "-v", "error", "-i", d + "/grab.mkv", "-vf", f"crop={w // 8}:{h // 8}:{x + w // 2}:{y + h // 2},scale=1:1:flags=area", "-f", "rawvideo", "-pix_fmt", "gray", "-"], stdout=subprocess.PIPE, check=True).stdout
    g = np.frombuffer(g, np.uint8); k = int(np.argmax(g > 90))
    if not k: sys.exit("the mark is not to be seen in the film; is the window of CyberEther as it should be?")
    return k / FPS + PRE - MARK, len(g) / FPS
def received(d, J):
    """Per station its voice (time, number, sound), pictures (time, file) and times of lost pictures; all frames (time, right or not); how long a frame takes"""
    import compact, gse, listen, pictures, voices; from signals import decode
    pls, length, F = frames(d); out, good, _, _ = decode(pls, np.array([f[1] for f in F])); n = int(np.flatnonzero(good).max(initial=-1)) + 1; dt = length * SPS / J["rate"]      # what comes after the last good one is noise
    if not n: sys.exit("no frame could be decoded")
    u, un, pc = gse.Unpacker(), compact.Unpacker(), pictures.Pieces(); V, P, Q, L, last = {}, {}, {}, [], {}; old = None
    for (s, _), f, g in zip(F[:n], out, good):
        for k in range(round((s - old) / length) - 1 if old is not None else 0): L.append(((old + (k + 2) * length) * SPS / J["rate"], False)); u.frame(None)      # frames that the receiver did not even notice
        old = s; t = (s + length) * SPS / J["rate"]; L.append((t, bool(g)))
        for p, l, c, _ in u.frame(np.packbits(f).tobytes() if g else None):
            if p == gse.OPV_LIST and c[:1] == b"\xc1":
                k = pc.lost; x = pc.put(c); who = x and voices.name(x[2])
                if x and listen.proper(who): k = pc.lost - k; a = last.get(who, t); Q.setdefault(who, []).extend(a + (t - a) * (i + 1) / (k + 1) for i in range(k)); last[who] = t; P.setdefault(who, []).append((t, pictures.avif(x[5], x[3], x[4])))
                continue
            if p == gse.OPV_LIST: c = un.unpack(c) if c[:1] < b"\xc0" else None
            elif p != gse.OPV_VOICE: continue
            o = c and compact.opened(c)
            if o and o[1][28] == 0x80 and o[1][29] & 127 == 96 and listen.proper(voices.name(o[0][:6])): V.setdefault(voices.name(o[0][:6]), []).append((t, struct.unpack(">H", o[1][30:32])[0], o[2]))
    return {k: V[k] for k in sorted(sorted(V, key=lambda k: -len(V[k]))[:32])}, P, Q, L, dt
def image(b):
    """None if it is no picture after all"""
    from PIL import Image
    with tempfile.NamedTemporaryFile(suffix=".avif") as f:
        f.write(b); f.flush()
        try: return Image.open(io.BytesIO(subprocess.run(["ffmpeg", "-v", "quiet", "-nostdin", "-i", f.name, "-frames:v", "1", "-f", "image2pipe", "-c:v", "png", "-"], stdout=subprocess.PIPE, check=True, timeout=10).stdout)).convert("RGB")
        except (subprocess.SubprocessError, OSError, ValueError): return None
def make(d, out, o):
    from PIL import Image, ImageDraw, ImageFont; from signals import M, ROLL; import speech
    J = json.load(open(d + "/times.json")); V, P, Q, L, dt = received(d, J); names = list(V)
    if not names: sys.exit("no voice in it")
    wait = dt + .16; start = max(L[0][0] - dt - 1, 0); end = L[-1][0] + wait + .05; begin, long = zero(d); count = int((end - start) * FPS); N, RATE = speech.N, speech.RATE; total = int((end - start + 1) * RATE) // 1600 * 1600
    if long < begin + min(end, J["seconds"]): sys.exit("the film of the window is too short")
    def called(x):                                                 # 7: TEST-07, or a station that is called 7
        x = x.strip().upper(); r = [n for n in names if n == x or x.isdigit() and n == f"TEST-{int(x):02d}"]
        if not r: sys.exit(f"{x} is not on the air; there are " + ", ".join(names))
        return r
    hide = {n for x in o.get("hide", "").split(",") if x.strip() for n in called(x)}; tour = [x.split(":") for x in o["listen"].split(",")] if "listen" in o else [[n] for n in names if n not in hide]; last = [float(x[1]) if x[1:] else float(o.get("every", 4)) for x in tour]; tour = [called(x[0])[0] for x in tour]
    if hide & set(tour) or hide and "tracks" in o: sys.exit("a hidden station cannot be heard")
    if not tour or min(last) <= 0: sys.exit("nobody to listen to")
    pcm, level, gone, voice = {}, {}, [], []
    for n in names:                                                # every station plays `wait` (0.2 s) after its first voice frame came in
        t0, k0, _ = V[n][0]; got = {}; high = 0
        for t, k, s in V[n]:
            k = high + ((k - k0 - high + 32768 & 65535) - 32768)
            if k < 0 or k in got or t > t0 + wait + k * .04 or k > (end - t0) * 25 + 25: continue
            high = max(high, k); got[k] = s; voice.append(t - start)
        dec = speech.Decoder(); a = np.zeros(total, np.int16); at = int((t0 + wait - start) * RATE); gone += [t0 + k * .04 - start for k in range(high) if k not in got]
        for k in range(high + 1):
            y = dec.decode(got.get(k)); i = at + k * N
            if y is not None and 0 <= i <= total - N: a[i:i + N] = y
        pcm[n] = a; b = a.reshape(-1, 1600).astype(float); level[n] = np.clip((20 * np.log10(np.sqrt((b ** 2).mean(axis=1)) / 32768 + 1e-6) + 50) / 40, 0, 1)
    gone.sort(); voice.sort(); first = min(V[n][0][0] for n in names) + wait - start; until = np.cumsum(last); who = lambda t: tour[min(int(np.searchsorted(until, max(t - first, 0) % until[-1], "right")), len(tour) - 1)]
    turn = [who(k / 200) for k in range(total // 240 + 1)]; mix = np.zeros(total)
    for n in set(tour): g = np.convolve([x == n for x in turn], np.ones(8) / 8, "same"); mix += np.interp(np.arange(total) / 240, np.arange(len(g)), g) * pcm[n]
    cut = int((end - start) * RATE); speech.wav(d + "/sound.wav", np.clip(mix, -32767, 32767).astype(np.int16)[:cut])
    def font(size, bold=False):
        for f in ("NotoSans-Bold.ttf" if bold else "NotoSans-Regular.ttf", "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf"):
            try: return ImageFont.truetype(f, size)
            except OSError: pass
        return ImageFont.load_default(size)
    small, plain, head, big, top, name = font(14), font(18), font(18, True), font(28, True), font(30, True), font(44, True); note = font(16); BG, INK, DIM, LINE, BLUE = "#0b0b0c", "#f2f2f2", "#a6a6a6", "#34343a", "#338ced"
    X, Y, TW, TH = 760, 104, 132, 99; box = {n: (X + i % 8 * 143, 488 + i // 8 * 144) for i, n in enumerate(names)}; _, code, bits, _ = M[frames(d)[0]]; con = {2: "QPSK", 3: "8PSK", 4: "16APSK", 5: "32APSK"}[bits]; sym = J["rate"] / SPS
    pic = {n: [(t - start, b) for t, b in P.get(n, [])] for n in names if n not in hide}; views = {}; drawn = {}; base = Image.new("RGB", (1920, 1080), BG); D = ImageDraw.Draw(base)
    D.text((24, 14), o.get("title", f"{len(names)} station{'s' * (len(names) > 1)} with voice{' and pictures' * bool(P)} in one {sym * (1 + ROLL) / 1e3:.0f} kHz carrier"), fill=INK, font=top); D.text((1896, 24), o.get("note", ""), fill=DIM, font=plain, anchor="ra")
    for x, y, s in ((24, 74, "Spectrum and waterfall"), (24, 588, "Constellation, " + con), (X, 74, "Stations")): D.text((x, y), s, fill=INK, font=head)
    D.text((724, 76), "drawn by CyberEther", fill=DIM, font=note, anchor="ra")
    for i, s in enumerate((f"{con}, code rate {code.replace('_', '/')}", f"{sym:,.0f} symbols a second", f"Roll-off {ROLL}")): D.text((488, 936 + 24 * i), s, fill=DIM, font=note)
    for i, s in enumerate(["Voice: Opus, 16 kbit/s, all the time"] + ["Picture: 160 x 120, a new one every second"] * bool(P) + [f"All {len(names)} are received at once; the sound goes from one to the next"] * (len(names) > 1)): D.text((X + 512, Y + 218 + 28 * i), s, fill=DIM, font=plain)
    for n, (x, y) in box.items():
        D.rectangle((x, y, x + TW - 1, y + TH - 1), fill="#17171a"); D.text((x + 1, y + TH + 2), n, fill=INK, font=small)
        if n in hide: D.text((x + TW // 2, y + TH // 2), "not shown", fill=DIM, font=small, anchor="mm")
    crop = lambda c: "crop=%d:%d:%d:%d" % (c[2], c[3], c[0], c[1])
    p = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "1920x1080", "-r", str(FPS), "-i", "-", "-ss", f"{begin + start:.3f}", "-i", d + "/grab.mkv", "-i", d + "/sound.wav", "-filter_complex", f"[1:v]split[p][q];[p]{crop(SPEC)}[s];[q]{crop(CONS)}[c];[0:v][s]overlay=24:{Y}[z];[z][c]overlay=24:620[v]",
        "-map", "[v]", "-map", "2:a", "-c:a", "aac", "-b:a", "128k", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "slow", "-crf", "21", "-r", str(FPS), "-movflags", "+faststart", "-t", f"{count / FPS:.3f}", out], stdin=subprocess.PIPE)
    now = dict.fromkeys(pic, -1); shown = sorted(t - start for n in names for t, _ in P.get(n, [])); right = [t - start for t, g in L if g]; wrong = [t - start for t, g in L if not g]; miss = sorted(t - start for n in names for t in Q.get(n, []))
    for i in range(count):
        t = i / FPS; me = who(t); live = t >= first
        for n in pic:
            k = bisect.bisect(pic[n], t, key=lambda x: x[0]) - 1
            if k > now[n] and t - drawn.get(n, -1) >= .2:          # never more than five a second, whatever is sent
                now[n] = k; drawn[n] = t; x = image(pic[n][k][1])
                if x: views[n] = x; base.paste(x.resize((TW, TH), Image.LANCZOS), box[n])
        im = base.copy(); D = ImageDraw.Draw(im)
        for n, (x, y) in box.items():
            l = 0 if n in hide else level[n][min(i, len(level[n]) - 1)]; D.rounded_rectangle((x, y + TH + 24, x + TW - 1, y + TH + 29), 3, fill="#26262b")
            if l > .03: D.rounded_rectangle((x, y + TH + 24, x + max(6, int(l * (TW - 1))), y + TH + 29), 3, fill=BLUE)
        if me in views: im.paste(views[me].resize((480, 360), Image.LANCZOS), (X, Y))
        else: D.rectangle((X, Y, X + 479, Y + 359), fill="#17171a")
        x = X + 512; D.text((x, Y - 2), "Listening to" if live else "Waiting for a signal", fill=DIM, font=plain)
        if live: D.text((x, Y + 22), me, fill=INK, font=name); a, b = box[me]; D.rounded_rectangle((a - 4, b - 4, a + TW + 3, b + TH + 33), 6, outline=BLUE, width=3)
        for k in range(75):                                        # its sound in the last 2.5 seconds
            j = i - 74 + k; l = level[me][j] if j >= 0 and j / FPS >= first and who(j / FPS) == me else 0; h = 2 + int(l * 44); D.rectangle((x + 8 * k, Y + 150 - h, x + 8 * k + 4, Y + 150 + h), fill=BLUE if l > .03 else LINE)
        for k, (s, a, b) in enumerate((("Carrier frames", right, wrong), ("Voice frames", voice, gone), ("Pictures", shown, miss))):
            y = 628 + 100 * k; D.text((488, y), s, fill=DIM, font=plain); D.text((488, y + 20), f"{bisect.bisect(a, t):,}", fill=INK, font=big); D.text((488, y + 58), f"{bisect.bisect(b, t):,} lost", fill=DIM, font=note)
        p.stdin.write(im.tobytes())
    p.stdin.close()
    if p.wait(): sys.exit("ffmpeg failed")
    print(f"{out}: {count / FPS:.1f} s; {len(right)} frames, {len(wrong)} lost; {len(voice)} voice frames, {len(gone)} lost; {len(shown)} pictures, {len(miss)} lost")
    if "tracks" in o:
        with tempfile.TemporaryDirectory(dir=d) as t:
            a, m = [], ["-metadata:s:a:0", "title=All in turn"]
            for k, n in enumerate(names): speech.wav(f"{t}/{k}.wav", pcm[n][:cut]); a += ["-i", f"{t}/{k}.wav"]; m += [f"-metadata:s:a:{k + 1}", "title=" + n, f"-disposition:a:{k + 1}", "0"]
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", out, *a, "-map", "0:v", "-map", "0:a", *(x for k in range(len(names)) for x in ("-map", f"{k + 1}:a")), "-c:v", "copy", "-c:a", "libopus", "-b:a", "32k", *m, o["tracks"]], check=True)
if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if "=" not in x]; o = dict(x.split("=", 1) for x in sys.argv[1:] if "=" in x)
    if a[:1] == ["prepare"] and len(a) == 3: prepare(a[1], a[2], o)
    elif a[:1] == ["grab"] and len(a) == 2: grab(os.path.abspath(a[1]))
    elif a[:1] == ["make"] and len(a) == 3: make(a[1], a[2], o)
    else: sys.exit(__doc__)
