# Steep edges: roll-off 0.05 and 0.10

A carrier takes up *symbol rate × (1 + roll-off)*. DVB-S2 has 0.35, 0.25 and 0.20, DVB-S2X adds 0.15, 0.10 and 0.05. Going from 0.20 to 0.05 saves one eighth of the bandwidth at the same data rate, and in a small slice of a satellite transponder that counts.

This receiver works at two samples per symbol. The matched filter is also the resampler: 32 sets of coefficients for 32 positions between two samples. A Gardner detector and a loop of second order keep the timing. That was made for 0.20 to 0.35. Using it for 0.05 by just calculating the coefficients for 0.05 went like this (the exact model of the receiver, soft bits compared with those of a perfect receiver):

| 25 coefficients, root-raised cosine cut off at the ends | at 0.20 | at 0.05 |
|---|---|---|
| 32APSK 9/10 at 16.5 dB, as good as | 16.32 dB | 15.75 dB |
| QPSK 1/2 at 1.5 dB | 1.39 dB | loses the signal at times |

With 49 or 81 coefficients the first line got better (16.20 and 16.29 dB). QPSK 1/4 at -1.9 dB failed with every length. So there were two separate faults.

## 1. The filter

The steeper the edges, the longer the pulse rings, and cutting it off leaves interference between symbols. But a cut-off root-raised cosine is not the best filter of that length. The best one can be calculated: the weighted sum of the samples that has the smallest error, given the symbols beside the wanted one, white noise, and other carriers next door. That is one small system of linear equations for each of the 32 positions (`taps()` in [`demod/gen_tables.py`](../demod/gen_tables.py), a dozen lines).

Loss against a perfect matched filter at roll-off 0.05, worst of the 32 positions, coefficients rounded to 12 bits, for a sender with an ideal pulse:

| Coefficients | Cut off, at 16 dB | Best without neighbours | Best with neighbours in mind |
|---|---|---|---|
| 25 | 0.43 dB | 0.09 dB | 0.21 dB |
| 33 | 0.22 dB | 0.04 dB | 0.08 dB |
| 41 | 0.12 dB | 0.02 dB | 0.04 dB |
| 50 | 0.05 dB | 0.01 dB | 0.02 dB |
| 50, at 22 dB | 0.20 dB | 0.02 dB | 0.04 dB |

The middle column looks tempting, and is a trap. That filter pays for its small loss with a poor stop band. Two carriers 10 dB stronger, right beside ours (distance 1.05 × symbol rate, so without any gap), then cost in all:

| Coefficients | Cut off | Best without neighbours | Best with neighbours in mind |
|---|---|---|---|
| 25 | 2.05 dB | 3.90 dB | 1.70 dB |
| 33 | 1.25 dB | 2.28 dB | 0.74 dB |
| 50 | 0.33 dB | 0.76 dB | 0.12 dB |

The Es/N0 is 16 dB in both tables. The receiver uses the last column: 50 coefficients below a roll-off of 0.15, 25 otherwise. The method is better for the old roll-offs too: at 0.20 the self-interference goes down from -45.5 to -58.5 dB with the same 25 coefficients. At 0.10, 25 coefficients would do for most purposes (0.03 dB at 16 dB, 0.08 dB at 22 dB).

**What no filter at two samples per symbol can do:** whatever lies more than 1.475 × symbol rate away from the middle has been folded onto the wanted signal before the filter sees it. The radio's own decimation filters have to remove it.

## 2. The timing loop

The Gardner detector lives on the edges of the spectrum. Its slope for a raised cosine with roll-off α is

*K = 8 sin(πα/2) / (4 − α²)*, for small α about *πα* (symbols of energy 1, per symbol of timing error).

So 0.05 gives a quarter of the slope of 0.20 (0.157 against 0.624). The gain of the loop goes down with it, and a loop that was a little lively at 0.20 hardly settles at 0.05:

| Es/N0 | Damping at 0.20 | at 0.05 |
|---|---|---|
| 16.5 dB | 0.39 | 0.20 |
| 1.5 dB | 0.30 | 0.15 |
| -1.9 dB | | 0.12 |

The second fault was hidden. While searching, the receiver pulls its clock estimate gently back to zero, so that noise does not carry it off. The detector has to hold against that pull, and at 0.05 it no longer could: at 1.5 dB a clock error above 57 ppm was too much, at -1.9 dB one above 38 ppm.

The loop now has two speeds, switched by a signal that was already there (*frames found*):

| | Proportional part | Integral part | Pull to zero |
|---|---|---|---|
| Searching | error | error | 1/4096 per symbol |
| Locked | error / 4 | error / 8 | none |

Before, both had error / 4, the full error, and a pull of 1/1024 while searching. All of it is shifting and adding. The damping in lock is now between 0.35 and 0.55 at 0.05, and higher for the wider roll-offs.

Other detectors were looked at and not used. A filter that brings out the band edges before the Gardner detector gains nothing where it is needed, at low levels. Detectors that use decisions or known symbols need the carrier phase first, and pilots and headers together are only about 3 % of the time.

## Result

