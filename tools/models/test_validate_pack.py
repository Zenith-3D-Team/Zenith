"""Tests tools/models/validate_pack.py and that the model pack standard's parts say the same thing:

- a clean pack passes as a folder and as a zip, and a pack with every model reaches Complete + Space Age;
- every rule of the validator is broken once by a small pack made here, and reported by its number;
- the rule tables of docs/MODEL-PACK-STANDARD.md list the validator's rules, with the same levels;
- pack.schema.json has the fields of the page and the ranges of client/scripts/world/model_motion.gd;
- with the `jsonschema` package installed (not needed), the validator's own schema reader agrees with it;
- a mod's machines are measured by `sizes` in pack.json;
- the starter pack meets Standard.

    python3 tools/models/test_validate_pack.py
"""

import base64
import copy
import io
import json
import math
import os
import re
import struct
import sys
import tempfile
import zipfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import glb_write  # noqa: E402
import validate_pack  # noqa: E402

PAGE = open(os.path.join(ROOT, "docs", "MODEL-PACK-STANDARD.md"), encoding="utf-8").read()
SCHEMA = json.load(open(os.path.join(HERE, "pack.schema.json"), encoding="utf-8"))
ENTITIES = json.load(open(os.path.join(HERE, "pack_entities.json"), encoding="utf-8"))
failures = []


def expect(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failures.append(what)


# --- Fixtures ------------------------------------------------------------------------------------

PICTURE = glb_write.png(4, 4, [150] * 48)
OTHER = glb_write.png(4, 4, [128, 128, 255] * 16)
INFO = {"id": "test-pack", "name": "Test Pack", "version": "1.0.0", "author": "Nobody", "licence": "CC0-1.0",
        "summary": "A pack for a test", "preview": ["preview.png"], "shading": "pbr"}


def block(model, name, lo, hi, material="paint", parent=None):
    """A box part from `lo` to `hi`, its origin at the model's."""
    part = glb_write.Part(name)
    (x0, y0, z0), (x1, y1, z1) = lo, hi
    uv = [(0, 0), (1, 0), (1, 1), (0, 1)]
    for points in ([(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)], [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)],
                   [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)], [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)],
                   [(x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0)], [(x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)]):
        part.face(material, points, uv)
    return model.add(part, parent)


def ktx(wide, unpacked=64):
    """The start of a KTX2 picture whose one level unpacks to `unpacked` bytes."""
    return (b"\xabKTX 20\xbb\r\n\x1a\n" + struct.pack("<9I", 0, 1, wide, wide, 0, 0, 1, 1, 2) + bytes(32)
            + struct.pack("<3Q", 104, 16, unpacked) + bytes(16))


def model(wide=1.8, deep=None, tall=1.0, material="paint", picture=PICTURE):
    m = glb_write.Model("a test")
    m.materials[material] = {"pbrMetallicRoughness": {"baseColorTexture": {"index": m.image(picture)}}}
    x, z = wide / 2, (deep or wide) / 2
    block(m, "body", (-x, 0, -z), (x, tall, z), material)
    return m


def glb(m, edit=None):
    doc, blob = m.document()
    if edit:
        edit(doc)
    return glb_write.pack(doc, blob)


class Memory(validate_pack.Pack):
    """A pack that is never written to disk."""

    def __init__(self, files):
        self.data, self.zip, self.infos, self.path = files, None, {}, "test-pack"
        self.files = {k: len(v) for k, v in files.items()}

    def read(self, name):
        return self.data[name]


def files_of(info=None, **models):
    """The files of a clean pack: a furnace, and `models` by name (`_` for `-`)."""
    out = {"pack.json": json.dumps(dict(INFO, **(info or {}))).encode(), "preview.png": PICTURE, "LICENSE.txt": b"CC0"}
    if not models:
        out["stone-furnace.glb"] = glb(model())
    out.update({"%s.glb" % k.replace("_", "-"): v for k, v in models.items()})
    return out


def check(files, factorio=None):
    return validate_pack.Validator(Memory(files), factorio).run()


def opened(path):
    pack = validate_pack.Pack(path)
    v = validate_pack.Validator(pack).run()
    pack.close()
    return v


def rules(v):
    return {f[2] for f in v.found}


def without(files, name):
    return {k: v for k, v in files.items() if k != name}


# --- A clean pack ----------------------------------------------------------------------------------

def folder_and_zip():
    clean = files_of()
    with tempfile.TemporaryDirectory() as tmp:
        folder = os.path.join(tmp, "test-pack")
        os.makedirs(folder)
        zips = {"test-pack.zip": "", "nested.zip": "test-pack/"}
        for name, data in clean.items():
            with open(os.path.join(folder, name), "wb") as f:
                f.write(data)
        for name, top in zips.items():
            with zipfile.ZipFile(os.path.join(tmp, name), "w", zipfile.ZIP_DEFLATED) as z:
                for n, data in clean.items():
                    z.writestr(top + n, data)
        for name in ["test-pack", *zips]:
            v = opened(os.path.join(tmp, name))
            found = rules(v) - {"R3.1", "R3.2", "R13.2"}
            expect(v.level() == "standard" and not found, "a clean pack meets Standard as %s (%s)" % (name, found or "nothing found"))
        said = io.StringIO()
        out, sys.stdout = sys.stdout, said
        try:
            low = validate_pack.main([folder, "--level", "standard"])
            high = validate_pack.main([folder, "--level", "complete", "--json"])
            with open(os.path.join(tmp, "broken.zip"), "wb") as f:
                f.write(b"PK no")
            broken = validate_pack.main([os.path.join(tmp, "broken.zip")])
        finally:
            sys.stdout = out
        expect(low == 0 and high == 1 and broken == 1, "the exit code follows --level, and a broken zip fails")
        expect("test-pack: meets Standard" in said.getvalue() and '"rule": "R3.1"' in said.getvalue(), "the report and --json say it")


