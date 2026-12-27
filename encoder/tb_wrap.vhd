-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- Like tb_wrap, but through ORI's board wrapper: 32-bit words, the first two bytes of a frame are 0xB8 and the config byte. FIN: per frame one line "config bytes", then the bytes in hex. GAPS = 1 stalls input and output now and then.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all; use ieee.math_real.all; use std.textio.all;
use work.dvb_utils_pkg.all;
entity tb_wrap is generic (FRAMES, GAPS : integer; FIN, FOUT : string); end;
architecture t of tb_wrap is
  signal clk, rst : std_logic := '1'; signal v, r, l, mv, ml, mr : std_logic := '0'; signal q : std_logic_vector(31 downto 0);
  signal done : boolean := false; signal w : std_logic_vector(31 downto 0); signal kp : std_logic_vector(3 downto 0); signal rst_n : std_logic;
begin
  clk <= not clk after 5 ns when not done; rst <= '1', '0' after 100 ns; rst_n <= not rst;
  dut : entity work.dvbs2_encoder_wrapper port map (clk => clk, rst_n => rst_n,
    s_axi_awvalid => '0', s_axi_awready => open, s_axi_awaddr => (others => '0'), s_axi_awprot => "000", s_axi_wvalid => '0', s_axi_wready => open, s_axi_wdata => (others => '0'), s_axi_wstrb => "0000",
    s_axi_arvalid => '0', s_axi_arready => open, s_axi_araddr => (others => '0'), s_axi_arprot => "000", s_axi_rvalid => open, s_axi_rready => '1', s_axi_rdata => open, s_axi_rresp => open,
    s_axi_bvalid => open, s_axi_bready => '1', s_axi_bresp => open,
    s_axis_tvalid => v, s_axis_tdata => w, s_axis_tkeep => kp, s_axis_tlast => l, s_axis_tready => r,
    m_axis_tready => mr, m_axis_tvalid => mv, m_axis_tlast => ml, m_axis_tdata => q);
  process file fi : text open read_mode is FIN; variable li : line; variable b, cf : std_logic_vector(7 downto 0); variable n, i : integer; variable s1, s2 : positive := 7; variable u : real; begin
    wait until rst = '0'; wait until rising_edge(clk);
    for k in 1 to FRAMES loop
      readline(fi, li); hread(li, cf); read(li, n); i := -2;
      while i < n loop
        if GAPS = 1 then uniform(s1, s2, u); if u < 0.1 then v <= '0'; w <= (others => 'U'); wait until rising_edge(clk); end if; end if;
        kp <= "0000"; w <= (others => 'U');
        for j in 0 to 3 loop
          if i < n then
            if i = -2 then b := x"B8"; elsif i = -1 then b := cf; else readline(fi, li); hread(li, b); end if;
            w(8*j + 7 downto 8*j) <= b; kp(j) <= '1'; i := i + 1;
          end if;
        end loop;
        v <= '1'; if i = n then l <= '1'; else l <= '0'; end if; wait until rising_edge(clk) and r = '1';
      end loop; end loop; v <= '0'; l <= '0'; wait;
  end process;
  process(clk) variable s1, s2 : positive := 99; variable u : real; begin if rising_edge(clk) then uniform(s1, s2, u); if GAPS = 1 and u < 0.2 then mr <= '0'; else mr <= '1'; end if; end if; end process;
  process(clk) file fo : text open write_mode is FOUT; variable lo : line; variable n : integer := 0; variable idle : integer := 0; begin
    if rising_edge(clk) then idle := idle + 1;
      if mv = '1' and mr = '1' then idle := 0; write(lo, to_integer(signed(q(15 downto 0)))); write(lo, ' '); write(lo, to_integer(signed(q(31 downto 16)))); write(lo, ' '); write(lo, std_logic'pos(ml) - 2); writeline(fo, lo);
        if ml = '1' then n := n + 1; end if; end if;
      if n = FRAMES or idle > 2000000 then done <= true; end if;
    end if;
  end process;
end;
