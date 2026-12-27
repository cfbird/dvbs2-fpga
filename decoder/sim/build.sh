#!/bin/bash
# Compiles the decoder and its test bench with GHDL.   build.sh [short|normal|all]   (which codes; result in decoder/work/)
set -e; cd "$(dirname "$0")/.."; K=${1:-short}; W=$PWD/work/$K; mkdir -p "$W"; python3 gen_pkg.py "$K" "$W/ldpc_dec_pkg.vhd"
for f in "$W/ldpc_dec_pkg.vhd" rtl/{ldpc_ram,ldpc_dec,bch_dec,bb_descr,fec_dec}.vhd sim/{tb_ldpc,tb_bch,tb_fec}.vhd; do ghdl -a --std=08 -O2 --workdir="$W" "$f"; done
