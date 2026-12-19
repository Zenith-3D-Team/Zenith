"""Batch 010 — Space Age Orbital, Gleba & Rail generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - asteroid-collector (3x3 edge turret, under-deck chute, bevel gear bay & collectors.gd arm)
  - thruster           (4x5+ turbopump spine, heat-blued bell nozzle, flame/plume & 4 Zenith ports)
  - agricultural-tower (3x3 conservatory dome, NE octagonal mast & rotating crane turret)
  - biolab             (5x5 fleshy dome in geodesic cage, pumping bellows, 4 dipping vials & vats)
  - train-stop         (2x2 east cabinet, lattice truss mast & cantilevered west rail gantry)
"""
from math import atan2, cos, pi, radians, sin, sqrt, tau
from pathlib import Path

from fittings import coupling
from forge import Model, O, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import check_gear_mesh, curved_pipe, gear_wheel, motor_housing
from power_grid import _bellows_hose, _lerp, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"
ZERO = (0.0, 0.0, 0.0)


# ---------------------------------------------------------------------------
# Shared geometry helpers
# ---------------------------------------------------------------------------

def _octagon(rx, ry, chamfer, cx=0.0, cy=0.0, z=0.0):
    return [
        (cx + rx, cy - ry + chamfer, z),
        (cx + rx, cy + ry - chamfer, z),
        (cx + rx - chamfer, cy + ry, z),
        (cx - rx + chamfer, cy + ry, z),
        (cx - rx, cy + ry - chamfer, z),
        (cx - rx, cy - ry + chamfer, z),
        (cx - rx + chamfer, cy - ry, z),
        (cx + rx - chamfer, cy - ry, z),
    ]


def _revolved(part, mat, center_xy, profile, segs=16, z_off=0.0, a0=0.0, a1=tau):
    """Build a revolved shell from [(r, z), ...] rings around Z at `center_xy`."""
    cx, cy = center_xy
    rings = []
    for r, z in profile:
        row = []
        for i in range(segs):
            a = a0 + (a1 - a0) * i / segs
            row.append((cx + r * cos(a), cy + r * sin(a), z + z_off))
        rings.append((r, z + z_off, row))
    for (r0, z0, a_row), (r1, z1, b_row) in zip(rings, rings[1:]):
        if r0 < 1e-5 and r1 < 1e-5:
            continue
        for i in range(segs):
            j = (i + 1) % segs
            if r0 < 1e-5:
                part.face(mat, [(cx, cy, z0), b_row[j], b_row[i]])
            elif r1 < 1e-5:
                part.face(mat, [a_row[i], a_row[j], (cx, cy, z1)])
            else:
                part.face(mat, [a_row[i], a_row[j], b_row[j], b_row[i]])


def _dome_ribs(part, mat, center, rx, rz, n_ribs=6, segs=7, r_tube=0.024):
    """Meridian arched ribs over an ellipsoidal dome."""
    cx, cy, cz = center
    for k in range(n_ribs):
        ang = k * tau / n_ribs
        ca, sa = cos(ang), sin(ang)
        pts = []
        for i in range(segs + 1):
            el = 0.5 * pi * i / segs
            r = rx * cos(el)
            pts.append((cx + r * ca, cy + r * sa, cz + rz * sin(el)))
        part.pipe(mat, pts, r_tube, n=6)


def _cable(part, mat, pts, r=0.020, n=5):
    """Thin rounded wire/cable along polyline."""
    if len(pts) >= 2:
        part.pipe(mat, pts, r, n=n)


def _rivet_row(part, mat, p0, p1, count, r=0.018):
    for i in range(count):
        t = i / max(1, count - 1)
        q = _lerp(p0, p1, t)
        part.box(mat, q, (r * 1.6, r * 1.6, r * 1.6))


def _bevel_gear(part, center, axis, r_base, r_tip, thick, n_teeth=12, mat="rustic_steel", hub_mat="iron"):
    """Compact conical bevel-gear wheel for exposed gimbal gearboxes."""
    w = unit(axis)
    u, v = basis(w)
    p0 = add(center, mul(w, -thick * 0.5))
    p1 = add(center, mul(w, thick * 0.5))
    part.cyl(mat, p0, p1, r_base, n_teeth, r2=r_tip)
    part.cyl(hub_mat, add(center, mul(w, -thick * 0.72)), add(center, mul(w, thick * 0.72)), r_tip * 0.55, 8)
    for i in range(n_teeth):
        a = i * tau / n_teeth
        dir_r = add(mul(u, cos(a)), mul(v, sin(a)))
        a0 = add(p0, mul(dir_r, r_base * 0.94))
        a1 = add(p1, mul(dir_r, r_tip * 0.98))
        part.beam(mat, a0, a1, r_base * 0.19, thick * 0.22, up=dir_r)


# ---------------------------------------------------------------------------
# 1. Asteroid Collector (3x3 edge turret + under-deck chute + collectors.gd arm)
# ---------------------------------------------------------------------------

COLLECTOR_HEAD_REST = (0.02, 1.50, 1.15)  # Godot: (0.02, 1.15, -1.50)
COLLECTOR_LINK_REST = (0.02, 1.47, 0.50)  # Godot: (0.02, 0.50, -1.47)
COLLECTOR_LINK_NAMES = "abcdefghijklmnopqrstuvwx"


