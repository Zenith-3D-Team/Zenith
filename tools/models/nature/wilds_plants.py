"""Build original Nauvis understorey meshes with NumPy, SciPy and Pillow.

One tile per unit, Y up. Each plant is a single indexed, vertex-coloured
surface for the two-sided decorative_model shader. Three shared PBR sets
carry veins, wax, insect damage and dry margins. Silhouettes are geometric.
"""
from argparse import ArgumentParser
from functools import lru_cache
from math import cos, sin, sqrt, tau
from pathlib import Path
from random import Random
import sys

import numpy as np

from build_nauvis import GLB
from nauvis_materials import _Tile, _step, relief_maps
from pack_file import PLACEHOLDERS

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from item_kit import Mesh, hexcol


OUT = PLACEHOLDERS / 'decoratives'
UP = np.array([0., 1., 0.])
GROUND = -.012 * UP
GOLDEN = tau * (3 - sqrt(5)) / 2

# sRGB shadow, leaf and new growth. The GLB writer stores linear COLOR_0.
# Cool waxy agaves and muted sage sit above the warmer olive ground cover.
SAGE = ('3e391c', '78813b', 'b7b567')
AGAVE = ('39351c', '607454', 'a4ab7a')
RUST = ('44251a', '834433', 'be7850')
COPPER = ('472820', '9e5035', 'c9895c')
BRONZE = ('513427', '956336', 'cc9b5b')
MOSS = ('38391b', '788236', 'b9b95d')
STRAW = ('4f3520', '9c784e', 'd6b57e')
ASH = ('594635', 'a7997d', 'ddd1aa')
LAUREL = ('39351c', '818a43', 'b9bb6b')
SCARLET = ('43271b', '9b3e2a', 'd77e56')


def radial(angle):
    return np.array([cos(angle), 0., sin(angle)])


def unit(v):
    return v / np.linalg.norm(v)


