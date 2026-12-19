"""Batch 007 — Infrastructure & Fluid Logistics generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models (8 GLBs) in Z-up tile space (+X east, +Y north, +Z up):
  - substation     (2x2, blue transformer block, 4-leg pylon & exact POLE_POINTS)
  - beacon         (3x3, octagonal pit packed with copper hoses, cables & ribbed mast)
  - roboport       (4x4, grey/ochre octagonal chassis, sunken round hatch & 4 blue arms)
  - storage-tank   (3x3, weathered bronze-rust drum, conical lid, 4 Zenith ports)
  - offshore-pump  (4 dirs, slotted twin barrels, exposed gears, yellow intake collar & 1 Zenith port)
"""
from math import cos, pi, radians, sin, tau

from fittings import coupling
from forge import Model, O, Z, add, mul, rotate, sub, unit
from mechanisms import check_gear_mesh, curved_pipe, gear_wheel
from power_grid import (
    _bellows_hose,
    _insulator_at,
    _lerp,
    _uv_sphere,
)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _rot_pt(pt, facing):
    """Rotate Z-up point clockwise by facing * 90 deg (0=N, 1=E, 2=S, 3=W)."""
    x, y, z = pt
    if facing == 0:
        return (x, y, z)
    if facing == 1:
        return (y, -x, z)
    if facing == 2:
        return (-x, -y, z)
    return (-y, x, z)


def _rot_vec(v, facing):
    return _rot_pt(v, facing)


def _octagon(rx, ry, chamfer, cx=0.0, cy=0.0):
    return [
        (cx + rx, cy - ry + chamfer),
        (cx + rx, cy + ry - chamfer),
        (cx + rx - chamfer, cy + ry),
        (cx - rx + chamfer, cy + ry),
        (cx - rx, cy + ry - chamfer),
        (cx - rx, cy - ry + chamfer),
        (cx - rx + chamfer, cy - ry),
        (cx + rx - chamfer, cy - ry),
    ]


# ---------------------------------------------------------------------------
# 1. Substation (2x2)
# ---------------------------------------------------------------------------

