"""Build the Placeholders pack's Planet Ground tiles using only original procedural materials.

python tools/models/nature/wilds_planets.py [--out FOLDER]
All distances inside the generators are pixels on a periodic 8 x 8 tile patch.
Fluid, lava and void tiles retain the existing runtime treatment.
"""
from argparse import ArgumentParser
from pathlib import Path
from zlib import crc32

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter, map_coordinates
from scipy.spatial import cKDTree

import pack_file


OUT = pack_file.PLACEHOLDERS
N = 512
Y, X = np.mgrid[:N, :N].astype("f")
TAU = np.float32(2 * np.pi)

# Midtone, albedo contrast, roughness, peak-to-valley depth in tiles.
VULCANUS = {
    "volcanic-ash-cracks": ("302d2c", 18, .88, .085),
    "volcanic-ash-dark": ("302e30", 10, .92, .054),
    "volcanic-ash-light": ("3a3837", 11, .92, .053),
    "volcanic-ash-flats": ("363435", 7, .94, .037),
    "volcanic-ash-soil": ("37322e", 7, .91, .044),
    "volcanic-soil-light": ("342d27", 6, .91, .042),
    "volcanic-soil-dark": ("2d2722", 5, .92, .039),
    "volcanic-cracks": ("272525", 16, .81, .097),
    "volcanic-cracks-hot": ("242021", 14, .78, .101),
    "volcanic-cracks-warm": ("262324", 14, .80, .096),
    "volcanic-jagged-ground": ("3c342a", 19, .82, .100),
    "volcanic-pumice-stones": ("383636", 14, .91, .080),
    "volcanic-folds-flat": ("282626", 15, .81, .068),
    "volcanic-folds": ("201f20", 15, .80, .092),
    "volcanic-folds-warm": ("222021", 16, .78, .089),
    "volcanic-smooth-stone": ("2b2826", 9, .72, .054),
    "volcanic-smooth-stone-warm": ("292122", 13, .71, .060),
}
FULGORA = {
    "fulgoran-dust": ("5a332a", 6, .92, .042),
    "fulgoran-dunes": ("62382f", 8, .89, .076),
    "fulgoran-sand": ("643b31", 5, .91, .036),
    "fulgoran-rock": ("633b31", 15, .82, .085),
    "fulgoran-paving": ("673d30", 21, .79, .071),
    "fulgoran-walls": ("60372d", 15, .84, .080),
    "fulgoran-conduit": ("57352b", 19, .78, .074),
    "fulgoran-machinery": ("4d352d", 21, .73, .077),
}
GLEBA = {
    "artificial-jellynut-soil": ("735351", 21, .66, .068),
    "overgrowth-jellynut-soil": ("704b5b", 22, .58, .072),
    "natural-jellynut-soil": ("6d4554", 20, .56, .074),
    "artificial-yumako-soil": ("6a6021", 21, .77, .067),
    "overgrowth-yumako-soil": ("6b621a", 22, .72, .075),
    "natural-yumako-soil": ("716616", 22, .72, .072),
    "lowland-olive-blubber": ("425926", 19, .55, .060),
    "lowland-olive-blubber-2": ("5e692e", 22, .56, .058),
    "lowland-olive-blubber-3": ("406019", 21, .56, .060),
    "lowland-brown-blubber": ("49461d", 16, .57, .060),
    "lowland-pale-green": ("696b54", 20, .59, .061),
    "lowland-cream-cauliflower": ("796e68", 22, .55, .070),
    "lowland-cream-cauliflower-2": ("7d6f5b", 20, .57, .066),
    "lowland-dead-skin": ("6d605f", 23, .65, .059),
    "lowland-dead-skin-2": ("70635a", 22, .62, .059),
    "lowland-cream-red": ("785650", 19, .57, .071),
    "lowland-red-infection": ("8a5c4d", 20, .57, .070),
    "lowland-red-vein": ("84564f", 21, .50, .066),
    "lowland-red-vein-2": ("783e32", 20, .50, .068),
    "lowland-red-vein-3": ("71453e", 19, .56, .063),
    "lowland-red-vein-4": ("793b34", 21, .49, .068),
    "lowland-red-vein-dead": ("634c49", 20, .61, .061),
    "midland-cracked-lichen": ("736140", 23, .81, .067),
    "midland-cracked-lichen-dull": ("5a4e35", 18, .84, .065),
    "midland-cracked-lichen-dark": ("423a2c", 15, .84, .061),
    "midland-turquoise-bark": ("434e39", 16, .77, .067),
    "midland-turquoise-bark-2": ("53533c", 20, .77, .070),
    "midland-yellow-crust": ("a96b31", 27, .74, .071),
    "midland-yellow-crust-2": ("945333", 24, .74, .069),
    "midland-yellow-crust-3": ("976d3c", 26, .74, .067),
    "midland-yellow-crust-4": ("ad7b32", 28, .74, .071),
    "highland-dark-rock": ("4d4e48", 22, .86, .084),
    "highland-dark-rock-2": ("554f45", 23, .85, .083),
    "highland-yellow-rock": ("594f3c", 24, .82, .086),
    "pit-rock": ("322d25", 14, .88, .090),
}
AQUILO = {
    "snow-flat": ("c9cce0", 18, .84, .035),
    "snow-crests": ("bdbfd7", 26, .81, .058),
    "snow-lumpy": ("c0c4d7", 21, .82, .058),
    "snow-patchy": ("8d9dae", 27, .75, .063),
    "dust-flat": ("484648", 9, .91, .041),
    "dust-crests": ("4a4848", 14, .88, .063),
    "dust-lumpy": ("4e4c4b", 18, .86, .066),
    "dust-patchy": ("504e4f", 28, .86, .076),
    "ice-rough": ("495b6e", 12, .45, .048),
    "ice-smooth": ("465f75", 9, .32, .032),
    "ice-platform": ("34485e", 9, .40, .035),
}
FILL = {
    "foundation": ("403935", 16, .83, .060),
    "frozen-foundation": ("8e949e", 32, .72, .057),
}
MATERIALS = VULCANUS | FULGORA | GLEBA | AQUILO | FILL


