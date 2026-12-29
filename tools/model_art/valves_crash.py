"""Batch 022 -- Fluid Valves (4-way directional) & Crash-Site Chests for the Foundry pack.

Blender Z-up tile coordinates: +X east, +Y north, +Z up.
Exports to glTF Y-up (-Z north) via forge.Model.save().

Models (5 prototypes, 14 GLBs total):
  - one-way-valve (+ -east, -south, -west)  : check valve, equal bars + arrow
  - overflow-valve (+ -east, -south, -west) : short outlet / long inlet bars + arrow
  - top-up-valve (+ -east, -south, -west)   : long outlet / short inlet bars + arrow
  - crash-site-chest-1                      : weathered safety-yellow salvage capsule with "079" stencil
  - crash-site-chest-2                      : weathered safety-yellow capsule with two heavy hoop bands
"""
from math import cos, pi, radians, sin, sqrt, tau

from fittings import coupling, section
from forge import Model, Z, cross, dot, sub

FACINGS = ("", "-east", "-south", "-west")


# ---------------------------------------------------------------------------
# Rotation helpers (quarter turns CW about +Z)
# ---------------------------------------------------------------------------

def _rot_xy(x, y, facing):
    if facing == 0:
        return x, y
    if facing == 1:
        return y, -x
    if facing == 2:
        return -x, -y
    return -y, x


def _rot_xyz(pt, facing):
    x, y = _rot_xy(pt[0], pt[1], facing)
    return (x, y, pt[2])


def _rot_vec(v, facing):
    x, y = _rot_xy(v[0], v[1], facing)
    return (x, y, v[2])


class _RotPart:
    """Delegate forge.Part geometry calls rotated by `facing` quarter turns CW about +Z."""

    def __init__(self, part, facing):
        self._p = part
        self._f = facing

    def _pts(self, pts):
        return [_rot_xyz(q, self._f) for q in pts]

    def face(self, mat, points, uv=None, normals=None, concave=False):
        nrms = [_rot_vec(n, self._f) for n in normals] if normals else None
        self._p.face(mat, self._pts(points), uv=uv, normals=nrms, concave=concave)

    def prism(self, mat, points, offset):
        self._p.prism(mat, self._pts(points), _rot_vec(offset, self._f))

    def box(self, mat, center, size, bevel=0, rot=(0, 0, 0)):
        if self._f % 2:
            s_x = 1 if self._f == 1 else -1
            rx, ry = rot[1] * s_x, -rot[0] * s_x
            self._p.box(mat, _rot_xyz(center, self._f), (size[1], size[0], size[2]),
                        bevel=bevel, rot=(rx, ry, rot[2]))
        else:
            s_mul = 1 if self._f == 0 else -1
            self._p.box(mat, _rot_xyz(center, self._f), size, bevel=bevel,
                        rot=(rot[0] * s_mul, rot[1] * s_mul, rot[2]))

    def beam(self, mat, a, b, width, depth=None, up=Z):
        self._p.beam(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f),
                     width, depth, up=_rot_vec(up, self._f))

    def cyl(self, mat, a, b, r, n=10, r2=None, caps=True):
        self._p.cyl(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), r, n, r2=r2, caps=caps)

    def ring(self, mat, a, b, outer, inner, n=12):
        self._p.ring(mat, _rot_xyz(a, self._f), _rot_xyz(b, self._f), outer, inner, n)

    def pipe(self, mat, points, r, n=8):
        self._p.pipe(mat, self._pts(points), r, n)


# ---------------------------------------------------------------------------
# Valve Indicator Plate (matches Factorio 2.1 ref-{north,east,south,west}.png)
# ---------------------------------------------------------------------------

