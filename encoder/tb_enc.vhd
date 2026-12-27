-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Feeds packed BBFRAMEs (hex bytes, one frame per line block) to dvbs2_encoder and writes the output symbols as signed integers "I Q last".
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use std.textio.all;
use work.dvb_utils_pkg.all;
entity tb_enc is generic (CONST, RATE, FRAME : string; PIL : integer := 1; BYTES, FRAMES : integer; FIN, FOUT : string); end;
architecture t of tb_enc is
  signal clk, rst : std_logic := '1'; signal v, r, l, mv, ml : std_logic := '0'; signal d : std_logic_vector(7 downto 0); signal q : std_logic_vector(31 downto 0);
  signal pl : std_logic; signal done : boolean := false; signal n_out : integer := 0;
  signal c : constellation_t; signal f : frame_type_t; signal cr : code_rate_t;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns;
  c <= constellation_t'value(CONST); f <= frame_type_t'value(FRAME); cr <= code_rate_t'value(RATE); pl <= '1' when PIL = 1 else '0';
  dut : entity work.dvbs2_encoder port map (clk => clk, rst => rst,
    s_axi_awvalid => '0', s_axi_awready => open, s_axi_awaddr => (others => '0'), s_axi_wvalid => '0', s_axi_wready => open, s_axi_wdata => (others => '0'), s_axi_wstrb => "0000",
    s_axi_arvalid => '0', s_axi_arready => open, s_axi_araddr => (others => '0'), s_axi_rvalid => open, s_axi_rready => '1', s_axi_rdata => open, s_axi_rresp => open,
    s_axi_bvalid => open, s_axi_bready => '1', s_axi_bresp => open,
    s_constellation => c, s_frame_type => f, s_code_rate => cr, s_pilots => pl, s_tvalid => v, s_tdata => d, s_tkeep => "1", s_tlast => l, s_tready => r,
    m_tready => '1', m_tvalid => mv, m_tlast => ml, m_tdata => q);
  process file fi : text open read_mode is FIN; variable li : line; variable b : std_logic_vector(7 downto 0); begin
    wait until rst = '0'; wait until rising_edge(clk);
    for k in 1 to FRAMES loop for i in 1 to BYTES loop
      readline(fi, li); hread(li, b); d <= b; v <= '1'; if i = BYTES then l <= '1'; else l <= '0'; end if; wait until rising_edge(clk) and r = '1';
    end loop; end loop; v <= '0'; l <= '0'; wait;
  end process;
  process(clk) file fo : text open write_mode is FOUT; variable lo : line; variable n : integer := 0; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1;
      if mv = '1' then idle := 0; write(lo, to_integer(signed(q(15 downto 0)))); write(lo, ' '); write(lo, to_integer(signed(q(31 downto 16)))); write(lo, ' '); write(lo, std_logic'pos(ml) - 2); writeline(fo, lo);
        if ml = '1' then n := n + 1; end if; end if;
      if n = FRAMES or idle > 2000000 then done <= true; if n < FRAMES then report "timeout, frames out: " & integer'image(n) severity warning; end if; end if;
    end if;
  end process;
end;
