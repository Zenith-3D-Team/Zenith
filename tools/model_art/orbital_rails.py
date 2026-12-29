"""Batch 020 — Orbital Pods & Elevated Rail Structures for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched entity models in Z-up tile space
(+X east, +Y north, +Z up) and exports ground-centred glTF 2.0 binaries (-Z north):
  - cargo-pod                  (1.2x1.2, animated antenna, flame & 3 hinged panels)
  - cargo-pod-container        (3.3x2.8, landed open pod with 3 deployed solar petals)
  - landing-pad-unloading-bay  (4.3x5.0, brick-red extractor housing, copper duct & arm)
  - rail-ramp                  (3.6x16.0, red box-truss viaduct ramp, sleepers, rails, piers)
  - rail-support               (3.0x3.0, concrete mound, red arched pier, springs & yoke)

All exports default to the scratch review directory (never mutates model-packs/foundry/).
"""
from math import atan2, cos, dist, hypot, pi, radians, sin, sqrt, tau
from pathlib import Path

import finish
from forge import Model, O, X, Y, Z, add, basis, cross, dot, godot, mul, rotate, sub, unit
from mechanisms import curved_pipe, dome, gear_wheel

DEFAULT_OUT = Path(r"I:\Factorio 3D\art-src\model-review\scratch-batch-020")

# Exact Godot XYZ pivots from wave-b-placeholder-specs.json (converted via (gx, -gz, gy)).
CARGO_POD_PIVOTS_GODOT = {
    "anim_antenna": (0.0, 2.200000047683716, 0.0),
    "anim_flame": (0.0, 0.0, 0.0),
    "anim_panel": (-0.1146077960729599, 1.6200000047683716, -0.6499730944633484),
    "anim_panel.001": (-0.5055893063545227, 1.6200000047683716, 0.4242398142814636),
    "anim_panel.002": (0.6201971173286438, 1.6200000047683716, 0.22573329508304596),
}

# Exact angular positions of the 3 panels (100, 220, 340 deg) and 3 canister columns between them.
_POD_PANEL_ANGLES = (
    ("anim_panel", atan2(0.6499730944633484, -0.1146077960729599)),
    ("anim_panel.001", atan2(-0.4242398142814636, -0.5055893063545227)),
    ("anim_panel.002", atan2(-0.22573329508304596, 0.6201971173286438)),
)

# Measured rail-top curve from placeholders/rail-ramp.glb: (forge_y, rail_top_z).
# Ground end = Godot +Z (+8.0) -> forge -Y (-8.0); Elevated end = Godot -Z (-8.0) -> forge +Y (+8.0).
_RAMP_RAIL_SAMPLES = (
    (-8.0, 0.145),
    (-7.0, 0.145),
    (-6.3, 0.165),
    (-5.7, 0.420),
    (-5.0, 0.720),
    (-4.5, 0.921),
    (-4.0, 1.155),
    (-3.5, 1.320),
    (-3.0, 1.560),
    (-2.5, 1.764),
    (-2.0, 2.020),
    (-1.5, 2.235),
    (-1.0, 2.440),
    (-0.5, 2.690),
    (0.0, 2.890),
    (0.5, 3.120),
    (1.0, 3.335),
    (1.5, 3.550),
    (2.0, 3.765),
    (2.5, 3.920),
    (3.0, 4.130),
    (3.5, 4.280),
    (4.0, 4.440),
    (4.5, 4.560),
    (5.0, 4.660),
    (5.5, 4.713),
    (6.0, 4.713),
    (8.0, 4.713),
)

_RAIL_HALF_GAUGE = 0.586  # Matches placeholder rails at |x| = 0.561..0.611


def _to_forge(pt):
    return (pt[0], -pt[2], pt[1])


def _lerp(a, b, t):
    return a + (b - a) * t


def _lerp3(a, b, t):
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)


def _coil_spring(part, mat_coil, mat_core, p_bot, p_top, r_coil=0.095, r_wire=0.022,
                 turns=6, segs_per_turn=6):
    """Build a crisp 3D helical coil spring with damper shaft and end seat collars."""
    span = sub(p_top, p_bot)
    w = unit(span)
    u, v = basis(w)
    length = sqrt(dot(span, span))
    # Central damper piston rod & seat caps.
    part.cyl(mat_core, p_bot, p_top, r_coil * 0.48, 8)
    part.cyl("iron", p_bot, add(p_bot, mul(w, min(0.055, length * 0.12))), r_coil * 1.15, 10)
    part.cyl("iron", add(p_top, mul(w, -min(0.055, length * 0.12))), p_top, r_coil * 1.15, 10)
    # Helical wire polyline wrapped smoothly inside the end seats.
    z_pad = min(0.05, length * 0.10)
    usable = max(0.05, length - 2.0 * z_pad)
    total_steps = turns * segs_per_turn
    pts = []
    for i in range(total_steps + 1):
        t = i / total_steps
        ang = t * turns * tau
        radial = add(mul(u, cos(ang) * r_coil), mul(v, sin(ang) * r_coil))
        pts.append(add(p_bot, add(mul(w, z_pad + usable * t), radial)))
    part.pipe(mat_coil, pts, r_wire, n=5)


def _rivet_line(part, mat, a, b, count, r=0.018, normal=(0, 0, 1)):
    """Place a row of raised rivet heads protruding slightly along `normal`."""
    n = unit(normal)
    for i in range(count):
        t = (i + 0.5) / count if count > 1 else 0.5
        c = _lerp3(a, b, t)
        part.cyl(mat, add(c, mul(n, -r * 0.3)), add(c, mul(n, r * 0.9)), r, 5)


def _x_brace(part, mat, p00, p10, p11, p01, width=0.055, depth=0.05, up=None):
    """Diagonal structural X-brace across a quad with central gusset plate."""
    if up is None:
        up = unit(cross(sub(p10, p00), sub(p01, p00)))
    part.beam(mat, p00, p11, width, depth, up=up)
    part.beam(mat, p10, p01, width, depth, up=up)
    mid = mul(add(add(p00, p10), add(p11, p01)), 0.25)
    part.cyl(mat, add(mid, mul(up, -depth * 0.7)), add(mid, mul(up, depth * 0.7)), width * 1.05, 6)


def _ramp_h(fy):
    """Linearly interpolate the exact placeholder rail-top height at forge Y."""
    pts = _RAMP_RAIL_SAMPLES
    if fy <= pts[0][0]:
        return pts[0][1]
    if fy >= pts[-1][0]:
        return pts[-1][1]
    for (y0, z0), (y1, z1) in zip(pts, pts[1:]):
        if y0 <= fy <= y1:
            t = (fy - y0) / (y1 - y0)
            return z0 + (z1 - z0) * t
    return pts[-1][1]


def _ramp_slope(fy, eps=0.05):
    return (_ramp_h(fy + eps) - _ramp_h(fy - eps)) / (2.0 * eps)


# ---------------------------------------------------------------------------
# Shared Cargo Pod Core Geometry (reused by cargo-pod and cargo-pod-container)
# ---------------------------------------------------------------------------

def _add_pod_panel_geom(part, hinge_pt, ang, open_angle=0.0, panel_len=0.92, width=0.45,
                        thick=0.052, mat_outer="moss", mat_inner="rustic_blue", mat_frame="rustic_steel",
                        detailed=False):
    """Build a single hinged pod petal/solar panel at radial angle `ang`.

    At open_angle=0, the panel hangs downward from `hinge_pt` flush with the hull,
    with its ribbed dark-olive thermal armor facing outward and blue solar cell inward.
    The deployed landed variant uses a blue outer face in the same local frame.
    """
    out = (cos(ang), sin(ang), 0.0)
    tang = (-sin(ang), cos(ang), 0.0)
    down = (0.0, 0.0, -1.0)
    # Direction along panel length after swinging outward by open_angle.
    len_dir = add(mul(down, cos(open_angle)), mul(out, sin(open_angle)))
    # Keep one right-handed frame as the panel goes through horizontal.
    out_dir = unit(cross(len_dir, tang))

    def pt(dl, dt, dn):
        return add(hinge_pt, add(add(mul(len_dir, dl), mul(tang, dt)), mul(out_dir, dn)))

    def slab(mat, l0, l1, t0, t1, n0, n1):
        # The order below leaves both surfaces visible with back-face culling.
        c = [pt(l0, t0, n0), pt(l1, t0, n0), pt(l1, t1, n0), pt(l0, t1, n0)]
        d = [pt(l0, t0, n1), pt(l1, t0, n1), pt(l1, t1, n1), pt(l0, t1, n1)]
        part.face(mat, c[::-1])
        part.face(mat, d)
        for i in range(4):
            j = (i + 1) % 4
            part.face(mat, [c[i], c[j], d[j], d[i]])

    hw = width * 0.5
    # Perimeter structural frame slab + solid inset thermal & solar slabs (0.01m proud, zero z-fight!).
    slab(mat_frame, 0.02, panel_len, -hw, hw, -thick * 0.36, thick * 0.36)
    # Outer ribbed thermal-tile shell.
    slab(mat_outer, 0.075, panel_len - 0.095, -hw + 0.045, hw - 0.045, thick * 0.34, thick * 0.56)
    for k in (1, 2):
        lk = _lerp(0.14, panel_len - 0.16, k / 3.0)
        slab("charcoal", lk-.011, lk+.011, -hw+.045, hw-.045, thick*.52, thick*.65)
    # Inset backing plate on the reverse side.
    slab(mat_inner, 0.075, panel_len - 0.095, -hw + 0.045, hw - 0.045, -thick * 0.56, -thick * 0.34)
    # Tip bumper accent cap matching Factorio sprite notch.
    slab("rustic_enamel", panel_len - 0.08, panel_len + 0.012, -hw * 0.38, hw * 0.38, -thick * 0.60, thick * 0.60)
    if detailed:
        # Hinge barrel knuckle along the pivot edge on landed container pod.
        part.cyl("iron", pt(0.01, -hw * 0.62, -0.010), pt(0.01, hw * 0.62, -0.010), 0.026, 5)


