-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Baseband descrambling (1 + x**14 + x**15, started anew for every frame) and the check of the 10-byte baseband header (CRC-8).
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity bb_descr is
  port (
    clk, rst                 : in  std_logic;
    s_valid, s_last, m_ready : in  std_logic;
    s_data                   : in  std_logic_vector(7 downto 0);
    s_ready, m_valid, m_last : out std_logic;
    m_data                   : out std_logic_vector(7 downto 0);
    m_hdr_ok                 : out std_logic);                    -- from the tenth byte of a frame on
end entity;
architecture rtl of bb_descr is
  constant INIT : std_logic_vector(1 to 15) := "100101010000000";
  signal r : std_logic_vector(1 to 15) := INIT; signal crc : std_logic_vector(7 downto 0) := x"00"; signal n : natural range 0 to 10 := 0; signal v, ready : std_logic := '0';
begin
  ready <= m_ready or not v; s_ready <= ready; m_valid <= v;
  process (clk) variable p : std_logic_vector(1 to 15); variable d, c : std_logic_vector(7 downto 0); variable f : std_logic; begin
    if rising_edge(clk) then
      if ready = '1' then
        v <= s_valid;
        if s_valid = '1' then
          p := r; for i in 7 downto 0 loop f := p(14) xor p(15); d(i) := s_data(i) xor f; p := f & p(1 to 14); end loop;
          c := crc xor d; for i in 1 to 8 loop f := c(7); c := c(6 downto 0) & '0'; if f = '1' then c := c xor x"D5"; end if; end loop;
          m_data <= d; m_last <= s_last; r <= p;
          if n < 10 then n <= n + 1; crc <= c; end if;
          if n = 0 then m_hdr_ok <= '0'; elsif n = 9 and c = x"00" then m_hdr_ok <= '1'; end if;
          if s_last = '1' then r <= INIT; n <= 0; crc <= x"00"; end if;
        end if;
      end if;
      if rst = '1' then v <= '0'; r <= INIT; n <= 0; crc <= x"00"; end if;
    end if;
  end process;
end architecture;
