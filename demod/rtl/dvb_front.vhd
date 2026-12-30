-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Front end of the DVB-S2 receiver: about 2 samples per symbol in, symbols out.  Exact model: struct Front in model.cpp.
--   carrier NCO and mixer -> matched filter that is also the resampler (32 positions between two samples) -> level control -> Gardner timing detector and loop
-- Samples overlap through the mixer and the post-filter loops while keeping timing and level feedback exact: with LANES = 5, 15 clocks per symbol for 25 taps, 22 for 50 taps (roll-offs below 0.15); LANES = 10 makes that 15 again.  When the timing loop pulls hard, some symbols take one sample instead of two and nearly as many clocks, so the input needs up to 3.3 % more: 15.5 and 22.7.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all;
entity dvb_front is
  generic (LANES : positive := 5);                                -- filter taps per clock, must divide TAPS; two multipliers each
  port (
    clk, rst  : in  std_logic;
    fcw       : in  signed(31 downto 0);                          -- frequency to take off: minus 2**32 turns per sample
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_re, s_im : in signed(15 downto 0);
    m_valid   : out std_logic;                                    -- one clock per symbol, no waiting
    m_re, m_im : out signed(11 downto 0);                         -- mean of |symbol|^2 (with noise): 2**18
    rate      : out signed(24 downto 0);                          -- timing integrator, 2**36 = one sample per sample
    leak      : in  std_logic := '0');                            -- not locked yet: fast timing loop, its integrator gently pulled toward 0
