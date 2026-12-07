"""Tests tools/models/compress_pack.py on fixture .glb files made here: pictures become WebP by role
(colour lossy and close, normal/metallic-roughness lossless and exact), EXT_texture_webp used and
required, textures pointing at their picture through the extension, every other buffer view's bytes
unchanged and at the same offset modulo 16, the JSON's other values unchanged, a picture whose WebP
would be bigger kept as it was, --max-size only in small models, a zip's other files copied as they
are and in order, and package.py's --pack-textures (webp converts, png leaves the files as they are).

    python tools/models/test_compress_pack.py
"""
import io
import json
import pathlib
import random
import struct
import sys
import tempfile
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / "release"))
import compress_pack  # noqa: E402

from PIL import Image  # noqa: E402

FAILS = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        FAILS.append(what)


def png(img):
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return buf.getvalue()


def colour_picture(w=320, h=320):
    """A smooth gradient with a little noise: big as PNG, as a modeller's painted picture is."""
    rnd = random.Random(w * 7 + h)
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            n = rnd.randint(-6, 6)
            px[x, y] = (min(255, max(0, x * 255 // w + n)), min(255, max(0, y * 255 // h + n)), 128 + n)
    return img


def data_picture(w=128, h=128):
    """Normal-map-like blues with noise (a baked normal map's grain)."""
    rnd = random.Random(w * 13 + h)
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = (128 + rnd.randint(-20, 20), 128 + rnd.randint(-20, 20), 235 + rnd.randint(0, 20))
    return img


def make_glb(pictures, span=1.0, extra_pictures=()):
    """A .glb: a mesh (positions, odd-sized index view to test alignment), pictures
    [(role, PIL image)] as base colour / normal / metallicRoughness, extra unused PNG bytes as pictures."""
    bin_ = bytearray()
    views = []

    def view(data, align=4):
        bin_.extend(b"\0" * (-len(bin_) % align))
        views.append({"buffer": 0, "byteOffset": len(bin_), "byteLength": len(data)})
        bin_.extend(data)
        return len(views) - 1

    pos = struct.pack("<12f", 0, 0, 0, span, 0, 0, 0, 0, span, span, 0, span)
    accessors = [{"bufferView": view(pos), "componentType": 5126, "count": 4, "type": "VEC3",
                  "min": [0, 0, 0], "max": [span, 0, span]}]
    images, textures, mat = [], [], {"name": "M", "pbrMetallicRoughness": {"metallicFactor": 0.25}}
    for role, img in pictures:
        images.append({"bufferView": view(png(img)), "mimeType": "image/png", "name": role})
        textures.append({"sampler": 0, "source": len(images) - 1})
        info = {"index": len(textures) - 1}
        if role == "base":
            mat["pbrMetallicRoughness"]["baseColorTexture"] = info
        elif role == "normal":
            mat["normalTexture"] = dict(info, scale=1.0)
        else:
            mat["pbrMetallicRoughness"]["metallicRoughnessTexture"] = info
        # mesh data between pictures: shifts must keep it aligned
        accessors.append({"bufferView": view(struct.pack("<3H", 0, 1, 2), 2), "componentType": 5123, "count": 3, "type": "SCALAR"})
    for data in extra_pictures:
        images.append({"bufferView": view(data), "mimeType": "image/png"})
        textures.append({"source": len(images) - 1})
    idx = struct.pack("<6I", 0, 2, 1, 1, 2, 3)
    accessors.append({"bufferView": view(idx), "componentType": 5125, "count": 6, "type": "SCALAR"})
    bin_.extend(b"\0" * (-len(bin_) % 4))
    doc = {"asset": {"version": "2.0", "generator": "test"}, "scene": 0, "scenes": [{"nodes": [0]}],
           "nodes": [{"name": "body", "mesh": 0, "extras": {"k": 1.1}}],
           "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": len(accessors) - 1, "material": 0}]}],
           "materials": [mat], "samplers": [{"magFilter": 9729}], "images": images, "textures": textures,
           "accessors": accessors, "bufferViews": views, "buffers": [{"byteLength": len(bin_)}],
           "animations": [], "extensionsUsed": ["KHR_materials_emissive_strength"]}
    return compress_pack.write_glb(doc, bytes(bin_))


