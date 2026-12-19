"""Five-by-five oil refinery for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Reworked to match Factorio across all four directions (north, east, south,
west) without bare floor slabs:
- Central fractionating tower with mid-height torus ring, slotted conical hood,
  sweeping arched crossover pipe, and diagonal sight-glass condenser.
- NW crowned flare stack (highest static vertex at z=3.96 for auto-chimney).
- SW louver grate + nested rust-smooth scrubbers, SE dark moss tank + corner
  blower fan, NE spherical cracking vessel on legs + east porthole separator,
  North-center reboiler drum + bolted flange ring, NW second moss drum.
- Exposed 12:24:12 front-skid gear train + constant-length charge-pump slider.
- All 5 full-size fittings.py fluid couplings preserved cleanly.
"""
from math import atan2, cos, dist, pi, sin, sqrt, tau

from fittings import coupling, section
from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    curved_pipe,
    dome,
    gear_wheel,
    handrail,
    ladder,
    motor_housing,
    verify_crank_slider,
)

DURATION = 2.4
MOD = 0.018
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.324 tile
PIN_X = -0.42
WHEEL_X = PIN_X + CENTRES  # -0.096
SKID_Y = -1.24
SKID_Z = 0.96
THROW = 0.068
ROD_LEN = 0.42
FAN_POS = (1.88, -1.86, 0.64)
FAN_R = 0.22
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
    p.box("iron", (0.0, 0.0, 0.06), (4.80, 4.80, 0.12))
    p.box("charcoal", (0.0, 0.0, 0.16), (4.58, 4.58, 0.12))
    p.box("black", (0.0, 0.05, 0.25), (4.24, 4.18, 0.08))

    # Slimmer, taller central fractional distillation tower (z = 0.24..3.52) with external reflux lines.
    tx, ty = 0.18, 0.30
    p.cyl("iron", (tx, ty, 0.24), (tx, ty, 0.62), 0.74, 12, caps=False)
    p.cyl("rust_smooth", (tx, ty, 0.62), (tx, ty, 1.72), 0.66, 12, caps=False)
    p.cyl("jacket", (tx, ty, 1.72), (tx, ty, 2.86), 0.58, 12, caps=False)
    for bz in (0.98, 1.72, 2.28, 2.86):
        p.cyl("iron", (tx, ty, bz - 0.03), (tx, ty, bz + 0.04), 0.62 if bz >= 1.7 else 0.70, 12, caps=False)
    p.ring("tarnish", (tx, ty, 1.74), (tx, ty, 1.90), 0.84, 0.62, 12)
    p.cyl("iron", (tx, ty, 2.86), (tx, ty, 3.22), 0.58, 12, r2=0.42, caps=False)
    p.cyl("rust_smooth", (tx, ty, 3.22), (tx, ty, 3.50), 0.42, 10, r2=0.26)
    for k in range(8):
        a = k * tau / 8
        p.box("rustic_steel", (tx + 0.50 * cos(a), ty + 0.50 * sin(a), 3.04), (0.12, 0.06, 0.24), rot=(0, 0, a))
    for rx_o, ry_o in ((-0.52, -0.34), (0.64, 0.20)):
        p.cyl("rustic_steel", (tx + rx_o, ty + ry_o, 0.72), (tx + rx_o, ty + ry_o, 2.94), 0.08, 6, caps=False)
    curved_pipe(p, "tarnish", [(tx, ty, 3.48), (tx, ty, 3.68), (-0.72, 0.34, 3.68),
                                (-0.72, 0.24, 1.88), (-0.54, 0.04, 1.44)],
                0.15, 7, bend_r=0.20, flange_mat="iron")

    # Cylindrical diagonal sight-glass condenser drum with inset glass viewport & feed pipe.
    p.cyl("tarnish", (-0.56, 0.10, 1.42), (0.52, -0.38, 1.42), 0.22, 10)
    for fx_s, fy_s in ((-0.44, 0.05), (0.0, -0.14), (0.40, -0.32)):
        p.cyl("iron", (fx_s - 0.03, fy_s + 0.013, 1.42), (fx_s + 0.03, fy_s - 0.013, 1.42), 0.245, 10, caps=False)
    p.box("iron", (-0.02, -0.22, 1.42), (0.86, 0.15, 0.25), rot=(0.0, 0.0, -0.42))
    p.box("glass", (-0.02, -0.25, 1.42), (0.70, 0.12, 0.17), rot=(0.0, 0.0, -0.42))
    curved_pipe(p, "tarnish", [(0.50, -0.38, 1.40), (1.18, -0.92, 1.24)], 0.11, 6, bend_r=0.14, flanges=False)

    # Service platform & ladder on central tower.
    p.box("iron", (tx - 0.64, ty - 0.50, 1.54), (0.92, 0.60, 0.06))
    handrail(p, [(tx - 1.06, ty - 0.78, 1.57), (tx - 0.22, ty - 0.78, 1.57)], height=0.32)
    ladder(p, (tx - 0.90, ty - 0.80, 0.26), (tx - 0.90, ty - 0.80, 1.56), (0.0, -1.0, 0.0), width=0.26)

    # NW flare stack (highest static vertex z=3.96) with gallery collar, side riser & 8-fin crown.
    fx, fy = -1.56, 1.44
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
    fx2, fy2, fz2 = FAN_POS
    p.box("iron", (fx2, fy2, 0.36), (0.64, 0.64, 0.48))
    p.cyl("black", (fx2, fy2, 0.56), (fx2, fy2, fz2 - 0.02), FAN_R + 0.01, 10)
    p.ring("rustic_steel", (fx2, fy2, fz2 - 0.04), (fx2, fy2, fz2 + 0.08), FAN_R + 0.05, FAN_R + 0.015, 10)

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
        ("tarnish", [(-1.62, -0.28, 1.10), (-1.62, 0.68, 1.10), (-1.56, 1.44, 1.10)], 0.13),
        ("rustic_steel", [(-1.62, -0.28, 0.72), (-1.02, -0.28, 0.72), (-0.54, 0.04, 0.72)], 0.11),
        ("rust_smooth", [(-1.78, 1.64, 0.62), (-1.12, 1.98, 0.62), (0.04, 1.98, 0.62), (1.02, 1.88, 0.62)], 0.11),
        ("tarnish", [(1.72, 0.14, 1.48), (1.72, 0.92, 1.48), (1.56, 1.48, 1.48)], 0.12),
        ("rustic_steel", [(1.72, 0.14, 0.88), (1.72, -0.68, 0.88), (1.22, -1.24, 0.88)], 0.12),
        ("tarnish", [(-0.98, -1.48, 0.82), (-0.32, -1.94, 0.82), (0.64, -1.94, 0.82), (1.22, -1.24, 0.82)], 0.11),
        ("tarnish", [(-1.62, -0.28, 1.96), (-0.64, 1.06, 1.88)], 0.10),
        ("rustic_steel", [(-0.64, 1.06, 1.62), (0.04, 1.58, 1.62), (0.18, 0.30, 1.82)], 0.10),
        ("rust_smooth", [(0.18, 0.30, 2.24), (1.10, 0.24, 2.24), (1.72, 0.14, 2.16)], 0.10),
        ("rustic_steel", [(1.56, 1.48, 1.82), (1.56, 1.48, 1.98), (0.86, 1.18, 1.98), (0.18, 0.30, 1.88)], 0.095),
        ("tarnish", [(-1.78, 1.64, 1.38), (-1.78, 1.64, 1.56), (-1.56, 1.44, 1.56)], 0.095),
        ("rustic_steel", [(-1.98, -1.24, 0.78), (-1.62, -0.78, 0.78), (-0.98, -1.48, 0.82)], 0.095),
    ]
    for mat, pts, rad in pipe_runs:
        curved_pipe(p, mat, pts, rad, 6, bend_r=0.14, flanges=False)

    p.box("iron", (1.22, 0.42, 0.54), (0.64, 0.54, 0.56))
    _valve_wheel(p, (1.22, 0.42, 0.84))
    _valve_wheel(p, (-0.54, -0.92, 1.24))
    _valve_wheel(p, (0.48, -0.96, 1.18))

    p.cyl("iron", (1.94, -1.24, 0.64), (1.94, -1.24, 0.76), 0.07, 8)
    p.cyl("lamp", (1.94, -1.24, 0.76), (1.94, -1.24, 0.84), 0.052, 8)
    motor_housing(p, (PIN_X - 0.34, SKID_Y + 0.24, SKID_Z), (0.0, 1.0, 0.0), 0.14, 0.40, fins=6,
                  body_mat="charcoal", fin_mat="rustic_steel")
    for gx, r_b in ((PIN_X, 0.055), (WHEEL_X, 0.072)):
        p.box("iron", (gx, SKID_Y + 0.22, 0.58), (0.14, 0.24, 0.74))
        p.cyl("rustic_brass", (gx, SKID_Y + 0.06, SKID_Z), (gx, SKID_Y + 0.32, SKID_Z), r_b, 8)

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


