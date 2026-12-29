"""Nauvis outcrops and cliff pieces in tiles, +Y up and +Z south.

build() emits outward glTF triangles and per-corner sRGB multipliers. Geometry
and mineral colours are independent of the direction of the sun. No Blender,
texture generator, sprite data or external dependencies are needed here.
"""
from math import atan2, cos, pi, sin, tau
from random import Random


CLIFF_NAMES = tuple(
    "cliff-" + piece + (f"-{i}" if i else "")
    for piece, count in (("sides", 4), ("outer", 3), ("inner", 3), ("entrance", 2), ("exit", 2))
    for i in range(count)
)
# (Distance towards the low ground, height). Zenith's cliff_seat maps y=2
# to the top of a terrace. Keep the shelf just proud of that surface and
# turn down into the soil before the two-tile radius of an outside bend.
EDGE_PROFILE = (
    (-1.96, -.07), (-1.88, 1.12), (-1.73, 2.01), (-1.28, 2.035), (-.68, 2.08),
    (-.26, 2.19), (.02, 2.13), (.20, 2.24), (.34, 1.84), (.44, 1.24),
    (.62, .72), (.72, .34), (1.06, .10), (1.72, 0.),
    (.58, -.12),  # buried pivot for the underside and end caps
)
# Iron-rich sandstone, exposed bedding, weathered ochre and deep clefts.
IRON = (.91, .80, .70)
PATINA = (.98, .91, .81)
SAND = (1., .94, .71)
OXIDE = (.82, .64, .50)
STONE = (.86, .80, .74)


def _tint(color, factor):
    return tuple(min(1., c * factor) for c in color)


def _dot(a, b):
    return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]


def _cross(a, b):
    x, y, z = a
    u, v, w = b
    return y*w - z*v, z*u - x*w, x*v - y*u


def _clip(faces, normal, d):
    """Cut a convex stone with one fracture plane. Reuse both ends of each
    new edge so the rotated bevels and chipped corners always remain closed.
    """
    kept, cuts = [], {}
    for poly in faces:
        new = []
        a = poly[-1]
        da = _dot(a, normal) - d
        for b in poly:
            db = _dot(b, normal) - d
            if (da > 0) != (db > 0):
                key = (a, b) if a < b else (b, a)
                if key not in cuts:
                    t = da / (da - db)
                    cuts[key] = tuple(x + t * (y - x) for x, y in zip(a, b))
                new.append(cuts[key])
            if db <= 0:
                new.append(b)
            a, da = b, db
        if len(new) >= 3:
            kept.append(new)
    if cuts:
        cap = list(cuts.values())
        middle = tuple(sum(c) / len(cap) for c in zip(*cap))
        axis = min(range(3), key=lambda k: abs(normal[k]))
        u = _cross(normal, tuple(i == axis for i in range(3)))
        v = _cross(normal, u)
        du, dv = _dot(middle, u), _dot(middle, v)
        cap.sort(key=lambda p: atan2(_dot(p, v) - dv, _dot(p, u) - du))
        kept.append(cap)
    return kept


def _cleave(rng, detail):
    """Start from a single bed. Break its corners, then spall the upper
    rim and fracture the lower edge. Shallow flakes need very few cuts.
    """
    r = rng.uniform
    top = [(-1., 1., -1.), (-1., 1., 1.), (1., 1., 1.), (1., 1., -1.)]
    bottom = [(x, -1., z) for x, _, z in top]
    faces = [top, bottom[::-1]]
    for i in range(4):
        faces.append([top[i], top[i-1], bottom[i-1], bottom[i]])
    # Keep a long planar facet next to short lips instead of rounding every edge.
    theta = r(-.32, .32)
    for i in range(4 if detail else 3):
        a = theta + pi / 4 + i * pi / 2 + r(-.24, .24)
        faces = _clip(faces, (cos(a), r(-.15, .25), sin(a)), r(.83, 1.23))
    for i in range((1, 3, 5)[detail]):
        a = theta + i * 2.39 + r(-.45, .45)
        y = r(.54, 1.28)
        faces = _clip(faces, (cos(a), y, sin(a)), y + r(.23 if i == 0 else .53, .88))
    if detail:
        for i in range(detail):
            a = theta + i * 2.7 + r(-.55, .55)
            faces = _clip(faces, (cos(a), -1., sin(a)), r(1.29, 1.76))
    return faces


