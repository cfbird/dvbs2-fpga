# The PlutoSky R2's hardware

Read from the maker's [schematic](https://github.com/OpenSourceSDRLab/PlutoSky-R2/tree/main/hardware) (v1.1) and the parts' data sheets, for the version **with** transmit
amplifier. **Nothing here was measured on a board.** "Calculated" and "estimated" mark what is in neither document.

## Before anything is connected

| | |
|---|---|
| **Transmit ports** | put 50 Ω on both before the first power-on: no antenna, no other radio. While it starts, the AD9361 calibrates its transmitter, which puts out a tone for a few milliseconds at the transmit frequency, 2.4 GHz by default. No program can prevent that. |
| **Transmit to receive by cable** | **30 dB or more, always.** 40 to 50 dB for good measurements. 20 dB is not enough, see below. |
| **Receive ports** | nothing above +2.5 dBm, and no DC: the socket goes to ground through the transformer's winding. So no bias tee and no active antenna that gets its supply through the cable. |
| **Header JP5** | pin 1 is 5 V. Pins 3 to 20 take **1.8 V at most**. Pin 21 is 3.3 V, pin 23 as well. |
| **Firmware** | the maker's starts with 10 dB of transmit attenuation, the devkit's with 89.75 dB. With the maker's, a program that sends is loud at once. |

## Transmitter

```
AD9361 -> transformer TC1-1-13MX+ -> ADL5611 -> SMA          the same for TX1 and TX2
```

- **Power:** the AD9361 gives up to 8 dBm at 800 MHz, the ADL5611 amplifies by 22.2 dB and begins to compress at 21.0 dBm (both at 900 MHz). So the AD9361 can drive it far into
  saturation. Estimated maximum 22 to 24 dBm, about 200 mW; the data sheet has no number for that.
- **Attenuation:** 24 dBm down to the receiver's absolute maximum of 2.5 dBm needs 21.5 dB. Hence 30 dB with some margin.
- **16APSK and 32APSK** need a linear amplifier: as a start, an average of 6 to 7 dB below 21 dBm, that is 14 to 15 dBm (estimated). The setting that gives this has to be measured. Start at 30 dB of attenuation or more and
  go down while watching the spectrum.
- **No filter.** Harmonics of the oscillator and of the amplifier reach the socket. Before an antenna goes on, a band-pass or low-pass filter for the band is needed.
- **The amplifiers are always on,** each with 94 mA at 5 V, also while receiving. Without a signal they put out noise. A signal on one channel also comes out of the other, weaker: the AD9361 separates
  the two by 50 dB.
- The amplifier itself is safe: it withstands 20 dBm at its input, more than the AD9361 can give.
- Nothing measures the power: the AD9361's monitor inputs are grounded.

## Receiver

```
SMA -> transformer TC1-1-13MX+ -> 2 x 18 pF -> AD9361        the same for RX1 and RX2
```

- **No protection, no filter, no preamplifier.** The AD9361's noise figure is 2 dB at 800 MHz and 3 dB at 2.4 GHz, plus the loss in front of it. Next to strong transmitters a band filter helps.
- **Useful from about 400 MHz to 3 GHz.** Transformer and the two small capacitors together cost 1 to 2 dB from 435 MHz to 2.4 GHz, 3 to 4 dB at 144 MHz, 9 to 11 dB at 50 MHz (calculated for an input of 50 to
  100 Ω with the transformer's typical loss). The transformer is specified up to 3 GHz; the AD9361's 6 GHz does not help beyond that.

## Reference clock

- The 40 MHz oscillator feeds the AD9361 and the FPGA. An ADF4001 can lock it to 10 MHz at `10M_IN` (MMCX, 50 Ω, no DC): a sine of 0 to +10 dBm; the ADF4001 needs at least −5 dBm. The maker does not name the
  oscillator, so the loop's bandwidth cannot be calculated.
- The maker's design switches the locking on in any case; without 10 MHz the oscillator then wanders. The devkit's patch `0025` leaves it alone. For locking, rebuild with
  `LOCK_TO_10M = 1` ([details](https://matsvandamme.github.io/plutosky-r2-fpga-devkit/reference-clock/)).
- JP5 pin 23 connected to pin 24 selects an external 40 MHz clock from the small socket `RF3` instead of the board's oscillator.

## Power

The maker and the devkit say to connect both USB sockets when one is not enough. The schematic asks for some care with that:

- **One cable:** `DEBUG`, from a supply for 5 V and 3 A. In the schematic its 5 V **are** the board's 5 V. `USB2.0` feeds the board through a MAX40203, which is made for 1 A.
- **Two cables,** for the serial console and USB together: best with a USB power blocker (an adapter that passes only the data lines) on `USB2.0`, otherwise both from the same powered hub. If `USB2.0`
  has the higher voltage, current flows out of `DEBUG` into whatever is connected there, because nothing blocks it. So no two separate supplies or computers, and better not two sockets of one computer.
- An ordinary computer socket may be too weak. The estimated current is 0.8 A in idle and up to 1.8 A with both channels, Ethernet and this receiver. The devkit's authors saw a freeze and a restart
  with only `DEBUG` connected; what supplied it is not known.

## Boot switch

The two descriptions differ, and a wrong position gives no sign at all:

| | microSD card | QSPI |
|---|---|---|
| devkit, tried on a board | both sliders **away from** `ON` | |
| maker | both `1`, "up/on" | 1 up, 2 down |

In the schematic both contacts have to be **open** for the card, and `ON` normally means closed. So the devkit is right, and the maker's table has the card and JTAG the wrong way round; its line for QSPI is right. If nothing starts, switch off and try the other position.

## FPGA pins and voltages

- All 80 pins in the design's `system_constr.xdc` were compared with the schematic: none contradicts it. Five are not connected on this board: `iic_scl`, `iic_sda`, `pl_spi_clk_o`, `pl_spi_miso`, `pl_spi_mosi`.
- `ps7_init.c` of our design has the same contents as in the maker's v0.38 `system_top.xsa`, and the processor's settings differ only in what the devkit and this receiver add.
- **The data lines to the AD9361 run outside AMD's rules.** They are `LVDS_25` with internal termination in bank 13. [UG471](https://docs.amd.com/v/u/en-US/ug471_7Series_SelectIO) wants 2.5 V there for
  outputs and for the termination; the board supplies 1.8 V. The maker's and the devkit's boards work like this, but nobody guarantees the margin, and it gets smaller at high
  sample rates. With both channels the clock on these lines is four times the sample rate, so 245.76 MHz at 61.44 MS/s.

  Linux can measure the margin (the radio must not be in use): it tries all delays and prints a map, `o` where the data came through right.

  ```bash
  cd /sys/kernel/debug/iio/iio:device0            # the one whose name is ad9361-phy
  echo 1 > bist_timing_analysis; cat bist_timing_analysis
  ```

  A rule of thumb, not a guarantee: with fewer than three or four `o` in a row, use a lower sample rate. For the receiver the converter's rate can be 2 instead of 16 times the symbol rate, with the FPGA's ÷8 filter off.
