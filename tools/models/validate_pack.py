"""Checks a Zenith model pack against the model pack standard (docs/MODEL-PACK-STANDARD.md, version 1.0).

    python validate_pack.py my-pack                         a folder
    python validate_pack.py my-pack.zip --level standard    the zip you publish
    python validate_pack.py my-pack --factorio "D:/Games/Factorio"

Every finding names the file and the rule. `error` fails the Basic level, `standard`, `complete` and
`space-age` fail that level only, `advice` fails nothing. Exits 1 when the pack is below --level.

Needs Python 3.9 and the two files beside this one: pack.schema.json and pack_entities.json.
"""

import argparse
import base64
import difflib
import hashlib
import json
import math
import os
import posixpath
import re
import struct
import sys
import zipfile
from fnmatch import fnmatchcase
from urllib.parse import unquote

HERE = os.path.dirname(os.path.abspath(__file__))
STANDARD = "1.0"
LEVELS = ["basic", "standard", "complete", "space-age"]
NAMES = {"basic": "Basic", "standard": "Standard", "complete": "Complete", "space-age": "Complete + Space Age"}

# Every rule of the standard that a tool can check, and the lowest level that needs it.
# test_validate_pack.py compares this list with the rule tables in the standard.
RULES = {
    "R2.1": "basic", "R2.2": "basic", "R2.3": "advice", "R2.4": "standard", "R2.5": "basic", "R2.6": "standard",
    "R2.7": "basic", "R2.8": "basic", "R2.9": "advice", "R3.1": "complete", "R3.2": "space-age",
    "R4.1": "basic", "R4.2": "basic", "R4.3": "basic", "R4.4": "advice", "R4.5": "standard", "R4.6": "standard",
    "R4.7": "standard", "R4.8": "standard", "R4.9": "standard", "R4.10": "standard",
    "R5.1": "basic", "R5.2": "standard", "R5.3": "basic", "R5.4": "basic", "R5.5": "basic", "R5.6": "basic",
    "R5.7": "standard", "R5.9": "standard", "R5.10": "standard", "R5.11": "advice", "R5.12": "standard", "R5.14": "advice",
    "R6.1": "basic", "R6.2": "standard", "R6.3": "advice", "R6.4": "standard", "R6.5": "advice", "R6.6": "basic",
    "R6.7": "standard", "R6.8": "standard",
    "R7.1": "standard", "R7.2": "advice", "R7.3": "standard", "R7.5": "advice",
    "R8.1": "standard", "R8.2": "standard", "R8.3": "standard", "R8.4": "basic", "R8.5": "standard", "R8.6": "standard",
    "R8.7": "advice", "R8.8": "standard", "R8.9": "standard", "R8.10": "basic", "R8.11": "standard", "R8.12": "standard",
    "R8.13": "standard", "R8.14": "advice", "R8.15": "advice",
    "R9.1": "standard", "R9.2": "standard", "R9.3": "standard", "R9.4": "standard", "R9.5": "standard",
    "R9.6": "standard", "R9.7": "standard", "R9.8": "standard", "R9.9": "basic",
    "R12.1": "basic", "R12.2": "standard", "R13.1": "basic", "R13.2": "advice", "R13.3": "standard",
}

FOLDERS = ("icons", "sounds", "tiles", "decoratives")
READ = {"model": (".glb", ".gltf"), "items": (".glb", ".gltf"), "icons": (".png",), "sounds": (".ogg",),
        "tiles": (".png", ".webp", ".jpg", ".jpeg"), "decoratives": (".glb", ".gltf", ".png", ".webp", ".jpg", ".jpeg")}
DEPTH = {"model": 12, "items": 12, "icons": 12, "sounds": 8, "tiles": 4, "decoratives": 4}
PROGRAMS = set(".exe .dll .so .dylib .msi .com .scr .bat .cmd .ps1 .psm1 .sh .vbs .js .mjs .jar .py .pyc .lua .gd .gdc "
               ".gdextension .pck .tscn .scn .tres .res .cs .app .apk .lnk .reg".split())
UNREAD = set(".blend .blend1 .fbx .obj .mtl .dae .stl .3ds .max .ma .mb .c4d .ztl .spp .sbs .sbsar .psd .kra .xcf .tga .tif "
             ".tiff .exr .hdr .dds .ktx .ktx2 .wav .mp3 .flac .opus .bak .tmp".split())
RESERVED = {"con", "prn", "aux", "nul"} | {"com%d" % i for i in range(1, 10)} | {"lpt%d" % i for i in range(1, 10)}
REFUSED = {"KHR_draco_mesh_compression": "Draco compression", "EXT_meshopt_compression": "meshopt compression",
           "KHR_meshopt_compression": "meshopt compression", "KHR_mesh_quantization": "quantized meshes"}
LOADS = {"KHR_materials_emissive_strength", "EXT_texture_webp", "KHR_node_visibility", "KHR_texture_transform",
         "KHR_materials_unlit", "KHR_lights_punctual", "KHR_animation_pointer", "KHR_materials_pbrSpecularGlossiness",
         "KHR_texture_basisu", "GODOT_single_root"}
IGNORED = {"KHR_materials_unlit": "the material is lit like any other", "KHR_lights_punctual": "a model can't bring lights",
           "KHR_animation_pointer": "only moving, turning and scaling objects is read",
           "KHR_materials_clearcoat": "", "KHR_materials_transmission": "use Blend for glass", "KHR_materials_sheen": "",
           "KHR_materials_ior": "", "KHR_materials_specular": "", "KHR_materials_volume": "", "KHR_materials_anisotropy": "",
           "KHR_materials_iridescence": "", "KHR_materials_dispersion": ""}
# The moving parts of sections 7.3 and 8.2 - 8.12, without `anim_`.
PARTS = re.compile(r"(spin_\w+|rock_\w+|bob_[ab]|upright_\w+|switch|door_[ns]|door_silo_[ew]|door_wagon_[ew]|hatch_[ew]|hatch_bay|lid_pad"
                   r"|lid_hub_\w+|gate_door|lit_(green|yellow|red|blue|charge|discharge|strike)|charge|glow\w*"
                   r"|turret_(head|barrel|coax)|wheel_(front|rear|rail|track)|steer_front|engine_fan|heli_(rotor|tail)|tread_[lr]|headlight"
                   r"|leg_(upper|lower)|torso|arms|lamp_(cargo|empty|nozzle)|thrusters|antenna|panel|flame|cable|tail_fish"
                   r"|reach_collector_\w+|reach_crane_\w+)$")
EXTRA_NAMES = re.compile(r"(inserter-arm-(basic|long|bulk|stack)-(upper|hand-open|hand-closed)|character(-[a-z0-9-]+)?"
                         r"|.+-corpse(-\d+)?|.+-attack(-\d+)?|pipe-cover|rocket-silo-rocket(-\w+)?)$")
NO_LICENCE = re.compile(r"all rights reserved|to be decided|\btbd\b|unknown|proprietary|^none$|^\?+$", re.I)
CLIP_BY_STATE = re.compile(r"(gate|gun-turret|character.*)$")
ROBOTS = re.compile(r"(.+-robot|defender|distractor|destroyer)$")  # no clips
# What a model with a size in pack.json may do when the entity table doesn't have it: a mod's entity of any kind.
FROM_MOD = {"budget": 40000, "overhang": 1.0, "sink": 0.0, "lift": 0.05, "centre": 0.3, "fill": [0.3, 0.3]}
# An inserter -> which separate arm parts it uses (client inserter_arms.gd ARM_FAMILIES).
ARMS = {"inserter": "basic", "burner-inserter": "basic", "fast-inserter": "basic", "long-handed-inserter": "long",
        "bulk-inserter": "bulk", "stack-inserter": "stack"}
ORES = {"iron-ore", "copper-ore", "coal", "stone", "uranium-ore"}  # their numbered models are single rocks
IDENTITY = [[1.0 if i == j else 0.0 for j in range(4)] for i in range(4)]


# --- The pack's files ----------------------------------------------------------------------------

class Pack:
    """A folder or a zip: `files` maps a path in it (with /) to its size, `read` gives its bytes."""

    def __init__(self, path):
        self.path, self.zip, self.files, self.infos = path, None, {}, {}
        if os.path.isdir(path):
            for folder, dirs, names in os.walk(path):
                dirs[:] = sorted(d for d in dirs if not d.startswith("."))
                for n in sorted(names):
                    full = os.path.join(folder, n)
                    self.files[os.path.relpath(full, path).replace(os.sep, "/")] = os.path.getsize(full)
        else:
            self.zip = zipfile.ZipFile(path)
            for info in self.zip.infolist():
                if not info.is_dir():
                    name = info.orig_filename
                    if name.startswith("__MACOSX/") or "/__MACOSX/" in name:
                        continue
                    self.files[name] = info.file_size
                    self.infos[name] = info

    def read(self, name):
        if self.zip:
            return self.zip.read(self.infos[name])
        with open(os.path.join(self.path, *name.split("/")), "rb") as f:
            return f.read()

    def close(self):
        if self.zip:
            self.zip.close()

    def title(self):
        return os.path.basename(os.path.normpath(os.path.abspath(self.path)))


def picture(data):
    """(format, width, height, may be transparent) of a picture, from its header; format None when unknown."""
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        w, h = struct.unpack(">II", data[16:24])
        return "PNG", w, h, data[25] in (4, 6) or b"tRNS" in data[:4096]
    if data[:2] == b"\xff\xd8":
        at = 2
        while at + 9 < len(data):
            kind, size = data[at + 1], struct.unpack(">H", data[at + 2:at + 4])[0]
            if data[at] != 0xFF or kind in (0xFF, 0, 1) or 0xD0 <= kind <= 0xD8:
                at += 2 if data[at] == 0xFF and kind != 0xFF else 1
                continue
            if 0xC0 <= kind <= 0xCF and kind not in (0xC4, 0xC8, 0xCC):
                h, w = struct.unpack(">HH", data[at + 5:at + 9])
                return "JPEG", w, h, False
            at += 2 + size
        return "JPEG", 0, 0, False
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        if data[12:16] == b"VP8X":
            w, h = int.from_bytes(data[24:27], "little") + 1, int.from_bytes(data[27:30], "little") + 1
            return "WebP", w, h, bool(data[20] & 0x10)
        if data[12:16] == b"VP8L":
            bits = int.from_bytes(data[21:25], "little")
            return "WebP", (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1, bool(bits >> 28 & 1)
        w, h = struct.unpack("<HH", data[26:30])
        return "WebP", w & 0x3FFF, h & 0x3FFF, False
    known = {b"\xabKTX": "KTX2", b"DDS ": "DDS", b"GIF8": "GIF", b"II*\0": "TIFF", b"MM\0*": "TIFF"}
    return known.get(data[:4], None), 0, 0, True


# --- JSON Schema: the parts of draft 2020-12 that pack.schema.json uses ---------------------------

def _is(value, kind):
    if kind in ("number", "integer"):
        ok = isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)
        return ok and (kind == "number" or value == int(value))
    return isinstance(value, {"object": dict, "array": list, "string": str, "boolean": bool}[kind])


