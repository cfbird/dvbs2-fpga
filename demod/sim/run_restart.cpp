// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_restart BEFORE.i16 SYMBOLS.i16 OUT.llr CLOCKS: dvb_symbols (compiled by fast.sh) hears BEFORE (I/Q pairs), then rst for CLOCKS clocks in the middle of the work, then SYMBOLS from the start
#include "top.cc"
#include <cstdio>
#include <cstdlib>
int main(int, char** a) {
    cxxrtl_design::p_dvb__symbols t; FILE* o = fopen(a[3], "wb"); bool keep = false; long heads = 0;
    auto edge = [&]() {
        t.p_m__ready.set(true); t.p_clk.set(false); t.step(); if (keep && t.p_m__valid.get<bool>()) { int8_t q = (int8_t)(t.p_m__llr.get<uint32_t>() << 2) >> 2; fwrite(&q, 1, 1, o); }
        if (keep && t.p_frame.get<bool>()) heads++; t.p_clk.set(true); t.step(); };
    auto play = [&](const char* name) { FILE* f = fopen(name, "rb"); int16_t s[2]; while (f && fread(s, 4, 1, f) == 1) { t.p_s__re.set<uint32_t>(s[0] & 4095); t.p_s__im.set<uint32_t>(s[1] & 4095); t.p_s__valid.set(true); edge(); t.p_s__valid.set(false); for (int i = 0; i < 63; i++) edge(); } if (f) fclose(f); };
    auto reset = [&](int n) { t.p_rst.set(true); t.p_s__valid.set(false); for (int i = 0; i < n; i++) edge(); t.p_rst.set(false); };
    reset(4); play(a[1]); reset(atoi(a[4])); keep = true; play(a[2]); printf("%ld headers\n", heads); fclose(o);
}