def build_substation():
    """Factorio 2.1 HR substation: slate-blue transformer block + 4-leg tower + POLE_POINTS."""
    m = Model("substation", seconds=2.0)
    b = m.body
    P = {
        "fx": 0.808, "fyf": 0.93, "fyb": 0.864,
        "kx": 0.824, "ky": 1.005, "kz": 1.10,
        "tfw": 0.355, "tfd": 0.39, "thw": 0.2565, "thd": 0.1855,
        "zf": 2.168, "zt": 3.668, "tmid": 0.40,
        "leg": 0.079, "tleg": 0.090, "tbrace": 0.036, "arm_z": -0.099,
        "post": 0.1975, "strut": 0.6625,
        "wire_w": (0.0, 0.0, 4.316),
        "wire_r": (0.688, 0.0, 4.083),
        "wire_g": (-0.656, 0.0, 4.130),
    }

    # Transformer chassis sitting inside corner legs (fulgora_blue + cap_steel + dark grille).
    b.box("fulgora_blue", (0.015, -0.01, 0.36), (1.56, 1.32, 0.64), bevel=0.04)
    b.box("fulgora_blue", (0.015, 0.09, 0.82), (1.52, 1.08, 0.44), bevel=0.04)
    b.box("charcoal", (0.015, -0.76, 0.30), (1.38, 0.20, 0.48), bevel=0.025)
    # Recessed dark front louvered panel + small control box on south face.
    b.box("iron", (0.31, -0.86, 0.26), (0.42, 0.08, 0.30), bevel=0.015)
    for kz in range(3):
        b.box("rustic_steel", (-0.28, -0.86, 0.18 + kz * 0.10), (0.44, 0.05, 0.04))

    # Three stepped horizontal cylindrical transformer coils on top with dark straps.
    for i, (cy, cz) in enumerate(((-0.42, 0.94), (-0.15, 1.15), (0.14, 1.34))):
        w_cyl = 1.32 - 0.10 * i
        b.cyl("rustic_blue", (-w_cyl * 0.5 + 0.02, cy, cz), (w_cyl * 0.5 + 0.02, cy, cz), 0.19, 14)
        b.cyl("iron", (-0.24, cy, cz), (0.24, cy, cz), 0.202, 14)
    b.box("fulgora_blue", (0.015, 0.25, 1.14), (1.26, 0.60, 0.54), bevel=0.04)

    # West horizontal oil expansion drums & circular end cap matching substation.png.
    for wx, wy0, wy1, wz in ((-0.62, -0.58, 0.25, 0.30), (-0.75, -0.72, 0.25, 0.66)):
        b.cyl("rustic_blue", (wx, wy0, wz), (wx, wy1, wz), 0.165, 12)
        b.cyl("charcoal", (wx, wy0 - 0.03, wz), (wx, wy0 + 0.02, wz), 0.12, 10)
    b.cyl("iron", (-0.64, -0.06, 1.12), (-0.52, -0.06, 1.12), 0.19, 12)

    # NW angled fan intake shroud housing spinning CoolerFan + NE finned cooler cabinet.
    b.cyl("iron", (-0.52, 0.06, 1.32), (-0.38, -0.10, 1.46), 0.22, 12)
    fan_piv = (-0.49, 0.02, 1.36)
    fan_ax = unit((-0.14, 0.16, -0.14))
    fan_p = m.part("CoolerFan", pivot=fan_piv, axis=fan_ax, motion=lambda t: (O, 3 * tau * t))
    fan_p.cyl("charcoal", fan_piv, add(fan_piv, mul(fan_ax, 0.04)), 0.05, 8)
    for k in range(6):
        ang = k * tau / 6
        b_dir = (0.0, cos(ang), sin(ang))
        tip = add(fan_piv, (0.03 * cos(ang), 0.15 * sin(ang), 0.15 * cos(ang)))
        fan_p.beam("rustic_steel", fan_piv, tip, 0.045, 0.015)

    # NE finned radiator housing & white junction block.
    b.box("iron", (0.64, 0.34, 1.02), (0.44, 0.72, 0.54), bevel=0.03)
    for k in range(5):
        b.box("rustic_steel", (0.90, 0.06 + k * 0.14, 1.12), (0.08, 0.06, 0.24))
    b.box("rustic_enamel", (0.58, 0.04, 1.30), (0.14, 0.18, 0.10), bevel=0.01)
    # SE vertical drum.
    b.cyl("rustic_blue", (0.83, -0.28, 0.34), (0.83, -0.28, 0.78), 0.155, 12)

    # Corner leaning steel frame legs & 2-bay tapered lattice tower (pylon_steel).
    mat = "pylon_steel"
    feet = [(P["fx"], P["fyb"]), (-P["fx"], P["fyb"]), (-P["fx"], -P["fyf"]), (P["fx"], -P["fyf"])]
    zf, zt = P["zf"], P["zt"]
    foot = [(sx * P["tfw"], sy * P["tfd"]) for sx, sy in ((1, 1), (-1, 1), (-1, -1), (1, -1))]
    head = [(sx * P["thw"], sy * P["thd"]) for sx, sy in ((1, 1), (-1, 1), (-1, -1), (1, -1))]
    for (fx, fy), (tx, ty) in zip(feet, foot):
        b.box("charcoal", (fx, fy, 0.04), (0.18, 0.18, 0.08))
        if fy < 0:
            b.beam(mat, (fx, fy, 0.04), (tx, ty, zf), P["leg"], P["leg"], up=(1, 1, 0))
        else:
            knee = (fx * P["kx"], fy * P["ky"], P["kz"])
            b.beam(mat, (fx, fy, 0.04), knee, P["leg"], P["leg"], up=(1, 1, 0))
            b.beam(mat, knee, (tx, ty, zf), P["leg"], P["leg"], up=(1, 1, 0))
    b.beam(mat, (*feet[3], 0.08), (*feet[0], 0.08), 0.07, 0.07)

    zm = zf + (zt - zf) * P["tmid"]
    mid = [_lerp(f, h, P["tmid"]) for f, h in zip(foot, head)]
    rings = [(foot, zf), (mid, zm), (head, zt)]
    for i in range(4):
        for (ra, z0), (rb, z1) in zip(rings, rings[1:]):
            b.beam(mat, (*ra[i], z0), (*rb[i], z1), P["tleg"], P["tleg"], up=(1, 1, 0))
    for (ra, z0), (rb, z1) in zip(rings, rings[1:]):
        for i in range(4):
            j = (i + 1) % 4
            if 14 & (1 << i):
                b.beam(mat, (*ra[i], z0), (*rb[j], z1), P["tbrace"], P["tbrace"])
                b.beam(mat, (*ra[j], z0), (*rb[i], z1), P["tbrace"], P["tbrace"])
    for ring_pts, zr in rings:
        for i in range(4):
            b.beam(mat, (*ring_pts[i], zr), (*ring_pts[(i + 1) % 4], zr), P["tbrace"], P["tbrace"])

    # Shallow V crossarm, underside struts & exact ceramic insulators at POLE_POINTS.
    za = zt + P["arm_z"]
    for sx, kind in ((1, "wire_r"), (-1, "wire_g")):
        wx, wy, wz = P[kind]
        b.beam(mat, (0.0, 0.0, za), (wx, wy, wz - 0.17), 0.06, 0.06)
        zp = wz - 0.15 - P["post"]
        b.beam(mat, (wx, wy, wz - 0.15), (wx, wy, zp), 0.05, 0.05)
        hw = P["thw"] + (P["tfw"] - P["thw"]) * P["strut"] / (zt - zf)
        b.beam(mat, (wx, wy, zp), (sx * hw, 0.0, zt - P["strut"]), 0.05, 0.05)
        _insulator_at(b, P[kind])
    wx, wy, wz = P["wire_w"]
    b.beam(mat, (0.0, 0.0, zt), (wx, wy, wz - 0.15), 0.06, 0.06)
    _insulator_at(b, P["wire_w"])

    # Colorful Factorio substation feeder cables (orange/green/red) running up frame & tower.
    for cmat, ox in (("rustic_copper", 0.04), ("rustic_green", 0.0), ("rustic_red", -0.04)):
        curved_pipe(b, cmat, [
            (0.82, -0.22 + ox, 0.68),
            (0.56, 0.02 + ox, 1.24),
            (0.28 + ox, 0.08, 1.48),
            (0.26 + ox, 0.06, 2.35),
            (0.18 + ox, 0.02, 3.25),
        ], 0.024, n=6, bend_r=0.10, flanges=False)

    # Wind-swaying draped under-arm jumper harness (wire endpoints remain fixed).
    sway_p = m.part("HeadJumpers", pivot=(0.0, 0.0, za), axis=(0, 1, 0),
                    motion=lambda t: (O, radians(20.0) * sin(tau * t)))
    curved_pipe(sway_p, "rustic_red", [(0.18, -0.04, za), (0.44, -0.13, za - 0.24), (0.65, -0.04, za)],
                0.024, n=6, bend_r=0.10, flanges=False)
    curved_pipe(sway_p, "rustic_green", [(-0.18, -0.04, za), (-0.42, -0.13, za - 0.24), (-0.62, -0.04, za)],
                0.024, n=6, bend_r=0.10, flanges=False)
    curved_pipe(sway_p, "rustic_copper", [(0.0, -0.05, zt + 0.10), (-0.06, -0.16, zt - 0.30), (0.02, -0.05, za - 0.45)],
                0.024, n=6, bend_r=0.10, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 2. Beacon (3x3)
# ---------------------------------------------------------------------------

def build_beacon():
    """Factorio 2.1 HR beacon: octagonal pit packed with copper hoses, cables & ribbed mast."""
    m = Model("beacon", seconds=2.4)
    b = m.body

    # Low asymmetric octagonal steel frame matching beacon-bottom.png.
    w, front, back, cf, cb = 1.38, 1.40, 1.34, 0.28, 0.56
    ring = [
        (w, -front + cf), (w, back - cb), (w - cb, back), (-w + cb, back),
        (-w, back - cb), (-w, -front + cf), (-w + cf, -front), (w - cf, -front),
    ]
    b.prism("black", [(x * 0.88, y * 0.88, 0.0) for x, y in ring], (0, 0, 0.10))
    for i in range(8):
        p0, p1 = ring[i], ring[(i + 1) % 8]
        ia = (p0[0] * 0.84, p0[1] * 0.84)
        ib = (p1[0] * 0.84, p1[1] * 0.84)
        b.prism("rustic_steel", [(*p0, 0.0), (*p1, 0.0), (*ib, 0.0), (*ia, 0.0)], (0, 0, 0.32))
        # Raised corner block + center rivet bolt.
        bx, by = p0[0] * 0.94, p0[1] * 0.94
        b.box("collar", (bx, by, 0.21), (0.26, 0.26, 0.42), bevel=0.03)
        b.cyl("iron", (bx, by, 0.42), (bx, by, 0.46), 0.036, 6)
        # Mid-wall riveted reinforcement plate.
        mx, my = (p0[0] + p1[0]) * 0.47, (p0[1] + p1[1]) * 0.47
        b.box("collar", (mx, my, 0.33), (0.34, 0.14, 0.04))

    # Four cardinal side terminal clamps.
    for cx, cy, sx_b, sy_b in (
        (0.0, -1.32, 0.44, 0.20), (0.0, 1.24, 0.44, 0.20),
        (1.32, 0.0, 0.20, 0.44), (-1.32, 0.0, 0.20, 0.44),
    ):
        b.box("collar", (cx, cy, 0.18), (sx_b, sy_b, 0.36), bevel=0.025)
        b.box("charcoal", (cx, cy, 0.18), (sx_b * 0.72, sy_b * 0.72, 0.22))

    # Dense pit packing: 8 swirling corrugated brown-copper hoses + 4 tan wire bundles + 5 red cables.
    for k in range(8):
        a0 = k * tau / 8 + (0.14 if k % 2 else -0.12)
        swirl = 0.85 + 0.45 * ((k * 3) % 4) / 3.0
        r_out = 1.02 + 0.14 * (k % 3) * 0.5
        rad = 0.135 if k % 2 == 0 else 0.115
        pts = []
        for s in range(7):
            t = s / 6.0
            rr = 0.24 + (r_out - 0.24) * t
            ang = a0 + swirl * t
            zz = 0.30 + 0.28 * sin(pi * min(t, 0.85) / 0.85) - (0.12 if s == 6 else 0.0)
            pts.append((rr * cos(ang), rr * sin(ang), max(zz, rad + 0.08)))
        _bellows_hose(b, "hose_brown", pts, rad, segs=8, amp=0.14)

    for k in range(4):
        a0 = (k + 0.3) * tau / 4
        for j in range(3):
            off = (j - 1.0) * 0.045
            curved_pipe(b, "tarnish", [
                ((0.30 + off) * cos(a0 + off), (0.30 + off) * sin(a0 + off), 0.42),
                (0.72 * cos(a0 + 0.36 + off), 0.72 * sin(a0 + 0.36 + off), 0.46),
                (1.10 * cos(a0 + 0.55 + off), 1.10 * sin(a0 + 0.55 + off), 0.22),
            ], 0.018, n=5, bend_r=0.12, flanges=False)

    for a0, r_out in ((2.35, 1.36), (3.60, 1.36), (5.55, 1.32), (0.65, 1.26), (1.65, 1.22)):
        curved_pipe(b, "hose_crimson", [
            (0.58 * cos(a0), 0.58 * sin(a0), 0.38),
            (1.10 * cos(a0 + 0.10), 1.10 * sin(a0 + 0.10), 0.52),
            (r_out * cos(a0 + 0.22), r_out * sin(a0 + 0.22), 0.28),
            (r_out * cos(a0 + 0.35), r_out * sin(a0 + 0.35), 0.08),
        ], 0.036, n=6, bend_r=0.10, flanges=False)

    # Central steel hub pedestal + 8 arched downward spider fins (beacon-top.png).
    b.cyl("iron", (0.0, 0.0, 0.10), (0.0, 0.0, 0.72), 0.24, 14)
    b.cyl("rustic_steel", (0.0, 0.0, 0.84), (0.0, 0.0, 1.04), 0.17, 14)
    for k in range(8):
        a = (k + 0.5) * tau / 8
        ca, sa = cos(a), sin(a)
        curved_pipe(b, "collar", [
            (0.11 * ca, 0.11 * sa, 0.96),
            (0.34 * ca, 0.34 * sa, 0.88),
            (0.52 * ca, 0.52 * sa, 0.58),
            (0.58 * ca, 0.58 * sa, 0.28),
        ], 0.025, n=5, bend_r=0.06, flanges=False)
        b.beam("rustic_steel", (0.50 * ca, 0.50 * sa, 0.58), (0.58 * ca, 0.58 * sa, 0.24), 0.075, 0.02, up=(ca, sa, 0))

    # Subtle recessed cyan core collar inside dark iron hood under the 8 spider fins.
    b.cyl("iron", (0.0, 0.0, 0.66), (0.0, 0.0, 0.86), 0.245, 14)
    ring_p = m.part("BeaconRing", pivot=(0.0, 0.0, 0.60), axis=Z,
                    motion=lambda t: (O, -2 * tau * t))
    ring_p.ring("cyan", (0.0, 0.0, 0.56), (0.0, 0.0, 0.65), 0.22, 0.16, 12)

    # Rotating upper ribbed mast stack + subtle vertical pulse.
    mast_piv = (0.0, 0.0, 1.02)
    mast_p = m.part("BeaconMast", pivot=mast_piv, axis=Z,
                    motion=lambda t: ((0.0, 0.0, 0.04 * sin(tau * t)), tau * t))
    mast_p.cyl("rustic_steel", (0.0, 0.0, 1.02), (0.0, 0.0, 2.48), 0.052, 8, r2=0.022)
    for k in range(12):
        z_d = 1.12 + k * 1.04 / 12
        rr = 0.135 - 0.075 * k / 12
        mast_p.cyl("collar", (0.0, 0.0, z_d), (0.0, 0.0, z_d + 0.036), rr, 10)
    mast_p.cyl("cyan", (0.0, 0.0, 2.28), (0.0, 0.0, 2.40), 0.042, 8)
    curved_pipe(b, "rustic_red", [(0.08, -0.06, 0.55), (0.14, -0.08, 0.96), (0.07, -0.06, 1.18)],
                0.020, n=6, bend_r=0.05, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 3. Roboport (4x4)
# ---------------------------------------------------------------------------

def build_roboport():
    """Factorio 2.1 HR roboport: octagonal grey/ochre body, round hatch doors & 4 blue arms."""
    m = Model("roboport", seconds=3.0)
    b = m.body

    # Octagonal steel base + weathered ochre bands matching roboport-base.png.
    base_oct = _octagon(1.32, 1.50, 0.45)
    body_oct = _octagon(1.22, 1.42, 0.42, 0.0, -0.12)
    band_oct = _octagon(1.24, 1.44, 0.42, 0.0, -0.12)
    b.prism("charcoal", [(*pt, 0.0) for pt in base_oct], (0, 0, 0.12))
    b.prism("tarnish", [(*pt, 0.12) for pt in body_oct], (0, 0, 1.04))
    b.prism("rustic_yellow", [(*pt, 0.12) for pt in band_oct], (0, 0, 0.18))
    for i in range(8):
        ia, ib = band_oct[i], band_oct[(i + 1) % 8]
        b.face("rustic_yellow", [(*ia, 0.94), (*ib, 0.94), (*ib, 1.16), (*ia, 1.16)])

    # Sloped octagonal shoulder frustum + ochre collar up to round top hatch.
    hatch_y, hatch_z = -0.05, 1.85
    top_oct = _octagon(0.85, 0.85, 0.28, 0.0, hatch_y)
    for i in range(8):
        j = (i + 1) % 8
        b.face("tarnish", [(*body_oct[i], 1.16), (*body_oct[j], 1.16),
                           (*top_oct[j], hatch_z - 0.16), (*top_oct[i], hatch_z - 0.16)])
        b.face("rustic_yellow", [(*top_oct[i], hatch_z - 0.16), (*top_oct[j], hatch_z - 0.16),
                                (*top_oct[j], hatch_z), (*top_oct[i], hatch_z)])
    # Annular ochre deck around the r=0.60 open circular pit so the dark bay shows cleanly.
    pit_oct = _octagon(0.60, 0.60, 0.20, 0.0, hatch_y)
    for i in range(8):
        j = (i + 1) % 8
        b.face("rustic_yellow", [(*top_oct[i], hatch_z), (*top_oct[j], hatch_z),
                                (*pit_oct[j], hatch_z), (*pit_oct[i], hatch_z)])

    # Riveted steel shoulder panels on front face.
    for px in (-0.52, 0.46):
        b.box("rustic_steel", (px, -1.04, 1.40), (0.48, 0.07, 0.36), bevel=0.015)

    # Prominent round bolted brass-ochre landing hatch bezel & deep dark launch pit.
    b.ring("rustic_brass", (0.0, hatch_y, hatch_z - 0.02), (0.0, hatch_y, hatch_z + 0.10), 0.78, 0.60, 24)
    for k in range(18):
        a = k * tau / 18
        b.cyl("rustic_steel", (0.69 * cos(a), hatch_y + 0.64 * sin(a), hatch_z + 0.10),
              (0.69 * cos(a), hatch_y + 0.64 * sin(a), hatch_z + 0.13), 0.018, 6)
    b.cyl("black", (0.0, hatch_y, hatch_z - 0.25), (0.0, hatch_y, hatch_z - 0.05), 0.60, 22)

    # Animated sliding split hatch doors recessed inside the bolted bezel pit.
    for dname, sign in (("DoorNorth", 1.0), ("DoorSouth", -1.0)):
        piv = (0.0, hatch_y, hatch_z - 0.02)
        dp = m.part(dname, pivot=piv, axis=Z,
                    motion=lambda t, s=sign: ((0.0, s * 0.26 * (0.5 - 0.5 * cos(tau * t)), 0.0), 0.0))
        arc_pts = [(0.56 * cos(radians(k * 15 if sign > 0 else 180 + k * 15)),
                    hatch_y + 0.54 * sin(radians(k * 15 if sign > 0 else 180 + k * 15)),
                    hatch_z - 0.04)
                   for k in range(13)]
        dp.prism("iron", arc_pts, (0, 0, 0.035))
        for k in range(3):
            a = radians((30 if sign > 0 else 210) + k * 60)
            dp.beam("charcoal", (0.0, hatch_y, hatch_z - 0.005),
                    (0.52 * cos(a), hatch_y + 0.48 * sin(a), hatch_z - 0.005), 0.032, 0.015)

    # South front machinery bay: SW louvered box, horizontal compressor cylinder & vertical copper tubes.
    b.box("iron", (-0.86, -1.60, 0.42), (0.62, 0.62, 0.84), bevel=0.03)
    b.box("charcoal", (-0.92, -1.92, 0.42), (0.36, 0.04, 0.34))
    for k in range(4):
        b.box("rustic_steel", (-0.92, -1.94, 0.30 + k * 0.08), (0.32, 0.03, 0.03))
    b.cyl("tarnish", (-0.54, -1.60, 0.42), (0.28, -1.60, 0.42), 0.36, 16)
    b.cyl("rustic_yellow", (-0.18, -1.60, 0.42), (-0.08, -1.60, 0.42), 0.385, 16)
    for cx in (-0.48, -0.34):
        curved_pipe(b, "rustic_copper", [(cx, -1.36, 1.18), (cx, -1.72, 0.96), (cx, -1.86, 0.22)],
                    0.04, n=6, bend_r=0.10, flanges=False)
    for cx, ex in ((0.12, 0.25), (0.32, 0.40)):
        curved_pipe(b, "rustic_copper", [(cx, -1.28, 1.10), (cx, -1.52, 1.04), (ex, -1.52, 0.88)],
                    0.038, n=6, bend_r=0.08, flanges=False)

    # Rear lattice antenna mast, radiator cabinet & vent stacks matching roboport-base.png.
    mcx, mcy = -0.65, 1.12
    mlegs = [(sx * 0.18, sy * 0.16) for sx in (-1, 1) for sy in (-1, 1)]
    for lx, ly in mlegs:
        b.beam("charcoal", (mcx + lx, mcy + ly, 1.60), (mcx + lx * 0.45, mcy + ly * 0.45, 2.42), 0.04, 0.04)
    for z0, z1 in ((1.60, 1.90), (1.90, 2.20), (2.20, 2.42)):
        f0 = 1.0 - 0.55 * (z0 - 1.60) / 0.82
        f1 = 1.0 - 0.55 * (z1 - 1.60) / 0.82
        for i in range(4):
            a_pt, b_pt = mlegs[i], mlegs[(i + 1) % 4]
            b.beam("charcoal", (mcx + a_pt[0] * f0, mcy + a_pt[1] * f0, z0),
                   (mcx + b_pt[0] * f1, mcy + b_pt[1] * f1, z1), 0.025, 0.025)
    radar_piv = (mcx, mcy, 2.52)
    radar_p = m.part("MastBeacon", pivot=radar_piv, axis=Z, motion=lambda t: (O, tau * t))
    radar_p.cyl("iron", (mcx, mcy, 2.42), (mcx, mcy, 2.58), 0.11, 10)
    radar_p.box("rustic_steel", (mcx, mcy, 2.62), (0.24, 0.05, 0.08))
    b.box("iron", (-0.15, 1.15, 1.88), (0.38, 0.28, 0.30), bevel=0.02)
    b.cyl("rustic_steel", (0.35, 1.15, 1.72), (0.35, 1.15, 2.02), 0.11, 10)
    b.cyl("rustic_steel", (0.60, 1.15, 1.70), (0.60, 1.15, 1.94), 0.095, 10)

    # Four iconic folded corner charging-arm trusses (blue channels + white steel A-frames).
    for sx in (-1, 1):
        for y_pos, zt in ((-0.95, 1.20), (0.95, 1.70)):
            root = (sx * 1.12, y_pos, 0.45)
            tip = (sx * 1.56, y_pos + (0.18 if y_pos > 0 else -0.18), zt)
            for dy in (-0.11, 0.11):
                b.beam("fulgora_blue", add(root, (0, dy, 0)), add(tip, (0, dy, 0)), 0.18, 0.04, up=(0, 1, 0))
            b.beam("iron", (sx * 1.15, y_pos, 0.30), (sx * 1.15, y_pos, 1.00), 0.13, 0.10)
            a_top = add(tip, (sx * 0.05, 0.0, 0.30))
            curved_pipe(b, "rustic_steel", [add(tip, (0, -0.13, 0.04)), a_top, add(tip, (0, 0.13, 0.04))],
                        0.022, n=6, bend_r=0.04, flanges=False)
            _uv_sphere(b, "rustic_steel", a_top, 0.048, segs=8, rings=4)
            b.cyl("rustic_steel", a_top, add(a_top, (sx * 0.05, 0.0, 0.18)), 0.012, 5)
            _uv_sphere(b, "rustic_steel", add(tip, (sx * 0.06, 0.0, 0.06)), 0.06, segs=8, rings=4)
            # Hanging tubular charging loop below channel tip.
            b.beam("rustic_steel", add(tip, (0, -0.13, -0.04)), add(tip, (sx * 0.28, -0.13, -0.16)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (0, 0.13, -0.04)), add(tip, (sx * 0.28, 0.13, -0.16)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, -0.13, -0.16)), add(tip, (sx * 0.28, -0.13, -0.68)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, 0.13, -0.16)), add(tip, (sx * 0.28, 0.13, -0.68)), 0.028, 0.028)
            b.beam("rustic_steel", add(tip, (sx * 0.28, -0.13, -0.68)), add(tip, (sx * 0.28, 0.13, -0.68)), 0.028, 0.028)
            curved_pipe(b, "rustic_red", [(sx * 1.20, y_pos + 0.08, 0.70), (sx * 1.44, y_pos + 0.10, 1.28),
                                   add(tip, (0, 0.06, 0))], 0.016, n=5, bend_r=0.06, flanges=False)
            _uv_sphere(b, "arc", add(tip, (sx * 0.12, 0.0, -0.12)), 0.055, segs=8, rings=4)
    return m


