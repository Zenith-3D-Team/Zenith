"""Build the original Nauvis Wilds models (NumPy, SciPy, Pillow) into the Placeholders pack. No game files required.

    python tools/models/nature/build_nauvis.py [--out DIRECTORY] [prototype ...]
"""
import argparse
import json
from pathlib import Path
import struct

import numpy as np

import nauvis_geology as geology
import nauvis_materials as materials
import pack_file
import surface_rocks
from nauvis_trees import TREE_NAMES, Tree

OUT = pack_file.PLACEHOLDERS
ROCKS = surface_rocks.NAUVIS
NAMES = (*TREE_NAMES, *ROCKS, *geology.CLIFF_NAMES, *geology.SCATTER)
PACK = {
    "name": "Nauvis Wilds",
    "author": "Zenith contributors",
    "licence": "GPL-3.0",
    "homepage": "https://github.com/Zenith-3D-Team/Zenith",
    "credit": "Original procedural meshes and materials by Zenith contributors",
    "description": "Nauvis trees, broken stumps, fallen logs, weathered rocks and fractured cliffs.",
    "icon": "stone",
    "shading": "pbr",
    "decoratives": {name: {"grass": False} for name in (*geology.SCATTER, "muddy-stump")},
}
for _name in ("medium-rock", "medium-sand-rock", "muddy-stump"):
    PACK["decoratives"][_name]["cast_shadow"] = True


def rock_surface(name):
    """Box-project a seamless tile over the fracture planes. Use common
    coordinates at the joins of straight sections, and gently soften chips."""
    xyz, colours = (np.asarray(x) for x in zip(*geology.build(name)))
    normals = np.cross(xyz[:, 1]-xyz[:, 0], xyz[:, 2]-xyz[:, 0])
    norms = np.linalg.norm(normals, axis=1)
    if np.any(norms < 1e-10):
        raise ValueError(f"{name}: collapsed rock triangle")
    normals /= norms[:, None]
    axis = np.abs(normals).argmax(axis=1)
    u = np.where(axis[:, None] == 0, xyz[:, :, 2], xyz[:, :, 0])
    v = np.where(axis[:, None] == 1, xyz[:, :, 2], -xyz[:, :, 1])
    uv = np.stack((u, v), axis=2) * .5
    vertices = {}
    for i, face in enumerate(xyz):
        for p in face:
            vertices.setdefault(tuple(p), []).append(i)
    surface = []
    for i, face in enumerate(xyz):
        tri = []
        for j, p in enumerate(face):
            ns = normals[vertices[tuple(p)]]
            weights = np.clip((ns @ normals[i] - .46) * 2, 0., 1.)
            normal = np.sum(ns * weights[:, None], axis=0)
            normal /= np.linalg.norm(normal)
            ao = min(1., max(.66, .76 + p[1]*.65))
            tri.append((p, normal, uv[i, j], colours[i, j], ao, .5))
        surface.append(tri)
    return surface


def arrays(surface):
    """Deduplicate complete corners. Alpha stores contact AO, UV2.y a per-spray seed."""
    pos, nor, uv, tint, ao, seed = (np.asarray(a) for a in zip(*(v for tri in surface for v in tri)))
    colour = np.clip(tint, 0., 1.)
    linear = np.where(colour < .04045, colour/12.92, ((colour+.055)/1.055)**2.4)
    rgba = np.rint(np.column_stack((linear, ao))*255).astype("u1")
    vs = np.column_stack((pos, nor, uv, np.zeros_like(seed), seed, rgba)).astype("<f4")
    if not np.all(np.isfinite(vs)) or not np.allclose(np.linalg.norm(nor, axis=1), 1., atol=.001):
        raise ValueError("Invalid vertex or normal")
    vs, indices = np.unique(vs, axis=0, return_inverse=True)
    if len(vs) > 65535:
        raise ValueError("Mesh exceeds 16-bit vertex budget")
    return {"POSITION": vs[:, :3], "NORMAL": vs[:, 3:6], "TEXCOORD_0": vs[:, 6:8],
            "TEXCOORD_1": vs[:, 8:10], "COLOR_0": vs[:, 10:].astype("u1")}, indices.astype("<u2").reshape(-1, 1)


