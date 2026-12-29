#!/usr/bin/env python3
"""Give one model of a pack the texture filters (Blender's Linear or Closest) of its maker's newer export.

    python tools/models/pack_sampler.py <pack.zip> <model.glb in the pack> <newer export.glb> <new pack.zip>

Only the glTF samplers are taken; all else of the pack's model stays as it is, its extras included. Refused unless both
files have the same pictures (bit for bit), textures and materials. The source files are only read.
"""
import argparse
import zipfile

from character_smg import read_glb, write_glb


def looks(doc, blob):
    """What the samplers belong to: the pictures' bytes, the textures and the materials."""
    pictures = []
    for image in doc["images"]:
        view = doc["bufferViews"][image["bufferView"]]
        at = view.get("byteOffset", 0)
        pictures.append(bytes(blob[at:at + view["byteLength"]]))
    return pictures, doc["textures"], doc["materials"]


def resample(old, new):
    doc, blob = read_glb(old)
    src, src_blob = read_glb(new)
    if looks(doc, blob) != looks(src, src_blob):
        raise SystemExit("the newer export has other pictures or materials: it has to be fitted whole, not by its filters")
    doc["samplers"] = src["samplers"]
    return write_glb(doc, blob)


def build(pack, model, export, out):
    with zipfile.ZipFile(pack) as src, zipfile.ZipFile(out, "x", zipfile.ZIP_STORED) as dst:
        if model not in src.namelist():
            raise SystemExit("no %s in the pack" % model)
        for info in src.infolist():
            data = src.read(info)
            if info.filename == model:
                with open(export, "rb") as f:
                    data = resample(data, f.read())
            dst.writestr(info, data)


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ("pack", "model", "export", "out"):
        args.add_argument(name)
    a = args.parse_args()
    build(a.pack, a.model, a.export, a.out)
    print("wrote", a.out)
