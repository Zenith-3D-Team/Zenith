"""Batch 015 — Orbital & Grid generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - fusion-generator    (3x5, Aquilo plasma-turbine, north coolant ports, spinning CoilRotor & gear mesh)
  - cargo-landing-pad   (8x8, weathered olive/steel/red drop hub, NE pit, NW command, SW turbine, SE dish)
  - selector-combinator (1x2, Batch 008 combinator family in muted teal with dual R/G & ochre hoses)
  - display-panel       (1x1, olive pedestal cabinet, tilted dark-glass monitor, compact R/G posts)
  - power-switch        (2x2, twin fulgora_blue housings, copper knife blades & hinged SwitchBlade lever)
"""
import math
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path

from circuits_signals import _combinator_base, _insulator_post, _wire
from fittings import coupling
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import check_gear_mesh, curved_pipe, gear_wheel
from orbital_infra import _louver_box, _parabolic_dish, _pit_interior
from power_grid import _bellows_hose


ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Shared Lean Helpers
# ---------------------------------------------------------------------------

def _chamfer_rect_xy(rx, ry, chamfer, cx=0.0, cy=0.0, z=0.0):
    """8-point CCW chamfered rectangle in XY plane at height `z`."""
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


def _loft_rings(part, mat, rings, caps=True, bottom_mat=None, top_mat=None):
    """Loft a closed tube through a list of equal-length CCW 3D rings."""
    n = len(rings[0])
    for r0, r1 in zip(rings, rings[1:]):
        for i in range(n):
            j = (i + 1) % n
            part.face(mat, [r0[i], r0[j], r1[j], r1[i]])
    if caps:
        part.face(bottom_mat or mat, rings[0][::-1])
        part.face(top_mat or mat, rings[-1])


def _circle_yz(cy, cz, rx, rz, x, n=12, a0=0.0, a1=tau):
    """Arc/circle points in the YZ plane at X (open arc when a1 - a0 < tau)."""
    pts = []
    if abs((a1 - a0) - tau) < 1e-6:
        for i in range(n):
            a = a0 + tau * i / n
            pts.append((x, cy + rx * cos(a), cz + rz * sin(a)))
    else:
        for i in range(n + 1):
            a = a0 + (a1 - a0) * i / n
            pts.append((x, cy + rx * cos(a), cz + rz * sin(a)))
    return pts


def _circle_xz(cx, cz, rx, rz, y, n=12, a0=0.0, a1=tau):
    """Arc/circle points in the XZ plane at Y."""
    pts = []
    if abs((a1 - a0) - tau) < 1e-6:
        for i in range(n):
            a = a0 + tau * i / n
            pts.append((cx + rx * cos(a), y, cz + rz * sin(a)))
    else:
        for i in range(n + 1):
            a = a0 + (a1 - a0) * i / n
            pts.append((cx + rx * cos(a), y, cz + rz * sin(a)))
    return pts


def _rounded_frame_pts(rx, rz, cr, segs=2):
    """Rounded rectangle vertices in local XZ plane (centred at origin)."""
    cr = min(cr, rx * 0.8, rz * 0.8)
    corners = [
        (rx - cr, rz - cr, 0.0),
        (-rx + cr, rz - cr, tau * 0.25),
        (-rx + cr, -rz + cr, tau * 0.50),
        (rx - cr, -rz + cr, tau * 0.75),
    ]
    pts = []
    for cx, cz, a0 in corners:
        for s in range(segs + 1):
            a = a0 + (tau * 0.25) * (s / segs)
            pts.append((cx + cr * cos(a), cz + cr * sin(a)))
    return pts


# ---------------------------------------------------------------------------
# 1. Fusion Generator (3x5, <= 6,200 tris, 2 Zenith north coolant couplings)
# ---------------------------------------------------------------------------

