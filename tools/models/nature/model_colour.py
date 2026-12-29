#!/usr/bin/env python3
"""The mean colour of the Placeholders pack's plant models, for pack.json "model_colour" (docs/MODEL-PACK-STANDARD.md).

    python tools/models/nature/model_colour.py [--check]

Prints each `grass` model's mean colour in linear light as client/shaders/decorative_model.gdshader draws it, before
its exposure: vertex colour times picture where the picture is not cut out, darker at the foot, weighted by area.
--check compares it with the pack's pack.json and exits 1 where they are apart (a model or its picture was changed).
Needs numpy and Pillow.
"""
import io
import json
import os
import struct
import sys

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pack_file import PLACEHOLDERS  # noqa: E402

TYPES = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
SAMPLES = 64  # a triangle


def linear(s):
    return np.where(s <= 0.04045, s / 12.92, ((s + 0.055) / 1.055) ** 2.4)


def primitives(path):
    """(position, colour, uv, index, picture or None) of each primitive."""
    with open(path, "rb") as f:
        data = f.read()
    n = struct.unpack("<I", data[12:16])[0]
    doc, body = json.loads(data[20:20 + n]), data[28 + n:]

    def view(i):
        v = doc["bufferViews"][i]
        return body[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]], v.get("byteStride")

    def read(i):
        a = doc["accessors"][i]
        raw, stride = view(a["bufferView"])
        kind, width = np.dtype(TYPES[a["componentType"]]), WIDTH[a["type"]]
        stride = stride or width * kind.itemsize
        at = a.get("byteOffset", 0)
        out = np.stack([np.frombuffer(raw, kind, width, at + k * stride) for k in range(a["count"])]).astype(float)
        return out / np.iinfo(kind).max if a.get("normalized") else out

    for mesh in doc["meshes"]:
        for prim in mesh["primitives"]:
            attrs = prim["attributes"]
            pos = read(attrs["POSITION"])
            colour = read(attrs["COLOR_0"])[:, :3] if "COLOR_0" in attrs else np.ones_like(pos)
            uv = read(attrs["TEXCOORD_0"]) if "TEXCOORD_0" in attrs else None
            picture = doc["materials"][prim["material"]].get("pbrMetallicRoughness", {}).get("baseColorTexture")
            if picture is not None:
                source = doc["images"][doc["textures"][picture["index"]]["source"]]
                picture = np.asarray(Image.open(io.BytesIO(view(source["bufferView"])[0])).convert("RGBA")) / 255.0
            yield pos, colour, uv, read(prim["indices"]).astype(int).reshape(-1, 3), picture


def mean(path):
    total, weight = np.zeros(3), 0.0
    corner = np.random.default_rng(1).dirichlet([1, 1, 1], SAMPLES)
    for pos, colour, uv, triangles, picture in primitives(path):
        for t in triangles:
            area = np.linalg.norm(np.cross(pos[t[1]] - pos[t[0]], pos[t[2]] - pos[t[0]])) / 2
            c, seen = corner @ colour[t], np.ones(SAMPLES)
            if picture is not None:
                at = corner @ uv[t] % 1
                texel = picture[(at[:, 1] * picture.shape[0]).astype(int) % picture.shape[0],
                                (at[:, 0] * picture.shape[1]).astype(int) % picture.shape[1]]
                c, seen = c * linear(texel[:, :3]), (texel[:, 3] > 0.4) * 1.0  # the shader's cut
            seen_dark = seen * (0.84 + 0.21 * np.clip(corner @ pos[t][:, 1] * 2.2, 0, 1))  # its shade at the foot
            total += (c * seen_dark[:, None]).sum(0) * area
            weight += seen.sum() * area
    return [round(float(v), 4) for v in total / weight]


def main():
    with open(PLACEHOLDERS / "pack.json", encoding="utf-8") as f:
        plants = json.load(f)["decoratives"]
    apart = 0
    for name, spec in plants.items():
        path = PLACEHOLDERS / "decoratives" / (name + ".glb")
        if not spec.get("grass") or not path.exists():
            continue
        now, said = mean(path), spec.get("model_colour")
        wrong = said is None or max(abs(a - b) for a, b in zip(now, said)) > 0.002
        apart += wrong
        print("%-20s %s%s" % (name, now, "   pack.json says %s" % said if wrong else ""))
    return 1 if apart and "--check" in sys.argv[1:] else 0


if __name__ == "__main__":
    sys.exit(main())
