"""Wave 4 Foundry PBR 3D items: miniature circuits, lamp & radar (6 items).

Exports Factorio 2.1 miniature items into `model-packs/foundry/items/<name>.glb`:
  - arithmetic-combinator
  - decider-combinator
  - constant-combinator
  - selector-combinator
  - small-lamp
  - radar

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front/display oriented clearly toward -Y (Godot +Z, toward the preview camera,
matching items_modules.py). item_forge.py maps Z-up -> Godot Y-up, grounds
y_min = 0, and centres XZ.
"""
from __future__ import annotations

import math
from math import atan2, cos, pi, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, O, Z, add, cross, dot, mul, rotate, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Small geometry helpers (outward CCW winding, zero buried bloat)
# ---------------------------------------------------------------------------

def _open_box(target, mat: str, center, size, rot=O, top_mat=None, skip_bottom: bool = True) -> None:
    """Box with optional skipped bottom face to trim buried triangles."""
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    cs = [
        (-hx, -hy, -hz), (hx, -hy, -hz), (hx, hy, -hz), (-hx, hy, -hz),
        (-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz),
    ]
    pts = [add(center, rotate(p, rot)) for p in cs]
    faces = [
        ((4, 5, 6, 7), top_mat or mat),
        ((0, 1, 5, 4), mat),
        ((2, 3, 7, 6), mat),
        ((1, 2, 6, 5), mat),
        ((3, 0, 4, 7), mat),
    ]
    if not skip_bottom:
        faces.append(((3, 2, 1, 0), mat))
    for idxs, m in faces:
        target.face(m, [pts[i] for i in idxs], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _quad_up(target, mat: str, cx: float, cy: float, z: float, sx: float, sy: float) -> None:
    """Flat quad facing +Z in the target's local frame."""
    hx, hy = sx * 0.5, sy * 0.5
    target.face(
        mat,
        [(cx - hx, cy - hy, z), (cx + hx, cy - hy, z), (cx + hx, cy + hy, z), (cx - hx, cy + hy, z)],
        uv=((0, 0), (1, 0), (1, 1), (0, 1)),
        normals=[Z] * 4,
    )


def _wire_seg(target, mat: str, pts, r: float = 0.0052) -> None:
    """Continuous 4-sided wire along a short polyline."""
    n = len(pts)
    if n < 2:
        return
    tans = []
    for i in range(n):
        if i == 0:
            tans.append(unit(sub(pts[1], pts[0])))
        elif i == n - 1:
            tans.append(unit(sub(pts[-1], pts[-2])))
        else:
            tans.append(unit(add(unit(sub(pts[i], pts[i - 1])), unit(sub(pts[i + 1], pts[i])))))
    rings = []
    for p, t in zip(pts, tans):
        ref = (0.0, 1.0, 0.0) if abs(t[1]) < 0.9 else (1.0, 0.0, 0.0)
        u = unit(cross(ref, t))
        v = unit(cross(t, u))
        rings.append([
            add(p, add(mul(u, -r), mul(v, -r))),
            add(p, add(mul(u, r), mul(v, -r))),
            add(p, add(mul(u, r), mul(v, r))),
            add(p, add(mul(u, -r), mul(v, r))),
        ])
    for k in range(n - 1):
        r0, r1 = rings[k], rings[k + 1]
        for i in range(4):
            j = (i + 1) % 4
            target.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    target.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * 4)
    target.face(mat, rings[-1], normals=[tans[-1]] * 4)


