#!/usr/bin/env python3
"""Put Vasillo's submachine gun and the engineer's clips for it into the Zenith pack.

    python tools/models/character_smg.py <Zenith.zip> <Character.glb> <smg.glb> <new Zenith.zip>

- character/character.glb stays the pack's (it holds the armour, which Character.glb doesn't) and gains the clips
  CLIPS of Character.glb. Refused unless the engineer in both is the same: skeleton, body and bind pose bit for bit.
  Not taken: Character.glb's unused "Gender" shape, and its "Pistol_Fire" and "SMG_Fire-Pistol_Arm", which are the
  arms-out pose (the pistol's real one, there "Pistol_Fire-char_arm", is the pack's "Pistol_Fire" already).
- character/character-smg.glb is <smg.glb>: Vasillo's gun, as one skinned mesh (his file) or as the same mesh in its
  loose parts with attach points (what the pack has, shared with the first-person add-on). A material that blends
  (BLEND) is made to cut out (MASK): nearly all of it is opaque, and a blended gun is drawn without depth.
Every other file is copied as it is stored. The source files are only read.
"""
import argparse
import json
import struct
import zipfile

CLIPS = ("SMG_Aim", "SMG_Fire", "SMG_Movement")
CHARACTER = "character/character.glb"
SMG = "character/character-smg.glb"
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}
SIZE = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}


def read_glb(data):
    size = struct.unpack_from("<I", data, 12)[0]
    doc = json.loads(data[20:20 + size])
    at = 20 + size
    return doc, bytearray(data[at + 8:at + 8 + struct.unpack_from("<I", data, at)[0]])


def write_glb(doc, blob):
    doc["buffers"][0]["byteLength"] = len(blob)
    text = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    text += b" " * (-len(text) % 4)
    blob = bytes(blob) + b"\0" * (-len(blob) % 4)
    return (struct.pack("<III", 0x46546C67, 2, 28 + len(text) + len(blob)) + struct.pack("<II", len(text), 0x4E4F534A) + text
            + struct.pack("<II", len(blob), 0x004E4942) + blob)


def values(doc, blob, index):
    """An accessor's bytes (tightly packed, as Blender writes them)."""
    acc = doc["accessors"][index]
    view = doc["bufferViews"][acc["bufferView"]]
    if "byteStride" in view or "sparse" in acc:
        raise SystemExit("interleaved or sparse accessor: not a plain Blender export")
    at = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    return bytes(blob[at:at + acc["count"] * WIDTH[acc["type"]] * SIZE[acc["componentType"]]])


def body(doc, blob):
    """What has to be equal for a clip of one file to fit the other: joints, their rest and bind pose, the body mesh."""
    skin = doc["skins"][0]
    names = [doc["nodes"][j] for j in skin["joints"]]
    rest = [[n["name"]] + [n.get(k) for k in ("translation", "rotation", "scale")] for n in names]
    parents = {doc["nodes"][c]["name"]: n["name"] for n in names for c in n.get("children", [])}
    prim = doc["meshes"][0]["primitives"][0]
    mesh = {k: values(doc, blob, a) for k, a in prim["attributes"].items()}
    return rest, parents, values(doc, blob, skin["inverseBindMatrices"]), mesh, values(doc, blob, prim["indices"])


def add_clips(old, new):
    doc, blob = read_glb(old)
    src, src_blob = read_glb(new)
    if body(doc, blob) != body(src, src_blob):
        raise SystemExit("Character.glb isn't the pack's engineer: its clips or body need fitting first")
    have = {a["name"] for a in doc["animations"]}
    clips = {a["name"]: a for a in src["animations"]}
    node_of = {n["name"]: i for i, n in enumerate(doc["nodes"])}
    moved = {}

    def take(index):
        if index not in moved:
            acc = dict(src["accessors"][index])
            data = values(src, src_blob, index)
            blob.extend(b"\0" * (-len(blob) % 4))
            doc["bufferViews"].append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
            blob.extend(data)
            acc.pop("byteOffset", None)
            acc["bufferView"] = len(doc["bufferViews"]) - 1
            doc["accessors"].append(acc)
            moved[index] = len(doc["accessors"]) - 1
        return moved[index]

    for name in CLIPS:
        if name in have:
            raise SystemExit("the pack's character has %s already" % name)
        clip = clips[name]
        doc["animations"].append({"name": name,
            "samplers": [dict(s, input=take(s["input"]), output=take(s["output"])) for s in clip["samplers"]],
            "channels": [dict(c, target=dict(c["target"], node=node_of[src["nodes"][c["target"]["node"]]["name"]]))
                for c in clip["channels"]]})
    return write_glb(doc, blob)


def gun(data):
    """Cut-out instead of blended, and marked: Vasillo baked this gun's colours as linear values, which glTF would
    read as sRGB (nearly black). The texture stays as it is, the client reads it as marked."""
    doc, blob = read_glb(data)
    for mat in doc["materials"]:
        mat.setdefault("extras", {})["zenith_linear_base_color"] = True
        if mat.get("alphaMode") == "BLEND":
            mat["alphaMode"] = "MASK"
    return write_glb(doc, blob)


def build(pack, character, smg, out):
    with zipfile.ZipFile(pack) as src, zipfile.ZipFile(out, "x", zipfile.ZIP_STORED) as dst:
        if SMG in src.namelist():
            raise SystemExit("the pack has %s already" % SMG)
        done = False
        for info in src.infolist():
            data = src.read(info)
            if info.filename == CHARACTER:
                with open(character, "rb") as f:
                    data = add_clips(data, f.read())
                with open(smg, "rb") as f:
                    dst.writestr(SMG, gun(f.read()))
                done = True
            elif info.filename == "pack.json":
                data = data.replace(b"pickaxe, and pistol)", b"pickaxe, pistol, and submachine gun)")
            dst.writestr(info, data)
        if not done:
            raise SystemExit("no %s in the pack" % CHARACTER)


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ("pack", "character", "smg", "out"):
        args.add_argument(name)
    a = args.parse_args()
    build(a.pack, a.character, a.smg, a.out)
    print("wrote", a.out)
