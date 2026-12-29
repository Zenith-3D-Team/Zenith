"""Twin inspection barrels and crank drive for the inline and shoreline pumps."""
from math import cos, pi, sin, tau

from fittings import coupling
from forge import Model, O, add, mul
from mechanisms import check_gear_mesh, crank_slider, gear_wheel, verify_crank_slider

# A full stroke cycle occupies 32 frames at 0.5 (inline) or 0.25 (shore).
DURATION = 64 / 60
MOD = .014
N_PINION, N_WHEEL = 12, 24
CENTRES = .5 * MOD * (N_PINION + N_WHEEL)
THROW, ROD_LEN = .143, .35
BORE, PISTON = .148, .137
HALF_SLOT, HALF_HEAD = .258, .085


def _barrel(b, point, radius):
    """Sweep the wall around an open inspection slot, with dark inner faces."""
    def at(angle, q, r):
        return point(q, r*sin(angle), r*cos(angle))

    for k in range(2, 18):
        a, c = k*tau/20, (k+1)*tau/20
        for r, mat in ((radius, "tarnish"), (BORE, "black")):
            quad = [at(a, -HALF_SLOT, r), at(c, -HALF_SLOT, r),
                    at(c, HALF_SLOT, r), at(a, HALF_SLOT, r)]
            b.face(mat, quad if r == radius else quad[::-1])
    for k in (2, 18):
        a = k*tau/20
        lip = [at(a, -HALF_SLOT, BORE), at(a, -HALF_SLOT, radius),
               at(a, HALF_SLOT, radius), at(a, HALF_SLOT, BORE)]
        b.face("iron", lip if k == 2 else lip[::-1])
        b.cyl("rail_steel", at(a, -.26, radius), at(a, .26, radius), .012, 6)
    for end in (-1, 1):
        b.cyl("black", point(end*HALF_SLOT), point(end*.333), radius, 16)
        b.cyl("rail_steel", point(end*.267), point(end*.307), radius+.013, 16)
        b.cyl("iron", point(end*.327), point(end*.38), radius-.018, 16, r2=radius-.04)
        for i in range(8):
            a = (i+.5)*tau/8
            b.cyl("steel", at(a, end*.306, radius-.008), at(a, end*.322, radius-.008), .013, 6)
    b.cyl("iron", point(-HALF_SLOT), point(HALF_SLOT), .033, 10)


def _bellows(b, path, r):
    """Copper convolutions along the elbow, leaving both inspection slots clear."""
    b.pipe("rustic_copper", path, r, 12)
    for a, c in zip(path, path[1:]):
        def lerp(t):
            return add(mul(a, 1-t), mul(c, t))
        for t in (.25, .75):
            b.cyl("pole_rust", lerp(t-.09), lerp(t+.09), r*1.073, 12)


def _wheels(m, transform, shore):
    # Common shaft through the lower crankcase. The same cam phase drives
    # both pistons with a half-turn separation inside the gearbox.
    axis = transform((1, 0, 0))
    y = .57 if shore else -.11
    x = .519 if shore else .443
    for i, (dy, n, turns, phase, bore) in enumerate((
            (-CENTRES, N_PINION, -2, pi/N_PINION, .047),
            (0, N_WHEEL, 1, 0, .112))):
        name = (("DriveGearA", "DriveGearB") if shore else ("PumpPinion", "PumpWheel"))[i]
        pivot = transform((0, y+dy, .285))
        wheel = m.part(name, pivot=pivot, axis=axis, motion=lambda t, k=turns: (O, k*tau*t))
        wheel.cyl("iron", add(pivot, mul(axis, -x-.046)), add(pivot, mul(axis, x+.046)), .031, 10)
        for side in (-1, 1):
            hub = add(pivot, mul(axis, side*x))
            gear_wheel(wheel, hub, axis, n, MOD, .054, bore, spokes=4,
                       rim_mat="rustic_steel", face_mat="iron", hub_mat="iron", phase=phase)
            if i == 0:
                # Join the pinion hub to its toothed rim.
                wheel.cyl("iron", add(hub, mul(axis, -.017)), add(hub, mul(axis, .017)), .052, 10)
            else:
                pin = add(hub, transform((0, THROW, 0)))
                wheel.cyl("rustic_brass", pin, add(pin, mul(axis, side*.04)), .017, 7)


