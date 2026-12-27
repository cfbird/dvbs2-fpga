// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_rx SAMPLES(16-bit I/Q) OUT CLOCKS_PER_SAMPLE_x100 ITERATIONS: the whole receiver (compiled by fast.sh).  Samples come at a fixed rate and are lost if the receiver is not ready, as with a radio.
// OUT: per baseband frame a line: code ok header corrected iterations clock bytes(hex)
#include "top.cc"
#include <cstdio>
#include <cstdlib>
#include <string>
int main(int ac, char** a) {     // optional 5th and 6th argument: output blocked from this clock on, for so many clocks
    long s0 = ac > 5 ? atol(a[5]) : -1, s1 = ac > 6 ? s0 + atol(a[6]) : -1;
    cxxrtl_design::p_dvb__rx t; FILE* f = fopen(a[1], "rb"); FILE* o = fopen(a[2], "w"); long per = atol(a[3]), clk = 0, n = 0, dropped = 0, frames = 0, headers = 0, missed = 0, lost = 0, acc = 0, lockclk = -1; int16_t s[2] = {0, 0}; bool have = false, end = false; std::string line; long quiet = 0;
    t.p_max__iter.set<uint32_t>(atoi(a[4])); t.p_m__ready.set(true); t.p_rst.set(true); t.p_s__valid.set(false);
    while (quiet < 2000000) {
        if (clk == 4) t.p_rst.set(false);
        if (clk > 10 && !end) { acc += 100; if (acc >= per) { acc -= per; if (have) dropped++; if (fread(s, 4, 1, f) == 1) { have = true; n++; } else end = true; } }
        bool rdy = !(clk >= s0 && clk < s1); t.p_m__ready.set(rdy); t.p_s__valid.set(have); t.p_s__re.set<uint32_t>((uint16_t)s[0]); t.p_s__im.set<uint32_t>((uint16_t)s[1]); t.p_clk.set(false); t.step();
        if (have && t.p_s__ready.get<bool>()) have = false; quiet++;
        if (rdy && t.p_m__valid.get<bool>()) { quiet = end ? 0 : quiet; char h[3]; snprintf(h, 3, "%02x", t.p_m__data.get<uint32_t>()); line += h; if (t.p_m__last.get<bool>()) { fprintf(o, "%u %d %d %u %u %ld %s\n", t.p_m__code.get<uint32_t>(), t.p_m__ok.get<bool>(), t.p_m__hdr__ok.get<bool>(), t.p_m__fixed.get<uint32_t>(), t.p_m__iter.get<uint32_t>(), clk, line.c_str()); line.clear(); frames++; } }
        if (!end) quiet = 0;
        if (clk > 4) { if (t.p_frame.get<bool>()) { headers++; missed += t.p_missed.get<bool>(); } if (t.p_lost.get<bool>()) { lost++; line.clear(); } if (t.p_locked.get<bool>() && lockclk < 0) lockclk = clk; }
        t.p_clk.set(true); t.step(); clk++;
    }
    printf("%ld samples, %ld not taken, %ld clocks; locked after %ld clocks; %ld headers, %ld missed; decoder too slow %ld times; %ld baseband frames; carrier %.6f per symbol\n", n, dropped, clk, lockclk, headers, missed, lost, frames, -(double)(int32_t)t.p_fcw.get<uint32_t>() / 2147483648.);
}
