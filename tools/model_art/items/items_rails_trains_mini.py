"""Wave 5 Foundry PBR 3D items: miniature rails, signals, and trains (7 items).

Exports Factorio 2.1 railway miniatures into `model-packs/foundry/items/<name>.glb`:
  - rail
  - train-stop
  - rail-signal
  - rail-chain-signal
  - locomotive
  - cargo-wagon
  - fluid-wagon

Authoring coordinates are Z-up (+X east, +Y north, +Z up) with every item's
front facing -Y (Godot +Z, toward the preview camera, matching items_modules.py).
item_forge.py maps Z-up -> Godot Y-up (+X east, +Y up, -Z north), grounds y_min=0,
and centres XZ.
"""
from __future__ import annotations

from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from item_forge import ItemModel, X, Y, Z, add, cross, dot, mul, sub, unit  # noqa: E402

REPO = HERE.parents[2]
OUT_DIR = REPO / "model-packs" / "foundry" / "items"


# ---------------------------------------------------------------------------
# Closed watertight geometry helpers (strictly outward CCW winding)
# ---------------------------------------------------------------------------

def _extrude_x(
    m: ItemModel,
    mat: str,
    profile_yz,
    x0: float,
    x1: float,
    cap_mat: str | None = None,
    face_mats=None,
) -> None:
    """Extrude a closed CCW 2D (y, z) polygon along +X from `x0` to `x1`."""
    n = len(profile_yz)
    if n < 3 or x1 <= x0:
        return
    # Enforce CCW winding in (Y, Z) so +X is outward.
    area2 = 0.0
    for i in range(n):
        y0, z0 = profile_yz[i]
        y1, z1 = profile_yz[(i + 1) % n]
        area2 += y0 * z1 - y1 * z0
    if area2 < 0.0:
        profile_yz = list(reversed(profile_yz))
        if face_mats is not None:
            face_mats = list(reversed(face_mats))

    p0 = [(x0, y, z) for y, z in profile_yz]
    p1 = [(x1, y, z) for y, z in profile_yz]
    cm = cap_mat or mat
    m.face(cm, p1, normals=[X] * n, concave=True)
    m.face(cm, p0[::-1], normals=[mul(X, -1.0)] * n, concave=True)
    for i in range(n):
        j = (i + 1) % n
        fm = face_mats[i] if face_mats is not None else mat
        m.face(fm, [p0[i], p0[j], p1[j], p1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _extrude_y(
    m: ItemModel,
    mat: str,
    profile_xz,
    y0: float,
    y1: float,
    cap_mat: str | None = None,
    face_mats=None,
) -> None:
    """Extrude a closed 2D (x, z) polygon along +Y from `y0` to `y1`."""
    n = len(profile_xz)
    if n < 3 or y1 <= y0:
        return
    # In frame (u=+Z, v=+X, w=+Y), CCW in (Z, X) has positive area2 = sum(z0*x1 - z1*x0),
    # which means NEGATIVE area2 in (X, Z). Enforce positive area2 in (Z, X).
    area2_zx = 0.0
    for i in range(n):
        x0, z0 = profile_xz[i]
        x1, z1 = profile_xz[(i + 1) % n]
        area2_zx += z0 * x1 - z1 * x0
    if area2_zx < 0.0:
        profile_xz = list(reversed(profile_xz))
        if face_mats is not None:
            face_mats = list(reversed(face_mats))

    p0 = [(x, y0, z) for x, z in profile_xz]
    p1 = [(x, y1, z) for x, z in profile_xz]
    cm = cap_mat or mat
    m.face(cm, p1, normals=[Y] * n, concave=True)
    m.face(cm, p0[::-1], normals=[mul(Y, -1.0)] * n, concave=True)
    for i in range(n):
        j = (i + 1) % n
        fm = face_mats[i] if face_mats is not None else mat
        m.face(fm, [p0[i], p0[j], p1[j], p1[i]], uv=((0, 0), (1, 0), (1, 1), (0, 1)))


def _revolve_y(
    m: ItemModel,
    mat: str,
    profile_yr,
    n: int = 10,
    cx: float = 0.0,
    cz: float = 0.0,
    smooth: bool = True,
    cap_start: bool = True,
    cap_end: bool = True,
    cap_mat: str | None = None,
) -> None:
    """Revolve a (y, r) polyline (increasing `y`) around an axis parallel to +Y."""
    k = len(profile_yr)
    if k < 2:
        return
    angs = [tau * i / n for i in range(n)]
    sa = [sin(a) for a in angs]
    ca = [cos(a) for a in angs]

    seg_n = []
    for i in range(k - 1):
        dy = profile_yr[i + 1][0] - profile_yr[i][0]
        dr = profile_yr[i + 1][1] - profile_yr[i][1]
        ln = sqrt(dy * dy + dr * dr)
        seg_n.append((0.0, 1.0) if ln < 1e-12 else (-dr / ln, dy / ln))

    if smooth:
        v_n = [seg_n[0]]
        for i in range(1, k - 1):
            ny = seg_n[i - 1][0] + seg_n[i][0]
            nr = seg_n[i - 1][1] + seg_n[i][1]
            ln = sqrt(ny * ny + nr * nr)
            v_n.append((ny / ln, nr / ln) if ln > 1e-9 else seg_n[i])
        v_n.append(seg_n[-1])
    else:
        v_n = None

    rings = [[(cx + r * sa[s], y, cz + r * ca[s]) for s in range(n)] for y, r in profile_yr]
    for i in range(k - 1):
        lo, hi = rings[i], rings[i + 1]
        v0, v1 = i / (k - 1), (i + 1) / (k - 1)
        for s in range(n):
            s2 = (s + 1) % n
            u0, u1 = s / n, (s + 1) / n
            if smooth:
                ny0, nr0 = v_n[i]
                ny1, nr1 = v_n[i + 1]
                nrms = [
                    unit((nr0 * sa[s], ny0, nr0 * ca[s])),
                    unit((nr0 * sa[s2], ny0, nr0 * ca[s2])),
                    unit((nr1 * sa[s2], ny1, nr1 * ca[s2])),
                    unit((nr1 * sa[s], ny1, nr1 * ca[s])),
                ]
            else:
                nrms = None
            m.face(
                mat,
                [lo[s], lo[s2], hi[s2], hi[s]],
                uv=((u0, v0), (u1, v0), (u1, v1), (u0, v1)),
                normals=nrms,
            )

    cm = cap_mat or mat
    if cap_start and profile_yr[0][1] > 1e-6:
        m.face(cm, rings[0][::-1], normals=[mul(Y, -1.0)] * n)
    if cap_end and profile_yr[-1][1] > 1e-6:
        m.face(cm, rings[-1], normals=[Y] * n)


def _pipe_tube(m: ItemModel, mat: str, pts, r: float, n: int = 6) -> None:
    """Closed watertight tubular pipe sweeping along polyline `pts` with mitered rings."""
    k = len(pts)
    if k < 2:
        return
    tans = []
    for i in range(k):
        if i == 0:
            tans.append(unit(sub(pts[1], pts[0])))
        elif i == k - 1:
            tans.append(unit(sub(pts[-1], pts[-2])))
        else:
            t0 = unit(sub(pts[i], pts[i - 1]))
            t1 = unit(sub(pts[i + 1], pts[i]))
            tans.append(unit(add(t0, t1), t1))

    # Parallel-transport orthonormal frame along tangent (pipes lie mostly in X-Z plane)
    u = unit(cross(Y, tans[0]), Z)
    v = cross(tans[0], u)
    rings = []
    angs = [tau * s / n for s in range(n)]
    for i, (p, t) in enumerate(zip(pts, tans)):
        if i > 0:
            proj = sub(u, mul(t, dot(u, t)))
            u = unit(proj, u)
            v = cross(t, u)
        rings.append([
            add(p, add(mul(u, r * cos(a)), mul(v, r * sin(a))))
            for a in angs
        ])

    for i in range(k - 1):
        r0, r1 = rings[i], rings[i + 1]
        for s in range(n):
            s2 = (s + 1) % n
            m.face(
                mat,
                [r0[s], r0[s2], r1[s2], r1[s]],
                uv=((s / n, i / (k - 1)), ((s + 1) / n, i / (k - 1)), ((s + 1) / n, (i + 1) / (k - 1)), (s / n, (i + 1) / (k - 1))),
            )
    m.face(mat, rings[0][::-1], normals=[mul(tans[0], -1.0)] * n)
    m.face(mat, rings[-1], normals=[tans[-1]] * n)


def _pebble(m: ItemModel, mat: str, cx: float, cy: float, z0: float, rx: float, ry: float, h: float, yaw: float) -> None:
    """Tiny flat-bottomed 5-sided gravel chunk (6 tris + 2 base = 8 tris)."""
    pts = [
        (cx + rx * cos(yaw + tau * i / 4.0), cy + ry * sin(yaw + tau * i / 4.0), z0)
        for i in range(4)
    ]
    apex = (cx + rx * 0.12 * cos(yaw), cy + ry * 0.12 * sin(yaw), z0 + h)
    m.face(mat, pts[::-1], normals=[mul(Z, -1.0)] * 4)
    for i in range(4):
        j = (i + 1) % 4
        m.face(mat, [pts[i], pts[j], apex], uv=((0, 0), (1, 0), (0.5, 1)))


def _add_wheel_set(
    m: ItemModel,
    wheel_mat: str,
    bogie_mat: str,
    wheel_xs: tuple[float, float],
    axle_ys: tuple[float, float],
    wheel_r: float,
    wheel_w: float,
    frame_y_len: float,
    frame_z: float,
    frame_h: float,
    n: int = 8,
) -> None:
    """Build 4 flanged wheels grounded at z=0 with left/right bogie side beams."""
    zc = wheel_r
    for wx in wheel_xs:
        sgn = -1.0 if wx < 0.0 else 1.0
        for ay in axle_ys:
            m.cyl(
                wheel_mat,
                (wx - wheel_w * 0.5, ay, zc),
                (wx + wheel_w * 0.5, ay, zc),
                wheel_r,
                n=n,
                caps=True,
                cap_mat=bogie_mat,
            )
        # Bogie side frame bar bridging the two axles
        m.box(
            bogie_mat,
            (wx + sgn * (wheel_w * 0.5 + 0.004), 0.0, frame_z),
            (0.014, frame_y_len, frame_h),
        )


def _clamp_foot(m: ItemModel, clamp_mat: str, bolt_mat: str, cx: float, cy: float, z_bot: float = 0.0) -> None:
    """Compact angled rail-side clamp block anchoring a signal pipe foot."""
    m.bevel_box(clamp_mat, (cx, cy, z_bot + 0.022), (0.044, 0.050, 0.044), bevel=0.005)
    m.box(bolt_mat, (cx + 0.002, cy - 0.024, z_bot + 0.024), (0.018, 0.010, 0.016))


# ---------------------------------------------------------------------------
# 1. rail
# ---------------------------------------------------------------------------

def rail() -> ItemModel:
    m = ItemModel("rail")
    ballast = m.mat("ballast", "#3c3630", metallic=0.0, roughness=0.92, kind="rock")
    ballast_dk = m.mat("ballast_dk", "#322e28", metallic=0.0, roughness=0.95, kind="rock")
    ballast_lt = m.mat("ballast_lt", "#6c645a", metallic=0.0, roughness=0.88, kind="rock")
    wood = m.mat("wood", "#dca834", metallic=0.0, roughness=0.78, kind="painted")
    wood_lt = m.mat("wood_lt", "#f4c850", metallic=0.0, roughness=0.72, kind="painted")
    wood_dk = m.mat("wood_dk", "#9c7020", metallic=0.0, roughness=0.84, kind="wood")
    rail_top = m.mat("rail_top", "#eceef0", metallic=0.90, roughness=0.24, kind="metal")
    rail_web = m.mat("rail_web", "#787e84", metallic=0.82, roughness=0.42, kind="metal")
    clip = m.mat("clip", "#2c3034", metallic=0.72, roughness=0.56, kind="iron")

    # 1. Trapezoidal crushed ballast bed along X (x = -0.158 .. +0.158)
    bed_yz = [(-0.128, 0.000), (0.128, 0.000), (0.104, 0.020), (-0.104, 0.020)]
    _extrude_x(
        m,
        ballast,
        bed_yz,
        -0.158,
        0.158,
        cap_mat=ballast_dk,
        face_mats=[ballast_dk, ballast, ballast_lt, ballast],
    )

    # 2. Loose crushed gravel stones along front/back ballast shoulders
    pebbles = (
        (-0.122, -0.122, 0.019, 0.015, 0.016, 0.4, ballast_lt),
        (-0.044, -0.125, 0.017, 0.014, 0.015, 1.1, ballast),
        (0.036, -0.122, 0.020, 0.016, 0.017, 0.2, ballast_lt),
        (0.118, -0.120, 0.018, 0.015, 0.015, 0.8, ballast),
        (-0.098, 0.122, 0.018, 0.015, 0.016, 0.6, ballast),
        (-0.012, 0.124, 0.019, 0.014, 0.015, 1.3, ballast_lt),
        (0.072, 0.120, 0.018, 0.015, 0.016, 0.3, ballast),
        (0.132, 0.118, 0.016, 0.014, 0.014, 1.0, ballast_dk),
    )
    for px, py, rx, ry, h, yaw, pmat in pebbles:
        _pebble(m, pmat, px, py, 0.0, rx, ry, h, yaw)

    # 3. Four weathered wooden/amber cross sleepers
    sleeper_xs = (-0.114, -0.038, 0.038, 0.114)
    for sx in sleeper_xs:
        m.bevel_box(wood, (sx, 0.0, 0.026), (0.038, 0.228, 0.024), bevel=0.004, top_mat=wood_lt)
        # Subtle darker tie edge accent along rail seat underside? Kept clean with bevel_box.

    # 4. Twin parallel steel I-rails along X at y = -0.064 and y = +0.064
    for ry in (-0.064, 0.064):
        i_profile = [
            (ry - 0.015, 0.036),
            (ry + 0.015, 0.036),
            (ry + 0.015, 0.043),
            (ry + 0.006, 0.045),
            (ry + 0.006, 0.061),
            (ry + 0.013, 0.064),
            (ry + 0.013, 0.074),
            (ry - 0.013, 0.074),
            (ry - 0.013, 0.064),
            (ry - 0.006, 0.061),
            (ry - 0.006, 0.045),
            (ry - 0.015, 0.043),
        ]
        # Top running surface (segment 6 -> 7) uses gleaming rail_top; rest rail_web
        fmats = [rail_web] * 6 + [rail_top] + [rail_web] * 5
        _extrude_x(m, rail_web, i_profile, -0.160, 0.160, cap_mat=rail_web, face_mats=fmats)

        # 5. Four dark base tie clips gripping the rail foot over each sleeper
        for sx in sleeper_xs:
            m.box(clip, (sx, ry, 0.041), (0.020, 0.040, 0.011))

    # Ground-tint reminder: use wood_dk on bottom sleeper skirt strips
    m.box(wood_dk, (sleeper_xs[0], 0.0, 0.014), (0.038, 0.228, 0.004))
    m.box(wood_dk, (sleeper_xs[3], 0.0, 0.014), (0.038, 0.228, 0.004))
    return m


# ---------------------------------------------------------------------------
# 2. train-stop
# ---------------------------------------------------------------------------

def train_stop() -> ItemModel:
    m = ItemModel("train-stop")
    steel_lt = m.mat("steel_lt", "#868c92", metallic=0.80, roughness=0.38, kind="metal")
    steel_dk = m.mat("steel_dk", "#52565c", metallic=0.78, roughness=0.48, kind="metal")
    clamp = m.mat("clamp", "#34383c", metallic=0.70, roughness=0.58, kind="iron")
    pipe_br = m.mat("pipe_br", "#746248", metallic=0.66, roughness=0.46, kind="metal")
    red = m.mat("red", "#c42a22", metallic=0.14, roughness=0.40, kind="painted")
    red_dk = m.mat("red_dk", "#8a1b16", metallic=0.18, roughness=0.48, kind="painted")
    amber = m.mat("amber", "#f29e20", metallic=0.0, roughness=0.20, kind="emissive", glow=(0.48, 0.26, 0.03))

    # 1. Heavy steel foot pad under lattice tower (left side, x = -0.092)
    m.bevel_box(steel_dk, (-0.092, 0.0, 0.013), (0.096, 0.068, 0.026), bevel=0.005, top_mat=steel_lt)

    # 2. Grey-steel lattice tower post (4 vertical corner columns)
    col_xs = (-0.118, -0.066)
    col_ys = (-0.021, 0.021)
    for cx in col_xs:
        for cy in col_ys:
            m.box(steel_lt, (cx, cy, 0.120), (0.011, 0.011, 0.194))

    # Diagonal zigzag lattice cross-bracing on front (-Y) and back (+Y)
    z_pts = (0.034, 0.088, 0.142, 0.196)
    for i in range(3):
        xa, xb = (col_xs[0], col_xs[1]) if (i % 2 == 0) else (col_xs[1], col_xs[0])
        m.beam(steel_lt, (xa, -0.021, z_pts[i]), (xb, -0.021, z_pts[i + 1]), 0.009, 0.008, up=Y)
        m.beam(steel_dk, (xb, 0.021, z_pts[i]), (xa, 0.021, z_pts[i + 1]), 0.009, 0.008, up=Y)

    # Short diagonal knee brace supporting the overhanging gantry arm
    m.beam(steel_lt, (-0.068, 0.0, 0.168), (-0.020, 0.0, 0.220), 0.014, 0.014, up=X)

    # 3. S-curved dark bronze-steel pipe foot running down-right to rail clamp
    pipe_pts = [
        (-0.064, 0.0, 0.044),
        (-0.022, 0.0, 0.024),
        (0.024, 0.0, 0.044),
        (0.058, 0.0, 0.082),
        (0.100, 0.0, 0.064),
        (0.118, 0.0, 0.028),
    ]
    _pipe_tube(m, pipe_br, pipe_pts, 0.015, n=6)
    _clamp_foot(m, clamp, steel_dk, 0.118, 0.0, z_bot=0.0)

    # 4. Overhanging crimson-red gantry arm / signal box
    # Rear pivot cap directly over the lattice tower
    m.bevel_box(red, (-0.082, 0.0, 0.236), (0.092, 0.068, 0.048), bevel=0.008, top_mat=red)
    # Tapered overhanging beam extending to +X
    arm_xz = [
        (-0.048, 0.214),
        (0.028, 0.214),
        (0.054, 0.222),
        (0.132, 0.222),
        (0.136, 0.246),
        (0.036, 0.260),
        (-0.048, 0.260),
    ]
    _extrude_y(m, red, arm_xz, -0.028, 0.028, cap_mat=red_dk)
    # Under-slung red lamp pod near front-right tip
    m.bevel_box(red_dk, (0.092, 0.0, 0.212), (0.076, 0.056, 0.024), bevel=0.004, top_mat=red)

    # Twin thin silver-grey tension rods along top edge
    for ry in (-0.022, 0.022):
        m.beam(steel_lt, (-0.062, ry, 0.262), (0.128, ry, 0.244), 0.007, 0.007, up=Z)

    # 5. Two glowing amber lamps tucked underneath the overhanging tip
    for lx in (0.072, 0.112):
        m.box(amber, (lx, -0.031, 0.214), (0.030, 0.012, 0.024))

    return m


# ---------------------------------------------------------------------------
# 3. rail-signal
# ---------------------------------------------------------------------------

def rail_signal() -> ItemModel:
    m = ItemModel("rail-signal")
    steel_lt = m.mat("steel_lt", "#868c92", metallic=0.80, roughness=0.38, kind="metal")
    steel_dk = m.mat("steel_dk", "#5a5e62", metallic=0.76, roughness=0.48, kind="metal")
    clamp = m.mat("clamp", "#34383c", metallic=0.70, roughness=0.58, kind="iron")
    pipe_br = m.mat("pipe_br", "#746248", metallic=0.66, roughness=0.46, kind="metal")
    red_l = m.mat("red_l", "#f83828", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.62, 0.08, 0.06))
    yel_l = m.mat("yel_l", "#f8dc28", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.58, 0.46, 0.04))
    grn_l = m.mat("grn_l", "#38f038", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.08, 0.56, 0.08))

    tx = -0.040
    # 1. Rear spine tower column anchored down to z=0
    m.bevel_box(steel_dk, (tx, 0.022, 0.130), (0.064, 0.058, 0.258), bevel=0.006, top_mat=steel_lt)
    # Foot base pad under bottom tier
    m.bevel_box(clamp, (tx, 0.0, 0.010), (0.128, 0.088, 0.020), bevel=0.004, top_mat=steel_dk)

    # 2. Three stacked flanged signal housings with round glowing beacon lenses
    tiers = (
        (0.056, grn_l),  # bottom green
        (0.138, yel_l),  # middle yellow
        (0.220, red_l),  # top red
    )
    for tz, lmat in tiers:
        # Wide chamfered mounting wing bracket
        wing_xz = [
            (tx - 0.072, tz - 0.024),
            (tx + 0.072, tz - 0.024),
            (tx + 0.046, tz + 0.026),
            (tx - 0.046, tz + 0.026),
        ]
        _extrude_y(m, steel_lt, wing_xz, -0.014, 0.028, cap_mat=steel_dk)
        # Round dark steel lens bezel housing facing -Y
        m.cyl(steel_dk, (tx, 0.004, tz + 0.004), (tx, -0.040, tz + 0.004), 0.032, n=8, caps=True, cap_mat=clamp)
        # Upper eyebrow visor cap
        m.box(steel_lt, (tx, -0.038, tz + 0.032), (0.044, 0.024, 0.008))
        # Bright glowing round beacon lens dome facing -Y
        xf = m.xf(origin=(tx, -0.038, tz + 0.004), rot=(pi * 0.5, 0.0, 0.0))
        xf.dome(lmat, (0.0, 0.0, 0.0), rx=0.025, ry=0.025, rz=0.020, segs=8, rings=2, bottom=True)

    # 3. Curved side pipe foot going right (+X) down into rail clamp foot
    pipe_pts = [
        (tx + 0.036, 0.012, 0.068),
        (0.056, 0.008, 0.118),
        (0.100, 0.002, 0.096),
        (0.112, 0.000, 0.030),
    ]
    _pipe_tube(m, pipe_br, pipe_pts, 0.016, n=6)
    _clamp_foot(m, clamp, steel_dk, 0.112, 0.0, z_bot=0.0)
    return m


