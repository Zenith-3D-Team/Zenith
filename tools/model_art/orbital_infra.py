"""Batch 011 — Orbital Hub, Cargo Bay & Rail/Heat Infra generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched entity families (33 GLBs) in Z-up tile space
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - space-platform-hub    (1 GLB, 8x8 command cockpit, NE thruster/cargo pit, SE dish, SW ochre pit)
  - cargo-bay*            (13 GLBs: 4x4 base + 12 modular 2x2 wall/corner/inner connection skirts)
  - rail-signal           (1 GLB, 3-lamp trackside cast-iron signal with anim_lit_green/yellow/red)
  - rail-chain-signal     (1 GLB, caged lantern + relay box with anim_lit_blue/green/red/yellow)
  - heat-pipe*            (17 GLBs: base + 16 autotile shapes with twin copper conductors & hot fins)
"""
from math import atan2, cos, dist, pi, radians, sin, sqrt, tau
from pathlib import Path

from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import curved_pipe, dome
from power_grid import _lerp, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <=16 swatches per GLB)
# ---------------------------------------------------------------------------

def _parabolic_dish(part, mat_face, mat_rim, mat_rib, center, forward, radius=0.86,
                    depth=0.22, n_az=16, n_rad=4):
    """Build a segmented concave parabolic dish facing `forward`."""
    fw = unit(forward)
    u, v = basis(fw)
    rings = []
    for ir in range(n_rad + 1):
        s = ir / n_rad
        r = radius * s
        z_off = depth * (s * s)
        ring = []
        for ia in range(n_az):
            ang = ia * tau / n_az
            radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
            pt = add(center, add(mul(radial, r), mul(fw, z_off)))
            ring.append(pt)
        rings.append(ring)

    # Inner concave face + rear convex shell (offset along -fw).
    back_off = mul(fw, -0.045)
    for ia in range(n_az):
        ib = (ia + 1) % n_az
        # Center triangle fan (ir=0..1)
        part.face(mat_face, [center, rings[1][ia], rings[1][ib]])
        part.face(mat_rim, [add(center, back_off), add(rings[1][ib], back_off), add(rings[1][ia], back_off)])
        for ir in range(1, n_rad):
            a0, b0 = rings[ir][ia], rings[ir][ib]
            a1, b1 = rings[ir + 1][ia], rings[ir + 1][ib]
            part.face(mat_face, [a0, a1, b1, b0])
            part.face(mat_rim, [add(a0, back_off), add(b0, back_off), add(b1, back_off), add(a1, back_off)])
        # Outer rim band.
        f0, f1 = rings[-1][ia], rings[-1][ib]
        part.face(mat_rim, [f0, add(f0, back_off), add(f1, back_off), f1])

    # 8 rear structural radial ribs + central feed boom & receiver tripod.
    for k in range(8):
        ang = k * tau / 8
        radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
        p0 = add(center, add(mul(radial, 0.14), mul(fw, -0.05)))
        p1 = add(center, add(mul(radial, radius * 0.94), mul(fw, depth * 0.85 - 0.05)))
        part.beam(mat_rib, p0, p1, 0.045, 0.055, up=fw)
    boom_tip = add(center, mul(fw, 0.62))
    part.cyl(mat_rib, center, boom_tip, 0.036, 6)
    part.cyl(mat_face, boom_tip, add(boom_tip, mul(fw, 0.08)), 0.058, 8)
    for k in range(3):
        ang = k * tau / 3 + 0.35
        radial = add(mul(u, cos(ang)), mul(v, sin(ang)))
        leg_base = add(center, add(mul(radial, radius * 0.72), mul(fw, depth * 0.52)))
        part.cyl(mat_rib, leg_base, add(center, mul(fw, 0.52)), 0.018, 5)


def _pit_interior(p, cx, cy, r_in, r_out, z_floor, z_rim, rim_mat, segs=22):
    """Deep cargo/thruster shaft pit with beveled rim, dark wall panels & copper conduit rings."""
    # Outer drum + beveled upper rim collar + inner steel lip.
    p.ring("gunmetal", (cx, cy, z_floor), (cx, cy, z_rim - 0.16), r_out, r_in + 0.04, segs)
    p.ring(rim_mat, (cx, cy, z_rim - 0.16), (cx, cy, z_rim), r_out + 0.02, r_in, segs)
    p.ring("rustic_steel", (cx, cy, z_rim - 0.12), (cx, cy, z_rim + 0.015), r_in + 0.04, r_in - 0.03, segs)
    p.cyl("charcoal", (cx, cy, z_floor), (cx, cy, z_floor + 0.04), r_in + 0.02, segs)

    # Vertical structural ribs & copper thermal conduit rings lining the inside pit wall.
    rib_count = 10
    for k in range(rib_count):
        ang = (k + 0.5) * tau / rib_count
        rx = cx + (r_in - 0.04) * cos(ang)
        ry = cy + (r_in - 0.04) * sin(ang)
        p.box("iron", (rx, ry, (z_floor + z_rim) * 0.5 - 0.04),
              (0.07, 0.14, z_rim - z_floor - 0.16), rot=(0, 0, ang))
    # Horizontal copper conduit rings inside pit.
    ring_heights = [z_floor + (z_rim - z_floor) * f for f in (0.34, 0.62, 0.82)] if (z_rim - z_floor) > 1.5 else [
        z_floor + (z_rim - z_floor) * f for f in (0.40, 0.72)
    ]
    for zr in ring_heights:
        p.ring("rustic_copper", (cx, cy, zr - 0.028), (cx, cy, zr + 0.028), r_in - 0.04, r_in - 0.11, 18)
    # Vertical copper riser conduits dropping down the pit interior.
    for k in range(6):
        ang = radians(25 + k * 58)
        px = cx + (r_in - 0.08) * cos(ang)
        py = cy + (r_in - 0.08) * sin(ang)
        p.cyl("rustic_copper", (px, py, z_floor + 0.08), (px, py, z_rim - 0.18), 0.032, 6)


def _louver_box(p, mat_body, mat_slat, center, size, slats=4, face="-y"):
    """Machinery housing with recessed horizontal cooling louver slats."""
    cx, cy, cz = center
    sx, sy, sz = size
    p.box(mat_body, center, size, bevel=min(0.03, min(size) * 0.12))
    for k in range(slats):
        z = cz - sz * 0.30 + k * (sz * 0.60 / max(1, slats - 1))
        if face == "-y":
            p.box(mat_slat, (cx, cy - sy * 0.505, z), (sx * 0.76, 0.02, sz * 0.09))
        elif face == "+x":
            p.box(mat_slat, (cx + sx * 0.505, cy, z), (0.02, sy * 0.76, sz * 0.09))
        elif face == "-x":
            p.box(mat_slat, (cx - sx * 0.505, cy, z), (0.02, sy * 0.76, sz * 0.09))


# ---------------------------------------------------------------------------
# 1. Space Platform Hub (8x8)
# ---------------------------------------------------------------------------

