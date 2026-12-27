# SPDX-License-Identifier: CERN-OHL-W-2.0
"""DVB-S2/S2X LDPC codes as the decoder sees them: q layers of 360 checks, every connection = (bit group, shift)."""
import csv, glob, os, re
import numpy as np
T = os.path.dirname(os.path.abspath(__file__)) + "/../ext/dvb_fpga/misc/ldpc"      # get-ori.sh puts the tables there
def names(): return sorted(re.search(r"FECFRAME_(\w+)_C(\d+_\d+)\.csv", f).groups() for f in glob.glob(T + "/*.csv"))
class Code:
    def __init__(s, frame, rate):
        rows = [[int(v) for v in r if v.strip()] for r in csv.reader(open(f"{T}/ldpc_table_FECFRAME_{frame.upper()}_C{rate}.csv"))]
        s.name = f"{frame.lower()} {rate}"; s.n = 16200 if frame.upper() == "SHORT" else 64800; s.kg = len(rows); s.k = 360 * s.kg; s.r = s.n - s.k; s.q = s.r // 360; s.rows = rows
        # check c = (x + q m) mod r for bit m of the group: layer x mod q, inside the layer place m + x // q.  So check i of the layer sees bit (i - x // q) mod 360
        s.layers = [[] for _ in range(s.q)]
        for g, row in enumerate(rows):
            for x in row: s.layers[x % s.q].append((g, x // s.q))
        # parity bit c = q i + l is bit i of parity group l; check c sees parity bits c and c - 1 (the very first check has no c - 1)
        s.info = [list(l) for l in s.layers]
        for l in range(s.q): s.layers[l] += [(s.kg + l, 0), (s.kg + l - 1, 0) if l else (s.kg + s.q - 1, 1)]
        s.schedule(); s.wrap = [j for j, (g, sh) in enumerate(s.layers[0]) if g == s.kg + s.q - 1 and s.q > 1][0]         # place, in layer 0, of the connection its first check does not have
    def schedule(s):                                       # order inside each layer for the pipeline: a group never twice in a row, nor last in one layer and first in the next
        g = np.random.default_rng(5); prev = None
        for i, l in enumerate(s.layers):
            for n in range(100000):
                o = l if n == 0 else [l[k] for k in g.permutation(len(l))]; G = [a for a, _ in o]
                if all(a != b for a, b in zip(G, G[1:])) and G[0] != prev and (i < s.q - 1 or G[-1] != s.layers[0][0][0]): break
            else: raise ValueError(f"{s.name}: no order for layer {i}")
            s.layers[i] = o; prev = G[-1]
    def encode(s, u):                                      # u: frames x k bits; result in transmission order
        p = np.zeros((len(u), s.r), np.uint8); U = u.reshape(len(u), s.kg, 360)
        for l in range(s.q):
            for g, sh in s.info[l]: p[:, l::s.q] ^= np.roll(U[:, g], sh, 1)
        return np.concatenate([u, np.bitwise_xor.accumulate(p, 1)], 1)
    def group(s, x):                                       # transmission order -> frames x groups x 360
        a = x.reshape(len(x), -1); return np.concatenate([a[:, :s.k].reshape(len(x), s.kg, 360), a[:, s.k:].reshape(len(x), 360, s.q).transpose(0, 2, 1)], 1)
    def ungroup(s, G): return np.concatenate([G[:, :s.kg].reshape(len(G), -1), G[:, s.kg:].transpose(0, 2, 1).reshape(len(G), -1)], 1)
if __name__ == "__main__":
    print("code          groups layers  row weight  connections  layers with a repeated group  most repeats")
    for f, r in names():
        c = Code(f, r); w = [len(l) for l in c.layers]; mult = [max(np.unique([g for g, _ in l], return_counts=True)[1]) for l in c.layers]
        u = np.random.default_rng(1).integers(0, 2, (2, c.k), dtype=np.uint8); G = c.group(c.encode(u)); bad = 0
        for i, l in enumerate(c.layers):
            t = np.zeros((2, 360), np.uint8)
            for j, (g, sh) in enumerate(l):
                b = np.roll(G[:, g], sh, 1).copy()
                if i == 0 and j == c.wrap: b[:, 0] = 0
                t ^= b
            bad += int(t.sum())
        assert (c.ungroup(G) == c.encode(u)).all(); print(f"{c.name:14s} {c.kg:4d}   {c.q:4d}     {min(w):2d}..{max(w):2d}      {360 * sum(w):7d}          {sum(m > 1 for m in mult):4d} of {c.q:<4d}              {max(mult)}     {'' if not bad else f'{bad} CHECKS WRONG'}")
