#!/bin/bash
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Does Analog Devices' DMA bring our frames into memory, with their true lengths?   Needs Vivado's simulator.
#   source .../Vivado/2022.2/settings64.sh; bash boards/zynq/r2/sim_dma.sh .../hdl/library WORKDIR [QUEUED [+FAULT_DROP_TLAST ...]]
# QUEUED: transfers waiting in the DMA, 4 as in the driver.  With 8 and +STRESS_BDELAY300 (a slow memory, very short frames) lengths get mixed up.
# The +FAULT_... modes put a fault in on purpose; the test must then fail.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); L=$(realpath "$1"); mkdir -p "$2"; cd "$2"; n=${3:-4}; shift 2; [ $# -gt 0 ] && shift
xvlog -i "$L/axi_dmac" "$L"/common/{ad_mem,ad_mem_asym,up_axi}.v "$L"/util_cdc/{sync_bits,sync_event,sync_gray}.v "$L"/util_axis_fifo/{util_axis_fifo_address_generator,util_axis_fifo}.v \
  $(ls "$L"/axi_dmac/*.v) > xvlog.txt 2>&1 || { grep -m5 ERROR xvlog.txt; exit 1; }
xvlog -sv "$here/tb_axi_dmac.sv" > xvlog_tb.txt 2>&1 || { grep -m5 ERROR xvlog_tb.txt; exit 1; }
xelab tb_axi_dmac -generic_top "DMA_TARGET=$n" -s dma > xelab.txt 2>&1 || { grep -m5 ERROR xelab.txt; exit 1; }
a=(); for p in "$@"; do a+=(-testplusarg "${p#+}"); done
xsim dma -runall "${a[@]}" > sim.txt 2>&1; tail -n 25 sim.txt
grep -q "RESULT .*PASS" sim.txt        # the exit code says it too
