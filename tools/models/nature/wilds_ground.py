"""Generate the original Nauvis Ground materials from periodic scalar fields.

Run with NumPy, SciPy and Pillow. Run wilds_cover.py and wilds_plants.py alongside this script
to populate decoratives. No game files, source images or external assets.
"""
from argparse import ArgumentParser
from pathlib import Path
from zlib import crc32

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter
from scipy.spatial import cKDTree

import pack_file

OUT = pack_file.PLACEHOLDERS
N = 512
Y, X = np.mgrid[:N, :N].astype("f")
# Dry base, coarse fraction, crack coverage and local tonal range. Each layer
# spans eight tiles, so a blade at the ground plane is only a few texels long.
EARTH = {
    "grass-1": ((100, 62, 20), .03, .00, 10),
    "grass-2": ((104, 65, 32), .12, .05, 16),
    "grass-3": ((103, 60, 35), .08, .04, 11),
    "grass-4": ((85, 56, 28), .42, .09, 14),
    "dirt-1": ((176, 126, 68), .14, .33, 15),
    "dirt-2": ((166, 117, 64), .28, .25, 14),
    "dirt-3": ((152, 104, 50), .49, .27, 20),
    "dirt-4": ((129, 89, 48), .84, .17, 23),
    "dirt-5": ((116, 77, 42), .39, .25, 15),
    "dirt-6": ((112, 76, 42), 1.24, .11, 18),
    "dirt-7": ((110, 72, 37), .19, .38, 13),
    "dry-dirt": ((122, 82, 43), .08, 1., 14),
    "sand-1": ((181, 134, 73), .016, 0., 8),
    "sand-2": ((167, 119, 62), .027, 0., 8),
    "sand-3": ((172, 125, 67), .19, 0., 15),
    "red-desert-0": ((133, 82, 41), .37, .13, 17),
    "red-desert-1": ((149, 100, 48), .53, .19, 14),
    "red-desert-2": ((153, 107, 52), .46, .10, 14),
    "red-desert-3": ((161, 115, 56), .24, .06, 13),
    "landfill": ((71, 51, 33), .77, .19, 10),
    "nuclear-ground": ((52, 42, 34), .09, .02, 3.5),
}
# Ground-level leaf base, seed heads, coverage, patch frequency, blade reach.
TURF = {
    "grass-1": ((50, 56, 9), (114, 89, 24), .85, 23, 6.5),
    "grass-2": ((42, 50, 7), (130, 100, 26), .61, 14, 10.5),
    "grass-3": ((48, 49, 21), (117, 92, 38), .65, 25, 5.5),
    "grass-4": ((58, 50, 16), (124, 97, 28), .17, 30, 4.8),
    "red-desert-0": ((47, 55, 8), (118, 110, 20), .24, 32, 6.),
}
COVER = {
    "green-hairy-grass": ([1.20, .90], "meadow", .42),
    "brown-hairy-grass": ([1.76, 1.32], "meadow", .46),
    "green-small-grass": ([1.56, 1.17], "meadow", .28),
    "green-bush-mini": ([1., .75], "bush", 0.),
    "green-asterisk": ([1.76, 1.32], "tuft", 0.),
    "brown-asterisk": ([1.60, 1.20], "tuft", 0.),
    "green-carpet-grass": ([4., 3.6], "meadow", .36),
    "brown-carpet-grass": ([4., 3.6], "meadow", .33),
}


CONCRETE = {prefix + name: (bool(prefix), direction)
            for prefix in ("", "refined-")
            for name, direction in (("concrete", ""), ("hazard-concrete-left", "left"),
                                    ("hazard-concrete-right", "right"))}


