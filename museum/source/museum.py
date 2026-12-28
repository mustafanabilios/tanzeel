import bpy, bmesh, math, random, os, time
from mathutils import Vector, Matrix
T='/home/claude/work/scene/tex/'
def reset():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    s=bpy.context.scene; s.render.engine='CYCLES'; c=s.cycles; c.device='CPU'
    c.use_denoising=True; c.denoiser='OPENIMAGEDENOISE'; c.denoising_input_passes='RGB_ALBEDO_NORMAL'
    c.max_bounces=6; c.diffuse_bounces=3; c.glossy_bounces=4; c.transmission_bounces=6; c.transparent_max_bounces=8
    c.caustics_reflective=False; c.caustics_refractive=False; c.sample_clamp_indirect=4; c.use_adaptive_sampling=True; c.adaptive_threshold=.05
    s.render.use_persistent_data=True; s.render.film_transparent=False
    s.view_settings.view_transform='Standard'; s.render.threads_mode='AUTO'
    w=bpy.data.worlds.new('w'); s.world=w; w.use_nodes=True
    w.node_tree.nodes['Background'].inputs[0].default_value=(0,0,0,1); w.node_tree.nodes['Background'].inputs[1].default_value=0
    return s
def lin(h):
    h=h.lstrip('#'); v=[int(h[i:i+2],16)/255 for i in(0,2,4)]
    return tuple((x/12.92 if x<=.04045 else ((x+.055)/1.055)**2.4) for x in v)+(1,)
def mat(name,color='#888888',rough=.5,metal=0,**k):
    m=bpy.data.materials.new(name); m.use_nodes=True; n=m.node_tree; b=n.nodes['Principled BSDF']
    b.inputs['Base Color'].default_value=lin(color) if isinstance(color,str) else color
    b.inputs['Roughness'].default_value=rough; b.inputs['Metallic'].default_value=metal
    for kk,v in k.items(): b.inputs[kk.replace('_',' ')].default_value=v
    return m
def N(m,t,**k):
    n=m.node_tree.nodes.new(t)
    for a,v in k.items(): setattr(n,a,v)
    return n
def L(m,a,b): m.node_tree.links.new(a,b)
def bump(m,scale=60,strength=.1,dist=.002,detail=4,rough_var=0):
    b=m.node_tree.nodes['Principled BSDF']; c=N(m,'ShaderNodeTexCoord'); t=N(m,'ShaderNodeTexNoise'); t.inputs['Scale'].default_value=scale; t.inputs['Detail'].default_value=detail
    L(m,c.outputs['Object'],t.inputs['Vector']); u=N(m,'ShaderNodeBump'); u.inputs['Strength'].default_value=strength; u.inputs['Distance'].default_value=dist
    L(m,t.outputs['Fac'],u.inputs['Height']); L(m,u.outputs['Normal'],b.inputs['Normal'])
    if rough_var:
        r=N(m,'ShaderNodeMapRange'); base=b.inputs['Roughness'].default_value; r.inputs[3].default_value=max(0,base-rough_var); r.inputs[4].default_value=base+rough_var
        L(m,t.outputs['Fac'],r.inputs[0]); L(m,r.outputs[0],b.inputs['Roughness'])
    return m
def emis(name,strength=1,color=(1,1,1,1),image=None):
    m=bpy.data.materials.new(name); m.use_nodes=True; nt=m.node_tree; nt.nodes.clear()
    o=nt.nodes.new('ShaderNodeOutputMaterial'); e=nt.nodes.new('ShaderNodeEmission'); e.inputs[0].default_value=color; e.inputs[1].default_value=strength
    if image:
        i=nt.nodes.new('ShaderNodeTexImage'); i.image=bpy.data.images.load(image); nt.links.new(i.outputs[0],e.inputs[0])
    nt.links.new(e.outputs[0],o.inputs[0]); return m
def obj(name,me,m=None,col=None):
    o=bpy.data.objects.new(name,me); bpy.context.scene.collection.objects.link(o)
    if m: me.materials.append(m)
    return o
def box(name,size,loc,m,bev=.004,seg=3):
    me=bpy.data.meshes.new(name); b=bmesh.new(); bmesh.ops.create_cube(b,size=1); bmesh.ops.scale(b,vec=size,verts=b.verts); b.to_mesh(me); b.free()
    o=obj(name,me,m); o.location=loc
    if bev:
        d=o.modifiers.new('b','BEVEL'); d.width=bev; d.segments=seg; d.limit_method='ANGLE'
        for p in me.polygons: p.use_smooth=True
        try: d.harden_normals=True
        except: pass
    return o
