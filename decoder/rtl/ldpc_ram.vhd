-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- One write port, one read port, read data one clock after the address.  Never read a place in the clock it is written.
-- A depth a little above a power of two is split into two memories, which saves blocks; so does splitting 3600 x 9 bits into two of 2048 (a block of 18 kbit is 2048 x 9, but 4096 x 4).
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity ldpc_ram1 is
  generic (DEPTH, WIDTH : positive);
  port (clk, we : in std_logic; wa, ra : in natural range 0 to DEPTH - 1; d : in std_logic_vector(WIDTH - 1 downto 0); q : out std_logic_vector(WIDTH - 1 downto 0));
end entity;
architecture rtl of ldpc_ram1 is
  type mem_t is array (0 to DEPTH - 1) of std_logic_vector(WIDTH - 1 downto 0);
  signal mem : mem_t := (others => (others => '0'));
begin
  process (clk) begin
    if rising_edge(clk) then
      if we = '1' then mem(wa) <= d; end if;
      q <= mem(ra);
    end if;
  end process;
end architecture;

library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity ldpc_ram is
  generic (DEPTH, WIDTH : positive);
  port (clk, we : in std_logic; wa, ra : in natural range 0 to DEPTH - 1; d : in std_logic_vector(WIDTH - 1 downto 0); q : out std_logic_vector(WIDTH - 1 downto 0));
end entity;
architecture rtl of ldpc_ram is
  function low_part(n : positive) return positive is variable p : positive := 1; begin while 2 * p <= n loop p := 2 * p; end loop; if (p >= 512 and n > p and n - p <= p / 2) or (p = 2048 and n > p and WIDTH = 9) then return p; else return n; end if; end;
  constant LO : positive := low_part(DEPTH);
  function high_part return positive is begin if DEPTH - LO <= LO / 2 then return LO / 2; else return LO; end if; end;
begin
  one : if LO = DEPTH generate ram : entity work.ldpc_ram1 generic map (DEPTH, WIDTH) port map (clk, we, wa, ra, d, q); end generate;
  two : if LO < DEPTH generate
    constant HI_N : positive := high_part;
    signal q0, q1 : std_logic_vector(WIDTH - 1 downto 0); signal we0, we1, hi : std_logic; signal wl, rl : natural range 0 to LO - 1; signal wh, rh : natural range 0 to HI_N - 1;
  begin
    wl <= wa mod LO; rl <= ra mod LO; wh <= wa mod HI_N; rh <= ra mod HI_N;
    we0 <= we when wa < LO else '0'; we1 <= we when wa >= LO else '0';
    r0 : entity work.ldpc_ram1 generic map (LO, WIDTH) port map (clk, we0, wl, rl, d, q0);
    r1 : entity work.ldpc_ram1 generic map (HI_N, WIDTH) port map (clk, we1, wh, rh, d, q1);
    process (clk) begin if rising_edge(clk) then if ra >= LO then hi <= '1'; else hi <= '0'; end if; end if; end process;
    q <= q1 when hi = '1' else q0;
  end generate;
end architecture;