def _plate_xf(px, py, facing):
    """Map North-reference plate coordinates (px, py) to world XY for `facing`.

    Matches Factorio 2.1's exact sprite convention:
      - North (0): arrow on LEFT (-X), points UP (+Y), bars on RIGHT (+X), right-aligned.
      - East  (1): North rotated 90 deg CW -> arrow on TOP (+Y), points RIGHT (+X),
                   bars on BOTTOM (-Y), bottom-aligned.
      - South (2): North flipped Y -> arrow on LEFT (-X), points DOWN (-Y),
                   bars on RIGHT (+X), right-aligned.
      - West  (3): East flipped X -> arrow on TOP (+Y), points LEFT (-X),
                   bars on BOTTOM (-Y), bottom-aligned.
    """
    if facing == 0:
        return (px, py)
    if facing == 1:
        return (py, -px)
    if facing == 2:
        return (px, -py)
    return (-py, -px)


def _plate_box(p, mat, x0, y0, x1, y1, z0, z1, facing):
    """Axis-aligned box on the top indicator plate transformed with exact sprite parity."""
    ax, ay = _plate_xf(x0, y0, facing)
    bx, by = _plate_xf(x1, y1, facing)
    cx, cy, cz = 0.5 * (ax + bx), 0.5 * (ay + by), 0.5 * (z0 + z1)
    sx, sy, sz = abs(bx - ax), abs(by - ay), abs(z1 - z0)
    p.box(mat, (cx, cy, cz), (sx, sy, sz))


def _plate_prism(p, mat, pts_xy, z0, z1, facing):
    """Solid extruded polygon on top indicator plate with outward CCW winding."""
    pts = [(*_plate_xf(px, py, facing), z0) for px, py in pts_xy]
    area = sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1]
               for i in range(len(pts)))
    if area < 0.0:
        pts.reverse()
    p.prism(mat, pts, (0.0, 0.0, z1 - z0))


def _add_indicator_plate(p, kind, facing, z_base=0.955):
    """Build recessed brushed-steel top indicator plate matching Factorio's 4-dir sprites.

    kind: 'one-way' (equal bars), 'overflow' (short top / long bottom),
          'top-up' (long top / short bottom) in North reference coords.
    """
    half, rim_w = .454, .031
    z_plate_top, z_mark_top = z_base+.023, z_base+.031
    p.box("iron", (0,0,z_base-.044), (.891,.891,.076), bevel=.012)
    p.box("black", (0,0,z_base-.008), (2*half,2*half,.021))
    p.box("concrete", (0,0,z_base+.0115), (.85,.85,.023))
    for sign in (-1,1):
        line = sign*(half-rim_w/2)
        p.box("black", (0,line,z_base+.017), (2*half,rim_w,.034))
        p.box("black", (line,0,z_base+.017), (rim_w,2*(half-rim_w),.034))

    # Each cross and the arrow are single reliefs. No overlapping top faces.
    for sx in (-1,1):
        for sy in (-1,1):
            cx, cy = sx*.354, sy*.354
            cross_xy = [(cx+u*.016,cy+v*.016) for u,v in (
                (-1,3),(1,3),(1,1),(3,1),(3,-1),(1,-1),
                (1,-3),(-1,-3),(-1,-1),(-3,-1),(-3,1),(-1,1))]
            _plate_prism(p, "black", cross_xy, z_plate_top-.002, z_mark_top, facing)

    x = -.258
    arrow = [(x-.017,-.25), (x+.017,-.25), (x+.017,.153),
             (x+.052,.122), (x,.285), (x-.052,.122), (x-.017,.153)]
    _plate_prism(p, "black", arrow, z_plate_top-.002, z_mark_top, facing)
    bar_r, bar_long, bar_short, bar_h = .29, .413, .263, .105
    if kind == "one-way":
        top_len, bot_len = bar_long, bar_long
    elif kind == "overflow":
        top_len, bot_len = bar_short, bar_long
    elif kind == "top-up":
        top_len, bot_len = bar_long, bar_short
    else:
        raise ValueError(f"unknown valve kind: {kind}")

    for y, length in ((.145,top_len),(-.145,bot_len)):
        _plate_box(p, "black", bar_r-length, y-bar_h/2, bar_r, y+bar_h/2,
                   z_plate_top-.002, z_mark_top, facing)


