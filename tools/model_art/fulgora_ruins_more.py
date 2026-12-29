"""Fulgora's smaller ruins and the wreck in its oil, from the clay kit in fulgora_ruins.py.

Our own shapes after Factorio's kinds, saved ground-centred with -Z north; `<name>-1.glb`, `-2`... are more shapes of a
kind, and the client gives each ruin on the map one of them by its place. A field has many small ones: at most 1,500
triangles each.

  fulgoran-ruin-big      the fan-topped dome on its clay foot; -1 the arch; -2 the hood with the tall window
  fulgoran-ruin-medium   the broken crown; -1 the two pots; -2 a fallen dome; -3 the leaning turret; -4 the still
  fulgoran-ruin-small    a hut's corner; -1 a domed kiln; -2 a stack; -3 fallen blocks; -4 a chimney; -5 a plinth with its pipe
  fulgoran-ruin-tiny     bricks, lumps, a pipe, a barrel, a shard with a tap, a curved row; decoratives, so in decoratives/
  fulgora-sunk-ruin-big  a curved length of carved wall with an iron rim, sunk in the oil

  python tools/model_art/fulgora_ruins_more.py <out dir>
"""
from math import atan2, cos, hypot, pi, radians, sin, tau
from pathlib import Path
import random

import fulgora_ruins as kit
from fulgora_ruins import (PIT_FLOOR, WORN, Shell, _capsule, _disc, _dome, _drum_scrap, _fan, _limb, _pebble, _plate, _porthole, _profile,
                           _round, _rubble, _tube, _verify_model)
from forge import Y, Z, add, mul, rotate, unit

PACK = kit.PACK

BUDGETS = {"fulgoran-ruin-small": 1500}
DECOR_BUDGET = 250  # a decorative's, as tools/models/check.py has it
METAL = ("ruin_green", "ruin_pink", "ruin_green")


# ---------------------------------------------------------------------------
# fulgoran-ruin-big (box 3.54 x 2.98), three shapes
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_big(profile="zenith"):
    """A round clay foot of big stones under a green dome with a fan on top."""
    rng = random.Random(31001)
    m = kit.ClayModel("fulgoran-ruin-big")
    b = m.body
    foot = Shell(_round((0, 0, 0), _profile([(1.62, 0.0), (1.56, .50), (1.35, 1.12), (1.18, 1.40)]), squash=.90), 9, 4, rng, jitter=.34)
    foot.draw(b, WORN, puff=.09, groove=.06)
    _disc(b, "ruin_void", foot.ring(4), rng)
    dome = Shell(_round((0, 0, 1.28), lambda v: (1.23 * cos(radians(-14 + 84 * v)), .22 + .98 * sin(radians(-14 + 84 * v))), squash=.93), 7, 5, rng, jitter=.16)
    dome.draw(b, ("ruin_green", "ruin_green", "ruin_pink"), puff=.035, groove=.035)
    _fan(b, (0, 0, 2.44), Z, .39, rng, blades=11)
    for k in range(14):  # rust run down over the stones under its edge
        a = tau * (k + rng.uniform(-.2, .2)) / 14
        q = (1.21 * cos(a), 1.12 * sin(a))
        _tube(b, "ruin_dark", [(*q, 1.38), (q[0] * 1.03, q[1] * 1.03, 1.27), (q[0] * 1.07, q[1] * 1.07, 1.27 - rng.uniform(.10, .34))], .055, n=4, steps=2, tip=.5)
    way = unit((.42, -1.0, .10))
    _porthole(b, add((0, 0, 1.60), mul((way[0], way[1] * .93, way[2]), 1.19)), way, .17, rng, n=10)
    _drum_scrap(b, add((0, 0, 1.60), mul(way, 1.23)), .13, .16, way, "ruin_pipe", rng, hole=True)
    _rubble(b, [(-1.5, -.9, .4, 3, .20), (1.3, -1.2, .4, 3, .18)], rng)
    return m


