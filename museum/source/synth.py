import numpy as np, soundfile as sf, glob, re, os, functools
from scipy.signal import resample_poly, fftconvolve, butter, sosfilt
SR=48000; V='/home/claude/work/audio/vsco/'; NP='/home/claude/work/audio/npm/node_modules/@audio-samples/'
NN={'C':0,'D':2,'E':4,'F':5,'G':7,'A':9,'B':11}
def midi(s):
    m=re.match(r'([A-G])([#b]?)(-?\d)',s); return 12*(int(m[3])+1)+NN[m[1]]+{'#':1,'b':-1,'':0}[m[2]]
def load(p):
    x,r=sf.read(p,dtype='float32',always_2d=True)
    if x.shape[1]==1: x=np.repeat(x,2,1)
    if r!=SR:
        from math import gcd; g=gcd(SR,r); x=resample_poly(x,SR//g,r//g,axis=0).astype('float32')
    return x[:,:2]
load=functools.lru_cache(400)(load)
def f0(x):
    x=x[:,0]; n=int(.3*SR); s=min(len(x)//3,int(.25*SR)); y=x[s:s+n]*np.hanning(len(x[s:s+n])); c=np.fft.irfft(np.abs(np.fft.rfft(y,4*n))**2)[:n]; lo,hi=int(SR/2200),int(SR/28); k=lo+np.argmax(c[lo:hi]); return SR/k
class Inst:
    def __init__(s,pat,off=None,rel=.25,att=0,gain=1,trim=True,filt=None):
        s.z={}; s.rel=rel; s.att=att; s.gain=gain; s.trim=trim
        for p in sorted(glob.glob(pat)):
            if filt and not re.search(filt,p): continue
            m=re.search(r'[_/ ]([A-G][#b]?-?\d)(?=[_v.])',p[len(os.path.dirname(p)):]) 
            if m: s.z.setdefault(midi(m[1]),[]).append(p)
        if off is None:
            d=[]
            for k in sorted(s.z)[len(s.z)//3:len(s.z)//3+4]:
                d.append(round((69+12*np.log2(f0(load(s.z[k][0]))/440)-k)/12)*12)
            off=int(np.median(d))
        s.pk=None; s._n={}; s.off=off; s.z={k+off:v for k,v in s.z.items()}; s.rr=0
    def note(s,n,dur,vel=1.,dec=0):
        k=min(s.z,key=lambda q:abs(q-n)); s.rr+=1; pth=s.z[k][s.rr%len(s.z[k])]; x=load(pth)
        if s.pk:
            if pth not in s._n: s._n[pth]=s.pk/max(1e-4,np.percentile(np.abs(x[:int(1.2*SR)]).max(1),99.7))
            x=x*s._n[pth]
        if s.trim:
            e=np.abs(x).max(1); t=np.argmax(e>e.max()*.02); x=x[max(0,t-int(.004*SR)):]
        r=2**((n-k)/12)
        L=int((dur+s.rel)*SR); idx=np.arange(L)*r; idx=idx[idx<len(x)-2]; i=idx.astype(int); f=(idx-i)[:,None].astype('float32'); y=x[i]*(1-f)+x[i+1]*f
        env=np.ones(len(y),'float32'); a=int(max(s.att,.002)*SR); env[:a]=np.linspace(0,1,a)[:len(env)]; d=int(dur*SR); 
        if len(y)>d: env[d:]*=np.exp(-np.arange(len(y)-d)/(s.rel*SR/4.6)).astype('float32')
        if dec: env*=np.exp(-np.maximum(0,np.arange(len(env))/SR-.35)/dec).astype('float32')
        return y*env[:,None]*vel*s.gain
class Mix:
    def __init__(s,dur): s.dry=np.zeros((int((dur+6)*SR),2),'float32'); s.wet=np.zeros_like(s.dry); s.dur=dur
    def add(s,x,t,g=1.,pan=0.,send=.3):
        if x.ndim==1: x=np.repeat(x[:,None],2,1)
        i=int(round(t*SR)); 
        if i<0: x=x[-i:]; i=0
        n=min(len(x),len(s.dry)-i); 
        if n<=0: return
        l,r=np.cos((pan+1)*np.pi/4)*1.414,np.sin((pan+1)*np.pi/4)*1.414; y=x[:n]*np.array([l,r],'float32')*g
        s.dry[i:i+n]+=y; s.wet[i:i+n]+=y*send
    def out(s,rt=2.6,wet=.5):
        return (s.dry+wet*fftconvolve(s.wet,IR(rt),axes=0)[:len(s.dry)]).astype('float32')
@functools.lru_cache(8)
def IR(rt):
    r=np.random.default_rng(5); n=int(rt*1.2*SR); t=np.arange(n)/SR; o=np.zeros((n,2))
    for lo,hi,k in((60,300,1.0),(300,1200,1.05),(1200,4000,.8),(4000,11000,.45)):
        so=butter(2,(lo,hi),'band',fs=SR,output='sos'); o+=sosfilt(so,r.standard_normal((n,2)),axis=0)*np.exp(-6.9*t/(rt*k))[:,None]
    o[:int(.018*SR)]=0; o*=np.minimum(1,(t-.018)/.03).clip(0)[:,None]
    for d,g in((.011,.5),(.019,.35),(.027,.3),(.041,.22)): o[int(d*SR),0]+=g*6; o[int((d+.0037)*SR),1]+=g*6
    return (o/np.sqrt((o**2).sum(0)))*.9
def T(name,oct=None): return midi(name)
def I():
    d={}
    d['pp']=Inst(NP+'piano-velocity5/audio/*.ogg',0,.9,trim=False,gain=1.9); d['p']=Inst(NP+'piano-velocity9/audio/*.ogg',0,.9,trim=False,gain=1.25); d['f']=Inst(NP+'piano-velocity12/audio/*.ogg',0,.9,trim=False,gain=1.0)
    d['harp']=Inst(V+'Strings/Harp/*.wav',None,1.2); d['vc']=Inst(V+'Strings/Cello Section/susvib/*v1*.wav',None,.5,.08); d['vcp']=Inst(V+'Strings/Cello Section/pizzT/*.wav',None,.6,filt='v[12]'); d['vn']=Inst(V+'Strings/Violin Section/susVib/*v1*.wav',None,.5,.09); d['vnp']=Inst(V+'Strings/Violin Section/Pizz/*.wav',None,.6); d['va']=Inst(V+'Strings/Viola Section/susvib/*v1*.wav',None,.5,.08)
    d['vns']=Inst(V+'Strings/Violin Section/Spic/*v2*.wav',None,.35); d['vas']=Inst(V+'Strings/Viola Section/spic/*.wav',None,.35); d['vcs']=Inst(V+'Strings/Cello Section/spic/*.wav',None,.35)
    d['cbp']=Inst(V+'Strings/Solo Contrabass/Pizz/*.wav',12,.9); d['cb']=Inst(V+'Strings/Solo Contrabass/SusVib/*v1*.wav',None,.6,.1); d['fl']=Inst(V+'Woodwinds/Flute/susvib/*.wav',None,.25,.03); d['bn']=Inst(V+'Woodwinds/Bassoon/stac/*.wav',None,.3); d['cl']=Inst(V+'Woodwinds/Clarinet/susLong/*v2*.wav',None,.25,.03)
    d['hn']=Inst(V+'Brass/F Horn/sus/*v2*.wav',None,.4,.03); d['tp']=Inst(V+'Brass/Trumpet/sus/*.wav',None,.3,.01); d['glk']=Inst(V+'Percussion/Glock/*.wav',12,2.0)
    for k in('harp','vcp','vnp','cbp','bn','vns','vas','vcs','glk'): d[k].pk=.5
    for k in('vc','va','vn','cb','fl','cl','hn','tp'): d[k].pk=.33
    return d
if __name__=='__main__':
    for k,v in I().items(): print(k,len(v.z),v.off,min(v.z),max(v.z))