class Plant:
    def __init__(self, name, palette):
        self.rand = Random('Wilds/' + name).uniform
        self.base, self.leaf, self.tip = [np.array(hexcol(s)) for s in palette]
        self.points = []
        self.colors = []
        self.faces = []
        self.uv = []

    def patch(self, points, colors, faces, uv=None):
        offset = len(self.points)
        self.points.extend(points)
        self.colors.extend(colors)
        # Woody stems take a neutral swatch without a vein down the middle.
        if uv is None:
            # Keep the woody run aligned with the fibres, and give the
            # tangent generator a genuine 2D patch even on tiny stalks.
            y = np.array([p[1] for p in points])
            along = (y-y.min()) / max(.001, np.ptp(y))
            self.uv.extend([(.38 + .025 * (i % 3), .31 + .31 * v) for i, v in enumerate(along)])
        else:
            # Flip successive sprays and vary their margins. The middle of
            # each blade stays registered to the crest of the central vein.
            flip = -1 if offset % 3 == 1 else 1
            span = flip * (.90 + .10 * ((offset * .618) % 1.))
            self.uv.extend([(.5 + (u-.5)*span, v) for u, v in uv])
        self.faces.extend(np.asarray(faces) + offset)

    def mesh(self):
        pos, color, idx = map(np.asarray, (self.points, self.colors, self.faces))
        a, b, c = pos[idx].transpose(1, 0, 2)
        normal = np.cross(b - a, c - a)
        normal /= np.linalg.norm(normal, axis=1, keepdims=True)
        # Smooth each individual blade and bias towards the sky for thin foliage.
        nrm = np.zeros_like(pos)
        for corners in idx.T:
            np.add.at(nrm, corners, normal + .30 * UP)
        nrm /= np.linalg.norm(nrm, axis=1, keepdims=True)
        return Mesh(pos[idx], nrm[idx], color[idx])

    def blade(self, root, crown, tip, width, shade, long=False):
        """Raised central rib, twisted edges and an optional curved shoulder."""
        side = unit(np.cross(tip - root, UP))
        ridge = unit(np.cross(side, tip - root))
        twist = self.rand(-.58, .58)
        spread = 1.30 * width * (side + twist * ridge)
        fold = width * self.rand(.18, .46) * ridge
        center = self.leaf * shade
        stagger = (tip - root) * self.rand(-.07, .07)
        points = [root, crown - spread + stagger, crown + fold, crown + spread - stagger]
        colors = [self.base, .86 * center, 1.12 * center, center]
        uv = [(.5, .018), (.015, .44), (.50, .44), (.985, .44)]
        faces = [(0, 2, 1), (0, 3, 2)]
        if long:
            # Arch out from the root, rolling the far end of the leaf.
            elbow = .55 * crown + .45 * tip + .10 * np.linalg.norm(tip - root) * UP
            spread = width * 1.12 * (side - twist * ridge)
            points.extend((elbow - spread, elbow + .74 * fold, elbow + spread))
            lit = .55 * center + .45 * self.tip * shade
            colors.extend((lit, 1.1 * lit, .84 * lit))
            uv.extend(((.035, .77), (.50, .77), (.965, .77)))
            faces.extend(((1, 2, 4), (4, 2, 5), (2, 3, 6), (2, 6, 5)))
        n = len(points)
        points.append(tip)
        colors.append(self.tip * shade)
        faces.extend(((n-3, n-2, n), (n-2, n-1, n)))
        self.patch(points, colors, faces, [*uv, (.50, .982)])

    def leaflet(self, start, end, width, shade):
        """A pair of inclined faces sharing a bright, offset midrib."""
        flank = 1.42 * width * unit(np.cross(end - start, UP))
        middle = start + self.rand(.38, .55) * (end - start) - .36 * width * UP
        offset = .065 * (end - start)
        green = self.leaf * shade
        twist = (.47 if len(self.faces) % 4 else -.36) * width * UP
        sweep = unit(flank) * width * (.36 if len(self.points) % 3 else -.35)
        middle += sweep
        self.patch([start, middle - flank - offset - twist, middle + flank + offset + twist, end],
                   [.72 * green, .85 * green, 1.14 * green, self.tip * shade],
                   [(0, 3, 1), (0, 2, 3)],
                   [(.5, .02), (.02, .45), (.98, .58), (.5, .98)])

    def stem(self, a, b, width):
        """Thin tapered three-sided woody stalk, ends hidden in soil and leaves."""
        rings = []
        for p, radius in ((a, width), (b, .58 * width)):
            rings.extend(p + radial(i * tau / 3) * radius for i in range(3))
        self.patch(rings, [self.base] * 3 + [.85 * self.leaf] * 3,
                   [(0, 3, 1), (1, 3, 4), (1, 4, 2), (2, 4, 5), (2, 5, 0), (0, 5, 3)])


