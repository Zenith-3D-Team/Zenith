#!/usr/bin/env python3
"""Pure-Python GPL-3.0 Cozy UI icon generator completing models/Cozy/icons/.

Generates 100% original 64x64 RGBA Cozy icons (rendered 128x128 supersampled and
downsampled via LANCZOS) with zero Factorio install assets read:
  - Every item in client/data/icons.json (342/342)
  - Every fluid (33/33)
  - Every recipe (394/394, incl. all 313 -recycling recipes & 71 process recipes)
  - Every virtual signal (155/155)
  - Every crafting item-group tab (11 + military alias)
  - Cozy 3D miniature icons for modeled entities

Usage:
    .venv/Scripts/python.exe tools/models/stylized/build_cozy_icons.py
"""

import concurrent.futures
import io
import json
import math
import os
import struct

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
COZY_DIR = os.path.join(REPO, "models", "Cozy")
COZY_ITEMS_DIR = os.path.join(COZY_DIR, "items")
ICONS_DIR = os.path.join(COZY_DIR, "icons")
ICONS_JSON = os.path.join(REPO, "client", "data", "icons.json")

CANVAS = 128
OUT_SIZE = 64
OUTLINE_COL = (42, 31, 26)

# Cozy semantic palette
PAL = {
    "cream": (244, 236, 222),
    "cream_dark": (212, 198, 176),
    "iron": (152, 174, 198),
    "iron_hi": (196, 214, 234),
    "iron_dark": (96, 114, 136),
    "copper": (228, 128, 78),
    "copper_hi": (246, 168, 118),
    "copper_dark": (166, 84, 48),
    "steel": (210, 218, 228),
    "steel_hi": (238, 244, 250),
    "steel_dark": (134, 146, 162),
    "coal": (72, 78, 90),
    "coal_hi": (106, 114, 130),
    "stone": (196, 184, 164),
    "stone_dark": (146, 134, 116),
    "wood": (184, 134, 88),
    "wood_dark": (132, 90, 56),
    "brass": (226, 176, 98),
    "brass_hi": (248, 212, 136),
    "brass_dark": (166, 118, 56),
    "gold": (244, 202, 86),
    "gold_dark": (188, 142, 42),
    "green": (110, 194, 126),
    "green_dark": (66, 138, 82),
    "red": (226, 98, 92),
    "red_dark": (164, 58, 54),
    "blue": (96, 168, 224),
    "blue_dark": (56, 112, 164),
    "purple": (172, 118, 214),
    "purple_dark": (118, 74, 158),
    "cyan": (96, 214, 234),
    "yellow": (244, 214, 88),
    "orange": (240, 148, 72),
    "pink": (236, 136, 168),
    "slate": (78, 88, 104),
    "slate_dark": (52, 60, 72),
    "uranium": (122, 226, 92),
    "uranium_hi": (184, 250, 132),
    "uranium_dark": (72, 154, 54),
    "glass": (198, 234, 248),
    "blueprint": (68, 142, 218),
    "blueprint_light": (152, 212, 252),
    "decon": (212, 78, 74),
    "upgrade": (88, 186, 108),
    "white": (250, 248, 244),
}

FLUID_COLORS = {
    "water": ((86, 176, 238), (168, 222, 255)),
    "steam": ((236, 242, 248), (255, 255, 255)),
    "crude-oil": ((58, 66, 82), (104, 116, 138)),
    "heavy-oil": ((214, 102, 54), (244, 152, 86)),
    "light-oil": ((238, 186, 68), (252, 224, 128)),
    "petroleum-gas": ((176, 124, 206), (218, 178, 240)),
    "lubricant": ((92, 184, 96), (154, 228, 146)),
    "sulfuric-acid": ((228, 224, 68), (248, 246, 138)),
    "ammonia": ((132, 188, 236), (192, 228, 254)),
    "ammoniacal-solution": ((104, 164, 216), (168, 212, 246)),
    "electrolyte": ((216, 118, 198), (246, 178, 234)),
    "fluorine": ((156, 228, 156), (208, 250, 198)),
    "fluoroketone-cold": ((92, 214, 236), (168, 242, 255)),
    "fluoroketone-hot": ((238, 128, 92), (252, 184, 142)),
    "fusion-plasma": ((166, 214, 255), (234, 248, 255)),
    "holmium-solution": ((224, 122, 178), (250, 178, 216)),
    "lava": ((244, 112, 46), (255, 206, 88)),
    "lithium-brine": ((186, 222, 198), (226, 246, 232)),
    "molten-iron": ((242, 138, 64), (255, 212, 118)),
    "molten-copper": ((238, 112, 72), (255, 196, 128)),
    "thruster-fuel": ((240, 108, 78), (254, 174, 126)),
    "thruster-oxidizer": ((96, 186, 244), (176, 228, 255)),
    "fluid-unknown": ((158, 166, 178), (206, 214, 224)),
}

SCIENCE_COLORS = {
    "automation-science-pack": ((226, 86, 82), (248, 154, 148)),
    "logistic-science-pack": ((104, 204, 116), (168, 238, 174)),
    "military-science-pack": ((118, 134, 156), (182, 198, 218)),
    "chemical-science-pack": ((88, 184, 240), (164, 224, 255)),
    "production-science-pack": ((178, 108, 222), (222, 172, 248)),
    "utility-science-pack": ((242, 204, 72), (254, 236, 146)),
    "space-science-pack": ((232, 238, 246), (255, 255, 255)),
    "metallurgic-science-pack": ((238, 134, 68), (254, 192, 126)),
    "electromagnetic-science-pack": ((230, 94, 182), (250, 162, 220)),
    "agricultural-science-pack": ((176, 214, 76), (220, 242, 138)),
    "cryogenic-science-pack": ((104, 226, 240), (184, 248, 255)),
    "promethium-science-pack": ((106, 98, 156), (184, 164, 234)),
    "science": ((116, 194, 236), (188, 232, 252)),
}

MODULE_COLORS = {
    "speed": ((92, 178, 236), (168, 222, 255)),
    "efficiency": ((104, 204, 116), (172, 240, 178)),
    "productivity": ((236, 112, 86), (252, 176, 144)),
    "quality": ((214, 128, 226), (242, 186, 248)),
}


def _load_font(size):
    for p in (
        r"C:\Windows\Fonts\segoeuib.ttf",
        r"C:\Windows\Fonts\arialbd.ttf",
        r"C:\Windows\Fonts\calibrib.ttf",
    ):
        if os.path.isfile(p):
            try:
                return ImageFont.truetype(p, size)
            except Exception:
                pass
    return ImageFont.load_default()


FONT_BIG = _load_font(58)
FONT_MED = _load_font(42)
FONT_SMALL = _load_font(30)


# ---------------------------------------------------------------------------
# Sprite Post-Processing (Warm Cocoa Outline + LANCZOS 64x64)
# ---------------------------------------------------------------------------

def _finalize_icon(img128, add_outline=True, add_shadow=True):
    """Apply crisp warm-cocoa outline and subtle ground drop shadow, then downsample 128 -> 64."""
    arr = np.array(img128, dtype=np.uint8)
    alpha = arr[..., 3] > 64
    if not alpha.any():
        return img128.resize((OUT_SIZE, OUT_SIZE), Image.Resampling.LANCZOS)

    out = np.zeros_like(arr)
    if add_shadow:
        sh_mask = np.zeros_like(alpha)
        sh_mask[4:, 3:] = alpha[:-4, :-3]
        sh_mask = ndimage.binary_dilation(sh_mask, iterations=2)
        out[sh_mask] = (26, 18, 14, 72)

    if add_outline:
        dil = ndimage.binary_dilation(alpha, iterations=2)
        ring = dil & (~alpha)
        out[ring] = (*OUTLINE_COL, 255)

    fg_a = arr[..., 3:4].astype(np.float32) / 255.0
    bg_a = out[..., 3:4].astype(np.float32) / 255.0
    comp_a = fg_a + bg_a * (1.0 - fg_a)
    comp_rgb = (
        arr[..., :3].astype(np.float32) * fg_a
        + out[..., :3].astype(np.float32) * bg_a * (1.0 - fg_a)
    ) / np.maximum(comp_a, 1e-4)
    final_u8 = np.concatenate([
        np.round(np.clip(comp_rgb, 0, 255)).astype(np.uint8),
        np.round(np.clip(comp_a * 255.0, 0, 255)).astype(np.uint8),
    ], axis=2)
    return Image.fromarray(final_u8, mode="RGBA").resize((OUT_SIZE, OUT_SIZE), Image.Resampling.LANCZOS)


def _save_icon(img64, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    img64.save(tmp, format="PNG", optimize=True)
    os.replace(tmp, path)


# ---------------------------------------------------------------------------
# Fast Vectorized 3D glTF -> Cozy Isometric Icon Renderer
# ---------------------------------------------------------------------------

def _quat_to_mat(q):
    x, y, z, w = q
    return np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ], dtype=np.float64)


