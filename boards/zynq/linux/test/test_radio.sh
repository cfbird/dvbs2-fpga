#!/bin/sh
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Tests ../dvb_radio.sh without a radio: plain files take the place of the drivers' ones. It shows what the script writes, not what an AD9361 does with it.
set -u
here=$(cd "$(dirname "$0")" && pwd); T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT; bad=0; n=0
P=$T/iio/iio:device0; A=$T/iio/iio:device2; R=$T/rx
fresh() {
    rm -rf "$T/iio" "$T/rx"; mkdir -p "$P" "$A" "$T/iio/iio:device1" "$R"; echo ad9361-phy > "$P/name"; echo cf-ad9361-lpc > "$A/name"; echo xadc > "$T/iio/iio:device1/name"
    for c in 0 1; do echo "-10.000000 dB" > "$P/out_voltage${c}_hardwaregain"; done
    echo 0 > "$P/out_altvoltage1_TX_LO_powerdown"; echo 1 > "$P/in_out_voltage_filter_fir_en"; echo 2400000000 > "$P/out_altvoltage0_RX_LO_frequency"
    for f in in_voltage_sampling_frequency in_voltage_rf_bandwidth in_voltage0_hardwaregain in_voltage0_gain_control_mode in_voltage0_rssi; do echo 0 > "$P/$f"; done
    echo 0 > "$A/in_voltage_sampling_frequency"
    for f in fcw header_count missed_headers receiver_overruns cdc_drops fpga_frames; do echo 0x00000000 > "$R/$f"; done
    echo 0xd5000200 > "$R/status"; echo 0x00001904 > "$R/control"
}
run() { n=$((n + 1)); out=$(DVB_IIO=$T/iio DVB_SYS=$R sh "$here/../dvb_radio.sh" "$@" 2>&1); code=$?; }
is() { [ "$(cat "$1")" = "$2" ] || { echo "FAIL $name: $(basename "$1") is '$(cat "$1")', should be '$2'"; bad=1; }; }
good() { [ $code -eq 0 ] || { echo "FAIL $name: $out"; bad=1; }; }
refused() { [ $code -ne 0 ] || { echo "FAIL $name: not refused"; bad=1; }; }
says() { case "$out" in *"$1"*) ;; *) echo "FAIL $name: no '$1' in: $out"; bad=1;; esac; }

name="1 Msym/s, fixed gain"; fresh; run set 925100000 1000000 40; good
is "$P/out_voltage0_hardwaregain" -89.75; is "$P/out_voltage1_hardwaregain" -89.75; is "$P/out_altvoltage1_TX_LO_powerdown" 1; is "$P/in_out_voltage_filter_fir_en" 0
is "$P/in_voltage_sampling_frequency" 16000000; is "$A/in_voltage_sampling_frequency" 2000000; is "$P/in_voltage_rf_bandwidth" 2000000
is "$P/out_altvoltage0_RX_LO_frequency" 925100000; is "$P/in_voltage0_gain_control_mode" manual; is "$P/in_voltage0_hardwaregain" 40; is "$R/control" 6405; says searching
name="3.84 Msym/s, last with the FPGA's filter"; fresh; run set 1280000000 3840000; good; is "$P/in_voltage_sampling_frequency" 61440000; is "$A/in_voltage_sampling_frequency" 7680000; is "$P/in_voltage0_gain_control_mode" slow_attack
name="5 Msym/s, without the FPGA's filter"; fresh; run set 1280000000 5000000 auto; good; is "$P/in_voltage_sampling_frequency" 10000000; is "$A/in_voltage_sampling_frequency" 10000000
name="2 Msym/s, direct"; fresh; run set 1280000000 2000000 30 direct; good; is "$P/in_voltage_sampling_frequency" 4000000; is "$A/in_voltage_sampling_frequency" 4000000
name="limits"; for a in "60000000 1000000" "6000000001 1000000" "925000000 130208" "925000000 6000001" "925000000 1000000 74" "1300000001 1000000 72" "4000000001 1000000 63" "925000000 1000000 -3" "925.1 1000000" "925000000" "925000000 1041666 30 direct" "925000000 1000000 30 other"; do fresh; run set $a; refused; is "$P/out_altvoltage0_RX_LO_frequency" 2400000000; done
name="highest gains"; for a in "1300000000 1000000 73" "4000000000 1000000 71" "6000000000 1000000 62"; do fresh; run set $a; good; is "$P/in_voltage0_hardwaregain" "${a##* }"; done
name="transmitter's file missing"; for c in 0 1; do fresh; rm "$P/out_voltage${c}_hardwaregain"; run set 925100000 1000000 40; refused; says "no setting for transmitter $((c + 1))"; is "$P/out_altvoltage0_RX_LO_frequency" 2400000000; done
name="transmitter does not mute"; fresh; rm "$P/out_voltage1_hardwaregain"; ln -s /dev/null "$P/out_voltage1_hardwaregain"; run set 925100000 1000000 40; refused; says "transmitter 2"; is "$P/out_altvoltage0_RX_LO_frequency" 2400000000
name="transmitter's file cannot be written"; fresh; rm "$P/out_voltage0_hardwaregain"; ln -s /dev/full "$P/out_voltage0_hardwaregain"; run set 925100000 1000000 40; refused; is "$P/out_altvoltage0_RX_LO_frequency" 2400000000
name="oscillator stays on"; fresh; rm "$P/out_altvoltage1_TX_LO_powerdown"; ln -s /dev/null "$P/out_altvoltage1_TX_LO_powerdown"; run set 925100000 1000000 40; refused; is "$P/out_altvoltage0_RX_LO_frequency" 2400000000
name="status, locked"; fresh; echo 2000000 > "$A/in_voltage_sampling_frequency"; echo 0xd5800217 > "$R/status"; echo 0x00a3d70a > "$R/fcw"; echo 0x00000010 > "$R/header_count"; run status; good; says "LOCKED, mode 23, carrier -4999 Hz off"; says "headers 16,"
name="status, other sign"; echo 0xff5c28f6 > "$R/fcw"; run status; good; says "carrier 4999 Hz off"
name="another block at this address"; echo 0x00000000 > "$R/status"; run status; refused; says "not the DVB receiver"
name="driver missing"; fresh; rm "$R/status"; run status; refused; says "is dvb_dma.ko loaded"
name="no radio"; fresh; echo other > "$P/name"; run status; refused; says "no AD9361"
[ $bad -eq 0 ] && echo "PASS: $n cases"; exit $bad
