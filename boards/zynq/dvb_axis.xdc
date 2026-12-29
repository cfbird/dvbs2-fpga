# Samples and receiver have clocks of their own.  Only Gray-coded positions cross, one bit at a time; the limit keeps the bits of one position close together:
# closer than one period of the clock they come from, 4 ns for the fastest radio clock (AD9361 with LVDS, 250 MHz) and 8 ns or more for the receiver's.
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/wgray_reg\[.*\]}]     -to [get_cells -hier -regexp {.*cdc/wgray_s1_reg\[.*\]}] 3.5
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/rgray_reg\[.*\]}]     -to [get_cells -hier -regexp {.*cdc/rgray_s1_reg\[.*\]}] 6.0
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/drop_gray_reg\[.*\]}] -to [get_cells -hier -regexp {.*drop_s1_reg\[.*\]}]      3.5
# if Vivado builds the memory from LUTs: written in one clock, read in the other, long after.  In a block RAM rd_q is part of the RAM, and there is no such path
set_false_path -quiet -from [get_cells -quiet -hier -regexp -filter {REF_NAME =~ RAM.*} {.*cdc/mem_reg.*}] -to [get_cells -quiet -hier -regexp {.*cdc/rd_q_reg\[.*\]}]
