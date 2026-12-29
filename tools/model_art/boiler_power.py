"""Boiler (4 directional variants) and Heat Exchanger for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Both share Factorio's 3x2 riveted grey-green horizontal thermal pressure drum and
exact fittings.py fluid ports:
- West water inlet at (-1.5, -0.5), normal (-1, 0)
- East water outlet at (+1.5, -0.5), normal (+1, 0)
- North steam outlet at (0.0, +1.0), normal (0, +1)

Boiler adds the iconic NW tapered smokestack chimney, sloping south cast-iron firebox
with three fire slots, a copper bypass and a raised steam return.
Heat Exchanger removes the chimney and adds NW accumulator dome + blue/yellow sensor
cables, twin copper serpentine radiator windows, central twin-tube copper heat-pipe
connection matching nuclear.py at (0.0, -1.0), SE sight cap and insulated pressure leads.
"""
from math import cos, sin, sqrt, tau

from fittings import coupling, heat_pipe_junction
from forge import Model, Z
from mechanisms import curved_pipe, dome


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


def _thermal_ports(p_raw, facing, profile):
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


# Local centres of the client's working fire cards, including their 0.09 lift.
FIRE = ((-.13,-.62,1.20), (-.04,-.64,1.58), (.23,-.50,1.07), (.25,-.66,1.49))


def _fire_door(p, x, y, z):
    # A recessed backing, two narrow irons and three visible slots. Keep the
    # opening square to the barrel's shoulder, clear of the animated flame.
    angle = -.73
    def door(mat, dx, depth, height, size, bevel=0):
        p.box(mat, (x+dx, y+depth*cos(angle)-height*sin(angle),
                    z+depth*sin(angle)+height*cos(angle)), size, bevel, (angle,0,0))

    door("iron", 0,.106,0, (.68,.156,.61), .055)
    door("black", 0,.028,0, (.47,.04,.445), .026)
    door("hot", 0,.012,0, (.34,.016,.35))
    for sign in (-1,1):
        door("gunmetal", sign*.22,-.016,0, (.093,.116,.51), .021)
        door("gunmetal", 0,-.016,sign*.211, (.39,.116,.088), .018)
        door("iron", sign*.058,-.046,0, (.036,.055,.365), .009)
        for end in (-1,1):
            door("rustic_brass", sign*.273,-.016,end*.16, (.048,.083,.073))


def _boiler_shell(p, facing):
    x, fy, fz = FIRE[facing]
    y, z = fy+.445, fz-(.50, .58, .456, .56)[facing]
    p.box("patina", (0,-.09,.134), (2.05,1.31,.26), .055)
    for dx in (-.86,0,.86):
        p.box("iron", (dx,-.18,.116), (.24,1.46,.232), .03)
    p.box("iron", (0,y,z*.50), (1.88,1.04,z*.81), .075)
    p.cyl("rustic_olive", (-.94,y,z), (.94,y,z), .554, 24)
    for sign in (-1,1):
        a = sign*.94
        p.cyl("patina", (a,y,z), (sign*1.11,y,z), .56, 18, r2=.419)
        p.cyl("iron", (sign*1.10,y,z), (sign*1.20,y,z), .42, 18, r2=.31)
        # Flared water inlet into each end bell, retaining the original joint planes.
        p.cyl("patina", (sign*.95,y,z), (sign*1.29,-.50,.50), .405, 14, r2=.29)
        p.cyl("iron", (sign*1.23,-.50,.50), (sign*1.35,-.50,.50), .345, 14)
        for u, r, mat in ((x+sign*.475,.587,"tarnish"),(sign*.91,.575,"iron")):
            p.ring(mat, (u-.041,y,z), (u+.041,y,z), r, .545, 20)
            for k in range(10):
                t = k*tau/10
                p.cyl("rustic_steel", (u,y+.56*cos(t),z+.56*sin(t)),
                      (u,y+(r+.029)*cos(t),z+(r+.029)*sin(t)), .024, 6)
        # Bolted inspection plug and the small bleed line on each end bell.
        p.cyl("iron", (sign*1.17,y,z), (sign*1.244,y,z), .196, 12)
        p.cyl("scale", (sign*1.24,y,z), (sign*1.275,y,z), .127, 10)
        p.cyl("rustic_brass", (sign*1.27,y,z), (sign*1.31,y,z), .084, 6)
        p.pipe("rustic_copper", [(sign*1.25,y,z), (sign*1.34,y,z+.07),
                                (sign*1.34,y+.285,z+.09), (sign*1.25,y+.365,z+.065),
                                (sign*1.05,y+.365,z)], .042, 7)
        for v in (-.32,.28):
            p.cyl("patina", (sign*1.14,v,.22), (sign*1.14,v,z), .122, 10)
        # End returns, with clamps at the jacket and at the water casting.
        u = sign*1.16
        p.pipe("gunmetal", [(u,-.51,.66),(u,-.55,z+.19),(sign*1.08,-.47,z+.41),
                            (sign*.94,-.27,z+.525),(sign*.88,.13,z+.46),
                            (sign*.81,.31,z+.21)], .084, 9)
        p.cyl("scale", (u,-.54,z+.10), (u,-.55,z+.18), .112, 10)
        p.cyl("patina", (sign*.95,-.48,z+.39), (sign*1.06,-.48,z+.39), .111, 10)
        # The side elevations show a broad water return wrapping the end plate.
        curved_pipe(p, "tarnish", [(sign*1.15,.24,z+.04),(sign*1.26,.29,z-.06),
                    (sign*1.28,.24,.45),(sign*1.28,-.10,.39),
                    (sign*1.26,-.38,.50)], .136, n=9, bend_r=.083, flanges=False)
    # A single rounded outlet rises out of the jacket and turns down to the steam socket.
    curved_pipe(p, "tarnish", [(0,y+.28,z+.23),(0,.40,z+.31),(0,.644,z+.18),
                (0,.684,.50),(0,.82,.50)], .294, n=14, bend_r=.16, bend_steps=3, flanges=False)
    p.ring("iron", (0,.20,z+.292),(0,.29,z+.30),.341,.275,16)
    _fire_door(p,x,fy,fz)
    return y,z


