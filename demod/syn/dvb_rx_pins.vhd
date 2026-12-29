-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- The receiver with few enough pins to try it on a chip alone: the status words come out byte by byte.  All inputs and outputs go through registers.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_rx_pins is
  generic (LANES : positive := 5; P : positive := 18; FIFO_AB : positive := 13; APSK : boolean := false);
  port (clk, rst, s_valid, m_ready : in std_logic; s_ready, m_valid, m_last, m_ok, m_hdr_ok, locked, frame, missed, lost : out std_logic; s_re, s_im : in signed(15 downto 0); m_data, st : out std_logic_vector(7 downto 0); sel : in unsigned(4 downto 0));
end entity;
architecture rtl of dvb_rx_pins is
  signal r1, sv1, mr1 : std_logic; signal sre, sim : signed(15 downto 0); signal d : std_logic_vector(7 downto 0); signal v, l, o, h, lk, fr, mi, lo, sr : std_logic; signal fx : unsigned(3 downto 0); signal it, co : unsigned(5 downto 0); signal pls : std_logic_vector(7 downto 0); signal fcw : signed(31 downto 0); signal rate : signed(24 downto 0); signal like : unsigned(35 downto 0); signal pw : unsigned(23 downto 0); signal sc : unsigned(15 downto 0); signal all_st : std_logic_vector(255 downto 0);
begin
  dut : entity work.dvb_rx generic map (LANES, P, FIFO_AB, APSK) port map (clk, r1, to_unsigned(50, 6), sv1, sr, sre, sim, v, mr1, l, d, o, h, fx, it, co, lk, fr, mi, lo, pls, fcw, rate, like, pw, sc);
  process (clk) begin if rising_edge(clk) then
    r1 <= rst; sv1 <= s_valid; mr1 <= m_ready; sre <= s_re; sim <= s_im; m_valid <= v; m_last <= l; m_data <= d; m_ok <= o; m_hdr_ok <= h; locked <= lk; frame <= fr; missed <= mi; lost <= lo; s_ready <= sr;
    all_st <= (others => '0'); all_st(3 downto 0) <= std_logic_vector(fx); all_st(13 downto 8) <= std_logic_vector(it); all_st(21 downto 16) <= std_logic_vector(co); all_st(31 downto 24) <= pls; all_st(63 downto 32) <= std_logic_vector(fcw); all_st(88 downto 64) <= std_logic_vector(rate); all_st(131 downto 96) <= std_logic_vector(like); all_st(159 downto 136) <= std_logic_vector(pw); all_st(175 downto 160) <= std_logic_vector(sc);
    st <= all_st(to_integer(sel) * 8 + 7 downto to_integer(sel) * 8);
  end if; end process;
end architecture;
