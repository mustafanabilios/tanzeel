import sys; sys.path[:0]=['/home/claude/work/tools','/home/claude/work/ui','/home/claude/work/audio']
from engine import *; from uishot import UI
import random
ui=UI(2); ty=Type(ui); Dv=json.load(open('/home/claude/work/audio/vo/dur.json'))
LANG=os.environ.get('FLANG','en')
import ar as AR
SM=rrmask(804,1730,96)
A='Atlas-OS-4.2-arm64.iso'
CARDS=dict(
 ox=('97%','Artist unknown','Light on hope. Never completed.','No. 97'),
 blue=('Please Keep This App Open','Durational work, ongoing','Phone, velvet, one very long night.','No. 2'),
 ochre=('Link','Bronze, twenty minutes','Visitors are kindly asked to start again from the beginning.','No. 3'),
 green=('Patience','Sand, glass, one connection','Running time varies. Kindly bring lunch.','No. 4'),
 plum=('final_FINAL_v3.zip','Marble, contents unknown','Opening it requires a second app.','No. 5'),
 pink=('Eight Ads and a File','Mixed media','The file is believed to be in the middle.','No. 6'),
 teal=('Tanzeel','This piece is not on display.','It finished.',''))
def cardhtml(c):
    ar=LANG=='ar'; t,a,b,n=(AR.CARDS if ar else CARDS)[c]; mus=AR.MUS if ar else 'The Museum of Unfinished Files'; fs=250 if len(t)<6 else 190 if len(t)<9 else 118 if len(t)<21 else 104
    return f'<div style="padding:62px 84px;width:1200px;height:810px;color:#1b1917;position:relative;{"direction:rtl;" if ar else ""}"><div style="font-size:31px;font-weight:600;letter-spacing:{0 if ar else "-.005em"};color:#6b655c">{mus}</div><div style="position:absolute;left:84px;right:60px;bottom:70px"><div style="font-size:{fs}px;font-weight:600;letter-spacing:-.035em;line-height:.98;text-wrap:balance">{t}</div><div style="font-size:60px;font-weight:500;margin-top:34px;letter-spacing:{0 if ar else "-.015em"}">{a}</div><div style="font-size:{68 if c=="teal" and "finished" in b or b=="خلصت." else 52}px;font-weight:{600 if c=="teal" and ("finished" in b or b=="خلصت.") else 400};margin-top:10px;color:{"#1b1917" if c=="teal" and ("finished" in b or b=="خلصت.") else "#4d483f"};letter-spacing:{0 if ar else "-.012em"};line-height:1.3;max-width:1000px">{b}</div></div><div style="position:absolute;{"left" if ar else "right"}:84px;top:62px;font-size:31px;font-weight:500;color:#6b655c">{n}</div></div>'
def caps(im,t,L,y=1476,size=52):
    for c in L:
        a,b,s=c[:3]
        rtl=LANG=='ar'
        if rtl: s=AR.CAP.get(s,s)
        if a<=t<b:
            k=min(1,(t-a)/.13+.25)*min(1,(b-t)/.10); g=ty.line(s,size,500,'#fff',rtl=rtl); sh=ty.line(s,size,500,'#000',rtl=rtl); 
            over(im,cv2.GaussianBlur(sh,(0,0),9),0,y+2,k*.75); over(im,g,0,y,k)
def bigtype(im,t,words,y=900,size=92,col='#fff',wt=500):
    """words: [(time,word)], set on one line, each word lands with the voice"""
    s=' '.join(w for _,w in words); D_='rtl' if LANG=='ar' else 'ltr'
    # word x-extents
    k=('wx',s,size,wt)
    if k not in ty.c:
        ty.pg.evaluate("()=>1"); acc=[]
        for i in range(len(words)):
            h=' '.join(f'<span style="opacity:{1 if j==i else 0}">{w}</span>' for j,(_,w) in enumerate(words)); acc.append(ty.html(f'<div style="width:1080px;text-align:center;font-size:{size}px;font-weight:{wt};color:{col};letter-spacing:{0 if LANG=='ar' else '-.022em'};direction:{D_};line-height:{int(size*1.4)}px;white-space:nowrap">{h}</div>',1080,int(size*1.4)))
        ty.c[k]=acc
    for (a,_),g in zip(words,ty.c[k]):
        if t>=a: p=out((t-a)/.28); over(im,g,0,y+14*(1-p),min(1,(t-a)/.12+.15))
def addquad(im,src,q,g=1.):
    lay=np.zeros_like(im); quad(lay,src,q); im[:]=cv2.addWeighted(im,1,lay,g,0)
def card(c,t,d,z0=1.0,z1=1.05,rake=1.):
    q=meta('CD_'+c)['C_'+c]['card']; s=z0+(z1-z0)*ease(t/d)*1.; M=zoomM(s,540,940,0,-10); im=warp(comb([('C_'+c,rake)]),M); ink=ty.html(cardhtml(c),1200,810); mult(im,ink,tq(q,M),.94); return im
def phoneshot(c,shot,z=1.0,cy=600,dy=0,w=1.,sg=1.):
    """shot: rgb UI image or None (screen off)"""
    q=meta('PH_'+c)['P_'+c]['screen']; M=zoomM(z,540,cy,0,dy)
    if shot is None: im=warp(comb([('P_'+c,w)]),M); return im
    mean=(cv2.resize(shot,(8,16),interpolation=cv2.INTER_AREA).astype(np.float32)/255).reshape(-1,3).mean(0)**1.5
    im=warp(comb([('P_'+c,w*1.7),('P_'+c+'_scr',mean*12*sg)]),M); quad(im,shot,tq(q,M),SM); return im
