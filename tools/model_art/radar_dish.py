"""Radar with a stationary truss frame and a geared, clockwise scanning reflector."""
from math import cos, pi, sin, tau

from forge import Model, Z, add, cross, mul, sub, unit
from mechanisms import check_gear_mesh, gear_wheel, motor_housing

DURATION = 100 / 60  # prototype rotation_speed = 0.01 turns per tick
MOD = 0.030
N_PINION, N_WHEEL = 12, 36
TURNS_WHEEL = -1
TURNS_PINION = -TURNS_WHEEL * N_WHEEL / N_PINION
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)
RING_CENTER = (0, 0, 0.94)
PIN_POS = (0, -CENTRES, RING_CENTER[2])
ZERO = (0, 0, 0)


def _lattice(p, a, b, across, count):
    """Two continuous flanges with a zigzag web between them."""
    for side in (-1, 1):
        offset = mul(across, side)
        p.beam("rustic_brass", add(a, offset), add(b, offset), .037, .05)
    last = add(a, across)
    for i in range(1, count + 1):
        pt = add(add(a, mul(sub(b, a), i / count)), mul(across, (-1) ** i))
        p.beam("rib", last, pt, .026)
        last = pt


def _frame(p):
    for x in (-1, 1):
        for y in (-1, 1):
            pad = (1.32*x, 1.34*y, .08)
            knee = (1.28*x, 1.27*y, .43)
            hip = (.73*x, .80*y, .86)
            across = (.085*x, -.085*y, 0)
            p.box("iron", pad, (.26, .26, .16), .03)
            _lattice(p, pad, knee, across, 4)
            _lattice(p, knee, hip, across, 8)
            p.beam("black", add(knee, (0, 0, -.09)), add(hip, (0, 0, -.09)), .22, .09)
            for pos in (knee, hip):
                p.box("rib", pos, (.29, .24, .15), rot=(0, 0, x*y*pi/4))
                p.cyl("rustic_steel", add(pos, (0, 0, .07)), add(pos, (0, 0, .10)), .045, 6)
            p.box("iron", (.64*x, .73*y, .44), (.25, .25, .87))
        # Service boxes with sloping outer covers on either side of the drive.
        p.box("charcoal", (.99*x, 0, .29), (.63, 1.29, .58), .06)
        p.beam("rib", (.82*x, 0, .73), (1.32*x, 0, .53), 1.24, .085)
        for y in (-.73, .02, .66):
            p.box("iron", (.75*x, y, .82), (.18, .11, .30))
        for y in (-.57, .57):
            p.beam("rib", (.82*x, y, .78), (1.29*x, y, .58), .055)
        for z in (.18, .42):
            _lattice(p, (-.64, x*.77, z), (.64, x*.77, z), (0, 0, .063), 14)
    # U-shaped guard around the bearing with an open mouth for the motor.
    for x in (-.75, .75):
        _lattice(p, (x, -.80, .97), (x, 0, .97), (.075, 0, 0), 9)
    for i in range(16):
        a, b = pi*i/16, pi*(i+1)/16
        for r in (.675, .825):
            p.beam("rustic_brass", (r*cos(a), r*sin(a), .97), (r*cos(b), r*sin(b), .97), .036)
        r, s = (.675, .825) if i % 2 else (.825, .675)
        p.beam("tarnish", (r*cos(a), r*sin(a), .97), (s*cos(b), s*sin(b), .97), .035)
    _lattice(p, (-.69, -.83, .86), (.69, -.83, .86), (0, .06, 0), 14)