def build_fusion_generator(profile="zenith"):
    """Aquilo longitudinal plasma-turbine generator (3x5) with north coolant couplings."""
    m = Model("fusion-generator", seconds=2.0)
    b = m.body
    glow = m.part("glow")

    # 14 swatches (<= 16 limit):
    # fulgora_blue, cap_steel, steel, iron, charcoal, black, rubber,
    # tarnish, copper, brass, ochre, gunmetal, grille, plasma

    # -----------------------------------------------------------------------
    # Grounded plinth & lower longitudinal chassis (y in [-2.44, +2.44])
    # -----------------------------------------------------------------------
    b.box("charcoal", (0.0, 0.02, 0.09), (2.56, 4.66, 0.18), bevel=0.03)
    b.box("iron", (0.0, 0.10, 0.30), (2.28, 4.24, 0.30), bevel=0.03)
    # Recessed lower manifold side skirts with trapezoidal armored vent pods.
    for sx in (-1, 1):
        b.box("gunmetal", (sx * 1.18, 0.28, 0.42), (0.34, 3.22, 0.52), bevel=0.03)
        for py in (0.20, 1.08):
            pod = [
                (sx * 1.24, py - 0.34, 0.14),
                (sx * 1.24, py + 0.34, 0.14),
                (sx * 1.24, py + 0.25, 0.62),
                (sx * 1.24, py - 0.25, 0.62),
            ]
            b.prism("rustic_blue", pod, (sx * 0.22, 0.0, 0.0))
            b.box("grille", (sx * 1.465, py, 0.36), (0.02, 0.38, 0.28))
        # Ribbed forward side manifold buttresses flanking the tapered turbine.
        for k in range(5):
            ry = -1.78 + k * 0.36
            rr = 0.22 + k * 0.035
            b.cyl("iron", (sx * 0.58, ry, 0.52), (sx * 1.02, ry + 0.08, 0.68), rr, 6)
            b.ring("rustic_blue", (sx * 0.72, ry + 0.02, 0.57), (sx * 0.78, ry + 0.04, 0.60), rr + 0.03, rr - 0.02, 6)

    # -----------------------------------------------------------------------
    # 2 Zenith-profile north fluid coolant couplings at (±1.0, +2.5, 0.50)
    # -----------------------------------------------------------------------
    for sx in (-1.0, 1.0):
        coupling(b, (sx, 2.5), (0, 1), profile, horizontal=False)
        # Heavy collar housing bridging coupling throat into the rear coolant manifolds.
        b.cyl("tarnish", (sx, 1.98, 0.50), (sx, 2.26, 0.50), 0.42, 10)
        b.ring("rustic_blue", (sx, 2.18, 0.50), (sx, 2.26, 0.50), 0.44, 0.34, 10)

    # NE circular weathered coolant tank & NW T-junction coolant manifold (ref-north.png).
    b.cyl("tarnish", (0.98, 1.88, 0.18), (0.98, 1.88, 1.24), 0.42, 12)
    b.cyl("rustic_blue", (0.98, 1.88, 1.24), (0.98, 1.88, 1.32), 0.38, 12)
    b.cyl("iron", (0.98, 1.88, 1.32), (0.98, 1.88, 1.36), 0.24, 8)
    for k in range(6):
        a = k * tau / 6
        b.cyl("rustic_steel", (0.98 + 0.31 * cos(a), 1.88 + 0.31 * sin(a), 1.31),
              (0.98 + 0.31 * cos(a), 1.88 + 0.31 * sin(a), 1.35), 0.022, 5)
    # NW horizontal T-junction manifold tank + corrugated ochre flex hose.
    b.cyl("tarnish", (-1.34, 1.92, 0.94), (-0.64, 1.92, 0.94), 0.34, 10)
    b.cyl("rustic_blue", (-0.99, 1.62, 0.94), (-0.99, 2.24, 0.94), 0.28, 10)
    b.cyl("tarnish", (-1.38, 1.92, 0.94), (-1.34, 1.92, 0.94), 0.36, 10)
    _bellows_hose(b, "rustic_yellow", [
        (-1.12, 1.72, 0.88),
        (-1.26, 1.50, 0.92),
        (-1.18, 1.26, 0.98),
    ], 0.11, segs=7, amp=0.14)

    # -----------------------------------------------------------------------
    # Rear / North Generator Drum Arch & Exposed Copper Coil Windows
    # -----------------------------------------------------------------------
    drum_y0, drum_y1 = 0.72, 1.62
    drum_cz = 0.86
    # Outer arched blue-steel generator drum ring (thick crescent extruded along Y).
    n_arch = 12
    r_in, r_out = 0.92, 1.36
    # Build two side cheek arches (south & north rings) leaving central slot for copper coils.
    for dy0, dy1 in ((0.72, 1.00), (1.34, 1.62)):
        for i in range(n_arch):
            a0 = radians(-16 + 212 * i / n_arch)
            a1 = radians(-16 + 212 * (i + 1) / n_arch)
            x0i, z0i = r_in * cos(a0), drum_cz + r_in * sin(a0)
            x1i, z1i = r_in * cos(a1), drum_cz + r_in * sin(a1)
            x0o, z0o = r_out * cos(a0), drum_cz + r_out * sin(a0)
            x1o, z1o = r_out * cos(a1), drum_cz + r_out * sin(a1)
            b.face("fulgora_blue", [(x0o, dy0, z0o), (x1o, dy0, z1o), (x1o, dy1, z1o), (x0o, dy1, z0o)])
            b.face("iron", [(x0i, dy1, z0i), (x1i, dy1, z1i), (x1i, dy0, z1i), (x0i, dy0, z0i)])
            b.face("fulgora_blue", [(x0i, dy0, z0i), (x0o, dy0, z0o), (x1o, dy0, z1o), (x1i, dy0, z1i)])
            b.face("fulgora_blue", [(x1i, dy1, z1i), (x1o, dy1, z1o), (x0o, dy1, z0o), (x0i, dy1, z0i)])
        # End caps of the arch.
        for a in (radians(-16), radians(196)):
            xi, zi = r_in * cos(a), drum_cz + r_in * sin(a)
            xo, zo = r_out * cos(a), drum_cz + r_out * sin(a)
            b.box("iron", ((xi + xo) * 0.5, (dy0 + dy1) * 0.5, (zi + zo) * 0.5),
                  (0.42, dy1 - dy0, 0.14), rot=(0, -a, 0))

    # Central recessed copper stator coil blocks + subtle plasma glow slits between drum rings.
    b.cyl("charcoal", (0.0, 0.94, drum_cz + 0.14), (0.0, 1.40, drum_cz + 0.14), 0.96, 12)
    for i in range(10):
        a = radians(4 + 172 * i / 9)
        cx = 1.22 * cos(a)
        cz = drum_cz + 1.22 * sin(a)
        b.box("rustic_copper", (cx, 1.17, cz), (0.20, 0.30, 0.16), rot=(0, -a, 0))
        b.box("iron", (1.28 * cos(a + 0.15), 1.17, drum_cz + 1.28 * sin(a + 0.15)),
              (0.14, 0.36, 0.06), rot=(0, -(a + 0.15), 0))
    for i in range(6):
        a = radians(18 + 144 * i / 5)
        glow.box("plasma", (1.09 * cos(a), 1.17, drum_cz + 1.09 * sin(a)),
                 (0.08, 0.24, 0.07), rot=(0, -a, 0))

    # Rear north center cap hood between the two coolant couplings.
    b.box("fulgora_blue", (0.0, 1.88, 1.22), (0.98, 0.68, 1.02), bevel=0.08)
    b.box("rustic_blue", (0.0, 1.98, 1.56), (0.68, 0.52, 0.44), bevel=0.06)
    b.box("iron", (0.0, 2.16, 0.72), (0.76, 0.42, 0.54), bevel=0.03)
    b.box("grille", (0.0, 2.38, 0.72), (0.50, 0.02, 0.32))

    # Top spine louvered exhaust hood sitting atop the south face of the drum (ref-north.png).
    hood_prof = [
        (-0.28, 0.42, 1.62),
        (-0.28, 1.38, 1.62),
        (-0.28, 1.38, 2.28),
        (-0.28, 0.68, 2.12),
        (-0.28, 0.36, 1.78),
    ]
    b.prism("rustic_blue", hood_prof, (0.56, 0.0, 0.0))
    for k in range(5):
        t = k / 4
        b.box("grille", (0.0, 0.54 + 0.62 * t, 1.94 + 0.26 * t), (0.42, 0.11, 0.045), rot=(0.24, 0.0, 0.0))

    # Upper drum cheek housings flanking the exposed gear pocket.
    for sx in (-1, 1):
        b.box("rustic_blue", (sx * 0.56, 0.70, 1.38), (0.42, 0.34, 0.52), bevel=0.04)
        b.box("fulgora_blue", (sx * 0.90, 0.62, 1.04), (0.36, 0.44, 0.62), bevel=0.05)

    # -----------------------------------------------------------------------
    # Animated Spinning CoilRotor (around Y) + Exact Meshed Spur Gear Pair
    # -----------------------------------------------------------------------
    rotor_cz = 0.92
    rotor = m.part("CoilRotor", pivot=(0.0, 0.38, rotor_cz), axis=Y, motion=lambda t: (O, tau * t))
    rotor.cyl("iron", (0.0, 0.04, rotor_cz), (0.0, 0.72, rotor_cz), 0.56, 12)
    rotor.cyl("rustic_steel", (0.0, 0.08, rotor_cz), (0.0, 0.16, rotor_cz), 0.62, 12)
    rotor.cyl("rustic_steel", (0.0, 0.60, rotor_cz), (0.0, 0.68, rotor_cz), 0.62, 12)
    for k in range(8):
        a = k * tau / 8
        rx, rz = 0.58 * cos(a), rotor_cz + 0.58 * sin(a)
        rotor.box("rustic_copper", (rx, 0.38, rz), (0.09, 0.40, 0.12), rot=(0, -a, 0))
        rotor.box("gunmetal", (0.59 * cos(a + pi / 8), 0.38, rotor_cz + 0.59 * sin(a + pi / 8)),
                  (0.05, 0.44, 0.06), rot=(0, -(a + pi / 8), 0))

    # Visible external gear mesh tucked into the NW cheek cavity (exact -N1/N2 ratio).
    n1, n2, g_mod = 12, 8, 0.024
    g_dist = 0.5 * g_mod * (n1 + n2)  # 0.240
    g_turns1, g_turns2 = 2, -3        # 2 * 12/8 = 3 -> exact periodic mesh!
    g_phase1, g_phase2 = 0.0, pi / n2
    check_gear_mesh(n1, n2, g_mod, g_dist, g_turns1, g_turns2, g_phase1, g_phase2, samples=60)
    # Place on the south face of the upper drum west cheek (facing -Y toward the camera).
    # For gear_wheel with axis=Y, basis u = (-1, 0, 0); separate strictly along X for exact mesh.
    g1_c = (-0.54, 0.56, 1.56)
    g2_c = (g1_c[0] - g_dist, 0.56, g1_c[2])
    g1_part = m.part("DriveGear", pivot=g1_c, axis=Y, motion=lambda t: (O, tau * g_turns1 * t))
    gear_wheel(g1_part, g1_c, Y, n1, g_mod, 0.07, 0.07, spokes=4,
               rim_mat="rustic_brass", face_mat="gunmetal", hub_mat="iron", phase=g_phase1)
    g2_part = m.part("PinionGear", pivot=g2_c, axis=Y, motion=lambda t: (O, tau * g_turns2 * t))
    gear_wheel(g2_part, g2_c, Y, n2, g_mod, 0.07, 0.045, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="iron", phase=g_phase2)

    # -----------------------------------------------------------------------
    # Tapered Forward / South Fulgora-Blue Turbine Cowling
    # -----------------------------------------------------------------------
    # Loft 6 elliptical-flat-bottom rings tapering from y=+0.06 down to y=-2.05.
    stations = [
        (0.06, 0.72, 0.68, 0.94),
        (-0.34, 0.64, 0.60, 0.92),
        (-0.88, 0.54, 0.50, 0.88),
        (-1.42, 0.46, 0.42, 0.80),
        (-1.84, 0.40, 0.36, 0.70),
        (-2.14, 0.34, 0.30, 0.62),
    ]
    cowl_rings = []
    for sy, rx, rz, cz in stations:
        cowl_rings.append(_circle_xz(0.0, cz, rx, rz, sy, n=12))
    _loft_rings(b, "fulgora_blue", cowl_rings, caps=True, bottom_mat="rustic_blue", top_mat="iron")
    # Stepped collar ring around the cowling mouth right behind the CoilRotor.
    b.ring("rustic_blue", (0.0, -0.02, 0.94), (0.0, 0.14, 0.94), 0.79, 0.64, 12)
    # Recessed dark cooling slots around the wide cowling shoulder (ref-north.png).
    for i in range(9):
        a = radians(18 + 144 * i / 8)
        b.box("charcoal", (0.68 * cos(a), -0.32, 0.92 + 0.64 * sin(a)),
              (0.09, 0.16, 0.04), rot=(0, -a, 0))
    # Top cowling recessed vent slit with plasma glow core.
    b.box("iron", (0.0, -1.52, 1.18), (0.44, 0.24, 0.09), bevel=0.015)
    glow.box("plasma", (0.0, -1.52, 1.19), (0.30, 0.10, 0.06))
    # Twin small circular top cap hatches flanking the forward nose.
    for sx in (-1, 1):
        b.cyl("rustic_blue", (sx * 0.26, -1.86, 0.96), (sx * 0.26, -1.86, 1.07), 0.09, 8)
        b.cyl("iron", (sx * 0.26, -1.86, 1.07), (sx * 0.26, -1.86, 1.09), 0.055, 8)

    # South nose plasma nozzle throat (recessed glowing plasma core).
    b.ring("rustic_blue", (0.0, -2.30, 0.62), (0.0, -2.10, 0.62), 0.29, 0.19, 12)
    b.ring("rustic_copper", (0.0, -2.32, 0.62), (0.0, -2.24, 0.62), 0.21, 0.13, 10)
    glow.cyl("plasma", (0.0, -2.26, 0.62), (0.0, -2.12, 0.62), 0.14, 10)
    b.box("iron", (0.0, -2.20, 0.28), (0.94, 0.42, 0.34), bevel=0.03)

    # Twin south plasma intake ports at (±1.0, -2.5) (flush inside y >= -2.50!).
    for sx in (-1.0, 1.0):
        b.box("rustic_blue", (sx, -2.22, 0.48), (0.58, 0.44, 0.56), bevel=0.04)
        b.ring("iron", (sx, -2.49, 0.48), (sx, -2.36, 0.48), 0.25, 0.17, 10)
        b.cyl("black", (sx, -2.44, 0.48), (sx, -2.26, 0.48), 0.16, 10)
        glow.cyl("plasma", (sx, -2.40, 0.48), (sx, -2.28, 0.48), 0.11, 8)

    # Side circular turbine domes & curved steel coolant manifold pipes.
    b.cyl("fulgora_blue", (1.06, -0.78, 0.62), (1.06, -0.78, 1.02), 0.30, 10)
    b.cyl("rustic_blue", (1.06, -0.78, 1.02), (1.06, -0.78, 1.12), 0.26, 10)
    b.cyl("tarnish", (-1.02, -1.28, 0.44), (-1.02, -1.28, 0.90), 0.30, 10)
    b.cyl("rustic_blue", (-1.02, -1.28, 0.90), (-1.02, -1.28, 0.98), 0.24, 10)
    curved_pipe(b, "rustic_steel", [
        (-1.12, -1.22, 0.80),
        (-1.14, -0.58, 1.06),
        (-0.84, 0.18, 1.18),
        (-0.56, 0.56, 1.24),
    ], 0.055, n=6, bend_r=0.14, flanges=False)
    curved_pipe(b, "rustic_steel", [
        (1.06, -0.72, 0.98),
        (1.16, 0.04, 1.18),
        (1.04, 1.04, 1.26),
        (0.96, 1.66, 1.12),
    ], 0.055, n=6, bend_r=0.14, flanges=False)
    # East corrugated ochre bypass hose linking rear side pod to front intake.
    _bellows_hose(b, "rustic_yellow", [
        (1.08, -1.10, 0.72),
        (1.16, -1.46, 0.68),
        (1.06, -1.86, 0.62),
    ], 0.095, segs=6, amp=0.14)
    # West side top exhaust dial cap.
    b.cyl("rustic_blue", (-1.06, -0.02, 0.62), (-1.06, -0.02, 1.02), 0.22, 10)
    b.cyl("iron", (-1.06, -0.02, 1.02), (-1.06, -0.02, 1.06), 0.16, 8)
    # Diagonal intake arm brackets tying forward nose to the lower chassis.
    for sx in (-1, 1):
        b.beam("iron", (sx * 0.42, -1.96, 0.48), (sx * 0.88, -1.52, 0.46), 0.18, 0.22)
    return m


