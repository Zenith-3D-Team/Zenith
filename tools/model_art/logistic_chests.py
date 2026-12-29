"""Factorio 2.1 HR logistic chests: tapered steel chassis, louvers & split iris hatches.

Z-up tile coordinates (+X east, +Y north, +Z up); exported by forge.py with -Z north.
Shared geometry for all 5 logistic chests differing only in primary painted swatch:
  - active-provider-chest  : purple
  - passive-provider-chest : red
  - storage-chest          : ochre
  - buffer-chest           : green
  - requester-chest        : blue

Each chest has two closed semicircular iris hatch halves named `anim_hatch_w` and
`anim_hatch_e` with NO baked looping animation, so Zenith's runtime hatch controller
can slide them west/east smoothly when robots interact.
"""
from math import cos, pi, sin, sqrt, tau
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from forge import Model, add, cross, dot, mul, sub, unit


# Shared physical dimensions (tile units, Z-up)
BASE_HW = 0.440          # Recessed inner steel base skirt half-width
BASE_H = 0.148           # Height of lower skirt / corner bracket band
BRACKET_BOT_HW = 0.460   # Lower corner armor outer half-width at z=0
BRACKET_TOP_HW = 0.448   # Lower corner armor outer half-width at z=BASE_H+0.012
BRACKET_SPAN = 0.195     # Length each corner bracket runs along each face
BRACKET_H = 0.160        # Bracket height

TAPER_BOT_Z = 0.145
TAPER_TOP_Z = 0.575
TAPER_BOT_HW = 0.448     # Pillar outer half-width at bottom of taper
TAPER_TOP_HW = 0.378     # Pillar outer half-width at top of taper

DECK_BOT_Z = 0.562
DECK_TOP_Z = 0.622
DECK_BOT_HW = 0.382
DECK_TOP_HW = 0.370
DECK_CHAMFER = 0.032

LID_BOT_Z = 0.668
LID_TOP_Z = 0.720
LID_CHAMFER_Z = 0.708
LID_HW = 0.368
LID_IN_HW = 0.352
LIP_OUT_R = 0.214
HOLE_R = 0.180
HOLE_LIP_Z = 0.704
PIT_R = 0.180
PIT_BOT_Z = LID_BOT_Z

HATCH_R = 0.190
HATCH_BOT_Z = 0.630
HATCH_TOP_Z = 0.658

BOLT_XY = 0.288

CHEST_COLORS = {
    "active-provider-chest": "rustic_purple",
    "passive-provider-chest": "rustic_red",
    "storage-chest": "rustic_yellow",
    "buffer-chest": "rustic_rocket_green",
    "requester-chest": "rustic_blue",
}


LID_COLORS = {
    "active-provider-chest": "purple",
    "passive-provider-chest": "rustic_rocket_red",
    "storage-chest": "ochre",
    "buffer-chest": "green",
    "requester-chest": "blue",
}


def _quad(p, mat, pts, normals=None):
    """Emit a quad face (4 points, CCW viewed from outside)."""
    p.face(mat, pts, normals=normals)


def _loft(p, mat, bot_pts, top_pts, cap_bot=False, cap_top=False, smooth=False):
    """Loft closed polygon ring from bot_pts to top_pts (CCW viewed from +Z)."""
    n = len(bot_pts)
    norms = None
    if smooth:
        cx = sum(v[0] for v in bot_pts) / n
        cy = sum(v[1] for v in bot_pts) / n
        norms = [unit((v[0] - cx, v[1] - cy, 0.0)) for v in bot_pts]
    for i in range(n):
        j = (i + 1) % n
        ns = [norms[i], norms[j], norms[j], norms[i]] if norms else None
        p.face(mat, [bot_pts[i], bot_pts[j], top_pts[j], top_pts[i]], normals=ns)
    if cap_top:
        p.face(mat, top_pts, normals=[(0.0, 0.0, 1.0)] * n)
    if cap_bot:
        p.face(mat, bot_pts[::-1], normals=[(0.0, 0.0, -1.0)] * n)


def _chamfer_square(hw, ch, z):
    """8-vertex chamfered square ring (CCW viewed from +Z)."""
    a = hw - ch
    return [
        (a, -hw, z), (hw, -a, z),
        (hw, a, z), (a, hw, z),
        (-a, hw, z), (-hw, a, z),
        (-hw, -a, z), (-a, -hw, z),
    ]


