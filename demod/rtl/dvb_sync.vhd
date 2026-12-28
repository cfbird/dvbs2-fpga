-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Looks for the frame header of DVB-S2 / S2X without knowing frequency or mode.  Exact model: struct Sync in model.cpp.
-- Products of neighbouring symbols (the frequency becomes a fixed angle) are compared with the 25 of the start-of-frame word and the 32 pairs of the PLS code that are the same for all modes but for one common sign.
-- found = 1 with m_valid: the symbol before was the last of what looks like a header.  At least 5 clocks per symbol.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_sync is
  generic (THRESHOLD : natural range 0 to 63 := 57);                            -- of 57 possible at no noise: threshold * 256 / 90
  port (
    clk, rst  : in  std_logic;
    s_valid   : in  std_logic;
    s_re, s_im : in signed(8 downto 0);
    m_valid   : out std_logic;
    found     : out std_logic;
    mag       : out unsigned(20 downto 0);
    level     : out unsigned(18 downto 0));                       -- sum of |symbol|^2 / 32 over the last 90
end entity;
architecture rtl of dvb_sync is
  constant SOF : std_logic_vector(0 to 25) := "01100011010010111010000010";
  constant SCR : std_logic_vector(0 to 63) := x"719D83C953422DFA";
  type z_t is record re, im : signed(18 downto 0); end record; constant Z0 : z_t := ((others => '0'), (others => '0'));
  type chain_t is array (natural range <>) of z_t;
  signal a : chain_t(1 to 25); signal b : chain_t(1 to 63);       -- transposed filters: last one is the sum
  type late_t is array (0 to 63) of std_logic_vector(37 downto 0); signal late : late_t := (others => (others => '0')); signal lp : unsigned(5 downto 0) := (others => '0'); signal aq : z_t;
  type pw_t is array (0 to 127) of std_logic_vector(12 downto 0); signal pw : pw_t := (others => (others => '0')); signal pp : unsigned(6 downto 0) := (others => '0'); signal po : unsigned(12 downto 0); signal full : std_logic := '0';      -- full: all 90 values are from after rst; before that the memory may hold old ones, which must not count
  signal lr, li : signed(8 downto 0); signal m1, m2, m3, m4, q1, q2 : signed(17 downto 0); signal dr, di : signed(13 downto 0); signal p : unsigned(12 downto 0); signal ps : unsigned(18 downto 0);
  signal sr, si, tr, ti : signed(19 downto 0); signal mp, mm : unsigned(20 downto 0); signal thr : unsigned(24 downto 0); signal v : std_logic_vector(1 to 7); signal ph, pl, mh, ml : unsigned(20 downto 0); signal lv : unsigned(18 downto 0);
  function size(h, l : unsigned(20 downto 0)) return unsigned is      -- length of a vector from its longer and shorter part, 3 % too short at the worst
    variable r : unsigned(20 downto 0); begin r := h - shift_right(h + 7, 3) + shift_right(l, 1); if r > h then return r; else return h; end if; end;
  procedure order(signal x, y : in signed(19 downto 0); signal h, l : out unsigned(20 downto 0)) is variable a, b : unsigned(20 downto 0); begin
      a := resize(unsigned(abs(x)), 21); b := resize(unsigned(abs(y)), 21); if a > b then h <= a; l <= b; else h <= b; l <= a; end if; end;
begin
  process (clk)
    variable t : signed(18 downto 0);
    function part(d : signed; minus : std_logic) return signed is begin if minus = '1' then return -resize(d, 19); else return resize(d, 19); end if; end;
  begin
    if rising_edge(clk) then
      v <= s_valid & v(1 to 6);
      if s_valid = '1' then m1 <= s_re * lr; m2 <= s_im * li; m3 <= s_im * lr; m4 <= s_re * li; q1 <= s_re * s_re; q2 <= s_im * s_im; lr <= s_re; li <= s_im; end if;
      t := resize(m1, 19) + m2 + 16; dr <= t(18 downto 5); t := resize(m3, 19) - m4 + 16; di <= t(18 downto 5); t := resize(q1, 19) + q2 + 16; p <= unsigned(t(17 downto 5));      -- v(1)
      po <= unsigned(pw(to_integer(pp))); if full = '0' then po <= (others => '0'); end if;
      if v(2) = '1' then
        pw(to_integer(pp)) <= std_logic_vector(p);
        for k in 1 to 25 loop                                     -- k: place in the header (1 = second symbol)
          if k = 1 then a(1) <= (part(dr, SOF(1) xor SOF(0)), part(di, SOF(1) xor SOF(0)));
          elsif k mod 2 = 1 then a(k) <= (a(k - 1).re + part(dr, SOF(k) xor SOF(k - 1)), a(k - 1).im + part(di, SOF(k) xor SOF(k - 1)));
          else a(k) <= (a(k - 1).re + part(dr, not (SOF(k) xor SOF(k - 1))), a(k - 1).im + part(di, not (SOF(k) xor SOF(k - 1)))); end if;
        end loop;
        for k in 1 to 63 loop                                     -- pairs 0-1, 2-3, ..: only odd k add something
          if k = 1 then b(1) <= (part(dr, SCR(0) xor SCR(1)), part(di, SCR(0) xor SCR(1)));
          elsif k mod 2 = 1 then b(k) <= (b(k - 1).re + part(dr, SCR(k - 1) xor SCR(k)), b(k - 1).im + part(di, SCR(k - 1) xor SCR(k)));
          else b(k) <= b(k - 1); end if;
        end loop;
      end if;
      if v(2) = '1' then ps <= ps + p - po; if pp = 89 then pp <= (others => '0'); full <= '1'; else pp <= pp + 1; end if; end if;
      -- the SOF sum waits 64 symbols
      aq <= (signed(late(to_integer(lp))(37 downto 19)), signed(late(to_integer(lp))(18 downto 0)));
      if v(4) = '1' then late(to_integer(lp)) <= std_logic_vector(a(25).re) & std_logic_vector(a(25).im); lp <= lp + 1; end if;
      if v(4) = '1' then sr <= resize(aq.re, 20) + b(63).re; si <= resize(aq.im, 20) + b(63).im; tr <= resize(aq.re, 20) - b(63).re; ti <= resize(aq.im, 20) - b(63).im; thr <= resize(ps * to_unsigned(THRESHOLD, 6), 25); lv <= ps; end if;
      order(sr, si, ph, pl); order(tr, ti, mh, ml); mp <= size(ph, pl); mm <= size(mh, ml);      -- v(5), v(6)
      if v(7) = '1' then if mp > mm then mag <= mp; else mag <= mm; end if; end if;
      found <= '0'; if v(7) = '1' and (mp > shift_right(thr, 8) or mm > shift_right(thr, 8)) then found <= '1'; end if; m_valid <= v(7); level <= lv;
      if rst = '1' then
        v <= (others => '0'); lr <= (others => '0'); li <= (others => '0'); a <= (others => Z0); b <= (others => Z0); ps <= (others => '0'); pp <= (others => '0'); lp <= (others => '0'); full <= '0';
      end if;
    end if;
  end process;
end architecture;
