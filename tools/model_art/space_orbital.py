"""Batch 010 — Space Age Orbital, Gleba & Rail generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - asteroid-collector (3x3 edge intake and articulated collectors.gd arm)
  - thruster           (4x5+ turbopump spine, heat-blued bell nozzle, flame/plume & 4 Zenith ports)
  - agricultural-tower (3x3 conservatory dome, NE octagonal mast & rotating crane turret)
  - biolab             (5x5 fleshy dome in geodesic cage, pumping bellows, five-vial carousel & vats)
  - train-stop         (2x2 east cabinet, lattice truss mast & cantilevered west rail gantry)
"""
from math import cos, pi, radians, sin, tau
from pathlib import Path

import finish
from asteroid_collector import build_asteroid_collector
from biolab import build_biolab
from fittings import coupling
from forge import Model, Z, sub
from mechanisms import curved_pipe, gear_wheel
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


def _rivet_row(part, mat, p0, p1, count, r=0.018):
    for i in range(count):
        t = i / max(1, count - 1)
        q = _lerp(p0, p1, t)
        part.box(mat, q, (r * 1.6, r * 1.6, r * 1.6))


# ---------------------------------------------------------------------------
# 2. Thruster (4x5+ turbopump spine, heat-blued bell nozzle & 4 Zenith ports)
# ---------------------------------------------------------------------------

THRUSTER_PORTS = (
    ((-2.0, 2.0), (-1, 0)),  # fuel_fluid_box west (-1.5, -2)
    ((2.0, 2.0), (1, 0)),    # oxidizer_fluid_box east (1.5, -2)
    ((-2.0, 0.0), (-1, 0)),  # oxidizer_fluid_box west (-1.5, 0)
    ((2.0, 0.0), (1, 0)),    # fuel_fluid_box east (1.5, 0)
)


# The level jet ends at 17.47, just inside the existing 17.5-tile envelope.
EXHAUST_LENGTH = 12.4


def _bell(t, radius=0.0, angle=0.0):
    """Coaxial throat, liner and jet. South is -Y here and +Z in Godot."""
    return (radius * cos(angle), -3.07 - t, -0.25 + radius * sin(angle))


def _thruster_frame(b, profile):
    # A recessed mounting shoe, leaving the outside edges open around all
    # four ports. The sprung front crossmember carries the pump housing.
    b.prism("black", _octagon(1.64, 2.34, 0.52, cy=0.08), (0, 0, 0.14))
    b.prism("iron", _octagon(1.16, 2.17, 0.35, cy=0.12, z=0.13), (0, 0, 0.52))
    for face, normal in THRUSTER_PORTS:
        coupling(b, face, normal, profile, horizontal=True)
        side, y = normal[0], face[1]
        b.cyl("iron", (1.80 * side, y, 0.5), (0.79 * side, y, 0.5), 0.282, 12, caps=False)
        colour = "rustic_red" if side * (y - 1) < 0 else "rustic_blue"
        b.cyl(colour, (1.52 * side, y, 0.5), (1.67 * side, y, 0.5), 0.29, 12, caps=False)
        # Pressed elbows seat behind the flange. Leave the mouth open all
        # the way to the joint plane, even with the upper cover fitted.
        b.cyl("iron",(side*1.399,y,.50),(side*1.399,y,.891),.302,8,r2=.255)
        b.cyl("fulgora_cream",(side*1.399,y,.877),(side*1.47,y,1.03),.265,8,r2=.172)
        b.cyl("gunmetal",(side*1.47,y,1.028),(side*1.47,y,1.071),.118,6)
    for side in (-1, 1):
        x = side * 1.45
        b.box("black", (x, 1.0, 0.36), (0.51, 1.72, 0.48))
        b.box("iron", (x, -1.13, 0.30), (0.49, 2.58, 0.43), bevel=0.065)
        b.beam("gunmetal", (side * 1.03, 2.36, 0.89), (side * 1.69, 1.36, 0.52), 0.13, 0.14)
        # The outside rails carry the side trunnions down to the skirt.
        # Split them at the two plumbing stations, as on the mounting shoe.
        edge = 1.82*side
        for lo,hi in ((.483,1.512),(-2.067,-.489)):
            b.box("iron",(edge,(lo+hi)/2,.318),(.257,hi-lo,.492))
            for y in (lo+.143,hi-.143):
                b.box("gunmetal",(edge,y,.59),(.273,.167,.125),rot=(0,0,.16*side))
                b.cyl("black",(edge,y,.637),(edge,y,.69),.055,5)
        b.beam("iron",(edge,-2.494,.382),(side*1.651,-3.778,-.23),.21,.23)
        b.beam("gunmetal",(edge,-2.42,.373),(side*1.68,-3.21,.132),.099,.128)
        b.beam("gunmetal",(edge,-2.022,.337),(edge,-2.555,.337),.206,.22)
        # Each rebound spring is trapped between two heavy lugs on the spine.
        cx = 0.77 * side
        b.cyl("black", (cx, 1.51, 1.22), (cx, 2.36, 1.22), 0.139, 8)
        for i in range(5):
            y = 1.65 + 0.137 * i
            b.cyl("gunmetal", (cx, y, 1.22), (cx, y + 0.072, 1.22), 0.204, 8)
        for y in (1.57, 2.35):
            b.box("fulgora_cream", (cx, y, 0.944), (0.54, 0.155, 0.89), bevel=0.036)
            b.cyl("iron", (cx, y, 1.37), (cx, y, 1.44), 0.086, 6)