def _stud_4(p, mat, center, normal, r, depth, bevel=0.28):
    """Low-poly 4-sided beveled bolt/rivet stud with no hidden back face (10 tris)."""
    n = unit(normal)
    ref = (0.0, 0.0, 1.0) if abs(n[2]) < 0.9 else (1.0, 0.0, 0.0)
    u = unit(cross(ref, n))
    v = cross(n, u)
    # Slightly rotated square diamond reads cleanly like an industrial rivet head.
    dirs = [add(mul(u, cos(a)), mul(v, sin(a))) for a in (pi * 0.25 + k * pi * 0.5 for k in range(4))]
    base = [add(center, mul(d, r)) for d in dirs]
    top_c = add(center, mul(n, depth))
    top = [add(top_c, mul(d, r * (1.0 - bevel))) for d in dirs]
    for i in range(4):
        j = (i + 1) % 4
        p.face(mat, [base[i], base[j], top[j], top[i]])
    p.face(mat, top, normals=[n] * 4)


def _hex_bolt(p, mat, center, r, h, sides=6):
    """Vertical hex bolt head with no hidden bottom face (16 tris for 6 sides)."""
    cx, cy, cz = center
    bot = [(cx + r * cos(tau * i / sides), cy + r * sin(tau * i / sides), cz) for i in range(sides)]
    top = [(cx + r * cos(tau * i / sides), cy + r * sin(tau * i / sides), cz + h) for i in range(sides)]
    for i in range(sides):
        j = (i + 1) % sides
        p.face(mat, [bot[i], bot[j], top[j], top[i]])
    p.face(mat, top, normals=[(0.0, 0.0, 1.0)] * sides)


def _taper_hw(z):
    t = (z - TAPER_BOT_Z) / (TAPER_TOP_Z - TAPER_BOT_Z)
    return TAPER_BOT_HW + (TAPER_TOP_HW - TAPER_BOT_HW) * t


def _add_base_and_brackets(b):
    """Recessed dark weathered base skirt + 4 heavy corner armor gussets with 2 stacked rivets per face."""
    # Solid lower base sill (watertight bottom at z=0.0)
    b.box("iron", (0.0, 0.0, BASE_H * 0.5), (BASE_HW * 2.0, BASE_HW * 2.0, BASE_H))

    # 4 corner armor L-brackets with slight inward slope toward the top edge
    # Built as 2 overlapping trapezoidal face strips per corner for crisp 45-degree edge lines.
    z0, z1 = 0.0, BRACKET_H
    inner = BASE_HW - 0.015
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            # Corner armor outer profile along Y face (facing sx)
            x_edge_b, x_edge_t = sx * BRACKET_BOT_HW, sx * BRACKET_TOP_HW
            x_in = sx * inner
            y_out_b, y_out_t = sy * BRACKET_BOT_HW, sy * BRACKET_TOP_HW
            y_in_b = sy * (BRACKET_BOT_HW - BRACKET_SPAN)
            y_in_t = sy * (BRACKET_TOP_HW - BRACKET_SPAN * 0.94)

            def _ring(x0, x1_, y0, y1_, z):
                pts = [(x0, y0, z), (x1_, y0, z), (x1_, y1_, z), (x0, y1_, z)]
                area = sum(pts[i][0] * pts[(i + 1) % 4][1] - pts[(i + 1) % 4][0] * pts[i][1] for i in range(4))
                if area < 0:
                    pts.reverse()
                return pts

            _loft(b, "patina",
                  _ring(x_in, x_edge_b, y_in_b, y_out_b, z0),
                  _ring(x_in, x_edge_t, y_in_t, y_out_t, z1),
                  cap_top=True, cap_bot=False)

            # Corner armor outer profile along X face (facing sy)
            x_in_b = sx * (BRACKET_BOT_HW - BRACKET_SPAN)
            x_in_t = sx * (BRACKET_TOP_HW - BRACKET_SPAN * 0.94)
            y_in = sy * inner
            _loft(b, "patina",
                  _ring(x_in_b, x_edge_b, y_in, y_out_b, z0),
                  _ring(x_in_t, x_edge_t, y_in, y_out_t, z1),
                  cap_top=True, cap_bot=False)

            # Two stacked rivets on each exposed bracket face (4 rivets per corner = 16 total)
            for rz in (0.046, 0.112):
                frac = rz / z1
                hw_z = BRACKET_BOT_HW + (BRACKET_TOP_HW - BRACKET_BOT_HW) * frac
                lat = 0.352 - 0.008 * frac
                # Face normal along ±X
                _stud_4(b, "rustic_brass", (sx * hw_z, sy * lat, rz), (sx, 0.0, 0.0), r=0.023, depth=0.015)
                # Face normal along ±Y
                _stud_4(b, "rustic_brass", (sx * lat, sy * hw_z, rz), (0.0, sy, 0.0), r=0.023, depth=0.015)


