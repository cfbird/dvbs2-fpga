// SPDX-License-Identifier: CERN-OHL-W-2.0
// The whole design of selftest.tcl with Xilinx' model of the processor: samples into memory, one DMA transfer out, one transfer per frame back in.  Run by selftest_sim.tcl.
`timescale 1ns / 1ps
module tb_selftest;
  reg clk = 0, rstn = 0;
  always #10 clk = ~clk;
  wire w_clk = clk, w_rstn = rstn;
  selftest_wrapper dut (.FIXED_IO_ps_clk(w_clk), .FIXED_IO_ps_porb(w_rstn), .FIXED_IO_ps_srstb(w_rstn));
  `define PS dut.selftest_i.ps.inst
  localparam RX = 32'h7C440000, DMA = 32'h7C450000, FROM = 32'h3C000000, TO = 32'h3E000000;      // the same as in selftest_run.cpp
  reg [1023:0] hex, out; integer bytes, frames, f, fo, i, wait_us; reg [31:0] v; reg [1:0] r; reg quiet; reg [4095:0] w; integer len;
  task wr(input [31:0] a, input [31:0] d); begin `PS.write_data(a, 4, d, r); if (r != 0) begin $display("FAIL write %h: answer %0d", a, r); $finish; end end endtask
  task rd(input [31:0] a, output [31:0] d); begin `PS.read_data(a, 4, d, r); if (r != 0) begin $display("FAIL read %h: answer %0d", a, r); $finish; end end endtask
  task clear; begin wr(DMA, 4); v = 4; while (v[2]) begin #1000 rd(DMA, v); end end endtask                 // reset of the DMA, both directions
  task go; begin
    wr(RX, 32'h1905); #3000;                                                  // 25 passes, enabled, restart
    wr(DMA + 'h30, 1); wr(DMA + 'h48, TO); wr(DMA + 'h58, 32'h10000);         // memory for the first frame
    wr(DMA + 'h00, 1); wr(DMA + 'h18, FROM); wr(DMA + 'h28, bytes);           // all samples
  end endtask
  initial begin
    if (!$value$plusargs("HEX=%s", hex) || !$value$plusargs("OUT=%s", out) || !$value$plusargs("BYTES=%d", bytes) || !$value$plusargs("FRAMES=%d", frames)) begin $display("FAIL HEX, OUT, BYTES, FRAMES"); $finish; end
    #200 rstn = 1; #200 `PS.fpga_soft_reset(32'h1); #400 `PS.fpga_soft_reset(32'h0); #4000;
    `PS.pre_load_mem_from_file(hex, FROM, bytes);
    rd(RX + 4, v); $display("receiver %h", v); if (v[31:24] != 8'hD5) begin $display("FAIL no receiver"); $finish; end
    // a first run that is broken off: one frame is fetched, the next fills the output until everything stands still
    go; v = 0; while (!v[12]) begin #10000 rd(DMA + 'h34, v); if (v[6:4] != 0) begin $display("FAIL DMA error, status %h", v); $finish; end end
    #1500000 rd(RX + 'h2C, v); $display("broken off after %0d frames", v);
    // then as selftest_run.cpp does it: stop, empty the output, start again.  Nothing of the first run may appear
    wr(RX, 32'h1901); clear; wr(DMA + 'h30, 1); v = 32'h1000; i = 0;
    while (v[12] && i < 16) begin wr(DMA + 'h48, TO); wr(DMA + 'h58, 32'h10000); #200000 rd(DMA + 'h34, v); if (v[12]) begin wr(DMA + 'h34, 32'h1000); i = i + 1; end end
    $display("left over: %0d", i); if (i == 0) begin $display("FAIL the first run left nothing behind, so this proves nothing"); $finish; end clear; go;
    fo = $fopen(out, "w"); quiet = 0;
    for (f = 0; f < frames && !quiet; f = f + 1) begin
      v = 0; wait_us = 0;
      while (!v[12] && v[6:4] == 0 && !quiet) begin #10000 rd(DMA + 'h34, v); wait_us = wait_us + 10; if (wait_us > 4000) quiet = 1; end
      if (v[6:4] != 0) begin $display("FAIL DMA error, status %h", v); $finish; end
      if (!quiet) begin
        wr(DMA + 'h34, 32'h1000); rd(DMA + 'h58, v);                          // bytes of this frame: TLAST ended the transfer
        $display("frame %0d: %0d bytes at %0t", f, v, $time); $fwrite(fo, "length %0d\n", v);
        len = v;
        wr(DMA + 'h48, TO + (f + 1) * 32'h10000); wr(DMA + 'h58, 32'h10000);  // memory for the next frame
        for (i = 0; i < len; i = i + 4) begin `PS.read_mem(TO + f * 32'h10000 + i, 4, w); $fwrite(fo, "%08x%s\n", w[31:0], i + 4 == len ? " end" : ""); end
      end
    end
    if (quiet) begin $display("FAIL only %0d of %0d frames", f - 1, frames); $finish; end
    rd(RX + 'h2C, v); $display("receiver counted %0d frames", v); rd(RX + 'h28, v); $display("lost at the input: %0d", v); rd(RX + 'h24, v); $display("overruns: %0d", v);
    rd(DMA + 'h04, v); $display("sample DMA status %h", v); if (v[6:4] != 0) begin $display("FAIL DMA error"); $finish; end
    $fclose(fo); $display("done"); $finish;
  end
endmodule
