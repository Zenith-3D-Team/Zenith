"""Kit for the planets' rocks, craters, ice, ore heaps and scrap (vulcanus_rocks.py, fulgora_rock.py, scrap.py, the
icebergs of gleba_aquilo_nature.py and the acid vent of nauvis_rocks_vents.py). NumPy, SciPy and Pillow only.

One tile per unit in glTF's axes: x east, y up, z south; the origin is the ground under the middle. A Stone collects
triangles with a colour per corner (sRGB, 0 to 1), is fitted to its box and written as a .glb. Each surface has one
small tileable picture of the grain, drawn here; its mean is taken out of the corner colours, so what the caller asks
for is what is seen on average. Nothing of Factorio's pictures is read or stored: the colours were measured by eye and
number and written down in the scripts.
"""
from __future__ import annotations

from functools import lru_cache
from io import BytesIO
from math import cos, pi, sin, tau
from pathlib import Path
import sys
import zlib

import numpy as np
from PIL import Image
from scipy.spatial import ConvexHull

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PLACEHOLDERS = ROOT / "client/assets/models/packs/placeholders"
FOUNDRY = ROOT / "model-packs/foundry"
for _folder in (HERE.parent / "models/nature", HERE.parent / "models"):
    if str(_folder) not in sys.path:
        sys.path.append(str(_folder))

from nauvis_materials import _Tile, _step, relief_maps  # noqa: E402

GENERATOR = "Zenith tools/model_art/planet_stone.py"
BUDGET = 3000


# --- colour ----------------------------------------------------------------------------------------------------------

def rgb(colour):
    """'3f62b0' or (63, 98, 176) as sRGB from 0 to 1."""
    if isinstance(colour, str):
        colour = tuple(bytes.fromhex(colour.lstrip("#")))
    return np.asarray(colour, float) / 255.


def linear(c):
    c = np.asarray(c, float)
    return np.where(c <= .04045, c / 12.92, ((np.maximum(c, 0.) + .055) / 1.055) ** 2.4)


def srgb(c):
    c = np.asarray(c, float)
    return np.where(c <= .0031308, c * 12.92, 1.055 * np.maximum(c, 0.) ** (1 / 2.4) - .055)


def step(a, b, x):
    """0 at a, 1 at b, smooth between."""
    t = np.clip((np.asarray(x, float) - a) / (b - a), 0., 1.)
    return t * t * (3 - 2 * t)


def blend(a, b, t):
    """a to b by t, a number per row."""
    t = np.asarray(t, float)
    return a + (np.asarray(b) - a) * t[..., None]


# --- noise -----------------------------------------------------------------------------------------------------------

def _corner(ix, iy, iz, seed):
    h = (ix * 374761393 + iy * 668265263 + iz * 2147483647 + seed * 1274126177) & 0xffffffff
    h = ((h ^ (h >> 13)) * 1103515245) & 0xffffffff
    return ((h ^ (h >> 16)) & 0xffff) / 32767.5 - 1.


def noise(p, seed=0):
    """Smooth value noise in -1 to 1 at points (n, 3)."""
    p = np.asarray(p, float) + 1000.
    cell = np.floor(p).astype(np.int64)
    f = p - cell
    f = f * f * (3 - 2 * f)
    out = 0.
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = np.where(dx, f[:, 0], 1 - f[:, 0]) * np.where(dy, f[:, 1], 1 - f[:, 1]) * np.where(dz, f[:, 2], 1 - f[:, 2])
                out = out + w * _corner(cell[:, 0] + dx, cell[:, 1] + dy, cell[:, 2] + dz, seed)
    return out


def rough(p, seed=0, scale=1., octaves=3):
    """Noise in several sizes, each half as wide and half as strong as the one before."""
    p = np.asarray(p, float) * scale
    return sum(noise(p * 2 ** i, seed + 17 * i) * .5 ** i for i in range(octaves))


# --- shapes: (points (n, 3), triangles (m, 3)), seen from outside against the clock ----------------------------------

def turn(p, yaw=0., tilt=0., roll=0.):
    """Points turned about x by tilt, about z by roll, then about y by yaw."""
    x, y, z = np.asarray(p, float).T
    y, z = y * cos(tilt) - z * sin(tilt), y * sin(tilt) + z * cos(tilt)
    x, y = x * cos(roll) - y * sin(roll), x * sin(roll) + y * cos(roll)
    return np.stack((x * cos(yaw) + z * sin(yaw), y, -x * sin(yaw) + z * cos(yaw)), axis=1)


