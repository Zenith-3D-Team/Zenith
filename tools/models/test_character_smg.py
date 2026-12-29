"""tools/models/character_smg.py on small made-up files: python tools/models/test_character_smg.py"""
import json
import pathlib
import struct
import sys
import tempfile
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import character_smg as tool  # noqa: E402


def glb(clips, first="Root", shift=0.0, alpha="BLEND", extra_node=False):
    """A one-triangle skinned model of two joints; `clips`: name -> the second joint's x. `extra_node` moves the indices."""
    blob, views, accs = bytearray(), [], []

    def acc(kind, comp, values):
        fmt = {5126: "f", 5123: "H", 5121: "B"}[comp]
        while len(blob) % 4:
            blob.append(0)
        data = struct.pack("<%d%s" % (len(values), fmt), *values)
        views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
        blob.extend(data)
        accs.append({"bufferView": len(views) - 1, "componentType": comp, "type": kind, "count": len(values) // tool.WIDTH[kind]})
        return len(accs) - 1
    unit = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
    prim = {"attributes": {"POSITION": acc("VEC3", 5126, [shift, 0, 0, 1, 0, 0, 0, 1, 0]),
        "JOINTS_0": acc("VEC4", 5121, [0] * 12), "WEIGHTS_0": acc("VEC4", 5126, [1.0, 0, 0, 0] * 3)},
        "indices": acc("SCALAR", 5123, [0, 1, 2]), "material": 0}
    nodes = ([{"name": "Armour"}] if extra_node else []) + [{"name": first}, {"name": "Weapon"}]
    at = len(nodes) - 2
    nodes[at]["children"] = [at + 1]
    doc = {"asset": {"version": "2.0"}, "nodes": nodes, "meshes": [{"primitives": [prim]}],
        "skins": [{"joints": [at, at + 1], "inverseBindMatrices": acc("MAT4", 5126, unit * 2)}],
        "materials": [{"alphaMode": alpha}], "animations": [{"name": n,
            "samplers": [{"input": acc("SCALAR", 5126, [0.0]), "output": acc("VEC3", 5126, [x, 0, 0])}],
            "channels": [{"sampler": 0, "target": {"node": at + 1, "path": "translation"}}]} for n, x in clips.items()],
        "accessors": accs, "bufferViews": views, "buffers": [{}]}
    return tool.write_glb(doc, blob)


def main():
    new = glb({"Pistol_Fire": 9.0, "SMG_Aim": 1.0, "SMG_Fire": 2.0, "SMG_Movement": 3.0})
    old = glb({"Pistol_Fire": 5.0}, extra_node=True)
    with tempfile.TemporaryDirectory() as folder:
        d = pathlib.Path(folder)
        with zipfile.ZipFile(d / "in.zip", "w") as z:
            z.writestr(tool.CHARACTER, old)
            z.writestr("wall.glb", b"wall")
            z.writestr("pack.json", '{"description": "engineer (pickaxe, and pistol)"}')
        (d / "c.glb").write_bytes(new)
        (d / "s.glb").write_bytes(glb({}))
        tool.build(d / "in.zip", d / "c.glb", d / "s.glb", d / "out.zip")
        with zipfile.ZipFile(d / "out.zip") as z:
            doc, blob = tool.read_glb(z.read(tool.CHARACTER))
            got = {}
            for a in doc["animations"]:
                assert doc["nodes"][a["channels"][0]["target"]["node"]]["name"] == "Weapon"
                got[a["name"]] = struct.unpack("<3f", tool.values(doc, blob, a["samplers"][0]["output"]))[0]
            assert got == {"Pistol_Fire": 5.0, "SMG_Aim": 1.0, "SMG_Fire": 2.0, "SMG_Movement": 3.0}, got
            assert z.read("wall.glb") == b"wall"
            assert "submachine gun" in json.loads(z.read("pack.json"))["description"]
            mat = tool.read_glb(z.read(tool.SMG))[0]["materials"][0]
            assert mat["alphaMode"] == "MASK" and mat["extras"]["zenith_linear_base_color"], mat
    for other in (glb({}, shift=0.5), glb({}, first="Hips")):
        try:
            tool.add_clips(old, other)
        except SystemExit:
            continue
        raise AssertionError("another engineer was accepted")
    print("character_smg: ok")


if __name__ == "__main__":
    main()
