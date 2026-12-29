"""Fulgora's big rock (`big-fulgora-rock`), in three shapes.

    python tools/model_art/fulgora_rock.py [--out FOLDER] [names]

Factorio draws it as a worn block of red-brown stone, lumpy and pitted by the sand, dark red where it stands in its own
crumbs: 101, 61, 46 on average, its darkest tenth 31, 14, 13 and its brightest 175, 111, 85 (light included). Our own
shapes; nothing of a picture is in them. The client draws a model with the entity's name by itself, and `-1` and `-2`
beside it by where the rock stands (model_library.gd pick_variant).
"""
from __future__ import annotations

from math import cos, sin, tau
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from planet_stone import Stone, blend, block, boulder, command, cut, rgb, rough, step, turn  # noqa: E402

SIZE = (2.3, 1.25, 1.8)  # wide, high, deep; Factorio's box is that of big-sand-rock
DARK, STONE, PALE = rgb("5c3324"), rgb("8a5138"), rgb("a8694a")
FOOT, PIT = rgb((62, 31, 24)), rgb((40, 20, 16))

# Each shape's lumps: (where, x and z), (half its size: x, y, z), turn. The first is the block itself.
LUMPS = {
    "big-fulgora-rock": (((.06, -.04), (.88, .92, .72), .35), ((-.62, .20), (.58, .52, .54), 1.0), ((.66, -.16), (.50, .66, .52), 2.2),
                         ((.44, .42), (.48, .42, .42), .4), ((-.24, .50), (.46, .44, .40), 2.7), ((-.50, -.36), (.50, .60, .44), 1.7)),
    "big-fulgora-rock-1": (((-.34, -.08), (.72, .94, .70), .1), ((.36, .04), (.70, .72, .66), 1.3), ((.80, .20), (.42, .40, .42), 2.),
                           ((-.76, .28), (.44, .42, .42), .8), ((.04, .46), (.50, .48, .40), 2.4)),
    "big-fulgora-rock-2": (((.06, -.06), (1.0, .70, .72), -.3), ((-.48, .06), (.60, .84, .56), .9), ((.70, .24), (.50, .46, .46), 1.9),
                           ((.10, .46), (.54, .44, .40), .2), ((-.84, .30), (.36, .34, .34), 2.6), ((.56, -.36), (.48, .58, .42), 1.2),
                           ((-.34, -.44), (.46, .52, .38), .5)),
}


def build(name):
    stone = Stone(name, crease=.58, density=.6)
    rng = stone.rng
    for i, ((x, z), size, yaw) in enumerate(LUMPS[name]):
        size = np.array(size)
        points, faces = boulder(rng, 18 if i == 0 else 13, size, .8, 5 if i == 0 else 3)
        # A flat worn top and a broken side or two.
        points = cut(points, [((rng.uniform(-.25, .25), 1., rng.uniform(-.25, .25)), size[1] * rng.uniform(.66, .78))]
                     + [((cos(b), rng.uniform(0., .3), sin(b)), size[0] * rng.uniform(.70, .86)) for b in rng.uniform(0, tau, 2)])
        seed = int(rng.integers(1 << 20))
        out = points / np.linalg.norm(points, axis=1)[:, None]
        points = points + out * (.095 * rough(points, seed, 3.2) + .045 * rough(points, seed + 3, 8., 2))[:, None]
        # The sand has worn a band all round it, a hand over the ground.
        waist = np.exp(-((points[:, 1] + size[1] * .30) / .10) ** 2)
        points = points - out * (1, 0, 1) * (.075 * waist)[:, None]
        hollow = np.zeros(len(points))
        for k in rng.choice(len(points), 14 if i == 0 else 6, replace=False):
            near = np.exp(-(np.linalg.norm(points - points[k], axis=1) / .085) ** 2)
            points = points - out * (.085 * near)[:, None]
            hollow = np.maximum(hollow, near)
        points = turn(points, yaw, rng.uniform(-.12, .12), rng.uniform(-.12, .12)) + (x, size[1] * .16, z)
        grit = rough(points, seed + 7, 5.)
        colour = blend(np.broadcast_to(FOOT, points.shape), DARK, step(-.02, .20, points[:, 1] + .06 * grit))
        colour = blend(colour, STONE, step(.10, .52, points[:, 1] + .12 * grit))
        colour = blend(colour, PALE, step(-.1, .6, rough(points, seed + 9, 2.2)) * step(.35, .9, points[:, 1]))
        colour = blend(colour, PIT, .8 * hollow)
        stone.add((points, faces), np.clip(colour * (1 + .12 * grit)[:, None], 0., 1.), "mesa")
    for i in range(26):  # the skirt of crumbs
        a = (i + rng.uniform(-.4, .4)) * tau / 26
        r = rng.uniform(.05, .13)
        points, faces = block(rng, 9, np.array((1.2, .8, 1.)) * r)
        away = rng.uniform(.90, 1.10)
        points = turn(points, a) + (1.10 * away * cos(a), r * .1, .84 * away * sin(a))
        stone.add((points, faces), blend(np.broadcast_to(FOOT, points.shape), DARK, step(-r, r, points[:, 1])) * rng.uniform(.85, 1.2), "mesa")
    stone.drop_below(.004)
    stone.fit(*SIZE)
    return stone


BUILDERS = {name: (lambda name=name: build(name)) for name in LUMPS}

if __name__ == "__main__":
    command(__doc__, BUILDERS)