def _weld(tris):
    corners = np.round(tris.reshape(-1, 3), 6)
    points, back = np.unique(corners, axis=0, return_inverse=True)
    faces = back.reshape(-1, 3)
    ok = (faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 0] != faces[:, 2])
    return points, faces[ok]


def split(points, faces, n):
    """Each triangle cut into n * n."""
    if n == 1:
        return points, faces
    a, b, c = (points[faces[:, i]] for i in range(3))
    at = lambda i, j: a + (b - a) * (i / n) + (c - a) * (j / n)
    out = []
    for i in range(n):
        for j in range(n - i):
            out.append(np.stack((at(i, j), at(i + 1, j), at(i, j + 1)), axis=1))
            if i + j < n - 1:
                out.append(np.stack((at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)), axis=1))
    return _weld(np.concatenate(out))


def hull(points):
    """The convex body round the points."""
    points = np.asarray(points, float)
    body = ConvexHull(points)
    faces = body.simplices.copy()
    a, b, c = (points[faces[:, i]] for i in range(3))
    flip = np.einsum("ij,ij->i", np.cross(b - a, c - a), body.equations[:, :3]) < 0
    faces[flip] = faces[flip][:, ::-1]
    return _weld(points[faces])


def ball(n):
    """A round body of 20 * n * n triangles."""
    g = (1 + 5 ** .5) / 2
    v = np.array([(s, t * g, 0) for s in (-1, 1) for t in (-1, 1)], float)
    v = np.concatenate((v, v[:, [2, 0, 1]], v[:, [1, 2, 0]]))
    points, faces = split(*hull(v), n)
    return points / np.linalg.norm(points, axis=1)[:, None], faces


def block(rng, corners, radii, square=.25):
    """A broken block: the body round `corners` points strewn over a rounded box. Few corners: big flat faces."""
    d = rng.normal(size=(corners, 3))
    d /= np.linalg.norm(d, axis=1)[:, None]
    d *= (1 + square * (1 / np.abs(d).max(axis=1) - 1))[:, None] * rng.uniform(.9, 1.06, (corners, 1))
    return hull(d * radii)


def boulder(rng, corners, radii, square, n):
    """A block() in 20 * n * n even triangles, its edges a little worn."""
    body = ConvexHull(block(rng, corners, radii, square)[0])
    points, faces = ball(n)
    way = points * radii
    way /= np.linalg.norm(way, axis=1)[:, None]
    lean = way @ body.equations[:, :3].T
    return way * np.where(lean > 1e-6, -body.equations[:, 3] / np.maximum(lean, 1e-6), np.inf).min(axis=1)[:, None], faces


def cut(points, planes):
    """Points past a plane (direction, distance) pressed flat onto it."""
    points = points.copy()
    for direction, distance in planes:
        n = np.asarray(direction, float)
        n = n / np.linalg.norm(n)
        points -= np.maximum(points @ n - distance, 0.)[:, None] * n
    return points


def loft(rings, bottom=False, top=True):
    """Skin over rings of points (levels, n, 3), lowest first, each running against the clock seen from above."""
    rings = np.asarray(rings, float)
    levels, n = rings.shape[:2]
    points = rings.reshape(-1, 3)
    faces = []
    for i in range(levels - 1):
        for k in range(n):
            a, b = i * n + k, i * n + (k + 1) % n
            c, d = a + n, b + n
            if (i + k) % 2:
                faces += [(a, b, d), (a, d, c)]
            else:
                faces += [(a, b, c), (b, d, c)]
    extra = []
    for wanted, i, last in ((bottom, 0, False), (top, levels - 1, True)):
        if wanted:
            m = len(points) + len(extra)
            extra.append(rings[i].mean(axis=0))
            for k in range(n):
                a, b = i * n + k, i * n + (k + 1) % n
                faces.append((a, b, m) if last else (b, a, m))
    if extra:
        points = np.concatenate((points, extra))
    return points, np.array(faces)


def ring(angles, radius, y, centre=(0., 0.)):
    """Points round (x, z) `centre`, against the clock seen from above."""
    a = np.asarray(angles, float)
    r = np.broadcast_to(radius, a.shape)
    return np.stack((centre[0] + r * np.cos(a), np.broadcast_to(y, a.shape), centre[1] - r * np.sin(a)), axis=1)


