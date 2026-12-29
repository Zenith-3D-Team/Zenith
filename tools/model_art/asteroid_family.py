"""Build Zenith's four asteroid families and the matching fragments.

Run with Python, NumPy, SciPy and Pillow after the generic model/item builds.
All shape and surface fields are generated here. No external art is required.
"""
from __future__ import annotations

import argparse
from io import BytesIO
from pathlib import Path
import sys

import numpy as np
from PIL import Image
from scipy.ndimage import map_coordinates, gaussian_filter
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "models"))
from compress_pack import write_glb


# X,Y,Z envelopes in tiles. The orbiting bodies tumble about their centre,
# while the belt inventory uses a base-centred pivot and a much smaller scale.
SIZES = ("chunk", "small", "medium", "big", "huge", "debris")
DEBRIS = SIZES.index("debris")
EXTENTS = {
    "carbonic": ((.208, .129, .218), (1.53, 1.46, 1.50), (3.44, 2.96, 3.07),
                 (5.22, 4.66, 4.81), (11.49, 10.18, 10.53)),
    "metallic": ((.218, .140, .206), (1.93, 1.48, 1.44), (3.26, 2.64, 2.71),
                 (5.25, 4.31, 4.32), (10.69, 9.24, 9.76)),
    "oxide": ((.208, .109, .232), (1.42, 1.15, 1.22), (3.17, 2.86, 2.63),
              (5.00, 4.09, 4.17), (11.01, 10.13, 10.12)),
    "promethium": ((.232, .163, .208), (1.41, 1.79, 1.64), (2.71, 3.33, 3.23),
                   (5.12, 5.77, 5.63), (10.65, 11.30, 10.98)),
}


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1.e-10)


def mix(a, b, t):
    return np.asarray(a) * (1 - t[..., None]) + np.asarray(b) * t[..., None]


def ramp(x, a, b):
    v = np.clip((x - a) / (b - a), 0., 1.)
    return v * v * (3 - 2 * v)


def cube(t):
    """Six outward-facing charts. Opposite sides trace the same boundary."""
    u, v = np.meshgrid(t, t)
    w = np.ones_like(u)
    return np.stack([(w, u, v), (-w, v, u), (v, w, u), (u, -w, v),
                     (u, v, w), (v, u, -w)], axis=-1).transpose(3, 1, 2, 0)


