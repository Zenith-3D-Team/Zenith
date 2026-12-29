"""Original geological outcrops for Zenith. One tile per unit, +Y up, +Z south.

Run python tools/models/nature/surface_rocks.py to rebuild the existing variants
in Placeholders, Foundry and Nauvis. --out writes one set to a review folder.
Vulcanus's chimneys and rocks, Fulgora's big rock and Aquilo's icebergs have
tools of their own in tools/model_art: vulcanus_rocks.py, fulgora_rock.py and
gleba_aquilo_nature.py --icebergs.
NumPy, SciPy and Pillow only. No sprite data or game installation needed.
"""
import argparse
from functools import lru_cache
from math import cos, sin, tau
from pathlib import Path
from random import Random

import numpy as np

from nauvis_materials import _Tile, _step, relief_maps


ROOT = Path(__file__).resolve().parents[3]
NAUVIS = ("big-rock", "huge-rock", "big-sand-rock")
# Mesh width, height above ground and depth. Preserve the former visual bounds
# around the collision origin.
SHAPES = {
    "big-rock": (2.05, 1.35, 2.00), "huge-rock": (2.72, 2.40, 2.22),
    "big-sand-rock": (2.56, 1.35, 1.99),
    "iron-stromatolite": (1.55, 1.22, 1.32), "copper-stromatolite": (1.51, .84, 1.16),
}
FULGURITES = tuple(base + end for base in ("fulgurite", "fulgurite-small") for end in ("", "-1", "-2", "-3"))
NAMES = (*SHAPES, *FULGURITES)


@lru_cache(maxsize=3)
def texture(kind):
    """A shared, tileable PBR set per mineral. Vertex pigment supplies local colour."""
    tile = _Tile(256, 1447 + sum(map(ord, kind)))
    grain = tile.noise(108)
    coarse = tile.noise(6) + .54 * tile.noise(19) + .28 * tile.noise(42)
    grit = tile.noise(53) + .55 * grain
    x = tile.u + .016 * tile.noise(5) + .003 * grit
    z = tile.v + .024 * tile.noise(4) + .008 * tile.noise(13) + .002 * grit
    gap, face = tile.plates(6, 9, (x, z))
    joint = _step(.07, 0., gap) * _step(-.65, .95, coarse + .55 * grit)
    bevel = _step(.14, .01, gap)
    strata = tile.noise(5, 42, (x, z + face * .025)) + .32 * tile.noise(16, 96, (x, z))
    pits = _step(-1.62, -2.32, grain + .52 * grit)
    p = 195 + 10 * face + 9 * grit + 8 * coarse - 57 * joint - 14 * bevel
    h = .95 * face + .17 * grit + .37 * coarse - 1.33 * joint - .85 * bevel
    rough = .82 + .06 * grit + .06 * bevel
    if kind == "stroma":
        deposits = np.cos(tau * (z * 16 + .33 * coarse))
        p += 23 * deposits - 35 * pits
        h += .43 * deposits - .74 * pits
        rough -= .10 + .11 * deposits
    elif kind == "glass":
        p += 8 * strata - 42 * pits
        h += .25 * strata - 1.3 * pits
        rough -= .38 * _step(.1, 1.7, coarse)
    else:
        p += 12 * strata - 28 * pits
        h += .48 * strata - .78 * pits
    tint = np.stack((p + 3 * coarse, p, p - 4 * coarse), axis=2)
    return relief_maps(tint, h, rough, min_roughness=.23)