def lathe(name,prof,m,loc=(0,0,0),seg=64):
    v=[];f=[];n=len(prof)
    for i in range(seg):
        a=2*math.pi*i/seg
        for r,z in prof: v.append((r*math.cos(a),r*math.sin(a),z))
    for i in range(seg):
        for j in range(n-1):
            a=i*n+j;b=((i+1)%seg)*n+j; f.append((a,b,b+1,a+1))
    me=bpy.data.meshes.new(name); me.from_pydata(v,[],f); me.validate()
    for p in me.polygons: p.use_smooth=True
    o=obj(name,me,m); o.location=loc; return o
def smooth_prof(pts,k=6):
    out=[]; n=len(pts)
    for i in range(n-1):
        p0=pts[max(0,i-1)];p1=pts[i];p2=pts[i+1];p3=pts[min(n-1,i+2)]
        for s in range(k):
            t=s/k; q=lambda a,b,c,d:.5*((2*b)+(-a+c)*t+(2*a-5*b+4*c-d)*t*t+(-a+3*b-3*c+d)*t**3)
            out.append((max(0,q(p0[0],p1[0],p2[0],p3[0])),q(p0[1],p1[1],p2[1],p3[1])))
    return out+[pts[-1]]
def mould(name,path,prof,m,closed=False):
    """extrude profile (outward u, up v) along horizontal rect in XZ plane: path= (w,h) inner rect"""
    pass
def frame(name,w,h,m,loc,W=.13,D=.07,beads=True,scale=1):
    """picture frame, inner opening w x h, profile swept with mitres. local: x right, z up, -y to viewer"""
    p=[(0,.0),(0,.018),(.006,.024),(.014,.02),(.02,.012),(.034,.012),(.05,.022),(.066,.040),(.084,.056),(.1,.064),(.112,.062),(.118,.052),(.124,.05),(.13,.04),(.13,0)]
    p=[(u*W/.13,d*D/.064) for u,d in p]
    v=[];f=[]
    for (sx,sz) in((-1,-1),(1,-1),(1,1),(-1,1)):
        for u,d in p: v.append((sx*(w/2+u),-d,sz*(h/2+u)))
    n=len(p)
    for c in range(4):
        for j in range(n-1):
            a=c*n+j;b=((c+1)%4)*n+j; f.append((a,b,b+1,a+1))
    me=bpy.data.meshes.new(name); me.from_pydata(v,[],f); o=obj(name,me,m); o.location=loc
    d=o.modifiers.new('b','BEVEL'); d.width=.002; d.segments=2; d.limit_method='ANGLE'; d.angle_limit=.3
    objs=[o]
    if beads:
        import numpy as np
        inst=[]
        def sph(us,vs):
            v=[(0,0,1)]+[(math.sin(math.pi*j/vs)*math.cos(2*math.pi*i/us),math.sin(math.pi*j/vs)*math.sin(2*math.pi*i/us),math.cos(math.pi*j/vs)) for j in range(1,vs) for i in range(us)]+[(0,0,-1)]
            f=[(0,1+i,1+(i+1)%us) for i in range(us)]+[(1+(j-1)*us+i,1+j*us+i,1+j*us+(i+1)%us,1+(j-1)*us+(i+1)%us) for j in range(1,vs-1) for i in range(us)]
            l=len(v)-1; f+=[(l,1+(vs-2)*us+(i+1)%us,1+(vs-2)*us+i) for i in range(us)]
            return np.array(v),f
        T10=sph(10,6); T20=sph(20,10)
        def add(T_,r,M): inst.append((T_,np.array(M@Matrix.Diagonal((r,r,r,1)))))
        def row(u,dp,r,gap,sq=(1,1,1),lf=False):
            hw,hh=w/2+u,h/2+u
            for ax,L_ in(('x',2*hw),('z',2*hh)):
                k=max(2,round(L_/gap))
                for s in(-1,1):
                    for i in range(k):
                        t=-L_/2+(i+.5)*L_/k
                        q=(t,-dp,s*hh) if ax=='x' else (s*hw,-dp,t)
                        M=Matrix.Translation(q)
                        if lf:
                            ang=(0 if ax=='x' else math.pi/2); M=M@Matrix.Rotation(-ang,4,'Y')@Matrix.Rotation((.5 if t*s*(1 if ax=='x' else -1)>0 else -.5),4,'Y')@Matrix.Diagonal((sq[0],sq[1],sq[2],1))
                        add(T10,r,M)
        row(.027*W/.13,.012*D/.064,.0048*W/.13,.0115*W/.13)
        row(.088*W/.13,.058*D/.064,.013*W/.13,.0285*W/.13,(.55,.8,1.35),True)
        for sx in(-1,1):
            for sz in(-1,1):
                cx,cz=sx*(w/2+W*.62),sz*(h/2+W*.62)
                for k in range(-3,4):
                    a=math.atan2(sz,sx)+k*.42; r=W*.52*(1-abs(k)*.07)
                    add(T20,W*.15,Matrix.Translation((cx+math.cos(a)*r*.42,-D*.95,cz+math.sin(a)*r*.42))@Matrix.Rotation(-a,4,'Y')@Matrix.Diagonal((1.9,.7,.62,1)))
                add(T20,W*.13,Matrix.Translation((cx,-D*1.12,cz)))
        V=[];F=[];o_=0
        for (tv,tf),mx in inst:
            V.append(tv@mx[:3,:3].T+mx[:3,3]); F+=[tuple(i+o_ for i in f) for f in tf]; o_+=len(tv)
        me=bpy.data.meshes.new(name+'bd'); me.from_pydata(np.vstack(V).tolist(),[],F)
        for q in me.polygons: q.use_smooth=True
        o2=obj(name+'bd',me,m); o2.location=loc; objs.append(o2)
    return objs
