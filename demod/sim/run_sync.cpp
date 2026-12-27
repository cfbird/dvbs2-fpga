// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_sync SYNC_DUMP GAP: feeds the symbols of the model's dump to dvb_sync (compiled by fast.sh) and compares sums and decisions
#include "top.cc"
#include <cstdio>
#include <cstdlib>
int main(int, char** a) {
    cxxrtl_design::p_dvb__sync t; FILE* f = fopen(a[1], "r"); int gap = atoi(a[2]); long n = 0, bad = 0, hits = 0, clk = 0; long re, im, mag, ps; int o;
    auto edge = [&]() { t.p_clk.set(false); t.step(); t.p_clk.set(true); t.step(); clk++; };
    t.p_rst.set(true); t.p_s__valid.set(false); for (int i = 0; i < 3; i++) edge(); t.p_rst.set(false);
    while (fscanf(f, "%ld %ld %ld %ld %d", &re, &im, &mag, &ps, &o) == 5) {
        t.p_s__re.set<uint32_t>(re & 511); t.p_s__im.set<uint32_t>(im & 511); t.p_s__valid.set(true); int seen = 0, wait = 5 + (gap ? n * 7919 % (gap + 1) : 0);
        for (int i = 0; i < wait + 8; i++) {                       // the answer may come while the next symbol waits
            edge(); t.p_s__valid.set(false);
            if (t.p_m__valid.get<bool>()) { seen++; if ((long)t.p_mag.get<uint32_t>() != mag || (long)t.p_level.get<uint32_t>() != ps || t.p_found.get<bool>() != (bool)o) { if (bad < 5) printf("symbol %ld: sum %u, model %ld; level %u, model %ld; found %d, model %d\n", n, t.p_mag.get<uint32_t>(), mag, t.p_level.get<uint32_t>(), ps, t.p_found.get<bool>(), o); bad++; } }
            if (seen && i >= wait) break;
        }
        if (seen != 1) { bad++; if (bad < 5) printf("symbol %ld: %d answers\n", n, seen); } n++; hits += o;
    }
    printf("%ld symbols, %ld times found, %ld different\n", n, hits, bad); return bad != 0;
}
