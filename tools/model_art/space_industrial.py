"""Batch 009 — Space Age Industrial generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched machines (6 GLBs) in Z-up tile space (+X east, +Y north, +Z up):
  - crusher / crusher-east (2x3 & 3x2, counter-rotating spiked drums + meshed east flywheel gear)
  - recycler               (2x4, moss-olive & rust shredder, 3 rollers, crank-slider drum & stack)
  - big-mining-drill       (5x5, brick-red gantry & carriage, spinning drill head, 12:24 gear & 4 ports)
  - cryogenic-plant        (5x5, icy teal-steel dome, bellows hoses, capsule gauge, drawer & 6 ports)
  - biochamber             (3x3, bioluminescent culture tank, algae vat, rotor fan, hoses & 4 ports)

Run standalone:
  python tools/model_art/space_industrial.py
"""
from math import atan2, cos, dist, pi, radians, sin, sqrt, tau
from pathlib import Path

from fittings import coupling
from forge import Model, O, X, Y, Z, add, cross, dot, mul, rotate, sub, unit
from mechanisms import (
    check_gear_mesh,
    crank_slider,
    curved_pipe,
    dome,
    gear_wheel,
    verify_crank_slider,
)
from power_grid import _bellows_hose, _cubic_curve, _quad_curve, _uv_sphere

ROOT = Path(__file__).resolve().parents[2]
PACK_OUT = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Local compact helpers
# ---------------------------------------------------------------------------

def _chamfer_rect(rx, ry, c_front, c_back=0.0, cx=0.0, cy=0.0):
    """CCW 2D polygon for a rectangle with front (-Y) and optional back (+Y) chamfers."""
    return [
        (cx + rx, cy - ry + c_front),
        (cx + rx - c_back, cy + ry),
        (cx - rx + c_back, cy + ry),
        (cx - rx, cy + ry - c_back),
        (cx - rx, cy - ry + c_front),
        (cx - rx + c_front, cy - ry),
        (cx + rx - c_front, cy - ry),
        (cx + rx, cy - ry + c_front) if c_back == 0.0 else (cx + rx, cy + ry - c_back),
    ]


def _spiked_drum(part, mat_core, mat_tooth, center, axis, length, r_shaft, r_disc, n_discs=4, n_teeth=6, phase=0.0):
    """Build a counter-rotating toothed crusher/shredder roller along `axis`."""
    ax = unit(axis)
    up_hint = Z if abs(dot(ax, Z)) < 0.9 else Y
    u = unit(cross(up_hint, ax))
    v = cross(ax, u)
    half = length * 0.5
    part.cyl(mat_core, add(center, mul(ax, -half)), add(center, mul(ax, half)), r_shaft, 8)
    for d_i in range(n_discs):
        t = (d_i + 0.5) / n_discs - 0.5
        dc = add(center, mul(ax, t * length * 0.88))
        dw = length / (n_discs * 2.25)
        part.cyl(mat_tooth, add(dc, mul(ax, -dw)), add(dc, mul(ax, dw)), r_disc, 8)
        stagger = phase + (pi / n_teeth if d_i % 2 else 0.0)
        for k in range(n_teeth):
            a = stagger + k * tau / n_teeth
            rad_dir = add(mul(u, cos(a)), mul(v, sin(a)))
            p0 = add(dc, mul(rad_dir, r_disc * 0.85))
            p1 = add(dc, mul(rad_dir, r_disc * 1.38))
            part.beam(mat_tooth, p0, p1, dw * 1.45, dw * 1.55, up=ax)


def _handwheel(part, mat, center, axis, radius=0.11):
    """Small valve handwheel with 3 spokes."""
    ax = unit(axis)
    up_hint = Z if abs(dot(ax, Z)) < 0.9 else Y
    u = unit(cross(up_hint, ax))
    v = cross(ax, u)
    part.ring(mat, add(center, mul(ax, -0.018)), add(center, mul(ax, 0.018)), radius, radius * 0.72, 10)
    for k in range(3):
        a = k * tau / 3
        rim = add(center, add(mul(u, radius * 0.84 * cos(a)), mul(v, radius * 0.84 * sin(a))))
        part.cyl(mat, center, rim, radius * 0.12, 5)
    part.cyl("rustic_steel", add(center, mul(ax, -0.03)), add(center, mul(ax, 0.03)), radius * 0.24, 6)


def _rivet_row(part, start, end, count, normal, mat="rustic_steel", r=0.018):
    """Row of raised rivet heads standing slightly proud along `normal`."""
    n = unit(normal)
    for i in range(count):
        t = i / max(1, count - 1)
        p = tuple(a + (b - a) * t for a, b in zip(start, end))
        part.cyl(mat, p, add(p, mul(n, 0.022)), r, 5)


def _manifold_stub(part, face, normal, into_len=0.38, mat="iron"):
    """Connect a Zenith pipe coupling cleanly inward into the machine frame."""
    nx, ny = normal
    p0 = (face[0] - nx * 0.16, face[1] - ny * 0.16, 0.50)
    p1 = (face[0] - nx * into_len, face[1] - ny * into_len, 0.50)
    part.cyl(mat, p0, p1, 0.28, 12)
    # Ground support saddle under port collar (strictly behind face).
    cx = face[0] - nx * 0.20
    cy = face[1] - ny * 0.20
    part.box("charcoal", (cx, cy, 0.15), (0.34, 0.34, 0.30))


def _louver_panel(part, center, normal, width, height, slats=4, mat="black"):
    """Recessed dark vent louver frame with horizontal steel slats."""
    nx, ny, nz = normal
    if abs(ny) > abs(nx):
        part.box("iron", center, (width + 0.06, 0.05, height + 0.06), bevel=0.01)
        part.box(mat, add(center, (0, ny * 0.018, 0)), (width, 0.03, height))
        for i in range(slats):
            z = center[2] - height * 0.36 + i * (height * 0.72 / max(1, slats - 1))
            part.box("rustic_steel", (center[0], center[1] + ny * 0.03, z), (width * 0.90, 0.025, 0.024))
    else:
        part.box("iron", center, (0.05, width + 0.06, height + 0.06), bevel=0.01)
        part.box(mat, add(center, (nx * 0.018, 0, 0)), (0.03, width, height))
        for i in range(slats):
            z = center[2] - height * 0.36 + i * (height * 0.72 / max(1, slats - 1))
            part.box("rustic_steel", (center[0] + nx * 0.03, center[1], z), (0.025, width * 0.90, 0.024))


# ---------------------------------------------------------------------------
# 1. Crusher (2x3 N/S) & Crusher-East (3x2 E/W)
# ---------------------------------------------------------------------------