def build_space_platform_hub():
    """Factorio 2.1 HR space-platform-hub: NW cockpit, NE pit, SE dish, SW ochre cargo pit."""
    m = Model("space-platform-hub", seconds=2.0)
    b = m.body

    # 15 swatches <= 16 page limit:
    # enamel, ceramic, charcoal, iron, steel, gunmetal, ochre_smooth, copper, oxide,
    # glass, fulgora_blue, hazard, arc, lime, signal_red

    # Ground plinth deck sitting cleanly at z=0.0..0.14 inside ~7.35x7.10 footprint.
    b.box("charcoal", (0.08, 0.02, 0.07), (7.16, 6.96, 0.14), bevel=0.04)
    b.box("iron", (0.08, 0.02, 0.14), (6.92, 6.72, 0.04))

    # -----------------------------------------------------------------------
    # NW Quadrant: Elevated Command Cockpit Bridge & Dual Antennas
    # -----------------------------------------------------------------------
    # Lower machinery pedestal & flanking west wing.
    _louver_box(b, "gunmetal", "charcoal", (-1.92, 2.15, 0.92), (1.98, 2.32, 1.56), slats=4, face="-y")
    b.box("fulgora_blue", (-2.05, 0.98, 0.65), (0.64, 0.10, 0.68), bevel=0.015)
    for lx in (-2.58, -1.26):
        b.cyl("iron", (lx, 0.92, 0.14), (lx, 0.92, 1.68), 0.085, 8)
    _louver_box(b, "gunmetal", "charcoal", (-3.22, 1.72, 1.10), (0.72, 2.65, 1.92), slats=5, face="-x")
    b.box("rustic_enamel", (-3.32, 0.02, 0.72), (0.58, 1.05, 1.16), bevel=0.04)
    b.cyl("iron", (-3.35, -0.02, 1.38), (-3.35, -0.02, 1.76), 0.18, 10)
    curved_pipe(b, "gunmetal", [(-3.18, 0.45, 1.02), (-2.80, 0.68, 0.98), (-2.48, 0.90, 0.56)],
                0.065, n=6, bend_r=0.10, flanges=False)

    # Tapered aerospace command cockpit cabin (z=1.68..3.10).
    cockpit_base = [
        (-2.88, 1.25, 1.68), (-1.02, 1.25, 1.68), (-0.92, 1.55, 1.68),
        (-0.92, 3.22, 1.68), (-1.18, 3.44, 1.68), (-2.68, 3.44, 1.68), (-2.88, 3.18, 1.68),
    ]
    b.prism("rustic_enamel", cockpit_base, (0.0, 0.0, 1.16))
    b.box("rustic_enamel", (-1.92, 2.38, 2.98), (1.68, 1.92, 0.28), bevel=0.08)
    # Forward sloped panoramic windshield + west side windows + roof skylights.
    b.box("glass", (-1.95, 1.24, 2.30), (1.56, 0.08, 0.72), rot=(0.14, 0.0, 0.0))
    for mx in (-2.38, -1.95, -1.52):
        b.box("rustic_steel", (mx, 1.21, 2.30), (0.05, 0.07, 0.74), rot=(0.14, 0.0, 0.0))
    b.box("rustic_steel", (-1.95, 1.20, 1.92), (1.62, 0.08, 0.06))
    b.box("rustic_steel", (-1.95, 1.26, 2.68), (1.62, 0.08, 0.06))
    for wy in (1.78, 2.72):
        b.box("glass", (-2.89, wy, 2.30), (0.06, 0.68, 0.62))
    # Roof skylight glass bays & ochre structural trim rail.
    for sx0, sx1, sy0, sy1 in ((-2.48, -1.96, 2.48, 3.16), (-1.84, -1.32, 2.48, 3.16),
                               (-2.48, -1.96, 1.68, 2.30)):
        b.box("glass", ((sx0 + sx1) * 0.5, (sy0 + sy1) * 0.5, 3.12), (sx1 - sx0, sy1 - sy0, 0.04))
        b.box("rustic_steel", ((sx0 + sx1) * 0.5, sy0 - 0.02, 3.13), (sx1 - sx0 + 0.06, 0.04, 0.05))
    b.box("rustic_yellow", (-2.62, 2.38, 3.14), (0.14, 1.56, 0.08))
    b.box("rustic_yellow", (-2.94, 2.18, 2.12), (0.18, 0.58, 0.68), bevel=0.02)

    # Cockpit SE sensor drum + dual tall roof antennas (matching ~5.45 max height).
    b.cyl("rustic_steel", (-1.45, 1.26, 2.02), (-1.45, 1.02, 2.02), 0.28, 12)
    b.cyl("fulgora_blue", (-1.45, 1.02, 2.02), (-1.45, 0.96, 2.02), 0.16, 10)
    b.cyl("rustic_enamel", (-1.80, 2.26, 3.12), (-1.80, 2.26, 3.68), 0.095, 8)
    b.cyl("rustic_steel", (-1.80, 2.26, 3.68), (-1.80, 2.26, 5.44), 0.026, 6, r2=0.012)
    b.cyl("iron", (-2.04, 2.48, 3.12), (-2.04, 2.48, 3.52), 0.075, 8)
    b.cyl("rustic_steel", (-2.04, 2.48, 3.52), (-2.04, 2.48, 4.52), 0.020, 6, r2=0.010)
    b.box("rustic_steel", (-1.92, 2.37, 3.85), (0.34, 0.03, 0.03))
    curved_pipe(b, "rustic_copper", [(-1.62, 2.22, 3.14), (-1.42, 1.92, 3.04), (-0.98, 1.54, 2.52), (-0.88, 1.22, 1.75)],
                0.028, n=6, bend_r=0.08, flanges=False)

    # -----------------------------------------------------------------------
    # NE Quadrant: Deep Recessed Thruster/Cargo Pit & Upper Hatch
    # -----------------------------------------------------------------------
    ux, uy, uz = 1.22, 1.52, 2.74
    _pit_interior(b, ux, uy, 1.42, 1.88, 0.14, uz, "rust_smooth", segs=24)
    for ang_deg in (30, 95, 155, 295, 345):
        ra = radians(ang_deg)
        b.box("iron", (ux + 1.90 * cos(ra), uy + 1.90 * sin(ra), uz - 0.34),
              (0.24, 0.28, 0.66), bevel=0.025, rot=(0, 0, ra))
        b.box("rustic_steel", (ux + 1.98 * cos(ra), uy + 1.98 * sin(ra), uz - 0.22),
              (0.06, 0.15, 0.28), rot=(0, 0, ra))
    # Prominent NE corner ochre bracket fins (iconic silhouette from ref-north.png).
    for bx, by, bz in ((2.78, 3.24, 3.04), (3.38, 2.52, 2.68)):
        b.box("iron", (bx, by, bz * 0.48), (0.42, 0.38, bz - 0.32), bevel=0.03)
        b.box("rustic_yellow", (bx, by, bz - 0.18), (0.46, 0.42, 0.42), bevel=0.04)
        b.cyl("charcoal", (bx, by - 0.22, bz - 0.18), (bx, by - 0.25, bz - 0.18), 0.08, 8)
    _louver_box(b, "rustic_enamel", "charcoal", (3.24, 1.38, 1.14), (0.86, 2.95, 1.98), slats=6, face="+x")

    # Central rounded cowl/latch intake housing between NE and SW pits.
    b.box("rustic_enamel", (0.42, -0.18, 1.72), (0.88, 0.92, 0.72), bevel=0.08, rot=(0.25, 0.0, 0.65))
    b.cyl("charcoal", (0.20, -0.45, 1.66), (0.10, -0.58, 1.56), 0.16, 10)
    b.box("rustic_yellow", (0.12, -0.78, 1.14), (0.52, 0.42, 0.34), bevel=0.03)

    # HubUpperLid (rigid hinged lid, mapped to anim_lid_hub_upper via pack_fragment.json).
    ne = unit((1.0, 1.0, 0.0))
    lid_r = 1.52
    hinge_u = (ux + lid_r * ne[0], uy + lid_r * ne[1], uz + 0.06)
    upper_lid = m.part("HubUpperLid", pivot=hinge_u)
    upper_lid.cyl("rustic_enamel", (ux, uy, uz), (ux, uy, uz + 0.10), lid_r, 24)
    upper_lid.cyl("rustic_steel", (ux, uy, uz + 0.10), (ux, uy, uz + 0.15), 0.94, 18)
    for a0 in (128, 282):
        # Blue painted sector plates on the circular upper hatch lid.
        for k in range(5):
            r_in, r_out = 1.10, 1.46
            t0, t1 = radians(a0 + 72 * k / 5), radians(a0 + 72 * (k + 1) / 5)
            upper_lid.face("fulgora_blue", [
                (ux + r_in * cos(t0), uy + r_in * sin(t0), uz + 0.115),
                (ux + r_out * cos(t0), uy + r_out * sin(t0), uz + 0.115),
                (ux + r_out * cos(t1), uy + r_out * sin(t1), uz + 0.115),
                (ux + r_in * cos(t1), uy + r_in * sin(t1), uz + 0.115),
            ])
    for off in (-0.42, 0.42):
        perp = (-ne[1], ne[0], 0.0)
        c_rib = add((ux, uy, uz + 0.15), mul(perp, off))
        upper_lid.box("iron", c_rib, (0.16, 2.48, 0.06), bevel=0.015, rot=(0, 0, -radians(45)))
        # Hydraulic actuator strut to NE hinge.
        ha = add(hinge_u, add(mul(ne, -0.62), add(mul(perp, off * 0.72), (0.0, 0.0, 0.14))))
        hb = add(hinge_u, add(mul(ne, -0.10), add(mul(perp, off * 0.72), (0.0, 0.0, 0.18))))
        upper_lid.cyl("rustic_steel", ha, hb, 0.045, 6)
    upper_lid.box("rust_smooth", add(hinge_u, add(mul(ne, -0.12), (0.0, 0.0, 0.08))),
                  (0.52, 0.24, 0.18), bevel=0.025, rot=(0, 0, -radians(45)))

    # -----------------------------------------------------------------------
    # SW Quadrant: Ochre-Accented Circular Cargo Hatch Pit & Split Trapdoors
    # -----------------------------------------------------------------------
    lx, ly, lz = -1.65, -1.72, 1.18
    _pit_interior(b, lx, ly, 1.34, 1.84, 0.14, lz, "rustic_enamel", segs=24)
    # Four iconic ochre clamp/hinge housings gripping the SW collar.
    for ang_deg, w_cl in ((180, 0.46), (90, 0.42), (0, 0.40), (235, 0.44)):
        ra = radians(ang_deg)
        b.box("rustic_yellow", (lx + 1.66 * cos(ra), ly + 1.66 * sin(ra), lz - 0.06),
              (0.42, w_cl, 0.34), bevel=0.03, rot=(0, 0, ra))
        b.box("charcoal", (lx + 1.66 * cos(ra), ly + 1.66 * sin(ra), lz + 0.115),
              (0.18, w_cl * 0.65, 0.02), rot=(0, 0, ra))
    # Radial seam dividers & perimeter bolts on the cream collar.
    for k in range(12):
        ang = k * tau / 12
        b.box("iron", (lx + 1.60 * cos(ang), ly + 1.60 * sin(ang), lz + 0.008),
              (0.46, 0.025, 0.014), rot=(0, 0, ang))
    for k in range(16):
        ang = (k + 0.5) * tau / 16
        b.cyl("rustic_steel", (lx + 1.72 * cos(ang), ly + 1.72 * sin(ang), lz),
              (lx + 1.72 * cos(ang), ly + 1.72 * sin(ang), lz + 0.025), 0.024, 5)

    # Split lower trapdoor halves (HubLowerLidNE & HubLowerLidSW).
    lid_r_lo = 1.30
    zl0, zl1 = 1.04, 1.11
    for part_name, dir_vec, ang_off in (
        ("HubLowerLidNE", ne, -90.0),
        ("HubLowerLidSW", mul(ne, -1.0), 90.0),
    ):
        hinge_lo = (lx + lid_r_lo * dir_vec[0], ly + lid_r_lo * dir_vec[1], (zl0 + zl1) * 0.5)
        hp = m.part(part_name, pivot=hinge_lo)
        arc = [(lx + lid_r_lo * cos(radians(ang_off + 180.0 * k / 12)),
                ly + lid_r_lo * sin(radians(ang_off + 180.0 * k / 12)), zl0)
               for k in range(13)]
        hp.prism("iron", arc, (0.0, 0.0, zl1 - zl0))
        # Diagonal hazard plates + structural rib + meeting seam bar.
        rz = atan2(dir_vec[1], dir_vec[0]) - pi * 0.5
        perp_v = (-dir_vec[1], dir_vec[0], 0.0)
        for d_off in (0.35, 0.72, 1.02):
            w_bar = sqrt(max(0.04, lid_r_lo * lid_r_lo - d_off * d_off)) * 1.85
            c_bar = add((lx, ly, zl1 + 0.014), mul(dir_vec, d_off))
            hp.box("gunmetal" if int(d_off * 10) % 2 else "charcoal", c_bar, (w_bar, 0.14, 0.02), rot=(0, 0, rz))
        for s_off in (-0.52, 0.52):
            c_rib = add((lx, ly, zl1 + 0.026), add(mul(perp_v, s_off), mul(dir_vec, 0.56)))
            hp.box("gunmetal", c_rib, (0.07, 0.96, 0.03), rot=(0, 0, rz))
        hp.box("rustic_steel", add((lx, ly, zl1 + 0.02), mul(dir_vec, 0.05)),
               (2.0 * lid_r_lo - 0.10, 0.09, 0.035), rot=(0, 0, rz))

    # -----------------------------------------------------------------------
    # SE Quadrant: Telemetry Consoles, Observation Bay & Parabolic Dish Array
    # -----------------------------------------------------------------------
    b.box("rustic_enamel", (2.15, -1.85, 0.68), (2.82, 2.86, 1.12), bevel=0.06)
    b.box("rustic_enamel", (2.18, -1.78, 1.56), (2.42, 2.48, 0.68), bevel=0.06)
    b.box("gunmetal", (1.42, -2.18, 2.04), (0.86, 0.68, 0.34), bevel=0.03)
    b.box("rustic_enamel", (2.42, -1.82, 2.08), (0.76, 0.76, 0.40), bevel=0.03)
    # Sloped telemetry console buttons (green & red square switches matching ref-north.png).
    b.box("rustic_steel", (1.68, -2.35, 1.98), (0.64, 0.52, 0.14), rot=(0.35, 0.0, 0.0))
    for bx, by, bz, cmat in (
        (1.52, -2.42, 2.08, "lime"),
        (1.74, -2.42, 2.08, "signal_red"),
        (1.62, -2.18, 2.16, "lime"),
    ):
        b.box("iron", (bx, by, bz), (0.14, 0.14, 0.06), rot=(0.35, 0.0, 0.0))
        b.box(cmat, (bx, by, bz + 0.032), (0.09, 0.09, 0.025), rot=(0.35, 0.0, 0.0))
    # Lower SE observation viewport + steel ladder rungs.
    b.box("fulgora_blue", (2.32, -3.28, 0.58), (1.64, 0.08, 0.58))
    b.box("glass", (2.32, -3.31, 0.58), (1.46, 0.04, 0.42))
    b.box("rustic_steel", (2.32, -3.31, 0.80), (1.56, 0.05, 0.05))
    b.box("rustic_steel", (2.32, -3.31, 0.36), (1.56, 0.05, 0.05))
    for rx in (1.56, 1.82):
        b.cyl("rustic_steel", (rx, -3.38, 0.14), (rx, -3.38, 0.52), 0.016, 5)
    for rz in (0.24, 0.36, 0.48):
        b.cyl("rustic_steel", (1.56, -3.38, rz), (1.82, -3.38, rz), 0.012, 5)

    # Parabolic Dish Array on SE corner turret pedestal.
    mx, my = 2.48, -1.12
    b.cyl("rustic_enamel", (mx, my, 2.08), (mx, my, 2.40), 0.30, 12)
    b.cyl("iron", (mx, my, 2.40), (mx, my, 2.86), 0.13, 10)
    _uv_sphere(b, "rustic_steel", (mx, my, 2.88), 0.16, segs=10, rings=5)
    _parabolic_dish(b, "rustic_enamel", "iron", "rustic_steel", (mx - 0.04, my + 0.04, 3.04),
                    (-0.52, 0.52, 0.68), radius=0.86, depth=0.22, n_az=16, n_rad=4)

    # Mid-deck machinery & copper/steel/signal cable tangle tying the 4 quadrants together.
    b.box("gunmetal", (-0.42, 0.48, 0.78), (1.16, 1.38, 1.28), bevel=0.05)
    _uv_sphere(b, "rustic_enamel", (-0.18, 0.52, 1.54), 0.40, segs=12, rings=6, scale=(1.0, 1.25, 0.78))
    b.cyl("iron", (-0.18, 0.06, 1.54), (-0.18, -0.06, 1.54), 0.12, 8)
    for pts, r, mat in (
        ([(-0.88, 1.15, 1.50), (-0.45, 0.08, 1.56), (0.22, -0.45, 1.38), (0.90, -0.58, 1.28)], 0.028, "signal_red"),
        ([(-0.78, 1.20, 1.50), (-0.32, 0.12, 1.58), (0.34, -0.40, 1.40), (1.02, -0.50, 1.30)], 0.028, "lime"),
        ([(0.24, 0.88, 1.02), (0.62, 0.55, 1.38), (1.08, 0.25, 1.28), (1.55, 0.15, 1.38)], 0.062, "rustic_copper"),
        ([(0.05, -3.28, 0.34), (0.50, -3.48, 0.36), (1.02, -3.42, 0.54), (1.42, -3.32, 0.42)], 0.095, "gunmetal"),
        ([(-3.42, -3.22, 0.45), (-3.42, -2.55, 0.45), (-3.42, -1.92, 0.96)], 0.060, "iron"),
    ):
        curved_pipe(b, mat, pts, r, n=6, bend_r=0.10, flanges=False)

    # Rivets, perimeter panel seams & 360-degree rear service ribs/pipes for clean orbit inspection.
    for rx in (-2.68, -2.30, -1.92, -1.54, -1.16):
        b.cyl("rustic_steel", (rx, 1.36, 3.09), (rx, 1.36, 3.115), 0.022, 5)
        b.cyl("rustic_steel", (rx, 3.36, 3.09), (rx, 3.36, 3.115), 0.022, 5)
    for k in range(12):
        ang = k * tau / 12
        b.cyl("rustic_steel", (ux + 1.72 * cos(ang), uy + 1.72 * sin(ang), uz),
              (ux + 1.72 * cos(ang), uy + 1.72 * sin(ang), uz + 0.024), 0.026, 5)
    for k in range(8):
        b.cyl("rustic_steel", (1.28 + 0.28 * k, -3.28, 1.18), (1.28 + 0.28 * k, -3.32, 1.18), 0.022, 5)
        b.cyl("rustic_steel", (1.28 + 0.28 * k, -3.28, 0.22), (1.28 + 0.28 * k, -3.32, 0.22), 0.022, 5)
    # North & East rear structural ribs + copper service mains.
    for nx in (-2.65, -2.05, -1.45, 0.85, 1.55, 2.25):
        b.box("iron", (nx, 3.44, 0.85), (0.08, 0.08, 1.38))
    b.cyl("rustic_copper", (-2.80, 3.48, 0.62), (2.40, 3.48, 0.62), 0.055, 6)
    b.cyl("iron", (3.66, -2.80, 0.72), (3.66, 2.60, 0.72), 0.055, 6)

    # Front & rear detail aprons.
    _louver_box(b, "gunmetal", "charcoal", (-2.95, -3.12, 0.34), (1.12, 0.52, 0.42), slats=3, face="-y")
    b.box("gunmetal", (0.0, -3.18, 0.28), (1.10, 0.44, 0.28), bevel=0.03)

    # Animated glow parts (`anim_glow_cockpit`, `anim_glow_panel`) recognized natively by Zenith.
    glow_cockpit = m.part("anim_glow_cockpit")
    for x in (-2.42, -1.98, -1.54):
        glow_cockpit.box("arc", (x, 1.20, 1.82), (0.24, 0.05, 0.08))
    for x, y in ((-2.28, 1.98), (-1.60, 2.86), (-2.26, 2.86)):
        glow_cockpit.box("arc", (x, y, 3.145), (0.14, 0.12, 0.03))
    glow_cockpit.cyl("arc", (-1.80, 2.26, 5.42), (-1.80, 2.26, 5.48), 0.032, 6)

    glow_panel = m.part("anim_glow_panel")
    for row, z in enumerate((0.68, 0.46)):
        for k in range(4):
            glow_panel.box("arc", (1.76 + 0.32 * k + 0.10 * row, -3.33, z), (0.12, 0.03, 0.08))
    glow_panel.box("lime", (1.96, -2.30, 2.12), (0.10, 0.10, 0.04), rot=(0.35, 0.0, 0.0))
    return m


