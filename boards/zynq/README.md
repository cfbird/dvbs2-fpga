# Zynq-7020

The receiver for radios with a Zynq-7020 and an AD9361, first of all the [PlutoSky R2](https://github.com/OpenSourceSDRLab/PlutoSky-R2) (XC7Z020-2CLG484I). Samples from the radio go in, checked baseband frames come out in the memory of the ARM processor: QPSK to 32APSK, with pilots.

**Work in progress. Vivado places and routes it, alone and inside the PlutoSky R2's own design, and it meets the timing. It has run in simulation only, never on a Zynq.**

| File | Contents |
|---|---|
| `dvb_axis.vhd` | the receiver with the connections a Zynq design uses |
| `dvb_axis.xdc` | constraints for its two clocks |
| `place.tcl` | place and route with Vivado, for size and speed |
| `netlist.sh`, `tb_netlist.v` | compares Vivado's finished circuit with the source in simulation, word by word. No difference in 7 short frames with pilots, QPSK to 32APSK, for the version recommended below and, before the last savings, for `P=18` with all frames. The source runs with its default settings (`P=18`, all frames) each time |
| `package_ip.tcl` | makes an IP block for Vivado's block design out of it |
| `selftest.tcl`, `selftest_sim.tcl`, `tb_selftest.sv`, `selftest_run.cpp` | a complete design without a radio: samples from memory, frames back into memory. See below |
| `sim_axis.cpp`, `check_axis_rx.py`, `check_axis.py` | the whole block in simulation, against the frames sent and, for soft bits, against the model |
| `run_protocol_tests.sh` | the connections alone, in seconds: AXI4-Stream and AXI4-Lite rules, overrun, restart (`tb_axis_protocol.vhd`), and the buffer between the two clocks with resets at any moment (`tb_cdc_reset.vhd`) |
| `dvb_stream.cpp`, `test_stream.py` | program for the ARM side: words from a file, pipe or device in, transport stream to a pipe or by UDP out. Tested on a PC only |
| [`linux/`](linux/) | Linux driver: hands the frames from the DMA to a program as `/dev/dvb_words`, and the registers as files; `dvb_radio.sh` sets the radio. Tested in the PlutoSky R2's kernel in an emulator, never on a board |
| [`r2/`](r2/) | for the PlutoSky R2: `dvb_receiver.tcl` adds the receiver to the board's own FPGA design; `device-tree.patch` and `boot-headers.patch` tell Linux and the boot loader about it; `sim_dma.sh` simulates its DMA with our frames; [`hardware.md`](r2/hardware.md) is what the schematic says about power, sockets, clock and pins |
| [`plutosky-r2.md`](plutosky-r2.md) | what is added there, which addresses and interrupt, sample rates, what to watch |

## The block

`dvb_axis` has three connections:

- **Samples in**, AXI4-Stream, 32 bits (I in the low half, as Analog Devices' cores give it), with a clock of its own. About 2 samples per symbol.
- **Frames out**, AXI4-Stream, 32 bits, for a DMA into memory. Every frame ends with TLAST, also one that was cut off. The words are those of the B210 version, so the same code reads them.
- **Registers**, AXI4-Lite: restart, swap I and Q, decoder passes; lock, mode, carrier and timing offset, power, counters. The list is at the top of the file.

With `SOFT_MODE = true` it leaves out the decoder and gives soft bits instead.

At 100 MHz the receiver takes up to 6.25 million symbols per second when all frames have pilots (16 clocks per symbol); for roll-offs below 0.15 it is 4.16 million (24 clocks), or the same as before with `LANES = 10`, which has not been tried as a whole.
## Size and speed

Vivado 2022.2, placed and routed for the XC7Z020-2, the block alone:

| Version | Clock reached | LUT | Block RAM | DSP |
|---|---|---|---|---|
| `P=18`, all frames | 125 MHz | 24,866 (47 %) | 90 (64 %) | 61 (28 %) |
| `P=36`, `PILOTS_ONLY=true` | 125 MHz | 24,841 (47 %) | 85.5 (61 %) | 60 (27 %) |
| the same for roll-off 0.05 | 125 MHz | 25,162 (47 %) | 85.5 (61 %) | 60 (27 %) |
| soft bits, no decoder (before the last savings) | 100 MHz | 17,960 (34 %) | 9.5 (7 %) | 63 (29 %) |

**Recommended for the R2:** `P=36`, `FIFO_AB=15`, `PILOTS_ONLY=true`. `P=36` decodes twice as many bits at a time, which 32APSK needs at the highest rates. In simulation the decoder gives the same result as the model with all 34 codes. `PILOTS_ONLY` leaves out the part that follows the carrier through frames without pilots. That saves about 6,000 LUT. The receiver still recognizes such frames and steps over them.

143 MHz was just missed (by 0.2 ns) with the receiver of 2026-12-29.

Inside the PlutoSky R2's own design, next to the radio, with the receiver of 2026-12-29: 37,820 LUT (71 %), 88.5 block RAMs (63 %) and 153 DSP (70 %) for everything, timing met. See [`plutosky-r2.md`](plutosky-r2.md).

## Self-test design

`selftest.tcl` builds a complete design from the processor, Xilinx's DMA and the receiver. Stored samples go from memory through the receiver, and the frames come back into memory. The radio is not part of it, so it neither sends nor receives. In simulation with Xilinx's model of the processor, 7 of 8 frames arrive in memory bit for bit, also after a first run that was broken off; the receiver misses the first frame while it locks on. It meets the timing at 100 MHz with 28,831 LUT (54 %), 87.5 block RAMs (63 %) and 59 DSP (27 %).

```sh
vivado -mode batch -source boards/zynq/package_ip.tcl      # first: the IP block
vivado -mode batch -source boards/zynq/selftest.tcl        # result: build/selftest.bit.bin
```

Before anyone loads it on a PlutoSky R2:

- **The network goes down.** The board's Ethernet runs through the FPGA. Work on the USB serial console, and switch the board off and on to get back.
- **Put 50 Ω on the transmit ports, and turn the transmitter off first**, while the radio driver still runs: lowest transmit gain (`out_voltage*_hardwaregain` to `-89.75`), transmit oscillator off (`out_altvoltage1_TX_LO_powerdown` to `1`), then `ensm_mode` to `alert` and to `sleep`, and read it back. With this design all other FPGA pins are pulled low. Check in the schematic that this does not switch on the transmit amplifier.
- Then stop what uses the FPGA: `iiod`, the network, the drivers of the radio's data path and DMA. Loading another design under running drivers hangs the board.
- `selftest_run.cpp` needs 64 MB that Linux does not use: start Linux with `mem=960M` on a board with 1 GB.
- Some settings do not come with the FPGA file but from the board's boot loader: 100 MHz on the first clock for the FPGA (`FCLK_CLK0`; Analog Devices' designs set it to that), 64 bits for the memory port HP0 (the chip's default; `selftest_run` checks it), and everything about the memory chips. Only the memory's size, 1 GB, is built into the design.

`selftest_run.cpp` was tested on a PC against a simulated DMA: broken-off runs, DMA errors, more than 512 frames, the longest frame.

None of this has been tried on a board.

## Simulation

```sh
bash boards/zynq/run_protocol_tests.sh          # needs only GHDL
```

Five faults were put into copies of the block on purpose, among them a missing TLAST and a second read taken too early. The test notices all five. It also found a real one: after a restart while the DMA stood still, the open frame was not ended. That is corrected.

The whole receiver:

From the top folder, after `get-ori.sh` and compiling the model (see [Try it](../../README.md#try-it)):

```sh
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_axis boards/zynq/sim_axis.cpp decoder/work/sim_axis "-gFIFO_AB=15" \
    $(sh demod/sim/files.sh all) $PWD/demod/rtl/dvb_demod.vhd $PWD/boards/zynq/dvb_axis.vhd
python3 boards/zynq/check_axis_rx.py decoder/work/sim_axis 19,59,79,99 15 16 25     # modes (PLS codes), Es/N0, frames, clocks per sample
```

The samples come in at 30.72 MHz, the receiver runs at 100 MHz, and the output is blocked again and again. A frame counts only if it is exactly the one that was sent.
