# How the receiver is tested, and why this way

A receiver can look fine and still be wrong: the error correction hides small faults, and a fault that needs a rare signal never shows up on a good day. So the tests here do not ask "does it decode?" first. They ask "is every number the one it should be?", and only then go on to the chip and the radio.

Some words first. A *soft bit* is a received bit with a measure of how sure it is. The *PLS code* in a frame's header names the modulation, the code rate, the frame size and whether there are pilots. *Es/N0* is the energy of one symbol against the noise, in dB. *GHDL* and *CXXRTL* are the two simulators that run the VHDL. *Packets* are the 188-byte packets of the transport stream, not the DVB-S2 frames they travel in.

## The idea

1. **An exact model in C++ and Python.** It does the same whole-number arithmetic as the VHDL. It is fast enough for thousands of frames, so losses, limits and random starts are measured with the model.
2. **The VHDL must equal the model, bit for bit,** in the cases below. One differing soft bit is a failed test, even if every frame decodes. What was measured with the model then holds for the VHDL as far as the model also has its delays; while it searches for a signal the VHDL is a little later than the model, so the first frame can differ. The tests of the whole receiver cover that.
3. **The signals come from somebody else.** GNU Radio (gr-dtv) makes the frames for the whole receiver, so a misreading of the standard in this project does not cancel itself out. Some tests of the decoder alone use this project's own encoders, which `check_encoder.py` compares with GNU Radio.
4. **What the tools build must equal the VHDL.** A simulation reads the source. The chip gets what the synthesis made of it, and that is not always the same (see the first fault below).
5. **The same code on the chip,** first with stored samples over USB, where the right answer is known, then with live radio.

## What is run