# ---------------------------------------------------------------------------
# 4. rail-chain-signal
# ---------------------------------------------------------------------------

def rail_chain_signal() -> ItemModel:
    m = ItemModel("rail-chain-signal")
    steel_lt = m.mat("steel_lt", "#868c92", metallic=0.80, roughness=0.38, kind="metal")
    steel_dk = m.mat("steel_dk", "#52565c", metallic=0.78, roughness=0.48, kind="metal")
    clamp = m.mat("clamp", "#34383c", metallic=0.70, roughness=0.58, kind="iron")
    trim = m.mat("trim", "#8e6a54", metallic=0.58, roughness=0.46, kind="metal")
    pipe_br = m.mat("pipe_br", "#746248", metallic=0.66, roughness=0.46, kind="metal")
    cyan = m.mat("cyan", "#20b8ff", metallic=0.0, roughness=0.14, kind="emissive", glow=(0.08, 0.45, 0.72))

    lx = -0.072
    # 1. Left dark steel-bronze cradle base holding the glowing dome lamp
    m.bevel_box(trim, (lx, 0.0, 0.034), (0.106, 0.108, 0.068), bevel=0.008, top_mat=steel_dk)
    # Protective cradle cheek plates left/right of the lamp
    for sx in (-1.0, 1.0):
        m.box(steel_dk, (lx + sx * 0.048, 0.004, 0.084), (0.012, 0.078, 0.048))
    # Rear dark reflector shield behind the dome
    m.box(steel_lt, (lx, 0.046, 0.098), (0.088, 0.014, 0.068))

    # 2. Large bright glowing sky-blue/cyan dome lamp
    m.cyl(cyan, (lx, 0.0, 0.064), (lx, 0.0, 0.116), 0.044, n=12, caps=True)
    m.dome(cyan, (lx, 0.0, 0.114), rx=0.044, ry=0.044, rz=0.046, segs=12, rings=3, bottom=True)

    # Thin curved bronze-steel front guard arch framing the lamp base
    guard_pts = [
        (lx - 0.046, -0.044, 0.064),
        (lx - 0.030, -0.050, 0.098),
        (lx, -0.052, 0.110),
        (lx + 0.030, -0.050, 0.098),
        (lx + 0.046, -0.044, 0.064),
    ]
    for a, b in zip(guard_pts[:-1], guard_pts[1:]):
        m.beam(trim, a, b, 0.006, 0.006, up=Y)

    # 3. Middle dark grey-steel junction/mount box bolted beside the lamp
    m.bevel_box(steel_dk, (0.022, 0.0, 0.050), (0.072, 0.094, 0.096), bevel=0.008, top_mat=steel_lt)
    # Raised louvered steel cover plate on front/top of mount box
    m.box(steel_lt, (0.022, -0.046, 0.052), (0.052, 0.008, 0.056))
    m.box(clamp, (0.022, 0.0, 0.100), (0.046, 0.058, 0.010))

    # 4. Curved right pipe foot leading down to rail-clamp block
    pipe_pts = [
        (0.046, 0.0, 0.076),
        (0.088, 0.0, 0.104),
        (0.122, 0.0, 0.074),
        (0.122, 0.0, 0.030),
    ]
    _pipe_tube(m, pipe_br, pipe_pts, 0.016, n=6)
    _clamp_foot(m, clamp, steel_dk, 0.122, 0.0, z_bot=0.0)
    return m


