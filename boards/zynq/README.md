# Zynq-7020

The receiver for radios with a Zynq-7020 and an AD9361, first of all the [PlutoSky R2](https://github.com/OpenSourceSDRLab/PlutoSky-R2) (XC7Z020-2CLG484I). Samples from the radio go in, checked baseband frames come out in the memory of the ARM processor: QPSK to 32APSK, with pilots.

**Work in progress. This part has run in simulation only, never on a Zynq.**

| File | Contents |
|---|---|
| `dvb_axis.vhd` | the receiver with the connections a Zynq design uses |
| `dvb_axis.xdc` | constraints for its two clocks |
| `place.tcl` | place and route with Vivado, for size and speed. Not tried yet |
| `sim_axis.cpp`, `check_axis_rx.py`, `check_axis.py` | the whole block in simulation, against the frames sent and, for soft bits, against the model |
| `run_protocol_tests.sh` | the connections alone, in seconds: AXI4-Stream and AXI4-Lite rules, overrun, restart (`tb_axis_protocol.vhd`), and the buffer between the two clocks with resets at any moment (`tb_cdc_reset.vhd`) |
| `dvb_stream.cpp`, `test_stream.py` | program for the ARM side: words from a file, pipe or device in, transport stream to a pipe or by UDP out. Tested on a PC only |
| [`linux/`](linux/) | Linux driver: hands the frames from the DMA to a program as `/dev/dvb_words`, and the registers as files. Compiled, never loaded |
| [`plutosky-r2.md`](plutosky-r2.md) | how the block would go into the PlutoSky R2's design: where, which addresses, interrupt and sample rates |

## The block

`dvb_axis` has three connections:

- **Samples in**, AXI4-Stream, 32 bits (I in the low half, as Analog Devices' cores give it), with a clock of its own. About 2 samples per symbol.
- **Frames out**, AXI4-Stream, 32 bits, for a DMA into memory. Every frame ends with TLAST, also one that was cut off. The words are those of the B210 version, so the same code reads them.
- **Registers**, AXI4-Lite: restart, swap I and Q, decoder passes; lock, mode, carrier and timing offset, power, counters. The list is at the top of the file.

With `SOFT_MODE = true` it leaves out the decoder and gives soft bits instead.

At 100 MHz the receiver takes up to 6.25 million symbols per second when all frames have pilots (16 clocks per symbol). Whether the design reaches 100 MHz on this chip is an estimate until it has been placed and routed.

## Simulation

```sh
bash boards/zynq/run_protocol_tests.sh          # needs only GHDL
```

Five faults were put into copies of the block on purpose, among them a missing TLAST and a second read taken too early. The test notices all five. It also found a real one: after a restart while the DMA stood still, the open frame was not ended. That is corrected.

The whole receiver:

From the top folder, after `get-ori.sh` and compiling the model (see the main README):

```sh
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_axis boards/zynq/sim_axis.cpp decoder/work/sim_axis "-gFIFO_AB=15" \
    $(sh demod/sim/files.sh all) $PWD/demod/rtl/dvb_demod.vhd $PWD/boards/zynq/dvb_axis.vhd
python3 boards/zynq/check_axis_rx.py decoder/work/sim_axis 19,59,79,99 15 16 25     # modes (PLS codes), Es/N0, frames, clocks per sample
```

The samples come in at 30.72 MHz, the receiver runs at 100 MHz, and the output is blocked again and again. A frame counts only if it is exactly the one that was sent.