@lru_cache(maxsize=3)
def leaf_fibres(kind):
    """128 px swatches. Wax follows the high ribs, bark-like scars cut in."""
    tile = _Tile(128, 247)
    u, v = tile.u, tile.v
    grit = tile.noise(54, 79)
    freckles = tile.noise(21, 42) + .41 * grit
    cross = u + .010 * tile.noise(4, 3) + .003 * tile.noise(8, 17)
    fibre = tile.noise(24, 3, (cross, v)) + .58 * tile.noise(39, 7, (cross, v))
    streak = tile.noise(9, 5, (cross, v))
    side = abs(cross - .5)
    rib = _step(.043-.017*v, .004, side)
    # Round off the corners of each individual folded leaflet. The ripples
    # follow the lateral veins. A few curling tears nibble into the margins.
    rake = 8*v - 2.7*side - 4.1*side*side + .13*tile.noise(4, 7)
    if kind == 'strap':
        span = .50 - .074*_step(.75, .96, v)
    else:
        ripple = (.007 if kind == 'croton' else .018) * np.sin(tau*rake)
        tears = .064 * _step(1.39, 2.3, tile.noise(9, 22))
        span = (.376 if kind == 'croton' else .337) * np.sin(.985*v*np.pi)**1.28
        span += .021 + ripple - tears
    edge = span - side + .007*freckles
    alpha = _step(-.009, .009, edge) * 255
    wear = _step(.082, .026, edge)
    seam = _step(.050, .010, abs(edge - .083))
    scar = _step(1.58, 2.32, freckles + .42 * fibre + .62 * wear)
    grey = 227 + 8*fibre + 6*streak + 4*grit + 25*rib - 23*seam - 59*scar
    if kind == 'strap':
        # Rosettes have longitudinal fibres, honey-coloured scars at the
        # thorn margins and a thin chalky wax on the folded upper faces.
        groove = cross*14 + .72*np.sin(tau*v) * (u-.5)
        veins = _step(.25, .025, abs(groove-np.round(groove))) * (1.-rib)
        wax = _step(-1., .93, tile.noise(6, 4) + .5*fibre - .41*v)
        grey += 10*veins + 13*wax
    else:
        # Branch veins curve from the midrib towards the tip. Break the
        # spacing up across the length, so it survives being seen edge-on.
        veins = _step(.16, .01, abs(rake - np.round(rake))) * (1.-rib)
        wax = _step(-.64, 1.06, tile.noise(9, 6) - .56*side)
        grey += 21*veins - 11*side + 5*freckles
    # Pinpricks and dry paper edges always change colour and relief together.
    dried = _step(.58, .97, v + .26*freckles + .20*wear) * (.21 + .79*wear)
    rgb = grey[..., None] + wear[..., None]*[27, 18, -6] + dried[..., None]*[13, -15, -41]
    rgb += scar[..., None]*[40, -7, -26]
    if kind == 'croton':
        marbling = tile.noise(6, 11) + .37*freckles + .74*veins
        gold = _step(.26, 1.46, marbling + .68*rib + .56*wear)
        rgb += gold[..., None] * [65, 19, -55] - (1.-gold[..., None]) * [28, 27, 7]
    height = (1.18*rib + .49*veins + .13*fibre + .07*grit + .08*streak
              - .21*seam - .72*scar - .34*wear)
    roughness = .84 - .14*wax - .07*rib + .026*grit + .12*dried + .18*scar
    return relief_maps(np.dstack((rgb, alpha)), height, roughness, step=4, min_roughness=.64)


def write_plant(path, name, mesh, uv):
    """Use the same compact, linear vertex layout as the Nauvis trees."""
    asset = GLB(name)
    kind = 'strap' if 'pita' in name or 'garballo' in name else 'croton' if 'croton' in name else 'leaf'
    triangles = [[(pos, normal, tex, rgb, 1., .5) for pos, normal, tex, rgb in zip(*face)]
                 for face in zip(mesh.pos, mesh.nrm, uv, mesh.col)]
    asset.surface('wilds-' + kind, 'leaf', triangles, leaf_fibres(kind))
    asset.doc['materials'][0].update(alphaMode='MASK', alphaCutoff=.4)
    asset.write(path)