def _add_pod_core(b, open_details=False):
    """Build the capsule core: copper thruster bell, octagonal hull, 3 ribbed canisters,
    truss collar, and riveted domed nose cap matching Factorio 2.1 cargo-pod sprites."""
    # 1. Flared copper/bronze ribbed thruster bell (z = 0.0 .. 0.54).
    bell_profile = (
        (0.00, 0.305),
        (0.16, 0.270),
        (0.34, 0.215),
        (0.52, 0.155),
    )
    for (z0, r0), (z1, r1) in zip(bell_profile, bell_profile[1:]):
        b.cyl("rustic_copper", (0, 0, z0), (0, 0, z1), r0, 10, r2=r1, caps=False)
    # Inner dark throat cavity cap so underside looks hollow and dark.
    b.ring("black", (0, 0, 0.002), (0, 0, 0.06), 0.302, 0.242, 10)
    b.cyl("charcoal", (0, 0, 0.06), (0, 0, 0.18), 0.238, 8, caps=True)
    # Horizontal reinforcing hoop bands & vertical bronze ribs on thruster bell.
    for zb, rb in ((0.08, 0.296), (0.28, 0.242)):
        b.ring("rustic_brass", (0, 0, zb - 0.016), (0, 0, zb + 0.016), rb + 0.014, rb - 0.014, 10)
    for k in range(6):
        a = k * tau / 6.0
        b.beam("rustic_sienna", (0.295 * cos(a), 0.295 * sin(a), 0.03),
               (0.180 * cos(a), 0.180 * sin(a), 0.50), 0.030, 0.034, up=(cos(a), sin(a), 0))

    # 2. Central structural core barrel & bottom manifold collar (z = 0.48 .. 1.72).
    b.cyl("charcoal", (0, 0, 0.48), (0, 0, 0.62), 0.44, 10)
    b.cyl("iron", (0, 0, 0.62), (0, 0, 1.56), 0.415, 10)
    # Heavy shoulder collar ring directly under the domed nose truss.
    b.cyl("gunmetal", (0, 0, 1.56), (0, 0, 1.69), 0.495, 10, r2=0.455)
    b.ring("rustic_steel", (0, 0, 1.66), (0, 0, 1.72), 0.470, 0.380, 10)

    # 3. Three chunky ribbed canister columns placed BETWEEN the 3 panels (panel_ang + 60 deg).
    for _, angle in _POD_PANEL_ANGLES:
        pang = angle - radians(44) if open_details else angle
        cang = pang + pi / 3.0
        cx, cy = 0.44 * cos(cang), 0.44 * sin(cang)
        out = (cos(cang), sin(cang), 0.0)
        tang = (-sin(cang), cos(cang), 0.0)
        # Main vertical canister body.
        b.box("charcoal", (cx, cy, 1.07), (0.31, 0.33, 0.90), bevel=0.04, rot=(0, 0, cang))
        # Rounded chamfered top cap with ribbed vent pad (enamel/steel, matches sprite!).
        b.box("gunmetal", (cx, cy, 1.54), (0.28, 0.30, 0.14), bevel=0.03, rot=(0, 0, cang))
        b.box("rustic_enamel", (cx * 0.98, cy * 0.98, 1.615), (0.20, 0.22, 0.045), rot=(0, 0, cang))
        # Copper rounded tank heel peeking underneath the canister.
        b.cyl("rustic_copper", (cx * 0.96, cy * 0.96, 0.52), (cx * 0.96, cy * 0.96, 0.65), 0.135, 7)
        # Horizontal ribbed clamp bands across outer face (sharp boxes to stay lean).
        for zrib in (0.82, 1.10, 1.38):
            b.box("iron", (cx + out[0] * 0.015, cy + out[1] * 0.015, zrib),
                  (0.32, 0.35, 0.042), rot=(0, 0, cang))
        # Steel clamping cage frame around mid-height of each canister.
        face_c = (cx + out[0] * 0.165, cy + out[1] * 0.165, 1.04)
        for dt in (-0.115, 0.115):
            b.beam("rustic_steel", add(add(face_c, mul(tang, dt)), (0, 0, -0.18)),
                   add(add(face_c, mul(tang, dt)), (0, 0, 0.18)), 0.026, 0.026, up=out)
        for dz in (-0.16, 0.16):
            b.beam("rustic_steel", add(add(face_c, mul(tang, -0.12)), (0, 0, dz)),
                   add(add(face_c, mul(tang, 0.12)), (0, 0, dz)), 0.024, 0.024, up=out)

        # Exposed interior equipment bay facing each solar panel (especially visible when open!).
        bcx, bcy = 0.39 * cos(pang), 0.39 * sin(pang)
        pout = (cos(pang), sin(pang), 0.0)
        ptang = (-sin(pang), cos(pang), 0.0)
        for k in range(3):
            zk = 0.78 + k * 0.22
            p_a = add((bcx, bcy, zk), mul(ptang, -0.15))
            p_b = add((bcx, bcy, zk), mul(ptang, 0.15))
            b.beam("rustic_steel" if k % 2 == 0 else "gunmetal",
                   add(p_a, mul(pout, 0.03)), add(p_b, mul(pout, 0.03)), 0.028, 0.036, up=pout)
        if open_details:
            curved_pipe(b, "rustic_copper", [
                add((bcx, bcy, 0.72), add(mul(pout, 0.05), mul(ptang, -0.11))),
                add((bcx, bcy, 1.18), add(mul(pout, 0.09), mul(ptang, -0.04))),
                add((bcx, bcy, 1.38), add(mul(pout, 0.05), mul(ptang, 0.09))),
            ], 0.026, n=5, bend_r=0.06, bend_steps=2, flanges=False)
            b.cyl("rustic_blue", add((bcx, bcy, 0.68), add(mul(pout, 0.06), mul(ptang, 0.10))),
                  add((bcx, bcy, 1.30), add(mul(pout, 0.07), mul(ptang, 0.02))), 0.017, 4)

    # Taller neck on the in-flight capsule. Keep the client panel hinge heights.
    neck = 0.0 if open_details else .32
    if neck:
        b.cyl("iron", (0, 0, 1.65), (0, 0, 1.68+neck), .445, 12)
        for _, angle in _POD_PANEL_ANGLES:
            out = (cos(angle), sin(angle), 0)
            b.box("gunmetal", add((0, 0, 1.79), mul(out, .446)),
                  (.085, .318, .215), .027, rot=(0, 0, angle))
            for z in (1.74, 1.81, 1.88):
                b.box("black", add((0, 0, z), mul(out, .49)),
                      (.018, .246, .026), rot=(0, 0, angle))
    _pod_crown(b, neck)


def _pod_crown(b, height):
    # The crown is a self-contained assembly above the canister collar.
    def raised(pt):
        return add(pt, (0, 0, height))

    n_struts = 6
    for k in range(n_struts):
        a0 = k * tau / n_struts
        a1 = (k + 0.5) * tau / n_struts
        a2 = (k + 1.0) * tau / n_struts
        p0 = (0.455 * cos(a0), 0.455 * sin(a0), 1.67)
        p1 = (0.430 * cos(a1), 0.430 * sin(a1), 1.88)
        p2 = (0.455 * cos(a2), 0.455 * sin(a2), 1.67)
        b.cyl("rustic_steel", raised(p0), raised(p1), 0.018, 4)
        b.cyl("rustic_steel", raised(p1), raised(p2), 0.018, 4)
    b.cyl("iron", raised((0, 0, 1.68)), raised((0, 0, 1.86)), 0.34, 8)

    # 5. Domed riveted light-grey steel nose cap (z = 1.82 .. 2.32).
    dome_rings = (
        (1.80, 0.415, "gunmetal"),
        (1.87, 0.468, "rustic_enamel"),
        (2.00, 0.460, "rustic_enamel"),
        (2.14, 0.390, "rustic_enamel"),
        (2.23, 0.275, "charcoal"),
    )
    for (z0, r0, mat), (z1, r1, _) in zip(dome_rings, dome_rings[1:]):
        b.cyl(mat, raised((0, 0, z0)), raised((0, 0, z1)), r0, 12, r2=r1, caps=False)
    # Top light-grey crown collar with dark center recessed antenna hatch port.
    b.ring("rustic_enamel", raised((0, 0, 2.21)), raised((0, 0, 2.285)), .278, .115, 12)
    b.ring("iron", raised((0, 0, 2.24)), raised((0, 0, 2.295)), .143, .115, 12)
    b.cyl("black", raised((0, 0, 2.16)), raised((0, 0, 2.245)), .118, 8)
    for a in (radians(20), radians(140), radians(260)):
        b.box("gunmetal", raised((.435*cos(a), .435*sin(a), 2.02)), (.065, .18, .14), rot=(0, 0, a))
        b.cyl("black", raised((.41*cos(a+.35), .41*sin(a+.35), 2.06)),
              raised((.48*cos(a+.35), .48*sin(a+.35), 2.06)), .036, 5)
    for k in range(6):
        a = k*tau/6+.3
        b.cyl("rustic_steel", raised((.45*cos(a), .45*sin(a), 1.94)),
              raised((.49*cos(a), .49*sin(a), 1.94)), .017, 4)


# ---------------------------------------------------------------------------
# 1. Cargo Pod (1.2x1.2, sink 0.9, animated antenna/flame/3 panels)
# ---------------------------------------------------------------------------

