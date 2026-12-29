"""Shapes made of grids of points, each with its own painted picture, written as one .glb: for the pentapods
(gleba_pentapods.py) and the demolishers' remains (tools/model_art/demolisher_remains.py).

A `Sheet` is one picture in the model's atlas. It belongs to a grid of points (rows x columns, x east, y up, z south,
as in Godot), and its painter is told for every texel where on that grid it lies: `paint(Texels)` gives the colour as
Factorio's screen shows it (sRGB, 0 to 255), a height (tiles), the roughness and the occlusion. So bumps, pits and cracks sit
in the model's own space, with no seam where a ring closes. `Node.lay(sheet, points)` puts a grid of the same size
anywhere with that picture: five legs share one.

Plain numpy, scipy (nearest points) and Pillow: no Blender and no Godot. Colours are numbers in the scripts that use it.
"""

import io
import json
import math
import struct

import numpy as np
from PIL import Image

import bake_pbr

PAD = 4  # texels round each picture, painted on into them


# --- Numbers for painters -------------------------------------------------------------------------------------------

def noise(p, scale, seed=0.0):
    """Smooth noise 0..1 over points (..., 3), `scale` bumps a tile."""
    q = np.asarray(p, np.float32).reshape(-1, 3) * scale + np.float32(seed * 17.31 + 100.0)
    return bake_pbr.vnoise3(q).reshape(p.shape[:-1])


def clouds(p, scale, seed=0.0):
    """Three octaves of it."""
    q = np.asarray(p, np.float32).reshape(-1, 3) * scale + np.float32(seed * 17.31 + 100.0)
    return bake_pbr.fbm3(q).reshape(p.shape[:-1])


