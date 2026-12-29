#!/usr/bin/env python3
"""Boulders with soft edges, and what lies on them: moss, ore, cracks, craters, crystals. Sizes are in tiles."""

import math

import numpy as np
from scipy.spatial import ConvexHull, HalfspaceIntersection

import cozy_kit as kit
import cozy_soften

FLAT = 0.84  # a rock's flat sides, against its bright edges


def _spread(n, rng, loose=0.35):
    """n directions spread evenly, a little shaken."""
    i = np.arange(n) + 0.5
    y, a = 1.0 - 2.0 * i / n, i * math.pi * (3.0 - math.sqrt(5.0)) + rng.uniform(0, math.tau)
    d = np.stack([np.cos(a) * np.sqrt(1 - y * y), y, np.sin(a) * np.sqrt(1 - y * y)], axis=1) + rng.normal(0, loose / math.sqrt(n), (n, 3)) * 1.8
    return d / np.linalg.norm(d, axis=1, keepdims=True)


class Boulder:
    """A block cut by `sides` planes round a middle, its edges bevelled. `size`: about half its width; `floor`: the height it is cut off at."""

    def __init__(self, seed, at=(0.0, 0.0, 0.0), size=(1.0, 1.0, 1.0), sides=11, rough=0.22, turn=(0.0, 0.0, 0.0), floor=None, dirs=None):
        rng = np.random.default_rng(seed)
        self.at, self.size, self.floor = np.array(at, dtype=np.float64), np.array(size, dtype=np.float64), floor
        self.dirs = _spread(sides, rng) if dirs is None else np.array(dirs, dtype=np.float64)
        self.far = rng.uniform(1.0 - rough, 1.0, len(self.dirs))
        self.turn = kit.rotation(*turn)

    def on(self, u, lift=0.0):
        """The surface along directions `u` (any shape, 3 last), `lift` further out; edges are taken a little round, as they are."""
        u = np.asarray(u, dtype=np.float64)
        u = u / np.maximum(np.linalg.norm(u, axis=-1, keepdims=True), 1e-9)
        q = np.maximum(u @ self.dirs.T, 0.0) / self.far
        r = np.maximum((q ** 40).sum(axis=-1), 1e-30) ** (-1.0 / 40.0)
        p = u * (r + lift)[..., None] * self.size @ self.turn.T + self.at
        if self.floor is not None:
            p[..., 1] = np.maximum(p[..., 1], self.floor)
        return p

    def build(self, k, mat, bevel=0.07, foot=1.0):
        """The block itself, `bevel` (in its own size) wide at the edges; about 13 triangles a side (4 without a bevel)."""
        planes = [np.append(d, -f) for d, f in zip(self.dirs, self.far)]
        if self.floor is not None:
            down = self.turn.T @ np.array([0.0, -1.0, 0.0]) * self.size  # the floor, seen from the block's own frame
            planes.append(np.append(down, self.floor - self.at[1]) / np.linalg.norm(down))
        corners = HalfspaceIntersection(np.array(planes), np.zeros(3)).intersections
        corners = np.unique(np.round(corners, 6), axis=0) * self.size @ self.turn.T + self.at
        hull = ConvexHull(corners)
        tris, nrm = corners[hull.simplices], hull.equations[:, :3]
        turned = np.einsum("nc,nc->n", np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0]), nrm) < 0.0
        tris[turned] = tris[turned][:, ::-1]
        if self.floor is not None:
            keep = nrm[:, 1] > -0.999
            tris, nrm = tris[keep], nrm[keep]
        if not bevel:
            k.emit(tris, mat, crease=1.0, foot=foot)
            return self
        wide = bevel * float(self.size.min())
        tris, nrm, edge = cozy_soften.soften(tris, np.repeat(nrm[:, None], 3, axis=1), width=wide, least=wide * 0.5)[:3]
        rot, off = k._frame[-1]
        shade = np.repeat((FLAT + (kit.EDGE - FLAT) * edge)[:, None], 3, axis=1)
        if foot < 1.0:
            y = tris[:, :, 1]
            shade = shade * (foot + (1.0 - foot) * np.clip((y - y.min()) / max(float(np.ptp(y)), 1e-6) * 1.6, 0.0, 1.0))
        k.batches.append((mat, tris @ rot.T + off, nrm @ rot.T, shade, k._joint))
        return self

    def _round(self, axis, wide, tall=None, spin=0.0):
        """A frame on the sphere at `axis`: (t, a) -> direction, t in half angles of `wide` and `tall`."""
        axis = kit.unit(np.array(axis, dtype=np.float64))
        side = kit.unit(np.cross(axis, (0.0, 0.0, 1.0) if abs(axis[2]) < 0.9 else (1.0, 0.0, 0.0)))
        up = np.cross(axis, side)
        tall = wide if tall is None else tall

        def point(t, a):
            c, s = np.cos(a), np.sin(a)
            x, y = t * wide * c, t * tall * s
            x, y = x * math.cos(spin) - y * math.sin(spin), x * math.sin(spin) + y * math.cos(spin)
            far = np.hypot(x, y)
            way = (side * x[..., None] + up * y[..., None]) / np.maximum(far, 1e-9)[..., None]
            return axis * np.cos(far)[..., None] + way * np.sin(far)[..., None]
        return point

    def patch(self, k, mat, axis, wide, tall=None, seed=0, thick=0.035, n=14, rings=3, wavy=0.18, spin=0.0, shade=None):
        """A cushion of moss, snow or ore that follows the rock under it, with a wavy rim tucked into the stone."""
        rng = np.random.default_rng(seed + 977)
        a = np.arange(n) * math.tau / n
        wave = 1.0 + sum(wavy / w * np.sin(w * a + rng.uniform(0, math.tau)) for w in (2, 3, 5))
        point = self._round(axis, wide, tall, spin)
        steps = [i / rings for i in range(1, rings + 1)]
        high = [thick * (1.0 - s ** 4) - (0.25 * thick if s > 0.99 else 0.0) for s in steps]
        ring = [self.on(point(s * wave, a), h) for s, h in zip(steps, high)]
        mid = self.on(point(np.zeros(1), np.zeros(1)), thick)[0]
        tris = [(mid, ring[0][(j + 1) % n], ring[0][j]) for j in range(n)]
        for one, two in zip(ring, ring[1:]):
            for j in range(n):
                q = (j + 1) % n
                tris += [(one[j], one[q], two[q]), (one[j], two[q], two[j])]
        k.emit(tris, mat, shade=None if shade is None else np.full((len(tris), 3), shade), crease=80.0, outward=self.at, foot=1.0)
        return self

    def crack(self, k, mat, axis, long, wide=0.06, spin=0.0, seed=0, lift=0.006, n=6, bend=0.35):
        """A tapering crack across the surface, a ribbon."""
        rng = np.random.default_rng(seed + 55)
        t = np.linspace(-1.0, 1.0, n + 1)
        off = np.concatenate([[0.0], rng.uniform(-bend, bend, n - 1), [0.0]]) * long * 0.30
        half = wide * 0.5 * (1.0 - np.abs(t) ** 2.2) + 0.0015
        point = self._round(axis, 1.0, 1.0, spin)
        rows = [self.on(point(np.hypot(t * long, off + s * half), np.arctan2(off + s * half, t * long)), lift) for s in (-1.0, 1.0)]
        tris = []
        for i in range(n):
            tris += [(rows[0][i], rows[0][i + 1], rows[1][i + 1]), (rows[0][i], rows[1][i + 1], rows[1][i])]
        k.emit(tris, mat, crease=80.0, outward=self.at, foot=1.0)
        return self

    def side(self, axis):
        """The middle of the flat side that faces `axis` most."""
        return self.dirs[int(np.argmax(self.dirs @ kit.unit(np.array(axis, dtype=np.float64)) - 0.3 * self.far))]

    def spot(self, axis):
        """(the point along `axis`, the way out there), for things that stand on the rock."""
        axis = kit.unit(np.array(axis, dtype=np.float64))
        point = self._round(axis, 0.06)
        p = self.on(axis)
        ring = self.on(point(np.ones(3), np.arange(3) * math.tau / 3.0))
        n = kit.unit(np.cross(ring[1] - ring[0], ring[2] - ring[0]))
        return p, n if n @ (p - self.at) > 0 else -n

    def crater(self, k, rim, floor, axis, wide, seed=0, thick=0.05, n=12):
        """A wavy ring of raised stone round a dark hollow, both lying on the rock."""
        rng = np.random.default_rng(seed + 311)
        a = np.arange(n) * math.tau / n
        wave = 1.0 + sum(0.16 / w * np.sin(w * a + rng.uniform(0, math.tau)) for w in (2, 3))
        point = self._round(axis, wide, wide * 0.86, rng.uniform(0, 3))
        rings = [self.on(point(s * wave, a), h * thick) for s, h in ((1.0, -0.3), (0.90, 0.75), (0.76, 0.95), (0.64, 0.45), (0.58, 0.1))]
        k.emit(np.array(_bands(rings)), rim, crease=80.0, outward=False, foot=1.0)
        hole = self.on(point(0.68 * wave, a), thick * 0.45)
        k.emit(np.array(_cap(hole)), floor, crease=80.0, outward=self.at, foot=1.0)
        return self