def manifest():
    import model_colour
    import wilds_plants
    from wilds_concrete import SLAB_FACE, normal_depth

    specs = {}
    for name in EARTH:
        sand = name.startswith("sand")
        specs[name] = dict(size=[8, 8], roughness=.92 if sand else .87, specular=.05,
                           normal_strength=.87 if sand else 1., height_strength=.6,
                           prefer_pbr=True, paving_edge=True, relief_depth=relief(name))
    specs["stone-path"] = dict(size=[8, 8], roughness=.84, specular=.08,
                               normal_strength=1.15, height_strength=.6,
                               prefer_pbr=True, relief_depth=.043)
    # Match the shader's default 0.75 normal scale, including under hazard paint.
    for name, (refined, _) in CONCRETE.items():
        specs[name] = dict(size=[8, 8], roughness=.76 if refined else .85,
                           specular=.12 if refined else .10, normal_strength=1.,
                           height_strength=.6, prefer_pbr=True,
                           relief_depth=round(.75 * normal_depth(refined), 4), relief_anchor=SLAB_FACE)
    for name in ("stone-path", *CONCRETE):
        specs["frozen-"+name] = dict(specs[name], roughness=.82, specular=.12)
    plants = {}
    for name, (size, style, height) in COVER.items():
        plants[name] = dict(size=size, grass=True, ground="factorio", grass_style=style)
        if height:
            plants[name]["grass_height"] = height
    for name in wilds_plants.PLANTS:
        props = plants.setdefault(name, {})
        if name in ("green-pita", "red-pita", "garballo", "garballo-mini-dry"):
            props["layer"] = "object"
            if name != "garballo-mini-dry":
                props["cast_shadow"] = True
        else:
            props["grass"] = True
            props["model_triangles"] = int(wilds_plants.build(name).tris)
            model = OUT / "decoratives" / (name + ".glb")
            if model.exists():
                props["model_colour"] = model_colour.mean(model)
    return dict(name="Nauvis Ground",
                author="Zenith contributors", licence="GPL-3.0",
                credit="Original procedural materials and vegetation by Zenith contributors",
                description="Nauvis soils, landfill, scorched earth, stone and concrete paving, frozen floors, meadow grasses and 3D plants.",
                icon="stone", shading="pbr", tiles=specs, decoratives=plants)


def sat(v):
    return np.clip(v, 0., 1.)


def mix(a, b, t):
    return a + (b - a) * t[..., None]


def field(rng, cells):
    """Isotropic periodic noise, without the diagonal lattice of upscaled grids."""
    v = gaussian_filter(rng.standard_normal(X.shape, dtype="f"), .34*N/cells, mode="wrap")
    return (v - v.mean()) / max(v.std(), .001)


def cracks(rng, patch, baked):
    # Rogue tributaries break up the cells in the drying clay. Fade out whole
    # sections where the mineral surface is covered with loose dust.
    count = 1430 if baked else 380
    points = rng.uniform(0, N, (count, 2))
    xy = [(a + 5*field(rng, 11) + 1.6*field(rng, 30) + .52*field(rng, 126)) % N
          for a in (X, Y)]
    dist, ids = cKDTree(points, boxsize=N).query(np.stack(xy, -1), k=2)
    d = (dist[..., 1] - dist[..., 0]).astype("f")
    exposed = sat(.44 + .40*patch + .31*field(rng, 17) + .11*field(rng, 84))
    rim = np.exp(-((d-3.)/2.8)**2)
    exposure = .49+.51*exposed if baked else exposed
    # Different heights on either side of each break with a small lifted lip.
    level = rng.uniform(-.30, .30, count)[ids[..., 0]]
    return exposure * (np.exp(-d/1.4) - .23*rim - level*sat(d*.42))


def aggregate(rng, patch, abundance):
    """Angular gravel with individual mineral tints and chipped rims."""
    # Rasterise each stone only within its bounding box, keeping the upper
    # surface in overlaps. Per-clast randomness stays stable across the wrap.
    relief = np.zeros_like(X)
    tint = np.zeros_like(X)
    for count, radius in ((6300, 1.75), (1950, 3.5), (300, 6.5)):
        n = int(count*abundance)
        ix, iy = rng.integers(0, N, (2, n))
        r = rng.uniform(.39, 1., n)*radius
        angle = rng.uniform(0, np.pi, n)
        stretch = rng.uniform(.46, .95, n)
        col = rng.uniform(-.22, .36, n)
        sz = int(np.ceil(radius+1))
        v, u = np.mgrid[-sz:sz+1, -sz:sz+1].reshape(2, -1, 1)
        i, j = (ix+u) % N, (iy+v) % N
        a = (u*np.cos(angle) + v*np.sin(angle))/r
        b = (v*np.cos(angle) - u*np.sin(angle))/(stretch*r)
        edges = np.maximum.reduce((abs(a), abs(b), abs(.79*a+.65*b), abs(.67*b-.78*a)))
        face = sat((1.16-edges)*2.5) * (1. - .19*a - .14*abs(b-.6*a))
        face *= sat(.86+.33*patch[iy, ix])*np.minimum(.32, .12+.03*r)
        # Compare in the z-buffer's precision to keep each winning stone's tint.
        face = face.astype(relief.dtype)
        np.maximum.at(relief, (j, i), face)
        keep = (relief[j, i] == face) & (face > 0)
        tint[j[keep], i[keep]] = (col*sat(face*8))[keep]
    return relief, tint


