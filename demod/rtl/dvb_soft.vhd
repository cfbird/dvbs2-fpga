-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Runs of data symbols -> soft bits for the decoder: scrambling off, phase off, QPSK, 8PSK, 16APSK or 32APSK, 6 bits each (3 steps per unit of the log-likelihood ratio), in sending order.  Exact model: segment() and demap() in model.cpp.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all; use work.dvb_types.all;
entity dvb_soft is
  generic (APSK : boolean := true);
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
    m_bps     : out unsigned(2 downto 0);                         -- bits per symbol, 2..5
    lost      : out std_logic;                                    -- symbols were written over before they were read, or a run came while sixteen were waiting: reset this block and what follows; it goes on with the next frame
    idle      : out std_logic);
end entity;
architecture rtl of dvb_soft is
  type jobs_t is array (0 to 15) of job_t; signal q : jobs_t := (others => NO_JOB); signal qn : natural range 0 to 16; signal qw, qr : unsigned(3 downto 0); signal q0 : job_t := NO_JOB; signal q0v : std_logic; signal pop : std_logic;
  type state_t is (WAITING, EMPTY, SETUP_1, SETUP_2, SKIP, RUN); signal st : state_t := WAITING; signal j : job_t := NO_JOB; signal a : unsigned(11 downto 0); signal left : unsigned(10 downto 0); signal ph : unsigned(31 downto 0); signal sk : natural range 0 to 35;
  signal g_clear, g_step, go : std_logic; signal g_q, n1 : std_logic_vector(1 downto 0); signal ang1, ang2 : unsigned(15 downto 0); signal v1, v2, l1, l2, f1, f2 : std_logic; signal u2 : cpx9_t; signal xr, xi : signed(11 downto 0); signal t2, tr : std_logic_vector(1 downto 0);
  signal rv : std_logic; signal yr, yi : signed(12 downto 0);
  -- QPSK / 8PSK pipeline
  signal d1, d2, d3, d4, d5 : std_logic; signal e1, e2, e3, e4, e5 : std_logic_vector(1 downto 0); signal nr1, ni1, nr2, ni2, uv1, uv2, vu1, vu2 : std_logic; signal u, v, wr, wi : unsigned(12 downto 0);
  type b_t is array (0 to 2) of signed(13 downto 0); signal b3 : b_t; signal kb0, kbu, kbv, kcu, kcv : signed(24 downto 0);
  type p_t is array (0 to 2) of signed(30 downto 0); signal p4 : p_t; type s_t is array (0 to 2) of signed(5 downto 0); signal s5 : s_t;
  -- 16APSK / 32APSK two-antipodal-pairs-per-clock engine (conjugate symmetry shares the same 3 p4 multipliers: 8 clks/sym for 16APSK, 12 for 32APSK)
  type idx8_t is array (0 to 7) of natural range 0 to 15;
  constant A32 : idx8_t := (0, 1, 8, 9, 4, 5, 6, 7); constant B32 : idx8_t := (2, 3, 10, 11, 14, 15, 13, 12);      -- conjugate pairs (cx, +-cy), step 7 is axis pair (0, -R)/(R, 0)
  signal gap : natural range 0 to 11; signal abase : unsigned(6 downto 0); signal ae0, ae1, ae2 : unsigned(8 downto 0);
  type er_t is array (0 to 2) of unsigned(19 downto 0); signal ering : er_t;
  signal arun, ap_v, ap_first, ap_last, ap_axis, am_v, am_first, am_last, am_axis, ae_v, ae_first, ae_last, ae_nega, ae_negb, au_last, ad_v, aq1_v, aq2_v, aq3_v : std_logic;
  signal ak, ap_k, am_k : unsigned(2 downto 0); signal ayr, ayi : signed(12 downto 0); signal atr, atr_u, atr_d, atr_1, atr_2, atr_3 : std_logic_vector(1 downto 0); signal ap : apsk_p_t;
  signal am_er : signed(23 downto 0); signal ae_m0a, ae_m1a, ae_m0b, ae_m1b : signed(14 downto 0); signal ae_ia0, ae_ia1, ae_ib0, ae_ib1 : std_logic_vector(4 downto 0);
  type m5_t is array (0 to 4) of signed(14 downto 0); signal am0, am1 : m5_t; type d5_t is array (0 to 4) of signed(13 downto 0); signal adiff : d5_t;
  type s4_t is array (0 to 3) of signed(5 downto 0); signal asat : s4_t;
  -- output FIFO: up to 5 x 6-bit soft bits + first/last per symbol
  type fifo_t is array (0 to 31) of std_logic_vector(31 downto 0); signal fifo : fifo_t := (others => (others => '0')); signal wp, rp : unsigned(4 downto 0); signal used, flying : natural range 0 to 32; signal have : std_logic; signal o : std_logic_vector(31 downto 0); signal oc, last_oc : natural range 0 to 4; signal take : std_logic;
  function sat6(p : signed(30 downto 0)) return signed is variable t : signed(30 downto 0); begin t := shift_right(p + 8192, 14); if t > 31 then return to_signed(31, 6); elsif t < -31 then return to_signed(-31, 6); else return t(5 downto 0); end if; end;
  function side(near, far : signed(24 downto 0); sel, minus : std_logic) return signed is variable t : signed(13 downto 0); begin
    if sel = '1' then t := resize(shift_right(near, 10), 14); else t := resize(shift_right(far, 10), 14); end if; if minus = '1' then t := -t; end if; return t; end;
  signal bps : unsigned(2 downto 0) := to_unsigned(2, 3); signal begun : std_logic; signal scale : unsigned(15 downto 0);