def specs():
    return {name: dict(size=[8, 8], prefer_pbr=True, paving_edge=name not in FILL,
                       roughness=rough, specular=.18 if rough < .6 else .07,
                       normal_strength=1., height_strength=.6, relief_depth=depth)
            for name, (_, _, rough, depth) in MATERIALS.items()}


def manifest():
    return dict(name="Planet Ground",
                author="Zenith contributors", licence="GPL-3.0", shading="pbr",
                credit="Original procedural materials by Zenith contributors",
                description="Volcanic rock, oxidised ruins, living soils, ice and engineered foundations.",
                icon="foundation", tiles=specs())


def sat(v):
    return np.clip(v, 0., 1.)


def unit(v):
    return (v - v.mean()) / max(1e-6, v.std())


def blurred(v, width):
    return gaussian_filter(v, width, mode="wrap")


def sample(field, x, y):
    return map_coordinates(field, (y, x), mode="grid-wrap", order=1)


class Patch:
    """Shared toroidal noise, grains and scattered rock cells at a few physical scales."""

    def __init__(self, name):
        seed = "foundation" if name == "frozen-foundation" else name
        self.rng = np.random.default_rng(crc32(seed.encode()))
        self.dust = .60*self.rng.standard_normal(X.shape, dtype="f")
        self.broad = self.noise(5)
        self.rock = self.noise(16)
        self.clod = self.noise(42)
        self.grain = self.noise(114)
        self.speck = .83*self.noise(216)
        self.tint = np.zeros((*X.shape, 3), dtype="f")
        self.glaze = np.zeros_like(X)
        self.grit = np.zeros_like(X)
        self.heat = None

    def noise(self, width, height=None):
        h = height or width
        src = self.rng.standard_normal((h, width), dtype="f")
        return unit(map_coordinates(src, (Y * h/N, X * width/N), mode="grid-wrap", order=3))

    def stain(self, mask, colour):
        self.tint += (mask - mask.mean())[..., None] * np.asarray(colour, dtype="f")

    def cells(self, cells, warp=1., stretch=1.):
        """Distance to cell centre, distance to seam, independent value per cell."""
        spacing = N / cells
        x = X + warp * (5.*self.noise(10) + 1.9*self.noise(32) + .74*self.noise(90))
        y = Y + warp * (5.*self.noise(10) + 1.9*self.noise(32) + .74*self.noise(90))
        sites = self.rng.uniform(0., N, (int(cells*cells/stretch), 2))
        sites[:, 0] /= stretch
        tree = cKDTree(sites, boxsize=(N/stretch, N))
        distance, idx = tree.query(np.stack((x/stretch, y), axis=2), k=2)
        rim = .5*(distance[..., 1]-distance[..., 0])
        tone = self.rng.uniform(-1, 1, len(sites)).astype("f")[idx[..., 0]]
        return (distance[..., 0]/spacing).astype("f"), rim.astype("f"), tone

    def fragments(self, cells, amount, warp=.5):
        rad, rim, tone = self.cells(cells, warp)
        exposure = sat(1.7*(amount + .19*self.rock + .15*self.clod + .26*tone))
        facet = sat(1.31 - rad*1.42 + .32*tone)
        return facet * exposure * sat((rim-.4)/1.7)

    def inclusions(self, count, aspect, warp):
        """Local axes of loose inclusions, squeezed between neighbouring grains.

        Every site has a different radius, rotation and mineral tone. Rebuild
        the closest image of its centre across both patch seams.
        """
        sites = self.rng.uniform(0., N, (count, 2)).astype("f")
        x = X + warp*(.62*self.clod + .33*self.grain)
        y = Y + warp*(.41*self.rock + .36*self.speck)
        d, idx = cKDTree(sites, boxsize=N).query(np.stack((x, y), axis=2), k=2)
        index = idx[..., 0]
        dx = (x - sites[index, 0] + N*.5) % N - N*.5
        dy = (y - sites[index, 1] + N*.5) % N - N*.5
        phi = self.rng.uniform(0., TAU, count).astype("f")[index]
        radius = self.rng.uniform(.105, .395, count).astype("f")[index] * (N / count**.5)
        a, b = np.cos(phi)/radius, np.sin(phi)/radius
        tone = self.rng.uniform(-1., 1., count).astype("f")[index]
        return dx*a + dy*b, (dy*a - dx*b)*aspect, sat((d[..., 1] - d[..., 0])*.56).astype("f"), tone

    def gravel(self, count, density, tint):
        """Chipped tablets and splinters settling on weathered surfaces."""
        u, v, gap, tone = self.inclusions(count, 1.46, .49)
        radius = np.maximum(np.abs(u), np.abs(v))
        radius = np.maximum(radius, .72*np.abs(u+v) + .09*tone)
        radius = np.maximum(radius, .68*np.abs(u-v) - .18*tone)
        mask = gap*sat(density + .41*self.rock - .28*self.broad + .31*tone)
        face = mask*sat((1.-radius)*3.5)
        chip = face*(.79 + .18*tone + .17*u - .19*np.abs(v+.21*u))
        bed = mask*np.exp(-((radius-.95)*3.2)**2)
        self.stain(face, tint)
        self.glaze += face*(.07 + .06*tone)
        self.grit += .08*chip - .031*bed
        return chip - .3*bed, (.61+.46*tone)*chip - .53*bed

    def output(self, name, form, pigment):
        colour, contrast, rough, relief = MATERIALS[name]
        # Limit tiny cavities in the height field. Keep small grains in the
        # material and use only broad ridges for parallax at grazing angles.
        body = blurred(form, .62)
        # A gentle shoulder retains changes in height on the highest chips.
        # Keep fine grains out of the parallax walk, but resolve their normals.
        h = .5 + .49*np.tanh(.41*unit(body))
        recess = np.minimum(0., h - blurred(h, 3.1))
        lip = h - blurred(h, 1.08)
        hue = np.asarray(list(bytes.fromhex(colour)), dtype="f")
        brightness = unit(pigment + 1.22*lip + 1.04*recess)
        rgb = hue + self.tint + contrast*brightness[..., None] * (.54 + .46*hue/hue.mean())
        if self.heat is not None:
            rgb += self.heat
        r = np.clip(rough + .021*self.grain + .015*self.dust - .16*(h - .5)
                    - .27*lip - self.glaze, .14, .99)
        # Zenith's ground tangent basis is +X and -Z. Derivatives read the
        # opposite edge so neighbouring copies have continuous normals.
        scale = 32. * relief
        detail = h + self.grit + .008*self.speck + .006*self.dust
        nx = (np.roll(detail, 1, 1)-np.roll(detail, -1, 1))*scale
        ny = (np.roll(detail, -1, 0)-np.roll(detail, 1, 0))*scale
        inv = .5 / np.sqrt(1. + nx*nx + ny*ny)
        normal = np.stack((.5 + nx*inv, .5 + ny*inv, .5 + inv), axis=-1)
        return {"": rgb, "-normal": normal*255., "-roughness": r*255., "-height": h*255.}


