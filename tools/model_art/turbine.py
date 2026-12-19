"""Steam turbine for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south (3x5 tile footprint).
Follows Factorio 2.1 HR steam-turbine-V / steam-turbine-H silhouettes:
- Exact Zenith fluid ports at North (0, +2.5) and South (0, -2.5).
- North massive dark stator drum + wide pale-cream/grey intake cowl ring enclosing a
  20-blade pitched rotor fan (`TurbineFan`) with radial blade-tip clearance.
- Midsection pale weathered stator casing flanked by fat corrugated copper cooling
  manifolds on both sides, dark East finned junction cabinet, and governor gear drive.
- South 3-stage stepped concentric turbine expansion cones funneling into the exhaust barrel.
"""
from math import cos, pi, sin, tau

from fittings import coupling
from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    corrugated_hose,
    curved_pipe,
    dome,
    gear_wheel,
)

DURATION = 2.0
MOD = 0.016
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.288 tile
FAN_CENTER = (0.04, 0.84, 2.06)
FAN_INNER_WALL_R = 0.86
FAN_TIP_R = 0.78
ZERO = (0.0, 0.0, 0.0)


def _stator_and_housings(p, profile):
    # Exact 2 opposed Zenith ports at (0, +2.5) N and (0, -2.5) S.
    coupling(p, (0.0, 2.5), (0, 1), profile, horizontal=True)
    coupling(p, (0.0, -2.5), (0, -1), profile, horizontal=True)

    # Heavy ground frame skids & base cradle across the 3x5 footprint (x in [-1.22..1.22], y in [-2.35..2.35]).
    p.box("iron", (0.0, -0.05, 0.14), (2.06, 4.22, 0.28))
    p.box("charcoal", (0.0, -0.10, 0.34), (1.76, 3.68, 0.24))
    for sy in (-1.75, -0.85, 0.05, 0.95, 1.85):
        p.box("rustic_steel", (0.0, sy, 0.22), (2.22, 0.24, 0.18))

    # NORTH SECTION: tall weathered stator drum + pale cream intake cowl ring + North exhaust elbow.
    fx, fy, _ = FAN_CENTER
    p.cyl("tarnish", (fx, fy, 0.28), (fx, fy, 1.88), 1.04, 20)
    p.cyl("iron", (fx, fy, 0.48), (fx, fy, 0.62), 1.08, 20, caps=False)
    p.cyl("iron", (fx, fy, 1.72), (fx, fy, 1.88), 1.08, 20, caps=False)
    # Pale weathered cream intake shroud ring rising above stator drum (walls at r=0.86..1.10).
    p.ring("rustic_enamel", (fx, fy, 1.86), (fx, fy, 2.24), 1.10, FAN_INNER_WALL_R, 20)
    p.ring("tarnish", (fx, fy, 2.22), (fx, fy, 2.30), 1.12, FAN_INNER_WALL_R + 0.02, 20)
    p.ring("iron", (fx, fy, 1.84), (fx, fy, 1.94), 1.12, FAN_INNER_WALL_R, 20)
    # Deep dark stator plenum floor under the rotor blades.
    p.cyl("black", (fx, fy, 1.82), (fx, fy, 1.90), FAN_INNER_WALL_R + 0.02, 18)
    # North high-pressure steam intake goose-neck cleanly inside y<=2.40 meeting North coupling at (0, 2.5, 0.5).
    curved_pipe(p, "tarnish", [
        (0.0, 2.28, 0.50),
        (0.0, 2.10, 0.58),
        (0.0, 2.02, 1.56),
        (0.0, 1.62, 1.66),
    ], 0.28, n=12, bend_r=0.18, flanges=False)
    # Small radial copper oil-lubrication strut across intake rim matching Factorio's turbine detail.
    p.cyl("rustic_copper", (fx, fy, 2.18), (fx - 0.52, fy - 0.64, 2.26), 0.025, 6)

    # MIDSECTION: pale weathered generator stator body + fat corrugated copper manifolds on West & East.
    p.box("rustic_enamel", (0.0, -0.34, 1.06), (1.72, 1.14, 1.02))
    p.box("tarnish", (0.0, -0.34, 1.58), (1.56, 1.04, 0.24))
    p.box("iron", (0.0, -0.34, 0.52), (1.84, 1.24, 0.22))
    # Ribbed stator frame vertical stiffeners & dark East junction box cabinet.
    for sy in (-0.80, -0.34, 0.12):
        p.box("tarnish", (0.0, sy, 1.06), (1.78, 0.14, 1.08))
    p.box("charcoal", (1.02, -0.44, 0.88), (0.34, 0.66, 0.64))
    for lz in (0.70, 0.88, 1.06):
        p.box("rustic_steel", (1.20, -0.44, lz), (0.04, 0.52, 0.06))

    # Fat twin corrugated copper cooling loops curving out on West and East flanks of midsection.
    for sx in (-1, 1):
        corrugated_hose(p, "rustic_copper", [
            (sx * 0.78, 0.32, 1.48),
            (sx * 1.18, 0.24, 1.38),
            (sx * 1.24, -0.22, 0.96),
            (sx * 0.84, -0.48, 0.96),
        ], 0.12, segs=8, ring_step=0.12, rib_mat="iron")
        corrugated_hose(p, "rustic_copper", [
            (sx * 0.82, -0.10, 1.50),
            (sx * 1.14, -0.32, 1.44),
            (sx * 1.18, -0.68, 1.08),
            (sx * 0.82, -0.82, 1.06),
        ], 0.10, segs=8, ring_step=0.11, rib_mat="rustic_brass")

    # Over-the-shoulder arched steel steam bypass tubes on East & West flanks.
    curved_pipe(p, "rustic_steel", [(1.04, 0.76, 1.12), (1.36, 0.68, 1.56), (1.28, 0.05, 1.88), (0.94, 0.18, 1.92)],
                0.085, n=8, bend_r=0.14, flange_mat="iron")
    curved_pipe(p, "rustic_steel", [(-1.02, 0.66, 1.02), (-1.28, 0.32, 1.48), (-1.18, -0.12, 1.66), (-0.82, -0.08, 1.58)],
                0.075, n=8, bend_r=0.14, flange_mat="iron")

    # SOUTH EXHAUST SECTION: 3 stepped concentric turbine stages tapering smoothly to South port (0,-2.5,0.5).
    steps = (
        (-0.88, -1.24, 1.02, 0.90, 0.98, 0.90),
        (-1.24, -1.62, 0.94, 0.72, 0.80, 0.70),
        (-1.62, -1.96, 0.86, 0.56, 0.64, 0.52),
    )
    for y0, y1, z_c, r0, r_col, r1 in steps:
        p.cyl("tarnish", (0.0, y0, z_c), (0.0, y1, z_c - 0.06), r0, 16, r2=r1)
        p.cyl("iron", (0.0, y0 - 0.02, z_c), (0.0, y0 + 0.06, z_c), r_col, 16, caps=False)
        p.cyl("rustic_steel", (0.0, y0 - 0.18, z_c - 0.03), (0.0, y0 - 0.12, z_c - 0.03), (r0 + r1) * 0.53, 16, caps=False)

    # Final horizontal tapered exhaust barrel meeting South coupling cleanly at (0, -2.5, 0.50).
    p.cyl("tarnish", (0.0, -1.90, 0.76), (0.0, -2.26, 0.54), 0.44, 14, r2=0.36)
    p.cyl("iron", (0.0, -2.20, 0.52), (0.0, -2.35, 0.50), 0.36, 14)