def _add_tapered_chassis_and_louvers(b, color):
    """Dark recessed tapered frustum, 4 chamfered steel corner pillars, and 6 louvers per side."""
    # Inner dark backing frustum (slightly inset behind corner pillars & louvers)
    bhw = TAPER_BOT_HW - 0.036
    thw = TAPER_TOP_HW - 0.036
    bot_inner = [(-bhw, -bhw, TAPER_BOT_Z), (bhw, -bhw, TAPER_BOT_Z),
                 (bhw, bhw, TAPER_BOT_Z), (-bhw, bhw, TAPER_BOT_Z)]
    top_inner = [(-thw, -thw, TAPER_TOP_Z), (thw, -thw, TAPER_TOP_Z),
                 (thw, thw, TAPER_TOP_Z), (-thw, thw, TAPER_TOP_Z)]
    _loft(b, "charcoal", bot_inner, top_inner, cap_top=True, cap_bot=False)

    # 4 heavy diagonal corner armor pillars framing each louvered trapezoid
    def _pillar_ring(sx, sy, hw, w, ch, z):
        # 5-point outer chamfered corner profile wrapping inside the backing frustum
        c_in = hw - w
        pts = [
            (sx * hw, sy * c_in, z),
            (sx * hw, sy * (hw - ch), z),
            (sx * (hw - ch), sy * hw, z),
            (sx * c_in, sy * hw, z),
            (sx * (hw - w), sy * (hw - w), z),
        ]
        area = sum(pts[i][0] * pts[(i + 1) % 5][1] - pts[(i + 1) % 5][0] * pts[i][1] for i in range(5))
        if area < 0:
            pts.reverse()
        return pts

    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            pb = _pillar_ring(sx, sy, TAPER_BOT_HW, 0.106, 0.034, TAPER_BOT_Z)
            pt = _pillar_ring(sx, sy, TAPER_TOP_HW, 0.088, 0.028, TAPER_TOP_Z)
            _loft(b, "rustic_steel", pb, pt, cap_top=False, cap_bot=False)

    # 6 horizontal color-coded louver slats on all 4 sloped faces
    slats = 6
    z_lo, z_hi = 0.172, 0.542
    pitch = (z_hi - z_lo) / slats
    slat_h = pitch * 0.78
    for k in range(slats):
        zb = z_lo + k * pitch
        zt = zb + slat_h
        # Bottom lip flares slightly outward for crisp industrial rain-louver relief
        hb = _taper_hw(zb) - 0.011
        ht = _taper_hw(zt) - 0.024
        h_back_b = _taper_hw(zb) - 0.039
        h_back_t = _taper_hw(zt) - 0.039
        wb = _taper_hw(zb) - 0.092
        wt = _taper_hw(zt) - 0.074

        # Four sides: +Y (north), -Y (south), +X (east), -X (west)
        # Emit bottom overhang + angled outer face + top shelf (6 tris/slat, ends tucked inside pillars).
        # South (-Y)
        b.face("charcoal", [(-wb, -h_back_b, zb), (wb, -h_back_b, zb), (wb, -hb, zb), (-wb, -hb, zb)])
        b.face(color, [(-wb, -hb, zb), (wb, -hb, zb), (wt, -ht, zt), (-wt, -ht, zt)])
        b.face(color, [(-wt, -ht, zt), (wt, -ht, zt), (wt, -h_back_t, zt), (-wt, -h_back_t, zt)])
        # North (+Y)
        b.face("charcoal", [(wb, h_back_b, zb), (-wb, h_back_b, zb), (-wb, hb, zb), (wb, hb, zb)])
        b.face(color, [(wb, hb, zb), (-wb, hb, zb), (-wt, ht, zt), (wt, ht, zt)])
        b.face(color, [(wt, ht, zt), (-wt, ht, zt), (-wt, h_back_t, zt), (wt, h_back_t, zt)])
        # East (+X)
        b.face("charcoal", [(h_back_b, -wb, zb), (h_back_b, wb, zb), (hb, wb, zb), (hb, -wb, zb)])
        b.face(color, [(hb, -wb, zb), (hb, wb, zb), (ht, wt, zt), (ht, -wt, zt)])
        b.face(color, [(ht, -wt, zt), (ht, wt, zt), (h_back_t, wt, zt), (h_back_t, -wt, zt)])
        # West (-X)
        b.face("charcoal", [(-h_back_b, wb, zb), (-h_back_b, -wb, zb), (-hb, -wb, zb), (-hb, wb, zb)])
        b.face(color, [(-hb, wb, zb), (-hb, -wb, zb), (-ht, -wt, zt), (-ht, wt, zt)])
        b.face(color, [(-ht, wt, zt), (-ht, -wt, zt), (-h_back_t, -wt, zt), (-h_back_t, wt, zt)])