# ---------------------------------------------------------------------------
# 2. Cargo Landing Pad (8x8, <= 9,500 tris, olive/steel/red drop hub)
# ---------------------------------------------------------------------------

def build_cargo_landing_pad():
    """Factorio 2.1 HR cargo-landing-pad: NE deep pit, NW red command, SW turbine, SE dish."""
    m = Model("cargo-landing-pad", seconds=4.0)
    b = m.body
    glow = m.part("glow")

    # EXACTLY 16 swatches (max page limit):
    # olive, moss, steel, iron, charcoal, gunmetal, tarnish, red,
    # copper, oxide, ochre_smooth, fulgora_blue, ceramic, green, lime, signal_red

    # -----------------------------------------------------------------------
    # Grounded 8x8 chamfered octagonal armor plinth deck (z = 0.0 .. 0.18)
    # -----------------------------------------------------------------------
    b.prism("charcoal", _chamfer_rect_xy(3.72, 3.60, 0.56, cx=0.04, cy=-0.02, z=0.0), (0.0, 0.0, 0.16))
    b.prism("iron", _chamfer_rect_xy(3.52, 3.40, 0.50, cx=0.04, cy=-0.02, z=0.16), (0.0, 0.0, 0.06))
    # Subtle stepped structural armor plates covering the central deck quadrants.
    b.box("moss", (-0.65, -0.18, 0.34), (4.60, 4.90, 0.28), bevel=0.04)
    b.box("gunmetal", (0.55, -0.82, 0.46), (3.85, 3.25, 0.36), bevel=0.04)
    b.box("moss", (1.28, -2.52, 0.54), (2.75, 1.55, 0.56), bevel=0.05)

    # -----------------------------------------------------------------------
    # NE Quadrant: Deep Circular Recessed Cargo Landing Pit (open, readable)
    # -----------------------------------------------------------------------
    px, py, pz = 1.06, 1.38, 2.52
    _pit_interior(b, px, py, 1.48, 1.94, 0.18, pz, "tarnish", segs=22)
    # Crimson hydraulic conduits curving neatly around the inner pit rim.
    for z_ring in (0.98, 1.72):
        b.ring("rustic_red", (px, py, z_ring - 0.032), (px, py, z_ring + 0.032), 1.42, 1.34, 18)
    # Outer buttress clamps gripping the NE pit rim (matching ref-north.png).
    for ang_deg in (20, 88, 145, 225, 285, 338):
        ra = radians(ang_deg)
        b.box("iron", (px + 1.98 * cos(ra), py + 1.98 * sin(ra), pz - 0.42),
              (0.24, 0.30, 0.86), bevel=0.025, rot=(0, 0, ra))
        b.box("rustic_steel", (px + 2.04 * cos(ra), py + 2.04 * sin(ra), pz - 0.18),
              (0.08, 0.16, 0.34), rot=(0, 0, ra))
    # Prominent NE corner ochre-yellow structural fin brackets (iconic silhouette).
    for bx, by, bz in ((2.72, 3.06, 2.86), (3.24, 2.34, 2.48)):
        b.box("iron", (bx, by, bz * 0.48), (0.44, 0.38, bz - 0.28), bevel=0.03)
        b.box("rustic_yellow", (bx, by, bz - 0.16), (0.48, 0.44, 0.44), bevel=0.04)
        b.cyl("charcoal", (bx, by - 0.23, bz - 0.16), (bx, by - 0.26, bz - 0.16), 0.08, 8)
    # Split armored hatch lids resting neatly retracted open beside the pit rim (anim_lid_pad).
    for sx_off, rot_z in ((-1, 0.24), (1, -0.24)):
        hx = px + sx_off * 1.94
        hy = py + 1.18 if sx_off < 0 else py + 1.32
        b.box("tarnish", (hx, hy, pz + 0.14), (0.28, 1.44, 0.62), bevel=0.03, rot=(0.0, sx_off * 0.18, rot_z))
        b.box("rustic_steel", (hx, hy, pz + 0.44), (0.32, 1.28, 0.08), rot=(0.0, sx_off * 0.18, rot_z))

    # -----------------------------------------------------------------------
    # NW Quadrant: Raised Red-and-Steel Command Module & Antenna Mast
    # -----------------------------------------------------------------------
    _louver_box(b, "gunmetal", "charcoal", (-2.04, 1.92, 0.92), (2.18, 2.28, 1.48), slats=4, face="-y")
    _louver_box(b, "moss", "charcoal", (-3.18, 1.72, 0.88), (0.72, 2.22, 1.36), slats=4, face="-x")
    # Upper steel command deck + iconic weathered red armored rim collar.
    b.box("rustic_steel", (-2.02, 1.96, 1.96), (2.06, 2.08, 0.72), bevel=0.06)
    b.box("rustic_red", (-2.02, 1.96, 2.34), (1.92, 1.96, 0.34), bevel=0.05)
    # Recessed circular top access well on the command module roof.
    b.ring("rustic_steel", (-2.02, 1.96, 2.42), (-2.02, 1.96, 2.58), 0.56, 0.40, 14)
    b.cyl("charcoal", (-2.02, 1.96, 2.38), (-2.02, 1.96, 2.46), 0.41, 14)
    # Heavy red coolant conduits linking command module east into the pit wall.
    for py_pipe in (1.42, 2.28):
        curved_pipe(b, "rustic_red", [
            (-1.08, py_pipe, 2.08),
            (-0.62, py_pipe, 2.04),
            (-0.34, py_pipe - 0.14, 1.62),
        ], 0.10, n=7, bend_r=0.14, flanges=False)
    # Green & red circuit jumper wires on the command roof.
    curved_pipe(b, "rustic_green", [(-2.68, 2.58, 2.52), (-2.34, 2.74, 2.66), (-1.98, 2.58, 2.52)],
                0.032, n=5, bend_r=0.06, flanges=False)
    curved_pipe(b, "rustic_red", [(-1.38, 1.44, 2.50), (-1.12, 1.72, 2.56), (-0.98, 2.08, 2.32)],
                0.032, n=5, bend_r=0.06, flanges=False)
    # Tall NW vertical sensor antenna mast + blue capacitor drum + ochre cable.
    b.cyl("fulgora_blue", (-2.16, 2.74, 2.50), (-2.16, 2.74, 3.04), 0.16, 10)
    b.cyl("rustic_enamel", (-2.56, 2.76, 2.50), (-2.56, 2.76, 3.68), 0.11, 8)
    b.cyl("rustic_steel", (-2.56, 2.76, 3.68), (-2.56, 2.76, 4.96), 0.036, 6, r2=0.014)
    glow.cyl("signal_red", (-2.56, 2.76, 4.94), (-2.56, 2.76, 5.04), 0.048, 6)
    curved_pipe(b, "rustic_yellow", [
        (-2.52, 2.76, 4.10),
        (-2.34, 2.76, 3.66),
        (-2.18, 2.74, 3.06),
    ], 0.025, n=5, bend_r=0.08, flanges=False)
    # NW vertical access steel riser pipe dropping down the west flank.
    curved_pipe(b, "rustic_steel", [
        (-2.96, 1.98, 1.88),
        (-3.36, 1.82, 1.76),
        (-3.36, 0.72, 0.92),
        (-3.04, 0.36, 0.56),
    ], 0.095, n=6, bend_r=0.14, flanges=False)

    # -----------------------------------------------------------------------
    # SW Quadrant: Olive-Moss Cylindrical Rotor Housing & Spinning PadTurbine
    # -----------------------------------------------------------------------
    tx, ty, tz = -1.52, -0.96, 1.64
    b.ring("moss", (tx, ty, 0.34), (tx, ty, tz), 1.38, 1.06, 20)
    b.ring("moss", (tx, ty, tz - 0.14), (tx, ty, tz + 0.04), 1.42, 1.04, 20)
    b.cyl("charcoal", (tx, ty, 0.34), (tx, ty, 0.56), 1.08, 18)
    # Curved olive intake cowl arching over the south-west rim into a louvered steel hood.
    b.box("rustic_steel", (tx - 0.78, ty - 1.24, 1.06), (0.98, 1.34, 0.86), bevel=0.12, rot=(0.30, 0.0, 0.42))
    b.box("charcoal", (tx - 0.98, ty - 1.68, 0.72), (0.72, 0.18, 0.44), rot=(0.24, 0.0, 0.42))
    # West side oxide horizontal tank & SW twin exhaust stacks.
    b.cyl("rust_smooth", (-3.12, -0.92, 0.78), (-2.38, -0.92, 0.78), 0.38, 10)
    for cx_s, cy_s in ((-2.96, -2.58), (-2.42, -2.62)):
        b.cyl("rustic_steel", (cx_s, cy_s, 0.22), (cx_s, cy_s, 0.86), 0.22, 10)
        b.cyl("iron", (cx_s, cy_s, 0.86), (cx_s, cy_s, 0.96), 0.16, 8)
    # Blue electrical relay junction boxes mounted on the SW deck flank.
    b.box("fulgora_blue", (-0.98, -1.96, 0.86), (0.48, 0.36, 0.42), bevel=0.03)
    b.box("fulgora_blue", (-0.18, -2.66, 0.72), (0.56, 0.38, 0.36), bevel=0.03)
    # Overhead bridge arm straddling the turbine hub center.
    b.beam("rustic_steel", (tx, ty + 1.08, tz + 0.06), (tx, ty, tz + 0.14), 0.36, 0.16)
    b.cyl("rustic_steel", (tx, ty, tz - 0.12), (tx, ty, tz + 0.26), 0.28, 10)
    b.cyl("iron", (tx, ty, tz + 0.26), (tx, ty, tz + 0.34), 0.20, 8)

    # Animated spinning turbine rotor inside the recessed SW green-olive housing.
    turbine = m.part("PadTurbine", pivot=(tx, ty, 0.86), axis=Z, motion=lambda t: (O, tau * t))
    turbine.cyl("iron", (tx, ty, 0.62), (tx, ty, 1.32), 0.34, 10)
    turbine.cyl("rustic_copper", (tx, ty, 0.82), (tx, ty, 1.12), 0.38, 10)
    for k in range(6):
        a = k * tau / 6
        bx, by = tx + 0.64 * cos(a), ty + 0.64 * sin(a)
        turbine.box("tarnish", (bx, by, 0.96), (0.72, 0.08, 0.26), rot=(0.38, 0.0, a))

    # -----------------------------------------------------------------------
    # SE Quadrant: Console Deck, Indicator LEDs & Sweeping Parabolic Radar Dish
    # -----------------------------------------------------------------------
    # Stepped olive-moss command deck & angled control terminal banks.
    _louver_box(b, "tarnish", "charcoal", (1.28, -1.24, 1.08), (1.36, 0.92, 0.62), slats=5, face="+y")
    b.box("moss", (2.16, -2.18, 0.92), (1.58, 1.12, 0.64), bevel=0.05)
    b.box("rustic_steel", (1.64, -2.18, 1.24), (0.58, 0.42, 0.24), bevel=0.03, rot=(0.38, 0.0, 0.0))
    b.box("rustic_steel", (2.34, -2.02, 1.32), (0.56, 0.48, 0.26), bevel=0.03, rot=(0.38, 0.0, -0.35))
    # Subtle indicator status lamps along the SE control console deck.
    glow.box("lime", (1.54, -2.26, 1.37), (0.12, 0.08, 0.06))
    glow.box("lime", (2.22, -2.08, 1.46), (0.11, 0.08, 0.06))
    glow.box("signal_red", (2.46, -1.96, 1.46), (0.11, 0.08, 0.06))
    b.box("charcoal", (2.06, -2.76, 0.56), (0.98, 0.06, 0.34))
    # Recessed south ladder/grating pad.
    b.box("rustic_steel", (1.96, -3.22, 0.44), (0.34, 0.58, 0.08))
    # Dish pedestal tower rising from the SE corner.
    b.box("tarnish", (2.36, -0.68, 1.28), (1.16, 1.12, 1.18), bevel=0.08)
    b.cyl("rustic_steel", (2.36, -0.68, 1.86), (2.36, -0.68, 2.22), 0.34, 10)
    b.cyl("iron", (2.36, -0.68, 2.22), (2.36, -0.68, 2.48), 0.22, 8)
    # Gently sweeping lattice-backed parabolic radar dish.
    dish = m.part(
        "RadarDish",
        pivot=(2.36, -0.68, 2.48),
        axis=Z,
        motion=lambda t: (O, 0.34 * sin(tau * t)),
    )
    _parabolic_dish(
        dish, "tarnish", "iron", "charcoal",
        center=(2.36, -0.68, 2.66),
        forward=(-0.36, -0.44, 0.82),
        radius=0.92,
        depth=0.22,
        n_az=14,
        n_rad=3,
    )

    # Central connecting pipe manifold tying SW turbine, NE pit & SE console deck.
    curved_pipe(b, "rustic_copper", [
        (-0.34, -0.58, 0.92),
        (0.32, -0.52, 0.98),
        (0.88, -0.82, 0.98),
        (1.48, -0.92, 1.06),
    ], 0.07, n=6, bend_r=0.14, flanges=False)
    curved_pipe(b, "rustic_steel", [
        (-0.56, 0.42, 1.12),
        (-0.18, 0.28, 1.28),
        (0.42, -0.02, 1.18),
        (1.18, -0.22, 1.18),
    ], 0.08, n=6, bend_r=0.14, flanges=False)
    curved_pipe(b, "rustic_red", [
        (0.48, 0.06, 1.34),
        (0.66, -0.46, 1.30),
        (1.26, -0.68, 1.28),
    ], 0.055, n=5, bend_r=0.10, flanges=False)
    return m


