#!/usr/bin/env python3
"""Build the Cozy quick-pass model, tile, decorative, and nature pack into models/Cozy/.

Pure Python + numpy + Pillow (no Blender required).

Usage:
    .venv/Scripts/python.exe tools/models/stylized/build_cozy_pack.py
"""

import concurrent.futures
import io
import json
import math
import os
import struct
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy import ndimage

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
PLACEHOLDERS_DIR = os.path.join(REPO, "client", "assets", "models", "packs", "placeholders")
PLACEHOLDERS_ITEMS_DIR = os.path.join(PLACEHOLDERS_DIR, "items")
OUT_DIR = os.path.join(REPO, "models", "Cozy")
TILES_DIR = os.path.join(OUT_DIR, "tiles")
DECORS_DIR = os.path.join(OUT_DIR, "decoratives")
OUT_ITEMS_DIR = os.path.join(OUT_DIR, "items")

GENERATOR = "Zenith tools/models/stylized/build_cozy_pack.py"

PACK_JSON = {
    "name": "Cozy",
    "short_name": "Cozy",
    "version": "1.0.0",
    "author": "Zenith contributors",
    "licence": "GPL-3.0",
    "shading": "pbr",
    "look": "cozy-shaders/cozy",
    "description": "Cozy storybook pack: full Zenith entity & item coverage in clean Cozy style with ORM-guided rich Nauvis accents, scrolling belts, rigged inserters & Engineer, walls, ores, starter heroes, pastel tiles, wildflowers, puffy trees, and mossy rocks.",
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


def _lin_to_srgb_scalar(c):
    c = max(0.0, min(1.0, float(c)))
    return 12.92 * c if c <= 0.0031308 else 1.055 * (c ** (1.0 / 2.4)) - 0.055


def hex_to_srgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def hex_to_linear(h):
    return [_srgb_to_lin_scalar(c) for c in hex_to_srgb(h)]


def rgb_u8(r, g, b, a=255):
    return (
        int(max(0, min(255, round(r)))),
        int(max(0, min(255, round(g)))),
        int(max(0, min(255, round(b)))),
        int(max(0, min(255, round(a)))),
    )


def lerp_rgb(c0, c1, t):
    return tuple(c0[i] + (c1[i] - c0[i]) * t for i in range(3))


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
# Pure-Python GLB Mesh Builder (Storybook Trees & Smooth Mossy Rocks)
# ---------------------------------------------------------------------------

def _icosphere(subdivisions=2):
    """Return (verts [N,3], faces [M,3]) of a unit sphere."""
    t = (1.0 + math.sqrt(5.0)) / 2.0
    verts = [
        (-1, t, 0), (1, t, 0), (-1, -t, 0), (1, -t, 0),
        (0, -1, t), (0, 1, t), (0, -1, -t), (0, 1, -t),
        (t, 0, -1), (t, 0, 1), (-t, 0, -1), (-t, 0, 1),
    ]
    verts = [np.array(v, dtype=np.float32) / math.sqrt(1.0 + t * t) for v in verts]
    faces = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]
    for _ in range(subdivisions):
        cache = {}
        new_faces = []

        def midpoint(a, b):
            key = (a, b) if a < b else (b, a)
            if key in cache:
                return cache[key]
            v = verts[a] + verts[b]
            v = v / np.linalg.norm(v)
            idx = len(verts)
            verts.append(v.astype(np.float32))
            cache[key] = idx
            return idx

        for a, b, c in faces:
            ab = midpoint(a, b)
            bc = midpoint(b, c)
            ca = midpoint(c, a)
            new_faces.extend([(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)])
        faces = new_faces
    return np.array(verts, dtype=np.float32), np.array(faces, dtype=np.int32)


def _hash3_np(p):
    return np.sin(p[:, 0] * 12.9898 + p[:, 1] * 78.233 + p[:, 2] * 37.719) * 0.5 + 0.5


class CozyMeshBuilder:
    """Assembles multi-material glTF 2.0 Y-up geometry with smooth normals and soft vertex tint."""

    def __init__(self, name):
        self.name = name
        self.materials = []
        self.mat_map = {}
        self.prims = {}  # mat_idx -> list of (pos, nrm, col, idx)

    def add_material(self, name, hex_color, roughness=0.88, metallic=0.0):
        if name in self.mat_map:
            return self.mat_map[name]
        idx = len(self.materials)
        self.mat_map[name] = idx
        self.materials.append({
            "name": name,
            "pbrMetallicRoughness": {
                "baseColorFactor": [*hex_to_linear(hex_color), 1.0],
                "metallicFactor": float(metallic),
                "roughnessFactor": float(roughness),
            },
        })
        self.prims[idx] = []
        return idx

    def add_puff(self, mat_idx, center, radii, seed=0, squash_bottom=0.88, lump=0.08, subdivisions=2):
        v, f = _icosphere(subdivisions)
        rng = np.random.default_rng(seed)
        phase = rng.uniform(0.0, math.tau, size=3).astype(np.float32)
        disp = 1.0 + lump * (
            np.sin(v[:, 0] * 3.1 + phase[0])
            * np.cos(v[:, 1] * 2.7 + phase[1])
            * np.sin(v[:, 2] * 3.3 + phase[2])
        )
        v_mod = v * disp[:, None]
        # Soft pillowy bottom flattening
        v_mod[:, 1] = np.where(v_mod[:, 1] < 0, v_mod[:, 1] * squash_bottom, v_mod[:, 1])

        r_arr = np.array(radii, dtype=np.float32)
        pos = v_mod * r_arr[None, :] + np.array(center, dtype=np.float32)[None, :]
        # Smooth ellipsoid normal
        nrm = v_mod / np.maximum(r_arr[None, :], 1e-4)
        nrm /= np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-5)

        # Gentle sunlit top-to-bottom storybook gradient in linear space
        h_norm = np.clip((v[:, 1] + 1.0) * 0.5, 0.0, 1.0)
        shade = 0.84 + 0.16 * h_norm
        col = np.stack([shade, shade * (0.99 + 0.01 * h_norm), shade * (0.97 + 0.03 * h_norm), np.ones_like(shade)], axis=1)
        self.prims[mat_idx].append((pos.astype(np.float32), nrm.astype(np.float32), col.astype(np.float32), f.astype(np.uint32)))

    def add_tube(self, mat_idx, points, radii, segments=10, cap_top=True):
        pts = [np.array(p, dtype=np.float32) for p in points]
        rings = []
        nrms = []
        cols = []
        up_ref = np.array([0.0, 0.0, 1.0], dtype=np.float32)
        for i, p in enumerate(pts):
            if i == 0:
                t = pts[1] - pts[0]
            elif i == len(pts) - 1:
                t = pts[-1] - pts[-2]
            else:
                t = pts[i + 1] - pts[i - 1]
            t = t / max(float(np.linalg.norm(t)), 1e-5)
            ref = up_ref if abs(float(np.dot(t, up_ref))) < 0.92 else np.array([1.0, 0.0, 0.0], dtype=np.float32)
            side = np.cross(t, ref)
            side /= max(float(np.linalg.norm(side)), 1e-5)
            binorm = np.cross(side, t)
            r = radii[i]
            ring_p, ring_n = [], []
            shade = 0.85 + 0.15 * (i / max(len(pts) - 1, 1))
            for k in range(segments):
                ang = k * math.tau / segments
                d = side * math.cos(ang) + binorm * math.sin(ang)
                ring_p.append(p + d * r)
                ring_n.append(d)
                cols.append([shade, shade, shade, 1.0])
            rings.append(ring_p)
            nrms.append(ring_n)

        pos_arr = np.array([v for ring in rings for v in ring], dtype=np.float32)
        nrm_arr = np.array([n for ring in nrms for n in ring], dtype=np.float32)
        col_arr = np.array(cols, dtype=np.float32)
        faces = []
        for i in range(len(pts) - 1):
            b0 = i * segments
            b1 = (i + 1) * segments
            for k in range(segments):
                kn = (k + 1) % segments
                faces.append((b0 + k, b0 + kn, b1 + kn))
                faces.append((b0 + k, b1 + kn, b1 + k))
        if cap_top:
            top_c_idx = len(pos_arr)
            pos_arr = np.vstack([pos_arr, pts[-1][None, :]])
            nrm_arr = np.vstack([nrm_arr, np.array([[0.0, 1.0, 0.0]], dtype=np.float32)])
            col_arr = np.vstack([col_arr, np.array([[1.0, 1.0, 1.0, 1.0]], dtype=np.float32)])
            b1 = (len(pts) - 1) * segments
            for k in range(segments):
                kn = (k + 1) % segments
                faces.append((b1 + k, b1 + kn, top_c_idx))
        self.prims[mat_idx].append((pos_arr, nrm_arr, col_arr, np.array(faces, dtype=np.uint32)))

    def export_glb(self, path):
        bb = BinBuilder()
        primitives = []
        for mat_idx, pieces in self.prims.items():
            if not pieces:
                continue
            pos_list, nrm_list, col_list, idx_list = [], [], [], []
            v_off = 0
            for pos, nrm, col, f in pieces:
                pos_list.append(pos)
                nrm_list.append(nrm)
                col_list.append(col)
                idx_list.append(f.reshape(-1) + v_off)
                v_off += len(pos)
            pos_all = np.concatenate(pos_list, axis=0).astype(np.float32)
            nrm_all = np.concatenate(nrm_list, axis=0).astype(np.float32)
            col_all = np.concatenate(col_list, axis=0).astype(np.float32)
            uv_all = np.zeros((len(pos_all), 2), dtype=np.float32)
            idx_all = np.concatenate(idx_list, axis=0)
            idx_all = idx_all.astype(np.uint16 if len(pos_all) <= 65535 else np.uint32)

            primitives.append({
                "attributes": {
                    "POSITION": bb.add_accessor(pos_all, "VEC3", with_minmax=True),
                    "NORMAL": bb.add_accessor(nrm_all, "VEC3"),
                    "TEXCOORD_0": bb.add_accessor(uv_all, "VEC2"),
                    "COLOR_0": bb.add_accessor(col_all, "VEC4"),
                },
                "indices": bb.add_accessor(idx_all, "SCALAR", target=34963),
                "material": mat_idx,
                "mode": 4,
            })

        doc = {
            "asset": {"version": "2.0", "generator": GENERATOR},
            "scene": 0,
            "scenes": [{"name": "Scene", "nodes": [0]}],
            "nodes": [{"name": self.name, "mesh": 0}],
            "meshes": [{"name": self.name, "primitives": primitives}],
            "materials": self.materials,
            "buffers": [{"byteLength": len(bb.buf)}],
            "bufferViews": bb.views,
            "accessors": bb.accessors,
        }
        write_glb(path, doc, bb.buf)


CANOPY_PALETTES = {
    "canopy_meadow": "#588c52",
    "canopy_sakura": "#c8849a",
    "canopy_buttercup": "#c2a554",
    "canopy_autumn": "#b87046",
    "canopy_pine": "#4b765b",
}


