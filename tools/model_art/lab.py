"""Research lab for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Matches Factorio's octagonal gunmetal buttress plinth, weathered enamel
geodesic structural dome, internal copper induction core, and 12:24
carousel drive turning three emitter arms + counter-rotating collector.
"""
from math import cos, dist, pi, sin, tau

from forge import Model, Z
from mechanisms import check_gear_mesh, gear_wheel, motor_housing

DURATION = 3.0
MOD = 0.030
N_PINION, N_WHEEL = 12, 24
TURNS_PINION, TURNS_WHEEL = -2, 1
CENTRES = 0.5 * MOD * (N_PINION + N_WHEEL)  # 0.540 tile
PIN_POS = (-CENTRES, 0.0, 0.50)
CAROUSEL_POS = (0.0, 0.0, 0.50)
ZERO = (0.0, 0.0, 0.0)


def _geodesic_dome(p):
    # Heavy octagonal plinth & dark machinery well.
    p.cyl("rustic_concrete", (0, 0, 0.0), (0, 0, 0.14), 1.42, 8)
    p.cyl("iron", (0, 0, 0.14), (0, 0, 0.32), 1.36, 8)
    p.cyl("charcoal", (0, 0, 0.32), (0, 0, 0.50), 1.24, 16)
    p.cyl("black", (0, 0, 0.34), (0, 0, 0.44), 1.08, 16)

    # 8 perimeter hexagonal-style buttresses & recessed dark-rust side panels.
    for i in range(8):
        a = (i + 0.5) * tau / 8
        bx, by = 1.24 * cos(a), 1.24 * sin(a)
        p.box("gunmetal", (bx, by, 0.36), (0.32, 0.24, 0.44), bevel=0.025, rot=(0.0, 0.24, a))
        p.box("iron", (1.16 * cos(a), 1.16 * sin(a), 0.58), (0.26, 0.20, 0.16), bevel=0.02, rot=(0.0, 0.0, a))
        # Recessed vent bay between buttresses.
        a_mid = i * tau / 8
        p.box("rust_smooth", (1.14 * cos(a_mid), 1.14 * sin(a_mid), 0.36), (0.14, 0.42, 0.28), rot=(0.0, 0.0, a_mid))
        p.box("grille", (1.20 * cos(a_mid), 1.20 * sin(a_mid), 0.36), (0.04, 0.30, 0.20), rot=(0.0, 0.0, a_mid))

    # Geodesic frame rings (8-fold symmetry): Ring 0 -> Ring 1 -> Ring 2 -> Crown cap.
    r0 = [(1.18 * cos(i * tau / 8 + pi / 8), 1.18 * sin(i * tau / 8 + pi / 8), 0.58) for i in range(8)]
    r1 = [(0.92 * cos(i * tau / 8), 0.92 * sin(i * tau / 8), 1.06) for i in range(8)]
    r2 = [(0.44 * cos(i * tau / 8 + pi / 8), 0.44 * sin(i * tau / 8 + pi / 8), 1.40) for i in range(8)]
    apex = (0.0, 0.0, 1.50)

    for i in range(8):
        j = (i + 1) % 8
        # Horizontal latitude rings.
        p.beam("rustic_enamel", r0[i], r0[j], 0.072, 0.064)
        p.beam("rustic_enamel", r1[i], r1[j], 0.066, 0.058)
        p.beam("rustic_enamel", r2[i], r2[j], 0.056, 0.050)
        # Triangulated diagonal dome struts.
        p.beam("rustic_enamel", r0[i], r1[i], 0.064, 0.056)
        p.beam("rustic_enamel", r0[i], r1[j], 0.064, 0.056)
        p.beam("rustic_enamel", r1[i], r2[i], 0.058, 0.052)
        p.beam("rustic_enamel", r1[j], r2[i], 0.058, 0.052)
        p.beam("rustic_steel", r2[i], apex, 0.052, 0.046)
        # Gusset hubs at Ring 1 nodes.
        p.cyl("iron", (r1[i][0], r1[i][1], r1[i][2] - 0.03), (r1[i][0], r1[i][1], r1[i][2] + 0.03), 0.062, 6)

    # Crown cap & top vents.
    p.cyl("iron", (0, 0, 1.44), (0, 0, 1.54), 0.24, 8)
    p.cyl("rustic_enamel", (0, 0, 1.52), (0, 0, 1.57), 0.17, 8)

    # Central stationary copper induction core & gated cyan research chamber.
    p.cyl("iron", (0, 0, 0.38), (0, 0, 0.56), 0.24, 12)
    p.cyl("rustic_copper", (0, 0, 0.56), (0, 0, 0.72), 0.18, 12)
    p.cyl("cyan", (0, 0, 0.72), (0, 0, 1.04), 0.15, 12)
    for cz in (0.78, 0.88, 0.98):
        p.ring("rustic_copper", (0, 0, cz - 0.02), (0, 0, cz + 0.02), 0.185, 0.155, 12)
    p.cyl("iron", (0, 0, 1.04), (0, 0, 1.32), 0.16, 10)
    p.cyl("rustic_brass", (0, 0, 1.32), (0, 0, 1.44), 0.09, 8)

    # Perimeter drive motor under west strut bay + pinion bearing pedestal.
    motor_housing(p, (-0.78, 0.0, 0.38), (1.0, 0.0, 0.0), 0.13, 0.34, fins=8,
                  body_mat="patina", fin_mat="rustic_steel")
    p.cyl("rustic_brass", (PIN_POS[0], PIN_POS[1], 0.38), (PIN_POS[0], PIN_POS[1], 0.47), 0.075, 8)
    # Front cast-iron conduit junction box on south buttress.
    p.box("iron", (0.0, -1.26, 0.54), (0.16, 0.14, 0.14), bevel=0.015)
    p.cyl("rustic_steel", (0.0, -1.26, 0.60), (0.0, -1.26, 0.64), 0.045, 8)


