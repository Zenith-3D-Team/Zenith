#!/usr/bin/env python3
"""Cozy's pipes and heat pipes, put together from cozy_kit's parts. Sizes are in tiles, north is -Z.

A piece is named by where it goes on: "up" is north. Its openings are exactly on the tile's edge, at the height and
width of the openings on tanks, pumps and boilers (PIPE_Y, FLANGE_R). `pipe-ending-down` is `pipe-straight-vertical`'s
south half and middle plus a cap: the client takes the cap from it for open machine ports (pipe_covers.gd).
"""

import math

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node

PIPE_Y, PIPE_R, FLANGE_R = 0.50, 0.30, 0.395
PIPE_N = 14
WAY = {"n": (0, -1), "s": (0, 1), "e": (1, 0), "w": (-1, 0)}
AWAY = {"n": "s", "s": "n", "e": "w", "w": "e"}
SHAPES = {
    "straight-vertical-single": "", "ending-up": "n", "ending-right": "e", "ending-down": "s", "ending-left": "w",
    "straight-vertical": "ns", "straight-horizontal": "ew", "corner-up-right": "ne", "corner-down-right": "es", "corner-up-left": "nw",
    "corner-down-left": "sw", "t-right": "nes", "t-up": "new", "t-left": "nsw", "t-down": "esw", "cross": "nesw",
}


def pipe_arm(k, face, start=0.0, mat="iron_light", flange="sky", bolts=6):
    """A pipe from `start` to the tile's edge: barrel, and a bolted flange whose face is exactly on it."""
    with k.side(face, 0.0, PIPE_Y, 0.0):
        k.lathe(0, 0, 0, [(PIPE_R, start), (PIPE_R, 0.44)], mat, n=PIPE_N, top=False, foot=1.0)
        f = FLANGE_R
        k.lathe(0, 0, 0, [(PIPE_R, 0.40), (f, 0.415), (f, 0.485), (f - 0.015, 0.5), (PIPE_R * 0.88, 0.5)], flange,
                n=PIPE_N, top=False, foot=1.0, edge_bands=(2,))
        k.flat([[(0, 0.497, 0), *q] for q in kit._fan(0, 0.497, 0, PIPE_R * 0.90, PIPE_N)], "ink", 0.6)
        for i in range(bolts):
            a = math.tau * (i + 0.5) / bolts
            with k.at(math.cos(a) * 0.348, 0.409, math.sin(a) * 0.348, rx=math.pi):
                k.bolt(0, 0, 0.028, "brass", h=0.024, n=5)


def collar(k, face, out, mat="brass", wide=0.075):
    with k.side(face, 0.0, PIPE_Y, 0.0):
        r = PIPE_R
        k.lathe(0, 0, 0, [(r, out - wide * 0.5), (r * 1.10, out - wide * 0.28), (r * 1.10, out + wide * 0.28), (r, out + wide * 0.5)], mat,
                n=PIPE_N, top=False, foot=1.0, edge_bands=(0, 2))


def saddle(k, along):
    """The foot under the middle of a straight pipe."""
    x, z = (0.16, 0.56) if along == "x" else (0.56, 0.16)
    k.box(0, 0.0, 0, x * 1.3, 0.05, z * 1.08, "slate_dark", b=0.015)
    k.box(0, 0.05, 0, x, 0.24, z, "slate_dark", b=0.0, taper=(1.0, 0.78) if along == "x" else (0.78, 1.0))


def cap(k, face):
    """The closed end of a pipe: a stub, a ring, and a cream dome with a bolt."""
    with k.side(face, 0.0, PIPE_Y, 0.0):
        k.lathe(0, 0, 0, [(PIPE_R, 0.0), (PIPE_R, 0.10)], "iron_light", n=PIPE_N, top=False, foot=1.0)
        k.lathe(0, 0, 0, [(PIPE_R, 0.09), (FLANGE_R - 0.03, 0.10), (FLANGE_R - 0.03, 0.155), (PIPE_R, 0.17)], "sky", n=PIPE_N, top=False, foot=1.0, edge_bands=(2,))
        k.lathe(0, 0, 0, [(PIPE_R * 0.98, 0.165), (PIPE_R * 0.86, 0.205), (PIPE_R * 0.48, 0.238), (0.001, 0.246)], "cream", n=PIPE_N, top=False, foot=1.0)
        k.bolt(0, 0, 0.05, "brass", y=0.238, h=0.03, n=6)


