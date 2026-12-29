#!/usr/bin/env python3
"""Lifts a part's face a hair where it lies in the same plane as a bigger part's: two colours at one depth flicker in the game."""

import numpy as np
from scipy.spatial import cKDTree

HAIR = 0.005     # tiles
FLUSH = 0.0012   # closer than this, two planes count as one


def _pairs(tris, nrm, dist, part, colour):
    """Triangles of different parts and colours that face the same way in one plane and overlap: (i, j) arrays."""
    near = cKDTree(np.concatenate([nrm * 0.04, dist[:, None]], axis=1)).query_pairs(FLUSH, output_type="ndarray")
    i, j = near[:, 0], near[:, 1]
    keep = (part[i] != part[j]) & (colour[i] != colour[j])
    i, j = i[keep], j[keep]
    # along each edge's sideways direction the two must overlap by more than a sliver
    apart = np.zeros(len(i), dtype=bool)
    for a, b in ((i, j), (j, i)):
        for e in range(3):
            side = np.cross(nrm[a], tris[a, (e + 1) % 3] - tris[a, e])
            side /= np.maximum(np.linalg.norm(side, axis=1), 1e-12)[:, None]
            one, two = np.einsum("nkc,nc->nk", tris[a], side), np.einsum("nkc,nc->nk", tris[b], side)
            apart |= np.minimum(one.max(1), two.max(1)) - np.maximum(one.min(1), two.min(1)) < 0.002
    return i[~apart], j[~apart]


def lift(tris, part, colour):
    """How far to move every corner of `tris` (n,3,3), all in one space, so that no two parts share a visible plane.

    `part`, `colour`: whole numbers, one a triangle. The smaller part of two is the one that moves, all its corners in that plane with it."""
    move = np.zeros_like(tris)
    cross = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    size = np.linalg.norm(cross, axis=1)
    real = np.flatnonzero(size > 1e-8)
    if len(real) < 2:
        return move
    nrm = cross[real] / size[real, None]
    dist = np.einsum("nc,nc->n", nrm, tris[real, 0])
    i, j = _pairs(tris[real], nrm, dist, part[real], colour[real])
    if not len(i):
        return move
    area = np.bincount(part, size)
    under = {}  # (part, plane) -> the (part, plane)s it lies on
    plane = lambda t: tuple(np.round(nrm[t] * 50).astype(int)) + (int(round(dist[t] / 0.004)),)
    faces = {}
    for a, b in zip(i, j):
        pa, pb = part[real[a]], part[real[b]]
        if (area[pa], -pa) < (area[pb], -pb):
            a, b = b, a
        low, high = (part[real[a]], plane(a)), (part[real[b]], plane(b))
        under.setdefault(high, set()).add(low)
        faces[high] = (nrm[b], dist[b])
    level = {}
    for key in sorted(faces, key=lambda k: -area[k[0]]):
        level[key] = 1 + max((level.get(low, 0) for low in under[key]), default=0)
        n, d = faces[key]
        mine = np.flatnonzero(part == key[0])
        flush = np.abs(np.einsum("nkc,c->nk", tris[mine], n) - d) < FLUSH * 1.5
        done = np.einsum("nkc,c->nk", move[mine], n)
        move[mine] += (np.maximum(HAIR * min(level[key], 3) - done, 0.0) * flush)[:, :, None] * n
    return move


def lift_kits(kits):
    """The same for kits standing at their offsets, [(kit, matrix 3x3, offset)]: every shape in them is a part."""
    rows = [(kit, b, rot, off) for kit, rot, off in kits for b in range(len(kit.batches))]
    if len(rows) < 2:
        return
    names = {}
    tris = [kit.batches[b][1] @ rot.T + off for kit, b, rot, off in rows]
    counts = [len(t) for t in tris]
    part = np.repeat(np.arange(len(rows)), counts)
    colour = np.repeat([names.setdefault(kit.batches[b][0], len(names)) for kit, b, _r, _o in rows], counts)
    move, at = lift(np.concatenate(tris), part, colour), 0
    for (kit, b, rot, _off), n in zip(rows, counts):
        if move[at:at + n].any():
            old = kit.batches[b]
            kit.batches[b] = (old[0], old[1] + move[at:at + n] @ np.linalg.inv(rot).T, *old[2:])
        at += n