def build_cargo_pod(profile="zenith"):
    """Factorio 2.1 HR cargo-pod with exact animated node pivots."""
    m = Model("cargo-pod", seconds=2.0)
    _add_pod_core(m.body, open_details=False)

    # Exact animated antenna pivot (0, 2.2, 0) in Godot -> (0, 0, 2.2) in forge.
    p_ant = m.part("anim_antenna", pivot=_to_forge(CARGO_POD_PIVOTS_GODOT["anim_antenna"]))
    # At rest the client lowers this by 0.30 into the crown's 0.115 guide.
    p_ant.cyl("rustic_steel", (0, 0, 2.41), (0, 0, 2.804), .021, 8)
    p_ant.cyl("rustic_enamel", (0, 0, 2.792), (0, 0, 2.85), .053, 8, r2=.082)

    # Exact animated thruster flame pivot (0, 0, 0).
    p_flame = m.part("anim_flame", pivot=_to_forge(CARGO_POD_PIVOTS_GODOT["anim_flame"]))
    p_flame.cyl("hot", (0, 0, 0.00), (0, 0, -0.58), 0.255, 10, r2=0.125, caps=True)
    p_flame.cyl("hot", (0, 0, -0.54), (0, 0, -0.88), 0.125, 10, r2=0.018, caps=True)
    p_flame.cyl("lamp", (0, 0, 0.00), (0, 0, -0.44), 0.165, 8, r2=0.042, caps=True)

    # Exact 3 animated side panels hanging closed along the capsule flanks.
    for name, ang in _POD_PANEL_ANGLES:
        pivot = _to_forge(CARGO_POD_PIVOTS_GODOT[name])
        part = m.part(name, pivot=pivot)
        out, tang = (cos(ang), sin(ang), 0), (-sin(ang), cos(ang), 0)
        m.body.beam("iron", sub(pivot, mul(out, .24)), pivot, .15, .08)
        part.cyl("rustic_steel", sub(pivot, mul(tang, .185)), add(pivot, mul(tang, .185)), .044, 8)
        _add_pod_panel_geom(part, pivot, ang, panel_len=1.045, width=.441,
                            mat_outer="rustic_green", mat_inner="rustic_blue", mat_frame="iron")

    return m


# ---------------------------------------------------------------------------
# 2. Cargo Pod Container (3.3x2.8, static landed pod with open solar petals)
# ---------------------------------------------------------------------------

def build_cargo_pod_container(profile="zenith"):
    """Factorio 2.1 HR cargo-pod-container (pod-landing.png): upright open pod with
    deployed steel-blue solar/petal panels, top whip antennas, and exposed bays."""
    m = Model("cargo-pod-container", seconds=2.0)
    b = m.body
    _add_pod_core(b, open_details=True)

    # Landed panels lean down from the skirt. The outer bumper stops above ground.
    for _, angle in _POD_PANEL_ANGLES:
        ang = angle - radians(44)
        out = (cos(ang), sin(ang), 0)
        tang = (-sin(ang), cos(ang), 0)
        hinge = add(mul(out, .505), (0, 0, .672))
        opening = radians(61)
        _add_pod_panel_geom(b, hinge, ang, open_angle=opening, panel_len=1.22,
                            width=.464, thick=.056, mat_outer="vessel",
                            mat_inner="charcoal", mat_frame="rustic_enamel", detailed=True)
        direction = add(mul(out, sin(opening)), (0, 0, -cos(opening)))
        upper = cross(direction, tang)
        b.beam("iron", add(hinge, mul(out, -.135)), hinge, .185, .072)
        b.cyl("iron", add(mul(out, .291), (0, 0, .447)),
              add(hinge, mul(direction, .34)), .023, 5)
        for dx in (-.115, 0, .115):
            p = add(add(hinge, mul(direction, 1.183)), mul(upper, .035))
            b.beam("black", add(p, mul(tang, dx-.035)), add(p, mul(tang, dx+.035)), .073, .012, up=upper)

    # Deployed whip antennas + mini dish matching pod-landing.png silhouette.
    dish_dir = (cos(radians(142)), sin(radians(142)), 0.0)
    mast_base = (0.36 * dish_dir[0], 0.36 * dish_dir[1], 2.02)
    mast_tip = (1.02 * dish_dir[0], 1.02 * dish_dir[1], 2.66)
    b.cyl("rustic_steel", mast_base, mast_tip, 0.017, 4)
    b.cyl("rustic_enamel", add(mast_tip, (-0.01, -0.01, -0.01)),
          add(mast_tip, (0.04 * dish_dir[0], 0.04 * dish_dir[1], 0.07)), 0.115, 8, r2=0.145)
    b.cyl("charcoal", mast_tip, add(mast_tip, (0.02 * dish_dir[0], 0.02 * dish_dir[1], 0.09)), 0.032, 5)
    # Two secondary whip antennas with red warning beacon tips.
    for wa, wz_end, wr_end in ((radians(2), 2.03, 1.12), (radians(210), 1.89, .69)):
        p0 = (0.40 * cos(wa), 0.40 * sin(wa), 2.00)
        p1 = (wr_end * cos(wa), wr_end * sin(wa), wz_end)
        b.cyl("rustic_steel", p0, p1, 0.015, 4)
        b.cyl("signal_red", add(p1, (0, 0, -0.01)), add(p1, (0.03 * cos(wa), 0.03 * sin(wa), 0.02)), 0.030, 5)

    # Small recessed collar base plate grounding the copper thruster nozzle solidly at z=0.
    b.ring("iron", (0, 0, 0.00), (0, 0, 0.035), 0.325, 0.255, 12)
    return m


# ---------------------------------------------------------------------------
# 3. Landing Pad Unloading Bay (4.3x5.0, brick-red housing, copper duct, arm)
# ---------------------------------------------------------------------------

