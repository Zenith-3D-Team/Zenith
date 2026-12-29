"""Vulcanus' cliffs and its craters' walls, as low, dark and jagged as Factorio's.

    python tools/model_art/cliffs_vulcanus.py [--family cliff|crater] [--out DIRECTORY] [--check]

Writes `cliff-vulcanus-<piece>.glb` and `crater-cliff-sides.glb`, `-ne`, `-e`, `-nw` (planet_cliffs.py: the pieces and what
they share). The cliffs before these stay as `cliff-vulcanus-<piece>-old.glb` (--cliff-pieces=old).

Measured from Factorio's sprites: a cliff is a ridge with steep, folded sides like rope lava, as dark as the ash it
stands on; only its crest, about half a tile, catches the light, and small black stones lie on both sides. A crater's
wall is a higher, warmer ridge of separate peaks with ribs down its sides instead of folds, light on the peaks only. It
is made of eight parts round a ring, of which the game leaves some out (planet_cliffs.py RING_PARTS): the northern one
(`sides`), the next two clockwise and the one before it; model_library.gd CRATER_PARTS turns them round for the others.
"""
from __future__ import annotations

from math import sin

import planet_cliffs as kit

# Mean colours in even white light, after the sprites': the ash ground beside them is 2f2e2e.
ROCK = kit.skin("vulcanus_rope", "302b28", folds=9, warp=.55, clods=.22, fine=.2, contrast=1.1, relief=1.2)
CLEFT = kit.skin("vulcanus_rope_dark", "1a1716", folds=8, warp=.6, clods=.25, fine=.25, contrast=1., relief=1.1)
CREST = kit.skin("vulcanus_rope_crest", "7a6c61", folds=9, warp=.6, clods=.25, fine=.2, contrast=1.1, relief=1.2)
UPPER = kit.skin("vulcanus_rope_upper", "4a413b", folds=9, warp=.55, clods=.22, fine=.2, contrast=1.15, relief=1.2)
LOOSE = kit.skin("vulcanus_loose", "201d1c", clods=.6, fine=.45, contrast=.7)

WALL = kit.skin("crater_wall", "312a26", ribs=4, warp=.14, clods=.8, fine=.45, contrast=1., relief=1.2)
SHADE = kit.skin("crater_shade", "1b1816", ribs=4, warp=.16, clods=.75, fine=.45, contrast=.9)
LIT = kit.skin("crater_lit", "52453b", ribs=4, warp=.14, clods=.8, fine=.45, contrast=1.05, relief=1.2)
BROW = kit.skin("crater_brow", "75665a", ribs=4, warp=.16, clods=.85, fine=.45, contrast=.95, relief=1.1)
RUBBLE = kit.skin("crater_rubble", "24201e", clods=.6, fine=.45, contrast=.7)


# --- The cliffs -----------------------------------------------------------------------------------------------------

CLIFF_PROFILE = (
    (-1.15, .00), (-.90, .11), (-.69, .25), (-.49, .45), (-.32, .70), (-.17, .94),  # the back
    (-.05, 1.10), (.04, 1.15), (.12, 1.07),                                          # the crest, lit
    (.30, .86), (.24, .71), (.52, .50), (.46, .36), (.80, .14), (1.25, .00),         # the front, cut under twice
)
CLIFF_PAINT = (LOOSE, ROCK, CLEFT, ROCK, ROCK, UPPER, CREST, CREST, UPPER, CLEFT, ROCK, CLEFT, CLEFT, LOOSE)


def build_cliff(piece):
    line, noise, rng = piece.line, piece.noise, piece.rng

    def wear(s, k, r, z):
        high = z / 1.15
        # The ridge wanders and its height with it; the sides bulge in lobes, a tile or less apart.
        r += (.18 * noise(s * 1.4, 1) + .05 * noise(s * 5., 5)) * high
        z += (.17 * noise(s * 1.8, 2) + .08 * noise(s * 5., 3)) * high
        side = 1. if k >= 7 else -1.
        lobe = abs(noise(s * 1.5 + (3. if side > 0 else 0.), 4)) - .3
        r += side * .26 * lobe * 4. * high * (1. - high)
        if 0 < k < 14:
            r += .06 * noise(s * 3.2, 10 + k)
            z += .05 * noise(s * 3., 30 + k) * min(1., high * 4.)
        else:
            r += .20 * noise(s * 2.8, 10 + k)
        return r, z

    def paint(s, u):
        if int(u) in (3, 4, 10) and noise(s * 1.7, 60 + int(u)) > .15 + .5 * (u % 1. - .5):
            return UPPER
        return CLIFF_PAINT[int(u)]

    piece.paint = paint
    piece.sweep(round(line.length * 7), wear, soft=.55, period=1.05)
    whole = line.whole

    # Folds hang down both sides in arcs, one under the other, the uppermost ones light.
    def folds(low, high, across, each):
        s = rng.uniform(.05, .3)
        while s < line.length - .1:
            half = rng.uniform(.28, .50)
            if whole(s) > .35:
                sag = rng.uniform(.5, 1.2) * (1. if high > low else -1.)
                lean = rng.uniform(-.25, .25)
                for j in range(each):
                    u = low + (high - low) * (j + rng.uniform(.1, .7)) / each
                    wide = half * rng.uniform(.75, 1.1)
                    spots = []
                    for i in range(6):
                        t = i / 2.5 - 1.
                        spots.append((s + lean * j * .3 + wide * t, min(13.6, max(.4, u + sag * (.6 - t * t) + .25 * sin(5. * t + 3. * j)))))
                    if all(line.starts * .05 < a < line.length - .05 * line.ends for a, _ in spots):
                        piece.fold(spots, rng.uniform(.04, .07), rng.uniform(.018, .034), across(j, u))
            s += half * rng.uniform(.85, 1.25)

    folds(5.6, 1.6, lambda j, u: CREST if j == 0 and rng.random() < .4 else UPPER, 3)
    folds(8.3, 12.4, lambda j, u: UPPER if j < 2 else ROCK, 3)

    # Loose black stones along both feet, thinner the further out, and where the cliff runs out.
    for foot, side in ((-1.0, -1.), (1.05, 1.)):
        for _ in range(round(line.length * 9)):
            s = piece.anywhere(beyond=.8)
            r = foot * line.width(s) + side * (rng.uniform(-.25, .25) + .6 * rng.random() ** 2)
            size = .05 + .15 * rng.random() ** 2.2
            if abs(r) < 1.85:
                piece.stone(piece.lying(s, r), size, (LOOSE, CLEFT, ROCK if rng.random() < .4 else LOOSE), sides=rng.choice((4, 5, 5)))


