#!/usr/bin/env python3
"""Build the Grim Industrial dying-world terrain, decorative, tree & rock pack into models/GrimIndustrial/.

Pure Python + numpy + Pillow (100% GPL-3.0, zero external/Wube assets).

Usage:
    .venv/Scripts/python.exe tools/models/stylized/build_grim_pack.py
"""

import json
import math
import os
import struct

import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
OUT_DIR = os.path.join(REPO, "models", "GrimIndustrial")
TILES_DIR = os.path.join(OUT_DIR, "tiles")
DECORS_DIR = os.path.join(OUT_DIR, "decoratives")

GENERATOR = "Zenith tools/models/stylized/build_grim_pack.py"

PACK_JSON = {
    "name": "GrimIndustrial",
    "short_name": "Grim",
    "version": "1.0.0",
    "author": "Zenith contributors",
    "licence": "GPL-3.0",
    "shading": "pbr",
    "look": "grim-industrial/grim-static",
    "decoratives": {
        "*": {"grass_height": 0.13, "scale": 0.80},
    },
    "description": "Grim Industrial dying-world pack: soot-stained dead earth, oil-slick mud, weathered rusted concrete, withered blackened scrub, gaunt dead/charred trees, and blackened slag boulders.",
}


# ---------------------------------------------------------------------------
# Color & periodic noise helpers
# ---------------------------------------------------------------------------

def _srgb_to_lin_scalar(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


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

    a = g00 + (g10 - g00) * u[None, :]
    b = g01 + (g11 - g01) * u[None, :]
    return a + (b - a) * u[:, None]


def periodic_fbm(size, octaves, seed):
    acc = np.zeros((size, size), dtype=np.float32)
    amp = 1.0
    total = 0.0
    for i, period in enumerate(octaves):
        acc += _periodic_value_noise(size, period, seed + i * 97) * amp
        total += amp
        amp *= 0.5
    return acc / total


def _blend_palette(n_arr, c_low, c_mid, c_high):
    t = np.clip(n_arr, 0.0, 1.0)[..., None]
    c0 = np.array(c_low, dtype=np.float32)
    c1 = np.array(c_mid, dtype=np.float32)
    c2 = np.array(c_high, dtype=np.float32)
    lo = c0 + (c1 - c0) * (t / 0.5)
    hi = c1 + (c2 - c1) * ((t - 0.5) / 0.5)
    return np.where(t <= 0.5, lo, hi)


def _save_tile(name, rgb_arr, rough_val=0.92, rough_arr=None):
    os.makedirs(TILES_DIR, exist_ok=True)
    arr_u8 = np.clip(np.rint(rgb_arr), 0, 255).astype(np.uint8)
    Image.fromarray(arr_u8, mode="RGB").save(os.path.join(TILES_DIR, f"{name}.png"), format="PNG", optimize=True)
    if rough_arr is None:
        r_img = np.full(rgb_arr.shape[:2], int(round(rough_val * 255)), dtype=np.uint8)
    else:
        r_img = np.clip(np.rint(rough_arr * 255.0), 35, 252).astype(np.uint8)
    Image.fromarray(r_img, mode="L").save(os.path.join(TILES_DIR, f"{name}_rough.png"), format="PNG", optimize=True)


# ---------------------------------------------------------------------------
# 23 Dying-world tile textures (256x256 seamless)
# ---------------------------------------------------------------------------

def _build_dead_grass_tile(name, seed, c_low, c_mid, c_high, dead_straw):
    size = 256
    n = periodic_fbm(size, [4, 8, 16, 32], seed)
    soot = periodic_fbm(size, [3, 6, 12], seed + 71)
    grain = periodic_fbm(size, [16, 32, 64], seed + 137)
    arr = _blend_palette(n, c_low, c_mid, c_high)

    # Withered dry stalks & scorched soot patches
    soot_mask = np.clip((soot - 0.52) * 3.0, 0.0, 0.72)[..., None]
    arr = arr * (1.0 - soot_mask * 0.42) + np.array([26, 24, 22], dtype=np.float32) * (soot_mask * 0.42)

    img = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed + 555)
    for _ in range(180):
        x = float(rng.uniform(0, size))
        y = float(rng.uniform(0, size))
        ang = float(rng.uniform(0, math.tau))
        ln = float(rng.uniform(6, 16))
        col = dead_straw[int(rng.integers(0, len(dead_straw)))]
        for ox in (-size, 0, size):
            for oy in (-size, 0, size):
                if -20 <= x + ox <= size + 20 and -20 <= y + oy <= size + 20:
                    draw.line((x + ox, y + oy, x + ox + math.cos(ang) * ln, y + oy + math.sin(ang) * ln * 0.6), fill=col, width=2)

    arr2 = np.array(img, dtype=np.float32)
    arr2 *= (0.90 + 0.18 * grain)[..., None]
    rough = 0.89 + 0.08 * (1.0 - grain) - 0.06 * soot_mask[..., 0]
    _save_tile(name, arr2, rough_arr=rough)