begin
  m_bps <= bps;
  idle <= '1' when st = WAITING and qn = 0 and q0v = '0' and flying = 0 and have = '0' else '0';
  mem_addr <= a(10 downto 0);
  go <= '1' when st = RUN and mem_free = '1' and flying < 32 and (bps < 4 or gap = 0 or not APSK) else '0';
  g_clear <= '1' when st = EMPTY else '0'; g_step <= '1' when go = '1' or st = SKIP else '0';
  gold : entity work.dvb_gold port map (clk, g_clear, g_step, g_q);
  pop <= '1' when st = WAITING and q0v = '1' else '0';
  process (clk)
    variable n : natural range 0 to 17; variable an : unsigned(31 downto 0); variable n_used, n_fly : natural range 0 to 33;
    type ma_t is array (0 to 2) of signed(13 downto 0); type mb_t is array (0 to 2) of signed(16 downto 0); variable ma : ma_t; variable mb : mb_t;
    variable pa, pb, t0a, t1a, t0b, t1b : signed(23 downto 0); variable ba0, ba1, bb0, bb1 : std_logic; variable ha0, ha1, hb0, hb1, h0, h1 : boolean;
    variable ca0, ca1, cb0, cb1, c0, c1 : signed(14 downto 0); variable df : signed(15 downto 0); variable ka, kb : unsigned(3 downto 0);
  begin
    if rising_edge(clk) then
      ------------------------------------------ waiting runs
      n := qn; if qn /= 0 and (q0v = '0' or pop = '1') then q0 <= q(to_integer(qr)); q0v <= '1'; qr <= qr + 1; n := n - 1; elsif pop = '1' then q0v <= '0'; end if;
      if j_valid = '1' then if qn = 16 then lost <= '1'; else q(to_integer(qw)) <= job; qw <= qw + 1; n := n + 1; end if; end if; qn <= n;
      if wr_valid = '1' and ((st = WAITING and q0v = '1' and wr_addr = q0.addr) or (st /= WAITING and wr_addr = a(10 downto 0))) then lost <= '1'; end if;
      ------------------------------------------ one symbol per clock out of the memory (paced for APSK)
      if APSK and go = '1' and bps >= 4 then if bps = 4 then gap <= 7; else gap <= 11; end if; elsif gap /= 0 then gap <= gap - 1; end if;
      case st is
        when WAITING => if q0v = '1' then j <= q0; a <= '0' & q0.addr; left <= q0.count; ph <= q0.phase; sk <= 0; if q0.first = '1' then st <= EMPTY; begun <= '1'; elsif begun = '1' then if q0.skip = '1' then st <= SKIP; else st <= RUN; end if; end if; end if;
        when EMPTY   => if flying = 0 and have = '0' then m_code <= j.code; bps <= j.bps; scale <= j.scale; if j.bps >= 2 then last_oc <= to_integer(j.bps) - 1; else last_oc <= 1; end if;
          if APSK and j.bps >= 4 then
            if j.ring < 6 then abase <= resize(shift_left(resize(j.ring, 7), 3), 7); else abase <= resize(shift_left(resize(j.ring - 6, 7), 4) + 48, 7); end if;
            ae0 <= to_unsigned(APSK_E(to_integer(j.ring))(0), 9); ae1 <= to_unsigned(APSK_E(to_integer(j.ring))(1), 9); ae2 <= to_unsigned(APSK_E(to_integer(j.ring))(2), 9); st <= SETUP_1;
          else st <= RUN; end if; end if;       -- the frame before has gone out completely
        when SETUP_1 => st <= SETUP_2;
        when SETUP_2 => ering(0) <= unsigned(p4(0)(19 downto 0)); ering(1) <= unsigned(p4(1)(19 downto 0)); ering(2) <= unsigned(p4(2)(19 downto 0)); st <= RUN;
        when SKIP    => if sk = 35 then st <= RUN; else sk <= sk + 1; end if;                              -- pilots
        when RUN     => if go = '1' then a <= a + 1; ph <= ph + unsigned(resize(j.slope, 32)); left <= left - 1; if left = 1 then st <= WAITING; end if; end if;
      end case;
      v1 <= go; n1 <= g_q; an := ph + 32768; if bps = 3 then ang1 <= to_unsigned(4096, 16) - an(31 downto 16); else ang1 <= to_unsigned(8192, 16) - an(31 downto 16); end if;
      f1 <= '0'; if left = j.count and j.first = '1' then f1 <= '1'; end if; l1 <= '0'; if left = 1 and j.last = '1' then l1 <= '1'; end if;
      v2 <= v1; u2 <= unscramble(mem_q, n1); ang2 <= ang1; t2 <= f1 & l1;
      ------------------------------------------ soft bits: QPSK / 8PSK
      if bps <= 3 or not APSK then d1 <= rv; else d1 <= '0'; end if; e1 <= tr; u <= unsigned(abs(yr)); v <= unsigned(abs(yi)); nr1 <= yr(12); ni1 <= yi(12); uv1 <= '0'; if abs(yr) < abs(yi) then uv1 <= '1'; end if; vu1 <= '0'; if abs(yi) < abs(yr) then vu1 <= '1'; end if;
      -- 392 / 1024 = 0.383, 554 / 1024 = 0.541, 946 / 1024 = 0.924
      d2 <= d1; e2 <= e1; nr2 <= nr1; ni2 <= ni1; uv2 <= uv1; vu2 <= vu1; wr <= u; wi <= v;
      kb0 <= signed(resize(u * to_unsigned(392, 10), 25)) - signed(resize(v * to_unsigned(392, 10), 25));
      kbu <= signed(resize(u * to_unsigned(554, 10), 25)); kbv <= signed(resize(v * to_unsigned(554, 10), 25));
      kcu <= signed(resize(u * to_unsigned(946, 10), 25)) - signed(resize(v * to_unsigned(392, 10), 25)); kcv <= signed(resize(v * to_unsigned(946, 10), 25)) - signed(resize(u * to_unsigned(392, 10), 25));
      d3 <= d2; e3 <= e2;
      if bps = 2 then
        if nr2 = '1' then b3(0) <= -signed(resize(wr, 14)); else b3(0) <= signed(resize(wr, 14)); end if; if ni2 = '1' then b3(1) <= -signed(resize(wi, 14)); else b3(1) <= signed(resize(wi, 14)); end if; b3(2) <= (others => '0');
      else
        b3(0) <= resize(shift_right(kb0, 10), 14);
        b3(1) <= side(kbu, kcu, uv2, nr2); b3(2) <= side(kbv, kcv, vu2, ni2);
      end if;
      ------------------------------------------ soft bits: 16APSK / 32APSK, two antipodal pairs per clock
      ap_v <= '0'; ap_axis <= '0';
      if APSK and rv = '1' and bps >= 4 then
        ayr <= yr; ayi <= yi; atr <= tr; ap <= APSK_P(to_integer(abase)); ap_v <= '1'; ap_k <= (others => '0'); ap_first <= '1'; ap_last <= '0'; ak <= to_unsigned(1, 3); arun <= '1';
      elsif arun = '1' then
        if bps = 4 then ap <= APSK_P(to_integer(abase + resize(ak(1 downto 0) & '0', 7))); else ap <= APSK_P(to_integer(abase + to_unsigned(A32(to_integer(ak)), 7))); end if;
        ap_v <= '1'; ap_k <= ak; ap_first <= '0'; if bps = 5 and ak = 7 then ap_axis <= '1'; end if;
        if (bps = 4 and ak = 3) or ak = 7 then ap_last <= '1'; arun <= '0'; else ap_last <= '0'; ak <= ak + 1; end if;
      end if;
      am_v <= ap_v; am_k <= ap_k; am_first <= ap_first; am_last <= ap_last; am_axis <= ap_axis; am_er <= signed(resize(ering(ap.ring), 24)) - 256;
      ae_v <= am_v; ae_first <= am_first; ae_last <= am_last;
      if am_axis = '1' then
        pa := resize(p4(1)(22 downto 0), 24); pb := resize(p4(0)(22 downto 0), 24);
      else
        pa := resize(p4(0)(22 downto 0), 24) + resize(p4(1)(22 downto 0), 24); pb := resize(p4(0)(22 downto 0), 24) - resize(p4(1)(22 downto 0), 24);
      end if;
      t0a := pa - am_er; t1a := -pa - am_er; t0b := pb - am_er; t1b := -pb - am_er;
      ae_m0a <= t0a(23 downto 9); ae_m1a <= t1a(23 downto 9); ae_nega <= pa(23);
      ae_m0b <= t0b(23 downto 9); ae_m1b <= t1b(23 downto 9); ae_negb <= pb(23);
      if bps = 4 then
        ae_ia0 <= std_logic_vector(am_k(1 downto 0)) & "000"; ae_ia1 <= std_logic_vector(am_k(1 downto 0)) & "110";
        ae_ib0 <= std_logic_vector(am_k(1 downto 0)) & "010"; ae_ib1 <= std_logic_vector(am_k(1 downto 0)) & "100";
      else
        ka := to_unsigned(A32(to_integer(am_k)), 4); kb := to_unsigned(B32(to_integer(am_k)), 4);
        ae_ia0 <= std_logic_vector(ka(3 downto 2)) & '0' & std_logic_vector(ka(1 downto 0));
        ae_ia1 <= std_logic_vector(ka(3 downto 2)) & '1' & (not ka(1)) & ka(0);
        ae_ib0 <= std_logic_vector(kb(3 downto 2)) & '0' & std_logic_vector(kb(1 downto 0));
        ae_ib1 <= std_logic_vector(kb(3 downto 2)) & '1' & (not kb(1)) & kb(0);
      end if;
      au_last <= ae_v and ae_last; if ae_v = '1' and ae_last = '1' then atr_u <= atr; end if;
      if ae_v = '1' then
        for b in 0 to 4 loop
          ba0 := ae_ia0(4 - b); ba1 := ae_ia1(4 - b); bb0 := ae_ib0(4 - b); bb1 := ae_ib1(4 - b);
          ha0 := (ba0 = '0' or ba1 = '0'); hb0 := (bb0 = '0' or bb1 = '0');
          if ba0 = '0' and (ba1 = '1' or ae_nega = '0') then ca0 := ae_m0a; else ca0 := ae_m1a; end if;
          if bb0 = '0' and (bb1 = '1' or ae_negb = '0') then cb0 := ae_m0b; else cb0 := ae_m1b; end if;
          if ha0 and hb0 then if ca0 >= cb0 then c0 := ca0; else c0 := cb0; end if; h0 := true;
          elsif ha0 then c0 := ca0; h0 := true; elsif hb0 then c0 := cb0; h0 := true; else c0 := to_signed(-16384, 15); h0 := false; end if;
          if ae_first = '1' then am0(b) <= c0; elsif h0 and c0 > am0(b) then am0(b) <= c0; end if;
          ha1 := (ba0 = '1' or ba1 = '1'); hb1 := (bb0 = '1' or bb1 = '1');
          if ba0 = '1' and (ba1 = '0' or ae_nega = '0') then ca1 := ae_m0a; else ca1 := ae_m1a; end if;
          if bb0 = '1' and (bb1 = '0' or ae_negb = '0') then cb1 := ae_m0b; else cb1 := ae_m1b; end if;
          if ha1 and hb1 then if ca1 >= cb1 then c1 := ca1; else c1 := cb1; end if; h1 := true;
          elsif ha1 then c1 := ca1; h1 := true; elsif hb1 then c1 := cb1; h1 := true; else c1 := to_signed(-16384, 15); h1 := false; end if;
          if ae_first = '1' then am1(b) <= c1; elsif h1 and c1 > am1(b) then am1(b) <= c1; end if;
        end loop;
      end if;
      ad_v <= au_last; atr_d <= atr_u;
      if au_last = '1' then
        for b in 0 to 4 loop
          df := resize(am0(b), 16) - resize(am1(b), 16);
          if df > 8191 then adiff(b) <= to_signed(8191, 14); elsif df < -8192 then adiff(b) <= to_signed(-8192, 14); else adiff(b) <= df(13 downto 0); end if;
        end loop;
      end if;
      aq1_v <= ad_v; atr_1 <= atr_d;
      aq2_v <= aq1_v; atr_2 <= atr_1;
      if aq1_v = '1' then for i in 0 to 2 loop asat(i) <= sat6(p4(i)); end loop; end if;
      aq3_v <= '0';
      if aq2_v = '1' and bps = 5 then asat(3) <= sat6(p4(2)); aq3_v <= '1'; atr_3 <= atr_2; end if;
      ------------------------------------------ shared 3 multipliers: QPSK/8PSK scale, APSK ring energies, pair dot-products (0..1) and APSK scale (0..2, then 2 overlaps next symbol)
      ma(0) := b3(0); ma(1) := b3(1); ma(2) := b3(2); mb(0) := signed('0' & std_logic_vector(scale)); mb(1) := mb(0); mb(2) := mb(0);
      if st = SETUP_1 then
        ma(0) := signed(resize(ae0, 14)); ma(1) := signed(resize(ae1, 14)); ma(2) := signed(resize(ae2, 14));
        mb(0) := signed(resize(j.amp, 17)); mb(1) := mb(0); mb(2) := mb(0);
      elsif ad_v = '1' then
        ma(0) := adiff(0); ma(1) := adiff(1); ma(2) := adiff(2);
      else
        if ap_v = '1' then
          ma(0) := resize(ayr, 14); ma(1) := resize(ayi, 14);
          if ap_axis = '1' then mb(0) := to_signed(-ap.cy, 17); else mb(0) := to_signed(ap.cx, 17); end if;
          mb(1) := to_signed(ap.cy, 17);
        end if;
        if aq1_v = '1' then ma(2) := adiff(3); elsif aq2_v = '1' and bps = 5 then ma(2) := adiff(4); end if;
      end if;
      d4 <= d3; e4 <= e3; for i in 0 to 2 loop p4(i) <= ma(i) * mb(i); end loop;
      d5 <= d4; e5 <= e4; for i in 0 to 2 loop s5(i) <= sat6(p4(i)); end loop;
      ------------------------------------------ out, one soft bit per clock
      if d5 = '1' then fifo(to_integer(wp)) <= e5 & std_logic_vector(s5(0)) & std_logic_vector(s5(1)) & std_logic_vector(s5(2)) & "000000000000"; wp <= wp + 1;
      elsif aq2_v = '1' and bps = 4 then fifo(to_integer(wp)) <= atr_2 & std_logic_vector(asat(0)) & std_logic_vector(asat(1)) & std_logic_vector(asat(2)) & std_logic_vector(sat6(p4(2))) & "000000"; wp <= wp + 1;
      elsif aq3_v = '1' then fifo(to_integer(wp)) <= atr_3 & std_logic_vector(asat(0)) & std_logic_vector(asat(1)) & std_logic_vector(asat(2)) & std_logic_vector(asat(3)) & std_logic_vector(sat6(p4(2))); wp <= wp + 1; end if;
      n_used := used; if d5 = '1' or (aq2_v = '1' and bps = 4) or aq3_v = '1' then n_used := n_used + 1; end if;
      if have = '0' or take = '1' then
        have <= '0'; if used /= 0 then o <= fifo(to_integer(rp)); rp <= rp + 1; have <= '1'; oc <= 0; n_used := n_used - 1; end if;
      elsif m_ready = '1' then oc <= oc + 1; end if;
      used <= n_used;
      n_fly := flying; if go = '1' then n_fly := n_fly + 1; end if; if (have = '0' or take = '1') and used /= 0 then n_fly := n_fly - 1; end if; flying <= n_fly;
      if rst = '1' then st <= WAITING; qn <= 0; q0v <= '0'; qw <= (others => '0'); qr <= (others => '0'); v1 <= '0'; v2 <= '0'; used <= 0; flying <= 0; have <= '0'; wp <= (others => '0'); rp <= (others => '0'); lost <= '0'; begun <= '0'; d1 <= '0'; d2 <= '0'; d3 <= '0'; d4 <= '0'; d5 <= '0'; bps <= to_unsigned(2, 3); last_oc <= 1; gap <= 0; arun <= '0'; ap_v <= '0'; ap_axis <= '0'; am_v <= '0'; am_axis <= '0'; ae_v <= '0'; au_last <= '0'; ad_v <= '0'; aq1_v <= '0'; aq2_v <= '0'; aq3_v <= '0'; end if;
    end if;
  end process;
  xr <= shift_left(resize(u2.re, 12), 3); xi <= shift_left(resize(u2.im, 12), 3);
  turn_it : entity work.cordic_rot generic map (12, 2) port map (clk, v2, xr, xi, ang2, t2, rv, yr, yi, tr);
  take <= '1' when have = '1' and m_ready = '1' and oc = last_oc else '0';
  m_valid <= have; m_llr <= signed(o(29 downto 24)) when oc = 0 else signed(o(23 downto 18)) when oc = 1 else signed(o(17 downto 12)) when oc = 2 else signed(o(11 downto 6)) when oc = 3 else signed(o(5 downto 0));
  m_first <= '1' when have = '1' and o(31) = '1' and oc = 0 else '0'; m_last <= '1' when have = '1' and o(30) = '1' and oc = last_oc else '0';
end architecture;
