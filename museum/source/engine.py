import sys,os,json,ctypes,math,subprocess,functools; sys.path[:0]=['/home/claude/work/tools','/home/claude/work/ui']
import numpy as np, cv2; cv2.setNumThreads(2)
from tm import rd
F='/home/claude/work/render/final/'; W,H,FPS=1080,1920,30
_c=ctypes.CDLL('/home/claude/work/tools/comb.so')
_P={}
def P(n):
    if n not in _P:
        if len(_P)>22: _P.pop(next(iter(_P)))
        _P[n]=np.ascontiguousarray(rd(F+n+'.exr').astype(np.float32))
    return _P[n]
def meta(j): return json.load(open(F+'meta_'+j+'.json'))
def comb(ws,sat=.94,size=None):
    """ws: list (pass name, weight or rgb)"""
    ws=[(n,w) for n,w in ws if np.max(w)>1e-4]
    a0=P(ws[0][0]) if ws else None; h,w=a0.shape[:2] if ws else (H,W); o=np.zeros((h,w,3),np.uint8)
    if not ws: return o
    ps=(ctypes.POINTER(ctypes.c_float)*len(ws))(*[P(n).ctypes.data_as(ctypes.POINTER(ctypes.c_float)) for n,_ in ws])
    wv=np.array([np.broadcast_to(np.asarray(x,np.float32),3) for _,x in ws],np.float32).copy()
    _c.comb(len(ws),h*w,ps,wv.ctypes.data_as(ctypes.c_void_p),ctypes.c_float(sat),o.ctypes.data_as(ctypes.c_void_p)); return o
def clamp(x,a=0.,b=1.): return max(a,min(b,x))
def ease(x): x=clamp(x); return x*x*(3-2*x)
def out(x,p=3): x=clamp(x); return 1-(1-x)**p
def lamp(t): # old gallery lamp striking
    if t<0: return 0.
    f=int(t*FPS); return [.6,.1,.0,.75,.35,.9][f] if f<6 else 1.-.08*math.exp(-(t-.2)*3)
def zoomM(s,cx=W/2,cy=H/2,dx=0,dy=0): return np.array([[s,0,cx-s*cx+dx],[0,s,cy-s*cy+dy]],np.float64)
def warp(im,M): 
    if abs(M[0,0]-1)<1e-6 and abs(M[0,2])+abs(M[1,2])<1e-6: return im
    return cv2.warpAffine(im,M,(W,H),flags=cv2.INTER_CUBIC,borderMode=cv2.BORDER_REPLICATE)