class Crag:
    """Loft a series of coherent fracture rings. Individual ribs follow the
    same fault from floor to crest, including overhangs and hollow interiors.
    """
    def __init__(self, name):
        self.rng = Random("zenith-geology/" + name)
        self.shells = []

    def stone(self, origin, radii, height, rings, n=8, yaw=0., lean=(0., 0.),
              slope=(.12, .06), fracture=.16, ridges=0., glow=(),
              bow=(0., 0.), weathering=.09):
        """Rings are (height fraction, radial fraction, sRGB pigment).
        An inward turn over the rim gives cavities a real wall and floor.
        """
        rand = self.rng.uniform
        a = np.array([yaw + tau * (i + rand(-.16, .16)) / n for i in range(n)])
        width = np.array([1 + rand(-fracture, fracture) + ridges * (-1)**i for i in range(n)])
        flaws = np.array([rand(-weathering, weathering) for _ in a])
        u, v = np.cos(a) * width, np.sin(a) * width
        dip = slope[0] * u + slope[1] * v + flaws
        ox, oy, oz = origin
        layer = []
        for level, radius, pigment in rings:
            scale = radius * np.array([1 + rand(-.035, .035) for _ in a])
            bend = 4. * level * (1. - level)
            pts = np.stack((ox + lean[0] * level + bow[0] * bend + u * scale * radii[0],
                            oy + height * (level + dip * level * .82),
                            oz + lean[1] * level + bow[1] * bend + v * scale * radii[1]), axis=1)
            layer.append((pts, np.frombuffer(bytes.fromhex(pigment), 'u1') / 255.))
        for j, ((lo, lc), (hi, hc)) in enumerate(zip(layer, layer[1:])):
            for i in range(n):
                t = rand(.94, 1.06)
                self.shells.append(((lo[i-1], hi[i-1], hi[i]), (lc*t, hc*t, hc*t), j in glow))
                self.shells.append(((lo[i-1], hi[i], lo[i]), (lc*t, hc*t, lc*t), j in glow))
        for k in (0, -1):
            ring, rgb = layer[k]
            centre = ring.mean(axis=0)
            for i in range(n):
                edge = (ring[i-1], ring[i]) if k == 0 else (ring[i], ring[i-1])
                self.shells.append(((centre, *edge), (rgb, rgb, rgb), k == -1 and -1 in glow))

    def talus(self, count, colour, size=.16, flatness=1.):
        rand = self.rng.uniform
        for i in range(count):
            a = (i + rand(-.35, .35)) * tau / count
            d, r = rand(.62, .96), size * rand(.33, 1.12)
            self.stone((cos(a)*d, 0., sin(a)*d), (r, r*rand(.52, .93)), flatness*r*rand(.51, 1.27),
                       [(0., .88, colour), (.6, 1., colour), (1., .52, colour)],
                       n=5, yaw=a, slope=(.34, .14))

    def finish(self, shape, kind):
        """`shape`: the width, height and depth it is brought to; None: as it was built."""
        pts, pigments, glow = (np.asarray(x) for x in zip(*self.shells))
        if shape:
            low, high = pts.min(axis=(0, 1)), pts.max(axis=(0, 1))
            width, height, depth = shape
            sink = .025 if kind == "glacier" else .055
            pts = (pts - low) * [width, height + sink, depth] / (high - low) - [width/2, sink, depth/2]
        face = np.cross(pts[:, 1] - pts[:, 0], pts[:, 2] - pts[:, 0])
        length = np.linalg.norm(face, axis=1)
        if np.min(length) < 1e-9:
            raise ValueError("collapsed face")
        face /= length[:, None]
        # Project along the dominant face normal. Matching neighbouring faces
        # share their UVs, while the strongest cleavage planes stay sharp.
        axis = np.argmax(abs(face), axis=1)[:, None]
        uv = np.stack((np.where(axis == 0, pts[:, :, 2], pts[:, :, 0]),
                       np.where(axis == 1, pts[:, :, 2], -pts[:, :, 1])), axis=2)
        uv *= .69 if kind in ("stroma", "sediment") else .46
        corners = {}
        for i, tri in enumerate(pts):
            for p in tri:
                corners.setdefault(tuple(p), []).append(i)
        surfaces = ([], [])
        for i, tri in enumerate(pts):
            vertices = []
            for j, p in enumerate(tri):
                adjacent = face[corners[tuple(p)]]
                weight = np.maximum(0., adjacent @ face[i] - .54)
                normal = np.sum(adjacent * weight[:, None], axis=0)
                normal /= np.linalg.norm(normal)
                ao = min(1., max(.6, .72 + p[1]*.75))
                vertices.append((p, normal, uv[i, j], pigments[i, j], ao, .5))
            surfaces[int(glow[i])].append(vertices)
        return surfaces