def build_fulgoran_ruin_big_1(profile="zenith"):
    """An arch: one thick limb of clay from foot to foot, a grey pipe up its east side."""
    rng = random.Random(31101)
    m = kit.ClayModel("fulgoran-ruin-big-1")
    b = m.body
    line = [(-1.32, .22, 0.0), (-1.30, .20, 1.05), (-.72, .10, 1.92), (.15, -.05, 2.02), (.86, -.22, 1.75), (1.10, -.32, .85), (1.10, -.36, 0.0)]
    arch = Shell(_limb(line, lambda v: (.46 + .16 * abs(2 * v - 1) ** 2, .44 + .10 * v), side=Y), 5, 13, rng, jitter=.34)
    arch.draw(b, WORN, puff=.06, groove=.045)
    knob = Shell(_round((.92, -.12, 1.72), lambda v: (.50 * cos(pi * (v - .5) * .96), .42 + .52 * sin(pi * (v - .5) * .96))), 5, 5, rng, jitter=.34)
    knob.draw(b, ("ruin_sun", "ruin_core", "ruin_a"), puff=.06)
    for x, y, z, s in ((-1.05, .35, 2.02, .52), (-.30, .10, 2.42, .46), (.28, .02, 2.42, .40), (-1.62, .10, 1.55, .40)):
        _pebble(b, rng.choice(WORN), (x, y, z), (s * 1.3, s, s * .7), rng, (.2, -.2, rng.uniform(0, 1)))
    _tube(b, "ruin_pipe", [(1.32, -.92, .30), (1.40, -.92, .95), (1.30, -.90, 1.35), (1.72, -.95, 1.85), (1.92, -.92, 2.15)], .11, n=7, mouth=True)
    _tube(b, "ruin_dark", [(1.32, -.92, .02), (1.32, -.92, .42)], .15, n=7)
    _drum_scrap(b, (-1.42, -.72, .22), .20, .62, (1.0, -.12, .12), "ruin_green", rng, hole=True)
    _drum_scrap(b, (-.35, .42, .30), .30, .40, (.3, -1.0, .2), "ruin_dark", rng, hole=True)
    _rubble(b, [(-.15, .2, .7, 9, .30), (.72, -.82, .35, 14, .15), (-.7, -.85, .35, 7, .16)], rng)
    return m


def build_fulgoran_ruin_big_2(profile="zenith"):
    """A hood of smooth clay slabs round a tall framed opening, torn metal behind it."""
    rng = random.Random(31201)
    m = kit.ClayModel("fulgoran-ruin-big-2")
    b = m.body

    def hood(u, v):
        a = (360.0 * u - 246.0 + 180.0) % 360.0 - 180.0  # from the opening's middle
        return (a / 37.0) ** 2 + (max(0.0, v - .40) / .38) ** 2 > 1.0 and not (20.0 < 360.0 * u < 72.0 and v < .55 + .2 * sin(30.0 * u))

    shell = Shell(_round((.10, .10, 0.0), lambda v: (1.62 * cos(radians(88 * max(0.0, v) ** 1.25)), 2.05 * sin(radians(88 * v))), squash=.80), 12, 8, rng, jitter=.26, merge=.3)
    shell.draw(b, WORN, keep=hood, wall=.26, puff=.045, groove=.035, inner="ruin_inner", rim="ruin_core")
    c, s = cos(radians(246)), sin(radians(246))
    _tube(b, "ruin_dark", [(.10 + 1.50 * c - .86, .10 + 1.18 * s + .40, .02), (.10 + 1.34 * c - .70, .10 + 1.06 * s + .32, .85), (.10 + .72 * c - .30, .10 + .55 * s + .12, 1.60),
                           (.10 + .66 * c + .22, .10 + .52 * s - .10, 1.62), (.10 + 1.34 * c + .74, .10 + 1.06 * s - .30, .85), (.10 + 1.50 * c + .88, .10 + 1.18 * s - .36, .02)],
          .075, n=6, steps=5)
    _disc(b, "ruin_deep", [(.10 + 1.45 * cos(tau * k / 14), .10 + 1.15 * sin(tau * k / 14), PIT_FLOOR) for k in range(14)], rng)
    for x, y, h, lean in ((-.42, -.35, .95, .02), (-.12, -.25, 1.20, .05), (.12, -.45, .80, -.06), (-.30, .25, 1.10, .10)):
        _tube(b, rng.choice(("ruin_pipe", "ruin_dark")), [(x, y, .05), (x + lean, y, .6 * h), (x + 2 * lean, y + .06, h)], .055, n=5, mouth=True)
    for x, z in ((-1.55, .72), (-1.42, .32), (1.55, .95), (1.62, 1.25)):
        t = 1.0 if x > 0 else -1.0
        _tube(b, "ruin_dark", [(x - t * .5, -.05, z - .05), (x + t * .32, -.18, z + .10)], .06, n=5, mouth=True)
    _tube(b, "ruin_dark", [(1.92, .05, .02), (1.92, .02, 1.55)], .08, n=5)
    _tube(b, "ruin_pipe", [(.42, -1.45, .10), (.72, -1.40, .24), (1.05, -1.22, .12)], .14, n=7, mouth=True, foot=True)
    _rubble(b, [(-1.25, -.72, .45, 5, .26), (-.2, -.5, .5, 7, .20), (1.35, -.75, .3, 4, .20)], rng)
    return m


# ---------------------------------------------------------------------------
# fulgoran-ruin-medium (box 2.42 x 1.72), five shapes
# ---------------------------------------------------------------------------

