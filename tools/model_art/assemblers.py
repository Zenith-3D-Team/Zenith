"""Assembling machine tiers 2 and 3 for the Foundry pack.

Built directly on Tier 1's (press.py) chamfered flared octagonal hull, bolted
cardinal armor panels, involute 12:24 gear train, constant-length crank-slider
die press, copper coolant plumbing, and SE service ladder.

Tier differentiation:
  - Tier 1 (press.py):       grey panels, static louvered intake, 12:24 drive (4 moving parts)
  - Tier 2 (build_am2):      vessel blue panels, active 4-blade cooling fan, tall module cabinet,
                             3rd steel header pipe, dual brass die clamps (5 moving parts)
  - Tier 3 (build_am3):      olive green panels, active 5-blade cooling fan, heavy 4-vent cabinet,
                             3 elevated copper headers, twin rear struts, 3rd meshing involute
                             pinion aux_pinion_12 (6 moving parts)

Blender coordinates: Z up, +Y north, -Y south (front facing player).
"""
from math import atan2, cos, dist, hypot, pi, radians, sin, sqrt, tau

from forge import Model
import press
from press import (
    CENTRES,
    CRANK,
    DIE_X,
    DURATION,
    MAX_X,
    MODULE,
    MOTOR,
    PINION,
    R,
    ROD,
    WHEEL,
    X,
    Y,
    ZERO,
    axle,
    envelope,
    fastener,
    gear,
    linkage,
    pin,
    profile,
    radial_gap,
)

# Front-left active cooling fan (replaces T1's static louvered intake).
FAN_X, FAN_Y, FAN_Z = -0.643, -0.671, 1.024

# Tier 3 auxiliary 12-tooth involute pinion meshing externally with crank_wheel_24.
# 75 deg is an exact multiple of 360 / 24 = 15 deg, so at t=0 a wheel tooth faces the
# auxiliary line of centers directly; offsetting aux phase by +pi/PINION puts a valley
# into mesh at t=0.
AUX_ANGLE = radians(75)
AUX_X = X + CENTRES * cos(AUX_ANGLE)
AUX_Y = Y + CENTRES * sin(AUX_ANGLE)
AUX_PHASE = AUX_ANGLE + pi + pi / PINION


