#!/usr/bin/env python3
"""Store base colour pictures that a pack's models hold in linear values as sRGB, as glTF asks.

    python tools/models/pack_srgb.py <pack.zip> <new pack.zip>

Blender's glTF export writes a 16-bit base colour that it joins with a separate alpha picture without encoding it; read
as sRGB, as every glTF reader does, it is much too dark. Only the encoding of the colours below changes: no shape, no
other picture, no alpha. A science pack's glass (its see-through texels) keeps the values it has, so it looks as before.
The gun in character-smg.glb isn't here: Zenith reads it as linear by its own mark (character_smg.py).
Run it once on a pack: a second run would encode the colours twice, and is refused by a mark in the material's extras.
"""
import argparse
import io
import zipfile

import numpy as np
from PIL import Image

from character_smg import read_glb, write_glb

MARK = "zenith_srgb_encoded"
# model in the pack: (its material, whether its see-through texels are glass and stay)
MODELS = {
    "items/automation-science-pack.glb": ("Automation_Science", True),
    "items/logistic-science-pack.glb": ("Logistic_Science", True),
    "items/military-science-pack.glb": ("Military_Science", True),
    "items/chemical-science-pack.glb": ("Chemical_Science", True),
    "items/flamethrower-ammo.glb": ("flamethrower-ammo", False),
    "gun-turret.glb": ("Belt", False),
    "electric-mining-drill-wet.glb": ("Electric_Drill_Liquid_Attachment", False),
}
GLASS_BELOW = 250  # alpha


def encoded(png, keep_glass):
    """The picture with its linear colours as sRGB; its alpha as it is."""
    image = Image.open(io.BytesIO(png))
    if image.mode not in ("RGB", "RGBA"):
        raise SystemExit("a picture of mode %s isn't handled" % image.mode)
    linear = np.arange(256) / 255.0
    table = np.where(linear <= 0.0031308, linear * 12.92, 1.055 * np.maximum(linear, 1e-9) ** (1 / 2.4) - 0.055)
    table = np.rint(table * 255.0).astype(np.uint8)
    old = np.array(image)
    new = old.copy()
    new[..., :3] = table[old[..., :3]]
    if keep_glass:
        glass = old[..., 3] < GLASS_BELOW
        new[glass] = old[glass]
    out = io.BytesIO()
    Image.fromarray(new, image.mode).save(out, "PNG", optimize=True)
    return out.getvalue()


def convert(glb, name, keep_glass):
    doc, blob = read_glb(glb)
    material = next((m for m in doc["materials"] if m["name"] == name), None)
    if material is None:
        raise SystemExit("no material %s" % name)
    if material.get("extras", {}).get(MARK):
        raise SystemExit("%s is encoded already" % name)
    picture = doc["textures"][material["pbrMetallicRoughness"]["baseColorTexture"]["index"]]["source"]
    for other in doc["materials"]:
        slots = [other.get(k) for k in ("normalTexture", "occlusionTexture", "emissiveTexture")]
        pbr = other.get("pbrMetallicRoughness", {})
        slots += [pbr.get("metallicRoughnessTexture"), pbr.get("baseColorTexture") if other is not material else None]
        if any(s and doc["textures"][s["index"]]["source"] == picture for s in slots):
            raise SystemExit("%s: the picture is used for something else too" % name)
    material.setdefault("extras", {})[MARK] = True
    target = doc["images"][picture]["bufferView"]
    parts, at = [], 0
    for i, view in enumerate(doc["bufferViews"]):
        start = view.get("byteOffset", 0)
        data = bytes(blob[start:start + view["byteLength"]])
        if i == target:
            data = encoded(data, keep_glass)
        view["byteOffset"], view["byteLength"] = at, len(data)
        data += b"\0" * (-len(data) % 4)
        parts.append(data)
        at += len(data)
    return write_glb(doc, b"".join(parts))


def build(pack, out, models=None):
    models = MODELS if models is None else models
    with zipfile.ZipFile(pack) as src, zipfile.ZipFile(out, "x", zipfile.ZIP_STORED) as dst:
        missing = set(models) - set(src.namelist())
        if missing:
            raise SystemExit("not in the pack: %s" % ", ".join(sorted(missing)))
        for info in src.infolist():
            data = src.read(info)
            if info.filename in models:
                data = convert(data, *models[info.filename])
            dst.writestr(info, data)


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("pack")
    args.add_argument("out")
    a = args.parse_args()
    build(a.pack, a.out)
    print("wrote", a.out)
