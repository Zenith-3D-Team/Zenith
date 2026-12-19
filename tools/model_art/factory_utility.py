"""Batch 021 — Factory Utility, Spawner & Market generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched entity models in Z-up tile coordinates
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - loader                (1x2, heavy belt-to-container chute, top arrow plate + 4 corner bolts)
  - loader-1x1            (1x1, compact sibling chute, top arrow plate + 4 corner bolts)
  - lane-splitter         (1x1, twin yellow V-hoods, 3 spoked gears, 4 cranks, slider rack, flex cable)
  - captive-biter-spawner (5x5, fleshy bio-mound, 5 pulsing pads, chitin roots, cryo tanks, bellows)
  - market                (3x3, stacked green corrugated walls, 4-tier rust roofs, steel lattice frame)
"""
from math import atan2, cos, dist, hypot, pi, radians, sin, sqrt, tau
from pathlib import Path
import json

from forge import Model, O, X, Y, Z, add, basis, cross, dot, godot, mul, rotate, sub, unit
from mechanisms import curved_pipe
from power_grid import _bellows_hose

ROOT = Path(__file__).resolve().parents[2]
SCRATCH_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-021")
SPECS_JSON = Path(r"I:\Factorio 3D\art-src\model-review\wave-b-placeholder-specs.json")


def _from_godot(gx, gy, gz):
    """Inverse of forge.godot: Godot (x, y, z) -> Forge Z-up (x, -z, y)."""
    return (gx, -gz, gy)


# Exact IEEE-754 Godot pivots copied verbatim from wave-b-placeholder-specs.json.
LANE_SPLITTER_PIVOTS_GODOT = {
    "anim_crank_split_ea": (0.014999999664723873, 0.5600000023841858, 0.07999999821186066),
    "anim_crank_split_eb": (0.36500000953674316, 0.5600000023841858, 0.07999999821186066),
    "anim_crank_split_wa": (-0.44999998807907104, 0.5600000023841858, 0.009999999776482582),
    "anim_crank_split_wb": (-0.10000000149011612, 0.5600000023841858, 0.009999999776482582),
    "anim_slide_split_rack": (0.30000001192092896, 0.30399999022483826, 0.2150000035762787),
    "anim_spin_gear": (-0.28999999165534973, 0.5040000081062317, -0.009999999776482582),
    "anim_spin_gear.001": (0.009999999776482582, 0.5040000081062317, 0.009999999776482582),
    "anim_spin_gear.002": (0.28999999165534973, 0.5040000081062317, -0.009999999776482582),
}

CAPTIVE_PIVOTS_GODOT = {
    "anim_bellows_captive": (1.850000023841858, 1.600000023841858, -1.7999999523162842),
    "anim_pads_captive": (0.0, 0.0, 0.0),
}


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math)
# ---------------------------------------------------------------------------

