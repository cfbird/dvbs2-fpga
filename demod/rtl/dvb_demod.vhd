-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- DVB-S2 / S2X demodulator without decoder: samples in, soft bits out.  See dvb_rx.vhd.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_demod is
  generic (LANES : positive := 5; PILOTS_ONLY : boolean := false);
  port (
    clk, rst  : in  std_logic;
    s_valid   : in  std_logic; s_ready : out std_logic; s_re, s_im : in signed(15 downto 0);
    m_valid   : out std_logic; m_ready : in std_logic; m_llr : out signed(5 downto 0); m_first, m_last : out std_logic; m_code : out unsigned(5 downto 0); m_bps : out unsigned(2 downto 0);
    lost, locked, frame, missed : out std_logic; pls : out std_logic_vector(7 downto 0); fcw : out signed(31 downto 0); rate : out signed(24 downto 0); like : out unsigned(35 downto 0); power : out unsigned(23 downto 0); scale : out unsigned(15 downto 0));
end entity;
architecture rtl of dvb_demod is
  signal f : signed(31 downto 0); signal yv, f_leak : std_logic := '0'; signal yr, yi : signed(11 downto 0);
begin
  fcw <= f;
  front : entity work.dvb_front generic map (LANES) port map (clk, rst, f, s_valid, s_ready, s_re, s_im, yv, yr, yi, rate, f_leak);
  symbols : entity work.dvb_symbols generic map (PILOTS_ONLY => PILOTS_ONLY) port map (clk, rst, yv, yr, yi, f, m_valid, m_ready, m_llr, m_first, m_last, m_code, m_bps, lost, locked, frame, missed, open, pls, like, power, scale, f_leak);
end architecture;
