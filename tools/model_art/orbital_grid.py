"""Batch 015 — Orbital & Grid generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - fusion-generator    (3x5, Aquilo plasma-turbine, north coolant ports, spinning CoilRotor & gear mesh)
  - cargo-landing-pad   (8x8, weathered olive/steel/red drop hub, NE pit, NW command, SW turbine, SE dish)
  - selector-combinator (1x2, Batch 008 combinator family in green with dual R/G leads and brass hoses)
  - display-panel       (1x1, olive pedestal cabinet, tilted dark-glass monitor, compact R/G posts)
  - power-switch        (2x2, split blue housings, sliding twin contacts and a working arc)
"""
import math
from math import cos, pi, radians, sin, sqrt, tau
from pathlib import Path

import finish
from circuits_signals import _logic_case, _insulator_post, _wire
from fittings import coupling
from forge import Model, O, X, Y, Z, add, basis, cross, dot, mul, rotate, sub, unit
from glow_parts import check_glow, mouth, quad, slit
from mechanisms import check_gear_mesh, curved_pipe, gear_wheel
from orbital_infra import _louver_box, _parabolic_dish, _pit_interior
from power_grid import _bellows_hose


ROOT = Path(__file__).resolve().parents[2]
PACK = ROOT / "model-packs" / "foundry"

# Factorio's plasma ({1, 0, 0.4} on the screen: fusion-system-pictures.lua glow_color), in linear light.
finish.GLOW["plasma"] = [1.0, .004, .133]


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
    """Aquilo longitudinal plasma-turbine generator (3x5) with north coolant couplings.

    At work its plasma shows as in Factorio (fusion-generator-north-glow.png): a closed ring round the coil between
    drum and turbine, slits between the drum's windings, one on the turbine's back, and the two inputs."""
    m = Model("fusion-generator", seconds=2.0)
    b = m.body
    glow = m.part("anim_glow_plasma")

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
    for i in range(9):
        # In the open gap past each winding's clamp; none under the louvered hood on top.
        a = radians(4 + 172 * i / 9) + 0.222
        if abs(cos(a)) < 0.36:
            continue
        out = (cos(a), 0.0, sin(a))
        along = (-0.05 * sin(a), 0.0, 0.05 * cos(a))
        mid = (1.14 * cos(a), 1.17, drum_cz + 1.14 * sin(a))
        ends = [add(mid, (0, dy, 0)) for dy in (-0.15, 0.15)]
        quad(glow, "plasma", [add(ends[0], along), add(ends[1], along), sub(ends[1], along), sub(ends[0], along)], out)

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
    # The plasma's own ring round the coil's middle, held between two steel hoops: the coil turns inside it.
    for i in range(24):
        a0, a1 = tau * i / 24, tau * (i + 1) / 24
        if sin((a0 + a1) / 2) < -0.6:
            continue  # (its foot is inside the chassis)
        ring = [(0.672 * cos(a), y, rotor_cz + 0.672 * sin(a)) for a, y in ((a0, 0.25), (a1, 0.25), (a1, 0.39), (a0, 0.39))]
        quad(glow, "plasma", ring, (cos((a0 + a1) / 2), 0.0, sin((a0 + a1) / 2)))
    for y in (0.205, 0.39):
        b.ring("rustic_steel", (0.0, y, rotor_cz), (0.0, y + 0.045, rotor_cz), 0.70, 0.64, 16)
    # A plasma slit across the turbine's back.
    slit(b, glow, [((0.0, -1.42, 1.215), unit((0, -0.36, 1))), ((0.0, -1.58, 1.155), unit((0, -0.36, 1)))], (1, 0, 0), 0.15, "iron")
    # Twin small circular top cap hatches flanking the forward nose.
    for sx in (-1, 1):
        b.cyl("rustic_blue", (sx * 0.26, -1.86, 0.96), (sx * 0.26, -1.86, 1.07), 0.09, 8)
        b.cyl("iron", (sx * 0.26, -1.86, 1.07), (sx * 0.26, -1.86, 1.09), 0.055, 8)

    # South nose plasma nozzle throat (recessed glowing plasma core).
    b.ring("rustic_blue", (0.0, -2.30, 0.62), (0.0, -2.10, 0.62), 0.29, 0.19, 12)
    b.ring("rustic_copper", (0.0, -2.32, 0.62), (0.0, -2.24, 0.62), 0.21, 0.13, 10)
    mouth(glow, (0.0, -2.262, 0.62), (0, -1, 0), 0.128)
    b.box("iron", (0.0, -2.20, 0.28), (0.94, 0.42, 0.34), bevel=0.03)

    # Twin south plasma intake ports at (±1.0, -2.5) (flush inside y >= -2.50!).
    for sx in (-1.0, 1.0):
        b.box("rustic_blue", (sx, -2.22, 0.48), (0.58, 0.44, 0.56), bevel=0.04)
        b.ring("iron", (sx, -2.49, 0.48), (sx, -2.36, 0.48), 0.25, 0.17, 10)
        mouth(glow, (sx, -2.455, 0.48), (0, -1, 0), 0.165)
        # What shows of it from above once it stands against a reactor: a pair of slits leaning together, as Factorio's.
        for side in (-1, 1):
            along = unit((-side * 0.26, 1, 0))
            foot = (sx + side * 0.15, -2.38, 0.76)
            slit(b, glow, [(foot, (0, 0, 1)), (add(foot, mul(along, 0.30)), (0, 0, 1))], cross(along, (0, 0, 1)), 0.045, "iron")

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
    check_glow(m)
    return m