def _bedding(faces, dip):
    """A weathered recess along a bedding plane. The upper bed overhangs
    the lower one slightly, and both close behind the lip of the recess.
    """
    normal = (dip, 1., -.14)
    lower = _clip(faces, normal, -.019)
    upper = _clip(faces, tuple(-c for c in normal), .045)
    def recess(p):
        x, y, z = p
        factor = min(1., abs(_dot(p, normal) + .045) * 5.)
        scale = .81 + .205 * factor
        return x*scale, y + (1.-scale)*(x*normal[0] + z*normal[2]), z*scale
    return lower, [[recess(v) for v in poly] for poly in upper]


def _stone(out, rng, center, size, color, *, yaw=0., dip=0., lean=0., detail=1, cuts=(), split=False):
    """An inclined bed between center ± size/2. Dip and lean are measured
    in tiles per tile of local width and local height respectively.
    """
    x, y, z = center
    w, h, depth = size
    c, s = cos(yaw), sin(yaw)
    roll = rng.uniform(-.22, .22)
    # Angled split faces lean together. Keep the buried bottom below the soil.
    def place(p):
        a, b, f = p
        u = (a*w + b*lean*h) * .5
        v = f*depth * (.5 - .038*b)
        tilt = (dip*a*w + roll*f*depth) * .5
        yy = y + b*h*.5 + (1 + b) * .5 * min(.32*h, max(-.32*h, tilt))
        return x + c*u - s*v, yy, z + s*u + c*v

    faces = _cleave(rng, detail)
    beds = _bedding(faces, dip*.65) if split else [faces]
    faces = []
    for bed in beds:
        shape = [[place(v) for v in poly] for poly in bed]
        for normal, d in cuts:
            shape = _clip(shape, normal, d)
        faces.extend(shape)
    color = _tint(color, rng.uniform(.92, 1.04))
    for face in faces:
        # A hint of darkening where plates enter the scree and extra mineral
        # bleaching towards fractured edges. Real normals supply all lighting.
        tints = []
        for v in face:
            fraction = min(1., max(0., .5 + (v[1] - y) / h))
            contact = min(1., max(0., (v[1] + .05) / .39))
            tints.append(_tint(color, (.81 + .23*fraction) * (.76 + .24*contact)))
        for i in range(2, len(face)):
            out.append(([face[0], face[i-1], face[i]], [tints[0], tints[i-1], tints[i]]))


# Each mass is laid out by hand, from the central fracture out. Records
# give plan centre X/Z, width/depth, top, yaw, dip, lean and mineral tint.
_BLOCKS = {
    "huge-rock": (
        (-.36, -.09, 1.27, 1.43, 2.16, -.30, -.25, .17, IRON),
        (.51, -.19, 1.04, 1.38, 1.75, -.22, -.33, .18, PATINA),
        (.15, .36, .71, .87, 1.28, -.43, -.31, .15, IRON),
        (-.88, .20, .62, 1.05, 1.30, -.38, .44, .21, STONE),
        (-.49, .63, .74, .55, .80, .27, -.28, .15, OXIDE),
        (.75, .51, .73, .57, .64, -.12, -.40, -.14, PATINA),
        (.12, -.70, .95, .50, .98, .32, .29, -.16, STONE),
    ),
    "big-rock": (
        (.17, -.16, 1.18, 1.20, 1.31, -.41, .24, -.19, IRON),
        (-.42, -.03, .80, 1.15, 1.08, -.48, .17, -.18, PATINA),
        (.52, .28, .71, .80, .72, -.39, .36, .04, STONE),
        (-.19, .52, .94, .54, .59, -.19, -.28, .24, IRON),
        (-.21, -.59, .73, .65, .62, .38, .34, .08, STONE),
    ),
    "big-sand-rock": (
        (.05, -.06, 1.95, 1.53, .65, .26, .12, -.19, OXIDE),
        (-.14, -.05, 1.95, 1.37, .84, .22, .12, .04, SAND),
        (.16, -.17, 1.47, 1.30, 1.04, .19, .13, .20, IRON),
        (.12, -.17, 1.44, 1.33, 1.25, .18, .14, .23, SAND),
        (-.79, .02, .62, 1.13, .69, .23, .09, .19, SAND),
        (.47, .51, 1.15, .78, .53, .27, .11, .20, SAND),
    ),
}


