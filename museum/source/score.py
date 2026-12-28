import numpy as np, json, soundfile as sf, sys, subprocess
from synth import *
from scipy.signal import butter,sosfilt
D=json.load(open('vo/dur.json')); m=midi
J=None
def inst():
    global J
    if J is None: J=I()
    return J
rng=np.random.default_rng(3)
def hum(x=.008): return rng.normal(0,x)
# ---------- foley (synthesised)
def bp(x,lo,hi,o=2): return sosfilt(butter(o,(lo,hi),'band',fs=SR,output='sos'),x)
def lp(x,f,o=2): return sosfilt(butter(o,f,'low',fs=SR,output='sos'),x)
def nz(d): return rng.standard_normal(int(d*SR))
def tt(d): return np.arange(int(d*SR))/SR
def clunk():
    d=.6;t=tt(d); x=np.sin(2*np.pi*(62+40*np.exp(-t*60))*t)*np.exp(-t*16)*.9; x+=bp(nz(d),900,3800)*np.exp(-t*160)*.9; k=int(.045*SR); y=np.zeros_like(x); y[k:]=(bp(nz(d),1800,6000)*np.exp(-t*240)*.5)[:-k]; x+=y; x+=np.sin(2*np.pi*120*t)*np.exp(-t*5)*.03; return x
def lampoff():
    d=.5;t=tt(d); return bp(nz(d),700,3000)*np.exp(-t*190)*.8+np.sin(2*np.pi*70*t)*np.exp(-t*22)*.7
def tick(f=2600): d=.08;t=tt(d); return np.sin(2*np.pi*f*t)*np.exp(-t*90)*.4+bp(nz(d),3000,9000)*np.exp(-t*300)*.25
def tap(): d=.12;t=tt(d); return np.sin(2*np.pi*(190+120*np.exp(-t*90))*t)*np.exp(-t*60)*.7+bp(nz(d),1500,5000)*np.exp(-t*280)*.25
def clink():
    d=1.8;t=tt(d); x=0
    for f,a,k in((1720,.5,5),(2630,.42,6),(4110,.3,8),(5480,.2,11),(873,.35,7),(7320,.12,16)): x=x+a*np.sin(2*np.pi*f*t+rng.random()*6)*np.exp(-t*k)
    return x*.6+bp(nz(d),1500,8000)*np.exp(-t*120)*.7+np.sin(2*np.pi*140*t)*np.exp(-t*28)*.6
def grain(): d=.05;t=tt(d); return bp(nz(d),3500,11000)*np.exp(-t*170)*.5+np.sin(2*np.pi*3900*t)*np.exp(-t*200)*.12
def sand(d): t=tt(d); return bp(nz(d),3000,12000)*(np.minimum(1,t/.15)*np.minimum(1,(d-t)/.3))*.12
def zipp(d=.8):
    t=tt(d); f=55+85*np.sin(np.pi*np.minimum(1,t/d))**.7; ph=np.cumsum(f)/SR; g=(np.mod(ph,1)<.32)*1.; x=bp(nz(d),1500,8500)*g; e=np.minimum(1,t/.05)*np.minimum(1,(d-t)/.05); return x*e*.55*(.6+.4*t/d)
def thud(p=1.):
    d=.7;t=tt(d); return np.sin(2*np.pi*(74*p+60*np.exp(-t*45))*t)*np.exp(-t*13)+bp(nz(d),300,2200)*np.exp(-t*50)*.6+bp(nz(d),2500,7000)*np.exp(-t*18)*.09