def build_landing_pad_unloading_bay(profile="zenith"):
    """Factorio 2.1 HR landing-pad-unloading-bay (extractor-n-1/n-4.png)."""
    m = Model("landing-pad-unloading-bay", seconds=2.0)
    b = m.body

    # The housing, duct and arm are stationary in all four extractor layers.

    # 1. Heavy weathered iron deck slab + notched southern apron under extractor arm.
    b.box("charcoal", (0.0, -0.02, 0.09), (3.88, 4.18, 0.18), bevel=0.03)
    b.box("deck", (-0.82, -2.14, 0.07), (1.72, 0.44, 0.14), bevel=0.02)
    b.box("iron", (0.0, 0.0, 0.175), (3.62, 3.88, 0.035))
    # Corner grating / bolted deck flange plates.
    for sx in (-1.66, 1.66):
        for sy in (-1.78, 1.78):
            b.box("collar", (sx, sy, 0.19), (0.34, 0.34, 0.05), bevel=0.01)
            b.cyl("rustic_steel", (sx, sy, 0.20), (sx, sy, 0.24), 0.038, 6)

    # 2. Side olive-green padded bumpers flanking east and west walls.
    for sgn in (-1.0, 1.0):
        b.box("rustic_olive", (sgn * 1.88, 0.56, 0.72), (0.36, 1.72, 0.96), bevel=0.10, rot=(0, sgn * 0.12, 0))
        b.box("charcoal", (sgn * 1.98, 0.56, 0.40), (0.14, 1.48, 0.32), bevel=0.04)
        # Side clamping bars & conduit loops hugging the bumper flanks.
        for yy in (0.05, 0.56, 1.08):
            b.box("iron", (sgn * 1.94, yy, 0.92), (0.28, 0.10, 0.54), bevel=0.015)
        curved_pipe(b, "hose_crimson", [
            (sgn * 1.78, 1.46, 1.38),
            (sgn * 2.02, 1.24, 1.18),
            (sgn * 1.98, 0.86, 0.62),
        ], 0.048, n=6, bend_r=0.10, flanges=False)

    # 3. Massive rear muted brick-red industrial steel housing (north half, +Y).
    b.box("rustic_red", (0.0, 1.28, 1.02), (3.56, 1.48, 1.66), bevel=0.09)
    b.box("rustic_sienna", (0.0, 1.88, 1.00), (3.18, 0.44, 1.50), bevel=0.06)
    # Chunky chamfered top parapet rim framing the recessed top machinery bay.
    b.box("rustic_red", (0.0, 0.90, 1.84), (3.24, 0.56, 0.24), bevel=0.05)
    b.box("rustic_red", (-1.38, 1.44, 1.84), (0.48, 0.82, 0.24), bevel=0.04)
    b.box("rustic_red", (1.38, 1.44, 1.84), (0.48, 0.82, 0.24), bevel=0.04)
    b.box("charcoal", (0.0, 1.48, 1.68), (2.48, 0.84, 0.14))
    # Center front raised control cap & 3 iconic vertical louver slots.
    b.box("rustic_red", (0.42, 0.66, 1.58), (0.86, 0.48, 0.42), bevel=0.04)
    for k in range(3):
        lx = 0.22 + k * 0.20
        b.box("black", (lx, 0.51, 1.22), (0.08, 0.06, 0.34))
    # Riveted steel bolts across rear top block & front flange.
    _rivet_line(b, "rustic_steel", (-1.35, 0.53, 1.72), (-0.15, 0.53, 1.72), 5, r=0.022, normal=(0, -1, 0))
    _rivet_line(b, "rustic_steel", (0.95, 0.53, 1.72), (1.50, 0.53, 1.72), 3, r=0.022, normal=(0, -1, 0))
    # Small perforated vent grille on right front shoulder.
    b.box("charcoal", (1.22, 0.53, 1.46), (0.36, 0.04, 0.24))
    for gx in range(4):
        for gz in range(3):
            b.cyl("black", (1.09 + gx * 0.086, 0.51, 1.39 + gz * 0.07),
                  (1.09 + gx * 0.086, 0.54, 1.39 + gz * 0.07), 0.022, 4)

    # Top recessed machinery: curved copper drum, steel chimney filter & twin blue canisters.
    b.box("brown", (-0.52, 1.44, 1.88), (0.76, 0.78, 0.38), bevel=0.09)
    b.box("collar", (-0.42, 1.20, 1.98), (0.32, 0.24, 0.14), bevel=0.02)
    b.cyl("gunmetal", (0.68, 1.56, 1.70), (0.68, 1.56, 2.08), 0.14, 10)
    b.ring("rustic_steel", (0.68, 1.56, 2.04), (0.68, 1.56, 2.13), 0.165, 0.10, 10)
    for bx in (1.16, 1.42):
        b.cyl("vessel", (bx, 1.66, 1.68), (bx, 1.66, 2.06), 0.095, 8)
        b.cyl("rustic_brass", (bx, 1.66, 2.04), (bx, 1.66, 2.11), 0.06, 6)
    # Curved steel hand-pipe looping along top-left face of housing.
    curved_pipe(b, "rustic_steel", [
        (-1.12, 0.52, 1.15), (-1.12, 0.44, 1.58), (-0.65, 0.44, 1.64),
    ], 0.048, n=6, bend_r=0.09, flanges=True, flange_mat="iron")
    curved_pipe(b, "gunmetal", [
        (-0.98, 0.52, 1.10), (-0.98, 0.42, 1.44), (-0.52, 0.42, 1.48),
    ], 0.036, n=6, bend_r=0.07, flanges=False)

    # 4. Recessed bay floor details: twin recessed dark hatches + central manifold drum.
    for hx in (-0.64, -0.18):
        b.box("iron", (hx, -0.68, 0.26), (0.40, 0.40, 0.16), bevel=0.02)
        b.cyl("gunmetal", (hx, -0.68, 0.33), (hx, -0.68, 0.38), 0.155, 10)
        b.cyl("charcoal", (hx, -0.68, 0.37), (hx, -0.68, 0.40), 0.11, 8)
    # Angled cylindrical dark-iron tank / separator drum nestled left of the big copper duct.
    b.cyl("gunmetal", (0.28, -0.45, 0.62), (0.36, 0.35, 0.72), 0.33, 12)
    b.cyl("iron", (0.27, -0.52, 0.60), (0.28, -0.42, 0.62), 0.26, 12)
    for dt in (0.28, 0.68):
        p_mid = _lerp3((0.28, -0.45, 0.62), (0.36, 0.35, 0.72), dt)
        b.ring("charcoal", add(p_mid, (0, -0.04, 0)), add(p_mid, (0, 0.04, 0)), 0.35, 0.31, 12)
    # Corrugated dark flex pipe descending into the drum bay.
    curved_pipe(b, "charcoal", [
        (-0.18, 0.88, 1.18), (0.04, 0.56, 0.96), (0.22, 0.22, 0.84),
    ], 0.115, n=8, bend_r=0.14, flange_mat="rustic_steel", flanges=True)

    # 5. Massive exposed weathered bronze/copper curved rectangular duct (right side, +X).
    b.box("brown", (0.86, 0.34, 1.18), (0.76, 0.96, 0.72), bevel=0.12, rot=(-0.22, 0, 0))
    b.box("rustic_copper", (0.86, -0.14, 0.92), (0.78, 0.80, 0.68), bevel=0.12, rot=(-0.56, 0, 0))
    b.box("brown", (1.12, -0.68, 0.64), (1.02, 0.64, 0.64), bevel=0.14, rot=(0, 0, -0.38))
    b.box("rustic_sienna", (1.36, -0.96, 0.52), (0.64, 0.56, 0.56), bevel=0.10, rot=(0, 0, -0.22))
    # Bolted riveted steel cuff strap wrapping the curved bronze duct.
    b.box("collar", (0.88, -0.30, 0.88), (0.84, 0.24, 0.74), bevel=0.04, rot=(-0.50, 0, 0))
    b.box("rustic_steel", (1.22, -0.02, 1.10), (0.22, 0.34, 0.12), bevel=0.02, rot=(0, 0.45, 0))
    # Secondary copper/brown saddle chute on left-center upper recess.
    b.box("brown", (-0.54, 0.36, 1.24), (0.62, 0.68, 0.56), bevel=0.10, rot=(-0.25, 0, 0))
    b.box("deck", (-0.54, 0.14, 1.02), (0.70, 0.52, 0.42), bevel=0.06)
    # Pair of dark gunmetal curved exhaust pipes entering from the east flank.
    for dy, dz in ((0.06, 0.98), (0.26, 0.78)):
        curved_pipe(b, "gunmetal", [
            (1.24, dy, dz), (1.62, dy - 0.12, dz - 0.12), (1.92, dy - 0.38, dz - 0.32),
        ], 0.072, n=7, bend_r=0.12, flange_mat="iron", flanges=True)

    # 6. Worm-gear drive shaft & toothed wheel bridging left shoulder to central bay.
    b.cyl("iron", (-1.18, 0.08, 0.92), (-0.02, 0.08, 0.92), 0.135, 10)
    for k in range(9):
        kx = -1.04 + k * 0.10
        b.ring("rustic_steel" if k % 2 == 0 else "gunmetal", (kx - 0.02, 0.08, 0.92), (kx + 0.02, 0.08, 0.92),
               0.165, 0.125, 10)
    gear_wheel(b, (-0.54, 0.08, 0.92), (1, 0, 0), 14, 0.036, 0.14, 0.14, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="iron")
    b.box("rustic_red", (-0.30, 0.08, 0.92), (0.24, 0.36, 0.42), bevel=0.04)

    # 7. Chunky articulated brick-red extractor arm on the left flank (-X, -Y).
    b.box("rustic_red", (-1.50, 0.38, 1.02), (0.64, 0.88, 0.92), bevel=0.06)
    # Hinged shoulder knuckle bridging upper arm base solidly to the forward boom.
    b.cyl("gunmetal", (-1.70, -0.06, 1.04), (-1.12, -0.06, 1.04), 0.21, 10)
    b.ring("rustic_red", (-1.56, -0.06, 1.04), (-1.22, -0.06, 1.04), 0.24, 0.18, 10)
    # Massive forward-extending tapered arm boom with riveted steel collar wrap.
    b.box("rustic_red", (-1.30, -0.88, 0.86), (0.76, 1.66, 0.78), bevel=0.14, rot=(-0.16, 0, 0.18))
    b.box("deck", (-1.35, -0.72, 0.92), (0.82, 0.58, 0.70), bevel=0.05, rot=(-0.16, 0, 0.18))
    b.box("gunmetal", (-1.22, -1.20, 0.86), (0.48, 0.68, 0.38), bevel=0.05, rot=(-0.16, 0, 0.18))
    # Lower claw jaw / bumper nose reaching down to the notched apron.
    b.cyl("charcoal", (-1.14, -1.64, 0.34), (-1.14, -1.64, 0.78), 0.30, 10)
    b.box("rustic_red", (-1.12, -1.52, 0.66), (0.48, 0.56, 0.48), bevel=0.10, rot=(-0.10, 0, 0.18))
    _rivet_line(b, "rustic_steel", (-1.62, -1.26, 1.00), (-1.08, -1.48, 0.94), 5, r=0.020, normal=(-0.9, 0, 0.4))

    # 8. Front lower brick-red bumper blocks & exposed rotary turntable gear.
    # Center-left rotary gear bay.
    b.box("deck", (-0.32, -1.32, 0.32), (0.86, 0.84, 0.34), bevel=0.04)
    gear_wheel(b, (-0.32, -1.34, 0.52), (0, 0, 1), 16, 0.042, 0.14, 0.22, spokes=4,
               rim_mat="iron", face_mat="gunmetal", hub_mat="brown")
    b.cyl("rustic_brass", (-0.32, -1.34, 0.56), (-0.32, -1.34, 0.66), 0.12, 10)
    b.cyl("rustic_steel", (-0.32, -1.34, 0.65), (-0.32, -1.34, 0.74), 0.042, 6)
    # Front-center red housing block.
    b.box("rustic_red", (-0.28, -1.78, 0.46), (0.88, 0.46, 0.56), bevel=0.06)
    b.box("charcoal", (-0.28, -1.80, 0.73), (0.46, 0.22, 0.05))
    # Right-side sweeping red curved corner bumper protecting the copper duct exit.
    b.box("rustic_red", (0.98, -1.62, 0.48), (1.36, 0.66, 0.62), bevel=0.09, rot=(0, 0, -0.06))
    b.box("rustic_sienna", (1.58, -1.32, 0.46), (0.46, 0.88, 0.58), bevel=0.08, rot=(0, 0, 0.24))
    b.box("charcoal", (1.52, -0.82, 0.68), (0.28, 0.72, 0.78), bevel=0.06)
    for bx in (0.46, 0.76, 1.06):
        b.box("iron", (bx, -1.36, 0.62), (0.12, 0.16, 0.14), bevel=0.02)

    _extractor_services(b)
    return m


def _extractor_services(b):
    # Reinforced rear connections, paired hoses and the two ribbed guide beds
    # are most exposed on the south-facing installation.
    for s in (-1, 1):
        x = s*.921
        b.box("iron", (x, 2.123, .89), (1.22, .093, 1.342), .032)
        for i in range(6):
            b.box("deck", (x, 2.19, .371+.17*i), (1.056, .063, .086))
        for dx in (-.486, .486):
            b.box("gunmetal", (x+dx, 2.222, .87), (.08, .084, 1.224))
        b.pipe("black", [(s*1.522, 1.641, 1.83), (s*1.522, 1.853, 2.052),
                         (s*1.522, 2.18, 1.82), (s*1.522, 2.328, .61),
                         (s*1.23, 2.328, .42), (s*.828, 2.177, .41)], .069, 8)
        b.pipe("rustic_olive", [(s*1.454, 1.65, 1.91), (s*1.396, 2.16, 1.772),
                                (s*1.317, 2.343, 1.272), (s*.995, 2.248, 1.074),
                                (s*.948, 2.13, .78)], .042, 6)
        for i in range(4):
            xx = s*(.122+.092*i)
            b.cyl("collar", (xx, 2.182, .226), (xx, 2.184, 1.67), .042, 6)
        for yy in (.835, 1.34, 1.752):
            b.cyl("iron", (s*1.48, yy, 1.946), (s*1.48, yy, 1.993), .053, 6)
    for z in (.328, 1.545):
        b.box("iron", (0, 2.156, z), (.954, .169, .091))
    # Exposed supply pipes bridge the left roof and the central slotted controller.
    for j in range(2):
        x = -1.12+.151*j
        b.pipe("collar", [(x, .451, 1.28), (x, .465, 1.893), (x, .647+j*.127, 2.054),
                          (-.901, .775+j*.127, 2.054), (.169, .775+j*.127, 2.054),
                          (.231, .775+j*.127, 1.911)], .042, 7)
    b.box("rustic_red", (.435, .715, 2.004), (.68, .526, .203), .05)
    for k in range(3):
        b.box("black", (.227+k*.193, .453, 1.906), (.083, .04, .25))
    for x in (.238, .637):
        b.cyl("gunmetal", (x, .734, 2.10), (x, .734, 2.145), .049, 6)
    # Valve cover, stepped duct seams and the band over the red arm.
    b.box("gunmetal", (-1.216, -1.299, 1.337), (.412, .447, .095), .03, (-.16, 0, .18))
    for x in (-1.435, -1.002):
        for y in (-1.421, -1.112):
            b.cyl("iron", (x, y, 1.266), (x, y, 1.371), .032, 6)
    for y in (.156, .369):
        b.box("gunmetal", (.869, y, 1.565-(y-.156)*.207), (.788, .051, .091), .011)
    b.pipe("rustic_copper", [(1.245, .016, 1.22), (1.54, -.18, 1.12),
                             (1.628, -.536, .876), (1.58, -.798, .722)], .075, 8)