def build_crusher():
    """Factorio 2.1 HR crusher (2x3, N/S): dirty-cream armored hopper, counter-rotating drums & east gear train."""
    m = Model("crusher", seconds=1.6)
    b = m.body

    # Chamfered lower base chassis + soot floor inside crushing trough.
    base_pts = [
        (-0.88, -1.10, 0.0), (-0.56, -1.38, 0.0), (0.56, -1.38, 0.0), (0.86, -1.12, 0.0),
        (0.86, 1.18, 0.0), (-0.88, 1.18, 0.0),
    ]
    b.prism("tarnish", base_pts, (0, 0, 0.16))
    b.box("black", (0.0, -0.10, 0.16), (1.30, 1.80, 0.06))

    # Armored cream hopper rim walls (open crushing bay in center).
    for c, s in (
        ((-0.76, -0.10, 0.48), (0.22, 2.02, 0.66)),   # West wall
        ((0.72, -0.10, 0.48), (0.20, 2.02, 0.66)),    # East wall
        ((-0.02, 0.92, 0.50), (1.64, 0.24, 0.70)),    # North wall
        ((-0.02, -1.12, 0.46), (1.56, 0.24, 0.62)),   # South wall
    ):
        b.box("rustic_enamel", c, s, bevel=0.02)
    b.box("rustic_enamel", (-0.86, -0.26, 0.48), (0.08, 0.56, 0.44))
    _rivet_row(b, (-0.76, -0.90, 0.82), (-0.76, 0.70, 0.82), 5, Z, "rustic_steel", 0.016)
    _rivet_row(b, (0.72, -0.90, 0.82), (0.72, 0.70, 0.82), 5, Z, "rustic_steel", 0.016)

    # Counter-rotating spiked crusher drums (12T meshed pinions at x=0.84, center dist = 0.540).
    mod = 0.045
    n_drum, n_fly = 12, 18
    c_drum = 0.5 * mod * (n_drum + n_drum)  # 0.540
    c_fly = 0.5 * mod * (n_drum + n_fly)    # 0.675
    y_n, y_s, z_d = 0.27, -0.27, 0.48
    check_gear_mesh(n_drum, n_drum, mod, c_drum, 3, -3, phase2=pi / n_drum)
    fly_ang = radians(26.0)
    fly_c = (0.94, y_n + c_fly * cos(fly_ang), z_d + c_fly * sin(fly_ang))
    check_gear_mesh(n_drum, n_fly, mod, c_fly, 3, -2, phase2=pi / n_fly)

    # DrumN (+3 turns, top rolls South into nip) & DrumS (-3 turns, top rolls North into nip).
    dn = m.part("DrumN", pivot=(0.0, y_n, z_d), axis=X, motion=lambda t: (O, 3 * tau * t))
    _spiked_drum(dn, "charcoal", "iron", (0.0, y_n, z_d), X, 1.24, 0.16, 0.25, n_discs=4, n_teeth=6, phase=0.0)
    gear_wheel(dn, (0.84, y_n, z_d), X, n_drum, mod, 0.08, 0.10, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal")

    ds = m.part("DrumS", pivot=(0.0, y_s, z_d), axis=X, motion=lambda t: (O, -3 * tau * t))
    _spiked_drum(ds, "charcoal", "iron", (0.0, y_s, z_d), X, 1.24, 0.16, 0.25, n_discs=4, n_teeth=6, phase=pi / 6)
    gear_wheel(ds, (0.84, y_s, z_d), X, n_drum, mod, 0.08, 0.10, spokes=0,
               rim_mat="brown", face_mat="tarnish", hub_mat="charcoal", phase=pi / n_drum)

    # Large exposed East flywheel gear meshing with DrumN (18T at -2 turns).
    dg = m.part("DriveGear", pivot=fly_c, axis=X, motion=lambda t: (O, -2 * tau * t))
    gear_wheel(dg, fly_c, X, n_fly, mod, 0.10, 0.26, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="iron", phase=pi / n_fly)
    # Flywheel shroud arch on east edge.
    b.box("rustic_enamel", (0.94, 0.88, 1.06), (0.14, 0.68, 0.30), rot=(radians(-24), 0, 0))

    # North end machinery: corrugated brown exhaust arch (NW), vent grille (center), motor block (NE).
    _bellows_hose(b, "hose_brown", _quad_curve((-0.46, 0.92, 0.84), (-0.42, 1.28, 1.46), (-0.16, 1.12, 0.92), 9),
                  0.135, segs=7, amp=0.14)
    b.cyl("rustic_steel", (-0.46, 0.92, 0.78), (-0.46, 0.92, 0.90), 0.18, 8)
    b.box("tarnish", (0.04, 1.12, 0.86), (0.50, 0.34, 0.42))
    _louver_panel(b, (0.04, 1.295, 0.96), Y, 0.36, 0.20, slats=4, mat="vent")
    b.box("rustic_enamel", (0.52, 1.14, 0.96), (0.54, 0.42, 0.50))
    b.cyl("iron", (0.30, 1.18, 1.24), (0.76, 1.18, 1.24), 0.16, 8)

    # West conduit pipes & South gearbox/intake bay.
    curved_pipe(b, "rustic_copper", [
        (-0.56, 1.18, 0.92), (-0.90, 1.08, 0.84), (-0.92, 0.10, 0.66), (-0.84, -0.96, 0.40), (-0.52, -1.24, 0.26)
    ], 0.055, n=6, bend_r=0.10, flanges=False)
    curved_pipe(b, "rustic_green", [(-0.88, -0.60, 0.36), (-0.56, -1.26, 0.34), (0.18, -1.30, 0.34)], 0.018, n=5, flanges=False)
    curved_pipe(b, "rustic_red", [(-0.22, 1.06, 0.86), (0.18, 1.06, 0.86)], 0.018, n=5, flanges=False)

    b.box("rustic_enamel", (-0.18, -1.25, 0.48), (0.48, 0.26, 0.58))
    _louver_panel(b, (-0.18, -1.40, 0.46), (0, -1, 0), 0.34, 0.32, slats=4, mat="vent")
    b.box("rustic_enamel", (0.36, -1.24, 0.52), (0.42, 0.30, 0.64))
    b.box("charcoal", (0.36, -1.40, 0.54), (0.18, 0.04, 0.16))
    return m


def build_crusher_east():
    """Factorio 2.1 HR crusher-east (3x2, E/W): west hopper with N-S drums, east motor bay & south gears."""
    m = Model("crusher-east", seconds=1.6)
    b = m.body

    base_pts = [
        (-1.42, -0.78, 0.0), (-1.16, -1.04, 0.0), (1.36, -1.04, 0.0), (1.46, -0.72, 0.0),
        (1.46, 0.96, 0.0), (-1.42, 0.96, 0.0),
    ]
    b.prism("tarnish", base_pts, (0, 0, 0.14))
    b.box("black", (-0.42, 0.02, 0.14), (1.44, 1.38, 0.06))

    # Hopper walls around the west two-thirds.
    for c, s in (
        ((-1.32, 0.02, 0.44), (0.20, 1.66, 0.62)),   # West wall
        ((-0.42, 0.80, 0.44), (1.96, 0.22, 0.62)),   # North rail
        ((-0.42, -0.76, 0.42), (1.84, 0.22, 0.58)),  # South rail
        ((0.46, 0.02, 0.46), (0.22, 1.66, 0.66)),    # Divider wall
    ):
        b.box("rustic_enamel", c, s, bevel=0.03)
    b.box("rustic_enamel", (-1.10, -0.64, 0.42), (0.50, 0.36, 0.54), bevel=0.02)

    # Two N-S counter-rotating spiked drums + South exposed meshed gears (x=-0.70 & x=-0.14, dist=0.56).
    mod = 0.56 / 12.0
    n_drum = 12
    c_drum = 0.5 * mod * (n_drum + n_drum)  # 0.560
    x_w, x_e, z_d = -0.70, -0.14, 0.44
    check_gear_mesh(n_drum, n_drum, mod, c_drum, 3, -3, phase2=pi / n_drum)

    dw = m.part("DrumW", pivot=(x_w, 0.02, z_d), axis=Y, motion=lambda t: (O, -3 * tau * t))
    _spiked_drum(dw, "charcoal", "iron", (x_w, 0.02, z_d), Y, 1.28, 0.15, 0.24, n_discs=4, n_teeth=6, phase=0.0)
    gear_wheel(dw, (x_w, -0.94, 0.32), Y, n_drum, mod, 0.07, 0.09, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="charcoal")

    de = m.part("DrumE", pivot=(x_e, 0.02, z_d), axis=Y, motion=lambda t: (O, 3 * tau * t))
    _spiked_drum(de, "charcoal", "iron", (x_e, 0.02, z_d), Y, 1.28, 0.15, 0.24, n_discs=4, n_teeth=6, phase=pi / 6)
    gear_wheel(de, (x_e, -0.94, 0.32), Y, n_drum, mod, 0.07, 0.09, spokes=4,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal", phase=pi / n_drum)

    # Third meshed brown gear on south gearbox apron (12T:12T meshing with DrumE).
    eg_c = (x_e + c_drum, -0.94, 0.32)
    check_gear_mesh(n_drum, n_drum, mod, c_drum, 3, -3, phase1=pi / n_drum, phase2=0.0)
    dg = m.part("DriveGear", pivot=eg_c, axis=Y, motion=lambda t: (O, -3 * tau * t))
    gear_wheel(dg, eg_c, Y, n_drum, mod, 0.07, 0.10, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="iron")
    b.box("rustic_enamel", (-0.42, -0.96, 0.28), (0.36, 0.12, 0.36), bevel=0.015)

    # East machinery housing, angled drive belt/chain over NE shoulder & SE corrugated exhaust hose.
    b.box("rustic_enamel", (0.98, 0.10, 0.54), (0.86, 1.62, 0.88), bevel=0.04)
    b.box("rustic_enamel", (1.06, 0.50, 1.04), (0.62, 0.78, 0.36), bevel=0.03)
    b.cyl("iron", (0.88, 0.52, 0.82), (1.36, 0.52, 0.82), 0.18, 10)
    _louver_panel(b, (0.82, -0.18, 0.70), (0, -1, 0), 0.34, 0.26, slats=4, mat="vent")

    # NE angled drive chain/belt loop.
    b.beam("brown", (0.04, 0.90, 0.86), (1.04, 0.90, 1.24), 0.14, 0.12)
    b.beam("brown", (1.04, 0.90, 1.24), (1.42, 0.88, 0.84), 0.14, 0.12)
    b.box("rustic_enamel", (1.04, 0.88, 1.22), (0.24, 0.22, 0.20), bevel=0.02)

    # SE corrugated exhaust hose & South copper manifold pipes.
    _bellows_hose(b, "hose_brown", [
        (0.96, -0.40, 0.76), (1.20, -0.46, 0.70), (1.35, -0.56, 0.58),
        (1.36, -0.74, 0.40), (1.22, -0.88, 0.26), (1.02, -0.92, 0.19)
    ], 0.13, segs=8, amp=0.14)
    curved_pipe(b, "rustic_copper", [
        (-1.12, -0.96, 0.28), (0.20, -0.98, 0.28), (0.98, -0.96, 0.32), (1.36, -0.70, 0.44)
    ], 0.055, n=7, bend_r=0.08, flanges=True)
    curved_pipe(b, "rustic_green", [(0.76, -0.02, 0.86), (0.78, 0.36, 0.86)], 0.018, n=5, flanges=False)
    curved_pipe(b, "rustic_red", [(1.02, -0.82, 0.56), (1.36, -0.76, 0.56)], 0.018, n=5, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 2. Recycler (2x4)
# ---------------------------------------------------------------------------

def build_recycler():
    """Factorio 2.1 HR recycler (2x4): moss-olive & rust shredder, 3 rollers, crank-slider drum & stack."""
    m = Model("recycler", seconds=1.2)
    b = m.body

    # Long rusty base frame (2x4 footprint).
    b.box("rust_smooth", (0.0, 0.0, 0.07), (1.88, 3.92, 0.14), bevel=0.03)
    # West tall armored olive housing + East lower stepped olive housing.
    b.box("rustic_olive", (-0.76, 0.22, 0.44), (0.48, 2.86, 0.76), bevel=0.035)
    b.box("moss", (-0.76, 0.22, 0.76), (0.50, 2.86, 0.16), bevel=0.02)
    b.box("rustic_olive", (0.64, -0.16, 0.32), (0.74, 1.48, 0.52), bevel=0.03)
    # Side circular inspection ports (very visible in ref-east & ref-west!).
    for sx in (-1.01, 1.02):
        b.cyl("iron", (sx, -0.58, 0.42), (sx + (0.04 if sx > 0 else -0.04), -0.58, 0.42), 0.22, 12)
        b.cyl("black", (sx + (0.02 if sx > 0 else -0.02), -0.58, 0.42),
              (sx + (0.05 if sx > 0 else -0.05), -0.58, 0.42), 0.14, 10)
    # East red suspension coil spring & copper side pipe.
    for k in range(5):
        b.cyl("rustic_red", (0.98, -0.82, 0.16 + k * 0.08), (0.98, -0.82, 0.20 + k * 0.08), 0.07, 8)
    curved_pipe(b, "rustic_copper", [
        (0.96, -1.35, 0.16), (0.96, -0.20, 0.16), (0.94, 0.65, 0.24)
    ], 0.055, n=7, flanges=True)

    # Central open shredder hopper (-0.64..+0.84, -1.36..-0.08).
    b.box("black", (0.10, -0.72, 0.48), (1.36, 1.18, 0.12))
    for c, s in (
        ((0.10, -1.32, 0.80), (1.46, 0.14, 0.72)),
        ((0.10, -0.12, 0.80), (1.46, 0.14, 0.72)),
        ((-0.58, -0.72, 0.80), (0.14, 1.26, 0.72)),
        ((0.78, -0.72, 0.80), (0.14, 1.26, 0.72)),
    ):
        b.box("rustic_olive", c, s, bevel=0.02)
    # Twin horizontal steel tie bars over hopper.
    for y_bar in (-0.62, -0.36):
        b.cyl("rustic_steel", (-0.56, y_bar, 1.12), (0.78, y_bar, 1.12), 0.025, 6)

    # Three counter-rotating spiked shredder rollers inside hopper (turning -1 / +1 / -1).
    for idx, (y_r, spin) in enumerate(((-0.98, -1), (-0.68, 1), (-0.38, -1))):
        rp = m.part(f"ShredderRoller{idx+1}", pivot=(0.10, y_r, 0.74), axis=X,
                    motion=lambda t, sp=spin: (O, sp * tau * t))
        _spiked_drum(rp, "charcoal", "rustic_steel", (0.10, y_r, 0.74), X, 1.16, 0.10, 0.16,
                     n_discs=5, n_teeth=4, phase=idx * pi / 4)

    # Intake ribbed steel drum at South front (exact planar crank-slider oscillation!).
    throw, rod_len = 0.048, 0.24
    verify_crank_slider(1, throw, rod_len)
    drum_piv = (0.24, -1.46, 0.72)
    drum_p = m.part("RecyclerDrum", pivot=drum_piv, axis=Z,
                    motion=lambda t: ((0.0, 0.0, crank_slider(t, 1, throw, rod_len)[2]), 0.0))
    drum_p.cyl("rustic_steel", (-0.16, -1.46, 0.72), (0.64, -1.46, 0.72), 0.46, 16)
    for k in range(4):
        x_rib = -0.06 + k * 0.20
        drum_p.cyl("iron", (x_rib - 0.025, -1.46, 0.72), (x_rib + 0.025, -1.46, 0.72), 0.485, 16)
    # Hazard-striped intake hood over drum.
    b.box("rustic_olive", (0.32, -1.16, 1.12), (0.98, 0.56, 0.16), bevel=0.02)
    b.box("rustic_hazard", (0.32, -1.42, 1.14), (0.92, 0.12, 0.12))
    b.box("rust_smooth", (0.56, -1.68, 0.28), (0.68, 0.36, 0.52), bevel=0.025)

    # Domed separator pot on SW corner.
    b.cyl("rust_smooth", (-0.60, -1.46, 0.14), (-0.60, -1.46, 0.96), 0.42, 14, r2=0.32)
    dome(b, "rust_smooth", (-0.60, -1.46, 0.96), 0.32, 0.28, segs=14, rings=4)
    b.cyl("rustic_steel", (-0.60, -1.46, 1.24), (-0.60, -1.46, 1.38), 0.08, 8)
    for z_b, rb in ((0.35, 0.40), (0.75, 0.35)):
        b.ring("iron", (-0.60, -1.46, z_b - 0.025), (-0.60, -1.46, z_b + 0.025), rb, rb * 0.88, 14)

    # Curved slat belt / conveyor track rising over rear of hopper + center motor box.
    for k in range(8):
        t = k / 7.0
        yc = -0.10 + 0.52 * t
        zc = 0.88 + 0.26 * sin(pi * t)
        b.box("charcoal", (0.04, yc, zc), (0.56, 0.06, 0.07))
    b.box("rustic_olive", (-0.42, 0.62, 0.88), (0.78, 0.72, 0.92), bevel=0.035)
    b.cyl("iron", (-0.78, 0.62, 1.46), (-0.06, 0.62, 1.46), 0.16, 10)
    b.box("rustic_steel", (-0.42, 0.62, 1.66), (0.28, 0.12, 0.30))
    # Exposed side drive gear on East gearbox face.
    gp = m.part("DriveGear", pivot=(0.44, 0.58, 0.68), axis=X, motion=lambda t: (O, 2 * tau * t))
    gear_wheel(gp, (0.44, 0.58, 0.68), X, 14, 0.024, 0.07, 0.08, spokes=4,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal")
    # Blue & red wiring harnesses over motor block.
    curved_pipe(b, "rustic_blue", [(-0.78, 0.26, 1.36), (-0.42, 0.14, 1.56), (0.02, 0.38, 1.24)], 0.02, n=5, flanges=False)
    curved_pipe(b, "rustic_red", [(-0.70, 0.96, 1.36), (-0.36, 1.02, 1.58), (0.14, 1.04, 1.18)], 0.02, n=5, flanges=False)

    # Tall tapered chimney exhaust stack on NE corner (rust bulb base -> ochre-banded yellow flue).
    b.cyl("rust_smooth", (0.48, 1.32, 0.14), (0.48, 1.32, 0.78), 0.58, 16, r2=0.56)
    b.cyl("rust_smooth", (0.48, 1.32, 0.78), (0.50, 1.34, 1.24), 0.56, 16, r2=0.25)
    b.cyl("tarnish", (0.50, 1.34, 1.24), (0.50, 1.34, 2.04), 0.24, 14, r2=0.20)
    b.cyl("rustic_yellow", (0.50, 1.34, 2.04), (0.50, 1.34, 2.38), 0.20, 14, r2=0.185)
    b.ring("iron", (0.50, 1.34, 2.36), (0.50, 1.34, 2.44), 0.195, 0.125, 14)
    b.cyl("black", (0.50, 1.34, 2.34), (0.50, 1.34, 2.42), 0.125, 12)
    for k in range(4):
        a = radians(45 + 90 * k)
        b.beam("rust_smooth", (0.50 + 0.24 * cos(a), 1.34 + 0.24 * sin(a), 1.24),
               (0.50 + 0.195 * cos(a), 1.34 + 0.195 * sin(a), 2.34), 0.045, 0.03)

    # Oscillating discharge conveyor chute & panel on NW rear.
    panel_p = m.part("RecyclerPanel", pivot=(-0.44, 1.52, 1.18), axis=Z,
                     motion=lambda t: ((0.0, 0.0, 0.06 * sin(tau * t)), 0.0))
    panel_p.box("rustic_olive", (-0.44, 1.58, 1.18), (0.86, 0.22, 0.50), bevel=0.025)
    panel_p.box("rustic_hazard", (-0.44, 1.62, 1.38), (0.82, 0.18, 0.10))
    # Discharge conveyor apron sloping down north.
    b.box("charcoal", (-0.44, 1.72, 0.36), (0.76, 0.54, 0.28), rot=(radians(24), 0, 0))
    for k in range(3):
        b.box("iron", (-0.44, 1.60 + k * 0.14, 0.52 - k * 0.06), (0.72, 0.05, 0.04))

    # Glowing working status lamp on rear bulb housing.
    lamp_p = m.part("anim_glow_recycler_lamp")
    _uv_sphere(lamp_p, "lamp", (-0.12, 1.22, 1.02), 0.075, segs=8, rings=4)
    return m


# ---------------------------------------------------------------------------
# 3. Big Mining Drill (5x5, 4 Zenith fluid ports)
# ---------------------------------------------------------------------------

def build_big_mining_drill(profile="zenith"):
    """Factorio 2.1 HR big mining drill (5x5): red gantry & carriage, spinning drill, 12:24 gear & 4 ports."""
    m = Model("big-mining-drill", seconds=2.0)
    b = m.body

    # Exact Factorio 2.1 fluid ports: W(-2,-1), E(2,-1), S(-1,2), S(1,2) -> Forge (-2.5,1), (2.5,1), (-1,-2.5), (1,-2.5).
    drill_ports = (
        ((-2.50, 1.00), (-1, 0), True),
        ((2.50, 1.00), (1, 0), True),
        ((-1.00, -2.50), (0, -1), False),
        ((1.00, -2.50), (0, -1), False),
    )
    for face, normal, horiz in drill_ports:
        coupling(b, face, normal, profile, horizontal=horiz)
        _manifold_stub(b, face, normal, into_len=0.45, mat="iron")

    # Twin E & W longitudinal tracked rail girders + toothed racks + corner skid shoes (within +/-2.46).
    for sx in (-1, 1):
        # Inner main girder + toothed rack strip along top.
        b.box("tarnish", (sx * 1.56, 0.0, 0.62), (0.32, 4.16, 0.42), bevel=0.025)
        b.box("charcoal", (sx * 1.50, 0.0, 0.24), (0.14, 4.08, 0.38))
        for k in range(18):
            y_t = -1.85 + k * 0.22
            b.box("rustic_steel", (sx * 1.58, y_t, 0.85), (0.18, 0.09, 0.06))
        # Outer truss chord + zigzag lattice.
        b.box("tarnish", (sx * 2.28, -0.05, 0.44), (0.24, 4.06, 0.20), bevel=0.02)
        for k in range(12):
            y0 = -1.80 + k * 0.30
            b.beam("iron", (sx * 2.28, y0, 0.16), (sx * 2.28, y0 + 0.15, 0.42), 0.08, 0.05, up=X)
            b.beam("iron", (sx * 2.28, y0 + 0.15, 0.42), (sx * 2.28, y0 + 0.30, 0.16), 0.08, 0.05, up=X)
        # Heavy corner skid shoes (S & N).
        b.box("gunmetal", (sx * 1.88, -2.06, 0.44), (0.86, 0.68, 0.68), bevel=0.05)
        b.box("gunmetal", (sx * 1.88, 1.98, 0.56), (0.86, 0.72, 0.72), bevel=0.05)
        # Visible sprocket wheels on inner track channel.
        for ys in (-1.35, 1.05):
            b.cyl("rustic_steel", (sx * 1.62, ys, 0.36), (sx * 1.92, ys, 0.36), 0.22, 10)

    # South cross tie bar & manifold pipes connecting S fluid ports into frame.
    b.box("charcoal", (0.0, -2.14, 0.28), (2.40, 0.22, 0.22))
    for sx in (-1, 1):
        curved_pipe(b, "iron", [(sx * 1.00, -2.10, 0.50), (sx * 1.24, -1.96, 0.48), (sx * 1.48, -1.65, 0.54)],
                    0.09, n=8, flanges=True)

    # North muted-oxide portal arch gantry + dark steel output chute (+Y north).
    b.box("rust_smooth", (0.0, 1.62, 1.56), (3.56, 0.40, 0.42), bevel=0.04)
    for sx in (-1, 1):
        b.box("tarnish", (sx * 2.02, 1.62, 0.98), (0.42, 0.62, 0.76), bevel=0.03)
        b.beam("rust_smooth", (sx * 1.96, 1.10, 1.38), (sx * 1.56, 1.54, 1.60), 0.22, 0.24)
        _rivet_row(b, (sx * 0.55, 1.42, 1.66), (sx * 1.55, 1.42, 1.66), 4, (0, -1, 0), "rustic_steel", 0.022)
    # Output collector chute poking out north (y up to 2.62, no north fluid port!).
    b.box("charcoal", (0.0, 1.96, 0.48), (1.22, 0.48, 0.62), bevel=0.04)
    b.box("iron", (0.0, 2.38, 0.40), (0.76, 0.48, 0.34), bevel=0.03)
    b.box("black", (0.0, 2.60, 0.38), (0.60, 0.06, 0.22))
    # Small signal lamp & floodlight turret on north gantry.
    b.box("rustic_steel", (-0.65, 1.62, 1.84), (0.28, 0.24, 0.20), bevel=0.02)
    b.cyl("rustic_steel", (0.65, 1.62, 1.78), (0.65, 1.62, 2.02), 0.09, 8)
    _uv_sphere(b, "lamp", (-0.65, 1.48, 1.84), 0.06, segs=8, rings=4)

    # Central weathered-oxide armored drill carriage & support A-legs on rails.
    hx, hy = 0.0, -0.22
    for sx in (-1, 1):
        b.box("tarnish", (sx * 1.58, -0.22, 1.32), (0.34, 0.52, 1.06), bevel=0.03)
        b.beam("tarnish", (sx * 1.58, -0.96, 0.72), (sx * 1.42, -0.30, 1.72), 0.16, 0.16)
        b.beam("tarnish", (sx * 1.58, 0.52, 0.72), (sx * 1.24, 0.44, 1.72), 0.16, 0.16)
        b.box("charcoal", (sx * 0.92, 0.58, 1.12), (0.48, 0.44, 1.12), bevel=0.03)
        # Side armored oxide cheek housings.
        b.box("rust_smooth", (sx * 1.12, -0.30, 2.12), (0.56, 0.62, 0.82), bevel=0.05)

    # Massive weathered-oxide drum housing with dark iron structural straps + rear green mast + front boxes.
    b.cyl("rust_smooth", (hx, hy, 1.76), (hx, hy, 2.60), 1.08, 22)
    b.cyl("rust_smooth", (hx, hy + 0.14, 2.58), (hx, hy + 0.14, 3.16), 1.06, 22, r2=0.88)
    b.ring("iron", (hx, hy, 2.54), (hx, hy, 2.64), 1.11, 1.02, 22)
    b.ring("rust_smooth", (hx, hy + 0.14, 3.16), (hx, hy + 0.14, 3.36), 0.88, 0.56, 20)
    b.ring("iron", (hx, hy + 0.14, 3.30), (hx, hy + 0.14, 3.37), 0.88, 0.58, 20)
    for rib_deg in (35, 145, 215, 325):
        ra = radians(rib_deg)
        b.beam("iron", (hx + 1.07 * cos(ra), hy + 0.04 + 1.07 * sin(ra), 1.84),
               (hx + 0.92 * cos(ra), hy + 0.14 + 0.92 * sin(ra), 3.16), 0.11, 0.09)
    b.box("rust_smooth", (hx, -1.16, 1.92), (1.36, 0.36, 0.44), bevel=0.04)
    b.box("rust_smooth", (-0.76, -1.14, 1.44), (0.64, 0.48, 0.32), bevel=0.03)
    b.box("rust_smooth", (0.86, -1.14, 1.56), (0.52, 0.48, 0.44), bevel=0.03)
    b.box("iron", (-0.76, -0.96, 1.72), (0.28, 0.26, 0.42))
    b.box("iron", (0.86, -0.96, 1.82), (0.28, 0.26, 0.42))
    b.box("rustic_olive", (-0.54, 0.68, 2.28), (0.38, 0.18, 1.62), bevel=0.025)

    # Exposed top 12:24 gear train inside recessed carriage ring (exact mesh!).
    mod_d = 0.026
    n_pin, n_ring = 12, 24
    c_drill = 0.5 * mod_d * (n_pin + n_ring)  # 0.468
    check_gear_mesh(n_pin, n_ring, mod_d, c_drill, -4, 2, phase2=pi / n_ring)
    ring_c = (hx, hy + 0.14, 3.24)
    pin_c = (hx + c_drill * 0.75, hy + 0.14 + c_drill * sqrt(1 - 0.75**2), 3.24)

    # Recessed cast-iron bearing cap on drill hub + hydraulic crimson hoses & blue/green cables.
    b.cyl("iron", (hx, hy + 0.14, 3.34), (hx, hy + 0.14, 3.44), 0.24, 12)
    b.cyl("rustic_steel", (hx, hy + 0.14, 3.44), (hx, hy + 0.14, 3.47), 0.14, 10)
    for ang_deg in (-140, -85, -25, 35, 145):
        ar = radians(ang_deg)
        ca, sa = cos(ar), sin(ar)
        _bellows_hose(b, "hose_crimson", [
            (hx + 0.80 * ca, hy + 0.14 + 0.80 * sa, 3.30),
            (hx + 1.18 * ca, hy + 0.14 + 1.18 * sa, 2.75),
            (hx + 1.16 * ca, hy + 0.14 + 1.16 * sa, 1.88),
        ], 0.055, segs=6, amp=0.12)
    curved_pipe(b, "rustic_blue", [(hx - 0.52, hy + 0.42, 3.32), (hx - 1.18, hy + 0.65, 2.55), (-1.44, 1.24, 1.68)],
                0.024, n=5, flanges=False)
    curved_pipe(b, "rustic_green", [(hx + 0.42, hy - 0.55, 3.16), (hx + 0.92, hy - 0.82, 2.40), (0.86, -1.04, 1.72)],
                0.024, n=5, flanges=False)

    # Spinning DrillRingGear + DrillHead (2 turns/loop) driven by DrillDrivePinion (-4 turns/loop).
    pin_p = m.part("DrillDrivePinion", pivot=pin_c, axis=Z, motion=lambda t: (O, -4 * tau * t))
    gear_wheel(pin_p, pin_c, Z, n_pin, mod_d, 0.08, 0.05, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal")

    head_p = m.part("DrillHead", pivot=(hx, hy + 0.14, 1.72), axis=Z, motion=lambda t: (O, 2 * tau * t))
    gear_wheel(head_p, ring_c, Z, n_ring, mod_d, 0.08, 0.18, spokes=4,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal", phase=pi / n_ring)
    # Central drive shaft + conical tungstite/steel drill head (clear of z=0 floor by >= 0.08!).
    head_p.cyl("charcoal", (hx, hy + 0.14, 0.90), (hx, hy + 0.14, 3.36), 0.16, 10)
    head_p.cyl("gunmetal", (hx, hy, 0.88), (hx, hy, 1.68), 0.54, 14, r2=0.72)
    head_p.cyl("tarnish", (hx, hy, 0.28), (hx, hy, 0.88), 0.18, 12, r2=0.54)
    head_p.cyl("rustic_steel", (hx, hy, 0.09), (hx, hy, 0.28), 0.03, 8, r2=0.18)
    # Four spiral helical cutter blade banks with oxide/crimson tip wear.
    for arm in range(4):
        base_a = arm * tau / 4
        for tier, (rad, z0, z1, tw) in enumerate(((0.68, 1.15, 1.56, 0.18), (0.50, 0.68, 1.12, 0.15), (0.28, 0.26, 0.64, 0.11))):
            a = base_a + tier * 0.42
            p0 = (hx + rad * cos(a), hy + rad * sin(a), z1)
            p1 = (hx + (rad * 0.72) * cos(a + 0.35), hy + (rad * 0.72) * sin(a + 0.35), z0)
            head_p.beam("rustic_steel", p0, p1, tw, 0.09, up=(cos(a), sin(a), 0))
            head_p.beam("rust_smooth", add(p1, (0, 0, -0.02)), add(p1, (0.04 * cos(a), 0.04 * sin(a), -0.09)), tw * 0.72, 0.06)
    return m


# ---------------------------------------------------------------------------
# 4. Cryogenic Plant (5x5, 6 Zenith fluid ports)
# ---------------------------------------------------------------------------

def build_cryogenic_plant(profile="zenith"):
    """Factorio 2.1 HR cryogenic plant (5x5): icy teal-steel dome, bellows, capsule gauge & 6 ports."""
    m = Model("cryogenic-plant", seconds=3.2)
    b = m.body

    # Exact Factorio 2.1 6 fluid ports: N (-2,2.5),(0,2.5),(2,2.5) and S (-2,-2.5),(0,-2.5),(2,-2.5).
    cryo_ports = (
        ((-2.00, 2.50), (0, 1)),
        ((0.00, 2.50), (0, 1)),
        ((2.00, 2.50), (0, 1)),
        ((-2.00, -2.50), (0, -1)),
        ((0.00, -2.50), (0, -1)),
        ((2.00, -2.50), (0, -1)),
    )
    for face, normal in cryo_ports:
        coupling(b, face, normal, profile, horizontal=False)
        stub_len = 1.42 if abs(face[0]) > 1.0 else 0.48
        _manifold_stub(b, face, normal, into_len=stub_len, mat="rustic_steel")

    # Armored icy slate-steel lower skirt & stepped cylindrical/chamfered shoulder towers (no mint boxes!).
    b.cyl("fulgora_blue", (0.05, 0.0, 0.0), (0.05, 0.0, 0.56), 2.24, 24)
    b.cyl("rustic_blue", (0.05, 0.0, 0.56), (0.05, 0.0, 0.94), 2.08, 24, r2=1.56)
    b.cyl("fulgora_blue", (-1.56, 0.12, 0.0), (-1.56, 0.12, 1.72), 0.72, 12, r2=0.58)
    b.box("iron", (-1.62, -0.78, 0.88), (1.16, 1.38, 1.48), bevel=0.14)  # West compressor saddle
    b.box("fulgora_blue", (-0.42, -1.40, 0.52), (1.66, 1.44, 1.02), bevel=0.14)
    b.cyl("fulgora_blue", (1.28, 0.24, 0.0), (1.28, 0.24, 1.66), 0.78, 12, r2=0.62)
    b.box("rustic_blue", (1.20, -0.44, 0.78), (1.22, 1.18, 1.32), bevel=0.14)
    b.box("iron", (0.64, 1.76, 0.64), (1.08, 0.72, 1.24), bevel=0.06)
    _louver_panel(b, (-1.66, 1.88, 0.62), Y, 0.88, 0.66, slats=4, mat="black")

    # Central icy dome tower with bolted equatorial collar & TWO trapezoidal frosted glass windows.
    hx, hy, hz, hr = -0.12, 0.18, 2.06, 1.06
    b.cyl("rustic_blue", (hx, hy, 0.88), (hx, hy, hz), hr, 22)
    dome(b, "rustic_blue", (hx, hy, hz), hr, 0.88, segs=22, rings=6)
    b.ring("rustic_steel", (hx, hy, hz - 0.04), (hx, hy, hz + 0.05), hr + 0.03, hr - 0.02, 22)
    for k in range(16):
        a = k * tau / 16
        b.cyl("rustic_steel", (hx + (hr + 0.01) * cos(a), hy + (hr + 0.01) * sin(a), hz + 0.06),
              (hx + (hr + 0.01) * cos(a), hy + (hr + 0.01) * sin(a), hz + 0.09), 0.018, 5)

    # Two frosted dark-glass dome windows (SW & SE facing south-front, split in 2 segments to follow curvature).
    for a0_deg, a1_deg in ((220, 260), (280, 320)):
        r_b, r_t = hr + 0.038, hr * 0.94 + 0.038
        am_deg = (a0_deg + a1_deg) * 0.5
        for sub_a0, sub_a1 in ((a0_deg, am_deg), (am_deg, a1_deg)):
            a0, a1 = radians(sub_a0), radians(sub_a1)
            p0 = (hx + r_b * cos(a0), hy + r_b * sin(a0), 1.86)
            p1 = (hx + r_b * cos(a1), hy + r_b * sin(a1), 1.86)
            p2 = (hx + r_t * cos(a1), hy + r_t * sin(a1), 2.38)
            p3 = (hx + r_t * cos(a0), hy + r_t * sin(a0), 2.38)
            b.face("glass", [p1, p0, p3, p2])
            b.beam("rustic_steel", p0, p1, 0.055, 0.045)
            b.beam("rustic_steel", p3, p2, 0.055, 0.045)
        a0, a1 = radians(a0_deg), radians(a1_deg)
        b.beam("rustic_steel", (hx + r_b * cos(a0), hy + r_b * sin(a0), 1.86),
               (hx + r_t * cos(a0), hy + r_t * sin(a0), 2.38), 0.055, 0.045)
        b.beam("rustic_steel", (hx + r_b * cos(a1), hy + r_b * sin(a1), 1.86),
               (hx + r_t * cos(a1), hy + r_t * sin(a1), 2.38), 0.055, 0.045)

    # Top steel vent elbow arching from dome crown to rear manifold.
    b.cyl("rustic_steel", (hx, hy, hz + 0.86), (hx, hy, hz + 1.00), 0.22, 12)
    curved_pipe(b, "rustic_steel", [
        (hx, hy, hz + 0.96), (hx, hy, 3.24), (hx + 0.22, hy + 0.34, 3.32), (hx + 0.64, 1.24, 2.36)
    ], 0.115, n=8, bend_r=0.14, flanges=True)

    # Signature thick corrugated insulated copper-brown cryo hoses sweeping across the front!
    bellows_main = (
        _quad_curve((-2.02, -1.78, 0.44), (-1.10, -1.68, 1.08), (-0.28, -0.88, 1.62), 7)[:-1]
        + _quad_curve((-0.28, -0.88, 1.62), (0.55, -0.96, 1.48), (1.36, -1.04, 1.32), 5)[:-1]
        + _quad_curve((1.36, -1.04, 1.32), (1.76, -1.10, 0.92), (1.92, -1.24, 0.48), 4)
    )
    _bellows_hose(b, "hose_brown", bellows_main, 0.21, segs=8, amp=0.14)
    _bellows_hose(b, "hose_brown", _quad_curve((0.86, 0.10, 1.64), (1.68, -0.24, 1.62), (2.12, -0.66, 0.46), 7),
                  0.155, segs=8, amp=0.13)

    # SW diagonal cryo heat-exchanger cylinder + glass jacket (ref-north.png!).
    b.cyl("rustic_steel", (-1.84, -1.74, 0.52), (-0.98, -0.96, 1.26), 0.28, 12)
    b.cyl("glass", (-1.62, -1.54, 0.71), (-1.20, -1.16, 1.07), 0.30, 12)
    b.cyl("iron", (-1.88, -1.80, 0.0), (-1.88, -1.80, 0.58), 0.42, 12)

    # NE tall steel pressure tank + E brushed steel condenser capsule with recessed sight gauge.
    tx, ty = 1.88, 1.22
    b.cyl("rustic_steel", (tx, ty, 0.0), (tx, ty, 1.84), 0.40, 14)
    dome(b, "rustic_steel", (tx, ty, 1.84), 0.40, 0.22, segs=14, rings=3)
    b.cyl("iron", (tx, ty, 2.04), (tx, ty, 2.18), 0.16, 10)
    for z_r in (0.62, 1.30):
        b.ring("charcoal", (tx, ty, z_r - 0.03), (tx, ty, z_r + 0.03), 0.42, 0.38, 14)

    cx_, cy_ = 2.06, 0.44
    b.box("charcoal", (cx_, cy_, 0.34), (0.50, 0.50, 0.68), bevel=0.03)
    b.cyl("rustic_blue", (cx_, cy_, 0.68), (cx_, cy_, 2.38), 0.27, 14)
    dome(b, "rustic_blue", (cx_, cy_, 2.38), 0.27, 0.20, segs=14, rings=3)
    for z_band in (1.10, 1.72, 2.32):
        b.ring("iron", (cx_, cy_, z_band - 0.025), (cx_, cy_, z_band + 0.025), 0.29, 0.25, 14)
    b.box("charcoal", (cx_, cy_ - 0.25, 1.56), (0.14, 0.04, 0.92))
    gauge_p = m.part("anim_glow_cryo_gauge")
    gauge_p.box("cyan", (cx_, cy_ - 0.265, 1.56), (0.06, 0.03, 0.78))

    # Front-south red handwheel port + green/red control wires.
    b.cyl("iron", (0.05, -1.96, 0.42), (0.05, -2.14, 0.42), 0.20, 12)
    _handwheel(b, "rustic_red", (0.05, -2.18, 0.42), (0, -1, 0), 0.12)
    curved_pipe(b, "rustic_red", [(hx - 0.32, hy - 0.90, 2.46), (hx - 0.54, hy - 0.94, 1.88), (-0.86, -1.04, 1.18)],
                0.02, n=5, flanges=False)
    curved_pipe(b, "rustic_green", [(hx - 0.25, hy - 0.92, 2.46), (hx - 0.47, hy - 0.96, 1.88), (-0.79, -1.06, 1.18)],
                0.02, n=5, flanges=False)

    # Moving parts baked cleanly into 'working' clip:
    # 1) SE drawer cabinet sliding south and back;
    # 2) West top access hatch sliding south over louver vents;
    # 3) Exposed compressor flywheel + 2:1 pinion beside front-east bay.
    b.box("rustic_steel", (0.94, -1.78, 0.56), (0.50, 0.68, 1.12), bevel=0.04)
    drawer_p = m.part("CryoDrawer", pivot=(0.94, -2.12, 0.56), axis=Z,
                      motion=lambda t: ((0.0, -0.22 * (0.5 - 0.5 * cos(tau * t)), 0.0), 0.0))
    for zd in (0.30, 0.72):
        drawer_p.box("charcoal", (0.94, -2.12, zd), (0.36, 0.10, 0.28), bevel=0.015)

    for k in range(4):
        b.box("black", (-1.82, -0.78 + k * 0.14, 1.72), (0.48, 0.06, 0.04))
    hatch_p = m.part("CryoHatch", pivot=(-1.82, -0.52, 1.74), axis=Z,
                     motion=lambda t: ((0.0, -0.42 * (0.5 - 0.5 * cos(2 * tau * t)), 0.0), 0.0))
    hatch_p.box("rustic_blue", (-1.82, -0.52, 1.74), (0.64, 0.68, 0.06), bevel=0.015)

    mod_c = 0.021
    n_p, n_f = 12, 24
    c_dist = 0.5 * mod_c * (n_p + n_f)  # 0.378
    check_gear_mesh(n_p, n_f, mod_c, c_dist, -2, 1, phase2=pi / n_f)
    pc = (1.68, -1.56, 0.62)
    fc = (1.68, -1.56, 0.62 + c_dist)
    pin_p = m.part("CryoPinion", pivot=pc, axis=X, motion=lambda t: (O, -2 * tau * t))
    gear_wheel(pin_p, pc, X, n_p, mod_c, 0.07, 0.04, spokes=0,
               rim_mat="rustic_steel", face_mat="iron", hub_mat="charcoal")
    fly_p = m.part("CryoFlywheel", pivot=fc, axis=X, motion=lambda t: (O, 1 * tau * t))
    gear_wheel(fly_p, fc, X, n_f, mod_c, 0.07, 0.12, spokes=5,
               rim_mat="rustic_steel", face_mat="rustic_blue", hub_mat="charcoal", phase=pi / n_f)
    return m


# ---------------------------------------------------------------------------
# 5. Biochamber (3x3, 4 Zenith fluid ports)
# ---------------------------------------------------------------------------

def build_biochamber(profile="zenith"):
    """Factorio 2.1 HR biochamber (3x3): bioluminescent vat, algae pool, rotor fan, hoses & 4 ports."""
    m = Model("biochamber", seconds=2.4)
    b = m.body

    # Exact Factorio 2.1 4 fluid ports: N (-1,1.5),(1,1.5) and S (-1,-1.5),(1,-1.5).
    bio_ports = (
        ((-1.00, 1.50), (0, 1)),
        ((1.00, 1.50), (0, 1)),
        ((-1.00, -1.50), (0, -1)),
        ((1.00, -1.50), (0, -1)),
    )
    for face, normal in bio_ports:
        coupling(b, face, normal, profile, horizontal=False)
        _manifold_stub(b, face, normal, into_len=0.38, mat="iron")

    # Dark bronze-iron chamfered base plate (inside +/-1.48 so ports are clear).
    b.box("charcoal", (0.0, 0.0, 0.06), (2.78, 2.74, 0.12), bevel=0.03)

    # Tall cylindrical bioluminescent culture vat on the West-front side (-0.48, +0.02).
    tx, ty = -0.48, 0.04
    bx, by = -0.48, -0.14
    b.cyl("bio_pewter", (bx, by, 0.08), (bx, by, 0.50), 0.90, 20, r2=0.80)
    # 4 weathered olive armor plates around pedestal base + red front handwheel.
    for a_deg in (192, 236, 280, 324):
        ar = radians(a_deg)
        b.box("bio_armor", (bx + 0.88 * cos(ar), by + 0.88 * sin(ar), 0.28),
              (0.38, 0.08, 0.36), bevel=0.02, rot=(0, 0, ar + pi * 0.5))
    b.box("bio_armor", (-0.34, -1.18, 0.22), (0.38, 0.36, 0.28), bevel=0.02)
    _handwheel(b, "rustic_red", (-0.34, -1.38, 0.22), (0, -1, 0), 0.095)

    # Vat vessel: glossy olive-chartreuse culture cylinder with subtle bioluminescent veins.
    b.cyl("bio_vat", (tx, ty, 0.48), (tx, ty, 1.88), 0.65, 20)
    dome(b, "bio_vat", (tx, ty, 1.88), 0.65, 0.44, segs=20, rings=5)
    glow_p = m.part("anim_glow_biochamber")
    for k in range(6):
        a = radians(k * 60 + 15)
        glow_p.beam("bio_pulp_glow", (tx + 0.63 * cos(a), ty + 0.63 * sin(a), 0.56),
                    (tx + 0.63 * cos(a), ty + 0.63 * sin(a), 1.84), 0.095, 0.025)
    glow_p.box("bio_pulp_glow", (1.16, -0.24, 0.56), (0.28, 0.04, 0.40))  # East sight window glow
    # Pewter clamping bands & structural ribs around the culture vat.
    for z_b in (0.78, 1.38):
        b.ring("bio_pewter", (tx, ty, z_b - 0.03), (tx, ty, z_b + 0.03), 0.685, 0.64, 20)
    for k in range(4):
        a = radians(45 + 90 * k)
        b.beam("patina", (tx + 0.67 * cos(a), ty + 0.67 * sin(a), 0.52),
               (tx + 0.67 * cos(a), ty + 0.67 * sin(a), 1.90), 0.045, 0.035)

    agit_p = m.part("BioAgitator", pivot=(tx, ty, 1.15), axis=Z, motion=lambda t: (O, 2 * tau * t))
    for k in range(3):
        a = k * tau / 3
        agit_p.beam("bio_pulp_glow", (tx, ty, 0.72), (tx + 0.58 * cos(a), ty + 0.58 * sin(a), 1.48), 0.07, 0.04)

    # Top vessel pewter cap & arching return pipe to rear algae vat.
    b.cyl("bio_pewter", (tx, ty, 2.30), (tx, ty, 2.42), 0.16, 12)
    curved_pipe(b, "bio_pewter", [
        (tx, ty, 2.40), (tx + 0.06, ty + 0.14, 2.74), (tx + 0.30, ty + 0.32, 2.78),
        (tx + 0.48, ty + 0.42, 2.35), (tx + 0.50, ty + 0.44, 1.56)
    ], 0.08, n=8, bend_r=0.12, flanges=True)

    # NW secondary green canister behind main tank.
    b.cyl("bio_armor", (-0.98, 0.92, 0.12), (-0.98, 0.92, 0.98), 0.40, 14)
    b.cyl("bio_pewter", (-0.98, 0.92, 0.98), (-0.98, 0.92, 1.06), 0.34, 14)

    # NE open circular nutrient/algae planter vat (0.72, 0.64).
    b.ring("bio_armor", (0.72, 0.64, 0.10), (0.72, 0.64, 0.86), 0.64, 0.54, 20)
    b.ring("bio_pewter", (0.72, 0.64, 0.86), (0.72, 0.64, 0.92), 0.68, 0.54, 20)
    b.cyl("moss", (0.72, 0.64, 0.12), (0.72, 0.64, 0.80), 0.54, 18)
    for ox, oy in ((0.58, 0.54), (0.86, 0.74), (0.70, 0.88), (0.92, 0.52)):
        _uv_sphere(b, "bio_vat", (ox, oy, 0.82), 0.09, segs=6, rings=3)

    # East olive pump shroud with circular dark fan porthole + spinning 4-blade BioFan!
    b.box("bio_armor", (0.54, 0.12, 0.56), (0.76, 0.54, 0.94), bevel=0.04)
    b.box("bio_pewter", (1.16, -0.02, 0.48), (0.42, 0.46, 0.86), bevel=0.03)
    fan_c = (0.56, -0.17, 0.78)
    b.ring("bio_pewter", (0.56, -0.14, 0.78), (0.56, -0.19, 0.78), 0.23, 0.18, 14)
    b.cyl("black", (0.56, -0.14, 0.78), (0.56, -0.17, 0.78), 0.18, 14)
    fan_p = m.part("BioFan", pivot=fan_c, axis=Y, motion=lambda t: (O, 4 * tau * t))
    fan_p.cyl("iron", (0.56, -0.17, 0.78), (0.56, -0.21, 0.78), 0.045, 8)
    for k in range(4):
        a = radians(45 + 90 * k)
        fan_p.beam("patina", fan_c, (0.56 + 0.16 * cos(a), -0.19, 0.78 + 0.16 * sin(a)), 0.05, 0.018, up=Y)

    # SE horizontal storage drum on saddles + tarnished pewter hoses.
    b.cyl("bio_pewter", (0.42, -1.14, 0.34), (1.36, -1.14, 0.34), 0.29, 14)
    for x_s in (0.60, 1.18):
        b.box("charcoal", (x_s, -1.14, 0.12), (0.14, 0.46, 0.14))
    for x_c in (0.46, 1.32):
        b.ring("patina", (x_c - 0.02, -1.14, 0.34), (x_c + 0.02, -1.14, 0.34), 0.305, 0.27, 14)

    # Peristaltic pewter pipe loops wrapping vat and connecting to port headers.
    curved_pipe(b, "bio_pewter", [
        (-1.26, 0.34, 0.24), (-1.34, -0.04, 0.56), (-1.28, -0.52, 0.74), (-0.98, -0.84, 0.62)
    ], 0.075, n=7, flanges=True)
    curved_pipe(b, "bio_pewter", [
        (0.20, -0.22, 0.94), (0.20, -0.68, 0.66), (0.38, -0.92, 0.48), (0.88, -0.98, 0.42)
    ], 0.075, n=7, flanges=True)
    curved_pipe(b, "bio_pewter", [
        (1.06, 0.24, 0.88), (1.16, 0.34, 1.24), (0.98, 0.54, 1.36), (0.66, 0.56, 1.22)
    ], 0.065, n=7, flanges=True)

    # Two reciprocating peristaltic bellows collars on E/W feed manifolds.
    for bname, bx_p, sgn in (("BioBellowsW", -1.26, 1.0), ("BioBellowsE", 1.16, -1.0)):
        bp = m.part(bname, pivot=(bx_p, -0.02, 0.54), axis=Z,
                    motion=lambda t, s=sgn: ((0.0, 0.0, s * 0.055 * sin(2 * tau * t)), 0.0))
        bp.cyl("patina", (bx_p, -0.02, 0.48), (bx_p, -0.02, 0.60), 0.115, 10)
    return m


# ---------------------------------------------------------------------------
# Entrypoint & self-verification
# ---------------------------------------------------------------------------

BUILDERS = (
    ("crusher", build_crusher),
    ("crusher-east", build_crusher_east),
    ("recycler", build_recycler),
    ("big-mining-drill", build_big_mining_drill),
    ("cryogenic-plant", build_cryogenic_plant),
    ("biochamber", build_biochamber),
)


def main():
    from build import verify
    PACK_OUT.mkdir(parents=True, exist_ok=True)
    for name, factory in BUILDERS:
        m = factory()
        stats = verify(m)
        indices = {
            int(8 * u) + 8 * int(8 * v)
            for p in m.parts
            for verts, _ in p.groups.values()
            for _, _, (u, v) in verts
        }
        out_path = PACK_OUT / f"{name}.glb"
        m.save(out_path)
        print(f"{name:18s} tris={stats['triangles']:5d}  swatches={len(indices):2d}/16  "
              f"surfaces={stats['surfaces']}  moving={stats['moving']}")


if __name__ == "__main__":
    main()
