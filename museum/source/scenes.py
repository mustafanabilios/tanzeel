import sys; sys.path.insert(0,'/home/claude/work/scene')
from museum import *
import museum, json
R='/home/claude/work/render/'
COL=dict(ox='#5c1420',blue='#14264f',ochre='#9a6412',green='#174a35',plum='#3a1c45',pink='#b8596a',teal='#0b4a4e')
META={}
def base(col,**k): s=reset(); mats(); room(COL[col],**k); return s
def std(target=(0,0,1.65),kp=420,ap=80,ka=38):
    area('amb',(0,-3,3.5),(0,0,0),5,ap,(1,.95,.9),5); spot('key',(0,-2.2,3.3),target,kp,ka,.8)
def screen_light(loc,w,h,power=6,rot=(math.pi/2,0,0)):
    a=area('scr',loc,rot,w,power,(1,1,1),h); a.visible_camera=False; return a
def quad(cx,y,cz,w,h): return [proj((cx-w/2,y,cz+h/2)),proj((cx+w/2,y,cz+h/2)),proj((cx+w/2,y,cz-h/2)),proj((cx-w/2,y,cz-h/2))]
def objquad(o,w,h,yo): 
    bpy.context.view_layer.update(); return [proj(o.matrix_world@Vector(p)) for p in((-w/2,yo,h/2),(w/2,yo,h/2),(w/2,yo,-h/2),(-w/2,yo,-h/2))]
def cushion(loc,w=.36,d=.3,h=.085,m=None):
    me=bpy.data.meshes.new('cu'); b=bmesh.new(); bmesh.ops.create_grid(b,x_segments=48,y_segments=48,size=1); 
    top=[(v.co.x,v.co.y) for v in b.verts]
    def z(x,y): 
        e=(1-abs(x)**2.6)*(1-abs(y)**2.6); return max(0,e)**.42
    for v in b.verts:
        x,y=v.co.x,v.co.y; pinch=1-.07*(1-abs(x)**2)*(abs(y)**6)-.07*(1-abs(y)**2)*(abs(x)**6); wr=.02*math.sin(x*9+y*4)*(abs(x*y))**1.2
        v.co=(x*w/2*pinch,y*d/2*pinch,h/2+h/2*(z(x,y)+wr)-.018*math.exp(-(x*x+y*y)*5))
    g=bmesh.ops.duplicate(b,geom=b.verts[:]+b.edges[:]+b.faces[:]); 
    for v in [e for e in g['geom'] if isinstance(e,bmesh.types.BMVert)]: v.co.z=h-v.co.z if v.co.z>h/2 else v.co.z
    b.to_mesh(me); b.free()
    for p in me.polygons: p.use_smooth=True
    o=obj('cu',me,m or M['velvet']); o.location=loc
    for sx in(-1,1):
        for sy in(-1,1):
            lathe('ts',smooth_prof([(0,0),(.012,.006),(.013,.03),(.008,.045),(.011,.055),(.006,.066),(0,.07)],4),M['gold'],(loc[0]+sx*w*.485,loc[1]+sy*d*.485,loc[2]-.018),24)
    return o
def glassmat():
    m=bpy.data.materials.new('glass'); m.use_nodes=True; n=m.node_tree; n.nodes.clear(); o=n.nodes.new('ShaderNodeOutputMaterial'); t=n.nodes.new('ShaderNodeBsdfTransparent'); g=n.nodes.new('ShaderNodeBsdfGlossy'); g.inputs['Roughness'].default_value=.02; mx=n.nodes.new('ShaderNodeMixShader'); f=n.nodes.new('ShaderNodeLayerWeight'); f.inputs[0].default_value=.42; t.inputs[0].default_value=(.97,.985,.98,1)
    r=n.nodes.new('ShaderNodeMapRange'); r.inputs[3].default_value=.10; r.inputs[4].default_value=.95; n.links.new(f.outputs['Facing'],r.inputs[0]); p=n.nodes.new('ShaderNodeMath'); p.operation='POWER'; p.inputs[1].default_value=2.2; n.links.new(r.outputs[0],p.inputs[0])
    n.links.new(p.outputs[0],mx.inputs[0]); n.links.new(t.outputs[0],mx.inputs[1]); n.links.new(g.outputs[0],mx.inputs[2]); n.links.new(mx.outputs[0],o.inputs[0]); return m
