"""Original interlocking concrete and striped safety paving for Nauvis Ground."""

import numpy as np
from scipy.ndimage import gaussian_filter, map_coordinates
from wilds_finish import aggregate, fractures


SIZE = 512
SAMPLES = 2
SLAB_FACE = .54  # Median face height, also the renderer's parallax reference.


def normal_depth(refined: bool):
    """Height span used to bake slopes before the terrain shader's normal scale."""
    return .036 if refined else .042


def _sat(t):
    return np.clip(t, 0., 1.)


def _reduce(a):
    return a.reshape(SIZE, SAMPLES, SIZE, SAMPLES).mean(axis=(1, 3))


def _round_corner(dx, dy, radius):
    """Inward distance to a chamfered outside corner."""
    corner = np.hypot(np.maximum(radius-dx, 0.), np.maximum(radius-dy, 0.))
    return np.where(corner > 0., radius-corner, np.minimum(dx, dy))


def _bond(count, rng):
    """Fit keyed, cranked and short repair blocks over a periodic square grid."""
    labels = np.full((count, count), -1, dtype=np.int32)
    shapes = (((0, 1, 2, 1), (0, 0, 0, 1)), ((0, 1, 1, 2), (0, 0, 1, 1)),
              ((0, 1, 0), (0, 0, 1)), ((0, 1), (0, 0)))
    blocks = 0
    for shape in shapes:
        dx, dy = np.array(shape)
        for cell in rng.permutation(count**2):
            j, i = divmod(cell, count)
            if labels[j, i] >= 0:
                continue
            # Rotate and mirror in grid space. A single block can cross a wrap.
            u, v = (dx, dy) if rng.random() < .5 else (dy, dx)
            x = (i + rng.choice((-1, 1))*u) % count
            y = (j + rng.choice((-1, 1))*v) % count
            if (labels[y, x] < 0).all():
                labels[y, x] = blocks
                blocks += 1
    holes = labels < 0
    labels[holes] = blocks + np.arange(holes.sum())
    return labels


def _pavers(x, y, rng):
    """Keep continuous faces over the bends, including the re-entrant corners."""
    count = 48
    pitch = SIZE / count
    labels = _bond(count, rng)
    i, j = np.floor(x/pitch).astype("i") % count, np.floor(y/pitch).astype("i") % count
    block = labels[j, i]
    a, b = x % pitch - pitch*.5, y % pitch - pitch*.5
    u = (i + np.where(a > 0, 1, -1)) % count
    v = (j + np.where(b > 0, 1, -1)) % count
    dx, dy = pitch*.5 - np.abs(a), pitch*.5 - np.abs(b)
    ex, ey = labels[j, u] != block, labels[v, i] != block
    inside = np.where(labels[v, u] == block, pitch, np.hypot(dx, dy))
    inward = np.where(ex & ey, _round_corner(dx, dy, .84),
                      np.where(ex, dx, np.where(ey, dy, inside)))

    def random():
        return rng.uniform(-1., 1., labels.max()+1).astype("f")[block]

    level = random()
    # Settle older blocks in small groups. Maintain a single tilted plane
    # across every arm of a keyed paver, including at the atlas seam.
    tilt = random()*np.sin(2.*np.pi*x/SIZE) + random()*np.sin(2.*np.pi*y/SIZE)
    lift = .305*level*(1.5 - .5*level*level) + .027*tilt
    return inward, lift, random(), random(), 0.