def build_asteroid_collector():
    """Factorio 2.1 HR asteroid-collector: deck gimbal turret, chute & collectors.gd arm."""
    m = Model("asteroid-collector", seconds=2.0)
    b = m.body

    # Dark octagon steel deck base flush on space platform edge (Z=0..0.18).
    deck = _octagon(1.42, 1.42, 0.34, 0.0, 0.0)
    b.prism("charcoal", deck, (0.0, 0.0, 0.14))
    b.box("iron", (0.0, 0.0, 0.18), (2.46, 2.46, 0.08))

    # Under-deck overhanging intake chute (+Y north off platform edge, down to Z=-2.70).
    chute_profile = [
        (0.55, 0.16), (2.06, 0.16), (2.06, -1.78),
        (1.48, -2.42), (1.02, -2.70), (0.55, -1.96),
    ]
    chute_pts = [(-0.84, y, z) for y, z in chute_profile]
    b.prism("iron", chute_pts, (1.68, 0.0, 0.0))

    # Weathered oxide/terracotta riveted vent bands on chute front & sides.
    for z0, z1 in ((-0.26, -0.74), (-0.86, -1.30), (-1.42, -1.74)):
        b.box("rust_smooth", (0.0, 2.08, (z0 + z1) * 0.5), (1.60, 0.05, z0 - z1))
        _rivet_row(b, "rustic_steel", (-0.70, 2.11, z0 - 0.06), (0.70, 2.11, z0 - 0.06), 5)
    for sx in (-1, 1):
        b.box("rust_smooth", (sx * 0.87, 1.54, -0.92), (0.06, 0.88, 1.14))
        for k in range(3):
            for j in range(3):
                b.box("charcoal", (sx * 0.905, 1.28 + j * 0.25, -0.58 - k * 0.30), (0.02, 0.11, 0.11))

    # Chute top intake throat & side louvered deflector plates.
    b.box("black", (0.0, 1.72, 0.17), (1.36, 0.52, 0.04))
    b.box("rustic_steel", (0.0, 2.02, 0.22), (1.68, 0.18, 0.18), bevel=0.02)
    for sx in (-1, 1):
        b.box("gunmetal", (sx * 1.02, 1.64, -0.30), (0.32, 0.56, 1.24), bevel=0.02)
        for k in range(4):
            b.box("charcoal", (sx * 1.19, 1.44 + k * 0.13, -0.28), (0.03, 0.06, 0.96))

    # Lower asteroid collection scoop lip hanging at chute bottom.
    b.box("gunmetal", (-0.04, 2.16, -1.44), (1.66, 0.44, 0.18), bevel=0.02)
    b.box("black", (-0.04, 2.12, -1.34), (1.42, 0.32, 0.04))
    for sx in (-0.84, 0.72):
        b.box("gunmetal", (sx, 2.16, -1.08), (0.12, 0.44, 0.84), bevel=0.02)
    b.box("rustic_steel", (-0.04, 2.34, -1.16), (1.66, 0.10, 0.66), bevel=0.02)

    # Recessed intake collar on north deck edge.
    b.box("charcoal", (0.02, 1.48, 0.52), (1.24, 0.56, 0.78))
    b.box("gunmetal", (0.02, 1.66, 0.80), (1.42, 0.26, 0.38), bevel=0.03)

    # Curved riveted cream/enamel armored hood over central reel mechanism.
    b.box("rustic_enamel", (0.03, 0.46, 0.72), (1.46, 1.66, 0.96), bevel=0.04)
    b.cyl("rustic_enamel", (0.03, -0.34, 1.18), (0.03, 1.32, 1.18), 0.78, 14)
    b.box("rustic_enamel", (0.03, 0.68, 1.90), (0.84, 0.92, 0.14), bevel=0.02)
    b.box("rustic_steel", (0.03, -0.35, 1.54), (1.12, 0.12, 0.38), bevel=0.02)
    for y_rib in (-0.18, 0.50, 1.18):
        b.cyl("iron", (0.03, y_rib - 0.025, 1.18), (0.03, y_rib + 0.025, 1.18), 0.795, 14, caps=False)
        _rivet_row(b, "rustic_steel", (-0.54, y_rib, 1.82), (0.60, y_rib, 1.82), 4)
    _rivet_row(b, "rustic_steel", (-0.34, 0.28, 1.98), (0.40, 0.28, 1.98), 4)
    _rivet_row(b, "rustic_steel", (-0.34, 1.08, 1.98), (0.40, 1.08, 1.98), 4)

    # Twin corner sensor lamp turrets (NW & NE upper shoulders).
    for sx in (-1, 1):
        gx, gy, gz = sx * 0.68, 0.88, 1.58
        b.box("iron", (gx, gy, gz - 0.08), (0.22, 0.22, 0.18))
        b.cyl("rustic_brass", (gx, gy, gz), (gx, gy + 0.12, gz + 0.04), 0.10, 10)
        b.cyl("arc", (gx, gy + 0.12, gz + 0.04), (gx, gy + 0.20, gz + 0.06), 0.075, 10)

    # Side armored hydraulic cheek shrouds, actuator cylinders & drive housings (matches ref-east/west).
    for sx in (-1, 1):
        x = sx * 0.98
        b.box("charcoal", (x, 0.04, 0.42), (0.42, 2.16, 0.54))
        b.box("gunmetal", (x, -0.18, 0.88), (0.36, 1.62, 0.44), bevel=0.04)
        b.box("rustic_enamel", (x * 0.96, 0.16, 1.24), (0.30, 1.18, 0.32), bevel=0.04)
        # Dual horizontal hydraulic stabilizer cylinders & steel actuator shaft.
        b.cyl("iron", (x * 1.05, -0.84, 0.82), (x * 1.05, 0.32, 0.82), 0.12, 10)
        b.cyl("rustic_steel", (x * 1.05, -1.04, 0.82), (x * 1.05, 0.52, 0.82), 0.065, 8)
        # Side louvered motor canister + brass pulley hub.
        b.cyl("iron", (x * 1.06, -0.52, 0.56), (x * 1.06, 0.02, 0.56), 0.22, 10)
        b.cyl("rustic_copper", (x * 1.06, -0.46, 0.56), (x * 1.06, -0.04, 0.56), 0.232, 10, caps=False)
        b.cyl("rustic_brass", (x * 1.12, -0.82, 0.38), (x * 1.18, -0.82, 0.38), 0.16, 10)
        b.box("gunmetal", (x * 0.88, 1.30, 0.66), (0.20, 0.34, 1.02), bevel=0.02)
        b.cyl("rustic_steel", (x * 0.80, 1.30, 1.18), (x * 1.00, 1.30, 1.18), 0.16, 10)

    # Open south/front bevel-gear gimbal gearbox bay (distinctive silhouette in ref-north/east).
    b.box("black", (0.02, -0.84, 0.44), (1.32, 0.88, 0.52))
    for sx in (-1, 1):
        b.box("gunmetal", (sx * 0.66 + 0.02, -0.84, 0.58), (0.12, 0.96, 0.84), bevel=0.02)
        _rivet_row(b, "rustic_steel", (sx * 0.66 + 0.02, -1.32, 0.24), (sx * 0.66 + 0.02, -1.32, 0.92), 4)
    # Exposed meshing bevel gears inside front bay.
    _bevel_gear(b, (-0.26, -0.84, 0.56), (0, 1, 0), 0.25, 0.19, 0.12, n_teeth=12, mat="rustic_steel", hub_mat="iron")
    _bevel_gear(b, (0.30, -0.84, 0.60), (0, 1, 0), 0.28, 0.22, 0.12, n_teeth=14, mat="rustic_steel", hub_mat="iron")
    _bevel_gear(b, (0.02, -0.78, 0.98), (0, 0, 1), 0.22, 0.15, 0.14, n_teeth=12, mat="gunmetal", hub_mat="iron")
    _bevel_gear(b, (0.02, -0.58, 0.64), (0, 1, 0), 0.22, 0.16, 0.14, n_teeth=12, mat="gunmetal", hub_mat="iron")
    b.cyl("iron", (0.02, -1.16, 0.72), (0.02, -0.40, 0.72), 0.06, 8)
    b.box("iron", (0.02, -1.24, 0.26), (1.36, 0.14, 0.20))

    # Braided crimson umbilical hoses & thin red/green sensor wires.
    _bellows_hose(b, "hose_crimson", [(-1.26, 0.28, 0.34), (-1.26, -0.56, 0.34), (-0.98, -1.20, 0.28), (-0.56, -1.32, 0.28)], 0.095, segs=8, amp=0.14)
    _bellows_hose(b, "hose_crimson", [(0.48, -1.32, 0.28), (1.00, -1.24, 0.32), (1.28, -0.74, 0.38), (1.24, 0.18, 0.42)], 0.095, segs=8, amp=0.14)
    _bellows_hose(b, "hose_crimson", [(-1.02, 0.56, 1.02), (-0.78, 0.88, 1.38), (-0.54, 0.96, 1.48)], 0.065, segs=7, amp=0.14)
    _bellows_hose(b, "hose_crimson", [(1.02, 0.56, 1.02), (0.82, 0.88, 1.38), (0.58, 0.96, 1.48)], 0.065, segs=7, amp=0.14)
    _cable(b, "rustic_green", [(-0.78, 0.72, 1.24), (-0.82, 0.18, 1.24), (-0.68, -0.42, 0.92)], r=0.020)
    _cable(b, "rustic_red", [(-0.74, 0.72, 1.18), (-0.78, 0.18, 1.18), (-0.64, -0.42, 0.88)], r=0.018)

    # Articulated collector arm parts (collectors.gd + anim_native.cpp contract: NO baked clip).
    hx, hy, hz = COLLECTOR_HEAD_REST
    head = m.part("anim_reach_collector_head", pivot=COLLECTOR_HEAD_REST)
    head.box("rustic_enamel", (hx, hy - 0.05, hz), (0.40, 0.30, 0.26), bevel=0.03)
    head.box("iron", (hx, hy - 0.05, hz - 0.12), (0.30, 0.24, 0.06))
    head.box("iron", (hx, hy + 0.12, hz + 0.02), (0.14, 0.16, 0.12))
    head.cyl("rustic_steel", (hx, hy + 0.14, hz + 0.02), (hx, hy + 0.56, hz + 0.02), 0.070, 8, r2=0.020)
    head.cyl("rustic_brass", (hx, hy + 0.10, hz + 0.02), (hx, hy + 0.18, hz + 0.02), 0.090, 8)

    for side, sx in (("l", -1), ("r", 1)):
        piv = (hx + sx * 0.17, hy + 0.05, hz)
        claw = m.part("anim_reach_collector_claw_" + side, pivot=piv)
        knuckle = (hx + sx * 0.17, hy + 0.05, hz)
        bend = (hx + sx * 0.24, hy + 0.30, hz + 0.02)
        tip = (hx + sx * 0.06, hy + 0.52, hz + 0.03)
        claw.beam("rustic_enamel", knuckle, bend, 0.09, 0.12)
        claw.beam("rustic_steel", bend, tip, 0.07, 0.10)
        claw.beam("rustic_brass", (hx + sx * 0.13, hy + 0.12, hz), (hx + sx * 0.17, hy + 0.30, hz + 0.01), 0.03, 0.08)
        claw.beam("rustic_brass", (hx + sx * 0.17, hy + 0.30, hz + 0.01), (hx + sx * 0.07, hy + 0.48, hz + 0.02), 0.028, 0.07)

    lx, ly, lz = COLLECTOR_LINK_REST
    for ch in COLLECTOR_LINK_NAMES:
        link = m.part("anim_reach_collector_link_" + ch, pivot=COLLECTOR_LINK_REST)
        link.box("rustic_enamel", (lx, ly, lz), (0.34, 0.34, 0.22))
        link.box("iron", (lx, ly - 0.04, lz + 0.11), (0.28, 0.20, 0.07))
        link.cyl("rustic_steel", (lx - 0.19, ly + 0.15, lz + 0.03), (lx + 0.19, ly + 0.15, lz + 0.03), 0.065, 6)

    return m


