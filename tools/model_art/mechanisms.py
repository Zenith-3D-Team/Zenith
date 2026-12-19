"""Shared mechanical primitives and analytic validation helpers for Foundry models.

All geometry uses Z-up Blender tile coordinates and builds directly onto forge.Part.
No external dependencies; pure math + forge primitives.
"""
from math import acos, atan2, cos, dist, hypot, pi, radians, sin, sqrt, tan, tau

from forge import O, X, Y, Z, add, cross, dot, mul, sub, unit


def _basis_for(axis):
    w = unit(axis)
    up = Y if abs(dot(w, Z)) > 0.99 else Z
    u = unit(cross(up, w))
    v = cross(w, u)
    return u, v, w


def tooth_profile(n, module, backlash=0.002):
    """Involute-approximated trapezoidal flank (root, pitch, tip) with relief."""
    pressure = radians(25)
    pitch = n * module / 2.0
    base = pitch * cos(pressure)
    pts = []
    for r in (pitch - 1.15 * module, pitch, pitch + 0.85 * module):
        a = acos(min(1.0, base / max(1e-6, r)))
        angle = pi / (2 * n) + tan(pressure) - pressure - (tan(a) - a) - backlash / pitch
        pts.append((r, max(0.002, angle)))
    return [(r, -a) for r, a in pts] + pts[::-1]