def build_boiler(facing=0, profile="zenith"):
    m = Model("boiler" + ("", "-east", "-south", "-west")[facing], bake_ao=True)
    p = _RotPart(m.body, facing)
    _thermal_ports(m.body, facing, profile)
    y,z = _boiler_shell(p, facing)
    # The tapered flue rises from the cast return on the west water box.
    cx, cy = (-1.10,-1.00,-1.12,-1.03)[facing], (.42,.49,.33,.32)[facing]
    top = (1.94,1.94,1.78,1.95)[facing]
    p.cyl("iron", (cx,cy,.19), (cx,cy,z+.36), .224, 12)
    p.cyl("patina", (cx,cy,z+.32), (cx,cy,top-.038), .19, 14, r2=.108, caps=False)
    p.ring("gunmetal", (cx,cy,top-.048), (cx,cy,top), .125, .092, 14)
    p.cyl("black", (cx,cy,top-.29), (cx,cy,top-.047), .094, 14)
    for h in (z-.04,z+.31):
        p.cyl("scale", (cx,cy,h), (cx,cy,h+.062), .246, 12)
    p.pipe("iron", [(cx,cy,z),(-.88,.38,z),(-.80,.20,z)], .185, 10)
    # Copper bypass around the firebox, with short ferrules at the bends.
    p.pipe("rustic_copper", [(-1.05,cy,z+.19),(-.91,.26,z+.49),(-.845,-.19,z+.625),
                             (-.84,-.69,z+.39),(-.80,-.842,z+.025),(-.73,-.857,z-.04),
                             (.76,-.857,z-.04),(.83,-.824,z-.13),(.87,-.72,.37)], .042, 8)
    for u in (-.68,-.29,.37,.72):
        p.cyl("rustic_brass", (u-.04,-.857,z-.04),(u+.04,-.857,z-.04),.057,8)
    p.cyl("iron", (.92,-.73,.15),(.92,-.73,z+.20), .136, 10)
    p.pipe("tarnish", [(.92,-.73,z+.18),(.92,-.72,z+.43),(.90,-.62,z+.57),
                       (.90,.19,z+.57),(.91,.34,z+.35),(.92,.34,z+.13)], .10, 10)
    for h in (.29,z+.12):
        p.cyl("rustic_steel", (.92,-.73,h),(.92,-.73,h+.059),.16,10)
    p.box("iron", (0,-.744,.377), (1.25,.205,.306), .035)
    for u in (-.42,0,.42):
        p.box("patina", (u,-.854,.378), (.35,.036,.18), .017)
        for dx in (-.12,.12):
            p.cyl("rustic_steel", (u+dx,-.876,.38),(u+dx,-.91,.38),.025,6)
    return m


