-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Phase and frequency of frames without pilots.  Exact model: np_* in model.cpp.
--   Every data symbol to the power M (4 for QPSK, 8 for 8PSK: angle times M, weight |r|^2 / 32), added up over blocks of 128; the scrambling (quarter turns) falls out by itself.
--   A loop follows the phase from the header on; the phase put out for a block also knows the 12 blocks after it (or, at the end of the frame, the next header: flush).
--   look = 1: the same sums, in pieces of 8192 / M symbols, at 75 frequencies 2**-14 turns per symbol apart, added up until clear: power, and the turn from piece to piece.  best: largest of
--   power + 2 * turn, as far as the turn fits the frequency (odd steps turn by half a turn from piece to piece themselves).
-- Symbols come from the tracker's symbol memory, at its own pace: 26 to 36 clocks each.  One rotator for everything.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_types.all;
entity dvb_blind is
  port (
    clk, rst  : in  std_logic;
    start     : in  std_logic;                                    -- a frame begins; the next eight must stay as they are until its end
    first     : in  unsigned(16 downto 0);                        -- number of its first data symbol
    count     : in  unsigned(14 downto 0);                        -- data symbols
    ang       : in  unsigned(15 downto 0);                        -- phase at the header
    psk8      : in  std_logic;
    fast      : in  std_logic;                                    -- strong signal: smoother forgets faster
    look      : in  std_logic;
    n         : in  unsigned(16 downto 0);                        -- symbols in the memory so far
    rd        : out std_logic; rd_ok : in std_logic; rd_addr : out unsigned(10 downto 0); q : in cpx9_t;
    o_valid   : out std_logic; o_next : in std_logic;             -- phase in the middle of a block
    o_ang     : out unsigned(15 downto 0);
    o_blk     : out unsigned(7 downto 0);
    o_half    : out unsigned(6 downto 0);                         -- half its length
    o_last    : out std_logic;                                    -- last one of the flush
    rest      : out std_logic;                                    -- nothing to do until the next symbol
    done      : out std_logic;                                    -- all symbols of the frame have been worked in
    abort     : in  std_logic;                                    -- stop this frame immediately (symbol memory overran)
    over      : out std_logic;                                    -- symbol memory is about to overwrite pos
    flush     : in  std_logic; corr : in signed(24 downto 0);     -- then: put out the last 12 blocks; corr: what the next header says
    phase     : out signed(31 downto 0);                          -- of the loop, 2**24 = one turn, with whole turns
    agree     : out signed(29 downto 0);                          -- how much the symbols of the frame pointed where the loop was before they came; noise alone: about 0
    clear     : in  std_logic;
    pieces, weight : out unsigned(7 downto 0);                    -- weight: (pieces + 2 * pairs of pieces + 2) / 3
    sum       : out unsigned(46 downto 0); best : out unsigned(42 downto 0); bin : out unsigned(6 downto 0); lag_r, lag_i : out signed(41 downto 0));
