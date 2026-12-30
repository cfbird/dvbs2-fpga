-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- The other version of dvb_rx_b210.vhd: the receiver up to the soft bits in the B210, the decoder on the computer (decoder/soft_fec.hpp).  Same name, same ports, same registers; "most decoder passes" has no effect.
-- One word goes to the host for each sample, two per symbol; the soft bits need 0.5 (QPSK) to 1.25 (32APSK) words per symbol.
-- words:  bit 31 = 1: four soft bits: 30..24 running number of these words, 23..18 first, 17..12, 11..6, 5..0 last, 6 bits with sign, positive = 0, in the order of transmission
--         bits 31..28 = 3: a frame begins: 27..25 bits per symbol, 23..16 frame number, 14..8 running number of the first word with soft bits, 5..0 code number
--         bits 31..28 = 4: a reading, as in dvb_rx_b210.vhd
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_rx_b210 is
  port (clk, rst : in std_logic; rx_stb : in std_logic; rx_iq : in std_logic_vector(31 downto 0); out_stb : out std_logic; out_iq : out std_logic_vector(31 downto 0);
        wr_sample, wr_ctrl : in std_logic; wdata : in std_logic_vector(31 downto 0); raddr : in std_logic_vector(7 downto 0); rdata : out std_logic_vector(63 downto 0));
end entity;
architecture soft of dvb_rx_b210 is
  constant FRONT_CLOCKS : natural := 8 + 8 * work.dvb_demod_pkg.TAPS / 25;      -- clocks per symbol: 16, with 50 taps (roll-off below 0.15) 24
  signal r, stb, test, results, sv, sr, mv, mr, mf, ml, lk, fr, mi, lo : std_logic := '0'; signal iq, sq : std_logic_vector(31 downto 0) := (others => '0'); signal rc : unsigned(6 downto 0) := (others => '1');
  signal md : signed(5 downto 0); signal ps : std_logic_vector(7 downto 0); signal mc : unsigned(5 downto 0); signal mb : unsigned(2 downto 0); signal fw : signed(31 downto 0); signal rt : signed(24 downto 0); signal li : unsigned(35 downto 0); signal pw : unsigned(23 downto 0); signal sc : unsigned(15 downto 0);
  signal n_head, n_miss, n_lost, n_drop : unsigned(23 downto 0) := (others => '0'); signal nf : unsigned(7 downto 0);
  type q_t is array (0 to 15) of std_logic_vector(31 downto 0); signal q : q_t := (others => (others => '0')); signal wp, rp : unsigned(4 downto 0) := (others => '0'); signal three : std_logic_vector(17 downto 0); signal n4 : unsigned(1 downto 0); signal seq : unsigned(6 downto 0); signal begun : std_logic;
  signal ix : unsigned(3 downto 0) := (others => '0'); signal v, first_v : std_logic_vector(23 downto 0) := (others => '0');
begin
  core : entity work.dvb_demod port map (clk => clk, rst => r, s_valid => sv, s_ready => sr, s_re => signed(sq(31 downto 16)), s_im => signed(sq(15 downto 0)), m_valid => mv, m_ready => mr, m_llr => md, m_first => mf, m_last => ml, m_code => mc, m_bps => mb,
    lost => lo, locked => lk, frame => fr, missed => mi, pls => ps, fcw => fw, rate => rt, like => li, power => pw, scale => sc);
  first_v <= lk & "0000000" & x"03" & ps;                         -- locked, version, mode (PLS code)
  process (clk) variable room : boolean; variable nn : unsigned(7 downto 0); begin if rising_edge(clk) then
    if rst = '1' or (wr_ctrl = '1' and wdata(0) = '1') then rc <= (others => '1'); elsif rc /= 0 then rc <= rc - 1; end if;
    if rc /= 0 then r <= '1'; else r <= '0'; end if;
    if rst = '1' then test <= '0'; results <= '0'; elsif wr_ctrl = '1' then test <= wdata(1); results <= wdata(2); end if;
    if test = '1' then stb <= wr_sample; iq <= wdata; else stb <= rx_stb; iq <= rx_iq; end if;
    -- one sample waits for the receiver
    if sv = '1' and sr = '1' then sv <= '0'; end if;
    if stb = '1' then sq <= iq; sv <= '1'; if sv = '1' and sr = '0' then n_drop <= n_drop + 1; end if; end if;
    -- soft bits to words
    nn := nf; room := wp - rp < 12; mr <= '0';
    if mv = '1' and mr = '1' then
      begun <= '0'; three <= three(11 downto 0) & std_logic_vector(md); n4 <= n4 + 1;
      if n4 = 3 then q(to_integer(wp(3 downto 0))) <= '1' & std_logic_vector(seq) & three & std_logic_vector(md); wp <= wp + 1; seq <= seq + 1; end if;
      if ml = '1' then nn := nn + 1; end if;
    elsif mv = '1' and room and mf = '1' and begun = '0' then     -- the word before the first soft bit
      q(to_integer(wp(3 downto 0))) <= "0011" & std_logic_vector(mb) & '0' & std_logic_vector(nf) & '0' & std_logic_vector(seq) & "00" & std_logic_vector(mc);
      wp <= wp + 1; begun <= '1'; n4 <= "00";
    elsif mv = '1' and room then mr <= '1'; end if;
    -- counters
    if fr = '1' then n_head <= n_head + 1; if mi = '1' then n_miss <= n_miss + 1; end if; end if; if lo = '1' then n_lost <= n_lost + 1; begun <= '0'; mr <= '0'; nn := nn + 1; end if; nf <= nn;
    -- one word out for each sample in
    case to_integer(ix) is
      when 0 => v <= first_v;
      when 1 => v <= std_logic_vector(fw(31 downto 8));           -- carrier: minus value / 2**23 turns per symbol
      when 2 => v <= std_logic_vector(rt(24 downto 1));
      when 3 => v <= std_logic_vector(li(35 downto 12));          -- likeness of the header: 20 * value * 4096 / (434 * power) of 90
      when 4 => v <= std_logic_vector(pw);
      when 5 => v <= x"00" & std_logic_vector(sc);
      when 6 => v <= std_logic_vector(n_head);
      when 7 => v <= std_logic_vector(n_miss);
      when 8 => v <= std_logic_vector(n_lost);
      when others => v <= std_logic_vector(n_drop);
    end case;
    out_stb <= '0';
    if results = '0' then out_stb <= rx_stb; out_iq <= rx_iq;
    elsif stb = '1' then out_stb <= '1';
      if rp /= wp then out_iq <= q(to_integer(rp(3 downto 0))); rp <= rp + 1; else out_iq <= "0100" & std_logic_vector(ix) & v; if ix = 9 then ix <= (others => '0'); else ix <= ix + 1; end if; end if;
    end if;
    if r = '1' then sv <= '0'; wp <= (others => '0'); rp <= (others => '0'); n4 <= "00"; seq <= (others => '0'); begun <= '0'; mr <= '0'; nf <= (others => '0'); n_head <= (others => '0'); n_miss <= (others => '0'); n_lost <= (others => '0'); n_drop <= (others => '0'); end if;
    if raddr(0) = '1' then rdata <= x"D5" & std_logic_vector(to_unsigned(FRONT_CLOCKS, 8)) & std_logic_vector(to_unsigned(work.dvb_demod_pkg.ROLL_PERCENT, 8)) & x"0000" & first_v; else rdata <= (others => '0'); end if;
  end if; end process;
end architecture;
