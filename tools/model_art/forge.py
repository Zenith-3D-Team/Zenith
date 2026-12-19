"""Rigid machine kit. Build in Z-up tile coordinates. Export at ground centre, -Z north."""
from collections import defaultdict
from itertools import product
import json
from math import cos, sin, sqrt, tau
from pathlib import Path
import struct

import finish

O = (0., 0., 0.)
X, Y, Z = (1,0,0), (0,1,0), (0,0,1)


def add(a,b):
    return tuple(x+y for x,y in zip(a,b))


def sub(a,b):
    return tuple(x-y for x,y in zip(a,b))


def mul(a,k):
    return tuple(x*k for x in a)


def dot(a,b):
    return sum(x*y for x,y in zip(a,b))


def cross(a,b):
    x,y,z = a
    r,s,t = b
    return (y*t-z*s,z*r-x*t,x*s-y*r)


def unit(a):
    return mul(a, 1/sqrt(dot(a,a)))


def godot(a):
    return (a[0], a[2], -a[1])


def basis(w, up=Z):
    if abs(dot(w,up)) > .99999:
        up = Y if abs(w[1]) < .99 else X
    u = unit(cross(up,w))
    return u, cross(w,u)


def rotate(v,rot):
    x,y,z = v
    a,b,c = rot
    y,z = y*cos(a)-z*sin(a), y*sin(a)+z*cos(a)
    x,z = x*cos(b)+z*sin(b), z*cos(b)-x*sin(b)
    return (x*cos(c)-y*sin(c), y*cos(c)+x*sin(c), z)


def triangulate(points, normal):
    # Ear clipping for concave extrusions. Strictly convex faces take the fan path.
    def side(i,j,k):
        return dot(cross(sub(points[j],points[i]),sub(points[k],points[i])),normal)
    ids = list(range(len(points)))
    if all(side(i-2,i-1,i)>0 for i in ids):
        return [(0,i-1,i) for i in ids[2:]]
    result = []
    while len(ids)>3:
        for h,j in enumerate(ids):
            i,k = ids[h-1],ids[(h+1)%len(ids)]
            if side(i,j,k) <= 1e-11:
                continue
            if any(min(side(i,j,q),side(j,k,q),side(k,i,q))>=-1e-11
                   for q in ids if q not in (i,j,k)):
                continue
            result.append((i,j,k))
            ids.pop(h)
            break
        else:
            raise ValueError("Non-simple prism outline")
    return result+[tuple(ids)]


