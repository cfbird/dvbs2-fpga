// SPDX-License-Identifier: CERN-OHL-W-2.0
// CXXRTL testbench for boards/zynq/dvb_axis.vhd:
//   - Independent async sample clock s_axis_aclk (e.g. 30.72 MHz) vs aclk (100 MHz), non-integer ratio
//   - ADI util_cpack I/Q order on s_axis_tdata: I = [15:0], Q = [31:16]
//   - AXI4-Lite control writes (staggered AW/W and simultaneous) and status reads
//   - Periodic m_axis_tready backpressure stalls, TLAST-per-frame verification
//   - Parses m_axis_tdata with boards/b210/dvb_words.hpp (works for both SOFT_MODE=true and false)
// Usage: sim_axis SAMPLES.iq OUT.txt ACLK_PER_SAMP_x100 PASSES [TS.bin [SOFT.bin]]
#include "top.cc"
#include "../b210/dvb_words.hpp"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdlib>

int main(int ac, char** a) {
    if (ac < 5) { fprintf(stderr, "usage: %s SAMPLES OUT PER_x100 PASSES [TS [SOFT]]\n", a[0]); return 2; }
    cxxrtl_design::p_dvb__axis dut;
    FILE* f = fopen(a[1], "rb"); assert(f);
    FILE* o = fopen(a[2], "w"); assert(o);
    FILE* ts = ac > 5 ? fopen(a[5], "wb") : nullptr;
    FILE* so = ac > 6 ? fopen(a[6], "wb") : nullptr;
    const long per_x100 = atol(a[3]);     // aclk cycles per input sample * 100
    const int passes = atoi(a[4]);

    Words w; Transport tr;
    w.most_passes = passes;
    long tlast_seen = 0, frames_before_tlast = 0, tlast_mismatch = 0, tkeep_bad = 0, words_out = 0;
    long aclk_n = 0, sclk_n = 0, n_sent = 0, tail = 0;
    tr.packet = [&](const uint8_t* p, bool) { if (ts) fwrite(p, 1, 188, ts); };
    w.heard = [&](int, int, const std::vector<int8_t>& x) { if (so) fwrite(x.data(), 1, x.size(), so); };
    w.frame = [&](const Words::Frame& g) {
        fprintf(o, "%d %d %d %d %d %ld ", g.code, g.ok, g.header_ok, g.fixed, g.passes, aclk_n);
        for (uint8_t b : g.bytes) fprintf(o, "%02x", b);
        fputc('\n', o);
        tr.frame(g);
    };

    auto eval = [&]() { dut.step(); };
    // Non-integer clock ratio: aclk = 100.00 MHz (period = 10000 ps), s_axis_aclk = 30.72 MHz (period = 32552 ps)
    const uint64_t A_HALF = 5000, S_HALF = 16276;
    uint64_t next_a = A_HALF, next_s = S_HALF;
    bool aclk_v = false, sclk_v = false;

    // AXI4-Lite helper state (driven on aclk)
    enum AxiState { AXI_IDLE, AXI_WR_AW, AXI_WR_W, AXI_WR_B, AXI_RD_AR, AXI_RD_R };
    AxiState ax_st = AXI_IDLE;
    uint32_t ax_addr = 0, ax_wdata = 0, ax_rdata = 0;
    bool ax_done = false, ax_stagger = false;

    auto start_axi_wr = [&](uint32_t addr, uint32_t val, bool stagger) {
        ax_addr = addr; ax_wdata = val; ax_stagger = stagger; ax_done = false;
        ax_st = stagger ? AXI_WR_AW : AXI_WR_W;
    };
    auto start_axi_rd = [&](uint32_t addr) {
        ax_addr = addr; ax_done = false; ax_st = AXI_RD_AR;
    };

    // Init signals
    dut.p_aclk.set(false); dut.p_aresetn.set(false);
    dut.p_s__axis__aclk.set(false); dut.p_s__axis__aresetn.set(false);
    dut.p_s__axis__tvalid.set(false); dut.p_s__axis__tdata.set<uint32_t>(0);
    dut.p_m__axis__tready.set(true);
    dut.p_s__axi__awvalid.set(false); dut.p_s__axi__wvalid.set(false); dut.p_s__axi__bready.set(false);
    dut.p_s__axi__arvalid.set(false); dut.p_s__axi__rready.set(false);
    dut.p_s__axi__wstrb.set<uint32_t>(0xF);
    eval();

    bool end_in = false;
    double samp_acc = 0.0;
    // s_axis_aclk cycles per sample = per_x100 / 100.0 * (A_HALF / S_HALF)
    const double sclk_per_samp = (per_x100 / 100.0) * (double(A_HALF) / double(S_HALF));
    int16_t iq[2] = {0, 0};
    bool s_pend = false;

    // Phase state machine for AXI4-Lite verification before/after stream
    int phase = 0;
    uint32_t id_reg = 0, ctrl_rb = 0;
    uint32_t regs[13] = {};
    int reg_idx = 0;

    while (phase < 10) {
        const bool do_a = next_a <= next_s;
        if (do_a) {
            next_a += A_HALF;
            aclk_v = !aclk_v;
            if (!aclk_v) {
                // Falling edge of aclk: update aclk-domain inputs before next rising edge
                dut.p_aresetn.set(aclk_n >= 10);
                // Periodic DMA backpressure stall: deassert tready 3 of every 19 cycles during stream
                bool m_rdy = (phase < 4) ? true : ((aclk_n % 19) >= 3);
                dut.p_m__axis__tready.set(m_rdy);

                // AXI4-Lite sequencer
                dut.p_s__axi__awvalid.set(false); dut.p_s__axi__wvalid.set(false);
                dut.p_s__axi__bready.set(false);  dut.p_s__axi__arvalid.set(false);
                dut.p_s__axi__rready.set(false);
                if (aclk_n >= 20 && phase == 0) { start_axi_rd(0x04); phase = 1; }
                else if (phase == 1 && ax_done) { id_reg = ax_rdata; start_axi_wr(0x00, (uint32_t(passes) << 8) | 0x5, true); phase = 2; } // soft_rst + enable + passes, staggered AW->W
                else if (phase == 2 && ax_done) { start_axi_rd(0x00); phase = 3; }
                else if (phase == 3 && ax_done) { ctrl_rb = ax_rdata; phase = 4; }
                else if (phase == 4 && tail >= 40000) { reg_idx = 0; start_axi_rd(0x00); phase = 5; }
                else if (phase == 5 && ax_done) {
                    regs[reg_idx++] = ax_rdata;
                    if (reg_idx < 13) start_axi_rd(reg_idx * 4);
                    else phase = 10;
                }

                if (ax_st == AXI_WR_AW) { dut.p_s__axi__awaddr.set<uint32_t>(ax_addr); dut.p_s__axi__awvalid.set(true); }
                else if (ax_st == AXI_WR_W) {
                    if (!ax_stagger) { dut.p_s__axi__awaddr.set<uint32_t>(ax_addr); dut.p_s__axi__awvalid.set(true); }
                    dut.p_s__axi__wdata.set<uint32_t>(ax_wdata); dut.p_s__axi__wstrb.set<uint32_t>(0xF); dut.p_s__axi__wvalid.set(true);
                } else if (ax_st == AXI_WR_B) { dut.p_s__axi__bready.set(true); }
                else if (ax_st == AXI_RD_AR) { dut.p_s__axi__araddr.set<uint32_t>(ax_addr); dut.p_s__axi__arvalid.set(true); }
                else if (ax_st == AXI_RD_R) { dut.p_s__axi__rready.set(true); }

                dut.p_aclk.set(false); eval();
            } else {
                // Sample outputs just before rising edge of aclk
                if (dut.p_aresetn.get<bool>()) {
                    if (dut.p_m__axis__tvalid.get<bool>() && dut.p_m__axis__tready.get<bool>()) {
                        uint32_t q = dut.p_m__axis__tdata.get<uint32_t>();
                        bool tl = dut.p_m__axis__tlast.get<bool>();
                        uint32_t tk = dut.p_m__axis__tkeep.get<uint32_t>();
                        if (tk != 0xF) tkeep_bad++;
                        long f0 = w.frames;
                        w.word(q);
                        words_out++;
                        if (tl) {
                            tlast_seen++;
                            if ((q >> 28) != 5 && w.frames != f0 + 1) tlast_mismatch++;
                        } else if (w.frames != f0) {
                            tlast_mismatch++;
                        }
                    }
                    // Advance AXI4-Lite handshakes
                    if (ax_st == AXI_WR_AW && dut.p_s__axi__awready.get<bool>()) ax_st = AXI_WR_W;
                    else if (ax_st == AXI_WR_W && dut.p_s__axi__wready.get<bool>() && (ax_stagger || dut.p_s__axi__awready.get<bool>())) ax_st = AXI_WR_B;
                    else if (ax_st == AXI_WR_B && dut.p_s__axi__bvalid.get<bool>()) { ax_st = AXI_IDLE; ax_done = true; }
                    else if (ax_st == AXI_RD_AR && dut.p_s__axi__arready.get<bool>()) ax_st = AXI_RD_R;
                    else if (ax_st == AXI_RD_R && dut.p_s__axi__rvalid.get<bool>()) { ax_rdata = dut.p_s__axi__rdata.get<uint32_t>(); ax_st = AXI_IDLE; ax_done = true; }
                }
                dut.p_aclk.set(true); eval(); aclk_n++;
            }
        } else {
            next_s += S_HALF;
            sclk_v = !sclk_v;
            if (!sclk_v) {
                dut.p_s__axis__aresetn.set(sclk_n >= 4);
                if (phase >= 4 && aclk_n > 200) {
                    if (!s_pend) {
                        samp_acc += 1.0;
                        if (samp_acc >= sclk_per_samp) {
                            samp_acc -= sclk_per_samp;
                            if (end_in || fread(iq, 4, 1, f) != 1) { end_in = true; tail++; iq[0] = iq[1] = 0; }
                            else n_sent++;
                            s_pend = true;
                        }
                    }
                }
                // ADI util_cpack order: I = [15:0], Q = [31:16]
                uint32_t word_iq = (uint32_t)(uint16_t)iq[1] << 16 | (uint16_t)iq[0];
                dut.p_s__axis__tvalid.set(s_pend);
                dut.p_s__axis__tdata.set<uint32_t>(word_iq);
                dut.p_s__axis__aclk.set(false); eval();
            } else {
                if (dut.p_s__axis__aresetn.get<bool>() && s_pend && dut.p_s__axis__tready.get<bool>()) {
                    s_pend = false;
                }
                dut.p_s__axis__aclk.set(true); eval(); sclk_n++;
            }
        }
    }
    tr.gap();
    printf("id=%08x ctrl=%08x samples=%ld words=%ld tlast=%ld tlast_err=%ld tkeep_err=%ld frames=%ld cut=%ld packets_ok=%ld packets_bad=%ld\n",
           id_reg, ctrl_rb, n_sent, words_out, tlast_seen, tlast_mismatch, tkeep_bad, w.frames, w.cut, tr.good, tr.bad);
    printf("regs: status=%08x fcw=%d rate=%d like=%u power=%u scale=%u head=%u miss=%u lost=%u drop=%u nframes=%u last=%08x\n",
           regs[1], int32_t(regs[2]), int32_t(regs[3]), regs[4], regs[5], regs[6], regs[7], regs[8], regs[9], regs[10], regs[11], regs[12]);
    assert((id_reg >> 24) == 0xD5);
    assert(tlast_mismatch == 0 && tkeep_bad == 0);
    assert(regs[10] == 0); // zero CDC drops
    assert(regs[11] == uint32_t(w.frames));
    return 0;
}