def _bands(rings):
    """Rings from the outside in, as triangles facing up."""
    n = len(rings[0])
    return [t for one, two in zip(rings, rings[1:]) for j in range(n) for q in ((j + 1) % n,) for t in ((one[j], one[q], two[q]), (one[j], two[q], two[j]))]


def _cap(ring):
    mid = ring.mean(axis=0)
    return [(mid, ring[(j + 1) % len(ring)], ring[j]) for j in range(len(ring))]


def standing(k, p, n):
    """A frame at p whose y points along n."""
    n = kit.unit(np.array(n, dtype=np.float64))
    return k.at(*p, rx=math.acos(float(np.clip(n[1], -1.0, 1.0))), ry=math.atan2(n[0], n[2]))


def crystal(k, p, way, r, h, mat, tip=None, n=6, point=0.32, spin=0.0, flat=1.0):
    """A prism with a pointed end standing on p along `way`; its point in `tip`'s colour."""
    a = np.arange(n) * math.tau / n + spin
    ring = lambda s, y: np.stack([np.cos(a) * r * s, np.full(n, y), np.sin(a) * r * s * flat], axis=1)
    with standing(k, p, way):
        k.loft([ring(0.82, 0.0), ring(1.0, h * (1.0 - point)), ring(0.10, h)] if tip is None else [ring(0.82, 0.0), ring(1.0, h * (1.0 - point))], mat, top=tip is None, crease=25.0, foot=1.0)
        if tip is not None:
            k.loft([ring(1.0, h * (1.0 - point)), ring(0.10, h)], tip, crease=25.0, foot=1.0)


def fit(k, low, high, axes=(0, 1, 2)):
    """Stretches everything in the kit so that it fills the box from `low` to `high`."""
    allp = np.concatenate([b[1].reshape(-1, 3) for b in k.batches])
    a, b = allp.min(axis=0), allp.max(axis=0)
    s, o = np.ones(3), np.zeros(3)
    for i in axes:
        s[i] = (high[i] - low[i]) / max(b[i] - a[i], 1e-9)
        o[i] = low[i] - a[i] * s[i]
    k.batches = [(m, t * s + o, _unit_rows(n / s), sh, j) for m, t, n, sh, j in k.batches]
    return k


def _unit_rows(n):
    return n / np.maximum(np.linalg.norm(n, axis=2, keepdims=True), 1e-9)
