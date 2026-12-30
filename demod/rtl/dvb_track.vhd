-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Follows the frames of a DVB-S2 / S2X signal, mode by mode: symbols in, runs of data symbols with their phase out, and the frequency word for the front end.  Exact model: struct Tracker in model.cpp.
--   searching: dvb_sync points at possible headers, dvb_header looks at all frequencies and modes; the next header must be where the PLS code says, then the receiver is locked, until 5 headers in a row are missing.
--   phase: straight line between the middles of known blocks (header, 36 pilots after every 1440 data symbols, next header).  Frames without pilots: dvb_blind gives the phase in the middle of every 128 symbols.
--   frequency: first from the turn between the first and last third of the known blocks, then from how far the phase went over the whole frame.  A new frequency is used from symbol 64 after the header on.
--   scale of the soft bits: from length and spread of the known symbols over the last frames.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all; use work.dvb_types.all;
entity dvb_track is
  generic (APSK : boolean := true; PILOTS_ONLY : boolean := false); -- APSK=false: 16/32APSK followed without soft bits; PILOTS_ONLY=true: pilotless frames followed without soft bits (dvb_blind removed)
  port (
    clk, rst  : in  std_logic;
    s_valid   : in  std_logic;                                    -- at least 41 clocks per symbol (16 if all frames have pilots).  While searching, one possible header takes 5361 clocks; others that come meanwhile are not looked at
    s_re, s_im : in signed(11 downto 0);
    fcw       : out signed(31 downto 0);
    j_valid   : out std_logic;                                    -- one clock
    job       : out job_t;
    mem_addr  : in  unsigned(10 downto 0);                        -- symbol memory for the soft bit part: answer one clock later if mem_free = 1
    mem_free  : out std_logic;
    mem_q     : out cpx9_t;
    wr_valid  : out std_logic; wr_addr : out unsigned(10 downto 0);      -- where the memory is being written
    -- what is going on
    locked    : out std_logic;
    pls       : out std_logic_vector(7 downto 0);
    frame     : out std_logic;                                    -- one clock per header
    missed    : out std_logic;                                    -- with it: header was not there
    like      : out unsigned(35 downto 0);
    power     : out unsigned(23 downto 0);
    scale     : out unsigned(15 downto 0);
    overrun   : out std_logic;                                    -- one clock: symbol memory overran before a run could be sent (e.g. pilotless frame too fast)
    idle      : out std_logic;                                    -- nothing being worked out
    leak      : out std_logic);                                   -- timing integrator leak for dvb_front, switched at a fixed symbol (since = 154)
