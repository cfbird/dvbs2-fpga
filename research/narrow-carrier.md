# Many voices in a narrow carrier

The question: 64 digital voice channels share one DVB-S2X carrier from a satellite, and the carrier may only take a small part of a transponder. How narrow can it be, and what decides that?

One voice channel is taken as an [Opulent Voice](https://github.com/OpenResearchInstitute/interlocutor) frame: 134 bytes, 25 times a second. With 10 bytes for the header of the packets in the stream (GSE), 64 channels are **1.843 Mbit/s**. That is an assumption of this note, not a published plan.

## Width

Normal frames, pilots, 80 bits of baseband header in every frame. "Ideal Es/N0" is the standard's figure (EN 302 307-1 table 13, EN 302 307-2 table 20a). "Power" is the signal power needed against QPSK 1/2, for the same noise density:

| Mode | Symbol rate | Width at roll-off 0.20 | Width at 0.05 | Ideal Es/N0 | Power |
|---|---|---|---|---|---|
| QPSK 1/2 | 1909 ksym/s | 2291 kHz | 2005 kHz | 1.00 dB | 0 dB |
| 8PSK 3/4 | 846 ksym/s | 1016 kHz | 889 kHz | 7.91 dB | +3.4 dB |
| 16APSK 3/4 | 636 ksym/s | 764 kHz | 668 kHz | 10.21 dB | +4.4 dB |
| 32APSK 3/4 | 509 ksym/s | 610 kHz | 534 kHz | 12.73 dB | +6.0 dB |
| 32APSK 9/10 | 423 ksym/s | 508 kHz | 444 kHz | 16.05 dB | +8.5 dB |
| 64APSK 4/5 | 398 ksym/s | 478 kHz | 418 kHz | 15.87 dB | +8.1 dB |
| 64APSK 5/6 | 382 ksym/s | 458 kHz | 401 kHz | 16.55 dB | +8.6 dB |

So 64 voices fit into half a megahertz, one twentieth of a 10 MHz transponder, if the signal is strong. The receiver in this repository does everything up to 32APSK 9/10; 64APSK is not built. It would save another 43 kHz at the most.

32APSK 9/10 at roll-off 0.05 and 425 ksym/s, which is 1.85 Mbit/s, has been [received over the air](../boards/b210/README.md#16apsk-and-32apsk-in-the-fpgas-own-decoder) by the USRP B210 version, over a few metres with a strong signal. That was numbered test data, not voice.

The symbol rates in the table count packets that never have to be split and nothing besides the voices. With splitting and a directory of the stations once a second, 32APSK 9/10 needs 425.3 ksym/s. [`gse/`](../gse/) has the packing and unpacking, the exact numbers, and how leaving out repeated headers would bring the carrier to about 291 kHz.

- 64APSK 4/5 is narrower than 32APSK 9/10 *and* needs slightly less signal.
- 64APSK 4/5 and 5/6 use the LDPC codes that DVB-S2 already has for these rates. The other three 64APSK modes need new code tables. 11/15 and 32/45 are wider than 32APSK 9/10.
- 64APSK exists only with normal frames. At 382 ksym/s one frame takes 29 ms.
- 128APSK and 256APSK would save 31 kHz more (128APSK 7/9) or 66 kHz (256APSK 3/4), for an Es/N0 that is 2 and 3 dB higher, and with much harder demands on the oscillators.

[`narrow_carrier.py`](narrow_carrier.py) makes this table for any data rate.

## Phase noise decides

A carrier with a low symbol rate is harder on the oscillators than one with a high rate. Pilots come every 1476 symbols: at 382 ksym/s that is only every 3.9 ms, 259 times a second. This receiver draws a straight line through the phases of the pilots. What the oscillator does more slowly than that is removed; what it does faster stays, and around 260 Hz it even comes out stronger, because the pilots are then too far apart to show which way the phase went:

| Phase noise at | 20 Hz | 50 Hz | 100 Hz | 200 Hz | 260 Hz | 1 kHz | 5 kHz | 20 kHz |
|---|---|---|---|---|---|---|---|---|
| left over | -33 dB | -18 dB | -6 dB | +2.1 dB | +3.1 dB | +2.8 dB | +1.0 dB | 0 dB |

Degrees (rms) left in the symbols, for oscillators of different quality. Below 1 kHz the noise is assumed to rise by 15 dB per decade; that part matters, and data sheets often leave it out:

| Oscillator | at 1 kHz | 10 kHz | 100 kHz | left at 382 ksym/s | at 2 Msym/s |
|---|---|---|---|---|---|
| poor PLL | -60 dBc/Hz | -75 | -85 | 7.6° | 5.5° |
| cheap PLL | -65 | -75 | -90 | 4.7° | 3.8° |
| good PLL | -70 | -80 | -95 | 2.7° | 2.1° |
| clean PLL | -75 | -85 | -100 | 1.5° | 1.2° |
| locked to a good reference | -80 | -92 | -108 | 0.8° | 0.6° |

What that does to a frame was tried in a simulation of the soft bits and the decoder with 20 to 30 frames for each case. It is a first look, and its program is not in this repository yet:

- **2.7°** costs 0.6 to 0.9 dB with 32APSK 9/10, 64APSK 4/5 and 64APSK 5/6.
- **4.7°** costs about 3 dB, with 64APSK 5/6 about 5 dB.
- **7.6°** is too much for all three: half of the frames or more were lost even at 25 dB.

Three things follow.

1. The step from 32APSK 9/10 to 64APSK does not make the demands on the oscillator much harder. An oscillator that is good enough for one is about good enough for the other.
2. The oscillators of the sender, the satellite and the receiver add up. Two at -70 dBc/Hz are one at -67.
3. For a receiver with a satellite head, the head's oscillator is what to look at first: -70 dBc/Hz or better at 1 kHz, and correspondingly low further out. For the oscillators in the table, a loop that also follows the data between the pilots would help less than one might hope: in the calculation a loop of 5 kHz made the error about 1.5 times smaller. Their noise is spread over all speeds from 100 Hz to 100 kHz.

## Open

Nothing here has been measured on a real satellite head. If you have a phase noise plot of one, from 10 Hz up, it would be welcome.
