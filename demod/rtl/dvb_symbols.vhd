-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Everything between symbols and soft bits: dvb_track and dvb_soft with the symbol memory between them.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_types.all;
entity dvb_symbols is
  generic (APSK : boolean := true; PILOTS_ONLY : boolean := false);
  port (
    clk, rst  : in  std_logic;
    s_valid   : in  std_logic; s_re, s_im : in signed(11 downto 0);
    fcw       : out signed(31 downto 0);
    m_valid   : out std_logic; m_ready : in std_logic; m_llr : out signed(5 downto 0); m_first, m_last : out std_logic; m_code : out unsigned(5 downto 0); m_bps : out unsigned(2 downto 0);
    lost, locked, frame, missed, idle : out std_logic; pls : out std_logic_vector(7 downto 0); like : out unsigned(35 downto 0); power : out unsigned(23 downto 0); scale : out unsigned(15 downto 0); leak : out std_logic);
end entity;
architecture rtl of dvb_symbols is
  signal jv, mf, i1, i2, l, ovr, la, r2 : std_logic := '0'; signal hold : unsigned(5 downto 0) := (others => '0'); signal job : job_t; signal ma, wa : unsigned(10 downto 0); signal wv : std_logic; signal mq : cpx9_t;
begin
  la <= l or ovr; idle <= i1 and i2; lost <= la and not r2;
  -- after an overrun (or rst) the soft bit stage stays in reset until its rotator has run empty
  process (clk) begin if rising_edge(clk) then if rst = '1' or la = '1' then hold <= (others => '1'); r2 <= '1'; elsif hold /= 0 then hold <= hold - 1; else r2 <= '0'; end if; end if; end process;
  track : entity work.dvb_track generic map (APSK, PILOTS_ONLY) port map (clk, rst, s_valid, s_re, s_im, fcw, jv, job, ma, mf, mq, wv, wa, locked, pls, frame, missed, like, power, scale, ovr, i1, leak);
  soft : entity work.dvb_soft generic map (APSK) port map (clk, r2, jv, job, ma, mf, mq, wv, wa, m_valid, m_ready, m_llr, m_first, m_last, m_code, m_bps, l, i2);
end architecture;
