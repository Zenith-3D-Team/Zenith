"""Compact PBR 3D item builder for Zenith (pure Python + Pillow, zero numpy).

Builds crisp miniature belt/ground items in Z-up tile coords (+X east, +Y north, +Z up)
and exports glTF 2.0 binaries in Godot coords (+X east, +Y up, -Z north), grounded at
y = 0, centred in XZ, zero root rotation, and strictly within specs.ITEM_BUDGET (500).

Each item packs its used swatches into a 2x2 (128x128) or 4x4 (256x256) PBR atlas:
  - baseColorTexture         (sRGB PNG, exposure-calibrated for Godot 4.8 sun/Preview)
  - metallicRoughnessTexture (linear ORM PNG: R=AO, G=Roughness, B=Metallic)
  - occlusionTexture         (shares ORM texture index)
  - normalTexture            (linear GL tangent-space normal PNG)

All non-glowing faces share one PBR material (`alloy`). Genuinely glowing accents
use an additional material with `emissiveFactor`.
"""
from __future__ import annotations

from collections import defaultdict
from io import BytesIO
import json
import math
from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import random
import struct

from PIL import Image, ImageFilter

O = (0.0, 0.0, 0.0)
X = (1.0, 0.0, 0.0)
Y = (0.0, 1.0, 0.0)
Z = (0.0, 0.0, 1.0)

TILE = 64
PAD = 4
MAX_TRIS = 460
MAX_SPAN = 0.34
MAX_HEIGHT = 0.30
MAX_SWATCHES = 16

# Godot 4.8 PBR item shader uses exposure=1.0; keep near-unity for crisp icon-matched brightness.
DIFFUSE_EXPOSURE = 0.96
METAL_EXPOSURE = 1.00


# ---------------------------------------------------------------------------
# Vector & transform helpers
# ---------------------------------------------------------------------------

def add(a, b):
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def mul(a, k):
    return (a[0] * k, a[1] * k, a[2] * k)


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def cross(a, b):
    return (
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    )


def length(a):
    return sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])


def unit(a, fallback=(0.0, 0.0, 1.0)):
    ll = a[0] * a[0] + a[1] * a[1] + a[2] * a[2]
    if ll < 1e-18:
        return fallback
    inv = 1.0 / sqrt(ll)
    return (a[0] * inv, a[1] * inv, a[2] * inv)


def godot(p):
    """Z-up tile coords (+X east, +Y north, +Z up) -> Godot (+X east, +Y up, -Z north)."""
    return (float(p[0]), float(p[2]), float(-p[1]))


def rotate(v, rot):
    """Euler XYZ rotation in radians."""
    x, y, z = v
    rx, ry, rz = rot
    if rx:
        cx, sx = cos(rx), sin(rx)
        y, z = y * cx - z * sx, y * sx + z * cx
    if ry:
        cy, sy = cos(ry), sin(ry)
        x, z = x * cy + z * sy, -x * sy + z * cy
    if rz:
        cz, sz = cos(rz), sin(rz)
        x, y = x * cz - y * sz, x * sz + y * cz
    return (x, y, z)


def basis(w, up=Z):
    w = unit(w)
    if abs(dot(w, up)) > 0.9999:
        up = Y if abs(w[1]) < 0.99 else X
    u = unit(cross(up, w))
    return u, cross(w, u)


def _clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def _lerp3(a, b, t):
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


def hex_rgb(h):
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))


def tint_hex(h, factor):
    r, g, b = hex_rgb(h)
    return "#{:02x}{:02x}{:02x}".format(
        int(_clamp(r * factor, 0, 255)),
        int(_clamp(g * factor, 0, 255)),
        int(_clamp(b * factor, 0, 255)),
    )


def mix_hex(h1, h2, t):
    r1, g1, b1 = hex_rgb(h1)
    r2, g2, b2 = hex_rgb(h2)
    return "#{:02x}{:02x}{:02x}".format(
        int(_clamp(r1 + (r2 - r1) * t, 0, 255)),
        int(_clamp(g1 + (g2 - g1) * t, 0, 255)),
        int(_clamp(b1 + (b2 - b1) * t, 0, 255)),
    )


def circle_2d(r, n=8, phase=0.0):
    return [(r * cos(phase + tau * i / n), r * sin(phase + tau * i / n)) for i in range(n)]


# ---------------------------------------------------------------------------
# Procedural 64x64 PBR tile synthesis
# ---------------------------------------------------------------------------