def powder(p, name):
    drift = p.noise(8, 25) + .42*p.clod + .19*p.grain
    stipple = .52*p.speck + .48*p.dust
    if "flats" in name or "soil" in name or name.endswith(("dust", "sand")):
        # Fine ash softens the older, compressed strata below it.
        pores = sat((-p.grain - .55*p.dust - 1.4)*1.3)
        form = .49*p.broad + .6*p.rock + .27*drift - .62*pores
        pigment = form*.75 + .28*p.clod + .26*p.grain + .42*stipple
    else:
        erosions = np.abs(p.rock + .31*p.clod + .14*p.grain)
        form = .48*drift + .79*np.sqrt(erosions) + .23*stipple + .13*p.grain
        pigment = .72*form + .28*p.clod + .38*stipple
    # Raked wind ripples appear between small protected islands of gravel.
    rusty = name.startswith("fulgoran")
    salt = name.endswith(("light", "sand"))
    chip, fleck = p.gravel(4950 if salt else 1830, .24 if salt else .15,
                           (12., 5., -1.) if rusty else (4., 2., -1.))
    ripple = np.sin(TAU*((38 if rusty else 29)*Y/N + 8*X/N + .27*p.broad + .26*drift))
    crest = sat(.27 - .27*p.clod - .41*p.broad)*sat(1.5*ripple-.43)
    p.stain(p.broad, (1., .2, -1.6))
    p.glaze -= .05*crest
    return form + .82*chip + .28*crest, pigment + 1.38*fleck + .34*crest


def magma(p, lines, hot):
    # The dark crust gives way to intermittent red veins and orange pinpoints.
    cut = sat(lines**1.8 * (.54 + .32*p.rock + .27*p.clod + .17*p.speck) - .065)
    heat = sat(.96*cut) if hot else .31*cut
    hottest = sat((heat-.75)*4.) * sat(.28 + .54*p.grain + .27*p.dust)
    p.heat = np.stack((196.*heat, 23.*heat + 118.*hottest, 6.*hottest-16.*heat), axis=-1)
    p.glaze += .27*heat


