#!/usr/bin/env python3
"""Build the Cozy pack into models/Cozy/: tiles, decoratives, icons, and the models (cozy_detail.py).

Pure Python + numpy + Pillow (no Blender required).

Usage:
    .venv/Scripts/python.exe tools/models/stylized/build_cozy_pack.py
"""

import json
import math
import os
import struct
import sys

import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
PLACEHOLDERS_DIR = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")
OUT_DIR = os.path.join(REPO, "models", "Cozy")
TILES_DIR = os.path.join(OUT_DIR, "tiles")
DECORS_DIR = os.path.join(OUT_DIR, "decoratives")
OUT_ITEMS_DIR = os.path.join(OUT_DIR, "items")

GENERATOR = "Zenith tools/models/stylized/build_cozy_pack.py"

PACK_JSON = {
    "name": "Cozy",
    "short_name": "Cozy",
    "version": "1.1.1",
    "author": "Zenith contributors",
    "licence": "GPL-3.0",
    "homepage": "https://github.com/Zenith-3D-Team/Zenith-Cozy-Shaders",
    "shading": "pbr",
    "look": "cozy-shaders/cozy",
    "belt_item_height": 0.16,  # the belts' surface (cozy_belts.TOP), not their rails' top
    "description": "Cozy storybook pack: every Zenith building, creature and item in clean colours with soft edges and readable detail, pastel tiles, wildflowers, leafy trees and mossy rocks.",
    "decoratives": {
        "cracked-mud*": {"hide": True},
        "dark-mud*": {"hide": True},
        "decal*": {"hide": True},
        "muddy*": {"hide": True},
        "enemy-decal*": {"hide": True},
        "biter-decal*": {"hide": True},
    },
}

NATURE_STEMS = (
    "tree-01",
    "tree-02",
    "tree-02-red",
    "tree-03",
    "tree-04",
    "tree-05",
    "tree-06",
    "tree-06-brown",
    "tree-07",
    "tree-08",
    "tree-08-brown",
    "tree-08-red",
    "tree-09",
    "tree-09-brown",
    "tree-09-red",
    "big-rock",
    "huge-rock",
    "big-sand-rock",
)

# 12 essential starter/logistics entities missing from GPL placeholders/
MISSING_STARTER_HEROES = (
    "stone-furnace",
    "steel-furnace",
    "electric-mining-drill",
    "small-electric-pole",
    "wooden-chest",
    "iron-chest",
    "steel-chest",
    "passive-provider-chest",
    "active-provider-chest",
    "storage-chest",
    "buffer-chest",
    "requester-chest",
)


# ---------------------------------------------------------------------------
# Color & math helpers
# ---------------------------------------------------------------------------

def _srgb_to_lin_scalar(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def hex_to_srgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def hex_to_linear(h):
    return [_srgb_to_lin_scalar(c) for c in hex_to_srgb(h)]


# ---------------------------------------------------------------------------
# Seamless 2D periodic noise & brushstroke helpers (tiles: 256x256)
# ---------------------------------------------------------------------------

def _periodic_value_noise(size, period, seed):
    rng = np.random.default_rng(seed)
    grid = rng.random((period, period), dtype=np.float32)
    coords = np.arange(size, dtype=np.float32) * (period / float(size))
    xi = np.floor(coords).astype(np.int32)
    xf = coords - xi
    u = xf * xf * (3.0 - 2.0 * xf)
    x0 = xi % period
    x1 = (xi + 1) % period

    g00 = grid[np.ix_(x0, x0)]
    g10 = grid[np.ix_(x0, x1)]
    g01 = grid[np.ix_(x1, x0)]
    g11 = grid[np.ix_(x1, x1)]

    ux = u[None, :]
    uy = u[:, None]
    nx0 = g00 + (g10 - g00) * ux
    nx1 = g01 + (g11 - g01) * ux
    return nx0 + (nx1 - nx0) * uy


def periodic_fbm(size, octaves, seed):
    acc = np.zeros((size, size), dtype=np.float32)
    amp = 1.0
    norm = 0.0
    for i, period in enumerate(octaves):
        acc += amp * _periodic_value_noise(size, period, seed + i * 97)
        norm += amp
        amp *= 0.5
    return acc / max(norm, 1e-6)


def _draw_wrapped_ellipse(draw, size, cx, cy, rx, ry, angle_deg, color):
    """Draw an oriented soft-edged ellipse wrapped toroidally on a size x size canvas."""
    stamp_r = int(max(rx, ry) * 1.8) + 4
    w = stamp_r * 2 + 1
    stamp = Image.new("RGBA", (w, w), (0, 0, 0, 0))
    sd = ImageDraw.Draw(stamp)
    sd.ellipse((stamp_r - rx, stamp_r - ry, stamp_r + rx, stamp_r + ry), fill=color)
    if angle_deg != 0.0:
        stamp = stamp.rotate(angle_deg, resample=Image.Resampling.BILINEAR)
    for ox in (-size, 0, size):
        for oy in (-size, 0, size):
            px = int(round(cx - stamp_r + ox))
            py = int(round(cy - stamp_r + oy))
            if px + w < 0 or py + w < 0 or px >= size or py >= size:
                continue
            draw.alpha_composite(stamp, dest=(px, py))


def _save_tile(name, rgb_arr, rough_val=0.91, rough_noise=None):
    img = Image.fromarray(np.clip(rgb_arr, 0, 255).astype(np.uint8), mode="RGB")
    img.save(os.path.join(TILES_DIR, f"{name}.png"), format="PNG", optimize=True)

    size = rgb_arr.shape[0]
    if rough_noise is None:
        r_arr = np.full((size, size), int(round(rough_val * 255)), dtype=np.uint8)
    else:
        r_f = np.clip(rough_val + (rough_noise - 0.5) * 0.04, 0.84, 0.97)
        r_arr = (r_f * 255.0).astype(np.uint8)
    Image.fromarray(r_arr, mode="L").save(
        os.path.join(TILES_DIR, f"{name}-roughness.png"), format="PNG", optimize=True
    )


def _blend_palette(n_arr, c_low, c_mid, c_high):
    t = np.clip(n_arr, 0.0, 1.0)[..., None]
    low = np.array(c_low, dtype=np.float32)
    mid = np.array(c_mid, dtype=np.float32)
    high = np.array(c_high, dtype=np.float32)
    m1 = np.clip(t * 2.0, 0.0, 1.0)
    m2 = np.clip((t - 0.5) * 2.0, 0.0, 1.0)
    out = np.where(t < 0.5, low + (mid - low) * m1, mid + (high - mid) * m2)
    return out


def _build_grass_tile(name, seed, base_low, base_mid, base_high, stroke_colors):
    size = 256
    n_broad = periodic_fbm(size, (4, 8, 16), seed)
    n_fine = periodic_fbm(size, (16, 32), seed + 501)
    base = _blend_palette(n_broad * 0.72 + n_fine * 0.28, base_low, base_mid, base_high)

    canvas = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8), mode="RGB").convert("RGBA")
    rng = np.random.default_rng(seed + 1000)
    for _ in range(180):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        rx = float(rng.uniform(4.5, 11.0))
        ry = float(rng.uniform(1.8, 3.8))
        ang = float(rng.uniform(-35, 35))
        col = stroke_colors[int(rng.integers(0, len(stroke_colors)))]
        alpha = int(rng.integers(55, 115))
        _draw_wrapped_ellipse(canvas, size, cx, cy, rx, ry, ang, (*col, alpha))

    # Subtle clover-soft sun flecks (no dark mud speckles)
    for _ in range(45):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        r = float(rng.uniform(1.6, 3.2))
        col = stroke_colors[-1]
        _draw_wrapped_ellipse(canvas, size, cx, cy, r, r, 0.0, (*col, 70))

    arr = np.array(canvas.convert("RGB"), dtype=np.float32)
    _save_tile(name, arr, rough_val=0.92, rough_noise=n_fine)