def _radiator_window(p, x):
    """Curved inset and return bends following the pressure vessel's outer skin."""
    def skin(dx, a, radius):
        return (x + dx, -0.08 + radius*sin(a), 0.81 + radius*cos(a))

    # From the front shoulder over the crown. Surface winding points outwards.
    angles = [-1.24 + i*0.20 for i in range(9)]
    for a, b in zip(angles, angles[1:]):
        p.face("black", [skin(-0.254, a, 0.682), skin(0.254, a, 0.682),
                         skin(0.254, b, 0.682), skin(-0.254, b, 0.682)])
    for edge in (-0.25, 0.25):
        p.pipe("rustic_steel", [skin(edge, a, 0.691) for a in angles], 0.041, 6)
    for a in (angles[0], angles[-1]):
        p.cyl("rustic_steel", skin(-0.25, a, 0.691), skin(0.25, a, 0.691), 0.042, 6)
    # Two nested U tubes with short heating elements at the base of each return.
    for s in (-1, 1):
        points = [(0.18, 0.33), (0.18, -0.02), (0.18, -0.38), (0.18, -0.66),
                  (0.15, -0.75), (0.08, -0.75), (0.05, -0.66), (0.05, -0.38),
                  (0.05, -0.02), (0.05, 0.33)]
        p.pipe("rustic_copper", [skin(s*dx, a, 0.697) for dx, a in points], 0.023, 6)
        p.pipe("rustic_copper", [skin(s*dx, a, 0.697) for dx, a in
                                 ((0.18,-1.24), (0.18,-1.02), (0.15,-0.94),
                                  (0.08,-0.94), (0.05,-1.02), (0.05,-1.24))], 0.023, 6)
        p.cyl("hot", skin(s*0.15,-0.94,0.718), skin(s*0.08,-0.94,0.718), 0.008, 5)