def volcanic(p, name):
    if "cracks" in name or "jagged" in name:
        radius, rim, facet = p.cells(23 if "jagged" in name else 14, .95)
        _, faults, _ = p.cells(36, .61)
        worn = sat(.59 + .41*p.rock + .29*p.grain)
        cracks = np.exp(-rim*.72) * (.73 + .27*worn)
        fissures = np.exp(-faults*1.26) * worn
        face = sat(rim*.28) * (.81 + .2*facet)
        # Glazed crust rolls up at exposed fissures. A broken secondary
        # shelf catches light before it fractures into individual grains.
        crust = np.exp(-((rim - 3.3 + .61*p.grain)*.69)**2)*worn
        step = sat((.51 - radius + .06*facet + .034*p.clod)*11.)*face
        face += .28*crust + .25*step
        p.glaze += .12*crust + .056*step
        if "ash" in name:
            # A layer of wind-blown ash covers most of the fracture network.
            face = .42*face + .29*p.rock + .23*p.grain + .2*p.speck
            cracks *= .42
        if name.endswith(("hot", "warm")):
            magma(p, np.exp(-.48*rim) + .24*fissures, name.endswith("hot"))
        form = face - .82*cracks - .54*fissures + .15*p.clod + .118*p.grain
        pigment = form + .13*p.speck + .125*p.dust + .15*facet
        p.stain(p.clod, (1.9, .5, -.6))
        chip, fleck = p.gravel(2250, .46 if "jagged" in name else .24, (5., 2., -.5))
        return form + .49*chip, pigment + .55*fleck
    if "folds" in name or "smooth-stone" in name:
        flat = name.endswith("flat")
        smooth = "smooth" in name
        # Flow bands come from a multiscale phase warp, with fine ribs liquid
        # enough to bend around each other before solidification.
        phase = TAU*((12 if flat else 9)*Y/N + 2*X/N)
        phase += 2.15*p.broad + 1.27*p.rock + .34*p.clod + .069*p.grain
        broad = np.sin(phase)
        seam = sat(.62 - .7*broad) ** 2
        ribs = np.sin(phase*3 + .53*p.clod) + .39*np.sin(phase*6 + .8*p.clod)
        mix = .13 if smooth else .39 if flat else .29
        form = .39*p.rock + .27*p.clod + .21*p.grain + mix*ribs - .63*seam
        if "warm" in name:
            magma(p, seam**2 * sat(.44 + .44*p.broad + .24*p.grain), False)
        # Glass-striated flow tops roll over pitted clinker.
        striae = np.sin(phase*4.0 + .68*p.clod)
        rib = sat((striae-.58)*2.6)*sat(.46 + .25*p.broad - .39*seam)
        clinker = sat((-p.speck + .47*p.grain - 1.01)*1.38)*sat(.32 + .38*seam)
        p.grit += .045*rib - .068*clinker
        p.glaze += .16*rib - .07*clinker
        return form + .16*rib - .32*clinker, form + .37*rib - .53*clinker + .16*p.speck
    if "pumice" in name:
        # Rounded porous clasts protruding above the ash.
        u, v, gap, variation = p.inclusions(1120, 1.23, 1.0)
        clumps = np.sqrt(sat(1.-u*u-v*v))*gap*sat(.71 + .3*p.rock + .3*variation)
        pores = sat((-p.speck + .44*p.grain - .7)*1.6)*clumps
        p.glaze -= .09*pores
        p.grit -= .14*pores
        form = .18*p.rock + .12*p.clod + .13*p.grain + 1.3*clumps - .51*pores
        p.stain(clumps, (6., 1., -2.))
        return form, form + .19*p.dust + .16*p.speck - .62*pores
    return powder(p, name)


