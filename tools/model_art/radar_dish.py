"""Radar tower and rotating parabolic dish for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south (3x3 tile footprint).
Matches Factorio 2.1 HR radar.png:
- Four splayed riveted steel spider legs arching out to the 4 corner footpads with
  cross-braced X-truss side aprons and armored octagonal turntable deck.
- East-side twin cylindrical power capacitor/transformer drums + cooling ribs + conduit.
- Stationary 12-tooth azimuth pinion motor (`RadarPinion`, -3 turns/cycle) cleanly
  meshing with the rotating 36-tooth azimuth ring gear on `RadarDish` (+1 turn/cycle).
- Tilted curved parabolic dish (muted tarnish/verdigris reflector slats, iron rear
  structural ribs, ochre outer rim frame) + central feedhorn + 3 tension guy struts.
"""
from math import cos, pi, sin, tau

from forge import Model, Z, add, cross, mul, sub, unit
from mechanisms import (
    check_gear_mesh,
    curved_pipe,
    dome,
    gear_wheel,
    motor_housing,
)

DURATION = 4.0
MOD = 0.030
N_PINION, N_WHEEL = 12, 36
TURNS_PINION, TURNS_WHEEL = -3, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.72 tile
PIN_ANGLE = -0.5 * pi
RING_CENTER = (0.0, 0.0, 0.94)
PIN_POS = (CENTRES * cos(PIN_ANGLE), CENTRES * sin(PIN_ANGLE), 0.94)
ZERO = (0.0, 0.0, 0.0)


def _static_base(p):
    # Central octagon armored plinth pad & raised turntable raceway skirt.
    p.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.24), 0.88, 8)
    p.cyl("iron", (0.0, 0.0, 0.24), (0.0, 0.0, 0.74), 0.74, 8)
    p.cyl("tarnish", (0.0, 0.0, 0.74), (0.0, 0.0, 0.90), 0.82, 8)
    p.ring("rustic_steel", (0.0, 0.0, 0.86), (0.0, 0.0, 0.95), 0.80, 0.64, 18)

    # 4 splayed riveted corner spider legs with knee knuckles & footpads inside 3x3 (+/-1.36).
    for i in range(4):
        a = (i + 0.5) * pi * 0.5
        c, s = cos(a), sin(a)
        foot = (1.36 * c, 1.36 * s, 0.0)
        knee = (1.22 * c, 1.22 * s, 0.58)
        hip = (0.72 * c, 0.72 * s, 0.80)
        p.cyl("charcoal", foot, (1.36 * c, 1.36 * s, 0.14), 0.17, 8)
        p.beam("tarnish", (1.34 * c, 1.34 * s, 0.12), knee, 0.16, 0.18)
        p.beam("tarnish", knee, hip, 0.18, 0.22)
        p.box("iron", knee, (0.20, 0.20, 0.18), rot=(0, 0, a))
        # Inner diagonal tie strut anchoring lower leg back to core housing.
        p.beam("iron", (1.24 * c, 1.24 * s, 0.22), (0.68 * c, 0.68 * s, 0.36), 0.09, 0.09)

    # Side X-truss girder aprons joining adjacent legs around all 4 sides.
    for i in range(4):
        a0 = (i + 0.5) * pi * 0.5
        a1 = (i + 1.5) * pi * 0.5
        for z_rail in (0.34, 0.68):
            r_rail = 1.14 if z_rail < 0.5 else 0.88
            p0 = (r_rail * cos(a0), r_rail * sin(a0), z_rail)
            p1 = (r_rail * cos(a1), r_rail * sin(a1), z_rail)
            p.beam("iron", p0, p1, 0.08, 0.08)
        # X diagonal cross-braces on each side frame.
        bot0 = (1.14 * cos(a0), 1.14 * sin(a0), 0.34)
        bot1 = (1.14 * cos(a1), 1.14 * sin(a1), 0.34)
        top0 = (0.88 * cos(a0), 0.88 * sin(a0), 0.68)
        top1 = (0.88 * cos(a1), 0.88 * sin(a1), 0.68)
        p.beam("charcoal", bot0, top1, 0.055, 0.055)
        p.beam("charcoal", bot1, top0, 0.055, 0.055)

    # East-side twin heavy power capacitor/transformer drums + cooling ribs + armored cable conduit.
    for dy in (-0.34, 0.34):
        p.box("charcoal", (1.00, dy, 0.44), (0.44, 0.44, 0.48))
        p.cyl("verdigris", (1.00, dy, 0.56), (1.00, dy, 0.98), 0.22, 12)
        p.ring("iron", (1.00, dy, 0.88), (1.00, dy, 0.96), 0.24, 0.17, 10)
        dome(p, "tarnish", (1.00, dy, 0.98), 0.22, 0.11, segs=10, rings=2)
    curved_pipe(p, "rustic_copper", [(1.00, -0.34, 1.06), (1.04, 0.0, 1.12), (1.00, 0.34, 1.06)],
                0.045, n=8, bend_r=0.08, flange_mat="rustic_brass")
    # Azimuth motor mounted right under stationary pinion gear.
    motor_housing(p, (PIN_POS[0], PIN_POS[1], PIN_POS[2] - 0.24), Z, 0.12, 0.28, fins=6,
                  body_mat="charcoal", fin_mat="rustic_steel")