# ---------------------------------------------------------------------------
# 2. Cargo Landing Pad (8x8, <= 20,000 tris, olive/steel/red drop hub)
# ---------------------------------------------------------------------------

def _pad_studs(part, x, y, z, radius, count, size=0.046, mat="steel"):
    """Seat a circle of hex bolts on an upward-facing plate."""
    for k in range(count):
        a = tau * (k + 0.5) / count
        cx, cy = x + radius * cos(a), y + radius * sin(a)
        part.cyl(mat, (cx, cy, z - 0.005), (cx, cy, z + size * 0.63), size, 6)


def _pad_receiver(m):
    """Split the receiving drum and its travel stops from the pod-driven upper hatch."""
    b = m.body
    x, y, z = 1.10, 1.38, 2.41
    _pit_interior(b, x, y, 1.56, 1.95, 0.26, z, "iron", segs=24)
    # A dark sump above the deck plates, with a separate impact buffer at the bottom.
    b.cyl("black", (x, y, 0.54), (x, y, 0.70), 1.61, 24)
    b.ring("iron", (x, y, 0.69), (x, y, 0.76), 0.90, 0.68, 12)
    b.ring("black", (x, y, z - 0.34), (x, y, z - 0.18), 1.98, 1.94, 24)
    for k in range(12):
        a = (k + 0.5) * tau / 12
        ca, sa = cos(a), sin(a)
        # Recessed wall panels with a line of external tension straps around the rim.
        b.box("iron", (x + 1.96 * ca, y + 1.96 * sa, 1.31),
              (0.15, 0.23, 2.22), rot=(0, 0, a))
        b.box("rustic_steel", (x + 1.94 * ca, y + 1.94 * sa, z - 0.06),
              (0.26, 0.27, 0.20), rot=(0, 0, a))
        b.box("black", (x + 1.52 * ca, y + 1.52 * sa, z - 0.24),
              (0.14, 0.17, 0.40), rot=(0, 0, a))
    for angle in (0.1, 1.82, 3.34, 4.42):
        d = (cos(angle), sin(angle), 0)
        b.pipe("rustic_copper", [add((x, y, h), mul(d, r))
                                for r, h in ((1.58, 2.23), (1.36, 2.14), (1.36, 1.13),
                                             (1.23, 0.96), (1.06, 0.70))], 0.055, 6)

    # Positive lid_pad rotation lifts the inboard edge around a NW-SE axle.
    def at(along, across, h):
        return (x + (along - across) * sqrt(0.5), y + (along + across) * sqrt(0.5), z + h)

    pivot = at(1.98, 0, 0.28)
    lid = m.part("anim_lid_pad", pivot=pivot)
    lid.cyl("black", (x, y, z + 0.03), (x, y, z + 0.12), 1.75, 32)
    lid.cyl("deck", (x, y, z + 0.12), (x, y, z + 0.25), 1.78, 32, r2=1.69)
    lid.cyl("iron", (x, y, z + 0.25), (x, y, z + 0.31), 0.99, 24)
    lid.cyl("gunmetal", (x, y, z + 0.31), (x, y, z + 0.36), 0.98, 24, r2=0.93)
    _pad_studs(lid, x, y, z + 0.36, 0.79, 12, 0.052, "iron")
    # Paint follows the curved steel rim. Keep each segment on the same atlas page.
    for start in (12, 28):
        for k in range(start, start + 8):
            a, b1 = k * tau / 32, (k + 1) * tau / 32
            lid.face("fulgora_blue", [(x + r * cos(t), y + r * sin(t), z + 0.256)
                                     for t, r in ((a, 1.14), (a, 1.68), (b1, 1.68), (b1, 1.14))])
    _pad_studs(lid, x, y, z + 0.257, 1.54, 24)
    b.cyl("iron", at(1.98, -0.99, 0.28), at(1.98, 0.99, 0.28), 0.12, 10)
    for side in (-1, 1):
        s = side * 0.48
        b.box("iron", at(2.08, side * 0.82, -0.88), (0.48, 0.33, 2.56), rot=(0, 0, pi/4))
        b.box("rustic_yellow", at(2.05, side * 0.82, 0.28), (0.54, 0.31, 0.40),
              bevel=0.05, rot=(0, 0, pi/4))
        lid.cyl("rustic_steel", at(1.98, s-0.16, 0.28), at(1.98, s+0.16, 0.28), 0.20, 10)
        lid.beam("iron", at(0.42, s, 0.41), at(1.99, s, 0.28), 0.22, 0.17)
        lid.cyl("steel", at(0.79, s, 0.47), at(1.82, s, 0.39), 0.055, 6)
        lid.beam("rustic_steel", at(-1.61, s, 0.28), at(-0.98, s, 0.28), 0.15, 0.09)
    lid.beam("rustic_steel", at(0.44, -0.59, 0.40), at(0.44, 0.59, 0.40), 0.13, 0.15)
    lid.beam("iron", at(-1.53, -0.62, 0.32), at(-1.53, 0.62, 0.32), 0.16, 0.14)