class Stone:
    """The visible rock and its texture sample the same continuous 3D geology."""
    def __init__(self, kind, rng):
        self.kind = kind
        self.grid = rng.normal(size=(48, 48, 48)).astype(np.float32)
        self.cuts = unit(rng.normal(size=(10, 3)))
        self.craters = unit(rng.normal(size=(11, 3)))
        self.scale = rng.uniform(.14, .41, size=len(self.craters))
        self.cells = cKDTree(rng.uniform(-1.4, 1.4, (1050, 3)))
        self.tint = rng.uniform(-.08, .08)

    def noise(self, p, f, shift=0.):
        return map_coordinates(self.grid, np.moveaxis(p * f + shift, -1, 0),
                               order=1, mode="grid-wrap")

    def body(self, p):
        d = unit(p)
        broad = self.noise(d, 1.7)
        middle = self.noise(d, 4.2)
        rim = np.zeros_like(broad)
        pit = np.zeros_like(broad)
        if self.kind in ("carbonic", "metallic"):
            # Shallow impact bowls in the radial surface, with raised ejecta rims.
            for axis, radius in zip(self.craters, self.scale):
                dist = np.sqrt(np.maximum(0., 2 - 2 * (d @ axis))) / radius
                dist += .1 * middle
                rim += radius * np.exp(-((dist - .97) / .155)**2)
                pit += radius * ramp(dist, 1., .25)
            radius = 1 + .17*broad + .105*middle + .045*self.noise(d, 8.)
            radius -= (.48 if self.kind == "metallic" else .32) * pit
            radius += .15 * rim
            # Freshly cleaved planes interrupt the rounder, eroded surface.
            planes = np.max(d @ self.cuts.T, axis=-1)
            radius = np.minimum(radius, .94 / np.maximum(.2, planes))
        else:
            # High exponents compress the corners into planar crystal faces.
            power = 14 if self.kind == "oxide" else 24
            radius = np.sum(d**power, axis=-1)**(-1 / power)
            radius *= 1 + .027*broad + .019*middle
            if self.kind == "oxide":
                # A skewed spear of ice, with a broken diagonal termination.
                radius = np.minimum(radius, .81 / np.maximum(.2, d @ np.array([.56, .88, -.19])))
            else:
                radius = np.minimum(radius, 1.28 / np.maximum(.2, np.max(d @ self.cuts.T, axis=-1)))
        q = d * radius[..., None]
        if self.kind == "oxide":
            q[..., [0, 2]] *= (1. - .55*ramp(q[..., 1], .25, 1.))[..., None]
        return q, rim, pit

    def surface(self, p, rim, pit, near):
        # Fracture lines share a volume with the matrix, including at UV seams.
        n = self.noise
        coarse = n(p, 2.6, 7)
        medium = n(p, 8, 5)
        grit = n(p, 25, 12)
        dust = n(p, 61)
        warp = .03*medium + .013*grit
        dist, cells = self.cells.query(p + warp[..., None], k=2)
        split = dist[..., 1] - dist[..., 0]
        crack = ramp(split, .026, .002) * ramp(coarse + .3*grit, -.95, .52)
        fleck = np.sin(cells[..., 0] * 4.12)
        rock = .14*coarse + .11*medium + .09*grit + .07*dust + .055*fleck
        height = .94*medium + .66*grit + .36*dust + .6*fleck - 2.4*crack
        if self.kind == "carbonic":
            sulphur = ramp(.46*medium + .45*grit + .55*coarse - 1.15*pit, .59, .97)
            pale = ramp(grit + .55*dust, .7, 1.35)
            colour = mix([76, 74, 82], [158, 148, 91], sulphur)
            colour = mix(colour, [179, 174, 157], .50*pale)
            porous = ramp(dust - medium, .85, 1.6)
            height += .8*sulphur - 2*porous
            rock += .16*medium - .32*porous + .095*dust
            roughness, metal = .86 - .14*pale, .08 + .16*pale
        elif self.kind == "metallic":
            rust = ramp(coarse + .37*medium + .26*grit + 1.3*pit, -.15, .54)
            filing = ramp(medium + .55*dust + .4*grit, .75, 1.47)
            colour = mix([75, 101, 122], [145, 81, 51], rust)
            colour = mix(colour, [172, 184, 185], .53*filing)
            rock += .09*grit + .07*dust
            height += 1.2*filing - .68*rust
            roughness, metal = .43 + .32*rust - .15*filing, .79 - .6*rust
        elif self.kind == "oxide":
            streak = n(p * [.93, .09, 1.], 15., 4)
            frost = ramp(.29*medium + .73*coarse + .30*streak + .13*grit, .16, 1.02)
            colour = mix([52, 106, 121], [177, 214, 215], frost)
            colour = mix(colour, [201, 230, 231], crack * .57)
            rock = .32*rock + .15*streak - .09*fleck
            height = .31*height + .72*streak
            roughness, metal = .24 + .27*frost, .06 + .055*frost
        else:
            skin = ramp(.62*coarse + .47*medium + .2*grit + .13*fleck, .16, .60)
            raw = ramp(.72*coarse - .40*medium, -.51, .60)
            colour = mix([99, 36, 46], [158, 52, 58], raw)
            colour = mix(colour, [76, 58, 64], skin)
            colour = mix(colour, [216, 146, 141], .36*ramp(split, .025, .012) * (1 - crack))
            rock += .045*fleck
            height = height*.66 + .35*skin
            roughness, metal = .32 + .34*skin, .18 + .17*skin
        tone = 1 + self.tint + rock + .55*rim - .90*pit - .44*crack
        albedo = colour * np.clip(tone[..., None], .33, 1.58)
        ao = 1 - .25*crack - .76*pit - .45*near - np.maximum(0, -height)*.04
        orm = np.stack([ao, roughness + .045*grit, metal], axis=-1)
        height = gaussian_filter(height, (0, .55, .55))
        dv, du = np.gradient(height, axis=(1, 2))
        normal = unit(np.stack([-du, -dv, np.full_like(du, 3.1)], axis=-1))
        return albedo, 255*orm, (normal + 1)*127.5


# Loose chunks tumble in the open and must fit inside the collector claw.
# Each is cut from a larger body, with two attached splinters at the break.
# Local half-axes, offset from centre and Euler angles in degrees.
FRACTURES = {
    "carbonic": (  # skewed layers of shale
        ((1.00, .44, .78), (0, 0, 0), (15, -14, 12)),
        ((.76, .29, .65), (-.16, .42, .18), (19, -10, 15)),
        ((.52, .27, .48), (.31, -.37, -.19), (8, -25, 9))),
    "metallic": (  # a battered core with two sheared lobes
        ((.86, .79, .73), (0, 0, 0), (0, 15, 36)),
        ((.64, .52, .56), (.61, .23, -.18), (5, -19, 48)),
        ((.47, .58, .43), (-.57, -.32, .12), (-27, 25, 8))),
    "oxide": (  # ice needles fan out from a common root
        ((.38, 1.04, .31), (0, 0, 0), (22, -12, 32)),
        ((.27, .76, .24), (.42, -.14, .1), (6, 18, 1)),
        ((.22, .53, .27), (-.33, -.33, -.18), (41, 17, 67))),
    "promethium": (  # stepped crystal twins in a dark matrix
        ((.56, .70, .55), (0, 0, 0), (20, 27, -12)),
        ((.33, .50, .38), (.48, -.25, .19), (14, 23, -8)),
        ((.41, .43, .33), (-.40, .32, -.12), (24, 32, -17))),
}