def scatter(p, count, crowded=False):
    """Fragmented girders, ribs and a few machined discs, crossing the wrap seam."""
    top = np.zeros_like(X)
    value = np.zeros_like(X)
    sizes = (1., 2.5) if crowded else (.72, 1.4)
    for _ in range(count):
        x, y = p.rng.integers(0, N, 2)
        if crowded and p.rock[y, x] - .5*p.broad[y, x] < .32:
            continue
        scale = p.rng.uniform(*sizes)
        bend = TAU * p.rng.random()
        a, b = np.cos(bend), np.sin(bend)
        length = p.rng.uniform(7., 24.) * scale
        width = p.rng.uniform(.21, .62) * length
        radius = int(np.hypot(length, width)) + 2
        offset = np.arange(-radius, radius+1)
        pos = np.ix_((y+offset) % N, (x+offset) % N)
        u = a*offset[None, :] + b*offset[:, None]
        v = b*offset[None, :] - a*offset[:, None]
        rough = .61*p.grain[pos] + .35*p.speck[pos]
        if crowded and p.rng.random() < .29:
            rho = np.hypot(u, v)
            gear = np.cos(13*np.arctan2(v, u))
            edge = np.minimum(width + .08*width*gear - rho, rho - .48*width)
            inset = np.abs(rho - .74*width)
            drill = sat(.97 - .62*inset)*sat(1.43*np.cos(6*np.arctan2(v, u))-.56)
        else:
            edge = np.minimum(length - np.abs(u), width - np.abs(v))
            # Flanges, punched holes and the sheared ends of partial panels.
            inset = np.abs(np.abs(v) - .67*width)
            drill = sat(.22*width + .65 - np.hypot(np.abs(u) - .68*length, v))
            if p.rng.random() < .42:
                edge = np.minimum(edge, .66*length-u + 2.15*rough + .28*v)
        face = sat((edge + .74*rough) * .82)
        rib = sat(1.-inset*.73)
        border = sat(1.33-edge*.42)
        h = (p.rng.uniform(.37, .87) + .17*rib + .085*border + .11*u/length)*face*(1.-.84*drill)
        tint = p.rng.uniform(-.72, .52) + .48*border + .32*rib - .81*drill
        value[pos] = np.where(h > top[pos], tint, value[pos])
        top[pos] = np.maximum(top[pos], h)
    return top, value


def foundation(p, name):
    # Exactly the same pile under the frost on Aquilo.
    plates, tint = scatter(p, 848)
    cover = sat(plates*4.)
    mottle = .12*p.rock + .11*p.grain + .13*p.speck + .14*p.dust
    p.stain(cover, (-14., -2., 10.))
    oxidised = cover*sat(.14 + .53*p.rock + .29*p.grain + .18*p.dust)
    p.stain(oxidised, (21., 4., -12.))
    p.glaze += .22*cover - .14*oxidised
    height = plates + .26*mottle + .045*p.clod
    pigment = .56*plates + tint*cover + mottle - .31*oxidised
    if name == "frozen-foundation":
        packed = sat(.51 + .28*p.rock + .18*p.clod + .14*p.grain - height*.27)
        p.stain(packed, (-20., 4., 28.))
        height = height + .45*packed
        pigment = pigment*.7 + 1.4*packed
        p.glaze -= .17*packed
    return height, pigment


def buried_ruins(p, kind):
    sand = .19*p.broad + .22*p.rock + .13*p.clod + .06*p.speck
    # Areas of still-visible wall courses separated by encroaching dunes.
    u = X + 3.4*p.rock + 1.2*p.clod + .6*p.grain
    v = Y + 2.7*p.broad + 1.3*p.clod + .68*p.speck
    length = N/12
    width = N/18
    du = np.abs((u+.5*length) % length - .5*length)
    dv = np.abs((v+.5*width) % width - .5*width)
    broken = sat(.39 + .48*p.broad + .56*p.rock + .16*p.grain)
    bricks = sat(.43*(min(.5*length, 16.)-du))*sat(.52*(.4*width-dv))
    courses = np.minimum(np.abs((u+128.)%256.-128.), np.abs((v+128.)%256.-128.))
    wall = bricks * sat(3.-.133*courses) * broken
    wall *= .82 + .17*np.cos(TAU*v/width) + .13*p.clod
    edge = sat(1.03-np.abs(bricks-.62)*3.)*broken*sat(3.-.133*courses)
    p.stain(wall, (4., 9., 16.))
    p.glaze += .09*wall + .12*edge
    h = .52*sand + wall
    tone = sand + (.52 + .18*p.clod)*wall + .18*p.dust + .28*edge
    if kind == "fulgoran-walls":
        return h, tone
    if kind == "fulgoran-machinery":
        pile, tint = scatter(p, 367, crowded=True)
        h += .87*pile
        cover = sat(pile*5.)
        tone += (tint - .64)*cover
        p.stain(cover, (-32., 2., 9.))
        p.glaze += .17*cover
    # A sinuous conduit with an exposed crown and periodic collars. Partial
    # burial keeps piping in the terrain distinct from functional pipe entities.
    offset = X + 28.*p.noise(3, 4) + 1.2*p.rock
    distance = np.abs((offset+128.) % 256.-128.)
    pitch = N/12
    segment = np.abs((Y + .61*p.clod + .5*pitch) % pitch - .5*pitch)
    collar = sat(4.-segment)
    radius = 5.8 + 1.85*collar
    crown = np.sqrt(sat(1.-(distance/radius)**2))
    exposed = crown * sat(.82 + .54*p.broad + .39*p.rock + .14*p.grain)
    seam = sat(1.35-segment)
    flange = sat(1.37-np.abs(segment-2.7))
    pitted = sat(.28 + .38*p.grain + .23*p.clod + .12*p.dust)
    flute = sat(1.32 - np.abs(distance - .63*radius))*(1.-collar)
    h += exposed * (1.17 + .31*collar + .18*flange - .4*seam - .14*pitted - .22*flute)
    p.stain(sat(exposed*2.)*(1.-.7*collar-.54*pitted), (-45., 25., 27.))
    p.glaze += (.29 - .15*pitted)*exposed
    tone += exposed*(.85 + .29*flange - .74*seam - .43*pitted - .51*flute) - .4*sat(1.38-distance/radius)
    return h, tone