def _build_slag_dirt_tile(name, seed, c_low, c_mid, c_high, rust_col):
    size = 256
    n = periodic_fbm(size, [4, 8, 16, 32], seed)
    oil = periodic_fbm(size, [3, 6, 12], seed + 41)
    grit = periodic_fbm(size, [16, 32, 64], seed + 93)
    arr = _blend_palette(n, c_low, c_mid, c_high)

    # Oxidized iron-rust dust & dark oil slick patches
    rust_m = np.clip((grit - 0.56) * 2.8, 0.0, 0.55)[..., None]
    arr = arr * (1.0 - rust_m) + np.array(rust_col, dtype=np.float32) * rust_m

    oil_m = np.clip((oil - 0.62) * 4.5, 0.0, 0.80)
    arr = arr * (1.0 - oil_m[..., None] * 0.55) + np.array([18, 17, 16], dtype=np.float32) * (oil_m[..., None] * 0.55)

    # Cinder speckles
    img = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed + 888)
    for _ in range(95):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        r = float(rng.uniform(1.2, 3.0))
        v = int(rng.integers(24, 58))
        for ox in (-size, 0, size):
            for oy in (-size, 0, size):
                if -6 <= cx + ox <= size + 6 and -6 <= cy + oy <= size + 6:
                    draw.ellipse((cx + ox - r, cy + oy - r, cx + ox + r, cy + oy + r), fill=(v, v - 1, v - 2))

    arr2 = np.array(img, dtype=np.float32)
    rough = 0.93 - 0.06 * grit - 0.36 * oil_m
    _save_tile(name, arr2, rough_arr=rough)


def _build_ash_sand_tile(name, seed, c_low, c_mid, c_high):
    size = 256
    y_g, x_g = np.mgrid[0:size, 0:size].astype(np.float32)
    n1 = periodic_fbm(size, [4, 8, 16], seed)
    n2 = periodic_fbm(size, [8, 16, 32], seed + 33)
    wave = 0.5 + 0.5 * np.sin((x_g * 0.6 + y_g * 0.35) * (math.tau / 64.0) + n1 * 4.2)
    comb = np.clip(n1 * 0.45 + n2 * 0.35 + wave * 0.20, 0.0, 1.0)
    arr = _blend_palette(comb, c_low, c_mid, c_high)
    rough = 0.88 + 0.08 * (1.0 - wave)
    _save_tile(name, arr, rough_arr=rough)