def _build_dirt_tile(name, seed, c_low, c_mid, c_high, pebble_col):
    size = 256
    n_broad = periodic_fbm(size, (4, 8, 16), seed)
    n_fine = periodic_fbm(size, (16, 32, 64), seed + 313)
    base = _blend_palette(n_broad * 0.7 + n_fine * 0.3, c_low, c_mid, c_high)

    canvas = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8), mode="RGB").convert("RGBA")
    rng = np.random.default_rng(seed + 777)
    for _ in range(130):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        rx = float(rng.uniform(7.0, 18.0))
        ry = float(rng.uniform(2.5, 6.0))
        ang = float(rng.uniform(-18, 18))
        c = c_high if rng.random() > 0.45 else c_low
        _draw_wrapped_ellipse(canvas, size, cx, cy, rx, ry, ang, (*c, int(rng.integers(45, 95))))

    for _ in range(36):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        rx = float(rng.uniform(1.8, 3.8))
        ry = float(rng.uniform(1.4, 2.8))
        _draw_wrapped_ellipse(canvas, size, cx, cy, rx, ry, float(rng.uniform(0, 180)), (*pebble_col, 90))

    arr = np.array(canvas.convert("RGB"), dtype=np.float32)
    _save_tile(name, arr, rough_val=0.93, rough_noise=n_fine)


def _build_sand_tile(name, seed, c_low, c_mid, c_high):
    size = 256
    y_idx, x_idx = np.mgrid[0:size, 0:size].astype(np.float32)
    n_broad = periodic_fbm(size, (4, 8, 16), seed)
    n_fine = periodic_fbm(size, (16, 32), seed + 401)
    # Gentle periodic wind ripples
    phase = (x_idx * 0.5 + y_idx * 1.0) / size * math.tau * 4.0 + (n_broad - 0.5) * 2.2
    ripple = 0.5 + 0.5 * np.sin(phase)
    t = n_broad * 0.50 + ripple * 0.30 + n_fine * 0.20
    arr = _blend_palette(t, c_low, c_mid, c_high)
    _save_tile(name, arr, rough_val=0.90, rough_noise=n_fine)


