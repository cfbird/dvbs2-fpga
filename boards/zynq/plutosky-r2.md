# The receiver in the PlutoSky R2's own design

**Built with Vivado, meets the timing, checked in simulation in parts. The boot files start Linux in an emulator, without radio and FPGA. Not tried on a board yet.**

Target is the design of the [`matsvandamme/plutosky-r2-fpga-devkit`](https://github.com/matsvandamme/plutosky-r2-fpga-devkit) (looked at in commit
`2699741`), not the vendor's bare-metal AD936X example: it builds the whole system that starts from the SD card, with Vivado 2022.2. The kit takes
the FPGA part from the vendor's repository; that is Analog Devices' `hdl`, branch `plutosdr-fw-v038_m2k-fw-v032`, with four files in `projects/pluto` changed.

## What is added

[`r2/dvb_receiver.tcl`](r2/dvb_receiver.tcl) goes to the end of `projects/pluto/system_bd.tcl`. The radio path stays as it is; receive channel 1 goes to
the receiver as well:

```
axi_ad9361 -> rx_fir_decimator -> cpack -> axi_ad9361_adc_dma        as before
                               |
                               +-> dvb_axis -> new axi_dmac -> HP0 -> memory
```

| Function | Where |
|---|---|
| new `axi_dmac`, registers | `0x7c450000` |
| `dvb_axis`, registers, 64 bytes | `0x7c460000` |
| way to the memory | `S_AXI_HP0` (the radio uses HP1 and HP2) |
| interrupt | `ps-14`, in the device tree SPI 58, level high |

`0x7c440000` stays free: Analog Devices' own Pluto design has `axi_tdd` there.

- **Samples** come as 16 bits with sign, I in the low half, at most every second clock of `axi_ad9361/l_clk` (up to 250 MHz). They come whether or not a
  program has opened the radio: the driver sets the format when it starts, and the channel enables act only on `cpack`. So `tvalid` is not combined with them.
- **Level:** the converter's full scale is 2,048 here. In simulation the receiver decodes the same with an average level from 25 to 6,000.
- **Frames:** every frame ends with TLAST, which ends the DMA's transfer early; the DMA reports the true length. Without a waiting transfer the receiver
  stops, drops whole frames and counts them, and keeps its lock on the signal.
- **After a change of the sample rate** write 1 to register `0x00`: the radio's clock can glitch while it changes.

[`r2/device-tree.patch`](r2/device-tree.patch) adds the two blocks to the kit's device tree. The kit's kernel has no run-time overlays, so
`linux/dvb_dma-overlay.dts` is not for this board. No kernel setting has to change; `linux/` has the driver.

[`r2/boot-headers.patch`](r2/boot-headers.patch) adds the two address ranges to the headers of the kit's first boot loader. Without it the kit's check stops
the build. Vitis is not needed: the settings of processor and memory come from the FPGA design each time.

## Sample rate

The receiver wants two samples per symbol, `Fs = 2 * Rs`. In the FPGA there is only a filter that divides by 8 or does nothing; all other rates come from the AD9361.

| Symbol rate | converter | filter in the FPGA |
|---|---|---|
| 0.13 to 3.84 Msym/s | `16 * Rs` | ÷8 |
| 1.05 to 6 Msym/s | `2 * Rs` | off |