def _outcrop(name, rng):
    out = []
    sand = name == "big-sand-rock"
    for i, (x, z, w, depth, height, yaw, dip, lean, color) in enumerate(_BLOCKS[name]):
        base = (.0, .30, .49, .81)[i] if sand and i < 4 else -.11
        _stone(out, rng, (x, (base + height) / 2, z), (w, height - base, depth),
               color, yaw=yaw, dip=dip, lean=lean, detail=2 if i < 4 else 1, split=not sand and i < 2)
    # Broken skirts alternate larger tilted slabs with little flake clusters.
    rx, rz, high = {"big-rock": (.99, .95, 1.40), "huge-rock": (1.30, 1.05, 2.33),
                    "big-sand-rock": (1.19, .99, 1.30)}[name]
    for i in range(14):
        a = tau * (i + rng.uniform(-.27, .27)) / 14
        scale = rng.uniform(.30, .49) if i % 3 == 0 else rng.uniform(.11, .25)
        dist = .78 if i % 3 == 0 else .91
        size = (scale*1.24, scale*rng.uniform(.49, .92), scale)
        color = rng.choice((SAND, SAND, OXIDE) if sand else (IRON, PATINA, STONE))
        _stone(out, rng, (rx*dist*cos(a), size[1]*.34, rz*dist*sin(a)), size,
               color, yaw=a + rng.uniform(-.6, .6), dip=-.32, detail=0)
    # Keep every tilted shard within the intended envelope.
    sx, sy, sz = (max(abs(p[k]) for face, _ in out for p in face) for k in range(3))
    return [([(x*rx/sx, y*high/sy, z*rz/sz) for x, y, z in points], colors) for points, colors in out]

def _frame(kind, t):
    """Position in XZ, heading about +Y measured clockwise from east,
    and height at the cut. The right-hand normal always points downhill.
    """
    if kind in ("inner", "outer"):
        sign = 1 if kind == "inner" else -1
        a = t * pi / 2
        return -2 + 2*sin(a), sign*2*(1-cos(a)), sign*a, 1.
    if kind == "sides":
        return -2 + 4*t, 0., 0., 1.
    rise = min(1., (t if kind == "entrance" else 1-t) / .72)
    return (3*t - (1 if kind == "entrance" else 2), 0., 0., rise*rise*(3-2*rise))


def _spine(out, rng, kind, phase):
    """Sweep a continuous shelf behind the fractured face, tapering at open ends."""
    rings = []
    start = kind != "entrance"
    end = kind != "exit"
    ts = [0.] + ([.019] if start else [])
    ts += [(i + rng.uniform(-.18, .18)) / 10 for i in range(1, 10)]
    ts += ([.981] if end else []) + [1.]
    for t in ts:
        seam = (start and t < .02) or (end and t > .98)
        x, z, a, scale = _frame(kind, round(t) if seam else t)
        collar = .037 * (1 if t < .5 else -1) if seam and 0 < t < 1 else 0.
        ridge = .78 + .17*(2*t-1)**4 + .048*sin(t*9 + phase) + rng.uniform(-.035, .035)
        ring = []
        for k, (r, h) in enumerate(EDGE_PROFILE):
            if k == len(EDGE_PROFILE) - 1:
                r *= .24 + .76*scale
            elif not seam:
                jitter = rng.uniform(-1., 1.)
                # Only the outside bend wraps the back edge around a tight
                # radius. Elsewhere break the outline with a wider scree foot.
                if k < 3 and kind != "outer":
                    r -= (.21, .105, .025)[k]
                    spread = (.07, .10, .13)[k]
                else:
                    spread = (.01, .045, .10, .14, .12, .06)[k] if k < 6 else .051
                r = (r + jitter * spread) * (.24 + .76*scale)
                if 2 <= k <= 6:
                    # Let the rim weather independently of the deep faults in
                    # the front. Leave enough height over the ramp at both tips.
                    h = (h + jitter * (.009 + .012*(k-2))) * scale
                elif k != 0:
                    h = h * (.04 + .96*scale) * ridge - .047
            # A fixed collar length would fold the tight inside of a bend.
            radius = 1 + r/2 if kind == "outer" else 1 - r/2 if kind == "inner" else 1.
            shift = collar * radius
            color = IRON if k <= 2 else PATINA if 4 <= k <= 7 else STONE
            tint = _tint(color, (.70 + .27*min(1., max(0., h/2))) * (.91 if k < 4 else .96))
            p = (x - sin(a)*r + cos(a)*shift, h, z + cos(a)*r + sin(a)*shift)
            ring.append((p, tint))
        rings.append(ring)

    def emit(a, b, c):
        out.append(([a[0], b[0], c[0]], [a[1], b[1], c[1]]))

    n = len(EDGE_PROFILE)
    for west, east in zip(rings, rings[1:]):
        for k in range(n):
            j = (k+1) % n
            emit(west[k], west[j], east[j])
            emit(west[k], east[j], east[k])
    # Seating lifts the buried back to just under the high ground. Joining it
    # straight to the toe would pull the underside up through the front skirt.
    for k in range(n-2):
        emit(rings[0][k], rings[0][-1], rings[0][k+1])
        emit(rings[-1][k], rings[-1][k+1], rings[-1][-1])


