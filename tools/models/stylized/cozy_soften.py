#!/usr/bin/env python3
"""Soft edges for any mesh: every sharp outward edge becomes a narrow bevel, every sharp corner a small facet.

A flat face shrinks inside its own outline, the gap to its neighbour is filled with a strip whose normals run
from one face's to the other's, so light rolls over the edge. A shape stays inside its old outline: nothing
grows, openings and pivots stay where they are. Parts are done largest first until the triangle budget is used;
a part it can't do cleanly (open, or too thin) stays as it was.
"""

import math

import numpy as np
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

SHARP = math.cos(math.radians(33.0))
FLAT = 0.9995


def _groups(n, a, b):
    """Connected component numbers of `n` things joined pairwise."""
    m = coo_matrix((np.ones(len(a)), (a, b)), shape=(n, n))
    return connected_components(m, directed=False)[1]


class Mesh:
    """Triangles with their shared corners and edges worked out."""

    def __init__(self, tris, nrm=None):
        self.tris = np.asarray(tris, dtype=np.float64)
        n = len(self.tris)
        keys = np.round(self.tris.reshape(-1, 3) * 16384).astype(np.int64)
        _, vid = np.unique(keys, axis=0, return_inverse=True)
        self.vid = vid.reshape(-1, 3)
        cr = np.cross(self.tris[:, 1] - self.tris[:, 0], self.tris[:, 2] - self.tris[:, 0])
        self.area = np.linalg.norm(cr, axis=1) * 0.5
        self.fn = cr / np.maximum(self.area * 2.0, 1e-14)[:, None]
        # half-edge h = 3 t + k runs from corner k to corner k + 1; `twin` is the one coming back, or -1
        a = self.vid.reshape(-1)
        b = np.roll(self.vid, -1, axis=1).reshape(-1)
        size = int(self.vid.max()) + 1 if n else 0
        out_key, back_key = a * size + b, b * size + a
        order = np.argsort(out_key, kind="stable")
        ranked = out_key[order]
        lo, hi = np.searchsorted(ranked, back_key), np.searchsorted(ranked, back_key, side="right")
        single = np.searchsorted(ranked, out_key, side="right") - np.searchsorted(ranked, out_key)
        good = (hi - lo == 1) & (single == 1) & (a != b)
        self.twin = np.full(3 * n, -1, dtype=np.int64)
        self.twin[good] = order[lo[good]]
        self.parts = _groups(n, np.repeat(np.arange(n), 3)[self.twin >= 0], self.twin[self.twin >= 0] // 3) if n else np.zeros(0, dtype=int)
        t = np.arange(3 * n) // 3
        ok = self.twin >= 0
        self.cos = np.ones(3 * n)
        self.cos[ok] = np.einsum("ij,ij->i", self.fn[t[ok]], self.fn[self.twin[ok] // 3])
        mid = self.tris.mean(axis=1)
        self.convex = np.zeros(3 * n, dtype=bool)
        self.convex[ok] = np.einsum("ij,ij->i", mid[self.twin[ok] // 3] - self.tris.reshape(-1, 3)[ok], self.fn[t[ok]]) < -1e-7
        self.sharp = ok & self.convex & (self.cos < SHARP)
        if nrm is not None:
            # an edge the model already shades as round (both faces share its normals) is no hard edge
            flat = np.asarray(nrm).reshape(-1, 3)
            h = np.flatnonzero(self.sharp)
            nxt = h - h % 3 + (h % 3 + 1) % 3
            w = self.twin[h]
            wnxt = w - w % 3 + (w % 3 + 1) % 3
            same = (np.einsum("ij,ij->i", flat[h], flat[wnxt]) > 0.97) & (np.einsum("ij,ij->i", flat[nxt], flat[w]) > 0.97)
            self.sharp[h[same]] = False

    def joined(self, least):
        """Face groups: triangles joined over edges at least this flat (cosine)."""
        h = np.flatnonzero((self.twin >= 0) & (self.cos > least))
        return _groups(len(self.tris), h // 3, self.twin[h] // 3)


def _widths(mesh, region, inward):
    """How far each sharp half-edge's flat face reaches in from it."""
    out = np.full(len(mesh.twin), 1e9)
    order = np.argsort(region, kind="stable")
    cuts = np.flatnonzero(np.r_[True, np.diff(region[order]) != 0, True])
    corners = mesh.tris.reshape(-1, 3)
    for i in range(len(cuts) - 1):
        ts = order[cuts[i]:cuts[i + 1]]
        hs = (ts[:, None] * 3 + np.arange(3)).reshape(-1)
        edge = hs[mesh.sharp[hs]]
        if len(edge) == 0:
            continue
        pts = corners[hs]
        if len(pts) > 240:
            pts = pts[:: len(pts) // 240 + 1]
        d = (pts[None] - corners[edge][:, None]) @ inward[edge][:, :, None]
        out[edge] = d[:, :, 0].max(axis=1)
    return out


def _corner_places(mesh, region, inward, b):
    """Where each triangle corner goes: `move` a corner, from its flat face's two outline edges there."""
    n = len(mesh.tris)
    t = np.arange(3 * n) // 3
    size = int(mesh.vid.max()) + 1
    border = (mesh.twin < 0) | (region[t] != region[np.maximum(mesh.twin, 0) // 3])
    start = mesh.vid.reshape(-1)
    end = np.roll(mesh.vid, -1, axis=1).reshape(-1)
    length = np.linalg.norm(np.roll(mesh.tris, -1, axis=1).reshape(-1, 3) - mesh.tris.reshape(-1, 3), axis=1)
    h = np.flatnonzero(border)
    key_out, key_in = region[t[h]] * size + start[h], region[t[h]] * size + end[h]
    keys, first, count = np.unique(key_out, return_index=True, return_counts=True)
    order = np.argsort(key_in, kind="stable")
    lo, hi = np.searchsorted(key_in[order], keys), np.searchsorted(key_in[order], keys, side="right")
    good = (count == 1) & (hi - lo == 1)
    keys, e1, e2 = keys[good], h[first[good]], h[order[lo[good]]]
    i1, i2, b1, b2 = inward[e1], inward[e2], b[e1], b[e2]
    c = np.einsum("ij,ij->i", i1, i2)
    det = 1.0 - c * c
    line = det < 0.03
    det[line] = 1.0
    k1, k2 = (b1 - c * b2) / det, (b2 - c * b1) / det
    move = i1 * k1[:, None] + i2 * k2[:, None]
    move[line] = i1[line] * np.maximum(b1, b2)[line][:, None]
    far = np.linalg.norm(move, axis=1)
    most = 0.42 * np.minimum(length[e1], length[e2])
    move *= np.minimum(1.0, most / np.maximum(far, 1e-12))[:, None]
    mine = region[t] * size + start
    at = np.searchsorted(keys, mine)
    at = np.minimum(at, max(len(keys) - 1, 0))
    out = np.zeros((3 * n, 3))
    if len(keys):
        hit = keys[at] == mine
        out[hit] = move[at[hit]]
    return out.reshape(n, 3, 3)


def soften(tris, nrm, width=0.03, budget=None, least=0.05, extra=()):
    """Returns (tris, normals, shade edge 0..1 a triangle, source triangle a triangle, [extra a corner]...).

    `width`: the bevel in tiles. `budget`: most triangles afterwards. `least`: parts smaller than this stay sharp.
    `extra`: arrays (n, 3, ...) carried along from corner to corner (joints, weights)."""
    n = len(tris)
    same = (np.asarray(tris), np.asarray(nrm), np.zeros(n), np.arange(n), *extra)
    if n < 4 or (budget is not None and n >= budget):
        return same
    mesh = Mesh(tris, nrm)
    if not mesh.sharp.any():
        return same
    region = mesh.joined(FLAT)
    t = np.arange(3 * n) // 3
    edge = np.roll(mesh.tris, -1, axis=1).reshape(-1, 3) - mesh.tris.reshape(-1, 3)
    edge /= np.maximum(np.linalg.norm(edge, axis=1), 1e-12)[:, None]
    inward = np.cross(mesh.fn[t], edge)
    room = _widths(mesh, region, inward)
    b = np.zeros(3 * n)
    s = np.flatnonzero(mesh.sharp)
    b[s] = np.minimum(width, 0.30 * np.minimum(room[s], room[mesh.twin[s]]))
    b[b < 0.0015] = 0.0
    # largest parts first, as far as the budget goes: a sharp edge costs two triangles, a corner about one or two
    count = int(mesh.parts.max()) + 1
    on = np.zeros(count, dtype=bool)
    cost = np.bincount(mesh.parts[s[b[s] > 0] // 3], minlength=count) * 1.75
    order = np.argsort(mesh.parts, kind="stable")
    cuts = np.flatnonzero(np.r_[True, np.diff(mesh.parts[order]) != 0])
    low = np.minimum.reduceat(mesh.tris.min(axis=1)[order], cuts)
    high = np.maximum.reduceat(mesh.tris.max(axis=1)[order], cuts)
    size = np.sort(high - low, axis=1)
    bulk = size[:, 2] * 0.5 + size[:, 1]
    left = 1e9 if budget is None else budget - n
    for p in np.argsort(-bulk):
        if cost[p] > 0 and size[p, 2] >= least and cost[p] <= left:
            on[p] = True
            left -= cost[p]
    b[~on[mesh.parts[t]]] = 0.0
    if not b.any():
        return same
    move = _corner_places(mesh, region, inward, b)
    for _ in range(4):
        new = mesh.tris + move
        cr = np.cross(new[:, 1] - new[:, 0], new[:, 2] - new[:, 0])
        bad = np.einsum("ij,ij->i", cr, mesh.fn) < 0.04 * mesh.area
        bad &= mesh.area > 1e-10
        if not bad.any():
            break
        worst = np.zeros(count, dtype=bool)
        worst[mesh.parts[bad]] = True
        move[worst[mesh.parts]] *= 0.45 if _ < 2 else 0.0
    new = mesh.tris + move
    return _stitch(mesh, new, np.asarray(nrm), move, extra)


def _stitch(mesh, new, nrm, move, extra):
    """The shrunk faces, the strips between them and the facets at the corners."""
    n = len(new)
    flat_new, corner_of = new.reshape(-1, 3), np.arange(3 * n)
    nxt = corner_of - corner_of % 3 + (corner_of % 3 + 1) % 3
    moved = np.abs(move).reshape(-1, 3).max(axis=1) > 1e-9
    out = [np.arange(3 * n).reshape(n, 3)]
    h = np.flatnonzero(mesh.sharp & (np.arange(3 * n) < mesh.twin))
    w = mesh.twin[h]
    live = moved[h] | moved[nxt[h]] | moved[w] | moved[nxt[w]]
    h, w = h[live], w[live]
    # h runs a -> b in one face, w runs b -> a in the other
    out.append(np.stack([nxt[h], h, nxt[w]], axis=1))
    out.append(np.stack([nxt[h], nxt[w], w], axis=1))
    facets = []
    prev = corner_of - corner_of % 3 + (corner_of % 3 + 2) % 3
    seen = np.zeros(3 * n, dtype=bool)
    twin = mesh.twin
    for c in np.flatnonzero(moved):
        if seen[c]:
            continue
        ring, at, closed = [], c, False
        for _ in range(64):
            seen[at] = True
            ring.append(at)
            back = twin[prev[at]]
            if back < 0:
                break
            at = back
            if at == c:
                closed = True
                break
        if not closed or len(ring) < 3:
            continue
        keep = [ring[0]]
        for q in ring[1:]:
            if np.abs(flat_new[q] - flat_new[keep[-1]]).max() > 1e-7:
                keep.append(q)
        if len(keep) > 2 and np.abs(flat_new[keep[0]] - flat_new[keep[-1]]).max() <= 1e-7:
            keep.pop()
        for i in range(1, len(keep) - 1):
            facets.append((keep[0], keep[i], keep[i + 1]))
    if facets:
        out.append(np.array(facets))
    idx = np.concatenate(out)
    pos, nn = flat_new[idx], nrm.reshape(-1, 3)[idx]
    cr = np.cross(pos[:, 1] - pos[:, 0], pos[:, 2] - pos[:, 0])
    size = np.linalg.norm(cr, axis=1)
    ok = size > 1e-9
    ok[:n] = size[:n] > 0.0
    idx, pos, nn, cr = idx[ok], pos[ok], nn[ok], cr[ok]
    first = np.cumsum(ok)[n - 1] if n else 0
    turn = np.einsum("ij,ij->i", cr, nn.sum(axis=1)) < 0.0
    turn[:first] = False
    idx[turn] = idx[turn][:, ::-1]
    edge = np.zeros(len(idx))
    edge[first:] = 1.0
    return (flat_new[idx], nrm.reshape(-1, 3)[idx], edge, idx[:, 0] // 3, *[e.reshape(3 * n, *e.shape[2:])[idx] for e in extra])