def rail(name,z,prof,m,x0=-4,x1=4,y=0):
    """horizontal moulding along x on back wall; prof (depth,z)"""
    v=[];f=[];n=len(prof)
    for x in(x0,x1):
        for d,zz in prof: v.append((x,y-d,z+zz))
    for j in range(n-1): f.append((j,n+j,n+j+1,j+1))
    me=bpy.data.meshes.new(name); me.from_pydata(v,[],f); o=obj(name,me,m); 
    d=o.modifiers.new('b','BEVEL'); d.width=.0025; d.segments=2; d.limit_method='ANGLE'
    return o
def wallmat(color,dark=.62,tile=.62):
    m=mat('wall',color,.62); b=m.node_tree.nodes['Principled BSDF']; b.inputs['Sheen Weight'].default_value=.25; b.inputs['Sheen Roughness'].default_value=.4
    c=N(m,'ShaderNodeTexCoord'); mp=N(m,'ShaderNodeMapping'); mp.inputs['Rotation'].default_value=(math.pi/2,0,0); mp.inputs['Scale'].default_value=(1/tile,1,1/(tile*1.5))
    # use object coords: x,z -> u,v
    s=N(m,'ShaderNodeSeparateXYZ'); q=N(m,'ShaderNodeCombineXYZ'); a=N(m,'ShaderNodeMath',operation='MULTIPLY_ADD'); a.inputs[1].default_value=1/tile; a.inputs[2].default_value=.5
    a2=N(m,'ShaderNodeMath',operation='MULTIPLY'); a2.inputs[1].default_value=1/(tile*1.5)
    L(m,c.outputs['Object'],s.inputs[0]); L(m,s.outputs[0],a.inputs[0]); L(m,s.outputs[2],a2.inputs[0]); L(m,a.outputs[0],q.inputs[0]); L(m,a2.outputs[0],q.inputs[1])
    i=N(m,'ShaderNodeTexImage'); i.image=bpy.data.images.load(T+'damask.png'); i.image.colorspace_settings.name='Non-Color'; L(m,q.outputs[0],i.inputs[0])
    col=lin(color); mx=N(m,'ShaderNodeMix',data_type='RGBA'); mx.inputs[6].default_value=col; mx.inputs[7].default_value=tuple(min(1,x*1.55+.004) for x in col[:3])+(1,)
    L(m,i.outputs[0],mx.inputs[0]); L(m,mx.outputs[2],b.inputs['Base Color'])
    r=N(m,'ShaderNodeMapRange'); r.inputs[3].default_value=.72; r.inputs[4].default_value=.34; L(m,i.outputs[0],r.inputs[0]); L(m,r.outputs[0],b.inputs['Roughness'])
    # weave + pattern relief
    n=N(m,'ShaderNodeTexNoise'); n.inputs['Scale'].default_value=700; ad=N(m,'ShaderNodeMath',operation='MULTIPLY_ADD'); ad.inputs[1].default_value=.35
    L(m,c.outputs['Object'],n.inputs['Vector']); L(m,n.outputs['Fac'],ad.inputs[0]); L(m,i.outputs[0],ad.inputs[2]); u=N(m,'ShaderNodeBump'); u.inputs['Strength'].default_value=.35; u.inputs['Distance'].default_value=.0012
    L(m,ad.outputs[0],u.inputs['Height']); L(m,u.outputs['Normal'],b.inputs['Normal']); return m