# ---------------------------------------------------------------------------
# 2. Thruster (4x5+ turbopump spine, heat-blued bell nozzle & 4 Zenith ports)
# ---------------------------------------------------------------------------

THRUSTER_PORTS = (
    ((-2.0, 2.0), (-1, 0)),  # fuel_fluid_box west (-1.5, -2)
    ((2.0, 2.0), (1, 0)),    # oxidizer_fluid_box east (1.5, -2)
    ((-2.0, 0.0), (-1, 0)),  # oxidizer_fluid_box west (-1.5, 0)
    ((2.0, 0.0), (1, 0)),    # fuel_fluid_box east (1.5, 0)
)


def _tilted_bell_pt(pt):
    """Apply thruster bell tilt: -20 deg around X, then translate (0, -3.07, -0.98)."""
    x, y, z = rotate(pt, (radians(-20.0), 0.0, 0.0))
    return (x, y - 3.07, z - 0.98)


def build_thruster(profile="zenith"):
    """Factorio 2.1 HR thruster: space-platform turbopump spine, ribbed bell & 4 Zenith ports."""
    m = Model("thruster", seconds=2.13)
    b = m.body

    # 4 exact Factorio 2.1 fluid ports (W/E at Y=+2.0 and Y=0.0, Zenith horizontal=True).
    for face, normal in THRUSTER_PORTS:
        coupling(b, face, normal, profile, horizontal=True)
        # Elbow manifold feeding inward from port coupling into turbopump spine.
        nx, ny = normal
        in_x = face[0] - nx * 0.25
        mid_x = face[0] - nx * 0.72
        curved_pipe(
            b, "gunmetal",
            [(in_x, face[1], 0.50), (mid_x, face[1], 0.50), (mid_x * 0.68, face[1] - 0.24, 0.78)],
            0.13, n=8, bend_r=0.14, flange_mat="iron",
        )

    # Space-platform structural rails & side equipment frames (stay strictly inside |X| <= 1.96).
    b.box("charcoal", (0.0, 0.10, 0.06), (2.56, 4.66, 0.12))
    b.box("iron", (0.0, 2.08, 0.44), (2.28, 0.54, 0.72), bevel=0.03)
    for sx in (-1, 1):
        b.box("iron", (sx * 1.66, -1.78, 0.34), (0.50, 1.88, 0.52), bevel=0.03)
        b.box("gunmetal", (sx * 1.48, 1.28, 0.30), (0.48, 0.48, 0.44), bevel=0.03)
        b.box("iron", (sx * 1.32, 0.08, 0.36), (0.54, 1.88, 0.56), bevel=0.03)
        # Vertical heat-exchanger drums & lateral frame ribs along sides.
        for k in range(3):
            b.cyl("rustic_steel", (sx * 1.34, -0.58 + k * 0.58, 0.60), (sx * 1.34, -0.58 + k * 0.58, 0.84), 0.12, 8)
        for k in range(6):
            b.cyl("charcoal", (sx * 1.50, -2.56 + k * 0.30, 0.62), (sx * 1.88, -2.56 + k * 0.30, 0.62), 0.12, 8)

    # Twin north helical gimbal shock absorbers (Y=+2.12, X=+-0.58).
    for sx in (-1, 1):
        gx, gy = sx * 0.58, 2.12
        b.cyl("iron", (gx, gy, 0.52), (gx, gy, 1.18), 0.13, 8)
        for k in range(5):
            zk = 0.58 + k * 0.11
            b.cyl("rustic_steel", (gx, gy, zk), (gx, gy, zk + 0.06), 0.23, 12)

    # Main central turbopump housing & riveted cream/tan dorsal spine.
    spine_pts = [
        (-0.98, -1.58, 0.10), (0.98, -1.58, 0.10), (1.22, 0.18, 0.10),
        (1.08, 1.86, 0.10), (-1.08, 1.86, 0.10), (-1.22, 0.18, 0.10),
    ]
    b.prism("charcoal", spine_pts, (0.0, 0.0, 0.78))
    hood_pts = [
        (-0.56, 0.36, 0.84), (0.56, 0.36, 0.84), (0.84, 1.02, 0.84),
        (0.92, 1.86, 0.84), (-0.92, 1.86, 0.84), (-0.84, 1.02, 0.84),
    ]
    b.prism("rustic_enamel", hood_pts, (0.0, 0.0, 0.16))
    b.box("rustic_enamel", (0.0, 0.94, 1.06), (0.50, 1.66, 0.22), bevel=0.04)
    for sx in (-1, 1):
        _rivet_row(b, "rustic_steel", (sx * 0.60, 1.76, 1.01), (sx * 0.74, 0.74, 1.01), 5)
        _rivet_row(b, "rustic_steel", (sx * 0.28, 1.70, 1.18), (sx * 0.28, 0.20, 1.18), 6)
        b.box("rustic_steel", (sx * 0.88, 1.48, 0.92), (0.18, 0.58, 0.22))

    # Central cream preburner dome & metallic turbopump manifold cylinders.
    _uv_sphere(b, "rustic_enamel", (-0.14, -0.88, 0.96), 0.32, segs=12, rings=6, scale=(0.95, 1.38, 0.65))
    b.cyl("rustic_steel", (-0.14, -0.44, 0.96), (-0.14, -0.32, 0.96), 0.15, 10)
    for x, y0, y1, z, r in (
        (-0.54, -0.30, 0.56, 0.98, 0.12), (0.34, -0.10, 0.88, 1.02, 0.13),
        (0.74, -0.78, 0.20, 0.92, 0.10), (-0.92, -0.58, 0.20, 0.90, 0.095),
    ):
        b.cyl("gunmetal", (x, y0, z), (x, y1, z), r, 8)
        b.cyl("iron", (x, y0, z), (x, y0 + 0.06, z), r * 1.25, 8)
        b.cyl("iron", (x, y1 - 0.06, z), (x, y1, z), r * 1.25, 8)

    # Corner header tanks with blued steel caps (NW/NE/SW/SE).
    for x, y in ((-1.42, 0.86), (1.42, 0.86), (-1.46, -0.92), (1.46, -0.92)):
        b.cyl("gunmetal", (x, y, 0.24), (x, y, 0.86), 0.28, 12)
        b.cyl("rustic_blue", (x, y, 0.86), (x, y, 0.93), 0.23, 12)

    # Copper/brown corrugated fuel hoses & instrumentation cables over spine.
    for pts, rad in (
        ([(-1.18, 0.82, 0.72), (-0.60, 0.52, 1.12), (-0.20, -0.18, 1.06), (-0.10, -0.88, 0.92)], 0.088),
        ([(1.18, 0.96, 0.72), (0.70, 0.58, 1.12), (0.30, -0.18, 1.06), (0.14, -0.88, 0.92)], 0.088),
        ([(-0.28, -0.48, 1.12), (-0.24, -1.36, 0.94), (-0.38, -1.86, 0.64)], 0.075),
        ([(0.28, -0.48, 1.12), (0.34, -1.36, 0.94), (0.48, -1.86, 0.64)], 0.075),
        ([(1.22, 0.10, 0.80), (0.98, -0.15, 1.08), (0.58, -0.20, 1.04)], 0.082),
    ):
        _bellows_hose(b, "hose_brown", pts, rad, segs=7, amp=0.14)
    _cable(b, "arc", [(0.58, 1.56, 1.06), (0.54, 0.80, 1.10), (0.44, -0.20, 1.06), (0.18, -1.16, 0.94)], r=0.022)
    _cable(b, "rustic_red", [(-1.18, 0.80, 0.84), (-0.74, 0.60, 0.98), (-0.38, 0.40, 0.98)], r=0.022)
    _cable(b, "arc", [(-1.18, 0.96, 0.88), (-0.78, 0.86, 1.06), (-0.28, 0.68, 1.06)], r=0.022)

    # South cream gimbal bracket band & actuator coils above nozzle throat.
    b.box("rustic_enamel", (0.0, -1.92, 0.42), (2.68, 0.64, 0.66), bevel=0.04)
    _rivet_row(b, "rustic_steel", (-1.22, -2.25, 0.64), (1.22, -2.25, 0.64), 10)
    for sx in (-1, 1):
        b.box("iron", (sx * 1.04, -1.88, 0.82), (0.38, 0.38, 0.22))
        b.cyl("rustic_steel", (sx * 1.04, -1.88, 0.93), (sx * 1.04, -1.88, 1.02), 0.10, 8)
        # Sloping heavy side support trusses onto bell throat.
        b.beam("iron", (sx * 1.66, -2.85, 0.28), (sx * 1.72, -4.16, 0.08), 0.28, 0.20)
    b.prism("iron", [(-1.72, -3.92, 0.88), (-1.72, -3.72, 1.38), (-1.72, -2.20, 0.74), (-1.72, -2.20, 0.10), (-1.72, -3.20, 0.10)], (3.44, 0.0, 0.0))

    # Massive ribbed regenerative-cooled bell nozzle hanging south & tilted 20 deg up toward viewer.
    n_seg, bell_len = 5, 2.00
    n_circ = 24
    def bell_rad(s):
        return 0.88 + 1.00 * (s ** 1.55)

    bell_rings_out = []
    bell_rings_in = []
    for i in range(n_seg + 1):
        s = i / n_seg
        yb = -bell_len * s
        r_out = bell_rad(s)
        r_in = r_out - 0.08
        ring_o, ring_i = [], []
        for k in range(n_circ):
            a = k * tau / n_circ
            ca, sa = cos(a), sin(a)
            ring_o.append(_tilted_bell_pt((r_out * ca, yb, r_out * sa)))
            ring_i.append(_tilted_bell_pt((r_in * ca, yb, r_in * sa)))
        bell_rings_out.append(ring_o)
        bell_rings_in.append(ring_i)
        # Circumferential steel stiffening hoop on bell exterior.
        if i > 0:
            r_band = r_out + 0.045
            b_pts_a, b_pts_b = [], []
            for k in range(n_circ):
                a = k * tau / n_circ
                ca, sa = cos(a), sin(a)
                b_pts_a.append(_tilted_bell_pt((r_band * ca, yb + 0.045, r_band * sa)))
                b_pts_b.append(_tilted_bell_pt((r_band * ca, yb - 0.045, r_band * sa)))
            for k in range(n_circ):
                kn = (k + 1) % n_circ
                b.face("rustic_steel", [b_pts_a[k], b_pts_b[k], b_pts_b[kn], b_pts_a[kn]])

    for i in range(n_seg):
        ro0, ro1 = bell_rings_out[i], bell_rings_out[i + 1]
        ri0, ri1 = bell_rings_in[i], bell_rings_in[i + 1]
        for k in range(n_circ):
            kn = (k + 1) % n_circ
            b.face("iron", [ro0[k], ro1[k], ro1[kn], ro0[kn]])
            b.face("charcoal", [ri0[kn], ri1[kn], ri1[k], ri0[k]])
    # Lip rim connecting outer & inner bell shells.
    for k in range(n_circ):
        kn = (k + 1) % n_circ
        b.face("gunmetal", [bell_rings_out[-1][k], bell_rings_in[-1][k], bell_rings_in[-1][kn], bell_rings_out[-1][kn]])

    # Internal cooling channel ribs inside mouth.
    for k in range(16):
        a = k * tau / 16
        ca, sa = cos(a), sin(a)
        b.beam("gunmetal", _tilted_bell_pt((1.18 * ca, -0.82, 1.18 * sa)),
               _tilted_bell_pt((1.76 * ca, -1.94, 1.76 * sa)), 0.055, 0.075)
    # Deep throat plate & hot glow ring.
    b.cyl("iron", _tilted_bell_pt((0.0, 0.08, 0.0)), _tilted_bell_pt((0.0, -0.16, 0.0)), 0.88, 16)
    b.cyl("hot", _tilted_bell_pt((0.0, -0.16, 0.0)), _tilted_bell_pt((0.0, -0.22, 0.0)), 0.82, 16)

    # Heat-blued petaled deflector shields around nozzle perimeter (3 top, 2 side, 2 bottom).
    d_dir = unit((0.0, -0.60, -0.80))
    chambers = []
    petal_specs = (
        (-0.94, (-3.88, 1.28), 0.72), (-0.04, (-3.88, 1.34), 0.72), (0.90, (-3.88, 1.28), 0.72),
        (-1.68, (-4.28, 0.20), 1.85), (1.68, (-4.28, 0.20), 1.85),
        (-0.78, (-5.42, -1.58), 0.42), (0.46, (-5.42, -1.58), 0.42),
    )
    for px, (py0, pz0), plen in petal_specs:
        p0 = (px, py0, pz0)
        p_mid = add(p0, mul(d_dir, plen * 0.65))
        p_tip = add(p0, mul(d_dir, plen))
        b.cyl("gunmetal", p0, p_mid, 0.24, 8, r2=0.29)
        b.cyl("rustic_blue", p_mid, p_tip, 0.30, 8, r2=0.31)
        chambers.append(p_tip)
    for px in (-0.94, -0.04, 0.90):
        b.box("rustic_enamel", (px, -3.54, 1.34), (0.60, 0.54, 0.44), bevel=0.04)
        b.pipe("gunmetal", [(px * 0.8, -2.20, 0.50), (px, -3.28, 1.08), (px, -3.84, 1.28)], 0.075, 6)

    # Glowing flame & subtle nozzle-mouth plume (tucked cleanly at bell throat so heat-blued nozzle reads!).
    flame = m.part("anim_glow_flame")
    flame.cyl("molten", _tilted_bell_pt((0.0, -0.22, 0.0)), _tilted_bell_pt((0.0, -0.32, 0.0)), 0.80, 16)
    for c_pt in chambers:
        flame.cyl("arc", c_pt, add(c_pt, mul(d_dir, 0.06)), 0.25, 8)

    plume = m.part("anim_glow_plume")
    p_start = _tilted_bell_pt((0.0, -0.50, 0.0))
    plume.cyl("cyan", p_start, add(p_start, (0.0, -1.35, 0.0)), 0.58, 12, r2=0.10, caps=False)
    plume.cyl("arc", p_start, add(p_start, (0.0, -1.05, 0.0)), 0.36, 10, r2=0.06, caps=False)

    return m


