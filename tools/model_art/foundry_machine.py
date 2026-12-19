"""Vulcanus 5x5 Foundry for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Matches Factorio's circular terracotta plinth, central tapering blast-furnace
stack with twin overhead hot-blast crossover ducts & ore hopper, NE caged
verdigris tower, west molten casting hearth with reciprocating cast-plate
shuttle, SW vent drum + corrugated hose, twin front cream crucibles, and SE
tilting molten-metal pouring ladle driven by a meshing 12:24 sector gear train.
"""
from math import cos, pi, sin, tau

from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    corrugated_hose,
    curved_pipe,
    dome,
    gear_wheel,
    motor_housing,
    truss_cage,
)

DURATION = 6.0
MOD = 0.028
N_PIN, N_WHL = 12, 24
CENTRES = 0.5 * MOD * (N_PIN + N_WHL)  # 0.504
LADLE_PIVOT = (0.98, -1.52, 1.24)
PIN_POS = (1.68, -1.86, 0.72)
WHL_POS = (1.68, -1.86 + CENTRES, 0.72)
ZERO = (0.0, 0.0, 0.0)


def _static_foundry(p):
    # Circular terracotta plinth with heavy faceted cast-iron buttress fins & dark deck.
    p.cyl("iron", (0.0, 0.06, 0.0), (0.0, 0.06, 0.16), 2.46, 24)
    p.cyl("rustic_terracotta", (0.0, 0.06, 0.16), (0.0, 0.06, 0.62), 2.40, 24)
    p.cyl("charcoal", (0.0, 0.06, 0.58), (0.0, 0.06, 0.65), 2.18, 24)
    for i in range(17):
        a = pi * (1.00 + 1.00 * i / 16)
        rx, ry = 2.27 * cos(a), 0.06 + 2.27 * sin(a)
        p.box("rustic_terracotta", (rx, ry, 0.73), (0.50, 0.28, 0.24), rot=(0, 0, a + pi * 0.5))
        p.box("iron", (rx * 1.035, ry * 1.035, 0.44), (0.20, 0.18, 0.54), rot=(0, 0, a + pi * 0.5))
    # Rear perimeter machinery & pipe manifolds.
    for a_deg in (24, 58, 96, 132, 160):
        a = a_deg * pi / 180
        rx, ry = 2.20 * cos(a), 0.06 + 2.20 * sin(a)
        p.box("iron", (rx, ry, 0.52), (0.54, 0.30, 0.56), bevel=0.02, rot=(0, 0, a + pi * 0.5))
    # Squared SE ladle bay + recessed louvers.
    p.box("rustic_terracotta", (1.48, -1.62, 0.38), (1.68, 1.24, 0.76), bevel=0.04)
    p.box("iron", (2.34, -1.62, 0.40), (0.08, 0.64, 0.44))
    p.box("grille", (2.38, -1.62, 0.40), (0.03, 0.50, 0.32))

    # Tall two-stage blast-furnace stack (z = 0.62..3.04) + iron ribs + bustle pipe + tuyere downcomers.
    tx, ty = 0.06, 0.08
    p.cyl("iron", (tx, ty, 0.62), (tx, ty, 0.86), 0.94, 18)
    p.cyl("rustic_terracotta", (tx, ty, 0.86), (tx, ty, 2.18), 0.88, 18, r2=0.72, caps=False)
    p.cyl("iron", (tx, ty, 2.14), (tx, ty, 2.32), 0.76, 18)
    p.cyl("rustic_terracotta", (tx, ty, 2.32), (tx, ty, 3.04), 0.71, 18, r2=0.56)
    for k in range(8):
        a = k * tau / 8 + 0.25
        p.beam("iron", (tx + 0.86 * cos(a), ty + 0.86 * sin(a), 0.86),
               (tx + 0.71 * cos(a), ty + 0.71 * sin(a), 2.16), 0.065, 0.075)
        p.beam("iron", (tx + 0.70 * cos(a), ty + 0.70 * sin(a), 2.32),
               (tx + 0.56 * cos(a), ty + 0.56 * sin(a), 3.02), 0.055, 0.065)
    for z, r_b in ((1.22, 0.84), (1.72, 0.79), (2.68, 0.66)):
        p.cyl("iron", (tx, ty, z - 0.03), (tx, ty, z + 0.035), r_b, 18, caps=False)
    # Hot-blast bustle pipe ring + 4 tuyere blowpipes plunging into lower belly.
    bustle = [(tx + 0.86 * cos(i * tau / 14), ty + 0.86 * sin(i * tau / 14), 2.36) for i in range(15)]
    p.pipe("tarnish", bustle, 0.11, 7)
    for a_deg in (-125, -45, 35, 145):
        a = a_deg * pi / 180
        curved_pipe(p, "tarnish",
                    [(tx + 0.86 * cos(a), ty + 0.86 * sin(a), 2.36),
                     (tx + 0.84 * cos(a), ty + 0.84 * sin(a), 1.88),
                     (tx + 0.68 * cos(a), ty + 0.68 * sin(a), 1.72)],
                    0.075, 6, bend_r=0.10, flanges=False)
    # Front-base molten slag tap slit.
    p.box("black", (tx - 0.10, ty - 0.78, 1.24), (0.56, 0.24, 0.28), bevel=0.02)
    p.box("molten", (tx - 0.10, ty - 0.80, 1.24), (0.40, 0.12, 0.14))

    # Top open steel-framed ore skip-hoist cradle + twin tall vent stacks (z=3.88) + A-frame truss.
    p.box("rustic_terracotta", (0.36, 0.56, 2.98), (0.98, 1.04, 0.42), bevel=0.03, rot=(0.14, 0.0, 0.0))
    p.box("charcoal", (0.36, 0.54, 3.16), (0.78, 0.82, 0.14), rot=(0.14, 0.0, 0.0))
    for ox, oy, oz, orad in ((0.18, 0.42, 3.24, 0.14), (0.46, 0.58, 3.26, 0.16),
                              (0.62, 0.36, 3.21, 0.13), (0.28, 0.74, 3.24, 0.14)):
        dome(p, "rust_smooth", (ox, oy, oz - 0.04), orad, orad * 0.85, segs=8, rings=2)
    # Flanking tall vertical cylindrical vent towers & upper horizontal crossover drum.
    for vx, vy, top_z in ((-0.26, 0.88, 3.88), (0.96, 0.84, 3.74)):
        p.cyl("iron", (vx, vy, 2.28), (vx, vy, top_z - 0.24), 0.20, 10)
        p.cyl("tarnish", (vx, vy, top_z - 0.24), (vx, vy, top_z), 0.22, 10, r2=0.17)
        p.ring("iron", (vx, vy, top_z - 0.04), (vx, vy, top_z + 0.04), 0.24, 0.14, 10)
    p.cyl("charcoal", (-0.18, 0.86, 3.44), (0.90, 0.86, 3.44), 0.24, 12)
    for rx in (0.04, 0.68):
        p.cyl("tarnish", (rx - 0.12, 0.86, 3.44), (rx + 0.12, 0.86, 3.44), 0.252, 12, caps=False)
    for rx in (-0.08, 0.36, 0.80):
        p.cyl("iron", (rx - 0.03, 0.86, 3.44), (rx + 0.03, 0.86, 3.44), 0.268, 12, caps=False)
    curved_pipe(p, "tarnish", [(tx - 0.36, ty - 0.18, 2.98), (tx - 0.36, ty - 0.04, 3.44), (-0.12, 0.86, 3.44)],
                0.13, 8, bend_r=0.16, flange_mat="iron")
    curved_pipe(p, "tarnish", [(tx + 0.36, ty - 0.12, 2.98), (tx + 0.48, ty + 0.18, 3.44), (0.82, 0.86, 3.44)],
                0.12, 8, bend_r=0.16, flange_mat="iron")
    for sx in (-0.34, 0.94):
        p.beam("rustic_steel", (sx, 0.04, 2.86), (sx, 0.86, 3.74), 0.055, 0.055)
        p.beam("iron", (sx, 1.18, 2.68), (sx, 0.86, 3.74), 0.05, 0.05)
    p.beam("iron", (-0.38, 0.86, 3.74), (0.98, 0.86, 3.74), 0.055, 0.055)
    curved_pipe(p, "rustic_copper", [(-0.08, 0.86, 3.68), (-0.08, 0.86, 3.82), (0.84, 0.86, 3.82), (0.84, 0.86, 3.68)],
                0.04, 6, bend_r=0.06, flanges=False)

    # NE caged verdigris cylinder + East tarnish separator + stepped green housings + piping.
    p.cyl("verdigris", (1.60, 1.44, 0.64), (1.60, 1.44, 2.48), 0.48, 14)
    dome(p, "iron", (1.60, 1.44, 2.48), 0.46, 0.28, segs=14, rings=2)
    p.cyl("iron", (1.60, 1.44, 2.72), (1.60, 1.44, 2.94), 0.14, 10)
    truss_cage(p, "iron", (1.60, 1.44), 0.54, 0.70, 2.58, posts=6, rings=3)

    p.cyl("tarnish", (1.72, 0.04, 0.64), (1.72, 0.04, 1.84), 0.36, 12)
    for rz in (1.02, 1.46, 1.82):
        p.cyl("iron", (1.72, 0.04, rz - 0.03), (1.72, 0.04, rz + 0.04), 0.385, 12, caps=False)
    dome(p, "tarnish", (1.72, 0.04, 1.84), 0.36, 0.22, segs=12, rings=2)
    p.box("verdigris", (1.62, -0.60, 0.94), (1.24, 0.76, 0.66), bevel=0.03)
    p.box("verdigris", (0.62, 1.72, 0.92), (0.98, 0.90, 0.76), bevel=0.03)
    for bx in (0.94, 1.26, 1.58):
        p.beam("iron", (bx, -0.22, 0.64), (bx - 0.36, -0.10, 1.50), 0.11, 0.15)
    curved_pipe(p, "tarnish", [(1.60, 1.44, 2.42), (1.06, 1.18, 2.42), (0.72, 0.86, 2.86)],
                0.11, 8, bend_r=0.14, flange_mat="iron")
    curved_pipe(p, "rustic_copper", [(1.52, 0.04, 1.74), (1.14, 0.04, 1.74), (0.86, 0.08, 1.98)],
                0.06, 6, bend_r=0.08, flanges=False)

    # West rounded cupola oven + slanted cream side awning + diagonal hearth chute & SW green fairing.
    p.box("verdigris", (-1.68, 0.34, 0.54), (1.24, 1.70, 0.62), bevel=0.04)
    p.cyl("rustic_terracotta", (-1.64, 1.04, 0.84), (-1.64, 1.04, 1.72), 0.58, 14)
    dome(p, "rustic_terracotta", (-1.64, 1.04, 1.72), 0.58, 0.28, segs=14, rings=2)
    for cz in (1.18, 1.56):
        p.cyl("iron", (-1.64, 1.04, cz - 0.03), (-1.64, 1.04, cz + 0.03), 0.61, 14, caps=False)
    for ex_w, ey_w in ((-1.86, 1.24), (-1.40, 1.24)):
        p.cyl("iron", (ex_w, ey_w, 1.78), (ex_w, ey_w, 2.34), 0.12, 8)
    # Iconic slanted cream side awning overhanging west edge + perforated glowing hearth visor.
    p.box("rustic_enamel", (-2.24, 0.64, 1.38), (0.36, 0.92, 0.10), rot=(0.0, -0.56, 0.0))
    p.box("rustic_terracotta", (-1.64, 0.54, 1.64), (1.02, 0.42, 0.30), rot=(0.38, 0.0, 0.0))
    p.box("black", (-1.64, 0.50, 1.14), (0.84, 0.22, 0.38))
    p.box("molten", (-1.64, 0.48, 1.14), (0.74, 0.14, 0.30))
    for kx in (-1.90, -1.72, -1.54, -1.36):
        p.cyl("molten", (kx, 0.44, 1.60), (kx, 0.44, 1.70), 0.035, 6)
    curved_pipe(p, "tarnish", [(-1.32, 1.08, 1.94), (-0.98, 0.90, 2.12), (-0.28, 0.36, 1.92)],
                0.14, 8, bend_r=0.16, flange_mat="iron")
    corrugated_hose(p, "iron", [(-1.72, -0.32, 0.86), (-1.10, -0.44, 1.06), (-0.64, -0.22, 1.06)],
                    0.11, segs=6, ring_step=0.12, rib_mat="rustic_steel")
    # Rounded SW green hydraulic fairing next to molten casting bed.
    p.cyl("verdigris", (-1.94, -0.82, 0.72), (-1.40, -0.82, 0.72), 0.34, 12)
    p.box("iron", (-1.68, -0.82, 0.54), (0.64, 0.70, 0.44))
    # West plate-slide rails & molten pouring trench.
    p.box("black", (-1.50, -0.05, 0.86), (0.78, 0.96, 0.06))
    p.box("molten", (-1.50, -0.05, 0.90), (0.56, 0.74, 0.035))
    for rx in (-1.84, -1.16):
        p.beam("rustic_steel", (rx, 0.48, 0.94), (rx, -0.60, 0.94), 0.06, 0.06)

    # SW round perforated vent drum + fat corrugated hose connecting to front crucible.
    p.cyl("rust_smooth", (-1.70, -1.68, 0.22), (-1.70, -1.68, 0.76), 0.62, 14)
    p.cyl("tarnish", (-1.70, -1.68, 0.76), (-1.70, -1.68, 0.84), 0.56, 14)
    for k in range(5):
        a = k * tau / 5
        p.cyl("charcoal", (-1.70 + 0.28 * cos(a), -1.68 + 0.28 * sin(a), 0.83),
              (-1.70 + 0.28 * cos(a), -1.68 + 0.28 * sin(a), 0.86), 0.07, 8)
    corrugated_hose(p, "iron", [(-1.42, -1.86, 0.56), (-1.18, -2.02, 0.62), (-0.96, -1.88, 0.84)],
                    0.12, segs=6, ring_step=0.11, rib_mat="rustic_steel")

    # Angled twin front weathered-cream crucibles with bevelled rims & slag/molten pools.
    for cx, yaw, molten_pool in ((-0.88, -0.14, False), (0.04, 0.14, True)):
        p.box("rustic_enamel", (cx, -1.72, 0.88), (0.64, 0.76, 0.54), bevel=0.05, rot=(0, 0, yaw))
        p.box("iron", (cx, -1.72, 1.14), (0.52, 0.56, 0.08), rot=(0, 0, yaw))
        p.cyl("molten" if molten_pool else "charcoal", (cx, -1.72, 1.14), (cx, -1.72, 1.21), 0.19, 12)
        p.box("grille", (cx, -2.10, 0.84), (0.40, 0.03, 0.26), rot=(0, 0, yaw))

    # SE motor + curved iron yoke pedestals supporting canted tilting ladle N/S trunnions.
    motor_housing(p, (PIN_POS[0], PIN_POS[1] - 0.34, PIN_POS[2]), (0.0, 1.0, 0.0), 0.15, 0.38, fins=8,
                  body_mat="charcoal", fin_mat="rustic_steel")
    p.box("iron", (LADLE_PIVOT[0], LADLE_PIVOT[1] + 0.50, 0.98), (0.28, 0.16, 0.58), bevel=0.02)
    p.box("iron", (LADLE_PIVOT[0], LADLE_PIVOT[1] - 0.50, 0.98), (0.28, 0.16, 0.58), bevel=0.02)


