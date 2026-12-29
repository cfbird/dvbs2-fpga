#!/bin/bash
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Is the circuit that Vivado made still our design?  Runs both with the same samples in Vivado's simulator and compares every output word and register.
#   source .../Vivado/2022.2/settings64.sh; bash boards/zynq/netlist.sh NETLIST.v SAMPLES.iq WORKDIR [soft]
#   SAMPLES.iq: 16 bit I and Q, about 2 samples per symbol.  Results in WORKDIR: rtl.txt, netlist.txt
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); net=$(realpath "$1"); iq=$(realpath "$2"); mkdir -p "$3"; cd "$3"; soft=${4:-}
run() {  # NAME: compile what is already analysed in library NAME, then run it
  xelab -timescale 1ns/1ps -mt 4 -L "$1" -L unisims_ver "$1.tb_netlist" "$1.glbl" -s "$1" > "$1.elab.log" 2>&1 || { grep -m5 ERROR "$1.elab.log"; exit 1; }
  xsim "$1" -testplusarg "IN=$iq" -testplusarg "OUT=$PWD/$1.txt" -runall -log "$1.sim.log" > /dev/null
}
one() {
  if [ "$1" = rtl ]; then
    sed "${soft:+s/SOFT_MODE : boolean  := false/SOFT_MODE : boolean  := true/}" "$here/dvb_axis.vhd" > dvb_axis.vhd
    xvhdl -2008 -work rtl $(sh "$root/demod/sim/files.sh" all) "$root/demod/rtl/dvb_demod.vhd" dvb_axis.vhd > rtl.log 2>&1 || { grep -m5 ERROR rtl.log; exit 1; }
  else xvlog -work netlist "$net" > netlist.log 2>&1 || { grep -m5 ERROR netlist.log; exit 1; }; fi
  xvlog -work "$1" "$here/tb_netlist.v" "$XILINX_VIVADO/data/verilog/src/glbl.v" >> "$1.log" 2>&1
  run "$1"
}
one rtl; one netlist
grep -h samples rtl.sim.log netlist.sim.log
wc -l < rtl.txt; grep -c end rtl.txt
cmp rtl.txt netlist.txt && echo "every word and register equal"
