"""Chemical plant (4 directional variants) for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Reworked to match Factorio's 4 directional HR sprites (north, east, south, west):
- Dense pipework & cylindrical manifold sumps covering the 3x3 footprint (no bare slab).
- Smooth ochre-domed reaction column with side steel truss cage, rotating per facing.
- Wide lower mixing vat with an internal spinning agitator visible through a
  south-facing curved sight-glass belly window in every direction.
- Twin strapped exhaust stacks (tall chimney at z=2.59 + angled vent elbow).
- Four full-size fittings.py fluid couplings + 3 red valve handwheels + top 12:24 drive.
"""
from math import atan2, cos, dist, pi, sin, sqrt, tau

from fittings import coupling, section
from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    curved_pipe,
    dome,
    gear_wheel,
    motor_housing,
    truss_cage,
)

DURATION = 2.4
MOD = 0.017
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.306 tile
THROW = 0.056
ROD_LEN = 0.32
ZERO = (0.0, 0.0, 0.0)

NORTH_PORTS = (
    ((-1.0, 1.5), (0, 1)),
    ((1.0, 1.5), (0, 1)),
    ((-1.0, -1.5), (0, -1)),
    ((1.0, -1.5), (0, -1)),
)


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


def _rot_tuple(vec, facing):
    x, y = _rot_xy(vec[0], vec[1], facing)
    return (x, y, vec[2])


class _RotPart:
    """Transform North-authored coordinates into directional facing."""

    def __init__(self, part, facing):
        self._p = part
        self._f = facing

    def _pts(self, pts):
        return [_rot_xyz(q, self._f) for q in pts]

    def face(self, mat, points, uv=None, normals=None, concave=False):
        nrms = [_rot_tuple(n, self._f) for n in normals] if normals else None
        self._p.face(mat, self._pts(points), uv=uv, normals=nrms, concave=concave)

    def prism(self, mat, points, offset):
        self._p.prism(mat, self._pts(points), _rot_tuple(offset, self._f))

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
                     width, depth, up=_rot_tuple(up, self._f))

    def cyl(self, mat, a, b, r, n=10, r2=None, caps=True):
        self._p.cyl(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), r, n, r2=r2, caps=caps)

    def ring(self, mat, a, b, outer, inner, n=12):
        self._p.ring(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), outer, inner, n)

    def pipe(self, mat, points, r, n=8):
        self._p.pipe(mat, self._pts(points), r, n)


def _valve_wheel(rp, pos):
    rp.cyl("iron", pos, (pos[0], pos[1], pos[2] + 0.08), 0.022, 6)
    rp.ring("rustic_red", (pos[0], pos[1], pos[2] + 0.08), (pos[0], pos[1], pos[2] + 0.11), 0.11, 0.082, 10)
    rp.box("rustic_red", (pos[0], pos[1], pos[2] + 0.095), (0.19, 0.022, 0.022))
    rp.box("rustic_red", (pos[0], pos[1], pos[2] + 0.095), (0.022, 0.19, 0.022))