class GLB:
    def __init__(self, name):
        self.buf = bytearray()
        self.primitives = []
        self.doc = {
            "asset": {"version": "2.0", "generator": "Zenith / Nauvis Wilds"},
            "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0, "name": name}],
            "meshes": [{"name": name, "primitives": self.primitives}],
            "accessors": [], "bufferViews": [], "materials": [], "textures": [], "images": [],
            "samplers": [{"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}],
        }

    def view(self, data):
        self.buf.extend(bytes(-len(self.buf) % 4))
        views = self.doc["bufferViews"]
        views.append({"buffer": 0, "byteOffset": len(self.buf), "byteLength": len(data)})
        self.buf.extend(data)
        return len(views)-1

    def accessor(self, a, positions=False):
        ac = {"bufferView": self.view(a.tobytes()), "count": len(a),
              "componentType": {1: 5121, 2: 5123, 4: 5126}[a.itemsize],
              "type": ["SCALAR", "VEC2", "VEC3", "VEC4"][a.shape[1]-1]}
        if a.itemsize == 1:
            ac["normalized"] = True
        if positions:
            ac.update(min=a.min(axis=0).tolist(), max=a.max(axis=0).tolist())
        self.doc["accessors"].append(ac)
        return len(self.doc["accessors"])-1

    def surface(self, name, kind, triangles, page=None):
        if not triangles:
            return
        maps = []
        for channel, data in zip(("colour", "normal", "orm"), page or materials.maps(kind)):
            index = len(self.doc["textures"])
            self.doc["images"].append({"bufferView": self.view(data), "mimeType": "image/png",
                                       "name": kind + "-" + channel})
            self.doc["textures"].append({"sampler": 0, "source": index})
            maps.append({"index": index})
        colour, normal, orm = maps
        # B=0 in ORM. Non-metal even for consumers that ignore the packed channel.
        self.doc["materials"].append({
            "name": name, "doubleSided": kind == "leaf",
            "pbrMetallicRoughness": {"baseColorTexture": colour, "metallicRoughnessTexture": orm,
                                     "metallicFactor": 0., "roughnessFactor": 1.},
            "normalTexture": normal, "occlusionTexture": orm,
        })
        self.geometry(triangles)

    def geometry(self, triangles):
        attributes, indices = arrays(triangles)
        self.primitives.append({"attributes": {k: self.accessor(a, k == "POSITION") for k, a in attributes.items()},
                                "indices": self.accessor(indices), "material": len(self.primitives)})

    def write(self, path):
        self.buf.extend(bytes(-len(self.buf) % 4))
        self.doc["buffers"] = [{"byteLength": len(self.buf)}]
        doc = json.dumps(self.doc, separators=(",", ":"), allow_nan=False).encode()
        doc += b" " * (-len(doc) % 4)
        header = struct.pack("<4sIII4s", b"glTF", 2, 28+len(doc)+len(self.buf), len(doc), b"JSON")
        path.write_bytes(header + doc + struct.pack("<I4s", len(self.buf), b"BIN\0") + self.buf)


def build(name, directory):
    asset = GLB(name)
    if name in ROCKS:
        count = surface_rocks.build(asset, name)
    elif name in TREE_NAMES:
        tree = Tree(name)
        asset.surface("nauvis-bark", "bark", tree.wood)
        asset.surface("leafcard-canopy-nauvis", "leaf", tree.leaves)
        count = len(tree.wood) + len(tree.leaves)
    else:
        surface = rock_surface(name)
        material = "cliff-nauvis" if name in geology.CLIFF_NAMES else "nauvis-rock"
        asset.surface(material, "stone", surface)
        count = len(surface)
    budget = 3000
    if name in geology.SCATTER:
        directory = directory / "decoratives"
        directory.mkdir(exist_ok=True)
        budget = 100
    if not 0 < count <= budget:
        raise ValueError(f"{name}: {count} triangles")
    asset.write(directory / (name + ".glb"))
    print(f"{name:<24} {count:>4} triangles  {len(asset.primitives)} surfaces")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("models", nargs="*")
    args = parser.parse_args()
    unknown = set(args.models).difference(NAMES)
    if unknown:
        parser.error(f"unknown models: {sorted(unknown)}")
    args.out.mkdir(parents=True, exist_ok=True)
    for prototype in args.models or NAMES:
        build(prototype, args.out)
    pack_file.write(args.out, PACK)
