-- SPDX-License-Identifier: CERN-OHL-W-2.0
-- The connections of dvb_axis.vhd: does it keep the rules of AXI4-Stream and AXI4-Lite, also when a frame is cut off or the block is restarted?
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.axis_stub_pkg.all;

entity tb_axis_protocol is
  generic (SOFT_MODE : boolean := false);
end entity;

architecture test of tb_axis_protocol is
  signal aclk, aresetn, sclk, sresetn : std_logic := '0';
  signal sv, sr : std_logic := '0';
  signal sd : std_logic_vector(31 downto 0) := (others => '0');
  signal mv, mr, ml : std_logic := '0';
  signal md : std_logic_vector(31 downto 0);
  signal mk : std_logic_vector(3 downto 0);
  signal awaddr : std_logic_vector(5 downto 0) := (others => '0');
  signal awvalid, awready, wvalid, wready, bvalid, bready : std_logic := '0';
  signal wdata : std_logic_vector(31 downto 0) := (others => '0');
  signal wstrb : std_logic_vector(3 downto 0) := "1111";
  signal bresp : std_logic_vector(1 downto 0);
  signal araddr : std_logic_vector(5 downto 0) := (others => '0');
  signal arvalid, arready, rvalid, rready : std_logic := '0';
  signal rdata : std_logic_vector(31 downto 0);
  signal rresp : std_logic_vector(1 downto 0);
  signal done : boolean := false;
  signal ready_enable : std_logic := '1';
  signal completed, aborts, data_seen, protocol_errors : natural := 0;
  signal aw_count, w_count, b_count, ar_count, r_count : natural := 0;
  signal last_read : std_logic_vector(31 downto 0) := (others => '0');
