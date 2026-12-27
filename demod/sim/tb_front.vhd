-- SPDX-License-Identifier: CERN-OHL-W-2.0
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use std.textio.all;
entity tb_front is generic (FIN, FOUT : string; FCW : integer := 0; GAP : natural := 0; LANES : positive := 5); end entity;
architecture sim of tb_front is
  signal clk, rst : std_logic := '1'; signal sv, sr, mv : std_logic := '0'; signal re, im : signed(15 downto 0) := (others => '0'); signal yr, yi : signed(11 downto 0); signal done : boolean := false;
begin
  clk <= not clk after 5 ns when not done;
  dut : entity work.dvb_front generic map (LANES) port map (clk, rst, to_signed(FCW, 32), sv, sr, re, im, mv, yr, yi, open);
  process file f : text open read_mode is FIN; variable l : line; variable a, b : integer; variable n : natural := 0; begin
    wait for 100 ns; wait until rising_edge(clk); rst <= '0';
    while not endfile(f) loop
      readline(f, l); read(l, a); read(l, b); re <= to_signed(a, 16); im <= to_signed(b, 16); sv <= '1'; loop wait until rising_edge(clk); exit when sr = '1'; end loop; n := n + 1;
      if GAP > 0 then sv <= '0'; for i in 1 to (n * 7919) mod (GAP + 1) loop wait until rising_edge(clk); end loop; end if;
    end loop;
    sv <= '0'; for i in 1 to 300 loop wait until rising_edge(clk); end loop; report integer'image(n) & " samples in " & time'image(now); done <= true; wait;
  end process;
  process (clk) file f : text open write_mode is FOUT; variable l : line; begin
    if rising_edge(clk) and mv = '1' then write(l, to_integer(yr)); write(l, ' '); write(l, to_integer(yi)); writeline(f, l); end if;
  end process;
end architecture;