# ---------------------------------------------------------------------------
# 4. Storage tank (3x3, 4 Zenith ports)
# ---------------------------------------------------------------------------

def build_storage_tank(profile="zenith"):
    """Factorio 2.1 HR storage tank: bronze-rust drum, shallow lid, breather pipes & 4 ports."""
    m = Model("storage-tank", seconds=2.4)
    b = m.body
    rx, h = 1.32, 1.34

    # Dark ground skirt & weathered grey-bronze cylindrical main drum (NO roof handrail).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.12), rx * 1.02, 28)
    b.cyl("tank_steel", (0.0, 0.0, 0.08), (0.0, 0.0, h), rx, 28)
    for z_ring in (0.18, h - 0.04):
        b.ring("iron", (0.0, 0.0, z_ring - 0.03), (0.0, 0.0, z_ring + 0.03),
               rx * 1.028, rx * 0.99, 28)

    # Planar-UV riveted shallow conical lid (eliminates radial wood-grain streak lines).
    n_lid = 28
    for k in range(n_lid):
        a0, a1 = k * tau / n_lid, (k + 1) * tau / n_lid
        p0 = (rx * cos(a0), rx * sin(a0), h)
        p1 = (rx * cos(a1), rx * sin(a1), h)
        p2 = (0.25 * cos(a1), 0.25 * sin(a1), h + 0.16)
        p3 = (0.25 * cos(a0), 0.25 * sin(a0), h + 0.16)
        uv_q = [(0.5 + q[0] / (2.2 * rx), 0.5 + q[1] / (2.2 * rx)) for q in (p0, p1, p2, p3)]
        b.face("tank_steel", [p0, p1, p2, p3], uv=uv_q)
    for k in range(24):
        a = k * tau / 24
        b.cyl("iron", ((rx - 0.03) * cos(a), (rx - 0.03) * sin(a), h),
              ((rx - 0.03) * cos(a), (rx - 0.03) * sin(a), h + 0.04), 0.022, 6)
    b.cyl("iron", (0.0, 0.0, h + 0.14), (0.0, 0.0, h + 0.24), 0.25, 16)
    b.cyl("rustic_steel", (0.0, 0.0, h + 0.24), (0.0, 0.0, h + 0.30), 0.13, 12)
    for k in range(8):
        a = k * tau / 8
        b.cyl("rustic_steel", (0.20 * cos(a), 0.20 * sin(a), h + 0.24),
              (0.20 * cos(a), 0.20 * sin(a), h + 0.27), 0.018, 6)

    # Factorio's asymmetric top breather pipes connecting central hatch to NW & SE standpipes.
    curved_pipe(b, "rustic_steel", [
        (-0.18, 0.08, h + 0.21), (-0.75, 0.44, h + 0.16), (-1.00, 0.85, h + 0.12), (-1.00, 1.00, 0.92),
    ], 0.036, n=8, bend_r=0.08, flanges=False)
    curved_pipe(b, "rustic_steel", [
        (0.18, 0.06, h + 0.21), (0.72, -0.44, h + 0.12), (1.00, -0.82, h + 0.06), (1.00, -1.00, 0.92),
    ], 0.032, n=8, bend_r=0.08, flanges=False)

    # Riveted south sight-glass gauge window.
    b.box("iron", (0.0, -rx + 0.02, 0.50), (0.42, 0.14, 0.42), bevel=0.02)
    b.box("glass", (0.0, -rx - 0.03, 0.50), (0.28, 0.06, 0.28))

    # NW (-1, +1) and SE (+1, -1) vertical manifold columns + 4 exact Zenith pipe couplings.
    port_defs = [
        ((-1.0, 1.0), ((-1.0, 1.5), (0, 1)), ((-1.5, 1.0), (-1, 0))),
        ((1.0, -1.0), ((1.0, -1.5), (0, -1)), ((1.5, -1.0), (1, 0))),
    ]
    for (cx, cy), p_a, p_b in port_defs:
        b.cyl("iron", (cx, cy, 0.0), (cx, cy, 0.96), 0.26, 14)
        b.cyl("charcoal", (cx, cy, 0.90), (cx, cy, 0.98), 0.285, 14)
        b.cyl("rustic_steel", (cx, cy, 0.96), (cx, cy, 1.12), 0.18, 12)
        for face, normal in (p_a, p_b):
            coupling(b, face, normal, profile, horizontal=bool(normal[0]))
            dx, dy = normal
            b.cyl("iron", (cx, cy, 0.50), (face[0] - dx * 0.22, face[1] - dy * 0.22, 0.50), 0.36, 14)

    # Animated NW & SE corner valve handwheels + top hatch flow indicator vane.
    for vname, (vx, vy), spin in (("NWValve", (-1.0, 1.0), 1), ("SEValve", (1.0, -1.0), -1)):
        vpiv = (vx, vy, 1.18)
        vp = m.part(vname, pivot=vpiv, axis=Z, motion=lambda t, s=spin: (O, s * tau * t))
        vp.ring("rustic_red", add(vpiv, (0, 0, -0.02)), add(vpiv, (0, 0, 0.02)), 0.16, 0.11, 12)
        for k in range(3):
            a = k * tau / 3
            vp.cyl("rustic_steel", vpiv, add(vpiv, (0.14 * cos(a), 0.14 * sin(a), 0.0)), 0.015, 6)
    ind_piv = (0.0, 0.0, h + 0.34)
    ind_p = m.part("TopFlowVane", pivot=ind_piv, axis=Z, motion=lambda t: (O, tau * t))
    ind_p.box("rustic_steel", ind_piv, (0.28, 0.05, 0.04))
    ind_p.cyl("rustic_red", add(ind_piv, (0.12, 0, -0.03)), add(ind_piv, (0.12, 0, 0.04)), 0.03, 6)
    return m


