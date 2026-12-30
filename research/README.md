# Research notes

What was found out while building this receiver, with the numbers and the programs that made them. The notes are written so that they are of use without the rest of the repository: for another DVB-S2 receiver, or for planning a link.

| Note | In one sentence |
|---|---|
| [Steep edges: roll-off 0.05 and 0.10](steep-edges.md) | The filter is the smaller problem; the timing loop is what fails, and both can be put right without one more multiplier. |
| [LDPC decoding in small whole numbers](ldpc-whole-numbers.md) | One more bit in the totals removes lost frames far above the threshold, and the right input scale for each code is worth up to 0.3 dB. |
| [Many voices in a narrow carrier](narrow-carrier.md) | How little bandwidth 64 digital voice channels need, what 64APSK would add, and why the phase noise of the oscillators decides. |

[`error-rates/`](error-rates/) and [`filters/`](filters/) hold the programs and the raw results.

Everything here comes from calculation and simulation, unless a note says otherwise. Corrections are welcome.
