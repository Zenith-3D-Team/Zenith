"""Generate the Placeholders pack's space platform deck with NumPy, SciPy and Pillow.

Run with python tools/model_art/orbital_deck.py. All distances are in final
texture pixels (64 per tile). The metalwork, wear and flanged service ducts
are generated on a torus. No game files or other input art are required.
"""
from pathlib import Path
import math
import sys

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter, map_coordinates


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "models" / "nature"))
import pack_file  # noqa: E402

PACK = pack_file.PLACEHOLDERS
TILE = "space-platform-foundation"
SIZE = 512
SS = 2
DEPTH = 0.035
RUNS = [
    [(45, 97), (96, 97), (136, 137), (136, 171)],
    [(267, 64), (289, 42), (368, 42)],
    [(362, 186), (362, 227), (396, 261)],
    [(192, 340), (192, 286), (225, 253), (255, 253)],
    [(443, 426), (506, 426), (551, 381)],
    [(288, 390), (316, 418), (316, 466)],
    [(18, 226), (18, 274), (53, 309), (89, 309)],
    [(418, 98), (452, 132), (452, 169), (477, 194)],
    [(182, 70), (245, 70), (245, 96), (282, 133)],
    [(113, 406), (138, 431), (138, 490), (114, 514)],
    [(231, 464), (256, 439), (256, 388), (223, 355)],
    [(393, 364), (429, 328), (482, 328)],
    [(298, 295), (298, 330), (333, 365)],
    [(362, 495), (415, 495), (447, 527)],
]


def manifest():
    return {
        "name": "Orbital Ground",
        "author": "Zenith contributors",
        "licence": "GPL-3.0",
        "homepage": "https://github.com/Zenith-3D-Team/Zenith",
        "credit": "Original procedural deck materials by Zenith contributors",
        "description": "Overlapping steel salvage plates, recessed copper conduits, grilles and bolted access covers.",
        "icon": TILE,
        "shading": "pbr",
        "tiles": {TILE: {
            "size": [8, 8], "roughness": 0.71, "specular": 0.22,
            "normal_strength": 1.1, "height_strength": 0.7,
            "prefer_pbr": True, "relief_depth": DEPTH,
        }},
    }


def sat(a):
    return np.clip(a, 0.0, 1.0)


def soften(a, width=0.65):
    t = sat(0.5 + a / width)
    return t * t * (3 - 2 * t)


def mix(a, b, t):
    return a + (b - a) * t


