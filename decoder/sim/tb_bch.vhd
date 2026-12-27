-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- BCH decoder and descrambler alone: code words from a file (code number and number of bytes, then the bytes), output bytes with the flags to a file.  STALL = 1: pauses on both sides.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all;
entity tb_bch is generic (STALL, FRAMES : integer; FIN, FOUT : string); end;
architecture t of tb_bch is
  signal clk, rst : std_logic := '1'; signal sv, sr, sl, bv, br, bl, bok, mv, mr, ml, hok : std_logic := '0'; signal sd, bd, md : std_logic_vector(7 downto 0) := x"00"; signal code, bc : unsigned(5 downto 0) := (others => '0'); signal bf : unsigned(3 downto 0); signal done : boolean := false; signal cyc : integer := 0;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns; cyc <= cyc + 1 when rising_edge(clk);
  u1 : entity work.bch_dec port map (clk, rst, code, sv, sr, sl, sd, bv, br, bl, bd, bok, bf, bc);
  u2 : entity work.bb_descr port map (clk, rst, bv, bl, mr, bd, br, mv, ml, md, hok);
  process file f : text open read_mode is FIN; variable l : line; variable a, n : integer; variable b : std_logic_vector(7 downto 0); variable s1 : positive := 5; variable s2 : positive := 9; variable u : real; begin
    wait until rst = '0'; wait until rising_edge(clk);
    for k in 1 to FRAMES loop
      readline(f, l); read(l, a); read(l, n); readline(f, l);
      for i in 1 to n loop
        if STALL = 1 then uniform(s1, s2, u); if u < 0.2 then sv <= '0'; wait until rising_edge(clk); end if; end if;
        hread(l, b); sd <= b; sv <= '1'; if i = n then sl <= '1'; code <= to_unsigned(a, 6); else sl <= '0'; code <= "111111"; end if; wait until rising_edge(clk) and sr = '1';
      end loop; sv <= '0';
    end loop; wait;
  end process;
  process (clk) variable s1 : positive := 7; variable s2 : positive := 3; variable u : real; begin if rising_edge(clk) then uniform(s1, s2, u); if STALL = 1 and u < 0.5 then mr <= '0'; else mr <= '1'; end if; end if; end process;
  process (clk) file f : text open write_mode is FOUT; variable l : line; variable n : integer := 0; variable idle : integer := 0; variable okd : std_logic; variable fx : integer; begin
    if rising_edge(clk) then idle := idle + 1; if bv = '1' and br = '1' then okd := bok; fx := to_integer(bf); end if;
      if mv = '1' and mr = '1' then idle := 0; hwrite(l, md); if ml = '1' then write(l, ' '); write(l, std_logic'pos(okd) - 2); write(l, ' '); write(l, fx); write(l, ' '); write(l, std_logic'pos(hok) - 2); write(l, ' '); write(l, cyc); writeline(f, l); n := n + 1; end if; end if;
      if n = FRAMES or idle > 500000 then done <= true; end if;
    end if;
  end process;
end;