def _node_mat(nd):
    if "matrix" in nd:
        return np.array(nd["matrix"], dtype=np.float64).reshape(4, 4).T
    m = np.eye(4, dtype=np.float64)
    r = _quat_to_mat(nd["rotation"]) if "rotation" in nd else np.eye(3, dtype=np.float64)
    s = np.array(nd.get("scale", [1.0, 1.0, 1.0]), dtype=np.float64)
    m[:3, :3] = r * s[None, :]
    if "translation" in nd:
        m[:3, 3] = np.array(nd["translation"], dtype=np.float64)
    return m


def _read_accessor(doc, blob, acc_idx):
    acc = doc["accessors"][acc_idx]
    bv = doc["bufferViews"][acc["bufferView"]]
    off = bv.get("byteOffset", 0) + acc.get("byteOffset", 0)
    cnt = acc["count"]
    ctype = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}[acc["componentType"]]
    tcnt = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}[acc["type"]]
    stride = bv.get("byteStride")
    item_sz = np.dtype(ctype).itemsize * tcnt
    if stride and stride > item_sz:
        raw = np.frombuffer(blob, dtype=np.uint8, count=cnt * stride, offset=off).reshape(cnt, stride)
        arr = np.frombuffer(np.ascontiguousarray(raw[:, :item_sz]).tobytes(), dtype=ctype).reshape(cnt, tcnt)
    else:
        arr = np.frombuffer(blob, dtype=ctype, count=cnt * tcnt, offset=off).reshape(cnt, tcnt)
    if acc.get("normalized", False):
        if ctype == np.uint8:
            arr = arr.astype(np.float32) / 255.0
        elif ctype == np.uint16:
            arr = arr.astype(np.float32) / 65535.0
    return arr.squeeze() if tcnt == 1 else arr


def _lin_to_srgb_rgb(lin):
    lin = np.clip(lin, 0.0, 1.0)
    return np.where(lin <= 0.0031308, lin * 12.92, 1.055 * np.power(lin, 1.0 / 2.4) - 0.055)


def render_glb_icon(glb_path, elev_deg=34.0, azim_deg=35.0):
    """Render any Cozy GLB into a sunlit 64x64 RGBA Cozy icon with warm cocoa outline."""
    with open(glb_path, "rb") as f:
        data = f.read()
    j_len = struct.unpack_from("<I", data, 12)[0]
    doc = json.loads(data[20:20 + j_len].decode("utf-8"))
    b_off = 20 + j_len
    blob = data[b_off + 8:]

    # Decode material baseColorTextures + baseColorFactors into fast lookups
    textures = doc.get("textures", [])
    images = doc.get("images", [])
    bvs = doc.get("bufferViews", [])
    img_cache = {}
    for ii, im in enumerate(images):
        bv = bvs[im["bufferView"]]
        raw = blob[bv.get("byteOffset", 0):bv.get("byteOffset", 0) + bv["byteLength"]]
        try:
            pil = Image.open(io.BytesIO(raw)).convert("RGBA")
            img_cache[ii] = np.array(pil, dtype=np.float32) / 255.0
        except Exception:
            pass

    mats_info = []
    for m in doc.get("materials", []):
        mname = str(m.get("name", "")).lower()
        pbr = m.get("pbrMetallicRoughness", {})
        bcf = np.array(pbr.get("baseColorFactor", [1.0, 1.0, 1.0, 1.0]), dtype=np.float32)
        em = np.array(m.get("emissiveFactor", [0.0, 0.0, 0.0]), dtype=np.float32)
        tex_arr = None
        if "baseColorTexture" in pbr:
            ti = pbr["baseColorTexture"]["index"]
            if 0 <= ti < len(textures):
                ii = textures[ti].get("source")
                tex_arr = img_cache.get(ii)
        is_glass = "glass" in mname or float(bcf[3]) < 0.85
        alpha_val = 0.50 if "glass" in mname else float(bcf[3])
        mats_info.append({
            "bcf_srgb": _lin_to_srgb_rgb(bcf[:3]),
            "em_srgb": _lin_to_srgb_rgb(em) * (1.0 if np.max(em) > 0.01 else 0.0),
            "tex": tex_arr,
            "is_glass": is_glass,
            "alpha": alpha_val,
        })

    # Traverse scene node hierarchy
    nodes = doc.get("nodes", [])
    meshes = doc.get("meshes", [])
    scenes = doc.get("scenes", [])
    roots = scenes[doc.get("scene", 0)].get("nodes", []) if scenes else ([0] if nodes else [])
    world_mats = [np.eye(4, dtype=np.float64)] * len(nodes)
    stack = [(ni, np.eye(4, dtype=np.float64)) for ni in roots]
    draw_nodes = []
    while stack:
        ni, par = stack.pop()
        nd = nodes[ni]
        wm = par @ _node_mat(nd)
        world_mats[ni] = wm
        if "mesh" in nd:
            draw_nodes.append((nd["mesh"], wm))
        for ch in nd.get("children", []):
            stack.append((ch, wm))

    # Build camera basis (right, up, forward-toward-camera)
    az = math.radians(azim_deg)
    el = math.radians(elev_deg)
    cam_dir = np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)], dtype=np.float64)
    cam_dir /= np.linalg.norm(cam_dir)
    right = np.cross(np.array([0.0, 1.0, 0.0], dtype=np.float64), cam_dir)
    right /= np.linalg.norm(right)
    up = np.cross(cam_dir, right)
    up /= np.linalg.norm(up)

    # Collect transformed triangles separated into opaque + glass batches
    batches = []  # (V3x3, N3, UV3x2, col_srgb3, mat_info)
    for mi, wm in draw_nodes:
        R = wm[:3, :3]
        T = wm[:3, 3]
        try:
            N_mat = np.linalg.inv(R).T
        except np.linalg.LinAlgError:
            N_mat = np.eye(3, dtype=np.float64)
        for prim in meshes[mi].get("primitives", []):
            if prim.get("mode", 4) != 4:
                continue
            attrs = prim.get("attributes", {})
            if "POSITION" not in attrs:
                continue
            pos = _read_accessor(doc, blob, attrs["POSITION"]).astype(np.float64)
            pos_w = pos @ R.T + T[None, :]
            nrm = _read_accessor(doc, blob, attrs["NORMAL"]).astype(np.float64) if "NORMAL" in attrs else np.tile([0.0, 1.0, 0.0], (len(pos), 1))
            nrm_w = nrm @ N_mat.T
            nlen = np.linalg.norm(nrm_w, axis=1, keepdims=True)
            nrm_w = nrm_w / np.maximum(nlen, 1e-8)

            uv = _read_accessor(doc, blob, attrs["TEXCOORD_0"]).astype(np.float32) if "TEXCOORD_0" in attrs else np.zeros((len(pos), 2), dtype=np.float32)
            if "COLOR_0" in attrs:
                c0 = _read_accessor(doc, blob, attrs["COLOR_0"]).astype(np.float32)
                if c0.ndim == 2 and c0.shape[1] >= 3:
                    col0 = _lin_to_srgb_rgb(c0[:, :3])
                else:
                    col0 = np.ones((len(pos), 3), dtype=np.float32)
            else:
                col0 = np.ones((len(pos), 3), dtype=np.float32)

            idx = _read_accessor(doc, blob, prim["indices"]).astype(np.int32).reshape(-1) if "indices" in prim else np.arange(len(pos), dtype=np.int32)
            tris = idx[: (len(idx) // 3) * 3].reshape(-1, 3)
            mat_i = prim.get("material", 0)
            minfo = mats_info[mat_i] if 0 <= mat_i < len(mats_info) else {"bcf_srgb": np.ones(3), "em_srgb": np.zeros(3), "tex": None, "is_glass": False, "alpha": 1.0}
            batches.append((pos_w, nrm_w, uv, col0, tris, minfo))

    if not batches:
        return Image.new("RGBA", (OUT_SIZE, OUT_SIZE), (0, 0, 0, 0))

    # Compute screen projection bounds across all vertices
    all_px = []
    all_py = []
    for pos_w, _, _, _, _, _ in batches:
        all_px.append(pos_w @ right)
        all_py.append(pos_w @ up)
    px_cat = np.concatenate(all_px)
    py_cat = np.concatenate(all_py)
    min_x, max_x = float(px_cat.min()), float(px_cat.max())
    min_y, max_y = float(py_cat.min()), float(py_cat.max())
    span = max(max_x - min_x, max_y - min_y, 1e-4)
    cx_w = 0.5 * (min_x + max_x)
    cy_w = 0.5 * (min_y + max_y)
    scale_px = (CANVAS * 0.80) / span
    half_c = CANVAS * 0.5

    fb = np.zeros((CANVAS, CANVAS, 4), dtype=np.float32)
    zb = np.full((CANVAS, CANVAS), -1e9, dtype=np.float32)
    sun_dir = np.array([-0.42, 0.82, 0.38], dtype=np.float64)
    sun_dir /= np.linalg.norm(sun_dir)

    # Rasterize opaque batches first, translucent Glass second
    for pass_glass in (False, True):
        for pos_w, nrm_w, uv, col0, tris, minfo in batches:
            if minfo["is_glass"] != pass_glass:
                continue
            sx = (pos_w @ right - cx_w) * scale_px + half_c
            sy = -(pos_w @ up - cy_w) * scale_px + half_c
            sz = (pos_w @ cam_dir).astype(np.float32)

            p0 = tris[:, 0]; p1 = tris[:, 1]; p2 = tris[:, 2]
            ax, ay, az_v = sx[p0], sy[p0], sz[p0]
            bx, by, bz_v = sx[p1], sy[p1], sz[p1]
            cx_t, cy_t, cz_v = sx[p2], sy[p2], sz[p2]

            area = (bx - ax) * (cy_t - ay) - (by - ay) * (cx_t - ax)
            vis = np.abs(area) > 0.05
            if not vis.any():
                continue

            tex = minfo["tex"]
            tw, th = (tex.shape[1], tex.shape[0]) if tex is not None else (0, 0)
            bcf = minfo["bcf_srgb"]
            em = minfo["em_srgb"]
            m_alpha = minfo["alpha"]

            # Geometric normal for crisp toon diffuse even on coarse faces
            e1 = pos_w[p1] - pos_w[p0]
            e2 = pos_w[p2] - pos_w[p0]
            fn = np.cross(e1, e2)
            fn_l = np.linalg.norm(fn, axis=1, keepdims=True)
            fn = fn / np.maximum(fn_l, 1e-8)

            ndotl = np.clip(fn @ sun_dir, -1.0, 1.0)
            t_lit = np.clip((ndotl + 0.15) / 0.85, 0.0, 1.0)
            t_lit = t_lit * t_lit * (3.0 - 2.0 * t_lit)
            shade = (0.76 + 0.30 * t_lit + 0.06 * np.clip(fn[:, 1], 0.0, 1.0)).astype(np.float32)

            vis_idxs = np.nonzero(vis)[0]
            for ti in vis_idxs:
                a_i, b_i, c_i = p0[ti], p1[ti], p2[ti]
                x0 = max(0, int(math.floor(min(ax[ti], bx[ti], cx_t[ti]))))
                x1 = min(CANVAS - 1, int(math.ceil(max(ax[ti], bx[ti], cx_t[ti]))))
                y0 = max(0, int(math.floor(min(ay[ti], by[ti], cy_t[ti]))))
                y1 = min(CANVAS - 1, int(math.ceil(max(ay[ti], by[ti], cy_t[ti]))))
                if x1 < x0 or y1 < y0:
                    continue

                gx = np.arange(x0, x1 + 1, dtype=np.float32) + 0.5
                gy = np.arange(y0, y1 + 1, dtype=np.float32) + 0.5
                px_g, py_g = np.meshgrid(gx, gy)
                inv_a = 1.0 / area[ti]
                w0 = ((bx[ti] - px_g) * (cy_t[ti] - py_g) - (by[ti] - py_g) * (cx_t[ti] - px_g)) * inv_a
                w1 = ((cx_t[ti] - px_g) * (ay[ti] - py_g) - (cy_t[ti] - py_g) * (ax[ti] - px_g)) * inv_a
                w2 = 1.0 - w0 - w1
                inside = (w0 >= -1e-3) & (w1 >= -1e-3) & (w2 >= -1e-3)
                if not inside.any():
                    continue

                z_val = w0 * az_v[ti] + w1 * bz_v[ti] + w2 * cz_v[ti]
                z_sub = zb[y0:y1 + 1, x0:x1 + 1]
                hit = inside & (z_val > z_sub)
                if not hit.any():
                    continue

                hy, hx = np.nonzero(hit)
                w0h, w1h, w2h = w0[hy, hx], w1[hy, hx], w2[hy, hx]
                vc = (w0h[:, None] * col0[a_i] + w1h[:, None] * col0[b_i] + w2h[:, None] * col0[c_i]) * bcf[None, :]
                if tex is not None:
                    u_v = w0h * uv[a_i, 0] + w1h * uv[b_i, 0] + w2h * uv[c_i, 0]
                    v_v = w0h * uv[a_i, 1] + w1h * uv[b_i, 1] + w2h * uv[c_i, 1]
                    tx = np.clip(np.round((u_v % 1.0) * (tw - 1)).astype(np.int32), 0, tw - 1)
                    ty = np.clip(np.round((v_v % 1.0) * (th - 1)).astype(np.int32), 0, th - 1)
                    tc = tex[ty, tx]
                    vc = vc * tc[:, :3]
                lit_rgb = np.clip(vc * shade[ti] + em[None, :] * 0.45, 0.0, 1.0)

                ry, rx = hy + y0, hx + x0
                if not pass_glass:
                    zb[ry, rx] = z_val[hy, hx]
                    fb[ry, rx, :3] = lit_rgb
                    fb[ry, rx, 3] = 1.0
                else:
                    ga = m_alpha
                    fb[ry, rx, :3] = fb[ry, rx, :3] * (1.0 - ga) + lit_rgb * ga
                    fb[ry, rx, 3] = np.maximum(fb[ry, rx, 3], ga)

    img128 = Image.fromarray(np.round(np.clip(fb * 255.0, 0.0, 255.0)).astype(np.uint8), mode="RGBA")
    return _finalize_icon(img128, add_outline=True, add_shadow=True)


# ---------------------------------------------------------------------------
# Crisp 128x128 Cozy 2D Vector Icon Library (Intermediates, Gear, Fluids, Signals)
# ---------------------------------------------------------------------------

def _rgba(rgb, a=255):
    return (int(rgb[0]), int(rgb[1]), int(rgb[2]), int(a))


def _new_canvas():
    return Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))


