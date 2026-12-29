"""Original muddy-stump decoratives for Nauvis Wilds. Run with NumPy, SciPy and Pillow.

Three broken trunks and one fallen log are picked, turned and sized by DecorNative.
One opaque, vertex-coloured surface per model and one shared procedural wood atlas.
"""
from argparse import ArgumentParser
from math import tau
from pathlib import Path
import sys

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter

from build_nauvis import GLB
from nauvis_materials import _Tile, _bark, _step, relief_maps
from pack_file import PLACEHOLDERS

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from item_kit import _flat, merge  # noqa: E402

OUT = PLACEHOLDERS / "decoratives"
BARK = np.array([130, 98, 71]) / 255
WOOD = np.array([178, 136, 95]) / 255


def endgrain(seed):
    """Weathered annual rings around an off-centre core, with radial drying cracks."""
    tile = _Tile(128, seed)
    x, y = tile.u - .47, tile.v - .52
    r = np.hypot(x, y)
    fibre = tile.noise(89)
    warp = .012 * tile.noise(5) + .004 * tile.noise(19)
    rings = np.cos((r + warp) * 18 * tau + .26 * fibre)
    split = np.zeros_like(r)
    for a in (.26, 2.1, 3.05, 4.76, 5.12):
        d = np.abs(x * np.sin(a) - y * np.cos(a) + warp * .43)
        crack = _step(.012, .003, d) * _step(tile.rng.uniform(.04, .26), .34, r)
        split += crack * (x * np.cos(a) + y * np.sin(a) > 0)
    sap = _step(.25, .4, r + warp)
    summer = _step(.28, 1., rings)
    value = 211 + 20*sap + 8*fibre + 11*tile.noise(9) - 48*summer - 121*split
    colour = value[..., None] + sap[..., None] * [6, 13, 17]
    return (colour, .106*fibre - .36*summer - 1.68*split,
            .82 + .07*summer + .014*fibre - .086*sap + .16*split)


def wood_atlas():
    # Match the living trees. Pack the bark in the top half, two cuts below.
    rgb, height, rough = _bark()
    cavity = np.maximum(0., gaussian_filter(height, 3, mode="wrap") - height)
    value = 209 + 1.35 * (rgb[..., 1] - 124) - 18 * cavity
    def strip(field):
        return np.asarray(Image.fromarray(field.astype("f")).resize((256, 128), Image.Resampling.LANCZOS))
    bark = strip(value)
    # Cool grey-green scales interrupt the warm wood on the high points of
    # the furrows. Allow bare chips to stay pale against damp, darker cracks.
    tile = _Tile(256, 300)
    spores = tile.noise(13, 6) + .62*tile.noise(49, 21) + .28*tile.noise(123)
    scales = _step(.86, 1.48, spores[:128]) * _step(155, 212, bark)
    wet = _step(.21, .48, tile.v[:128] + .052*spores[:128]) * _step(226, 150, bark)
    moss = _step(.45, .81, scales) - _step(.81, 1., scales)
    bark = (bark[..., None] + scales[..., None]*[-52, 11, 25]
            + moss[..., None]*[9, 28, 13] - wet[..., None]*[24, 14, 3])
    relief = .86*strip(height) + .49*scales - .16*wet
    finish = strip(rough) - .14*wet + .09*scales
    # Map a separate drying pattern to each broken end, preserving the same
    # UV islands for every channel so cracks go down into the end grain.
    page = [np.vstack((field, np.hstack((a, b)))) for field, a, b in
            zip((bark, relief, finish), endgrain(865), endgrain(920))]
    return relief_maps(*page, step=4)


def wrap(body, bottom, top):
    """Unwrap before the log is laid down. Duplicate only corners crossing the U seam."""
    x, y, z = body.pos.transpose(2, 0, 1)
    u = np.arctan2(z, x) / tau
    u += (np.ptp(u, axis=1, keepdims=True) > .5) & (u < 0)
    v = .47 - .44 * (y - y.min()) / np.ptp(y)
    maps = [np.stack((u, v), axis=2)]
    for mesh, offset in ((bottom, .25), (top, .75)):
        plane = mesh.pos[:, :, [0, 2]]
        centre = (plane.max(axis=(0, 1)) + plane.min(axis=(0, 1))) / 2
        maps.append((plane - centre) * (.44 / np.ptp(plane, axis=(0, 1)).max()) + [offset, .75])
    return merge(body, bottom, top), np.concatenate(maps)


def save(path, mesh, uv, page):
    asset = GLB(path.stem)
    triangles = [[(p, n, q, c * 1.27, 1., 0.) for p, n, q, c in zip(*tri)]
                 for tri in zip(mesh.pos, mesh.nrm, uv, mesh.col)]
    asset.surface("nauvis-deadwood", "deadwood", triangles, page)
    asset.write(path)


def ring(angle, radius, height, offset=0.):
    return np.column_stack((radius * np.cos(angle) + offset, height, radius * np.sin(angle)))


def band(bottom, top, base, tip):
    """Outward faces of one ring segment. Angles start at east and increase south."""
    n = len(bottom)
    i = np.arange(n)
    j = (i + 1) % n
    index = np.vstack((np.column_stack((i, i+n, j+n)), np.column_stack((i, j+n, j))))
    return _flat(np.vstack((bottom, top))[index], np.vstack((base, tip))[index])


