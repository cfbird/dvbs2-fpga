-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- ORI's encoder with dummy frames switched on (register "config", bit 18), then one real frame in between. STALL = 1 holds the output back now and then.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all;
use work.dvb_utils_pkg.all;
entity tb_dummy is generic (STALL, BYTES, TOTAL : integer; FIN, FOUT : string); end;
architecture t of tb_dummy is
  signal clk, rst : std_logic := '1'; signal v, r, l, mv, ml, mr, aw, awr, w, wr : std_logic := '0'; signal d : std_logic_vector(7 downto 0) := x"00"; signal q : std_logic_vector(31 downto 0);
  signal done : boolean := false; signal n : integer := 0;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns;
  dut : entity work.dvbs2_encoder port map (clk => clk, rst => rst,
    s_axi_awvalid => aw, s_axi_awready => awr, s_axi_awaddr => (others => '0'), s_axi_wvalid => w, s_axi_wready => wr, s_axi_wdata => x"00040001", s_axi_wstrb => "1111",
    s_axi_arvalid => '0', s_axi_arready => open, s_axi_araddr => (others => '0'), s_axi_rvalid => open, s_axi_rready => '1', s_axi_rdata => open, s_axi_rresp => open,
    s_axi_bvalid => open, s_axi_bready => '1', s_axi_bresp => open,
    s_constellation => mod_qpsk, s_frame_type => fecframe_short, s_code_rate => C1_2, s_pilots => '0', s_tvalid => v, s_tdata => d, s_tkeep => "1", s_tlast => l, s_tready => r,
    m_tready => mr, m_tvalid => mv, m_tlast => ml, m_tdata => q);
  process begin wait until rst = '0'; wait until rising_edge(clk); aw <= '1'; w <= '1';
    while aw = '1' or w = '1' loop wait until rising_edge(clk); if awr = '1' then aw <= '0'; end if; if wr = '1' then w <= '0'; end if; wait for 1 ns; end loop; wait; end process;
  process file fi : text open read_mode is FIN; variable li : line; variable b : std_logic_vector(7 downto 0); begin
    wait until n = 5000;                                     -- in the middle of the second dummy frame
    for i in 1 to BYTES loop readline(fi, li); hread(li, b); d <= b; v <= '1'; if i = BYTES then l <= '1'; else l <= '0'; end if; wait until rising_edge(clk) and r = '1'; end loop; v <= '0'; l <= '0'; wait;
  end process;
  process(clk) variable s1, s2 : positive := 99; variable u : real; begin if rising_edge(clk) then uniform(s1, s2, u); if STALL = 1 and u < 0.2 then mr <= '0'; else mr <= '1'; end if; end if; end process;
  process(clk) file fo : text open write_mode is FOUT; variable lo : line; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1;
      if mv = '1' and mr = '1' then idle := 0; write(lo, to_integer(signed(q(15 downto 0)))); write(lo, ' '); write(lo, to_integer(signed(q(31 downto 16)))); write(lo, ' '); write(lo, std_logic'pos(ml) - 2); writeline(fo, lo); n <= n + 1; end if;
      if n = TOTAL or idle > 200000 then done <= true; end if;
    end if;
  end process;
end;