def canvas97(p=97,txt='Almost there.',dim=1.):
    return ty.html(f'<div style="width:1120px;height:700px;background:#000;position:relative;color:#fff"><div style="position:absolute;left:0;right:0;top:150px;text-align:center;font-size:230px;font-weight:500;letter-spacing:-.04em;line-height:1">{p}%</div><div style="position:absolute;left:150px;top:438px;width:820px;height:26px;border-radius:13px;background:#2b2b2e"><div style="width:{p}%;height:26px;border-radius:13px;background:#fff"></div></div><div style="position:absolute;left:0;right:0;top:506px;text-align:center;font-size:46px;color:#a9a9ad;font-weight:500">{txt}</div></div>',1120,700)[:,:,:3]
def R1(t,key=1.,amb=.55,bar=1.,z=1.,cy=700,txt='Almost there.'):
    M=zoomM(z,540,cy); mm=meta('R1')['R1']; im=warp(comb([('R1_amb',amb),('R1_key',key*1.05),('R1_scr',.8*bar)]),M)
    if bar>0: quad(im,canvas97(97,txt),tq(mm['canvas'],M),None,bar)
    return im
def endcard(t,d,line='Built to finish.',sub='On the App Store'):
    ls='-.02em'
    if LANG=='ar': line=AR.END; sub=AR.SUB['Kindly' in sub]; ls='0'
    mm=meta('R9')['R9']; M=zoomM(1.0+.035*ease(t/d),540,900); on=lamp(t-.02); im=warp(comb([('R9',on),('R9_scr',np.array([.10,.62,.66])*1.1*on)]),M)
    ic=cv2.cvtColor(cv2.imread('/home/claude/work/ref/Tanzeel/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),cv2.COLOR_BGR2RGB) if 'ic' not in ty.c else ty.c['ic']; ty.c['ic']=ic
    q=tq(mm['canvas'],M); c=q.mean(0); qi=c+(q-c)*.99
    if on>0: quad(im,ic,qi,None,.25+.75*on)
    ink=ty.html(f'<div style="width:1320px;height:600px;color:#1b1917;text-align:center;padding-top:74px"><div style="font-size:168px;font-weight:600;letter-spacing:-.04em;line-height:1">Tanzeel</div><div style="font-size:84px;font-weight:500;letter-spacing:{ls};direction:{"rtl" if LANG=="ar" else "ltr"};margin-top:26px">{line}</div><div style="font-size:60px;color:#5b554b;font-weight:500;margin-top:30px;direction:{"rtl" if LANG=="ar" else "ltr"}">{sub}</div></div>',1320,600); mult(im,ink,tq(mm['card'],M),.95*min(1,on+.1)); return im
def T0(p,parts,state='',sub=None,size=6.0,**k):
    g=p*size; s=dict(p=round(p,4),parts=[round(x,3) for x in parts],name=A,size=f'{g:.1f} GB of {size:.1f} GB',sub=sub or f'{int(p*100)}% • {g:.1f} GB of {size:.1f} GB',state=state,rows=DONE); s.update(k); return s
DONE=[]
def rows_done():
    r=[]
    for i,(n,s,c) in enumerate([('Physiology-Lectures.pdf','46.0 MB • 11 minutes ago','#12452b')]):
        r.append(f'<div class=gl style="left:14px;top:{382+i*84}px;width:374px;height:72px"><div class=ic style="left:13px;top:13px;width:46px;height:46px;border-radius:30px;background:{c}"><svg width=20 height=24 viewBox="0 0 20 24" fill=none stroke="#3ee07f" stroke-width=2.3 stroke-linejoin=round><path d="M3 2h8l6 6v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M11 2v6h6"/></svg></div><div class=t style="left:73px;top:16px;font-size:15.5px;font-weight:600">{n}</div><div class="t d" style="left:73px;top:40px;font-size:12.5px">{s}</div><svg style="position:absolute;right:18px;top:28px" width=22 height=16 viewBox="0 0 22 16" fill=none stroke="#3ee07f" stroke-width=2.2><path d="M1 8c5-9 15-9 20 0-5 9-15 9-20 0z"/><circle cx=11 cy=8 r=3 fill="#3ee07f"/></svg></div>')
    return r
DONE=rows_done()
def wadr(t0):
    if LANG=='ar': return [(t0+.05,AR.WADR[0]),(t0+.35,AR.WADR[1]),(t0+1.0,AR.WADR[2])]
    return wadr_en(t0)
def wadr_en(t0): # words of "With all due respect," across the recorded line
    return [(t0+.05,'With'),(t0+.30,'all'),(t0+.62,'due'),(t0+1.0,'respect,')]
# ================= films
def film_97():
    fin=14.75; W0=6.75; e0=15.75; d=19.0
    def fr(t):
        if t<3.55: return R1(t,lamp(t-.42),.10+.45*ease((t-.42)/.5),1.,1.02+.045*t/3.5,720),.42
        if t<W0-.15: return card('ox',t-3.55,3.1),.0
        if t<8.95:
            im=R1(t,0,.05,.55,1.35,700); im=cv2.convertScaleAbs(cv2.GaussianBlur(im,(0,0),16),alpha=.42); bigtype(im,t,wadr(W0)); return im,0
        if t<e0:
            u=t-8.95; k=clamp((t-13.4)/(fin-13.4)); p=.97+.03*k**.9
            if t<13.4: s=T0(.97,[1]*7+[.76],sub='Waiting for the internet — continues by itself',col='#ffb14a')
            elif t<fin: s=T0(p,[1]*7+[.76+.24*k])
            else: s=T0(1,[1]*8,'done','46% ') ; s['sub']='6.0 GB • just now'
            s['tm']='9:41'; z=1.0+.42*ease(u/2.2)+.03*u/6; return phoneshot('ox',ui.shot('transfers',s),z,585,40*ease(u/2.2),lamp(u)*1.05,1.+(1.2*math.exp(-(t-fin)*3) if t>=fin else 0)),.62
        return endcard(t-e0,d-e0),0
    v=[(.5,'a1'),(3.72,'a2'),(W0,'wadr'),(9.05,'a3'),(10.95,'a4'),(16.05,'end')]
    c=[(.5,1.6,'Exhibit one.'),(1.6,3.45,'Ninety-seven Percent.'),(9.05,10.75,'we finish ours.'),(10.95,12.4,'When the connection drops,'),(12.4,13.4,'Tanzeel waits.'),(13.4,15.6,'Then it carries on.')]
    fx=[(.42,'clunk',.9),(3.5,'whoosh',.25),(6.55,'off',.9),(8.95,'clunk',.9),(13.4,'tap',.35),(13.85,'tick',.16),(14.3,'tick',.18),(14.7,'tick',.22),(e0,'clunk',.6)]
    return dict(name='01-ninety-seven',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='97',cue=dict(q=.425,m0=.55,wait=9.2,fin=fin),wadr=W0)
def film_open():
    fin=14.95; W0=7.45; e0=15.9; d=19.2
    def R2(t,z,bar=.41,tt=0.):
        # day and night go past; the phone does not get to sleep
        ph=clamp((tt-1.0)/5.6)*2.5; day=max(0,math.sin(ph*2*math.pi)); night=max(0,-math.sin(ph*2*math.pi)); M=zoomM(z,540,980,0,-60*(z-1.12)/.3)
        dn=['Tuesday','Wednesday','Thursday'][min(2,int(ph+.0001))]; 
        im=warp(comb([('R2_amb',.42+.35*day),('R2_key',lamp(tt-.35)*.95),('R2_sun',np.array([1.,.84,.66])*2.4*day),('R2_moon',2.3*night),('R2_scr',1.3)]),M)
        s=ty.html(f'<div style="width:804px;height:1730px;background:linear-gradient(#fbfbfd,#e9e9ef);color:#111;text-align:center;position:relative"><div style="position:absolute;left:0;right:0;top:120px;font-size:62px;font-weight:600;color:#77777d">{dn}</div><div style="position:absolute;left:60px;right:60px;top:430px;font-size:126px;font-weight:600;letter-spacing:-.035em;line-height:1.08">Please keep this app open</div><div style="position:absolute;left:90px;top:1130px;width:624px;height:34px;border-radius:17px;background:#cfcfd6"><div style="width:{int(41+2*ph/2.5)}%;height:34px;border-radius:17px;background:#111"></div></div><div style="position:absolute;left:0;right:0;top:1210px;font-size:84px;font-weight:600">{int(41+2*ph/2.5)}%</div></div>',804,1730)[:,:,:3]
        quad(im,s,tq(meta('R2')['R2']['screen'],M),SM,.93); return im
    def fr(t):
        if t<W0-.2: return R2(t,1.12+.30*ease(t/7.3),tt=t),.8
        if t<9.6: im=cv2.convertScaleAbs(cv2.GaussianBlur(R2(t,1.5,tt=6.6),(0,0),20),alpha=.16); bigtype(im,t,wadr(W0)); return im,0
        if t<e0:
            u=t-9.6; z=1.0+.0*u
            if t<11.55: s=ui.shot('transfers',T0(.41,[1,1,1,.28,0,0,0,0],tm='2:46')); return phoneshot('blue',s,1.12,640,30,lamp(u)),.62
            if t<12.45: return phoneshot('blue',None,1.12+.02*(t-11.55),640,30,.42),.62
            k=clamp((t-12.7)/(fin-12.7)); p=.41+.59*(k**1.05); mi=int(47+k*9); on=ease((t-12.45)/.35); dn=t>=fin
            s=ui.shot('lock',dict(p=round(p,3),day='Tuesday 5 January',tm=f'2:{mi:02d}' ,sp='9.6 MB/s',left=f'{int((1-p)*617)//60} m {int((1-p)*617)%60:02d} s left',on=round(on,2),done=dn)); z=1.14+.34*ease((t-12.6)/1.8)
            return phoneshot('blue',s,z,1090,-50*ease((t-12.6)/1.8)+30,.42+.08*on,1.3*on+(1.5*math.exp(-(t-fin)*3) if dn else 0)),.62
        return endcard(t-e0,d-e0),0
    v=[(.45,'b1'),(3.75,'b2'),(W0,'wadr'),(9.7,'b3'),(12.3,'b4'),(16.2,'end')]
    c=[(.45,1.5,'Exhibit two.'),(1.5,3.5,'Please Keep This App Open.'),(3.75,5.25,'A durational work.'),(5.25,7.15,'It has not slept since Tuesday.'),(9.7,12.0,'ours is allowed to sleep.'),(12.3,13.55,'Lock your phone.'),(13.55,15.7,'Tanzeel keeps going.')]
    fx=[(.35,'clunk',.8),(7.25,'off',.9),(9.6,'clunk',.8),(11.55,'lock',.9),(12.45,'tap',.3),(e0,'clunk',.6)]
    return dict(name='02-please-keep-this-app-open',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='open',cue=dict(m0=.55,sleep=11.7,fin=fin),wadr=W0)
def film_link():
    fin=18.35; W0=10.05; no=12.25; e0=19.3; d=22.6
    def R3(t,z,k=1.,am=.6,anim=None,cy=1010):
        M=zoomM(z,540,cy); im=comb([('R3_amb',am),('R3_key',k)])
        if anim is not None:
            i=int(clamp(anim,0,9)); b=meta(f'R3a_{i}_10')['R3a']['box']; s=comb([(f'R3a_{i:02d}',1.)]); h,w=s.shape[:2]; im[b[1]:b[1]+h,b[0]:b[0]+w]=s
        return warp(im,M)
    def fr(t):
        if t<5.35: return R3(t,1.0+.30*ease(t/5.3),lamp(t-.38),.12+.48*ease((t-.38)/.4)),.6
        if t<W0-.2: return card('ochre',t-5.35,4.6),0
        if t<no-.05: im=cv2.convertScaleAbs(cv2.GaussianBlur(R3(t,1.3,.5,.3),(0,0),20),alpha=.13); bigtype(im,t,wadr(W0)); return im,0
        if t<13.75: u=t-no+.05; return R3(t,1.42-.10*ease(u/1.4),1,1.,(t-no-.28)/.30*9 if t>no+.28 else 0),.6
        if t<e0:
            u=t-13.75; bg=T0(.63,[1,1,1,1,1,.04,0,0],'err','Link expired at 63%',col='#ff9f38')
            if t<15.75: s=ui.shot('refresh',dict(k=round(ease(u/.35),3),bg=bg,ty=int(clamp((u-.45)/.7)*34) if u<1.2 else 34,tap=1 if 1.62<u<1.80 else 0)); z,cy,dy=1.0+.30*ease(u/1.2),930,-40*ease(u/1.2)
            elif t<16.1: a=1-ease((t-15.75)/.3); s=ui.shot('refresh',dict(k=round(a,3),bg=T0(.63,[1,1,1,1,1,.04,0,0]),ty=34)); z,cy,dy=1.3,930-345*(1-a),-40+80*(1-a)
            else:
                k=clamp((t-16.1)/(fin-16.1)); p=.63+.37*k; pr=[1]*5+[clamp(.04+.96*k),k,k]; s=ui.shot('transfers',T0(p,pr) if t<fin else T0(1,[1]*8,'done','6.0 GB • just now')); z,cy,dy=1.3+.14*ease((t-16.1)/1.5),585,40
            return phoneshot('ochre',s,z,cy,dy,lamp(u),1.+(1.4*math.exp(-(t-fin)*3) if t>=fin else 0)),.62
        return endcard(t-e0,d-e0),0
    v=[(.45,'c1'),(2.75,'c2'),(5.5,'c3'),(W0,'wadr'),(no,'c4'),(13.95,'c5'),(19.6,'end')]
    c=[(.45,1.65,'Exhibit three.'),(1.65,2.6,'Link.'),(2.75,3.5,'Bronze.'),(3.5,5.3,'It lasted twenty minutes.'),(no,13.3,'no.'),(13.95,15.35,'A fresh link.'),(15.35,16.55,'The same file.'),(16.55,18.9,'Tanzeel Pro carries on.')]
    s=.205; fx=[(.38,'clunk',.8),(5.3,'whoosh',.25),(9.85,'off',.9),(no-.05,'clunk',.8),(no+.56,'clink',.75),(15.37,'tap',.5),(e0,'clunk',.6)]
    return dict(name='03-link-expired',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='link',cue=dict(starts=[(.6,5),(2.3,7),(4.3,5),(5.9,6),(7.6,5),(9.0,3)],fin=fin),wadr=W0)
def grains(im,x,y0,drop,t,starts,M,rate=1.,r=2.6):
    for s in starts:
        u=t-s
        if 0<=u<.42:
            y=y0+drop*min(1,(u/.40)**2); p=tq([(x+math.sin(s*9)*1.2,y)],M)[0]; cv2.circle(im,(int(p[0]*16),int(p[1]*16)),int(r*16*M[0,0]),(246,214,150),-1,cv2.LINE_AA,4); cv2.line(im,(int(p[0]),int(p[1]-12*u*M[0,0]*2)),(int(p[0]),int(p[1])),(205,170,110),1,cv2.LINE_AA)
def film_lane():
    fin=17.55; W0=8.75; go=10.95; e0=18.5; d=21.8; drops=[.55+i*.78 for i in range(11)]
    def R4(t,z,k,am):
        M=zoomM(z,540,880); im=warp(comb([('R4_amb',am),('R4_key',k)]),M); m=meta('R4')['R4']; grains(im,m['neck'][0],m['neck'][1],m['bottom'][1]-m['neck'][1],t,drops,M,r=3.4); return im
    def fr(t):
        if t<5.5: return R4(t,1.+.22*ease(t/5.4),lamp(t-.38),.12+.5*ease((t-.38)/.4)),.62
        if t<W0-.2: return card('green',t-5.5,3.1),0
        if t<go: im=cv2.convertScaleAbs(cv2.GaussianBlur(comb([('R4b',.5)]),(0,0),22),alpha=.12); bigtype(im,t,wadr(W0)); return im,0
        if t<13.2:
            u=t-go; M=zoomM(1.10-.10*ease(u/1.6),540,900); im=warp(comb([('R4b',lamp(u)*1.05)]),M); m=meta('R4b')['R4b']
            for i,n in enumerate(m['necks']):
                if u<.02+i*.045: continue
                a=tq([n,(n[0],n[1]+m['drop']*min(1,(u-i*.045)/.25))],M); cv2.line(im,(int(a[0][0]*16),int(a[0][1]*16)),(int(a[1][0]*16),int(a[1][1]*16)),(250,222,160),2,cv2.LINE_AA,4)
            return im,.35
        if t<e0:
            u=t-13.2; k=clamp((t-13.35)/(fin-13.35)); r=random.Random(5); pr=[clamp(k*(1+.22*r.random())+.0*i) if k<1 else 1 for i in range(16)]; p=sum(pr)/16
            s=T0(p,pr,chip=16,chipx=262,chs=round(1+.18*math.exp(-u*5),3)) if t<fin else T0(1,[1]*16,'done','6.0 GB • just now'); z=1.0+.46*ease(u/1.3)
            return phoneshot('green',ui.shot('transfers',s),z,585,40*ease(u/1.3),lamp(u),1.+(1.4*math.exp(-(t-fin)*3) if t>=fin else 0)),.62
        return endcard(t-e0,d-e0),0
    v=[(.45,'d1'),(2.85,'d2'),(5.65,'d3'),(W0,'wadr'),(go+.08,'d4'),(13.3,'d5'),(18.8,'end')]
    c=[(.45,1.6,'Exhibit four.'),(1.6,2.7,'Patience.'),(2.85,5.4,'Sand, glass, one connection.'),(go+.08,13.0,'we brought sixteen.'),(13.3,15.25,'Up to sixteen connections.'),(15.25,16.25,'One file.'),(16.25,18.1,'Tanzeel Pro.')]
    fx=[(.38,'clunk',.8),(5.45,'whoosh',.25),(8.55,'off',.9),(go,'clunk',.8),(go+.1,'sand',.7),(e0,'clunk',.6)]+[(x+.38,'grain',.5) for x in drops if x<5.2]
    return dict(name='04-patience',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='lane',cue=dict(drops=drops,go=go,fin=fin),wadr=W0)
def film_zip():
    W0=9.4; zp=11.55; hit=12.4; e0=17.9; d=21.2; fin=17.05; go=14.35
    def R5(t,z,k=1.,am=.6,sl=None,cy=900):
        M=zoomM(z,540,cy); im=comb([('R5_amb',am),('R5_key',k)])
        if sl is not None:
            i=int(clamp(sl,0,11)); b=meta(f'R5a_{i}_12')['R5a']['box']; s=comb([(f'R5a_{i:02d}',1.)]); h,w=s.shape[:2]; im[b[1]:b[1]+h,b[0]:b[0]+w]=s
        return warp(im,M)
    def fr(t):
        if t<4.95: return R5(t,1.0+.16*ease(t/5),lamp(t-.38),.12+.5*ease((t-.38)/.4)),.6
        if t<W0-.2: return card('plum',t-4.95,4.3),0
        if t<zp-.1: im=cv2.convertScaleAbs(cv2.GaussianBlur(R5(t,1.2,.5,.3),(0,0),22),alpha=.14); bigtype(im,t,wadr(W0)); return im,0
        if t<hit: u=t-zp+.1; return R5(t,1.28+.06*u,1.,1.,ease((t-zp)/(hit-zp-.02))*11.2),.5
        if t<go: 
            u=t-hit; fl=math.exp(-u*5); M=zoomM(1.30-.24*out(u/1.1),540,900); return warp(comb([('R5o_amb',.6),('R5o_key',.9),('R5o_glow',.24+1.7*fl)]),M),.5
        if t<e0:
            u=t-go; tp=go+1.05; un=t>=tp+.12; dn=t>=tp+.75; ad=ease((t-tp-.75)/.35)
            s=ui.shot('files',dict(u=1 if un and not dn else 2 if dn else 0,tap=1 if tp<=t<tp+.2 else 0,add=round(ad,3),toast=round(ease((t-tp-.75)/.25)*(1-ease((t-tp-2.4)/.25)),3),tt='Unzipped ✓')); z=1.0+.30*ease(u/1.0)
            return phoneshot('plum',s,z,760,10*ease(u),lamp(u)),.62
        return endcard(t-e0,d-e0),0
    v=[(.45,'e1'),(5.05,'e2'),(W0,'wadr'),(go+.05,'e3'),(18.2,'end')]
    c=[(.45,1.6,'Exhibit five.'),(1.6,4.9,'final_FINAL_v3.zip'),(go+.05,16.0,'Or, one tap.'),(16.35,17.8,'Unzipped.')]
    fx=[(.38,'clunk',.8),(4.9,'whoosh',.25),(9.2,'off',.9),(zp-.1,'clunk',.6),(zp,'zip',.8),(hit,'clunk',.6),(go+1.05,'tap',.6),(go+1.8,'tick',.25),(e0,'clunk',.6)]
    return dict(name='05-final-final-v3',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='zip',cue=dict(q=.545,m0=.5,hit=hit,go=go+.1,fin=fin),wadr=W0)
def film_ads():
    W0=7.0; on=9.15; e0=16.95; d=20.2; fin=16.1; one=11.35
    m=lambda:meta('R6')['R6']; order=['a2','a5','a3','a8','a1','a4','a6','a9']; ft={n:on+.22+i*.21 for i,n in enumerate(order)}
    def fr(t):
        cx,cy=540,880
        if t<W0-.2: 
            f=np.mean(m()['file'],0); z=1.0+.85*ease((t-3.2)/3.4); M=zoomM(z,f[0],f[1],(540-f[0])*ease((t-3.2)/3.4),(900-f[1])*ease((t-3.2)/3.4)); k=lamp(t-.38); return warp(comb([('R6_amb',.10+.5*ease((t-.38)/.4)),('R6_key',k),('R6_pin',k*.9*(1-0*t))]),M),.62
        if t<on: im=cv2.convertScaleAbs(cv2.GaussianBlur(comb([('R6_amb',.5),('R6_key',.5)]),(0,0),22),alpha=.14); bigtype(im,t,wadr(W0)); return im,0
        if t<12.45:
            k=lamp(t-on); full=comb([('R6_amb',.6),('R6_key',k),('R6_pin',.9*k)]); im=comb([('R6c_amb',.6),('R6c_key',k),('R6c_pin',.9*k)])
            for n in reversed(order):
                q=np.array(m()[n],np.float32); x0,y0=np.floor(q.min(0)).astype(int); x1,y1=np.ceil(q.max(0)).astype(int); u=t-ft[n]; x0c,y0c,x1c,y1c=max(0,x0),max(0,y0),min(W,x1),min(H,y1); s=full[y0c:y1c,x0c:x1c]
                if u<=0: im[y0c:y1c,x0c:x1c]=s; continue
                sg=1 if (x0+x1)/2>540 else -1; dy=2600*u*u; a=sg*(38*u+46*u*u)
                if y0+dy>H+300: continue
                R_=cv2.getRotationMatrix2D(((x1c-x0c)/2,0),-a,1); c_=np.array([[0,0],[x1c-x0c,0],[x1c-x0c,y1c-y0c],[0,y1c-y0c]],np.float32); qq=c_@R_[:,:2].T+R_[:,2]+np.array([x0c+sg*60*u,y0c+dy]); quad(im,s,qq)
            f=np.mean(m()['file'],0); e=ease((t-11.0)/1.3); M=zoomM(1+.9*e,f[0],f[1],(540-f[0])*e,(900-f[1])*e); return warp(im,M),.6
        if t<e0:
            u=t-12.45; s=ui.shot('files',dict(add=1)); return phoneshot('pink',s,1.0+.22*ease(u/3.5),700,0,lamp(u),1.+(1.2*math.exp(-(t-fin)*3) if t>=fin else 0)),.62
        return endcard(t-e0,d-e0),0
    v=[(.45,'f1'),(3.4,'f2'),(W0,'wadr'),(on+.05,'f3'),(12.55,'f4'),(17.25,'end')]
    c=[(.45,1.55,'Exhibit six.'),(1.55,3.3,'Eight Ads and a File.'),(3.4,4.45,'Mixed media.'),(4.45,6.75,'The file is believed to be in the middle.'),(on+.05,11.3,'we only hung the file.'),(12.55,13.6,'No ads.'),(13.6,14.75,'No account.'),(14.75,16.7,'Just your files.')]
    fx=[(.38,'clunk',.8),(6.8,'off',.9),(on,'clunk',.8),(e0,'clunk',.6),(12.45,'clunk',.5)]+[(ft[n]+.62,'thud',.75,.4*(1 if i%2 else -1)) for i,n in enumerate(order)]
    return dict(name='06-eight-ads-and-a-file',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='ads',cue=dict(q=.39,m0=.55,one=one,go=12.6,fin=fin),wadr=W0)
def ENFf(i): 
    i=int(clamp(i,0,107)); im=comb([(f'ENF_{i:03d}',1.15)]); return cv2.resize(im,(W,H),interpolation=cv2.INTER_CUBIC)
_o,_l,_ln,_z,_ad=film_open(),film_link(),film_lane(),film_zip(),film_ads()
def film_hero():
    W0=26.0; e0=41.4; d=47.4; r7=28.3; it=33.25; go=34.9; fin2=41.45
    def lk(t,on,z,job,cy=900,**k): # generic exhibit pass
        M=zoomM(z,540,cy); return warp(comb([(job+'_amb',.14+.46*ease((t-on)/.3)),(job+'_key',lamp(t-on))]),M)
    def fr(t):
        if t<3.6: return ENFf(4+t*FPS*.97),.45
        if t<5.0: return lk(t,3.6,1.05+.03*(t-3.6),'R4'),.6
        if t<6.35: return lk(t,5.0,1.10-.03*(t-5),'R5'),.6
        if t<10.35: u=t-6.35; return R1(t,lamp(u),.12+.45*ease(u/.4),1.-.75*(1 if 1.02<u<1.07 or 1.2<u<1.25 else 0),1.02+.05*u/4,720),.42
        if t<13.15: return card('ox',t-10.35,2.8),0
        if t<17.75: return _o['fr'](.35+(t-13.15)*1.38)[0],.62
        if t<20.7: return _l['fr'](.35+(t-17.75)*1.55)[0],.6
        if t<25.85: return _ad['fr'](.36+(t-20.7)*1.18)[0],.62
        if t<r7: 
            im=np.zeros((H,W,3),np.uint8)+4; bigtype(im,t,wadr(W0)); return im,0
        if t<32.55 or 34.35<t<go:
            u=t-r7; M=zoomM(1.0+.12*ease(u/5.5),540,1190,0,-170*ease(u/5.5)); k=lamp(u); im=warp(comb([('R7_amb',.22+.3*k),('R7_key',1.25*k)]),M)
            mm=meta('R7')['R7']; ink=ty.html('<div style="width:600px;height:300px;color:#f3d596;text-align:center;font-size:128px;font-weight:600;letter-spacing:-.04em;line-height:290px">Tanzeel</div>',600,300); mult(im,ink,tq(mm['card'],M),.9)
            if k>0: beam(im,k*.55,M)
            return im,.6
        if t<34.35+.55: return card('teal',t-32.55,2.4,1.0,1.04),0
        if t<e0:
            u=t-go
            if u<2.15:
                k=clamp((u-.1)/1.75); s=ui.shot('transfers',T0(k,[clamp(k*(1+.2*random.Random(i).random())) for i in range(16)],chip=16,chipx=262) if k<1 else T0(1,[1]*16,'done','6.0 GB • just now')); return phoneshot('green',s,1.32+.10*ease(u/2),585,40,1.),.62
            if u<4.3:
                u-=2.15; k=clamp((u-.05)/1.7); p=.55+.45*k; s=ui.shot('lock',dict(p=round(p,3),day='Tuesday 5 January',tm=f'2:{int(49+k*7):02d}',sp='9.6 MB/s',left=f'{int((1-p)*617)//60} m {int((1-p)*617)%60:02d} s left',done=k>=1)); return phoneshot('blue',s,1.36+.10*ease(u/2),1090,-20,.6,1.3),.62
            u-=4.3; tp=.45; ad=ease((u-tp-.5)/.3); s=ui.shot('files',dict(u=1 if u>tp+.1 else 0,tap=1 if tp<=u<tp+.18 else 0,add=round(ad,3),toast=round(ease((u-tp-.5)/.25),3),tt='Unzipped ✓')); return phoneshot('plum',s,1.18+.10*ease(u/2),740,10,1.),.62
        im=endcard(t-e0,d-e0,'Built to finish.','Kindly exit through the App Store.' if t>44.1 else 'On the App Store'); return im,0
    v=[(.4,'h1'),(3.95,'h2'),(6.6,'h2b'),(8.75,'h3'),(13.4,'h4'),(17.95,'h5'),(20.85,'h6'),(W0,'wadr'),(r7+.3,'h7'),(31.0,'h8'),(it,'h9'),(41.7,'end'),(44.15,'exit')]
    c=[(.4,1.35,'Welcome,'),(1.35,3.7,'to the Museum of Unfinished Files.'),(3.95,6.2,'Please do not touch the exhibits.'),(6.6,8.55,'They have been through enough.'),(8.75,10.3,'Ninety-seven Percent.'),(13.4,14.95,'Please Keep This App Open.'),(14.95,17.65,'It has not slept since Tuesday.'),(17.95,18.7,'Link.'),(18.7,20.65,'It lasted twenty minutes.'),(20.85,22.55,'Eight Ads and a File.'),(22.55,25.75,'The file is believed to be in the middle.'),(r7+.3,30.4,'this one is ours.'),(31.0,32.45,'It’s empty.'),(go+.1,go+2.1,'Sixteen connections, with Pro.'),(go+2.2,go+4.25,'Lock your phone. It keeps going.'),(go+4.35,e0-.05,'Unzips in one tap.')]
    fx=[(i,'clunk',.55-.06*j,p) for j,(i,p) in enumerate([(.07,-.2),(.55,.2),(.96,-.15),(1.34,.12),(1.68,-.08),(2.06,0)])]+[(1.0,'step',.3,-.1),(1.75,'step',.28,.1),(2.5,'step',.26,-.1),(3.25,'step',.24,.1),(3.6,'clunk',.6),(5.0,'clunk',.6),(6.35,'clunk',.7),(7.37,'buzz',.5),(7.55,'buzz',.4),(10.3,'whoosh',.22),(13.15,'clunk',.6),(17.75,'clunk',.6),(20.7,'clunk',.6),(25.85,'off',1.),(r7,'clunk',1.),(32.5,'whoosh',.22),(go+4.75,'tap',.5),(e0,'clunk',.5)]
    return dict(name='00-the-museum',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='hero',cue=dict(b=.68,m0=.45,fin=33.55,go=go,fin2=fin2),wadr=W0)
_bm=[None]
def beam(im,k,M):
    if _bm[0] is None:
        y,x=np.mgrid[0:H//2,0:W//2].astype(np.float32)*2; w=70+(y/1190)*175; d=np.abs(x-540)/w; b=np.clip(1-d,0,1)**1.3*np.clip(1-(y-1185)/30,0,1)*(.35+.65*y/1190); _bm[0]=cv2.resize((b*70).clip(0,255).astype(np.uint8),(W,H))
    b=warp(_bm[0],M); im[:]=cv2.add(im,cv2.convertScaleAbs(cv2.merge([b,cv2.convertScaleAbs(b,alpha=.93),cv2.convertScaleAbs(b,alpha=.80)]),alpha=k))
def film_close():
    e0=13.3; d=18.6; r1=4.25; r7=7.75; fin=11.75
    def fr(t):
        if t<r1: return ENFf(107-max(0,(t-.35))*FPS*.92) if t<3.95 else np.zeros((H,W,3),np.uint8),.45
        if t<r7: 
            u=t-r1; k=lamp(u)*(1 if t<r7-.35 else 0); M=zoomM(1.02+.04*u/3.5,540,720); im=warp(comb([('R1_amb',.10+.45*(k>0)),('R1_key',1.05*k)]),M); g=ty.html('<div style="width:1120px;height:700px;background:#0b0a0c;color:#d9d4c9;text-align:center;font-size:74px;font-weight:500;letter-spacing:-.02em;line-height:690px">This space is available.</div>',1120,700)[:,:,:3]; quad(im,g,tq(meta('R1')['R1']['canvas'],M),None,.12+.88*min(1,k)); return im,.45
        if t<e0:
            u=t-r7; off=11.75; k=lamp(u) if t<off+.0 else max(0,1-(t-off)*4); M=zoomM(1.0+.10*ease(u/5),540,1190,0,-140*ease(u/5)); im=warp(comb([('R7_amb',.10+.42*k),('R7_key',1.25*k)]),M); mm=meta('R7')['R7']; ink=ty.html('<div style="width:600px;height:300px;color:#f3d596;text-align:center;font-size:128px;font-weight:600;letter-spacing:-.04em;line-height:290px">Tanzeel</div>',600,300); mult(im,ink,tq(mm['card'],M),.9); beam(im,k*.55,M); return im,.6
        return endcard(t-e0,d-e0,'Built to finish.','Kindly exit through the App Store.'),0
    v=[(.45,'z1'),(4.5,'z2'),(8.05,'z3'),(10.3,'z4'),(13.75,'exit')]
    c=[(.45,1.75,'Ladies and gentlemen,'),(1.75,4.1,'the museum is now closing.'),(4.5,7.45,'We have run out of unfinished files.'),(8.05,10.15,'Thank you for your patience.'),(10.3,11.95,'You won’t be needing it.')]
    fx=[(1.91,'off',.5),(2.31,'off',.5),(2.67,'off',.55),(3.07,'off',.6),(3.5,'off',.7),(3.95,'off',.9),(r1,'clunk',.7),(r7-.35,'off',.8),(r7,'clunk',.7),(11.75,'off',.9),(e0,'clunk',.6)]
    return dict(name='07-closing-time',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='close',cue=dict(b=.62,m0=.4,late=11.95,fin=e0+.05),wadr=0)
def film_tease():
    d=10.6; k0=7.35
    def fr(t):
        if t<4.55: return ENFf(4+t*FPS*.78),.45
        if t<5.55: return cv2.convertScaleAbs(_l['fr'](3.4+(t-4.55)*.5)[0],alpha=.75),.6
        if t<6.5: return cv2.convertScaleAbs(_ln['fr'](2.4+(t-5.55))[0],alpha=.8),.6
        if t<k0: u=t-6.5; return R1(t,0,.10,1.,1.10+.05*u,740),.42
        im=np.zeros((H,W,3),np.uint8)+4; bigtype(im,t,[(k0+.05,'The'),(k0+.12,'Museum'),(k0+.22,'of'),(k0+.30,'Unfinished'),(k0+.42,'Files')],820,66,wt=600)
        if t>k0+1.0: over(im,ty.line('Opens 1 January',50,500,'#d9b45c'),0,930,min(1,(t-k0-1.0)/.25))
        return im,0
    v=[(.45,'t1'),(4.75,'t2')]; c=[(.45,2.35,'On the first of January,'),(2.35,4.45,'a museum opens.'),(4.75,7.25,'For every file that never made it.')]
    fx=[(i,'clunk',.55-.06*j,p) for j,(i,p) in enumerate([(.085,-.2),(.68,.2),(1.2,-.15),(1.67,.12),(2.09,-.08),(2.56,0)])]+[(1.2,'step',.3,-.1),(2.0,'step',.28,.1),(2.8,'step',.26,-.1),(3.6,'step',.24,.1),(4.55,'clunk',.5),(5.55,'clunk',.5),(6.5,'buzz',.6),(k0,'off',1.)]
    return dict(name='teaser-opens-1-january',dur=d,fr=fr,vo=v,caps=c,sfx=fx,music='tease',cue=dict(b=.56,m0=.4),wadr=0)
FILMS={'97':film_97,'open':film_open,'link':film_link,'lane':film_lane,'zip':film_zip,'ads':film_ads,'hero':film_hero,'close':film_close,'tease':film_tease}
def frame(F_,t,f=0,clean=False):
    im,low=F_['fr'](t); im=np.ascontiguousarray(im); im=finish(im,f,low=low)
    if not clean: caps(im,t,F_['caps'])
    return im
def run(k,mux=True):
    import time; F_=FILMS[k](); n=int(round(F_['dur']*FPS)); e=Enc(f"/home/claude/work/films/{F_['name']}{'-ar' if LANG=='ar' else ''}.v.mp4"); T_=time.time()
    for f in range(n): e.w(frame(F_,f/FPS,f))
    e.close(); print(F_['name'],n,'frames',round(time.time()-T_,1),'s',flush=True)
def sheet(k,ts,path,w=270,clean=False):
    F_=FILMS[k](); ims=[cv2.resize(frame(F_,t,3,clean),(w,w*16//9),interpolation=cv2.INTER_AREA) for t in ts]; cv2.imwrite(path,np.hstack(ims)[:,:,::-1])
if __name__=='__main__':
    if sys.argv[1]=='sheet': sheet(sys.argv[2],[float(x) for x in sys.argv[3].split(',')],sys.argv[4],int(sys.argv[5]) if len(sys.argv)>5 else 270)
    else:
        for k in sys.argv[1:]: run(k)
    ui.close()