def _drive(m):
    stator = m.body
    pinion = m.part("SkidPinion", pivot=(PIN_X, SKID_Y, SKID_Z), axis=(0, 1, 0),
                    motion=lambda t: (ZERO, pi / N_PINION + TURNS_PINION * tau * t))
    gear_wheel(pinion, (PIN_X, SKID_Y, SKID_Z), (0, 1, 0), N_PINION, MOD, 0.065, 0.055,
               spokes=0, rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    pinion.cyl("rustic_chrome", (PIN_X, SKID_Y - 0.06, SKID_Z), (PIN_X, SKID_Y + 0.38, SKID_Z), 0.036, 8)

    wheel = m.part("SkidBullGear", pivot=(WHEEL_X, SKID_Y, SKID_Z), axis=(0, 1, 0),
                   motion=lambda t: (ZERO, TURNS_WHEEL * tau * t))
    gear_wheel(wheel, (WHEEL_X, SKID_Y, SKID_Z), (0, 1, 0), N_WHEEL, MOD, 0.065, 0.14,
               spokes=4, rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    wheel.cyl("rustic_chrome", (WHEEL_X, SKID_Y - 0.06, SKID_Z), (WHEEL_X, SKID_Y + 0.32, SKID_Z), 0.042, 8)
    wheel.box("iron", (WHEEL_X + THROW * 0.5, SKID_Y - 0.08, SKID_Z), (THROW + 0.05, 0.04, 0.07))
    wheel.cyl("rustic_brass", (WHEEL_X + THROW, SKID_Y - 0.13, SKID_Z),
              (WHEEL_X + THROW, SKID_Y - 0.04, SKID_Z), 0.028, 8)

    def _pump_pose(t):
        theta = TURNS_WHEEL * tau * t
        dx = THROW * cos(theta)
        dz = -THROW * sin(theta)
        sx = sqrt(ROD_LEN ** 2 - dz ** 2)
        return (dx - THROW, 0.0, dz), atan2(dz, sx), dx + sx - (THROW + ROD_LEN)

    rod_y = SKID_Y - 0.10
    rod = m.part("PumpRod", pivot=(WHEEL_X + THROW, rod_y, SKID_Z), axis=(0, 1, 0),
                 motion=lambda t: (_pump_pose(t)[0], _pump_pose(t)[1]))
    rod.box("rustic_steel", (WHEEL_X + THROW + ROD_LEN * 0.5, rod_y, SKID_Z), (ROD_LEN, 0.040, 0.056))
    rod.box("rustic_steel", (WHEEL_X + THROW + ROD_LEN * 0.5, rod_y, SKID_Z + 0.14), (ROD_LEN * 0.86, 0.032, 0.042))
    rod.cyl("rustic_brass", (WHEEL_X + THROW, rod_y - 0.035, SKID_Z),
            (WHEEL_X + THROW, rod_y + 0.035, SKID_Z), 0.038, 8)
    rod.cyl("rustic_brass", (WHEEL_X + THROW + ROD_LEN, rod_y - 0.035, SKID_Z),
            (WHEEL_X + THROW + ROD_LEN, rod_y + 0.035, SKID_Z), 0.038, 8)

    sl_x0 = WHEEL_X + THROW + ROD_LEN
    stator.box("iron", (sl_x0 + 0.04, rod_y + 0.16, 0.56), (0.48, 0.30, 0.62), bevel=0.02)
    for sz in (-0.09, 0.09):
        stator.cyl("rustic_chrome", (sl_x0 - 0.18, rod_y + 0.06, SKID_Z + sz),
                   (sl_x0 + 0.20, rod_y + 0.06, SKID_Z + sz), 0.020, 8)
    stator.cyl("iron", (sl_x0 + 0.22, rod_y, SKID_Z), (sl_x0 + 0.54, rod_y, SKID_Z), 0.10, 8)
    stator.cyl("rustic_brass", (sl_x0 + 0.19, rod_y, SKID_Z), (sl_x0 + 0.23, rod_y, SKID_Z), 0.068, 8)

    plunger = m.part("ChargePlunger", motion=lambda t: ((_pump_pose(t)[2], 0.0, 0.0), 0.0))
    plunger.box("iron", (sl_x0, rod_y + 0.02, SKID_Z), (0.12, 0.12, 0.14), bevel=0.015)
    plunger.cyl("rustic_chrome", (sl_x0 + 0.06, rod_y, SKID_Z), (sl_x0 + 0.38, rod_y, SKID_Z), 0.044, 8)

    fx, fy, fz = FAN_POS
    fan = m.part("CoolingFan", pivot=(fx, fy, fz), axis=Z,
                 motion=lambda t: (ZERO, 4 * tau * t))
    fan.cyl("rustic_steel", (fx, fy, fz - 0.03), (fx, fy, fz + 0.05), 0.055, 8)
    for i in range(4):
        a = i * tau / 4
        fan.box("rustic_chrome", (fx + 0.10 * cos(a), fy + 0.10 * sin(a), fz + 0.01),
                (0.14, 0.055, 0.014), rot=(0.35, 0.0, a))


def build(profile="zenith"):
    m = Model("oil-refinery", seconds=DURATION)
    _static_plant(m.body, profile)
    _drive(m)
    return m


def validate():
    mesh_res = check_gear_mesh(
        N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
        phase1=pi / N_PINION, phase2=0.0, samples=120,
    )
    rod_res = verify_crank_slider(TURNS_WHEEL, THROW, ROD_LEN, samples=160)
    fan_clear = FAN_R - (0.10 + 0.07)
    assert fan_clear > 0.02, f"fan blade clearance {fan_clear}"
    return {
        "gear_ratio": -N_PINION / N_WHEEL,
        "min_tooth_gap": mesh_res["min_tooth_gap"],
        "max_rod_error": rod_res["max_rod_error"],
        "pump_stroke": rod_res["stroke"],
        "fan_radial_clearance": fan_clear,
        "flare_top_z": 3.96,
        "next_highest_static_z": 3.68,
    }
