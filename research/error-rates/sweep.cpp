// SPDX-License-Identifier: CERN-OHL-W-2.0
// Es/N0 at which 1 frame in 100 is lost, for several scales of the soft bits:  sweep CASES START.csv THREADS OUT.csv scale..      START.csv: mode,Es/N0 to begin with
// All scales see the same noise.  Steps of 0.1 dB from the start, up or down, until 1 in 100 lies between two points; straight line on a logarithmic scale.
#define main fer_main
#include "fer.cpp"
#undef main
int main(int ac, char** av) {
    if (ac < 6 || !load(av[1])) return 1; std::map<std::string, double> st; { FILE* f = fopen(av[2], "r"); char l[200]; while (f && fgets(l, sizeof l, f)) if (char* c = strrchr(l, ',')) { *c = 0; st[l] = atof(c + 1); } if (f) fclose(f); } const int th = atoi(av[3]); FILE* out = fopen(av[4], "a"); std::vector<double> sc; for (int i = 5; i < ac; i++) sc.push_back(atof(av[i]));
    std::vector<Bench> Z(th); const auto base = cases; const char *mp = getenv("MOST"), *mf = getenv("TIMES"); const int most = mp ? atoi(mp) : 0, times = mf ? atoi(mf) : 1;
    for (size_t c = 0; c < cases.size(); c++) { if (!st.count(cases[c].name)) continue; const bool shrt = SOFT_CODES[cases[c].code].n < 20000; const int F = shrt ? 100 : 25, nb = (shrt ? 60 : 80) * times; if (most) cases[c].most = most; std::string line = cases[c].name;
        for (double s : sc) { cases[c].scale = s; std::map<int, Tally> R; auto run = [&](int k) { if (R.count(k)) return; Tally t; std::atomic<int> next{0}; std::mutex mu; std::vector<std::thread> W; for (int i = 0; i < th; i++) W.emplace_back([&, i] { cpu_set_t q; CPU_ZERO(&q); CPU_SET(i, &q); pthread_setaffinity_np(pthread_self(), sizeof q, &q); for (int b; (b = next++) < nb;) { Tally r = Z[i].batch(c, 200, st[cases[c].name] + k * .1, b, F); std::lock_guard<std::mutex> g(mu); t.frames += r.frames; t.lost += r.lost; } }); for (auto& w : W) w.join(); R[k] = t; };
            auto q = [&](int k) { return (R[k].lost + .3) / R[k].frames; }; int k = 0; run(0); double at = 99; if (q(0) > .01) { while (k < 15 && (run(k + 1), q(k + 1) > .01)) k++; } else { do { k--; run(k); } while (k > -12 && q(k) <= .01); } if (q(k) > .01 && R.count(k + 1) && q(k + 1) <= .01) at = st[cases[c].name] + .1 * (k + (std::log(q(k)) - std::log(.01)) / (std::log(q(k)) - std::log(q(k + 1)))); char b[40]; snprintf(b, sizeof b, ",%.3f", at); line += b; }
        cases[c] = base[c]; printf("%s\n", line.c_str()); fflush(stdout); fprintf(out, "%s\n", line.c_str()); fflush(out); }
}
