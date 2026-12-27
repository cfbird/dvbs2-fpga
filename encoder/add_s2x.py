#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Adds the 16 S2X QPSK/8PSK modes (normal + short) to a clean checkout of dvb_fpga.  add_s2x.py <dvb_fpga dir> <dvb_s2x_tables.hh>"""
import re, sys, os
R,H=sys.argv[1:3]; hh=open(H).read()
NORM={"C13_45":("B2",18720),"C9_20":("B3",29160),"C11_20":("B4",35640),"C23_36":("B7",41400),"C25_36":("B8",45000),"C13_18":("B9",46800)}
SHORT={"C11_45":("C1",3960),"C4_15":("C2",4320),"C14_45":("C3",5040),"C7_15":("C4",7560),"C8_15":("C5",8640),"C26_45":("C6",9360),"C32_45":("C7",11520)}
ALL=list(NORM)+list(SHORT)
def rd(p): return open(f"{R}/{p}").read()
def wr(p,s): open(f"{R}/{p}","w").write(s)
def sub(s,a,b,n=1): assert s.count(a)==n,(s.count(a),a); return s.replace(a,b)
def ints(s): return [int(v) for v in re.findall(r"\d+",re.sub(r"//.*","",s))]
# 1. LDPC tables as CSV
for fr,N,T in (("NORMAL",64800,NORM),("SHORT",16200,SHORT)):
    for rate,(t,K) in T.items():
        b=re.search(r"struct DVB_S2X_TABLE_%s\s*\{(.*?)\n\};"%t,hh,re.S)[1]; g=lambda k:ints(re.search(r"\b%s\[\]\s*=\s*\{(.*?)\}"%k,b,re.S)[1])
        assert int(re.search(r"\bK = (\d+)",b)[1])==K and int(re.search(r"\bN = (\d+)",b)[1])==N and abs(K/N-eval(rate[1:].replace("_","/")))<1e-9
        deg,ln,pos=[v for v in g("DEG") if v],[v for v in g("LEN") if v],g("POS"); rows=[]; i=0
        for d,l in zip(deg,ln):
            for _ in range(l): rows.append(pos[i:i+d]); i+=d
        assert i==len(pos) and len(rows)==K//360 and max(pos)<N-K
        wr(f"misc/ldpc/ldpc_table_FECFRAME_{fr}_{rate}.csv","\n".join(",".join(map(str,r)) for r in rows)+"\n")