def _cliff(kind, rng):
    out = []
    r = rng.uniform
    phase = r(0., tau)
    _spine(out, rng, kind, phase)
    cuts = []
    if kind != "entrance":
        cuts.append(((-1, 0, 0), 1.974))
    if kind != "exit":
        axis, sign = {"inner": (2, 1), "outer": (2, -1)}.get(kind, (0, 1))
        cuts.append((tuple(sign if i == axis else 0 for i in range(3)), 1.974))

    def bed(t, offset, bounds, size, color, detail=1, dip=0., split=False):
        x, z, a, scale = _frame(kind, t)
        if scale < .075:
            return
        reach = .34 + .66*scale
        lo, hi = bounds
        top = hi*scale
        low = lo if lo < 0 else lo*scale
        center = (x - sin(a)*offset*reach, (low + top)/2, z + cos(a)*offset*reach)
        width, depth = size
        _stone(out, rng, center, (width, top-low, depth*reach), color, yaw=a + r(-.19, .19),
               dip=dip, lean=r(-.17, .17), detail=detail, cuts=cuts, split=split)

    # A sloping bedding plane runs across several neighbouring outcrops.
    # Erosion offsets the cap from the toe and breaks the ridge at a fault.
    length = 4 if kind == "sides" else (pi if kind in ("outer", "inner") else 3.)
    tilt = r(-.32, .32)
    n = 4 if kind == "sides" else 3
    widths = [r(.56, 1.55) for _ in range(n)]
    fault = rng.randrange(1, n-1)
    for i, w in enumerate(widths):
        t = (sum(widths[:i]) + w/2) / sum(widths)
        width = length * w / sum(widths)
        top = 2.31 + .18*sin(phase + 6*t) + r(-.09, .09)
        if i == fault:
            top -= .52
        lip = r(.29, .60)
        ledge = r(.70, 1.16)
        bed(t, .02, (.21, top-lip*.38), (width*1.18, 1.14), IRON, 2, tilt, split=i == fault or i == 0)
        bed(t, r(-.18, .04), (top-lip-.21, top), (width*1.23, 1.03), PATINA, 1 + i%2, tilt)
        bed(t, .53, (-.10, ledge), (width*1.32, .92), rng.choice((IRON, STONE)), 1, tilt)
        if i != fault and i > 0:
            bed(t, .36, (ledge-.32, ledge+.14), (width*1.28, 1.03), IRON, 1, tilt)
        # Shallow overlapping plates weather out of the high shelf.
        bed(t, -.84, (1.78, r(2.07, 2.19)), (width*1.16, .98), STONE, 1, -.23*tilt)
    # Fans of talus scattered against the foot. Every stone extends through
    # the ground, even the tiny ones beyond the lip of the apron.
    for i in range(13):
        t = .05 + .90*(i + r(.03, .97))/13
        w = r(.38, .76) if i % 3 == 0 else r(.14, .36)
        offset = r(.88, 1.14) if w > .36 else r(1.02, 1.62)
        if i % 4 == 1:
            # The rear is exposed on maps without Terrain Elevation. Use the
            # uphill stones as buttresses here instead of burying them inside.
            offset = -r(1.75, 2.02)
            bed(t, offset, (-.09, r(.89, 1.96)), (.70 + w, .68 + .46*w),
                rng.choice((IRON, STONE)), 1, r(-.34, .34))
            continue
        bed(t, offset, (-.057, w*r(.38, .75)), (w*1.22, w*.92), rng.choice((PATINA, IRON, STONE)), 0, r(-.47, .47))
    return out