# ---------------------------------------------------------------------------
# Shared Valve Core Body & Exact Zenith Pipe Couplings
# ---------------------------------------------------------------------------

def _valve_couplings_and_body(p_raw, rp, facing, profile, collar_mat, waist_mat, z_crown=0.955):
    """Exact opposed fittings.coupling ends + heavy cast-iron/gunmetal saddle & valve body."""
    horiz = (facing % 2 == 1)
    for (fx, fy), (nx, ny) in (((0.0, 0.5), (0, 1)), ((0.0, -0.5), (0, -1))):
        face = _rot_xy(fx, fy, facing)
        norm = _rot_xy(nx, ny, facing)
        coupling(p_raw, face, norm, profile, horizontal=horiz)

    height, outer, inner, _, _ = section(profile, horiz)
    depth = 0.050 if profile == "zenith" else 0.064
    flange_y = 0.5 - depth  # 0.45 for zenith

    # Grounded cast-iron cradle saddle resting solidly at z=0.0 with bolt pads.
    rp.box("iron", (0.0, 0.0, 0.055), (0.86, 0.80, 0.11), bevel=0.015)
    for sx in (-1, 1):
        for sy in (-1, 1):
            rp.box("charcoal", (sx * 0.36, sy * 0.34, 0.04), (0.14, 0.14, 0.08))
            rp.cyl("rustic_steel", (sx * 0.36, sy * 0.34, 0.08), (sx * 0.36, sy * 0.34, 0.12), 0.028, 6)

    # Heavy central flow barrel tying both coupling necks smoothly.
    barrel_r = outer * 0.89  # ~0.40 for zenith
    # Seat the barrel behind the socket back wall (.087 from the tile edge).
    rp.cyl("gunmetal", (0,-.407,height), (0,.407,height), barrel_r, 14)

    # Cast-iron collar bolsters abutting each pipe coupling flange.
    for sy in (-1, 1):
        y0 = sy * (flange_y - 0.004)
        y1 = sy * (flange_y - 0.092)
        rp.ring("iron", (0, y0, height), (0, y1, height), outer*.94, inner*.95, 14)
        # Subtle worn rust ring right behind the flange shoulder.
        rp.ring("rust_smooth", (0.0, y1, height), (0.0, y1 - sy * 0.022, height),
                outer * 0.90, outer * 0.78, 14)

    # Structural side cradle cheeks & longitudinal tie ribs joining N/S flanges.
    rp.box("charcoal", (0.0, 0.0, 0.34), (0.76, 0.68, 0.44), bevel=0.02)
    for sx in (-1, 1):
        for rz in (0.28, 0.56):
            rp.box("iron", (sx * 0.39, 0.0, rz), (0.06, 0.82, 0.075), bevel=0.008)

    # Upper machined bonnet housing rising cleanly beneath the recessed indicator plate.
    neck_h = z_crown - 0.72
    rp.box("gunmetal", (0.0, 0.0, 0.72 + neck_h * 0.34), (0.74, 0.74, neck_h * 0.68), bevel=0.018)
    # Bonnet collar below the top indicator plate.
    rp.box(collar_mat, (0.0, 0.0, z_crown - 0.088), (0.72, 0.72, 0.056), bevel=0.012)
    rp.box(waist_mat, (0.0, 0.0, 0.62), (0.79, 0.62, 0.062), bevel=0.010)

    # Four corner flange studs.
    for sx in (-1, 1):
        for sy in (-1, 1):
            rp.cyl("rustic_steel", (sx * 0.33, sy * 0.33, z_crown - 0.12),
                   (sx * 0.33, sy * 0.33, z_crown - 0.04), 0.026, 6)


def _build_valve(kind, facing, profile):
    # The three valves share a casting. The plate alone distinguishes their
    # functions in the sprites. Keep both pipe faces clear up to the lip.
    m = Model(kind+"-valve"+FACINGS[facing])
    rp = _RotPart(m.body, facing)
    z_crown = .980
    _valve_couplings_and_body(m.body, rp, facing, profile,
                              collar_mat="iron", waist_mat="rustic_steel", z_crown=z_crown)
    _add_indicator_plate(m.body, kind, facing, z_base=z_crown)
    return m