def every_model():
    """A box for every model a pack can have is a complete pack; without one belt it isn't."""
    base, space = {}, {}
    for group in ENTITIES["groups"]:
        for e in group["entities"]:
            if "scale" in e:
                continue  # drawn from its family's big one
            source = e.get("drawn_as") or e.get("recoloured") or e["name"]
            for piece in ([""] if e["plain"] else []) + e["pieces"]:
                spec = ENTITIES["limits"].get(e["name"] + piece) or ENTITIES["limits"].get(source + piece) or {"size": [1, 1]}
                made = glb(model(*spec["size"], material="belt_surface"))
                (base if e["set"] == "base" else space)[e["name"] + piece + ".glb"] = made
    start = without(files_of(), "stone-furnace.glb")
    v = check({**start, **base})
    left = [f for f in v.found if f[0] != "advice" and f[2] != "R3.2"]
    expect(v.level() == "complete" and not left, "a pack with a model of everything in the base game is Complete %s" % left[:3])
    v = check({**start, **base, **space})
    left = [f for f in v.found if f[0] != "advice"]
    expect(v.level() == "space-age" and not left, "with Space Age's as well it reaches the top level %s" % left[:3])
    v = check(without({**start, **base}, "transport-belt.glb"))
    expect(v.level() != "complete" and "R9.1" in rules(v), "one missing piece is noticed")


# --- Every rule broken once --------------------------------------------------------------------------

def edited(edit, **size):
    return files_of(stone_furnace=glb(model(**size), edit))


def first(doc):
    return doc["meshes"][0]["primitives"][0]


def moving(name="anim_spin_gear", at=(0.5, 1.2, 0.5), action=None, times=(0.0, 1.0), turns=((0, 0, 0, 1), (0, 0, 0, 1)), edit=None,
           info=None):
    """A furnace with a part on it, and with `action` a clip that turns the part."""
    m = model()
    part = block(m, name, (-0.2, -0.1, -0.2), (0.2, 0.1, 0.2))
    part.origin = at
    for a in [action] if isinstance(action, str) else action or []:
        m.animations.append({"name": a, "tracks": [(name, "rotation", list(times), list(turns))]})
    return files_of(info, stone_furnace=glb(m, edit))


def inserter(edit=None, bones=("Lower Arm", "Upper Arm", "Pincer1")):
    m = model(0.8)
    for b in bones:
        m.add(glb_write.Part(b))

    doc, blob = m.document()
    count = doc["accessors"][first(doc)["attributes"]["POSITION"]]["count"]
    for key, kind, row in (("JOINTS_0", 5121, bytes(4)), ("WEIGHTS_0", 5126, struct.pack("<4f", 1, 0, 0, 0))):
        doc["bufferViews"].append({"buffer": 0, "byteOffset": len(blob), "byteLength": count * len(row)})
        doc["accessors"].append({"bufferView": len(doc["bufferViews"]) - 1, "componentType": kind, "count": count, "type": "VEC4"})
        first(doc)["attributes"][key] = len(doc["accessors"]) - 1
        blob += row * count
    doc["buffers"][0]["byteLength"] = len(blob)
    doc["skins"] = [{"joints": list(range(1, 1 + len(bones)))}]
    doc["nodes"][0]["skin"] = 0
    if edit:
        edit(doc)
    return files_of(inserter=glb_write.pack(doc, blob))


def picture_of(width, height, kind=b"PNG"):
    """A picture's header alone: the size is all the validator reads."""
    if kind == b"DDS":
        return b"DDS " + bytes(60)
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sIIBBBBB", 13, b"IHDR", width, height, 8, 2, 0, 0, 0) + bytes(40)


def textured(picture):
    return files_of(stone_furnace=glb(model(picture=picture)))


def put(doc, path, value):
    for key in path[:-1]:
        doc = doc[key]
    doc[path[-1]] = value


def many_triangles(doc):
    """The model's box 7,600 times over, in four objects."""
    doc["meshes"][0]["primitives"] *= 1900
    for i in range(3):
        doc["scenes"][0]["nodes"].append(len(doc["nodes"]))
        doc["nodes"].append({"name": "twin%d" % i, "mesh": 0})


def setting(*path_and_value):
    return lambda doc: put(doc, path_and_value[:-1], path_and_value[-1])


def with_file(name, data=b"x"):
    return dict(files_of(), **{name: data})


def second_object(doc):
    doc["nodes"].append({"name": "stone-furnace_LOD1", "mesh": 0})
    doc["scenes"][0]["nodes"].append(len(doc["nodes"]) - 1)


def nested():
    m = model()
    outer = block(m, "anim_spin_gear", (-0.2, 1, -0.2), (0.2, 1.2, 0.2))
    block(m, "anim_spin_fan", (-0.1, 1.2, -0.1), (0.1, 1.3, 0.1), parent=outer)
    return files_of(stone_furnace=glb(m))


def item(wide=0.3, objects=1, name="items/iron-plate.glb"):
    m = model(wide, tall=0.1)
    for i in range(1, objects):
        block(m, "more %d" % i, (-0.1, 0, -0.1), (0.1, 0.1, 0.1))
    return dict(files_of(), **{name: glb(m)})


def two_materials(doc):
    first_mesh = doc["meshes"][0]["primitives"]
    first_mesh.append(copy.deepcopy(first_mesh[0]))