def _turbopump(model, side):
    # Small impellers below the armoured motor, partly covered by the
    # cross-feed lines. Keep both hubs visible along the shaft axis.
    b = model.body
    x, y = 1.32 * side, 0.96
    b.cyl("iron", (x, y, 0.42), (x, y, 0.81), 0.465, 14, r2=0.427)
    b.cyl("black", (x, y, 0.80), (x, y, 0.84), 0.38, 14)
    b.ring("gunmetal", (x, y, 0.8), (x, y, 0.942), 0.428, 0.348, 16)
    rotor = model.part("anim_spin_fan" if side < 0 else "anim_spin_rotor", (x, y, 0.86))
    rotor.cyl("iron", (x, y, 0.84), (x, y, 0.948), 0.114, 10)
    rotor.cyl("steel", (x, y, 0.946), (x, y, 0.97), 0.069, 6)
    # Outlet vanes turn back against the impeller rotation. A thin swept
    # backing disc closes the gaps beneath them without filling the inlet.
    rotor.cyl("black",(x,y,.843),(x,y,.855),.331,12)
    for i in range(4):
        a = tau*i/4
        u,v = x+.388*cos(a),y+.388*sin(a)
        b.cyl("rustic_steel",(u,v,.937),(u,v,.972),.031,5)
    for i in range(7):
        a = i * tau / 7

        def vane(r, da, z):
            ang = a + side * da
            return x + r * cos(ang), y + r * sin(ang), z
        blade = [vane(.089,0,.882),vane(.199,.051,.868),
                 vane(.328,.295,.855),vane(.317,.546,.902),
                 vane(.193,.302,.914),vane(.089,.292,.924)]
        rotor.prism("steel" if i == 0 else "rustic_steel", blade, (0, 0, 0.018))
    for dy in (-1, 1):
        curved_pipe(b, "iron",
                    [(side * 1.54, y + dy, 0.67), (side * 1.59, y + 0.45 * dy, 0.95),
                     (side * 1.48, y + 0.30 * dy, 1.036), (side * 0.71, y + 0.19 * dy, 1.10)],
                    0.064, 6, bend_steps=2, flanges=False)


