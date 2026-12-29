"""pack_srgb.py: a base colour picture held in linear values is stored as sRGB, and nothing else of the pack changes."""
import io
import os
import sys
import tempfile
import zipfile

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pack_srgb  # noqa: E402
from character_smg import read_glb, write_glb  # noqa: E402


def png(pixels):
    out = io.BytesIO()
    Image.fromarray(np.array([pixels], np.uint8)).save(out, "PNG")
    return out.getvalue()


def model(colours, metal_uses_colours=False):
    normal, tail = b"\x01\x02\x03", b"last"
    parts, views, at = [], [], 0
    for data in (normal, colours, tail):
        views.append({"buffer": 0, "byteOffset": at, "byteLength": len(data)})
        data += b"\0" * (-len(data) % 4)
        parts.append(data)
        at += len(data)
    pbr = {"baseColorTexture": {"index": 0}}
    if metal_uses_colours:
        pbr["metallicRoughnessTexture"] = {"index": 0}
    return write_glb({"asset": {"version": "2.0"}, "buffers": [{}], "bufferViews": views,
        "images": [{"bufferView": 0}, {"bufferView": 1}], "textures": [{"source": 1}, {"source": 0}],
        "materials": [{"name": "Pack", "pbrMetallicRoughness": pbr, "normalTexture": {"index": 1}}]}, b"".join(parts))


def view(doc, blob, i):
    v = doc["bufferViews"][i]
    return bytes(blob[v["byteOffset"]:v["byteOffset"] + v["byteLength"]])


def refused(fn, why):
    try:
        fn()
    except SystemExit:
        return
    raise AssertionError(why)


def main():
    old = model(png([[0, 1, 55, 255], [255, 128, 17, 255], [78, 78, 78, 166]]))
    for keep_glass, glass in ((True, [78, 78, 78, 166]), (False, [150, 150, 150, 166])):
        with tempfile.TemporaryDirectory() as tmp:
            pack, out = os.path.join(tmp, "pack.zip"), os.path.join(tmp, "out.zip")
            with zipfile.ZipFile(pack, "w") as z:
                z.writestr("a.glb", old)
                z.writestr("other.glb", b"kept")
            pack_srgb.build(pack, out, {"a.glb": ("Pack", keep_glass)})
            with zipfile.ZipFile(out) as z:
                assert z.read("other.glb") == b"kept"
                new = z.read("a.glb")
        doc, blob = read_glb(new)
        assert view(doc, blob, 0) == b"\x01\x02\x03" and view(doc, blob, 2) == b"last"
        got = np.array(Image.open(io.BytesIO(view(doc, blob, 1))))[0].tolist()
        assert got == [[0, 13, 128, 255], [255, 188, 73, 255], glass], got
        refused(lambda: pack_srgb.convert(new, "Pack", keep_glass), "a second run has to be refused")
    refused(lambda: pack_srgb.convert(model(png([[1, 2, 3, 255]]), True), "Pack", False), "a shared picture has to be refused")
    print("test_pack_srgb: PASS")


if __name__ == "__main__":
    main()