def _poly_plate(d, pts, fill, hi, shade):
    d.polygon(pts, fill=_rgba(fill))
    # Top bevel highlight & lower shadow
    d.line([pts[0], pts[1], pts[2]], fill=_rgba(hi), width=4)
    d.line([pts[2], pts[3], pts[0]], fill=_rgba(shade), width=4)


def _draw_plate(d, base, hi, dark, stripe=False):
    pts = [(22, 46), (76, 22), (108, 42), (108, 76), (54, 102), (22, 82)]
    d.polygon(pts, fill=_rgba(dark))
    top = [(22, 46), (76, 22), (108, 42), (54, 66)]
    d.polygon(top, fill=_rgba(base))
    right = [(54, 66), (108, 42), (108, 76), (54, 102)]
    d.polygon(right, fill=_rgba(dark))
    d.line([(22, 46), (76, 22), (108, 42)], fill=_rgba(hi), width=4)
    if stripe:
        d.line([(40, 38), (92, 58)], fill=_rgba(hi), width=5)


def _draw_gear(d, fill, hi, dark, teeth=8, r_out=42, r_in=30, hole=12):
    pts = []
    for i in range(teeth * 2):
        ang = i * math.pi / teeth - 0.14
        r = r_out if (i % 2 == 0) else r_in
        pts.append((64 + math.cos(ang) * r, 64 + math.sin(ang) * r))
    d.polygon([(x + 2, y + 4) for x, y in pts], fill=_rgba(dark))
    d.polygon(pts, fill=_rgba(fill))
    d.ellipse((64 - r_in + 3, 64 - r_in + 3, 64 + r_in - 3, 64 + r_in - 3), fill=_rgba(hi))
    d.ellipse((64 - r_in + 8, 64 - r_in + 8, 64 + r_in - 8, 64 + r_in - 8), fill=_rgba(fill))
    d.ellipse((64 - hole, 64 - hole, 64 + hole, 64 + hole), fill=(0, 0, 0, 0))


def _draw_flask(d, col_main, col_hi, square=False):
    # Flask shadow/glass bulb + bright bubbling liquid + cork/brass neck
    if square:
        d.rounded_rectangle((30, 44, 98, 104), radius=14, fill=_rgba(PAL["glass"]))
        d.rounded_rectangle((35, 62, 93, 99), radius=10, fill=_rgba(col_main))
        d.rounded_rectangle((40, 62, 88, 74), radius=6, fill=_rgba(col_hi))
    else:
        d.polygon([(46, 36), (82, 36), (102, 88), (88, 106), (40, 106), (26, 88)], fill=_rgba(PAL["glass"]))
        d.polygon([(38, 62), (90, 62), (98, 88), (86, 102), (42, 102), (30, 88)], fill=_rgba(col_main))
        d.ellipse((38, 56, 90, 68), fill=_rgba(col_hi))
    # Neck + brass lip
    d.rounded_rectangle((48, 22, 80, 42), radius=5, fill=_rgba(PAL["glass"]))
    d.rounded_rectangle((44, 18, 84, 28), radius=4, fill=_rgba(PAL["brass"]))
    # Bubbles & highlight
    d.ellipse((46, 74, 58, 86), fill=_rgba(col_hi))
    d.ellipse((66, 82, 74, 90), fill=_rgba(PAL["white"]))


