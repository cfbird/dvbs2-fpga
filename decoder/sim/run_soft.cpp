// SPDX-License-Identifier: CERN-OHL-W-2.0
// run_soft IN OUT [REPEAT]: the decoder in software.  IN: per frame three bytes (code, bits per symbol, most passes), then the soft bits.  OUT: per frame a line: checks hold, BCH right, header right, corrected, passes, bytes
#include "../soft_fec.hpp"
#include <chrono>
#include <cstdio>
#include <cstdlib>
int main(int c, char** v) {
    FILE *f = fopen(v[1], "rb"), *o = fopen(v[2], "w"); if (!f || !o) return 1; SoftFec fec; int rep = c > 3 ? atoi(v[3]) : 1, a, b, m;
    while ((a = fgetc(f)) != EOF && (b = fgetc(f)) != EOF && (m = fgetc(f)) != EOF) { if (a >= SoftFec::CODES) return 1; std::vector<int8_t> x(SOFT_CODES[a].n); if (fread(x.data(), 1, x.size(), f) != x.size()) return 1; SoftFec::Result r = fec.decode(a, b, x, m); const auto t = std::chrono::steady_clock::now(); for (int i = 0; i < rep && c > 3; i++) r = fec.decode(a, b, x, m);
        if (c > 3) { const double s = std::chrono::duration<double>(std::chrono::steady_clock::now() - t).count() / rep; printf("%-13s %d bits per symbol, %2d passes: %7.0f us per frame, %5.1f million symbols per second\n", SOFT_CODES[a].name, b, r.passes, s * 1e6, x.size() / b / s / 1e6); }
        fprintf(o, "%d %d %d %d %d ", r.checks, r.ok, r.header_ok, r.fixed, r.passes); for (uint8_t q : r.bytes) fprintf(o, "%02x", q); fputc('\n', o); }
}
