#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Plays one of the stations in a carrier with many voices.  A page in the browser of this computer shows them all: who is on, who is talking, their pictures if they send some, and a click listens in.
  listen.py FILE                    packets that dvb_b210_rx or through.py has written, at the speed they came
  listen.py FILE follow=1           a file that is still being written
  dvb_b210_rx IMAGE live ... - | listen.py -
Options: station=TEST-07, page=8064 (0: none), depth=3 (40 ms frames kept before a station begins), loop=1, save=FOLDER (keeps every picture), out=FILE.wav (no loudspeaker, no page, as fast as it goes; needs station).  Needs libopus and aplay."""
import fcntl, http.server, json, os, select, struct, subprocess, sys, threading, time, urllib.parse
import numpy as np
import compact, pictures, speech
from gse import OPV_VOICE, OPV_LIST
from voices import name
T = .04
def apart(a, b): return (a - b + 32768 & 65535) - 32768            # of two 16-bit numbers
class Station:
    """One voice: frames wait here in order until their turn.  next: the number whose turn it is; last: the one that was due when the station fell silent"""
    def __init__(s): s.buf = {}; s.next = s.last = s.far = None; s.run = False; s.dec = speech.Decoder(); s.level = 0.; s.good = s.lost = s.late = s.skipped = s.held = s.back = s.wait = s.age = s.many = s.ticks = 0; s.least = 99
    def begin(s, n): s.buf.clear(); s.next = n; s.far = None; s.run = False; s.held = s.back = s.age = 0
    def stop(s): s.last = s.next; s.begin(None)
    def put(s, n, sound):
        due = s.last if s.next is None else s.next
        d = 0 if due is None else apart(n, due)
        if abs(d) >= 50:                                           # another place in the numbers: believed when three frames in a row say so
            s.many = s.many + 1 if s.far is not None and 0 < apart(n, s.far) < 10 else 1; s.far = n
            if s.next is not None and s.many < 3: return
            if s.run: s.stop()
            s.begin(n)
        elif d < 0 and (s.run or s.next is None):                  # too late: its time has been filled in, or it has been played
            s.late += 1; s.back += 1
            if s.back < 6: return
            s.last = None; s.begin(n)                              # six in a row: the sender has begun again
        else:
            if s.next is None or d < 0: s.next = n; s.buf = {k: x for k, x in s.buf.items() if apart(k, n) < 50}
            s.far = None
        s.back = 0; s.buf[n] = sound
    def span(s): return max((apart(n, s.next) + 1 for n in s.buf), default=0)      # frames from the one due to the newest
    def skip(s):
        """Leaves out the frame that is due"""
        if s.buf.pop(s.next, None) is None: s.lost += 1
        else: s.skipped += 1
        s.next = s.next + 1 & 65535
    def tick(s, depth):
        """The next 40 ms, or None if the station is silent"""
        if not s.run:
            s.wait += 1; s.age += bool(s.buf); s.level *= .7
            if s.span() < depth:
                if s.age > 25: s.begin(None)            # a single frame, or a name that a bit error has made
                return None
            if s.last is not None and 0 < apart(s.next, s.last) < 250: s.lost += apart(s.next, s.last)      # the numbers say what is missing
            s.run = True; s.wait = s.ticks = 0; s.least = 99
        if not s.buf:                                              # nothing there: fill in and wait for the same frame, it may only be late
            s.held += 1
            if s.held > 5: s.stop(); return None                   # the station has stopped
            pcm = s.dec.decode(None)
        else:
            while s.held and s.next not in s.buf: s.skip(); s.held -= 1      # it was lost, and its time has been filled in already
            s.held = 0; x = s.buf.pop(s.next, None); s.next = s.next + 1 & 65535; pcm = s.dec.decode(x)
            if x is None or pcm is None: s.lost += 1; pcm = s.dec.decode(None) if pcm is None else pcm
            else: s.good += 1
        s.least = min(s.least, s.span()); s.ticks += 1
        if s.ticks == 50:                                          # for 2 seconds never fewer than `least` waited: more than needed is only delay
            for _ in range(s.least - depth + 1): s.skip()
            s.ticks = 0; s.least = 99
        s.level = max(float(np.sqrt(np.mean(np.square(pcm, dtype=np.float32)))) / 32768, s.level * .7); return pcm
def proper(who): return bool(who) and "\0" not in who             # six bytes can also say things that are no callsign
class Player:
    def __init__(s, depth=3): s.depth = min(max(depth, 1), 20); s.stations = {}; s.unpack = compact.Unpacker(); s.pieces = pictures.Pieces(); s.pics = {}; s.count = 0; s.save = None; s.rest = b""; s.pick = None; s.other = 0; s.listed = []; s.lock = threading.Lock()
    def records(s, data):
        """Cuts bytes into packets"""
        b = s.rest + data; i = 0; out = []
        while i + 5 <= len(b):
            n, p, l = struct.unpack(">HHB", b[i:i + 5])
            if i + 5 + l + n > len(b): break
            out.append((p, b[i + 5 + l:i + 5 + l + n])); i += 5 + l + n
        s.rest = b[i:]; return out
    def packet(s, p, d):
        """Takes one packet; for a voice frame (station, number)"""
        if p == OPV_LIST and d[:1] == b"\xc0":
            if len(d) >= 6 and len(d) == 6 + 14 * d[5]: s.listed = [name(d[6 + 14 * k:12 + 14 * k]) for k in range(d[5])]
            return None
        if p == OPV_LIST and d[:1] == b"\xc1":
            x = s.pieces.put(d)
            who = x and name(x[2])
            if x and proper(who):
                b = pictures.avif(x[5], x[3], x[4])
                with s.lock:
                    if who not in s.pics and len(s.pics) >= 256: del s.pics[min(s.pics, key=lambda k: s.pics[k][0])]      # the oldest
                    s.count += 1; s.pics[who] = (s.count, b)
                if s.save and s.count < 100000: open(f"{s.save}/{s.count:05d}_{who.replace('/', '_').replace('.', '_')}.avif", "wb").write(b)
            return None
        if p == OPV_LIST: d = s.unpack.unpack(d)
        elif p != OPV_VOICE: s.other += 1; return None
        o = d and compact.opened(d)
        if not o or o[1][28] != 0x80 or o[1][29] & 127 != 96: s.other += 1; return None      # text, data or damaged
        who = name(o[0][:6])
        if not proper(who): s.other += 1; return None
        n = struct.unpack(">H", o[1][30:32])[0]
        with s.lock:
            if who not in s.stations and len(s.stations) >= 256:
                k = max((k for k in s.stations if k != s.pick and not s.stations[k].run), key=lambda k: s.stations[k].wait, default=None)
                if k is None: s.other += 1; return None
                del s.stations[k]                                  # the one that has been silent longest makes room
            s.stations.setdefault(who, Station()).put(n, o[2])
        return who, n
    def tick(s):
        """40 ms of all stations; the sound of the one picked"""
        out = None
        with s.lock:
            for k, z in list(s.stations.items()):
                x = z.tick(s.depth); out = x if k == s.pick else out
                if z.wait > 50 and not z.good and k != s.pick: del s.stations[k]      # never was a station
        return np.zeros(speech.N, np.int16) if out is None else out
    def state(s):
        with s.lock: return dict(pick=s.pick, pictures=s.pieces.good, lost=s.pieces.lost, stations=[dict(name=k, pic=s.pics.get(k, (0,))[0], on=z.run, db=round(20 * np.log10(max(z.level, 1e-4)), 1), good=z.good, lost=z.lost) for k, z in sorted(s.stations.items())], silent=sorted(set(s.listed) - set(s.stations)))
class Recorded:
    """A finished file, given out at the speed it came: frame n of a station is due n * 40 ms after its first one"""
    def __init__(s, player, path, loop=False): s.p = player; s.all = player.records(open(path, "rb").read()); s.i = 0; s.loop = loop; s.first = {}
    def feed(s, t):
        while s.i < len(s.all) or s.loop and s.all:
            if s.i == len(s.all): s.i = 0; s.first.clear(); s.p.unpack = compact.Unpacker(); s.p.pieces.last.clear()
            r = s.p.packet(*s.all[s.i]); s.i += 1
            if r:
                a = s.first.setdefault(r[0], (t, r[1]))
                if a[0] + ((r[1] - a[1] + 32768 & 65535) - 32768) * T > t: break
        return s.i < len(s.all) or s.loop
class Live:
    """Standard input, or a file that grows"""
    def __init__(s, player, path): s.p = player; s.f = 0 if path == "-" else os.open(path, os.O_RDONLY); s.pipe = path == "-"; s.end = False
    def feed(s, t):
        for _ in range(16):                                        # so that a flood does not stop the sound
            if s.end or s.pipe and not select.select([s.f], [], [], 0)[0]: break
            b = os.read(s.f, 65536)
            if not b: s.end = s.pipe; break
            for r in s.p.records(b): s.p.packet(*r)
        return not s.end
class Speaker:
    """aplay; its clock sets the pace, so little may wait in the pipe"""
    def __init__(s): s.a = subprocess.Popen(["aplay", "-q", "-t", "raw", "-f", "S16_LE", "-r", str(speech.RATE), "-c", "1", "--buffer-time=120000", "-"], stdin=subprocess.PIPE); fcntl.fcntl(s.a.stdin, 1031, 4096)
    def write(s, pcm): s.a.stdin.write(pcm.tobytes()); s.a.stdin.flush()
PAGE = r"""<!DOCTYPE html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Voices in one carrier</title><style>
:root{color-scheme:light dark;--bg:#fcfcfb;--ink:#0b0b0b;--dim:#5c5b56;--line:#dddcd6;--card:#fff;--bar:#2a78d6;--pick:#e3eefb}
@media(prefers-color-scheme:dark){:root{--bg:#1a1a19;--ink:#fff;--dim:#b5b4ab;--line:#3a3a37;--card:#232322;--bar:#3987e5;--pick:#1d3350}}
*{box-sizing:border-box}body{margin:0;padding:20px;background:var(--bg);color:var(--ink);font:15px/1.4 system-ui,sans-serif}
header{display:flex;flex-wrap:wrap;gap:6px 20px;align-items:baseline;margin-bottom:16px}h1{font-size:20px;margin:0}#now{font-weight:600}#sum{color:var(--dim)}
img{display:block;background:var(--line)}#big{display:flex;flex-wrap:wrap;gap:16px;align-items:flex-end;margin-bottom:16px}#big[hidden]{display:none}#big img{width:min(480px,100%);aspect-ratio:4/3;border-radius:8px}
button img{width:calc(100% + 20px);margin:-8px -10px 6px;aspect-ratio:4/3;border-radius:7px 7px 0 0}
#all{display:grid;grid-template-columns:repeat(auto-fill,minmax(128px,1fr));gap:8px}
button{font:inherit;color:inherit;text-align:left;background:var(--card);border:1px solid var(--line);border-radius:8px;padding:8px 10px;cursor:pointer}
button[aria-pressed=true]{background:var(--pick);border-color:var(--bar);box-shadow:0 0 0 1px var(--bar)}button.off{opacity:.5}button:focus-visible{outline:2px solid var(--bar);outline-offset:2px}
.n{display:flex;justify-content:space-between;font-variant-numeric:tabular-nums}.n small{color:var(--dim)}.m{height:6px;margin-top:6px;border-radius:3px;background:var(--line);overflow:hidden}.m i{display:block;height:100%;background:var(--bar);transform-origin:left;transform:scaleX(0);transition:transform .1s linear}
</style><header><h1>Voices in one carrier</h1><span id="now" role="status"></span><span id="sum"></span></header><section id="big" hidden><img alt=""></section><main id="all"></main><script>
const all=document.getElementById("all"),now=document.getElementById("now"),sum=document.getElementById("sum"),big=document.getElementById("big"),large=big.firstChild,B={};let picked=null,busy=false;
const pick=n=>fetch("/pick",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({station:n})}).then(look);
const show=(i,n,k)=>{const u="/picture?n="+k+"&station="+encodeURIComponent(n);if(i.dataset.u!==u){i.dataset.u=u;i.src=u;i.alt="Picture from "+n}};
function card(n){const b=document.createElement("button"),t=document.createElement("div"),a=document.createElement("span"),l=document.createElement("small"),m=document.createElement("div"),i=document.createElement("i");t.className="n";m.className="m";a.textContent=n;t.append(a,l);m.append(i);b.append(t,m);b.onclick=()=>pick(picked===n?null:n);B[n]={b,l,i};const next=Object.keys(B).sort()[Object.keys(B).sort().indexOf(n)+1];all.insertBefore(b,next?B[next].b:null)}
async function look(){if(busy)return;busy=true;try{const s=await(await fetch("/state")).json();picked=s.pick;let on=0,good=0,lost=0,seen=0;const there=new Set(s.stations.map(z=>z.name));for(const n of Object.keys(B))if(!there.has(n)){B[n].b.remove();delete B[n]}for(const z of s.stations){if(!B[z.name])card(z.name);const c=B[z.name];if(z.pic){if(!c.p){c.p=document.createElement("img");c.b.prepend(c.p)}show(c.p,z.name,z.pic);if(z.name===picked){seen=1;show(large,z.name,z.pic)}}c.b.setAttribute("aria-pressed",z.name===picked);c.b.className=z.on?"":"off";c.i.style.transform=`scaleX(${Math.max(0,Math.min(1,(z.db+50)/40))})`;c.l.textContent=z.lost?z.lost+" lost":"";c.l.title="voice frames of 40 ms that did not arrive";on+=z.on;good+=z.good;lost+=z.lost}
now.textContent=picked?"Listening to "+picked:"Click a station to listen";big.hidden=!seen;sum.textContent=`${on} on the air, ${lost} of ${good+lost} voice frames lost`+(s.pictures?`, ${s.lost} of ${s.pictures+s.lost} pictures`:"")}catch(e){now.textContent="The player has ended";sum.textContent=""}busy=false}
document.onkeydown=e=>{const k=Object.keys(B).sort(),d={ArrowRight:1,ArrowLeft:-1}[e.key];if(d&&k.length){e.preventDefault();pick(k[(k.indexOf(picked)+d+k.length)%k.length])}else if(e.key==="Escape")pick(null)};
setInterval(look,120);look()</script></html>"""
def page(player, port):
    class H(http.server.BaseHTTPRequestHandler):
        timeout = 10
        def say(s, body, kind): s.send_response(200); s.send_header("Content-Type", kind); s.send_header("Content-Length", str(len(body))); s.send_header("Cache-Control", "no-store"); s.send_header("X-Frame-Options", "DENY"); s.send_header("X-Content-Type-Options", "nosniff"); s.end_headers(); s.wfile.write(body)
        def ours(s): return s.headers.get("Host", "").rsplit(":", 1)[0] in ("localhost", "127.0.0.1") or s.send_error(403)      # no other name may lead here
        def do_GET(s):
            if not s.ours(): return
            if s.path == "/": s.say(PAGE.encode(), "text/html; charset=utf-8")
            elif s.path == "/state": s.say(json.dumps(player.state()).encode(), "application/json")
            elif s.path.startswith("/picture?"):                   # /picture?n=COUNT&station=NAME; the count is for the browser's memory only
                k = urllib.parse.parse_qs(s.path[9:]).get("station", [""])[0]
                with player.lock: b = player.pics.get(k, (0, None))[1]
                s.say(b, "image/avif") if b else s.send_error(404)
            else: s.send_error(404)
        def do_POST(s):
            if not s.ours(): return
            if s.path != "/pick" or s.headers.get("Content-Type") != "application/json": return s.send_error(400)
            try: n = int(s.headers.get("Content-Length", 0)); k = json.loads(s.rfile.read(n))["station"] if 0 < n <= 1000 else 0
            except Exception: return s.send_error(400)
            with player.lock:
                ok = k is None or isinstance(k, str) and k in player.stations
                if ok: player.pick = k
            s.say(b"{}", "application/json") if ok else s.send_error(400)
        def log_message(s, *a): pass
    h = http.server.ThreadingHTTPServer(("127.0.0.1", port), H); h.daemon_threads = True; threading.Thread(target=h.serve_forever, daemon=True).start(); return h
def main():
    a = [x for x in sys.argv[1:] if "=" not in x]; o = dict(x.split("=", 1) for x in sys.argv[1:] if "=" in x)
    if len(a) != 1: sys.exit(__doc__)
    p = Player(int(o.get("depth", 3))); p.pick = o.get("station"); p.save = o.get("save"); p.save and os.makedirs(p.save, exist_ok=True); live = a[0] == "-" or o.get("follow") == "1"; src = Live(p, a[0]) if live else Recorded(p, a[0], o.get("loop") == "1"); out = o.get("out"); k = 0; sound = []
    if out and (live or not p.pick): sys.exit("out= needs a finished file and a station")
    port = int(o.get("page", 8064))
    if port and not out: page(p, port); print(f"http://localhost:{port}   (Ctrl-C ends)", flush=True)
    to = None if out else Speaker(); idle = 0
    try:
        while idle < 10: more = src.feed(k * T); x = p.tick(); k += 1; sound.append(x) if out else to.write(x); idle = 0 if more or any(z.run for z in p.stations.values()) else idle + 1
    except (KeyboardInterrupt, BrokenPipeError): pass
    if out: speech.wav(out, np.concatenate(sound))
    z = p.stations.values(); print(f"{len(z)} stations, {sum(x.good for x in z)} voice frames played, {sum(x.lost for x in z)} lost, {sum(x.late for x in z)} too late, {sum(x.skipped for x in z)} skipped; {p.unpack.waiting} without known headers, {p.unpack.wrong + p.other} others or damaged" + (f"; {p.pieces.good} pictures, {p.pieces.lost} missing, {p.pieces.bad} damaged" if p.pieces.good else ""))
if __name__ == "__main__": main()