def build_one_way_valve(facing=0, profile="zenith"):
    return _build_valve("one-way", facing, profile)


def build_overflow_valve(facing=0, profile="zenith"):
    return _build_valve("overflow", facing, profile)


def build_top_up_valve(facing=0, profile="zenith"):
    return _build_valve("top-up", facing, profile)


# ---------------------------------------------------------------------------
# 4-5. Crash-Site Chests (Salvaged Safety-Yellow Horizontal Capsules)
# ---------------------------------------------------------------------------

def _xform_pod(pt, yaw, tilt=0.0):
    """Rotate local cylinder point (x along axis, y width, z height) and ground offset."""
    x, y, z = pt
    # Tiny pitch tilt for battered crash-landed feel.
    ct, st = cos(tilt), sin(tilt)
    x2, z2 = x * ct - z * st, x * st + z * ct
    cy, sy = cos(yaw), sin(yaw)
    return (x2 * cy - y * sy, x2 * sy + y * cy, z2)


def _safe_face(p, mat, pts):
    def _ok(a, b, c):
        cr = cross(sub(b, a), sub(c, a))
        return dot(cr, cr) > 1e-12
    if len(pts) == 4:
        ok0 = _ok(pts[0], pts[1], pts[2])
        ok1 = _ok(pts[0], pts[2], pts[3])
        if ok0 and ok1:
            p.face(mat, pts)
        elif ok0:
            p.face(mat, [pts[0], pts[1], pts[2]])
        elif ok1:
            p.face(mat, [pts[0], pts[2], pts[3]])
    elif len(pts) == 3 and _ok(pts[0], pts[1], pts[2]):
        p.face(mat, pts)
    elif len(pts) > 4 and _ok(pts[0], pts[1], pts[2]):
        p.face(mat, pts)


def _clamped_ring(p, mat, x_pos, width, outer_r, inner_r, yaw, center_z, n=18):
    """Horizontal cylinder ring rotated by yaw with bottom vertices clamped flat at z=0.0."""
    def pt(dx, r, a):
        wx, wy, wz = _xform_pod((x_pos + dx, r * cos(a), center_z + r * sin(a)), yaw)
        return (wx, wy, max(0.0, wz))
    hw = width * 0.5
    o0 = [pt(-hw, outer_r, tau * i / n) for i in range(n)]
    o1 = [pt(hw, outer_r, tau * i / n) for i in range(n)]
    in0 = [pt(-hw, inner_r, tau * i / n) for i in range(n)]
    in1 = [pt(hw, inner_r, tau * i / n) for i in range(n)]
    for i in range(n):
        j = (i + 1) % n
        if max(o0[i][2], o0[j][2], o1[i][2], o1[j][2]) > 1e-4:
            _safe_face(p, mat, [o0[j], o1[j], o1[i], o0[i]])
        if max(in0[i][2], in0[j][2], in1[i][2], in1[j][2]) > 1e-4:
            _safe_face(p, mat, [in0[i], in1[i], in1[j], in0[j]])
        if max(o0[i][2], o0[j][2], in0[j][2], in0[i][2]) > 1e-4:
            _safe_face(p, mat, [o0[j], o0[i], in0[i], in0[j]])
        if max(o1[j][2], o1[i][2], in1[i][2], in1[j][2]) > 1e-4:
            _safe_face(p, mat, [o1[i], o1[j], in1[j], in1[i]])


