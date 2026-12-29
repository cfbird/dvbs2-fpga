#!/bin/bash
# Size and speed of the whole receiver on the USRP B210's chip.   build.sh [all|short] [LANES] [FIFO_AB] [APSK: true|false]     Needs ISE 14.7 with a licence for the XC6SLX150.
set -e; cd "$(dirname "$0")"; k=${1:-all}; b=build_$k; mkdir -p $b; F=$(sh ../../sim/files.sh $k); cd $b
{ for f in $F "$(realpath ../../dvb_rx_pins.vhd)"; do echo "vhdl work $f"; done; } > rx.prj; echo 'NET "clk" TNM_NET = clk; TIMESPEC TS_clk = PERIOD clk 12.5 ns;' > rx.ucf
echo "run -ifn rx.prj -ifmt mixed -ofn rx -ofmt NGC -p xc6slx150-3-fgg484 -top dvb_rx_pins -generics {LANES=${2:-5} FIFO_AB=${3:-13} APSK=${4:-false}} -opt_mode Speed -opt_level 1 -iobuf yes" > rx.xst
set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" > /dev/null; for l in ../local.sh ../../../../decoder/syn/ise/local.sh; do [ -f $l ] && source $l; done       # your own ISE settings, if any
{ xst -ifn rx.xst -ofn rx.syr && ngdbuild -uc rx.ucf rx.ngc rx.ngd && map -w -mt 2 -o rx_map.ncd rx.ngd rx.pcf && par -w -mt 4 rx_map.ncd rx.ncd rx.pcf && trce -v 3 rx.ncd rx.pcf -o rx.twr; } > log.txt 2>&1
grep -E "Number of (Slice Registers|Slice LUTs|RAMB16BWERs|RAMB8BWERs|DSP48A1s)" rx_map.mrp; grep -E "Timing errors|Minimum period:" rx.twr
