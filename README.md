# dvbs2-fpga

An open DVB-S2 / DVB-S2X receiver in VHDL, from radio samples to checked baseband frames, QPSK to 32APSK, and additions to [Open Research Institute's DVB-S2 encoder](https://github.com/OpenResearchInstitute/dvb_fpga). ORI has a finished transmit chain and [asked for help with the receiver](https://www.openresearch.institute/2026/02/23/inner-circle-newsletter-january-february-2026/).

**Status:** works in simulation, also on recordings made off the air. It also runs inside a USRP B210: samples sent to the chip over USB come back as exactly the packets the simulation gives. And it decodes live radio, QPSK to 32APSK, up to 2 million symbols per second, over a few metres indoors. This is an independent hobby project, not an ORI release.

| Path | What it is |
|---|---|
| `demod/` | the demodulator: samples in, soft bits out; exact model in C++, tests, size builds |
| `decoder/` | LDPC decoder, BCH decoder, descrambler, header check; exact models, tests, size builds |
| `boards/b210/` | the receiver inside the B210's own FPGA image, in three versions, a host program, and simulations of both together |
| [`boards/zynq/`](boards/zynq/) | the receiver with AXI connections for a Zynq-7020 (PlutoSky R2). Work in progress: fits and meets the timing, but simulation only so far |
| [`gse/`](gse/) | 64 voice channels as packets (GSE) in one carrier, and back out again |
| `encoder/patches/` | for ORI's encoder: 16 S2X modes; a corrected dummy frame generator |
| `encoder/` | tests of the encoder against GNU Radio |
| `docs/` | [how it is tested, and why](docs/testing.md); pictures |
| `research/` | [what was found out on the way](research/README.md): steep edges, the decoder's word lengths, how narrow a carrier for many voices can be; with programs and raw results |

## Receiver

`demod/rtl/dvb_rx.vhd` is the whole thing: 16-bit I/Q at two samples per symbol in, baseband frames out in bytes, with the mode, "all checks hold" and "header checksum right". Mode and frame size may change from frame to frame. All arithmetic is in whole numbers.

![Block diagram of the receiver](docs/receiver.svg)

| Block | What it does |
|---|---|
| `dvb_front` | carrier rotation, matched filter and resampler in one (32 phases), level control, symbol timing (Gardner) |
| `dvb_sync` | looks for frame headers without knowing the frequency |
| `dvb_header` | header against all 256 PLS codes at 18 frequencies |
| `dvb_track` | follows the frames; phase from the pilots and headers; frequency; signal level |
| `dvb_blind` | phase and frequency of frames without pilots |
| `dvb_soft` | soft bits, for QPSK, 8PSK, 16APSK and 32APSK |
| `dvb_fifo`, `fec_dec` | buffer, LDPC, BCH, descrambling, header check |

- **Modes:** the DVB-S2 and S2X modes below, normal and short frames, with and without pilots. All DVB-S2 modes of 16APSK and 32APSK with pilots; the decoder in the FPGA takes them when built [with `APSK = true`](#16apsk-and-32apsk-in-the-fpgas-own-decoder), otherwise [the one on the computer](#error-correction-on-the-computer-16apsk-and-32apsk) does.
- **Roll-off:** 0.20 as it stands. For any other from 0.05 to 0.35 call `python3 demod/gen_tables.py 0.05` before building (once `./get-ori.sh` has run, because it reads the LDPC tables from `ext/`); it calculates the receive filter, 25 coefficients long, or 50 below a roll-off of 0.15. Checked in the exact model: 0.05, 0.10, 0.20 and 0.35 near the limit of ten modes, all within 0.03 dB of each other, and random starts. B210 images were built with 0.05, 0.20 and 0.35, and all three decode stored samples on the chip. The one with 0.35 is from the receiver of 2026-12-27; it was also tried over the air, with 3,746 packets, each exactly as sent. The one with 0.05 was tried over the air [on 2026-12-30](#16apsk-and-32apsk-in-the-fpgas-own-decoder). How it works, what it costs, and what went wrong first: [research/steep-edges.md](research/steep-edges.md).
- **Range:** carrier within ±2.5 % of the symbol rate, clock within ±60 ppm.
- **Speed:** 16 clocks per symbol with pilots (24 with the 50 coefficients for steep edges), 41 without; frames without pilots that come too fast are dropped or cut off, and never reported as whole (in the simulation six modes still worked at 32 clocks and none at 28). On the B210 with its 56 MHz that is 3.5 million symbols per second with pilots (2.33 million with steep edges) and 1.27 million without; the clock can only be divided by certain numbers, and 44 is the next one above 41. Checked in simulation: the soft bits at 16 and 20 clocks with pilots and from 41 clocks on without are those of the model. The decoder in the FPGA gets less time the faster the symbols come. It holds one frame, so on long frames its time is what the buffer in front of it gives: at least 10 passes in every mode at 42 clocks per symbol, and for normal 8PSK 23/36 13 at 42 clocks, 20 at 64 and 24 at 80. It then stops early instead of losing the next frame; for 8PSK 23/36, 12 passes instead of 25 cost 0.25 dB, 15 cost 0.15 dB.
- **Loss:** 0.02 to 0.16 dB against a receiver that knows phase, frequency and timing (soft bits compared).

### 16APSK and 32APSK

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

### Without pilots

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

### How it was checked

The tests, the reasons for them, the commands, and the faults they found: [docs/testing.md](docs/testing.md). In short:

- Every block, and the chain up to the soft bits, against the C++ model, bit for bit. The front end: 12 cases; frame search to soft bits: 25 cases with and without pilots, a new mode every frame, missing headers, the signal gone for a while, noise in place of the data.
- The whole receiver on signals made with GNU Radio, down to the data. Frames come out exactly as sent at QPSK 1/2 1 dB, QPSK 1/4 -2 dB and 8PSK 23/36 6.5 dB, also with six modes in turn. No wrong frame has been called right.
- Three recordings off the air (QPSK 13/45, QPSK 11/20, 8PSK 23/36, all with pilots): the VHDL gets the same packets as the model.
- Overruns: with the output blocked for up to 700,000 clocks, the frames in between are lost, never mixed up, and the receiver goes on.
- Restarts in noise and in the middle of a signal: 72 of 72 give the same soft bits as after power-up, and on the B210 the same frames as after loading the image. Images built before 2026-12-27 evening did not do that.

| Chip | Codes | Logic | Memory | Multipliers | Clock |
|---|---|---|---|---|---|
| Spartan-6 LX150 (USRP B210) | all 34 | 23,867 LUT, 21,378 registers | 143 RAMB16 + 9 RAMB8 | 66 DSP48 | 81.9 MHz |
| the same with 16APSK and 32APSK, buffer twice as large | all 34 | 25,848 LUT, 22,621 registers | 153 RAMB16 + 10 RAMB8 | 71 DSP48 | 81.5 MHz |
| Cyclone IV E40 (bladeRF x40) | 17 short | 37,568 LE | 114 M9K | 99 of 9 bits | 83.8 MHz |
| Zynq XC7Z020-2, with its connections, 36 decoder lanes, only frames with pilots | all 34 | 24,841 LUT, 20,779 registers | 85.5 blocks of 36 kbit | 60 DSP48 | 125 MHz |
| the same for roll-off 0.05 | all 34 | 25,162 LUT, 21,630 registers | 85.5 blocks of 36 kbit | 60 DSP48 | 125 MHz |

Placed and routed without a radio around it; on the Cyclone with a quarter of the soft-bit buffer, so with fewer decoder passes at high speed. Next to the bladeRF x40's own radio logic it does not fit.

### USRP B210

`boards/b210/build.sh` puts the receiver into Ettus' UHD 4.9.0.1 image, on channel A. Channel B does nothing in it, to make room. Nothing is flashed; UHD loads the image over USB and unplugging the radio clears it. `dvb_b210_rx` loads it, tunes, and writes the received packets; its `test` mode sends samples from the computer through the receiver on the chip, without the antenna. It never transmits.

The image uses 55,732 LUTs (60 %), 254 of 268 block RAMs and 142 of 180 multipliers. Placement is partly luck at this size. `SEED=` in front of `build.sh` changes it; the default, 7, meets the timing (17.2 ns of 17.9 ns), and so does 5. With 3 it misses it by 0.4 ns, in the USB interface of Ettus' design; `build.sh` then sets the image aside. The simulated wrapper, read with the host program's own code, returns every packet of three test mixes. On the chip itself, 14 files of stored samples (QPSK and 8PSK, with and without pilots, some 0.4 to 1 dB above the limit, restarts, bursts) gave 2,351 packets, all exactly as sent, and the header readings are those of the C++ model to the last digit. Mixed with 16APSK and 32APSK, which this version does not decode, it follows the signal and gives the QPSK and 8PSK frames in between.

**If you built an image before the evening of 2026-12-27, build it again.** Two faults were found then: after a restart the receiver could stay blind to the signal, and ISE had built the matched filter wrongly, which cost 0.2 dB at an Es/N0 of 5 dB and 2 dB at 20 dB. [docs/testing.md](docs/testing.md#faults-found-this-way) tells the story. The live results below come from the images with both faults. The numbers for the receiver's limits do not change: they come from the model and the simulation, which did not have the filter fault.

**Live** at 925.1 MHz, 800,000 symbols per second, sent by a bladeRF x40 a few metres away, indoors (2026-12-27). Every burst starts out of silence, so its first frame only serves to find the signal:

| Mode, normal frames | Frames sent | Decoded |
|---|---|---|
| QPSK 1/2, pilots | 38 | 37 |
| QPSK 11/20, no pilots | 38 | 37 |
| 8PSK 23/36, pilots | 56 | 55 |
| 8PSK 23/36, no pilots | 56 | 53 |

All losses were at the start of a burst. All 4,609 packets that came out were exactly as sent.

![Waterfall of the four bursts](docs/waterfall.png)

The same four bursts in an earlier run, as the B210 recorded them. The left side is weaker because the radio's analog filter was set too narrow, which was a mistake in the host program: the signal sits beside the oscillator, by one symbol rate, so the filter has to reach out to 1.6 times the symbol rate on each side. With the narrow filter one edge came in 13 dB weaker than the other, and 8PSK without pilots lost all of its frames. `dvb_b210_rx` now sets it wide enough; the table above is with the right setting.

<img src="docs/constellation.png" width="560" alt="Constellations of QPSK and 8PSK with the narrow filter and with the tilt taken out">

Symbols from that recording: left as recorded, right with the tilt taken out in software by an equaliser (set with known data from the first quarter, shown on the rest; the phase follows the known data in all four). The number is signal to error. With the tilt taken out, the receiver's exact model decodes 54 of the 56 frames of 8PSK without pilots, as recorded 2.

### 16APSK and 32APSK in the FPGA's own decoder

`APSK=1 boards/b210/build.sh` builds the image so that its decoder takes 16APSK and 32APSK too. All 34 LDPC codes were compared bit for bit with the model and give no difference. The buffer in front of the decoder is twice as large in this version, because a long frame arrives faster the more bits a symbol has. That fills the chip: 58,528 LUTs (63 %), 259 of 268 block RAMs (97 %) and 147 of 180 multipliers (82 %); slowest path 17.3 ns of 17.9 ns with the default placement (`SEED=7`). For roll-off 0.05 it is 58,814 LUTs and the same in everything else. An earlier version missed the timing with `SEED=3`, in the USB interface of Ettus' design.

On the chip, with stored samples: 21 files, among them all four modulations in turn, eight single modes 0.4 to 1 dB above their limits, restarts and bursts out of silence, once with the image for roll-off 0.20 and signals of 0.20, once with both at 0.05. Each time all 5,673 packets were exactly as sent, and 49 of 49 headers gave the numbers of the C++ model.

**Live**, on the evening of 2026-12-28: a bladeRF x40 sends one burst of each mode at 2 million symbols per second on 925.1 MHz, a few metres away indoors, and the chip does everything down to the checked frames.

| Mode, normal frames, pilots | Data rate | Frames sent | Right | Lost |
|---|---|---|---|---|
| QPSK 1/2 | 1.9 Mbit/s | 61 | 60 | the first |
| 8PSK 3/4 | 4.4 Mbit/s | 91 | 90 | the first |
| 16APSK 3/4 | 5.8 Mbit/s | 121 | 120 | the first |
| 32APSK 3/4 | 7.2 Mbit/s | 151 | 150 | the first |

All 12,846 packets were exactly as sent, with none missing in between. The signal was strong, so the decoder needed only 3.4 passes on average.

**Live with roll-off 0.05**, on 2026-12-30: same radios, frequency and transmitter gain, indoors again, 425,000 symbols per second. That makes the signal 446 kHz wide (symbol rate times 1.05).

| Mode, normal frames, pilots | Data rate | Frames sent | Right | Lost |
|---|---|---|---|---|
| QPSK 1/2 | 0.41 Mbit/s | 21 | 20 | the first |
| 8PSK 3/4 | 0.93 Mbit/s | 30 | 29 | the first |
| 16APSK 3/4 | 1.23 Mbit/s | 40 | 39 | the first |
| 32APSK 9/10 | 1.85 Mbit/s | 60 | 59 | the first |

All 4,887 packets were exactly as sent, with none missing in between and no samples lost. This too was a strong signal, one pass of 7 seconds. What so narrow a carrier could be good for: [research/narrow-carrier.md](research/narrow-carrier.md).

For weaker signals and higher speed there is only the simulation so far:

| Normal frames with pilots | Limit in the standard | All frames right at 2 million symbols per second | at 3.5 million |
|---|---|---|---|
| 16APSK 3/4 | 10.21 dB | 10.6 dB | 11.6 dB |
| 32APSK 3/4 | 12.73 dB | 13.4 dB | 14.4 dB |
| 32APSK 5/6 | 14.28 dB | 15.4 dB | 16.4 dB |

"All" means all after the first one, which only serves to find the signal. These are single runs of 6 to 8 frames at a few levels, not exact limits. They were repeated on 2026-12-30 with the present receiver at 24 and 16 clocks per symbol, which is what `dvb_b210_rx` gives it at these two speeds. The faster the symbols come, the fewer passes the decoder can make: at 3.5 million symbols per second there is time for 7 passes in 16APSK 3/4 and 5 in 32APSK 3/4, and 1 dB below the levels in the last column most frames of these two were lost. With the smaller buffer (`FIFO_AB=13`) normal frames of 32APSK 5/6 overflow it at that speed: at 16.4 dB nothing came out, and even at 18 dB two of 8 frames were lost.

### Error correction on the computer: 16APSK and 32APSK

`SOFT=1 boards/b210/build.sh` builds another version of the image. It has the same demodulator, but sends the soft bits over USB, and the computer does the LDPC and BCH decoding. That halves the block RAM in the FPGA, takes 16APSK and 32APSK, and leaves time for all 25 decoder passes. `dvb_b210_rx` works with all three images and notices by itself which one is loaded. The image uses 48,995 LUTs (53 %), 122 block RAMs (46 %) and 147 multipliers (82 %); slowest path 16.1 ns of 17.9 ns with the default placement (`SEED=7`). An unlucky placement can miss the timing, so far always in the USB interface of Ettus' design; `build.sh` then sets the image aside.

The decoder on the computer (`decoder/soft_fec.hpp`, plain C++ with the compiler's vector types) gives the same bits as the VHDL decoder's model, frame by frame, and does 4.4 million symbols per second on one core of the laptop used here in the worst case (32APSK normal frames, all 25 passes), 18 million when the signal is good. That needs `-march=native` when compiling: without it the compiler uses only the oldest vector instructions, the result is the same, but nine times slower and too slow for a weak 32APSK signal above 0.48 million symbols per second. The words on USB are numbered; if some are lost, the frame is dropped, never patched together.

On the chip, with stored samples, it gives the same as the image with the large decoder in the 21 files described above: 5,673 packets, all exactly as sent, and the header readings of the C++ model to the last digit (49 of 49 headers in four files). Four starts in a row give the same frames in each of five modes. Bursts out of silence, three of 10 frames of short 32APSK 3/4 and three of 5 frames of the normal one: 27 of 30 and 12 of 15, the first of each burst only serves to find the signal. The commands are in [docs/testing.md](docs/testing.md#on-the-chip-without-a-radio-signal).

**Live** on 2026-12-28: 925.1 MHz, 800,000 symbols per second, sent by a bladeRF x40 a few metres away, indoors, signal to error 20.8 dB. Again every burst starts out of silence:

| Mode, normal frames, pilots | Data rate | Frames sent | Decoded |
|---|---|---|---|
| 8PSK 3/4 | 1.7 Mbit/s | 55 | 54 |
| 16APSK 2/3 | 2.1 Mbit/s | 73 | 72 |
| 16APSK 3/4 | 2.3 Mbit/s | 73 | 72 |
| 32APSK 3/4 | 2.9 Mbit/s | 91 | 90 |

Only the first frame of each burst is missing. All 8,993 packets that came out were exactly as sent.

<img src="docs/constellation-apsk.png" width="560" alt="Constellations of 8PSK, 16APSK and 32APSK as received">

A second pass, five minutes later. In the middle of each burst the B210 sent its raw samples for a quarter of a second instead of its results; the exact model of the receiver made these symbols out of them, with no equaliser. The number is signal to error. Outside those moments 6,591 packets were received, all exactly as sent; the receiver needed the first two frames of the 8PSK burst to find the signal, and one frame of each other burst.

**Live at 2 million symbols per second**, the same day and place, same transmitter gain, the signal 2.4 MHz wide:

| Mode, normal frames, pilots | Data rate | Signal to error | Frames lost at the start |
|---|---|---|---|
| QPSK 1/2 | 1.9 Mbit/s | 16.1 dB | 4 |
| 8PSK 3/4 | 4.4 Mbit/s | 16.2 dB | 3 |
| 16APSK 3/4 | 5.8 Mbit/s | 16.3 dB | 2 |
| 32APSK 3/4 | 7.2 Mbit/s | 16.7 dB | 2 |

<img src="docs/constellation-2msps.png" width="560" alt="Constellations of QPSK, 8PSK, 16APSK and 32APSK at 2 million symbols per second">

One second of each mode, again with a pause for raw samples in the middle, in 32APSK from the middle to the end. 9,491 packets were received, all exactly as sent, and none is missing outside the pause and the start of the burst. The start takes longer than at 800,000 symbols per second because looking at one possible header keeps the receiver busy for 5,361 clocks; at this speed that is 191 symbols, and the real header often came while it looked at a wrong one. The exact model shows the same.

That was the receiver of that morning. The present one notes the strongest candidate that comes in the meantime and looks at it next. In the exact model, with bursts of six frames in ten modes at 16, 28 and 41 clocks per symbol, 617 of 624 bursts now lose only the first frame, which serves to find the signal; before, it was 33 of the same 624. The tests with stored samples cannot show it, because they run slowly; the radio test below does.

Short pauses were the next weak spot. When the signal goes away, the receiver holds the old timing for five missing headers, so that a fade does not throw it out. A burst that began within that time at another moment lost up to five frames. Now it already searches in the background after the first missing header, and changes over if it finds a header elsewhere and the old signal does not show up again in the next pilots (without pilots: in the data). In the exact model, after pauses of 50 to 5,000 symbols, a burst loses 1.0 to 1.2 frames on average instead of 3 to 5 (QPSK and 16APSK, 36 bursts per case).

**Live again** in the afternoon with the present receiver, same place, frequency and level, 2 million symbols per second:

- The same four modes, one burst of each: only the first frame of each burst is lost, where it was 4, 3, 2 and 2 in the morning. In 32APSK two more are missing in the middle, where the noise rose for some milliseconds; the receiver stayed locked.
- Short pauses: 36 bursts of six short frames, 50 to 5,000 symbols of silence between them. In QPSK 1/2 and in 16APSK 3/4, decoded as they came in, every one of the 72 bursts lost only its first frame.
- Before and after on the same signal: of a third such series, 8PSK 3/4, the B210 sent its raw samples, and the exact models of both versions decoded them. After each of 34 pauses the version before lost five of six frames, the present one lost one.

All 14,964 packets received were exactly as sent.

Faster than that has not been decoded live. Without a signal, the B210 delivered all its words over USB 3 for ten seconds at 3.5 million.

Ettus' constraint file lets ISE check the radio clock only at 30.72 MHz, half of what it runs at with one channel. The patch adds the missing rule, and `check_timing.sh` checks the finished image for one channel at 56 MHz, the most the program asks for: no errors, slowest path 17.24 ns of the 17.86 ns there are. `check_dsp.py` then looks at the finished layout for the fault that ISE made in the matched filter.

## LDPC decoder

Soft bits of a frame go in, in transmission order; the BCH code word comes out in bytes, with "all checks hold" and the number of iterations. The code can change from frame to frame.

| | |
|---|---|
| Codes | all 11 DVB-S2 rates (short frames: 10), plus S2X normal 13/45, 9/20, 11/20, 23/36, 25/36, 13/18 and short 11/45, 4/15, 14/45, 7/15, 8/15, 26/45, 32/45 |
| Method | layered offset min-sum, 18 checks at a time (9 to 40 by a generic), stops when all checks hold |
| Word lengths | 6-bit input, 9-bit totals, 6-bit messages. [Why not 8](research/ldpc-whole-numbers.md) |
| Input scale | 1.75 to 4.5 steps per unit of log-likelihood ratio, depending on the code; the receiver does this by itself (`STEPS` in `demod/gen_tables.py`) |
| Time | 40 clocks per iteration for each group of 360 connections. Short 1/2 with 25 iterations: 153,728 clocks a frame with loading and unloading, 4.2 Msym/s of QPSK at 80 MHz |

| Chip | Codes | Logic | Memory | Clock |
|---|---|---|---|---|
| Spartan-6 XC6SLX150-3 (USRP B210) | all 34 | 5,442 LUTs (6 %) | 120 RAMB16 (45 %) | 94 MHz |
| Cyclone IV EP4CE40-C8 (bladeRF x40) | 17 short | 7,300 logic elements (18 %) | 77 M9K (61 %) | 91 MHz |

Decoder alone, placed and routed; no radio around it. For all 34 codes use `ldpc_dec_pkg_all.vhd` in place of `ldpc_dec_pkg.vhd`.

How many frames it loses in noise, for all 68 modes and counted with 91 million frames: [research/ldpc-whole-numbers.md](research/ldpc-whole-numbers.md#lost-frames-in-all-68-modes).

Two things to know if you write your own:

- In the DVB-S2 codes (not in the S2X codes here) a layer can use the same group of 360 bits two to four times. Taking no notice of that lost 85 % of the frames where the correct version lost under 1 %. Here every connection adds only the *change* of its message, so nothing is overwritten.
- `gen_pkg.py` orders the connections so that a group is never needed again before it has been written back. That is why there are no pauses.

### How it was checked

- VHDL against the model, all output bits, iteration count and flag: 102 short frames (all 17 codes, with pauses on both sides), and long frames of 8 codes. Most of these frames are too noisy to decode, on purpose: the thousands of wrong bits must be the same ones.
- Resets while loading, decoding and unloading; 9, 36 and 40 checks at a time.
- The model's code words equal GNU Radio's for all 34 codes.
- Faults put in on purpose are found.

Not there yet: 16APSK and 32APSK without pilots, 64APSK and up, VL-SNR and the other S2X codes, changing the roll-off while running, streams with several inputs.

## Additions to ORI's encoder

**S2X modes** (`encoder/patches/s2x-qpsk-8psk.patch`, for 297a5b7): QPSK 13/45, 9/20, 11/20 and 8PSK 23/36, 25/36, 13/18 in normal frames; QPSK 11/45, 4/15, 14/45, 7/15, 8/15, 32/45 and 8PSK 7/15, 8/15, 26/45, 32/45 in short frames. The board wrapper takes the S2X PLS code in its config byte (bit 7 set, bit 0 = pilots); S2 bytes mean what they did. Checked symbol by symbol against GNU Radio: every S2 and S2X mode through the wrapper, with and without pilots, in mixed order, with pauses.

**Dummy frames** (`encoder/patches/dummy-frames-on-pr25.patch`, on top of [pull request 25](https://github.com/OpenResearchInstitute/dvb_fpga/pull/25)): every frame has the right 3330 symbols, and the output may pause at any time.

## Try it

Needs git, GHDL (4 or later) and Python 3 with NumPy and SciPy; GNU Radio with gr-dtv for `check_encoder.py`, the encoder tests and the demodulator tests; Yosys and clang for the fast simulations of the demodulator; UHD with its headers (`libuhd-dev`) for the B210 program.

```sh
./get-ori.sh                                             # ORI's encoder in four versions, into ext/

decoder/sim/build.sh short                               # or normal, or all
python3 decoder/sim/check.py short 1_2,8_9 0.0,2.0 1     # codes, dB from the threshold, frames each
python3 decoder/model.py short 1_2 0.6 300               # frames lost at an Es/N0
python3 decoder/sim/check_encoder.py
python3 decoder/sim/check_bch.py short 1_2 0,1,12,13     # BCH decoder with so many wrong bits
python3 decoder/sim/check_fec.py short "short 1_2" 2.0  # all of the decoder

mkdir -p decoder/work build
g++ -O2 -std=c++17 -march=native -o decoder/work/model demod/model.cpp       # the demodulator's exact model
python3 demod/sim/try_model.py 19,142 8 frames=20        # PLS codes, Es/N0: down to the decoded frames
python3 demod/sim/start_model.py 18 1 starts=100         # many random starts
export YOSYS=yosys                                       # for the VHDL below: GHDL + Yosys (CXXRTL), about 50 times faster than GHDL alone
python3 demod/sim/check_symbols.py quick                 # VHDL against the model; also check_front, check_sync, check_header, check_overrun
python3 demod/sim/check_apsk.py                          # 16APSK and 32APSK, all ring ratios; also bursts
python3 demod/sim/check_pace.py                          # the same at the speed of the radio, with symbols that are exactly 0
python3 demod/sim/check_restart.py                       # after a restart in noise or in a signal: as after power-up?
python3 demod/sim/check_burst.py                         # bursts with pauses between them; how many frames does each lose at its start?  Also demod/sim/tb_queue/run.sh
python3 demod/sim/check_framing.py                       # pauses, fades and missing headers at random: does every frame that begins also end?
python3 demod/sim/check_ranges.py                        # in GHDL itself, which stops when a number leaves its range; slow
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_rx demod/sim/run_rx.cpp decoder/work/run_rx "" $(demod/sim/files.sh all)      # the whole receiver, 6 minutes to compile
python3 demod/sim/check_rx.py 18 1 frames=8

g++ -O2 -march=native -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd    # the B210 program; without arguments it says how to call it
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_rx_b210 boards/b210/sim_b210.cpp decoder/work/sim_b210_soft "" $(demod/sim/files.sh soft) boards/b210/dvb_soft_b210.vhd
python3 boards/b210/check_soft_b210.py 19,59,79,99 15 16 21              # the B210 version with soft bits: PLS codes, Es/N0, frames, clocks per sample, and "gaps" for a signal with pauses; also decoder/sim/check_soft.py
python3 boards/b210/check_netlist.py                     # needs ISE: is the front end built as it is written?

encoder/build.sh                                         # S2X version
WRAP=1 python3 encoder/enc_switch.py 1 6 1 short         # seed, frames, pauses

DVB_FPGA=ext/dvb_fpga-fix encoder/build.sh $PWD/encoder/work/fix          # dvb_fpga-pr25: before the correction
python3 encoder/dummygen_test.py encoder/work/fix -1 89  # dummy frames, output paused for one clock
```

The GHDL simulations are slow, about a minute per 100,000 clocks; the fast ones do about 90,000 clocks a second.

## Sources and licence

[CERN-OHL-W-2.0](LICENSE), the same as ORI's encoder. The Linux driver in `boards/zynq/linux` is a kernel module and therefore [GPL-2.0-only](https://spdx.org/licenses/GPL-2.0-only.html). The DVB-S2 tables are ORI's; the S2X tables came from [gr-dvbs2rx](https://github.com/igorauad/gr-dvbs2rx), which copied them from EN 302 307-2, and were compared with the standard again. The dummy frame patch builds on tdang08's pull request. The UHD patch changes Ettus' FPGA code and is under its licence (LGPL-3.0).