# ---------------------------------------------------------------------------
# 3. Selector Combinator (1x2, <= 1,600 tris, Batch 008 family in teal)
# ---------------------------------------------------------------------------

def build_selector_combinator():
    """Factorio 2.1 HR selector-combinator reusing Batch 008 combinator family in teal."""
    m = Model("selector-combinator", seconds=2.0)
    b = m.body
    glow = m.part("glow")
    pulse = m.part(
        "StatusPulse",
        pivot=(0.0, 0.215, 0.647),
        axis=Z,
        motion=lambda t: ((0.0, 0.0, 0.010 * sin(tau * t)), 0.0),
    )
    _combinator_base(
        b, glow, pulse,
        body_mat="teal",
        width=0.88,
        y_front=-0.72,
        y_back=0.72,
        body_h=0.58,
        pod_h=0.36,
        is_decider=False,
    )
    # Selector-specific east ochre corrugated flex hose tucked inside 1.0 width.
    _bellows_hose(b, "rustic_brass", [
        (0.41, 0.26, 0.22),
        (0.45, 0.04, 0.34),
        (0.40, -0.20, 0.44),
    ], 0.028, segs=6, amp=0.14)
    # Extra front-left/right crossed red/green signal jumper loops matching ref-north.png.
    _wire(b, "rustic_red", [
        (-0.24, -0.52, 0.32),
        (-0.41, -0.34, 0.46),
        (-0.32, -0.10, 0.48),
    ], r=0.020, n=5, bend_r=0.06)
    _wire(b, "rustic_green", [
        (0.24, -0.52, 0.32),
        (0.41, -0.34, 0.46),
        (0.32, -0.10, 0.48),
    ], r=0.020, n=5, bend_r=0.06)
    # Front central louvered selector bank vent strip visible above the pod channel.
    b.box("rustic_steel", (0.0, -0.24, 0.45), (0.48, 0.05, 0.14))
    b.box("grille", (0.0, -0.265, 0.45), (0.42, 0.02, 0.10))
    return m