# ---------------------------------------------------------------------------
# 2. Cargo Bay (4x4 base + 12 modular 2x2 autotile connection skirts)
# ---------------------------------------------------------------------------

def build_cargo_bay():
    """Factorio 2.1 HR cargo-bay: 4x4 octagonal/chamfered bay + BayHatch sliding lid."""
    m = Model("cargo-bay", seconds=2.0)
    b = m.body
    # Base plinth (~3.15 x 2.40 footprint, z=0..2.12).
    b.box("charcoal", (-0.10, -0.15, 0.06), (2.96, 2.24, 0.12), bevel=0.03)

    # Main western cream/enamel body framing the recessed hexagonal/trough cargo pit.
    top = 1.68
    b.box("rustic_enamel", (-0.52, -0.35, (0.12 + top - 0.38) * 0.5), (2.06, 1.82, top - 0.50), bevel=0.05)
    # Perimeter rim walls framing the recessed trough (`x in [-1.18, 0.28], y in [-0.72, 0.46]`).
    b.box("rustic_enamel", (-1.36, -0.35, top - 0.18), (0.36, 1.82, 0.38), bevel=0.04)
    b.box("rustic_enamel", (0.38, -0.35, top - 0.18), (0.28, 1.82, 0.38), bevel=0.04)
    b.box("rustic_enamel", (-0.50, 0.42, top - 0.18), (1.98, 0.28, 0.38), bevel=0.04)
    b.box("rustic_enamel", (-0.50, -1.12, top - 0.18), (1.98, 0.28, 0.38), bevel=0.04)

    # Deep dark pit floor + inner copper & oxide thermal piping visible when BayHatch slides open.
    b.box("charcoal", (-0.45, -0.35, top - 0.40), (1.46, 1.24, 0.06))
    for px in (-0.92, -0.52, -0.12, 0.16):
        b.box("fulgora_blue", (px, -0.15, top - 0.34), (0.24, 0.62, 0.08), bevel=0.015)
    for k in range(3):
        b.cyl("rustic_copper", (-0.46 + 0.24 * k, -0.82, top - 0.30), (-0.46 + 0.24 * k, 0.12, top - 0.30), 0.042, 6)
    curved_pipe(b, "rust_smooth", [(-1.08, -0.68, top - 0.28), (-0.25, -0.72, top - 0.28), (0.22, -0.58, top - 0.25)],
                0.052, n=6, bend_r=0.08, flanges=False)

    # NW ochre-yellow side roller end housing & perimeter cyan/amber indicator lights.
    b.cyl("rustic_yellow", (-1.36, 0.18, top - 0.22), (-0.96, 0.18, top - 0.22), 0.26, 12)
    b.box("cyan", (-1.42, -1.04, top - 0.02), (0.12, 0.12, 0.06))
    b.box("lamp", (0.44, 0.48, top - 0.02), (0.12, 0.12, 0.06))

    # East rounded cream equipment tower.
    b.box("rustic_enamel", (0.94, -0.32, 0.82), (0.96, 1.88, 1.40), bevel=0.08)
    b.cyl("rustic_enamel", (0.96, -1.24, 1.02), (0.96, 0.62, 1.02), 0.46, 14)
    b.box("charcoal", (0.90, 0.18, 1.48), (0.42, 0.48, 0.08))
    b.cyl("rustic_steel", (0.92, -0.88, 1.04), (0.92, -1.28, 1.04), 0.16, 10)
    b.cyl("charcoal", (0.92, -1.24, 1.04), (0.92, -1.32, 1.04), 0.09, 8)
    b.cyl("iron", (1.06, -1.22, 0.12), (1.06, -1.22, 0.72), 0.12, 8)

    # South front machinery bay: cream arch over rusted ribbed grille + 3 gauge caps + SW hooked pipe.
    b.box("gunmetal", (-0.50, -0.92, 0.56), (1.84, 0.56, 0.90), bevel=0.03)
    for gx in (-1.04, -0.76, -0.48):
        b.cyl("rustic_steel", (gx, -1.20, 0.64), (gx, -1.28, 0.64), 0.10, 8)
    # Arched cowl over ribbed rust-copper barrel (seated cleanly >= z=0.04 above ground).
    b.cyl("rustic_enamel", (0.12, -1.16, 0.42), (0.12, -0.72, 0.42), 0.38, 14)
    b.cyl("rust_smooth", (0.12, -1.18, 0.42), (0.12, -0.72, 0.42), 0.31, 12)
    for sx in (-0.32, 0.32):
        b.box("rustic_enamel", (0.12 + sx, -0.94, 0.24), (0.12, 0.44, 0.32), bevel=0.015)
    for k in range(5):
        b.box("iron", (-0.12 + k * 0.12, -1.18, 0.46), (0.03, 0.32, 0.03))
    for z_p in (0.52, 0.70):
        b.cyl("rustic_copper", (-1.38, -0.98, z_p), (0.42, -0.98, z_p), 0.044, 6)
    curved_pipe(b, "iron", [(-1.22, -0.92, 0.78), (-1.42, -1.18, 0.58), (-1.62, -1.36, 0.28), (-1.58, -1.58, 0.12)],
                0.088, n=8, bend_r=0.10, flanges=False)
    b.cyl("rustic_yellow", (-1.58, -1.44, 0.18), (-1.58, -1.52, 0.18), 0.115, 8)

    # Rivets, panel seams, east tower vents & north/west rear detailing.
    for rx in (-1.34, -0.96, -0.58, -0.20, 0.18, 0.40):
        b.cyl("rustic_steel", (rx, 0.48, top + 0.01), (rx, 0.48, top + 0.03), 0.022, 5)
        b.cyl("rustic_steel", (rx, -1.18, top + 0.01), (rx, -1.18, top + 0.03), 0.022, 5)
    for ry in (-0.82, -0.44, -0.06, 0.32):
        b.cyl("rustic_steel", (-1.44, ry, top + 0.01), (-1.44, ry, top + 0.03), 0.022, 5)
        b.cyl("rustic_steel", (0.44, ry, top + 0.01), (0.44, ry, top + 0.03), 0.022, 5)
    for k in range(5):
        b.box("gunmetal", (0.94, -0.60 + k * 0.26, 1.50), (0.72, 0.08, 0.04))
    for bx in (-1.20, -0.70, -0.20, 0.30, 0.80):
        b.box("iron", (bx, 0.58, 0.62), (0.08, 0.06, 0.96))
    b.cyl("rustic_copper", (-1.36, 0.62, 0.48), (1.16, 0.62, 0.48), 0.045, 6)
    b.cyl("iron", (-1.56, -0.82, 0.52), (-1.56, 0.32, 0.52), 0.045, 6)

    # Sliding BayHatch lid (mapped to `hatch_bay` via pack_fragment.json).
    hatch_p = m.part("BayHatch", pivot=(-1.20, -0.35, top + 0.04))
    hatch_p.box("rustic_enamel", (-0.42, -0.35, top + 0.06), (1.56, 1.38, 0.07), bevel=0.02)
    hatch_p.box("patina", (-0.42, -0.35, top + 0.105), (1.28, 1.06, 0.025))
    hatch_p.box("rustic_yellow", (0.28, -0.35, top + 0.075), (0.14, 1.30, 0.05))
    for rx in (-0.72, -0.32, 0.08):
        hatch_p.box("iron", (rx, -0.35, top + 0.115), (0.06, 1.24, 0.03))
    hatch_p.cyl("rustic_steel", (-1.16, -1.04, top + 0.14), (-1.16, 0.34, top + 0.14), 0.11, 10)
    for ry in (-0.98, -0.35, 0.28):
        hatch_p.cyl("rust_smooth", (-1.16, ry - 0.04, top + 0.14), (-1.16, ry + 0.04, top + 0.14), 0.13, 10)
    return m