def reflcard(loc,rot,sx,sy,power): # softbox seen in metal/glass
    return area('key',loc,rot,sx,power,(1,.93,.84),sy)

def R1():
    base('ox'); frame('fr',1.12,.70,M['gold'],(0,-.03,1.72)); box('canvas',(1.12,.01,.70),(0,-.025,1.72),mat('cv','#07060a',.32),0)
    barrier(); box('plac',(.26,.008,.13),(0,-.006,1.16),M['card'],.001); std(); screen_light((0,-.05,1.72),.9,.06,5)
    camera((0,-6.5,1.42),(0,0,1.42),3.25); META['R1']=dict(canvas=quad(0,-.03,1.72,1.12,.70),card=quad(0,-.011,1.16,.26,.13)); return ['amb','key','scr']
def R2():
    base('blue'); plinth(); cushion((0,-.9,1.0),.38,.32,.075,M['velvet'])
    e,p,(sw,sh,d)=phone((0,-.885,1.245),(math.radians(-9),0,0),.36); 
    box('stand',(.05,.09,.012),(0,-.86,1.075),M['brass'],.003); box('stand2',(.012,.012,.2),(0,-.845,1.16),M['brass'],.003).rotation_euler=(math.radians(-14),0,0)
    g=glassmat(); prof=smooth_prof([(.235,0),(.235,.2),(.235,.34),(.215,.45),(.15,.54),(.07,.575),(.0,.583)],7); lathe('dome',prof,g,(0,-.9,1.004),96)
    lathe('knob',smooth_prof([(0,0),(.014,.002),(.012,.012),(.02,.028),(.014,.044),(0,.048)],5),M['brass'],(0,-.9,1.585),32); lathe('ring',[(.228,0),(.246,0),(.248,.012),(.238,.02),(.23,.02)],M['brass'],(0,-.9,1.0),96)
    area('amb',(0,-3,3.5),(0,0,0),5,60,(.9,.95,1),5); spot('key',(.5,-3.0,3.3),(0,-.9,1.25),330,20,.7)
    # window light with muntins (gobo)
    for nm,col,pw,x,z in(('sun',(1,.62,.32),2200,-3.6,2.9),('moon',(.45,.62,1),900,3.6,3.3)):
        l=spot(nm,(x,-6.4,z),(0,-.2,1.38),pw,13,.05,col,.02)
    blk=mat('blk','#000000',1); 
    for x0,z0 in((-1.8,2.14),(1.8,2.34)):
        for k in(-1,0,1): 
            q=box('mb',(.045,.02,2.4),(x0+k*.30,-3.3,z0),blk,0); q.visible_camera=False; q.visible_glossy=False
        for k in(-1,0,1): 
            q=box('mb',(1.6,.02,.045),(x0,-3.3,z0+k*.30),blk,0); q.visible_camera=False; q.visible_glossy=False
    a=screen_light((0,-.93,1.25),.16,.32,1.6,(math.radians(90-9),0,0)); reflcard((-1.6,-3.2,2.2),(math.radians(70),0,math.radians(-28)),.5,1.6,14)
    camera((0,-5.2,1.32),(0,-.9,1.26),1.42); META['R2']=dict(screen=objquad(e,sw,sh,-d/2-.0012)); return ['amb','key','sun','moon','scr']