def build_fulgoran_ruin_medium(profile="zenith"):
    """The broken crown: a ring of round stones, its top gone in steps."""
    rng = random.Random(32001)
    m = kit.ClayModel("fulgoran-ruin-medium")
    b = m.body
    ring = Shell(_round((0, 0, 0), _profile([(1.02, 0.0), (.97, .40), (.94, 1.18)]), squash=.80), 9, 5, rng, jitter=.36)
    ring.draw(b, WORN, wall=.30, puff=.08, groove=.05, inner="ruin_deep", rim="ruin_core",
              keep=lambda u, v: v < .62 + .16 * sin(tau * 3 * u + 1.2) + .14 * sin(tau * u + .6))
    _disc(b, "ruin_void", [(.78 * cos(tau * k / 12), .62 * sin(tau * k / 12), PIT_FLOOR) for k in range(12)], rng)
    for a, z, s in ((200, .86, .36), (62, .92, .40), (300, .74, .30), (140, .88, .32)):
        t = radians(a)
        _pebble(b, "ruin_sun", (.82 * cos(t), .66 * sin(t), z), (s, s * .85, s), rng, (0, 0, t))
    _rubble(b, [(.92, -.70, .3, 4, .18), (-.98, -.5, .3, 4, .20)], rng)
    return m


def build_fulgoran_ruin_medium_1(profile="zenith"):
    """Two clay pots grown together, the big one's rim broken."""
    rng = random.Random(32101)
    m = kit.ClayModel("fulgoran-ruin-medium-1")
    b = m.body
    big = Shell(_round((-.30, .02, 0.0), _profile([(.86, 0.0), (.95, .22), (.90, .50), (.66, .78), (.57, .84)]), squash=.82), 8, 5, rng, jitter=.22, merge=.3)
    big.draw(b, ("ruin_a", "ruin_core", "ruin_b"), wall=.20, puff=.04, groove=.035, inner="ruin_deep", rim="ruin_sun", keep=lambda u, v: v < .86 or u < .44 or u > .62)
    _disc(b, "ruin_void", [(-.30 + .74 * cos(tau * k / 12), .02 + .60 * sin(tau * k / 12), .20) for k in range(12)], rng)
    small = Shell(_round((.78, .16, 0.0), _profile([(.56, 0.0), (.53, .42), (.40, .64), (.46, .80), (.41, .95)]), squash=.92), 6, 6, rng, jitter=.18, merge=.25)
    small.draw(b, ("ruin_a", "ruin_b", "ruin_core"), wall=.13, puff=.03, groove=.03, inner="ruin_deep", rim="ruin_core")
    _disc(b, "ruin_void", [(.78 + .38 * cos(tau * k / 10), .16 + .35 * sin(tau * k / 10), .56) for k in range(10)], rng)
    _rubble(b, [(-1.25, .1, .38, 7, .20), (-.6, -.98, .3, 4, .14), (1.35, -.15, .32, 6, .24)], rng, tones=("ruin_b", "ruin_c", "ruin_a"))
    return m


def build_fulgoran_ruin_medium_2(profile="zenith"):
    """A fallen dome: a low mound of round stones, open at one side."""
    rng = random.Random(32201)
    m = kit.ClayModel("fulgoran-ruin-medium-2")
    b = m.body
    mound = Shell(_round((0, 0, 0), _dome(1.38, .72, 0.0, .96), squash=.60, lean=(-.10, .22)), 8, 5, rng, jitter=.40)
    mound.draw(b, WORN, wall=.22, puff=.11, groove=.06, inner="ruin_deep", rim="ruin_c", keep=lambda u, v: not (.80 < u < .93 and v < .42))
    top = mound.ring(5)
    _disc(b, "ruin_core", top, rng, rise=.10, seams=True)
    _disc(b, "ruin_void", [(1.1 * cos(tau * k / 10), .62 * sin(tau * k / 10), PIT_FLOOR) for k in range(10)], rng)
    for x, y, z, s in ((-1.36, .18, .16, .38), (-1.28, -.30, .18, .38), (1.20, .34, .18, .40), (.10, .58, .50, .36)):
        _pebble(b, rng.choice(WORN), (x, y, z), (s, s * .8, s), rng, (.1, .1, rng.uniform(0, 3)))
    _rubble(b, [(.9, -.95, .3, 4, .18)], rng)
    return m


def build_fulgoran_ruin_medium_3(profile="zenith"):
    """A small turret: a clay tower with a high front, a green dome slipped into its top."""
    rng = random.Random(32301)
    m = kit.ClayModel("fulgoran-ruin-medium-3")
    b = m.body
    tower = Shell(_round((0, 0, 0), _profile([(.88, 0.0), (.78, .6), (.64, 1.70)]), squash=.88, lean=(.03, 0.0)), 7, 7, rng, jitter=.24)
    tower.draw(b, WORN, wall=.18, puff=.06, groove=.045, inner="ruin_deep", rim="ruin_sun",
               keep=lambda u, v: v < (.98 if .48 < u < .80 else .86 if .36 < u < .90 else .62))
    dome = Shell(_round((.16, .12, 1.28), lambda v: (.56 * cos(pi * (v - .4) * .82), .36 + .58 * sin(pi * (v - .4) * .82)), move=lambda q: rotate(q, (.0, .28, 0.0))), 6, 5, rng, jitter=.2)
    dome.draw(b, METAL, puff=.025)
    _disc(b, "ruin_pink", dome.ring(5), rng, seams=True)
    _tube(b, "ruin_pink", [(.58, -.22, 1.50), (.74, -.34, 1.36), (.85, -.38, 1.06), (.94, -.36, .94)], .075, n=5, tip=.6)
    for x, y, z, s in ((.80, .26, .80, .30), (.90, .10, .50, .38), (.96, .28, .22, .42)):
        _pebble(b, "ruin_dark" if z > .5 else "ruin_c", (x, y, z), (s, s, s * 1.1), rng, (.1, .3, .4))
    _drum_scrap(b, (.62, -1.02, .12), .20, .32, (.8, -.3, .3), "ruin_green", rng, hole=True)
    _pebble(b, "ruin_c", (-.62, -.86, .18), (.52, .44, .36), rng, (0, .1, .5))
    _rubble(b, [(-1.12, -.30, .32, 6, .20), (-1.05, .35, .25, 3, .12), (.35, -1.05, .3, 3, .18)], rng)
    return m


