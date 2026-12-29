// SPDX-License-Identifier: CERN-OHL-W-2.0
// Read the FPGA's little-endian 32-bit word stream and emit MPEG transport packets.
#include "../b210/dvb_words.hpp"
#include <algorithm>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <netdb.h>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <fcntl.h>
#include <unistd.h>

namespace {
int input = -1, output = -1;
bool udp = false, failed = false;
uint64_t words_in = 0, bytes_in = 0, aborted = 0, trailing = 0;
long bad_frames = 0, previous_cut = 0;

void output_packet(const uint8_t* p, bool) {
    if (failed) return;
    if (udp) {
        const ssize_t n = send(output, p, 188, 0);
        if (n != 188 && errno != ECONNREFUSED && errno != ENOBUFS && errno != EAGAIN) { perror("send"); failed = true; }      // nobody listening yet, or the network is full: go on
    } else {
        size_t done = 0;
        while (done < 188) {
            const ssize_t n = write(output, p + done, 188 - done);
            if (n > 0) done += size_t(n);
            else if (n < 0 && errno == EINTR) continue;
            else { perror("write"); failed = true; break; }
        }
    }
}

bool open_udp(const char* address) {
    const char* host = address + 6;
    const char* colon = strrchr(host, ':');
    if (!colon || colon == host || !colon[1]) {
        fprintf(stderr, "UDP output must be udp://HOST:PORT\n"); return false;
    }
    const std::string name(host, colon), service(colon + 1);
    addrinfo hints{}, *list = nullptr;
    hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_DGRAM;
    const int e = getaddrinfo(name.c_str(), service.c_str(), &hints, &list);
    if (e) { fprintf(stderr, "getaddrinfo: %s\n", gai_strerror(e)); return false; }
    for (addrinfo* a = list; a; a = a->ai_next) {
        output = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (output >= 0 && connect(output, a->ai_addr, a->ai_addrlen) == 0) break;
        if (output >= 0) close(output);
        output = -1;
    }
    freeaddrinfo(list);
    if (output < 0) perror("UDP connect");
    return output >= 0;
}
}

int main(int argc, char** argv) {
    if (argc < 2 || argc > 3) {
        fprintf(stderr, "usage: %s INPUT|- [OUTPUT|- | udp://HOST:PORT]\n"
                        "INPUT is a file, pipe, FIFO or device; words are little-endian.\n"
                        "UDP sends one 188-byte transport packet per datagram.\n", argv[0]);
        return 2;
    }
    signal(SIGPIPE, SIG_IGN);
    input = !strcmp(argv[1], "-") ? STDIN_FILENO : open(argv[1], O_RDONLY);
    if (input < 0) { perror(argv[1]); return 1; }
    output = STDOUT_FILENO;
    if (argc == 3 && !strncmp(argv[2], "udp://", 6)) {
        if (!open_udp(argv[2])) return 1;
        udp = true;
    } else if (argc == 3 && strcmp(argv[2], "-")) {
        fprintf(stderr, "OUTPUT must be - or udp://HOST:PORT\n"); return 2;
    }

    Words w; Transport ts;
    ts.packet = output_packet;
    w.frame = [&](const Words::Frame& f) {
        if (!f.ok || !f.header_ok) bad_frames++;
        ts.frame(f);
    };
    const auto start = std::chrono::steady_clock::now();
    auto previous = start; uint64_t previous_words = 0;
    auto report = [&](bool final) {
        const auto now = std::chrono::steady_clock::now();
        const double elapsed = std::chrono::duration<double>(now - start).count();
        const double interval = std::chrono::duration<double>(now - previous).count();
        fprintf(stderr, "%s %.1f s: words %llu (%0.0f/s), frames %ld (bad %ld, cut %ld, abort %llu), packets %ld (bad checksum %ld, other %ld), bytes %llu%s\n",
            final ? "final" : "status", elapsed, (unsigned long long)words_in,
            interval > 0 ? (words_in - previous_words) / interval : 0.0,
            w.frames, bad_frames, w.cut, (unsigned long long)aborted,
            ts.good, ts.bad, ts.other, (unsigned long long)bytes_in,
            trailing ? ", trailing bytes" : "");
        previous = now; previous_words = words_in;
    };

    uint8_t buffer[65536]; size_t pending = 0;
    while (!failed) {
        const auto now = std::chrono::steady_clock::now();
        const int wait_ms = std::max(0, 1000 - int(std::chrono::duration_cast<std::chrono::milliseconds>(now - previous).count()));
        pollfd p{input, POLLIN, 0};
        const int ready = poll(&p, 1, wait_ms);
        if (ready < 0) { if (errno == EINTR) continue; perror("poll"); return 1; }
        if (ready == 0) { report(false); continue; }
        if (p.revents & (POLLERR | POLLNVAL)) { fprintf(stderr, "input poll error\n"); return 1; }
        const ssize_t n = read(input, buffer + pending, sizeof(buffer) - pending);
        if (n < 0) { if (errno == EINTR) continue; perror("read"); return 1; }
        if (n == 0) break;
        bytes_in += uint64_t(n); pending += size_t(n);
        size_t at = 0;
        while (at + 4 <= pending && !failed) {
            const uint32_t word = uint32_t(buffer[at]) | uint32_t(buffer[at + 1]) << 8 |
                                  uint32_t(buffer[at + 2]) << 16 | uint32_t(buffer[at + 3]) << 24;
            at += 4; words_in++;
            if (word >> 28 == 5) { aborted++; w.gap(); ts.gap(); }
            else w.word(word);
            if (w.cut != previous_cut) { ts.gap(); previous_cut = w.cut; }
        }
        if (at) { pending -= at; memmove(buffer, buffer + at, pending); }
        if (std::chrono::duration<double>(std::chrono::steady_clock::now() - previous).count() >= 1) report(false);
    }
    trailing = pending;
    w.gap(); ts.gap(); report(true);
    if (input != STDIN_FILENO) close(input);
    if (udp) close(output);
    return failed || trailing ? 1 : 0;
}
