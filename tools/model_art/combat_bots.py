"""Batch 018 — Combat robots + capture robot for the Foundry pack.

Builds 4 Factorio 2.1 in-game-sprite-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - defender      (1x1, weathered brushed-steel/rust dome, thick dark dorsal fin, slatted waist, twin cyan beacons)
  - distractor    (1x1, low octagonal bronze/steel dome, 32 facet rivets, open 8-blade fan well, 3 stubby barrels + 3 cyan tips)
  - destroyer     (1x1, smooth riveted steel hemisphere, 3 meridian seam ridges, brass crown cap, 4 short pods, red tail dot)
  - capture-robot (2x2, weathered sage/grey bio-injector pod, ribbed bellows head, twin jaw frame, 8 exact anim_cable* nodes)

All exports convert to Godot Y-up, -Z north via forge.py. Swatches come strictly from finish.py.
"""
from math import atan2, cos, hypot, pi, sin, sqrt, tau
from pathlib import Path

import finish
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import curved_pipe


# Exact Blender Z-up pivots converted from placeholders/capture-robot.glb Godot translations:
# Godot (gx, gy, gz) -> Blender (gx, -gz, gy)
CAPTURE_CABLE_PIVOTS = (
    ("anim_cable",     (-0.07814168184995651, -0.7416442632675171,  0.10000000149011612)),
    ("anim_cable.001", ( 0.2602495551109314,  -0.6486907005310059,  0.10000000149011612)),
    ("anim_cable.002", ( 0.3759695291519165,  -0.5022299289703369,  0.10000000149011612)),
    ("anim_cable.003", ( 0.4401664137840271,  -0.0856485664844513,  0.10000000149011612)),
    ("anim_cable.004", ( 0.3759695291519165,   0.10222993791103363, 0.10000000149011612)),
    ("anim_cable.005", ( 0.08843247592449188,  0.3392752707004547,  0.10000000149011612)),
    ("anim_cable.006", (-0.07814168184995651,  0.3416442573070526,  0.10000000149011612)),
    ("anim_cable.007", ( 0.0,                 -0.30000001192092896, 0.0)),
)

# Outward drape targets (mid_pt, end_pt) at ground contact z=-1.59 for each hanging cable.
CAPTURE_CABLE_TARGETS = (
    ((-0.145, -1.140, -0.82), (-0.125, -1.060, -1.59)),
    (( 0.600, -1.090, -0.88), ( 0.550, -1.000, -1.59)),
    (( 0.960, -0.870, -0.88), ( 0.875, -0.800, -1.59)),
    (( 0.920, -0.020, -0.88), ( 0.850,  0.005, -1.59)),
    (( 0.880,  0.415, -0.88), ( 0.810,  0.375, -1.59)),
    (( 0.250,  1.010, -0.88), ( 0.225,  0.925, -1.59)),
    ((-0.170,  0.785, -0.82), (-0.150,  0.715, -1.59)),
    (( 0.030, -0.450, -0.92), ( 0.045, -0.435, -1.58)),
)

BUDGETS = {
    "defender": 1500,
    "distractor": 1500,
    "destroyer": 1500,
    "capture-robot": 4500,
}


# ---------------------------------------------------------------------------
# Shared Lean Geometry Helpers
# ---------------------------------------------------------------------------

def _ring_xy(cx, cy, z, r, n, phase=0.0, sx=1.0, sy=1.0):
    return [
        (cx + r * sx * cos(phase + tau * i / n),
         cy + r * sy * sin(phase + tau * i / n),
         z)
        for i in range(n)
    ]


