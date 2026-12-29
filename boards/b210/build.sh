#!/bin/bash
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Build the B210 image with the DVB-S2 receiver on channel A (channel B does nothing in it).  build.sh [folder with the UHD 4.9.0.1 sources]     Result: build/usrp_b210_dvbs2.bin
# SOFT=1 build.sh ..: the version that sends soft bits to the computer, which then does the error correction (dvb_soft_b210.vhd).     Result: build/usrp_b210_dvbs2_soft.bin
# APSK=1 build.sh ..: the decoder in the FPGA takes 16APSK and 32APSK too (larger, and little room is left; FIFO_AB=13 instead of the 14 it then has saves block RAM).     Result: build/usrp_b210_dvbs2_apsk.bin
# Nothing is flashed: UHD loads the image over USB when given fpga=<file>; unplugging the radio clears it.
set -e; P=$(realpath "$(dirname "$0")/../.."); mkdir -p "$P/build"; T=$(realpath "${1:-$HOME/uhd_b210_dvb}"); D=$T/fpga/usrp3/top/b200; set --
git -C "$T" checkout -q -- fpga; git -C "$T" apply "$P/boards/b210/uhd-v4.9.0.1.patch"
rm -rf "$D/dvbs2" "$D/build" "$D/build-B210"; mkdir -p "$D/dvbs2"      # never reuse an earlier result
K=all; W=dvb_rx_b210; N=usrp_b210_dvbs2; SD=3; [ "$SOFT" = 1 ] && { K=soft; W=dvb_soft_b210; N=usrp_b210_dvbs2_soft; SD=7; }; [ "$APSK" = 1 ] && [ "$SOFT" = 1 ] && { echo "SOFT=1 has 16APSK and 32APSK anyway: use only one of the two"; exit 1; }; [ "$APSK" = 1 ] && { N=usrp_b210_dvbs2_apsk; SD=7; }
for f in $(sh "$P/demod/sim/files.sh" $K) "$P/boards/b210/$W.vhd"; do cp "$f" "$D/dvbs2/"; done
[ $N = usrp_b210_dvbs2_apsk ] && sed -i "s/APSK : boolean := false; FIFO_AB : positive := 13/APSK : boolean := true; FIFO_AB : positive := ${FIFO_AB:-14}/" "$D/dvbs2/dvb_rx_b210.vhd"
sed -i 's|^\$(COREGEN_DSP_SRCS)$|$(COREGEN_DSP_SRCS) \\\n$(abspath $(wildcard dvbs2/*.vhd))|' "$D/Makefile.b200.inc"
sed -i 's|^"Register Duplication" TRUE$|"Register Duplication" TRUE \\\n"Starting Placer Cost Table (1-100)" '${SEED:-$SD}'|' "$D/Makefile.b200.inc"      # another SEED= places everything differently, if the timing is not met
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
[ -f "$P/boards/b210/local.sh" ] && source "$P/boards/b210/local.sh"     # your own ISE settings, if any
make -C "$D" B210; O=$P/build/$N; rm -f "$O".*
for x in bin rpt twr syr; do cp "$D/build/usrp_b210_fpga.$x" "$O.$x"; done
grep -q "dvb_rx_b210" "$O.syr" || { mv "$O.bin" "$O.NO_RECEIVER.bin"; echo "the receiver is not in this image"; exit 1; }
if ! grep -q "All constraints were met" "$O.twr"; then mv "$O.bin" "$O.TIMING_FAILED.bin"; grep -E "Timing errors:|constraints? not met" "$O.twr" | tail -3; exit 1; fi
"$P/boards/b210/check_timing.sh" "$D/build-B210" || { mv "$O.bin" "$O.TIMING_FAILED.bin"; exit 1; }      # ISE's own report covers the receiver's clock only partly
python3 "$P/boards/b210/check_dsp.py" "$D/build-B210/b200.ncd" || { mv "$O.bin" "$O.MULTIPLIERS.bin"; echo "a multiplier block is not wired as in the source, perhaps: see docs/testing.md"; exit 1; }
echo "timing met"; grep -E 'Slice LUTs|occupied Slices|RAMB16|RAMB8|DSP48' "$O.rpt" | head