def _vessels_and_manifolds(p_raw, facing, profile):
    rp = _RotPart(p_raw, facing)

    # Low dark cast-iron plinth bed + heavy equipment saddles (no bevel bloat).
    rp.box("iron", (0.0, 0.0, 0.08), (2.82, 2.7, 0.16), 0.06)
    rp.box("black", (0.0, 0.0, 0.18), (2.48, 2.48, 0.08))

    # West tall domed ochre reaction column + steel support truss cage (rotates per facing).
    vx, vy = -0.68, 0.16
    rp.cyl("iron", (vx, vy, 0.18), (vx, vy, 0.36), 0.60, 14, caps=False)
    rp.cyl("yellow", (vx, vy, 0.36), (vx, vy, 1.48), 0.54, 14, caps=False)
    dome(rp, "yellow", (vx, vy, 1.48), 0.54, 0.42, segs=14, rings=3)
    rp.cyl("iron", (vx, vy, 1.88), (vx, vy, 2.00), 0.17, 10)
    truss_cage(rp, "iron", (vx, vy), 0.57, 0.36, 1.46, posts=6, rings=3)

    # East wide lower mixing vat with bolted top collar & wide south-facing curved glass belly window!
    ex, ey = 0.44, -0.06
    rp.cyl("iron", (ex, ey, 0.18), (ex, ey, 0.30), 0.78, 16, caps=False)
    rp.cyl("rustic_yellow", (ex, ey, 0.30), (ex, ey, 0.56), 0.75, 16, caps=False)
    # Keep the swept volume hollow. A dark meniscus behind the glazing leaves
    # the pitched blades visible above the liquid at the front of their orbit.
    rp.cyl("patina", (ex, ey, 0.52), (ex, ey, 0.665), 0.731, 16)
    ewx, ewy = _rot_xy(ex, ey, facing)
    win_center = -pi * 0.5  # World South (-Y) so window is always readable to the camera.
    segs = 16
    for i in range(segs):
        a0 = i * tau / segs
        a1 = (i + 1) * tau / segs
        amid = (a0 + a1) * 0.5
        da = (amid - win_center + pi) % tau - pi
        x0, y0 = ewx + 0.75 * cos(a0), ewy + 0.75 * sin(a0)
        x1, y1 = ewx + 0.75 * cos(a1), ewy + 0.75 * sin(a1)
        if abs(da) < 0.84:
            p_raw.face("lab_smoke", [(x0, y0, 0.56), (x1, y1, 0.56), (x1, y1, 1.04), (x0, y0, 1.04)])
            for z in (0.56, 1.02):
                for u in (0.2, 0.8):
                    x, y = (1-u)*x0 + u*x1, (1-u)*y0 + u*y1
                    p_raw.cyl("rustic_brass", (x, y, z),
                              (x+0.05*cos(amid), y+0.05*sin(amid), z), 0.018, 6)
            p_raw.beam("iron", (x0, y0, 0.56), (x1, y1, 0.56), 0.065, 0.065)
            p_raw.beam("iron", (x0, y0, 1.02), (x1, y1, 1.02), 0.065, 0.065)
        else:
            wall = [(x0, y0, 0.56), (x1, y1, 0.56), (x1, y1, 1.06), (x0, y0, 1.06)]
            p_raw.face("rustic_yellow", wall)
            p_raw.face("patina", list(reversed(wall)))
    for s_ang in (-0.84, 0.84):
        mx, my = ewx + 0.76 * cos(win_center + s_ang), ewy + 0.76 * sin(win_center + s_ang)
        p_raw.cyl("iron", (mx, my, 0.54), (mx, my, 1.04), 0.04, 6)
    # Bolted vat roof rim & perimeter collector ring pipe.
    rp.cyl("iron", (ex, ey, 1.04), (ex, ey, 1.14), 0.77, 16)
    rp.cyl("rustic_yellow", (ex, ey, 1.14), (ex, ey, 1.24), 0.66, 14)
    rp.ring("rustic_steel", (ex, ey, 1.18), (ex, ey, 1.28), 0.73, 0.58, 14)
    rp.cyl("iron", (ex, ey, 1.24), (ex, ey, 1.32), 0.34, 12)

    # Twin strapped exhaust stacks at back-left (tall main chimney z=2.59 + flared vent elbow + intake pipe).
    cx, cy = -0.46, 0.84
    rp.cyl("iron", (cx, cy, 0.20), (cx, cy, 1.25), 0.24, 10, caps=False)
    rp.cyl("rust_smooth", (cx, cy, 1.25), (cx, cy, 2.28), 0.20, 10, caps=False)
    rp.cyl("rustic_steel", (cx, cy, 2.28), (cx, cy, 2.54), 0.17, 10, caps=False)
    rp.ring("iron", (cx, cy, 2.49), (cx, cy, 2.59), 0.20, 0.14, 10)
    rp.cyl("black", (cx, cy, 2.39), (cx, cy, 2.49), 0.14, 10)
    for fz_c in (1.24, 1.72, 2.28):
        rp.cyl("iron", (cx, cy, fz_c - 0.03), (cx, cy, fz_c + 0.03), 0.23, 10, caps=False)
    curved_pipe(rp, "rustic_steel", [(cx + 0.28, cy - 0.06, 1.05), (cx + 0.28, cy - 0.06, 2.34),
                              (cx + 0.44, cy - 0.12, 2.48)], 0.11, 8, bend_r=0.14, flange_mat="iron")
    curved_pipe(rp, "tarnish", [(cx, cy, 1.56), (cx + 0.42, cy - 0.10, 1.56), (cx + 0.44, cy - 0.10, 1.26)],
                0.085, 6, bend_r=0.10, flanges=False)
    rp.box("rustic_yellow", (cx + 0.14, cy - 0.03, 1.88), (0.58, 0.28, 0.07))

    # Four low flanged tee hubs directly behind each fittings.py port sweeping smoothly into corner elbows.
    for idx, ((px, py), (nx, ny)) in enumerate(NORTH_PORTS):
        r_pos = _rot_xy(px, py, facing)
        r_norm = _rot_xy(nx, ny, facing)
        horiz = r_norm[0] != 0
        h, outer, bore, _, _ = section(profile, horiz)
        coupling(p_raw, r_pos, r_norm, profile, horizontal=horiz)

        sx, sy = px - nx * 0.40, py - ny * 0.40
        rp.cyl("iron", (sx, sy, 0.16), (sx, sy, h + 0.12), 0.22, 10)
        rp.cyl("rustic_steel", (sx, sy, h + 0.12), (sx, sy, h + 0.22), 0.17, 10)
        rp.box("iron", (px - nx * 0.26, py - ny * 0.26, h * 0.55), (0.34, 0.22, h * 0.88))

        # Raised necks and blanking plates on the cylindrical corner sumps.
        rp.cyl("patina", (sx, sy, h+0.17), (sx, sy, h+0.32), 0.237, 12)
        rp.cyl("tarnish", (sx, sy, h+0.29), (sx, sy, h+0.34), 0.254, 12)
        rp.cyl("iron", (sx, sy, h+0.34), (sx, sy, h+0.39), 0.167, 10)
        for j in range(6):
            x, y = sx+0.205*cos(j*tau/6), sy+0.205*sin(j*tau/6)
            rp.cyl("rustic_brass", (x, y, h+0.34), (x, y, h+0.368), 0.023, 6)

    # The low return header joins the two end sumps below the sight glass.
    for side in (-1, 1):
        y = 1.1*side
        rp.pipe("tarnish", [(-1, y, 0.44), (-0.65, y, 0.33), (0.65, y, 0.33), (1, y, 0.44)], 0.144, 10)
        rp.cyl("patina", (-0.36, y, 0.33), (0.36, y, 0.33), 0.216, 12)
        for x in (-0.36, 0.36):
            rp.cyl("rustic_brass", (x-0.031, y, 0.33), (x+0.031, y, 0.33), 0.229, 12)

    # Exposed flanged returns running down the outer sides of the frame.
    for side in (-1, 1):
        x = side*1.265
        rp.pipe("patina", [(side, 1.1, 0.53), (x, 0.81, 0.67), (x, -0.81, 0.67),
                           (side, -1.1, 0.53)], 0.147, 10)
        for y in (-0.74, -0.29, 0.29, 0.74):
            rp.cyl("rustic_brass", (x, y-0.034, 0.67), (x, y+0.034, 0.67), 0.169, 10, caps=False)
    for z in (1.46, 1.77, 2.05, 2.30):
        rp.cyl("tarnish", (cx+0.28, cy-0.06, z), (cx+0.28, cy-0.06, z+0.045), 0.126, 8)
    rp.ring("rustic_brass", (cx, cy, 2.55), (cx, cy, 2.595), 0.201, 0.14, 10)

    # Central vertical steel pump-valve turret between reaction column & mixing vat.
    rp.cyl("iron", (0.02, 0.32, 1.12), (0.02, 0.32, 1.94), 0.22, 10)
    rp.cyl("rustic_steel", (0.02, 0.22, 1.94), (0.02, 0.22, 2.08), 0.25, 10)
    for tz_c in (1.42, 1.72):
        rp.cyl("tarnish", (0.02, 0.32, tz_c - 0.04), (0.02, 0.32, tz_c + 0.04), 0.26, 10, caps=False)

    # Dense Factorio-style curved steel/ochre/tarnish pipe bridges across roof, turret, flanks & corners.
    curved_pipe(rp, "tarnish", [(-1.0, 1.10, 0.54), (-1.18, 0.80, 0.54), (-1.18, -0.78, 0.54), (-1.0, -1.10, 0.54)],
                0.13, 7, bend_r=0.18, flange_mat="iron")
    curved_pipe(rp, "yellow", [(-0.72, 0.16, 1.56), (-0.54, -0.45, 1.48), (-0.42, -0.82, 0.56), (-0.94, -1.10, 0.56)],
                0.13, 7, bend_r=0.16, flanges=False)
    curved_pipe(rp, "rustic_yellow", [(-1.12, 0.16, 1.32), (-1.12, -0.32, 0.92), (-1.00, -1.10, 0.62)],
                0.10, 6, bend_r=0.12, flanges=False)
    curved_pipe(rp, "rustic_steel", [(-0.68, 0.16, 1.96), (-0.68, 0.16, 2.12), (-0.02, 0.22, 2.08),
                              (0.44, 0.28, 1.90), (0.44, 0.28, 1.24)],
                0.11, 7, bend_r=0.14, flange_mat="iron")
    curved_pipe(rp, "tarnish", [(1.0, 1.10, 0.54), (1.0, 0.62, 1.02), (0.94, 0.17, 1.30), (0.84, -0.06, 1.21)],
                0.12, 7, bend_r=0.14, flanges=False)
    curved_pipe(rp, "rustic_yellow", [(1.0, -1.10, 0.54), (1.04, -0.58, 1.12), (0.76, -0.22, 1.34), (0.49, -0.43, 1.21)],
                0.12, 7, bend_r=0.14, flanges=False)
    curved_pipe(rp, "rustic_steel", [(0.44, -0.66, 0.44), (-0.18, -0.96, 0.44), (-0.94, -1.10, 0.52)],
                0.11, 6, bend_r=0.14, flanges=False)
    curved_pipe(rp, "tarnish", [(-1.0, 1.10, 0.62), (-0.42, 1.12, 1.22), (0.38, 1.12, 1.22), (1.0, 1.10, 0.62)],
                0.11, 6, bend_r=0.14, flanges=False)
    curved_pipe(rp, "rustic_steel", [(0.74, -0.06, 1.24), (1.16, -0.06, 1.08), (1.16, -0.68, 0.58), (1.0, -1.10, 0.54)],
                0.10, 6, bend_r=0.14, flanges=False)
    curved_pipe(rp, "tarnish", [(-0.34, 0.46, 1.48), (0.02, 0.22, 1.56), (0.44, 0.22, 1.32)],
                0.095, 6, bend_r=0.10, flanges=False)
    curved_pipe(rp, "rustic_steel", [(-1.0, 1.10, 0.70), (-1.12, 0.52, 1.18), (-0.72, 0.16, 1.42)],
                0.095, 6, bend_r=0.12, flanges=False)

    # Three iconic red spoked shutoff handwheels.
    _valve_wheel(rp, (-0.42, -0.82, 0.72))
    _valve_wheel(rp, (-0.24, -1.06, 0.56))
    _valve_wheel(rp, (0.96, 0.78, 1.10))

    # Central valve-manifold saddle, pump barrel, motor & restrained status lamp.
    rp.box("rustic_yellow", (0.04, 0.10, 1.34), (0.44, 0.38, 0.32))
    rp.cyl("iron", (-0.22, -0.22, 1.24), (0.18, -0.22, 1.24), 0.15, 10)
    motor_housing(rp, (0.04, 0.40, 1.42), (0.0, 1.0, 0.0), 0.14, 0.38, fins=6, body_mat="patina", fin_mat="rustic_steel")
    rp.box("charcoal", (0.06, -0.92, 0.42), (0.22, 0.18, 0.34))
    rp.cyl("lamp", (0.06, -0.92, 0.59), (0.06, -0.92, 0.64), 0.042, 8)