def plate(outline, thick, bevel=0.):
    """A flat piece lying on y = 0 to `thick`: its outline (n, 2) in x and z, against the clock seen from above, any
    shape without holes seen from its middle; its upper rim taken off by `bevel`."""
    o = np.asarray(outline, float)
    flat = lambda k, y: np.stack((o[:, 0] * k, np.full(len(o), y), o[:, 1] * k), axis=1)
    if bevel:
        k = 1 - bevel / np.abs(o).max()
        return loft([flat(1., 0.), flat(1., thick - bevel * .6), flat(k, thick)], bottom=True)
    return loft([flat(1., 0.), flat(1., thick)], bottom=True)


def outline(rng, n, long, wide, ragged=.18):
    """An uneven n-cornered outline for plate()."""
    a = (np.arange(n) + rng.uniform(-.28, .28, n)) * tau / n + rng.uniform(0, tau)
    r = rng.uniform(1 - ragged, 1 + ragged, n)
    return np.stack((np.cos(a) * r * long / 2, -np.sin(a) * r * wide / 2), axis=1)


def outward(tris):
    """Unit normals and doubled areas."""
    n = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    size = np.linalg.norm(n, axis=1)
    return n / np.maximum(size, 1e-12)[:, None], size


def surface_from(tris, origin, direction):
    """Where a line from outside first meets the triangles: (point, normal) or None."""
    direction = np.asarray(direction, float) / np.linalg.norm(direction)
    a, e1, e2 = tris[:, 0], tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0]
    p = np.cross(direction, e2)
    det = np.einsum("ij,ij->i", e1, p)
    ok = np.abs(det) > 1e-9
    inv = np.where(ok, 1 / np.where(ok, det, 1.), 0.)
    s = np.asarray(origin, float) - a
    u = np.einsum("ij,ij->i", s, p) * inv
    q = np.cross(s, e1)
    v = (q @ direction) * inv
    t = np.einsum("ij,ij->i", e2, q) * inv
    hit = ok & (u >= 0) & (v >= 0) & (u + v <= 1) & (t > 0)
    if not hit.any():
        return None
    i = np.where(hit, t, np.inf).argmin()
    n = np.cross(e1[i], e2[i])
    return np.asarray(origin, float) + t[i] * direction, n / np.linalg.norm(n)


# --- the grain's pictures --------------------------------------------------------------------------------------------

def _png(picture):
    out = BytesIO()
    Image.fromarray(np.clip(np.rint(picture), 0, 255).astype(np.uint8)).save(out, "PNG", optimize=True)
    return out.getvalue()


@lru_cache(maxsize=None)
def grain(kind):
    """The tileable pictures of a surface: (colour, normal, occlusion-roughness-metal) as PNGs, and the colour's mean
    in linear light. Pale and nearly grey: the corners bring the colour. The same bytes in every model that uses them,
    so the client keeps one copy."""
    t = _Tile(256, 7300 + zlib.crc32(kind.encode()) % 997)
    fine = t.noise(110)
    grit = t.noise(47) + .5 * fine
    coarse = t.noise(6) + .5 * t.noise(17)
    pits = _step(-1.35, -2.1, t.noise(31) + .45 * grit)
    metal = 0.
    if kind == "runnel":  # a chimney's wall: melt that ran down it
        runs = t.noise(30, 5) + .5 * t.noise(64, 9)
        p = 205 + 13 * runs + 8 * grit + 7 * coarse - 12 * pits
        h = 1.5 * runs + .45 * coarse + .35 * grit - .6 * pits
        r = .90 + .04 * grit
    elif kind == "clinker":  # slag: thin crusts over bubbles
        crust = t.noise(9, 22) + .5 * t.noise(24, 40)
        p = 204 + 12 * crust + 10 * grit + 9 * coarse - 14 * pits
        h = 1.1 * crust + .7 * coarse + .4 * grit - .8 * pits
        r = .88 + .05 * grit
    elif kind == "sulfur":
        p = 208 + 12 * coarse + 13 * grit - 20 * pits
        h = .85 * coarse + .65 * grit - .8 * pits
        r = .90 + .04 * grit
    elif kind == "berg":  # old ice: long shallow flow lines and a little frost
        flow = t.noise(5, 20) + .5 * t.noise(9, 44)
        frost = _step(.8, 1.7, coarse + .5 * grit)
        p = 206 + 7 * flow + 5 * grit + 14 * frost
        h = .62 * flow + .35 * coarse + .16 * grit
        r = .46 + .05 * coarse + .3 * frost
    elif kind == "mesa":  # Fulgora's soft red stone, pitted by the sand
        p = 204 + 12 * coarse + 12 * grit - 16 * pits
        h = 1.25 * coarse + .6 * grit - .9 * pits
        r = .92 + .03 * grit
    elif kind == "splinter":  # calcite and tungsten ore: fibres along the break
        fibre = t.noise(7, 54) + .5 * t.noise(15, 100)
        p = 222 + 7 * fibre + 4 * grit
        h = .5 * fibre + .2 * coarse
        r = .62 + .05 * grit
    elif kind == "scrap":  # old paint and iron: scuffs, no shine
        scuff = _step(1.1, 2., t.noise(70, 12)) + _step(1.2, 2.1, t.noise(9, 60))
        stain = _step(.3, 1.5, coarse + .4 * grit)
        p = 214 + 6 * grit - 26 * stain + 16 * scuff
        h = .3 * coarse + .22 * grit - .5 * scuff
        r = .72 + .1 * stain - .06 * scuff
        metal = .1
    else:
        raise ValueError("no grain named " + kind)
    colour, normal, orm = relief_maps(np.stack((p, p, p), axis=2), h, r, min_roughness=.3)
    if metal:
        packed = np.array(Image.open(BytesIO(orm)))
        packed[..., 2] = round(255 * metal)
        orm = _png(packed)
    mean = linear(np.asarray(Image.open(BytesIO(colour)), float) / 255.).mean(axis=(0, 1))
    return colour, normal, orm, mean


