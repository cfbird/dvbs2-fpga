-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Decodes a frame header of DVB-S2 / S2X: 90 symbols from the symbol memory -> PLS code, frequency step, sums for phase and frequency.  Exact model: header() in model.cpp.
-- Every one of the 256 headers is compared with what came in, with the start-of-frame word and the PLS code as one piece, so the phase need not be known:
-- after taking off the frequency, the PLS part goes through 4 Hadamard transforms of 32 (pairs added or subtracted; as DVB-S2, or turned by 90 degrees and covered with 0x90AC2DDD as DVB-S2X), and |start-of-frame sum +- output| is the likeness.
-- search = 1: 18 frequency steps, +-0.0255 turns per symbol, about 5000 clocks; search = 0: frequency known to about 0.002, 400 clocks.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all;
entity dvb_header is
  port (
    clk, rst  : in  std_logic;
    start     : in  std_logic;
    search    : in  std_logic;
    first     : in  unsigned(10 downto 0);                        -- place of the first header symbol
    busy      : out std_logic;
    rd_en     : out std_logic;                                    -- wants the memory; answer one clock after rd_addr
    rd_addr   : out unsigned(10 downto 0);
    rd_re, rd_im : in signed(8 downto 0);
    done      : out std_logic;                                    -- one clock; the values stay until the next start
    pls       : out std_logic_vector(7 downto 0);
    step      : out unsigned(4 downto 0);                         -- frequency step 0..17: (2 * step - 17) * 1573 / 2**20 turns per symbol
    like      : out unsigned(35 downto 0);                        -- |sum|^2, 21.69 * 90 * sum |symbol|^2 at no noise
    power     : out unsigned(23 downto 0);                        -- sum |symbol|^2
    s1_re, s1_im, s3_re, s3_im : out signed(17 downto 0);         -- first and last 30 symbols, data taken off
    z_re, z_im : out signed(18 downto 0));                        -- all 90
end entity;
architecture rtl of dvb_header is
  constant SOF : std_logic_vector(0 to 25) := "01100011010010111010000010";
  constant SOF32 : std_logic_vector(0 to 31) := SOF & "000000";
  constant SCR : std_logic_vector(0 to 63) := x"719D83C953422DFA";
  constant COV_MASK : std_logic_vector(0 to 31) := x"90AC2DDD";
  type state_t is (IDLE, LOAD, TURN, NEXT_STEP, SUMS, FINISH); signal st : state_t := IDLE;
  signal k : natural range 0 to 127; signal n : natural range 0 to 255; signal bin : natural range 0 to 18; signal srch, pass2 : std_logic;
  signal f, bf : signed(15 downto 0); signal q, q0, bq : signed(22 downto 0);
  signal ra : unsigned(10 downto 0); signal rv0, rv1 : std_logic; signal t0, t1, tg : std_logic_vector(6 downto 0); signal ang : unsigned(15 downto 0); signal a0 : unsigned(15 downto 0);
  signal ir, ii : signed(10 downto 0); signal vv : std_logic; signal vr, vi : signed(11 downto 0);
  type mem_t is array (0 to 31) of std_logic_vector(23 downto 0); signal even, odd : mem_t; signal qe, qo : std_logic_vector(23 downto 0);
  signal zr, zi : signed(17 downto 0); signal pw : unsigned(23 downto 0); signal sq, sqr, sqi : unsigned(17 downto 0); signal sqv, sqw, clr, sv, sb : std_logic; signal sx, sy : signed(11 downto 0);
  -- transforms: single-path stages with 16, 8, 4, 2, 1 places of delay
  subtype w_t is signed(17 downto 0); type ws_t is array (natural range <>) of w_t; signal hr, hi : ws_t(0 to 5);
  signal d16r, d16i : ws_t(0 to 15); signal d8r, d8i : ws_t(0 to 7); signal d4r, d4i : ws_t(0 to 3); signal d2r, d2i : ws_t(0 to 1); signal d1r, d1i : ws_t(0 to 0);
  type ns_t is array (0 to 9) of natural range 0 to 255; signal nn : ns_t; signal nv : std_logic_vector(0 to 9);
  signal g0, g1, sa, sc, s2, seen : std_logic := '0';
  signal pr, pi, mr, mi : signed(17 downto 0); signal prr, pii, mrr, mii : signed(35 downto 0); signal mp, mm, cand, best : unsigned(35 downto 0); signal cs : std_logic; signal o8, o9 : natural range 0 to 255;
  signal bpls : std_logic_vector(7 downto 0); signal bbin : natural range 0 to 17; signal hbit : std_logic; signal hk : natural range 0 to 127; signal hv : std_logic; signal xr, xi : signed(11 downto 0);
  signal ar, ai, br, bi, cr, ci : signed(17 downto 0);
  function clamp18(v : signed(18 downto 0)) return signed is begin if v(18) = v(17) then return v(17 downto 0); elsif v(18) = '1' then return to_signed(-131072, 18); else return to_signed(131071, 18); end if; end;
  function neg(v : signed; s : std_logic) return signed is begin if s = '1' then return -v; else return v; end if; end;
  procedure stage(signal clk_n : in natural; constant D : in natural; signal i_r, i_i : in w_t; signal o_r, o_i : out w_t; signal lr, li : inout ws_t) is
    variable a, b : w_t; begin
      a := lr(D - 1); b := li(D - 1); for j in D - 1 downto 1 loop lr(j) <= lr(j - 1); li(j) <= li(j - 1); end loop;
      if (clk_n / D) mod 2 = 0 then lr(0) <= i_r; li(0) <= i_i; o_r <= a; o_i <= b; else o_r <= a + i_r; o_i <= b + i_i; lr(0) <= a - i_r; li(0) <= b - i_i; end if; end;