def _build_stone_path_tile():
    size = 256
    cells = 6
    rng = np.random.default_rng(4242)
    pts_x = (np.arange(cells)[None, :] + rng.uniform(0.2, 0.8, (cells, cells))) * (size / cells)
    pts_y = (np.arange(cells)[:, None] + rng.uniform(0.2, 0.8, (cells, cells))) * (size / cells)
    tone_grid = rng.uniform(-12.0, 14.0, (cells, cells)).astype(np.float32)

    yg, xg = np.mgrid[0:size, 0:size].astype(np.float32)
    d1 = np.full((size, size), 1e9, dtype=np.float32)
    d2 = np.full((size, size), 1e9, dtype=np.float32)
    cell_tone = np.zeros((size, size), dtype=np.float32)

    for iy in range(cells):
        for ix in range(cells):
            px = pts_x[iy, ix]
            py = pts_y[iy, ix]
            dx = np.abs(xg - px)
            dx = np.minimum(dx, size - dx)
            dy = np.abs(yg - py)
            dy = np.minimum(dy, size - dy)
            dist = np.sqrt(dx * dx + dy * dy)
            mask1 = dist < d1
            d2 = np.where(mask1, d1, np.minimum(d2, dist))
            d1 = np.where(mask1, dist, d1)
            cell_tone = np.where(mask1, tone_grid[iy, ix], cell_tone)

    edge = d2 - d1
    n_fine = periodic_fbm(size, (8, 16, 32), 4300)
    edge_jit = edge + (n_fine - 0.5) * 2.5

    # Soft rounded cobblestone factor: 0 in mortar seams, 1 inside cobble dome
    stone_mask = np.clip((edge_jit - 3.6) / 4.2, 0.0, 1.0)
    dome = np.clip((edge_jit - 3.2) / 14.0, 0.0, 1.0) ** 0.55

    mortar_col = np.array([118.0, 132.0, 98.0], dtype=np.float32)  # calm mossy seam
    mortar_cream = np.array([154.0, 148.0, 136.0], dtype=np.float32)
    mortar = mortar_col * (0.45 + 0.55 * n_fine[..., None]) + mortar_cream * (0.55 - 0.55 * n_fine[..., None])

    stone_base = np.array([144.0, 140.0, 132.0], dtype=np.float32) + cell_tone[..., None] * 0.85
    stone_lit = stone_base * (0.90 + 0.14 * dome[..., None]) + (n_fine[..., None] - 0.5) * 8.0

    arr = mortar * (1.0 - stone_mask[..., None]) + stone_lit * stone_mask[..., None]
    _save_tile("stone-path", arr, rough_val=0.89, rough_noise=n_fine)


def _build_concrete_tile(name, seed, base_col, trim_col, seam_col, refined=False):
    size = 256
    grid_n = 4
    step = size // grid_n
    n_broad = periodic_fbm(size, (4, 8, 16), seed)
    n_fine = periodic_fbm(size, (16, 32), seed + 17)

    yg, xg = np.mgrid[0:size, 0:size]
    lx = xg % step
    ly = yg % step
    tx = (xg // step) % grid_n
    ty = (yg // step) % grid_n

    rng = np.random.default_rng(seed + 91)
    slab_var = rng.uniform(-5.0, 5.0, (grid_n, grid_n)).astype(np.float32)[ty, tx]

    arr = np.broadcast_to(np.array(base_col, dtype=np.float32), (size, size, 3)).copy()
    arr += slab_var[..., None] + (n_broad[..., None] - 0.5) * 10.0 + (n_fine[..., None] - 0.5) * 6.0

    border = np.minimum(np.minimum(lx, step - 1 - lx), np.minimum(ly, step - 1 - ly))
    if refined:
        trim_mask = (border >= 3) & (border <= 7)
        arr = np.where(trim_mask[..., None], np.array(trim_col, dtype=np.float32) + slab_var[..., None] * 0.5, arr)
    seam_mask = border <= 1
    bevel_mask = border == 2
    arr = np.where(bevel_mask[..., None], arr + 8.0, arr)
    arr = np.where(seam_mask[..., None], np.array(seam_col, dtype=np.float32), arr)
    _save_tile(name, arr, rough_val=0.88, rough_noise=n_fine)


def _build_hazard_tile(name, seed, slope_sign, refined=False):
    size = 256
    yg, xg = np.mgrid[0:size, 0:size].astype(np.float32)
    n_fine = periodic_fbm(size, (8, 16, 32), seed)

    # 4 full stripe periods across 256 px -> exact periodic wrap
    coord = (xg + slope_sign * yg) * (4.0 / size)
    frac = coord - np.floor(coord)
    # Soft anti-aliased stripe boundary
    stripe = np.clip((frac - 0.5) * 32.0 + 0.5, 0.0, 1.0)
    stripe = np.minimum(stripe, np.clip((1.0 - frac) * 32.0 + 0.5, 0.0, 1.0))

    butter = np.array([196.0, 164.0, 78.0], dtype=np.float32)
    charcoal = np.array([76.0, 72.0, 70.0], dtype=np.float32)
    arr = charcoal * (1.0 - stripe[..., None]) + butter * stripe[..., None]
    arr += (n_fine[..., None] - 0.5) * 8.0

    # Tile seams matching concrete
    step = 64
    lx = (xg.astype(np.int32)) % step
    ly = (yg.astype(np.int32)) % step
    border = np.minimum(np.minimum(lx, step - 1 - lx), np.minimum(ly, step - 1 - ly))
    if refined:
        trim_mask = (border >= 3) & (border <= 6)
        arr = np.where(trim_mask[..., None], arr * 0.90 + 14.0, arr)
    arr = np.where((border <= 1)[..., None], np.array([114.0, 108.0, 102.0], dtype=np.float32), arr)
    _save_tile(name, arr, rough_val=0.88, rough_noise=n_fine)


def _build_landfill_tile():
    size = 256
    n_broad = periodic_fbm(size, (4, 8, 16), 8080)
    n_fine = periodic_fbm(size, (16, 32, 64), 8099)
    arr = _blend_palette(
        n_broad * 0.65 + n_fine * 0.35,
        (150.0, 140.0, 120.0),
        (164.0, 154.0, 134.0),
        (176.0, 166.0, 146.0),
    )
    canvas = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), mode="RGB").convert("RGBA")
    rng = np.random.default_rng(8123)
    for _ in range(95):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        rx = float(rng.uniform(2.5, 5.5))
        ry = float(rng.uniform(2.0, 4.5))
        col = (178, 170, 150) if rng.random() > 0.45 else (142, 134, 116)
        _draw_wrapped_ellipse(canvas, size, cx, cy, rx, ry, float(rng.uniform(0, 180)), (*col, 95))
    out = np.array(canvas.convert("RGB"), dtype=np.float32)
    _save_tile("landfill", out, rough_val=0.92, rough_noise=n_fine)