def _panels(x, y, rng):
    """Refined concrete uses wide, shallow-tabbed precast panels in running bond."""
    columns, rows = 10, 16
    w, h = SIZE/columns, SIZE/rows
    tab = h*.064
    # Rows are assigned by the interlocking edge first. Wrap the index separately
    # so the shape, tint and slope all meet on both sides of the eight-tile atlas.
    row = np.floor(y/h).astype(np.int32)
    centre = np.abs((x - (row % 2)*(.5*w)) % w - .5*w) < .25*w
    shift = np.where(y % h < tab, -1, np.where(y % h > h-tab, 1, 0))
    row += np.where(centre, 0, shift)
    u = (x - (row % 2)*(.5*w)).astype("f")
    col = np.floor(u/w).astype(np.int32) % columns
    a, b = u % w - .5*w, y - (row.astype("f")+.5)*h
    row %= rows

    def random():
        return rng.uniform(-1., 1., (rows, columns)).astype("f")[row, col]

    # At the two inside corners use the distance to the actual corner. Taking
    # the union of rectangles here leaves an unwanted crease across the face.
    sx, sy = np.abs(a), np.abs(b)
    dx, dy = .25*w - sx, .5*h-tab - sy
    radius = .57 + .22*random()
    inward = np.where(dx < 0., _round_corner(.5*w-sx, dy, radius),
                      np.where(dy < 0., _round_corner(dx, dy+2.*tab, radius),
                               np.minimum(np.hypot(dx, dy), dy+2.*tab)))
    # Settle whole blocks independently, with a gentle pitch and roll. Bias
    # the distribution away from the centre so there are distinct step faces.
    level = random()
    lift = level*(1.5 - .5*level*level)
    tilt = random()*(a/w) + random()*(b/h)
    elevation = .286*lift + .064*tilt
    # Occasional plugged form ties. Most of the finished surface is flush.
    r = np.hypot(sx-(.5*w-4.8), sy-(.5*h-6.8))
    tie = _sat(random()*1.2-.42)*(_sat(1.6-r) + .32*_sat(1.-2.7*np.abs(r-1.42)))
    return inward, elevation, random(), random(), tie