def _bay_side_strip(p, sx, y0, y1, cream_y0, cream_y1, grille=True):
    """Modular 2x2 cell east/west edge machinery strip matching placeholder autotile seams."""
    x_out = sx * 0.99
    x_in = sx * 0.26
    xc = (x_out + x_in) * 0.5
    xw = abs(x_out - x_in)
    p.box("charcoal", (xc, (y0 + y1) * 0.5, 0.09), (xw, y1 - y0, 0.18), bevel=0.02)
    p.box("rustic_enamel", (xc, (cream_y0 + cream_y1) * 0.5, 0.48), (xw - 0.06, cream_y1 - cream_y0, 0.64), bevel=0.04)
    if grille:
        for k in range(4):
            gy = cream_y0 + 0.14 + k * (cream_y1 - cream_y0 - 0.28) / 3.0
            p.box("charcoal", (xc, gy, 0.81), (xw - 0.16, 0.06, 0.04))
    for a, b in ((y0, cream_y0), (cream_y1, y1)):
        if b - a > 0.16:
            p.box("gunmetal", (xc, (a + b) * 0.5, 0.36), (xw - 0.14, b - a - 0.06, 0.36), bevel=0.02)
            p.box("fulgora_blue", (xc, (a + b) * 0.5, 0.56), (xw - 0.24, b - a - 0.16, 0.05))
    p.cyl("rustic_copper", (x_out - sx * 0.04, y0, 0.34), (x_out - sx * 0.04, y1, 0.34), 0.048, 6)
    p.cyl("rustic_steel", (x_out - sx * 0.12, y0, 0.22), (x_out - sx * 0.12, y1, 0.22), 0.036, 6)


