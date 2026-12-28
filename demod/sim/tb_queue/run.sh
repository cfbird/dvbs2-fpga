#!/bin/bash
# dvb_track with a sync and a header decoder that do as they are told: twelve cases around the noted second candidate, background search, and same-clock gate races, to the clock.  Every line must say good.
#   0 trigger in the clock in which the frame is confirmed; 1 stronger trigger in the clock in which a search ends; 2 restart; 3 weaker trigger in the symbol of launch; 4 APSK power sums of noted candidate; 5 second header missing;
#   6 guard-edge 16-clk background search, exact due, guard-window pend relaunch; 7 locked background jump, exact APSK power/count, leak at since=154, coarse fcw at since=1400;
#   8 same-clock bg_chk vs PIL_ANG gate (piloted); 9 same-clock bg_chk vs BLOCK_1 gate (pilotless); 10 bg_chk 1 clock later; 11 bg_chk 1 clock earlier
cd "$(dirname "$0")"; R=../../rtl; B=$(mktemp -d); trap 'rm -r "$B"' EXIT; bad=0
ghdl -a --std=08 --workdir="$B" $R/{dvb_demod_pkg,dvb_types,cordic_rot,cordic_vec,dvb_gold}.vhd ctl_pkg.vhd dvb_sync.vhd dvb_header.vhd $R/{dvb_blind,dvb_track}.vhd tb_queue.vhd 2> "$B/log" || { cat "$B/log"; exit 1; }
for batch in "0 1 2 3" "4 5 6 7" "8 9 10 11"; do
  for s in $batch; do
    (cd "$B" && ghdl --elab-run --std=08 --workdir="$B" tb_queue -gSCENARIO=$s --ieee-asserts=disable > "$B/o$s" 2>&1; echo $? > "$B/r$s") &
  done; wait
done
for s in 0 1 2 3 4 5 6 7 8 9 10 11; do
  o=$(cat "$B/o$s"); r=$(cat "$B/r$s"); if [ "$r" = 0 ] && ! grep -q "assertion error" <<<"$o" && grep -qE "PASS|relaunch" <<<"$o"; then echo "case $s: good"; else echo "case $s: BAD"; echo "$o" | grep -E "assertion|error|PASS|BAD" | head -5; bad=1; fi
done; exit $bad
