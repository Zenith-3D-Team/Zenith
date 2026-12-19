"""Boiler (4 directional variants) and Heat Exchanger for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Both share Factorio's 3x2 riveted grey-green horizontal thermal pressure drum and
exact fittings.py fluid ports:
- West water inlet at (-1.5, -0.5), normal (-1, 0)
- East water outlet at (+1.5, -0.5), normal (+1, 0)
- North steam outlet at (0.0, +1.0), normal (0, +1)

Boiler adds the iconic NW tapered smokestack chimney, sloping south cast-iron firebox
with 3 grate bars over glowing embers, SE header pipe, and constrained 12:24 draft damper.
Heat Exchanger removes the chimney and adds NW accumulator dome + blue/yellow sensor
cables, twin copper serpentine radiator windows, central twin-tube copper heat-pipe
connection matching nuclear.py at (0.0, -1.0), SE sight cap, and 12:24 steam valve gear.
"""
from math import cos, pi, sin, sqrt, tau

from fittings import coupling
from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    crank_slider,
    curved_pipe,
    dome,
    gear_wheel,
    verify_crank_slider,
)

DURATION = 2.4
MOD = 0.015
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.27 tile
THROW = 0.032
ROD_LEN = 0.22
ZERO = (0.0, 0.0, 0.0)


def _rot_xy(x, y, facing):
    if facing == 0:
        return x, y
    if facing == 1:
        return y, -x
    if facing == 2:
        return -x, -y
    return -y, x


def _rot_xyz(pt, facing):
    x, y = _rot_xy(pt[0], pt[1], facing)
    return (x, y, pt[2])


def _rot_vec(v, facing):
    x, y = _rot_xy(v[0], v[1], facing)
    return (x, y, v[2])


class _RotPart:
    """Delegate Part geometry calls rotated by `facing` quarter turns CW about Z."""

    def __init__(self, part, facing):
        self._p = part
        self._f = facing

    def _pts(self, pts):
        return [_rot_xyz(q, self._f) for q in pts]

    def face(self, mat, points, uv=None, normals=None, concave=False):
        nrms = [_rot_vec(n, self._f) for n in normals] if normals else None
        self._p.face(mat, self._pts(points), uv=uv, normals=nrms, concave=concave)

    def prism(self, mat, points, offset):
        self._p.prism(mat, self._pts(points), _rot_vec(offset, self._f))

    def box(self, mat, center, size, bevel=0, rot=(0, 0, 0)):
        if self._f % 2:
            rx, ry = rot[1], (-rot[0] if self._f == 1 else rot[0])
            self._p.box(mat, _rot_xyz(center, self._f), (size[1], size[0], size[2]),
                        bevel=bevel, rot=(rx, ry, rot[2]))
        else:
            s_mul = 1 if self._f == 0 else -1
            self._p.box(mat, _rot_xyz(center, self._f), size, bevel=bevel,
                        rot=(rot[0] * s_mul, rot[1] * s_mul, rot[2]))

    def beam(self, mat, a, b, width, depth=None, up=Z):
        self._p.beam(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f),
                     width, depth, up=_rot_vec(up, self._f))

    def cyl(self, mat, a, b, r, n=10, r2=None, caps=True):
        self._p.cyl(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), r, n, r2=r2, caps=caps)

    def ring(self, mat, a, b, outer, inner, n=12):
        self._p.ring(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), outer, inner, n)

    def pipe(self, mat, points, r, n=8):
        self._p.pipe(mat, self._pts(points), r, n)