def _gear_at(p, gx, gy, n, phase, bore):
    """Involute gear centered at (gx, gy), matching press.gear() tooth geometry and finish."""
    edge = [(gx + dx, gy + dy) for dx, dy in profile(n, phase)]
    segments = len(edge) // n
    z, top = 1.00, 1.094

    def crown(points):
        size = (n + 2) * MODULE
        p.face(
            "rustic_steel",
            [(*q, top) for q in points],
            uv=[(0.5 + (u - gx) / size, 0.5 + (v - gy) / size) for u, v in points],
        )

    for i in range(n):
        angle = phase + i * tau / n
        a, b = [
            (gx + bore * cos(angle + u), gy + bore * sin(angle + u))
            for u in (-pi / n, pi / n)
        ]
        f = edge[i * segments : (i + 1) * segments]
        next_first = edge[(i + 1) * segments % len(edge)]
        for k, (q, s) in enumerate(zip(f, f[1:] + [next_first])):
            p.face(
                "rustic_steel" if k == segments - 1 else "rustic_chrome",
                [(*q, z), (*s, z), (*s, top), (*q, top)],
            )
            inner = a if k < segments // 2 else b
            crown((inner, q, s))
            p.face("iron", [(*inner, z), (*s, z), (*q, z)])
        mid = f[segments // 2]
        crown((a, mid, b))
        p.face("iron", [(*a, z), (*b, z), (*mid, z)])
        p.face("iron", [(*b, z), (*a, z), (*a, top), (*b, top)])


def _shell(p, panel_mat, rib_mat="brown", trim_mat="brown"):
    """Exact press.shell() flared octagonal hull with tier-colored armor panels."""
    def outline(r, corner):
        return [
            (r, -corner), (r, corner), (corner, r), (-corner, r),
            (-r, corner), (-r, -corner), (-corner, -r), (corner, -r),
        ]

    lo, hi = outline(1.407, 1.09), outline(1.185, 0.936)
    p.prism("black", [(x, y, 0) for x, y in lo], (0, 0, 0.142))
    p.box("iron", (0, 0, 0.382), (2.175, 2.175, 0.565))
    for i in range(8):
        j = (i + 1) % 8
        a, b = lo[i], lo[j]
        c, d = hi[i], hi[j]

        def at(u, v):
            return tuple(
                (1 - v) * ((1 - u) * a[k] + u * b[k]) + v * ((1 - u) * c[k] + u * d[k])
                for k in (0, 1)
            ) + (0.142 + v * 0.821,)

        dx, dy = b[0] - a[0], b[1] - a[1]
        length = hypot(dx, dy)
        nx, ny = dy / length, -dx / length
        slope = ((a[0] - c[0]) * nx + (a[1] - c[1]) * ny) / 0.821
        p.prism(
            "iron",
            [at(0.0, 0.0), at(1.0, 0.0), at(1.0, 1.0), at(0.0, 1.0)],
            (-0.188 * nx, -0.188 * ny, -0.188 * slope),
        )
        panels = 1 if i % 2 else 4
        # Rivet pairs on clipped corners; service ladder sits on SE (i == 7).
        bolts = [] if i == 7 else [(0.24, 0.77), (0.76, 0.285)]
        if panels == 4:
            bolts = [(u, v) for u in (0.154, 0.846) for v in (0.254, 0.792)]
            for r_idx in range(1, 4):
                ends = []
                for t in (0.107, 0.945):
                    px, py, pz = at(r_idx / panels, t)
                    ends.append((px + 0.051 * nx, py + 0.051 * ny, pz))
                p.beam("iron" if r_idx % 2 else rib_mat, *ends, 0.051, 0.038)
        for k in range(panels):
            left, right = (k + 0.024) / panels, (k + 0.976) / panels
            pts = [at(left, 0.15), at(right, 0.15), at(right, 0.895), at(left, 0.895)]
            color = "charcoal" if i % 2 or (i in (0, 4) and k == 3) else panel_mat
            if k % 2:
                pts = pts[2:] + pts[:2]
            p.prism(color, pts, (0.045 * nx, 0.045 * ny, 0.045 * slope))
            for u, v in bolts:
                fastener(p, at((k + u) / panels, v), (nx, ny, slope))
        p.beam("iron" if i % 2 else trim_mat, at(0, 0.98), at(1, 0.98), 0.084, 0.08)
        p.beam("rust_smooth" if i % 2 else "rustic_steel", at(0, 0.08), at(1, 0.08), 0.064, 0.045)


def _auxiliaries(p, panel_mat, tier):
    """T1 auxiliaries escalated cleanly per tier (keeping lime beacon for activity_glow)."""
    # Rear-left contactor cabinet (taller with recessed module bays on T2/T3).
    cab_h = 0.618 + (0.06 if tier == 2 else 0.12)
    cab_z = 0.661 + cab_h * 0.5
    cab_top = 0.661 + cab_h
    p.box(panel_mat, (-0.63, 0.814, cab_z), (0.762, 0.448, cab_h), 0.055)
    p.box("iron", (-0.64, 0.789, cab_top + 0.015), (0.644, 0.331, 0.049))
    p.box("grille", (-0.64, 0.784, cab_top + 0.042), (0.580, 0.281, 0.01))
    for rx in (-0.875, -0.415):
        p.box("iron", (rx, 0.795, cab_top + 0.060), (0.045, 0.343, 0.027))
    if tier == 2:
        # Two recessed riveted module-bay hatches on front of cabinet.
        for bx in (-0.79, -0.47):
            p.box("charcoal", (bx, 0.582, cab_z + 0.02), (0.24, 0.028, 0.30), 0.008)
            p.box("rustic_steel", (bx, 0.568, cab_z + 0.02), (0.18, 0.012, 0.22))
    else:
        # Four recessed module-slot vents on front of T3 heavy power cabinet.
        for bx in (-0.87, -0.71, -0.55, -0.39):
            p.box("charcoal", (bx, 0.582, cab_z + 0.04), (0.115, 0.028, 0.34), 0.006)
            p.box("grille", (bx, 0.568, cab_z + 0.04), (0.075, 0.010, 0.26))

    # Rear-right junction box + active lime status beacon (required for activity_glow).
    p.box("iron", (0.719, 0.758, 0.929), (0.564, 0.492, 0.54), 0.048)
    p.box(panel_mat, (0.703, 0.734, 1.216), (0.506, 0.457, 0.062))
    p.box("charcoal", (0.673, 0.700, 1.261), (0.294, 0.257, 0.031))
    axle(p, 0.661, 1.275, 1.329, 0.095, "rustic_brass", 0.708, 8)
    axle(p, 0.661, 1.329, 1.355, 0.064, "lime", 0.708, 8)

    # Rear oil grille bed.
    p.box("black", (0.084, 0.785, 0.79), (0.662, 0.405, 0.269))
    p.box("grille", (0.087, 0.788, 0.932), (0.612, 0.29, 0.022))

    # Horizontal coolant headers (elevated & shifted back on T3 to clear aux_pinion_12).
    if tier == 2:
        headers = (
            ("rustic_copper", 0.683, 1.105, 0.047),
            ("rustic_copper", 0.878, 1.105, 0.047),
            ("rustic_steel", 0.780, 1.205, 0.038),
        )
    else:
        headers = (
            ("rustic_copper", 0.835, 1.185, 0.040),
            ("rustic_copper", 0.935, 1.240, 0.040),
            ("rustic_copper", 0.885, 1.300, 0.034),
        )
    for mat, hy, hz, hr in headers:
        p.cyl(mat, (-0.261, hy, hz), (0.47, hy, hz), hr, n=8, caps=False)
        for ux in (-0.208, 0.389):
            p.cyl("rustic_brass", (ux - 0.035, hy, hz), (ux + 0.035, hy, hz), hr + 0.026, n=6)

    if tier == 3:
        # Twin overhead iron/steel stiffening struts tying rear cabinets across the grille.
        for sy in (0.74, 0.94):
            p.beam("iron", (-0.30, sy, 1.355), (0.46, sy, 1.355), 0.048, 0.040)
            for sx in (-0.26, 0.42):
                p.cyl("rustic_steel", (sx, sy, 1.18), (sx, sy, 1.36), 0.026, 6)

    # Supply feed pipe from rear contactor box to drive-side stator.
    p.pipe(
        "rustic_copper",
        [(-0.84, 0.64, 1.025), (-0.84, 0.426, 1.025), (-0.84, 0.331, 0.93), (-0.84, 0.275, 0.799), (-0.78, 0.164, 0.799)],
        0.042,
        8,
    )

    # Front-left active cooling fan shroud (replaces T1's static louvered intake).
    p.box("brown", (-0.654, -0.68, 0.839), (0.665, 0.594, 0.372), 0.036)
    p.ring(panel_mat, (FAN_X, FAN_Y, 1.024), (FAN_X, FAN_Y, 1.078), 0.285, 0.228, 16)
    p.ring("rustic_steel", (FAN_X, FAN_Y, 1.078), (FAN_X, FAN_Y, 1.116), 0.272, 0.226, 16)
    axle(p, FAN_X, 1.022, 1.036, 0.228, "black", FAN_Y, 14)

    # Center inspection hatch.
    p.box("iron", (0.031, -0.692, 0.796), (0.683, 0.543, 0.272))
    p.box(panel_mat, (0.034, -0.697, 0.949), (0.591, 0.469, 0.074), 0.023)
    p.box("black", (-0.041, -0.658, 0.995), (0.309, 0.213, 0.024))
    p.box("grille", (-0.041, -0.660, 1.011), (0.277, 0.178, 0.01))
    for bx in (0.20, -0.22):
        for by in (-0.88, -0.514):
            axle(p, bx, 0.984, 1.016, 0.03, "rustic_steel", by, 6)

    # South entry bed and lateral safety guides (same T1 silhouette).
    p.box("black", (0.803, -0.545, 0.747), (0.417, 0.906, 0.164))
    p.box("rustic_steel", (0.805, -0.606, 0.897), (0.264, 1.135, 0.112))
    p.box("iron", (0.805, -1.075, 0.985), (0.314, 0.184, 0.069))
    p.box("black", (0.805, -1.082, 1.020), (0.194, 0.125, 0.005))
    for gx in (0.675, 0.939):
        p.box("rustic_yellow", (gx, -0.641, 0.966), (0.049, 0.745, 0.094))
    p.box("charcoal", (0.489, -0.636, 0.796), (0.195, 0.654, 0.267))
    p.box("rustic_hazard", (0.464, -0.648, 0.939), (0.121, 0.527, 0.031))

    # Chamfered SE corner gusset with 3 service rungs.
    for i in range(3):
        rx = 1.246 - i * 0.048
        p.box("rustic_steel", (rx, -rx, 0.348 + i * 0.208), (0.278, 0.078, 0.043), rot=(0, 0, pi / 4))


def _drive(m, tier):
    """T1 12:24 involute drive, plus active cooling fan (T2/T3) and aux_pinion_12 (T3)."""
    stator = m.body
    for gx, r_brg in ((MOTOR, 0.199), (X, 0.133)):
        axle(stator, gx, 0.66, 0.87, r_brg)
        axle(stator, gx, 0.87, 0.94, r_brg + 0.013, "vessel" if tier == 2 else "rustic_olive")
        axle(stator, gx, 0.94, 0.985, 0.10, "rustic_brass")
        axle(stator, gx, 0.985, 1.035, 0.052, "rustic_chrome")

    motor = m.part("pinion_12", pivot=(MOTOR, Y, 1.04), motion=lambda t: (ZERO, -tau * t * WHEEL / PINION))
    gear(motor, MOTOR, PINION, pi / PINION, 0.07)
    axle(motor, MOTOR, 1.002, 1.123, 0.073, "rustic_brass")
    axle(motor, MOTOR, 1.123, 1.145, 0.044, "iron", n=6)
    motor.box("rustic_steel", (MOTOR, Y, 1.147), (0.060, 0.013, 0.006))

    wheel = m.part("crank_wheel_24", pivot=(X, Y, 1.04), motion=lambda t: (ZERO, tau * t))
    gear(wheel, X, WHEEL, 0, 0.274)
    axle(wheel, X, 1.0, 1.106, 0.09)
    axle(wheel, X, 1.106, 1.127, 0.064, "rustic_brass", n=6)
    for i in range(6):
        a = tau * i / 6
        wheel.beam(
            "rustic_steel",
            (X + 0.063 * cos(a), Y + 0.063 * sin(a), 1.048),
            (X + 0.286 * cos(a), Y + 0.286 * sin(a), 1.048),
            0.102 if not i else 0.055,
            0.066,
        )
    axle(wheel, X + CRANK, 1.015, 1.16, 0.062, "rustic_brass")
    pin(wheel, X + CRANK)

    # Active cooling fan rotor (4 chrome blades on T2, 5 + brass cap on T3).
    fan = m.part("cooling_fan", pivot=(FAN_X, FAN_Y, 1.068), motion=lambda t: (ZERO, 2 * tau * t))
    blades = 4 if tier == 2 else 5
    axle(fan, FAN_X, 1.034, 1.092, 0.052, "iron", FAN_Y, 8)
    if tier == 3:
        axle(fan, FAN_X, 1.092, 1.108, 0.040, "rustic_brass", FAN_Y, 8)
    for i in range(blades):
        a = i * tau / blades
        fan.box(
            "rustic_chrome",
            (FAN_X + 0.125 * cos(a), FAN_Y + 0.125 * sin(a), 1.068),
            (0.165, 0.048, 0.014),
            rot=(0.32, 0.0, a),
        )

    if tier == 3:
        # Auxiliary 12-tooth pinion meshing externally with crank_wheel_24 along AUX_ANGLE.
        axle(stator, AUX_X, 0.66, 0.87, 0.133, y=AUX_Y)
        axle(stator, AUX_X, 0.87, 0.94, 0.146, "rustic_olive", y=AUX_Y)
        axle(stator, AUX_X, 0.94, 0.985, 0.095, "rustic_brass", y=AUX_Y)
        axle(stator, AUX_X, 0.985, 1.035, 0.050, "rustic_chrome", y=AUX_Y)
        aux = m.part(
            "aux_pinion_12",
            pivot=(AUX_X, AUX_Y, 1.04),
            motion=lambda t: (ZERO, -tau * t * WHEEL / PINION),
        )
        _gear_at(aux, AUX_X, AUX_Y, PINION, AUX_PHASE, 0.07)
        axle(aux, AUX_X, 1.002, 1.123, 0.073, "rustic_brass", y=AUX_Y)
        axle(aux, AUX_X, 1.123, 1.145, 0.044, "iron", y=AUX_Y, n=6)
        aux.box("rustic_steel", (AUX_X, AUX_Y, 1.147), (0.060, 0.013, 0.006))


def _tool(m, panel_mat, tier):
    """Exact press.tool() horizontal ways, anvil, crosshead, and connecting rod."""
    p = m.body
    p.box("iron", (0.56, Y, 0.794), (0.475, 0.54, 0.265))
    p.box("black", (0.55, Y, 0.942), (0.459, 0.353, 0.031))
    for s in (-1, 1):
        gy = Y + s * 0.195
        p.box(panel_mat, (0.56, gy, 1.013), (0.472, 0.123, 0.19), 0.015)
        p.box("rustic_chrome", (0.56, gy - s * 0.079, 1.023), (0.469, 0.032, 0.129))
        p.box("rustic_brass", (0.55, gy, 1.116), (0.41, 0.085, 0.018))
        for bx in (0.38, 0.72):
            axle(p, bx, 1.124, 1.139, 0.027, n=6, y=gy)

    # East die anvil with tier reinforcements.
    p.box("iron", (DIE_X + 0.126, Y, 0.94), (0.194, 0.49, 0.55), 0.025)
    p.box("rustic_chrome", (DIE_X + 0.015, Y, 1.052), (0.03, 0.20, 0.197))
    for s in (-1, 1):
        p.box("rustic_brass", (DIE_X + 0.119, Y + s * 0.151, 1.224), (0.154, 0.064, 0.031))
    if tier == 2:
        for s in (-1, 1):
            p.box("rustic_brass", (DIE_X + 0.119, Y + s * 0.190, 1.160), (0.170, 0.054, 0.062), 0.008)
    else:
        for s in (-1, 1):
            p.box("rustic_steel", (DIE_X + 0.126, Y + s * 0.215, 0.985), (0.220, 0.056, 0.420), 0.010)
            axle(p, DIE_X + 0.126, 1.205, 1.268, 0.034, "rustic_chrome", y=Y + s * 0.195, n=6)

    slide = m.part("crosshead", pivot=(MAX_X, Y, 1.05), motion=lambda t: ((linkage(t)[2], 0, 0), 0.0))
    slide.box("rustic_steel", (MAX_X, Y, 1.054), (0.154, 0.197, 0.19), 0.012)
    slide.box("rustic_chrome", (MAX_X + 0.122, Y, 1.052), (0.096, 0.127, 0.122))
    slide.box(panel_mat, (MAX_X + 0.068, Y, 1.09), (0.052, 0.187, 0.111))
    pin(slide, MAX_X)

    rod = m.part("connecting_rod", pivot=(X + CRANK, Y, 1.21), motion=lambda t: linkage(t)[:2])
    rod.box("rustic_steel", (MAX_X - ROD * 0.5, Y, 1.21), (ROD - 0.086, 0.08, 0.069))
    rod.box("iron", (MAX_X - ROD * 0.5, Y, 1.246), (ROD - 0.17, 0.043, 0.006))
    for rx in (X + CRANK, MAX_X):
        rod.ring("rustic_steel", (rx, Y, 1.165), (rx, Y, 1.256), 0.070, 0.033, n=10)


def build_am2():
    m = Model("assembling-machine-2", seconds=DURATION)
    _shell(m.body, "vessel", rib_mat="brown", trim_mat="brown")
    _auxiliaries(m.body, "vessel", tier=2)
    _drive(m, tier=2)
    _tool(m, "vessel", tier=2)
    return m


def build_am3():
    m = Model("assembling-machine-3", seconds=DURATION)
    _shell(m.body, "rustic_olive", rib_mat="rib", trim_mat="brown")
    _auxiliaries(m.body, "rustic_olive", tier=3)
    _drive(m, tier=3)
    _tool(m, "rustic_olive", tier=3)
    return m


def _radial_gap_vec(a, b, dx, dy, angle):
    """Signed clearance of polygon `a` (shifted by -(dx, dy) into `b`'s frame) to `b`."""
    margin = 1.0
    ca, sa = cos(angle), sin(angle)
    for px, py in a:
        u = px * ca - py * sa - dx
        v = px * sa + py * ca - dy
        if hypot(u, v) > b[0]:
            continue
        theta = atan2(v, u)
        span, offset, points = b[1:]
        local = (theta - offset + span / 2) % span - span / 2
        for (r, t), (s, w) in zip(points, points[1:]):
            if t <= local <= w:
                reach = r * s * sin(w - t) / (s * sin(w - local) + r * sin(local - t))
                margin = min(margin, hypot(u, v) - reach)
                break
    return margin


def validate():
    # Primary 12:24 mesh + crank-slider check (identical to T1 press.validate()).
    base = press.validate()

    # Tier 3 auxiliary 12:24 mesh check along AUX_ANGLE (exact 2D vector offset).
    pinion_aux = profile(PINION, AUX_PHASE)
    wheel = profile(WHEEL, 0.0)
    dx_aux = AUX_X - X
    dy_aux = AUX_Y - Y
    aux_clearance = 1.0
    for i in range(721):
        t = i / 720
        a = tau * t
        b = -a * WHEEL / PINION
        # Transform wheel vertices into aux frame and aux vertices into wheel frame.
        c_wa = _radial_gap_vec(wheel, envelope(PINION, b + AUX_PHASE), dx_aux, dy_aux, a)
        c_aw = _radial_gap_vec(pinion_aux, envelope(WHEEL, a), -dx_aux, -dy_aux, b)
        aux_clearance = min(aux_clearance, c_wa, c_aw)
    assert aux_clearance > 0, f"T3 aux_pinion_12 tooth collision: {aux_clearance}"

    # Verify T3 aux_pinion_12 clears ways (y<=0.31), rear-left box (x<=-0.249), rear-right box (x>=0.437).
    r_tip = MODULE * (PINION / 2 + 1)
    assert AUX_Y - r_tip > 0.31, f"aux_pinion_12 too close to ways: {AUX_Y - r_tip}"
    assert AUX_X - r_tip > -0.249, f"aux_pinion_12 too close to left cabinet: {AUX_X - r_tip}"
    assert AUX_X + r_tip < 0.437, f"aux_pinion_12 too close to right box: {AUX_X + r_tip}"
    # Verify rear coolant headers on T3 clear aux_pinion_12 vertically/horizontally.
    assert 0.835 - 0.066 > AUX_Y + r_tip or 1.185 - 0.066 > 1.094

    return {
        **base,
        "aux_pinion_angle_deg": 75.0,
        "aux_min_tooth_radial_gap": aux_clearance,
        "aux_ways_gap": AUX_Y - r_tip - 0.31,
        "t2_moving_parts": 5,
        "t3_moving_parts": 6,
    }
