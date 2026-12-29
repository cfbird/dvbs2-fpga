#!/bin/sh
# SPDX-License-Identifier: CERN-OHL-W-2.0
# Sets the radio of a Zynq board with an AD9361 and Analog Devices' FPGA design (PlutoSky R2) for the receiver, and shows what the receiver sees.
#   dvb_radio.sh set FREQUENCY_HZ SYMBOLS_PER_SECOND [GAIN_DB | auto] [direct]      direct: lowest converter rate, without the FPGA's filter
#   dvb_radio.sh status
# Receive only: "set" first puts both transmitters to their lowest level and switches their oscillator off, and stops if that does not work.
# It changes nothing that stays after a restart. Needs root, the kit's Linux and dvb_dma.ko.
set -u
IIO=${DVB_IIO:-/sys/bus/iio/devices}; RX=${DVB_SYS:-/sys/class/dvb_words/dvb_words}      # other folders for the test

die() { echo "dvb_radio.sh: $*" >&2; exit 1; }
find_dev() { for d in "$IIO"/iio:device*; do [ "$(cat "$d/name" 2>/dev/null)" = "$1" ] && { echo "$d"; return; }; done; return 1; }
put() { echo "$2" > "$1" 2>/dev/null || die "cannot write $2 to $1"; }
get() { cat "$1" 2>/dev/null || echo '?'; }
number() { case "$1" in ''|*[!0-9]*) die "$2 has to be a whole number, not '$1'";; esac; }
reg() { v=$(cat "$RX/$1" 2>/dev/null) || die "cannot read $RX/$1: is dvb_dma.ko loaded?"; echo $((v)); }

PHY=$(find_dev ad9361-phy) || die "no AD9361 found in $IIO"
ADC=$(find_dev cf-ad9361-lpc) || die "no receive part of the FPGA design found in $IIO"

mute() {
    for c in 0 1; do
        tx=$PHY/out_voltage${c}_hardwaregain; [ -e "$tx" ] || die "no setting for transmitter $((c + 1)): $tx"
        put "$tx" -89.75
        case "$(get "$tx")" in -89.75*) ;; *) die "transmitter $((c + 1)) does not go to its lowest level: $(get "$tx")";; esac
    done
    put "$PHY/out_altvoltage1_TX_LO_powerdown" 1
    [ "$(get "$PHY/out_altvoltage1_TX_LO_powerdown")" = 1 ] || die "the transmitters' oscillator does not switch off"
}

set_radio() {
    number "$1" frequency; number "$2" "symbol rate"; f=$1; rs=$2; gain=${3:-auto}
    [ "$f" -ge 70000000 ] && [ "$f" -le 6000000000 ] || die "the AD9361 receives from 70 MHz to 6 GHz"
    [ "$rs" -ge 130209 ] && [ "$rs" -le 6000000 ] || die "symbol rate from 130209 to 6000000, not $rs"
    if [ "$f" -le 1300000000 ]; then most=73; elif [ "$f" -le 4000000000 ]; then most=71; else most=62; fi     # the driver's tables
    case "$gain" in auto) ;; *) number "$gain" gain; [ "$gain" -le $most ] || die "gain up to $most dB at this frequency";; esac
    case "${4:-}" in
        '') if [ $((16 * rs)) -le 61440000 ]; then conv=$((16 * rs)); else conv=$((2 * rs)); fi;;    # the FPGA's filter divides by 8 or not at all
        direct) conv=$((2 * rs)); [ $conv -ge 2083334 ] || die "direct needs at least 1041667 symbols per second";;
        *) die "'$4' is not a setting";;
    esac
    mute
    [ "$(get "$PHY/in_out_voltage_filter_fir_en")" = 0 ] || put "$PHY/in_out_voltage_filter_fir_en" 0
    put "$PHY/in_voltage_sampling_frequency" $conv
    put "$ADC/in_voltage_sampling_frequency" $((2 * rs))
    bw=$((2 * rs)); [ $bw -ge 200000 ] || bw=200000                                         # wider than the signal: its edges stay flat
    put "$PHY/in_voltage_rf_bandwidth" $bw
    put "$PHY/out_altvoltage0_RX_LO_frequency" "$f"
    if [ "$gain" = auto ]; then put "$PHY/in_voltage0_gain_control_mode" slow_attack
    else put "$PHY/in_voltage0_gain_control_mode" manual; put "$PHY/in_voltage0_hardwaregain" "$gain"; fi
    is=$(get "$ADC/in_voltage_sampling_frequency"); d=$((is - 2 * rs)); [ $((d < 0 ? -d : d)) -le $((rs / 25000 + 1)) ] || die "sample rate is $is instead of $((2 * rs))"
    mute                                                                                    # the changes above calibrate the transmitter too
    put "$RX/control" $(($(reg control) | 1))                                               # the radio's clock may have jumped
    status
}

status() {
    st=$(reg status); [ $((st >> 24 & 255)) -eq 213 ] || die "this is not the DVB receiver: status $st"
    fs=$(get "$ADC/in_voltage_sampling_frequency"); number "$fs" "sample rate"
    w=$(reg fcw); [ $w -lt 2147483648 ] || w=$((w - 4294967296))
    echo "radio:    $(get "$PHY/out_altvoltage0_RX_LO_frequency") Hz, $((fs / 2)) symbols/s, converter $(get "$PHY/in_voltage_sampling_frequency") samples/s, gain $(get "$PHY/in_voltage0_hardwaregain") ($(get "$PHY/in_voltage0_gain_control_mode")), RSSI $(get "$PHY/in_voltage0_rssi")"
    echo "sending:  TX1 $(get "$PHY/out_voltage0_hardwaregain"), TX2 $(get "$PHY/out_voltage1_hardwaregain"), oscillator off: $(get "$PHY/out_altvoltage1_TX_LO_powerdown")"
    if [ $((st >> 23 & 1)) -eq 1 ]; then echo "receiver: LOCKED, mode $((st & 255)), carrier $((-w * fs / 4294967296)) Hz off"; else echo "receiver: searching"; fi
    echo "counters: headers $(reg header_count), missed $(reg missed_headers), too slow $(reg receiver_overruns), samples lost $(reg cdc_drops), frames $(reg fpga_frames)"
}

case "${1:-}" in
    set) [ $# -ge 3 ] && [ $# -le 5 ] || die "usage: dvb_radio.sh set FREQUENCY_HZ SYMBOLS_PER_SECOND [GAIN_DB | auto] [direct]"; shift; set_radio "$@";;
    status) status;;
    *) die "usage: dvb_radio.sh set FREQUENCY_HZ SYMBOLS_PER_SECOND [GAIN_DB | auto] [direct], or dvb_radio.sh status";;
esac