def _build_cozy_tree(name, seed, canopy_mat_name, height, crown_r, style="oak"):
    rng = np.random.default_rng(seed)
    mb = CozyMeshBuilder(name)
    bark = mb.add_material("bark_cozy", "#74543c", roughness=0.88, metallic=0.0)
    canopy = mb.add_material(canopy_mat_name, CANOPY_PALETTES[canopy_mat_name], roughness=0.88, metallic=0.0)

    trunk_top = height * (0.42 if style == "pine" else 0.56)
    base_r = crown_r * 0.20
    lean_x = float(rng.uniform(-0.14, 0.14))
    lean_z = float(rng.uniform(-0.14, 0.14))
    trunk_pts = [
        (0.0, -0.08, 0.0),
        (lean_x * 0.25, trunk_top * 0.30, lean_z * 0.25),
        (lean_x * 0.65, trunk_top * 0.65, lean_z * 0.65),
        (lean_x, trunk_top, lean_z),
    ]
    mb.add_tube(bark, trunk_pts, [base_r * 1.35, base_r * 0.92, base_r * 0.72, base_r * 0.54], segments=10)

    # Cozy root flare nubs
    for k in range(3):
        a = k * math.tau / 3.0 + float(rng.uniform(-0.3, 0.3))
        rx, rz = math.cos(a) * base_r * 1.15, math.sin(a) * base_r * 1.15
        mb.add_puff(bark, (rx, 0.08, rz), (base_r * 0.75, base_r * 0.55, base_r * 0.75), seed=seed + k, lump=0.05, subdivisions=1)

    if style == "pine":
        # Rounded puffy storybook pine tiers
        tiers = [
            (trunk_top * 0.95, crown_r * 1.05, crown_r * 0.65),
            (trunk_top + (height - trunk_top) * 0.38, crown_r * 0.82, crown_r * 0.62),
            (trunk_top + (height - trunk_top) * 0.72, crown_r * 0.54, crown_r * 0.55),
        ]
        for ti, (ty, tr, th) in enumerate(tiers):
            mb.add_puff(canopy, (lean_x, ty, lean_z), (tr, th, tr), seed=seed + 10 + ti, squash_bottom=0.72, lump=0.07, subdivisions=2)
            for k in range(4):
                a = k * math.tau / 4.0 + ti * 0.6
                mb.add_puff(
                    canopy,
                    (lean_x + math.cos(a) * tr * 0.48, ty - th * 0.12, lean_z + math.sin(a) * tr * 0.48),
                    (tr * 0.58, th * 0.62, tr * 0.58),
                    seed=seed + 30 + ti * 5 + k,
                    squash_bottom=0.75,
                    lump=0.08,
                    subdivisions=1,
                )
    else:
        # Multi-puff rounded cloud crown + short cozy branches
        crown_y = trunk_top + (height - trunk_top) * 0.42
        puff_cnt = 6 if style == "oak" else 5
        mb.add_puff(
            canopy,
            (lean_x, crown_y + crown_r * 0.28, lean_z),
            (crown_r * 0.78, crown_r * 0.74, crown_r * 0.78),
            seed=seed + 11,
            squash_bottom=0.86,
            lump=0.07,
            subdivisions=2,
        )
        for k in range(puff_cnt):
            a = k * math.tau / puff_cnt + float(rng.uniform(-0.22, 0.22))
            rad_off = crown_r * float(rng.uniform(0.46, 0.66))
            px = lean_x + math.cos(a) * rad_off
            pz = lean_z + math.sin(a) * rad_off
            py = crown_y + float(rng.uniform(-0.18, 0.25)) * crown_r
            pr = crown_r * float(rng.uniform(0.52, 0.66))
            if k % 2 == 0:
                mb.add_tube(
                    bark,
                    [(lean_x * 0.8, trunk_top * 0.85, lean_z * 0.8), (px * 0.65, py * 0.92, pz * 0.65)],
                    [base_r * 0.46, base_r * 0.26],
                    segments=8,
                )
            mb.add_puff(
                canopy,
                (px, py, pz),
                (pr, pr * float(rng.uniform(0.84, 0.98)), pr),
                seed=seed + 20 + k,
                squash_bottom=0.85,
                lump=0.08,
                subdivisions=2,
            )

    mb.export_glb(os.path.join(OUT_DIR, f"{name}.glb"))


def _build_cozy_rock(name, seed, rx, ry, rz, stone_hex, moss_hex, sub_stones):
    rng = np.random.default_rng(seed)
    mb = CozyMeshBuilder(name)
    stone = mb.add_material("stone_cozy", stone_hex, roughness=0.90, metallic=0.0)
    moss = mb.add_material("moss_cozy", moss_hex, roughness=0.90, metallic=0.0)

    # Smooth rounded main garden boulder grounded safely into y <= 0
    mb.add_puff(stone, (0.0, ry * 0.32, 0.0), (rx, ry * 0.70, rz), seed=seed, squash_bottom=0.60, lump=0.09, subdivisions=2)
    # Soft mossy cap nestled over the upper dome
    mb.add_puff(
        moss,
        (rx * 0.08, ry * 0.82, -rz * 0.06),
        (rx * 0.66, ry * 0.28, rz * 0.62),
        seed=seed + 19,
        squash_bottom=0.55,
        lump=0.10,
        subdivisions=2,
    )
    # Cozy rounded companion pebbles around the base
    for i in range(sub_stones):
        a = i * math.tau / max(sub_stones, 1) + float(rng.uniform(-0.35, 0.35))
        dist = float(rng.uniform(0.68, 0.92))
        sx = math.cos(a) * rx * dist
        sz = math.sin(a) * rz * dist
        sr = min(rx, rz) * float(rng.uniform(0.30, 0.45))
        mb.add_puff(
            stone,
            (sx, sr * 0.45, sz),
            (sr * 1.1, sr * 0.72, sr * 0.95),
            seed=seed + 40 + i,
            squash_bottom=0.50,
            lump=0.08,
            subdivisions=2,
        )
    mb.export_glb(os.path.join(OUT_DIR, f"{name}.glb"))


def build_nature_models():
    os.makedirs(OUT_DIR, exist_ok=True)
    tree_specs = [
        ("tree-01", 6001, "canopy_meadow", 5.8, 1.45, "oak"),
        ("tree-02", 6002, "canopy_meadow", 6.2, 1.55, "oak"),
        ("tree-02-red", 6003, "canopy_sakura", 6.1, 1.55, "oak"),
        ("tree-03", 6004, "canopy_meadow", 5.5, 1.48, "oak"),
        ("tree-04", 6005, "canopy_buttercup", 5.6, 1.50, "oak"),
        ("tree-05", 6006, "canopy_pine", 5.7, 1.45, "pine"),
        ("tree-06", 6007, "canopy_buttercup", 4.6, 1.15, "oak"),
        ("tree-06-brown", 6008, "canopy_autumn", 4.6, 1.15, "oak"),
        ("tree-07", 6009, "canopy_meadow", 5.9, 1.52, "oak"),
        ("tree-08", 6010, "canopy_meadow", 6.0, 1.58, "oak"),
        ("tree-08-brown", 6011, "canopy_autumn", 6.0, 1.58, "oak"),
        ("tree-08-red", 6012, "canopy_sakura", 6.0, 1.58, "oak"),
        ("tree-09", 6013, "canopy_meadow", 6.8, 1.75, "oak"),
        ("tree-09-brown", 6014, "canopy_autumn", 6.8, 1.75, "oak"),
        ("tree-09-red", 6015, "canopy_sakura", 6.8, 1.75, "oak"),
    ]
    for spec in tree_specs:
        _build_cozy_tree(*spec)

    _build_cozy_rock("big-rock", 7001, 0.92, 1.25, 0.86, "#928d85", "#5c7c4e", 2)
    _build_cozy_rock("huge-rock", 7002, 1.38, 1.95, 1.28, "#8e8980", "#567649", 3)
    _build_cozy_rock("big-sand-rock", 7003, 1.05, 1.20, 0.95, "#ada087", "#728557", 2)


# ---------------------------------------------------------------------------
# glTF 2.0 Binary I/O & Cozy Quick-Pass over Placeholders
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


# ---------------------------------------------------------------------------
# Cozy Storybook Custom Hero Builder (Zero Texture Depth, Soft Matte Finish)
# ---------------------------------------------------------------------------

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


def _normalize_v(v):
    n = np.linalg.norm(v, axis=-1, keepdims=True)
    return v / np.maximum(n, 1e-12)


