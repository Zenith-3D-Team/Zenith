"""Deterministic tileable PBR maps for the Nauvis model pack.

All features are generated in UV space. Heights are measured in texels, with
V increasing down the image. Store a shared copy of each map in every GLB
that uses it so Zenith's texture cache can identify it by its encoded bytes.
"""

from functools import lru_cache
from io import BytesIO

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter, map_coordinates
from scipy.spatial import cKDTree


def _step(a, b, value):
    f = np.clip((value - a) / (b - a), 0.0, 1.0)
    return f * f * (3 - 2 * f)


def _blend(colour, target, amount):
    return colour + (np.asarray(target) - colour) * amount[..., None]


class _Tile:
    def __init__(self, size, seed):
        self.rng = np.random.default_rng(seed)
        self.v, self.u = (np.indices((size, size)) + 0.5) / size

    def noise(self, nx, ny=None, uv=None):
        """Periodic smooth noise. Independent axes let strata and fibres follow the UVs."""
        ny = ny or nx
        x, y = (self.u, self.v) if uv is None else uv
        lattice = self.rng.standard_normal((ny, nx))
        return map_coordinates(lattice, (y * ny, x * nx), mode="grid-wrap", order=3)

    def plates(self, nx, ny, uv):
        """Distance to irregular joints and a random value per plate, on a torus."""
        size = np.array((nx, ny))
        centres = np.indices((nx, ny)).reshape(2, -1).T + self.rng.uniform(0.07, 0.93, (nx * ny, 2))
        samples = np.stack(uv, axis=-1) * size
        dist, ids = cKDTree(centres, boxsize=size).query(samples, k=2)
        # Height change at a joint falls off with distance from the bisecting plane.
        delta = centres[ids[..., 0]] - centres[ids[..., 1]]
        delta -= size * np.rint(delta / size)
        gap = (dist[..., 1] ** 2 - dist[..., 0] ** 2) / (2 * np.linalg.norm(delta, axis=-1))
        return gap, self.rng.uniform(-1, 1, nx * ny)[ids[..., 0]]


def _lichen(tile, grain, mask):
    """Small groups of crustose lichen with scalloped, discontinuous pale rims."""
    colony = tile.noise(12) + 0.56 * tile.noise(35) + 0.34 * tile.noise(93) + 0.24 * grain
    cover = _step(1.63, 2.12, colony) * mask
    rim = 4 * cover * (1 - cover)
    return cover, rim


def _stone():
    t = _Tile(512, 937)
    grain = t.noise(195)
    grit = t.noise(71) + 0.48 * grain
    # Bedding planes run shallowly across the face. Strike-slip faults offset
    # the bedding in short steps where the fractured blocks change height.
    warp = t.noise(5, 3) * 0.018 + t.noise(18, 9) * 0.005 + grit * 0.0024
    x = t.u + warp + 0.014 * t.noise(3, 6)
    y = t.v + 0.012 * t.noise(4, 3) + 0.004 * t.noise(13, 7) + 0.0023 * grit
    joint, block = t.plates(4, 8, (x, y))
    bed = y + block * 0.033
    layers = t.noise(5, 31, (x, bed)) + 0.43 * t.noise(11, 82, (x, bed))
    lamina = t.noise(9, 168, (x, bed))
    seam = _step(-0.63, -1.64, layers + 0.27 * lamina)
    # Most joints have a worn shoulder. Only part of each line is open.
    exposure = _step(-0.36, 1.0, t.noise(9) + 0.36 * grit)
    split = _step(0.047, 0.003, joint) * (0.09 + 0.91 * exposure)
    bevel = _step(0.11, 0.0, joint) * (0.21 + 0.79 * exposure)
    chip, shard = t.plates(17, 21, (x, y))
    flake = _step(0.09, 0.0, chip) * _step(0.12, 1.52, grit + bevel)
    mineral = _step(1.81, 2.8, grain + 0.6 * grit + 0.38 * lamina)
    pits = _step(-2.1, -2.64, grain + 0.42 * grit)
    bloom, rim = _lichen(t, grain, _step(0, 0.15, joint))
    iron = t.noise(4, 7) + 0.38 * layers
    value = (8 * block + 7 * shard + 11 * layers + 4 * lamina + 4 * grit + 2 * grain
             - 24 * seam - 20 * bevel - 48 * split - 17 * flake - 22 * pits + 21 * mineral)
    colour = (np.array([178, 149, 117]) + value[..., None]
              + iron[..., None] * [5, -1, -9])
    colour = _blend(colour, [132, 134, 103], 0.7 * bloom)
    colour += 19 * rim[..., None]
    height = (1.25 * block + 0.42 * shard + 0.65 * layers + 0.15 * lamina + 0.34 * grit
              - 0.86 * seam - 2.8 * bevel - 1.7 * split - 0.56 * flake
              - 0.46 * pits + 0.22 * mineral + 0.22 * bloom)
    rough = 0.805 + 0.042 * grit + 0.11 * bevel + 0.065 * seam - 0.16 * mineral + 0.06 * bloom
    return colour, height, rough