def _draw_module(d, col_main, col_hi, tier=1):
    # Rounded dark-slate PCB chip with gold pins and colored jewel bars
    d.rounded_rectangle((28, 22, 100, 106), radius=12, fill=_rgba(PAL["slate"]))
    d.rounded_rectangle((34, 28, 94, 100), radius=8, fill=_rgba(col_main))
    # Gold contact pins bottom
    for px in range(36, 92, 11):
        d.rectangle((px, 102, px + 6, 112), fill=_rgba(PAL["brass_hi"]))
    # Tier glowing stripes
    y_start = 42
    for t in range(tier):
        y = y_start + t * 18
        d.rounded_rectangle((42, y, 86, y + 11), radius=4, fill=_rgba(col_hi))
    d.rounded_rectangle((38, 32, 60, 38), radius=3, fill=_rgba(PAL["white"], 180))


def _draw_circuit(d, board_col, trace_col, chip_col):
    d.rounded_rectangle((22, 26, 106, 102), radius=10, fill=_rgba(board_col))
    # Copper/gold traces
    for y in (42, 64, 86):
        d.line([(26, y), (102, y)], fill=_rgba(trace_col), width=5)
    for x in (40, 88):
        d.line([(x, 30), (x, 98)], fill=_rgba(trace_col), width=4)
    # Center microchip
    d.rounded_rectangle((44, 44, 84, 84), radius=6, fill=_rgba(PAL["slate_dark"]))
    d.rounded_rectangle((50, 50, 78, 78), radius=4, fill=_rgba(chip_col))
    for k in (50, 62, 74):
        d.rectangle((k - 2, 39, k + 2, 44), fill=_rgba(PAL["brass_hi"]))
        d.rectangle((k - 2, 84, k + 2, 89), fill=_rgba(PAL["brass_hi"]))


def _draw_barrel(d, col_band=None, col_hi=None):
    d.rounded_rectangle((34, 20, 94, 108), radius=14, fill=_rgba(PAL["steel_dark"]))
    d.rounded_rectangle((36, 22, 92, 104), radius=12, fill=_rgba(PAL["steel"]))
    d.ellipse((34, 18, 94, 34), fill=_rgba(PAL["steel_hi"]))
    # Ribs
    for y in (42, 84):
        d.rounded_rectangle((32, y, 96, y + 8), radius=3, fill=_rgba(PAL["steel_dark"]))
    if col_band is not None:
        d.rectangle((36, 52, 92, 82), fill=_rgba(col_band))
        if col_hi is not None:
            d.ellipse((54, 58, 74, 78), fill=_rgba(col_hi))


def _draw_fluid_icon(name):
    c_main, c_hi = FLUID_COLORS.get(name, ((124, 184, 232), (192, 232, 255)))
    im = _new_canvas()
    d = ImageDraw.Draw(im)
    if name == "steam":
        for cx, cy, r, col in ((46, 76, 24, c_main), (82, 76, 22, c_main), (64, 54, 28, c_hi), (56, 82, 20, c_hi)):
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=_rgba(col))
    else:
        # Teardrop droplet with cozy highlight bubble
        d.ellipse((30, 48, 98, 112), fill=_rgba(c_main))
        d.polygon([(64, 16), (95, 68), (33, 68)], fill=_rgba(c_main))
        d.ellipse((44, 62, 60, 82), fill=_rgba(c_hi))
        d.ellipse((46, 50, 56, 60), fill=_rgba(PAL["white"]))
    return _finalize_icon(im)


def _draw_planner(d, bg_col, accent_col, symbol="bp"):
    # Rounded blueprint/planner card with white header/grid
    d.rounded_rectangle((22, 20, 106, 108), radius=12, fill=_rgba(bg_col))
    d.rounded_rectangle((28, 26, 100, 102), radius=8, fill=_rgba(accent_col))
    d.rounded_rectangle((32, 30, 96, 98), radius=6, fill=_rgba(bg_col))
    if symbol == "bp":
        for x in range(44, 90, 16):
            d.line([(x, 34), (x, 94)], fill=_rgba(accent_col, 140), width=2)
        for y in range(44, 90, 16):
            d.line([(36, y), (92, y)], fill=_rgba(accent_col, 140), width=2)
        d.rounded_rectangle((46, 46, 82, 82), radius=4, outline=_rgba(PAL["white"]), width=5)
    elif symbol == "book":
        d.rectangle((22, 24, 38, 104), fill=_rgba(PAL["slate"]))
        d.rounded_rectangle((44, 42, 92, 86), radius=4, outline=_rgba(PAL["white"]), width=4)
    elif symbol == "decon":
        d.line([(42, 42), (86, 86)], fill=_rgba(PAL["white"]), width=11)
        d.line([(86, 42), (42, 86)], fill=_rgba(PAL["white"]), width=11)
    elif symbol == "upgrade":
        d.polygon([(64, 34), (92, 66), (74, 66), (74, 92), (54, 92), (54, 66), (36, 66)], fill=_rgba(PAL["white"]))
    elif symbol == "copy":
        d.rounded_rectangle((36, 36, 72, 74), radius=4, fill=_rgba(PAL["white"]))
        d.rounded_rectangle((56, 54, 92, 92), radius=4, fill=_rgba(PAL["cream"]))
    elif symbol == "cut":
        d.ellipse((38, 68, 56, 86), outline=_rgba(PAL["white"]), width=5)
        d.ellipse((72, 68, 90, 86), outline=_rgba(PAL["white"]), width=5)
        d.line([(48, 70), (80, 38)], fill=_rgba(PAL["white"]), width=6)
        d.line([(80, 70), (48, 38)], fill=_rgba(PAL["white"]), width=6)


def _draw_armor(d, body_col, trim_col, glow_col=None, wing=False):
    if wing:
        # Jetpack / mech wing pods
        d.polygon([(14, 34), (44, 48), (44, 82), (18, 70)], fill=_rgba(trim_col))
        d.polygon([(114, 34), (84, 48), (84, 82), (110, 70)], fill=_rgba(trim_col))
    # Shoulders & chestplate
    d.rounded_rectangle((28, 34, 100, 102), radius=14, fill=_rgba(body_col))
    d.ellipse((20, 26, 54, 58), fill=_rgba(trim_col))
    d.ellipse((74, 26, 108, 58), fill=_rgba(trim_col))
    # Chestplate bevel + collar
    d.polygon([(40, 36), (88, 36), (80, 92), (48, 92)], fill=_rgba(body_col))
    d.rounded_rectangle((46, 22, 82, 42), radius=8, fill=_rgba(PAL["slate_dark"]))
    if glow_col is not None:
        d.ellipse((53, 50, 75, 72), fill=_rgba(glow_col))
    else:
        d.rectangle((42, 72, 86, 82), fill=_rgba(trim_col))


def _draw_gun(d, body_col, barrel_col, heavy=False):
    # Diagonal stylized Cozy firearm/cannon pointing upper-right
    w = 18 if heavy else 12
    # Stock/grip
    d.polygon([(24, 86), (48, 62), (58, 72), (38, 104)], fill=_rgba(PAL["wood"]))
    # Receiver
    d.line([(36, 76), (84, 38)], fill=_rgba(body_col), width=w + 4)
    # Barrel
    d.line([(72, 48), (108, 22)], fill=_rgba(barrel_col), width=w - 2)
    # Trigger/magazine
    d.polygon([(52, 66), (62, 60), (70, 88), (58, 90)], fill=_rgba(PAL["slate_dark"]))


