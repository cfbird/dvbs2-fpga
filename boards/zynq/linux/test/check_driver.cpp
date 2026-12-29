// SPDX-License-Identifier: GPL-2.0-only
// Tests dvb_dma.ko on a running Linux with the frames of dvb_test_dma.ko:   check_driver [ROUNDS]     as root, both modules loaded
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <iterator>
#include <poll.h>
#include <random>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>
using Bytes = std::vector<uint8_t>;
static const char* DEV = "/dev/dvb_words"; static const std::string PAR = "/sys/module/dvb_test_dma/parameters/", SYS = "/sys/class/dvb_words/dvb_words/", DRV = "/sys/bus/platform/drivers/dvb_dma/";
static std::vector<Bytes> frames; static int bad = 0; static std::mt19937 rnd(1);
static void check(bool ok, const char* what, long a = 0, long b = 0) { printf("%s %s (%ld, %ld)\n", ok ? "ok  " : "FAIL", what, a, b); fflush(stdout); bad += !ok; }
static bool put(const std::string& f, const std::string& s) { int h = open(f.c_str(), O_WRONLY); if (h < 0) return false; bool r = write(h, s.data(), s.size()) == ssize_t(s.size()); close(h); return r; }
static std::string get(const std::string& f) { std::ifstream i(f); return std::string(std::istreambuf_iterator<char>(i), {}); }
static long stat_of(const char* name) { std::string s = get(SYS + "stats"); size_t i = s.find(name); return i == std::string::npos ? -1 : atol(s.c_str() + i + strlen(name)); }
static void go(int n, int us, int fault = 0) { put(PAR + "fault", std::to_string(fault)); put(PAR + "period_us", std::to_string(us)); put(PAR + "go", std::to_string(n)); }
static void stop() { go(0, 1000); usleep(20000); }
static int find(const Bytes& b, int hint) { for (size_t k = 0; k < frames.size(); k++) { size_t i = (hint + k) % frames.size(); if (frames[i] == b) return int(i); } return -1; }
// Reads n frames, with one read() each or in random pieces.  The lengths tell where a frame ends: a read never goes beyond it.
static bool reading(int h, int n, bool pieces, long& lost, int& at) {
    Bytes b(65536);
    for (int f = 0; f < n; f++) {
        Bytes x; const Bytes* want = nullptr;
        for (;;) {
            size_t ask = pieces ? 1 + rnd() % 9000 : b.size(); ssize_t r = read(h, b.data(), ask);
            if (r < 0) { if (errno == EINTR) continue; printf("     read: %s\n", strerror(errno)); return false; }
            if (!r) return false;
            x.insert(x.end(), b.begin(), b.begin() + r); if (!pieces) break;
            if (!want) { for (size_t k = 0; k < frames.size() && !want; k++) { size_t i = (at + k) % frames.size(); if (frames[i].size() >= x.size() && !memcmp(frames[i].data(), x.data(), x.size()) && x.size() >= 4) want = &frames[i]; } if (!want && x.size() >= 4) return false; }
            if (want && x.size() >= want->size()) break;
        }
        int i = find(x, at); if (i < 0) { printf("     frame %d of %zu bytes is none of ours\n", f, x.size()); return false; }
        lost += (i - at + int(frames.size())) % int(frames.size()); at = (i + 1) % int(frames.size());
    }
    return true;
}
int main(int argc, char** argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 20; std::ifstream f("/lib/firmware/dvb_test.bin", std::ios::binary); uint32_t n;
    while (f.read(reinterpret_cast<char*>(&n), 4)) { Bytes b(n); f.read(reinterpret_cast<char*>(b.data()), n); frames.push_back(b); }
    stop(); int h = open(DEV, O_RDONLY); check(h >= 0 && frames.size() > 8, "device opens; frames in the file", frames.size()); if (h < 0) return 1;
    int second = open(DEV, O_RDONLY); check(second < 0 && errno == EBUSY, "second reader is turned away"); uint8_t c;
    int nb = fcntl(h, F_SETFL, O_NONBLOCK); ssize_t r = read(h, &c, 1); check(!nb && r < 0 && errno == EAGAIN, "nothing there: EAGAIN"); pollfd p{h, POLLIN, 0}; check(poll(&p, 1, 50) == 0, "poll waits");
    go(1, 1000); p.revents = 0; check(poll(&p, 1, 2000) == 1 && (p.revents & POLLIN), "poll reports a frame"); fcntl(h, F_SETFL, 0);
    long lost = 0; int at = 0; bool ok = reading(h, 1, false, lost, at); check(ok, "first frame is right", at, lost);
    long d0 = stat_of("dropped_frames "); lost = 0; go(300, 20000); ok = reading(h, 300, false, lost, at); check(ok && !lost && stat_of("dropped_frames ") == d0, "300 frames, one read each: all right, none lost", lost, stat_of("dropped_frames ") - d0);
    lost = 0; go(200, 40000); ok = reading(h, 200, true, lost, at); check(ok && !lost, "200 frames in random pieces: all right, none lost", lost);
    // Reader asleep: whole frames go, the rest stays right and in order
    d0 = stat_of("dropped_frames "); long ready = stat_of("ready_frames "); go(100, 1000); while (atol(get(PAR + "go").c_str())) usleep(5000); usleep(50000);
    long kept = stat_of("ready_frames "), gone = stat_of("dropped_frames ") - d0; check(ready == 0 && kept + gone == 100 && kept == 12, "reader asleep: 12 frames kept, the others counted as dropped", kept, gone);
    lost = 0; ok = reading(h, int(kept), false, lost, at); at = (at + int(gone)) % int(frames.size()); check(ok && !lost, "the kept ones are the first, in order", lost); go(5, 1000); lost = 0; ok = reading(h, 5, false, lost, at); check(ok && !lost, "after the gap it goes on right", lost);
    d0 = stat_of("dropped_frames "); go(6, 1000); usleep(100000); close(h); h = open(DEV, O_RDONLY); at = (at + 6) % int(frames.size()); check(stat_of("ready_frames ") == 0 && stat_of("dropped_frames ") - d0 == 6, "a new reader starts with new frames"); go(3, 1000); lost = 0; ok = reading(h, 3, false, lost, at); check(ok && !lost, "and gets them right", lost);
    // Transfers without a length, transfers with an error: never given to the reader
    long e0 = stat_of("dma_errors "); go(10, 1000, 1); usleep(100000); go(10, 1000, 2); usleep(100000); check(stat_of("dma_errors ") - e0 == 20 && stat_of("ready_frames ") == 0, "transfers without length or with an error are thrown away", stat_of("dma_errors ") - e0); at = (at + 20) % int(frames.size());
    go(3, 1000); lost = 0; ok = reading(h, 3, false, lost, at); check(ok && !lost, "good ones after them are right", lost);
    check(put(SYS + "control", "0x1904\n") && get(SYS + "control") == "0x00001904\n" && !put(SYS + "control", "0x80000000\n"), "control register: written, read back, wrong bits refused"); stop(); close(h);
    // The device goes away under a reader, again and again
    char link[256] = {}; if (readlink((SYS + "device").c_str(), link, sizeof link - 1) < 0) return 1; std::string name = link; name = name.substr(name.rfind('/') + 1);
    int gone_ok = 0; long total = 0;
    for (int i = 0; i < rounds; i++) {
        h = open(DEV, O_RDONLY); if (h < 0) { printf("     round %d: open: %s\n", i, strerror(errno)); break; }
        std::atomic<long> got{0}; std::atomic<int> how{0}; bool sleepy = i % 3 == 0; go(sleepy ? 0 : -1, 300);
        std::thread t([&] { Bytes b(65536); for (;;) { ssize_t r = read(h, b.data(), b.size()); if (r > 0) { b.resize(r); if (find(b, 0) < 0) { how = -1; return; } b.resize(65536); got++; } else { how = r < 0 && errno == ENODEV ? 1 : -2; return; } } });
        usleep(30000 + rnd() % 50000); bool u = put(DRV + "unbind", name); t.join(); pollfd q{h, POLLIN, 0}; poll(&q, 1, 100); bool pe = q.revents & POLLHUP; close(h); bool b = put(DRV + "bind", name); total += got; gone_ok += u && b && how == 1 && pe; usleep(20000);
    }
    check(gone_ok == rounds, "device taken away under a reader and put back", gone_ok, total); stop();
    h = open(DEV, O_RDONLY); check(h >= 0 && stat_of("inflight_buffers ") == 4, "works afterwards, 4 transfers waiting", stat_of("inflight_buffers ")); close(h);
    printf(bad ? "RESULT: FAIL, %d\n" : "RESULT: PASS\n", bad); return bad != 0;
}
