-- SPDX-License-Identifier: CERN-OHL-W-2.0
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
use work.dvb_demod_pkg.all; use work.ctl.all;
entity dvb_header is port (clk, rst, start, search : in std_logic; first : in unsigned(10 downto 0); busy, rd_en : out std_logic; rd_addr : out unsigned(10 downto 0); rd_re, rd_im : in signed(8 downto 0); done : out std_logic; pls : out std_logic_vector(7 downto 0); step : out unsigned(4 downto 0); like : out unsigned(35 downto 0); power : out unsigned(23 downto 0); s1_re, s1_im, s3_re, s3_im : out signed(17 downto 0); z_re, z_im : out signed(18 downto 0)); end;
architecture t of dvb_header is signal active : std_logic := '0'; signal left : natural := 0; signal srch : std_logic := '0';
begin
  busy <= active; rd_en <= '0'; rd_addr <= (others => '0'); pls <= hdr_pls; step <= to_unsigned(9, 5);
  power <= to_unsigned(1, 24); s1_re <= to_signed(1000, 18); s1_im <= to_signed(0, 18); s3_re <= to_signed(1000, 18); s3_im <= to_signed(0, 18); z_re <= to_signed(3000, 19); z_im <= to_signed(0, 19);
  process (clk) begin if rising_edge(clk) then
    done <= '0';
    if start = '1' then active <= '1'; srch <= search; if search = '1' then left <= 5361; else left <= 409; end if;
    elsif active = '1' then if left = 0 then done <= '1'; active <= '0'; else left <= left - 1; end if; end if;
    if start = '1' and search = '1' then if hdr_accept = '1' then like <= to_unsigned(1000000, 36); else like <= (others => '0'); end if;
    elsif start = '1' then if hdr_accept = '1' then like <= to_unsigned(1000000, 36); else like <= (others => '0'); end if; end if;
    if rst = '1' then active <= '0'; left <= 0; end if;
  end if; end process;
end;