# ---------------------------------------------------------------------------
# 4. Rail Support (3.0x3.0, top_y_max = 4.55, top_x_span = [-1.1, 1.1])
# ---------------------------------------------------------------------------

def build_rail_support(profile="zenith"):
    """Factorio 2.1 HR elevated-rail-pylon matching placeholders/rail-support.glb
    exact saddle height (top z = 4.55, x span = [-1.10, 1.10])."""
    m = Model("rail-support", seconds=2.0)
    b = m.body

    # 1. Heavy octagonal sloped weathered concrete foundation mound (z = 0.0..1.52).
    def _oct(r, ch, z):
        return [
            (-r + ch, -r, z), (r - ch, -r, z), (r, -r + ch, z), (r, r - ch, z),
            (r - ch, r, z), (-r + ch, r, z), (-r, r - ch, z), (-r, -r + ch, z),
        ]

    b.prism("rustic_concrete", _oct(1.83, 0.58, 0.00), (0, 0, 0.30))
    b.prism("concrete", _oct(1.635, 0.48, 0.30), (0, 0, 0.34))
    b.prism("rustic_concrete", _oct(1.47, 0.42, 0.64), (0, 0, 0.42))
    b.prism("grey", _oct(1.28, 0.36, 1.06), (0, 0, 0.38))
    b.prism("rustic_concrete", _oct(1.12, 0.30, 1.44), (0, 0, 0.14))
    # Central dark recessed floor plate inside the steel pier cage.
    b.box("charcoal", (0, 0, 1.56), (1.72, 1.48, 0.08), bevel=0.02)

    # 8 heavy radial stepped concrete buttresses around the mound.
    buttress_angles = [radians(a) for a in (22.5, 67.5, 112.5, 157.5, 202.5, 247.5, 292.5, 337.5)]
    for k, a in enumerate(buttress_angles):
        ca, sa = cos(a), sin(a)
        b.box("rustic_concrete", (1.62 * ca, 1.62 * sa, 0.28), (0.64, 0.38, 0.56), bevel=0.05, rot=(0, 0, a))
        b.box("grey", (1.36 * ca, 1.36 * sa, 0.72), (0.56, 0.34, 0.66), bevel=0.04, rot=(0, 0, a))
        # Red riveted steel anchor strap climbing each buttress outside the concrete steps!
        b.box("rustic_red", (1.82 * ca, 1.82 * sa, 0.18), (0.36, 0.30, 0.34), bevel=0.03, rot=(0, 0, a))
        # External tie plates follow the batter of the stone, from the existing
        # shoe to the collar. Flashed joints stay proud of each course.
        def radial(r, z):
            return (r*ca, r*sa, z)

        b.beam("concrete", radial(1.80,.27), radial(1.24,1.42), .40,.21, up=(ca,sa,.52))
        b.beam("red", radial(1.94,.27), radial(1.32,1.47), .21,.10, up=(ca,sa,.52))
        for r, z in ((1.84,.53), (1.63,.94), (1.43,1.33)):
            b.box("rustic_red", radial(r,z), (.16,.295,.135), rot=(0,0,a))
            b.cyl("steel", radial(r+.07,z), radial(r+.097,z), .034, 6)
        # Bare pale stone below the anchor.
        b.box("concrete", radial(1.785,.106), (.345,.39,.212), .033, rot=(0,0,a))

    # Continuous riveted red steel collar band strapping the upper concrete mound (z=1.24..1.42).
    b.prism("red", _oct(1.305, 0.34, 1.24), (0, 0, 0.18))
    b.prism("rustic_concrete", _oct(1.18, 0.32, 1.22), (0, 0, 0.24))  # core inside collar
    for a in buttress_angles:
        b.box("rustic_sienna", (1.22 * cos(a), 1.22 * sin(a), 1.33), (0.14, 0.32, 0.24), bevel=0.02, rot=(0, 0, a))
        b.cyl("rustic_steel", (1.30 * cos(a), 1.30 * sin(a), 1.36), (1.33 * cos(a), 1.33 * sin(a), 1.36), 0.022, 4)

    # Stagger the vertical joints of the exposed stone courses.
    for k in range(4):
        a = k*pi/2
        for r,z,dx in ((1.83,.155,.22), (1.635,.47,-.16), (1.47,.85,.14)):
            b.box("charcoal", (r*cos(a)-dx*sin(a), r*sin(a)+dx*cos(a), z),
                  (.012,.023,.29), rot=(0,0,a))

    # 2. Iconic arched dark-crimson riveted steel gantry cage (z = 1.40 .. 2.52).
    # 4 corner angled steel piers.
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            p_bot = (sx * 1.10, sy * 0.96, 1.42)
            p_top = (sx * 0.96, sy * 0.80, 2.50)
            b.beam("rustic_red", p_bot, p_top, 0.30, 0.28, up=(sx, sy, 0))
            b.beam("hose_crimson", (sx * 1.00, sy * 0.86, 1.42), (sx * 0.86, sy * 0.72, 2.48),
                   0.16, 0.22, up=(sx, sy, 0))
            # Cover strap and rivets on the bevel.
            b.beam("red", (sx*1.19, sy*1.01, 1.43), (sx*1.05, sy*.87, 2.49),
                   .23, .088, up=(sx, sy, 0))
            _rivet_line(b, "rustic_steel", (sx * 1.22, sy * 1.04, 1.56), (sx * 1.08, sy * 0.90, 2.40),
                        5, r=0.032, normal=(sx, sy, 0))

    # Arched top spandrel walls on North/South (Y) and East/West (X) faces.
    def _arch_wall_y(sy):
        y0 = sy * 0.80
        thick = sy * 0.14
        pts = [
            (-0.98, y0, 1.88), (-0.64, y0, 1.88), (-0.54, y0, 2.12), (-0.32, y0, 2.26),
            (0.0, y0, 2.30), (0.32, y0, 2.26), (0.54, y0, 2.12), (0.64, y0, 1.88),
            (0.98, y0, 1.88), (0.98, y0, 2.50), (-0.98, y0, 2.50),
        ]
        b.prism("red", pts, (0, thick, 0))
        _rivet_line(b, "rustic_steel", (-0.82, y0 + thick * 1.02, 2.42), (0.82, y0 + thick * 1.02, 2.42),
                    7, r=0.020, normal=(0, sy, 0))

    def _arch_wall_x(sx):
        x0 = sx * 0.94
        thick = sx * 0.14
        pts = [
            (x0, -0.82, 1.86), (x0, -0.52, 1.86), (x0, -0.44, 2.10), (x0, -0.24, 2.24),
            (x0, 0.0, 2.28), (x0, 0.24, 2.24), (x0, 0.44, 2.10), (x0, 0.52, 1.86),
            (x0, 0.82, 1.86), (x0, 0.82, 2.50), (x0, -0.82, 2.50),
        ]
        b.prism("red", pts, (thick, 0, 0))
        _rivet_line(b, "rustic_steel", (x0 + thick * 1.02, -0.68, 2.42), (x0 + thick * 1.02, 0.68, 2.42),
                    6, r=0.020, normal=(sx, 0, 0))

    _arch_wall_y(-1.0)
    _arch_wall_y(1.0)
    _arch_wall_x(-1.0)
    _arch_wall_x(1.0)

    # Interior structural floor cross-beams & dark-iron stabilizer X-brace.
    for sy in (-0.66, 0.66):
        b.beam("rustic_sienna", (-0.88, sy, 2.22), (0.88, sy, 2.22), 0.14, 0.18, up=Z)
    _x_brace(b, "iron", (-0.72, -0.62, 1.62), (0.72, -0.62, 1.62),
             (0.72, 0.62, 1.62), (-0.72, 0.62, 1.62), width=0.10, depth=0.08, up=Z)

    # 3. Four heavy vertical coiled suspension springs rising from cage corners (z=2.34..3.16).
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            px, py = sx * 0.88, sy * 0.72
            b.box("iron", (px, py, 2.38), (0.30, 0.30, 0.14), bevel=0.02)
            _coil_spring(b, "steel", "gunmetal", (px, py, 2.44), (px, py, 3.16),
                         r_coil=0.115, r_wire=0.027, turns=6, segs_per_turn=6)

    # 4. Central vertical slatted H-truss mast columns (rising from floor to top axle z=4.04).
    for sx in (-1.0, 1.0):
        mx = sx * 0.72
        b.box("rustic_sienna", (mx, 0.0, 1.66), (0.28, 0.44, 0.24), bevel=0.02)
        for dy in (-0.11, 0.11):
            b.beam("rustic_red", (mx, dy, 1.72), (mx, dy, 4.02), 0.09, 0.12, up=(sx, 0, 0))
        for kz in range(7):
            zz = 1.88 + kz * 0.32
            b.beam("iron", (mx, -0.11, zz), (mx, 0.11, zz), 0.055, 0.075, up=(sx, 0, 0))
        # Central pivot bearing hub connecting mast to upper cradle arms (z=3.92).
        b.cyl("iron", (sx * 0.64, 0.0, 3.92), (sx * 0.96, 0.0, 3.92), 0.19, 10)
        b.cyl("rustic_steel", (sx * 0.82, 0.0, 3.92), (sx * 1.00, 0.0, 3.92), 0.115, 10)

    # 5. Twin side lower rocker/pivot diamond beams sitting atop the corner springs (z=3.06..3.48).
    for sx in (-1.0, 1.0):
        rx = sx * 0.88
        rocker = [
            (rx - sx * 0.07, -0.94, 3.14), (rx - sx * 0.07, 0.94, 3.14),
            (rx - sx * 0.07, 0.94, 3.28), (rx - sx * 0.07, 0.12, 3.48),
            (rx - sx * 0.07, -0.12, 3.48), (rx - sx * 0.07, -0.94, 3.28),
        ]
        b.prism("red", rocker, (sx * 0.14, 0, 0))
        # Iconic central circular steel bearing logo/hub on the outer face of each rocker!
        b.cyl("rustic_steel", (sx * 0.94, 0.0, 3.28), (sx * 0.99, 0.0, 3.28), 0.145, 12)
        b.cyl("charcoal", (sx * 0.97, 0.0, 3.28), (sx * 1.005, 0.0, 3.28), 0.105, 12)
        b.cyl("rustic_chrome", (sx * 0.99, 0.0, 3.28), (sx * 1.02, 0.0, 3.28), 0.055, 8)
        for dy in (-0.72, 0.72):
            b.cyl("rustic_steel", (sx * 0.95, dy, 3.21), (sx * 0.99, dy, 3.21), 0.036, 6)

    # 6. Upper twin cradle saddle rails (x span = [-1.10, +1.10], exact top z = 4.55!).
    for sx in (-1.0, 1.0):
        cx0 = sx * 0.94
        thick = sx * 0.16  # outer face hits exactly ±1.10!
        # Two angled cantilever cradle wings flanking the central axle hub.
        for sy in (-1.0, 1.0):
            wing = [
                (cx0, sy * 0.10, 4.10),
                (cx0, sy * 1.72, 4.22),
                (cx0, sy * 1.72, 4.55),
                (cx0, sy * 0.10, 4.44),
            ]
            b.prism("red", wing, (thick, 0, 0))
            # Tapered fishplate below each wing, with a pin through the angled brace.
            web = [(sx*.99, sy*y, z) for y, z in
                   ((.40,4.145), (.72,3.99), (.98,3.99), (1.52,4.25), (.40,4.30))]
            b.prism("rustic_red", web, (sx*.095,0,0))
            b.cyl("steel", (sx*.95, sy*.814, 4.11), (sx*1.10, sy*.814, 4.11), .052, 8)
            # Rivet cluster at wing tip & middle joint.
            _rivet_line(b, "rustic_steel", (sx * 1.10, sy * 0.34, 4.30), (sx * 1.10, sy * 1.50, 4.38),
                        5, r=0.020, normal=(sx, 0, 0))
            # Diagonal steel brace strut from lower central mast up to wing underside.
            b.beam("rustic_sienna", (sx * 0.94, sy * 0.14, 3.44), (sx * 0.96, sy * 0.88, 4.24),
                   0.12, 0.14, up=(sx, 0, 0))
        # Central pivot splice clamping the twin wings cleanly together.
        b.box("rustic_sienna", (sx * 1.01, 0.0, 4.24), (0.16, 0.34, 0.40), bevel=0.02)
        b.cyl("rustic_steel", (sx * 1.06, 0.0, 4.24), (sx * 1.10, 0.0, 4.24), 0.085, 8)

    # 7. Four curved steel U-shaped cross tie-rods spanning between the left & right cradle arms.
    for yy, zz_mid in ((-1.46, 4.18), (-0.54, 4.12), (0.54, 4.12), (1.46, 4.18)):
        rod_pts = [
            (-0.98, yy, zz_mid + 0.18),
            (-0.78, yy, zz_mid + 0.02),
            (-0.56, yy, zz_mid - 0.02),
            (0.56, yy, zz_mid - 0.02),
            (0.78, yy, zz_mid + 0.02),
            (0.98, yy, zz_mid + 0.18),
        ]
        curved_pipe(b, "steel", rod_pts, 0.042, n=6, bend_r=0.14, flanges=False)
        for sx in (-1.0, 1.0):
            b.cyl("rustic_steel", (sx * 0.92, yy, zz_mid + 0.18), (sx * 1.02, yy, zz_mid + 0.18), 0.068, 6)

    # Lower horizontal stabilizer tie-bars crossing beneath the deck cradle.
    for yy in (-0.84, 0.84):
        b.cyl("gunmetal", (-0.88, yy, 2.58), (0.88, yy, 2.58), 0.045, 6)

    return m