def ramp(a, b, v):
    t = np.clip((v - a) / (b - a), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def mix(a, b, k):
    k = np.clip(k, 0.0, 1.0)[..., None]
    return np.asarray(a, float) * (1 - k) + np.asarray(b, float) * k


def near(p, seeds, count=1):
    """Distances of points (..., 3) to their `count` nearest seeds, and which those are."""
    from scipy.spatial import cKDTree
    d, i = cKDTree(np.asarray(seeds, float)).query(np.asarray(p, float).reshape(-1, 3), k=count)
    shape = p.shape[:-1] + ((count,) if count > 1 else ())
    return d.reshape(shape), i.reshape(shape)


def cells(p, seeds):
    """(how far a point is from the border between its two nearest seeds, which seed it belongs to)."""
    d, i = near(p, seeds, 2)
    return d[..., 1] - d[..., 0], i[..., 0]


def warts(p, spacing, seed=0, size=0.45):
    """Round warts scattered about `spacing` tiles apart: 0 between them, up to 1 on their tops."""
    q = np.asarray(p, float).reshape(-1, 3) / spacing
    base = np.floor(q).astype(np.int64)
    out = np.zeros(len(q))
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dz in (-1, 0, 1):
                c = base + np.array((dx, dy, dz))
                h = [bake_pbr._hash3_uint((c[:, 0] + 911 * k + seed).astype(np.int32), c[:, 1].astype(np.int32),
                                          (c[:, 2] - 577 * k).astype(np.int32)) for k in range(4)]
                at = c + np.stack(h[:3], -1)
                r = size * (0.45 + 0.75 * h[3])
                d = np.linalg.norm(q - at, axis=1) / r
                out = np.maximum(out, np.clip(1 - d * d, 0, 1) * (h[3] > 0.25))
    return out.reshape(p.shape[:-1])


# --- Shapes ----------------------------------------------------------------------------------------------------------

def unit(v):
    v = np.asarray(v, float)
    return v / max(float(np.linalg.norm(v)), 1e-9)


def curve(points, steps):
    """A smooth line (Catmull-Rom) through points, `steps` to each stretch."""
    p = [np.asarray(q, float) for q in points]
    p = [2 * p[0] - p[1]] + p + [2 * p[-1] - p[-2]]
    out = []
    for k in range(1, len(p) - 2):
        for s in range(steps):
            t = s / steps
            out.append(0.5 * (2 * p[k] + (p[k + 1] - p[k - 1]) * t + (2 * p[k - 1] - 5 * p[k] + 4 * p[k + 1] - p[k + 2]) * t * t
                              + (3 * p[k] - p[k - 1] - 3 * p[k + 1] + p[k + 2]) * t ** 3))
    out.append(p[-2])
    return np.array(out)


def tube(path, radii, segs, up=(0.0, 1.0, 0.0), flat=1.0, caps=True, bumps=None):
    """Rings (n, segs + 1, 3) round a line, the first column again as the last, its seam on the under side. `flat`: the
    rings' height as a share of their width (a number, or one for each ring). `bumps`: (rings, segs) factors on the radius."""
    path = np.asarray(path, float)
    n = len(path)
    radii = np.broadcast_to(np.asarray(radii, float), (n,))
    flat = np.broadcast_to(np.asarray(flat, float), (n,))
    side = None
    rows = []
    for k in range(n):
        ahead = unit(path[min(k + 1, n - 1)] - path[max(k - 1, 0)])
        if side is None:
            side = np.cross(ahead, np.asarray(up, float))
            if np.linalg.norm(side) < 1e-3:
                side = np.cross(ahead, (0.0, 0.0, 1.0))
        side = unit(side - ahead * side.dot(ahead))
        over = np.cross(side, ahead)
        a = 2 * np.pi * np.arange(segs) / segs - np.pi / 2
        r = radii[k] * (np.ones(segs) if bumps is None else np.asarray(bumps[k], float))
        ring = path[k] + (np.cos(a) * r)[:, None] * side + (np.sin(a) * r * flat[k])[:, None] * over
        rows.append(ring)
    if caps:
        rows = [np.repeat(path[:1], segs, 0)] + rows + [np.repeat(path[-1:], segs, 0)]
    pts = np.array(rows)
    return np.concatenate([pts, pts[:, :1]], axis=1)


def turned(axis, profile, segs, centre, reach=None, start=None):
    """Rings (rows, segs + 1, 3) turned round `axis` through `centre`: profile [(radius, how far along the axis), ...].
    `reach`: (rows, segs) factors on the radius."""
    axis = unit(axis)
    first = unit(np.cross(axis, start if start is not None else ((0.0, 0.0, 1.0) if abs(axis[2]) < 0.9 else (1.0, 0.0, 0.0))))
    second = np.cross(axis, first)
    a = 2 * np.pi * np.arange(segs) / segs
    around = np.cos(a)[:, None] * first + np.sin(a)[:, None] * second
    rows = []
    for k, (r, h) in enumerate(profile):
        f = np.ones(segs) if reach is None else np.asarray(reach[k], float)
        rows.append(np.asarray(centre, float) + around * (r * f)[:, None] + axis * h)
    pts = np.array(rows)
    return np.concatenate([pts, pts[:, :1]], axis=1)


def cone(at, along, radius, length, segs=5, lean=(0.0, 0.0, 0.0)):
    """A spike: two rows, the foot and the tip."""
    tip = unit(np.asarray(along, float) + np.asarray(lean, float)) * length
    foot = turned(along, [(radius, 0.0)], segs, at)[0]
    return np.array([foot, np.repeat((np.asarray(at, float) + tip)[None], segs + 1, 0)])


def _triangles(pts):
    """The grid's triangles as indices, without those of no area."""
    ni, nj = pts.shape[:2]
    i, j = np.meshgrid(np.arange(ni - 1), np.arange(nj - 1), indexing="ij")
    a, b, c, d = i * nj + j, (i + 1) * nj + j, (i + 1) * nj + j + 1, i * nj + j + 1
    tris = np.concatenate([np.stack([a, b, c], -1).reshape(-1, 3), np.stack([a, c, d], -1).reshape(-1, 3)])
    p = pts.reshape(-1, 3)
    area = np.linalg.norm(np.cross(p[tris[:, 1]] - p[tris[:, 0]], p[tris[:, 2]] - p[tris[:, 0]]), axis=1)
    return tris[area > 1e-7]


def _normals(pts, tris):
    """Smooth normals: the faces round a place, by their area, also across a closed ring's seam and at a pole."""
    p = pts.reshape(-1, 3)
    face = np.cross(p[tris[:, 1]] - p[tris[:, 0]], p[tris[:, 2]] - p[tris[:, 0]])
    _u, place = np.unique(np.round(p * 2000).astype(np.int64), axis=0, return_inverse=True)
    place = place.reshape(-1)
    sums = np.zeros((place.max() + 1, 3))
    for k in range(3):
        np.add.at(sums, place[tris[:, k]], face)
    n = sums[place]
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)


def skin(pts, out="ring"):
    """(triangles, normals) of a grid with its outside outward: `out` "ring" away from each row's middle, "up", or a point
    it faces away from."""
    tris = _triangles(pts)
    p = pts.reshape(-1, 3)
    face = np.cross(p[tris[:, 1]] - p[tris[:, 0]], p[tris[:, 2]] - p[tris[:, 0]])
    mid = p[tris].mean(1)
    if isinstance(out, str) and out == "up":
        side = face[:, 1].sum()
    elif isinstance(out, str):
        middles = np.repeat(pts[:, :-1].mean(1), pts.shape[1], axis=0)
        side = (face * (mid - middles[tris].mean(1))).sum()
    else:
        side = (face * (mid - np.asarray(out, float))).sum()
    if side < 0:
        tris = tris[:, ::-1]
    return tris, _normals(pts, tris)