The first way is better where both work: the ÷8 filter is flat within 0.002 dB over the signal and keeps neighbours out by 79 dB (calculated from its coefficients, roll-off 0.20 and 0.35). The second
has a slower connection between AD9361 and FPGA, see [the note on its margin](r2/hardware.md#fpga-pins-and-voltages).

[`linux/dvb_radio.sh`](linux/dvb_radio.sh) sets all of it on the board, for receiving only. It first puts both transmitters to their lowest level and stops if that fails:

```bash
./dvb_radio.sh set 925100000 1000000 40          # frequency, symbols per second, gain in dB or "auto"
./dvb_radio.sh status                            # locked or not, mode, carrier offset, counters
```

Use a fixed gain for 16APSK and 32APSK: the automatic one changes the level in steps, also in the middle of a frame.

## Build

With the kit set up as its documentation says, Vivado 2022.2, from the top of this repository:

```bash
cd boards/zynq && vivado -mode batch -source package_ip.tcl && cd ../..        # makes build/ip
KIT=/path/to/plutosky-r2-fpga-devkit
(cd $KIT && ./devkit setup --target factory)                                    # the kit fetches the board's FPGA design
echo "source $PWD/boards/zynq/r2/dvb_receiver.tcl" >> $KIT/firmware/src/hdl/projects/pluto/system_bd.tcl
git -C $KIT apply $PWD/boards/zynq/r2/device-tree.patch $PWD/boards/zynq/r2/boot-headers.patch
(cd $KIT && ./devkit build --target factory)                                    # Vivado, makes system_top.xsa
(cd $KIT && ./devkit setup && ./devkit build --xsa firmware/src/hdl/projects/pluto/system_top.xsa)    # BOOT.bin, Linux, device tree
```

`./devkit setup --target factory` makes the FPGA folder anew, so add the `source` line again after it. If the kit has built its FPGA design before,
delete the Vivado project first, as the kit's page "Add your own logic to the FPGA" says. All of these steps have been run, with the kit's own checks passing.
`firmware-modern/output/` then holds the four files for the card's first partition: `BOOT.bin` (3.3 MB), `uImage`, `devicetree.dtb`, `uEnv.txt`.

The driver has to be compiled against exactly this kernel. The kit does not build modules, so the list of the kernel's symbols has to be made first:

```bash
K=$KIT/firmware-modern/src/linux; X="ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-"
make -C $K $X modules -j$(nproc)                                                # makes Module.symvers; uImage stays as it is
make -C boards/zynq/linux $X KDIR=$K                                            # dvb_dma.ko
```

The card needs a second partition with Debian. The kit's `tools/card_image.py` makes a complete image from these four files and `debian-rootfs.tar.gz` of the kit's release, without root rights; any
program that writes images puts it on a card.

**Test without a board:** QEMU's `xilinx-zynq-a9` starts these files from a card image: U-Boot, this kernel with this device tree, the kit's Debian (release v0.3), and
`dvb_dma.ko` loads. QEMU has no radio, no Ethernet chip and no FPGA; it answers reads from there with 0.

Result with the kit's commit `2699741`:

| | without receiver | with receiver | chip |
|---|---|---|---|
| LUT | 12,718 (24 %) | 37,820 (71 %) | 53,200 |
| block RAM | 2 (1 %) | 88.5 (63 %) | 140 |
| DSP | 94 (43 %) | 153 (70 %) | 220 |
| worst slack, whole design | +0.100 ns | +0.100 ns | |
| worst slack, 100 MHz clock (receiver) | +0.663 ns | +0.594 ns | |
| worst slack, 250 MHz clock (radio) | +0.336 ns | +0.232 ns | |

The plain design agrees with the numbers the kit publishes (12,717 LUT, +0.100 ns, a path of the Ethernet connection in both). With the receiver 95 % of the slices
hold something, so not much more fits without effort. The settings of processor and memory (`ps7_init.c`) are the same in both, line by line.

Every clock is defined in this result; look at that first when you build it yourself: without the two `create_clock` lines for the processor's clocks Vivado reports good timing and has not looked at the receiver at all.

## Start it

Only write the new `BOOT.bin` with its kernel and device tree to a second SD card, and keep the working one. The files belong together:
with this device tree and a `BOOT.bin` without the receiver, Linux reads from an address where nothing answers and most likely stops while starting. Do not load only the FPGA part on the
running board: Linux is using the radio and the Ethernet connection in it at that moment. Leave the QSPI memory
untouched; it holds the factory system. Keep the kit's patch `0025`, so that the 40 MHz reference runs free without a 10 MHz input.

## Before the first power-on

Read [`r2/hardware.md`](r2/hardware.md): what the schematic says about power levels, sockets, clock and boot switch. In short: 50 Ω on both transmit ports, 30 dB or more between a transmit and a receive
port, no antenna on a transmit port, and 1.8 V only on most pins of the header.