def whoosh(d=.7): t=tt(d); return bp(nz(d),250,1800)*np.sin(np.pi*t/d)**2*.35
def lockclick(): d=.2;t=tt(d); x=bp(nz(d),2200,7000)*np.exp(-t*420)*.9; k=int(.028*SR); y=np.zeros_like(x); y[k:]=x[:-k]*.55; return x+y+np.sin(2*np.pi*310*t)*np.exp(-t*110)*.3
def step(): d=.4;t=tt(d); return np.sin(2*np.pi*(95+50*np.exp(-t*70))*t)*np.exp(-t*34)*.6+bp(nz(d),700,2600)*np.exp(-t*85)*.35
def buzz(): d=.35;t=tt(d); return np.sign(np.sin(2*np.pi*100*t))*bp(nz(d),200,1500)*0+np.sin(2*np.pi*120*t)*np.sin(2*np.pi*31*t)*np.exp(-t*7)*.18
SFX=dict(clunk=clunk,off=lampoff,tick=tick,tap=tap,clink=clink,grain=grain,zip=zipp,thud=thud,whoosh=whoosh,lock=lockclick,step=step,sand=lambda:sand(6.4),buzz=buzz)
# ---------- helpers
def ch(M,i,ns,t,d,v,pan=0,send=.4,roll=0,dec=0):
    for j,n in enumerate(ns): M.add(inst()[i].note(m(n) if isinstance(n,str) else n,d,v,dec),t+j*roll+hum(.004),1,pan+(j-len(ns)/2)*.05,send)
def final(M,t,root='C',big=1.,d=4.0):
    """the missing last note: full, warm, and rung"""
    r=m(root+'3'); 
    for i,ns,v,p in(('cb',[r-24],.30,0),('vc',[r-12,r-5],.32,.25),('va',[r+4,r+7],.24,.1),('vn',[r+12,r+16,r+19],.22,-.25)): ch(M,i,ns,t,d,v*big,p,.55,0,1.7)
    ch(M,'f',[r-12,r,r+7,r+12,r+16],t,d,.30*big,0,.45,.012); ch(M,'harp',[r-12,r-5,r,r+4,r+7,r+12,r+16,r+19,r+24],t-.10,d,.16*big,-.15,.6,.028); M.add(inst()['glk'].note(r+36,3,.10*big),t,1,.2,.7); M.add(inst()['cbp'].note(r-24,1.2,.4*big),t,1,0,.3)
# ---------- cues
def m_97(M,c):
    q=c['q']; t0=c['m0']; mel=[('E',1),('E',1),('F',1),('G',1),('G',1),('F',1),('E',1),('D',1),('C',1),('C',1),('D',1),('E',1),('D',1.5),('C',.5)]
    har=[('C3','E4','G4')]*4+[('G2','D4','G4')]*2+[('C3','E4','G4')]+[('G2','D4','G4')]+[('C3','E4','G4')]*4+[('G2','D4','G4')]*2; t=t0; b=0
    for n,l in mel:
        if (b,n)==(13.5,'C'): pass
        for i,o,v,p in(('vn','5',.21,-.25),('va','4',.17,.15)): M.add(inst()[i].note(m(n+o),l*q*.98,v),t+hum(.006),1,p,.45)
        if b==int(b):
            h=har[int(b)]; M.add(inst()['vcp'].note(m(h[0]),.5,.42),t+hum(),1,.2,.35); M.add(inst()['cbp'].note(m(h[0]),.6,.34),t,1,.1,.3)
            if int(b)%2: ch(M,'va',h[1:],t,q*.5,.10,.2,.4)
        if b%4==0: M.add(inst()['bn'].note(m(har[int(b)][0]),.4,.25),t,1,.3,.4)
        t+=l*q; b+=l
    # waiting: one held low note
    M.add(inst()['vc'].note(m('G2'),c['fin']-c['wait'],.14),c['wait'],1,.2,.6); M.add(inst()['va'].note(m('F4'),1.8,.07),c['fin']-1.9,1,-.2,.6); M.add(inst()['vn'].note(m('B4'),1.0,.07),c['fin']-1.1,1,-.2,.6)
    final(M,c['fin'],'C',1.0,4.2)
