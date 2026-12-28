#!/bin/bash
# dvb_track with a sync and a header decoder that do as they are told: six cases around the noted second candidate, to the clock.  Every line must say good.
#   0 a trigger in the very clock in which the frame is confirmed; 1 a stronger one in the clock in which a search ends; 2 restart; 3 a weaker one in the symbol in which the noted one is launched; 4 power sums of the noted one; 5 a second header that is not there
cd "$(dirname "$0")"; R=../../rtl; B=$(mktemp -d); trap 'rm -r "$B"' EXIT; bad=0
ghdl -a --std=08 --workdir="$B" $R/{dvb_demod_pkg,dvb_types,cordic_rot,cordic_vec,dvb_gold}.vhd ctl_pkg.vhd dvb_sync.vhd dvb_header.vhd $R/{dvb_blind,dvb_track}.vhd tb_queue.vhd 2> "$B/log" || { cat "$B/log"; exit 1; }
for s in 0 1 2 3 4 5; do
  o=$(cd "$B" && ghdl --elab-run --std=08 --workdir="$B" tb_queue -gSCENARIO=$s 2>&1); r=$?; if [ $r = 0 ] && ! grep -q "assertion error" <<<"$o" && grep -qE "PASS|relaunch" <<<"$o"; then echo "case $s: good"; else echo "case $s: BAD"; bad=1; fi
done; exit $bad