def _lerp(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def _quad_curve(a, b, c, steps=8):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append(tuple(u * u * a[k] + 2.0 * u * t * b[k] + t * t * c[k] for k in range(3)))
    return out


def _cubic_curve(p0, p1, p2, p3, steps=12):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append(tuple(
            u**3 * p0[k] + 3.0 * u**2 * t * p1[k] + 3.0 * u * t**2 * p2[k] + t**3 * p3[k]
            for k in range(3)
        ))
    return out


def _tapered_tube(part, mat, pts, radii, segs=8, cap_start=True, cap_end=True,
                  normals_smooth=True, clamp_z0=False):
    """Smooth parallel-transport tapered organic tube along polyline `pts`."""
    tangents = []
    for i in range(len(pts)):
        if i == 0:
            t = sub(pts[1], pts[0])
        elif i == len(pts) - 1:
            t = sub(pts[-1], pts[-2])
        else:
            t = sub(pts[i + 1], pts[i - 1])
        tangents.append(unit(t))
    u, v = basis(tangents[0])
    rings = []
    prev_t = tangents[0]
    for i, (pt, t, rad) in enumerate(zip(pts, tangents, radii)):
        if i > 0:
            ax_v = cross(prev_t, t)
            al = sqrt(dot(ax_v, ax_v))
            if al > 1e-6:
                ang = atan2(al, max(-1.0, min(1.0, dot(prev_t, t))))
                ax = mul(ax_v, 1.0 / al)
                ca, sa = cos(ang), sin(ang)
                def rot_vec(vec):
                    return add(
                        add(mul(vec, ca), mul(cross(ax, vec), sa)),
                        mul(ax, dot(ax, vec) * (1.0 - ca)),
                    )
                u = unit(rot_vec(u))
                v = unit(cross(t, u))
            prev_t = t
        ring = []
        norms = []
        for s in range(segs):
            a = tau * s / segs
            d = add(mul(u, cos(a)), mul(v, sin(a)))
            p = add(pt, mul(d, rad))
            if clamp_z0 and p[2] < 0.0:
                p = (p[0], p[1], 0.0)
            ring.append(p)
            norms.append(d)
        rings.append((ring, norms))
    for i in range(len(rings) - 1):
        r0, n0 = rings[i]
        r1, n1 = rings[i + 1]
        v0 = i / max(1, len(rings) - 1)
        v1 = (i + 1) / max(1, len(rings) - 1)
        for s in range(segs):
            sn = (s + 1) % segs
            ns = [n0[s], n0[sn], n1[sn], n1[s]] if normals_smooth else None
            part.face(
                mat,
                [r0[s], r0[sn], r1[sn], r1[s]],
                [(s / segs, v0), ((s + 1) / segs, v0), ((s + 1) / segs, v1), (s / segs, v1)],
                ns,
            )
    if cap_start:
        part.face(mat, rings[0][0][::-1])
    if cap_end:
        part.face(mat, rings[-1][0])


def _ovoid_dome(part, mat, center, rx, ry, h, segs=12, rings=4, rot_z=0.0, tilt=(0.0, 0.0)):
    """Tilted ellipsoidal cap for organic egg-pore pads."""
    cx, cy, cz = center
    tx, ty = tilt
    def xform(lx, ly, lz):
        p = rotate((lx, ly, lz), (tx, ty, rot_z))
        return (cx + p[0], cy + p[1], cz + p[2])
    def nform(lx, ly, lz):
        return unit(rotate((lx / max(rx, 1e-4), ly / max(ry, 1e-4), lz / max(h, 1e-4)), (tx, ty, rot_z)))
    lat_pts = []
    lat_n = []
    for k in range(rings + 1):
        phi = (pi * 0.5) * k / rings
        cp, sp = cos(phi), sin(phi)
        row_p, row_n = [], []
        for s in range(segs):
            th = tau * s / segs
            lx, ly, lz = rx * cp * cos(th), ry * cp * sin(th), h * sp
            row_p.append(xform(lx, ly, lz))
            row_n.append(nform(lx, ly, lz))
        lat_pts.append(row_p)
        lat_n.append(row_n)
    for k in range(rings - 1):
        v0, v1 = k / rings, (k + 1) / rings
        for s in range(segs):
            sn = (s + 1) % segs
            u0, u1 = s / segs, (s + 1) / segs
            part.face(
                mat,
                [lat_pts[k][s], lat_pts[k][sn], lat_pts[k + 1][sn], lat_pts[k + 1][s]],
                [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                [lat_n[k][s], lat_n[k][sn], lat_n[k + 1][sn], lat_n[k + 1][s]],
            )
    top = xform(0.0, 0.0, h)
    top_n = nform(0.0, 0.0, h)
    for s in range(segs):
        sn = (s + 1) % segs
        part.face(
            mat,
            [lat_pts[rings - 1][s], lat_pts[rings - 1][sn], top],
            [(s / segs, 0.8), ((s + 1) / segs, 0.8), (0.5, 1.0)],
            [lat_n[rings - 1][s], lat_n[rings - 1][sn], top_n],
        )


def _cross_bolt(part, center, arm=0.055, thick=0.022, height=0.012, mat="black", washer_mat="iron"):
    """Raised dark cross-head bolt matching loader-structure.png corner fasteners."""
    cx, cy, cz = center
    part.cyl(washer_mat, (cx, cy, cz - 0.002), (cx, cy, cz + height * 0.45), arm * 0.82, 8)
    part.box(mat, (cx, cy, cz + height * 0.65), (arm * 1.9, thick, height))
    part.box(mat, (cx, cy, cz + height * 0.65), (thick, arm * 1.9, height))


def _slotted_bolt(part, center, r=0.042, h=0.028, mat="rustic_steel", slot_mat="black", rot_z=0.3):
    """Chunky slotted screw head seen on Factorio splitter crank pivots."""
    cx, cy, cz = center
    part.cyl(mat, (cx, cy, cz), (cx, cy, cz + h), r, 10)
    # Recessed screw slot across top face (represented as dark bar + raised split cheeks).
    part.box(slot_mat, (cx, cy, cz + h + 0.002), (r * 1.85, r * 0.30, 0.008), rot=(0, 0, rot_z))


def _spoked_gear(part, center, r_root, r_tip, n_teeth, width, bore_r,
                 rim_mat="rustic_steel", face_mat="iron", rust_mat="rustic_sienna", phase=0.0):
    """Low-poly Factorio splitter spur gear with flat-top teeth & radial rust ribs."""
    cx, cy, cz = center
    z0, z1 = cz - width * 0.5, cz + width * 0.5
    # Build tooth profile ring: (root_start, tip_start, tip_end, root_end) per tooth.
    step = tau / n_teeth
    r_inner = max(bore_r + 0.018, r_root * 0.78)
    for i in range(n_teeth):
        a0 = phase + i * step
        a_r0 = a0 + step * 0.08
        a_t0 = a0 + step * 0.22
        a_t1 = a0 + step * 0.52
        a_r1 = a0 + step * 0.66
        a_next = a0 + step * 1.08
        pts = [
            (r_root * cos(a_r0), r_root * sin(a_r0)),
            (r_tip * cos(a_t0), r_tip * sin(a_t0)),
            (r_tip * cos(a_t1), r_tip * sin(a_t1)),
            (r_root * cos(a_r1), r_root * sin(a_r1)),
            (r_root * cos(a_next), r_root * sin(a_next)),
        ]
        # Tooth outer perimeter wall (4 quads).
        for k in range(4):
            p0, p1 = pts[k], pts[k + 1]
            m_side = rim_mat if k == 1 else face_mat
            part.face(m_side, [
                (cx + p0[0], cy + p0[1], z0),
                (cx + p1[0], cy + p1[1], z0),
                (cx + p1[0], cy + p1[1], z1),
                (cx + p0[0], cy + p0[1], z1),
            ])
        # Tooth cap top & bottom.
        part.face(rim_mat, [
            (cx + pts[0][0], cy + pts[0][1], z1),
            (cx + pts[1][0], cy + pts[1][1], z1),
            (cx + pts[2][0], cy + pts[2][1], z1),
            (cx + pts[3][0], cy + pts[3][1], z1),
        ])
        part.face(face_mat, [
            (cx + pts[3][0], cy + pts[3][1], z0),
            (cx + pts[2][0], cy + pts[2][1], z0),
            (cx + pts[1][0], cy + pts[1][1], z0),
            (cx + pts[0][0], cy + pts[0][1], z0),
        ])
        # Alternating radial recessed slotted web / spoke ring (classic splitter look).
        am = a0 + step * 0.5
        if i % 2 == 0:
            p_in = (cx + bore_r * cos(am), cy + bore_r * sin(am), cz)
            p_out = (cx + r_inner * cos(am), cy + r_inner * sin(am), cz)
            part.beam(rust_mat, p_in, p_out, r_root * 0.24, width * 0.72, up=Z)
    # Outer rim collar + dark recessed floor disc + raised steel hub.
    part.ring(rim_mat, (cx, cy, z0), (cx, cy, z1), r_root * 1.01, r_inner, n_teeth)
    part.cyl("black", (cx, cy, z0 + width * 0.14), (cx, cy, z1 - width * 0.22), r_inner * 1.01, 10)
    part.cyl(face_mat, (cx, cy, z0 - 0.004), (cx, cy, z1 + 0.012), bore_r * 1.08, 8)


def _oval_crank(part, pivot, length_x, width=0.072, z_bot=0.534, z_top=0.588,
                arm_mat="cap_steel", rim_mat="charcoal", bolt_mat="rustic_steel"):
    """Rounded stadium oval crank arm matching Factorio 2.1 splitter cranks."""
    px, py, _ = pivot
    sign = 1.0 if length_x >= 0 else -1.0
    end_x = px + length_x
    r = width * 0.5
    # Stadium outline around pivot -> end_x in XY plane.
    pts = []
    segs = 4
    for k in range(segs + 1):
        a = pi * 0.5 + pi * k / segs
        pts.append((px + sign * r * cos(a), py + r * sin(a), z_bot))
    for k in range(segs + 1):
        a = -pi * 0.5 + pi * k / segs
        pts.append((end_x + sign * r * cos(a), py + r * sin(a), z_bot))
    part.prism(rim_mat, pts, (0.0, 0.0, (z_top - z_bot) * 0.65))
    # Slightly inset brushed steel top face cap.
    r_in = r * 0.80
    pts_in = []
    for k in range(segs + 1):
        a = pi * 0.5 + pi * k / segs
        pts_in.append((px + sign * r_in * cos(a), py + r_in * sin(a), z_top - 0.020))
    for k in range(segs + 1):
        a = -pi * 0.5 + pi * k / segs
        pts_in.append((end_x + sign * r_in * cos(a), py + r_in * sin(a), z_top - 0.020))
    part.prism(arm_mat, pts_in, (0.0, 0.0, 0.020))
    _slotted_bolt(part, (px, py, z_top), r=r * 0.72, h=0.022, mat=bolt_mat, slot_mat="black", rot_z=0.35 * sign)


# ---------------------------------------------------------------------------
# 1 & 2. Loader (1x2) and Loader-1x1 (1x1)
# ---------------------------------------------------------------------------

def _build_loader_common(name, length_y, roller_count):
    m = Model(name, seconds=2.0)
    b = m.body
    hw = 0.45   # total width = 0.90 (matches placeholder!)
    hl = length_y * 0.5

    # Grounded steel base skids & side chassis rails (low profile, max height 0.335).
    for sx in (-1, 1):
        # Bottom runner skid resting flush on z=0.0.
        b.box("iron", (sx * (hw - 0.045), 0.0, 0.032), (0.09, length_y, 0.064))
        # Main vertical side cheek frame.
        b.box("charcoal", (sx * (hw - 0.035), 0.0, 0.165), (0.07, length_y - 0.02, 0.21))
        # Weathered yellow industrial trim strip along outer flank.
        b.box("rustic_yellow", (sx * (hw - 0.008), -0.02, 0.168), (0.018, length_y - 0.16, 0.075))
        # Side mounting bolt bosses (2 for 1x1, 3 for 1x2).
        n_boss = 3 if length_y > 1.5 else 2
        for k in range(n_boss):
            yy = -hl + 0.22 + (length_y - 0.44) * k / max(1, n_boss - 1)
            b.box("rustic_steel", (sx * (hw - 0.020), yy, 0.090), (0.042, 0.08, 0.055))
            b.cyl("black", (sx * (hw - 0.002), yy, 0.090), (sx * (hw + 0.004), yy, 0.090), 0.016, 6)

    # Recessed dark rubber conveyor track bed & steel guide rollers visible from south mouth.
    b.box("rubber", (0.0, -0.04, 0.065), (hw * 2 - 0.14, length_y - 0.10, 0.065))
    b.box("iron", (0.0, -0.04, 0.020), (hw * 2 - 0.16, length_y - 0.16, 0.040))
    for k in range(roller_count):
        ry = -hl + 0.14 + (length_y - 0.34) * k / max(1, roller_count - 1)
        b.cyl("rustic_steel", (-hw + 0.08, ry, 0.095), (hw - 0.08, ry, 0.095), 0.032, 8)
    # South intake threshold lip & wear guard bumper.
    b.box("iron", (0.0, -hl + 0.035, 0.060), (hw * 2 - 0.06, 0.07, 0.12))
    b.box("rustic_sienna", (0.0, -hl + 0.03, 0.020), (hw * 2 - 0.10, 0.06, 0.04))

    # North rear hooded chute mouth collar sealing against container/machine.
    chute_d = 0.24 if length_y > 1.5 else 0.18
    b.box("iron", (0.0, hl - chute_d * 0.5, 0.172), (hw * 2 - 0.02, chute_d, 0.285), bevel=0.018)
    # Dark recessed north throat opening.
    b.box("black", (0.0, hl - 0.016, 0.155), (hw * 2 - 0.18, 0.032, 0.21))
    b.box("rustic_steel", (0.0, hl - chute_d + 0.01, 0.265), (hw * 2 - 0.08, 0.03, 0.04))

    # Top recessed black-framed brushed-steel direction plaque matching loader-structure.png!
    pl_w = hw * 2 - 0.08
    pl_l = length_y - 0.10
    pl_z0 = 0.268
    pl_z1 = 0.312
    # Crisp dark perimeter frame (black border in loader-structure.png).
    b.box("black", (0.0, 0.0, (pl_z0 + pl_z1) * 0.5), (pl_w, pl_l, pl_z1 - pl_z0), bevel=0.008)
    # Brushed steel inset top plate sitting strictly above black base (zero z-fighting).
    b.box("rustic_enamel", (0.0, 0.0, pl_z1 + 0.006), (pl_w - 0.075, pl_l - 0.075, 0.012), bevel=0.003)
    face_z = pl_z1 + 0.012

    # Bold dark northward arrow matching loader-structure.png proportions.
    shaft_y0 = -hl + (0.28 if length_y > 1.5 else 0.18)
    shaft_y1 = hl - (0.36 if length_y > 1.5 else 0.24)
    shaft_w = 0.095 if length_y > 1.5 else 0.085
    b.box("black", (0.0, (shaft_y0 + shaft_y1) * 0.5, face_z + 0.0055),
          (shaft_w, shaft_y1 - shaft_y0, 0.011))
    # Pointed arrowhead (clean angled triangular prism pointing +Y north).
    tip_y = hl - (0.16 if length_y > 1.5 else 0.12)
    head_base_y = tip_y - (0.36 if length_y > 1.5 else 0.22)
    head_hw = 0.25 if length_y > 1.5 else 0.21
    b.prism("black", [
        (-head_hw, head_base_y, face_z),
        (-head_hw + 0.068, head_base_y - 0.025, face_z),
        (0.0, tip_y - 0.135, face_z),
        (head_hw - 0.068, head_base_y - 0.025, face_z),
        (head_hw, head_base_y, face_z),
        (0.0, tip_y, face_z),
    ], (0.0, 0.0, 0.011))

    # 4 corner cross-head bolts matching loader-structure.png!
    bx_off = (pl_w - 0.075) * 0.5 - 0.085
    by_off = (pl_l - 0.075) * 0.5 - 0.085
    for sx in (-1, 1):
        for sy in (-1, 1):
            _cross_bolt(b, (sx * bx_off, sy * by_off, face_z), arm=0.044, thick=0.020, height=0.010)
    return m


def build_loader(profile="zenith"):
    """1x2 industrial belt-to-container loader chute with bolted steel arrow plate."""
    return _build_loader_common("loader", 2.0, 5)


def build_loader_1x1(profile="zenith"):
    """1x1 compact industrial loader chute with bolted steel arrow plate."""
    return _build_loader_common("loader-1x1", 1.0, 3)


# ---------------------------------------------------------------------------
# 3. Lane Splitter (1x1, 8 exact anim_* nodes + body)
# ---------------------------------------------------------------------------

def build_lane_splitter(profile="zenith"):
    """Factorio 2.1 lane-splitter: twin yellow V-hoods, 3 spoked gears, 4 cranks, slider & flex cable."""
    m = Model("lane-splitter", seconds=2.0)
    b = m.body

    # Grounded dark cast-iron side walls & belt pass-through frame (x in [-0.49, 0.49], y in [-0.49, 0.49]).
    for sx in (-1, 1):
        # Corner foot legs touching z=0.0 cleanly (leaving open side gap so items read inside).
        for sy in (-1, 1):
            b.box("iron", (sx * 0.455, sy * 0.440, 0.145), (0.072, 0.105, 0.290), bevel=0.008)
            b.box("rustic_sienna", (sx * 0.455, sy * 0.440, 0.024), (0.076, 0.112, 0.048))
        # Upper side rail plate spanning front-to-back.
        b.box("iron", (sx * 0.458, 0.0, 0.365), (0.064, 0.96, 0.190), bevel=0.008)
        b.box("charcoal", (sx * 0.474, -0.02, 0.365), (0.022, 0.72, 0.120))

    # Central horizontal steel gear-well bridge deck (just beneath gears at z=0.480).
    b.box("charcoal", (0.0, 0.04, 0.445), (0.94, 0.56, 0.066), bevel=0.008)
    b.box("black", (0.0, 0.02, 0.472), (0.86, 0.40, 0.024))
    # Lower south cross-beam brace & dark center divider fin.
    b.box("iron", (0.0, -0.34, 0.240), (0.90, 0.14, 0.075))
    b.box("rustic_sienna", (0.0, 0.0, 0.220), (0.056, 0.78, 0.380))
    # Front (south) sloped cast-iron skirt trim lip matching splitter-north.png.
    b.prism("iron", [
        (-0.46, -0.48, 0.18),
        (-0.22, -0.48, 0.18),
        (0.0, -0.39, 0.18),
        (0.22, -0.48, 0.18),
        (0.46, -0.48, 0.18),
        (0.46, -0.26, 0.18),
        (-0.46, -0.26, 0.18),
    ], (0.0, 0.0, 0.055))

    # Iconic twin weathered-yellow V-angled hood shields along the north edge (+Y)!
    # Matches local-reference.png / ref-south.png: compact shallow chevron shields framing the gears.
    for x0, x1 in ((-0.465, -0.022), (0.022, 0.465)):
        xm = (x0 + x1) * 0.5
        # Shallow chevron shield wall along north edge (z=0.44..0.58).
        b.prism("rustic_yellow", [
            (x0, 0.27, 0.44),
            (xm, 0.38, 0.44),
            (x1, 0.27, 0.44),
            (x1, 0.38, 0.44),
            (xm, 0.48, 0.44),
            (x0, 0.38, 0.44),
        ], (0.0, 0.0, 0.145))
        # Lighter weathered yellow top bevel rim flange.
        b.prism("rustic_yellow", [
            (x0 - 0.008, 0.255, 0.578),
            (xm, 0.365, 0.578),
            (x1 + 0.008, 0.255, 0.578),
            (x1 + 0.008, 0.39, 0.578),
            (xm, 0.492, 0.578),
            (x0 - 0.008, 0.39, 0.578),
        ], (0.0, 0.0, 0.028))
        # Outer pair of hex bolts on each hood shield.
        for bx in (x0 + 0.052, x1 - 0.052):
            b.cyl("rustic_steel", (bx, 0.325, 0.606), (bx, 0.325, 0.630), 0.022, 6)

    # Front twin horizontal guide rods (rail for anim_slide_split_rack).
    rack_y, rack_z = -0.215, 0.304
    for dz in (-0.026, 0.026):
        b.cyl("rustic_steel", (-0.455, rack_y, rack_z + dz), (0.455, rack_y, rack_z + dz), 0.015, 8)
    # Left & right rod end anchor blocks bolted onto frame cheeks.
    for sx in (-1, 1):
        b.box("iron", (sx * 0.445, rack_y, rack_z), (0.068, 0.085, 0.125), bevel=0.008)
        b.cyl("rustic_steel", (sx * 0.445, rack_y, rack_z + 0.060), (sx * 0.445, rack_y, rack_z + 0.074), 0.014, 6)

    # Iconic right-side coiled armored flex cable looping clearly along lower south face!
    cable_pts = [
        (0.440, -0.215, 0.304),
        (0.470, -0.235, 0.292),
        (0.470, -0.345, 0.245),
        (0.425, -0.445, 0.215),
        (0.300, -0.468, 0.210),
        (0.155, -0.405, 0.242),
        (0.055, -0.300, 0.278),
        (0.010, -0.235, 0.285),
    ]
    _bellows_hose(b, "hose_brown", cable_pts, 0.024, segs=6, amp=0.22)
    b.cyl("rustic_brass", (0.432, -0.215, 0.304), (0.462, -0.215, 0.304), 0.032, 8)

    # Subtle side rust/rivet detailing along lower housing.
    for sx in (-1, 1):
        for sy in (-0.36, 0.36):
            b.cyl("rustic_steel", (sx * 0.478, sy, 0.215), (sx * 0.492, sy, 0.215), 0.012, 6)

    # --- 8 EXACT anim_* nodes (NO baked clip, pivots match wave-b-placeholder-specs.json) ---
    # 3 spoked toothed spur gears (meshed closely in the dark gear well at z=0.504).
    for gname, r_root, r_tip, n_t, ph in (
        ("anim_spin_gear", 0.126, 0.148, 12, 0.10),
        ("anim_spin_gear.001", 0.136, 0.158, 14, 0.00),
        ("anim_spin_gear.002", 0.114, 0.135, 12, 0.14),
    ):
        piv = _from_godot(*LANE_SPLITTER_PIVOTS_GODOT[gname])
        gp = m.part(gname, pivot=piv, axis=Z, motion=None)
        _spoked_gear(gp, piv, r_root, r_tip, n_t, 0.056, 0.042,
                     rim_mat="rustic_steel", face_mat="gunmetal", rust_mat="rustic_sienna", phase=ph)

    # 4 oval bolted crank arms (wa/ea extend +X, wb/eb extend -X from exact pivots).
    for cname, lx, z_off in (
        ("anim_crank_split_wa", 0.165, 0.0),
        ("anim_crank_split_wb", -0.165, 0.008),
        ("anim_crank_split_ea", 0.165, 0.0),
        ("anim_crank_split_eb", -0.165, 0.008),
    ):
        piv = _from_godot(*LANE_SPLITTER_PIVOTS_GODOT[cname])
        cp = m.part(cname, pivot=piv, axis=(0, 1, 0), motion=None)
        _oval_crank(cp, piv, lx, width=0.068, z_bot=0.538 + z_off, z_top=0.580 + z_off)

    # Sliding shuttle rack housing straddling front twin guide rods.
    rpiv = _from_godot(*LANE_SPLITTER_PIVOTS_GODOT["anim_slide_split_rack"])
    rp = m.part("anim_slide_split_rack", pivot=rpiv, axis=X, motion=None)
    rx, ry, rz = rpiv
    rp.box("gunmetal", (rx, ry, rz), (0.195, 0.066, 0.106), bevel=0.008)
    rp.box("rustic_sienna", (rx + 0.045, ry - 0.024, rz + 0.008), (0.088, 0.026, 0.072))
    # Dark sight slots across front face matching splitter-north.png slider block.
    for ox in (-0.048, 0.012):
        rp.box("black", (rx + ox, ry - 0.032, rz), (0.034, 0.014, 0.030))
    rp.cyl("rustic_steel", (rx + 0.095, ry, rz), (rx + 0.118, ry, rz), 0.038, 8)
    rp.cyl("rustic_brass", (rx - 0.102, ry, rz), (rx - 0.088, ry, rz), 0.032, 8)

    return m


# ---------------------------------------------------------------------------
# 4. Captive Biter Spawner (5x5, anim_bellows_captive + anim_pads_captive + body)
# ---------------------------------------------------------------------------

def _mound_height(x, y, pores):
    """Deterministic organic dome height with sculpted crater dimples under egg pads."""
    # Slightly elongated front-back / lumpy organic profile.
    ex = x / 2.28
    ey = (y + 0.04) / 2.20
    ang = atan2(ey, ex)
    lobe = 1.0 + 0.075 * cos(ang * 3.0 + 0.5) + 0.055 * sin(ang * 5.0 - 0.8) + 0.03 * cos(ang * 7.0)
    r = hypot(ex, ey) / lobe
    if r >= 1.0:
        return 0.0
    base = 1.62 * (1.0 - r * r) ** 0.72
    # Organic ripples & veins.
    ripple = (0.065 * sin(x * 2.1 + y * 1.4) + 0.045 * cos(x * 3.3 - y * 2.6)) * (1.0 - r * r)
    h = base + ripple
    # Sculpt soft raised rims + recessed dimple craters beneath each pulsing pad.
    for px, py, prx, pry, _ in pores:
        d = hypot((x - px) / prx, (y - py) / pry)
        if d < 1.55:
            # Raised fleshy rim at d~1.12, recessed bowl inside d<0.95.
            rim = 0.11 * max(0.0, 1.0 - abs(d - 1.12) / 0.42) ** 1.5
            cup = -0.22 * max(0.0, 1.0 - (d / 0.96) ** 2)
            h += rim + cup
    return max(0.0, h)


def build_captive_biter_spawner(profile="zenith"):
    """Factorio 2.1 captive-biter-spawner: fleshy bio-mound, 5 pads, chitin roots, cryo tanks & bellows."""
    m = Model("captive-biter-spawner", seconds=2.0)
    b = m.body

    # 5 prominent egg-pore pads (x, y, rx, ry, rot_z) matching local-reference.png.
    pores = [
        (-0.08, 0.36, 0.48, 0.42, 0.15),   # top center-north
        (0.06, -0.66, 0.50, 0.43, -0.10),  # front center
        (-1.02, -0.02, 0.46, 0.42, 0.40),  # mid-left
        (1.06, -0.50, 0.44, 0.40, -0.35),  # front-right
        (1.12, 0.48, 0.40, 0.36, 0.25),    # back-right
    ]

    # 1. Sculpted organic dome mesh (radial grid with smooth OUTWARD vertex normals & CCW winding).
    n_ang, n_rad = 40, 12
    def pt_at(ia, ir):
        ang = tau * ia / n_ang
        t = ir / n_rad
        lobe = 1.0 + 0.075 * cos(ang * 3.0 + 0.5) + 0.055 * sin(ang * 5.0 - 0.8) + 0.03 * cos(ang * 7.0)
        rx = 2.28 * lobe * t
        ry = 2.20 * lobe * t - 0.04
        x = rx * cos(ang)
        y = ry * sin(ang)
        z = 0.0 if ir == n_rad else _mound_height(x, y, pores)
        return (x, y, z)

    grid = [[pt_at(ia, ir) for ir in range(n_rad + 1)] for ia in range(n_ang)]
    norms = [[(0.0, 0.0, 1.0) for _ in range(n_rad + 1)] for _ in range(n_ang)]
    eps = 0.06
    for ia in range(n_ang):
        for ir in range(n_rad + 1):
            x, y, z = grid[ia][ir]
            if ir == 0:
                norms[ia][ir] = (0.0, 0.0, 1.0)
            else:
                hx = _mound_height(x + eps, y, pores) - _mound_height(x - eps, y, pores)
                hy = _mound_height(x, y + eps, pores) - _mound_height(x, y - eps, pores)
                nx, ny, nz = -hx / (2 * eps), -hy / (2 * eps), 1.0
                norms[ia][ir] = unit((nx, ny, nz))

    def dome_mat(p):
        x, y, z = p
        # Tight bruised violet tissue rings right around bellows & turret sockets.
        if hypot(x - 1.18, y - 1.16) < 0.56:
            return "rustic_flesh_dark"
        if hypot(x + 0.68, y - 1.04) < 0.38:
            return "rustic_flesh_dark"
        # Clean organic base skirt transition without jagged mid-slope checkerboards.
        if z < 0.30:
            return "brown" if sin(atan2(y, x) * 6.0) > 0.20 else "scale"
        if z < 0.60:
            return "rustic_terracotta"
        return "rustic_flesh"

    for ia in range(n_ang):
        ian = (ia + 1) % n_ang
        u0, u1 = ia / n_ang, (ia + 1) / n_ang
        for ir in range(n_rad):
            v0, v1 = ir / n_rad, (ir + 1) / n_rad
            p00, p10 = grid[ia][ir], grid[ian][ir]
            p11, p01 = grid[ian][ir + 1], grid[ia][ir + 1]
            mid = tuple((p00[k] + p10[k] + p11[k] + p01[k]) * 0.25 for k in range(3))
            mat = dome_mat(mid)
            if ir == 0:
                # (+r) x (+theta) = +Z outward!
                b.face(mat, [p00, p01, p11], [(u0, v0), (u0, v1), (u1, v1)],
                       [norms[ia][ir], norms[ia][ir + 1], norms[ian][ir + 1]])
            else:
                # (+r) x (+theta) = +Z outward!
                b.face(mat, [p00, p01, p11, p10],
                       [(u0, v0), (u0, v1), (u1, v1), (u1, v0)],
                       [norms[ia][ir], norms[ia][ir + 1], norms[ian][ir + 1], norms[ian][ir]])

    # Ground base closure disk at z=0.0 so nothing is hollow underneath.
    b.cyl("scale", (0.0, -0.04, 0.0), (0.0, -0.04, 0.06), 1.95, 16)

    # 2. Radiating chitinous root-tentacles & fleshy sinews anchored flush to z=0.0.
    # Strictly inside r <= 2.85 (footprint <= 5.70 < 6.00 with overhang=1.0).
    root_angles_deg = [-164, -138, -112, -88, -60, -32, -4, 24, 58, 96, 128, 158]
    for i, adeg in enumerate(root_angles_deg):
        ra = radians(adeg)
        ca, sa = cos(ra), sin(ra)
        r_out = 2.66 if i % 3 == 0 else (2.52 if i % 2 == 0 else 2.38)
        thick = 0.24 if i % 3 == 0 else 0.17
        curve_sway = 0.14 if i % 2 == 0 else -0.11
        p0 = (1.58 * ca, 1.54 * sa, 0.56)
        p1 = (2.06 * ca - curve_sway * sa, 2.02 * sa + curve_sway * ca, 0.34)
        p2 = (2.38 * ca + curve_sway * 0.5 * sa, 2.34 * sa - curve_sway * 0.5 * ca, 0.12)
        p3 = (r_out * ca, r_out * sa, 0.025)
        pts = _cubic_curve(p0, p1, p2, p3, steps=6)
        radii = [thick * (1.0 - 0.72 * (k / 6.0) ** 1.15) for k in range(7)]
        _tapered_tube(b, "brown" if i % 2 == 0 else "scale", pts, radii, segs=6,
                      cap_start=False, cap_end=True, clamp_z0=True)

    # Extra smaller curled organic tendril ridges hugging lower flanks & tank mounts.
    for i in range(10):
        ra = radians(-170 + i * 35.0)
        ca, sa = cos(ra), sin(ra)
        pts = _quad_curve(
            (1.62 * ca, 1.58 * sa, 0.88),
            (2.05 * ca + 0.18 * sa, 2.00 * sa - 0.18 * ca, 0.58),
            (2.26 * ca - 0.10 * sa, 2.22 * sa + 0.10 * ca, 0.08),
            steps=5,
        )
        _tapered_tube(b, "rustic_terracotta" if i % 2 == 0 else "brown", pts,
                      [0.095, 0.082, 0.072, 0.056, 0.044, 0.030], segs=5, clamp_z0=True)

    # 3. Left-front / center / right-front radial cylindrical cryo/nutrient tanks!
    # Matches local-reference.png: three tilted pale-teal/cap_steel vessels clamped along south skirt.
    # (a) Far SW compact drum with brass ribs.
    t1_a, t1_b = (-1.78, -1.62, 0.28), (-1.28, -1.04, 0.78)
    b.cyl("cap_steel", t1_a, t1_b, 0.24, 10)
    b.cyl("verdigris", _lerp(t1_a, t1_b, 0.22), _lerp(t1_a, t1_b, 0.62), 0.255, 10)
    b.cyl("rustic_brass", _lerp(t1_a, t1_b, 0.26), _lerp(t1_a, t1_b, 0.56), 0.262, 8)
    b.cyl("iron", _lerp(t1_a, t1_b, 0.0), _lerp(t1_a, t1_b, 0.12), 0.265, 10)
    b.cyl("iron", _lerp(t1_a, t1_b, 0.88), _lerp(t1_a, t1_b, 1.0), 0.260, 10)

    # (b) Prominent front-left cryo sight-tube tank (dark glass window + glowing cyan core strip!).
    t2_a, t2_b = (-0.98, -2.30, 0.32), (-0.64, -1.32, 0.88)
    b.cyl("cap_steel", t2_a, _lerp(t2_a, t2_b, 0.24), 0.30, 12)
    b.cyl("glass", _lerp(t2_a, t2_b, 0.24), _lerp(t2_a, t2_b, 0.76), 0.265, 12)
    # Visible glowing cyan cryo level strip running along the upper face of the sight tube.
    b.beam("cyan",
           add(_lerp(t2_a, t2_b, 0.29), (-0.02, -0.02, 0.245)),
           add(_lerp(t2_a, t2_b, 0.71), (-0.02, -0.02, 0.245)),
           0.078, 0.045, up=Z)
    b.cyl("cap_steel", _lerp(t2_a, t2_b, 0.76), t2_b, 0.30, 12)
    # Clamp rings & amber/brass locking latch.
    for tt in (0.18, 0.78):
        b.ring("iron", _lerp(t2_a, t2_b, tt - 0.03), _lerp(t2_a, t2_b, tt + 0.03), 0.325, 0.26, 12)
    b.box("rustic_brass", (-0.70, -1.62, 0.90), (0.28, 0.09, 0.07), rot=(0.45, 0.0, -0.32))
    # Armored side support rails across glass viewport.
    for ox in (-0.25, 0.25):
        b.cyl("iron", add(t2_a, (ox, 0, 0.04)), add(t2_b, (ox, 0, 0.04)), 0.028, 6)
    b.cyl("verdigris", _lerp(t2_a, t2_b, -0.06), t2_a, 0.22, 10, r2=0.29)

    # (c) Front-center-right slim injector cylinder entering flesh mound.
    t3_a, t3_b = (-0.18, -2.38, 0.26), (-0.06, -1.36, 0.92)
    b.cyl("verdigris", t3_a, _lerp(t3_a, t3_b, 0.68), 0.22, 10)
    b.cyl("cap_steel", _lerp(t3_a, t3_b, 0.68), t3_b, 0.19, 10, r2=0.14)
    b.ring("iron", _lerp(t3_a, t3_b, 0.06), _lerp(t3_a, t3_b, 0.14), 0.245, 0.20, 10)
    b.ring("rustic_brass", _lerp(t3_a, t3_b, 0.66), _lerp(t3_a, t3_b, 0.72), 0.240, 0.19, 10)
    b.cyl("rustic_flesh_dark", _lerp(t3_a, t3_b, 0.92), add(t3_b, (0, 0.10, -0.02)), 0.22, 8)
    # Side vertical brass feed rod & amber pressure indicator dot.
    b.box("lamp", (-0.15, -2.14, 0.56), (0.06, 0.06, 0.10))

    # Armored dark charcoal hoses snaking from all 3 tanks into purple flesh sockets.
    hose_paths = [
        [(-1.32, -1.10, 0.76), (-1.48, -0.82, 1.06), (-1.32, -0.58, 1.12)],
        [(-0.68, -1.42, 0.84), (-0.82, -1.12, 1.12), (-0.72, -0.82, 1.18)],
        [(0.02, -1.58, 0.76), (0.34, -1.48, 0.88), (0.58, -1.16, 1.04)],
        [(1.52, -0.82, 0.78), (1.88, -0.96, 0.68), (2.06, -1.04, 0.42)],
        [(1.68, -0.26, 0.88), (2.08, -0.34, 0.62), (2.22, -0.52, 0.30)],
    ]
    for hp in hose_paths:
        curved_pipe(b, "charcoal", hp, 0.052, n=6, bend_r=0.14, flange_mat="iron", flanges=False)
        end_p = hp[-1]
        b.cyl("rustic_flesh_dark", add(end_p, (0, 0, -0.06)), add(end_p, (0, 0, 0.05)), 0.10, 8)

    # 4. Upper-left dorsal cylindrical sensor turret + left junction box + hose.
    tx, ty, tz = -0.68, 1.04, 1.24
    b.cyl("rustic_flesh_dark", (tx, ty, tz - 0.10), (tx, ty, tz + 0.08), 0.34, 10)
    b.cyl("cap_steel", (tx, ty, tz + 0.04), (tx, ty, tz + 0.68), 0.28, 12)
    b.cyl("verdigris", (tx, ty, tz + 0.68), (tx, ty, tz + 0.82), 0.26, 12, r2=0.16)
    b.ring("rustic_brass", (tx, ty, tz + 0.56), (tx, ty, tz + 0.64), 0.30, 0.24, 12)
    # Dark front lens port + subtle cyan optical glint.
    b.cyl("charcoal", (tx, ty - 0.24, tz + 0.42), (tx, ty - 0.31, tz + 0.42), 0.11, 10)
    b.cyl("cyan", (tx, ty - 0.29, tz + 0.42), (tx, ty - 0.32, tz + 0.42), 0.062, 8)
    # Small downward articulated sampling probe on turret right flank.
    b.beam("iron", (tx + 0.28, ty - 0.06, tz + 0.42), (tx + 0.42, ty - 0.24, tz + 0.16), 0.055, 0.055)
    b.beam("rustic_steel", (tx + 0.42, ty - 0.24, tz + 0.16), (tx + 0.36, ty - 0.30, tz - 0.06), 0.036, 0.036)
    # Left armored junction box & curved connecting hose.
    b.box("cap_steel", (-1.82, 0.48, 0.82), (0.34, 0.48, 0.26), bevel=0.03, rot=(0.25, -0.35, 0.42))
    curved_pipe(b, "charcoal",
                [(-1.74, 0.64, 0.92), (-1.42, 0.98, 1.24), (tx - 0.24, ty + 0.02, tz + 0.36)],
                0.048, n=6, bend_r=0.16, flanges=False)

    # 5. Upper-right static tracked bellows carriage & bruised socket (body).
    # Sits right beneath anim_bellows_captive at (1.85, 1.80, 1.60) in forge coords!
    sock_c = (1.16, 1.18, 1.14)
    b.cyl("rustic_flesh_dark", (sock_c[0], sock_c[1], sock_c[2] - 0.14),
          (sock_c[0], sock_c[1], sock_c[2] + 0.10), 0.50, 12)
    # 8 radial dark clamping claws gripping dome around socket.
    for k in range(8):
        a = k * tau / 8
        cx_k = sock_c[0] + 0.46 * cos(a)
        cy_k = sock_c[1] + 0.46 * sin(a)
        tip = (sock_c[0] + 0.58 * cos(a), sock_c[1] + 0.58 * sin(a), sock_c[2] - 0.20)
        b.beam("iron", (cx_k, cy_k, sock_c[2] + 0.06), tip, 0.11, 0.065)

    # Sloped tracked carriage chassis on NE flank.
    c_pos = (1.96, 1.56, 0.82)
    b.box("iron", c_pos, (0.98, 0.86, 0.58), bevel=0.04, rot=(0.30, -0.34, 0.72))
    b.box("rustic_sienna", (2.06, 1.46, 0.72), (0.82, 0.72, 0.34), bevel=0.03, rot=(0.30, -0.34, 0.72))
    # Two visible cog wheels / sprockets along outer SE face of crawler.
    for ox, oy, oz in ((1.86, 1.18, 0.64), (2.26, 1.44, 0.82)):
        b.cyl("rustic_sienna", (ox, oy, oz), (ox + 0.12, oy - 0.12, oz), 0.20, 10)
        b.cyl("iron", (ox + 0.02, oy - 0.02, oz), (ox + 0.14, oy - 0.14, oz), 0.08, 8)
    # Tubular grab-handle arch above rear of crawler carriage.
    handle_pts = [
        (2.14, 1.94, 1.48),
        (2.42, 2.18, 1.88),
        (2.58, 2.02, 1.92),
        (2.38, 1.66, 1.46),
    ]
    curved_pipe(b, "rustic_steel", handle_pts, 0.045, n=6, bend_r=0.10, flanges=False)

    # --- 2 EXACT anim_* nodes (NO baked clip, pivots match wave-b-placeholder-specs.json) ---
    # anim_pads_captive: the 5 fleshy pulsing egg-pore pads (pivot at origin).
    pp_piv = _from_godot(*CAPTIVE_PIVOTS_GODOT["anim_pads_captive"])
    pads_p = m.part("anim_pads_captive", pivot=pp_piv, axis=Z, motion=None)
    for px, py, prx, pry, rz in pores:
        pz = _mound_height(px, py, pores) + 0.045
        # Compute gentle outward dome normal tilt so each pad conforms to the mound slope.
        hx = (_mound_height(px + 0.12, py, pores) - _mound_height(px - 0.12, py, pores)) / 0.24
        hy = (_mound_height(px, py + 0.12, pores) - _mound_height(px, py - 0.12, pores)) / 0.24
        tilt = (atan2(hy, 1.0) * 0.55, -atan2(hx, 1.0) * 0.55)
        _ovoid_dome(pads_p, "rustic_enamel", (px, py, pz), prx * 0.80, pry * 0.80, 0.13,
                    segs=16, rings=5, rot_z=rz, tilt=tilt)
        # Smooth sculpted fleshy terracotta crater collar ring seating each pad cleanly!
        pads_p.ring("rustic_terracotta", (px, py, pz - 0.04), (px, py, pz + 0.03),
                    max(prx, pry) * 1.00, max(prx, pry) * 0.76, 16)
        pads_p.ring("rustic_flesh", (px, py, pz - 0.01), (px, py, pz + 0.05),
                    max(prx, pry) * 0.86, max(prx, pry) * 0.68, 12)

    # anim_bellows_captive: curved ribbed accordion bellows & rounded pale-teal nozzle head!
    bpiv = _from_godot(*CAPTIVE_PIVOTS_GODOT["anim_bellows_captive"])
    bp = m.part("anim_bellows_captive", pivot=bpiv, axis=X, motion=None)
    # Center-to-nozzle curved accordion spine from rear carriage (2.30, 2.02, 1.84) to socket (1.28, 1.32, 1.36).
    b_pts = _cubic_curve(
        (2.26, 2.06, 1.82),
        (2.02, 1.92, 1.84),
        (1.62, 1.64, 1.66),
        (1.30, 1.36, 1.36),
        steps=14,
    )
    _bellows_hose(bp, "rustic_steel", b_pts, 0.34, segs=12, amp=0.13)
    # Rounded pale-teal/verdigris nozzle cap gripping the flesh socket.
    bp.cyl("cap_steel", (1.36, 1.40, 1.40), (1.18, 1.24, 1.20), 0.38, 12, r2=0.31)
    bp.ring("rustic_brass", (1.38, 1.42, 1.42), (1.30, 1.35, 1.34), 0.405, 0.33, 12)
    # Subtle glowing cryo vent slit ring inside nozzle skirt.
    bp.cyl("cyan", (1.26, 1.32, 1.28), (1.20, 1.26, 1.22), 0.325, 10)
    bp.cyl("iron", (1.24, 1.30, 1.26), (1.16, 1.22, 1.18), 0.28, 10)
    # Rear brass collar flange & closed domed manifold cap connecting bellows to tracked carriage.
    bp.ring("rustic_brass", (2.22, 2.02, 1.78), (2.32, 2.10, 1.86), 0.39, 0.30, 12)
    bp.cyl("cap_steel", (2.28, 2.07, 1.82), (2.42, 2.18, 1.88), 0.32, 10, r2=0.18)
    # Side steel actuator push-rods flanking bellows.
    for off in ((-0.26, 0.26), (0.26, -0.26)):
        a_r = (2.16 + off[0], 1.98 + off[1], 1.62)
        b_r = (1.38 + off[0] * 0.85, 1.40 + off[1] * 0.85, 1.24)
        bp.cyl("iron", a_r, b_r, 0.036, 6)

    return m


# ---------------------------------------------------------------------------
# 5. Market (3x3, static body — stacked corrugated green walls, rust awnings, lattice frame)
# ---------------------------------------------------------------------------

def _lattice_beam(part, mat, a, b, width=0.14, depth=0.14, bays=6, chord_r=0.022):
    """Open X-braced industrial steel lattice truss beam matching market.png."""
    span = sub(b, a)
    length = sqrt(dot(span, span))
    if length < 1e-4:
        return
    u, v = basis(unit(span), Z)
    hw, hd = width * 0.5, depth * 0.5
    corners = [(-hw, -hd), (hw, -hd), (hw, hd), (-hw, hd)]
    # 4 corner longitudinal chords.
    for cx, cy in corners:
        off = add(mul(u, cx), mul(v, cy))
        part.beam(mat, add(a, off), add(b, off), chord_r * 2.0, chord_r * 2.0, up=v)
    # X-diagonals & battens on outer front/back faces (and top/bottom for big beams).
    for k in range(bays):
        t0, t1 = k / bays, (k + 1) / bays
        p0, p1 = _lerp(a, b, t0), _lerp(a, b, t1)
        for (x0, y0), (x1, y1) in (
            (corners[0], corners[1]), (corners[1], corners[2]),
            (corners[2], corners[3]), (corners[3], corners[0]),
        ):
            o0 = add(mul(u, x0), mul(v, y0))
            o1 = add(mul(u, x1), mul(v, y1))
            part.beam(mat, add(p0, o0), add(p1, o1), chord_r * 1.15, chord_r * 1.15, up=v)
            part.beam(mat, add(p0, o1), add(p1, o0), chord_r * 1.15, chord_r * 1.15, up=v)


def _corrugated_sheet(part, mat_main, mat_patch, p_bl, p_br, p_tr, p_tl, ribs=8, amp=0.032):
    """3D corrugated sheet-metal wall or sloped roof panel with weathered patches."""
    n = unit(cross(sub(p_br, p_bl), sub(p_tl, p_bl)))
    for i in range(ribs):
        t0, t1 = i / ribs, (i + 1) / ribs
        tm = (t0 + t1) * 0.5
        a0, a1 = _lerp(p_bl, p_br, t0), _lerp(p_bl, p_br, t1)
        b0, b1 = _lerp(p_tl, p_tr, t0), _lerp(p_tl, p_tr, t1)
        am, bm = _lerp(p_bl, p_br, tm), _lerp(p_tl, p_tr, tm)
        # Raised rib ridge down the center of each corrugation pitch.
        am_o = add(am, mul(n, amp))
        bm_o = add(bm, mul(n, amp))
        m_use = mat_patch if (i in (2, 5) and mat_patch is not None) else mat_main
        part.face(m_use, [a0, am_o, bm_o, b0])
        part.face(mat_main, [am_o, a1, b1, bm_o])
    # Solid underside / backing thickness sheet so there are zero see-through gaps.
    back = mul(n, -0.025)
    part.face("charcoal", [add(p_tl, back), add(p_tr, back), add(p_br, back), add(p_bl, back)])


def build_market(profile="zenith"):
    """Factorio 2.1 market: green corrugated walls, 4-tier terracotta-rust awnings & lattice gantry."""
    m = Model("market", seconds=2.0)
    b = m.body

    # 1. Worn industrial concrete floor apron (x in [-1.36, 1.36], y in [-1.42, 1.42], z=0..0.10).
    b.box("rustic_concrete", (0.0, 0.0, 0.05), (2.72, 2.84, 0.10), bevel=0.025)
    b.box("iron", (0.0, -1.36, 0.055), (1.84, 0.18, 0.09))

    # 2. Chamfered moss-green corrugated lower trading bay walls (z=0.10..1.38).
    # Silhouette matches market.png: angled front corners receding inward toward south front face.
    wx, wyf, wyb, ch = 1.24, -1.30, 1.22, 0.44
    wall_ring = [
        (-wx + ch, wyf),
        (wx - ch, wyf),
        (wx, wyf + ch),
        (wx, wyb),
        (-wx, wyb),
        (-wx, wyf + ch),
    ]
    # Core dark interior volume behind corrugated cladding so zero holes show from any angle.
    b.prism("moss", [(x * 0.96, y * 0.96, 0.10) for x, y in wall_ring], (0.0, 0.0, 1.28))

    # Corrugated vertical green/olive wall panels on all 6 faces (with heavy rust skirt base).
    for i in range(6):
        p0, p1 = wall_ring[i], wall_ring[(i + 1) % 6]
        edge_len = hypot(p1[0] - p0[0], p1[1] - p0[1])
        ribs = max(4, int(edge_len * 6.5))
        _corrugated_sheet(
            b, "rustic_green", "rustic_olive" if i % 2 == 0 else "moss",
            (p0[0], p0[1], 0.10), (p1[0], p1[1], 0.10),
            (p1[0], p1[1], 1.38), (p0[0], p0[1], 1.38),
            ribs=ribs, amp=0.028,
        )
        # Rust weathering skirt band along floor edge.
        b.beam("rustic_sienna", (p0[0], p0[1], 0.16), (p1[0], p1[1], 0.16), 0.08, 0.12, up=Z)

    # Front south trade counter shutter recess, serving ledge & hanging warm stall lamp.
    b.box("charcoal", (0.0, -1.24, 0.72), (1.16, 0.14, 0.64))
    b.box("iron", (0.0, -1.22, 0.96), (1.12, 0.08, 0.18))  # rolled shutter header
    b.box("wood", (0.0, -1.36, 0.44), (1.28, 0.24, 0.07), bevel=0.012)
    for sx in (-0.48, 0.48):
        b.box("iron", (sx, -1.34, 0.36), (0.06, 0.16, 0.14))
    b.box("lamp", (0.0, -1.26, 1.08), (0.28, 0.08, 0.05))

    # Side ventilation grates & small side crates/bins along lower west/east aprons.
    for sx in (-1, 1):
        b.box("iron", (sx * 1.25, 0.26, 0.74), (0.06, 0.78, 0.48))
        for kz in range(4):
            b.box("charcoal", (sx * 1.27, 0.26, 0.56 + kz * 0.11), (0.04, 0.68, 0.05))
        b.box("wood", (sx * 1.12, -0.68, 0.24), (0.24, 0.38, 0.28), rot=(0, 0, sx * 0.15))

    # 3. Stacked upper green body box behind the 4 cascading terracotta-rust roof tiers!
    tier_specs = [
        # (z_eave, z_ridge, y_eave, y_back, half_w, chamfer, mat_main, mat_patch)
        (1.22, 1.82, -1.36, -0.45, 0.96, 0.30, "rustic_terracotta", "tarnish"),
        (1.94, 2.52, -1.04, 0.08, 1.18, 0.38, "rustic_sienna", "rustic_terracotta"),
        (2.64, 3.28, -0.58, 0.66, 1.26, 0.42, "rustic_terracotta", "tarnish"),
        (3.40, 4.16, -0.08, 1.22, 1.22, 0.40, "rustic_sienna", "rustic_terracotta"),
    ]
    for ti, (ze, zr, ye, yb, hw, ch_t, mm, mp) in enumerate(tier_specs):
        # Solid moss-green structural wall box spanning cleanly under this tier to the back wall.
        y_box0 = ye + (yb - ye) * 0.60
        b.prism("moss" if ti % 2 else "rustic_green", [
            (-hw + ch_t * 0.9 + 0.06, y_box0, max(0.10, ze - 0.50)),
            (hw - ch_t * 0.9 - 0.06, y_box0, max(0.10, ze - 0.50)),
            (hw - 0.10, y_box0 + ch_t * 0.45, max(0.10, ze - 0.50)),
            (hw - 0.10, yb - 0.02, max(0.10, ze - 0.50)),
            (-hw + 0.10, yb - 0.02, max(0.10, ze - 0.50)),
            (-hw + 0.10, y_box0 + ch_t * 0.45, max(0.10, ze - 0.50)),
        ], (0.0, 0.0, (zr - max(0.10, ze - 0.50)) - 0.02))

        # Front sloped corrugated rust awning sheet + left/right chamfered wing flaps!
        e_fl = (-hw + ch_t, ye, ze)
        e_fr = (hw - ch_t, ye, ze)
        r_fl = (-hw + ch_t * 0.92, ye + (yb - ye) * 0.58, zr)
        r_fr = (hw - ch_t * 0.92, ye + (yb - ye) * 0.58, zr)
        _corrugated_sheet(b, mm, mp, e_fl, e_fr, r_fr, r_fl, ribs=10, amp=0.032)

        # Left chamfered flap.
        e_ol = (-hw, ye + ch_t * 0.86, ze)
        r_ol = (-hw + 0.06, ye + (yb - ye) * 0.62 + ch_t * 0.55, zr)
        _corrugated_sheet(b, mm, mp, e_ol, e_fl, r_fl, r_ol, ribs=4, amp=0.026)

        # Right chamfered flap.
        e_or = (hw, ye + ch_t * 0.86, ze)
        r_or = (hw - 0.06, ye + (yb - ye) * 0.62 + ch_t * 0.55, zr)
        _corrugated_sheet(b, mm, mp, e_fr, e_or, r_or, r_fr, ribs=4, amp=0.026)

        # Side rear vertical moss closing panels (outward -X / +X winding so REAR NE views are 100% solid).
        b.face("moss", [e_ol, r_ol, (-hw + 0.06, yb, zr), (-hw, yb, ze - 0.04)])
        b.face("moss", [e_or, (hw, yb, ze - 0.04), (hw - 0.06, yb, zr), r_or])
        # Horizontal dark soffit & crisp stepped shadow strip under each awning lip!
        b.beam("charcoal", e_fl, e_fr, 0.095, 0.130, up=Z)
        b.beam("iron", e_ol, e_fl, 0.070, 0.085, up=Z)
        b.beam("iron", e_fr, e_or, 0.070, 0.085, up=Z)
        # Weathered horizontal steel sheet seam strip across mid-slope (matches market.png!).
        m_fl, m_fr = _lerp(e_fl, r_fl, 0.52), _lerp(e_fr, r_fr, 0.52)
        b.beam("iron", add(m_fl, (0, -0.015, 0.028)), add(m_fr, (0, -0.015, 0.028)), 0.032, 0.026, up=Z)

    # Top crown cap plate & rear corrugated wall closure (visible in rear 3Q views!).
    b.box("rustic_sienna", (0.0, 0.86, 4.18), (2.28, 0.72, 0.12), bevel=0.02)
    b.box("iron", (0.0, 0.86, 4.28), (1.76, 0.54, 0.09))
    _corrugated_sheet(b, "moss", "rustic_green", (1.16, 1.24, 0.10), (-1.16, 1.24, 0.10),
                      (-1.16, 1.24, 4.16), (1.16, 1.24, 4.16), ribs=14, amp=0.028)

    # 4. Iconic external green-painted open steel LATTICE TRUSS gantry frame!
    # Matches market.png: 4 corner lattice posts + mid-front & top-rear horizontal lattice beams.
    lx = 1.29
    yf_post, yb_post = -1.10, 1.28
    for sx in (-1, 1):
        px = sx * lx
        # Rear tall full-height corner lattice columns (z=0.10..4.18).
        b.box("iron", (px, yb_post, 0.14), (0.20, 0.20, 0.08))
        _lattice_beam(b, "moss", (px, yb_post, 0.14), (px, yb_post, 4.16),
                      width=0.14, depth=0.14, bays=7, chord_r=0.018)
        # Front lower corner lattice columns rising to mid-crossbar (z=0.10..2.58).
        b.box("iron", (px, yf_post, 0.14), (0.20, 0.20, 0.08))
        _lattice_beam(b, "moss", (px, yf_post, 0.14), (px, yf_post, 2.58),
                      width=0.14, depth=0.14, bays=5, chord_r=0.018)
        # Upper outer truss column climbing to top gantry bar (z=2.58..4.16).
        _lattice_beam(b, "moss", (px, -0.34, 2.58), (px, -0.34, 4.16),
                      width=0.12, depth=0.12, bays=4, chord_r=0.016)
        # Side diagonal brace linking front mid-column up to rear upper corner.
        b.beam("rustic_sienna", (px, yf_post, 2.50), (px, yb_post, 3.88), 0.045, 0.045)
        b.beam("moss", (px, yf_post, 1.98), (px, yb_post, 1.98), 0.042, 0.042)
        b.beam("moss", (px, -0.34, 4.08), (px, yb_post, 4.08), 0.055, 0.055)

    # Front-mid horizontal open lattice gantry beam spanning full width (signature market.png line!).
    _lattice_beam(b, "moss", (-lx, yf_post, 2.48), (lx, yf_post, 2.48),
                  width=0.15, depth=0.15, bays=10, chord_r=0.018)
    # Bolted weathered timber/steel signage header plank clearly facing south.
    b.box("iron", (0.0, yf_post - 0.06, 2.28), (1.50, 0.04, 0.22))
    b.box("wood", (0.0, yf_post - 0.105, 2.28), (1.40, 0.05, 0.16), bevel=0.008)
    # Top horizontal open lattice gantry beam crowning the market!
    _lattice_beam(b, "moss", (-lx, -0.34, 4.08), (lx, -0.34, 4.08),
                  width=0.16, depth=0.16, bays=10, chord_r=0.018)
    _lattice_beam(b, "moss", (-lx, yb_post, 4.08), (lx, yb_post, 4.08),
                  width=0.15, depth=0.15, bays=10, chord_r=0.018)

    return m


# ---------------------------------------------------------------------------
# Builders Registry, Validation & CLI export
# ---------------------------------------------------------------------------

BUILDERS = {
    "loader": build_loader,
    "loader-1x1": build_loader_1x1,
    "lane-splitter": build_lane_splitter,
    "captive-biter-spawner": build_captive_biter_spawner,
    "market": build_market,
}


def _check_model_mesh(m):
    """Verify zero degenerate tris, unit normals, UVs in [0,1], <=16 swatches, unique parts."""
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    lo = [1e9, 1e9, 1e9]
    hi = [-1e9, -1e9, -1e9]
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        px, py, pz = godot(p.pivot)
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for pos, nrm, uv in verts:
                assert abs(dot(nrm, nrm) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}: {dot(nrm, nrm)}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(16 * uv[0]) + 16 * int(16 * uv[1]))
                wx, wy, wz = pos[0] + px, pos[1] + py, pos[2] + pz
                lo = [min(lo[0], wx), min(lo[1], wy), min(lo[2], wz)]
                hi = [max(hi[0], wx), max(hi[1], wy), max(hi[2], wz)]
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    return tris, len(swatches), lo, hi


def _check_pivots(m, spec_nodes):
    """Compare exported Godot pivots against wave-b-placeholder-specs.json."""
    parts = {p.name: p for p in m.parts}
    expected = set(spec_nodes.keys())
    actual = set(parts.keys())
    assert actual == expected, f"{m.name} node mismatch: got {sorted(actual)}, want {sorted(expected)}"
    max_err = 0.0
    for name, info in spec_nodes.items():
        want = tuple(info["translation"] or (0.0, 0.0, 0.0))
        got = tuple(godot(parts[name].pivot))
        err = max(abs(a - b) for a, b in zip(got, want))
        max_err = max(max_err, err)
        assert err == 0.0, f"{m.name}/{name} pivot error {err}: got {got}, want {want}"
    return max_err


def validate(profile="zenith"):
    """Validate all 5 Batch 021 models and assert mesh quality + exact animated node pivots."""
    with SPECS_JSON.open(encoding="utf-8") as f:
        specs_doc = json.load(f)
    budgets = {
        "loader": 1500,
        "loader-1x1": 1500,
        "lane-splitter": 3000,
        "captive-biter-spawner": 14000,
        "market": 10000,
    }
    report = {}
    for name, fn in BUILDERS.items():
        m = fn(profile)
        tris, sw, lo, hi = _check_model_mesh(m)
        assert tris <= budgets[name], f"{name} tris {tris} > budget {budgets[name]}"
        assert abs(lo[1]) <= 0.02, f"{name} lowest y={lo[1]:.4f} not grounded"
        piv_err = _check_pivots(m, specs_doc[name]["nodes"])
        report[name] = {
            "tris": tris,
            "budget": budgets[name],
            "swatches": sw,
            "nodes": len(m.parts),
            "max_pivot_err": piv_err,
            "size_xyz_godot": [round(hi[k] - lo[k], 4) for k in range(3)],
            "bbox_min_y": round(lo[1], 4),
        }
    return report


def export_all(out_dir=SCRATCH_OUT, profile="zenith"):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    report = validate(profile)
    for name, fn in BUILDERS.items():
        m = fn(profile)
        m.save(out_dir / f"{name}.glb")
        info = report[name]
        print(f"{name:24s}  {info['tris']:6d}/{info['budget']:5d} tris  {info['swatches']:2d} sw  "
              f"nodes={info['nodes']:2d}  max_pivot_err={info['max_pivot_err']:.1f}  "
              f"size={info['size_xyz_godot']}")
    return report


if __name__ == "__main__":
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(SCRATCH_OUT))
    ap.add_argument("--profile", default="zenith")
    args = ap.parse_args()
    export_all(args.out, args.profile)
