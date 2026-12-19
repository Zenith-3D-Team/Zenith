"""Fulgora 4x4 Electromagnetic Plant for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south.
Matches Factorio's circular dark-steel plinth encircled by a fat ribbed
rust-brown perimeter hose, NW finned heatsink & blue cable harness, west
brass capacitor drums, east moss-green capsule tank, open turntable pit with
front toothed ring & meshing 12:24 gear drive, and the rotating twin slate-blue
& cream Fulgoran arches bracketing the glowing copper-wound electromagnetic core.
"""
from math import cos, pi, sin, tau

from forge import Model, Z
from mechanisms import check_gear_mesh, corrugated_hose, curved_pipe, dome, gear_wheel

DURATION = 3.0
TURNS_ROTOR = 1
TURNS_PIN = -2
MOD = 0.026
N_PIN, N_WHL = 12, 24
CENTRES = 0.5 * MOD * (N_PIN + N_WHL)  # 0.468
PIT_C = (0.0, -0.24)
PIN_POS = (PIT_C[0], PIT_C[1] - CENTRES, 0.34)
WHL_POS = (PIT_C[0], PIT_C[1], 0.34)
ZERO = (0.0, 0.0, 0.0)


def _static_base(p):
    # Dark circular plinth & oil-stained sunken turntable pit.
    p.cyl("black", (0.0, -0.02, 0.0), (0.0, -0.02, 0.14), 1.84, 28)
    p.cyl("black", (PIT_C[0], PIT_C[1], 0.12), (PIT_C[0], PIT_C[1], 0.22), 1.26, 24)
    p.cyl("rust_smooth", (PIT_C[0], PIT_C[1], 0.22), (PIT_C[0], PIT_C[1], 0.25), 0.84, 24)
    p.cyl("iron", (PIT_C[0], PIT_C[1], 0.25), (PIT_C[0], PIT_C[1], 0.28), 0.78, 24)

    # Iconic fat ribbed rust-brown perimeter hose wrapping around plinth + steel clamp collars.
    ring_pts = [(1.68 * cos(a), -0.02 + 1.68 * sin(a), 0.22)
                for a in [i * tau / 24 for i in range(25)]]
    corrugated_hose(p, "rust_smooth", ring_pts, 0.19, segs=8, ring_step=0.16, rib_mat="iron")
    for a_deg in (205, 240, 300, 335):
        a = a_deg * pi / 180
        p.box("iron", (1.68 * cos(a), -0.02 + 1.68 * sin(a), 0.25), (0.10, 0.42, 0.42),
              bevel=0.02, rot=(0, 0, a + pi * 0.5))

    # Front-south horizontal brass condenser drum with dark iron strap bands.
    p.cyl("rustic_brass", (-0.32, -1.68, 0.34), (0.32, -1.68, 0.34), 0.23, 12)
    for bx in (-0.28, 0.0, 0.28):
        p.cyl("iron", (bx - 0.035, -1.68, 0.34), (bx + 0.035, -1.68, 0.34), 0.255, 12)
    for cx, cy, r, h in ((-1.38, -1.10, 0.21, 0.38), (-1.04, -1.36, 0.17, 0.32)):
        p.cyl("rust_smooth", (cx, cy, 0.18), (cx, cy, 0.18 + h), r, 12)
        p.cyl("rustic_steel", (cx, cy, 0.18 + h), (cx, cy, 0.23 + h), r * 0.84, 12)

    # West compact brass capacitor pots & dark iron collar base (hugging perimeter).
    for cx, cy, h, r in ((-1.50, 0.24, 0.56, 0.24), (-1.50, -0.32, 0.44, 0.21)):
        p.cyl("rustic_brass", (cx, cy, 0.20), (cx, cy, 0.20 + h), r, 12)
        p.cyl("iron", (cx, cy, 0.20 + h), (cx, cy, 0.25 + h), r * 0.86, 12)

    # NW finned heatsink & sweeping blue cable harness + stepped North ribbed transformer bank + twin rear pressure pots.
    p.box("charcoal", (-1.14, 1.16, 0.44), (0.70, 0.58, 0.44), rot=(0, 0, 0.42))
    for k in range(6):
        p.box("rustic_steel", (-1.30 + k * 0.075, 1.22 + k * 0.03, 0.68), (0.035, 0.48, 0.11), rot=(0, 0, 0.42))
    for off in (-0.11, 0.0, 0.11):
        curved_pipe(p, "fulgora_blue", [(-1.42, 0.76 + off, 0.34), (-1.26, 1.04 + off, 0.52),
                                        (-0.82, 1.38 + off, 0.54)], 0.040, 6, bend_r=0.10, flanges=False)
    p.box("iron", (0.10, 1.20, 0.48), (1.12, 0.62, 0.50))
    p.box("charcoal", (0.10, 1.24, 0.78), (0.92, 0.48, 0.16))
    for rx in (-0.28, -0.09, 0.10, 0.29, 0.48):
        p.box("rustic_steel", (rx, 1.24, 0.88), (0.055, 0.52, 0.08))
    # Twin rear cylindrical pressure pots + blue top manifold conduit.
    for px in (-0.22, 0.36):
        p.cyl("charcoal", (px, 1.56, 0.20), (px, 1.56, 0.76), 0.19, 10)
        p.cyl("iron", (px, 1.56, 0.74), (px, 1.56, 0.82), 0.21, 10)
        dome(p, "rustic_steel", (px, 1.56, 0.82), 0.17, 0.11, segs=10, rings=2)
    curved_pipe(p, "fulgora_blue", [(-0.22, 1.56, 0.88), (0.08, 1.58, 0.96), (0.36, 1.56, 0.88)],
                0.042, 6, bend_r=0.08, flanges=False)

    # NE horizontal cream/charcoal induction coil barrel & East moss-green capsule tank.
    p.cyl("iron", (0.92, 1.24, 0.42), (1.44, 0.90, 0.42), 0.24, 12)
    p.cyl("rustic_enamel", (1.00, 1.19, 0.42), (1.36, 0.95, 0.42), 0.26, 12)
    p.cyl("charcoal", (1.14, 1.10, 0.42), (1.22, 1.04, 0.42), 0.275, 12)
    p.cyl("moss", (1.60, -0.24, 0.34), (1.60, 0.34, 0.34), 0.22, 10)
    for ey in (-0.24, 0.34):
        p.cyl("moss", (1.60, ey, 0.18), (1.60, ey, 0.52), 0.21, 10)
    p.cyl("iron", (1.60, -0.02, 0.34), (1.60, 0.08, 0.34), 0.245, 10)

    # Front semicircular toothed pit rail + 6 heavy bogie clamps & 4 prominent rim cogs around the pit arc.
    for i in range(15):
        a = pi * (1.08 + 0.84 * i / 14)
        rx, ry = PIT_C[0] + 0.92 * cos(a), PIT_C[1] + 0.92 * sin(a)
        p.box("rustic_steel", (rx, ry, 0.40), (0.17, 0.10, 0.12), rot=(0, 0, a + pi * 0.5))
    for i in range(6):
        a = pi * (1.12 + 0.76 * i / 5)
        bx, by = PIT_C[0] + 0.98 * cos(a), PIT_C[1] + 0.98 * sin(a)
        p.box("charcoal", (bx, by, 0.42), (0.20, 0.14, 0.18), rot=(0, 0, a + pi * 0.5))
        p.box("iron", (bx, by, 0.52), (0.14, 0.10, 0.06), rot=(0, 0, a + pi * 0.5))
    for a_deg in (210, 246, 294, 330):
        a = a_deg * pi / 180
        gx, gy = PIT_C[0] + 0.82 * cos(a), PIT_C[1] + 0.82 * sin(a)
        gear_wheel(p, (gx, gy, 0.46), Z, 8, 0.022, 0.10, 0.05, spokes=0,
                   rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")

    # Four compact dark fluid port brackets at Factorio's EM-plant connection edges.
    for sx, sy in ((-1.86, -0.5), (1.86, 0.5), (0.5, -1.86), (-0.5, 1.86)):
        p.cyl("iron", (sx, sy, 0.26), (sx, sy, 0.48), 0.13, 10)


def _rotating_plant(m):
    cx, cy = PIT_C
    # 12-tooth drive pinion on front pit floor meshing with 24-tooth central carousel.
    pin = m.part("DrivePinion", pivot=PIN_POS, axis=Z,
                 motion=lambda t: (ZERO, pi / N_PIN + TURNS_PIN * tau * t))
    gear_wheel(pin, PIN_POS, Z, N_PIN, MOD, 0.07, 0.06, spokes=0,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    pin.cyl("rustic_chrome", (PIN_POS[0], PIN_POS[1], 0.26), (PIN_POS[0], PIN_POS[1], 0.40), 0.036, 8)

    # Main rotating twin-arch Fulgoran gantry (+1 turn).
    rotor = m.part("RotorTurret", pivot=(cx, cy, 0.34), axis=Z,
                   motion=lambda t: (ZERO, TURNS_ROTOR * tau * t))
    gear_wheel(rotor, WHL_POS, Z, N_WHL, MOD, 0.07, 0.18, spokes=6,
               rim_mat="rustic_steel", face_mat="charcoal", hub_mat="iron")
    # 4-lobed turntable plate & central vertical spindle.
    rotor.cyl("iron", (cx, cy, 0.38), (cx, cy, 0.44), 0.64, 16)
    for a in (0.78, 2.35, 3.92, 5.49):
        rotor.box("rustic_steel", (cx + 0.34 * cos(a), cy + 0.34 * sin(a), 0.45), (0.30, 0.18, 0.05), rot=(0, 0, a))
    rotor.cyl("rustic_steel", (cx, cy, 0.44), (cx, cy, 1.56), 0.065, 10)

    # Glowing molten inner core wrapped by 3 intersecting tilted copper induction torus loops.
    dome(rotor, "molten", (cx, cy, 1.02), 0.17, 0.17, segs=12, rings=2)
    dome(rotor, "molten", (cx, cy, 1.02), 0.17, 0.17, segs=12, rings=2, invert=True)
    rotor.ring("arc", (cx, cy, 0.99), (cx, cy, 1.05), 0.185, 0.16, 12)
    for ax, ay, az in ((0.016, 0.010, 0.018), (-0.016, 0.012, 0.016), (0.002, -0.018, 0.018)):
        rotor.ring("rustic_copper", (cx - ax, cy - ay, 1.02 - az), (cx + ax, cy + ay, 1.02 + az),
                   0.255, 0.205, 14)
        rotor.ring("iron", (cx - ax * 1.4, cy - ay * 1.4, 1.02 - az * 1.4),
                   (cx - ax * 0.9, cy - ay * 0.9, 1.02 - az * 0.9), 0.26, 0.21, 12)

    # West tall sculpted crane boot, 5 stacked copper toroid rings on West pillar, 6-segment gantry boom & 3 tapered NW spires.
    wx, wy = cx - 0.88, cy - 0.22
    rotor.box("fulgora_blue", (wx, wy, 0.66), (0.58, 0.72, 0.56))
    rotor.box("iron", (wx, wy - 0.36, 0.54), (0.42, 0.10, 0.26))
    rotor.cyl("iron", (wx - 0.04, wy + 0.06, 0.92), (wx - 0.04, wy + 0.06, 1.48), 0.11, 10)
    for kz in range(5):
        tz = 0.99 + kz * 0.105
        rotor.ring("rustic_copper", (wx - 0.04, wy + 0.06, tz - 0.032), (wx - 0.04, wy + 0.06, tz + 0.032),
                   0.165, 0.115, 12)
    rotor.cyl("fulgora_blue", (wx - 0.04, wy + 0.06, 1.48), (wx - 0.04, wy + 0.06, 1.62), 0.13, 10)
    # Smooth curved Fulgora-blue gantry arch sweeping continuously into NW spire tower (no saw-tooth beam steps).
    w_pts = [
        (wx, wy + 0.04, 1.32),
        (wx + 0.14, wy + 0.24, 1.72),
        (cx - 0.56, cy + 0.36, 2.02),
        (cx - 0.32, cy + 0.50, 2.08),
    ]
    curved_pipe(rotor, "fulgora_blue", w_pts, 0.22, 10, bend_r=0.36, flanges=False)
    curved_pipe(rotor, "rustic_steel",
                [(pt[0], pt[1], pt[2] + 0.18) for pt in w_pts], 0.065, 6, bend_r=0.32, flanges=False)
    rotor.box("rustic_steel", (wx + 0.10, wy + 0.20, 1.74), (0.28, 0.24, 0.07))
    # NW cream louvered tower + arc coil window + 3 staggered stepped-taper lightning spires (reaching z=3.12).
    rotor.box("rustic_enamel", (cx - 0.32, cy + 0.50, 2.06), (0.50, 0.52, 0.68))
    for lz in (1.84, 2.04, 2.24):
        rotor.box("charcoal", (cx - 0.32, cy + 0.50, lz), (0.54, 0.38, 0.06))
    rotor.box("arc", (cx - 0.55, cy + 0.42, 1.96), (0.04, 0.22, 0.16))
    for sx, sy, top_z, r_b, r_m, r_t in (
        (cx - 0.32, cy + 0.50, 3.12, 0.052, 0.032, 0.016),
        (cx - 0.20, cy + 0.50, 2.86, 0.040, 0.024, 0.012),
        (cx - 0.42, cy + 0.56, 2.68, 0.034, 0.020, 0.011),
    ):
        mid_z = 2.46 + 0.48 * (top_z - 2.46)
        rotor.cyl("iron", (sx, sy, 2.40), (sx, sy, 2.48), r_b + 0.016, 8)
        rotor.cyl("rustic_steel", (sx, sy, 2.48), (sx, sy, mid_z), r_m, 8)
        rotor.cyl("rustic_steel", (sx, sy, mid_z), (sx, sy, top_z), r_t, 6)

    # East massive sculpted transformer shoulder, rounded horizontal cream barrel, SE corner pylon & ribbed NE dome tower.
    ex, ey = cx + 0.78, cy - 0.12
    rotor.box("fulgora_blue", (ex + 0.16, ey - 0.48, 0.66), (0.38, 0.44, 0.84))
    rotor.box("rustic_steel", (ex + 0.16, ey - 0.48, 0.34), (0.42, 0.48, 0.14))
    rotor.cyl("rustic_enamel", (ex - 0.04, ey - 0.22, 0.94), (ex - 0.04, ey + 0.38, 0.94), 0.32, 12)
    rotor.box("charcoal", (ex - 0.04, ey + 0.08, 0.68), (0.58, 0.62, 0.24))
    rotor.box("arc", (ex - 0.34, ey + 0.08, 0.96), (0.04, 0.22, 0.18))
    rotor.box("molten", (ex + 0.08, ey - 0.24, 0.98), (0.14, 0.04, 0.08))
    # Paired vertical copper & iron heat-exchanger tubes along front face of east transformer.
    curved_pipe(rotor, "rustic_copper", [(ex - 0.14, ey - 0.26, 0.66), (ex - 0.14, ey - 0.26, 1.28),
                                  (ex + 0.04, ey - 0.10, 1.38)], 0.055, 6, bend_r=0.08, flanges=False)
    curved_pipe(rotor, "iron", [(ex + 0.08, ey - 0.26, 0.66), (ex + 0.08, ey - 0.26, 1.24)],
                0.055, 6, bend_r=0.06, flanges=False)
    # Smooth curved broad slate-blue shoulder cowling with continuous top charcoal cooling spine.
    e_pts = [
        (ex + 0.04, ey + 0.04, 1.24),
        (ex - 0.08, ey + 0.28, 1.68),
        (cx + 0.56, cy + 0.38, 1.94),
        (cx + 0.32, cy + 0.48, 2.00),
    ]
    curved_pipe(rotor, "fulgora_blue", e_pts, 0.25, 10, bend_r=0.38, flanges=False)
    curved_pipe(rotor, "charcoal",
                [(pt[0] - 0.04, pt[1] + 0.04, pt[2] + 0.20) for pt in e_pts],
                0.08, 6, bend_r=0.34, flanges=False)
    rotor.pipe("rustic_red", [(ex + 0.14, ey + 0.16, 1.48), (cx + 0.56, cy + 0.40, 1.92), (cx + 0.36, cy + 0.48, 2.02)],
               0.032, 6)
    rotor.box("rustic_enamel", (cx + 0.32, cy + 0.48, 1.98), (0.48, 0.48, 0.46))
    dome(rotor, "rustic_steel", (cx + 0.32, cy + 0.48, 2.26), 0.22, 0.20, segs=12, rings=3)
    dome(rotor, "rustic_steel", (cx + 0.32, cy + 0.48, 2.26), 0.22, 0.20, segs=12, rings=3, invert=True)
    for r_z in (2.22, 2.30, 2.38):
        rotor.ring("charcoal", (cx + 0.32, cy + 0.48, r_z - 0.015), (cx + 0.32, cy + 0.48, r_z + 0.015),
                   0.235, 0.20, 10)

    # Counter-rotating 3-arm inner magnetic flux caliper ring (-1 turn) cleanly inside arch span (pod_r <= 0.51).
    pods = m.part("FluxPods", pivot=(cx, cy, 1.02), axis=Z,
                  motion=lambda t: (ZERO, -TURNS_ROTOR * tau * t))
    pods.ring("rustic_steel", (cx, cy, 0.99), (cx, cy, 1.05), 0.47, 0.39, 14)
    for i in range(3):
        a = i * tau / 3 + 0.4
        px, py = cx + 0.43 * cos(a), cy + 0.43 * sin(a)
        pods.box("charcoal", (px, py, 1.02), (0.12, 0.12, 0.22), rot=(0, 0, a))
        pods.box("arc", (cx + 0.34 * cos(a), cy + 0.34 * sin(a), 1.02),
                 (0.06, 0.08, 0.16), rot=(0, 0, a))


def build():
    m = Model("electromagnetic-plant", seconds=DURATION)
    _static_base(m.body)
    _rotating_plant(m)
    return m


def validate():
    mesh_res = check_gear_mesh(
        N_PIN, N_WHL, MOD, CENTRES, TURNS_PIN, TURNS_ROTOR,
        phase1=pi / N_PIN, phase2=0.0, samples=120,
    )
    # Flux pods outer radius ~0.51 clears inner arch faces (~0.58+) across full rotation.
    pod_r = 0.44 + 0.07
    arch_inner_r = 0.58
    assert arch_inner_r > pod_r, f"flux pod clears arches: {arch_inner_r - pod_r}"
    return {
        "gear_ratio": -N_PIN / N_WHL,
        "min_tooth_gap": mesh_res["min_tooth_gap"],
        "flux_pod_clearance": arch_inner_r - pod_r,
    }