def _rotating_dish(m):
    # Stationary 12-tooth azimuth pinion (-3 turns/cycle) driving the 36-tooth turret ring (+1 turn).
    pin = m.part("RadarPinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PINION - 3 * tau * t))
    gear_wheel(pin, PIN_POS, Z, N_PINION, MOD, 0.075, 0.05, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    pin.cyl("rustic_chrome", (PIN_POS[0], PIN_POS[1], PIN_POS[2] - 0.12),
            (PIN_POS[0], PIN_POS[1], PIN_POS[2] + 0.06), 0.04, 8)

    dish = m.part("RadarDish", pivot=RING_CENTER, axis=Z, motion=lambda t: (ZERO, tau * t))
    gear_wheel(dish, RING_CENTER, Z, N_WHEEL, MOD, 0.075, 0.34, spokes=6,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")

    # Turntable rotating yoke pedestal & elevation trunnion cradle.
    dish.cyl("tarnish", (0.0, 0.0, 0.96), (0.0, 0.0, 1.24), 0.42, 12)
    dish.box("iron", (0.0, 0.10, 1.38), (0.64, 0.56, 0.36))
    for sx in (-0.38, 0.38):
        dish.beam("tarnish", (sx, -0.06, 1.24), (sx, -0.10, 1.82), 0.14, 0.20)
        dish.cyl("rustic_steel", (sx - 0.06, -0.10, 1.78), (sx + 0.06, -0.10, 1.78), 0.11, 10)
    dish.cyl("iron", (-0.42, -0.10, 1.78), (0.42, -0.10, 1.78), 0.075, 10)
    dish.box("arc", (-0.28, 0.36, 1.48), (0.10, 0.04, 0.10))

    # Curved parabolic segmented radar dish facing upward/south (-Y, tilted +28 deg above horizon).
    dc = (0.0, 0.04, 1.94)
    fw = unit((0.0, -0.82, 0.57))
    rt = (1.0, 0.0, 0.0)
    up_d = unit(cross(fw, rt))

    w_half, h_half = 0.88, 0.54
    nu, nv = 8, 5
    grid = []
    for iu in range(nu + 1):
        u = (2.0 * iu / nu) - 1.0
        col = []
        for iv in range(nv + 1):
            v = (2.0 * iv / nv) - 1.0
            curve = 0.24 * (u * u * 0.72 + v * v * 0.45)
            pt = add(dc, add(mul(rt, u * w_half), add(mul(up_d, v * h_half), mul(fw, curve))))
            col.append(pt)
        grid.append(col)

    # Dish front reflector panels, structural thickness backs, and muted bronze-gold ribs.
    thick = mul(fw, -0.055)
    for iu in range(nu):
        for iv in range(nv):
            p00, p10 = grid[iu][iv], grid[iu + 1][iv]
            p11, p01 = grid[iu + 1][iv + 1], grid[iu][iv + 1]
            mat_front = "tarnish" if iv in (1, 2, 3) else "grey"
            dish.face(mat_front, [p00, p10, p11, p01])
            dish.face("charcoal", [add(p01, thick), add(p11, thick), add(p10, thick), add(p00, thick)])
            if iv in (1, 3):
                q0 = add(p00, mul(up_d, 0.015))
                q1 = add(p10, mul(up_d, 0.015))
                dish.beam("gate", add(q0, mul(fw, 0.012)), add(q1, mul(fw, 0.012)), 0.025, 0.02)

    # Muted bronze-gold outer perimeter bezel frame around the 4 dish edges matching radar.png.
    top_edge = [grid[iu][nv] for iu in range(nu + 1)]
    bot_edge = [grid[iu][0] for iu in range(nu + 1)]
    left_edge = [grid[0][iv] for iv in range(nv + 1)]
    right_edge = [grid[nu][iv] for iv in range(nv + 1)]
    for strip in (top_edge, bot_edge, left_edge, right_edge):
        for a_pt, b_pt in zip(strip, strip[1:]):
            dish.beam("gate", add(a_pt, mul(fw, 0.01)), add(b_pt, mul(fw, 0.01)), 0.075, 0.075)

    # Rear vertical truss spine & support arms connecting dish back to trunnion crossbar.
    for iu in (2, 4, 6):
        dish.beam("iron", add(grid[iu][0], thick), add(grid[iu][nv], thick), 0.06, 0.06)
    dish.beam("iron", (0.0, -0.10, 1.78), add(grid[nu // 2][nv // 2], thick), 0.14, 0.14)

    # Central projecting feedhorn boom + collector dipole + 3 taut steel guy wires.
    boom_base = add(grid[nu // 2][nv // 2], mul(fw, 0.02))
    feed_tip = add(dc, mul(fw, 0.88))
    dish.cyl("rustic_steel", boom_base, feed_tip, 0.042, 8)
    dish.cyl("iron", add(feed_tip, mul(fw, -0.06)), feed_tip, 0.085, 10)
    dish.box("rustic_copper", add(feed_tip, mul(fw, 0.03)), (0.14, 0.06, 0.06))
    for iu, iv in ((0, nv), (nu, nv), (nu // 2, 0)):
        dish.cyl("rustic_steel", grid[iu][iv], add(feed_tip, mul(fw, -0.04)), 0.018, 6)
    return m


def build():
    m = Model("radar", seconds=DURATION)
    _static_base(m.body)
    _rotating_dish(m)
    return m


def validate():
    gear_info = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
                                phase1=pi / N_PINION)
    return {"gear_mesh": gear_info}
