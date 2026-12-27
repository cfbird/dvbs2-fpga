#!/bin/bash
# Size and speed of the receiver with the 17 short codes on the bladeRF x40's chip.   build.sh [LANES] [FIFO_AB]     QUARTUS=folder with quartus_map
set -e; cd "$(dirname "$0")"; mkdir -p build; F=$(sh ../../sim/files.sh short); cd build; Q=${QUARTUS:-$(dirname "$(command -v quartus_map)")}
echo 'create_clock -name clk -period 12.5 [get_ports clk]' > rx.sdc; echo 'PROJECT_REVISION = "rx"' > rx.qpf
{ echo 'set_global_assignment -name FAMILY "Cyclone IV E"
set_global_assignment -name DEVICE EP4CE40F23C8
set_global_assignment -name TOP_LEVEL_ENTITY dvb_rx_pins
set_global_assignment -name VHDL_INPUT_VERSION VHDL_1993
set_global_assignment -name SDC_FILE rx.sdc'; for f in $F "$(realpath ../../dvb_rx_pins.vhd)"; do echo "set_global_assignment -name VHDL_FILE $f"; done
  echo "set_parameter -name LANES ${1:-5}"; echo "set_parameter -name FIFO_AB ${2:-11}"; } > rx.qsf
rm -f rx.fit.summary rx.fit.rpt rx.sta.rpt; { "$Q/quartus_map" rx && "$Q/quartus_fit" rx && "$Q/quartus_sta" rx; } > log.txt
grep -E "Total logic elements|Embedded Multiplier" rx.fit.summary; grep -m1 M9Ks rx.fit.rpt; sed -n '/Slow 1200mV 85C Model Fmax Summary  /,/^$/p' rx.sta.rpt | grep MHz