def _draw_equipment(d, name):
    # Rounded square equipment tile with distinct emblem
    im = _new_canvas()
    d = ImageDraw.Draw(im)
    bg = PAL["slate"]
    accent = PAL["blue"]
    if "solar" in name:
        bg = (42, 78, 128); accent = PAL["steel_hi"]
    elif "fission" in name or "fusion" in name:
        bg = (74, 122, 76); accent = PAL["uranium"] if "fission" in name else PAL["cyan"]
    elif "battery" in name:
        accent = PAL["gold"] if "mk3" in name else (PAL["cyan"] if "mk2" in name else PAL["green"])
    elif "shield" in name:
        bg = (54, 88, 138); accent = PAL["cyan"] if "mk2" in name else PAL["blue"]
    elif "roboport" in name:
        bg = (118, 96, 78); accent = PAL["orange"]
    elif "laser" in name or "discharge" in name:
        bg = (114, 58, 68); accent = PAL["red"]
    elif "exo" in name:
        bg = (96, 108, 122); accent = PAL["brass_hi"]
    elif "night" in name:
        bg = (48, 78, 56); accent = PAL["uranium_hi"]
    elif "toolbelt" in name:
        bg = PAL["wood_dark"]; accent = PAL["brass_hi"]

    d.rounded_rectangle((20, 20, 108, 108), radius=16, fill=_rgba(bg))
    d.rounded_rectangle((28, 28, 100, 100), radius=10, outline=_rgba(PAL["cream_dark"]), width=4)
    if "solar" in name:
        for x in range(38, 92, 16):
            d.line([(x, 30), (x, 98)], fill=_rgba(accent), width=3)
        for y in range(38, 92, 16):
            d.line([(30, y), (98, y)], fill=_rgba(accent), width=3)
    elif "battery" in name:
        d.rounded_rectangle((44, 40, 84, 92), radius=6, fill=_rgba(accent))
        d.rectangle((54, 32, 74, 42), fill=_rgba(PAL["brass_hi"]))
        d.polygon([(68, 48), (54, 68), (64, 68), (60, 84), (76, 62), (66, 62)], fill=_rgba(PAL["white"]))
    elif "shield" in name:
        d.polygon([(40, 38), (88, 38), (86, 72), (64, 94), (42, 72)], fill=_rgba(accent))
    elif "fission" in name or "fusion" in name:
        d.ellipse((42, 42, 86, 86), fill=_rgba(accent))
        d.ellipse((54, 54, 74, 74), fill=_rgba(PAL["white"]))
    elif "exo" in name:
        d.line([(46, 36), (78, 62), (52, 92)], fill=_rgba(accent), width=12)
        d.ellipse((68, 54, 88, 74), fill=_rgba(PAL["cream"]))
    elif "night" in name:
        d.ellipse((34, 46, 62, 78), fill=_rgba(accent))
        d.ellipse((66, 46, 94, 78), fill=_rgba(accent))
    elif "roboport" in name:
        d.ellipse((40, 46, 88, 86), fill=_rgba(PAL["cream"]))
        d.rounded_rectangle((50, 38, 78, 54), radius=4, fill=_rgba(accent))
    elif "belt-immunity" in name:
        d.rounded_rectangle((42, 40, 86, 88), radius=8, fill=_rgba(PAL["orange"]))
        d.line([(42, 40), (86, 88)], fill=_rgba(PAL["white"]), width=6)
    elif "laser" in name or "discharge" in name:
        d.polygon([(64, 32), (88, 64), (72, 64), (82, 94), (42, 60), (58, 60)], fill=_rgba(accent))
    else:
        d.rounded_rectangle((38, 52, 90, 76), radius=6, fill=_rgba(accent))
        d.rectangle((56, 48, 72, 80), fill=_rgba(PAL["cream"]))
    return _finalize_icon(im)


def _draw_wire(d, col_main, col_hi):
    # Coiled wire loop + copper/colored end tips
    d.arc((28, 28, 100, 100), start=30, end=330, fill=_rgba(col_main), width=14)
    d.arc((36, 36, 92, 92), start=40, end=320, fill=_rgba(col_hi), width=6)
    d.ellipse((78, 72, 98, 92), fill=_rgba(PAL["brass_hi"]))