Everything is started from the top folder. The comparing tests end with an exit code other than 0 if anything differs. `try_model.py` and `start_model.py` only print what they measure. `check_rx.py` and `check_b210.py` fail on wrong output, but not on missing frames: read their counts. For the VHDL tests of the demodulator set `YOSYS`, as in the [README](../README.md#try-it).

| Test | What it does | Why |
|---|---|---|
| `demod/sim/try_model.py`, `start_model.py` | the model on made-up channels: noise, frequency offset, wrong clock, phase noise; random starts | how good is the method? |
| `demod/sim/check_front.py`, `check_sync.py`, `check_header.py` | single blocks against the model | finds the place of a fault |
| `demod/sim/check_symbols.py` | symbols to soft bits: modes with and without pilots, a new mode every frame, missing headers, the signal gone for a while | the tracking logic has the most states |
| `demod/sim/check_pace.py` | the same with symbols at the speed of the radio, and with symbols that are exactly zero in awkward places | `check_symbols.py` waits until the receiver is ready for the next symbol; a radio does not |
| `demod/sim/check_restart.py` | a restart in noise or in the middle of a signal; the soft bits afterwards must be those after power-up | see below |
| `demod/sim/check_ranges.py` | the tracking logic in GHDL itself, over an hour | the fast simulation (CXXRTL) lets a number run over in silence, GHDL stops |
| `demod/sim/check_overrun.py` | the output blocked for up to 700,000 clocks | frames may be lost then, but never mixed up |
| `decoder/sim/check.py`, `check_fec.py`, `check_bch.py` | LDPC, BCH and both together against the models; with `psk8` the three bit orders of 8PSK, with `hurry` the early stop at different moments (nine in `check_fec.py`, seven in `check.py`), with `stall` pauses on both sides | most frames are too noisy on purpose: the wrong bits must be the same wrong bits |
| `decoder/sim/check_encoder.py`, `decoder/bch.py` | the models' code words against GNU Radio, all 34 codes | is the model itself right? |
| `demod/sim/check_rx.py` | the whole receiver: samples in, frames out, compared with what was sent | |
| `boards/b210/check_b210.py` | the receiver as it sits in the B210 image, still in simulation, read by the host program's own code | the parts in between are part of the test |
| `boards/b210/check_netlist.py` | ISE builds the front end, ISE's simulator runs the result against the source, without and with pauses between the samples | the other simulations read only the source |
| `boards/b210/check_dsp.py` | reads the finished layout of the whole image: does any multiplier block of the receiver change its function while it runs? `build.sh` calls it and throws the image away if so | in the whole image ISE may build the same source in another way than alone |

Do the tests notice a fault? Two were put into a copy of the decoder on purpose, a wrong bit order for 8PSK and an early stop that does nothing. `check_fec.py` failed on both.

## On the chip, without a radio signal

`dvb_b210_rx IMAGE test` writes samples from a file into the receiver on the B210 and reads the frames back. Nothing is transmitted, and the antenna plays no part. The samples come much more slowly than from a radio, so this shows that the logic is built right, not that it keeps up.

```sh
mkdir -p build; g++ -O2 -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd
python3 boards/b210/make_test.py make /tmp/t.i16                 # four modes in turn, 12 frames, 11 dB
build/dvb_b210_rx build/usrp_b210_dvbs2.bin test /tmp/t.i16 /tmp/t.ts
python3 boards/b210/make_test.py check /tmp/t.ts                 # 178 packets, all exactly as sent

python3 boards/b210/make_test.py restart /tmp/r.i16 18 11        # only makes the samples (here QPSK 1/2, 11 dB) and prints the command to run next
```

In the test with 12 frames the first one only serves to find the signal; the other 11 give the 178 packets.

**The restart test** plays the same piece of signal four times: once into a chip that has just been loaded, then after each of three restarts. Every piece has noise and 14 frames; 12 of them come out when all is well. Correctly decoded frames in each piece:

| Mode, short frames without pilots | Before the correction, two runs | With it |
|---|---|---|
| QPSK 1/4, 14 dB | 12, 0, 0, 5 and 12, 0, 0, 0 | 12, 12, 12, 12 |
| QPSK 1/2, 11 dB | 12, 8, 0, 8 and 12, 12, 5, 8 | 12, 12, 12, 12 |
| 8PSK 8/9, 14 dB | 12, 9, 0, 0 and 12, 11, 0, 0 | 12, 12, 12, 12 |

All 756 packets that came out with the correction were exactly as sent. The restarts come during noise, after 252,000 samples (178,000 for 8PSK). The column on the right is from the present image, seed 6; before each of the three tests another image was loaded, so that the first of the four pieces met a fresh receiver. The image for roll-off 0.35 gives the same: 12, 12, 12, 12 in all three modes.

**Whole numbers from the chip.** For every header the receiver also reports power, likeness, frequency and scale as whole numbers. With the same samples they must be those of the model, to the last digit. This is a much sharper test than counting frames: it showed the first fault below while every packet was still right.

```sh
python3 boards/b210/make_test.py make /tmp/n.i16 6 14 12         # QPSK 1/4, 14 dB, 12 frames
build/dvb_b210_rx build/usrp_b210_dvbs2.bin test /tmp/n.i16 /tmp/n.ts 2> /tmp/n.txt
python3 boards/b210/make_test.py numbers /tmp/n.i16 /tmp/n.txt   # needs the model, see the README
```

The present image gives the model's numbers in 11 of 11 headers of this file, and in 12 of 12 headers of a second one (QPSK 1/4, 14 dB). The image before the correction gave them in 0 of 12. The frequency word reaches the matched filter a little later in the chip than in the model, because the samples come over USB: `numbers` tries 0 to 4 samples and says which fits (here 2).

## Over the air

Bursts from a bladeRF x40 to the B210 over a few metres, with known data, so that every packet can be compared. The results are in the [README](../README.md#usrp-b210). This is the only test at full speed with a real oscillator, a real filter and real noise, and it found what no simulation had: an analog filter set too narrow by the host program.

A few metres indoors at 14 to 16 dB say nothing about range or about fading. The limits in noise come from the model.

## Timing

ISE's own report is not enough here. Ettus' constraint file lets it check the radio clock only at half its speed, so a faulty image can be called good. `boards/b210/check_timing.sh` checks the finished image at the real 56 MHz, and `build.sh` throws away an image that misses it.

One clock at 56 MHz is 17.86 ns. The slowest path of the present image (seed 6) takes 17.24 ns, with no errors for setup or hold. Of the same source, seeds 3, 4 and 5 also meet the timing (17.27, 17.23 and 17.14 ns).

## Faults found this way

| Fault | How it showed | Why the earlier tests missed it | Test now |
|---|---|---|---|
| ISE 14.7 built the matched filter wrongly. Every output is a sum that starts at 1024, for rounding; ISE moved the sum into a multiplier block and lost the 1024, so the sum began with a part of the one before. Measured on the headers this cost about 0.2 dB at an Es/N0 of 5 dB, 0.7 dB at 14 dB and 2 dB at 20 dB | the scale reported by the chip was 14 to 23 % lower than in the simulation. The model with this fault put in gives the chip's numbers exactly | the source is right, and the error correction repaired the rest | `check_dsp.py` finds it in the layout of the faulty image, `make_test.py numbers` on the chip. The sum is kept out of the multiplier blocks now |
| After a restart the frame search could stay blind: a running sum was set to zero, but the memory with the values it takes away again was not | on the chip and in simulation: frames missing after a restart; in the simulation at the speed of the radio 2 of 72 restarts were as after power-up, now 72 of 72 | every simulation began with an empty memory | `check_restart.py`, `make_test.py restart` |
| In a frame without pilots, a symbol of exactly zero right after the header could overwrite the marks of its neighbours and change the soft bits after it | a review of the code, then a test made for it | the test waited after every symbol | `check_pace.py` |
| After lost USB data the host program could join parts of two frames and call the result right; a wrong checksum was blamed on the packet after the damaged one | a review of the code, then lost words at many places | the simulation never lost anything | frame numbers are compared now; damaged packets carry the transport error mark |
| Several test scripts reported success whatever happened | a review of the code | nobody tests the tests | exit codes; faults put in on purpose |
| Analog filter too narrow | over the air: 8PSK without pilots lost all frames | the simulation has no analog filter | set in the host program |
| Radio clock not fully checked by ISE | a report that did not fit the clock | the tool said "all constraints met" | `check_timing.sh` |

## What is not tested

- A restart at full speed on the chip, or in the middle of a frame; that is only covered by the simulation. The restarts on the chip came during noise, with short frames without pilots at 11 to 14 dB.
- The netlist of anything but the front end. In the finished layout no other multiplier block of the receiver has the kind of wiring that went wrong there.
- Range, fading and interference over the air.
- Roll-off 0.25 on the chip.
- Lost USB data on a real B210: the reader was tested with words left out.
- While searching, the receiver needs 5,361 clocks to look at a possible header and does not look at others meanwhile. The model has to be told this (`deaf=`); other small delays of the VHDL during the search are not in the model.
