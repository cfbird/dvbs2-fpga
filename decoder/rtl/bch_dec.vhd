-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Outer BCH decoder of DVB-S2 / S2X (8, 10 or 12 errors, GF(2**16) or GF(2**14)).
-- One frame at a time: store, syndromes (1 bit per clock), then, only if they are not all zero, error locator (Massey's algorithm without division, one serial multiplier)
-- and search for its roots (1 bit per clock), then the K_bch information bits go out.  Without errors about 1.6 clocks per bit, with errors 2.6 plus 9000 clocks.  Exact model: bch.py.
-- A frame with too many errors goes out as it came, with m_ok = 0.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.ldpc_dec_pkg.all;
entity bch_dec is
  port (
    clk, rst  : in  std_logic;
    code      : in  unsigned(5 downto 0);                         -- place in CODES, taken with s_last
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_last    : in  std_logic;
    s_data    : in  std_logic_vector(7 downto 0);
    m_valid   : out std_logic;
    m_ready   : in  std_logic;
    m_last    : out std_logic;
    m_data    : out std_logic_vector(7 downto 0);
    m_ok      : out std_logic;                                    -- valid during the whole frame
    m_fixed   : out unsigned(3 downto 0);                         -- wrong bits corrected (in the whole code word)
    m_code    : out unsigned(5 downto 0));
end entity;
architecture rtl of bch_dec is
  constant TM : natural := 12;
  subtype gf_t is std_logic_vector(15 downto 0);
  type gfs_t is array (natural range <>) of gf_t;
  function xtime(a : gf_t; long : std_logic) return gf_t is variable r : gf_t; begin
    r := a(14 downto 0) & '0';
    if long = '1' then if a(15) = '1' then r := r xor x"002D"; end if;
    else r(14) := '0'; r(15) := '0'; if a(13) = '1' then r := r xor x"002B"; end if; end if;
    return r; end;
  function times_alpha(a : gf_t; n : natural; long : std_logic) return gf_t is variable l, s : gf_t; begin       -- both fields built, one chosen: the tools flatten each to a few XORs
    l := a; s := a; for i in 1 to n loop l := xtime(l, '1'); s := xtime(s, '0'); end loop;
    if long = '1' then return l; else return s; end if; end;
  type state_t is (FILL, LOOKUP, SYN, SYN_END, CHECK, SQUARE, DISC, UPDATE, UPDATE2, STEP, PREP, SCALE, CHIEN, CHIEN_END, O_ADDR, O_READ, O_LOAD, O_FIX, O_SEND);
  signal state : state_t := FILL;
  signal cd : bch_t; signal ci : natural range 0 to BCH_CODES'length - 1; signal long : std_logic;
  signal we : std_logic; signal wa, ra, by : natural range 0 to MAX_BCH_BYTES; signal wa_i, ra_i : natural range 0 to MAX_BCH_BYTES - 1; signal q : std_logic_vector(7 downto 0);
  signal bc, bc_d : natural range 0 to 7; signal bv, bv_d : std_logic;
  signal sy : gfs_t(0 to TM - 1);                                 -- S1, S3, S5 ..
  signal s : gfs_t(1 to 2 * TM - 1); signal c, b : gfs_t(0 to TM); signal acc, bb, pw, part : gf_t; signal swap : std_logic;
  signal n2 : natural range 0 to 2 * TM; signal i : natural range 0 to 2 * TM; signal l : natural range 0 to 2 * TM;
  signal ma, mb, mp : gf_t; signal mn : natural range 0 to 16; signal mbusy, mgo : std_logic;
  type poss_t is array (0 to TM - 1) of natural range 0 to 8 * MAX_BCH_BYTES - 1;
  signal pos : poss_t; signal found, fixes, ptr : natural range 0 to TM + 1; signal bitno : natural range 0 to 8 * MAX_BCH_BYTES; signal v : gf_t; signal vv : std_logic; signal vb : natural range 0 to 8 * MAX_BCH_BYTES;
  signal d : std_logic_vector(7 downto 0); signal ok : std_logic;
  function code_no(c : unsigned; m : positive) return natural is variable r : natural := to_integer(c); begin for i in 1 to 63 / m loop if r >= m then r := r - m; end if; end loop; return r; end;      -- c mod m for any 6-bit c
  function wrap1(x : natural; m : positive) return natural is begin if x >= m then return x - m; else return x; end if; end;
begin
  s_ready <= '1' when state = FILL else '0'; we <= '1' when state = FILL and s_valid = '1' else '0';
  wa_i <= wa when wa < MAX_BCH_BYTES else 0; ra_i <= ra when ra < MAX_BCH_BYTES else 0;
  ram : entity work.ldpc_ram generic map (MAX_BCH_BYTES, 8) port map (clk, we, wa_i, ra_i, s_data, q);
  m_valid <= '1' when state = O_SEND else '0'; m_data <= d; m_last <= '1' when by = cd.bytes_k - 1 else '0'; m_ok <= ok; m_fixed <= to_unsigned(fixes mod 16, 4); m_code <= to_unsigned(ci, 6);
  long <= '1' when cd.long_field else '0'; ra <= by;

  -- serial multiplier, mp = ma * mb after 16 clocks
  process (clk) variable p : gf_t; begin
    if rising_edge(clk) then
      if mgo = '1' then mn <= 16; mp <= (others => '0'); mbusy <= '1';
      elsif mn > 0 then p := xtime(mp, long); if mb(mn - 1) = '1' then p := p xor ma; end if; mp <= p; mn <= mn - 1; if mn = 1 then mbusy <= '0'; end if; end if;
      if rst = '1' then mbusy <= '0'; mn <= 0; end if;
    end if;
  end process;

  process (clk) variable x : gf_t; variable any : std_logic; variable idle : boolean; begin
    if rising_edge(clk) then
      mgo <= '0'; bv <= '0'; bv_d <= bv; bc_d <= bc; idle := mgo = '0' and mbusy = '0';
      case state is
        when FILL => by <= 0; bc <= 0; if s_valid = '1' then if s_last = '1' then wa <= 0; ci <= code_no(code, BCH_CODES'length); state <= LOOKUP; elsif wa < MAX_BCH_BYTES then wa <= wa + 1; end if; end if;
        when LOOKUP => cd <= BCH_CODES(ci); for k in sy'range loop sy(k) <= (others => '0'); end loop; found <= 0; fixes <= 0; ptr <= 0; bv <= '1'; state <= SYN;
        when SYN =>
          bv <= '1';
          if bc < 7 then bc <= bc + 1; else bc <= 0; if by = cd.bytes_n - 1 then bv <= '0'; state <= SYN_END; i <= 0; else by <= by + 1; end if; end if;
        when SYN_END => i <= i + 1; if i = 2 then state <= CHECK; end if;
        when CHECK =>
          by <= 0; any := '0';
          for k in sy'range loop s(2 * k + 1) <= sy(k); for j in gf_t'range loop any := any or sy(k)(j); end loop; end loop;
          i <= 1; ok <= '1'; mb <= sy(0); ma <= sy(0);
          if any = '0' then state <= O_ADDR; else mgo <= '1'; state <= SQUARE; end if;
        when SQUARE =>                                            -- s(2 i) = s(i) ** 2
          if idle then
            s(2 * i) <= mp; n2 <= 0; acc <= (others => '0');
            if i < cd.t - 1 then i <= i + 1; if i + 1 = 2 * i then ma <= mp; mb <= mp; else ma <= s(i + 1); mb <= s(i + 1); end if; mgo <= '1';
            else
              i <= 0; l <= 0; for k in 0 to TM loop c(k) <= (others => '0'); b(k) <= (others => '0'); end loop; c(0) <= x"0001"; b(1) <= x"0001"; bb <= x"0001";
              ma <= x"0001"; mb <= s(1); mgo <= '1'; state <= DISC;
            end if;
          end if;
        when DISC =>                                              -- acc = sum of c(i) * s(n2 + 1 - i)
          if idle then
            x := acc xor mp; acc <= x;
            if i < n2 and i < cd.t then i <= i + 1; ma <= c(i + 1); mb <= s(n2 - i); mgo <= '1';
            else
              i <= cd.t; ma <= bb; mb <= c(cd.t); mgo <= '1'; state <= UPDATE; if x /= x"0000" and 2 * l <= n2 then swap <= '1'; else swap <= '0'; end if;
            end if;
          end if;
        when UPDATE => if idle then part <= mp; ma <= acc; mb <= b(i); mgo <= '1'; state <= UPDATE2; end if;
        when UPDATE2 =>                                           -- c = bb * c + acc * b;  b = (old c or b), two places up
          if idle then
            c(i) <= part xor mp; if i + 2 <= cd.t then if swap = '1' then b(i + 2) <= c(i); else b(i + 2) <= b(i); end if; end if;
            if i > 0 then i <= i - 1; ma <= bb; mb <= c(i - 1); mgo <= '1'; state <= UPDATE; else state <= STEP; end if;
          end if;
        when STEP =>
          b(0) <= (others => '0'); b(1) <= (others => '0'); if swap = '1' then bb <= acc; l <= n2 + 1 - l; end if; acc <= (others => '0'); i <= 0; n2 <= n2 + 2;
          if n2 + 2 < 2 * cd.t then ma <= c(0); mb <= s(n2 + 3); mgo <= '1'; state <= DISC; else pw <= x"0001"; i <= 1; ma <= std_logic_vector(to_unsigned(cd.beta, 16)); mb <= x"0001"; mgo <= '1'; state <= PREP; end if;
        when PREP => if idle then pw <= mp; ma <= mp; mb <= c(i); mgo <= '1'; state <= SCALE; end if;                              -- pw = beta ** i
        when SCALE =>
          if idle then
            c(i) <= mp; if i < cd.t then i <= i + 1; ma <= std_logic_vector(to_unsigned(cd.beta, 16)); mb <= pw; mgo <= '1'; state <= PREP; else state <= CHIEN; bitno <= 0; vv <= '0'; end if;
          end if;
        when CHIEN =>
          x := c(0); for k in 1 to TM loop x := x xor c(k); c(k) <= times_alpha(c(k), k, long); end loop; v <= x; vv <= '1'; vb <= bitno; bitno <= bitno + 1; i <= 0;
          if bitno = 8 * cd.bytes_n - 1 then state <= CHIEN_END; end if;
          if vv = '1' and v = x"0000" and found <= TM then if found < TM then pos(found) <= vb; end if; found <= found + 1; end if;
        when CHIEN_END =>
          vv <= '0'; i <= i + 1; if vv = '1' and v = x"0000" and found <= TM then if found < TM then pos(found) <= vb; end if; found <= found + 1; end if;
          if i = 1 then if found = l and l <= cd.t then fixes <= found; else ok <= '0'; end if; state <= O_ADDR; end if;
        when O_ADDR => state <= O_READ;
        when O_READ => state <= O_LOAD;
        when O_LOAD => d <= q; state <= O_FIX;
        when O_FIX => if ptr < fixes and pos(wrap1(ptr, TM)) / 8 = by then d(7 - pos(wrap1(ptr, TM)) mod 8) <= not d(7 - pos(wrap1(ptr, TM)) mod 8); ptr <= ptr + 1; else state <= O_SEND; end if;
        when O_SEND => if m_ready = '1' then if by = cd.bytes_k - 1 then state <= FILL; by <= 0; else by <= by + 1; state <= O_ADDR; end if; end if;
      end case;
      if bv_d = '1' then for k in sy'range loop if k < cd.t then x := times_alpha(sy(k), 2 * k + 1, long); x(0) := x(0) xor q(7 - bc_d); sy(k) <= x; end if; end loop; end if;
      if rst = '1' then state <= FILL; wa <= 0; bv <= '0'; bv_d <= '0'; end if;
    end if;
  end process;
end architecture;
