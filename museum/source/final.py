import sys,json,os; sys.path.insert(0,'.'); import scenes, museum; from scenes import *
job=sys.argv[1]; SP=20; F='/home/claude/work/render/final/'; os.makedirs(F,exist_ok=True)
import museum as _m
def sv():
    json.dump({k:{a:([list(p) for p in b] if isinstance(b,(list,)) and b and hasattr(b[0],'__len__') else b) for a,b in v.items()} for k,v in META.items()},open(F+'meta_'+job.replace(':','_')+'.json','w'))
def R(n,l,sp=SP,**k):
    if not os.path.exists(F+n+'.exr'): render(F+n+'.exr',l,sp,**k)
fn,*a=job.split(':')
if fn in('R1','R2','R3','R4','R5','R7'):
    for l in getattr(scenes,fn)(): R(fn+'_'+l,[l])
elif fn=='R5o':
    for l in R5(0,True): R('R5o_'+l,[l])
elif fn=='R4b': R4b(); R('R4b',['amb','key'])
elif fn=='R6':
    R6(); 
    for l in('amb','key'): R('R6_'+l,[l] if l=='amb' else ['key'])
    R('R6_pin',['pin'])
elif fn=='R6c':
    R6(True); META.clear()
    for l in('amb','key','pin'): R('R6c_'+l,[l])
elif fn=='R9': R9(); R('R9',['amb','key']); R('R9_scr',['scr'],20)
elif fn=='PH': PH(a[0]); R('P_'+a[0],['amb','key']); R('P_'+a[0]+'_scr',['scr'],20)
elif fn=='CD': CD(a[0]); R('C_'+a[0],['amb','key'],24)
elif fn in('R3a','R5a'):
    # animated insets, border render. usage R3a:i:n
    i,n=int(a[0]),int(a[1]); t=i/(n-1)
    if fn=='R3a': g=(1-t)**1.0; g=0 if i==n-1 else g; R3(g); q=META['R3']['link']; pad=60
    else: R5(t); q=META['R5']['front']; pad=26
    META.clear(); s=bpy.context.scene; x0,x1=sorted((q[0][0],q[1][0])); y0,y1=sorted((q[0][1],q[1][1])); x0-=pad;x1+=pad;y0-=pad;y1+=pad
    s.render.use_border=True; s.render.use_crop_to_border=True; s.render.border_min_x=x0/1080; s.render.border_max_x=x1/1080; s.render.border_min_y=1-y1/1920; s.render.border_max_y=1-y0/1920
    META[fn]=dict(box=[int(math.floor(x0/1080*1080)),int(y0)]); R(f'{fn}_{i:02d}',['amb','key'],26)
elif fn=='ENF':
    ENF(); s=bpy.context.scene; c=s.camera; n=108; E={}
    on=dict(r0=6,r1=20,r2=32,r3=43,r4=53,r5=64)
    for o in bpy.data.objects:
        if o.type=='LIGHT': E[o.name]=o.data.energy
    def lv(k,f):
        d=f-on[k]
        return 0 if d<0 else [.55,.12,.75,.95][d] if d<4 else 1
    import math as m
    lo,hi=int(a[0]),int(a[1])
    for f in range(lo,hi):
        p=F+f'ENF_{f:03d}.exr'
        if os.path.exists(p): continue
        t=f/(n-1); e=t*t*(3-2*t)*.35+t*.65; c.location.y=-5.35+2.5*e
        for o in bpy.data.objects:
            if o.type=='LIGHT': o.data.energy=E[o.name]*lv(o.name.split('.')[0],f)
        render(p,[f'r{i}' for i in range(6)],14,world=.012,scale=60)
if fn!='ENF': sv()