def formation(kind, size, rng):
    """Join fragments along common cleavage planes. Pieces share one atlas."""
    if size == DEBRIS:
        for axes, centre, angles in FRACTURES[kind]:
            yield Rotation.from_euler("xyz", angles, degrees=True).as_matrix() * axes, np.array(centre)
        return
    if kind in ("metallic", "carbonic"):
        yield np.eye(3), np.zeros(3)
        return
    count = (1, 1, 3, 4, 6)[size]
    ice = kind == "oxide"
    turn = Rotation.from_euler("xyz", [-27, 9, -39] if ice else [21, -29, 33], degrees=True)
    for index in range(count):
        angle = index * 2.4 + .42
        if ice:
            width = .37 if index == 0 else rng.uniform(.29, .39)
            scale = [width, 1.30 if index == 0 else rng.uniform(.79, 1.12), width * .86]
            axis = np.array([.51*np.cos(angle), rng.uniform(-.38, .13), .44*np.sin(angle)])
            tilt = .15
        else:
            scale = rng.uniform(.72, 1.02, 3) * (1. if index == 0 else .77)
            axis = np.array([.99*np.cos(angle), rng.uniform(-.51, .70), .94*np.sin(angle)])
            tilt = .33
        rot = turn * Rotation.from_rotvec(rng.normal(size=3)*tilt)
        yield rot.as_matrix() * scale, turn.apply(axis) if index else np.zeros(3)