def _pad_command(b, glow):
    """Red armoured communications cabinet, inspection well and two ceramic aerials."""
    x, y = -2.14, 1.92
    _louver_box(b, "iron", "black", (x, y, 1.02), (2.38, 2.56, 1.58))
    _louver_box(b, "rustic_olive", "black", (-3.26, y, 0.95), (0.60, 2.38, 1.42), face="-x")
    b.prism("deck", _chamfer_rect_xy(1.26, 1.29, 0.32, x, y, 1.72), (0, 0, 0.57))
    b.prism("rustic_red", _chamfer_rect_xy(1.07, 1.10, 0.29, x, y, 2.27), (0, 0, 0.36))
    b.cyl("black", (x, y, 2.62), (x, y, 2.65), 0.45, 16)
    b.ring("rustic_steel", (x, y, 2.62), (x, y, 2.76), 0.51, 0.34, 16)
    _pad_studs(b, x, y, 2.76, 0.425, 10, 0.047)
    for dy in (-0.87, 0.87):
        b.box("deck", (x, y + dy, 2.66), (0.88, 0.28, 0.12), bevel=0.035)
        for dx in (-0.31, 0.31):
            b.cyl("iron", (x + dx, y + dy, 2.71), (x + dx, y + dy, 2.77), 0.059, 5)
    for side in (-1, 1):
        dx = x + 0.93 * side
        b.box("rustic_red", (dx, y, 2.54), (0.41, 1.50, 0.30), bevel=0.07)
        for t in (-0.56, 0, 0.56):
            b.cyl("steel", (dx, y+t, 2.68), (dx, y+t, 2.73), 0.058, 5)
        b.pipe("rustic_steel", [(dx, 1.01, 2.40), (dx, 0.49, 2.31),
                                (dx, 0.29, 2.10), (dx, 0.29, 1.02)], 0.112, 7)
    # Separate cable runs terminate at sockets, away from the opening hatch.
    for yy, mat in ((1.55, "rustic_red"), (2.29, "rustic_green")):
        b.pipe(mat, [(-1.84, yy, 2.62), (-1.64, yy, 2.76), (-1.26, yy, 2.76),
                     (-0.94, yy, 2.46), (-0.86, yy, 1.93)], 0.060, 6)
    b.cyl("fulgora_blue", (-2.12, 2.79, 2.71), (-2.12, 2.79, 3.21), 0.16, 10)
    b.cyl("gunmetal", (-2.47, 2.79, 2.71), (-2.47, 2.79, 3.73), 0.12, 10, r2=0.08)
    b.cyl("steel", (-2.47, 2.79, 3.73), (-2.47, 2.79, 4.97), 0.04, 6, r2=0.02)
    glow.cyl("signal_red", (-2.47, 2.79, 4.95), (-2.47, 2.79, 5.04), 0.048, 6)
    b.pipe("rustic_yellow", [(-2.47, 2.79, 4.27), (-2.32, 2.79, 4.16),
                             (-2.29, 2.79, 3.58), (-2.12, 2.79, 3.18)], 0.025, 5)