# --- a model ---------------------------------------------------------------------------------------------------------

class _Body:
    """What build.py's and the older scripts' checks read of a forge part."""
    name, motion = "body", None

    def __init__(self, groups):
        self.groups = groups


class Stone:
    seconds = 0

    def __init__(self, name, crease=.5, density=.46):
        self.name = name
        self.crease = crease  # faces within this cosine of each other are shaded as one round surface
        self.density = density  # times the grain repeats a tile
        self.rng = np.random.default_rng(zlib.crc32(name.encode()))
        self._tris, self._colours, self._kinds = [], [], []
        self.looks = {}  # surface -> what add() was told of it
        self._ready = None

    def add(self, shape, colours, kind, glow=None, cutout=None, name=None):
        """Triangles of a surface. colours: one, one a point, or one a triangle's corner. glow: (light, strength) of a
        surface that shines by itself. cutout: a picture with holes, (PNG, its mean in linear light), instead of the
        grain's, laid over the ground from -1.5 to 1.5 tiles."""
        points, faces = shape
        tris = np.asarray(points, float)[np.asarray(faces)]
        colours = np.asarray(colours, float)
        if colours.ndim == 1:
            colours = np.broadcast_to(colours, tris.shape)
        elif colours.ndim == 2:
            colours = colours[np.asarray(faces)]
        surface = name or kind
        self.looks.setdefault(surface, {"kind": kind, "glow": glow, "cutout": cutout})
        self._tris.append(tris)
        self._colours.append(np.array(colours))
        self._kinds += [surface] * len(tris)
        self._ready = None

    def triangles(self):
        return len(self._kinds)

    def all(self, surface=None):
        """Every triangle's corners and colours, or a surface's."""
        tris, colours = np.concatenate(self._tris), np.concatenate(self._colours)
        if surface is None:
            return tris, colours
        mine = np.array(self._kinds) == surface
        return tris[mine], colours[mine]

    def _put(self, tris, colours, kinds):
        self._tris, self._colours, self._kinds = [tris], [colours], list(kinds)
        self._ready = None

    def drop_below(self, y):
        """Leaves out what no one can see: triangles that lie wholly under the ground."""
        tris, colours = self.all()
        keep = tris[:, :, 1].max(axis=1) > y
        self._put(tris[keep], colours[keep], np.array(self._kinds)[keep])

    def fit(self, width, height, depth, sink=.055):
        """Scaled to its box: `height` over the ground, its foot `sink` under it, its middle over the origin. What lies
        lower is pressed flat at the foot."""
        tris, colours = self.all()
        tris = tris.copy()
        lo, hi = tris.min(axis=(0, 1)), tris.max(axis=(0, 1))
        tris[:, :, 0] = (tris[:, :, 0] - (lo[0] + hi[0]) / 2) * width / (hi[0] - lo[0])
        tris[:, :, 2] = (tris[:, :, 2] - (lo[2] + hi[2]) / 2) * depth / (hi[2] - lo[2])
        tris[:, :, 1] = np.maximum(tris[:, :, 1] * height / hi[1], -sink)
        tris[:, :, 1][tris[:, :, 1] <= max(lo[1] * height / hi[1], -sink) + 1e-6] = -sink
        self._put(tris, colours, self._kinds)

    def centre(self):
        """Its middle over the origin, its height and size as they are."""
        tris, colours = self.all()
        lo, hi = self.bounds()
        self._put(tris - (lo + hi) / 2 * (1, 0, 1), colours, self._kinds)

    def tint(self, change):
        """Colours put through change(points (n, 3), normals (n, 3), colours (n, 3)), a triangle's normal at each
        of its corners."""
        tris, colours = self.all()
        normals = np.repeat(outward(tris)[0], 3, axis=0)
        new = change(tris.reshape(-1, 3), normals, colours.reshape(-1, 3))
        self._put(tris, np.clip(new, 0., 1.).reshape(colours.shape), self._kinds)

    def bounds(self):
        tris = self.all()[0]
        return tris.min(axis=(0, 1)), tris.max(axis=(0, 1))

    def _vertices(self):
        """Per triangle's corner: place, normal, place in the grain, light that reaches it."""
        if self._ready is not None:
            return self._ready
        from bake import bake
        tris, colours = self.all()
        kinds = np.array(self._kinds)
        flat, size = outward(tris)
        good = size > 1e-8
        tris, colours, kinds, flat, size = tris[good], colours[good], kinds[good], flat[good], size[good]
        self._put(tris, colours, kinds)
        near = {}
        keys = [[(k, *c) for c in np.round(t, 5).tolist()] for k, t in zip(kinds, tris)]
        for i, corners in enumerate(keys):
            for key in corners:
                near.setdefault(key, []).append(i)
        normals = np.empty_like(tris)
        for i, corners in enumerate(keys):
            for j, key in enumerate(corners):
                around = flat[near[key]]
                w = np.maximum(0., around @ flat[i] - self.crease) * size[near[key]]
                n = (around * w[:, None]).sum(axis=0)
                normals[i, j] = n / np.linalg.norm(n)
        axis = np.abs(flat).argmax(axis=1)[:, None]
        uv = np.stack((np.where(axis == 0, tris[:, :, 2], tris[:, :, 0]),
                       np.where(axis == 1, tris[:, :, 2], -tris[:, :, 1])), axis=2) * self.density
        for surface, look in self.looks.items():
            if look["cutout"]:
                mine = kinds == surface
                uv[mine] = np.stack((tris[mine][:, :, 0], tris[mine][:, :, 2]), axis=2) / 3 + .5
        points = tris.copy()
        points[:, :, 1] -= min(0., points[:, :, 1].min())
        light = .3 + .7 * np.clip(bake(points, normals, up=1)[0], 0., 1.)
        for surface, look in self.looks.items():
            if look["glow"] or look["cutout"]:
                light[kinds == surface] = 1.
        self._ready = tris, normals, uv, light, colours, kinds
        return self._ready

    @property
    def parts(self):
        """As a forge.Model has them, for the checks of the scripts beside this one. Those look for a swatch of their
        shared picture in the places in it: this model has none, so all are given as the first one's."""
        tris, normals, uv, _, _, kinds = self._vertices()
        groups = {}
        for surface in self.looks:
            mine = kinds == surface
            if mine.any():
                rows = zip(tris[mine].reshape(-1, 3).tolist(), normals[mine].reshape(-1, 3).tolist(),
                           ((uv[mine].reshape(-1, 2) % 1.) / 32.).tolist())
                groups[surface] = ([(tuple(p), tuple(n), tuple(u)) for p, n, u in rows], list(range(3 * int(mine.sum()))))
        return [_Body(groups)]

    def save(self, path):
        from build_nauvis import GLB
        tris, normals, uv, light, colours, kinds = self._vertices()
        glb = GLB(self.name)
        doc = glb.doc
        doc["asset"]["generator"] = GENERATOR
        pictures = {}
        for surface, look in self.looks.items():
            mine = kinds == surface
            if not mine.any():
                continue
            colour, normal, orm, mean = grain(look["kind"])
            if look["cutout"]:
                colour, mean = look["cutout"]
            slots = []
            for label, data in (("colour", colour), ("normal", normal), ("orm", orm)):
                if data not in pictures:
                    pictures[data] = len(doc["textures"])
                    doc["images"].append({"bufferView": glb.view(data), "mimeType": "image/png", "name": look["kind"] + "-" + label})
                    doc["textures"].append({"sampler": 0, "source": len(doc["images"]) - 1})
                slots.append({"index": pictures[data]})
            material = {"name": surface, "doubleSided": False,
                        "pbrMetallicRoughness": {"baseColorTexture": slots[0], "metallicRoughnessTexture": slots[2],
                                                 "metallicFactor": 1. if look["kind"] == "scrap" else 0., "roughnessFactor": 1.},
                        "normalTexture": slots[1], "occlusionTexture": slots[2]}
            if look["glow"]:
                light_colour, strength = look["glow"]
                material["emissiveFactor"] = list(light_colour)
                material["extensions"] = {"KHR_materials_emissive_strength": {"emissiveStrength": strength}}
                doc["extensionsUsed"] = ["KHR_materials_emissive_strength"]
            if look["cutout"]:
                material.update(alphaMode="MASK", alphaCutoff=.5)
            doc["materials"].append(material)
            corners = linear(colours[mine].reshape(-1, 3)) / mean
            rgba = np.rint(np.clip(np.column_stack((corners, light[mine].reshape(-1))), 0., 1.) * 255).astype("u1")
            rows = np.column_stack((tris[mine].reshape(-1, 3), normals[mine].reshape(-1, 3), uv[mine].reshape(-1, 2), rgba)).astype("<f4")
            rows, order = np.unique(rows, axis=0, return_inverse=True)
            still = np.tile(np.array([[0., .5]], "<f4"), (len(rows), 1))  # (no worn edge, a middling share of dirt)
            attributes = {"POSITION": rows[:, :3], "NORMAL": rows[:, 3:6], "TEXCOORD_0": rows[:, 6:8], "TEXCOORD_1": still,
                          "COLOR_0": rows[:, 8:].astype("u1")}
            glb.primitives.append({"attributes": {k: glb.accessor(a, k == "POSITION") for k, a in attributes.items()},
                                   "indices": glb.accessor(order.astype("<u2").reshape(-1, 1)), "material": len(doc["materials"]) - 1})
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        glb.write(path)

    # What the tests and the scripts' own checks ask.

    def mean(self, surface=None, up=.2):
        """The mean colour seen from above: triangles that face up, by the ground each covers. The mean of the sRGB
        values, as Factorio's pictures were measured."""
        tris, colours = self.all(surface)
        n, size = outward(tris)
        w = np.where(n[:, 1] > up, size * n[:, 1], 0.)
        return (colours.mean(axis=1) * w[:, None]).sum(axis=0) / w.sum()