class Part:
    def __init__(self,name,pivot,axis,motion):
        self.name,self.pivot,self.axis,self.motion = name,pivot,unit(axis),motion
        self.groups = defaultdict(lambda: ([],[]))

    def face(self,mat,points,uv=None,normals=None,concave=False):
        pts = [sub(p,self.pivot) for p in points]
        n = unit(cross(sub(pts[1],pts[0]),sub(pts[2],pts[0])))
        if concave and dot(n, normals[0])<0:
            n = normals[0]
        if uv is None:
            edges = [sub(b,a) for a,b in zip(pts,pts[1:]+pts[:1])]
            u = unit(max(edges,key=lambda v:dot(v,v)))
            v = cross(n,u)
            def coords(axis):
                values = [dot(p,axis) for p in pts]
                return [(c-min(values))/max(1e-10,max(values)-min(values)) for c in values]
            uv = list(zip(coords(u),coords(v)))
        vertices,indices = self.groups[mat if mat in finish.GLOW else 'alloy']
        start = len(vertices)
        for i,p in enumerate(pts):
            vertices.append((godot(p),godot(normals[i] if normals else n),finish.uv(mat,*uv[i])))
        triangles = triangulate(pts,n) if concave else [(0,i-1,i) for i in range(2,len(pts))]
        indices.extend(start+k for tri in triangles for k in tri)

    def prism(self,mat,points,offset):
        pts = list(points)
        area = O
        for a,b in zip(pts,pts[1:]+pts[:1]):
            area = add(area,cross(a,b))
        if dot(area,offset)<0:
            pts.reverse()
        top = [add(p,offset) for p in pts]
        normal = unit(offset)
        self.face(mat,top,normals=[normal]*len(pts),concave=True)
        self.face(mat,pts[::-1],normals=[mul(normal,-1)]*len(pts),concave=True)
        for i in range(len(pts)):
            self.face(mat,[pts[i-1],pts[i],top[i],top[i-1]])

    def box(self,mat,center,size,bevel=0,rot=O):
        half = mul(size,.5)
        bevel = min(bevel,min(half)*.96)
        def vertex(signs,k):
            return add(center,rotate([s*(w-(bevel if i!=k else 0)) for i,(s,w) in enumerate(zip(signs,half))],rot))
        def face(pts):
            if dot(cross(sub(pts[1],pts[0]),sub(pts[2],pts[0])),sub(pts[0],center))<0:
                pts.reverse()
            self.face(mat,pts)
        for i in range(3):
            j,k = (i+1)%3,(i+2)%3
            for s in (-1,1):
                a = [1]*3
                a[i] = s
                plane = []
                for a[j],a[k] in ((-1,-1),(1,-1),(1,1),(-1,1)):
                    plane.append(vertex(a,i))
                face(plane)
                if bevel:
                    for a[j] in (-1,1):
                        strip = []
                        for a[k],l in ((-1,i),(-1,j),(1,j),(1,i)):
                            strip.append(vertex(a,l))
                        face(strip)
        if bevel:
            for signs in product((-1,1),repeat=3):
                face([vertex(signs,k) for k in range(3)])

    def beam(self,mat,a,b,width,depth=None,up=Z):
        u,v = basis(unit(sub(b,a)),up)
        pts = [add(a,add(mul(u,x*width/2),mul(v,y*(depth or width)/2)))
               for x,y in ((1,1),(-1,1),(-1,-1),(1,-1))]
        self.prism(mat,pts,sub(b,a))

    def cyl(self,mat,a,b,r,n=10,r2=None,caps=True):
        self._tube(mat,a,b,r,r if r2 is None else r2,0,n,caps)

    def ring(self,mat,a,b,outer,inner,n=12):
        self._tube(mat,a,b,outer,outer,inner,n,True)

    def _tube(self,mat,a,b,r,s,h,n,caps):
        axis = unit(sub(b,a))
        u,v = basis(axis)
        spokes = [add(mul(u,cos(tau*i/n)),mul(v,sin(tau*i/n))) for i in range(n)]
        def rim(o,size):
            return [add(o,mul(d,size)) for d in spokes]
        bot,top = rim(a,r),rim(b,s)
        inner,upper = rim(a,h),rim(b,h)
        slope = (r-s)/dot(sub(b,a),axis)
        normals = [unit(add(d,mul(axis,slope))) for d in spokes]
        for i in range(n):
            j = i-1
            if min(r,s)>0:
                self.face(mat,[bot[j],bot[i],top[i],top[j]],[(0,0),(1,0),(1,1),(0,1)],
                          [normals[j],normals[i],normals[i],normals[j]])
            else:
                self.face(mat,[bot[j],bot[i],top[i]] if r else [bot[j],top[i],top[j]])
            if h:
                self.face(mat,[inner[i],inner[j],upper[j],upper[i]])
                self.face(mat,[top[j],top[i],upper[i],upper[j]])
                self.face(mat,[bot[i],bot[j],inner[j],inner[i]])
        if caps and not h:
            if r:
                self.face(mat,bot[::-1])
            if s:
                self.face(mat,top)

    def pipe(self,mat,points,r,n=8):
        dirs = [unit(sub(b,a)) for a,b in zip(points,points[1:])]
        u,v = basis(dirs[0])
        ring = [mul(add(mul(u,cos(tau*i/n)),mul(v,sin(tau*i/n))),r) for i in range(n)]
        for i,p in enumerate(points):
            prev = dirs[max(0,i-1)]
            feed = dirs[min(i,len(dirs)-1)]
            plane = unit(add(prev,feed))
            miter = [sub(q,mul(prev,dot(q,plane)/dot(prev,plane))) for q in ring]
            ring = [sub(q,mul(feed,dot(q,feed))) for q in miter]
            end = [add(p,q) for q in miter]
            if i:
                for j in range(n):
                    self.face(mat,[start[j-1],start[j],end[j],end[j-1]])
            else:
                self.face(mat,end[::-1])
            start = end
        self.face(mat,end)


class Model:
    def __init__(self,name,seconds=2):
        self.name,self.seconds,self.parts = name,seconds,[]
        self.body = self.part("body")

    def part(self,name,pivot=O,axis=Z,motion=None):
        p = Part(name,pivot,axis,motion)
        self.parts.append(p)
        return p

    def save(self,path):
        # Compact used swatches to a 512-square page without resampling any texels.
        indices = {int(finish.GRID*u)+finish.GRID*int(finish.GRID*v) for part in self.parts for vertices,_ in part.groups.values()
                   for _,_,(u,v) in vertices}
        glb = GLB(tuple(sorted(indices)))
        frames = round(self.seconds*60)
        times = None
        if any(p.motion for p in self.parts):
            times = glb.array([(i*self.seconds/frames,) for i in range(frames+1)])
        for p in self.parts:
            glb.part(p,times,frames)
        glb.save(Path(path))


