# SPDX-License-Identifier: CERN-OHL-W-2.0
# Place and route of the receiver with its AXI wrapper alone, to see its size and speed on the chip.  No bitstream comes out of it.
#   cd boards/zynq; vivado -mode batch -source place.tcl -tclargs [PART] [CLOCK_NS] [P] [FIFO_AB] [SOFT_MODE] [PILOTS_ONLY]
#   default: xc7z020clg484-2 10.0 18 15 false false      Results in build/: zynq_size.txt, zynq_timing.txt, zynq_cdc.txt, zynq.dcp, and zynq_netlist.v, the finished circuit for a simulation
set part [expr {$argc > 0 ? [lindex $argv 0] : "xc7z020clg484-2"}]
set ns   [expr {$argc > 1 ? [lindex $argv 1] : 10.0}]
set p    [expr {$argc > 2 ? [lindex $argv 2] : 18}]
set ab   [expr {$argc > 3 ? [lindex $argv 3] : 15}]
set soft [expr {$argc > 4 ? [lindex $argv 4] : "false"}]
set po   [expr {$argc > 5 ? [lindex $argv 5] : "false"}]
set here [file dirname [file normalize [info script]]]
set root [file normalize $here/../..]
file mkdir $root/build
create_project -in_memory -part $part
foreach f [split [exec sh $root/demod/sim/files.sh all] "\n"] { read_vhdl $f }
read_vhdl $root/demod/rtl/dvb_demod.vhd
read_vhdl $here/dvb_axis.vhd
synth_design -top dvb_axis -part $part -mode out_of_context -generic "P=$p FIFO_AB=$ab SOFT_MODE=$soft PILOTS_ONLY=$po"
create_clock -name aclk -period $ns [get_ports aclk]
create_clock -name sclk -period 8.0 [get_ports s_axis_aclk]
read_xdc $here/dvb_axis.xdc
opt_design
place_design
phys_opt_design
route_design
report_utilization -hierarchical -hierarchical_depth 4 -file $root/build/zynq_size.txt
report_utilization -append -file $root/build/zynq_size.txt
report_timing_summary -max_paths 20 -file $root/build/zynq_timing.txt
report_cdc -details -file $root/build/zynq_cdc.txt
write_checkpoint -force $root/build/zynq.dcp
write_verilog -force -mode funcsim $root/build/zynq_netlist.v
set slack [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
puts "worst setup slack at $ns ns: $slack ns"
