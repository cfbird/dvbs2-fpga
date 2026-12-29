-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Frames of soft bits from a file (first line of a frame: code number, largest number of iterations, number of bits, optional bps (0/2: QPSK, 1/3: 8PSK, 4: 16APSK, 5: 32APSK), hurry_on, hurry_off), decided bytes to a file.  STALL = 1: pauses on both sides.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all; use work.ldpc_dec_pkg.all;
entity tb_ldpc is generic (STALL, FRAMES, P, RESET_AT : integer; FIN, FOUT : string); end;
architecture t of tb_ldpc is
  signal clk, rst : std_logic := '1'; signal sv, sr, mv, mr, ml, ok, hurry, in_run : std_logic := '0'; signal bps : unsigned(2 downto 0) := to_unsigned(2, 3); signal llr : signed(5 downto 0) := (others => '0'); signal code : unsigned(5 downto 0) := (others => '0'); signal mi, it : unsigned(5 downto 0) := (others => '0'); signal md : std_logic_vector(7 downto 0); signal done : boolean := false; signal cyc, rc, li, f_n : integer := 0; signal f_hon, f_hoff : integer := -1;
begin
  clk <= not clk after 5 ns when not done; rst <= '1' when cyc < 10 or (cyc >= RESET_AT and cyc < RESET_AT + 3) else '0'; cyc <= cyc + 1 when rising_edge(clk);
  -- hurry_on < 0: off; = 0: from halfway through LOAD (until hurry_off in RUN, or next frame if < 0); > 0: at clock hurry_on of RUN
  hurry <= '1' when rst = '0' and f_hon >= 0 and ((f_hon = 0 and in_run = '0' and li >= f_n / 2) or (in_run = '1' and rc >= f_hon and (f_hoff < 0 or rc < f_hoff))) else '0';
  dut : entity work.ldpc_dec generic map (P) port map (clk, rst, code, mi, sv, sr, llr, mv, mr, ml, md, ok, it, open, bps, hurry);
  process (clk) begin if rising_edge(clk) then if rst = '1' or in_run = '0' then rc <= 0; else rc <= rc + 1; end if; end if; end process;
  process file f : text; variable l : line; variable a, b, n, m, hon, hoff : integer; variable g : boolean; variable s1 : positive := 5; variable s2 : positive := 9; variable u : real; begin
    sv <= '0'; in_run <= '0'; f_hon <= -1; f_hoff <= -1; li <= 0; if rst = '1' then wait until rst = '0'; end if; wait until rising_edge(clk); file_open(f, FIN, read_mode);        -- a reset starts the file again
    all_frames : for k in 1 to FRAMES loop
      readline(f, l); read(l, a); read(l, b); read(l, n); m := 2; hon := -1; hoff := -1;
      read(l, m, g); if g then read(l, hon, g); end if; if g then read(l, hoff, g); end if;
      code <= to_unsigned(a, 6); mi <= to_unsigned(b, 6); if m = 0 then bps <= to_unsigned(2, 3); elsif m = 1 then bps <= to_unsigned(3, 3); else bps <= to_unsigned(m, 3); end if;
      for i in 1 to n loop
        if STALL = 1 then uniform(s1, s2, u); if u < 0.1 then sv <= '0'; wait until rising_edge(clk); end if; end if;
        readline(f, l); read(l, a); llr <= to_signed(a, 6); sv <= '1'; wait until rising_edge(clk) and (sr = '1' or rst = '1'); exit all_frames when rst = '1';
        if i = 1 then code <= "101010"; mi <= "111111"; bps <= not bps; f_hon <= hon; f_hoff <= hoff; f_n <= n; in_run <= '0'; end if;
        li <= i; if i = n then in_run <= '1'; end if;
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
