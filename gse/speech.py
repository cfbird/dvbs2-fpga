#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Speech for the voice channels: Opus as in the Opulent Voice protocol, 16 kbit/s at a constant rate, 40 ms and 80 bytes a frame, one channel at 48 kHz.  Needs libopus and ffmpeg.
  speech.py make OUT.opv [CHANNEL=FILE ...] [from=OLD.opv] [trim=1]      speech for 64 channels (1 to 64): the files given, any format ffmpeg reads; the others from OLD.opv, or from a synthesizer that says which station it is.  trim=0: keep silence at the beginning (when pictures belong to it)
  speech.py record OUT.wav [SECONDS=12] [SOURCE]       records from the microphone; SOURCE as `pactl list short sources` names it
  speech.py play OUT.opv CHANNEL WAV                   one channel decoded again
OUT.opv: number of channels (1 byte); for each channel the number of frames (2 bytes, high byte first) and the frames."""
import ctypes as C, os, struct, subprocess, sys, tempfile, time
import numpy as np
N, BYTES, RATE = 1920, 80, 48000
_o = None
def need(ok, what):
    if not ok: raise RuntimeError(what)
def lib():
    global _o
    if _o is None:
        _o = C.CDLL("libopus.so.0")
        for f, r, a in (("opus_encoder_create", C.c_void_p, (C.c_int32, C.c_int, C.c_int, C.c_void_p)), ("opus_decoder_create", C.c_void_p, (C.c_int32, C.c_int, C.c_void_p)), ("opus_encode", C.c_int32, (C.c_void_p, C.c_void_p, C.c_int, C.c_void_p, C.c_int32)),
                        ("opus_decode", C.c_int, (C.c_void_p, C.c_char_p, C.c_int32, C.c_void_p, C.c_int, C.c_int)), ("opus_encoder_destroy", None, (C.c_void_p,)), ("opus_decoder_destroy", None, (C.c_void_p,))): g = getattr(_o, f); g.restype = r; g.argtypes = a
    return _o
class Encoder:
    def __init__(s):
        e = C.c_int(); s.p = lib().opus_encoder_create(RATE, 1, 2048, C.byref(e)); need(s.p and e.value == 0, "opus_encoder_create")      # 2048: for speech
        for what, value in ((4002, 16000), (4006, 0), (4010, 10)): need(lib().opus_encoder_ctl(C.c_void_p(s.p), C.c_int(what), C.c_int32(value)) == 0, f"opus_encoder_ctl {what}")      # bit rate, constant, best quality
    def encode(s, pcm):
        a = np.ascontiguousarray(pcm, np.int16); need(len(a) == N, "frame length"); b = C.create_string_buffer(400); n = lib().opus_encode(s.p, a.ctypes.data, N, b, 400); need(n == BYTES, f"opus_encode gave {n}"); return b.raw[:n]
    def __del__(s): s.p and lib().opus_encoder_destroy(s.p)
class Decoder:
    def __init__(s): e = C.c_int(); s.p = lib().opus_decoder_create(RATE, 1, C.byref(e)); need(s.p and e.value == 0, "opus_decoder_create")
    def decode(s, frame):
        """1920 samples; None for a lost frame (the decoder fills the gap from what came before), and None back if the frame is not Opus"""
        a = np.zeros(N, np.int16); n = lib().opus_decode(s.p, frame, len(frame) if frame else 0, a.ctypes.data, N, 0); return a if n == N else None
    def __del__(s): s.p and lib().opus_decoder_destroy(s.p)
def encode(pcm):
    """All of it, the last frame filled up with silence.  The encoder begins with the end of the sound, so that it can be repeated without a click."""
    pcm = np.concatenate([pcm, np.zeros(-len(pcm) % N, np.int16)]).reshape(-1, N); e = Encoder(); [e.encode(x) for x in pcm[-5:]]; return [e.encode(x) for x in pcm]
def ffmpeg(*a): return np.frombuffer(subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", *a, "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-"], check=True, stdout=subprocess.PIPE).stdout, np.int16)
EVEN = "highpass=f=90,loudnorm=I=-19:TP=-2:LRA=7"                  # the same loudness for all
def file(path, trim=True): return ffmpeg("-i", path, "-vn", "-t", "60", "-af", ("silenceremove=start_periods=1:start_threshold=-45dB," if trim else "") + EVEN)
SAY = ("The band is quiet tonight and the coffee is fresh.", "I am calling from a hill above the desert.", "The antenna is on the roof and the snow is on the antenna.", "My signal is very small, but all of it is mine.", "I built this radio from spare parts.", "The moon is up and the noise is down.",
       "Please tell me how you hear me.", "There are sixty three other people in this carrier.", "I have been on the air since this morning.", "The satellite is a long way up.", "This channel is about five kilohertz wide.")
def synthetic(ch):
    """Station ch + 1 says its number, twice, and a sentence.  Four voices, each at several pitches."""
    who = ("slt", "rms", "awb", "kal16")[ch % 4]; pitch = 1 + .045 * (ch // 4 % 7 - 3)
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as t: t.write(f"This is test station {ch + 1}. {SAY[ch % len(SAY)]} Test station {ch + 1}, listening."); t.flush(); return ffmpeg("-f", "lavfi", "-i", f"flite=textfile={t.name}:voice={who}", "-af", f"aresample=48000,asetrate={48000 * pitch:.0f},aresample=48000,atempo={1 / pitch:.4f},{EVEN}")
def make(out, given={}, old=None, channels=64, trim=True):
    L = load(old) if old else [None] * channels; g = np.random.default_rng(64); d = bytes([len(L)])
    for ch, f in enumerate(L):
        rest = np.zeros(int(RATE * g.uniform(.5, 1.6)), np.int16)          # a pause of its own for each, so they do not all begin again together
        if ch in given or f is None: p = np.concatenate([file(given[ch], trim) if ch in given else synthetic(ch), rest]); f = encode(np.concatenate([p, np.zeros(-len(p) % RATE, np.int16)]))      # whole seconds, for the pictures
        d += struct.pack(">H", len(f)) + b"".join(f)
    open(out, "wb").write(d)
def load(path):
    """For each channel the list of its frames"""
    b = open(path, "rb").read(); i = 1; out = []
    for _ in range(b[0]): n, = struct.unpack(">H", b[i:i + 2]); out.append([b[i + 2 + BYTES * k:i + 2 + BYTES * (k + 1)] for k in range(n)]); i += 2 + BYTES * n
    need(i == len(b) and all(out), f"{path} is damaged"); return out
def wav(path, pcm): pcm = np.asarray(pcm, np.int16).tobytes(); open(path, "wb").write(struct.pack("<4sI8sIHHIIHH4sI", b"RIFF", 36 + len(pcm), b"WAVEfmt ", 16, 1, 1, RATE, 2 * RATE, 2, 16, b"data", len(pcm)) + pcm)
def record(out, seconds=12, source="default"):
    for k in (3, 2, 1): print(k, end=" ", flush=True); time.sleep(1)
    print(f"speak now, {seconds:.0f} seconds", flush=True); p = ffmpeg("-f", "pulse", "-i", source, "-t", str(seconds)); wav(out, p); q = np.abs(p.astype(float)); print(f"done: {len(p) / RATE:.1f} s, loudest {20 * np.log10(max(q.max(), 1) / 32768):.0f} dB, middle {20 * np.log10(max(np.median(q), 1) / 32768):.0f} dB of full scale")
if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["make"] and len(a) > 1: o = dict(x.split("=", 1) for x in a[2:]); old = o.pop("from", None); trim = o.pop("trim", "1") == "1"; make(a[1], {int(k) - 1: f for k, f in o.items()}, old, trim=trim); L = load(a[1]); print(f"{len(L)} channels, {min(map(len, L)) * .04:.1f} to {max(map(len, L)) * .04:.1f} s each")
    elif a[:1] == ["record"] and len(a) > 1: record(a[1], *map(float, a[2:3]), *a[3:4])
    elif a[:1] == ["play"] and len(a) == 4: d = Decoder(); wav(a[3], np.concatenate([d.decode(x) for x in load(a[1])[int(a[2]) - 1]]))
    else: sys.exit(__doc__)
