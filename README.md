# dvbs2-fpga

An open LDPC decoder for DVB-S2 and DVB-S2X in VHDL, and additions to [Open Research Institute's DVB-S2 encoder](https://github.com/OpenResearchInstitute/dvb_fpga). ORI has a finished transmit chain and [asked for help with the receiver](https://www.openresearch.institute/2026/02/23/inner-circle-newsletter-january-february-2026/), where an open FPGA LDPC decoder is one of the missing parts.

**Status:** simulation and test builds only. The decoder has not run on a radio yet, and it is one block of a receiver, not a whole one. This is an independent hobby project, not an ORI release.

| Path | What it is |
|---|---|
| `decoder/rtl/` | the LDPC decoder, not tied to any board |
| `decoder/*.py` | code tables in the decoder's order, exact whole-number model, package generator |
| `decoder/sim/` | runs the VHDL in GHDL and compares it with the model, bit for bit |
| `decoder/syn/` | size and speed on a Cyclone IV and a Spartan-6 |
| `encoder/patches/` | for ORI's encoder: 16 S2X modes; a corrected dummy frame generator |
| `encoder/` | tests of the encoder against GNU Radio |

## Decoder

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

Not there yet: frame buffer in front, BCH decoder, demodulator (symbol timing, frame search, carrier, soft bits), VL-SNR and the other S2X codes.

## Additions to ORI's encoder

**S2X modes** (`encoder/patches/s2x-qpsk-8psk.patch`, for 297a5b7): QPSK 13/45, 9/20, 11/20 and 8PSK 23/36, 25/36, 13/18 in normal frames; QPSK 11/45, 4/15, 14/45, 7/15, 8/15, 32/45 and 8PSK 7/15, 8/15, 26/45, 32/45 in short frames. The board wrapper takes the S2X PLS code in its config byte (bit 7 set, bit 0 = pilots); S2 bytes mean what they did. Checked symbol by symbol against GNU Radio: every S2 and S2X mode through the wrapper, with and without pilots, in mixed order, with pauses.

**Dummy frames** (`encoder/patches/dummy-frames-on-pr25.patch`, on top of [pull request 25](https://github.com/OpenResearchInstitute/dvb_fpga/pull/25)): every frame has the right 3330 symbols, and the output may pause at any time.

## Try it

Needs git, GHDL (4 or later) and Python 3 with NumPy; GNU Radio with gr-dtv for `check_encoder.py` and the encoder tests.

```sh
./get-ori.sh                                             # ORI's encoder in four versions, into ext/

decoder/sim/build.sh short                               # or normal, or all
python3 decoder/sim/check.py short 1_2,8_9 0.0,2.0 1     # codes, dB from the threshold, frames each
python3 decoder/model.py short 1_2 0.6 300               # frames lost at an Es/N0
python3 decoder/sim/check_encoder.py

encoder/build.sh                                         # S2X version
WRAP=1 python3 encoder/enc_switch.py 1 6 1 short         # seed, frames, pauses

DVB_FPGA=ext/dvb_fpga-pr25 encoder/build.sh $PWD/encoder/work/pr25
python3 encoder/dummygen_test.py encoder/work/pr25 -1 89 # dummy frames, output paused for one clock
```

The simulations are slow, about a minute per 100,000 clocks.

## Sources and licence

[CERN-OHL-W-2.0](LICENSE), the same as ORI's encoder. The DVB-S2 tables are ORI's; the S2X tables came from [gr-dvbs2rx](https://github.com/igorauad/gr-dvbs2rx), which copied them from EN 302 307-2, and were compared with the standard again. The dummy frame patch builds on tdang08's pull request.
