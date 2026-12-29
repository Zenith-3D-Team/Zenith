"""Five-by-five oil refinery for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
The two front valves share a drag link. The client's working state gates
the flare, and the fixed stack rim locates the smoke above the burner.
"""
from math import cos, dist, pi, sin, tau

from fittings import coupling, section
from forge import Model, Z
from mechanisms import check_gear_mesh, curved_pipe, dome, gear_wheel, handrail, ladder

DURATION = 2.4
FLARE = (-1.47, 0.51)
VALVES = (-0.56, 0.39)
VALVE_Y = -1.29
MOD = 0.022
TEETH = 12
THROW = 0.176
ZERO = (0.0, 0.0, 0.0)

SOUTH_INPUTS = ((-1.0, -2.5), (1.0, -2.5))
NORTH_OUTPUTS = ((-2.0, 2.5), (0.0, 2.5), (2.0, 2.5))


def _valve_wheel(p, pos):
    p.cyl("iron", pos, (pos[0], pos[1], pos[2] + 0.07), 0.02, 6)
    p.ring("tarnish", (pos[0], pos[1], pos[2] + 0.07), (pos[0], pos[1], pos[2] + 0.10), 0.10, 0.075, 8)
    p.box("rustic_brass", (pos[0], pos[1], pos[2] + 0.085), (0.17, 0.02, 0.02))
    p.box("rustic_brass", (pos[0], pos[1], pos[2] + 0.085), (0.02, 0.17, 0.02))


