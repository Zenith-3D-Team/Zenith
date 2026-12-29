#!/usr/bin/env python3
"""Contact sheets of a model pack drawn in plain Python: no Blender, no window, no graphics card.

    python tools/models/stylized/cozy_sheet.py OUT.png PACK_DIR NAME... [options]
    python tools/models/stylized/cozy_sheet.py OUT.png PACK_DIR NAME... --after OTHER_DIR

NAME is a model's file name without `.glb`, `items/<name>`, or a pattern (`transport-belt*`). With
`--after` each model is drawn twice, from PACK_DIR and from OTHER_DIR, side by side.

    --cell 260      a picture's side in pixels        --cols 6        pictures in a row
    --turn 28       degrees the camera stands east of south (0 = Factorio's own view)
    --pitch 45      degrees the camera looks down
    --tiles N       a fixed width in tiles for every picture (default: each model fills its own)
    --jobs 4        worker processes
    --title TEXT    a line above the sheet

What it draws is what the client reads: front faces only (both sides of a double-sided or cut-out
material), base colour picture times factor, COLOR_0 only beside a second UV set (tint in rgb,
occlusion in alpha), emission, glass blended last, named parts and bones at rest. Light is a warm sun
from the north-west with soft shadows, a sky fill and screen-space occlusion: close to Zenith's Cozy
look, not a copy of it. An untextured `belt_surface` gets arrows, as the client paints them.

Good for shape, colour and readability. How a model sits in the game still needs a look in the game.
"""

import argparse
import concurrent.futures
import fnmatch
import io
import json
import math
import os
import struct
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont
from scipy import ndimage

import cozy_rig

SS = 2
SUN = np.array([-0.52, 0.74, -0.18])
SUN = SUN / np.linalg.norm(SUN)
SUN_COLOR = np.array([1.00, 0.94, 0.84]) * 0.92
SKY = np.array([0.66, 0.74, 0.86]) * 0.62
GROUND_BOUNCE = np.array([0.52, 0.56, 0.42]) * 0.42
GRASS = (0.235, 0.420, 0.170)
CHUNK = 6_000_000
ARROWS = {"": "#F2A23A", "fast-": "#F0504A", "express-": "#45B8F2", "turbo-": "#8FE24A"}

_COMP = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
_WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


def to_linear(c):
    c = np.asarray(c, dtype=np.float64)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def to_srgb(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * np.power(c, 1.0 / 2.4) - 0.055)


def hex_linear(text):
    text = text.lstrip("#")
    return to_linear([int(text[i:i + 2], 16) / 255.0 for i in (0, 2, 4)])


# --- glTF --------------------------------------------------------------------

def load_glb(path):
    with open(path, "rb") as f:
        data = f.read()
    offset, doc, blob = 12, None, b""
    while offset + 8 <= len(data):
        size, kind = struct.unpack_from("<I4s", data, offset)
        body = data[offset + 8:offset + 8 + size]
        if kind == b"JSON":
            doc = json.loads(body)
        elif kind == b"BIN\x00":
            blob = body
        offset += 8 + size
    return doc, blob


def accessor(doc, blob, index):
    a = doc["accessors"][index]
    comp, n = _COMP[a["componentType"]], _WIDTH[a["type"]]
    if "bufferView" not in a:
        return np.zeros((a["count"], n))
    bv = doc["bufferViews"][a["bufferView"]]
    start = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    step = np.dtype(comp).itemsize
    stride = bv.get("byteStride") or n * step
    if stride == n * step:
        out = np.frombuffer(blob, dtype=comp, count=a["count"] * n, offset=start).reshape(-1, n)
    else:
        raw = np.frombuffer(blob, dtype=np.uint8, count=stride * (a["count"] - 1) + n * step, offset=start)
        rows = np.lib.stride_tricks.as_strided(raw, shape=(a["count"], n * step), strides=(stride, 1))
        out = rows.copy().view(comp).reshape(-1, n)
    out = out.astype(np.float64)
    if a.get("normalized"):
        out = out / float(np.iinfo(comp).max)
    return out