def floormat():
    m=mat('floor','#6b4226',.28); b=m.node_tree.nodes['Principled BSDF']; c=N(m,'ShaderNodeTexCoord'); mp=N(m,'ShaderNodeMapping'); mp.inputs['Scale'].default_value=(.55,.55,.55); mp.inputs['Rotation'].default_value=(0,0,math.pi/4)
    L(m,c.outputs['Object'],mp.inputs[0]); i=N(m,'ShaderNodeTexImage'); i.image=bpy.data.images.load(T+'floor.png'); h=N(m,'ShaderNodeTexImage'); h.image=bpy.data.images.load(T+'floor_h.png'); h.image.colorspace_settings.name='Non-Color'
    L(m,mp.outputs[0],i.inputs[0]); L(m,mp.outputs[0],h.inputs[0]); L(m,i.outputs[0],b.inputs['Base Color']); u=N(m,'ShaderNodeBump'); u.inputs['Strength'].default_value=.3; u.inputs['Distance'].default_value=.0015
    L(m,h.outputs[0],u.inputs['Height']); L(m,u.outputs['Normal'],b.inputs['Normal'])
    n=N(m,'ShaderNodeTexNoise'); n.inputs['Scale'].default_value=5; r=N(m,'ShaderNodeMapRange'); r.inputs[3].default_value=.16; r.inputs[4].default_value=.42; L(m,c.outputs['Object'],n.inputs[0]); L(m,n.outputs[0],r.inputs[0]); L(m,r.outputs[0],b.inputs['Roughness'])
    b.inputs['Coat Weight'].default_value=.25; b.inputs['Coat Roughness'].default_value=.12; return m
M={}
def mats():
    M.clear()
    M['gold']=bump(mat('gold','#d9a441',.27,1),45,.25,.0015,5,.12)
    M['brass']=bump(mat('brass','#d8b061',.2,1),90,.04,.001,3,.06)
    M['trim']=bump(mat('trim','#e9e2d2',.42),120,.05,.0006)
    M['stone']=bump(mat('stone','#e6dfd1',.5),160,.12,.0006,8)
    v=mat('velvet','#6d0c18',.8); b=v.node_tree.nodes['Principled BSDF']; b.inputs['Sheen Weight'].default_value=1; b.inputs['Sheen Tint'].default_value=(1,.35,.35,1); b.inputs['Sheen Roughness'].default_value=.35; M['velvet']=bump(v,500,.5,.001)
    M['card']=bump(mat('card','#f4efe4',.6),300,.06,.0004)
    M['black']=mat('black','#050506',.12); M['ti']=bump(mat('ti','#8d8a86',.28,1),200,.03,.0003)
    M['bronze']=bump(mat('bronze','#7a4a28',.34,1),30,.3,.002,6,.16)