# ---------------------------------------------------------------------------
# 5. Offshore pump (4 directional GLBs, 1 Zenith port)
# ---------------------------------------------------------------------------

def build_offshore_pump(facing=0, profile="zenith"):
    """Factorio 2.1 HR offshore pump (4 dirs): slotted twin barrels, exposed gears & yellow collar."""
    suffix = ("", "-east", "-south", "-west")[facing]
    m = Model("offshore-pump" + suffix, seconds=1.6)
    b = m.body

    def rpt(pt):
        return _rot_pt(pt, facing)

    def rbeam(part, mat, p0, p1, w, d=None):
        part.beam(mat, rpt(p0), rpt(p1), w, d)

    def rcyl(part, mat, p0, p1, rad, n=10, r2=None):
        part.cyl(mat, rpt(p0), rpt(p1), rad, n, r2=r2)

    def rpipe(part, mat, pts, rad, segs=8, amp=0.13):
        _bellows_hose(part, mat, [rpt(q) for q in pts], rad, segs=segs, amp=amp)

    # Exact Zenith pipe outlet at south land tile edge (rotates per directional GLB).
    face = (_rot_pt((0.0, -0.50, 0.0), facing)[0], _rot_pt((0.0, -0.50, 0.0), facing)[1])
    norm_3d = _rot_vec((0.0, -1.0, 0.0), facing)
    normal = (round(norm_3d[0]), round(norm_3d[1]))
    coupling(b, face, normal, profile, horizontal=bool(normal[0]))

    # Outlet collector manifold & ground footpad cleanly behind the -0.50 port plane.
    rcyl(b, "iron", (0.0, -0.34, 0.50), (0.0, 0.06, 0.50), 0.36, 14)
    rcyl(b, "charcoal", (0.0, -0.14, 0.0), (0.0, -0.14, 0.34), 0.28, 10)
    b.box("charcoal", rpt((0.0, 0.58, 0.42)), (0.20 if facing % 2 else 0.16, 0.16 if facing % 2 else 0.86, 0.24))

    # Twin banded pump barrels, exposed slotted piston chambers, side plates & water intake arches.
    n1, n2, mod = 10, 14, 0.024
    c_dist = 0.5 * mod * (n1 + n2)  # 0.288 tile
    check_gear_mesh(n1, n2, mod, c_dist, -7, 5, phase1=pi / n1)
    gear_axis = _rot_vec((1.0, 0.0, 0.0), facing)
    pist_axis = _rot_vec((0.0, 1.0, 0.0), facing)

    for sx in (-1, 1):
        px = sx * 0.27
        # Rear corrugated copper-brown outlet hoses from manifold into cylinder barrels.
        rpipe(b, "hose_brown", [
            (px * 0.65, -0.02, 0.48), (px * 0.92, 0.06, 0.50), (px, 0.16, 0.49)
        ], 0.155, segs=10, amp=0.14)

        # Split dark tarnished steel cylinder housing with open top slot aligned to facing.
        rcyl(b, "tarnish", (px, 0.14, 0.48), (px, 1.12, 0.48), 0.22, 12)
        b.box("black", rpt((px, 0.64, 0.64)),
              (0.44 if facing % 2 else 0.18, 0.18 if facing % 2 else 0.44, 0.16))
        for y_band in (0.18, 0.42, 0.88, 1.10):
            rcyl(b, "iron", (px, y_band - 0.03, 0.48), (px, y_band + 0.03, 0.48), 0.245, 14)

        # Side steel structural apron + angled rusty shoreline stabilizer brace down to z=0.
        b.box("iron", rpt((sx * 0.48, 0.56, 0.42)),
              (0.76 if facing % 2 else 0.08, 0.08 if facing % 2 else 0.76, 0.36))
        rbeam(b, "rust_smooth", (sx * 0.48, 0.86, 0.44), (sx * 0.54, 1.14, 0.02), 0.08, 0.06)

        # Twin corrugated copper-brown intake arches curving down into water through yellow guard.
        rpipe(b, "hose_brown", [
            (px, 1.10, 0.49), (px, 1.32, 0.74), (px, 1.54, 0.52), (px, 1.54, 0.14)
        ], 0.155, segs=10, amp=0.14)
        rcyl(b, "iron", (px, 1.54, 0.02), (px, 1.54, 0.24), 0.19, 12)

        # Signature weathered mustard-yellow curved intake collar rings at water head.
        rcyl(b, "rustic_yellow", (px, 1.52, 0.44), (px, 1.52, 0.60), 0.24, 14)

        # Opposing reciprocating brass-cream pistons visible inside open cylinder top slots.
        sign = 1.0 if sx < 0 else -1.0
        ppiv = rpt((px, 0.64, 0.65))
        pp = m.part(f"Piston_{sx+2}", pivot=ppiv, axis=pist_axis,
                    motion=lambda t, s=sign, ax=pist_axis: (mul(ax, s * 0.11 * sin(tau * t)), 0.0))
        b_size = (0.20, 0.14, 0.09) if facing % 2 else (0.14, 0.20, 0.09)
        pp.box("rustic_brass", ppiv, b_size)
        pp.box("rustic_enamel", add(ppiv, (0, 0, 0.03)), (b_size[0] * 0.82, b_size[1] * 0.82, 0.04))

    # Rounded yellow horseshoe intake shroud wrapping around both water intake sleeves.
    for k in range(7):
        a0 = pi * k / 7
        a1 = pi * (k + 1) / 7
        p0 = (0.50 * cos(a0), 1.48 + 0.24 * sin(a0), 0.52)
        p1 = (0.50 * cos(a1), 1.48 + 0.24 * sin(a1), 0.52)
        rbeam(b, "rustic_yellow", p0, p1, 0.10, 0.14)

    # Exposed outside meshed drive gear pair on West side plate (visible in East/West/North).
    g_a = rpt((-0.55, 0.42, 0.30))
    g_b = rpt((-0.55, 0.42 + c_dist, 0.30))
    ga_p = m.part("DriveGearA", pivot=g_a, axis=gear_axis, motion=lambda t: (O, -7 * tau * t))
    gear_wheel(ga_p, g_a, gear_axis, n1, mod, 0.06, 0.04, spokes=0,
               rim_mat="rustic_steel", face_mat="iron", hub_mat="charcoal", phase=pi / n1)
    gb_p = m.part("DriveGearB", pivot=g_b, axis=gear_axis, motion=lambda t: (O, 5 * tau * t))
    gear_wheel(gb_p, g_b, gear_axis, n2, mod, 0.06, 0.06, spokes=4,
               rim_mat="rustic_steel", face_mat="iron", hub_mat="charcoal")
    return m


def validate_offshore_pump():
    mod, n1, n2 = 0.024, 10, 14
    c_dist = 0.5 * mod * (n1 + n2)
    return {"gear_mesh": check_gear_mesh(n1, n2, mod, c_dist, -7, 5, phase1=pi / n1)}


BUILDERS = {
    "substation": build_substation,
    "beacon": build_beacon,
    "roboport": build_roboport,
    "storage-tank": build_storage_tank,
    "offshore-pump": build_offshore_pump,
}
