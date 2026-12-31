# Many voices in one carrier: tests and results

The sound is speech in Opus or, for tests, made-up bytes. Either way the contents of a voice frame follow from its channel and its number, so a receiver can check each byte. The passes over the air went a few metres; everything else is calculation, simulation, or stored samples in the chip.

## How to run the tests

From the top folder:

```sh
g++ -O1 -g -fsanitize=address,undefined -std=c++17 -o build/unpack_san gse/unpack.cpp
python3 gse/check_pictures.py build/speech.opv build/pictures.pic   # the pictures
python3 gse/check_film.py build/speech.opv build/pictures.pic       # the video; needs decoder/work/model
python3 gse/check_sound.py build/speech.opv                     # the player
python3 gse/check.py                                            # with tshark installed also against Wireshark's decoder
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0         # mode, symbols per second, seconds, Es/N0; needs decoder/work/model
python3 gse/through.py 32APSK-9_10 272e3 4 17.5 small=1         # without the headers that repeat
python3 gse/through.py 32APSK-9_10 425e3 4 17.5 label=0 keep=/tmp/v; build/dvb_b210_rx IMAGE test /tmp/v.i16 /tmp/v.gse; python3 gse/through.py read /tmp/v.gse
```

`check_sound.py` tests it without a loudspeaker: the sound is the same, sample for sample, as when the frames are decoded directly; with 5 and 30 % of the baseband frames lost, every voice frame that arrives is played; wrong numbers, stalls, two senders with one name, garbage, and an hour with clocks that differ.

## Simulation, all the way

64 voices, normal frames with pilots, roll-off 0.05, clock and carrier wrong by 20 ppm and 0.5 % of the symbol rate:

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

## In the chip

In the chip of a USRP B210: 32APSK 9/10 at roll-off 0.05, the samples stored and sent over USB: 6,336 of 6,336 voice frames and three directories at 17.5 dB, and 3,136 of 3,136 at 16.4 dB, byte for byte and in order. Without the headers that repeat, at 272 ksym/s and 16.4 dB, 6,336 of 6,336. With speech, 9 seconds of 32APSK 3/4 at 326 ksym/s and 13.2 dB: 14,336 of 14,336, all played. With 32 stations and pictures, the same mode, rate and time: 7,168 of 7,168 voice frames and 256 of 256 pictures, each byte for byte as sent. The second pass over the air was made with an earlier format that had a checksum of one byte in place of two, the third with the present one.

## Over the air

A bladeRF x40 sent the voices to the B210 a few metres away at 925.1 MHz, roll-off 0.05 (2026-12-30), 8 seconds each if nothing else is said.

| Mode | Headers | Symbol rate | Width | Baseband frames right | Voice frames right |
|---|---|---|---|---|---|
| 32APSK 9/10 | whole | 425 ksym/s | 446 kHz | 202 of 255 | 10,071 of 12,736 |
| 32APSK 3/4 | left out | 326 ksym/s | 342 kHz | 196 of 196 | 12,736 of 12,736 |
| 32APSK 3/4, with speech | left out | 326 ksym/s | 342 kHz | 196 of 196 | 12,736 of 12,736 |
| 32APSK 3/4, 32 stations with [pictures](README.md#pictures) | left out | 326 ksym/s | 342 kHz | 196 of 196 | 6,368 of 6,368, and 224 of 224 pictures |
| the same, 24 seconds, with a fade | left out | 326 ksym/s | 342 kHz | 551 of 587 | 17,994 of 19,168, and 688 of 736 pictures |

No voice frame came out wrong in any of them. In the first pass 10,071 of 12,736 voice frames arrived, all of them right; 53 of 255 baseband frames were lost. They were lost in six stretches of up to 0.9 seconds, while the receiver stayed locked. Its readings in between say 17.5 to 22 dB; the same setup had shown 23 to 24 dB that morning and lost nothing, and this mode needs a little over 16 dB. So the signal most likely faded below that for moments. An interfering signal is also possible, as no recording was made that could tell. A link in this mode needs more in reserve than this one had. The second pass, a quarter of an hour later, had 4 dB more power and a mode that needs about 3 dB less; the receiver's reading of the signal stayed at its upper end all the time. In the third pass, that afternoon, one of the 64 stations was a person recorded beforehand, the others the synthesizer, and `listen.py` played that station while it came in, without a frame missing. The fourth pass, an hour later, had 32 stations with a picture a second each; one of them was a person filmed beforehand, the others were drawn. All pictures were byte for byte those that were sent.

The fifth pass was recorded as samples by the B210, for [the video](README.md#a-video-of-it), and decoded afterwards, by the model and by the chip, with the same result. After 17 seconds the level went down by 5 to 17 dB for two seconds. 36 baseband frames were lost, all in that time, with 1,174 voice frames and 48 pictures; the receiver kept its lock, and nothing came out wrong. Outside of that Es/N0 was 21.4 dB. We do not know what caused the fade.

## Delay

From the arrival of a voice frame to the end of the baseband frame that brings its last byte, 3 % above that rate: 47 to 49 ms on average and 75 ms at most with 32APSK 9/10, 39 to 41 and 65 ms with 16APSK 3/4, 27 and 46 ms with QPSK 1/2. The receiver's decoding comes on top.

## What a lost baseband frame costs

A lost baseband frame takes at most 54 voice frames with it, but in normal operation not more than one from each station. Without the headers that repeat, a baseband frame holds more than 40 ms of sound: each frame of a simulated stream was taken out in turn, which cost most stations one voice frame and some two, 67 to 80 in all, and in the first half second, before the repeats of the whole frame were through, up to three from one station and 150 in all. None came out wrong.
