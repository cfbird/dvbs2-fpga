# SPDX-License-Identifier: CERN-OHL-W-2.0
# A Zynq design that needs no radio: the processor's memory gives stored samples through a DMA to the receiver, and the frames go back into memory.
#   cd boards/zynq; vivado -mode batch -source package_ip.tcl; vivado -mode batch -source selftest.tcl [-tclargs PART]      Result: build/selftest.bit.bin and reports
# Only for the FPGA part of a running Linux.  The settings for the processor's memory in here are Vivado's defaults and fit no real board, so do not make a boot loader from it.
set part [expr {$argc > 0 ? [lindex $argv 0] : "xc7z020clg484-2"}]
set here [file dirname [file normalize [info script]]]
set root [file normalize $here/../..]
create_project selftest $root/build/selftest -part $part -force
set_property ip_repo_paths $root/build/ip [current_project]
update_ip_catalog
create_bd_design selftest
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 -config {make_external "FIXED_IO, DDR"} $ps
set_property -dict {CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 100 CONFIG.PCW_USE_M_AXI_GP0 1 CONFIG.PCW_USE_S_AXI_HP0 1 CONFIG.PCW_S_AXI_HP0_DATA_WIDTH 64 CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41J256M16 RE-125}} $ps
set rx  [create_bd_cell -type ip -vlnv dvbs2-fpga:user:dvb_axis rx]
set_property -dict {CONFIG.P 36 CONFIG.PILOTS_ONLY true} $rx
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma dma]
set_property -dict {CONFIG.c_include_sg 0 CONFIG.c_sg_length_width 26 CONFIG.c_m_axis_mm2s_tdata_width 32 CONFIG.c_s_axis_s2mm_tdata_width 32 CONFIG.c_m_axi_mm2s_data_width 32 CONFIG.c_m_axi_s2mm_data_width 32} $dma
# the 10 MHz are made here and not taken from the processor: whoever loads only the FPGA on a running board gets the clocks its boot loader has set
set wiz [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz wiz]
set_property -dict {CONFIG.PRIM_SOURCE No_buffer CONFIG.PRIM_IN_FREQ 100 CONFIG.CLKOUT1_REQUESTED_OUT_FREQ 10 CONFIG.USE_RESET false CONFIG.USE_LOCKED true} $wiz
connect_bd_net [get_bd_pins ps/FCLK_CLK0] [get_bd_pins wiz/clk_in1]
foreach n {0 1} clk {ps/FCLK_CLK0 wiz/clk_out1} { create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst$n; connect_bd_net [get_bd_pins $clk] [get_bd_pins rst$n/slowest_sync_clk]; connect_bd_net [get_bd_pins ps/FCLK_RESET0_N] [get_bd_pins rst$n/ext_reset_in] }
connect_bd_net [get_bd_pins wiz/locked] [get_bd_pins rst1/dcm_locked]
set ctl [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect ctl]; set_property -dict {CONFIG.NUM_SI 1 CONFIG.NUM_MI 2} $ctl
set mem [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect mem]; set_property -dict {CONFIG.NUM_SI 2 CONFIG.NUM_MI 1} $mem
set slow [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_clock_converter slow]
# left alone, Vivado sees that one clock is made from the other and takes a converter that needs their edges aligned; in simulation that one damaged samples
set_property -dict {CONFIG.IS_ACLK_ASYNC.VALUE_SRC USER CONFIG.IS_ACLK_ASYNC 1} $slow
# aclk 100 MHz for the receiver, 10 MHz for the samples, one a clock
connect_bd_net [get_bd_pins ps/FCLK_CLK0] [get_bd_pins {ps/M_AXI_GP0_ACLK ps/S_AXI_HP0_ACLK rx/aclk dma/s_axi_lite_aclk dma/m_axi_s2mm_aclk dma/m_axi_mm2s_aclk ctl/aclk mem/aclk slow/s_axis_aclk}]
connect_bd_net [get_bd_pins wiz/clk_out1] [get_bd_pins {rx/s_axis_aclk slow/m_axis_aclk}]
connect_bd_net [get_bd_pins rst0/peripheral_aresetn] [get_bd_pins {rx/aresetn dma/axi_resetn ctl/aresetn mem/aresetn slow/s_axis_aresetn}]
connect_bd_net [get_bd_pins rst1/peripheral_aresetn] [get_bd_pins {rx/s_axis_aresetn slow/m_axis_aresetn}]
connect_bd_intf_net [get_bd_intf_pins ps/M_AXI_GP0]     [get_bd_intf_pins ctl/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins ctl/M00_AXI]      [get_bd_intf_pins rx/s_axi]
connect_bd_intf_net [get_bd_intf_pins ctl/M01_AXI]      [get_bd_intf_pins dma/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins dma/M_AXIS_MM2S]  [get_bd_intf_pins slow/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins slow/M_AXIS]      [get_bd_intf_pins rx/s_axis]
connect_bd_intf_net [get_bd_intf_pins rx/m_axis]        [get_bd_intf_pins dma/S_AXIS_S2MM]
connect_bd_intf_net [get_bd_intf_pins dma/M_AXI_MM2S]   [get_bd_intf_pins mem/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins dma/M_AXI_S2MM]   [get_bd_intf_pins mem/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins mem/M00_AXI]      [get_bd_intf_pins ps/S_AXI_HP0]
assign_bd_address -offset 0x7C460000 -range 4K [get_bd_addr_segs rx/s_axi/reg0]
assign_bd_address -offset 0x7C450000 -range 64K [get_bd_addr_segs dma/S_AXI_LITE/Reg]
assign_bd_address
# the size of the memory is built into the way from the DMA: with less than 1 GB here the DMA would refuse the addresses of selftest_run.cpp
foreach seg [get_bd_addr_segs dma/Data_*/SEG_*] { puts "memory: $seg, [get_property OFFSET $seg], [get_property RANGE $seg]"; if {[get_property RANGE $seg] < 0x40000000} { puts "ERROR: the DMA reaches less than 1 GB"; exit 1 } }
validate_bd_design
save_bd_design
make_wrapper -files [get_files selftest.bd] -top -import
set_property top selftest_wrapper [current_fileset]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { puts "ERROR: the run did not finish"; exit 1 }
open_run impl_1
report_utilization    -file $root/build/selftest_size.txt
report_timing_summary -max_paths 10 -file $root/build/selftest_timing.txt
report_cdc -details   -file $root/build/selftest_cdc.txt
write_cfgmem -force -format bin -interface smapx32 -disablebitswap -loadbit "up 0x0 [glob $root/build/selftest/selftest.runs/impl_1/*.bit]" $root/build/selftest.bit.bin
puts "worst setup slack: [get_property SLACK [get_timing_paths -max_paths 1 -setup]] ns, worst hold slack: [get_property SLACK [get_timing_paths -max_paths 1 -hold]] ns"