def view_bytes(doc, binary, vi):
    v = doc["bufferViews"][vi]
    s = v.get("byteOffset", 0)
    return binary[s:s + v["byteLength"]]


def decoded(doc, binary, i):
    return Image.open(io.BytesIO(view_bytes(doc, binary, doc["images"][i]["bufferView"]))).convert("RGB")


def test_roles_and_layout():
    base, normal, mr = colour_picture(), data_picture(), data_picture(64, 64)
    src = make_glb([("base", base), ("normal", normal), ("mr", mr)])
    out, stats = compress_pack.compress_glb(src)
    d0, b0 = compress_pack.read_glb(src)
    d1, b1 = compress_pack.read_glb(out)
    check(stats["converted"] == 3 and stats["pictures"] == 3, f"three pictures converted ({stats})")
    check(len(out) < len(src), f"smaller: {len(src)} -> {len(out)} bytes")
    check("EXT_texture_webp" in d1["extensionsUsed"] and "EXT_texture_webp" in d1["extensionsRequired"]
          and "KHR_materials_emissive_strength" in d1["extensionsUsed"], "EXT_texture_webp used and required, others kept")
    check(all(im["mimeType"] == "image/webp" for im in d1["images"]), "every picture image/webp")
    check(all("source" not in t and t["extensions"]["EXT_texture_webp"]["source"] == i for i, t in enumerate(d1["textures"])),
          "textures point at their picture through EXT_texture_webp, no plain source")
    check(all(view_bytes(d1, b1, im["bufferView"])[:4] == b"RIFF" for im in d1["images"]), "the pictures' bytes are WebP")
    pics = {im["bufferView"] for im in d0["images"]}
    same = all(view_bytes(d0, b0, k) == view_bytes(d1, b1, k) for k in range(len(d0["bufferViews"])) if k not in pics)
    check(same, "every other buffer view's bytes unchanged")
    aligned = all(d0["bufferViews"][k].get("byteOffset", 0) % 16 == d1["bufferViews"][k].get("byteOffset", 0) % 16
                  for k in range(len(d0["bufferViews"])) if k not in pics)
    check(aligned, "every other buffer view at the same offset modulo 16")
    check(d1["buffers"][0]["byteLength"] == len(b1) and len(b1) % 4 == 0, "buffer length = binary chunk, 4-aligned")
    for key in ("accessors", "meshes", "nodes", "materials", "samplers", "asset", "animations", "scenes"):
        check(d0[key] == d1[key], f"{key} unchanged")
    for i, ref in ((1, normal), (2, mr)):
        check(decoded(d1, b1, i).tobytes() == ref.tobytes(), f"data picture {i} lossless, pixel for pixel")
    got = decoded(d1, b1, 0)
    err = sum(abs(a - b) for a, b in zip(got.tobytes(), base.tobytes())) / (base.width * base.height * 3)
    check(got.size == base.size and 0 < err < 4.0, f"colour picture lossy, close (mean error {err:.2f} of 255)")
    again, s2 = compress_pack.compress_glb(out)
    check(again == out and s2["converted"] == 0, "a converted file is left as it is")


def test_small_lossless():
    """Colour pictures of 256 px or less come back pixel for pixel; larger ones lossy."""
    small = colour_picture(128, 128)
    out, _ = compress_pack.compress_glb(make_glb([("base", small)]))
    d, b = compress_pack.read_glb(out)
    check(d["images"][0]["mimeType"] == "image/webp" and decoded(d, b, 0).tobytes() == small.tobytes(),
          "a 128 px colour picture is lossless WebP")
    big = colour_picture()
    out, _ = compress_pack.compress_glb(make_glb([("base", big)]))
    d, b = compress_pack.read_glb(out)
    check(decoded(d, b, 0).tobytes() != big.tobytes(), "a 320 px colour picture is lossy")


