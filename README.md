# dvbs2-fpga

An open DVB-S2 / DVB-S2X receiver in VHDL for QPSK and 8PSK, from radio samples to checked baseband frames, and additions to [Open Research Institute's DVB-S2 encoder](https://github.com/OpenResearchInstitute/dvb_fpga). ORI has a finished transmit chain and [asked for help with the receiver](https://www.openresearch.institute/2026/02/23/inner-circle-newsletter-january-february-2026/).

**Status:** works in simulation, also on recordings made off the air. It also runs inside a USRP B210: samples sent to the chip over USB come back as exactly the packets the simulation gives. And it decodes live radio, over a few metres indoors. This is an independent hobby project, not an ORI release.

| Path | What it is |
|---|---|
| `demod/` | the demodulator: samples in, soft bits out; exact model in C++, tests, size builds |
| `decoder/` | LDPC decoder, BCH decoder, descrambler, header check; exact models, tests, size builds |
| `boards/b210/` | the receiver inside the B210's own FPGA image, a host program, and a simulation of both together |
| `encoder/patches/` | for ORI's encoder: 16 S2X modes; a corrected dummy frame generator |
| `encoder/` | tests of the encoder against GNU Radio |
| `docs/` | [how it is tested, and why](docs/testing.md); pictures |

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
| `dvb_soft` | soft bits |
| `dvb_fifo`, `fec_dec` | buffer, LDPC, BCH, descrambling, header check |

- **Modes:** the DVB-S2 and S2X modes below, normal and short frames, with and without pilots.
- **Roll-off:** 0.20. For 0.25 or 0.35 call `python3 demod/gen_tables.py 0.35` before building; only the numbers of the matched filter change. Checked: the model near the limit of five modes (as good as with 0.20, within 0.04 dB), random starts, and the VHDL front end against the model. A B210 image with 0.35 meets the timing at 56 MHz, and four stored signals through the chip (short QPSK 1/2 and normal 8PSK 23/36, each with and without pilots, mixed at 11 dB; then QPSK 1/2 at 1.5 dB and 8PSK 23/36 at 7.2 dB without pilots, 8PSK 23/36 at 7.0 dB with pilots) give byte for byte the packets of the simulation, 699 in all, each exactly as sent. That was before the two corrections described under [USRP B210](#usrp-b210); the image built with them passed the first of these signals (178 of 178 packets), the restart test and the comparison of the header readings with the model. Over the air (bladeRF x40 to B210, indoors, 800 ksym/s, Es/N0 14 to 16 dB) it decoded normal QPSK 1/2 and 8PSK 23/36 with pilots, QPSK 11/20 and 8PSK 23/36 without: 3,746 packets, each exactly as sent. No image was built with 0.25.
- **Range:** carrier within ±2.5 % of the symbol rate, clock within ±60 ppm.
- **Speed:** at least 41 clocks per symbol (checked at 42: every sample taken, every frame after the first right 2 dB above the limit). The decoder holds one frame, so on long frames its time is what the buffer in front of it gives: at least 10 passes in every mode at 42 clocks per symbol, and for normal 8PSK 23/36 13 at 42 clocks, 20 at 64 and 24 at 80. It then stops early instead of losing the next frame; for 8PSK 23/36, 12 passes instead of 25 cost 0.25 dB, 15 cost 0.15 dB.
- **Loss:** 0.02 to 0.16 dB against a receiver that knows phase, frequency and timing (soft bits compared).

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

- Every block, and the chain up to the soft bits, against the C++ model, bit for bit. The front end: 10 cases; frame search to soft bits: 25 cases with and without pilots, a new mode every frame, missing headers, the signal gone for a while, noise in place of the data.
- The whole receiver on signals made with GNU Radio, down to the data. Frames come out exactly as sent at QPSK 1/2 1 dB, QPSK 1/4 -2 dB and 8PSK 23/36 6.5 dB, also with six modes in turn. No wrong frame has been called right.
- Three recordings off the air (QPSK 13/45, QPSK 11/20, 8PSK 23/36, all with pilots): the VHDL gets the same packets as the model.
- Overruns: with the output blocked for up to 700,000 clocks, the frames in between are lost, never mixed up, and the receiver goes on.
- Restarts in noise and in the middle of a signal: 72 of 72 give the same soft bits as after power-up, and on the B210 the same frames as after loading the image. Images built before 2026-12-27 evening did not do that.

| Chip | Codes | Logic | Memory | Multipliers | Clock |
|---|---|---|---|---|---|
| Spartan-6 LX150 (USRP B210) | all 34 | 24,129 LUT, 20,729 registers | 143 RAMB16 + 8 RAMB8 | 83 DSP48 | 81.8 MHz |
| Cyclone IV E40 (bladeRF x40) | 17 short | 38,198 LE | 111 M9K | 112 of 9 bits | 83.2 MHz |

Placed and routed without a radio around it; on the Cyclone with a quarter of the soft-bit buffer, so with fewer decoder passes at high speed. Next to the bladeRF x40's own radio logic it does not fit.

### USRP B210

`boards/b210/build.sh` puts the receiver into Ettus' UHD 4.9.0.1 image, on channel A. Channel B does nothing in it, to make room. Nothing is flashed; UHD loads the image over USB and unplugging the radio clears it. `dvb_b210_rx` loads it, tunes, and writes the received packets; its `test` mode sends samples from the computer through the receiver on the chip, without the antenna. It never transmits.

The image uses 56,514 LUTs (61 %), 253 of 268 block RAMs and 159 of 180 multipliers. Placement is partly luck at this size. `SEED=` in front of `build.sh` changes it; the default, 6, meets the timing. The simulated wrapper, read with the host program's own code, returns every packet of three test mixes. On the chip itself, `make_test.py` samples (QPSK and 8PSK, with and without pilots, 11 dB) gave 178 of 178 packets, byte for byte as simulated, and the header readings are those of the C++ model to the last digit.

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

Ettus' constraint file lets ISE check the radio clock only at 30.72 MHz, half of what it runs at with one channel. The patch adds the missing rule, and `check_timing.sh` checks the finished image for one channel at 56 MHz, the most the program asks for: no errors, slowest path 17.2 ns of the 17.9 ns there are. `check_dsp.py` then looks at the finished layout for the fault that ISE made in the matched filter.

## LDPC decoder

Soft bits of a frame go in, in transmission order; the BCH code word comes out in bytes, with "all checks hold" and the number of iterations. The code can change from frame to frame.

| | |
|---|---|
| Codes | all 11 DVB-S2 rates (short frames: 10), plus S2X normal 13/45, 9/20, 11/20, 23/36, 25/36, 13/18 and short 11/45, 4/15, 14/45, 7/15, 8/15, 26/45, 32/45 |
| Method | layered offset min-sum, 18 checks at a time (9 to 40 by a generic), stops when all checks hold |
| Word lengths | 6-bit input, 8-bit totals, 6-bit messages |
| Input scale | about 3 steps per unit of log-likelihood ratio |
| Time | 40 clocks per iteration for each group of 360 connections. Short 1/2 with 25 iterations: 153,728 clocks a frame with loading and unloading, 4.2 Msym/s of QPSK at 80 MHz |

| Chip | Codes | Logic | Memory | Clock |
|---|---|---|---|---|
| Spartan-6 XC6SLX150-3 (USRP B210) | all 34 | 5,996 LUTs (6 %) | 120 RAMB16 (44 %) | 82 MHz |
| Cyclone IV EP4CE40-C8 (bladeRF x40) | 17 short | 10,668 logic elements (27 %) | 78 M9K (62 %) | 84 MHz |

Decoder alone, placed and routed; no radio around it. For all 34 codes use `ldpc_dec_pkg_all.vhd` in place of `ldpc_dec_pkg.vhd`.

Frames lost in the model (QPSK, noise only, 25 iterations; "lost" = more errors than the BCH code corrects):

| Code | Es/N0 | Lost |
|---|---|---|
| short 1/4 | -3.0 dB | 0 of 200 |
| short 1/2 | 0.6 dB | 2 of 300 |
| short 8/9 | 6.4 dB | 0 of 200 |
| normal 1/2 | 1.1 dB | 0 of 60 |
| normal 5/6 | 5.2 dB | 0 of 60 |

Two things to know if you write your own:

- In the DVB-S2 codes (not in the S2X codes here) a layer can use the same group of 360 bits two to four times. Taking no notice of that lost 85 % of the frames where the correct version lost under 1 %. Here every connection adds only the *change* of its message, so nothing is overwritten.
- `gen_pkg.py` orders the connections so that a group is never needed again before it has been written back. That is why there are no pauses.

### How it was checked

- VHDL against the model, all output bits, iteration count and flag: 102 short frames (all 17 codes, with pauses on both sides), and long frames of 8 codes. Most of these frames are too noisy to decode, on purpose: the thousands of wrong bits must be the same ones.
- Resets while loading, decoding and unloading; 9, 36 and 40 checks at a time.
- The model's code words equal GNU Radio's for all 34 codes.
- Faults put in on purpose are found.

Not there yet: 16APSK and up, VL-SNR and the other S2X codes, the S2X roll-offs 0.05 to 0.15, changing the roll-off while running, streams with several inputs.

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
python3 demod/sim/check_pace.py                          # the same at the speed of the radio, with symbols that are exactly 0
python3 demod/sim/check_restart.py                       # after a restart in noise or in a signal: as after power-up?
python3 demod/sim/check_ranges.py                        # in GHDL itself, which stops when a number leaves its range; slow
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_rx demod/sim/run_rx.cpp decoder/work/run_rx "" $(demod/sim/files.sh all)      # the whole receiver, 6 minutes to compile
python3 demod/sim/check_rx.py 18 1 frames=8

g++ -O2 -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd    # the B210 program; without arguments it says how to call it
python3 boards/b210/check_netlist.py                     # needs ISE: is the front end built as it is written?

encoder/build.sh                                         # S2X version
WRAP=1 python3 encoder/enc_switch.py 1 6 1 short         # seed, frames, pauses

DVB_FPGA=ext/dvb_fpga-fix encoder/build.sh $PWD/encoder/work/fix          # dvb_fpga-pr25: before the correction
python3 encoder/dummygen_test.py encoder/work/fix -1 89  # dummy frames, output paused for one clock
```

The GHDL simulations are slow, about a minute per 100,000 clocks; the fast ones do about 90,000 clocks a second.

## Sources and licence

[CERN-OHL-W-2.0](LICENSE), the same as ORI's encoder. The DVB-S2 tables are ORI's; the S2X tables came from [gr-dvbs2rx](https://github.com/igorauad/gr-dvbs2rx), which copied them from EN 302 307-2, and were compared with the standard again. The dummy frame patch builds on tdang08's pull request. The UHD patch changes Ettus' FPGA code and is under its licence (LGPL-3.0).