# ---------------------------------------------------------------------------
# 3. Agricultural Tower (3x3 Gleba dome + mast + rotating crane turret)
# ---------------------------------------------------------------------------

AT_MAST_XY = (0.50, 0.55)
AT_CRANE_PIVOT = (0.50, 0.55, 4.00)


def build_agricultural_tower():
    """Factorio 2.1 HR agricultural-tower: Gleba conservatory dome, mast & CraneTurret."""
    m = Model("agricultural-tower", seconds=16.0)
    b = m.body

    dx, dy, dz = -0.43, 0.0, 1.22
    # Squat bronze/patina pedestal under conservatory dome with olive armor panels.
    _revolved(b, "patina", (dx, dy), [(1.10, 0.0), (1.10, 0.88), (1.00, 1.04), (0.97, dz), (0.0, dz)], segs=18)
    _revolved(b, "rustic_copper", (dx, dy), [(1.03, 0.98), (1.03, 1.10)], segs=18)
    for a_deg in range(170, 345, 35):
        a = radians(a_deg)
        b.box("rustic_olive", (dx + 1.10 * cos(a), dy + 1.10 * sin(a), 0.50), (0.38, 0.06, 0.50), rot=(0, 0, a + pi * 0.5))
    # Front porthole exhaust fan box.
    b.box("iron", (-0.82, -0.92, 0.48), (0.44, 0.20, 0.44), bevel=0.02)
    b.cyl("charcoal", (-0.82, -1.03, 0.48), (-0.82, -1.00, 0.48), 0.16, 12)
    for k in range(3):
        a = k * tau / 3
        b.box("rustic_steel", (-0.82, -1.04, 0.48), (0.04, 0.02, 0.24), rot=(0, a, 0))

    # Smoked glass conservatory dome + internal bio-core + copper meridian ribs & steel equatorial hoop.
    # Internal hydroponic core visible through smoked glass.
    b.cyl("iron", (dx, dy, dz - 0.04), (dx, dy, dz + 0.16), 0.56, 12)
    b.cyl("moss", (dx, dy, dz + 0.16), (dx, dy, dz + 0.44), 0.42, 12, r2=0.30)
    b.cyl("lime", (dx, dy, dz + 0.34), (dx, dy, dz + 0.50), 0.24, 10)
    b.cyl("rustic_copper", (dx, dy, dz + 0.48), (dx, dy, dz + 0.78), 0.10, 8)
    _uv_sphere(b, "glass", (dx, dy, dz), 1.00, segs=22, rings=7, z_clip=dz, scale=(1.0, 1.0, 0.84))
    _dome_ribs(b, "rustic_copper", (dx, dy, dz), 1.01, 0.85, n_ribs=6, segs=7, r_tube=0.024)
    _revolved(b, "rustic_copper", (dx, dy), [(1.04, dz), (1.07, dz + 0.04), (1.04, dz + 0.08)], segs=20)
    b.cyl("rustic_copper", (dx, dy, dz + 0.82), (dx, dy, dz + 0.90), 0.12, 10)
    # Equatorial rivet ring around dome collar.
    for k in range(18):
        a = k * tau / 18
        b.box("rustic_steel", (dx + 1.07 * cos(a), dy + 1.07 * sin(a), dz + 0.04), (0.03, 0.03, 0.03))

    # Circumferential steel pipe around dome belly + SE outlet block + spoked corner wheel drums.
    hoop = [(dx + 0.95 * cos(radians(185 + i * 20)), dy + 0.95 * sin(radians(185 + i * 20)), dz + 0.30) for i in range(9)]
    b.pipe("rustic_steel", hoop, 0.035, 6)
    for q in hoop[1::2]:
        b.box("iron", q, (0.07, 0.07, 0.07))
    curved_pipe(b, "rustic_steel", [(-1.42, -0.28, 1.02), (-1.04, -0.84, 1.02), (-0.38, -1.06, 1.02), (0.24, -0.84, 1.00), (0.35, -0.60, 0.72)],
                0.038, n=6, bend_r=0.14, flanges=False)
    b.cyl("iron", (0.35, -0.86, 0.62), (0.35, -0.62, 0.62), 0.22, 10)
    # Bottom side wheel/drum caps with radial spokes seen in ref-east/west.
    for sx in (-1, 1):
        b.cyl("gunmetal", (sx * 1.40, 0.0, 0.32), (sx * 1.54, 0.0, 0.32), 0.28, 14)
        b.cyl("rustic_steel", (sx * 1.52, 0.0, 0.32), (sx * 1.58, 0.0, 0.32), 0.12, 8)
        for k in range(4):
            a = k * tau / 8
            b.box("rustic_steel", (sx * 1.55, 0.0, 0.32), (0.03, 0.44, 0.04), rot=(a, 0, 0))

    # Tall NE octagonal green tower mast + steel clamp bands, exposed gears & splayed gusset legs.
    mx, my = AT_MAST_XY
    _revolved(b, "rustic_olive", (mx, my), [(0.40, 0.0), (0.40, 0.50), (0.33, 0.60), (0.33, 4.00), (0.27, 4.00), (0.27, 3.70)],
              segs=8, a0=pi / 8, a1=tau + pi / 8)
    for zb in (1.50, 2.60, 3.55):
        _revolved(b, "rustic_steel", (mx, my), [(0.355, zb), (0.355, zb + 0.16)], segs=8, a0=pi / 8, a1=tau + pi / 8)
        _rivet_row(b, "rustic_enamel", (mx - 0.24, my - 0.34, zb + 0.08), (mx + 0.24, my - 0.34, zb + 0.08), 4)
    b.box("moss", (mx, my - 0.34, 1.80), (0.36, 0.10, 3.16))
    b.box("patina", (mx + 0.46, my - 0.38, 0.94), (0.56, 0.44, 1.88), bevel=0.03)
    b.box("rustic_olive", (mx + 0.46, my - 0.61, 1.00), (0.44, 0.04, 1.20))
    b.beam("rustic_olive", (mx - 0.28, my - 0.10, 3.00), (mx - 0.55, my - 0.25, 0.0), 0.18, 0.08)
    b.beam("rustic_olive", (mx + 0.30, my - 0.15, 2.90), (mx + 0.55, my - 0.40, 0.0), 0.18, 0.08)
    # Exposed meshing hoist gears & linkage rods on mast south face.
    gear_wheel(b, (mx - 0.10, my - 0.42, 2.38), (0, 1, 0), 12, 0.028, 0.06, 0.06, spokes=4,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="iron")
    gear_wheel(b, (mx + 0.14, my - 0.42, 2.16), (0, 1, 0), 10, 0.024, 0.06, 0.04, spokes=0,
               rim_mat="rustic_brass", face_mat="gunmetal", hub_mat="iron")
    b.beam("rustic_steel", (mx + 0.34, my - 0.24, 2.30), (mx + 0.56, my - 0.42, 2.75), 0.04, 0.04)
    b.beam("rustic_steel", (mx + 0.56, my - 0.42, 2.75), (mx + 0.24, my - 0.26, 3.04), 0.04, 0.04)
    b.cyl("lime", (mx, my + 0.34, 3.64), (mx, my + 0.34, 3.82), 0.075, 8)

    # East control cabinet & SE machinery block with riveted plates & vent louvers.
    b.box("patina", (1.22, -0.32, 0.52), (0.54, 0.74, 1.04), bevel=0.03)
    b.box("rustic_olive", (1.22, -0.70, 0.60), (0.42, 0.04, 0.68))
    _rivet_row(b, "rustic_steel", (1.04, -0.72, 0.90), (1.40, -0.72, 0.90), 4)
    b.box("patina", (1.00, -0.68, 0.40), (0.98, 0.74, 0.80), bevel=0.03)
    for k in range(4):
        b.box("charcoal", (0.64 + k * 0.22, -1.06, 0.42), (0.12, 0.03, 0.52))
    b.box("rustic_olive", (1.06, -0.90, 0.78), (0.22, 0.20, 1.54))

    # Corrugated orange-brown hoses snaking to grounded flange sockets + south hose reel.
    for pts, rad, sock in (
        ([(0.36, -0.84, 0.62), (0.30, -1.14, 0.32), (-0.10, -1.40, 0.22), (-0.66, -1.58, 0.22)], 0.19, False),
        ([(-1.20, -0.44, 0.60), (-1.34, -0.84, 0.30), (-1.30, -1.28, 0.16)], 0.11, True),
        ([(-1.10, -0.78, 0.50), (-1.24, -1.18, 0.25), (-1.18, -1.80, 0.16)], 0.10, True),
        ([(-0.80, -0.94, 0.45), (-0.88, -1.28, 0.22), (-0.82, -1.80, 0.16)], 0.11, True),
        ([(mx - 0.30, my, 2.85), (0.20, 0.45, 2.65), (-0.10, 0.30, 2.45), (-0.45, 0.15, 2.18)], 0.095, False),
        ([(mx + 0.30, my - 0.15, 2.80), (mx + 0.35, my - 0.30, 2.20), (1.20, -0.40, 0.85), (1.28, -1.70, 0.22)], 0.17, True),
        ([(mx + 0.10, my - 0.40, 2.40), (0.70, -0.20, 1.40), (0.68, -0.80, 0.90), (0.68, -1.70, 0.24)], 0.19, True),
        ([(mx - 0.30, my, 1.40), (mx - 0.50, my - 0.20, 1.80), (mx - 0.25, my - 0.45, 2.10)], 0.07, False),
    ):
        _bellows_hose(b, "hose_brown", pts, rad, segs=8, amp=0.14)
        if sock:
            gx, gy, gz = pts[-1]
            b.cyl("iron", (gx, gy, 0.0), (gx, gy, gz + 0.06), rad * 1.32, 10)
    curved_pipe(b, "rustic_copper", [(mx + 0.37, my + 0.05, 3.50), (mx + 0.41, my - 0.05, 2.60), (mx + 0.38, my - 0.20, 1.80)],
                0.055, n=6, bend_r=0.12, flanges=False)

    # Front hose reel standing on south edge.
    b.cyl("iron", (0.0, -2.02, 0.48), (0.0, -1.82, 0.48), 0.48, 16)
    b.cyl("gunmetal", (0.0, -2.06, 0.48), (0.0, -2.02, 0.48), 0.36, 16)
    b.cyl("rustic_steel", (0.0, -2.10, 0.48), (0.0, -2.05, 0.48), 0.11, 8)
    for k in range(3):
        b.box("rustic_steel", (0.0, -2.05, 0.48), (0.66, 0.03, 0.04), rot=(0, k * pi / 3, 0))

    # Rotating gantry crane turret (CraneTurret -> baked "working" clip).
    crane = m.part("CraneTurret", pivot=AT_CRANE_PIVOT, axis=Z, motion=lambda t: (ZERO, tau * t))
    z0 = 3.70
    crane.cyl("iron", (mx, my, z0), (mx, my, z0 + 0.16), 0.30, 14)
    _revolved(crane, "rustic_olive", (mx, my), [(0.30, z0 + 0.16), (0.30, z0 + 0.30), (0.24, z0 + 0.40), (0.0, z0 + 0.43)], segs=14)
    _bellows_hose(crane, "hose_brown", [(mx - 0.30, my, z0 + 0.36), (mx, my - 0.34, z0 + 0.38), (mx + 0.30, my, z0 + 0.36)], 0.048, segs=6, amp=0.12)

    # Articulated dual-chord truss crane boom extending south (-Y) from mast top, carrying planter claw basket.
    tip = (mx, my - 2.12, z0 + 0.72)
    for sx in (-0.08, 0.08):
        crane.beam("rustic_olive", (mx + sx, my - 0.20, z0 + 0.35), (tip[0] + sx * 0.7, tip[1], tip[2]), 0.08, 0.14)
        crane.beam("rustic_steel", (mx + sx, my - 0.20, z0 + 0.50), (tip[0] + sx * 0.7, tip[1] + 0.18, tip[2] + 0.12), 0.045, 0.045)
    for k in range(5):
        t_b = k / 4.0
        bx_k = mx
        by_k = my - 0.35 - t_b * 1.55
        bz_k = z0 + 0.38 + t_b * 0.32
        crane.beam("rustic_steel", (bx_k - 0.08, by_k, bz_k), (bx_k + 0.08, by_k, bz_k), 0.035, 0.035)
    crane.beam("rustic_steel", (mx, my - 0.60, z0 + 0.50), (mx, my - 0.60, z0 + 0.96), 0.055, 0.055)
    crane.beam("rustic_steel", (mx, my - 0.60, z0 + 0.96), (tip[0], tip[1] + 0.10, tip[2] + 0.10), 0.045, 0.045)
    crane.cyl("rustic_copper", (mx, my - 0.28, z0 + 0.28), (mx, my - 1.15, z0 + 0.44), 0.05, 8)
    # Dangling telescopic drop arm & riveted 4-jaw planter claw basket.
    crane.cyl("rustic_steel", (tip[0], tip[1], tip[2] - 1.16), (tip[0], tip[1], tip[2]), 0.068, 10)
    crane.cyl("iron", (tip[0], tip[1], tip[2] - 0.14), (tip[0], tip[1], tip[2] + 0.06), 0.12, 10)
    crane.cyl("rustic_copper", (tip[0], tip[1], tip[2] - 1.28), (tip[0], tip[1], tip[2] - 1.14), 0.12, 10)
    crane.cyl("rustic_olive", (tip[0], tip[1], tip[2] - 1.62), (tip[0], tip[1], tip[2] - 1.28), 0.28, 12, r2=0.17)
    for k in range(4):
        a = k * tau / 4 + pi / 4
        crane.beam("patina", (tip[0] + 0.18 * cos(a), tip[1] + 0.18 * sin(a), tip[2] - 1.48),
                   (tip[0] + 0.20 * cos(a), tip[1] + 0.20 * sin(a), tip[2] - 1.90), 0.085, 0.05)
        crane.box("rustic_steel", (tip[0] + 0.24 * cos(a), tip[1] + 0.24 * sin(a), tip[2] - 1.62), (0.04, 0.04, 0.04))
    crane.cyl("lime", (tip[0], tip[1], tip[2] - 1.66), (tip[0], tip[1], tip[2] - 1.56), 0.11, 10)

    return m