def linkcurve(name,m,loc,rotz,L_=.17,Wd=.095,r=.017,gap=0,open_=0):
    pts=[]; n=26; R_=Wd/2; s=(L_-Wd)/2
    for i in range(n+1): a=math.pi*i/n; pts.append((R_*math.cos(a),s+R_*math.sin(a)))
    for i in range(1,8): pts.append((-R_,s-2*s*i/8))
    for i in range(n+1): a=math.pi+math.pi*i/n; pts.append((R_*math.cos(a),-s+R_*math.sin(a)))
    cl=[(R_,-s+2*s*i/8) for i in range(1,8)]
    cu=bpy.data.curves.new(name,'CURVE'); cu.dimensions='3D'; cu.bevel_depth=r; cu.bevel_resolution=8; cu.use_fill_caps=True
    allp=pts+cl; 
    if open_>0:
        # rotate path start so the gap sits on the right straight side; bend the loose ends outward
        mid=len(pts)+4; allp=allp[mid:]+allp[:mid]; N_=len(allp); g=open_
        out=[]
        for i,(x,z) in enumerate(allp):
            t=i/(N_-1); e=min(t,1-t); 
            b=max(0,1-e/.24)**1.6; sg=1 if t<.5 else -1
            out.append((x+.075*g*b,z+sg*.034*g*b,-.03*g*b*sg))
        cut=int(1+2.4*g); out=out[cut:-cut] if g>.02 else out
        sp=cu.splines.new('POLY'); sp.points.add(len(out)-1)
        for i,(x,z,y) in enumerate(out): sp.points[i].co=(x,y,z,1)
    else:
        sp=cu.splines.new('POLY'); sp.points.add(len(allp)-1); sp.use_cyclic_u=True
        for i,(x,z) in enumerate(allp): sp.points[i].co=(x,0,z,1)
    o=bpy.data.objects.new(name,cu); bpy.context.scene.collection.objects.link(o); cu.materials.append(m); o.location=loc; o.rotation_euler=(0,0,rotz); return o
def R3(g=1.0):
    base('ochre'); plinth(h=.9); lathe('bs',smooth_prof([(0,0),(.13,0),(.13,.035),(.1,.05),(.04,.06),(.0,.062)],4),M['black'],(0,-.9,.9),64)
    z=1.0; st=.150; k=0
    for i in range(12):
        zz=1.03+i*st*.93
        if i==3: BR=(zz,)
        if i==3: linkcurve('broken',M['bronze'],(0,-.9,zz),0,.21,.115,.019,open_=g) if g>0 else linkcurve('broken',M['bronze'],(0,-.9,zz),0,.21,.115,.019)
        else: linkcurve('lk%d'%i,M['bronze'],(0,-.9,zz),math.pi/2 if i%2==0 else 0,.21,.115,.019)
    std((0,-.9,1.5),300,60,26); reflcard((-1.9,-3.0,1.9),(math.radians(82),0,math.radians(-36)),.5,1.9,26); reflcard((2.0,-2.6,1.5),(math.radians(88),0,math.radians(42)),.25,1.6,12)
    camera((0,-5.4,1.5),(0,-.9,1.47),1.36); META['R3']=dict(link=[proj((-.12,-.9,1.03+3*st*.93+.14)),proj((.2,-.9,1.03+3*st*.93-.14))]); return ['amb','key']
def hourglass(loc,s=1,glass=None,sand=None,seg=64,fill=.7):
    x,y,z=loc; o=[]; g=glass or glassmat(); sm=sand
    bulb=smooth_prof([(.006,.0),(.012,.018),(.05,.055),(.082,.11),(.086,.16),(.074,.2),(.06,.215)],7); 
    P_=[(r*s,(zz+.215)*s) for r,zz in bulb]; o.append(lathe('hgu',P_,g,(x,y,z+.03*s),seg)); o.append(lathe('hgd',[(r,(.43*s)-zz) for r,zz in P_],g,(x,y,z+.03*s),seg))
    def rad(h): # inner radius at height h above neck
        for (r0,z0),(r1,z1) in zip(bulb,bulb[1:]):
            if z0<=h<=z1: return (r0+(r1-r0)*(h-z0)/max(1e-6,z1-z0))-.003
        return .07
    top=[(0,.0)]+[(max(.001,rad(h)),h) for h in [i*.115*fill/.7/14 for i in range(1,15)]]; hh=top[-1][1]; top+= [(top[-1][0]*.55,hh-.012),(0.0,hh-.03)]
    o.append(lathe('su',[(r*s,(zz+.215+.03)*s) for r,zz in top],sm,(x,y,z),seg))
    lv=.075; bot=[(0,-.214)]+[(max(.001,rad(h)),-h) for h in [.213-i*(.213-lv-.07)/10 for i in range(0,11)]]; hb=bot[-1][1]; rb=bot[-1][0]; bot+=[(rb*.6,hb+.022),(rb*.25,hb+.047),(.004,hb+.06),(0,hb+.061)]
    o.append(lathe('sd',[(r*s,(zz+.215+.03)*s) for r,zz in bot],sm,(x,y,z),seg))
    cap=smooth_prof([(0,0),(.115,0),(.12,.008),(.112,.018),(.095,.026),(.07,.03),(0,.03)],4)
    o.append(lathe('ca',[(r*s,zz*s) for r,zz in cap],M['brass'],(x,y,z),seg)); o.append(lathe('cb',[(r*s,-zz*s) for r,zz in cap],M['brass'],(x,y,z+.49*s),seg))
    for a in(-30,210,90):
        a=math.radians(a); o.append(lathe('po',[(r*s,zz*s) for r,zz in smooth_prof([(.005,.02),(.0085,.06),(.005,.1),(.006,.18),(.012,.245),(.006,.31),(.005,.39),(.0085,.43),(.005,.47)],4)],M['brass'],(x+.1*s*math.cos(a),y+.1*s*math.sin(a),z),20))
    return o
