-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Runs of data symbols -> soft bits for the decoder: scrambling off, phase off, QPSK or 8PSK, 6 bits each (3 steps per unit of the log-likelihood ratio), in sending order.  Exact model: segment() and demap() in model.cpp.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_types.all;
entity dvb_soft is
  port (
    clk, rst  : in  std_logic;
    j_valid   : in  std_logic;
    job       : in  job_t;
    mem_addr  : out unsigned(10 downto 0);
    mem_free  : in  std_logic;
    mem_q     : in  cpx9_t;
    wr_valid  : in  std_logic;                                    -- the tracker writes a new symbol there
    wr_addr   : in  unsigned(10 downto 0);
    m_valid   : out std_logic;
    m_ready   : in  std_logic;
    m_llr     : out signed(5 downto 0);                           -- positive = 0
    m_first, m_last : out std_logic;                              -- of the frame
    m_code    : out unsigned(5 downto 0);
    m_psk8    : out std_logic;
    lost      : out std_logic;                                    -- symbols were written over before they were read, or a run came while sixteen were waiting: reset this block and what follows; it goes on with the next frame
    idle      : out std_logic);
end entity;
architecture rtl of dvb_soft is
  type jobs_t is array (0 to 15) of job_t; signal q : jobs_t := (others => NO_JOB); signal qn : natural range 0 to 16; signal qw, qr : unsigned(3 downto 0); signal q0 : job_t := NO_JOB; signal q0v : std_logic; signal pop : std_logic;
  type state_t is (WAITING, EMPTY, SKIP, RUN); signal st : state_t := WAITING; signal j : job_t := NO_JOB; signal a : unsigned(11 downto 0); signal left : unsigned(10 downto 0); signal ph : unsigned(31 downto 0); signal sk : natural range 0 to 35;
  signal g_clear, g_step, go : std_logic; signal g_q, n1 : std_logic_vector(1 downto 0); signal ang1, ang2 : unsigned(15 downto 0); signal v1, v2, l1, l2, f1, f2 : std_logic; signal u2 : cpx9_t; signal xr, xi : signed(11 downto 0); signal t2, tr : std_logic_vector(1 downto 0);
  signal rv : std_logic; signal yr, yi : signed(12 downto 0);
  signal d1, d2, d3, d4, d5 : std_logic; signal e1, e2, e3, e4, e5 : std_logic_vector(1 downto 0); signal nr1, ni1, nr2, ni2, uv1, uv2, vu1, vu2 : std_logic; signal u, v, wr, wi : unsigned(12 downto 0);
  type b_t is array (0 to 2) of signed(13 downto 0); signal b3 : b_t; signal kb0, kbu, kbv, kcu, kcv : signed(24 downto 0);
  type p_t is array (0 to 2) of signed(30 downto 0); signal p4 : p_t; type s_t is array (0 to 2) of signed(5 downto 0); signal s5 : s_t;
  type fifo_t is array (0 to 31) of std_logic_vector(19 downto 0); signal fifo : fifo_t := (others => (others => '0')); signal wp, rp : unsigned(4 downto 0); signal used, flying : natural range 0 to 32; signal have : std_logic; signal o : std_logic_vector(19 downto 0); signal oc : natural range 0 to 2; signal take : std_logic;
  function sat6(p : signed(30 downto 0)) return signed is variable t : signed(30 downto 0); begin t := shift_right(p + 8192, 14); if t > 31 then return to_signed(31, 6); elsif t < -31 then return to_signed(-31, 6); else return t(5 downto 0); end if; end;
  function side(near, far : signed(24 downto 0); sel, minus : std_logic) return signed is variable t : signed(13 downto 0); begin
    if sel = '1' then t := resize(shift_right(near, 10), 14); else t := resize(shift_right(far, 10), 14); end if; if minus = '1' then t := -t; end if; return t; end;
  signal psk8, begun : std_logic; signal scale : unsigned(15 downto 0);
