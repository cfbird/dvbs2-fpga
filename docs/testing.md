# How the receiver is tested, and why this way

A receiver can look fine and still be wrong: the error correction hides small faults, and a fault that needs a rare signal never shows up on a good day. So the tests here do not ask "does it decode?" first. They ask "is every number the one it should be?", and only then go on to the chip and the radio.

Some words first. A *soft bit* is a received bit with a measure of how sure it is. The *PLS code* in a frame's header names the modulation, the code rate, the frame size and whether there are pilots. *Es/N0* is the energy of one symbol against the noise, in dB. *GHDL* and *CXXRTL* are the two simulators that run the VHDL. *Packets* are the 188-byte packets of the transport stream, not the DVB-S2 frames they travel in.

## In short

**The receiver**

- Every block, and the chain up to the soft bits, against the C++ model, bit for bit. The front end: 12 cases; frame search to soft bits: 25 cases with and without pilots, a new mode every frame, missing headers, the signal gone for a while, noise in place of the data.
- The whole receiver on signals made with GNU Radio, down to the data. Frames come out exactly as sent at QPSK 1/2 1 dB, QPSK 1/4 -2 dB and 8PSK 23/36 6.5 dB, also with six modes in turn. No wrong frame has been called right.
- Three recordings off the air (QPSK 13/45, QPSK 11/20, 8PSK 23/36, all with pilots): the VHDL gets the same packets as the model.
- Overruns: with the output blocked for up to 700,000 clocks, the frames in between are lost, never mixed up, and the receiver goes on.
- Restarts in noise and in the middle of a signal: 72 of 72 give the same soft bits as after power-up, and on the B210 the same frames as after loading the image. Images built before 2026-12-27 evening did not do that.

**The LDPC decoder**

- VHDL against the model, all output bits, iteration count and flag: 102 short frames (all 17 codes, with pauses on both sides), and long frames of 8 codes. Most of these frames are too noisy to decode, on purpose: the thousands of wrong bits must be the same ones.
- Resets while loading, decoding and unloading; 9, 36 and 40 checks at a time.
- The model's code words equal GNU Radio's for all 34 codes.
- Faults put in on purpose are found.

## The idea

1. **An exact model in C++ and Python.** It does the same whole-number arithmetic as the VHDL. It is fast enough for thousands of frames, so losses, limits and random starts are measured with the model.
2. **The VHDL must equal the model, bit for bit,** in the cases below. One differing soft bit is a failed test, even if every frame decodes. What was measured with the model then holds for the VHDL as far as the model also has its delays; while it searches for a signal the VHDL is a little later than the model, so the first frame can differ. The tests of the whole receiver cover that.
3. **The signals come from somebody else.** GNU Radio (gr-dtv) makes the frames for the whole receiver, so a misreading of the standard in this project does not cancel itself out. Some tests of the decoder alone use this project's own encoders, which `check_encoder.py` compares with GNU Radio.
4. **What the tools build must equal the VHDL.** A simulation reads the source. The chip gets what the synthesis made of it, and that is not always the same (see the first fault below).
5. **The same code on the chip,** first with stored samples over USB, where the right answer is known, then with live radio.

## What is run

