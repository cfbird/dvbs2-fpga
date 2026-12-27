# the source files of the whole receiver in the order in which they must be compiled:  files.sh [all|short]
cd "$(dirname "$0")/.."; k=${1:-all}; s=; [ "$k" = short ] && s=_short; d=; [ "$k" = all ] && d=_all
for f in ../decoder/rtl/ldpc_dec_pkg$d ../decoder/rtl/ldpc_ram ../decoder/rtl/ldpc_dec ../decoder/rtl/bch_dec ../decoder/rtl/bb_descr ../decoder/rtl/fec_dec rtl/dvb_demod_pkg$s rtl/dvb_types rtl/cordic_rot rtl/cordic_vec rtl/dvb_gold rtl/dvb_sync rtl/dvb_front rtl/dvb_header rtl/dvb_blind rtl/dvb_track rtl/dvb_soft rtl/dvb_symbols rtl/dvb_fifo rtl/dvb_rx; do realpath $f.vhd; done