def room(color,dado=None,W=4.0,H=3.6,rope=True):
    wm=wallmat(color); dc=dado or color
    dl=lin(dc); dm=bump(mat('dado',tuple(x*.62 for x in dl[:3])+(1,),.38),140,.05,.0006)
    me=bpy.data.meshes.new('wall'); me.from_pydata([(-W,0,0),(W,0,0),(W,0,H),(-W,0,H)],[],[(0,1,2,3)]); obj('wall',me,wm)
    me=bpy.data.meshes.new('floor'); me.from_pydata([(-W,-9,0),(W,-9,0),(W,0,0),(-W,0,0)],[],[(0,1,2,3)]); obj('floor',me,floormat())
    for sx in(-1,1):
        me=bpy.data.meshes.new('side'); me.from_pydata([(sx*W,-9,0),(sx*W,0,0),(sx*W,0,H),(sx*W,-9,H)],[],[(0,1,2,3)] if sx<0 else [(3,2,1,0)]); obj('side',me,wm)
    # wainscot
    box('dado',(2*W,.024,.92),(0,-.012,.46),dm,.001)
    rail('skirt',0,[(.024,.24),(.034,.235),(.04,.22),(.046,.19),(.05,.18),(.05,0)],dm)
    rail('chair',.88,[(.024,0),(.034,.004),(.05,.02),(.062,.03),(.062,.045),(.05,.055),(.03,.06),(0,.07)],dm)
    rail('crown',2.62,[(.0,0),(.03,.006),(.036,.02),(.06,.05),(.1,.09),(.12,.1),(.12,.13),(.14,.135),(.14,.16),(0,.17)],M['trim'])
    # panels in dado
    pw=.86; 
    for i in range(-4,5):
        x=i*(pw+.12)
        for (w,h,lw) in((pw-.1,.46,.022),):
            frame('pn%d'%i,w,h,dm,(x,-.024,.555),W=.03,D=.014,beads=False)
def stanchion(x,y):
    p=smooth_prof([(.0,.0),(.15,.0),(.155,.012),(.13,.03),(.05,.045),(.026,.07),(.022,.12)],5)+[(.022,.86)]+smooth_prof([(.022,.86),(.034,.87),(.034,.9),(.022,.91),(.03,.93),(.038,.955),(.03,.985),(.0,.995)],5)
    return lathe('st',p,M['brass'],(x,y,0))
def rope(a,b,sag=.2,r=.017):
    cu=bpy.data.curves.new('rope','CURVE'); cu.dimensions='3D'; cu.bevel_depth=r; cu.bevel_resolution=6; s=cu.splines.new('POLY'); n=40; s.points.add(n)
    for i in range(n+1):
        t=i/n; s.points[i].co=(a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t,a[2]+(b[2]-a[2])*t-sag*4*t*(1-t),1)
    o=bpy.data.objects.new('rope',cu); bpy.context.scene.collection.objects.link(o); cu.materials.append(M['velvet']); return o
def barrier(y=-1.15,xs=(-.78,.78)):
    o=[]
    for x in xs: o.append(stanchion(x,y))
    o.append(rope((xs[0],y,.89),(xs[1],y,.89),.2)); 
    for s in(-1,1): o.append(rope((s*abs(xs[0]),y,.89),(s*(abs(xs[0])+1.5),y+.1,.89),.2))
    return o
def plinth(loc=(0,-.9),h=1.0,w=.46):
    x,y=loc; m=M['stone']
    return [box('pl',(w,w,h-.12),(x,y,(h-.12)/2+.06),m,.004),box('pb',(w+.08,w+.08,.1),(x,y,.05),m,.008),box('pc',(w+.07,w+.07,.05),(x,y,h-.025),m,.008),box('pc2',(w+.03,w+.03,.03),(x,y,h-.062),m,.006)]
def area(name,loc,rot,size,power,color=(1,1,1),size_y=None,spread=None):
    l=bpy.data.lights.new(name,'AREA'); l.energy=power; l.color=color; l.size=size
    if size_y: l.shape='RECTANGLE'; l.size_y=size_y
    if spread: l.spread=spread
    o=bpy.data.objects.new(name,l); bpy.context.scene.collection.objects.link(o); o.location=loc; o.rotation_euler=rot; o['lg']=name; return o
def spot(name,loc,target,power,angle=30,blend=.6,color=(1,.86,.68),r=.05):
    l=bpy.data.lights.new(name,'SPOT'); l.energy=power; l.color=color; l.spot_size=math.radians(angle); l.spot_blend=blend; l.shadow_soft_size=r
    o=bpy.data.objects.new(name,l); bpy.context.scene.collection.objects.link(o); o.location=loc; o.rotation_euler=(Vector(target)-Vector(loc)).to_track_quat('-Z','Y').to_euler(); o['lg']=name; return o
