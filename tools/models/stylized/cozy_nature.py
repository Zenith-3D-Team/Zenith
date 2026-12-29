#!/usr/bin/env python3
"""Cozy's trees: a bent trunk with roots, and a crown of round puffs covered in soft clumps of leaves.

A puff is a plain ball, darker underneath; its clumps are pillows that sink into it, so the crown is bumpy but round
against the sky, never spiky. What lies inside a neighbouring puff is left out: there are thousands of trees, and
every one costs far less than the smooth one it replaces.
"""

import math

import numpy as np

import cozy_kit as kit
from cozy_kit import Kit, Node
from cozy_rocks import fit

kit.PALETTE.update({
    "bark_cozy": ("#8A6446", 0.88, 0.00), "bark_light": ("#B08A62", 0.88, 0.00),
    "canopy_meadow": ("#6BAA58", 0.88, 0.00), "canopy_sakura": ("#E59DB2", 0.88, 0.00),
    "canopy_buttercup": ("#E3BE58", 0.88, 0.00), "canopy_autumn": ("#D9824C", 0.88, 0.00),
    "canopy_pine": ("#4F8A68", 0.88, 0.00),
    "berry": ("#E2574C", 0.70, 0.00), "blossom": ("#FFF1EC", 0.82, 0.00), "acorn": ("#B9783C", 0.80, 0.00),
})

EXTRAS = {"canopy_meadow": "berry", "canopy_sakura": "blossom", "canopy_buttercup": "acorn", "canopy_autumn": "acorn"}

BOXES = {  # the space each tree fills, as shipped before
    "tree-01": ((-1.64, -0.09, -1.54), (1.69, 5.75, 1.72)),
    "tree-02": ((-1.85, -0.08, -1.82), (1.93, 6.2, 1.71)),
    "tree-02-red": ((-1.88, -0.09, -1.7), (1.48, 6.13, 1.72)),
    "tree-03": ((-1.74, -0.09, -1.89), (1.6, 5.58, 1.47)),
    "tree-04": ((-1.68, -0.09, -1.81), (1.71, 5.68, 1.67)),
    "tree-05": ((-1.56, -0.1, -1.43), (1.66, 5.56, 1.78)),
    "tree-06": ((-1.24, -0.09, -1.28), (1.54, 4.58, 1.21)),
    "tree-06-brown": ((-1.2, -0.09, -1.4), (1.46, 4.63, 1.16)),
    "tree-07": ((-1.85, -0.09, -1.85), (1.56, 5.94, 1.57)),
    "tree-08": ((-1.82, -0.09, -1.69), (1.82, 6.02, 1.77)),
    "tree-08-brown": ((-1.57, -0.09, -1.65), (1.87, 6.13, 1.75)),
    "tree-08-red": ((-1.87, -0.09, -1.67), (2.16, 6.08, 1.89)),
    "tree-09": ((-2.29, -0.09, -2.02), (1.95, 6.85, 2.05)),
    "tree-09-brown": ((-2.0, -0.1, -2.01), (2.05, 6.91, 2.03)),
    "tree-09-red": ((-1.65, -0.09, -2.11), (1.93, 6.93, 1.95)),
}


def _inside(p, eggs, far=1.0):
    """Which of the points `p` lie inside one of `eggs` [(middle, half widths)], out to `far` of its surface."""
    p = np.asarray(p, dtype=np.float64)
    hit = np.zeros(p.shape[:-1], dtype=bool)
    for c, r in eggs:
        hit |= (((p - np.array(c)) / np.array(r)) ** 2).sum(axis=-1) < far * far
    return hit


