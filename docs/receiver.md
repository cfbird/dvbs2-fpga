# The receiver in detail

How it works, what it can do and how large it is. The front page is the [README](../README.md); the tests are in [testing.md](testing.md); the version for the USRP B210 has [its own page](../boards/b210/README.md).

## Overview

`demod/rtl/dvb_rx.vhd` is the whole thing: 16-bit I/Q at two samples per symbol in, baseband frames out in bytes, with the mode, "all checks hold" and "header checksum right". Mode and frame size may change from frame to frame. All arithmetic is in whole numbers.

![Block diagram of the receiver](receiver.svg)

| Block | What it does |
|---|---|
| `dvb_front` | carrier rotation, matched filter and resampler in one (32 phases), level control, symbol timing (Gardner) |
| `dvb_sync` | looks for frame headers without knowing the frequency |
| `dvb_header` | header against all 256 PLS codes at 18 frequencies |
| `dvb_track` | follows the frames; phase from the pilots and headers; frequency; signal level |
| `dvb_blind` | phase and frequency of frames without pilots |
| `dvb_soft` | soft bits, for QPSK, 8PSK, 16APSK and 32APSK |
| `dvb_fifo`, `fec_dec` | buffer, LDPC, BCH, descrambling, header check |

- **Modes:** the DVB-S2 and S2X modes below, normal and short frames, with and without pilots. All DVB-S2 modes of 16APSK and 32APSK with pilots; the decoder in the FPGA takes them when built [with `APSK = true`](../boards/b210/README.md#16apsk-and-32apsk-in-the-fpgas-own-decoder), otherwise [the one on the computer](../boards/b210/README.md#error-correction-on-the-computer-16apsk-and-32apsk) does.
- **Roll-off:** 0.20 as it stands. For any other from 0.05 to 0.35 call `python3 demod/gen_tables.py 0.05` before building (once `./get-ori.sh` has run, because it reads the LDPC tables from `ext/`); it calculates the receive filter, 25 coefficients long, or 50 below a roll-off of 0.15. Checked in the exact model: 0.05, 0.10, 0.20 and 0.35 near the limit of ten modes, all within 0.03 dB of each other, and random starts. B210 images were built with 0.05, 0.20 and 0.35, and all three decode stored samples on the chip. The one with 0.35 is from the receiver of 2026-12-27; it was also tried over the air, with 3,746 packets, each exactly as sent. The one with 0.05 was tried over the air [on 2026-12-30](../boards/b210/README.md#16apsk-and-32apsk-in-the-fpgas-own-decoder). How it works, what it costs, and what went wrong first: [research/steep-edges.md](../research/steep-edges.md).
- **Range:** carrier within ±2.5 % of the symbol rate, clock within ±60 ppm.
- **Speed:** 16 clocks per symbol with pilots (24 with the 50 coefficients for steep edges), 41 without; frames without pilots that come too fast are dropped or cut off, and never reported as whole (in the simulation six modes still worked at 32 clocks and none at 28). On the B210 with its 56 MHz that is 3.5 million symbols per second with pilots (2.33 million with steep edges) and 1.27 million without; the clock can only be divided by certain numbers, and 44 is the next one above 41. Checked in simulation: the soft bits at 16 and 20 clocks with pilots and from 41 clocks on without are those of the model. The decoder in the FPGA gets less time the faster the symbols come. It holds one frame, so on long frames its time is what the buffer in front of it gives: at least 10 passes in every mode at 42 clocks per symbol, and for normal 8PSK 23/36 13 at 42 clocks, 20 at 64 and 24 at 80. It then stops early instead of losing the next frame; for 8PSK 23/36, 12 passes instead of 25 cost 0.25 dB, 15 cost 0.15 dB.
- **Loss:** 0.02 to 0.16 dB against a receiver that knows phase, frequency and timing (soft bits compared).

## 16APSK and 32APSK

These need the signal level as well as the phase: the receiver measures the power of the data symbols and of the noise in every frame and places the rings accordingly. It makes no assumption about how strong the data is against the pilots, because encoders differ: GNU Radio sends both equally strong, ORI's encoder puts the outer ring at 1. The soft bits compare each symbol with all points of the constellation, four points per clock, 8 clocks per symbol for 16APSK and 12 for 32APSK, on the three multipliers that QPSK and 8PSK use anyway. With the generic `APSK = false`, the default of the receiver with the decoder in the FPGA, all this is left out.

Frames lost in the exact model, 120 of each mode, 25 decoder passes, carrier off by 1 % of the symbol rate, clock by 30 ppm, phase noise 0.0015 rad per √symbol, signal from GNU Radio. "Ideal" is Table 13 of EN 302 307-1, which has 50 passes and perfect synchronisation; for short frames it allows another 0.2 to 0.3 dB:

| Mode, normal frames | Ideal Es/N0 | lost at +0.1 dB | +0.2 dB | +0.3 dB | +0.4 dB |
|---|---|---|---|---|---|
| 16APSK 2/3 | 8.97 dB | 1 | 0 | 0 | 0 |
| 16APSK 3/4 | 10.21 dB | 2 | 0 | 0 | 0 |
| 16APSK 5/6 | 11.61 dB | 0 | 0 | 0 | 0 |
| 16APSK 9/10 | 13.13 dB | 0 | 0 | 0 | 0 |
| 32APSK 3/4 | 12.73 dB | 55 | 3 | 0 | 0 |
| 32APSK 4/5 | 13.64 dB | 63 | 14 | 1 | 0 |
| 32APSK 5/6 | 14.28 dB | 23 | 1 | 0 | 0 |
| 32APSK 9/10 | 16.05 dB | 0 | 0 | 0 | 0 |

Random starts near the limit, 300 each (16APSK 3/4 at 10.4 dB short and 10.3 dB normal, 32APSK 3/4 at 13.2 and 13.0 dB): 1,198 of 1,200 had the first possible frame right, the other two the 4th and the 8th; after its first good frame none lost another.

## Without pilots

There is nothing known between two headers, up to 32,400 symbols apart. Each symbol is taken to the 4th or 8th power, which removes the data; a loop follows the rest in blocks of 128 symbols, and every block is corrected again with what the next 12 blocks say. The first time, a search over 75 frequencies finds the carrier well enough to count the turns from header to header. If the loop holds nothing but noise, the receiver notices within a few frames and searches again.

Random starts, 300 each, frequency within ±2.5 %, clock ±60 ppm, phase noise 0.0015 rad per √symbol. "Slipped" counts frames after the first good one:

| Mode without pilots | Es/N0 | First good frame | Slipped |
|---|---|---|---|
| QPSK 1/4 short | -2.35 dB | half by the 4th, all by the 12th | 0 of 4,396 |
| QPSK 1/4 normal | -2.35 dB | half by the 2nd, all by the 8th | 0 of 5,133 |
| QPSK 1/2 short | 1.0 dB | 297 the 1st possible, all by the 4th | 0 of 5,393 |
| 8PSK 3/5 short | 5.6 dB | half by the 5th, all by the 19th | 2 of 4,035 |
| 8PSK 3/5 normal | 5.6 dB | half by the 2nd, all by the 6th | 26 of 5,197 |
| 8PSK 23/36 normal | 6.1 dB | 283 the 1st possible, all by the 3rd | 3 of 5,382 |
| 8PSK 8/9 short | 11 dB | all the 1st possible | 0 of 5,400 |

8PSK 3/5 at its limit is the weak spot: about one normal frame in 200 slips. 8PSK 7/15 and 8/15 need pilots.

## Size

| Chip | Codes | Logic | Memory | Multipliers | Clock |
|---|---|---|---|---|---|
| Spartan-6 LX150 (USRP B210) | all 34 | 23,867 LUT, 21,378 registers | 143 RAMB16 + 9 RAMB8 | 66 DSP48 | 81.9 MHz |
| the same with 16APSK and 32APSK, buffer twice as large | all 34 | 25,848 LUT, 22,621 registers | 153 RAMB16 + 10 RAMB8 | 71 DSP48 | 81.5 MHz |
| Cyclone IV E40 (bladeRF x40) | 17 short | 37,568 LE | 114 M9K | 99 of 9 bits | 83.8 MHz |
| Zynq XC7Z020-2, with its connections, 36 decoder lanes, only frames with pilots | all 34 | 24,841 LUT, 20,779 registers | 85.5 blocks of 36 kbit | 60 DSP48 | 125 MHz |
| the same for roll-off 0.05 | all 34 | 25,162 LUT, 21,630 registers | 85.5 blocks of 36 kbit | 60 DSP48 | 125 MHz |

Placed and routed without a radio around it; on the Cyclone with a quarter of the soft-bit buffer, so with fewer decoder passes at high speed. Next to the bladeRF x40's own radio logic it does not fit.

## LDPC decoder

Soft bits of a frame go in, in transmission order; the BCH code word comes out in bytes, with "all checks hold" and the number of iterations. The code can change from frame to frame.

| | |
|---|---|
| Codes | all 11 DVB-S2 rates (short frames: 10), plus S2X normal 13/45, 9/20, 11/20, 23/36, 25/36, 13/18 and short 11/45, 4/15, 14/45, 7/15, 8/15, 26/45, 32/45 |
| Method | layered offset min-sum, 18 checks at a time (9 to 40 by a generic), stops when all checks hold |
| Word lengths | 6-bit input, 9-bit totals, 6-bit messages. [Why not 8](../research/ldpc-whole-numbers.md) |
| Input scale | 1.75 to 4.5 steps per unit of log-likelihood ratio, depending on the code; the receiver does this by itself (`STEPS` in `demod/gen_tables.py`) |
| Time | 40 clocks per iteration for each group of 360 connections. Short 1/2 with 25 iterations: 153,728 clocks a frame with loading and unloading, 4.2 Msym/s of QPSK at 80 MHz |

| Chip | Codes | Logic | Memory | Clock |
|---|---|---|---|---|
| Spartan-6 XC6SLX150-3 (USRP B210) | all 34 | 5,442 LUTs (6 %) | 120 RAMB16 (45 %) | 94 MHz |
| Cyclone IV EP4CE40-C8 (bladeRF x40) | 17 short | 7,300 logic elements (18 %) | 77 M9K (61 %) | 91 MHz |

Decoder alone, placed and routed; no radio around it. For all 34 codes use `ldpc_dec_pkg_all.vhd` in place of `ldpc_dec_pkg.vhd`.

How many frames it loses in noise, for all 68 modes and counted with 91 million frames: [research/ldpc-whole-numbers.md](../research/ldpc-whole-numbers.md#lost-frames-in-all-68-modes).

Two things to know if you write your own:

- In the DVB-S2 codes (not in the S2X codes here) a layer can use the same group of 360 bits two to four times. Taking no notice of that lost 85 % of the frames where the correct version lost under 1 %. Here every connection adds only the *change* of its message, so nothing is overwritten.
- `gen_pkg.py` orders the connections so that a group is never needed again before it has been written back. That is why there are no pauses.