def stems(rng, patch, reach, sprouts=12600):
    """Sub-tile ribbons in little splayed groups, separate from wind cards."""
    x, y = rng.integers(0, N, (2, sprouts))
    heading = -1.15 + field(rng, 16)[y, x]*.91
    x, y, heading = (np.repeat(v, 4) for v in (x, y, heading))
    heading += rng.normal(0, .76, len(x))
    curl = rng.uniform(-1., 1., len(x))
    length = rng.uniform(1.6, reach, len(x))
    t = np.linspace(.0, 1., 10)[:, None]
    lean = t*(1.-t)*curl
    u = x + length*(t*np.cos(heading) + lean*np.sin(heading))
    v = y + length*(t*np.sin(heading) - lean*np.cos(heading))
    weight = (.52+.48*np.sin(t*2.8)) * patch[y, x] * rng.uniform(.45, 1.4, len(x))
    shape = np.zeros_like(X)
    for dx in (0, 1):
        for dy in (0, 1):
            i, j = np.floor(u).astype(int)+dx, np.floor(v).astype(int)+dy
            np.maximum.at(shape, (j % N, i % N), weight*(1-abs(u-i))*(1-abs(v-j)))
    return shape


def outcrops(rng, abundance, exposed, grain):
    """A mix of broken ledges and chips weathered off the same parent stone."""
    groups = round(13 + 82*abundance)
    count = rng.integers(2, 8, groups)
    family = np.repeat(np.arange(groups), count)
    main = np.zeros(len(family), dtype=bool)
    main[count.cumsum()-count] = True
    radius = rng.uniform(5., 12., groups)[family]
    angle = rng.uniform(0., 2*np.pi, groups)[family]
    # Chips collect along a line of weakness, a little beyond the exposed face.
    offset = np.where(main, 0., rng.normal(1.42, .65, len(family)) * radius)
    bearing = angle + rng.normal(0., .83, len(family))
    ox, oy = rng.uniform(0., N, (2, groups))[:, family]
    cx, cy = ox+offset*np.cos(bearing), oy+offset*np.sin(bearing)
    angle += rng.normal(0., .48, len(family))
    radius *= np.where(main, 1., rng.uniform(.21, .58, len(family)))
    stretch = rng.uniform(.44, .89, len(family))
    # Include the contact groove beyond the longest rotated corners.
    v, u = np.mgrid[-21:22, -21:22].reshape(2, -1, 1)
    px, py = np.floor(cx).astype(int), np.floor(cy).astype(int)
    i, j = (px+u) % N, (py+v) % N
    u, v = u-(cx % 1), v-(cy % 1)
    a = (u*np.cos(angle) + v*np.sin(angle))/radius
    b = (v*np.cos(angle) - u*np.sin(angle))/(stretch*radius)
    # Unequal cuts on each side. The top fractures into a sloped table and two facets.
    plane = np.maximum(abs(a), abs(b))
    for sign in (-1., 1.):
        d = .73*a + sign*.72*b
        plane = np.maximum(plane, abs(d+rng.uniform(-.18, .18, len(family))))
    edge = (plane-1.) * radius + .29*grain[j, i]
    table = 1. - .15*a - .24*abs(.53*b-.46*a) - .27*np.maximum(0., b+.33*a)
    rim = sat(-edge / (1.35+.28*radius))
    peak = np.minimum(.43, .145+.032*radius) * rng.uniform(.77, 1.12, len(family))
    bare = exposed[py % N, px % N]
    face = (np.minimum(table, rim)*peak*bare).astype("f")
    stone = np.zeros_like(X)
    dark = np.zeros_like(X)
    pigment = np.zeros_like(X)
    np.maximum.at(stone, (j, i), face)
    np.maximum.at(dark, (j, i), bare * np.exp(-((edge-.18)/1.25)**2))
    keep = (stone[j, i] == face) & (face > 0.)
    tint = rng.uniform(-.21, .29, groups)[family] + rng.normal(0., .055, len(family))
    pigment[j[keep], i[keep]] = tint[np.nonzero(keep)[1]]
    return stone, dark, pigment