# --- Pictures --------------------------------------------------------------------------------------------------------

class Texels:
    """What a painter is told: p (h, w, 3) places, n normals, t and u (0..1) along the rows and round the columns."""

    def __init__(self, p, n, t, u):
        self.p, self.n, self.t, self.u = p, n, t, u


class Sheet:
    def __init__(self, name, pts, paint, out="ring", closed=True, disc=False, weight=1.0):
        self.name, self.pts, self.paint, self.closed, self.disc, self.weight = name, np.asarray(pts, float), paint, closed, disc, weight
        tris, normals = skin(self.pts, out)
        self.tris = tris
        self.normals = normals.reshape(self.pts.shape)
        ni, nj = self.pts.shape[:2]
        down = np.linalg.norm(np.diff(self.pts, axis=0), axis=2)
        round_ = np.linalg.norm(np.diff(self.pts, axis=1), axis=2)
        self.rows = np.concatenate([[0.0], np.cumsum(np.maximum(down.mean(1), 1e-4))])
        self.long = float(self.rows[-1])
        self.wide = float(round_.sum(1).max())
        self.rows /= self.long
        self.rect = (0, 0, 1, 1)  # texels, inside the padding
        if disc:  # the grid's first row is the rim, its last the middle
            self.long = self.wide = 2 * self.long

    def uv(self, size):
        """The grid's places in the atlas (ni * nj, 2)."""
        ni, nj = self.pts.shape[:2]
        x0, y0, w, h = self.rect
        u = np.broadcast_to(np.arange(nj) / (nj - 1), (ni, nj))
        v = np.broadcast_to(self.rows[:, None], (ni, nj))
        if self.disc:
            r = (1 - v) / 2
            u, v = 0.5 + r * np.cos(u * 2 * np.pi), 0.5 + r * np.sin(u * 2 * np.pi)
        return np.stack([(x0 + u * w) / size, (y0 + v * h) / size], -1).reshape(-1, 2)

    def render(self):
        """(colour, height, rough, occlusion) pictures with the padding, and the step a texel is (tiles) across and down."""
        x0, y0, w, h = self.rect
        ni, nj = self.pts.shape[:2]
        x = (np.arange(-PAD, w + PAD) + 0.5) / w
        y = (np.arange(-PAD, h + PAD) + 0.5) / h
        u, v = np.meshgrid(x, y)
        if self.disc:
            dx, dy = u - 0.5, v - 0.5
            v = np.clip(1 - 2 * np.hypot(dx, dy), 0, 1)
            u = (np.arctan2(dy, dx) / (2 * np.pi)) % 1.0
        u = u % 1.0 if self.closed else np.clip(u, 0, 1)
        v = np.clip(v, 0, 1)
        row = np.clip(np.interp(v, self.rows, np.arange(ni)), 0, ni - 1 - 1e-6)
        col = np.clip(u * (nj - 1), 0, nj - 1 - 1e-6)
        i, j = row.astype(int), col.astype(int)
        fi, fj = (row - i)[..., None], (col - j)[..., None]

        def at(a):
            return (a[i, j] * (1 - fi) + a[i + 1, j] * fi) * (1 - fj) + (a[i, j + 1] * (1 - fi) + a[i + 1, j + 1] * fi) * fj

        p, n = at(self.pts), at(self.normals)
        n = n / np.maximum(np.linalg.norm(n, axis=2, keepdims=True), 1e-9)
        colour, height, rough, ao = self.paint(Texels(p, n, v, u))
        shape = u.shape
        across = np.full(shape, self.wide / w)
        downward = np.full(shape, self.long / h)
        return (np.broadcast_to(colour, shape + (3,)), np.broadcast_to(height, shape), np.broadcast_to(rough, shape),
                np.broadcast_to(ao, shape), across, downward)


def _pack(sheets, size):
    """Places the pictures in shelves, all at one number of texels a tile (times their weight), the most that fits."""
    order = sorted(sheets, key=lambda s: -s.long * s.weight)

    def fit(k):
        x = y = tall = 0
        places = []
        for s in order:
            w, h = max(4, round(s.wide * s.weight * k)), max(4, round(s.long * s.weight * k))
            if w + 2 * PAD > size:
                return None
            if x + w + 2 * PAD > size:
                x, y, tall = 0, y + tall, 0
            if y + h + 2 * PAD > size:
                return None
            places.append((x + PAD, y + PAD, w, h))
            x += w + 2 * PAD
            tall = max(tall, h + 2 * PAD)
        return places

    low, high = 0.5, float(size)
    for _ in range(24):
        k = (low + high) / 2
        if fit(k) is None:
            high = k
        else:
            low = k
    for s, rect in zip(order, fit(low)):
        s.rect = rect
    return low


