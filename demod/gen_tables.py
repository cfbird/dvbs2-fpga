#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Numbers for the demodulator model (tables.h): matched filter, angles, and what each PLS code means.   gen_tables.py [roll-off, default 0.2]"""
import os, sys; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, H + "/../decoder"); from gen_pkg import codes
PH, TAPS = 32, 25
def rrc(t, b):
    t = np.asarray(t, float); h = np.empty(t.shape)
    for i, x in np.ndenumerate(t):
        if abs(x) < 1e-9: h[i] = 1 - b + 4 * b / np.pi
        elif abs(abs(4 * b * x) - 1) < 1e-9: h[i] = b / np.sqrt(2) * ((1 + 2 / np.pi) * np.sin(np.pi / 4 / b) + (1 - 2 / np.pi) * np.cos(np.pi / 4 / b))
        else: h[i] = (np.sin(np.pi * x * (1 - b)) + 4 * b * x * np.cos(np.pi * x * (1 + b))) / (np.pi * x * (1 - (4 * b * x) ** 2))
    return h
def taps(b): p, i = np.mgrid[0:PH, 0:TAPS]; h = rrc((i + p / PH - TAPS // 2 - .5 + .5) / 2, b); return np.rint(h * 2047 / h.max()).astype(int)
S2Q = "1_4 1_3 2_5 1_2 3_5 2_3 3_4 4_5 5_6 8_9 9_10".split(); S28 = "3_5 2_3 3_4 5_6 8_9 9_10".split()
S216 = [("2_3", 3.15), ("3_4", 2.85), ("4_5", 2.75), ("5_6", 2.70), ("8_9", 2.60), ("9_10", 2.57)]
S232 = [("3_4", 2.84, 5.27), ("4_5", 2.72, 4.87), ("5_6", 2.64, 4.64), ("8_9", 2.54, 4.33), ("9_10", 2.53, 4.30)]
SPEC32 = [
    (1, 1/4), (1, 5/12), (1, -1/4), (1, -5/12), (1, 3/4), (1, 7/12), (1, -3/4), (1, -7/12),
    (2, 1/8), (2, 3/8),  (2, -1/4), (2, -1/2),  (2, 3/4), (2, 1/2),  (2, -7/8), (2, -5/8),
    (1, 1/12),(0, 1/4),  (1, -1/12),(0, -1/4),  (1, 11/12),(0, 3/4), (1, -11/12),(0, -3/4),
    (2, 0.0), (2, 1/4),  (2, -1/8), (2, -3/8),  (2, 7/8), (2, 5/8),  (2, 1.0),  (2, -3/4),
]
def apsk16_table(gamma):
    r2 = 1.0; r1 = r2 / gamma; r0 = np.sqrt(4.0 / (r1 * r1 + 3.0 * r2 * r2)); r1 *= r0; r2 *= r0
    ang = [np.pi/4, -np.pi/4, 3*np.pi/4, -3*np.pi/4, np.pi/12, -np.pi/12, 11*np.pi/12, -11*np.pi/12,
           5*np.pi/12, -5*np.pi/12, 7*np.pi/12, -7*np.pi/12, np.pi/4, -np.pi/4, 3*np.pi/4, -3*np.pi/4]
    rings = [1] * 12 + [0] * 4; rad = (r1, r2)
    ehat = [int(round(r * r / (2.0 * np.sqrt(2.0)) * 512.0)) for r in (r1, r2, 0.0)]
    pairs = []
    for i in range(16):
        if (i & 2) == 0:
            j = i ^ 3; ri = rad[rings[i]]; rj = rad[rings[j]]
            si, sq = ri * np.cos(ang[i]), ri * np.sin(ang[i])
            assert abs(si + rj * np.cos(ang[j])) < 1e-12 and abs(sq + rj * np.sin(ang[j])) < 1e-12
            pairs.append((int(round(si / np.sqrt(2.0) * 512.0)), int(round(sq / np.sqrt(2.0) * 512.0)), rings[i], i, j))
    return ehat, pairs + [(0, 0, 0, 0, 0)] * 8
def apsk32_table(g1, g2):
    r3 = 1.0; r1 = r3 / g2; r2 = r1 * g1; r0 = np.sqrt(8.0 / (r1 * r1 + 3.0 * r2 * r2 + 4.0 * r3 * r3)); rad = (r1 * r0, r2 * r0, r3 * r0)
    ehat = [int(round(r * r / (2.0 * np.sqrt(2.0)) * 512.0)) for r in rad]
    pairs = []
    for i in range(32):
        if (i & 4) == 0:
            j = i ^ 6; ri, ai = SPEC32[i]; rj, aj = SPEC32[j]
            si, sq = rad[ri] * np.cos(ai * np.pi), rad[ri] * np.sin(ai * np.pi)
            assert abs(si + rad[rj] * np.cos(aj * np.pi)) < 1e-12 and abs(sq + rad[rj] * np.sin(aj * np.pi)) < 1e-12
            pairs.append((int(round(si / np.sqrt(2.0) * 512.0)), int(round(sq / np.sqrt(2.0) * 512.0)), ri, i, j))
    return ehat, pairs
def modes():                                               # PLS code -> (frame, rate, bits per symbol, pilots)
    m = {}
    for i, r in enumerate(S2Q + S28):
        for short in (0, 1):
            for p in (0, 1):
                if not (short and r == "9_10"): m[(i + 1) << 2 | short << 1 | p] = ("short" if short else "normal", r, 2 if i < 11 else 3, p)
    for i, (r, _) in enumerate(S216):
        for short in (0, 1):
            if not (short and r == "9_10"): m[(18 + i) << 2 | short << 1 | 1] = ("short" if short else "normal", r, 4, 1)
    for i, (r, _, _) in enumerate(S232):
        for short in (0, 1):
            if not (short and r == "9_10"): m[(24 + i) << 2 | short << 1 | 1] = ("short" if short else "normal", r, 5, 1)
    X = [(132, "normal", 2, "13_45"), (134, "normal", 2, "9_20"), (136, "normal", 2, "11_20"), (142, "normal", 3, "23_36"), (144, "normal", 3, "25_36"), (146, "normal", 3, "13_18"), (216, "short", 2, "11_45"), (218, "short", 2, "4_15"), (220, "short", 2, "14_45"),
         (222, "short", 2, "7_15"), (224, "short", 2, "8_15"), (226, "short", 2, "32_45"), (228, "short", 3, "7_15"), (230, "short", 3, "8_15"), (232, "short", 3, "26_45"), (234, "short", 3, "32_45")]
    for c, f, b, r in X:
        for p in (0, 1): m[c + p] = (f, r, b, p)
    return m
def table():                                               # PLS code -> bits per symbol, data symbols, pilot blocks, length, code number, ring set (-1: PSK)
    names = [c.name.lower() for c in codes("all")]; t = {}; r16 = {r: i for i, (r, _) in enumerate(S216)}; r32 = {r: 6 + i for i, (r, _, _) in enumerate(S232)}
    for c, (f, r, b, p) in modes().items(): d = (64800 if f == "normal" else 16200) // b; np_ = (d // 90 - 1) // 16 if p else 0; t[c] = (b, d, np_, 90 + d + 36 * np_, names.index(f"{f} {r}"), r16[r] if b == 4 else (r32[r] if b == 5 else -1))
    for c in range(4): t[c] = (2, 3240, 0, 3330, -1, -1)
    return t
def vhdl(b, T, apsk):
    N = [c.name for c in codes("all")]; S = [c.name for c in codes("short")]
    ae_rows = ",\n    ".join("(" + ", ".join(map(str, e)) + ")" for e, _ in apsk)
    ap_all = [p[:3] for e, ps in apsk[:6] for p in ps[:8]] + [p[:3] for e, ps in apsk[6:] for p in ps[:16]]
    ap_rows = ",\n    ".join(", ".join("({}, {}, {})".format(*p) for p in ap_all[i:i + 8]) for i in range(0, len(ap_all), 8))
    for which, names in (("all", N), ("short", S)):
        num = lambda v: names.index(N[v[4]]) if v[4] >= 0 and N[v[4]] in names else -1; row = lambda c: T[c] if c in T else (2, 0, 0, 0, -1, -1)
        rrc_rows = ",\n    ".join("(" + ", ".join(map(str, r)) + ")" for r in taps(b)); at = ", ".join(str(round(np.arctan(2. ** -i) / 2 / np.pi * 2 ** 18)) for i in range(16))
        md = ",\n    ".join(", ".join("({}, {}, {}, {}, {}, {})".format(*row(c)[:4], num(row(c)), row(c)[5]) for c in range(i, i + 4)) for i in range(0, 256, 4))
        open(H + "/rtl/dvb_demod_pkg" + ("" if which == "all" else "_" + which) + ".vhd", "w").write(f"""-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Written by gen_tables.py {b}; do not edit.  Matched filter for roll-off {b}, 32 steps between two samples, 2 samples per symbol; code numbers for ldpc_dec_pkg with {which} codes.
package dvb_demod_pkg is
  type ints_t is array (natural range <>) of integer;
  constant ATAN : ints_t(0 to 15) := ({at});      -- 2**18 = one turn
  constant TAPS : positive := {TAPS};
  type taps_t is array (0 to TAPS - 1) of integer range -2048 to 2047;
  type rrc_t is array (0 to {PH - 1}) of taps_t;
  constant RRC : rrc_t := (
    {rrc_rows});
  -- what a PLS code means: bits per symbol, data symbols, pilot blocks, symbols in all (0: no such mode), code number (-1: dummy frame or not in the decoder), APSK ring set (-1: PSK, 0..5: 16APSK, 6..10: 32APSK)
  type mode_t is record bps : integer range 0 to 5; data : integer range 0 to 32767; pilots : integer range 0 to 31; len : integer range 0 to 65535; code : integer range -1 to 63; ring : integer range -1 to 10; end record;
  type modes_t is array (0 to 255) of mode_t;
  constant MODES : modes_t := (
    {md});
  -- APSK ring energies (9-bit unsigned, round(|s|^2 / (2*sqrt(2)) * 512)) and antipodal pairs (0..47: 6x8 for 16APSK, 48..127: 5x16 for 32APSK; cx, cy 10-bit signed Q9)
  type apsk_e_row_t is array (0 to 2) of integer range 0 to 511;
  type apsk_e_t is array (0 to 10) of apsk_e_row_t;
  constant APSK_E : apsk_e_t := (
    {ae_rows});
  type apsk_p_t is record cx, cy : integer range -512 to 511; ring : integer range 0 to 2; end record;
  type apsk_ps_t is array (0 to 127) of apsk_p_t;
  constant APSK_P : apsk_ps_t := (
    {ap_rows});
end package;
""")
if __name__ == "__main__":
    b = float(sys.argv[1]) if len(sys.argv) > 1 else .2; T = table(); apsk = [apsk16_table(g) for _, g in S216] + [apsk32_table(g1, g2) for _, g1, g2 in S232]
    out = [f"// written by gen_tables.py {b}", "#pragma once", "struct Mode { int pls, bps, data, pilots, len, code, ring; };", "struct ApskPair { int cx, cy, ring, i0, i1; };"]
    out.append(f"static const int RRC[{PH}][{TAPS}] = {{" + ",\n".join("{" + ", ".join(map(str, r)) + "}" for r in taps(b)) + "};")
    out.append("static const int NROT = 13, NVEC = 15; static const int ATAN[16] = {" + ", ".join(str(round(np.arctan(2. ** -i) / 2 / np.pi * 2 ** 18)) for i in range(16)) + "};      // 2^18 = one turn")
    out.append("static const Mode MODES[256] = {" + ",\n".join("{" + ", ".join(map(str, (c,) + T.get(c, (0, 0, 0, 0, -1, -1)))) + "}" for c in range(256)) + "};")
    out.append(f"static const int APSK_E[{len(apsk)}][3] = {{" + ",\n".join("{" + ", ".join(map(str, e)) + "}" for e, _ in apsk) + "};      // round(|s|^2 / (2*sqrt(2)) * 512), 9-bit unsigned")
    out.append(f"static const ApskPair APSK_P[{len(apsk)}][16] = {{" + ",\n".join("{" + ", ".join("{" + ", ".join(map(str, p)) + "}" for p in ps) + "}" for _, ps in apsk) + "};      // cx,cy: 10-bit signed Q9 (s/sqrt(2)); antipodal pairs s[i1] = -s[i0]")
    open(H + "/tables.h", "w").write("\n".join(out) + "\n")
    vhdl(b, T, apsk)