def vertex_paint(doc):
    a = first(doc)["attributes"]
    a.update(COLOR_0=a["NORMAL"], TEXCOORD_1=a["TEXCOORD_0"])


def normal_from_base(doc):
    doc["materials"][0]["normalTexture"] = {"index": 0}


def specular(doc):
    doc["extensionsUsed"] = ["KHR_materials_pbrSpecularGlossiness"]
    doc["materials"][0]["extensions"] = {"KHR_materials_pbrSpecularGlossiness": {}}


def need(extension):
    return lambda doc: doc.update(extensionsUsed=[extension], extensionsRequired=[extension])


def info_without(key):
    return dict(files_of(), **{"pack.json": json.dumps({k: v for k, v in INFO.items() if k != key}).encode()})


PIPE_PIECES = ["pipe-" + s for s in ENTITIES["pipe_shapes"]]
TURNED = "steam-engine"  # an entity that stands two ways
BROKEN = {
    "R2.1": lambda: without(files_of(), "stone-furnace.glb"),
    "R2.2": lambda: without(files_of(), "pack.json"),
    "R2.3": lambda: files_of(stone_furnaec=glb(model())),
    "R2.4": lambda: with_file("more/stone-furnace.glb", glb(model())),
    "R2.5": lambda: with_file("con.txt"),
    "R2.6": lambda: dict(files_of(), **{"Boiler.glb": glb(model(2.8, 1.8))}),
    "R2.7": lambda: with_file("install.exe"),
    "R2.9": lambda: with_file("furnace.blend"),
    "R3.1": files_of,
    "R3.2": files_of,
    "R4.1": lambda: dict(files_of(), **{"pack.json": b"{ name: }"}),
    "R4.2": lambda: info_without("author"),
    "R4.3": lambda: files_of({"shading": "shiny"}),
    "R4.4": lambda: files_of({"shadnig": "pbr"}),
    "R4.5": lambda: files_of({"version": "1.0"}),
    "R4.6": lambda: files_of({"id": "Zenith"}),
    "R4.7": lambda: info_without("summary"),
    "R4.8": lambda: info_without("preview"),
    "R4.9": lambda: files_of({"preview": ["shot.png"]}),
    "R4.10": lambda: files_of({"sizes": {"boiler": [3, 2]}}),
    "R5.1": lambda: files_of(stone_furnace=b"glTF not really a model"),
    "R5.2": lambda: with_file("boiler.gltf", json.dumps(model(2.8, 1.8).document()[0]).encode()),
    "R5.3": lambda: edited(need("KHR_draco_mesh_compression")),
    "R5.4": lambda: edited(setting("meshes", 0, "primitives", 0, "mode", 5)),
    "R5.5": lambda: edited(None, wide=192.0),
    "R5.6": lambda: edited(setting("nodes", 0, "translation", [3, 0, 0])),
    "R5.7": lambda: edited(setting("nodes", 0, "translation", [0, 0.2, 0])),
    "R5.9": lambda: edited(many_triangles),
    "R5.10": lambda: edited(setting("nodes", 0, "scale", [-1, 1, 1])),
    "R5.11": lambda: edited(setting("nodes", 0, "scale", [1.01, 1, 1])),
    "R5.12": lambda: edited(second_object),
    "R5.14": lambda: edited(lambda doc: first(doc)["attributes"].pop("NORMAL")),
    "R6.1": lambda: textured(ktx(4)),
    "R6.2": lambda: edited(setting("images", 0, {"uri": "paint.png"})),
    "R6.3": lambda: textured(picture_of(300, 200)),
    "R6.4": lambda: textured(picture_of(4096, 4096)),
    "R6.5": lambda: textured(picture_of(2048, 2048)),
    "R6.6": lambda: edited(lambda doc: first(doc)["attributes"].pop("TEXCOORD_0")),
    "R6.7": lambda: edited(setting("materials", 0, "pbrMetallicRoughness", "baseColorTexture", "texCoord", 1)),
    "R6.8": lambda: edited(normal_from_base),
    "R7.1": lambda: edited(specular),
    "R7.2": lambda: edited(setting("extensionsUsed", ["KHR_materials_clearcoat"])),
    "R7.3": lambda: edited(setting("materials", 0, "alphaMode", "BLEND")),
    "R7.5": lambda: edited(vertex_paint),
    "R8.1": lambda: moving("anim_wobble"),
    "R8.2": lambda: files_of(stone_furnace=glb(_off_axle())),
    "R8.3": nested,
    "R8.4": lambda: moving("Arm", action=["one", "two"]),
    "R8.5": lambda: inserter(lambda doc: first(doc)["attributes"].update(
        {k + "_1": first(doc)["attributes"][k + "_0"] for k in ("JOINTS", "WEIGHTS")})),
    "R8.6": lambda: moving("Arm", action="blink", times=(0.0, 0.01)),
    "R8.7": lambda: moving("Arm", action="jump", turns=((0, 0, 0, 1), (0, 0.7071, 0, 0.7071))),
    "R8.8": lambda: edited(lambda doc: first(doc).update(targets=[{}])),
    "R8.9": lambda: files_of({"animations": {"stone-furnace": {"nodes": {"Wheel": "spin_wheel"}}}}),
    "R8.10": lambda: inserter(bones=("Lower Arm", "Elbow")),
    "R8.11": lambda: inserter(two_materials),
    "R8.12": lambda: files_of(small_biter=glb(model(0.6))),
    "R8.13": lambda: {k.replace("stone-furnace", "logistic-robot"): v for k, v in moving("Arm", action="idle").items()},
    "R8.14": lambda: moving("anim_spin_dril"),
    "R8.15": lambda: files_of(burner_inserter=glb(model(0.8)), inserter_arm_basic_upper=glb(model(0.1)), inserter_arm_basic_hand_open=glb(model(0.1))),
    "R9.1": lambda: files_of(**{p: glb(model(1.0)) for p in PIPE_PIECES[:-1]}),
    "R9.2": lambda: files_of(burner_mining_drill=glb(model(1.8)), burner_mining_drill_east=glb(model(1.8))),
    "R9.3": lambda: files_of(transport_belt=glb(model(1.0, tall=0.2))),
    "R9.4": lambda: files_of(**{p: glb(model(0.6)) for p in PIPE_PIECES}),
    "R9.5": lambda: dict(files_of(), **{"stone-furnace-2.glb": glb(model())}),
    "R9.6": lambda: item(objects=2),
    "R9.7": lambda: item(wide=1.0),
    "R9.8": lambda: with_file("icons/iron-plate.png", picture_of(64, 32)),
    "R9.9": lambda: with_file("sounds/boiler.ogg", b"OggS" + bytes(24) + b"OpusHead"),
    "R12.1": lambda: files_of({"licence": "All rights reserved"}),
    "R12.2": lambda: without(files_of(), "LICENSE.txt"),
}


