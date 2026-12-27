// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_header HEADERS_DUMP: gives the headers of the model's dump to dvb_header (compiled by fast.sh) and compares everything it works out
#include "top.cc"
#include <cstdio>
#include <cstdlib>
static long sx(uint32_t v, int b) { return (long)(int32_t)(v << (32 - b)) >> (32 - b); }
int main(int, char** a) {
    cxxrtl_design::p_dvb__header t; FILE* f = fopen(a[1], "r"); long n = 0, bad = 0, most[2] = {0, 0}, cnt[2] = {0, 0}; int search; uint32_t q = 0; static uint32_t mem[2048];
    auto edge = [&]() { t.p_clk.set(false); t.step(); uint32_t ra = t.p_rd__addr.get<uint32_t>(); t.p_clk.set(true); t.step(); q = mem[ra]; t.p_rd__re.set<uint32_t>(q & 511); t.p_rd__im.set<uint32_t>(q >> 9); };
    t.p_rst.set(true); t.p_start.set(false); for (int i = 0; i < 3; i++) edge(); t.p_rst.set(false);
    while (fscanf(f, "%d", &search) == 1) {
        uint32_t base = n * 977 & 2047; for (int k = 0; k < 90; k++) { int re, im; if (fscanf(f, "%d %d", &re, &im) != 2) return 1; mem[(base + k) & 2047] = (re & 511) | (im & 511) << 9; }
        long w[10]; for (long& x : w) if (fscanf(f, "%ld", &x) != 1) return 1;
        t.p_first.set<uint32_t>(base); t.p_search.set(search != 0); t.p_start.set(true); edge(); t.p_start.set(false); long c = 1; while (!t.p_done.get<bool>() && c < 20000) { edge(); c++; }
        long g[10] = { (long)t.p_pls.get<uint32_t>(), (long)t.p_step.get<uint32_t>(), (long)t.p_like.get<uint64_t>(), (long)t.p_power.get<uint32_t>(), sx(t.p_s1__re.get<uint32_t>(), 18), sx(t.p_s1__im.get<uint32_t>(), 18), sx(t.p_s3__re.get<uint32_t>(), 18), sx(t.p_s3__im.get<uint32_t>(), 18), sx(t.p_z__re.get<uint32_t>(), 19), sx(t.p_z__im.get<uint32_t>(), 19) };
        bool e = false; for (int i = 0; i < 10; i++) e |= g[i] != w[i]; if (e && bad++ < 4) { printf("header %ld (search %d):", n, search); for (int i = 0; i < 10; i++) printf(" %ld/%ld", g[i], w[i]); printf("\n"); }
        n++; cnt[search]++; if (c > most[search]) most[search] = c;
    }
    printf("%ld headers searched in %ld clocks, %ld with known frequency in %ld clocks, %ld different\n", cnt[1], most[1], cnt[0], most[0], bad); return bad != 0 || n == 0;
}