def fulgoran(p, name):
    if name.endswith(("sand", "dust")):
        return powder(p, name)
    chip, fleck = p.gravel(2260, .45 if name.endswith("rock") else .24, (9., 7., 4.))
    if name.endswith("dunes"):
        v = 19*Y/N + 3*X/N + .57*p.broad + .31*p.noise(4, 13) + .056*p.clod
        wave = np.sin(TAU*v) + .31*np.sin(TAU*2*v)
        height = wave + .6*p.broad + .44*p.rock
        ripples = np.sin(TAU*(v*3 + .086*p.rock + .08*p.grain))*sat(.45 + .32*wave)
        height += .26*ripples + .47*chip
        return height, .69*height + .31*p.speck + .28*p.dust + .28*ripples + .85*fleck
    if name.endswith(("machinery", "walls", "conduit")):
        height, pigment = buried_ruins(p, name)
        return height + .24*chip, pigment + .45*fleck
    paving = name.endswith("paving")
    rad, rim, tone = p.cells(15 if paving else 9, .61 if paving else 1.37)
    face = sat(.37*(rim - .49)) * sat(1.55 - rad + .34*p.broad + .36*tone)
    debris = p.fragments(27, .27)
    h = .11*p.rock + .084*p.grain + .04*p.speck + .3*debris + face*(.74+.25*tone)
    p.stain(face*tone, (8., 4., -1.))
    p.glaze += .13*face
    return h + .25*chip, .72*h - .15*np.exp(-rim*.35) + .19*tone*face + .107*p.dust + .38*fleck


def fertile(p, name):
    """Raised jellynut runners or clustered yellow fruiting bodies on wet soil."""
    substrate = .23*p.broad + .18*p.rock + .12*p.clod + .09*p.grain
    if not name.startswith("natural"):
        # The planting grid survives beneath wild overgrowth as a faint scar.
        step = N/12
        u = X + 1.3*p.clod + .6*p.grain
        v = Y + 1.8*p.rock + .6*p.speck
        score = np.minimum(np.abs((u+v) % step - step*.5), np.abs((u-v) % step - step*.5))
        substrate -= (.69 if name.startswith("artificial") else .34)*sat(1.-score/4.)
    if "jellynut" in name:
        web = p.noise(10, 8) + .24*p.rock + .067*p.clod
        roots = np.sqrt(sat(1.-(web/.36)**2))
        branch = np.sqrt(sat(1.-((p.rock + .14*p.clod)/.22)**2))
        flesh = np.maximum(roots, .72*branch)*sat(.88 + .23*p.broad + .13*p.grain)
        p.stain(flesh, (48., -10., 21.))
        p.glaze += .19*flesh
        height = substrate + .86*flesh
        pigment = .8*substrate + .58*flesh - .34*blurred(flesh, 4.) + .14*p.speck
    else:
        rad, rim, tone = p.cells(59, .32)
        berries = np.sqrt(sat(1.-(rad/.6)**2))*sat(.22 + rim*.69)
        colony = sat(.57 + .36*p.broad + .25*p.rock + .12*p.grain + .14*tone)
        p.stain(colony, (26., 28., -10.))
        height = substrate + (.19+.97*berries)*colony
        pigment = .65*substrate + .14*p.speck + colony*(.12+.61*berries+.18*tone)
    return height, pigment + .12*p.dust


def lowland(p, name):
    veins = "red-vein" in name
    boils = name.endswith("infection")
    curds = "cauliflower" in name
    count = 14 if veins else (19 if curds else 25)
    rad, rim, tone = p.cells(count, .93 if veins else .68, 1.38 if "skin" in name else 1.)
    base = .16*p.rock + .15*p.clod + .09*p.grain + .17*p.broad
    swollen = np.sqrt(sat(1.-rad**2)) * sat(rim*.38) * (.77+.26*tone)
    if veins:
        # Raised blood-red capillaries branch off the edges of translucent lobes.
        width = {"lowland-red-vein-2": 4.7, "lowland-red-vein-4": 5.5}.get(name, 3.2)
        vessel = np.sqrt(sat(1.-(rim/width)**2))
        vein = vessel*sat(.73+.29*p.broad+.16*p.clod)
        p.stain(vein, (27., -8., -4.) if name.endswith("dead") else (75., -13., -5.))
        p.glaze += .12*vein
        height = .58*swollen + .74*vein + base
        pigment = .7*base + .29*swollen + .23*vein - .29*blurred(vein, 3.)
    elif boils:
        ring = np.exp(-((rad-.38)/.14)**2)*sat(rim*.34)
        p.stain(ring, (75., -20., -16.))
        height = base + .37*swollen + .64*ring
        pigment = base - .37*sat(1.-rad*3.) + .21*ring
    else:
        p.stain(p.broad, (11., 4., -5.))
        fleshy = sat(.55 + .24*p.rock + .23*p.broad + .22*tone)
        clusters = .6*swollen + .4*fleshy
        if curds:
            clusters += .51*fleshy*p.fragments(59, .7, .23)
            p.stain(clusters, (22., 17., 1.))
        elif "skin" in name or name.endswith("cream-red"):
            sinew = np.exp(-np.square(3.2*p.clod + .64*p.grain))
            clusters += .37*sinew - .32*sat(p.grain - 1.1)
            p.stain(fleshy, (-43., 6., 11.))
        else:
            p.stain(fleshy, (26., 32., -5.))
            p.glaze += .13*clusters
        height = base + .87*clusters
        pigment = .71*base + .62*clusters + .23*tone*swollen
    return height, pigment + .112*p.speck + .083*p.dust