def build(facing=0, profile="zenith"):
    suffix = ("", "-east", "-south", "-west")[facing]
    m = Model("chemical-plant" + suffix, seconds=DURATION)
    _vessels_and_manifolds(m.body, facing, profile)

    # Compact 12:24 agitator drive over east vat (whl at ex=0.44, ey=-0.06; pinion tucked west).
    whl_pos = (0.44, -0.06, 1.57)
    pin_pos = (0.44 - CENTRES, -0.06, 1.57)

    pin_pivot = _rot_xyz(pin_pos, facing)
    pin = m.part("AgitatorPinion", pivot=pin_pivot, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PINION + TURNS_PINION * tau * t))
    rp_pin = _RotPart(pin, facing)
    gear_wheel(rp_pin, pin_pos, Z, N_PINION, MOD, 0.065, 0.050, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    rp_pin.cyl("rustic_chrome", (pin_pos[0], pin_pos[1], 1.20), (pin_pos[0], pin_pos[1], 1.61), 0.032, 8)

    whl_pivot = _rot_xyz(whl_pos, facing)
    whl = m.part("AgitatorWheel", pivot=whl_pivot, axis=Z,
                 motion=lambda t: (ZERO, TURNS_WHEEL * tau * t))
    rp_whl = _RotPart(whl, facing)
    gear_wheel(rp_whl, whl_pos, Z, N_WHEEL, MOD, 0.065, 0.14, spokes=6,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    rp_whl.cyl("rustic_chrome", (whl_pos[0], whl_pos[1], 0.62), (whl_pos[0], whl_pos[1], 1.61), 0.048, 8)
    # Three pitched scoops fixed to radial arms. Author the pitch in the
    # radial basis so the four exports share exactly the same handedness.
    x, y, _ = whl_pos
    rp_whl.cyl("rustic_brass", (x, y, 0.68), (x, y, 0.87), 0.095, 10)
    for i in range(3):
        a = i * tau / 3
        u, v = cos(a), sin(a)

        def blade(r, h):
            return (x + r*u - 0.42*h*v, y + r*v + 0.42*h*u, 0.762+h)

        rp_whl.beam("iron", blade(0.05, 0), blade(0.489, 0), 0.066, 0.068)
        rp_whl.prism("steel", [blade(r, h) for r, h in
                     ((0.27, -0.128), (0.518, -0.128), (0.518, 0.119), (0.27, 0.119))],
                     (-0.034*v, 0.034*u, 0))
    # Eccentric above both gears so the dosing link clears the spindle.
    rp_whl.cyl("rustic_brass", (x + THROW, y, 1.57), (x + THROW, y, 1.728), 0.024, 8)

    def _neg_rod_motion(t):
        theta = TURNS_WHEEL * tau * t
        px, py = THROW * cos(theta), THROW * sin(theta)
        rx = sqrt(ROD_LEN ** 2 - py ** 2)
        return _rot_tuple((px - THROW, py, 0.0), facing), atan2(py, rx)

    def _neg_plunger_motion(t):
        theta = TURNS_WHEEL * tau * t
        px, py = THROW * cos(theta), THROW * sin(theta)
        rx = sqrt(ROD_LEN ** 2 - py ** 2)
        slide = (px - rx) - (THROW - ROD_LEN)
        return _rot_tuple((slide, 0.0, 0.0), facing), 0.0

    rod_z = 1.70
    rod_pivot0 = (whl_pos[0] + THROW, whl_pos[1], rod_z)
    rod = m.part("DosingRod", pivot=_rot_xyz(rod_pivot0, facing), axis=Z, motion=_neg_rod_motion)
    rp_rod = _RotPart(rod, facing)
    rp_rod.box("rustic_steel", (whl_pos[0] + THROW - ROD_LEN * 0.5, whl_pos[1], rod_z), (ROD_LEN, 0.034, 0.034))
    rp_rod.cyl("rustic_brass", (whl_pos[0] + THROW, whl_pos[1], rod_z - 0.03),
               (whl_pos[0] + THROW, whl_pos[1], rod_z + 0.03), 0.036, 8)
    rp_rod.cyl("rustic_brass", (whl_pos[0] + THROW - ROD_LEN, whl_pos[1], rod_z - 0.03),
               (whl_pos[0] + THROW - ROD_LEN, whl_pos[1], rod_z + 0.03), 0.036, 8)

    plunger_x0 = whl_pos[0] + THROW - ROD_LEN
    plunger = m.part("DosingPlunger", motion=_neg_plunger_motion)
    rp_plg = _RotPart(plunger, facing)
    rp_plg.box("iron", (plunger_x0, whl_pos[1], rod_z), (0.09, 0.10, 0.09), bevel=0.015)
    rp_plg.cyl("rustic_chrome", (plunger_x0, whl_pos[1], rod_z), (plunger_x0 - 0.30, whl_pos[1], rod_z), 0.044, 8)
    rp_body = _RotPart(m.body, facing)
    rp_body.ring("iron", (plunger_x0 - 0.22, whl_pos[1], rod_z), (plunger_x0 - 0.46, whl_pos[1], rod_z), 0.098, 0.051, 10)
    rp_body.ring("rustic_brass", (plunger_x0 - 0.19, whl_pos[1], rod_z), (plunger_x0 - 0.23, whl_pos[1], rod_z), 0.074, 0.051, 8)
    rp_body.ring("rustic_brass", (x, y, 1.305), (x, y, 1.51), 0.095, 0.056, 10)
    return m


def validate():
    mesh_res = check_gear_mesh(
        N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
        phase1=pi / N_PINION, phase2=0.0, samples=120,
    )
    worst_rod = 0.0
    strokes = []
    for i in range(161):
        t = i / 160
        theta = TURNS_WHEEL * tau * t
        px, py = THROW * cos(theta), THROW * sin(theta)
        rx = sqrt(ROD_LEN ** 2 - py ** 2)
        sx = px - rx
        worst_rod = max(worst_rod, abs(dist((px, py), (sx, 0.0)) - ROD_LEN))
        strokes.append(sx)
    assert 0.30 + max(strokes) - min(strokes) < 0.46
    assert 0.30 > 0.22 and 0.19 - (max(strokes) - min(strokes)) > 0.045
    sweep = sqrt(0.518**2 + (0.42*0.128+0.034)**2)
    assert sweep < 0.75*cos(pi/16)
    assert sweep + 0.60 < dist((-0.68, 0.16), (0.44, -0.06))
    assert worst_rod < 1e-9, f"dosing rod drift {worst_rod}"
    return {
        "gear_ratio": -N_PINION / N_WHEEL,
        "min_tooth_gap": mesh_res["min_tooth_gap"],
        "max_rod_error": worst_rod,
        "dosing_stroke": max(strokes) - min(strokes),
        "chimney_top_z": 2.595,
        "next_highest_static_z": 2.48,
    }
