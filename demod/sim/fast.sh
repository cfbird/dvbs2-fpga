#!/bin/sh
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Turns a design into a C++ program (GHDL --synth -> Yosys CXXRTL), much faster than GHDL alone, and proof that it can be synthesised.
# fast.sh TOP DRIVER.cpp OUT_PROGRAM "ghdl generics" FILE.vhd ..        YOSYS: the yosys program (or yowasp-yosys)
set -e; top=$1; drv=$(realpath "$2"); out=$(realpath -m "$3"); gen=$4; shift 4; w=$out.d; mkdir -p "$w"; Y=${YOSYS:-$(command -v yosys || command -v yowasp-yosys)}
if [ -x "$out" ]; then new=0; for f in "$drv" "$@"; do [ "$f" -nt "$out" ] && new=1; done; [ $new = 0 ] && exit 0; fi       # nothing changed
ghdl -a --std=${STD:-93} --workdir="$w" "$@"
ghdl --synth --std=${STD:-93} --workdir="$w" --out=verilog $gen $top 2> "$w/synth.log" | sed 's/\(= \$signed([A-Za-z0-9_]*)\) >> /\1 >>> /' > "$w/top.v"      # GHDL 4.1 writes the signed right shift as an unsigned one
grep -q "signed([A-Za-z0-9_]*) >> " "$w/top.v" && { echo "a signed shift was not corrected"; exit 1; }
cd "$w"; cat > run.ys <<E
read_verilog top.v
hierarchy -top $top
write_cxxrtl -g0 top.cc
E
$Y -q run.ys; inc=$($Y-config --datdir 2>/dev/null || true); [ -d "$inc/include/backends/cxxrtl/runtime" ] || inc=$(ls -d "$(dirname "$Y")"/../lib/python*/site-packages/yowasp_yosys/share 2>/dev/null | head -1); [ -d "$inc/include/backends/cxxrtl/runtime" ] || inc=$(dirname "$(find / -path /proc -prune -o -path '*backends/cxxrtl/runtime/cxxrtl/cxxrtl.h' -print 2>/dev/null | head -1)")/../../../../..
${CXX:-g++} -std=c++17 ${OPT:--O3} -march=native -w -I"$w" -I"$inc/include/backends/cxxrtl/runtime" -o "$out" "$drv"
