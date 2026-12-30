// SPDX-License-Identifier: CERN-OHL-W-2.0
// Makes whole Opulent Voice frames out of the short ones of compact.py: see there for the packets.
#pragma once
#include <cstdint>
#include <cstring>
struct Compact {
    struct Channel { bool on = false; uint8_t v = 0, head[12], h[40]; uint16_t seq = 0; } c[64]; long long waiting = 0, wrong = 0; uint8_t out[134];
    static uint16_t crc16(uint16_t r, const uint8_t* p, int n) { while (n--) { r = uint16_t(r ^ *p++ << 8); for (int k = 0; k < 8; k++) r = uint16_t(r & 0x8000 ? r << 1 ^ 0x1021 : r << 1); } return r; }
    static int two(const uint8_t* p) { return p[0] << 8 | p[1]; }
    static void put(uint8_t* p, unsigned v) { p[0] = uint8_t(v >> 8); p[1] = uint8_t(v); }
    static bool open(const uint8_t* b, uint8_t* d) {      // 122 bytes of COBS -> 120 bytes; false if it is not exactly one packet of that size
        if (b[121]) return false;
        int n = 0; for (int i = 0; i < 121; ) { const int k = b[i++]; if (!k || i + k - 1 > 121) return false; for (int j = 1; j < k; j++) { if (!b[i]) return false; d[n++] = b[i++]; } if (i < 121) d[n++] = 0; } return n == 120;
    }
    static void close(const uint8_t* d, uint8_t* b) { int at = 0, k = 1; for (int i = 0; i < 120; i++) { if (d[i]) { b[at + k] = d[i]; k++; } else { b[at] = uint8_t(k); at += k; k = 1; } } b[at] = uint8_t(k); b[121] = 0; }
    // -> 134 bytes, good until the next call, or nullptr
    const uint8_t* packet(const uint8_t* p, int n) {
        if (n == 136 && p[0] >> 6 == 2) {
            uint8_t d[120]; const uint8_t* f = p + 2; if (p[1] < 2 && open(f + 12, d) && d[0] == 0x45 && d[9] == 17) { Channel& x = c[p[0] & 63]; x.on = true; x.v = p[1]; memcpy(x.head, f, 12); memcpy(x.h, d, 40); x.seq = uint16_t(two(d + 30)); }
            memcpy(out, f, 134); return out;
        }
        if (n != 84 || p[0] >> 7) { wrong++; return nullptr; }
        Channel& x = c[p[0] & 63]; if (!x.on || x.v != p[0] >> 6) { waiting++; return nullptr; }
        const uint16_t seq = uint16_t(x.seq + uint8_t(p[3] - x.seq)); const int16_t k = int16_t(seq - two(x.h + 30)); uint8_t d[120]; memcpy(d, x.h, 40); memcpy(d + 40, p + 4, 80);
        put(d + 4, unsigned(two(d + 4) + k)); put(d + 10, 0); uint32_t s = 0; for (int i = 0; i < 20; i += 2) s += two(d + i); s = (s & 0xFFFF) + (s >> 16); s += s >> 16; put(d + 10, ~s);
        const uint32_t t = (uint32_t(two(d + 32)) << 16 | two(d + 34)) + uint32_t(1920 * k); put(d + 30, seq); put(d + 32, t >> 16); put(d + 34, t & 0xFFFF);
        if (crc16(crc16(0xFFFF, x.head, 12), d, 40) != two(p + 1)) { wrong++; return nullptr; }
        x.seq = seq; memcpy(out, x.head, 12); close(d, out + 12); return out;
    }
};