def cladding(maps, rng):
    """Lay shaped repair plates over an older, partially visible pressure hull.

    Neighbouring groups follow the same row of stringers. Angled plates stop
    at a cable run, others bridge the channel and conceal a length of pipe.
    All work is done offline. The game still draws one repeating material.
    """
    n = SIZE * SS
    layers = ((15, 26, 56), (23, 12, 35), (13, 10, 25))
    for layer, (count, low, high) in enumerate(layers):
        if layer == 1:
            for i, run in enumerate(RUNS):
                if i % 4 != 1:
                    conduit(maps, run, i % 4 == 0)
        elif layer == 2:
            # The last small riveted patches bridge just a few of the pipes.
            for run in RUNS[1::4]:
                conduit(maps, run, False)
        for i in rng.permutation(count * count):
            row, col = divmod(i, count)
            cx, cy = ((np.array([col, row]) + rng.uniform(.10, .90, 2)) * SIZE / count).astype(int)
            # Bias groups of plates to the two diagonals of a truss.
            direction = (cx // 79 + 3 * (cy // 83)) % 4
            if rng.random() < .66:
                direction = rng.integers(0, 8)
            a = direction * math.pi / 4 + rng.uniform(-.133, .133)
            w = rng.uniform(low, high) * .5
            h = max(3.6, w * rng.uniform(.31, 1.))
            k = np.arange(-math.ceil(w+h+2)*SS, math.ceil(w+h+2)*SS)
            idx = (slice(None), (cy*SS + k[:, None]) % n, (cx*SS + k) % n)
            base, value, warmth, grit = maps[idx]
            dx, dy = (k + .5) / SS, (k[:, None] + .5) / SS
            x = math.cos(a) * dx + math.sin(a) * dy
            y = math.cos(a) * dy - math.sin(a) * dx
            u, v = w - abs(x), h - abs(y)
            cut = rng.uniform(0., h*1.23, 4)**1.25 / h**.25
            chamfer = cut[(x > 0).astype(int) + 2*(y > 0).astype(int)]
            d = np.minimum(np.minimum(u, v), (u + v - chamfer) * .707107)
            if rng.random() < .29:
                d = np.minimum(d, np.maximum(w*.07 - x, h*.09 - y))
            cover, bevel = soften(d+.12), soften(d-.79, 1.77)
            joint = soften(d+1.23, 1.20) * (1.-cover)
            # Keep the iron oxide in the binding edge, away from wear marks.
            high_plane = (.45, .61, .73)[layer] + rng.uniform(-.11, .11)
            level = high_plane - .21 * (1.-bevel) + .046 * x/w
            tone = (59., 74., 81.)[layer] + rng.uniform(-16., 16.)
            # A burnished bevel over a dark weld, with scratches that turn
            # with the plate. Only the exposed band catches the hard glint.
            weld = soften(.71-abs(d-1.43))*soften(np.cos(2.83*x+.52*y)+.21)
            level += .083*weld
            metal = tone - 24. * (1.-bevel) + 23.*weld
            rough = rng.uniform(.56, .84) - .095*weld
            detail = rng.random()
            if detail < .066 and h > 7:
                grille = soften(np.minimum(.67*w-abs(x), .54*h-abs(y)))
                ribs = soften(np.cos(x * math.tau/3.35) - .05, 1.1)
                level -= grille * (.36-.23*ribs)
                metal = mix(metal, 15.+62.*ribs, grille)
                rough = mix(rough, .91-.46*ribs, grille)
            elif detail < .135:
                lip = soften(.84 - abs(y + h*.42)) * soften(w-abs(x)-3.)
                metal += 16.*lip
                level += .067*lip
            elif detail < .20 and h > 7:
                box = np.minimum(.65*w-abs(x), .60*h-abs(y))
                level -= .14*soften(.85-abs(box))
                metal -= 26.*soften(.85-abs(box))
            elif detail < .31 and h > 7.:
                # Recessed rotary latches with a machined collar, slotted
                # spindle and shallow radial tooling marks.
                r = np.hypot(x, y)
                seat = soften(5.4-r)
                collar = soften(1.04-abs(r-3.58))
                pin = soften(2.07-r)
                slot = soften(.63-abs(x*.8-y*.6))*pin
                level += .15*collar + .18*pin - .19*seat - .15*slot
                metal = mix(metal, 21.+72.*collar + 93.*pin - 76.*slot, seat)
                rough = mix(rough, .87-.39*collar-.48*pin+.3*slot, seat)
            elif detail > .72:
                # One or two inset fasteners on the shorter end of a repair.
                r = np.hypot(x+w*.5, y if h < 8 else np.abs(y)-.37*h)
                bolts = soften(1.63-r) - 1.52*soften(.80-r)
                level -= .12*bolts
                metal -= 46.*bolts
            # Earlier plates show through the gaps, with short contact shadows.
            base = mix(base*(1.-joint*.25), level, cover)
            value = mix(value*(1.-joint*.72), metal, cover)
            warmth = mix(warmth, rng.uniform(-4., 5.) + (2.-layer)*1.4 + 2.*(1.-bevel), cover)
            grit = mix(grit, rough, cover)
            maps[idx] = np.stack((base, value, warmth, grit))


def conduit(maps, points, pair):
    """Recessed bronze power lines with collars at both ends."""
    n = SIZE * SS
    for a, b in zip(points, points[1:]):
        x0, y0 = np.minimum(a, b) - 9
        x1, y1 = np.maximum(a, b) + 9
        rows, cols = np.arange(y0*SS, y1*SS), np.arange(x0*SS, x1*SS)
        idx = (slice(None), rows[:, None] % n, cols % n)
        level, value, warm, rough = maps[idx]
        x, y = (cols+.5)/SS - a[0], (rows[:, None]+.5)/SS - a[1]
        step = np.subtract(b, a)
        length = np.linalg.norm(step)
        ux, uy = step / length
        along, across = x*ux + y*uy, abs(y*ux - x*uy)
        end = np.minimum(along, length-along)
        dist = np.hypot(across, np.minimum(end, 0))
        trench = soften((5.45 if pair else 3.63) - dist)
        tube = np.sqrt(sat(1 - ((dist - (1.94 if pair else 0.)) / (1.25 if pair else 1.55))**2))
        strap = soften(1.26 - abs((along+8.) % 32 - 16.)) * trench
        level = mix(mix(level, .085+.49*tube, trench), .65, strap)
        value = mix(mix(value, 15.+77.*tube, trench), 74., strap)
        warm = mix(mix(warm, 1.+25.*tube, trench), 3., strap)
        rough = mix(mix(rough, .91-.39*tube, trench), .65, strap)
        maps[idx] = np.stack((level, value, warm, rough))
    for cx, cy in (points[0], points[-1]):
        k = np.arange(-10*SS,10*SS)
        idx = (slice(None), (cy*SS + k[:,None]) % n, (cx*SS + k) % n)
        level, value, warm, rough = maps[idx]
        x, y = abs(k+.5)/SS, abs(k[:,None]+.5)/SS
        d = np.maximum(np.maximum(x,y), (x+y)*.79)
        cap, top = soften(8.0-d), soften(6.1-d,1.7)
        socket = soften(1.6-np.hypot(x,y)) - 1.25*soften(.83-np.hypot(x,y))
        level = mix(level, .24+.54*top-.18*socket, cap)
        value = mix(value, 25.+60.*top-34.*socket, cap)
        warm = mix(warm, -2., cap)
        rough = mix(rough, .68, cap)
        maps[idx] = np.stack((level, value, warm, rough))


def material():
    rng = np.random.default_rng(429512)
    maps = np.empty((4, SIZE*SS, SIZE*SS), dtype="f")
    maps[:] = np.array([.26, 40., 3., .87])[:, None, None]
    cladding(maps, rng)
    level, value, warm, rough = maps
    y, x = (np.indices(level.shape, dtype="f") + 0.5) / SIZE / SS

    def noise(nx, ny=None):
        ny = ny or nx
        grid = rng.standard_normal((ny, nx), dtype="f")
        field = map_coordinates(grid, (y * ny, x * nx), order=3, mode="grid-wrap")
        return field / field.std()

    # Wear follows exposed edges, oxidation accumulates in scratched recesses.
    stain, scuff, grit = noise(14), noise(85), noise(408)
    scratches = sat(noise(84, 486) - 1.62) + sat(noise(472, 120) - 1.92)
    dirt = sat((0.65 * stain + 0.45 * scuff + 0.35 * grit - 0.78) * 1.2)
    edge = sat((level - gaussian_filter(level, 2.1 * SS, mode="wrap")) * 5)
    polish = sat(edge * (1 + 0.45 * grit + 0.5 * scuff) + 0.53 * scratches)
    patina = sat(dirt * (1.32 - level) + 0.08 * scuff)
    scale = sat(.81*scuff+.71*grit+.43*stain-1.12)*sat(.32+patina*2.)
    h = sat(level + 0.008 * scuff + 0.016 * grit - 0.061 * scratches - .049*scale)
    value += 29 * polish - 14 * dirt + 4.1 * stain + 4.2 * scuff + 3.8 * grit - 19.*scale
    warm += 7 * patina - 2.6 * polish + 1.1 * scuff + 12.*scale
    rough = sat(rough + 0.14 * dirt - 0.19 * polish + 0.047 * grit + .17*scale)

    def reduce(a):
        return a.reshape(SIZE, SS, SIZE, SS).mean(axis=(1, 3))

    rgb = [reduce(value + tint * warm) for tint in (0.97, 0.02, -0.73)]
    height = reduce(h)
    # Tangent +Y is north, while the PNG's rows grow south.
    z = gaussian_filter(height, 0.42, mode="wrap")
    nx = (np.roll(z, 1, 1) - np.roll(z, -1, 1)) * (DEPTH * 32)
    ny = (np.roll(z, -1, 0) - np.roll(z, 1, 0)) * (DEPTH * 32)
    normal = np.stack((nx, ny, np.ones_like(z)), axis=-1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    return {"": np.stack(rgb, axis=-1), "-normal": (normal + 1) * 127.5,
            "-height": height * 255, "-roughness": reduce(rough) * 255}


if __name__ == "__main__":
    (PACK / "tiles").mkdir(parents=True, exist_ok=True)
    for suffix, array in material().items():
        image = Image.fromarray(np.rint(np.clip(array, 0, 255)).astype("uint8"))
        image.save(PACK / "tiles" / (TILE + suffix + ".png"), optimize=True)
    pack_file.write(PACK, manifest())
