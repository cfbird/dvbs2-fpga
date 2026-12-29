-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Zynq / AXI wrapper for the DVB-S2 / S2X receiver (dvb_rx or dvb_demod).
--   s_axis_* : 32-bit I/Q samples in the radio clock domain (ADI axi_ad9361 / util_cpack: I = 15..0, Q = 31..16; ctrl(1) swaps I/Q)
--   m_axis_* : 32-bit framed stream to AXI DMA S2MM with TLAST per frame, using the word formats of boards/b210/dvb_words.hpp
--              SOFT_MODE=false: type-1 byte-pair words + type-2 end-of-frame trailer (TLAST=1)
--              SOFT_MODE=true : type-3 frame-start word + bit-31-set packed 4x6-bit LLR words (TLAST=1 on final word)
--              On mid-frame overrun (lost='1'), emits one 0x50000000|frame_num abort word with TLAST=1 so DMA closes the packet.
--   s_axi_*  : AXI4-Lite control and status registers (see register map below).
-- Clock crossing uses a pure-VHDL Gray-code async FIFO (dvb_cdc_fifo), no vendor cores.

library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
-- Resets: neither side ever sets its position back, because the other side would not know and old words would come again.  While wr_rst is active nothing is written; after rd_rst the reading side throws away, one word per clock,
-- what was in the buffer when the reset ended.  So both positions only ever move by one, which the Gray code needs, and the two resets may come at any time, alone or together.  Start values: from the configuration of the FPGA.
entity dvb_cdc_fifo is
  generic (WIDTH : positive := 32; AB : positive := 6);
  port (
    wr_clk, wr_rst : in  std_logic;
    wr_valid       : in  std_logic;
    wr_ready       : out std_logic;
    wr_data        : in  std_logic_vector(WIDTH - 1 downto 0);
    rd_clk, rd_rst : in  std_logic;
    rd_valid       : out std_logic;
    rd_ready       : in  std_logic;
    rd_data        : out std_logic_vector(WIDTH - 1 downto 0);
    drop_gray_out  : out unsigned(7 downto 0));
