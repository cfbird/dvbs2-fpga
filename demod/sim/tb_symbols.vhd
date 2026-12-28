-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- dvb_symbols in GHDL itself: symbols (one line each: I Q) at the speed of the radio in, soft bits out.  Slow, but unlike the fast simulation it stops when a number leaves its range.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use std.textio.all;
entity tb_symbols is generic (FIN, FOUT : string; PACE : positive := 41); end entity;
architecture sim of tb_symbols is
  signal clk, rst, sv, mv, stop : std_logic := '0'; signal re, im : signed(11 downto 0) := (others => '0'); signal llr : signed(5 downto 0);
begin
  clk <= not clk after 5 ns when stop = '0' else '0';
  dut : entity work.dvb_symbols port map (clk => clk, rst => rst, s_valid => sv, s_re => re, s_im => im, fcw => open, m_valid => mv, m_ready => '1', m_llr => llr, m_first => open, m_last => open, m_code => open, m_bps => open, lost => open, locked => open, frame => open, missed => open, idle => open, pls => open, like => open, power => open, scale => open, leak => open);
  process
    file f : text open read_mode is FIN; variable l : line; variable a, b : integer;
  begin
    rst <= '1'; for i in 1 to 127 loop wait until rising_edge(clk); end loop; rst <= '0'; for i in 1 to 200 loop wait until rising_edge(clk); end loop;
    while not endfile(f) loop
      readline(f, l); read(l, a); read(l, b); re <= to_signed(a, 12); im <= to_signed(b, 12); sv <= '1'; wait until rising_edge(clk); sv <= '0'; for i in 2 to PACE loop wait until rising_edge(clk); end loop;
    end loop;
    for i in 1 to 40000 loop wait until rising_edge(clk); end loop; stop <= '1'; wait;
  end process;
  process (clk) file g : text open write_mode is FOUT; variable l : line; begin
    if rising_edge(clk) and mv = '1' then write(l, to_integer(llr)); writeline(g, l); end if;
  end process;
end architecture;
