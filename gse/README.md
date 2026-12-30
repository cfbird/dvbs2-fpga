# Many voices in one carrier

Up to 64 [Opulent Voice](https://github.com/OpenResearchInstitute/interlocutor) channels as packets (GSE, ETSI TS 102 606-1) in DVB-S2 baseband frames, and back. The sound is made up: every voice frame carries its channel, its number and contents that follow from both, so that a receiver can check each byte without the original.

| File | What it does |
|---|---|
| `voices.py` | the voice frames (134 bytes every 40 ms: station, token, COBS, IP, UDP, RTP, 80 bytes for Opus) and the multiplexer |
| `gse.py` | packets into baseband frames, split where one does not fit; and the way back |
| `gse.hpp` | the way back in C++, used by `boards/b210/dvb_b210_rx` |
| `compact.py`, `compact.hpp` | leaves out the headers that repeat in every voice frame, and puts them back |
| `through.py` | all the way: modulator, made-up channel, the receiver's exact model, error correction, packets, voices |
| `check.py` | the tests |

The multiplexer fills a baseband frame at the moment its transmission begins: voice first and oldest first, then a directory of the stations once a second, then padding. A directory that waits too long gets a small share before the voice. If the carrier is too slow, the oldest voice frames are thrown away. Voice frames have the protocol type 0x88B5 and the directory 0x88B6. Those are the numbers that IEEE 802 leaves for experiments; nobody has assigned any for this. The directory's layout is made up as well.

```sh
g++ -O1 -g -fsanitize=address,undefined -std=c++17 -o build/unpack_san gse/unpack.cpp
python3 gse/check.py                                            # with tshark installed also against Wireshark's decoder
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0         # mode, symbols per second, seconds, Es/N0; needs decoder/work/model
python3 gse/through.py 32APSK-9_10 272e3 4 17.5 small=1         # without the headers that repeat
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0 keep=/tmp/v; build/dvb_b210_rx IMAGE test /tmp/v.i16 /tmp/v.gse; python3 gse/through.py read /tmp/v.gse
```

## Without the headers that repeat

54 of the 134 bytes of a voice frame are headers, and nearly all of them are the same every time or can be calculated. `compact.py` sends 84 bytes in place of a voice frame: channel number, two bytes of checksum over the headers, the low byte of the sequence number, and the 80 bytes of sound. Once a second, at a change, and again 3 and 8 frames after it, the whole frame goes out, and the receiver takes the headers from it. A whole frame costs 136 bytes, the average is 86.

- The sender rebuilds every frame the way the receiver will and compares. If one byte differs, it sends the whole frame. So text, data or another codec go through as they are.
- After lost frames the next one that arrives is right again, as long as fewer than 256 in a row are missing. After more, or when two changes of the headers were both lost, frames are refused until the next whole one; one in 65,536 of them would pass with wrong headers.
- A receiver that tunes in later has to wait for the whole frame of each station, one second at most.
- The channel number stands for the station; the whole frame says which one.

ROHC (RFC 5795) does the same for the IP, UDP and RTP headers and has a place in GSE (TS 102 606-3). It does not know the 12 bytes in front of them or the COBS code around them, and it is much larger. For something that others shall receive too, it would still be the better choice.

## Results

Everything here is calculation, simulation, or stored samples in the chip, except for two passes over the air.

**All the way**, 64 voices, normal frames with pilots, roll-off 0.05, clock and carrier wrong by 20 ppm and 0.5 % of the symbol rate:

| Mode | Symbol rate | Width | Es/N0 | Voice frames right |
|---|---|---|---|---|
| 32APSK 9/10 | 425 ksym/s | 446 kHz | 16.4 dB | 6,336 of 6,336 |
| 16APSK 3/4 | 660 ksym/s | 693 kHz | 10.8 dB | 6,336 of 6,336 |
| 8PSK 3/4 | 870 ksym/s | 914 kHz | 8.5 dB | 4,736 of 4,736 |
| QPSK 1/2 | 1950 ksym/s | 2048 kHz | 1.6 dB | 3,136 of 3,136 |
| 32APSK 9/10, without the headers that repeat | 272 ksym/s | 286 kHz | 16.4 dB | 6,336 of 6,336 |
| 32APSK 3/4, the same | 326 ksym/s | 342 kHz | 13.2 dB | 6,336 of 6,336 |
| 16APSK 3/4, the same | 408 ksym/s | 428 kHz | 10.8 dB | 6,336 of 6,336 |

These are 2 to 4 seconds each, so they show that it works, not how rarely it fails.

**In the chip of a USRP B210**, 32APSK 9/10 at roll-off 0.05, the samples stored and sent over USB: 6,336 of 6,336 voice frames and three directories at 17.5 dB, and 3,136 of 3,136 at 16.4 dB, byte for byte and in order. Without the headers that repeat, at 272 ksym/s and 16.4 dB, 6,336 of 6,336. The second pass over the air was made with an earlier format that had a checksum of one byte in place of two.

**Over the air**, on 2026-12-30: a bladeRF x40 sends 8 seconds of the 64 voices to the B210 a few metres away at 925.1 MHz, roll-off 0.05.

| Mode | Headers | Symbol rate | Width | Baseband frames right | Voice frames right |
|---|---|---|---|---|---|
| 32APSK 9/10 | whole | 425 ksym/s | 446 kHz | 202 of 255 | 10,071 of 12,736 |
| 32APSK 3/4 | left out | 326 ksym/s | 342 kHz | 196 of 196 | 12,736 of 12,736 |

No voice frame came out wrong in either. In the first pass 10,071 of 12,736 voice frames arrived, all of them right; 53 of 255 baseband frames were lost. They were lost in six stretches of up to 0.9 seconds, while the receiver stayed locked. Its readings in between say 17.5 to 22 dB; the same setup had shown 23 to 24 dB that morning and lost nothing, and this mode needs a little over 16 dB. So the signal most likely faded below that for moments. An interfering signal is also possible, as no recording was made that could tell. A link in this mode needs more in reserve than this one had. The second pass, a quarter of an hour later, had 4 dB more power and a mode that needs about 3 dB less; the receiver's reading of the signal stayed at its upper end all the time.

**The least symbol rate** for 64 voices and the directory, and the width at roll-off 0.05. "Label": the station's callsign in the packet header, 6 bytes; without it the callsign is still in the voice frame itself. "Short": without label and without the headers that repeat.

| Mode | With label | Without | Short |
|---|---|---|---|
| 32APSK 9/10 | 425.3 ksym/s, 447 kHz | 407.7 ksym/s, 428 kHz | 266.7 ksym/s, 280 kHz |
| 32APSK 3/4 | 511.6 ksym/s, 537 kHz | 490.3 ksym/s, 515 kHz | 320.8 ksym/s, 337 kHz |
| 16APSK 3/4 | 640.0 ksym/s, 672 kHz | 613.4 ksym/s, 644 kHz | 401.3 ksym/s, 421 kHz |
| QPSK 1/2 | 1921.7 ksym/s, 2018 kHz | 1841.9 ksym/s, 1934 kHz | not calculated |

**Delay** from the arrival of a voice frame to the end of the baseband frame that brings its last byte, 3 % above that rate: 47 to 49 ms on average and 75 ms at most with 32APSK 9/10, 39 to 41 and 65 ms with 16APSK 3/4, 27 and 46 ms with QPSK 1/2. The receiver's decoding comes on top.

**A lost baseband frame** takes at most 54 voice frames with it, but in normal operation not more than one from each station. Without the headers that repeat, a baseband frame holds more than 40 ms of sound: each frame of a simulated stream was taken out in turn, which cost most stations one voice frame and some two, 67 to 80 in all, and in the first half second, before the repeats of the whole frame were through, up to three from one station and 150 in all. None came out wrong.

## Not there yet

- The unpacking runs on the computer, not in the FPGA.
- The receiver writes the voice frames to a file; nothing plays them.
- The layout follows ORI's published plan (one packet for each voice frame, the callsign as label, a directory once a second), but nobody at ORI has checked it. `check.py` compares it with Wireshark's decoder.