def _make_tile(name, spec):
    """Return (albedo_img, orm_img, height_img) each TILE x TILE with PAD bleed."""
    hex_c, metallic, rough_base, kind, _glow = spec
    base_r, base_g, base_b = hex_rgb(hex_c)
    exp = METAL_EXPOSURE if metallic >= 0.5 else DIFFUSE_EXPOSURE
    base_rgb = (base_r * exp, base_g * exp, base_b * exp)

    rng = random.Random(f"item_tile:{name}:{hex_c}:{kind}")

    def noise(k):
        return Image.frombytes("L", (k, k), rng.randbytes(k * k)).resize((TILE, TILE), Image.Resampling.BICUBIC).load()

    n_lo = noise(5)
    n_mid = noise(14)
    n_hi = noise(32)
    n_streak = Image.frombytes("L", (16, 4), rng.randbytes(64)).resize((TILE, TILE), Image.Resampling.BICUBIC).load()

    col = Image.new("RGB", (TILE, TILE))
    orm = Image.new("RGB", (TILE, TILE))
    hgt = Image.new("L", (TILE, TILE))
    cp, op, hp = col.load(), orm.load(), hgt.load()

    for y in range(TILE):
        for x in range(TILE):
            a = n_lo[x, y] / 255.0 - 0.5
            b = n_mid[x, y] / 255.0 - 0.5
            d = n_hi[x, y] / 255.0 - 0.5
            s = n_streak[x, y] / 255.0 - 0.5
            u = (x - PAD) / max(1, TILE - 2 * PAD)
            v = (y - PAD) / max(1, TILE - 2 * PAD)
            edge = min(u, 1.0 - u, v, 1.0 - v)

            shade = 1.0
            ao = 1.0
            metal = metallic
            rough = rough_base
            rel = 128.0
            r, g, bl = base_rgb

            if kind == "metal":
                brush = 0.5 * s + 0.3 * b + 0.2 * d
                shade = 0.94 + 0.14 * brush + 0.08 * a
                rough = _clamp(rough_base + 0.10 * b + 0.06 * abs(s), 0.18, 0.72)
                ao = _clamp(0.92 + 0.08 * (1.0 - abs(brush)), 0.75, 1.0)
                rel = 128.0 + 14.0 * brush
            elif kind == "iron":
                pit = 0.45 * b + 0.35 * d + 0.20 * a
                shade = 0.90 + 0.20 * pit
                rough = _clamp(rough_base + 0.14 * (-pit), 0.42, 0.90)
                ao = _clamp(0.86 + 0.18 * pit, 0.62, 1.0)
                rel = 128.0 + 22.0 * pit
            elif kind == "painted":
                wear = max(0.0, 0.16 - edge) * 1.4 if edge > -0.1 else 0.0
                shade = 0.92 + 0.14 * a + 0.08 * b - 0.10 * wear
                rough = _clamp(rough_base + 0.10 * b + 0.06 * a + 0.12 * wear, 0.32, 0.88)
                ao = _clamp(0.90 + 0.10 * a - 0.12 * wear, 0.68, 1.0)
                rel = 128.0 + 10.0 * b + 6.0 * d - 12.0 * wear
            elif kind == "rock":
                crack = max(0.0, 1.0 - abs(math.sin(u * tau * 2.5 + a * 3.0)) * 7.0) * 0.45
                shade = 0.86 + 0.24 * b + 0.16 * a - 0.35 * crack
                metal = 0.0
                rough = _clamp(rough_base + 0.08 * b + 0.06 * crack, 0.76, 0.98)
                ao = _clamp(0.92 + 0.10 * b - 0.40 * crack, 0.42, 1.0)
                rel = 128.0 + 28.0 * b + 16.0 * d - 40.0 * crack
            elif kind == "crystal":
                fac = abs(math.sin((u + v * 0.8) * tau * 2.0 + a * 2.2))
                shade = 0.90 + 0.18 * fac + 0.08 * a
                rough = _clamp(rough_base + 0.08 * (1.0 - fac), 0.12, 0.45)
                ao = _clamp(0.90 + 0.10 * fac, 0.72, 1.0)
                rel = 128.0 + 16.0 * (fac - 0.5)
            elif kind == "glass":
                sw = math.sin(u * tau * 1.5 + a * 2.0) * math.cos(v * tau * 1.5 + b * 2.0)
                shade = 0.95 + 0.10 * sw
                rough = _clamp(rough_base + 0.06 * abs(b), 0.08, 0.30)
                ao = 0.96
                rel = 128.0 + 6.0 * sw
            elif kind == "organic":
                cell = math.sin(u * tau * 3.0 + a * 3.5) * math.cos(v * tau * 3.0 + b * 3.0)
                shade = 0.88 + 0.20 * cell + 0.14 * b + 0.10 * a
                metal = 0.0
                rough = _clamp(rough_base + 0.14 * b, 0.30, 0.95)
                ao = _clamp(0.86 + 0.18 * cell, 0.58, 1.0)
                rel = 128.0 + 22.0 * cell + 14.0 * b
            elif kind == "concrete":
                speck = 0.5 * b + 0.5 * d
                shade = 0.90 + 0.16 * a + 0.14 * speck
                metal = 0.0
                rough = _clamp(rough_base + 0.08 * speck, 0.76, 0.96)
                ao = _clamp(0.88 + 0.14 * speck, 0.65, 1.0)
                rel = 128.0 + 20.0 * speck
            elif kind == "wood":
                grain = math.sin(u * tau * 6.0 + a * 2.8 + s * 2.5)
                shade = 0.84 + 0.18 * grain + 0.12 * s
                metal = 0.0
                rough = _clamp(rough_base + 0.10 * (1.0 - abs(grain)), 0.65, 0.92)
                ao = _clamp(0.88 + 0.12 * grain, 0.62, 1.0)
                rel = 128.0 + 18.0 * grain + 8.0 * d
            elif kind == "rubber":
                shade = 0.92 + 0.10 * d + 0.08 * b
                metal = 0.0
                rough = _clamp(rough_base + 0.08 * b, 0.70, 0.94)
                ao = _clamp(0.90 + 0.10 * b, 0.72, 1.0)
                rel = 128.0 + 10.0 * d
            else:  # emissive
                shade = 0.96 + 0.08 * a
                metal = 0.0
                rough = _clamp(rough_base, 0.18, 0.50)
                ao = 1.0
                rel = 128.0

            cp[x, y] = (
                int(_clamp(r * shade, 0, 255)),
                int(_clamp(g * shade, 0, 255)),
                int(_clamp(bl * shade, 0, 255)),
            )
            op[x, y] = (
                int(_clamp(ao * 255.0, 0, 255)),
                int(_clamp(rough * 255.0, 0, 255)),
                int(_clamp(metal * 255.0, 0, 255)),
            )
            hp[x, y] = int(_clamp(rel, 0, 255))

    return col, orm, hgt


