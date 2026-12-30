// SPDX-License-Identifier: CERN-OHL-W-2.0
// Takes the packets out of baseband frames that carry GSE (Generic Stream Encapsulation, ETSI TS 102 606-1), and puts split ones together again.  Never trusts a length.
#pragma once
#include <cstdint>
#include <cstring>
#include <functional>
#include <vector>
struct Gse {
    // label and data are only there during the call
    struct Packet { uint16_t protocol; const uint8_t* label; int label_size; const uint8_t* data; int size, pieces; };
    std::function<void(const Packet&)> packet; long long frames = 0, packets = 0, bad_header = 0, bad_packet = 0, crc_errors = 0, dropped = 0, padding = 0;
    struct Open { bool on = false; long long frame = 0; size_t total = 0; int label_size = 0, skip = 0, pieces = 0; uint8_t label[6]; std::vector<uint8_t> b; } open[256]; uint32_t t32[256]; uint8_t t8[256];
    Gse() { for (int i = 0; i < 256; i++) { uint32_t c = uint32_t(i) << 24; uint8_t d = uint8_t(i); for (int k = 0; k < 8; k++) { c = c >> 31 ? c << 1 ^ 0x04C11DB7 : c << 1; d = uint8_t(d & 0x80 ? d << 1 ^ 0xD5 : d << 1); } t32[i] = c; t8[i] = d; } }
    static bool generic(const uint8_t* h) { return (h[0] & 0xCC) == 0x40; }        // continuous generic stream, no time stamps, no null packets taken out
    void lost() { frames++; for (auto& o : open) if (o.on && frames - o.frame > 255) { o.on = false; dropped++; } }      // also for a baseband frame that did not arrive
    void give(uint16_t protocol, const uint8_t* label, int label_size, const uint8_t* d, int n, int pieces) { packets++; if (packet) packet({ protocol, label, label_size, d, n, pieces }); }
    void frame(const uint8_t* f, size_t size) {
        lost(); if (size < 10) { bad_header++; return; } uint8_t c = 0; for (int i = 0; i < 9; i++) c = t8[c ^ f[i]];
        const size_t n = (f[4] << 8 | f[5]) / 8; if (c != f[9] || !generic(f) || f[2] || f[3] || (f[5] & 7) || n + 10 > size) { bad_header++; return; }
        const uint8_t *d = f + 10, *end = d + n; uint8_t label[6]; int known = -1;
        while (end - d >= 2) {
            const unsigned w = d[0] << 8 | d[1], S = w >> 15, E = w >> 14 & 1, lt = w >> 12 & 3; int L = w & 4095; if (!(w >> 12)) { padding += end - d; break; }      // S = E = 0 and label type 0: the rest is padding
            const uint8_t* p = d + 2; if (end - p < L) { bad_packet++; break; } d = p + L; const int ll = lt == 0 ? 6 : lt == 1 ? 3 : 0, at = E ? 2 : 4;      // at: where the label begins
            if (!(S && E)) { if (L < (E ? 5 : 1) || (!S && lt != 3)) { bad_packet++; continue; } L--; }
            Open& o = open[S && E ? 0 : *p++];
            if (S) {
                if (L < at + ll || (lt == 3 && known < 0)) { bad_packet++; continue; }
                if (!E) { const int total = p[0] << 8 | p[1]; if (total < 2 + ll || total < L - 2) { bad_packet++; continue; } if (o.on) { o.on = false; dropped++; } }
                if (lt < 2) { memcpy(label, p + at, ll); known = ll; } else if (lt == 2) known = -1;      // "as before" only means a label in the same frame, with no packet without a label in between
                const uint8_t* lab = lt == 3 ? label : p + at; const int size_ = lt == 3 ? known : ll;
                if (E) { give(uint16_t(p[0] << 8 | p[1]), lab, size_, p + 2 + ll, L - 2 - ll, 1); continue; }
                o.on = true; o.frame = frames; o.total = p[0] << 8 | p[1]; o.label_size = size_; memcpy(o.label, lab, size_); o.skip = 4 + ll; o.pieces = 1; o.b.assign(p, p + L); continue;
            }
            if (!o.on) { dropped++; continue; }
            if (o.b.size() + L > o.total + 2 + 4 * E) { o.on = false; dropped++; continue; }
            o.b.insert(o.b.end(), p, p + L); o.pieces++; if (!E) continue;
            o.on = false; uint32_t r = 0xFFFFFFFF; for (uint8_t x : o.b) r = r << 8 ^ t32[r >> 24 ^ x];
            if (o.b.size() != o.total + 6 || r) { crc_errors++; continue; }       // with its own CRC behind it, the CRC of the whole is 0
            give(uint16_t(o.b[2] << 8 | o.b[3]), o.label, o.label_size, o.b.data() + o.skip, int(o.b.size()) - 4 - o.skip, o.pieces);
        }
    }
};