def draw_vector_item_icon(name):
    """Return 64x64 RGBA Image for any non-GLB item or crisp 2D intermediate, or None."""
    im = _new_canvas()
    d = ImageDraw.Draw(im)

    # 1. Science packs
    if name in SCIENCE_COLORS:
        c_m, c_h = SCIENCE_COLORS[name]
        _draw_flask(d, c_m, c_h, square=("agricultural" in name or "cryogenic" in name or "promethium" in name or "metallurgic" in name or "electromagnetic" in name))
        return _finalize_icon(im)

    # 2. Modules
    if name == "empty-module-slot":
        _draw_module(d, PAL["slate_dark"], PAL["steel"], tier=0)
        return _finalize_icon(im)
    for mod_k, (cm, ch) in MODULE_COLORS.items():
        if name.startswith(mod_k + "-module"):
            tier = 3 if name.endswith("-3") else (2 if name.endswith("-2") else 1)
            _draw_module(d, cm, ch, tier=tier)
            return _finalize_icon(im)

    # 3. Equipment items
    if name.endswith("-equipment"):
        return _draw_equipment(d, name)

    # 4. Barrels
    if name == "barrel":
        _draw_barrel(d)
        return _finalize_icon(im)
    if name.endswith("-barrel"):
        fl = name[:-7]
        cm, ch = FLUID_COLORS.get(fl, (PAL["blue"], PAL["cream"]))
        _draw_barrel(d, cm, ch)
        return _finalize_icon(im)

    # 5. Armors
    armor_specs = {
        "light-armor": (PAL["wood"], PAL["steel_dark"], None, False),
        "heavy-armor": (PAL["steel"], PAL["brass"], None, False),
        "modular-armor": (PAL["iron"], PAL["orange"], PAL["cyan"], False),
        "power-armor": (PAL["blue"], PAL["brass"], PAL["cyan"], False),
        "power-armor-mk2": (PAL["purple"], PAL["gold"], PAL["cyan"], False),
        "mech-armor": (PAL["orange"], PAL["gold"], PAL["cyan"], True),
    }
    if name in armor_specs:
        _draw_armor(d, *armor_specs[name])
        return _finalize_icon(im)

    # 6. Planners, blueprints, remotes, wires
    planner_specs = {
        "blueprint": (PAL["blueprint"], PAL["blueprint_light"], "bp"),
        "blueprint-book": (PAL["blueprint"], PAL["cream"], "book"),
        "deconstruction-planner": (PAL["decon"], PAL["cream"], "decon"),
        "upgrade-planner": (PAL["upgrade"], PAL["cream"], "upgrade"),
        "copy-paste-tool": ((92, 134, 186), PAL["cream"], "copy"),
        "cut-paste-tool": ((204, 122, 68), PAL["cream"], "cut"),
        "selection-tool": ((96, 178, 224), PAL["white"], "bp"),
    }
    if name in planner_specs:
        _draw_planner(d, *planner_specs[name])
        return _finalize_icon(im)
    if name.endswith("-remote"):
        col = PAL["red"] if "artillery" in name else (PAL["green"] if "spidertron" in name else PAL["blue"])
        d.rounded_rectangle((40, 34, 88, 104), radius=12, fill=_rgba(PAL["slate"]))
        d.line([(64, 34), (64, 16)], fill=_rgba(PAL["steel_hi"]), width=6)
        d.ellipse((56, 12, 72, 24), fill=_rgba(col))
        d.ellipse((50, 48, 78, 76), fill=_rgba(col))
        return _finalize_icon(im)
    if name in ("copper-wire", "red-wire", "green-wire"):
        wc = PAL["copper"] if "copper" in name else (PAL["red"] if "red" in name else PAL["green"])
        wh = PAL["copper_hi"] if "copper" in name else (PAL["cream"] if "red" in name else (178, 242, 184))
        _draw_wire(d, wc, wh)
        return _finalize_icon(im)

    # 7. Weapons
    gun_cols = {
        "pistol": (PAL["steel"], PAL["slate_dark"], False),
        "submachine-gun": (PAL["slate"], PAL["steel"], False),
        "shotgun": (PAL["wood"], PAL["steel_dark"], False),
        "combat-shotgun": (PAL["orange"], PAL["slate_dark"], True),
        "flamethrower": (PAL["red"], PAL["brass"], True),
        "rocket-launcher": (PAL["green_dark"], PAL["brass"], True),
        "teslagun": (PAL["blue"], PAL["cyan"], True),
        "railgun": (PAL["steel_hi"], PAL["cyan"], True),
        "tank-cannon": (PAL["brass"], PAL["steel_dark"], True),
        "tank-flamethrower": (PAL["orange"], PAL["red"], True),
        "tank-machine-gun": (PAL["slate"], PAL["brass"], False),
        "vehicle-machine-gun": (PAL["steel"], PAL["brass"], False),
        "artillery-wagon-cannon": (PAL["orange"], PAL["brass_hi"], True),
    }
    if name in gun_cols:
        _draw_gun(d, *gun_cols[name])
        return _finalize_icon(im)
    if name.startswith("spidertron-rocket-launcher"):
        d.rounded_rectangle((30, 36, 98, 94), radius=14, fill=_rgba(PAL["red"]))
        for cx, cy in ((48, 54), (80, 54), (48, 78), (80, 78)):
            d.ellipse((cx - 10, cy - 10, cx + 10, cy + 10), fill=_rgba(PAL["slate_dark"]))
            d.ellipse((cx - 5, cy - 5, cx + 5, cy + 5), fill=_rgba(PAL["gold"]))
        return _finalize_icon(im)

    # 8. Core Nauvis plates, gears, circuits, tiles, ores, nuclear & fuel
    if name == "iron-plate":
        _draw_plate(d, PAL["iron"], PAL["iron_hi"], PAL["iron_dark"])
        return _finalize_icon(im)
    if name == "copper-plate":
        _draw_plate(d, PAL["copper"], PAL["copper_hi"], PAL["copper_dark"])
        return _finalize_icon(im)
    if name == "steel-plate":
        _draw_plate(d, PAL["steel"], PAL["steel_hi"], PAL["steel_dark"], stripe=True)
        return _finalize_icon(im)
    if name == "iron-gear-wheel":
        _draw_gear(d, PAL["iron"], PAL["iron_hi"], PAL["iron_dark"])
        return _finalize_icon(im)
    if name == "iron-stick":
        d.line([(26, 98), (102, 26)], fill=_rgba(PAL["iron_dark"]), width=16)
        d.line([(26, 98), (102, 26)], fill=_rgba(PAL["iron_hi"]), width=10)
        return _finalize_icon(im)
    if name == "copper-cable":
        _draw_wire(d, PAL["copper"], PAL["copper_hi"])
        return _finalize_icon(im)
    if name == "electronic-circuit":
        _draw_circuit(d, PAL["green"], PAL["brass_hi"], PAL["copper"])
        return _finalize_icon(im)
    if name == "advanced-circuit":
        _draw_circuit(d, PAL["red"], PAL["brass_hi"], PAL["cyan"])
        return _finalize_icon(im)
    if name == "processing-unit":
        _draw_circuit(d, PAL["blue"], PAL["brass_hi"], PAL["gold"])
        return _finalize_icon(im)
    if name == "plastic-bar":
        _draw_plate(d, PAL["white"], (255, 255, 255), PAL["cream_dark"])
        return _finalize_icon(im)
    if name == "stone-brick":
        _draw_plate(d, PAL["stone"], PAL["cream"], PAL["stone_dark"])
        return _finalize_icon(im)
    if name in ("concrete", "refined-concrete", "hazard-concrete", "refined-hazard-concrete", "landfill",
                "artificial-jellynut-soil", "artificial-yumako-soil", "overgrowth-jellynut-soil", "overgrowth-yumako-soil"):
        c_top = PAL["steel"] if "refined" in name else (PAL["stone"] if "concrete" in name else PAL["wood"])
        if "jellynut" in name:
            c_top = PAL["pink"]
        elif "yumako" in name:
            c_top = PAL["green"]
        d.rounded_rectangle((22, 28, 106, 100), radius=10, fill=_rgba(c_top))
        if "hazard" in name:
            for ox in (-36, 0, 36):
                d.polygon([(40 + ox, 98), (58 + ox, 98), (82 + ox, 30), (64 + ox, 30)], fill=_rgba(PAL["gold"]))
        elif "refined" in name:
            d.rounded_rectangle((30, 36, 98, 92), radius=6, outline=_rgba(PAL["steel_hi"]), width=4)
        return _finalize_icon(im)
    if name in ("coal", "stone", "iron-ore", "copper-ore", "uranium-ore", "sulfur"):
        pal_map = {
            "coal": (PAL["coal"], PAL["coal_hi"]),
            "stone": (PAL["stone_dark"], PAL["stone"]),
            "iron-ore": (PAL["iron_dark"], PAL["iron_hi"]),
            "copper-ore": (PAL["copper"], PAL["copper_hi"]),
            "uranium-ore": (PAL["uranium_dark"], PAL["uranium_hi"]),
            "sulfur": (PAL["gold_dark"], PAL["yellow"]),
        }
        cm, ch = pal_map[name]
        for cx, cy, rx, ry, c in ((50, 74, 24, 20, cm), (78, 70, 22, 18, cm), (62, 52, 22, 20, ch)):
            d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=_rgba(c))
        return _finalize_icon(im)
    if name in ("uranium-235", "uranium-238", "nuclear-fuel"):
        glow = PAL["uranium_hi"] if "235" in name or "fuel" in name else (112, 168, 96)
        d.rounded_rectangle((36, 22, 92, 106), radius=14, fill=_rgba(PAL["slate"]))
        d.rounded_rectangle((46, 32, 82, 96), radius=8, fill=_rgba(glow))
        return _finalize_icon(im)
    if name in ("solid-fuel", "rocket-fuel"):
        c_f = PAL["orange"] if "rocket" in name else PAL["coal_hi"]
        d.rounded_rectangle((34, 28, 94, 100), radius=10, fill=_rgba(c_f))
        d.ellipse((48, 46, 80, 82), fill=_rgba(PAL["gold"]))
        return _finalize_icon(im)
    if name == "raw-fish":
        d.ellipse((28, 44, 92, 86), fill=_rgba(PAL["orange"]))
        d.polygon([(86, 64), (108, 42), (108, 86)], fill=_rgba(PAL["copper"]))
        d.ellipse((38, 54, 48, 64), fill=_rgba(PAL["white"]))
        return _finalize_icon(im)
    if name == "coin":
        d.ellipse((24, 24, 104, 104), fill=_rgba(PAL["gold_dark"]))
        d.ellipse((28, 28, 100, 100), fill=_rgba(PAL["gold"]))
        d.ellipse((38, 38, 90, 90), outline=_rgba(PAL["brass_hi"]), width=5)
        return _finalize_icon(im)
    if name == "cliff-explosives":
        d.rounded_rectangle((38, 24, 90, 104), radius=10, fill=_rgba(PAL["red"]))
        d.rectangle((38, 48, 90, 60), fill=_rgba(PAL["gold"]))
        d.arc((54, 10, 86, 34), start=180, end=330, fill=_rgba(PAL["cream"]), width=5)
        return _finalize_icon(im)
    if name in ("fast-loader", "express-loader", "turbo-loader", "linked-belt"):
        c = PAL["red"] if "fast" in name else (PAL["blue"] if "express" in name else (PAL["green"] if "turbo" in name else PAL["purple"]))
        d.rounded_rectangle((24, 34, 104, 94), radius=10, fill=_rgba(PAL["slate"]))
        d.rounded_rectangle((32, 42, 96, 86), radius=6, fill=_rgba(c))
        d.polygon([(52, 50), (80, 64), (52, 78)], fill=_rgba(PAL["white"]))
        return _finalize_icon(im)
    if name in ("linked-chest", "infinity-chest", "bottomless-chest", "proxy-container"):
        c = PAL["purple"] if "infinity" in name or "linked" in name else PAL["brass"]
        d.rounded_rectangle((28, 34, 100, 96), radius=10, fill=_rgba(c))
        d.rectangle((28, 52, 100, 62), fill=_rgba(PAL["slate_dark"]))
        d.ellipse((54, 48, 74, 68), fill=_rgba(PAL["gold"]))
        return _finalize_icon(im)
    if name in ("infinity-pipe", "heat-interface", "burner-generator", "electric-energy-interface"):
        c = PAL["purple"] if "infinity" in name else (PAL["orange"] if "heat" in name or "burner" in name else PAL["blue"])
        d.rounded_rectangle((28, 28, 100, 100), radius=14, fill=_rgba(c))
        d.ellipse((44, 44, 84, 84), fill=_rgba(PAL["gold"]))
        return _finalize_icon(im)
    if name in ("space-platform-starter-pack", "rocket-part", "capture-robot-rocket"):
        d.polygon([(64, 16), (86, 52), (86, 94), (42, 94), (42, 52)], fill=_rgba(PAL["cream"]))
        d.polygon([(64, 16), (82, 44), (46, 44)], fill=_rgba(PAL["red"]))
        d.polygon([(42, 74), (24, 102), (42, 96)], fill=_rgba(PAL["blue"]))
        d.polygon([(86, 74), (104, 102), (86, 96)], fill=_rgba(PAL["blue"]))
        return _finalize_icon(im)
    if name in ("simple-entity-with-force", "simple-entity-with-owner", "item-unknown", "no-item"):
        d.rounded_rectangle((26, 26, 102, 102), radius=14, fill=_rgba(PAL["steel_dark"]))
        d.text((64, 64), "?" if "unknown" in name else "□", fill=_rgba(PAL["white"]), font=FONT_BIG, anchor="mm")
        return _finalize_icon(im)
    if name.startswith("parameter-"):
        n_str = name.split("-")[-1]
        d.rounded_rectangle((24, 24, 104, 104), radius=16, fill=_rgba(PAL["blue"]))
        d.text((64, 64), n_str, fill=_rgba(PAL["white"]), font=FONT_BIG, anchor="mm")
        return _finalize_icon(im)

    return None


