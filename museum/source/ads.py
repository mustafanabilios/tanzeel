# parody ad canvases (all fictional) + file icon canvas, drawn in Chrome-free Skia
import skia, os
os.makedirs('tex/ads',exist_ok=True)
F='/usr/share/fonts/opentype/inter/'
def tf(n): return skia.Typeface.MakeFromFile(F+n)
B,SB,M,BL=tf('InterDisplay-Bold.otf'),tf('Inter-SemiBold.otf'),tf('Inter-Medium.otf'),tf('InterDisplay-Black.otf')
def P(c,**k): return skia.Paint(Color=c,AntiAlias=True,**k)
def C(h): h=h.lstrip('#'); return skia.ColorSetRGB(*[int(h[i:i+2],16) for i in(0,2,4)])
def txt(c,s,x,y,size,col,t=B,al=.5):
    f=skia.Font(t,size); f.setSubpixel(True); w=f.measureText(s); c.drawString(s,x-w*al,y,f,P(col)); return w
def mk(name,w,h,fn):
    s=skia.Surface(w,h); c=s.getCanvas(); fn(c,w,h); s.makeImageSnapshot().save(f'tex/ads/{name}.png',skia.kPNG)
W=skia.ColorWHITE
def btn(c,x,y,w,h,col,s,size,tc=W):
    c.drawRoundRect(skia.Rect.MakeXYWH(x-w/2,y-h/2,w,h),h/2,h/2,P(C(col))); txt(c,s,x,y+size*.36,size,tc)
def a1(c,w,h):
    c.clear(C('#ffd400')); txt(c,'WAIT',w/2,h*.36,200,C('#d1001f'),BL); txt(c,'30',w/2,h*.74,300,C('#111111'),BL); txt(c,'seconds to continue',w/2,h*.9,48,C('#111111'),SB)
def a2(c,w,h):
    c.clear(C('#7a1bff'))
    for i in range(24):
        c.save(); c.translate(w/2,h*.45); c.rotate(i*15); p=skia.Path(); p.moveTo(0,0); p.lineTo(-70,-900); p.lineTo(70,-900); p.close(); c.drawPath(p,P(C('#8f3dff'))); c.restore()
    txt(c,'YOU WON',w/2,h*.36,150,C('#fff04a'),BL); txt(c,'(an ad)',w/2,h*.50,84,W,B); btn(c,w/2,h*.74,w*.66,140,'#19d15f','CLAIM AD',66)
def a3(c,w,h):
    c.clear(C('#f2f4f7')); btn(c,w/2,h*.24,w*.8,h*.2,'#19b352','CONTINUE',74); btn(c,w/2,h*.51,w*.8,h*.2,'#1677ff','NO, THIS ONE',66); btn(c,w/2,h*.78,w*.8,h*.2,'#ff5a1f','THE REAL ONE',66)
def a4(c,w,h):
    c.clear(C('#0f1626')); txt(c,'Watch a video',w/2,h*.38,96,W); txt(c,'to unlock your video',w/2,h*.53,74,C('#9fb2d8'),SB); btn(c,w/2,h*.76,w*.5,120,'#ff2d55','WATCH',58)
def a5(c,w,h):
    c.clear(C('#ff2d6f')); txt(c,'RATE US',w/2,h*.4,150,W,BL)
    for i in range(5):
        c.save(); c.translate(w/2+(i-2)*w*.16,h*.6); p=skia.Path(); import math
        for k in range(10):
            r=56 if k%2==0 else 24; a=math.radians(-90+36*k); (p.moveTo if k==0 else p.lineTo)(r*math.cos(a),r*math.sin(a))
        p.close(); c.drawPath(p,P(C('#ffe14a'))); c.restore()
    txt(c,'to see the file',w/2,h*.84,64,W,SB)
def a6(c,w,h):
    c.clear(C('#00b6a6')); txt(c,'SKIP AD',w/2,h*.42,130,W,BL); txt(c,'in 4... 5... 6...',w/2,h*.66,72,C('#053b38'),SB)
def a7(c,w,h):
    c.clear(C('#ffffff')); txt(c,'ALLOW',w/2,h*.36,130,C('#1677ff'),BL); txt(c,'notifications about',w/2,h*.54,58,C('#222222'),M); txt(c,'notifications?',w/2,h*.65,58,C('#222222'),M); btn(c,w/2,h*.85,w*.6,110,'#1677ff','YES / YES',52)
def a8(c,w,h):
    c.clear(C('#111111')); txt(c,'×',w*.93,h*.12,26,C('#5a5a5a'),M); txt(c,'CLOSE',w/2,h*.44,150,C('#ffd400'),BL); txt(c,'(top right. good luck.)',w/2,h*.63,54,C('#cccccc'),M); btn(c,w/2,h*.83,w*.55,110,'#ffd400','OPEN',58,C('#111111'))
def a9(c,w,h):
    c.clear(C('#ff7a00')); txt(c,'SIGN UP',w/2,h*.4,150,W,BL); txt(c,'to sign in',w/2,h*.58,92,C('#3b1900'),B); btn(c,w/2,h*.8,w*.6,110,'#3b1900','VERIFY EMAIL',50)
def fl(c,w,h):
    c.clear(C('#f3eee2')); c.save(); c.translate(w/2,h*.46); s=w/420; c.scale(s,s)
    p=skia.Path(); p.moveTo(-95,-125); p.lineTo(35,-125); p.lineTo(95,-65); p.lineTo(95,125); p.lineTo(-95,125); p.close(); c.drawPath(p,P(C('#1c1b1a'),Style=skia.Paint.kStroke_Style,StrokeWidth=13,StrokeJoin=skia.Paint.kRound_Join))
    p=skia.Path(); p.moveTo(35,-125); p.lineTo(35,-65); p.lineTo(95,-65); c.drawPath(p,P(C('#1c1b1a'),Style=skia.Paint.kStroke_Style,StrokeWidth=13,StrokeJoin=skia.Paint.kRound_Join))
    for y in(-10,30,70): c.drawLine(-50,y,50 if y<70 else 15,y,P(C('#1c1b1a'),Style=skia.Paint.kStroke_Style,StrokeWidth=11,StrokeCap=skia.Paint.kRound_Cap))
    c.restore(); txt(c,'file.pdf',w/2,h*.9,w*.1,C('#1c1b1a'),SB)
mk('a1',800,1000,a1);mk('a2',1000,1000,a2);mk('a3',1000,760,a3);mk('a4',1000,800,a4);mk('a5',900,900,a5);mk('a6',1000,640,a6);mk('a7',800,960,a7);mk('a8',1000,860,a8);mk('a9',900,900,a9);mk('file',600,700,fl)
