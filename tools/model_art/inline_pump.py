"""Inline pump for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south (1x2 tile footprint).
Matches Factorio 2.1 HR pump-{north,east,south,west}.png:
- Exact opposed Zenith fluid ports at North (0, +1.0) and South (0, -1.0).
- Compact heavy cast-iron cradle keeping width <= 0.94 tiles inside 1x2 footprint.
- Twin side-by-side slotted cylinder barrels with top sight windows revealing two
  opposing reciprocating brass/copper pistons (`PumpPistonL`, `PumpPistonR`) driven
  180 degrees out of phase from an observable 10:20 eccentric crank drive.
- Twin fat corrugated copper bypass loops curving into the South manifold.
"""
from math import cos, pi, sin, tau

from fittings import coupling
from forge import Model, Z
from mechanisms import (
    check_gear_mesh,
    corrugated_hose,
    crank_slider,
    gear_wheel,
    verify_crank_slider,
)

DURATION = 1.2
MOD = 0.011
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.198 tile
THROW = 0.11
ROD_LEN = 0.34
ZERO = (0.0, 0.0, 0.0)


def _static_housing(p, profile):
    # Exact opposed 1x2 fluid couplings: North outlet (0, +1.0), South inlet (0, -1.0).
    coupling(p, (0.0, 1.0), (0, 1), profile, horizontal=True)
    coupling(p, (0.0, -1.0), (0, -1), profile, horizontal=True)

    # Heavy dark base rails & manifold saddles (keep total X inside [-0.47..+0.47]).
    p.box("iron", (0.0, 0.0, 0.12), (0.86, 1.72, 0.24))
    p.box("charcoal", (0.0, 0.04, 0.30), (0.78, 1.32, 0.16))
    for sy in (-0.72, 0.72):
        p.cyl("iron", (0.0, sy, 0.50), (0.0, sy + (0.14 if sy > 0 else -0.14), 0.50), 0.34, 14)

    # Central horizontal steel pressure chamber merging into North manifold & side cylinders.
    p.box("tarnish", (0.0, 0.42, 0.48), (0.76, 0.54, 0.44))
    p.box("tarnish", (0.0, -0.58, 0.44), (0.74, 0.36, 0.36))

    # Twin side-by-side slotted cylinder barrels at x = +/-0.21, y in [-0.34..+0.52].
    for sx in (-1, 1):
        cx = sx * 0.21
        p.cyl("iron", (cx, -0.34, 0.62), (cx, 0.52, 0.62), 0.18, 12)
        p.cyl("rustic_steel", (cx, 0.46, 0.62), (cx, 0.58, 0.62), 0.195, 12)
        # Top longitudinal inspection slot revealing reciprocating piston bore.
        p.box("black", (cx, 0.08, 0.76), (0.16, 0.56, 0.14))
        for ry in (-0.28, 0.42):
            p.box("rustic_steel", (cx, ry, 0.78), (0.24, 0.08, 0.10))
        # Twin fat corrugated copper siphon loops curving cleanly down from front of cylinders into South inlet.
        corrugated_hose(p, "rustic_copper", [
            (cx, 0.22, 0.80),
            (cx * 1.12, -0.18, 0.90),
            (cx * 1.16, -0.44, 0.72),
            (cx, -0.56, 0.52),
        ], 0.095, segs=8, ring_step=0.09, rib_mat="iron")
        # Side copper & steel tie lines anchoring barrels into the frame bed.
        p.cyl("rustic_steel", (sx * 0.40, -0.48, 0.38), (sx * 0.40, 0.48, 0.38), 0.032, 6)


def _moving_pistons(m):
    # Opposing brass/copper pistons stroking 180 deg out of phase cleanly inside slotted cylinder bores.
    for tag, sx, phase in (("PumpPistonL", -1, 0.0), ("PumpPistonR", 1, pi)):
        cx = sx * 0.21

        def make_motion(ph):
            def motion(t):
                _, _, slide = crank_slider(t, 1, THROW, ROD_LEN, phase=ph)
                # Shift travel around mid-slot y=0.08 with +-0.11 tile clear travel inside [-0.20..+0.36].
                return (0.0, slide + THROW, 0.0), 0.0
            return motion

        part = m.part(tag, pivot=(cx, 0.08, 0.76), axis=Y_AXIS, motion=make_motion(phase))
        part.cyl("rustic_brass", (cx, -0.06, 0.76), (cx, 0.16, 0.76), 0.072, 10)
        part.cyl("rustic_copper", (cx, -0.02, 0.76), (cx, 0.10, 0.76), 0.082, 10)

    # Lower West-side 12:24 crank drive tucked along cradle edge (keeping top piston slots clear).
    pin_c = (-0.40, -0.34, 0.34)
    whl_c = (-0.40, -0.34 + CENTRES, 0.34)
    pin = m.part("PumpPinion", pivot=pin_c, axis=(-1, 0, 0),
                 motion=lambda t: (ZERO, pi / N_PINION - 2 * tau * t))
    gear_wheel(pin, pin_c, (-1, 0, 0), N_PINION, MOD, 0.05, 0.04, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    whl = m.part("PumpWheel", pivot=whl_c, axis=(-1, 0, 0), motion=lambda t: (ZERO, tau * t))
    gear_wheel(whl, whl_c, (-1, 0, 0), N_WHEEL, MOD, 0.05, 0.09, spokes=4,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")


Y_AXIS = (0, 1, 0)


def build(profile="zenith"):
    m = Model("pump", seconds=DURATION)
    _static_housing(m.body, profile)
    _moving_pistons(m)
    return m


def validate():
    gear_info = check_gear_mesh(N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
                                phase1=pi / N_PINION)
    s0 = verify_crank_slider(1, THROW, ROD_LEN, phase=0.0)
    s1 = verify_crank_slider(1, THROW, ROD_LEN, phase=pi)
    assert THROW * 2.0 <= 0.28, "piston stroke exceeds cylinder slot travel"
    return {"gear_mesh": gear_info, "piston_l": s0, "piston_r": s1}