# The five non-mineable rocks use the rigid decorative path. One to three
# broad chipped pieces at actual placement size, no per-grain geometry.
SCATTER = {
    "medium-rock": (1.08, .57, 3), "small-rock": (.62, .31, 2),
    "tiny-rock": (.31, .14, 1), "medium-sand-rock": (1.48, .45, 3),
    "small-sand-rock": (.73, .26, 2),
}


def _fragment(out, rng, center, size, color, yaw, sides, dune):
    """A buried stone with a weathered shoulder and a split, tilted crown."""
    cx, cz = center
    w, h, d = size
    r = rng.uniform
    # Break up the silhouette without adding geometry below ground.
    rings = [[], [], [], []]
    dip = r(.05, .18) if dune else r(.23, .42)
    tilt = r(-.23, .23)
    chip = rng.randrange(sides)
    for i in range(sides):
        a = tau*(i + r(-.10, .10))/sides
        x, z = cos(a), sin(a)
        span = r(.87, 1.09)
        top = h*(.91 - dip*x + tilt*z)
        rings[0].append((x*span, -.025, z*span))
        rings[1].append((x*span*1.03-.04, top*r(.23, .42), z*span))
        ledge = span*(.80 if dune else .94) * (.76 if i == chip else 1.)
        rings[2].append((x*ledge-.08, top*r(.63, .81), z*ledge-.02))
        cap = ledge*(r(.50, .69) if dune else r(.71, .89))
        rings[3].append((x*cap-.16, top*(.84 if i == chip else 1.), z*cap-.04))

    def corner(p):
        x, y, z = p
        u, v = x*w*.5, z*d*.5
        xyz = (cx + u*cos(yaw) - v*sin(yaw), y, cz + u*sin(yaw) + v*cos(yaw))
        return xyz, _tint(color, .67 + .40*min(y/h, 1.))

    base, waist, shoulder, top = [[corner(p) for p in ring] for ring in rings]
    profile = [base, waist, shoulder, top] if sides >= 7 else [base, shoulder, top]
    if h < .11:
        profile = [base, top]
    for lower, upper in zip(profile, profile[1:]):
        for i in range(sides):
            out.append(tuple(zip(lower[i-1], upper[i-1], lower[i])))
            out.append(tuple(zip(lower[i], upper[i-1], upper[i])))
    for i in range(2, sides):
        out.append(tuple(zip(base[0], base[i-1], base[i])))
        out.append(tuple(zip(top[0], top[i], top[i-1])))


def _scatter(name, rng):
    """Low, buried fragments. Spend the extra bevels only on the leading stone."""
    width, h, count = SCATTER[name]
    dune = "sand" in name
    # Narrow upright layers flake away along a shared fracture direction.
    # Wind-worn desert stones are lower, broader and closer to the sand.
    if dune:
        beds = ((-.10, .02, .79, .73, .84), (.32, -.06, .43, .54, .52), (.19, .26, .27, .27, .24))
        colors = ((.94, .83, .67), (.83, .69, .51), (.95, .88, .70))
    else:
        beds = ((-.13, -.09, .70, .66, .92), (.23, .15, .55, .46, .62), (-.26, .27, .25, .22, .25))
        colors = ((.77, .69, .60), (.85, .75, .61), (.63, .58, .54))
    if count == 1:
        beds = ((0., 0., 1., .74, 1.),)
    yaw = rng.uniform(-.62, .62)
    out = []
    for i, (x, z, w, d, rise) in enumerate(beds[:count]):
        height = h*rise
        center = (x*width, z*width)
        size = (w*width, height, d*width*(.82 if dune else 1.))
        sides = (7 if count > 1 else 5, 5, 4)[i]
        _fragment(out, rng, center, size, colors[i], yaw + rng.uniform(-.20, .20), sides, dune)
    return out


def build(name):
    """Return a deterministic list of (positions, tints), three XYZ/RGB triples each."""
    rng = Random("Nauvis geology/" + name)
    if name in CLIFF_NAMES:
        return _cliff(name.split("-")[1], rng)
    if name in SCATTER:
        return _scatter(name, rng)
    return _outcrop(name, rng)
