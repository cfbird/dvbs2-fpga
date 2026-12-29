# SPDX-License-Identifier: CERN-OHL-W-2.0
# Adds the DVB-S2 receiver to the PlutoSky R2's own design (Analog Devices' block design for the Pluto): receive channel 1 goes to it as well, and its frames
# go into memory through a DMA of their own.  Nothing of the existing design is changed.
# To use it: package_ip.tcl first, then  source .../r2/dvb_receiver.tcl  as the last line of projects/pluto/system_bd.tcl.
#
#   rx_fir_decimator --+--> cpack -> axi_ad9361_adc_dma            as before
#                      +--> dvb_rx -> dvb_dma -> HP0 -> memory     new
#
# Addresses 0x7C450000 (DMA) and 0x7C460000 (receiver), interrupt ps-14: the same as in ../linux/dvb_dma-overlay.dts
set dvb_ip [file normalize [file join [file dirname [file normalize [info script]]] ../../../build/ip]]
if {![file exists $dvb_ip/dvb_axis/component.xml]} { error "no receiver block in $dvb_ip: run boards/zynq/package_ip.tcl first" }
set_property ip_repo_paths [concat [get_property ip_repo_paths [current_project]] $dvb_ip] [current_project]
update_ip_catalog

ad_ip_instance dvb_axis dvb_rx [list P 36 FIFO_AB 15 PILOTS_ONLY true]

# samples: I in the low half.  They are the 12 bits of the converter with their sign in 16 bits; the receiver's level control reaches far below that.
# They come whether or not a program has opened the radio: its channel enables act only on the way through cpack.
ad_ip_instance xlconcat dvb_iq [list NUM_PORTS 2 IN0_WIDTH 16 IN1_WIDTH 16]
ad_connect rx_fir_decimator/data_out_0 dvb_iq/In0
ad_connect rx_fir_decimator/data_out_1 dvb_iq/In1
ad_connect dvb_iq/dout dvb_rx/s_axis_tdata
ad_connect rx_fir_decimator/valid_out_0 dvb_rx/s_axis_tvalid
ad_ip_instance util_vector_logic dvb_sample_resetn [list C_OPERATION {not} C_SIZE 1]
ad_connect axi_ad9361/rst dvb_sample_resetn/Op1
ad_connect axi_ad9361/l_clk dvb_rx/s_axis_aclk
ad_connect dvb_sample_resetn/Res dvb_rx/s_axis_aresetn
ad_connect sys_cpu_clk dvb_rx/aclk
ad_connect sys_cpu_resetn dvb_rx/aresetn

# frames: every frame ends with TLAST, which ends the DMA's transfer
ad_ip_instance axi_dmac dvb_dma [list DMA_TYPE_SRC 1 DMA_TYPE_DEST 0 DMA_DATA_WIDTH_SRC 32 DMA_DATA_WIDTH_DEST 64 CYCLIC 0 SYNC_TRANSFER_START 0 DMA_2D_TRANSFER 0 AXI_SLICE_SRC 0 AXI_SLICE_DEST 0]
ad_connect dvb_rx/m_axis dvb_dma/s_axis
ad_connect sys_cpu_clk dvb_dma/s_axis_aclk
ad_connect sys_cpu_clk dvb_dma/m_dest_axi_aclk
ad_connect sys_cpu_resetn dvb_dma/m_dest_axi_aresetn
ad_ip_parameter sys_ps7 CONFIG.PCW_USE_S_AXI_HP0 {1}
ad_connect sys_cpu_clk sys_ps7/S_AXI_HP0_ACLK
ad_connect dvb_dma/m_dest_axi sys_ps7/S_AXI_HP0

ad_cpu_interconnect 0x7C450000 dvb_dma
ad_cpu_interconnect 0x7C460000 dvb_rx
ad_cpu_interrupt ps-14 mb-14 dvb_dma/irq

# all of the memory the processor has: Linux may put the buffers anywhere in it
assign_bd_address -target_address_space [get_bd_addr_spaces dvb_dma/m_dest_axi] [get_bd_addr_segs sys_ps7/S_AXI_HP0/HP0_DDR_LOWOCM]
foreach seg [get_bd_addr_segs dvb_dma/m_dest_axi/SEG_*] { puts "dvb_dma reaches [get_property RANGE $seg] from [get_property OFFSET $seg]" }
