-- SPDX-License-Identifier: CERN-OHL-W-2.0
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
package ctl is
  signal req_found : std_logic := '0'; signal req_mag : unsigned(20 downto 0) := (others => '0');
  signal force_valid, force_found : std_logic := '0'; signal force_mag : unsigned(20 downto 0) := (others => '0');
  signal hdr_accept : std_logic := '0';
  signal hdr_pls : std_logic_vector(7 downto 0) := x"4F";
end;