def _off_axle():
    """A gear whose origin was left at the model's middle."""
    m = model()
    block(m, "anim_spin_gear", (0.5, 1.0, 0.5), (0.8, 1.2, 0.8))
    return m


def zip_rules():
    """R13.x need a real zip, R2.8 a real folder of the game's."""
    found = {}
    with tempfile.TemporaryDirectory() as tmp:
        def made(name, method=zipfile.ZIP_DEFLATED, more=()):
            path = os.path.join(tmp, name)
            with zipfile.ZipFile(path, "w", method) as z:
                for n, data in [*files_of().items(), *more]:
                    z.writestr(n, data)
            return rules(opened(path))
        found["R13.1"] = made("test-pack.zip", zipfile.ZIP_LZMA)
        found["R13.2"] = made("another-name.zip")
        found["R13.3"] = made("test-pack.zip", more=[("notes.txt", bytes(11_000_000))])
        game = os.path.join(tmp, "game", "data", "base", "graphics")
        os.makedirs(game)
        theirs = bytes(range(256)) * 8
        with open(os.path.join(game, "sheet.png"), "wb") as f:
            f.write(theirs)
        found["R2.8"] = rules(check(with_file("tiles/grass-1.png", theirs), os.path.join(tmp, "game")))
    return found


def every_rule():
    fired = {rule: rules(check(make())) for rule, make in BROKEN.items()}
    fired.update(zip_rules())
    for rule, found in fired.items():
        expect(rule in found, "%s is noticed%s" % (rule, "" if rule in found else ": found only %s" % sorted(found)))
    # A broken rule costs its level, and only the clean pack's own notes come with it.
    usual = {"R3.1", "R3.2"}
    alone = ["R2.3", "R2.9", "R4.4", "R4.10", "R5.10", "R5.14", "R6.3", "R7.3", "R8.1", "R8.2", "R8.7", "R8.9", "R8.14", "R8.15", "R9.8", "R12.1", "R12.2"]
    loud = {r: sorted(fired[r] - usual - {r}) for r in alone if fired[r] - usual - {r}}
    expect(not loud, "one mistake is reported once, not as several %s" % (loud or ""))
    expect(set(fired) == set(validate_pack.RULES), "every rule of the validator is tried here: %s" % (
        sorted(set(fired) ^ set(validate_pack.RULES)) or "all %d" % len(fired)))