# ---------------------------------------------------------------------------
# 4. Biolab (5x5 organic dome + geodesic cage, pumping bellows & 4 dipping vials)
# ---------------------------------------------------------------------------

def build_biolab():
    """Factorio 2.1 HR biolab: fleshy dome in steel geodesic cage, bellows, vials & vats."""
    m = Model("biolab", seconds=2.667)
    b = m.body

    cx, cy, zb = 0.0, -0.12, 0.46
    rx, hz = 1.78, 1.18

    # Heavy octagonal/circular pewter & iron plinth ring.
    _revolved(b, "bio_pewter", (cx, cy), [(2.02, 0.0), (2.02, 0.30), (1.90, zb), (0.0, zb)], segs=20)
    _revolved(b, "iron", (cx, cy), [(2.05, 0.14), (2.05, 0.24)], segs=20)

    # Central fleshy organic dome + recessed bio-luminescent pockets.
    _uv_sphere(b, "biolab_flesh", (cx, cy, zb), rx - 0.06, segs=18, rings=6, z_clip=zb, scale=(1.0, 1.0, (hz - 0.06) / (rx - 0.06)))
    for i in range(12):
        a = i * 2.39996
        el = 0.18 + 0.62 * (i / 12.0)
        r = (rx - 0.16) * cos(el)
        lz = zb + (hz - 0.14) * sin(el)
        mat = "biolab_flesh" if i % 3 else "biolab_flesh_dark"
        _uv_sphere(b, mat, (cx + r * cos(a), cy + r * sin(a), lz), 0.32, segs=8, rings=4, scale=(1.0, 1.0, 0.62))

    # Geodesic steel lattice cage (8 meridians + 2 latitude rings + riveted hubs).
    def on_dome(a, el, out=0.06):
        return (
            cx + (rx + out) * cos(el) * cos(a),
            cy + (rx + out) * cos(el) * sin(a),
            zb + (hz + out) * sin(el),
        )

    for k in range(8):
        a = radians(k * 45.0 + 22.5)
        b.pipe("steel", [on_dome(a, radians(e)) for e in range(0, 91, 15)], 0.052, n=6)
        q_foot = on_dome(a, radians(6), 0.05)
        b.box("bio_pewter", q_foot, (0.22, 0.06, 0.30), rot=(0, 0, a + pi * 0.5))
        q_mid = on_dome(a, radians(40), 0.08)
        b.box("steel", q_mid, (0.16, 0.05, 0.16), rot=(0, 0, a + pi * 0.5))
    for el_deg in (25.0, 55.0):
        el = radians(el_deg)
        b.pipe("steel", [on_dome(radians(k * 22.5), el) for k in range(17)], 0.048, n=5)
        for k in range(8):
            a = radians(k * 45.0 + 22.5)
            q = on_dome(a, el, 0.09)
            b.cyl("rustic_steel", (q[0], q[1], q[2] - 0.04), (q[0], q[1], q[2] + 0.04), 0.095, 8)
    b.cyl("steel", (cx, cy, zb + hz + 0.04), (cx, cy, zb + hz + 0.16), 0.16, 10)

    # Milky opalescent culture bulbs recessed in geodesic cells (anim_glow_biolab static glow mesh).
    glow = m.part("anim_glow_biolab")
    for a_deg, el in ((30, 0.55), (110, 0.50), (200, 0.60), (300, 0.45), (250, 0.25), (160, 0.85), (0, 0.15)):
        ar = radians(a_deg)
        r = rx * cos(el)
        _uv_sphere(glow, "biolab_bulb", (cx + r * cos(ar), cy + r * sin(ar), zb + hz * sin(el) + 0.02), 0.15, segs=8, rings=4, scale=(1.0, 1.0, 0.7))

    # NW centrifuge column + 4 dipping violet-purple culture vial arms.
    qx, qy = -0.95, 1.65
    b.box("charcoal", (qx + 0.05, qy + 0.08, 0.54), (1.28, 1.16, 1.08), bevel=0.04)
    b.box("charcoal", (-1.80, 1.74, 0.30), (0.70, 1.08, 0.60), bevel=0.04)
    _revolved(b, "bio_pewter", (qx, qy), [(0.30, 1.08), (0.30, 1.44), (0.20, 1.58), (0.20, 2.08), (0.27, 2.14), (0.27, 2.30), (0.0, 2.35)], segs=12)
    b.cyl("rustic_steel", (qx - 0.58, qy - 0.54, 1.08), (qx - 0.58, qy - 0.54, 1.38), 0.24, 10)

    vial_specs = (
        ("VialFW", (-0.64, -0.34, 1.85), (-0.474, 0.0, -0.880), 0.0),
        ("VialFE", (0.64, -0.34, 1.85), (-0.474, 0.0, 0.880), 0.25),
        ("VialBW", (-0.34, 0.30, 2.00), (0.673, 0.0, -0.740), 0.50),
        ("VialBE", (0.34, 0.30, 2.00), (0.673, 0.0, 0.740), 0.75),
    )
    for vname, (ex, ey, ez), ax_g, ph in vial_specs:
        # Convert Godot rotation axis (gx, gy, gz) -> Z-up (gx, -gz, gy).
        ax_z = (ax_g[0], -ax_g[2], ax_g[1])
        piv = (qx, qy, ez - 0.05)
        vp = m.part(vname, pivot=piv, axis=ax_z,
                    motion=lambda t, ph=ph: (ZERO, -0.58 * (0.5 - 0.5 * cos(tau * t + ph * tau))))
        end_pt = (qx + ex, qy + ey, ez)
        vp.beam("rustic_steel", piv, end_pt, 0.06, 0.06)
        _uv_sphere(vp, "biolab_vial", (end_pt[0], end_pt[1], end_pt[2] + 0.10), 0.18, segs=8, rings=5)

    # NE undulating/pumping frosted-silicone bellows chamber (Bellows part).
    bx, by, bz = 1.30, 1.85, 1.72
    a_bel = (bx - 0.55, by - 0.10, bz - 0.25)
    b_bel = (bx + 0.55, by + 0.10, bz + 0.30)
    mid_bel = _lerp(a_bel, b_bel, 0.5)
    b.box("charcoal", (bx + 0.16, by + 0.04, (bz - 0.25) * 0.5), (1.82, 0.86, bz - 0.25), bevel=0.04)
    _bellows_hose(b, "biolab_bellows", [a_bel, mid_bel], 0.38, segs=12, amp=0.14)
    # Fixed inner collar & rear gear behind dome.
    b.cyl("bio_pewter", add(a_bel, (-0.06, -0.01, -0.03)), add(a_bel, (0.04, 0.01, 0.02)), 0.42, 12)
    b.cyl("iron", (0.30, 1.92, 1.50), (0.30, 2.00, 1.50), 0.22, 12)
    b.cyl("rustic_steel", (0.80, 1.60, 1.72), (0.80, 1.60, 1.86), 0.28, 10)

    stroke_vec = mul(unit(sub(a_bel, b_bel)), 0.18)
    bellows = m.part("Bellows", pivot=b_bel, axis=Z,
                     motion=lambda t: (mul(stroke_vec, 0.5 - 0.5 * cos(tau * t)), 0.0))
    _bellows_hose(bellows, "biolab_bellows", [_lerp(a_bel, b_bel, 0.46), b_bel], 0.41, segs=12, amp=0.14)
    bellows.cyl("bio_pewter", add(b_bel, (-0.04, -0.01, -0.02)), add(b_bel, (0.06, 0.01, 0.03)), 0.43, 12)
    bellows.beam("rustic_steel", (bx + 0.68, by, bz + 0.30), (bx + 0.94, by - 0.05, bz + 0.70), 0.08, 0.08)
    bellows.beam("rustic_steel", (bx + 0.94, by - 0.05, bz + 0.70), (bx + 1.08, by - 0.20, bz + 0.45), 0.06, 0.06)
    bellows.beam("rustic_steel", (bx + 0.94, by - 0.05, bz + 0.70), (bx + 1.08, by + 0.14, bz + 0.45), 0.06, 0.06)

    # East machinery stack + gears.
    b.box("charcoal", (2.08, 0.85, 0.82), (0.66, 2.08, 1.64), bevel=0.04)
    b.box("bio_pewter", (2.08, -0.20, 0.92), (0.56, 0.04, 1.04))
    for gz in (0.64, 0.94, 1.24):
        b.cyl("rustic_copper", (2.10, -0.24, gz), (2.10, -0.20, gz), 0.11, 8)
    gear_wheel(b, (2.08, 1.30, 1.68), Z, 12, 0.034, 0.06, 0.10, spokes=4, rim_mat="bio_pewter", face_mat="iron", hub_mat="rustic_steel")
    gear_wheel(b, (2.12, 0.72, 1.68), Z, 10, 0.028, 0.05, 0.06, spokes=0, rim_mat="rustic_copper", face_mat="iron", hub_mat="rustic_steel")

    # South machinery deck + SE fan cooler cabinet (spinning CoolerFan) + blue/green culture vats.
    b.box("charcoal", (0.0, -2.18, 0.15), (4.56, 1.34, 0.30), bevel=0.03)
    b.box("bio_pewter", (1.78, -2.50, 0.68), (1.14, 0.72, 1.34), bevel=0.04)
    b.box("iron", (1.84, -2.87, 0.70), (0.76, 0.04, 0.76))
    b.box("grille", (1.84, -2.88, 0.70), (0.64, 0.04, 0.64))
    fan = m.part("CoolerFan", pivot=(1.84, -2.90, 0.70), axis=(0, 1, 0), motion=lambda t: (ZERO, 3 * tau * t))
    fan.cyl("rustic_steel", (1.84, -2.91, 0.70), (1.84, -2.87, 0.70), 0.07, 8)
    for k in range(5):
        fan.box("rustic_steel", (1.84, -2.89, 0.70), (0.08, 0.02, 0.54), rot=(0, k * pi / 5, 0))
    b.cyl("rustic_steel", (1.75, -2.64, 1.54), (1.75, -2.24, 1.54), 0.28, 12)
    b.cyl("charcoal", (1.75, -2.66, 1.54), (1.75, -2.64, 1.54), 0.22, 10)

    # 4 perimeter culture vats + canisters + braided peristaltic tubes.
    # Vat 1: SE tilted blue vat.
    b.cyl("blue", (1.06, -0.96, 0.94), (1.74, -0.72, 0.94), 0.19, 10)
    b.cyl("rustic_steel", (0.98, -0.99, 0.94), (1.08, -0.95, 0.94), 0.22, 10)
    b.cyl("rustic_steel", (1.72, -0.73, 0.94), (1.82, -0.69, 0.94), 0.22, 10)
    # Vat 2: S-SE vertical blue vat.
    b.cyl("blue", (1.26, -2.74, 0.06), (1.26, -2.74, 0.78), 0.14, 10)
    b.cyl("rustic_steel", (1.26, -2.74, 0.0), (1.26, -2.74, 0.10), 0.16, 10)
    b.cyl("rustic_steel", (1.26, -2.74, 0.74), (1.26, -2.74, 0.84), 0.16, 10)
    # Vat 3: SW upright dark-green culture vat + tall verdigris canister.
    b.cyl("verdigris", (-2.14, -1.54, 0.0), (-2.14, -1.54, 0.30), 0.28, 10)
    b.cyl("rustic_green", (-2.14, -1.54, 0.30), (-2.14, -1.54, 0.76), 0.27, 10)
    b.cyl("verdigris", (-2.14, -1.54, 0.76), (-2.14, -1.54, 1.00), 0.28, 10)
    _revolved(b, "verdigris", (-0.80, -2.68), [(0.24, 0.0), (0.29, 0.06), (0.29, 1.78), (0.20, 1.84), (0.0, 1.84)], segs=12)
    b.cyl("iron", (-0.80, -2.68, 0.15), (-0.80, -2.68, 0.22), 0.30, 12)
    b.cyl("iron", (-0.80, -2.68, 1.64), (-0.80, -2.68, 1.71), 0.30, 12)
    # Vat 4: SW angled dark-green vat capsule + green reservoir.
    b.cyl("verdigris", (-1.58, -2.02, 0.32), (-2.04, -2.62, 0.32), 0.28, 10)
    b.box("rustic_green", (-1.42, -2.18, 0.40), (0.72, 0.66, 0.78), bevel=0.03)
    b.box("rustic_green", (-1.42, -2.18, 0.36), (0.56, 0.50, 0.56))
    b.box("bio_pewter", (-0.20, -2.66, 0.30), (0.48, 0.42, 0.60), bevel=0.02)
    b.box("bio_pewter", (0.74, -2.62, 0.34), (0.58, 0.46, 0.68), bevel=0.02)
    b.box("charcoal", (-1.94, -0.14, 0.35), (0.68, 2.24, 0.70), bevel=0.04)

    # Braided peristaltic hoses feeding canisters into brain dome + fleshy base roots.
    for pa, pb in (
        ((-2.14, -1.54, 1.00), (-1.40, -0.90, 1.00)),
        ((-0.80, -2.68, 1.84), (-0.60, -1.60, 1.30)),
        ((-2.08, -0.30, 0.60), (-1.74, 0.0, 0.90)),
    ):
        mid_p = (0.5 * (pa[0] + pb[0]), 0.5 * (pa[1] + pb[1]), max(pa[2], pb[2]) + 0.34)
        _bellows_hose(b, "rubber", [pa, _lerp(pa, mid_p, 0.5), mid_p, _lerp(mid_p, pb, 0.5), pb], 0.082, segs=6, amp=0.14)

    for fx, fy, fs in ((-1.92, 0.40, 0.32), (-1.68, -1.00, 0.36), (-1.92, 1.28, 0.32),
                       (1.98, -0.80, 0.32), (-1.20, -1.58, 0.32), (0.60, -1.82, 0.28), (-0.20, -2.06, 0.32)):
        _uv_sphere(b, "biolab_flesh_dark" if fx < -1.4 else "biolab_flesh", (fx, fy, fs * 0.75), fs, segs=7, rings=4, scale=(1.2, 1.0, 0.7))

    return m


