# The sample clock and aclk have nothing to do with each other.  Only Gray-coded positions cross, one bit at a time; the limit keeps the bits of one position close together.
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/wgray_reg\[.*\]}]     -to [get_cells -hier -regexp {.*cdc/wgray_s1_reg\[.*\]}] 8.0
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/rgray_reg\[.*\]}]     -to [get_cells -hier -regexp {.*cdc/rgray_s1_reg\[.*\]}] 8.0
set_max_delay -datapath_only -from [get_cells -hier -regexp {.*cdc/drop_gray_reg\[.*\]}] -to [get_cells -hier -regexp {.*drop_s1_reg\[.*\]}]      8.0
# the memory is written in one clock and read in the other, long after
set_false_path -from [get_clocks sclk] -through [get_pins -hier -regexp {.*cdc/mem_reg.*/(O|DO).*}] -to [get_clocks aclk]
