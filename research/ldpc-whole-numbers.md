# LDPC decoding in small whole numbers

The decoder here is a layered min-sum decoder with an offset of 1, a common choice for FPGAs: 6-bit soft bits, messages of a sign and 5 bits, up to 25 passes. The soft bits are calculated from the nearest points of the constellation (max-log). Two things in it had been chosen by habit, and both cost frames. They were found by counting lost frames by the million: `fer.cpp` runs the same whole numbers as the VHDL, 5,000 to 7,000 long frames a second on a desktop processor with six cores.

## Totals of 8 bits lose frames far above the threshold

For every bit the decoder keeps a total: the soft bit plus the messages of all checks the bit belongs to. Eight bits, cut off at ±127, is a common choice, and it was ours. The largest total is far higher: a bit in 13 checks can get to 31 + 13 × 30 = 421.

A layered decoder takes the old message of a check off the total and adds the new one. If the total had been cut off, taking the old message off does not give back what was there before. The error is small, but in some codes a few hundred to a few thousand bits then go wrong together, and more passes do not help.

Lost frames out of 1,000,000 short frames, each a little above the threshold:

| Mode, short frames | Es/N0 | ±127 (8 bits) | ±255 (9 bits) | ±1023 (11 bits) |
|---|---|---|---|---|
| QPSK 5/6 | 5.55 dB | 36 | 0 | 0 |
| 8PSK 5/6 | 9.75 dB | 34 | 1 | 1 |
| 32APSK 5/6 | 14.85 dB | 22 | 0 | 0 |
| 8PSK 3/5 | 5.95 dB | 42 | 5 | 5 |
| QPSK 3/5 | 2.65 dB | 40 | 1 | 1 |
| QPSK 2/3 | 3.40 dB | 9 | 1 | 1 |
| QPSK 3/4 | 4.30 dB | 9 | 1 | 1 |
| QPSK 7/15 | 0.95 dB | 8 | 8 | 8 |
| QPSK 8/15 | 1.80 dB | 0 | 0 | 0 |

With 8 bits a lost frame had about 700 to 3,000 wrong bits on average. With 9 bits, those that remain have a few dozen, which is the ordinary kind; short 7/15 is an exception. It is the DVB-S2 short codes in which one layer uses the same group of 360 bits several times that suffer. The codes with the largest totals of all, up to 751 in short 7/15, do not have such layers and do not mind at all. Long frames were not affected noticeably.

One more bit is therefore enough. Limiting the messages instead, so that nothing is ever cut off, was worse: many more frames stay undecided. In a decoder that stores each message in full there is another way out: store only the part of the change that really went into the total. That worked as well as wide totals even with 7 bits. The decoder here stores the messages of a check as two sizes and a place, so it cannot do that.

In many FPGAs the ninth bit costs nothing, because their memory blocks are 9 bits wide anyway. Look at how the memory is cut, though: on a Spartan-6, 3600 × 9 bits fit into two blocks only when divided into two halves of 2048.

## The input scale depends on the code

Before the decoder, a soft bit in units of the log-likelihood ratio is multiplied by a scale and rounded to 6 bits. With an offset of 1 step the scale also decides how strong the offset is: at 3 steps per unit it is a third of a unit. No single scale suits all codes. For all 68 modes, the Es/N0 at which one frame in 100 is lost was measured at ten scales. The best scale comes from a parabola through the best three, rounded to quarters. Some of the largest gains against 3 steps:

| Mode | Best scale | Gain | | Mode | Best scale | Gain |
|---|---|---|---|---|---|---|
| QPSK 8/15 short | 1.75 | 0.30 dB | | 8PSK 32/45 short | 1.75 | 0.13 dB |
| QPSK 7/15 short | 2 | 0.24 dB | | 8PSK 23/36 | 2 | 0.10 dB |
| QPSK 3/5 short | 1.75 | 0.18 dB | | 32APSK 4/5 | 2 | 0.08 dB |
| QPSK 1/4 | 4.5 | 0.18 dB | | QPSK 11/20 | 2.25 | 0.07 dB |
| QPSK 3/5 | 1.75 | 0.17 dB | | QPSK 1/3 | 4 | 0.06 dB |
| QPSK 1/4 short | 4.25 | 0.15 dB | | 8PSK 8/15 short | 2.5 | 0.06 dB |

Most other modes gain less than 0.03 dB. As a rule: low rates such as 1/4 want a small offset, so a large scale; codes whose thresholds are far from the ideal, such as 3/5, want a large offset. A scale that is 10 % off costs under 0.05 dB in every mode, most often under 0.01 dB. At 20 % it is under 0.02 dB in half of the modes and 0.09 dB at the most. That matters because the receiver has to estimate the noise itself. Where the best scale lies next to a steep edge, as in short QPSK 7/15, the table takes a value a little further away from it; its best one would have cost 0.19 dB when 20 % too small.