def damaged():
    """A model Zenith leaves out is R5.1 here too, by the rules and limits of model_check_native.cpp."""
    def accessor(which, **what):
        return lambda: edited(lambda doc: doc["accessors"][first(doc)[which] if which == "indices" else first(doc)["attributes"][which]].update(what))

    def clip(**what):
        return lambda: moving("Arm", action="idle", edit=lambda doc: doc["animations"][0]["samplers"][0].update(what))

    def target(target, targets=0, keys=0, values=0, channels=1, **what):
        """`keys` times and `values` numbers of nothing but zeros instead of the clip's own."""
        def edit(doc):
            clip = doc["animations"][0]
            clip["channels"] = [clip["channels"][0]] * channels
            for name, count in (("input", keys), ("output", values)):
                if count:
                    clip["samplers"][0][name] = len(doc["accessors"])
                    doc["accessors"].append({"componentType": 5126, "type": "SCALAR", "count": count})
            clip["channels"][0]["target"] = target
            clip["samplers"][0].update(what)
            for p in (p for m in doc["meshes"] for p in m["primitives"]):
                p["targets"] = [{"POSITION": p["attributes"]["POSITION"]}] * targets
        return lambda: moving("Arm", action="idle", edit=edit)

    def pointer(at, **what):
        return target({"path": "pointer", "extensions": {"KHR_animation_pointer": {"pointer": at}}}, **what)

    def apart(uri="stone-furnace.bin", cut=0):
        def make():
            doc, blob = model().document()
            doc["buffers"] = [{"uri": uri, "byteLength": len(blob)}]
            out = without(files_of(), "stone-furnace.glb")
            return dict(out, **{"stone-furnace.gltf": json.dumps(doc).encode(), "stone-furnace.bin": bytes(blob[:len(blob) - cut])})
        return make

    def png(wide):
        return b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR" + struct.pack(">II", wide, wide) + b"\x08\x06\0\0\0" + bytes(8)

    def old_paint(wide, materials, *names):
        paint = {"extensions": {"KHR_materials_pbrSpecularGlossiness": {k: {"index": 0} for k in names or ("diffuseTexture", "specularGlossinessTexture")}}}
        uri = "data:image/png;base64," + base64.b64encode(png(wide)).decode()
        return lambda: edited(lambda doc: doc.update(images=[{"uri": uri}], textures=[{"extensions": {"EXT_texture_webp": {"source": 0}}}],
                                                     materials=[paint] * materials))

    def picture_in_text(data, times=1):
        uri = "data:image/png;base64," + base64.b64encode(data).decode()
        return lambda: edited(lambda doc: doc.update(images=[{"uri": uri}] * times))

    def beside(image, **extensions):
        """The model with a second picture, named by its texture's `extensions`."""
        return lambda: edited(lambda doc: doc["images"].append(image) or doc["textures"][0].update(extensions=extensions))

    def in_text(data, mime):
        return {"uri": "data:%s;base64,%s" % (mime, base64.b64encode(data).decode()), "mimeType": mime}

    bare = in_text(b"\x2f\x3f\xc0\x0f\0" + bytes(40), "image/webp")
    dds = in_text(b"DDS |\0\0\0" + bytes(120), "image/vnd-ms.dds")
    ways = {
        "a picture without data": beside({"name": "none"}),
        "a bare WebP that is used": beside(bare, EXT_texture_webp={"source": 1}),
        "nine large pictures made anew": old_paint(2048, 9),
        "a large picture alone in 129 materials": old_paint(4096, 129, "diffuseTexture"),
        "a small picture alone in 257 materials": old_paint(4, 257, "diffuseTexture"),
        "small pictures, two in each of 129 materials": old_paint(4, 129),
        "a large picture for the shine alone": old_paint(4096, 129, "specularGlossinessTexture"),
        "a clip of shapes on a mesh without": target({"node": 0, "path": "weights"}),
        "a clip of a part no node has": target({"node": 0, "path": "colour"}),
        "a pointer with a sign before its number": pointer("/nodes/+0/translation"),
        "a pointer at a camera that isn't there": pointer("/cameras/0/perspective/yfov"),
        "a pointer cut short": pointer("/materials/0"),
        "shapes between keys by the thousand": target({"node": 0, "path": "weights"}, 20000, values=6 * 20000, channels=13, interpolation="CUBICSPLINE"),
        "shapes of many keys": target({"node": 0, "path": "weights"}, 1000, keys=9000, values=9000 * 1000),
        "a WebP without its frame": picture_in_text(b"\x2f\x3f\xc0\x0f\0" + bytes(40)),
        "a KTX2 that unpacks to gigabytes": picture_in_text(ktx(4, 1 << 33)),
        "a hundred pictures made anew": old_paint(1024, 100),
        "thousands of parts": lambda: edited(lambda doc: doc["meshes"].extend([{"primitives": [first(doc)] * 20}] * 130)),
        "a pointer with values of another kind": pointer("/materials/0/alphaCutoff"),
        "a thousand clips": lambda: edited(lambda doc: doc.update(animations=[{}] * 1000)),
        "a light that isn't there": lambda: edited(lambda doc: doc["nodes"][0].update(extensions={"KHR_lights_punctual": {"light": 0}})),
        "an extension without rules": lambda: edited(lambda doc: doc.update(extensionsUsed=["OMI_physics_body"])),
        "pictures of a billion pixels": picture_in_text(png(8192), 5),
        "a picture outside the data": lambda: edited(setting("images", 0, {"bufferView": 999, "mimeType": "image/png"})),
        "more shapes than any model needs": lambda: edited(lambda doc: first(doc).update(targets=[{}] * 20000) or [
            doc["accessors"][i].update(count=300) or doc["accessors"][i].pop("bufferView") for i in first(doc)["attributes"].values()]),
        "a .gltf whose .bin is cut short": apart(cut=40),
        "a .gltf whose .bin is elsewhere": apart("../stone-furnace.bin"),
        "a .gltf without its .bin": apart("other.bin"),
        "a list longer than the data": accessor("POSITION", count=2000000000),
        "a list that starts outside the data": accessor("NORMAL", byteOffset=1 << 30),
        "numbers of no known kind": accessor("NORMAL", componentType=5120 + 100),
        "fewer normals than corners": accessor("NORMAL", count=1),
        "corners of two numbers": accessor("POSITION", type="VEC2"),
        "a triangle's corner that isn't there": lambda: edited(lambda doc: first(doc)["attributes"].update(
            {k: doc["accessors"].append(dict(doc["accessors"][a], count=3)) or len(doc["accessors"]) - 1
             for k, a in list(first(doc)["attributes"].items())})),
        "bones without weights": lambda: inserter(lambda doc: first(doc)["attributes"].pop("WEIGHTS_0")),
        "a bone that isn't there": lambda: inserter(setting("skins", 0, "joints", [99])),
        "nodes under themselves": lambda: edited(lambda doc: doc["nodes"].append({"children": [len(doc["nodes"])]})),
        "gigabytes of nothing": lambda: edited(lambda doc: [doc["accessors"][i].update(count=60000000) or doc["accessors"][i].pop("bufferView")
                                                            for i in first(doc)["attributes"].values()]),
        "a clip's keys that don't fit": clip(output=0),
        "a clip of a way to move that glTF doesn't have": clip(interpolation="CATMULLROMSPLINE"),
    }
    quiet = [what for what, make in ways.items() if not any(
        f[2] == "R5.1" and "it is damaged" in f[3] for f in check(make()).found)]
    expect(not quiet, "a damaged model is reported (%d ways) %s" % (len(ways), quiet or ""))
    fine = {
        "a .gltf with its .bin": apart(),
        "its pictures under the most": picture_in_text(png(8192), 4),
        "a pointer at a node": pointer("/nodes/0/rotation"),
        "a pointer at whether a node is seen": pointer("/nodes/0/extensions/KHR_node_visibility/visible", values=2),
        "a pointer at what isn't shown": pointer("/materials/0/emissiveTexture/extensions/KHR_texture_transform/scale"),
        "a pointer at a light": pointer("/extensions/KHR_lights_punctual/lights/0/intensity"),
        "two pictures made anew": old_paint(1024, 2),
        "eight large pictures made anew": old_paint(2048, 8),
        "a large picture alone in 128 materials": old_paint(4096, 128, "diffuseTexture"),
        "a small picture alone in 256 materials": old_paint(4, 256, "diffuseTexture"),
        "small pictures, two in each of 128 materials": old_paint(4, 128),
        "a hundred materials of one picture": old_paint(2048, 100, "diffuseTexture"),
        "a PNG with a DDS beside it": beside(dds, MSFT_texture_dds={"source": 1}),
        "a PNG with an AVIF beside it": beside(in_text(b"\0\0\0\x20ftypavif" + bytes(40), "image/avif"), EXT_texture_avif={"source": 1}),
        "a bare WebP that nothing uses": beside(bare),
    }
    for what, make in fine.items():
        told = [f for f in check(make()).found if "damaged" in f[3]]
        expect(not told, "%s isn't damaged %s" % (what, told or ""))
    code = open(os.path.join(ROOT, "client", "native", "belt_sim", "src", "model_check_native.cpp"), encoding="utf-8").read()
    limits = {k: float(v) for k, v in re.findall(r"constexpr \w+ (MAX_\w+|LONGEST_CLIP|SCANS|A_PICTURE|READ_BACK|A_FETCH) = ([\d.e]+);", code)}
    ours = {k: float(getattr(validate_pack.Sound, k)) for k in limits}
    expect(len(limits) == 17 and limits == ours, "the validator has the limits of Zenith's own check %s" % (limits if limits != ours else ""))
    table = {k: v for k, v in re.findall(r'\{ "([\w/]+)", (SCALAR|VEC\d) \}', code)}
    expect(table == validate_pack.OF_MATERIAL and all('"%s"' % w in code for w in validate_pack.NAMED + validate_pack.UNCHECKED + (validate_pack.VISIBLE,)),
           "and its lists")


