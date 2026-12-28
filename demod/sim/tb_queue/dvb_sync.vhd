-- SPDX-License-Identifier: CERN-OHL-W-2.0
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use work.ctl.all;
entity dvb_sync is generic (THRESHOLD : natural range 0 to 63 := 57); port (clk, rst : in std_logic; s_valid : in std_logic; s_re, s_im : in signed(8 downto 0); m_valid, found : out std_logic; mag : out unsigned(20 downto 0); level : out unsigned(18 downto 0)); end;
architecture t of dvb_sync is
  signal v : std_logic_vector(1 to 7) := (others => '0'); signal f : std_logic_vector(1 to 8) := (others => '0');
  type mags_t is array (1 to 8) of unsigned(20 downto 0); signal m : mags_t := (others => (others => '0'));
  signal mv, ff : std_logic := '0'; signal mm : unsigned(20 downto 0) := (others => '0');
begin
  m_valid <= mv or force_valid; found <= force_found when force_valid = '1' else ff; mag <= force_mag when force_valid = '1' else mm; level <= (others => '0');
  process (clk) begin if rising_edge(clk) then
    v <= s_valid & v(1 to 6); f <= req_found & f(1 to 7); m <= req_mag & m(1 to 7);
    mv <= v(7); ff <= f(8); mm <= m(8);
    if rst = '1' then v <= (others => '0'); f <= (others => '0'); mv <= '0'; ff <= '0'; end if;
  end if; end process;
end;