def sediment(m, name):
    # The beds break across a common dip. A second offset bench steps down
    # from the dominant headstone, with a trail of fallen chips at the toe.
    sand = name == "big-sand-rock"
    large = name == "huge-rock"
    core, bed, skin, crest = (("724932", "bf8e56", "e1b776", "f6d499") if sand else
                              ("5a4030", "8f6a4b", "b18b66", "d2b38a"))
    rand = m.rng.uniform
    beds = [(0., .92, core), (.18, 1., bed), (.39, .95, skin), (.44, .85, core),
            (.48, .97, bed), (.71, .90, skin), (.91, .78, skin), (1., .61, crest)]
    if sand:
        beds[5:6] = [(.65, .94, skin), (.69, .83, bed), (.72, .94, skin)]
    m.stone((-.21, 0., -.18), (.77, .62), 1., beds, 11, -.24, (.14, .08), (.17, -.21))
    for i, (x, z, r, h) in enumerate(((.46, -.25, .48, .79), (-.43, .43, .46, .56),
                                       (.18, .54, .36, .37), (.66, .26, .31, .28),
                                       (-.75, -.35, .27, .42))):
        levels = beds if i < 2 else beds[::2] + [beds[-1]]
        m.stone((x, 0., z), (r, .86*r), h, levels, 8, rand(-1., 1.), (.10, -.06),
                (rand(-.22, .33), -.28), .22)
    if large:
        m.stone((.13, 0., -.65), (.36, .34), .87, beds, 8, .22, (-.13, .08), (.26, .14))
    m.talus(20 if large else 14, skin, .18)


def stroma(m, name):
    iron = name.startswith("iron")
    ribs, crust, oxide, seam = (("4f4534", "7d8169", "a9a591", "607a89") if iron else
                               ("573b28", "b37339", "dfa963", "578576"))
    rand = m.rng.uniform
    for i in range(8):
        a = i * 2.4
        d = .29 * i**.5
        r = rand(.32, .48) * (1.-.49*d)
        h = 1. if not i else rand(.50, 1.06) * (1.-.55*d)
        # Scalloped growth terraces with mineral-rich bands at the lips.
        rings = [(0., .94, ribs), (.22, 1., crust), (.31, .78, ribs), (.38, .95, seam),
                 (.50, .94, oxide), (.61, .71, ribs), (.72, .96, crust), (.82, .83, oxide),
                 (.86, .67, seam), (.97, .56, crust), (1., .28, oxide)]
        m.stone((d*cos(a), 0., d*sin(a)), (r, r*.87), h, rings, 11, a,
                slope=(.035, -.044), weathering=.053)
    m.talus(9, crust)


