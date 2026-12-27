#!/usr/bin/env python3
"""Writes the VHDL package with the code tables in the decoder's order.  gen_pkg.py short|normal|all OUT.vhd [RATE ..]"""
import sys
from codes import Code, names
from bch import Bch
def codes(which, rates=()): return [Code(f, r) for w in (["SHORT", "NORMAL"] if which == "all" else [which.upper()]) for f, r in sorted((n for n in names() if n[0] == w), key=lambda n: eval(n[1].replace("_", "/"))) if not rates or r in rates]
ORDER = {"3_5": 1, "25_36": 2, "13_18": 2, "7_15": 2, "8_15": 2, "26_45": 2}      # 8PSK: which third of the frame goes with the first, second, third bit of a symbol: 0 1 2, or 1: 2 1 0, or 2: 1 0 2
if __name__ == "__main__":
    C = codes(sys.argv[1], sys.argv[3:]); rom = []; d = []
    for c in C:
        d.append(f"({len(rom)}, {c.q}, {c.kg}, {ORDER.get(c.name.split()[1], 0)})")
        for i, l in enumerate(c.layers):
            for j, (g, sh) in enumerate(l): rom.append(((g * 360 + (360 - sh) % 360) * 2 + (i == 0 and j == c.wrap)) * 2 + (j == len(l) - 1))
    N = [c.name for c in C]
    BC = [Bch(*c.name.split(), c.k) for c in C]
    if len(d) == 1: d, N, BC = d * 2, N * 2, BC * 2
    nl = ",\n    "; row = lambda v, n=12: nl.join(", ".join(map(str, v[i:i + n])) for i in range(0, len(v), n))
    open(sys.argv[2], "w").write(f"""-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Written by gen_pkg.py from the LDPC tables of EN 302 307-1/-2; do not edit.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
package ldpc_dec_pkg is
  constant MAX_GROUPS : natural := {max(c.kg + c.q for c in C)};    -- groups of 360 bits
  constant MAX_LAYERS : natural := {max(c.q for c in C)};    -- layers of 360 checks
  constant MAX_EDGES  : natural := {max(sum(map(len, c.layers)) for c in C)};   -- connections (of 360) in one code
  constant MAX_DEGREE : natural := {max(len(l) for c in C for l in c.layers)};    -- connections of one check
  type code_t is record first, layers, info, order : natural; end record;    -- first entry in EDGE_ROM, layers, information groups, order of the bits in 8PSK symbols (0: 012, 1: 210, 2: 102)
  type codes_t is array (natural range <>) of code_t;
  constant CODES : codes_t(0 to {max(len(C) - 1, 1)}) := (
    {chr(10).join(("    " if i else "") + f"{i} => {v}" + ("," if i < len(d) - 1 else "") + f"  -- {n}" for i, (v, n) in enumerate(zip(d, N)))}
    );
  -- outer BCH code: field of 2**16 or 2**14, errors corrected, bytes before and after, alpha ** -(bits - 1)
  type bch_t is record long_field : boolean; t, bytes_n, bytes_k, beta : natural; end record;
  type bchs_t is array (natural range <>) of bch_t;
  constant BCH_CODES : bchs_t(0 to {max(len(C) - 1, 1)}) := (
    {nl.join(f"{i} => ({'true' if b.m == 16 else 'false'}, {b.t}, {b.n // 8}, {b.k // 8}, {b.beta})" for i, b in enumerate(BC))}
    );
  constant MAX_BCH_BYTES : natural := {max(b.n for b in BC) // 8};
  type ints_t is array (natural range <>) of natural;
  -- ((group * 360 + place of check 0 in the group) * 2 + "check 0 does not have this one") * 2 + "last of the layer"
  constant EDGE_ROM : ints_t(0 to {len(rom) - 1}) := (
    {row(rom)});
end package;
"""); print(len(C), "codes,", len(rom), "entries")
