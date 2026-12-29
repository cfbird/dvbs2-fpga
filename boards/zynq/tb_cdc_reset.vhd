-- Clock crossing FIFO of dvb_axis.vhd: numbered words, random resets of either side or both, random pauses.  No word may come twice or out of order; when things have settled after a reset, none may be missing.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all;
entity tb_cdc_reset is generic (WP : positive := 5; RP : positive := 7; SEED : positive := 1); end;
architecture t of tb_cdc_reset is
  signal wc, rc, wrst, rrst, wv, wr, rv, rr : std_logic := '0'; signal wd, rd : std_logic_vector(31 downto 0) := (others => '0'); signal drops : unsigned(7 downto 0); signal done, stop : boolean := false; signal quiet : boolean := true;
begin
  wc <= not wc after WP * 1 ns when not stop; rc <= not rc after RP * 1 ns when not stop;
  dut : entity work.dvb_cdc_fifo generic map (AB => 4) port map (wc, wrst, wv, wr, wd, rc, rrst, rv, rr, rd, drops);
  process begin      -- resets: a quarter of them only reading, a quarter only writing, half both but not at the same moment
    for i in 1 to 400 loop
      wait for (50 + (i * 7919 * SEED) mod 3000) * 1 ns; quiet <= false;
      case i mod 4 is when 0 => rrst <= '1'; when 1 => wrst <= '1'; when 2 => wrst <= '1'; wait for 23 ns; rrst <= '1'; when others => rrst <= '1'; wait for 31 ns; wrst <= '1'; end case;
      wait for (1 + (i * 104729) mod 150) * 1 ns; rrst <= '0'; wait for (i * 31) mod 90 * 1 ns; wrst <= '0'; wait for 1 us; quiet <= true;      -- 1 us: buffer thrown away
    end loop; wait for 2 us; done <= true; wait for 200 ns; stop <= true; wait;
  end process;
  process (wc) variable s1, s2 : positive := SEED; variable u : real; variable n : unsigned(31 downto 0) := x"00000001"; begin
    if rising_edge(wc) then if wv = '1' and wr = '1' and wrst = '0' then n := n + 1; end if; uniform(s1, s2, u); if u < 0.4 then wv <= '1'; else wv <= '0'; end if; wd <= std_logic_vector(n); end if;
  end process;
  process (rc) variable s1, s2 : positive := SEED + 5; variable u : real; variable last, taken : natural := 0; variable calm : natural := 0; begin
    if rising_edge(rc) then
      if quiet then calm := calm + 1; else calm := 0; end if;
      if rv = '1' and rr = '1' and rrst = '0' then
        assert to_integer(unsigned(rd)) > last report "word " & integer'image(to_integer(unsigned(rd))) & " after " & integer'image(last) severity failure;
        assert calm < 40 or to_integer(unsigned(rd)) = last + 1 report "missing between " & integer'image(last) & " and " & integer'image(to_integer(unsigned(rd))) severity failure;
        last := to_integer(unsigned(rd)); taken := taken + 1;
      end if;
      uniform(s1, s2, u); if u < 0.9 then rr <= '1'; else rr <= '0'; end if;
      if done and rv = rv then report "good: " & integer'image(taken) & " words read, last number " & integer'image(last); end if;
    end if;
  end process;
end;