def hub(k, dirs):
    """Where three or four pipes meet: a round sky body, a brass collar to each arm, a lid on top."""
    k.slab(0, 0.0, 0, 0.56, 0.05, 0.56, "slate_dark", r=0.10, b=0.015, segs=1)
    k.box(0, 0.05, 0, 0.36, 0.2, 0.36, "slate_dark", b=0.0, taper=0.85)
    k.lathe(0, PIPE_Y, 0, [(0.20, -0.33), (0.315, -0.23), (0.345, -0.08), (0.345, 0.10), (0.315, 0.25), (0.22, 0.335)], "sky", n=14, foot=0.8)
    k.lathe(0, PIPE_Y, 0, [(0.235, 0.32), (0.235, 0.355), (0.21, 0.375)], "brass", n=12, foot=1.0, edge_bands=(1,))
    k.cyl(0, PIPE_Y + 0.375, 0, 0.13, 0.03, "cream", b=0.012, n=10, foot=1.0)
    k.bolt(0, 0, 0.04, "brass", y=PIPE_Y + 0.405)
    for d in dirs:
        collar(k, d, 0.355, wide=0.06)


def corner(k, a, b):
    """Two arms that meet in a round bend with a brass collar on each side."""
    bend = 0.27
    ax, az = np.array(WAY[a]) * bend, np.array(WAY[b]) * bend
    mid = ax + az
    turn = [mid - ax * math.sin(t) - az * math.cos(t) for t in np.linspace(0.0, math.pi * 0.5, 6)]
    k.tube([(p[0], PIPE_Y, p[1]) for p in turn], PIPE_R, "sky", n=PIPE_N, caps=False, shade=0.90)
    for f in (a, b):
        pipe_arm(k, f, bend)
        collar(k, f, bend + 0.01)
    mx, mz = mid * 0.3
    k.slab(mx, 0.0, mz, 0.44, 0.05, 0.44, "slate_dark", r=0.08, b=0.015, segs=1)
    k.box(mx, 0.05, mz, 0.24, 0.24, 0.24, "slate_dark", b=0.0, taper=0.8)


def riser(k):
    """A pipe with no neighbour: a short standing one, capped."""
    k.slab(0, 0.0, 0, 0.66, 0.07, 0.66, "slate_dark", r=0.12, b=0.02, segs=2)
    r, f = PIPE_R, FLANGE_R
    k.lathe(0, 0, 0, [(f - 0.02, 0.06), (f - 0.02, 0.12), (f - 0.035, 0.135), (r, 0.14)], "sky", n=PIPE_N, top=False, foot=1.0, edge_bands=(1,))
    k.lathe(0, 0, 0, [(r, 0.12), (r, 0.70)], "iron_light", n=PIPE_N, top=False)
    k.lathe(0, 0, 0, [(r, 0.34), (r * 1.10, 0.36), (r * 1.10, 0.44), (r, 0.46)], "brass", n=PIPE_N, top=False, foot=1.0, edge_bands=(0, 2))
    k.lathe(0, 0, 0, [(r, 0.665), (f - 0.03, 0.68), (f - 0.03, 0.75), (r, 0.77)], "sky", n=PIPE_N, top=False, foot=1.0, edge_bands=(2,))
    k.lathe(0, 0, 0, [(r * 0.98, 0.765), (r * 0.86, 0.81), (r * 0.48, 0.845), (0.001, 0.853)], "cream", n=PIPE_N, top=False, foot=1.0)
    k.bolt(0, 0, 0.05, "brass", y=0.843, h=0.03)
    for i in range(6):
        a = math.tau * (i + 0.5) / 6
        k.bolt(math.cos(a) * 0.342, math.sin(a) * 0.342, 0.026, "brass", y=0.134, n=5)