def _picture(array, quality):
    out = io.BytesIO()
    Image.fromarray(np.clip(np.rint(array), 0, 255).astype(np.uint8), "RGB").save(out, "JPEG", quality=quality, subsampling=0)
    return out.getvalue()


class Node:
    """A node of the .glb: its parts in the model's own space, its pivot as the node's place."""

    def __init__(self, name, pivot=(0.0, 0.0, 0.0)):
        self.name, self.pivot = name, np.asarray(pivot, float)
        self.parts = []

    def lay(self, sheet, pts=None, out="ring"):
        """The sheet's grid as it is, or one of the same size elsewhere with its picture."""
        if pts is None:
            self.parts.append((sheet, sheet.pts, sheet.tris, sheet.normals.reshape(-1, 3)))
            return
        pts = np.asarray(pts, float)
        assert pts.shape == sheet.pts.shape, (self.name, sheet.name, pts.shape, sheet.pts.shape)
        tris, normals = skin(pts, out)
        self.parts.append((sheet, pts, tris, normals))

    def triangles(self):
        return sum(len(t) for _s, _p, t, _n in self.parts)


class Model:
    """The sheets and nodes of one .glb. `gain`: the share of the colour as Factorio's screen shows it that is written
    (Zenith's light brings a surface up from it)."""

    def __init__(self, name, size=1024, material="pbr_body", gain=0.72):
        self.name, self.size, self.material, self.gain = name, size, material, gain
        self.sheets, self.nodes = [], []

    def sheet(self, name, pts, paint, **kw):
        s = Sheet(name, pts, paint, **kw)
        self.sheets.append(s)
        return s

    def node(self, name, pivot=(0.0, 0.0, 0.0)):
        n = Node(name, pivot)
        self.nodes.append(n)
        return n

    def triangles(self):
        return sum(n.triangles() for n in self.nodes)

    def box(self, scale=1.0):
        p = np.concatenate([q.reshape(-1, 3) for n in self.nodes for _s, q, _t, _n in n.parts])
        return p.min(0) * scale, p.max(0) * scale

    def pictures(self):
        """The atlases: colour, occlusion-roughness-metal, normal ((size, size, 3), 0..255)."""
        size = self.size
        _pack(self.sheets, size)
        colour = np.zeros((size, size, 3))
        orm = np.zeros((size, size, 3))
        normal = np.zeros((size, size, 3))
        used = np.zeros((size, size), bool)
        orm[..., 0], orm[..., 1] = 255.0, 200.0
        normal[:] = (128.0, 128.0, 255.0)
        for s in self.sheets:
            c, height, rough, ao, across, down = s.render()
            gx, gy = np.zeros(height.shape), np.zeros(height.shape)
            gx[:, 1:-1] = (height[:, 2:] - height[:, :-2]) / (2 * across[:, 1:-1])
            gy[1:-1] = (height[2:] - height[:-2]) / (2 * down[1:-1])
            n = np.stack([-gx, gy, np.ones(gx.shape)], -1)  # green: up the picture
            n /= np.linalg.norm(n, axis=2, keepdims=True)
            x, y, w, h = s.rect
            area = (slice(y - PAD, y + h + PAD), slice(x - PAD, x + w + PAD))
            colour[area] = np.clip(c, 0, 255) * self.gain
            orm[area] = np.stack([np.clip(ao, 0.12, 1), np.clip(rough, 0.05, 1), np.zeros(ao.shape)], -1) * 255
            normal[area] = 128 + 127 * n
            used[area] = True
        colour[~used] = colour[used].mean(0)
        return colour, orm, normal

    def save(self, path, scale=1.0, generator="Zenith tools/models/skin_paint.py", plain=False):
        """`plain`: the colour only, for a model drawn with Factorio's own light (pack.json "shading": "factorio")."""
        colour, orm, normal = self.pictures()
        images = [_picture(colour, 88), _picture(orm, 84), _picture(normal, 88)]
        material = {"name": self.material, "pbrMetallicRoughness": {
            "baseColorTexture": {"index": 0}, "baseColorFactor": [1.0, 1.0, 1.0, 1.0], "metallicRoughnessTexture": {"index": 1},
            "metallicFactor": 1.0, "roughnessFactor": 1.0},
            "occlusionTexture": {"index": 1}, "normalTexture": {"index": 2}, "doubleSided": True}
        if plain:
            images = images[:1]
            material = {"name": self.material, "doubleSided": True, "pbrMetallicRoughness": {
                "baseColorTexture": {"index": 0}, "metallicFactor": 0.0, "roughnessFactor": 0.8}}
        nodes = []
        for n in self.nodes:
            p, nn, uv, tris, base = [], [], [], [], 0
            for sheet, pts, t, normals in n.parts:
                p.append((pts.reshape(-1, 3) - n.pivot) * scale)
                nn.append(normals)
                uv.append(sheet.uv(self.size))
                tris.append(t + base)
                base += pts.shape[0] * pts.shape[1]
            p, nn, uv, tris = np.concatenate(p), np.concatenate(nn), np.concatenate(uv), np.concatenate(tris)
            kept, tris = np.unique(tris, return_inverse=True)  # (a pole's and a tip's spare corners go)
            nodes.append({"name": n.name, "pivot": n.pivot * scale, "prims": [{
                "attributes": {"POSITION": p[kept], "NORMAL": nn[kept], "TEXCOORD_0": uv[kept]}, "indices": tris.reshape(-1), "material": 0}]})
        write_glb(path, nodes, [material], images, generator)