def charts(grid, segments, crystal):
    """Choose the shorter diagonal on irregular quads and weld the normals."""
    index = np.arange(grid.size // 3).reshape(grid.shape[:-1])
    a, b, c, d = (part.flatten() for part in
                  [index[:, :-1, :-1], index[:, :-1, 1:], index[:, 1:, 1:], index[:, 1:, :-1]])
    v = grid.reshape(-1, 3)
    ac = np.linalg.norm(v[a]-v[c], axis=1) < np.linalg.norm(v[b]-v[d], axis=1)
    f = np.where(ac[:, None], np.stack((a, b, c, a, c, d), axis=1),
                 np.stack((a, b, d, d, b, c), axis=1)).reshape(-1, 3)
    _, unique = np.unique(cube(np.linspace(-1., 1., segments+1)).reshape(-1, 3), axis=0, return_inverse=True)
    normals = np.zeros_like(v)
    cross = np.cross(v[f[:, 1]] - v[f[:, 0]], v[f[:, 2]] - v[f[:, 0]])
    for i in range(3):
        np.add.at(normals, unique[f[:, i]], cross)
    normals = unit(normals[unique])
    du = np.gradient(grid, axis=2).reshape(-1, 3)
    if crystal:
        # A narrow polished bevel leaves the broad facets visible as the body rolls.
        dv = np.gradient(grid, axis=1).reshape(-1, 3)
        normals = unit(.20*normals + .80*unit(np.cross(du, dv)))
    tangent = unit(du - normals * np.sum(du*normals, axis=1, keepdims=True))
    return v, normals, np.column_stack((tangent, np.ones(len(v)))), f


def build(kind, size):
    rng = np.random.default_rng(6200 + list(EXTENTS).index(kind)*101 + size)
    pieces = list(formation(kind, size, rng))
    columns, rows = {1: (1, 1), 3: (1, 3), 4: (2, 2), 6: (2, 3)}[len(pieces)]
    if size == DEBRIS:
        segments, tile = 3, 36
    elif len(pieces) == 1:
        segments = (4, 7, 10, 13, 16)[size]
        tile = (44, 72, 96, 120, 152)[size]
    else:
        segments = (0, 0, 5, 6, 6)[size]
        tile = (0, 0, 56, 64, 72)[size]
    atlas_size = np.array([columns*3, rows*2])*tile
    maps = np.zeros((3, atlas_size[1], atlas_size[0], 3), dtype=np.uint8)
    margin = 3
    t = np.linspace(-1., 1., segments+1)
    uv = np.stack(np.meshgrid(t, t), axis=-1)
    texels = (2 * np.arange(tile) + 1 - tile) / (tile - 2*margin)
    verts, normals, tangents, texcoords, faces = [], [], [], [], []
    for i, (transform, offset) in enumerate(pieces):
        stone = Stone(kind, rng)
        points, _, _ = stone.body(cube(t))
        v, n, tang, f = charts(points @ transform.T + offset, segments, kind in ("oxide", "promethium"))
        verts.append(v)
        normals.append(n)
        tangents.append(tang)
        faces.append(f + i*len(v))
        p, rim, pit = stone.body(cube(texels))
        # Darken true contact areas between embedded crystals in all orientations.
        near = np.zeros_like(pit)
        pos = p @ transform.T + offset
        for j, (other, centre) in enumerate(pieces):
            if i != j:
                q = (pos - centre) @ np.linalg.inv(other.T)
                near = np.maximum(near, ramp(np.linalg.norm(q, axis=-1), 1.55, .94))
        channels = np.stack(stone.surface(p, rim, pit, near), axis=0)
        for face in range(6):
            x = (i % columns * 3 + face % 3)*tile
            y = (i // columns * 2 + face // 3)*tile
            maps[:, y:y+tile, x:x+tile] = np.clip(channels[:, face], 0, 255).round()
            chart = (uv + 1)*(.5*tile-margin) + [x + margin, y + margin]
            texcoords.append(chart.reshape(-1, 2) / atlas_size)
    v = np.vstack(verts)
    scale = np.array(EXTENTS[kind][1 if size == DEBRIS else size]) / np.ptp(v, axis=0)
    v = (v - .5*(v.min(axis=0)+v.max(axis=0)))*scale
    if size == 0:
        v[:, 1] -= v[:, 1].min()
    n = unit(np.vstack(normals) / scale)
    tangent = np.vstack(tangents)
    tangent[:, :3] = unit(tangent[:, :3]*scale)
    attributes = dict(POSITION=v, NORMAL=n, TANGENT=tangent, TEXCOORD_0=np.vstack(texcoords))
    return attributes, np.vstack(faces), maps


def encode(name, kind, attributes, faces, maps):
    """One indexed primitive and three compact RGB maps for all fragments."""
    data = bytearray()
    views, accessors, images = [], [], []

    def buffer(raw):
        views.append(dict(buffer=0, byteOffset=len(data), byteLength=len(raw)))
        data.extend(raw)
        data.extend(bytes(-len(data) % 4))
        return len(views) - 1

    def array(values, index=False):
        a = values.astype("<u2" if index else "<f4")
        acc = dict(bufferView=buffer(a.tobytes()), componentType=5123 if index else 5126,
                   count=len(a), type="SCALAR" if index else f"VEC{a.shape[1]}")
        if not index:
            acc.update(min=a.min(axis=0).tolist(), max=a.max(axis=0).tolist())
        accessors.append(acc)
        return len(accessors) - 1

    for pixels in maps:
        stream = BytesIO()
        Image.fromarray(pixels).save(stream, format="PNG")
        images.append(dict(bufferView=buffer(stream.getvalue()), mimeType="image/png"))
    prim = dict(attributes={key: array(a) for key, a in attributes.items()},
                indices=array(faces.ravel(), True), material=0)
    mat = dict(name="rock_"+kind, pbrMetallicRoughness=dict(baseColorTexture=dict(index=0),
               metallicRoughnessTexture=dict(index=1)), occlusionTexture=dict(index=1),
               normalTexture=dict(index=2))
    doc = dict(asset=dict(version="2.0", generator="Zenith Asteroids"), scene=0,
               scenes=[dict(nodes=[0])], nodes=[dict(mesh=0, name=name)],
               meshes=[dict(name=name, primitives=[prim])], materials=[mat],
               textures=[dict(source=i) for i in range(3)], images=images, accessors=accessors,
               bufferViews=views, buffers=[dict(byteLength=len(data))])
    return write_glb(doc, data)


def export(kind, size, destination):
    name = f"{kind}-asteroid-chunk" if size in (0, DEBRIS) else f"{SIZES[size]}-{kind}-asteroid"
    attributes, faces, maps = build(kind, size)
    blob = encode(name, kind, attributes, faces, maps)
    path = destination / ("" if size else "items") / f"{name}.glb"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(blob)
    print(f"{name:30s} {len(faces):4d} tris {len(blob)/1024:6.1f} KiB", flush=True)
    return path


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="Single staging pack instead of the shipped targets.")
    parser.add_argument("--kind", nargs="+", choices=EXTENTS, default=list(EXTENTS))
    parser.add_argument("--size", nargs="+", choices=SIZES, default=SIZES)
    args = parser.parse_args()
    for composition in args.kind:
        for grade in args.size:
            result = export(composition, SIZES.index(grade),
                            args.out or ROOT / "client/assets/models/packs/placeholders")
            if grade == "chunk" and args.out is None:
                (ROOT / "model-packs/foundry/items" / result.name).write_bytes(result.read_bytes())