def _bay_top_rail(p, x0, x1):
    """Modular 2x2 cell north docking rail."""
    xc, w = (x0 + x1) * 0.5, x1 - x0
    p.box("charcoal", (xc, 0.90, 0.06), (w, 0.16, 0.12), bevel=0.015)
    p.box("rustic_steel", (xc, 0.90, 0.24), (w, 0.08, 0.07), bevel=0.01)
    for px in (x0 + 0.16, x1 - 0.16):
        p.box("iron", (px, 0.90, 0.20), (0.10, 0.12, 0.22))


def _bay_bottom_block(p, x0, x1, vent_x=None):
    """Modular 2x2 cell south deep machinery apron (`y in [-0.98, 0.45]`)."""
    xc, w = (x0 + x1) * 0.5, x1 - x0
    p.box("charcoal", (xc, -0.26, 0.075), (w, 1.43, 0.15), bevel=0.025)
    p.box("gunmetal", (xc, -0.05, 0.48), (w - 0.06, 0.98, 0.68), bevel=0.04)
    p.box("rust_smooth", (xc, -0.58, 0.38), (w - 0.10, 0.08, 0.44))
    for k in range(3):
        p.box("charcoal", (xc, -0.625, 0.26 + k * 0.11), (w - 0.18, 0.03, 0.05))
    if vent_x is not None:
        v0, v1 = vent_x
        p.box("rustic_enamel", ((v0 + v1) * 0.5, -0.02, 0.58), (v1 - v0, 0.94, 0.86), bevel=0.05)
        for k in range(4):
            p.box("charcoal", ((v0 + v1) * 0.5, -0.50, 0.58 + k * 0.10), (v1 - v0 - 0.12, 0.03, 0.04))
    for zp in (0.30, 0.48):
        p.cyl("rustic_copper", (x0, -0.70, zp), (x1, -0.70, zp), 0.044, 6)
    p.box("rustic_steel", (xc, 0.20, 0.85), (w - 0.18, 0.38, 0.06))