# ---------------------------------------------------------------------------
# 5. locomotive
# ---------------------------------------------------------------------------

def locomotive() -> ItemModel:
    m = ItemModel("locomotive")
    bogie = m.mat("bogie", "#3e4246", metallic=0.72, roughness=0.58, kind="iron")
    wheel = m.mat("wheel", "#6a7076", metallic=0.86, roughness=0.38, kind="metal")
    red = m.mat("red", "#a82824", metallic=0.14, roughness=0.40, kind="painted")
    red_dk = m.mat("red_dk", "#7c1c1a", metallic=0.18, roughness=0.48, kind="painted")
    silver = m.mat("silver", "#a8adb2", metallic=0.78, roughness=0.34, kind="metal")
    silver_dk = m.mat("silver_dk", "#6e747a", metallic=0.76, roughness=0.44, kind="metal")
    window = m.mat("window", "#dce2e8", metallic=0.12, roughness=0.18, kind="glass")
    lamp = m.mat("lamp", "#f2d860", metallic=0.0, roughness=0.16, kind="emissive", glow=(0.55, 0.44, 0.10))

    # 1. Wheel bogies & dark gunmetal lower chassis skirt (grounded at z=0)
    _add_wheel_set(
        m,
        wheel_mat=wheel,
        bogie_mat=bogie,
        wheel_xs=(-0.068, 0.068),
        axle_ys=(-0.068, 0.068),
        wheel_r=0.030,
        wheel_w=0.018,
        frame_y_len=0.220,
        frame_z=0.038,
        frame_h=0.024,
        n=8,
    )
    m.box(bogie, (0.0, 0.008, 0.056), (0.140, 0.250, 0.032))
    # Rear coupler bumper block
    m.box(bogie, (0.0, 0.144, 0.050), (0.118, 0.024, 0.026))

    # 2. Front crimson-red V-shaped angled cowcatcher / plow (faces -Y)
    left_wing = [(-0.082, -0.108), (-0.004, -0.158), (0.004, -0.142), (-0.070, -0.098)]
    right_wing = [(0.082, -0.108), (0.004, -0.158), (-0.004, -0.142), (0.070, -0.098)]
    m.prism(red, left_wing, 0.012, 0.070, cap_mat=red_dk)
    m.prism(red, right_wing, 0.012, 0.070, cap_mat=red_dk)

    # 3. Silver-grey engine cowl & radiator hood (y = -0.116 .. +0.028)
    m.bevel_box(silver_dk, (0.0, -0.044, 0.112), (0.122, 0.144, 0.090), bevel=0.014, top_mat=silver)
    # Raised cooling louver / radiator vents on both sides
    for sx in (-1.0, 1.0):
        m.box(bogie, (sx * 0.064, -0.046, 0.110), (0.010, 0.092, 0.048))
        # Crimson-red side stripe skirt running along hood & cab base
        m.box(red_dk, (sx * 0.072, 0.010, 0.074), (0.008, 0.228, 0.020))

    # Crimson-red hood crown trim chevron pointing forward toward nose
    m.box(red, (0.0, -0.010, 0.158), (0.086, 0.078, 0.008))

    # Top engine exhaust / vent cowl
    m.box(silver, (0.0, -0.068, 0.162), (0.064, 0.036, 0.014))

    # 4. Crimson-red front nose brow & glowing yellow headlamp lens
    m.box(red, (0.0, -0.116, 0.112), (0.120, 0.024, 0.046))
    m.cyl(bogie, (0.0, -0.118, 0.106), (0.0, -0.136, 0.106), 0.024, n=6, caps=True)
    xf_lamp = m.xf(origin=(0.0, -0.135, 0.106), rot=(pi * 0.5, 0.0, 0.0))
    xf_lamp.dome(lamp, (0.0, 0.0, 0.0), rx=0.018, ry=0.018, rz=0.012, segs=6, rings=2, bottom=True)

    # 5. Crimson-red armored cab & domed roof (rear, y = +0.026 .. +0.144)
    m.bevel_box(red_dk, (0.0, 0.084, 0.136), (0.144, 0.118, 0.126), bevel=0.016, top_mat=red)
    m.box(red, (0.0, 0.084, 0.204), (0.128, 0.104, 0.022))
    # Pale glowing-tinted cab side windows
    for sx in (-1.0, 1.0):
        m.box(window, (sx * 0.074, 0.086, 0.150), (0.006, 0.062, 0.030))

    return m