# ---------------------------------------------------------------------------
# 4. Display Panel (1x1, <= 1,000 tris, olive pedestal & tilted glass monitor)
# ---------------------------------------------------------------------------

def build_display_panel():
    """Factorio 2.1 HR display-panel: olive pedestal, steel arms, tilted glass screen & R/G posts."""
    m = Model("display-panel", seconds=2.0)
    b = m.body

    # 12 swatches (<= 16 limit):
    # charcoal, iron, olive, steel, tarnish, glass, grille, brass, ceramic, red, green, blue

    # Bolted dark iron pedestal skirt (z = 0.0 .. 0.06).
    b.box("charcoal", (0.0, 0.02, 0.03), (0.76, 0.68, 0.06))
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.cyl("iron", (sx * 0.34, 0.02 + sy * 0.30, 0.06), (sx * 0.34, 0.02 + sy * 0.30, 0.09), 0.025, 6)

    # Tapered olive-green industrial pedestal cabinet extruded along X (ref-north/east/west).
    ped_prof = [
        (-0.34, -0.30, 0.05),
        (-0.34, 0.34, 0.05),
        (-0.34, 0.30, 0.44),
        (-0.34, -0.22, 0.44),
    ]
    b.prism("moss", ped_prof, (0.68, 0.0, 0.0))
    b.box("tarnish", (0.0, 0.04, 0.45), (0.58, 0.44, 0.06), bevel=0.012)

    # Front recessed louver grille vent + small blue status cap (matching ref-north.png).
    b.box("rustic_steel", (-0.12, -0.27, 0.16), (0.24, 0.04, 0.18))
    b.box("grille", (-0.12, -0.292, 0.16), (0.19, 0.02, 0.13))
    b.cyl("iron", (-0.22, 0.24, 0.44), (-0.22, 0.24, 0.49), 0.065, 8)
    b.cyl("rustic_blue", (-0.22, 0.24, 0.49), (-0.22, 0.24, 0.53), 0.044, 8)

    # Side corrugated brass/ochre flex hose looping up the east pedestal flank.
    _bellows_hose(b, "rustic_brass", [
        (0.24, -0.22, 0.22),
        (0.37, -0.14, 0.34),
        (0.34, 0.08, 0.46),
        (0.24, 0.22, 0.48),
    ], 0.036, segs=6, amp=0.14)

    # Twin cast-steel monitor yoke support arms lifting to the tilted display frame.
    for sx in (-1, 1):
        b.box("rustic_steel", (sx * 0.18, 0.02, 0.56), (0.08, 0.14, 0.26), bevel=0.012)
        b.cyl("iron", (sx * 0.22, 0.02, 0.64), (sx * 0.28, 0.02, 0.64), 0.042, 6)

    # Rounded beveled steel/tarnish monitor housing tilted toward south-up (-Y, +Z).
    tilt = radians(-32.0)  # +Z tilts south (-Y); normal faces (0, -sin(32°), cos(32°))
    pivot = (0.0, 0.02, 0.72)

    def _xform(lx, ly, lz):
        rx, ry, rz = rotate((lx, ly, lz), (tilt, 0.0, 0.0))
        return (pivot[0] + rx, pivot[1] + ry, pivot[2] + rz)

    outer_pts = _rounded_frame_pts(0.38, 0.31, 0.09, segs=2)
    inner_pts = _rounded_frame_pts(0.31, 0.24, 0.06, segs=2)
    # Rear solid rounded shell (depth ly in [-0.05, +0.08]).
    ring_back = [_xform(x, 0.08, z) for x, z in outer_pts]
    ring_front = [_xform(x, -0.05, z) for x, z in outer_pts]
    ring_bezel = [_xform(x, -0.065, z) for x, z in inner_pts]
    ring_screen = [_xform(x, -0.042, z) for x, z in inner_pts]
    _loft_rings(b, "iron", [ring_back, ring_front], caps=False)
    b.face("charcoal", ring_back[::-1])
    # Front rounded dark charcoal bezel sloping into the recessed dark screen panel.
    n_p = len(outer_pts)
    for i in range(n_p):
        j = (i + 1) % n_p
        b.face("charcoal", [ring_front[i], ring_front[j], ring_bezel[j], ring_bezel[i]])
        b.face("iron", [ring_bezel[i], ring_bezel[j], ring_screen[j], ring_screen[i]])
    b.face("black", ring_screen)

    # Compact side/rear R/G ceramic wire insulator posts (reusing _insulator_post scaled compact).
    for sx, band in ((-1, "rustic_red"), (1, "rustic_green")):
        ix = sx * 0.33
        b.cyl("iron", (ix, 0.22, 0.34), (ix, 0.28, 0.56), 0.024, 6)
        _insulator_post(b, (ix, 0.28, 0.56), (sx * 0.14, 0.16, 0.96), scale=0.72, band_mat=band)
        _wire(b, band, [
            (sx * 0.28, 0.16, 0.38),
            (sx * 0.38, 0.24, 0.46),
            (ix, 0.28, 0.58),
        ], r=0.016, n=4, bend_r=0.04)

    return m


