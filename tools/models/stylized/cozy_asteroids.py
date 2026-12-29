#!/usr/bin/env python3
"""Cozy's asteroids and their chunks: carbon with craters, metal with copper lumps, ice shards, promethium blocks."""

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node
from cozy_rocks import Boulder, crystal, fit

kit.PALETTE.update({
    "rock_carbonic": ("#827D8A", 0.92, 0.00), "rock_carbonic_light": ("#B0AAB4", 0.92, 0.00), "rock_carbonic_dark": ("#4A4653", 0.94, 0.00), "rock_carbonic_sulfur": ("#E0BE5A", 0.88, 0.00),
    "rock_metallic": ("#5F8CBE", 0.74, 0.04), "rock_metallic_light": ("#A3BDD8", 0.70, 0.04), "rock_metallic_dark": ("#46607F", 0.80, 0.02), "rock_metallic_copper": ("#E08A4E", 0.70, 0.04),
    "rock_oxide": ("#7CC4D6", 0.55, 0.00), "rock_oxide_light": ("#D5F1F4", 0.50, 0.00), "rock_oxide_dark": ("#4B94AE", 0.62, 0.00),
    "rock_promethium": ("#CF4A58", 0.62, 0.02), "rock_promethium_light": ("#FFB0B0", 0.50, 0.00), "rock_promethium_dark": ("#8E3345", 0.74, 0.02),
})

# {kind: {size: half its width in x, y, z}}: how big they are in the game
BOXES = {
    "carbonic": {"huge": (5.74, 5.09, 5.26), "big": (2.61, 2.33, 2.40), "medium": (1.72, 1.48, 1.53), "small": (0.76, 0.73, 0.75)},
    "metallic": {"huge": (5.34, 4.62, 4.88), "big": (2.62, 2.15, 2.16), "medium": (1.63, 1.32, 1.36), "small": (0.96, 0.74, 0.72)},
    "oxide": {"huge": (5.51, 5.07, 5.06), "big": (2.50, 2.05, 2.09), "medium": (1.59, 1.43, 1.32), "small": (0.71, 0.57, 0.61)},
    "promethium": {"huge": (5.32, 5.65, 5.49), "big": (2.56, 2.88, 2.82), "medium": (1.36, 1.66, 1.62), "small": (0.70, 0.89, 0.82)},
}
STEP = {"chunk": 0, "small": 1, "medium": 2, "big": 3, "huge": 4}
WAYS = ((0.35, 0.85, 0.40), (-0.75, 0.30, 0.55), (0.85, 0.10, -0.45), (-0.20, 0.55, -0.80), (0.40, -0.10, 0.90), (-0.60, 0.75, -0.10), (0.65, 0.65, -0.15), (-0.85, -0.15, -0.35),
        (0.10, -0.80, 0.45), (0.55, -0.55, -0.55), (-0.35, -0.65, -0.60), (-0.10, 0.15, 1.0), (0.95, 0.35, 0.25), (-0.45, 0.10, -0.95))


def _lumps(k, rock, mats, count, size, seed, sides=12):
    """Smaller blocks grown out of the big one."""
    rng = np.random.default_rng(seed)
    out = []
    for i in range(count):
        p, n = rock.spot(kit.unit(np.array(WAYS[(i * 5 + 2) % len(WAYS)]) + rng.normal(0, 0.15, 3)))
        s = size * rng.uniform(0.75, 1.25)
        out.append(Boulder(seed + i, at=p - n * s * 0.35, size=(s, s, s), sides=sides, rough=0.12, turn=tuple(rng.uniform(-1, 1, 3))).build(k, mats[i % len(mats)]))
    return out


def _carbonic(k, step, seed):
    rock = Boulder(seed, sides=(12, 16, 20, 26, 32)[step], rough=0.20).build(k, "rock_carbonic", bevel=0.06)
    _lumps(k, rock, ("rock_carbonic", "rock_carbonic_light", "rock_carbonic_dark"), (1, 3, 5, 8, 12)[step], (0.42, 0.36, 0.33, 0.29, 0.25)[step], seed * 3)
    for i in range((1, 2, 4, 6, 9)[step]):
        rock.crater(k, "rock_carbonic_light", "rock_carbonic_dark", rock.side(WAYS[i]), (0.42, 0.38, 0.33, 0.29, 0.23)[step] * (1.0, 0.62, 0.45, 0.80)[i % 4], seed=i, n=(9, 9, 11, 12, 13)[step])
    for i in range((1, 1, 3, 5, 7)[step]):
        rock.patch(k, "rock_carbonic_sulfur", WAYS[-1 - i], (0.30, 0.26, 0.24, 0.20, 0.17)[step], (0.17, 0.15, 0.13, 0.11, 0.09)[step], seed=i, thick=0.045, n=9, rings=2, spin=i * 1.1, wavy=0.4)