def write_glb(path, nodes, materials, images, generator):
    """nodes: [{name, pivot, prims: [{attributes: {name: array}, indices, material}]}]. A name in `attributes` with an
    integer array is stored as it is, as shares of its type's most."""
    blob, views, accessors = bytearray(), [], []

    def view(data, target=None):
        while len(blob) % 4:
            blob.append(0)
        views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
        if target:
            views[-1]["target"] = target
        blob.extend(data)
        return len(views) - 1

    def accessor(array, target, place=False):
        a = np.ascontiguousarray(array)
        whole = np.issubdtype(a.dtype, np.integer)
        if not whole:
            a = a.astype("<f4")
        kind = "SCALAR" if a.ndim == 1 else {2: "VEC2", 3: "VEC3", 4: "VEC4"}[a.shape[1]]
        component = {"uint16": 5123, "uint32": 5125, "float32": 5126}[a.dtype.name]
        acc = {"bufferView": view(a.tobytes(), target), "componentType": component, "count": len(a), "type": kind}
        if whole and target == 34962:
            acc["normalized"] = True
        if place:
            acc["min"], acc["max"] = [float(c) for c in a.min(0)], [float(c) for c in a.max(0)]
        accessors.append(acc)
        return len(accessors) - 1

    meshes, listed = [], []
    for n in nodes:
        prims = []
        for prim in n["prims"]:
            attributes = {k: accessor(v, 34962, k == "POSITION") for k, v in prim["attributes"].items()}
            count = len(prim["attributes"]["POSITION"])
            index = prim["indices"].astype("<u2" if count < 65535 else "<u4")
            prims.append({"attributes": attributes, "indices": accessor(index, 34963), "material": prim["material"], "mode": 4})
        meshes.append({"name": n["name"], "primitives": prims})
        listed.append({"name": n["name"], "mesh": len(meshes) - 1})
        if any(abs(float(c)) > 0 for c in n["pivot"]):
            listed[-1]["translation"] = [float(c) for c in n["pivot"]]
    doc = {"asset": {"version": "2.0", "generator": generator}, "scene": 0,
           "scenes": [{"name": "Scene", "nodes": list(range(len(listed)))}], "nodes": listed, "materials": materials,
           "meshes": meshes, "accessors": accessors}
    if images:
        doc["images"] = [{"bufferView": view(data), "mimeType": "image/jpeg"} for data in images]
        doc["samplers"] = [{"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}]
        doc["textures"] = [{"source": k, "sampler": 0} for k in range(len(images))]
    while len(blob) % 4:
        blob.append(0)
    doc["bufferViews"], doc["buffers"] = views, [{"byteLength": len(blob)}]
    text = json.dumps(doc, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, 28 + len(text) + len(blob)))
        f.write(struct.pack("<II", len(text), 0x4E4F534A) + text)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))


def spread(count, seed):
    """`count` repeatable numbers 0..1."""
    return np.random.default_rng(seed).random(count)


def turn_y(p, angle):
    """Points turned about the upright axis, counter-clockwise seen from above (Godot's yaw)."""
    c, s = math.cos(angle), math.sin(angle)
    p = np.asarray(p, float)
    return np.stack([p[..., 0] * c + p[..., 2] * s, p[..., 1], -p[..., 0] * s + p[..., 2] * c], -1)