def camera(loc,target,vfov_h,res=(1080,1920),dof=None,f=4):
    """vfov_h: visible height (m) at target distance"""
    c=bpy.data.cameras.new('c'); o=bpy.data.objects.new('c',c); s=bpy.context.scene; s.collection.objects.link(o); o.location=loc
    d=Vector(target)-Vector(loc); o.rotation_euler=d.to_track_quat('-Z','Y').to_euler(); c.sensor_fit='VERTICAL'; c.sensor_height=36; c.lens=36*d.length/vfov_h
    if dof: c.dof.use_dof=True; c.dof.focus_distance=dof; c.dof.aperture_fstop=f
    s.camera=o; s.render.resolution_x,s.render.resolution_y=res; s.render.resolution_percentage=100; return o
def phone(loc,rot=(0,0,0),h=.42,name='phone',screen=None):
    """standing phone, front faces -y; returns objs, screen plane size"""
    w=h*.485; d=h*.052; r=h*.078
    def rr(w,h,r,n=12):
        pts=[]
        for cx,cz,a0 in((w/2-r,h/2-r,0),(-w/2+r,h/2-r,90),(-w/2+r,-h/2+r,180),(w/2-r,-h/2+r,270)):
            for i in range(n+1):
                a=math.radians(a0+90*i/n); pts.append((cx+r*math.cos(a),cz+r*math.sin(a)))
        return pts
    def slab(nm,w,h,r,y0,y1,m,bev):
        p=rr(w,h,r); n=len(p); v=[(x,y0,z) for x,z in p]+[(x,y1,z) for x,z in p]
        f=[tuple(range(n)),tuple(range(2*n-1,n-1,-1))]+[(i,i+n,(i+1)%n+n,(i+1)%n) for i in range(n)]
        me=bpy.data.meshes.new(nm); me.from_pydata(v,[],f); me.validate(); b=bmesh.new(); b.from_mesh(me); bmesh.ops.recalc_face_normals(b,faces=b.faces); b.to_mesh(me); b.free(); o=obj(nm,me,m)
        if bev: q=o.modifiers.new('b','BEVEL'); q.width=bev; q.segments=4; q.limit_method='ANGLE'
        for g in me.polygons: g.use_smooth=len(g.vertices)==4
        return o
    e=bpy.data.objects.new(name,None); bpy.context.scene.collection.objects.link(e); e.location=loc; e.rotation_euler=rot
    b=slab(name+'_body',w,h,r,-d/2,d/2,M['ti'],d*.28); g=slab(name+'_glass',w*.965,h*.983,r*.9,-d/2-.0006,-d/2+.001,M['black'],0)
    sw,sh=w*.925,h*.965
    p=rr(sw,sh,r*.78); me=bpy.data.meshes.new(name+'_scr'); me.from_pydata([(x,-d/2-.0012,z) for x,z in p],[],[tuple(range(len(p)))]); s=obj(name+'_scr',me,screen or M['black'])
    for o in(b,g,s): o.parent=e
    # side buttons
    for z,hh in((.12,.05),(.03,.035)):
        q=box(name+'_btn',(.0025,d*.4,h*hh*2),(w/2+.0008,0,h*z),M['ti'],.0008); q.parent=e
    return e,[b,g,s],(sw,sh,d)
def proj(pt):
    from bpy_extras.object_utils import world_to_camera_view as w
    bpy.context.view_layer.update(); s=bpy.context.scene; v=w(s,s.camera,Vector(pt)); return (v.x*s.render.resolution_x,(1-v.y)*s.render.resolution_y)
def render(path,lights,samples=64,world=0,hide=(),scale=100,border=None):
    """only light objects whose name in lights stay on"""
    s=bpy.context.scene
    for o in bpy.data.objects:
        if o.type=='LIGHT': o.hide_render=o.name.split('.')[0] not in lights
    for o in hide: o.hide_render=True
    s.world.node_tree.nodes['Background'].inputs[0].default_value=(1,1,1,1); s.world.node_tree.nodes['Background'].inputs[1].default_value=world
    s.cycles.samples=samples; s.render.resolution_percentage=scale
    s.render.image_settings.media_type='IMAGE' if hasattr(s.render.image_settings,'media_type') else None
    s.render.image_settings.file_format='OPEN_EXR'; s.render.image_settings.color_depth='16'; s.render.image_settings.color_mode='RGB'; s.render.image_settings.exr_codec='ZIP'
    s.render.filepath=path; t=time.time(); bpy.ops.render.render(write_still=True)
    for o in hide: o.hide_render=False
    print('RENDER',os.path.basename(path),round(time.time()-t,1),flush=True)
