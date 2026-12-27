// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_demod SAMPLES(16-bit I/Q) OUT CLOCKS_PER_SAMPLE_x100: front end + tracker + soft bits (dvb_demod, compiled by fast.sh), as fast as the radio sends.  OUT.llr: soft bits; OUT.frames: per frame code, scale, frequency word, clock
#include "top.cc"
#include <cstdio>
#include <cstdlib>
#include <string>
int main(int ac, char** a) {     // optional 4th and 5th argument: output blocked from this clock on, for so many clocks
    long s0 = ac > 4 ? atol(a[4]) : -1, s1 = ac > 5 ? s0 + atol(a[5]) : -1, lost = 0, at = 0;
    cxxrtl_design::p_dvb__demod t; FILE* f = fopen(a[1], "rb"); std::string on = a[2]; FILE* o = fopen((on + ".llr").c_str(), "wb"); FILE* g = fopen((on + ".frames").c_str(), "w"); long per = atol(a[3]), clk = 0, n = 0, dropped = 0, acc = 0, frames = 0, tail = 0; int16_t s[2] = {0, 0}; bool have = false, end = false;
    t.p_m__ready.set(true); t.p_rst.set(true); t.p_s__valid.set(false);
    while (tail < 50000) {
        if (clk == 4) t.p_rst.set(false);
        if (clk > 10 && !end) { acc += 100; if (acc >= per) { acc -= per; if (have) dropped++; if (fread(s, 4, 1, f) == 1) { have = true; n++; } else end = true; } }
        bool rdy = !(clk >= s0 && clk < s1); t.p_m__ready.set(rdy); t.p_s__valid.set(have); t.p_s__re.set<uint32_t>((uint16_t)s[0]); t.p_s__im.set<uint32_t>((uint16_t)s[1]); t.p_clk.set(false); t.step(); if (have && t.p_s__ready.get<bool>()) have = false;
        if (clk > 4 && t.p_lost.get<bool>()) lost++;
        if (rdy && t.p_m__valid.get<bool>()) { if (t.p_m__first.get<bool>()) fprintf(g, "first %ld code %u\n", at, t.p_m__code.get<uint32_t>()); if (t.p_m__last.get<bool>()) fprintf(g, "last %ld\n", at); at++; int8_t q = (int8_t)(t.p_m__llr.get<uint32_t>() << 2) >> 2; fwrite(&q, 1, 1, o); if (t.p_m__last.get<bool>()) frames++; }
        if (clk > 4 && t.p_frame.get<bool>()) fprintf(g, "%ld sample %ld pls %u%s scale %u fcw %d like/power %.1f\n", clk, n, t.p_pls.get<uint32_t>(), t.p_missed.get<bool>() ? " missed" : "", t.p_scale.get<uint32_t>(), (int)t.p_fcw.get<uint32_t>(), 20. * t.p_like.get<uint64_t>() / (434. * t.p_power.get<uint32_t>()));
        if (end) tail++; t.p_clk.set(true); t.step(); clk++;
    }
    printf("%ld samples, %ld not taken, %ld frames of soft bits, overruns %ld\n", n, dropped, frames, lost);
}