CLIFFS = kit.Family(prefix="cliff-vulcanus", profile=CLIFF_PROFILE, paint=CLIFF_PAINT, build=build_cliff,
                    height=(1.05, 1.45), budget=3000, cap=CLEFT)


# --- The craters' walls ---------------------------------------------------------------------------------------------

CRATER_PROFILE = (
    (-1.38, .00), (-1.16, .16), (-.98, .40), (-.74, .62), (-.55, .93), (-.32, 1.14),  # outside, steep and rough
    (-.13, 1.36), (.02, 1.44), (.17, 1.30),                                            # the crest, narrow
    (.32, 1.02), (.50, .74), (.74, .50), (1.00, .27), (1.28, .10), (1.56, .00),        # inside
)
CRATER_PAINT = (RUBBLE, SHADE, SHADE, WALL, WALL, LIT, LIT, LIT, LIT, WALL, WALL, SHADE, SHADE, RUBBLE)
CREST_AT = 1.44


def build_crater(piece):
    line, noise, rng = piece.line, piece.noise, piece.rng

    def peak(s):
        """How far the crest stands over or under its usual height: a summit every two tiles or so, and teeth on it."""
        return .52 * noise(s * .62, 2) + .20 * noise(s * 1.7, 3) + .10 * noise(s * 4.6, 9)

    def rib(s, u):
        """1 on a rib, -1 in the furrow beside it; they run down both sides, bent a little, about three to two tiles."""
        side = 6 if u > 7. else 7
        return 1. - 3.2 * abs(noise(s * 1.55 + .5 * noise(s * .7, 5) + .05 * u, side))

    def wear(s, k, r, z):
        high = z / CREST_AT
        r += (.34 * noise(s * .75, 1) + .13 * noise(s * 2.3, 8)) * high
        z += peak(s) * high ** 1.6
        # Ribs stand out of both sides, most of all halfway up, and each crumbles into ledges of its own.
        out = (1. if k > 7 else -1.) * rib(s, k) * 4. * high * (1. - high)
        r += .20 * out
        z += .13 * abs(out) * (1. if rib(s, k) > 0. else -1.)
        if k in (0, 14):
            r += .26 * noise(s * 1.9, 10 + k)
        else:
            r += .10 * noise(s * 3.6, 10 + k)
            z += .09 * noise(s * 3.3, 30 + k) * min(1., 3. * high)
        return r, z

    def paint(s, u):
        # Only the summits are light, and from them the ribs, less and less far down; between them the crest is as dark
        # as the rest.
        down = abs(u - 7.)
        light = peak(s) + .30 * noise(s * 3.1, 60) - .30 * down + .22 * rib(s, u) * (down > 1.) - 2. * max(0., .55 - line.whole(s))
        if light > .10:
            return BROW
        if light > -.38 and 2. < u < 12.:
            return LIT
        paint = CRATER_PAINT[int(u)]
        return WALL if paint == LIT and light < -.55 else SHADE if paint == WALL and rib(s, u) < -.25 else paint

    piece.paint = paint
    piece.sweep(round(line.length * 5.4), wear, soft=.5, period=1.15)

    # Broken rock lies along both feet, most of it outside, and where the part runs out.
    def rubble(s, r, size):
        piece.stone(piece.lying(s, r), size, (RUBBLE, SHADE, RUBBLE if rng.random() < .55 else WALL), sides=rng.choice((4, 5, 5)))

    for foot, side, many in ((-1.35, -1., 3.2), (1.45, 1., 1.9)):
        for _ in range(round(line.length * many)):
            s = piece.anywhere(beyond=.3)
            rubble(s, foot * line.width(s) + side * (rng.uniform(-.35, .1) + 1.1 * rng.random() ** 1.8), .07 + .24 * rng.random() ** 1.8)
    for tip in (0., line.length):
        for _ in range(7):
            s = tip + (1. if tip == 0. else -1.) * (-.7 + 2.2 * rng.random())
            rubble(s, rng.gauss(0., .55), .12 + .24 * rng.random() ** 1.4)


CRATERS = kit.Family(prefix="crater-cliff", profile=CRATER_PROFILE, paint=CRATER_PAINT, build=build_crater,
                     height=(1.55, 2.2), budget=3000, cap=SHADE, pieces=tuple(kit.RING_PARTS))

FAMILIES = {"cliff": CLIFFS, "crater": CRATERS}


if __name__ == "__main__":
    kit.main(__doc__, FAMILIES)