def _metallic(k, step, seed):
    rock = Boulder(seed, sides=(12, 15, 18, 22, 28)[step], rough=0.22).build(k, "rock_metallic", bevel=0.07)
    _lumps(k, rock, ("rock_metallic_copper", "rock_metallic", "rock_metallic_light"), (2, 4, 7, 10, 15)[step], (0.42, 0.38, 0.34, 0.30, 0.26)[step], seed * 3, sides=11)
    for i in range((2, 3, 5, 7, 10)[step]):
        wide = (0.62, 0.58, 0.50, 0.44, 0.36)[step] * (1.0, 0.75, 0.6)[i % 3]
        rock.patch(k, "rock_metallic_copper", WAYS[i], wide, wide * 0.55, seed=i + 3, thick=0.05, n=(11, 12, 13, 14, 15)[step], rings=2, wavy=0.45, spin=i * 0.9)
    for i in range((0, 1, 2, 4, 6)[step]):
        rock.crater(k, "rock_metallic_light", "rock_metallic_dark", rock.side(WAYS[-1 - i]), (0.22, 0.22, 0.20, 0.17, 0.14)[step], seed=i, n=9)


def _oxide(k, step, seed):
    """A sheaf of ice: long shards leaning one way, clear at the tips."""
    rng = np.random.default_rng(seed)
    lean = np.array([0.88, 0.40, -0.26])
    count = (4, 6, 10, 15, 22)[step]
    for i in range(count):
        a, far = i * 2.4, 0.46 * np.sqrt(i / count)
        side = np.array([-0.25, np.cos(a), np.sin(a)]) * far
        way = kit.unit(lean + side * 0.9 + rng.normal(0, 0.07, 3))
        long = (1.75 if i == 0 else rng.uniform(0.9, 1.5)) * (1.1 - 0.5 * far)
        r = (0.27 if i == 0 else rng.uniform(0.13, 0.21)) * (1.35 if step < 2 else 1.0)
        turn = rng.uniform(0, 1)
        crystal(k, side - way * long * 0.10, way, r, long * 0.62, ("rock_oxide", "rock_oxide_light", "rock_oxide")[i % 3], tip="rock_oxide_light", n=6, point=0.30, spin=turn, flat=0.75)
        crystal(k, side + way * long * 0.10, -way, r * 0.94, long * 0.62, "rock_oxide_dark", tip="rock_oxide", n=6, point=0.30, spin=-turn, flat=0.75)
    for i in range((0, 2, 5, 9, 16)[step]):  # small ones growing out of the middle
        out = kit.unit(np.array(WAYS[i % len(WAYS)]) + rng.normal(0, 0.2, 3))
        crystal(k, out * 0.16, out, rng.uniform(0.05, 0.09), rng.uniform(0.35, 0.50), "rock_oxide_light", n=5, point=0.35)


def _promethium(k, step, seed):
    """Crimson blocks grown into each other, pink crystals in the gaps."""
    rng = np.random.default_rng(seed)
    count = (3, 4, 7, 11, 17)[step]
    blocks = []
    for i in range(count):
        at = np.zeros(3) if i == 0 else np.array(WAYS[(i * 3) % len(WAYS)]) * rng.uniform(0.42, 0.66)
        s = 0.62 if i == 0 else rng.uniform(0.26, 0.42) * (1.25 if step < 2 else 1.0)
        turn = (0.35, 0.5, 0.15) if i == 0 else tuple(np.array((0.35, 0.5, 0.15)) + rng.normal(0, 0.16, 3))
        blocks.append(Boulder(seed * 7 + i, at=at, size=(s, s * rng.uniform(0.9, 1.3), s), rough=0.12, turn=turn, dirs=CUBE).build(k, ("rock_promethium", "rock_promethium_dark", "rock_promethium")[i % 3], bevel=0.12))
    for i in range((4, 6, 9, 14, 22)[step]):
        block = blocks[(i + 1) % count]
        p, n = block.spot(kit.unit(block.at + 0.35 * np.array(WAYS[(i * 5) % len(WAYS)])))
        big = rng.uniform(0.8, 1.2) * (1.5, 1.35, 1.1, 0.95, 0.8)[step]
        for j in range(2):
            crystal(k, p - n * 0.04, kit.unit(n + rng.normal(0, 0.35, 3)), 0.060 * big * (1.0 - 0.3 * j), 0.27 * big * (1.0 - 0.35 * j), "rock_promethium_light", n=5, point=0.45)


CUBE = [(1, 0.05, 0), (-1, 0, 0.06), (0.04, 1, 0), (0, -1, 0.05), (0, 0.06, 1), (0.05, 0, -1), (0.62, 0.62, 0.48), (-0.62, 0.60, -0.50), (0.55, -0.60, -0.58)]
CUBE = [kit.unit(d) for d in CUBE]  # nearly a cube, three corners cut
BUILD = {"carbonic": _carbonic, "metallic": _metallic, "oxide": _oxide, "promethium": _promethium}


def build(kind, size):
    k, step = Kit(), STEP[size]
    BUILD[kind](k, step, 41 + step * 5 + len(kind))
    half = np.array(BOXES[kind]["small" if size == "chunk" else size])
    return fit(k, -half, half)


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = {}
    for kind in BUILD:
        for size in STEP:
            name = f"{kind}-asteroid-chunk" if size == "chunk" else f"{size}-{kind}-asteroid"
            out[name] = lambda path, name=name, kind=kind, size=size: kit.save(path, [Node(name, build(kind, size))])
    return out
