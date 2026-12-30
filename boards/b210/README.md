# The receiver inside a USRP B210

The whole receiver runs in the FPGA of the radio, next to Ettus' own logic. There are three versions; the host program `dvb_b210_rx` works with all of them and notices by itself which one is loaded.

| Build with | Error correction | Modulations | LUTs | Block RAMs | Multipliers |
|---|---|---|---|---|---|
| `build.sh` | in the FPGA | QPSK, 8PSK | 60 % | 254 of 268 | 142 of 180 |
| [`APSK=1 build.sh`](#16apsk-and-32apsk-in-the-fpgas-own-decoder) | in the FPGA | QPSK to 32APSK | 63 % | 259 | 147 |
| [`SOFT=1 build.sh`](#error-correction-on-the-computer-16apsk-and-32apsk) | on the computer | QPSK to 32APSK | 53 % | 122 | 147 |

All live results below: a bladeRF x40 sends, a few metres away, indoors, with a strong signal. They show that it works in real time on a real radio, not how far it reaches.

## The image

`boards/b210/build.sh` puts the receiver into Ettus' UHD 4.9.0.1 image, on channel A. Channel B does nothing in it, to make room. Nothing is flashed; UHD loads the image over USB and unplugging the radio clears it. `dvb_b210_rx` loads it, tunes, and writes the received packets; its `test` mode sends samples from the computer through the receiver on the chip, without the antenna. It never transmits.

The image uses 55,732 LUTs (60 %), 254 of 268 block RAMs and 142 of 180 multipliers. Placement is partly luck at this size. `SEED=` in front of `build.sh` changes it; the default, 7, meets the timing (17.2 ns of 17.9 ns), and so does 5. With 3 it misses it by 0.4 ns, in the USB interface of Ettus' design; `build.sh` then sets the image aside. The simulated wrapper, read with the host program's own code, returns every packet of three test mixes. On the chip itself, 14 files of stored samples (QPSK and 8PSK, with and without pilots, some 0.4 to 1 dB above the limit, restarts, bursts) gave 2,351 packets, all exactly as sent, and the header readings are those of the C++ model to the last digit. Mixed with 16APSK and 32APSK, which this version does not decode, it follows the signal and gives the QPSK and 8PSK frames in between.

**If you built an image before the evening of 2026-12-27, build it again.** Two faults were found then: after a restart the receiver could stay blind to the signal, and ISE had built the matched filter wrongly, which cost 0.2 dB at an Es/N0 of 5 dB and 2 dB at 20 dB. [docs/testing.md](../../docs/testing.md#faults-found-this-way) tells the story. The live results below come from the images with both faults. The numbers for the receiver's limits do not change: they come from the model and the simulation, which did not have the filter fault.

## Live: QPSK and 8PSK

**Live** at 925.1 MHz, 800,000 symbols per second, sent by a bladeRF x40 a few metres away, indoors (2026-12-27). Every burst starts out of silence, so its first frame only serves to find the signal:

| Mode, normal frames | Frames sent | Decoded |
|---|---|---|
| QPSK 1/2, pilots | 38 | 37 |
| QPSK 11/20, no pilots | 38 | 37 |
| 8PSK 23/36, pilots | 56 | 55 |
| 8PSK 23/36, no pilots | 56 | 53 |

All losses were at the start of a burst. All 4,609 packets that came out were exactly as sent.

![Waterfall of the four bursts](../../docs/waterfall.png)

The same four bursts in an earlier run, as the B210 recorded them. The left side is weaker because the radio's analog filter was set too narrow, which was a mistake in the host program: the signal sits beside the oscillator, by one symbol rate, so the filter has to reach out to 1.6 times the symbol rate on each side. With the narrow filter one edge came in 13 dB weaker than the other, and 8PSK without pilots lost all of its frames. `dvb_b210_rx` now sets it wide enough; the table above is with the right setting.

<img src="../../docs/constellation.png" width="560" alt="Constellations of QPSK and 8PSK with the narrow filter and with the tilt taken out">

Symbols from that recording: left as recorded, right with the tilt taken out in software by an equaliser (set with known data from the first quarter, shown on the rest; the phase follows the known data in all four). The number is signal to error. With the tilt taken out, the receiver's exact model decodes 54 of the 56 frames of 8PSK without pilots, as recorded 2.

## 16APSK and 32APSK in the FPGA's own decoder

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

All 4,887 packets were exactly as sent, with none missing in between and no samples lost. This too was a strong signal, one pass of 7 seconds. What so narrow a carrier could be good for: [research/narrow-carrier.md](../../research/narrow-carrier.md).

For weaker signals and higher speed there is only the simulation so far:

| Normal frames with pilots | Limit in the standard | All frames right at 2 million symbols per second | at 3.5 million |
|---|---|---|---|
| 16APSK 3/4 | 10.21 dB | 10.6 dB | 11.6 dB |
| 32APSK 3/4 | 12.73 dB | 13.4 dB | 14.4 dB |
| 32APSK 5/6 | 14.28 dB | 15.4 dB | 16.4 dB |

"All" means all after the first one, which only serves to find the signal. These are single runs of 6 to 8 frames at a few levels, not exact limits. They were repeated on 2026-12-30 with the present receiver at 24 and 16 clocks per symbol, which is what `dvb_b210_rx` gives it at these two speeds. The faster the symbols come, the fewer passes the decoder can make: at 3.5 million symbols per second there is time for 7 passes in 16APSK 3/4 and 5 in 32APSK 3/4, and 1 dB below the levels in the last column most frames of these two were lost. With the smaller buffer (`FIFO_AB=13`) normal frames of 32APSK 5/6 overflow it at that speed: at 16.4 dB nothing came out, and even at 18 dB two of 8 frames were lost.

## Error correction on the computer: 16APSK and 32APSK

`SOFT=1 boards/b210/build.sh` builds another version of the image. It has the same demodulator, but sends the soft bits over USB, and the computer does the LDPC and BCH decoding. That halves the block RAM in the FPGA, takes 16APSK and 32APSK, and leaves time for all 25 decoder passes. `dvb_b210_rx` works with all three images and notices by itself which one is loaded. The image uses 48,995 LUTs (53 %), 122 block RAMs (46 %) and 147 multipliers (82 %); slowest path 16.1 ns of 17.9 ns with the default placement (`SEED=7`). An unlucky placement can miss the timing, so far always in the USB interface of Ettus' design; `build.sh` then sets the image aside.

The decoder on the computer (`decoder/soft_fec.hpp`, plain C++ with the compiler's vector types) gives the same bits as the VHDL decoder's model, frame by frame, and does 4.4 million symbols per second on one core of the laptop used here in the worst case (32APSK normal frames, all 25 passes), 18 million when the signal is good. That needs `-march=native` when compiling: without it the compiler uses only the oldest vector instructions, the result is the same, but nine times slower and too slow for a weak 32APSK signal above 0.48 million symbols per second. The words on USB are numbered; if some are lost, the frame is dropped, never patched together.

On the chip, with stored samples, it gives the same as the image with the large decoder in the 21 files described above: 5,673 packets, all exactly as sent, and the header readings of the C++ model to the last digit (49 of 49 headers in four files). Four starts in a row give the same frames in each of five modes. Bursts out of silence, three of 10 frames of short 32APSK 3/4 and three of 5 frames of the normal one: 27 of 30 and 12 of 15, the first of each burst only serves to find the signal. The commands are in [docs/testing.md](../../docs/testing.md#on-the-chip-without-a-radio-signal).

**Live** on 2026-12-28: 925.1 MHz, 800,000 symbols per second, sent by a bladeRF x40 a few metres away, indoors, signal to error 20.8 dB. Again every burst starts out of silence:

| Mode, normal frames, pilots | Data rate | Frames sent | Decoded |
|---|---|---|---|
| 8PSK 3/4 | 1.7 Mbit/s | 55 | 54 |
| 16APSK 2/3 | 2.1 Mbit/s | 73 | 72 |
| 16APSK 3/4 | 2.3 Mbit/s | 73 | 72 |
| 32APSK 3/4 | 2.9 Mbit/s | 91 | 90 |

Only the first frame of each burst is missing. All 8,993 packets that came out were exactly as sent.

<img src="../../docs/constellation-apsk.png" width="560" alt="Constellations of 8PSK, 16APSK and 32APSK as received">

A second pass, five minutes later. In the middle of each burst the B210 sent its raw samples for a quarter of a second instead of its results; the exact model of the receiver made these symbols out of them, with no equaliser. The number is signal to error. Outside those moments 6,591 packets were received, all exactly as sent; the receiver needed the first two frames of the 8PSK burst to find the signal, and one frame of each other burst.

**Live at 2 million symbols per second**, the same day and place, same transmitter gain, the signal 2.4 MHz wide:

| Mode, normal frames, pilots | Data rate | Signal to error | Frames lost at the start |
|---|---|---|---|
| QPSK 1/2 | 1.9 Mbit/s | 16.1 dB | 4 |
| 8PSK 3/4 | 4.4 Mbit/s | 16.2 dB | 3 |
| 16APSK 3/4 | 5.8 Mbit/s | 16.3 dB | 2 |
| 32APSK 3/4 | 7.2 Mbit/s | 16.7 dB | 2 |

<img src="../../docs/constellation-2msps.png" width="560" alt="Constellations of QPSK, 8PSK, 16APSK and 32APSK at 2 million symbols per second">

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