def _thruster_spine(b):
    # Unequal castings and service looms break up the symmetry of the two
    # pressure circuits. The high point is a rounded, riveted split cover.
    b.prism("black", _octagon(0.88, 1.22, 0.24, cy=0.93, z=0.58), (0, 0, 0.49))
    b.cyl("fulgora_cream", (-0.035, 0.26, 1.12), (-0.035, 2.20, 1.12), 0.537, 14, r2=0.418)
    b.cyl("enamel", (-0.45, 0.06, 1.07), (-0.45, 1.56, 1.07), 0.405, 12, r2=0.33)
    b.box("fulgora_cream", (-0.33, 0.60, 1.18), (1.11, 1.20, 0.51), bevel=0.117)
    b.box("fulgora_cream", (0.04, 1.12, 1.559), (0.49, 1.69, 0.145), bevel=0.038)
    for side in (-1, 1):
        x = 0.04 + side * 0.177
        _rivet_row(b, "gunmetal", (x, 0.46, 1.639), (x, 1.77, 1.639), 6, 0.034)
    b.cyl("iron", (0.56, 0.16, 1.17), (0.56, 1.72, 1.17), 0.224, 10)
    for y in (0.23, 0.68, 1.22, 1.53):
        b.cyl("gunmetal", (0.56, y, 1.17), (0.56, y + 0.106, 1.17), 0.261, 10)
    for i, material in enumerate(("rustic_red", "green", "rustic_blue")):
        dy = i * 0.115
        curved_pipe(b, material,
                    [(-1.78, 0.03, 0.72), (-1.57, 0.12 + dy, 0.93),
                     (-1.14, -0.02 + dy, 1.085), (-0.938, 0.08 + dy, 1.318),
                     (-0.808, 0.35 + dy, 1.46), (-0.35, 0.53 + dy, 1.40)],
                    0.037, 6, bend_steps=2, flanges=False)
    b.beam("iron", (-0.817, 0.303, 1.430), (-0.817, 0.623, 1.430), 0.097, 0.142)
    b.beam("iron", (-1.73, -0.087, 0.779), (-1.70, 0.214, 0.812), 0.088, 0.136)
    # Slotted cover on the oxidizer return, next to the spring seat.
    b.box("iron",(1.109,1.819,1.063),(.283,.434,.103),rot=(0,0,.341))
    for i in range(5):
        b.box("rustic_steel",(1.166-.028*i,1.674+.074*i,1.125),(.224,.031,.047),rot=(0,0,.341))
    # Three hose unions on the front of the casting, each with a crimped
    # ferrule and a corresponding supply line to the lower valve block.
    unions = [(-0.56, 0.143, 1.14, -0.45, "iron"), (-0.13, 0.196, 1.14, -0.62, "conduit"),
              (0.36, 0.238, 1.24, -0.71, "iron")]
    for x, r, z, end, pipe_material in unions:
        b.cyl("iron", (x, 0.37, z), (x, end, z), r, 10)
        for y in (end, end + 0.23, end + 0.46):
            b.cyl("steel" if y == end else "gunmetal", (x, y, z), (x, y + 0.105, z), r * 1.13, 10)
        b.cyl("black", (x, end - 0.11, z), (x, end, z), r * 0.72, 9)
        curved_pipe(b, pipe_material,
                    [(x, end, z), (x, -1.04, z), (x + 0.098, -1.30, z - 0.08), (x, -1.73, 0.83)],
                    r * 0.61, 8, bend_steps=2, flanges=False)
    curved_pipe(b, "rustic_blue",
                [(0.49, 1.32, 1.29), (0.78, 1.02, 1.40), (0.804, 0.11, 1.33),
                 (0.71, -0.49, 1.19), (0.38, -1.25, 1.33), (0.37, -1.62, 1.19), (0.69, -2.05, 0.91)],
                0.042, 6, bend_steps=2, flanges=False)
    for side in (-1, 1):
        x = side * 0.961
        b.cyl("black", (x, -1.44, 0.707), (x, 0.545, 0.707), 0.183, 9)
        b.cyl("rustic_steel", (x, -1.04, 0.707), (x, -0.92, 0.707), 0.229, 9)
        b.cyl("gunmetal", (x, -0.44, 0.707), (x, -0.27, 0.707), 0.213, 9)
        b.beam("iron", (side * 1.69, 1.55, 0.55), (side * 1.70, -0.345, 0.62), 0.115, 0.122)
        b.pipe("rubber", [(side * 1.18, 0.12, 0.78), (side * 1.00, -0.34, 0.97),
                (side * 0.875, -0.66, 0.966), (side * 0.706, -0.83, 0.832),
                (side * 0.693, -1.25, 0.91)], 0.047, 6)


