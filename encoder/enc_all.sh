#!/bin/bash
# All S2X QPSK/8PSK modes, then a sample of S2 modes, against gr-dtv.   enc_all.sh [frames]
cd "$(dirname "$0")"; export GHDL_WORK=${GHDL_WORK:-$PWD/work/s2x}; F=${1:-2}
{ for r in "13_45 18528" "9_20 28968" "11_20 35448"; do set -- $r; echo "QPSK $1 normal $F $2"; done
  for r in "23_36 41208" "25_36 44808" "13_18 46608"; do set -- $r; echo "8PSK $1 normal $F $2"; done
  for r in "11_45 3792" "4_15 4152" "14_45 4872" "7_15 7392" "8_15 8472" "32_45 11352"; do set -- $r; echo "QPSK $1 short $F $2"; done
  for r in "7_15 7392" "8_15 8472" "26_45 9192" "32_45 11352"; do set -- $r; echo "8PSK $1 short $F $2"; done
  for r in "QPSK 1_4 short" "QPSK 1_2 short" "QPSK 8_9 short" "8PSK 3_5 short" "16APSK 3_4 short" "32APSK 4_5 short" "QPSK 1_4 normal" "QPSK 9_10 normal" "8PSK 3_5 normal"; do echo "$r $F"; done
} | xargs -P ${JOBS:-6} -I{} sh -c 'python3 enc_test.py {}'
