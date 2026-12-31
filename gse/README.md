# Many voices in one carrier

64 [Opulent Voice](https://github.com/OpenResearchInstitute/interlocutor) channels in one DVB-S2 carrier, and a player to listen to them. With 32APSK 3/4 and a roll-off of 0.05 they fit into 342 kHz, and that has been received over the air without an error. Or [32 channels with a picture every second](#pictures) in the same width, received without an error too.

![The player's page: 64 stations with their sound levels, one of them chosen](player.png)

For this picture, 5 % of the baseband frames were left out on purpose, hence the lost voice frames.

## Listening

From the top folder, once the first steps of [Try it](../README.md#try-it) are done; also needs ffmpeg, libopus and aplay. With the default roll-off of 0.20 the carrier is 391 kHz wide; for the 342 kHz call `python3 demod/gen_tables.py 0.05` first and compile the model again. The last line is for a real radio signal.

```sh
# 64 stations, each says its number; 1=FILE.wav puts a recording in the place of station 1
python3 gse/speech.py make build/speech.opv
python3 gse/through.py 32APSK-3_4 326e3 9 13.2 small=1 speech=build/speech.opv packets=/tmp/v.gse
# and open http://localhost:8064
python3 gse/listen.py /tmp/v.gse loop=1
build/dvb_b210_rx IMAGE live FREQUENCY RATE GAIN SECONDS RX2 - | python3 gse/listen.py -
```

Opus runs with the settings of ORI's own program, Interlocutor: 16 kbit/s at a constant rate, 40 ms, 48 kHz, which makes 80 bytes for each frame. The synthesizer is the one in ffmpeg (flite).

- The player decodes all 64 stations all the time, for the level display. That takes about a fifth of one core of a Ryzen 9 5900HS.
- A station begins when three frames of it are there. With 32APSK 3/4 at 326 ksym/s a voice frame then spends 0.18 seconds between the sender's multiplexer and the player's output (calculated); recording, error correction and the sound card come on top. For a frame that is missing, Opus fills in something that fits what came before. If nothing more comes, the player waits for 0.2 seconds and then calls the station silent.
- The loudspeaker's clock sets the pace. If the sender's clock is faster, a frame is left out from time to time; if it is slower, one is filled in: 9 or 10 an hour if the clocks differ by 100 millionths. If more frames wait than needed, after a stall for example, the player leaves some out.
- The page answers only on the computer itself.

## Pictures

![The player with 32 stations, each with a picture; one of them large](pictures.png)

With 32 stations in place of 64, each has room for a monochrome still of 160 x 120 every second beside its voice, a kind of slow-scan television. The stations above are drawn (`pictures.py`), with mouths that follow the speech; this is how they came out of the B210's chip.

```sh
python3 gse/pictures.py make build/pictures.pic build/speech.opv            # 1=VIDEO puts a film in the place of station 1
python3 gse/through.py 32APSK-3_4 326e3 9 13.2 small=1 speech=build/speech.opv pictures=build/pictures.pic packets=/tmp/p.gse
python3 gse/listen.py /tmp/p.gse loop=1                                     # save=FOLDER keeps the pictures
```

- Each picture is an AV1 still of at most 2250 bytes, about 18 kbit/s. The wrapping that makes a file of it (AVIF, 248 bytes) is always the same, so the receiver adds it.
- Voice goes first, then the directory; pictures get what is left, in pieces that fit. The voices do not wait any longer because of them. If the carrier is too slow, pictures are left out, for every station the same number, and the voices stay.
- Every picture stands alone and has a checksum, which also covers whose it is. If a piece is lost, that picture is not shown, and the next one comes a second later.
- Calculated least width at roll-off 0.05: 338 kHz with 32APSK 3/4 (322.3 ksym/s), 281 kHz with 32APSK 9/10 (268.0 ksym/s).

`check_pictures.py` tests it: losses, damaged and mixed-up pieces, a carrier that is too slow, and the C++ receiver.

## A video of it

![Spectrum, waterfall and constellation on the left; on the right 32 stations, one of them large, with its sound](film.png)

`film.py` makes a video of a recording: the plots, drawn by [CyberEther](https://cyberether.org), and beside them the stations with pictures and sound, all at the time they came in. The picture above is from a simulated link with a made-up fade.

```sh
python3 gse/through.py 32APSK-3_4 326e3 24 24 small=1 speech=build/speech.opv pictures=build/pictures.pic keep=build/air
python3 gse/film.py prepare build/air.i16 build/film min=-100 max=-50
python3 gse/film.py grab build/film                                         # opens CyberEther and films its window (X11)
python3 gse/film.py make build/film out.mp4 listen=20,4,11                  # tracks=out.mkv: each station on a sound track of its own
```

For a signal off the air, the B210 records the samples in place of the first line: `build/dvb_b210_rx IMAGE raw 925.1e6 326e3 60 40 TX/RX build/air.i16`. `hide=1` leaves out the picture and the voice of station 1. `check_film.py` tests everything but CyberEther itself.

## Over the air

A bladeRF x40 sent the voices to the B210 a few metres away at 925.1 MHz, roll-off 0.05 (2026-12-30), 8 seconds each if nothing else is said.

| Mode | Headers | Symbol rate | Width | Baseband frames right | Voice frames right |
|---|---|---|---|---|---|
| 32APSK 9/10 | whole | 425 ksym/s | 446 kHz | 202 of 255 | 10,071 of 12,736 |
| 32APSK 3/4 | left out | 326 ksym/s | 342 kHz | 196 of 196 | 12,736 of 12,736 |
| 32APSK 3/4, with speech | left out | 326 ksym/s | 342 kHz | 196 of 196 | 12,736 of 12,736 |
| 32APSK 3/4, 32 stations with [pictures](#pictures) | left out | 326 ksym/s | 342 kHz | 196 of 196 | 6,368 of 6,368, and 224 of 224 pictures |
| the same, 24 seconds, with a fade of two seconds | left out | 326 ksym/s | 342 kHz | 551 of 587 | 17,994 of 19,168, and 688 of 736 pictures |

No voice frame came out wrong in any of them. In the first pass the signal most likely faded for moments; the others had more power and a mode that needs less. In the last one the level went down by up to 17 dB for two seconds, for a reason we do not know; the receiver kept its lock, and all that was lost was lost there. From the third on, one station was a person recorded beforehand; in the third and the fourth the player played it, and showed the pictures, while they came in. [More about these passes](results.md#over-the-air), and what was simulated and tested in the chip.

## How narrow it can be

The least symbol rate for 64 voices and the directory, and the width at roll-off 0.05, calculated. "Label": the station's callsign in the packet header, 6 bytes; without it the callsign is still in the voice frame itself. "Short": without label and without the headers that repeat.

| Mode | With label | Without | Short |
|---|---|---|---|
| 32APSK 9/10 | 425.3 ksym/s, 447 kHz | 407.7 ksym/s, 428 kHz | 266.7 ksym/s, 280 kHz |
| 32APSK 3/4 | 511.6 ksym/s, 537 kHz | 490.3 ksym/s, 515 kHz | 320.8 ksym/s, 337 kHz |
| 16APSK 3/4 | 640.0 ksym/s, 672 kHz | 613.4 ksym/s, 644 kHz | 401.3 ksym/s, 421 kHz |
| QPSK 1/2 | 1921.7 ksym/s, 2018 kHz | 1841.9 ksym/s, 1934 kHz | not calculated |

## How it works

Each voice frame travels as one packet (GSE, ETSI TS 102 606-1) in the DVB-S2 baseband frames. The multiplexer fills a baseband frame at the moment its transmission begins: voice first and oldest first, then a directory of the stations once a second, then padding. A directory that waits too long gets a small share before the voice. If the carrier is too slow, the oldest voice frames are thrown away. Voice frames have the protocol type 0x88B5 and the directory 0x88B6. Those are the numbers that IEEE 802 leaves for experiments; nobody has assigned any for this. The directory's layout is made up as well.

### Without the headers that repeat

54 of the 134 bytes of a voice frame are headers, and nearly all of them are the same every time or can be calculated. `compact.py` sends 84 bytes in place of a voice frame: channel number, two bytes of checksum over the headers, the low byte of the sequence number, and the 80 bytes of sound. Once a second, at a change, and again 3 and 8 frames after it, the whole frame goes out, and the receiver takes the headers from it. A whole frame costs 136 bytes, the average is 86.

- The sender rebuilds every frame the way the receiver will and compares. If one byte differs, it sends the whole frame. So text, data or another codec go through as they are.
- After lost frames the next one that arrives is right again, as long as fewer than 256 in a row are missing. After more, or when two changes of the headers were both lost, frames are refused until the next whole one; one in 65,536 of them would pass with wrong headers.
- A receiver that tunes in later has to wait for the whole frame of each station, one second at most.
- The channel number stands for the station; the whole frame says which one.

ROHC (RFC 5795) does the same for the IP, UDP and RTP headers and has a place in GSE (TS 102 606-3). It does not know the 12 bytes in front of them or the COBS code around them, and it is much larger. For something that others shall receive too, it would still be the better choice.

| File | What it does |
|---|---|
| `voices.py` | the voice frames (134 bytes every 40 ms: station, token, COBS, IP, UDP, RTP, 80 bytes for Opus) and the multiplexer |
| `gse.py` | packets into baseband frames, split where one does not fit; and the way back |
| `gse.hpp` | the way back in C++, used by `boards/b210/dvb_b210_rx` |
| `compact.py`, `compact.hpp` | leaves out the headers that repeat in every voice frame, and puts them back |
| `through.py` | all the way: modulator, made-up channel, the receiver's exact model, error correction, packets, voices |
| `speech.py` | speech for the channels: from sound files, from the microphone, or from a synthesizer |
| `listen.py` | the player: a page that shows all stations; click one to hear it |
| `pictures.py` | pictures for the channels: drawn, or from a video; into pieces and back |
| `film.py` | a video of a recording, with CyberEther's plots |
| `check.py`, `check_sound.py`, `check_pictures.py`, `check_film.py` | the tests: [how to run them, and all results](results.md) |

## Not there yet

- The unpacking runs on the computer, not in the FPGA.
- Nothing sends from a microphone or a camera live; recordings only.
- Moving pictures would fit too: a try with 17 kbit/s gave 5 a second at 240 x 180, but one lost piece would spoil the next seconds.
- All the passes over the air went a few metres.
- The layout follows ORI's published plan (one packet for each voice frame, the callsign as label, a directory once a second), but nobody at ORI has checked it. `check.py` compares it with Wireshark's decoder.