def _pad_turbine(m):
    """Induction fan under a fixed bridge, with a ribbed return and exhaust hood."""
    b = m.body
    x, y = -1.59, -0.99
    b.cyl("iron", (x, y, 0.23), (x, y, 0.70), 1.37, 20)
    b.cyl("black", (x, y, 0.70), (x, y, 0.76), 1.28, 20)
    b.ring("rustic_olive", (x, y, 0.63), (x, y, 1.63), 1.34, 1.13, 24)
    b.ring("tarnish", (x, y, 1.63), (x, y, 1.71), 1.36, 1.12, 24)
    b.ring("iron", (x, y, 0.95), (x, y, 1.04), 1.38, 1.32, 24)
    for k in range(8):
        a = tau*k/8
        b.box("rustic_steel", (x + 1.33*cos(a), y + 1.33*sin(a), 1.22),
              (0.14, 0.20, 0.82), rot=(0,0,a))
    for i in range(9):
        a = (i-4)*0.17
        b.box("gunmetal", (x+1.44*cos(a), y+1.44*sin(a), 1.53),
              (0.36, 0.105, 0.18), rot=(0, 0, a))
    b.ring("iron", (x, y, 1.09), (x, y, 1.41), 1.14, .955, 28)
    rotor = m.part("PadTurbine", pivot=(x, y, 1.10), axis=Z, motion=lambda t: (O, tau*t))
    rotor.cyl("rustic_copper", (x, y, 0.78), (x, y, 1.48), 0.35, 12)
    # The 32 animation frames advance about four vane pitches anticlockwise.
    # Sweep successive radial sections of each blade back from the hub.
    for k in range(32):
        a = tau*k/32
        def vane(r, bend, h):
            return (x+r*cos(a+bend), y+r*sin(a+bend), h)
        for r0, r1, a0, a1 in ((.342, .53, 0, -.045), (.53, .73, -.045, -.133),
                               (.73, .907, -.133, -.25)):
            corners = [vane(r0, a0, 1.315), vane(r1, a1, 1.315),
                       vane(r1, a1+.102, 1.184), vane(r0, a0+.102, 1.184)]
            rotor.face("deck", corners)
            rotor.face("iron", [add(q, (0, 0, -.022)) for q in reversed(corners)])
            for j in ((0, 2, 1) if r1 > .9 else (0, 2)):
                q, s = corners[j], corners[(j+1)%4]
                rotor.face("rustic_steel", [s, q, add(q, (0, 0, -.022)), add(s, (0, 0, -.022))])
    b.cyl("iron", (x, y, 1.42), (x, y, 1.89), 0.29, 12)
    b.cyl("steel", (x, y, 1.89), (x, y, 2.01), 0.25, 8, r2=0.18)
    b.beam("gunmetal", (x, y, 1.81), (-2.47, -2.01, 1.67), 0.36, 0.19)
    b.pipe("rustic_steel", [(x, y, 1.69), (-0.66, -0.93, 1.69),
                            (-0.42, -1.05, 1.67), (-0.21, -1.47, 1.17)], 0.075, 6)

    # The curved shroud terminates in a slatted throat and a banded return line.
    b.box("rustic_steel", (-2.67, -2.38, 1.18), (0.96, 1.53, 0.84), 0.14, (0.32, 0, -0.59))
    b.box("black", (-3.04, -2.96, 0.78), (0.77, 0.23, 0.52), 0.05, (0, 0, -0.59))
    for i in range(-2, 3):
        b.box("rustic_copper", (-3.13+0.11*i, -3.09-0.073*i, 0.78),
              (0.057, 0.08, 0.40), rot=(0, 0, -0.59))
    b.pipe("iron", [(-3.32, 0.92, 1.08), (-3.32, -0.23, 1.08), (-3.55, -0.51, 0.96),
                    (-3.55, -2.83, 0.55), (-3.20, -3.32, 0.55), (-2.20, -3.32, 0.55),
                    (-2.02, -3.04, 0.73), (-2.02, -2.25, 0.73)], 0.135, 8)
    for yy in (-2.42, -1.44, -0.76):
        h = 0.96 + (yy+0.51)*0.41/2.32
        b.cyl("deck", (-3.55, yy+0.06, h), (-3.55, yy-0.06, h-0.02), 0.17, 8)