end entity;
architecture rtl of dvb_cdc_fifo is
  constant DEPTH : positive := 2 ** AB;
  type mem_t is array (0 to DEPTH - 1) of std_logic_vector(WIDTH - 1 downto 0);
  signal mem : mem_t := (others => (others => '0'));
  signal wbin, wgray, rgray_s1, rgray_s2 : unsigned(AB downto 0) := (others => '0');
  signal rbin, rgray, wgray_s1, wgray_s2, goal : unsigned(AB downto 0) := (others => '0');
  signal wfull_c, rempty_c, rd_v, flush : std_logic := '0';
  signal rd_q : std_logic_vector(WIDTH - 1 downto 0) := (others => '0');
  signal drop_bin, drop_gray : unsigned(7 downto 0) := (others => '0');
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of rgray_s1 : signal is "TRUE";
  attribute ASYNC_REG of rgray_s2 : signal is "TRUE";
  attribute ASYNC_REG of wgray_s1 : signal is "TRUE";
  attribute ASYNC_REG of wgray_s2 : signal is "TRUE";
  attribute DONT_TOUCH : string;                               -- the top bit equals that of the binary counter: never use that one instead, the constraints go by these names
  attribute DONT_TOUCH of wgray     : signal is "TRUE";
  attribute DONT_TOUCH of rgray     : signal is "TRUE";
  attribute DONT_TOUCH of drop_gray : signal is "TRUE";
  function b2g(b : unsigned) return unsigned is begin return b xor ('0' & b(b'high downto 1)); end;
  function g2b(g : unsigned) return unsigned is variable b : unsigned(g'range) := g; begin for i in g'high - 1 downto 0 loop b(i) := b(i + 1) xor g(i); end loop; return b; end;
begin
  wfull_c <= '1' when wgray = (not rgray_s2(AB downto AB - 1)) & rgray_s2(AB - 2 downto 0) else '0';
  wr_ready <= not wfull_c;
  drop_gray_out <= drop_gray;
  process (wr_clk)
    variable wn : unsigned(AB downto 0);
    variable dn : unsigned(7 downto 0);
  begin
    if rising_edge(wr_clk) then
      rgray_s1 <= rgray; rgray_s2 <= rgray_s1;
      if wr_rst = '0' then
        if wr_valid = '1' then
          if wfull_c = '0' then
            mem(to_integer(wbin(AB - 1 downto 0))) <= wr_data;
            wn := wbin + 1; wbin <= wn; wgray <= b2g(wn);
          else
            dn := drop_bin + 1; drop_bin <= dn; drop_gray <= b2g(dn);
          end if;
        end if;
      end if;
    end if;
  end process;

  rempty_c <= '1' when rgray = wgray_s2 else '0';
  rd_valid <= rd_v; rd_data <= rd_q;
  process (rd_clk)
    variable rn : unsigned(AB downto 0);
  begin
    if rising_edge(rd_clk) then
      wgray_s1 <= wgray; wgray_s2 <= wgray_s1;
      if rd_rst = '1' or flush = '1' then
        rd_v <= '0'; flush <= '1';
        if rd_rst = '1' then goal <= g2b(wgray_s2); elsif rbin = goal then flush <= '0'; end if;
        if rempty_c = '0' and (rd_rst = '1' or rbin /= goal) then rn := rbin + 1; rbin <= rn; rgray <= b2g(rn); end if;
      else
        if rempty_c = '0' and (rd_v = '0' or rd_ready = '1') then
          rd_q <= mem(to_integer(rbin(AB - 1 downto 0)));
          rn := rbin + 1; rbin <= rn; rgray <= b2g(rn);
          rd_v <= '1';
        elsif rd_ready = '1' then
          rd_v <= '0';
        end if;
      end if;
    end if;
  end process;
end architecture;

library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_axis is
  generic (
    SOFT_MODE : boolean  := false;   -- false: dvb_rx (baseband frames); true: dvb_demod (packed soft bits, APSK enabled)
    LANES     : positive := 5;
    P         : positive := 18;
    FIFO_AB   : positive := 15;      -- soft bits in front of the decoder, 3 * 2**FIFO_AB: 15 holds a whole long frame before the decoder is hurried
    APSK      : boolean  := true;    -- SOFT_MODE=false: 16APSK and 32APSK too
    PILOTS_ONLY : boolean := false;  -- true: frames without pilots are followed but not received, which saves a quarter of the demodulator
    CDC_AB    : positive := 6;
    OUT_AB    : positive := 5);
  port (
    aclk, aresetn                 : in  std_logic;
    -- AXI4-Stream slave (AD9361 / util_cpack sample clock domain)
    s_axis_aclk, s_axis_aresetn   : in  std_logic;
    s_axis_tvalid                 : in  std_logic;
    s_axis_tready                 : out std_logic;
    s_axis_tdata                  : in  std_logic_vector(31 downto 0);
    -- AXI4-Stream master (to AXI DMA S2MM, aclk domain)
    m_axis_tvalid                 : out std_logic;
    m_axis_tready                 : in  std_logic;
    m_axis_tdata                  : out std_logic_vector(31 downto 0);
    m_axis_tkeep                  : out std_logic_vector(3 downto 0);
    m_axis_tlast                  : out std_logic;
    -- AXI4-Lite slave (aclk domain, 64-byte register window)
    -- 0x00 CTRL       R/W : [0] soft_rst (W1P), [1] iq_swap (0: ADI I=15..0 Q=31..16, 1: I=31..16 Q=15..0),
    --                       [2] enable (default 1), [13..8] max_iter (0 -> 25)
    -- 0x04 STATUS/ID  RO  : [31..24]=0xD5, [23]=locked, [22]=SOFT_MODE, [15..8]=ver(02/03), [7..0]=pls
    -- 0x08 FCW        RO  : signed(31 downto 0) carrier frequency word
    -- 0x0C RATE       RO  : sign-extended signed(24 downto 0) timing rate
    -- 0x10 LIKE       RO  : 0x00 & like(35 downto 12)
    -- 0x14 POWER      RO  : 0x00 & power(23 downto 0)
    -- 0x18 SCALE      RO  : 0x0000 & scale(15 downto 0)
    -- 0x1C N_HEAD     RO  : header count
    -- 0x20 N_MISS     RO  : missed header count
    -- 0x24 N_LOST     RO  : internal overrun count
    -- 0x28 N_DROP     RO  : CDC input FIFO drop count
    -- 0x2C N_FRAMES   RO  : completed AXI-Stream frames
    -- 0x30 LAST_FRAME RO  : last frame trailer (RX type-2) or header (SOFT type-3)
    s_axi_awaddr                  : in  std_logic_vector(5 downto 0);
    s_axi_awvalid                 : in  std_logic;
    s_axi_awready                 : out std_logic;
    s_axi_wdata                   : in  std_logic_vector(31 downto 0);
    s_axi_wstrb                   : in  std_logic_vector(3 downto 0);
    s_axi_wvalid                  : in  std_logic;
    s_axi_wready                  : out std_logic;
    s_axi_bresp                   : out std_logic_vector(1 downto 0);
    s_axi_bvalid                  : out std_logic;
    s_axi_bready                  : in  std_logic;
    s_axi_araddr                  : in  std_logic_vector(5 downto 0);
    s_axi_arvalid                 : in  std_logic;
    s_axi_arready                 : out std_logic;
    s_axi_rdata                   : out std_logic_vector(31 downto 0);
    s_axi_rresp                   : out std_logic_vector(1 downto 0);
    s_axi_rvalid                  : out std_logic;
    s_axi_rready                  : in  std_logic);
end entity;

architecture rtl of dvb_axis is
  constant OUT_DEPTH : positive := 2 ** OUT_AB;
  signal wr_rst, rd_rst, core_rst : std_logic := '1';
  attribute max_fanout : integer; attribute max_fanout of core_rst : signal is 400;      -- thousands of registers all over the chip: Vivado makes copies
  signal rc : unsigned(6 downto 0) := (others => '1');
  -- CDC FIFO interface
  signal cdc_v, cdc_r : std_logic;
  signal cdc_d : std_logic_vector(31 downto 0);
  signal drop_gray_w, drop_s1, drop_s2, drop_prev : unsigned(7 downto 0) := (others => '0');
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of drop_s1 : signal is "TRUE";
  attribute ASYNC_REG of drop_s2 : signal is "TRUE";
  -- Core sample input
  signal sv, sr : std_logic := '0';
  signal s_re, s_im : signed(15 downto 0);
  -- Control registers
  signal iq_swap : std_logic := '0';
  signal enable  : std_logic := '1';
  signal passes  : unsigned(5 downto 0) := to_unsigned(25, 6);
  -- Core status / readings
  signal lk, fr, mi, lo : std_logic := '0';
  signal ps : std_logic_vector(7 downto 0) := (others => '0');
  signal fw : signed(31 downto 0) := (others => '0');
  signal rt : signed(24 downto 0) := (others => '0');
  signal li : unsigned(35 downto 0) := (others => '0');
  signal pw : unsigned(23 downto 0) := (others => '0');
  signal sc : unsigned(15 downto 0) := (others => '0');
  signal n_head, n_miss, n_lost, n_drop, n_frames : unsigned(31 downto 0) := (others => '0');
  signal last_frame_w : std_logic_vector(31 downto 0) := (others => '0');
  -- Core output signals (active branch drives its signals)
  signal rx_mv, rx_mr, rx_ml, rx_mo, rx_mh : std_logic := '0';
  signal rx_md : std_logic_vector(7 downto 0) := (others => '0');
  signal rx_mx : unsigned(3 downto 0) := (others => '0');
  signal rx_mt, rx_mc : unsigned(5 downto 0) := (others => '0');
  signal sf_mv, sf_mr, sf_mf, sf_ml : std_logic := '0';
  signal sf_md : signed(5 downto 0) := (others => '0');
  signal sf_mc : unsigned(5 downto 0) := (others => '0');
  signal sf_mb : unsigned(2 downto 0) := (others => '0');
  -- Packer state
  signal nf : unsigned(7 downto 0) := (others => '0');
  signal half, first_b, tail, in_pkt : std_logic := '0';
  signal b0 : std_logic_vector(7 downto 0) := (others => '0');
  signal info_w : std_logic_vector(31 downto 0) := (others => '0');
  signal three : std_logic_vector(17 downto 0) := (others => '0');
  signal n4 : unsigned(1 downto 0) := (others => '0');
  signal seq : unsigned(6 downto 0) := (others => '0');
  signal begun : std_logic := '0';
  -- Output AXI4-Stream FIFO (33 bits = tlast & tdata)
  type oq_t is array (0 to OUT_DEPTH - 1) of std_logic_vector(32 downto 0);
  signal oq : oq_t := (others => (others => '0'));
  signal owp, orp : unsigned(OUT_AB downto 0) := (others => '0');
  signal om_v : std_logic := '0';
  signal om_q : std_logic_vector(32 downto 0) := (others => '0');
  -- AXI4-Lite handshake registers
  signal aw_got, w_got, b_v, r_v : std_logic := '0';
  signal aw_a : std_logic_vector(5 downto 0) := (others => '0');
  signal w_d  : std_logic_vector(31 downto 0) := (others => '0');
  signal w_s  : std_logic_vector(3 downto 0) := (others => '0');
  signal r_d  : std_logic_vector(31 downto 0) := (others => '0');

  function g2b(g : unsigned(7 downto 0)) return unsigned is
    variable b : unsigned(7 downto 0);
  begin
    b(7) := g(7);
    for i in 6 downto 0 loop b(i) := b(i + 1) xor g(i); end loop;
    return b;
  end;
begin
  wr_rst <= not s_axis_aresetn;
  rd_rst <= not aresetn;

  cdc : entity work.dvb_cdc_fifo
    generic map (WIDTH => 32, AB => CDC_AB)
    port map (
      wr_clk => s_axis_aclk, wr_rst => wr_rst,
      wr_valid => s_axis_tvalid, wr_ready => s_axis_tready, wr_data => s_axis_tdata,
      rd_clk => aclk, rd_rst => rd_rst,
      rd_valid => cdc_v, rd_ready => cdc_r, rd_data => cdc_d,
      drop_gray_out => drop_gray_w);

  -- Feed core (or flush CDC FIFO during core_rst)
  sv <= cdc_v and enable and not core_rst;
  cdc_r <= '1' when core_rst = '1' else (sr and enable);
  s_re <= signed(cdc_d(31 downto 16)) when iq_swap = '1' else signed(cdc_d(15 downto 0));
  s_im <= signed(cdc_d(15 downto 0))  when iq_swap = '1' else signed(cdc_d(31 downto 16));

  gen_rx : if not SOFT_MODE generate
    core_rx : entity work.dvb_rx
      generic map (LANES => LANES, P => P, FIFO_AB => FIFO_AB, APSK => APSK, PILOTS_ONLY => PILOTS_ONLY)
      port map (
        clk => aclk, rst => core_rst, max_iter => passes,
        s_valid => sv, s_ready => sr, s_re => s_re, s_im => s_im,
        m_valid => rx_mv, m_ready => rx_mr, m_last => rx_ml, m_data => rx_md,
        m_ok => rx_mo, m_hdr_ok => rx_mh, m_fixed => rx_mx, m_iter => rx_mt, m_code => rx_mc,
        locked => lk, frame => fr, missed => mi, lost => lo,
        pls => ps, fcw => fw, rate => rt, like => li, power => pw, scale => sc);
  end generate;

  gen_soft : if SOFT_MODE generate
    core_sf : entity work.dvb_demod
      generic map (LANES => LANES, PILOTS_ONLY => PILOTS_ONLY)
      port map (
        clk => aclk, rst => core_rst,
        s_valid => sv, s_ready => sr, s_re => s_re, s_im => s_im,
        m_valid => sf_mv, m_ready => sf_mr, m_llr => sf_md, m_first => sf_mf, m_last => sf_ml,
        m_code => sf_mc, m_bps => sf_mb,
        lost => lo, locked => lk, frame => fr, missed => mi,
        pls => ps, fcw => fw, rate => rt, like => li, power => pw, scale => sc);
  end generate;

  m_axis_tvalid <= om_v;
  m_axis_tdata  <= om_q(31 downto 0);
  m_axis_tlast  <= om_q(32);
  m_axis_tkeep  <= "1111";

  s_axi_awready <= (not aw_got) and (not b_v);
  s_axi_wready  <= (not w_got)  and (not b_v);
  s_axi_bresp   <= "00";
  s_axi_bvalid  <= b_v;
  s_axi_arready <= not r_v;
  s_axi_rdata   <= r_d;
  s_axi_rresp   <= "00";
  s_axi_rvalid  <= r_v;

  process (aclk)
    variable room : boolean;
    variable nn : unsigned(7 downto 0);
    variable drop_bin_now, drop_diff : unsigned(7 downto 0);
    variable do_soft_rst : std_logic;
    variable wword : std_logic_vector(31 downto 0);
    variable wr_a : std_logic_vector(3 downto 0);
    variable rd_a : std_logic_vector(3 downto 0);
    variable push_v : std_logic;
    variable push_d : std_logic_vector(32 downto 0);
    variable wp_n, rp_n : unsigned(OUT_AB downto 0);
    variable status_v : std_logic_vector(31 downto 0);
    variable ver_b : std_logic_vector(7 downto 0);
    variable sm_b : std_logic;
  begin
    if rising_edge(aclk) then
      if SOFT_MODE then ver_b := x"03"; sm_b := '1'; else ver_b := x"02"; sm_b := '0'; end if;
      status_v := x"D5" & lk & sm_b & "000000" & ver_b & ps;

      if aresetn = '0' then
        rc <= (others => '1'); core_rst <= '1';
        iq_swap <= '0'; enable <= '1'; passes <= to_unsigned(25, 6);
        drop_s1 <= drop_gray_w; drop_s2 <= drop_s1; drop_prev <= g2b(drop_s2);      -- the counter on the other side is not reset
        n_head <= (others => '0'); n_miss <= (others => '0'); n_lost <= (others => '0');
        n_drop <= (others => '0'); n_frames <= (others => '0'); last_frame_w <= (others => '0');
        nf <= (others => '0'); half <= '0'; first_b <= '1'; tail <= '0'; in_pkt <= '0';
        rx_mr <= '0'; sf_mr <= '0'; n4 <= "00"; seq <= (others => '0'); begun <= '0';
        owp <= (others => '0'); orp <= (others => '0'); om_v <= '0'; om_q <= (others => '0');
        aw_got <= '0'; w_got <= '0'; b_v <= '0'; r_v <= '0'; r_d <= (others => '0');
      else
        -- Synchronize CDC drop counter
        drop_s1 <= drop_gray_w; drop_s2 <= drop_s1;
        drop_bin_now := g2b(drop_s2);
        drop_diff := drop_bin_now - drop_prev;
        drop_prev <= drop_bin_now;
        if core_rst = '0' and drop_diff /= 0 then
          n_drop <= n_drop + resize(drop_diff, 32);
        end if;

        -- AXI4-Lite write channel
        do_soft_rst := '0';
        if b_v = '1' and s_axi_bready = '1' then b_v <= '0'; end if;
        if s_axi_awvalid = '1' and aw_got = '0' and b_v = '0' then aw_got <= '1'; aw_a <= s_axi_awaddr; end if;
        if s_axi_wvalid  = '1' and w_got  = '0' and b_v = '0' then w_got  <= '1'; w_d  <= s_axi_wdata; w_s <= s_axi_wstrb; end if;
        if ((aw_got = '1' or (s_axi_awvalid = '1' and b_v = '0')) and
            (w_got  = '1' or (s_axi_wvalid  = '1' and b_v = '0')) and b_v = '0') then
          if aw_got = '1' then wr_a := aw_a(5 downto 2); else wr_a := s_axi_awaddr(5 downto 2); end if;
          if w_got  = '1' then wword := w_d; else wword := s_axi_wdata; end if;
          if wr_a = "0000" then
            if (w_got = '1' and w_s(0) = '1') or (w_got = '0' and s_axi_wstrb(0) = '1') then
              if wword(0) = '1' then do_soft_rst := '1'; end if;
              iq_swap <= wword(1);
              enable  <= wword(2);
            end if;
            if (w_got = '1' and w_s(1) = '1') or (w_got = '0' and s_axi_wstrb(1) = '1') then
              if unsigned(wword(13 downto 8)) = 0 then passes <= to_unsigned(25, 6);
              else passes <= unsigned(wword(13 downto 8)); end if;
            end if;
          end if;
          aw_got <= '0'; w_got <= '0'; b_v <= '1';
        end if;

        -- AXI4-Lite read channel
        if r_v = '1' and s_axi_rready = '1' then r_v <= '0'; end if;
        if s_axi_arvalid = '1' and r_v = '0' then
          rd_a := s_axi_araddr(5 downto 2);
          case rd_a is
            when "0000" => r_d <= x"0000" & "00" & std_logic_vector(passes) & "00000" & enable & iq_swap & '0';
            when "0001" => r_d <= status_v;
            when "0010" => r_d <= std_logic_vector(fw);
            when "0011" => r_d <= std_logic_vector(resize(rt, 32));
            when "0100" => r_d <= x"00" & std_logic_vector(li(35 downto 12));
            when "0101" => r_d <= x"00" & std_logic_vector(pw);
            when "0110" => r_d <= x"0000" & std_logic_vector(sc);
            when "0111" => r_d <= std_logic_vector(n_head);
            when "1000" => r_d <= std_logic_vector(n_miss);
            when "1001" => r_d <= std_logic_vector(n_lost);
            when "1010" => r_d <= std_logic_vector(n_drop);
            when "1011" => r_d <= std_logic_vector(n_frames);
            when "1100" => r_d <= last_frame_w;
            when others => r_d <= (others => '0');
          end case;
          r_v <= '1';
        end if;

        -- Core reset counter (127 clocks, matching B210)
        if do_soft_rst = '1' then rc <= (others => '1');
        elsif rc /= 0 then rc <= rc - 1; end if;
        if rc /= 0 or (core_rst = '1' and in_pkt = '1') then core_rst <= '1'; else core_rst <= '0'; end if;      -- in_pkt: the open frame still needs its last word, the output is blocked

        -- Output packer -> output FIFO (33-bit: tlast & tdata)
        wp_n := owp; rp_n := orp;
        room := (owp - orp) < (OUT_DEPTH - 4);
        push_v := '0'; push_d := (others => '0');
        nn := nf;
        rx_mr <= '0'; sf_mr <= '0';

        if core_rst = '1' then
          nf <= (others => '0'); half <= '0'; first_b <= '1'; tail <= '0';
          n4 <= "00"; seq <= (others => '0'); begun <= '0';
          n_head <= (others => '0'); n_miss <= (others => '0'); n_lost <= (others => '0');
          n_drop <= (others => '0'); n_frames <= (others => '0'); last_frame_w <= (others => '0');
          -- Close any open DMA packet cleanly once if soft reset happens mid-packet
          if in_pkt = '1' and room then
            push_v := '1'; push_d := '1' & x"500000" & std_logic_vector(nf); in_pkt <= '0';
          end if;
        else
          if fr = '1' then n_head <= n_head + 1; if mi = '1' then n_miss <= n_miss + 1; end if; end if;
          if lo = '1' then
            n_lost <= n_lost + 1;
            half <= '0'; first_b <= '1'; tail <= '0'; begun <= '0'; nn := nn + 1;
            if in_pkt = '1' then
              push_v := '1'; push_d := '1' & x"500000" & std_logic_vector(nf); in_pkt <= '0';
            end if;
          elsif not SOFT_MODE then
            if rx_mv = '1' and rx_mr = '1' then
              if rx_ml = '1' or half = '1' then
                push_v := '1';
                if half = '1' then
                  push_d := '0' & "0001" & first_b & rx_ml & '1' & '0' & std_logic_vector(nf) & b0 & rx_md;
                else
                  push_d := '0' & "0001" & first_b & rx_ml & "00" & std_logic_vector(nf) & rx_md & x"00";
                end if;
                half <= '0'; first_b <= '0'; in_pkt <= '1';
              else
                b0 <= rx_md; half <= '1';
              end if;
              if rx_ml = '1' then
                first_b <= '1'; half <= '0'; tail <= '1';
                info_w <= "0010" & rx_mo & rx_mh & std_logic_vector(rx_mx) & std_logic_vector(rx_mt) & "00" & std_logic_vector(rx_mc) & std_logic_vector(nf);
              end if;
            elsif tail = '1' and room then
              push_v := '1'; push_d := '1' & info_w;
              tail <= '0'; in_pkt <= '0'; nn := nn + 1;
              n_frames <= n_frames + 1; last_frame_w <= info_w;
            elsif room and tail = '0' and rx_mr = '0' then
              rx_mr <= '1';
            end if;
          else
            if sf_mv = '1' and sf_mr = '1' then
              begun <= '0';
              three <= three(11 downto 0) & std_logic_vector(sf_md);
              n4 <= n4 + 1;
              if n4 = 3 then
                push_v := '1';
                push_d := sf_ml & '1' & std_logic_vector(seq) & three & std_logic_vector(sf_md);
                seq <= seq + 1;
              end if;
              if sf_ml = '1' then
                nn := nn + 1; in_pkt <= '0'; n_frames <= n_frames + 1;
              end if;
            elsif sf_mv = '1' and room and sf_mf = '1' and begun = '0' then
              push_v := '1';
              push_d := '0' & "0011" & std_logic_vector(sf_mb) & '0' & std_logic_vector(nf) & '0' & std_logic_vector(seq) & "00" & std_logic_vector(sf_mc);
              last_frame_w <= push_d(31 downto 0);
              begun <= '1'; n4 <= "00"; in_pkt <= '1';
            elsif sf_mv = '1' and room then
              sf_mr <= '1';
            end if;
          end if;
          nf <= nn;
        end if;

        -- Output queue push/pop with zero-latency bypass when empty
        if (om_v = '0' or m_axis_tready = '1') and owp = orp then
          if push_v = '1' then
            om_q <= push_d; om_v <= '1';
          else
            om_v <= '0';
          end if;
        else
          if push_v = '1' then
            oq(to_integer(owp(OUT_AB - 1 downto 0))) <= push_d;
            wp_n := owp + 1;
          end if;
          if om_v = '0' or m_axis_tready = '1' then
            om_q <= oq(to_integer(orp(OUT_AB - 1 downto 0)));
            rp_n := orp + 1;
            om_v <= '1';
          end if;
        end if;
        owp <= wp_n; orp <= rp_n;
      end if;
    end if;
  end process;
end architecture;