def _gimbal(b, side):
    # Suspended armature, gimbal bearings and twin thrust sleeves.
    x = side * 1.44
    b.beam("iron", (x, -2.26, 0.32), (side * 1.46, -3.92, -0.47), 0.32, 0.34)
    b.beam("fulgora_cream", (x, -2.02, 0.73), (side * 1.25, -3.77, 0.28), 0.32, 0.22)
    b.cyl("iron", (side * 1.59, -3.84, -0.40), (side * 1.29, -3.84, -0.40), 0.253, 10)
    b.cyl("steel", (side * 1.56, -3.84, -0.40), (side * 1.62, -3.84, -0.40), 0.161, 8)
    start, end = (side * 1.53, -2.09, 0.55), (side * 1.55, -4.27, -0.24)
    b.cyl("gunmetal", start, _lerp(start, end, 0.64), 0.122, 8)
    b.cyl("steel", _lerp(start, end, 0.62), end, 0.074, 8, caps=False)
    b.cyl("black", _lerp(start, end, 0.56), _lerp(start, end, 0.64), 0.139, 8)
    b.cyl("black", (x, -0.53, 0.58), (x, -2.34, 0.58), 0.24, 10)
    for y in (-0.74, -1.13, -1.57):
        b.cyl("gunmetal", (x, y, 0.58), (x, y + 0.18, 0.58), 0.281, 10)
    b.cyl("black", (side * 0.91, -2.42, 0.61), (side * 1.84, -2.42, 0.61), 0.17, 10)
    for i in range(5):
        u = side * (1.125 + i * 0.15)
        b.cyl("gunmetal", (u, -2.42, 0.61), (u + 0.079 * side, -2.42, 0.61), 0.226, 10)
    for u in (0.964, 1.839):
        b.box("fulgora_cream", (side * u, -2.42, 0.539), (0.182, 0.576, 0.615), bevel=0.047)
        b.cyl("iron", (side * u, -2.42, 0.845), (side * u, -2.42, 0.919), 0.121, 6)
    # Swept feed line from the barrel to the side-mounted servo's elbow.
    b.cyl("iron", (side * 0.42, -1.36, 0.80), (side * 1.44, -1.36, 0.80), 0.205, 10)
    for u in (0.61, 0.80, 1.21):
        b.cyl("gunmetal", (u * side, -1.36, 0.80), ((u + 0.082) * side, -1.36, 0.80), 0.251, 10)
    curved_pipe(b, "conduit" if side > 0 else "rustic_steel",
                [(1.25 * side, -1.36, 0.80), (1.53 * side, -1.38, 0.94),
                 (1.71 * side, -1.60, 0.91), (1.72 * side, -1.91, 0.62), (1.49 * side, -2.12, 0.57)],
                0.135, 8, bend_steps=2, flanges=False)
    b.cyl("iron", (1.72 * side, -1.68, 0.846), (1.72 * side, -1.83, 0.701), 0.178, 8)


def _combustor(b):
    # A low-speed return manifold lies across the gimbal with a single
    # offset pressure vessel. The discharge drops into the bell throat.
    b.cyl("iron", (0, -1.63, 0.24), _bell(-0.53), 0.54, 16, r2=0.61)
    b.cyl("rustic_steel", _bell(-0.65), _bell(0.08), 0.90, 20)
    b.beam("iron", (0, -1.15, 0.55), (0, -3.79, 0.28), 1.76, 0.71)
    b.beam("rustic_steel", (0, -1.66, 0.84), (0, -3.67, 0.62), 1.38, 0.22)
    _uv_sphere(b, "enamel", (-0.324, -2.22, 1.015), 0.334, segs=14, rings=7, scale=(1, 1.97, 0.93))
    b.cyl("gunmetal", (-0.324, -2.39, 1.015), (-0.324, -2.32, 1.015), 0.339, 14)
    inlet = [(-0.331 - 0.641 * t, -1.84 + 1.105 * t, 1.138 + 0.232 * sin(pi * t) - 0.47 * t * t)
             for t in (i / 18 for i in range(19))]
    _bellows_hose(b, "conduit", inlet, 0.154, segs=9, amp=0.083)
    b.cyl("iron", inlet[0], inlet[2], 0.189, 10)
    for side in (-1, 1):
        _gimbal(b, side)
        b.beam("fulgora_cream", (side * 0.91, -2.36, 0.65), (side * 1.18, -3.90, 0.25), 0.39, 0.30)
        b.box("iron", (side * 0.893, -2.44, 0.755), (0.42, 0.65, 0.25), bevel=0.061)
        b.cyl("steel", (side * 0.893, -2.44, 0.85), (side * 0.893, -2.44, 0.93), 0.103, 6)
        dx = side * 0.158
        curved_pipe(b, "conduit",
                    [(0.373 + dx, -1.34, 0.91), (0.373 + dx, -1.94, 1.123),
                     (0.373 + dx, -2.40, 1.10), (0.194 + dx, -2.71, 1.041),
                     (0.032 + dx, -2.99, 0.927), (0.032 + dx, -3.26, 0.60)],
                    0.094, 8, bend_steps=2, flanges=False)
        for y, x, z in [(-2.03, 0.373, 1.121), (-2.87, 0.091, 0.979)]:
            b.cyl("gunmetal", (x + dx, y, z), (x + dx, y - 0.102, z - 0.019), 0.128, 8)
        x = side * 0.935
        b.beam("iron", (x, -2.53, 0.81), (x * 1.27, -3.67, 0.41), 0.126, 0.137)
        b.beam("gunmetal", (x, -2.55, 0.786), (x * 1.24, -3.55, 0.432), 0.082, 0.084)
        b.beam("gunmetal", (x, -2.73, 0.75), (x * 0.65, -3.32, 0.71), 0.136, 0.131)
        b.box("fulgora_cream", (side * 0.487, -3.11, 0.81), (0.19, 0.42, 0.196), bevel=0.042)
        b.cyl("iron", (side * 0.487, -3.044, 0.88), (side * 0.487, -3.044, 0.935), 0.075, 6)
    b.box("gunmetal", (0, -3.18, 0.734), (1.18, 0.20, 0.18), bevel=0.029)
    _rivet_row(b, "steel", (-0.489, -3.18, 0.829), (0.489, -3.18, 0.829), 5, 0.043)