end entity;
architecture rtl of dvb_track is
  -- symbols arriving
  signal v : std_logic_vector(1 to 7) := (others => '0'); signal r : cpx9_t; signal n : unsigned(16 downto 0); signal enough : unsigned(6 downto 0);
  type ram_t is array (0 to 2047) of std_logic_vector(17 downto 0); signal ram : ram_t := (others => (others => '0')); signal ram_a : unsigned(10 downto 0); signal ram_q : std_logic_vector(17 downto 0);
  signal sy_v, sy_f, sy_done, sy_found : std_logic; signal sy_mag : unsigned(20 downto 0);
  signal pend, pend_set, h_from_q : std_logic := '0'; signal pend_hstart : unsigned(16 downto 0) := (others => '0'); signal pend_mag : unsigned(20 downto 0) := (others => '0');
  signal bg_allow, bg_run, bg_chk, bg_acc, bg_clr_pre, bg_jump : std_logic := '0'; signal bg_wait : natural range 0 to 4 := 0; signal bg_hstart : unsigned(16 downto 0) := (others => '0');
  signal f_leak : std_logic := '1'; signal lset, lval, fset, f_late : std_logic := '0';
  -- frame being received
  signal run, due, clr_due : std_logic; signal h0, blk0, blkstart : unsigned(16 downto 0); signal blk : natural range 0 to 31; signal md : mode_t; signal mlen, mlen_m300, mlen_p90, h_end : unsigned(16 downto 0); signal since, tgt, kp : unsigned(16 downto 0); signal gi : unsigned(16 downto 0);
  signal g_clear, g_step : std_logic; signal g_q : std_logic_vector(1 downto 0); signal in_pil, p0, p1, p2 : std_logic; signal ur : cpx9_t; signal uv, uv0, uv1, uv2, uvz, uvl : std_logic; signal pwr : unsigned(17 downto 0);
  type sums_t is array (0 to 2) of signed(14 downto 0); signal ps_r, ps_i : sums_t; signal pp : unsigned(23 downto 0); signal ev_pil, clr_pil : std_logic; signal pb : natural range 0 to 31; signal pb_addr : unsigned(10 downto 0); signal pb_pos_lat, pb_pos : unsigned(16 downto 0);
  -- APSK payload power (pdp, nd) and pre-frame accumulator for symbols arriving during header decode
  signal pdp, pdp_lat : unsigned(31 downto 0); signal pdp_pre, pdp_q : unsigned(27 downto 0); signal nd, nd_lat : unsigned(14 downto 0); signal nd_pre, nd_q : unsigned(10 downto 0); signal pre_on : std_logic;
  attribute use_dsp48 : string; attribute use_dsp48 of pp : signal is "no"; attribute use_dsp48 of pdp : signal is "no"; attribute use_dsp48 of pdp_pre : signal is "no"; attribute use_dsp48 of pdp_q : signal is "no";      -- fed by pwr (DSP48A1): keep out of DSP accumulators (ISE 14.7 OPMODE fault)
  -- header decoder
  signal h_start, h_search, h_busy, h_rd, h_done : std_logic; signal h_first, h_addr : unsigned(10 downto 0); signal h_pls : std_logic_vector(7 downto 0); signal h_step : unsigned(4 downto 0); signal h_like : unsigned(35 downto 0); signal h_pow : unsigned(23 downto 0);
  signal h1r, h1i, h3r, h3i : signed(17 downto 0); signal hzr, hzi : signed(18 downto 0);
  -- the worker
  type state_t is (READY, SRCH_W, SRCH_1, SRCH_2, HDR_W, HDR_1, HDR_2, HDR_ANG, TAIL, PIL_1, PIL_2, PIL_3, PIL_4, PIL_ANG, KNOWN_1, KNOWN_2, KNOWN_3, KNOWN_4, KNOWN_4B, KNOWN_5, PAY_U1, PAY_U2, PAY_S1, PAY_S2, SETPAY_1, SETPAY_2, SETPAY_3, SETPAY_4, SETPAY_5, SETPAY_6, SETPAY_7, SETPAY_8, FREQ, FREQ_A, FREQ_T1, FREQ_T2, FREQ_H, FREQ_P, FREQ_1, FREQ_2, FREQ_3, FREQ_3A, FREQ_3B, FREQ_4, FREQ_5, FREQ_6, FREQ_6A, FREQ_7, FREQ_8, FREQ_9, FREQ_10, FREQ_11, FREQ_END, FOUND_ANG, BEGIN_1, BEGIN_2, BEGIN_3, LEV_1, LEV_2, LEV_3, LEV_4, LEV_5, LEV_6, SCALE_1, SCALE_2, SCALE_3, BLOCK_1, TAIL_1, TAIL_2, TAIL_3, TAIL_4, TAIL_5, TURNS_1, TURNS_2, TURNS_3, TURNS_4, TURNS_5, TURNS_6, SEEK_1, SEEK_2, SEEK_3, SEEK_4, SEEK_5, SEEK_6, SEEK_7, SEEK_8, SEEK_9, SEEK_10, MISS_1, MISS_2, BEGIN_0);
  signal st : state_t := READY; type lock_t is (SEARCH, VERIFY, LOCK); signal lk : lock_t; signal hstart : unsigned(16 downto 0); signal lim : unsigned(33 downto 0); signal ok, good, tailrun, is_hdr, h_ok : std_logic; signal miss : natural range 0 to 5;
  signal pb_a, cnt : unsigned(10 downto 0); signal firstrun, psk8 : std_logic; signal bps : unsigned(2 downto 0); signal ring : unsigned(3 downto 0); signal is_apsk : std_logic; signal cnum : natural range 0 to 63; signal d_wait : natural range 0 to 7;
  signal f : signed(31 downto 0); signal f_step : signed(15 downto 0); signal m_pls, cur_pls : std_logic_vector(7 downto 0); signal rom_md : mode_t;
  type fstep_t is array (0 to 31) of signed(15 downto 0);
  function make_fstep return fstep_t is variable t : fstep_t := (others => (others => '0')); begin
    for i in 0 to 17 loop t(i) := to_signed((2 * i - 17) * 1573, 16); end loop; return t; end;
  constant FSTEP : fstep_t := make_fstep;
  function sel_pos(cond : boolean; a, b : positive) return positive is begin if cond then return a; else return b; end if; end;
  constant XAW : positive := sel_pos(PILOTS_ONLY, 32, 48);
  constant XBW : positive := sel_pos(PILOTS_ONLY, 17, 20);
  constant JD : positive := 109 + (TAPS + 1) / 4;             -- symbols from the middle of a header to the one from which on its frequency holds: with the delay of the filter
  signal a_start, a_done : std_logic; signal a_re, a_im : signed(41 downto 0); signal a_ang : unsigned(15 downto 0);
  signal hang, nang, lang, dl : unsigned(15 downto 0); signal sl : signed(27 downto 0); signal lead : signed(7 downto 0); signal slp : signed(35 downto 0); signal dist : unsigned(16 downto 0);
  signal d_start, d_done, d_neg : std_logic; signal d_num : unsigned(35 downto 0); signal d_den : unsigned(29 downto 0); signal d_rem : unsigned(30 downto 0); signal d_cnt : natural range 0 to 36;
  signal phr, phi, ppr, ppi : signed(41 downto 0); signal c1r, c1i, c3r, c3i : signed(14 downto 0); signal q1, q2, q3, q4 : signed(29 downto 0); signal seen : natural range 0 to 63; signal age : natural range 0 to 3; signal fresh, loud : std_logic; signal pw1 : unsigned(h_pow'range); signal cpr, cpi : signed(41 downto 0); signal zlr, zli : signed(14 downto 0);
  signal ah, ap : signed(15 downto 0); signal wp : signed(11 downto 0); signal t1, t2 : signed(27 downto 0); signal t3, t4 : signed(41 downto 0); signal ff : signed(31 downto 0); signal fk : signed(43 downto 0); signal aa, ee, ek : signed(15 downto 0); signal at : signed(33 downto 0); signal rho : signed(17 downto 0); signal rhop : unsigned(33 downto 0); signal arho : signed(33 downto 0); signal kc : signed(11 downto 0); signal kt : signed(12 downto 0); signal k, bk : signed(3 downto 0);
  signal ke : signed(11 downto 0); signal es : signed(23 downto 0); signal ds : signed(25 downto 0); signal c, best : unsigned(26 downto 0); signal kv : std_logic_vector(1 to 3); type k_t is array (1 to 3) of signed(3 downto 0); signal kd : k_t;
  signal lzr, lzi : signed(16 downto 0); signal lp : unsigned(23 downto 0); signal sr, si : signed(33 downto 0); signal m2 : unsigned(33 downto 0); signal ax, ay : unsigned(16 downto 0); signal mm : unsigned(16 downto 0); signal mg : unsigned(17 downto 0); signal mpr : unsigned(33 downto 0); signal mgh : unsigned(27 downto 0); signal rs : signed(25 downto 0);
  signal ssm : unsigned(21 downto 0); signal srs : unsigned(29 downto 0); signal nk : unsigned(17 downto 0); signal kq : unsigned(15 downto 0);
  signal p_pay : unsigned(21 downto 0); signal have_p, pay_ret : std_logic; signal pay_pls : std_logic_vector(7 downto 0); signal n0_q4 : unsigned(25 downto 0);
  signal sq_x : unsigned(25 downto 0); signal sq_q : unsigned(12 downto 0); signal sq_r : unsigned(14 downto 0); signal sq_n : natural range 0 to 13; signal sp_m : unsigned(26 downto 0); signal amp : unsigned(10 downto 0); signal kq_pay : unsigned(15 downto 0); signal ksm, kso : unsigned(15 downto 0); signal ksp : unsigned(22 downto 0);
  function clamp9(y : signed(11 downto 0)) return signed is variable t : signed(12 downto 0); begin t := resize(y, 13) + 4; t := shift_right(t, 3); if t > 255 then return to_signed(255, 9); elsif t < -256 then return to_signed(-256, 9); else return resize(t, 9); end if; end;
  -- frames without pilots
  function rsh8(x : signed(31 downto 0)) return std_logic_vector is variable t : unsigned(23 downto 0); begin t := unsigned(x(23 downto 0)) + 128; return std_logic_vector(t(23 downto 8)); end;
  signal mem_q_i : cpx9_t; signal np, np_over, b_abort, b_over, b_start, b_rd, b_ok, b_valid, b_next, b_last, b_rest, b_done, b_flush, b_clear, b_fast, b_look, intail, slip, line, young, jset, late, b_flush_on, tstart, blast : std_logic; signal bhalf : unsigned(6 downto 0); signal bplace : unsigned(16 downto 0); signal b_first : unsigned(16 downto 0); signal b_count : unsigned(14 downto 0); signal b_raddr : unsigned(10 downto 0); signal b_ang : unsigned(15 downto 0); signal b_blk, b_pieces, b_weight : unsigned(7 downto 0); signal b_agree : signed(29 downto 0); signal doubt, dnew : signed(31 downto 0); signal b_half : unsigned(6 downto 0);
  signal b_corr : signed(24 downto 0); signal b_phase : signed(31 downto 0); signal b_sum : unsigned(46 downto 0); signal b_best : unsigned(42 downto 0); signal b_bin : unsigned(6 downto 0); signal b_lr, b_li : signed(41 downto 0);
  signal a0 : unsigned(15 downto 0); signal jump : signed(31 downto 0); signal dh, er : signed(15 downto 0); signal kk : signed(7 downto 0); signal t75 : unsigned(46 downto 0); signal lhs : signed(67 downto 0); signal pd, sf : signed(31 downto 0);
  signal x_go, x_done : std_logic; signal x_a : signed(XAW - 1 downto 0); signal x_b : unsigned(XBW - 1 downto 0); signal x_n : natural range 0 to XBW; signal x_c : unsigned(XBW - 1 downto 0); signal x_h : signed(XAW downto 0); signal x_p : signed(XAW + XBW - 1 downto 0); signal x_p_w : signed(67 downto 0);
  type need_t is array (0 to 63) of natural range 0 to 2047; constant NEED : need_t := (264, 387, 438, 478, 511, 540, 566, 590, 613, 634, 654, 673, 691, 709, 725, 742, 757, 772, 787, 802, 816, 829, 842, 855, 868, 881, 893, 905, 917, 928, 939, 951, 962, 972, 983, 994, 1004, 1014, 1024, 1034, 1044, 1054, 1063, 1073, 1082, 1091, 1100, 1109, 1118, 1127, 1136, 1145, 1153, 1162, 1170, 1179, 1187, 1195, 1203, 1211, 1219, 1227, 1235, 1243);      -- 16 * (16.5 + 4.45 * sqrt(3 * weight))
  function per_len(l : natural) return natural is begin case l is when 8190 => return 524416; when 5490 => return 782325; when 32490 => return 132193; when others => return 198016; end case; end;      -- 2**32 / length
begin
  is_apsk <= '1' when APSK and md.bps >= 4 else '0';
  fcw <= f; locked <= '1' when lk = LOCK else '0'; pls <= cur_pls; like <= h_like; power <= h_pow; scale <= kq_pay when is_apsk = '1' else kq; leak <= f_leak; idle <= '1' when st = READY and due = '0' and ev_pil = '0' and h_busy = '0' and bg_run = '0' and bg_chk = '0' and bg_acc = '0' and v = "0000000" and sy_done = '0' and (PILOTS_ONLY or (b_rest = '1' and b_valid = '0')) else '0';
  ------------------------------------------------------------ symbol memory
  wr_valid <= v(1); wr_addr <= n(10 downto 0); ram_a <= h_addr when h_rd = '1' else b_raddr when (not PILOTS_ONLY and b_rd = '1') else mem_addr; mem_free <= not h_rd when PILOTS_ONLY else (not h_rd and not b_rd); b_ok <= not h_rd; mem_q <= mem_q_i; mem_q_i <= (signed(ram_q(17 downto 9)), signed(ram_q(8 downto 0)));
  process (clk) begin
    if rising_edge(clk) then
      if v(1) = '1' then ram(to_integer(n(10 downto 0))) <= std_logic_vector(r.re) & std_logic_vector(r.im); end if;
      ram_q <= ram(to_integer(ram_a));
    end if;
  end process;
  find : entity work.dvb_sync port map (clk, rst, v(1), r.re, r.im, sy_done, sy_f, sy_mag, open);
  ------------------------------------------------------------ arriving symbols: pilots, end of the frame
  gold : entity work.dvb_gold port map (clk, g_clear, g_step, g_q);
  g_step <= '1' when run = '1' and tgt(16) = '0' and tgt > gi else '0';
  process (clk) begin
    if rising_edge(clk) then
      v <= s_valid & v(1 to 6); if s_valid = '1' then r <= (clamp9(s_re), clamp9(s_im)); end if;
      if v(1) = '1' then n <= n + 1; if enough /= 91 then enough <= enough + 1; end if; end if;
      since <= n - h0; tgt <= n - 1 - blk0; kp <= n - 1 - blkstart;    -- right from v(3) on
      if g_clear = '1' then gi <= (others => '0'); elsif g_step = '1' then gi <= gi + 1; end if;
      in_pil <= '0'; if run = '1' and blk < md.pilots and kp(16) = '0' and kp >= 1440 then in_pil <= '1'; end if;      -- v(4)
      p0 <= '0'; p1 <= '0'; if kp < 1452 then p0 <= '1'; elsif kp < 1464 then p1 <= '1'; end if;
      -- v(5): symbol without scrambling
      uv <= v(5) and in_pil; uv0 <= p0; uv1 <= p1; ur <= unscramble(r, g_q); uvz <= '0'; uvl <= '0'; if kp = 1440 or kp = 1452 or kp = 1464 then uvz <= '1'; end if; if kp = 1475 then uvl <= '1'; end if;
      pwr <= resize(unsigned(r.re * r.re), 18) + resize(unsigned(r.im * r.im), 18);
      if uv = '1' then
        for i in 0 to 2 loop
          if (i = 0 and uv0 = '1') or (i = 1 and uv1 = '1') or (i = 2 and uv0 = '0' and uv1 = '0') then
            if uvz = '1' then ps_r(i) <= resize(ur.re, 15); ps_i(i) <= resize(ur.im, 15); else ps_r(i) <= ps_r(i) + ur.re; ps_i(i) <= ps_i(i) + ur.im; end if; end if;
        end loop;
        if uvz = '1' and uv0 = '1' then pp <= resize(pwr, 24); else pp <= pp + pwr; end if;
        if uvl = '1' then ev_pil <= '1'; pb <= blk; pb_addr <= blkstart(10 downto 0); pb_pos_lat <= blkstart; blk <= blk + 1; blkstart <= blkstart + 1476; end if;
      end if;
      if clr_pil = '1' then ev_pil <= '0'; end if;
      if v(4) = '1' then
        if run = '1' and since = mlen_p90 then due <= '1'; run <= '0'; pre_on <= '1'; pdp_pre <= (others => '0'); nd_pre <= (others => '0');
        else
          if pre_on = '1' and APSK then pdp_pre <= pdp_pre + pwr; nd_pre <= nd_pre + 1; end if;
          if run = '1' and in_pil = '0' and since <= mlen and tgt(16) = '0' and is_apsk = '1' then pdp <= pdp + pwr; nd <= nd + 1; end if;
        end if;
      end if;
      if clr_due = '1' then due <= '0'; end if;
      if st = SCALE_3 then
        run <= '1'; blk <= 0; pre_on <= '0';
        if v(4) = '1' and pre_on = '1' and APSK then pdp <= resize(pdp_pre, 32) + pwr; nd <= resize(nd_pre, 15) + 1; else pdp <= resize(pdp_pre, 32); nd <= resize(nd_pre, 15); end if;
      end if;            -- a new frame has begun
      if st = BEGIN_1 then blkstart <= h0 + 90; blk0 <= h0 + 90; end if;
      if pend_set = '1' then pdp_q <= (others => '0'); nd_q <= (others => '0');
      elsif v(4) = '1' and pend = '1' and APSK and nd_q /= 2047 then pdp_q <= pdp_q + pwr; nd_q <= nd_q + 1; end if;
      if (st = READY and lk = SEARCH) or bg_jump = '1' then run <= '0'; due <= '0'; ev_pil <= '0'; if bg_jump = '0' then pre_on <= '0'; end if; end if;
      if bg_clr_pre = '1' then pre_on <= '0'; end if;
      if h_start = '1' and h_search = '1' then
        pre_on <= '1';
        if h_from_q = '1' then pdp_pre <= pdp_q; nd_pre <= nd_q; else pdp_pre <= (others => '0'); nd_pre <= (others => '0'); end if;
      end if;
      if rst = '1' then v <= (others => '0'); n <= (others => '0'); enough <= (others => '0'); run <= '0'; due <= '0'; ev_pil <= '0'; uv <= '0'; in_pil <= '0'; blk <= 0; pre_on <= '0'; pdp <= (others => '0'); nd <= (others => '0'); pdp_pre <= (others => '0'); nd_pre <= (others => '0'); pdp_q <= (others => '0'); nd_q <= (others => '0'); end if;
    end if;
  end process;
  g_clear <= '1' when st = BEGIN_2 else '0';
  ------------------------------------------------------------ tools
  gen_blind : if not PILOTS_ONLY generate
    blind : entity work.dvb_blind port map (clk, rst, b_start, b_first, b_count, a0, psk8, b_fast, b_look, n, b_rd, b_ok, b_raddr, mem_q_i, b_valid, b_next, b_ang, b_blk, b_half, b_last, b_rest, b_done, b_abort, b_over, b_flush, b_corr, b_phase, b_agree, b_clear, b_pieces, b_weight, b_sum, b_best, b_bin, b_lr, b_li);
  end generate;
  gen_noblind : if PILOTS_ONLY generate
    b_rd <= '0'; b_raddr <= (others => '0'); b_valid <= '0'; b_ang <= (others => '0'); b_blk <= (others => '0'); b_half <= (others => '0'); b_last <= '0'; b_rest <= '1'; b_done <= '1'; b_over <= '0'; b_phase <= (others => '0'); b_agree <= (others => '0'); b_pieces <= (others => '0'); b_weight <= (others => '0'); b_sum <= (others => '0'); b_best <= (others => '0'); b_bin <= (others => '0'); b_lr <= (others => '0'); b_li <= (others => '0');
  end generate;
  x_p <= x_h(XAW - 1 downto 0) & signed(x_c); x_p_w <= resize(x_p, 68);
  process (clk) variable h : signed(XAW downto 0); begin          -- x_p = x_a * x_b, one bit per clock
    if rising_edge(clk) then
      x_done <= '0';
      if x_go = '1' then x_n <= XBW; x_c <= x_b; x_h <= (others => '0');
      elsif x_n /= 0 then
        h := x_h; if x_c(0) = '1' then h := h + x_a; end if; x_h <= shift_right(h, 1); x_c <= h(0) & x_c(XBW - 1 downto 1);
        x_n <= x_n - 1; if x_n = 1 then x_done <= '1'; end if;
      end if;
      if rst = '1' then x_n <= 0; end if;
    end if;
  end process;
  head : entity work.dvb_header port map (clk, rst, h_start, h_search, h_first, h_busy, h_rd, h_addr, signed(ram_q(17 downto 9)), signed(ram_q(8 downto 0)), h_done, h_pls, h_step, h_like, h_pow, h1r, h1i, h3r, h3i, hzr, hzi);
  process (clk) variable r : unsigned(16 downto 0); begin         -- scale of the soft bits for this mode's code: kq or kq_pay times md.scale / 64, ready 3 clocks later (from KNOWN_1 to KNOWN_5 at the latest)
    if rising_edge(clk) then
      if is_apsk = '1' then ksm <= kq_pay; else ksm <= kq; end if;
      ksp <= ksm * to_unsigned(md.scale, 7);
      r := ksp(22 downto 6) + ("0" & ksp(5)); if r(16) = '1' then kso <= (others => '1'); else kso <= r(15 downto 0); end if;
    end if;
  end process;
  vec : entity work.cordic_vec generic map (42) port map (clk, rst, a_start, a_re, a_im, a_done, a_ang);
  process (clk) variable t : unsigned(30 downto 0); begin         -- division: d_num becomes d_num / d_den
    if rising_edge(clk) then
      d_done <= '0'; rom_md <= MODES(to_integer(unsigned(m_pls)));
      if d_start = '1' then d_cnt <= 36; d_rem <= (others => '0');
        if st = SCALE_2 then d_num <= resize(ssm * to_unsigned(14625, 14), 36); d_den <= srs;
        elsif st = PAY_U2 then d_num <= pdp & "0000"; d_den <= resize(nd, 30);
        elsif st = PAY_S2 then d_num <= pdp_lat & "0000"; d_den <= resize(nd_lat, 30);
        elsif st = SETPAY_2 then if srs(29 downto 28) /= "00" then d_num <= x"FFFFFFF00"; else d_num <= srs(27 downto 0) & x"00"; end if; d_den <= resize(nk, 30);
        elsif st = SETPAY_8 then d_num <= resize(sp_m, 36); d_den <= resize(n0_q4, 30);
        else d_num <= (others => '0'); d_num(31 downto 16) <= dl; if dl(15) = '1' then d_num(31 downto 16) <= not dl + 1; end if; d_neg <= dl(15); d_den <= resize(dist, 30); end if;
      elsif d_cnt /= 0 then
        t := d_rem(29 downto 0) & d_num(35); if t >= d_den then d_rem <= t - d_den; d_num <= d_num(34 downto 0) & '1'; else d_rem <= t; d_num <= d_num(34 downto 0) & '0'; end if;
        d_cnt <= d_cnt - 1; if d_cnt = 1 then d_done <= '1'; end if;
      end if;
      if rst = '1' then d_cnt <= 0; end if;
    end if;
  end process;
  ------------------------------------------------------------ the worker: one thing after the other
  process (clk) variable u : unsigned(17 downto 0); variable left : natural range 0 to 2047; variable u27 : unsigned(26 downto 0); variable s34 : signed(33 downto 0); variable s18 : signed(17 downto 0); variable u24 : unsigned(23 downto 0); variable u26 : unsigned(25 downto 0); variable u25 : unsigned(24 downto 0); variable sq_rem, sq_tri : unsigned(14 downto 0); variable age_s, hdr_age, pend_age : unsigned(16 downto 0); variable lim_c : unsigned(9 downto 0); variable bg_win, bg_busy, pil_ok : boolean; variable skip_v : std_logic; begin
    if rising_edge(clk) then
      h_start <= '0'; h_from_q <= '0'; pend_set <= '0'; bg_clr_pre <= '0'; bg_jump <= '0'; a_start <= '0'; d_start <= '0'; j_valid <= '0'; clr_due <= '0'; clr_pil <= '0'; frame <= '0'; missed <= '0'; b_start <= '0'; b_next <= '0'; b_flush <= '0'; b_clear <= '0'; b_abort <= '0'; overrun <= '0'; x_go <= '0';
      late <= '0'; if since(16) = '0' and since >= 154 then late <= '1'; end if; if jset = '1' and late = '1' then f <= f - jump; jset <= '0'; end if;      -- 64 symbols after the header
      if lset = '1' and late = '1' then f_leak <= lval; lset <= '0'; end if;
      f_late <= '0'; if since(16) = '0' and ((not PILOTS_ONLY and np = '1' and since >= 480) or since >= 1400) then f_late <= '1'; end if;
      if fset = '1' and f_late = '1' then f <= f - shift_left(resize(f_step, 32), 11); fset <= '0'; end if;
      hdr_age := n - h_end; pend_age := n - pend_hstart;
      bg_win := lk = LOCK and run = '1' and bg_allow = '1' and late = '1' and since(16) = '0' and since <= mlen_m300;
      bg_busy := bg_run = '1' or bg_chk = '1' or bg_acc = '1';
      -- background search while LOCKED after missed header(s): launches & completes without blocking pilot/blind tracking
      if bg_run = '1' and h_done = '1' then
        bg_run <= '0';
        if bg_allow = '1' then bg_chk <= '1'; bg_wait <= 0; m_pls <= h_pls; else bg_clr_pre <= '1'; end if;
      elsif bg_chk = '1' then
        if bg_wait = 4 then
          bg_chk <= '0';
          if h_ok = '1' and bg_allow = '1' then bg_acc <= '1'; else bg_clr_pre <= '1'; end if;
        else bg_wait <= bg_wait + 1; end if;
      end if;
      if bg_win and not bg_busy and sy_done = '1' then
        if pend = '1' and pend_age(16 downto 10) = "0000000" and (sy_f = '0' or enough /= 91 or sy_mag <= pend_mag) then
          bg_hstart <= pend_hstart; h_first <= pend_hstart(10 downto 0); h_search <= '1'; h_start <= '1'; h_from_q <= '1'; bg_run <= '1';
          if sy_f = '1' and enough = 91 then pend_hstart <= n - 90; pend_mag <= sy_mag; pend_set <= '1'; else pend <= '0'; end if;
        elsif sy_f = '1' and enough = 91 then
          bg_hstart <= n - 90; h_first <= n(10 downto 0) - 90; h_search <= '1'; h_start <= '1'; pend <= '0'; bg_run <= '1';
        elsif pend = '1' then
          pend <= '0';
        end if;
      -- keep the strongest trigger seen while the header decoder is busy, during end of VERIFY, or during locked missed-header windows
      elsif sy_done = '1' and sy_f = '1' and enough = 91 and (
          (lk = SEARCH and (st = SRCH_W or st = SRCH_1 or (st = SRCH_2 and h_ok = '0'))) or
          (lk = VERIFY and ((run = '1' and since >= mlen) or st = HDR_W or st = HDR_1 or (st = HDR_2 and h_ok = '0'))) or
          (lk = LOCK and bg_allow = '1' and bg_acc = '0' and since /= mlen_p90 and (not bg_win or bg_busy)) or
          (lk = LOCK and bg_allow = '0' and since(16) = '0' and since > mlen_p90 and (st = HDR_W or st = HDR_1 or (st = HDR_2 and h_ok = '0') or (st = READY and due = '1')))) then
        if pend = '0' or sy_mag > pend_mag then pend <= '1'; pend_hstart <= n - 90; pend_mag <= sy_mag; pend_set <= '1'; end if;
      end if;
      if not PILOTS_ONLY and np = '1' and np_over = '0' and bg_acc = '0' and (b_over = '1' or (due = '1' and b_done = '0' and hdr_age >= 1900)) then
        np_over <= '1'; b_abort <= '1'; b_clear <= '1'; b_flush_on <= '0'; if good = '1' then overrun <= '1'; end if;
      end if;
      if h_search = '0' then lim_c := to_unsigned(260, 10); elsif lk = LOCK then lim_c := to_unsigned(608, 10); else lim_c := to_unsigned(434, 10); end if;      -- 12, 20 and 28 of 90
      lim <= resize(h_pow * lim_c, 34);
      if st = PIL_2 or st = LEV_1 then sr <= lzr * lzr; si <= lzi * lzi; end if;
      h_ok <= '0'; if h_like > lim and rom_md.len /= 0 then h_ok <= '1'; end if;
      q1 <= c3r * c1r; q2 <= c3i * c1i; q3 <= c3i * c1r; q4 <= c3r * c1i;      -- c3 * conj(c1)
      case st is
        when READY =>
          if lk = SEARCH then
            if sy_done = '1' then
              if pend = '1' and pend_age(16 downto 10) = "0000000" and (sy_f = '0' or enough /= 91 or sy_mag <= pend_mag) then
                hstart <= pend_hstart; h_first <= pend_hstart(10 downto 0); h_search <= '1'; h_start <= '1'; h_from_q <= '1'; st <= SRCH_W;
                if sy_f = '1' and enough = 91 then pend_hstart <= n - 90; pend_mag <= sy_mag; pend_set <= '1'; else pend <= '0'; end if;      -- a new one in this very symbol, but weaker: it comes next
              elsif sy_f = '1' and enough = 91 then
                hstart <= n - 90; h_first <= n(10 downto 0) - 90; h_search <= '1'; h_start <= '1'; pend <= '0'; st <= SRCH_W;
              elsif pend = '1' then
                pend <= '0';
              end if;
            end if;
          elsif bg_acc = '1' then
            bg_acc <= '0'; bg_allow <= '0'; bg_jump <= '1'; miss <= 0; pend <= '0'; np_over <= '0'; b_flush_on <= '0'; b_abort <= '1'; b_clear <= '1'; lset <= '0'; fset <= '0'; f_leak <= '1';
            ssm <= (others => '0'); srs <= (others => '0'); nk <= (others => '0'); have_p <= '0'; phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; age <= 0; good <= '0'; lk <= VERIFY; young <= '1'; doubt <= (others => '0'); jset <= '0'; jump <= (others => '0');
            a_re <= resize(hzr, 42); a_im <= resize(hzi, 42); a_start <= '1'; ok <= '1'; h0 <= bg_hstart; fresh <= '1'; pw1 <= h_pow; st <= FOUND_ANG;
          elsif not PILOTS_ONLY and b_valid = '1' and b_next = '0' and np_over = '0' then st <= BLOCK_1;
          elsif ev_pil = '1' and clr_pil = '0' then clr_pil <= '1'; st <= PIL_1;
          elsif due = '1' and clr_due = '0' and bg_run = '0' and bg_chk = '0' and (PILOTS_ONLY or b_done = '1' or np_over = '1') then clr_due <= '1'; hstart <= h_end; h_first <= h_end(10 downto 0); h_search <= '0'; h_start <= '1'; st <= HDR_W; end if;
        ---------------- a possible header while searching
        when SRCH_W => m_pls <= h_pls; if h_done = '1' then st <= SRCH_1; d_wait <= 0; end if;
        when SRCH_1 => d_wait <= d_wait + 1; if d_wait = 4 then st <= SRCH_2; end if;                    -- until rom_md, lim and h_ok are right
        when SRCH_2 =>
          miss <= 0;
          if h_ok = '1' then
            ssm <= (others => '0'); srs <= (others => '0'); nk <= (others => '0'); have_p <= '0'; phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; age <= 0; good <= '0'; lk <= VERIFY; young <= '1'; doubt <= (others => '0'); b_clear <= '1'; jset <= '0'; jump <= (others => '0'); pend <= '0'; lset <= '0'; fset <= '0'; f_leak <= '1';
            a_re <= resize(hzr, 42); a_im <= resize(hzi, 42); a_start <= '1'; ok <= '1'; h0 <= hstart; fresh <= '1'; pw1 <= h_pow; st <= FOUND_ANG;
          else st <= READY; end if;
        ---------------- the header that ends a frame
        when HDR_W => m_pls <= h_pls; tailrun <= '1'; if h_done = '1' then st <= HDR_1; d_wait <= 0; end if;
        when HDR_1 => c3r <= h3r(17 downto 3); c3i <= h3i(17 downto 3); c1r <= h1r(17 downto 3); c1i <= h1i(17 downto 3); d_wait <= d_wait + 1; if d_wait = 4 then st <= HDR_2; end if;
        when HDR_2 =>
          ok <= h_ok; frame <= '1'; missed <= not h_ok; jump <= (others => '0');
          if lk = VERIFY and h_ok = '0' then lk <= SEARCH; bg_allow <= '0'; st <= READY;
          else lk <= LOCK; if h_ok = '1' then pend <= '0'; bg_allow <= '0'; else bg_allow <= '1'; end if; a_re <= resize(hzr, 42); a_im <= resize(hzi, 42); a_start <= '1'; st <= HDR_ANG; end if;
          if lk = VERIFY and pw1 > shift_left(resize(h_pow, h_pow'length + 1), 1) then loud <= '1'; phr <= (others => '0'); phi <= (others => '0'); ssm <= (others => '0'); srs <= (others => '0'); nk <= (others => '0'); end if;      -- the first header of a burst came before the level control had settled: all averages begin with the second
        when HDR_ANG => if a_done = '1' then hang <= a_ang; nang <= a_ang; st <= TAIL; end if;
        when TAIL =>                                              -- the last run of data symbols
          if ok = '1' then phr <= phr + q1 + q2; phi <= phi + q3 - q4; end if;      -- thirds of this header; the frequency decision below uses them already
          pb_a <= blkstart(10 downto 0); pb_pos <= blkstart; left := 0; if md.pilots /= 0 then left := (md.data - md.pilots * 1440) mod 2048; end if; cnt <= to_unsigned(left, 11); dist <= to_unsigned(left + 63, 17); lead <= to_signed(37, 8); is_hdr <= '1'; firstrun <= '0'; line <= ok;
          if not PILOTS_ONLY and np = '1' then if np_over = '1' then st <= FREQ_END; else st <= TAIL_1; end if; elsif md.pilots = 0 then st <= FREQ; else st <= KNOWN_1; end if;
        ---------------- a block without pilots: its phase is there; the data from the middle of the block before to the middle of this one
        when BLOCK_1 =>
          if not PILOTS_ONLY then
            b_next <= '1'; nang <= b_ang; line <= '1'; is_hdr <= '0'; intail <= '0'; cnt <= resize(b_half, 11) + 64; dist <= resize(b_half, 17) + 64; lead <= to_signed(1, 8); firstrun <= '0'; pb_a <= blkstart(10 downto 0) + shift_left(resize(b_blk, 11), 7) - 64; pb_pos <= blkstart + shift_left(resize(b_blk, 17), 7) - 64;
            if b_blk = 0 then
              cnt <= to_unsigned(64, 11); dist <= to_unsigned(109, 17); lead <= to_signed(91, 8); firstrun <= '1'; pb_a <= blkstart(10 downto 0); pb_pos <= blkstart;
              if lk = LOCK and miss = 1 and bg_allow = '1' then
                if b_agree > 10000 and bg_acc = '0' then bg_allow <= '0'; bg_acc <= '0'; bg_clr_pre <= '1'; pend <= '0'; else good <= '0'; end if;
              end if;
            end if;
            if b_flush_on = '1' then intail <= '1'; end if; st <= KNOWN_1;
          else st <= READY; end if;
        ---------------- end of a frame without pilots: the last 12 blocks, then from the middle of the last to the next header.  A phase off by more than half a step: the loop has slipped
        when TAIL_1 => if not PILOTS_ONLY then er <= signed(hang - unsigned(rsh8(b_phase))); st <= TAIL_2; else st <= READY; end if;
        when TAIL_2 => if not PILOTS_ONLY then slip <= '0'; if (psk8 = '0' and (er >= 8192 or er <= -8192)) or (psk8 = '1' and (er >= 4096 or er <= -4096)) then slip <= '1'; end if; st <= TAIL_3; else st <= READY; end if;
        when TAIL_3 => if not PILOTS_ONLY then b_corr <= (others => '0'); if ok = '1' and slip = '0' then b_corr <= resize(er, 17) & x"00"; end if; b_flush_on <= '1'; tstart <= '1'; st <= TAIL_4; else st <= READY; end if;
        when TAIL_4 => if not PILOTS_ONLY then b_flush <= tstart; tstart <= '0'; blast <= b_last; bhalf <= b_half; bplace <= blkstart + shift_left(resize(b_blk, 17), 7) + resize(b_half, 17); if np_over = '1' then st <= FREQ_END; elsif b_valid = '1' and b_next = '0' then st <= BLOCK_1; end if; else st <= READY; end if;
        when TAIL_5 => if not PILOTS_ONLY then b_flush_on <= '0'; nang <= hang; line <= ok and not slip; is_hdr <= '1'; firstrun <= '0'; pb_a <= bplace(10 downto 0); pb_pos <= bplace; cnt <= resize(bhalf, 11); dist <= resize(bhalf, 17) + 45; lead <= to_signed(1, 8); st <= KNOWN_1; else st <= READY; end if;
        ---------------- a block of pilots
        when PIL_1 => line <= '1'; c3r <= ps_r(2); c3i <= ps_i(2); c1r <= ps_r(0); c1i <= ps_i(0); lp <= pp; pdp_lat <= pdp; nd_lat <= nd; ok <= '1'; is_hdr <= '0'; pb_a <= pb_addr; pb_pos <= pb_pos_lat; cnt <= to_unsigned(1440, 11);
          lzr <= resize(ps_r(0), 17) + ps_r(1) + ps_r(2); lzi <= resize(ps_i(0), 17) + ps_i(1) + ps_i(2); if pb = 0 then dist <= to_unsigned(1503, 17); lead <= to_signed(91, 8); firstrun <= '1'; else dist <= to_unsigned(1476, 17); lead <= to_signed(37, 8); firstrun <= '0'; end if; st <= PIL_2;
        when PIL_2 => a_re <= resize(lzr, 42); a_im <= resize(lzi, 42); a_start <= '1'; c3r <= lzr(14 downto 0); c3i <= lzi(14 downto 0); c1r <= zlr; c1i <= zli; zlr <= lzr(14 downto 0); zli <= lzi(14 downto 0); st <= PIL_3;
        when PIL_3 => ppr <= ppr + q1 + q2; ppi <= ppi + q3 - q4; m2 <= unsigned(sr) + unsigned(si); st <= PIL_4;          -- last third against the first
        when PIL_4 => if firstrun = '1' then cpr <= (others => '0'); cpi <= (others => '0'); else cpr <= cpr + q1 + q2; cpi <= cpi + q3 - q4; end if; st <= PIL_ANG;      -- this block against the one before
        when PIL_ANG => if a_done = '1' then
          nang <= a_ang; pil_ok := true;
          if lk = LOCK and miss = 1 and firstrun = '1' and bg_allow = '1' then
            if m2 > shift_left(resize(lp, 34), 2) + shift_left(resize(lp, 34), 1) and bg_acc = '0' then bg_allow <= '0'; bg_acc <= '0'; bg_clr_pre <= '1'; pend <= '0'; else good <= '0'; pil_ok := false; end if;
          end if;
          if good = '1' and pil_ok and firstrun = '1' and is_apsk = '1' and (have_p = '0' or pay_pls /= cur_pls) and nd_lat /= 0 then st <= PAY_S1; else st <= KNOWN_1; end if;
        end if;
        ---------------- phase line between two known blocks
        when KNOWN_1 => dl <= nang - lang; st <= KNOWN_2;
        when KNOWN_2 => if line = '1' then d_start <= '1'; st <= KNOWN_3; else st <= KNOWN_4; end if;      -- header missing: the phase goes on turning as before
        when KNOWN_3 => if d_done = '1' then if d_neg = '1' then sl <= -signed(d_num(27 downto 0)); else sl <= signed(d_num(27 downto 0)); end if; st <= KNOWN_4; end if;
        when KNOWN_4 =>                                           -- lead is only 1, 37 (= 33 + 4) or 91 (= 60 + 31): exact shift-add, 0 DSPs
          if lead = 1 then slp <= resize(sl, 36); st <= KNOWN_5;
          elsif lead = 37 then slp <= shift_left(resize(sl, 36), 5) + resize(sl, 36); t3(35 downto 0) <= shift_left(resize(sl, 36), 2); st <= KNOWN_4B;
          else slp <= shift_left(resize(sl, 36), 6) - shift_left(resize(sl, 36), 2); t3(35 downto 0) <= shift_left(resize(sl, 36), 5) - resize(sl, 36); st <= KNOWN_4B; end if;
        when KNOWN_4B => slp <= slp + t3(35 downto 0); st <= KNOWN_5;
        when KNOWN_5 =>
          age_s := n - pb_pos;
          if PILOTS_ONLY then skip_v := '1'; else skip_v := not np; end if;
          job <= (pb_a, cnt, (lang & x"0000") + unsigned(resize(shift_right(slp, 1), 32)), sl, kso, amp, to_unsigned(cnum, 6), bps, ring, firstrun, is_hdr, skip_v);
          if good = '1' and (age_s >= 2040 or (not PILOTS_ONLY and np_over = '1')) then
            overrun <= '1'; if not PILOTS_ONLY and np = '1' then np_over <= '1'; b_abort <= '1'; b_clear <= '1'; b_flush_on <= '0'; end if;
            if is_hdr = '1' or (not PILOTS_ONLY and intail = '1') then st <= FREQ_END; else lang <= nang; if PILOTS_ONLY or np = '0' then st <= LEV_1; else st <= READY; end if; end if;
          else
            j_valid <= good;
            if is_hdr = '1' then if ok = '1' and loud = '0' and is_apsk = '1' and nd /= 0 then st <= PAY_U1; else st <= FREQ; end if; else lang <= nang; if PILOTS_ONLY or np = '0' then st <= LEV_1; elsif intail = '0' then st <= READY; elsif blast = '1' then st <= TAIL_5; else st <= TAIL_4; end if; end if;
          end if;
        ---------------- APSK payload power IIR and amplitude / soft-bit scale (exact model: endframe(), setpay() in model.cpp)
        when PAY_U1 => d_start <= '1'; st <= PAY_U2;
        when PAY_U2 => if d_done = '1' then
          if have_p = '1' and pay_pls = cur_pls then u24 := resize(p_pay, 24) + shift_left(resize(p_pay, 24), 1) + resize(d_num(21 downto 0), 24) + 2; p_pay <= u24(23 downto 2);
          else p_pay <= d_num(21 downto 0); have_p <= '1'; pay_pls <= cur_pls; end if; st <= FREQ; end if;
        when PAY_S1 => d_start <= '1'; st <= PAY_S2;
        when PAY_S2 => if d_done = '1' then p_pay <= d_num(21 downto 0); have_p <= '1'; pay_pls <= cur_pls; pay_ret <= '1'; st <= SETPAY_1; end if;
        when SETPAY_1 => if nk = 0 then n0_q4 <= to_unsigned(1, 26); st <= SETPAY_3; else d_start <= '1'; st <= SETPAY_2; end if;
        when SETPAY_2 => if d_done = '1' then if d_num(25 downto 0) = 0 then n0_q4 <= to_unsigned(1, 26); else n0_q4 <= d_num(25 downto 0); end if; st <= SETPAY_3; end if;
        when SETPAY_3 =>
          if resize(p_pay, 27) > resize(n0_q4, 27) + 16 then u26 := resize(p_pay, 26) - n0_q4; else u26 := to_unsigned(16, 26); end if;
          if u26(25 downto 22) /= "0000" then sq_x <= (others => '1'); else sq_x <= u26(21 downto 0) & "0000"; end if;
          sq_q <= (others => '0'); sq_r <= (others => '0'); sq_n <= 13; st <= SETPAY_4;
        when SETPAY_4 =>                                          -- bit-by-bit restoring sqrt: round(sqrt(es_q8))
          if sq_n /= 0 then
            sq_rem := sq_r(12 downto 0) & sq_x(25 downto 24); sq_tri := sq_q & "01";
            if sq_rem >= sq_tri then sq_r <= sq_rem - sq_tri; sq_q <= sq_q(11 downto 0) & '1'; else sq_r <= sq_rem; sq_q <= sq_q(11 downto 0) & '0'; end if;
            sq_x <= sq_x(23 downto 0) & "00"; sq_n <= sq_n - 1;
          else if sq_r > resize(sq_q, 15) and sq_q /= 8191 then sq_q <= sq_q + 1; end if; st <= SETPAY_5; end if;
        when SETPAY_5 => sp_m <= sq_q * to_unsigned(2385, 14); st <= SETPAY_6;
        when SETPAY_6 => u25 := sp_m(24 downto 0) + 2048; if u25(24 downto 23) /= "00" then amp <= (others => '1'); else amp <= u25(22 downto 12); end if; sp_m <= sq_q * to_unsigned(14928, 14); st <= SETPAY_7;
        when SETPAY_7 => d_start <= '1'; st <= SETPAY_8;
        when SETPAY_8 => if d_done = '1' then if d_num(35 downto 16) /= 0 then kq_pay <= (others => '1'); else kq_pay <= d_num(15 downto 0); end if; if pay_ret = '1' then st <= KNOWN_1; else st <= SCALE_3; end if; end if;
        ---------------- frequency.  aa: phase step from pilot block to pilot block, exact but only up to whole turns.  How many turns: from the coarse frequency (thirds) and from the phase at the end of the last run,
        ---------------- which has another length.  A decision after 1, 4 more, 8 more and then every 16 frames; in between half of what is left is taken off.
        when FREQ =>
          a_re <= cpr; a_im <= cpi; rhop <= dist * to_unsigned(45466, 17);
          if not PILOTS_ONLY and np = '1' then if ok = '1' then st <= TURNS_1; else st <= FREQ_END; end if;
          elsif ok = '0' then phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; st <= FREQ_END;
          elsif md.pilots < 2 then st <= FREQ_END; else a_start <= '1'; seen <= seen + 1; st <= FREQ_A; end if;
        when FREQ_A => rho <= signed(rhop(27 downto 10)); a_re <= phr; a_im <= phi;
          if a_done = '1' then aa <= signed(a_ang); if (age = 0) or (age = 1 and seen = 4) or (age = 2 and seen = 8) or seen = 16 then a_start <= '1'; st <= FREQ_H; else st <= FREQ_T1; end if; end if;
        when FREQ_T1 => at <= aa * to_signed(45466, 18); st <= FREQ_T2;
        when FREQ_T2 => jump <= resize(shift_right(at, 12), 32); st <= FREQ_END;
        when FREQ_H => at <= aa * to_signed(45466, 18); arho <= aa * rho; if a_done = '1' then ah <= signed(a_ang); a_re <= ppr; a_im <= ppi; a_start <= '1'; st <= FREQ_P; end if;
        when FREQ_P => if a_done = '1' then ap <= signed(a_ang); st <= FREQ_1; end if;
        when FREQ_1 =>
          if age = 0 then if md.pilots >= 20 then wp <= to_signed(423, 12); elsif md.pilots >= 12 then wp <= to_signed(317, 12); elsif md.pilots >= 4 then wp <= to_signed(141, 12); else wp <= to_signed(90, 12); end if;      -- two headers the first time
          elsif md.pilots >= 20 then wp <= to_signed(599, 12); elsif md.pilots >= 12 then wp <= to_signed(484, 12); elsif md.pilots >= 4 then wp <= to_signed(248, 12); else wp <= to_signed(165, 12); end if; st <= FREQ_2;
        when FREQ_2 => t1 <= ah * (to_signed(1024, 12) - wp); t2 <= ap * wp; ee <= signed(dl) - arho(31 downto 16); st <= FREQ_3;
        when FREQ_3 => x_a <= resize(t1, XAW); x_b <= to_unsigned(1092, XBW); x_go <= '1'; st <= FREQ_3A;
        when FREQ_3A => if x_done = '1' then t3 <= x_p(41 downto 0); x_a <= resize(t2, XAW); x_b <= to_unsigned(2731, XBW); x_go <= '1'; st <= FREQ_3B; end if;
        when FREQ_3B => if x_done = '1' then t4 <= x_p(41 downto 0); st <= FREQ_4; end if;
        when FREQ_4 => ff <= resize(shift_right(t3 + t4, 10), 32); st <= FREQ_5;
        when FREQ_5 => s34 := shift_right(at, 10); ff <= ff - s34(31 downto 0); st <= FREQ_6;
        when FREQ_6 => x_a <= resize(ff, XAW); x_b <= to_unsigned(1476, XBW); x_go <= '1'; st <= FREQ_6A;
        when FREQ_6A => if x_done = '1' then fk <= x_p(43 downto 0); st <= FREQ_7; end if;
        when FREQ_7 => if fk(43 downto 24) > 2047 then kc <= to_signed(2047, 12); elsif fk(43 downto 24) < -2048 then kc <= to_signed(-2048, 12); else kc <= fk(35 downto 24); end if;
          s18 := shift_left(rho, 2); ek <= ee + s18(15 downto 0); k <= to_signed(-4, 4); kt <= (others => '0'); best <= (others => '1'); bk <= (others => '0'); kv <= "000"; st <= FREQ_8;
        when FREQ_8 =>                                            -- k = -4 .. 4, three steps behind each other
          if k = 5 then kv(1) <= '0'; else kv(1) <= '1'; ek <= ek - rho(15 downto 0); k <= k + 1; end if; kd(1) <= k; ke <= ek(15 downto 4); kt <= resize(kc, 13) - shift_left(resize(k, 13), 8);
          kv(2) <= kv(1); kd(2) <= kd(1); es <= ke * ke; ds <= kt * kt;
          kv(3) <= kv(2); kd(3) <= kd(2); u27 := shift_left(resize(unsigned(es), 27), 1); if age = 1 then u27 := shift_right(u27, 2); elsif age = 2 then u27 := shift_right(u27, 3); elsif age = 3 then u27 := shift_right(u27, 4); end if;
          u27 := u27 + resize(unsigned(ds), 27); if age /= 0 and kd(2) /= 0 then u27 := u27 + 24576; end if; c <= u27;
          if kv(3) = '1' and c < best then best <= c; bk <= kd(3); end if;
          if k = 5 and kv = "000" then st <= FREQ_9; end if;
        when FREQ_9 =>                                            -- bk is -4..4: exact lookup for bk * 2909846, 0 DSPs
          case to_integer(bk) is
            when -4 => fk <= to_signed(-11639384, 44); when -3 => fk <= to_signed(-8729538, 44);
            when -2 => fk <= to_signed( -5819692, 44); when -1 => fk <= to_signed(-2909846, 44);
            when  1 => fk <= to_signed(  2909846, 44); when  2 => fk <= to_signed( 5819692, 44);
            when  3 => fk <= to_signed(  8729538, 44); when  4 => fk <= to_signed(11639384, 44);
            when others => fk <= (others => '0');
          end case; st <= FREQ_10;
        when FREQ_10 => ff <= resize(shift_right(at, 10) + resize(fk, 34), 32); st <= FREQ_11;
        when FREQ_11 => if age = 0 or bk /= 0 then jump <= shift_right(ff, 1); else jump <= resize(shift_right(at, 12), 32); end if; if age = 0 then b_clear <= '1'; end if;
          phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; if age < 3 then age <= age + 1; end if; st <= FREQ_END;
        ---------------- the same without pilots.  The loop has counted the whole turns; header to header says exactly how much of a turn
        when TURNS_1 => if not PILOTS_ONLY then dh <= signed(hang - a0); pd <= b_phase - signed(resize(a0 & x"00", 32)); st <= TURNS_2; else st <= READY; end if;
        when TURNS_2 => if not PILOTS_ONLY then sf <= pd - shift_left(resize(dh, 32), 8) + 8388608; if age = 0 then if b_pieces = 0 then st <= FREQ_END; else st <= SEEK_1; end if; else st <= TURNS_3; end if; else st <= READY; end if;
        when TURNS_3 => if not PILOTS_ONLY then kk <= sf(31 downto 24); st <= TURNS_5;        -- does the loop hold anything?  Half of what the weakest usable signal gives is expected
          if psk8 = '0' then if md.data > 8100 then dnew <= doubt + 137500; else dnew <= doubt + 34400; end if; else if md.data > 5400 then dnew <= doubt + 81600; else dnew <= doubt + 20400; end if; end if; else st <= READY; end if;
        when TURNS_5 => if not PILOTS_ONLY then dnew <= dnew - b_agree; st <= TURNS_6; else st <= READY; end if;
        when TURNS_6 => if not PILOTS_ONLY then if dnew > 60000 then doubt <= (others => '0'); age <= 0; b_clear <= '1'; st <= FREQ_END; elsif dnew < 0 then doubt <= (others => '0'); st <= TURNS_4; else doubt <= dnew; st <= TURNS_4; end if; else st <= READY; end if;      -- no: search again
        when TURNS_4 => if not PILOTS_ONLY then x_a <= resize(kk & x"0000", XAW) + resize(dh, XAW); x_b <= to_unsigned(per_len(to_integer(mlen(14 downto 0))), XBW); x_go <= '1'; phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; st <= SEEK_8; else st <= READY; end if;
        ---------------- first time: is there a frequency that stands out?  (75 * best - sum) * pieces * 16 > NEED * sum
        when SEEK_1 => if not PILOTS_ONLY then t75 <= shift_left(resize(b_best, 47), 6) + shift_left(resize(b_best, 47), 3); st <= SEEK_2; else st <= READY; end if;
        when SEEK_2 => if not PILOTS_ONLY then t75 <= t75 + shift_left(resize(b_best, 47), 1) + b_best; st <= SEEK_3; else st <= READY; end if;
        when SEEK_3 => if not PILOTS_ONLY then x_a <= resize(signed(resize(t75, 48)) - signed(resize(b_sum, 48)), XAW); x_b <= resize(b_pieces & "0000", XBW); x_go <= '1'; st <= SEEK_4; else st <= READY; end if;
        when SEEK_4 => if not PILOTS_ONLY then if x_done = '1' then lhs <= x_p_w; x_a <= resize(signed(resize(b_sum, 48)), XAW); if b_weight > 63 then x_b <= to_unsigned(NEED(63), XBW); else x_b <= to_unsigned(NEED(to_integer(b_weight(5 downto 0))), XBW); end if; x_go <= '1'; st <= SEEK_5; end if; else st <= READY; end if;
        when SEEK_5 => if not PILOTS_ONLY then a_re <= b_lr; a_im <= b_li;
          if x_done = '1' then a_start <= '1'; if lhs <= x_p_w then a_re <= phr; a_im <= phi; st <= SEEK_9; else st <= SEEK_6; end if; end if; else st <= READY; end if;
        when SEEK_6 => if not PILOTS_ONLY then                    -- frequency: the step of the search and the turn from piece to piece; odd steps turn by half a turn themselves
          s18 := resize(signed(a_ang), 18); if b_bin(0) = '0' then s18 := resize(signed(a_ang xor x"8000"), 18); end if;
          sf <= shift_left(resize(signed('0' & b_bin), 32) - 37, 18) + shift_left(resize(s18, 32), 3);
          if a_done = '1' then st <= SEEK_7; b_clear <= '1'; phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; doubt <= (others => '0'); d_wait <= 0; end if; else st <= READY; end if;
        when SEEK_7 => if not PILOTS_ONLY then                    -- whole turns from header to header; in the first frame of all the header's phase says nothing, the frequency was changed after it
          if d_wait = 0 then x_a <= resize(sf, XAW); x_b <= resize(mlen, XBW); x_go <= '1'; jump <= shift_right(sf, 1); d_wait <= 1; if young = '1' then age <= 1; st <= FREQ_END; end if;
          elsif d_wait = 1 then if x_done = '1' then pd <= x_p_w(47 downto 16); d_wait <= 2; end if;
          elsif d_wait = 2 then sf <= pd - dh + 32768; d_wait <= 3;
          else kk <= sf(23 downto 16); st <= TURNS_4; end if; else st <= READY; end if;
        when SEEK_8 => if not PILOTS_ONLY then if x_done = '1' then if age = 0 then jump <= x_p_w(48 downto 17); age <= 1; else jump <= x_p_w(49 downto 18); end if; st <= FREQ_END; end if; else st <= READY; end if;
        when SEEK_9 => if not PILOTS_ONLY then                    -- nothing for a long time, or the headers say it is outside: the header search was a step off; start over from what all headers together say
          ah <= signed(a_ang); x_b <= to_unsigned(1092, XBW); if a_done = '1' then st <= SEEK_10; d_wait <= 0; end if; else st <= READY; end if;
        when SEEK_10 => if not PILOTS_ONLY then x_a <= resize(ah, XAW);
          if d_wait = 0 then if b_pieces >= 60 or (b_pieces >= 9 and (ah > 7200 or ah < -7200)) then x_go <= '1'; d_wait <= 1; else st <= FREQ_END; end if;
          elsif x_done = '1' then jump <= x_p_w(32 downto 1); b_clear <= '1'; phr <= (others => '0'); phi <= (others => '0'); ppr <= (others => '0'); ppi <= (others => '0'); seen <= 0; st <= FREQ_END; end if; else st <= READY; end if;
        ---------------- no header where one should be: the phase goes on turning as before
        when MISS_1 => x_a <= resize(sl, XAW); x_b <= resize(dist, XBW); x_go <= '1'; st <= MISS_2;
        when MISS_2 => if x_done = '1' then hang <= lang + unsigned(x_p(31 downto 16)); x_a <= (others => '0'); x_go <= '1'; st <= BEGIN_0; end if;
        when FREQ_END => young <= '0';
          if age = 0 then good <= '0'; else good <= '1'; end if; h0 <= hstart; x_a <= resize(jump, XAW); x_b <= to_unsigned(JD, XBW); x_go <= '1'; st <= BEGIN_0;
          if ok = '1' then miss <= 0;
          else m_pls <= cur_pls; miss <= miss + 1; if miss >= 1 then good <= '0'; end if; if (not PILOTS_ONLY and np = '1') or md.pilots /= 0 then x_go <= '0'; st <= MISS_1; end if; if miss = 4 then lk <= SEARCH; pend <= '0'; bg_allow <= '0'; lset <= '0'; f_leak <= '1'; st <= READY; end if; end if;
        when FOUND_ANG => if a_done = '1' then hang <= a_ang; x_a <= (others => '0'); x_go <= '1'; st <= BEGIN_0; end if;
        ---------------- a frame begins
        when BEGIN_0 => a0 <= hang + unsigned(x_p(30 downto 15)); if x_done = '1' then st <= BEGIN_1; end if;      -- phase as if the frequency had changed at the header: JD symbols from its middle to the change
        when BEGIN_1 => lang <= a0; if jump /= 0 then jset <= '1'; end if; if lk = LOCK then lset <= '1'; lval <= not ok; end if; if ok = '1' then ssm <= ssm - shift_right(ssm, 2); srs <= srs - shift_right(srs, 2); nk <= nk - shift_right(nk, 2); end if; cur_pls <= m_pls; is_hdr <= '1';
          c3r <= h3r(17 downto 3); c3i <= h3i(17 downto 3); c1r <= h1r(17 downto 3); c1i <= h1i(17 downto 3); lzr <= hzr(18 downto 2); lzi <= hzi(18 downto 2); lp <= h_pow; st <= BEGIN_2;
        when BEGIN_2 => loud <= '0'; st <= BEGIN_3;
        when BEGIN_3 => md <= rom_md; mlen <= to_unsigned(rom_md.len, 17); if rom_md.len >= 300 then mlen_m300 <= to_unsigned(rom_md.len - 300, 17); else mlen_m300 <= (others => '0'); end if; mlen_p90 <= to_unsigned(rom_md.len + 90, 17); h_end <= h0 + to_unsigned(rom_md.len, 17); bps <= to_unsigned(rom_md.bps, 3); if rom_md.bps = 3 then psk8 <= '1'; else psk8 <= '0'; end if; if rom_md.ring < 0 then ring <= (others => '0'); else ring <= to_unsigned(rom_md.ring, 4); end if; if rom_md.code < 0 then cnum <= 0; else cnum <= rom_md.code; end if;
          np <= '0'; if rom_md.code < 0 or (rom_md.bps >= 4 and not APSK) or (rom_md.pilots = 0 and PILOTS_ONLY) then good <= '0'; elsif rom_md.pilots = 0 then np <= '1'; end if; if fresh = '1' then phr <= phr + q1 + q2; phi <= phi + q3 - q4; end if; fresh <= '0'; if ok = '1' then st <= LEV_1; else st <= SCALE_3; end if;
        ---------------- length and spread of a known block
        when LEV_1 => ax <= unsigned(abs(lzr)); ay <= unsigned(abs(lzi)); st <= LEV_2;
        when LEV_2 => m2 <= unsigned(sr) + unsigned(si); if ax < ay then ax <= ay; ay <= ax; end if; st <= LEV_3;
        when LEV_3 =>
          if is_hdr = '1' then if m2(33 downto 26) /= 0 then mm <= (others => '1'); else mm <= m2(25 downto 9); end if; else if m2(33 downto 23) /= 0 then mm <= (others => '1'); else mm <= m2(22 downto 6); end if; end if;
          u := resize(ax, 18) - resize(shift_right(resize(ax, 18) + 7, 3), 18) + shift_right(resize(ay, 18), 1); if u < ax then u := resize(ax, 18); end if; mg <= u; st <= LEV_4;
        when LEV_4 => if is_hdr = '1' then mpr <= mm * to_unsigned(34371, 17); else mpr <= mm * to_unsigned(116508, 17); end if; mgh <= mg * to_unsigned(879, 10); st <= LEV_5;
        when LEV_5 => if is_hdr = '1' then rs <= signed(resize(lp, 26)) - signed(resize(mpr(33 downto 13), 26)); ssm <= ssm + mgh(27 downto 10); else rs <= signed(resize(lp, 26)) - signed(resize(mpr(33 downto 16), 26)); ssm <= ssm + mg; end if; st <= LEV_6;
        when LEV_6 => if rs < 1 then srs <= srs + 1; else srs <= srs + unsigned(rs(24 downto 0)); end if; if is_hdr = '1' then nk <= nk + 1440; st <= SCALE_1; else nk <= nk + 576; st <= READY; end if;
        when SCALE_1 => d_start <= '1'; st <= SCALE_2;
        when SCALE_2 => if d_done = '1' then if d_num(35 downto 16) /= 0 then kq <= (others => '1'); else kq <= d_num(15 downto 0); end if; if is_apsk = '1' and have_p = '1' and pay_pls = cur_pls then pay_ret <= '0'; st <= SETPAY_1; else st <= SCALE_3; end if; end if;
        when SCALE_3 => st <= READY; np_over <= '0'; if lk = VERIFY then fset <= '1'; f_step <= FSTEP(to_integer(h_step)); end if;
          if not PILOTS_ONLY then b_start <= np; b_first <= h0 + 90; b_count <= to_unsigned(md.data, 15); b_look <= '0'; if age = 0 then b_look <= '1'; end if; b_fast <= '0'; if (psk8 = '0' and kq >= 320) or (psk8 = '1' and kq >= 1000) then b_fast <= '1'; end if; end if;
        when others => st <= READY;
      end case;
      if rst = '1' then st <= READY; fresh <= '0'; loud <= '0'; pw1 <= (others => '0'); lk <= SEARCH; f <= (others => '0'); f_step <= (others => '0'); mlen_m300 <= (others => '0'); mlen_p90 <= (others => '0'); h_end <= (others => '0'); good <= '0'; miss <= 0; seen <= 0; age <= 0; doubt <= (others => '0'); young <= '0'; jset <= '0'; np <= '0'; np_over <= '0'; b_flush_on <= '0'; tstart <= '0'; jump <= (others => '0'); kq <= (others => '0'); kq_pay <= (others => '0'); amp <= (others => '0'); nk <= (others => '0'); p_pay <= (others => '0'); have_p <= '0'; pay_pls <= (others => '0'); pay_ret <= '0'; bps <= to_unsigned(2, 3); ring <= (others => '0'); cur_pls <= (others => '0'); pend <= '0'; pend_hstart <= (others => '0'); pend_mag <= (others => '0'); pend_set <= '0'; h_from_q <= '0'; bg_allow <= '0'; bg_run <= '0'; bg_chk <= '0'; bg_acc <= '0'; bg_clr_pre <= '0'; bg_jump <= '0'; bg_wait <= 0; bg_hstart <= (others => '0'); f_leak <= '1'; lset <= '0'; lval <= '0'; fset <= '0'; f_late <= '0'; end if;
    end if;
  end process;
end architecture;