def _loft_pod_shell(p, stations, yaw, center_z, n=16, dent_fn=None, mat_fn=None, ground_z=0.0):
    """Loft a horizontal battered capsule hull resting flat on `ground_z`."""
    rings = []
    for si, (sx, sr) in enumerate(stations):
        ring = []
        for i in range(n):
            a = tau * i / n
            dr = dent_fn(si, sx, a) if dent_fn else 0.0
            r = sr + dr
            lx, ly, lz = sx, r * cos(a), center_z + r * sin(a)
            wx, wy, wz = _xform_pod((lx, ly, lz), yaw)
            # Flatten bottom contact skirt cleanly at ground_z to simulate settled wreckage.
            ring.append((wx, wy, max(ground_z, wz)))
        rings.append(ring)

    for si in range(len(stations) - 1):
        r0, r1 = rings[si], rings[si + 1]
        for i in range(n):
            j = (i + 1) % n
            ang = tau * (i + 0.5) / n
            mat = mat_fn(si, ang) if mat_fn else "rustic_yellow"
            _safe_face(p, mat, [r0[j], r1[j], r1[i], r0[i]])
    return rings


def _pod_endcap(p, x_pos, sign_x, radius, yaw, center_z, n=16, mat_outer="iron",
                mat_rim="rust_smooth", mat_inner="charcoal", mat_hub="iron", mat_bolt="rustic_steel"):
    """Recessed circular industrial bulkhead end-cap with central hub plug & radial bolt ring."""
    def pt(dx, r, a, dz=0.0):
        wx, wy, wz = _xform_pod((x_pos + sign_x * dx, r * cos(a), center_z + r * sin(a) + dz), yaw)
        return (wx, wy, max(0.0, wz))

    r_col = radius
    r_cav = radius * 0.62
    r_hub = radius * 0.25

    rings = [
        (0.00, r_col, mat_outer),
        (0.045, r_col * 0.86, mat_rim),
        (0.055, r_cav, mat_inner),
        (-0.045, r_cav * 0.90, mat_outer),
        (-0.045, r_hub * 1.15, mat_inner),
        (0.050, r_hub, mat_hub),
    ]
    prev_pts = [pt(rings[0][0], rings[0][1], tau * i / n) for i in range(n)]
    for dx, rr, mat in rings[1:]:
        cur_pts = [pt(dx, rr, tau * i / n) for i in range(n)]
        for i in range(n):
            j = (i + 1) % n
            quad = [prev_pts[i], prev_pts[j], cur_pts[j], cur_pts[i]] if sign_x > 0 else \
                   [prev_pts[j], prev_pts[i], cur_pts[i], cur_pts[j]]
            _safe_face(p, mat, quad)
        prev_pts = cur_pts

    # End cap center disc.
    p.face(mat_hub, prev_pts if sign_x > 0 else prev_pts[::-1])

    # 8 recessed collar flange bolts around the bulkhead cavity rim.
    for k in range(8):
        a = k * tau / 8.0
        bx, by = (r_cav + r_col * 0.86) * 0.5 * cos(a), (r_cav + r_col * 0.86) * 0.5 * sin(a)
        a0 = _xform_pod((x_pos + sign_x * 0.04, bx, center_z + by), yaw)
        a1 = _xform_pod((x_pos + sign_x * 0.075, bx, center_z + by), yaw)
        if min(a0[2], a1[2]) > 0.04:
            p.cyl(mat_bolt, a0, a1, 0.022, 6)

    # 6 chunky protruding retaining lug studs around the outer yellow collar ring.
    for k in range(6):
        a = k * tau / 6.0 + pi / 6.0
        # Skip the buried bottom lug.
        if sin(a) < -0.78:
            continue
        r0 = radius * 0.94
        r1 = radius + .083
        b0 = _xform_pod((x_pos - sign_x * .031, r0 * cos(a), center_z + r0 * sin(a)), yaw)
        b1 = _xform_pod((x_pos - sign_x * .031, r1 * cos(a), center_z + r1 * sin(a)), yaw)
        if min(b0[2],b1[2]) > .04:
            p.cyl(mat_bolt, b0, b1, .036, 6)


# The conical section between the retention bands carries the stamped number.
_POD_TAPER = .19