def _dunes(name, rng, broad, clods, fine):
    # Barchans, then ripples and exposed gravel as the finer sand blows away.
    # Blend two slightly different periodic wave vectors so ridges can fork.
    u, v, scale = {"sand-1": (5, 4, .34), "sand-2": (3, 7, .42), "sand-3": (11, 13, .72)}[name]
    angle = (u*X + v*Y)*(2*np.pi/N) + 1.35*field(rng, 6) + .24*field(rng, 26)
    crest = np.cos(angle + .53*np.sin(angle-.96))
    ripple = (3*u*X + (3*v-2)*Y)*(2*np.pi/N) + 2.31*field(rng, 8) + .48*clods
    cross = ripple + (5*X+3*Y)*(2*np.pi/N) + broad
    waves = np.sin(ripple) * sat(.56+broad) + np.sin(cross) * sat(.40-broad)
    sheltered = sat(.54-.33*broad+.26*clods)
    grit, tint = aggregate(rng, clods, EARTH[name][1])
    drift = (.78*crest+.45*broad)*(1.-.76*scale)+scale*waves*sheltered
    value = drift + (.23+.49*scale)*clods + .18*fine + 3.8*grit + tint
    height = .48+.23*drift+.049*clods+.026*fine+grit
    rough = .91-.035*crest+.048*sheltered-.42*grit
    return value, height, rough


def _ballast(rng, patch, clods, chips):
    """Soil over a partly buried diagonal reinforcement lattice."""
    u = (X + Y + .65*clods) / 16.
    v = (X - Y + .42*clods) / 64.
    seam = np.minimum(abs(u-np.rint(u))*16., abs(v-np.rint(v))*64.)
    joints = np.exp(-1.4*seam**2)
    buried = sat(.43+.41*patch+.22*clods+chips)
    strip = rng.uniform(-.6,.6,(8,32))[np.floor(v).astype(int)%8, np.floor(u).astype(int)%32]
    return (1.-buried)*(strip - 1.45*joints + .3*np.exp(-.9*(seam-2.)**2))


def _turf(name, rng, soil, clods, fine):
    root, tip, density, freq, length = TURF[name]
    mats = field(rng, freq)
    bits = field(rng, 116)
    cover = sat(density + .25*mats + .17*clods + .19*bits)
    if name in ("red-desert-0", "grass-4"):
        cover = sat((cover-.33)*1.6)
    blades = stems(rng, cover, length)
    # Broad, rounded leaves in the damper grasses. A curled underside and
    # raised midrib catch light without baking in a preferred sun direction.
    broad = {"grass-1": .53, "grass-3": .88, "grass-4": .38}.get(name, .19)
    buds = sat(2.4*(field(rng, 92)+.35*fine-.92))*cover*broad
    rib = sat(1.-abs(fine)*2.5)*buds
    straw = sat(.17+.09*clods+.09*fine+.08*bits+1.23*blades-.26*buds)
    leaf = mix(np.array(root), np.array(tip), straw)
    leaf += (buds-.25*blades)[..., None]*[-10., 8., 4.]
    leaf *= (1.+.11*fine+.063*bits+.039*mats+.21*rib)[..., None]
    mat = gaussian_filter(cover, 1.7, mode="wrap")
    colour = mix(soil, leaf, sat(cover*1.25+.45*blades+.4*buds))
    # Raise blades and waxy leaf tops above the bed of matted older stems.
    blades = np.maximum(.23*blades, .17*buds+.06*rib)
    if name in ("grass-3", "grass-4", "red-desert-0"):
        # Dry stems at the edges of gaps, bleached along their upper ridges.
        straw = stems(rng, sat(1.-abs(mat-.28)*2.65), 11., 1600)
        colour = mix(colour, np.array([147., 108., 51.]), sat(straw*.95))
        blades = np.maximum(blades, .14*straw)
    turf = .062*cover+blades+.026*bits*cover+.088*(mat-.5)
    return colour, turf, .045*mat-.42*blades-.086*buds