With only 10 passes the best scales are a little larger; the table for 25 passes is then up to 0.05 dB away from the best. Averaged over all modes it is still 0.01 dB better than 3 steps, with 25 passes 0.035 dB. Ten passes instead of 25 cost 0.1 to 1.1 dB, a third of a dB on average, most at the low code rates.

The table is `STEPS` in [`demod/gen_tables.py`](../demod/gen_tables.py). In the FPGA it is one multiplication at one place, where a run of symbols is handed to the soft-bit block. All ten results of every mode are in [`error-rates/scale-sweep.csv`](error-rates/scale-sweep.csv), those for 10 passes in [`scale-sweep-10-passes.csv`](error-rates/scale-sweep-10-passes.csv).

## Lost frames in all 68 modes

The model of the decoder with both changes, soft bits from ideal symbols with noise only, 25 passes, BCH decoder behind it. The numbers are the Es/N0 in dB at which one frame in 100, 1,000 and so on is lost, on a straight line between measured points of the logarithm, each with at least five lost frames. 91 million frames up to 2026-12-30; an empty field means not enough frames yet. "Standard" is the figure of EN 302 307-1, table 13, for one lost packet in 10 million, simulated with 50 decoding passes, so it belongs to a much lower error rate than the columns here and is only a guide. "Gain" is against the decoder before, with 8-bit totals and 3 steps for all modes (38 million frames). The first two columns are good to about 0.01 dB, the last two to 0.01 to 0.04 dB, because they rest on fewer lost frames. Where a field is empty, a curve that stops falling would not have shown yet.

| Mode, normal frames | 1 in 100 | 1 in 1,000 | 1 in 10,000 | 1 in 100,000 | Standard | Gain at 1 in 1,000 |
|---|---|---|---|---|---|---|
| QPSK 1/4 | -2.42 | -2.35 | -2.27 | -2.16 | -2.35 | +0.19 |
| QPSK 13/45 | -1.84 | -1.80 | -1.77 |  |  | +0.00 |
| QPSK 1/3 | -1.22 | -1.17 | -1.13 |  | -1.24 | +0.07 |
| QPSK 2/5 | -0.30 | -0.26 |  |  | -0.3 | +0.01 |
| QPSK 9/20 | 0.35 | 0.38 |  |  |  | +0.04 |
| QPSK 1/2 | 1.02 | 1.05 | 1.08 |  | 1.0 | +0.02 |
| QPSK 11/20 | 1.55 | 1.58 |  |  |  |  |
| QPSK 3/5 | 2.28 | 2.32 | 2.35 |  | 2.23 | +0.18 |
| QPSK 2/3 | 3.05 | 3.09 |  |  | 3.1 | +0.00 |
| QPSK 3/4 | 4.01 | 4.05 |  |  | 4.03 | +0.00 |
| QPSK 4/5 | 4.64 | 4.67 |  |  | 4.68 | +0.01 |
| QPSK 5/6 | 5.13 | 5.17 | 5.20 |  | 5.18 | +0.00 |
| QPSK 8/9 | 6.16 | 6.20 | 6.23 |  | 6.2 | +0.00 |
| QPSK 9/10 | 6.37 | 6.41 | 6.44 |  | 6.42 | +0.00 |
| 8PSK 3/5 | 5.58 | 5.62 |  |  | 5.5 | +0.03 |
| 8PSK 23/36 | 6.23 | 6.27 |  |  |  | +0.11 |
| 8PSK 2/3 | 6.56 | 6.60 | 6.63 |  | 6.62 |  |
| 8PSK 25/36 | 7.06 | 7.10 | 7.13 |  |  | +0.03 |
| 8PSK 13/18 | 7.52 | 7.55 | 7.58 |  |  | +0.02 |
| 8PSK 3/4 | 7.89 | 7.92 |  |  | 7.91 |  |
| 8PSK 5/6 | 9.30 | 9.34 | 9.37 | 9.39 | 9.35 | +0.04 |
| 8PSK 8/9 | 10.61 | 10.65 | 10.68 |  | 10.69 |  |
| 8PSK 9/10 | 10.87 | 10.92 |  |  | 10.98 | +0.01 |
| 16APSK 2/3 | 8.95 | 8.99 | 9.02 |  | 8.97 | +0.00 |
| 16APSK 3/4 | 10.20 | 10.24 | 10.27 | 10.29 | 10.21 | +0.01 |
| 16APSK 4/5 | 11.00 | 11.04 |  |  | 11.03 |  |
| 16APSK 5/6 | 11.56 | 11.59 | 11.62 | 11.65 | 11.61 |  |
| 16APSK 8/9 | 12.80 | 12.85 | 12.88 |  | 12.89 | +0.01 |
| 16APSK 9/10 | 13.03 | 13.08 | 13.11 | 13.14 | 13.13 | +0.01 |
| 32APSK 3/4 | 12.77 | 12.81 | 12.84 |  | 12.73 | +0.04 |
| 32APSK 4/5 | 13.65 | 13.69 | 13.73 |  | 13.64 | +0.08 |
| 32APSK 5/6 | 14.22 | 14.26 | 14.29 |  | 14.28 | +0.06 |
| 32APSK 8/9 | 15.54 | 15.58 | 15.63 |  | 15.69 | +0.01 |
| 32APSK 9/10 | 15.82 | 15.87 |  |  | 16.05 | +0.02 |

