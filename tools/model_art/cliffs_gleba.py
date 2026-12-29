"""Gleba's cliffs: a low, ragged edge of nearly black earth, hung with a tangle of ochre roots.

    python tools/model_art/cliffs_gleba.py [--out DIRECTORY] [--check]

Writes `cliff-gleba-<piece>.glb` (planet_cliffs.py: the pieces and what they share). The cliffs before these, olive shale
under a green top, stay as `cliff-gleba-<piece>-old.glb` (--cliff-pieces=old).

Measured from Factorio's sprites: the front is black earth, the back weathered grey, no moss anywhere. Roots come out of
the crest, hang down the front, cross each other and spread up to a tile out over the ground, some with pale ends. An end
of a cliff runs out into roots and crumbs.
"""
from __future__ import annotations

from math import atan2, cos, pi, sin

import planet_cliffs as kit

# Mean colours in even white light, after the sprites'.
EARTH = kit.skin("gleba_earth", "332a1e", clods=.75, fine=.45, contrast=.85, relief=1.2)
DARK = kit.skin("gleba_earth_dark", "1a1510", clods=.7, fine=.45, contrast=.8, relief=1.1)
FOOT = kit.skin("gleba_earth_foot", "352c1d", clods=.7, fine=.5, contrast=.5, relief=.8)
GREY = kit.skin("gleba_earth_grey", "37322a", folds=5, warp=.35, clods=.7, fine=.3, contrast=1., relief=1.2)
ROOT = kit.skin("gleba_root_old", "4a3319", rough=.86, folds=2, warp=.3, clods=.4, fine=.45, contrast=.7)
ROOT_LIGHT = kit.skin("gleba_root_young", "6e491d", rough=.84, folds=2, warp=.3, clods=.4, fine=.4, contrast=.6)
ROOT_DEEP = kit.skin("gleba_root_deep", "2f2112", rough=.9, folds=2, warp=.3, clods=.4, fine=.45, contrast=.7)
TIP = kit.skin("gleba_root_tip", "8c7850", rough=.8, clods=.5, fine=.4, contrast=.4)

PROFILE = (
    (-.84, .00), (-.73, .16), (-.60, .42), (-.47, .72), (-.34, .99), (-.21, 1.20), (-.07, 1.32),  # the back
    (.07, 1.36), (.22, 1.26),                                                                         # the crest, round
    (.36, 1.00), (.31, .78), (.53, .56), (.60, .30), (.82, .10), (1.16, .00),                         # the front
)
PAINT = (FOOT, EARTH, EARTH, GREY, GREY, GREY, EARTH, EARTH, DARK, DARK, EARTH, DARK, DARK, FOOT)
AS_GROUND = (1., .5) + (0.,) * 11 + (.5, 1.)
LAST = len(PROFILE) - 1