def sandmat(): return bump(mat('sand','#d9b27a',.85),900,.6,.0015,2)
def R4():
    base('green'); plinth(h=.95); hourglass((0,-.9,.95),1.32,sand=sandmat()); std((0,-.9,1.3),300,60,24); reflcard((-1.8,-3.0,1.9),(math.radians(80),0,math.radians(-34)),.45,1.6,22)
    camera((0,-5.2,1.32),(0,-.9,1.27),1.36); META['R4']=dict(neck=proj((0,-.9,.95+(.03+.215)*1.32)),bottom=proj((0,-.9,.95+(.03+.215-.085)*1.32))); return ['amb','key']
def R4b():
    base('green'); g=glassmat(); sm=sandmat(); n=[]
    for r in range(4):
        z=.82+r*.41; box('sh',(1.5,.24,.018),(0,-.13,z-.009),M['brass'],.003)
        for c in range(4):
            x=(c-1.5)*.29; hourglass((x,-.14,z),.70,g,sm,32)
    std((0,0,1.55),480,95,40); reflcard((-1.8,-3.0,1.9),(math.radians(80),0,math.radians(-34)),.45,1.6,22)
    camera((0,-6,1.5),(0,-.1,1.5),2.15); META['R4b']=dict(necks=[proj(((c-1.5)*.29,-.14,.82+r*.41+(.245)*.70)) for r in range(4) for c in range(4)],drop=abs(proj((0,-.14,1))[1]-proj((0,-.14,1-.085*.70))[1])); return ['amb','key']
def marble():
    m=mat('marble','#ebe7e0',.22); b=m.node_tree.nodes['Principled BSDF']; b.inputs['Subsurface Weight'].default_value=.12; b.inputs['Subsurface Radius'].default_value=(.02,.015,.01)
    c=N(m,'ShaderNodeTexCoord'); n=N(m,'ShaderNodeTexNoise'); n.inputs['Scale'].default_value=5; n.inputs['Detail'].default_value=12; n.inputs['Distortion'].default_value=1.6; L(m,c.outputs['Object'],n.inputs[0]); r=N(m,'ShaderNodeValToRGB'); e=r.color_ramp.elements
    e[0].position=.46; e[0].color=lin('#f1ede6'); e[1].position=.54; e[1].color=lin('#eeeae3'); q=r.color_ramp.elements.new(.5); q.color=lin('#a9a59f'); L(m,n.outputs[0],r.inputs[0]); L(m,r.outputs[0],b.inputs['Base Color']); return m