| Mode, short frames | 1 in 100 | 1 in 1,000 | 1 in 10,000 | 1 in 100,000 | Gain at 1 in 1,000 |
|---|---|---|---|---|---|
| QPSK 11/45 | -2.60 | -2.51 |  |  | +0.07 |
| QPSK 1/4 | -3.44 | -3.34 |  |  | +0.15 |
| QPSK 4/15 | -2.18 | -2.08 |  |  | +0.00 |
| QPSK 14/45 | -1.47 | -1.39 |  |  | +0.00 |
| QPSK 1/3 | -1.16 | -1.08 | -1.02 |  | +0.02 |
| QPSK 2/5 | -0.21 | -0.14 |  |  | +0.02 |
| QPSK 7/15 | 0.71 | 0.79 |  |  | +0.27 |
| QPSK 1/2 | 0.52 | 0.60 |  |  | +0.00 |
| QPSK 8/15 | 1.54 | 1.62 |  |  | +0.33 |
| QPSK 3/5 | 2.39 | 2.46 |  |  | +0.20 |
| QPSK 2/3 | 3.16 | 3.23 | 3.29 |  | +0.00 |
| QPSK 32/45 | 3.55 | 3.62 |  |  | +0.01 |
| QPSK 3/4 | 4.09 | 4.17 |  |  | +0.00 |
| QPSK 4/5 | 4.68 | 4.75 |  |  | +0.00 |
| QPSK 5/6 | 5.23 | 5.30 | 5.36 |  | +0.02 |
| QPSK 8/9 | 6.27 | 6.35 | 6.42 |  | +0.01 |
| 8PSK 7/15 | 3.75 | 3.83 | 3.89 |  | +0.01 |
| 8PSK 8/15 | 4.72 | 4.79 |  |  | +0.08 |
| 8PSK 26/45 | 5.37 | 5.45 |  |  | +0.00 |
| 8PSK 3/5 | 5.69 | 5.76 |  |  | +0.04 |
| 8PSK 2/3 | 6.68 | 6.75 |  |  | +0.00 |
| 8PSK 32/45 | 7.48 | 7.55 |  |  | +0.14 |
| 8PSK 3/4 | 7.97 | 8.06 |  |  | +0.00 |
| 8PSK 5/6 | 9.44 | 9.53 | 9.59 |  | +0.03 |
| 8PSK 8/9 | 10.74 | 10.82 | 10.89 |  | +0.01 |
| 16APSK 2/3 | 9.06 | 9.14 |  |  | +0.00 |
| 16APSK 3/4 | 10.29 | 10.38 |  |  | +0.00 |
| 16APSK 4/5 | 11.04 | 11.12 | 11.19 |  | +0.00 |
| 16APSK 5/6 | 11.69 | 11.77 |  |  | +0.01 |
| 16APSK 8/9 | 12.94 | 13.02 | 13.09 |  | +0.01 |
| 32APSK 3/4 | 12.94 | 13.04 |  |  | +0.00 |
| 32APSK 4/5 | 13.76 | 13.86 |  |  | +0.00 |
| 32APSK 5/6 | 14.40 | 14.49 |  |  | +0.03 |
| 32APSK 8/9 | 15.68 | 15.77 | 15.85 |  | +0.01 |

No frame of the new decoder came out wrong and marked as right. With the old one it happened once, at a level where nearly every frame is lost; that is a rare accident of the BCH code and says nothing about the change.

**Low code rates run out of passes.** The curve of long QPSK 1/4 is flatter than the others. Its lost frames have only about 15 wrong bits left, and the BCH code of this rate repairs 12. The good frames take 24 of the 25 passes on average, too. With up to 50 passes and the same scale the curve is steeper and further left:

| QPSK 1/4, long frames | 1 in 100 | 1 in 1,000 | 1 in 10,000 | 1 in 100,000 |
|---|---|---|---|---|
| 25 passes | -2.42 dB | -2.35 dB | -2.27 dB | -2.16 dB |
| 50 passes | -2.78 dB | -2.73 dB | -2.68 dB | |

That is 0.36 to 0.41 dB. At -2.60 dB one frame in a million was lost with 50 passes, and 456 of 1,000 with 25. The long codes 13/45 and 1/3 and the short 1/4 also need 24 passes on average at 1 frame in 1,000, so they should gain as well; that has not been measured. The receiver here stops at 25 at present, although at low symbol rates there would be time for more.

The counts are in [`error-rates/fer.csv`](error-rates/fer.csv) and [`error-rates/fer-old-decoder.csv`](error-rates/fer-old-decoder.csv).