def living(p, name):
    if name.endswith("-soil"):
        return fertile(p, name)
    if name.startswith("lowland"):
        return lowland(p, name)
    rock = name.startswith(("highland", "pit"))
    rad, rim, tone = p.cells(12 if rock else 19, 1.18)
    face = sat((rim - .6)*.44) * sat(1.26 - .81*rad + .42*tone + .19*p.clod)
    base = .15*p.rock + .12*p.clod + .07*p.grain + .045*p.speck
    height = base + face*(.67 + .22*tone)
    pigment = .76*height + .13*p.dust
    if rock:
        # Pale encrusted lichens fringe bare volcanic ledges.
        crust = sat(.41*p.broad + .38*p.grain + .25*p.speck - .04)
        p.stain(crust, (45., 32., -19.) if "yellow" in name else (0., 11., 4.))
        return height + .23*crust, pigment + .4*crust
    grains = p.fragments(85, .84, .31)
    field = sat(.54 + .37*p.broad + .21*p.rock + .14*p.grain)
    if "turquoise" in name:
        patch = sat(2.2*field - .82 + .19*face + .08*p.speck)
        p.stain(patch, (-46., 35., 47.))
        p.glaze += .13*patch
        return .61*height + .43*patch, .67*pigment + .27*patch + .25*grains
    if "yellow" in name:
        # Colonies spread radially across the dryer patches, developing
        # distinct lobes of pigment and curling at the advancing margin.
        u, v, gap, tint = p.inclusions(255, 1.08, 1.13)
        lobes = np.cos(np.arctan2(v, u)*np.rint(9.+3.*tint) + .3*p.clod)
        r = np.hypot(u, v) + .21*lobes + .072*p.grain
        fringe = sat((1.27-r)*2.8)*sat((r-.27)*3.)*gap*field
        rosette = fringe*(.72 - .27*lobes)
        p.stain(field, (55., 36., -22.))
        p.stain(rosette, (17., 21., -8.))
        p.glaze += .05*fringe
        return (.37*height + .61*grains + .39*field + .34*rosette,
                .42*pigment + .5*grains + .35*field + .39*rosette)
    p.stain(field, (21., 26., -8.))
    return height + .32*grains, pigment + .24*grains + .16*field


def growth(p, name, height, pigment):
    """Secondary colonies favour the damp hollows of the existing substrate."""
    if name.startswith(("highland", "pit")):
        chips, tint = p.gravel(2710, .44, (11., 9., 4.))
        return height + .34*chips, pigment + .45*tint
    dry = "dead" in name or name.startswith("midland")
    sinew = "jellynut" in name or "red-" in name or "skin" in name
    bark = "turquoise" in name
    large = "cauliflower" in name or "blubber" in name
    field = sat(.61 - .31*unit(blurred(height, 4.)) + .33*p.rock - .29*p.broad)
    u, v, gap, tint = p.inclusions(1640 if large or dry else 3360, 1.65 if dry else 1.07, .49)
    r = np.hypot(u, v)
    colony = field*gap*sat(.67 + .36*tint + .19*p.clod)
    # Swollen buds have a depression where the seed split. Dry colonies have
    # a porous darker core or a fragile, rolled lip above the previous layer.
    bead = np.sqrt(sat(1.-r*r))*colony
    core = sat(1.24-r*2.9)*colony
    lip = np.exp(-((r-.76)*4.)**2)*colony
    if dry:
        # Fraying scales lap like bark. Let the darker cuticular base show
        # through at the trailing edge instead of drawing a ring on every flake.
        split = sat(1.-np.abs(5.*v + .24*p.grain))*sat(1.6*u)
        bodies = bead*(.84+.54*u-.66*split) + .19*lip
        core = split*bead
    else:
        bodies = .89*bead + .29*lip - (.3 if large else .52)*core
    stain = (21., 17., -5.) if "yumako" in name or "yellow" in name else (14., 11., 4.)
    if "blubber" in name:
        stain = (35., 19., -4.)
    elif sinew:
        stain = (21., 1., 9.)
    p.stain(bead, stain)
    p.glaze += (.11 if dry else .26)*bead - .16*core
    p.grit += .058*bodies
    height += (.68 if large else .48)*bodies
    pigment += (.78 + .28*tint)*bodies - .42*core
    if sinew or bark:
        # Narrow raised fibres give the broad regions a grain and a sense
        # of scale. Smooth secondary vessels split into a smaller venous bed.
        striae = p.noise(43, 9) if bark else p.noise(21, 16)
        phase = striae + .45*p.rock + .19*p.clod + .061*p.grain
        fibres = np.exp(-(phase/.23)**2) * sat(.48 + .43*p.broad + .31*p.clod)
        seam = np.exp(-((np.abs(phase)-.42)*5.)**2) * sat(.43 + .36*p.rock)
        p.stain(fibres, (-18., 25., 20.) if bark else (34., -6., -3.))
        p.glaze += .11*fibres
        height += .24*fibres - .11*seam
        pigment += .21*fibres - .22*seam
    return height, pigment