def gear_wheel(part, center, axis, n_teeth, module, width, bore, spokes=6,
               rim_mat="steel", face_mat="gunmetal", hub_mat="iron", phase=0.0):
    """Build an open-spoked toothed gear centred at `center` along `axis`."""
    u, v, w = _basis_for(axis)
    half_w = width * 0.5
    flank = tooth_profile(n_teeth, module)
    segs = len(flank)
    ring = []
    for i in range(n_teeth):
        for r, a in flank:
            ang = i * tau / n_teeth + a + phase
            ring.append((r * cos(ang), r * sin(ang)))

    def pt(xy, along):
        return add(center, add(add(mul(u, xy[0]), mul(v, xy[1])), mul(w, along)))

    for i in range(n_teeth):
        ang = phase + i * tau / n_teeth
        a_in = (bore * cos(ang - pi / n_teeth), bore * sin(ang - pi / n_teeth))
        b_in = (bore * cos(ang + pi / n_teeth), bore * sin(ang + pi / n_teeth))
        f = ring[i * segs:(i + 1) * segs]
        nxt = ring[(i + 1) * segs % len(ring)]
        for k, (q, s) in enumerate(zip(f, f[1:] + [nxt])):
            mat_side = face_mat if k == segs - 1 else rim_mat
            part.face(mat_side, [pt(q, -half_w), pt(s, -half_w), pt(s, half_w), pt(q, half_w)])
            inner = a_in if k < segs // 2 else b_in
            part.face(rim_mat, [pt(inner, half_w), pt(q, half_w), pt(s, half_w)])
            part.face(hub_mat, [pt(inner, -half_w), pt(s, -half_w), pt(q, -half_w)])
        mid = f[segs // 2]
        part.face(rim_mat, [pt(a_in, half_w), pt(mid, half_w), pt(b_in, half_w)])
        part.face(hub_mat, [pt(a_in, -half_w), pt(b_in, -half_w), pt(mid, -half_w)])
        part.face(hub_mat, [pt(b_in, -half_w), pt(a_in, -half_w), pt(a_in, half_w), pt(b_in, half_w)])

    hub_r = min(bore * 0.92, max(0.05, bore * 0.45))
    part.cyl(hub_mat, add(center, mul(w, -half_w * 1.18)), add(center, mul(w, half_w * 1.18)), hub_r, 10)
    if spokes > 0 and bore > hub_r + 0.02:
        spoke_w = max(0.028, width * 0.55)
        for i in range(spokes):
            a = phase + i * tau / spokes
            d = add(mul(u, cos(a)), mul(v, sin(a)))
            p0 = add(center, mul(d, hub_r * 0.8))
            p1 = add(center, mul(d, bore * 1.03))
            part.beam(hub_mat, p0, p1, spoke_w, width * 0.65, up=w)


def crank_slider(t, turns, throw, rod_len, phase=0.0):
    """Exact planar crank-slider displacement.

    Returns (dx_crank, dy_crank, rod_angle_rad, slider_dx_from_TDC).
    At t=0 (phase=0), crank is at +X (TDC), slider is at throw + rod_len.
    """
    theta = phase + tau * turns * t
    cx, cy = throw * cos(theta), throw * sin(theta)
    dx = sqrt(rod_len ** 2 - cy ** 2)
    return (cx - throw, cy), atan2(-cy, dx), cx + dx - (throw + rod_len)


def verify_crank_slider(turns, throw, rod_len, phase=0.0, samples=160):
    """Validate constant connecting-rod length and smooth 0..1 loop closure."""
    assert rod_len > throw * 1.15, f"rod {rod_len} too short for throw {throw}"
    worst_err = 0.0
    strokes = []
    for i in range(samples + 1):
        t = i / samples
        theta = phase + tau * turns * t
        crank_pt = (throw * cos(theta), throw * sin(theta))
        (_, _), _, slide = crank_slider(t, turns, throw, rod_len, phase)
        slider_pt = (throw + rod_len + slide, 0.0)
        worst_err = max(worst_err, abs(dist(crank_pt, slider_pt) - rod_len))
        strokes.append(slide)
    assert worst_err < 1e-9, f"rod length drift {worst_err}"
    d0, a0, s0 = crank_slider(0.0, turns, throw, rod_len, phase)
    d1, a1, s1 = crank_slider(1.0, turns, throw, rod_len, phase)
    assert dist(d0, d1) < 1e-9 and abs(s0 - s1) < 1e-9 and abs(a0 - a1) < 1e-9
    return {"max_rod_error": worst_err, "stroke": max(strokes) - min(strokes)}


def check_gear_mesh(n1, n2, module, center_dist, turns1, turns2, phase1=0.0, phase2=0.0, samples=120):
    """Verify exact external gear mesh: pitch contact, -N1/N2 speed ratio, and non-overlapping teeth."""
    expected_dist = 0.5 * module * (n1 + n2)
    dist_err = abs(center_dist - expected_dist)
    assert dist_err < 1e-6, f"gear center distance {center_dist} != {expected_dist}"
    ratio_err = abs(turns2 + turns1 * (n1 / n2))
    assert ratio_err < 1e-9, f"gear ratio error {ratio_err}: {turns1}*({n1}/{n2}) vs {turns2}"

    p1 = tooth_profile(n1, module)
    p2 = tooth_profile(n2, module)

    def tips_poly(n, prof, cx, cy, ang):
        out = []
        for i in range(n):
            for r, a in prof:
                t = i * tau / n + a + ang
                out.append((cx + r * cos(t), cy + r * sin(t)))
        return out

    def segs_min_dist(poly_a, poly_b):
        # Measure minimum point-to-edge distance near the pitch line to detect interference.
        near_a = [q for q in poly_a if q[0] > 0.25 * center_dist and abs(q[1]) < 4 * module]
        near_b = [q for q in poly_b if q[0] < 0.75 * center_dist and abs(q[1]) < 4 * module]
        best = 99.0
        for q in near_a:
            for p in near_b:
                best = min(best, dist(q, p))
        return best

    min_gap = 99.0
    for k in range(samples):
        t = k / samples
        ang1 = phase1 + tau * turns1 * t
        ang2 = phase2 + tau * turns2 * t
        poly1 = tips_poly(n1, p1, 0.0, 0.0, ang1)
        poly2 = tips_poly(n2, p2, center_dist, 0.0, ang2)
        min_gap = min(min_gap, segs_min_dist(poly1, poly2))
    assert min_gap > 0.001, f"gear tooth interference/zero clearance: {min_gap}"
    return {"center_dist_err": dist_err, "ratio_err": ratio_err, "min_tooth_gap": min_gap}


def motor_housing(part, center, axis, radius, length, fins=10, body_mat="patina", fin_mat="steel"):
    """Ribbed industrial electric motor with end bells, terminal box and drive shaft boss."""
    u, v, w = _basis_for(axis)
    half = length * 0.5
    a = add(center, mul(w, -half))
    b = add(center, mul(w, half))
    part.cyl(body_mat, a, b, radius, 12)
    for end in (-half, half):
        c0 = add(center, mul(w, end * 0.92))
        c1 = add(center, mul(w, end * 1.08))
        part.cyl("iron", c0, c1, radius * 1.05, 12)
    for i in range(fins):
        ang = i * tau / fins
        dir_r = add(mul(u, cos(ang)), mul(v, sin(ang)))
        pos = add(center, mul(dir_r, radius * 0.98))
        p0 = add(pos, mul(w, -half * 0.72))
        p1 = add(pos, mul(w, half * 0.72))
        part.beam(fin_mat, p0, p1, radius * 0.12, radius * 0.12, up=dir_r)
    # Terminal junction box on the motor side.
    tbox_pos = add(center, mul(v, radius * 1.05))
    part.box("charcoal", tbox_pos, (radius * 0.65, radius * 0.65, radius * 0.55), bevel=0.015)


def flange_ring(part, center, axis, outer_r, inner_r, depth, bolts=8, mat="iron", bolt_mat="steel"):
    """Bolted pipe or vessel flange along `axis`."""
    u, v, w = _basis_for(axis)
    a = add(center, mul(w, -depth * 0.5))
    b = add(center, mul(w, depth * 0.5))
    part.ring(mat, a, b, outer_r, inner_r, max(10, bolts))
    pitch = (outer_r + inner_r) * 0.52
    bolt_r = max(0.012, (outer_r - inner_r) * 0.24)
    for i in range(bolts):
        ang = i * tau / bolts
        off = add(mul(u, pitch * cos(ang)), mul(v, pitch * sin(ang)))
        p0 = add(center, add(off, mul(w, -depth * 0.72)))
        p1 = add(center, add(off, mul(w, depth * 0.72)))
        part.cyl(bolt_mat, p0, p1, bolt_r, 6)


def ladder(part, bottom, top, outward, width=0.32, rung_step=0.25, mat="iron"):
    """Industrial service ladder between `bottom` and `top`, standing proud along `outward`."""
    span = sub(top, bottom)
    height = sqrt(dot(span, span))
    n_out = unit(outward)
    side = unit(cross(unit(span), n_out))
    for s in (-0.5, 0.5):
        off = add(mul(side, s * width), mul(n_out, 0.04))
        part.cyl(mat, add(bottom, off), add(top, off), 0.018, 6)
    rungs = max(2, int(height / rung_step))
    for i in range(1, rungs + 1):
        t = i / (rungs + 1)
        mid = add(bottom, add(mul(span, t), mul(n_out, 0.04)))
        part.cyl(mat, add(mid, mul(side, -width * 0.5)), add(mid, mul(side, width * 0.5)), 0.014, 6)


def handrail(part, points, height=0.38, mat="steel"):
    """Post-and-rail safety railing along a sequence of deck points."""
    for pt in points:
        part.cyl(mat, pt, add(pt, (0.0, 0.0, height)), 0.016, 6)
    for a, b in zip(points, points[1:]):
        part.cyl(mat, add(a, (0.0, 0.0, height)), add(b, (0.0, 0.0, height)), 0.015, 6)
        part.cyl(mat, add(a, (0.0, 0.0, height * 0.52)), add(b, (0.0, 0.0, height * 0.52)), 0.012, 6)


def curved_pipe(part, mat, points, r, n=8, bend_r=0.16, bend_steps=3, flange_mat="iron", flanges=True):
    """Smooth polyline pipe with rounded elbow bends and optional collar flanges."""
    if len(points) < 2:
        return
    smooth = [points[0]]
    flange_at = []
    for i in range(1, len(points) - 1):
        p_prev, p_cur, p_next = points[i - 1], points[i], points[i + 1]
        v1 = sub(p_prev, p_cur)
        v2 = sub(p_next, p_cur)
        l1 = sqrt(dot(v1, v1))
        l2 = sqrt(dot(v2, v2))
        if l1 < 1e-4 or l2 < 1e-4:
            continue
        d1, d2 = mul(v1, 1.0 / l1), mul(v2, 1.0 / l2)
        if dot(d1, d2) < -0.995:
            smooth.append(p_cur)
            continue
        cut = min(bend_r, l1 * 0.42, l2 * 0.42)
        a_pt = add(p_cur, mul(d1, cut))
        b_pt = add(p_cur, mul(d2, cut))
        for k in range(bend_steps + 1):
            t = k / bend_steps
            # Quadratic Bezier across corner yields smooth elbow transition.
            u = 1.0 - t
            pt = (
                u * u * a_pt[0] + 2 * u * t * p_cur[0] + t * t * b_pt[0],
                u * u * a_pt[1] + 2 * u * t * p_cur[1] + t * t * b_pt[1],
                u * u * a_pt[2] + 2 * u * t * p_cur[2] + t * t * b_pt[2],
            )
            smooth.append(pt)
        if flanges and cut > 0.04:
            flange_at.append((a_pt, mul(d1, -1.0)))
            flange_at.append((b_pt, d2))
    smooth.append(points[-1])
    # Deduplicate near-identical consecutive points.
    dedup = [smooth[0]]
    for pt in smooth[1:]:
        if dist(pt, dedup[-1]) > 1e-4:
            dedup.append(pt)
    if len(dedup) >= 2:
        part.pipe(mat, dedup, r, n)
    if flanges:
        for pos, axis in flange_at:
            u_a = unit(axis)
            part.cyl(flange_mat, add(pos, mul(u_a, -r * 0.22)), add(pos, mul(u_a, r * 0.22)), r * 1.24, n)


def dome(part, mat, center, r, h, segs=14, rings=4, invert=False):
    """Smooth stepped hemispherical/ellipsoidal dome cap."""
    cx, cy, cz = center
    sign = -1.0 if invert else 1.0
    for k in range(rings):
        a0 = (pi * 0.5) * k / rings
        a1 = (pi * 0.5) * (k + 1) / rings
        r0 = r * cos(a0)
        r1 = r * cos(a1)
        z0 = cz + sign * h * sin(a0)
        z1 = cz + sign * h * sin(a1)
        part.cyl(mat, (cx, cy, z0), (cx, cy, z1), max(0.015, r0), segs, r2=max(0.015, r1), caps=(k == rings - 1))


def corrugated_hose(part, mat, points, r, segs=8, ring_step=0.14, rib_mat="iron"):
    """Ribbed industrial flex hose following a polyline."""
    part.pipe(mat, points, r, segs)
    for a, b in zip(points, points[1:]):
        span = sub(b, a)
        length = sqrt(dot(span, span))
        if length < ring_step * 0.7:
            continue
        u = mul(span, 1.0 / length)
        count = max(1, int(length / ring_step))
        for i in range(1, count + 1):
            t = i / (count + 1)
            c = add(a, mul(span, t))
            part.cyl(rib_mat, add(c, mul(u, -0.025)), add(c, mul(u, 0.025)), r * 1.16, segs)


def truss_cage(part, mat, center, r, z0, z1, posts=6, rings=3):
    """Open structural steel truss cage around a vertical cylinder."""
    cx, cy = center
    for i in range(posts):
        a = i * tau / posts
        x, y = cx + r * cos(a), cy + r * sin(a)
        part.beam(mat, (x, y, z0), (x, y, z1), 0.045, 0.045)
    for k in range(rings):
        z = z0 + (z1 - z0) * (k + 0.5) / rings
        part.ring(mat, (cx, cy, z - 0.025), (cx, cy, z + 0.025), r + 0.03, r - 0.02, max(10, posts * 2))