def build_cargo_bay_variants():
    """Build all 12 modular 2x2 cargo-bay autotile connection GLBs."""
    models = []

    # 4 Walls
    m = Model("cargo-bay-wall-n")
    _bay_top_rail(m.body, -1.0, 1.0)
    m.body.cyl("rust_smooth", (0.20, 0.90, 0.22), (0.20, 0.90, 0.36), 0.11, 10)
    m.body.cyl("rustic_yellow", (0.20, 0.90, 0.36), (0.20, 0.90, 0.56), 0.065, 8)
    m.body.box("cyan", (-0.50, 0.90, 0.30), (0.10, 0.06, 0.05))
    models.append(m)

    m = Model("cargo-bay-wall-e")
    _bay_side_strip(m.body, 1, -1.0, 1.0, 0.15, 0.90)
    models.append(m)

    m = Model("cargo-bay-wall-s")
    _bay_bottom_block(m.body, -1.0, 1.0, vent_x=(0.15, 0.75))
    models.append(m)

    m = Model("cargo-bay-wall-w")
    _bay_side_strip(m.body, -1, -1.0, 1.0, -0.20, 0.90)
    for gy in (0.0, 0.32, 0.64):
        m.body.box("rustic_steel", (-0.74, gy + 0.06, 0.83), (0.36, 0.10, 0.04))
    models.append(m)

    # 4 Outer Corners
    m = Model("cargo-bay-corner-nw")
    _bay_top_rail(m.body, -0.40, 1.0)
    _bay_side_strip(m.body, -1, -1.0, 0.40, -0.55, 0.20, grille=False)
    m.body.box("charcoal", (-0.74, 0.69, 0.10), (0.48, 0.58, 0.20), bevel=0.02)
    curved_pipe(m.body, "rustic_enamel", [(-0.74, -0.05, 0.68), (-0.74, 0.58, 0.68), (-0.42, 0.86, 0.58), (0.20, 0.88, 0.44)],
                0.125, n=8, bend_r=0.14, flange_mat="iron", flanges=True)
    m.body.box("cyan", (-0.68, 0.82, 0.78), (0.10, 0.10, 0.05))
    models.append(m)

    m = Model("cargo-bay-corner-ne")
    _bay_top_rail(m.body, -1.0, 0.50)
    _bay_side_strip(m.body, 1, -1.0, 1.0, -0.60, 0.10)
    m.body.box("gunmetal", (0.73, 0.64, 0.38), (0.50, 0.68, 0.75), bevel=0.04)
    m.body.box("rustic_enamel", (0.73, 0.65, 0.775), (0.42, 0.50, 0.05))
    curved_pipe(m.body, "rustic_copper", [(-0.60, 0.90, 0.45), (0.30, 0.90, 0.45), (0.52, 0.75, 0.60)],
                0.045, n=6, bend_r=0.08, flanges=False)
    models.append(m)

    m = Model("cargo-bay-corner-sw")
    _bay_bottom_block(m.body, -0.45, 1.0)
    _bay_side_strip(m.body, -1, 0.40, 1.0, 0.50, 0.95, grille=False)
    m.body.box("rustic_enamel", (-0.69, -0.25, 0.64), (0.58, 1.40, 1.28), bevel=0.06)
    for zb in (0.48, 0.74, 1.00):
        m.body.box("rustic_steel", (-0.69, -0.25, zb), (0.60, 1.22, 0.055))
    m.body.box("rustic_yellow", (-0.70, 0.32, 1.34), (0.38, 0.24, 0.12), bevel=0.02)
    models.append(m)

    m = Model("cargo-bay-corner-se")
    _bay_bottom_block(m.body, -1.0, 0.45)
    _bay_side_strip(m.body, 1, 0.45, 1.0, 0.50, 0.95, grille=False)
    m.body.box("charcoal", (0.70, -0.25, 0.22), (0.56, 1.40, 0.44), bevel=0.03)
    curved_pipe(m.body, "rustic_enamel", [(0.70, 0.60, 0.98), (0.70, 0.12, 1.14), (0.70, -0.48, 0.84), (0.70, -0.84, 0.34)],
                0.22, n=10, bend_r=0.18, flange_mat="rustic_steel", flanges=True)
    curved_pipe(m.body, "fulgora_blue", [(0.48, 0.44, 1.16), (0.56, 0.44, 1.36), (0.66, 0.44, 1.16)],
                0.05, n=6, bend_r=0.06, flanges=False)
    models.append(m)

    # 4 Inner Corners
    m = Model("cargo-bay-inner-nw")
    m.body.box("charcoal", (-0.69, 1.02, 0.12), (0.58, 0.54, 0.24), bevel=0.02)
    curved_pipe(m.body, "rustic_enamel", [(-0.74, 0.80, 0.30), (-0.74, 1.02, 0.58), (-0.48, 1.22, 0.58)],
                0.095, n=8, bend_r=0.10, flange_mat="iron", flanges=True)
    models.append(m)

    m = Model("cargo-bay-inner-ne")
    m.body.box("charcoal", (0.72, 1.02, 0.12), (0.52, 0.44, 0.24), bevel=0.02)
    m.body.cyl("rustic_steel", (0.56, 1.02, 0.42), (0.88, 1.02, 0.42), 0.15, 10)
    m.body.cyl("iron", (0.54, 1.02, 0.42), (0.90, 1.02, 0.42), 0.08, 8)
    models.append(m)

    m = Model("cargo-bay-inner-sw")
    m.body.box("charcoal", (-0.64, -0.48, 0.10), (0.66, 1.82, 0.20), bevel=0.02)
    m.body.box("rustic_enamel", (-0.65, 0.02, 0.56), (0.58, 0.84, 0.72), bevel=0.04)
    m.body.box("gunmetal", (-0.65, -0.90, 0.38), (0.58, 0.88, 0.38), bevel=0.03)
    m.body.cyl("rustic_copper", (-0.42, -1.34, 0.34), (-0.42, 0.40, 0.34), 0.045, 6)
    models.append(m)

    m = Model("cargo-bay-inner-se")
    m.body.box("charcoal", (0.64, -0.48, 0.10), (0.66, 1.82, 0.20), bevel=0.02)
    m.body.box("rustic_enamel", (0.65, 0.08, 0.56), (0.58, 0.74, 0.72), bevel=0.04)
    m.body.box("gunmetal", (0.65, -0.84, 0.36), (0.58, 0.98, 0.34), bevel=0.03)
    for zb in (0.45, 0.70):
        m.body.box("rustic_steel", (0.65, 0.08, zb), (0.60, 0.64, 0.045))
    m.body.cyl("rustic_copper", (0.42, -1.34, 0.34), (0.42, 0.40, 0.34), 0.045, 6)
    models.append(m)

    return models