def bark_band(bottom, top, base, tip, streak):
    """Furrows in the bark follow the grain between adjacent rings."""
    mesh = band(bottom, top, base, tip)
    mesh.col *= np.tile(streak, 2)[:, None, None]
    return mesh


def disk(edge, centre, colour, middle, reverse=False):
    tris, tints = [], []
    for i in range(len(edge)):
        tris.append((edge[i-1], centre, edge[i]))
        tints.append((colour[i-1], middle, colour[i]))
    if reverse:
        tris = [tri[::-1] for tri in tris]
        tints = [tri[::-1] for tri in tints]
    return _flat(tris, tints)


def cut(edge, rng, depth, reverse=False, growth_ring=True):
    """Ragged bark lip around a recessed break, pale sapwood and split heartwood."""
    if reverse:
        edge = edge[::-1]
    centre = edge.mean(axis=0)
    centre[1] += depth if reverse else -depth
    shade = rng.uniform(.87, 1.09, (len(edge), 1))
    # Carry a pair of deep checks from the cut edge into the end grain.
    checks = [1, len(edge)//2 + 2]
    shade[checks] *= .56
    inner = centre + .83 * (edge - centre)
    inner[:, 1] += (.013 if reverse else -.013)
    lip = band(edge, inner, shade * BARK * .98, shade * BARK * 1.29)
    if not growth_ring:
        # More of the long log's budget goes into ridges along the trunk.
        return merge(lip, disk(inner, centre, shade * WOOD, WOOD * .61))
    heart = centre + rng.uniform(.36, .57, (len(edge), 1)) * (inner - centre)
    sapwood = band(inner, heart, shade * WOOD, shade * WOOD * .73)
    sapwood.col[checks] *= .58
    return merge(lip, sapwood, disk(heart, centre, shade * WOOD * .93, WOOD * .63))


def stump(rng, radius, height, splinter, slope):
    # Alternate a blunt root ridge with a pinched valley. The same angular
    # correspondence runs up the trunk, making the furrows part of the mesh.
    roots = 4
    n = 3 * roots
    a = np.arange(n) + rng.uniform(-.19, .19, n)
    a[::3] += .24
    a[1::3] -= .18
    a *= tau / n
    r = radius * rng.uniform(.83, 1.09, n)
    flare = np.repeat(rng.uniform(.42, .96, roots), 3)
    flare[1::3] *= rng.uniform(.45, 1.06, roots)
    flare[2::3] = -.08
    streak = rng.uniform(.91, 1.15, n)
    streak[1::3] *= .66
    lean = rng.uniform(-.075, .075)
    base = ring(a, r * (1.04 + flare), np.full(n, -.014))
    knee = ring(a - .063, r * (1.02 + .74 * flare), height * (.23 - .13 * flare))
    waist = ring(a + .11, r * (1. + .24 * flare), height * (.29 + .23 * flare), lean * .38)
    broken = rng.uniform(-.04, .04, n)
    broken[[0, 2, n-3]] += splinter * np.array([.85, -.57, 1.])
    rim = ring(a + .12, r * (.9 + .09 * flare), height + slope * np.cos(a) + broken, lean)
    bark = BARK * rng.uniform(.87, 1.06, (n, 1)) * (.86 + flare[:, None] * .29)
    body = merge(
        bark_band(base, knee, bark * .70, bark * .94, streak),
        bark_band(knee, waist, bark * .94, bark, streak),
        bark_band(waist, rim, bark, bark * 1.06, streak),
    )
    bottom = disk(base, [0., -.014, 0.], bark * .72, BARK * .6, reverse=True)
    return wrap(body, bottom, cut(rim, rng, max(.025, splinter * .7)))


def log(rng):
    n = 14
    a = (np.arange(n) + rng.uniform(-.14, .14, n)) * tau / n
    r = rng.uniform(.22, .30, n)
    bark = BARK * rng.uniform(.68, 1.14, (n, 1))
    streak = rng.uniform(.76, 1.23, n)
    start = ring(a, r, rng.uniform(-.60, -.49, n))
    middle = ring(a + .14, r * .93, np.zeros(n), -.034)
    end = ring(a - .04, r * .88, rng.uniform(.51, .59, n), .025)
    body = merge(
        bark_band(start, middle, bark * .94, bark, streak),
        bark_band(middle, end, bark, bark * 1.03, streak),
    )
    wood, uv = wrap(body, cut(start, rng, .047, reverse=True, growth_ring=False),
                    cut(end, rng, .025, growth_ring=False))
    wood = wood.rot_z(-90)
    return wood.move(y=-wood.bounds()[0][1] - .014), uv


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(3240)
    meshes = [stump(rng, .32, .63, .075, .035),
              stump(rng, .28, .56, .18, -.09),
              stump(rng, .33, .36, .045, -.04),
              log(rng)]
    picture = wood_atlas()
    for i, (mesh, uv) in enumerate(meshes, 1):
        name = f"muddy-stump-{i}"
        centre = sum(mesh.bounds()) / 2
        mesh = mesh.move(x=-centre[0], z=-centre[2])
        if mesh.tris > 145 or not np.allclose(np.linalg.norm(mesh.nrm, axis=2), 1.):
            raise ValueError(f"{name}: out of budget or degenerate")
        save(out / f"{name}.glb", mesh, uv, picture)
        print(name, mesh.tris, "triangles")


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT)
    build(parser.parse_args().out)