def _add_shoulder_and_lid(b, color):
    """Steel shoulder deck, painted square lid with 24-segment circular iris pit, 4 corner bolts & 2 grab handles."""
    # Upper horizontal steel shoulder deck (chamfered square)
    _loft(b, "rustic_steel",
          _chamfer_square(DECK_BOT_HW, DECK_CHAMFER, DECK_BOT_Z),
          _chamfer_square(DECK_TOP_HW, DECK_CHAMFER, DECK_TOP_Z),
          cap_top=True, cap_bot=True)

    # Painted square top lid plate with 24-segment circular iris opening
    segs = 24
    outer_bot = []
    outer_mid = []
    outer_top = []
    lip_out = []
    lip_in = []
    pit_bot = []
    rad_in = []
    for i in range(segs):
        a = tau * i / segs
        ca, sa = cos(a), sin(a)
        m = max(abs(ca), abs(sa))
        so = LID_HW / m
        si = LID_IN_HW / m
        outer_bot.append((ca * so, sa * so, LID_BOT_Z))
        outer_mid.append((ca * so, sa * so, LID_CHAMFER_Z))
        outer_top.append((ca * si, sa * si, LID_TOP_Z))
        lip_out.append((ca * LIP_OUT_R, sa * LIP_OUT_R, LID_TOP_Z))
        lip_in.append((ca * HOLE_R, sa * HOLE_R, HOLE_LIP_Z))
        pit_bot.append((ca * PIT_R, sa * PIT_R, PIT_BOT_Z))
        rad_in.append((-ca, -sa, 0.0))

    for i in range(segs):
        j = (i + 1) % segs
        # Outer painted vertical wall (flat shaded per face)
        b.face(color, [outer_bot[i], outer_bot[j], outer_mid[j], outer_mid[i]])
        # Outer painted top bevel chamfer
        b.face(color, [outer_mid[i], outer_mid[j], outer_top[j], outer_top[i]])
        # Flat painted top lid ring connecting outer square to circular lip (planar UVs avoid spoke seams)
        lid_quad = [lip_out[i], outer_top[i], outer_top[j], lip_out[j]]
        lid_uv = [(0.22 + 0.56 * (p[0] / LID_IN_HW + 1.0) * 0.5,
                   0.22 + 0.56 * (p[1] / LID_IN_HW + 1.0) * 0.5) for p in lid_quad]
        b.face(color, lid_quad, uv=lid_uv, normals=[(0.0, 0.0, 1.0)] * 4)
        # Inner painted beveled aperture lip sloping down into the pit (smooth radial normals)
        lip_n_i = unit((-cos(tau * i / segs) * 0.72, -sin(tau * i / segs) * 0.72, 0.69))
        lip_n_j = unit((-cos(tau * j / segs) * 0.72, -sin(tau * j / segs) * 0.72, 0.69))
        b.face(color, [lip_in[i], lip_out[i], lip_out[j], lip_in[j]],
               normals=[lip_n_i, lip_n_i, lip_n_j, lip_n_j])
        # Dark recessed pit wall (smooth inward radial normals)
        b.face("charcoal", [pit_bot[i], lip_in[i], lip_in[j], pit_bot[j]],
               normals=[rad_in[i], rad_in[i], rad_in[j], rad_in[j]])

    # The leaves run beneath the bezel, between the shoulder and the lid.
    # Leave the bore open at the bottom and blacken the bed behind it.
    b.cyl("black", (0, 0, DECK_TOP_Z), (0, 0, DECK_TOP_Z+.003), .248, 24)
    for sign in (-1, 1):
        b.box("iron", (0, sign*.296, .645), (.72, .132, .046))
        b.box("iron", (sign*.388, 0, .645), (.012, .46, .046))
        for y in (-.195, .195):
            b.box("iron", (sign*.367, y, .645), (.044, .07, .046))

    # 4 corner top bolts (iron washer collar + raised brass hex head)
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            bx, by = sx * BOLT_XY, sy * BOLT_XY
            _hex_bolt(b, "iron", (bx, by, LID_TOP_Z), r=0.035, h=0.009, sides=6)
            _hex_bolt(b, "iron", (bx, by, LID_TOP_Z + 0.009), r=0.023, h=0.016, sides=6)

    # East & west side grab handles + mounting ear brackets
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            # Mounting ears flanking each handle leg on the shoulder edge
            b.box("rustic_steel", (sx * 0.379, sy * 0.127, 0.697), (0.044, 0.036, 0.080))
        pts = [(sx*x, y, z) for x, y, z in (
            (.38, -.115, .70), (.431, -.115, .717), (.448, -.089, .736),
            (.448, .089, .736), (.431, .115, .717), (.38, .115, .70))]
        b.pipe("rail_steel", pts, r=.017, n=6)