end entity;
architecture rtl of dvb_front is
  constant STEPS : positive := TAPS / LANES;
  -- mixer and 4-sample output buffer (hides the 15-clock rotator and occasional two-output samples)
  signal ph : unsigned(31 downto 0); signal take, mx_v, room, w_v : std_logic; signal mx_re, mx_im : signed(16 downto 0); signal w_re, w_im : signed(15 downto 0);
  type buf_t is array (0 to 3) of signed(16 downto 0); signal f_re, f_im : buf_t;
  signal f_wp, f_rp : unsigned(1 downto 0); signal f_cnt, inflight : natural range 0 to 4; signal drain : natural range 0 to 15;
  -- filter delay line and schedule
  type line_t is array (0 to TAPS - 1) of signed(16 downto 0); signal dr, di : line_t;
  signal nxt : signed(26 downto 0); signal tint : signed(25 downto 0); signal corr : signed(20 downto 0); signal mid, out_mid : std_logic;
  signal corr_wait, nxt_pend : std_logic; signal g_cool : natural range 0 to 6;
  signal filt_rem : natural range 0 to TAPS; signal s_r : natural range 0 to TAPS; signal ra_r : natural range 0 to 32 * TAPS;
  signal launch, go, first0, last0, mid0 : std_logic; signal s_cur : natural range 0 to STEPS - 1; signal ra_cur : natural range 0 to 32 * STEPS - 1;
  signal v1, v2, v3, f1, f2, f3, l1, l2, l3, m1, m2, m3 : std_logic; signal sr, si : signed(33 downto 0);
  type coef_t is array (0 to LANES - 1) of signed(11 downto 0); signal h : coef_t;
  type samp_t is array (0 to LANES - 1) of signed(16 downto 0); signal xr, xi : samp_t;
  type prod_t is array (0 to LANES - 1) of signed(28 downto 0); signal pr, pi : prod_t;
  -- ar, ai, sum_r, sum_i, rr, ri stay out of the multiplier blocks (ISE 14.7 OPMODE fault and prevents DSP adders on the 34-bit sum)
  attribute use_dsp48 : string; signal ar, ai, sum_r, sum_i, rnd_r, rnd_i : signed(33 downto 0);
  attribute use_dsp48 of ar : signal is "no"; attribute use_dsp48 of ai : signal is "no";
  attribute use_dsp48 of sum_r : signal is "no"; attribute use_dsp48 of sum_i : signal is "no";
  attribute use_dsp48 of rnd_r : signal is "no"; attribute use_dsp48 of rnd_i : signal is "no";
  -- post-filter pipeline: level, Gardner timing, AGC
  signal v_rr, m_rr, v_gr, m_gr, v_y, m_y, v_sym, v_e, v_ec, v_u : std_logic;
  signal rr, ri : signed(17 downto 0);
  signal gacc : unsigned(28 downto 0); signal g : signed(17 downto 0); signal gr, gi : signed(35 downto 0);
  signal yr, yi, ymr, ymi, y1r, y1i : signed(11 downto 0); signal e1, e2, dp : signed(24 downto 0); signal dfr, dfi : signed(12 downto 0); signal p1, p2 : signed(23 downto 0);
  signal ec : signed(20 downto 0); signal er : signed(17 downto 0); signal upd : signed(35 downto 0);
  function clamp(v : signed; n : positive) return signed is begin    -- to n bits
    if v(v'high downto n - 1) = 0 or v(v'high downto n - 1) = -1 then return resize(v, n); elsif v(v'high) = '1' then return shift_left(to_signed(-1, n), n - 1); else return not shift_left(to_signed(-1, n), n - 1); end if; end;
  -- filter taps, one table per lane: position * STEPS + step
  type rom_t is array (0 to 32 * STEPS - 1) of signed(11 downto 0);
  function tab(l : natural) return rom_t is variable r : rom_t; begin for p in 0 to 31 loop for s in 0 to STEPS - 1 loop r(p * STEPS + s) := to_signed(RRC(p)(l * STEPS + s), 12); end loop; end loop; return r; end;
begin
  assert TAPS mod LANES = 0 report "LANES must divide the number of taps" severity failure;
  -------------------------------- mixer: up to 4 samples in flight
  take <= '1' when w_v = '1' and inflight < 4 and drain = 0 else '0'; room <= take or not w_v; s_ready <= room;
  mix : entity work.cordic_rot generic map (16, 1) port map (clk, take, w_re, w_im, ph(31 downto 16), "0", mx_v, mx_re, mx_im, open);

  -------------------------------- filter launch & lanes
  launch <= '1' when nxt_pend = '0' and filt_rem = 0 and nxt < 0 and (mid = '0' or g_cool = 0) else '0';
  go <= '1' when filt_rem /= 0 or launch = '1' else '0';
  first0 <= '1' when filt_rem = 0 else '0';
  last0 <= '1' when (filt_rem = 0 and STEPS = 1) or filt_rem = 1 else '0';
  mid0 <= mid when filt_rem = 0 else out_mid;
  s_cur <= s_r when filt_rem /= 0 else 0;
  ra_cur <= ra_r when filt_rem /= 0 else to_integer(unsigned(nxt(23 downto 19))) * STEPS;
  lane : for l in 0 to LANES - 1 generate
    constant T : rom_t := tab(l);
  begin
    process (clk) begin if rising_edge(clk) then h(l) <= T(ra_cur); xr(l) <= dr(l * STEPS + s_cur); xi(l) <= di(l * STEPS + s_cur); pr(l) <= xr(l) * h(l); pi(l) <= xi(l) * h(l); end if; end process;
  end generate;

  -------------------------------- order of work, level, timing
  sum_r <= sr when f3 = '1' else ar + sr; sum_i <= si when f3 = '1' else ai + si;
  rnd_r <= sum_r + 1024; rnd_i <= sum_i + 1024;
  g <= signed('0' & std_logic_vector(gacc(28 downto 12))); rate <= to_signed(2 ** 24 - 1, 25) when tint = 2 ** 24 else resize(tint, 25);
  process (clk)
    variable ur, ui : signed(33 downto 0); variable t : signed(35 downto 0); variable e : signed(25 downto 0);
    variable q : signed(24 downto 0); variable a : signed(30 downto 0); variable i : signed(27 downto 0); variable nx : signed(26 downto 0);
    variable f_pop : std_logic; variable nc, ni : natural range 0 to 4; variable p : natural range 0 to 31;
  begin
    if rising_edge(clk) then
      -- mixer input and output FIFO
      if room = '1' then w_v <= s_valid; w_re <= s_re; w_im <= s_im; end if;
      if take = '1' then ph <= ph + unsigned(fcw); end if;
      if drain /= 0 then drain <= drain - 1; end if;
      f_pop := '0';
      -- filter accumulation and rounding
      v1 <= go; f1 <= first0; l1 <= last0; m1 <= mid0;
      v2 <= v1; f2 <= f1; l2 <= l1; m2 <= m1;
      v3 <= v2; f3 <= f2; l3 <= l2; m3 <= m2;
      ur := (others => '0'); ui := (others => '0');
      for l in 0 to LANES - 1 loop ur := ur + pr(l); ui := ui + pi(l); end loop; sr <= ur; si <= ui;
      v_rr <= '0';
      if v3 = '1' then
        if l3 = '1' then rr <= clamp(shift_right(rnd_r, 11), 18); ri <= clamp(shift_right(rnd_i, 11), 18); v_rr <= '1'; m_rr <= m3;
        else ar <= sum_r; ai <= sum_i; end if;
      end if;
      -- filter step counter and resampler timing
      if g_cool /= 0 then g_cool <= g_cool - 1; end if;
      if filt_rem /= 0 then
        filt_rem <= filt_rem - 1;
        if filt_rem > 1 then s_r <= s_r + 1; ra_r <= ra_r + 1; end if;
      end if;
      if nxt_pend = '1' and corr_wait = '0' then
        nx := resize(nxt + 2 ** 24 + shift_right(tint, 12) - corr, 27); corr <= (others => '0'); nxt_pend <= '0';
        if nx >= 0 and filt_rem = 0 and f_cnt /= 0 then
          dr <= f_re(to_integer(f_rp)) & dr(0 to TAPS - 2); di <= f_im(to_integer(f_rp)) & di(0 to TAPS - 2); f_pop := '1'; nxt <= nx - 2 ** 24;
        else nxt <= nx; end if;
      elsif launch = '1' then
        p := to_integer(unsigned(nxt(23 downto 19)));
        if STEPS > 1 then filt_rem <= STEPS - 1; s_r <= 1; ra_r <= p * STEPS + 1; out_mid <= mid; end if;
        mid <= not mid;
        if mid = '0' then nxt <= resize(nxt + 2 ** 24 + shift_right(tint, 12), 27); corr_wait <= '1'; g_cool <= 6;
        elsif corr_wait = '1' then nxt_pend <= '1';
        else nxt <= resize(nxt + 2 ** 24 + shift_right(tint, 12) - corr, 27); corr <= (others => '0'); end if;
      elsif nxt_pend = '0' and filt_rem = 0 and nxt >= 0 and f_cnt /= 0 then
        dr <= f_re(to_integer(f_rp)) & dr(0 to TAPS - 2); di <= f_im(to_integer(f_rp)) & di(0 to TAPS - 2); f_pop := '1'; nxt <= nxt - 2 ** 24;
      end if;
      -- FIFO pointers and in-flight count
      nc := f_cnt;
      if mx_v = '1' and drain = 0 then f_re(to_integer(f_wp)) <= mx_re; f_im(to_integer(f_wp)) <= mx_im; f_wp <= f_wp + 1; nc := nc + 1; end if;
      if f_pop = '1' then f_rp <= f_rp + 1; nc := nc - 1; end if;
      f_cnt <= nc;
      ni := inflight; if take = '1' then ni := ni + 1; end if; if f_pop = '1' then ni := ni - 1; end if; inflight <= ni;
      -- gain, Gardner timing detector and AGC
      gr <= rr * g; gi <= ri * g; v_gr <= v_rr; m_gr <= m_rr;
      t := gr + 16384; yr <= clamp(shift_right(t, 15), 12); t := gi + 16384; yi <= clamp(shift_right(t, 15), 12); v_y <= v_gr; m_y <= m_gr;
      m_valid <= '0'; v_sym <= '0';
      if v_y = '1' then
        if m_y = '1' then ymr <= yr; ymi <= yi;
        else dfr <= resize(yr, 13) - y1r; dfi <= resize(yi, 13) - y1i; y1r <= yr; y1i <= yi; m_re <= yr; m_im <= yi; m_valid <= '1'; p1 <= yr * yr; p2 <= yi * yi; v_sym <= '1'; end if;
      end if;
      e1 <= dfr * ymr; e2 <= dfi * ymi; dp <= resize(p1, 25) + p2; v_e <= v_sym;
      e := resize(e1, 26) + e2; ec <= clamp(e, 21);
      q := dp; if q > 2 ** 20 then q := to_signed(2 ** 20, 25); end if; q := to_signed(2 ** 18, 25) - q; er <= resize(shift_right(q, 4), 18); v_ec <= v_e;
      v_u <= '0';
      if v_ec = '1' then
        corr_wait <= '0';
        if leak = '1' then corr <= ec; i := resize(tint, 28) - ec - shift_right(resize(tint, 28), 12);      -- not locked yet: fast, and slowly forgetting
        else corr <= shift_right(ec, 2); i := resize(tint, 28) - shift_right(ec, 3); end if;                               -- locked: slow and well damped
        if i > 2 ** 24 then i := to_signed(2 ** 24, 28); elsif i < -2 ** 24 then i := to_signed(-2 ** 24, 28); end if; tint <= i(25 downto 0);
        upd <= g * er; v_u <= '1';
      end if;
      if v_u = '1' then
        a := signed("00" & std_logic_vector(gacc)) + resize(shift_right(upd, 12), 31); if a > 2 ** 29 - 1 then a := to_signed(2 ** 29 - 1, 31); elsif a < 2 ** 17 then a := to_signed(2 ** 17, 31); end if; gacc <= unsigned(a(28 downto 0));
      end if;
      if rst = '1' then
        ph <= (others => '0'); w_v <= '0'; f_wp <= (others => '0'); f_rp <= (others => '0'); f_cnt <= 0; inflight <= 0;
        if inflight /= 0 then drain <= 15; end if;
        nxt <= (others => '0'); tint <= (others => '0'); corr <= (others => '0'); mid <= '1'; corr_wait <= '0'; nxt_pend <= '0'; g_cool <= 0; filt_rem <= 0;
        v1 <= '0'; v2 <= '0'; v3 <= '0'; v_rr <= '0'; v_gr <= '0'; v_y <= '0'; v_sym <= '0'; v_e <= '0'; v_ec <= '0'; v_u <= '0'; m_valid <= '0';
        gacc <= to_unsigned(2 ** 27, 29); y1r <= (others => '0'); y1i <= (others => '0'); ymr <= (others => '0'); ymi <= (others => '0'); dr <= (others => (others => '0')); di <= (others => (others => '0'));
      end if;
    end if;
  end process;
end architecture;