# ---------------------------------------------------------------------------
# 5. Power Switch (2x2, <= 1,800 tris, twin fulgora_blue housings & SwitchBlade)
# ---------------------------------------------------------------------------

def build_power_switch():
    """Factorio 2.1 HR power-switch: twin angled blue housings, copper jaws & hinged SwitchBlade."""
    m = Model("power-switch", seconds=2.0)
    b = m.body
    glow = m.part("glow")

    # 12 swatches (<= 16 limit):
    # charcoal, iron, steel, fulgora_blue, copper, ceramic, red, green,
    # grille, tarnish, lime, signal_red

    # Grounded dark plinth deck spanning both housings with central recessed gap channel.
    b.box("charcoal", (0.0, 0.0, 0.035), (1.68, 1.50, 0.07))
    b.box("iron", (0.0, 0.0, 0.072), (0.52, 1.18, 0.025))

    # Left (West) & Right (East) angled fulgora_blue cast housings across the central air gap.
    for sx in (-1, 1):
        hx = sx * 0.56
        # Tapered cast housing extruded along Y (wider base, angled inner shoulder facing air gap).
        xz_prof = [
            (hx - sx * 0.31, -0.70, 0.05),
            (hx + sx * 0.29, -0.70, 0.05),
            (hx + sx * 0.26, -0.70, 0.72),
            (hx + sx * 0.06, -0.70, 0.90),
            (hx - sx * 0.24, -0.70, 0.90),
            (hx - sx * 0.31, -0.70, 0.52),
        ]
        b.prism("fulgora_blue", xz_prof, (0.0, 1.40, 0.0))
        # Steel corner armor straps along outer vertical shoulders (matching ref-north.png).
        for sy in (-0.34, 0.34):
            b.box("rustic_steel", (hx + sx * 0.28, sy, 0.44), (0.05, 0.14, 0.36))
        # Top-north high-voltage ceramic insulator stalk angled gently outward & north.
        b.cyl("iron", (hx + sx * 0.04, 0.54, 0.88), (hx + sx * 0.04, 0.54, 0.96), 0.095, 8)
        _insulator_post(b, (hx + sx * 0.04, 0.54, 0.95), (sx * 0.28, 0.22, 0.93), scale=1.42, band_mat="rustic_enamel")

    # Left (West) housing inner steel jaw carrier plate facing east (+X).
    b.box("iron", (-0.28, 0.06, 0.62), (0.14, 0.76, 0.56), bevel=0.02)
    b.box("rustic_steel", (-0.22, 0.06, 0.62), (0.08, 0.64, 0.48), bevel=0.015)
    # West-south circuit terminal box + twin R/G ceramic insulators & jumper loops (ref-north.png).
    b.box("iron", (-0.54, -0.70, 0.32), (0.42, 0.14, 0.28), bevel=0.015)
    for ox, band in ((-0.12, "rustic_red"), (0.10, "rustic_green")):
        ix = -0.54 + ox
        _insulator_post(b, (ix, -0.74, 0.30), (0.0, -0.82, 0.56), scale=0.88, band_mat=band)
        _wire(b, band, [
            (ix, -0.68, 0.38),
            (ix + 0.08, -0.62, 0.54),
            (-0.30, -0.32, 0.56),
        ], r=0.020, n=5, bend_r=0.05)

    # Right (East) housing recessed steel blade receiver plate facing west (-X).
    b.box("iron", (0.28, 0.06, 0.62), (0.14, 0.78, 0.56), bevel=0.02)
    b.box("rustic_steel", (0.23, 0.06, 0.62), (0.06, 0.66, 0.46))
    # Twin recessed copper contact jaw slots receiving the moving knife blades.
    for by in (-0.12, 0.24):
        b.box("charcoal", (0.20, by, 0.62), (0.04, 0.08, 0.30))
        b.box("rustic_copper", (0.20, by - 0.045, 0.62), (0.08, 0.025, 0.22))
        b.box("rustic_copper", (0.20, by + 0.045, 0.62), (0.08, 0.025, 0.22))

    # Right (East) housing green & red status LED indicators (matching ref-north.png).
    for ly, lmat in ((-0.26, "lime"), (-0.44, "signal_red")):
        b.cyl("iron", (0.58, ly, 0.88), (0.58, ly, 0.94), 0.065, 8)
        glow.cyl(lmat, (0.58, ly, 0.94), (0.58, ly, 0.99), 0.042, 8)
    # Right-south louver vent access panel.
    b.box("tarnish", (0.54, -0.71, 0.28), (0.34, 0.06, 0.26))
    b.box("grille", (0.54, -0.742, 0.28), (0.24, 0.02, 0.18))

    # Animated hinged SwitchBlade lever: oscillating cleanly between closed (0) & open (-0.72 rad UP).
    hinge_x, hinge_z = -0.22, 0.62
    blade = m.part(
        "SwitchBlade",
        pivot=(hinge_x, 0.06, hinge_z),
        axis=Y,
        motion=lambda t: (O, -0.72 * (0.5 - 0.5 * cos(tau * t))),
    )
    # Twin heavy copper knife-switch blades bridging the central air gap (-0.22 .. +0.20).
    for by in (-0.12, 0.24):
        blade.cyl("iron", (hinge_x, by - 0.045, hinge_z), (hinge_x, by + 0.045, hinge_z), 0.036, 8)
        blade.box("rustic_copper", (hinge_x + 0.21, by, hinge_z), (0.44, 0.040, 0.105), bevel=0.006)
    # Insulated dark steel & charcoal crossbar handle joining the twin blade tips.
    blade.box("rustic_steel", (hinge_x + 0.36, 0.06, hinge_z + 0.04), (0.075, 0.48, 0.075), bevel=0.01)
    blade.cyl("charcoal", (hinge_x + 0.36, -0.18, hinge_z + 0.09), (hinge_x + 0.36, 0.30, hinge_z + 0.09), 0.032, 8)

    return m