def _moving_foundry(m):
    # Pre-canted steel pouring ladle on front-east trunnions + extended molten pouring trough.
    ladle = m.part("PourLadle", pivot=LADLE_PIVOT, axis=(0, 1, 0),
                   motion=lambda t: (ZERO, -0.46 * (0.5 - 0.5 * cos(tau * t))))
    lx, ly, lz = LADLE_PIVOT
    ladle.cyl("iron", (lx + 0.08, ly, lz - 0.14), (lx - 0.06, ly, lz + 0.52), 0.44, 14)
    ladle.cyl("rustic_steel", (lx + 0.02, ly, lz + 0.16), (lx - 0.01, ly, lz + 0.24), 0.47, 14)
    ladle.ring("iron", (lx - 0.05, ly, lz + 0.50), (lx - 0.07, ly, lz + 0.60), 0.48, 0.38, 14)
    ladle.cyl("molten", (lx - 0.05, ly, lz + 0.50), (lx - 0.07, ly, lz + 0.58), 0.38, 14)
    # Iconic V-trough pouring spout & glowing molten stream arc overhanging right crucible.
    ladle.box("rustic_steel", (lx - 0.54, ly - 0.06, lz + 0.44), (0.42, 0.28, 0.14), bevel=0.02, rot=(0, -0.22, 0))
    ladle.box("molten", (lx - 0.58, ly - 0.06, lz + 0.50), (0.38, 0.16, 0.06), rot=(0, -0.22, 0))
    ladle.beam("molten", (lx - 0.72, ly - 0.06, lz + 0.48), (lx - 0.88, ly - 0.16, lz + 0.08), 0.10, 0.07)
    # Yellow N/S trunnion bail arms & cross axle along Y.
    ladle.cyl("rustic_steel", (lx, ly - 0.54, lz), (lx, ly + 0.54, lz), 0.07, 8)
    for sy in (-1, 1):
        ladle.beam("rustic_yellow", (lx, ly + sy * 0.48, lz), (lx, ly + sy * 0.48, lz - 0.26), 0.10, 0.08)

    # Meshing 12:24 gear drive on SE ladle bay (continuous 1: -2 turn cycle driving hearth feed).
    pin = m.part("FoundryPinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PIN - 2 * tau * t))
    gear_wheel(pin, PIN_POS, Z, N_PIN, MOD, 0.07, 0.065, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    pin.cyl("rustic_chrome", (PIN_POS[0], PIN_POS[1], PIN_POS[2] - 0.06),
            (PIN_POS[0], PIN_POS[1], PIN_POS[2] + 0.10), 0.04, 8)

    whl = m.part("FoundryBullGear", pivot=WHL_POS, axis=Z,
                 motion=lambda t: (ZERO, tau * t))
    gear_wheel(whl, WHL_POS, Z, N_WHL, MOD, 0.07, 0.18, spokes=6,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    whl.cyl("rustic_chrome", (WHL_POS[0], WHL_POS[1], WHL_POS[2] - 0.06),
            (WHL_POS[0], WHL_POS[1], WHL_POS[2] + 0.12), 0.048, 8)

    # West reciprocating cast-metal plate shuttle along steel hearth rails (2 cycles per loop).
    plate = m.part("CastPlate",
                   motion=lambda t: ((0.0, -0.52 * (0.5 - 0.5 * cos(2 * tau * t)), 0.0), 0.0))
    plate.box("rustic_terracotta", (-1.52, 0.22, 0.96), (0.54, 0.56, 0.08), bevel=0.02)
    plate.box("rustic_steel", (-1.52, 0.22, 1.01), (0.42, 0.42, 0.03))


def build():
    m = Model("foundry", seconds=DURATION)
    _static_foundry(m.body)
    _moving_foundry(m)
    return m


def validate():
    mesh_res = check_gear_mesh(
        N_PIN, N_WHL, MOD, CENTRES, -2, 1, phase1=pi / N_PIN, phase2=0.0, samples=120
    )
    return {
        "gear_ratio": -N_PIN / N_WHL,
        "min_tooth_gap": mesh_res["min_tooth_gap"],
        "ladle_tilt_rad": 0.46,
        "plate_stroke_tiles": 0.52,
    }
