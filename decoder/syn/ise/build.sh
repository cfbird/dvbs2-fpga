#!/bin/bash
# Size and speed of the decoder alone on the USRP B210's chip.   build.sh [package, default ldpc_dec_pkg_all]   Needs ISE 14.7 with a licence for the XC6SLX150.
set -e; cd "$(dirname "$0")"; mkdir -p build; cd build; K=${1:-ldpc_dec_pkg_all}; set --
for f in $K ldpc_ram ldpc_dec; do echo "vhdl work ../../../rtl/$f.vhd"; done > ldpc.prj; echo 'NET "clk" TNM_NET = clk; TIMESPEC TS_clk = PERIOD clk 12.5 ns;' > ldpc.ucf
echo "run -ifn ldpc.prj -ifmt mixed -ofn ldpc -ofmt NGC -p xc6slx150-3-fgg484 -top ldpc_dec -opt_mode Speed -opt_level 1 -iobuf yes" > ldpc.xst
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" > /dev/null; [ -f ../local.sh ] && source ../local.sh       # your own ISE settings, if any
{ xst -ifn ldpc.xst -ofn ldpc.syr && ngdbuild -uc ldpc.ucf ldpc.ngc ldpc.ngd && map -w -mt 2 -o ldpc_map.ncd ldpc.ngd ldpc.pcf && par -w -mt 4 ldpc_map.ncd ldpc.ncd ldpc.pcf && trce -v 3 ldpc.ncd ldpc.pcf -o ldpc.twr; } > log.txt 2>&1
grep -E "Number of (Slice Registers|Slice LUTs|RAMB16BWERs|RAMB8BWERs)" ldpc_map.mrp; grep -E "Timing errors|Minimum period:" ldpc.twr