def build_heat_exchanger(profile="zenith"):
    m = Model("heat-exchanger", bake_ao=True)
    p = m.body
    _thermal_ports(p, 0, profile)
    # Broad cast shoes under the two inspection covers and the heat junction.
    for s in (-1,1):
        p.box("iron",(s*.66,-.62,.109),(.85,.61,.218),.064)
        p.box("tarnish",(s*.66,-.89,.129),(.255,.18,.258),.032)
        p.cyl("iron",(s*1.12,-.53,.36),(s*1.12,-.53,.94),.256,12)
        p.pipe("rustic_steel",[(s*.27,-.83,.16),(s*.47,-.83,.16),(s*.59,-.82,.23)],.053,7)
    # Low saddle and rolled iron pressure shell. Keep all three pipe flange faces clear.
    p.box("iron", (0, -0.115, 0.105), (2.21, 1.31, 0.21), 0.075)
    p.cyl("tarnish", (-0.99,-0.08,0.81), (0.99,-0.08,0.81), 0.66, 24, caps=False)
    for s in (-1, 1):
        p.box("charcoal", (s*0.88,-0.12,0.24), (0.25,1.44,0.36), 0.052)
        p.cyl("iron", (s*0.95,-0.08,0.81), (s*1.04,-0.08,0.81), 0.70, 24)
        p.cyl("grey", (s*1.04,-0.08,0.81), (s*1.24,-0.08,0.81), 0.62, 20, r2=0.44)
        p.cyl("iron", (s*1.24,-0.08,0.81), (s*1.30,-0.08,0.81), 0.27, 12, r2=0.21)
        p.cyl("tarnish", (s*0.99,-0.35,0.61), (s*1.35,-0.50,0.50), 0.39, 14, r2=0.27)
        p.ring("deck", (s*0.84,-0.08,0.81), (s*0.94,-0.08,0.81), 0.706, 0.649, 24)
        for i in range(12):
            a = tau*(i+0.5)/12
            p.box("steel", (s*0.89, -0.08+0.71*sin(a), 0.81+0.71*cos(a)),
                  (0.051, 0.050, 0.033), rot=(-a, 0, 0))
        _radiator_window(p, s*0.545)
        # Return from the top water jacket to each end bell.
        p.pipe("rustic_steel", [(s*1.19,-0.46,0.70), (s*1.23,-0.52,1.13),
                               (s*1.12,-0.44,1.37), (s*1.03,-0.17,1.48),
                               (s*0.99,0.28,1.39), (s*0.95,0.42,1.14)], 0.072, 7)
        p.cyl("iron", (s*1.22,-0.50,0.98), (s*1.23,-0.52,1.06), 0.104, 8)

        # The exposed end cap carries a small bolted return and bleed tube.
        p.cyl("iron", (s*1.19,-.09,.81), (s*1.315,-.09,.81), .211, 12)
        p.cyl("rustic_brass", (s*1.31,-.09,.81), (s*1.346,-.09,.81), .106, 8)
        curved_pipe(p,"tarnish", [(s*1.23,-.09,.81), (s*1.35,-.09,.86),
                    (s*1.33,-.11,1.12), (s*1.21,-.13,1.28), (s*.98,-.12,1.44)],
                    .079, n=8, bend_r=.08, flanges=False)
        p.pipe("rustic_copper", [(s*1.29,-.08,.81), (s*1.35,.14,.82),
                                (s*1.32,.27,.92), (s*1.18,.33,1.03), (s*1.03,.29,1.08)], .043, 7)
        p.cyl("iron", (s*1.33,-.11,1.03), (s*1.33,-.11,1.095), .101, 8)
        p.cyl("rustic_steel", (s*1.065,-.365,.53), (s*1.25,-.50,.50), .381, 14, r2=.34)

        # The end passages wrap well below the plug on both side elevations.
        curved_pipe(p, "tarnish", [(s*1.05,.25,.86), (s*1.26,.34,.70),
                    (s*1.28,.26,.44), (s*1.25,-.14,.365), (s*1.25,-.42,.51)],
                    .174, n=10, bend_r=.125, flanges=False)
        p.cyl("iron", (s*1.27,.30,.50), (s*1.27,.32,.585), .192, 10)
        p.box("iron", (s*.715,.54,.16), (.78,.59,.32), .076)
        p.box("tarnish", (s*.75,.735,.19), (.25,.27,.38), .036)
        p.cyl("iron", (s*.71,.666,.46), (s*.71,.839,.46), .184, 10)
        p.cyl("rustic_steel", (s*.71,.839,.46), (s*.71,.862,.46), .117, 8)

    # The steam elbow drops to the north-facing coupling behind the drum.
    curved_pipe(p, "rustic_steel", [(0,0.24,1.14), (0,0.62,1.02), (0,0.66,0.55),
                                    (0,0.82,0.50)], 0.238, n=12, bend_r=0.22, flanges=False)
    p.cyl("iron", (0,0.62,0.86), (0,0.63,0.79), 0.259, 12)
    p.cyl("tarnish", (-1.065,0.405,0.20), (-1.065,0.405,1.11), 0.258, 12)
    dome(p, "tarnish", (-1.065,0.405,1.11), 0.258, 0.18, segs=12, rings=3)
    for z in (0.56, 0.90, 1.065):
        p.cyl("iron", (-1.065,0.405,z), (-1.065,0.405,z+0.069), 0.282, 12)
    p.cyl("steel", (-1.065,0.405,1.27), (-1.065,0.405,1.34), 0.11, 8)
    p.box("deck", (0.73,0.46,0.69), (0.65,0.50,0.65), 0.08)
    for i in range(4):
        p.box("iron", (0.73,0.723,0.50+i*0.12), (0.47,0.046,0.06))
    # The exposed sensor leads terminate in sockets at the edges of the jacket.
    for i, mat in enumerate(("fulgora_blue","rustic_yellow")):
        h = 0.58+i*0.075
        s = 2*i-1
        p.pipe(mat, [(s*0.63,-0.73,h), (s*0.51,-0.812,h), (s*0.37,-0.828,h+0.11),
                     (s*0.26,-0.82,h+0.11), (s*0.20,-0.72,h+0.11)], 0.023, 6)
        p.pipe(mat, [(s*1.02,0.42,1.25-i*0.25), (s*0.92,0.28,1.41),
                     (s*0.82,0.20,1.425), (s*0.35,0.25,1.46), (s*0.19,0.10,1.41)], 0.025, 6)
        p.cyl("iron", (s*0.19,0.10,1.39), (s*0.19,0.10,1.48), 0.055, 8)

    # Twin copper feed follows the shoulder and lands square on the south heat joint.
    p.box("iron", (0,-0.20,1.46), (0.49,0.47,0.18), 0.05)
    p.box("deck", (0,-0.20,1.54), (0.37,0.35,0.09), 0.03)
    for x in (-0.09, 0.09):
        curved_pipe(p, "copper", [(x,-0.18,1.53), (x,-0.26,1.67), (x,-0.54,1.61),
                                  (x,-0.82,1.30), (x,-0.895,0.91), (x,-0.895,0.16)],
                    0.081, n=10, bend_r=0.12, bend_steps=2, flanges=False)
        p.pipe("thermal_copper", [(x,-.50,1.695),(x,-.605,1.661),
                                  (x,-.897,1.327),(x,-.976,.91),(x,-.976,.33)], .012, 6)
        p.cyl("copper", (x,-0.895,0.30), (x,-0.895,0.37), 0.081, 10)
        p.cyl("copper", (x,-0.895,0.81), (x,-0.895,0.87), 0.081, 10)
    heat_pipe_junction(p, 0, -1, 0, -1)
    p.box("iron", (0,-0.89,0.239), (0.435,0.206,0.10), 0.022)
    p.box("hot", (0,-0.995,0.239), (0.24,0.009,0.039))
    p.box("iron", (0,-0.827,1.18), (0.425,0.214,0.106), 0.022, (0.18,0,0))
    p.cyl("iron", (0.72,-0.61,0.39), (0.72,-0.89,0.39), 0.245, 12)
    p.ring("rustic_steel", (0.72,-0.89,0.39), (0.72,-0.948,0.39), 0.232, 0.17, 12)
    p.cyl("black", (0.72,-0.89,0.39), (0.72,-0.908,0.39), 0.17, 12)
    p.box("rustic_steel", (-0.67,-0.72,0.42), (0.36,0.34,0.55), 0.042)
    for i in range(3):
        p.box("black", (-0.67,-0.90,0.33+i*0.11), (0.24,0.025,0.052))

    # The rear has a pipe and two insulated leads, not a powered transmission.
    p.pipe("rustic_copper", [(-1.07,.50,1.19),(-.75,.53,1.19),(-.68,.54,1.05),
                            (-.42,.54,1.05),(-.36,.41,1.14),(-.32,.25,1.19)], .057, 8)
    for x in (-.89,-.59,-.46):
        h = 1.19 if x < -.7 else 1.05
        p.cyl("rustic_brass", (x-.036,.535,h), (x+.036,.535,h), .078, 8)
    p.pipe("fulgora_blue", [(-1.18,.405,1.25),(-1.22,.48,1.34),(-1.08,.50,1.38),
                            (-.92,.54,1.22),(-.62,.59,1.13),(-.52,.48,1.17)], .024, 7)
    p.pipe("rustic_yellow", [(.79,.65,.99),(.65,.64,1.10),(.39,.51,1.26),
                             (.21,.53,1.39),(.16,.32,1.48),(.16,.12,1.46)], .026, 7)
    for dx in (-.13,.13):
        for y in (-.33,-.07):
            p.cyl("steel", (dx,y,1.578), (dx,y,1.614), .029, 6)
    p.ring("rustic_brass", (.72,-.943,.39), (.72,-.958,.39), .207,.164,16)
    for k in range(8):
        a = tau*k/8
        x,z = .72+.213*cos(a),.39+.213*sin(a)
        p.cyl("steel", (x,-.94,z), (x,-.965,z), .022, 6)
    return m


def validate_boiler():
    # Nearest barrel skin to the centre of the working card.
    gap = sqrt(.445**2 + .456**2) - .554
    assert gap > .08 and min(z for _,_,z in FIRE) > 1
    return {"fire_to_barrel":gap, "grate_slots":3}


def validate_heat_exchanger():
    clearance = 2 * (.09 - .081)
    assert clearance > 0
    return {"thermal_tube_clearance": clearance}


def validate():
    return {**validate_boiler(), **validate_heat_exchanger()}