# ---------------------------------------------------------------------------
# 6. cargo-wagon
# ---------------------------------------------------------------------------

def cargo_wagon() -> ItemModel:
    m = ItemModel("cargo-wagon")
    bogie = m.mat("bogie", "#3e4246", metallic=0.72, roughness=0.58, kind="iron")
    wheel = m.mat("wheel", "#6a7076", metallic=0.86, roughness=0.38, kind="metal")
    body_lt = m.mat("body_lt", "#9ca2a8", metallic=0.74, roughness=0.38, kind="metal")
    body_dk = m.mat("body_dk", "#6c7278", metallic=0.72, roughness=0.46, kind="metal")
    brace = m.mat("brace", "#4e545a", metallic=0.78, roughness=0.50, kind="iron")
    roof = m.mat("roof", "#b2b8be", metallic=0.82, roughness=0.30, kind="metal")

    # 1. Wheel bogies & dark gunmetal underframe chassis (grounded at z=0)
    _add_wheel_set(
        m,
        wheel_mat=wheel,
        bogie_mat=bogie,
        wheel_xs=(-0.068, 0.068),
        axle_ys=(-0.082, 0.082),
        wheel_r=0.030,
        wheel_w=0.018,
        frame_y_len=0.236,
        frame_z=0.036,
        frame_h=0.022,
        n=8,
    )
    m.box(bogie, (0.0, 0.0, 0.052), (0.146, 0.270, 0.028))
    # Front and rear couplers
    for sy in (-1.0, 1.0):
        m.box(body_dk, (0.0, sy * 0.146, 0.048), (0.042, 0.028, 0.020))

    # 2. Cool silver-grey steel boxcar body with sloped upper shoulders
    hull_xz = [
        (-0.078, 0.066),
        (0.078, 0.066),
        (0.078, 0.128),
        (0.052, 0.180),
        (-0.052, 0.180),
        (-0.078, 0.128),
    ]
    fmats = [body_dk, body_dk, body_lt, roof, body_lt, body_dk]
    _extrude_y(m, body_dk, hull_xz, -0.126, 0.126, cap_mat=body_dk, face_mats=fmats)

    # 3. Four vertical corner iron bracing posts
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            m.box(brace, (sx * 0.074, sy * 0.121, 0.104), (0.016, 0.016, 0.078))

    # 4. Raised horizontal side cargo ribs
    for sx in (-1.0, 1.0):
        m.box(body_lt, (sx * 0.080, 0.0, 0.090), (0.008, 0.222, 0.012))
        m.box(body_lt, (sx * 0.080, 0.0, 0.118), (0.008, 0.222, 0.012))

    # 5. Front and rear end access panel hatches
    for sy in (-1.0, 1.0):
        m.box(body_lt, (0.0, sy * 0.129, 0.122), (0.078, 0.010, 0.074))

    # 6. Beveled top roof hatch doors + transverse reinforcing battens
    m.bevel_box(roof, (0.0, 0.0, 0.186), (0.092, 0.226, 0.016), bevel=0.004, top_mat=roof)
    for by in (-0.078, 0.0, 0.078):
        m.box(brace, (0.0, by, 0.195), (0.096, 0.014, 0.008))

    return m