def _build_soot_stone_path_tile():
    size = 256
    base = np.full((size, size, 3), np.array([34, 32, 30], dtype=np.float32))
    img = Image.fromarray(base.astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    rng = np.random.default_rng(7701)
    cell = 32
    rows = size // cell
    cols = size // cell
    stones = [(72, 68, 63), (64, 60, 56), (78, 73, 66), (58, 55, 51), (84, 77, 68)]
    for r in range(rows):
        off_x = (cell // 2) if (r % 2 == 1) else 0
        for c in range(cols):
            x0 = c * cell + off_x + 2
            y0 = r * cell + 2
            w = cell - 4
            h = cell - 4
            col = stones[int(rng.integers(0, len(stones)))]
            col_hi = tuple(min(255, int(v * 1.12)) for v in col)
            for ox in (-size, 0, size):
                if -cell <= x0 + ox <= size + cell:
                    draw.rounded_rectangle((x0 + ox, y0, x0 + ox + w, y0 + h), radius=5, fill=col)
                    draw.rounded_rectangle((x0 + ox + 2, y0 + 2, x0 + ox + w - 4, y0 + h - 5), radius=4, fill=col_hi)
    n = periodic_fbm(size, [8, 16, 32, 64], 7702)
    arr = np.array(img, dtype=np.float32) * (0.78 + 0.38 * n)[..., None]
    rough = 0.82 + 0.12 * (1.0 - n)
    _save_tile("stone-path", arr, rough_arr=rough)


def _build_grime_concrete_tile(name, seed, base_col, seam_col, rust_col, refined=False):
    size = 256
    n = periodic_fbm(size, [8, 16, 32, 64], seed)
    stain = periodic_fbm(size, [3, 6, 12], seed + 47)
    arr = np.full((size, size, 3), np.array(base_col, dtype=np.float32))
    arr *= (0.80 + 0.34 * n)[..., None]

    # Rust & oil stains along slab surfaces
    rust_m = np.clip((stain - 0.56) * 3.0, 0.0, 0.65)[..., None]
    arr = arr * (1.0 - rust_m * 0.5) + np.array(rust_col, dtype=np.float32) * (rust_m * 0.5)

    img = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    step = 64 if refined else 128
    for g in range(0, size, step):
        draw.line((g, 0, g, size), fill=seam_col, width=3)
        draw.line((0, g, size, g), fill=seam_col, width=3)
        draw.line((g + 2, 0, g + 2, size), fill=tuple(min(255, int(v * 1.15)) for v in base_col), width=1)
        draw.line((0, g + 2, size, g + 2), fill=tuple(min(255, int(v * 1.15)) for v in base_col), width=1)
    if refined:
        for gx in range(0, size, step):
            for gy in range(0, size, step):
                for bx, by in ((gx + 7, gy + 7), (gx + step - 8, gy + 7), (gx + 7, gy + step - 8), (gx + step - 8, gy + step - 8)):
                    draw.ellipse((bx - 2, by - 2, bx + 2, by + 2), fill=seam_col)

    arr2 = np.array(img, dtype=np.float32)
    rough = (0.72 if refined else 0.80) + 0.14 * (1.0 - n) - 0.16 * rust_m[..., 0]
    _save_tile(name, arr2, rough_arr=rough)


def _build_worn_hazard_tile(name, seed, slope_sign, refined=False):
    size = 256
    y_g, x_g = np.mgrid[0:size, 0:size].astype(np.float32)
    phase = np.mod((x_g + slope_sign * y_g) / 64.0, 1.0)
    stripe = np.where((phase >= 0.03) & (phase <= 0.47), 1.0, 0.0)
    n = periodic_fbm(size, [8, 16, 32, 64], seed)
    wear = periodic_fbm(size, [4, 8, 16], seed + 89)

    ochre = np.array([152, 110, 42], dtype=np.float32)
    charcoal = np.array([46, 44, 42], dtype=np.float32)
    # Chip away yellow paint where grime/wear is high
    paint_chip = np.clip((wear - 0.58) * 3.8, 0.0, 0.80)
    eff_stripe = stripe * (1.0 - paint_chip)
    arr = charcoal * (1.0 - eff_stripe[..., None]) + ochre * eff_stripe[..., None]
    arr *= (0.78 + 0.36 * n)[..., None]

    img = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    step = 64 if refined else 128
    for g in range(0, size, step):
        draw.line((g, 0, g, size), fill=(26, 25, 24), width=3)
        draw.line((0, g, size, g), fill=(26, 25, 24), width=3)

    arr2 = np.array(img, dtype=np.float32)
    rough = 0.74 + 0.16 * (1.0 - n)
    _save_tile(name, arr2, rough_arr=rough)


def _build_slag_landfill_tile():
    size = 256
    n = periodic_fbm(size, [4, 8, 16, 32], 3901)
    arr = _blend_palette(n, (42, 39, 36), (62, 57, 52), (80, 72, 64))
    img = Image.fromarray(np.clip(np.rint(arr), 0, 255).astype(np.uint8), mode="RGB")
    draw = ImageDraw.Draw(img)
    rng = np.random.default_rng(3902)
    for _ in range(90):
        cx = float(rng.uniform(0, size))
        cy = float(rng.uniform(0, size))
        rx = float(rng.uniform(7, 16))
        ry = float(rng.uniform(5, 13))
        shade = int(rng.integers(36, 90))
        col = (shade + 3, shade, shade - 3)
        for ox in (-size, 0, size):
            for oy in (-size, 0, size):
                if -20 <= cx + ox <= size + 20 and -20 <= cy + oy <= size + 20:
                    draw.polygon([
                        (cx + ox - rx, cy + oy),
                        (cx + ox - rx * 0.4, cy + oy - ry),
                        (cx + ox + rx * 0.7, cy + oy - ry * 0.6),
                        (cx + ox + rx, cy + oy + ry * 0.5),
                        (cx + ox - rx * 0.2, cy + oy + ry),
                    ], fill=col)
    arr2 = np.array(img, dtype=np.float32) * (0.85 + 0.25 * periodic_fbm(size, [16, 32], 3903))[..., None]
    _save_tile("landfill", arr2, rough_val=0.94)


def build_all_tiles():
    os.makedirs(TILES_DIR, exist_ok=True)
    grass_specs = [
        ("grass-1", 101, (68, 69, 52), (88, 86, 63), (108, 104, 74), [(94, 88, 62), (112, 102, 68), (58, 55, 44)]),
        ("grass-2", 202, (62, 63, 48), (82, 81, 58), (102, 97, 68), [(86, 80, 56), (106, 95, 62), (52, 50, 40)]),
        ("grass-3", 303, (74, 74, 58), (94, 92, 68), (114, 110, 82), [(98, 92, 66), (116, 108, 76), (64, 61, 50)]),
        ("grass-4", 404, (58, 60, 45), (76, 75, 54), (96, 92, 66), [(80, 76, 52), (98, 90, 62), (48, 46, 38)]),
    ]
    for spec in grass_specs:
        _build_dead_grass_tile(*spec)

    dirt_specs = [
        ("dirt-1", 1101, (76, 65, 54), (96, 82, 68), (118, 99, 80), (132, 88, 58)),
        ("dirt-2", 1202, (70, 60, 50), (90, 76, 62), (110, 92, 74), (126, 82, 54)),
        ("dirt-3", 1303, (64, 55, 46), (82, 70, 58), (102, 86, 68), (118, 76, 50)),
        ("dirt-4", 1404, (82, 70, 58), (102, 87, 72), (124, 105, 86), (138, 92, 62)),
        ("dirt-5", 1505, (74, 62, 52), (94, 80, 66), (114, 96, 78), (126, 84, 56)),
        ("dirt-6", 1606, (62, 54, 46), (80, 68, 56), (100, 84, 68), (114, 74, 50)),
        ("dirt-7", 1707, (58, 50, 43), (74, 64, 54), (92, 78, 64), (108, 70, 46)),
        ("dry-dirt", 1808, (90, 78, 64), (110, 96, 78), (128, 112, 92), (144, 100, 68)),
    ]
    for spec in dirt_specs:
        _build_slag_dirt_tile(*spec)

    sand_specs = [
        ("sand-1", 2101, (104, 98, 86), (124, 116, 102), (144, 134, 118)),
        ("sand-2", 2202, (94, 89, 78), (114, 107, 94), (132, 124, 110)),
        ("sand-3", 2303, (112, 105, 92), (130, 122, 108), (150, 140, 124)),
    ]
    for spec in sand_specs:
        _build_ash_sand_tile(*spec)

    _build_soot_stone_path_tile()
    _build_grime_concrete_tile("concrete", 3101, (112, 108, 102), (42, 40, 38), (124, 82, 52), refined=False)
    _build_grime_concrete_tile("refined-concrete", 3202, (102, 100, 96), (36, 36, 36), (114, 76, 48), refined=True)
    _build_worn_hazard_tile("hazard-concrete-left", 3301, 1.0, refined=False)
    _build_worn_hazard_tile("hazard-concrete-right", 3302, -1.0, refined=False)
    _build_worn_hazard_tile("refined-hazard-concrete-left", 3303, 1.0, refined=True)
    _build_worn_hazard_tile("refined-hazard-concrete-right", 3304, -1.0, refined=True)
    _build_slag_landfill_tile()


# ---------------------------------------------------------------------------
# 18 Dying-world 128x128 RGBA decoratives (dry scrub, ash tufts, brittle weeds)
# ---------------------------------------------------------------------------

def _draw_withered_stalk(draw, bx, by, tip_x, tip_y, width, color):
    # Limp wilted curve: rises partially then sags downward under heat & ash
    dx = tip_x - bx
    dy = tip_y - by
    mx = bx + dx * 0.48 + (4.0 if dx >= 0 else -4.0)
    my = by + dy * 0.40 - abs(dy) * 0.08
    droop_x = bx + dx * 1.08
    droop_y = by + dy * 0.74 + max(abs(dy) * 0.22, 6.0)
    ln = max(math.hypot(dx, dy), 1e-4)
    nx, ny = -dy / ln * width, dx / ln * width
    draw.polygon([
        (bx - nx, by - ny),
        (mx - nx * 0.55, my - ny * 0.55),
        (droop_x, droop_y),
        (mx + nx * 0.55, my + ny * 0.55),
        (bx + nx, by + ny),
    ], fill=color)


def _new_decor_canvas():
    return Image.new("RGBA", (256, 256), (0, 0, 0, 0))


def _save_decor(name, img256):
    img128 = img256.resize((128, 128), resample=Image.Resampling.LANCZOS)
    img128.save(os.path.join(DECORS_DIR, f"{name}.png"), format="PNG", optimize=True)


def _make_dead_carpet(name, seed, palette):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    for _ in range(44):
        ang = float(rng.uniform(0, math.tau))
        dist = float(rng.uniform(10, 96))
        bx = 128 + math.cos(ang) * dist
        by = 128 + math.sin(ang) * dist
        b_ang = float(rng.uniform(-math.pi * 0.92, -math.pi * 0.08))
        ln = float(rng.uniform(18, 40))
        col = palette[int(rng.integers(0, len(palette)))]
        _draw_withered_stalk(d, bx, by, bx + math.cos(b_ang) * ln, by + math.sin(b_ang) * ln * 0.72, float(rng.uniform(2.8, 5.2)), (*col, 225))
    _save_decor(name, img)


def _make_dead_tuft(name, seed, blades, spread_x, height, palette):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    for i in range(blades):
        t = (i / max(blades - 1, 1)) - 0.5
        bx = 128 + t * spread_x * 0.45 + float(rng.uniform(-7, 7))
        by = 198 + float(rng.uniform(-8, 8))
        tx = 128 + t * spread_x * 1.45 + float(rng.uniform(-14, 14))
        ty = by - height * float(rng.uniform(0.55, 0.98))
        col = palette[int(rng.integers(0, len(palette)))]
        _draw_withered_stalk(d, bx, by, tx, ty, float(rng.uniform(3.8, 6.2)), (*col, 240))
    _save_decor(name, img)


def _make_charred_bush(name):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    for cx, cy, rx, ry, col in [
        (96, 150, 44, 34, (44, 40, 34, 240)),
        (160, 150, 44, 34, (44, 40, 34, 240)),
        (128, 126, 52, 42, (58, 52, 42, 245)),
        (114, 114, 34, 26, (70, 62, 48, 245)),
    ]:
        d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=col)
    for ang, ln in ((-2.2, 74), (-1.6, 86), (-0.95, 70)):
        d.line((128, 178, 128 + math.cos(ang) * ln, 178 + math.sin(ang) * ln), fill=(32, 29, 26, 255), width=5)
    _save_decor(name, img)


def _make_dead_rosette(name, leaves, r_len, r_wid, col_base, col_tip):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    for ring, scale, off in ((leaves, 1.0, 0.0), (max(4, leaves - 2), 0.65, 0.36)):
        for i in range(ring):
            a = i * math.tau / ring + off
            tx = 128 + math.cos(a) * r_len * scale
            ty = 128 + math.sin(a) * r_len * scale
            col = col_base if scale > 0.8 else col_tip
            _draw_withered_stalk(d, 128, 128, tx, ty, r_wid * scale, (*col, 240))
    d.ellipse((118, 118, 138, 138), fill=(46, 42, 36, 255))
    _save_decor(name, img)


def _make_upright_dead_weed(name, seed, col_main, col_hi):
    img = _new_decor_canvas()
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(seed)
    for ang, ln, w in (
        (-2.28, 86, 10), (-0.86, 86, 10), (-2.00, 124, 12),
        (-1.14, 124, 12), (-1.75, 152, 12), (-1.39, 152, 12), (-1.57, 166, 13),
    ):
        tx = 128 + math.cos(ang) * ln + float(rng.uniform(-6, 6))
        ty = 236 + math.sin(ang) * ln
        _draw_withered_stalk(d, 128, 236, tx, ty, w, (*col_main, 248))
        d.ellipse((tx - 5, ty - 5, tx + 5, ty + 5), fill=(*col_hi, 230))
    _save_decor(name, img)


def build_all_decoratives():
    os.makedirs(DECORS_DIR, exist_ok=True)
    ash_pal = [(54, 46, 36), (68, 56, 42), (42, 37, 31), (78, 64, 46)]
    soot_pal = [(60, 48, 36), (46, 38, 30), (74, 58, 42), (36, 32, 28)]
    dry_straw_pal = [(76, 62, 44), (62, 50, 36), (48, 40, 32), (86, 68, 48)]

    _make_dead_carpet("green-carpet-grass", 6001, ash_pal)
    _make_dead_carpet("brown-carpet-grass", 6002, soot_pal)
    _make_dead_carpet("white-carpet-grass", 6006, dry_straw_pal)
    _make_dead_carpet("v-brown-carpet-grass", 6007, soot_pal)
    _make_dead_tuft("green-hairy-grass", 6003, 14, 82, 92, ash_pal)
    _make_dead_tuft("brown-hairy-grass", 6004, 14, 82, 88, soot_pal)
    _make_dead_tuft("v-green-hairy-grass", 6008, 13, 80, 88, ash_pal)
    _make_dead_tuft("v-brown-hairy-grass", 6009, 13, 80, 86, soot_pal)
    _make_dead_tuft("green-small-grass", 6005, 8, 54, 62, ash_pal)
    _make_dead_tuft("brown-fluff", 6010, 11, 66, 74, dry_straw_pal)
    _make_dead_tuft("brown-fluff-dry", 6011, 10, 64, 68, soot_pal)

    _make_charred_bush("green-bush-mini")
    _make_charred_bush("green-desert-bush")
    _make_charred_bush("red-desert-bush")
    _make_charred_bush("white-desert-bush")

    _make_dead_rosette("green-pita", 8, 76, 11, (58, 48, 36), (76, 62, 44))
    _make_dead_rosette("green-pita-mini", 6, 50, 9, (52, 44, 34), (70, 58, 42))
    _make_dead_rosette("red-pita", 8, 74, 11, (68, 46, 36), (82, 54, 40))
    _make_dead_rosette("v-red-pita", 7, 70, 10, (62, 44, 34), (78, 52, 38))

    _make_dead_carpet("red-asterisk", 6101, [(74, 48, 36), (56, 40, 32), (42, 36, 32)])
    _make_dead_tuft("red-asterisk-mini", 6102, 9, 48, 56, [(78, 50, 38), (52, 40, 34)])
    _make_dead_carpet("brown-asterisk", 6103, soot_pal)
    _make_dead_tuft("brown-asterisk-mini", 6104, 9, 46, 54, soot_pal)
    _make_dead_carpet("green-asterisk", 6105, ash_pal)
    _make_dead_tuft("green-asterisk-mini", 6106, 9, 46, 56, ash_pal)

    _make_upright_dead_weed("fuchsia-pita", 6201, (64, 46, 40), (88, 58, 48))
    _make_upright_dead_weed("garballo", 6202, (70, 60, 44), (92, 78, 56))
    _make_upright_dead_weed("garballo-mini-dry", 6203, (62, 52, 38), (84, 68, 48))
    _make_dead_rosette("green-croton", 9, 74, 12, (60, 52, 38), (82, 68, 48))
    _make_dead_rosette("red-croton", 9, 74, 12, (72, 48, 38), (88, 58, 44))


# ---------------------------------------------------------------------------
# Pure-Python GLB mesh builder — gaunt dying/charred trees & blackened slag rocks
# ---------------------------------------------------------------------------

def _icosphere(subdivisions=2):
    t = (1.0 + math.sqrt(5.0)) / 2.0
    verts = [
        (-1, t, 0), (1, t, 0), (-1, -t, 0), (1, -t, 0),
        (0, -1, t), (0, 1, t), (0, -1, -t), (0, 1, -t),
        (t, 0, -1), (t, 0, 1), (-t, 0, -1), (-t, 0, 1),
    ]
    verts = [tuple(x / math.sqrt(sum(c * c for c in v)) for x in v) for v in verts]
    faces = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]
    for _ in range(subdivisions):
        mid_cache = {}
        new_faces = []

        def mid(i0, i1):
            key = (i0, i1) if i0 < i1 else (i1, i0)
            if key in mid_cache:
                return mid_cache[key]
            a, b = verts[i0], verts[i1]
            m = ((a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5)
            ln = math.sqrt(sum(c * c for c in m))
            verts.append((m[0] / ln, m[1] / ln, m[2] / ln))
            idx = len(verts) - 1
            mid_cache[key] = idx
            return idx

        for f in faces:
            a, b, c = mid(f[0], f[1]), mid(f[1], f[2]), mid(f[2], f[0])
            new_faces.extend([(f[0], a, c), (f[1], b, a), (f[2], c, b), (a, b, c)])
        faces = new_faces
    return np.array(verts, dtype=np.float32), np.array(faces, dtype=np.int32)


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


class GrimMeshBuilder:
    def __init__(self, name):
        self.name = name
        self.materials = []
        self.mat_map = {}
        self.prims = {}

    def add_material(self, name, hex_color, roughness=0.92, metallic=0.0):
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

    def add_crag(self, mat_idx, center, radii, seed=0, lump=0.22, squash_bottom=0.65, subdivisions=2):
        v, f = _icosphere(subdivisions)
        rng = np.random.default_rng(seed)
        phase = rng.uniform(0.0, math.tau, size=3).astype(np.float32)
        disp = 1.0 + lump * (
            np.sin(v[:, 0] * 4.3 + phase[0])
            * np.cos(v[:, 1] * 3.7 + phase[1])
            + 0.45 * np.sin(v[:, 2] * 5.9 + phase[2])
        )
        v_mod = v * disp[:, None]
        v_mod[:, 1] = np.where(v_mod[:, 1] < 0, v_mod[:, 1] * squash_bottom, v_mod[:, 1])

        r_arr = np.array(radii, dtype=np.float32)
        pos = v_mod * r_arr[None, :] + np.array(center, dtype=np.float32)[None, :]
        nrm = v_mod / np.maximum(r_arr[None, :], 1e-4)
        nrm /= np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-5)

        h_norm = np.clip((v[:, 1] + 1.0) * 0.5, 0.0, 1.0)
        shade = 0.65 + 0.35 * h_norm
        col = np.stack([shade, shade * 0.98, shade * 0.95, np.ones_like(shade)], axis=1)
        self.prims[mat_idx].append((pos.astype(np.float32), nrm.astype(np.float32), col.astype(np.float32), f.astype(np.uint32)))

    def add_tube(self, mat_idx, points, radii, segments=8, cap_top=True):
        pts = [np.array(p, dtype=np.float32) for p in points]
        rings, nrms, cols = [], [], []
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
            shade = 0.70 + 0.28 * (i / max(len(pts) - 1, 1))
            for k in range(segments):
                ang = k * math.tau / segments
                d = side * math.cos(ang) + binorm * math.sin(ang)
                ring_p.append(p + d * r)
                ring_n.append(d)
                cols.append([shade, shade * 0.97, shade * 0.94, 1.0])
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
            top_idx = len(pos_arr)
            pos_arr = np.vstack([pos_arr, pts[-1][None, :]])
            nrm_arr = np.vstack([nrm_arr, np.array([[0.0, 1.0, 0.0]], dtype=np.float32)])
            col_arr = np.vstack([col_arr, np.array([[0.95, 0.93, 0.90, 1.0]], dtype=np.float32)])
            b1 = (len(pts) - 1) * segments
            for k in range(segments):
                kn = (k + 1) % segments
                faces.append((b1 + k, b1 + kn, top_idx))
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