def build_all_tiles():
    os.makedirs(TILES_DIR, exist_ok=True)
    grass_specs = [
        ("grass-1", 101, (76, 118, 68), (90, 134, 78), (106, 150, 90), [(70, 110, 62), (100, 144, 84), (114, 156, 96)]),
        ("grass-2", 202, (72, 113, 64), (86, 130, 74), (102, 146, 86), [(66, 106, 60), (96, 140, 80), (112, 152, 92)]),
        ("grass-3", 303, (78, 116, 74), (92, 132, 86), (108, 148, 98), [(72, 110, 68), (102, 142, 92), (116, 154, 104)]),
        ("grass-4", 404, (68, 110, 62), (82, 126, 72), (98, 142, 84), [(62, 104, 58), (92, 136, 78), (108, 148, 90)]),
    ]
    for spec in grass_specs:
        _build_grass_tile(*spec)

    dirt_specs = [
        ("dirt-1", 1101, (142, 112, 86), (156, 126, 98), (168, 138, 110), (176, 150, 124)),
        ("dirt-2", 1202, (138, 106, 80), (150, 120, 92), (162, 132, 104), (170, 144, 118)),
        ("dirt-3", 1303, (132, 100, 76), (146, 114, 88), (158, 126, 100), (166, 138, 112)),
        ("dirt-4", 1404, (148, 118, 92), (160, 132, 104), (172, 144, 116), (180, 154, 128)),
        ("dirt-5", 1505, (140, 106, 82), (154, 118, 94), (166, 132, 106), (174, 144, 120)),
        ("dirt-6", 1606, (132, 96, 74), (144, 110, 86), (156, 122, 98), (164, 134, 110)),
        ("dirt-7", 1707, (126, 94, 72), (138, 106, 84), (150, 118, 96), (160, 130, 108)),
        ("dry-dirt", 1808, (154, 128, 102), (166, 140, 114), (176, 152, 124), (182, 162, 136)),
    ]
    for spec in dirt_specs:
        _build_dirt_tile(*spec)

    sand_specs = [
        ("sand-1", 2101, (172, 156, 128), (182, 168, 140), (192, 178, 150)),
        ("sand-2", 2202, (166, 150, 122), (176, 162, 134), (186, 172, 144)),
        ("sand-3", 2303, (176, 162, 134), (186, 172, 144), (194, 182, 154)),
    ]
    for spec in sand_specs:
        _build_sand_tile(*spec)

    _build_stone_path_tile()
    _build_concrete_tile("concrete", 3101, (176, 170, 158), (164, 158, 148), (138, 132, 122), refined=False)
    _build_concrete_tile("refined-concrete", 3202, (160, 156, 150), (176, 172, 162), (128, 124, 116), refined=True)
    _build_hazard_tile("hazard-concrete-left", 3301, 1.0, refined=False)
    _build_hazard_tile("hazard-concrete-right", 3302, -1.0, refined=False)
    _build_hazard_tile("refined-hazard-concrete-left", 3303, 1.0, refined=True)
    _build_hazard_tile("refined-hazard-concrete-right", 3304, -1.0, refined=True)
    _build_landfill_tile()


# ---------------------------------------------------------------------------
# Crisp 128x128 RGBA decoratives (drawn 256x256 supersampled -> LANCZOS 128)
# ---------------------------------------------------------------------------

def _draw_blade(draw, bx, by, tip_x, tip_y, width, color):
    mx = (bx + tip_x) * 0.5 + (tip_y - by) * 0.10
    my = (by + tip_y) * 0.5 - (tip_x - bx) * 0.06
    dx = tip_x - bx
    dy = tip_y - by
    ln = max(math.hypot(dx, dy), 1e-4)
    nx, ny = -dy / ln * width, dx / ln * width
    poly = [
        (bx - nx, by - ny),
        (mx - nx * 0.55, my - ny * 0.55),
        (tip_x, tip_y),
        (mx + nx * 0.55, my + ny * 0.55),
        (bx + nx, by + ny),
    ]
    draw.polygon(poly, fill=color)


def _draw_flower(draw, cx, cy, petals, r_petal, petal_col, center_col):
    for i in range(petals):
        a = i * math.tau / petals
        px = cx + math.cos(a) * r_petal * 0.85
        py = cy + math.sin(a) * r_petal * 0.85
        draw.ellipse((px - r_petal * 0.65, py - r_petal * 0.65, px + r_petal * 0.65, py + r_petal * 0.65), fill=petal_col)
    rc = r_petal * 0.45
    draw.ellipse((cx - rc, cy - rc, cx + rc, cy + rc), fill=center_col)


def _draw_clover(draw, cx, cy, r_leaf, leaves, col, hi_col):
    for i in range(leaves):
        a = i * math.tau / leaves + 0.3
        lx = cx + math.cos(a) * r_leaf * 0.72
        ly = cy + math.sin(a) * r_leaf * 0.72
        draw.ellipse((lx - r_leaf * 0.62, ly - r_leaf * 0.62, lx + r_leaf * 0.62, ly + r_leaf * 0.62), fill=col)
        draw.ellipse((lx - r_leaf * 0.30, ly - r_leaf * 0.30, lx + r_leaf * 0.30, ly + r_leaf * 0.30), fill=hi_col)


def _draw_mushroom(draw, cx, cy, w, h, cap_col, stem_col, spot_col):
    sw = w * 0.28
    draw.rounded_rectangle((cx - sw, cy, cx + sw, cy + h * 0.65), radius=max(2, int(sw * 0.6)), fill=stem_col)
    draw.pieslice((cx - w, cy - h * 0.75, cx + w, cy + h * 0.45), start=180, end=360, fill=cap_col)
    sr = max(2.2, w * 0.14)
    for ox, oy in ((-0.42, -0.25), (0.05, -0.45), (0.45, -0.20)):
        sx, sy = cx + ox * w, cy + oy * h
        draw.ellipse((sx - sr, sy - sr, sx + sr, sy + sr), fill=spot_col)