class CozyHeroBuilder:
    """Pure-Python beveled geometry builder exporting low-texture-depth glTF 2.0 heroes."""

    def __init__(self, name):
        self.name = name
        self._tris = {}

    def _add_tri(self, mat, p0, p1, p2, n0, n1, n2, ao=(1.0, 1.0, 1.0)):
        fn = np.cross(p1 - p0, p2 - p0)
        fl = np.linalg.norm(fn)
        if fl < 1e-10:
            return
        fn /= fl
        if np.dot(fn, n0 + n1 + n2) < 0.0:
            p1, p2 = p2, p1
            n1, n2 = n2, n1
            ao = (ao[0], ao[2], ao[1])
        uv0 = np.array([p0[0] + p0[2], p0[1]], dtype=np.float64)
        uv1 = np.array([p1[0] + p1[2], p1[1]], dtype=np.float64)
        uv2 = np.array([p2[0] + p2[2], p2[1]], dtype=np.float64)
        self._tris.setdefault(mat, []).append((p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, ao[0], ao[1], ao[2]))

    def _emit_quad(self, mat, p0, p1, p2, p3, n0, n1, n2, n3, ao=(1.0, 1.0, 1.0, 1.0)):
        self._add_tri(mat, p0, p1, p2, n0, n1, n2, ao=(ao[0], ao[1], ao[2]))
        self._add_tri(mat, p0, p2, p3, n0, n2, n3, ao=(ao[0], ao[2], ao[3]))

    def add_beveled_box(self, cx, cy, cz, sx, sy, sz, bevel=0.06, segs=1, mat="cream", rx=0.0, ry=0.0, rz=0.0, ao_bot=0.92):
        hx, hy, hz = sx * 0.5, sy * 0.5, sz * 0.5
        b = min(bevel, hx * 0.45, hy * 0.45, hz * 0.45)
        if b < 1e-5:
            b = 0.0
        ix, iy, iz = max(hx - b, 0.0), max(hy - b, 0.0), max(hz - b, 0.0)
        R = _rot_mat(rx, ry, rz)
        center = np.array([cx, cy, cz], dtype=np.float64)
        m = 2 * segs + 1

        def coord_1d(idx):
            if idx <= segs:
                a = (1.0 - idx / segs) * (math.pi * 0.5)
                return -1.0, -math.sin(a)
            a = ((idx - (segs + 1)) / segs) * (math.pi * 0.5)
            return 1.0, math.sin(a)

        c1d = [coord_1d(i) for i in range(m + 1)]
        inner_half = np.array([ix, iy, iz], dtype=np.float64)

        def vtx(i, j, k):
            s_i, d_i = c1d[i]
            s_j, d_j = c1d[j]
            s_k, d_k = c1d[k]
            d = np.array([d_i, d_j, d_k], dtype=np.float64)
            dl = np.linalg.norm(d)
            dn = d / dl if dl > 1e-12 else np.array([0.0, 1.0, 0.0])
            p_local = np.array([s_i, s_j, s_k], dtype=np.float64) * inner_half + dn * b
            p = center + (R @ p_local)
            n = R @ dn
            ao = ao_bot if s_j < 0 and d_j < -0.5 else 1.0
            return p, n, ao

        for j in range(m):
            for k in range(m):
                p0, n0, a0 = vtx(m, j, k)
                p1, n1, a1 = vtx(m, j + 1, k)
                p2, n2, a2 = vtx(m, j + 1, k + 1)
                p3, n3, a3 = vtx(m, j, k + 1)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

                p0, n0, a0 = vtx(0, j, k)
                p1, n1, a1 = vtx(0, j, k + 1)
                p2, n2, a2 = vtx(0, j + 1, k + 1)
                p3, n3, a3 = vtx(0, j + 1, k)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

        for i in range(m):
            for k in range(m):
                p0, n0, a0 = vtx(i, m, k)
                p1, n1, a1 = vtx(i, m, k + 1)
                p2, n2, a2 = vtx(i + 1, m, k + 1)
                p3, n3, a3 = vtx(i + 1, m, k)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

                p0, n0, a0 = vtx(i, 0, k)
                p1, n1, a1 = vtx(i + 1, 0, k)
                p2, n2, a2 = vtx(i + 1, 0, k + 1)
                p3, n3, a3 = vtx(i, 0, k + 1)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

        for i in range(m):
            for j in range(m):
                p0, n0, a0 = vtx(i, j, m)
                p1, n1, a1 = vtx(i + 1, j, m)
                p2, n2, a2 = vtx(i + 1, j + 1, m)
                p3, n3, a3 = vtx(i, j + 1, m)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

                p0, n0, a0 = vtx(i, j, 0)
                p1, n1, a1 = vtx(i, j + 1, 0)
                p2, n2, a2 = vtx(i + 1, j + 1, 0)
                p3, n3, a3 = vtx(i + 1, j, 0)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3, (a0, a1, a2, a3))

    def add_beveled_cylinder(self, cx, cy, cz, r_bot, r_top, height, radial=16, bevel=0.04, mat="cream", rx=0.0, ry=0.0, rz=0.0, cap_top=True, cap_bot=True):
        hy = height * 0.5
        b_y = min(bevel, height * 0.35)
        b_r_bot = min(bevel, r_bot * 0.4)
        b_r_top = min(bevel, r_top * 0.4)
        if b_y > 1e-5 and (b_r_bot > 1e-5 or b_r_top > 1e-5):
            rings = [
                (max(r_bot - b_r_bot, 0.002), -hy),
                (r_bot, -hy + b_y),
                (r_top, hy - b_y),
                (max(r_top - b_r_top, 0.002), hy),
            ]
        else:
            rings = [(r_bot, -hy), (r_top, hy)]

        R = _rot_mat(rx, ry, rz)
        center = np.array([cx, cy, cz], dtype=np.float64)
        angles = np.linspace(0.0, math.tau, radial, endpoint=False)
        ca, sa = np.cos(angles), np.sin(angles)

        for ri in range(len(rings) - 1):
            r0, y0 = rings[ri]
            r1, y1 = rings[ri + 1]
            dr = r1 - r0
            dy = y1 - y0
            seg_len = math.hypot(dr, dy)
            nr = dy / max(seg_len, 1e-9)
            ny = -dr / max(seg_len, 1e-9)
            for k in range(radial):
                kn = (k + 1) % radial
                p00 = center + R @ np.array([r0 * ca[k], y0, r0 * sa[k]])
                p01 = center + R @ np.array([r0 * ca[kn], y0, r0 * sa[kn]])
                p11 = center + R @ np.array([r1 * ca[kn], y1, r1 * sa[kn]])
                p10 = center + R @ np.array([r1 * ca[k], y1, r1 * sa[k]])
                n_k = R @ np.array([nr * ca[k], ny, nr * sa[k]])
                n_kn = R @ np.array([nr * ca[kn], ny, nr * sa[kn]])
                self._emit_quad(mat, p00, p10, p11, p01, n_k, n_k, n_kn, n_kn)

        if cap_bot and rings[0][0] > 1e-4:
            r_b, y_b = rings[0]
            c_b = center + R @ np.array([0.0, y_b, 0.0])
            n_b = R @ np.array([0.0, -1.0, 0.0])
            for k in range(radial):
                kn = (k + 1) % radial
                p1 = center + R @ np.array([r_b * ca[k], y_b, r_b * sa[k]])
                p2 = center + R @ np.array([r_b * ca[kn], y_b, r_b * sa[kn]])
                self._add_tri(mat, c_b, p1, p2, n_b, n_b, n_b, ao=(0.92, 0.92, 0.92))

        if cap_top and rings[-1][0] > 1e-4:
            r_t, y_t = rings[-1]
            c_t = center + R @ np.array([0.0, y_t, 0.0])
            n_t = R @ np.array([0.0, 1.0, 0.0])
            for k in range(radial):
                kn = (k + 1) % radial
                p1 = center + R @ np.array([r_t * ca[k], y_t, r_t * sa[k]])
                p2 = center + R @ np.array([r_t * ca[kn], y_t, r_t * sa[kn]])
                self._add_tri(mat, c_t, p2, p1, n_t, n_t, n_t)

    def add_beveled_frustum_box(self, cx, cy, cz, sx_bot, sz_bot, sx_top, sz_top, sy, bevel=0.05, mat="cream", rx=0.0, ry=0.0, rz=0.0):
        R = _rot_mat(rx, ry, rz)
        center = np.array([cx, cy, cz], dtype=np.float64)
        hy = sy * 0.5
        b = min(bevel, sx_top * 0.25, sz_top * 0.25, sy * 0.25)
        levels = [
            (sx_bot * 0.5 - b, sz_bot * 0.5 - b, -hy),
            (sx_bot * 0.5, sz_bot * 0.5, -hy + b),
            (sx_top * 0.5, sz_top * 0.5, hy - b),
            (sx_top * 0.5 - b, sz_top * 0.5 - b, hy),
        ]
        rings = []
        for hx, hz, y in levels:
            cb = min(b, hx * 0.45, hz * 0.45)
            pts_2d = [
                (hx - cb, hz), (hx, hz - cb),
                (hx, -hz + cb), (hx - cb, -hz),
                (-hx + cb, -hz), (-hx, -hz + cb),
                (-hx, hz - cb), (-hx + cb, hz),
            ]
            rings.append([center + R @ np.array([x, y, z]) for x, z in pts_2d])

        for ri in range(len(rings) - 1):
            rA, rB = rings[ri], rings[ri + 1]
            for k in range(8):
                kn = (k + 1) % 8
                p0, p1, p2, p3 = rA[k], rB[k], rB[kn], rA[kn]
                n = _normalize_v(np.cross(p1 - p0, p3 - p0))
                if np.dot(n, ((p0 + p2) * 0.5) - center) < 0:
                    n = -n
                self._emit_quad(mat, p0, p1, p2, p3, n, n, n, n)

        c_bot = center + R @ np.array([0.0, -hy, 0.0])
        n_bot = R @ np.array([0.0, -1.0, 0.0])
        for k in range(8):
            kn = (k + 1) % 8
            self._add_tri(mat, c_bot, rings[0][k], rings[0][kn], n_bot, n_bot, n_bot)

        c_top = center + R @ np.array([0.0, hy, 0.0])
        n_top = R @ np.array([0.0, 1.0, 0.0])
        for k in range(8):
            kn = (k + 1) % 8
            self._add_tri(mat, c_top, rings[-1][kn], rings[-1][k], n_top, n_top, n_top)

    def add_ellipsoid(self, cx, cy, cz, rx, ry, rz, u_segs=16, v_segs=8, half=False, mat="cream", rotx=0.0, roty=0.0, rotz=0.0, cap_half=True):
        R = _rot_mat(rotx, roty, rotz)
        center = np.array([cx, cy, cz], dtype=np.float64)
        v_end = math.pi * 0.5 if half else math.pi
        thetas = np.linspace(0.0, v_end, v_segs + 1)
        phis = np.linspace(0.0, math.tau, u_segs, endpoint=False)

        def pt(theta, phi):
            st, ct = math.sin(theta), math.cos(theta)
            cp, sp = math.cos(phi), math.sin(phi)
            local = np.array([rx * st * cp, ry * ct, rz * st * sp], dtype=np.float64)
            nloc = np.array([st * cp / max(rx, 1e-4), ct / max(ry, 1e-4), st * sp / max(rz, 1e-4)], dtype=np.float64)
            nl = np.linalg.norm(nloc)
            nloc = nloc / nl if nl > 1e-12 else np.array([0.0, 1.0, 0.0])
            return center + R @ local, R @ nloc

        for vi in range(v_segs):
            t0, t1 = thetas[vi], thetas[vi + 1]
            for ui in range(u_segs):
                p0_a = phis[ui]
                p1_a = phis[(ui + 1) % u_segs]
                if vi == 0:
                    pa, na = pt(0.0, 0.0)
                    pb, nb = pt(t1, p0_a)
                    pc, nc = pt(t1, p1_a)
                    self._add_tri(mat, pa, pc, pb, na, nc, nb)
                elif not half and vi == v_segs - 1:
                    pa, na = pt(t0, p0_a)
                    pb, nb = pt(t0, p1_a)
                    pc, nc = pt(v_end, 0.0)
                    self._add_tri(mat, pa, pb, pc, na, nb, nc)
                else:
                    pa, na = pt(t0, p0_a)
                    pb, nb = pt(t0, p1_a)
                    pc, nc = pt(t1, p1_a)
                    pd, nd = pt(t1, p0_a)
                    self._emit_quad(mat, pa, pd, pc, pb, na, nd, nc, nb)

        if half and cap_half:
            c_b = center
            n_b = R @ np.array([0.0, -1.0, 0.0])
            for ui in range(u_segs):
                p0, _ = pt(v_end, phis[ui])
                p1, _ = pt(v_end, phis[(ui + 1) % u_segs])
                self._add_tri(mat, c_b, p0, p1, n_b, n_b, n_b)

    def add_torus(self, cx, cy, cz, major_r, minor_r, major_segs=24, minor_segs=8, mat="peach", rx=0.0, ry=0.0, rz=0.0):
        R = _rot_mat(rx, ry, rz)
        center = np.array([cx, cy, cz], dtype=np.float64)
        u_a = np.linspace(0.0, math.tau, major_segs, endpoint=False)
        v_a = np.linspace(0.0, math.tau, minor_segs, endpoint=False)

        def pt(ui, vi):
            u = u_a[ui % major_segs]
            v = v_a[vi % minor_segs]
            cu, su = math.cos(u), math.sin(u)
            cv, sv = math.cos(v), math.sin(v)
            r = major_r + minor_r * cv
            local = np.array([r * cu, minor_r * sv, r * su], dtype=np.float64)
            nloc = np.array([cv * cu, sv, cv * su], dtype=np.float64)
            return center + R @ local, R @ nloc

        for ui in range(major_segs):
            for vi in range(minor_segs):
                p0, n0 = pt(ui, vi)
                p1, n1 = pt(ui + 1, vi)
                p2, n2 = pt(ui + 1, vi + 1)
                p3, n3 = pt(ui, vi + 1)
                self._emit_quad(mat, p0, p1, p2, p3, n0, n1, n2, n3)

    def add_tube_path(self, points, radii, radial=8, mat="taupe", cap_start=True, cap_end=True):
        pts = [np.array(p, dtype=np.float64) for p in points]
        n_pts = len(pts)
        tangents = []
        for i in range(n_pts):
            if i == 0:
                t = pts[1] - pts[0]
            elif i == n_pts - 1:
                t = pts[-1] - pts[-2]
            else:
                t = pts[i + 1] - pts[i - 1]
            tangents.append(_normalize_v(t))

        ref = np.array([0.0, 1.0, 0.0]) if abs(tangents[0][1]) < 0.9 else np.array([1.0, 0.0, 0.0])
        u0 = _normalize_v(np.cross(tangents[0], ref))
        v0 = np.cross(tangents[0], u0)
        frames = [(u0, v0)]
        for i in range(1, n_pts):
            u_prev, _ = frames[-1]
            t = tangents[i]
            u = u_prev - np.dot(u_prev, t) * t
            ul = np.linalg.norm(u)
            if ul < 1e-6:
                ref = np.array([0.0, 1.0, 0.0]) if abs(t[1]) < 0.9 else np.array([1.0, 0.0, 0.0])
                u = _normalize_v(np.cross(t, ref))
            else:
                u /= ul
            v = np.cross(t, u)
            frames.append((u, v))

        angles = np.linspace(0.0, math.tau, radial, endpoint=False)
        rings = []
        for i in range(n_pts):
            u, v = frames[i]
            r = radii[i]
            ring_p, ring_n = [], []
            for a in angles:
                n = math.cos(a) * u + math.sin(a) * v
                ring_p.append(pts[i] + r * n)
                ring_n.append(n)
            rings.append((ring_p, ring_n))

        for i in range(n_pts - 1):
            pA, nA = rings[i]
            pB, nB = rings[i + 1]
            for k in range(radial):
                kn = (k + 1) % radial
                self._emit_quad(mat, pA[k], pB[k], pB[kn], pA[kn], nA[k], nB[k], nB[kn], nA[kn])

        if cap_start:
            c0 = pts[0]
            n0 = -tangents[0]
            pA, _ = rings[0]
            for k in range(radial):
                kn = (k + 1) % radial
                self._add_tri(mat, c0, pA[kn], pA[k], n0, n0, n0)
        if cap_end:
            c1 = pts[-1]
            n1 = tangents[-1]
            pB, _ = rings[-1]
            for k in range(radial):
                kn = (k + 1) % radial
                self._add_tri(mat, c1, pB[k], pB[kn], n1, n1, n1)

    def export_glb(self, path, grad_floor=(0.82, 0.79, 0.77), grad_top=(1.0, 1.0, 0.99), bake_vertex_color=False):
        ys = []
        for tri_list in self._tris.values():
            for t in tri_list:
                ys.extend((t[0][1], t[1][1], t[2][1]))
        y_min = min(ys) if ys else 0.0
        y_max = max(ys) if ys else 1.0
        y_span = max(y_max - y_min, 0.25)

        bb = BinBuilder()
        prims = []
        out_mats = []
        gf = np.array(grad_floor, dtype=np.float32)
        gt = np.array(grad_top, dtype=np.float32)

        for mat_name in sorted(self._tris.keys()):
            tri_list = self._tris[mat_name]
            if not tri_list:
                continue
            hex_c, rough, metal = COZY_PALETTE[mat_name]
            is_blend_glass = mat_name == "Glass"
            lin_list = hex_to_linear(hex_c)
            lin_col = np.array(lin_list, dtype=np.float32)
            base_rgb = [1.0, 1.0, 1.0] if bake_vertex_color else lin_list
            mat_doc = {
                "name": mat_name,
                "doubleSided": bool(is_blend_glass),
                "pbrMetallicRoughness": {
                    "baseColorFactor": [*base_rgb, 0.42 if is_blend_glass else 1.0],
                    "metallicFactor": float(metal),
                    "roughnessFactor": float(rough),
                },
            }
            if is_blend_glass:
                mat_doc["alphaMode"] = "BLEND"
            if mat_name in COZY_EMISSIVE:
                mat_doc["emissiveFactor"] = list(COZY_EMISSIVE[mat_name])
            out_mats.append(mat_doc)

            rows = []
            for p0, p1, p2, n0, n1, n2, uv0, uv1, uv2, ao0, ao1, ao2 in tri_list:
                for p, n, uv, ao in ((p0, n0, uv0, ao0), (p1, n1, uv1, ao1), (p2, n2, uv2, ao2)):
                    t_h = max(0.0, min(1.0, (p[1] - y_min) / y_span))
                    t_s = t_h * t_h * (3.0 - 2.0 * t_h)
                    c_rgb = (gf * (1.0 - t_s) + gt * t_s) * ao
                    if bake_vertex_color:
                        c_rgb = c_rgb * lin_col
                    rows.append([
                        p[0], p[1], p[2],
                        n[0], n[1], n[2],
                        uv[0], uv[1],
                        c_rgb[0], c_rgb[1], c_rgb[2], 1.0,
                    ])
            rows_arr = np.array(rows, dtype=np.float32)
            unique, inverse = np.unique(rows_arr, axis=0, return_inverse=True)
            inverse = inverse.reshape(-1)
            attrs = {
                "POSITION": bb.add_accessor(unique[:, 0:3], "VEC3", with_minmax=True),
                "NORMAL": bb.add_accessor(unique[:, 3:6], "VEC3"),
                "TEXCOORD_0": bb.add_accessor(unique[:, 6:8], "VEC2"),
                "COLOR_0": bb.add_accessor(unique[:, 8:12], "VEC4"),
            }
            idx_arr = inverse.astype(np.uint16 if len(unique) < 65535 else np.uint32)
            prims.append({
                "attributes": attrs,
                "indices": bb.add_accessor(idx_arr, "SCALAR", target=34963),
                "material": len(out_mats) - 1,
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


def _hero_path(name):
    return os.path.join(OUT_DIR, f"{name}.glb")


def _build_cozy_chest(name, body_mat, lid_mat, frame_mat, lock_mat, glow_strip=False):
    m = CozyHeroBuilder(name)
    # Main beveled crate body (fits 1x1 well inside specs: fill >= 0.60, <= 1.03)
    m.add_beveled_box(0.0, 0.25, 0.0, 0.78, 0.50, 0.72, bevel=0.05, segs=1, mat=body_mat)
    # Overhanging lid with slight seam lip
    m.add_beveled_box(0.0, 0.54, 0.0, 0.84, 0.12, 0.78, bevel=0.04, segs=1, mat=lid_mat)
    # 4 vertical corner brackets
    for sx in (-0.35, 0.35):
        for sz in (-0.32, 0.32):
            m.add_beveled_box(sx, 0.31, sz, 0.12, 0.54, 0.12, bevel=0.02, segs=1, mat=frame_mat)
    # Horizontal reinforcing band + crisp front lock plate (-Z)
    m.add_beveled_box(0.0, 0.32, 0.0, 0.82, 0.08, 0.76, bevel=0.02, segs=1, mat=frame_mat)
    m.add_beveled_box(0.0, 0.45, -0.39, 0.16, 0.16, 0.06, bevel=0.02, segs=1, mat=lock_mat)
    if glow_strip:
        m.add_beveled_box(0.0, 0.59, -0.36, 0.34, 0.04, 0.08, bevel=0.01, segs=1, mat="sky_glow")
    m.export_glb(_hero_path(name), grad_floor=(0.86, 0.84, 0.82), grad_top=(1.0, 1.0, 0.99))


def build_cozy_heroes():
    os.makedirs(OUT_DIR, exist_ok=True)
    gf, gt = (0.86, 0.84, 0.82), (1.0, 1.0, 0.99)

    # 1. stone-furnace (2x2): authentic tapered 8-sided Factorio stone kiln with brass belt, terracotta crown & glowing south hearth
    m = CozyHeroBuilder("stone-furnace")
    m.add_beveled_box(0.0, 0.13, 0.0, 1.80, 0.26, 1.80, bevel=0.06, segs=1, mat="stone_dark")
    m.add_beveled_cylinder(0.0, 0.56, 0.0, 0.84, 0.66, 0.64, radial=8, bevel=0.06, mat="stone")
    m.add_torus(0.0, 0.86, 0.0, 0.65, 0.045, major_segs=16, minor_segs=6, mat="brass")
    m.add_beveled_cylinder(0.0, 1.08, 0.0, 0.64, 0.50, 0.46, radial=8, bevel=0.05, mat="terracotta")
    # Rim & dark recessed chimney flue top
    m.add_torus(0.0, 1.34, 0.0, 0.42, 0.08, major_segs=16, minor_segs=6, mat="stone_light")
    m.add_beveled_cylinder(0.0, 1.32, 0.0, 0.35, 0.35, 0.08, radial=12, bevel=0.01, mat="taupe_dark")
    # Twin south buttresses & arched stone firebox (+Z) with glowing embers
    for sx in (-0.34, 0.34):
        m.add_beveled_box(sx, 0.38, 0.72, 0.22, 0.52, 0.34, bevel=0.04, segs=1, mat="terracotta")
    m.add_beveled_box(0.0, 0.60, 0.72, 0.78, 0.18, 0.34, bevel=0.04, segs=1, mat="stone_dark")
    m.add_beveled_box(0.0, 0.34, 0.76, 0.46, 0.34, 0.20, bevel=0.03, segs=1, mat="hearth_glow")
    m.export_glb(_hero_path("stone-furnace"), grad_floor=gf, grad_top=gt)

    # 2. steel-furnace (2x2): authentic twin-stack Factorio smelter in clean matte steel-slate with front firebox grate
    m = CozyHeroBuilder("steel-furnace")
    m.add_beveled_box(0.0, 0.14, 0.0, 1.84, 0.28, 1.82, bevel=0.06, segs=1, mat="taupe_dark")
    m.add_beveled_frustum_box(0.0, 0.72, 0.04, 1.66, 1.60, 1.38, 1.34, 0.92, bevel=0.08, mat="slate_blue")
    # Angled upper shoulder cap & collar
    m.add_beveled_frustum_box(0.0, 1.32, -0.02, 1.32, 1.26, 0.96, 0.92, 0.32, bevel=0.06, mat="steel_soft")
    m.add_beveled_box(0.0, 0.94, 0.04, 1.62, 0.10, 1.56, bevel=0.03, segs=1, mat="brass")
    # Twin north (-Z) smokestacks with warm copper/terracotta tops
    for sx in (-0.42, 0.42):
        m.add_beveled_cylinder(sx, 1.86, -0.32, 0.21, 0.17, 0.96, radial=12, bevel=0.03, mat="slate_dark")
        m.add_beveled_cylinder(sx, 2.34, -0.32, 0.23, 0.23, 0.11, radial=12, bevel=0.02, mat="terracotta")
    # Front firebox opening & bars (+Z)
    m.add_beveled_box(0.0, 0.50, 0.76, 0.78, 0.50, 0.16, bevel=0.04, segs=1, mat="taupe_dark")
    m.add_beveled_box(0.0, 0.48, 0.80, 0.56, 0.34, 0.10, bevel=0.02, segs=1, mat="hearth_glow")
    m.export_glb(_hero_path("steel-furnace"), grad_floor=gf, grad_top=gt)

    # 3. electric-mining-drill (3x3): authentic open-frame steel mining gantry, tapered auger, side coils & north chute
    m = CozyHeroBuilder("electric-mining-drill")
    # Open perimeter base frame leaving central pit open around auger
    for sz in (-1.18, 1.18):
        m.add_beveled_box(0.0, 0.14, sz, 2.68, 0.28, 0.34, bevel=0.05, segs=1, mat="taupe_dark")
    for sx in (-1.18, 1.18):
        m.add_beveled_box(sx, 0.14, 0.0, 0.34, 0.28, 2.04, bevel=0.05, segs=1, mat="taupe_dark")
    # Central steel auger bit recessed into ground
    m.add_beveled_cylinder(0.0, 0.28, 0.0, 0.16, 0.58, 0.82, radial=14, bevel=0.03, mat="steel_soft")
    m.add_beveled_cylinder(0.0, 0.82, 0.0, 0.52, 0.52, 0.46, radial=14, bevel=0.04, mat="slate_blue")
    # 4 sloped open gantry struts + upper steel bridge
    for sx in (-1.04, 1.04):
        for sz in (-1.04, 1.04):
            m.add_tube_path([(sx, 0.24, sz), (sx * 0.78, 1.38, sz * 0.78)], [0.17, 0.13], radial=8, mat="steel_soft")
    m.add_beveled_box(0.0, 1.44, 0.0, 2.10, 0.36, 2.10, bevel=0.08, segs=1, mat="sky")
    m.add_beveled_cylinder(0.0, 1.74, 0.0, 0.64, 0.52, 0.34, radial=14, bevel=0.04, mat="cream")
    m.add_ellipsoid(0.0, 1.90, 0.0, 0.38, 0.20, 0.38, u_segs=12, v_segs=5, half=True, mat="sky_glow")
    # Twin side motor coils (brass + sage)
    for sx in (-1.12, 1.12):
        m.add_beveled_cylinder(sx, 0.88, 0.0, 0.28, 0.28, 0.56, radial=12, bevel=0.04, mat="sage", rz=math.pi * 0.5)
        m.add_beveled_cylinder(sx, 0.88, 0.0, 0.31, 0.31, 0.14, radial=12, bevel=0.02, mat="brass", rz=math.pi * 0.5)
    # North (-Z) sloped ore discharge chute
    m.add_beveled_box(0.0, 0.94, -1.24, 0.76, 0.26, 0.68, bevel=0.05, segs=1, mat="butter", rx=0.22)
    m.export_glb(_hero_path("electric-mining-drill"), grad_floor=gf, grad_top=gt)

    # 4. small-electric-pole (1x1): authentic Factorio braced wooden pole with crossarm & ceramic insulators
    m = CozyHeroBuilder("small-electric-pole")
    m.add_beveled_box(0.0, 0.10, 0.0, 0.36, 0.20, 0.36, bevel=0.04, segs=1, mat="stone")
    m.add_beveled_cylinder(0.0, 1.98, 0.0, 0.14, 0.10, 3.84, radial=10, bevel=0.03, mat="wood")
    m.add_beveled_box(0.0, 3.48, 0.0, 0.86, 0.14, 0.16, bevel=0.03, segs=1, mat="wood_dark")
    m.add_tube_path([(0.0, 2.75, 0.0), (0.34, 3.44, 0.0)], [0.055, 0.045], radial=6, mat="wood_dark")
    for sx in (-0.34, 0.34):
        m.add_beveled_cylinder(sx, 3.65, 0.0, 0.08, 0.06, 0.16, radial=10, bevel=0.02, mat="sky_light")
    m.export_glb(_hero_path("small-electric-pole"), grad_floor=gf, grad_top=gt)

    # 5-12. Wooden, iron, steel & 5 logistic chests (1x1)
    _build_cozy_chest("wooden-chest", "wood", "wood_dark", "brass", "cream", glow_strip=False)
    _build_cozy_chest("iron-chest", "steel_soft", "slate_blue", "taupe", "brass", glow_strip=False)
    _build_cozy_chest("steel-chest", "cream", "steel_soft", "slate_dark", "brass", glow_strip=False)
    _build_cozy_chest("passive-provider-chest", "coral", "cream_warm", "slate_dark", "cream", glow_strip=True)
    _build_cozy_chest("active-provider-chest", "lavender", "cream_warm", "slate_dark", "cream", glow_strip=True)
    _build_cozy_chest("storage-chest", "yellow_soft", "cream_warm", "slate_dark", "cream", glow_strip=True)
    _build_cozy_chest("buffer-chest", "mint_bright", "cream_warm", "slate_dark", "cream", glow_strip=True)
    _build_cozy_chest("requester-chest", "sky_chest", "cream_warm", "slate_dark", "cream", glow_strip=True)

    return len(MISSING_STARTER_HEROES)


# ---------------------------------------------------------------------------
# Color grading helpers & Cozy accent profiles
# ---------------------------------------------------------------------------

CREATURE_KEYWORDS = (
    "biter",
    "spitter",
    "worm",
    "pentapod",
    "stomper",
    "strafer",
    "wriggler",
    "demolisher",
    "spawner",
)

CREATURE_MAT_NAMES = ("chitin", "flesh_worm", "flesh_spawner_dome")

# Warm Cozy re-palette for untextured (baseColorFactor-only) placeholder models
FACTOR_COZY_REMAP = {
    "steel": "#9CB8D2",
    "steel_light": "#E2E6EE",
    "steel_dark": "#4B5668",
    "steel_black": "#3E4552",
    "soot": "#484C56",
    "rust_brown": "#D89A64",
    "rust_light": "#E4AA74",
    "bronze": "#DCA466",
    "pale_blue": "#8EB4D4",
    "violet_steel": "#9A96BA",
    "mech_armor": "#EA8A5C",
    "mech_paint": "#F0AA5E",
    "mech_joint": "#7E94AC",
    "mech_dark": "#444D5E",
    "mech_light": "#B6D8EE",
    "coal-dust": "#505766",
    "coal-chunk": "#3D4452",
    "copper-ore-dust": "#D68A62",
    "copper-ore-chunk": "#E88D56",
    "iron-ore-dust": "#7A94AE",
    "iron-ore-chunk": "#98B8D6",
    "stone-dust": "#B8AE9E",
    "stone-chunk": "#D6CBB8",
    "uranium-ore-dust": "#70AE64",
    "uranium-ore-chunk": "#8CE466",
}

DEFAULT_ENTITY_PROFILE = {
    "body": "#DCD4C6",
    "metal": "#B6C6D6",
    "accent": "#E4A25A",
    "dark": "#404856",
    "strength": 0.62,
    "node_tints": (),
}

DEFAULT_ITEM_PROFILE = {
    "body": "#DCD4C6",
    "metal": "#B6C6D6",
    "accent": "#E4A25A",
    "dark": "#404856",
    "strength": 0.28,
    "node_tints": (),
}

ENTITY_ACCENT_PROFILES = {
    "assembling-machine-1": {
        "body": "#86B27E", "metal": "#E6E3D8", "accent": "#E8A850", "dark": "#3D4552", "strength": 0.88,
        "node_tints": (("gear", "#FFD978"), ("press", "#F4AE82"), ("arm", "#F4AE82"), ("fan", "#F4AE82"), ("bar", "#C8E2F4")),
    },
    "assembling-machine-2": {
        "body": "#6CA8DC", "metal": "#E2E9F2", "accent": "#EA9D58", "dark": "#394456", "strength": 0.88,
        "node_tints": (("gear", "#FFDC7E"), ("sprocket", "#FFDC7E"), ("arm", "#B6DEFF"), ("press", "#B6DEFF"), ("piston", "#B6DEFF"), ("fan", "#B6DEFF"), ("bar", "#B6DEFF")),
    },
    "assembling-machine-3": {
        "body": "#EBC254", "metal": "#E4EAF0", "accent": "#E88254", "dark": "#3B424E", "strength": 0.88,
        "node_tints": (("gear", "#9EE2EC"), ("sprocket", "#9EE2EC"), ("arm", "#FF9E7D"), ("press", "#FF9E7D"), ("stamp", "#FF9E7D"), ("fan", "#FF9E7D")),
    },
    "tank": {
        "body": "#86AA7E", "metal": "#D4DDD4", "accent": "#E8BA62", "dark": "#3D4452", "strength": 0.88,
        "node_tints": (("tread", "#646D7C"), ("wheel_track", "#646D7C"), ("turret_barrel", "#B0CBE8"), ("turret_coax", "#B0CBE8"), ("turret_head", "#F6F0E4")),
    },
    "car": {
        "body": "#7CBCA6", "metal": "#E6E2D6", "accent": "#EA9C5C", "dark": "#3E4552", "strength": 0.88,
        "node_tints": (("wheel", "#5E6674"), ("steer", "#5E6674"), ("turret_head", "#FFE08E"), ("turret_barrel", "#B6CEE8")),
    },
    "spidertron": {
        "body": "#E6DED4", "metal": "#C8D4E2", "accent": "#E8B45A", "dark": "#3E4552", "strength": 0.88,
        "node_tints": (("torso", "#FA8E7E"), ("leg_lower", "#687486"), ("leg_upper", "#FFF6EC")),
    },
    "steam-engine": {
        "body": "#76A0B8", "metal": "#E4DFD4", "accent": "#E89652", "dark": "#3E4552", "strength": 0.88,
        "node_tints": (("flywheel", "#FFE086"),),
    },
    "boiler": {
        "body": "#76A0B8", "metal": "#E4DFD4", "accent": "#E89652", "dark": "#3E4552", "strength": 0.88,
        "node_tints": (),
    },
    "rocket-silo": {
        "body": "#E2D9C6", "metal": "#A2B8CE", "accent": "#EA8854", "dark": "#3C4350", "strength": 0.85,
        "node_tints": (("door_silo", "#F4EEE2"), ("fan_silo", "#FFD87A"), ("lift_silo", "#F5B480")),
    },
    "roboport": {
        "body": "#E6DFD2", "metal": "#9CB6D0", "accent": "#EEBA52", "dark": "#3E4654", "strength": 0.86,
        "node_tints": (("door_n", "#A2D4FA"), ("door_s", "#A2D4FA")),
    },
    "beacon": {
        "body": "#D6CFC2", "metal": "#A6BACE", "accent": "#E68A58", "dark": "#3F4654", "strength": 0.82,
        "node_tints": (),
    },
    "electric-furnace": {
        "body": "#7E9EB8", "metal": "#E0DDD4", "accent": "#E89456", "dark": "#3F4652", "strength": 0.86,
        "node_tints": (("spin_fan", "#FFDA78"),),
    },
    "lab": {
        "body": "#E6E2DA", "metal": "#7EB4CA", "accent": "#E49860", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "chemical-plant": {
        "body": "#E2DDD2", "metal": "#7EB5A0", "accent": "#E69A54", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "oil-refinery": {
        "body": "#B4C6D8", "metal": "#E2DED4", "accent": "#E47E56", "dark": "#3E4552", "strength": 0.86,
        "node_tints": (("gear_refinery", "#FFDA78"), ("yoke_refinery", "#F4A478")),
    },
    "radar": {
        "body": "#DDD2BE", "metal": "#8EB2D2", "accent": "#E6B260", "dark": "#404856", "strength": 0.85,
        "node_tints": (("spin_radar", "#DCEEFF"),),
    },
    "accumulator": {
        "body": "#D6DEE6", "metal": "#72ACE0", "accent": "#E8BA64", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "solar-panel": {
        "body": "#D8E0E8", "metal": "#9CB4CC", "accent": "#E4A85E", "dark": "#3D4552", "strength": 0.80,
        "node_tints": (),
    },
    "locomotive": {
        "body": "#DC7264", "metal": "#DCE0E4", "accent": "#EBC062", "dark": "#3B424E", "strength": 0.88,
        "node_tints": (("wheel_rail", "#5C6472"),),
    },
    "cargo-wagon": {
        "body": "#D8AE76", "metal": "#CBD4DC", "accent": "#E69458", "dark": "#3E4552", "strength": 0.86,
        "node_tints": (("wheel_rail", "#5C6472"),),
    },
    "fluid-wagon": {
        "body": "#86B2CC", "metal": "#E4E0D6", "accent": "#E6A45C", "dark": "#3E4552", "strength": 0.86,
        "node_tints": (("wheel_rail", "#5C6472"),),
    },
    "artillery-wagon": {
        "body": "#C87A68", "metal": "#BAC6D2", "accent": "#E8BE62", "dark": "#3C4350", "strength": 0.86,
        "node_tints": (("wheel_rail", "#5C6472"), ("barrel", "#B0C8E0")),
    },
    "centrifuge": {
        "body": "#D6DED8", "metal": "#88C688", "accent": "#E8BA60", "dark": "#3E4652", "strength": 0.84,
        "node_tints": (),
    },
    "nuclear-reactor": {
        "body": "#88A6B8", "metal": "#DCE0D8", "accent": "#94D278", "dark": "#3D4552", "strength": 0.84,
        "node_tints": (),
    },
    "heat-exchanger": {
        "body": "#D8926E", "metal": "#DCE0E4", "accent": "#EBC062", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "steam-turbine": {
        "body": "#7CA6BE", "metal": "#E2E4E6", "accent": "#E69C5A", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "gun-turret": {
        "body": "#C8B488", "metal": "#B8C6D4", "accent": "#E6945A", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "laser-turret": {
        "body": "#E2E4EC", "metal": "#86B2DE", "accent": "#E67A72", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "flamethrower-turret": {
        "body": "#DC8866", "metal": "#C6D0DA", "accent": "#ECC264", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "artillery-turret": {
        "body": "#C8826C", "metal": "#B8C6D4", "accent": "#E8BE62", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "substation": {
        "body": "#9EB4C8", "metal": "#D8E0E8", "accent": "#E69858", "dark": "#3E4654", "strength": 0.82,
        "node_tints": (),
    },
    "medium-electric-pole": {
        "body": "#9EB4C8", "metal": "#D8E0E8", "accent": "#E69858", "dark": "#3E4654", "strength": 0.82,
        "node_tints": (),
    },
    "big-electric-pole": {
        "body": "#9EB4C8", "metal": "#D8E0E8", "accent": "#E69858", "dark": "#3E4654", "strength": 0.82,
        "node_tints": (),
    },
    "pumpjack": {
        "body": "#86AAC0", "metal": "#DDE0DC", "accent": "#E69C5A", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "offshore-pump": {
        "body": "#86AAC0", "metal": "#DDE0DC", "accent": "#E69C5A", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "storage-tank": {
        "body": "#86AAC0", "metal": "#DDE0DC", "accent": "#E69C5A", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "pump": {
        "body": "#86AAC0", "metal": "#DDE0DC", "accent": "#E69C5A", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    # Extra Nauvis & logistics heroes (extra detail & cohesive Cozy tones)
    "burner-mining-drill": {
        "body": "#C8B89C", "metal": "#9EB0C2", "accent": "#E88B54", "dark": "#404652", "strength": 0.85,
        "node_tints": (),
    },
    "gate": {
        "body": "#D6CBB8", "metal": "#B8C4D2", "accent": "#E8B65A", "dark": "#434A56", "strength": 0.84,
        "node_tints": (),
    },
    "gate-old": {
        "body": "#D6CBB8", "metal": "#B8C4D2", "accent": "#E8B65A", "dark": "#434A56", "strength": 0.84,
        "node_tints": (),
    },
    "small-lamp": {
        "body": "#E4DDD0", "metal": "#9CB6CE", "accent": "#F0C866", "dark": "#3F4654", "strength": 0.84,
        "node_tints": (),
    },
    "land-mine": {
        "body": "#8BA488", "metal": "#C8D0D8", "accent": "#E67262", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "lane-splitter": {
        "body": "#EBC254", "metal": "#C8D4E2", "accent": "#E68E54", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "loader": {
        "body": "#E8BA54", "metal": "#C6D2E0", "accent": "#E68254", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "loader-1x1": {
        "body": "#E8BA54", "metal": "#C6D2E0", "accent": "#E68254", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "train-stop": {
        "body": "#DC7466", "metal": "#DCE2EA", "accent": "#ECC062", "dark": "#3D4452", "strength": 0.86,
        "node_tints": (),
    },
    "rail-signal": {
        "body": "#D8D0C0", "metal": "#96B0CA", "accent": "#E88E56", "dark": "#3F4654", "strength": 0.84,
        "node_tints": (),
    },
    "rail-chain-signal": {
        "body": "#D8D0C0", "metal": "#7EB4DE", "accent": "#E8BA5C", "dark": "#3F4654", "strength": 0.84,
        "node_tints": (),
    },
    "rail-support": {
        "body": "#D4CAB8", "metal": "#9EB0C4", "accent": "#E2B266", "dark": "#434A56", "strength": 0.82,
        "node_tints": (),
    },
    "rail-ramp": {
        "body": "#D6CCBA", "metal": "#AAB8C8", "accent": "#E4B262", "dark": "#434A56", "strength": 0.82,
        "node_tints": (),
    },
    "arithmetic-combinator": {
        "body": "#C8B8A2", "metal": "#DCE4EC", "accent": "#76B2DC", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "decider-combinator": {
        "body": "#B8C8B4", "metal": "#DCE4EC", "accent": "#E8925C", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "constant-combinator": {
        "body": "#D8C8AE", "metal": "#DCE4EC", "accent": "#78BE8C", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "selector-combinator": {
        "body": "#C2BED8", "metal": "#DCE4EC", "accent": "#E8B65C", "dark": "#404856", "strength": 0.84,
        "node_tints": (),
    },
    "power-switch": {
        "body": "#D8C8B2", "metal": "#9EB6CE", "accent": "#E8845A", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "programmable-speaker": {
        "body": "#C8B8A4", "metal": "#D6DFE8", "accent": "#E8A258", "dark": "#3F4654", "strength": 0.84,
        "node_tints": (),
    },
    "display-panel": {
        "body": "#D6CFC0", "metal": "#9BB6CE", "accent": "#7CBEE8", "dark": "#3F4654", "strength": 0.84,
        "node_tints": (),
    },
    "logistic-robot": {
        "body": "#F0EAE0", "metal": "#9CB8D4", "accent": "#EEB854", "dark": "#3E4654", "strength": 0.86,
        "node_tints": (),
    },
    "construction-robot": {
        "body": "#F0EAE0", "metal": "#E8B658", "accent": "#7EB6DC", "dark": "#3E4654", "strength": 0.86,
        "node_tints": (),
    },
    "defender": {
        "body": "#9EB4C8", "metal": "#E2E6EE", "accent": "#78B8E0", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "distractor": {
        "body": "#D8B67A", "metal": "#E2E6EE", "accent": "#EA885E", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "destroyer": {
        "body": "#D4847A", "metal": "#E2E6EE", "accent": "#988CE0", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "capture-robot": {
        "body": "#D8E0D4", "metal": "#7EC0A8", "accent": "#EA945E", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "market": {
        "body": "#E6D8C2", "metal": "#7EB6D6", "accent": "#E88A66", "dark": "#424956", "strength": 0.84,
        "node_tints": (),
    },
    "rocket-silo-rocket": {
        "body": "#F2EDE4", "metal": "#A8BED4", "accent": "#EA7E52", "dark": "#3D4452", "strength": 0.86,
        "node_tints": (),
    },
    "cargo-landing-pad": {
        "body": "#E0D7C6", "metal": "#9EB6CE", "accent": "#EA9A56", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "crude-oil": {
        "body": "#36465E", "metal": "#546E8A", "accent": "#7898B8", "dark": "#263042", "strength": 0.72,
        "node_tints": (),
    },
    "fish": {
        "body": "#EE8A5C", "metal": "#F6D4A8", "accent": "#E86652", "dark": "#6E4A42", "strength": 0.82,
        "node_tints": (),
    },
    "infinity-cargo-wagon": {
        "body": "#9E8AC8", "metal": "#D8DCE4", "accent": "#ECC062", "dark": "#3E4552", "strength": 0.86,
        "node_tints": (),
    },
    # Space Age & late-game structures
    "foundry": {
        "body": "#B48674", "metal": "#D8DCE2", "accent": "#EE9850", "dark": "#3D4350", "strength": 0.84,
        "node_tints": (),
    },
    "electromagnetic-plant": {
        "body": "#8E9EC8", "metal": "#DCE4F0", "accent": "#E882A8", "dark": "#3D4454", "strength": 0.84,
        "node_tints": (),
    },
    "biochamber": {
        "body": "#9AC28E", "metal": "#E4DFD4", "accent": "#E89A64", "dark": "#3F4754", "strength": 0.84,
        "node_tints": (),
    },
    "cryogenic-plant": {
        "body": "#B4D6EE", "metal": "#E8EEF4", "accent": "#6EACE0", "dark": "#3E4858", "strength": 0.84,
        "node_tints": (),
    },
    "big-mining-drill": {
        "body": "#C8986E", "metal": "#D0DAE4", "accent": "#ECBA58", "dark": "#3E4452", "strength": 0.84,
        "node_tints": (),
    },
    "recycler": {
        "body": "#9EAAB8", "metal": "#D8DFE6", "accent": "#E69C54", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "space-platform-hub": {
        "body": "#E4E2DC", "metal": "#92B2D2", "accent": "#EA9A56", "dark": "#3D4552", "strength": 0.84,
        "node_tints": (),
    },
    "thruster": {
        "body": "#BCC6D2", "metal": "#E0E4EA", "accent": "#EA8252", "dark": "#3C4250", "strength": 0.84,
        "node_tints": (),
    },
    "asteroid-collector": {
        "body": "#C8D0DA", "metal": "#8EB2D2", "accent": "#E8B458", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "crusher": {
        "body": "#B8C2CC", "metal": "#E0DDD4", "accent": "#E89658", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "agricultural-tower": {
        "body": "#9CC08C", "metal": "#D8DFD8", "accent": "#E6B25E", "dark": "#3F4652", "strength": 0.84,
        "node_tints": (),
    },
    "heating-tower": {
        "body": "#D48C6C", "metal": "#DCE0E4", "accent": "#EEBA5A", "dark": "#3E4552", "strength": 0.84,
        "node_tints": (),
    },
    "biolab": {
        "body": "#D6E2D6", "metal": "#86C296", "accent": "#E8927A", "dark": "#3E4652", "strength": 0.84,
        "node_tints": (),
    },
    "fusion-reactor": {
        "body": "#90AEE0", "metal": "#E2E8F2", "accent": "#76D8EE", "dark": "#3B4456", "strength": 0.84,
        "node_tints": (),
    },
    "fusion-generator": {
        "body": "#7CA6D8", "metal": "#E4E8F0", "accent": "#76D8EE", "dark": "#3B4456", "strength": 0.84,
        "node_tints": (),
    },
    "lightning-rod": {
        "body": "#98AFC6", "metal": "#DCE4EE", "accent": "#82C6EE", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "lightning-collector": {
        "body": "#86A6C8", "metal": "#E0E6F0", "accent": "#82C6EE", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "tesla-turret": {
        "body": "#D4DCE8", "metal": "#7EB6E8", "accent": "#A68EE0", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "rocket-turret": {
        "body": "#C8B88C", "metal": "#B8C6D4", "accent": "#E6825C", "dark": "#3E4654", "strength": 0.84,
        "node_tints": (),
    },
    "railgun-turret": {
        "body": "#B8C4D4", "metal": "#E0E6EE", "accent": "#76C4E8", "dark": "#3D4554", "strength": 0.84,
        "node_tints": (),
    },
}

_FAMILY_PREFIX_PROFILES = (
    ("pipe-", {"body": "#90ABC2", "metal": "#DCE2E8", "accent": "#E69C5E", "dark": "#404856", "strength": 0.82, "node_tints": ()}),
    ("heat-pipe", {"body": "#D68E68", "metal": "#E6B476", "accent": "#EBC264", "dark": "#424652", "strength": 0.82, "node_tints": ()}),
    ("straight-rail", {"body": "#A87E5A", "metal": "#CED8E4", "accent": "#D8C8AE", "dark": "#434854", "strength": 0.82, "node_tints": ()}),
    ("half-diagonal-rail", {"body": "#A87E5A", "metal": "#CED8E4", "accent": "#D8C8AE", "dark": "#434854", "strength": 0.82, "node_tints": ()}),
    ("curved-rail", {"body": "#A87E5A", "metal": "#CED8E4", "accent": "#D8C8AE", "dark": "#434854", "strength": 0.82, "node_tints": ()}),
    ("elevated-", {"body": "#C6BCA8", "metal": "#CED8E4", "accent": "#D8C8AE", "dark": "#434854", "strength": 0.82, "node_tints": ()}),
    ("legacy-", {"body": "#A87E5A", "metal": "#CED8E4", "accent": "#D8C8AE", "dark": "#434854", "strength": 0.82, "node_tints": ()}),
    ("crash-site-", {"body": "#E4D9C6", "metal": "#9CB4CA", "accent": "#E6825E", "dark": "#434956", "strength": 0.84, "node_tints": ()}),
    ("cliff-", {"body": "#C6A486", "metal": "#D6C0A6", "accent": "#98B886", "dark": "#766456", "strength": 0.78, "node_tints": ()}),
    ("cargo-bay", {"body": "#DCD8D0", "metal": "#9CB4CC", "accent": "#EA9A56", "dark": "#3E4654", "strength": 0.84, "node_tints": ()}),
    ("cargo-pod", {"body": "#E2DDD2", "metal": "#9EB6CE", "accent": "#EA9256", "dark": "#3E4654", "strength": 0.84, "node_tints": ()}),
    ("landing-pad", {"body": "#E0D7C6", "metal": "#9EB6CE", "accent": "#EA9A56", "dark": "#3E4552", "strength": 0.84, "node_tints": ()}),
    ("dead-", {"body": "#9E7E62", "metal": "#B89A7C", "accent": "#C8AD8E", "dark": "#5E4B3C", "strength": 0.78, "node_tints": ()}),
    ("dry-", {"body": "#9E7E62", "metal": "#B89A7C", "accent": "#C8AD8E", "dark": "#5E4B3C", "strength": 0.78, "node_tints": ()}),
    ("one-way-valve", {"body": "#9AB4CA", "metal": "#E4E8EE", "accent": "#E8B25C", "dark": "#404856", "strength": 0.84, "node_tints": ()}),
    ("overflow-valve", {"body": "#9AB4CA", "metal": "#E4E8EE", "accent": "#E67C6E", "dark": "#404856", "strength": 0.84, "node_tints": ()}),
    ("top-up-valve", {"body": "#9AB4CA", "metal": "#E4E8EE", "accent": "#78C496", "dark": "#404856", "strength": 0.84, "node_tints": ()}),
)


def _resolve_entity_profile(stem, is_item):
    if stem in ENTITY_ACCENT_PROFILES:
        return ENTITY_ACCENT_PROFILES[stem]
    base = stem
    for sfx in ("-east", "-south", "-west", "-ne", "-rich", "-sparse"):
        if base.endswith(sfx):
            base = base[:-len(sfx)]
            if base in ENTITY_ACCENT_PROFILES:
                return ENTITY_ACCENT_PROFILES[base]
    for prefix, prof in _FAMILY_PREFIX_PROFILES:
        if stem.startswith(prefix) or base.startswith(prefix):
            return prof
    return DEFAULT_ITEM_PROFILE if is_item else DEFAULT_ENTITY_PROFILE

_STUB_PNG_BYTES = None


def _stub_png_bytes():
    global _STUB_PNG_BYTES
    if _STUB_PNG_BYTES is None:
        buf = io.BytesIO()
        Image.new("RGB", (1, 1), (224, 218, 208)).save(buf, format="PNG", optimize=True)
        _STUB_PNG_BYTES = buf.getvalue()
    return _STUB_PNG_BYTES


def _rgb_to_hsv(rgb):
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    mx = np.maximum(np.maximum(r, g), b)
    mn = np.minimum(np.minimum(r, g), b)
    d = mx - mn
    s = np.where(mx > 1e-5, d / np.maximum(mx, 1e-5), 0.0)
    h = np.zeros_like(mx)
    nz = d > 1e-5
    rm = nz & (mx == r)
    gm = nz & (mx == g) & (~rm)
    bm = nz & (~rm) & (~gm)
    h[rm] = 60.0 * (((g[rm] - b[rm]) / d[rm]) % 6.0)
    h[gm] = 60.0 * (((b[gm] - r[gm]) / d[gm]) + 2.0)
    h[bm] = 60.0 * (((r[bm] - g[bm]) / d[bm]) + 4.0)
    return h, s, mx


def _hsv_to_rgb(h, s, v):
    h6 = (h % 360.0) / 60.0
    i = np.floor(h6).astype(np.int32) % 6
    f = h6 - np.floor(h6)
    p = v * (1.0 - s)
    q = v * (1.0 - f * s)
    t = v * (1.0 - (1.0 - f) * s)
    r = np.choose(i, [v, q, p, p, t, v])
    g = np.choose(i, [t, v, v, q, p, p])
    b = np.choose(i, [p, p, t, v, v, q])
    return np.stack([r, g, b], axis=-1).astype(np.float32)


def _smoothstep(edge0, edge1, x):
    denom = edge1 - edge0
    if abs(denom) < 1e-6:
        return np.zeros_like(x, dtype=np.float32)
    t = np.clip((x - edge0) / denom, 0.0, 1.0)
    return (t * t * (3.0 - 2.0 * t)).astype(np.float32)


def _lift_factor_hsv(r, g, b):
    sr = _lin_to_srgb_scalar(r)
    sg = _lin_to_srgb_scalar(g)
    sb = _lin_to_srgb_scalar(b)
    mx = max(sr, sg, sb)
    mn = min(sr, sg, sb)
    d = mx - mn
    s = (d / mx) if mx > 1e-5 else 0.0
    v = mx
    if d <= 1e-5:
        h = 0.0
    elif mx == sr:
        h = 60.0 * (((sg - sb) / d) % 6.0)
    elif mx == sg:
        h = 60.0 * (((sb - sr) / d) + 2.0)
    else:
        h = 60.0 * (((sr - sg) / d) + 4.0)
    v_out = max(0.0, min(0.94, 0.16 + 0.80 * (v ** 0.72)))
    s_out = max(s, min(0.82, (s ** 0.75) * 1.25)) if s > 0.06 else s
    h6 = (h % 360.0) / 60.0
    idx = int(math.floor(h6)) % 6
    f = h6 - math.floor(h6)
    p = v_out * (1.0 - s_out)
    q = v_out * (1.0 - f * s_out)
    t = v_out * (1.0 - (1.0 - f) * s_out)
    out_s = (
        (v_out, t, p), (q, v_out, p), (p, v_out, t),
        (p, q, v_out), (t, p, v_out), (v_out, p, q),
    )[idx]
    return [_srgb_to_lin_scalar(c) for c in out_s]


def _bilateral_pass(rgb, radius=2, sigma_color=0.16):
    pad = np.pad(rgb, ((radius, radius), (radius, radius), (0, 0)), mode="edge")
    h, w, _ = rgb.shape
    num = np.zeros_like(rgb)
    den = np.zeros((h, w, 1), dtype=np.float32)
    inv_2sig2 = 1.0 / (2.0 * sigma_color * sigma_color)
    for dy in range(-radius, radius + 1):
        for dx in range(-radius, radius + 1):
            ws = math.exp(-(dx * dx + dy * dy) / 3.5)
            nbr = pad[radius + dy:radius + dy + h, radius + dx:radius + dx + w, :]
            d2 = np.sum((nbr - rgb) ** 2, axis=2, keepdims=True)
            wt = ws * np.exp(-d2 * inv_2sig2)
            num += nbr * wt
            den += wt
    return num / np.maximum(den, 1e-5)


def _cozy_filter_albedo(raw_bytes, orm_bytes=None, profile=None, is_creature=False):
    """UV-island-aware painterly simplification with ORM-guided rich storybook accent separation."""
    pil = Image.open(io.BytesIO(raw_bytes))
    has_alpha = pil.mode in ("RGBA", "LA") or (pil.mode == "P" and "transparency" in pil.info)
    if has_alpha:
        pil = pil.convert("RGBA")
        if max(pil.size) > 256:
            scale = 256.0 / float(max(pil.size))
            pil = pil.resize((max(1, int(round(pil.width * scale))), max(1, int(round(pil.height * scale)))), Image.Resampling.LANCZOS)
        rgb_img = pil.convert("RGB")
        alpha = np.array(pil.split()[3], dtype=np.uint8)[..., None]
    else:
        pil = pil.convert("RGB")
        if max(pil.size) > 256:
            scale = 256.0 / float(max(pil.size))
            pil = pil.resize((max(1, int(round(pil.width * scale))), max(1, int(round(pil.height * scale)))), Image.Resampling.LANCZOS)
        rgb_img = pil
        alpha = None

    arr_u8 = np.array(rgb_img, dtype=np.uint8)
    rgb_orig = arr_u8.astype(np.float32) / 255.0

    # Detect UV-atlas gutters (black background for opaque textures, or transparent cutout margins)
    fg_luma = np.max(arr_u8, axis=2) > 5
    if alpha is not None and float((alpha[..., 0] > 5).mean()) < 0.995:
        fg = (alpha[..., 0] > 5) & fg_luma
    else:
        fg = fg_luma
    has_gutter = 0.03 < float(fg.mean()) < 0.995

    if has_gutter:
        _, edt_idx = ndimage.distance_transform_edt(~fg, return_indices=True)
        rgb_work = rgb_orig[edt_idx[0], edt_idx[1]]
        work_img = Image.fromarray(np.round(rgb_work * 255.0).astype(np.uint8), mode="RGB")
    else:
        edt_idx = None
        rgb_work = rgb_orig
        work_img = rgb_img

    met = None
    if orm_bytes is not None:
        orm_pil = Image.open(io.BytesIO(orm_bytes)).convert("RGB")
        if orm_pil.size != rgb_img.size:
            orm_pil = orm_pil.resize(rgb_img.size, Image.Resampling.BILINEAR)
        met = (np.array(orm_pil, dtype=np.float32) / 255.0)[..., 2]
        if has_gutter and edt_idx is not None:
            met = met[edt_idx[0], edt_idx[1]]
        met = ndimage.uniform_filter(met, size=3).astype(np.float32)

    # Strong intra-island noise & rust removal (5x5 median + dual 5x5 bilateral)
    rgb_med = np.array(work_img.filter(ImageFilter.MedianFilter(size=5)), dtype=np.float32) / 255.0
    rgb = rgb_work * 0.15 + rgb_med * 0.85
    rgb = _bilateral_pass(rgb, radius=2, sigma_color=0.15)
    rgb = _bilateral_pass(rgb, radius=2, sigma_color=0.13)

    # Per-UV-island dominant-color & metallic-role flattening
    if has_gutter:
        labels, _n_islands = ndimage.label(fg)
        slices = ndimage.find_objects(labels)
        for iid, sl in enumerate(slices, start=1):
            if sl is None:
                continue
            mask = labels[sl] == iid
            if int(mask.sum()) < 12:
                continue
            sub = rgb[sl]
            vals = sub[mask]
            med = np.median(vals, axis=0, keepdims=True)
            dist = np.linalg.norm(vals - med, axis=1, keepdims=True)
            sim = np.exp(-((dist / 0.16) ** 2))
            sub[mask] = vals * (1.0 - 0.62 * sim) + med * (0.62 * sim)
            if met is not None:
                sub_m = met[sl]
                m_vals = sub_m[mask]
                m_med = float(np.median(m_vals))
                sim_1d = sim[:, 0]
                sub_m[mask] = m_vals * (1.0 - 0.55 * sim_1d) + m_med * (0.55 * sim_1d)

    H, S, V = _rgb_to_hsv(rgb)

    if is_creature:
        V_out = np.clip(0.16 + 0.82 * np.power(np.clip(V, 0.0, 1.0), 0.75), 0.0, 0.94)
        S_out = np.clip(S * 1.15, 0.0, 0.75)
        rgb = np.clip(_hsv_to_rgb(H, S_out, V_out), 0.0, 1.0)
    else:
        if profile is None:
            profile = DEFAULT_ENTITY_PROFILE
        if fg.any():
            v_p12 = float(np.clip(np.percentile(V[fg], 12), 0.12, 0.28))
            v_p92 = float(np.clip(np.percentile(V[fg], 92), 0.44, 0.88))
            s_hi = max(0.19, float(np.percentile(S[fg], 68)))
        else:
            v_p12, v_p92, s_hi = 0.18, 0.60, 0.24

        t_v = np.clip((V - v_p12) / max(v_p92 - v_p12, 0.18), 0.0, 1.0)
        v_adapt = 0.24 + 0.62 * np.power(t_v, 0.78)
        v_abs = 0.16 + 0.78 * np.power(np.clip(V, 0.0, 1.0), 0.68)
        V_lift = np.clip(0.65 * v_adapt + 0.35 * v_abs, 0.20, 0.92)

        # Preserved chromatic accent layer (blues, teals, greens, reds, vivid yellows/brass)
        brown_band = _smoothstep(8.0, 16.0, H) * (1.0 - _smoothstep(44.0, 54.0, H))
        non_brown = _smoothstep(0.10, 0.22, S) * (1.0 - brown_band)
        vivid_warm = _smoothstep(0.30, 0.46, S) * _smoothstep(0.24, 0.36, V)
        w_keep_hue = np.clip(np.maximum(non_brown, vivid_warm), 0.0, 1.0)
        S_vivid = np.clip(np.power(np.clip(S, 0.0, 1.0), 0.60) * 1.50, S, 0.78)
        V_vivid = np.clip(V_lift * 1.04, 0.24, 0.94)
        rgb_vivid = _hsv_to_rgb(H, S_vivid, V_vivid)

        # ORM-guided 4-role painted layer (dark chassis, chromatic accent, cool metal, painted body)
        if met is None:
            met_use = _smoothstep(0.34, 0.50, V) * (1.0 - _smoothstep(0.12, 0.28, S))
        else:
            met_use = met

        w_dark = _smoothstep(0.29, 0.17, V)
        warm_hue = _smoothstep(6.0, 16.0, H) * (1.0 - _smoothstep(48.0, 60.0, H))
        w_accent = (1.0 - w_dark) * warm_hue * _smoothstep(s_hi - 0.04, s_hi + 0.08, S) * _smoothstep(0.24, 0.34, V)
        rem = np.clip(1.0 - w_dark - w_accent, 0.0, 1.0)
        w_metal = rem * _smoothstep(0.42, 0.60, met_use)
        w_body = rem - w_metal

        c_body = np.array(hex_to_srgb(profile["body"]), dtype=np.float32)
        c_metal = np.array(hex_to_srgb(profile["metal"]), dtype=np.float32)
        c_accent = np.array(hex_to_srgb(profile["accent"]), dtype=np.float32)
        c_dark = np.array(hex_to_srgb(profile["dark"]), dtype=np.float32)

        c_role = (
            w_dark[..., None] * c_dark
            + w_accent[..., None] * c_accent
            + w_metal[..., None] * c_metal
            + w_body[..., None] * c_body
        )
        h_r, s_r, v_r = _rgb_to_hsv(c_role)
        v_mod = np.clip(v_r * (0.82 + 0.28 * t_v), 0.18, 0.94)
        rgb_role = _hsv_to_rgb(h_r, s_r, v_mod)

        strength = float(profile.get("strength", 0.62))
        rgb_base_vivid = _hsv_to_rgb(H, np.clip(np.power(np.clip(S, 0.0, 1.0), 0.72) * 1.25, S, 0.72), V_lift)
        rgb_painted = rgb_base_vivid * (1.0 - strength) + rgb_role * strength
        rgb = np.clip(rgb_painted * (1.0 - w_keep_hue[..., None]) + rgb_vivid * w_keep_hue[..., None], 0.0, 1.0)

    # Re-flood UV gutters after grading so mipmaps never bleed dark seams
    if has_gutter and edt_idx is not None:
        rgb[~fg] = rgb[edt_idx[0][~fg], edt_idx[1][~fg]]

    out_rgb = np.round(rgb * 255.0).astype(np.uint8)
    if alpha is not None:
        out_img = Image.fromarray(np.concatenate([out_rgb, alpha], axis=2), mode="RGBA")
    else:
        out_img = Image.fromarray(out_rgb, mode="RGB")
    buf = io.BytesIO()
    out_img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def cozy_quick_pass_glb(src_path, dst_path, is_item=False):
    doc, bin_chunk = read_glb(src_path)
    doc = json.loads(json.dumps(doc))  # deep copy

    stem = os.path.basename(src_path)[:-4].lower()
    textures = doc.get("textures", [])
    images = doc.get("images", [])
    materials = doc.get("materials", [])
    buffer_views = doc.get("bufferViews", [])
    nodes = doc.get("nodes", [])
    meshes = doc.get("meshes", [])

    is_creature = any(kw in stem for kw in CREATURE_KEYWORDS) or any(
        str(m.get("name", "")).lower() in CREATURE_MAT_NAMES for m in materials
    )
    profile = _resolve_entity_profile(stem, is_item)

    # Map albedo images -> ORM images BEFORE stripping metallicRoughnessTexture
    albedo_imgs = set()
    emissive_imgs = set()
    emissive_mats = set()
    glass_mats = set()
    albedo_orm_map = {}

    for mi, mat in enumerate(materials):
        pbr = mat.get("pbrMetallicRoughness", {})
        bc_ref = pbr.get("baseColorTexture")
        mr_ref = pbr.get("metallicRoughnessTexture")
        bc_src = None
        if isinstance(bc_ref, dict) and "index" in bc_ref:
            ti = bc_ref["index"]
            if 0 <= ti < len(textures) and "source" in textures[ti]:
                bc_src = textures[ti]["source"]
                albedo_imgs.add(bc_src)
        if bc_src is not None and isinstance(mr_ref, dict) and "index" in mr_ref:
            ti = mr_ref["index"]
            if 0 <= ti < len(textures) and "source" in textures[ti]:
                albedo_orm_map.setdefault(bc_src, textures[ti]["source"])

        mat.pop("normalTexture", None)
        mat.pop("occlusionTexture", None)
        pbr.pop("metallicRoughnessTexture", None)

        em_ref = mat.get("emissiveTexture")
        if isinstance(em_ref, dict) and "index" in em_ref:
            ti = em_ref["index"]
            if 0 <= ti < len(textures) and "source" in textures[ti]:
                emissive_imgs.add(textures[ti]["source"])

        mname = str(mat.get("name", "")).lower()
        em_fac = mat.get("emissiveFactor", [0.0, 0.0, 0.0])
        is_emissive = (
            any(float(v) > 0.001 for v in em_fac)
            or any(k in mname for k in ("light", "glow", "fire", "spark", "arc", "lamp"))
        )
        is_glass = "glass" in mname

        if is_glass:
            glass_mats.add(mi)
            pbr["roughnessFactor"] = 0.35
            pbr["metallicFactor"] = 0.05
        elif is_emissive:
            emissive_mats.add(mi)
            pbr["roughnessFactor"] = 0.55
            pbr["metallicFactor"] = 0.00
        else:
            pbr["roughnessFactor"] = 0.84
            pbr["metallicFactor"] = 0.04

        bcf = list(pbr.get("baseColorFactor", [1.0, 1.0, 1.0, 1.0]))
        if len(bcf) >= 3 and not is_creature and bc_src is None and not is_emissive and not is_glass:
            raw_mname = str(mat.get("name", "")).lower()
            remap_hex = FACTOR_COZY_REMAP.get(raw_mname)
            if remap_hex is not None:
                lin_c = hex_to_linear(remap_hex)
                bcf[0], bcf[1], bcf[2] = lin_c[0], lin_c[1], lin_c[2]
                pbr["baseColorFactor"] = bcf
            else:
                r0, g0, b0 = float(bcf[0]), float(bcf[1]), float(bcf[2])
                if not (abs(r0 - 1.0) < 1e-4 and abs(g0 - 1.0) < 1e-4 and abs(b0 - 1.0) < 1e-4):
                    r1, g1, b1 = _lift_factor_hsv(r0, g0, b0)
                    bcf[0], bcf[1], bcf[2] = r1, g1, b1
                    pbr["baseColorFactor"] = bcf
        mat["pbrMetallicRoughness"] = pbr

    # Apply per-node accent tints without mutating shared meshes or non-albedo materials
    node_tints = () if is_creature else profile.get("node_tints", ())
    if node_tints and nodes and meshes:
        node_tint_key = {}
        mesh_tint_sets = {}
        for ni, node in enumerate(nodes):
            mi_idx = node.get("mesh")
            if mi_idx is None:
                continue
            nname = str(node.get("name", "")).lower()
            matched = None
            for substr, hex_mult in node_tints:
                if substr in nname:
                    matched = (substr, hex_mult)
                    break
            node_tint_key[ni] = matched
            mesh_tint_sets.setdefault(mi_idx, set()).add(matched)

        tinted_mesh_cache = {}
        tinted_mat_cache = {}
        for ni, matched in node_tint_key.items():
            if matched is None:
                continue
            orig_mi = nodes[ni]["mesh"]
            cache_k = (orig_mi, matched)
            if cache_k in tinted_mesh_cache:
                nodes[ni]["mesh"] = tinted_mesh_cache[cache_k]
                continue
            if len(mesh_tint_sets.get(orig_mi, ())) > 1:
                target_mesh = json.loads(json.dumps(meshes[orig_mi]))
                target_mi = len(meshes)
                meshes.append(target_mesh)
                nodes[ni]["mesh"] = target_mi
            else:
                target_mesh = meshes[orig_mi]
                target_mi = orig_mi
            tinted_mesh_cache[cache_k] = target_mi

            substr, hex_mult = matched
            lin_mult = hex_to_linear(hex_mult)
            for prim in target_mesh.get("primitives", []):
                orig_mat_i = prim.get("material")
                if orig_mat_i is None or not (0 <= orig_mat_i < len(materials)):
                    continue
                if orig_mat_i in emissive_mats or orig_mat_i in glass_mats:
                    continue
                orig_pbr = materials[orig_mat_i].get("pbrMetallicRoughness", {})
                if "baseColorTexture" not in orig_pbr:
                    continue
                mat_k = (orig_mat_i, matched)
                if mat_k not in tinted_mat_cache:
                    new_mat = json.loads(json.dumps(materials[orig_mat_i]))
                    orig_name = str(new_mat.get("name", f"mat_{orig_mat_i}"))
                    new_mat["name"] = f"{orig_name}_cozy_{substr}"
                    npbr = new_mat.get("pbrMetallicRoughness", {})
                    obcf = list(npbr.get("baseColorFactor", [1.0, 1.0, 1.0, 1.0]))
                    npbr["baseColorFactor"] = [
                        float(obcf[0]) * lin_mult[0],
                        float(obcf[1]) * lin_mult[1],
                        float(obcf[2]) * lin_mult[2],
                        float(obcf[3]) if len(obcf) > 3 else 1.0,
                    ]
                    new_mat["pbrMetallicRoughness"] = npbr
                    new_mat_i = len(materials)
                    materials.append(new_mat)
                    tinted_mat_cache[mat_k] = new_mat_i
                prim["material"] = tinted_mat_cache[mat_k]

    # Map image index -> raw original bytes so albedo can read paired ORM bytes
    img_raw_map = {}
    for ii, im in enumerate(images):
        bv_i = im.get("bufferView")
        if bv_i is not None and 0 <= bv_i < len(buffer_views):
            bv = buffer_views[bv_i]
            old_off = bv.get("byteOffset", 0)
            old_len = bv["byteLength"]
            img_raw_map[ii] = bin_chunk[old_off:old_off + old_len]

    # Rebuild bufferViews cleanly: simplify kept albedo textures, shrink unreferenced ORM/normal stubs
    bv_to_img = {}
    for ii, im in enumerate(images):
        if "bufferView" in im:
            bv_to_img.setdefault(im["bufferView"], []).append(ii)

    new_bin = bytearray()
    for bv_idx, bv in enumerate(buffer_views):
        pad = (-len(new_bin)) % 4
        if pad:
            new_bin.extend(b"\x00" * pad)
        old_off = bv.get("byteOffset", 0)
        old_len = bv["byteLength"]
        raw = bin_chunk[old_off:old_off + old_len]

        img_idxs = bv_to_img.get(bv_idx)
        if img_idxs:
            alb_match = [ii for ii in img_idxs if ii in albedo_imgs]
            if alb_match:
                orm_idx = albedo_orm_map.get(alb_match[0])
                orm_raw = img_raw_map.get(orm_idx) if orm_idx is not None else None
                raw = _cozy_filter_albedo(raw, orm_bytes=orm_raw, profile=profile, is_creature=is_creature)
                for ii in img_idxs:
                    images[ii]["mimeType"] = "image/png"
            elif not any(ii in emissive_imgs for ii in img_idxs):
                raw = _stub_png_bytes()
                for ii in img_idxs:
                    images[ii]["mimeType"] = "image/png"

        bv["byteOffset"] = len(new_bin)
        bv["byteLength"] = len(raw)
        new_bin.extend(raw)

    if doc.get("buffers"):
        pad = (-len(new_bin)) % 4
        if pad:
            new_bin.extend(b"\x00" * pad)
        doc["buffers"][0]["byteLength"] = len(new_bin)

    write_glb(dst_path, doc, new_bin)


def _quick_pass_job(job):
    src_path, dst_path, is_item = job
    cozy_quick_pass_glb(src_path, dst_path, is_item=is_item)


CUSTOM_ORE_ITEMS = {
    "coal", "copper-ore", "iron-ore", "stone", "sulfur", "uranium-ore",
    "calcite", "holmium-ore", "tungsten-ore", "biosulfur", "carbon", "lithium", "ice",
}

BITER_STEMS = {
    "big-biter", "big-biter-attack",
    "big-biter-corpse", "big-biter-corpse-1", "big-biter-corpse-2", "big-biter-corpse-3",
}


def _find_placeholder_entity_files():
    """Return every placeholder .glb filename except Cozy's custom nature, heroes, pipes, splitters & biters."""
    skip_stems = set(NATURE_STEMS) | set(MISSING_STARTER_HEROES) | {"splitter", "lane-splitter"} | BITER_STEMS
    all_glbs = sorted(f for f in os.listdir(PLACEHOLDERS_DIR) if f.endswith(".glb"))
    return [
        fname for fname in all_glbs
        if fname[:-4] not in skip_stems
        and fname[:-4] != "pipe"
        and not fname.startswith("pipe-")
        and fname[:-4] != "heat-pipe"
        and not fname.startswith("heat-pipe-")
    ]


def _clean_old_glbs():
    for d in (OUT_DIR, OUT_ITEMS_DIR):
        if os.path.isdir(d):
            for fname in os.listdir(d):
                if fname.endswith(".glb") or fname.endswith(".glb.tmp"):
                    os.remove(os.path.join(d, fname))


def build_cozy_entities_and_items():
    os.makedirs(OUT_DIR, exist_ok=True)
    os.makedirs(OUT_ITEMS_DIR, exist_ok=True)

    ent_files = _find_placeholder_entity_files()
    jobs = [(os.path.join(PLACEHOLDERS_DIR, f), os.path.join(OUT_DIR, f), False) for f in ent_files]

    item_files = sorted(
        f for f in os.listdir(PLACEHOLDERS_ITEMS_DIR)
        if f.endswith(".glb") and f[:-4] not in CUSTOM_ORE_ITEMS
    ) if os.path.isdir(PLACEHOLDERS_ITEMS_DIR) else []
    jobs.extend((os.path.join(PLACEHOLDERS_ITEMS_DIR, f), os.path.join(OUT_ITEMS_DIR, f), True) for f in item_files)

    workers = min(os.cpu_count() or 4, 12)
    with concurrent.futures.ProcessPoolExecutor(max_workers=workers) as pool:
        list(pool.map(_quick_pass_job, jobs, chunksize=8))

    return len(ent_files), len(item_files)


def write_pack_json():
    os.makedirs(OUT_DIR, exist_ok=True)
    with open(os.path.join(OUT_DIR, "pack.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(PACK_JSON, f, indent="\t")
        f.write("\n")


def verify_cozy_pack():
    """Verify pack.json, tiles, decoratives, nature + hero + quick-pass entity & item GLBs."""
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
    if HERE not in sys.path:
        sys.path.insert(0, HERE)
    import cozy_models_extra
    import build_cozy_icons

    write_pack_json()
    build_all_tiles()
    build_all_decoratives()
    _clean_old_glbs()
    build_nature_models()
    hero_n = build_cozy_heroes()
    extra_counts = cozy_models_extra.build_all_extra_models({
        "HeroBuilder": CozyHeroBuilder,
        "BinBuilder": BinBuilder,
        "PALETTE": COZY_PALETTE,
        "EMISSIVE": COZY_EMISSIVE,
        "read_glb": read_glb,
        "write_glb": write_glb,
        "hex_to_linear": hex_to_linear,
        "hex_to_srgb": hex_to_srgb,
        "OUT_DIR": OUT_DIR,
        "OUT_ITEMS_DIR": OUT_ITEMS_DIR,
        "PLACEHOLDERS_DIR": PLACEHOLDERS_DIR,
        "REPO": REPO,
        "GENERATOR": GENERATOR,
    })
    ent_n, item_n = build_cozy_entities_and_items()
    icon_msg = ""
    if "--skip-icons" not in sys.argv:
        ic_counts = build_cozy_icons.build_all_cozy_icons()
        icon_msg = f", {ic_counts['items']} item icons, {ic_counts['fluids']} fluids, {ic_counts['recipes']} recipes, {ic_counts['signals']} signals"
    tiles_n, decors_n, glb_n = verify_cozy_pack()
    extra_ent_n = sum(v for k, v in extra_counts.items() if k != "extra_items")
    print(
        f"Built Cozy pack v{PACK_JSON['version']} at {OUT_DIR}: "
        f"{tiles_n} tiles (+{tiles_n} roughness), {decors_n} decoratives, "
        f"{glb_n} GLBs (15 trees, 3 rocks, {hero_n} starter heroes, {extra_ent_n} extra Cozy models, "
        f"{ent_n} quick-pass entities, {item_n + extra_counts['extra_items']} items){icon_msg}."
    )


if __name__ == "__main__":
    main()