begin
  m_psk8 <= psk8;
  idle <= '1' when st = WAITING and qn = 0 and q0v = '0' and flying = 0 and have = '0' else '0';
  mem_addr <= a(10 downto 0);
  go <= '1' when st = RUN and mem_free = '1' and flying < 32 else '0';
  g_clear <= '1' when st = EMPTY else '0'; g_step <= '1' when go = '1' or st = SKIP else '0';
  gold : entity work.dvb_gold port map (clk, g_clear, g_step, g_q);
  pop <= '1' when st = WAITING and q0v = '1' else '0';
  process (clk) variable n : natural range 0 to 17; variable an : unsigned(31 downto 0); variable n_used, n_fly : natural range 0 to 33; begin
    if rising_edge(clk) then
      ------------------------------------------ waiting runs
      n := qn; if qn /= 0 and (q0v = '0' or pop = '1') then q0 <= q(to_integer(qr)); q0v <= '1'; qr <= qr + 1; n := n - 1; elsif pop = '1' then q0v <= '0'; end if;
      if j_valid = '1' then if qn = 16 then lost <= '1'; else q(to_integer(qw)) <= job; qw <= qw + 1; n := n + 1; end if; end if; qn <= n;
      if wr_valid = '1' and ((st = WAITING and q0v = '1' and wr_addr = q0.addr) or (st /= WAITING and wr_addr = a(10 downto 0))) then lost <= '1'; end if;
      ------------------------------------------ one symbol per clock out of the memory
      case st is
        when WAITING => if q0v = '1' then j <= q0; a <= '0' & q0.addr; left <= q0.count; ph <= q0.phase; sk <= 0; if q0.first = '1' then st <= EMPTY; begun <= '1'; elsif begun = '1' then if q0.skip = '1' then st <= SKIP; else st <= RUN; end if; end if; end if;
        when EMPTY   => if flying = 0 and have = '0' then st <= RUN; m_code <= j.code; psk8 <= j.psk8; scale <= j.scale; end if;       -- the frame before has gone out completely
        when SKIP    => if sk = 35 then st <= RUN; else sk <= sk + 1; end if;                              -- pilots
        when RUN     => if go = '1' then a <= a + 1; ph <= ph + unsigned(resize(j.slope, 32)); left <= left - 1; if left = 1 then st <= WAITING; end if; end if;
      end case;
      v1 <= go; n1 <= g_q; an := ph + 32768; if psk8 = '1' then ang1 <= to_unsigned(4096, 16) - an(31 downto 16); else ang1 <= to_unsigned(8192, 16) - an(31 downto 16); end if;
      f1 <= '0'; if left = j.count and j.first = '1' then f1 <= '1'; end if; l1 <= '0'; if left = 1 and j.last = '1' then l1 <= '1'; end if;
      v2 <= v1; u2 <= unscramble(mem_q, n1); ang2 <= ang1; t2 <= f1 & l1;
      ------------------------------------------ soft bits
      d1 <= rv; e1 <= tr; u <= unsigned(abs(yr)); v <= unsigned(abs(yi)); nr1 <= yr(12); ni1 <= yi(12); uv1 <= '0'; if abs(yr) < abs(yi) then uv1 <= '1'; end if; vu1 <= '0'; if abs(yi) < abs(yr) then vu1 <= '1'; end if;
      -- 392 / 1024 = 0.383, 554 / 1024 = 0.541, 946 / 1024 = 0.924
      d2 <= d1; e2 <= e1; nr2 <= nr1; ni2 <= ni1; uv2 <= uv1; vu2 <= vu1; wr <= u; wi <= v;
      kb0 <= signed(resize(u * to_unsigned(392, 10), 25)) - signed(resize(v * to_unsigned(392, 10), 25));
      kbu <= signed(resize(u * to_unsigned(554, 10), 25)); kbv <= signed(resize(v * to_unsigned(554, 10), 25));
      kcu <= signed(resize(u * to_unsigned(946, 10), 25)) - signed(resize(v * to_unsigned(392, 10), 25)); kcv <= signed(resize(v * to_unsigned(946, 10), 25)) - signed(resize(u * to_unsigned(392, 10), 25));
      d3 <= d2; e3 <= e2;
      if psk8 = '0' then
        if nr2 = '1' then b3(0) <= -signed(resize(wr, 14)); else b3(0) <= signed(resize(wr, 14)); end if; if ni2 = '1' then b3(1) <= -signed(resize(wi, 14)); else b3(1) <= signed(resize(wi, 14)); end if; b3(2) <= (others => '0');
      else
        b3(0) <= resize(shift_right(kb0, 10), 14);
        b3(1) <= side(kbu, kcu, uv2, nr2); b3(2) <= side(kbv, kcv, vu2, ni2);
      end if;
      d4 <= d3; e4 <= e3; for i in 0 to 2 loop p4(i) <= b3(i) * signed('0' & std_logic_vector(scale)); end loop;
      d5 <= d4; e5 <= e4; for i in 0 to 2 loop s5(i) <= sat6(p4(i)); end loop;
      ------------------------------------------ out, one soft bit per clock
      if d5 = '1' then fifo(to_integer(wp)) <= e5 & std_logic_vector(s5(0)) & std_logic_vector(s5(1)) & std_logic_vector(s5(2)); wp <= wp + 1; end if;
      n_used := used; if d5 = '1' then n_used := n_used + 1; end if;
      if have = '0' or take = '1' then
        have <= '0'; if used /= 0 then o <= fifo(to_integer(rp)); rp <= rp + 1; have <= '1'; oc <= 0; n_used := n_used - 1; end if;
      elsif m_ready = '1' then oc <= oc + 1; end if;
      used <= n_used;
      n_fly := flying; if go = '1' then n_fly := n_fly + 1; end if; if (have = '0' or take = '1') and used /= 0 then n_fly := n_fly - 1; end if; flying <= n_fly;
      if rst = '1' then st <= WAITING; qn <= 0; q0v <= '0'; qw <= (others => '0'); qr <= (others => '0'); v1 <= '0'; v2 <= '0'; used <= 0; flying <= 0; have <= '0'; wp <= (others => '0'); rp <= (others => '0'); lost <= '0'; begun <= '0'; d1 <= '0'; d2 <= '0'; d3 <= '0'; d4 <= '0'; d5 <= '0'; end if;
    end if;
  end process;
  xr <= shift_left(resize(u2.re, 12), 3); xi <= shift_left(resize(u2.im, 12), 3);
  turn_it : entity work.cordic_rot generic map (12, 2) port map (clk, v2, xr, xi, ang2, t2, rv, yr, yi, tr);
  take <= '1' when have = '1' and m_ready = '1' and ((oc = 1 and psk8 = '0') or oc = 2) else '0';
  m_valid <= have; m_llr <= signed(o(17 downto 12)) when oc = 0 else signed(o(11 downto 6)) when oc = 1 else signed(o(5 downto 0));
  m_first <= '1' when have = '1' and o(19) = '1' and oc = 0 else '0'; m_last <= '1' when have = '1' and o(18) = '1' and ((oc = 1 and psk8 = '0') or oc = 2) else '0';
end architecture;
