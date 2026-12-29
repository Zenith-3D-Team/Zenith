"""Fulgora's cliffs: the low, crumbling pink rim of a plateau, level with the ground behind it.

    python tools/model_art/cliffs_fulgora.py [--out DIRECTORY] [--check]

Writes `cliff-fulgora-<piece>.glb` (planet_cliffs.py: the pieces and what they share). The cliffs before these, a wall 2.5
tiles high with a striped top, stay as `cliff-fulgora-<piece>-old.glb` (--cliff-pieces=old).

In Factorio the ground behind the rim is as high as the rim. Zenith's ground is flat, so the back is a short slope in
the dust's own colour, shaded as level ground: from above the rim's edge is all that shows. It is no wider than it has to
be (steeper than the sun stands, 50 degrees, it would lie in its own shadow), for on sand, rock or dunes that colour is
not the ground's. The front is steep and broken, with fallen plates and dust before it.
"""
from __future__ import annotations

from math import cos, sin, tau

import planet_cliffs as kit

# Mean colours in even white light, after the sprites': the dust ground is 5d3429 to 663c32.
GROUND = kit.skin("fulgora_rim_ground", "603629", clods=.6, fine=.5, contrast=.22, relief=.5)
CREST = kit.skin("fulgora_rim_crest", "9a625c", blocks=14, cracks="3a201d", clods=.4, fine=.3, contrast=.62)
CREST_PALE = kit.skin("fulgora_rim_pale", "a9716a", blocks=10, cracks="4a2a26", folds=3, warp=.4, clods=.35, fine=.3, contrast=.6)
CLAY = kit.skin("fulgora_rim_clay", "4e2f2c", folds=5, warp=.4, clods=.45, fine=.3, contrast=.85, relief=1.1)
DARK = kit.skin("fulgora_rim_dark", "281715", folds=4, warp=.5, clods=.45, fine=.3, contrast=.8)
PLATE = kit.skin("fulgora_rim_plate", "6d4240", folds=3, warp=.4, clods=.5, fine=.35, contrast=.7)

PROFILE = (
    (-1.31, .00), (-1.22, .10), (-1.02, .33), (-.80, .56), (-.57, .76), (-.33, .92),  # the back, the ground's colour
    (-.12, .99), (.11, .96),                                                           # the rim
    (.20, .74), (.13, .60), (.37, .43), (.31, .27), (.72, .10), (1.30, .00),            # the front
)
PAINT = (GROUND, GROUND, GROUND, GROUND, GROUND, CREST, CREST_PALE, CREST, DARK, CLAY, DARK, CLAY, GROUND)
AS_GROUND = (1., 1., .96, .94, .88, .5, .1, 0., 0., 0., 0., 0., .5, 1.)


def build(piece):
    line, noise, rng = piece.line, piece.noise, piece.rng
    whole = line.whole

    def wear(s, k, r, z):
        if k < 5:
            return r + .07 * noise(s * 2., 10 + k), z + .03 * noise(s * 1.7, 30 + k) * (k > 1)
        # Broken into blocks: the rim steps back and forth and up and down, sharply, a block about half a tile long.
        block = noise(round(s * 2.1 + .3 * noise(s, 4)) * 1.7, 1)
        if k <= 8:
            r += .12 * block + .06 * noise(s * 6., 2)
            z += (.07 * noise(round(s * 2.1 + .3 * noise(s, 4)) * 2.3, 3) + .04 * noise(s * 6., 5) - .02) * z
        elif k < 13:
            r += .10 * block + .10 * noise(s * 3.4, 10 + k)
            z += .06 * noise(s * 3., 30 + k) * min(1., z * 3.)
        else:
            r += .20 * noise(s * 2.2, 10 + k)
        return r, z

    def paint(s, u):
        # The rim crumbles away here and there: dust over it from behind, bare clay from below.
        if 5. < u < 6. and noise(s * 2.3, 60) > .25 + .6 * (6. - u - .5):
            return GROUND
        if 7. < u < 8. and noise(s * 2.6, 61) > .1:
            return CLAY
        return PAINT[int(u)]

    piece.paint = paint
    piece.sweep(round(line.length * 7), wear, soft=.25, period=1.0)

    # Slabs of the rim's own beds, standing out of the front.
    s = rng.uniform(.1, .3)
    while s < line.length - .1:
        if whole(s) > .45:
            for u, size in ((8.2, .20), (10.1, .24)):
                if rng.random() < .8:
                    p, n = piece.on(min(line.length, s + rng.uniform(-.12, .12)), u)
                    way = kit.forge.add(kit.forge.mul(n, .45), (rng.uniform(-.15, .15), rng.uniform(-.15, .15), 1.))
                    piece.plate(kit.forge.add(p, (0., 0., -.03)), way, (size * rng.uniform(.8, 1.3), size * rng.uniform(.6, 1.)),
                                rng.uniform(.06, .12), (CLAY, CREST if u < 9. else PLATE), sides=rng.choice((5, 6)))
        s += rng.uniform(.28, .5)

    # What fell: plates lying flat, shards on edge and small stones, thinning out over the dust.
    for _ in range(round(line.length * 12)):
        s = piece.anywhere(beyond=.7)
        x, y, z = piece.lying(s, .45 * line.width(s) + 1.35 * rng.random() ** 1.5)
        size = .07 + .19 * rng.random() ** 1.7
        tilt = rng.uniform(0., .5) if rng.random() < .8 else rng.uniform(.9, 1.4)
        a = rng.uniform(0., tau)
        piece.plate((x, y, z + .3 * size * sin(tilt)), (sin(tilt) * cos(a), sin(tilt) * sin(a), cos(tilt)), (size, size * rng.uniform(.55, .9)),
                    rng.uniform(.03, .07), (DARK if rng.random() < .5 else CLAY, PLATE if rng.random() < .65 else CREST), sides=rng.choice((4, 5)))
    for _ in range(round(line.length * 13)):
        s = piece.anywhere(beyond=.8)
        r = .5 * line.width(s) + 1.4 * rng.random() ** 1.4 if rng.random() < .72 else -.1 - 1.3 * line.width(s) * rng.random()
        size = .035 + .09 * rng.random() ** 2.
        piece.stone(piece.lying(s, r), size, (CLAY, DARK, PLATE if rng.random() < .5 else CREST), sides=4)


FAMILY = kit.Family(prefix="cliff-fulgora", profile=PROFILE, paint=PAINT, build=build, as_ground=AS_GROUND,
                    height=(.9, 1.1), budget=3000, cap=DARK)


if __name__ == "__main__":
    kit.main(__doc__, {"cliff": FAMILY})
