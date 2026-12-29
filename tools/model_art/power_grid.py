"""Batch 006 — Power Grid generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched models in Z-up tile space (+X east, +Y north, +Z up):
  - nuclear-reactor      (5x5, heat returns, corrugated hoses & green portholes)
  - accumulator          (2x2, 4 blue-grey steel cells, truss base, cables & HV arc)
  - solar-panel          (3x3, four fixed banks of six blue modules)
  - medium-electric-pole (1x1, dark rust-brown leaning lattice & POLE_POINTS)
  - big-electric-pole    (2x2, blue-grey oxidized steel pylon & POLE_POINTS)
"""
from math import atan2, cos, dist, pi, radians, sin, sqrt, tau

from forge import Model, add, basis, cross, dot, mul, rotate, sub, unit
from mechanisms import curved_pipe


# ---------------------------------------------------------------------------
# Shared geometry helpers (pure forge + math, <=16 swatches per model)
# ---------------------------------------------------------------------------

def _lerp(a, b, t):
    return tuple(x + (y - x) * t for x, y in zip(a, b))


def _quad_curve(a, b, c, steps=8):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append((
            u * u * a[0] + 2 * u * t * b[0] + t * t * c[0],
            u * u * a[1] + 2 * u * t * b[1] + t * t * c[1],
            u * u * a[2] + 2 * u * t * b[2] + t * t * c[2],
        ))
    return out


def _cubic_curve(p0, p1, p2, p3, steps=14):
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1.0 - t
        out.append(tuple(
            u**3 * p0[k] + 3 * u**2 * t * p1[k] + 3 * u * t**2 * p2[k] + t**3 * p3[k]
            for k in range(3)
        ))
    return out


def _bellows_hose(part, mat, pts, r, segs=10, amp=0.14):
    """Smooth parallel-transport corrugated hose along sampled points."""
    tangents = []
    for i in range(len(pts)):
        if i == 0:
            t = sub(pts[1], pts[0])
        elif i == len(pts) - 1:
            t = sub(pts[-1], pts[-2])
        else:
            t = sub(pts[i + 1], pts[i - 1])
        tangents.append(unit(t))
    u0, v0 = basis(tangents[0])
    rings = []
    prev_t = tangents[0]
    u, v = u0, v0
    for i, (pt, t) in enumerate(zip(pts, tangents)):
        if i > 0:
            # Parallel-transport frame avoids twist along 3D curves.
            axis = cross(prev_t, t)
            al = sqrt(dot(axis, axis))
            if al > 1e-6:
                ang = atan2(al, max(-1.0, min(1.0, dot(prev_t, t))))
                ax = mul(axis, 1.0 / al)
                def rodrigues(vec):
                    c, s = cos(ang), sin(ang)
                    return add(
                        add(mul(vec, c), mul(cross(ax, vec), s)),
                        mul(ax, dot(ax, vec) * (1.0 - c)),
                    )
                u = unit(rodrigues(u))
                v = unit(cross(t, u))
            prev_t = t
        rad = r * (1.0 + amp if (i % 2 == 1 and 0 < i < len(pts) - 1) else 1.0 - amp * 0.4)
        ring = []
        norms = []
        for s in range(segs):
            a = tau * s / segs
            d = add(mul(u, cos(a)), mul(v, sin(a)))
            ring.append(add(pt, mul(d, rad)))
            norms.append(d)
        rings.append((ring, norms))
    for i in range(len(rings) - 1):
        r0, n0 = rings[i]
        r1, n1 = rings[i + 1]
        v_coord = i / max(1, len(rings) - 1)
        v_next = (i + 1) / max(1, len(rings) - 1)
        for s in range(segs):
            sn = (s + 1) % segs
            part.face(
                mat,
                [r0[s], r0[sn], r1[sn], r1[s]],
                [(s / segs, v_coord), ((s + 1) / segs, v_coord),
                 ((s + 1) / segs, v_next), (s / segs, v_next)],
                [n0[s], n0[sn], n1[sn], n1[s]],
            )
    part.face(mat, rings[0][0][::-1])
    part.face(mat, rings[-1][0])


