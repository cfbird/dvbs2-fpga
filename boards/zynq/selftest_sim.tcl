# SPDX-License-Identifier: CERN-OHL-W-2.0
# Simulates the design of selftest.tcl with stored samples:  vivado -mode batch -source selftest_sim.tcl -tclargs SAMPLES.hex WORDS.txt BYTES FRAMES
#   SAMPLES.hex: one 32-bit word a line, Q in the top half, I in the low half.  FRAMES: so many have to arrive, or it is a FAIL
set here [file dirname [file normalize [info script]]]
set root [file normalize $here/../..]
lassign $argv hex out bytes frames
open_project $root/build/selftest/selftest.xpr
if {[get_files -quiet tb_selftest.sv] eq ""} { add_files -fileset sim_1 -norecurse $here/tb_selftest.sv }
set_property top tb_selftest [get_filesets sim_1]
set_property -name xsim.simulate.runtime -value all -objects [get_filesets sim_1]
set_property -name xsim.elaborate.debug_level -value off -objects [get_filesets sim_1]
set_property -name xsim.simulate.xsim.more_options -value "-testplusarg HEX=[file normalize $hex] -testplusarg OUT=[file normalize $out] -testplusarg BYTES=$bytes -testplusarg FRAMES=$frames" -objects [get_filesets sim_1]
launch_simulation
close_sim
