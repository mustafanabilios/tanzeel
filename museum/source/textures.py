import skia, numpy as np, random, math
def save(arr,p): skia.Image.fromarray(arr,colorType=skia.kRGBA_8888_ColorType).save(p,skia.kPNG)
# damask: greyscale mask, tile 1024x1536, half-drop ogee
def damask(p):
    W,H=1024,1536; s=skia.Surface(W,H); c=s.getCanvas(); c.clear(skia.ColorSetRGB(0,0,0))
    w=skia.Paint(Color=skia.ColorWHITE,AntiAlias=True); st=skia.Paint(Color=skia.ColorWHITE,AntiAlias=True,Style=skia.Paint.kStroke_Style,StrokeWidth=16,StrokeCap=skia.Paint.kRound_Cap)
    def leaf(c,l,wd,p):
        q=skia.Path(); q.moveTo(0,0); q.cubicTo(wd,-l*.25,wd*.9,-l*.7,0,-l); q.cubicTo(-wd*.9,-l*.7,-wd,-l*.25,0,0); c.drawPath(q,p)
    bk=skia.Paint(Color=skia.ColorBLACK,AntiAlias=True)
    def motif(cx,cy):
        c.save(); c.translate(cx,cy)
        # ogee outline
        q=skia.Path(); q.moveTo(0,-700); q.cubicTo(60,-520,440,-420,470,0); q.cubicTo(440,420,60,520,0,700); q.cubicTo(-60,520,-440,420,-470,0); q.cubicTo(-440,-420,-60,-520,0,-700); c.drawPath(q,st)
        for sx in(1,-1):
            c.save(); c.scale(sx,1)
            for t in range(9):
                a=t/8; y=-560+1120*a; x=470*math.sin(math.pi*a)**.8
                c.save(); c.translate(x*0.93,y); c.rotate(35+100*a); leaf(c,95,30,w); c.restore()
            c.restore()
        # palmette: fat rounded lobes, volutes
        def lobe(l,wd,p):
            q=skia.Path(); q.moveTo(0,0); q.cubicTo(wd*.35,-l*.35,wd*1.5,-l*.75,wd*.75,-l*.95); q.cubicTo(wd*.4,-l*1.04,0,-l*.98,0,-l*.98); q.cubicTo(0,-l*.98,-wd*.4,-l*1.04,-wd*.75,-l*.95); q.cubicTo(-wd*1.5,-l*.75,-wd*.35,-l*.35,0,0); c.drawPath(q,p)
        for k in(-2,2,-1,1,0):
            c.save(); c.translate(0,90); c.rotate(k*30); l=[430,360,270][abs(k)]; lobe(l,78,bk) ; c.save(); c.translate(0,-10); lobe(l-26,62,w); c.translate(0,-l*.3); leaf(c,l*.5,16,bk); c.restore(); c.restore()
        vs=skia.Paint(Color=skia.ColorWHITE,AntiAlias=True,Style=skia.Paint.kStroke_Style,StrokeWidth=26,StrokeCap=skia.Paint.kRound_Cap)
        for sx in(1,-1):
            c.save(); c.scale(sx,1); q=skia.Path(); q.moveTo(18,130); q.cubicTo(120,150,270,190,270,290); q.cubicTo(270,370,160,370,160,300); q.cubicTo(160,262,205,262,208,292); c.drawPath(q,vs)
            q=skia.Path(); q.moveTo(10,190); q.cubicTo(30,280,60,330,30,430); c.drawPath(q,vs); c.restore()
        c.save(); c.translate(0,440); c.rotate(180); leaf(c,120,34,w); c.restore()
        c.drawCircle(0,112,40,w); c.drawCircle(0,112,20,bk)
        c.restore()
    for x,y in[(512,768),(0,0),(1024,0),(0,1536),(1024,1536)]: motif(x,y)
    s.makeImageSnapshot().save(p,skia.kPNG)
