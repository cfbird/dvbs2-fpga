// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_front IN(16-bit I/Q) OUT FCW GAP: drives dvb_front compiled by fast.sh
#include "top.cc"
#include <cstdio>
#include <cstdlib>
int main(int ac, char** a) {
    cxxrtl_design::p_dvb__front t; FILE* f = fopen(a[1], "rb"); FILE* o = fopen(a[2], "w"); int gap = atoi(a[4]), leak = ac > 5 ? atoi(a[5]) : 0; t.p_fcw.set<uint32_t>((uint32_t)atoi(a[3])); t.p_leak.set(leak != 0); int16_t s[2]; long clk = 0, n = 0; int wait = 0; bool have = false, end = false;
    auto edge = [&]() { t.p_clk.set(false); t.step(); if (t.p_m__valid.get<bool>()) { int x = t.p_m__re.get<uint32_t>(), y = t.p_m__im.get<uint32_t>(); fprintf(o, "%d %d\n", (x ^ 2048) - 2048, (y ^ 2048) - 2048); } bool r = t.p_s__ready.get<bool>(); t.p_clk.set(true); t.step(); clk++; return r; };
    t.p_rst.set(true); t.p_s__valid.set(false); edge(); edge(); t.p_rst.set(false);
    for (int tail = 0; tail < 300;) {
        if (!have && !end) { if (fread(s, 4, 1, f) == 1) { have = true; n++; wait = gap ? n * 7919 % (gap + 1) : 0; } else end = true; }
        bool v = have && wait == 0; t.p_s__valid.set(v); t.p_s__re.set<uint32_t>((uint16_t)s[0]); t.p_s__im.set<uint32_t>((uint16_t)s[1]); bool r = edge(); if (wait) wait--; else if (v && r) have = false; if (end) tail++;
    }
    printf("%ld samples in %ld clocks\n", n, clk);
}