def m_open(M,c):
    q=.49; A=[('B4',.5),('B4',.5),('D5',1.5),('B4',.5),('B4',1),('D5',2),('B4',.5),('D5',.5),('G5',1),('F#5',1.5),('E5',.5),('E5',1),('D5',1.6)]
    B=[('A4',.5),('B4',.5),('C5',1),('A4',1),('C5',.5),('A4',.0)] ; B=[('A4',.5),('C5',.5),('F#5',.5),('E5',.5),('D5',1),('F#5',1)]
    def play(ns,t,g=1.):
        for n,l in ns:
            if l>0: M.add(inst()['harp'].note(m(n),l*q+.9,.36*g),t+hum(.01),1,-.12,.6); M.add(inst()['glk'].note(m(n)+12,1.2,.055*g),t+hum(.01),1,.18,.7); t+=l*q
        return t
    t=c['m0']; play(A,t); bar=t+q
    for i,(r,x) in enumerate([('G2',('D4','G4')),('G2',('D4','G4')),('G2',('D4','B4')),('D3',('C4','F#4'))]):
        M.add(inst()['vcp'].note(m(r),.8,.26),bar+3*i*q,1,.2,.4)
        for k in(1,2): ch(M,'pp',x,bar+(3*i+k)*q,.5,.12,.1,.5)
    s=c['fin']-4*q-q*0; s=c['fin']-(.5+.5+.5+.5+1+1)*q; play(B,s,.9); 
    M.add(inst()['va'].note(m('D4'),c['fin']-c['sleep'],.08),c['sleep'],1,.1,.6); M.add(inst()['vc'].note(m('D3'),c['fin']-c['sleep'],.10),c['sleep'],1,.2,.6); ch(M,'vn',['C5'],s+2*q,2*q,.05,-.2,.6)
    final(M,c['fin'],'G',.85,4.4)
def m_link(M,c):
    s=.205; mo=['E5','D#5','E5','D#5','E5','B4','D5','C5']
    for t0,n in c['starts']:
        for i in range(n): M.add(inst()['p'].note(m(mo[i]),.5,.42*(1-.05*i)),t0+i*s+hum(.006),1,-.05,.45)
    f=c['fin']; t0=f-8*s
    M.add(inst()['vc'].note(m('E3'),8*s,.10),t0,1,.2,.5)
    for i,n in enumerate(mo): M.add(inst()['p'].note(m(n),.45,.40),t0+i*s,1,-.05,.4); M.add(inst()['vnp'].note(m(n),.4,.24),t0+i*s,1,.2,.4)
    final(M,f,'A',.95,4.2)
def m_lane(M,c):
    bars=[('C4','E4','G4','C5','E5'),('C4','D4','A4','D5','F5'),('B3','D4','G4','D5','F5'),('C4','E4','G4','C5','E5'),('B3','D4','G4','B4','F5')]
    seq=lambda b:[b[0],b[1],b[2],b[3],b[4],b[2],b[3],b[4]]*2
    for i,t in enumerate(c['drops']): M.add(inst()['p'].note(m(seq(bars[0])[i%16]),1.6,.40),t,1,0,.6)
    a,f=c['go'],c['fin']; s=(f-a)/80
    for b in range(5):
        for i,n in enumerate(seq(bars[b])):
            t=a+(b*16+i)*s; v=.30+.05*(i%4==0)+.03*b; M.add(inst()['f'].note(m(n),.35,v),t+hum(.003),1,(i%8-3.5)*.09,.35); M.add(inst()['vnp'].note(m(n)+12,.25,.12+.02*b),t,1,.25-(i%8)*.07,.35)
            if i%8==0: M.add(inst()['cbp'].note(m(bars[b][0])-24,.6,.40),t,1,0,.3); M.add(inst()['vcs'].note(m(bars[b][0])-12,.3,.3),t,1,.2,.35)
        ch(M,'vc',[bars[b][0]],a+b*16*s,16*s,.12+.02*b,.2,.45); ch(M,'vn',[bars[b][4]],a+b*16*s,16*s,.06+.02*b,-.2,.5)
    final(M,f,'C',1.05,4.2)
