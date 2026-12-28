#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Looks at the finished layout for the fault described in docs/testing.md.   check_dsp.py b200.ncd     (needs ISE's xdl on the path; build.sh calls it)
ISE 14.7 can move a running sum into a multiplier block (DSP48A1).  The block then has to change its function while it runs, by its OPMODE inputs, and that is where the start value got lost.
In this receiver every multiplier block has one fixed function, so any OPMODE input that is not a constant is reported, a changing reset or enable of the register behind them too, and so is a block with its product register in use and nothing but zeros to multiply."""
import os, re, subprocess, sys, tempfile
D, C, net, cur = {}, {}, None, None
with tempfile.TemporaryDirectory() as d:
    subprocess.run(["xdl", "-ncd2xdl", os.path.abspath(sys.argv[1]), "x.xdl"], check=True, capture_output=True, cwd=d)
    for line in open(d + "/x.xdl", errors="replace"):
        s = line.strip(); q = s.split('"')
        if s.startswith('inst "'): cur = q[1] if q[3] == "DSP48A1" and "dvb_rx_b210" in q[1] else None; D.update({cur: {}} if cur else {})
        elif s.startswith('net "'): net, cur = {"gnd": 0, "vcc": 1}.get(q[2].strip(" ,;"), q[1]), None      # a constant is known by the kind of the net; its name can be anything
        elif s.strip(" ,;") in ("gnd", "vcc") and net is not None: net = int(s[0] == "v")      # the same on a line of its own
        elif s.startswith('inpin "') and q[1] in D: D[q[1]][q[2].strip(" ,")] = net
        if cur: C.setdefault(cur, {}).update(re.findall(r"\b([A-Z0-9_]+)::(\w+)", line))
bad = 0; short = lambda n: n.split("dvb_rx_b210/")[-1]
for n, p in sorted(D.items()):
    var = [k for k in sorted(p) if (k.startswith("OPMODE") or (k in ("RSTOPMODE", "CEOPMODE") and C[n].get("OPMODEREG") != "0")) and p[k] not in (0, 1)]; zero = [x for x in "AB" if C[n].get("MREG") == "1" and all(p.get(f"{x}{i}") == 0 for i in range(18))]
    if var or zero: bad += 1; print(f"{short(n)}: " + (f"function changes with {', '.join(var)} " if var else "") + (f"input {zero[0]} is always zero" if zero else ""))
print(f"{len(D)} multiplier blocks in the receiver, {bad} to look at"); sys.exit(bad > 0 or not D)
