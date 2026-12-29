// SPDX-License-Identifier: CERN-OHL-W-2.0
// Samples from a file into dvb_axis, output words into a file.  The same bench runs the design itself and the circuit that Vivado made of it (netlist.sh), and the two files must be equal.
`timescale 1ns / 1ps
module tb_netlist;
  reg aclk = 0, sclk = 0, aresetn = 0, sresetn = 0;
  always #5 aclk = ~aclk;                       // 100 MHz
  always #22.51 sclk = ~sclk;                   // a sample every second clock: 9 clocks of aclk per sample
  reg s_v = 0; wire s_r; reg [31:0] s_d = 0;
  wire m_v, m_l; reg m_r = 1; wire [31:0] m_d; wire [3:0] m_k;
  reg [5:0] awa = 0, ara = 0; reg awv = 0, wv = 0, br = 0, arv = 0, rr = 0; reg [31:0] wd = 0;
  wire awr, wr, bv, arr, rv; wire [1:0] bre, rre; wire [31:0] rd;

  dvb_axis dut (.aclk(aclk), .aresetn(aresetn), .s_axis_aclk(sclk), .s_axis_aresetn(sresetn), .s_axis_tvalid(s_v), .s_axis_tready(s_r), .s_axis_tdata(s_d),
    .m_axis_tvalid(m_v), .m_axis_tready(m_r), .m_axis_tdata(m_d), .m_axis_tkeep(m_k), .m_axis_tlast(m_l),
    .s_axi_awaddr(awa), .s_axi_awvalid(awv), .s_axi_awready(awr), .s_axi_wdata(wd), .s_axi_wstrb(4'hf), .s_axi_wvalid(wv), .s_axi_wready(wr),
    .s_axi_bresp(bre), .s_axi_bvalid(bv), .s_axi_bready(br), .s_axi_araddr(ara), .s_axi_arvalid(arv), .s_axi_arready(arr),
    .s_axi_rdata(rd), .s_axi_rresp(rre), .s_axi_rvalid(rv), .s_axi_rready(rr));

  integer fi, fo, n, k = 0, i, ended = 0; reg [31:0] w; reg [1023:0] fin, fout; reg half = 0; integer c = 0;
  initial begin
    if (!$value$plusargs("IN=%s", fin) || !$value$plusargs("OUT=%s", fout)) begin $display("IN and OUT are missing"); $finish; end
    fi = $fopen(fin, "rb"); fo = $fopen(fout, "w");
    #500 @(negedge aclk) aresetn = 1; @(negedge sclk) sresetn = 1;
    repeat (200) @(negedge aclk);
    awa = 0; wd = 32'h1905; awv = 1; wv = 1; br = 1;       // 25 passes, enabled, restart
    @(posedge aclk); while (!(awr && wr)) @(posedge aclk); @(negedge aclk) awv = 0; wv = 0;
    repeat (300) @(negedge aclk);
    while (!ended) begin
      @(negedge sclk); half = ~half; s_v = 0;
      if (half) begin
        n = $fread(w, fi);                      // the first byte of the file is the top one of w
        if (n == 4) begin s_d = {w[7:0], w[15:8], w[23:16], w[31:24]}; s_v = 1; k = k + 1; end else ended = 1;
      end
    end
    repeat (60000) @(negedge aclk);
    for (i = 0; i < 13; i = i + 1) begin
      ara = i * 4; arv = 1; rr = 0; @(posedge aclk); while (!arr) @(posedge aclk); @(negedge aclk) arv = 0; while (!rv) @(negedge aclk);
      $fwrite(fo, "register %02x %08x\n", i * 4, rd); rr = 1; @(negedge aclk) rr = 0;
    end
    $display("%0d samples, end at %0t", k, $time); $fclose(fo); $finish;
  end
  always @(negedge aclk) begin c = c + 1; m_r = (c % 19) >= 3; end
  always @(posedge aclk) if (aresetn && m_v && m_r) $fwrite(fo, "%08x%s\n", m_d, m_l ? " end" : "");
endmodule