def R5(slide=0,opened=False):
    base('plum'); plinth(h=.95,w=.5); mb=marble(); y=-.9; w,d,h=.44,.24,.34; z0=.95; dz=.0
    lift=.0 if not opened else .24
    box('bot',(w,d,h*.6),(0,y,z0+h*.3),mb,.016,5); t=box('top',(w,d,h*.4),(0,y+(.05 if opened else 0),z0+h*.6+h*.2+.012+lift),mb,.016,5)
    if opened: t.rotation_euler=(math.radians(-24),0,math.radians(3))
    zz=z0+h*.6+.006
    # zipper teeth on front edge
    n=34
    for i in range(n):
        x=-w/2+.02+i*(w-.04)/(n-1); passed=opened or x<(-w/2+.03+slide*(w-.06))
        off=.0035 if not passed else .012
        for s in(-1,1): 
            q=box('th',(.0062,.012,.009),(x+(s*.0032 if not passed else 0),y-d/2-.003,zz+s*off),M['brass'],.0015,2)
            if opened and s>0: q.hide_render=True
    if not opened:
        x=-w/2+.03+slide*(w-.06); box('sl',(.034,.016,.034),(x,y-d/2-.010,zz),M['brass'],.006,4); box('sl2',(.014,.008,.07),(x,y-d/2-.017,zz-.05),M['brass'],.004,4); lathe('slr',[(.012,-.004),(.018,-.004),(.018,.004),(.012,.004)],M['brass'],(x,y-d/2-.018,zz-.092),32).rotation_euler=(math.pi/2,0,0)
    else:
        a=area('glow',(0,y,zz+.01),(math.pi,0,0),.36,16,(1,.88,.62),.18); a2=area('glow',(0,y,zz+.06),(math.radians(80),0,0),.36,5,(1,.88,.62),.05)
        r=random.Random(3); ph=[('#e8794a','#5a2d6b'),('#4ac0c8','#0f3a55'),('#f1c75a','#c2502e'),('#7fb069','#2b4d3a'),('#d86a8f','#3b1e4d')]
        for i,(px,py,pz,ry,rx) in enumerate([(-.13,-.03,.10,-16,-12),(.02,.02,.15,4,-8),(.15,-.02,.09,18,-14),(-.05,-.07,.055,-6,-10),(.085,-.08,.045,9,-8)]):
            c=box('ph',(.115,.002,.085),(px,y+py,zz+pz),M['card'],.0005,1); c.rotation_euler=(math.radians(rx),math.radians(ry),0)
            q=box('ph2',(.101,.0012,.071),(0,-.0016,0),mat('p%d'%i,ph[i][0],.5),0); q.parent=c
            q=box('ph3',(.101,.0008,.026),(0,-.0022,-.0225),mat('q%d'%i,ph[i][1],.5),0); q.parent=c
            q=lathe('ph4',[(0,0),(.011,0),(.011,.0005),(0,.0005)],mat('s%d'%i,'#fff1c9',.5),(0.022,-.0026,.014),24); q.parent=c; q.rotation_euler=(math.pi/2,0,0)
    std((0,y,1.15),260,55,24); reflcard((-1.8,-3.0,1.9),(math.radians(80),0,math.radians(-34)),.5,1.6,16)
    camera((0,-5.2,1.42),(0,-.9,1.2),1.30); META['R5']=dict(front=[proj((-w/2-.02,y-d/2,zz+.05)),proj((w/2+.02,y-d/2,zz-.12))]); return ['amb','key']+(['glow'] if opened else [])
ADS=[('a1',-.55,2.20,.32,.40),('a2',-.13,2.28,.40,.40),('a5',.41,2.24,.33,.33),('a3',-.52,1.715,.38,.29),('a6',.47,1.855,.37,.235),('a8',.46,1.435,.42,.36),('a4',-.51,1.275,.40,.32),('a9',-.10,1.14,.30,.30),('a7',.71,2.14,.17,.20)]
ADS=[a for a in ADS if a[0]!='a7']+[('a7',.80,2.30,.0,.0)]; ADS=ADS[:-1]
def R6(only=False):
    base('pink'); q={}; camera((0,-6.5,1.55),(0,0,1.66),2.62)
    if not only:
        for n,x,z,w,h in ADS:
            W_=.05+.02*(w>.35); frame('f'+n,w,h,M['gold'],(x,-.03,z),W=W_,D=.035); m=mat('m'+n,'#888888',.35); b=m.node_tree.nodes['Principled BSDF']; i=N(m,'ShaderNodeTexImage'); i.image=bpy.data.images.load(T+'ads/%s.png'%n); L(m,i.outputs[0],b.inputs['Base Color'])
            me=bpy.data.meshes.new('c'); me.from_pydata([(-w/2,0,-h/2),(w/2,0,-h/2),(w/2,0,h/2),(-w/2,0,h/2)],[],[(0,1,2,3)]); uv=me.uv_layers.new(); 
            for k,c in enumerate([(0,0),(1,0),(1,1),(0,1)]): uv.data[k].uv=c
            o=obj('c'+n,me,m); o.location=(x,-.034,z); q[n]=quad(x,-.05,z,w+2*W_,h+2*W_)
    w,h=.15,.175; x,z=-.02,1.70; frame('ff',w,h,M['gold'],(x,-.03,z),W=.028,D=.02); m=mat('mf','#888888',.5); b=m.node_tree.nodes['Principled BSDF']; i=N(m,'ShaderNodeTexImage'); i.image=bpy.data.images.load(T+'ads/file.png'); L(m,i.outputs[0],b.inputs['Base Color'])
    me=bpy.data.meshes.new('c'); me.from_pydata([(-w/2,0,-h/2),(w/2,0,-h/2),(w/2,0,h/2),(-w/2,0,h/2)],[],[(0,1,2,3)]); uv=me.uv_layers.new(); 
    for k,c in enumerate([(0,0),(1,0),(1,1),(0,1)]): uv.data[k].uv=c
    o=obj('cf',me,m); o.location=(x,-.034,z); q['file']=quad(x,-.04,z,w+.056,h+.056)
    std((0,0,1.75),480,110,42); spot('pin',(0,-2.4,3.2),(x,0,z),260,9,.4)
    META.setdefault('R6',{}).update({k:v for k,v in q.items()}); return ['amb','key','pin']