def _rotating_elements(m):
    fx, fy, fz = FAN_CENTER
    # 20-blade pitched intake rotor fan rotating smoothly inside the North cowl ring.
    fan = m.part("TurbineFan", pivot=(fx, fy, fz), axis=Z,
                 motion=lambda t: (ZERO, 2 * tau * t))
    fan.cyl("iron", (fx, fy, fz - 0.12), (fx, fy, fz + 0.14), 0.24, 14)
    dome(fan, "rustic_steel", (fx, fy, fz + 0.14), 0.22, 0.14, segs=14, rings=3)
    for k in range(20):
        a = k * tau / 20
        c, s = cos(a), sin(a)
        p0 = (fx + 0.20 * c, fy + 0.20 * s, fz + 0.02)
        p1 = (fx + FAN_TIP_R * c, fy + FAN_TIP_R * s, fz + 0.08)
        fan.beam("iron" if k % 2 == 0 else "charcoal", p0, p1, 0.12, 0.024,
                 up=(-s * 0.62, c * 0.62, 0.78))

    # Visible West-side governor gear pair & shaft between stator housing and mid cradle.
    pin_c = (-0.98, -0.78, 0.62)
    whl_c = (-0.98, -0.78 + CENTRES, 0.62)
    pin = m.part("TurbinePinion", pivot=pin_c, axis=(-1, 0, 0),
                 motion=lambda t: (ZERO, pi / N_PINION - 2 * tau * t))
    gear_wheel(pin, pin_c, (-1, 0, 0), N_PINION, MOD, 0.06, 0.05, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    whl = m.part("TurbineGear", pivot=whl_c, axis=(-1, 0, 0),
                 motion=lambda t: (ZERO, tau * t))
    gear_wheel(whl, whl_c, (-1, 0, 0), N_WHEEL, MOD, 0.06, 0.15, spokes=4,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")


def build(profile="zenith"):
    m = Model("steam-turbine", seconds=DURATION)
    _stator_and_housings(m.body, profile)
    _rotating_elements(m)
    return m


def validate():
    gear_info = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
                                phase1=pi / N_PINION)
    clearance = FAN_INNER_WALL_R - FAN_TIP_R
    assert clearance >= 0.05, f"turbine fan tip clearance too tight: {clearance}"
    return {"gear_mesh": gear_info, "fan_radial_clearance": clearance}