def _add_iris_seam_strip(part, mat, pts, width, z0, z1):
    """Thin raised seam ribbon lying on the hatch top surface (no hidden bottom)."""
    hw = width * 0.5
    left_pts, right_pts = [], []
    n = len(pts)
    for i, (x, y) in enumerate(pts):
        p_prev = pts[max(0, i - 1)]
        p_next = pts[min(n - 1, i + 1)]
        dx, dy = p_next[0] - p_prev[0], p_next[1] - p_prev[1]
        length = sqrt(dx * dx + dy * dy) or 1.0
        nx, ny = -dy / length * hw, dx / length * hw
        left_pts.append((x + nx, y + ny))
        right_pts.append((x - nx, y - ny))
    for i in range(n - 1):
        lx0, ly0 = left_pts[i]
        lx1, ly1 = left_pts[i + 1]
        rx0, ry0 = right_pts[i]
        rx1, ry1 = right_pts[i + 1]
        # Top cap
        part.face(mat, [(lx0, ly0, z1), (rx0, ry0, z1), (rx1, ry1, z1), (lx1, ly1, z1)],
                  normals=[(0.0, 0.0, 1.0)] * 4)
        # Side walls
        part.face(mat, [(lx0, ly0, z0), (lx1, ly1, z0), (lx1, ly1, z1), (lx0, ly0, z1)])
        part.face(mat, [(rx1, ry1, z0), (rx0, ry0, z0), (rx0, ry0, z1), (rx1, ry1, z1)])
    # Cap ends
    lx0, ly0 = left_pts[0]
    rx0, ry0 = right_pts[0]
    part.face(mat, [(rx0, ry0, z0), (lx0, ly0, z0), (lx0, ly0, z1), (rx0, ry0, z1)])
    lxn, lyn = left_pts[-1]
    rxn, ryn = right_pts[-1]
    part.face(mat, [(lxn, lyn, z0), (rxn, ryn, z0), (rxn, ryn, z1), (lxn, lyn, z1)])