def _pad_telemetry(m, glow):
    """Stepped service platform, switchgear and a fixed antenna with a braced rim."""
    b = m.body
    b.prism("iron", _chamfer_rect_xy(1.57, 1.04, 0.32, 1.66, -2.30, 0.28), (0, 0, 0.67))
    b.prism("rustic_olive", _chamfer_rect_xy(1.61, 1.07, 0.34, 1.66, -2.30, 0.89), (0, 0, 0.18))
    _louver_box(b, "deck", "black", (0.98, -1.27, 1.16), (1.38, 1.18, 0.82))
    b.box("iron", (0.98, -1.27, 1.59), (1.11, 0.84, 0.09))
    for i in range(6):
        b.box("tarnish", (0.54+0.18*i, -1.27, 1.65), (0.097, 0.78, 0.107))
    b.box("rustic_steel", (1.78, -2.48, 1.24), (1.78, 0.80, 0.42), bevel=0.11)
    for i in range(3):
        x = 1.22+0.54*i
        b.box("gunmetal", (x, -2.54, 1.50), (0.44, 0.54, 0.16), 0.04, (0.38, 0, 0))
        b.box("black", (x, -2.60, 1.57), (0.28, 0.24, 0.04), rot=(0.38, 0, 0))
        glow.box("signal_red" if i == 2 else "lime", (x, -2.62, 1.60),
                 (0.13, 0.10, 0.043), rot=(0.38, 0, 0))
    for dx in (0.66, 1.11):
        b.box("iron", (dx, -3.47, 0.61), (0.085, 0.36, 0.81))
    for k in range(4):
        b.box("deck", (0.885, -3.62, 0.37+0.19*k), (0.44, 0.21, 0.064))
    for k in range(7):
        b.box("black", (1.65+0.16*k, -3.35, 0.61), (0.086, 0.07, 0.38))

    x, y = 2.51, -1.02
    _louver_box(b, "rustic_steel", "black", (x, y, 1.11), (1.28, 1.28, 1.63), face="+x")
    b.cyl("iron", (x,y,1.92), (x,y,2.09), 0.55, 12)
    b.cyl("deck", (x,y,2.09), (x,y,2.59), 0.30, 10, r2=0.21)
    _pad_studs(b, x, y, 2.09, 0.43, 8)
    dish = m.part("RadarDish")  # Fixed tracking direction in the installed hub artwork.
    center = (x, y, 2.62)
    forward = unit((.55, .22, .82))
    _parabolic_dish(dish, "tarnish", "iron", "gunmetal", center, forward,
                    radius=1.02, depth=0.25, n_az=16, n_rad=3)
    u, v = basis(forward)
    rim = add(center, mul(forward, 0.25))
    dish.ring("gunmetal", rim, add(rim, mul(forward, 0.04)), 1.035, 0.98, 16)
    dish.cyl("steel", add(center, mul(forward, .67)), add(center, mul(forward, 1.25)), .035, 8)
    dish.cyl("tarnish", add(center, mul(forward, 1.04)), add(center, mul(forward, 1.18)), .069, 10)
    dish.ring("rustic_steel", add(center, mul(forward, .065)),
              add(center, mul(forward, .094)), .556, .524, 20)
    for k in range(12):
        a = tau*k/12
        radial = add(mul(u,cos(a)), mul(v,sin(a)))
        dish.beam("rustic_steel", add(center, mul(radial, 0.13)),
                  add(rim, mul(radial, 1.01)), 0.043, 0.045, up=forward)