def build_pipe(dirs):
    k = Kit()
    if not dirs:
        riser(k)
    elif len(dirs) == 1 or dirs in ("ns", "ew"):
        for d in dirs:
            pipe_arm(k, d)
        along = "x" if dirs[0] in "ew" else "z"
        saddle(k, along)
        collar(k, "e" if along == "x" else "n", 0.0, wide=0.09)
        if len(dirs) == 1:
            cap(k, AWAY[dirs])
    elif len(dirs) == 2:
        corner(k, *dirs)
    else:
        for d in dirs:
            pipe_arm(k, d, 0.26, bolts=6 if len(dirs) < 4 else 4)
        hub(k, dirs)
    return k


def build_window(dirs):
    """A straight pipe with a glass top in its middle; the client puts the fluid under it."""
    k = Kit()
    half, r = 0.23, PIPE_R
    for d in dirs:
        pipe_arm(k, d, half)
        collar(k, d, half + 0.01, wide=0.07)
        with k.side(d, 0.0, PIPE_Y, 0.0):
            # the inside of the arm's end, seen through the glass
            k.flat([[(0, half, 0), *q[::-1]] for q in kit._fan(0, half, 0, r, PIPE_N)], "ink", 0.7)
    along = "x" if dirs == "ew" else "z"
    saddle(k, along)
    put = lambda a, z, q: (z, PIPE_Y + math.sin(a) * q, math.cos(a) * q) if along == "x" else (math.cos(a) * q, PIPE_Y + math.sin(a) * q, z)
    open_at = math.radians(18.0)

    def arc(a0, a1, steps, q, mat, out, shade):
        tris = []
        for i in range(steps):
            u, v = a0 + (a1 - a0) * i / steps, a0 + (a1 - a0) * (i + 1) / steps
            p = [put(u, -half, q), put(v, -half, q), put(v, half, q), put(u, half, q)]
            for t in ((p[0], p[1], p[2]), (p[0], p[2], p[3])):
                n, c = np.cross(np.subtract(t[1], t[0]), np.subtract(t[2], t[0])), np.mean(t, axis=0) - (0.0, PIPE_Y, 0.0)
                c[0 if along == "x" else 2] = 0.0
                tris.append(t if (np.dot(n, c) > 0) == out else t[::-1])
        k.flat(tris, mat, shade)

    arc(open_at, math.pi - open_at, 8, r, "Glass", True, 1.0)
    arc(math.pi - open_at, math.tau + open_at, 9, r, "iron_light", True, kit.PLAIN)
    arc(math.pi - open_at, math.tau + open_at, 7, r - 0.012, "slate_dark", False, 0.8)
    for a in (open_at, math.pi - open_at):
        x, y, z = put(a, 0.0, r + 0.004)
        k.box(x, y - 0.02, z, *((half * 2, 0.04, 0.035) if along == "x" else (0.035, 0.04, half * 2)), "brass", b=0.0, foot=1.0)
    return k


def build_to_ground(turn):
    """A pipe that dives: an arm to the north, a round knee, and a collar in the ground."""
    k = Kit()
    with k.at(ry=turn):
        pipe_arm(k, "n", 0.16)
        with k.side("n", 0.0, PIPE_Y, 0.0):
            k.lathe(0, 0, 0, [(PIPE_R, 0.13), (PIPE_R * 1.10, 0.145), (PIPE_R * 1.10, 0.19), (PIPE_R, 0.205)], "brass", n=PIPE_N, top=False, foot=1.0, edge_bands=(0, 2))
        knee = [(0.0, PIPE_Y - 0.31 + 0.31 * math.cos(t), -0.17 + 0.31 * math.sin(t)) for t in np.linspace(0.0, math.pi * 0.5, 6)]
        k.tube(knee + [(0.0, 0.08, 0.14)], PIPE_R, "sky", n=PIPE_N, caps=False, shade=0.90)
        k.slab(0, 0.0, 0.10, 0.80, 0.075, 0.76, "slate_dark", r=0.14, b=0.02, segs=2)
        k.lathe(0, 0.0, 0.14, [(0.345, 0.07), (0.345, 0.125), (0.33, 0.14), (0.30, 0.14)], "brass", n=PIPE_N, top=False, foot=1.0, edge_bands=(1,))
        for x in (-0.335, 0.335):
            for z in (-0.20, 0.41):
                k.bolt(x, z, 0.032, "cream", y=0.075, n=5)
        k.box(0, 0.05, -0.29, 0.30, 0.17, 0.12, "slate_dark", b=0.0, taper=(0.8, 1.0))
    return k


