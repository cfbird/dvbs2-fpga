-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Stand-ins for dvb_rx and dvb_demod, driven by tb_axis_protocol.vhd
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package axis_stub_pkg is
  signal rx_ready, sf_ready : std_logic := '0';
  signal rx_v, rx_last, rx_first, rx_lost, rx_frame, rx_missed : std_logic := '0';
  signal rx_data : std_logic_vector(7 downto 0) := (others => '0');
  signal sf_v, sf_last, sf_first, sf_lost, sf_frame, sf_missed : std_logic := '0';
  signal sf_llr : signed(5 downto 0) := (others => '0');
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.axis_stub_pkg.all;

entity dvb_rx is
  generic (LANES : positive := 5; P : positive := 18; FIFO_AB : positive := 15; APSK : boolean := true; PILOTS_ONLY : boolean := false);
  port (
    clk, rst : in std_logic;
    max_iter : in unsigned(5 downto 0);
    s_valid : in std_logic; s_ready : out std_logic;
    s_re, s_im : in signed(15 downto 0);
    m_valid : out std_logic; m_ready : in std_logic; m_last : out std_logic;
    m_data : out std_logic_vector(7 downto 0);
    m_ok, m_hdr_ok : out std_logic;
    m_fixed : out unsigned(3 downto 0);
    m_iter, m_code : out unsigned(5 downto 0);
    locked, frame, missed, lost : out std_logic;
    pls : out std_logic_vector(7 downto 0);
    fcw : out signed(31 downto 0);
    rate : out signed(24 downto 0);
    like : out unsigned(35 downto 0);
    power : out unsigned(23 downto 0);
    scale : out unsigned(15 downto 0));
end entity;
architecture stub of dvb_rx is
begin
  rx_ready <= m_ready;
  s_ready <= '1'; m_valid <= rx_v; m_last <= rx_last; m_data <= rx_data;
  m_ok <= '1'; m_hdr_ok <= '1'; m_fixed <= (others => '0');
  m_iter <= (others => '0'); m_code <= (others => '0');
  locked <= '1'; frame <= rx_frame; missed <= rx_missed; lost <= rx_lost;
  pls <= (others => '0'); fcw <= (others => '0'); rate <= (others => '0');
  like <= (others => '0'); power <= (others => '0'); scale <= (others => '0');
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.axis_stub_pkg.all;

entity dvb_demod is
  generic (LANES : positive := 5; PILOTS_ONLY : boolean := false);
  port (
    clk, rst : in std_logic;
    s_valid : in std_logic; s_ready : out std_logic;
    s_re, s_im : in signed(15 downto 0);
    m_valid : out std_logic; m_ready : in std_logic;
    m_llr : out signed(5 downto 0); m_first, m_last : out std_logic;
    m_code : out unsigned(5 downto 0); m_bps : out unsigned(2 downto 0);
    lost, locked, frame, missed : out std_logic;
    pls : out std_logic_vector(7 downto 0);
    fcw : out signed(31 downto 0); rate : out signed(24 downto 0);
    like : out unsigned(35 downto 0); power : out unsigned(23 downto 0);
    scale : out unsigned(15 downto 0));
end entity;
architecture stub of dvb_demod is
begin
  sf_ready <= m_ready;
  s_ready <= '1'; m_valid <= sf_v; m_llr <= sf_llr;
  m_first <= sf_first; m_last <= sf_last; m_code <= (others => '0'); m_bps <= (others => '0');
  lost <= sf_lost; locked <= '1'; frame <= sf_frame; missed <= sf_missed;
  pls <= (others => '0'); fcw <= (others => '0'); rate <= (others => '0');
  like <= (others => '0'); power <= (others => '0'); scale <= (others => '0');
end architecture;
