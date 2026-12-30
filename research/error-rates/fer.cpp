// SPDX-License-Identifier: CERN-OHL-W-2.0
// Frames lost by the decoder (soft_fec.hpp, the same whole numbers as the FPGA) in white noise, with perfect timing, phase and level.
//   fer CASES RESULTS CPUS [level=1e8] [errors=200] [step=0.1] [hours=0] [only=NAME]      CPUS: 0-4,6-10.  Goes on where RESULTS ends.
//   fer CASES check       noise, unprotected bit errors against theory
// Each frame: a stored code word, every bit turned over at random (and turned back in the receiver), so all symbols are equally likely; noise; nearest-point soft bits, 6 bits, with the scale in CASES; LDPC, BCH.
// Batch b of a point always has the same random numbers.  Levels: every curve first with 1,000 frames a point, then 10,000 ..., so there is an answer early and a better one later.
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <pthread.h>
#include <string>
#include <thread>
#include <vector>
#include "soft_fec.hpp"
struct Case { std::string name; int code, bps, most; float scale; double start; std::vector<float> pi, pq; };
struct Pool { int words, n; std::vector<std::vector<uint8_t>> bits; };
static std::vector<Case> cases; static std::map<int, Pool> pools; static std::atomic<bool> stop{false};
struct Rng {      // xoshiro128++, 16 side by side
    static constexpr int W = 16; uint32_t s[4][W];
    explicit Rng(uint64_t seed) { auto mix = [&seed] { uint64_t z = seed += 0x9E3779B97F4A7C15ull; z = (z ^ z >> 30) * 0xBF58476D1CE4E5B9ull; z = (z ^ z >> 27) * 0x94D049BB133111EBull; return z ^ z >> 31; }; for (auto& r : s) for (auto& v : r) v = mix() >> 32; }
    void next(uint32_t* o) { for (int i = 0; i < W; i++) { uint32_t a = s[0][i] + s[3][i]; o[i] = (a << 7 | a >> 25) + s[0][i]; uint32_t t = s[1][i] << 9; s[2][i] ^= s[0][i]; s[3][i] ^= s[1][i]; s[1][i] ^= s[2][i]; s[0][i] ^= s[3][i]; s[2][i] ^= t; s[3][i] = s[3][i] << 11 | s[3][i] >> 21; } }
    void fill(uint32_t* o, size_t n) { size_t i = 0; for (; i + W <= n; i += W) next(o + i); if (i < n) { uint32_t t[W]; next(t); memcpy(o + i, t, (n - i) * 4); } }
};
struct Tally { long frames = 0, lost = 0, refused = 0, wrong = 0, ldpc = 0, bits = 0, passes = 0, next = 0; };      // lost = refused by the BCH code + wrong but called right; ldpc: checks did not hold; bits: wrong data bits in lost frames; next: next batch
struct Bench {
    SoftFec fec; std::vector<uint32_t> r; std::vector<float> ni, nq, yi, yq, m0, m1; std::vector<uint8_t> label, mask; std::vector<int8_t> llr; std::map<int, std::vector<std::vector<uint8_t>>> sent;
    static int place(const SoftCode& c, int bps, int b) { static const int O[3][3] = { {0, 1, 2}, {2, 1, 0}, {1, 0, 2} }; return bps == 3 ? O[c.order][b] : b; }
    void noise(Rng& g, int n, float sigma) {
        r.resize(2 * n); g.fill(r.data(), 2 * n); ni.resize(n); nq.resize(n); const uint32_t *a = r.data(), *b = a + n; float *x = ni.data(), *y = nq.data();
        for (int i = 0; i < n; i++) { const float u = (float(a[i]) + .5f) * 0x1p-32f, v = float(int32_t(b[i])) * (3.14159265358979f * 0x1p-31f), h = sigma * std::sqrt(-2.f * std::log(u)); x[i] = h * std::cos(v); y[i] = h * std::sin(v); }
    }
    // one frame: soft bits as the receiver gets them, symbol by symbol, first bit first
    void channel(const Case& k, const uint8_t* word, double esn0, Rng& g, long* raw = nullptr) {
        const SoftCode& c = SOFT_CODES[k.code]; const int S = c.n / k.bps, M = 1 << k.bps; label.assign(S, 0); mask.resize(S); yi.resize(S); yq.resize(S); llr.resize(c.n);
        for (int b = 0; b < k.bps; b++) { const int from = k.bps == 2 ? b : place(c, k.bps, b) * S, by = k.bps == 2 ? 2 : 1; for (int i = 0; i < S; i++) label[i] = label[i] << 1 | word[from + i * by]; }      // QPSK takes the bits as they come, the others column by column
        std::vector<uint32_t> t(S); g.fill(t.data(), S); for (int i = 0; i < S; i++) { mask[i] = t[i] >> 24 & (M - 1); label[i] ^= mask[i]; }
        const double n0 = std::pow(10, -esn0 / 10); noise(g, S, float(std::sqrt(n0 / 2))); for (int i = 0; i < S; i++) { yi[i] = k.pi[label[i]] + ni[i]; yq[i] = k.pq[label[i]] + nq[i]; }
        m0.assign(size_t(S) * k.bps, 1e9f); m1.assign(size_t(S) * k.bps, 1e9f); std::vector<float> d(S);
        for (int m = 0; m < M; m++) { const float a = k.pi[m], e = k.pq[m]; for (int i = 0; i < S; i++) d[i] = (yi[i] - a) * (yi[i] - a) + (yq[i] - e) * (yq[i] - e); for (int b = 0; b < k.bps; b++) { float* q = (m >> (k.bps - 1 - b) & 1 ? m1 : m0).data() + size_t(b) * S; for (int i = 0; i < S; i++) q[i] = std::min(q[i], d[i]); } }
        const float f = float(k.scale / n0); for (int b = 0; b < k.bps; b++) { const float *p = m0.data() + size_t(b) * S, *q = m1.data() + size_t(b) * S; for (int i = 0; i < S; i++) { float L = std::min(31.f, std::max(-31.f, std::nearbyint((q[i] - p[i]) * f))); const int turned = mask[i] >> (k.bps - 1 - b) & 1; llr[size_t(i) * k.bps + b] = int8_t(turned ? -L : L); if (raw) *raw += (q[i] < p[i]) != (label[i] >> (k.bps - 1 - b) & 1); } }
    }
    const std::vector<uint8_t>& answer(const Case& k, int w) {      // the bytes this word stands for: decoded without noise
        auto& v = sent[k.code]; const Pool& p = pools[k.code]; if (v.empty()) for (auto& x : p.bits) { std::vector<int8_t> q(p.n); for (int i = 0; i < p.n; i++) q[i] = x[i] ? -20 : 20; auto o = fec.decode(k.code, 1, q); if (!o.checks || !o.ok || o.fixed) { fprintf(stderr, "bad code word, %s\n", k.name.c_str()); exit(1); } v.push_back(o.bytes); } return v[w];
    }
    Tally batch(int ci, int point, double esn0, long b, int frames) {
        const Case& k = cases[ci]; Rng g((uint64_t(ci + 1) << 48) ^ (uint64_t(point + 500) << 36) ^ uint64_t(b) * 0x100000001B3ull); Tally t; const Pool& p = pools[k.code];
        for (int i = 0; i < frames; i++) {
            const int w = (b * frames + i) % p.words; const auto& want = answer(k, w); channel(k, p.bits[w].data(), esn0, g); auto o = fec.decode(k.code, k.bps, llr, k.most); t.frames++; t.passes += o.passes; t.ldpc += !o.checks; const bool same = o.bytes == want;
            if (!o.ok) t.refused++; else if (!same) t.wrong++; if (!o.ok || !same) { t.lost++; for (size_t j = 0; j < want.size(); j++) t.bits += __builtin_popcount(want[j] ^ o.bytes[j]); }
        }
        return t;
    }
};
static bool load(const char* name) {      // written by cases.py
    FILE* f = fopen(name, "rb"); if (!f) return false; auto u = [f] { int32_t v = 0; if (fread(&v, 4, 1, f) != 1) exit(2); return v; }; auto x = [f] { float v = 0; if (fread(&v, 4, 1, f) != 1) exit(2); return v; };
    for (int n = u(); n--;) { const int code = u(), w = u(), len = u(); Pool& p = pools[code]; p.words = w; p.n = len; for (int i = 0; i < w; i++) { std::vector<uint8_t> a(len / 8), b(len); if (fread(a.data(), 1, a.size(), f) != a.size()) return false; for (int j = 0; j < len; j++) b[j] = a[j / 8] >> (7 - j % 8) & 1; p.bits.push_back(b); } }
    for (int n = u(); n--;) { Case c; char s[48]; if (fread(s, 1, 48, f) != 48) return false; c.name = s; c.code = u(); c.bps = u(); c.most = u(); c.scale = x(); c.start = x(); for (int i = 0; i < 1 << c.bps; i++) { c.pi.push_back(x()); c.pq.push_back(x()); } cases.push_back(c); }
    fclose(f); return true;
}
static int check() {
    Bench z; Rng g(7); const int n = 1 << 20; double s[5] = {}, big = 0, exact[4] = { .3173105, .0455003, .0026998, 6.334e-5 }, tail[4] = {}; const int R = 200; double cross = 0;
    for (int r = 0; r < R; r++) { z.noise(g, n, 1); for (int i = 0; i < n; i++) { for (double v : { double(z.ni[i]), double(z.nq[i]) }) { s[1] += v; s[2] += v * v; s[4] += v * v * v * v; big = std::max(big, std::fabs(v)); for (int k = 0; k < 4; k++) tail[k] += std::fabs(v) > k + 1; } cross += double(z.ni[i]) * z.nq[i]; } }
    const double N = 2. * n * R; printf("noise, %.0f values: mean %.1e, power %.5f, 4th power %.4f (3), I times Q %.1e, largest %.2f\n", N, s[1] / N, s[2] / N, s[4] / N, 2 * cross / N, big); for (int k = 0; k < 4; k++) printf("  beyond %d sigma: %.4e, exact %.4e\n", k + 1, tail[k] / N, exact[k]);
    std::map<int, bool> done; for (const Case& k : cases) { if (done[k.bps] || k.name.find("normal") == std::string::npos) continue; done[k.bps] = true; const double e = k.bps == 2 ? 7 : k.bps == 3 ? 12 : k.bps == 4 ? 16 : 19; long raw = 0, tot = 0; Rng h(9); for (int i = 0; i < 3000; i++) { z.channel(k, pools[k.code].bits[i % pools[k.code].words].data(), e, h, &raw); tot += SOFT_CODES[k.code].n; }
        double P = 0; const int M = 1 << k.bps; double pw = 0; for (int i = 0; i < M; i++) pw += (k.pi[i] * k.pi[i] + k.pq[i] * k.pq[i]) / M; const double n0 = std::pow(10, -e / 10); for (int i = 0; i < M; i++) for (int j = 0; j < M; j++) if (i != j) P += __builtin_popcount(i ^ j) * .5 * std::erfc(std::sqrt((std::pow(k.pi[i] - k.pi[j], 2) + std::pow(k.pq[i] - k.pq[j], 2)) / n0) / 2) / M / k.bps;
        printf("%s at %.0f dB: mean power %.6f, unprotected bits wrong %.4e, union bound %.4e\n", k.name.c_str(), e, pw, double(raw) / tot, P); }
    int bad = 0; for (size_t c = 0; c < cases.size(); c++) { Tally t = z.batch(c, 80, cases[c].start + 4, 1, 64); if (t.lost) bad++; if (t.lost || t.ldpc) printf("%s: 4 dB above the first point %ld of 64 frames lost, %ld with LDPC checks open\n", cases[c].name.c_str(), t.lost, t.ldpc); } printf("%zu modes, strong signal: %d with losses\n", cases.size(), bad);
    return bad;
}
int main(int ac, char** av) {
    if (ac < 3 || !load(av[1])) { fprintf(stderr, "fer CASES RESULTS CPUS [key=value ..] | fer CASES check\n"); return 1; } if (!strcmp(av[2], "check")) return check(); if (ac < 4) return 1;
    auto par = [&](const char* k, double d) { for (int i = 4; i < ac; i++) if (!strncmp(av[i], k, strlen(k)) && av[i][strlen(k)] == '=') return atof(av[i] + strlen(k) + 1); return d; }; const double top = par("level", 1e8), step = par("step", .1), hours = par("hours", 0); const long enough = long(par("errors", 200));
    const char* only = ""; for (int i = 4; i < ac; i++) if (!strncmp(av[i], "only=", 5)) only = av[i] + 5;
    std::vector<int> cpus; for (char *p = av[3]; *p;) { int a = strtol(p, &p, 10), b = a; if (*p == '-') b = strtol(p + 1, &p, 10); while (a <= b) cpus.push_back(a++); if (*p == ',') p++; else if (*p) return 1; }
    signal(SIGTERM, [](int) { stop = true; }); signal(SIGINT, [](int) { stop = true; }); std::vector<std::map<int, Tally>> T(cases.size()); std::map<std::string, int> index; for (size_t i = 0; i < cases.size(); i++) index[cases[i].name] = i;
    if (FILE* f = fopen(av[2], "r")) { char s[64], l[400]; int p; double e; Tally t; double mp; while (fgets(l, sizeof l, f)) if (sscanf(l, "%63[^,],%d,%lf,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%lf,%ld", s, &p, &e, &t.frames, &t.lost, &t.refused, &t.wrong, &t.ldpc, &t.bits, &t.passes, &mp, &t.next) == 12 && index.count(s)) T[index[s]][p] = t; fclose(f); }
    auto at = [&](int c, int p) { return cases[c].start + p * step; }; std::mutex mu; std::vector<std::map<int, long>> busy(cases.size()); long level = 1000; const auto t0 = std::chrono::steady_clock::now(); long total = 0;
    auto save = [&] { const std::string n = std::string(av[2]) + ".new"; FILE* f = fopen(n.c_str(), "w"); if (!f) return; fprintf(f, "case,point,esn0_db,frames,lost,refused,wrong_called_right,ldpc_failed,wrong_bits_in_lost,passes,mean_passes,next_batch\n"); for (size_t c = 0; c < cases.size(); c++) for (auto& [p, t] : T[c]) if (t.frames) fprintf(f, "%s,%d,%.3f,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%.3f,%ld\n", cases[c].name.c_str(), p, at(c, p), t.frames, t.lost, t.refused, t.wrong, t.ldpc, t.bits, t.passes, double(t.passes) / t.frames, t.next); fclose(f); rename(n.c_str(), av[2]); };
    // the next piece of work: lowest level first, in it case by case, in a case from low to high Es/N0.  A curve goes down to where more than half is lost and up to the first point with fewer than 3 lost at this level
    auto pick = [&](int& ci, int& pt, long& b) {
        for (; level <= long(top); level *= 10) { bool open = false;
            for (size_t c = 0; c < cases.size(); c++) { if (cases[c].name.find(only) == std::string::npos) continue; int lo = 0; while (T[c].count(lo) && T[c][lo].frames >= 200 && T[c][lo].lost * 2 < T[c][lo].frames && lo > -400) lo--;
                for (int p = lo; at(c, p) < cases[c].start + 5; p++) { Tally& t = T[c][p]; if (t.lost >= enough || t.frames >= level) { if (t.frames >= level && t.lost < 3) break; continue; } open = true; if (t.frames + busy[c][p] < level) { ci = c; pt = p; b = t.next++; return true; } if (t.lost * 100 < t.frames) break; } }      // wait for the running batches before going further up
            if (open) return false; printf("level %ld done after %.2f h\n", level, std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() / 3600); fflush(stdout); save(); }
        stop = true; return false; };
    std::vector<std::thread> W; for (int cpu : cpus) W.emplace_back([&, cpu] {
        cpu_set_t s; CPU_ZERO(&s); CPU_SET(cpu, &s); if (pthread_setaffinity_np(pthread_self(), sizeof s, &s)) fprintf(stderr, "cpu %d: not allowed\n", cpu); Bench z;
        while (!stop) { int c, p; long b; bool got; { std::lock_guard<std::mutex> g(mu); got = pick(c, p, b); if (got) busy[c][p] += SOFT_CODES[cases[c].code].n > 20000 ? 50 : 200; } if (!got) { std::this_thread::sleep_for(std::chrono::milliseconds(20)); continue; }
            const int F = SOFT_CODES[cases[c].code].n > 20000 ? 50 : 200; Tally r = z.batch(c, p, at(c, p), b, F); std::lock_guard<std::mutex> g(mu); Tally& t = T[c][p]; busy[c][p] -= F; t.frames += r.frames; t.lost += r.lost; t.refused += r.refused; t.wrong += r.wrong; t.ldpc += r.ldpc; t.bits += r.bits; t.passes += r.passes; total += r.frames; } });
    for (int i = 1; !stop; i++) { std::this_thread::sleep_for(std::chrono::seconds(1)); const double h = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() / 3600; if (hours > 0 && h >= hours) stop = true; if (i % 30 == 0) { std::lock_guard<std::mutex> g(mu); save(); } if (i % 600 == 0) { std::lock_guard<std::mutex> g(mu); printf("%.2f h, level %ld, %ld frames, %.0f a second\n", h, level, total, total / h / 3600); fflush(stdout); } }
    for (auto& w : W) w.join(); save(); printf("stopped after %ld frames, %.1f s\n", total, std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count());
    return 0;
}
