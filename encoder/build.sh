#!/bin/bash
# Compiles ext/dvb_fpga and the test bench with GHDL.   build.sh [work folder, default encoder/work/s2x; DVB_FPGA=folder picks another copy of the encoder]
set -e; cd "$(dirname "$0")/.."; W=${1:-$PWD/encoder/work/s2x}; mkdir -p "$W"; E=${DVB_FPGA:-ext/dvb_fpga}; F="--std=08 -frelaxed --workdir=$W -P$W"
ghdl -i --work=fpga_cores $F $E/third_party/fpga_cores/src/*.vhd
ghdl -i --work=str_format $F $E/third_party/hdl_string_format/src/str_format_pkg.vhd
ghdl -i --work=work $F $(find $E/rtl -name '*.vhd') $E/third_party/airhdl/*.vhd $E/third_party/bch_generated/*.vhd $E/build/vivado/dvbs2_encoder_wrapper.vhd encoder/tb_enc.vhd encoder/tb_switch.vhd encoder/tb_wrap.vhd encoder/tb_dummy.vhd encoder/tb_dummygen.vhd
for t in tb_enc tb_switch tb_wrap tb_dummy tb_dummygen; do ghdl -m --work=work $F $t 2>&1 | grep -iE -A2 "error" || true; done