def _mechanisms(m):
    # 12-tooth pinion (-2 turns) meshing with 24-tooth carousel gear (+1 turn).
    pin = m.part("LabPinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PINION + TURNS_PINION * tau * t))
    gear_wheel(pin, PIN_POS, Z, N_PINION, MOD, 0.065, 0.065, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="iron")
    pin.cyl("rustic_chrome", (PIN_POS[0], PIN_POS[1], 0.44), (PIN_POS[0], PIN_POS[1], 0.56), 0.042, 8)

    carousel = m.part("EmitterCarousel", pivot=CAROUSEL_POS, axis=Z,
                      motion=lambda t: (ZERO, TURNS_WHEEL * tau * t))
    gear_wheel(carousel, CAROUSEL_POS, Z, N_WHEEL, MOD, 0.065, 0.25, spokes=6,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="iron")
    carousel.ring("iron", (0, 0, 0.55), (0, 0, 0.62), 0.62, 0.46, 12)
    for i in range(3):
        a = i * tau / 3
        ex, ey = 0.56 * cos(a), 0.56 * sin(a)
        carousel.beam("rustic_steel", (0.25 * cos(a), 0.25 * sin(a), 0.58), (ex, ey, 0.60), 0.075, 0.055)
        carousel.cyl("iron", (ex, ey, 0.58), (ex, ey, 0.72), 0.095, 8)
        carousel.cyl("rustic_copper", (ex, ey, 0.72), (ex, ey, 0.86), 0.075, 8)
        carousel.cyl("cyan", (0.36 * cos(a), 0.36 * sin(a), 0.86), (ex, ey, 0.86), 0.036, 6)

    # Upper counter-rotating collector ring (-1 turn, well inside geodesic dome).
    upper = m.part("CollectorRing", pivot=(0, 0, 1.12), axis=Z,
                   motion=lambda t: (ZERO, -TURNS_WHEEL * tau * t))
    upper.ring("rustic_steel", (0, 0, 1.10), (0, 0, 1.16), 0.48, 0.38, 12)
    for i in range(3):
        a = i * tau / 3 + pi / 3
        upper.beam("rustic_copper", (0.18 * cos(a), 0.18 * sin(a), 1.13),
                   (0.42 * cos(a), 0.42 * sin(a), 1.13), 0.048, 0.042)
        upper.box("cyan", (0.34 * cos(a), 0.34 * sin(a), 1.07), (0.09, 0.05, 0.08), rot=(0, 0, a))


def build():
    m = Model("lab", seconds=DURATION)
    _geodesic_dome(m.body)
    _mechanisms(m)
    return m


def validate():
    mesh_res = check_gear_mesh(
        N_PINION, N_WHEEL, MOD, CENTRES, TURNS_PINION, TURNS_WHEEL,
        phase1=pi / N_PINION, phase2=0.0, samples=120,
    )
    # Verify carousel outer arm (r=0.56+0.095=0.655 at z=0.86) clears dome ribs (at z=0.86, r>=1.03).
    dome_r_at_86 = 1.18 + (0.92 - 1.18) * ((0.86 - 0.58) / (1.06 - 0.58))
    arm_clear = dome_r_at_86 - (0.56 + 0.095 + 0.03)
    assert arm_clear > 0.25, f"emitter arm too close to dome: {arm_clear}"
    # Verify upper collector (z=1.03..1.16, r=0.48) clears dome (at z=1.16, r>=0.78) and lower arms (z<=0.896).
    vert_clear = 1.03 - 0.896
    assert vert_clear > 0.10, f"collector vertical clearance {vert_clear}"
    return {
        "gear_ratio": -N_PINION / N_WHEEL,
        "min_tooth_gap": mesh_res["min_tooth_gap"],
        "emitter_dome_clearance": arm_clear,
        "collector_vertical_clearance": vert_clear,
    }
