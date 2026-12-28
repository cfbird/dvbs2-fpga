// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_symbols SYMBOLS(16-bit I/Q pairs) OUT.llr STALL [PACE]: drives dvb_symbols (compiled by fast.sh); STALL: percent of clocks without m_ready; PACE: a new symbol every so many clocks, as in the radio; 0: whenever it has nothing left to do
#include "top.cc"
#include <cstdio>
#include <cstdlib>
#include <algorithm>
int main(int ac, char** a) {
    cxxrtl_design::p_dvb__symbols t; FILE* f = fopen(a[1], "rb"); FILE* o = fopen(a[2], "wb"); FILE* mf = getenv("MARKS") ? fopen(getenv("MARKS"), "w") : nullptr; int stall = atoi(a[3]), pace = ac > 4 ? atoi(a[4]) : 0; int16_t s[2]; long clk = 0, n = 0, frames = 0, outf = 0, llr = 0, most = 0, bad = 0; uint32_t rnd = 1; bool inframe = false;
    auto edge = [&]() {
        rnd = rnd * 1664525 + 1013904223; bool rdy = (int)((rnd >> 16) % 100) >= stall; t.p_m__ready.set(rdy); t.p_clk.set(false); t.step();
        if (t.p_m__valid.get<bool>() && rdy) { bool fi = t.p_m__first.get<bool>(), la = t.p_m__last.get<bool>(); if (fi == inframe) bad++; if (mf && fi) fprintf(mf, "F %ld %u\n", llr, t.p_m__code.get<uint32_t>()); if (mf && la) fprintf(mf, "L %ld %u\n", llr, t.p_m__code.get<uint32_t>()); inframe = !la; int8_t q = (int8_t)(t.p_m__llr.get<uint32_t>() << 2) >> 2; fwrite(&q, 1, 1, o); llr++; outf += la; }
        if (t.p_frame.get<bool>()) { frames++; if (getenv("SHOW")) printf("symbol %ld: PLS %u%s, scale %u, frequency word %d\n", n, t.p_pls.get<uint32_t>(), t.p_missed.get<bool>() ? " missed" : "", t.p_scale.get<uint32_t>(), (int)t.p_fcw.get<uint32_t>()); }
        t.p_clk.set(true); t.step(); clk++; };
    t.p_rst.set(true); t.p_s__valid.set(false); for (int i = 0; i < 4; i++) edge(); t.p_rst.set(false);
    while (fread(s, 4, 1, f) == 1) {
        t.p_s__re.set<uint32_t>(s[0] & 4095); t.p_s__im.set<uint32_t>(s[1] & 4095); t.p_s__valid.set(true); edge(); t.p_s__valid.set(false); long c = 0; if (pace) { for (int i = 1; i < pace; i++) edge(); n++; continue; } for (int i = 0; i < 12; i++) edge(); while (!t.p_idle.get<bool>() && c < 100000) { edge(); c++; } most = std::max(most, c); n++;
    }
    if (pace) for (int i = 0; i < 100000; i++) edge();
    if (mf) { fprintf(mf, "E %d %ld\n", (int)inframe, bad); fclose(mf); }
    printf("%ld symbols, %ld headers, %ld frames, %ld soft bits, %ld frame marks wrong, frequency word %d, %s%s; at most %ld clocks of work after a symbol\n", n, frames, outf, llr, bad, (int)t.p_fcw.get<uint32_t>(), t.p_locked.get<bool>() ? "locked" : "searching", t.p_lost.get<bool>() ? ", RUNS LOST" : "", most + 12);
}