Everything is started from the top folder. The comparing tests end with an exit code other than 0 if anything differs. `try_model.py` and `start_model.py` only print what they measure. `check_rx.py` and `check_b210.py` fail on wrong output, but not on missing frames: read their counts. For the VHDL tests of the demodulator set `YOSYS`, as [below](#all-commands).

| Test | What it does | Why |
|---|---|---|
| `demod/sim/try_model.py`, `start_model.py` | the model on made-up channels: noise, frequency offset, wrong clock, phase noise; random starts | how good is the method? |
| `demod/sim/check_front.py`, `check_sync.py`, `check_header.py` | single blocks against the model | finds the place of a fault |
| `demod/sim/check_symbols.py` | symbols to soft bits: modes with and without pilots, a new mode every frame, missing headers, the signal gone for a while | the tracking logic has the most states |
| `demod/sim/check_apsk.py` | the same for 16APSK and 32APSK, 46 cases: every ring ratio, data as strong as the pilots or not, a new mode every frame, bursts out of silence, many missing headers, at the speed of the radio too | the level decides here, not only the phase |
| `demod/sim/check_pace.py` | the same with symbols at the speed of the radio, and with symbols that are exactly zero in awkward places | `check_symbols.py` waits until the receiver is ready for the next symbol; a radio does not. 84 runs, those with pilots down to 16 clocks per symbol |
| `demod/sim/check_restart.py` | a restart in noise or in the middle of a signal; the soft bits afterwards must be those after power-up | see below |
| `demod/sim/check_burst.py` | bursts with pauses between them, from 200 to 25,000 symbols, at the speed of the radio; also counts how many frames each burst loses at its start | a burst has to be found anew each time, and what the receiver does while it is busy with a wrong candidate decides how fast |
| `demod/sim/tb_queue/run.sh` | twelve cases around the noted second candidate and the search in the background, made to the clock: a sync and a header decoder that do as they are told, around the real `dvb_track` | cases that random signals hit once in many thousand searches. With a fault put in on purpose, a frame that begins and never ends, three of the twelve fail; `check_framing.py` does not notice it |
| `demod/sim/check_framing.py` | pauses, fades, missing headers and changes of mode at random, 24 runs: every frame that begins must end, with the right length, before the next one begins | half a frame would put the decoder out of step |
| `demod/sim/check_ranges.py` | the tracking logic in GHDL itself, over an hour | the fast simulation (CXXRTL) lets a number run over in silence, GHDL stops |
| `demod/sim/check_overrun.py` | the output blocked for up to 700,000 clocks | frames may be lost then, but never mixed up |
| `decoder/sim/check.py`, `check_fec.py`, `check_bch.py` | LDPC, BCH and both together against the models; with `psk8` the three bit orders of 8PSK, with `mod=16,32` those of 16APSK and 32APSK, with `hurry` the early stop at different moments (nine in `check_fec.py`, seven in `check.py`), with `stall` pauses on both sides | most frames are too noisy on purpose: the wrong bits must be the same wrong bits |
| `decoder/sim/check_encoder.py`, `decoder/bch.py` | the models' code words against GNU Radio, all 34 codes | is the model itself right? |
| `demod/sim/check_rx.py` | the whole receiver: samples in, frames out, compared with what was sent | |
| `boards/b210/check_b210.py` | the receiver as it sits in the B210 image, still in simulation, read by the host program's own code | the parts in between are part of the test |
| `boards/b210/check_soft_b210.py` | the B210 version that sends soft bits, from the samples to the frames; the soft bits must be those of the model, down to 8 clocks per sample; with `gaps` the signal has a missing header, a short pause and a long one | the front end works on several samples at once |
| `decoder/sim/check_soft.py`, `boards/b210/check_lost.cpp` | the decoder that runs on the computer against the models, all 34 codes; words left out on the way over USB | lost data must cost a frame, never make a wrong one |
| `boards/b210/check_netlist.py` | ISE builds the front end, ISE's simulator runs the result against the source, without and with pauses between the samples | the other simulations read only the source |
| `boards/zynq/netlist.sh` | the circuit that Vivado has placed and routed, simulated next to the source with the same samples: every word and every register at the end must be equal | the same question for the Zynq, for the whole receiver |
| `boards/zynq/selftest_sim.tcl` | a complete Zynq design with processor, DMA and memory in Xilinx's simulation, with a first run that is broken off | the receiver was right, but the way of the samples to it was not at first: Vivado had chosen a clock converter that damaged some |
| `boards/zynq/r2/sim_dma.sh` | Analog Devices' DMA with frames of 4 to 65,532 bytes, used the way the Linux driver uses it: every byte, the reported length, the order, the memory behind each frame; nothing may get lost while no transfer waits | our frames end before the length Linux asked for. It showed that the DMA mixes up very short transfers when more than four are open; the driver now keeps four |
| `boards/zynq/linux/test/` | the Linux driver in the PlutoSky R2's own kernel, in an emulator: frames of 4 to 65,532 bytes from a stand-in for the DMA, every byte compared, the device taken away under a reader | the driver compiled and its bookkeeping was tested, but it had never run. It would not have started on any board: one of its files had the name of a folder that Linux makes for every device |
| `boards/zynq/linux/test/test_radio.sh` | the script that sets the radio: which value goes into which file, that it refuses wrong ones, that it stops before anything else if a transmitter does not mute; with plain files in place of the drivers' ones | a variable used twice: the script would have written the name of a file instead of the frequency |
| `boards/b210/check_dsp.py` | reads the finished layout of the whole image: does any multiplier block of the receiver change its function while it runs, by its OPMODE inputs or by the reset or enable of the register behind them? `build.sh` calls it and throws the image away if so | in the whole image ISE may build the same source in another way than alone |

Do the tests notice a fault? Two were put into a copy of the decoder on purpose, a wrong bit order for 8PSK and an early stop that does nothing. `check_fec.py` failed on both. The same with two columns swapped in the bit order of 16APSK, and in that of 32APSK: it failed each time, and only for the modulation that was wrong.

## On the chip, without a radio signal

`dvb_b210_rx IMAGE test` writes samples from a file into the receiver on the B210 and reads the frames back. Nothing is transmitted, and the antenna plays no part. The samples come much more slowly than from a radio, so this shows that the logic is built right, not that it keeps up.

```sh
mkdir -p build; g++ -O2 -march=native -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd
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

All 756 packets that came out with the correction were exactly as sent. The restarts come during noise, after 252,000 samples (178,000 for 8PSK). The column on the right is from the present image, seed 7; before each of the three tests another image was loaded, so that the first of the four pieces met a fresh receiver. The image for roll-off 0.35 gives the same: 12, 12, 12, 12 in all three modes.

**Bursts out of silence.** Three bursts, noise only before and after each. The first frame of a burst serves to find the signal, so 27 of 30 and 12 of 15 is all there is to get. Right frames, on the chip, in the image that sends soft bits:

| Mode, with pilots, 14 dB | Before the correction for loud first headers | With it |
|---|---|---|
| 32APSK 3/4 short, 3 x 10 frames | 1 | 27 |
| 32APSK 3/4 normal, 3 x 5 frames | 0 | 12 |

```sh
python3 boards/b210/make_test.py bursts /tmp/b.i16 99 14 10 60000        # PLS code, Es/N0, frames, silence in symbols
build/dvb_b210_rx build/usrp_b210_dvbs2_soft.bin test /tmp/b.i16 /tmp/b.ts
```

**Whole numbers from the chip.** For every header the receiver also reports power, likeness, frequency and scale as whole numbers. With the same samples they must be those of the model, to the last digit. This is a much sharper test than counting frames: it showed the first fault below while every packet was still right.

```sh
python3 boards/b210/make_test.py make /tmp/n.i16 6 14 12         # QPSK 1/4, 14 dB, 12 frames
build/dvb_b210_rx build/usrp_b210_dvbs2.bin test /tmp/n.i16 /tmp/n.ts 2> /tmp/n.txt
python3 boards/b210/make_test.py numbers /tmp/n.i16 /tmp/n.txt   # needs the model, see below
```

The present image gives the model's numbers in 11 of 11 headers of this file, and in 12 of 12 headers of a second one (QPSK 1/4, 14 dB). The image before the correction gave them in 0 of 12. The first correction of the frequency is applied at a fixed symbol of the first frame, in the chip as in the model, so the two agree however fast the samples come. (`numbers` also tries small delays, for older images.)

**Steep edges.** The image for roll-off 0.05 went through the same tests with signals of that roll-off: 21 files, 5,673 packets, all exactly as sent, and the model's numbers in 49 of 49 headers. The image for 0.20 gives the same counts with its own signals. The files: two mixes of modes, eight single modes near their limit (QPSK 1/4 at -1.7 dB, 16APSK 3/4 at 11 dB, 32APSK 9/10 at 17 dB, and others), four short ones for the headers, four starts in a row in five modes, and bursts out of silence. `make_test.py` makes the signals with the roll-off for which `gen_tables.py` was last called, so call it with that of the image first, and compile the model again.

## Over the air

Bursts from a bladeRF x40 to the B210 over a few metres, with known data, so that every packet can be compared. The results are in the [page about the B210](../boards/b210/README.md). This is the only test at full speed with a real oscillator, a real filter and real noise, and it found what no simulation had: an analog filter set too narrow by the host program.

A few metres indoors at 14 to 20 dB say nothing about range or about fading. The limits in noise come from the model.

## All commands

From the top folder. Needs git, GHDL (4 or later) and Python 3 with NumPy and SciPy; GNU Radio with gr-dtv for `check_encoder.py`, the encoder tests and the demodulator tests; Yosys and clang for the fast simulations of the demodulator; UHD with its headers (`libuhd-dev`) for the B210 program.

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
python3 demod/sim/check_apsk.py                          # 16APSK and 32APSK, all ring ratios; also bursts
python3 demod/sim/check_pace.py                          # the same at the speed of the radio, with symbols that are exactly 0
python3 demod/sim/check_restart.py                       # after a restart in noise or in a signal: as after power-up?
python3 demod/sim/check_burst.py                         # bursts with pauses between them; how many frames does each lose at its start?  Also demod/sim/tb_queue/run.sh
python3 demod/sim/check_framing.py                       # pauses, fades and missing headers at random: does every frame that begins also end?
python3 demod/sim/check_ranges.py                        # in GHDL itself, which stops when a number leaves its range; slow
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_rx demod/sim/run_rx.cpp decoder/work/run_rx "" $(demod/sim/files.sh all)      # the whole receiver, 6 minutes to compile
python3 demod/sim/check_rx.py 18 1 frames=8

g++ -O2 -march=native -std=c++17 -o build/dvb_b210_rx boards/b210/dvb_b210_rx.cpp -luhd    # the B210 program; without arguments it says how to call it
CXX=clang++ OPT=-O2 demod/sim/fast.sh dvb_rx_b210 boards/b210/sim_b210.cpp decoder/work/sim_b210_soft "" $(demod/sim/files.sh soft) boards/b210/dvb_soft_b210.vhd
python3 boards/b210/check_soft_b210.py 19,59,79,99 15 16 21              # the B210 version with soft bits: PLS codes, Es/N0, frames, clocks per sample, and "gaps" for a signal with pauses; also decoder/sim/check_soft.py
python3 boards/b210/check_netlist.py                     # needs ISE: is the front end built as it is written?

encoder/build.sh                                         # S2X version
WRAP=1 python3 encoder/enc_switch.py 1 6 1 short         # seed, frames, pauses

DVB_FPGA=ext/dvb_fpga-fix encoder/build.sh $PWD/encoder/work/fix          # dvb_fpga-pr25: before the correction
python3 encoder/dummygen_test.py encoder/work/fix -1 89  # dummy frames, output paused for one clock
```

The GHDL simulations are slow, about a minute per 100,000 clocks; the fast ones do about 90,000 clocks a second.

## Timing

ISE's own report is not enough here. Ettus' constraint file lets it check the radio clock only at half its speed, so a faulty image can be called good. `boards/b210/check_timing.sh` checks the finished image at the real 56 MHz, and `build.sh` throws away an image that misses it.

One clock at 56 MHz is 17.86 ns. The slowest path of the present image with the decoder takes 17.20 ns, with 16APSK and 32APSK 17.27 ns, and that of the image with soft bits 16.14 ns, all with seed 7 and with no errors for setup or hold.

## Faults found this way

| Fault | How it showed | Why the earlier tests missed it | Test now |
|---|---|---|---|
| ISE 14.7 built the matched filter wrongly. Every output is a sum that starts at 1024, for rounding; ISE moved the sum into a multiplier block and lost the 1024, so the sum began with a part of the one before. Measured on the headers this cost about 0.2 dB at an Es/N0 of 5 dB, 0.7 dB at 14 dB and 2 dB at 20 dB | the scale reported by the chip was 14 to 23 % lower than in the simulation. The model with this fault put in gives the chip's numbers exactly | the source is right, and the error correction repaired the rest | `check_dsp.py` finds it in the layout of the faulty image, `make_test.py numbers` on the chip. The sum is kept out of the multiplier blocks now |
| After a restart the frame search could stay blind: a running sum was set to zero, but the memory with the values it takes away again was not | on the chip and in simulation: frames missing after a restart; in the simulation at the speed of the radio 2 of 72 restarts were as after power-up, now 72 of 72 | every simulation began with an empty memory | `check_restart.py`, `make_test.py restart` |
| After silence the level control is turned up, so the first header of a burst comes about 20 times too strong. It went into the noise estimate, and the soft bits were far too small for about ten frames; it also led the first decision about the frequency, which was a whole turn off in 13 to 20 of 100 bursts of 8PSK 3/4 and 32APSK 3/4, normal frames | in the restart test on the chip, short 32APSK 3/4 gave only 5 frames in each of the four pieces, where 13 are possible; the model gave the same 5, and all 13 with the correction | QPSK and 8PSK get along with soft bits that are too small. And a test helper counted a frame of nothing but zeros as right, because that is a valid code word | if the first header is more than twice as strong as the second, all averages begin with the second. Bursts in `check_apsk.py` |
| A counter of the known symbols, one part of the noise estimate, ran over when several headers in a row were missing | a review of the code; in the new test then 31,565 of 874,800 soft bits were wrong | the tests had one missing header, not four of five | `check_apsk.py` |
| In a frame without pilots, a symbol of exactly zero right after the header could overwrite the marks of its neighbours and change the soft bits after it | a review of the code, then a test made for it | the test waited after every symbol | `check_pace.py` |
| After lost USB data the host program could join parts of two frames and call the result right; a wrong checksum was blamed on the packet after the damaged one | a review of the code, then lost words at many places | the simulation never lost anything | frame numbers are compared now; damaged packets carry the transport error mark |
| Several test scripts reported success whatever happened | a review of the code | nobody tests the tests | exit codes; faults put in on purpose |
| The totals in the LDPC decoder were cut off at ±127, and some short codes then lost frames far above their threshold, about one in 30,000 | tens of millions of frames in the software version of the decoder, for all 68 modes: some curves stopped falling | the tests had a few hundred frames per point | 9-bit totals; [`research/ldpc-whole-numbers.md`](../research/ldpc-whole-numbers.md) |
| At a roll-off of 0.05 the timing loop went over to its slow setting before it had settled. Short frames of 32APSK 3/4 were bad after one start in five | random starts, 200 for each mode | the runs at the limit had only three starts for each mode, with long frames mostly; they showed a few lost frames and nothing more | `start_model.py` for the short modes too; a stronger correction while searching. [`research/steep-edges.md`](../research/steep-edges.md) |
| The made-up test signals began at a random moment within only a quarter of a symbol, always the same quarter | a review of the test programs | nobody tests the tests, again | `signals.py` covers the whole symbol |
| The B210 program chose clock dividers with which the radio's own filters bend the spectrum by 1 dB, at 2 million symbols per second for example; 0.2 dB lost with 32APSK | a review, with a calculation of these filters | the simulation begins after them | multiples of 4 wherever possible |
| With 50 filter coefficients the receiver lost samples at 22 clocks per symbol, the number the filter alone needs | the whole B210 receiver in simulation, at exactly that speed: 2 to 8 samples lost in some runs, and soft bits that differ | the filter was tested alone, and the whole receiver only at speeds with room to spare | 24 clocks per symbol is the limit now, and the tests run at it; the worst case, calculated, is 22.7 |
| Analog filter too narrow | over the air: 8PSK without pilots lost all frames | the simulation has no analog filter | set in the host program |
| Radio clock not fully checked by ISE | a report that did not fit the clock | the tool said "all constraints met" | `check_timing.sh` |

## What is not tested

- A restart at full speed on the chip, or in the middle of a frame; that is only covered by the simulation. The restarts on the chip came during noise, with short frames without pilots at 11 to 14 dB.
- The netlist of anything but the front end. In the finished layout no other multiplier block of the receiver has the kind of wiring that went wrong there.
- Range, fading and interference over the air.
- Roll-offs other than 0.05, 0.20 and 0.35 on the chip. Roll-offs other than 0.05, 0.20 and 0.35 over the air.
- Lost USB data on a real B210: the reader was tested with words left out.
- Live signals faster than 2 million symbols per second.
- Weak live signals with the image whose own decoder takes 16APSK and 32APSK; the two live tests so far, at roll-off 0.20 and 0.05, were one strong pass each.
- While searching, the receiver needs 5,361 clocks to look at a possible header. Of those that come meanwhile it notes the strongest and looks at it next. The model has to be told how long this takes (`deaf=`, in symbols); other small delays of the VHDL during the search are not in the model.
- A second, stronger signal on the same frequency. The receiver searches in the background only when a header of its own signal is missing.
