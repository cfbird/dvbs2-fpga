# Programs for the error rates

They need `decoder/soft_fec.hpp` of this repository, g++ on Linux, and for the first step Python with NumPy and GNU Radio.

```sh
cd research/error-rates
g++ -O3 -march=native -std=c++17 -pthread -I../../decoder -o fer fer.cpp
g++ -O3 -march=native -std=c++17 -pthread -I../../decoder -o sweep sweep.cpp
python3 cases.py cases.bin               # 68 modes; with scale=3 all with the same scale, with passes=50 up to 50 passes
./fer cases.bin check                    # noise and bit errors against theory
./fer cases.bin fer.csv 0-11             # processors 0 to 11; runs for days, goes on where it was stopped
python3 table.py fer.csv                 # Es/N0 where 1 frame in 100, 1,000 ... is lost
```

`fer.csv` is what `fer` has counted so far, `fer-old-decoder.csv` the same for the decoder with 8-bit totals and 3 steps for all modes. `fer-qpsk-1-4-50-passes.csv` is long QPSK 1/4 with up to 50 passes. `scale-sweep.csv` is what `sweep` wrote: the Es/N0 in dB at which one frame in 100 is lost, for ten scales of the soft bits (first line), 25 passes, all scales with the same noise. `scale-sweep-10-passes.csv` is the same for 10 passes.
