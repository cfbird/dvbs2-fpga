-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- LDPC decoder for DVB-S2 / S2X: layered offset min-sum, P checks at a time, integer arithmetic (6-bit input, 9-bit totals, 5-bit message size + sign).
--
-- A layer is 360 checks; each of its connections is one group of 360 bits, rotated.  Every connection takes S = 360 / P clocks, and every layer is gone through twice:
--   pass 1 reads the bit totals, takes off what this layer said last time, and collects smallest, second smallest, whose it is, and the sign product;
--   pass 2 reads the totals again and adds (new message - old message).  Because only the change is added, a bit group used twice by a layer (DVB-S2 has such layers) comes out right.
-- The order of the connections (gen_pkg.py) keeps a group from being read again before it has been written back, so there are no pauses: 2 * S * connections clocks per iteration.
-- It stops as soon as every layer in turn was found right with no bit changing.  Exact model: model.py.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.ldpc_dec_pkg.all;
entity ldpc_dec is
  generic (P : positive := 18; APSK : boolean := true);           -- lanes (divides 360, 9 to 40); APSK: 16APSK (4 cols) and 32APSK (5 cols) bit orders
  port (
    clk, rst  : in  std_logic;
    -- frame of soft bits in transmission order, positive = 0; code and max_iter are taken when s_valid rises for the first one
    code      : in  unsigned(5 downto 0);                         -- place in CODES; a number not in there gives some other code, so check it before
    max_iter  : in  unsigned(5 downto 0);                         -- 0 counts as 1
    s_valid   : in  std_logic;
    s_ready   : out std_logic;
    s_llr     : in  signed(5 downto 0);
    -- information bits (the BCH code word), first bit = bit 7
    m_valid   : out std_logic;
    m_ready   : in  std_logic;
    m_last    : out std_logic;
    m_data    : out std_logic_vector(7 downto 0);
    m_ok      : out std_logic;                                    -- every check of this frame holds
    m_iter    : out unsigned(5 downto 0);                         -- iterations used
    m_code    : out unsigned(5 downto 0);                         -- the frame's code number
    bps       : in  unsigned(2 downto 0) := to_unsigned(2, 3);    -- taken with code: bits per symbol (2..5); 3 = 8PSK (three thirds, with code order), 4 = 16APSK (four quarters), 5 = 32APSK (five fifths)
    hurry     : in  std_logic := '0');                            -- stop after the iteration that is running