def _clumps(k, mat, centre, radii, count, size, rng, low=-0.55, others=()):
    """Lays up to `count` round clumps of leaves over an egg, from the top down: pillows of eighteen triangles whose rims
    sink into it, light in the middle and darker at the rim, so the crown stays soft against the sky. Clumps that one
    of the `others` would swallow are left out."""
    c, r = np.array(centre), np.array(radii)
    golden, sides = math.pi * (3.0 - math.sqrt(5.0)), 6
    tris, nrm, shade = [], [], []
    for i in range(count):
        h = 1.0 - (i + 0.6) / count * (1.0 - low)
        a = i * golden + rng.uniform(-0.2, 0.2)
        ring = math.sqrt(max(1.0 - h * h, 0.0))
        n = np.array([ring * math.cos(a), h, ring * math.sin(a)])
        out = kit.unit(n / r)
        u = kit.unit(np.cross(out, (0.31, 0.12, 0.94)))
        v = np.cross(out, u)
        s = size * rng.uniform(0.85, 1.20)
        turn = rng.uniform(0, math.tau)
        if _inside(c + n * r + out * s * 0.34, others, 1.02):
            continue
        spokes = [u * math.cos(turn + math.tau * q / sides) + v * math.sin(turn + math.tau * q / sides) for q in range(sides)]
        at = c + n * r
        on_egg = lambda p, far: c + kit.unit((p - c) / r) * r * far
        top = (at + out * s * 0.34, out)
        belt = [(on_egg(at + w * s * 0.62, 1.0) + out * s * 0.22, kit.unit(out + w * 0.55)) for w in spokes]
        rim = [(on_egg(at + w * s, 0.94), kit.unit(out * 0.62 + w)) for w in spokes]
        tone = (0.80 + 0.20 * (h - low) / (1.0 - low)) * rng.uniform(0.90, 1.0)
        for q in range(sides):
            b, d = belt[q], belt[(q + 1) % sides]
            e, f = rim[q], rim[(q + 1) % sides]
            for corners, lit in (((top, b, d), (1.0, 0.95, 0.95)), ((b, e, f), (0.95, 0.70, 0.70)), ((b, f, d), (0.95, 0.70, 0.95))):
                tris.append([p for p, _ in corners])
                nrm.append([m for _, m in corners])
                shade.append([tone * t for t in lit])
    tris, nrm, shade = np.array(tris), np.array(nrm), np.array(shade)
    face = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    flip = np.einsum("ij,ij->i", face, nrm.mean(axis=1)) < 0.0
    for rows in (tris, nrm, shade):
        rows[flip] = rows[flip][:, ::-1]
    # they shade partly like the round puff they lie on
    ball = (tris - c) / r
    ball /= np.maximum(np.linalg.norm(ball, axis=2), 1e-9)[:, :, None]
    nrm = ball * 0.40 + nrm * 0.60
    k.batches.append((mat, tris, nrm / np.linalg.norm(nrm, axis=2)[:, :, None], shade, 0))


def _puff(k, mat, centre, radii, others, n=8, rows=5):
    """The ball under the clumps, without what lies inside the `others`."""
    k.ball(*centre, *(np.array(radii) * 0.985), mat, n=n, rows=rows, shade=lambda p: 0.50 + 0.14 * np.clip(p[:, :, 1] + 0.6, 0.0, 1.0), foot=1.0)
    _mat, tris, nrm, shade, joint = k.batches.pop()
    seen = ~_inside(tris, others, 0.94).all(axis=1)
    k.batches.append((_mat, tris[seen], nrm[seen], shade[seen], joint))


CLUMPS = {"pine": (0.42, 0.36)}  # clumps for every leaf-sized spot of a puff, and their half width against the puff's
ROUND = (0.26, 0.52)


def _crown(form, rng, x, y, z, r):
    """The puffs of a crown, (middle, half width, height against width, leaves), and which of them hang on a branch."""
    turn = rng.uniform(0, math.tau)
    ring = lambda n, off, up, size, flat, leaves: [((x + math.cos(turn + math.tau * (i + rng.uniform(-0.18, 0.18)) / n) * off * r, y + (up + rng.uniform(-0.12, 0.12)) * r,
                                                    z + math.sin(turn + math.tau * (i + rng.uniform(-0.18, 0.18)) / n) * off * r), size * rng.uniform(0.92, 1.08) * r, flat * rng.uniform(0.94, 1.06), leaves) for i in range(n)]
    if form == "tall":  # an egg on its end
        return [((x, y + 0.92 * r, z), 0.62 * r, 1.05, 48), ((x, y + 0.20 * r, z), 0.78 * r, 1.10, 44), *ring(5, 0.44, -0.34, 0.54, 0.95, 38), *ring(3, 0.36, 0.48, 0.48, 0.95, 32)], 3
    if form == "wide":  # an umbrella
        return [((x, y + 0.42 * r, z), 0.78 * r, 0.62, 58), *ring(7, 0.68, 0.02, 0.46, 0.74, 36)], 5
    if form == "twin":  # two heads on a forked trunk
        a = (math.cos(turn) * 0.46 * r, math.sin(turn) * 0.46 * r)
        return [((x + a[0], y + 0.42 * r, z + a[1]), 0.72 * r, 0.96, 64), ((x - a[0], y - 0.10 * r, z - a[1]), 0.68 * r, 0.92, 58), *ring(5, 0.58, -0.12, 0.42, 0.90, 34)], 2
    if form == "pine":  # skirts, one above the other
        return [((x * t, y + (-0.80 + 0.50 * i) * r, z * t), w * r, 0.52, n) for i, (t, w, n) in enumerate(((0.7, 0.98, 58), (0.8, 0.82, 48), (0.9, 0.64, 38), (1.0, 0.45, 28), (1.0, 0.26, 16)))], 0
    return [((x, y + 0.34 * r, z), 0.80 * r, 0.96, 66), *ring(6, 0.50, -0.03, 0.53, 0.90, 40)], 3