def _shared_drum_and_ports(p_raw, rp, facing, profile):
    """Build Factorio's 3x2 horizontal grey-green thermal drum and 3 Zenith couplings."""
    # Exact fluid couplings matching Factorio W/E water (-1.5,-0.5)/(+1.5,-0.5) & N steam (0,+1.0).
    for (fx, fy), (nx, ny), is_ns in (
        ((-1.5, -0.5), (-1, 0), False),
        ((1.5, -0.5), (1, 0), False),
        ((0.0, 1.0), (0, 1), True),
    ):
        face = _rot_xy(fx, fy, facing)
        nx_r, ny_r = _rot_xy(nx, ny, facing)
        horiz = (facing % 2 == 1) if is_ns else (facing % 2 == 0)
        coupling(p_raw, face, (nx_r, ny_r), profile, horizontal=horiz)

    # Heavy dark cast-iron plinth rails & cradle saddles along bottom of 3x2 footprint.
    rp.box("iron", (0.0, -0.04, 0.11), (2.56, 1.62, 0.22))
    for sx in (-0.88, 0.88):
        rp.box("charcoal", (sx, -0.20, 0.24), (0.34, 1.24, 0.26))
        rp.box("iron", (sx, -0.82, 0.16), (0.30, 0.26, 0.28))

    # Main horizontal pressure barrel along X: centered slightly south of N port (y=-0.10, z=0.88).
    bx0, bx1, by, bz, br = -0.98, 0.98, -0.10, 0.88, 0.68
    rp.cyl("tarnish", (bx0, by, bz), (bx1, by, bz), br, 18, caps=False)
    # Domed cast-iron/grey end bells tapering cleanly into W/E water inlet elbows.
    for sx in (-1, 1):
        x_in = sx * 0.98
        x_mid = sx * 1.18
        x_end = sx * 1.28
        rp.cyl("grey", (x_in, by, bz), (x_mid, by, bz), br * 0.98, 16, r2=br * 0.72, caps=False)
        rp.cyl("iron", (x_mid, by, bz), (x_end, by, bz), br * 0.72, 14, r2=br * 0.48)
        # Flared elbow from end bell down & forward into the (sx*1.5, -0.5, 0.50) coupling socket.
        curved_pipe(rp, "tarnish", [
            (sx * 1.06, by - 0.12, bz - 0.24),
            (sx * 1.20, -0.44, 0.54),
            (sx * 1.30, -0.50, 0.50),
        ], 0.31, n=12, bend_r=0.14, flanges=False)

    # Riveted circumferential drum bands + heavy longitudinal weld ribs.
    for rx in (-0.86, -0.46, 0.46, 0.86):
        rp.ring("iron", (rx - 0.03, by, bz), (rx + 0.03, by, bz), br + 0.035, br - 0.01, 18)
        for k in range(10):
            a = k * tau / 10
            rp.box("rustic_steel", (rx, by + (br + 0.035) * cos(a), bz + (br + 0.035) * sin(a)),
                   (0.03, 0.03, 0.03))

    # North raised steam outlet dome & curved goose-neck elbow cleanly inside y<=0.96 into (0,+1.0,0.50).
    rp.cyl("tarnish", (0.0, 0.14, 1.32), (0.0, 0.14, 1.72), 0.40, 14)
    dome(rp, "rustic_steel", (0.0, 0.14, 1.72), 0.40, 0.18, segs=14, rings=3)
    rp.ring("iron", (0.0, 0.14, 1.66), (0.0, 0.14, 1.74), 0.44, 0.34, 14)
    curved_pipe(rp, "iron", [
        (0.0, 0.24, 1.50),
        (0.0, 0.62, 1.48),
        (0.0, 0.64, 0.54),
        (0.0, 0.80, 0.50),
    ], 0.28, n=12, bend_r=0.18, flanges=False)

    # Right-side vertical pressure collector + NE steel pressure riser.
    rp.cyl("tarnish", (0.80, -0.52, 0.24), (0.80, -0.52, 1.36), 0.19, 12)
    rp.ring("iron", (0.80, -0.52, 0.92), (0.80, -0.52, 1.00), 0.22, 0.16, 10)
    dome(rp, "iron", (0.80, -0.52, 1.36), 0.19, 0.11, segs=10, rings=2)
    curved_pipe(rp, "rustic_steel", [(0.80, -0.52, 1.42), (0.80, 0.10, 1.42), (0.40, 0.36, 1.24)],
                0.08, n=8, bend_r=0.12, flange_mat="iron")