def write(builders, names, folders):
    """Builds and writes the models, with a line of numbers each."""
    for name in names:
        stone = builders[name]()
        for folder in folders:
            stone.save(Path(folder) / (name + ".glb"))
        lo, hi = stone.bounds()
        if not 0 < stone.triangles() <= BUDGET:
            raise ValueError("%s: %d triangles" % (name, stone.triangles()))
        print("%-32s %5d triangles  %.2f x %.2f x %.2f high  seen from above %s" % (
            name, stone.triangles(), hi[0] - lo[0], hi[2] - lo[2], hi[1], tuple((stone.mean() * 255).round().astype(int).tolist())))


def command(doc, builders, homes=None):
    """`python <script> [--out FOLDER] [names]`: all of its models into Placeholders, or into a folder to look at them.
    homes: names that belong into other packs as well."""
    import argparse
    ap = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path)
    ap.add_argument("models", nargs="*")
    args = ap.parse_args()
    unknown = set(args.models) - set(builders)
    if unknown:
        ap.error("no such model: " + ", ".join(sorted(unknown)))
    for name in args.models or builders:
        folders = [args.out] if args.out else [PLACEHOLDERS, *(homes or {}).get(name, ())]
        write(builders, [name], folders)


__all__ = ["BUDGET", "FOUNDRY", "PLACEHOLDERS", "Stone", "ball", "blend", "block", "boulder", "command", "cut", "grain", "hull", "linear",
           "loft", "noise", "outline", "outward", "pi", "plate", "rgb", "ring", "rough", "split", "srgb", "step", "surface_from",
           "tau", "turn", "write"]
