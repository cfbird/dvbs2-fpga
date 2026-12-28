-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Front end of the DVB-S2 receiver: about 2 samples per symbol in, symbols out.  Exact model: struct Front in model.cpp.
--   carrier NCO and mixer -> matched filter that is also the resampler (32 positions between two samples) -> level control -> Gardner timing detector and loop
-- A sample takes about 15 + 25 / LANES clocks (one output of the filter; now and then none or two), the mixer works ahead by one sample.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all;
entity dvb_front is
  generic (LANES : positive := 5);                                -- filter taps per clock, 1, 5 or 25; two multipliers each
  port (
    clk, rst  : in  std_logic;
    fcw       : in  signed(31 downto 0);                          -- frequency to take off: minus 2**32 turns per sample
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_re, s_im : in signed(15 downto 0);
    m_valid   : out std_logic;                                    -- one clock per symbol, no waiting
    m_re, m_im : out signed(11 downto 0);                         -- mean of |symbol|^2 (with noise): 2**18
    rate      : out signed(24 downto 0));                         -- timing integrator, 2**36 = one sample per sample
end entity;
architecture rtl of dvb_front is
  constant STEPS : positive := TAPS / LANES;
  signal ph : unsigned(31 downto 0); signal take, mx_v, have : std_logic; signal mx_re, mx_im, hr, hi : signed(16 downto 0); signal busy : std_logic; signal w_v, room : std_logic; signal w_re, w_im : signed(15 downto 0);      -- one sample waiting: some samples take twice as long as others
  type line_t is array (0 to TAPS - 1) of signed(16 downto 0); signal dr, di : line_t;
  type state_t is (IDLE, CHECK, MAC, F1, F2, F3, F4, F5, F6, F7, F8, F9);
  signal st : state_t; signal nxt : signed(26 downto 0); signal tint : signed(25 downto 0); signal corr : signed(20 downto 0); signal mid : std_logic;
  signal cnt : natural range 0 to TAPS + 4; signal go, go1, go2, go3 : std_logic; signal sr, si : signed(33 downto 0); signal s : natural range 0 to STEPS - 1;
  type coef_t is array (0 to LANES - 1) of signed(11 downto 0); signal h : coef_t;
  type samp_t is array (0 to LANES - 1) of signed(16 downto 0); signal xr, xi : samp_t;
  type prod_t is array (0 to LANES - 1) of signed(28 downto 0); signal pr, pi : prod_t;
  -- ar and ai must stay out of the multiplier blocks: ISE 14.7 puts them there without the start value 1024, and every output of the filter then begins with a rest of the one before
  attribute use_dsp48 : string; signal ar, ai : signed(33 downto 0); attribute use_dsp48 of ar : signal is "no"; attribute use_dsp48 of ai : signal is "no";
  signal rr, ri : signed(17 downto 0);
  signal gacc : unsigned(28 downto 0); signal g : signed(17 downto 0); signal gr, gi : signed(35 downto 0);
  signal yr, yi, ymr, ymi, y1r, y1i : signed(11 downto 0); signal e1, e2, dp : signed(24 downto 0); signal dfr, dfi : signed(12 downto 0); signal p1, p2 : signed(23 downto 0);
  signal er : signed(17 downto 0); signal upd : signed(35 downto 0);
  function clamp(v : signed; n : positive) return signed is begin    -- to n bits
    if v(v'high downto n - 1) = 0 or v(v'high downto n - 1) = -1 then return resize(v, n); elsif v(v'high) = '1' then return shift_left(to_signed(-1, n), n - 1); else return not shift_left(to_signed(-1, n), n - 1); end if; end;
  -- filter taps, one table per lane: position * STEPS + step
  type rom_t is array (0 to 32 * STEPS - 1) of signed(11 downto 0);
  function tab(l : natural) return rom_t is variable r : rom_t; begin for p in 0 to 31 loop for s in 0 to STEPS - 1 loop r(p * STEPS + s) := to_signed(RRC(p)(l * STEPS + s), 12); end loop; end loop; return r; end;
  signal ra : natural range 0 to 32 * STEPS - 1;
begin
  assert TAPS mod LANES = 0 report "LANES must divide the number of taps" severity failure;
  -------------------------------- mixer: one sample waits at its end
  take <= w_v and not busy; room <= take or not w_v; s_ready <= room;
  process (clk) begin
    if rising_edge(clk) then
      if room = '1' then w_v <= s_valid; w_re <= s_re; w_im <= s_im; end if;
      if take = '1' then ph <= ph + unsigned(fcw); busy <= '1'; end if;
      if mx_v = '1' then hr <= mx_re; hi <= mx_im; have <= '1'; end if;
      if st = IDLE and have = '1' then have <= '0'; busy <= '0'; end if;
      if rst = '1' then ph <= (others => '0'); busy <= '0'; have <= '0'; w_v <= '0'; end if;
    end if;
  end process;
  mix : entity work.cordic_rot generic map (16, 1) port map (clk, take, w_re, w_im, ph(31 downto 16), "0", mx_v, mx_re, mx_im, open);

  -------------------------------- filter
  lane : for l in 0 to LANES - 1 generate
    constant T : rom_t := tab(l);
  begin
    process (clk) begin if rising_edge(clk) then h(l) <= T(ra); xr(l) <= dr(l * STEPS + s); xi(l) <= di(l * STEPS + s); pr(l) <= xr(l) * h(l); pi(l) <= xi(l) * h(l); end if; end process;
  end generate;
  go <= '1' when st = MAC and cnt < STEPS else '0';
  process (clk) variable ur, ui : signed(33 downto 0); begin
    if rising_edge(clk) then
      go1 <= go; go2 <= go1; go3 <= go2; ur := (others => '0'); ui := (others => '0');
      for l in 0 to LANES - 1 loop ur := ur + pr(l); ui := ui + pi(l); end loop; sr <= ur; si <= ui;
      if st = CHECK then ar <= to_signed(1024, 34); ai <= to_signed(1024, 34); elsif go3 = '1' then ar <= ar + sr; ai <= ai + si; end if;
    end if;
  end process;

  -------------------------------- order of work, level, timing
  g <= signed('0' & std_logic_vector(gacc(28 downto 12))); rate <= to_signed(2 ** 24 - 1, 25) when tint = 2 ** 24 else resize(tint, 25);
  process (clk) variable t : signed(35 downto 0); variable e : signed(25 downto 0); variable q : signed(24 downto 0); variable a : signed(30 downto 0); variable i : signed(27 downto 0); begin
    if rising_edge(clk) then
      m_valid <= '0';
      case st is
        when IDLE => if have = '1' then dr <= hr & dr(0 to TAPS - 2); di <= hi & di(0 to TAPS - 2); nxt <= nxt - 2 ** 24; st <= CHECK; end if;
        when CHECK => ra <= to_integer(unsigned(nxt(23 downto 19))) * STEPS; s <= 0; cnt <= 0; if nxt < 0 then st <= MAC; else st <= IDLE; end if;
        when MAC => if cnt = STEPS + 3 then st <= F1; else cnt <= cnt + 1; end if; if s < STEPS - 1 then s <= s + 1; ra <= ra + 1; end if;
        when F1 => rr <= clamp(shift_right(ar, 11), 18); ri <= clamp(shift_right(ai, 11), 18); st <= F2;
        when F2 => gr <= rr * g; gi <= ri * g; st <= F3;
        when F3 => t := gr + 16384; yr <= clamp(shift_right(t, 15), 12); t := gi + 16384; yi <= clamp(shift_right(t, 15), 12);
                   nxt <= resize(nxt + 2 ** 24 + shift_right(tint, 12) - corr, 27); corr <= (others => '0'); st <= F4;
        when F4 => mid <= not mid; if mid = '1' then ymr <= yr; ymi <= yi; st <= CHECK; else dfr <= resize(yr, 13) - y1r; dfi <= resize(yi, 13) - y1i; m_re <= yr; m_im <= yi; m_valid <= '1'; st <= F5; end if;
        when F5 => e1 <= dfr * ymr; e2 <= dfi * ymi; p1 <= yr * yr; p2 <= yi * yi; y1r <= yr; y1i <= yi; st <= F6;
        when F6 => e := resize(e1, 26) + e2; dp <= resize(p1, 25) + p2; e1 <= resize(clamp(e, 21), 25); st <= F7;
        when F7 => corr <= shift_right(e1(20 downto 0), 2); i := resize(tint, 28) - e1; if i > 2 ** 24 then i := to_signed(2 ** 24, 28); elsif i < -2 ** 24 then i := to_signed(-2 ** 24, 28); end if; tint <= i(25 downto 0);
                   q := dp; if q > 2 ** 20 then q := to_signed(2 ** 20, 25); end if; q := to_signed(2 ** 18, 25) - q; er <= resize(shift_right(q, 4), 18); st <= F8;
        when F8 => upd <= g * er; st <= F9;
        when F9 => a := signed("00" & std_logic_vector(gacc)) + resize(shift_right(upd, 12), 31); if a > 2 ** 29 - 1 then a := to_signed(2 ** 29 - 1, 31); elsif a < 2 ** 17 then a := to_signed(2 ** 17, 31); end if; gacc <= unsigned(a(28 downto 0)); st <= CHECK;
      end case;
      if rst = '1' then st <= IDLE; nxt <= (others => '0'); tint <= (others => '0'); corr <= (others => '0'); mid <= '1'; gacc <= to_unsigned(2 ** 27, 29); y1r <= (others => '0'); y1i <= (others => '0'); ymr <= (others => '0'); ymi <= (others => '0'); dr <= (others => (others => '0')); di <= (others => (others => '0')); end if;
    end if;
  end process;
end architecture;