def _add_iris_hatches(m):
    """Two closed semicircular brushed-metal iris hatch halves (no baked animation)."""
    arc_segs = 12
    for side, name in ((-1.0, "anim_hatch_w"), (1.0, "anim_hatch_e")):
        p = m.part(name, pivot=(0.0, 0.0, 0.0), axis=(0.0, 0.0, 1.0), motion=None)
        start = pi * 0.5 if side < 0 else -pi * 0.5
        top_rim = []
        bot_rim = []
        rad_norms = []
        for i in range(arc_segs + 1):
            a = start + pi * i / arc_segs
            x = HATCH_R * cos(a)
            y = HATCH_R * sin(a)
            # Keep split seam exact on x = 0 with zero floating point overshoot
            if i == 0 or i == arc_segs:
                x = 0.0
            top_rim.append((x, y, HATCH_TOP_Z))
            bot_rim.append((x, y, HATCH_BOT_Z))
            rad_norms.append((cos(a), sin(a), 0.0))

        # Top semicircular brushed tarnish face (flat +Z normal)
        p.face("tarnish", top_rim, normals=[(0.0, 0.0, 1.0)] * len(top_rim))
        # Bottom iron face
        p.face("iron", bot_rim[::-1], normals=[(0.0, 0.0, -1.0)] * len(bot_rim))
        # Curved outer edge (smooth radial normals)
        for i in range(arc_segs):
            p.face("iron", [bot_rim[i], bot_rim[i + 1], top_rim[i + 1], top_rim[i]],
                   normals=[rad_norms[i], rad_norms[i + 1], rad_norms[i + 1], rad_norms[i]])
        # Straight split edge along x=0
        p.face("iron", [bot_rim[-1], bot_rim[0], top_rim[0], top_rim[-1]])

        # Subtle curved iris petal seam strips strictly inside each half (x <= 0 or x >= 0)
        z0 = HATCH_TOP_Z
        z1 = HATCH_TOP_Z + 0.004
        # Swept petal seam 1 (arcing mostly horizontally toward outer E/W rim)
        s1 = [
            (side * 0.008, side * 0.000),
            (side * 0.068, side * -0.020),
            (side * 0.130, side * -0.008),
            (side * 0.176, side * 0.030),
        ]
        _add_iris_seam_strip(p, "iron", s1, width=0.014, z0=z0, z1=z1)
        # Swept petal seam 2 (arcing along the split N/S edge, staying strictly on its half)
        s2 = [
            (side * 0.009, side * 0.006),
            (side * 0.014, side * 0.072),
            (side * 0.011, side * 0.136),
            (side * 0.007, side * 0.178),
        ]
        _add_iris_seam_strip(p, "iron", s2, width=0.012, z0=z0, z1=z1)
        # Tiny center seam bar closing the split along the opposite N/S ray
        p.box("charcoal", (side * 0.005, side * -0.092, HATCH_TOP_Z + 0.002), (0.006, 0.172, 0.004))


def _build_logistic_chest(name):
    color = CHEST_COLORS[name]
    m = Model(name, seconds=2)
    b = m.body
    _add_base_and_brackets(b)
    _add_tapered_chassis_and_louvers(b, color)
    _add_shoulder_and_lid(b, LID_COLORS[name])
    _add_iris_hatches(m)
    # The taller, shallower casting has an oval aperture. Form the housing
    # and shutter blanks together in glTF axes. X travel stays at 0.19.
    assert DECK_TOP_Z+.003 < HATCH_BOT_Z < HATCH_TOP_Z+.004 < LID_BOT_Z
    assert HOLE_R < .19 and HATCH_R+.19 < .382
    height, depth = 1.19, .64
    for part in m.parts:
        for verts, _ in part.groups.values():
            for i, ((x, y, z), (nx, ny, nz), uv) in enumerate(verts):
                normal = unit((nx, ny/height, nz/depth))
                verts[i] = ((x, y*height, z*depth), normal, uv)
    return m


def build_active_provider_chest():
    return _build_logistic_chest("active-provider-chest")


def build_passive_provider_chest():
    return _build_logistic_chest("passive-provider-chest")


def build_storage_chest():
    return _build_logistic_chest("storage-chest")


def build_buffer_chest():
    return _build_logistic_chest("buffer-chest")


def build_requester_chest():
    return _build_logistic_chest("requester-chest")


BUILDERS = {
    "active-provider-chest": build_active_provider_chest,
    "passive-provider-chest": build_passive_provider_chest,
    "storage-chest": build_storage_chest,
    "buffer-chest": build_buffer_chest,
    "requester-chest": build_requester_chest,
}


def main():
    out_dir = HERE.parent.parent / "model-packs" / "foundry"
    for name, builder in BUILDERS.items():
        m = builder()
        path = out_dir / f"{name}.glb"
        m.save(path)
        print(f"saved {path}")


if __name__ == "__main__":
    main()
