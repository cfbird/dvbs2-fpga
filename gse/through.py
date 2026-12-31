#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""64 voices all the way: baseband frames -> GNU Radio's DVB-S2 modulator -> made-up channel -> the receiver's exact model -> error correction -> packets -> voice frames.
  through.py MODE SYMBOL_RATE SECONDS ES/N0 [channels=64] [label=6] [small=0] [cfo=0.005] [ppm=20] [pn=0.0015] [keep=FILE] [speech=FILE.opv] [pictures=FILE.pic] [packets=FILE]      MODE like 32APSK-9_10; pilots on.  keep: FILE.i16 = the samples for the B210 (dvb_b210_rx IMAGE test), FILE.bb = the frames.  speech, pictures: see voices.py.  packets: writes them as dvb_b210_rx does, for listen.py
  through.py read FILE [speech=FILE.opv] [pictures=FILE.pic]          checks the packets that dvb_b210_rx has written"""
import collections, os, struct, subprocess, sys, tempfile
H = os.path.dirname(os.path.abspath(__file__)); R = os.environ.get("DVB", H + "/.."); sys.path[:0] = [H, R + "/demod/sim"]      # DVB: another copy of the repository, for example with the tables for another roll-off
import numpy as np, voices as v, gse, compact, pictures
def plain(packets):
    """Voice frames whole again (compact.py)"""
    u = compact.Unpacker(); out = []
    for p, l, d in packets:
        if p == gse.OPV_LIST and d[:1] < b"\xc0": p, d = gse.OPV_VOICE, u.unpack(d)
        if d is not None: out.append((p, l, d))
    return out
def records(packets): return b"".join(struct.pack(">HHB", len(d), p, len(l)) + l + d for p, l, d in packets)
def report(packets, want=None):
    packets = plain(packets); n = collections.Counter(); per = collections.defaultdict(list); u = pictures.Pieces()
    for p, l, d in packets:
        if p == gse.OPV_LIST and d[:1] == b"\xc1":
            x = u.put(d)
            if x: c, k, who, w, h, b = x; n["pictures" if v.PICS and who == v.station(v.call(c)) and any(b == v.PICS[c][j % len(v.PICS[c])] for j in range(k, 1024, 256)) else "wrong pictures"] += 1
            continue
        if p == gse.OPV_LIST: n["directories"] += 1; continue
        k = v.check(d) if p == gse.OPV_VOICE else None
        if k is None or (l and l != d[:6]): n["wrong"] += 1
        else: per[k[0]].append(k[1])
    good = sum(len(set(x)) for x in per.values()); hole = sum(max(x) - min(x) + 1 - len(set(x)) for x in per.values())
    print(f"  {good} voice frames right" + (f" of {want}" if want else "") + f", {n['wrong']} wrong, {good and sum(map(len, per.values())) - good} twice, {hole} missing in between, {sum(x != sorted(x) for x in per.values())} channels out of order; {len(per)} channels, {min(map(len, per.values()), default=0)} to {max(map(len, per.values()), default=0)} frames each; {n['directories']} directories" + (f"; {n['pictures']} pictures right, {n['wrong pictures'] + u.bad} wrong, {u.lost} missing in between" if n["pictures"] or n["wrong pictures"] or u.bad else "")); n["wrong"] += n["wrong pictures"] + u.bad; return good, n["wrong"], hole
def modulate(pls, F):
    """Baseband frames (bytes) -> symbols"""
    from gnuradio import gr, blocks, dtv as D; from signals import M, T
    f, r, b, p = M[pls]; fs = D.FECFRAME_SHORT if f == "short" else D.FECFRAME_NORMAL; cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2; con = {2: D.MOD_QPSK, 3: D.MOD_8PSK, 4: D.MOD_16APSK, 5: D.MOD_32APSK}[b]
    tb = gr.top_block(); k = blocks.vector_sink_c(); u = np.unpackbits(np.frombuffer(b"".join(F + F[-1:] * 3), np.uint8)); L = T[pls][3]        # some frames more, because GNU Radio keeps the last ones
    tb.connect(blocks.vector_source_b(u.tolist(), False), D.dvb_bbscrambler_bb(S, fs, cr), D.dvb_bch_bb(S, fs, cr), D.dvb_ldpc_bb(S, fs, cr, con), D.dvbs2_interleaver_bb(fs, cr, con), D.dvbs2_modulator_bc(fs, cr, con, D.INTERPOLATION_OFF), D.dvbs2_physical_cc(fs, cr, con, D.PILOTS_ON if p else D.PILOTS_OFF, 0), k); tb.run()
    s = np.array(k.data(), np.complex64)[::2]; assert len(s) >= len(F) * L; return s[:len(F) * L]
if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if "=" not in x]; o = dict(x.split("=") for x in sys.argv[1:] if "=" in x)
    if "speech" in o: import speech; v.SPEECH = speech.load(o["speech"])
    if "pictures" in o: v.PICS = pictures.load(o["pictures"]); o.setdefault("channels", "32")
    if a[:1] == ["read"]:
        b = open(a[1], "rb").read(); i = 0; P = []
        while i + 5 <= len(b): n, p, l = struct.unpack(">HHB", b[i:i + 5]); P.append((p, b[i + 5:i + 5 + l], b[i + 5 + l:i + 5 + l + n])); i += 5 + l + n
        sys.exit(report(P)[1] > 0)
    if len(a) != 4: sys.exit(__doc__)
    from signals import M, T, channel, read, decode, ROLL
    con, r = a[0].split("-"); pls = next(k for k, m in M.items() if m == ("normal", r, {"QPSK": 2, "8PSK": 3, "16APSK": 4, "32APSK": 5}[con], 1)); rate = float(a[1])
    F, d, m = v.run(a[0], rate, float(a[2]), int(o.get("channels", 64)), int(o.get("label", 6)), rolloff=ROLL, small=o.get("small") == "1"); want = sum(1 for _ in d)
    print(f"{len(F)} frames, {want} voice frames, {100 * m.used / (m.used + m.pad):.1f} % full, " + (f"{len(m.waits)} pictures, " if m.waits else "") + f" {len(F) * T[pls][3] / rate:.1f} s, {rate * (1 + ROLL) / 1e3:.0f} kHz wide at roll-off {ROLL}", flush=True)
    s = modulate(pls, F[:1] + F); x = channel(s, float(a[3]), cfo=float(o.get("cfo", .005)), ppm=float(o.get("ppm", 20)), pn=float(o.get("pn", .0015)))      # one frame in front, by which the receiver finds the signal
    if "keep" in o: x.tofile(o["keep"] + ".i16"); open(o["keep"] + ".bb", "wb").write(b"".join(F))
    with tempfile.TemporaryDirectory(dir="/dev/shm") as t:
        x.tofile(t + "/i"); subprocess.run([R + "/decoder/work/model", t + "/i", t + "/o"], capture_output=True); q = [z for z in read(t + "/o") if z[0] == pls]
    out, good, it, _ = decode(pls, np.array([z[5] for z in q])); print(f"  {len(q)} frames out of the receiver, {good.sum()} decoded right, {it.mean():.1f} passes on average")
    u = gse.Unpacker(); P = [(p, l, c) for f, g in zip(out, good) for p, l, c, _ in u.frame(np.packbits(f).tobytes() if g else None)]
    if "packets" in o: open(o["packets"], "wb").write(records(P))
    g, w, h = report(P, want); sys.exit(w > 0 or g < want)
