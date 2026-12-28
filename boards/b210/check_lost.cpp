// SPDX-License-Identifier: CERN-OHL-W-2.0
// check_lost WORDS TS [seed]: words of the B210 (sim_b210 with WORDS=) read again and again, each time with other pieces missing, with and without a notice from UHD.  Every packet that comes out must be one of those in TS, or carry the mark for a damaged one.
#include "dvb_words.hpp"
#include <cstdlib>
#include <cstring>
#include <random>
#include <set>
#include <string>
int main(int c, char** v) {
    if (c < 3) return 2; std::vector<uint32_t> w; std::set<std::string> sent; long all = 0; char b[188]; FILE *f = fopen(v[1], "rb"), *t = fopen(v[2], "rb"); if (!f || !t) return 2; uint32_t x; while (fread(&x, 4, 1, f) == 1) w.push_back(x); while (fread(b, 188, 1, t) == 1) all++, sent.insert(std::string(b + 1, 187));
    std::mt19937 g(c > 3 ? atoi(v[3]) : 1); long wrong = 0, right = 0, marked = 0, runs = 0, least = 1 << 30; const int LEN[] = {1, 2, 3, 4, 127, 128, 129, 256, 363, 1024, 2040, 4050, 4051, 8192, 16200, 16201};
    for (int notice = 0; notice < 2; notice++) for (int len : LEN) for (int k = 0; k < 12; k++) {
        Words r; Transport tr; long good = 0; tr.packet = [&](const uint8_t* p, bool) { if (p[1] & 128 && !sent.count(std::string((const char*)p + 1, 187))) marked++; else if (sent.count(std::string((const char*)p + 1, 187))) good++; else wrong++; }; r.frame = [&](const Words::Frame& q) { tr.frame(q); };
        const size_t a = g() % w.size(), a2 = g() % w.size(); for (size_t i = 0; i < w.size(); i++) { if ((i >= a && i < a + len) || (i >= a2 && i < a2 + len)) { if (notice && (i == a || i == a2)) { r.gap(); tr.gap(); } continue; } r.word(w[i]); }
        tr.gap(); right += good; least = std::min(least, good); runs++;
    }
    printf("%ld runs with two pieces of 1 to 16201 words missing: %ld packets as sent (at least %ld of %zu in each run), %ld marked as damaged, %ld wrong\n", runs, right, least, size_t(all), marked, wrong); return wrong != 0 || !right;
}
