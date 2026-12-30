// SPDX-License-Identifier: CERN-OHL-W-2.0
// The DVB-S2 receiver in the B210's FPGA.  This program never transmits.
//   dvb_b210_rx IMAGE test SAMPLES.i16 [TS [RESTART]]                        samples through the user registers, 2 per symbol: no radio signal involved.  RESTART: restart the receiver after every so many samples
//   dvb_b210_rx IMAGE live FREQ SYMBOL_RATE GAIN SECONDS [ANT [TS|-]]        receive; TS: write the transport stream there (- = standard output, for a player)
//   When the frames carry packets (GSE) and no transport stream, TS gets a record for each: size of the data, protocol (2 bytes each, high byte first), size of the label (1 byte), label, data
//   LEVELS=FILE in the environment: a line for every frame header received: seconds, locked, mode, likeness of 90, carrier in Hz, power, scale (rises with the signal to noise ratio), frames right, frames wrong
//   dvb_b210_rx IMAGE raw  FREQ SYMBOL_RATE GAIN SECONDS ANT FILE.i16        only record the samples the receiver would get
#include "dvb_words.hpp"
#include "../../gse/gse.hpp"
#include "../../gse/compact.hpp"
#include <uhd/types/wb_iface.hpp>
#include <uhd/usrp/multi_usrp.hpp>
#include <chrono>
#include <cmath>
#include <complex>
#include <string>
typedef uint64_t u64;
int main(int c, char** v)
{
    if (c < 4) { fprintf(stderr, "dvb_b210_rx IMAGE test SAMPLES.i16 [TS [RESTART]]\ndvb_b210_rx IMAGE live FREQ SYMBOL_RATE GAIN SECONDS [ANT [TS|-]]\ndvb_b210_rx IMAGE raw  FREQ SYMBOL_RATE GAIN SECONDS ANT FILE.i16\n"); return 2; }
    const std::string mode = v[2]; const bool test = mode == "test", raw = mode == "raw"; if (!(test || (raw && c > 8) || (mode == "live" && c > 6))) { fprintf(stderr, "not enough arguments, or not test, live or raw\n"); return 2; }
    const double RS = test ? 333333.0 : atof(v[4]), RATE = 2 * RS; if (!(RS >= 5000)) { fprintf(stderr, "symbol rate too low: at least 5000\n"); return 2; } int d = int(56e6 / RATE); d = d == 22 || d == 23 ? 22 : d >= 12 ? d / 4 * 4 : d / 2 * 2;      // the B210's own filters bend the spectrum least when d is a multiple of 4 (0.2 dB; otherwise 1 dB, and 4 dB if odd); 22 is there for signals without pilots, which need 41 clocks
    if (d < 8) { fprintf(stderr, "symbol rate too high: at most %.0f, and without pilots %.0f\n", 56e6 / 16, 56e6 / 44); return 2; } if (d < 22 && !test) fprintf(stderr, "above %.0f symbols per second only signals with pilots are received, and only with images built from the source of 2026-12-28 or later\n", 56e6 / 44); d = std::min(d, 512); const double MCR = d * RATE;      // clocks per symbol: 2 d
    auto u = uhd::usrp::multi_usrp::make(std::string("type=b200,enable_user_regs,fpga=") + v[1] + ",master_clock_rate=" + std::to_string(MCR));
    u->set_rx_subdev_spec(uhd::usrp::subdev_spec_t("A:A")); auto r = u->get_user_settings_iface(0); u64 s = r->peek64(8); if (s >> 56 != 0xD5) { fprintf(stderr, "this image has no DVB-S2 receiver (register %016llx)\n", (unsigned long long)s); return 1; }
    const int need = (s >> 48 & 255) ? int(s >> 48 & 255) : 16, roll = s >> 40 & 255; if (roll) fprintf(stderr, "image for roll-off %.2f\n", roll / 100.); if (2 * d < need) { fprintf(stderr, "symbol rate too high for this image: at most %.0f\n", 56e6 / need); return 2; }
    u->set_rx_rate(RATE); if (std::abs(u->get_rx_rate() / RATE - 1) > 1e-4) { fprintf(stderr, "the B210 cannot do this symbol rate: %.1f samples/s instead of %.1f\n", u->get_rx_rate(), RATE); return 2; } const std::string ant = !test && c > 7 ? v[7] : "RX2", out = test ? (c > 4 ? v[4] : "") : c > 8 ? v[8] : "";
    u->set_rx_antenna(ant); if (test) u->set_rx_gain(0); else { u->set_rx_freq(uhd::tune_request_t(atof(v[3]), RS)); u->set_rx_gain(atof(v[5])); u->set_rx_bandwidth(std::max(RS * 3.6, 200e3)); }      // the signal is RS beside the oscillator, so it reaches out to 1.6 RS (roll-off 0.35: 1.68 RS): a narrower filter tilts it
    fprintf(stderr, "clock %.4f MHz, %.0f clocks per symbol, %.1f samples/s, %.0f Hz, gain %.0f, antenna %s\n", u->get_master_clock_rate() / 1e6, 2. * d, u->get_rx_rate(), u->get_rx_freq(), u->get_rx_gain(), ant.c_str());
    FILE* fo = out == "-" ? stdout : out.empty() ? nullptr : fopen(out.c_str(), "wb"); if (!out.empty() && !fo) { perror(out.c_str()); return 1; } auto st = u->get_rx_stream(uhd::stream_args_t("sc16", "sc16")); std::vector<std::complex<int16_t>> b(st->get_max_num_samps()); uhd::rx_metadata_t md;
    Words w; Transport t; static Gse g; static Compact z; long got = 0, over = 0, bad = 0, fixed = 0, passes = 0, per_code[64] = {}; t.packet = [&](const uint8_t* p, bool) { if (fo) { fwrite(p, 1, 188, fo); } };
    w.frame = [&](const Words::Frame& f) { if (f.ok && f.header_ok) { per_code[f.code]++; fixed += f.fixed; passes += f.passes; } else bad++; if (f.ok && f.header_ok && f.bytes.size() > 9 && Gse::generic(f.bytes.data())) g.frame(f.bytes.data(), f.bytes.size()); else { g.lost(); t.frame(f); } };
    g.packet = [&](const Gse::Packet& q) { Gse::Packet p = q; if (p.protocol == 0x88B6 && p.size && p.data[0] != 0xC0) { p.data = z.packet(p.data, p.size); if (!p.data) return; p.size = 134; p.protocol = 0x88B5; } if (!fo) return; const uint8_t h[5] = { uint8_t(p.size >> 8), uint8_t(p.size), uint8_t(p.protocol >> 8), uint8_t(p.protocol), uint8_t(p.label_size) }; fwrite(h, 1, 5, fo); fwrite(p.label, 1, p.label_size, fo); fwrite(p.data, 1, p.size, fo); };
    const auto t0 = std::chrono::steady_clock::now(); auto secs = [&] { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(); };
    auto report = [&] {
        const long good = w.frames - bad; const double like = w.reading[4] ? 20. * w.reading[3] * 4096. / (434. * w.reading[4]) : 0;
        fprintf(stderr, "%6.1f s: %s, mode %d, header likeness %.0f of 90, carrier %+.0f Hz, frames right %ld, wrong %ld, decoder passes %.1f, bits left for BCH %ld, packets %ld (bad checksum %ld, frames with other contents %ld), headers missed %u of %u, too slow %u, samples lost %u, scale %u, words %ld\n",
            secs(), w.reading[0] >> 23 ? "locked" : "searching", w.reading[0] & 255, like, -(double)((int32_t)(w.reading[1] << 8) >> 8) / 8388608 * RS, good, bad, good ? double(passes) / good : 0., fixed, t.good, t.bad, t.other, w.reading[7], w.reading[6], w.reading[8], w.reading[9], w.reading[5], got);
        if (g.packets || g.bad_packet || g.dropped || g.crc_errors) fprintf(stderr, "          GSE: packets %lld, damaged %lld, unfinished %lld, voice frames without known headers %lld\n", g.packets, g.bad_packet + g.crc_errors + g.bad_header + z.wrong, g.dropped, z.waiting); };
    uhd::stream_cmd_t cmd(uhd::stream_cmd_t::STREAM_MODE_START_CONTINUOUS); cmd.stream_now = true;
    auto take = [&](double timeout) { const size_t k = st->recv(b.data(), b.size(), md, timeout, true); got += k; if (md.error_code == uhd::rx_metadata_t::ERROR_CODE_OVERFLOW) { ++over; w.gap(); t.gap(); }
        if (raw) { if (fo) fwrite(b.data(), 4, k, fo); } else for (size_t i = 0; i < k; i++) w.word((uint32_t)(uint16_t)b[i].real() << 16 | (uint16_t)b[i].imag()); return k; };
    FILE* fl = getenv("LEVELS") && !raw ? fopen(getenv("LEVELS"), "w") : nullptr; uint32_t seen = 0; auto level = [&] { if (!fl || w.reading[6] == seen) return; seen = w.reading[6]; fprintf(fl, "%.3f %u %u %.0f %.0f %u %u %ld %ld\n", secs(), w.reading[0] >> 23, w.reading[0] & 255, w.reading[4] ? 20. * w.reading[3] * 4096. / (434. * w.reading[4]) : 0., -(double)((int32_t)(w.reading[1] << 8) >> 8) / 8388608 * RS, w.reading[4], w.reading[5], w.frames - bad, bad); };
    r->poke32(12, raw ? 1 : test ? 7 : 5); st->issue_stream_cmd(cmd); double next = 2;
    if (test) {      // one word comes back for each sample, so a packet is due after every b.size() samples; asking with zero waiting time while nothing is there stopped the register answers (UHD 4.9.0.1)
        FILE* f = fopen(v[3], "rb"); if (!f) { perror(v[3]); return 1; } int16_t q[2]; long n = 0, every = c > 5 ? atol(v[5]) : 0, was = 0; int idle = 0, fresh = 0; uint32_t heads = 0;
        while (idle < 60000) { if (fread(q, 4, 1, f) != 1) { q[0] = q[1] = 0; ++idle; } if (every && !idle && n && n % every == 0) { fprintf(stderr, "restart after %ld samples; frames right since the last one: %ld\n", n, w.frames - bad - was); was = w.frames - bad; r->poke32(12, 7); w.gap(); t.gap(); } r->poke32(8, (uint32_t)(uint16_t)q[0] << 16 | (uint16_t)q[1]); if (++n % long(b.size()) == 0) { take(1); if (w.reading[6] != heads) fresh = 2; heads = w.reading[6]; if (fresh && --fresh == 0 && w.reading[4]) fprintf(stderr, "header: power %u likeness %u frequency %06x scale %u\n", w.reading[4], w.reading[3], w.reading[1], w.reading[5]); /* the readings come in turn: all are new one packet later */ } if (secs() > next) { report(); next = secs() + 10; } }
        while (take(.3)) {} if (every) fprintf(stderr, "frames right since the last restart: %ld\n", w.frames - bad - was); fprintf(stderr, "%ld samples in %.1f s\n", n, secs());
    } else { const double begin = secs(), T = atof(v[6]); while (secs() - begin < T) { take(.5); level(); if (fo && !raw) fflush(fo); if (secs() > next) { if (raw) fprintf(stderr, "%6.1f s: recording, words %ld\n", secs(), got); else report(); next = secs() + 2; } } }
    st->issue_stream_cmd(uhd::stream_cmd_t::STREAM_MODE_STOP_CONTINUOUS); r->poke32(12, 1); if (!raw) { t.gap(); report(); for (int i = 0; i < 64; i++) if (per_code[i]) fprintf(stderr, "   code %d: %ld frames right\n", i, per_code[i]); } fprintf(stderr, "USB overflows %ld\n", over); if (fo && fo != stdout) fclose(fo); if (fl) fclose(fl);
}