def allowed():
    """Things that look like mistakes and aren't."""
    quiet = {
        "an inserter with a rigged arm": inserter,
        "an inserter with its arm in parts": lambda: files_of(long_handed_inserter=glb(model(0.8)), **{
            "inserter_arm_long_" + p: glb(model(0.1)) for p in ("upper", "hand_open", "hand_closed")}),
        "a mirrored bone": lambda: inserter(setting("nodes", 1, "scale", [-1, 1, 1])),
        "an anim_glow part that doesn't move": lambda: moving("anim_glow_panel"),
        "a second fan": lambda: moving("anim_spin_fan.001"),
        "a spinning part with a name of its own": lambda: moving("anim_spin_cog"),
        "a part named in pack.json": lambda: moving("anim_wobble", info={
            "animations": {"stone-furnace": {"parts": {"wobble": {"mode": "still"}}}}}),
        "a bound object": lambda: moving("Cog", info={"animations": {"stone-furnace": {
            "nodes": {"Cog": "spin_cog"}, "parts": {"spin_cog": {"period": 2}}}}}),
        "a clip that ends as it begins": lambda: moving("Arm", action="idle"),
        "a pattern in animations": lambda: files_of({"animations": {"stone-*": {"belt": {"speed": 1}}}}),
        "an alias": lambda: dict(files_of({"aliases": {"my-oven": "stone-furnace"}}), **{"my-oven.glb": glb(model())}),
        "Factorio's own icon": lambda: files_of({"icon_image": "factorio:__base__/graphics/icons/boiler.png"}),
        "the size of a mod's machine": lambda: files_of({"sizes": {"big-oven": [6, 4]}}, big_oven=glb(model(5.8, 3.8))),
        "a mod's own size for one of Factorio's": lambda: files_of({"sizes": {"burner-generator": [3, 2]}}, **{
            "burner_generator": glb(model(2.5, 1.8)), "burner_generator_east": glb(model(1.8, 2.5))}),
        "the American spelling": lambda: dict(files_of(), **{"pack.json": json.dumps(
            dict({k: v for k, v in INFO.items() if k != "licence"}, license="MIT")).encode()}),
    }
    for what, make in quiet.items():
        v = check(make())
        left = [f[1:] for f in v.found if f[2] not in ("R3.1", "R3.2")]
        expect(not left, "%s is fine %s" % (what, left[:2] or ""))
    picked = moving("Arm", action=["one", "two"], info={"animations": {"stone-furnace": {"clip": "two"}}})
    expect("R8.4" not in rules(check(picked)), "clip settles two actions on one object")
    for name in ("car", "tank", "locomotive", "cargo-wagon", "spidertron", "cargo-pod"):
        clip = {k.replace("stone-furnace", name): v for k, v in moving("Arm", action="idle").items()}
        expect("R8.13" not in rules(check(clip)), "a clip on a %s is fine" % name)
    wrong = check(moving("Piston", info={"animations": {"stone-furnace": {"nodes": {"piston": "press"}, "parts": {"press": {"slide": [0, 1, 0]}}}}}))
    told = [f[3] for f in wrong.found if f[2] == "R8.9"]
    expect(len(told) == 1 and "Piston" in told[0], "an object spelled with the wrong capitals is one message, with the right name %s" % told)


