-- SPDX-License-Identifier: CERN-OHL-W-2.0
library std; use std.env.all; library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all; use work.dvb_types.all; use work.ctl.all;
entity tb_queue is generic (SCENARIO : natural := 0); end;
architecture t of tb_queue is
  signal clk : std_logic := '0'; signal rst : std_logic := '1'; signal done : boolean := false; signal restart_tested : boolean := false;
  signal sv : std_logic := '0'; signal re, im : signed(11 downto 0) := (others => '0');
  signal fcw : signed(31 downto 0); signal jv : std_logic; signal jb : job_t;
  signal mem_addr : unsigned(10 downto 0) := (others => '0'); signal mem_free : std_logic; signal mem_q : cpx9_t;
  signal wr_valid : std_logic; signal wr_addr : unsigned(10 downto 0); signal locked : std_logic; signal pls : std_logic_vector(7 downto 0);
  signal frame, missed : std_logic; signal like : unsigned(35 downto 0); signal power : unsigned(23 downto 0); signal scale : unsigned(15 downto 0); signal overrun, idle : std_logic;
  signal starts : natural := 0; signal collision_n : unsigned(16 downto 0) := (others => '0'); signal forced_verify : boolean := false; signal old_run : std_logic := '0';
begin
  clk <= not clk after 5 ns when not done;
  dut : entity work.dvb_track port map (clk, rst, sv, re, im, fcw, jv, jb, mem_addr, mem_free, mem_q, wr_valid, wr_addr, locked, pls, frame, missed, like, power, scale, overrun, idle);
  process
    variable k : natural := 0;
  begin
    for i in 0 to 3 loop wait until falling_edge(clk); end loop; rst <= '0';
    while not done loop
      wait until falling_edge(clk);
      req_found <= '0'; req_mag <= (others => '0');
      if k = 90 then req_found <= '1'; req_mag <= to_unsigned(100, 21); end if;
      if k = 91 then req_found <= '1'; req_mag <= to_unsigned(200, 21); end if;
      if SCENARIO = 3 and k = 426 then req_found <= '1'; req_mag <= to_unsigned(150, 21); end if;
      sv <= '1'; if SCENARIO = 4 then re <= to_signed(-2048, 12); im <= to_signed(-2048, 12); else re <= to_signed(2047, 12); im <= to_signed(2047, 12); end if;
      wait until falling_edge(clk); sv <= '0'; req_found <= '0';
      for j in 1 to 14 loop wait until falling_edge(clk); end loop;
      k := k + 1;
      if SCENARIO = 2 and <<signal dut.pend : std_logic>> = '1' then
        rst <= '1'; for q in 1 to 3 loop wait until falling_edge(clk); end loop;
        assert <<signal dut.pend : std_logic>> = '0' severity error;
        assert <<signal dut.pdp_q : unsigned(27 downto 0)>> = 0 and <<signal dut.nd_q : unsigned(10 downto 0)>> = 0 severity error;
        rst <= '0'; report "PASS restart clears pend and power queue" severity note; restart_tested <= true; wait;
      end if;
    end loop;
  end process;
  process
  begin
    wait until falling_edge(clk);
    if restart_tested then done <= true; stop; end if;
    old_run <= <<signal dut.run : std_logic>>;
    if SCENARIO = 4 and old_run = '0' and <<signal dut.run : std_logic>> = '1' then
      report "APSK run n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) & " h0=" & natural'image(to_integer(<<signal dut.h0 : unsigned(16 downto 0)>>)) & " nd=" & natural'image(to_integer(<<signal dut.nd : unsigned(14 downto 0)>>)) & " pdp=" & natural'image(to_integer(<<signal dut.pdp : unsigned(31 downto 0)>>)) severity note;
      assert to_integer(<<signal dut.nd : unsigned(14 downto 0)>>) = to_integer(<<signal dut.n : unsigned(16 downto 0)>>) - to_integer(<<signal dut.h0 : unsigned(16 downto 0)>>) - 90 severity error;
      assert to_integer(<<signal dut.pdp : unsigned(31 downto 0)>>) = to_integer(<<signal dut.nd : unsigned(14 downto 0)>>) * 131072 severity error;
      report "PASS two-search APSK replay power/count" severity note; stop;
    end if;
    if <<signal dut.h_done : std_logic>> = '1' and starts = 1 and SCENARIO /= 3 then hdr_accept <= '1'; end if;
    if <<signal dut.h_done : std_logic>> = '1' and starts = 2 and SCENARIO = 5 then hdr_accept <= '0'; end if;
    if <<signal dut.h_done : std_logic>> = '1' then report "h_done n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) & " pend=" & std_logic'image(<<signal dut.pend : std_logic>>) severity note; end if;
    if <<signal dut.h_start : std_logic>> = '1' then
      starts <= starts + 1;
      report "h_start " & natural'image(starts + 1) & " n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) & " hstart=" & natural'image(to_integer(<<signal dut.hstart : unsigned(16 downto 0)>>)) & " from_q=" & std_logic'image(<<signal dut.h_from_q : std_logic>>) severity note;
      if SCENARIO = 5 and starts = 3 then
        report "VERIFY-failure queued relaunch n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) severity note; stop;
      end if;
      if SCENARIO = 3 and starts = 2 then
        assert <<signal dut.hstart : unsigned(16 downto 0)>> = 337 report "the weaker trigger in the symbol of the launch was lost" severity failure;
        report "PASS weaker trigger in the symbol of the launch comes next" severity note; stop;
      end if;
      if starts = 0 then
        assert <<signal dut.hstart : unsigned(16 downto 0)>> = 1 severity error;
      elsif starts = 1 then
        assert <<signal dut.h_from_q : std_logic>> = '1' severity error;
        if SCENARIO = 0 or SCENARIO = 4 or SCENARIO = 5 then assert <<signal dut.hstart : unsigned(16 downto 0)>> = 2 severity error;
        elsif SCENARIO = 3 then
          assert <<signal dut.hstart : unsigned(16 downto 0)>> = 2 severity error;
          assert <<signal dut.n : unsigned(16 downto 0)>> = 427 severity error;
          null;
        else assert <<signal dut.hstart : unsigned(16 downto 0)>> = collision_n - 90 severity error; end if;
      end if;
    end if;
    if SCENARIO = 5 and starts = 3 and <<signal dut.h_done : std_logic>> = '1' then
      force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21);
      wait until falling_edge(clk); force_valid <= '0'; force_found <= '0';
    end if;
    if SCENARIO = 0 and starts = 3 and <<signal dut.h_done : std_logic>> = '1' and not forced_verify then
      forced_verify <= true;
      for q in 1 to 6 loop wait until falling_edge(clk); end loop;
      force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21);
      wait until falling_edge(clk); force_valid <= '0'; force_found <= '0';
      wait until falling_edge(clk);
      assert <<signal dut.pend : std_logic>> = '0' report "VERIFY success did not clear same-edge pend" severity error;
      assert locked = '1' severity error;
      report "PASS VERIFY-to-LOCK clears same-edge trigger" severity note; done <= true; stop;
    end if;
    if SCENARIO = 1 and starts = 1 and <<signal dut.h_done : std_logic>> = '1' then
      collision_n <= <<signal dut.n : unsigned(16 downto 0)>>;
      force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21);
      wait until falling_edge(clk); force_valid <= '0'; force_found <= '0';
    end if;
    if SCENARIO = 1 and starts = 2 and <<signal dut.h_done : std_logic>> = '1' then
      for q in 1 to 8 loop wait until falling_edge(clk); end loop;
      assert <<signal dut.h0 : unsigned(16 downto 0)>> = collision_n - 90 severity error;
      report "PASS h_done collision replaces and launches strongest pend" severity note; done <= true; stop;
    end if;
  end process;
  process
  begin
    wait for 4 ms;
    assert false report "watchdog" severity failure;
  end process;
end;