def build_cargo_landing_pad():
    """Receiving station. The fan runs continuously and the lid follows pod arrivals."""
    m = Model("cargo-landing-pad", seconds=8*64/60, bake_ao=True)
    b, glow = m.body, m.part("glow")
    b.prism("black", _chamfer_rect_xy(3.72, 3.68, 0.56), (0, 0, 0.18))
    b.prism("iron", _chamfer_rect_xy(3.59, 3.54, 0.57, z=0.18), (0, 0, 0.11))
    b.prism("rustic_olive", _chamfer_rect_xy(3.14, 3.03, 0.62, z=0.29), (0, 0, 0.31))
    _pad_receiver(m)
    _pad_command(b, glow)
    _pad_turbine(m)
    _pad_telemetry(m, glow)
    # Riveted service plates, paired drops below the command box, and the
    # banded run from the dish pedestal to the sloping instrument deck.
    for x in (-2.72, -2.39, -2.06, -1.73):
        b.pipe("deck", [(x, .92, 1.94), (x, .49, 1.91), (x, .29, 1.68),
                        (x, .29, 1.27), (x, .18, 1.06)], .089, 8)
        b.cyl("iron", (x, .29, 1.42), (x, .29, 1.54), .115, 8)
    for dx in (-.61, .61):
        b.box("gunmetal", (-2.14+dx, 1.92, 2.67), (.124, 1.13, .107), .026)
        for dy in (-.45, 0, .45):
            b.cyl("iron", (-2.14+dx, 1.92+dy, 2.71), (-2.14+dx, 1.92+dy, 2.75), .04, 6)
    b.pipe("rustic_copper", [(2.76, -1.19, 1.88), (2.98, -1.55, 1.94),
                             (2.98, -2.62, 1.51), (2.71, -3, 1.28), (2.43, -3, .95)], .076, 8)
    for t in (.17, .47, .77):
        c = (2.98, -1.55-1.07*t, 1.94-.43*t)
        b.cyl("iron", c, add(c, (0, -.067, -.027)), .105, 8)
    for i in range(8):
        b.cyl("steel", (1.35+i*.196, -3.352, .875), (1.35+i*.196, -3.397, .875), .03, 6)
    # Distribution manifold crosses the front apron to the instrument deck.
    _louver_box(b, "fulgora_blue", "black", (-0.69, -2.69, 0.70), (1.31, 0.73, 0.65))
    for i, mat in enumerate(("rustic_copper", "iron", "rustic_steel")):
        y = -3.39 + 0.20*i
        b.pipe(mat, [(-2.06,y,0.51), (-1.68,y,0.51), (-1.43,y,0.62),
                     (-1.36,-2.77,0.68)], 0.093, 6)
        b.pipe(mat, [(-0.19,-2.88+0.19*i,0.74), (0.06,-2.86+0.19*i,1.14),
                     (0.27,-2.65+0.19*i,1.19), (0.54,-2.56+0.19*i,1.19),
                     (0.61,-2.47+0.19*i,1.03)], 0.072, 6)
    b.pipe("rustic_copper", [(2.84,0.68,1.48), (3.38,0.54,1.29), (3.49,0.22,1.10),
                             (3.49,-2.65,0.83), (2.93,-3.04,0.64)], 0.11, 7)
    for h, mat in ((1.77, "rustic_red"), (1.66, "rustic_green")):
        b.pipe(mat, [(2.05,-1.51,1.75), (1.66,-1.44,h), (1.56,-0.66,h),
                     (1.12,-0.54,h), (0.91,-0.46,1.45)], 0.047, 6)
    return m


