#!/usr/bin/env python3
"""Deterministic pure-Python geometry parity generator for Placeholders models.

Generates and aligns the Placeholders pack (.glb) files without Blender:
- All 16 pipe shapes + `pipe.glb` + 2 windowed straight pipes (0.90 diameter, +0.05 Y lift)
- All 4 `pipe-to-ground*.glb` directions (0.90 above-ground tube, minY = 0.0)
- `electric-mining-drill-wet.glb` (3x3 world-aligned 3-port fluid manifold)
- 10 `stone-wall-gate-*.glb` connectors (1x1 footprint, 2.00 height, gate socket + emissive lamp)
- 15 numbered scattered ore rock variants (`iron-ore-1..3` .. `uranium-ore-1..3`, 64-180 tris)
- `gate.glb` height scaled cleanly from 1.27 to 2.00 tiles while preserving `anim_gate_door`
"""

import argparse
import json
import math
import os
import random
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PLACEHOLDERS_DIR = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")
GENERATOR = "Zenith tools/models/zenith_parity.py"

sys.path.insert(0, HERE)
import bake  # noqa: E402

PIPE_Y = 0.50
PIPE_R = 0.34
FLANGE_R = 0.45
WIN_OUTER_R = 0.36
WIN_INNER_R = 0.325
WIN_GLASS_R = 0.34
WALL_HEIGHT = 2.00


def _srgb_to_linear(c):
    """Convert a single sRGB channel [0, 1] to linear light."""
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _hex_rgba(hex_color, alpha=1.0):
    """Convert a #RRGGBB hex string into linear RGBA floats."""
    h = hex_color.lstrip("#")
    return [_srgb_to_linear(int(h[i:i + 2], 16) / 255.0) for i in (0, 2, 4)] + [float(alpha)]


def _normalize(v):
    """Return unit-length copy of vector or array of vectors."""
    arr = np.asarray(v, dtype=np.float64)
    if arr.ndim == 1:
        n = float(np.linalg.norm(arr))
        return arr / n if n > 1e-12 else np.array([0.0, 1.0, 0.0], dtype=np.float64)
    n = np.linalg.norm(arr, axis=-1, keepdims=True)
    return arr / np.maximum(n, 1e-12)


def _rot_y_vec(v, deg):
    """Rotate 3D vector(s) around +Y by `deg` degrees."""
    rad = math.radians(deg)
    c, s = math.cos(rad), math.sin(rad)
    x, y, z = v[0], v[1], v[2]
    return np.array([c * x + s * z, y, -s * x + c * z], dtype=np.float64)


def _mat_def(name, hex_color, roughness=0.5, metallic=0.0, alpha=1.0, emissive=None, double_sided=False):
    """Create a glTF PBR material dictionary."""
    mat = {
        "name": name,
        "doubleSided": bool(double_sided),
        "pbrMetallicRoughness": {
            "baseColorFactor": _hex_rgba(hex_color, alpha),
            "metallicFactor": float(metallic),
            "roughnessFactor": float(roughness),
        },
    }
    if alpha < 0.999:
        mat["alphaMode"] = "BLEND"
    if emissive is not None:
        mat["emissiveFactor"] = [float(x) for x in emissive]
    return mat


PIPE_MATS = {
    "steel": _mat_def("steel", "#898b8d", roughness=0.45, metallic=0.85),
    "rust_brown": _mat_def("rust_brown", "#694a33", roughness=0.85, metallic=0.40),
    "steel_light": _mat_def("steel_light", "#b4b5b2", roughness=0.40, metallic=0.85),
    "steel_dark": _mat_def("steel_dark", "#494b4e", roughness=0.55, metallic=0.80),
}

WINDOW_MATS = {
    **PIPE_MATS,
    "Glass": _mat_def("Glass", "#a6d8eb", roughness=0.12, metallic=0.05, alpha=0.58, double_sided=False),
}

WALL_MATS = {
    "concrete_wall": _mat_def("concrete_wall", "#5c544a", roughness=0.92, metallic=0.0),
    "concrete_wall_top": _mat_def("concrete_wall_top", "#c2b69f", roughness=0.88, metallic=0.0),
    "concrete_dark": _mat_def("concrete_dark", "#3e3933", roughness=0.95, metallic=0.0),
    "gate_socket": _mat_def("gate_socket", "#34373c", roughness=0.48, metallic=0.78),
    "lamp_gate": _mat_def("lamp_gate", "#ffb040", roughness=0.30, metallic=0.0, emissive=[1.0, 0.56, 0.12]),
}

WET_DRILL_MATS = {
    "steel": _mat_def("steel", "#7d8287", roughness=0.45, metallic=0.82),
    "rust_brown": _mat_def("rust_brown", "#6e4b32", roughness=0.82, metallic=0.40),
    "steel_light": _mat_def("steel_light", "#b8bab8", roughness=0.38, metallic=0.85),
    "steel_dark": _mat_def("steel_dark", "#3b3e42", roughness=0.55, metallic=0.78),
    "blue_steel": _mat_def("blue_steel", "#3f6d8c", roughness=0.48, metallic=0.65),
    "hazard": _mat_def("hazard", "#d99b26", roughness=0.55, metallic=0.15),
}

ORE_DEFS = {
    "iron-ore": ("Iron_Ore", "#8fb0bf", 0.36, 0.30, (1.0, 0.9, 1.0)),
    "copper-ore": ("Copper_Ore", "#eb8244", 0.34, 0.25, (1.0, 0.95, 0.88)),
    "coal": ("Coal_Ore", "#2f2e2a", 0.40, 0.05, (0.95, 0.95, 0.92)),
    "stone": ("Stone_Ore", "#ccb37d", 0.82, 0.00, (1.0, 0.96, 0.88)),
    "uranium-ore": ("Uranium_Ore", "#59db38", 0.30, 0.05, (0.90, 1.0, 0.82)),
}


class BinBuilder:
    """Packs numpy attribute arrays into glTF bufferViews and accessors."""

    def __init__(self):
        self.buf = bytearray()
        self.views = []
        self.accessors = []

    def add_view(self, data, target=None):
        pad = (-len(self.buf)) % 4
        if pad:
            self.buf.extend(b"\x00" * pad)
        offset = len(self.buf)
        self.buf.extend(data)
        bv = {"buffer": 0, "byteOffset": offset, "byteLength": len(data)}
        if target is not None:
            bv["target"] = target
        idx = len(self.views)
        self.views.append(bv)
        return idx

    def add_accessor(self, arr, acc_type, target=34962, with_minmax=False):
        raw = np.ascontiguousarray(arr)
        bv_idx = self.add_view(raw.tobytes(), target=target)
        comp_map = {
            np.dtype(np.float32): 5126,
            np.dtype(np.uint16): 5123,
            np.dtype(np.uint32): 5125,
        }
        acc = {
            "bufferView": bv_idx,
            "componentType": comp_map[raw.dtype],
            "count": int(len(raw)),
            "type": acc_type,
        }
        if with_minmax and len(raw) > 0:
            acc["min"] = [float(x) for x in np.min(raw, axis=0)]
            acc["max"] = [float(x) for x in np.max(raw, axis=0)]
        idx = len(self.accessors)
        self.accessors.append(acc)
        return idx


