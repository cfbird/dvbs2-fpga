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
def modes():                                               # PLS code -> (frame, rate, bits per symbol, pilots)
    m = {}
    for i, r in enumerate(S2Q + S28):
        for short in (0, 1):
            for p in (0, 1):
                if not (short and r == "9_10"): m[(i + 1) << 2 | short << 1 | p] = ("short" if short else "normal", r, 2 if i < 11 else 3, p)
    X = [(132, "normal", 2, "13_45"), (134, "normal", 2, "9_20"), (136, "normal", 2, "11_20"), (142, "normal", 3, "23_36"), (144, "normal", 3, "25_36"), (146, "normal", 3, "13_18"), (216, "short", 2, "11_45"), (218, "short", 2, "4_15"), (220, "short", 2, "14_45"),
         (222, "short", 2, "7_15"), (224, "short", 2, "8_15"), (226, "short", 2, "32_45"), (228, "short", 3, "7_15"), (230, "short", 3, "8_15"), (232, "short", 3, "26_45"), (234, "short", 3, "32_45")]
    for c, f, b, r in X:
        for p in (0, 1): m[c + p] = (f, r, b, p)
    return m
def table():                                               # PLS code -> bits per symbol, data symbols, pilot blocks, length, code number
    names = [c.name.lower() for c in codes("all")]; t = {}
    for c, (f, r, b, p) in modes().items(): d = (64800 if f == "normal" else 16200) // b; np_ = (d // 90 - 1) // 16 if p else 0; t[c] = (b, d, np_, 90 + d + 36 * np_, names.index(f"{f} {r}"))
    for c in range(4): t[c] = (2, 3240, 0, 3330, -1)
    return t
def vhdl(b, T):
    N = [c.name for c in codes("all")]; S = [c.name for c in codes("short")]
    for which, names in (("all", N), ("short", S)):
        num = lambda v: names.index(N[v[4]]) if v[4] >= 0 and N[v[4]] in names else -1; row = lambda c: T.get(c, (2, 0, 0, 0, -1))
        rrc_rows = ",\n    ".join("(" + ", ".join(map(str, r)) + ")" for r in taps(b)); at = ", ".join(str(round(np.arctan(2. ** -i) / 2 / np.pi * 2 ** 18)) for i in range(16))
        md = ",\n    ".join(", ".join("({}, {}, {}, {}, {})".format(*row(c)[:4], num(row(c))) for c in range(i, i + 4)) for i in range(0, 256, 4))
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
  -- what a PLS code means: bits per symbol, data symbols, pilot blocks, symbols in all (0: no such mode), code number (-1: dummy frame or not in the decoder)
  type mode_t is record bps : integer range 0 to 3; data : integer range 0 to 32767; pilots : integer range 0 to 31; len : integer range 0 to 65535; code : integer range -1 to 63; end record;
  type modes_t is array (0 to 255) of mode_t;
  constant MODES : modes_t := (
    {md});
end package;
""")
if __name__ == "__main__":
    b = float(sys.argv[1]) if len(sys.argv) > 1 else .2; T = table(); out = [f"// written by gen_tables.py {b}", "#pragma once", "struct Mode { int pls, bps, data, pilots, len, code; };"]
    out.append(f"static const int RRC[{PH}][{TAPS}] = {{" + ",\n".join("{" + ", ".join(map(str, r)) + "}" for r in taps(b)) + "};")
    out.append("static const int NROT = 13, NVEC = 15; static const int ATAN[16] = {" + ", ".join(str(round(np.arctan(2. ** -i) / 2 / np.pi * 2 ** 18)) for i in range(16)) + "};      // 2^18 = one turn")
    out.append("static const Mode MODES[256] = {" + ",\n".join("{" + ", ".join(map(str, (c,) + T.get(c, (0, 0, 0, 0, -1)))) + "}" for c in range(256)) + "};"); open(H + "/tables.h", "w").write("\n".join(out) + "\n")
    vhdl(b, T)