# ---------------------------------------------------------------------------
# 7. fluid-wagon
def _turned(m: ItemModel, deg: float) -> ItemModel:
    """Turn the finished model about the up axis, so a belt shows it at the icon's angle."""
    c, s = cos(deg * tau / 360.0), sin(deg * tau / 360.0)
    for verts, _ in m._groups.values():
        verts[:] = [((x * c + z * s, y, z * c - x * s), (nx * c + nz * s, ny, nz * c - nx * s), uv)
                    for (x, y, z), (nx, ny, nz), uv in verts]
    return m


# ---------------------------------------------------------------------------

def fluid_wagon() -> ItemModel:
    m = ItemModel("fluid-wagon")
    bogie = m.mat("bogie", "#3e4246", metallic=0.72, roughness=0.58, kind="iron")
    wheel = m.mat("wheel", "#6a7076", metallic=0.86, roughness=0.38, kind="metal")
    tank_lt = m.mat("tank_lt", "#bcc0c4", metallic=0.82, roughness=0.28, kind="metal")
    tank_dk = m.mat("tank_dk", "#82868c", metallic=0.78, roughness=0.40, kind="metal")
    strap = m.mat("strap", "#4e545a", metallic=0.76, roughness=0.48, kind="iron")
    coupler = m.mat("coupler", "#72787e", metallic=0.78, roughness=0.42, kind="metal")

    # 1. Wheel bogies & dark gunmetal cradle frame (grounded at z=0)
    _add_wheel_set(
        m,
        wheel_mat=wheel,
        bogie_mat=bogie,
        wheel_xs=(-0.068, 0.068),
        axle_ys=(-0.082, 0.082),
        wheel_r=0.030,
        wheel_w=0.018,
        frame_y_len=0.236,
        frame_z=0.036,
        frame_h=0.022,
        n=8,
    )
    m.box(bogie, (0.0, 0.0, 0.052), (0.140, 0.270, 0.026))
    # Front and rear couplers
    for sy in (-1.0, 1.0):
        m.box(coupler, (0.0, sy * 0.146, 0.048), (0.042, 0.028, 0.020))
    # Tank cradle saddle beam
    m.box(bogie, (0.0, 0.0, 0.072), (0.118, 0.150, 0.024))

    # 2. Large bright brushed silver-grey cylindrical tank barrel with domed ends
    tank_profile = [
        (-0.132, 0.030),
        (-0.118, 0.062),
        (-0.096, 0.078),
        (0.096, 0.078),
        (0.118, 0.062),
        (0.132, 0.030),
    ]
    _revolve_y(
        m,
        tank_lt,
        tank_profile,
        n=10,
        cx=0.0,
        cz=0.136,
        smooth=True,
        cap_start=True,
        cap_end=True,
        cap_mat=tank_dk,
    )

    # 3. Two raised steel strapping bands wrapping the tank barrel (phase-locked n=10)
    for sy in (-0.056, 0.056):
        _revolve_y(
            m,
            strap,
            [(sy - 0.009, 0.083), (sy + 0.009, 0.083)],
            n=10,
            cx=0.0,
            cz=0.136,
            smooth=True,
            cap_start=True,
            cap_end=True,
        )

    # 4. Top manway hatch collar, silver cover, and valve wheel boss
    m.cyl(tank_dk, (0.0, 0.0, 0.204), (0.0, 0.0, 0.228), 0.034, n=8, caps=True, cap_mat=tank_lt)
    m.box(strap, (0.0, 0.0, 0.233), (0.022, 0.022, 0.010))

    return m


BUILDERS = {
    "rail": rail,
    "train-stop": train_stop,
    "rail-signal": rail_signal,
    "rail-chain-signal": rail_chain_signal,
    "locomotive": lambda: _turned(locomotive(), -48.0),
    "cargo-wagon": lambda: _turned(cargo_wagon(), -48.0),
    "fluid-wagon": lambda: _turned(fluid_wagon(), -48.0),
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
            f"{name:20s} tris={st['tris']:3d} swatches={st['swatches']:2d} "
            f"mats={st['mats']} size={sx:.3f}x{sz:.3f}x{h:.3f} "
            f"y_min={st['y_min']:.4f} KB={kb:.1f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