def _wash(name, rng, patch, clods, grains):
    """Eroded banks, embedded ironstone laminae and shallow sediment runnels."""
    # The low-frequency contour is warped before cutting the steeper banks.
    # Fine sediment collects at the foot of a ledge or on the lee of a chip.
    band = 1.4*field(rng, 13)+.39*clods+.14*grains
    if name.startswith("red-desert"):
        winds = {"red-desert-0": (6, -10), "red-desert-1": (9, -16),
                 "red-desert-2": (4, -17), "red-desert-3": (4, -9)}
        u, v = winds[name]
        band += (u*X + v*Y)*(2*np.pi/N)
    lamina = np.sin(band)+.42*np.cos(2*band+.19*clods)
    groove = np.exp(-((lamina+.15)/.23)**2)
    shale = sat(.6+.29*patch-.18*clods)
    return (.39*lamina-1.1*groove+.52*sat((lamina-.1)*4.))*shale


def _slag(rng, patch, clods, grains):
    """Air bubbles trapped in dark, fused ground, surrounded by dry ash."""
    bubbles = field(rng, 147)+.39*grains
    glass = sat(.46+.33*patch+.28*clods+.11*bubbles)
    cavity = sat((bubbles-1.29)*1.4)*glass
    lip = np.exp(-((bubbles-1.15)/.29)**2)*glass
    return .32*clods+.19*grains+.25*lip-.96*cavity, .39+.058*clods+.051*lip-.25*cavity, .91-.32*glass+.23*cavity


def _soil(name, rng, patch, clods, grains):
    # Separate raised crumbs from whole shelves of crust and pebbles pressed
    # into the clay. Keep pockets correlated in albedo, height and roughness.
    if name == "nuclear-ground":
        return _slag(rng, patch, clods, grains)
    drift = field(rng, 14)
    grit, tint = aggregate(rng, drift, EARTH[name][1])
    stone_count = {"dirt-3": .36, "dirt-4": .89, "dirt-5": .26, "dirt-6": .67,
                   "red-desert-1": .40, "red-desert-2": .28, "landfill": .54}.get(name, .07)
    stone, rim, pigment = outcrops(rng, stone_count, sat(.65+.32*drift+.18*patch), grains)
    cover = sat(stone*7.)
    baked = name == "dry-dirt"
    cut = EARTH[name][2] * cracks(rng, patch, baked)
    erosion = clods*.48+grains*.41+drift*.18
    flakes = sat((erosion-.03)*3.)-.5
    pitted = sat(-1.1*erosion+.25*field(rng, 78)-.54)
    pockets = sat(.5-.4*patch+.28*drift) * pitted
    fractured = name in ("dirt-3", "dirt-4", "dirt-7")
    if name.startswith("red-desert") or name in ("dirt-1", "dirt-5"):
        flakes = .46*flakes+2.5*_wash(name, rng, patch, clods, grains)
    elif name in ("dirt-2", "dirt-7"):
        # A friable crust on the pale clay, flaking away in concave hollows.
        scabs = sat(2.6*(clods-.24*grains+.2*patch))
        flakes += 1.45*(scabs-gaussian_filter(scabs, 3.1, mode="wrap"))
        cut *= 1.55 if name == "dirt-7" else 1.
    fines = .6*erosion+(.84 if fractured else .31)*flakes
    h = .46+.032*patch+.097*fines-.32*cut-.14*pockets+grit
    value = .46*fines+.17*patch-.84*pockets-2.3*cut+3.6*grit+1.2*tint
    if name == "landfill":
        rack = _ballast(rng, patch, clods, grit)
        h += .18*rack
        value = .60*value + 1.42*rack
    rough = .87+.079*cut+.053*pockets-.47*grit+.023*drift
    # Tops of weathered chips are flatter and smoother than their broken edges.
    joint = rim*(1.-cover)
    h += cover*(gaussian_filter(h-grit, 2.2, mode="wrap")-h)+stone-.098*joint
    value = value*(1.-cover)+cover*(.56+.99*stone+2.85*pigment+.12*grains)-1.03*joint
    return value, h, rough-.19*cover+.071*joint