def m_zip(M,c):
    q=c['q']; A=['C5','C5','E5','E5','G5','G5','E5',0,'F5','F5','D5','D5','B4','B4','G4',0,'C5','C5','E5','E5','G5','G5','E5',0,'C6','C6','F#5','F#5','G5',0,0,0]
    B=['C3',0,'E3',0,'G3',0,'C3',0,'D3',0,'F3',0,'G2',0,'G2',0,'C3',0,'E3',0,'G3',0,'C3',0,'A2',0,'D3',0,'G2',0,0,0]
    for i,(a,b) in enumerate(zip(A,B)):
        t=c['m0']+i*q/2
        if a: M.add(inst()['vns'].note(m(a),.25,.20),t+hum(.004),1,-.2,.4); M.add(inst()['vnp'].note(m(a),.3,.20),t,1,-.1,.4)
        if b: M.add(inst()['vcp'].note(m(b),.4,.24),t,1,.2,.4)
    t=c['hit'] # the surprise
    for i,ns,v in(('vn',['G4','B4','D5','G5'],.42),('va',['B3','D4'],.40),('vc',['G2','D3'],.45),('cb',['G1'],.4),('hn',['G3','B3','D4'],.34),('tp',['D5','G5'],.16),('f',['G1','G2','D3','B3','D4','G4','B4','G5'],.55)): ch(M,i,ns,t,.55,v,0,.75)
    M.add(load(V+'Percussion/Timpani/Timpani3_Hit_v4_rr1_Sum.wav')*.9,t,1,0,.7)
    s=c['go']; q2=(c['fin']-s)/8
    for i,(a,b) in enumerate(zip(['C5','C5','E5','E5','G5','F5','D5','B4'],['C3','G3','C3','G3','E3','G2','G2','G2'])): 
        M.add(inst()['vnp'].note(m(a),.3,.32),s+i*q2,1,-.15,.4); M.add(inst()['p'].note(m(a),.4,.24),s+i*q2,1,0,.4); M.add(inst()['vcp'].note(m(b),.4,.34),s+i*q2,1,.2,.35)
    final(M,c['fin'],'C',.95,4.2)
def m_ads(M,c):
    q=c['q']; mel=[('C5',2),('D5',.5),('F5',.5),('E5',.5),('D5',.5),('G5',1),('G5',1),('G5',.5),('A5',.5),('E5',.5),('F5',.5),('D5',1),('D5',1),('D5',.5),('F5',.5),('E5',.5),('D5',.5),('C5',.5),('C6',.5),('B5',.5),('A5',.5),('G5',.5),('F5',.5),('E5',.5),('D5',.5)]
    bs=['C3','G3','G2','G3','C3','G3','C3','G3','G2','D3','G2','D3','C3','G3','G2','G2']; t=c['m0']
    for n,l in mel:
        k=max(1,int(l*2)) if l>=2 else 1
        for i,v,o,p in(('vns',.30,0,-.25),('fl',.13,12,.2),('tp',.045,0,.1)):
            for j in range(k): M.add(inst()[i].note(m(n)+o,l/k*q*.8,v),t+j*l/k*q,1,p,.3)
        t+=l*q
    for i,b in enumerate(bs):
        T_=c['m0']+i*q; M.add(inst()['vcs'].note(m(b),.25,.36),T_,1,.25,.3); M.add(inst()['cbp'].note(m(b),.4,.36),T_,1,.1,.25); M.add(inst()['bn'].note(m(b),.2,.25),T_,1,.3,.3)
        ch(M,'vas',['E4','G4'] if b[0] in'C' or i in(1,5,7,13) else ['F4','B4'],T_+q/2,.2,.22,.1,.3)
    M.add(inst()['p'].note(m('C5'),3.5,.5),c['one'],1,0,.8)
    s=c['go']; q2=(c['fin']-s)/8
    for i,(a,b) in enumerate(zip(['G4','F4','E4','D4','C4','C5','B4','D5'],[ 'C3',0,'G3',0,'E3',0,'G2',0])): 
        M.add(inst()['p'].note(m(a),.9,.24),s+i*q2,1,0,.5); 
        if b: M.add(inst()['p'].note(m(b),1.4,.20),s+i*q2,1,0,.5)
    final(M,c['fin'],'C',.8,4.2)