The exact model with LDPC and BCH decoder, signals from GNU Radio, three runs of 30 frames each, carrier off by 1 to 2.2 % of the symbol rate, clock by 0 and ±60 ppm, phase noise 0.0015 rad per √symbol. "As good as": the Es/N0 at which a perfect receiver would have soft bits of the same quality, mean of the three runs. "Right": frames decoded, of those that came out.

| Mode | Es/N0 | as good as, at 0.20 | at 0.10 | at 0.05 | right at 0.20 | at 0.10 | at 0.05 |
|---|---|---|---|---|---|---|---|
| QPSK 1/4, pilots | -1.9 dB | -2.01 dB | -2.01 dB | -2.04 dB | 81 of 85 | 81 of 85 | 81 of 85 |
| QPSK 9/20, pilots | 0.4 dB | 0.31 dB | 0.31 dB | 0.29 dB | 77 of 87 | 74 of 87 | 67 of 86 |
| QPSK 1/2, pilots | 1.5 dB | 1.41 dB | 1.42 dB | 1.39 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| QPSK 1/2 short, pilots | 1.6 dB | 1.53 dB | 1.53 dB | 1.51 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| 8PSK 25/36 | 7.5 dB | 7.46 dB | 7.46 dB | 7.44 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| 8PSK 3/4, pilots | 8.4 dB | 8.30 dB | 8.31 dB | 8.29 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| 16APSK 3/4, pilots | 10.8 dB | 10.71 dB | 10.71 dB | 10.70 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| 32APSK 3/4, pilots | 13.2 dB | 13.08 dB | 13.08 dB | 13.07 dB | 87 of 87 | 87 of 87 | 87 of 87 |
| 32APSK 3/4 short, pilots | 13.4 dB | 13.29 dB | 13.30 dB | 13.28 dB | 87 of 87 | 87 of 87 | 85 of 87 |
| 32APSK 9/10, pilots | 16.5 dB | 16.29 dB | 16.30 dB | 16.28 dB | 87 of 87 | 87 of 87 | 87 of 87 |

0.05 costs 0.01 to 0.03 dB against 0.20. The levels of QPSK 9/20 and short 32APSK 3/4 are right at the limit of these codes, where that is enough to lose a few more frames. The four lost frames of QPSK 1/4 all come from one start, in which the first estimate of the frequency was one turn off from pilot to pilot; the receiver before these changes loses the same four.

**Starts.** 300 random starts for each mode: at 0.05, 98 to 100 % of the starts of short 8PSK 5/6, 16APSK 4/5 and 32APSK 3/4 have the first possible frame right, and of 11,980 frames after that one was bad. A first version of the new loop, with *error / 2* in the proportional part while searching, looked fine in the table above. In this test it lost the first frame of short 32APSK 3/4 in one start out of five, because the loop went over to its slow setting before it had settled. Short frames leave it only 3,400 symbols. In 16APSK 3/4 and 4/5, one start in 300 gave no frame at all in this time, at the wider roll-offs too: a false header in the noise announced a long frame, and the receiver waited for the next one.

**The price.** Out of complete digital silence, samples that are exactly zero, the stronger correction loses a second frame in 8 % of the starts instead of 2 %, because the level control is then wide open. Noise from a real receiver does not do this.

The front end in VHDL gives the same symbols as the model in all 12 test cases at 0.05. With the same ten multipliers as before the filter takes 22 clocks per symbol instead of 15; with twenty it is 15 again. The input needs a little more than that. When the sender's clock is faster, or the loop pulls hard while searching, now and then a symbol takes one new sample instead of two, but nearly as many clocks. At exactly 22 nothing is left to catch up with, and samples get lost. The timing loop here can shorten a symbol by 3.2 % at the most, so the worst case is 22.7 clocks with 50 coefficients and 15.5 with 25. At 24 clocks per symbol the whole receiver in the simulation gives exactly the soft bits of the model.

On a USRP B210 the image for 0.05 decodes stored samples of this roll-off without an error: 5,673 packets in 21 files, among them 32APSK 9/10 at 17 dB, and the header readings are those of the model to the last digit.

Over the air, a few metres indoors, one strong pass at 425,000 symbols per second gave 147 of 151 frames, from QPSK 1/2 to 32APSK 9/10. The four that are missing are the first of each burst, which serve to find the signal ([numbers](../boards/b210/README.md#16apsk-and-32apsk-in-the-fpgas-own-decoder)).

## A fault in the test, too

The made-up test signals were supposed to start at a random moment within a symbol. The random number was in the wrong unit, so they only covered a quarter of a symbol, always the same one. All results on this page come from after that was corrected.

## Not known yet

- Over the air there was only that one strong pass at 0.05. How close to its limit the receiver works with real radios has not been measured, nor has 0.10 been tried.
- The sender matters as much: a transmit filter cut short has the same interference, and the receiver cannot take it away. The tests here use a pulse of 200 symbols.
- An amplifier near its limit widens the spectrum again. For 32APSK and roll-off 0.05 a simulation asks for about 6 to 7 dB below its saturated power.

[`filters/rate_filters.py`](filters/rate_filters.py) prints the loss, the self-interference and the rejection of a neighbour for any roll-off and length.