def R7():
    base('teal'); plinth((0,-.9),1.05); barrier(-1.7,(-.72,.72)); box('plac',(.2,.006,.1),(0,-1.133,.875),M['brass'],.001)
    area('amb',(0,-3,3.5),(0,0,0),5,80,(.95,1,1),5); spot('key',(0,-1.6,3.5),(0,-.9,1.05),620,24,.55)
    camera((0,-6.5,1.5),(0,-.6,1.38),2.95); META['R7']=dict(card=quad(0,-1.137,.875,.2,.1),top=proj((0,-.9,1.05)),lamp=proj((0,-1.6,3.5))); return ['amb','key']
def R9():
    base('teal'); w=.62; frame('fr',w,w,M['gold'],(0,-.03,1.74),W=.10,D=.055); box('cv',(w,.01,w),(0,-.028,1.74),mat('cv','#05100f',.4),0); box('plac',(.66,.01,.30),(0,-.007,1.12),M['card'],.002)
    std((0,0,1.6),380,90,34); screen_light((0,-.05,1.74),.5,.5,4); camera((0,-6,1.5),(0,0,1.5),2.0); META['R9']=dict(canvas=quad(0,-.034,1.74,w,w),card=quad(0,-.013,1.12,.66,.30)); return ['amb','key','scr']
def PH(col):
    base(col); plinth(h=.95,w=.62); e,p,(sw,sh,d)=phone((0,-.96,1.285),(math.radians(-4),0,0),.62); box('st',(.34,.12,.02),(0,-.955,.962),M['brass'],.004)
    std((0,-.9,1.3),170,60,26); reflcard((-1.5,-3.2,1.9),(math.radians(80),0,math.radians(-26)),.35,1.8,12); screen_light((0,-1.0,1.29),.28,.56,3.2,(math.radians(86),0,0))
    camera((0,-4.4,1.33),(0,-.96,1.265),.93,dof=3.42,f=1.4); bpy.context.scene.camera.data.sensor_width=36; META['P_'+col]=dict(screen=objquad(e,sw,sh,-d/2-.0012)); return ['amb','key','scr']
def CD(col):
    base(col); box('plac',(.40,.012,.27),(0,-.008,1.5),M['card'],.002)
    for sx in(-1,1):
        for sz in(-1,1): lathe('scw',smooth_prof([(0,.004),(.006,.003),(.007,0)],3),M['brass'],(sx*.183,-.0145,1.5+sz*.118),24).rotation_euler=(math.pi/2,0,0)
    spot('key',(-1.1,-1.3,2.7),(0,0,1.5),130,28,.9); area('amb',(0,-3,3.2),(math.radians(40),0,0),3,40,(1,.95,.9),3)
    camera((0,-3,1.5),(0,0,1.5),.80); META['C_'+col]=dict(card=quad(0,-.014,1.5,.40,.27)); return ['amb','key']

