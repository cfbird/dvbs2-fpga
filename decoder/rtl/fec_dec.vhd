-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Soft bits of a frame in, descrambled baseband frame (BBHEADER + data field, K_bch bits) out: LDPC decoder, BCH decoder, descrambler.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity fec_dec is
  generic (P : positive := 18; APSK : boolean := true);
  port (
    clk, rst  : in  std_logic;
    code      : in  unsigned(5 downto 0);
    max_iter  : in  unsigned(5 downto 0);
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_llr     : in  signed(5 downto 0);
    m_valid   : out std_logic;
    m_ready   : in  std_logic;
    m_last    : out std_logic;
    m_data    : out std_logic_vector(7 downto 0);
    m_ok      : out std_logic;                                    -- BCH decoder satisfied; valid during the whole frame
    m_hdr_ok  : out std_logic;                                    -- CRC of the baseband header right; valid from the tenth byte on
    m_fixed   : out unsigned(3 downto 0);                         -- bits the BCH decoder corrected
    m_iter    : out unsigned(5 downto 0);                         -- LDPC iterations
    m_code    : out unsigned(5 downto 0);
    bps       : in  unsigned(2 downto 0) := to_unsigned(2, 3);    -- with code: bits per symbol (2..5)
    hurry     : in  std_logic := '0');                            -- no more LDPC iterations after this one
end entity;
architecture rtl of fec_dec is
  signal lv, lr, ll, bv, br, bl, bok, v, l : std_logic; signal ld, bd : std_logic_vector(7 downto 0); signal lc, bc, li, bi : unsigned(5 downto 0); signal bf : unsigned(3 downto 0);
begin
  ldpc : entity work.ldpc_dec generic map (P, APSK) port map (clk, rst, code, max_iter, s_valid, s_ready, s_llr, lv, lr, ll, ld, open, li, lc, bps, hurry);
  bch : entity work.bch_dec port map (clk, rst, lc, lv, lr, ll, ld, bv, br, bl, bd, bok, bf, bc);
  descr : entity work.bb_descr port map (clk, rst, bv, bl, m_ready, bd, br, v, l, m_data, m_hdr_ok);
  m_valid <= v; m_last <= l;
  process (clk) begin
    if rising_edge(clk) then
      if lv = '1' and lr = '1' and ll = '1' then bi <= li; end if;                                      -- the BCH decoder holds one frame
      if bv = '1' and br = '1' then m_ok <= bok; m_fixed <= bf; m_code <= bc; m_iter <= bi; end if;     -- in step with the descrambler's register
    end if;
  end process;
end architecture;