def twig(m, line, radii, pigments, ends=(False, False), sides=7):
    """A knobbly tube of fused clay along a line with a bend at every point. A broken end shows its bright hollow core."""
    rand = m.rng.uniform
    count = 3 * (len(line) - 1) + 1
    points = [line[j // 3] + (line[min(len(line) - 1, j // 3 + 1)] - line[j // 3]) * (j % 3) / 3. for j in range(count)]
    widths, tones = [], []
    for j in range(count):
        share = j / (count - 1)
        width = radii[0] + (radii[1] - radii[0]) * share
        # Lumps where lightning burst out of the tube, a scale or two of crust between them.
        widths.append(width * (rand(1.12, 1.34) if j % 3 == 1 else rand(.80, 1.0)))
        tones.append(pigments(share, points[j][1]) * rand(.88, 1.10))
    rings = []
    side = np.array([1., .13, .21])
    for j in range(count):
        ahead = points[min(count-1, j+1)] - points[max(0, j-1)]
        ahead = ahead / np.linalg.norm(ahead)
        side = side - ahead * (side @ ahead)
        side = side / np.linalg.norm(side)
        up = np.cross(ahead, side)
        ring = []
        for k in range(sides):
            a = tau * (k + .5 * (j % 2)) / sides
            r = widths[j] * rand(.86, 1.14)
            ring.append(points[j] + ahead * rand(-.02, .02) + (side * cos(a) + up * sin(a)) * r)
        rings.append((np.array(ring), ahead))
    for j in range(count - 1):
        low, high = rings[j][0], rings[j+1][0]
        for k in range(sides):
            n = (k + 1) % sides
            first = ((low[k], low[n], high[k]), (low[n], high[n], high[k])) if not j % 2 else \
                    ((low[k], low[n], high[n]), (low[k], high[n], high[k]))
            for tri in first:
                m.shells.append((tri, tuple(tones[j] if any(p is q for q in low) else tones[j+1] for p in tri), False))
    pale, core = (np.frombuffer(bytes.fromhex(c), 'u1') / 255. for c in (BREAK, CORE))
    for end, broken in ((0, ends[0]), (count - 1, ends[1])):
        ring, ahead = rings[end]
        out = ahead if end else -ahead
        middle = ring.mean(axis=0)
        inner = middle + (ring - middle) * .56 - out * .05 * broken
        hollow = middle - out * .16 * broken
        for k in range(sides):
            n = (k + 1) % sides
            p, q = (k, n) if end else (n, k)
            if broken:
                m.shells.append(((ring[p], ring[q], inner[q]), (pale, pale, core), False))
                m.shells.append(((ring[p], inner[q], inner[p]), (pale, core, core), False))
                m.shells.append(((inner[p], inner[q], hollow), (core, core, core * .45), False))
            else:
                m.shells.append(((ring[p], ring[q], middle), (tones[end],) * 3, False))


def wander(m, start, goal, bend=.085, step=.25):
    """From one point to another with a kink about every quarter tile."""
    rand = m.rng.uniform
    start, goal = np.asarray(start, float), np.asarray(goal, float)
    count = max(2, round(np.linalg.norm(goal - start) / step))
    line = [start + (goal - start) * i / count for i in range(count + 1)]
    for i in range(1, count):
        line[i] = line[i] + np.array([rand(-bend, bend), rand(-.6*bend, .6*bend), rand(-bend, bend)])
    return line


# Fulgurites: crust near the ground, higher up, at a tip; a broken end's rim and its core. Measured on Factorio's
# pictures: mean 99, 65, 69, lit crust 150, 118, 124, cores 170, 50, 78.
CRUST = ("70474a", "a87c80", "cda7ab")
BREAK, CORE = "f0c4cc", "d4426a"
# Each shape: the knot its legs meet in (height), where the legs stand (direction in degrees, reach), the top (x, z off
# the knot), its side branches (share of the trunk's height, direction, length, rise), pieces lying by (x, z, direction, length).
TWIGS = {
    "fulgurite": (.86, ((200, .92), (262, .80), (318, .95), (20, .85), (110, .70)), (-.10, .10),
                  ((.30, 40, .52, -.10), (.55, 200, .30, .10)), ((.95, -.62, 30, .34),)),
    "fulgurite-1": (.62, ((190, 1.02), (245, .82), (300, .72), (345, .98), (80, .75)), (.24, -.05),
                    ((.32, 170, .40, .22), (.42, 350, .34, .14)), ()),
    "fulgurite-2": (.74, ((160, 1.05), (285, .88), (5, 1.0), (60, .62)), (-.22, .06),
                    ((.28, 150, .55, .28), (.24, 20, .44, .04), (.70, 60, .24, .16)), ((-.92, .62, 60, .40), (-1.0, -.30, 100, .16))),
    "fulgurite-3": (1.12, ((170, .82), (238, .78), (310, .86), (350, .72), (95, .66), (130, .84)), (.05, -.06),
                    ((.18, 330, .34, .06), (.45, 160, .22, .10)), ((.35, .95, 10, .16),)),
    "fulgurite-small": (0., (), (.34, -.16), ((.42, 200, .26, .18),), ((-.38, .10, 200, .34), (.02, .42, 60, .36), (.42, .22, 100, .20))),
    "fulgurite-small-1": (.46, ((215, .34), (330, .40)), (.10, .06), ((.36, 160, .24, .16),), ((.44, -.22, 60, .38), (-.42, -.10, 160, .28), (.10, .44, 95, .22))),
    "fulgurite-small-2": (0., (), (-.30, -.10), ((.30, 60, .34, .30),), ((.34, .24, 125, .40), (-.40, .26, 20, .18))),
    "fulgurite-small-3": (.40, ((250, .36), (20, .42)), (-.12, -.04), ((.40, 210, .30, .10),), ((-.40, .26, 5, .42), (.30, .40, 70, .20))),
}


def fulgurite(m, name):
    # Lightning melted these out of the sand: legs like roots that meet in a knot, a trunk broken off above it.
    small = "small" in name
    knot, legs, top, branches, pieces = TWIGS[name]
    rand = m.rng.uniform
    height = 1.2 if small else 2.2
    root, crust, tip = (np.frombuffer(bytes.fromhex(c), 'u1') / 255. for c in CRUST)

    def tones(share, y):
        t = min(1., max(0., y / height))
        return root + (crust - root) * min(1., t * 2.) + (tip - crust) * max(0., t * 2. - 1.)

    thick = .115 if small else .15
    heart = np.array([0., knot, 0.])
    for turn, reach in legs:
        a = tau * (turn + rand(-6., 6.)) / 360.
        foot = np.array([reach * cos(a), -.05, reach * sin(a)])
        line = wander(m, heart, foot)
        line[len(line) // 2] = line[len(line) // 2] + np.array([.06 * cos(a), .07, .06 * sin(a)])
        twig(m, line, (thick * .95, thick * rand(.58, .74)), tones)
        if not small and rand(0., 1.) < .7:  # a side shoot, broken short
            at = line[len(line) // 2]
            b = a + rand(.7, 1.2) * (1 if rand(0., 1.) < .5 else -1)
            twig(m, wander(m, at, at + np.array([.24 * cos(b), rand(-.02, .12), .24 * sin(b)]), .03, .12), (thick * .62, thick * .42), tones, (False, True), 6)
    end = np.array([top[0], height, top[1]])
    trunk = wander(m, heart if knot else (0., -.05, 0.), end, .07)
    twig(m, trunk, (thick * 1.18, thick * 1.02), tones, (False, True), 8)
    for share, turn, length, rise in branches:
        t = share * (len(trunk) - 1)
        i = min(len(trunk) - 2, int(t))
        at = trunk[i] + (trunk[i+1] - trunk[i]) * (t - i)
        a = tau * turn / 360.
        twig(m, wander(m, at, at + np.array([length * cos(a), rise + .10, length * sin(a)]), .05, .18), (thick * .92, thick * .74), tones, (False, True))
    for x, z, turn, length in pieces:
        a = tau * turn / 360.
        way = np.array([cos(a), 0., sin(a)]) * length / 2.
        lie = np.array([x, thick * .72, z])
        line = [lie - way, lie + np.array([rand(-.04, .04), rand(0., .04), rand(-.04, .04)]), lie + way]
        twig(m, line, (thick * rand(.72, .92), thick * rand(.72, .92)), tones, (True, True))


def build(asset, name):
    asset.doc["asset"]["generator"] = "Zenith / Surface Rocks"
    base = name
    m = Crag(base)
    if base in NAUVIS:
        kind = "sediment"
        sediment(m, base)
    elif "stromatolite" in base:
        kind = "stroma"
        stroma(m, base)
    else:
        kind = "glass"
        fulgurite(m, base)
    shell, glow = m.finish(SHAPES.get(base), kind)
    if not 0 < len(shell) + len(glow) <= 3000:
        raise ValueError(f"{name}: triangle budget exceeded")
    material = {"sediment": "nauvis-rock", "glass": "fulgurite"}.get(kind, kind)
    asset.surface(material, kind, shell, texture(kind))
    if glow:
        asset.doc["materials"].append(dict(asset.doc["materials"][0], name="lava_glow",
                                           emissiveFactor=[.88, .17, .022]))
        asset.geometry(glow)
    return len(shell) + len(glow)


def main():
    from build_nauvis import GLB

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("models", nargs="*")
    args = parser.parse_args()
    if unknown := set(args.models) - set(NAMES):
        parser.error("Unknown outcrop: " + ", ".join(sorted(unknown)))
    packs = [ROOT / "client/assets/models/packs/placeholders",
             ROOT / "model-packs/foundry"]
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
    for name in args.models or NAMES:
        asset = GLB(name)
        count = build(asset, name)
        paths = [p / (name + ".glb") for p in packs]
        paths = [args.out / (name + ".glb")] if args.out else [paths[0], *(p for p in paths[1:] if p.exists())]
        for path in paths:
            asset.write(path)
        print(f"{name:<30} {count:>4} triangles, {len(asset.primitives)} surfaces, {len(paths)} packs")


if __name__ == "__main__":
    main()
