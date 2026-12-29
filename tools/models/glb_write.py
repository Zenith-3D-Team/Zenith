"""A small glTF 2.0 binary writer in plain Python (no numpy, no Blender), for models made by a script.

starter_pack.py builds the example pack with it, and the standard's test fixtures use it too. A
`Model` is a tree of `Part`s, each a node with its own origin and its own triangles; `Model.save`
writes one .glb with the pictures inside. Units are tiles, +Y up, north -Z (standard section 5).
"""

import json
import math
import struct
import zlib

FLOAT, USHORT, UINT = 5126, 5123, 5125
ARRAY, ELEMENTS = 34962, 34963


def png(width, height, pixels, channels=3):
    """A PNG from a flat list of 0-255 values, row by row."""
    kind = {1: 0, 3: 2, 4: 6}[channels]
    step = width * channels
    raw = b"".join(b"\x00" + bytes(pixels[y * step:(y + 1) * step]) for y in range(height))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, kind, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def unit(v):
    n = math.sqrt(sum(c * c for c in v)) or 1.0
    return tuple(c / n for c in v)


class Part:
    """A node: `origin` is where it stands (and turns about), its triangles are in its own space."""

    def __init__(self, name, origin=(0.0, 0.0, 0.0), rotation=None):
        self.name, self.origin, self.rotation = name, tuple(origin), rotation
        self.prims = {}  # material -> [vertex list, vertex -> index, index list]
        self.children = []

    def triangle(self, material, points, normals, uvs):
        verts, seen, indices = self.prims.setdefault(material, [[], {}, []])
        for p, n, t in zip(points, normals, uvs):
            key = tuple(round(c, 5) + 0.0 for c in (*p, *n, *t))
            if key not in seen:
                seen[key] = len(verts)
                verts.append(key)
            indices.append(seen[key])

    def face(self, material, points, uvs, normals=None):
        """A flat polygon, its corners counter-clockwise seen from outside."""
        if normals is None:
            n = (0.0, 0.0, 0.0)  # Newell's, so a repeated corner does no harm
            for i, a in enumerate(points):
                b = points[(i + 1) % len(points)]
                n = (n[0] + (a[1] - b[1]) * (a[2] + b[2]), n[1] + (a[2] - b[2]) * (a[0] + b[0]),
                     n[2] + (a[0] - b[0]) * (a[1] + b[1]))
            normals = [unit(n)] * len(points)
        for i in range(1, len(points) - 1):
            pick = (0, i, i + 1)
            self.triangle(material, [points[k] for k in pick], [normals[k] for k in pick], [uvs[k] for k in pick])

    def triangles(self):
        return sum(len(p[2]) // 3 for p in self.prims.values())


class Model:
    def __init__(self, generator="Zenith tools/models/glb_write.py"):
        self.generator = generator
        self.parts = []
        self.materials = {}  # name -> glTF material
        self.images = []  # (png bytes, mime type)
        self.samplers = []
        self.animations = []  # {"name", "tracks": [(part, "rotation"|"translation"|"scale", times, values)]}
        self.extras = None
        self.extensions = []

    def add(self, part, parent=None):
        (parent.children if parent else self.parts).append(part)
        return part

    def image(self, data, mime="image/png"):
        """The texture index of a picture; the same bytes give the same one."""
        for i, (have, _mime) in enumerate(self.images):
            if have == data:
                return i
        self.images.append((data, mime))
        return len(self.images) - 1

    def triangles(self):
        def count(part):
            return part.triangles() + sum(count(c) for c in part.children)
        return sum(count(p) for p in self.parts)

    def document(self):
        """(glTF JSON, binary chunk)."""
        blob = bytearray()
        views, accessors, meshes, nodes = [], [], [], []
        names = list(self.materials)

        def view(data, target=None):
            blob.extend(b"\x00" * (-len(blob) % 4))
            views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
            if target:
                views[-1]["target"] = target
            blob.extend(data)
            return len(views) - 1

        def accessor(rows, kind, limits=False, target=ARRAY):
            flat = [c for row in rows for c in row]
            out = {"bufferView": view(struct.pack("<%df" % len(flat), *flat), target), "componentType": FLOAT,
                   "count": len(rows), "type": kind}
            if limits:  # as stored, or a reader finds a corner outside its own bounds
                stored = [struct.unpack("<%df" % len(r), struct.pack("<%df" % len(r), *r)) for r in rows]
                out["min"] = [min(r[k] for r in stored) for k in range(len(stored[0]))]
                out["max"] = [max(r[k] for r in stored) for k in range(len(stored[0]))]
            accessors.append(out)
            return len(accessors) - 1

        where = {}

        def node(part):
            entry = {"name": part.name}
            index = len(nodes)
            nodes.append(entry)
            where[part.name] = index
            if any(part.origin):
                entry["translation"] = [round(c, 6) for c in part.origin]
            if part.rotation:
                entry["rotation"] = list(part.rotation)
            prims = []
            for material, (verts, _seen, indices) in part.prims.items():
                wide = len(verts) > 65535
                attributes = {"POSITION": accessor([v[0:3] for v in verts], "VEC3", True),
                              "NORMAL": accessor([v[3:6] for v in verts], "VEC3"),
                              "TEXCOORD_0": accessor([v[6:8] for v in verts], "VEC2")}
                accessors.append({"bufferView": view(struct.pack("<%d%s" % (len(indices), "I" if wide else "H"), *indices),
                                                     ELEMENTS),
                                  "componentType": UINT if wide else USHORT, "count": len(indices), "type": "SCALAR"})
                prims.append({"attributes": attributes, "indices": len(accessors) - 1, "material": names.index(material)})
            if prims:
                entry["mesh"] = len(meshes)
                meshes.append({"name": part.name, "primitives": prims})
            if part.children:
                entry["children"] = [node(c) for c in part.children]
            return index

        roots = [node(p) for p in self.parts]
        animations = []
        for action in self.animations:
            channels, samplers = [], []
            for name, path, times, values in action["tracks"]:
                t = accessor([(v,) for v in times], "SCALAR", True, None)
                v = accessor(values, "VEC4" if path == "rotation" else "VEC3", False, None)
                channels.append({"sampler": len(samplers), "target": {"node": where[name], "path": path}})
                samplers.append({"input": t, "output": v, "interpolation": "LINEAR"})
            animations.append({"name": action["name"], "channels": channels, "samplers": samplers})
        doc = {"asset": {"version": "2.0", "generator": self.generator}, "scene": 0, "scenes": [{"nodes": roots}],
               "nodes": nodes, "meshes": meshes,
               "materials": [dict(m, name=n) for n, m in self.materials.items()]}
        if self.images:
            doc["images"] = [{"bufferView": view(data), "mimeType": mime} for data, mime in self.images]
            doc["textures"] = [dict({"source": i}, **({"sampler": 0} if self.samplers else {})) for i in range(len(self.images))]
            if self.samplers:
                doc["samplers"] = self.samplers
        if animations:
            doc["animations"] = animations
        if self.extras is not None:
            doc["extras"] = self.extras
        if self.extensions:
            doc["extensionsUsed"] = list(self.extensions)
        blob.extend(b"\x00" * (-len(blob) % 4))
        doc.update(buffers=[{"byteLength": len(blob)}], bufferViews=views, accessors=accessors)
        return doc, bytes(blob)

    def save(self, path):
        with open(path, "wb") as f:
            f.write(pack(*self.document()))


def pack(doc, blob):
    """The bytes of a .glb."""
    text = json.dumps(doc, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    return (struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(text) + 8 + len(blob))
            + struct.pack("<I4s", len(text), b"JSON") + text + struct.pack("<I4s", len(blob), b"BIN\x00") + blob)