def heat_arm(k, face, start=0.0):
    """Half a heat pipe: two copper bars in a dark bed under a brass strap, and between them the core that glows
    ("hearth_glow": the client lights glowing materials once the pipe is hot, anim.gd HEAT_STATE_TYPES)."""
    with k.side(face, 0.0, 0.0, 0.0), k.at(rx=-math.pi * 0.5):
        # here x runs along the wall, y is up and the arm runs to z
        mid, length = (start + 0.5) * 0.5, 0.5 - start
        k.box(0, 0.0, mid, 0.38, 0.055, length, "slate_dark", b=0.0)
        for s in (-1, 1):
            k.box(s * 0.105, 0.055, mid, 0.11, 0.105, length, "copper_soft", b=0.028)
        k.box(0, 0.055, mid, 0.13, 0.072, length, "hearth_glow", b=0.0, foot=1.0)
        k.box(0, 0.045, 0.30, 0.36, 0.145, 0.075, "brass", b=0.022)
        for s in (-1, 1):
            k.box(s * 0.105, 0.05, 0.478, 0.125, 0.125, 0.044, "terracotta", b=0.0)


def build_heat_pipe(dirs):
    k = Kit()
    for d in dirs:
        heat_arm(k, d, 0.0 if len(dirs) == 2 and AWAY[dirs[0]] == dirs[1] else 0.12)
    if len(dirs) == 2 and AWAY[dirs[0]] == dirs[1]:
        return k
    k.slab(0, 0.0, 0, 0.42, 0.06, 0.42, "slate_dark", r=0.08, b=0.0, segs=1)
    k.slab(0, 0.055, 0, 0.36, 0.125, 0.36, "copper_soft", r=0.09, b=0.03, segs=2)
    k.cyl(0, 0.175, 0, 0.135, 0.022, "brass", b=0.0, n=10, foot=1.0)
    k.cyl(0, 0.180, 0, 0.095, 0.028, "hearth_glow", b=0.0, n=10, foot=1.0)
    return k


def build_heat_window(dirs):
    """A straight heat pipe with its glowing core under a glass strip (the one part of it that glows)."""
    k = Kit()
    for d in dirs:
        heat_arm(k, d, 0.21)
    wide = (lambda a, b: (a, b)) if dirs == "ew" else (lambda a, b: (b, a))
    x, z = wide(0.42, 0.38)
    k.box(0, 0.0, 0, x, 0.055, z, "slate_dark", b=0.0)
    for s in (-1, 1):
        x, z = wide(0.0, s * 0.125)
        sx, sz = wide(0.44, 0.07)
        k.box(x, 0.05, z, sx, 0.13, sz, "brass", b=0.02)
    sx, sz = wide(0.42, 0.18)
    k.box(0, 0.05, 0, sx, 0.05, sz, "hearth_glow", b=0.0, foot=1.0)
    k.box(0, 0.135, 0, sx, 0.02, sz, "Glass", b=0.0, foot=1.0)
    return k


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    out = {}

    def add(name, make, *args):
        out[name] = lambda path: kit.save(path, [Node(name, make(*args))])

    for shape, dirs in SHAPES.items():
        add("pipe-" + shape, build_pipe, dirs)
        add("heat-pipe-" + shape, build_heat_pipe, dirs)
    add("pipe", build_pipe, "ns")
    add("heat-pipe", build_heat_pipe, "ns")
    for shape, dirs in (("straight-vertical-window", "ns"), ("straight-horizontal-window", "ew")):
        add("pipe-" + shape, build_window, dirs)
        add("heat-pipe-" + shape, build_heat_window, dirs)
    for suffix, turn in (("", 0.0), ("-east", -math.pi * 0.5), ("-south", math.pi), ("-west", math.pi * 0.5)):
        add("pipe-to-ground" + suffix, build_to_ground, turn)
    return out