end entity;
architecture rtl of ldpc_dec is
  constant S : positive := 360 / P;
  constant ADDRS : positive := MAX_GROUPS * S;
  constant TW : positive := 9;                                    -- bits of a total.  With 8 the short codes 3/5 to 5/6 lose a frame now and then far above their threshold: a total that was cut off comes out wrong when the old message is taken off again
  constant TMAX : positive := 2 ** (TW - 1) - 1;
  subtype lane_t is natural range 0 to P - 1;
  subtype word_t is natural range 0 to S - 1;
  subtype addr_t is natural range 0 to ADDRS - 1;

  -- connection table, shift split into words and lanes
  type edge_t is record group_no : natural range 0 to MAX_GROUPS - 1; sw : word_t; sp : lane_t; wrap, last : std_logic; end record;
  function bits(n : natural) return natural is variable b : natural := 0; begin while 2 ** b <= n loop b := b + 1; end loop; return b; end;
  constant GB : natural := bits(MAX_GROUPS - 1); constant WB : natural := bits(S - 1); constant LB : natural := bits(P - 1); constant EB : natural := GB + WB + LB + 2;
  constant AB : natural := bits(EDGE_ROM'length - 1);
  constant ROM_SIZE : positive := 2 ** AB;
  type rom_t is array (0 to ROM_SIZE - 1) of std_logic_vector(EB - 1 downto 0);
  function make_rom return rom_t is variable r : rom_t := (others => (others => '0')); variable x, sh : natural; begin
    for i in EDGE_ROM'range loop
      x := EDGE_ROM(i); sh := (x / 4) mod 360;
      r(i) := std_logic_vector(to_unsigned(x / 1440, GB)) & std_logic_vector(to_unsigned(sh / P, WB)) & std_logic_vector(to_unsigned(sh mod P, LB)) & std_logic_vector(to_unsigned(x mod 4, 2));
    end loop; return r; end;
  constant ROM : rom_t := make_rom;
  signal rom_q : std_logic_vector(EB - 1 downto 0) := (others => '0');
  signal rom_last : std_logic := '0';
  signal e1 : edge_t;

  -- control, one entry per pipeline stage
  type ctl_t is record v, pass2, first, last, wrap : std_logic; j : natural range 0 to 31; t : word_t; lb : natural range 0 to MAX_LAYERS * S - 1; sb : natural range 0 to MAX_EDGES * S - 1; end record;
  constant IDLE : ctl_t := ('0', '0', '0', '0', '0', 0, 0, 0, 0);
  type ctls_t is array (natural range <>) of ctl_t;
  signal c0 : ctl_t; signal c : ctls_t(1 to 11) := (others => IDLE);
  attribute altera_attribute : string; attribute altera_attribute of c : signal is "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF";      -- Quartus: not into memory, too slow

  type state_t is (WAITING, LOOKUP, LOAD, RUN, DRAIN, UNLOAD);
  signal state : state_t := WAITING;
  signal cd : code_t; signal ci : natural range 0 to CODES'length - 1; signal maxit, iter : unsigned(5 downto 0);
  signal e, e0 : natural range 0 to EDGE_ROM'length; signal j : natural range 0 to 31; signal t : word_t; signal pass2, first : std_logic;
  signal lbase : natural range 0 to MAX_LAYERS * S; signal sbase, sbase0 : natural range 0 to MAX_EDGES * S; signal layer : natural range 0 to MAX_LAYERS;
  signal drain_n : natural range 0 to 15;
  signal ok, stop : std_logic;

  -- bit totals
  type app_t is array (0 to P - 1) of signed(TW - 1 downto 0);
  type addrs_t is array (0 to P - 1) of addr_t;
  signal ra, wa : addrs_t := (others => 0); signal we : std_logic_vector(0 to P - 1) := (others => '0');
  signal raw, wd, x5, a6, a7, a8, ap9, y10 : app_t;
  type sps_t is array (natural range <>) of lane_t; signal sp : sps_t(2 to 10) := (others => 0);
  constant QMAX : natural := (P - 1) / 4;
  subtype q_t is natural range 0 to QMAX; subtype r_t is natural range 0 to 3;
  type qs_t is array (natural range <>) of q_t; type rs_t is array (natural range <>) of r_t;
  signal sp_q : qs_t(2 to 4) := (others => 0); signal sp_r : rs_t(2 to 5) := (others => 0);
  signal spi_q : qs_t(2 to 9) := (others => 0); signal spi_r : rs_t(2 to 10) := (others => 0);
  type ads_t is array (natural range <>) of addr_t; signal ad0, ad1 : ads_t(3 to 10) := (others => 0);
  signal gbase : natural range 0 to (MAX_GROUPS - 1) * S; signal w0, w1 : word_t;

  -- messages: sizes of a layer (smallest, second, whose), sign of each connection
  signal mag_q, mag_d : std_logic_vector(15 * P - 1 downto 0); signal mag_ra, mag_a6, mag_wa : natural range 0 to MAX_LAYERS * S - 1; signal mag_we : std_logic := '0';
  signal sgn_q, sgn_d : std_logic_vector(P - 1 downto 0); signal sgn_ra, sgn_a6, sgn_wa : natural range 0 to MAX_EDGES * S - 1; signal sgn_we : std_logic := '0';
  signal v2c_q, v2c_d : std_logic_vector(P - 1 downto 0); signal v2c_ra, v2c_wa : natural range 0 to 32 * 2 ** WB - 1; signal v2c_we : std_logic;
  type msg_t is array (0 to P - 1) of signed(5 downto 0); signal old7, new7 : msg_t;
  type dif_t is array (0 to P - 1) of signed(TW downto 0); signal d8 : dif_t;
  type size_t is array (0 to P - 1) of unsigned(4 downto 0); signal mag9 : size_t;
  signal sg9, hb9, fl9 : std_logic_vector(0 to P - 1);

  -- collected minima of the layer: a delay line of exactly S clocks, so the entry for the same check comes round when its next connection does
  type col_t is record m1, m2, k : unsigned(4 downto 0); sg, syn : std_logic; end record;
  type cols_t is array (0 to P - 1) of col_t;
  type line_t is array (0 to S - 1) of cols_t; signal line : line_t;
  signal fl10, dirty : std_logic; signal clean : natural range 0 to MAX_LAYERS;

  -- loading and unloading
  -- a place in the frame: parity part, lane, address, for parity also word and layer
  function sel_pos(cond : boolean; a, b : positive) return positive is begin if cond then return a; else return b; end if; end;
  constant NCOLS : positive := sel_pos(APSK, 5, 3);
  type place_t is record par : std_logic; lane : lane_t; addr : natural range 0 to ADDRS + S; w : word_t; l : natural range 0 to MAX_LAYERS; end record;
  type places_t is array (natural range <>) of place_t;
  function place(c : code_t; part, cols : natural) return place_t is variable i, q : natural; begin      -- where each column of the frame begins
    i := part * (c.info + c.layers) * (360 / cols); if i < c.info * 360 then return ('0', i mod P, i / P, 0, 0); end if;
    i := i - c.info * 360; q := i / c.layers; return ('1', q mod P, c.info * S + (i mod c.layers) * S + q / P, q / P, i mod c.layers); end;
  function places(part, cols : natural) return places_t is variable r : places_t(CODES'range); begin for i in CODES'range loop r(i) := place(CODES(i), part, cols); end loop; return r; end;
  constant THIRD1 : places_t(CODES'range) := places(1, 3); constant THIRD2 : places_t(CODES'range) := places(2, 3);
  constant FOURTH1 : places_t(CODES'range) := places(1, 4); constant FOURTH2 : places_t(CODES'range) := places(2, 4); constant FOURTH3 : places_t(CODES'range) := places(3, 4);
  constant FIFTH1 : places_t(CODES'range) := places(1, 5); constant FIFTH2 : places_t(CODES'range) := places(2, 5); constant FIFTH3 : places_t(CODES'range) := places(3, 5); constant FIFTH4 : places_t(CODES'range) := places(4, 5);
  type addr_tab_t is array (CODES'range) of natural range 0 to ADDRS;
  type byte_tab_t is array (CODES'range) of natural range 0 to MAX_GROUPS * 45;
  type bit_tab_t  is array (CODES'range) of natural range 0 to 64800;
  function make_info_s return addr_tab_t is variable r : addr_tab_t; begin for i in CODES'range loop r(i) := CODES(i).info * S; end loop; return r; end;
  function make_info_45 return byte_tab_t is variable r : byte_tab_t; begin for i in CODES'range loop r(i) := CODES(i).info * 45; end loop; return r; end;
  function make_frame_n return bit_tab_t is variable r : bit_tab_t; begin for i in CODES'range loop r(i) := (CODES(i).info + CODES(i).layers) * 360; end loop; return r; end;
  constant INFO_S_TAB : addr_tab_t := make_info_s; constant INFO_45_TAB : byte_tab_t := make_info_45; constant FRAME_N_TAB : bit_tab_t := make_frame_n;
  signal info_s, info_sm1 : natural range 0 to ADDRS; signal info_sp1 : natural range 0 to ADDRS + 1; signal info_45 : natural range 0 to MAX_GROUPS * 45; signal layers_m1 : natural range 0 to MAX_LAYERS - 1;
  signal ld : places_t(0 to 4); signal lc : natural range 0 to NCOLS - 1; signal bp : natural range 2 to NCOLS; signal ld_left : natural range 0 to 64800;
  signal ul_addr : natural range 0 to ADDRS; signal ul_v : std_logic_vector(1 to 3); signal ul_busy : std_logic; signal sh : std_logic_vector(P + 6 downto 0); signal cnt : natural range 0 to P + 7; signal left : natural range 0 to MAX_GROUPS * 45;
  signal m_valid_i : std_logic;

  function mul_s(x : natural) return natural is begin             -- every valid S = 360 / P (9..40) is a single shift-add/sub: 0 DSPs
    case S is
      when  9 => return x * 8 + x;       when 10 => return x * 8 + x * 2;
      when 12 => return x * 8 + x * 4;   when 15 => return x * 16 - x;
      when 18 => return x * 16 + x * 2;  when 20 => return x * 16 + x * 4;
      when 24 => return x * 16 + x * 8;  when 30 => return x * 32 - x * 2;
      when 36 => return x * 32 + x * 4;  when 40 => return x * 32 + x * 8;
      when others => return x * S;
    end case;
  end;
  function rot4(v : app_t; l : lane_t; q : q_t) return signed is variable r : signed(TW - 1 downto 0) := v(l); begin
    for k in 0 to QMAX loop if q = k then r := v((l + 4 * k) mod P); end if; end loop; return r; end;
  function rot1(v : app_t; l : lane_t; r : r_t) return signed is begin
    case r is when 0 => return v(l); when 1 => return v((l + 1) mod P); when 2 => return v((l + 2) mod P); when others => return v((l + 3) mod P); end case; end;
  function code_no(c : unsigned; m : positive) return natural is variable r : natural := to_integer(c); begin for i in 1 to 63 / m loop if r >= m then r := r - m; end if; end loop; return r; end;      -- c mod m for any 6-bit c
  function wrap1(x : natural; m : positive) return natural is begin if x >= m then return x - m; else return x; end if; end;
  function less1(m : unsigned(4 downto 0)) return unsigned is begin if m = 0 then return m; else return m - 1; end if; end;
  function signed_msg(neg : std_logic; m : unsigned(4 downto 0)) return signed is variable r : signed(5 downto 0); begin r := signed('0' & m); if neg = '1' then r := -r; end if; return r; end;
begin
  assert 360 mod P = 0 and S > 8 and P > 8 report "P must divide 360 and be 9 to 40" severity failure;
  s_ready <= '1' when state = LOAD else '0';
  m_valid_i <= '1' when cnt >= 8 else '0'; m_valid <= m_valid_i; m_data <= sh(P + 6 downto P - 1); m_last <= '1' when left = 1 and cnt >= 8 else '0'; m_ok <= ok; m_iter <= iter; m_code <= to_unsigned(ci, 6);

  ---------------------------------------------------------------- control
  c0 <= ('1', pass2, first, '0', '0', j, t, wrap1(lbase, MAX_LAYERS * S), wrap1(sbase, MAX_EDGES * S)) when state = RUN and stop = '0' else IDLE;
  process (clk) variable pl : place_t; begin
    if rising_edge(clk) then
      rom_q <= ROM(e mod 2 ** AB); rom_last <= rom_q(0);
      case state is
        when WAITING => ok <= '0'; ci <= code_no(code, CODES'length);
          if APSK then if bps >= 2 and bps <= 5 then bp <= to_integer(bps); else bp <= 2; end if; elsif bps = 3 then bp <= 3; else bp <= 2; end if;
          maxit <= max_iter; if max_iter = 0 then maxit <= to_unsigned(1, 6); end if; if s_valid = '1' then state <= LOOKUP; end if;
        when LOOKUP  => cd <= CODES(ci); info_s <= INFO_S_TAB(ci); info_sm1 <= INFO_S_TAB(ci) - 1; info_sp1 <= INFO_S_TAB(ci) + 1; info_45 <= INFO_45_TAB(ci); layers_m1 <= CODES(ci).layers - 1; ld(0) <= ('0', 0, 0, 0, 0);
          if APSK then
            if bp = 4 then ld(1) <= FOURTH1(ci); ld(2) <= FOURTH2(ci); ld(3) <= FOURTH3(ci);
            elsif bp = 5 then ld(1) <= FIFTH1(ci); ld(2) <= FIFTH2(ci); ld(3) <= FIFTH3(ci); ld(4) <= FIFTH4(ci);
            else ld(1) <= THIRD1(ci); ld(2) <= THIRD2(ci); end if;
          else ld(1) <= THIRD1(ci); ld(2) <= THIRD2(ci); end if;
          lc <= 0; if bp = 3 and CODES(ci).order = 1 then lc <= 2; elsif bp = 3 and CODES(ci).order = 2 then lc <= 1; end if; ld_left <= FRAME_N_TAB(ci); state <= LOAD;
        when LOAD    =>
          e <= cd.first; e0 <= cd.first; j <= 0; t <= 0; pass2 <= '0'; first <= '1'; lbase <= 0; sbase <= 0; sbase0 <= 0; layer <= 0; iter <= to_unsigned(1, 6);
          if s_valid = '1' then
            pl := ld(lc);
            if pl.par = '0' then                                   -- information: group after group
              if pl.lane < P - 1 then pl.lane := pl.lane + 1; else pl.lane := 0; if pl.addr = info_sm1 then pl.par := '1'; end if; pl.addr := pl.addr + 1; end if;
            elsif pl.l < layers_m1 then pl.l := pl.l + 1; pl.addr := pl.addr + S;      -- parity: bit i of every group, then bit i + 1
            else
              pl.l := 0;
              if pl.lane < P - 1 then pl.lane := pl.lane + 1; pl.addr := info_s + pl.w;
              else pl.lane := 0; if pl.w < S - 1 then pl.addr := info_sp1 + pl.w; pl.w := pl.w + 1; else pl.addr := info_s + pl.w; end if; end if;
            end if;
            ld(lc) <= pl; ld_left <= ld_left - 1; if ld_left = 1 then state <= RUN; end if;
            if bp = 3 then                                         -- 8PSK: 0 1 2, or 2 1 0, or 1 0 2
              if cd.order = 1 then if lc = 0 then lc <= 2; else lc <= lc - 1; end if; elsif cd.order = 2 then if lc = 1 then lc <= 0; elsif lc = 0 then lc <= 2; else lc <= 1; end if; elsif lc = 2 then lc <= 0; else lc <= lc + 1; end if;
            elsif APSK and bp > 3 then                             -- 16APSK (0..3) or 32APSK (0..4)
              if lc = bp - 1 then lc <= 0; else lc <= lc + 1; end if;
            end if;
          end if;
        when RUN     =>
          if t < S - 1 then t <= t + 1;
          else
            t <= 0;
            if rom_last = '0' then e <= e + 1; j <= j + 1; sbase <= sbase + S;
            elsif pass2 = '0' then pass2 <= '1'; e <= e0; j <= 0; sbase <= sbase0;
            else
              pass2 <= '0'; j <= 0;
              if layer < layers_m1 then layer <= layer + 1; e <= e + 1; e0 <= e + 1; sbase <= sbase + S; sbase0 <= sbase + S; lbase <= lbase + S;
              elsif iter = maxit or hurry = '1' then state <= DRAIN; drain_n <= 15;
              else layer <= 0; e <= cd.first; e0 <= cd.first; sbase <= 0; sbase0 <= 0; lbase <= 0; first <= '0'; iter <= iter + 1; end if;
            end if;
          end if;
          if stop = '1' then state <= DRAIN; drain_n <= 15; ok <= '1'; if layer = 0 then iter <= iter - 1; else iter <= iter; end if; end if;      -- found while the next layer is in pass 1, which changes nothing
        when DRAIN   => if stop = '1' then ok <= '1'; end if; if drain_n = 0 then state <= UNLOAD; else drain_n <= drain_n - 1; end if;
        when UNLOAD  => if left = 1 and m_valid_i = '1' and m_ready = '1' then state <= WAITING; end if;
      end case;
      if rst = '1' then state <= WAITING; end if;
    end if;
  end process;
  e1.group_no <= to_integer(unsigned(rom_q(EB - 1 downto EB - GB))); e1.sw <= to_integer(unsigned(rom_q(LB + WB + 1 downto LB + 2))); e1.sp <= to_integer(unsigned(rom_q(LB + 1 downto 2))); e1.wrap <= rom_q(1); e1.last <= rom_q(0);

  process (clk) begin
    if rising_edge(clk) then
      c(1) <= c0; c(2) <= c(1); c(2).last <= e1.last; c(2).wrap <= e1.wrap; for i in 3 to 11 loop c(i) <= c(i - 1); end loop;
      if rst = '1' then for i in 1 to 11 loop c(i).v <= '0'; end loop; end if;
    end if;
  end process;

  ---------------------------------------------------------------- reading the totals: every lane has its own address, then the word is rotated
  process (clk) variable w0v, w1v : natural range 0 to 2 * S; variable sp_inv : lane_t; begin
    if rising_edge(clk) then
      w0v := e1.sw + c(1).t; if w0v >= S then w0 <= w0v - S; else w0 <= w0v; end if;
      w1v := e1.sw + c(1).t + 1; if w1v >= S then w1 <= w1v - S; else w1 <= w1v; end if;
      gbase <= mul_s(e1.group_no);
      sp(2) <= e1.sp; sp_q(2) <= e1.sp / 4; sp_r(2) <= e1.sp mod 4;
      if e1.sp = 0 then sp_inv := 0; else sp_inv := P - e1.sp; end if;
      spi_q(2) <= sp_inv / 4; spi_r(2) <= sp_inv mod 4;
      ad0(3) <= gbase + w0; ad1(3) <= gbase + w1;
      for l in 0 to P - 1 loop
        if state = UNLOAD then ra(l) <= wrap1(ul_addr, ADDRS); elsif l < sp(2) then ra(l) <= gbase + w1; else ra(l) <= gbase + w0; end if;
      end loop;
      sp(3 to 10) <= sp(2 to 9); sp_q(3 to 4) <= sp_q(2 to 3); sp_r(3 to 5) <= sp_r(2 to 4);
      spi_q(3 to 9) <= spi_q(2 to 8); spi_r(3 to 10) <= spi_r(2 to 9);
      ad0(4 to 10) <= ad0(3 to 9); ad1(4 to 10) <= ad1(3 to 9);
      for l in 0 to P - 1 loop
        x5(l) <= rot4(raw, l, sp_q(4)); a6(l) <= rot1(x5, l, sp_r(5));
      end loop;
    end if;
  end process;
  lanes : for l in 0 to P - 1 generate
    signal q : std_logic_vector(TW - 1 downto 0);
  begin
    ram : entity work.ldpc_ram generic map (ADDRS, TW) port map (clk, we(l), wa(l), ra(l), std_logic_vector(wd(l)), q); raw(l) <= signed(q);
  end generate;

  ---------------------------------------------------------------- messages of the last iteration
  process (clk) begin
    if rising_edge(clk) then mag_ra <= wrap1(c(4).lb + c(4).t, MAX_LAYERS * S); sgn_ra <= wrap1(c(4).sb + c(4).t, MAX_EDGES * S); v2c_ra <= c(4).j * 2 ** WB + c(4).t; mag_a6 <= mag_ra; sgn_a6 <= sgn_ra; end if;
  end process;
  mags : entity work.ldpc_ram generic map (MAX_LAYERS * S, 15 * P) port map (clk, mag_we, mag_wa, mag_ra, mag_d, mag_q);
  sgns : entity work.ldpc_ram generic map (MAX_EDGES * S, P) port map (clk, sgn_we, sgn_wa, sgn_ra, sgn_d, sgn_q);
  v2cs : entity work.ldpc_ram generic map (32 * 2 ** WB, P) port map (clk, v2c_we, v2c_wa, v2c_ra, v2c_d, v2c_q);
  v2c_we <= c(9).v and not c(9).pass2; v2c_wa <= c(9).j * 2 ** WB + c(9).t;
  v2c_bits : for l in 0 to P - 1 generate v2c_d(l) <= sg9(l); end generate;

  ---------------------------------------------------------------- arithmetic
  process (clk)
    variable m : unsigned(4 downto 0); variable f : std_logic_vector(14 downto 0); variable q : col_t; variable s9 : signed(TW + 1 downto 0); variable none : boolean; variable u : unsigned(TW downto 0); variable any : std_logic;
  begin
    if rising_edge(clk) then
      mag_we <= c(6).v and c(6).pass2 and c(6).last; mag_wa <= mag_a6; sgn_we <= c(6).v and c(6).pass2; sgn_wa <= sgn_a6;
      for l in 0 to P - 1 loop
        -- 6 -> 7: old and new message of this connection
        none := l = 0 and c(6).t = 0 and c(6).wrap = '1'; a7(l) <= a6(l);
        f := mag_q(15 * l + 14 downto 15 * l); if unsigned(f(4 downto 0)) = c(6).j then m := unsigned(f(9 downto 5)); else m := unsigned(f(14 downto 10)); end if;
        if c(6).first = '1' or none then old7(l) <= (others => '0'); else old7(l) <= signed_msg(sgn_q(l), m); end if;
        q := line(S - 4)(l); if q.k = c(6).j then m := less1(q.m2); else m := less1(q.m1); end if;
        if none then new7(l) <= (others => '0'); else new7(l) <= signed_msg(q.sg xor v2c_q(l), m); end if;
        mag_d(15 * l + 14 downto 15 * l) <= std_logic_vector(less1(q.m1)) & std_logic_vector(less1(q.m2)) & std_logic_vector(q.k); sgn_d(l) <= q.sg xor v2c_q(l);
        -- 7 -> 8: pass 1 total - old, pass 2 new - old
        a8(l) <= a7(l); if c(7).pass2 = '1' then d8(l) <= resize(new7(l), TW + 1) - old7(l); else d8(l) <= resize(a7(l), TW + 1) - old7(l); end if;
        -- 8 -> 9
        none := l = 0 and c(8).t = 0 and c(8).wrap = '1';
        if d8(l) < 0 then u := unsigned(-d8(l)); else u := unsigned(d8(l)); end if;
        if u > 31 or none then mag9(l) <= (others => '1'); else mag9(l) <= u(4 downto 0); end if;
        if none then sg9(l) <= '0'; hb9(l) <= '0'; else sg9(l) <= d8(l)(TW); hb9(l) <= a8(l)(TW - 1); end if;
        s9 := resize(a8(l), TW + 2) + d8(l); if s9 > TMAX then s9 := to_signed(TMAX, TW + 2); elsif s9 < -TMAX then s9 := to_signed(-TMAX, TW + 2); end if; ap9(l) <= s9(TW - 1 downto 0); fl9(l) <= s9(TW + 1) xor a8(l)(TW - 1);
        -- 9 -> 10: collect
        q := line(S - 1)(l);
        if c(9).v = '1' and c(9).pass2 = '0' then
          if c(9).j = 0 then q := ("11111", "11111", "00000", '0', '0'); end if;
          if mag9(l) < q.m1 then q.m2 := q.m1; q.m1 := mag9(l); q.k := to_unsigned(c(9).j, 5); elsif mag9(l) < q.m2 then q.m2 := mag9(l); end if;
          q.sg := q.sg xor sg9(l); q.syn := q.syn xor hb9(l);
        end if;
        line(0)(l) <= q;
        -- 9 -> 10 -> 11: rotate back and write
        y10(l) <= rot4(ap9, l, spi_q(9));
        if state = LOAD then wa(l) <= wrap1(ld(lc).addr, ADDRS); wd(l) <= resize(s_llr, TW); if l = ld(lc).lane then we(l) <= s_valid; else we(l) <= '0'; end if;
        else
          wd(l) <= rot1(y10, l, spi_r(10)); we(l) <= c(10).v and c(10).pass2; if l < sp(10) then wa(l) <= ad1(10); else wa(l) <= ad0(10); end if;
        end if;
      end loop;
      line(1 to S - 1) <= line(0 to S - 2);

      -- finished?  every layer in turn right, and no bit changed meanwhile
      any := '0'; for l in 0 to P - 1 loop any := any or fl9(l); end loop; fl10 <= any; stop <= '0';
      any := '0'; for l in 0 to P - 1 loop any := any or line(0)(l).syn; end loop;
      if c(10).v = '1' then
        if c(10).pass2 = '0' then if c(10).last = '1' and any = '1' then dirty <= '1'; end if;
        elsif c(10).last = '1' and c(10).t = S - 1 then
          dirty <= '0'; if dirty = '1' or fl10 = '1' then clean <= 0; else clean <= clean + 1; if clean = layers_m1 then stop <= '1'; end if; end if;
        elsif fl10 = '1' then dirty <= '1'; end if;
      end if;
      if state = LOAD then clean <= 0; dirty <= '0'; end if;
    end if;
  end process;

  ---------------------------------------------------------------- unloading: P signs at a time into bytes
  process (clk) variable w : std_logic_vector(P + 6 downto 0); begin
    if rising_edge(clk) then
      ul_v <= '0' & ul_v(1 to 2);
      if state /= UNLOAD then ul_addr <= 0; ul_busy <= '0'; ul_v <= "000"; cnt <= 0; left <= info_45;
      else
        if m_valid_i = '1' and m_ready = '1' then sh <= sh(P - 2 downto 0) & "00000000"; cnt <= cnt - 8; left <= left - 1;
        elsif cnt < 8 and ul_busy = '0' and ul_addr < info_s then ul_busy <= '1'; ul_v(1) <= '1'; end if;
        if ul_v(3) = '1' then
          w := sh; for i in 0 to P - 1 loop if P + 6 - cnt - i >= 0 then w(P + 6 - cnt - i) := raw(i)(TW - 1); end if; end loop; sh <= w; cnt <= cnt + P; ul_busy <= '0'; ul_addr <= ul_addr + 1;
        end if;
      end if;
      if rst = '1' then cnt <= 0; end if;
    end if;
  end process;
end architecture;