def _knots(t, x, y, grain):
    """Deflect bark around old branches and trace a few broken growth rings."""
    knot = np.zeros_like(x)
    for cx, cy, radius in ((0.20, 0.35, 0.047), (0.71, 0.79, 0.028), (0.85, 0.19, 0.018)):
        dx = ((x - cx + 0.5) % 1 - 0.5) / radius
        dy = ((y - cy + 0.5) % 1 - 0.5) / (1.68 * radius)
        r = np.hypot(dx, dy)
        x -= radius * dx * np.exp(-0.5 * r**2)
        ring = np.cos(16 * r + 0.7 * grain)
        knot += (0.48 * ring - 2.2 * _step(0.62, 0.12, r)) * _step(1.3, 0.6, r)
    return knot


def _bark():
    t = _Tile(512, 4332)
    grain = t.noise(166, 79)
    x = t.u + 0.015 * t.noise(6, 3) + 0.004 * t.noise(16, 7) + 0.0017 * grain
    y = t.v + 0.013 * t.noise(6, 6) + 0.008 * t.noise(32, 23) + 0.008 * grain
    knot = _knots(t, x, y, grain)
    uv = (x, y)
    joint, plate = t.plates(19, 3, uv)
    fibre = t.noise(151, 19, uv)
    ridge = t.noise(47, 7, uv) + 0.37 * fibre
    split = _step(0.11, 0.005, joint) * _step(-1.46, 0.28, ridge + 0.2 * grain)
    furrow = _step(0.24, 0.02, joint) + 0.98 * _step(-0.28, -1.27, ridge)
    # Shorter strips old enough to lift away from the wood beneath them.
    edge, flake = t.plates(48, 13, uv)
    peel = _step(0.12, 1.5, t.noise(21, 9)) * _step(0.0, 0.25, joint)
    torn = _step(0.16, 0.0, edge) * peel
    bloom, rim = _lichen(t, grain, _step(0.05, 0.25, joint))
    patina = t.noise(9, 4, uv) + 0.33 * t.noise(34, 14)
    value = (13 * plate + 8 * ridge + 9 * fibre + 5 * grain + 32 * knot - 17 * furrow
             - 54 * split + 19 * flake * peel - 41 * torn)
    colour = (np.array([174, 138, 108]) + value[..., None]
              + patina[..., None] * [3, 6, 11])
    colour = _blend(colour, [145, 151, 115], 0.7 * bloom)
    colour += (bloom * (7 * grain + 5 * fibre))[..., None]
    colour += 23 * rim[..., None]
    height = (0.92 * plate + 0.49 * ridge + 0.23 * fibre + 0.13 * grain + 0.93 * knot
              - 1.55 * furrow - 1.65 * split + 0.49 * flake * peel - 0.91 * torn + 0.19 * bloom)
    rough = 0.787 + 0.043 * grain + 0.09 * furrow - 0.056 * peel + 0.067 * bloom
    return colour, height, rough


def _leaf():
    # Zenith supplies leaf silhouettes, colours and pollution on the card.
    # A fine, neutral mottling keeps the atlas readable underneath the wax.
    t = _Tile(128, 783)
    grain = t.noise(47)
    dapple = t.noise(17) + 0.63 * grain
    pits = _step(-1.17, -2.05, grain)
    colour = np.array([246, 248, 242]) + (3 * dapple - 12 * pits)[..., None]
    height = 0.092 * dapple - 0.1 * pits
    rough = 0.681 + 0.058 * dapple + 0.081 * pits
    return colour, height, rough


def _png(rgb, step=1):
    out = BytesIO()
    samples = np.clip(np.rint(rgb / step) * step, 0, 255).astype(np.uint8)
    Image.fromarray(samples).save(out, "PNG")
    return out.getvalue()


@lru_cache(maxsize=3)
def maps(kind: str) -> tuple[bytes, bytes, bytes]:
    """Return embedded PNG bytes in albedo, OpenGL normal, packed ORM order."""
    colour, height, rough = {"stone": _stone, "bark": _bark, "leaf": _leaf}[kind]()
    return relief_maps(colour, height, rough, step=1 if kind == "leaf" else 4)


def relief_maps(colour, height, rough, step=4, min_roughness=0.42):
    """Pack a seamless pigment, relief in texels, and roughness into one glTF texture set."""
    # +V runs down but glTF's green normal component points up.
    height = gaussian_filter(height, 0.59, mode="wrap")
    nx = 0.5 * (np.roll(height, 1, axis=1) - np.roll(height, -1, axis=1))
    ny = 0.5 * (np.roll(height, -1, axis=0) - np.roll(height, 1, axis=0))
    # Limit insignificant low bits in the repeated PNGs. Reconstruct Z after
    # rounding XY to keep unit normals even on the sides of deep cracks.
    xy = np.stack((nx, ny), axis=-1) / np.sqrt(1 + nx**2 + ny**2)[..., None]
    rg = np.rint((xy + 1) * 127.5 / step) * step
    z = np.sqrt(np.maximum(0, 1 - ((rg / 127.5 - 1) ** 2).sum(axis=-1)))
    normal = np.dstack((rg, (z + 1) * 127.5))
    # Approximate ambient occlusion from the neighbouring surface at two scales.
    cavity = sum(np.maximum(0, gaussian_filter(height, sigma, mode="wrap") - height) * scale
                 for sigma, scale in ((2, 0.13), (8, 0.095)))
    orm = np.stack((np.exp(-cavity), np.clip(rough, min_roughness, 0.99), np.zeros_like(height)), axis=-1)
    return _png(colour, step), _png(normal), _png(orm * 255, step)