G1=[('G2',('B3','D4','F#4')),('D2',('A3','C#4','F#4'))]
def gym(M,t,b,bars,mel,g=1.,inst_='pp',strings=0):
    for i in range(bars):
        r,c_=G1[i%2]; T_=t+i*3*b; M.add(inst()[inst_].note(m(r),3*b,.44*g),T_+hum(),1,.05,.55); ch(M,inst_,c_,T_+b+hum(),2*b,.26*g,0,.55)
        if strings: ch(M,'vc',[r],T_,3*b,.08*strings,.2,.6); ch(M,'va',c_[:2],T_,3*b,.05*strings,.1,.6)
    for bt,n,l in mel: M.add(inst()['p'].note(m(n),l*b,.36*g),t+bt*b+hum(.01),1,-.05,.6)
GM=[(1,'F#5',1),(2,'A5',1),(3,'G5',1),(4,'F#5',1),(5,'C#5',1),(6,'B4',1),(7,'C#5',1),(8,'D5',1),(9,'A4',3)]
def m_hero(M,c):
    b=c['b']; mel=[(x+6,n,l) for x,n,l in GM]+[(18,'F#4',6)]+[(x+24,n,l) for x,n,l in GM]
    gym(M,c['m0'],b,12,mel,1.05,'pp',.8)
    # resolves on "It finished"
    f=c['fin']; ch(M,'p',['D2','A2','F#3','D4','F#4'],f,4,.34,0,.6,.02); M.add(inst()['p'].note(m('F#5'),4,.42),f,1,0,.7); ch(M,'vc',['D3'],f,3,.12,.2,.6); ch(M,'vn',['F#5'],f+.1,3,.06,-.2,.6)
    a,e=c['go'],c['fin2']; q=(e-a)/16
    H=[('G2',('B3','D4','F#4','B4')),('D3',('A3','D4','F#4','A4')),('E3',('G3','B3','E4','G4')),('A2',('A3','C#4','E4','G4'))]
    for i,(r,x) in enumerate(H):
        T_=a+i*4*q; ch(M,'vc',[r],T_,4*q,.20,.2,.45); ch(M,'cb',[m(r)-12],T_,4*q,.16,0,.4); ch(M,'va',x[:2],T_,4*q,.13,.1,.5); ch(M,'vn',[m(x[3])+0,m(x[2])+12],T_,4*q,.11,-.2,.5)
        for k in range(8): M.add(inst()['harp'].note(m(x[[0,1,2,3,2,3,1,2][k]])+(12 if k in(3,5) else 0),1.2,.24),T_+k*q/2,1,-.2,.5); 
        for k in range(4): M.add(inst()['vcp'].note(m(r)+(0 if k%2==0 else 7),.4,.40),T_+k*q,1,.2,.35); M.add(inst()['cbp'].note(m(r)-(12 if m(r)>40 else 0),.5,.34),T_+k*q,1,0,.25) if k%2==0 else 0
    for bt,n,l in[(1,'F#5',1),(2,'A5',2),(4,'G5',1),(5,'F#5',1),(6,'D5',2),(8,'B4',1),(9,'C#5',1),(10,'D5',2),(12,'E5',1),(13,'G5',1),(14,'C#6',2)]:
        M.add(inst()['f'].note(m(n),l*q,.34),a+bt*q,1,-.05,.45); M.add(inst()['vn'].note(m(n),l*q,.13),a+bt*q,1,-.25,.5); M.add(inst()['glk'].note(m(n)+12,1.2,.05),a+bt*q,1,.2,.6)
    final(M,e,'D',1.1,5.5)