def _material(name, colour, height, rough, contrast, depth):
    # Set the soil datum at the parallax anchor. Roll off only the highest
    # peaks and deepest fissures rather than clipping to a flat plateau.
    offsets = height-height.mean()
    height = .5+.493*np.tanh(2.34*offsets)
    pocket = sat((gaussian_filter(height, 1.65, mode="wrap")-height-.012)*5.)
    colour *= (1.-.14*pocket)[..., None]
    # Separate the microstructure of crust, leaf and gravel from the broad
    # change of tone across the field. It should stay legible when mipmapped.
    level = colour.mean(axis=-1)
    mean = colour.mean(axis=(0, 1))
    accent = level-gaussian_filter(level, 1.35, mode="wrap")
    broad = gaussian_filter(level, 8., mode="wrap")-level.mean()
    if name in ("sand-1", "sand-2", "landfill", "nuclear-ground"):
        fine_gain, broad_gain = .16, .03
    elif name.startswith("red-desert"):
        fine_gain, broad_gain = .46, -.57
    else:
        fine_gain, broad_gain = .45, -.19
    level = level-level.mean()+fine_gain*accent+broad_gain*broad
    target = np.tanh(.52*level/max(.01, level.std()))
    target *= contrast/max(.01, target.std())
    colour += (target-target.mean()-colour.mean(axis=-1)+mean.mean())[..., None]*[1.10, 1., .90]
    # Expose ochre inclusions and changes of leaf age. Keep the average
    # colour stable when increasing chroma contrast within individual clumps.
    if name.startswith("grass"):
        grass = colour[..., 1]-colour[..., 0]
        colour += (grass-grass.mean())[..., None]*[-.23, .16, .07]
    elif name == "nuclear-ground":
        colour = mean+.78*(target-target.mean())[..., None]+.22*(colour-mean)
    # +X and -Z tangent axes. Two neighbours span 2/64 tiles.
    h = gaussian_filter(height, .48, mode="wrap")
    nx = (np.roll(h, 1, 1)-np.roll(h, -1, 1))*(32.*depth)
    ny = (np.roll(h, -1, 0)-np.roll(h, 1, 0))*(32.*depth)
    normal = np.stack((nx, ny, np.ones_like(h)), axis=-1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    return {"": colour, "-height": height*255, "-roughness": sat(rough)*255,
            "-normal": (1.+normal)*127.5}


def relief(name):
    if name.startswith("sand"):
        return .079 if name == "sand-3" else .063
    if name in TURF:
        return .089
    return {"landfill": .081, "nuclear-ground": .044, "dry-dirt": .103,
            "dirt-4": .111, "dirt-6": .109}.get(name, .098)


def make_tile(name):
    rng = np.random.default_rng(crc32(("wilds-ground/"+name).encode()))
    base, _, _, contrast = EARTH[name]
    patch, clods, fine = (field(rng, c) for c in (6, 53, 167))
    dust = rng.standard_normal(X.shape, dtype="f")
    if name.startswith("sand"):
        value, height, rough = _dunes(name, rng, patch, clods, fine)
        value += (.32 if name == "sand-3" else .12)*dust
        height += .023*dust
    else:
        value, height, rough = _soil(name, rng, patch, clods, fine)
        value += .11*fine+(.08 if name in ("landfill", "nuclear-ground") else .16)*dust
        if name == "nuclear-ground":
            value += .16*patch
        height += .013*fine+.016*dust
    colour = np.array(base) + ((value-value.mean())*contrast)[...,None]*[1.25,1.,.71]
    mineral = .55*field(rng, 29)+.45*fine+.56*clods
    tint = {"dirt-3": 1.62, "dirt-4": 2.13, "sand-1": .29, "sand-2": .29, "sand-3": .58}
    colour += tint.get(name, 1.)*mineral[..., None]*[3.5, .25, -2.8]
    if name in TURF:
        colour, turf, sheen = _turf(name, rng, colour, clods, fine)
        height += turf
        rough += sheen
    return _material(name, colour, height, rough+.015*dust, contrast, relief(name))


def build(out):
    from wilds_path import make_path
    from wilds_concrete import make_concrete
    from wilds_frost import freeze

    tiles = out / "tiles"
    tiles.mkdir(parents=True, exist_ok=True)
    pack_file.write(out, manifest())

    def write(name, maps):
        for suffix, data in maps.items():
            # Painted variants share all three surface maps with the unpainted slabs.
            if suffix and "hazard" in name:
                continue
            image = Image.fromarray(np.clip(np.rint(data), 0, 255).astype("uint8"))
            image.save(tiles / (name+suffix+".png"), compress_level=6)
        print(name, flush=True)

    for name in EARTH:
        write(name, make_tile(name))
    for name in ("stone-path", *CONCRETE):
        maps = make_path() if name == "stone-path" else make_concrete(*CONCRETE[name])
        write(name, maps)
        write("frozen-"+name, freeze(name, maps))


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT)
    build(parser.parse_args().out)