def _stencil_stroke_on_shell(p, u0, a0, u1, a1, half_w, radius, yaw, center_z, mat="charcoal",
                             thick=.005):
    """Draw a dark stencil bar conforming smoothly onto the horizontal capsule surface."""
    du, da = u1 - u0, a1 - a0
    steps = max(2, int(abs(da) / 0.14) + 1)
    for s in range(steps):
        t0, t1 = s / steps, (s + 1) / steps
        uu0, aa0 = u0 + du * t0, a0 + da * t0
        uu1, aa1 = u0 + du * t1, a0 + da * t1
        # Tangent perpendicular in (u, r*a) space.
        lu, la = du, da * radius
        ln = max(1e-6, sqrt(lu * lu + la * la))
        pu, pa = -la / ln * half_w, lu / ln * half_w / radius
        corners = [
            (uu0 + pu, aa0 + pa),
            (uu1 + pu, aa1 + pa),
            (uu1 - pu, aa1 - pa),
            (uu0 - pu, aa0 - pa),
        ]
        def surface(u, a, lift):
            # Project onto the flat panel between adjacent 20-sided shell ribs.
            pitch = tau/20
            radial = (radius-_POD_TAPER*u)*cos(pitch/2)/cos(a%pitch-pitch/2)+lift
            return _xform_pod((u, radial*cos(a), center_z+radial*sin(a)), yaw)
        bot = [surface(u,a,-.008) for u,a in corners]
        top = [surface(u,a,thick) for u,a in corners]
        # Ensure outward surface winding.
        c_mid = _xform_pod((0.5 * (uu0 + uu1), 0.0, center_z), yaw)
        t_mid = tuple(sum(top[k][i] for k in range(4)) * 0.25 for i in range(3))
        if dot(cross(sub(top[1], top[0]), sub(top[2], top[0])), sub(t_mid, c_mid)) < 0.0:
            top.reverse()
            bot.reverse()
        p.face(mat, top)
        for i in range(4):
            j = (i + 1) % 4
            p.face(mat, [bot[i], bot[j], top[j], top[i]])


def _add_079_stencil(p, radius, yaw, center_z):
    """Clean dark stenciled '079' markings curved across the front-upper yellow hull."""
    ac = pi*.656
    hw = .016
    r_surf = radius
    a_t, a_m, a_b = ac-.304, ac, ac+.318

    # '0' (left, u in [-0.26, -0.11])
    _stencil_stroke_on_shell(p, -0.25, a_t, -0.12, a_t, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, -0.25, a_b, -0.12, a_b, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, -0.25, a_t, -0.25, a_b, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, -0.12, a_t, -0.12, a_b, hw, r_surf, yaw, center_z)

    # '7' (center, u in [-0.06, +0.07])
    _stencil_stroke_on_shell(p, -0.06, a_t, 0.07, a_t, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, 0.06, a_t, -0.03, a_b, hw, r_surf, yaw, center_z)

    # '9' (right, u in [+0.13, +0.26])
    _stencil_stroke_on_shell(p, 0.13, a_t, 0.26, a_t, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, 0.13, a_m, 0.26, a_m, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, 0.13, a_t, 0.13, a_m, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, 0.26, a_t, 0.26, a_b, hw, r_surf, yaw, center_z)
    _stencil_stroke_on_shell(p, 0.14, a_b, 0.26, a_b, hw, r_surf, yaw, center_z)


