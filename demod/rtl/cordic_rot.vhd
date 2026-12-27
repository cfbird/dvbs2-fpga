-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Turns a vector by ang / 65536 of a turn, one per clock, 15 clocks later.  Lengthens it by 1.16443.  No multipliers, no memory.  Exact model: rot() in model.cpp.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all;
entity cordic_rot is
  generic (W : positive := 16; TAG : positive := 1);              -- input width; TAG: width of something that travels along
  port (
    clk     : in  std_logic;
    s_valid : in  std_logic;
    s_re, s_im : in signed(W - 1 downto 0);
    s_ang   : in  unsigned(15 downto 0);
    s_tag   : in  std_logic_vector(TAG - 1 downto 0);
    m_valid : out std_logic := '0';
    m_re, m_im : out signed(W downto 0);
    m_tag   : out std_logic_vector(TAG - 1 downto 0));
end entity;
architecture rtl of cordic_rot is
  constant N : positive := 13;
  subtype v_t is signed(W + 2 downto 0); type vs_t is array (0 to N) of v_t; signal x, y : vs_t;
  type zs_t is array (0 to N) of signed(16 downto 0); signal z : zs_t;      -- 2**18 = one turn; at most an eighth of a turn is left
  type ts_t is array (0 to N) of std_logic_vector(TAG - 1 downto 0); signal t : ts_t;
  signal v : std_logic_vector(0 to N) := (others => '0');
  attribute altera_attribute : string; attribute altera_attribute of t : signal is "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF";      -- Quartus: not into memory, too slow
begin
  process (clk)
    variable a, b : signed(W downto 0); variable q : unsigned(15 downto 0); variable r : signed(W + 2 downto 0);
  begin
    if rising_edge(clk) then
      -- whole quarter turns first
      q := s_ang + 8192; a := resize(s_re, W + 1); b := resize(s_im, W + 1);
      case q(15 downto 14) is
        when "00"   => x(0) <= resize(a, W + 3) sll 2; y(0) <= resize(b, W + 3) sll 2;
        when "01"   => x(0) <= resize(-b, W + 3) sll 2; y(0) <= resize(a, W + 3) sll 2;
        when "10"   => x(0) <= resize(-a, W + 3) sll 2; y(0) <= resize(-b, W + 3) sll 2;
        when others => x(0) <= resize(b, W + 3) sll 2; y(0) <= resize(-a, W + 3) sll 2;
      end case;
      z(0) <= signed(resize(q(13 downto 0), 17) sll 2) - 32768;
      t(0) <= s_tag; v(0) <= s_valid;
      for i in 1 to N loop
        if z(i - 1) >= 0 then x(i) <= x(i - 1) - shift_right(y(i - 1), i); y(i) <= y(i - 1) + shift_right(x(i - 1), i); z(i) <= z(i - 1) - ATAN(i);
        else x(i) <= x(i - 1) + shift_right(y(i - 1), i); y(i) <= y(i - 1) - shift_right(x(i - 1), i); z(i) <= z(i - 1) + ATAN(i); end if;
        t(i) <= t(i - 1); v(i) <= v(i - 1);
      end loop;
      r := x(N) + 2; m_re <= r(W + 2 downto 2); r := y(N) + 2; m_im <= r(W + 2 downto 2); m_tag <= t(N); m_valid <= v(N);
    end if;
  end process;
end architecture;