def ENF():
    s=reset(); mats(); cols=['ox','blue','ochre','green','pink','teal']; DW,DH,W,H,DL=1.5,2.45,2.5,3.5,4.2
    me=bpy.data.meshes.new('floor'); me.from_pydata([(-W,-12,0),(W,-12,0),(W,30,0),(-W,30,0)],[],[(0,1,2,3)]); obj('floor',me,floormat())
    me=bpy.data.meshes.new('ceil'); me.from_pydata([(-W,-12,H),(W,-12,H),(W,30,H),(-W,30,H)],[],[(3,2,1,0)]); obj('ceil',me,mat('ceil','#cfc8bb',.8))
    for i,c in enumerate(cols):
        y=i*DL; wm=wallmat(COL[c]); dl=lin(COL[c]); dm=mat('dd%d'%i,tuple(x*.62 for x in dl[:3])+(1,),.38); last=i==len(cols)-1
        def q(name,vs,m):
            me=bpy.data.meshes.new(name); me.from_pydata(vs,[],[(0,1,2,3)]); return obj(name,me,m)
        if last: q('w',[(-W,y,0),(W,y,0),(W,y,H),(-W,y,H)],wm)
        else:
            q('w',[(-W,y,0),(-DW/2,y,0),(-DW/2,y,H),(-W,y,H)],wm); q('w',[(DW/2,y,0),(W,y,0),(W,y,H),(DW/2,y,H)],wm); q('w',[(-DW/2,y,DH),(DW/2,y,DH),(DW/2,y,H),(-DW/2,y,H)],wm)
            o,=frame('case%d'%i,DW,2*DH,M['trim'],(0,y,0),W=.17,D=.07,beads=False)
            for sx in(-1,1): box('jamb',(.02,.34,DH),(sx*(DW/2-.0),y+.17,DH/2),M['trim'],.002)
            box('jt',(DW,.34,.02),(0,y+.17,DH),M['trim'],.002)
            q('wb',[(-W,y+.34,0),(-DW/2,y+.34,0),(-DW/2,y+.34,H),(-W,y+.34,H)],wm); q('wb',[(DW/2,y+.34,0),(W,y+.34,0),(W,y+.34,H),(DW/2,y+.34,H)],wm); q('wb',[(-DW/2,y+.34,DH),(DW/2,y+.34,DH),(DW/2,y+.34,H),(-DW/2,y+.34,H)],wm)
        y0=(y-DL+.34) if i else -12
        for sx in(-1,1):
            q('s',[(sx*W,y0,0),(sx*W,y,0),(sx*W,y,H),(sx*W,y0,H)],wm); box('sd',(.024,y-y0,.92),(sx*(W-.012),(y+y0)/2,.46),dm,0)
            for k,(w,h) in enumerate([(.9,1.1)]):
                yy=y-DL/2+.17
                for o in frame('sf',w,h,M['gold'],(sx*(W-.03),yy,1.72)): o.rotation_euler=(0,0,sx*-math.pi/2 if sx>0 else math.pi/2)
                o=box('cv',(w,.01,h),(sx*(W-.026),yy,1.72),mat('cv','#0a0a0d',.3),0); o.rotation_euler=(0,0,math.pi/2)
        for sx in(-1,1):
            if last: break
            ww=W-DW/2-.17; box('dadof',(ww,.024,.92),(sx*(W-ww/2),y-.012,.46),dm,0)
        if last: box('dadof',(2*W,.024,.92),(0,y-.012,.46),dm,0); rail('chair',.88,[(.024,0),(.05,.02),(.062,.03),(.062,.045),(.03,.06),(0,.07)],dm,-W,W,y)
        a=area('r%d'%i,(0,y-DL*.5+.1,H-.05),(0,0,0),2.6,62 if not last else 26,(1,.93,.84),1.2); a.visible_camera=False
        for sx in(-1,1): 
            sp=spot('r%d'%i,(sx*.7,y-1.6,H-.1),(sx*1.55,y,1.9),70,50,.8)
    yl=(len(cols)-1)*DL; plinth((0,yl-1.1),1.05); spot('r5',(0,yl-1.7,H-.05),(0,yl-1.1,1.05),430,30,.5); spot('r5',(0,yl-1.9,H-.1),(0,yl,2.0),160,40,.9)
    camera((0,-5.2,1.5),(0,10,1.5),1,(1080,1920)); s.camera.data.lens=50; return ['r%d'%i for i in range(6)]
