#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""How wide is a DVB-S2(X) carrier for a given data rate, and what does the phase noise of the oscillators do to it?   narrow_carrier.py [MBIT/S=1.8432]"""
import sys; import numpy as np
R = float(sys.argv[1]) if len(sys.argv) > 1 else 64 * 25 * (134 + 10) * 8 / 1e6
# normal frames with pilots: bits per symbol, data bits of the frame (k_bch), ideal Es/N0 (EN 302 307-1 table 13, EN 302 307-2 table 20a)
M = {"QPSK 1/2": (2, 32208, 1.0), "8PSK 3/4": (3, 48408, 7.91), "16APSK 3/4": (4, 48408, 10.21), "32APSK 3/4": (5, 48408, 12.73), "32APSK 9/10": (5, 58192, 16.05), "64APSK 4/5": (6, 51648, 15.87), "64APSK 5/6": (6, 53840, 16.55)}
print(f"{R:.4f} Mbit/s, normal frames, pilots, 80 bits of header in each frame"); base = None; rate = {}
for n, (m, k, e) in M.items():
    d = 64800 // m; L = 90 + d + 36 * ((d // 90 - 1) // 16); s = R * L / (k - 80); rate[n] = s; c = e + 10 * np.log10(s); base = c if base is None else base
    print(f"  {n:12s} {s * 1000:7.0f} ksym/s   width {s * 1200:6.0f} kHz at 0.20, {s * 1050:6.0f} kHz at 0.05   ideal Es/N0 {e:5.2f} dB, signal power {c - base:+5.1f} dB against QPSK 1/2")
def left(f, s):          # how much of phase noise at f Hz is left when the phase between two pilot blocks (36 symbols every 1476) is a straight line: 1 = all
    u = (18.5 + np.arange(1440)) / 1476; w = 2 * np.pi * f * 1476 / s; W = np.sin(36 * np.pi * f / s) / (36 * np.sin(np.pi * f / s)); return np.mean(abs(np.exp(1j * w * u) - W * (1 + u * (np.exp(1j * w) - 1))) ** 2)
s = rate["64APSK 5/6"] * 1e6; print(f"\nPhase noise left at {s / 1000:.0f} ksym/s, a pilot block every {1476 / s * 1000:.2f} ms:  " + ", ".join(f"{f} Hz: {10 * np.log10(left(f, s)):+.1f} dB" for f in (20, 50, 100, 200, 260, 1000, 5000, 20000)))
print("Oscillator (dBc/Hz at 1, 10, 100 kHz; 15 dB more per decade below 1 kHz) -> degrees rms left in the symbols")
for name, L in (("poor PLL", (-60, -75, -85)), ("cheap PLL", (-65, -75, -90)), ("good PLL", (-70, -80, -95)), ("clean PLL", (-75, -85, -100)), ("locked to a good reference", (-80, -92, -108))):
    x = [1, 3, 4, 5, 6]; y = [L[0] + 30, *L, 2 * L[2] - L[1]]; o = []
    for sy in (s, 2e6):
        f = np.geomspace(10, sy / 2, 1500); P = 2 * 10 ** (np.interp(np.log10(f), x, y) / 10) * np.array([left(v, sy) for v in f]); o.append(np.degrees(np.sqrt(np.trapezoid(P, f) if hasattr(np, "trapezoid") else np.trapz(P, f))))
    print(f"  {name:28s} {'/'.join(map(str, L)):>12s}   {o[0]:5.2f} at {s / 1000:.0f} ksym/s, {o[1]:5.2f} at 2 Msym/s")
