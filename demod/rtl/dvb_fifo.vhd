-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Buffer for soft bits between demodulator and decoder: takes in what arrives while the decoder is busy with the frame before.  Three soft bits per memory word; code number and order go beside, once per frame.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.ldpc_dec_pkg.all;
entity dvb_fifo is
  generic (AB : positive := 13; APSK : boolean := true);          -- 2**AB words of 18 bits: 13 = 24,576 soft bits (9 RAMB16, 16 M9K), 14 for normal 16APSK and 32APSK.  The larger, the longer the decoder may work on a long frame
  port (
    clk, rst  : in  std_logic;
    s_valid   : in  std_logic; s_ready : out std_logic; s_llr : in signed(5 downto 0); s_first : in std_logic; s_code : in unsigned(5 downto 0); s_bps : in unsigned(2 downto 0);
    m_valid   : out std_logic; m_ready : in std_logic; m_llr : out signed(5 downto 0); m_code : out unsigned(5 downto 0); m_bps : out unsigned(2 downto 0);
    hurry     : out std_logic);                                   -- three quarters full: the decoder should come to an end
end entity;
architecture rtl of dvb_fifo is
  function sel_pos(cond : boolean; a, b : positive) return positive is begin if cond then return a; else return b; end if; end;
  constant DEPTH : positive := 2 ** AB;
  constant IW : positive := sel_pos(APSK, 9, 7);
  type ram_t is array (0 to DEPTH - 1) of std_logic_vector(17 downto 0); signal ram : ram_t := (others => (others => '0')); signal q, w, d : std_logic_vector(17 downto 0);
  signal wp, rp, fill : unsigned(AB downto 0); signal i, o : natural range 0 to 2; signal sr, qv, wv, we, pull, mv : std_logic; signal part : std_logic_vector(11 downto 0);
  type info_t is array (0 to 7) of std_logic_vector(IW - 1 downto 0); signal info : info_t := (others => (others => '0')); signal ip, op : unsigned(3 downto 0); signal h, in_info : std_logic_vector(IW - 1 downto 0); signal hv : std_logic; signal left : natural range 0 to 64800;
  function length(c : unsigned(5 downto 0)) return natural is variable i : natural := to_integer(c); begin for k in integer range 1 to 63 / BCH_CODES'length loop if i >= BCH_CODES'length then i := i - BCH_CODES'length; end if; end loop; if BCH_CODES(i).long_field then return 64800; else return 16200; end if; end;
begin
  s_ready <= sr; m_valid <= mv; mv <= wv and hv; m_code <= unsigned(h(5 downto 0));
  g_apsk : if APSK generate
    in_info <= std_logic_vector(s_bps) & std_logic_vector(s_code);
    m_bps <= unsigned(h(8 downto 6));
  end generate;
  g_psk : if not APSK generate
    in_info <= (s_bps(0) and s_bps(1) and not s_bps(2)) & std_logic_vector(s_code);
    m_bps <= to_unsigned(3, 3) when h(6) = '1' else to_unsigned(2, 3);
  end generate;
  m_llr <= signed(w(17 downto 12)) when o = 0 else signed(w(11 downto 6)) when o = 1 else signed(w(5 downto 0));
  we <= '1' when s_valid = '1' and sr = '1' and i = 2 else '0'; d <= part & std_logic_vector(s_llr);
  pull <= '1' when mv = '1' and m_ready = '1' and o = 2 else '0';
  process (clk) begin
    if rising_edge(clk) then
      if we = '1' then ram(to_integer(wp(AB - 1 downto 0))) <= d; end if;
      if qv = '0' or wv = '0' or pull = '1' then q <= ram(to_integer(rp(AB - 1 downto 0))); end if;
    end if;
  end process;
  process (clk) begin
    if rising_edge(clk) then
      fill <= wp - rp; hurry <= '0'; if fill >= 3 * 2 ** (AB - 2) then hurry <= '1'; end if;
      sr <= '1'; if fill >= DEPTH - 4 or ip - op >= 7 then sr <= '0'; end if;
      if s_valid = '1' and sr = '1' then
        part <= part(5 downto 0) & std_logic_vector(s_llr); if i = 2 then i <= 0; wp <= wp + 1; else i <= i + 1; end if;
        if s_first = '1' then info(to_integer(ip(2 downto 0))) <= in_info; ip <= ip + 1; end if;
      end if;
      -- memory -> q -> w
      if qv = '0' or wv = '0' or pull = '1' then
        if wv = '0' or pull = '1' then w <= q; wv <= qv; end if;
        if rp /= wp then qv <= '1'; rp <= rp + 1; else qv <= '0'; end if;
      end if;
      if mv = '1' and m_ready = '1' then if o = 2 then o <= 0; else o <= o + 1; end if; left <= left - 1; if left = 1 then hv <= '0'; end if; end if;
      if hv = '0' and ip /= op then h <= info(to_integer(op(2 downto 0))); op <= op + 1; hv <= '1'; left <= length(unsigned(info(to_integer(op(2 downto 0)))(5 downto 0))); end if;
      if rst = '1' then wp <= (others => '0'); rp <= (others => '0'); fill <= (others => '0'); i <= 0; o <= 0; sr <= '0'; qv <= '0'; wv <= '0'; ip <= (others => '0'); op <= (others => '0'); hv <= '0'; end if;
    end if;
  end process;
end architecture;