begin
  aclk <= not aclk after 5 ns when not done;
  sclk <= not sclk after 3500 ps when not done;

  dut : entity work.dvb_axis
    generic map (SOFT_MODE => SOFT_MODE, FIFO_AB => 3, CDC_AB => 3, OUT_AB => 3)
    port map (
      aclk => aclk, aresetn => aresetn,
      s_axis_aclk => sclk, s_axis_aresetn => sresetn,
      s_axis_tvalid => sv, s_axis_tready => sr, s_axis_tdata => sd,
      m_axis_tvalid => mv, m_axis_tready => mr, m_axis_tdata => md,
      m_axis_tkeep => mk, m_axis_tlast => ml,
      s_axi_awaddr => awaddr, s_axi_awvalid => awvalid, s_axi_awready => awready,
      s_axi_wdata => wdata, s_axi_wstrb => wstrb, s_axi_wvalid => wvalid, s_axi_wready => wready,
      s_axi_bresp => bresp, s_axi_bvalid => bvalid, s_axi_bready => bready,
      s_axi_araddr => araddr, s_axi_arvalid => arvalid, s_axi_arready => arready,
      s_axi_rdata => rdata, s_axi_rresp => rresp, s_axi_rvalid => rvalid, s_axi_rready => rready);

  process (aclk)
    variable x : unsigned(31 downto 0) := x"12345678";
  begin
    if rising_edge(aclk) then
      x := x(30 downto 0) & (x(31) xor x(21) xor x(1) xor x(0));
      mr <= ready_enable and (x(3) or x(8));
    end if;
  end process;

  process (sclk)
    variable x : unsigned(15 downto 0) := x"ace1";
  begin
    if rising_edge(sclk) then
      x := x(14 downto 0) & (x(15) xor x(13) xor x(12) xor x(10));
      if sresetn = '0' then
        sv <= '0';
      elsif sv = '0' or sr = '1' then
        sv <= x(0); sd <= std_logic_vector(x & (not x));
      end if;
    end if;
  end process;

  process (aclk)
  begin
    if rising_edge(aclk) then
      if aresetn = '0' then
        aw_count <= 0; w_count <= 0; b_count <= 0; ar_count <= 0; r_count <= 0;
      else
        if awvalid = '1' and awready = '1' then aw_count <= aw_count + 1; end if;
        if wvalid = '1' and wready = '1' then w_count <= w_count + 1; end if;
        if bvalid = '1' and bready = '1' then b_count <= b_count + 1; end if;
        if arvalid = '1' and arready = '1' then ar_count <= ar_count + 1; end if;
        if rvalid = '1' and rready = '1' then r_count <= r_count + 1; end if;
        assert b_count <= w_count and b_count <= aw_count report "duplicate AXI write response" severity failure;
        assert r_count <= ar_count report "duplicate AXI read response" severity failure;
      end if;
    end if;
  end process;

  process (aclk)
    variable stalled : boolean := false;
    variable old_d : std_logic_vector(31 downto 0) := (others => '0');
    variable old_l : std_logic;
    variable open_packet : boolean := false;
    variable packet_last : boolean := false;
    variable typ : natural;
  begin
    if rising_edge(aclk) then
      if aresetn = '0' then
        stalled := false; open_packet := false; packet_last := false;
      else
        if stalled then
          assert mv = '1' and md = old_d and ml = old_l
            report "AXI-Stream changed under backpressure" severity error;
          if mv /= '1' or md /= old_d or ml /= old_l then protocol_errors <= protocol_errors + 1; end if;
        end if;
        if mv = '1' and mr = '1' then
          assert mk = "1111" report "TKEEP is not 1111" severity error;
          typ := to_integer(unsigned(md(31 downto 28)));
          if SOFT_MODE then
            if typ = 3 then
              assert not open_packet and ml = '0' report "bad soft frame header" severity error;
              open_packet := true; packet_last := false;
            elsif md(31) = '1' then
              assert open_packet and not packet_last report "soft data outside packet" severity error;
              if ml = '1' then open_packet := false; packet_last := true; completed <= completed + 1;
              else data_seen <= data_seen + 1; end if;
            elsif typ = 5 then
              assert open_packet and ml = '1' report "bad soft abort" severity error;
              open_packet := false; packet_last := true; aborts <= aborts + 1;
            else
              assert false report "unexpected soft word" severity error;
            end if;
          else
            if typ = 1 then
              if md(27) = '1' then
                assert not open_packet report "new RX frame before TLAST" severity error;
                open_packet := true; packet_last := false;
              end if;
              assert open_packet and not packet_last and ml = '0' report "RX data/TLAST error" severity error;
              data_seen <= data_seen + 1;
            elsif typ = 2 then
              assert open_packet and ml = '1' report "RX trailer is not unique TLAST" severity error;
              open_packet := false; packet_last := true; completed <= completed + 1;
            elsif typ = 5 then
              assert open_packet and ml = '1' report "RX abort is not unique TLAST" severity error;
              open_packet := false; packet_last := true; aborts <= aborts + 1;
            else
              assert false report "unexpected RX word" severity error;
            end if;
          end if;
        end if;
        stalled := mv = '1' and mr = '0'; old_d := md; old_l := ml;
      end if;
    end if;
  end process;

  process
    procedure wait_cycles(n : natural) is
    begin for i in 1 to n loop wait until rising_edge(aclk); end loop; end procedure;

    procedure axi_write(a : std_logic_vector(5 downto 0); d : std_logic_vector(31 downto 0); stagger : natural) is
      variable aw_done, w_done : boolean := false;
      variable guard : natural := 0;
    begin
      awaddr <= a; wdata <= d; awvalid <= '1';
      if stagger = 0 then wvalid <= '1'; end if;
      while not (aw_done and w_done) loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 100 report "AXI write address/data timeout" severity failure;
        if awvalid = '1' and awready = '1' then awvalid <= '0'; aw_done := true; end if;
        if aw_done and not w_done and wvalid = '0' then wvalid <= '1'; end if;
        if wvalid = '1' and wready = '1' then wvalid <= '0'; w_done := true; end if;
      end loop;
      wait_cycles(stagger);
      bready <= '1'; guard := 0;
      loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 100 report "AXI write response timeout" severity failure;
        if bvalid = '1' then assert bresp = "00"; exit; end if;
      end loop;
      bready <= '0';
    end procedure;

    procedure axi_read(a : std_logic_vector(5 downto 0); delay : natural) is
      variable guard : natural := 0;
      variable held : std_logic_vector(31 downto 0);
    begin
      araddr <= a; arvalid <= '1';
      loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 100 report "AXI read address timeout" severity failure;
        if arready = '1' then arvalid <= '0'; exit; end if;
      end loop;
      guard := 0;
      while rvalid = '0' loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 100 report "AXI read response timeout" severity failure;
      end loop;
      held := rdata;
      for i in 1 to delay loop
        wait until rising_edge(aclk);
        assert rvalid = '1' and rdata = held and rresp = "00" report "unstable AXI read response" severity failure;
      end loop;
      rready <= '1'; wait until rising_edge(aclk);
      assert rvalid = '1' report "read response disappeared before handshake" severity failure;
      last_read <= rdata; rready <= '0';
    end procedure;

    procedure rx_byte(b : natural; last : std_logic) is
      variable guard : natural := 0;
    begin
      rx_data <= std_logic_vector(to_unsigned(b, 8)); rx_last <= last; rx_v <= '1';
      loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 1000 report "core RX output timeout" severity failure;
        if rx_ready = '1' then rx_v <= '0'; rx_last <= '0'; exit; end if;
      end loop;
    end procedure;

    procedure soft_bit(b : natural; first, last : std_logic) is
      variable guard : natural := 0;
    begin
      sf_llr <= to_signed(b - 16, 6); sf_first <= first; sf_last <= last; sf_v <= '1';
      loop
        wait until rising_edge(aclk); guard := guard + 1;
        assert guard < 1000 report "core soft output timeout" severity failure;
        if sf_ready = '1' then sf_v <= '0'; sf_first <= '0'; sf_last <= '0'; exit; end if;
      end loop;
    end procedure;

    procedure rx_frame(number, bytes : natural) is
    begin
      for j in 0 to bytes - 1 loop
        if j = bytes - 1 then rx_byte((number * 37 + j) mod 256, '1');
        else rx_byte((number * 37 + j) mod 256, '0'); end if;
      end loop;
    end procedure;

    procedure soft_frame(bits : natural) is
    begin
      for j in 0 to bits - 1 loop
        if j = 0 then soft_bit(j mod 32, '1', '0');
        elsif j = bits - 1 then soft_bit(j mod 32, '0', '1');
        else soft_bit(j mod 32, '0', '0'); end if;
      end loop;
    end procedure;

    -- a second read is offered while the answer to the first one still waits: it must wait too, and both must be answered
    procedure two_reads is
    begin
      araddr <= "000100"; arvalid <= '1';
      loop wait until rising_edge(aclk); exit when arready = '1'; end loop;
      araddr <= "000000";
      loop wait until rising_edge(aclk); exit when rvalid = '1'; end loop;
      for i in 1 to 6 loop
        wait until rising_edge(aclk);
        assert arready = '0' and rvalid = '1' and rdata(31 downto 24) = x"D5" report "second AXI read taken before the first was answered" severity failure;
      end loop;
      rready <= '1'; wait until rising_edge(aclk); rready <= '0';
      loop wait until rising_edge(aclk); exit when arready = '1' and arvalid = '1'; end loop;
      arvalid <= '0';
      loop wait until rising_edge(aclk); exit when rvalid = '1'; end loop;
      assert rdata(2) = '1' and rdata(31 downto 24) = x"00" report "wrong answer to the second AXI read" severity failure;
      rready <= '1'; wait until rising_edge(aclk); rready <= '0'; wait until rising_edge(aclk);
    end procedure;

    -- nobody takes the output, the queue is full, a frame is open: a restart must still end it with TLAST, however long the output stands still
    procedure restart_while_blocked is
    begin
      ready_enable <= '0';
      if SOFT_MODE then
        sf_first <= '1'; sf_v <= '1'; loop wait until rising_edge(aclk); exit when sf_ready = '1'; end loop; sf_first <= '0'; wait_cycles(100); sf_v <= '0';
      else rx_v <= '1'; wait_cycles(100); rx_v <= '0'; end if;
      axi_write("000000", x"00000005", 0);
      wait_cycles(500); ready_enable <= '1'; wait_cycles(300);
      assert aborts = 3 report "restart with blocked output: the open frame was not ended" severity failure;
    end procedure;
  begin
    wait for 1 ns;
    wait_cycles(12); aresetn <= '1';
    wait until rising_edge(sclk); wait until rising_edge(sclk); sresetn <= '1';
    wait_cycles(140);

    for i in 0 to 11 loop
      axi_write("000000", std_logic_vector(to_unsigned((i mod 2) * 2 + 4, 32)), i mod 4);
      axi_read("000000", (i * 3) mod 5);
      wait for 0 ns; assert last_read(2) = '1' report "enable bit readback missing" severity failure;
      axi_read("000100", i mod 3);
      wait for 0 ns; assert last_read(31 downto 24) = x"D5" report "bad ID" severity failure;
    end loop;

    two_reads;

    if SOFT_MODE then
      for f in 0 to 3 loop soft_frame(8 + 4 * (f mod 2)); end loop;
      wait until completed = 4;
      soft_bit(1, '1', '0'); soft_bit(2, '0', '0');
      sf_lost <= '1'; wait_cycles(1); sf_lost <= '0';
      wait until aborts = 1;
      soft_bit(3, '1', '0'); soft_bit(4, '0', '0');
      axi_write("000000", x"00000005", 0);
      wait until aborts = 2;
      wait_cycles(140); restart_while_blocked; soft_frame(12);
      wait until completed = 5;
    else
      for f in 0 to 7 loop rx_frame(f, 1 + (f * 7) mod 30); end loop;
      wait until completed = 8;
      rx_byte(16#42#, '0'); rx_byte(16#43#, '0');
      rx_v <= '0'; rx_lost <= '1'; wait_cycles(1); rx_lost <= '0';
      wait until aborts = 1;
      rx_byte(16#44#, '0'); rx_byte(16#45#, '0');
      rx_v <= '0'; axi_write("000000", x"00000005", 0);
      wait until aborts = 2;
      wait_cycles(140); restart_while_blocked; rx_frame(0, 17);
      wait until completed = 9;
    end if;

    axi_read("101100", 2);
    wait for 0 ns;
    if SOFT_MODE then assert unsigned(last_read) = 1 report "wrong soft post-reset completed count" severity failure;
    else assert unsigned(last_read) = 1 report "wrong RX post-reset completed count" severity failure; end if;
    wait_cycles(30);
    assert protocol_errors = 0 report "protocol monitor failed" severity failure;
    assert aw_count = 14 and w_count = 14 and b_count = 14 report "not exactly one response per AXI write" severity failure;
    assert ar_count = 27 and r_count = 27 report "not exactly one response per AXI read" severity failure;
    if SOFT_MODE then report "PASS soft: 5 frames, 3 aborts, 14 writes + 27 reads" severity note;
    else report "PASS rx: 9 frames, 3 aborts, 14 writes + 27 reads" severity note; end if;
    done <= true; wait for 20 ns; wait;
  end process;

  process begin
    wait for 2 ms;
    assert done report "global testbench timeout" severity failure;
  end process;
end architecture;
