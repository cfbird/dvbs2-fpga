# dvbs2-fpga

An open DVB-S2 / DVB-S2X receiver in VHDL: radio samples in, checked baseband frames out, QPSK to 32APSK. It runs inside a USRP B210 and decodes live radio.

[Open Research Institute](https://www.openresearch.institute/) has a finished [transmit chain](https://github.com/OpenResearchInstitute/dvb_fpga) and [asked for help with the receiver](https://www.openresearch.institute/2026/02/23/inner-circle-newsletter-january-february-2026/). This is an independent hobby project, not an ORI release.

<img src="docs/constellation-2msps.png" width="560" alt="Constellations of QPSK, 8PSK, 16APSK and 32APSK, received at 2 million symbols per second">

## What works over the air

A bladeRF x40 sends, the B210 receives:

| Test | Symbol rate | Result |
|---|---|---|
| [QPSK 1/2 to 32APSK 3/4](boards/b210/README.md#16apsk-and-32apsk-in-the-fpgas-own-decoder), up to 7.2 Mbit/s | 2 Msym/s | 420 of 424 frames |
| [Very steep edges](research/steep-edges.md), roll-off 0.05, QPSK 1/2 to 32APSK 9/10 | 425 ksym/s, 446 kHz wide | 147 of 151 frames |
| [64 voice channels in one carrier](gse/), 32APSK 3/4 | 326 ksym/s, 342 kHz wide | 12,736 of 12,736 voice frames |
| [32 voice channels with a picture every second](gse/#pictures), 32APSK 3/4 | 326 ksym/s, 342 kHz wide | 6,368 of 6,368 voice frames, 224 of 224 pictures |

In the first two, only the first frame of each burst is missing; the receiver needs it to find the signal. Everything that came out was exactly as sent. These were short passes over a few metres indoors with a strong signal, so they say nothing about range or fading. How it does in noise is known [from the exact model](docs/receiver.md#16apsk-and-32apsk): in 16APSK and 32APSK, none of 120 frames was lost 0.4 dB above the standard's ideal figure, in any of the eight modes tried.

## The receiver in numbers

| | |
|---|---|
| Modes | all of DVB-S2 from QPSK to 32APSK and 16 of S2X, normal and short frames; 16APSK and 32APSK only with pilots |
| Roll-off | any from 0.05 to 0.35, chosen before building |
| Carrier and clock | may be off by 2.5 % of the symbol rate and by 60 ppm |
| Speed | 16 clocks per symbol with pilots, 41 without: 3.5 and 1.27 Msym/s on the B210 (live so far: 2 with pilots) |
| Size | 25,848 LUTs, 153 block RAMs and 71 multipliers in the B210's Spartan-6; [other chips](docs/receiver.md#size) |

**Not there yet:** 16APSK and 32APSK without pilots, 64APSK and up, VL-SNR and the other S2X codes, changing the roll-off while running, streams with several inputs, tests over a distance.

## Where to find what

| Folder | What is in it |
|---|---|
| [`demod/`](demod/), [`decoder/`](decoder/) | the receiver in VHDL, its exact model in C++ and Python, and the tests. [How it works](docs/receiver.md) |
| [`boards/b210/`](boards/b210/) | the receiver in the USRP B210: three versions, the host program, all live results |
| [`boards/zynq/`](boards/zynq/) | the receiver for the Zynq-7020, with Linux driver. Simulation only so far |
| [`gse/`](gse/) | 64 Opulent Voice channels in one carrier, or 32 with a picture every second, and a player for them |
| [`encoder/`](encoder/) | for ORI's encoder: 16 S2X modes, corrected dummy frames, tests against GNU Radio |
| [`research/`](research/) | what was found out on the way: steep edges, the decoder's word lengths, narrow carriers for many voices |
| [`docs/testing.md`](docs/testing.md) | how all this is tested and why, every command, and the faults it found |

![The player's page: 64 stations with their sound levels, one of them chosen](gse/player.png)

The player with 64 stations. For this picture, 5 % of the baseband frames were left out on purpose, hence the lost voice frames.

## Try it

Without a radio, on Linux with git, g++, Python 3, NumPy, SciPy and GNU Radio (gr-dtv):

```sh
# fetches ORI's encoder and the code tables
./get-ori.sh
mkdir -p decoder/work build
# the receiver's exact model
g++ -O2 -std=c++17 -march=native -o decoder/work/model demod/model.cpp
# two modes in turn (PLS codes) at an Es/N0 of 8 dB, down to the decoded frames
python3 demod/sim/try_model.py 19,142 8 frames=20
```

With a USRP B210, [UHD](https://github.com/EttusResearch/uhd) with its headers, and Xilinx ISE 14.7 for the image:

```sh
# the FPGA image; APSK=1 in front for 16APSK and 32APSK
boards/b210/build.sh
g++ -O2 -march=native -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd
# says how to call it; it only receives, and flashes nothing
build/dvb_b210_rx
```

To hear the 64 voices: [gse/](gse/#listening). To run the VHDL against the model: [docs/testing.md](docs/testing.md#all-commands).

## Sources and licence

[CERN-OHL-W-2.0](LICENSE), the same as ORI's encoder. The Linux driver in `boards/zynq/linux` is a kernel module and therefore [GPL-2.0-only](https://spdx.org/licenses/GPL-2.0-only.html). The DVB-S2 tables are ORI's; the S2X tables came from [gr-dvbs2rx](https://github.com/igorauad/gr-dvbs2rx), which copied them from EN 302 307-2, and were compared with the standard again. The dummy frame patch builds on tdang08's pull request. The UHD patch changes Ettus' FPGA code and is under its licence (LGPL-3.0).
