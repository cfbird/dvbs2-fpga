# SPDX-License-Identifier: CERN-OHL-W-2.0
# Makes a block for Vivado's block designs out of dvb_axis: build/ip/dvb_axis
#   cd boards/zynq; vivado -mode batch -source package_ip.tcl        In your design: set_property ip_repo_paths .../build/ip [current_project]; update_ip_catalog
set here [file dirname [file normalize [info script]]]
set root [file normalize $here/../..]
set out  $root/build/ip/dvb_axis
file delete -force $out $root/build/ip_project
create_project ip_project $root/build/ip_project -part xc7z020clg484-2 -force
foreach f [split [exec sh $root/demod/sim/files.sh all] "\n"] { add_files -norecurse $f }
add_files -norecurse [list $root/demod/rtl/dvb_demod.vhd $here/dvb_axis.vhd]
add_files -fileset constrs_1 -norecurse $here/dvb_axis.xdc
set_property top dvb_axis [current_fileset]
update_compile_order -fileset sources_1
ipx::package_project -root_dir $out -vendor dvbs2-fpga -library user -taxonomy /UserIP -import_files -force
set c [ipx::current_core]
set_property name dvb_axis $c
set_property version 1.0 $c
set_property display_name "DVB-S2/S2X receiver" $c
set_property description "Samples in, baseband frames or soft bits out, with AXI4-Stream and AXI4-Lite" $c
set_property supported_families {zynq Production} $c
# every connection with its clock
foreach {clk rst buses} {aclk aresetn s_axi:m_axis  s_axis_aclk s_axis_aresetn s_axis} {
  set b [ipx::get_bus_interfaces $clk -of_objects $c]
  foreach {name value} [list ASSOCIATED_BUSIF $buses ASSOCIATED_RESET $rst] {
    if {[ipx::get_bus_parameters $name -of_objects $b] eq ""} { ipx::add_bus_parameter $name $b }
    set_property value $value [ipx::get_bus_parameters $name -of_objects $b]
  }
}
# the constraints name registers of this block only, and need its clocks
foreach f [ipx::get_files -of_objects [ipx::get_file_groups xilinx_anylanguagesynthesis -of_objects $c] *.xdc] { set_property processing_order LATE $f }
ipx::create_xgui_files $c
ipx::update_checksums $c
set bad [ipx::check_integrity -quiet $c]
ipx::save_core $c
puts "interfaces: [lsort [get_property NAME [ipx::get_bus_interfaces -of_objects $c]]]"
foreach clk {aclk s_axis_aclk} { puts "$clk: [get_property value [ipx::get_bus_parameters ASSOCIATED_BUSIF -of_objects [ipx::get_bus_interfaces $clk -of_objects $c]]]" }
puts "check passed: $bad"
close_project