# ---------------------------------------------------------------------------
# 3. Selector combinator


def build_selector_combinator():
    m = Model("selector-combinator")
    b = m.body
    _logic_case(b, "rustic_rocket_green", .58, .35, .705, .52)
    # Deep transverse intake on the south shoulder below the symbol.
    b.box("tarnish", (0, -.273, .526), (.61, .203, .126), .022)
    b.box("black", (0, -.275, .59), (.55, .16, .014))
    for i in range(-4, 5):
        b.box("rib", (i*.059, -.274, .601), (.016, .166, .025))
    for s, colour in ((-1, "red"), (1, "green")):
        _wire(b, colour, [(s*.18, -.57, .39), (s*.33, -.471, .464),
                          (s*.39, -.335, .52), (s*.365, -.12, .556)], .03)
        _wire(b, colour, [(s*.25, .71, .51), (s*.365, .764, .285),
                          (s*.46, .55, .29), (s*.47, .21, .28), (s*.41, .12, .33)], .023)
        _bellows_hose(b, "rustic_brass", [(s*.37, .43, .51), (s*.454, .36, .58),
                                          (s*.46, .1, .46), (s*.46, -.19, .34),
                                          (s*.405, -.31, .285)], .04, segs=16, amp=.2)
        b.box("tarnish", (s*.407, -.435, .155), (.05, .23, .137), .012)
        for i in range(4):
            b.box("black", (s*.435, -.51+i*.05, .15), (.016, .024, .08))
    return m


# ---------------------------------------------------------------------------
# 4. Display Panel (1x1, <= 10,000 tris, olive pedestal & tilted glass monitor)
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

    for i in range(5):
        b.box("black", (-.205+i*.044, -.307, .16), (.019, .017, .122))
    for side in (-1, 1):
        b.box("tarnish", (side*.34, -.055, .169), (.065, .34, .172), .017)
        for y in (-.166, .057):
            b.cyl("steel", (side*.37, y, .166), (side*.39, y, .166), .028, 6)
    b.cyl("iron", (0, 0, .467), (0, 0, .523), .224, 16)
    _bellows_hose(b, "brass", [(.185, -.263, .227), (.24, -.33, .368),
                              (.298, -.26, .482), (.282, -.106, .53), (.214, -.05, .495)],
                  .033, segs=14, amp=.18)

    # Only the cabinet and leads follow the circuit orientation. The display
    # faces the camera side of the factory in all four sprite directions.
    cabinet = b
    b = m.part("anim_upright_still")
    b.cyl("rib", (0, 0, .522), (0, 0, .549), .215, 16)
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

    outer_pts = _rounded_frame_pts(0.38, 0.31, 0.115, segs=4)
    inner_pts = _rounded_frame_pts(0.346, 0.276, 0.096, segs=4)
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
    # Slight convexity catches a highlight on the unlit glass.
    inner = [_xform(x*.77, -.074, z*.77) for x, z in inner_pts]
    for i in range(n_p):
        j = (i+1) % n_p
        b.face("black", [ring_screen[i], ring_screen[j], inner[j], inner[i]])
    b.face("black", inner)
    b = cabinet

    # Compact side/rear R/G ceramic wire insulator posts (reusing _insulator_post scaled compact).
    for sx, band in ((-1, "red"), (1, "green")):
        ix = sx * 0.39
        b.cyl("iron", (ix, 0.22, 0.34), (ix, 0.28, 0.56), 0.024, 6)
        _insulator_post(b, (ix, 0.28, 0.56), (sx * 0.14, 0.16, 0.96), scale=0.72, band_mat=band)
        _wire(b, band, [
            (sx * 0.28, 0.16, 0.38),
            (sx * 0.453, 0.10, 0.265),
            (ix, 0.28, 0.58),
        ], r=0.016, n=4, bend_r=0.04)

    return m