# ---------------------------------------------------------------------------
# 5. Rail Ramp (3.6x16.0, ground +Z -> elevated -Z, exact z_profile <= 4.945)
# ---------------------------------------------------------------------------

def _add_sleeper_and_plates(b, fy, h_top, slope):
    """Build one yellow/ochre wooden sleeper perpendicular to the rail curve with tie-plates."""
    ang_x = atan2(slope, 1.0)
    up_n = unit((0.0, -slope, 1.0))
    # Clamp sleeper bottom cleanly above ground (z >= 0.000) even when rotated on curve entry.
    half_drop = 0.135 * abs(sin(ang_x)) + 0.044 * abs(cos(ang_x))
    dz_slp = max(half_drop + 0.004 - h_top, -0.112)
    c_slp = (0.0, fy + up_n[1] * dz_slp, max(half_drop + 0.004, h_top + up_n[2] * dz_slp))
    b.box("rustic_yellow", c_slp, (2.04, 0.27, 0.088), rot=(ang_x, 0.0, 0.0))
    b.box("ochre", add(c_slp, mul(up_n, 0.038)), (1.96, 0.22, 0.018), rot=(ang_x, 0.0, 0.0))
    # Bolted steel tie-plates & rail clip fasteners under each rail.
    for sx in (-1.0, 1.0):
        px = sx * _RAIL_HALF_GAUGE
        p_pl = add((px, c_slp[1], c_slp[2]), mul(up_n, 0.048))
        b.box("iron", p_pl, (0.28, 0.24, 0.022), rot=(ang_x, 0.0, 0.0))
        for dx in (-0.095, 0.095):
            bolt_p = add(p_pl, (dx, 0.0, 0.014))
            # A bent keeper grips the rail foot beside each fastening.
            direction = 1 if dx > 0 else -1
            toe = add(p_pl,(direction*.057, 0, .017))
            b.beam("steel", bolt_p, toe, .058, .016, up=up_n)
            b.cyl("rustic_steel", add(bolt_p, mul(up_n, -0.010)), add(bolt_p, mul(up_n, 0.018)), 0.019, 4)


def _add_swept_rail(b, x_center, y_pts):
    """Build a continuous smooth steel rail (foot + web + bright running head) along y_pts."""
    # Profile offsets in (dx, dn) where dn is along curve normal (relative to rail top = 0).
    prof_head = ((-0.036, -0.036), (0.036, -0.036), (0.032, 0.0), (-0.032, 0.0))
    prof_foot = ((-0.068, -0.088), (0.068, -0.088), (0.032, -0.036), (-0.032, -0.036))

    def ring_at(fy, prof):
        h = _ramp_h(fy)
        sl = _ramp_slope(fy)
        n = unit((0.0, -sl, 1.0))
        return [(p[0], p[1], max(0.02, p[2])) for dx, dn in prof for p in (add((x_center + dx, fy, h), mul(n, dn)),)]

    for mat_top, mat_side, prof in (("rustic_chrome", "rustic_steel", prof_head), ("iron", "iron", prof_foot)):
        rings = [ring_at(fy, prof) for fy in y_pts]
        for r0, r1 in zip(rings, rings[1:]):
            # Quad faces connecting consecutive cross-sections.
            for k in range(len(prof)):
                kn = (k + 1) % len(prof)
                mat = mat_top if k == 2 else mat_side
                # X/Z rings face -Y. Wind the running surface outwards (+Z).
                b.face(mat, [r0[k], r1[k], r1[kn], r0[kn]])
        b.face(mat_side, rings[0])
        b.face(mat_side, rings[-1][::-1])


def _add_curved_beam_ribbon(b, mat, x_center, width, height, y_pts, z_off_fn):
    """Sweep a rectangular girder beam smoothly along `y_pts` with height offset `z_off_fn(fy)`."""
    hw = width * 0.5
    hh = height * 0.5

    def ring_at(fy):
        zc = z_off_fn(fy)
        z_lo = max(0.02, zc - hh)
        z_hi = min(4.945, zc + hh)
        return [
            (x_center - hw, fy, z_lo),
            (x_center + hw, fy, z_lo),
            (x_center + hw, fy, z_hi),
            (x_center - hw, fy, z_hi),
        ]

    rings = [ring_at(fy) for fy in y_pts]
    for r0, r1 in zip(rings, rings[1:]):
        for k in range(4):
            kn = (k + 1) % 4
            b.face(mat, [r0[k], r1[k], r1[kn], r0[kn]])
    b.face(mat, rings[0])
    b.face(mat, rings[-1][::-1])


def _ramp_abutment(b, cy):
    """Open steel arches on the three exposed faces of the elevated pier."""
    outline = [(-1.08,1.50), (-.73,1.50), (-.61,1.95), (-.42,2.20),
               (-.21,2.32), (0,2.36), (.21,2.32), (.42,2.20), (.61,1.95),
               (.73,1.50), (1.08,1.50), (.86,2.74), (-.86,2.74)]
    for n in ((-1,0,0), (1,0,0), (0,1,0)):
        def point(dx, z, radius=1.04):
            return (n[0]*radius - n[1]*dx, cy+n[1]*radius+n[0]*dx, z)

        b.prism("red", [point(x,z) for x,z in outline], mul(n,.16))
        _rivet_line(b, "steel", point(-.74,2.64,1.20), point(.74,2.64,1.20),
                    7, r=.03, normal=n)
        for s in (-1,1):
            a, d = point(s*.93,1.51,1.21), point(s*.76,2.64,1.21)
            b.beam("rustic_red", a, d, .156,.065, up=n)
            _rivet_line(b, "steel", add(a,mul(n,.03)), add(d,mul(n,.03)), 5, r=.027, normal=n)
    # Four battered stone feet carry the ironwork down to ground level.
    for sx in (-1,1):
        for sy in (-1,1):
            a = (sx*1.44,cy+sy*1.26,.24)
            d = (sx*1.07,cy+sy*.96,1.56)
            b.beam("concrete", a,d,.36,.27, up=(sx,sy,.5))
            offset = (sx*.107,sy*.107,0)
            b.beam("red", add(a,offset),add(d,offset),.204,.085, up=(sx,sy,.5))
            _rivet_line(b, "steel", add(a,mul(offset,1.24)), add(d,mul(offset,1.24)),
                        4, r=.033, normal=(sx,sy,0))


