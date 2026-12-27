#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-W-2.0
"""ORI encoder in GHDL against gr-dtv, symbol by symbol.   enc_test.py CONST RATE normal|short [FRAMES]     (CONST QPSK, 8PSK, 16APSK, 32APSK; RATE 1_2 ...)"""
import os, subprocess, sys, tempfile, numpy as np, time
from gnuradio import gr, dtv as D, blocks
H=os.path.dirname(os.path.abspath(__file__)); W=os.environ.get("GHDL_WORK",H+"/work/s2x")
con,rate,frame=sys.argv[1:4]; NF=int(sys.argv[4]) if len(sys.argv)>4 else 1; pil=int(os.environ.get("PILOTS","1"))
fs=D.FECFRAME_SHORT if frame=="short" else D.FECFRAME_NORMAL; r=getattr(D,"C"+rate); c=getattr(D,"MOD_"+con); S=D.STANDARD_DVBS2
rng=np.random.default_rng(5); ts=b"".join(b"\x47"+rng.integers(0,256,187,dtype=np.uint8).tobytes() for _ in range(60*(NF+3)))
tb=gr.top_block(); src=blocks.vector_source_b(list(ts),False); bb=D.dvb_bbheader_bb(S,fs,r,D.RO_0_20,D.INPUTMODE_NORMAL,D.INBAND_OFF,168,4000000); k1=blocks.vector_sink_b(); k2=blocks.vector_sink_c()
ch=[src,bb,D.dvb_bbscrambler_bb(S,fs,r),D.dvb_bch_bb(S,fs,r),D.dvb_ldpc_bb(S,fs,r,c),D.dvbs2_interleaver_bb(fs,r,c),D.dvbs2_modulator_bc(fs,r,c,D.INTERPOLATION_OFF),D.dvbs2_physical_cc(fs,r,c,D.PILOTS_ON if pil else D.PILOTS_OFF,0),k2]
tb.connect(*ch); tb.connect(bb,k1); tb.run(); bits=np.array(k1.data(),np.uint8); y=np.array(k2.data(),np.complex64)[::2]
K=int(sys.argv[5]) if len(sys.argv)>5 else None
if K is None:                                                # BBFRAME length = LDPC information length - BCH parity (192 except where S2 says otherwise; 168 short)
    N=16200 if frame=="short" else 64800; short={"1_4":3240,"1_2":7200,"3_4":11880,"4_5":12600,"5_6":13320}; n,m=map(int,rate.split("_")); L=short.get(rate,N*n//m) if frame=="short" else N*n//m
    K=L-(168 if frame=="short" else {"8_9":128,"9_10":128,"5_6":160,"2_3":160}.get(rate,192))
by=np.packbits(bits[:K*NF])
with tempfile.TemporaryDirectory(dir="/dev/shm") as d:
    open(d+"/i","w").write("\n".join(f"{b:02X}" for b in by)+"\n"); t=time.time()
    p=subprocess.run(["ghdl","-r","--work=work","--std=08","-frelaxed","--workdir="+W,"-P"+W,"tb_enc",f"-gCONST=mod_{con.lower()}",f"-gRATE=c{rate}",f"-gFRAME=fecframe_{frame}",f"-gPIL={pil}",f"-gBYTES={K//8}",f"-gFRAMES={NF}",f"-gFIN={d}/i",f"-gFOUT={d}/o","--ieee-asserts=disable"],capture_output=True,text=True)
    o=np.loadtxt(d+"/o",ndmin=2) if os.path.exists(d+"/o") and os.path.getsize(d+"/o") else np.zeros((0,3))
msg=[l for l in (p.stdout+p.stderr).split("\n") if l.strip() and "metavalue" not in l][:4]
x=(o[:,0]+1j*o[:,1])/32767 if len(o) else np.zeros(0); n=min(len(x),len(y)); nf=int((o[:,2]==o[:,2].max()).sum()) if len(o) else 0
if not n: print(con,rate,frame,"NO OUTPUT",msg); sys.exit(1)
sl=(16200 if frame=='short' else 64800)//{'QPSK':2,'8PSK':3,'16APSK':4,'32APSK':5}[con]//90; L=90*(sl+1)+(36*((sl-1)//16) if pil else 0); m=np.zeros(L,bool); i=90; k=0                    # payload mask of one frame: 90 header, then 36 pilots after every 16 slots of 90
while i<L:
    e=min(i+1440,L); m[i:e]=True; i=e+(36 if pil else 0)
m=np.resize(m,n); lv=1.0
if "APSK" in con:                                           # ORI puts the outer ring at 1.0, gr-dtv the average power: compare the payload at its own level
    lv=abs(np.vdot(y[:n][m],x[:n][m])/np.vdot(y[:n][m],y[:n][m])); x[:n][m]/=lv
e=np.abs(x[:n]-y[:n]); g=np.vdot(y[:n],x[:n])/np.vdot(y[:n],y[:n]); e2=e; wrong=int((e2>.1).sum()); full=len(x)==L*NF and nf==NF and int(o[-1,2])==int(o[:,2].max()); first=int(np.argmax(e2>.1)) if wrong else -1
print(f"{con} {rate} {frame} pilots {pil}: {'' if full else 'INCOMPLETE, '}{len(x)} of {L*NF} symbols, {NF} frame(s), {wrong} differ from gr-dtv (first at {first}), payload level {lv:.4f}, largest error {e2.max():.4f}, {time.time()-t:.0f} s",*msg)
sys.exit(wrong!=0 or not full)
