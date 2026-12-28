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
  signal frame, missed : std_logic; signal like : unsigned(35 downto 0); signal power : unsigned(23 downto 0); signal scale : unsigned(15 downto 0); signal overrun, idle, leak : std_logic;
  signal starts : natural := 0; signal collision_n : unsigned(16 downto 0) := (others => '0'); signal forced_verify : boolean := false; signal old_run : std_logic := '0';
  signal cyc : natural := 0;
  signal g_clr, g_stp : std_logic := '0'; signal g_q : std_logic_vector(1 downto 0);
begin
  clk <= not clk after 5 ns when not done;
  dut : entity work.dvb_track port map (clk, rst, sv, re, im, fcw, jv, jb, mem_addr, mem_free, mem_q, wr_valid, wr_addr, locked, pls, frame, missed, like, power, scale, overrun, idle, leak);
  gold_tb : entity work.dvb_gold port map (clk, g_clr, g_stp, g_q);

  process (clk) begin if rising_edge(clk) then cyc <= cyc + 1; end if; end process;

  process
    variable k : natural := 0;
    variable pace : natural := 16;
    variable fpos : natural := 0;
    variable frame_len : natural := 4212;
  begin
    if SCENARIO = 9 then hdr_pls <= x"12"; pace := 41; frame_len := 8190; else hdr_pls <= x"4F"; pace := 16; frame_len := 4212; end if;
    for i in 0 to 3 loop wait until falling_edge(clk); end loop; rst <= '0';
    while not done loop
      wait until falling_edge(clk);
      req_found <= '0'; req_mag <= (others => '0'); g_clr <= '0'; g_stp <= '0';
      if SCENARIO <= 5 then
        if k = 90 then req_found <= '1'; req_mag <= to_unsigned(100, 21); end if;
        if k = 91 then req_found <= '1'; req_mag <= to_unsigned(200, 21); end if;
        if SCENARIO = 3 and k = 426 then req_found <= '1'; req_mag <= to_unsigned(150, 21); end if;
      else
        if k = 90 then req_found <= '1'; req_mag <= to_unsigned(200, 21); end if;
        if SCENARIO = 6 and k = 8425 + 3912 - 1 then req_found <= '1'; req_mag <= to_unsigned(220, 21); end if;
        if SCENARIO = 6 and k = 8425 + 4012 - 1 then req_found <= '1'; req_mag <= to_unsigned(260, 21); end if;
        if SCENARIO = 7 and k = 8425 + 200 - 1 then req_found <= '1'; req_mag <= to_unsigned(250, 21); end if;
      end if;
      sv <= '1';
      if SCENARIO = 4 or SCENARIO = 7 then
        re <= to_signed(-2048, 12); im <= to_signed(-2048, 12);
      elsif SCENARIO = 8 or SCENARIO = 10 or SCENARIO = 11 then
        if k >= 1 then
          fpos := (k - 1) mod frame_len;
          if fpos = 0 then g_clr <= '1'; end if;
          if fpos >= 90 then
            case g_q is
              when "00" => re <= to_signed( 2047, 12); im <= to_signed( 2047, 12);
              when "01" => re <= to_signed(-2047, 12); im <= to_signed( 2047, 12);
              when "10" => re <= to_signed(-2047, 12); im <= to_signed(-2047, 12);
              when others => re <= to_signed( 2047, 12); im <= to_signed(-2047, 12);
            end case;
            g_stp <= '1';
          else
            re <= to_signed(2047, 12); im <= to_signed(2047, 12);
          end if;
        else
          re <= to_signed(2047, 12); im <= to_signed(2047, 12);
        end if;
      else
        re <= to_signed(2047, 12); im <= to_signed(2047, 12);
      end if;
      wait until falling_edge(clk); sv <= '0'; req_found <= '0'; g_clr <= '0'; g_stp <= '0';
      for j in 1 to pace - 2 loop wait until falling_edge(clk); end loop;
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
    variable miss1_seen : boolean := false;
    variable m1_started : boolean := false;
    variable bg_launch_n : natural := 0;
    variable guard_hdr_ok : boolean := false;
    variable leak_off_ok : boolean := false;
    variable leak_on_ok : boolean := false;
    variable in_frame : boolean := false;
    variable m1_first : boolean := false;
    variable m1_last : boolean := false;
    variable m1_jobs : natural := 0;
    variable bg_jumped : boolean := false;
    variable race_hit : boolean := false;
    variable prev_bg_chk : std_logic := '0';
    variable prev_bg_allow : std_logic := '0';
    variable prev_leak : std_logic := '1';
    variable prev_fcw : signed(31 downto 0) := (others => '0');
    variable fcw_jump_ok : boolean := false;
    variable fire_cyc : natural := 0;
    variable chk_later_seen : boolean := false;
  begin
    wait until falling_edge(clk);
    if restart_tested then done <= true; stop; end if;
    old_run <= <<signal dut.run : std_logic>>;

    if SCENARIO = 8 then fire_cyc := 159879 - 5369;
    elsif SCENARIO = 9 then fire_cyc := 743607 - 5369;
    elsif SCENARIO = 10 then fire_cyc := 159879 - 5369 + 1;
    elsif SCENARIO = 11 then fire_cyc := 159879 - 5369 - 1;
    else fire_cyc := 0; end if;

    -- Inject exact-clock background search trigger for race scenarios 8..11
    if fire_cyc /= 0 and cyc = fire_cyc then
      force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21);
    elsif fire_cyc /= 0 and cyc = fire_cyc + 1 then
      force_valid <= '0'; force_found <= '0';
    end if;

    -- Global framing invariant on every job emitted in scenarios >= 6
    if SCENARIO >= 6 and jv = '1' then
      assert jb.first = '1' or in_frame report "job without first" severity error;
      assert not (jb.first = '1' and in_frame) report "first while previous frame still open (first without last)" severity error;
      if jb.first = '1' then in_frame := true; end if;
      if m1_started and not bg_jumped then
        m1_jobs := m1_jobs + 1;
        if jb.first = '1' then m1_first := true; end if;
        if jb.last = '1' then m1_last := true; end if;
      end if;
      if jb.last = '1' then
        in_frame := false;
        if miss1_seen and not m1_started then m1_started := true; end if;  -- Frame 1's last just closed; Frame 2 (miss=1) is next
      end if;
    end if;

    if SCENARIO = 7 and leak /= prev_leak then
      report "leak " & std_logic'image(prev_leak) & " -> " & std_logic'image(leak) & " at n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) & " since=" & natural'image(to_integer(<<signal dut.since : unsigned(16 downto 0)>>)) severity note;
      assert to_integer(<<signal dut.since : unsigned(16 downto 0)>>) = 154 report "leak switched at wrong since" severity error;
      if leak = '0' then leak_off_ok := true; else leak_on_ok := true; end if;
    end if;
    if SCENARIO = 7 and bg_jumped and fcw /= prev_fcw then
      report "bg coarse fcw jump at since=" & natural'image(to_integer(<<signal dut.since : unsigned(16 downto 0)>>)) severity note;
      assert to_integer(<<signal dut.since : unsigned(16 downto 0)>>) = 1400 report "coarse fcw jumped at wrong since" severity error;
      fcw_jump_ok := true;
    end if;
    prev_leak := leak; prev_fcw := fcw;

    if SCENARIO <= 5 then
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
        if SCENARIO = 5 and starts = 3 then report "VERIFY-failure queued relaunch n=" & natural'image(to_integer(<<signal dut.n : unsigned(16 downto 0)>>)) severity note; stop; end if;
        if SCENARIO = 3 and starts = 2 then
          assert <<signal dut.hstart : unsigned(16 downto 0)>> = 337 report "the weaker trigger in the symbol of the launch was lost" severity failure;
          report "PASS weaker trigger in the symbol of the launch comes next" severity note; stop;
        end if;
        if starts = 0 then assert <<signal dut.hstart : unsigned(16 downto 0)>> = 1 severity error;
        elsif starts = 1 then
          assert <<signal dut.h_from_q : std_logic>> = '1' severity error;
          if SCENARIO = 0 or SCENARIO = 4 or SCENARIO = 5 then assert <<signal dut.hstart : unsigned(16 downto 0)>> = 2 severity error;
          elsif SCENARIO = 3 then assert <<signal dut.hstart : unsigned(16 downto 0)>> = 2 severity error; assert <<signal dut.n : unsigned(16 downto 0)>> = 427 severity error;
          else assert <<signal dut.hstart : unsigned(16 downto 0)>> = collision_n - 90 severity error; end if;
        end if;
      end if;
      if SCENARIO = 5 and starts = 3 and <<signal dut.h_done : std_logic>> = '1' then
        force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21); wait until falling_edge(clk); force_valid <= '0'; force_found <= '0';
      end if;
      if SCENARIO = 0 and starts = 3 and <<signal dut.h_done : std_logic>> = '1' and not forced_verify then
        forced_verify <= true; for q in 1 to 6 loop wait until falling_edge(clk); end loop;
        force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21); wait until falling_edge(clk); force_valid <= '0'; force_found <= '0'; wait until falling_edge(clk);
        assert <<signal dut.pend : std_logic>> = '0' report "VERIFY success did not clear same-edge pend" severity error;
        assert locked = '1' severity error; report "PASS VERIFY-to-LOCK clears same-edge trigger" severity note; done <= true; stop;
      end if;
      if SCENARIO = 1 and starts = 1 and <<signal dut.h_done : std_logic>> = '1' then
        collision_n <= <<signal dut.n : unsigned(16 downto 0)>>; force_valid <= '1'; force_found <= '1'; force_mag <= to_unsigned(300, 21); wait until falling_edge(clk); force_valid <= '0'; force_found <= '0';
      end if;
      if SCENARIO = 1 and starts = 2 and <<signal dut.h_done : std_logic>> = '1' then
        for q in 1 to 8 loop wait until falling_edge(clk); end loop;
        assert <<signal dut.h0 : unsigned(16 downto 0)>> = collision_n - 90 severity error;
        report "PASS h_done collision replaces and launches strongest pend" severity note; done <= true; stop;
      end if;
    else
      if starts = 0 or starts = 1 then hdr_accept <= '1'; end if;
      if <<signal dut.h_done : std_logic>> = '1' and starts = 2 then hdr_accept <= '0'; end if;
      if <<signal dut.h_start : std_logic>> = '1' then
        starts <= starts + 1;
        if SCENARIO = 6 and starts = 3 then
          assert <<signal dut.bg_run : std_logic>> = '1' severity error;
          assert to_integer(<<signal dut.since : unsigned(16 downto 0)>>) = 3912 report "guard-edge launch wrong since" severity error;
        elsif SCENARIO = 6 and starts = 4 then
          assert <<signal dut.h_search : std_logic>> = '0' severity error;
          assert to_integer(<<signal dut.n : unsigned(16 downto 0)>>) = 12727 report "expected header delayed past due" severity error;
          guard_hdr_ok := true;
        elsif SCENARIO = 6 and starts = 5 then
          assert <<signal dut.bg_run : std_logic>> = '1' and <<signal dut.h_from_q : std_logic>> = '1' severity error;
          assert to_integer(<<signal dut.since : unsigned(16 downto 0)>>) = 154 report "guard-window pend wrong launch since" severity error;
          assert guard_hdr_ok severity error;
          report "PASS guard-edge 16-clk search, exact due, and guard-window pend relaunch" severity note; done <= true; stop;
        end if;
        if (SCENARIO = 7 or SCENARIO = 11) and starts = 3 then
          assert <<signal dut.bg_run : std_logic>> = '1' severity error;
          bg_launch_n := to_integer(<<signal dut.n : unsigned(16 downto 0)>>);
        end if;
      end if;

      if frame = '1' and missed = '1' and not miss1_seen then
        miss1_seen := true;
        if SCENARIO >= 7 then hdr_accept <= '1'; end if;
      end if;

      -- Check exact same-clock race (Scenarios 8, 9), 1-clock-later (Scenario 10), 1-clock-earlier (Scenario 11)
      if SCENARIO = 8 or SCENARIO = 9 then
        if prev_bg_chk = '1' and <<signal dut.bg_chk : std_logic>> = '0' and prev_bg_allow = '1' and <<signal dut.bg_allow : std_logic>> = '0' then
          race_hit := true;
          assert <<signal dut.bg_acc : std_logic>> = '0' report "same-clock race left bg_acc=1 after gate passed" severity error;
        end if;
        assert <<signal dut.bg_jump : std_logic>> = '0' report "spurious bg_jump after gate passed (first without last)" severity error;
        if m1_last then
          assert race_hit report "same-clock race did not trigger on expected edge" severity error;
          assert m1_first and not in_frame report "missing first or unclosed frame" severity error;
          report "PASS same-clock race (" & natural'image(SCENARIO) & ") overrides bg_acc and closes frame cleanly" severity note; done <= true; stop;
        end if;
      elsif SCENARIO = 10 then
        if prev_bg_allow = '1' and <<signal dut.bg_allow : std_logic>> = '0' and <<signal dut.bg_chk : std_logic>> = '1' then
          chk_later_seen := true;
        end if;
        if chk_later_seen and prev_bg_chk = '1' and <<signal dut.bg_chk : std_logic>> = '0' then
          race_hit := true;
          assert <<signal dut.bg_acc : std_logic>> = '0' report "1-clock-later bg_chk set bg_acc=1" severity error;
          assert <<signal dut.pre_on : std_logic>> = '0' report "1-clock-later bg_chk left pre_on=1" severity error;
        end if;
        assert <<signal dut.bg_jump : std_logic>> = '0' report "spurious bg_jump after 1-clock-later bg_chk" severity error;
        if m1_last then
          assert race_hit and m1_first and not in_frame report "1-clock-later scenario failed" severity error;
          report "PASS 1-clock-later bg_chk ignored and frame closes cleanly" severity note; done <= true; stop;
        end if;
      elsif SCENARIO = 11 then
        if prev_bg_chk = '1' and <<signal dut.bg_chk : std_logic>> = '0' and <<signal dut.bg_acc : std_logic>> = '1' and <<signal dut.a_done : std_logic>> = '1' then
          race_hit := true;
        end if;
        if <<signal dut.bg_jump : std_logic>> = '1' then
          bg_jumped := true;
          assert race_hit report "1-clock-earlier bg_chk did not align before PIL_ANG" severity error;
          assert m1_jobs = 0 and not in_frame report "partial job emitted before bg_jump" severity error;
          report "PASS 1-clock-earlier bg_chk aborts gate with 0 partial jobs and jumps cleanly" severity note; done <= true; stop;
        end if;
      elsif SCENARIO = 7 then
        if <<signal dut.bg_jump : std_logic>> = '1' then
          bg_jumped := true;
          assert m1_jobs = 0 and not in_frame report "partial job emitted before bg_jump" severity error;
          assert overrun = '0' severity error;
        end if;
        if bg_jumped and old_run = '0' and <<signal dut.run : std_logic>> = '1' then
          assert to_integer(<<signal dut.nd : unsigned(14 downto 0)>>) = to_integer(<<signal dut.n : unsigned(16 downto 0)>>) - to_integer(<<signal dut.h0 : unsigned(16 downto 0)>>) - 90 severity error;
          assert to_integer(<<signal dut.pdp : unsigned(31 downto 0)>>) = to_integer(<<signal dut.nd : unsigned(14 downto 0)>>) * 131072 severity error;
          assert leak_off_ok and leak_on_ok and leak = '1' report "leak transition missing" severity error;
          assert locked = '0' severity error;
        end if;
        if fcw_jump_ok then
          report "PASS locked bg_jump, exact APSK nd/pdp, leak at since=154, coarse fcw at since=1400, 0 partial jobs" severity note; done <= true; stop;
        end if;
      end if;

      prev_bg_chk := <<signal dut.bg_chk : std_logic>>;
      prev_bg_allow := <<signal dut.bg_allow : std_logic>>;
    end if;
  end process;

  process
  begin
    wait for 12 ms;
    assert false report "watchdog" severity failure;
  end process;
end;