# 2. generator: any number of row groups
p="misc/ldpc_tables_to_ram.py"; s=rd(p)
s=sub(s,r"_(C\d_\d+).csv",r"_(C\d+_\d+).csv")
a=s.index("        # Two stages is enough"); b=s.index("        yield (table.frame_type, table.code_rate), count_cfg"); s=s[:a]+s[b:]
q="".join(f'    ("fecframe_normal", "{r}"): {(64800-K)//360},\n' for r,(_,K) in NORM.items())+"".join(f'    ("fecframe_short", "{r}"): {(16200-K)//360},\n' for r,(_,K) in SHORT.items())
s=sub(s,'    ("fecframe_short", "C8_9"): 5,\n','    ("fecframe_short", "C8_9"): 5,\n    # DVB-S2X\n'+q)
s=sub(s,'    count_cfg = dict(_generateRowCountRom(tables))\n','    count_cfg = dict(_generateRowCountRom(tables))\n    stages = max(len(x) for x in count_cfg.values())\n\n    def _vector(values):\n        values = list(values) + [1] * (stages - len(values))\n        return "(" + ", ".join(f"{i} => {v}" for i, v in enumerate(values)) + ")"\n')
s=sub(s,'''        f"  -- Record with LDPC metadata",
''','''        f"  -- Each table is a sequence of groups of rows of the same length; this is the highest",
        f"  -- number of such groups (stages) in any table",
        f"  constant LDPC_MAX_STAGES : integer := {stages};",
        f"",
        f"  -- Record with LDPC metadata",
''')
s=sub(s,'''        f"    stage_0_loops: integer;",
        f"    stage_0_rows: integer;",
        f"    stage_1_loops: integer;",
        f"    stage_1_rows: integer;",
''','''        f"    last_stage: integer;",
        f"    loops: integer_vector_t(0 to LDPC_MAX_STAGES - 1);",
        f"    rows: integer_vector_t(0 to LDPC_MAX_STAGES - 1);",
''')
a=s.index("        result_tuple = ["); b=s.index("        package_body += [",a); s=s[:a]+s[b:]
s=sub(s,'''            f"        stage_0_loops => {count_cfg[key][0][0]},",
            f"        stage_0_rows => {count_cfg[key][0][1]},",
            f"        stage_1_loops => {count_cfg[key][1][0]},",
            f"        stage_1_rows => {count_cfg[key][1][1]});",
''','''            f"        last_stage => {len(count_cfg[key]) - 1},",
            f"        loops => {_vector([x[0] for x in count_cfg[key]])},",
            f"        rows => {_vector([x[1] for x in count_cfg[key]])});",
''')
s=sub(s,'(addr => -1, q => -1, stage_0_loops => -1, stage_0_rows => -1, stage_1_loops => -1, stage_1_rows => -1)','(addr => -1, q => -1, last_stage => -1, loops => (others => -1), rows => (others => -1))')
wr(p,s)
# 3. table reader
p="rtl/axi_ldpc_table.vhd"; s=rd(p)
s=sub(s,"  type ldpc_metadata_unsigned_t is record","  type stage_array_t is array (0 to LDPC_MAX_STAGES - 1) of unsigned(7 downto 0);\n\n  type ldpc_metadata_unsigned_t is record")
s=re.sub(r"    stage_0_loops : unsigned.*?stage_1_rows  : unsigned\(7 downto 0\);\n","    last_stage    : unsigned(numbits(LDPC_MAX_STAGES) - 1 downto 0);\n    loops         : stage_array_t;\n    rows          : stage_array_t;\n",s,1,re.S)
a=s.index("  begin\n    return (\n      addr "); b=s.index("  end;",a)
s=s[:a]+'''    variable loops      : stage_array_t;
    variable rows       : stage_array_t;
  begin
    for i in stage_array_t'range loop
      loops(i) := to_unsigned(result.loops(i) - 1, 8);
      rows(i)  := to_unsigned(result.rows(i) - 1, 8);
    end loop;

    return (
      addr       => to_unsigned(result.addr, numbits(LDPC_DATA_TABLE'length)),
      q          => to_unsigned(result.q, LDPC_Q_WIDTH),
      last_stage => to_unsigned(result.last_stage, numbits(LDPC_MAX_STAGES)),
      loops      => loops,
      rows       => rows
    );
'''+s[b:]
s=sub(s,"signal stage             : unsigned(0 downto 0);","signal stage             : unsigned(numbits(LDPC_MAX_STAGES) - 1 downto 0);")
s=re.sub(r"  row_cnt_max <= .*?metadata\.stage_1_rows;\n","  row_cnt_max <= metadata.rows(to_integer(stage));\n",s,1,re.S)
s=re.sub(r"  loop_cnt_max <= .*?metadata\.stage_1_loops;\n","  loop_cnt_max <= metadata.loops(to_integer(stage));\n",s,1,re.S)
s=sub(s,"loop_cnt = loop_cnt_max and stage = 1 and","loop_cnt = loop_cnt_max and stage = metadata.last_stage and")
s=re.sub(r"stage_0_loops => \(others => 'U'\),.*?stage_1_rows  => \(others => 'U'\)\)","last_stage    => (others => 'U'),\n                          loops         => (others => (others => 'U')),\n                          rows          => (others => (others => 'U')))",s,1,re.S)
s=sub(s,"              if stage = 0 then\n","              if stage /= metadata.last_stage then\n")
wr(p,s)
# 4. rates, code lengths
p="rtl/dvb_utils_pkg.vhd"; s=rd(p); s=sub(s,"    C5_6, C8_9, C9_10);","    C5_6, C8_9, C9_10,\n    -- DVB-S2X, normal FECFRAME\n    "+", ".join(NORM)+",\n    -- DVB-S2X, short FECFRAME\n    "+", ".join(SHORT)+");"); wr(p,s)
p="rtl/ldpc/ldpc_pkg.vhd"; s=rd(p)
f=lambda fmt:"".join(fmt.format(f="normal",F="NORMAL",r=r,K=K,q=(64800-K)//360) for r,(_,K) in NORM.items())+"".join(fmt.format(f="short",F="SHORT",r=r,K=K,q=(16200-K)//360) for r,(_,K) in SHORT.items())
def after(s,line,new): assert s.count(line)==1,line; return s.replace(line,line+"\n    -- DVB-S2X\n"+new.rstrip("\n"))
m=re.search(r".*return LDPC_TABLE_FECFRAME_NORMAL_C5_6;.*",s)[0]; s=after(s,m,f("    if frame_type = fecframe_{f} and code_rate = {r} then return LDPC_TABLE_FECFRAME_{F}_{r}; end if;\n"))
m=re.search(r".*fecframe_short  and code_rate = C8_9   then result := 5;.*",s)[0]; s=after(s,m,f("    if frame_type = fecframe_{f} and code_rate = {r} then result := {q}; end if;\n"))
m=re.search(r".*fecframe_short  and code_rate = C8_9   then result := 14_400;.*",s)[0]; s=after(s,m,f("    if frame_type = fecframe_{f} and code_rate = {r} then result := {K}; end if;\n"))
wr(p,s)
# 5. baseband frame lengths
p="rtl/axi_bbframe_length_enforcer.vhd"; s=rd(p); n=21
s=sub(s,"          when C8_9 => return 9;\n","          when C8_9 => return 9;\n          -- DVB-S2X\n"+"".join(f"          when {r} => return {n+len(NORM)+i};\n" for i,r in enumerate(SHORT)))
s=sub(s,"          when C9_10 => return 20;\n","          when C9_10 => return 20;\n          -- DVB-S2X\n"+"".join(f"          when {r} => return {n+i};\n" for i,r in enumerate(NORM)))
s=sub(s,"std_logic_array_t(0 to 20)",f"std_logic_array_t(0 to {20+len(ALL)})")
L=[K-192 for _,K in NORM.values()]+[K-168 for _,K in SHORT.values()]
s=sub(s,"    20 => get_value_for_rom(58_192)\n","    20 => get_value_for_rom(58_192),\n    -- DVB-S2X\n"+",\n".join(f"    {n+i} => get_value_for_rom({v//1000}_{v%1000:03d})" for i,v in enumerate(L))+"\n"); wr(p,s)
# 6. PLS codes and header
p="rtl/plframe_header_pkg.vhd"; s=rd(p)
c=lambda d:"        -- DVB-S2X, these are the PLS code without the pilots bit\n"+"".join(f"        when {r} => return {v};\n" for r,v in d.items())
s=sub(s,"        when C9_10 => return 11;\n","        when C9_10 => return 11;\n"+c(dict(C13_45=132,C9_20=134,C11_20=136,C11_45=216,C4_15=218,C14_45=220,C7_15=222,C8_15=224,C32_45=226)))
s=sub(s,"        when C9_10 => return 17;\n","        when C9_10 => return 17;\n"+c(dict(C23_36=142,C25_36=144,C13_18=146,C7_15=228,C8_15=230,C26_45=232,C32_45=234)))
s=sub(s,'      code := modcode(7 downto 2) & (type_code and "01");','      -- DVB-S2X: 7 bits for the mode (which includes the frame length) plus the pilots bit\n      code := modcode(7 downto 1) & type_code(0);')
a=s.index("  function get_pls_rom_addr (",s.index("package body")); b=s.index("    if not has_pilots then",a)
s=s[:b]+'''    -- DVB-S2X: use the PLS code itself, S2 only goes up to 127
    if addr >= 128 then
      if (frame_type = fecframe_normal) /= (addr < 216) then
        return -1; -- Code rate doesn't exist for this frame length
      end if;
      if has_pilots then
        return addr + 1;
      end if;
      return addr;
    end if;
'''+s[b:]
s=sub(s,"  function get_pls_rom return std_logic_array_t;\n","  function get_pls_rom return std_logic_array_t;\n\n  -- DVB-S2X modes use a different PL header format\n  function is_s2x_mode (\n    constant constellation : in constellation_t;\n    constant code_rate     : in code_rate_t) return boolean;\n")
b=s.rindex("  function get_pls_rom_addr ("); s=s[:b]+"  function is_s2x_mode (\n    constant constellation : in constellation_t;\n    constant code_rate     : in code_rate_t) return boolean is\n    variable modcode       : integer := get_modcode(constellation, code_rate);\n  begin\n    return modcode >= 128;\n  end function is_s2x_mode;\n\n"+s[b:]
wr(p,s)
p="rtl/axi_physical_layer_header.vhd"; s=rd(p)
s=sub(s,"  signal modulation_index : std_logic;\n","  signal modulation_index : std_logic;\n  signal is_s2x           : std_logic;\n  signal rotate           : std_logic;\n")
s=sub(s,"  modulation_addr <= '0' & modulation_index & header_sr(89);","  -- DVB-S2X rotates the PLS code (but not the SOF) by 90 degrees\n  rotate          <= is_s2x when header_sr_cnt >= SOF'length else '0';\n  modulation_addr <= rotate & modulation_index & header_sr(89);")
s=sub(s,"        modulation_index <= '0';\n        header_sr_cnt    <= (others => '0');","        modulation_index <= '0';\n        header_sr_cnt    <= (others => '0');\n        is_s2x           <= '0';\n        if is_s2x_mode(s_constellation, s_code_rate) then\n          is_s2x         <= '1';\n        end if;")
wr(p,s)
# 7. 8PSK column order 102
p="rtl/axi_bit_interleaver.vhd"; s=rd(p)
s=sub(s,"  signal interleaved_3c_210        : std_logic_vector(3*TDATA_WIDTH - 1 downto 0);\n","  signal interleaved_3c_210        : std_logic_vector(3*TDATA_WIDTH - 1 downto 0);\n  signal interleaved_3c_102        : std_logic_vector(3*TDATA_WIDTH - 1 downto 0);\n")
s=sub(s,"    iter_3_columns : for column in 0 to 2 generate","    interleaved_3c_102(3*TDATA_WIDTH - (3 * row + 0) - 1) <= ram_rd_data(1)(TDATA_WIDTH - row - 1);\n    interleaved_3c_102(3*TDATA_WIDTH - (3 * row + 1) - 1) <= ram_rd_data(0)(TDATA_WIDTH - row - 1);\n    interleaved_3c_102(3*TDATA_WIDTH - (3 * row + 2) - 1) <= ram_rd_data(2)(TDATA_WIDTH - row - 1);\n\n    iter_3_columns : for column in 0 to 2 generate")
s=sub(s,"              rd_data_sr(interleaved_3c_210'range) <= mirror_bits(interleaved_3c_210);\n","              rd_data_sr(interleaved_3c_210'range) <= mirror_bits(interleaved_3c_210);\n            elsif cfg_rd_code_rate = C25_36 or cfg_rd_code_rate = C13_18 or cfg_rd_code_rate = C7_15 or\n                  cfg_rd_code_rate = C8_15 or cfg_rd_code_rate = C26_45 then -- DVB-S2X\n              rd_data_sr(interleaved_3c_102'range) <= mirror_bits(interleaved_3c_102);\n")
wr(p,s)
# 8. the board wrapper's in-band config byte: bit 7 was unused, all S2X PLS codes have it set
p="rtl/inline_config_adapter.vhd"; s=rd(p)
X=[(132+2*0,"normal","qpsk","C13_45"),(134,"normal","qpsk","C9_20"),(136,"normal","qpsk","C11_20"),(142,"normal","8psk","C23_36"),(144,"normal","8psk","C25_36"),(146,"normal","8psk","C13_18"),
   (216,"short","qpsk","C11_45"),(218,"short","qpsk","C4_15"),(220,"short","qpsk","C14_45"),(222,"short","qpsk","C7_15"),(224,"short","qpsk","C8_15"),(226,"short","qpsk","C32_45"),
   (228,"short","8psk","C7_15"),(230,"short","8psk","C8_15"),(232,"short","8psk","C26_45"),(234,"short","8psk","C32_45")]
new="""      if transport_header_vld = '1' and config_word(7) = '1' then
        -- DVB-S2X: the config word is the PLS code itself (EN 302 307-2, table 17a), whose bit 7 is always set and
        -- whose bit 0 selects pilots
        cfg.pilots <= config_word(0);

        case to_integer(unsigned(config_word(7 downto 1) & '0')) is
"""+"".join(f"          when {n} => cfg.frame_type <= {'fecframe_'+f+';':17s} cfg.constellation <= mod_{c}; cfg.code_rate <= {r};\n" for n,f,c,r in X)+"""
          when others =>
            dbg_decode_error <= '1';
            cfg              <= (unknown, unknown, unknown, 'U');

            report sformat("Unable to decode DVB-S2X PLS code: %x / %r / %d", fo(config_word), fo(config_word), fo(config_word))
            severity Error;
        end case;

        if bbf_sync_word /= x"B8" then
          dbg_bbf_synch_error <= '1';
          report sformat("BBF synchronization error. Expected 0xB8 but got %r", fo(bbf_sync_word))
            severity Error;
        end if;

      elsif transport_header_vld = '1' then
"""
s=sub(s,"      if transport_header_vld = '1' then\n",new); wr(p,s)
