-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- The DVB-S2 receiver inside the stock B210 image, on channel A.  Its results replace the samples on their way to the host (one 32-bit word per sample), so nothing but the normal stream is needed.
-- write register 3: bit 0 restarts the receiver, bit 1 takes samples from register 2 (I in the high half) instead of the radio, bit 2 sends results instead of samples, bits 13..8 most decoder passes (0: 25)
-- words, bits 31..28:  1 = bytes of a baseband frame: 27 first, 26 last, 25 both bytes used, 23..16 frame number, 15..8 first byte, 7..0 second byte
--                      2 = end of a frame: 27 no errors left, 26 header checksum right, 25..22 bits corrected by the BCH code, 21..16 passes, 13..8 code number, 7..0 frame number
--                      4 = nothing to send, so one of the readings: 27..24 which one, 23..0 value (see below)
-- read 1: D5, the clocks per symbol the front end needs, the roll-off in percent, 0000 and the first reading
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity dvb_rx_b210 is
  generic (APSK : boolean := false; FIFO_AB : positive := 13);      -- APSK: the decoder takes 16APSK and 32APSK too; they need FIFO_AB = 14 at high symbol rates
  port (clk, rst : in std_logic; rx_stb : in std_logic; rx_iq : in std_logic_vector(31 downto 0); out_stb : out std_logic; out_iq : out std_logic_vector(31 downto 0);
        wr_sample, wr_ctrl : in std_logic; wdata : in std_logic_vector(31 downto 0); raddr : in std_logic_vector(7 downto 0); rdata : out std_logic_vector(63 downto 0));
end entity;
architecture rtl of dvb_rx_b210 is
  constant FRONT_CLOCKS : natural := 8 + 8 * work.dvb_demod_pkg.TAPS / 25;      -- clocks per symbol: 16, with 50 taps (roll-off below 0.15) 24
  signal r, stb, test, results, sv, sr, mv, mr, ml, mo, mh, lk, fr, mi, lo : std_logic := '0'; signal iq, sq : std_logic_vector(31 downto 0) := (others => '0'); signal rc : unsigned(6 downto 0) := (others => '1'); signal passes : unsigned(5 downto 0) := to_unsigned(25, 6);
  signal md, ps : std_logic_vector(7 downto 0); signal mx : unsigned(3 downto 0); signal mt, mc : unsigned(5 downto 0); signal fw : signed(31 downto 0); signal rt : signed(24 downto 0); signal li : unsigned(35 downto 0); signal pw : unsigned(23 downto 0); signal sc : unsigned(15 downto 0);
  signal n_head, n_miss, n_lost, n_drop : unsigned(23 downto 0) := (others => '0'); signal nf : unsigned(7 downto 0);
  type q_t is array (0 to 15) of std_logic_vector(31 downto 0); signal q : q_t := (others => (others => '0')); signal wp, rp : unsigned(4 downto 0) := (others => '0'); signal b0 : std_logic_vector(7 downto 0); signal half, first, tail : std_logic; signal info : std_logic_vector(31 downto 0);
  signal w : std_logic_vector(31 downto 0) := (others => '0'); signal ix : unsigned(3 downto 0) := (others => '0'); signal v, first_v : std_logic_vector(23 downto 0) := (others => '0');
begin
  core : entity work.dvb_rx generic map (APSK => APSK, FIFO_AB => FIFO_AB) port map (clk => clk, rst => r, max_iter => passes, s_valid => sv, s_ready => sr, s_re => signed(sq(31 downto 16)), s_im => signed(sq(15 downto 0)), m_valid => mv, m_ready => mr, m_last => ml, m_data => md, m_ok => mo, m_hdr_ok => mh, m_fixed => mx, m_iter => mt, m_code => mc,
    locked => lk, frame => fr, missed => mi, lost => lo, pls => ps, fcw => fw, rate => rt, like => li, power => pw, scale => sc);
  first_v <= lk & "0000000" & x"02" & ps;                         -- locked, version, mode (PLS code)
  process (clk) variable room : boolean; variable nn : unsigned(7 downto 0); begin if rising_edge(clk) then
    if rst = '1' or (wr_ctrl = '1' and wdata(0) = '1') then rc <= (others => '1'); elsif rc /= 0 then rc <= rc - 1; end if;
    if rc /= 0 then r <= '1'; else r <= '0'; end if;
    if rst = '1' then test <= '0'; results <= '0'; passes <= to_unsigned(25, 6); elsif wr_ctrl = '1' then test <= wdata(1); results <= wdata(2); if unsigned(wdata(13 downto 8)) = 0 then passes <= to_unsigned(25, 6); else passes <= unsigned(wdata(13 downto 8)); end if; end if;
    if test = '1' then stb <= wr_sample; iq <= wdata; else stb <= rx_stb; iq <= rx_iq; end if;
    -- one sample waits for the receiver
    if sv = '1' and sr = '1' then sv <= '0'; end if;
    if stb = '1' then sq <= iq; sv <= '1'; if sv = '1' and sr = '0' then n_drop <= n_drop + 1; end if; end if;
    -- bytes to words
    nn := nf; room := wp - rp < 12; mr <= '0'; tail <= '0';
    if mv = '1' and mr = '1' then
      if ml = '1' or half = '1' then
        if half = '1' then q(to_integer(wp(3 downto 0))) <= "0001" & first & ml & '1' & '0' & std_logic_vector(nf) & b0 & md; else q(to_integer(wp(3 downto 0))) <= "0001" & first & ml & "00" & std_logic_vector(nf) & md & x"00"; end if;
        wp <= wp + 1; half <= '0'; first <= '0';
      else b0 <= md; half <= '1'; end if;
      if ml = '1' then first <= '1'; half <= '0'; tail <= '1'; info <= "0010" & mo & mh & std_logic_vector(mx) & std_logic_vector(mt) & "00" & std_logic_vector(mc) & std_logic_vector(nf); end if;
    elsif tail = '1' then q(to_integer(wp(3 downto 0))) <= info; wp <= wp + 1; nn := nn + 1;
    elsif room and tail = '0' and mr = '0' then mr <= '1'; end if;
    -- counters
    if fr = '1' then n_head <= n_head + 1; if mi = '1' then n_miss <= n_miss + 1; end if; end if; if lo = '1' then n_lost <= n_lost + 1; half <= '0'; first <= '1'; nn := nn + 1; end if; nf <= nn;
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
    if r = '1' then sv <= '0'; wp <= (others => '0'); rp <= (others => '0'); half <= '0'; first <= '1'; tail <= '0'; mr <= '0'; nf <= (others => '0'); n_head <= (others => '0'); n_miss <= (others => '0'); n_lost <= (others => '0'); n_drop <= (others => '0'); end if;
    if raddr(0) = '1' then rdata <= x"D5" & std_logic_vector(to_unsigned(FRONT_CLOCKS, 8)) & std_logic_vector(to_unsigned(work.dvb_demod_pkg.ROLL_PERCENT, 8)) & x"0000" & first_v; else rdata <= (others => '0'); end if;
  end if; end process;
end architecture;