def _draw_signal_icon(name):
    im = _new_canvas()
    d = ImageDraw.Draw(im)
    # Signal badge tile
    bg = PAL["slate"]
    fg = PAL["cream"]
    if name.startswith("signal-"):
        tag = name[7:]
        color_signals = {
            "red": PAL["red"], "green": PAL["green"], "blue": PAL["blue"], "yellow": PAL["yellow"],
            "pink": PAL["pink"], "cyan": PAL["cyan"], "white": PAL["white"], "grey": PAL["steel"],
            "black": PAL["slate_dark"],
        }
        if tag in color_signals:
            d.ellipse((24, 24, 104, 104), fill=_rgba(color_signals[tag]))
            d.ellipse((38, 36, 58, 56), fill=_rgba(PAL["white"], 150))
            return _finalize_icon(im)
        sym_chars = {"everything": ("*", PAL["green"]), "anything": ("A?", PAL["purple"]), "each": ("E+", PAL["yellow"]),
                     "info": ("i", PAL["blue"]), "alert": ("!", PAL["red"])}
        if tag in sym_chars:
            ch, col = sym_chars[tag]
            d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(bg))
            d.text((64, 64), ch, fill=_rgba(col), font=FONT_BIG if len(ch) == 1 else FONT_MED, anchor="mm")
            return _finalize_icon(im)
        if tag == "check":
            d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(PAL["green"]))
            d.line([(38, 66), (56, 86), (92, 42)], fill=_rgba(PAL["white"]), width=13)
            return _finalize_icon(im)
        if tag == "deny":
            d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(PAL["red"]))
            d.line([(40, 40), (88, 88)], fill=_rgba(PAL["white"]), width=12)
            d.line([(88, 40), (40, 88)], fill=_rgba(PAL["white"]), width=12)
            return _finalize_icon(im)
        if tag in ("sun", "moon", "star", "heart", "lightning", "fire", "clock", "lock", "unlock", "skull"):
            d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(bg))
            if tag == "sun":
                d.ellipse((42, 42, 86, 86), fill=_rgba(PAL["gold"]))
            elif tag == "moon":
                d.ellipse((36, 36, 92, 92), fill=_rgba(PAL["blue"]))
                d.ellipse((52, 34, 98, 80), fill=_rgba(bg))
            elif tag == "heart":
                d.ellipse((34, 38, 66, 70), fill=_rgba(PAL["pink"]))
                d.ellipse((62, 38, 94, 70), fill=_rgba(PAL["pink"]))
                d.polygon([(36, 58), (92, 58), (64, 94)], fill=_rgba(PAL["pink"]))
            elif tag == "lightning":
                d.polygon([(70, 28), (44, 68), (62, 68), (54, 100), (84, 58), (66, 58)], fill=_rgba(PAL["yellow"]))
            elif tag == "fire":
                d.ellipse((40, 52, 88, 96), fill=_rgba(PAL["orange"]))
                d.polygon([(64, 28), (86, 68), (42, 68)], fill=_rgba(PAL["orange"]))
                d.ellipse((52, 66, 76, 90), fill=_rgba(PAL["yellow"]))
            elif tag == "clock":
                d.ellipse((34, 34, 94, 94), outline=_rgba(PAL["cream"]), width=8)
                d.line([(64, 64), (64, 44)], fill=_rgba(PAL["cream"]), width=6)
                d.line([(64, 64), (80, 72)], fill=_rgba(PAL["cream"]), width=6)
            elif tag in ("lock", "unlock"):
                c_l = PAL["gold"] if tag == "lock" else PAL["green"]
                d.arc((44, 30, 84, 66), start=180 if tag == "lock" else 210, end=360, fill=_rgba(PAL["steel_hi"]), width=8)
                d.rounded_rectangle((38, 54, 90, 94), radius=8, fill=_rgba(c_l))
            elif tag == "star":
                pts = []
                for k in range(10):
                    a = math.radians(-90 + k * 36)
                    r = 34 if k % 2 == 0 else 15
                    pts.append((64 + math.cos(a) * r, 64 + math.sin(a) * r))
                d.polygon(pts, fill=_rgba(PAL["gold"]))
            else:  # skull
                d.ellipse((38, 34, 90, 80), fill=_rgba(PAL["cream"]))
                d.rectangle((48, 72, 80, 92), fill=_rgba(PAL["cream"]))
                d.ellipse((46, 48, 58, 60), fill=_rgba(bg))
                d.ellipse((70, 48, 82, 60), fill=_rgba(bg))
            return _finalize_icon(im)
        txt = tag[:2] if len(tag) <= 2 else tag[0].upper()
        d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(bg))
        d.rounded_rectangle((26, 26, 102, 102), radius=14, outline=_rgba(PAL["brass"]), width=3)
        d.text((64, 64), txt, fill=_rgba(fg), font=FONT_BIG if len(txt) == 1 else FONT_MED, anchor="mm")
        return _finalize_icon(im)

    d.rounded_rectangle((20, 20, 108, 108), radius=18, fill=_rgba(bg))
    if "arrow" in name:
        ang = {
            "up-arrow": -90, "down-arrow": 90, "left-arrow": 180, "right-arrow": 0,
            "up-right-arrow": -45, "up-left-arrow": -135, "down-right-arrow": 45, "down-left-arrow": 135,
        }.get(name, 0)
        rad = math.radians(ang)
        c, s = math.cos(rad), math.sin(rad)
        raw_pts = [(30, 0), (4, -24), (4, -10), (-26, -10), (-26, 10), (4, 10), (4, 24)]
        pts = [(64 + x * c - y * s, 64 + x * s + y * c) for x, y in raw_pts]
        d.polygon(pts, fill=_rgba(PAL["gold"]))
    elif name.startswith("shape-"):
        if "circle" in name:
            d.ellipse((34, 34, 94, 94), fill=_rgba(PAL["cyan"]))
        elif "cross" in name and "diagonal" in name:
            d.line([(36, 36), (92, 92)], fill=_rgba(PAL["cyan"]), width=14)
            d.line([(92, 36), (36, 92)], fill=_rgba(PAL["cyan"]), width=14)
        elif "cross" in name:
            d.line([(64, 32), (64, 96)], fill=_rgba(PAL["cyan"]), width=14)
            d.line([(32, 64), (96, 64)], fill=_rgba(PAL["cyan"]), width=14)
        elif "horizontal" in name:
            d.line([(30, 64), (98, 64)], fill=_rgba(PAL["cyan"]), width=14)
        elif "vertical" in name:
            d.line([(64, 30), (64, 98)], fill=_rgba(PAL["cyan"]), width=14)
        elif "diagonal" in name:
            pts = (36, 92, 92, 36) if "2" in name else (36, 36, 92, 92)
            d.line([(pts[0], pts[1]), (pts[2], pts[3])], fill=_rgba(PAL["cyan"]), width=14)
        else:
            d.arc((36, 36, 92, 92), start=0, end=270, fill=_rgba(PAL["cyan"]), width=12)
    else:
        d.text((64, 64), name[:3].upper(), fill=_rgba(fg), font=FONT_SMALL, anchor="mm")
    return _finalize_icon(im)


def _draw_group_icon(group):
    im = _new_canvas()
    d = ImageDraw.Draw(im)
    if group in ("combat", "military"):
        _draw_gun(d, PAL["red"], PAL["steel_hi"], heavy=True)
    elif group == "logistics":
        d.rounded_rectangle((28, 34, 100, 94), radius=10, fill=_rgba(PAL["yellow"]))
        d.polygon([(46, 50), (64, 38), (82, 50), (74, 50), (74, 82), (54, 82), (54, 50)], fill=_rgba(PAL["slate_dark"]))
    elif group == "production":
        _draw_gear(d, PAL["orange"], PAL["brass_hi"], PAL["copper_dark"])
    elif group == "intermediate-products":
        _draw_circuit(d, PAL["green"], PAL["brass_hi"], PAL["copper"])
    elif group == "space":
        d.polygon([(64, 18), (86, 56), (82, 96), (46, 96), (42, 56)], fill=_rgba(PAL["cream"]))
        d.polygon([(64, 18), (82, 46), (46, 46)], fill=_rgba(PAL["blue"]))
    elif group == "signals":
        d.rounded_rectangle((24, 24, 104, 104), radius=14, fill=_rgba(PAL["blue"]))
        d.text((64, 64), "01", fill=_rgba(PAL["white"]), font=FONT_MED, anchor="mm")
    elif group == "fluids":
        return _draw_fluid_icon("water")
    elif group == "environment":
        d.ellipse((32, 26, 96, 84), fill=_rgba(PAL["green"]))
        d.rectangle((56, 72, 72, 108), fill=_rgba(PAL["wood"]))
    elif group == "enemies":
        d.ellipse((28, 32, 100, 96), fill=_rgba(PAL["red"]))
        d.ellipse((44, 52, 56, 64), fill=_rgba(PAL["yellow"]))
        d.ellipse((72, 52, 84, 64), fill=_rgba(PAL["yellow"]))
    elif group == "effects":
        d.ellipse((32, 32, 96, 96), fill=_rgba(PAL["purple"]))
        d.text((64, 64), "★", fill=_rgba(PAL["yellow"]), font=FONT_BIG, anchor="mm")
    else:
        d.rounded_rectangle((24, 24, 104, 104), radius=14, fill=_rgba(PAL["brass"]))
        d.text((64, 64), "...", fill=_rgba(PAL["slate_dark"]), font=FONT_BIG, anchor="mm")
    return _finalize_icon(im)


