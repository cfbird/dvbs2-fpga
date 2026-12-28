#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Writes the code tables for the decoder in software (soft_fec.hpp), in the same order of codes as gen_pkg.py.  gen_soft.py soft_tables.h"""
import sys
from bch import Bch
from gen_pkg import ORDER, codes
C = codes("all"); rom = []; d = []
for c in C:
    b = Bch(*c.name.split(), c.k); g = b.gen(); d.append(f'{{ "{c.name}", {c.n}, {c.kg}, {c.q}, {ORDER.get(c.name.split()[1], 0)}, {b.k}, {b.t}, {b.m}, {len(rom)}, {c.wrap} }}')
    for l in c.layers: rom += [((g_ * 360 + sh) << 1) | (j == len(l) - 1) for j, (g_, sh) in enumerate(l)]
nl = ",\n    "
open(sys.argv[1], "w").write(f"""// SPDX-License-Identifier: CERN-OHL-W-2.0
// Written by gen_soft.py from the LDPC tables of EN 302 307-1/-2; do not edit.
#pragma once
#include <cstdint>
struct SoftCode {{ const char* name; int n, info, layers, order, bch_k, t, m, first, wrap; }};      // bits, groups of 360 information bits, layers of 360 checks, order of the bits in 8PSK symbols, bits before the BCH code, errors it corrects, its field, first entry in SOFT_EDGES, place in layer 0 of the connection that check 0 does not have
static const SoftCode SOFT_CODES[{len(C)}] = {{
    {nl.join(d)}
}};
static const uint32_t SOFT_EDGES[{len(rom)}] = {{      // (group * 360 + shift) * 2 + "last of the layer"
    {nl.join(", ".join(map(str, rom[i:i + 16])) for i in range(0, len(rom), 16))}
}};
""")