def pita(p, mini=False):
    """Curved, folded straps with blunt weathered tips and an upright core."""
    r = p.rand
    size, count, outer = (.56, 9, 6) if mini else (1., 14, 10)
    for i in range(count):
        young = i / (count - 1)
        angle = GOLDEN * i + r(-.18, .18)
        axis, side = radial(angle), radial(angle + tau / 4)
        reach = (.82 - .61 * young ** 1.45) * r(.84, 1.13)
        height = (.055 + .82 * young ** 1.30) * r(.84, 1.11)
        arch = (.36 - .27 * young) * r(.76, 1.18)
        width, bend, roll = r(.056, .085), r(-.17, .17), r(-.67, .67)
        shade, flip = r(.79, 1.07), (-1)**i
        points, colors = [GROUND + size * .03 * axis], [p.base]
        uv = [(.50, .016)]
        faces = [(0, 2, 1), (1, 2, 4), (1, 4, 3), (2, 5, 4)]
        # Add a folded midrib at the crest. The inner spears need one less bend.
        sections = [(.25, .88), (.52, 1.)]
        if i < outer:
            sections.append((.79, .80))
        sections.append((1., r(.11, .39)))
        for j, (t, span) in enumerate(sections):
            center = size * (axis * (reach*t + .028) + side * bend * t*t
                             + UP * (height*t + arch*4*t*(1-t)))
            normal = unit(UP * reach - axis * (height + arch * 4 * (1 - 2*t)))
            across = size * width * span * (side + roll * (2*t-1) * normal)
            color = shade * ((1-t*t)*p.leaf + t*t*p.tip) * min(1., .56 + .98*t)
            for k in ((-1, 0, 1) if j == 1 else (-1, 1)):
                lift = .48 * size * width * normal if k == 0 else 0
                points.append(center + k * across + lift)
                colors.append(color * (1.12 if k == 0 else 1. + .072 * k))
                uv.append((.5 + flip * .488 * k, .975*t))
        faces.extend(((3, 4, 6), (4, 7, 6), (4, 5, 7)))
        if i < outer:
            faces.extend(((6, 7, 8), (7, 9, 8)))
        p.patch(points, colors, faces, uv)


def fern(p, mini=False):
    """Spreading fern fronds with pairs of swept, folded leaflets."""
    r = p.rand
    size, arms, pairs = (.43, 5, 2) if mini else (1., 6, 4)
    for i in range(arms):
        angle = tau * (i + r(-.19, .19)) / arms
        axis, side = radial(angle), radial(angle + tau / 4)
        reach = size * r(.48, .79)
        peak = reach * .47 * axis + size * (r(.16, .34) * UP + side * r(-.092, .092))
        tip = reach * axis + size * (side * r(-.23, .23) + UP * r(.06, .21))
        w = .016 * size * side
        shade = r(.77, 1.05)
        mid = p.leaf * shade
        p.patch([GROUND - w, GROUND + w, peak - w, peak + w, tip],
                [p.base, p.base, mid, mid, p.tip * shade],
                [(0, 1, 2), (1, 3, 2), (2, 3, 4)],
                [(.47, .11), (.53, .11), (.40, .47), (.60, .47), (.5, .98)])
        for j in range(pairs):
            for sign in (-1, 1):
                t = .28 + j * (.56 / (pairs - 1)) + .028*sign + r(-.034, .034)
                start = GROUND + 2*t * (peak - GROUND) if t < .5 else peak + (2*t-1) * (tip - peak)
                spread = size * r(.16, .225) * (1.36 - t + .13*sin(t*tau*.5))
                end = start + spread * (axis * (r(.24, .59)+.92*t) + sign * side + UP * (r(.34, .80) - t))
                p.leaflet(start, end, (.32-.09*t)*spread, shade*r(.79, 1.08))


def palm(p, dry=False):
    """Stocky bent base with an old brown sheath below the crown."""
    r = p.rand
    head = radial(0) * (.11 if dry else .07) + UP * (.16 if dry else .22)
    trunk, colors, faces = [], [], []
    for j, (center, radius, hue) in enumerate(((GROUND, .078, '392d20'),
                                             (.39 * head, .058, '805435'),
                                             (head, .041, '966d44'))):
        for i in range(5):
            trunk.append(center + radial(i * tau / 5 + .21 * j) * radius)
            colors.append(np.array(hexcol(hue)) * r(.72, 1.16))
            if j:
                a, b = 5 * j + i, 5 * j + (i+1) % 5
                faces.extend(((a-5, a, b-5), (a, b, b-5)))
    faces.extend(((10, 12, 11), (10, 13, 12), (10, 14, 13)))
    p.patch(trunk, colors, faces)
    for i in range(12):
        axis = radial(GOLDEN * i + r(-.23, .23))
        reach = r(.26, .42)
        height = r(-.14, .15) if dry else r(-.13, .32)
        peak = head + .48 * reach * axis + max(.10, height * .77) * UP
        p.blade(head, peak, head + reach * axis + height * UP,
                r(.027, .053), r(.69, 1.09), long=i % 3 != 0)


