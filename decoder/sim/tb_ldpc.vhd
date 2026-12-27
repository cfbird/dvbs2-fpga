-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Frames of soft bits from a file (first line of a frame: code number and largest number of iterations), decided bytes to a file.  STALL = 1: pauses on both sides.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all; use work.ldpc_dec_pkg.all;
entity tb_ldpc is generic (STALL, FRAMES, P, RESET_AT : integer; FIN, FOUT : string); end;
architecture t of tb_ldpc is
  signal clk, rst : std_logic := '1'; signal sv, sr, mv, mr, ml, ok : std_logic := '0'; signal llr : signed(5 downto 0) := (others => '0'); signal code : unsigned(5 downto 0) := (others => '0'); signal mi, it : unsigned(5 downto 0) := (others => '0'); signal md : std_logic_vector(7 downto 0); signal done : boolean := false; signal cyc : integer := 0;
begin
  clk <= not clk after 5 ns when not done; rst <= '1' when cyc < 10 or (cyc >= RESET_AT and cyc < RESET_AT + 3) else '0'; cyc <= cyc + 1 when rising_edge(clk);
  dut : entity work.ldpc_dec generic map (P) port map (clk, rst, code, mi, sv, sr, llr, mv, mr, ml, md, ok, it, open);
  process file f : text; variable l : line; variable a, b, n : integer; variable s1 : positive := 5; variable s2 : positive := 9; variable u : real; begin
    sv <= '0'; if rst = '1' then wait until rst = '0'; end if; wait until rising_edge(clk); file_open(f, FIN, read_mode);        -- a reset starts the file again
    all_frames : for k in 1 to FRAMES loop
      readline(f, l); read(l, a); read(l, b); read(l, n); code <= to_unsigned(a, 6); mi <= to_unsigned(b, 6);
      for i in 1 to n loop
        if STALL = 1 then uniform(s1, s2, u); if u < 0.1 then sv <= '0'; wait until rising_edge(clk); end if; end if;
        readline(f, l); read(l, a); llr <= to_signed(a, 6); sv <= '1'; wait until rising_edge(clk) and (sr = '1' or rst = '1'); exit all_frames when rst = '1'; if i = 1 then code <= "101010"; mi <= "111111"; end if;
      end loop; sv <= '0';
    end loop; file_close(f); if rst = '0' then wait until rst = '1'; end if;
  end process;
  process (clk) variable s1 : positive := 7; variable s2 : positive := 3; variable u : real; begin if rising_edge(clk) then uniform(s1, s2, u); if STALL = 1 and u < 0.5 then mr <= '0'; else mr <= '1'; end if; end if; end process;
  process (clk) file f : text open write_mode is FOUT; variable l : line; variable n : integer := 0; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1; if rst = '1' and l /= null then deallocate(l); end if;
      if mv = '1' and mr = '1' then idle := 0; hwrite(l, md); if ml = '1' then write(l, string'(" ")); write(l, std_logic'pos(ok) - 2); write(l, string'(" ")); write(l, to_integer(it)); write(l, string'(" ")); write(l, cyc); writeline(f, l); n := n + 1; end if; end if;
      if n = FRAMES or idle > 2000000 then done <= true; end if;
    end if;
  end process;
end;