def _new_decor_canvas():
    return Image.new("RGBA", (256, 256), (0, 0, 0, 0))


def _save_decor(name, img256):
    img128 = img256.resize((128, 128), resample=Image.Resampling.LANCZOS)
    img128.save(os.path.join(DECORS_DIR, f"{name}.png"), format="PNG", optimize=True)


def _make_carpet_grass(name, seed, palette):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    for _ in range(52):
        ang = float(rng.uniform(0, math.tau))
        dist = float(rng.uniform(8, 92))
        bx = 128 + math.cos(ang) * dist
        by = 128 + math.sin(ang) * dist
        b_ang = float(rng.uniform(-math.pi * 0.85, -math.pi * 0.15))
        length = float(rng.uniform(22, 46))
        tx = bx + math.cos(b_ang) * length
        ty = by + math.sin(b_ang) * length
        col = palette[int(rng.integers(0, len(palette)))]
        _draw_blade(d, bx, by, tx, ty, float(rng.uniform(3.5, 6.0)), (*col, 235))
    for _ in range(10):
        cx = float(rng.uniform(44, 212))
        cy = float(rng.uniform(44, 212))
        _draw_clover(d, cx, cy, float(rng.uniform(8, 13)), 3, (*palette[1], 235), (*palette[-1], 235))
    _save_decor(name, img)


def _make_tuft_grass(name, seed, blades, spread_x, height, palette):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    for i in range(blades):
        t = (i / max(blades - 1, 1)) - 0.5
        bx = 128 + t * spread_x * 0.45 + float(rng.uniform(-8, 8))
        by = 196 + float(rng.uniform(-10, 10))
        tx = 128 + t * spread_x * 1.45 + float(rng.uniform(-14, 14))
        ty = by - height * float(rng.uniform(0.65, 1.05))
        col = palette[int(rng.integers(0, len(palette)))]
        _draw_blade(d, bx, by, tx, ty, float(rng.uniform(4.5, 7.5)), (*col, 248))
    _save_decor(name, img)


def _make_bush_mini(name):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    for cx, cy, rx, ry, col in [
        (92, 148, 52, 42, (74, 118, 66, 245)),
        (164, 148, 52, 42, (74, 118, 66, 245)),
        (128, 120, 62, 54, (88, 134, 76, 250)),
        (114, 106, 40, 34, (104, 150, 88, 250)),
        (146, 112, 36, 30, (112, 158, 94, 248)),
    ]:
        d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=col)
    for fx, fy in ((104, 108), (144, 100), (130, 134), (88, 140), (166, 138)):
        _draw_flower(d, fx, fy, 5, 7.5, (238, 230, 214, 250), (222, 182, 78, 255))
    _save_decor(name, img)


def _make_rosette(name, leaves, r_len, r_wid, col_base, col_tip, accent=None):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    for ring, scale, offset in ((leaves, 1.0, 0.0), (max(5, leaves - 2), 0.65, 0.38)):
        for i in range(ring):
            a = i * math.tau / ring + offset
            tx = 128 + math.cos(a) * r_len * scale
            ty = 128 + math.sin(a) * r_len * scale
            col = col_base if scale > 0.8 else col_tip
            _draw_blade(d, 128, 128, tx, ty, r_wid * scale, (*col, 248))
    if accent is not None:
        d.ellipse((116, 116, 140, 140), fill=(*accent, 255))
    _save_decor(name, img)


def _make_wildflower_patch(name, seed, flower_cnt, petal_col, center_col, leaf_col, mini=False):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    scale = 0.72 if mini else 1.0
    for _ in range(12 if mini else 22):
        cx = 128 + float(rng.uniform(-68, 68)) * scale
        cy = 128 + float(rng.uniform(-68, 68)) * scale
        _draw_clover(d, cx, cy, 12 * scale, 3, (*leaf_col, 240), (118, 160, 96, 240))
    for _ in range(flower_cnt):
        fx = 128 + float(rng.uniform(-64, 64)) * scale
        fy = 128 + float(rng.uniform(-64, 64)) * scale
        _draw_flower(d, fx, fy, 5, float(rng.uniform(11, 16)) * scale, (*petal_col, 252), (*center_col, 255))
    _save_decor(name, img)


def _make_mushroom_patch(name, seed, mini=False):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    scale = 0.72 if mini else 1.0
    for _ in range(10 if mini else 16):
        cx = 128 + float(rng.uniform(-64, 64)) * scale
        cy = 128 + float(rng.uniform(-44, 64)) * scale
        _draw_clover(d, cx, cy, 11 * scale, 3, (96, 136, 76, 235), (116, 154, 90, 235))
    spots = [(-26, 12, 22, 22), (24, 20, 18, 18), (0, -14, 26, 26)] if not mini else [(-14, 6, 16, 16), (16, 12, 14, 14)]
    for ox, oy, mw, mh in spots:
        cap = (182, 108, 78, 252) if rng.random() > 0.4 else (196, 140, 88, 252)
        _draw_mushroom(d, 128 + ox, 128 + oy, mw, mh, cap, (224, 212, 188, 255), (240, 234, 220, 250))
    _save_decor(name, img)