DEAD_CANOPIES = {
    "foliage_withered": "#4a4632",
    "foliage_scorched": "#3b3228",
    "foliage_ash": "#4c4a46",
    "foliage_rust": "#5a3c2a",
    "foliage_pine_dead": "#373c32",
}


def _build_grim_tree(name, seed, canopy_key, height, spread_r, style="snag"):
    rng = np.random.default_rng(seed)
    mb = GrimMeshBuilder(name)
    bark = mb.add_material("bark_charred", "#2d2824", roughness=0.94, metallic=0.0)
    foliage = mb.add_material(canopy_key, DEAD_CANOPIES[canopy_key], roughness=0.92, metallic=0.0)

    trunk_top = height * (0.72 if style == "snag" else 0.64)
    base_r = spread_r * 0.22
    lx = float(rng.uniform(-0.28, 0.28))
    lz = float(rng.uniform(-0.28, 0.28))
    trunk_pts = [
        (0.0, -0.06, 0.0),
        (lx * 0.25, trunk_top * 0.30, lz * 0.25),
        (-lx * 0.15, trunk_top * 0.62, lz * 0.55),
        (lx, trunk_top, lz),
    ]
    mb.add_tube(bark, trunk_pts, [base_r * 1.38, base_r * 0.90, base_r * 0.66, base_r * 0.34], segments=8)

    # Flared dark roots gripping scorched earth
    for k in range(4):
        a = k * math.tau / 4.0 + float(rng.uniform(-0.25, 0.25))
        mb.add_tube(
            bark,
            [(0.0, 0.28, 0.0), (math.cos(a) * base_r * 1.85, -0.02, math.sin(a) * base_r * 1.85)],
            [base_r * 0.45, base_r * 0.16],
            segments=6,
        )

    if style == "pine":
        # Gaunt dead spire + drooping ragged needle clusters
        mb.add_tube(
            bark,
            [(lx, trunk_top * 0.95, lz), (lx * 1.1, height * 0.96, lz * 1.1)],
            [base_r * 0.32, base_r * 0.08],
            segments=6,
        )
        for ti, frac in enumerate((0.46, 0.64, 0.80)):
            ty = height * frac
            tr = spread_r * (1.0 - frac * 0.55)
            for k in range(4):
                a = k * math.tau / 4.0 + ti * 0.8 + float(rng.uniform(-0.25, 0.25))
                bx = lx * frac + math.cos(a) * tr * 0.55
                bz = lz * frac + math.sin(a) * tr * 0.55
                mb.add_tube(bark, [(lx * frac, ty + 0.12, lz * frac), (bx, ty - 0.18, bz)], [base_r * 0.22, base_r * 0.07], segments=5)
                if ti < 2 or k % 2 == 0:
                    mb.add_crag(
                        foliage,
                        (bx, ty - 0.22, bz),
                        (tr * 0.44, tr * 0.24, tr * 0.44),
                        seed=seed + ti * 11 + k,
                        lump=0.28,
                        squash_bottom=0.45,
                        subdivisions=1,
                    )
    else:
        # Gnarled crooked dead limbs piercing upward & outward
        branch_cnt = 5 if style == "snag" else 6
        for k in range(branch_cnt):
            a = k * math.tau / branch_cnt + float(rng.uniform(-0.28, 0.28))
            rad = spread_r * float(rng.uniform(0.58, 0.96))
            start_h = trunk_top * float(rng.uniform(0.58, 0.92))
            mid_pt = (
                lx * 0.6 + math.cos(a) * rad * 0.52,
                start_h + (height - start_h) * 0.48,
                lz * 0.6 + math.sin(a) * rad * 0.52,
            )
            tip_pt = (
                lx * 0.8 + math.cos(a + 0.18) * rad,
                start_h + (height - start_h) * float(rng.uniform(0.75, 1.05)),
                lz * 0.8 + math.sin(a + 0.18) * rad,
            )
            mb.add_tube(bark, [(lx * 0.7, start_h, lz * 0.7), mid_pt, tip_pt], [base_r * 0.34, base_r * 0.20, base_r * 0.08], segments=6)

            # Sparse withered foliage clinging only to some branches so bare wood dominates
            if style != "snag" or k % 2 == 0:
                cr = spread_r * float(rng.uniform(0.30, 0.46))
                mb.add_crag(
                    foliage,
                    (mid_pt[0] * 0.9, mid_pt[1] + 0.10, mid_pt[2] * 0.9),
                    (cr, cr * 0.62, cr),
                    seed=seed + 30 + k,
                    lump=0.26,
                    squash_bottom=0.55,
                    subdivisions=1,
                )

    mb.export_glb(os.path.join(OUT_DIR, f"{name}.glb"))