end entity;
architecture rtl of dvb_blind is
  constant NK : natural := 12;
  -- symbols
  type a_t is (A_IDLE, A_PRE, A_ASK, A_Q, A_ANG, A_TURN); signal ast : a_t := A_IDLE; signal pos : unsigned(16 downto 0); signal avail, a_last, v_start, v_done : std_logic; signal k : unsigned(14 downto 0); signal gap : unsigned(16 downto 0); signal v_ang : unsigned(15 downto 0);
  signal v_re, v_im : signed(17 downto 0); signal s2r, s2i : signed(17 downto 0); signal pw : unsigned(12 downto 0); signal settle : unsigned(5 downto 0); signal pre : unsigned(1 downto 0);
  signal f_b0, f_b1, f_s0, f_s1, e_blk, e_sub, e_go : std_logic; signal f_j : unsigned(5 downto 0); signal f_bank, f_head : std_logic; signal g_b0, g_b1, g_s0, g_s1, g_bank, g_head, e_bank, e_head : std_logic; signal g_j : unsigned(5 downto 0);      -- g: of the symbol in the rotator
  signal vr, vi, wr, wi, br, bi : signed(20 downto 0); signal full : std_logic;
  -- rotator: 1 symbol, 2 block, 3 search
  signal t_v, m_v, inrot : std_logic; signal t_re, t_im : signed(20 downto 0); signal t_ang : unsigned(15 downto 0); signal t_tag, m_tag : std_logic_vector(1 downto 0); signal m_re, m_im : signed(21 downto 0); signal rq_a, rq_l, rq_s : std_logic;
  -- loop and smoother
  type l_t is (L_IDLE, L_ROT, L_WAIT, L_S1, L_S2, L_S3, L_S4, L_SUM, L_RD, L_ADD, L_SUB, L_OUT, L_OUT2, L_ACK); signal lst : l_t := L_IDLE; signal ph : signed(31 downto 0); signal df : signed(16 downto 0); signal step, dq : signed(20 downto 0); signal u24 : signed(26 downto 0);
  signal blk, b, j : unsigned(7 downto 0); signal acc, acc0 : signed(26 downto 0); signal fl, ov, lastone : std_logic; signal pq : unsigned(23 downto 0);
  type phf_t is array (0 to 15) of unsigned(23 downto 0); signal phf : phf_t := (others => (others => '0')); type dph_t is array (0 to 15) of signed(20 downto 0); signal dph : dph_t := (others => (others => '0'));
  -- search
  type va_t is array (0 to 127) of std_logic_vector(41 downto 0); signal va : va_t := (others => (others => '0')); signal sq : std_logic_vector(41 downto 0); signal sq_v, adv, s_run, s_busy, s_bank, zero, head : std_logic; signal sq_a, sa, inc : unsigned(15 downto 0); signal sj, oj : unsigned(5 downto 0); signal sb, ob : unsigned(6 downto 0);
  signal ur, ui : signed(27 downto 0); signal cr, ci, lur, lui, pa, pb : signed(15 downto 0); signal u_end : std_logic; signal mc : natural range 0 to 16; signal p, p2 : signed(31 downto 0); signal sc : unsigned(39 downto 0); signal lr, li : signed(41 downto 0); signal np : unsigned(7 downto 0);
  signal s_sum : unsigned(46 downto 0); signal s_best, val : unsigned(42 downto 0); signal wq : unsigned(7 downto 0); signal wr3 : natural range 0 to 2; signal ag : signed(29 downto 0); signal rr, ri, rx, ry, rw : signed(42 downto 0); signal rneg : std_logic; signal s_bin : unsigned(6 downto 0);
  type m32_t is array (0 to 127) of std_logic_vector(31 downto 0); type m40_t is array (0 to 127) of std_logic_vector(39 downto 0); type m42_t is array (0 to 127) of std_logic_vector(41 downto 0);
  signal mul : m32_t := (others => (others => '0')); signal msc : m40_t := (others => (others => '0')); signal mlr, mli : m42_t := (others => (others => '0')); signal qul : std_logic_vector(31 downto 0); signal qsc : std_logic_vector(39 downto 0); signal qlr, qli : std_logic_vector(41 downto 0); signal m_we : std_logic;
  function lim16(x : signed(27 downto 0)) return signed is variable t : signed(27 downto 0); begin t := shift_right(x, 6); if t > 32767 then return to_signed(32767, 16); elsif t < -32768 then return to_signed(-32768, 16); else return t(15 downto 0); end if; end;