def _bell_shell(b, flame):
    # The liner and the regenerative cooling shell have opposite windings.
    faces = 28
    profile = [(0, 0.84), (0.29, 0.953), (0.76, 1.285),
               (1.36, 1.598), (1.84, 1.814), (2, 1.88)]
    for j, ((t, r), (s, q)) in enumerate(zip(profile, profile[1:])):
        for i in range(faces):
            a, h = tau * i / faces, tau * (i + 1) / faces
            b.face("iron" if j < 4 else "rustic_steel",
                   [_bell(t, r, a), _bell(t, r, h), _bell(s, q, h), _bell(s, q, a)])
            lining = "black" if j < 3 or i % 3 == 0 else "iron"
            b.face(lining, [_bell(t, r - 0.08, h), _bell(t, r - 0.08, a),
                            _bell(s, q - 0.08, a), _bell(s, q - 0.08, h)])
    b.ring("iron", _bell(1.973), _bell(2.007), 1.903, 1.80, faces)
    for t, r in (profile[1], profile[2], profile[3]):
        b.cyl("rustic_steel", _bell(t - 0.04), _bell(t + 0.04), r + 0.023, faces, r2=r + 0.079, caps=False)
    for i in range(28):
        a = i * tau / 28
        b.beam("iron", _bell(0.265, 0.846, a), _bell(1.895, 1.731, a), 0.044, 0.069)
    b.cyl("black", _bell(0.034), _bell(0.143), 0.81, 24)
    b.ring("iron", _bell(0.121), _bell(0.172), 0.717, 0.598, 24)
    flame.cyl("lamp", _bell(0.142), _bell(0.156), 0.598, 24)
    flame.ring("lamp", _bell(0.143), _bell(0.157), 0.78, 0.741, 24)
    for i in range(10):
        a = pi / 2 + i * tau / 10
        b.pipe("conduit", [_bell(t, r + 0.05, a) for t, r in profile[:4]], 0.063, 6)
        b.beam("iron", _bell(0.18, 0.974, a), _bell(1.098, 1.719, a), 0.292, 0.22, up=(0, -1, 0))
        _nozzle_shield(b, a)