def build_rail_ramp(profile="zenith"):
    """Factorio 2.1 HR elevated-rail-ramp matching placeholders/rail-ramp.glb exact
    slope curve, ground end (+Z/+8 -> forge -8) to elevated end (-Z/-8 -> forge +8)."""
    m = Model("rail-ramp", seconds=2.0)
    b = m.body

    # Dense Y samples for silky-smooth rails & side box-truss viaduct girders.
    y_samples = [-8.0 + i * (16.0 / 32.0) for i in range(33)]

    # 1. Dual smooth steel rails at exact gauge (±0.586).
    _add_swept_rail(b, -_RAIL_HALF_GAUGE, y_samples)
    _add_swept_rail(b, _RAIL_HALF_GAUGE, y_samples)

    # 2. Yellow/ochre wooden sleepers & bolted steel tie-plates spaced evenly along ramp.
    n_sleepers = 31
    for i in range(n_sleepers):
        fy = _lerp(-7.82, 7.82, i / (n_sleepers - 1))
        _add_sleeper_and_plates(b, fy, _ramp_h(fy), _ramp_slope(fy))

    # 3. Ground-end crushed stone gravel ballast bed (forge y = -8.0 .. -4.7), segmented for clean sorting.
    for seg in range(4):
        y0 = _lerp(-8.0, -4.8, seg / 4.0)
        y1 = _lerp(-8.0, -4.8, (seg + 1) / 4.0)
        hw = _lerp(1.08, 0.94, seg / 4.0)
        b.box("rustic_concrete", (0.0, (y0 + y1) * 0.5, 0.016), (hw * 2.0, (y1 - y0) + 0.02, 0.032))
        b.box("charcoal", (0.0, (y0 + y1) * 0.5, 0.036), (hw * 1.80, (y1 - y0) + 0.01, 0.016))
    # Faceted gravel stones sprinkled along the ground bed for authentic Factorio texture.
    for row in range(9):
        fy = -7.80 + row * 0.30
        for col in range(5):
            fx = -0.82 + col * 0.41 + (0.14 if row % 2 else -0.10)
            sz = 0.095 + ((row * 7 + col * 3) % 4) * 0.016
            mat = ("grey", "rustic_concrete", "charcoal")[(row + col) % 3]
            b.box(mat, (fx, fy, 0.044), (sz * 1.2, sz, 0.030), rot=(0.08, -0.08, (row * 1.1 + col * 0.7)))

    # 4. Longitudinal underside steel stringers & X-bracing (start above ground at y >= -5.5).
    for sx in (-1.0, 1.0):
        _add_curved_beam_ribbon(b, "iron", sx * 0.62, 0.14, 0.16, y_samples[5:],
                                lambda y: max(0.18, _ramp_h(y) - 0.24))
    # Cross X-bracing between the stringers (visible right between the yellow sleepers!).
    for i in range(0, 26, 2):
        y0 = _lerp(-5.1, 7.6, i / 26.0)
        y1 = _lerp(-5.1, 7.6, (i + 2) / 26.0)
        z0, z1 = max(0.18, _ramp_h(y0) - 0.23), max(0.18, _ramp_h(y1) - 0.23)
        b.beam("rustic_sienna", (-0.60, y0, z0), (0.60, y1, z1), 0.075, 0.055, up=Z)
        b.beam("rustic_sienna", (0.60, y0, z0), (-0.60, y1, z1), 0.075, 0.055, up=Z)

    # 5. Sweeping muted brick-red steel box-truss viaduct girders on left & right (±1.04..±1.14).
    for sx in (-1.0, 1.0):
        # Upper girder chord running immediately alongside sleeper ends (capped strictly <= 4.945!).
        _add_curved_beam_ribbon(b, "rustic_red", sx * 1.08, 0.14, 0.18, y_samples[4:],
                                lambda y: min(4.81, _ramp_h(y) + 0.01))
        # Lower curved truss chord sweeping below deck down to the concrete piers.
        _add_curved_beam_ribbon(b, "rustic_sienna", sx * 1.10, 0.16, 0.16, y_samples[5:26],
                                lambda y: max(0.32, _ramp_h(y) - 0.72 - 0.22 * max(0.0, (y + 3.0) / 8.0)))
        # Side diagonal truss web struts & rivet plates along the ramp slope.
        for i in range(5, 22, 2):
            ya = y_samples[i]
            yb = y_samples[i + 2]
            za_top = min(4.78, _ramp_h(ya) - 0.02)
            zb_top = min(4.78, _ramp_h(yb) - 0.02)
            za_bot = max(0.36, _ramp_h(ya) - 0.72 - 0.22 * max(0.0, (ya + 3.0) / 8.0))
            zb_bot = max(0.36, _ramp_h(yb) - 0.72 - 0.22 * max(0.0, (yb + 3.0) / 8.0))
            b.beam("rustic_red", (sx * 1.10, ya, za_bot), (sx * 1.10, ya, za_top), 0.12, 0.10, up=(sx, 0, 0))
            b.beam("rustic_sienna", (sx * 1.10, ya, za_bot), (sx * 1.10, yb, zb_top), 0.09, 0.08, up=(sx, 0, 0))
            b.beam("rustic_red", (sx * 1.10, ya, za_top), (sx * 1.10, yb, zb_bot), 0.09, 0.08, up=(sx, 0, 0))
            # Raised side bracket stub capped strictly at 4.945.
            stub_z = min(4.86, za_top + 0.05)
            b.box("rustic_red", (sx * 1.12, ya, stub_z), (0.14, 0.16, 0.16), bevel=0.02)
            b.cyl("rustic_steel", (sx * 1.18, ya, stub_z - 0.01), (sx * 1.21, ya, stub_z - 0.01), 0.022, 4)

        # Elevated-end twin red cradle side wings (y = +4.4 .. +8.0, exact top z = 4.945!).
        wing_pts = [
            (sx * 1.02, 4.30, 4.44),
            (sx * 1.02, 8.00, 4.56),
            (sx * 1.02, 8.00, 4.945),
            (sx * 1.02, 5.45, 4.945),
            (sx * 1.02, 4.30, 4.78),
        ]
        b.prism("rustic_red", wing_pts, (sx * 0.14, 0, 0))
        _rivet_line(b, "rustic_steel", (sx * 1.16, 5.65, 4.76), (sx * 1.16, 7.80, 4.76),
                    6, r=0.020, normal=(sx, 0, 0))
        # Short vertical steel side-guard flange pins along the flat top rail edge.
        for gy in (4.8, 5.8, 6.8, 7.75):
            b.box("rustic_sienna", (sx * 1.10, gy, 4.50), (0.18, 0.16, 0.22), bevel=0.02)

    # 6. Stepped weathered concrete foundation piers & retaining wall (z = 0.0 base, width <= 3.38).
    # The first three sleepers sit below the top of the full plinth.
    # Keep the ground bed and side pads, start the solid spine past the rise.
    for sy0, sy1 in ((-5.50, -3.8), (-3.8, 0.0), (0.0, 3.8), (3.8, 7.6)):
        b.box("rustic_concrete", (0.0, (sy0 + sy1) * 0.5, 0.16), (2.38, (sy1 - sy0), 0.32))
    # Rising solid masonry spine under the low-mid ramp (y = -5.4 .. +1.6).
    spine_pts = [
        (-1.08, -5.4, 0.00), (-1.08, 1.85, 0.00), (-1.08, 1.85, 2.34),
        (-1.08, 0.20, 1.78), (-1.08, -2.5, 0.98), (-1.08, -5.4, 0.26),
    ]
    b.prism("rustic_concrete", spine_pts, (2.16, 0, 0))
    # Sculpted grey cap slabs & masonry side buttresses (strictly <= 3.36 wide!).
    for py, ph, pw in ((-4.6, 0.52, 2.66), (-2.9, 0.92, 2.78), (-1.1, 1.44, 2.86), (0.65, 1.98, 2.94), (1.75, 2.42, 3.00)):
        b.box("grey", (0.0, py, ph * 0.5), (pw, 0.78, ph), bevel=0.06)
        b.box("rustic_concrete", (0.0, py, ph * 0.46), (pw * 0.90, 0.92, ph * 0.88), bevel=0.04)
        for sx in (-1.0, 1.0):
            # Sloped concrete buttress cheek + red riveted anchor bracket.
            cheek_x = sx * (pw * 0.50)
            b.box("rustic_concrete", (cheek_x, py, ph * 0.28), (0.34, 0.44, ph * 0.56), bevel=0.04)
            b.beam("rustic_sienna", (cheek_x, py, 0.16), (sx * 1.12, py, min(ph + 0.30, _ramp_h(py) - 0.18)),
                   0.16, 0.12, up=(sx, 0, 0))

            # Riveted red tie over the outer face of the stone cheek.
            x = cheek_x + sx*.095
            a = (x,py-.233,ph*.46)
            d = (sx*1.14,py,_ramp_h(py)-.12)
            b.beam("red", a,d,.21,.078, up=(sx,0,.37))
            b.box("rustic_red", (x,py-.233,ph*.42), (.084,.31,ph*.27), .014)
            _rivet_line(b, "steel", (x+sx*.043,py-.27,ph*.34), (x+sx*.043,py-.27,ph*.50),
                        2, r=.029, normal=(sx,0,0))

    # Ground-end concrete bumper pads + iconic chunky red spring-loaded trackside buffers!
    for sx in (-1.0, 1.0):
        px = sx * 1.24
        b.box("rustic_concrete", (sx*1.32, -6.92, 0.16), (0.58, 1.88, 0.32), bevel=0.04)
        b.box("grey", (sx * 1.42, -7.25, 0.13), (0.44, 0.92, 0.26), bevel=0.03)
        # Riveted red A-frame buffer housing.
        buf_pts = [
            (px - 0.22, -7.52, 0.30), (px - 0.22, -6.68, 0.30),
            (px - 0.22, -6.82, 0.78), (px - 0.22, -7.36, 0.78),
        ]
        b.prism("red", buf_pts, (0.44, 0, 0))
        for dy in (-.23,.23):
            b.beam("rustic_red", (px+sx*.23,-7.08+dy*1.5,.30),
                   (px+sx*.23,-7.08+dy*.5,.76), .085,.075, up=(sx,0,0))
        b.cyl("iron", (px+sx*.21,-7.08,.52), (px+sx*.27,-7.08,.52), .14, 10)
        b.cyl("steel", (px - 0.28, -7.08, 0.52), (px + 0.28, -7.08, 0.52), 0.105, 8)
        # Horizontal coiled bumper spring projecting forward toward the ramp climb.
        _coil_spring(b, "rustic_steel", "iron", (px, -6.78, 0.54), (px, -6.20, 0.54),
                     r_coil=0.115, r_wire=0.026, turns=4, segs_per_turn=6)
        b.cyl("gunmetal", (px, -6.24, 0.54), (px, -6.12, 0.54), 0.105, 8)
        # Base mounting bolts.
        for by in (-7.46, -6.54):
            b.cyl("rustic_steel", (px + sx * 0.22, by, 0.28), (px + sx * 0.22, by, 0.40), 0.032, 5)

    # 7. Iconic mid-span riveted red X-brace spanning the open arch (y = 1.9 .. 4.5).
    for sx in (-1.0, 1.0):
        px = sx * 1.08
        _x_brace(b, "red", (px, 1.92, 1.48), (px, 4.46, 1.48),
                 (px, 4.46, 3.30), (px, 1.92, 3.04), width=0.18, depth=0.11, up=(sx, 0, 0))
        b.box("rustic_sienna", (px, 3.19, 2.34), (0.16, 0.48, 0.48), bevel=0.04)
        for dy, dz in ((-0.16, -0.16), (0.16, -0.16), (0.16, 0.16), (-0.16, 0.16)):
            b.cyl("rustic_steel", (px, 3.19 + dy, 2.34 + dz), (px + sx * 0.11, 3.19 + dy, 2.34 + dz), 0.022, 4)

    # Solid lower stone wall stepping under the open arch between mid-pier & abutment.
    b.box("rustic_concrete", (0.0, 3.22, 0.72), (2.26, 2.75, 1.44), bevel=0.05)
    b.box("grey", (0.0, 3.22, 1.42), (2.38, 2.65, 0.18), bevel=0.03)
    # Recessed masonry pilasters inside the arch recess.
    for dy in (2.55, 3.22, 3.88):
        b.box("grey", (0.0, dy, 0.62), (2.48, 0.34, 1.24), bevel=0.04)

    # 8. Massive elevated-end spring-damped abutment tower (y = 4.35 .. 7.65, width <= 3.38!).
    ab_y = 5.82
    b.box("rustic_concrete", (0.0, ab_y, 0.68), (2.82, 2.68, 1.36), bevel=0.08)
    b.box("grey", (0.0, ab_y, 1.38), (2.68, 2.48, 0.24), bevel=0.04)
    # Stepped corner concrete buttresses + red anchor straps anchoring the tower.
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            bx, by = sx * 1.30, ab_y + sy * 1.12
            b.box("rustic_concrete", (bx, by, 0.44), (0.58, 0.62, 0.88), bevel=0.05)
            b.beam("rustic_sienna", (bx + sx * 0.16, by + sy * 0.16, 0.22),
                   (sx * 1.10, ab_y + sy * 0.88, 1.56), 0.20, 0.14, up=(sx, sy, 0.4))
            b.cyl("rustic_steel", (bx + sx * 0.18, by + sy * 0.18, 0.18),
                  (bx + sx * 0.18, by + sy * 0.18, 0.36), 0.030, 5)
    # Continuous red collar band around concrete abutment base.
    b.box("rustic_red", (0.0, ab_y, 1.44), (2.78, 2.58, 0.18), bevel=0.02)

    _ramp_abutment(b, ab_y)

    # 4 heavy vertical coil suspension springs + side rocker beams with circular bearing hub!
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            spx, spy = sx * 0.98, ab_y + sy * 0.62
            _coil_spring(b, "steel", "gunmetal", (spx, spy, 2.70), (spx, spy, 3.52),
                         r_coil=0.125, r_wire=0.028, turns=6, segs_per_turn=6)
        rx = sx * 0.96
        rocker_pts = [
            (rx, ab_y - 0.84, 3.50), (rx, ab_y + 0.84, 3.50),
            (rx, ab_y + 0.84, 3.66), (rx, ab_y, 3.92), (rx, ab_y - 0.84, 3.66),
        ]
        b.prism("red", rocker_pts, (sx * 0.16, 0, 0))
        b.cyl("rustic_steel", (sx * 1.11, ab_y, 3.68), (sx * 1.16, ab_y, 3.68), 0.155, 12)
        b.cyl("charcoal", (sx * 1.14, ab_y, 3.68), (sx * 1.17, ab_y, 3.68), 0.105, 12)
        b.cyl("rustic_chrome", (sx * 1.16, ab_y, 3.68), (sx * 1.19, ab_y, 3.68), 0.055, 8)
        # Vertical H-truss mast rising from rocker center up into the elevated rail cradle.
        b.beam("rustic_sienna", (sx * 0.94, ab_y, 2.68), (sx * 0.94, ab_y, 4.46), 0.18, 0.22, up=(sx, 0, 0))
        # Diagonal brace struts tying abutment tower cleanly to the elevated deck rails.
        for sy in (-1.0, 1.0):
            b.beam("rustic_red", (sx * 0.98, ab_y + sy * 0.28, 3.68),
                   (sx * 1.02, ab_y + sy * 1.08, 4.48), 0.12, 0.14, up=(sx, 0, 0))

    # Cross tie-rods inside abutment tower beneath elevated deck.
    for dy in (ab_y - 0.65, ab_y + 0.65):
        b.cyl("gunmetal", (-0.98, dy, 4.02), (0.98, dy, 4.02), 0.048, 6)
        b.cyl("iron", (-0.98, dy, 2.86), (0.98, dy, 2.86), 0.052, 6)

    # Curved red transition gusset hugging the ramp chord smoothly above the mid-pier.
    for sx in (-1.0, 1.0):
        gusset = [
            (sx * 1.02, 1.56, 2.38), (sx * 1.02, 2.12, 2.38),
            (sx * 1.02, 2.80, 3.32), (sx * 1.02, 1.66, 2.98),
        ]
        b.prism("rustic_red", gusset, (sx * 0.14, 0, 0))
        _rivet_line(b, "rustic_steel", (sx * 1.16, 1.72, 2.54), (sx * 1.16, 2.52, 3.12),
                    5, r=0.022, normal=(sx, 0, 0))

    # North-end ballast endcap steel tie-bar keeping deck underside visually finished.
    b.box("iron", (0.0, 7.82, 4.46), (2.06, 0.22, 0.18), bevel=0.02)

    return m


