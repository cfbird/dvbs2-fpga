# Additions to ORI's encoder

For [Open Research Institute's DVB-S2 encoder](https://github.com/OpenResearchInstitute/dvb_fpga). `../get-ori.sh` fetches it and applies the patches; the tests here compare the result with GNU Radio.

**S2X modes** (`patches/s2x-qpsk-8psk.patch`, for 297a5b7): QPSK 13/45, 9/20, 11/20 and 8PSK 23/36, 25/36, 13/18 in normal frames; QPSK 11/45, 4/15, 14/45, 7/15, 8/15, 32/45 and 8PSK 7/15, 8/15, 26/45, 32/45 in short frames. The board wrapper takes the S2X PLS code in its config byte (bit 7 set, bit 0 = pilots); S2 bytes mean what they did. Checked symbol by symbol against GNU Radio: every S2 and S2X mode through the wrapper, with and without pilots, in mixed order, with pauses.

**Dummy frames** (`patches/dummy-frames-on-pr25.patch`, on top of [pull request 25](https://github.com/OpenResearchInstitute/dvb_fpga/pull/25)): every frame has the right 3330 symbols, and the output may pause at any time.