# ---------------------------------------------------------------------------
# Entrypoint & Verification
# ---------------------------------------------------------------------------

def _verify_model(m):
    """Run build.py-compatible geometry, UV, and animation sanity checks."""
    assert len({p.name for p in m.parts}) == len(m.parts)
    tris = 0
    surfaces = 0
    mats = set()
    for p in m.parts:
        if p.motion:
            d, a = p.motion(0)
            e, b = p.motion(1)
            assert math.dist(d, e) < 1e-6 and abs(math.remainder(a - b, tau)) < 1e-6, p.name
            prev = a
            frames = round(m.seconds * 60)
            for i in range(1, frames + 1):
                pos, ang = p.motion(i / frames)
                assert all(math.isfinite(x) for x in pos)
                assert abs(math.remainder(ang - prev, tau)) < 0.51, (p.name, ang - prev)
                prev = ang
        for key, (vertices, indices) in p.groups.items():
            mats.add(key)
            surfaces += 1
            tris += len(indices) // 3
            for i in range(0, len(indices), 3):
                a, b_v, c = [vertices[k][0] for k in indices[i:i + 3]]
                n = cross(sub(b_v, a), sub(c, a))
                assert dot(n, n) > 1e-20, (p.name, a, b_v, c)
            for _xyz, n, uv in vertices:
                assert abs(dot(n, n) - 1) < 1e-5 and all(0 <= v <= 1 for v in uv)
    return tris, surfaces, sorted(mats)


TARGETS = (
    ("fusion-generator", build_fusion_generator),
    ("cargo-landing-pad", build_cargo_landing_pad),
    ("selector-combinator", build_selector_combinator),
    ("display-panel", build_display_panel),
    ("power-switch", build_power_switch),
)


def main():
    PACK.mkdir(parents=True, exist_ok=True)
    for name, fn in TARGETS:
        m = fn()
        tris, surfaces, mats = _verify_model(m)
        out = PACK / f"{name}.glb"
        m.save(out)
        print(f"wrote {out.name:<28s} tris={tris:5d}  surfaces={surfaces:2d}  groups={mats}")


if __name__ == "__main__":
    main()