def _compose_recycling_icon(base_png_path):
    """Wrap miniature base Cozy icon inside bright Cozy recycling arrows."""
    im = Image.new("RGBA", (OUT_SIZE, OUT_SIZE), (0, 0, 0, 0))
    if base_png_path and os.path.isfile(base_png_path):
        mini = Image.open(base_png_path).convert("RGBA").resize((38, 38), Image.Resampling.LANCZOS)
        im.paste(mini, (13, 13), mini)
    ring = _new_canvas()
    d = ImageDraw.Draw(ring)
    d.arc((10, 10, 118, 118), start=25, end=155, fill=_rgba(PAL["green"]), width=11)
    d.arc((10, 10, 118, 118), start=205, end=335, fill=_rgba(PAL["green"]), width=11)
    d.polygon([(20, 44), (36, 26), (40, 48)], fill=_rgba(PAL["green"]))
    d.polygon([(108, 84), (92, 102), (88, 80)], fill=_rgba(PAL["green"]))
    ring64 = _finalize_icon(ring, add_outline=True, add_shadow=False)
    im.alpha_composite(ring64)
    return im


def _draw_unique_recipe_icon(name):
    """Build Cozy recipe icon from process theme (casting, oil, asteroid, barrel, nutrient, etc.)."""
    if name.startswith("empty-") and name.endswith("-barrel"):
        fl = name[6:-7]
        im = _new_canvas()
        d = ImageDraw.Draw(im)
        cm, ch = FLUID_COLORS.get(fl, (PAL["blue"], PAL["cream"]))
        _draw_barrel(d, cm, ch)
        d.ellipse((68, 68, 112, 112), fill=_rgba(cm))
        d.polygon([(90, 44), (108, 76), (72, 76)], fill=_rgba(cm))
        d.ellipse((80, 80, 92, 94), fill=_rgba(ch))
        return _finalize_icon(im)

    im = _new_canvas()
    d = ImageDraw.Draw(im)
    if "oil" in name or "coal-liquefaction" in name or "solid-fuel" in name or "rocket-fuel" in name:
        c = FLUID_COLORS["heavy-oil"][0] if "heavy" in name else (FLUID_COLORS["light-oil"][0] if "light" in name else PAL["purple"])
        d.ellipse((24, 52, 66, 98), fill=_rgba(c))
        d.polygon([(45, 22), (64, 62), (26, 62)], fill=_rgba(c))
        d.ellipse((62, 54, 104, 102), fill=_rgba(FLUID_COLORS["petroleum-gas"][0]))
        d.polygon([(83, 26), (102, 66), (64, 66)], fill=_rgba(FLUID_COLORS["petroleum-gas"][0]))
    elif "casting" in name or "molten" in name:
        cm = PAL["copper"] if "copper" in name else (PAL["steel"] if "steel" in name else PAL["iron"])
        d.polygon([(36, 22), (78, 22), (86, 62), (28, 62)], fill=_rgba(PAL["orange"]))
        _poly_plate(d, [(32, 70), (96, 70), (104, 100), (24, 100)], cm, PAL["steel_hi"], PAL["slate"])
    elif "asteroid" in name:
        c = PAL["coal_hi"] if "carbonic" in name else (PAL["iron"] if "metallic" in name else PAL["blue"])
        d.ellipse((24, 28, 86, 86), fill=_rgba(c))
        d.ellipse((62, 52, 104, 98), fill=_rgba(PAL["stone"]))
    elif "uranium" in name or "kovarex" in name or "nuclear" in name:
        d.ellipse((26, 40, 74, 88), fill=_rgba(PAL["uranium_dark"]))
        d.ellipse((54, 40, 102, 88), fill=_rgba(PAL["uranium_hi"]))
    elif "nutrients" in name or "bio" in name or "yumako" in name or "jellynut" in name or "fish-breeding" in name:
        c = PAL["pink"] if "jelly" in name else (PAL["green"] if "bio" in name or "yumako" in name else PAL["orange"])
        d.ellipse((26, 28, 102, 100), fill=_rgba(c))
        d.ellipse((46, 46, 82, 82), fill=_rgba(PAL["cream"]))
    else:
        c1 = FLUID_COLORS.get(name.split("-")[0], (PAL["cyan"], PAL["white"]))[0]
        d.ellipse((24, 34, 78, 90), fill=_rgba(c1))
        d.ellipse((52, 42, 104, 94), fill=_rgba(PAL["gold"]))
    return _finalize_icon(im)


# ---------------------------------------------------------------------------
# Worker Entrypoints & Orchestrator
# ---------------------------------------------------------------------------

def _render_job(job):
    src_glb, dst_png, elev = job
    img = render_glb_icon(src_glb, elev_deg=elev)
    _save_icon(img, dst_png)
    return dst_png


def build_all_cozy_icons(workers=None):
    with open(ICONS_JSON, encoding="utf-8") as f:
        ij = json.load(f)

    os.makedirs(ICONS_DIR, exist_ok=True)
    items = sorted(ij.get("item", {}).keys())
    fluids = sorted(ij.get("fluid", {}).keys())
    recipes = sorted(ij.get("recipe", {}).keys())
    signals = sorted(ij.get("virtual-signal", {}).keys())
    entities = sorted(ij.get("entity", {}).keys())

    render_jobs = []
    item_count = 0

    # 1. All 342 items: crisp vector Cozy graphic first, else Cozy 3D GLB miniature
    for name in items:
        dst = os.path.join(ICONS_DIR, "item", f"{name}.png")
        vec = draw_vector_item_icon(name)
        if vec is not None:
            _save_icon(vec, dst)
            item_count += 1
        else:
            ent_glb = os.path.join(COZY_DIR, f"{name}.glb")
            itm_glb = os.path.join(COZY_ITEMS_DIR, f"{name}.glb")
            if os.path.isfile(ent_glb):
                render_jobs.append((ent_glb, dst, 34.0))
                item_count += 1
            elif os.path.isfile(itm_glb):
                render_jobs.append((itm_glb, dst, 46.0))
                item_count += 1
            else:
                # Fallback cozy emblem so zero items are missing
                _save_icon(_draw_signal_icon("signal-" + name[:1].upper()), dst)
                item_count += 1

    # 2. All entities in icons.json that have a Cozy GLB (for hover tooltips & Factoriopedia)
    ent_count = 0
    for name in entities:
        ent_glb = os.path.join(COZY_DIR, f"{name}.glb")
        if os.path.isfile(ent_glb):
            dst = os.path.join(ICONS_DIR, "entity", f"{name}.png")
            render_jobs.append((ent_glb, dst, 34.0))
            ent_count += 1

    # 3. All 33 fluids
    fluid_count = 0
    for name in fluids:
        dst = os.path.join(ICONS_DIR, "fluid", f"{name}.png")
        _save_icon(_draw_fluid_icon(name), dst)
        fluid_count += 1

    # 4. All 155 virtual signals
    sig_count = 0
    for name in signals:
        dst = os.path.join(ICONS_DIR, "virtual-signal", f"{name}.png")
        _save_icon(_draw_signal_icon(name), dst)
        sig_count += 1

    # 5. All 11 crafting item-group tabs (+ military alias)
    group_names = (
        "logistics", "production", "intermediate-products", "space", "combat",
        "military", "signals", "fluids", "environment", "enemies", "other", "effects",
    )
    for g in group_names:
        _save_icon(_draw_group_icon(g), os.path.join(ICONS_DIR, "item-group", f"{g}.png"))

    # Execute 3D renders in parallel BEFORE composing recycling/recipe overlays
    max_w = workers or min(os.cpu_count() or 4, 12)
    with concurrent.futures.ProcessPoolExecutor(max_workers=max_w) as pool:
        list(pool.map(_render_job, render_jobs, chunksize=8))

    # 6. All 394 recipes (copy matching item/fluid icon, compose -recycling, or draw unique process icon)
    rec_count = 0
    for name in recipes:
        dst = os.path.join(ICONS_DIR, "recipe", f"{name}.png")
        if name.endswith("-recycling"):
            base = name[:-10]
            base_png = os.path.join(ICONS_DIR, "item", f"{base}.png")
            if not os.path.isfile(base_png):
                base_png = os.path.join(ICONS_DIR, "fluid", f"{base}.png")
            _save_icon(_compose_recycling_icon(base_png), dst)
        else:
            itm_png = os.path.join(ICONS_DIR, "item", f"{name}.png")
            fl_png = os.path.join(ICONS_DIR, "fluid", f"{name}.png")
            if os.path.isfile(itm_png):
                _save_icon(Image.open(itm_png), dst)
            elif os.path.isfile(fl_png):
                _save_icon(Image.open(fl_png), dst)
            else:
                _save_icon(_draw_unique_recipe_icon(name), dst)
        rec_count += 1

    return {
        "items": item_count,
        "entities": ent_count,
        "fluids": fluid_count,
        "signals": sig_count,
        "recipes": rec_count,
        "groups": len(group_names),
        "rendered_3d": len(render_jobs),
    }


def main():
    counts = build_all_cozy_icons()
    print(
        "Built Cozy UI icons at %s: %d items, %d fluids, %d recipes, %d signals, %d groups, %d entity renders (%d 3D renders total)."
        % (
            ICONS_DIR,
            counts["items"],
            counts["fluids"],
            counts["recipes"],
            counts["signals"],
            counts["groups"],
            counts["entities"],
            counts["rendered_3d"],
        )
    )


if __name__ == "__main__":
    main()