class GLB:
    def __init__(self,indices):
        if len(indices)>16:
            raise ValueError("A machine uses more than one 4x4 material page")
        self.swatches = {index:i for i,index in enumerate(indices)}
        self.data = bytearray()
        self.doc = {k:[] for k in ('nodes','meshes','accessors','bufferViews','materials','textures','images')}
        self.doc.update(asset={'version':'2.0','generator':'Zenith Foundry'},scene=0,scenes=[{'nodes':[]}])
        self.clip = {'name':'working','channels':[],'samplers':[]}
        for i,png in enumerate(finish.textures(indices)):
            self.doc['images'].append(dict(bufferView=self.buffer(png),mimeType='image/png'))
            self.doc['textures'].append(dict(source=i))

    def buffer(self,raw):
        views = self.doc['bufferViews']
        views.append(dict(buffer=0,byteOffset=len(self.data),byteLength=len(raw)))
        self.data.extend(raw)
        self.data.extend(b'\0'*(-len(self.data)%4))
        return len(views)-1

    def array(self,values,index=False):
        count = len(values)
        n = len(values[0])
        raw = struct.pack('<'+str(count*n)+('H' if index else 'f'),*(x for v in values for x in v))
        acc = dict(bufferView=self.buffer(raw),componentType=5123 if index else 5126,
                   type=['','SCALAR','VEC2','VEC3','VEC4'][n],count=count)
        if n in (1,3):
            acc.update(min=list(map(min,zip(*values))),max=list(map(max,zip(*values))))
        self.doc['accessors'].append(acc)
        return len(self.doc['accessors'])-1

    def material(self,key):
        materials = self.doc['materials']
        for i,m in enumerate(materials):
            if m['name']==key:
                return i
        mat = dict(name=key,pbrMetallicRoughness=dict(baseColorTexture=dict(index=0),
                   metallicRoughnessTexture=dict(index=1)),normalTexture=dict(index=2),
                   occlusionTexture=dict(index=1))
        if key in finish.GLOW:
            mat['emissiveFactor'] = finish.GLOW[key]
        materials.append(mat)
        return len(materials)-1

    def compact_uv(self,uv):
        u,v = uv[0]*finish.GRID,uv[1]*finish.GRID
        idx = self.swatches[int(u)+finish.GRID*int(v)]
        return ((idx%4+u-int(u))/4,(idx//4+v-int(v))/4)

    def part(self,p,times,frames):
        idx = len(self.doc['nodes'])
        mesh = dict(name=p.name,primitives=[])
        for key,(vertices,indices) in p.groups.items():
            xyz,norm,uv = zip(*vertices)
            attrs = dict(POSITION=self.array(xyz),NORMAL=self.array(norm),TEXCOORD_0=self.array([self.compact_uv(pair) for pair in uv]))
            mesh['primitives'].append(dict(attributes=attrs,indices=self.array([(i,) for i in indices],True),
                                           material=self.material(key)))
        self.doc['meshes'].append(mesh)
        node = dict(name=p.name,mesh=idx,translation=godot(p.pivot))
        self.doc['nodes'].append(node)
        self.doc['scenes'][0]['nodes'].append(idx)
        if not p.motion:
            return
        samples = [p.motion(i/frames) for i in range(frames+1)]
        keys = {'translation':[godot(add(p.pivot,d)) for d,a in samples],
                'rotation':[(*mul(godot(p.axis),sin(a/2)),cos(a/2)) for d,a in samples]}
        for channel,values in keys.items():
            node[channel] = values[0]
            if all(v==values[0] for v in values):
                continue
            self.clip['channels'].append(dict(sampler=len(self.clip['samplers']),target=dict(node=idx,path=channel)))
            self.clip['samplers'].append(dict(input=times,output=self.array(values),interpolation='LINEAR'))

    def save(self,path):
        # The ground-centred root always faces north. Rotated joints live below it.
        nodes = self.doc['nodes']
        root = dict(name='Machine', children=self.doc['scenes'][0]['nodes'])
        self.doc['scenes'][0]['nodes'] = [len(nodes)]
        nodes.append(root)
        if self.clip['channels']:
            self.doc['animations'] = [self.clip]
        self.doc['buffers'] = [{'byteLength':len(self.data)}]
        raw = json.dumps(self.doc,separators=(',',':'),allow_nan=False).encode()
        raw += b' '*(-len(raw)%4)
        path.parent.mkdir(parents=True,exist_ok=True)
        with path.open('wb') as f:
            f.write(struct.pack('<4sIIII',b'glTF',2,28+len(raw)+len(self.data),len(raw),0x4e4f534a))
            f.write(raw)
            f.write(struct.pack('<II',len(self.data),0x004e4942))
            f.write(self.data)