# ---------------------------------------------------------------------------
# 5. Power switch


def _switch_cabinet(b, side):
    # Open air below the contacts. Separate front aprons taper into the steel guides.
    x = side*.626
    b.box("iron", (x, -.04, .049), (.674, 1.73, .098), .028)
    section = [(.299, .067), (.944, .067), (.88, .646), (.783, .753),
               (.458, .753), (.306, .555)]
    b.prism("rustic_blue", [(side*u, -.82, z) for u, z in section], (0, 1.57, 0))
    for y in (-.60, .45):
        b.beam("rib", (side*.93, y, .15), (side*.87, y, .649), .083, .04)
        b.cyl("steel", (side*.90, y, .52), (side*.929, y, .52), .031, 6)
    b.box("rustic_blue", (x, .61, .79), (.38, .34, .173), .039)
    b.cyl("rib", (x, .61, .87), (x, .61, .93), .116, 10)
    _insulator_post(b, (x, .61, .92), (side*.56, .05, .83), 1.53, "steel")
    for y in (-.695, .18):
        b.cyl("steel", (side*.765, y, .74), (side*.765, y, .77), .032, 6)


def build_power_switch():
    """State moves the carriage. Only the light inside the jaw cycles under power."""
    m = Model("power-switch", seconds=88/60)
    b = m.body
    for side in (-1, 1):
        _switch_cabinet(b, side)
    b.box("iron", (-.605, -.838, .288), (.435, .146, .321), .031)
    for x, band in ((-.702, "red"), (-.486, "green")):
        _insulator_post(b, (x, -.87, .286), (0, -.94, -.34), .83, band)
        _wire(b, band, [(x, -.91, .308), (x+.05, -.92, .455),
                        (-.305, -.865, .452), (-.323, -.75, .664), (-.431, -.68, .688)], .024)
    b.box("rib", (.603, -.835, .27), (.314, .069, .229), .019)
    for i in range(-2, 3):
        b.box("black", (.603+.054*i, -.875, .27), (.031, .019, .143))
    for y, mat in ((-.29, "green"), (-.476, "red")):
        b.cyl("iron", (.68, y, .746), (.68, y, .825), .078, 10)
        b.cyl(mat, (.68, y, .82), (.68, y, .857), .049, 10, r2=.035)

    # The native switch slide moves (+.30, 0, -.30) in generator coordinates.
    # Open fingers end at -.09. Closed fingers seat at +.21 in the paired slots.
    carriage = m.part("anim_switch")
    b.box("iron", (-.466, .028, .765), (.234, 1.21, .31), .04)
    b.box("tarnish", (-.47, .028, .924), (.201, 1.152, .042), .012)
    b.box("rib", (.322, .028, .527), (.158, 1.156, .447), .023)
    b.beam("tarnish", (.248, .028, .731), (.46, .028, .805), 1.145, .074)
    carriage.box("tarnish", (-.343, .028, .752), (.267, .983, .237), .047)
    carriage.box("steel", (-.336, .028, .874), (.224, .937, .035), .014)
    for y in (-.248, .304):
        carriage.box("rustic_copper", (-.198, y, .829), (.216, .093, .067), .01)
        for dy in (-.078, .078):
            b.box("rustic_copper", (.239, y+dy, .529), (.14, .059, .156), .01)
        b.box("black", (.346, y, .81), (.215, .102, .032), rot=(0, -.334, 0))
        # Keep the discharge inside each recessed contact window, including at coast-down.
        arc = m.part("ContactArc" + ("A" if y < 0 else "B"),
                     motion=lambda t: ((0, .012*sin(7*tau*t), .009*cos(4*tau*t)), 0))
        arc.pipe("arc", [(.267, y, .787), (.319, y+.02, .812),
                         (.362, y-.014, .826), (.413, y, .838)], .008, 5)
    for y in (-.45, .506):
        b.beam("iron", (-.425, y, .85), (-.111, y, .536), .069, .063)
        carriage.cyl("rib", (-.35, y, .875), (-.35, y, .91), .034, 6)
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