def _static_base(p):
    p.cyl("black", ZERO, (0, 0, .25), .74, 12)
    p.cyl("iron", (0, 0, .24), (0, 0, .84), .55, 16)
    p.cyl("rib", (0, 0, .82), (0, 0, .88), .61, 20)
    p.cyl("steel", (0, 0, .88), (0, 0, .896), .42, 20)
    _frame(p)
    # A single stepped drum behind the east cover, with its cable returning to the deck.
    for z, top, r, mat in ((.14, .79, .35, "iron"), (.79, .88, .37, "deck"),
                           (.88, .95, .31, "black"), (.95, 1.14, .21, "rib"),
                           (1.14, 1.18, .22, "tarnish"), (1.18, 1.27, .08, "steel")):
        p.cyl(mat, (1.09, .72, z), (1.09, .72, top), r, 14)
    p.pipe("rubber", [(1.09, .55, 1.04), (1.03, .39, 1.01), (.90, .32, .91), (.87, .23, .72)], .033)
    for i in range(5):
        y = -.43 + .22*i
        p.pipe("black", [(-.61, y, .66), (-.75, y, .83), (-.91, y, .83), (-1, y, .63)], .047)
    p.cyl("tarnish", (-.85, -.58, .81), (-.85, .58, .81), .075, 10)
    motor_housing(p, (0, -CENTRES, .695), Z, .12, .32, fins=6,
                  body_mat="charcoal", fin_mat="rustic_steel")
    p.box("iron", (0, -.61, .55), (.35, .43, .10))


def _reflector(dish):
    # Frame zero looks north. Horizontal curvature dominates the shallow vertical bow.
    def point(i, j, depth=0):
        u, v = i / 6, j / 3
        return (1.055*u, -.19 + .49*u*u + .055*v*v - .115*v + depth, 2.30 + .54*v)

    for i in range(-6, 6):
        for j in range(-3, 3):
            for depth, mat in ((0, "deck"), (-.046, "iron")):
                panel = [point(i, j, depth), point(i+1, j, depth),
                         point(i+1, j+1, depth), point(i, j+1, depth)]
                dish.face(mat, panel[::-1] if depth == 0 else panel)
        for j in (-3, -1, 1, 3):
            size = .052 if abs(j) == 3 else .038
            dish.beam("gate" if abs(j) == 3 else "rustic_brass",
                      point(i, j, -.038), point(i+1, j, -.038), .082, size)
    for i in (-6, 6):
        for j in range(-3, 3):
            dish.beam("rustic_brass", point(i, j, -.02), point(i, j+1, -.02), .055, .065)
    feed = (0, .86, 2.44)
    dish.cyl("steel", point(0, 0), feed, .034, 8)
    dish.cyl("rib", (0, .74, 2.424), feed, .065, 10)
    for i, j in ((-6, 3), (6, 3), (0, -3)):
        dish.cyl("rustic_steel", point(i, j), feed, .012, 5)


def _rotating_dish(m):
    pin = m.part("RadarPinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PINION + TURNS_PINION * tau * t))
    gear_wheel(pin, PIN_POS, Z, N_PINION, MOD, .075, .05, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    pin.cyl("rustic_chrome", (0, -CENTRES, .85), (0, -CENTRES, 1.01), .051, 8)
    dish = m.part("RadarDish", pivot=RING_CENTER, axis=Z,
                  motion=lambda t: (ZERO, TURNS_WHEEL * tau * t))
    gear_wheel(dish, RING_CENTER, Z, N_WHEEL, MOD, .075, .34, spokes=6,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    dish.cyl("iron", (0, 0, .976), (0, 0, 1.105), .46, 20)
    dish.ring("tarnish", (0, 0, 1.105), (0, 0, 1.23), .40, .348, 20)
    for x in (-.19, .19):
        dish.beam("rib", (x, .04, 1.08), (x, -.37, 2.12), .105, .13)
        dish.beam("rustic_steel", (x, -.38, 2.08), (x, -.38, 2.48), .10, .13)
        for z in (2.06, 2.48):
            dish.box("tarnish", (x, -.29, z), (.22, .24, .105))
            dish.cyl("steel", (x, -.43, z), (x, -.39, z), .035, 6)
    for z in (1.49, 2.19, 2.35):
        y = -.13 if z < 2 else -.38
        dish.cyl("rustic_brass", (-.26, y, z), (.26, y, z), .076, 10)
    _reflector(dish)


def build():
    m = Model("radar", seconds=DURATION)
    _static_base(m.body)
    _rotating_dish(m)
    return m


def validate():
    gear_info = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
                                phase1=pi / N_PINION)
    return {"gear_mesh": gear_info}