def read_glb(path):
    """Read a glTF 2.0 binary file and return (doc_dict, bin_bytes)."""
    with open(path, "rb") as f:
        data = f.read()
    magic, version, _ = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF" or version != 2:
        raise ValueError(f"{path}: not a glTF 2 binary")
    offset, doc, bin_chunk = 12, None, b""
    while offset + 8 <= len(data):
        size, kind = struct.unpack_from("<I4s", data, offset)
        body = data[offset + 8:offset + 8 + size]
        if kind == b"JSON" and doc is None:
            doc = json.loads(body.decode("utf-8"))
        elif kind == b"BIN\x00":
            bin_chunk = body
        offset += 8 + size
    if doc is None:
        raise ValueError(f"{path}: missing JSON chunk")
    return doc, bin_chunk


def write_glb(path, doc, bin_chunk):
    """Atomically write a glTF 2.0 binary file."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    json_bytes = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    json_bytes += b" " * (-len(json_bytes) % 4)
    bin_bytes = bytes(bin_chunk) + b"\x00" * (-len(bin_chunk) % 4)
    total = 12 + 8 + len(json_bytes) + 8 + len(bin_bytes)
    tmp = path + ".tmp"
    with open(tmp, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, total))
        f.write(struct.pack("<II", len(json_bytes), 0x4E4F534A))
        f.write(json_bytes)
        f.write(struct.pack("<II", len(bin_bytes), 0x004E4942))
        f.write(bin_bytes)
    os.replace(tmp, path)


class MeshBuilder:
    """Pure-Python triangle accumulator with deterministic GLB export."""

    def __init__(self, name, materials):
        self.name = name
        self.materials = materials
        self._tris = {}  # mat -> list of (p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, c0, c1, c2)

    def add_tri(self, mat, p0, p1, p2, n0=None, n1=None, n2=None, uvs=None, colors=None):
        """Append one triangle, enforcing CCW front-face winding relative to its normals."""
        a = np.asarray(p0, dtype=np.float64)
        b = np.asarray(p1, dtype=np.float64)
        c = np.asarray(p2, dtype=np.float64)
        fn = np.cross(b - a, c - a)
        fn_len = float(np.linalg.norm(fn))
        if fn_len < 1e-12:
            return
        fn_u = fn / fn_len
        if n0 is None:
            na = nb = nc = fn_u
        else:
            na, nb, nc = _normalize(n0), _normalize(n1), _normalize(n2)
            if float(np.dot(fn_u, na + nb + nc)) < 0.0:
                b, c = c, b
                nb, nc = nc, nb
        if uvs is None:
            uv0 = (a[0] + a[2], a[1])
            uv1 = (b[0] + b[2], b[1])
            uv2 = (c[0] + c[2], c[1])
        else:
            uv0, uv1, uv2 = uvs
        if colors is None:
            c0 = c1 = c2 = (1.0, 1.0, 1.0)
        else:
            c0, c1, c2 = colors
        self._tris.setdefault(mat, []).append((a, b, c, na, nb, nc, uv0, uv1, uv2, c0, c1, c2))

    def add_quad(self, mat, p0, p1, p2, p3, n0=None, n1=None, n2=None, n3=None, uvs=None, colors=None):
        """Append a quad split cleanly into two triangles."""
        if uvs is None:
            uv_a = uv_b = None
        else:
            uv_a = (uvs[0], uvs[1], uvs[2])
            uv_b = (uvs[0], uvs[2], uvs[3])
        if colors is None:
            col_a = col_b = None
        else:
            col_a = (colors[0], colors[1], colors[2])
            col_b = (colors[0], colors[2], colors[3])
        self.add_tri(mat, p0, p1, p2, n0, n1, n2, uv_a, col_a)
        self.add_tri(mat, p0, p2, p3, n0, n2, n3, uv_b, col_b)

    def add_box(self, mat, x0, y0, z0, x1, y1, z1, rot_y=0.0):
        """Add an axis-aligned box [x0, x1] x [y0, y1] x [z0, z1], optionally rotated around Y."""
        x0, x1 = min(x0, x1), max(x0, x1)
        y0, y1 = min(y0, y1), max(y0, y1)
        z0, z1 = min(z0, z1), max(z0, z1)
        corners = [
            np.array([x0, y0, z0]), np.array([x1, y0, z0]), np.array([x1, y1, z0]), np.array([x0, y1, z0]),
            np.array([x0, y0, z1]), np.array([x1, y0, z1]), np.array([x1, y1, z1]), np.array([x0, y1, z1]),
        ]
        if rot_y:
            corners = [_rot_y_vec(p, rot_y) for p in corners]
        faces = (
            (0, 3, 2, 1, (0, 0, -1)), (4, 5, 6, 7, (0, 0, 1)),
            (0, 1, 5, 4, (0, -1, 0)), (3, 7, 6, 2, (0, 1, 0)),
            (0, 4, 7, 3, (-1, 0, 0)), (1, 2, 6, 5, (1, 0, 0)),
        )
        for i0, i1, i2, i3, n in faces:
            nr = _rot_y_vec(n, rot_y) if rot_y else np.array(n, dtype=np.float64)
            self.add_quad(mat, corners[i0], corners[i1], corners[i2], corners[i3], nr, nr, nr, nr)

    def add_cylinder(self, mat, center, axis, radius, length, segs=16, cap_a=True, cap_b=True,
                     radius_b=None, rot_y=0.0):
        """Add a smooth-sided cylinder along `axis` ('x', 'y', or 'z') with optional end caps."""
        rb = radius if radius_b is None else radius_b
        c = np.asarray(center, dtype=np.float64)
        ax = {"x": (1, 0, 0), "y": (0, 1, 0), "z": (0, 0, 1)}[axis]
        u = {"x": (0, 1, 0), "y": (1, 0, 0), "z": (1, 0, 0)}[axis]
        v = np.cross(ax, u)
        ax, u, v = np.array(ax, dtype=np.float64), np.array(u, dtype=np.float64), np.array(v, dtype=np.float64)
        p_a = c - ax * (0.5 * length)
        p_b = c + ax * (0.5 * length)
        ring_a, ring_b, norms = [], [], []
        for k in range(segs):
            ang = 2.0 * math.pi * k / segs
            rad_dir = math.cos(ang) * u + math.sin(ang) * v
            pa = p_a + radius * rad_dir
            pb = p_b + rb * rad_dir
            n = _normalize(rad_dir)
            if rot_y:
                pa, pb, n = _rot_y_vec(pa, rot_y), _rot_y_vec(pb, rot_y), _rot_y_vec(n, rot_y)
            ring_a.append(pa)
            ring_b.append(pb)
            norms.append(n)
        ca = _rot_y_vec(p_a, rot_y) if rot_y else p_a
        cb = _rot_y_vec(p_b, rot_y) if rot_y else p_b
        na = _rot_y_vec(-ax, rot_y) if rot_y else -ax
        nb = _rot_y_vec(ax, rot_y) if rot_y else ax
        for k in range(segs):
            kn = (k + 1) % segs
            self.add_quad(mat, ring_a[k], ring_b[k], ring_b[kn], ring_a[kn],
                          norms[k], norms[k], norms[kn], norms[kn])
            if cap_a:
                self.add_tri(mat, ca, ring_a[kn], ring_a[k], na, na, na)
            if cap_b:
                self.add_tri(mat, cb, ring_b[k], ring_b[kn], nb, nb, nb)

    def add_arc(self, mat, center, out_0, out_1, bend_r, pipe_r, steps=8, segs=16):
        """Add a 90-degree smooth torus arc: c(th) = center + bend_r*(out_0*cos(th) + out_1*sin(th))."""
        c0 = np.asarray(center, dtype=np.float64)
        u0 = _normalize(out_0)
        u1 = _normalize(out_1)
        side = _normalize(np.cross(u0, u1))
        rows = []
        for i in range(steps + 1):
            th = (math.pi * 0.5) * i / steps
            out = u0 * math.cos(th) + u1 * math.sin(th)
            c = c0 + out * bend_r
            pts, nrms = [], []
            for k in range(segs):
                phi = 2.0 * math.pi * k / segs
                n = _normalize(math.cos(phi) * out + math.sin(phi) * side)
                pts.append(c + pipe_r * n)
                nrms.append(n)
            rows.append((pts, nrms))
        for (pA, nA), (pB, nB) in zip(rows, rows[1:]):
            for k in range(segs):
                kn = (k + 1) % segs
                self.add_quad(mat, pA[k], pA[kn], pB[kn], pB[k], nA[k], nA[kn], nB[kn], nB[k])

    def rotate_y(self, deg):
        """Rotate all accumulated triangles in-place around +Y."""
        if not deg:
            return
        for mat, tri_list in self._tris.items():
            rotated = []
            for p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, c0, c1, c2 in tri_list:
                rotated.append((
                    _rot_y_vec(p0, deg), _rot_y_vec(p1, deg), _rot_y_vec(p2, deg),
                    _rot_y_vec(n0, deg), _rot_y_vec(n1, deg), _rot_y_vec(n2, deg),
                    uv0, uv1, uv2, c0, c1, c2,
                ))
            self._tris[mat] = rotated

    def export_glb(self, path, with_bake=False):
        """Export geometry to a GLB file, optionally running Factorio AO/edge bake."""
        mat_names = sorted(k for k, v in self._tris.items() if v)
        all_tris, all_nrms = [], []
        spans = []
        for mat_name in mat_names:
            tlist = self._tris[mat_name]
            t0 = len(all_tris)
            for p0, p1, p2, n0, n1, n2, *_ in tlist:
                all_tris.append((p0, p1, p2))
                all_nrms.append((n0, n1, n2))
            spans.append((mat_name, t0, len(tlist)))

        if with_bake and all_tris:
            tris_np = np.asarray(all_tris, dtype=np.float64)
            nrms_np = np.asarray(all_nrms, dtype=np.float64)
            ao, edge, part, vis = bake.bake(tris_np, nrms_np, up=1, views=bake.factorio_views(up=1))
        else:
            ao = edge = part = vis = None

        bb = BinBuilder()
        prims = []
        out_mats = [self.materials[m] for m in mat_names]

        for m_idx, (mat_name, t0, count) in enumerate(spans):
            tlist = self._tris[mat_name]
            rows = []
            for ti, (p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, c0, c1, c2) in enumerate(tlist):
                g_i = t0 + ti
                for ci, (p, n, uv, c) in enumerate(((p0, n0, uv0, c0), (p1, n1, uv1, c1), (p2, n2, uv2, c2))):
                    a_val = float(ao[g_i, ci]) if ao is not None else 1.0
                    e_val = float(edge[g_i, ci]) if edge is not None else 0.0
                    p_val = float(part[g_i]) if part is not None else 0.0
                    v_vals = vis[g_i, ci] if vis is not None else (1.0, 1.0, 1.0, 1.0)
                    rows.append([
                        p[0], p[1], p[2],
                        n[0], n[1], n[2],
                        uv[0], uv[1],
                        c[0], c[1], c[2], a_val,
                        e_val, p_val,
                        v_vals[0], v_vals[1], v_vals[2], v_vals[3],
                    ])
            arr = np.asarray(rows, dtype=np.float32)
            unique, inv = np.unique(arr, axis=0, return_inverse=True)
            inv = inv.reshape(-1)
            attrs = {
                "POSITION": bb.add_accessor(unique[:, 0:3], "VEC3", with_minmax=True),
                "NORMAL": bb.add_accessor(unique[:, 3:6], "VEC3"),
                "TEXCOORD_0": bb.add_accessor(unique[:, 6:8], "VEC2"),
                "COLOR_0": bb.add_accessor(unique[:, 8:12], "VEC4"),
            }
            if with_bake:
                attrs["TEXCOORD_1"] = bb.add_accessor(unique[:, 12:14], "VEC2")
                attrs["TEXCOORD_2"] = bb.add_accessor(unique[:, 14:16], "VEC2")
                attrs["TEXCOORD_3"] = bb.add_accessor(unique[:, 16:18], "VEC2")
            idx_arr = inv.astype(np.uint16 if len(unique) < 65535 else np.uint32)
            prims.append({
                "attributes": attrs,
                "indices": bb.add_accessor(idx_arr, "SCALAR", target=34963),
                "material": m_idx,
                "mode": 4,
            })

        doc = {
            "asset": {"version": "2.0", "generator": GENERATOR},
            "scene": 0,
            "scenes": [{"name": "Scene", "nodes": [0]}],
            "nodes": [{"name": self.name, "mesh": 0}],
            "meshes": [{"name": self.name, "primitives": prims}],
            "materials": out_mats,
            "buffers": [{"byteLength": len(bb.buf)}],
            "bufferViews": bb.views,
            "accessors": bb.accessors,
        }
        write_glb(path, doc, bb.buf)


# ---------------------------------------------------------------------------
# 1. Pipes (16 shapes + pipe.glb + 2 window pipes + 4 pipe-to-ground)
# ---------------------------------------------------------------------------

_DIR_VEC = {
    "N": np.array([0.0, 0.0, -1.0]),
    "E": np.array([1.0, 0.0, 0.0]),
    "S": np.array([0.0, 0.0, 1.0]),
    "W": np.array([-1.0, 0.0, 0.0]),
}

PIPE_SHAPES = {
    "straight-vertical-single": "",
    "straight-vertical": "NS",
    "straight-horizontal": "EW",
    "corner-up-right": "NE",
    "corner-up-left": "NW",
    "corner-down-right": "SE",
    "corner-down-left": "SW",
    "t-up": "NEW",
    "t-down": "SEW",
    "t-left": "NSW",
    "t-right": "NES",
    "cross": "NESW",
    "ending-up": "N",
    "ending-down": "S",
    "ending-left": "W",
    "ending-right": "E",
}


def _add_flange(mb, center, axis, radius=FLANGE_R, depth=0.08, bolts=8):
    """Add a bolted pipe flange (outer diameter 2 * radius = 0.90) with 8 hex bolts."""
    mb.add_cylinder("rust_brown", center, axis, radius, depth, segs=16)
    cx, cy, cz = center
    for i in range(bolts):
        a = 2.0 * math.pi * (i + 0.5) / bolts
        r_b = radius - 0.045
        if axis == "z":
            at = (cx + r_b * math.cos(a), cy + r_b * math.sin(a), cz)
        elif axis == "x":
            at = (cx, cy + r_b * math.cos(a), cz + r_b * math.sin(a))
        else:
            at = (cx + r_b * math.cos(a), cy, cz + r_b * math.sin(a))
        mb.add_cylinder("steel_light", at, axis, 0.020, depth + 0.016, segs=6)


def _add_end_cap(mb, center, axis, sign, radius=FLANGE_R):
    """Add a stepped blind flange closing an open pipe end."""
    cx, cy, cz = center
    d_vec = np.array([1, 0, 0] if axis == "x" else ([0, 1, 0] if axis == "y" else [0, 0, 1]), dtype=np.float64) * sign
    mb.add_cylinder("rust_brown", (cx, cy, cz), axis, radius, 0.07, segs=16)
    for k, (r, d) in enumerate(((0.32, 0.05), (0.22, 0.045), (0.12, 0.035))):
        pos = np.array([cx, cy, cz], dtype=np.float64) + d_vec * (0.045 + 0.038 * k)
        mb.add_cylinder("steel", pos, axis, r, d, segs=16)


def _add_pipe_arm(mb, d, start=0.0, end=0.42):
    """Add a straight pipe arm from `start` to `end` plus flush edge flange at `end`..0.50."""
    dv = _DIR_VEC[d]
    axis = "x" if d in ("E", "W") else "z"
    mid = 0.5 * (start + end)
    mb.add_cylinder("steel", (dv[0] * mid, PIPE_Y, dv[2] * mid), axis, PIPE_R, end - start, segs=16,
                    cap_a=False, cap_b=False)
    _add_flange(mb, (dv[0] * 0.46, PIPE_Y, dv[2] * 0.46), axis)


def _build_pipe_shape(name, conns):
    """Build one of the 16 pipe kit models aligned to 0.90 diameter and +0.05 Y lift."""
    mb = MeshBuilder(name, PIPE_MATS)
    if not conns:
        # Standalone stub along Z with flanges and stepped caps on both ends.
        mb.add_cylinder("steel", (0.0, PIPE_Y, 0.0), "z", PIPE_R, 0.68, segs=16, cap_a=False, cap_b=False)
        mb.add_cylinder("steel_dark", (0.0, PIPE_Y, 0.0), "z", PIPE_R + 0.03, 0.10, segs=16)
        _add_end_cap(mb, (0.0, PIPE_Y, -0.34), "z", -1.0)
        _add_end_cap(mb, (0.0, PIPE_Y, 0.34), "z", 1.0)
        return mb

    is_corner = len(conns) == 2 and sorted(conns) not in (["N", "S"], ["E", "W"])
    if is_corner:
        d1, d2 = conns[0], conns[1]
        v1, v2 = _DIR_VEC[d1], _DIR_VEC[d2]
        center = np.array([(v1[0] + v2[0]) * 0.42, PIPE_Y, (v1[2] + v2[2]) * 0.42])
        mb.add_arc("steel", center, -v2, -v1, 0.42, PIPE_R, steps=8, segs=16)
        for d in conns:
            dv = _DIR_VEC[d]
            axis = "x" if d in ("E", "W") else "z"
            _add_flange(mb, (dv[0] * 0.46, PIPE_Y, dv[2] * 0.46), axis)
        return mb

    if conns in ("NS", "EW"):
        # Build as two halves so `pipe-ending-down` matches the southern half identically for pipe_covers.
        d_a, d_b = conns[0], conns[1]
        _add_pipe_arm(mb, d_a, 0.0, 0.42)
        _add_pipe_arm(mb, d_b, 0.0, 0.42)
        axis = "x" if conns == "EW" else "z"
        mb.add_cylinder("steel_dark", (0.0, PIPE_Y, 0.0), axis, PIPE_R + 0.03, 0.08, segs=16)
        return mb

    if len(conns) == 1:
        d = conns[0]
        dv = _DIR_VEC[d]
        axis = "x" if d in ("E", "W") else "z"
        cap_sign = -(dv[0] + dv[2])
        _add_pipe_arm(mb, d, 0.0, 0.42)
        mb.add_cylinder("steel", (-dv[0] * 0.14, PIPE_Y, -dv[2] * 0.14), axis, PIPE_R, 0.28, segs=16,
                        cap_a=False, cap_b=False)
        _add_end_cap(mb, (-dv[0] * 0.28, PIPE_Y, -dv[2] * 0.28), axis, cap_sign)
        return mb

    # T-junctions and Cross: central vertical hub + arms.
    mb.add_cylinder("steel_dark", (0.0, PIPE_Y, 0.0), "y", PIPE_R + 0.035, PIPE_R * 2.1, segs=16)
    mb.add_cylinder("rust_brown", (0.0, PIPE_Y + PIPE_R + 0.02, 0.0), "y", PIPE_R + 0.05, 0.06, segs=16)
    for d in conns:
        _add_pipe_arm(mb, d, 0.0, 0.42)
    return mb


def _add_window_barrel(mb, horiz, half_win=0.28, arc_deg=62.0, segs=24):
    """Build a hollow pipe barrel with inward-facing inner wall and curved Glass pane."""
    half_rad = math.radians(arc_deg)
    # 1. Solid outer & inner sleeves at both ends: 0.28 <= |along| <= 0.42.
    for sgn in (-1.0, 1.0):
        a0, a1 = (0.28, 0.42) if sgn > 0 else (-0.42, -0.28)
        for k in range(segs):
            th0 = 2.0 * math.pi * k / segs
            th1 = 2.0 * math.pi * (k + 1) / segs
            c0, s0 = math.cos(th0), math.sin(th0)
            c1, s1 = math.cos(th1), math.sin(th1)

            def pt(along, r, c_v, s_v):
                x_c, y_c = r * s_v, PIPE_Y + r * c_v
                return (along, y_c, x_c) if horiz else (x_c, y_c, along)

            def nrm(c_v, s_v, inward=False):
                sign = -1.0 if inward else 1.0
                return (0.0, sign * c_v, sign * s_v) if horiz else (sign * s_v, sign * c_v, 0.0)

            # Outer cylinder
            mb.add_quad("steel", pt(a0, WIN_OUTER_R, c0, s0), pt(a1, WIN_OUTER_R, c0, s0),
                        pt(a1, WIN_OUTER_R, c1, s1), pt(a0, WIN_OUTER_R, c1, s1),
                        nrm(c0, s0), nrm(c0, s0), nrm(c1, s1), nrm(c1, s1))
            # Inner cylinder (inward-facing normals)
            mb.add_quad("steel_dark", pt(a0, WIN_INNER_R, c0, s0), pt(a0, WIN_INNER_R, c1, s1),
                        pt(a1, WIN_INNER_R, c1, s1), pt(a1, WIN_INNER_R, c0, s0),
                        nrm(c0, s0, True), nrm(c1, s1, True), nrm(c1, s1, True), nrm(c0, s0, True))
        # Bezel ring at window edge +-0.30
        b_pos = (sgn * 0.30, PIPE_Y, 0.0) if horiz else (0.0, PIPE_Y, sgn * 0.30)
        mb.add_cylinder("steel_light", b_pos, "x" if horiz else "z", WIN_OUTER_R + 0.03, 0.04, segs=20,
                        cap_a=False, cap_b=False)

    # 2. Central lower trough (theta from +arc_deg around bottom to 2*pi - arc_deg).
    t_segs = 18
    t_angles = [half_rad + (2.0 * math.pi - 2.0 * half_rad) * k / t_segs for k in range(t_segs + 1)]
    for th0, th1 in zip(t_angles, t_angles[1:]):
        c0, s0 = math.cos(th0), math.sin(th0)
        c1, s1 = math.cos(th1), math.sin(th1)

        def pt(along, r, c_v, s_v):
            x_c, y_c = r * s_v, PIPE_Y + r * c_v
            return (along, y_c, x_c) if horiz else (x_c, y_c, along)

        def nrm(c_v, s_v, inward=False):
            sign = -1.0 if inward else 1.0
            return (0.0, sign * c_v, sign * s_v) if horiz else (sign * s_v, sign * c_v, 0.0)

        mb.add_quad("steel", pt(-half_win, WIN_OUTER_R, c0, s0), pt(half_win, WIN_OUTER_R, c0, s0),
                    pt(half_win, WIN_OUTER_R, c1, s1), pt(-half_win, WIN_OUTER_R, c1, s1),
                    nrm(c0, s0), nrm(c0, s0), nrm(c1, s1), nrm(c1, s1))
        mb.add_quad("steel_dark", pt(-half_win, WIN_INNER_R, c0, s0), pt(-half_win, WIN_INNER_R, c1, s1),
                    pt(half_win, WIN_INNER_R, c1, s1), pt(half_win, WIN_INNER_R, c0, s0),
                    nrm(c0, s0, True), nrm(c1, s1, True), nrm(c1, s1, True), nrm(c0, s0, True))

    # Window side lips at +-arc_deg connecting outer to inner wall.
    for th in (-half_rad, half_rad):
        c_v, s_v = math.cos(th), math.sin(th)
        p_o0 = (-half_win, PIPE_Y + WIN_OUTER_R * c_v, WIN_OUTER_R * s_v) if horiz else (WIN_OUTER_R * s_v, PIPE_Y + WIN_OUTER_R * c_v, -half_win)
        p_o1 = (half_win, PIPE_Y + WIN_OUTER_R * c_v, WIN_OUTER_R * s_v) if horiz else (WIN_OUTER_R * s_v, PIPE_Y + WIN_OUTER_R * c_v, half_win)
        p_i0 = (-half_win, PIPE_Y + WIN_INNER_R * c_v, WIN_INNER_R * s_v) if horiz else (WIN_INNER_R * s_v, PIPE_Y + WIN_INNER_R * c_v, -half_win)
        p_i1 = (half_win, PIPE_Y + WIN_INNER_R * c_v, WIN_INNER_R * s_v) if horiz else (WIN_INNER_R * s_v, PIPE_Y + WIN_INNER_R * c_v, half_win)
        n_lip = (0.0, -s_v, c_v) if horiz else (c_v, -s_v, 0.0)
        if th < 0:
            n_lip = tuple(-x for x in n_lip)
        mb.add_quad("steel_dark", p_o0, p_o1, p_i1, p_i0, n_lip, n_lip, n_lip, n_lip)

    # 3. Curved Glass window pane across [-half_rad, +half_rad] at WIN_GLASS_R.
    g_segs = 10
    g_angles = [-half_rad + (2.0 * half_rad) * k / g_segs for k in range(g_segs + 1)]
    for th0, th1 in zip(g_angles, g_angles[1:]):
        c0, s0 = math.cos(th0), math.sin(th0)
        c1, s1 = math.cos(th1), math.sin(th1)
        p0 = (-half_win, PIPE_Y + WIN_GLASS_R * c0, WIN_GLASS_R * s0) if horiz else (WIN_GLASS_R * s0, PIPE_Y + WIN_GLASS_R * c0, -half_win)
        p1 = (half_win, PIPE_Y + WIN_GLASS_R * c0, WIN_GLASS_R * s0) if horiz else (WIN_GLASS_R * s0, PIPE_Y + WIN_GLASS_R * c0, half_win)
        p2 = (half_win, PIPE_Y + WIN_GLASS_R * c1, WIN_GLASS_R * s1) if horiz else (WIN_GLASS_R * s1, PIPE_Y + WIN_GLASS_R * c1, half_win)
        p3 = (-half_win, PIPE_Y + WIN_GLASS_R * c1, WIN_GLASS_R * s1) if horiz else (WIN_GLASS_R * s1, PIPE_Y + WIN_GLASS_R * c1, -half_win)
        n0 = (0.0, c0, s0) if horiz else (s0, c0, 0.0)
        n1 = (0.0, c1, s1) if horiz else (s1, c1, 0.0)
        mb.add_quad("Glass", p0, p1, p2, p3, n0, n0, n1, n1)

    # End caps/lip arcs at +-half_win closing the barrel thickness under the window.
    for aw, sign in ((-half_win, 1.0), (half_win, -1.0)):
        n_end = (sign, 0.0, 0.0) if horiz else (0.0, 0.0, sign)
        for th0, th1 in zip(g_angles, g_angles[1:]):
            c0, s0 = math.cos(th0), math.sin(th0)
            c1, s1 = math.cos(th1), math.sin(th1)
            po0 = (aw, PIPE_Y + WIN_OUTER_R * c0, WIN_OUTER_R * s0) if horiz else (WIN_OUTER_R * s0, PIPE_Y + WIN_OUTER_R * c0, aw)
            po1 = (aw, PIPE_Y + WIN_OUTER_R * c1, WIN_OUTER_R * s1) if horiz else (WIN_OUTER_R * s1, PIPE_Y + WIN_OUTER_R * c1, aw)
            pi0 = (aw, PIPE_Y + WIN_INNER_R * c0, WIN_INNER_R * s0) if horiz else (WIN_INNER_R * s0, PIPE_Y + WIN_INNER_R * c0, aw)
            pi1 = (aw, PIPE_Y + WIN_INNER_R * c1, WIN_INNER_R * s1) if horiz else (WIN_INNER_R * s1, PIPE_Y + WIN_INNER_R * c1, aw)
            mb.add_quad("steel_dark", po0, po1, pi1, pi0, n_end, n_end, n_end, n_end)


def build_window_pipes():
    """Generate both windowed straight pipe GLBs."""
    written = []
    for axis_name, horiz in (("vertical", False), ("horizontal", True)):
        name = f"pipe-straight-{axis_name}-window"
        mb = MeshBuilder(name, WINDOW_MATS)
        axis = "x" if horiz else "z"
        _add_flange(mb, (-0.46, PIPE_Y, 0.0) if horiz else (0.0, PIPE_Y, -0.46), axis)
        _add_flange(mb, (0.46, PIPE_Y, 0.0) if horiz else (0.0, PIPE_Y, 0.46), axis)
        _add_window_barrel(mb, horiz=horiz)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=True)
        written.append(out)
    return written


def build_pipes():
    """Generate pipe.glb, all 16 pipe-*.glb shapes, and 4 pipe-to-ground*.glb models."""
    written = []
    for shape, conns in PIPE_SHAPES.items():
        name = f"pipe-{shape}"
        mb = _build_pipe_shape(name, conns)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=True)
        written.append(out)
        if shape == "straight-vertical":
            mb_main = _build_pipe_shape("pipe", conns)
            out_main = os.path.join(PLACEHOLDERS_DIR, "pipe.glb")
            mb_main.export_glb(out_main, with_bake=True)
            written.append(out_main)

    written.extend(build_window_pipes())

    # 4 pipe-to-ground directions: 0.90 diameter flange/tube at y=0.50, grounded collar at y=0.0.
    for sfx, rot_deg in (("", 0.0), ("-east", -90.0), ("-south", 180.0), ("-west", 90.0)):
        name = f"pipe-to-ground{sfx}"
        mb = MeshBuilder(name, PIPE_MATS)
        _add_flange(mb, (0.0, PIPE_Y, -0.46), "z")
        mb.add_cylinder("steel", (0.0, PIPE_Y, -0.38), "z", PIPE_R, 0.08, segs=16, cap_a=False, cap_b=False)
        mb.add_arc("steel", (0.0, 0.14, -0.34), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0), 0.36, PIPE_R, steps=8, segs=16)
        mb.add_cylinder("steel", (0.0, 0.11, 0.02), "y", PIPE_R, 0.08, segs=16, cap_a=False, cap_b=False)
        mb.add_cylinder("rust_brown", (0.0, 0.05, 0.02), "y", 0.43, 0.06, segs=20)
        mb.add_cylinder("steel_dark", (0.0, 0.015, 0.02), "y", 0.445, 0.03, segs=20)
        for i in range(12):
            a = 2.0 * math.pi * (i + 0.5) / 12
            mb.add_cylinder("steel_light", (0.39 * math.cos(a), 0.085, 0.02 + 0.39 * math.sin(a)), "y", 0.018, 0.02, segs=6)
        mb.rotate_y(rot_deg)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=True)
        written.append(out)
    return written


# ---------------------------------------------------------------------------
# 2. Electric Mining Drill Wet (3x3 fluid manifold)
# ---------------------------------------------------------------------------

def build_wet_drill():
    """Generate electric-mining-drill-wet.glb aligned to 3x3 drill fluid ports."""
    mb = MeshBuilder("electric-mining-drill-wet", WET_DRILL_MATS)
    # 3 world-aligned fluid ports: West (-1.50, 0.50, 0.0), East (+1.50, 0.50, 0.0), South (0.0, 0.50, +1.50).
    _add_flange(mb, (-1.46, PIPE_Y, 0.0), "x")
    _add_flange(mb, (1.46, PIPE_Y, 0.0), "x")
    _add_flange(mb, (0.0, PIPE_Y, 1.46), "z")

    # Side inlet stubs from ±1.42 to ±1.22, plus elbows turning south along x = ±0.96.
    for sx in (-1.0, 1.0):
        mb.add_cylinder("steel", (sx * 1.32, PIPE_Y, 0.0), "x", PIPE_R * 0.88, 0.20, segs=14, cap_a=False, cap_b=False)
        mb.add_arc("steel", (sx * 1.22, PIPE_Y, 0.26), (0.0, 0.0, -1.0), (-sx, 0.0, 0.0),
                   0.26, PIPE_R * 0.88, steps=6, segs=14)
        # Straight leg along z = 0.26 .. 0.96
        leg_x = sx * 0.96
        mb.add_cylinder("blue_steel", (leg_x, PIPE_Y, 0.61), "z", PIPE_R * 0.88, 0.70, segs=14, cap_a=False, cap_b=False)
        # Corner elbow into south header at z = 1.22
        mb.add_arc("steel", (sx * 0.70, PIPE_Y, 0.96), (sx, 0.0, 0.0), (0.0, 0.0, 1.0),
                   0.26, PIPE_R * 0.88, steps=6, segs=14)
        # Support saddle down to y = 0.0
        mb.add_box("steel_dark", sx * 1.36 - 0.08, 0.0, -0.14, sx * 1.36 + 0.08, 0.22, 0.14)
        # Forward frame clamps reaching z = -1.25 so XZ center stays well within tolerance.
        mb.add_cylinder("steel_dark", (sx * 1.30, 0.30, -0.60), "z", 0.09, 1.30, segs=10)
        mb.add_box("hazard", sx * 1.30 - 0.11, 0.0, -1.25, sx * 1.30 + 0.11, 0.36, -1.05)

    # Rear cross manifold along z = 1.22 from x = -0.70 to +0.70 + south T-port to z = 1.42.
    mb.add_cylinder("blue_steel", (0.0, PIPE_Y, 1.22), "x", PIPE_R * 0.88, 1.40, segs=14, cap_a=False, cap_b=False)
    mb.add_cylinder("steel_dark", (0.0, PIPE_Y, 1.22), "y", PIPE_R * 0.98, 0.72, segs=14)
    mb.add_cylinder("steel", (0.0, PIPE_Y, 1.32), "z", PIPE_R * 0.88, 0.22, segs=14, cap_a=False, cap_b=False)
    mb.add_box("steel_dark", -0.22, 0.0, 1.12, 0.22, 0.18, 1.36)

    # Top injector manifold risers feeding toward drill center.
    for sx in (-1.0, 1.0):
        mb.add_cylinder("rust_brown", (sx * 0.96, 0.74, 0.56), "y", 0.11, 0.40, segs=10)
        mb.add_cylinder("steel_light", (sx * 0.72, 0.88, 0.56), "x", 0.09, 0.48, segs=10)

    out = os.path.join(PLACEHOLDERS_DIR, "electric-mining-drill-wet.glb")
    mb.export_glb(out, with_bake=False)
    return [out]


# ---------------------------------------------------------------------------
# 3. 10 Stone-Wall Gate Connectors (1x1, height 2.00, gate socket + lamp)
# ---------------------------------------------------------------------------

def _add_wall_core(mb, x0, z0, x1, z1):
    """Add a 2.00-tile tall masonry wall block with stepped base and beveled cap."""
    mb.add_box("concrete_dark", x0 - 0.02, 0.00, z0 - 0.02, x1 + 0.02, 0.28, z1 + 0.02)
    mb.add_box("concrete_wall", x0, 0.28, z0, x1, 1.72, z1)
    mb.add_box("concrete_wall_top", x0 - 0.015, 1.72, z0 - 0.015, x1 + 0.015, 1.94, z1 + 0.015)
    mb.add_box("concrete_wall_top", x0 + 0.03, 1.94, z0 + 0.03, x1 - 0.03, WALL_HEIGHT, z1 - 0.03)


def _add_gate_socket(mb, d):
    """Add a gate socket collar and emissive status lamp on face `d` ('n', 'e', 's', 'w')."""
    rot = {"n": 0.0, "e": -90.0, "s": 180.0, "w": 90.0}[d]
    # Built on north (-Z) edge, then rotated cleanly.
    mb.add_box("gate_socket", -0.38, 0.00, -0.50, 0.38, 1.88, -0.34, rot_y=rot)
    mb.add_box("concrete_dark", -0.42, 0.00, -0.46, 0.42, 0.24, -0.30, rot_y=rot)
    mb.add_box("gate_socket", -0.20, 1.88, -0.48, 0.20, 1.96, -0.32, rot_y=rot)
    # Emissive status light perched flush up to WALL_HEIGHT (2.00)
    mb.add_box("lamp_gate", -0.10, 1.94, -0.45, 0.10, WALL_HEIGHT, -0.35, rot_y=rot)


def build_wall_gates():
    """Generate the 10 stone-wall-gate-*.glb connector models."""
    written = []
    # 1. Straight walls abutting one gate: stone-wall-gate-{n,e,s,w}
    for d, rot in (("n", 0.0), ("e", -90.0), ("s", 180.0), ("w", 90.0)):
        name = f"stone-wall-gate-{d}"
        mb = MeshBuilder(name, WALL_MATS)
        # Wall body runs from center to opposite edge (+0.50 in canonical North-gate orientation)
        _add_wall_core(mb, -0.44, -0.36, 0.44, 0.50)
        _add_gate_socket(mb, "n")
        mb.rotate_y(rot)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=False)
        written.append(out)

    # 2. Lone wall abutting one gate: stone-wall-gate-single-{n,e,s,w}
    for d, rot in (("n", 0.0), ("e", -90.0), ("s", 180.0), ("w", 90.0)):
        name = f"stone-wall-gate-single-{d}"
        mb = MeshBuilder(name, WALL_MATS)
        _add_wall_core(mb, -0.44, -0.36, 0.44, 0.44)
        _add_gate_socket(mb, "n")
        mb.rotate_y(rot)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=False)
        written.append(out)

    # 3. Wall between two opposite gates: stone-wall-gate-ns and stone-wall-gate-ew
    for d_pair, sockets in (("ns", ("n", "s")), ("ew", ("e", "w"))):
        name = f"stone-wall-gate-{d_pair}"
        mb = MeshBuilder(name, WALL_MATS)
        if d_pair == "ns":
            _add_wall_core(mb, -0.44, -0.36, 0.44, 0.36)
        else:
            _add_wall_core(mb, -0.36, -0.44, 0.36, 0.44)
        for s_dir in sockets:
            _add_gate_socket(mb, s_dir)
        out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
        mb.export_glb(out, with_bake=False)
        written.append(out)

    return written


# ---------------------------------------------------------------------------
# 4. 15 Scattered Ore Rock Variants (64-180 tris, centred XZ, minY=0, *_Ore)
# ---------------------------------------------------------------------------

def _icosphere_unit(subdiv=1):
    """Return vertices (V, 3) and triangles (F, 3) of a subdivided icosphere."""
    phi = (1.0 + math.sqrt(5.0)) * 0.5
    verts = [
        (-1, phi, 0), (1, phi, 0), (-1, -phi, 0), (1, -phi, 0),
        (0, -1, phi), (0, 1, phi), (0, -1, -phi), (0, 1, -phi),
        (phi, 0, -1), (phi, 0, 1), (-phi, 0, -1), (-phi, 0, 1),
    ]
    verts = [_normalize(v) for v in verts]
    faces = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]
    for _ in range(subdiv):
        mid_cache = {}
        new_faces = []

        def midpoint(i0, i1):
            key = (min(i0, i1), max(i0, i1))
            if key not in mid_cache:
                mid_cache[key] = len(verts)
                verts.append(_normalize((verts[i0] + verts[i1]) * 0.5))
            return mid_cache[key]

        for a, b, c in faces:
            ab = midpoint(a, b)
            bc = midpoint(b, c)
            ca = midpoint(c, a)
            new_faces.extend([(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)])
        faces = new_faces
    return np.asarray(verts, dtype=np.float64), faces


def _build_ore_rock(ore_kind, variant_idx):
    """Build one faceted low-poly ore rock variant (80 tris, centred XZ, minY=0)."""
    mat_name, hex_c, rough, metal, tint_hi = ORE_DEFS[ore_kind]
    name = f"{ore_kind}-{variant_idx}"
    mats = {mat_name: _mat_def(mat_name, hex_c, roughness=rough, metallic=metal)}
    mb = MeshBuilder(name, mats)

    seed = sum((ord(ch) * (i + 1) for i, ch in enumerate(name))) * 131 + variant_idx * 977
    rng = random.Random(seed)
    verts, faces = _icosphere_unit(subdiv=1)  # 80 triangles

    # Perturb vertices into an angular faceted nugget, flatten underside, and center XZ.
    sx = rng.uniform(0.16, 0.21)
    sz = rng.uniform(0.14, 0.19)
    sy = rng.uniform(0.13, 0.19) if ore_kind == "uranium-ore" else rng.uniform(0.09, 0.14)
    yaw = rng.uniform(0.0, 360.0)
    planes = [(_normalize([rng.uniform(-1, 1), rng.uniform(0.3, 1.0), rng.uniform(-1, 1)]), rng.uniform(0.65, 0.90))
              for _ in range(4)]

    displaced = []
    for v in verts:
        r_jit = rng.uniform(0.78, 1.18)
        p = np.array([v[0] * sx * r_jit, v[1] * sy * r_jit, v[2] * sz * r_jit], dtype=np.float64)
        for pn, p_lim in planes:
            proj = float(np.dot(p, pn))
            max_p = p_lim * max(sx, sy, sz)
            if proj > max_p:
                p = p - pn * (proj - max_p) * 0.75
        p = _rot_y_vec(p, yaw)
        if p[1] < -0.02 * sy:
            p[1] = 0.0
        else:
            p[1] += 0.02 * sy
        displaced.append(p)
    arr = np.asarray(displaced, dtype=np.float64)
    # Center XZ exactly on (0, 0) and rest cleanly on y = 0.
    arr[:, 0] -= 0.5 * (arr[:, 0].min() + arr[:, 0].max())
    arr[:, 2] -= 0.5 * (arr[:, 2].min() + arr[:, 2].max())
    arr[:, 1] -= arr[:, 1].min()
    max_y = max(float(arr[:, 1].max()), 1e-4)

    for i0, i1, i2 in faces:
        p0, p1, p2 = arr[i0], arr[i1], arr[i2]
        fn = _normalize(np.cross(p1 - p0, p2 - p0))
        cols = []
        for p in (p0, p1, p2):
            h_f = min(1.0, max(0.0, float(p[1]) / max_y))
            shade = 0.55 + 0.45 * (0.5 * h_f + 0.5 * max(0.0, float(fn[1])))
            cols.append((tint_hi[0] * shade, tint_hi[1] * shade, tint_hi[2] * shade))
        mb.add_tri(mat_name, p0, p1, p2, fn, fn, fn, colors=tuple(cols))

    out = os.path.join(PLACEHOLDERS_DIR, f"{name}.glb")
    mb.export_glb(out, with_bake=False)
    return out


def build_ore_variants():
    """Generate all 15 numbered scattered ore rock variants."""
    written = []
    for ore_kind in ORE_DEFS:
        for idx in (1, 2, 3):
            written.append(_build_ore_rock(ore_kind, idx))
    return written


# ---------------------------------------------------------------------------
# 5. Gate Height Alignment (1.27 -> 2.00 tiles, preserving anim_gate_door)
# ---------------------------------------------------------------------------

def update_gate(target_height=WALL_HEIGHT):
    """Scale placeholders/gate.glb cleanly in Y to `target_height` while preserving nodes/textures."""
    path = os.path.join(PLACEHOLDERS_DIR, "gate.glb")
    doc, bin_chunk = read_glb(path)
    buf = bytearray(bin_chunk)

    cur_max_y = -math.inf
    cur_min_y = math.inf
    pos_accessors = set()
    nrm_accessors = set()
    for mesh in doc.get("meshes", []):
        for prim in mesh.get("primitives", []):
            attrs = prim.get("attributes", {})
            if "POSITION" in attrs:
                pos_accessors.add(attrs["POSITION"])
            if "NORMAL" in attrs:
                nrm_accessors.add(attrs["NORMAL"])

    for acc_idx in pos_accessors:
        acc = doc["accessors"][acc_idx]
        bv = doc["bufferViews"][acc["bufferView"]]
        off = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
        arr = np.frombuffer(buf, dtype=np.float32, count=acc["count"] * 3, offset=off).reshape(-1, 3)
        cur_min_y = min(cur_min_y, float(arr[:, 1].min()))
        cur_max_y = max(cur_max_y, float(arr[:, 1].max()))

    span_y = cur_max_y - cur_min_y
    if span_y <= 1e-6:
        raise ValueError("gate.glb has degenerate Y height")
    scale_y = float(target_height) / span_y
    if abs(scale_y - 1.0) <= 1e-4 and abs(cur_min_y) <= 1e-4:
        return [path]

    for acc_idx in pos_accessors:
        acc = doc["accessors"][acc_idx]
        bv = doc["bufferViews"][acc["bufferView"]]
        off = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
        arr = np.frombuffer(buf, dtype=np.float32, count=acc["count"] * 3, offset=off).reshape(-1, 3).copy()
        arr[:, 1] = (arr[:, 1] - cur_min_y) * scale_y
        buf[off:off + arr.nbytes] = arr.tobytes()
        acc["min"] = [float(x) for x in arr.min(axis=0)]
        acc["max"] = [float(x) for x in arr.max(axis=0)]

    for acc_idx in nrm_accessors:
        acc = doc["accessors"][acc_idx]
        bv = doc["bufferViews"][acc["bufferView"]]
        off = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
        arr = np.frombuffer(buf, dtype=np.float32, count=acc["count"] * 3, offset=off).reshape(-1, 3).copy()
        arr[:, 1] /= scale_y
        norms = np.linalg.norm(arr, axis=-1, keepdims=True)
        arr = (arr / np.maximum(norms, 1e-12)).astype(np.float32)
        buf[off:off + arr.nbytes] = arr.tobytes()

    write_glb(path, doc, buf)
    return [path]


def main(argv=None):
    """Run all parity model generation and alignment tasks."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", choices=["pipes", "drill", "walls", "ores", "gate"],
                        help="Run only one target subset.")
    args = parser.parse_args(argv)

    tasks = {
        "pipes": build_pipes,
        "drill": build_wet_drill,
        "walls": build_wall_gates,
        "ores": build_ore_variants,
        "gate": update_gate,
    }
    selected = [args.only] if args.only else ["pipes", "drill", "walls", "ores", "gate"]
    written = []
    for key in selected:
        paths = tasks[key]()
        written.extend(paths)
        print(f"[{key}] wrote {len(paths)} files")
    print(f"Total: {len(written)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