def schema_errors(value, schema, root, at=""):
    """[(where, "unknown" | "value", message)] for `value` against `schema`."""
    if schema is True or schema is False:
        return [] if schema else [(at, "value", "is one too many")]
    if "$ref" in schema:
        return schema_errors(value, root["$defs"][schema["$ref"].rsplit("/", 1)[1]], root, at)
    kind = schema.get("type")
    if kind and not _is(value, kind):
        return [(at, "value", "must be %s, not %s" % (
            {"object": "an object { }", "array": "a list [ ]", "string": "text", "boolean": "true or false",
             "number": "a number", "integer": "a whole number"}[kind], json.dumps(value)[:40]))]
    out = []

    def bad(text):
        out.append((at, "value", text))

    if "enum" in schema and value not in schema["enum"]:
        bad("must be one of %s, not %s" % (", ".join(json.dumps(v) for v in schema["enum"]), json.dumps(value)[:40]))
    if "not" in schema and not schema_errors(value, schema["not"], root, at):
        bad("%s is taken" % json.dumps(value))
    if "anyOf" in schema and all(schema_errors(value, s, root, at) for s in schema["anyOf"]):
        if any("required" in s for s in schema["anyOf"]):
            bad("needs one of " + ", ".join(json.dumps(s["required"][0]) for s in schema["anyOf"]))
        else:
            tries = [schema_errors(value, s, root, at)[0][2] for s in schema["anyOf"]]
            bad(" or ".join(dict.fromkeys(tries)))
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        lo, hi = schema.get("minimum"), schema.get("maximum")
        if (lo is not None and value < lo) or (hi is not None and value > hi):
            bad("must be from %g to %g, not %g" % (lo, hi, value))
        elif "exclusiveMinimum" in schema and value <= schema["exclusiveMinimum"]:
            bad("must be more than %g, not %g" % (schema["exclusiveMinimum"], value))
    if isinstance(value, str):
        if len(value.strip()) < schema.get("minLength", 0):
            bad("is empty")
        elif len(value) > schema.get("maxLength", 1 << 30):
            bad("has %d characters, at most %d fit" % (len(value), schema["maxLength"]))
        elif "pattern" in schema and not re.search(schema["pattern"], value):
            bad("%s isn't right: %s" % (json.dumps(value)[:60], schema.get("description", "it must fit " + schema["pattern"])))
    if isinstance(value, list):
        if not schema.get("minItems", 0) <= len(value) <= schema.get("maxItems", 1 << 30):
            bad("must have %s entries, not %d" % (
                schema["minItems"] if schema["minItems"] == schema.get("maxItems") else
                "%d to %d" % (schema.get("minItems", 0), schema.get("maxItems", 0)), len(value)))
        else:
            first = schema.get("prefixItems", [])
            for i, v in enumerate(value):
                out += schema_errors(v, first[i] if i < len(first) else schema.get("items", True), root, "%s[%d]" % (at, i))
    if isinstance(value, dict):
        for key in schema.get("required", []):
            if key not in value:
                bad("needs %s" % json.dumps(key))
        known = schema.get("properties", {})
        for key, v in value.items():
            where = "%s.%s" % (at, key) if at else key
            if key in known:
                out += schema_errors(v, known[key], root, where)
            elif schema.get("additionalProperties", True) is False:
                near = difflib.get_close_matches(key, known, 1)
                out.append((where, "unknown", "isn't a field of the standard" + (": did you mean %s?" % json.dumps(near[0]) if near else "")))
            elif isinstance(schema.get("additionalProperties"), dict):
                out += schema_errors(v, schema["additionalProperties"], root, where)
    return out


# --- glTF ----------------------------------------------------------------------------------------

SIZES = {5120: ("b", 1), 5121: ("B", 1), 5122: ("h", 2), 5123: ("H", 2), 5125: ("I", 4), 5126: ("f", 4)}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


def multiply(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(4)) for j in range(4)] for i in range(4)]


def matrix_of(node):
    if "matrix" in node:
        return [[node["matrix"][c * 4 + r] for c in range(4)] for r in range(4)]
    t, (x, y, z, w), s = node.get("translation", (0, 0, 0)), node.get("rotation", (0, 0, 0, 1)), node.get("scale", (1, 1, 1))
    r = ((1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)),
         (2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)),
         (2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)))
    return [[r[i][j] * s[j] for j in range(3)] + [t[i]] for i in range(3)] + [[0, 0, 0, 1]]


def move(m, p):
    return tuple(m[r][0] * p[0] + m[r][1] * p[1] + m[r][2] * p[2] + m[r][3] for r in range(3))


def determinant(m):
    return (m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
            + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]))


class Glb:
    """A model's glTF JSON, its binary chunk and what can be measured from them."""

    def __init__(self, data, binary=True):
        self.blob = b""
        if binary:
            if len(data) < 20 or data[:4] != b"glTF":
                raise ValueError("it isn't a glTF binary file")
            if struct.unpack("<I", data[4:8])[0] != 2:
                raise ValueError("it is glTF %d, not glTF 2.0" % struct.unpack("<I", data[4:8])[0])
            if struct.unpack("<I", data[8:12])[0] > len(data):
                raise ValueError("it is cut short")
            at, text = 12, None
            while at + 8 <= len(data):
                size, kind = struct.unpack("<I4s", data[at:at + 8])
                if kind == b"JSON":
                    text = data[at + 8:at + 8 + size]
                elif kind == b"BIN\0":
                    self.blob = data[at + 8:at + 8 + size]
                at += 8 + size
            data = text
        self.doc = json.loads(data.decode("utf-8") if data else "null")
        if not isinstance(self.doc, dict) or "asset" not in self.doc:
            raise ValueError("it has no glTF description")
        self.nodes = self.get("nodes")
        self.materials = self.get("materials")
        self.world, self.parent = {}, {}  # node -> its matrix in the model, its parent
        scenes = self.get("scenes")
        self.roots = scenes[self.doc.get("scene", 0)].get("nodes", []) if scenes else []
        todo = [(i, IDENTITY, None) for i in self.roots]
        while todo:
            i, m, up = todo.pop()
            if i in self.world:
                raise ValueError("its objects are their own parents")
            self.world[i], self.parent[i] = multiply(m, matrix_of(self.nodes[i])), up
            todo += [(c, self.world[i], i) for c in self.nodes[i].get("children", [])]

    def get(self, key):
        return self.doc.get(key, [])

    def name(self, i):
        return str(self.nodes[i].get("name", "object %d" % i))

    def rows(self, index):
        """An accessor's rows as tuples; [] when its data isn't in the file."""
        acc = self.get("accessors")[index]
        if "bufferView" not in acc or "sparse" in acc:
            return []
        view = self.get("bufferViews")[acc["bufferView"]]
        if view.get("buffer", 0) != 0 or not self.blob:
            return []
        code, size = SIZES[acc["componentType"]]
        wide = WIDTH[acc["type"]]
        step = view.get("byteStride", size * wide)
        at = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
        unpack = struct.Struct("<%d%s" % (wide, code)).unpack_from
        scale = {5121: 255.0, 5123: 65535.0}.get(acc["componentType"], 1.0) if acc.get("normalized") else 1.0
        out = [unpack(self.blob, at + step * k) for k in range(acc["count"])]
        return out if scale == 1.0 else [tuple(c / scale for c in r) for r in out]

    def image(self, i):
        """The bytes of picture `i`, None when it is outside the file."""
        img = self.get("images")[i]
        if "bufferView" not in img or not self.blob:
            return None
        view = self.get("bufferViews")[img["bufferView"]]
        at = view.get("byteOffset", 0)
        return self.blob[at:at + view["byteLength"]]

    def source(self, texture):
        """The picture index of a material's texture slot."""
        t = self.get("textures")[texture["index"]]
        for ext in t.get("extensions", {}).values():
            if isinstance(ext, dict) and "source" in ext:
                return ext["source"]
        return t.get("source", -1)

    def slots(self, material):
        pbr = material.get("pbrMetallicRoughness", {})
        found = {"base": pbr.get("baseColorTexture"), "orm": pbr.get("metallicRoughnessTexture")}
        found.update({k: material.get(k + "Texture") for k in ("normal", "occlusion", "emissive")})
        return {k: v for k, v in found.items() if v}

    def prims(self, i):
        node = self.nodes[i]
        return self.get("meshes")[node["mesh"]].get("primitives", []) if "mesh" in node else []

    def triangles(self):
        total = 0
        for i in self.world:
            for p in self.prims(i):
                if p.get("mode", 4) == 4:
                    acc = self.get("accessors")
                    total += acc[p["indices"] if "indices" in p else p["attributes"]["POSITION"]]["count"] // 3
        return total

    def light(self, prim):
        """Whether a primitive is see-through light (a flame, a plume), not body."""
        m = self.materials[prim["material"]] if "material" in prim else {}
        return m.get("alphaMode") == "BLEND" and any(m.get("emissiveFactor", ()))

    def points(self, i, prim):
        """Where a primitive's corners are in the model at rest: its box's when that is exact, else all of them."""
        acc = self.get("accessors")[prim["attributes"]["POSITION"]]
        m = self.world[i]
        joints = prim["attributes"].get("JOINTS_0")
        if joints is not None and "skin" in self.nodes[i]:
            skin = self.get("skins")[self.nodes[i]["skin"]]
            binds = self.rows(skin["inverseBindMatrices"]) if "inverseBindMatrices" in skin else []
            bones = []
            for k, j in enumerate(skin["joints"]):
                bind = [[binds[k][c * 4 + r] for c in range(4)] for r in range(4)] if binds else IDENTITY
                bones.append(multiply(self.world.get(j, IDENTITY), bind))
            out = []
            for p, js, ws in zip(self.rows(prim["attributes"]["POSITION"]), self.rows(joints),
                                 self.rows(prim["attributes"]["WEIGHTS_0"])):
                total = sum(ws) or 1.0
                at = [0.0, 0.0, 0.0]
                for j, w in zip(js, ws):
                    if w:
                        q = move(bones[j], p)
                        at = [a + b * w / total for a, b in zip(at, q)]
                out.append(tuple(at))
            if out:
                return out
        straight = all(sum(abs(m[r][c]) > 1e-5 for c in range(3)) <= 1 for r in range(3))
        if not straight:
            rows = self.rows(prim["attributes"]["POSITION"])
            if rows:
                return [move(m, p) for p in rows]
        lo, hi = acc.get("min"), acc.get("max")
        if not lo or not hi:
            return [move(m, p) for p in self.rows(prim["attributes"]["POSITION"])]
        return [move(m, (x, y, z)) for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])]

    def bounds(self, only=None, lights=False):
        """(lowest, highest) corner of the model, or of the objects in `only`; None when there is nothing."""
        spots = [p for i in (self.world if only is None else only) for prim in self.prims(i)
                 if prim.get("mode", 4) == 4 and (lights or not self.light(prim)) for p in self.points(i, prim)]
        if not spots:
            return None
        return [min(p[k] for p in spots) for k in range(3)], [max(p[k] for p in spots) for k in range(3)]

    def under(self, i):
        out, todo = [], [i]
        while todo:
            n = todo.pop()
            out.append(n)
            todo += self.nodes[n].get("children", [])
        return out