# ---------------------------------------------------------------------------
# Builders Registry, Validation & Scratch Export
# ---------------------------------------------------------------------------

BUILDERS = {
    "cargo-pod": build_cargo_pod,
    "cargo-pod-container": build_cargo_pod_container,
    "landing-pad-unloading-bay": build_landing_pad_unloading_bay,
    "rail-ramp": build_rail_ramp,
    "rail-support": build_rail_support,
}


def validate(profile="zenith"):
    """Validate all 5 Batch 020 models: zero degenerate tris, unit normals,
    UVs in [0, 1], <= 16 swatches, and exact cargo-pod node pivots."""
    summary = {}
    max_pivot_err = 0.0

    for name, builder in BUILDERS.items():
        m = builder(profile)
        tris = 0
        swatches = set()
        names = [p.name for p in m.parts]
        assert len(names) == len(set(names)), f"duplicate part names in {name}: {names}"

        for p in m.parts:
            assert p.groups, f"empty part {p.name} in {name}"
            for _, (verts, idxs) in p.groups.items():
                tris += len(idxs) // 3
                for i in range(0, len(idxs), 3):
                    a, b, c = [verts[k][0] for k in idxs[i:i + 3]]
                    n = cross(sub(b, a), sub(c, a))
                    assert dot(n, n) > 1e-20, f"degenerate tri in {name}/{p.name}"
                for _, n, uv in verts:
                    nlen2 = dot(n, n)
                    assert abs(nlen2 - 1.0) < 1e-4, f"non-unit normal ({nlen2}) in {name}/{p.name}"
                    assert 0.0 <= uv[0] <= 1.0 and 0.0 <= uv[1] <= 1.0, (
                        f"uv out of [0,1] in {name}/{p.name}: {uv}"
                    )
                    swatches.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))

        assert len(swatches) <= 16, f"{name} uses {len(swatches)} swatches (>16)"

        if name == "cargo-pod":
            expected = set(CARGO_POD_PIVOTS_GODOT) | {"body"}
            assert set(names) == expected, f"cargo-pod nodes mismatch: {sorted(names)} vs {sorted(expected)}"
            for p in m.parts:
                if p.name in CARGO_POD_PIVOTS_GODOT:
                    got = godot(p.pivot)
                    exp = CARGO_POD_PIVOTS_GODOT[p.name]
                    err = max(abs(got[i] - exp[i]) for i in range(3))
                    max_pivot_err = max(max_pivot_err, err)
                    assert err == 0.0, f"cargo-pod pivot error for {p.name}: got {got}, exp {exp}, err={err}"

        summary[name] = {"tris": tris, "swatches": len(swatches), "parts": names}

    summary["max_pivot_err"] = max_pivot_err
    return summary


def build_all(out_dir=DEFAULT_OUT, profile="zenith"):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    summary = validate(profile)
    for name, builder in BUILDERS.items():
        m = builder(profile)
        m.save(out_dir / f"{name}.glb")
        info = summary[name]
        print(f"{name:28s}  {info['tris']:6d} tris  {info['swatches']:2d} swatches  parts={info['parts']}")
    print(f"cargo-pod max_pivot_err = {summary['max_pivot_err']}")
    print(f"Exported {len(BUILDERS)} GLBs to {out_dir}")
    return summary


if __name__ == "__main__":
    build_all()