def _static_plant(p, profile):
    # Dense 5x5 dark cast-iron plinth & equipment deck (bevel=0 saves triangles for pipes & collars).
    p.box("iron", (0.0, 0.0, 0.06), (4.60, 4.38, 0.12))
    p.box("charcoal", (0.0, 0.0, 0.16), (4.50, 4.30, 0.12))
    p.box("black", (0.0, 0.05, 0.25), (4.24, 4.18, 0.08))

    # Slimmer, taller central fractional distillation tower (z = 0.24..3.52) with external reflux lines.
    tx, ty = 0.18, 0.30
    p.cyl("iron", (tx, ty, 0.24), (tx, ty, 0.62), 0.74, 12, caps=False)
    p.cyl("rust_smooth", (tx, ty, 0.62), (tx, ty, 1.72), 0.66, 12, caps=False)
    p.cyl("jacket", (tx, ty, 1.72), (tx, ty, 2.86), 0.58, 12, caps=False)
    for bz in (0.98, 1.72, 2.28, 2.86):
        p.cyl("iron", (tx, ty, bz - 0.03), (tx, ty, bz + 0.04), 0.62 if bz >= 1.7 else 0.70, 12, caps=False)
    p.ring("tarnish", (tx, ty, 1.74), (tx, ty, 1.90), 0.84, 0.62, 12)
    p.cyl("rust_smooth", (tx, ty, 2.86), (tx, ty, 3.22), 0.58, 12, r2=0.42, caps=False)
    p.cyl("rust_smooth", (tx, ty, 3.22), (tx, ty, 3.50), 0.42, 10, r2=0.26)
    for k in range(8):
        a = k * tau / 8
        p.box("jacket", (tx + 0.50 * cos(a), ty + 0.50 * sin(a), 3.04), (0.12, 0.06, 0.24), rot=(0, 0, a))
    for rx_o, ry_o in ((-0.52, -0.34), (0.64, 0.20)):
        p.cyl("rustic_steel", (tx + rx_o, ty + ry_o, 0.72), (tx + rx_o, ty + ry_o, 2.94), 0.08, 6, caps=False)
    curved_pipe(p, "tarnish", [(tx, ty, 3.48), (tx, ty, 3.68), (-0.72, 0.34, 3.68),
                                (-0.72, 0.24, 1.88), (-0.54, 0.04, 1.44)],
                0.15, 7, bend_r=0.20, flange_mat="iron")

    # The diagonal inspection drum projects in front of the tower. Its
    # window faces up between the straps rather than into the tower wall.
    for z, radius in ((1.95, 0.103), (2.11, 0.064)):
        points = [(tx+0.84*cos(i*tau/16), ty+0.84*sin(i*tau/16), z) for i in range(17)]
        p.pipe("rustic_steel", points, radius, 7)
    def sight(t):
        return (-0.90+1.82*t, -0.54-0.61*t, 1.76)
    p.cyl("rustic_brass", sight(0), sight(1), 0.264, 12)
    for t in (0.12, 0.21, 0.78, 0.87):
        p.cyl("jacket", sight(t-0.023), sight(t+0.023), 0.301, 12)
    p.box("iron", (0.01, -0.845, 2.01), (1.04, 0.344, 0.094), rot=(0, 0, -0.323))
    p.box("glass", (0.01, -0.845, 2.063), (0.93, 0.233, 0.021), rot=(0, 0, -0.323))
    p.pipe("rust_smooth", [(-1.62,-0.28,1.53), (-1.24,-0.43,1.76), sight(0)], 0.19, 8)
    p.pipe("rust_smooth", [sight(1), (1.22,-1.24,1.76), (1.22,-1.24,1.51)], 0.179, 8)

    # Service platform & ladder on central tower.
    p.box("iron", (tx - 0.64, ty - 0.50, 1.54), (0.92, 0.60, 0.06))
    handrail(p, [(tx - 1.06, ty - 0.78, 1.57), (tx - 0.22, ty - 0.78, 1.57)], height=0.32)
    ladder(p, (tx - 0.90, ty - 0.80, 0.26), (tx - 0.90, ty - 0.80, 1.56), (0.0, -1.0, 0.0), width=0.26)

    # NW flare stack (highest static vertex z=3.96) with gallery collar, side riser & 8-fin crown.
    fx, fy = FLARE
    p.cyl("iron", (fx, fy, 0.24), (fx, fy, 1.12), 0.34, 10, caps=False)
    p.cyl("rust_smooth", (fx, fy, 1.12), (fx, fy, 3.08), 0.23, 10, caps=False)
    p.ring("rustic_steel", (fx, fy, 2.52), (fx, fy, 2.58), 0.44, 0.24, 10)
    p.ring("iron", (fx, fy, 2.92), (fx, fy, 2.98), 0.38, 0.24, 10)
    p.cyl("rustic_steel", (fx, fy, 3.08), (fx, fy, 3.82), 0.19, 10, caps=False)
    p.ring("iron", (fx, fy, 3.74), (fx, fy, 3.92), 0.29, 0.18, 10)
    p.ring("rustic_steel", (fx, fy, 3.90), (fx, fy, 3.96), 0.31, 0.24, 10)
    p.cyl("black", (fx, fy, 3.55), (fx, fy, 3.74), 0.16, 8)
    for i in range(8):
        a = i * tau / 8
        p.box("rustic_steel", (fx + 0.26 * cos(a), fy + 0.26 * sin(a), 3.86), (0.045, 0.045, 0.24))
    p.cyl("tarnish", (fx + 0.28, fy - 0.12, 0.60), (fx + 0.28, fy - 0.12, 2.94), 0.065, 6, caps=False)

    # Strapped & capped perimeter vessels across SW, SE, E, NE, N, NW (zero bald drums!).
    p.box("iron", (-1.92, -1.94, 0.22), (0.64, 0.52, 0.14))
    p.box("grille", (-1.92, -1.94, 0.30), (0.52, 0.40, 0.02))
    p.cyl("rust_smooth", (-1.98, -1.24, 0.54), (-1.30, -1.24, 0.54), 0.34, 10)
    p.cyl("rust_smooth", (-1.62, -0.28, 0.24), (-1.62, -0.28, 1.66), 0.54, 10, caps=False)
    for sz_b in (0.68, 1.18, 1.62):
        p.cyl("iron", (-1.62, -0.28, sz_b - 0.03), (-1.62, -0.28, sz_b + 0.03), 0.57, 10, caps=False)
    dome(p, "rust_smooth", (-1.62, -0.28, 1.66), 0.54, 0.26, segs=10, rings=2)
    p.cyl("iron", (-1.62, -0.28, 1.88), (-1.62, -0.28, 2.02), 0.14, 8)
    p.cyl("rust_smooth", (-0.98, -1.48, 0.24), (-0.98, -1.48, 1.06), 0.44, 10, caps=False)
    p.cyl("iron", (-0.98, -1.48, 0.66), (-0.98, -1.48, 0.72), 0.47, 10, caps=False)
    dome(p, "rust_smooth", (-0.98, -1.48, 1.06), 0.44, 0.22, segs=10, rings=2)

    p.cyl("iron", (1.22, -1.24, 0.24), (1.22, -1.24, 0.40), 0.56, 10, caps=False)
    p.cyl("moss", (1.22, -1.24, 0.40), (1.22, -1.24, 1.32), 0.54, 10, caps=False)
    p.cyl("iron", (1.22, -1.24, 0.88), (1.22, -1.24, 0.94), 0.57, 10, caps=False)
    dome(p, "moss", (1.22, -1.24, 1.32), 0.54, 0.22, segs=10, rings=2)
    p.cyl("iron", (1.22, -1.24, 1.50), (1.22, -1.24, 1.62), 0.14, 8)
    curved_pipe(p, "iron", [(1.02, -1.24, 1.50), (1.02, -1.24, 1.68), (0.54, -0.78, 1.68)],
                0.09, 6, bend_r=0.10, flanges=False)
    # Recessed blower grille on the southeast casing.
    p.box("rust_smooth", (1.88, -1.86, 0.48), (0.65, 0.66, 0.67), 0.052)
    p.ring("iron", (1.88, -2.17, 0.50), (1.88, -2.22, 0.50), 0.26, 0.207, 10)
    p.cyl("black", (1.88, -2.17, 0.50), (1.88, -2.20, 0.50), 0.215, 10)
    for a in (0, pi/2):
        p.box("iron", (1.88,-2.214,0.50), (0.44,0.035,0.042), rot=(0,a,0))

    p.cyl("tarnish", (1.72, 0.14, 0.24), (1.72, 0.14, 1.88), 0.50, 10, caps=False)
    for ez_b in (0.74, 1.56, 1.84):
        p.cyl("iron", (1.72, 0.14, ez_b - 0.03), (1.72, 0.14, ez_b + 0.03), 0.53, 10, caps=False)
    dome(p, "iron", (1.72, 0.14, 1.88), 0.50, 0.26, segs=10, rings=2)
    p.cyl("iron", (1.72, 0.14, 2.10), (1.72, 0.14, 2.26), 0.15, 8)
    p.ring("iron", (2.20, 0.14, 1.24), (2.28, 0.14, 1.24), 0.27, 0.18, 10)
    p.cyl("glass", (2.18, 0.14, 1.24), (2.25, 0.14, 1.24), 0.18, 10)
    sx, sy, sz = 1.56, 1.48, 1.32
    dome(p, "rust_smooth", (sx, sy, sz), 0.56, 0.44, segs=10, rings=2)
    dome(p, "rust_smooth", (sx, sy, sz), 0.56, 0.44, segs=10, rings=2, invert=True)
    p.ring("iron", (sx, sy, sz - 0.04), (sx, sy, sz + 0.04), 0.59, 0.54, 10)
    for k in range(6):
        a = k * tau / 6
        p.beam("iron", (sx + 0.58 * cos(a), sy + 0.58 * sin(a), 0.24),
               (sx + 0.44 * cos(a), sy + 0.44 * sin(a), sz - 0.12), 0.07, 0.07)

    p.cyl("rust_smooth", (0.04, 1.58, 0.24), (0.04, 1.58, 1.36), 0.56, 10, caps=False)
    p.cyl("iron", (0.04, 1.58, 0.90), (0.04, 1.58, 0.96), 0.59, 10, caps=False)
    dome(p, "rust_smooth", (0.04, 1.58, 1.36), 0.56, 0.32, segs=10, rings=2)
    p.box("iron", (tx, ty - 0.68, 0.62), (0.54, 0.20, 0.36))
    p.box("hot", (tx, ty - 0.74, 0.62), (0.34, 0.08, 0.18))
    p.cyl("tarnish", (-0.64, 1.06, 0.24), (-0.64, 1.06, 1.66), 0.48, 10, caps=False)
    p.cyl("iron", (-0.64, 1.06, 1.02), (-0.64, 1.06, 1.08), 0.51, 10, caps=False)
    dome(p, "iron", (-0.64, 1.06, 1.66), 0.48, 0.26, segs=10, rings=2)
    p.cyl("moss", (-1.78, 1.64, 0.24), (-1.78, 1.64, 1.18), 0.50, 10, caps=False)
    p.cyl("iron", (-1.78, 1.64, 0.76), (-1.78, 1.64, 0.82), 0.53, 10, caps=False)
    dome(p, "moss", (-1.78, 1.64, 1.18), 0.50, 0.20, segs=10, rings=2)

    pipe_runs = [
        ("tarnish", [(-1.62, -0.28, 1.10), (-1.62, 0.68, 1.10), (*FLARE, 1.10)], 0.13),
        ("rustic_steel", [(-1.62, -0.28, 0.72), (-1.02, -0.28, 0.72), (-0.54, 0.04, 0.72)], 0.11),
        ("rust_smooth", [(-1.78, 1.64, 0.62), (-1.12, 1.98, 0.62), (0.04, 1.98, 0.62), (1.02, 1.88, 0.62)], 0.11),
        ("tarnish", [(1.72, 0.14, 1.48), (1.72, 0.92, 1.48), (1.56, 1.48, 1.48)], 0.12),
        ("rustic_steel", [(1.72, 0.14, 0.88), (1.72, -0.68, 0.88), (1.22, -1.24, 0.88)], 0.12),
        ("tarnish", [(-0.98, -1.48, 0.82), (-0.32, -1.94, 0.82), (0.64, -1.94, 0.82), (1.22, -1.24, 0.82)], 0.11),
        ("tarnish", [(-1.62, -0.28, 1.96), (-0.64, 1.06, 1.88)], 0.10),
        ("rustic_steel", [(-0.64, 1.06, 1.62), (0.04, 1.58, 1.62), (0.18, 0.30, 1.82)], 0.10),
        ("rust_smooth", [(0.18, 0.30, 2.24), (1.10, 0.24, 2.24), (1.72, 0.14, 2.16)], 0.10),
        ("rustic_steel", [(1.56, 1.48, 1.82), (1.56, 1.48, 1.98), (0.86, 1.18, 1.98), (0.18, 0.30, 1.88)], 0.095),
        ("tarnish", [(-1.78, 1.64, 1.38), (-1.78, 1.64, 1.56), (*FLARE, 1.56)], 0.095),
        ("rustic_steel", [(-1.98, -1.24, 0.78), (-1.62, -0.78, 0.78), (-0.98, -1.48, 0.82)], 0.095),
    ]
    for mat, pts, rad in pipe_runs:
        curved_pipe(p, mat, pts, rad, 6, bend_r=0.14, flanges=False)

    p.box("iron", (1.22, 0.42, 0.54), (0.64, 0.54, 0.56))
    _valve_wheel(p, (1.22, 0.42, 0.84))
    # Feed pipe between the two front pressure vessels.
    p.cyl("rust_smooth", (0,-1.93,0.22), (0,-1.93,1.08), 0.224, 10)
    for h in (0.37, 0.77, 1.045):
        p.cyl("rustic_brass", (0,-1.93,h), (0,-1.93,h+0.066), 0.245, 10)
    p.pipe("jacket", [(0,-1.93,1.06), (0,-1.93,1.23), (0,-1.70,1.23), (0,-1.70,0.83)], 0.139, 8)
    # Banding on the tower, oxygen feed and flare crown.
    for z in (1.35, 2.13, 3.27, 3.65):
        r = 0.258 if z < 3 else 0.222
        p.cyl("jacket", (fx,fy,z), (fx,fy,z+0.062), r, 10)
    for i in range(8):
        a = i*tau/8
        x, y = fx+0.278*cos(a), fy+0.278*sin(a)
        p.beam("jacket", (x,y,2.96), (x,y,3.81), 0.041)
    for x, y, z in ((-0.98,-1.48,1.28), (-1.62,-0.28,2.02), (1.22,-1.24,1.62), (0.04,1.58,1.68)):
        p.cyl("iron", (x,y,z-0.058), (x,y,z+0.038), 0.171, 10)
        p.cyl("jacket", (x,y,z+0.038), (x,y,z+0.072), 0.122, 10)

    h, _, bore, _, _ = section(profile, False)
    r_pipe = max(0.14, bore * 0.44)
    for px, py in SOUTH_INPUTS:
        coupling(p, (px, py), (0, -1), profile, horizontal=False)
        p.box("iron", (px, py + 0.28, h * 0.55), (0.42, 0.26, h * 0.92))
        tx_p = -0.98 if px < 0 else 1.22
        ty_p = -1.48 if px < 0 else -1.24
        curved_pipe(p, "tarnish", [(px, py + 0.24, h), (px, py + 0.64, h), (tx_p, ty_p, h + 0.10)],
                    r_pipe, 6, bend_r=0.16, flanges=False)
    for px, py in NORTH_OUTPUTS:
        coupling(p, (px, py), (0, 1), profile, horizontal=False)
        p.box("iron", (px, py - 0.28, h * 0.55), (0.42, 0.26, h * 0.92))
        curved_pipe(p, "tarnish", [(px, py - 0.24, h), (px, py - 0.64, h), (px * 0.72, 1.48, h + 0.32)],
                    r_pipe, 6, bend_r=0.16, flanges=False)
    curved_pipe(p, "tarnish", [(-1.78, 1.64, 1.12), (-0.64, 1.54, 1.32), (0.04, 1.58, 1.32), (1.56, 1.48, 1.32)],
                0.12, 6, bend_r=0.16, flanges=False)