def _uv_sphere(part, mat, center, r, segs=24, rings=12, z_clip=None, scale=(1.0, 1.0, 1.0)):
    """Smooth outward-normal sphere/ellipsoid with triangle-wave mirrored UVs (seam-free)."""
    cx, cy, cz = center
    sx, sy, sz = scale
    def u_tri(idx):
        return 1.0 - abs(2.0 * ((idx * 4.0 / segs) % 1.0) - 1.0)
    lats = []
    for k in range(rings + 1):
        phi = -0.5 * pi + pi * k / rings
        cp, sp = cos(phi), sin(phi)
        row = []
        for s in range(segs):
            th = tau * s / segs
            dx, dy, dz = cp * cos(th), cp * sin(th), sp
            px = cx + r * sx * dx
            py = cy + r * sy * dy
            pz = cz + r * sz * dz
            if z_clip is not None and pz < z_clip:
                pz = z_clip
            row.append(((px, py, pz), unit((dx / sx, dy / sy, dz / sz))))
        lats.append(row)
    for k in range(rings):
        # The reactor has a pale crown above its dark, weathered lower plates.
        surface = mat(k / rings) if callable(mat) else mat
        row0, row1 = lats[k], lats[k + 1]
        v0, v1 = k / rings, (k + 1) / rings
        for s in range(segs):
            sn = (s + 1) % segs
            u0, u1 = u_tri(s), u_tri(s + 1)
            p00, n00 = row0[s]
            p10, n10 = row0[sn]
            p11, n11 = row1[sn]
            p01, n01 = row1[s]
            if k == 0:
                if dist(p11, p01) > 1e-5 and dist(p00, p01) > 1e-5:
                    part.face(surface, [p00, p11, p01],
                              [(u0, v0), (u1, v1), (u0, v1)],
                              [n00, n11, n01])
            elif k == rings - 1:
                if dist(p00, p10) > 1e-5 and dist(p00, p01) > 1e-5:
                    part.face(surface, [p00, p10, p01],
                              [(u0, v0), (u1, v0), (u0, v1)],
                              [n00, n10, n01])
            else:
                if max(dist(p00, p10), dist(p01, p11)) > 1e-5 and dist(p00, p01) > 1e-5:
                    part.face(surface, [p00, p10, p11, p01],
                              [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
                              [n00, n10, n11, n01])


def _insulator(part, x, y, z):
    """Factorio ceramic post insulator whose mid-point sits at z+0.15."""
    part.cyl("charcoal", (x, y, z), (x, y, z + 0.08), 0.022, 6)
    part.cyl("rustic_enamel", (x, y, z + 0.08), (x, y, z + 0.14), 0.056, 8)
    part.cyl("rustic_enamel", (x, y, z + 0.14), (x, y, z + 0.20), 0.046, 8)
    part.cyl("rustic_copper", (x, y, z + 0.20), (x, y, z + 0.24), 0.024, 6)


def _insulator_at(part, pt):
    _insulator(part, pt[0], pt[1], pt[2] - 0.15)


# ---------------------------------------------------------------------------
# 1. Nuclear reactor (5x5)
# ---------------------------------------------------------------------------

def _reactor_heat_port(p, x, y, dx, dy):
    """Low twin copper heat pipes + cast-iron socket matching reactor-pipes.png."""
    r = 0.078
    nx, ny = -dy, dx
    p0 = (x - dx * 0.65, y - dy * 0.65, 0.085)
    p1 = (x - dx * 0.16, y - dy * 0.16, 0.085)
    for side in (-0.09, 0.09):
        a = (p0[0] + nx * side, p0[1] + ny * side, 0.085)
        b = (p1[0] + nx * side, p1[1] + ny * side, 0.085)
        p.cyl("rustic_copper", a, b, r, 8)
    cx, cy = x - dx * 0.10, y - dy * 0.10
    p.box("iron", (cx, cy, 0.10), (0.34 if dy else 0.22, 0.22 if dy else 0.34, 0.20), bevel=0.02)
    p.box("charcoal", (cx + dx * 0.09, cy + dy * 0.09, 0.09), (0.28 if dy else 0.06, 0.06 if dy else 0.28, 0.16))


def _reactor_corner_port(p, sx, sy):
    """Corner 90-degree copper heat-pipe elbow block at (+-2.05, +-2.05)."""
    jx, jy = sx * 2.02, sy * 2.02
    _bellows_hose(p, "rustic_copper", [
        (sx * 1.15, sy * 1.15, 0.085),
        (sx * 1.55, sy * 1.55, 0.085),
        (jx, jy, 0.085),
    ], 0.095, segs=8, amp=0.04)
    p.box("iron", (jx, jy, 0.11), (0.42, 0.42, 0.22), bevel=0.025)
    p.box("charcoal", (sx * 2.24, jy, 0.10), (0.14, 0.32, 0.18))
    p.box("charcoal", (jx, sy * 2.24, 0.10), (0.32, 0.14, 0.18))


def _reactor_hatch_eye(p, glow, center, radius, az_deg, el_deg):
    """West viewport barrel housing + emerald green lens."""
    az, el = radians(az_deg), radians(el_deg)
    d = (cos(el) * cos(az), cos(el) * sin(az), sin(el))
    u, v = basis(d)
    at = add(center, mul(d, radius - 0.04))
    tip = add(at, mul(d, 0.24))
    bezel = add(tip, mul(d, 0.08))
    p.cyl("rustic_enamel", at, tip, 0.38, 14)
    p.cyl("iron", tip, bezel, 0.36, 14, r2=0.31)
    # Perimeter bolt heads on bezel face.
    for i in range(8):
        a = i * tau / 8
        bp = add(tip, add(mul(u, 0.33 * cos(a)), mul(v, 0.33 * sin(a))))
        p.cyl("rustic_steel", bp, add(bp, mul(d, 0.03)), 0.024, 6)
    glow.cyl("reactor_glow", add(tip, mul(d, 0.02)), add(bezel, mul(d, 0.01)), 0.21, 14)


def build_nuclear_reactor():
    """Factorio 2.1 HR nuclear reactor: riveted cream sphere, fat brown hoses, west eyes."""
    m = Model("nuclear-reactor", bake_ao=True)
    b = m.body
    glow = m.part("glow")
    c = (-0.06, -0.26, 1.32)
    r = 1.80

    # Octagonal dark cast-iron plinth (compact so riveted sphere dominates over ports).
    b.cyl("charcoal", (0.0, 0.0, 0.0), (0.0, 0.0, 0.17), 1.86, 8)
    b.cyl("iron", (c[0], c[1], 0.15), (c[0], c[1], 0.44), 1.56, 16)
    for sx in (-1, 1):
        for sy in (-1, 1):
            _reactor_corner_port(b, sx, sy)
    for pos, dxy in (((0.0, 2.38), (0, 1)), ((0.0, -2.38), (0, -1)),
                     ((2.38, 0.0), (1, 0)), ((-2.38, 0.0), (-1, 0))):
        _reactor_heat_port(b, pos[0], pos[1], dxy[0], dxy[1])

    # Iconic low-seated riveted pale olive-cream containment sphere.
    def shell(t):
        return "reactor_cream" if t >= .71 else "rustic_enamel" if t >= .50 else "rustic_olive"
    _uv_sphere(b, shell, c, r, segs=28, rings=14, z_clip=0.05)

    # Raised horizontal steel seam bands & crown bolt ring (zero halo glow).
    for dz in (-0.56, 0.34, 1.16):
        rr = sqrt(max(0.0, r * r - dz * dz))
        b.ring("rustic_steel", (c[0], c[1], c[2] + dz - 0.03), (c[0], c[1], c[2] + dz + 0.03),
               rr + 0.028, rr - 0.015, 28)
    rr_top = sqrt(r * r - 1.16 * 1.16) + 0.03
    for k in range(18):
        a = k * tau / 18
        bx, by = c[0] + rr_top * cos(a), c[1] + rr_top * sin(a)
        b.cyl("iron", (bx, by, c[2] + 1.18), (bx, by, c[2] + 1.23), 0.03, 6)

    # Low-profile bolted circular crown hatch cap matching Factorio's reactor.png.
    hx, hy, hz = c[0] - 0.25, c[1] + 0.08, c[2] + r - 0.06
    b.cyl("rustic_enamel", (hx, hy, hz), (hx, hy, hz + 0.12), 0.30, 16)
    b.cyl("iron", (hx, hy, hz + 0.11), (hx, hy, hz + 0.15), 0.26, 16)
    b.cyl("rustic_steel", (hx, hy, hz + 0.14), (hx, hy, hz + 0.18), 0.18, 14)
    for k in range(10):
        a = k * tau / 10
        b.cyl("rustic_steel", (hx + 0.225 * cos(a), hy + 0.225 * sin(a), hz + 0.12),
              (hx + 0.225 * cos(a), hy + 0.225 * sin(a), hz + 0.17), 0.025, 6)

    # Two west glowing green viewport hatches & clamped coolant column/pipes.
    _reactor_hatch_eye(b, glow, c, r, 232, 28)
    _reactor_hatch_eye(b, glow, c, r, 205, 5)
    col_x, col_y = c[0] - r * 0.90, c[1] - 0.34
    b.cyl("rustic_enamel", (col_x, col_y, 0.30), (col_x, col_y, 1.88), 0.25, 14)
    _uv_sphere(b, "rustic_enamel", (col_x, col_y, 1.88), 0.25, segs=12, rings=6)
    curved_pipe(b, "rustic_steel", [(col_x, col_y, 1.98), (col_x + 0.15, col_y + 0.10, 2.52),
                             (c[0] - 0.72, c[1] + 0.12, c[2] + 1.48)], 0.10, n=8, bend_r=0.22)
    curved_pipe(b, "iron", [(col_x - 0.18, col_y - 0.28, 0.35), (col_x - 0.22, col_y - 0.25, 1.55),
                            (c[0] - 1.10, c[1] - 0.25, c[2] + 1.15)], 0.085, n=8, bend_r=0.20)
    # Small south-west expansion sphere below lower viewport.
    _uv_sphere(b, "rustic_enamel", (c[0] - 1.12, c[1] - 1.26, 0.62), 0.60, segs=14, rings=8, z_clip=0.05)

    # Two signature thick brown corrugated hoses with bolted steel hull flanges.
    h1_root = (c[0] + 0.48, c[1] + 0.45, c[2] + r - 0.14)
    h2_root = (c[0] + 0.96, c[1] - 0.42, c[2] + 1.18)
    h1 = _cubic_curve(
        h1_root,
        (c[0] + 1.38, c[1] + 0.92, c[2] + r + 1.10),
        (c[0] + 2.08, c[1] + 1.02, 2.15),
        (c[0] + 1.72, c[1] + 0.85, 0.52),
        steps=38,
    )
    h2 = _cubic_curve(
        h2_root,
        (c[0] + 1.94, c[1] - 0.32, c[2] + 1.34),
        (c[0] + 2.08, c[1] - 0.58, 1.22),
        (c[0] + 1.78, c[1] - 0.68, 0.50),
        steps=36,
    )
    _bellows_hose(b, "hose_brown", h1, 0.21, segs=10, amp=0.14)
    _bellows_hose(b, "hose_brown", h2, 0.19, segs=10, amp=0.14)
    for collar, next_pt in ((h1_root, h1[1]), (h2_root, h2[1])):
        hd = unit(sub(next_pt, collar))
        hu, hv = basis(hd)
        b.cyl("rustic_steel", add(collar, mul(hd, -0.06)), add(collar, mul(hd, 0.08)), 0.33, 14)
        for k in range(8):
            ang = k * tau / 8
            bp = add(collar, add(mul(hu, 0.29 * cos(ang)), mul(hv, 0.29 * sin(ang))))
            b.cyl("iron", bp, add(bp, mul(hd, 0.10)), 0.024, 6)
    for y_boot in (0.85, -0.68):
        b.cyl("iron", (c[0] + 1.75, c[1] + y_boot, 0.12), (c[0] + 1.75, c[1] + y_boot, 0.62), 0.27, 12)

    # Three crimson corrugated hoses hugging the sphere surface cleanly into bolted socket collars.
    def _sphere_curve(angles_deg):
        pts_s = []
        for az_d, el_d, dr in angles_deg:
            az_r, el_r = radians(az_d), radians(el_d)
            d = (cos(el_r) * cos(az_r), cos(el_r) * sin(az_r), sin(el_r))
            pts_s.append(add(c, mul(d, r + dr)))
        return pts_s

    c1 = _sphere_curve([(228, 12, 0.04), (244, 8, 0.09), (262, 2, 0.09), (280, -4, 0.09), (296, -12, 0.03)])
    c2 = _sphere_curve([(266, 22, 0.03), (284, 16, 0.08), (302, 8, 0.08), (318, -2, 0.08), (332, -14, 0.03)])
    c3 = _sphere_curve([(242, -14, 0.03), (255, -20, 0.08), (268, -26, 0.08), (280, -32, 0.08), (290, -38, 0.03)])
    for crv, rad_c in ((c1, 0.075), (c2, 0.070), (c3, 0.068)):
        crv = [_lerp(a,b,t/4) for a,b in zip(crv,crv[1:]) for t in range(4)] + [crv[-1]]
        _bellows_hose(b, "hose_crimson", crv, rad_c, segs=8, amp=0.14)
        for end_pt in (crv[0], crv[-1]):
            n_out = unit(sub(end_pt, c))
            b.cyl("iron", add(end_pt, mul(n_out, -0.05)), add(end_pt, mul(n_out, 0.06)), rad_c * 1.5, 8)

    # Squat dark steel containment tank at south-east foot (0.98, -1.78).
    tx, ty = 0.98, -1.76
    b.cyl("iron", (tx, ty, 0.08), (tx, ty, 1.06), 0.56, 16)
    _uv_sphere(b, "iron", (tx, ty, 1.06), 0.56, segs=16, rings=6, scale=(1.0, 1.0, 0.45))
    for z_ring in (0.28, 0.66, 1.02):
        b.ring("charcoal", (tx, ty, z_ring - 0.03), (tx, ty, z_ring + 0.03), 0.59, 0.54, 16)
    b.cyl("rustic_steel", (tx, ty, 1.26), (tx, ty, 1.44), 0.12, 10)

    # Fixed coolant return between the expansion vessel and the steel foot tank.
    b.box("charcoal", (0,-1.78,.34), (1.16,.68,.58), .04)
    b.pipe("iron", [(-1.10,-1.79,.73),(-.63,-2.09,.64),(-.46,-2.16,.37),
                    (-.16,-2.21,.32),(.23,-2.20,.32),(.59,-2.03,.45)], .098, 9)
    b.pipe("thermal_copper", [(-.89,-1.89,.66),(-.63,-2.02,.66),(-.49,-2.04,.51),
                              (-.36,-2.04,.17),(-.18,-1.92,.13),(0,-1.82,.11)], .072, 8)
    b.pipe("thermal_copper", [(.09,-1.85,.74),(.16,-2.09,.68),(.22,-2.10,.47),
                              (.40,-2.06,.40),(.57,-2.04,.41)], .066, 8)
    # Lower access lens in the smaller expansion sphere.
    n = unit((-.38,-.89,.21))
    eye = add((c[0]-1.12,c[1]-1.26,.62),mul(n,.55))
    b.cyl("rustic_enamel",eye,add(eye,mul(n,.15)),.261,14)
    b.ring("iron",add(eye,mul(n,.145)),add(eye,mul(n,.20)),.22,.157,14)
    glow.cyl("reactor_glow",add(eye,mul(n,.144)),add(eye,mul(n,.173)),.167,14)
    # Straps follow the vessel's meridians, joining the riveted horizontal bands.
    for az in (110,166,245,301):
        pts = _sphere_curve([(az,el,.006) for el in range(-32,67,7)])
        b.pipe("tarnish",pts,.019,5)
    # Hot riser visible between the hose roots, clamped to the upper shell.
    path = _sphere_curve([(256,55,.02),(268,49,.085),(280,39,.10),
                          (293,27,.11),(310,23,.083),(321,29,.01)])
    b.pipe("thermal_copper",path,.087,9)
    for k in (0,2,4):
        b.cyl("iron",path[k],_lerp(path[k],path[k+1],.19),.119,9)
    _bellows_hose(b,"hose_crimson",_quad_curve((-1.07,-1.95,.53),(-1.03,-2.29,.32),
                  (-.66,-2.35,.108),steps=10),.081,segs=7)
    # The drain curls under the expansion vessel into the south return pipe.
    b.cyl("iron",(-.74,-2.32,.142),(-.59,-2.35,.108),.102,9)
    b.pipe("rustic_copper",[(-.66,-2.35,.108),(-.535,-2.35,.108),
                           (-.432,-2.25,.115),(-.432,-2.16,.346)],.064,8)
    b.cyl("iron",(-.432,-2.16,.208),(-.432,-2.16,.287),.084,8)
    b.pipe("deck",[(col_x,-.59,1.66),(-1.99,-.82,1.51),(-1.99,-1.09,.88),
                   (-1.78,-1.38,.71),(-1.47,-1.56,.69)],.102,8)
    # Keeper bands at both hose feet.
    for y_boot in (.85,-.68):
        x,y = c[0]+1.75,c[1]+y_boot
        b.cyl("patina",(x,y,.44),(x,y,.53),.302,12)
    return m


# ---------------------------------------------------------------------------
# 2. Accumulator (2x2)
# ---------------------------------------------------------------------------

def build_accumulator():
    """Factorio 2.1 HR accumulator: 4 blue-grey steel cans, low truss tray & HV arc."""
    m = Model("accumulator", bake_ao=True)
    b = m.body

    # Low cast-iron crate tray with corner feet & diagonal south front truss bars.
    b.box("charcoal", (0.0, 0.0, 0.21), (1.82, 1.82, 0.34), bevel=0.025)
    b.box("iron", (0.0, -0.91, 0.36), (1.82, 0.06, 0.06), bevel=0.01)
    b.box("iron", (0,-.919,.062),(1.82,.055,.066))
    for i in range(7):
        x = -.855 + i*.245
        b.beam("iron", (x,-.936,.06),(x,-.936,.34),.034,.024,up=(0,1,0))
        b.beam("rustic_steel", (x, -0.935, 0.34), (x + 0.24, -0.935, 0.06), 0.032, 0.024, up=(0, 1, 0))
    for sx in (-1, 1):
        for sy in (-1, 1):
            b.box("black", (sx * 0.80, sy * 0.80, 0.03), (0.18, 0.18, 0.06))

    # Four smooth brushed blue-grey steel capacitor cans (zero glowing rings). They stand by the hundreds: no face
    # is built that another covers, and the client's simplifier needs the whole under about 4,600 triangles for a far stage.
    zt = 1.15
    for sx in (-1, 1):
        for sy in (-1, 1):
            cx, cy = sx * 0.46, sy * 0.46
            b.cyl("charcoal", (cx, cy, 0.22), (cx, cy, 0.32), 0.455, 22, r2=0.446, caps=False)
            b.cyl("rustic_blue", (cx, cy, 0.30), (cx, cy, zt - 0.04), 0.445, 22, caps=False)
            b.cyl("cap_steel", (cx, cy, zt - 0.04), (cx, cy, zt + 0.04), 0.445, 22, r2=0.37)
            b.cyl("gunmetal", (cx,cy,zt-.04), (cx,cy,zt+.004), .450, 22, caps=False)
            b.cyl("gunmetal", (cx,cy,zt+.004), (cx,cy,zt+.012), .450, 22, r2=.396, caps=False)
            b.cyl("tarnish", (cx,cy,zt+.039), (cx,cy,zt+.056), .356, 22)
            b.cyl("scale", (cx,cy,.365), (cx,cy,.402), .457, 22, caps=False)
            b.cyl("scale", (cx,cy,.402), (cx,cy,.406), .457, 22, r2=.444, caps=False)
            # Stepped dark steel turret terminal cap + brass electrode post.
            tx, ty = cx * 0.85, cy
            b.cyl("iron", (tx, ty, zt + 0.02), (tx, ty, zt + 0.14), 0.165, 12)
            b.cyl("rustic_steel", (tx, ty, zt + 0.14), (tx, ty, zt + 0.20), 0.095, 10)
            b.cyl("rustic_brass", (tx, ty, zt + 0.20), (tx, ty, zt + 0.25), 0.045, 8)
            # Heavy muted yellow jumper loop arcing from cell cap into central bridge.
            curved_pipe(b, "ochre", [
                (tx, ty, zt + 0.22),
                (tx - sx * 0.04, ty, zt + 0.44),
                (sx * 0.13, ty * 0.78, zt + 0.40),
                (sx * 0.11, ty * 0.78, zt + 0.15),
            ], 0.042, n=6, bend_r=0.10, flanges=False)

    # E-W steel cell straps & central raised riveted bus bridge with ceramic blocks.
    for sy in (-1, 1):
        b.box("iron", (0.0, sy * 0.46, zt + 0.04), (0.82, 0.15, 0.08), bevel=0.015)
    b.box("rustic_steel", (0.0, 0.04, zt + 0.12), (0.36, 1.10, 0.12), bevel=0.025)
    for sx in (-1, 1):
        b.box("enamel", (sx * 0.075, 0.04, zt + 0.22), (0.09, 0.11, 0.09), bevel=0.01)

        # Insulated taps along either side of the bus join the wire lugs on each can.
        for sy in (-1,1):
            b.box("enamel",(sx*.088,sy*.35,zt+.195),(.12,.112,.088))
            b.cyl("gunmetal",(sx*.088,sy*.35,zt+.226),(sx*.088,sy*.35,zt+.263),.035,6)
            b.pipe("rustic_red" if sx>0 else "rustic_blue",
                   [(sx*.093,sy*.35,zt+.236),(sx*.185,sy*.29,zt+.245),
                    (sx*.20,sy*.095,zt+.257),(sx*.09,sy*.03,zt+.237)],.022,6)

    # Corner braced steel insulator posts (rear taller than front per Factorio HR sprite).
    for sx in (-1, 1):
        x = sx * 0.94
        # Front south posts braced diagonally to front middle of tray.
        b.beam("rustic_steel", (sx * 0.10, -0.94, 0.39), (x, -0.94, 0.98), 0.045, 0.038, up=(0, -1, 0))
        b.cyl("rustic_steel", (x, -0.94, 0.95), (x, -0.94, 1.38), 0.028, 6)
        _insulator(b, x, -0.94, 1.38)
        # Rear north posts braced diagonally to central bus bridge.
        b.beam("rustic_steel", (sx * 0.18, 0.40, zt + 0.12), (x, 0.94, 1.28), 0.045, 0.038)
        b.cyl("rustic_steel", (x, 0.94, 1.26), (x, 0.94, 1.60), 0.028, 6)
        _insulator(b, x, 0.94, 1.60)
        for y,top in ((-.94,1.38),(.94,1.60)):
            b.cyl("enamel", (x,y,top+.107),(x,y,top+.145), .059,8)
            b.cyl("gunmetal", (x,y,top+.203),(x,y,top+.267), .028,7)
        # Red (east) & blue (west) bus leads routed cleanly down beside the cans and along braces.
        wmat = "rustic_red" if sx > 0 else "rustic_blue"
        curved_pipe(b, wmat, [
            (sx * 0.10, -0.08, zt + 0.14),
            (sx * 0.18, -0.22, 0.72),
            (sx * 0.70, -0.92, 0.42),
            (x, -0.94, 0.98),
            (x, -0.94, 1.38),
        ], 0.016, n=5, bend_r=0.09, flanges=False)
        curved_pipe(b, wmat, [
            (sx * 0.10, 0.18, zt + 0.14),
            (sx * 0.20, 0.44, zt + 0.10),
            (x * 0.84, 0.86, 1.18),
            (x, 0.94, 1.60),
        ], 0.016, n=5, bend_r=0.09, flanges=False)

    # State-gated flicker comes from the existing lit_charge/lit_discharge drivers.
    # Corona is local to each binding post. Discharge bridges neighbouring posts.
    charge = m.part("anim_lit_charge")
    discharge = m.part("anim_lit_discharge")
    for sx in (-1,1):
        x = sx*.94
        for sy,z in ((-1,1.64),(1,1.86)):
            y = sy*.94
            charge.pipe("arc",[(x,y,z),(x-.038*sx,y,z+.063),
                        (x+.035*sx,y-.055*sy,z+.089),(x-.04*sx,y-.08*sy,z+.157),
                        (x-.155*sx,y-.12*sy,z+.175)],.009,5)
            charge.pipe("arc",[(x,y,z-.10),(x+.041*sx,y-.03*sy,z-.044),
                        (x+.038*sx,y-.093*sy,z-.027),(x+.047*sx,y-.13*sy,z+.04)],.007,5)
            pts = [(x*(1-k/10), y+sy*.039*sin(k*2.3), z+.13*sin(k*pi/20)
                    +.042*sin(k*4.7)*sin(k*pi/20)) for k in range(11)]
            pts[-1] = (0,y,z+.13)
            discharge.pipe("arc",pts,.012,5)
        discharge.pipe("arc",[(x,-.94,1.64),(x+.043*sx,-.66,1.61),(x,-.444,1.69),
                       (x+.044*sx,-.21,1.648),(x+.031*sx,.09,1.76),
                       (x+.046*sx,.27,1.725),(x-.028*sx,.63,1.864),(x,.94,1.86)],.009,5)
    return m


# ---------------------------------------------------------------------------
# 3. Solar panel (3x3)
# ---------------------------------------------------------------------------

def _louver_pt(pt, tilt_rad, bank_rad):
    """Apply Factorio's R(X, tilt) @ R(Y, -bank) order (Y bank first, then X tilt)."""
    p1 = rotate(pt, (0.0, -bank_rad, 0.0))
    return rotate(p1, (tilt_rad, 0.0, 0.0))


def _louver_face_rot(tilt_rad, bank_rad):
    """Return Euler angles equivalent to R(X, tilt) @ R(Y, -bank) for small box helper."""
    # Since forge.rotate applies X then Y then Z, compute basis from _louver_pt directly.
    ex = _louver_pt((1.0, 0.0, 0.0), tilt_rad, bank_rad)
    ey = _louver_pt((0.0, 1.0, 0.0), tilt_rad, bank_rad)
    ez = _louver_pt((0.0, 0.0, 1.0), tilt_rad, bank_rad)
    return ex, ey, ez


def _obox(part, mat, origin, center_local, size, ex, ey, ez):
    """Oriented box using orthonormal basis (ex, ey, ez)."""
    hx, hy, hz = size[0] * 0.5, size[1] * 0.5, size[2] * 0.5
    cx, cy, cz = center_local
    def wp(lx, ly, lz):
        return add(origin, add(add(mul(ex, cx + lx), mul(ey, cy + ly)), mul(ez, cz + lz)))
    corners = [
        wp(-hx, -hy, -hz), wp(hx, -hy, -hz), wp(hx, hy, -hz), wp(-hx, hy, -hz),
        wp(-hx, -hy, hz),  wp(hx, -hy, hz),  wp(hx, hy, hz),  wp(-hx, hy, hz),
    ]
    for quad in (
        (3, 2, 1, 0), (4, 5, 6, 7),
        (0, 1, 5, 4), (1, 2, 6, 5),
        (2, 3, 7, 6), (3, 0, 4, 7),
    ):
        part.face(mat, [corners[i] for i in quad])


def _add_louver(part, mx, my, mz, tilt_deg, bank_deg, length=2.74, width=0.80):
    """Build one of Factorio's 4 vertical north-south tilted & banked blue louvers."""
    ex, ey, ez = _louver_face_rot(radians(tilt_deg), radians(bank_deg))
    org = (mx, my, mz)

    # Six glazed modules share a backsheet. Split each at its central bus
    # to keep the darker inboard cells and the lighter outboard strip.
    _obox(part, "charcoal", org, (0,0,-.019), (width-.035,length-.03,.045), ex,ey,ez)
    step = (length-.048)/6
    for i in range(6):
        y = (i-2.5)*step
        half = (width-.068)/2
        for side, mat in ((-1,"rustic_solar"),(1,"solar_cell")):
            _obox(part,mat,org,(side*half*.5,y,.014),(half,step-.032,.028),ex,ey,ez)
        _obox(part,"rustic_blue",org,(0,y,.029),(.009,step-.032,.003),ex,ey,ez)
    for sign in (-1,1):
        _obox(part, "gunmetal", org, (sign*(width*.5-.017),0,.006),
              (.034,length,.070),ex,ey,ez)
    for k in range(7):
        y = (k-3)*step
        thk = .046 if k in (0,6) else .038
        _obox(part,"gunmetal",org,(0,y,.016),(width-.054,thk,.049),ex,ey,ez)
        # The outboard rail has a small copper keeper at each joint.
        _obox(part,"scale",org,(width*.5-.012,y,.023),(.045,.068,.063),ex,ey,ez)
        _obox(part,"steel",org,(width*.5-.012,y,.055),(.017,.028,.006),ex,ey,ez)
    # Longitudinal dark under-spine rail.
    _obox(part, "charcoal", org, (0.0, 0.0, -0.062), (0.072, length - 0.16, 0.076), ex, ey, ez)


def build_solar_panel():
    """Factorio 2.1 HR solar panel: four parallel banks of six blue modules."""
    m = Model("solar-panel", bake_ao=True)
    b = m.body
    tilt_deg, bank_deg = 13.95, 34.4
    length, width = 2.87, .854
    tr, br = radians(tilt_deg), radians(bank_deg)
    xs = (-1.104, -.368, .368, 1.104)

    # Stationary under-array ground frame, crossmember, stanchions & south claw feet.
    b.cyl("iron", (-1.12, -0.56, 0.14), (1.12, -0.56, 0.14), 0.045, 8)
    for x in xs:
        def xfp(pt, cx=x):
            return add((cx, -.055, .602), _louver_pt(pt, tr, br))
        for y in (-length * 0.5 + 0.16, length * 0.5 - 0.16):
            top = xfp((0.0, y, -0.08))
            b.box("charcoal", (top[0], top[1], top[2] * 0.5), (0.09, 0.09, max(0.05, top[2])))
            b.box("black", (top[0], top[1], 0.03), (0.14, 0.14, 0.06))
        foot = xfp((0.0, -length * 0.5 + 0.02, -0.07))
        b.box("black", (foot[0], -1.36, 0.03), (0.14, 0.18, 0.06), bevel=0.01)
        b.beam("iron", (foot[0], -1.32, 0.05), foot, 0.062, 0.052)
        b.beam("rustic_steel", (x, -0.56, 0.14), xfp((0.0, -0.45, -0.09)), 0.048, 0.048)

        # Fixed braces land on the rear post and the underside of the spine.
        rear = xfp((0,length*.5-.16,-.08))
        b.beam("iron", (rear[0],rear[1],.16), xfp((0,.48,-.086)), .049,.052)
        b.box("patina", (rear[0],rear[1],.062), (.167,.167,.048), .012)
        _add_louver(b,x,-.055,.602,tilt_deg,bank_deg,length,width)
    return m


# ---------------------------------------------------------------------------
# 4. Medium electric pole (1x1)
# ---------------------------------------------------------------------------

def _diamond(cx, cy, r, turn=45.0):
    out = []
    for i in range(4):
        a = radians(turn - 45.0 + 90.0 * i)
        out.append((cx + r * cos(a), cy + r * sin(a)))
    return out


def _lattice_tower(p, base, top, z0, z1, levels, mat, leg=0.055, brace=0.050, cross_x=False):
    zs = [z0 + (z1 - z0) * i / levels for i in range(levels + 1)]
    pts = [[(*_lerp(b, t, (z - z0) / (z1 - z0)), z) for b, t in zip(base, top)] for z in zs]
    for i in range(4):
        p.beam(mat, pts[0][i], pts[-1][i], leg, leg, up=(1, 1, 0))
    for k in range(levels):
        lo, hi = pts[k], pts[k + 1]
        for i in range(4):
            j = (i + 1) % 4
            finish = "conduit" if i == 2 else mat
            if cross_x or (k + i) % 2:
                p.beam(finish, lo[i], hi[j], brace, brace)
            if cross_x or not (k + i) % 2:
                p.beam(finish, lo[j], hi[i], brace, brace)
            p.beam(finish, hi[i], hi[j], brace, brace)
    return pts


def build_medium_electric_pole():
    """Factorio 2.1 HR medium pole: dark weathered rust lattice & exact wire POLE_POINTS."""
    m = Model("medium-electric-pole", bake_ao=True)
    b = m.body
    mat = "conduit"
    P = {
        "bx": -0.125, "by": -0.018, "br": 0.247,
        "tx": 0.162, "ty": -0.128, "tr": 0.103, "turn": 38.0,
        "z1": 4.25, "levels": 9, "leg": 0.068, "brace": 0.052, "core": 0.72,
        "gx": 0.15, "gy": 0.045, "gw": 0.234, "gh": 0.95,
        "hx": 0.215, "hz": 4.30, "hw": 0.45, "he": 0.508, "hd": 0.204, "hs": 0.208, "zc": 4.74,
        "wire_w": (0.234, 0.0, 4.947),
        "wire_r": (0.672, 0.0, 4.480),
        "wire_g": (-0.234, 0.0, 4.620),
    }

    bc, tc = (P["bx"], P["by"]), (P["tx"], P["ty"])
    base = _diamond(*bc, P["br"], turn=P["turn"])
    top = _diamond(*tc, P["tr"], turn=P["turn"])
    z1 = P["z1"]
    for x, y in base:
        b.box("charcoal", (x, y, 0.03), (0.10, 0.10, 0.06))
    bays = _lattice_tower(b, base, top, .04, z1, P["levels"], "pole_rust", leg=P["leg"], brace=P["brace"])
    # The exposed forward angles show worn copper-coloured edges and rivets.
    for i in (2,3):
        b.beam("conduit", add(bays[0][i],(0,-.032,0)),
               add(bays[-1][i],(0,-.032,0)),.038,.018,up=(0,-1,0))
        for row in bays[1:]:
            b.cyl("rustic_brass", add(row[i],(0,-.025,0)), add(row[i],(0,-.060,0)), .022,5)

    # Slim inner shadow core matches Factorio sprite's dark interior silhouette.
    cbase = [_lerp(q, bc, 1.0 - P["core"]) for q in base]
    ctop = [_lerp(q, tc, 1.0 - P["core"]) for q in top]
    for i in range(4):
        j = (i + 1) % 4
        b.face("black", [(*cbase[i], 0.04), (*cbase[j], 0.04), (*ctop[j], z1), (*ctop[i], z1)])

    # Iconic dark triangular gusset plate bracing the east base foot.
    gx, gy, gw, gh = P["gx"], P["gy"], P["gw"], P["gh"]
    b.beam("charcoal", (gx + 0.02, gy, 0.08), (gx + gw * 0.92, gy, gh * 0.24), 0.12, 0.06)
    b.beam("charcoal", (gx + 0.02, gy, gh * 0.92), (gx + gw * 0.92, gy, gh * 0.24), 0.09, 0.06)

    b.prism("pole_rust", [(gx-.02,gy-.032,.08),(gx+gw*.96,gy-.032,gh*.24),
                         (gx-.02,gy-.032,gh*.96)], (0,.064,0))
    b.beam("iron", (gx-.03,gy,.055), (gx+gw*.95,gy,.055),.095,.073)
    b.prism("pole_rust", [(gx-.03,gy-.03,.061),(gx+gw*.92,gy-.03,.061),
                         (gx+gw*.92,gy-.03,gh*.25)],(0,.06,0))
    # Diamond head frame, central cage & exact ceramic insulators at POLE_POINTS.
    hx, hz, zc = P["hx"], P["hz"], P["zc"]
    ring = [(hx - P["hw"], 0.0), (hx, -P["hd"]), (hx + P["he"], 0.0), (hx, P["hd"])]
    for i in range(4):
        a, c_pt = ring[i], ring[(i + 1) % 4]
        b.beam(mat, (*a, hz), (*c_pt, hz), 0.055, 0.06)
    b.beam(mat, (*ring[0], hz), (*ring[2], hz), 0.055, 0.055)
    b.box(mat, (hx, 0.0, 0.5 * (z1 + hz + 0.05)), (P["hs"] * 2, P["hs"] * 1.8, hz + 0.06 - z1), bevel=0.015)
    for x, y in _diamond(hx, 0.0, 0.20, turn=45.0):
        b.beam(mat, (x, y, hz), (hx + (x - hx) * 0.80, y * 0.80, zc), 0.036, 0.036)
    b.beam(mat, (hx - 0.15, 0.0, zc), (hx + 0.15, 0.0, zc), 0.042, 0.042)

    wx, wy, wz = P["wire_w"]
    b.beam(mat, (wx, wy, hz), (wx, wy, wz - 0.15), 0.04, 0.04)
    _insulator_at(b, P["wire_w"])
    gx_p, gy_p, gz_p = P["wire_g"]
    b.cyl("iron", (gx_p, gy_p, hz), (gx_p, gy_p, gz_p - 0.15), 0.025, 6)
    _insulator_at(b, P["wire_g"])
    rx_p, ry_p, rz_p = P["wire_r"]
    if rz_p - 0.15 > hz + 0.02:
        b.cyl("iron", (rx_p, ry_p, hz), (rx_p, ry_p, rz_p - 0.15), 0.025, 6)
    _insulator_at(b, P["wire_r"])

    # Yellow feed into the centre block, with the red and green leads
    # returning under opposite ends of the fixed diamond crossarm.
    b.box("ochre",(hx,0,hz+.118),(.231,.187,.15),.03)
    b.box("enamel",(hx,-.097,hz+.114),(.174,.019,.089))
    for name, sign, color in (("wire_r",1,"red"),("wire_g",-1,"green")):
        x,y,z = P[name]
        b.pipe(color,[(hx+sign*.056,-.09,hz+.10),(hx+sign*.177,-.15,hz-.013),
                      (x-sign*.065,-.099,hz-.10),(x,-.052,hz-.034),(x,y,z)],.018,6)
    b.pipe("ochre",[(hx-.06,0,hz+.183),(hx-.08,-.072,zc-.09),
                   (wx,-.065,zc-.036),(wx,wy,wz-.022)],.019,6)
    for name in ("wire_w","wire_g","wire_r"):
        x,y,z = P[name]
        b.cyl("enamel",(x,y,z-.034),(x,y,z-.004),.063,8,r2=.058)
        b.cyl("steel",(x,y,z+.056),(x,y,z+.095),.034,6)
    for sign in (-1,1):
        b.beam("rustic_copper",(hx+sign*.157,0,zc),(hx,sign*.16,zc),.033,.034)
        b.beam("rustic_copper",(hx+sign*.157,0,zc),(hx,-sign*.16,zc),.033,.034)
    return m


# ---------------------------------------------------------------------------
# 5. Big electric pole (2x2)
# ---------------------------------------------------------------------------

def build_big_electric_pole():
    """Factorio 2.1 HR big pole: dark blue-grey oxidized steel pylon & exact POLE_POINTS."""
    m = Model("big-electric-pole", bake_ao=True)
    b = m.body
    mat, rail = "pylon_steel", "gunmetal"
    P = {
        "zk": 1.57, "za": 2.99, "zb": 4.735, "zt": 5.47,
        "f_wf": 0.60, "f_wb": 0.585, "f_d": 0.6775,
        "k_wf": 0.4538, "k_wb": 0.3462, "k_d": 0.22,
        "a_wf": 0.315, "a_wb": 0.245, "a_d": 0.18,
        "b_wf": 0.1938, "b_wb": 0.19, "b_d": 0.285,
        "zx": 0.9925, "zl": 0.06, "foot_out": 0.135,
        "leg0": 0.145, "leg1": 0.125, "leg2": 0.10,
        "brace0": 0.044, "brace1": 0.059, "brace_far": 0.040, "brace2": 0.046,
        "ring": 0.050, "rail": 0.047,
        "bays_lo": 2, "bays_hi": 3,
        "lv1": -0.165, "lv2": 0.0, "lv3": -0.0075, "lv4": 0.075,
        "cage_w": 0.16, "cage_d": 0.125,
        "reach": 0.92, "arm_d": 0.14, "low_drop": 0.305, "high_drop": 0.55,
        "wire_w": (0.0, 0.0, 5.784),
        "wire_r": (0.906, 0.0, 4.967),
        "wire_g": (-0.906, 0.0, 4.967),
    }

    zk, za, zb, zt = P["zk"], P["za"], P["zb"], P["zt"]
    knots = [
        (0.0, P["f_wf"], P["f_wb"], P["f_d"]),
        (zk, P["k_wf"], P["k_wb"], P["k_d"]),
        (za, P["a_wf"], P["a_wb"], P["a_d"]),
        (zb, P["b_wf"], P["b_wb"], P["b_d"]),
    ]

    def half(z):
        for (z0, *w0), (z1, *w1) in zip(knots, knots[1:]):
            if z <= z1:
                t = (z - z0) / (z1 - z0)
                return tuple(u + (v - u) * t for u, v in zip(w0, w1))
        return tuple(knots[-1][1:])

    def corners(z):
        wf, wb, d = half(z)
        return [(wf, -d), (-wf, -d), (-wb, d), (wb, d)]

    def at(i, z):
        return (*corners(z)[i], z)

    # Corner anchor plates & outward gusset struts.
    for x, y in corners(0.0):
        b.box("charcoal", (x, y, 0.04), (0.178, 0.178, 0.08), bevel=0.015)
        sx = 1.0 if x > 0 else -1.0
        b.beam("iron", (x + sx * P["foot_out"], y, 0.08), (x, y, 0.08 + P["foot_out"] * 1.6), 0.055, 0.045)

        b.box("pole_rust",(x+sx*.099,y,.046),(.13,.098,.07))
        b.cyl("rustic_steel",(x+sx*.06,y,.07),(x+sx*.06,y,.12),.025,6)
        b.cyl("rustic_steel",(x-sx*.06,y,.07),(x-sx*.06,y,.12),.025,6)
    # Four tapered corner legs.
    for i in range(4):
        b.beam(mat, at(i, 0.04), at(i, zk), P["leg0"], P["leg0"], up=(1, 1, 0))
        b.beam(mat, at(i, zk), at(i, za), P["leg1"], P["leg1"], up=(1, 1, 0))
        b.beam(mat, at(i, za), at(i, zb), P["leg2"], P["leg2"], up=(1, 1, 0))

    # Lower knee X-bracing & crossbars.
    zx, zl, br = P["zx"], P["zl"], P["brace0"]
    for i in range(4):
        j = (i + 1) % 4
        b.beam(mat, at(i, zk), at(j, zk), P["ring"], P["ring"])
        if not (11 & (1 << i)):
            continue
        p_a, p_b = at(i, zx), at(j, zx)
        mid = _lerp(p_a, p_b, 0.5)
        for u_idx, v_idx in ((i, j), (j, i)):
            b.beam(mat, at(u_idx, zk), mid, br, br)
            b.beam(mat, mid, at(v_idx, zl), br, br)
        b.beam(mat, p_a, p_b, br, br)

    # Upper tapered X-braced shaft bays up to upper crossarm.
    n_lo, n_hi = P["bays_lo"], P["bays_hi"]
    levels = ([zk + (za - zk) * t / n_lo for t in range(n_lo + 1)]
              + [za + (zb - za) * t / n_hi for t in range(1, n_hi + 1)])
    for k in range(1, len(levels) - 1):
        levels[k] += P.get(f"lv{k}", 0.0)
    pattern = [1, 1, 3, 1]
    for k, (z0, z1) in enumerate(zip(levels, levels[1:])):
        for i in range(4):
            j = (i + 1) % 4
            pat = pattern[i]
            bw = P["brace_far"] if i == 2 else P["brace1"]
            if pat == 1 or (pat >= 2 and (k + pat + (i == 3)) % 2):
                b.beam("iron", at(i, z0), at(j, z1), bw, bw)
            if pat == 1 or (pat >= 2 and not (k + pat + (i == 3)) % 2):
                b.beam(mat, at(j, z0), at(i, z1), bw, bw)
            b.beam("iron", at(i, z1), at(j, z1), P["ring"], P["ring"])

    # Splice plates and rivets follow the taper at each change of section.
    for z in (zk,za,zb):
        for x,y in corners(z):
            side = 1 if y>0 else -1
            b.box("pole_rust",(x,y+side*.055,z),(.118,.041,.185))
            for dz in (-.053,.053):
                b.cyl("rustic_steel",(x,y+side*.07,z+dz),(x,y+side*.095,z+dz),.023,6)
    # Top crown cage + copper wire insulator.
    cw, cd = P["cage_w"], P["cage_d"]
    cage = [(cw, -cd), (-cw, -cd), (-cw, cd), (cw, cd)]
    for i, (x, y) in enumerate(cage):
        x0, y0 = corners(zb)[i]
        b.beam(mat, (x0, y0, zb), (x, y, zt), 0.072, 0.072, up=(1, 1, 0))
    for z_c, th in ((zb + (zt - zb) * 0.5, 0.052), (zt, 0.080)):
        for i in range(4):
            p_a, p_b = cage[i], cage[(i + 1) % 4]
            b.beam(rail, (*p_a, z_c), (*p_b, z_c), th, th)
    b.beam(mat, (-cw, 0.0, zt), (cw, 0.0, zt), 0.06, 0.06)
    wx, wy, wz = P["wire_w"]
    b.beam(mat, (wx, wy, zt), (wx, wy, wz - 0.15), 0.045, 0.045)
    _insulator_at(b, P["wire_w"])

    # Twin ladder crossarms, diagonal struts & vertical suspension tie-rods.
    reach, d = P["reach"], P["arm_d"]
    for z_arm, drop, rungs in ((za, P["low_drop"], (0.60,)), (zb, P["high_drop"], (0.56,))):
        for y in (-d, d):
            b.beam(rail, (-reach, y, z_arm), (reach, y, z_arm), P["rail"], P["rail"])
        for x in (-reach + 0.04,) + tuple(-r_v for r_v in rungs) + rungs + (reach - 0.04,):
            b.beam(rail, (x, -d, z_arm), (x, d, z_arm), 0.05, 0.06)
        for sx in (-1, 1):
            b.box(mat, (sx * reach, 0.0, z_arm - 0.005), (0.14, d * 2 + 0.06, 0.11), bevel=0.015)
            for sy in (-1, 1):
                wf, wb, wd = half(z_arm - drop)
                w = wf if sy < 0 else wb
                b.beam(mat, (sx * (reach - 0.10), sy * d, z_arm - 0.03),
                       (sx * w, sy * wd, z_arm - drop), P["brace2"], P["brace2"])

    for sx, kind in ((1, "wire_r"), (-1, "wire_g")):
        x, y, z = P[kind]
        # A steel stud closes the gap between the painted arm and porcelain.
        b.cyl("iron",(x,y,zb+.031),(x,y,z-.135),.039,8)
        _insulator_at(b, (sx * abs(x), y, z))
        for h in (z-.052,z+.015):
            b.cyl("enamel",(x,y,h),(x,y,h+.026),.068,8,r2=.053)
        b.cyl("steel",(x,y,z+.065),(x,y,z+.108),.029,6)
    for sx in (-1, 1):
        _insulator(b, sx * (reach - 0.05), 0.0, za + 0.05)
        b.pipe("charcoal", [(sx*(reach-.05),0,za+.20),(sx*(reach-.018),-.057,za+.53),
                            (sx*(reach-.027),-.09,zb-.12),(sx*(reach-.03),-.08,zb)],.012,6)
        for z in (za,zb):
            for u in (.56,reach-.045):
                for v in (-d,d):
                    b.cyl("scale",(sx*u,v,z+.02),(sx*u,v,z+.064),.033,6)

    # Both ends of every lead stay seated. The wire attachment points are
    # fixed in the game, including when neighbouring spans change direction.
    for kind,mat,sign in (("wire_r","red",1),("wire_g","green",-1)):
        start = at(0 if sign>0 else 1, zb-.23)
        end = P[kind]
        b.pipe(mat,_quad_curve(start,(sign*.62,-.30,zb-.62),end,steps=9),.021,6)
        b.cyl("iron",start,add(start,(0,-.082,0)),.052,8)
    b.pipe("ochre",[(0,-.14,zb),(.049,-.13,zb+.24),(.062,-.12,zt-.11),
                    (0,0,zt+.035),(wx,wy,wz-.03)],.021,6)
    return m


# ---------------------------------------------------------------------------
# Public targets map for tools/model_art/build.py
# ---------------------------------------------------------------------------

BUILDERS = {
    "nuclear-reactor": build_nuclear_reactor,
    "accumulator": build_accumulator,
    "solar-panel": build_solar_panel,
    "medium-electric-pole": build_medium_electric_pole,
    "big-electric-pole": build_big_electric_pole,
}
