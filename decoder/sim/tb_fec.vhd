-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- The whole chain fec_dec: soft bits of frames from a file (code number, largest number of iterations, number of bits, then the soft bits), baseband frames with their flags to a file.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all;
entity tb_fec is generic (STALL, FRAMES : integer; FIN, FOUT : string); end;
architecture t of tb_fec is
  signal clk, rst : std_logic := '1'; signal sv, sr, mv, mr, ml, ok, hok : std_logic := '0'; signal llr : signed(5 downto 0) := (others => '0'); signal code, mi, it, mc : unsigned(5 downto 0) := (others => '0'); signal md : std_logic_vector(7 downto 0); signal fx : unsigned(3 downto 0); signal done : boolean := false; signal cyc : integer := 0;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns; cyc <= cyc + 1 when rising_edge(clk);
  dut : entity work.fec_dec port map (clk, rst, code, mi, sv, sr, llr, mv, mr, ml, md, ok, hok, fx, it, mc);
  process file f : text open read_mode is FIN; variable l : line; variable a, b, n : integer; variable s1 : positive := 5; variable s2 : positive := 9; variable u : real; begin
    wait until rst = '0'; wait until rising_edge(clk);
    for k in 1 to FRAMES loop
      readline(f, l); read(l, a); read(l, b); read(l, n); code <= to_unsigned(a, 6); mi <= to_unsigned(b, 6);
      for i in 1 to n loop
        if STALL = 1 then uniform(s1, s2, u); if u < 0.1 then sv <= '0'; wait until rising_edge(clk); end if; end if;
        readline(f, l); read(l, a); llr <= to_signed(a, 6); sv <= '1'; wait until rising_edge(clk) and sr = '1'; if i = 1 then code <= "101010"; mi <= "111111"; end if;
      end loop; sv <= '0';
    end loop; wait;
  end process;
  process (clk) variable s1 : positive := 7; variable s2 : positive := 3; variable u : real; begin if rising_edge(clk) then uniform(s1, s2, u); if STALL = 1 and u < 0.5 then mr <= '0'; else mr <= '1'; end if; end if; end process;
  process (clk) file f : text open write_mode is FOUT; variable l : line; variable n : integer := 0; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1;
      if mv = '1' and mr = '1' then idle := 0; hwrite(l, md); if ml = '1' then for v in 0 to 5 loop write(l, ' '); case v is when 0 => write(l, std_logic'pos(ok) - 2); when 1 => write(l, std_logic'pos(hok) - 2); when 2 => write(l, to_integer(fx)); when 3 => write(l, to_integer(it)); when 4 => write(l, to_integer(mc)); when 5 => write(l, cyc); end case; end loop; writeline(f, l); n := n + 1; end if; end if;
      if n = FRAMES or idle > 4000000 then done <= true; end if;
    end if;
  end process;
end;