def _wood(k, rng, base, top, lean):
    """The trunk, swelling into its roots, with a knot hole."""
    trunk = [(0, -0.05, 0), (lean[0] * 0.2, top * 0.12, lean[1] * 0.2), (-lean[0] * 0.5, top * 0.45, -lean[1] * 0.3), (lean[0], top * 1.02, lean[1])]
    k.tube(trunk[:2], base * 1.5, "bark_cozy", n=9, caps=False, r2=base * 1.02)
    k.tube(trunk[1:], base, "bark_cozy", n=9, caps=False, r2=base * 0.58, bend=2)
    for i in range(5):
        a = math.tau * (i + rng.uniform(-0.2, 0.2)) / 5
        d = np.array([math.cos(a), 0.0, math.sin(a)])
        k.tube([d * base * 0.5 + (0, base * 1.35, 0), d * base * 1.55 + (0, base * 0.35, 0), d * base * 2.5 + (0, -0.06, 0)], base * 0.42, "bark_cozy", n=5, r2=base * 0.16, caps=False)
    a = rng.uniform(0.6, 1.4)
    with k.at(math.cos(a) * base * 0.80 - lean[0] * 0.3, top * 0.42, math.sin(a) * base * 0.80 - lean[1] * 0.2, rx=math.pi * 0.5 * math.sin(a), rz=-math.pi * 0.5 * math.cos(a)):
        k.lathe(0, 0, 0, [(base * 0.42, 0.0), (base * 0.36, 0.05), (base * 0.22, 0.05), (base * 0.18, 0.01)], "bark_light", n=8, top=False, foot=1.0)
        k.cyl(0, 0, 0, base * 0.22, 0.015, "ink", b=0.0, n=8, foot=1.0)


def build_tree(name, seed, mat, height, crown, form="round"):
    rng = np.random.default_rng(seed)
    k = Kit()
    base = crown * 0.19
    top = height * (0.62 if form == "wide" else 0.50 if form in ("tall", "pine") else 0.56)
    lean = rng.uniform(-0.16, 0.16, size=2) * (0.3 if form == "pine" else 1.0)
    _wood(k, rng, base, top, lean)
    puffs, boughs = _crown(form, rng, lean[0], top + (height - top) * 0.42, lean[1], crown)
    for p, *_ in puffs[-boughs:] if boughs else []:
        k.tube([(lean[0] * 0.7, top * 0.80, lean[1] * 0.7), (p[0] * 0.62, p[1] * 0.94, p[2] * 0.62)], base * 0.42, "bark_cozy", n=6, r2=base * 0.24, caps=False)
    if form == "pine":
        k.tube([(lean[0], top, lean[1]), (lean[0], height * 0.9, lean[1])], base * 0.5, "bark_cozy", n=6, r2=0.02, caps=False)
    eggs = [(p, (r, r * flat, r)) for p, r, flat, _ in puffs]
    for i, (p, r, flat, leaves) in enumerate(puffs):
        others = eggs[:i] + eggs[i + 1:]
        _puff(k, mat, p, (r, r * flat, r), others)
        many, wide = CLUMPS.get(form, ROUND)
        _clumps(k, mat, p, (r, r * flat, r), max(int(leaves * many), 5), r * wide, rng, low=-0.35 if form == "pine" else -0.55, others=others)
    if mat in EXTRAS:  # fruit or blossom round the crown
        for i in range(9):
            p, r, flat, _ = puffs[-1 - i % (len(puffs) - 1)]
            a = math.atan2(p[2] - lean[1], p[0] - lean[0]) + rng.uniform(-0.7, 0.7)
            h = rng.uniform(-0.25, 0.65)
            q = math.sqrt(1.0 - h * h)
            k.ball(p[0] + math.cos(a) * q * r * 1.05, p[1] + h * r * flat * 1.05, p[2] + math.sin(a) * q * r * 1.05, 0.075, 0.075, 0.075, EXTRAS[mat], n=6, rows=4, foot=1.0)
    return fit(k, *BOXES[name]) if name in BOXES else k


TREES = {  # seed, crown, height, crown's half width, crown's form
    "tree-01": (6001, "canopy_meadow", 5.8, 1.45), "tree-02": (6002, "canopy_meadow", 6.2, 1.55), "tree-02-red": (6003, "canopy_sakura", 6.1, 1.55),
    "tree-03": (6004, "canopy_meadow", 5.5, 1.48, "wide"), "tree-04": (6005, "canopy_buttercup", 5.6, 1.50, "twin"), "tree-05": (6006, "canopy_pine", 5.7, 1.45, "pine"),
    "tree-06": (6007, "canopy_buttercup", 4.6, 1.15), "tree-06-brown": (6008, "canopy_autumn", 4.6, 1.15), "tree-07": (6009, "canopy_meadow", 5.9, 1.52, "twin"),
    "tree-08": (6010, "canopy_meadow", 6.0, 1.58, "wide"), "tree-08-brown": (6011, "canopy_autumn", 6.0, 1.58, "wide"), "tree-08-red": (6012, "canopy_sakura", 6.0, 1.58, "wide"),
    "tree-09": (6013, "canopy_meadow", 6.8, 1.75, "tall"), "tree-09-brown": (6014, "canopy_autumn", 6.8, 1.75, "tall"), "tree-09-red": (6015, "canopy_sakura", 6.8, 1.75, "tall"),
}


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    return {name: lambda path, name=name, spec=spec: kit.save(path, [Node(name, build_tree(name, *spec))]) for name, spec in TREES.items()}