def build_fulgoran_ruin_medium_4(profile="zenith"):
    """The still: a tall riveted bottle on a mound of clay, its neck a bent grey pipe."""
    rng = random.Random(32401)
    m = kit.ClayModel("fulgoran-ruin-medium-4")
    b = m.body
    mound = Shell(_round((.12, 0, 0), _profile([(1.05, 0.0), (.96, .36), (.72, .72), (.58, .84)]), squash=.85), 8, 4, rng, jitter=.24, merge=.2)
    mound.draw(b, ("ruin_a", "ruin_b", "ruin_core"), puff=.045, groove=.04)
    _disc(b, "ruin_dark", mound.ring(4), rng)
    body = _capsule(b, (.12, 0, .80), _profile([(.48, 0.0), (.51, .42), (.48, 1.05), (.35, 1.38), (.15, 1.52)]), 6, 7, rng, ("ruin_green", "ruin_pink", "ruin_dark", "ruin_pink"))
    _disc(b, "ruin_dark", body.ring(7), rng)
    _porthole(b, (.46, -.39, 1.68), (.62, -.78, .1), .085, rng, n=7)
    _tube(b, "ruin_pipe", [(.12, 0, 2.25), (.10, 0, 2.60), (.02, 0, 2.84), (-.18, -.04, 3.04)], .11, n=7, mouth=True)
    _tube(b, "ruin_pipe", [(-.36, -.20, 1.14), (-.60, -.30, 1.17), (-.74, -.36, .88), (-.80, -.40, .58)], .11, n=6)
    _drum_scrap(b, (-1.02, -.62, .02), .30, .52, (-.25, -.45, .85), "ruin_green", rng, hole=True)
    for k in range(6):
        x, y = -1.05 + .16 * (k % 3), -.15 + .2 * (k // 3)
        _tube(b, "ruin_dark", [(x, y, .05), (x + rng.uniform(-.2, .3), y + .1, rng.uniform(.75, 1.10))], .035, n=4)
    _rubble(b, [(-.55, -.98, .3, 4, .22), (1.05, -.55, .3, 4, .20)], rng)
    return m


# ---------------------------------------------------------------------------
# fulgoran-ruin-small (box 1.54 x 1.36, at most 1,500 triangles), six shapes
# ---------------------------------------------------------------------------

def _square(a, soft=.80):
    """How much further out a rounded block's side is than a circle's, by the angle."""
    return 1.0 / max(abs(cos(a)), abs(sin(a)), soft)


def build_fulgoran_ruin_small(profile="zenith"):
    """The corner of a hut: a block of stones, high on one side, a dark doorway and a round hole in it."""
    rng = random.Random(33001)
    m = kit.ClayModel("fulgoran-ruin-small")
    b = m.body
    hut = Shell(_round((0, 0, 0), _profile([(.68, 0.0), (.64, .42), (.55, 1.16)]), squash=.88, shape=_square), 6, 6, rng, jitter=.30)
    hut.draw(b, WORN, wall=.14, puff=.05, inner="ruin_deep", rim="ruin_core",
             keep=lambda u, v: v < (1.0 if .46 < u < .70 else .78) and not (.73 < u < .82 and v < .52))
    _disc(b, "ruin_void", [(.58 * cos(tau * k / 10), .50 * sin(tau * k / 10), .52) for k in range(10)], rng)
    _disc(b, "ruin_void", [(.58 * cos(tau * k / 10), .50 * sin(tau * k / 10), PIT_FLOOR) for k in range(10)], rng)
    _porthole(b, (.42, -.60, .54), (.35, -1.0, 0.0), .085, rng, n=8, frame="ruin_pink")
    _pebble(b, "ruin_sun", (-.30, -.10, 1.18), (.50, .46, .30), rng, (0, .1, .3))
    _pebble(b, "ruin_c", (.38, .20, .90), (.42, .40, .28), rng, (0, .1, .9))
    _rubble(b, [(.75, -.45, .18, 3, .14), (-.72, -.42, .16, 3, .15)], rng)
    return m


def build_fulgoran_ruin_small_1(profile="zenith"):
    """A kiln: a clay foot under a pale pink dome with a hole broken in it."""
    rng = random.Random(33101)
    m = kit.ClayModel("fulgoran-ruin-small-1")
    b = m.body
    foot = Shell(_round((0, 0, 0), _profile([(.72, 0.0), (.70, .35), (.58, .72)]), squash=.92), 6, 3, rng, jitter=.30)
    foot.draw(b, WORN, puff=.06, groove=.04)
    _disc(b, "ruin_void", foot.ring(3), rng)
    dome = Shell(_round((0, 0, .66), _dome(.58, .88, 0.0, .94), squash=.95), 6, 6, rng, jitter=.14)
    dome.draw(b, ("ruin_pink", "ruin_pink", "ruin_green"), puff=.02, wall=.05, inner="ruin_deep", rim="ruin_dark", keep=lambda u, v: not (.70 < u < .86 and v < .55))
    _disc(b, "ruin_pink", dome.ring(6), rng, rise=.02)
    _rubble(b, [(.62, -.50, .16, 3, .15)], rng)
    return m


def build_fulgoran_ruin_small_2(profile="zenith"):
    """A stack: worn stones leaning on each other up to a rounded tip."""
    rng = random.Random(33201)
    m = kit.ClayModel("fulgoran-ruin-small-2")
    b = m.body
    stack = Shell(_round((0, .05, 0), _profile([(.62, 0.0), (.60, .24), (.46, .50), (.40, .85), (.33, 1.16), (.16, 1.32)]), squash=.82, shape=_square), 5, 7, rng, jitter=.36)
    stack.draw(b, WORN, puff=.085, groove=.05)
    _disc(b, "ruin_sun", stack.ring(7), rng, rise=.06, seams=True)
    for x, y, z, s, t in ((-.42, -.42, .22, .46, .2), (.48, -.30, .26, .44, .9), (.05, -.52, .16, .40, .5), (-.55, .22, .30, .42, 1.2), (.40, .30, .52, .36, .3)):
        _pebble(b, rng.choice(WORN), (x, y, z), (s, s * .85, s * 1.1), rng, (.12, .1, t))
    _rubble(b, [(.5, -.62, .2, 3, .13)], rng)
    return m


def build_fulgoran_ruin_small_3(profile="zenith"):
    """Fallen blocks: seven worn bricks thrown together, one on top."""
    rng = random.Random(33301)
    m = kit.ClayModel("fulgoran-ruin-small-3")
    b = m.body
    for x, y, z, sx, sy, sz, t in ((-.46, .18, .24, .52, .46, .48, .3), (.04, .34, .27, .50, .44, .54, .5), (.50, .22, .24, .48, .44, .46, .2), (-.24, -.26, .21, .54, .46, .42, .45),
                                   (.30, -.24, .23, .52, .46, .46, .6), (-.66, -.34, .15, .34, .30, .30, 1.1), (.05, .06, .60, .52, .44, .36, .8), (.70, -.40, .13, .32, .28, .26, .1)):
        _pebble(b, rng.choice(WORN), (x, y, z), (sx, sy, sz), rng, (rng.uniform(-.08, .08), rng.uniform(-.08, .08), t), fine=True)
    _rubble(b, [(0.0, -.62, .4, 5, .11)], rng)
    return m


def build_fulgoran_ruin_small_4(profile="zenith"):
    """A chimney with a collar, broken at the top, a cracked green urn at its foot."""
    rng = random.Random(33401)
    m = kit.ClayModel("fulgoran-ruin-small-4")
    b = m.body
    stem = Shell(_round((.18, .10, 0), _profile([(.46, 0.0), (.42, .75), (.40, 1.05), (.50, 1.12), (.50, 1.34), (.40, 1.42), (.34, 2.05)])), 6, 9, rng, jitter=.22)
    stem.draw(b, WORN, puff=.04, wall=.11, inner="ruin_deep", rim="ruin_core", keep=lambda u, v: v < .84 + .14 * sin(tau * (u + .1)))
    _disc(b, "ruin_void", [(.18 + .30 * cos(tau * k / 8), .10 + .30 * sin(tau * k / 8), 1.55) for k in range(8)], rng)
    urn = Shell(_round((-.46, -.16, 0.0), lambda v: (.34 * cos(pi * (v - .5) * .92), .32 + .36 * sin(pi * (v - .5) * .92))), 5, 4, rng, jitter=.16)
    urn.draw(b, METAL, puff=.015, wall=.04, inner="ruin_deep", rim="ruin_dark", keep=lambda u, v: not (.55 < u < .85 and .2 < v < .9))
    for x, y, s in ((-.18, -.46, .26), (.12, -.52, .24), (-.12, -.72, .30), (.32, -.50, .22)):
        _pebble(b, rng.choice(WORN), (x, y, s * .4), (s * 1.2, s, s * .85), rng, (.1, .1, rng.uniform(0, 3)))
    _rubble(b, [(.25, -.62, .28, 6, .12)], rng)
    return m


def build_fulgoran_ruin_small_5(profile="zenith"):
    """A plinth of flat stones with a dark elbow of a machine lying on it."""
    rng = random.Random(33501)
    m = kit.ClayModel("fulgoran-ruin-small-5")
    b = m.body
    plinth = Shell(_round((0, 0, 0), _profile([(.80, 0.0), (.78, .30), (.68, .66)]), squash=.80, shape=lambda a: _square(a, .86)), 7, 3, rng, jitter=.34)
    plinth.draw(b, WORN, puff=.06, groove=.045)
    _disc(b, "ruin_a", plinth.ring(3), rng, rise=.05, seams=True)
    _tube(b, "ruin_dark", [(-.30, -.10, .66), (-.32, -.08, .98), (-.05, .02, 1.12), (.28, .10, 1.02)], .19, n=8, steps=4)
    _drum_scrap(b, (.24, .09, 1.00), .25, .34, (.95, .25, .05), "ruin_pink", rng, hole=True)
    _drum_scrap(b, (-.30, -.10, .62), .26, .16, (0, 0, 1), "ruin_pipe", rng)
    for x, y, s in ((.72, -.42, .26), (-.72, -.38, .24)):
        _pebble(b, "ruin_b", (x, y, s * .4), (s * 1.2, s, s * .8), rng, (0, .1, .6))
    _rubble(b, [(.25, -.68, .3, 4, .12)], rng)
    return m


# ---------------------------------------------------------------------------
# fulgoran-ruin-tiny (0.9 x 0.9), six shapes. Factorio scatters these as decoratives, up to a hundred a chunk: at most
# DECOR_BUDGET triangles, in decoratives/, the only folder the client looks for them in (decoratives.gd)
# ---------------------------------------------------------------------------

def _tiny(shape=0):
    return kit.ClayModel("decoratives/fulgoran-ruin-tiny" + ("-%d" % shape if shape else ""))


def build_fulgoran_ruin_tiny(profile="zenith"):
    """Four worn bricks still in their bond."""
    rng = random.Random(34001)
    m = _tiny()
    for x, y, z, sx, sy, sz in ((-.14, .02, .11, .28, .32, .22), (.14, .03, .11, .28, .30, .23), (.01, .02, .30, .40, .28, .18), (-.02, -.19, .08, .30, .14, .16)):
        _pebble(m.body, rng.choice(WORN), (x, y, z), (sx, sy, sz), rng, (0, 0, rng.uniform(-.1, .1) + .3), mid=True)
    return m


def build_fulgoran_ruin_tiny_1(profile="zenith"):
    """Three lumps of clay."""
    rng = random.Random(34101)
    m = _tiny(1)
    for x, y, z, s in ((-.13, .02, .12, .30), (.14, -.02, .12, .28), (.02, .06, .28, .24)):
        _pebble(m.body, rng.choice(WORN), (x, y, z), (s, s * .9, s * .95), rng, (.1, .2, rng.uniform(0, 1.5)), mid=True)
    return m


def build_fulgoran_ruin_tiny_2(profile="zenith"):
    """A length of grey pipe with its joint."""
    rng = random.Random(34201)
    m = _tiny(2)
    b = m.body
    line = [(-.40, .22, .07), (-.12, .10, .09), (.14, -.08, .09), (.32, -.34, .06)]
    _tube(b, "ruin_pipe", line, .065, n=7, steps=3, mouth=True, foot=True)
    _tube(b, "ruin_iron", [(.05, -.01, .09), (.13, -.07, .09)], .088, n=7)
    _tube(b, "ruin_dark", [(-.30, .17, .08), (-.23, .14, .085)], .083, n=7)
    return m


def build_fulgoran_ruin_tiny_3(profile="zenith"):
    """A crushed barrel of plates."""
    rng = random.Random(34301)
    m = _tiny(3)
    b = m.body
    turn = kit._toward((.85, -.40, .12))
    hull = Shell(_round((-.24, .10, .14), _profile([(.10, 0.0), (.155, .05), (.16, .40), (.12, .50)]), move=turn), 6, 5, rng, jitter=.16)
    hull.draw(b, METAL, puff=.012)
    way = unit((.85, -.40, .12))
    _porthole(b, add((-.24, .10, .14), mul(way, .49)), way, .075, rng, n=8)
    _disc(b, "ruin_dark", hull.ring(0)[::-1], rng, up=mul(way, -1))
    _plate(b, "ruin_pink", [(-.05, -.30, .02), (.22, -.36, .02), (.16, -.22, .12)], .03, up=Z)
    return m


def build_fulgoran_ruin_tiny_4(profile="zenith"):
    """A shard of clay with a tap still in it."""
    rng = random.Random(34401)
    m = _tiny(4)
    b = m.body
    _pebble(b, "ruin_core", (.10, .06, .17), (.38, .34, .36), rng, (.1, .2, .4), mid=True)
    _pebble(b, "ruin_a", (-.18, .12, .09), (.22, .20, .18), rng, (0, 0, .9), mid=True)
    _tube(b, "ruin_pipe", [(-.02, -.06, .20), (-.14, -.16, .22), (-.24, -.24, .13), (-.27, -.27, .04)], .06, n=6, steps=3, mouth=True)
    return m


def build_fulgoran_ruin_tiny_5(profile="zenith"):
    """A curved row of stones, one stood up."""
    rng = random.Random(34501)
    m = _tiny(5)
    for k in range(4):
        a = radians(200 + 32 * k)
        s = .23 - .02 * k
        _pebble(m.body, rng.choice(WORN), (.05 + .36 * cos(a), .20 + .36 * sin(a), s * .42 + (.10 if k == 0 else 0.0)), (s, s * .95, s * (1.7 if k == 0 else .85)), rng,
                (0, 0, a + pi / 2), mid=True)
    return m


# ---------------------------------------------------------------------------
# fulgora-sunk-ruin-big (box 5 x 3.44)
# ---------------------------------------------------------------------------

def build_fulgora_sunk_ruin_big(profile="zenith"):
    """A curved length of wall sunk in the oil, bulging south west: rough courses, a band of carved blocks with ringed
    squares, a green iron rim with two rows of holes, broken plates standing behind it. It is highest at its west end."""
    rng = random.Random(35001)
    m = kit.ClayModel("fulgora-sunk-ruin-big")
    b = m.body
    path = ((-1.90, 1.30), (-1.78, .62), (-1.42, .00), (-.86, -.52), (-.10, -.92), (.82, -1.18), (1.90, -1.36))
    marks = [0.0]
    for p0, p1 in zip(path, path[1:]):
        marks.append(marks[-1] + hypot(p1[0] - p0[0], p1[1] - p0[1]))

    def along(s, out=0.0):
        """The point of the wall's line a share `s` along it, `out` tiles off its outer face, and the way it runs."""
        d = s * marks[-1]
        i = max(k for k in range(len(path) - 1) if marks[k] <= d + 1e-9)
        (x0, y0), (x1, y1) = path[i], path[i + 1]
        long = marks[i + 1] - marks[i]
        f, tx, ty = (d - marks[i]) / long, (x1 - x0) / long, (y1 - y0) / long
        return x0 + (x1 - x0) * f + ty * out, y0 + (y1 - y0) * f - tx * out, atan2(ty, tx)

    def high(s):
        return 1.0 - .46 * s ** 1.5  # it goes down into the oil towards the east

    def block(mat, s, out, z, size, bevel=.035, tip=0.0):
        x, y, yaw = along(s, out)
        b.box(mat, (x, y, z), size, bevel=bevel, rot=(tip, 0.0, yaw))

    # Two courses of rough stones under the band.
    for course, count in enumerate((11, 12)):
        for i in range(count):
            s = min(.98, max(.02, (i + .5 + rng.uniform(-.15, .15)) / count))
            x, y, _ = along(s, .12 - .06 * course + rng.uniform(-.04, .04))
            h = .36 * high(s)
            _pebble(b, rng.choice(("ruin_a", "ruin_b", "ruin_core", "ruin_c")), (x, y, h * (course + .42)),
                    (.46 * rng.uniform(.85, 1.15), .44, h * 1.15), rng, (0, 0, along(s)[2]), fine=False, mid=True)
    # The carved band: a block, its raised square frame, the boss in it.
    for i in range(9):
        s = (i + .5) / 9
        h = high(s)
        w, t, z = .47, .56 * h, .72 * h + .28 * h
        block("ruin_b", s, -.02, z, (w, .34, t), .05)
        for mat, dx, dz, sx, sz in (("ruin_core", 0.0, .36, .92, .20), ("ruin_core", 0.0, -.36, .92, .20),
                                    ("ruin_core", -.36, 0.0, .20, .52), ("ruin_core", .36, 0.0, .20, .52),
                                    ("ruin_sun", 0.0, 0.0, .26, .26)):
            block(mat, s + dx * w / marks[-1], .18, z + dz * t, (w * sx, .09, t * sz), .025)
    # The iron rim over it, with its two rows of holes, and a lip.
    n = 16
    for i in range(n):
        s = (i + .5) / n
        h = high(s)
        mat = ("ruin_green", "ruin_pink", "ruin_green", "ruin_green")[i % 4]
        block(mat, s, -.10, 1.51 * h, (marks[-1] / n * 1.10, .26, .48 * h), .03)
        for j in (-1, 1):
            for row in (-1, 1):
                block("ruin_void", s + j * .23 / n, .035, (1.51 + row * .095) * h, (.055, .03, .065 * h), 0)
    lip = [along(i / 16, -.08) for i in range(17)]
    _tube(b, "ruin_pipe", [(x, y, 1.76 * high(i / 16)) for i, (x, y, _) in enumerate(lip)], .055, n=6, steps=2)
    # Broken plates of the inner shell, standing behind the rim.
    for s, out, wide, tall, mat in ((.09, -.55, .66, 1.05, "ruin_green"), (.20, -.48, .50, .80, "ruin_pink"),
                                    (.44, -.66, .46, .92, "ruin_pink"), (.62, -.60, .70, .86, "ruin_green"),
                                    (.79, -.66, .56, .62, "ruin_dark"), (.93, -.62, .52, .50, "ruin_pink")):
        x, y, yaw = along(s, out)
        tx, ty = cos(yaw), sin(yaw)
        top = 1.75 * high(s) + tall * .80
        shape = ((-.50, 0.0), (.50, 0.0), (.48, .74), (.22, .90), (-.02, .84), (-.20, 1.0), (-.48, .92))
        lean = rng.uniform(.10, .28)  # outwards, over the rim
        corners = [(x + tx * u * wide + ty * lean * v * top, y + ty * u * wide - tx * lean * v * top, v * top - .03) for u, v in shape]
        _plate(b, mat, corners, .11, up=(ty, -tx, 0.0))
        x2, y2, _ = along(s, out + .07)
        b.box("ruin_pink" if mat != "ruin_pink" else "ruin_green", (x2, y2, top * .55), (wide * .7, .09, .12), bevel=.02, rot=(0, 0, yaw))
    # A torn pipe up from the west end, a beam afloat to the north east, bricks that fell.
    x, y, _ = along(.02, -.12)
    _tube(b, "ruin_dark", [(x, y, 1.6), (x + .10, y + .20, 2.30), (x + .26, y + .34, 2.72)], .10, n=6, mouth=True)
    _pebble(b, "ruin_pipe", (x + .28, y + .36, 2.76), (.24, .24, .30), rng, fine=False)
    _tube(b, "ruin_dark", [(.62, 1.22, .10), (1.35, 1.02, .16), (1.95, .80, .10), (2.02, .52, .06)], .09, n=5)
    for x, y, s in ((-2.20, -.72, .40), (.30, -1.55, .34), (2.28, -1.10, .30), (-.40, .55, .28)):
        _pebble(b, rng.choice(("ruin_a", "ruin_b", "ruin_core")), (x, y, .08), (s, s * .8, s * .55), rng, (.1, .14, rng.uniform(0, tau)), fine=False, mid=True)
    return m


# ---------------------------------------------------------------------------
# Checks and the command line
# ---------------------------------------------------------------------------

BUILDERS = {
    "fulgoran-ruin-big": build_fulgoran_ruin_big,
    "fulgoran-ruin-big-1": build_fulgoran_ruin_big_1,
    "fulgoran-ruin-big-2": build_fulgoran_ruin_big_2,
    "fulgoran-ruin-medium": build_fulgoran_ruin_medium,
    "fulgoran-ruin-medium-1": build_fulgoran_ruin_medium_1,
    "fulgoran-ruin-medium-2": build_fulgoran_ruin_medium_2,
    "fulgoran-ruin-medium-3": build_fulgoran_ruin_medium_3,
    "fulgoran-ruin-medium-4": build_fulgoran_ruin_medium_4,
    "fulgoran-ruin-small": build_fulgoran_ruin_small,
    "fulgoran-ruin-small-1": build_fulgoran_ruin_small_1,
    "fulgoran-ruin-small-2": build_fulgoran_ruin_small_2,
    "fulgoran-ruin-small-3": build_fulgoran_ruin_small_3,
    "fulgoran-ruin-small-4": build_fulgoran_ruin_small_4,
    "fulgoran-ruin-small-5": build_fulgoran_ruin_small_5,
    "decoratives/fulgoran-ruin-tiny": build_fulgoran_ruin_tiny,
    "decoratives/fulgoran-ruin-tiny-1": build_fulgoran_ruin_tiny_1,
    "decoratives/fulgoran-ruin-tiny-2": build_fulgoran_ruin_tiny_2,
    "decoratives/fulgoran-ruin-tiny-3": build_fulgoran_ruin_tiny_3,
    "decoratives/fulgoran-ruin-tiny-4": build_fulgoran_ruin_tiny_4,
    "decoratives/fulgoran-ruin-tiny-5": build_fulgoran_ruin_tiny_5,
    "fulgora-sunk-ruin-big": build_fulgora_sunk_ruin_big,
}


def budget(name):
    """The most triangles a shape may have: its kind's."""
    if name.startswith("decoratives/"):
        return DECOR_BUDGET
    kind = name if name in BUDGETS or name in BUILDERS and not name[-1].isdigit() else name.rpartition("-")[0]
    return BUDGETS.get(kind, kit.BUDGET)


def main(out_dir=PACK):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, fn in BUILDERS.items():
        m = fn()
        tris, swatches = _verify_model(m)
        assert m.name == name and tris <= budget(name), f"{m.name}: {tris} triangles, {budget(name)} allowed for {name}"
        m.save(out_dir / f"{name}.glb")
        print(f"{name:32s} {tris:5d} / {budget(name):5d} triangles, {swatches:2d} swatches")
    print(f"Exported {len(BUILDERS)} GLBs to {out_dir}")


if __name__ == "__main__":
    import sys
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else PACK)
