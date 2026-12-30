-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- DVB-S2 / S2X receiver, QPSK and 8PSK (16APSK and 32APSK too with APSK = true), with and without pilots: samples from the radio (about 2 per symbol, signal in the middle) in, baseband frames out.
-- Every frame may have another mode.  Clocks per symbol needed with LANES = 5: 16 if all frames have pilots (24 with the 50 taps for roll-offs below 0.15), otherwise 41; the decoder uses whatever time the frames leave it (at most MAX_ITER iterations).
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_rx is
  generic (LANES : positive := 5; P : positive := 18; FIFO_AB : positive := 13; APSK : boolean := false; PILOTS_ONLY : boolean := false);
  port (
    clk, rst  : in  std_logic;
    max_iter  : in  unsigned(5 downto 0);
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_re, s_im : in signed(15 downto 0);
    -- baseband frames: 10 bytes BBHEADER, then the data field; flags as in fec_dec
    m_valid   : out std_logic;
    m_ready   : in  std_logic;
    m_last    : out std_logic;
    m_data    : out std_logic_vector(7 downto 0);
    m_ok, m_hdr_ok : out std_logic;
    m_fixed   : out unsigned(3 downto 0);
    m_iter    : out unsigned(5 downto 0);
    m_code    : out unsigned(5 downto 0);
    -- how it is going
    locked    : out std_logic;
    frame, missed : out std_logic;                                -- one clock per header; header was not where it should be
    lost      : out std_logic;                                    -- one clock: m_ready was low for too long (or max_iter too high for the clock); frames thrown away, the one coming out is cut off without m_last
    pls       : out std_logic_vector(7 downto 0);
    fcw       : out signed(31 downto 0);                          -- carrier: minus fcw / 2**31 turns per symbol
    rate      : out signed(24 downto 0);                          -- symbol clock
    like      : out unsigned(35 downto 0); power : out unsigned(23 downto 0);
    scale     : out unsigned(15 downto 0));                       -- grows with the signal-to-noise ratio
end entity;
architecture rtl of dvb_rx is
  signal f : signed(31 downto 0); signal yv, dv, dr, df, fv, fr, hurry, l, brst, f_leak : std_logic := '0'; signal hold : unsigned(5 downto 0) := (others => '0'); signal yr, yi : signed(11 downto 0); signal dq, fq : signed(5 downto 0); signal dc, fc : unsigned(5 downto 0); signal db, fb : unsigned(2 downto 0);
begin
  fcw <= f; lost <= l;
  process (clk) begin if rising_edge(clk) then if rst = '1' or l = '1' then hold <= (others => '1'); brst <= '1'; elsif hold /= 0 then hold <= hold - 1; else brst <= '0'; end if; end if; end process;      -- long enough for every pipeline to run empty
  front : entity work.dvb_front generic map (LANES) port map (clk, rst, f, s_valid, s_ready, s_re, s_im, yv, yr, yi, rate, f_leak);
  symbols : entity work.dvb_symbols generic map (APSK => APSK, PILOTS_ONLY => PILOTS_ONLY) port map (clk, rst, yv, yr, yi, f, dv, dr, dq, df, open, dc, db, l, locked, frame, missed, open, pls, like, power, scale, f_leak);
  fifo : entity work.dvb_fifo generic map (FIFO_AB, APSK) port map (clk, brst, dv, dr, dq, df, dc, db, fv, fr, fq, fc, fb, hurry);
  fec : entity work.fec_dec generic map (P, APSK) port map (clk, brst, fc, max_iter, fv, fr, fq, m_valid, m_ready, m_last, m_data, m_ok, m_hdr_ok, m_fixed, m_iter, m_code, fb, hurry);
end architecture;