def parquet(p,hp):
    W=2048; s=skia.Surface(W,W); h=skia.Surface(W,W); c=s.getCanvas(); d=h.getCanvas(); c.clear(skia.ColorSetRGB(60,34,18)); d.clear(skia.ColorBLACK)
    r=random.Random(4); b=128; L=512  # herringbone
    def plank(x,y,w,hh,vert):
        t=r.uniform(.72,1.12); base=(118*t,70*t,38*t)
        rect=skia.Rect.MakeXYWH(x+2,y+2,w-4,hh-4)
        c.drawRect(rect,skia.Paint(Color=skia.ColorSetRGB(*[int(min(255,v)) for v in base])))
        d.drawRect(rect,skia.Paint(Color=skia.ColorSetRGB(*[int(200+r.uniform(-14,14))]*3)))
        c.save(); c.clipRect(rect)
        for i in range(34):
            k=r.uniform(-1,1); pt=skia.Paint(Color=skia.ColorSetARGB(int(26+20*r.random()),0 if k<0 else 210,0 if k<0 else 140,0 if k<0 else 80),AntiAlias=True,Style=skia.Paint.kStroke_Style,StrokeWidth=r.uniform(.8,3))
            q=skia.Path(); o=r.random()
            if vert:
                X=x+o*w; q.moveTo(X,y); q.cubicTo(X+r.uniform(-9,9),y+hh*.3,X+r.uniform(-9,9),y+hh*.7,X+r.uniform(-6,6),y+hh)
            else:
                Y=y+o*hh; q.moveTo(x,Y); q.cubicTo(x+w*.3,Y+r.uniform(-9,9),x+w*.7,Y+r.uniform(-9,9),x+w,Y+r.uniform(-6,6))
            c.drawPath(q,pt)
        c.restore()
    n=W//b
    for j in range(-8,n+8):
        for i in range(-3,5):
            x=i*L*2+ (j*b)%(L*2); y=j*b
            plank(x-L*2,y,L,b,False); 
            plank(x-L*2+L,y-L+b,b,L,True) if False else None
    # simple running-bond boards instead of herringbone when seen frontally
    s.makeImageSnapshot().save(p,skia.kPNG); h.makeImageSnapshot().save(hp,skia.kPNG)
def herring(p,hp):
    W=2048; s=skia.Surface(W,W); h=skia.Surface(W,W); c=s.getCanvas(); d=h.getCanvas(); c.clear(skia.ColorSetRGB(38,21,12)); d.clear(skia.ColorBLACK)
    b=128;L=512; r=random.Random(7); tones={}
    def plank(x,y,w,hh,vert,key):
        t=tones.setdefault(key,(r.uniform(.70,1.15),r.random()))[0]; rr=random.Random(str(key))
        rect=skia.Rect.MakeXYWH(x+1.5,y+1.5,w-3,hh-3)
        c.drawRect(rect,skia.Paint(Color=skia.ColorSetRGB(int(116*t),int(68*t),int(36*t)))); g=int(200+rr.uniform(-16,16)); d.drawRect(rect,skia.Paint(Color=skia.ColorSetRGB(g,g,g)))
        c.save(); c.clipRect(rect)
        for i in range(30):
            k=rr.uniform(-1,1); pt=skia.Paint(Color=skia.ColorSetARGB(int(24+22*rr.random()),0 if k<0 else 205,0 if k<0 else 135,0 if k<0 else 75),AntiAlias=True,Style=skia.Paint.kStroke_Style,StrokeWidth=rr.uniform(.8,3)); o=rr.random(); q=skia.Path()
            if vert: X=x+o*w; q.moveTo(X,y); q.cubicTo(X+rr.uniform(-9,9),y+hh*.3,X+rr.uniform(-9,9),y+hh*.7,X,y+hh)
            else: Y=y+o*hh; q.moveTo(x,Y); q.cubicTo(x+w*.3,Y+rr.uniform(-9,9),x+w*.7,Y+rr.uniform(-9,9),x+w,Y)
            c.drawPath(q,pt)
        c.restore()
    # classic herringbone on integer grid: horizontal plank at (i*b, ...) lattice vectors (b,b),(2L... )
    seen=set()
    for y in range(-5,17):
        for x in range(-5,17):
            k=(x-y)%8
            t=(x-k,y,0) if k<4 else (x,y-(7-k),1)
            if t in seen: continue
            seen.add(t); X,Y,v=t
            if v: plank(X*b,Y*b,b,L,True,('v',X%16,Y%16))
            else: plank(X*b,Y*b,L,b,False,('h',X%16,Y%16))
    s.makeImageSnapshot().save(p,skia.kPNG); h.makeImageSnapshot().save(hp,skia.kPNG)
damask('tex/damask.png'); herring('tex/floor.png','tex/floor_h.png')