def _beam_no_caps(target, mat: str, a, b, w: float, h: float, up=Z) -> None:
    """Rectangular bar connecting `a` to `b` without buried end caps (8 tris vs 12)."""
    axis = sub(b, a)
    ln = sqrt(dot(axis, axis))
    if ln < 1e-9:
        return
    d = mul(axis, 1.0 / ln)
    ref = up if abs(dot(d, up)) <= 0.999 else ((0.0, 1.0, 0.0) if abs(d[1]) < 0.99 else (1.0, 0.0, 0.0))
    u = unit(cross(ref, d))
    v = cross(d, u)
    hw, hh = w * 0.5, h * 0.5
    r0 = [
        add(a, add(mul(u, -hw), mul(v, -hh))),
        add(a, add(mul(u, hw), mul(v, -hh))),
        add(a, add(mul(u, hw), mul(v, hh))),
        add(a, add(mul(u, -hw), mul(v, hh))),
    ]
    r1 = [
        add(b, add(mul(u, -hw), mul(v, -hh))),
        add(b, add(mul(u, hw), mul(v, -hh))),
        add(b, add(mul(u, hw), mul(v, hh))),
        add(b, add(mul(u, -hw), mul(v, hh))),
    ]
    for i in range(4):
        j = (i + 1) % 4
        target.face(mat, [r0[i], r0[j], r1[j], r1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _cyl_top_cap(m: ItemModel, mat: str, a, b, r: float, n: int = 6, r2: float | None = None) -> None:
    """Cylinder/frustum omitting its buried bottom cap (saves n-2 tris)."""
    r2 = r if r2 is None else r2
    m.cyl(mat, a, b, r, n=n, r2=r2, caps=False)
    axis = sub(b, a)
    ln = sqrt(dot(axis, axis))
    if ln < 1e-9 or r2 <= 1e-6:
        return
    w = mul(axis, 1.0 / ln)
    ref = Z if abs(dot(w, Z)) <= 0.999 else ((0.0, 1.0, 0.0) if abs(w[1]) < 0.99 else (1.0, 0.0, 0.0))
    u = unit(cross(ref, w))
    v = cross(w, u)
    p_hi = [add(b, mul(add(mul(u, cos(tau * i / n)), mul(v, sin(tau * i / n))), r2)) for i in range(n)]
    m.face(mat, p_hi, normals=[w] * n)


def _insulator_post(
    m: ItemModel,
    base_pt,
    axis,
    steel_dk: str,
    ceramic: str,
    cap_mat: str,
    scale: float = 1.0,
) -> None:
    """Compact stepped circuit-wire insulator post (base, ceramic stack, glass cap, stud)."""
    d = unit(axis)
    p0 = base_pt
    p1 = add(p0, mul(d, 0.012 * scale))
    p2 = add(p0, mul(d, 0.036 * scale))
    p3 = add(p0, mul(d, 0.050 * scale))
    p4 = add(p0, mul(d, 0.062 * scale))
    m.cyl(steel_dk, p0, p1, 0.019 * scale, n=4, r2=0.016 * scale, caps=False)
    m.cyl(ceramic, p1, p2, 0.017 * scale, n=5, r2=0.018 * scale, caps=False)
    _cyl_top_cap(m, cap_mat, p2, p3, 0.0195 * scale, n=5, r2=0.0175 * scale)
    _cyl_top_cap(m, ceramic, p3, p4, 0.0085 * scale, n=4, r2=0.0075 * scale)


def _sloped_hull(m: ItemModel, side_mat: str, top_mat: str, hx: float, y0: float, y1: float, z_bot: float, z_front: float, z_back: float) -> None:
    """Chunky combinator main housing with a forward-tilted top deck (y0=-Y front, y1=+Y back)."""
    b0 = (-hx, y0, z_bot)
    b1 = (hx, y0, z_bot)
    b2 = (hx, y1, z_bot)
    b3 = (-hx, y1, z_bot)
    t0 = (-hx, y0, z_front)
    t1 = (hx, y0, z_front)
    t2 = (hx, y1, z_back)
    t3 = (-hx, y1, z_back)
    # Bottom (-Z), top (sloped toward -Y/+Z), front (-Y), back (+Y), right (+X), left (-X)
    m.face(side_mat, [b3, b2, b1, b0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(top_mat, [t0, t1, t2, t3], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(side_mat, [b0, b1, t1, t0], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(side_mat, [b2, b3, t3, t2], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(side_mat, [b1, b2, t2, t1], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    m.face(side_mat, [b3, b0, t0, t3], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _build_display_combinator(
    name: str,
    body_hex: str,
    body_dk_hex: str,
    sym_hex: str,
    sym_glow: tuple[float, float, float],
    symbol_kind: str,
) -> ItemModel:
    """Shared chassis for arithmetic / decider / selector combinators."""
    m = ItemModel(name)

    body = m.mat("body", body_hex, metallic=0.14, roughness=0.52, kind="painted")
    body_dk = m.mat("body_dk", body_dk_hex, metallic=0.28, roughness=0.58, kind="painted")
    steel = m.mat("steel", "#9a958c", metallic=0.78, roughness=0.40, kind="metal")
    steel_dk = m.mat("steel_dk", "#3c4044", metallic=0.72, roughness=0.54, kind="iron")
    strap = m.mat("strap", "#8e7054", metallic=0.46, roughness=0.56, kind="painted")
    screen = m.mat("screen", "#111516", metallic=0.12, roughness=0.34, kind="iron")
    ceramic = m.mat("ceramic", "#d8d6d0", metallic=0.0, roughness=0.32, kind="concrete")
    red_cap = m.mat("red_cap", "#d62a24", metallic=0.05, roughness=0.20, kind="glass")
    green_cap = m.mat("green_cap", "#24c43a", metallic=0.05, roughness=0.20, kind="glass")
    sym = m.mat("sym", sym_hex, metallic=0.0, roughness=0.24, kind="emissive", glow=sym_glow)

    # 1. Heavy dark steel base plinth (grounded at z = 0.0)
    _open_box(m, steel_dk, (0.0, 0.0, 0.011), (0.194, 0.194, 0.022), skip_bottom=False)

    # 2. Main weathered painted housing with forward-sloped top deck
    y0, y1 = -0.092, 0.092
    z_bot, z_front, z_back = 0.020, 0.098, 0.168
    _sloped_hull(m, body_dk, body, 0.088, y0, y1, z_bot, z_front, z_back)

    # 3. Left stepped terminal wing pods (back-left = red, front-left = green)
    for wy, c_mat in ((0.050, red_cap), (-0.050, green_cap)):
        _open_box(m, body_dk, (-0.109, wy, 0.044), (0.048, 0.068, 0.068), top_mat=body, skip_bottom=False)
        # Colored base mounting flange pad matching Factorio icon
        _quad_up(m, c_mat, -0.114, wy, 0.0795, 0.038, 0.038)
        _insulator_post(m, (-0.116, wy, 0.079), (-0.52, -0.08, 0.85), steel_dk, ceramic, c_mat, scale=0.95)

    # 4. Right-side steel output bus rail + twin red/green insulator posts
    m.cyl(steel_dk, (0.112, -0.062, 0.066), (0.112, 0.062, 0.066), 0.010, n=5, caps=True)
    for wy in (-0.048, 0.048):
        _beam_no_caps(m, steel_dk, (0.085, wy, 0.066), (0.113, wy, 0.066), 0.016, 0.016)
    for wy, c_mat in ((0.050, red_cap), (-0.050, green_cap)):
        _insulator_post(m, (0.112, wy, 0.074), (0.36, -0.06, 0.93), steel_dk, ceramic, c_mat, scale=0.92)

    # 5. Subtle vertical weathered mounting straps on front (-Y)
    for sx in (-0.048, 0.048):
        m.face(
            strap,
            [(sx - 0.010, -0.094, 0.022), (sx + 0.010, -0.094, 0.022),
             (sx + 0.010, -0.094, 0.090), (sx - 0.010, -0.094, 0.090)],
            uv=((0, 0), (1, 0), (1, 1), (0, 1)),
            normals=[(0.0, -1.0, 0.0)] * 4,
        )

    # 6. Forward-tilted recessed screen bezel & glowing LED matrix symbol
    slope_ang = atan2(z_back - z_front, y1 - y0)  # positive: tilts normal from +Z toward -Y
    deck_mid_y = 0.5 * (y0 + y1) + 0.004
    deck_mid_z = 0.5 * (z_front + z_back) + 0.004 * math.tan(slope_ang)
    xf = m.xf(origin=(0.0, deck_mid_y, deck_mid_z), rot=(slope_ang, 0.0, 0.0))

    # Top/back strap tabs flanking the bezel
    for sx in (-0.048, 0.048):
        _open_box(xf, strap, (sx, 0.076, 0.004), (0.020, 0.032, 0.008), skip_bottom=True)
        _open_box(xf, strap, (sx, -0.076, 0.004), (0.020, 0.026, 0.008), skip_bottom=True)

    # Dark screen floor (slightly proud of sloped deck, completely inside bezel)
    scr_w, scr_h = 0.128, 0.100
    _quad_up(xf, screen, 0.0, 0.0, 0.004, scr_w, scr_h)

    # Metallic perimeter bezel bars wrapping the screen (skip bottom faces)
    bw, bh = 0.011, 0.016
    _open_box(xf, steel, (0.0, scr_h * 0.5 + bw * 0.5, bh * 0.5), (scr_w + 2 * bw, bw, bh), skip_bottom=True)
    _open_box(xf, steel, (0.0, -(scr_h * 0.5 + bw * 0.5), bh * 0.5), (scr_w + 2 * bw, bw, bh), skip_bottom=True)
    _open_box(xf, steel, (-(scr_w * 0.5 + bw * 0.5), 0.0, bh * 0.5), (bw, scr_h, bh), skip_bottom=True)
    _open_box(xf, steel, (scr_w * 0.5 + bw * 0.5, 0.0, bh * 0.5), (bw, scr_h, bh), skip_bottom=True)

    # Optional small central recess plate on selector-combinator front wall
    if symbol_kind == "bars":
        _open_box(m, steel_dk, (0.0, -0.092, 0.028), (0.056, 0.008, 0.034), skip_bottom=True)

    # Crisp glowing symbol slightly proud of screen floor (z = 0.004 .. 0.009)
    sym_z = 0.0068
    sym_h = 0.0056
    if symbol_kind == "plus":
        # Non-overlapping 3-part crisp '+' glyph
        _open_box(xf, sym, (0.0, 0.0, sym_z), (0.088, 0.022, sym_h), skip_bottom=True)
        _open_box(xf, sym, (0.0, 0.0275, sym_z), (0.022, 0.033, sym_h), skip_bottom=True)
        _open_box(xf, sym, (0.0, -0.0275, sym_z), (0.022, 0.033, sym_h), skip_bottom=True)
    elif symbol_kind == "gt":
        # Iconic Factorio 5-dot matrix '>' chevron
        px, py = 0.019, 0.017
        dots = ((-1, 2), (0, 1), (1, 0), (0, -1), (-1, -2))
        for gx, gy in dots:
            _open_box(xf, sym, (gx * px, gy * py, sym_z), (0.018, 0.0155, sym_h), skip_bottom=True)
    elif symbol_kind == "bars":
        # Iconic Factorio 5-step descending orange staircase / bar graph
        bar_w = 0.0165
        step_x = 0.0205
        bot_y = -0.036
        for i in range(5):
            bx = (i - 2) * step_x
            bar_len = (5 - i) * 0.0148
            by = bot_y + bar_len * 0.5
            _open_box(xf, sym, (bx, by, sym_z), (bar_w, bar_len, sym_h), skip_bottom=True)

    return m


# ---------------------------------------------------------------------------
# Individual Builders
# ---------------------------------------------------------------------------

def arithmetic_combinator() -> ItemModel:
    return _build_display_combinator(
        "arithmetic-combinator",
        body_hex="#2a84a8",
        body_dk_hex="#526470",
        sym_hex="#f0e820",
        sym_glow=(0.34, 0.30, 0.03),
        symbol_kind="plus",
    )


def decider_combinator() -> ItemModel:
    return _build_display_combinator(
        "decider-combinator",
        body_hex="#c8a424",
        body_dk_hex="#5c5848",
        sym_hex="#38f038",
        sym_glow=(0.06, 0.34, 0.06),
        symbol_kind="gt",
    )


def selector_combinator() -> ItemModel:
    return _build_display_combinator(
        "selector-combinator",
        body_hex="#2ea458",
        body_dk_hex="#486452",
        sym_hex="#f09020",
        sym_glow=(0.34, 0.16, 0.02),
        symbol_kind="bars",
    )


def constant_combinator() -> ItemModel:
    m = ItemModel("constant-combinator")

    red_body = m.mat("red_body", "#a82c24", metallic=0.14, roughness=0.52, kind="painted")
    red_dk = m.mat("red_dk", "#783834", metallic=0.22, roughness=0.58, kind="painted")
    steel = m.mat("steel", "#9a958e", metallic=0.78, roughness=0.40, kind="metal")
    steel_dk = m.mat("steel_dk", "#3c3e42", metallic=0.70, roughness=0.56, kind="iron")
    grille_bg = m.mat("grille_bg", "#141618", metallic=0.20, roughness=0.68, kind="iron")
    ceramic = m.mat("ceramic", "#d8d6d0", metallic=0.0, roughness=0.32, kind="concrete")
    red_cap = m.mat("red_cap", "#d82b24", metallic=0.05, roughness=0.20, kind="glass")
    green_cap = m.mat("green_cap", "#26c43c", metallic=0.05, roughness=0.20, kind="glass")
    red_wire = m.mat("red_wire", "#d63022", metallic=0.0, roughness=0.52, kind="rubber")
    green_wire = m.mat("green_wire", "#2eb836", metallic=0.0, roughness=0.52, kind="rubber")

    # 1. Grounded dark steel chassis base (centered under crimson housing)
    _open_box(m, steel_dk, (0.0, 0.0, 0.011), (0.184, 0.214, 0.022), skip_bottom=False)

    # 2. Main chunky crimson housing with gentle forward console slope
    y0, y1 = -0.102, 0.102
    z_bot, z_front, z_back = 0.020, 0.108, 0.160
    _sloped_hull(m, red_dk, red_body, 0.088, y0, y1, z_bot, z_front, z_back)
    # Shift main body slightly left via offset framing? No, build right bus rail neatly centered around x = 0.
    # Let's add weathered steel edge corner trim on front-left & right-top shoulders
    _open_box(m, steel, (-0.086, -0.098, 0.064), (0.012, 0.012, 0.086), skip_bottom=True)
    _open_box(m, steel, (0.086, -0.098, 0.064), (0.012, 0.012, 0.086), skip_bottom=True)

    # 3. Ribbed front face (-Y): dark recessed louvre frame + 5 vertical steel ribs
    _open_box(m, steel_dk, (0.0, -0.103, 0.056), (0.128, 0.008, 0.056), skip_bottom=True)
    _open_box(m, grille_bg, (0.0, -0.107, 0.056), (0.112, 0.004, 0.044), skip_bottom=True)
    for i in range(5):
        rx = -0.040 + i * 0.020
        _open_box(m, steel, (rx, -0.1095, 0.056), (0.007, 0.005, 0.042), skip_bottom=True)

    # 4. Top sloped face: recessed dark grille panel (back-left) + framed red plate (front-left)
    slope_ang = atan2(z_back - z_front, y1 - y0)
    deck_z = 0.5 * (z_front + z_back)
    xf = m.xf(origin=(0.0, 0.0, deck_z), rot=(slope_ang, 0.0, 0.0))

    # Back recessed dark grille box with 4 horizontal louvre bars
    _open_box(xf, steel, (-0.028, 0.044, 0.005), (0.082, 0.072, 0.010), skip_bottom=True)
    _quad_up(xf, grille_bg, -0.028, 0.044, 0.0104, 0.066, 0.056)
    for i in range(4):
        gy = 0.026 + i * 0.012
        _open_box(xf, red_dk, (-0.028, gy, 0.0115), (0.062, 0.005, 0.004), skip_bottom=True)

    # Front framed crimson nameplate (steel border visible around raised red center)
    _open_box(xf, steel, (-0.028, -0.042, 0.005), (0.084, 0.062, 0.010), top_mat=steel, skip_bottom=True)
    _open_box(xf, red_body, (-0.028, -0.042, 0.0115), (0.064, 0.042, 0.004), skip_bottom=True)

    # Socket bosses on the right edge of the top deck where red/green jumper wires exit
    for wy in (0.044, -0.036):
        _open_box(xf, steel_dk, (0.050, wy, 0.009), (0.042, 0.036, 0.018), top_mat=steel, skip_bottom=True)

    # 5. Right-side steel mounting bus rail + twin insulator posts
    m.cyl(steel, (0.118, -0.072, 0.072), (0.118, 0.072, 0.072), 0.009, n=6, caps=True)
    for wy in (-0.050, 0.050):
        m.box(steel_dk, (0.102, wy, 0.072), (0.032, 0.014, 0.014))
    _insulator_post(m, (0.118, 0.052, 0.080), (0.28, -0.06, 0.95), steel_dk, ceramic, red_cap, scale=0.92)
    _insulator_post(m, (0.118, -0.052, 0.080), (0.28, -0.06, 0.95), steel_dk, ceramic, green_cap, scale=0.92)

    # Iconic looping red & green wire stubs from top sockets to side rail
    _wire_seg(
        m, red_wire,
        [(0.052, 0.046, 0.156), (0.082, 0.050, 0.168), (0.106, 0.050, 0.132), (0.114, 0.050, 0.090)],
        r=0.0062,
    )
    _wire_seg(
        m, green_wire,
        [(0.052, -0.038, 0.132), (0.086, -0.044, 0.136), (0.108, -0.048, 0.108), (0.114, -0.050, 0.086)],
        r=0.0062,
    )

    return m


def small_lamp() -> ItemModel:
    m = ItemModel("small-lamp")

    body = m.mat("body", "#a4a09a", metallic=0.14, roughness=0.60, kind="painted")
    body_dk = m.mat("body_dk", "#726e68", metallic=0.22, roughness=0.64, kind="painted")
    base_dk = m.mat("base_dk", "#3c3b38", metallic=0.35, roughness=0.72, kind="iron")
    copper = m.mat("copper", "#b47b4e", metallic=0.76, roughness=0.38, kind="metal")
    bezel = m.mat("bezel", "#8c8882", metallic=0.45, roughness=0.48, kind="metal")
    bulb = m.mat("bulb", "#eef6ff", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.26, 0.30, 0.36))
    bulb_rim = m.mat("bulb_rim", "#d4dde6", metallic=0.0, roughness=0.24, kind="glass")

    # 1. Molded pedestal base sitting flat at z = 0.0
    m.bevel_box(body_dk, (0.0, 0.0, 0.030), (0.194, 0.194, 0.060), bevel=0.010, top_mat=body)
    # Dark underside grounding trim skirt
    _open_box(m, base_dk, (0.0, 0.0, 0.006), (0.198, 0.198, 0.012), skip_bottom=False)

    # 2. Iconic molded side buttresses & front gusset ribs
    for sx in (-1.0, 1.0):
        for sy in (-0.056, 0.056):
            _open_box(m, body_dk, (sx * 0.101, sy, 0.025), (0.018, 0.026, 0.044), skip_bottom=False)
    for fx in (-0.052, 0.052):
        _open_box(m, base_dk, (fx, -0.101, 0.024), (0.018, 0.016, 0.042), skip_bottom=False)

    # 3. Four tiny copper corner bolts on top deck
    for sx in (-0.078, 0.078):
        for sy in (-0.078, 0.078):
            m.cyl(copper, (sx, sy, 0.058), (sx, sy, 0.066), 0.0075, n=6, caps=True)

    # 4. Tiny corner terminal lug on back-right (+X, +Y)
    _open_box(m, body_dk, (0.094, 0.074, 0.052), (0.044, 0.058, 0.068), top_mat=body, skip_bottom=False)
    m.cyl(base_dk, (0.088, 0.082, 0.085), (0.088, 0.082, 0.098), 0.012, n=6, caps=True)
    m.cyl(copper, (0.088, 0.082, 0.096), (0.088, 0.082, 0.128), 0.0068, n=6, caps=True)

    # 5. Rounded square bezel framing the bright frosted white-blue domed bulb lens
    m.bevel_box(bezel, (0.0, 0.0, 0.068), (0.132, 0.132, 0.022), bevel=0.012, top_mat=bulb_rim)
    # Clean low tapered collar seating the single smooth frosted glowing dome (no dome intersection)
    _cyl_top_cap(m, bulb_rim, (0.0, 0.0, 0.077), (0.0, 0.0, 0.089), 0.062, n=12, r2=0.056)
    m.dome(bulb, (0.0, 0.0, 0.085), rx=0.056, ry=0.056, rz=0.058, segs=12, rings=3, bottom=False, smooth=True)

    return m


def _curved_dish(
    m: ItemModel,
    front_mat: str,
    back_mat: str,
    rim_mat: str,
    width: float,
    height: float,
    depth: float,
    thick: float,
    nu: int = 6,
    nv: int = 2,
    origin=(0.0, 0.0, 0.0),
    rot=(0.0, 0.0, 0.0),
) -> None:
    """Watertight thick parabolic trough dish facing -Y in local space (outward CCW normals)."""
    xf = m.xf(origin=origin, rot=rot)
    f_grid = []
    b_grid = []
    fn_grid = []
    bn_grid = []
    for iv in range(nv + 1):
        tv = (iv / nv) * 2.0 - 1.0  # -1 bottom .. +1 top
        z = tv * (height * 0.5)
        f_row, b_row, fn_row, bn_row = [], [], [], []
        for iu in range(nu + 1):
            tu = (iu / nu) * 2.0 - 1.0  # -1 left .. +1 right
            x = tu * (width * 0.5)
            # Concave toward -Y: center is further back (+Y), edges curve forward (-Y)
            y_curve = depth * (1.0 - tu * tu) - 0.008 * (tv * tv)
            # Exact analytic tangent slope dy/dx = -2*depth*tu/(width/2)
            dydx = -4.0 * depth * tu / max(1e-6, width)
            # Outward front normal faces -Y
            nf = unit((dydx, -1.0, 0.08 * tv))
            nb = mul(nf, -1.0)
            p_f = (x, y_curve, z)
            p_b = add(p_f, mul(nb, thick))
            f_row.append(p_f)
            b_row.append(p_b)
            fn_row.append(nf)
            bn_row.append(nb)
        f_grid.append(f_row)
        b_grid.append(b_row)
        fn_grid.append(fn_row)
        bn_grid.append(bn_row)

    for iv in range(nv):
        v0, v1 = iv / nv, (iv + 1) / nv
        for iu in range(nu):
            u0, u1 = iu / nu, (iu + 1) / nu
            # Front concave face (-Y): cross(+X, +Z) = -Y
            xf.face(
                front_mat,
                [f_grid[iv][iu], f_grid[iv][iu + 1], f_grid[iv + 1][iu + 1], f_grid[iv + 1][iu]],
                uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                normals=[fn_grid[iv][iu], fn_grid[iv][iu + 1], fn_grid[iv + 1][iu + 1], fn_grid[iv + 1][iu]],
            )
            # Back convex face (+Y)
            xf.face(
                back_mat,
                [b_grid[iv][iu + 1], b_grid[iv][iu], b_grid[iv + 1][iu], b_grid[iv + 1][iu + 1]],
                uv=((u1, v0), (u0, v0), (u0, v1), (u1, v1)),
                normals=[bn_grid[iv][iu + 1], bn_grid[iv][iu], bn_grid[iv + 1][iu], bn_grid[iv + 1][iu + 1]],
            )

    # Watertight rim strips
    for iu in range(nu):
        # Bottom (-Z)
        xf.face(rim_mat, [b_grid[0][iu], b_grid[0][iu + 1], f_grid[0][iu + 1], f_grid[0][iu]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Top (+Z)
        xf.face(rim_mat, [f_grid[nv][iu], f_grid[nv][iu + 1], b_grid[nv][iu + 1], b_grid[nv][iu]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
    for iv in range(nv):
        # Left (-X)
        xf.face(rim_mat, [f_grid[iv][0], f_grid[iv + 1][0], b_grid[iv + 1][0], b_grid[iv][0]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))
        # Right (+X)
        xf.face(rim_mat, [b_grid[iv][nu], b_grid[iv + 1][nu], f_grid[iv + 1][nu], f_grid[iv][nu]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def radar() -> ItemModel:
    m = ItemModel("radar")

    steel = m.mat("steel", "#76726a", metallic=0.68, roughness=0.48, kind="metal")
    steel_dk = m.mat("steel_dk", "#48443e", metallic=0.64, roughness=0.58, kind="iron")
    frame_lt = m.mat("frame_lt", "#928c7c", metallic=0.55, roughness=0.48, kind="metal")
    rim_tan = m.mat("rim_tan", "#c8964a", metallic=0.35, roughness=0.50, kind="painted")
    dish_front = m.mat("dish_front", "#e4e0d0", metallic=0.14, roughness=0.46, kind="painted")
    dish_back = m.mat("dish_back", "#9c968a", metallic=0.22, roughness=0.54, kind="painted")
    horn = m.mat("horn", "#dce0e4", metallic=0.72, roughness=0.32, kind="metal")
    copper = m.mat("copper", "#a86e3c", metallic=0.74, roughness=0.42, kind="metal")

    # 1. Grounded 4-legged splayed truss base
    foot_r = 0.122
    top_r = 0.084
    top_z = 0.072
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            f_pt = (sx * foot_r, sy * foot_r, 0.012)
            t_pt = (sx * top_r, sy * top_r, top_z)
            # Flat grounded foot pad at z = 0.0
            _open_box(m, steel_dk, (sx * foot_r, sy * foot_r, 0.009), (0.036, 0.036, 0.018), skip_bottom=False)
            # Splayed armored corner leg strut
            _beam_no_caps(m, frame_lt, f_pt, t_pt, 0.022, 0.022)

    # 2. Horizontal square truss deck tying all 4 legs together
    fr_z = 0.070
    _beam_no_caps(m, steel, (-top_r, -top_r, fr_z), (top_r, -top_r, fr_z), 0.024, 0.018)
    _beam_no_caps(m, steel, (-top_r, top_r, fr_z), (top_r, top_r, fr_z), 0.024, 0.018)
    _beam_no_caps(m, steel, (-top_r, -top_r, fr_z), (-top_r, top_r, fr_z), 0.024, 0.018)
    _beam_no_caps(m, steel, (top_r, -top_r, fr_z), (top_r, top_r, fr_z), 0.024, 0.018)
    # Lower front/back dark grating cross-tie bar
    _beam_no_caps(m, steel_dk, (-0.072, -0.072, 0.034), (0.072, -0.072, 0.034), 0.018, 0.014)
    _beam_no_caps(m, steel_dk, (-0.072, 0.072, 0.034), (0.072, 0.072, 0.034), 0.018, 0.014)
    # Central recessed dark floor plate supporting the azimuth turret
    _open_box(m, steel_dk, (0.0, 0.0, 0.058), (0.148, 0.148, 0.022), skip_bottom=False)

    # Side drive motor cylinder on back-right (+X, +Y) matching Factorio radar icon
    _cyl_top_cap(m, steel_dk, (0.094, 0.044, 0.054), (0.094, 0.044, 0.118), 0.028, n=6)
    _cyl_top_cap(m, steel, (0.094, 0.044, 0.118), (0.094, 0.044, 0.132), 0.018, n=6)

    # 3. Circular azimuth turret ring & rotating hub (stepped solid cylinders — crisp & low-tri)
    _cyl_top_cap(m, steel_dk, (0.0, 0.0, 0.068), (0.0, 0.0, 0.094), 0.066, n=10)
    _cyl_top_cap(m, frame_lt, (0.0, 0.0, 0.094), (0.0, 0.0, 0.106), 0.058, n=10)
    _cyl_top_cap(m, steel, (0.0, 0.0, 0.106), (0.0, 0.0, 0.114), 0.044, n=8)
    # Twin copper/brass power terminals on top of the turret hub
    _cyl_top_cap(m, copper, (-0.020, -0.014, 0.112), (-0.020, -0.014, 0.128), 0.008, n=4)
    _cyl_top_cap(m, copper, (0.020, -0.014, 0.112), (0.020, -0.014, 0.128), 0.008, n=4)

    # 4. Dish mount yoke supporting the angled curved parabolic dish
    _beam_no_caps(m, steel_dk, (-0.046, 0.036, 0.104), (-0.046, 0.056, 0.168), 0.016, 0.016)
    _beam_no_caps(m, steel_dk, (0.046, 0.036, 0.104), (0.046, 0.056, 0.168), 0.016, 0.016)

    # 5. Angled curved pale cream-white parabolic dish with weathered tan rim trim
    # Leaning back and turned, so its broad face shows from above and the front as in the icon.
    dish_origin = (0.0, 0.016, 0.172)
    dish_rot = (-0.55, 0.0, -0.45)
    _curved_dish(
        m,
        front_mat=dish_front,
        back_mat=dish_back,
        rim_mat=rim_tan,
        width=0.228,
        height=0.146,
        depth=0.046,
        thick=0.012,
        nu=5,
        nv=1,
        origin=dish_origin,
        rot=dish_rot,
    )

    # 6. Central feed horn arm projecting forward from dish center toward -Y
    xf_dish = m.xf(origin=dish_origin, rot=dish_rot)
    xf_dish.cyl(copper, (0.0, 0.048, 0.0), (0.0, 0.032, 0.0), 0.014, n=5, caps=True)
    xf_dish.cyl(horn, (0.0, 0.036, 0.0), (0.0, -0.098, -0.010), 0.0085, n=5, r2=0.006, caps=True)

    return m


BUILDERS = {
    "arithmetic-combinator": arithmetic_combinator,
    "decider-combinator": decider_combinator,
    "constant-combinator": constant_combinator,
    "selector-combinator": selector_combinator,
    "small-lamp": small_lamp,
    "radar": radar,
}


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        out_path = OUT_DIR / f"{name}.glb"
        st = model.save(out_path, strict_size=True)
        sx, sz, h = st["size"]
        kb = out_path.stat().st_size / 1024.0
        print(
            f"{name:24s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
