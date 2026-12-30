#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Table from fer.csv: Es/N0 where 1 frame in 100, 1,000 ... is lost (straight line between points on a logarithmic scale), and the standard's figure for normal frames."""
import collections, csv, os, sys; import numpy as np
F = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__)) + "/fer.csv"; D = collections.OrderedDict()
for r in csv.DictReader(open(F)): D.setdefault(r["case"], []).append((float(r["esn0_db"]), int(r["frames"]), int(r["lost"]), int(r["wrong_called_right"]), int(r["ldpc_failed"]), float(r["mean_passes"])))
# EN 302 307-1, table 13: ideal Es/N0 for one lost packet of 188 bytes in 10^7, normal frames (checked against the V1.3.1 text)
S = dict(zip("QPSK 1/4,QPSK 1/3,QPSK 2/5,QPSK 1/2,QPSK 3/5,QPSK 2/3,QPSK 3/4,QPSK 4/5,QPSK 5/6,QPSK 8/9,QPSK 9/10,8PSK 3/5,8PSK 2/3,8PSK 3/4,8PSK 5/6,8PSK 8/9,8PSK 9/10,16APSK 2/3,16APSK 3/4,16APSK 4/5,16APSK 5/6,16APSK 8/9,16APSK 9/10,32APSK 3/4,32APSK 4/5,32APSK 5/6,32APSK 8/9,32APSK 9/10".split(","),
    [-2.35, -1.24, -.30, 1.0, 2.23, 3.10, 4.03, 4.68, 5.18, 6.20, 6.42, 5.50, 6.62, 7.91, 9.35, 10.69, 10.98, 8.97, 10.21, 11.03, 11.61, 12.89, 13.13, 12.73, 13.64, 14.28, 15.69, 16.05]))
def at(v, q):      # only from points with at least 3 lost frames
    p = [(e, np.log10(l / n)) for e, n, l, *_ in sorted(v) if l >= 5]
    for (a, x), (b, y) in zip(p, p[1:]):
        if x >= np.log10(q) >= y and x > y: return f"{a + (x - np.log10(q)) / (x - y) * (b - a):6.2f}"
    return "     -"
print(f"{'':22s}{'1e-2':>7s}{'1e-3':>7s}{'1e-4':>7s}{'1e-5':>7s}{'1e-6':>7s}   standard     frames   wrong called right")
for k, v in sorted(D.items(), key=lambda a: (a[0].split()[2], ["QPSK", "8PSK", "16APSK", "32APSK"].index(a[0].split()[0]), eval(a[0].split()[1]))): print(f"{k:22s}" + "".join(" " + at(v, q) for q in (1e-2, 1e-3, 1e-4, 1e-5, 1e-6)) + f"   {S.get(k[:-7], '') if 'normal' in k else '':>8}  {sum(x[1] for x in v):9d}   {sum(x[3] for x in v)}")
