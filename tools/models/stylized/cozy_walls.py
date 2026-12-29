#!/usr/bin/env python3
"""Cozy's stone walls and the posts beside gates, laid from rounded stones. Sizes are in tiles, north is -Z.

`stone-wall-<dirs>` goes on to a wall in those directions; every arm ends exactly on the tile's edge with the same
courses, so any two pieces join. `-fill` adds the paving between four walls that stand in a square, on the south
east. `-gate-<dir>` has a gate post on that side and goes on as a wall on the other, `-gate-single-<dir>` is the post
alone, `-gate-ns` and `-gate-ew` stand between two gates.
"""

import math

import cozy_kit as kit
from cozy_kit import Kit, Node

kit.PALETTE.update({
    "wall_grey": ("#CFCBC4", 0.90, 0.00), "wall_top": ("#EAE4D8", 0.88, 0.00), "wall_warm": ("#DCCDB2", 0.90, 0.00),
})
kit.PALETTE["lamp_gate"], kit.EMISSIVE["lamp_gate"] = ("#FFB040", 0.55, 0.00), [1.0, 0.56, 0.12]

DIRS = ("pylon", "n", "e", "s", "w", "ns", "ew", "ne", "nw", "es", "sw", "new", "nes", "esw", "nsw", "nesw")
FILLS = ("es", "nes", "esw", "nesw")
TURN = {"n": 0.0, "w": math.pi * 0.5, "s": math.pi, "e": -math.pi * 0.5}
AWAY = {"n": "s", "s": "n", "e": "w", "w": "e"}
WIDE, POST = 0.54, 0.68
# (foot, height, how much wider than the course above it)
COURSES = ((0.0, 0.36, 0.08), (0.35, 0.34, 0.02), (0.68, 0.34, 0.0))
TOP = 1.02
STONES = ("wall_grey", "wall_top", "wall_warm")
FOOT = 0.80  # how dark the lowest course gets at the ground


def _course(k, row, z0, z1, wide, mat):
    y, h, more = COURSES[row]
    k.box(0, y, (z0 + z1) * 0.5, wide + more, h, z1 - z0, "stone" if row == 0 else mat, b=0.045, foot=FOOT if row == 0 else 0.94)


def _coping(k, z0, z1, wide=WIDE):
    k.box(0, TOP - 0.01, (z0 + z1) * 0.5, wide + 0.10, 0.15, z1 - z0, "wall_top", b=0.045, foot=1.0)


def straight(k):
    """A whole tile of wall from north to south: three courses with staggered joints, under a coping."""
    joints = (0.08, -0.16, 0.13)
    for row, j in enumerate(joints):
        _course(k, row, -0.5, j, WIDE, STONES[row % 2])
        _course(k, row, j, 0.5, WIDE, STONES[(row + 1) % 2])
    _coping(k, -0.5, -0.02)
    _coping(k, -0.02, 0.5)


def arm(k, face):
    """From the post in the middle to the tile's edge."""
    with k.at(ry=TURN[face]):
        for row in range(3):
            _course(k, row, -0.5, -0.27, WIDE, STONES[(row + 1) % 2])
        _coping(k, -0.5, -0.27)


def post(k, finial=True):
    """The square pier: two stones a course, laid crosswise in turn, and a pyramid of tiles."""
    for row, (y, h, more) in enumerate(COURSES):
        w = POST + more
        for s in (-1, 1):
            along = row % 2 == 0
            k.box(s * w * 0.25 * along, y, s * w * 0.25 * (not along), w * (0.5 if along else 1.0), h, w * (1.0 if along else 0.5),
                  "stone" if row == 0 else STONES[(row + (s > 0)) % 3], b=0.045, foot=FOOT if row == 0 else 0.94)
    k.box(0, TOP - 0.01, 0, POST + 0.12, 0.12, POST + 0.12, "wall_top", b=0.035, foot=1.0)
    k.box(0, TOP + 0.10, 0, POST + 0.02, 0.17, POST + 0.02, "terracotta", b=0.0, taper=0.42, foot=1.0)
    if finial:
        k.ball(0, TOP + 0.31, 0, 0.095, 0.095, 0.095, "brass", n=8, rows=5)


def paving(k):
    """The square between four walls, to the south east, level with their tops."""
    k.box(0.5, 0.0, 0.5, 0.50, 0.94, 0.50, "stone_dark", b=0.0)
    for i, (x, z) in enumerate(((0.38, 0.38), (0.62, 0.38), (0.38, 0.62), (0.62, 0.62))):
        k.box(x, 0.93, z, 0.24, 0.07, 0.24, STONES[i % 3], b=0.025)


def gate_post(k, faces):
    """A tall pier with a steel plate, a striped guard and a lamp on each side where a gate shuts against it."""
    levels = ((0.0, 0.38, 0.76), (0.37, 0.40, 0.70), (0.76, 0.40, 0.68), (1.15, 0.38, 0.68))
    for row, (y, h, w) in enumerate(levels):
        k.box(0, y, 0, w, h, w, "stone" if row == 0 else STONES[row % 3], b=0.045, foot=FOOT if row == 0 else 0.94)
    k.box(0, 1.52, 0, 0.80, 0.13, 0.80, "wall_top", b=0.035, foot=1.0)
    k.box(0, 1.64, 0, 0.70, 0.20, 0.70, "terracotta", b=0.0, taper=0.45, foot=1.0)
    k.cyl(0, 1.82, 0, 0.13, 0.05, "slate_dark", b=0.0, n=8, foot=1.0)
    k.dome(0, 1.865, 0, 0.10, 0.12, "lamp_gate", n=8, rows=3, foot=1.0)
    for face in faces:
        with k.at(ry=TURN[face]):
            k.box(0, 0.0, -0.42, 0.52, 1.42, 0.15, "slate_dark", b=0.025)
            for s in (-1, 1):
                k.box(s * 0.21, 0.04, -0.44, 0.085, 1.30, 0.115, "steel_soft", b=0.0)
        with k.side(face, 0.0, 0.92, 0.495):
            for i in range(3):
                k.box(0, 0.0, -0.26 + i * 0.26, 0.30, 0.004, 0.11, "hazard", b=0.0, foot=1.0)


def build(shape):
    k = Kit()
    if shape.startswith("gate-"):
        end = shape.split("-")[-1]
        gate_post(k, end)
        if len(end) == 1 and "single" not in shape:
            arm(k, AWAY[end])
        return k
    dirs = "" if shape in ("", "pylon") else shape.replace("-fill", "")
    if dirs in ("ns", "ew"):
        with k.at(ry=0.0 if dirs == "ns" else math.pi * 0.5):
            straight(k)
        return k
    post(k)
    for face in dirs:
        arm(k, face)
    if shape.endswith("-fill"):
        paving(k)
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    gates = ["gate-" + d for d in ("n", "e", "s", "w", "single-n", "single-e", "single-s", "single-w", "ns", "ew")]
    shapes = [""] + list(DIRS) + [d + "-fill" for d in FILLS] + gates
    names = {shape: "stone-wall" + ("-" + shape if shape else "") for shape in shapes}
    return {name: lambda path, name=name, shape=shape: kit.save(path, [Node(name, build(shape))]) for shape, name in names.items()}