class Damaged(ValueError):
    pass


SIZE_OF = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5131: 2, 5124: 4, 5125: 4, 5126: 4, 5130: 8, 5134: 8, 5135: 8}
WIDE = dict(WIDTH, MAT2=4, MAT3=9)
KIND = {"POSITION": "VEC3", "NORMAL": "VEC3", "TANGENT": "VEC4", "COLOR_0": "VEC4", "JOINTS_0": "VEC4", "JOINTS_1": "VEC4",
        "WEIGHTS_0": "VEC4", "WEIGHTS_1": "VEC4"}
MOVES = {"translation": "VEC3", "scale": "VEC3", "rotation": "VEC4"}
OF_MATERIAL = {  # what a clip of KHR_animation_pointer may change of a material
    "alphaCutoff": "SCALAR", "emissiveFactor": "VEC3", "extensions/KHR_materials_emissive_strength/emissiveStrength": "SCALAR",
    "normalTexture/scale": "SCALAR", "occlusionTexture/strength": "SCALAR", "pbrMetallicRoughness/baseColorFactor": "VEC4",
    "pbrMetallicRoughness/metallicFactor": "SCALAR", "pbrMetallicRoughness/roughnessFactor": "SCALAR",
    "pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/offset": "VEC2",
    "pbrMetallicRoughness/baseColorTexture/extensions/KHR_texture_transform/scale": "VEC2"}
VISIBLE = "extensions/KHR_node_visibility/visible"  # and of a node
UNSHOWN = "unshown"  # what is there and Zenith doesn't show: that part of the clip is left out
NAMED = ("nodes", "meshes", "primitives", "materials", "textures", "images", "skins", "cameras", "lights")
UNCHECKED = ("OMI_collider", "OMI_physics_body", "OMI_physics_shape")


def part(d, *keys):
    """The object under `keys`, one in the other, an empty one when there is none."""
    for key in keys:
        d = d.get(key) if isinstance(d.get(key), dict) else {}
    return d