def build_crash_site_chest_1(profile="zenith"):
    """Weathered faded safety-yellow cylindrical salvage pod with '079' dark stencil."""
    m = Model("crash-site-chest-1", seconds=2.0)
    p = m.body
    yaw = radians(28)
    center_z, r_mid, n = .198, .411, 20
    stations = [(-.56,.384), (-.501,.463)]
    stations.extend((x,r_mid-_POD_TAPER*x) for x in (-.39,-.18,0,.18,.36))
    stations.extend(((.491,.299),(.56,.225)))

    def dent(si, sx, a):
        # Keep the numbered front panels planar under the raised strokes.
        if si in (1,6,7) and .25 < a < 1.46:
            return -.027*sin((a-.25)*pi/1.21)
        return 0

    def hull_mat(si, ang):
        if sin(ang) < -.29:
            return "crash_scorch"
        if sin(ang) < .39:
            return "scale" if si%2 else "crash_ochre"
        if si in (0,7) and cos(ang*5) > .56:
            return "tarnish"
        return "rustic_yellow" if si in (2,4,6) else "ochre_smooth"

    _loft_pod_shell(p, stations, yaw, center_z, n=n, dent_fn=dent, mat_fn=hull_mat)
    for x in (-.351,.349):
        r = r_mid-_POD_TAPER*x
        _clamped_ring(p, "crash_scorch", x, .104, r+.018, r-.038, yaw, center_z,n)
        _clamped_ring(p, "patina", x-.038, .018, r+.023, r+.009, yaw, center_z,n)
    for x, radius in (stations[0],stations[-1]):
        _pod_endcap(p,x,1 if x>0 else -1,radius,yaw,center_z,n=n,
                    mat_rim="tarnish",mat_outer="charcoal",mat_bolt="steel")

    # Crisp dark stenciled "079" detail conforming onto the front-upper yellow hull.
    _add_079_stencil(p, r_mid, yaw, center_z)

    return m


def build_crash_site_chest_2(profile="zenith"):
    """Weathered faded-yellow horizontal salvage capsule with heavy riveted hoop bands."""
    m = Model("crash-site-chest-2", seconds=2.0)
    p = m.body
    yaw = radians(-33)
    center_z = .185
    n = 18

    # Slightly chunkier, barrel-ribbed capsule oriented opposite diagonal matching sprite.
    stations = [
        (-0.52, 0.365),
        (-0.44, 0.430),
        (-0.30, 0.458),
        (-0.14, 0.468),
        (0.00, 0.472),
        (0.14, 0.466),
        (0.30, 0.455),
        (0.44, 0.425),
        (0.52, 0.360),
    ]

    def dent(si, sx, a):
        d = 0.0
        if si in (2, 3, 5) and 1.2 < a < 2.6:
            d -= .043 * sin((a - 1.2) / 1.4 * pi)
        return d

    def hull_mat(si, ang):
        if sin(ang) < -.12:
            return "crash_scorch"
        if sin(ang) < .32:
            return "scale" if si%2 else "patina"
        if (si in (3,4) and cos(5*ang+si) > .38) or (si in (0,7) and cos(6*ang)>.4):
            return "tarnish"
        return "yellow" if si in (1,3,4,6) else "ochre_smooth"

    _loft_pod_shell(p, stations, yaw, center_z, n=n, dent_fn=dent, mat_fn=hull_mat)

    # Heavy transverse riveted steel hoop bands characteristic of crash-site-chest-2.
    for sx, r_band in ((-.292,.481),(.292,.477)):
        w = .055
        _clamped_ring(p, "crash_scorch", sx, w * 2.0, r_band, r_band - 0.036, yaw, center_z, 18)
        _clamped_ring(p, "patina", sx, w * 0.9, r_band + 0.008, r_band - 0.010, yaw, center_z, 18)
        # Rivet heads ringing the upper exposed arch of each heavy hoop band.
        for k in range(10):
            a = -0.35 + k * (pi + 0.70) / 9.0
            if sin(a) < -0.45:
                continue
            r0 = r_band - 0.006
            r1 = r_band + 0.022
            b0 = _xform_pod((sx, r0 * cos(a), center_z + r0 * sin(a)), yaw)
            b1 = _xform_pod((sx, r1 * cos(a), center_z + r1 * sin(a)), yaw)
            if min(b0[2], b1[2]) > .019:
                p.cyl("rustic_steel", b0, b1, .018, 6)

    # Dark chamfered circular bulkhead end-caps.
    for x, radius in (stations[0],stations[-1]):
        _pod_endcap(p,x,1 if x>0 else -1,radius,yaw,center_z,n=n,
                    mat_outer="charcoal",mat_rim="iron",mat_bolt="steel")
    return m