begin
  busy <= '0' when st = IDLE else '1'; rd_addr <= ra; rd_en <= rv0;
  pls <= bpls; step <= to_unsigned(bbin, 5); like <= best; power <= pw; s1_re <= ar; s1_im <= ai; s3_re <= cr; s3_im <= ci;
  ------------------------------------------------------------ order of work
  process (clk) variable nq : signed(23 downto 0); begin
    if rising_edge(clk) then
      done <= '0'; clr <= '0'; rv0 <= '0'; nv(0) <= '0';
      case st is
        when IDLE =>
          k <= 0; n <= 0; bin <= 0; pass2 <= '0'; srch <= search;
          if search = '1' then f <= to_signed(-26741, 16); q <= to_signed(1189974, 23); q0 <= to_signed(1189974, 23); else f <= (others => '0'); q <= (others => '0'); q0 <= (others => '0'); end if;
          if start = '1' then st <= LOAD; clr <= '1'; end if;
        when LOAD | SUMS =>                                       -- 90 symbols, then wait for the rotator
          if k < 90 then ra <= first + k; rv0 <= '1'; t0 <= std_logic_vector(to_unsigned(k, 7)); nq := -resize(q, 24); a0 <= unsigned(nq(19 downto 4)); q <= q + f; end if;
          if k = 113 then k <= 0; if st = LOAD then st <= TURN; else st <= FINISH; end if; else k <= k + 1; end if;
        when TURN =>                                              -- 4 transforms, then 31 more clocks to push the last out, and the rest of the pipeline
          nn(0) <= n; if n < 159 then nv(0) <= '1'; end if;
          if n = 175 then n <= 0; st <= NEXT_STEP; else n <= n + 1; end if;
        when NEXT_STEP =>
          if srch = '1' and bin < 17 then bin <= bin + 1; f <= f + 3146; q <= q0 - 139997; q0 <= q0 - 139997; st <= LOAD; else f <= bf; q <= bq; pass2 <= '1'; st <= SUMS; end if; clr <= '1';
        when FINISH => done <= '1'; st <= IDLE;
      end case;
      if rst = '1' then st <= IDLE; end if;
    end if;
  end process;
  ------------------------------------------------------------ frequency off, pi/2-BPSK to BPSK
  process (clk) begin
    if rising_edge(clk) then rv1 <= rv0; t1 <= t0; ang <= a0; end if;
  end process;
  ir <= resize(rd_re, 11) sll 2; ii <= resize(rd_im, 11) sll 2;
  turn_it : entity work.cordic_rot generic map (11, 7) port map (clk, rv1, ir, ii, ang, t1, vv, vr, vi, tg);
  process (clk) variable x, y : signed(11 downto 0); variable kk : natural range 0 to 127; variable m : unsigned(4 downto 0); variable j : unsigned(6 downto 0); begin
    if rising_edge(clk) then
      sqw <= rv1; sqv <= sqw; sqr <= unsigned(rd_re * rd_re); sqi <= unsigned(rd_im * rd_im); sq <= sqr + sqi;
      if clr = '1' then pw <= (others => '0'); elsif sqv = '1' then pw <= pw + sq; end if;
      kk := to_integer(unsigned(tg)); if tg(0) = '1' then x := vi; y := -vr; else x := vr; y := vi; end if;
      -- first pass: sum of the start-of-frame word, the rest into two memories
      if clr = '1' then zr <= (others => '0'); zi <= (others => '0');
      elsif sv = '1' then if sb = '1' then zr <= zr - sx; zi <= zi - sy; else zr <= zr + sx; zi <= zi + sy; end if; end if;
      sv <= '0'; if vv = '1' and kk < 26 then sv <= '1'; end if; sb <= SOF32(to_integer(unsigned(tg(4 downto 0)))); sx <= x; sy <= y;
      j := unsigned(tg) - 26;
      if vv = '1' and kk >= 26 then if tg(0) = '0' then even(to_integer(j(5 downto 1))) <= std_logic_vector(x) & std_logic_vector(y); else odd(to_integer(j(5 downto 1))) <= std_logic_vector(x) & std_logic_vector(y); end if; end if;
      -- second pass: with the header now known, sums over the thirds
      hv <= vv and pass2; hk <= kk; m := j(5 downto 1);
      if kk < 26 then hbit <= SOF32(to_integer(unsigned(tg(4 downto 0)))); xr <= x; xi <= y;
      else
        hbit <= (bpls(6) and m(0)) xor (bpls(5) and m(1)) xor (bpls(4) and m(2)) xor (bpls(3) and m(3)) xor (bpls(2) and m(4)) xor bpls(1) xor (bpls(7) and COV_MASK(to_integer(m))) xor (bpls(0) and j(0)) xor SCR(to_integer(j(5 downto 0)));
        if bpls(7) = '1' then xr <= y; xi <= -x; else xr <= x; xi <= y; end if;
      end if;
      if clr = '1' then ar <= (others => '0'); ai <= (others => '0'); br <= (others => '0'); bi <= (others => '0'); cr <= (others => '0'); ci <= (others => '0');
      elsif hv = '1' then
        if hk < 30 then ar <= ar + neg(resize(xr, 18), hbit); ai <= ai + neg(resize(xi, 18), hbit); elsif hk < 60 then br <= br + neg(resize(xr, 18), hbit); bi <= bi + neg(resize(xi, 18), hbit); else cr <= cr + neg(resize(xr, 18), hbit); ci <= ci + neg(resize(xi, 18), hbit); end if;
      end if;
      z_re <= resize(ar, 19) + br + cr; z_im <= resize(ai, 19) + bi + ci;
    end if;
  end process;
  ------------------------------------------------------------ transforms
  process (clk)
    variable a, b : signed(17 downto 0); variable m : unsigned(4 downto 0); variable u : unsigned(7 downto 0);
  begin
    if rising_edge(clk) then
      nn(1 to 9) <= nn(0 to 8); nv(1 to 9) <= nv(0 to 8);
      u := to_unsigned(nn(0), 8); m := u(4 downto 0); qe <= even(to_integer(m)); qo <= odd(to_integer(m));
      sa <= SCR(2 * to_integer(m)) xor (u(5) and COV_MASK(to_integer(m))); sc <= SCR(2 * to_integer(m) + 1) xor u(6) xor (u(5) and COV_MASK(to_integer(m))); s2 <= u(5);
      a := neg(resize(signed(qe(23 downto 12)), 18), sa) + neg(resize(signed(qo(23 downto 12)), 18), sc); b := neg(resize(signed(qe(11 downto 0)), 18), sa) + neg(resize(signed(qo(11 downto 0)), 18), sc);
      if s2 = '1' then hr(0) <= b; hi(0) <= -a; else hr(0) <= a; hi(0) <= b; end if;      -- belongs to nn(2)
      -- stage i sees input number nn(2 + i) - (delays before it)
      stage(nn(2), 16, hr(0), hi(0), hr(1), hi(1), d16r, d16i);
      stage(nn(3), 8, hr(1), hi(1), hr(2), hi(2), d8r, d8i);      -- 16 later: 16 is a multiple of 2 * 8, so the count needs no correction
      stage(nn(4), 4, hr(2), hi(2), hr(3), hi(3), d4r, d4i);
      stage(nn(5), 2, hr(3), hi(3), hr(4), hi(4), d2r, d2i);
      stage(nn(6), 1, hr(4), hi(4), hr(5), hi(5), d1r, d1i);      -- hr(5) belongs to nn(7) and is output number nn(7) - 31
      pr <= clamp18(resize(zr, 19) + hr(5)); pi <= clamp18(resize(zi, 19) + hi(5)); mr <= clamp18(resize(zr, 19) - hr(5)); mi <= clamp18(resize(zi, 19) - hi(5));
      prr <= pr * pr; pii <= pi * pi; mrr <= mr * mr; mii <= mi * mi;
      mp <= unsigned(prr) + unsigned(pii); mm <= unsigned(mrr) + unsigned(mii);
    end if;
  end process;
  process (clk) variable o : unsigned(7 downto 0); begin
    if rising_edge(clk) then
      -- nn(7): hr(5), nn(8): pr, nn(9): prr, one more: mp, one more: cand
      o8 <= nn(9); g0 <= nv(9); o9 <= o8; g1 <= g0;
      if mp >= mm then cand <= mp; cs <= '0'; else cand <= mm; cs <= '1'; end if;
      if st = IDLE and start = '1' then best <= (others => '0'); bpls <= (others => '0'); bbin <= 0; bf <= f; bq <= q; seen <= '0';
      elsif g1 = '1' and o9 >= 31 and (cand > best or seen = '0') then
        o := to_unsigned(o9 - 31, 8); best <= cand; seen <= '1'; if bin < 18 then bbin <= bin; else bbin <= 0; end if; bf <= f; bq <= q0; bpls <= o(5) & o(0) & o(1) & o(2) & o(3) & o(4) & cs & o(6);
      end if;
    end if;
  end process;
end architecture;