def _build_atlas(mat_specs):
    """Pack up to 16 swatches into a 2x2 (128x128) or 4x4 (256x256) PBR PNG set."""
    n = len(mat_specs)
    if n == 0:
        raise ValueError("Item has no materials")
    if n > MAX_SWATCHES:
        raise ValueError(f"Item uses {n} swatches (> {MAX_SWATCHES})")
    grid = 2 if n <= 4 else 4
    size = grid * TILE
    col_atlas = Image.new("RGB", (size, size))
    orm_atlas = Image.new("RGB", (size, size))
    hgt_atlas = Image.new("L", (size, size), 128)

    for idx, (mname, spec) in enumerate(mat_specs):
        c_img, o_img, h_img = _make_tile(mname, spec)
        ox = (idx % grid) * TILE
        oy = (idx // grid) * TILE
        col_atlas.paste(c_img, (ox, oy))
        orm_atlas.paste(o_img, (ox, oy))
        hgt_atlas.paste(h_img, (ox, oy))

    # GL tangent-space normal map from heightmap (clamped inside each tile).
    h_blur = hgt_atlas.filter(ImageFilter.GaussianBlur(0.6)).load()
    nrm_atlas = Image.new("RGB", (size, size), (128, 128, 255))
    np_px = nrm_atlas.load()
    strength = 1.6
    for y in range(size):
        ty = (y // TILE) * TILE
        y0 = max(ty, y - 1)
        y1 = min(ty + TILE - 1, y + 1)
        for x in range(size):
            tx = (x // TILE) * TILE
            x0 = max(tx, x - 1)
            x1 = min(tx + TILE - 1, x + 1)
            dx = (h_blur[x0, y] - h_blur[x1, y]) / 255.0 * strength
            dy = (h_blur[x, y1] - h_blur[x, y0]) / 255.0 * strength
            ln = sqrt(dx * dx + dy * dy + 1.0)
            np_px[x, y] = (
                int(_clamp((dx / ln * 0.5 + 0.5) * 255.0, 0, 255)),
                int(_clamp((dy / ln * 0.5 + 0.5) * 255.0, 0, 255)),
                int(_clamp((1.0 / ln * 0.5 + 0.5) * 255.0, 0, 255)),
            )

    out = []
    for im in (col_atlas, orm_atlas, nrm_atlas):
        buf = BytesIO()
        im.save(buf, format="PNG", optimize=True)
        out.append(buf.getvalue())
    return grid, out


# ---------------------------------------------------------------------------
# Transform & Geometry Builder
# ---------------------------------------------------------------------------

def _triangulate(pts, normal):
    """Ear-clipping triangulation for simple planar polygons (convex fast path)."""
    n = len(pts)
    if n < 3:
        return []
    if n == 3:
        return [(0, 1, 2)]

    def side(i, j, k):
        return dot(cross(sub(pts[j], pts[i]), sub(pts[k], pts[i])), normal)

    ids = list(range(n))
    if all(side(ids[i - 2], ids[i - 1], ids[i]) >= -1e-10 for i in range(n)):
        return [(0, i - 1, i) for i in range(2, n)]
    res = []
    guard = 0
    while len(ids) > 3 and guard < n * n + 10:
        guard += 1
        found = False
        for h in range(len(ids)):
            i, j, k = ids[h - 1], ids[h], ids[(h + 1) % len(ids)]
            if side(i, j, k) <= 1e-11:
                continue
            if any(min(side(i, j, q), side(j, k, q), side(k, i, q)) >= -1e-11
                   for q in ids if q not in (i, j, k)):
                continue
            res.append((i, j, k))
            ids.pop(h)
            found = True
            break
        if not found:
            break
    if len(ids) >= 3:
        for t in range(2, len(ids)):
            res.append((ids[0], ids[t - 1], ids[t]))
    return res


class _Xf:
    """Scoped local transform delegating all primitive calls to an ItemModel."""

    def __init__(self, target, origin=O, rot=O):
        self.target = target
        self.origin = tuple(float(v) for v in origin)
        self.rot = tuple(float(v) for v in rot)

    def _p(self, p):
        return add(self.origin, rotate(p, self.rot))

    def _n(self, n):
        return unit(rotate(n, self.rot))

    def face(self, mat, pts, uv=None, normals=None, concave=False):
        t_pts = [self._p(p) for p in pts]
        t_n = [self._n(n) for n in normals] if normals is not None else None
        self.target.face(mat, t_pts, uv=uv, normals=t_n, concave=concave)

    def box(self, mat, center, size, rot=O, top_mat=None):
        return self.target.box(mat, self._p(center), size, rot=add(self.rot, rot), top_mat=top_mat)

    def bevel_box(self, mat, center, size, bevel=0.008, rot=O, top_mat=None):
        return self.target.bevel_box(mat, self._p(center), size, bevel=bevel, rot=add(self.rot, rot), top_mat=top_mat)

    def cyl(self, mat, a, b, r, n=8, r2=None, caps=True, cap_mat=None, smooth=True):
        return self.target.cyl(mat, self._p(a), self._p(b), r, n=n, r2=r2, caps=caps, cap_mat=cap_mat, smooth=smooth)

    def ring(self, mat, a, b, r_out, r_in, n=10, smooth=True):
        return self.target.ring(mat, self._p(a), self._p(b), r_out, r_in, n=n, smooth=smooth)

    def beam(self, mat, a, b, w, h, up=Z):
        return self.target.beam(mat, self._p(a), self._p(b), w, h, up=self._n(up))

    def dome(self, mat, center, rx, ry=None, rz=None, segs=10, rings=4, bottom=True, smooth=True):
        c = self._p(center)
        self.target.dome(mat, c, rx, ry=ry, rz=rz, segs=segs, rings=rings, bottom=bottom, smooth=smooth, _rot=self.rot)

    def sphere(self, mat, center, rx, ry=None, rz=None, segs=10, rings=5, smooth=True):
        self.target.sphere(mat, self._p(center), rx, ry=ry, rz=rz, segs=segs, rings=rings, smooth=smooth, _rot=self.rot)

    def prism(self, mat, pts_xy, z0, z1, cap_mat=None, concave=False):
        t_bot = [self._p((x, y, z0)) for x, y in pts_xy]
        t_top = [self._p((x, y, z1)) for x, y in pts_xy]
        tgt = self.target
        while isinstance(tgt, _Xf):
            t_bot = [tgt._p(p) for p in t_bot]
            t_top = [tgt._p(p) for p in t_top]
            tgt = tgt.target
        tgt._prism_pts(mat, t_bot, t_top, self._n(Z), cap_mat=cap_mat, concave=concave)

    def gear(self, mat, center, r_out, r_root, r_in, thick, teeth=8, rot=O):
        self.target.gear(mat, self._p(center), r_out, r_root, r_in, thick, teeth=teeth, rot=add(self.rot, rot))

    def xf(self, origin=O, rot=O):
        return _Xf(self, origin, rot)


class ItemModel:
    """Compact PBR miniature item model (Z-up authoring, glTF Y-up export)."""

    def __init__(self, name):
        self.name = name
        self._mats = {}  # name -> (hex_rgb, metallic, roughness, kind, glow)
        self._groups = defaultdict(lambda: ([], []))  # group_key -> (verts, indices)

    def mat(self, name, hex_rgb, metallic=0.0, roughness=0.58, kind="painted", glow=None):
        """Register a named PBR swatch for this item. Returns `name` for chaining."""
        self._mats[name] = (hex_rgb, float(metallic), float(roughness), kind, glow)
        return name

    def _require_mat(self, name):
        if name not in self._mats:
            raise KeyError(f"{self.name}: material '{name}' not registered via m.mat()")
        return self._mats[name]

    def xf(self, origin=O, rot=O):
        return _Xf(self, origin, rot)

    def face(self, mat, pts, uv=None, normals=None, concave=False):
        spec = self._require_mat(mat)
        if len(pts) < 3:
            return
        n_raw = cross(sub(pts[1], pts[0]), sub(pts[2], pts[0]))
        if length(n_raw) < 1e-12:
            # Try Newell for nearly-collinear leading triple
            nx = ny = nz = 0.0
            for i in range(len(pts)):
                a, b = pts[i], pts[(i + 1) % len(pts)]
                nx += (a[1] - b[1]) * (a[2] + b[2])
                ny += (a[2] - b[2]) * (a[0] + b[0])
                nz += (a[0] - b[0]) * (a[1] + b[1])
            n_raw = (nx, ny, nz)
            if length(n_raw) < 1e-12:
                return
        n_def = unit(n_raw)
        if uv is None:
            edges = [sub(pts[(i + 1) % len(pts)], pts[i]) for i in range(len(pts))]
            e_best = max(edges, key=lambda v: dot(v, v))
            if dot(e_best, e_best) < 1e-12:
                uv = [(0.5, 0.5)] * len(pts)
            else:
                u_ax = unit(e_best)
                v_ax = unit(cross(n_def, u_ax))
                us = [dot(p, u_ax) for p in pts]
                vs = [dot(p, v_ax) for p in pts]
                sp_u = max(1e-8, max(us) - min(us))
                sp_v = max(1e-8, max(vs) - min(vs))
                uv = [((u - min(us)) / sp_u, (v - min(vs)) / sp_v) for u, v in zip(us, vs)]
        tris = _triangulate(pts, normals[0] if (concave and normals) else n_def)
        # Filter degenerate triangles.
        valid_tris = []
        for i0, i1, i2 in tris:
            cr = cross(sub(pts[i1], pts[i0]), sub(pts[i2], pts[i0]))
            if dot(cr, cr) > 1e-18:
                valid_tris.append((i0, i1, i2))
        if not valid_tris:
            return
        gkey = mat if spec[4] is not None else "alloy"
        verts, idxs = self._groups[gkey]
        base = len(verts)
        for i, p in enumerate(pts):
            nm = unit(normals[i], n_def) if normals is not None else n_def
            uu = _clamp(uv[i][0], 0.0, 1.0)
            vv = _clamp(uv[i][1], 0.0, 1.0)
            verts.append((godot(p), godot(nm), (mat, uu, vv)))
        for i0, i1, i2 in valid_tris:
            idxs.extend((base + i0, base + i1, base + i2))

    def box(self, mat, center, size, rot=O, top_mat=None):
        hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
        cs = [
            (-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz),
            (-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz),
        ]
        pts = [add(center, rotate(p, rot)) for p in cs]
        faces = (
            ((4, 5, 6, 7), top_mat or mat),
            ((3, 2, 1, 0), mat),
            ((0, 1, 5, 4), mat),
            ((2, 3, 7, 6), mat),
            ((1, 2, 6, 5), mat),
            ((3, 0, 4, 7), mat),
        )
        for f, m in faces:
            self.face(m, [pts[i] for i in f], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    def bevel_box(self, mat, center, size, bevel=0.008, rot=O, top_mat=None):
        """Chamfered box with crisp top edge bevel (18 tris)."""
        hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
        b = min(bevel, hx * 0.45, hy * 0.45, hz * 0.65)
        bot = [(-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz)]
        mid = [(-hx, -hy, hz - b), (hx, -hy, hz - b), (hx, hy, hz - b), (-hx, hy, hz - b)]
        top = [(-hx + b, -hy + b, hz), (hx - b, -hy + b, hz), (hx - b, hy - b, hz), (-hx + b, hy - b, hz)]
        def t(lst):
            return [add(center, rotate(p, rot)) for p in lst]
        bot, mid, top = t(bot), t(mid), t(top)
        tm = top_mat or mat
        for i in range(4):
            j = (i + 1) % 4
            self.face(mat, [bot[i], bot[j], mid[j], mid[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
            self.face(tm, [mid[i], mid[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        self.face(tm, top, uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        self.face(mat, [bot[3], bot[2], bot[1], bot[0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    def cyl(self, mat, a, b, r, n=8, r2=None, caps=True, cap_mat=None, smooth=True):
        """Cylinder/frustum/cone from `a` to `b`."""
        r2 = r if r2 is None else r2
        axis = sub(b, a)
        h = length(axis)
        if h < 1e-9:
            return
        w = mul(axis, 1.0 / h)
        u, v = basis(w)
        slope = (r - r2) / h
        cm = cap_mat or mat
        ang = [tau * i / n for i in range(n)]
        dirs = [add(mul(u, cos(t)), mul(v, sin(t))) for t in ang]
        p_lo = [add(a, mul(d, r)) for d in dirs]
        p_hi = [add(b, mul(d, r2)) for d in dirs]
        n_side = [unit(add(d, mul(w, slope))) for d in dirs]

        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            if r2 <= 1e-6:
                ns = [n_side[i], n_side[j], unit(add(n_side[i], n_side[j]))] if smooth else None
                self.face(mat, [p_lo[i], p_lo[j], b], uv=((u0, 0), (u1, 0), (0.5 * (u0 + u1), 1)), normals=ns)
            elif r <= 1e-6:
                ns = [n_side[j], n_side[i], unit(add(n_side[i], n_side[j]))] if smooth else None
                self.face(mat, [p_hi[j], p_hi[i], a], uv=((u1, 1), (u0, 1), (0.5 * (u0 + u1), 0)), normals=ns)
            else:
                ns = [n_side[i], n_side[j], n_side[j], n_side[i]] if smooth else None
                self.face(mat, [p_lo[i], p_lo[j], p_hi[j], p_hi[i]],
                          uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=ns)
        if caps:
            if r > 1e-6:
                self.face(cm, p_lo[::-1], normals=[mul(w, -1.0)] * n)
            if r2 > 1e-6:
                self.face(cm, p_hi, normals=[w] * n)

    def ring(self, mat, a, b, r_out, r_in, n=10, smooth=True):
        """Hollow cylindrical ring/annulus from `a` to `b`."""
        axis = sub(b, a)
        h = length(axis)
        if h < 1e-9 or r_in >= r_out:
            return
        w = mul(axis, 1.0 / h)
        u, v = basis(w)
        dirs = [add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))) for i in range(n)]
        lo_o = [add(a, mul(d, r_out)) for d in dirs]
        hi_o = [add(b, mul(d, r_out)) for d in dirs]
        lo_i = [add(a, mul(d, r_in)) for d in dirs]
        hi_i = [add(b, mul(d, r_in)) for d in dirs]
        for i in range(n):
            j = (i + 1) % n
            u0, u1 = i / n, (i + 1) / n
            no = [dirs[i], dirs[j], dirs[j], dirs[i]] if smooth else None
            ni = [mul(dirs[j], -1), mul(dirs[i], -1), mul(dirs[i], -1), mul(dirs[j], -1)] if smooth else None
            self.face(mat, [lo_o[i], lo_o[j], hi_o[j], hi_o[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=no)
            self.face(mat, [lo_i[j], lo_i[i], hi_i[i], hi_i[j]], uv=((u1, 0), (u0, 0), (u0, 1), (u1, 1)), normals=ni)
            self.face(mat, [hi_o[i], hi_o[j], hi_i[j], hi_i[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=[w] * 4)
            self.face(mat, [lo_i[i], lo_i[j], lo_o[j], lo_o[i]], uv=((u0, 0), (u1, 0), (u1, 1), (u0, 1)), normals=[mul(w, -1)] * 4)

    def beam(self, mat, a, b, w, h, up=Z):
        """Rectangular bar connecting `a` to `b`."""
        axis = sub(b, a)
        ln = length(axis)
        if ln < 1e-9:
            return
        d = mul(axis, 1.0 / ln)
        u, v = basis(d, up)
        hw, hh = w * 0.5, h * 0.5
        def ring_at(p):
            return [
                add(p, add(mul(u, -hw), mul(v, -hh))),
                add(p, add(mul(u, hw), mul(v, -hh))),
                add(p, add(mul(u, hw), mul(v, hh))),
                add(p, add(mul(u, -hw), mul(v, hh))),
            ]
        r0, r1 = ring_at(a), ring_at(b)
        for i in range(4):
            j = (i + 1) % 4
            self.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        self.face(mat, r0[::-1], normals=[mul(d, -1)] * 4)
        self.face(mat, r1, normals=[d] * 4)

    def pipe(self, mat, points, r, n=7, collar_mat=None):
        """Segmented pipe along polyline."""
        for a, b in zip(points[:-1], points[1:]):
            self.cyl(mat, a, b, r, n=n, caps=True)
        for pt in points[1:-1]:
            self.sphere(collar_mat or mat, pt, r * 1.12, segs=n, rings=3)

    def _prism_pts(self, mat, bot, top, normal, cap_mat=None, concave=False):
        n = len(bot)
        if n < 3:
            return
        # Ensure CCW ordering relative to normal
        area = O
        for i in range(n):
            area = add(area, cross(sub(bot[i], bot[0]), sub(bot[(i + 1) % n], bot[0])))
        if dot(area, normal) < 0:
            bot = list(reversed(bot))
            top = list(reversed(top))
        cm = cap_mat or mat
        self.face(cm, top, normals=[normal] * n, concave=concave)
        self.face(cm, bot[::-1], normals=[mul(normal, -1)] * n, concave=concave)
        for i in range(n):
            j = (i + 1) % n
            self.face(mat, [bot[i], bot[j], top[j], top[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))

    def prism(self, mat, pts_xy, z0, z1, cap_mat=None, concave=False):
        bot = [(x, y, z0) for x, y in pts_xy]
        top = [(x, y, z1) for x, y in pts_xy]
        self._prism_pts(mat, bot, top, Z, cap_mat=cap_mat, concave=concave)

    def dome(self, mat, center, rx, ry=None, rz=None, segs=10, rings=4, bottom=True, smooth=True, _rot=O):
        ry = rx if ry is None else ry
        rz = rx if rz is None else rz
        lat_rows = []
        nrm_rows = []
        for ir in range(rings):
            phi = (pi * 0.5) * (ir / rings)
            cp, sp = cos(phi), sin(phi)
            row, nrow = [], []
            for s in range(segs):
                th = tau * s / segs
                p = (rx * cp * cos(th), ry * cp * sin(th), rz * sp)
                nm = unit((cp * cos(th) / max(1e-6, rx), cp * sin(th) / max(1e-6, ry), sp / max(1e-6, rz)))
                row.append(add(center, rotate(p, _rot)))
                nrow.append(unit(rotate(nm, _rot)))
            lat_rows.append(row)
            nrm_rows.append(nrow)
        apex = add(center, rotate((0.0, 0.0, rz), _rot))
        apex_n = unit(rotate(Z, _rot))
        for ir in range(rings - 1):
            r0, r1 = lat_rows[ir], lat_rows[ir + 1]
            n0, n1 = nrm_rows[ir], nrm_rows[ir + 1]
            for s in range(segs):
                s2 = (s + 1) % segs
                u0, u1 = s / segs, (s + 1) / segs
                v0, v1 = ir / rings, (ir + 1) / rings
                ns = [n0[s], n0[s2], n1[s2], n1[s]] if smooth else None
                self.face(mat, [r0[s], r0[s2], r1[s2], r1[s]], uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)), normals=ns)
        top_r, top_n = lat_rows[-1], nrm_rows[-1]
        for s in range(segs):
            s2 = (s + 1) % segs
            ns = [top_n[s], top_n[s2], apex_n] if smooth else None
            self.face(mat, [top_r[s], top_r[s2], apex], uv=((s / segs, 0.8), ((s + 1) / segs, 0.8), (0.5, 1.0)), normals=ns)
        if bottom:
            self.face(mat, lat_rows[0][::-1], normals=[unit(rotate((0, 0, -1), _rot))] * segs)

    def sphere(self, mat, center, rx, ry=None, rz=None, segs=10, rings=5, smooth=True, _rot=O):
        ry = rx if ry is None else ry
        rz = rx if rz is None else rz
        lat_rows, nrm_rows = [], []
        for ir in range(1, rings):
            phi = -pi * 0.5 + pi * (ir / rings)
            cp, sp = cos(phi), sin(phi)
            row, nrow = [], []
            for s in range(segs):
                th = tau * s / segs
                p = (rx * cp * cos(th), ry * cp * sin(th), rz * sp)
                nm = unit((cp * cos(th) / max(1e-6, rx), cp * sin(th) / max(1e-6, ry), sp / max(1e-6, rz)))
                row.append(add(center, rotate(p, _rot)))
                nrow.append(unit(rotate(nm, _rot)))
            lat_rows.append(row)
            nrm_rows.append(nrow)
        bot_p = add(center, rotate((0.0, 0.0, -rz), _rot))
        top_p = add(center, rotate((0.0, 0.0, rz), _rot))
        bot_n = unit(rotate((0.0, 0.0, -1.0), _rot))
        top_n = unit(rotate((0.0, 0.0, 1.0), _rot))
        for ir in range(len(lat_rows) - 1):
            r0, r1 = lat_rows[ir], lat_rows[ir + 1]
            n0, n1 = nrm_rows[ir], nrm_rows[ir + 1]
            for s in range(segs):
                s2 = (s + 1) % segs
                ns = [n0[s], n0[s2], n1[s2], n1[s]] if smooth else None
                self.face(mat, [r0[s], r0[s2], r1[s2], r1[s]],
                          uv=((s / segs, ir / rings), ((s + 1) / segs, ir / rings), ((s + 1) / segs, (ir + 1) / rings), (s / segs, (ir + 1) / rings)),
                          normals=ns)
        for s in range(segs):
            s2 = (s + 1) % segs
            self.face(mat, [lat_rows[0][s2], lat_rows[0][s], bot_p],
                      uv=((0.5, 0.1), (0.2, 0.2), (0.5, 0.0)),
                      normals=[nrm_rows[0][s2], nrm_rows[0][s], bot_n] if smooth else None)
            self.face(mat, [lat_rows[-1][s], lat_rows[-1][s2], top_p],
                      uv=((0.2, 0.8), (0.5, 0.8), (0.5, 1.0)),
                      normals=[nrm_rows[-1][s], nrm_rows[-1][s2], top_n] if smooth else None)

    def rock(self, mat, center, radii, seed=1, segs=7, rings=3, flat_bottom=True, mat_top=None):
        """Faceted irregular mineral lump/ore chunk."""
        rng = random.Random(seed)
        rx, ry, rz = radii
        p1, p2 = rng.uniform(0, tau), rng.uniform(0, tau)
        rows = []
        for ir in range(rings):
            t = (ir + 0.5) / rings
            phi = -0.45 * pi + 0.90 * pi * t
            row = []
            for s in range(segs):
                ang = tau * s / segs + rng.uniform(-0.14, 0.14)
                n = 0.78 + 0.24 * sin(2 * ang + p1) + 0.14 * cos(3 * ang - p2 + t * 2.0) + rng.uniform(-0.10, 0.10)
                cr = cos(phi) * n
                sz = sin(phi) * rng.uniform(0.86, 1.12)
                if flat_bottom and sz < -0.55:
                    sz = -0.55
                row.append(add(center, (cr * rx * cos(ang), cr * ry * sin(ang), sz * rz)))
            rows.append(row)
        p_top = add(center, (rng.uniform(-0.08, 0.08) * rx, rng.uniform(-0.08, 0.08) * ry, rz * rng.uniform(0.86, 1.06)))
        p_bot = add(center, (0.0, 0.0, (-0.58 if flat_bottom else -0.92) * rz))
        mt = mat_top or mat
        for ir in range(rings - 1):
            r0, r1 = rows[ir], rows[ir + 1]
            for s in range(segs):
                s2 = (s + 1) % segs
                self.face(mt if ir == rings - 2 else mat, [r0[s], r0[s2], r1[s2], r1[s]],
                          uv=((s / segs, ir / rings), ((s + 1) / segs, ir / rings), ((s + 1) / segs, (ir + 1) / rings), (s / segs, (ir + 1) / rings)))
        for s in range(segs):
            s2 = (s + 1) % segs
            self.face(mt, [rows[-1][s], rows[-1][s2], p_top], uv=((0.2, 0.7), (0.8, 0.7), (0.5, 0.9)))
            self.face(mat, [rows[0][s2], rows[0][s], p_bot], uv=((0.8, 0.3), (0.2, 0.3), (0.5, 0.1)))

    def gear(self, mat, center, r_out, r_root, r_in, thick, teeth=8, rot=O):
        """Toothed ring gear centred on `center`, thickness along local Z."""
        hz = thick * 0.5
        outer = []
        for i in range(teeth * 4):
            a = tau * (i - 0.5) / (teeth * 4)
            rr = r_out if (i % 4) in (1, 2) else r_root
            outer.append((rr * cos(a), rr * sin(a)))
        n = len(outer)
        inner = circle_2d(r_in, n) if r_in > 1e-5 else None
        lo_o = [add(center, rotate((x, y, -hz), rot)) for x, y in outer]
        hi_o = [add(center, rotate((x, y, hz), rot)) for x, y in outer]
        wn = unit(rotate(Z, rot))
        if inner is not None:
            lo_i = [add(center, rotate((x, y, -hz), rot)) for x, y in inner]
            hi_i = [add(center, rotate((x, y, hz), rot)) for x, y in inner]
            for i in range(n):
                j = (i + 1) % n
                self.face(mat, [lo_o[i], lo_o[j], hi_o[j], hi_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
                self.face(mat, [lo_i[j], lo_i[i], hi_i[i], hi_i[j]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
                self.face(mat, [hi_o[i], hi_o[j], hi_i[j], hi_i[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[wn] * 4)
                self.face(mat, [lo_i[i], lo_i[j], lo_o[j], lo_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)), normals=[mul(wn, -1)] * 4)
        else:
            for i in range(n):
                j = (i + 1) % n
                self.face(mat, [lo_o[i], lo_o[j], hi_o[j], hi_o[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
            self.face(mat, hi_o, normals=[wn] * n, concave=True)
            self.face(mat, lo_o[::-1], normals=[mul(wn, -1)] * n, concave=True)

    # -----------------------------------------------------------------------
    # Grounding, validation & GLB export
    # -----------------------------------------------------------------------

    def ground_and_center(self):
        pts = [pos for verts, _ in self._groups.values() for pos, _, _ in verts]
        if not pts:
            raise ValueError(f"{self.name}: empty geometry")
        lo_x = min(p[0] for p in pts)
        hi_x = max(p[0] for p in pts)
        lo_y = min(p[1] for p in pts)
        lo_z = min(p[2] for p in pts)
        hi_z = max(p[2] for p in pts)
        dx = -0.5 * (lo_x + hi_x)
        dy = -lo_y
        dz = -0.5 * (lo_z + hi_z)
        for key, (verts, idxs) in list(self._groups.items()):
            self._groups[key] = ([((p[0] + dx, p[1] + dy, p[2] + dz), n, uv) for p, n, uv in verts], idxs)

    def stats(self):
        pts = [pos for verts, _ in self._groups.values() for pos, _, _ in verts]
        tris = sum(len(idxs) // 3 for _, idxs in self._groups.values())
        used = sorted({uv[0] for verts, _ in self._groups.values() for _, _, uv in verts})
        lo = (min(p[0] for p in pts), min(p[1] for p in pts), min(p[2] for p in pts))
        hi = (max(p[0] for p in pts), max(p[1] for p in pts), max(p[2] for p in pts))
        return {
            "tris": tris,
            "swatches": len(used),
            "used": used,
            "size": (hi[0] - lo[0], hi[2] - lo[2], hi[1] - lo[1]),
            "centre": (0.5 * (lo[0] + hi[0]), 0.5 * (lo[2] + hi[2])),
            "y_min": lo[1],
            "y_max": hi[1],
            "mats": len(self._groups),
        }

    def verify(self, strict_size=True):
        st = self.stats()
        if st["tris"] <= 0:
            raise ValueError(f"{self.name}: zero triangles")
        if st["tris"] > MAX_TRIS:
            raise ValueError(f"{self.name}: {st['tris']} tris > {MAX_TRIS}")
        if st["swatches"] > MAX_SWATCHES:
            raise ValueError(f"{self.name}: {st['swatches']} swatches > {MAX_SWATCHES}")
        if abs(st["y_min"]) > 0.003:
            raise ValueError(f"{self.name}: y_min={st['y_min']:.4f} not grounded")
        if abs(st["centre"][0]) > 0.02 or abs(st["centre"][1]) > 0.02:
            raise ValueError(f"{self.name}: off-centre {st['centre']}")
        if strict_size:
            sx, sz, h = st["size"]
            if max(sx, sz) > MAX_SPAN or h > MAX_HEIGHT:
                raise ValueError(f"{self.name}: bbox {sx:.3f}x{sz:.3f}x{h:.3f} exceeds item bounds")
        return st

    def save(self, path, strict_size=True):
        self.ground_and_center()
        st = self.verify(strict_size=strict_size)
        used = st["used"]
        mat_specs = [(u, self._mats[u]) for u in used]
        swatch_idx = {u: i for i, u in enumerate(used)}
        grid, pngs = _build_atlas(mat_specs)

        data = bytearray()
        doc = {
            "asset": {"version": "2.0", "generator": "Zenith Foundry Items"},
            "scene": 0,
            "scenes": [{"nodes": [0]}],
            "nodes": [{"name": self.name, "mesh": 0}],
            "meshes": [{"name": self.name, "primitives": []}],
            "materials": [],
            "textures": [],
            "images": [],
            "accessors": [],
            "bufferViews": [],
        }

        def add_buf(raw):
            doc["bufferViews"].append({"buffer": 0, "byteOffset": len(data), "byteLength": len(raw)})
            data.extend(raw)
            data.extend(b"\0" * (-len(data) % 4))
            return len(doc["bufferViews"]) - 1

        def add_acc(values, is_index=False):
            count = len(values)
            k = len(values[0])
            fmt = "<" + str(count * k) + ("H" if is_index else "f")
            raw = struct.pack(fmt, *(x for v in values for x in v))
            acc = {
                "bufferView": add_buf(raw),
                "componentType": 5123 if is_index else 5126,
                "type": ("", "SCALAR", "VEC2", "VEC3", "VEC4")[k],
                "count": count,
            }
            if k in (1, 3):
                acc["min"] = [float(min(v[i] for v in values)) for i in range(k)]
                acc["max"] = [float(max(v[i] for v in values)) for i in range(k)]
            doc["accessors"].append(acc)
            return len(doc["accessors"]) - 1

        for i, png in enumerate(pngs):
            doc["images"].append({"bufferView": add_buf(png), "mimeType": "image/png"})
            doc["textures"].append({"source": i})

        def ensure_mat(gkey):
            for i, m in enumerate(doc["materials"]):
                if m["name"] == gkey:
                    return i
            mat_d = {
                "name": gkey,
                "pbrMetallicRoughness": {
                    "baseColorTexture": {"index": 0},
                    "baseColorFactor": [1.0, 1.0, 1.0, 1.0],
                    "metallicRoughnessTexture": {"index": 1},
                    "metallicFactor": 1.0,
                    "roughnessFactor": 1.0,
                },
                "occlusionTexture": {"index": 1},
                "normalTexture": {"index": 2},
            }
            if gkey in self._mats and self._mats[gkey][4] is not None:
                mat_d["emissiveFactor"] = [float(c) for c in self._mats[gkey][4]]
            doc["materials"].append(mat_d)
            return len(doc["materials"]) - 1

        # Emit alloy first so main body is always surface 0.
        ordered_keys = sorted(self._groups.keys(), key=lambda k: (0 if k == "alloy" else 1, k))
        for gkey in ordered_keys:
            verts, idxs = self._groups[gkey]
            if not idxs:
                continue
            xyz = [v[0] for v in verts]
            nrm = [v[1] for v in verts]
            uvs = []
            for _, _, (mname, u, v) in verts:
                si = swatch_idx[mname]
                col_i, row_i = si % grid, si // grid
                uu = (col_i * TILE + PAD + u * (TILE - 2 * PAD)) / (grid * TILE)
                vv = (row_i * TILE + PAD + (1.0 - v) * (TILE - 2 * PAD)) / (grid * TILE)
                uvs.append((uu, vv))
            attrs = {
                "POSITION": add_acc(xyz),
                "NORMAL": add_acc(nrm),
                "TEXCOORD_0": add_acc(uvs),
            }
            doc["meshes"][0]["primitives"].append({
                "attributes": attrs,
                "indices": add_acc([(i,) for i in idxs], is_index=True),
                "material": ensure_mat(gkey),
            })

        doc["buffers"] = [{"byteLength": len(data)}]
        raw_json = json.dumps(doc, separators=(",", ":"), allow_nan=False).encode("utf-8")
        raw_json += b" " * (-len(raw_json) % 4)
        out_path = Path(path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        with out_path.open("wb") as f:
            f.write(struct.pack("<4sIIII", b"glTF", 2, 28 + len(raw_json) + len(data), len(raw_json), 0x4E4F534A))
            f.write(raw_json)
            f.write(struct.pack("<II", len(data), 0x004E4942))
            f.write(data)
        return st
