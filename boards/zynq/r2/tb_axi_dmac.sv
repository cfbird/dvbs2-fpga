// SPDX-License-Identifier: CERN-OHL-W-2.0
// Analog Devices' axi_dmac with frames as the receiver sends them: every byte, the reported length, the order, and the memory behind each frame.
// The registers are used in the order of the Linux driver.  Run it with sim_dma.sh
`timescale 1ns/100ps

module tb_axi_dmac;

  // =========================================================================
  // DUT parameters: exact Vivado configuration for PlutoSky R2 dvb_dma
  // =========================================================================
  localparam int DMA_TYPE_SRC          = 1;    // AXI-Stream
  localparam int DMA_TYPE_DEST         = 0;    // AXI-MM
  localparam int DMA_DATA_WIDTH_SRC    = 32;
  localparam int DMA_DATA_WIDTH_DEST   = 64;
  localparam int DMA_AXI_PROTOCOL_DEST = 1;    // AXI3 (Zynq HP0)
  localparam int ALLOW_ASYM_MEM        = 1;
  localparam int ASYNC_CLK_REQ_SRC     = 0;    // All clocks = sys_cpu_clk
  localparam int ASYNC_CLK_SRC_DEST    = 0;
  localparam int ASYNC_CLK_DEST_REQ    = 0;
  localparam int CYCLIC                = 0;
  localparam int SYNC_TRANSFER_START   = 0;
  localparam int DMA_2D_TRANSFER       = 0;
  localparam int AXI_SLICE_SRC         = 0;
  localparam int AXI_SLICE_DEST        = 0;
  localparam int MAX_BYTES_PER_BURST   = 128;
  localparam int FIFO_SIZE             = 8;
  localparam int DMA_LENGTH_WIDTH      = 24;
  localparam int DMA_AXI_ADDR_WIDTH    = 32;

  // Register offsets (byte addresses) matching drivers/dma/dma-axi-dmac.c
  localparam logic [10:0] REG_VERSION            = 11'h000;
  localparam logic [10:0] REG_PERIPHERAL_ID      = 11'h004;
  localparam logic [10:0] REG_SCRATCH            = 11'h008;
  localparam logic [10:0] REG_IDENTIFICATION     = 11'h00C;
  localparam logic [10:0] REG_INTERFACE_DESC     = 11'h010;
  localparam logic [10:0] REG_IRQ_MASK           = 11'h080;
  localparam logic [10:0] REG_IRQ_PENDING        = 11'h084;
  localparam logic [10:0] REG_IRQ_SOURCE         = 11'h088;
  localparam logic [10:0] REG_CTRL               = 11'h400;
  localparam logic [10:0] REG_TRANSFER_ID        = 11'h404;
  localparam logic [10:0] REG_START_TRANSFER     = 11'h408;
  localparam logic [10:0] REG_FLAGS              = 11'h40C;
  localparam logic [10:0] REG_DEST_ADDRESS       = 11'h410;
  localparam logic [10:0] REG_SRC_ADDRESS        = 11'h414;
  localparam logic [10:0] REG_X_LENGTH           = 11'h418;
  localparam logic [10:0] REG_TRANSFER_DONE      = 11'h428;
  localparam logic [10:0] REG_ACTIVE_TRANSFER_ID = 11'h42C;
  localparam logic [10:0] REG_TRANSFER_PROGRESS  = 11'h448;
  localparam logic [10:0] REG_PARTIAL_XFER_LEN   = 11'h44C;
  localparam logic [10:0] REG_PARTIAL_XFER_ID    = 11'h450;

  localparam logic [31:0] FLAG_CYCLIC            = 32'h1;
  localparam logic [31:0] FLAG_LAST              = 32'h2;
  localparam logic [31:0] FLAG_PARTIAL_REPORT    = 32'h4;
  localparam logic [31:0] IRQ_SOT                = 32'h1;
  localparam logic [31:0] IRQ_EOT                = 32'h2;
  localparam logic [31:0] XFER_DONE_PARTIAL_BIT  = 32'h8000_0000;

  // Ring/memory constants matching dvb_ring.h
  localparam int          RING_SLOTS   = 16;
  parameter  int          DMA_TARGET   = 4;      // as DVB_RING_DMA_TARGET; 8 with +STRESS_BDELAY300 shows why
  localparam int          FRAME_BYTES  = 65536;
  localparam logic [31:0] MEM_BASE     = 32'h1000_0000;
  localparam int          SLOT_STRIDE  = 32'h0002_0000; // 128 KiB stride -> 64 KiB guard between buffers
  localparam int          GUARD_BYTES  = 256;
  localparam int          MEM_SIZE     = RING_SLOTS * SLOT_STRIDE + 32'h0001_0000;

  // =========================================================================
  // Clock, reset, plusargs
  // =========================================================================
  logic clk = 1'b0;
  always #5 clk = ~clk; // 100 MHz

  logic resetn = 1'b0;
  longint unsigned cycle_cnt = 0;
  always @(posedge clk) cycle_cnt <= cycle_cnt + 1;

  // Fault injection & test mode controls
  bit fault_drop_tlast      = 1'b0;
  bit fault_double_read_len = 1'b0;
  bit fault_double_read_id  = 1'b0;
  bit fault_swap_len_id     = 1'b0;
  bit fault_unaligned_addr  = 1'b0;
  bit run_stress_bdelay     = 1'b0;
  bit run_stress_bdelay300  = 1'b0;
  bit run_stress_irqlat     = 1'b0;
  int cap_hw_inflight       = 0; // 0 = uncapped (matches dma-axi-dmac.c), >0 = cap active HW descs
  int fault_target_frame    = 2;
  bit fault_injected        = 1'b0;

  // Counters / stats
  int err_count = 0;
  int warn_id_wrap = 0;
  int frames_verified = 0;
  int full_no_partial_seen = 0;
  int total_aw_bursts = 0;
  int total_w_beats   = 0;
  int total_b_resps   = 0;
  int odd_wstrb_beats = 0;
  int max_active_hw_descs = 0;
  int max_pending_aw      = 0;

  task automatic fail(input string msg);
    begin
      $display("[FAIL cyc=%0d] %s", cycle_cnt, msg);
      err_count++;
      if (err_count >= 25) begin
        $display("[ABORT] Too many errors (%0d), stopping.", err_count);
        $finish;
      end
    end
  endtask

  // =========================================================================
  // DUT interface signals
  // =========================================================================
  logic        s_axi_awvalid = 1'b0;
  logic [10:0] s_axi_awaddr  = '0;
  logic        s_axi_awready;
  logic [ 2:0] s_axi_awprot  = 3'b000;
  logic        s_axi_wvalid  = 1'b0;
  logic [31:0] s_axi_wdata   = '0;
  logic [ 3:0] s_axi_wstrb   = 4'hF;
  logic        s_axi_wready;
  logic        s_axi_bvalid;
  logic [ 1:0] s_axi_bresp;
  logic        s_axi_bready  = 1'b0;
  logic        s_axi_arvalid = 1'b0;
  logic [10:0] s_axi_araddr  = '0;
  logic        s_axi_arready;
  logic [ 2:0] s_axi_arprot  = 3'b000;
  logic        s_axi_rvalid;
  logic        s_axi_rready  = 1'b0;
  logic [ 1:0] s_axi_rresp;
  logic [31:0] s_axi_rdata;
  logic        irq;

  logic [31:0] m_dest_axi_awaddr;
  logic [ 3:0] m_dest_axi_awlen;
  logic [ 2:0] m_dest_axi_awsize;
  logic [ 1:0] m_dest_axi_awburst;
  logic [ 2:0] m_dest_axi_awprot;
  logic [ 3:0] m_dest_axi_awcache;
  logic        m_dest_axi_awvalid;
  logic        m_dest_axi_awready = 1'b0;
  logic [ 0:0] m_dest_axi_awid;
  logic [ 1:0] m_dest_axi_awlock;
  logic [63:0] m_dest_axi_wdata;
  logic [ 7:0] m_dest_axi_wstrb;
  logic        m_dest_axi_wready = 1'b0;
  logic        m_dest_axi_wvalid;
  logic        m_dest_axi_wlast;
  logic [ 0:0] m_dest_axi_wid;
  logic        m_dest_axi_bvalid = 1'b0;
  logic [ 1:0] m_dest_axi_bresp  = 2'b00;
  logic        m_dest_axi_bready;
  logic [ 0:0] m_dest_axi_bid    = 1'b0;

  logic        s_axis_ready;
  logic        s_axis_valid = 1'b0;
  logic [31:0] s_axis_data  = '0;
  logic [ 3:0] s_axis_strb  = 4'hF;
  logic [ 3:0] s_axis_keep  = 4'hF;
  logic [ 0:0] s_axis_user  = 1'b1;
  logic [ 7:0] s_axis_id    = '0;
  logic [ 3:0] s_axis_dest  = '0;
  logic        s_axis_last  = 1'b0;
  logic        s_axis_xfer_req;

  // =========================================================================
  // DUT instantiation
  // =========================================================================
  axi_dmac #(
    .ID                      (0),
    .DMA_DATA_WIDTH_SRC      (DMA_DATA_WIDTH_SRC),
    .DMA_DATA_WIDTH_DEST     (DMA_DATA_WIDTH_DEST),
    .DMA_LENGTH_WIDTH        (DMA_LENGTH_WIDTH),
    .DMA_2D_TRANSFER         (DMA_2D_TRANSFER),
    .ASYNC_CLK_REQ_SRC       (ASYNC_CLK_REQ_SRC),
    .ASYNC_CLK_SRC_DEST      (ASYNC_CLK_SRC_DEST),
    .ASYNC_CLK_DEST_REQ      (ASYNC_CLK_DEST_REQ),
    .AXI_SLICE_DEST          (AXI_SLICE_DEST),
    .AXI_SLICE_SRC           (AXI_SLICE_SRC),
    .SYNC_TRANSFER_START     (SYNC_TRANSFER_START),
    .CYCLIC                  (CYCLIC),
    .DMA_AXI_PROTOCOL_DEST   (DMA_AXI_PROTOCOL_DEST),
    .DMA_AXI_PROTOCOL_SRC    (0),
    .DMA_TYPE_DEST           (DMA_TYPE_DEST),
    .DMA_TYPE_SRC            (DMA_TYPE_SRC),
    .DMA_AXI_ADDR_WIDTH      (DMA_AXI_ADDR_WIDTH),
    .MAX_BYTES_PER_BURST     (MAX_BYTES_PER_BURST),
    .FIFO_SIZE               (FIFO_SIZE),
    .ALLOW_ASYM_MEM          (ALLOW_ASYM_MEM),
    .CACHE_COHERENT_DEST     (0)
  ) dut (
    .s_axi_aclk              (clk),
    .s_axi_aresetn           (resetn),
    .s_axi_awvalid           (s_axi_awvalid),
    .s_axi_awaddr            (s_axi_awaddr),
    .s_axi_awready           (s_axi_awready),
    .s_axi_awprot            (s_axi_awprot),
    .s_axi_wvalid            (s_axi_wvalid),
    .s_axi_wdata             (s_axi_wdata),
    .s_axi_wstrb             (s_axi_wstrb),
    .s_axi_wready            (s_axi_wready),
    .s_axi_bvalid            (s_axi_bvalid),
    .s_axi_bresp             (s_axi_bresp),
    .s_axi_bready            (s_axi_bready),
    .s_axi_arvalid           (s_axi_arvalid),
    .s_axi_araddr            (s_axi_araddr),
    .s_axi_arready           (s_axi_arready),
    .s_axi_arprot            (s_axi_arprot),
    .s_axi_rvalid            (s_axi_rvalid),
    .s_axi_rready            (s_axi_rready),
    .s_axi_rresp             (s_axi_rresp),
    .s_axi_rdata             (s_axi_rdata),
    .irq                     (irq),

    .m_dest_axi_aclk         (clk),
    .m_dest_axi_aresetn      (resetn),
    .m_dest_axi_awaddr       (m_dest_axi_awaddr),
    .m_dest_axi_awlen        (m_dest_axi_awlen),
    .m_dest_axi_awsize       (m_dest_axi_awsize),
    .m_dest_axi_awburst      (m_dest_axi_awburst),
    .m_dest_axi_awprot       (m_dest_axi_awprot),
    .m_dest_axi_awcache      (m_dest_axi_awcache),
    .m_dest_axi_awvalid      (m_dest_axi_awvalid),
    .m_dest_axi_awready      (m_dest_axi_awready),
    .m_dest_axi_awid         (m_dest_axi_awid),
    .m_dest_axi_awlock       (m_dest_axi_awlock),
    .m_dest_axi_wdata        (m_dest_axi_wdata),
    .m_dest_axi_wstrb        (m_dest_axi_wstrb),
    .m_dest_axi_wready       (m_dest_axi_wready),
    .m_dest_axi_wvalid       (m_dest_axi_wvalid),
    .m_dest_axi_wlast        (m_dest_axi_wlast),
    .m_dest_axi_wid          (m_dest_axi_wid),
    .m_dest_axi_bvalid       (m_dest_axi_bvalid),
    .m_dest_axi_bresp        (m_dest_axi_bresp),
    .m_dest_axi_bready       (m_dest_axi_bready),
    .m_dest_axi_bid          (m_dest_axi_bid),
    .m_dest_axi_arready      (1'b0),
    .m_dest_axi_rvalid       (1'b0),
    .m_dest_axi_rresp        (2'b00),
    .m_dest_axi_rdata        (64'd0),
    .m_dest_axi_rid          (1'b0),
    .m_dest_axi_rlast        (1'b0),

    .m_src_axi_aclk          (clk),
    .m_src_axi_aresetn       (resetn),
    .m_src_axi_arready       (1'b0),
    .m_src_axi_rdata         (32'd0),
    .m_src_axi_rvalid        (1'b0),
    .m_src_axi_rresp         (2'b00),
    .m_src_axi_rid           (1'b0),
    .m_src_axi_rlast         (1'b0),
    .m_src_axi_awready       (1'b0),
    .m_src_axi_wready        (1'b0),
    .m_src_axi_bvalid        (1'b0),
    .m_src_axi_bresp         (2'b00),
    .m_src_axi_bid           (1'b0),

    .s_axis_aclk             (clk),
    .s_axis_ready            (s_axis_ready),
    .s_axis_valid            (s_axis_valid),
    .s_axis_data             (s_axis_data),
    .s_axis_strb             (s_axis_strb),
    .s_axis_keep             (s_axis_keep),
    .s_axis_user             (s_axis_user),
    .s_axis_id               (s_axis_id),
    .s_axis_dest             (s_axis_dest),
    .s_axis_last             (s_axis_last),
    .s_axis_xfer_req         (s_axis_xfer_req),

    .m_axis_aclk             (clk),
    .m_axis_ready            (1'b0),

    .fifo_wr_clk             (clk),
    .fifo_wr_en              (1'b0),
    .fifo_wr_din             (32'd0),
    .fifo_wr_sync            (1'b1),

    .fifo_rd_clk             (clk),
    .fifo_rd_en              (1'b0)
  );

  // =========================================================================
  // Deterministic PRNG (xorshift32)
  // =========================================================================
  int unsigned rng_axi = 32'h1357_9BDF;
  int unsigned rng_src = 32'h2468_ACE1;

  function automatic int unsigned next_rng(inout int unsigned state);
    int unsigned x;
    begin
      x = state;
      x ^= (x << 13);
      x ^= (x >> 17);
      x ^= (x << 5);
      state = x;
      return x;
    end
  endfunction

  // =========================================================================
  // Simulated DDR memory + AXI3 write slave with protocol checkers
  // =========================================================================
  byte unsigned mem [0:MEM_SIZE-1];

  function automatic logic [31:0] slot_addr(input int slot);
    return MEM_BASE + 32'h0000_8000 + slot * SLOT_STRIDE;
  endfunction

  function automatic byte unsigned sentinel_byte(input int slot, input int gen, input int off);
    int unsigned v;
    v = ((slot * 37) + (gen * 53) + (off * 11) + 8'hA5) ^ (off >> 8);
    return v[7:0];
  endfunction

  int slot_gen [0:RING_SLOTS-1];

  task automatic init_slot_sentinel(input int slot);
    int base_off;
    int i;
    begin
      slot_gen[slot]++;
      base_off = int'(slot_addr(slot) - MEM_BASE);
      for (i = -GUARD_BYTES; i < FRAME_BYTES + GUARD_BYTES; i++) begin
        mem[base_off + i] = sentinel_byte(slot, slot_gen[slot], i);
      end
    end
  endtask

  // Fixed-size circular buffers for AW, W, B (avoid xsim struct-queue quirks)
  localparam int AW_Q_CAP = 64;
  localparam int W_Q_CAP  = 1024;
  localparam int B_Q_CAP  = 64;

  logic [31:0] aw_addr_q  [0:AW_Q_CAP-1];
  logic [ 3:0] aw_len_q   [0:AW_Q_CAP-1];
  logic [ 0:0] aw_id_q    [0:AW_Q_CAP-1];
  int          aw_hd = 0, aw_tl = 0, aw_cnt = 0;

  logic [63:0] w_data_q   [0:W_Q_CAP-1];
  logic [ 7:0] w_strb_q   [0:W_Q_CAP-1];
  logic        w_last_q   [0:W_Q_CAP-1];
  int          w_hd = 0, w_tl = 0, w_cnt = 0;

  longint unsigned b_cyc_q [0:B_Q_CAP-1];
  logic [ 0:0]     b_id_q  [0:B_Q_CAP-1];
  int              b_hd = 0, b_tl = 0, b_cnt = 0;

  // AXI3 slave delay mode:
  // 0 = normal random AW/W/B delays
  // 1 = heavy BVALID delay (90..120 cycles), AW/W fast (tests 4-ID wrap!)
  // 2 = heavy AW/W stalls + random B delays
  int axi_delay_mode = 0;

  logic        prev_awvalid = 1'b0;
  logic [31:0] prev_awaddr;
  logic [ 3:0] prev_awlen;
  logic        prev_wvalid  = 1'b0;
  logic [63:0] prev_wdata;
  logic [ 7:0] prev_wstrb;
  logic        prev_wlast;

  always @(posedge clk) begin
    if (!resetn) begin
      m_dest_axi_awready <= 1'b0;
      m_dest_axi_wready  <= 1'b0;
      m_dest_axi_bvalid  <= 1'b0;
      m_dest_axi_bresp   <= 2'b00;
      m_dest_axi_bid     <= 1'b0;
      aw_hd <= 0; aw_tl <= 0; aw_cnt <= 0;
      w_hd  <= 0; w_tl  <= 0; w_cnt  <= 0;
      b_hd  <= 0; b_tl  <= 0; b_cnt  <= 0;
      prev_awvalid <= 1'b0;
      prev_wvalid  <= 1'b0;
    end else begin
      int unsigned r1, r2;
      int aw_pct, w_pct, b_min, b_span;
      int cur_aw_cnt, cur_w_cnt, cur_b_cnt;
      int cur_aw_hd, cur_aw_tl, cur_w_hd, cur_w_tl, cur_b_hd, cur_b_tl;

      cur_aw_hd = aw_hd; cur_aw_tl = aw_tl; cur_aw_cnt = aw_cnt;
      cur_w_hd  = w_hd;  cur_w_tl  = w_tl;  cur_w_cnt  = w_cnt;
      cur_b_hd  = b_hd;  cur_b_tl  = b_tl;  cur_b_cnt  = b_cnt;

      // Protocol stability checks
      if (prev_awvalid) begin
        if (!m_dest_axi_awvalid)
          fail("AXI3 protocol: AWVALID dropped before AWREADY");
        if (m_dest_axi_awaddr !== prev_awaddr || m_dest_axi_awlen !== prev_awlen)
          fail("AXI3 protocol: AWADDR/AWLEN changed while AWVALID stalled");
      end
      prev_awvalid <= m_dest_axi_awvalid && !m_dest_axi_awready;
      prev_awaddr  <= m_dest_axi_awaddr;
      prev_awlen   <= m_dest_axi_awlen;

      if (prev_wvalid) begin
        if (!m_dest_axi_wvalid)
          fail("AXI3 protocol: WVALID dropped before WREADY");
        if (m_dest_axi_wdata !== prev_wdata || m_dest_axi_wstrb !== prev_wstrb || m_dest_axi_wlast !== prev_wlast)
          fail("AXI3 protocol: WDATA/WSTRB/WLAST changed while WVALID stalled");
      end
      prev_wvalid <= m_dest_axi_wvalid && !m_dest_axi_wready;
      prev_wdata  <= m_dest_axi_wdata;
      prev_wstrb  <= m_dest_axi_wstrb;
      prev_wlast  <= m_dest_axi_wlast;

      // Capture AW handshake
      if (m_dest_axi_awvalid && m_dest_axi_awready) begin
        int unsigned burst_bytes;
        logic [31:0] last_addr;
        if (cur_aw_cnt >= AW_Q_CAP) fail("AW queue overflow");
        aw_addr_q[cur_aw_tl] = m_dest_axi_awaddr;
        aw_len_q[cur_aw_tl]  = m_dest_axi_awlen;
        aw_id_q[cur_aw_tl]   = m_dest_axi_awid;
        cur_aw_tl = (cur_aw_tl + 1) % AW_Q_CAP;
        cur_aw_cnt++;
        total_aw_bursts++;
        if (cur_aw_cnt > max_pending_aw) max_pending_aw = cur_aw_cnt;

        if (m_dest_axi_awsize !== 3'b011)
          fail($sformatf("AXI3 AWSIZE=%0d expected 3 (64-bit)", m_dest_axi_awsize));
        if (m_dest_axi_awburst !== 2'b01)
          fail($sformatf("AXI3 AWBURST=%0d expected 1 (INCR)", m_dest_axi_awburst));
        if (m_dest_axi_awaddr[2:0] !== 3'b000)
          fail($sformatf("AXI3 AWADDR=0x%08x not 64-bit aligned", m_dest_axi_awaddr));
        burst_bytes = ({28'd0, m_dest_axi_awlen} + 32'd1) * 32'd8;
        last_addr   = m_dest_axi_awaddr + burst_bytes - 32'd1;
        if (burst_bytes > MAX_BYTES_PER_BURST)
          fail($sformatf("AXI3 burst bytes %0d > MAX_BYTES_PER_BURST %0d", burst_bytes, MAX_BYTES_PER_BURST));
        if (m_dest_axi_awaddr[31:12] !== last_addr[31:12])
          fail($sformatf("AXI3 4KB boundary crossed: addr=0x%08x len=%0d (end=0x%08x)", m_dest_axi_awaddr, m_dest_axi_awlen, last_addr));
        if (m_dest_axi_awaddr < MEM_BASE || (last_addr - MEM_BASE) >= MEM_SIZE)
          fail($sformatf("AXI3 write outside simulated DDR: addr=0x%08x", m_dest_axi_awaddr));
      end

      // Capture W handshake
      if (m_dest_axi_wvalid && m_dest_axi_wready) begin
        if (cur_w_cnt >= W_Q_CAP) fail("W queue overflow");
        w_data_q[cur_w_tl] = m_dest_axi_wdata;
        w_strb_q[cur_w_tl] = m_dest_axi_wstrb;
        w_last_q[cur_w_tl] = m_dest_axi_wlast;
        cur_w_tl = (cur_w_tl + 1) % W_Q_CAP;
        cur_w_cnt++;
        total_w_beats++;
      end

      // Commit completed bursts
      while (cur_aw_cnt > 0) begin
        int nbeats = {28'd0, aw_len_q[cur_aw_hd]} + 1;
        if (cur_w_cnt < nbeats) break;
        begin
          logic [31:0] aw_addr = aw_addr_q[cur_aw_hd];
          logic [ 0:0] aw_id   = aw_id_q[cur_aw_hd];
          int unsigned bd;
          cur_aw_hd = (cur_aw_hd + 1) % AW_Q_CAP;
          cur_aw_cnt--;

          for (int b = 0; b < nbeats; b++) begin
            logic [63:0] wd = w_data_q[cur_w_hd];
            logic [ 7:0] ws = w_strb_q[cur_w_hd];
            logic        wl = w_last_q[cur_w_hd];
            logic [31:0] beat_addr = aw_addr + b * 8;
            int mem_off = int'(beat_addr - MEM_BASE);
            cur_w_hd = (cur_w_hd + 1) % W_Q_CAP;
            cur_w_cnt--;

            if (b < nbeats - 1) begin
              if (wl !== 1'b0)
                fail($sformatf("AXI3 early WLAST on beat %0d/%0d addr=0x%08x", b, nbeats, aw_addr));
              if (ws !== 8'hFF)
                fail($sformatf("AXI3 non-last beat WSTRB=0x%02x expected 0xFF at addr=0x%08x", ws, beat_addr));
            end else begin
              if (wl !== 1'b1)
                fail($sformatf("AXI3 missing WLAST on last beat %0d/%0d addr=0x%08x", b, nbeats, aw_addr));
              if (ws !== 8'hFF && ws !== 8'h0F)
                fail($sformatf("AXI3 unexpected last-beat WSTRB=0x%02x at addr=0x%08x", ws, beat_addr));
              if (ws == 8'h0F) odd_wstrb_beats++;
            end
            for (int k = 0; k < 8; k++) begin
              if (ws[k]) mem[mem_off + k] = wd[8*k +: 8];
            end
          end

          case (axi_delay_mode)
            0: begin b_min = 1;   b_span = 12; end
            1: begin b_min = 90;  b_span = 30; end
            2: begin b_min = 2;   b_span = 20; end
            3: begin b_min = 350; b_span = 50; end
            default: begin b_min = 1; b_span = 4; end
          endcase
          bd = b_min + (next_rng(rng_axi) % b_span);
          if (cur_b_cnt >= B_Q_CAP) fail("B queue overflow");
          b_cyc_q[cur_b_tl] = cycle_cnt + bd;
          b_id_q[cur_b_tl]  = aw_id;
          cur_b_tl = (cur_b_tl + 1) % B_Q_CAP;
          cur_b_cnt++;
        end
      end

      // B channel response delivery
      if (m_dest_axi_bvalid && m_dest_axi_bready) begin
        m_dest_axi_bvalid <= 1'b0;
        total_b_resps++;
      end
      if ((!m_dest_axi_bvalid || m_dest_axi_bready) && cur_b_cnt > 0 && cycle_cnt >= b_cyc_q[cur_b_hd]) begin
        m_dest_axi_bvalid <= 1'b1;
        m_dest_axi_bresp  <= 2'b00;
        m_dest_axi_bid    <= b_id_q[cur_b_hd];
        cur_b_hd = (cur_b_hd + 1) % B_Q_CAP;
        cur_b_cnt--;
      end

      aw_hd <= cur_aw_hd; aw_tl <= cur_aw_tl; aw_cnt <= cur_aw_cnt;
      w_hd  <= cur_w_hd;  w_tl  <= cur_w_tl;  w_cnt  <= cur_w_cnt;
      b_hd  <= cur_b_hd;  b_tl  <= cur_b_tl;  b_cnt  <= cur_b_cnt;

      // Random AWREADY / WREADY
      case (axi_delay_mode)
        0: begin aw_pct = 60;  w_pct = 65;  end
        1: begin aw_pct = 100; w_pct = 100; end
        2: begin aw_pct = 25;  w_pct = 25;  end
        3: begin aw_pct = 100; w_pct = 100; end
        default: begin aw_pct = 100; w_pct = 100; end
      endcase
      r1 = next_rng(rng_axi) % 100;
      r2 = next_rng(rng_axi) % 100;
      m_dest_axi_awready <= (r1 < aw_pct);
      m_dest_axi_wready  <= (r2 < w_pct);
    end
  end

  // =========================================================================
  // AXI-Lite master read/write tasks
  // =========================================================================
  task automatic axil_write(input logic [10:0] addr, input logic [31:0] data);
    bit aw_done, w_done;
    begin
      @(posedge clk);
      s_axi_awvalid <= 1'b1;
      s_axi_awaddr  <= addr;
      s_axi_wvalid  <= 1'b1;
      s_axi_wdata   <= data;
      s_axi_wstrb   <= 4'hF;
      s_axi_bready  <= 1'b1;
      aw_done = 0;
      w_done  = 0;
      while (!(aw_done && w_done)) begin
        @(posedge clk);
        if (s_axi_awvalid && s_axi_awready) begin
          s_axi_awvalid <= 1'b0;
          aw_done = 1;
        end
        if (s_axi_wvalid && s_axi_wready) begin
          s_axi_wvalid <= 1'b0;
          w_done = 1;
        end
      end
      while (!s_axi_bvalid) @(posedge clk);
      if (s_axi_bresp !== 2'b00)
        fail($sformatf("AXI-Lite write 0x%03x BRESP=%0d", addr, s_axi_bresp));
      s_axi_bready <= 1'b0;
    end
  endtask

  task automatic axil_read(input logic [10:0] addr, output logic [31:0] data);
    begin
      @(posedge clk);
      s_axi_arvalid <= 1'b1;
      s_axi_araddr  <= addr;
      s_axi_rready  <= 1'b1;
      do @(posedge clk); while (!s_axi_arready);
      s_axi_arvalid <= 1'b0;
      while (!s_axi_rvalid) @(posedge clk);
      data = s_axi_rdata;
      if (s_axi_rresp !== 2'b00)
        fail($sformatf("AXI-Lite read 0x%03x RRESP=%0d", addr, s_axi_rresp));
      s_axi_rready <= 1'b0;
    end
  endtask

  // =========================================================================
  // Scoreboard & Frame payload generator (fixed circular buffers)
  // =========================================================================
  localparam int FR_CAP = 128;
  int          exp_fid_q    [0:FR_CAP-1];
  int          exp_len_q    [0:FR_CAP-1];
  bit          exp_full_q   [0:FR_CAP-1];
  int          exp_hd = 0, exp_tl = 0, exp_cnt = 0;

  int          tx_len_q     [0:FR_CAP-1];
  int          tx_gapp_q    [0:FR_CAP-1];
  int          tx_igap_q    [0:FR_CAP-1];
  bit          tx_dtlast_q  [0:FR_CAP-1];
  int          tx_hd = 0, tx_tl = 0, tx_cnt = 0;

  int next_frame_id = 0;

  function automatic logic [31:0] frame_word(input int frame_id, input int word_idx, input int num_words);
    if (num_words == 1) begin
      return {8'h50, frame_id[15:0], 8'hA0 ^ frame_id[7:0]};
    end else if (word_idx == 0) begin
      return {4'h3, frame_id[11:0], num_words[15:0]};
    end else begin
      int unsigned v = (frame_id * 32'h0101_0001) ^ (word_idx * 32'h0001_0307) ^ 32'h8055_AA33;
      return v;
    end
  endfunction

  // =========================================================================
  // Linux dma-axi-dmac.c + dvb_dma.c model (fixed circular buffers)
  // =========================================================================
  localparam int DESC_CAP = 32;

  int          free_slot_q [0:DESC_CAP-1];
  int          free_hd = 0, free_tl = 0, free_cnt = 0;

  int          pend_slot_q [0:DESC_CAP-1];
  logic [31:0] pend_addr_q [0:DESC_CAP-1];
  int          pend_seq_q  [0:DESC_CAP-1];
  int          pend_hd = 0, pend_tl = 0, pend_cnt = 0;

  int          act_slot_q  [0:DESC_CAP-1];
  logic [31:0] act_addr_q  [0:DESC_CAP-1];
  logic [ 1:0] act_hwid_q  [0:DESC_CAP-1];
  bit          act_prep_q  [0:DESC_CAP-1];
  logic [31:0] act_plen_q  [0:DESC_CAP-1];
  int          act_seq_q   [0:DESC_CAP-1];
  int          act_hd = 0, act_tl = 0, act_cnt = 0;

  bit auto_requeue   = 1'b1;
  int requeue_target = DMA_TARGET;
  int submit_seq_cnt = 0;

  task automatic push_free_slot(input int s);
    begin
      free_slot_q[free_tl] = s;
      free_tl = (free_tl + 1) % DESC_CAP;
      free_cnt++;
    end
  endtask

  task automatic dvb_queue_free();
    begin
      while ((pend_cnt + act_cnt) < requeue_target && free_cnt > 0) begin
        int s = free_slot_q[free_hd];
        logic [31:0] a = slot_addr(s);
        free_hd = (free_hd + 1) % DESC_CAP;
        free_cnt--;
        init_slot_sentinel(s);
        if (fault_unaligned_addr && !fault_injected && submit_seq_cnt == 1) begin
          fault_injected = 1'b1;
          a = a + 32'h0000_0FC0; // 64B before 4KB boundary (8B aligned, NOT 128B aligned!)
          $display("[FAULT] Using 8B-aligned (non-128B-aligned) DEST_ADDRESS=0x%08x", a);
        end
        pend_slot_q[pend_tl] = s;
        pend_addr_q[pend_tl] = a;
        pend_seq_q[pend_tl]  = submit_seq_cnt++;
        pend_tl = (pend_tl + 1) % DESC_CAP;
        pend_cnt++;
      end
    end
  endtask

  task automatic axi_dmac_start_transfer();
    logic [31:0] start_val, tid_val;
    int s, seq;
    logic [31:0] a;
    logic [1:0] hwid;
    begin
      if (pend_cnt == 0) return;
      if (cap_hw_inflight > 0 && act_cnt >= cap_hw_inflight) return;

      // 1. Read START_TRANSFER: if 1, HW submit slot is busy
      axil_read(REG_START_TRANSFER, start_val);
      if (start_val[0] != 1'b0) return;

      // Pop from pending
      s   = pend_slot_q[pend_hd];
      a   = pend_addr_q[pend_hd];
      seq = pend_seq_q[pend_hd];
      pend_hd = (pend_hd + 1) % DESC_CAP;
      pend_cnt--;

      // 2. Read TRANSFER_ID before START_TRANSFER=1 (exact dma-axi-dmac.c order)
      axil_read(REG_TRANSFER_ID, tid_val);
      hwid = tid_val[1:0];

      // Check for 2-bit HW ID collision with already active uncompleted descriptor!
      for (int k = 0; k < act_cnt; k++) begin
        int idx = (act_hd + k) % DESC_CAP;
        if (act_hwid_q[idx] == hwid) begin
          warn_id_wrap++;
          $display("[SURPRISE/WARN cyc=%0d] 2-bit HW TRANSFER_ID=%0d COLLISION! act_cnt=%0d (existing seq=%0d vs new seq=%0d)",
                   cycle_cnt, hwid, act_cnt, act_seq_q[idx], seq);
        end
      end

      // 3. Program FLAGS, DEST_ADDRESS, X_LENGTH, START_TRANSFER (exact Linux order)
      axil_write(REG_FLAGS, FLAG_LAST | FLAG_PARTIAL_REPORT);
      axil_write(REG_DEST_ADDRESS, a);
      axil_write(REG_X_LENGTH, FRAME_BYTES - 1);
      axil_write(REG_START_TRANSFER, 32'h1);

      // Push to active_q
      act_slot_q[act_tl] = s;
      act_addr_q[act_tl] = a;
      act_hwid_q[act_tl] = hwid;
      act_prep_q[act_tl] = 1'b0;
      act_plen_q[act_tl] = 32'd0;
      act_seq_q[act_tl]  = seq;
      act_tl = (act_tl + 1) % DESC_CAP;
      act_cnt++;
      if (act_cnt > max_active_hw_descs) max_active_hw_descs = act_cnt;
    end
  endtask

  task automatic verify_completed_frame(
    input int slot,
    input logic [31:0] addr,
    input bit partial_rep,
    input logic [31:0] partial_len,
    input int seq
  );
    int fid, elen, base_off, reported_len, residue, nwords;
    bit efull;
    begin
      if (exp_cnt == 0) begin
        fail($sformatf("Completed DMA transfer seq=%0d slot=%0d (partial=%0b len=%0d) with no expected frame!",
                       seq, slot, partial_rep, partial_len));
        return;
      end
      fid   = exp_fid_q[exp_hd];
      elen  = exp_len_q[exp_hd];
      efull = exp_full_q[exp_hd];
      exp_hd = (exp_hd + 1) % FR_CAP;
      exp_cnt--;

      base_off = int'(addr - MEM_BASE);
      residue  = partial_rep ? (FRAME_BYTES - int'(partial_len)) : 0;

      if (efull) begin
        if (partial_rep || residue != 0) begin
          fail($sformatf("Frame %0d (exact 65536B): expected partial=0/residue=0, got partial=%0b len=%0d",
                         fid, partial_rep, partial_len));
        end else begin
          full_no_partial_seen++;
          $display("[PASS] Frame %0d (exact 65536B full buffer): partial_reported=0, residue=0 (dvb_dma.c rejects full buffer as intended)",
                   fid);
        end
        return;
      end

      if (!(residue > 0 && residue < FRAME_BYTES)) begin
        fail($sformatf("Frame %0d (slot=%0d, seq=%0d): invalid residue=%0d (partial=%0b plen=%0d, expected=%0d)",
                       fid, slot, seq, residue, partial_rep, partial_len, elen));
        return;
      end

      reported_len = FRAME_BYTES - residue;
      if (reported_len !== elen) begin
        fail($sformatf("Frame %0d (slot=%0d, seq=%0d): reported length=%0d != expected=%0d",
                       fid, slot, seq, reported_len, elen));
        return;
      end

      nwords = elen / 4;
      for (int w = 0; w < nwords; w++) begin
        logic [31:0] ew = frame_word(fid, w, nwords);
        logic [31:0] gw = {mem[base_off + w*4 + 3], mem[base_off + w*4 + 2],
                           mem[base_off + w*4 + 1], mem[base_off + w*4 + 0]};
        if (gw !== ew) begin
          fail($sformatf("Frame %0d (len=%0d, slot=%0d) word[%0d] mismatch: got 0x%08x expected 0x%08x",
                         fid, elen, slot, w, gw, ew));
          return;
        end
      end

      for (int i = elen; i < FRAME_BYTES + GUARD_BYTES; i++) begin
        byte unsigned es = sentinel_byte(slot, slot_gen[slot], i);
        if (mem[base_off + i] !== es) begin
          fail($sformatf("Frame %0d (len=%0d, slot=%0d): memory after frame corrupted at offset %0d: got 0x%02x expected sentinel 0x%02x",
                         fid, elen, slot, i, mem[base_off + i], es));
          return;
        end
      end

      for (int i = -GUARD_BYTES; i < 0; i++) begin
        byte unsigned es = sentinel_byte(slot, slot_gen[slot], i);
        if (mem[base_off + i] !== es) begin
          fail($sformatf("Frame %0d (slot=%0d): pre-buffer guard corrupted at offset %0d: got 0x%02x expected 0x%02x",
                         fid, slot, i, mem[base_off + i], es));
          return;
        end
      end

      frames_verified++;
    end
  endtask

  task automatic axi_dmac_dequeue_partial_xfers();
    logic [31:0] len, id, xfer_done, dummy;
    bit found;
    begin
      do begin
        if (fault_swap_len_id && !fault_injected && frames_verified >= fault_target_frame) begin
          fault_injected = 1'b1;
          $display("[FAULT] Reading PARTIAL_TRANSFER_ID before PARTIAL_TRANSFER_LENGTH (pops FIFO first!)");
          axil_read(REG_PARTIAL_XFER_ID, id);
          axil_read(REG_PARTIAL_XFER_LEN, len);
        end else begin
          axil_read(REG_PARTIAL_XFER_LEN, len);
          if (fault_double_read_len && !fault_injected && frames_verified >= fault_target_frame) begin
            fault_injected = 1'b1;
            $display("[FAULT] Reading PARTIAL_TRANSFER_LENGTH twice before ID");
            axil_read(REG_PARTIAL_XFER_LEN, dummy);
            $display("[INFO] PARTIAL_TRANSFER_LENGTH 1st=%0d, 2nd=%0d", len, dummy);
          end
          axil_read(REG_PARTIAL_XFER_ID, id);
          if (fault_double_read_id && !fault_injected && frames_verified >= fault_target_frame) begin
            fault_injected = 1'b1;
            $display("[FAULT] Reading PARTIAL_TRANSFER_ID a second time (spurious FIFO pop!)");
            axil_read(REG_PARTIAL_XFER_ID, dummy);
            $display("[INFO] PARTIAL_TRANSFER_ID 1st=%0d, 2nd=%0d", id[1:0], dummy[1:0]);
          end
        end

        found = 1'b0;
        for (int k = 0; k < act_cnt; k++) begin
          int idx = (act_hd + k) % DESC_CAP;
          if (act_hwid_q[idx] == id[1:0] && !act_prep_q[idx]) begin
            act_prep_q[idx] = 1'b1;
            act_plen_q[idx] = len;
            found = 1'b1;
            break;
          end
        end
        if (!found) begin
          fail($sformatf("Partial FIFO entry (id=%0d, len=%0d) matched no active descriptor! act_cnt=%0d",
                         id[1:0], len, act_cnt));
        end

        axil_read(REG_TRANSFER_DONE, xfer_done);
      end while (xfer_done & XFER_DONE_PARTIAL_BIT);
    end
  endtask

  task automatic axi_dmac_irq_handler();
    logic [31:0] pending, completed;
    bit start_next;
    begin
      axil_read(REG_IRQ_PENDING, pending);
      if (pending == 32'd0) return;
      axil_write(REG_IRQ_PENDING, pending);

      start_next = 1'b0;
      if (pending & IRQ_EOT) begin
        axil_read(REG_TRANSFER_DONE, completed);
        if (completed & XFER_DONE_PARTIAL_BIT) begin
          axi_dmac_dequeue_partial_xfers();
        end
        while (act_cnt > 0 && (completed & (32'h1 << act_hwid_q[act_hd]))) begin
          int          ds   = act_slot_q[act_hd];
          logic [31:0] da   = act_addr_q[act_hd];
          bit          dpr  = act_prep_q[act_hd];
          logic [31:0] dpl  = act_plen_q[act_hd];
          int          dseq = act_seq_q[act_hd];
          act_hd = (act_hd + 1) % DESC_CAP;
          act_cnt--;

          verify_completed_frame(ds, da, dpr, dpl, dseq);
          push_free_slot(ds);
          if (auto_requeue) dvb_queue_free();
          start_next = 1'b1;
        end
      end

      if ((pending & IRQ_SOT) || start_next) begin
        axi_dmac_start_transfer();
      end
    end
  endtask

  bit irq_service_enable = 1'b0;
  int irq_latency_cycles = 0;

  always begin
    @(posedge clk);
    if (resetn && irq_service_enable && irq) begin
      if (irq_latency_cycles > 0) repeat (irq_latency_cycles) @(posedge clk);
      axi_dmac_irq_handler();
    end
  end

  // =========================================================================
  // AXI-Stream Source Driver
  // =========================================================================
  bit tx_busy = 1'b0;
  bit forbid_tready = 1'b0;

  always @(posedge clk) begin
    if (resetn && forbid_tready && s_axis_ready) begin
      fail("s_axis_ready asserted HIGH while NO transfer was queued!");
    end
  end

  task automatic enqueue_frame(input int byte_len, input int gap_pct, input int inter_gap_cyc, input bit expect_full = 1'b0);
    int fid = next_frame_id++;
    bit dtlast = 1'b0;
    begin
      if (fault_drop_tlast && !fault_injected && fid == fault_target_frame) begin
        dtlast         = 1'b1;
        fault_injected = 1'b1;
        $display("[FAULT] Dropping TLAST on frame %0d (len=%0d)", fid, byte_len);
      end
      tx_len_q[tx_tl]    = byte_len;
      tx_gapp_q[tx_tl]   = gap_pct;
      tx_igap_q[tx_tl]   = inter_gap_cyc;
      tx_dtlast_q[tx_tl] = dtlast;
      tx_tl = (tx_tl + 1) % FR_CAP;
      tx_cnt++;

      exp_fid_q[exp_tl]  = fid;
      exp_len_q[exp_tl]  = byte_len;
      exp_full_q[exp_tl] = expect_full;
      exp_tl = (exp_tl + 1) % FR_CAP;
      exp_cnt++;
    end
  endtask

  int tx_frame_idx = 0;
  always begin
    if (!resetn) begin
      s_axis_valid <= 1'b0;
      s_axis_data  <= 32'd0;
      s_axis_last  <= 1'b0;
      tx_busy      <= 1'b0;
      @(posedge clk);
    end else if (tx_cnt > 0) begin
      int byte_len = tx_len_q[tx_hd];
      int gap_pct  = tx_gapp_q[tx_hd];
      int igap     = tx_igap_q[tx_hd];
      bit dtlast   = tx_dtlast_q[tx_hd];
      int fid      = tx_frame_idx++;
      int nwords   = byte_len / 4;
      tx_hd = (tx_hd + 1) % FR_CAP;
      tx_cnt--;
      tx_busy <= 1'b1;

      for (int w = 0; w < nwords; w++) begin
        if (gap_pct > 0 && w > 0) begin
          while ((next_rng(rng_src) % 100) < gap_pct) begin
            s_axis_valid <= 1'b0;
            s_axis_last  <= 1'b0;
            @(posedge clk);
          end
        end
        s_axis_valid <= 1'b1;
        s_axis_data  <= frame_word(fid, w, nwords);
        s_axis_last  <= (w == nwords - 1) && !dtlast;
        do @(posedge clk); while (!s_axis_ready);
      end

      if (igap > 0 || tx_cnt == 0) begin
        s_axis_valid <= 1'b0;
        s_axis_last  <= 1'b0;
        if (igap > 0) repeat (igap) @(posedge clk);
        if (tx_cnt == 0) tx_busy <= 1'b0;
      end
      // When igap == 0 and tx_cnt > 0, loop IMMEDIATELY with no extra clock edge:
      // next frame word 0 is driven on the very cycle following the TLAST handshake!
    end else begin
      s_axis_valid <= 1'b0;
      s_axis_last  <= 1'b0;
      tx_busy      <= 1'b0;
      @(posedge clk);
    end
  end

  task automatic wait_all_done(input int timeout_cyc, input string phase_name);
    int waited = 0;
    begin
      while ((tx_cnt > 0 || tx_busy || exp_cnt > 0) && waited < timeout_cyc) begin
        @(posedge clk);
        waited++;
      end
      if (waited >= timeout_cyc) begin
        fail($sformatf("%s TIMEOUT! tx_cnt=%0d tx_busy=%0b exp_cnt=%0d act_cnt=%0d pend_cnt=%0d s_axis_ready=%0b irq=%0b",
                       phase_name, tx_cnt, tx_busy, exp_cnt, act_cnt, pend_cnt, s_axis_ready, irq));
      end
    end
  endtask

  // =========================================================================
  // Main Test Sequence
  // =========================================================================
  logic [31:0] rval;
  int target_frames_before;

  initial begin
    if ($test$plusargs("FAULT_DROP_TLAST"))      fault_drop_tlast      = 1'b1;
    if ($test$plusargs("FAULT_DOUBLE_READ_LEN")) fault_double_read_len = 1'b1;
    if ($test$plusargs("FAULT_DOUBLE_READ_ID"))  fault_double_read_id  = 1'b1;
    if ($test$plusargs("FAULT_SWAP_LEN_ID"))     fault_swap_len_id     = 1'b1;
    if ($test$plusargs("FAULT_UNALIGNED_ADDR"))  fault_unaligned_addr  = 1'b1;
    if ($test$plusargs("STRESS_BDELAY"))         run_stress_bdelay     = 1'b1;
    if ($test$plusargs("STRESS_BDELAY300"))      run_stress_bdelay300  = 1'b1;
    if ($test$plusargs("STRESS_IRQLAT"))         run_stress_irqlat     = 1'b1;
    if ($test$plusargs("CAP_HW_4"))              cap_hw_inflight       = 4;
    if ($test$plusargs("CAP_HW_3"))              cap_hw_inflight       = 3;

    for (int s = 0; s < RING_SLOTS; s++) begin
      push_free_slot(s);
      slot_gen[s] = 0;
    end

    resetn = 1'b0;
    repeat (20) @(posedge clk);
    resetn = 1'b1;
    repeat (10) @(posedge clk);

    // -----------------------------------------------------------------------
    // Probe & capability checks
    // -----------------------------------------------------------------------
    $display("=== INIT: Probing axi_dmac registers ===");
    axil_read(REG_VERSION, rval);
    $display("  VERSION        = 0x%08x (expected 0x00040461 = v4.4.a)", rval);
    if (rval !== 32'h0004_0461) fail($sformatf("Unexpected VERSION 0x%08x", rval));

    axil_read(REG_IDENTIFICATION, rval);
    $display("  IDENTIFICATION = 0x%08x (expected 0x444d4143 = 'DMAC')", rval);
    if (rval !== 32'h444D_4143) fail($sformatf("Unexpected ID 0x%08x", rval));

    axil_read(REG_INTERFACE_DESC, rval);
    $display("  INTERFACE_DESC = 0x%08x (burst_w=%0d src_type=%0d src_bpb=%0d dest_type=%0d dest_bpb=%0d)",
             rval, rval[19:16], rval[13:12], rval[11:8], rval[5:4], rval[3:0]);
    if (rval[19:16] !== 4'd7 || rval[13:12] !== 2'd1 || rval[11:8] !== 4'd2 ||
        rval[5:4] !== 2'd0 || rval[3:0] !== 4'd3)
      fail($sformatf("Unexpected INTERFACE_DESC 0x%08x", rval));

    // Driver init order: enable CTRL, unmask IRQ (SOT + EOT)
    axil_write(REG_CTRL, 32'h1);
    axil_write(REG_IRQ_MASK, 32'h0);
    irq_service_enable = 1'b1;

    // -----------------------------------------------------------------------
    // PHASE 1: Normal operation — all required frame sizes, odd words,
    //          back-to-back AND with gaps, random AXI3 delays, 8 queued
    // -----------------------------------------------------------------------
    $display("=== PHASE 1: Normal operation (mixed sizes, odd words, B2B + gaps, random AXI3) ===");
    axi_delay_mode = 0;
    auto_requeue   = 1'b1;
    requeue_target = DMA_TARGET;
    dvb_queue_free();
    axi_dmac_start_transfer();
    repeat (40) @(posedge clk);

    // Batch 1A: back-to-back (inter_gap = 0, gap_pct = 0)
    enqueue_frame(4,     0, 0);   // 1 word (abort), odd, WSTRB=0x0F
    enqueue_frame(884,   0, 0);   // 221 words, odd, B2B right after 4B!
    enqueue_frame(1468,  0, 0);   // 367 words, odd, B2B!
    enqueue_frame(12,    0, 0);   // 3 words, odd, B2B!
    enqueue_frame(124,   0, 0);   // 31 words (128B-4B), odd, B2B!
    enqueue_frame(128,   0, 0);   // 32 words (exact 1 burst), even, B2B!
    enqueue_frame(132,   0, 0);   // 33 words (1 burst + 1w), odd, B2B!
    enqueue_frame(4,     0, 0);   // 1 word (abort) B2B!
    enqueue_frame(4,     0, 0);   // 2nd consecutive 4B abort B2B!
    enqueue_frame(14552, 0, 0);   // 3638 words, even, B2B!
    enqueue_frame(64804, 0, 15);  // 16201 words (max DVB-S2 soft frame), odd!

    wait_all_done(300000, "PHASE 1A");
    $display("  Phase 1A complete: %0d frames verified (errors=%0d, max_active_hw=%0d)",
             frames_verified, err_count, max_active_hw_descs);

    if (fault_drop_tlast || fault_double_read_len || fault_double_read_id || fault_swap_len_id || fault_unaligned_addr) begin
      $display("=== FAULT RUN SUMMARY: injected=%0b errors=%0d frames_verified=%0d ===",
               fault_injected, err_count, frames_verified);
      $finish;
    end

    // Batch 1B: intra-frame TVALID gaps + inter-frame gaps + heavy AXI3 AW/W stalls
    axi_delay_mode = 2;
    enqueue_frame(4,     0,  10);
    enqueue_frame(8,     25, 5);   // 2 words (1 full 64-bit beat)
    enqueue_frame(20,    30, 0);   // 5 words, odd, B2B into next
    enqueue_frame(884,   20, 7);
    enqueue_frame(1468,  25, 0);
    enqueue_frame(14552, 15, 12);
    enqueue_frame(65532, 10, 0);   // 16383 words (1 word shy of 64KiB), odd!
    enqueue_frame(64804, 10, 20);  // full-size soft frame with TVALID gaps + heavy AXI stalls

    wait_all_done(600000, "PHASE 1B");
    $display("  Phase 1B complete: %0d frames verified (errors=%0d, max_active_hw=%0d)",
             frames_verified, err_count, max_active_hw_descs);

    // -----------------------------------------------------------------------
    // PHASE 2: No transfer queued while frames arrive (TREADY must stay LOW)
    // -----------------------------------------------------------------------
    $display("=== PHASE 2: No transfer queued while frames arrive ===");
    axi_delay_mode = 0;
    auto_requeue   = 1'b0;
    requeue_target = 0;
    while (pend_cnt > 0) begin
      int s = pend_slot_q[pend_hd];
      pend_hd = (pend_hd + 1) % DESC_CAP;
      pend_cnt--;
      push_free_slot(s);
    end
    $display("  Draining %0d already-queued HW descriptor(s)...", act_cnt);
    begin
      int n_drain = act_cnt;
      for (int k = 0; k < n_drain; k++) enqueue_frame(12, 0, 5);
      wait_all_done(100000, "PHASE 2 DRAIN");
    end
    repeat (50) @(posedge clk);
    if (act_cnt != 0 || pend_cnt != 0)
      fail($sformatf("Phase 2 drain left act_cnt=%0d pend_cnt=%0d", act_cnt, pend_cnt));

    forbid_tready = 1'b1;
    enqueue_frame(884,  0,  0);
    enqueue_frame(4,    0,  0);
    enqueue_frame(1468, 20, 5);
    repeat (250) @(posedge clk);
    if (!s_axis_valid) fail("Phase 2: stream source should present valid word 0 while stalled");
    $display("  Held s_axis_valid=1 for 250 cycles with 0 transfers queued: s_axis_ready stayed 0.");

    forbid_tready  = 1'b0;
    auto_requeue   = 1'b1;
    requeue_target = DMA_TARGET;
    dvb_queue_free();
    axi_dmac_start_transfer();
    wait_all_done(200000, "PHASE 2 RESUME");
    $display("  Phase 2 complete: all 3 stalled frames received intact (%0d total verified, errors=%0d)",
             frames_verified, err_count);

    // -----------------------------------------------------------------------
    // PHASE 3: More frames than transfers (3 transfers queued, 6 frames sent)
    // -----------------------------------------------------------------------
    $display("=== PHASE 3: More frames than transfers (3 transfers, 6 frames) ===");
    auto_requeue   = 1'b0;
    requeue_target = 0;
    while (pend_cnt > 0) begin
      int s = pend_slot_q[pend_hd];
      pend_hd = (pend_hd + 1) % DESC_CAP;
      pend_cnt--;
      push_free_slot(s);
    end
    begin
      int n_drain = act_cnt;
      for (int k = 0; k < n_drain; k++) enqueue_frame(8, 0, 4);
      wait_all_done(100000, "PHASE 3 DRAIN");
    end
    repeat (30) @(posedge clk);

    requeue_target = 3;
    dvb_queue_free();
    axi_dmac_start_transfer();
    repeat (30) @(posedge clk);

    target_frames_before = frames_verified;
    enqueue_frame(4,     0, 0);
    enqueue_frame(884,   0, 0);
    enqueue_frame(1468,  0, 0);
    enqueue_frame(132,   0, 0);  // frame #4 -> must stall
    enqueue_frame(14552, 0, 0);  // frame #5 -> waits
    enqueue_frame(4,     0, 10); // frame #6 -> waits

    begin
      int w = 0;
      while ((frames_verified < target_frames_before + 3) && w < 200000) begin
        @(posedge clk);
        w++;
      end
      if (frames_verified != target_frames_before + 3)
        fail($sformatf("Phase 3: expected 3 frames completed, got %0d", frames_verified - target_frames_before));
    end
    repeat (200) @(posedge clk);
    if (s_axis_ready !== 1'b0)
      fail("Phase 3: s_axis_ready should be 0 when transfers exhausted and frame 4 waiting!");
    if (frames_verified != target_frames_before + 3)
      fail("Phase 3: unexpected extra completion while no transfers left!");
    $display("  First 3 of 6 frames completed; s_axis_ready=0 holding frame 4 cleanly for 200 cycles.");

    requeue_target = 3;
    dvb_queue_free();
    axi_dmac_start_transfer();
    wait_all_done(300000, "PHASE 3 RESUME");
    $display("  Phase 3 complete: remaining 3 frames received intact (%0d total verified, errors=%0d)",
             frames_verified, err_count);

    // -----------------------------------------------------------------------
    // PHASE 4: Exact 65536-byte full frame check (verifying partial=0)
    // -----------------------------------------------------------------------
    $display("=== PHASE 4: Exact 65536-byte full frame check (verifying partial=0) ===");
    auto_requeue   = 1'b1;
    requeue_target = DMA_TARGET;
    dvb_queue_free();
    axi_dmac_start_transfer();
    repeat (30) @(posedge clk);
    enqueue_frame(65536, 0, 10, 1'b1);
    enqueue_frame(884,   0, 10, 1'b0);
    wait_all_done(300000, "PHASE 4 FULL FRAME");

    // -----------------------------------------------------------------------
    // PHASE 5 (optional +STRESS_BDELAY / +STRESS_BDELAY300 / +STRESS_IRQLAT):
    //         8 B2B short frames under heavy B delay or CPU ISR latency
    // -----------------------------------------------------------------------
    if (run_stress_bdelay || run_stress_bdelay300 || run_stress_irqlat) begin
      $display("=== PHASE 5: STRESS (bdelay=%0b bdelay300=%0b irqlat=%0b cap_hw=%0d) ===",
               run_stress_bdelay, run_stress_bdelay300, run_stress_irqlat, cap_hw_inflight);
      if (run_stress_bdelay300) axi_delay_mode = 3;
      else                      axi_delay_mode = 1;
      if (run_stress_irqlat) irq_latency_cycles = 250;
      repeat (30) @(posedge clk);
      for (int k = 0; k < 8; k++) begin
        enqueue_frame(4 + (k % 3) * 4, 0, 0); // 4B, 8B, 12B back-to-back!
      end
      wait_all_done(300000, "PHASE 5 STRESS");
      $display("  Phase 5 complete: errors=%0d, id_wrap_warnings=%0d, max_active_hw=%0d",
               err_count, warn_id_wrap, max_active_hw_descs);
    end

    $display("=================================================================");
    $display("SIMULATION SUMMARY:");
    $display("  Frames verified (partial) : %0d", frames_verified);
    $display("  Full 65536B checks        : %0d", full_no_partial_seen);
    $display("  AXI3 AW bursts / W beats  : %0d / %0d (B resps=%0d)", total_aw_bursts, total_w_beats, total_b_resps);
    $display("  Odd-word WSTRB=0x0F beats : %0d", odd_wstrb_beats);
    $display("  Peak active HW transfers  : %0d (peak pending AW=%0d)", max_active_hw_descs, max_pending_aw);
    $display("  2-bit HW ID wrap warnings : %0d", warn_id_wrap);
    $display("  Total errors              : %0d", err_count);
    $display("  RESULT                    : %s", (err_count == 0) ? "PASS" : "FAIL");
    $display("=================================================================");
    $finish;
  end

endmodule
