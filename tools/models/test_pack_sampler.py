"""pack_sampler.py: a pack's model gets only the texture filters of its maker's newer export."""
import os
import sys
import tempfile
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pack_sampler  # noqa: E402
from character_smg import read_glb, write_glb  # noqa: E402

LINEAR = [{"magFilter": 9729, "minFilter": 9987}]
CLOSEST = [{"magFilter": 9728, "minFilter": 9984}]


def model(samplers, picture=b"pict", **more):
    doc = {"asset": {"version": "2.0"}, "buffers": [{}], "bufferViews": [{"buffer": 0, "byteLength": len(picture)}],
        "images": [{"bufferView": 0, "mimeType": "image/png"}], "textures": [{"sampler": 0, "source": 0}],
        "materials": [{"name": "Gun_Turret"}], "samplers": samplers}
    doc.update(more)
    return write_glb(doc, picture)


def main():
    old = model(LINEAR, extras={"zenith_action_seconds": [1.0, 1.1]})
    with tempfile.TemporaryDirectory() as tmp:
        pack, export, out = (os.path.join(tmp, n) for n in ("pack.zip", "new.glb", "out.zip"))
        with zipfile.ZipFile(pack, "w") as z:
            z.writestr("gun-turret.glb", old)
            z.writestr("other.glb", b"kept")
        with open(export, "wb") as f:
            f.write(model(CLOSEST, nodes=[{"name": "Empty"}]))
        pack_sampler.build(pack, "gun-turret.glb", export, out)
        with zipfile.ZipFile(out) as z:
            doc, blob = read_glb(z.read("gun-turret.glb"))
            assert z.read("other.glb") == b"kept"
        want, want_blob = read_glb(old)
        want["samplers"] = CLOSEST
        assert doc == want and blob == want_blob, doc
    try:
        pack_sampler.resample(old, model(CLOSEST, picture=b"diff"))
    except SystemExit:
        pass
    else:
        raise AssertionError("another picture has to be refused")
    print("test_pack_sampler: PASS")


if __name__ == "__main__":
    main()