# ---------------------------------------------------------------------------
# Validation Suite
# ---------------------------------------------------------------------------

def _check_model(m, is_valve=False, facing=0, profile="zenith"):
    """Validate zero degenerate tris, unit normals, UVs in [0,1], <= 16 swatches, coupling alignment."""
    from forge import finish
    swatch_ids = set()
    tris = 0
    lo = [float("inf")] * 3
    hi = [float("-inf")] * 3
    for p in m.parts:
        for key, (vertices, indices) in p.groups.items():
            tris += len(indices) // 3
            for xyz, n, uv in vertices:
                swatch_ids.add(int(finish.GRID * uv[0]) + finish.GRID * int(finish.GRID * uv[1]))
                assert abs(dot(n, n) - 1.0) < 1e-4, f"{m.name}: non-unit normal {n}"
                assert all(0.0 <= c <= 1.0 for c in uv), f"{m.name}: UV out of [0,1]: {uv}"
                # glTF Y-up: (x, y_up, z_south)
                for i in range(3):
                    lo[i] = min(lo[i], xyz[i] + (p.pivot[i] if i == 0 else 0.0))
                    hi[i] = max(hi[i], xyz[i] + (p.pivot[i] if i == 0 else 0.0))
            for i in range(0, len(indices), 3):
                a, b, c = [vertices[k][0] for k in indices[i:i + 3]]
                cr = cross(sub(b, a), sub(c, a))
                assert dot(cr, cr) > 1e-18, f"{m.name}: degenerate tri {a}, {b}, {c}"
    assert len(swatch_ids) <= 16, f"{m.name}: uses {len(swatch_ids)} swatches (>16)"
    assert abs(lo[1]) <= 0.02, f"{m.name}: lowest point y={lo[1]:.4f} not grounded"
    assert tris <= 3000, f"{m.name}: {tris} tris exceeds 3000 budget"
    if is_valve:
        # Check couplings sit cleanly at tile edge +/-0.50 with zero geometry protruding past.
        axis_idx = 0 if (facing % 2 == 1) else 2  # X for E/W, Z for N/S in glTF
        assert abs(lo[axis_idx] + 0.5) < 0.005, f"{m.name}: coupling lo={lo[axis_idx]:.4f} != -0.5"
        assert abs(hi[axis_idx] - 0.5) < 0.005, f"{m.name}: coupling hi={hi[axis_idx]:.4f} != +0.5"
        # Check perpendicular width fits within 1.0 + 0.10 overhang.
        perp_idx = 2 if (facing % 2 == 1) else 0
        assert hi[perp_idx] - lo[perp_idx] <= 1.10, f"{m.name}: width exceeds 1.10"
        assert abs(0.5 * (lo[perp_idx] + hi[perp_idx])) <= 0.04, f"{m.name}: off-center"
    return {"tris": tris, "swatches": len(swatch_ids),
            "size": [round(hi[i] - lo[i], 3) for i in range(3)]}


def validate(profile="zenith"):
    report = {}
    for fn in (build_one_way_valve, build_overflow_valve, build_top_up_valve):
        for f in range(4):
            m = fn(f, profile)
            report[m.name] = _check_model(m, is_valve=True, facing=f, profile=profile)
    for fn in (build_crash_site_chest_1, build_crash_site_chest_2):
        m = fn(profile)
        report[m.name] = _check_model(m, is_valve=False, profile=profile)
    return report


def export_all(out_dir, profile="zenith"):
    from pathlib import Path
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    built = []
    for fn in (build_one_way_valve, build_overflow_valve, build_top_up_valve):
        for f in range(4):
            m = fn(f, profile)
            m.save(out / f"{m.name}.glb")
            built.append(m.name)
    for fn in (build_crash_site_chest_1, build_crash_site_chest_2):
        m = fn(profile)
        m.save(out / f"{m.name}.glb")
        built.append(m.name)
    return built