def pixels(data):
    """The pixels a picture says it has, 0 when it is none."""
    try:
        if data[:12] == b"\xabKTX 20\xbb\r\n\x1a\n":  # what it says, or what its levels unpack to when that is more
            wide, *more, levels = struct.unpack("<6I", data[20:44])
            levels = max(1, levels)
            if 80 + 24 * levels > len(data):
                return 0
            unpacked = sum(struct.unpack_from("<Q", data, 96 + 24 * i)[0] for i in range(levels))
            return max(wide * math.prod(max(1, m) for m in more), unpacked // 4) if wide else 0
        if data[:4] == b"RIFF" and (len(data) < 30 or data[12:16] not in (b"VP8 ", b"VP8L", b"VP8X")):
            return 0
        kind, wide, high, _clear = picture(data)
        return wide * high * (1 + data.count(b"\xff\xda") // Sound.SCANS if kind == "JPEG" else 1)
    except (struct.error, IndexError):
        return 0


def beside(pack, file, uri):
    """What a model says is in `uri`: the bytes written out there, or those of a file in its own folder or below it."""
    uri = str(uri)
    if uri.startswith("data:"):
        return base64.b64decode(uri[uri.find(",") + 1:] + "==")
    name = posixpath.normpath(unquote(uri).replace("\\", "/"))
    if name.startswith(("/", "..")) or ":" in name or posixpath.join(posixpath.dirname(file), name) not in pack.files:
        return None
    return pack.read(posixpath.join(posixpath.dirname(file), name))


def in_one(pack, file, doc, blob):
    """The model with all its buffers and pictures in one buffer, as client/scripts/world/model_file.gd makes it."""
    joined, places, views, images = bytearray(), [], [], []
    for i, b in enumerate(doc.get("buffers", [])):
        data = beside(pack, file, b["uri"]) if "uri" in b else blob if i == 0 else b""
        if data is None:
            raise Damaged("%s isn't in the model's own folder" % str(b["uri"])[:80])
        joined += bytes(-len(joined) % 4)
        places.append((len(joined), len(data)))
        joined += data
    for i, v in enumerate(doc.get("bufferViews", [])):
        b, at, size = (Sound.whole(v.get(k, 0)) for k in ("buffer", "byteOffset", "byteLength"))
        if min(b, at, size) < 0 or b >= len(places) or at + size > places[b][1]:
            raise Damaged("buffer view %d is outside its buffer" % i)
        views.append(dict(v, buffer=0, byteOffset=places[b][0] + at))
    for image in doc.get("images", []):
        data = beside(pack, file, image["uri"]) if "uri" in image and not str(image["uri"]).startswith("data:") else None
        if data is not None:
            image = {"bufferView": len(views)}
            views.append({"buffer": 0, "byteOffset": len(joined), "byteLength": len(data)})
            joined += data
        images.append(image)
    return dict(doc, buffers=[{"byteLength": len(joined)}], bufferViews=views, images=images), bytes(joined)


class Sound:
    """The check Zenith makes of a model before it reads it: raises Damaged with what is wrong. The rules and limits are
    those of client/native/belt_sim/src/model_check_native.cpp, in the same order: change both."""

    MAX_DRAWN, MAX_NUMBERS, MAX_NODES, MAX_THINGS, MAX_DEPTH = 5000000, 40000000, 2500, 20000, 200
    MAX_JOINTS, LONGEST_CLIP, MAX_STEPS = 10000, 3600.0, 4e9
    MAX_SHAPED, MAX_PIXELS, SCANS, MAX_CLIPS = 5000000, 268435456, 16, 500
    READ_BACK, A_FETCH = 64, 131072
    A_PICTURE, MAX_REDONE, MAX_KEYS = 16777216, 33554432, 8000000.0

    def __init__(self, doc, blob):
        self.doc, self.blob, self.taken, self.shaped, self.parent = doc, blob, 0, 0, {}  # parent: of each node that has one
        for key in ("extensionsUsed", "extensionsRequired"):
            for word in UNCHECKED:
                if word in self.items(doc, key, dicts=False):
                    raise Damaged("it uses %s, which isn't read" % word)
        for key in ("materials", "nodes", "meshes", "accessors", "scenes", "skins", "animations", "bufferViews", "cameras",
                    "textures", "images", "buffers"):
            setattr(self, key, self.items(doc, key))
        self.lights = self.items(part(doc, "extensions", "KHR_lights_punctual"), "lights")
        self.pictures_sound()
        self.materials_sound()
        self.accessors_sound()
        self.shapes = []  # of each mesh
        self.all_parts = 0
        corners = [self.mesh_sound(m, "mesh %d: " % i) for i, m in enumerate(self.meshes)]
        self.nodes_sound(corners)
        words = doc.get("extensionsUsed")
        self.from_first = isinstance(words, list) and "GODOT_single_root" in words
        if self.from_first and self.skins and self.nodes and "skin" in self.nodes[0]:
            raise Damaged("its single root is a mesh on bones")
        for i, s in enumerate(self.skins):
            self.skin_sound(s, "skin %d: " % i)
        sizes = [len(s["joints"]) for s in self.skins]
        if sum(sizes) + sum(sizes[int(n["skin"])] for n in self.nodes if "skin" in n) > self.MAX_JOINTS:
            raise Damaged("it has more bones than any model needs")
        self.clips_sound()

    def items(self, d, key, of="", dicts=True):
        got = d.get(key, [])
        if not isinstance(got, list):
            raise Damaged(of + key + " isn't a list")
        most = self.MAX_NODES if key in NAMED else self.MAX_CLIPS if key == "animations" else self.MAX_THINGS
        if dicts and len(got) > most:
            raise Damaged("it has %d %s, at most %d" % (len(got), key, most))
        if dicts and not all(isinstance(x, dict) for x in got):
            raise Damaged("%s%s has something that isn't an object" % (of, key))
        return got

    @staticmethod
    def whole(v):
        return int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v < 2 ** 31 and v == int(v) else -1

    def place(self, v, of):
        i = self.whole(v)
        return i if i < len(of) else -1

    def named(self, d, key):
        i = self.place(d.get(key), self.accessors)
        return self.accessors[i] if i >= 0 else None

    def take(self, count):
        self.taken += count
        if self.taken > self.MAX_NUMBERS:
            raise Damaged("it takes more numbers than any model needs")

    def read(self, a):
        """Counts a list: its numbers, or the bytes it lies in (four count as one) when they are more."""
        lies = self.data(a, a["count"], self.each(a["type"], SIZE_OF[a["componentType"]])) if "bufferView" in a else (0, 0)
        self.take(max(a["count"] * WIDE[a["type"]], a["count"] * lies[1] // 4))

    @staticmethod
    def each(kind, size):
        return 8 if kind == "MAT2" and size == 1 else 12 * size if kind == "MAT3" and size <= 2 else size * WIDE[kind]

    def data(self, d, count, each):
        """(where the first of `count` things of `each` bytes is, the bytes to the next), None when they aren't all there."""
        v, at = self.place(d.get("bufferView"), self.bufferViews), self.whole(d.get("byteOffset", 0))
        if v < 0 or at < 0:
            return None
        view = self.bufferViews[v]
        start, size, stride = (self.whole(view.get(k, 0)) for k in ("byteOffset", "byteLength", "byteStride"))
        if self.whole(view.get("buffer")) != 0 or min(start, size, stride) < 0 or stride > 252 or stride % 4:
            return None
        step = max(each, stride)
        end = at + step * (count - 1) + each
        return (start + at, step) if end <= size and start + end <= len(self.blob) else None

    def values(self, a, code):
        """The numbers of a list of single numbers."""
        if "bufferView" not in a:
            return [0]
        at, step = self.data(a, a["count"], struct.calcsize(code))
        return [struct.unpack_from("<" + code, self.blob, at + step * k)[0] for k in range(int(a["count"]))]

    def indices(self, a):
        return max(self.values(a, {5121: "B", 5123: "H", 5125: "I"}[a["componentType"]]))

    @staticmethod
    def sources(t):
        """The pictures texture `t` names: its own, and those of the extensions that name one of a kind the reader knows."""
        return [x["source"] for x in (t, part(t, "extensions", "EXT_texture_webp"), part(t, "extensions", "KHR_texture_basisu"))
                if "source" in x]

    def pictures_sound(self):
        total, self.pixels = 0, []
        shown = {self.place(s, self.images) for t in self.textures for s in self.sources(t)}
        for i, image in enumerate(self.images):
            data = b""
            if "uri" in image:
                uri = str(image["uri"])
                data = base64.b64decode(uri[uri.find(",") + 1:] + "==") if uri.startswith("data:") else b""
            elif "bufferView" in image:
                v = self.place(image["bufferView"], self.bufferViews)
                view = self.bufferViews[v] if v >= 0 else {}
                start, size = self.whole(view.get("byteOffset", 0)), self.whole(view.get("byteLength"))
                if self.whole(view.get("buffer")) != 0 or start < 0 or size < 0 or start + size > len(self.blob):
                    raise Damaged("picture %d is outside the data" % i)
                data = self.blob[start:start + size]
            else:
                raise Damaged("picture %d has no data" % i)
            self.pixels.append(pixels(data))
            if data and self.pixels[-1] <= 0 and i in shown:  # (one that nothing shows is left out)
                raise Damaged("picture %d isn't a PNG, JPEG, WebP or KTX2" % i)
            total += self.pixels[-1]
            if total > self.MAX_PIXELS:
                raise Damaged("it has more than %d pictures of 4096 x 4096, or as many pixels in others" % (self.MAX_PIXELS // self.A_PICTURE))

    def materials_sound(self):
        """The one thing of a material that costs more than a number: the pictures the reader makes anew for it when it names both,
        and fetches from the graphics card when it names one."""
        largest = max(self.pixels, default=0)  # what a place that is no whole number counts as: the reader makes one of it

        def pixels_of(d):
            t = self.place(d.get("index"), self.textures)
            if t < 0:
                return largest if "index" in d else 0
            places = (self.place(s, self.images) for s in self.sources(self.textures[t]))
            return max((self.pixels[i] if i >= 0 else largest for i in places), default=0)

        old = [part(m, "extensions", "KHR_materials_pbrSpecularGlossiness") for m in self.materials]
        both = [[part(d, k) for k in ("diffuseTexture", "specularGlossinessTexture")] for d in old]
        redone = 0
        for two in both:
            sizes = [pixels_of(d) for d in two]
            whole = max(sizes) // (1 if all("index" in d for d in two) else self.READ_BACK)
            redone += max(whole, sum(s > 0 for s in sizes) * self.A_FETCH)
        if redone > self.MAX_REDONE:
            raise Damaged("its materials of KHR_materials_pbrSpecularGlossiness have more pixels than two pictures of 4096 x 4096")

    def accessors_sound(self):
        for i, a in enumerate(self.accessors):
            count, size, kind = self.whole(a.get("count")), SIZE_OF.get(self.whole(a.get("componentType")), 0), str(a.get("type"))
            if count < 1 or not size or kind not in WIDE:
                raise Damaged("accessor %d says nothing that can be read" % i)
            each = self.each(kind, size)
            if "bufferView" in a and self.data(a, count, each) is None:
                raise Damaged("accessor %d is outside the data" % i)
            if "sparse" not in a:
                continue
            s, where, what = part(a, "sparse"), part(a, "sparse", "indices"), part(a, "sparse", "values")
            some, code = self.whole(s.get("count")), where.get("componentType")
            if not 1 <= some <= count or code not in (5121, 5123, 5125) or self.data(where, some, SIZE_OF[code]) is None \
                    or self.data(what, some, each) is None:
                raise Damaged("accessor %d is outside the data" % i)
            self.read(dict(where, count=some, type="SCALAR"))
            if self.indices(dict(where, count=some)) >= count:
                raise Damaged("accessor %d changes what it doesn't have" % i)

    def mesh_sound(self, mesh, of):
        corners, shapes = 0, None
        self.all_parts += len(self.items(mesh, "primitives", of))
        if self.all_parts > self.MAX_NODES:
            raise Damaged("its meshes have more than %d parts" % self.MAX_NODES)
        for prim in self.items(mesh, "primitives", of):
            att = part(prim, "attributes")
            spots = self.named(att, "POSITION")
            if spots is None or spots["type"] != "VEC3":
                raise Damaged(of + "it has no corners")
            count = spots["count"]
            corners += count
            for name in att:
                custom = len(name) == 8 and name.startswith("_CUSTOM")
                kind = KIND.get(name, "VEC2" if name.startswith("TEXCOORD_") else None)
                if kind is None and not custom:
                    continue
                a = self.named(att, name)
                if a is None or a["count"] != count or (not custom and a["type"] != kind and (name, a["type"]) != ("COLOR_0", "VEC3")):
                    raise Damaged("%s%s doesn't fit its corners" % (of, name))
                if name.startswith("JOINTS_") and a["componentType"] not in (5121, 5123):
                    raise Damaged("%s%s isn't a list of bones" % (of, name))
                self.read(a)
            if any(("JOINTS_" + k in att) != ("WEIGHTS_" + k in att) for k in "01") or ("JOINTS_1" in att and "JOINTS_0" not in att):
                raise Damaged(of + "bones without weights, or weights without bones")
            targets = self.items(prim, "targets", of)
            if shapes not in (None, len(targets)):
                raise Damaged(of + "its parts have different numbers of shapes")
            shapes = len(targets)
            self.shaped += shapes * count
            if self.shaped > self.MAX_SHAPED:
                raise Damaged("its shapes have more corners than any model needs")
            for k, target in enumerate(targets):
                for name in ("POSITION", "NORMAL", "TANGENT"):
                    a = self.named(target, name)
                    if name in target and (a is None or a["count"] != count or a["type"] != "VEC3" or name not in att):
                        raise Damaged("%sshape %d doesn't fit its corners" % (of, k))
            if "indices" in prim:
                a = self.named(prim, "indices")
                if a is None or a["type"] != "SCALAR" or "sparse" in a or a["componentType"] not in (5121, 5123, 5125):
                    raise Damaged(of + "its triangles can't be read")
                self.read(a)
                if self.indices(a) >= count:
                    raise Damaged(of + "a triangle has a corner that isn't there")
        self.shapes.append(shapes or 0)
        return corners

    def nodes_sound(self, corners):
        parent, drawn = self.parent, 0
        for i, n in enumerate(self.nodes):
            lit = part(n, "extensions", "KHR_lights_punctual")
            if ("light" in lit and self.place(lit["light"], self.lights) < 0) or any(k in n and self.place(n[k], of) < 0 for k, of in (("mesh", self.meshes), ("skin", self.skins), ("camera", self.cameras))):
                raise Damaged("node %d has a part that isn't there" % i)
            drawn += corners[self.whole(n["mesh"])] if "mesh" in n else 0
            if drawn > self.MAX_DRAWN:
                raise Damaged("it draws more than %d corners" % self.MAX_DRAWN)
            for c in self.items(n, "children", "node %d: " % i, False):
                if self.place(c, self.nodes) < 0 or c in parent:
                    raise Damaged("node %d is over one that isn't there, or has another parent" % i)
                parent[int(c)] = i
        level, met, depth = [i for i in range(len(self.nodes)) if i not in parent], 0, 0
        while level and depth < self.MAX_DEPTH:
            met, depth = met + len(level), depth + 1
            level = [int(c) for i in level for c in self.nodes[i].get("children", [])]
        if met != len(self.nodes):
            raise Damaged("its nodes are under themselves, or too many deep")
        if not self.scenes:
            return
        shown = self.place(self.doc.get("scene", 0), self.scenes)
        if shown < 0:
            raise Damaged("the scene it shows isn't there")
        roots = self.items(self.scenes[shown], "nodes", "scene: ", False)
        if any(self.place(r, self.nodes) < 0 or r in parent for r in roots) or len(set(roots)) < len(roots):
            raise Damaged("its scene lists a node that isn't there, or is in it already")

    def below_first(self, i):
        while i:
            i = self.parent.get(i)
        return i == 0

    def skin_sound(self, skin, of):
        joints = self.items(skin, "joints", of, False)
        if any(self.place(j, self.nodes) < 0 for j in joints) or len(set(joints)) < len(joints):
            raise Damaged(of + "a bone isn't there, or is in it twice")
        if self.from_first and not all(self.below_first(int(j)) for j in joints):
            raise Damaged(of + "a bone isn't under the single root")
        if not joints or ("skeleton" in skin and self.place(skin["skeleton"], self.nodes) < 0):
            raise Damaged(of + "it has no bones")
        if "inverseBindMatrices" in skin:
            a = self.named(skin, "inverseBindMatrices")
            if a is None or a["type"] != "MAT4" or a["count"] != len(joints):
                raise Damaged(of + "its matrices don't fit its bones")
            self.read(a)

    def clips_sound(self):
        steps = made = 0.0
        for i, clip in enumerate(self.animations):
            of, end, frame, tracks = "clip %d: " % i, 0.0, 0.0, 0
            samplers = self.items(clip, "samplers", of)
            for channel in self.items(clip, "channels", of):
                s, target = self.place(channel.get("sampler"), samplers), channel.get("target")
                times, values = (self.named(samplers[s], k) for k in ("input", "output")) if s >= 0 else (None, None)
                if not isinstance(target, dict) or times is None or values is None or times["type"] != "SCALAR" or "sparse" in times:
                    raise Damaged(of + "it moves with keys that aren't there")
                self.read(times)
                self.read(values)
                path, between = target.get("path"), samplers[s].get("interpolation")
                kind, each = self.pointed(target) if path == "pointer" else self.moved(path, target.get("node") if "node" in target else None)
                if kind == UNSHOWN:
                    continue
                if kind is None:
                    raise Damaged(of + "it moves something that isn't there")
                keys = times["count"] * (3 if between == "CUBICSPLINE" else 1)
                if between == "CATMULLROMSPLINE" or values["type"] != kind or (each and values["count"] != keys * each):
                    raise Damaged(of + "its keys don't fit their times")
                at = self.values(times, "f") if times["componentType"] == 5126 else [-1.0]
                if not all(0.0 <= t <= self.LONGEST_CLIP for t in at) or any(b < a for a, b in zip(at, at[1:])):
                    raise Damaged(of + "its times aren't in order from 0 on, or too long")
                makes = 3 if kind == "MAT4" else max(1, each)
                end, frame, tracks = max(end, at[-1]), frame + (500.0 + times["count"]) * makes, tracks + makes
                made += times["count"] * makes
                if path == "pointer" and "/materials/" in part(target, "extensions", "KHR_animation_pointer")["pointer"]:  # who wears it is searched for
                    steps += 200.0 * (self.all_parts + len(self.nodes))
            steps += (end * 30.0 + 2.0) * frame
            made += (end * 30.0 + 2.0) * tracks
            if steps > self.MAX_STEPS or made > self.MAX_KEYS:
                raise Damaged("its clips take more keys than any model needs")

    def moved(self, path, node):
        """(type of the values, how many each key has) of a clip's target; type None when it isn't there, 0 for any."""
        n = 0 if node is None else self.place(node, self.nodes)
        if n < 0:
            return None, 1
        if path == "weights":
            shapes = 0 if node is None else self.shapes_of(n)
            return "SCALAR" if node is None or shapes else None, shapes
        return MOVES.get(path) if isinstance(path, str) else None, 1

    def shapes_of(self, n):
        return self.shapes[self.whole(self.nodes[n]["mesh"])] if "mesh" in self.nodes[n] else 0

    @staticmethod
    def digits(piece, end):
        """The place in a list that a piece of a pointer names: digits only, no 0 before them."""
        return int(piece) if re.fullmatch("0|[1-9][0-9]{0,8}", piece) and int(piece) < end else -1

    def pointed(self, target):
        """moved() of "/nodes/3/rotation", "/nodes/3/weights/0", "/nodes/3/" and VISIBLE, or "/materials/3/" and one of
        OF_MATERIAL; UNSHOWN for what else is there (a camera, a light, a picture's place)."""
        parts = str(part(target, "extensions", "KHR_animation_pointer").get("pointer", "")).split("/", 3)
        if len(parts) != 4 or parts[0] or not parts[3]:
            return None, 1
        of, place, what = parts[1:]
        n = self.digits(place, len(self.doc[of]) if isinstance(self.doc.get(of), list) else 0)
        if of != "extensions" and n < 0:
            return None, 1
        if of == "materials":
            return OF_MATERIAL.get(what, UNSHOWN), 1
        if of != "nodes":
            return UNSHOWN, 1
        if what == "matrix":
            return "MAT4", 1
        if what == VISIBLE:
            return "SCALAR", 1
        if what.startswith("weights/"):
            return "SCALAR" if self.digits(what[8:], self.shapes_of(n)) >= 0 else None, 1
        return self.moved(what, n) if what == "weights" or what in MOVES else (UNSHOWN, 1)


def part_kind(name):
    """`anim_spin_fan.001` -> `spin_fan`."""
    return re.sub(r"\d+$", "", name[5:].split(".")[0]).rstrip("_")


# --- The checks ----------------------------------------------------------------------------------

class Validator:
    def __init__(self, pack, factorio=None):
        self.pack, self.factorio = pack, factorio
        self.found = []  # (level, file, rule, message)
        self.data = json.load(open(os.path.join(HERE, "pack_entities.json"), encoding="utf-8"))
        self.schema = json.load(open(os.path.join(HERE, "pack.schema.json"), encoding="utf-8"))
        self.rows = {e["name"]: e for g in self.data["groups"] for e in g["entities"]}
        self.limits = dict(self.data["limits"])
        self.never = {}  # creature sizes: never read, their family's model is
        for e in self.rows.values():
            base = e.get("drawn_as") or e.get("recoloured")
            for piece in [""] + e["pieces"] + e["optional"]:
                if base and base + piece in self.limits:
                    self.limits.setdefault(e["name"] + piece, self.limits[base + piece])
            if "scale" in e:
                self.never[e["name"]] = e["drawn_as"]
        self.parts = set(self.data["parts"])  # strokes the client has for the parts of its own models
        self.shown = {re.sub("^anim_", "", m) for e in self.rows.values() for m in e["moving"]} | self.parts  # names to compare with
        self.known = set(self.limits) | set(self.rows) | {
            e["name"] + p for e in self.rows.values() for p in e["pieces"] + e["optional"]}
        self.sizes, self.sized = {}, {}  # pack.json's sizes of a mod's entities; and what they were used for: name -> (size, Factorio's own)
        self.info, self.top = {}, ""  # pack.json, and the folder it is in ("" or "folder/")
        self.models, self.items, self.others = {}, {}, {}  # name -> file; others: (kind, path) -> file
        self.glbs = {}  # what later checks need of each model: its actions, objects and parts

    def add(self, rule, file, message):
        self.found.append((RULES[rule], file, rule, message))

    def run(self):
        self.files()
        self.description()
        for name, file in sorted(self.models.items()):
            self.model(name, file)
        for name, file in sorted(self.items.items()):
            self.model(name, file, item=True)
        self.profiles()
        self.sets()
        self.media()
        if self.factorio:
            self.copies()
        return self

    # Section 2, 13: files.

    def files(self):
        names = self.pack.files
        spots = [f for f in names if f.lower() == "pack.json" or (f.count("/") == 1 and f.lower().endswith("/pack.json"))]
        spots.sort(key=lambda f: (f.count("/"), f))
        self.description_file = spots[0] if spots else None
        if spots and "/" in spots[0]:
            self.top = spots[0].split("/")[0] + "/"
        elif not spots:
            tops = {f.split("/")[0] for f in names}
            if len(tops) == 1 and all("/" in f for f in names):
                self.top = tops.pop() + "/"
            deep = [f for f in names if f.lower().endswith("/pack.json")]
            self.add("R2.2", deep[0] if deep else "pack.json",
                     "pack.json is too deep: put it at the top of the pack" if deep else "the pack has no pack.json")
        for f in sorted(names):
            self.file(f)
        if not self.models and not self.items and not self.others:
            self.add("R2.1", self.pack.title(), "there is nothing in it that Zenith reads: no model, item, icon, sound, tile or decorative")
        if self.pack.zip:
            self.zip_file()

    def file(self, f):
        parts = f.split("/")
        base, ext = os.path.splitext(parts[-1])
        ext = ext.lower()
        for p in parts:
            if re.search(r'[\\:*?"<>|\x00-\x1f]', p) or p in ("", "..") or p.endswith((".", " ")) or p.split(".")[0].lower() in RESERVED:
                self.add("R2.5", f, "%r isn't a safe name on every system" % p)
                return
        if ext in PROGRAMS:
            self.add("R2.7", f, "programs, scripts and scenes don't belong in a pack")
            return
        if ext in UNREAD or parts[-1].lower() in ("thumbs.db", ".ds_store"):
            self.add("R2.9", f, "Zenith doesn't read this: leave it out of the pack")
            return
        inner = f[len(self.top):] if f.startswith(self.top) else f
        dirs = [d.lower() for d in inner.split("/")[:-1]]
        kind = "model"
        if "items" in dirs:
            kind = "items"
        elif dirs and dirs[0] in FOLDERS:
            kind = dirs[0]
        elif len(dirs) > 1 and dirs[1] in FOLDERS:
            kind = dirs[1]
        if ext not in READ[kind]:
            if kind in ("icons", "tiles") and ext in (".glb", ".gltf", ".png", ".webp", ".jpg", ".jpeg", ".bmp", ".gif"):
                self.add("R2.9", f, "Zenith reads only %s in %s/" % (" and ".join(READ[kind]), kind))
            return
        if len(dirs) > DEPTH[kind]:
            self.add("R2.9", f, "it is %d folders deep: Zenith looks %d deep" % (len(dirs), DEPTH[kind]))
            return
        if base != base.lower() and kind != "sounds":
            self.add("R2.6", f, "use lower case: %s" % (base.lower() + ext))
        key = base.lower()
        if kind in ("model", "items"):
            table = self.models if kind == "model" else self.items
            if key in table:
                a, b = sorted((table[key], f), key=lambda x: (x.count("/"), not x.lower().endswith(".glb"), x))
                table[key] = a
                self.add("R2.4", b, "it is never read: %s has the same name" % a)
            else:
                table[key] = f
        else:
            self.others[(kind, inner.lower())] = f

    def zip_file(self):
        z = self.pack
        for name, info in z.infos.items():
            if info.flag_bits & 1:
                self.add("R13.1", name, "it needs a password")
            elif info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                self.add("R13.1", name, "it is packed with another method than Store or Deflate")
            elif info.file_size > 10_000_000 and info.file_size > 200 * max(info.compress_size, 1):
                self.add("R13.3", name, "it unpacks to more than 200 times its size")
        if len(z.files) > 20000 or sum(z.files.values()) > 6 * 2 ** 30:
            self.add("R13.3", z.title(), "%d files, %.1f GB unpacked: at most 20,000 and 6 GiB" % (
                len(z.files), sum(z.files.values()) / 1e9))

    # Sections 4, 12: pack.json.

    def description(self):
        f = self.description_file
        if not f:
            return
        try:
            self.info = json.loads(self.pack.read(f).decode("utf-8-sig"))
        except (ValueError, UnicodeDecodeError) as e:
            self.add("R4.1", f, "it isn't valid JSON: %s" % e)
            return
        if not isinstance(self.info, dict):
            self.info = {}
            self.add("R4.1", f, "it must be one object { }")
            return
        special = {"version": "R4.5", "id": "R4.6", "preview": "R4.8"}
        for where, kind, text in schema_errors(self.info, self.schema, self.schema):
            field = re.split(r"[.\[]", where)[0]
            rule = "R4.4" if kind == "unknown" else "R4.2" if not where or field in ("name", "author", "licence", "license") \
                else special.get(field, "R4.3")
            self.add(rule, f, ("%s %s" % (json.dumps(where), text)) if where else "it " + text)
        info = self.info
        sizes = info.get("sizes")
        self.sizes = {k.lower(): v for k, v in sizes.items() if isinstance(v, list) and len(v) == 2 and all(
            type(n) in (int, float) and n > 0 for n in v)} if isinstance(sizes, dict) else {}
        for key in sorted(set(self.sizes) - {self.stated(n)[0] for n in self.models}):
            self.add("R4.10", f, "sizes: the pack has no model %s" % json.dumps(key))
        version = info.get("version")
        if version is None:
            self.add("R4.5", f, 'add "version": "1.0.0"')
        elif isinstance(version, str) and re.fullmatch(r"\d+(\.\d+){1,3}", version) and version.count(".") != 2:
            self.add("R4.5", f, '"version" should have three numbers, like "1.0.0", not %s' % json.dumps(version))
        if "id" not in info:
            title = re.sub(r"\.zip$", "", self.pack.title(), flags=re.I)
            guess = re.sub(r"[^a-z0-9]+", "-", str(info.get("name") or title).lower()).strip("-") or "my-pack"
            self.add("R4.6", f, 'add "id": a short name that never changes, such as %s' % json.dumps(guess[:64]))
        elif self.pack.zip and self.pack.title() != "%s.zip" % info["id"]:
            self.add("R13.2", self.pack.title(), "name the zip %s.zip, after the pack's id" % info["id"])
        if not info.get("summary") and not info.get("description"):
            self.add("R4.7", f, 'add a "summary" or a "description"')
        self.pictures(f)
        licence = str(info.get("licence") or info.get("license") or "")
        if NO_LICENCE.search(licence.strip()):
            self.add("R12.1", f, "%s doesn't let anyone use the pack: name a licence, such as CC-BY-4.0" % json.dumps(licence))
        here = {x[len(self.top):].lower() for x in self.pack.files if x.startswith(self.top)}
        if not any(re.match(r"(licen[cs]e|copying)[^/]*$", x) for x in here):
            self.add("R12.2", f, "add the licence's text or a link to it as LICENSE.txt")

    def pictures(self, f):
        """The files pack.json names."""
        files = {x.lower(): x for x in self.pack.files}
        previews = self.info.get("preview")
        if previews is None:
            self.add("R4.8", f, 'add a picture of the pack: "preview": ["preview.png"]')
        icon = self.info.get("icon_image")
        wanted = [("icon_image", icon)] if isinstance(icon, str) and not icon.startswith("factorio:") else []
        wanted += [("preview", p) for p in previews if isinstance(p, str)] if isinstance(previews, list) else []
        for field, path in wanted:
            real = files.get((self.top + path).lower())
            if real is None:
                self.add("R4.9", f, "%s names %s, which isn't in the pack" % (json.dumps(field), path))
            elif field == "preview":
                form, w, h, _clear = picture(self.pack.read(real))
                if form not in ("PNG", "JPEG", "WebP") or self.pack.files[real] > 4 * 2 ** 20 or max(w, h) > 4096:
                    self.add("R4.8", real, "a preview is a PNG, JPEG or WebP of at most 4 MB and 4096 px a side; this is %s, %.1f MB, %d x %d"
                             % (form or "something else", self.pack.files[real] / 2 ** 20, w, h))

    # Sections 5 to 8: one model.

    def stated(self, name):
        """The entry in pack.json's `sizes` for this model, and whether its two sides are swapped (it faces east or west)."""
        plain, turned, number = re.fullmatch(r"(.+?)(?:-(east|west|south))?(-\d+)?", name).groups()
        key = next((k for k in (name, plain + (number or ""), plain) if k in self.sizes), None)
        return key, key != name and turned in ("east", "west")

    def limit(self, name):
        """What a model may measure: the entity table's word, with the size pack.json gives for a mod's entity."""
        spec, (key, swap) = self.listed(name), self.stated(name)
        if key is None:
            return spec
        size = self.sizes[key][::-1] if swap else self.sizes[key]
        self.sized[name] = (size, spec and spec["size"])
        return dict(spec or FROM_MOD, size=size)

    def listed(self, name):
        """What the entity table says of a model: its own entry, its variants' or its directions'."""
        if name in self.limits:
            return self.limits[name]
        plain = re.sub(r"-\d+$", "", name)
        if plain in self.limits:
            return dict(self.limits[plain], fill=[0.05, 0.05]) if plain in ORES else self.limits[plain]
        turned = re.sub(r"-(east|west|south)$", "", plain)
        if turned != plain and turned in self.limits:
            spec = dict(self.limits[turned])
            if not plain.endswith("south"):
                spec["size"], spec["fill"] = spec["size"][::-1], spec["fill"][::-1]
            return spec
        return None

    def model(self, name, file, item=False):
        binary = file.lower().endswith(".glb")
        if not binary:
            self.add("R5.2", file, "export glTF Binary (.glb), with the pictures inside")
        try:
            glb = Glb(self.pack.read(file), binary)
            required = glb.get("extensionsRequired")
            refused = [e for e in required if e not in LOADS]
            for e in refused:
                self.add("R5.3", file, "Zenith can't read %s: export without it" % REFUSED.get(e, e))
            if refused:
                return
            try:
                apart = any("uri" in b for b in glb.get("buffers") + glb.get("images"))
                Sound(*(in_one(self.pack, file, glb.doc, glb.blob) if apart else (glb.doc, glb.blob)))
            except Damaged as e:
                self.add("R5.1", file, "it is damaged, Zenith leaves it out: %s" % e)
                return
            self.geometry(name, file, glb, item)
            self.materials_of(name, file, glb, item)
            if not item:
                self.motion(name, file, glb)
        except (ValueError, KeyError, IndexError, TypeError, struct.error, AttributeError) as e:
            self.add("R5.1", file, "it can't be read: %s" % (e if isinstance(e, ValueError) else "its glTF data is broken (%r)" % e))
            return
        if item:
            return
        if name in self.never:
            self.add("R8.12", file, "it is never read: Zenith scales %s.glb for this one" % self.never[name])
        elif not self.is_known(name) and self.stated(name)[0] is None:
            aliases = self.info.get("aliases")
            if not isinstance(aliases, dict) or not any(name == a.lower() or name.startswith(a.lower() + "-") for a in aliases):
                near = difflib.get_close_matches(name, self.known, 1, 0.8)
                self.add("R2.3", file, "no entity of Factorio has this name%s" % (
                    ": did you mean %s?" % near[0] if near else ".") + " If it is from a mod, give its size in pack.json's \"sizes\"")

    def is_known(self, name):
        return name in self.known or re.sub(r"-\d+$", "", name) in self.known or bool(EXTRA_NAMES.match(name)) \
            or re.sub(r"(-ne|-east|-south|-west)$", "", name) in self.known

    def geometry(self, name, file, glb, item):
        tris, modes = glb.triangles(), {p.get("mode", 4) for i in glb.world for p in glb.prims(i)}
        if not tris:
            self.add("R5.4", file, "it has no triangles, so nothing is drawn" + (
                ": export triangles, not strips, lines or points" if modes - {4} else ""))
            return
        if modes - {4}:
            self.add("R5.4", file, "part of it isn't drawn: it is made of strips, lines or points")
        lods = [glb.name(i) for i in glb.world if re.search(r"(_lod[1-9]\d*|-(col|colonly|convcol))$|^(ucx|ubx|usp|ucp)_",
                                                            glb.name(i).split(".")[0], re.I)]
        if lods:
            self.add("R5.12", file, "%s is drawn together with the model: export one level of detail and no collision mesh" % lods[0])
        mirrored = [i for i in glb.world if glb.prims(i) and determinant(glb.world[i]) < 0 and "skin" not in glb.nodes[i]]
        if mirrored:
            self.add("R5.10", file, "%s is mirrored, so it is drawn inside out: apply its scale and recalculate the normals"
                     % glb.name(mirrored[0]))
        still = not glb.get("skins") and not glb.get("animations") and not mirrored
        for i in glb.roots:
            m = matrix_of(glb.nodes[i])
            if still and any(abs(m[r][c] - (r == c)) > 1e-3 for r in range(3) for c in range(3)):
                self.add("R5.11", file, "%s is turned or scaled: apply its transforms" % glb.name(i))
                break
        if any("NORMAL" not in p["attributes"] for i in glb.world for p in glb.prims(i)):
            self.add("R5.14", file, "it has a mesh without normals")
        box = glb.bounds()
        if box is None:
            return
        lo, hi = box
        self.span = max(hi[0] - lo[0], hi[2] - lo[2])
        if item:
            self.item(file, glb, tris, lo, hi)
        else:
            self.footprint(name, file, tris, lo, hi)

    def footprint(self, name, file, tris, lo, hi):
        spec = self.limit(name)
        if spec is None:
            return
        (sw, sd), over = spec["size"], spec["overhang"]
        w, d, cx, cz = hi[0] - lo[0], hi[2] - lo[2], (hi[0] + lo[0]) / 2, (hi[2] + lo[2]) / 2
        said = "it is %.2f x %.2f tiles, the footprint is %g x %g" % (w, d, sw, sd)
        ratio = max(w / sw, d / sd)
        small = w < sw * spec["fill"][0] or d < sd * spec["fill"][1]
        if (w > 1.5 * sw + over or d > 1.5 * sd + over) or (small and ratio < 1 / 3):
            why = "centimetres" if 50 < ratio < 160 else "inches" if 20 < ratio <= 50 else "millimetres" if ratio >= 500 else ""
            self.add("R5.5", file, said + (". Exported in %s? 1 unit is 1 tile" % why if why else ": 1 unit is 1 tile"))
        elif w > sw + over + 1e-3 or d > sd + over + 1e-3:
            self.add("R5.7", file, said + ": it stands over the edge")
        elif small:
            self.add("R5.7", file, said + ": it looks small, or turned a quarter")
        reach = max(0.5, spec["centre"] * max(sw, sd, 1))
        low = -spec["sink"]
        if abs(cx) > reach or abs(cz) > reach:
            self.add("R5.6", file, "its middle is at (%.2f, %.2f): put the origin in the middle of the footprint" % (cx, cz))
        elif abs(cx) > spec["centre"] * max(sw, 1) + 1e-3 or abs(cz) > spec["centre"] * max(sd, 1) + 1e-3:
            self.add("R5.7", file, "its middle is at (%.2f, %.2f), not at the origin" % (cx, cz))
        if lo[1] > spec["lift"] + 0.5 or lo[1] < low - 0.5:
            self.add("R5.6", file, "its lowest point is at %.2f: stand it on the ground, at 0" % lo[1])
        elif lo[1] > spec["lift"] + 0.05 or lo[1] < low - 0.05:
            self.add("R5.7", file, "its lowest point is at %.2f, not on the ground" % lo[1])
        if tris > spec["budget"]:
            self.add("R5.9", file, "{:,} triangles, at most {:,}".format(tris, spec["budget"]))

    def item(self, file, glb, tris, lo, hi):
        meshes = [i for i in glb.world if glb.prims(i)]
        if len(meshes) > 1:
            self.add("R9.6", file, "it has %d objects and only the first is drawn: join them" % len(meshes))
        w, d = hi[0] - lo[0], hi[2] - lo[2]
        if tris > 500:
            self.add("R9.7", file, "{:,} triangles, at most 500 for an item".format(tris))
        if not 0.1 <= max(w, d) <= 0.6:
            self.add("R9.7", file, "it is %.2f x %.2f tiles: items are 0.1 to 0.6, and 0.25 to 0.35 is right" % (w, d))
        if abs(lo[0] + hi[0]) > 0.3 or abs(lo[2] + hi[2]) > 0.3:
            self.add("R5.6", file, "its middle is at (%.2f, %.2f): put it on the origin" % ((lo[0] + hi[0]) / 2, (lo[2] + hi[2]) / 2))

    def materials_of(self, name, file, glb, item):
        sizes = []
        for i in range(len(glb.get("images"))):
            sizes.append(self.texture(file, glb, i))
        big = max([max(s[1], s[2]) for s in sizes if s] or [0])
        span = getattr(self, "span", 1.0)
        plenty = 512 if span <= 1.6 else 1024 if span <= 3.6 else 2048
        if plenty < big:
            self.add("R6.5", file, "a %d px picture on a model %.1f tiles wide: %d px is plenty" % (big, span, plenty))
        for i in glb.world:
            for p in glb.prims(i):
                a, m = p["attributes"], glb.materials[p["material"]] if "material" in p else {}
                if glb.slots(m) and "TEXCOORD_0" not in a:
                    self.add("R6.6", file, "%s has a picture but no UVs" % glb.name(i))
                if "COLOR_0" in a and "TEXCOORD_1" in a:
                    self.add("R7.5", file, "%s has vertex colours and a second UV set: the colours will tint it" % glb.name(i))
                    return self.each_material(file, glb, sizes)
        self.each_material(file, glb, sizes)

    def texture(self, file, glb, i):
        img = glb.get("images")[i]
        data = glb.image(i)
        if data is None:
            self.add("R6.2", file, "picture %s is outside the file: embed it" % json.dumps(str(img.get("uri") or img.get("name", i)))[:60])
            return None
        form, w, h, clear = picture(data)
        label = img.get("name") or "picture %d" % (i + 1)
        if form not in ("PNG", "JPEG", "WebP"):
            self.add("R6.1", file, "%s is %s: use PNG, JPEG or WebP" % (label, form or img.get("mimeType", "an unknown format")))
            return None
        if w & (w - 1) or h & (h - 1):
            self.add("R6.3", file, "%s is %d x %d px: sides of 256, 512, 1024 or 2048 are better" % (label, w, h))
        if max(w, h) > 2048:
            self.add("R6.4", file, "%s is %d x %d: at most 2048 a side" % (label, w, h))
        return form, w, h, clear

    def each_material(self, file, glb, sizes):
        for m in glb.materials:
            label, slots, ext = m.get("name", "a material"), glb.slots(m), m.get("extensions", {})
            if "KHR_materials_pbrSpecularGlossiness" in ext:
                self.add("R7.1", file, "%s is specular-glossiness: export metallic-roughness" % label)
            for slot, t in slots.items():
                turn = t.get("extensions", {}).get("KHR_texture_transform", {})
                plain = tuple(turn.get("offset", (0, 0))) == (0, 0) and tuple(turn.get("scale", (1, 1))) == (1, 1) and not turn.get("rotation")
                if t.get("texCoord", 0) or not plain:
                    self.add("R6.7", file, "%s's %s picture uses %s: bake it into the first UV set" % (
                        label, slot, "a texture transform" if not plain else "UV set %d" % (t["texCoord"] + 1)))
                    break
            if "normal" in slots and "base" in slots and glb.source(slots["normal"]) == glb.source(slots["base"]):
                self.add("R6.8", file, "%s's normal map is its base colour picture" % label)
            if m.get("alphaMode") == "BLEND" and m.get("pbrMetallicRoughness", {}).get("baseColorFactor", (1, 1, 1, 1))[3] > 0.999:
                src = glb.source(slots["base"]) if "base" in slots else -1
                if src < 0 or (sizes[src] and not sizes[src][3]):
                    self.add("R7.3", file, "%s is set to Blend but nothing in it is see-through: use Opaque" % label)
        used = {e for m in glb.materials for e in m.get("extensions", {})} | set(glb.doc.get("extensionsUsed", []))
        for e in sorted(used & set(IGNORED)):
            self.add("R7.2", file, "%s has no effect%s" % (e, ": " + IGNORED[e] if IGNORED[e] else ""))

    def profile(self, name):
        table = self.info.get("animations")
        table = {k.lower(): v for k, v in table.items() if isinstance(v, dict)} if isinstance(table, dict) else {}
        return table.get(name) or next((v for k, v in table.items() if "*" in k and fnmatchcase(name, k)), {})

    @staticmethod
    def other_case(wanted, hit):
        """The object the author most likely meant, as the end of a message."""
        objects = {o for g in hit for o in g["objects"]}
        near = [o for o in objects if o.lower() == wanted.lower()] or difflib.get_close_matches(wanted, objects, 1, 0.8)
        return ": did you mean %s? Capitals count" % json.dumps(near[0]) if near else ""

    def motion(self, name, file, glb):
        profile = self.profile(name)
        binds = profile.get("nodes") if isinstance(profile.get("nodes"), dict) else {}
        own = [re.sub("^anim_", "", k) for k in (profile.get("parts") if isinstance(profile.get("parts"), dict) else {})]
        names = {i: "anim_" + re.sub("^anim_", "", str(binds[glb.name(i)])) if glb.name(i) in binds else glb.name(i) for i in glb.world}
        actions = glb.get("animations")
        self.glbs[name] = {"file": file, "actions": [a.get("name", "") for a in actions], "objects": {glb.name(i) for i in glb.world}, "rigged": bool(glb.get("skins")),
                           "parts": {n[5:] for n in names.values() if n.startswith("anim_")}}
        told = set()
        for i, n in names.items():
            if not n.startswith("anim_"):
                continue
            kind, up = part_kind(n), glb.parent[i]
            while up is not None and not (names[up].startswith("anim_") and not names[up].startswith("anim_glow")):
                up = glb.parent[up]
            if up is not None and not kind.startswith("glow"):
                self.add("R8.3", file, "%s is inside %s, so it only moves with that: put it beside it" % (glb.name(i), glb.name(up)))
            elif not PARTS.match(kind) and kind not in self.parts and kind not in told and not any(fnmatchcase(k, o) for k in (kind, n[5:]) for o in own):
                told.add(kind)
                self.add("R8.1", file, 'pack.json makes %s the part "%s", but "parts" doesn\'t say how that moves: it will spin' % (glb.name(i), n[5:])
                         if glb.name(i) in binds else
                         "Zenith doesn't know %s: it will spin. Rename it, or say how it moves in pack.json" % glb.name(i))
            elif re.match(r"(spin|wheel)_", kind):
                self.axle(file, glb, i)
                near = [] if kind in self.shown or kind in own or kind in told else difflib.get_close_matches(kind, self.shown, 1, 0.9)
                if near:
                    told.add(kind)
                    self.add("R8.14", file, "%s is a name of your own, so it turns at half a turn a second: did you mean anim_%s?" % (glb.name(i), near[0]))
        for i in glb.world:
            for p in glb.prims(i):
                if "JOINTS_1" in p["attributes"]:
                    self.add("R8.5", file, "%s has more than four bones a vertex, so it stands still" % glb.name(i))
                if p.get("targets"):
                    self.add("R8.8", file, "%s has shape keys: they are ignored" % glb.name(i))
        if name.endswith("inserter") and glb.get("skins"):
            self.arm(file, glb)
        elif actions:
            if ROBOTS.match(name):
                self.add("R8.13", file, "it has a clip, which plays in the preview but stands still in the game: export without animations")
            self.clips(name, file, glb, profile, actions)

    def axle(self, file, glb, i):
        """A part whose origin was left at the model's middle, far from the part itself."""
        box = glb.bounds(glb.under(i), lights=True)
        if box is None:
            return
        lo, hi = box
        at = [glb.world[i][k][3] for k in range(3)]
        out = max(max(lo[k] - at[k], at[k] - hi[k], 0.0) for k in range(3))
        if out > 0.1 and out > 0.5 * max(hi[k] - lo[k] for k in range(3)):
            self.add("R8.2", file, "%s turns about (%.2f, %.2f, %.2f), which is %.2f tiles away from it: set its origin on its axle"
                     % (glb.name(i), at[0], at[1], at[2], out))

    def arm(self, file, glb):
        bones = [re.sub(r"[\s_.\-]", "", glb.name(j)).lower() for s in glb.get("skins") for j in s["joints"]]
        missing = [w for w, k in (("Lower Arm", "lowerarm"), ("Upper Arm", "upperarm"), ("Pincer1", "pincer"))
                   if not any(b.startswith(k) for b in bones)]
        if missing:
            self.add("R8.10", file, "its arm needs the bones Lower Arm, Upper Arm and Pincer1, Pincer2: %s missing" % " and ".join(missing))
        if sum(len(glb.prims(i)) for i in glb.world if "skin" in glb.nodes[i]) > 1:
            self.add("R8.11", file, "its arm has more than one mesh or material: only the first bends")

    def clips(self, name, file, glb, profile, actions):
        picked = profile.get("clips") if isinstance(profile.get("clips"), list) else [profile["clip"]] if profile.get("clip") else []
        have = [a.get("name", "") for a in actions]
        playing = [a for a in actions if a.get("name", "") in picked] if picked and all(p in have for p in picked) else actions
        by_state = CLIP_BY_STATE.match(name)
        moved, length = {}, 0.0
        for a in playing:
            for c in a["channels"]:
                target, s = c["target"], a["samplers"][c["sampler"]]
                key = (target.get("node"), target["path"])
                if key in moved and moved[key] is not a and not by_state:
                    self.add("R8.4", file, 'the actions %s and %s both move %s, so nothing moves: pick one with "clip" in pack.json'
                             % (json.dumps(moved[key].get("name", "")), json.dumps(a.get("name", "")), glb.name(key[0])))
                    return
                moved[key] = a
                length = max(length, glb.get("accessors")[s["input"]].get("max", [0])[0])
        if moved and not 0.05 <= length <= 4096 / 30:
            self.add("R8.6", file, "its clip is %.2f seconds long: from 0.05 to 136 works" % length)
        if by_state:
            return
        for a in playing:
            for c in a["channels"]:
                rows = glb.rows(a["samplers"][c["sampler"]]["output"])
                if len(rows) < 2 or a["samplers"][c["sampler"]].get("interpolation") == "CUBICSPLINE":
                    continue
                x, y = rows[0], rows[-1]
                gap = max(abs(p - q) for p, q in zip(x, y))
                if c["target"]["path"] == "rotation":
                    gap = min(gap, max(abs(p + q) for p, q in zip(x, y)))
                if gap > 0.02:
                    self.add("R8.7", file, "%s jumps when %s starts again: end the clip as it begins" % (
                        glb.name(c["target"]["node"]), json.dumps(a.get("name", ""))))
                    return

    def profiles(self):
        table = self.info.get("animations")
        if not isinstance(table, dict):
            return
        f = self.description_file
        for key, profile in table.items():
            if not isinstance(profile, dict):
                continue
            hit = [g for n, g in self.glbs.items() if self.profile(n) is profile]
            read = [n for n in self.models if fnmatchcase(n, key.lower())]
            if not read:
                self.add("R8.9", f, "animations: the pack has no model %s" % json.dumps(key))
                continue
            if not hit:
                continue
            nodes = profile.get("nodes") if isinstance(profile.get("nodes"), dict) else {}
            clips = profile.get("clips") if isinstance(profile.get("clips"), list) else [profile["clip"]] if profile.get("clip") else []
            parts = profile.get("parts") if isinstance(profile.get("parts"), dict) else {}
            for n in nodes:
                if not any(n in g["objects"] for g in hit):
                    self.add("R8.9", f, "animations: %s has no object %s%s" % (hit[0]["file"], json.dumps(n), self.other_case(n, hit)))
            for c in clips:
                if not any(c in g["actions"] for g in hit):
                    self.add("R8.9", f, "animations: %s has no action %s" % (hit[0]["file"], json.dumps(c)))
            for p in parts:
                bare = re.sub("^anim_", "", p)
                lost = any(not any(n in g["objects"] for g in hit) for n, to in nodes.items() if re.sub("^anim_", "", str(to)) == bare)
                if bare != "baked" and not lost and not any(fnmatchcase(k, bare) for g in hit for n in g["parts"] for k in (n, part_kind("anim_" + n))):
                    self.add("R8.9", f, "animations: %s has no part %s" % (hit[0]["file"], json.dumps(p)))

    # Sections 3, 9: what belongs together.

    def sets(self):
        aliases = self.info.get("aliases") if isinstance(self.info.get("aliases"), dict) else {}
        have = set(self.models)
        for mine, theirs in aliases.items():
            have |= {str(theirs).lower() + n[len(mine):] for n in self.models if n == mine.lower() or n.startswith(mine.lower() + "-")}
        self.have = have
        for name, row in self.rows.items():
            pieces = [p for p in row["pieces"] if name + p in have]
            if not pieces and not (row["plain"] and name in have):
                continue
            missing = [p for p in [""] * bool(row["plain"] and name + "-1" not in have) + row["pieces"] if name + p not in have]
            if missing:
                self.add("R9.1", self.models.get(name) or self.models.get(name + (pieces or [""])[0], name),
                         "%s needs %d more: %s" % (name, len(missing), _some([name + p for p in missing])))
            turns = [p for p in row["optional"] if p in ("-east", "-south", "-west")]
            some = [p for p in turns if name + p in have]
            if some and len(some) < len(turns):
                self.add("R9.2", self.models.get(name + some[0], name), "%s has %s but not %s: give all, or only the north model" % (
                    name, " ".join(some), " ".join(p for p in turns if p not in some)))
        self.variants(have)
        for name in sorted(have & set(self.models)):
            self.belt(name)
            self.pipe(name)
            self.arm_parts(name)
        self.count = {}
        for part in ("base", "space-age"):
            rows = [e for e in self.rows.values() if e["set"] == part]
            missing = [e["name"] for e in rows if not self.covers(e)]
            self.count[part] = (len(rows) - len(missing), len(rows))
            if missing:
                self.add("R3.1" if part == "base" else "R3.2", self.pack.title(), "%d of %d %s entities have no model: %s" % (
                    len(missing), len(rows), "base game" if part == "base" else "Space Age", _some(missing, 12)))

    def covers(self, row):
        for name in (row["name"], row.get("drawn_as")):
            if name and (name in self.have or name + "-1" in self.have or any(
                    name + p in self.have for p in self.rows.get(name, row)["pieces"])):
                return True
        return False

    def variants(self, have):
        numbers = {}
        for n in self.models:
            m = re.fullmatch(r"(.+)-(\d+)", n)
            if m and n not in self.known and self.is_known(m.group(1)):
                numbers.setdefault(m.group(1), set()).add(int(m.group(2)))
        for name, found in numbers.items():
            if name in ORES or name.endswith("-corpse"):
                continue
            gaps = [i for i in range(1, max(found)) if i not in found]
            file = self.models["%s-%d" % (name, min(found))]
            if gaps:
                self.add("R9.5", file, "%s-%d is missing, so the ones after it are never used" % (name, gaps[0]))
            elif name not in have:
                self.add("R9.5", file, "add the plain %s.glb beside its variants" % name)

    def belt(self, name):
        if not re.match(r"(\w+-)?(transport-belt(-curve-(left|right))?|underground-belt-(input|output)|splitter)$", name) \
                or name == "lane-splitter":
            return
        try:
            glb = Glb(self.pack.read(self.models[name]), self.models[name].lower().endswith(".glb"))
            if not any("belt_surface" in str(m.get("name", "")).lower() for m in glb.materials):
                self.add("R9.3", self.models[name], "no material has belt_surface in its name, so the belt stands still")
        except (ValueError, KeyError, IndexError, TypeError):
            pass  # said by model() already

    def arm_parts(self, name):
        if name not in ARMS or name not in self.glbs or self.glbs[name]["rigged"]:
            return
        missing = [n for n in ("inserter-arm-%s-%s" % (ARMS[name], p) for p in ("upper", "hand-open", "hand-closed")) if n not in self.have]
        if missing:
            self.add("R8.15", self.models[name], "it has no rigged arm, and the pack no %s: its arm comes from another pack" % _some(missing))

    def pipe(self, name):
        m = re.match(r"(pipe|heat-pipe)-(.+)$", name)
        if not m or m.group(2) not in self.data["pipe_shapes"]:
            return
        sides = self.data["pipe_shapes"].index(m.group(2))
        try:
            box = Glb(self.pack.read(self.models[name]), self.models[name].lower().endswith(".glb")).bounds()
        except (ValueError, KeyError, IndexError, TypeError):
            return
        if box is None or not sides:
            return
        reach = {1: -box[0][2], 2: box[1][0], 4: box[1][2], 8: -box[0][0]}
        short = [w for bit, w in ((1, "north"), (2, "east"), (4, "south"), (8, "west")) if sides & bit and reach[bit] < 0.47]
        extra = [w for bit, w in ((1, "north"), (2, "east"), (4, "south"), (8, "west")) if not sides & bit and reach[bit] > 0.47]
        if short:
            self.add("R9.4", self.models[name], "it doesn't reach the tile's edge in the %s: there will be a gap" % " and ".join(short)
                     + (". Turned the wrong way?" if extra else ""))

    def media(self):
        for (kind, _path), file in sorted(self.others.items()):
            if kind == "icons":
                form, w, h, _clear = picture(self.pack.read(file))
                if form != "PNG" or w != h or not 32 <= w <= 512:
                    self.add("R9.8", file, "an icon is a square PNG from 32 to 512 px; this is %s, %d x %d" % (form or "no picture", w, h))
            elif kind == "sounds" and b"\x01vorbis" not in self.pack.read(file)[:128]:
                self.add("R9.9", file, "it isn't Ogg Vorbis, so it won't play")

    def copies(self):
        data = os.path.join(self.factorio, "data")
        data = data if os.path.isdir(data) else self.factorio
        want = {}
        for f, size in self.pack.files.items():
            if size >= 1024:
                want.setdefault(size, []).append(f)
        for folder, _dirs, names in os.walk(data):
            for n in names:
                full = os.path.join(folder, n)
                mine = want.get(os.path.getsize(full))
                if not mine:
                    continue
                with open(full, "rb") as g:
                    theirs = hashlib.sha256(g.read()).digest()
                for f in mine:
                    if hashlib.sha256(self.pack.read(f)).digest() == theirs:
                        self.add("R2.8", f, "it is a copy of Factorio's %s: Zenith refuses the whole pack" % os.path.relpath(full, data).replace(os.sep, "/"))

    def level(self):
        """The highest level the pack meets, or None."""
        reached = None
        for level in LEVELS:
            if any(f[0] == level for f in self.found):
                break
            reached = level
        return reached


def _some(names, n=6):
    return ", ".join(names[:n]) + (" and %d more" % (len(names) - n) if len(names) > n else "")


# --- The report ----------------------------------------------------------------------------------

def report(v, wanted, show_all=False, out=print):
    order = {"basic": 0, "standard": 1, "complete": 2, "space-age": 3, "advice": 4}
    word = {"basic": "error"}
    seen = {}
    for level, file, rule, text in sorted(v.found, key=lambda f: (order[f[0]], [int(n) for n in f[2][1:].split(".")], f[1])):
        if level in ("complete", "space-age") and LEVELS.index(level) > LEVELS.index(wanted):
            continue  # said in the last lines
        seen[rule] = seen.get(rule, 0) + 1
        if seen[rule] <= 8 or show_all:
            out("%-9s %s: %s %s" % (word.get(level, level), file, rule, text))
    for rule, n in seen.items():
        if n > 8 and not show_all:
            out("          … and %d more for %s (--all shows them)" % (n - 8, rule))
    for name, (size, own) in sorted(v.sized.items()):
        out("%-9s %s: %g x %g tiles, as pack.json says%s" % ("size", name, *size, " (%g x %g in Factorio itself)" % tuple(own) if own else ""))
    count = {k: sum(f[0] == k for f in v.found) for k in order}
    level = v.level()
    bits = [t for n, t in ((count["basic"], "%d error%s" % (count["basic"], "s" * (count["basic"] != 1))),
                           (count["standard"], "%d to fix for Standard" % count["standard"]),
                           (count["advice"], "%d piece%s of advice" % (count["advice"], "s" * (count["advice"] != 1)))) if n]
    out("" if seen or v.sized else "Nothing to report.")
    out("%s: %s%s" % (v.pack.title(), "meets %s" % NAMES[level] if level else "below Basic", " (%s)" % ", ".join(bits) if bits else ""))
    out("%d model%s, %d item%s. Base game: %d of %d entities. Space Age: %d of %d." % (
        len(v.models), "s" * (len(v.models) != 1), len(v.items), "s" * (len(v.items) != 1), *v.count["base"], *v.count["space-age"]))
    out("Checked by the standard %s. It can't see: look at your models in the game too." % STANDARD)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("pack", nargs="+", help="a pack's folder or .zip")
    ap.add_argument("--level", choices=LEVELS, default="basic", help="the level the pack must meet (default: basic)")
    ap.add_argument("--factorio", metavar="FOLDER", help="your Factorio install: also look for copies of its files (R2.8)")
    ap.add_argument("--all", action="store_true", help="show every finding, not 8 a rule")
    ap.add_argument("--json", action="store_true", help="print the findings as JSON")
    a = ap.parse_args(argv)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    if a.factorio and not os.path.isdir(a.factorio):
        ap.error("no such folder: %s" % a.factorio)
    failed, results = False, []
    for path in a.pack:
        if not os.path.exists(path):
            ap.error("no such pack: %s" % path)
        try:
            pack = Pack(path)
        except (zipfile.BadZipFile, OSError) as e:
            print("error     %s: R13.1 it can't be opened as a zip: %s" % (os.path.basename(path), e))
            failed = True
            continue
        v = Validator(pack, a.factorio).run()
        pack.close()
        level = v.level()
        failed |= level is None or LEVELS.index(level) < LEVELS.index(a.level)
        if a.json:
            results.append({"pack": pack.title(), "standard": STANDARD, "level": level,
                            "findings": [dict(zip(("level", "file", "rule", "message"), f)) for f in v.found]})
        else:
            report(v, a.level, a.all)
            if len(a.pack) > 1:
                print("-" * 72)
    if a.json:
        print(json.dumps(results, indent=1, ensure_ascii=False))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