def test_bigger_kept():
    """A picture whose WebP would not be smaller stays PNG (encode_webp made to return a bigger one for it)."""
    first = colour_picture(64, 64)
    second = png(data_picture(32, 32))
    src = make_glb([("base", first)], extra_pictures=[second])
    real = compress_pack.encode_webp

    def fake(data, role, quality, max_size=None):
        return (data + b"x" * 10, None) if data == second else real(data, role, quality, max_size)

    compress_pack.encode_webp = fake
    try:
        out, stats = compress_pack.compress_glb(src)
    finally:
        compress_pack.encode_webp = real
    d1, b1 = compress_pack.read_glb(out)
    kept = d1["images"][1]
    check(stats["converted"] == 1 and kept["mimeType"] == "image/png" and view_bytes(d1, b1, kept["bufferView"]) == second
          and d1["textures"][1].get("source") == 1 and "extensions" not in d1["textures"][1],
          "a picture whose WebP isn't smaller stays PNG with its plain source")
    check(d1["images"][0]["mimeType"] == "image/webp", "the other picture of that file still WebP")


def test_max_size():
    big = colour_picture(512, 512)
    small_model = make_glb([("base", big)], span=1.0)
    large_model = make_glb([("base", big)], span=6.0)
    for name, data, want in (("small.glb", small_model, (256, 256)), ("large.glb", large_model, (512, 512))):
        out = compress_pack._job((name, data, 90, 256, 2.0))[1]
        d, b = compress_pack.read_glb(out)
        check(decoded(d, b, 0).size == want, f"--max-size 256: {name} picture {want}")
    out = compress_pack._job(("big.glb", large_model, 90, None, 2.0))[1]
    d, b = compress_pack.read_glb(out)
    check(decoded(d, b, 0).size == (512, 512), "without --max-size nothing is scaled")


def test_zip_and_package():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        src, dst = tmp / "in.zip", tmp / "out.zip"
        glb = make_glb([("base", colour_picture()), ("normal", data_picture())])
        with zipfile.ZipFile(src, "w", zipfile.ZIP_STORED) as z:
            z.writestr("pack.json", "{}")
            z.writestr("a.glb", glb)
            z.writestr("character/mask.png", b"not touched")
            z.writestr("items/b.glb", glb)
        t = compress_pack.compress_zip(str(src), str(dst), workers=2, log=None)
        with zipfile.ZipFile(dst) as z:
            names = z.namelist()
            check(names == ["pack.json", "a.glb", "character/mask.png", "items/b.glb"], f"same entries, same order ({names})")
            check(z.read("character/mask.png") == b"not touched" and z.read("pack.json") == b"{}", "other files copied as they are")
            check(all(i.compress_type == zipfile.ZIP_STORED for i in z.infolist()), "stored, not deflated")
            check(z.read("a.glb") == compress_pack.compress_glb(glb)[0], "the zip's .glb is compress_glb's")
        check(t["glb"] == 2 and t["converted"] == 4 and t["out_bytes"] < t["in_bytes"], f"totals ({t})")
        import package  # noqa: E402
        models = tmp / "models"
        (models / "items").mkdir(parents=True)
        (models / "m.glb").write_bytes(glb)
        (models / "items" / "i.glb").write_bytes(glb)
        for mode in ("webp", "png"):
            out = tmp / f"Zenith-{mode}.zip"
            package.default_zip(package.bundled_models(models), out, mode)
            with zipfile.ZipFile(out) as z:
                m = z.read("m.glb")
                doc, _ = compress_pack.read_glb(m)
                webp = "EXT_texture_webp" in doc.get("extensionsRequired", [])
                check(webp == (mode == "webp") and (m == glb) == (mode == "png"),
                      f"package.py --pack-textures {mode}: {'WebP' if webp else 'the modeller file as it is'}")
                check("items/i.glb" in z.namelist() and "pack.json" in z.namelist(), f"--pack-textures {mode}: items/ and pack.json in")
        try:
            package.default_zip([], tmp / "x.zip", "jpeg")
            check(False, "an unknown --pack-textures refused")
        except ValueError:
            check(True, "an unknown --pack-textures refused")


if __name__ == "__main__":
    test_roles_and_layout()
    test_small_lossless()
    test_bigger_kept()
    test_max_size()
    test_zip_and_package()
    print(f"{len(FAILS)} failure(s)")
    sys.exit(1 if FAILS else 0)
