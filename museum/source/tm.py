import os; os.environ['OPENCV_IO_ENABLE_OPENEXR']='1'
import cv2, numpy as np, sys
import OpenEXR
def rd(p):
    with OpenEXR.File(p) as f:
        c=f.channels()
        k=[n for n in c if n in('RGB','RGBA') or n.endswith('.RGB')]
        if k: return c[k[0]].pixels[...,:3].astype(np.float32)
        g=lambda x:[c[n].pixels for n in c if n==x or n.endswith('.'+x)][0]
        return np.stack([g('R'),g('G'),g('B')],-1).astype(np.float32)
def tm(x,e=1.0):
    x=x*e; a,b,c,d,f=2.51,.03,2.43,.59,.14; x=x*.8
    y=np.clip((x*(a*x+b))/(x*(c*x+d)+f),0,1); return np.where(y<=.0031308,y*12.92,1.055*np.power(y,1/2.4)-.055)
if __name__=='__main__':
    out=sys.argv[1]; im=0
    for a in sys.argv[2:]:
        p,w=a.rsplit(':',1); im=im+rd(p)*float(w)
    cv2.imwrite(out,(tm(im)[:,:,::-1]*255).astype(np.uint8))