def build(piece):
    line, noise, rng = piece.line, piece.noise, piece.rng
    whole = line.whole

    def wear(s, k, r, z):
        high = z / 1.36
        r += (.14 * noise(s * 1.5, 1) + .07 * noise(s * 4.5, 2)) * high
        z += (.12 * noise(s * 1.6, 3) + .10 * noise(s * 4., 4)) * high
        # Clods stick out and hollows are washed in between them.
        if 0 < k < LAST:
            r += .11 * noise(s * 3.1, 10 + k) * (1. if k > 7 else .7)
            z += .08 * noise(s * 2.9, 30 + k) * min(1., high * 4.)
        else:
            r += .20 * noise(s * 2.4, 10 + k) + .08 * noise(s * 6., 12 + k)
        return r, z

    def paint(s, u):
        if 2. < u < 7. and noise(s * 1.9, 60 + int(u) // 2) > .1 + .3 * (u % 1. - .5):
            return EARTH if PAINT[int(u)] == GREY else GREY
        return PAINT[int(u)]

    piece.paint = paint
    piece.sweep(round(line.length * 6), wear, soft=.45, period=1.1)

    paints = lambda n, light, pale: [ROOT_DEEP] + [light if rng.random() < .5 else ROOT for _ in range(n)] + ([TIP, TIP] if pale else [light])

    def hanging(s, a, way, tiles, thick, sides, loose, light=ROOT_LIGHT, pale=False):
        """A root along the body from `s` and `a` tiles along its cross-section, `way` 0 straight down the front, bending
        to and fro as it goes; onto the ground beyond the foot, and in the air a little where it is `loose`."""
        step = .18 if thick > .028 else .22
        count = max(3, round(tiles / step))
        points, radii = [], []
        turn = rng.uniform(-.4, .4)
        for i in range(count + 1):
            t = i / count
            p, n = piece.on(s, _along(a))
            off = -.03 if i == 0 else thick * .55 + loose * abs(sin(3.3 * t * tiles + turn * 9.)) * sin(pi * t)
            points.append(kit.forge.add(p, kit.forge.mul(n, off)))
            radii.append(thick * (1. - .72 * t ** 1.3) * rng.uniform(.88, 1.1))
            turn = .72 * turn + rng.uniform(-.55, .55)
            way += turn * .8
            way *= .93
            # Turned back at a joint, where the next piece's roots go on.
            if (line.starts and s < .16 and sin(way) < 0.) or (line.ends and s > line.length - .16 and sin(way) > 0.):
                way = -.6 * way
            s += step * sin(way)
            a += step * cos(way)
        piece.tube(points, radii, paints(count - 1, light, pale), sides)
        return points

    def lying(x, y, way, tiles, thick, sides, light, pale):
        """A root on open ground from (x, y), `way` a direction seen from above."""
        count = max(3, round(tiles / .16))
        points, radii, turn = [], [], rng.uniform(-.4, .4)
        for i in range(count + 1):
            t = i / count
            points.append((x, y, thick * (.5 + 1.1 * abs(sin(4. * t + turn))) * (1. - .6 * t)))
            radii.append(thick * (1. - .75 * t) * rng.uniform(.9, 1.1))
            turn = .7 * turn + rng.uniform(-.6, .6)
            way += turn * .8
            x, y = x + .16 * cos(way), y + .16 * sin(way)
        piece.tube(points, radii, paints(count - 1, light, pale), sides)

    crest, foot = _run(7.), _run(LAST)
    share = line.length / 4.
    # Old thick roots: out of the back or the crest, over it, down the front and out on the ground.
    for i in range(round(14 * share)):
        s = (i + rng.uniform(.1, .9)) / round(14 * share) * line.length
        if whole(s) < .3:
            continue
        start = crest - rng.uniform(-.1, .75)
        points = hanging(s, start, rng.uniform(-.5, .5), foot - start + rng.uniform(.35, 1.15), rng.uniform(.030, .047), 4, .05,
                         pale=rng.random() < .25)
        # They fork where they reach the ground.
        if rng.random() < .8:
            x, y, _ = points[-3]
            (tx, ty) = line.at(min(line.length, max(0., s)))[1]
            lying(x, y, atan2(-tx, ty) + rng.uniform(-1.1, 1.1), rng.uniform(.35, .8), .022, 3, ROOT_LIGHT, rng.random() < .4)
    # Thin ones between them, all over the front, some down the back.
    for i in range(round(26 * share)):
        s = (i + rng.uniform(.0, 1.)) / round(26 * share) * line.length
        if whole(s) < .25:
            continue
        if rng.random() < .8:
            a = rng.uniform(crest - .3, foot - .5)
            hanging(s, a, rng.uniform(-1.1, 1.1), rng.uniform(.7, 1.5), rng.uniform(.016, .027), 3, .06, pale=rng.random() < .3)
        else:
            hanging(s, crest - rng.uniform(0., .4), pi + rng.uniform(-.7, .7), rng.uniform(.6, 1.2), rng.uniform(.016, .026), 3, .03)
    # And some that run along the cliff and tie the others together.
    for i in range(round(12 * share)):
        s = rng.uniform(.1, .9) * line.length
        if whole(s) < .4:
            continue
        side = rng.choice((-1., 1.))
        hanging(s, rng.uniform(crest + .1, foot + .1), side * rng.uniform(1.2, 1.7), rng.uniform(.7, 1.3), rng.uniform(.020, .034), 3, .07,
                light=ROOT_DEEP if rng.random() < .5 else ROOT_LIGHT)

    # Where the cliff runs out its last roots go on over the ground.
    if not (line.starts and line.ends):
        tip = line.length if line.starts else 0.
        ahead = 0. if line.starts else pi
        for i in range(17):
            back = rng.uniform(.1, 1.3)
            s = tip - back if line.starts else back
            x, y, _ = piece.lying(s, rng.uniform(-.5, .75) * (.3 + line.width(s)))
            lying(x, y, ahead + rng.uniform(-1.2, 1.2), rng.uniform(.7, 1.5), rng.uniform(.020, .038), 4 if i % 3 == 0 else 3,
                  ROOT_LIGHT, rng.random() < .35)

    # Crumbs of earth.
    for _ in range(round(line.length * 9)):
        s = piece.anywhere(beyond=.9)
        r = 1.05 * line.width(s) + .7 * rng.random() ** 1.5 if rng.random() < .6 else -.9 * line.width(s) - .7 * rng.random() ** 1.5
        if abs(r) < 1.85:
            piece.stone(piece.lying(s, r), .04 + .10 * rng.random() ** 2., (DARK, EARTH, EARTH if rng.random() < .7 else GREY), sides=4)


def _run(u):
    """Tiles along the cross-section from its back foot to `u`."""
    out = 0.
    for k, ((r0, z0), (r1, z1)) in enumerate(zip(PROFILE, PROFILE[1:])):
        out += ((r1 - r0) ** 2 + (z1 - z0) ** 2) ** .5 * min(1., max(0., u - k))
    return out


_RUNS = [_run(k) for k in range(LAST + 1)]


def _along(a):
    """The place on the cross-section `a` tiles along it, and as many tiles beyond its ends as are left over."""
    if a < 0.:
        return a
    for k in range(LAST):
        if a < _RUNS[k + 1]:
            return k + (a - _RUNS[k]) / (_RUNS[k + 1] - _RUNS[k])
    return LAST + a - _RUNS[-1]


FAMILY = kit.Family(prefix="cliff-gleba", profile=PROFILE, paint=PAINT, build=build, as_ground=AS_GROUND,
                    height=(1.3, 1.6), budget=5000, cap=DARK, seeds={"entrance": 1})


if __name__ == "__main__":
    kit.main(__doc__, {"cliff": FAMILY})