def make_concrete(refined: bool, hazard: str = ""):
    """Return the four seamless 8x8-tile maps in wilds_ground's channel layout."""
    if hazard not in ("", "left", "right"):
        raise ValueError("hazard must be '', 'left' or 'right'")
    rng = np.random.default_rng(9893 if refined else 3179)
    y, x = (np.indices((SIZE*SAMPLES,)*2, dtype="f") + .5) / SAMPLES

    def noise(cells):
        field = rng.standard_normal((cells, cells), dtype="f")
        n = map_coordinates(field, (y*cells/SIZE, x*cells/SIZE), order=3, mode="grid-wrap")
        return n/n.std()

    # Continuous erosion on both sides of a joint. Offset the courses from the
    # game tile grid, so tile borders never line up with a complete row of joints.
    warp = .22 if refined else .38
    u = x + 5.8 + warp*(noise(16) + .41*noise(66) + .16*noise(158))
    v = y + 7.3 + warp*(noise(14) + .41*noise(61) + .16*noise(176))
    inward, lift, tone, hue, tie = (_panels if refined else _pavers)(u, v, rng)
    stain, cloud, grit, sand = noise(13), noise(49), noise(181), noise(428)
    # Exposed chips, broken rims and calcium blooming in old concrete. Drive
    # colour, normal, POM and the specular response from the same inclusions.
    grain_map = aggregate((x+.55*cloud+.27*grit)/SIZE, (y-.48*cloud+.17*sand)/SIZE,
                          174 if refined else 205, 109 if refined else 88)
    inset = _sat(-grain_map*1.8-.38)
    quartz = _sat(grain_map*1.84-.19)
    fault = fractures(SIZE, SAMPLES, 712 if refined else 264, 61 if refined else 117, 22. if refined else 12.)
    fault *= _sat(.82+.24*grit+.32*hue)
    # Short parallel float marks are bounded by individual precast panels.
    trowel = np.sin(2.*np.pi*(213.*y+3.*x)/SIZE + .87*stain + 3.*tone)
    trowel *= _sat(.34+.34*cloud) if refined else 0.
    bloom = _sat((.75*stain+.47*cloud+.17*grit-.94)*1.8)
    chips = _sat((.54*grit + .34*noise(103) + .26*sand - .65)*1.5)
    broken = (chips+.63*inset+.52*fault)*(.57 if refined else .89)*_sat(1.3-.44*inward)
    bevel = 1.17 if refined else 1.39
    t = _sat((inward - broken + .065*sand)/bevel)
    face = 1.-(1.-t)**2
    pit = _sat((.68*grit - .75*sand - 1.54)*1.25)
    pebbles = _sat((.82*grit + .58*sand - 1.45)*1.35)
    # Dress the very edge relative to each block's own plane. Bringing every
    # chamfer down to a shared height would cut trenches around the high blocks.
    grain = .015*cloud + .010*sand + .019*pebbles - .042*pit
    grain += .032*quartz - .072*inset + .008*trowel
    wear = (.029 if refined else .036)*(1.-face) + .039*broken + .079*fault
    height = _sat(SLAB_FACE + lift - wear - .087*tie + (.63 if refined else 1.)*grain)

    # Fine aggregate in a cool binder. A little more dirt settles on the low
    # blocks, but directional lighting and shadow come from the height field.
    # The toe of a high step collects dirt on the lower panel. Worn exposed lips
    # stay pale. This is local occlusion only; the sun direction is not baked in.
    ledge = lift - gaussian_filter(lift, 1.35*SAMPLES, mode="wrap")
    edge = (53. if refined else 39.)*(1.-face) + 12.*broken
    relief = 91.*ledge - edge - 47.*fault
    # Trowelled lime in the refined mix, chipped aggregate on the rough blocks.
    variation = 6.2*stain + 6.6*cloud + 3.8*grit + 7.*sand + 10.*pebbles - 21.*pit
    if refined:
        variation = .84*variation + 3.5*noise(96) + 4.6*trowel
    variation += 29.*quartz - 32.*inset + 9.*bloom
    light = (94. if refined else 93.) + (11. if refined else 6.)*tone + 20.*lift
    light += variation - 16.*tie + relief
    warm = 3.2*hue + 1.5*stain + .78*grit - 2.*bloom
    rgb = [light + 1.6 + warm, light + .6, light - (4.6 if refined else 1.1) - .78*warm]
    rough = .93 - face*(.215 if refined else .113) + .036*stain + .038*sand + .11*pit
    rough += .023*trowel + .09*fault - .21*quartz + .12*inset - .06*lift + .044*bloom
    if hazard:
        # 12 periods across and 16 down. Mirroring around a tile boundary keeps
        # either stripe orientation in phase, even when a player paints chevrons.
        phase = 2.*np.pi*(12.*x + (16. if hazard == "left" else -16.)*y)/SIZE
        yellow = _sat(.5 + 3.3*np.cos(phase + .037*grit + .031*sand))
        scrape = _sat((.54*noise(118) + .31*stain - .51*sand - .72)*1.35)
        coat = _sat(.91 - .57*scrape - .23*pit - .39*broken - .17*tie - .5*fault - .23*inset)
        # The service stripe uses a deeper ochre on porous cast stone.
        pigments = ((36., 144.), (41., 120.), (40., 60.)) if refined else ((31., 125.), (36., 102.), (37., 54.))
        for i, (dark, ochre) in enumerate(pigments):
            paint = dark + yellow*(ochre-dark) + variation + 3.*tone + 17.*lift
            paint += (relief + 4.*grit + 4.*sand)*(.55 + .62*yellow)
            rgb[i] += (paint-rgb[i])*coat

    # Differentiate before downsampling. A two-texel difference on the final
    # map smears one side of a narrow joint into the opposite bevel.
    h = gaussian_filter(height, .30*SAMPLES, mode="wrap")
    scale = normal_depth(refined) * (SIZE*SAMPLES / 8.) * .5
    nx = _reduce(np.roll(h, 1, 1)-np.roll(h, -1, 1))*scale
    ny = _reduce(np.roll(h, -1, 0)-np.roll(h, 1, 0))*scale
    height = _reduce(height)
    normal = np.stack((nx, ny, np.ones_like(height)), axis=-1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    return {"": np.maximum(0., np.stack([_reduce(c) for c in rgb], axis=-1)), "-height": height*255.,
            "-normal": (1.+normal)*127.5, "-roughness": _reduce(_sat(rough))*255.}
