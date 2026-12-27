-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- dummy_frame_generator alone: m_tready is low for one clock when symbol PAUSE_AT (counted from 0 over all frames) is due; -1 = never.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use std.textio.all;
entity tb_dummygen is generic (PAUSE_AT, TOTAL : integer; FOUT : string); end;
architecture t of tb_dummygen is
  signal clk, rst : std_logic := '1'; signal mv, ml, mr, gen : std_logic := '0'; signal q : std_logic_vector(31 downto 0); signal done : boolean := false; signal n : integer := 0; signal paused : boolean := false;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns; gen <= not rst;
  mr <= '0' when n = PAUSE_AT and not paused else '1';
  dut : entity work.dummy_frame_generator generic map (32) port map (clk => clk, rst => rst, generate_frame => gen, m_tready => mr, m_tvalid => mv, m_tlast => ml, m_tdata => q);
  process (clk) file fo : text open write_mode is FOUT; variable lo : line; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1; if n = PAUSE_AT and mv = '1' then paused <= true; end if;
      if mv = '1' and mr = '1' then idle := 0; write(lo, to_integer(signed(q(15 downto 0)))); write(lo, ' '); write(lo, to_integer(signed(q(31 downto 16)))); write(lo, ' '); write(lo, std_logic'pos(ml) - 2); writeline(fo, lo); n <= n + 1; end if;
      if n >= TOTAL or idle > 20000 then done <= true; end if;
    end if;
  end process;
end;