def node_matrix(node):
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape(4, 4).T
    m = np.eye(4)
    if "rotation" in node:
        x, y, z, w = node["rotation"]
        m[:3, :3] = [
            [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
            [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
            [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
        ]
    if "scale" in node:
        m[:3, :3] = m[:3, :3] * np.array(node["scale"])[None, :]
    if "translation" in node:
        m[:3, 3] = node["translation"]
    return m


# An inserter's file stands with its arm straight up; the game always bends it, so sheets do too.
ARM_POSE = {"Lower Arm": -0.42, "Upper Arm": -1.95}


class Model:
    """Every triangle of a .glb at rest: corners, normals, UVs, shade and a material each."""

    def __init__(self, path):
        doc, blob = load_glb(path)
        self.doc = doc
        # item_models.gd paints items with their vertex colours, second UV set or not.
        is_item = os.path.basename(os.path.dirname(path)) == "items"
        self.materials = [self._material(doc, blob, m) for m in doc.get("materials", [])]
        self.materials.append(self._material(doc, blob, {}))
        name = os.path.basename(path)[:-4]
        rig = None if is_item else cozy_rig.walking(name)
        world = {}
        arm = os.path.basename(path).endswith("inserter.glb") and not is_item

        def visit(i, parent):
            world[i] = parent @ node_matrix(doc["nodes"][i])
            if arm and doc["nodes"][i].get("name") in ARM_POSE:
                bend = np.eye(4)
                c, s = math.cos(ARM_POSE[doc["nodes"][i]["name"]]), math.sin(ARM_POSE[doc["nodes"][i]["name"]])
                bend[1:3, 1:3] = [[c, -s], [s, c]]
                world[i] = world[i] @ bend
            for c in doc["nodes"][i].get("children", []):
                visit(c, world[i])

        for root in doc["scenes"][doc.get("scene", 0)]["nodes"]:
            visit(root, np.eye(4))
        pos, nrm, uvs, shade, mats = [], [], [], [], []
        for i, m in world.items():
            node = doc["nodes"][i]
            if "mesh" not in node:
                continue
            for prim in doc["meshes"][node["mesh"]]["primitives"]:
                at = prim["attributes"]
                p = accessor(doc, blob, at["POSITION"])
                n = accessor(doc, blob, at["NORMAL"]) if "NORMAL" in at else None
                idx = (accessor(doc, blob, prim["indices"])[:, 0].astype(np.int64)
                       if "indices" in prim else np.arange(len(p)))
                if rig is not None and "TEXCOORD_0" in at:
                    of = accessor(doc, blob, at["TEXCOORD_0"])
                    p, n = cozy_rig.stand(p, n, np.round(of[:, 0]).astype(np.int64), of[:, 1], rig)
                h = np.concatenate([p, np.ones((len(p), 1))], axis=1)
                if "skin" in node and "JOINTS_0" in at:
                    skin = doc["skins"][node["skin"]]
                    joints = skin["joints"]
                    if "inverseBindMatrices" in skin:
                        ibm = accessor(doc, blob, skin["inverseBindMatrices"]).reshape(-1, 4, 4).transpose(0, 2, 1)
                    else:
                        ibm = np.tile(np.eye(4), (len(joints), 1, 1))
                    jm = np.stack([world.get(j, np.eye(4)) @ ibm[k] for k, j in enumerate(joints)])
                    ji = accessor(doc, blob, at["JOINTS_0"]).astype(np.int64)
                    w = accessor(doc, blob, at["WEIGHTS_0"])
                    w = w / np.maximum(w.sum(axis=1, keepdims=True), 1e-9)
                    vm = np.einsum("nk,nkij->nij", w, jm[np.clip(ji, 0, len(joints) - 1)])
                else:
                    vm = np.broadcast_to(m, (len(p), 4, 4))
                q = np.einsum("nij,nj->ni", vm, h)[:, :3]
                tri = q[idx].reshape(-1, 3, 3)
                if n is not None:
                    tn = np.einsum("nij,nj->ni", vm[:, :3, :3], n)[idx].reshape(-1, 3, 3)
                else:
                    face = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
                    tn = np.repeat(face[:, None, :], 3, axis=1)
                tn = tn / np.maximum(np.linalg.norm(tn, axis=2, keepdims=True), 1e-9)
                uv = accessor(doc, blob, at["TEXCOORD_0"])[:, :2] if "TEXCOORD_0" in at else np.zeros((len(p), 2))
                col = np.ones((len(p), 4))
                if "COLOR_0" in at and ("TEXCOORD_1" in at or is_item):
                    c = accessor(doc, blob, at["COLOR_0"])
                    col[:, :c.shape[1]] = c
                    if is_item and not self._own_look(doc):  # the client then leaves the materials' colours out
                        base = doc["materials"][prim["material"]].get("pbrMetallicRoughness", {}).get("baseColorFactor", [1, 1, 1, 1])
                        col[:, :3] /= np.maximum(np.array(base[:3]), 1e-3)
                if "TEXCOORD_4" in at and "TEXCOORD_5" in at:
                    base = doc["materials"][prim["material"]]
                    four = np.concatenate([accessor(doc, blob, at[t]) for t in ("TEXCOORD_4", "TEXCOORD_5")], axis=1)
                    if "baseColorTexture" not in base.get("pbrMetallicRoughness", {}):
                        paint = cozy_rig.skin_colour(name, base.get("name", ""), four[:, :3] * 4.0, col[:, :3])
                        col[:, :3] = paint / np.maximum(np.array(base["pbrMetallicRoughness"].get("baseColorFactor", [1, 1, 1, 1])[:3]), 1e-3)
                pos.append(tri)
                nrm.append(tn)
                uvs.append(uv[idx].reshape(-1, 3, 2))
                shade.append(col[idx].reshape(-1, 3, 4))
                mats.append(np.full(len(tri), prim.get("material", len(self.materials) - 1)))
        self.pos = np.concatenate(pos)
        self.nrm = np.concatenate(nrm)
        self.uv = np.concatenate(uvs)
        self.shade = np.concatenate(shade)
        self.mat = np.concatenate(mats)
        self.low = self.pos.reshape(-1, 3).min(axis=0)
        self.high = self.pos.reshape(-1, 3).max(axis=0)

    @staticmethod
    def _own_look(doc):
        """Whether the client draws an item with its file's own materials (item_models.gd own_look)."""
        return any("baseColorTexture" in m.get("pbrMetallicRoughness", {}) or any(m.get("emissiveFactor", [0])) or m.get("alphaMode") == "BLEND" for m in doc["materials"])

    @staticmethod
    def _picture(doc, blob, ref):
        if not isinstance(ref, dict):
            return None
        tex = doc["textures"][ref["index"]]
        src = tex.get("source", tex.get("extensions", {}).get("EXT_texture_webp", {}).get("source"))
        if src is None:
            return None
        bv = doc["bufferViews"][doc["images"][src]["bufferView"]]
        raw = blob[bv.get("byteOffset", 0):bv.get("byteOffset", 0) + bv["byteLength"]]
        im = np.asarray(Image.open(io.BytesIO(raw)).convert("RGBA"), dtype=np.float64) / 255.0
        im = np.concatenate([to_linear(im[..., :3]), im[..., 3:]], axis=2)
        mips = [im]
        while min(mips[-1].shape[:2]) > 1:
            a = mips[-1]
            a = a[:a.shape[0] // 2 * 2, :a.shape[1] // 2 * 2]
            mips.append((a[0::2, 0::2] + a[1::2, 0::2] + a[0::2, 1::2] + a[1::2, 1::2]) * 0.25)
        return mips

    def _material(self, doc, blob, m):
        pbr = m.get("pbrMetallicRoughness", {})
        glow = np.array(m.get("emissiveFactor", [0, 0, 0]), dtype=np.float64)
        glow = glow * m.get("extensions", {}).get("KHR_materials_emissive_strength", {}).get("emissiveStrength", 1.0)
        return {
            "name": m.get("name", ""),
            "color": np.array(pbr.get("baseColorFactor", [1, 1, 1, 1]), dtype=np.float64),
            "tex": self._picture(doc, blob, pbr.get("baseColorTexture")),
            "glow": glow,
            "glow_tex": self._picture(doc, blob, m.get("emissiveTexture")) if glow.any() else None,
            "mode": m.get("alphaMode", "OPAQUE"),
            "cut": m.get("alphaCutoff", 0.5),
            "both": m.get("doubleSided", False) or m.get("alphaMode") == "MASK",
            "rough": pbr.get("roughnessFactor", 1.0),
        }


# --- raster -------------------------------------------------------------------

def spans(tri2, width, height):
    """Candidate (triangle, x, y) for every pixel of every triangle's box, a few million at a time."""
    x0 = np.clip(np.floor(tri2[:, :, 0].min(axis=1) - 0.5), 0, width - 1).astype(np.int64)
    x1 = np.clip(np.ceil(tri2[:, :, 0].max(axis=1) - 0.5), 0, width - 1).astype(np.int64)
    y0 = np.clip(np.floor(tri2[:, :, 1].min(axis=1) - 0.5), 0, height - 1).astype(np.int64)
    y1 = np.clip(np.ceil(tri2[:, :, 1].max(axis=1) - 0.5), 0, height - 1).astype(np.int64)
    w, count = x1 - x0 + 1, (x1 - x0 + 1) * (y1 - y0 + 1)
    ends = np.cumsum(count)
    start = 0
    while start < len(tri2):
        base = ends[start - 1] if start else 0
        stop = max(start + 1, int(np.searchsorted(ends, base + CHUNK, side="right")))
        ids = np.arange(start, stop)
        t = np.repeat(ids, count[ids])
        k = np.arange(len(t)) - np.repeat(np.cumsum(count[ids]) - count[ids], count[ids])
        yield t, x0[t] + k % w[t], y0[t] + k // w[t]
        start = stop


def cover(tri2, depth, width, height, keep=None):
    """Nearest triangle per pixel: (triangle or -1, barycentrics, depth)."""
    a, b, c = tri2[:, 0], tri2[:, 1], tri2[:, 2]
    area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    ok = np.abs(area) > 1e-9
    inv = np.where(ok, 1.0 / np.where(ok, area, 1.0), 0.0)
    best = np.full(width * height, np.inf)
    who = np.full(width * height, -1, dtype=np.int64)
    bary = np.zeros((width * height, 3))
    for t, x, y in spans(tri2, width, height):
        px, py = x + 0.5, y + 0.5
        w1 = ((px - a[t, 0]) * (c[t, 1] - a[t, 1]) - (py - a[t, 1]) * (c[t, 0] - a[t, 0])) * inv[t]
        w2 = ((b[t, 0] - a[t, 0]) * (py - a[t, 1]) - (b[t, 1] - a[t, 1]) * (px - a[t, 0])) * inv[t]
        w0 = 1.0 - w1 - w2
        inside = (w0 >= -1e-6) & (w1 >= -1e-6) & (w2 >= -1e-6) & ok[t]
        t, x, y, w0, w1, w2 = t[inside], x[inside], y[inside], w0[inside], w1[inside], w2[inside]
        if keep is not None and len(t):
            good = keep(t, w0, w1, w2)
            t, x, y, w0, w1, w2 = t[good], x[good], y[good], w0[good], w1[good], w2[good]
        z = depth[t, 0] * w0 + depth[t, 1] * w1 + depth[t, 2] * w2
        pix = y * width + x
        order = np.argsort(-z, kind="stable")
        pix, z = pix[order], z[order]
        near = np.full(width * height, -1, dtype=np.int64)
        near[pix] = np.arange(len(pix))
        hit = np.nonzero(near >= 0)[0]
        j = near[hit]
        win = z[j] < best[hit]
        hit, j = hit[win], j[win]
        best[hit] = z[j]
        o = order[j]
        who[hit] = t[o]
        bary[hit] = np.stack([w0[o], w1[o], w2[o]], axis=1)
    return who, bary, best


def sample(mips, uv, level):
    out = np.zeros((len(uv), 4))
    level = np.clip(np.round(level), 0, len(mips) - 1).astype(np.int64)
    for lv in np.unique(level):
        pick = level == lv
        im = mips[lv]
        h, w = im.shape[:2]
        x, y = uv[pick, 0] * w - 0.5, uv[pick, 1] * h - 0.5
        x0, y0 = np.floor(x).astype(np.int64), np.floor(y).astype(np.int64)
        fx, fy = (x - x0)[:, None], (y - y0)[:, None]
        g = lambda yy, xx: im[yy % h, xx % w]
        out[pick] = ((g(y0, x0) * (1 - fx) + g(y0, x0 + 1) * fx) * (1 - fy)
                     + (g(y0 + 1, x0) * (1 - fx) + g(y0 + 1, x0 + 1) * fx) * fy)
    return out


def camera(turn, pitch):
    a, e = math.radians(turn), math.radians(pitch)
    toward = np.array([math.sin(a) * math.cos(e), math.sin(e), math.cos(a) * math.cos(e)])
    right = np.array([math.cos(a), 0.0, -math.sin(a)])
    return right, np.cross(toward, right), toward


def render(path, size=260, turn=28.0, pitch=45.0, tiles=None, ground=True):
    """One model as an RGB picture, `size` pixels a side."""
    model = Model(path)
    right, up, toward = camera(turn, pitch)
    pts = model.pos.reshape(-1, 3)
    u, v = pts @ right, pts @ up
    span = tiles or max(u.max() - u.min(), v.max() - v.min(), 0.05) * 1.16
    mid_u, mid_v = (u.max() + u.min()) / 2, (v.max() + v.min()) / 2
    n = size * SS
    scale = n / span
    grass_y = min(0.0, 0.0 if model.low[1] > -0.4 else model.low[1])

    def screen(p):
        return np.stack([(p @ right - mid_u) * scale + n / 2, n / 2 - (p @ up - mid_v) * scale], axis=-1)

    tri2 = screen(model.pos)
    depth = -(model.pos @ toward)
    turned = ((tri2[:, 1, 0] - tri2[:, 0, 0]) * (tri2[:, 2, 1] - tri2[:, 0, 1])
              - (tri2[:, 1, 1] - tri2[:, 0, 1]) * (tri2[:, 2, 0] - tri2[:, 0, 0]))
    both = np.array([m["both"] for m in model.materials])[model.mat]
    glass = np.array([m["mode"] == "BLEND" for m in model.materials])[model.mat]
    front = (turned < 0) | both

    # Texture level per triangle: texels over pixels.
    level = np.zeros(len(model.mat))
    uv_area = np.abs(np.cross(np.append(model.uv[:, 1] - model.uv[:, 0], np.zeros((len(level), 1)), 1),
                              np.append(model.uv[:, 2] - model.uv[:, 0], np.zeros((len(level), 1)), 1))[:, 2])
    for i, m in enumerate(model.materials):
        if m["tex"] is not None:
            pick = model.mat == i
            texels = uv_area[pick] * m["tex"][0].shape[0] * m["tex"][0].shape[1]
            level[pick] = 0.5 * np.log2(np.maximum(texels / np.maximum(np.abs(turned[pick]), 1e-6), 1.0))

    def alpha_ok(t, w0, w1, w2):
        good = np.ones(len(t), dtype=bool)
        for i in np.unique(model.mat[t]):
            m = model.materials[i]
            if m["mode"] == "MASK" and m["tex"] is not None:
                p = model.mat[t] == i
                q = t[p]
                uv = model.uv[q, 0] * w0[p, None] + model.uv[q, 1] * w1[p, None] + model.uv[q, 2] * w2[p, None]
                good[p] = sample(m["tex"], uv, level[q])[:, 3] * m["color"][3] >= m["cut"]
        return good

    masked = any(m["mode"] == "MASK" for m in model.materials)
    keep = alpha_ok if masked else None

    # Sun's view of the opaque triangles, for shadows.
    s_right, s_up = np.cross([0.0, 0.0, 1.0], SUN), None
    s_right = s_right / np.linalg.norm(s_right)
    s_up = np.cross(SUN, s_right)
    solid = np.nonzero(~glass)[0]
    su, sv = model.pos[solid] @ s_right, model.pos[solid] @ s_up
    s_n = 640
    s_lo = np.array([su.min(), sv.min()]) if len(solid) else np.zeros(2)
    s_span = max(float(np.ptp(su)), float(np.ptp(sv)), 0.1) * 1.02 if len(solid) else 1.0
    stri = np.stack([(su - s_lo[0]) / s_span * s_n, (sv - s_lo[1]) / s_span * s_n], axis=-1)
    _, _, sun_depth = cover(stri, -(model.pos[solid] @ SUN), s_n, s_n,
                            (lambda t, a, b, c: alpha_ok(solid[t], a, b, c)) if masked else None)
    sun_depth = sun_depth.reshape(s_n, s_n)
    texel = s_span / s_n

    def lit(p, nrm):
        q = p + nrm * texel * 2.0
        x = (q @ s_right - s_lo[0]) / s_span * s_n
        y = (q @ s_up - s_lo[1]) / s_span * s_n
        z = -(q @ SUN) - texel * 1.5
        got = np.zeros(len(p))
        soft = 2.2
        for dx, dy in ((0, 0), (1, 0), (-1, 0), (0, 1), (0, -1), (.7, .7), (-.7, .7), (.7, -.7), (-.7, -.7)):
            xi, yi = np.floor(x + dx * soft).astype(int), np.floor(y + dy * soft).astype(int)
            inside = (xi >= 0) & (xi < s_n) & (yi >= 0) & (yi < s_n)
            near = np.where(inside, sun_depth[np.clip(yi, 0, s_n - 1), np.clip(xi, 0, s_n - 1)], np.inf)
            got += z <= near
        return got / 9.0

    def surface(tri_ids, w):
        """Colour, glow, alpha, normal and place of the covered pixels."""
        p = np.einsum("nk,nkj->nj", w, model.pos[tri_ids])
        nn = np.einsum("nk,nkj->nj", w, model.nrm[tri_ids])
        nn = nn / np.maximum(np.linalg.norm(nn, axis=1, keepdims=True), 1e-9)
        nn = np.where((nn @ toward < 0)[:, None] & both[tri_ids][:, None], -nn, nn)
        uv = np.einsum("nk,nkj->nj", w, model.uv[tri_ids])
        sh = np.einsum("nk,nkj->nj", w, model.shade[tri_ids])
        col, glow, alpha = np.zeros((len(p), 3)), np.zeros((len(p), 3)), np.ones(len(p))
        for i in np.unique(model.mat[tri_ids]):
            m = model.materials[i]
            pick = model.mat[tri_ids] == i
            c = np.broadcast_to(m["color"][:3], (int(pick.sum()), 3)).copy()
            al = np.full(len(c), m["color"][3])
            if m["tex"] is not None:
                t4 = sample(m["tex"], uv[pick], level[tri_ids[pick]])
                c, al = c * t4[:, :3], al * t4[:, 3]
            elif "belt_surface" in m["name"]:
                c = belt_paint(os.path.basename(path), c, p[pick], nn[pick])
            g = np.broadcast_to(m["glow"], c.shape).copy()
            if m["glow_tex"] is not None:
                g = g * sample(m["glow_tex"], uv[pick], level[tri_ids[pick]])[:, :3]
            col[pick], glow[pick], alpha[pick] = c, g, al
        return col * sh[:, :3], glow, alpha, nn, p, sh[:, 3]

    def shade(col, nn, p, occ):
        sun = np.clip(nn @ SUN, 0.0, 1.0)
        sun = np.where(sun > 0, sun * lit(p, nn), 0.0)
        sky = 0.5 + 0.5 * nn[:, 1]
        amb = SKY[None, :] * sky[:, None] + GROUND_BOUNCE[None, :] * (1 - sky[:, None])
        return col * (amb * occ[:, None] + SUN_COLOR[None, :] * sun[:, None] * (0.55 + 0.45 * occ[:, None]))

    picture = np.zeros((n * n, 3))
    zbuf = np.full(n * n, np.inf)

    # The ground: grass with the model's shadow and faint tile lines.
    yy, xx = np.mgrid[0:n, 0:n]
    pu = (xx.ravel() + 0.5 - n / 2) / scale + mid_u
    pv = (n / 2 - yy.ravel() - 0.5) / scale + mid_v
    if ground:
        # The point on the plane y = grass_y under each pixel.
        base = pu[:, None] * right[None, :] + pv[:, None] * up[None, :]
        k = (grass_y - base[:, 1]) / toward[1]
        gp = base + k[:, None] * toward[None, :]
        line = np.minimum(np.abs(gp[:, 0] + 0.5 - np.round(gp[:, 0] + 0.5)), np.abs(gp[:, 2] + 0.5 - np.round(gp[:, 2] + 0.5)))
        tone = np.where(line * scale < 0.8, 0.90, 1.0)
        col = np.array(GRASS)[None, :] * tone[:, None]
        zbuf = -(gp @ toward)
        picture = shade(col, np.broadcast_to([0.0, 1.0, 0.0], gp.shape), gp, np.ones(len(gp)))

    ids = np.nonzero(front & ~glass)[0]
    who, w, z = cover(tri2[ids], depth[ids], n, n,
                      (lambda t, a, b, c: alpha_ok(ids[t], a, b, c)) if masked else None)
    hit = np.nonzero((who >= 0) & (z < zbuf))[0]
    glow_img = np.zeros((n * n, 3))
    zbuf[hit] = z[hit]
    # Screen-space occlusion from the depth picture.
    zz = zbuf.reshape(n, n)
    occ = np.zeros((n, n))
    rng = np.random.default_rng(5)
    reach = max(min(0.16 * scale, n * 0.09), 3.0)
    taps = 18
    for i in range(taps):
        ang = (i + rng.random() * 0.6) * 2.399963
        r = reach * math.sqrt((i + 0.7) / taps)
        dx, dy = int(round(math.cos(ang) * r)), int(round(math.sin(ang) * r))
        other = np.roll(zz, (dy, dx), axis=(0, 1))
        # A flat floor tilts away from the camera: compare against that slope.
        flat = zz + dy / scale / math.tan(math.radians(max(pitch, 5.0))) * 0.0
        d = flat - other - 0.02
        occ += np.clip(d / 0.10, 0.0, 1.0) * np.clip(1.0 - (d - 0.45) / 0.5, 0.0, 1.0)
    occ = 1.0 - np.clip(ndimage.uniform_filter(occ / taps, 5) * 1.25, 0.0, 0.62)
    if ground:
        picture = picture * (0.35 + 0.65 * occ.ravel()[:, None])
    if len(hit):
        col, glow, _a, nn, p, own = surface(ids[who[hit]], w[hit])
        picture[hit] = shade(col, nn, p, own * occ.ravel()[hit])
        glow_img[hit] = glow
    # Glass, nearest layer only.
    gl = np.nonzero(front & glass)[0]
    if len(gl):
        who, w, z = cover(tri2[gl], depth[gl], n, n)
        hit = np.nonzero((who >= 0) & (z < zbuf))[0]
        if len(hit):
            col, glow, al, nn, p, own = surface(gl[who[hit]], w[hit])
            shine = np.clip(nn @ ((SUN + toward) / np.linalg.norm(SUN + toward)), 0, 1) ** 40 * 0.35
            c = shade(col, nn, p, own) + shine[:, None]
            picture[hit] = picture[hit] * (1 - al[:, None]) + c * al[:, None]
            glow_img[hit] += glow * al[:, None]
    out = (picture + glow_img * 0.9).reshape(n, n, 3)
    halo = np.stack([ndimage.gaussian_filter(glow_img.reshape(n, n, 3)[..., k], n * 0.012) for k in range(3)], axis=2)
    out = to_srgb(out + halo * 0.25)
    out = out.reshape(size, SS, size, SS, 3).mean(axis=(1, 3))
    return Image.fromarray(np.clip(out * 255 + 0.5, 0, 255).astype(np.uint8))


def belt_paint(name, col, p, nn):
    """The arrows and slats the client paints on a belt surface that has no picture."""
    tier = next((t for t in ("fast-", "express-", "turbo-") if name.startswith(t)), "")
    top = nn[:, 1] > 0.7
    if "curve" in name:
        sx = 1.0 if "left" in name else -1.0
        dx, dz = p[:, 0] * sx + 0.5, p[:, 2] + 0.5
        across, along = np.hypot(dx, dz) - 0.5, -np.arctan2(dz, dx) / (math.pi / 2)
    elif name.startswith(("transport", "fast-transport", "express-transport", "turbo-transport")) and (
            "-start" in name or "-end" in name):
        across, along = p[:, 2], p[:, 0]
    else:
        across, along = p[:, 0], -p[:, 2]
        if "splitter" in name and "lane" not in name:
            across = across - np.where(across > 0, 0.5, -0.5)
    slat = np.abs(((along * 8) % 1.0) - 0.5) > 0.44
    col = np.where((slat & top)[:, None], col * 0.78, col)
    v = (along + np.abs(across) * 0.55) * 2.0
    arrow = top & (((v % 1.0) > 0.50) & ((v % 1.0) < 0.72)) & (np.abs(across) < 0.17)
    return np.where(arrow[:, None], hex_linear(ARROWS[tier])[None, :], col)


# --- sheets -------------------------------------------------------------------

def font(px):
    for name in ("segoeui.ttf", "arial.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, px)
        except OSError:
            continue
    return ImageFont.load_default()


def expand(folder, names):
    out = []
    for name in names:
        sub = "items" if name.startswith("items/") else ""
        have = sorted(f[:-4] for f in os.listdir(os.path.join(folder, sub)) if f.endswith(".glb"))
        pat = name[6:] if sub else name
        got = [f"{sub}/{h}" if sub else h for h in have if h == pat] or [
            f"{sub}/{h}" if sub else h for h in have if fnmatch.fnmatchcase(h, pat)]
        out.extend(g for g in got if g not in out)
    return out


def _job(job):
    path, kw = job
    if not os.path.isfile(path):
        return Image.new("RGB", (kw["size"], kw["size"]), (90, 90, 90))
    try:
        return render(path, **kw)
    except Exception as e:  # noqa: BLE001 - a broken model must not stop the sheet
        im = Image.new("RGB", (kw["size"], kw["size"]), (120, 40, 40))
        ImageDraw.Draw(im).text((6, 6), f"{type(e).__name__}: {e}"[:60], font=font(12), fill="white")
        return im


def triangles(path):
    if not os.path.isfile(path):
        return 0
    doc, _ = load_glb(path)
    use = [nd["mesh"] for nd in doc["nodes"] if "mesh" in nd]
    return sum(doc["accessors"][p["indices"]]["count"] // 3 if "indices" in p
               else doc["accessors"][p["attributes"]["POSITION"]]["count"] // 3
               for i in use for p in doc["meshes"][i]["primitives"])


def sheet(folder, names, out, after=None, cell=260, cols=6, title="", jobs=4, **view):
    kw = {"size": cell, **view}
    sides = [folder] + ([after] if after else [])
    work = [(os.path.join(d, *name.split("/")) + ".glb", kw) for name in names for d in sides]
    if jobs > 1 and len(work) > 3:
        with concurrent.futures.ProcessPoolExecutor(max_workers=jobs) as pool:
            pics = list(pool.map(_job, work, chunksize=2))
    else:
        pics = [_job(w) for w in work]
    gap, cap, head = 8, 22, 40 if title else 8
    step = cell * len(sides) + (2 if after else 0) + gap
    rows = math.ceil(len(names) / cols)
    im = Image.new("RGB", (min(cols, len(names)) * step + gap, head + rows * (cell + cap + gap)), (34, 32, 36))
    d = ImageDraw.Draw(im)
    if title:
        d.text((gap, 8), title, font=font(20), fill=(244, 236, 222))
    for i, name in enumerate(names):
        x, y = gap + (i % cols) * step, head + (i // cols) * (cell + cap + gap)
        for k in range(len(sides)):
            im.paste(pics[i * len(sides) + k], (x + k * (cell + 2), y))
        tris = [triangles(work[i * len(sides) + k][0]) for k in range(len(sides))]
        d.text((x + 2, y + cell + 2), f"{name}  {' > '.join(f'{t:,}' for t in tris)}", font=font(13), fill=(214, 206, 192))
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    im.save(out, quality=90)
    return im.size


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("out")
    ap.add_argument("folder")
    ap.add_argument("names", nargs="+")
    ap.add_argument("--after")
    ap.add_argument("--cell", type=int, default=260)
    ap.add_argument("--cols", type=int, default=6)
    ap.add_argument("--turn", type=float, default=28.0)
    ap.add_argument("--pitch", type=float, default=45.0)
    ap.add_argument("--tiles", type=float)
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--title", default="")
    a = ap.parse_args()
    names = expand(a.after or a.folder, a.names)
    if not names:
        sys.exit("no such model")
    size = sheet(a.folder, names, a.out, after=a.after, cell=a.cell, cols=a.cols, title=a.title, jobs=a.jobs,
                 turn=a.turn, pitch=a.pitch, tiles=a.tiles)
    print(f"{a.out}: {len(names)} models, {size[0]} x {size[1]}")


if __name__ == "__main__":
    main()