def mod_sizes():
    """`sizes` in pack.json: a mod's machines are measured by it, and the report says so."""
    both = {"burner_generator": glb(model(2.5, 1.8)), "burner_generator_east": glb(model(1.8, 2.5))}
    before = check(files_of(**both))
    expect(sum(f[2] == "R5.7" for f in before.found) == 2, "without sizes, Factorio's own 3 x 5 counts")
    stated = {"burner-generator": [3, 2], "Big-Oven": [6, 4]}
    found = [f[1:3] for f in check(files_of({"sizes": stated}, big_oven=glb(model(3.8, 5.8)), big_oven_2=glb(model(600, 400)),
                                            big_oven_east=glb(model(3.8, 5.8)), **both)).found if f[2].startswith("R5")]
    expect(found == [("big-oven-2.glb", "R5.5"), ("big-oven.glb", "R5.7")] or found == [("big-oven.glb", "R5.7"), ("big-oven-2.glb", "R5.5")],
           "a mod's machine in the wrong size, or turned a quarter, is noticed %s" % found)
    lines = []
    validate_pack.report(check(files_of({"sizes": stated}, big_oven=glb(model(5.8, 3.8)), **both)), "standard", out=lines.append)
    text = "\n".join(lines)
    expect("burner-generator: 3 x 2 tiles, as pack.json says (3 x 5 in Factorio itself)" in text and "burner-generator-east: 2 x 3" in text
           and "big-oven: 6 x 4 tiles, as pack.json says\n" in text, "the report names the sizes it took from pack.json")
    wrong = [{"a": [3]}, {"a": [3, 0]}, {"a": "3x2"}, {"a": [3, "2"]}, [3, 2]]
    odd = [w for w in wrong if "R4.3" not in rules(check(files_of({"sizes": w})))]
    expect(not odd, "sizes that aren't two numbers above 0 are noticed %s" % (odd or ""))


# --- The page, the schema and the client ---------------------------------------------------------------

def page_and_rules():
    rows = re.findall(r"^\| \*\*(R[\d.]+)\*\* \| ([^|]+) \| (.+) \| ([^|]+) \|$", PAGE, re.M)
    level = {"Basic": "basic", "Standard": "standard", "Complete": "complete", "Space Age": "space-age", "Advice": "advice"}
    page = {r: level[where] for r, where, _what, how in rows if how.startswith("tool")}
    expect(len(rows) == len({r[0] for r in rows}), "no rule is in the page twice")
    expect(page == validate_pack.RULES, "the page and the validator have the same rules and levels: %s" % (
        sorted(set(page.items()) ^ set(validate_pack.RULES.items())) or "%d" % len(page)))
    told = set(re.findall(r"\bR\d+\.\d+\b", PAGE))
    expect(told <= {r[0] for r in rows}, "every rule the page mentions exists: %s" % (sorted(told - {r[0] for r in rows}) or "yes"))
    sections = set(re.findall(r"^#{2,3} (\d+(?:\.\d+)?)\.? ", PAGE, re.M))
    named = set(re.findall(r"[Ss]ections? (\d+(?:\.\d+)?)", PAGE))
    expect(named <= sections, "every section it mentions exists: %s" % (sorted(named - sections) or "yes"))
    expect("version %s" % validate_pack.STANDARD in PAGE[:1500].lower() and "### " + validate_pack.STANDARD in PAGE,
           "the validator checks the version the page is")


def page_and_schema():
    part = PAGE.split("\n## 4. pack.json")[1].split("\n## 5. ")[0]
    fields = {name for row in re.findall(r"^\| (`[^|]+) \|", part, re.M) for name in re.findall(r"`(\w+)`", row)}
    known = set(SCHEMA["properties"]) - {"$schema"}
    expect(fields == known, "the page and the schema have the same fields: %s" % (sorted(fields ^ known) or len(fields)))
    told = PAGE.split("**Part settings**")[1].split("**Other settings in a profile**")[0]
    names = {n for row in re.findall(r"^\| (`[^|]+) \|", told, re.M) for n in re.findall(r"`(\w+)`", row)}
    parts = set(SCHEMA["$defs"]["part"]["properties"])
    expect(names == parts, "... and the same part settings: %s" % (sorted(names ^ parts) or len(names)))
    loose = []
    for text in re.findall(r"```json\n(\{.*?)```", PAGE, re.S):
        info = json.loads(text)
        if any(e for e in validate_pack.schema_errors(info, SCHEMA, SCHEMA) if e[0]):
            loose.append(text[:60])
    expect(not loose, "the page's examples follow the schema %s" % (loose or ""))


def client_ranges():
    code = open(os.path.join(ROOT, "client", "scripts", "world", "model_motion.gd"), encoding="utf-8").read()

    def table(name):
        body = re.search(r"^const %s := ([\[{].*?[\]}])$" % name, code, re.M | re.S).group(1)
        return eval(body, {"__builtins__": {}}, {"TAU": math.tau, "PI": math.pi})  # numbers and names of our own file

    defs = SCHEMA["$defs"]
    profile = {k: v.get("properties", {}) for k, v in defs["profile"]["properties"].items()}
    ours = {"PART": defs["part"]["properties"], "LAUNCH": profile["launch"], "GAIT": profile["gait"], "BELT": profile["belt"],
            "ROBOT": profile["robot"], "POD": profile["pod"], "CHASSIS": profile["chassis"], "WALKER": profile["walker"],
            "ARM": profile["arm"]}
    for name, props in ours.items():
        theirs = table(name)
        wrong = [k for k, (lo, hi) in theirs.items() if k not in props
                 or abs(props[k]["minimum"] - lo) > 1e-4 or abs(props[k]["maximum"] - hi) > 1e-4]
        extra = [k for k, p in props.items() if "minimum" in p and k not in theirs]
        expect(not wrong and not extra, "the schema's %s ranges are the client's %s" % (name.lower(), wrong + extra or ""))
    expect(sorted(ours["PART"]["mode"]["enum"]) == sorted(table("MODES")) and ours["PART"]["wave"]["enum"] == table("WAVES")
           and ours["PART"]["drive"]["enum"] == table("DRIVES"), "... and its modes, waves and drives")


