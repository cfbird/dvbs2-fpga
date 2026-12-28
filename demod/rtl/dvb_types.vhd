-- SPDX-License-Identifier: CERN-OHL-W-2.0
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
package dvb_types is
  -- a run of data symbols between two known blocks, with everything needed to turn it into soft bits
  type job_t is record
    addr  : unsigned(10 downto 0);                                -- place of the first symbol in the symbol memory
    count : unsigned(10 downto 0);                                -- symbols
    phase : unsigned(31 downto 0);                                -- phase of the first symbol, 2**32 = one turn
    slope : signed(27 downto 0);                                  -- and how much it grows per symbol
    scale : unsigned(15 downto 0);                                -- soft bit steps per unit of the turned symbol, * 2**14
    amp   : unsigned(10 downto 0);                                -- payload amplitude for APSK, 0..2047
    code  : unsigned(5 downto 0);                                 -- number of the FEC code
    bps   : unsigned(2 downto 0);                                 -- bits per symbol, 2..5
    ring  : unsigned(3 downto 0);                                 -- APSK ring set, 0..10
    first, last, skip : std_logic;                                -- first and last run of the frame; 36 pilots before it
  end record;
  constant NO_JOB : job_t := ((others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), '0', '0', '0');
  type cpx9_t is record re, im : signed(8 downto 0); end record;
  function unscramble(r : cpx9_t; n : std_logic_vector(1 downto 0)) return cpx9_t;    -- r * (-j) ** n, limited
end package;
package body dvb_types is
  function neg(v : signed(8 downto 0)) return signed is variable r : signed(8 downto 0); begin r := -v; if v = -256 then r := to_signed(255, 9); end if; return r; end;
  function unscramble(r : cpx9_t; n : std_logic_vector(1 downto 0)) return cpx9_t is variable q : cpx9_t; begin
    case n is
      when "00" => q := r; when "01" => q.re := r.im; q.im := neg(r.re); when "10" => q.re := neg(r.re); q.im := neg(r.im); when others => q.re := neg(r.im); q.im := r.re;
    end case; return q; end;
end package body;