def _angle(t):
    return 0.62 * (1 - cos(tau*t))


def _drive(m):
    # A quarter-turn actuator moves the parallel cranks in unison. The
    # short pinion meshes with the first valve spindle below the link.
    p = m.body
    y = VALVE_Y
    p.cyl("rust_smooth", (-0.98,y,1.06), (1.22,y,1.06), 0.14, 10)
    valves = []
    for i,x in enumerate(VALVES):
        p.cyl("iron", (x,y,1.02), (x,y,1.27), 0.143, 10)
        p.cyl("rustic_brass", (x,y,1.25), (x,y,1.29), 0.164, 10)
        v = m.part("FlowValve"+str(i), (x,y,1.34), Z, lambda t: (ZERO, _angle(t)))
        valves.append(v)
        v.cyl("steel", (x,y,1.20), (x,y,1.46), 0.047, 8)
        v.beam("jacket", (x,y,1.413), (x,y-THROW,1.413), 0.078, 0.048)
        v.cyl("rustic_brass", (x,y-THROW,1.38), (x,y-THROW,1.52), 0.035, 8)
    x = VALVES[0]
    gear_wheel(valves[0], (x,y,1.34), Z, TEETH, MOD, 0.058, 0.092, 4,
               rim_mat="jacket", face_mat="iron", hub_mat="iron")
    ax = x + MOD*TEETH
    p.cyl("iron", (ax,y,1.06), (ax,y,1.30), 0.10, 8)
    pin = m.part("ValveActuator", (ax,y,1.34), Z, lambda t: (ZERO, -_angle(t)))
    gear_wheel(pin, (ax,y,1.34), Z, TEETH, MOD, 0.058, 0.092, 4,
               rim_mat="jacket", face_mat="iron", hub_mat="iron", phase=pi/TEETH)
    pin.cyl("rustic_brass", (ax,y,1.24), (ax,y,1.41), 0.039, 8)
    link = m.part("ValveLink", motion=lambda t: (
        (THROW*sin(_angle(t)), THROW*(1-cos(_angle(t))), 0), 0))
    for dy in (-0.031, 0.031):
        link.beam("steel", (x,y-THROW+dy,1.47), (VALVES[1],y-THROW+dy,1.47), 0.024, 0.04)
    for x in VALVES:
        link.ring("iron", (x,y-THROW,1.44), (x,y-THROW,1.50), 0.069, 0.038, 8)

    # The flame roots stay inside the bore. Emission follows the working
    # state, with no visible cone of cold fire projecting above the crown.
    fx, fy = FLARE
    for i in range(3):
        a = tau*i/3
        x,y = fx+0.065*cos(a), fy+0.065*sin(a)
        def flicker(t, phase=a):
            h = 0.039*sin(5*tau*t+phase) + 0.021*sin(9*tau*t-phase)
            return (0,0,h), 0.10*sin(4*tau*t+phase)
        fire = m.part("Burner"+str(i), (x,y,3.77), (1,0,0), flicker)
        fire.cyl("hot", (x,y,3.68), (x,y,3.90), 0.078, 7, r2=0.014)


def build(profile="zenith"):
    m = Model("oil-refinery", seconds=DURATION)
    _static_plant(m.body, profile)
    _drive(m)
    return m


def validate():
    mesh = check_gear_mesh(TEETH, TEETH, MOD, MOD*TEETH, 1, -1, phase2=pi/TEETH)
    gap = VALVES[1] - VALVES[0]
    for i in range(161):
        a = _angle(i/160)
        pins = [(x+THROW*sin(a), VALVE_Y-THROW*cos(a)) for x in VALVES]
        assert abs(dist(*pins)-gap) < 1e-9
    return {"min_tooth_gap": mesh["min_tooth_gap"], "link_length": gap,
            "valve_sweep": _angle(0.5), "flare_top_z": 3.98}
