// SPDX-License-Identifier: CERN-OHL-W-2.0
// Starts the design of selftest.tcl from Linux on the board: stored samples into memory, through the receiver, frames out.  Nothing is transmitted or received by radio.
//   selftest_run SAMPLES.iq FRAMES [ADDRESS] > words.bin        then: dvb_stream words.bin - > out.ts
//   SAMPLES.iq: 16 bit I, 16 bit Q, at most 32 MB.  ADDRESS: 64 MB of memory that Linux does not use, 0x3C000000 if it was started with mem=960M.  Needs root (/dev/mem).
#define _FILE_OFFSET_BITS 64
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>
typedef volatile uint32_t reg;
enum { MM2S_CR = 0x00 / 4, MM2S_SR = 0x04 / 4, MM2S_FROM = 0x18 / 4, MM2S_BYTES = 0x28 / 4, S2MM_CR = 0x30 / 4, S2MM_SR = 0x34 / 4, S2MM_TO = 0x48 / 4, S2MM_BYTES = 0x58 / 4 };      // AXI DMA, PG021
enum { HALTED = 1, IDLE = 2, ERRORS = 0x70, DONE = 0x1000 };
static int mem; static reg *rx, *dma;
static reg* map(uint32_t at, size_t bytes) {
    void* p = mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, mem, off_t(at));
    if (p == MAP_FAILED) { fprintf(stderr, "address %08x: %s\n", at, strerror(errno)); exit(1); }
    return static_cast<reg*>(p);
}
static void barrier() {                                                                 // the memory must have everything before the DMA starts, and the other way round
#if defined(__arm__) || defined(__aarch64__)
    __asm__ volatile("dsb sy" ::: "memory");
#else
    __sync_synchronize();
#endif
}
static void dma_reset() {                                                               // one bit resets both directions
    dma[MM2S_CR] = 4; for (int i = 0; i < 1000 && ((dma[MM2S_CR] | dma[S2MM_CR]) & 4); i++) usleep(10);
    if ((dma[MM2S_CR] | dma[S2MM_CR]) & 4) { fprintf(stderr, "the DMA does not come out of its reset (%08x, %08x)\n", dma[MM2S_CR], dma[S2MM_CR]); exit(1); }
}
static void dma_start(int cr) { dma[cr] = 1; for (int i = 0; i < 100 && (dma[cr + 1] & HALTED); i++) usleep(10); }      // no interrupts: this program asks
static void stop() { rx[0] = 25u << 8; dma_reset(); }
int main(int ac, char** a) {
    if (ac < 3 || atol(a[2]) <= 0) { fprintf(stderr, "usage: %s SAMPLES.iq FRAMES [ADDRESS] > words.bin\n", a[0]); return 2; }
    const long frames = atol(a[2]); const uint32_t base = ac > 3 ? uint32_t(strtoul(a[3], nullptr, 0)) : 0x3C000000u, half = 32u << 20, to = base + half, slot = 0x10000, slots = half / slot;
    FILE* f = fopen(a[1], "rb"); if (!f) { perror(a[1]); return 1; }
    if (isatty(1)) { fprintf(stderr, "the words go to standard output: > words.bin\n"); return 2; }
    mem = open("/dev/mem", O_RDWR | O_SYNC); if (mem < 0) { perror("/dev/mem"); return 1; }
#if defined(__arm__)
    reg* port = map(0xF8008000, 4096);                                                  // set by the boot loader, not by this design: width of the memory port HP0
    if ((port[0] | port[0x14 / 4]) & 1) { fprintf(stderr, "the memory port HP0 is set to 32 bits, the design needs 64 (F8008000, F8008014)\n"); return 1; }
#endif
    rx = map(0x7C460000, 4096); dma = map(0x7C450000, 4096); reg* in = map(base, half); reg* out = map(to, half);
    if (rx[1] >> 24 != 0xD5) { fprintf(stderr, "no receiver at 7C460000 (%08x): is selftest.bit.bin loaded?\n", rx[1]); return 1; }
    // An earlier run may have been broken off: stop everything, then empty the receiver's output, which a restart does not
    rx[0] = 25u << 8 | 1; dma_reset(); dma_start(S2MM_CR);
    for (int i = 0; i < 16; i++) { dma[S2MM_TO] = to; dma[S2MM_BYTES] = slot; usleep(200); if (!(dma[S2MM_SR] & DONE)) break; dma[S2MM_SR] = DONE; }
    dma_reset();
    uint32_t n = 0, w; while (n < half / 4 && fread(&w, 4, 1, f) == 1) in[n++] = w;
    if (!n) { fprintf(stderr, "no samples\n"); return 1; }
    rx[0] = 25u << 8 | 4 | 1; usleep(100); barrier();                                   // 25 passes, enabled, restart
    dma_start(S2MM_CR); dma[S2MM_TO] = to; dma[S2MM_BYTES] = slot;                      // room for the first frame
    dma_start(MM2S_CR); dma[MM2S_FROM] = base; dma[MM2S_BYTES] = n * 4;                 // all samples: at 10 million a second at most 0.84 s
    long got = 0;
    for (; got < frames; got++) {
        uint32_t s, m; int after = 0, all = 0;
        for (;; usleep(200)) {
            s = dma[S2MM_SR]; m = dma[MM2S_SR];
            if ((s | m) & ERRORS) { fprintf(stderr, "DMA error: samples %08x, frames %08x\n", m, s); stop(); return 1; }
            if (s & DONE) break;
            if ((m & (DONE | IDLE)) && ++after > 2000) break;                           // all samples are through, and nothing for 0.4 s
            if (++all > 25000) { fprintf(stderr, "no frame for 5 s, and the samples are not through: %08x\n", m); break; }
        }
        if (!(s & DONE)) break;
        dma[S2MM_SR] = DONE; const uint32_t bytes = dma[S2MM_BYTES], k = uint32_t(got % slots); barrier();
        if (bytes > slot || bytes % 4) { fprintf(stderr, "a frame of %u bytes\n", bytes); stop(); return 1; }
        if (got + 1 < frames) { dma[S2MM_TO] = to + uint32_t((got + 1) % slots) * slot; dma[S2MM_BYTES] = slot; }      // room for the next one
        for (uint32_t i = 0; i < bytes / 4; i++) { w = out[k * (slot / 4) + i]; fwrite(&w, 4, 1, stdout); }
    }
    fprintf(stderr, "%u samples, %ld frames, receiver: %u frames, %u headers, %u of them missed, %u overruns, %u samples lost at the input\n", n, got, rx[0x2C / 4], rx[0x1C / 4], rx[0x20 / 4], rx[0x24 / 4], rx[0x28 / 4]);
    stop(); return got ? 0 : 1;
}
