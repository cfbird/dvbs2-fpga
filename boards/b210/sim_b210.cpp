// SPDX-License-Identifier: CERN-OHL-W-2.0
// sim_b210 SAMPLES(16-bit I/Q) OUT CLOCKS_PER_SAMPLE_x100 PASSES [TS [SOFT]]: dvb_rx_b210.vhd (or dvb_soft_b210.vhd) as in the radio (compiled by demod/sim/fast.sh), its words read by the same code as in the host program.
// OUT: per baseband frame a line as in demod/sim/run_rx.cpp; TS: the transport stream packets; SOFT: the soft bits of all whole frames, one byte each (only dvb_soft_b210).  WORDS=file: also all words, for check_lost.cpp
#include "top.cc"
#include "dvb_words.hpp"
#include <cstdlib>
#include <string>
int main(int ac, char** a) {
    cxxrtl_design::p_dvb__rx__b210 t; FILE *f = fopen(a[1], "rb"), *o = fopen(a[2], "w"), *ts = ac > 5 ? fopen(a[5], "wb") : nullptr; long per = atol(a[3]), clk = 0, n = 0, acc = 0, tail = 0, words = 0, passed = 0; int16_t s[2] = {0, 0}; bool end = false; Words w; Transport tr;
    tr.packet = [&](const uint8_t* p, bool) { if (ts) fwrite(p, 1, 188, ts); };
    FILE* so = ac > 6 ? fopen(a[6], "wb") : nullptr; w.most_passes = atoi(a[4]); w.heard = [&](int, int, const std::vector<int8_t>& x) { if (so) fwrite(x.data(), 1, x.size(), so); };
    w.frame = [&](const Words::Frame& g) { fprintf(o, "%d %d %d %d %d %ld ", g.code, g.ok, g.header_ok, g.fixed, g.passes, clk); for (uint8_t b : g.bytes) fprintf(o, "%02x", b); fputc('\n', o); tr.frame(g); };
    FILE* fw = getenv("WORDS") ? fopen(getenv("WORDS"), "wb") : nullptr;
    t.p_rst.set(true); t.p_rx__stb.set(false); t.p_wr__sample.set(false); t.p_raddr.set<uint32_t>(1); bool raw = true;
    while (tail < 60000) {                                       // after the last sample 60000 more with nothing in them: also pushes the last words out
        if (clk == 4) t.p_rst.set(false);
        t.p_wr__ctrl.set(clk == 300); t.p_wdata.set<uint32_t>(atoi(a[4]) << 8 | 4); if (clk > 310) raw = false;
        bool stb = false; if (clk > 200) { acc += 100; if (acc >= per) { acc -= per; stb = true; if (end || fread(s, 4, 1, f) != 1) { end = true; tail++; s[0] = s[1] = 0; } else n++; } }
        t.p_rx__stb.set(stb); t.p_rx__iq.set<uint32_t>((uint32_t)(uint16_t)s[0] << 16 | (uint16_t)s[1]); t.p_clk.set(false); t.step();
        if (t.p_out__stb.get<bool>()) { uint32_t q = t.p_out__iq.get<uint32_t>(); if (raw) passed++; else { w.word(q); words++; if (fw) fwrite(&q, 4, 1, fw); } }
        t.p_clk.set(true); t.step(); clk++;
    }
    tr.gap(); printf("%ld samples, %ld passed through before, %ld words; first reading %06x, carrier %.6f per symbol, scale %u, headers %u, missed %u, too slow %u, samples lost %u; %ld frames, %ld cut off; packets good %ld, bad %ld; register %016llx\n", n, passed, words, w.reading[0], -(double)((int32_t)(w.reading[1] << 8) >> 8) / 8388608, w.reading[5], w.reading[6], w.reading[7], w.reading[8], w.reading[9], w.frames, w.cut, tr.good, tr.bad, (unsigned long long)t.p_rdata.get<uint64_t>());
}