def _nozzle_shield(b, a):
    """Keep all ten petal tips in one plane perpendicular to the jet."""
    top = max(0, sin(a))
    end = 2.40
    # Widen the cold root, pinch in the trailing corners of the blued tip.
    rows = [(0.67, 1.37 + 0.29 * top, 0.209),
            (1.10, 1.69 + 0.16 * top, 0.254), (1.54, 1.89 + 0.095 * top, 0.247),
            (1.65 + (end - 1.65) * 0.56, 1.991, 0.211),
            (end - 0.159, 1.985, 0.201), (end - 0.06, 1.965, 0.182), (end, 1.937, 0.152)]
    prev = None
    for j, (t, r, w) in enumerate(rows):
        arc = [a - w, a, a + w]
        row = [_bell(t, r, h) for h in arc] + [_bell(t, r - 0.068, h) for h in reversed(arc)]
        if not j:
            b.face("iron", row[::-1])
        else:
            mat = ("fulgora_cream" if top > 0.0 else "rustic_steel", "gunmetal", "iron",
                   "cap_steel", "rustic_purple", "rustic_blue")[j - 1]
            for k in range(6):
                b.face(mat if k < 2 else "iron", [prev[k], prev[(k + 1) % 6], row[(k + 1) % 6], row[k]])
        prev = row
    b.face("rustic_blue", prev)
    # Slightly recessed stiffener straps and a keeper hinge on each shield.
    ridge = 1.69 + 0.16 * top
    b.beam("gunmetal", _bell(0.82, 1.43 + 0.25 * top, a),
           _bell(1.80, 1.966, a), 0.078, 0.114, up=(0, -1, 0))
    b.beam("fulgora_cream" if top > 0 else "rustic_steel",
           _bell(1.10, ridge - 0.022, a - 0.205), _bell(1.10, ridge - 0.022, a + 0.205),
           0.145, 0.108, up=(0, -1, 0))
    # Bolted pivot lugs at the cold end of each petal.
    for da in (-0.119, 0.119):
        rad = ridge + 0.018
        b.cyl("steel", _bell(1.10, rad - 0.027, a + da), _bell(1.10, rad + 0.067, a + da), 0.047, 6)


def _exhaust(m):
    # One shared indexed sleeve, anchored at the exit. Leave the upstream
    # end open; the downstream tip closes the view when looking up the axis.
    from forge import godot
    p = m.part("anim_glow_orbital", pivot=_bell(2))
    vertices, indices = p.groups["orbital"]
    ribs = 20
    stations = [(-0.5, 1.33), (0, 1.59), (1.2, 1.75), (4, 1.45), (7, 1.12), (10, 0.72), (EXHAUST_LENGTH, 0.035)]
    profile = [stations[0]]
    for (s, r), (t, q) in zip(stations, stations[1:]):
        n = max(1, round((t - s) * 2))
        profile.extend((s + (t - s) * i / n, r + (q - r) * i / n) for i in range(1, n + 1))
    for j, (s, r) in enumerate(profile):
        for i in range(ribs + 1):
            a = i * tau / ribs
            pos = godot(sub(_bell(2 + s, r, a), p.pivot))
            normal = godot(sub(_bell(0, 1, a), _bell(0)))
            vertices.append((pos, normal, (i / ribs, (s + 0.5) / (EXHAUST_LENGTH + 0.5))))
            if i and j:
                d = len(vertices) - 1
                b = d - ribs - 1
                indices.extend([b - 1, b, d, b - 1, d, d - 1])
    start = len(vertices) - ribs - 1
    for i in range(1, ribs - 1):
        indices.extend([start, start + i, start + i + 1])


class _Thruster(Model):
    def save(self, path):
        # The flow shader needs axial coordinates throughout the plume,
        # including half a tile inside the bell. Do not atlas these UVs.
        from forge import GLB

        class EngineGLB(GLB):
            def compact_uv(self, uv):
                if self.flow:
                    return uv[0], ((EXHAUST_LENGTH + 0.5) * uv[1] - 0.5) / EXHAUST_LENGTH
                return super().compact_uv(uv)

            def material(self, key):
                if key != "orbital":
                    return super().material(key)
                materials = self.doc["materials"]
                materials.append(dict(name=key, alphaMode="BLEND", emissiveFactor=[0.21, 0.48, 1.0],
                                      pbrMetallicRoughness=dict(baseColorFactor=[0.04, 0.08, 0.22, 0.29],
                                                                metallicFactor=0.0, roughnessFactor=1.0)))
                return len(materials) - 1

        grid = finish.GRID
        indices = {int(grid * u) + grid * int(grid * v) for p in self.parts
                   for key, (verts, _) in p.groups.items() if key != "orbital" for _, _, (u, v) in verts}
        glb = EngineGLB(tuple(sorted(indices)))
        for p in self.parts:
            glb.flow = "orbital" in p.groups
            glb.part(p, None, 0)
        glb.save(Path(path))


def build_thruster(profile="zenith"):
    """Four side couplings, two driven turbopumps and a deck-mounted, cooled bell."""
    m = _Thruster("thruster", seconds=2.13)
    _thruster_frame(m.body, profile)
    for side in (-1, 1):
        _turbopump(m, side)
    _thruster_spine(m.body)
    _combustor(m.body)
    _bell_shell(m.body, m.part("anim_glow_flame"))
    _exhaust(m)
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
            int(finish.GRID * u) + finish.GRID * int(finish.GRID * v)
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
