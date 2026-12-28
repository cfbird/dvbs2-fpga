#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Does ISE build the front end as it is written?   check_netlist.py [other dvb_front.vhd]
ISE 14.7 synthesises dvb_front with the settings of the B210 image and writes the result as a netlist; ISE's own simulator (ISim) runs that on 3000 noisy samples, without and with pauses between them, and every symbol must be the same as from the source.
The other simulations read the source, so a fault of the synthesis cannot show in them.  In the whole image ISE may build the same source in another way: for that build.sh runs check_dsp.py on the finished layout, and make_test.py numbers compares the chip.
Needs ISE, and YOSYS as for check_front.py.  About two minutes."""
import os, subprocess, sys, tempfile; import numpy as np
H = os.path.dirname(os.path.abspath(__file__)); R = H + "/../../demod/rtl/"; sys.path.insert(0, H + "/../../demod/sim"); from signals import frames, channel
front = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.abspath(R + "dvb_front.vhd"); FCW = -21476000; ISE = os.environ.get("XILINX_SETTINGS", os.path.expanduser("~/Xilinx/14.7/ISE_DS/settings64.sh"))
XST = """set -tmpdir "tmp"
set -xsthdpdir "xst"
run
-ifn front.prj
-ofn front
-ofmt NGC
-p xc6slx150-3-fgg484
-top dvb_front
-opt_mode Speed
-opt_level 2
-keep_hierarchy No
-netlist_hierarchy As_Optimized
-glob_opt AllClockNets
-lc Auto
-reduce_control_sets Auto
-fsm_extract YES -fsm_encoding Auto
-fsm_style LUT
-ram_extract Yes
-ram_style Auto
-rom_extract Yes
-rom_style Auto
-shreg_extract YES
-shreg_min_size 2
-resource_sharing YES
-use_dsp48 Auto
-iobuf NO
-register_duplication YES
-register_balancing Yes
-move_first_stage YES
-move_last_stage YES
-optimize_primitives YES
-use_clock_enable Auto
-use_sync_set Auto
-use_sync_reset Auto
-equivalent_register_removal YES
"""
WRAP = """library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity front_net is port (clk, rst : in std_logic; fcw : in signed(31 downto 0); s_valid : in std_logic; s_ready : out std_logic; s_re, s_im : in signed(15 downto 0); m_valid : out std_logic; m_re, m_im : out signed(11 downto 0); rate : out signed(24 downto 0)); end entity;
architecture a of front_net is
  component dvb_front port (clk, rst, s_valid : in std_logic; s_ready, m_valid : out std_logic; fcw : in std_logic_vector(31 downto 0); s_re, s_im : in std_logic_vector(15 downto 0); m_re, m_im : out std_logic_vector(11 downto 0); rate : out std_logic_vector(24 downto 0)); end component;
  signal a, b : std_logic_vector(11 downto 0); signal r : std_logic_vector(24 downto 0);
begin
  u : dvb_front port map (clk, rst, s_valid, s_ready, m_valid, std_logic_vector(fcw), std_logic_vector(s_re), std_logic_vector(s_im), a, b, r); m_re <= signed(a); m_im <= signed(b); rate <= signed(r);
end architecture;
"""
x = channel(frames(6, 2)[0].ravel(), 14., cfo=.01, ppm=30., pn=.0015)[:3000]
with tempfile.TemporaryDirectory() as d:
    def sh(c):
        r = subprocess.run(["bash", "-c", f'source "{ISE}" > /dev/null; [ -f "{H}/local.sh" ] && source "{H}/local.sh"; {c}'], cwd=d, capture_output=True, text=True)
        if r.returncode: sys.exit(f"{c.split()[0]} failed:\n" + (r.stdout + r.stderr)[-1500:])
        return r.stdout
    os.makedirs(d + "/tmp"); x.tofile(d + "/in.i16"); np.savetxt(d + "/in.txt", x.reshape(-1, 2), fmt="%d"); open(d + "/front.xst", "w").write(XST); open(d + "/wrap.vhd", "w").write(WRAP)
    open(d + "/front.prj", "w").write("".join(f'vhdl work "{f}"\n' for f in (os.path.abspath(R + "dvb_demod_pkg.vhd"), os.path.abspath(R + "cordic_rot.vhd"), front)))
    open(d + "/tb.vhd", "w").write(open(H + "/../../demod/sim/tb_front.vhd").read().replace("entity work.dvb_front generic map (LANES) port map", "entity work.front_net port map").replace("wait for 100 ns", "wait for 2 us"))       # the first 100 ns belong to the start of Xilinx' models
    open(d + "/tb.prj", "w").write('vhdl work "net.vhd"\nvhdl work "wrap.vhd"\nvhdl work "tb.vhd"\n'); open(d + "/run.tcl", "w").write("run all\nquit\n")
    subprocess.run(["sh", H + "/../../demod/sim/fast.sh", "dvb_front", H + "/../../demod/sim/run_front.cpp", H + "/../../decoder/work/run_front5", "-gLANES=5", *[os.path.abspath(R + f + ".vhd") for f in ("dvb_demod_pkg", "cordic_rot", "dvb_front")]], check=True, stderr=subprocess.DEVNULL)      # the source, if it is newer than the program
    subprocess.run([H + "/../../decoder/work/run_front5", d + "/in.i16", d + "/src.txt", str(FCW), "0"], check=True, capture_output=True); b = np.loadtxt(d + "/src.txt", int); fail = len(b) < 1000 or not b.any()
    sh("xst -ifn front.xst -ofn front.syr"); sh("netgen -sim -ofmt vhdl -w front.ngc net.vhd")
    for gap in (0, 70):
        sh(f'fuse -prj tb.prj -o tb.exe -generic_top "FIN=in.txt" -generic_top "FOUT=net.txt" -generic_top "FCW={FCW}" -generic_top "GAP={gap}" work.tb_front'); sh("./tb.exe -tclbatch run.tcl")
        a = np.loadtxt(d + "/net.txt", int); n = min(len(a), len(b)); bad = int((a[:n] != b[:n]).any(1).sum()) + abs(len(a) - len(b)); fail |= bad > 0; print(f"pauses up to {gap} clocks: {len(a)} symbols, {bad} different between the netlist and the source")
sys.exit(fail)
