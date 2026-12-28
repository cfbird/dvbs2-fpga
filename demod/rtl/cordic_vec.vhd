-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Angle of a vector of any length, 65536 = one turn; one step per clock, 21 to 46 clocks.  Exact model: angle() in model.cpp.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all;
entity cordic_vec is
  generic (W : positive := 42);
  port (clk, rst, start : in std_logic; re, im : in signed(W - 1 downto 0); done : out std_logic; ang : out unsigned(15 downto 0));
end entity;
architecture rtl of cordic_vec is
  type state_t is (IDLE, SIZE, FIT, FLIP, GO, ROUND); signal st : state_t := IDLE; signal a, b : signed(W - 1 downto 0); signal x, y : signed(19 downto 0); signal z : unsigned(17 downto 0); signal i : natural range 0 to 15; signal left, down : std_logic;
begin
  process (clk) variable r : unsigned(17 downto 0); begin
    if rising_edge(clk) then
      done <= '0';
      case st is
        when IDLE => a <= re; b <= im; if start = '1' then st <= SIZE; end if;
        when SIZE => a <= abs(a); b <= abs(b); left <= a(W - 1); down <= a(W - 1) xor b(W - 1); st <= FIT;
        when FIT =>                                               -- larger part between 2**16 and 2**17
          if a(W - 1 downto 17) /= 0 or b(W - 1 downto 17) /= 0 then a <= signed(shift_right(unsigned(a), 1)); b <= signed(shift_right(unsigned(b), 1));      -- unsigned: abs(-2**(W-1)) is 2**(W-1) only then
          elsif a = 0 and b = 0 then ang <= (others => '0'); done <= '1'; st <= IDLE;
          elsif a(16) = '0' and b(16) = '0' then a <= shift_left(a, 1); b <= shift_left(b, 1);
          else st <= FLIP; end if;
        when FLIP => x <= resize(a, 20); if down = '1' then y <= -resize(b, 20); else y <= resize(b, 20); end if; z <= left & to_unsigned(0, 17); i <= 0; st <= GO;
        when GO =>
          if y >= 0 then x <= x + shift_right(y, i); y <= y - shift_right(x, i); z <= z + ATAN(i); else x <= x - shift_right(y, i); y <= y + shift_right(x, i); z <= z - ATAN(i); end if;
          if i = 15 then st <= ROUND; else i <= i + 1; end if;
        when ROUND => r := z + 2; ang <= r(17 downto 2); done <= '1'; st <= IDLE;
      end case;
      if rst = '1' then st <= IDLE; end if;
    end if;
  end process;
end architecture;