# ---------------------------------------------------------------------------
# 5. Train Stop (2x2 east cabinet, lattice mast & cantilevered west rail gantry)
# ---------------------------------------------------------------------------

def build_train_stop():
    """Factorio 2.1 HR train-stop: bolted east cabinet, lattice mast & cantilevered rail gantry."""
    m = Model("train-stop", seconds=2.0)
    b = m.body

    # Lattice truss mast centered around X=-0.08, Y=-0.98 (clear of rail at X=-2.0).
    x0, x1, y0, y1, h = -0.28, 0.12, -1.20, -0.78, 3.94
    corners = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    b.box("pole_rust", ((x0 + x1) * 0.5, (y0 + y1) * 0.5, 0.06), (0.54, 0.54, 0.12))
    for cx, cy in corners:
        b.beam("pole_rust", (cx, cy, 0.06), (cx, cy, h), 0.068, 0.068)
    for i in range(4):
        (ax, ay), (bx, by) = corners[i], corners[(i + 1) % 4]
        z = 0.16
        while z < h - 0.32:
            b.beam("pole_rust", (ax, ay, z), (bx, by, z + 0.42), 0.038, 0.032)
            b.beam("pole_rust", (bx, by, z), (ax, ay, z + 0.42), 0.038, 0.032)
            b.beam("iron", (ax, ay, z), (bx, by, z), 0.036, 0.032)
            z += 0.42

    # Heavy diagonal steel knee brace supporting cantilevered gantry boom.
    b.beam("gunmetal", (-0.26, -0.99, 2.88), (-0.86, -0.99, 4.04), 0.19, 0.17)

    # Overhead gantry head housing (Z=3.90..4.76) with ventilated louver hood.
    hy0, hy1 = -1.26, -0.72
    b.box("rustic_enamel", (-0.10, -0.99, 4.26), (0.60, 0.54, 0.72), bevel=0.03)
    b.box("rustic_steel", (-0.10, -0.99, 4.68), (0.52, 0.46, 0.14), bevel=0.02)
    b.box("iron", (-0.10, -0.72, 4.30), (0.44, 0.04, 0.46))

    # Cantilevered open-web truss boom extending west over rail (X=-0.40 .. -2.55).
    b.box("rustic_enamel", (-1.45, -0.99, 4.10), (2.10, 0.48, 0.12), bevel=0.02)
    b.box("rustic_steel", (-1.45, -0.99, 4.34), (2.10, 0.48, 0.08), bevel=0.02)
    x_web = -0.46
    while x_web > -2.35:
        b.beam("pole_rust", (x_web, hy0 + 0.06, 4.14), (x_web - 0.26, hy0 + 0.06, 4.32), 0.046, 0.038)
        b.beam("pole_rust", (x_web, hy1 - 0.06, 4.14), (x_web - 0.26, hy1 - 0.06, 4.32), 0.046, 0.038)
        x_web -= 0.26

    # Hanging station sign housing over the track (X=-2.56 .. -1.62) + twin spotlights & beacon tip.
    b.box("rustic_enamel", (-2.09, -0.99, 4.16), (0.94, 0.54, 0.38), bevel=0.03)
    b.box("charcoal", (-2.09, -0.99, 4.24), (0.76, 0.42, 0.18))
    for lx in (-2.28, -1.88):
        b.cyl("iron", (lx, hy0 - 0.01, 4.14), (lx, hy0 + 0.03, 4.14), 0.10, 10)
        b.cyl("lamp", (lx, hy0 - 0.025, 4.14), (lx, hy0 - 0.005, 4.14), 0.065, 8)
    # West tip beacon mast reaching X=-2.84.
    b.beam("iron", (-2.54, -0.99, 4.16), (-2.80, -0.99, 4.24), 0.08, 0.14)
    b.cyl("rustic_steel", (-2.80, -0.99, 4.20), (-2.80, -0.99, 4.52), 0.035, 8)
    b.cyl("signal_red", (-2.80, -0.99, 4.52), (-2.80, -0.99, 4.60), 0.042, 8)
    # Twin diagonal tension stay rods from top crown to gantry tip.
    for sy in (hy0 + 0.10, hy1 - 0.10):
        b.beam("rustic_steel", (-0.02, sy, 4.72), (-2.64, sy, 4.44), 0.022, 0.022)

    # Bolted steel electrical cabinet on east/inner base (X in 0.14..0.70, Y in -0.44..+0.02) + meter panel.
    b.box("rustic_enamel", (0.42, -0.20, 0.36), (0.56, 0.46, 0.72), bevel=0.03)
    b.box("iron", (0.42, -0.44, 0.36), (0.44, 0.04, 0.54))
    b.box("glass", (0.42, -0.46, 0.44), (0.20, 0.02, 0.18))
    b.cyl("signal_red", (0.30, -0.46, 0.24), (0.30, -0.44, 0.24), 0.032, 8)
    b.cyl("lamp", (0.52, -0.46, 0.24), (0.52, -0.44, 0.24), 0.032, 8)
    for k in range(5):
        b.box("rustic_steel", (0.42, -0.36 + k * 0.08, 0.75), (0.48, 0.04, 0.08))
    b.pipe("iron", [(0.14, -0.22, 0.50), (0.04, -0.60, 0.44), (-0.02, -0.80, 0.40)], 0.028, 6)

    # Secondary finned relay cabinet & rusty junction box near mast foot.
    b.box("rustic_enamel", (-0.58, -0.02, 0.25), (0.38, 0.38, 0.50), bevel=0.02)
    for k in range(4):
        b.box("rustic_steel", (-0.58, -0.14 + k * 0.08, 0.54), (0.32, 0.04, 0.09))
    b.box("pole_rust", (-0.60, -0.70, 0.16), (0.50, 0.36, 0.32), bevel=0.02)

    # Low trackside cable tray & railside relay junction boxes (Z <= 0.28, clear of trains).
    b.box("pole_rust", (-1.21, -0.20, 0.025), (0.32, 1.88, 0.05))
    for ty in (0.62, 0.20, -0.21, -0.63, -1.05):
        b.box("rustic_steel", (-1.21, ty, 0.065), (0.30, 0.12, 0.03))
        for tx in (-1.33, -1.09):
            b.box("rustic_steel", (tx, ty, 0.12), (0.06, 0.10, 0.14))
    for bx0, bx1, by0, by1, bh in (
        (-2.84, -2.64, 0.12, 0.32, 0.28),
        (-2.56, -2.32, 0.12, 0.32, 0.28),
        (-1.75, -1.49, 0.0, 0.20, 0.24),
        (-1.83, -1.49, -0.89, -0.30, 0.20),
        (-2.50, -2.22, -0.92, -0.75, 0.10),
    ):
        b.box("gunmetal", ((bx0 + bx1) * 0.5, (by0 + by1) * 0.5, bh * 0.5), (bx1 - bx0, by1 - by0, bh), bevel=0.015)
    b.pipe("iron", [(-1.20, -1.08, 0.12), (-1.20, 0.54, 0.12), (-1.10, 0.72, 0.15), (-0.85, 0.20, 0.24), (-0.77, 0.0, 0.28)],
           0.028, 6)
    b.pipe("iron", [(-2.45, 0.32, 0.26), (-2.40, 0.64, 0.24), (-1.60, 0.66, 0.24), (-1.30, 0.62, 0.14)], 0.026, 6)
    b.pipe("iron", [(-1.62, 0.20, 0.22), (-1.60, 0.54, 0.28), (-1.40, 0.60, 0.14)], 0.026, 6)

    return m


# ---------------------------------------------------------------------------
# Entrypoint & self-check
# ---------------------------------------------------------------------------

BUILDERS = (
    ("asteroid-collector", build_asteroid_collector),
    ("thruster", build_thruster),
    ("agricultural-tower", build_agricultural_tower),
    ("biolab", build_biolab),
    ("train-stop", build_train_stop),
)


def main():
    PACK.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS:
        model = fn()
        swatches = {
            int(8 * u) + 8 * int(8 * v)
            for part in model.parts
            for verts, _ in part.groups.values()
            for _, _, (u, v) in verts
        }
        tris = sum(len(idx) // 3 for part in model.parts for _, idx in part.groups.values())
        out = PACK / f"{name}.glb"
        model.save(out)
        print(f"{name:22s} tris={tris:5d} swatches={len(swatches):2d} parts={len(model.parts):2d} -> {out}")


if __name__ == "__main__":
    main()