def tq(q,M): q=np.asarray(q,np.float64); return q@M[:,:2].T+M[:,2]
def quad(im,src,q,mask=None,gain=1.,soft=0):
    """perspective-place src(rgb) on quad q in im"""
    h,w=src.shape[:2]; q=np.asarray(q,np.float32); x0,y0=np.floor(q.min(0)).astype(int)-2; x1,y1=np.ceil(q.max(0)).astype(int)+2; x0,y0=max(0,x0),max(0,y0); x1,y1=min(W,x1),min(H,y1)
    if x1<=x0 or y1<=y0: return
    sc=max(np.linalg.norm(q[1]-q[0])/w,1e-3)
    if sc<.75:
        nw,nh=int(w*sc*1.02),int(h*sc*1.02); src=cv2.resize(src,(nw,nh),interpolation=cv2.INTER_AREA); mask=None if mask is None else cv2.resize(mask,(nw,nh),interpolation=cv2.INTER_AREA); h,w=nh,nw
    A=cv2.getPerspectiveTransform(np.float32([[0,0],[w,0],[w,h],[0,h]]),q-np.float32([x0,y0])); sz=(x1-x0,y1-y0)
    s=cv2.warpPerspective(src,A,sz,flags=cv2.INTER_LINEAR,borderMode=cv2.BORDER_REPLICATE)
    m=cv2.warpPerspective(np.full((h,w),255,np.uint8) if mask is None else mask,A,sz,flags=cv2.INTER_LINEAR)
    m=m.astype(np.uint16)[:,:,None]; r=im[y0:y1,x0:x1]; 
    if gain!=1: s=cv2.convertScaleAbs(s,alpha=gain)
    r[:]=((s.astype(np.uint16)*m+r.astype(np.uint16)*(255-m)+127)//255).astype(np.uint8)
def rrmask(w,h,r): 
    m=np.zeros((h*2,w*2),np.uint8); r*=2; cv2.rectangle(m,(r,0),(w*2-r,h*2),255,-1); cv2.rectangle(m,(0,r),(w*2,h*2-r),255,-1)
    for x,y in((r,r),(w*2-r-1,r),(r,h*2-r-1),(w*2-r-1,h*2-r-1)): cv2.circle(m,(x,y),r,255,-1,cv2.LINE_AA)
    return cv2.resize(m,(w,h),interpolation=cv2.INTER_AREA)
# ---- type, set in Chrome so kerning and Arabic shaping are real
class Type:
    CSS="""@font-face{font-family:S;src:url(node_modules/@fontsource/instrument-sans/files/instrument-sans-latin-%d-normal.woff2);font-weight:%d}"""
    def __init__(s,ui):
        s.pg=ui.b.new_page(viewport=dict(width=1080,height=900),device_scale_factor=1); 
        css=''.join(s.CSS%(w,w) for w in(400,500,600,700))+''.join(f"@font-face{{font-family:S;src:url(node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-{w}-normal.woff2);font-weight:{w};unicode-range:U+0600-06FF,U+0750-077F,U+FB50-FDFF,U+FE70-FEFF}}" for w in(400,500,600,700))
        open('/home/claude/work/ui/type.html','w').write('<meta charset=utf8><style>'+css+'*{margin:0;box-sizing:border-box}html,body{background:transparent}#b{font-family:S;position:absolute;left:0;top:0;-webkit-font-smoothing:antialiased}</style><div id=b></div>'); s.pg.goto('file:///home/claude/work/ui/type.html'); s.c={}
    def html(s,h,w,ht):
        k=(h,w,ht)
        if k not in s.c:
            s.pg.set_viewport_size(dict(width=w,height=ht)); s.pg.evaluate("h=>{const b=document.getElementById('b');b.style.width='100%';b.style.height='100%';b.innerHTML=h;return document.fonts.ready.then(()=>1)}",h); s.pg.wait_for_timeout(60)
            a=cv2.imdecode(np.frombuffer(s.pg.screenshot(type='png',omit_background=True),np.uint8),-1); a=a if a.shape[2]==4 else np.dstack([a,np.full(a.shape[:2],255,np.uint8)]); s.c[k]=a[:,:,[2,1,0,3]].copy()
        return s.c[k]
    def line(s,t,size=50,wt=500,col='#fff',ls='-.012em',rtl=False):
        return s.html(f'<div style="width:1080px;text-align:center;font-size:{size}px;font-weight:{wt};color:{col};letter-spacing:{0 if rtl else ls};line-height:{int(size*1.4)}px;white-space:nowrap;direction:{"rtl" if rtl else "ltr"}">{t}</div>',1080,int(size*1.4))
def over(im,rgba,x,y,a=1.):
    x,y=int(round(x)),int(round(y)); h,w=rgba.shape[:2]; x0,y0=max(0,x),max(0,y); x1,y1=min(W,x+w),min(H,y+h)
    if x1<=x0 or y1<=y0 or a<=0: return
    s=rgba[y0-y:y1-y,x0-x:x1-x]; r=im[y0:y1,x0:x1]; m=(s[:,:,3:].astype(np.float32)*(a/255)); r[:]=(s[:,:,:3]*m+r*(1-m)+.5).astype(np.uint8)
def mult(im,rgba,q,a=1.): # ink on card
    quad(im,rgba[:,:,:3],q,(rgba[:,:,3]*a).astype(np.uint8))
# ---- finishing
_g=[None]
def finish(im,f,vign=.32,low=0.,grain=2.0,bloom=.22):
    if bloom:
        s=cv2.resize(im,(W//4,H//4),interpolation=cv2.INTER_AREA); hi=cv2.subtract(s,(150,150,150,0)); hi=cv2.GaussianBlur(hi,(0,0),9)+0; hi2=cv2.GaussianBlur(hi,(0,0),26); hi=cv2.addWeighted(hi,.55,hi2,.8,0); im=cv2.add(im,cv2.convertScaleAbs(cv2.resize(hi,(W,H),interpolation=cv2.INTER_LINEAR),alpha=bloom*2.6))
    k=(round(vign,3),round(low,3)); m=_vig(*k); im=cv2.multiply(im,m,scale=1/255.)
    if grain:
        if _g[0] is None:
            r=np.random.default_rng(1); n=r.normal(0,1,(H+256,W+256)).astype(np.float32); n=cv2.GaussianBlur(n,(0,0),.7); n/=n.std(); _g[0]=np.repeat((n*grain+128).clip(0,255).astype(np.uint8)[:,:,None],3,2)
        r=np.random.default_rng(f); a,b=r.integers(0,256,2); im=cv2.addWeighted(im,1,_g[0][a:a+H,b:b+W],1,-128)
    return im
@functools.lru_cache(64)
def _vig(v,low):
    y,x=np.mgrid[0:H,0:W].astype(np.float32); d=((x/W-.5)**2*1.1+(y/H-.48)**2)*2.2; m=1-v*np.clip(d,0,1)**1.2; m*=1-low*np.clip((y-1130)/360,0,1)**1.1; return np.repeat((m*255).astype(np.uint8)[:,:,None],3,2)
class Enc:
    def __init__(s,path,size=(W,H)): s.p=subprocess.Popen(['ffmpeg','-y','-v','error','-f','rawvideo','-pix_fmt','rgb24','-s',f'{size[0]}x{size[1]}','-r',str(FPS),'-i','-','-vf','scale=out_color_matrix=bt709:out_range=tv','-c:v','libx264','-preset','medium','-crf','20','-maxrate','11M','-bufsize','22M','-pix_fmt','yuv420p','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709',path],stdin=subprocess.PIPE)
    def w(s,im): s.p.stdin.write(im.tobytes())
    def close(s): s.p.stdin.close(); s.p.wait()