def m_close(M,c):
    b=c['b']; gym(M,c['m0'],b,6,[(x+3,n,l) for x,n,l in GM]+[(15,'F#4',3)],1.0,'pp',1.0); M.add(inst()['p'].note(m('F#5'),2,.3),c['late'],1,0,.8); M.add(inst()['p'].note(m('C#5'),2,.26),c['late']+b,1,0,.8); final(M,c['fin'],'D',.8,5)
def m_tease(M,c):
    b=c['b']; gym(M,c['m0'],b,4,GM[:8] and [(x+3,n,l) for x,n,l in GM[:8]],1.05,'pp',1.1)
# ---------- mixdown
def vochain(x,r):
    if r!=SR: from math import gcd; g=gcd(SR,r); x=resample_poly(x,SR//g,r//g)
    x=sosfilt(butter(2,85,'high',fs=SR,output='sos'),x); x=x+.22*bp(x,2500,6000,1)+.10*lp(x,220,1); e=np.sqrt(lp(x*x,14,1).clip(1e-9)); g=np.minimum(1,(.10/e.clip(.02))**.4); return (x*g).astype('float32')
def build(name,film):
    dur=film['dur']; M=Mix(dur); globals()['m_'+film['music']](M,film['cue']); mus=M.out(film.get('rt',2.8),.55)
    S=Mix(dur)
    for e in film['sfx']:
        t,n,g=e[:3]; pan=e[3] if len(e)>3 else 0; S.add(SFX[n]().astype('float32'),t,g,pan,e[4] if len(e)>4 else .5)
    sfx=S.out(1.8,.5); Vv=Mix(dur); duck=np.zeros(len(mus),'float32')
    for t,k in film['vo']:
        x,r=sf.read(f'vo/{k}.wav'); x=vochain(x,r); Vv.add(x,t,1.55,0,.10); a,b=int((t-.12)*SR),int((t+len(x)/SR+.1)*SR); duck[max(0,a):b]=1
    k=int(.16*SR); duck=np.convolve(duck,np.hanning(k)/np.hanning(k).sum(),'same'); vo=Vv.out(1.1,.5); n=int(dur*SR)
    room=lp(rng.standard_normal((len(mus),2)).T,260).T*.0035
    x=(mus*(1-.42*duck)[:,None]*film.get('mg',1.45)+sfx*.8+vo+room)[:n]; fo=int(.5*SR); x[-fo:]*=np.linspace(1,0,fo)[:,None]**1.3; x[:200]*=np.linspace(0,1,200)[:,None]
    sf.write('tmp.wav',x,SR,subtype='FLOAT')
    j=json.loads(subprocess.run('ffmpeg -hide_banner -i tmp.wav -af loudnorm=I=-14.5:TP=-1.5:LRA=11:print_format=json -f null -'.split(),capture_output=True,text=True).stderr.rsplit('{',1)[1].join(['{','']))
    g=10**((-14.5-float(j['input_i']))/20); y=x*g; # soft limiter w/ lookahead
    pk=np.abs(y).max(1); la=int(.004*SR); from scipy.ndimage import maximum_filter1d,uniform_filter1d
    c=10**(-1.9/20); gr=np.minimum(1,c/maximum_filter1d(pk,2*la+1).clip(1e-6)); gr=uniform_filter1d(gr,la); y*=gr[:,None]; y=np.clip(y,-c,c); sf.write(f'mix_{name}.wav',y,SR,subtype='PCM_24')
    print(name,'in',j['input_i'],'peak',round(20*np.log10(np.abs(y).max()),2),'GRmin',round(gr.min(),2),flush=True)