def _make_upright_fuchsia_pita():
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    # Anchored at bottom center (128, 238) for upright "object" layer
    for ang, ln, w, col in [
        (-2.35, 92, 16, (80, 126, 86, 245)),
        (-0.78, 92, 16, (80, 126, 86, 245)),
        (-2.05, 112, 18, (94, 140, 94, 248)),
        (-1.08, 112, 18, (94, 140, 94, 248)),
        (-1.82, 134, 19, (186, 98, 148, 252)),
        (-1.32, 134, 19, (186, 98, 148, 252)),
        (-1.57, 154, 20, (210, 130, 178, 255)),
    ]:
        _draw_blade(d, 128, 236, 128 + math.cos(ang) * ln, 236 + math.sin(ang) * ln, w, col)
    _draw_flower(d, 128, 88, 6, 15, (224, 164, 200, 255), (228, 198, 104, 255))
    _save_decor("fuchsia-pita", img)


def _make_upright_garballo():
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    # Anchored at bottom center (128, 238)
    for ang, ln, w, col in [
        (-2.30, 96, 11, (70, 114, 62, 245)),
        (-0.84, 96, 11, (70, 114, 62, 245)),
        (-2.02, 132, 13, (86, 134, 74, 248)),
        (-1.12, 132, 13, (86, 134, 74, 248)),
        (-1.76, 158, 13, (102, 148, 86, 252)),
        (-1.38, 158, 13, (102, 148, 86, 252)),
        (-1.57, 172, 14, (114, 160, 96, 255)),
    ]:
        tx = 128 + math.cos(ang) * ln
        ty = 236 + math.sin(ang) * ln
        _draw_blade(d, 128, 236, tx, ty, w, col)
        d.ellipse((tx - 9, ty - 9, tx + 9, ty + 9), fill=(214, 194, 114, 245))
    _save_decor("garballo", img)


def build_all_decoratives():
    os.makedirs(DECORS_DIR, exist_ok=True)
    green_pal = [(70, 114, 62), (86, 132, 74), (102, 148, 86), (118, 162, 98)]
    brown_pal = [(134, 110, 68), (150, 124, 78), (166, 140, 92), (178, 154, 104)]

    _make_carpet_grass("green-carpet-grass", 5001, green_pal)
    _make_carpet_grass("brown-carpet-grass", 5002, brown_pal)
    _make_tuft_grass("green-hairy-grass", 5003, 18, 84, 118, green_pal)
    _make_tuft_grass("brown-hairy-grass", 5004, 18, 84, 114, brown_pal)
    _make_tuft_grass("green-small-grass", 5005, 10, 56, 78, green_pal)
    _make_bush_mini("green-bush-mini")
    _make_rosette("green-pita", 9, 86, 14, (86, 134, 86), (116, 160, 108), accent=(206, 192, 120))
    _make_rosette("green-pita-mini", 7, 58, 11, (90, 138, 88), (122, 164, 112), accent=(210, 196, 128))

    _make_wildflower_patch("red-asterisk", 5101, 6, (214, 102, 102), (224, 194, 92), (82, 130, 72), mini=False)
    _make_wildflower_patch("red-asterisk-mini", 5102, 4, (218, 112, 112), (224, 196, 98), (86, 136, 74), mini=True)
    _make_mushroom_patch("brown-asterisk", 5103, mini=False)
    _make_mushroom_patch("brown-asterisk-mini", 5104, mini=True)
    _make_wildflower_patch("green-asterisk", 5105, 6, (232, 226, 212), (222, 186, 84), (78, 128, 72), mini=False)
    _make_wildflower_patch("green-asterisk-mini", 5106, 4, (232, 226, 212), (222, 186, 84), (84, 134, 76), mini=True)

    _make_upright_fuchsia_pita()
    _make_upright_garballo()
    _make_rosette("green-croton", 10, 82, 16, (82, 130, 76), (148, 170, 92), accent=(206, 192, 104))
    _make_rosette("red-croton", 10, 82, 16, (174, 96, 98), (202, 134, 114), accent=(214, 180, 110))


# ---------------------------------------------------------------------------
# glTF 2.0 binary I/O and the base palette
# ---------------------------------------------------------------------------

def read_glb(path):
    with open(path, "rb") as f:
        data = f.read()
    magic, version, _length = struct.unpack_from("<4sII", data, 0)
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
        raise ValueError(f"{path}: no JSON chunk")
    return doc, bin_chunk


def write_glb(path, doc, bin_chunk):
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


class BinBuilder:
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
            np.dtype(np.uint8): 5121,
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


