// SPDX-License-Identifier: CERN-OHL-W-2.0
// Reads the 32-bit words of dvb_rx_b210.vhd (baseband frames, their results, readings) and of dvb_soft_b210.vhd (soft bits, which it decodes here); and takes the transport stream packets out of the frames.  Used by the host program and by the simulation.
#pragma once
#include "../../decoder/soft_fec.hpp"
#include <cstdint>
#include <cstdio>
#include <functional>
#include <vector>
struct Words {
    struct Frame { std::vector<uint8_t> bytes; bool ok, header_ok; int fixed, passes, code, number; };
    std::function<void(const Frame&)> frame; uint32_t reading[16] = {}; long cut = 0, frames = 0; std::vector<uint8_t> b; bool whole = false, ended = false; uint32_t number = 0;
    SoftFec fec; std::vector<int8_t> soft; int most_passes = 25, code = 0, bits = 0; uint32_t next = 0; bool open = false; std::function<void(int, int, const std::vector<int8_t>&)> heard;      // heard: every whole frame of soft bits before it is decoded
    void gap() { if (whole || open) cut++; whole = open = false; }              // words have been lost: the rest of this frame is of no use
    void word(uint32_t w) {
        if (w >> 31) {
            if (!open) return; if ((w >> 24 & 127) != next) { gap(); return; } next = (next + 1) & 127; for (int s = 18; s >= 0; s -= 6) soft.push_back(int8_t((w >> s & 63) << 2) >> 2);
            if (int(soft.size()) == SOFT_CODES[code].n) { open = false; frames++; if (heard) heard(code, bits, soft); SoftFec::Result r = fec.decode(code, bits, soft, most_passes); if (frame) frame({ r.bytes, r.ok, r.header_ok, r.fixed, r.passes, code, int(number) }); }
        }
        else if (w >> 28 == 3) { gap(); code = w & 63; bits = w >> 25 & 7; if (code >= SoftFec::CODES || bits < 2 || bits > 5) return; open = true; soft.clear(); next = w >> 8 & 127; number = w >> 16 & 255; }
        else if (w >> 28 == 4) reading[(w >> 24) & 15] = w & 0xFFFFFF;
        else if (w >> 28 == 1) { if (w >> 27 & 1) { gap(); b.clear(); whole = true; ended = false; number = w >> 16 & 255; } else if (whole && (w >> 16 & 255) != number) gap(); if (whole) { b.push_back(w >> 8 & 255); if (w >> 25 & 1) b.push_back(w & 255); ended = w >> 26 & 1; } }
        else if (w >> 28 == 2 && whole) { if (ended && (w & 255) == number) { frames++; if (frame) frame({ b, bool(w >> 27 & 1), bool(w >> 26 & 1), int(w >> 22 & 15), int(w >> 16 & 63), int(w >> 8 & 63), int(w & 255) }); } else cut++; whole = false; }
    }
};
// Transport stream out of baseband frames (EN 302 307 clause 5.1): packets run on from frame to frame, their first byte is the checksum of the packet before.
struct Transport {
    std::function<void(const uint8_t*, bool)> packet; std::vector<uint8_t> b; int last = -1; long good = 0, bad = 0, other = 0;
    static uint8_t crc8(const uint8_t* p, int n) { uint8_t c = 0; while (n--) { c ^= *p++; for (int k = 0; k < 8; k++) c = c & 0x80 ? (c << 1) ^ 0xD5 : c << 1; } return c; }
    // the checksum of a packet comes after it, so a packet waits for the next frame; after a gap nothing follows: then it counts as good, as the frame it came in was right
    void out(bool right) { uint8_t t[188]; t[0] = 0x47; for (int i = 1; i < 188; i++) t[i] = b[i]; if (right) good++; else { bad++; t[1] |= 0x80; } if (packet) packet(t, right); }      // 0x80: the mark for a damaged packet
    void gap() { if (b.size() == 188) out(true); b.clear(); last = -1; }
    void frame(const Words::Frame& f) {
        if (!f.ok || !f.header_ok || f.bytes.size() < 10 || crc8(f.bytes.data(), 9) != f.bytes[9]) { gap(); return; }
        const uint8_t* h = f.bytes.data(); int upl = h[2] << 8 | h[3], dfl = (h[4] << 8 | h[5]) / 8, syncd = h[7] << 8 | h[8]; if ((h[0] & 0xEC) != 0xE0) { other++; gap(); return; }      // only a single transport stream without time stamps (ISSY) and without null packets taken out
        if (upl != 1504 || h[6] != 0x47 || (h[5] & 7) || (syncd != 0xFFFF && (syncd & 7)) || size_t(dfl) + 10 > f.bytes.size()) { gap(); return; }
        if (last >= 0 && ((last + 1) & 255) != f.number) gap();
        last = f.number; const uint8_t *p = h + 10, *e = p + dfl; if (syncd == 0xFFFF) { if (!b.empty()) b.insert(b.end(), p, e); return; }      // no packet begins in this frame
        if (!dfl) return; const int k = syncd / 8; if (k >= dfl) { gap(); return; } if ((b.size() + k) % 188) { gap(); last = f.number; } if (b.empty()) p += k;      // does not fit to what is there: begin again
        b.insert(b.end(), p, e); while (b.size() > 188) { out(crc8(&b[1], 187) == b[188]); b.erase(b.begin(), b.begin() + 188); }
    }
};