# ---------------------------------------------------------------------------
# 3. Rail Signal & Rail Chain Signal
# ---------------------------------------------------------------------------

def build_rail_signal():
    """Factorio 2.1 HR 3-lamp trackside rail signal preserving anim_lit_green/yellow/red."""
    m = Model("rail-signal")
    b = m.body
    # 3 lamp units along Y (+0.43 green, 0.0 yellow, -0.43 red), centered at x=0.03
    # matching signal_lights.gd RAIL_SIGNAL_OFFSETS & placeholder 0.757 x 0.46 x 1.256 bbox.
    specs_3 = (
        (0.43, "green", "lime"),
        (0.00, "yellow", "lamp"),
        (-0.43, "red", "signal_red"),
    )
    tilt = (-radians(35.0), 0.0, 0.0)
    for py, cname, glow_mat in specs_3:
        # Cast-iron cylindrical/arched signal housing + upper hooded visor shield.
        b.box("iron", (0.03, py, 0.19), (0.31, 0.31, 0.38), bevel=0.035)
        b.cyl("gunmetal", (0.03, py, 0.34), (0.03, py, 0.455), 0.145, 8)
        # Flared bolted sleeper foot wings on west & east sides.
        b.beam("rustic_steel", (-0.11, py, 0.19), (-0.36, py + 0.09, 0.04), 0.12, 0.045, up=Z)
        b.cyl("rustic_steel", (-0.36, py + 0.09, 0.0), (-0.36, py + 0.09, 0.055), 0.075, 6)
        b.cyl("charcoal", (-0.36, py + 0.09, 0.055), (-0.36, py + 0.09, 0.068), 0.028, 5)
        b.beam("rustic_steel", (0.16, py - 0.04, 0.12), (0.28, py - 0.14, 0.035), 0.085, 0.04, up=Z)
        b.cyl("rustic_steel", (0.28, py - 0.14, 0.0), (0.28, py - 0.14, 0.045), 0.055, 6)

        # Tilted hooded visor & protective vertical/horizontal cage bars around lens.
        lc = (0.03, py - 0.14, 0.34)
        b.box("iron", lc, (0.24, 0.06, 0.19), bevel=0.015, rot=tilt)
        b.box("charcoal", add(lc, (0.0, -0.025, 0.0)), (0.18, 0.02, 0.14), rot=tilt)
        # Protective cage bars across lens face (matching rail-signal/ref-*.png).
        for bx in (-0.06, 0.0, 0.06):
            b.box("rustic_steel", add(lc, (bx, -0.048, 0.0)), (0.016, 0.014, 0.15), rot=tilt)
        b.box("rustic_steel", add(lc, (0.0, -0.048, 0.02)), (0.19, 0.014, 0.016), rot=tilt)

        # Lit lens part node (`anim_lit_<color>`) toggled by anim.gd!
        lit = m.part(f"anim_lit_{cname}")
        lit.box(glow_mat, add(lc, (0.0, -0.036, 0.0)), (0.175, 0.018, 0.135), rot=tilt)

    # Trackside connecting cable conduit along the ground between the 3 units.
    curved_pipe(b, "rustic_copper", [(0.18, -0.44, 0.04), (0.24, -0.22, 0.03), (0.20, 0.0, 0.04),
                                (0.24, 0.22, 0.03), (0.18, 0.44, 0.04)], 0.020, n=4, bend_r=0.06, flanges=False)
    return m