def pump_mechanism(m, transform, shore=False):
    """The pipe connections, unlike the mechanism, belong to each pump's own casting."""
    b = m.body
    y, z, pitch = (.55, .803, .295) if shore else (.08, .935, -.295)
    axis = transform((0, cos(pitch), sin(pitch)))
    for side in (-1, 1):
        x = side*(.238 if shore else .21)

        def point(q, dx=0, radial=0):
            return transform((x+dx, y+q*cos(pitch)-radial*sin(pitch),
                              z+q*sin(pitch)+radial*cos(pitch)))

        _barrel(b, point, .212 if shore else .192)
        # The left head starts at the south end of its visible stroke.
        def stroke(t, phase=pi if side < 0 else 0):
            _, _, delta = crank_slider(t, 1, THROW, ROD_LEN, phase=phase)
            return mul(axis, delta+THROW), 0

        name = f"Piston_{side+2}" if shore else ("PumpPistonL" if side < 0 else "PumpPistonR")
        head = m.part(name, pivot=point(0), axis=axis, motion=stroke)
        head.cyl("brass", point(-HALF_HEAD), point(HALF_HEAD), PISTON-.004, 16)
        head.cyl("fulgora_cream", point(-.049), point(.049), PISTON, 16)
        for end in (-1, 1):
            head.cyl("iron", point(end*.062), point(end*.071), PISTON, 16)

        if shore:
            inlet = [(x, 1.02, .934), (x, 1.145, .893), (x, 1.234, .781), (x, 1.25, .565)]
            outlet = [(x, .061, .666), (x*.86, -.037, .596), (x*.68, -.084, .497)]
        else:
            inlet = [(x, -.405, 1.069), (x, -.534, 1.017), (x, -.628, .873), (x, -.635, .625)]
            outlet = [(x, .556, .784), (x*.84, .638, .704), (x*.74, .68, .559)]
        _bellows(b, [point(-.364), *map(transform, outlet if shore else inlet)], .14)
        _bellows(b, [point(.364), *map(transform, inlet if shore else outlet)], .137)
    _wheels(m, transform, shore)


def build(profile="zenith"):
    m = Model("pump", seconds=DURATION)
    b = m.body
    b.box("black", (0, 0, .20), (.77, 1.19, .40), bevel=.08)
    b.box("iron", (0, .04, .448), (.792, .95, .34), bevel=.039)
    for side in (-1, 1):
        coupling(b, (0, side), (0, side), profile, horizontal=True)
        b.cyl("patina", (0, side*.486, .5), (0, side*.829, .5), .367, 16)
        b.cyl("rustic_brass", (0, side*.775, .5), (0, side*.832, .5), .375, 16)
        b.box("iron", (side*.204, .05, .642), (.265, .45, .305), bevel=.038,
              rot=(-.295, 0, 0))
        b.pipe("rustic_steel", [(side*.293, -.69, .555), (side*.401, -.685, .506),
                                (side*.401, -.615, .288), (side*.314, -.468, .288)], .038, 8)
    pump_mechanism(m, lambda p: p)
    return m


def validate():
    mesh = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, -2, 1, phase1=pi/N_PINION)
    assert THROW+HALF_HEAD < HALF_SLOT and PISTON < BORE
    return {"gear_mesh": mesh, "end_clearance": HALF_SLOT-THROW-HALF_HEAD,
            "radial_clearance": BORE-PISTON,
            "piston_l": verify_crank_slider(1, THROW, ROD_LEN, phase=pi),
            "piston_r": verify_crank_slider(1, THROW, ROD_LEN)}
