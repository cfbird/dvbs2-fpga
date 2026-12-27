#!/bin/bash
# Size and speed of the decoder alone on the bladeRF x40's chip (17 short codes).   QUARTUS=folder with quartus_map
set -e; cd "$(dirname "$0")"; mkdir -p build; cd build; Q=${QUARTUS:-$(dirname "$(command -v quartus_map)")}
echo 'create_clock -name clk -period 12.5 [get_ports clk]' > ldpc.sdc; echo 'PROJECT_REVISION = "ldpc"' > ldpc.qpf
cat > ldpc.qsf <<'Q'
set_global_assignment -name FAMILY "Cyclone IV E"
set_global_assignment -name DEVICE EP4CE40F23C8
set_global_assignment -name TOP_LEVEL_ENTITY ldpc_dec
set_global_assignment -name VHDL_INPUT_VERSION VHDL_1993
set_global_assignment -name VHDL_FILE ../../../rtl/ldpc_dec_pkg.vhd
set_global_assignment -name VHDL_FILE ../../../rtl/ldpc_ram.vhd
set_global_assignment -name VHDL_FILE ../../../rtl/ldpc_dec.vhd
set_global_assignment -name SDC_FILE ldpc.sdc
set_instance_assignment -name VIRTUAL_PIN ON -to *
set_instance_assignment -name VIRTUAL_PIN OFF -to clk
Q
{ "$Q/quartus_map" ldpc && "$Q/quartus_fit" ldpc && "$Q/quartus_sta" ldpc; } > log.txt
grep "Total logic elements" ldpc.fit.summary; grep -m1 M9Ks ldpc.fit.rpt; sed -n '/Slow 1200mV 85C Model Fmax Summary  /,/^$/p' ldpc.sta.rpt | grep MHz
