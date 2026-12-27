#!/bin/sh
# Fetches ORI's DVB-S2 encoder at the version tested here into ext/, four copies:
#   dvb_fpga         with the S2X modes added          dvb_fpga-master  as it is
#   dvb_fpga-pr25    their pull request 25             dvb_fpga-fix     pull request 25 plus our dummy frame generator
set -e; cd "$(dirname "$0")"; mkdir -p ext; cd ext; O=https://github.com/OpenResearchInstitute/dvb_fpga.git
[ -d dvb_fpga-master ] || { git clone -q "$O" dvb_fpga-master; git -C dvb_fpga-master checkout -q 297a5b7; git -C dvb_fpga-master submodule update -q --init; }
git -C dvb_fpga-master fetch -q origin pull/25/head
copy() { [ -d "$1" ] || { cp -r dvb_fpga-master "$1.new"; [ -z "$2" ] || git -C "$1.new" checkout -q "$2"; [ -z "$3" ] || git -C "$1.new" apply "../../encoder/patches/$3"; mv "$1.new" "$1"; }; }
copy dvb_fpga "" s2x-qpsk-8psk.patch
copy dvb_fpga-pr25 52cf0a8 ""
copy dvb_fpga-fix 52cf0a8 dummy-frames-on-pr25.patch
echo "ready: $(ls -d dvb_fpga* | tr '\n' ' ')"