def build_rail_chain_signal():
    """Factorio 2.1 HR trackside chain signal preserving anim_lit_blue/green/red/yellow."""
    m = Model("rail-chain-signal")
    b = m.body
    # Lantern centered at (-0.19, +0.025) matching CHAIN_SIGNAL_OFFSET & placeholder bbox [-0.35..0.37].
    lx, ly = -0.19, 0.025
    b.box("rust_smooth", (lx, ly, 0.06), (0.31, 0.31, 0.12), bevel=0.02)
    b.box("charcoal", (lx, ly, 0.21), (0.24, 0.24, 0.20), bevel=0.04)
    # Protective crossed metal cage ribs over the rounded lantern dome (matching ref-*.png).
    for ox in (-0.075, 0.0, 0.075):
        b.box("iron", (lx + ox, ly, 0.25), (0.018, 0.26, 0.26))
    for oy in (-0.075, 0.0, 0.075):
        b.box("iron", (lx, ly + oy, 0.25), (0.26, 0.018, 0.26))
    b.box("iron", (lx, ly, 0.21), (0.28, 0.28, 0.025))
    b.cyl("charcoal", (lx, ly - 0.135, 0.29), (lx, ly - 0.155, 0.29), 0.048, 8)

    # 4 lit color states (`anim_lit_blue/green/red/yellow`) toggled by anim.gd!
    for cname, glow_mat in (("blue", "arc"), ("green", "lime"), ("red", "signal_red"), ("yellow", "lamp")):
        lit = m.part(f"anim_lit_{cname}")
        lit.box(glow_mat, (lx, ly, 0.225), (0.252, 0.252, 0.205), bevel=0.04)
        lit.cyl(glow_mat, (lx, ly - 0.13, 0.29), (lx, ly - 0.16, 0.29), 0.052, 8)

    # East bolted relay cabinet & conduit linkage matching ref-*.png & placeholder.
    b.box("iron", (0.19, 0.04, 0.025), (0.36, 0.68, 0.05), bevel=0.015)
    for by in (-0.24, 0.32):
        b.cyl("rustic_steel", (0.19, by, 0.05), (0.19, by, 0.07), 0.024, 6)
    _louver_box(b, "iron", "rustic_steel", (0.19, 0.0, 0.22), (0.26, 0.36, 0.34), slats=3, face="-y")
    curved_pipe(b, "rustic_copper", [(0.08, 0.18, 0.30), (0.02, 0.28, 0.14), (-0.06, 0.20, 0.08)],
                0.018, n=5, bend_r=0.05, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 4. Heat Pipes (17 pieces: base + 16 autotile shapes)
# ---------------------------------------------------------------------------

# Bit order matches model_library.gd PIPE_SHAPES: N=1, E=2, S=4, W=8.
HEAT_PIPE_SHAPES = {
    "straight-vertical-single": (),
    "ending-up": ("N",),
    "ending-right": ("E",),
    "corner-up-right": ("N", "E"),
    "ending-down": ("S",),
    "straight-vertical": ("N", "S"),
    "corner-down-right": ("S", "E"),
    "t-right": ("N", "E", "S"),
    "ending-left": ("W",),
    "corner-up-left": ("N", "W"),
    "straight-horizontal": ("E", "W"),
    "t-up": ("N", "E", "W"),
    "corner-down-left": ("S", "W"),
    "t-left": ("N", "S", "W"),
    "t-down": ("E", "S", "W"),
    "cross": ("N", "E", "S", "W"),
}
_ARM_DIR = {"N": (0.0, 1.0), "E": (1.0, 0.0), "S": (0.0, -1.0), "W": (-1.0, 0.0)}


def _twin_bar(p, a, b):
    """Twin parallel copper thermal bars + brass saddle + recessed hot fin core."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = sqrt(dx * dx + dy * dy)
    if length < 1e-4:
        return
    ux, uy = dx / length, dy / length
    nx, ny = -uy, ux
    cx, cy = (a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5
    is_x = abs(ux) > abs(uy)
    # Brass checkered saddle plate under the twin bars + recessed 'hot' thermal groove between them.
    sx, sy = (length, 0.28) if is_x else (0.28, length)
    p.box("rustic_brass", (cx, cy, 0.03), (sx, sy, 0.06))
    hx, hy = (length - 0.02, 0.045) if is_x else (0.045, length - 0.02)
    p.box("hot", (cx, cy, 0.115), (hx, hy, 0.04))
    # Twin octagonal copper bars matching nuclear-reactor & heat-exchanger heat ports (side=+-0.09, z=0.085, r=0.076).
    for side in (-0.09, 0.09):
        p0 = (a[0] + nx * side, a[1] + ny * side, 0.085)
        p1 = (b[0] + nx * side, b[1] + ny * side, 0.085)
        p.cyl("rustic_copper", p0, p1, 0.076, 8)


def _clamp_collar(p, cx, cy, along):
    """Bolted 0.40-wide iron/steel seam collar across the twin conductor run."""
    w, d = (0.40, 0.13) if along == "Y" else (0.13, 0.38)
    p.box("iron", (cx, cy, 0.085), (w, d, 0.17), bevel=0.02)
    p.box("gunmetal", (cx, cy, 0.165), (w - 0.06, d - 0.04, 0.025))
    for kx in (-1, 1):
        for ky in (-1, 1):
            bx = cx + kx * (0.14 if along == "Y" else 0.04)
            by = cy + ky * (0.04 if along == "Y" else 0.13)
            p.cyl("rustic_steel", (bx, by, 0.17), (bx, by, 0.195), 0.018, 4)


def _end_radiator_cap(p, cx, cy, along):
    """Slotted end radiator terminal cap with recessed glowing thermal louver slits."""
    w, d = (0.38, 0.28) if along == "Y" else (0.28, 0.38)
    p.box("iron", (cx, cy, 0.09), (w, d, 0.18), bevel=0.025)
    p.box("gunmetal", (cx, cy, 0.175), (w - 0.08, d - 0.08, 0.025))
    for k in (-1, 0, 1):
        if along == "Y":
            p.box("charcoal", (cx, cy + k * 0.075, 0.188), (w - 0.10, 0.032, 0.014))
            p.box("hot", (cx, cy + k * 0.075, 0.183), (w - 0.14, 0.020, 0.010))
        else:
            p.box("charcoal", (cx + k * 0.075, cy, 0.188), (0.032, d - 0.10, 0.014))
            p.box("hot", (cx + k * 0.075, cy, 0.183), (0.020, d - 0.14, 0.010))


def _build_heat_pipe_model(name, conns):
    """Build one heat-pipe GLB in [-0.5, +0.5] tile bounds for connection tuple `conns`."""
    m = Model(name)
    b = m.body
    if not conns:
        # Isolated single tile (`straight-vertical-single`): twin end caps joined by center collar.
        _twin_bar(b, (0.0, -0.24), (0.0, 0.24))
        _end_radiator_cap(b, 0.0, 0.22, "Y")
        _end_radiator_cap(b, 0.0, -0.22, "Y")
        _clamp_collar(b, 0.0, 0.0, "Y")
    elif len(conns) == 1:
        dx, dy = _ARM_DIR[conns[0]]
        along = "Y" if dy else "X"
        _twin_bar(b, (dx * 0.50, dy * 0.50), (0.0, 0.0))
        _end_radiator_cap(b, -dx * 0.10, -dy * 0.10, along)
        _clamp_collar(b, dx * 0.12, dy * 0.12, along)
    elif sorted(conns) in (["N", "S"], ["E", "W"]):
        dx, dy = _ARM_DIR[conns[0]]
        along = "Y" if dy else "X"
        _twin_bar(b, (-dx * 0.50, -dy * 0.50), (dx * 0.50, dy * 0.50))
        _clamp_collar(b, 0.0, 0.0, along)
    elif len(conns) == 2:
        # 90-degree corner: twin arms meeting a chamfered central elbow junction hub.
        for c in conns:
            dx, dy = _ARM_DIR[c]
            _twin_bar(b, (dx * 0.50, dy * 0.50), (dx * 0.06, dy * 0.06))
        b.box("iron", (0.0, 0.0, 0.095), (0.38, 0.38, 0.19), bevel=0.03)
        b.box("rustic_copper", (0.0, 0.0, 0.185), (0.24, 0.24, 0.02))
        b.box("hot", (0.0, 0.0, 0.195), (0.12, 0.12, 0.014))
        for sx, sy in ((-0.13, -0.13), (0.13, -0.13), (0.13, 0.13), (-0.13, 0.13)):
            b.cyl("rustic_steel", (sx, sy, 0.18), (sx, sy, 0.205), 0.020, 4)
    else:
        # 3-way T or 4-way cross junction.
        for c in conns:
            dx, dy = _ARM_DIR[c]
            _twin_bar(b, (dx * 0.50, dy * 0.50), (dx * 0.08, dy * 0.08))
        b.box("iron", (0.0, 0.0, 0.095), (0.40, 0.40, 0.19), bevel=0.03)
        b.box("gunmetal", (0.0, 0.0, 0.185), (0.28, 0.28, 0.025))
        b.box("hot", (0.0, 0.0, 0.198), (0.14, 0.14, 0.016))
        for sx, sy in ((-0.14, -0.14), (0.14, -0.14), (0.14, 0.14), (-0.14, 0.14)):
            b.cyl("rustic_steel", (sx, sy, 0.18), (sx, sy, 0.21), 0.020, 4)
    return m


def build_all_heat_pipes():
    models = [_build_heat_pipe_model("heat-pipe", ("N", "S"))]
    for shape, conns in HEAT_PIPE_SHAPES.items():
        models.append(_build_heat_pipe_model(f"heat-pipe-{shape}", conns))
    return models


# ---------------------------------------------------------------------------
# Verification & CLI entry point
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Sanity-check triangle count, non-degenerate faces, normals & UVs."""
    from forge import cross as fcross, dot as fdot, sub as fsub
    tris = 0
    swatches = set()
    names = [p.name for p in m.parts]
    assert len(names) == len(set(names)), f"duplicate part names in {m.name}: {names}"
    for p in m.parts:
        assert p.groups, f"empty part {p.name} in {m.name}"
        for _, (verts, idxs) in p.groups.items():
            tris += len(idxs) // 3
            for i in range(0, len(idxs), 3):
                a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                n = fcross(fsub(b, a), fsub(c, a))
                assert fdot(n, n) > 1e-20, f"degenerate tri in {m.name}/{p.name}"
            for _, n, uv in verts:
                assert abs(fdot(n, n) - 1.0) < 1e-4, f"non-unit normal in {m.name}/{p.name}"
                assert all(0.0 <= v <= 1.0 for v in uv), f"bad uv in {m.name}/{p.name}: {uv}"
                swatches.add(int(8 * uv[0]) + 8 * int(8 * uv[1]))
    assert len(swatches) <= 16, f"{m.name} uses {len(swatches)} swatches (>16)"
    return tris, len(swatches)


def build_all(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    all_models = [
        build_space_platform_hub(),
        build_cargo_bay(),
        *build_cargo_bay_variants(),
        build_rail_signal(),
        build_rail_chain_signal(),
        *build_all_heat_pipes(),
    ]
    for m in all_models:
        tris, sw = _verify_model(m)
        m.save(out_dir / f"{m.name}.glb")
        print(f"{m.name:36s}  {tris:6d} tris  {sw:2d} swatches  parts={[p.name for p in m.parts]}")
    print(f"Exported {len(all_models)} GLBs to {out_dir}")


if __name__ == "__main__":
    build_all()
