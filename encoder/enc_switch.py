#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""Random mode changes from frame to frame (S2 and S2X, normal and short, pilots on and off) through ORI's encoder, against gr-dtv.   enc_switch.py SEED FRAMES GAPS [short]
WRAP=1: through ORI's board wrapper, which takes the mode from a byte in front of the frame"""
import os, re, subprocess, sys, tempfile, numpy as np
from gnuradio import gr, dtv as D, blocks
H=os.path.dirname(os.path.abspath(__file__)); W=os.environ.get("GHDL_WORK",H+"/work/s2x"); seed,NF,gaps=map(int,sys.argv[1:4]); only=len(sys.argv)>4
src=open(H+"/../ext/dvb_fpga/rtl/dvb_utils_pkg.vhd").read(); en=lambda t:[w.strip() for w in re.sub(r"--.*","",re.search(r"type %s is \((.*?)\);"%t,src,re.S)[1]).replace("\n","").split(",")]
C,R,F=en("constellation_t"),en("code_rate_t"),en("frame_type_t")
N2={"1_4":16008,"1_3":21408,"2_5":25728,"1_2":32208,"3_5":38688,"2_3":43040,"3_4":48408,"4_5":51648,"5_6":53840,"8_9":57472,"9_10":58192}; S2={"1_4":3072,"1_3":5232,"2_5":6312,"1_2":7032,"3_5":9552,"2_3":10632,"3_4":11712,"4_5":12432,"5_6":13152,"8_9":14232}
WR=os.environ.get("WRAP")=='1'; M=[]; ok={"QPSK":list(N2),"8PSK":["3_5","2_3","3_4","5_6","8_9","9_10"],"16APSK":["2_3","3_4","4_5","5_6","8_9","9_10"],"32APSK":["3_4","4_5","5_6","8_9","9_10"]}
for c,rs in ok.items():
    for t,T in (("normal",N2),("short",S2)): M+=[(c,r,t,T[r]) for r in rs if r in T]
X=[("QPSK","13_45","normal",18528),("QPSK","9_20","normal",28968),("QPSK","11_20","normal",35448),("8PSK","23_36","normal",41208),("8PSK","25_36","normal",44808),("8PSK","13_18","normal",46608),
   *[("QPSK",r,"short",k) for r,k in (("11_45",3792),("4_15",4152),("14_45",4872),("7_15",7392),("8_15",8472),("32_45",11352))],*[("8PSK",r,"short",k) for r,k in (("7_15",7392),("8_15",8472),("26_45",9192),("32_45",11352))]]
if only: M=[m for m in M if m[2]=="short"]; X=[m for m in X if m[2]=="short"]
S2N=["QPSK 1_4","QPSK 1_3","QPSK 2_5","QPSK 1_2","QPSK 3_5","QPSK 2_3","QPSK 3_4","QPSK 4_5","QPSK 5_6","QPSK 8_9","QPSK 9_10","8PSK 3_5","8PSK 2_3","8PSK 3_4","8PSK 5_6","8PSK 8_9","8PSK 9_10","16APSK 2_3","16APSK 3_4","16APSK 4_5","16APSK 5_6","16APSK 8_9","16APSK 9_10","32APSK 3_4","32APSK 4_5","32APSK 5_6","32APSK 8_9","32APSK 9_10"]
S2XN={("QPSK","13_45","normal"):132,("QPSK","9_20","normal"):134,("QPSK","11_20","normal"):136,("8PSK","23_36","normal"):142,("8PSK","25_36","normal"):144,("8PSK","13_18","normal"):146,**{("QPSK",r,"short"):216+2*i for i,r in enumerate("11_45 4_15 14_45 7_15 8_15 32_45".split())},**{("8PSK",r,"short"):228+2*i for i,r in enumerate("7_15 8_15 26_45 32_45".split())}}
def config(c,r,t,p): return S2XN[c,r,t]+p if (c,r,t) in S2XN else (t=="short")*64+p*32+S2N.index(f"{c} {r}")+1        # the wrapper's config byte
rng=np.random.default_rng(seed); seq=[]
if "PART" in os.environ:                                     # PART=i/n: every mode with and without pilots, shuffled, the i-th of n parts
    i,n=map(int,os.environ["PART"].split("/")); A=[(*m,q) for m in M+X for q in (0,1)]; seq=[A[k] for k in np.random.default_rng(77).permutation(len(A))[i::n]]; NF=len(seq)