COZY_PALETTE = {
    "cream": ("#F3EDE1", 0.84, 0.00),
    "cream_warm": ("#E6DCC8", 0.85, 0.00),
    "stone": ("#C8BFAF", 0.88, 0.00),
    "stone_dark": ("#9E9384", 0.88, 0.00),
    "stone_light": ("#DED6C7", 0.86, 0.00),
    "terracotta": ("#D69276", 0.84, 0.00),
    "peach": ("#EBB59A", 0.83, 0.00),
    "sage": ("#8FB59B", 0.84, 0.00),
    "mint": ("#AED0B8", 0.82, 0.00),
    "mint_bright": ("#6EBD84", 0.82, 0.00),
    "sky": ("#8FB6D9", 0.82, 0.02),
    "sky_light": ("#B5D5EC", 0.78, 0.02),
    "sky_chest": ("#6BA8DB", 0.82, 0.02),
    "butter": ("#E9CC87", 0.82, 0.02),
    "yellow_soft": ("#E6C25E", 0.82, 0.02),
    "honey": ("#D8AE6E", 0.82, 0.02),
    "rose": ("#DF9BA4", 0.82, 0.00),
    "blush": ("#EBBAC1", 0.82, 0.00),
    "coral": ("#D96B66", 0.82, 0.00),
    "lavender": ("#A67AC9", 0.82, 0.00),
    "wood": ("#B88A60", 0.86, 0.00),
    "wood_dark": ("#916847", 0.88, 0.00),
    "slate_blue": ("#7D91A6", 0.82, 0.05),
    "slate_dark": ("#4F5B6B", 0.84, 0.05),
    "taupe": ("#7B7478", 0.84, 0.04),
    "taupe_dark": ("#4A4F5A", 0.86, 0.04),
    "steel_soft": ("#B6C2CC", 0.76, 0.08),
    "brass": ("#D8B172", 0.64, 0.10),
    "glass": ("#BCE2F2", 0.38, 0.04),
    "Glass": ("#BCE6F8", 0.25, 0.04),
    "belt_surface": ("#484E5A", 0.84, 0.04),
    "paint_character": ("#EA7D44", 0.82, 0.00),
    "coal_ore": ("#444B58", 0.88, 0.02),
    "coal_hi": ("#606A7B", 0.86, 0.04),
    "coal_dark": ("#2C313C", 0.88, 0.02),
    "iron_ore": ("#7C98B8", 0.80, 0.08),
    "iron_hi": ("#A8C2DE", 0.76, 0.10),
    "iron_dark": ("#52657A", 0.84, 0.06),
    "copper_ore": ("#DF7E4C", 0.80, 0.08),
    "copper_hi": ("#F2A86E", 0.76, 0.10),
    "copper_dark": ("#A35232", 0.84, 0.06),
    "sulfur_ore": ("#F4DA3E", 0.78, 0.02),
    "sulfur_hi": ("#FFF394", 0.74, 0.02),
    "sulfur_dark": ("#D4A424", 0.82, 0.02),
    "uranium_ore": ("#76D658", 0.80, 0.02),
    "uranium_glow": ("#A8F272", 0.55, 0.00),
    "calcite_main": ("#F0EAE0", 0.80, 0.00),
    "calcite_hi": ("#FFFFFF", 0.76, 0.00),
    "calcite_dark": ("#C8BFA8", 0.84, 0.00),
    "holmium_main": ("#DA6EA8", 0.76, 0.04),
    "holmium_hi": ("#F6AAD4", 0.72, 0.04),
    "holmium_dark": ("#7E4A6D", 0.84, 0.04),
    "tungsten_main": ("#5B616E", 0.76, 0.10),
    "tungsten_hi": ("#8D93A0", 0.72, 0.12),
    "tungsten_dark": ("#3D414A", 0.82, 0.08),
    "biosulfur_main": ("#DCE048", 0.78, 0.02),
    "biosulfur_hi": ("#F4F890", 0.74, 0.02),
    "biosulfur_dark": ("#8DA836", 0.82, 0.02),
    "lithium_main": ("#CBE4DA", 0.78, 0.04),
    "lithium_hi": ("#EAF7F2", 0.74, 0.04),
    "lithium_dark": ("#86AD9E", 0.82, 0.04),
    "ice_main": ("#98DCF6", 0.42, 0.02),
    "ice_hi": ("#DCF6FF", 0.34, 0.02),
    "ice_dark": ("#66B2D8", 0.48, 0.02),
    "flesh_biter": ("#B8866C", 0.84, 0.00),
    "flesh_leg": ("#7E5D52", 0.84, 0.00),
    "chitin_big": ("#D8C0A8", 0.76, 0.02),
    "biter_eyes": ("#FFE066", 0.28, 0.00),
    "biter_fangs": ("#F4EDE0", 0.74, 0.00),
    "biter_claws": ("#363A44", 0.80, 0.04),
    "hearth_glow": ("#FFB566", 0.55, 0.00),
    "sky_glow": ("#B0E6FF", 0.55, 0.00),
    "lamp_warm": ("#FFE9A8", 0.55, 0.00),
}

COZY_EMISSIVE = {
    "hearth_glow": [0.95, 0.52, 0.16],
    "sky_glow": [0.36, 0.74, 0.96],
    "lamp_warm": [0.85, 0.74, 0.36],
    "uranium_glow": [0.32, 0.74, 0.20],
    "biter_eyes": [0.32, 0.24, 0.06],
}