def croton(p, mini=False):
    """Bunches of broad cupped leaves fanning from a few short stems."""
    r = p.rand
    for i in range(4 if mini else 5):
        angle = GOLDEN * i + r(-.22, .22)
        node = r(.055, .15) * radial(angle) + UP * r(.065, .16)
        p.stem(GROUND, node, .020)
        for j in (-1, 0, 1):
            axis = radial(angle + r(.60, 1.03) * j)
            end = node + r(.16, .34) * axis + UP * (r(.14, .26) - .17 * abs(j))
            crown = node * .48 + end * .52 + r(.05, .10) * UP
            p.blade(node, crown, end, r(.069, .105), r(.74, 1.10), long=j == 0)
        p.leaflet(node, node - radial(angle) * .16 + UP * r(.11, .21), .052, r(.8, 1.02))


def scrub(p, fluffy=False):
    """Forked woody sprays with sparse pointed leaves, or fuller straw tufts."""
    r = p.rand
    for i in range(6):
        angle = GOLDEN * i + r(-.18, .18)
        radius = r(.09, .17) if fluffy else r(.12, .23)
        node = radial(angle) * radius + UP * r(.11, .23) if i else UP * .19
        p.stem(GROUND, node, .014)
        width = r(.049, .067) if fluffy else r(.029, .048)
        end = node + radial(angle) * r(.07, .18) + UP * r(.09, .18)
        crown = .48 * node + .52 * end + UP * r(.020, .055)
        p.blade(node, crown, end, width, r(.84, 1.08))
        for j in range(5):
            axis = radial(angle + GOLDEN * j)
            start = GROUND + (node - GROUND) * (.24 + .19 * j)
            end = start + axis * r(.12, .23) + UP * (r(.025, .15) + j*.019)
            p.leaflet(start, end, width, r(.70, 1.05))


PLANTS = {
    'green-pita': (pita, AGAVE, False),
    'green-pita-mini': (pita, AGAVE, True),
    'red-pita': (pita, RUST, False),
    'green-asterisk': (fern, SAGE, False),
    'green-asterisk-mini': (fern, SAGE, True),
    'brown-asterisk': (fern, BRONZE, False),
    'brown-asterisk-mini': (fern, BRONZE, True),
    'red-asterisk': (fern, COPPER, False),
    'garballo': (palm, MOSS, False),
    'garballo-mini-dry': (palm, BRONZE, True),
    'green-croton': (croton, MOSS, False),
    'red-croton': (croton, SCARLET, False),
    'green-bush-mini': (croton, LAUREL, True),
    'green-desert-bush': (scrub, SAGE, False),
    'red-desert-bush': (scrub, COPPER, False),
    'white-desert-bush': (scrub, ASH, False),
    'brown-fluff': (scrub, BRONZE, True),
    'brown-fluff-dry': (scrub, STRAW, True),
}


def build(name, out=None):
    shape, palette, variant = PLANTS[name]
    plant = Plant(name, palette)
    shape(plant, variant)
    mesh = plant.mesh()
    if out is None:
        return mesh
    path = out / (name + '.glb')
    write_plant(path, name, mesh, np.asarray(plant.uv)[plant.faces])
    return mesh


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=OUT)
    out = parser.parse_args().out
    out.mkdir(parents=True, exist_ok=True)
    for name in PLANTS:
        model = build(name, out)
        print(f'{name:<23} {model.tris:3} tris   {model.pos[..., 1].max():.2f} tiles high')


if __name__ == '__main__':
    main()