else:
  for k in range(NF): L=X if rng.random()<.5 else M; seq.append((*L[rng.integers(len(L))],int(rng.integers(2))))
def ref(c,r,t,K,p,sd):
    fs=D.FECFRAME_SHORT if t=="short" else D.FECFRAME_NORMAL; rr=getattr(D,"C"+r); cc=getattr(D,"MOD_"+c); S=D.STANDARD_DVBS2; g=np.random.default_rng(sd); ts=b"".join(b"\x47"+g.integers(0,256,187,dtype=np.uint8).tobytes() for _ in range(150))
    tb=gr.top_block(); bb=D.dvb_bbheader_bb(S,fs,rr,D.RO_0_20,D.INPUTMODE_NORMAL,D.INBAND_OFF,168,4000000); k1=blocks.vector_sink_b(); k2=blocks.vector_sink_c()
    ch=[blocks.vector_source_b(list(ts),False),bb,D.dvb_bbscrambler_bb(S,fs,rr),D.dvb_bch_bb(S,fs,rr),D.dvb_ldpc_bb(S,fs,rr,cc),D.dvbs2_interleaver_bb(fs,rr,cc),D.dvbs2_modulator_bc(fs,rr,cc,D.INTERPOLATION_OFF),D.dvbs2_physical_cc(fs,rr,cc,D.PILOTS_ON if p else D.PILOTS_OFF,0),k2]
    tb.connect(*ch); tb.connect(bb,k1); tb.run(); y=np.array(k2.data(),np.complex64)[::2]; slots=(16200 if t=="short" else 64800)//{"QPSK":2,"8PSK":3,"16APSK":4,"32APSK":5}[c]//90
    n=90*(slots+1)+(36*((slots-1)//16) if p else 0); return np.packbits(np.array(k1.data()[:K],np.uint8)),y[:n]
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    ys=[]
    with open(d+"/i","w") as f:
        for i,(c,r,t,K,p) in enumerate(seq):
            b,y=ref(c,r,t,K,p,seed*1000+i); ys.append(y); f.write((f"{config(c,r,t,p):02X} {len(b)}\n" if WR else f"{C.index('mod_'+c.lower())} {R.index('C'+r)} {F.index('fecframe_'+t)} {p} {len(b)}\n")+"".join(f"{v:02X}\n" for v in b))
    q=subprocess.run(["ghdl","-r","--work=work","--std=08","-frelaxed","--workdir="+W,"-P"+W,"tb_wrap" if WR else "tb_switch",f"-gFRAMES={NF}",f"-gGAPS={gaps}",f"-gFIN={d}/i",f"-gFOUT={d}/o","--ieee-asserts=disable"],capture_output=True,text=True)
    o=np.loadtxt(d+"/o",ndmin=2) if os.path.exists(d+"/o") and os.path.getsize(d+"/o") else np.zeros((0,3))
x=(o[:,0]+1j*o[:,1])/32767; bad=0; at=0; ends=np.flatnonzero(o[:,2]==o[:,2].max())+1 if len(o) else []
for i,((c,r,t,K,p),y) in enumerate(zip(seq,ys)):
    s=x[at:at+len(y)]; m=np.ones(len(y),bool); m[:90]=False
    if p:
        for a in range(90+1440,len(y),1476): m[a:a+36]=False
    if len(s)==len(y):
        if "APSK" in c: s=s.copy(); s[m]/=abs(np.vdot(y[m],s[m])/np.vdot(y[m],y[m]))
        w=int((np.abs(s-y)>.01).sum())
    else: w=len(y)
    e=i<len(ends) and ends[i]==at+len(y); at+=len(y); bad+=(w>0) or not e
    if w or not e: print(f"  frame {i} {c} {r} {t} pilots {p}: {w} symbols wrong, end of frame {'right' if e else 'WRONG'}")
print("board wrapper," if WR else "",f"seed {seed}, gaps {gaps}: {NF} frames, {sum(m[:4] in X for m in seq)} of them S2X, {len({m for m in seq})} different modes, {len(x)} symbols (expected {at}): {bad} bad frames",*[l for l in (q.stdout+q.stderr).split("\n") if "error" in l.lower()][:3]); sys.exit(bad!=0)