def _build_slag_rock(name, seed, rx, ry, rz, basalt_hex, rust_hex, sub_stones):
    rng = np.random.default_rng(seed)
    mb = GrimMeshBuilder(name)
    basalt = mb.add_material("slag_basalt", basalt_hex, roughness=0.90, metallic=0.06)
    rust = mb.add_material("slag_rust", rust_hex, roughness=0.92, metallic=0.08)

    mb.add_crag(basalt, (0.0, ry * 0.32, 0.0), (rx, ry * 0.72, rz), seed=seed, lump=0.25, squash_bottom=0.55, subdivisions=2)
    mb.add_crag(
        rust,
        (rx * 0.14, ry * 0.66, -rz * 0.08),
        (rx * 0.56, ry * 0.34, rz * 0.50),
        seed=seed + 19,
        lump=0.26,
        squash_bottom=0.50,
        subdivisions=1,
    )
    for i in range(sub_stones):
        a = i * math.tau / max(sub_stones, 1) + float(rng.uniform(-0.35, 0.35))
        dist = float(rng.uniform(0.68, 0.92))
        sr = min(rx, rz) * float(rng.uniform(0.32, 0.48))
        mb.add_crag(
            basalt,
            (math.cos(a) * rx * dist, sr * 0.40, math.sin(a) * rz * dist),
            (sr * 1.15, sr * 0.68, sr * 0.90),
            seed=seed + 40 + i,
            lump=0.24,
            squash_bottom=0.48,
            subdivisions=1,
        )
    mb.export_glb(os.path.join(OUT_DIR, f"{name}.glb"))