def build_boiler(facing=0, profile="zenith"):
    suffix = ("", "-east", "-south", "-west")[facing]
    m = Model("boiler" + suffix, seconds=DURATION)
    rp = _RotPart(m.body, facing)
    _shared_drum_and_ports(m.body, rp, facing, profile)

    # Iconic NW smokestack chimney + lower exhaust manifold (compact to keep overhang <= 0.15).
    cx, cy = -1.04, 0.56
    rp.cyl("charcoal", (cx, cy, 0.24), (cx, cy, 1.06), 0.28, 12)
    rp.cyl("iron", (cx, cy, 1.04), (cx, cy, 1.18), 0.31, 12)
    rp.cyl("tarnish", (cx, cy, 1.18), (cx, cy, 2.24), 0.24, 14, r2=0.14, caps=False)
    rp.ring("iron", (cx, cy, 2.20), (cx, cy, 2.30), 0.17, 0.105, 12)
    rp.cyl("black", (cx, cy, 1.98), (cx, cy, 2.22), 0.105, 10)
    # Curved flue duct joining boiler back into NW chimney base.
    curved_pipe(rp, "charcoal", [(-0.56, 0.24, 0.92), (-0.86, 0.44, 0.92), (cx, cy, 0.86)],
                0.19, n=10, bend_r=0.14, flanges=False)
    # NW auxiliary bypass cylinder next to stack + twin copper/steel feed lines.
    rp.cyl("tarnish", (-1.16, 0.10, 0.54), (-1.16, 0.10, 1.14), 0.16, 10)
    dome(rp, "iron", (-1.16, 0.10, 1.14), 0.16, 0.09, segs=10, rings=2)
    curved_pipe(rp, "rustic_copper", [(-0.76, -0.74, 0.52), (0.36, -0.74, 0.52), (0.64, -0.58, 0.72)],
                0.048, n=8, bend_r=0.10, flange_mat="iron")
    curved_pipe(rp, "rustic_steel", [(-0.82, -0.74, 0.82), (-0.82, 0.34, 1.38), (-0.36, 0.42, 1.38)],
                0.045, n=8, bend_r=0.10, flange_mat="iron")

    # Central south cast-iron firebox apron raised onto barrel shoulder with recessed ember grate & 3 grate bars.
    rp.box("iron", (0.0, -0.66, 1.08), (0.70, 0.24, 0.56), rot=(0.34, 0.0, 0.0))
    rp.box("black", (0.0, -0.74, 1.08), (0.48, 0.14, 0.38), rot=(0.34, 0.0, 0.0))
    rp.box("hot", (0.0, -0.71, 1.08), (0.40, 0.06, 0.32), rot=(0.34, 0.0, 0.0))
    for gx in (-0.13, 0.0, 0.13):
        rp.box("charcoal", (gx, -0.80, 1.08), (0.048, 0.06, 0.36), rot=(0.34, 0.0, 0.0))
    # Lower ash tray pocket & subtle ember pilot indicator.
    rp.box("charcoal", (0.14, -0.74, 0.44), (0.44, 0.20, 0.26))
    rp.box("hot", (0.20, -0.85, 0.46), (0.10, 0.02, 0.07))

    # Visible front-south 12:24 draft-damper gear drive + oscillating ash-draft rocker arm.
    pin_c = (-0.54, -0.74, 0.56)
    whl_c = (-0.54 + CENTRES, -0.74, 0.56)
    pin = m.part("BoilerPinion", pivot=_rot_xyz(pin_c, facing), axis=_rot_vec((0, -1, 0), facing),
                 motion=lambda t: (ZERO, pi / N_PINION - 2 * tau * t))
    rp_pin = _RotPart(pin, facing)
    gear_wheel(rp_pin, pin_c, (0, -1, 0), N_PINION, MOD, 0.055, 0.05, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")

    whl = m.part("BoilerGear", pivot=_rot_xyz(whl_c, facing), axis=_rot_vec((0, -1, 0), facing),
                 motion=lambda t: (ZERO, tau * t))
    rp_whl = _RotPart(whl, facing)
    gear_wheel(rp_whl, whl_c, (0, -1, 0), N_WHEEL, MOD, 0.055, 0.14, spokes=4,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")

    def damper_motion(t):
        _, _, slide = crank_slider(t, 1, THROW, ROD_LEN)
        return _rot_vec((slide * 1.4, 0.0, 0.0), facing), 0.0

    damper = m.part("BoilerDamper", pivot=_rot_xyz((-0.14, -0.84, 0.48), facing),
                    axis=_rot_vec((0, -1, 0), facing), motion=damper_motion)
    rp_dmp = _RotPart(damper, facing)
    rp_dmp.box("rustic_steel", (-0.14, -0.84, 0.48), (0.14, 0.06, 0.14))
    rp_dmp.cyl("iron", (-0.30, -0.84, 0.48), (-0.06, -0.84, 0.48), 0.025, 6)
    return m


def build_heat_exchanger(profile="zenith"):
    m = Model("heat-exchanger", seconds=DURATION)
    p = m.body
    _shared_drum_and_ports(p, p, 0, profile)

    # NW bulbous pressure accumulator dome & sensor manifolds (replacing boiler chimney).
    p.cyl("tarnish", (-1.04, 0.44, 0.24), (-1.04, 0.44, 1.24), 0.28, 14)
    dome(p, "tarnish", (-1.04, 0.44, 1.24), 0.28, 0.24, segs=14, rings=3)
    p.cyl("iron", (-1.04, 0.44, 1.46), (-1.04, 0.44, 1.54), 0.12, 10)
    curved_pipe(p, "tarnish", [(-0.98, -0.02, 0.88), (-1.04, 0.44, 0.88)], 0.20, n=10, bend_r=0.10, flanges=False)
    # Blue and yellow braided control cables draping cleanly over the NW & top casing.
    curved_pipe(p, "fulgora_blue", [(-1.02, 0.44, 1.48), (-0.64, 0.56, 1.62), (-0.32, 0.28, 1.42)],
                0.032, n=6, bend_r=0.10, flanges=False)
    curved_pipe(p, "rustic_yellow", [(0.16, 0.20, 1.56), (0.48, 0.20, 1.66), (0.72, -0.08, 1.42)],
                0.030, n=6, bend_r=0.08, flanges=False)
    curved_pipe(p, "fulgora_blue", [(-0.52, -0.66, 0.48), (0.36, -0.66, 0.44), (0.64, -0.58, 0.54)],
                0.028, n=6, bend_r=0.08, flanges=False)
    curved_pipe(p, "rustic_yellow", [(-0.52, -0.66, 0.56), (0.36, -0.66, 0.52), (0.64, -0.58, 0.62)],
                0.028, n=6, bend_r=0.08, flanges=False)

    # Raised & enlarged twin serpentine copper radiator windows left & right of center on South barrel shoulder.
    for sx in (-1, 1):
        wx = sx * 0.56
        p.box("iron", (wx, -0.58, 1.18), (0.54, 0.24, 0.62), rot=(0.42, 0.0, 0.0))
        p.box("black", (wx, -0.64, 1.18), (0.44, 0.14, 0.50), rot=(0.42, 0.0, 0.0))
        p.box("hot", (wx, -0.62, 1.18), (0.36, 0.06, 0.42), rot=(0.42, 0.0, 0.0))
        # Serpentine copper coil hairpin tubes visible inside each glowing radiator window.
        for dx in (-0.12, 0.0, 0.12):
            p.cyl("rustic_copper", (wx + dx, -0.66, 0.98), (wx + dx, -0.82, 1.36), 0.038, 8)
        p.cyl("rustic_copper", (wx - 0.12, -0.82, 1.36), (wx, -0.82, 1.36), 0.038, 8)
        p.cyl("rustic_copper", (wx, -0.66, 0.98), (wx + 0.12, -0.66, 0.98), 0.038, 8)

    # Iconic central twin-tube copper heat-pipe manifold dropping from mid shoulder to (0.0, -1.0) at HP_Z=0.075.
    p.box("rustic_steel", (0.0, -0.72, 1.04), (0.42, 0.18, 0.34), rot=(0.24, 0.0, 0.0))
    for sx in (-0.09, 0.09):
        curved_pipe(p, "rustic_copper", [
            (sx, -0.74, 1.08),
            (sx, -0.84, 0.72),
            (sx, -0.86, 0.18),
            (sx, -0.90, 0.08),
            (sx, -1.00, 0.08),
        ], 0.074, n=10, bend_r=0.10, flanges=False)
    # Dark cast-iron ground heat-pipe clamp collar matching tools/models/nuclear.py.
    p.box("iron", (0.0, -0.88, 0.10), (0.40, 0.12, 0.18))
    # Copper glow status bar on front clamp block.
    p.box("hot", (0.0, -0.95, 0.12), (0.24, 0.02, 0.08))

    # SE dark inspection port housing & SW micro-gauge block.
    p.cyl("iron", (0.80, -0.72, 0.38), (0.80, -0.86, 0.38), 0.19, 12)
    p.cyl("charcoal", (0.80, -0.84, 0.38), (0.80, -0.89, 0.38), 0.14, 12)
    p.box("rustic_steel", (-0.64, -0.72, 0.42), (0.28, 0.18, 0.30))

    # Constrained rear-top 12:24 pressure relief valve gears & oscillating rocker arm.
    pin_c = (-0.58, 0.56, 1.18)
    whl_c = (-0.58 + CENTRES, 0.56, 1.18)
    pin = m.part("HeatexPinion", pivot=pin_c, axis=(0, 1, 0),
                 motion=lambda t: (ZERO, pi / N_PINION - 2 * tau * t))
    gear_wheel(pin, pin_c, (0, 1, 0), N_PINION, MOD, 0.055, 0.05, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    whl = m.part("HeatexGear", pivot=whl_c, axis=(0, 1, 0), motion=lambda t: (ZERO, tau * t))
    gear_wheel(whl, whl_c, (0, 1, 0), N_WHEEL, MOD, 0.055, 0.14, spokes=4,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")

    def rocker_motion(t):
        return ZERO, 0.16 * sin(tau * t)

    rocker = m.part("HeatexRocker", pivot=(-0.38, 0.44, 1.44), axis=(0, 1, 0), motion=rocker_motion)
    rocker.beam("rustic_brass", (-0.38, 0.44, 1.44), (-0.16, 0.44, 1.56), 0.055, 0.055)
    rocker.cyl("rustic_copper", (-0.16, 0.44, 1.56), (-0.16, 0.24, 1.56), 0.045, 8)
    return m


def _validate_shared():
    gear_info = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
                                phase1=pi / N_PINION)
    slide_info = verify_crank_slider(1, THROW, ROD_LEN)
    return {"gear_mesh": gear_info, "crank_slider": slide_info}


def validate_boiler():
    return _validate_shared()


def validate_heat_exchanger():
    return _validate_shared()


def validate():
    return _validate_shared()