def ice(p, name):
    if name.startswith("ice-"):
        # Long diagonal scratches, with cross-cut marks in compacted platforms.
        line = sample(p.noise(4, 151), X, X+Y + 1.1*p.clod)
        if name.endswith("platform"):
            line += sample(p.noise(4, 138), X, X-Y + 1.3*p.rock)
        h = .39*p.broad + .27*p.rock + .17*p.clod + .067*p.grain + .045*line
        pigment = .68*h + .085*line + .11*p.speck + .13*p.dust
        # Hairline pressure cracks under the polished layer. Only the
        # largest fractures break the surface and accumulate chalky frost.
        _, cracks, plates = p.cells(9, .26)
        exposed = sat(.32 + .47*p.rock + .19*p.clod + .18*p.grain)
        split = np.exp(-cracks*1.14)*exposed
        edge = np.exp(-((cracks-1.79)*.85)**2)*exposed
        bubbles = sat((-p.speck - .52*p.grain - 1.35)*1.7)*sat(.27+.42*p.broad)
        p.glaze -= .16*edge + .13*split + .08*bubbles
        p.grit += .047*edge - .052*split
        p.stain(edge+bubbles, (11., 5., 2.))
        h += .16*edge - .29*split + .071*plates
        pigment += .81*edge - .61*split + .73*bubbles + .06*plates
        if name.endswith("rough"):
            _, rim, tone = p.cells(8, .73)
            frost = sat(1.-rim*.89)*sat(.78+.23*p.clod)
            p.stain(frost, (18., 8., 0.))
            h += .48*frost + .21*tone
            pigment += 1.21*frost + .14*tone
        return h, pigment
    drift = .28*p.broad + .31*p.noise(5, 17) + .12*p.clod + .06*p.grain
    dust = name.startswith("dust-")
    if name.endswith("crests"):
        wave = 13*Y/N + 2*X/N + .22*p.broad + .13*p.noise(4, 12)
        drift += .44*np.sin(TAU*wave) + .21*np.sin(2*TAU*wave)
    elif name.endswith("lumpy"):
        drift += 1.14*p.fragments(33, .64, .55) + .18*p.grain
    elif name.endswith("patchy"):
        if dust:
            _, rim, tone = p.cells(14, 1.23)
            drift += sat((rim-.36)*.46) * (1.43+.45*tone)
        else:
            crust = sat(.47 + .49*p.rock + .18*p.clod + .17*p.grain + .19*p.broad)
            p.stain(crust, (28., 9., 0.))
            p.glaze += .34*(1.-crust)
            drift = .31*drift + .97*crust
    # Fine swept snow settles against the windward edge of each older drift.
    cut = p.noise(7, 43) + .43*p.clod + .24*p.grain
    crust = sat(.54 + .39*p.rock - .41*p.broad)*sat(.69*cut)
    sparkling = sat((p.speck + .29*p.grain - 1.42)*2.)*sat(.42+.44*cut)
    p.glaze += .095*crust + .24*sparkling
    p.grit += .027*crust + .072*sparkling
    if dust:
        chips, tint = p.gravel(2100, .28, (6., 4., 2.))
        drift += .51*chips
        sheen = .67*tint
    else:
        p.stain(crust, (7., 3., -4.))
        sheen = .33*sparkling
    return drift + .19*crust, .64*drift + .21*crust + .078*p.speck + .10*p.dust + sheen


def make_tile(name):
    p = Patch(name)
    if name in VULCANUS:
        form, pigment = volcanic(p, name)
    elif name in FULGORA:
        form, pigment = fulgoran(p, name)
    elif name in GLEBA:
        form, pigment = growth(p, name, *living(p, name))
    elif name in AQUILO:
        form, pigment = ice(p, name)
    elif name in FILL:
        form, pigment = foundation(p, name)
    else:
        raise KeyError(name)
    return p.output(name, form, pigment)


def build(out):
    tiles = out / "tiles"
    tiles.mkdir(exist_ok=True, parents=True)
    for name in MATERIALS:
        for suffix, data in make_tile(name).items():
            pixels = np.rint(np.clip(data, 0, 255)).astype("uint8")
            Image.fromarray(pixels).save(tiles / (name + suffix + ".png"), compress_level=6)
        print(name, flush=True)
    pack_file.write(out, manifest())


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT)
    build(parser.parse_args().out)