def _rot_mat(rx=0.0, ry=0.0, rz=0.0):
    cx, sx = math.cos(rx), math.sin(rx)
    cy, sy = math.cos(ry), math.sin(ry)
    cz, sz = math.cos(rz), math.sin(rz)
    mx = np.array([[1.0, 0.0, 0.0], [0.0, cx, -sx], [0.0, sx, cx]], dtype=np.float64)
    my = np.array([[cy, 0.0, sy], [0.0, 1.0, 0.0], [-sy, 0.0, cy]], dtype=np.float64)
    mz = np.array([[cz, -sz, 0.0], [sz, cz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64)
    return mz @ my @ mx


def _hero_path(name):
    return os.path.join(OUT_DIR, f"{name}.glb")


def worker_count(limit=12):
    """Processes to use: `--jobs=N` on the command line, else one a core up to `limit`."""
    for arg in sys.argv[1:]:
        if arg.startswith("--jobs="):
            return max(1, int(arg[len("--jobs="):]))
    return min(os.cpu_count() or 4, limit)


def _clean_old_glbs():
    for d in (OUT_DIR, OUT_ITEMS_DIR):
        if os.path.isdir(d):
            for fname in os.listdir(d):
                if fname.endswith(".glb") or fname.endswith(".glb.tmp"):
                    os.remove(os.path.join(d, fname))


def write_pack_json():
    os.makedirs(OUT_DIR, exist_ok=True)
    with open(os.path.join(OUT_DIR, "pack.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(PACK_JSON, f, indent="\t")
        f.write("\n")


def verify_cozy_pack():
    """Verify pack.json, tiles, decoratives, icons and the entity & item GLBs."""
    assert os.path.isfile(os.path.join(OUT_DIR, "pack.json")), "Missing pack.json"
    tile_pngs = [f for f in os.listdir(TILES_DIR) if f.endswith(".png") and not f.endswith("-roughness.png")]
    rough_pngs = [f for f in os.listdir(TILES_DIR) if f.endswith("-roughness.png")]
    assert len(tile_pngs) == 23, f"Expected 23 tiles, got {len(tile_pngs)}"
    assert len(rough_pngs) == 23, f"Expected 23 roughness maps, got {len(rough_pngs)}"
    for tf in tile_pngs + rough_pngs:
        with Image.open(os.path.join(TILES_DIR, tf)) as im:
            assert im.size == (256, 256), f"{tf}: expected 256x256, got {im.size}"
    decor_pngs = [f for f in os.listdir(DECORS_DIR) if f.endswith(".png")]
    assert len(decor_pngs) == 18, f"Expected 18 decoratives, got {len(decor_pngs)}"
    for df in decor_pngs:
        with Image.open(os.path.join(DECORS_DIR, df)) as im:
            assert im.size == (128, 128) and im.mode == "RGBA", f"{df}: expected 128x128 RGBA, got {im.size} {im.mode}"

    for stem in tuple(NATURE_STEMS) + tuple(MISSING_STARTER_HEROES):
        assert os.path.isfile(_hero_path(stem)), f"Missing Cozy GLB: {stem}.glb"

    ent_paths = [os.path.join(OUT_DIR, f) for f in os.listdir(OUT_DIR) if f.endswith(".glb")]
    item_paths = [os.path.join(OUT_ITEMS_DIR, f) for f in os.listdir(OUT_ITEMS_DIR) if f.endswith(".glb")]
    assert len(ent_paths) >= 480, f"Expected >= 480 entity GLBs, got {len(ent_paths)}"
    assert len(item_paths) == 217, f"Expected 217 item GLBs, got {len(item_paths)}"
    glb_paths = ent_paths + item_paths

    forbidden_leaf_prefixes = ("leafcard", "leaf-shadow", "leaf-0")
    for gp in glb_paths:
        with open(gp, "rb") as f:
            data = f.read()
        magic, version, length = struct.unpack_from("<4sII", data, 0)
        assert magic == b"glTF", f"{gp}: bad magic {magic!r}"
        assert version == 2, f"{gp}: bad version {version}"
        assert length == len(data), f"{gp}: header length {length} != file size {len(data)}"
        j_len, j_type = struct.unpack_from("<II", data, 12)
        assert j_type == 0x4E4F534A and j_len % 4 == 0, f"{gp}: bad JSON chunk"
        doc = json.loads(data[20:20 + j_len].decode("utf-8"))
        assert doc.get("meshes"), f"{gp}: no meshes"
        b_off = 20 + j_len
        b_len, b_type = struct.unpack_from("<II", data, b_off)
        assert b_type == 0x004E4942 and b_len % 4 == 0, f"{gp}: bad BIN chunk"
        assert b_off + 8 + b_len == len(data), f"{gp}: trailing bytes"

        for m in doc.get("materials", []):
            assert "normalTexture" not in m, f"{gp}: unexpected normalTexture on material {m.get('name')}"
            assert "occlusionTexture" not in m, f"{gp}: unexpected occlusionTexture on material {m.get('name')}"
            pbr = m.get("pbrMetallicRoughness", {})
            assert "metallicRoughnessTexture" not in pbr, f"{gp}: unexpected metallicRoughnessTexture on material {m.get('name')}"

        stem = os.path.basename(gp)[:-4]
        if stem.startswith("tree-"):
            for m in doc.get("materials", []):
                mn = m.get("name", "").lower()
                assert not mn.startswith(forbidden_leaf_prefixes), f"{gp}: forbidden leaf material {mn}"

    icons_dir = os.path.join(OUT_DIR, "icons")
    if os.path.isdir(icons_dir):
        item_ic = os.path.join(icons_dir, "item")
        fluid_ic = os.path.join(icons_dir, "fluid")
        if os.path.isdir(item_ic):
            cnt_i = sum(1 for f in os.listdir(item_ic) if f.endswith(".png"))
            assert cnt_i == 342, f"Expected 342 item icons, got {cnt_i}"
        if os.path.isdir(fluid_ic):
            cnt_f = sum(1 for f in os.listdir(fluid_ic) if f.endswith(".png"))
            assert cnt_f == 33, f"Expected 33 fluid icons, got {cnt_f}"

    return len(tile_pngs), len(decor_pngs), len(glb_paths)


def main():
    """`--jobs=N`: how many processes; `--skip-icons`: the icons stay as they are."""
    if HERE not in sys.path:
        sys.path.insert(0, HERE)
    import build_cozy_icons
    import cozy_detail

    write_pack_json()
    build_all_tiles()
    build_all_decoratives()
    _clean_old_glbs()
    done = cozy_detail.build_all(OUT_DIR, worker_count())
    icon_msg = ""
    if "--skip-icons" not in sys.argv:
        ic_counts = build_cozy_icons.build_all_cozy_icons(workers=worker_count())
        icon_msg = f", {ic_counts['items']} item icons, {ic_counts['fluids']} fluids, {ic_counts['recipes']} recipes, {ic_counts['signals']} signals"
    tiles_n, decors_n, glb_n = verify_cozy_pack()
    print(
        f"Built Cozy pack v{PACK_JSON['version']} at {OUT_DIR}: "
        f"{tiles_n} tiles (+{tiles_n} roughness), {decors_n} decoratives, "
        f"{glb_n} GLBs with {sum(done.values()):,} triangles{icon_msg}."
    )


if __name__ == "__main__":
    main()
