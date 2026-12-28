from films import *
from films import _o,_l,_ln,_z,_ad
import os
O='/home/claude/work/kit/'; [os.makedirs(O+x,exist_ok=True) for x in('posters','placards')]
def crop45(im,y0): return im[y0:y0+1350].copy()
def ptext(im,h1,h2,y=1010,size=104,k=.86,s0=.60):
    h,w=im.shape[:2]; y_=np.linspace(0,1,h)[:,None]; m=1-k*np.clip((y_-s0)/.26,0,1)**1.1; im=(im*m[:,:,None]).astype(np.uint8)
    can=np.zeros((H,W,3),np.uint8); can[:h]=im
    ink=ty.html(f'<div style="width:1080px;height:330px;padding:0 70px;color:#fff;position:relative"><div style="font-size:{size}px;font-weight:600;letter-spacing:-.038em;line-height:1.0">{h1}</div><div style="font-size:42px;font-weight:500;color:#d8d3cb;margin-top:20px;letter-spacing:-.012em;line-height:1.25">{h2}</div></div>',1080,330); over(can,ink,0,y)
    foot=ty.html('<div style="width:1080px;height:60px;padding:0 70px;color:#b9b3a8;font-size:28px;font-weight:500;display:flex;justify-content:space-between;line-height:60px"><span>The Museum of Unfinished Files</span><span style="color:#fff;font-weight:600">Tanzeel</span></div>',1080,60); over(can,foot,0,1262); return can[:1350]
def grain(im,s): r=np.random.default_rng(s); n=r.normal(0,2.6,im.shape[:2])[:,:,None]; return np.clip(im+n,0,255).astype(np.uint8)
def save(n,im): cv2.imwrite(O+n,im[:,:,::-1],[cv2.IMWRITE_JPEG_QUALITY,93]); print(n,flush=True)
def bloom(im): return finish(np.ascontiguousarray(im),1,vign=.22,low=0,grain=0,bloom=.2)
def do(names):
    P_={}
    F=dict(
     p97=lambda:('posters/97.jpg',R1(3,1,.62,1,1.0),300,'Almost there.','97%. Artist unknown. Light on hope.',120),
     keep=lambda:('posters/keep-open.jpg',_o['fr'](4.0)[0],330,'It has not slept since Tuesday.','Please Keep This App Open. Durational work.',74),
     link=lambda:('posters/link.jpg',_l['fr'](1.6)[0],360,'Link','Bronze. It lasted twenty minutes.'),
     lane=lambda:('posters/patience.jpg',_ln['fr'](1.35)[0],330,'Patience','Sand, glass, one connection. Kindly bring lunch.'),
     zip=lambda:('posters/zip.jpg',_z['fr'](1.6)[0],430,'final_FINAL_v3.zip','Marble. To open it, kindly find a second app.',92),
     ads=lambda:('posters/ads.jpg',_ad['fr'](1.6)[0],190,'Eight Ads and a File','The file is believed to be in the middle.',92),
     tan=lambda:('posters/tanzeel.jpg',FILMS['hero']()['fr'](30.2)[0],700,'It finished.','Tanzeel. This piece is not on display.'),
     gal=lambda:('posters/gallery.jpg',ENFf(107),240,'Nothing in here finished.','Now open. Attendance excellent, completion low.',84),
     open=lambda:('posters/opens-1-january.jpg',ENFf(58),240,'Opens 1 January','A museum for every file that never made it.',100),
     clo=lambda:('posters/closing.jpg',FILMS['close']()['fr'](5.6)[0],330,'We have run out of unfinished files.','Closing 31 January. Exit through the App Store.',62))
    for k in names or F:
        n,im,y0,*tx=F[k](); im=bloom(im); im=crop45(im,y0); size=tx[2] if len(tx)>2 else 150; save(n,grain(ptext(im,tx[0],tx[1],1250-190-size,size,*((.95,.54) if k=='ads' else (.86,.60))),3))
def placards(names=None):
    M_=dict(ox='97',blue='keep-open',ochre='link',green='patience',plum='zip',pink='ads',teal='donate')
    old=CARDS['teal']; CARDS['teal']=('Your file here','Medium: whatever was left of the evening','Reply with the file you lost and the percentage it reached.','Donations open')
    for c,n in M_.items():
        if names and c not in names: continue
        im=bloom(card(c,1,3,1.02,1.02)); save(f'placards/{n}.jpg',grain(im[285:285+1350],4))
    CARDS['teal']=old
if __name__=='__main__':
    a=sys.argv[1:]
    if a and a[0]=='cards': placards(a[1:])
    else: do(a)
    ui.close()
