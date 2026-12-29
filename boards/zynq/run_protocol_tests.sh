#!/bin/bash
# Run only the Zynq wrapper and its free stub; do not build the receiver.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ghdl -a --std=08 --workdir="$work" "$here/axis_stub.vhd" "$here/dvb_axis.vhd" \
  "$here/tb_axis_protocol.vhd" "$here/tb_cdc_reset.vhd"
for mode in false true; do
  ghdl -e --std=08 --workdir="$work" -gSOFT_MODE="$mode" tb_axis_protocol
  ghdl -r --std=08 --workdir="$work" -gSOFT_MODE="$mode" tb_axis_protocol --assert-level=error
done
for cfg in '5 7 1' '7 5 2' '3 11 3' '13 4 4'; do
  set -- $cfg
  ghdl -e --std=08 --workdir="$work" -gWP="$1" -gRP="$2" -gSEED="$3" tb_cdc_reset
  ghdl -r --std=08 --workdir="$work" -gWP="$1" -gRP="$2" -gSEED="$3" tb_cdc_reset --assert-level=error | tail -n 1
done
