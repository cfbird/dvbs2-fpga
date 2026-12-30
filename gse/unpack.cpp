// SPDX-License-Identifier: CERN-OHL-W-2.0
// unpack FRAMES.bb BYTES_PER_FRAME [LOST,LOST...|- [whole]]: whole: with the short voice frames made whole again.
// baseband frames in a file -> one line per packet (protocol, label, pieces, contents), counters on the error output.
#include "gse.hpp"
#include "compact.hpp"
#include <cstdio>
#include <cstdlib>
#include <set>
int main(int n, char** a) {
    if (n < 3) { fprintf(stderr, "unpack FRAMES.bb BYTES_PER_FRAME [LOST,LOST...]\n"); return 2; }
    FILE* f = fopen(a[1], "rb"); if (!f) { perror(a[1]); return 1; } std::set<long> lost; if (n > 3 && *a[3] != '-') for (char* p = a[3]; *p;) { lost.insert(strtol(p, &p, 10)); if (*p) p++; }
    static Gse g; static Compact z; const bool whole = n > 4; long k = 0; g.packet = [&](const Gse::Packet& q) { Gse::Packet p = q; if (whole && p.protocol == 0x88B6 && p.size && p.data[0] != 0xC0) { p.data = z.packet(std::vector<uint8_t>(p.data, p.data + p.size).data(), p.size); if (!p.data) return; p.size = 134; p.protocol = 0x88B5; } printf("%ld %04x ", k, p.protocol); for (int i = 0; i < p.label_size; i++) printf("%02x", p.label[i]); printf(" %d ", p.pieces); for (int i = 0; i < p.size; i++) printf("%02x", p.data[i]); putchar('\n'); };
    const size_t K = size_t(atol(a[2])); for (std::vector<uint8_t> b(K);; k++) { const size_t r = fread(b.data(), 1, K, f); if (!r) break; if (lost.count(k)) g.lost(); else g.frame(std::vector<uint8_t>(b.begin(), b.begin() + r).data(), r); }      // a buffer of exact size, so that a memory checker sees every step too far
    fprintf(stderr, "frames %lld packets %lld bad_header %lld bad_packet %lld crc_errors %lld dropped %lld padding %lld waiting %lld wrong %lld\n", g.frames, g.packets, g.bad_header, g.bad_packet, g.crc_errors, g.dropped, g.padding, z.waiting, z.wrong);
}
