# Many voices in one carrier

Up to 64 [Opulent Voice](https://github.com/OpenResearchInstitute/interlocutor) channels as packets (GSE, ETSI TS 102 606-1) in DVB-S2 baseband frames, and back. The sound is made up: every voice frame carries its channel, its number and contents that follow from both, so that a receiver can check each byte without the original.

| File | What it does |
|---|---|
| `voices.py` | the voice frames (134 bytes every 40 ms: station, token, COBS, IP, UDP, RTP, 80 bytes for Opus) and the multiplexer |
| `gse.py` | packets into baseband frames, split where one does not fit; and the way back |
| `gse.hpp` | the way back in C++, used by `boards/b210/dvb_b210_rx` |
| `through.py` | all the way: modulator, made-up channel, the receiver's exact model, error correction, packets, voices |
| `check.py` | the tests |

The multiplexer fills a baseband frame at the moment its transmission begins: voice first and oldest first, then a directory of the stations once a second, then padding. A directory that waits too long gets a small share before the voice. If the carrier is too slow, the oldest voice frames are thrown away. Voice frames have the protocol type 0x88B5 and the directory 0x88B6. Those are the numbers that IEEE 802 leaves for experiments; nobody has assigned any for this. The directory's layout is made up as well.

```sh
g++ -O1 -g -fsanitize=address,undefined -std=c++17 -o build/unpack_san gse/unpack.cpp
python3 gse/check.py                                            # with tshark installed also against Wireshark's decoder
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0         # mode, symbols per second, seconds, Es/N0; needs decoder/work/model
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0 keep=/tmp/v; build/dvb_b210_rx IMAGE test /tmp/v.i16 /tmp/v.gse; python3 gse/through.py read /tmp/v.gse
```

## Results

Everything here is calculation, simulation, or stored samples in the chip, except for one pass over the air.

**All the way**, 64 voices, normal frames with pilots, roll-off 0.05, clock and carrier wrong by 20 ppm and 0.5 % of the symbol rate:

| Mode | Symbol rate | Width | Es/N0 | Voice frames right |
|---|---|---|---|---|
| 32APSK 9/10 | 425 ksym/s | 446 kHz | 16.4 dB | 6,336 of 6,336 |
| 16APSK 3/4 | 660 ksym/s | 693 kHz | 10.8 dB | 6,336 of 6,336 |
| 8PSK 3/4 | 870 ksym/s | 914 kHz | 8.5 dB | 4,736 of 4,736 |
| QPSK 1/2 | 1950 ksym/s | 2048 kHz | 1.6 dB | 3,136 of 3,136 |

These are 2 to 4 seconds each, so they show that it works, not how rarely it fails.

**In the chip of a USRP B210**, 32APSK 9/10 at roll-off 0.05, the samples stored and sent over USB: 6,336 of 6,336 voice frames and three directories at 17.5 dB, and 3,136 of 3,136 at 16.4 dB, byte for byte and in order.

**Over the air**, one pass on 2026-12-30: a bladeRF x40 sends 8 seconds of the 64 voices to the B210 a few metres away, 32APSK 9/10, 425 ksym/s, roll-off 0.05. 10,071 of 12,736 voice frames arrived, all of them right; 53 of 255 baseband frames were lost. They were lost in six stretches of up to 0.9 seconds, while the receiver stayed locked. Its readings in between say 17.5 to 22 dB; the same setup had shown 23 to 24 dB that morning and lost nothing, and this mode needs a little over 16 dB. So the signal most likely faded below that for moments. An interfering signal is also possible, as no recording was made that could tell. A link in this mode needs more in reserve than this one had.

**The least symbol rate** for 64 voices and the directory, and the width at roll-off 0.05. "Label": the station's callsign in the packet header, 6 bytes; without it the callsign is still in the voice frame itself.

| Mode | With label | Without |
|---|---|---|
| 32APSK 9/10 | 425.3 ksym/s, 447 kHz | 407.7 ksym/s, 428 kHz |
| 16APSK 3/4 | 640.0 ksym/s, 672 kHz | 613.4 ksym/s, 644 kHz |
| QPSK 1/2 | 1921.7 ksym/s, 2018 kHz | 1841.9 ksym/s, 1934 kHz |

**Delay** from the arrival of a voice frame to the end of the baseband frame that brings its last byte, 3 % above that rate: 47 to 49 ms on average and 75 ms at most with 32APSK 9/10, 39 to 41 and 65 ms with 16APSK 3/4, 27 and 46 ms with QPSK 1/2. The receiver's decoding comes on top.

**A lost baseband frame** takes at most 54 voice frames with it, but in normal operation not more than one from each station.

**What repeats** could go: 54 of the 134 bytes of a voice frame are headers, and nearly all of them are the same every time or can be calculated. With a full header once a second and two bytes in its place otherwise, a voice frame with its packet header would need about 94 bytes instead of 144, and the 64 voices about 291 kHz instead of 447 kHz with 32APSK 9/10. ROHC (RFC 5795) does this for the IP, UDP and RTP headers and has a place in GSE (TS 102 606-3). That is a calculation; it is not built.

## Not there yet

- The unpacking runs on the computer, not in the FPGA.
- The receiver writes the packets to a file; nothing plays them.
- The layout follows ORI's published plan (one packet for each voice frame, the callsign as label, a directory once a second), but nobody at ORI has checked it. `check.py` compares it with Wireshark's decoder.
