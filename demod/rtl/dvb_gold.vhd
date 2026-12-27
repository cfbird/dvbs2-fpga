-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Scrambling sequence of the physical layer (code number 0): 0..3 = quarter turns.  One further per clock with step = 1; clear starts it again.
library ieee; use ieee.std_logic_1164.all;
entity dvb_gold is port (clk, clear, step : in std_logic; q : out std_logic_vector(1 downto 0)); end entity;
architecture rtl of dvb_gold is
  constant X0 : std_logic_vector(17 downto 0) := (0 => '1', others => '0'); signal x : std_logic_vector(17 downto 0) := X0; signal y : std_logic_vector(17 downto 0) := (others => '1');
begin
  q(0) <= x(0) xor y(0);
  q(1) <= x(4) xor x(6) xor x(15) xor y(5) xor y(6) xor y(8) xor y(9) xor y(10) xor y(11) xor y(12) xor y(13) xor y(14) xor y(15);
  process (clk) begin
    if rising_edge(clk) then
      if clear = '1' then x <= X0; y <= (others => '1');
      elsif step = '1' then x <= (x(7) xor x(0)) & x(17 downto 1); y <= (y(10) xor y(7) xor y(5) xor y(0)) & y(17 downto 1); end if;
    end if;
  end process;
end architecture;