begin
  phase <= ph; pieces <= np; weight <= wq; agree <= ag; sum <= s_sum; best <= s_best; bin <= s_bin; o_valid <= ov; o_last <= lastone;
  over <= '1' when ast /= A_IDLE and ast /= A_PRE and gap(16) = '0' and gap >= 2040 else '0';
  ------------------------------------------------------------ symbols one by one: angle, times M, weight
  rd <= '1' when ast = A_ASK and avail = '1' else '0'; rd_addr <= pos(10 downto 0);
  v_start <= '1' when ast = A_Q else '0'; v_re <= shift_left(resize(q.re, 18), 8); v_im <= shift_left(resize(q.im, 18), 8);
  vec : entity work.cordic_vec generic map (18) port map (clk, rst, v_start, v_re, v_im, v_done, v_ang);
  rq_a <= '1' when ast = A_TURN and inrot = '0' and not (full = '1' and f_b1 = '1') else '0';      -- inrot: the g_ marks still belong to the symbol before.  Only matters after a symbol that is exactly 0: cordic_vec needs 3 clocks for it instead of 21 and more
  process (clk) begin
    if rising_edge(clk) then
      gap <= n - pos; avail <= '0'; if gap /= 0 and gap(16) = '0' then avail <= '1'; end if;
      a_last <= '0'; if k = count - 1 then a_last <= '1'; end if;
      if ast = A_Q then s2r <= q.re * q.re; s2i <= q.im * q.im; end if; pw <= resize(shift_right(unsigned(s2r) + unsigned(s2i), 5), 13);
      done <= '0'; rest <= '0'; if settle = 0 and full = '0' and lst = L_IDLE and s_busy = '0' and start = '0' then rest <= '1'; if ast = A_IDLE then done <= '1'; end if; end if;
      if ast /= A_IDLE and not (ast = A_ASK and gap = 0) then settle <= (others => '1'); elsif settle /= 0 then settle <= settle - 1; end if;
      case ast is
        when A_IDLE => null;
        when A_PRE => pre <= pre + 1; if pre = 3 then ast <= A_ASK; end if;          -- until avail and a_last are right
        when A_ASK => if avail = '1' and rd_ok = '1' then ast <= A_Q; end if;
        when A_Q => ast <= A_ANG;
          -- where the symbol belongs: first / last of its block, of its part (128 / M symbols), of its piece (64 parts)
          f_b0 <= '0'; if k(6 downto 0) = 0 then f_b0 <= '1'; end if; f_b1 <= '0'; if k(6 downto 0) = 127 or a_last = '1' then f_b1 <= '1'; end if;
          f_s0 <= '0'; f_s1 <= '0'; f_head <= '0';
          if psk8 = '1' then if k(3 downto 0) = 0 then f_s0 <= '1'; elsif k(3 downto 0) = 15 then f_s1 <= '1'; end if; f_j <= k(9 downto 4); f_bank <= k(10); if k(14 downto 10) = 0 then f_head <= '1'; end if;
          else if k(4 downto 0) = 0 then f_s0 <= '1'; elsif k(4 downto 0) = 31 then f_s1 <= '1'; end if; f_j <= k(10 downto 5); f_bank <= k(11); if k(14 downto 11) = 0 then f_head <= '1'; end if; end if;
        when A_ANG => if v_done = '1' then ast <= A_TURN; end if;
        when A_TURN => if rq_a = '1' then g_b0 <= f_b0; g_b1 <= f_b1; g_s0 <= f_s0; g_s1 <= f_s1; g_j <= f_j; g_bank <= f_bank; g_head <= f_head; k <= k + 1; pos <= pos + 1; pre <= "00"; if a_last = '1' then ast <= A_IDLE; else ast <= A_PRE; end if; end if;
      end case;
      if start = '1' then ast <= A_PRE; pre <= "00"; pos <= first; k <= (others => '0'); end if;
      if rst = '1' or abort = '1' then ast <= A_IDLE; settle <= (others => '0'); g_b1 <= '0'; g_s1 <= '0'; pos <= (others => '0'); gap <= (others => '0'); end if;
    end if;
  end process;
  ------------------------------------------------------------ the rotator and who may use it
  rq_l <= '1' when lst = L_ROT else '0'; rq_s <= sq_v; adv <= '1' when sq_v = '0' or (rq_a = '0' and rq_l = '0') else '0';
  process (clk) variable t : unsigned(23 downto 0); variable a : unsigned(15 downto 0); begin
    if rising_edge(clk) then
      t_v <= rq_a or rq_l or rq_s; if rq_a = '1' then inrot <= '1'; elsif m_v = '1' and m_tag = "01" then inrot <= '0'; end if;
      if rq_a = '1' then t_tag <= "01"; t_re <= signed(resize(pw, 21)); t_im <= (others => '0'); if psk8 = '1' then t_ang <= shift_left(v_ang, 3); else t_ang <= shift_left(v_ang, 2); end if;
      elsif rq_l = '1' then t_tag <= "10"; t_re <= br; t_im <= bi; t := unsigned(ph(23 downto 0)) + 128; a := t(23 downto 8); if psk8 = '1' then a := shift_left(a, 3); else a := shift_left(a, 2); end if; t_ang <= not a + 1;
      else t_tag <= "11"; t_re <= signed(sq(41 downto 21)); t_im <= signed(sq(20 downto 0)); t_ang <= sq_a; end if;
      if rst = '1' then t_v <= '0'; inrot <= '0'; end if;
    end if;
  end process;
  turn : entity work.cordic_rot generic map (21, 2) port map (clk, t_v, t_re, t_im, t_ang, t_tag, m_v, m_re, m_im, m_tag);
  ------------------------------------------------------------ sums over a block and over a part
  process (clk) begin
    if rising_edge(clk) then
      e_blk <= '0'; e_sub <= '0'; e_go <= '0';
      if m_v = '1' and m_tag = "01" then
        if g_b0 = '1' then vr <= m_re(20 downto 0); vi <= m_im(20 downto 0); else vr <= vr + m_re(20 downto 0); vi <= vi + m_im(20 downto 0); end if; e_blk <= g_b1;
        if g_s0 = '1' then wr <= m_re(20 downto 0); wi <= m_im(20 downto 0); else wr <= wr + m_re(20 downto 0); wi <= wi + m_im(20 downto 0); end if; e_sub <= g_s1 and look;
      end if;
      if e_blk = '1' then br <= vr; bi <= vi; full <= '1'; elsif lst = L_S4 then full <= '0'; end if;
      if e_sub = '1' then va(to_integer(g_bank & g_j)) <= std_logic_vector(wr) & std_logic_vector(wi); e_bank <= g_bank; e_head <= g_head; if g_j = 63 then e_go <= '1'; end if; end if;      -- e_: one clock later g_ may belong to the next symbol
      if rst = '1' or start = '1' or abort = '1' then full <= '0'; e_blk <= '0'; e_sub <= '0'; e_go <= '0'; end if;
    end if;
  end process;
  ------------------------------------------------------------ loop, and smoother over the blocks behind
  process (clk) variable t : signed(27 downto 0); variable s : signed(20 downto 0); variable x : signed(17 downto 0); variable y : unsigned(23 downto 0); variable m : signed(20 downto 0); begin
    if rising_edge(clk) then
      dq <= dph(to_integer(j(3 downto 0))); pq <= phf(to_integer(b(3 downto 0)));
      case lst is
        when L_IDLE => fl <= '0'; lastone <= '0'; acc <= (others => '0'); acc0 <= resize(corr, 27);
          if flush = '1' then fl <= '1'; acc <= resize(corr, 27); if blk > NK then b <= blk - NK; else b <= (others => '0'); end if; lst <= L_SUM; elsif full = '1' then lst <= L_ROT; end if;
        when L_ROT => if rq_a = '0' then lst <= L_WAIT; end if;
        when L_WAIT => if m_v = '1' and m_tag = "10" then ag <= ag + m_re; u24 <= shift_left(resize(m_im, 27), 4) + shift_left(resize(m_im, 27), 3); lst <= L_S1; end if;
        when L_S1 => if psk8 = '1' then m := to_signed(524287, 21); else m := to_signed(1048575, 21); end if;
          if u24 > m then step <= m; elsif u24 < -resize(m, 22) - 1 then step <= not m; else step <= u24(20 downto 0); end if; lst <= L_S2;
        when L_S2 => s := shift_right(step + 32, 6); if step > 1048543 then s := to_signed(16384, 21); end if; x := resize(df, 18) + resize(s, 18); if x > 39999 then df <= to_signed(39999, 17); elsif x < -40000 then df <= to_signed(-40000, 17); else df <= x(16 downto 0); end if; lst <= L_S3;
        when L_S3 => ph <= ph + resize(step, 32) + resize(df, 32); lst <= L_S4;
        when L_S4 => phf(to_integer(blk(3 downto 0))) <= unsigned(ph(23 downto 0)); dph(to_integer(blk(3 downto 0))) <= step; blk <= blk + 1; b <= blk - NK; if blk >= NK then lst <= L_SUM; else lst <= L_IDLE; end if;
        when L_SUM => if blk - 1 - b > NK then j <= b + NK; else j <= blk - 1; end if; if b = blk - 1 then lst <= L_OUT; else lst <= L_RD; end if;
        when L_RD => lst <= L_ADD;
        when L_ADD => acc <= acc + dq; j <= j - 1; lst <= L_SUB;
        when L_SUB =>
          if fast = '1' then acc <= acc + (not shift_right(acc, 3)) + (to_signed(0, 26) & not acc(2));
          else acc <= acc + (not shift_right(acc, 4)) + (to_signed(0, 26) & not acc(3)); end if;
          if j = b then lst <= L_OUT; else lst <= L_RD; end if;
        when L_OUT => lst <= L_OUT2;
        when L_OUT2 => y := pq + unsigned(acc(23 downto 0)) + 128; o_ang <= y(23 downto 8); o_blk <= b; o_half <= to_unsigned(64, 7); if b = count(14 downto 7) then o_half <= '0' & count(6 downto 1); end if;
          lastone <= '0'; if fl = '1' and b = blk - 1 then lastone <= '1'; end if; ov <= '1'; lst <= L_ACK;
        when L_ACK => if o_next = '1' then ov <= '0'; acc <= acc0; b <= b + 1; if fl = '1' and lastone = '0' then lst <= L_SUM; else lst <= L_IDLE; end if; end if;
      end case;
      if start = '1' then lst <= L_IDLE; ov <= '0'; blk <= (others => '0'); ag <= (others => '0'); df <= (others => '0'); ph <= signed(resize(ang & x"00", 32)); end if;
      if rst = '1' or abort = '1' then lst <= L_IDLE; ov <= '0'; fl <= '0'; end if;
    end if;
  end process;
  ------------------------------------------------------------ search: 75 frequencies over the last piece; its parts are in one half of va while the other half fills
  process (clk) begin if rising_edge(clk) then if adv = '1' then sq <= va(to_integer(s_bank & sj)); end if; end if; end process;
  process (clk) begin
    if rising_edge(clk) then
      qul <= mul(to_integer(ob)); qsc <= msc(to_integer(ob)); qlr <= mlr(to_integer(ob)); qli <= mli(to_integer(ob));
      if m_we = '1' then mul(to_integer(ob)) <= std_logic_vector(cr) & std_logic_vector(ci); msc(to_integer(ob)) <= std_logic_vector(sc); mlr(to_integer(ob)) <= std_logic_vector(lr); mli(to_integer(ob)) <= std_logic_vector(li); end if;
    end if;
  end process;
  m_we <= '1' when mc = 10 else '0'; lur <= signed(qul(31 downto 16)); lui <= signed(qul(15 downto 0));
  process (clk) begin
    if rising_edge(clk) then
      if adv = '1' then
        sq_v <= s_run; sq_a <= sa;
        if s_run = '1' then
          sj <= sj + 1; sa <= sa + inc; if sj = 63 then sa <= (others => '0'); inc <= inc - 512; sb <= sb + 1; if sb = 74 then s_run <= '0'; end if; end if; end if;
      end if;
      u_end <= '0';
      if m_v = '1' and m_tag = "11" then oj <= oj + 1; if oj = 0 then ur <= resize(m_re, 28); ui <= resize(m_im, 28); else ur <= ur + m_re; ui <= ui + m_im; end if; if oj = 63 then u_end <= '1'; end if; end if;
      -- score = score + |u|^2; lag = lag + u * conj(u of the piece before)
      p <= pa * pb; p2 <= p; if mc /= 0 and mc /= 16 then mc <= mc + 1; end if;
      case mc is
        when 0 => if u_end = '1' then cr <= lim16(ur); ci <= lim16(ui); mc <= 1; end if;
        when 1 => pa <= cr; pb <= cr; sc <= unsigned(qsc); lr <= signed(qlr); li <= signed(qli); if zero = '1' then sc <= (others => '0'); lr <= (others => '0'); li <= (others => '0'); end if;
        when 2 => pa <= ci; pb <= ci;
        when 3 => pa <= cr; pb <= lur;
        when 4 => pa <= ci; pb <= lui; sc <= sc + unsigned(p2);
        when 5 => pa <= ci; pb <= lur; sc <= sc + unsigned(p2);
        when 6 => pa <= cr; pb <= lui; if head = '0' then lr <= lr + p2; end if;
        when 7 => if head = '0' then lr <= lr + p2; end if;
        when 8 => if head = '0' then li <= li + p2; end if;
        when 9 => if head = '0' then li <= li - p2; end if;
        when 10 => s_sum <= s_sum + sc; if ob(0) = '1' then rr <= resize(lr, 43); else rr <= -resize(lr, 43); end if; ri <= abs(resize(li, 43));
        when 11 => rneg <= rr(42); if rr > ri then rx <= rr; ry <= ri; else rx <= ri; ry <= rr; end if;
        when 12 => rw <= rx - shift_right(rx + 7, 3) + shift_right(ry, 1);                                 -- length, 3 % at most off
        when 13 => if rneg = '1' then rw <= (others => '0'); elsif rx > rw then rw <= rx; end if;
        when 14 => val <= resize(sc, 43) + shift_left(unsigned(rw), 1);
        when 15 => if ob = 0 or val > s_best then s_best <= val; s_bin <= ob; lag_r <= lr; lag_i <= li; end if;
        when 16 => mc <= 0; ob <= ob + 1;
          if ob = 74 then s_busy <= '0'; np <= np + 1; if head = '0' or wr3 = 2 then wq <= wq + 1; end if; if head = '1' then if wr3 = 2 then wr3 <= 0; else wr3 <= wr3 + 1; end if; end if; end if;
      end case;
      if e_go = '1' then s_run <= '1'; s_busy <= '1'; s_bank <= e_bank; head <= e_head; zero <= '0'; if np = 0 then zero <= '1'; end if; sj <= (others => '0'); oj <= (others => '0'); sb <= (others => '0'); ob <= (others => '0'); sa <= (others => '0'); inc <= to_unsigned(18944, 16); s_sum <= (others => '0'); end if;
      if clear = '1' then np <= (others => '0'); wq <= (others => '0'); wr3 <= 2; end if;
      if abort = '1' then s_run <= '0'; s_busy <= '0'; sq_v <= '0'; mc <= 0; u_end <= '0'; end if;
      if rst = '1' then s_run <= '0'; s_busy <= '0'; sq_v <= '0'; mc <= 0; np <= (others => '0'); wq <= (others => '0'); wr3 <= 2; u_end <= '0'; end if;
    end if;
  end process;
end architecture;
