# PlutoSky R2 integration recipe

**A plan from the documents, not a report: nothing here has been built or tried yet.**

Target the [`matsvandamme/plutosky-r2-fpga-devkit`](https://github.com/matsvandamme/plutosky-r2-fpga-devkit) design, not the vendor's
bare-metal AD936X example. It builds the whole SD-booted system and documents
Vivado 2022.2. Sources inspected at devkit commit
`2699741dd8005f2f7b25984767d87c49bf2b20e7` and vendor commit
`5213c01276df68c81eeb635c9c0b8a7ac25df85c`.

## Tap and clocks

Keep the existing radio path intact and fan RX1 out in parallel:

```
axi_ad9361 -> rx_fir_decimator -> cpack -> axi_ad9361_adc_dma (unchanged)
                                  |
                                  +-> dvb_axis -> new axi_dmac -> HP0 -> DDR
```

Connect `dvb_axis/s_axis_tdata` to
`{rx_fir_decimator/data_out_1, rx_fir_decimator/data_out_0}` (Q in bits 31:16,
I in 15:0), `s_axis_tvalid` to `valid_out_0` qualified by the RX1 enables,
`s_axis_aclk` to `axi_ad9361/l_clk`, and `s_axis_aresetn` to the inverse of
`axi_ad9361/rst`. Do not break any existing `cpack` connection.

Connect the wrapper's `aclk` and DMA AXI-Lite/memory clocks to `sys_cpu_clk`
(100 MHz), and both wrapper/DMA resets to `sys_cpu_resetn`. The sample and CPU
clocks need no fixed ratio because `dvb_cdc_fifo` crosses between them.

Package the VHDL with its AXI4-Lite and AXI4-Stream interfaces in IP-XACT (or
make equivalent module-reference connections). Allocate:

| Function | Suggested resource |
|---|---|
| `dvb_axis` control, 64 bytes | `0x7c440000` |
| new `axi_dmac` registers | `0x7c450000` |
| DMA DDR port | `S_AXI_HP0` |
| DMA interrupt | `ps-14`, device-tree SPI 58, level-high |

The existing design uses HP1/HP2, ps-11/12/13/15, and addresses through
`0x7c43xxxx`. Add matching device-tree nodes; do not move existing radio
nodes. The new DMA is not the radio's `cf-ad9361-lpc` channel.

Use ADI `axi_dmac` with `DMA_TYPE_SRC=1` (AXIS), `DMA_TYPE_DEST=0` (memory),
`DMA_DATA_WIDTH_SRC=32`, `CYCLIC=0`, `SYNC_TRANSFER_START=0`, and
`AXIS_TUSER_SYNC=0`. Tie stream `strb` and `keep` high and `user`, `id`, and
`dest` low. The wrapper already supplies 32-bit data, `tkeep=1111`, and TLAST;
no 64-bit converter is needed.

Queue 64 KiB per frame: soft output needs at most 64,800 data bytes plus its
header. TLAST defines the real transfer length; the programmed length is only
an upper bound. Enable and handle partial-length reporting, including type-5
abort packets. A small driver must expose those exact bytes as a character
device for `dvb_stream`; the devkit does not already contain that driver.
The wrapper has no interrupt or timestamps. Use the DMAC interrupt for buffer
completion. TUSER/sync is unnecessary when disabled as above.

## Sample rate

The FPGA fabric has only a bypass/÷8 receive FIR. `util_cpack` packs but does
not decimate, and there is no `util_cic`. The AD9361's own RX FIR/half-band
chain supplies the other rates. Set the rate entering `dvb_axis` to
`Fs = 2 * Rs` for two samples per symbol.

For `1 <= Rs <= 3.84 Msym/s`, one convenient setting is converter rate
`16 * Rs` with the fabric ÷8 filter engaged. For `3.84 < Rs <= 6 Msym/s`, use
converter rate `2 * Rs` with the fabric filter bypassed. Direct AD9361 rate
`2 * Rs` with fabric bypass is also an option over the whole range when its
clock-chain constraints permit it. Existing driver choices are only converter
rate and converter rate/8; arbitrary fabric factors are not available.

## Build and boot cautions

The published default devkit design uses 12,717 LUTs and 94/220 DSP48s; no
full BRAM report was found in the repository. A new implementation report is
required after adding the receiver. Keep the devkit's patch `0025` so an unused
10 MHz input leaves the 40 MHz reference free-running.

Only write a new `BOOT.bin` and matching kernel/device tree to the SD card.
Leave QSPI untouched; QSPI boot (`1 0`) remains the factory recovery path.
This recipe has not been run through Vivado or tested on hardware.

## Before the first power-on

The R2 is sold with and without a transmit amplifier. The devkit's authors have not measured its output; the older R1 with an amplifier gives about +19 dBm, and the AD9361's receiver survives about +2.5 dBm. So: no cable from a transmit to a receive port without enough attenuation (30 dB or more), and no antenna or other radio on a transmit port at power-on, because the R1 sends a short burst then. See [Before you transmit](https://matsvandamme.github.io/plutosky-r2-fpga-devkit/start/before-you-transmit/).
