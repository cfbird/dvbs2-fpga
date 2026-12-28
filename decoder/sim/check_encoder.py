#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""The model's code words against GNU Radio's DVB encoder, every code of the tables (so the decoder is tested on real DVB-S2/S2X frames)."""
import os, sys; import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/..")
from codes import Code, names; from gnuradio import gr, blocks, dtv as D
bad = n = 0
for f, r in names():
    fs = D.FECFRAME_SHORT if f == "SHORT" else D.FECFRAME_NORMAL; c = Code(f, r); cr = getattr(D, "C" + r); S = D.STANDARD_DVBS2; ts = b"".join(b"\x47" + np.random.default_rng(i).integers(0, 256, 187, dtype=np.uint8).tobytes() for i in range(120))
    q8 = r in ("23_36", "25_36", "13_18", "26_45"); con = D.MOD_8PSK if q8 else D.MOD_QPSK
    tb = gr.top_block(); k = blocks.vector_sink_b(); tb.connect(blocks.vector_source_b(list(ts), False), D.dvb_bbheader_bb(S, fs, cr, D.RO_0_20, D.INPUTMODE_NORMAL, D.INBAND_OFF, 168, 4000000), D.dvb_bbscrambler_bb(S, fs, cr), D.dvb_bch_bb(S, fs, cr), D.dvb_ldpc_bb(S, fs, cr, con), k); tb.run()
    y = np.array(k.data(), np.uint8); y = y[:len(y) // c.n * c.n].reshape(-1, c.n); same = len(y) > 0 and (c.encode(y[:, :c.k]) == y).all(); bad += not same; n += len(y); print(f"{c.name:14s} {len(y):3d} frames {'equal' if same else 'DIFFERENT'}")
print(n, "frames,", bad, "codes different"); sys.exit(bad != 0)