def _smooth_lathe(part, mat, center, profile, segs=12, axis=Z, phase=0.0, cap_bot=False, cap_top=False, mat_fn=None):
    """Revolve (radius, along_axis) profile around `axis` with smooth vertex normals."""
    ax = unit(axis)
    u_vec, v_vec = basis(ax)
    cx, cy, cz = center
    m = len(profile)

    pnorms = []
    for k in range(m):
        p0 = profile[max(0, k - 1)]
        p1 = profile[min(m - 1, k + 1)]
        dr = p1[0] - p0[0]
        dz = p1[1] - p0[1]
        ln = hypot(dz, dr)
        pnorms.append((1.0, 0.0) if ln < 1e-8 else (dz / ln, -dr / ln))

    rings, norm_rings = [], []
    for (r, zr), (nr, nz) in zip(profile, pnorms):
        pts, nrm = [], []
        for i in range(segs):
            a = phase + tau * i / segs
            ca, sa = cos(a), sin(a)
            radial = add(mul(u_vec, ca), mul(v_vec, sa))
            pts.append(add(add(center, mul(ax, zr)), mul(radial, r)))
            nrm.append(unit(add(mul(radial, nr), mul(ax, nz))))
        rings.append(pts)
        norm_rings.append(nrm)

    for k in range(m - 1):
        r0, r1 = rings[k], rings[k + 1]
        n0, n1 = norm_rings[k], norm_rings[k + 1]
        rad0, rad1 = profile[k][0], profile[k + 1][0]
        v0, v1 = k / max(1, m - 1), (k + 1) / max(1, m - 1)
        band_mat = mat_fn(k) if mat_fn else mat
        for i in range(segs):
            j = (i + 1) % segs
            u0, u1 = i / segs, (i + 1) / segs
            if rad0 > 1e-4 and rad1 > 1e-4:
                part.face(band_mat, [r0[i], r0[j], r1[j], r1[i]],
                          [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                          [n0[i], n0[j], n1[j], n1[i]])
            elif rad1 <= 1e-4 and rad0 > 1e-4:
                apex = add(center, mul(ax, profile[k + 1][1]))
                part.face(band_mat, [r0[i], r0[j], apex],
                          [(u0, v0), (u1, v0), (0.5, 1.0)],
                          [n0[i], n0[j], ax])
            elif rad0 <= 1e-4 and rad1 > 1e-4:
                apex = add(center, mul(ax, profile[k][1]))
                part.face(band_mat, [apex, r1[j], r1[i]],
                          [(0.5, 0.0), (u1, v1), (u0, v1)],
                          [mul(ax, -1.0), n1[j], n1[i]])

    if cap_bot and profile[0][0] > 1e-4:
        part.face(mat, rings[0][::-1])
    if cap_top and profile[-1][0] > 1e-4:
        part.face(mat, rings[-1])


def _loft_rings(part, mat, rings, cap_bot=True, cap_top=True, bot_mat=None, top_mat=None):
    """Loft closed equal-length CCW 3D rings with flat quad faces."""
    n = len(rings[0])
    for r0, r1 in zip(rings, rings[1:]):
        for i in range(n):
            j = (i + 1) % n
            part.face(mat, [r0[i], r0[j], r1[j], r1[i]])
    if cap_bot:
        part.face(bot_mat or mat, rings[0][::-1])
    if cap_top:
        part.face(top_mat or mat, rings[-1])


def _orb(part, mat, center, r, segs=6, rings=3):
    """Compact smooth orb for glowing beacon tips and sensor beads."""
    prof = []
    for k in range(rings + 1):
        phi = -0.5 * pi + pi * k / rings
        prof.append((max(0.0, r * cos(phi)), r * sin(phi)))
    _smooth_lathe(part, mat, center, prof, segs=segs, cap_bot=False, cap_top=False)


def _rivet_domed(part, mat, base_pt, normal, r=0.022, h=0.018, segs=5):
    """Low-poly domed rivet button aligned along `normal` (no buried back cap)."""
    n = unit(normal)
    u, v = basis(n)
    rim = [add(base_pt, mul(add(mul(u, cos(tau * i / segs)), mul(v, sin(tau * i / segs))), r))
           for i in range(segs)]
    apex = add(base_pt, mul(n, h))
    rn = [unit(add(mul(add(mul(u, cos(tau * i / segs)), mul(v, sin(tau * i / segs))), 0.72), mul(n, 0.70)))
          for i in range(segs)]
    for i in range(segs):
        j = (i + 1) % segs
        part.face(mat, [rim[i], rim[j], apex],
                  [(0.15, 0.15), (0.85, 0.15), (0.5, 0.85)],
                  [rn[i], rn[j], n])


def _rib_arc(part, mat, center, r_in, r_out, angle_xy, phi0, phi1, width, steps=5,
             rivet_mat=None, rivet_n=0, rivet_r=0.024, washer_mat=None):
    """Curved meridian seam ridge over a spherical dome centered at `center`."""
    cx, cy, cz = center
    ca, sa = cos(angle_xy), sin(angle_xy)
    tang = (-sa, ca, 0.0)
    hw = width * 0.5
    pts_in, pts_out = [], []
    for k in range(steps + 1):
        phi = phi0 + (phi1 - phi0) * k / steps
        cp, sp = cos(phi), sin(phi)
        pts_in.append((cx + r_in * cp * ca, cy + r_in * cp * sa, cz + r_in * sp))
        pts_out.append((cx + r_out * cp * ca, cy + r_out * cp * sa, cz + r_out * sp))
    for k in range(steps):
        a0, a1 = pts_in[k], pts_in[k + 1]
        b0, b1 = pts_out[k], pts_out[k + 1]
        l_in0, r_in0 = sub(a0, mul(tang, hw)), add(a0, mul(tang, hw))
        l_in1, r_in1 = sub(a1, mul(tang, hw)), add(a1, mul(tang, hw))
        l_out0, r_out0 = sub(b0, mul(tang, hw)), add(b0, mul(tang, hw))
        l_out1, r_out1 = sub(b1, mul(tang, hw)), add(b1, mul(tang, hw))
        part.face(mat, [r_out0, r_out1, l_out1, l_out0])
        part.face(mat, [l_in0, l_in1, l_out1, l_out0])
        part.face(mat, [r_in1, r_in0, r_out0, r_out1])
    for k, flip in ((0, True), (steps, False)):
        a, b = pts_in[k], pts_out[k]
        quad = [sub(a, mul(tang, hw)), add(a, mul(tang, hw)),
                add(b, mul(tang, hw)), sub(b, mul(tang, hw))]
        if flip:
            quad.reverse()
        part.face(mat, quad)
    if rivet_mat and rivet_n > 0:
        for idx in range(rivet_n):
            t = (idx + 0.5) / rivet_n
            phi = phi0 + (phi1 - phi0) * t
            cp, sp = cos(phi), sin(phi)
            nrm = (cp * ca, cp * sa, sp)
            p_base = (cx + (r_out - 0.002) * cp * ca, cy + (r_out - 0.002) * cp * sa, cz + (r_out - 0.002) * sp)
            if washer_mat:
                part.cyl(washer_mat, sub(p_base, mul(nrm, 0.004)), add(p_base, mul(nrm, 0.008)), rivet_r * 1.32, 6)
            _rivet_domed(part, rivet_mat, p_base, nrm, r=rivet_r, h=0.022, segs=6)


def _bezier_quad(p0, p1, p2, steps):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append((
            u * u * p0[0] + 2.0 * u * t * p1[0] + t * t * p2[0],
            u * u * p0[1] + 2.0 * u * t * p1[1] + t * t * p2[1],
            u * u * p0[2] + 2.0 * u * t * p1[2] + t * t * p2[2],
        ))
    return out


def _gear_wheel(part, mat, center, axis, r_root, r_tip, thick, teeth=8, phase=0.0):
    """Lean toothed mechanical gear wheel centered at `center`."""
    ax = unit(axis)
    u, v = basis(ax)
    half = mul(ax, thick * 0.5)
    pts = []
    for i in range(teeth * 2):
        r = r_tip if i % 2 == 0 else r_root
        a = phase + tau * i / (teeth * 2)
        d = add(mul(u, cos(a)), mul(v, sin(a)))
        pts.append(add(center, add(mul(d, r), mul(half, -1.0))))
    part.prism(mat, pts, mul(ax, thick))


# ---------------------------------------------------------------------------
# 1. Defender Combat Robot (1x1, budget <= 1,500)
# Real Factorio 2.1 sprite: smooth weathered steel/rust-tinted wide dome,
# thick dark rear dorsal fin spine, compact dark slatted bronze waist,
# single stepped front gun barrel, side cheek brackets + twin cyan beacon rods.
# ---------------------------------------------------------------------------

def build_defender():
    m = Model("defender")
    b = m.body

    # Grounded compact dark thruster ring base (z = 0.00..0.11).
    b.cyl("black", (0.0, 0.0, 0.00), (0.0, 0.0, 0.055), 0.175, 12, r2=0.205)
    b.cyl("iron",  (0.0, 0.0, 0.050), (0.0, 0.0, 0.115), 0.210, 12, r2=0.228)

    # Low horizontal dark chassis plate running fore (+Y gun) to aft (-Y rear block).
    b.box("iron",     (0.0,  0.00, 0.118), (0.295, 0.505, 0.072), bevel=0.012)
    b.box("gunmetal", (0.0, -0.225, 0.145), (0.185, 0.145, 0.095), bevel=0.010)
    b.box("charcoal", (0.0, -0.292, 0.138), (0.125, 0.032, 0.064))

    # Forward compact single-barrel gun mount facing north (+Y).
    b.box("gunmetal", (0.0, 0.210, 0.135), (0.175, 0.140, 0.098), bevel=0.010)
    b.cyl("rustic_copper",  (0.0, 0.265, 0.135), (0.0, 0.325, 0.135), 0.060, 10, r2=0.052)
    b.cyl("iron",     (0.0, 0.320, 0.135), (0.0, 0.362, 0.135), 0.044, 8)
    b.cyl("rustic_steel",    (0.0, 0.355, 0.135), (0.0, 0.455, 0.135), 0.028, 8, r2=0.025)
    b.cyl("black",    (0.0, 0.448, 0.135), (0.0, 0.464, 0.135), 0.020, 8)

    # Compact dark slatted cylindrical waist (Factorio bronze-brown horizontal ribs).
    b.cyl("black", (0.0, 0.0, 0.115), (0.0, 0.0, 0.345), 0.205, 14)
    for z_rib, mat_rib, r_rib in (
        (0.165, "rustic_copper", 0.244),
        (0.228, "jacket",  0.254),
        (0.292, "rustic_copper", 0.242),
    ):
        b.cyl(mat_rib, (0.0, 0.0, z_rib - 0.017), (0.0, 0.0, z_rib + 0.017), r_rib, 14, r2=r_rib - 0.006)

    # Wide smooth weathered brushed-steel dome overhanging the waist, with subtle rust-tinted rim & crown collar.
    dome_prof = [
        (0.262, -0.022),
        (0.302,  0.000),
        (0.298,  0.036),
        (0.268,  0.095),
        (0.214,  0.156),
        (0.138,  0.204),
        (0.056,  0.228),
        (0.000,  0.236),
    ]
    def _dome_mat(band):
        if band == 0:
            return "rustic_copper"   # dark bronze underside lip bevel
        if band == 1:
            return "jacket"    # warm weathered steel-rust lower rim edge
        if band == 6:
            return "rust_smooth"     # subtle rust-tinted crown halo around dorsal fin
        return "rustic_steel"         # broad smooth weathered brushed-steel dome

    _smooth_lathe(b, "rustic_steel", (0.0, 0.0, 0.338), dome_prof, segs=18, cap_bot=True, mat_fn=_dome_mat)

    # Thick dark vertical dorsal fin / gun-mount spine anchored at rear (-Y) of the dome.
    # Matches the chunky beveled wedge rising from dome center back past the aft rim.
    fin_pts = [
        (-0.042, -0.270, 0.440),
        (-0.036, -0.250, 0.610),
        (-0.032, -0.155, 0.635),
        (-0.036, -0.015, 0.545),
        (-0.042,  0.030, 0.480),
        (-0.044, -0.135, 0.425),
    ]
    fin_r = [(abs(x) * (0.85 if i in (1, 2) else 1.0), y, z) for i, (x, y, z) in enumerate(fin_pts)]
    fin_l = [(-x, y, z) for x, y, z in fin_r]
    b.face("gunmetal", fin_l[::-1])
    b.face("gunmetal", fin_r)
    for i in range(len(fin_l)):
        j = (i + 1) % len(fin_l)
        edge_mat = "iron" if i in (0, 2, 3) else "charcoal"
        b.face(edge_mat, [fin_l[i], fin_r[i], fin_r[j], fin_l[j]])

    # Subtle rounded warm rust/bronze socket collar where the dorsal fin meets the dome.
    b.box("rust_smooth", (0.0, -0.125, 0.520), (0.104, 0.215, 0.024), bevel=0.008, rot=(0.24, 0.0, 0.0))

    # Two muted blue-grey side cheek brackets + bronze pivot bosses + delicate cyan beacon rods.
    for sx in (-1.0, 1.0):
        # Rounded vertical side cheek bracket flanking the slatted waist.
        b.box("fulgora_blue", (sx * 0.240, -0.015, 0.232), (0.052, 0.140, 0.172), bevel=0.014)
        b.cyl("rustic_copper", (sx * 0.235, -0.015, 0.242), (sx * 0.295, -0.015, 0.242), 0.046, 8, r2=0.038)
        b.cyl("iron",    (sx * 0.275, -0.015, 0.242), (sx * 0.302, -0.015, 0.242), 0.024, 6)
        # Delicate thin dark rod angling downward-outward to tiny bright cyan beacon ball.
        mount = (sx * 0.285, -0.015, 0.238)
        tip = (sx * 0.435, -0.028, 0.125)
        b.cyl("black", mount, tip, 0.012, 5)
        _orb(b, "cyan", tip, 0.033, segs=6, rings=3)

    return m


# ---------------------------------------------------------------------------
# 2. Distractor Combat Robot (1x1, budget <= 1,500)
# Real Factorio 2.1 sprite: wide low octagonal dome in muted weathered grey-olive/bronze,
# 32 facet rivets (4 per facet), sunken open 8-blade top fan well,
# 3 short stubby bronze-collared laser nozzles (dark bore tips) + 3 tiny cyan sensor stalks.
# ---------------------------------------------------------------------------

def build_distractor():
    m = Model("distractor")
    b = m.body

    # Low grounded dark octagonal hover skirt tucked cleanly beneath the wide dome (z=0.00..0.18).
    phase = pi / 8.0
    b.cyl("black",    (0.0, 0.0, 0.00), (0.0, 0.0, 0.08), 0.235, 8, r2=0.285)
    b.cyl("rustic_copper",  (0.0, 0.0, 0.07), (0.0, 0.0, 0.17), 0.280, 8, r2=0.355)

    # Wide low chamfered octagonal dome in muted weathered bronze/grey-olive (NO bright yellow!).
    hull_rings = [
        _ring_xy(0.0, 0.0, 0.140, 0.365, 8, phase=phase),
        _ring_xy(0.0, 0.0, 0.195, 0.422, 8, phase=phase),
        _ring_xy(0.0, 0.0, 0.315, 0.376, 8, phase=phase),
        _ring_xy(0.0, 0.0, 0.425, 0.268, 8, phase=phase),
    ]
    _loft_rings(b, "rustic_copper",    hull_rings[:2], cap_bot=True, cap_top=False, bot_mat="black")
    _loft_rings(b, "tarnish",    hull_rings[1:3], cap_bot=False, cap_top=False)
    _loft_rings(b, "tank_steel", hull_rings[2:4], cap_bot=False, cap_top=False)

    # 32 crisp domed steel rivets (2 lower + 2 upper per octagonal facet, matching the sprite grid!).
    for i in range(8):
        a0 = phase + tau * i / 8.0
        a1 = phase + tau * (i + 1) / 8.0
        amid = 0.5 * (a0 + a1)
        ca, sa = cos(amid), sin(amid)
        tx, ty = -sa, ca
        # Lower slope rivets (on tarnish band between z=0.195 r=0.422 and z=0.315 r=0.376).
        n_lo = unit((ca * 0.93, sa * 0.93, 0.36))
        for off in (-0.072, 0.072):
            p = (0.380 * ca + off * tx, 0.380 * sa + off * ty, 0.244)
            _rivet_domed(b, "rustic_steel", p, n_lo, r=0.028, h=0.022, segs=5)
        # Upper slope rivets (on tank_steel band between z=0.315 r=0.376 and z=0.425 r=0.268).
        n_hi = unit((ca * 0.72, sa * 0.72, 0.69))
        for off in (-0.056, 0.056):
            p = (0.307 * ca + off * tx, 0.307 * sa + off * ty, 0.365)
            _rivet_domed(b, "rustic_steel", p, n_hi, r=0.026, h=0.020, segs=5)

    # Large sunken octagonal open top fan/rotor well with crisp thin pale-tan lip rim.
    lip_outer_bot = _ring_xy(0.0, 0.0, 0.420, 0.272, 8, phase=phase)
    lip_outer_top = _ring_xy(0.0, 0.0, 0.474, 0.254, 8, phase=phase)
    lip_inner_top = _ring_xy(0.0, 0.0, 0.474, 0.205, 8, phase=phase)
    lip_inner_bot = _ring_xy(0.0, 0.0, 0.390, 0.200, 8, phase=phase)
    _loft_rings(b, "rustic_enamel", [lip_outer_bot, lip_outer_top, lip_inner_top], cap_bot=False, cap_top=False)
    _loft_rings(b, "rubber",        [lip_inner_top, lip_inner_bot], cap_bot=False, cap_top=False)
    # Pitch-black deep rotor floor inside well.
    b.face("rubber", lip_inner_bot[::-1])
    b.face("rubber", _ring_xy(0.0, 0.0, 0.394, 0.198, 8, phase=phase))

    # Central bronze hub dome + 8 thin radial bronze turbine blades inside the open well.
    hub_prof = [(0.054, 0.00), (0.052, 0.040), (0.036, 0.068), (0.000, 0.078)]
    _smooth_lathe(b, "rustic_brass", (0.0, 0.0, 0.395), hub_prof, segs=8, cap_bot=False)
    for i in range(8):
        a = tau * i / 8.0
        ca, sa = cos(a), sin(a)
        b.beam("rustic_brass", (0.044 * ca, 0.044 * sa, 0.426), (0.194 * ca, 0.194 * sa, 0.424),
               0.026, 0.013, up=unit((-sa * 0.35, ca * 0.35, 0.94)))

    # 3 short stubby downward-angled laser nozzle barrels (north +Y at 90°, plus 210° and 330°).
    # Ribbed double-bronze collar + short steel-grey muzzle + dark hollow bore tip (NOT red!).
    for deg in (90.0, 210.0, 330.0):
        a = deg * pi / 180.0
        ca, sa = cos(a), sin(a)
        p0 = (0.335 * ca, 0.335 * sa, 0.185)
        p1 = (0.395 * ca, 0.395 * sa, 0.165)
        p2 = (0.455 * ca, 0.455 * sa, 0.145)
        p3 = (0.545 * ca, 0.545 * sa, 0.115)
        b.cyl("iron",       p0, p3, 0.034, 8)
        b.cyl("rustic_copper",    add(p0, (0.012 * ca, 0.012 * sa, -0.004)), p1, 0.064, 8)
        b.cyl("rustic_copper",    add(p1, (0.022 * ca, 0.022 * sa, -0.008)),
              add(p2, (0.010 * ca, 0.010 * sa, -0.003)), 0.056, 8)
        b.cyl("tank_steel", p2, p3, 0.038, 8, r2=0.032)
        b.cyl("rubber",     add(p3, (-0.010 * ca, -0.010 * sa, 0.003)),
              add(p3, (0.012 * ca, 0.012 * sa, -0.004)), 0.024, 6)

    # 3 tiny delicate cyan sensor bead stalks alternating cleanly between the laser barrels.
    for deg in (30.0, 150.0, 270.0):
        a = deg * pi / 180.0
        ca, sa = cos(a), sin(a)
        p0 = (0.355 * ca, 0.355 * sa, 0.180)
        p1 = (0.495 * ca, 0.495 * sa, 0.118)
        b.cyl("black", p0, p1, 0.011, 5)
        _orb(b, "cyan", p1, 0.028, segs=6, rings=3)

    return m


# ---------------------------------------------------------------------------
# 3. Destroyer Combat Robot (1x1, overhang 0.6, budget <= 1,500)
# Real Factorio 2.1 sprite: clean smooth riveted brushed-steel hemisphere dome,
# 3 prominent raised dark meridian seam ridges flanked by round steel rivets,
# warm tan/brass crown cap in a recessed well, clean bronze lower waist (NO red stripe!),
# 4 short stubby conical emitter pods + hanging red-tipped tail probe.
# ---------------------------------------------------------------------------

def build_destroyer():
    m = Model("destroyer")
    b = m.body

    # Grounded dark compact base collar + subtle red under-glow ring beneath belly (z=0.00..0.18).
    b.cyl("black",      (0.0, 0.0, 0.00), (0.0, 0.0, 0.065), 0.140, 10, r2=0.175)
    b.cyl("signal_red", (0.0, 0.0, 0.090), (0.0, 0.0, 0.135), 0.182, 10, r2=0.205)
    b.cyl("iron",       (0.0, 0.0, 0.125), (0.0, 0.0, 0.215), 0.220, 12, r2=0.320)

    # Clean smooth lower bronze waist band (NO red painted stripe, NO blue band!).
    orb_center = (0.0, 0.0, 0.375)
    waist_prof = [
        (0.285, -0.185),
        (0.362, -0.118),
        (0.398, -0.048),
        (0.398,  0.006),
        (0.365,  0.015),
    ]
    _smooth_lathe(b, "rustic_brass", orb_center, waist_prof, segs=14, cap_bot=False)

    # Smooth brushed-steel hemisphere dome with open recessed crown well at top.
    dome_prof = [
        (0.382, -0.002),
        (0.386,  0.060),
        (0.364,  0.145),
        (0.312,  0.228),
        (0.236,  0.295),
        (0.168,  0.328),
    ]
    _smooth_lathe(b, "rustic_steel", orb_center, dome_prof, segs=14, cap_bot=False)

    # Dark recessed crown well ring + warm tan/brass rounded mushroom cap on fluted collar.
    b.cyl("rubber",       (0.0, 0.0, 0.650), (0.0, 0.0, 0.706), 0.180, 10)
    b.cyl("rustic_brass",        (0.0, 0.0, 0.688), (0.0, 0.0, 0.736), 0.130, 6, r2=0.122)
    cap_prof = [
        (0.124, 0.000),
        (0.128, 0.025),
        (0.106, 0.056),
        (0.062, 0.076),
        (0.000, 0.084),
    ]
    _smooth_lathe(b, "rustic_enamel", (0.0, 0.0, 0.728), cap_prof, segs=10, cap_bot=False)

    # 3 prominent dark raised meridian seam ridges at 120° (270° south + 30° + 150°),
    # each flanked by pairs of large round steel rivets with subtle rust/oxide washers.
    for deg in (30.0, 150.0, 270.0):
        a = deg * pi / 180.0
        _rib_arc(b, "black", orb_center, 0.360, 0.398, a, 0.01, 1.16, width=0.030, steps=4)
        for side_deg in (-16.0, 16.0):
            ra = (deg + side_deg) * pi / 180.0
            ca, sa = cos(ra), sin(ra)
            for phi in (0.18, 0.50, 0.80):
                cp, sp = cos(phi), sin(phi)
                nrm = (cp * ca, cp * sa, sp)
                p_base = (0.382 * cp * ca, 0.382 * cp * sa, orb_center[2] + 0.382 * sp)
                _rivet_domed(b, "rust_smooth", p_base, nrm, r=0.038, h=0.005, segs=5)
                _rivet_domed(b, "rustic_steel", add(p_base, mul(nrm, 0.006)), nrm, r=0.029, h=0.026, segs=5)

    # 4 short stubby conical underslung emitter pods at cardinal 0°/90°/180°/270°.
    # Wide bronze collar + dark stepped sleeve + short stubby steel/tan cone + dark scorched tip with red dot.
    for deg in (0.0, 90.0, 180.0, 270.0):
        a = deg * pi / 180.0
        ca, sa = cos(a), sin(a)
        p0 = (0.340 * ca, 0.340 * sa, 0.315)
        p1 = (0.415 * ca, 0.415 * sa, 0.285)
        p2 = (0.470 * ca, 0.470 * sa, 0.262)
        p3 = (0.578 * ca, 0.578 * sa, 0.215)
        p4 = (0.608 * ca, 0.608 * sa, 0.202)
        d = unit(sub(p4, p0))
        b.cyl("rustic_copper",    p0, p1, 0.102, 8, r2=0.094)
        b.cyl("iron",       p1, p2, 0.072, 8, r2=0.068)
        b.cyl("tank_steel", p2, p3, 0.056, 7, r2=0.034)
        b.cyl("black",      add(p3, mul(d, -0.012)), p4, 0.033, 6, r2=0.024)
        _orb(b, "signal_red", add(p4, mul(d, 0.006)), 0.016, segs=5, rings=2)

    # Signature vertical-aft hanging tail probe rod with glowing red bead tip.
    b.cyl("black", (0.0, -0.06, 0.195), (0.0, -0.145, 0.042), 0.014, 5)
    _orb(b, "signal_red", (0.0, -0.145, 0.038), 0.036, segs=6, rings=2)

    return m


# ---------------------------------------------------------------------------
# 4. Capture Robot (2x2, overhang 1.0, centre 0.4, sink 1.6, budget <= 4,500)
# Real Factorio 2.1 sprite: weathered sage/grey armored bio-injector pod with
# square-chamfered riveted base, exposed internal orange gears, angled twin-strut
# mechanical jaw frame, thick pale ribbed cylindrical bellows head, twin tall rear
# bio-tanks (sight window + port), notched gear turret dome, thick dark hoses, and
# ALL 8 exact anim_cable..anim_cable.007 nodes preserved at placeholder pivots.
# ---------------------------------------------------------------------------

def _build_capture_cable(part, pivot, mid_pt, end_pt):
    """Build one hanging braided capture cable anchored cleanly at `pivot`."""
    part.cyl("iron", add(pivot, (0.0, 0.0, 0.045)), add(pivot, (0.0, 0.0, -0.050)), 0.044, 5)
    ctrl = (
        0.5 * (pivot[0] + mid_pt[0]),
        0.5 * (pivot[1] + mid_pt[1]) + 0.03 * (mid_pt[1] - pivot[1]),
        pivot[2] - 0.34,
    )
    upper = _bezier_quad(pivot, ctrl, mid_pt, 2)
    lower_ctrl = (
        mid_pt[0] + 0.10 * (mid_pt[0] - pivot[0]),
        mid_pt[1] + 0.10 * (mid_pt[1] - pivot[1]),
        0.5 * (mid_pt[2] + end_pt[2]),
    )
    lower = _bezier_quad(mid_pt, lower_ctrl, (end_pt[0], end_pt[1], end_pt[2] + 0.045), 2)[1:]
    pts = upper + lower
    part.pipe("hose_brown", pts, 0.022, 5)
    d_mid = unit(sub(pts[2], pts[1]))
    part.cyl("iron", add(pts[2], mul(d_mid, -0.035)), add(pts[2], mul(d_mid, 0.035)), 0.034, 5)
    d_end = unit(sub(end_pt, pts[-1]))
    part.cyl("rustic_steel",   add(end_pt, mul(d_end, -0.14)), add(end_pt, mul(d_end, -0.055)), 0.034, 5)
    part.cyl("rustic_copper", add(end_pt, mul(d_end, -0.058)), end_pt, 0.028, 5, r2=0.015)


def build_capture_robot():
    m = Model("capture-robot")
    b = m.body

    # 1. Square-chamfered riveted lower armored base block (z = 0.00..0.52, front +Y).
    base_r0 = [
        (-0.46, -0.78, 0.02), ( 0.46, -0.78, 0.02),
        ( 0.56, -0.56, 0.02), ( 0.56,  0.54, 0.02),
        ( 0.40,  0.76, 0.02), (-0.40,  0.76, 0.02),
        (-0.56,  0.54, 0.02), (-0.56, -0.56, 0.02),
    ]
    base_r1 = [(x, y, 0.46) for x, y, _ in base_r0]
    _loft_rings(b, "grey", [base_r0, base_r1], cap_bot=True, cap_top=True, bot_mat="charcoal", top_mat="iron")

    # Lower protruding armored front bumper chin & side corner bumper plates.
    b.box("rustic_copper", (0.0, 0.72, 0.08), (0.66, 0.22, 0.16))
    b.box("grey",    (0.0, 0.76, 0.30), (0.76, 0.16, 0.34), bevel=0.018)
    # Front plate rivet grid (2x3 dark iron rivets on front sage bumper).
    for rx in (-0.11, 0.11):
        for rz in (0.20, 0.30, 0.40):
            _rivet_domed(b, "iron", (rx, 0.840, rz), Y, r=0.020, h=0.016, segs=4)
    for sx in (-1.0, 1.0):
        # Chamfered lower corner armor bumper panels with corner rivets.
        b.box("rustic_enamel", (sx * 0.555, 0.34, 0.34), (0.08, 0.38, 0.26))
        b.box("verdigris",     (sx * 0.555, 0.34, 0.14), (0.08, 0.44, 0.18))
        # Heavy side axle hub drums flanking lower chassis.
        b.cyl("tank_steel", (sx * 0.54, 0.32, 0.20), (sx * 0.65, 0.32, 0.20), 0.115, 8)
        b.cyl("iron",       (sx * 0.62, 0.32, 0.20), (sx * 0.67, 0.32, 0.20), 0.068, 6)
        b.cyl("black",      (sx * 0.66, 0.32, 0.20), (sx * 0.675, 0.32, 0.20), 0.032, 6)
        # Side corner rivets on front-side armor plate.
        for ry in (0.20, 0.46):
            for rz in (0.27, 0.41):
                _rivet_domed(b, "iron", (sx * 0.596, ry, rz), (sx, 0.0, 0.0), r=0.017, h=0.014, segs=4)

    # Cable mounting bosses seated flush inside the lower base at every exact anim_cable pivot.
    for _, piv in CAPTURE_CABLE_PIVOTS:
        b.cyl("iron", (piv[0], piv[1], piv[2] - 0.015), (piv[0], piv[1], piv[2] + 0.095), 0.062, 5)

    # 2. Dark recessed mechanical bay + exposed internal orange/ochre gears + arched side pipes.
    b.box("charcoal", (0.0, 0.16, 0.58), (0.86, 0.72, 0.36))
    for sx in (-1.0, 1.0):
        # Twin interlocking orange/ochre gears clearly visible inside both open side bays!
        _gear_wheel(b, "rustic_copper", (sx * 0.44, 0.12, 0.51), X, 0.098, 0.138, 0.068, teeth=6)
        _gear_wheel(b, "rustic_yellow",  (sx * 0.45, 0.33, 0.49), X, 0.086, 0.118, 0.062, teeth=6, phase=0.25)
        # Thick arched pale grey-steel manifold pipe framing top of open bay & curving down into mid tank.
        curved_pipe(
            b, "rustic_steel",
            [
                (sx * 0.46,  0.46, 0.58),
                (sx * 0.50,  0.22, 0.76),
                (sx * 0.52, -0.16, 0.76),
                (sx * 0.54, -0.16, 0.58),
            ],
            r=0.105, n=7, bend_r=0.14, bend_steps=2, flange_mat="iron", flanges=False,
        )
        # Rounded steel elbow shoulder cap crowning each mid-side tank.
        _orb(b, "rustic_steel", (sx * 0.54, -0.16, 0.66), 0.165, segs=7, rings=3)

    # 3. Mid-side vertical sage-green armored tanks (left & right).
    for sx in (-1.0, 1.0):
        tx, ty = sx * 0.54, -0.16
        b.cyl("grey",      (tx, ty, 0.04), (tx, ty, 0.66), 0.195, 8)
        b.cyl("iron",      (tx, ty, 0.06), (tx, ty, 0.13), 0.212, 8)
        b.cyl("verdigris", (tx, ty, 0.46), (tx, ty, 0.54), 0.212, 8)
        b.cyl("iron",      (tx, ty, 0.58), (tx, ty, 0.64), 0.208, 8)
        # Dark horizontal mounting bracket strap behind mid-side tank.
        b.box("iron", (sx * 0.50, -0.35, 0.80), (0.16, 0.26, 0.14))

    # 4. Twin tall rear vertical cylindrical bio-tanks (-Y south rear signature from ref-south!).
    for sx in (-1.0, 1.0):
        rx, ry = sx * 0.34, -0.58
        b.cyl("grey",      (rx, ry, 0.04), (rx, ry, 0.90), 0.268, 10)
        b.cyl("verdigris", (rx, ry, 0.06), (rx, ry, 0.16), 0.284, 10)
        b.cyl("iron",      (rx, ry, 0.15), (rx, ry, 0.20), 0.288, 10)
        b.cyl("iron",      (rx, ry, 0.82), (rx, ry, 0.90), 0.282, 10)
        # Stepped domed pale-steel tank cap with orange pressure collar.
        b.cyl("rustic_enamel",    (rx, ry, 0.89), (rx, ry, 0.96), 0.238, 8, r2=0.190)
        b.cyl("rustic_copper",    (rx, ry, 0.95), (rx, ry, 1.00), 0.125, 6, r2=0.105)
        b.cyl("rustic_steel",     (rx, ry, 0.99), (rx, ry, 1.03), 0.088, 6, r2=0.055)
        if sx > 0:
            # Right rear tank: recessed teal bio-fluid sight window framed in bronze/iron.
            b.box("rustic_copper", (rx + 0.06, ry - 0.238, 0.50), (0.28, 0.070, 0.42), rot=(0.0, 0.0, -0.22))
            b.box("teal",    (rx + 0.07, ry - 0.258, 0.50), (0.22, 0.052, 0.35), rot=(0.0, 0.0, -0.22))
        else:
            # Left rear tank: signature dark circular recessed port bezel.
            b.cyl("iron",  (rx - 0.05, ry - 0.235, 0.66), (rx - 0.07, ry - 0.278, 0.66), 0.082, 8)
            b.cyl("black", (rx - 0.06, ry - 0.255, 0.66), (rx - 0.08, ry - 0.286, 0.66), 0.060, 8)

    # Rear center vertical spine bracket & small downward injector spout between the twin rear tanks.
    b.box("iron",     (0.0, -0.66, 0.62), (0.18, 0.22, 0.42))
    b.cyl("rustic_copper",  (0.0, -0.78, 0.54), (0.0, -0.88, 0.54), 0.052, 6)
    b.cyl("iron",     (0.0, -0.86, 0.54), (0.0, -0.86, 0.30), 0.032, 6, r2=0.018)

    # 5. Rear notched circular gear-collar turret dome (perched above the twin rear tanks).
    tx, ty = 0.0, -0.44
    b.cyl("black",      (tx, ty, 0.88), (tx, ty, 1.12), 0.330, 10)
    b.cyl("tank_steel", (tx, ty, 0.90), (tx, ty, 1.00), 0.375, 10, r2=0.355)
    b.cyl("iron",       (tx, ty, 1.08), (tx, ty, 1.18), 0.295, 10, r2=0.255)
    for i in range(8):
        a = tau * i / 8.0
        ca, sa = cos(a), sin(a)
        b.box("rustic_enamel", (tx + 0.325 * ca, ty + 0.325 * sa, 1.02), (0.072, 0.095, 0.145),
              rot=(0.0, 0.0, a))
    # Rear smooth rounded steel elbow cap sweeping forward into the bellows cylinder.
    _orb(b, "rustic_steel", (0.0, -0.32, 1.29), 0.268, segs=8, rings=4)

    # 6. Thick pale weathered grey-steel ribbed cylindrical bellows capture chamber on top!
    bellows_prof = []
    n_ribs = 5
    y_len = 0.60
    for i in range(n_ribs):
        z0 = -0.5 * y_len + y_len * i / n_ribs
        zm = -0.5 * y_len + y_len * (i + 0.5) / n_ribs
        bellows_prof.append((0.295, z0))
        bellows_prof.append((0.352, zm - 0.020))
        bellows_prof.append((0.352, zm + 0.020))
    bellows_prof.append((0.295, 0.5 * y_len))
    _smooth_lathe(b, "rustic_enamel", (0.0, 0.04, 1.32), bellows_prof, segs=12,
                  axis=unit((0.0, 1.0, -0.06)), cap_bot=True, cap_top=True)

    # Front rounded head cap with narrow warm-orange band collar cheeks (matches ref-north/east/3q!).
    b.cyl("rustic_steel",  (0.0, 0.33, 1.30), (0.0, 0.45, 1.29), 0.265, 8, r2=0.225)
    b.box("rustic_enamel", (0.0, 0.44, 1.29), (0.28, 0.18, 0.30), bevel=0.024)
    for sx in (-1.0, 1.0):
        b.box("rustic_copper", (sx * 0.185, 0.40, 1.29), (0.11, 0.18, 0.26))

    # 7. Heavy angled front/upper twin-strut mechanical jaw / clamping arm frame!
    # Upper horizontal hinge axle & cheek clevis arms connecting head cap to angled jaw beams.
    b.cyl("iron", ( -0.31, 0.52, 1.26), (0.31, 0.52, 1.26), 0.056, 6)
    for sx in (-1.0, 1.0):
        b.beam("rustic_enamel", (sx * 0.27, 0.32, 1.28), (sx * 0.27, 0.54, 1.26), 0.088, 0.105, up=Z)
        b.cyl("rustic_steel",   (sx * 0.22, 0.52, 1.26), (sx * 0.33, 0.52, 1.26), 0.082, 6)
        # Heavy angled twin jaw beams sweeping down-forward onto front riveted bumper.
        b.beam("rustic_enamel", (sx * 0.24, 0.52, 1.24), (sx * 0.24, 0.88, 0.58), 0.092, 0.108, up=X)
        # Lower diagonal bronze/rust tension linkage strut bracing jaw to mid frame.
        b.beam("rustic_copper", (sx * 0.31, 0.16, 0.92), (sx * 0.31, 0.66, 0.54), 0.052, 0.088, up=X)
        b.cyl("iron", (sx * 0.27, 0.16, 0.92), (sx * 0.35, 0.16, 0.92), 0.056, 6)
        b.cyl("iron", (sx * 0.27, 0.66, 0.54), (sx * 0.35, 0.66, 0.54), 0.052, 6)

    # Front U-shaped grabber bumper bar + central slotted piston clamp plate.
    b.box("rustic_enamel",        (0.0, 0.88, 0.58), (0.58, 0.11, 0.10))
    b.beam("rustic_enamel",       (0.0, 0.54, 1.12), (0.0, 0.82, 0.64), 0.175, 0.125, up=X)
    b.box("charcoal",      (0.0, 0.75, 0.78), (0.075, 0.14, 0.22), rot=(0.56, 0.0, 0.0))
    b.box("rustic_enamel", (0.0, 0.58, 0.96), (0.36, 0.18, 0.22), rot=(0.58, 0.0, 0.0))

    # 8. Thick curved dark/rust braided cables looping along both sides!
    for sx in (-1.0, 1.0):
        # Upper heavy loop sweeping from bellows shoulder snugly down into the rear tank wall.
        curved_pipe(
            b, "rubber",
            [
                (sx * 0.31, -0.06, 1.18),
                (sx * 0.60, -0.22, 1.02),
                (sx * 0.66, -0.44, 0.76),
                (sx * 0.48, -0.58, 0.54),
            ],
            r=0.056, n=6, bend_r=0.14, bend_steps=2, flange_mat="iron", flanges=False,
        )
        # Lower heavy braided hose wrapping under the mid-side tank toward chassis front.
        curved_pipe(
            b, "hose_brown",
            [
                (sx * 0.56,  0.14, 0.14),
                (sx * 0.70, -0.06, 0.18),
                (sx * 0.68, -0.34, 0.28),
                (sx * 0.52, -0.50, 0.52),
            ],
            r=0.048, n=5, bend_r=0.12, bend_steps=1, flange_mat="iron", flanges=False,
        )

    # 9. CRITICAL: All 8 articulated cable nodes with motion=None at EXACT placeholder pivots!
    for (name, piv), (mid_pt, end_pt) in zip(CAPTURE_CABLE_PIVOTS, CAPTURE_CABLE_TARGETS):
        cable = m.part(name, pivot=piv, axis=Z, motion=None)
        _build_capture_cable(cable, piv, mid_pt, end_pt)

    return m


# ---------------------------------------------------------------------------
# Public Builders & Validation
# ---------------------------------------------------------------------------

BUILDERS = {
    "defender": build_defender,
    "distractor": build_distractor,
    "destroyer": build_destroyer,
    "capture-robot": build_capture_robot,
}


def _model_stats(model):
    tris = 0
    swatches = set()
    for p in model.parts:
        for key, (verts, inds) in p.groups.items():
            tris += len(inds) // 3
            for i in range(0, len(inds), 3):
                a, b, c = [verts[k][0] for k in inds[i:i + 3]]
                n = cross(sub(b, a), sub(c, a))
                assert dot(n, n) > 1e-20, f"Degenerate triangle in {model.name}/{p.name}: {a}, {b}, {c}"
            for xyz, nrm, uv in verts:
                assert abs(dot(nrm, nrm) - 1.0) < 1e-5, f"Non-unit normal in {model.name}/{p.name}: {nrm}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"UV out of [0,1] in {model.name}/{p.name}: {uv}"
                swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
    assert len(swatches) <= 16, f"{model.name} uses {len(swatches)} swatches (> 16 atlas limit)"
    return tris, len(swatches)


def validate():
    """Build all 4 models, assert triangle/geometry/swatch/node invariants, and return report dict."""
    report = {}
    for name, fn in BUILDERS.items():
        model = fn()
        part_names = [p.name for p in model.parts]
        assert len(part_names) == len(set(part_names)), f"Duplicate part names in {name}: {part_names}"
        tris, swatch_count = _model_stats(model)
        budget = BUDGETS[name]
        assert tris <= budget, f"{name} exceeds budget: {tris} > {budget}"
        entry = {
            "triangles": tris,
            "budget": budget,
            "swatches": swatch_count,
            "parts": part_names,
        }
        if name == "capture-robot":
            by_name = {p.name: p for p in model.parts}
            nodes = {}
            for cname, expected in CAPTURE_CABLE_PIVOTS:
                assert cname in by_name, f"Missing capture-robot node {cname}"
                p = by_name[cname]
                assert p.motion is None, f"{cname} must have motion=None"
                err = max(abs(a - b) for a, b in zip(p.pivot, expected))
                assert err < 5e-7, f"{cname} pivot mismatch: {p.pivot} vs {expected}"
                nodes[cname] = list(p.pivot)
            entry["cable_nodes"] = nodes
        report[name] = entry
    return report


def export_all(out_dir):
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        model = fn()
        model.save(out / f"{name}.glb")


if __name__ == "__main__":
    import json
    import sys

    out_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2] / "model-packs/foundry"
    rep = validate()
    export_all(out_dir)
    print(json.dumps(rep, indent=2))