def build_nature_models():
    os.makedirs(OUT_DIR, exist_ok=True)
    tree_specs = [
        ("tree-01", 8001, "foliage_withered", 5.8, 1.45, "dying"),
        ("tree-02", 8002, "foliage_withered", 6.2, 1.55, "dying"),
        ("tree-02-red", 8003, "foliage_rust", 6.1, 1.55, "dying"),
        ("tree-03", 8004, "foliage_scorched", 5.5, 1.48, "snag"),
        ("tree-04", 8005, "foliage_ash", 5.6, 1.50, "dying"),
        ("tree-05", 8006, "foliage_pine_dead", 5.8, 1.40, "pine"),
        ("tree-06", 8007, "foliage_scorched", 4.6, 1.15, "snag"),
        ("tree-06-brown", 8008, "foliage_rust", 4.6, 1.15, "snag"),
        ("tree-07", 8009, "foliage_withered", 5.9, 1.52, "dying"),
        ("tree-08", 8010, "foliage_ash", 6.0, 1.58, "dying"),
        ("tree-08-brown", 8011, "foliage_scorched", 6.0, 1.58, "snag"),
        ("tree-08-red", 8012, "foliage_rust", 6.0, 1.58, "dying"),
        ("tree-09", 8013, "foliage_scorched", 6.6, 1.70, "snag"),
        ("tree-09-brown", 8014, "foliage_rust", 6.6, 1.70, "snag"),
        ("tree-09-red", 8015, "foliage_ash", 6.6, 1.70, "snag"),
    ]
    for spec in tree_specs:
        _build_grim_tree(*spec)

    _build_slag_rock("big-rock", 9001, 0.92, 1.25, 0.86, "#383634", "#5b3b28", 2)
    _build_slag_rock("huge-rock", 9002, 1.38, 1.95, 1.28, "#33312f", "#523525", 3)
    _build_slag_rock("big-sand-rock", 9003, 1.05, 1.20, 0.95, "#4a433b", "#64442e", 2)


def write_pack_json():
    os.makedirs(OUT_DIR, exist_ok=True)
    with open(os.path.join(OUT_DIR, "pack.json"), "w", encoding="utf-8") as f:
        json.dump(PACK_JSON, f, indent=2)
        f.write("\n")


def main():
    write_pack_json()
    build_all_tiles()
    build_all_decoratives()
    build_nature_models()
    print(f"GrimIndustrial pack built -> {OUT_DIR}")


if __name__ == "__main__":
    main()