def schema_reader():
    """The validator's reader against the `jsonschema` package, where that is installed."""
    good = [INFO, {**INFO, "animations": {"a*": {"parts": {"x": {"slide": [0, 1, 0]}}, "clips": ["a"]}}},
            {**INFO, "sizes": {"wind-turbine-2": [2, 2.5]}}, {**INFO, "tiles": {"grass*": {}}, "aliases": {"a": "b"}, "belt_lane_offset": 0.2, "license": "MIT"},
            {**INFO, "no_pipe_covers": ["ship-loading-pump"]}]
    bad = [[], {}, {**INFO, "id": "zenith"}, {**INFO, "id": "A b"}, {**INFO, "name": 5}, {**INFO, "name": ""}, {**INFO, "shading": "x"},
           {**INFO, "version": "one"}, {**INFO, "ore_scatter": 1}, {**INFO, "belt_lane_offset": 3}, {**INFO, "belt_item_height": 0},
           {**INFO, "sizes": {"a": [1, 2, 3]}}, {**INFO, "sizes": {"a": [0, 2]}}, {**INFO, "preview": "a.png"}, {**INFO, "preview": []}, {**INFO, "homepage": "ftp://x"}, {**INFO, "nothing": 1},
           {**INFO, "no_pipe_covers": "pump"}, {**INFO, "no_pipe_covers": [1]},
           {**INFO, "animations": {"a": {"parts": {"x": {"slide": [0, 1]}}}}}, {**INFO, "animations": {"a": {"belt": {"speed": 17}}}},
           {**INFO, "animations": {"a": {"parts": {"x": {"mode": "dance"}}}}}, {**INFO, "summary": "x" * 121}]
    for info in good:
        expect(not validate_pack.schema_errors(info, SCHEMA, SCHEMA), "a right pack.json is right (%s)" % list(info)[-1])
    passed = [json.dumps(i)[-60:] for i in bad if not validate_pack.schema_errors(i, SCHEMA, SCHEMA)]
    expect(not passed, "%d wrong ones are wrong %s" % (len(bad), passed or ""))
    try:
        import jsonschema
    except ImportError:
        print("skip the comparison with the jsonschema package: it isn't installed")
        return
    jsonschema.Draft202012Validator.check_schema(SCHEMA)
    real = jsonschema.Draft202012Validator(SCHEMA)
    differ = [json.dumps(i)[-60:] for i in good + bad
              if real.is_valid(i) == bool(validate_pack.schema_errors(i, SCHEMA, SCHEMA))]
    expect(not differ, "the jsonschema package agrees on all %d %s" % (len(good + bad), differ or ""))


def starter():
    v = opened(os.path.join(ROOT, "model-packs", "starter"))
    left = [f[1:] for f in v.found if f[2] not in ("R3.1", "R3.2")]
    expect(v.level() == "standard" and not left, "the starter pack meets Standard with nothing to say %s" % (left[:3] or ""))
    for name in ("stone-furnace", "assembling-machine-1"):  # section 7.3: what gives light is dark when it is off
        base, glow = (pixels(name, slot) for slot in ("baseColorTexture", "emissiveTexture"))
        lit = [i for i in range(0, len(glow), 3) if max(glow[i:i + 3]) > 60]
        cold = sum(max(base[i:i + 3]) for i in lit) / max(1, len(lit))
        expect(lit and cold < 70, "7.3: %s's lights are dark at rest (brightness %d of 255)" % (name, cold))


def pixels(name, slot):
    """The RGB bytes of a picture in the starter pack's glowing material, as glb_write.png wrote it (no row filters)."""
    with open(os.path.join(ROOT, "model-packs", "starter", name + ".glb"), "rb") as f:
        data = f.read()
    size = struct.unpack("<I", data[12:16])[0]
    doc, blob = json.loads(data[20:20 + size]), data[28 + size:]
    glowing = next(m for m in doc["materials"] if "emissiveTexture" in m)
    texture = glowing.get(slot) or glowing["pbrMetallicRoughness"][slot]
    view = doc["bufferViews"][doc["images"][doc["textures"][texture["index"]]["source"]]["bufferView"]]
    picture = blob[view["byteOffset"]:view["byteOffset"] + view["byteLength"]]
    width = struct.unpack(">I", picture[16:20])[0]
    at = picture.index(b"IDAT")
    raw = zlib.decompress(picture[at + 4:at + 4 + struct.unpack(">I", picture[at - 4:at])[0]])
    row = 1 + width * 3
    return b"".join(raw[y + 1:y + row] for y in range(0, len(raw), row))


def main():
    folder_and_zip()
    every_model()
    every_rule()
    damaged()
    allowed()
    mod_sizes()
    page_and_rules()
    page_and_schema()
    client_ranges()
    schema_reader()
    starter()
    print("%d failures" % len(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
