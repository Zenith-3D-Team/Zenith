"""Build the three socket inserts for BeaconLights, with one shared material."""
import argparse
from io import BytesIO
from math import cos, pi, sin, tau
from pathlib import Path

from PIL import Image

import finish
from forge import GLB, O, Part, Z


class Insert(Part):
    def __init__(self, tier):
        super().__init__(f"tier{tier}", O, Z, None)
        self.masks = []

    def face(self, mat, points, *args, **kwargs):
        # The enamel takes the primary colour. Only fitted bulbs take the secondary.
        mask = (float(mat == "enamel"), float(mat == "ceramic"), 0., 1.)
        self.masks.extend([mask] * len(points))
        super().face(mat, points, *args, **kwargs)


def module(tier):
    p = Insert(tier)
    # Only this foot enters the combs, including on the sloping FUE5 sockets.
    p.box("rubber", (0, 0, .04), (.321, .321, .08))
    p.box("enamel", (0, 0, .113), (.484, .484, .102), .034)
    for sign in (-1, 1):
        p.prism("steel", [(x*sign, y*sign, .158) for x, y in
                          ((-.194, -.023), (-.194, .194), (.023, .194))], (0, 0, .02))

    # Clipped rail, flared bezels and three round lenses, including dark spares.
    rail = [(-.248, -.048), (-.206, -.087), (.206, -.087), (.248, -.048),
            (.248, .048), (.206, .087), (-.206, .087), (-.248, .048)]
    p.prism("black", [((u-v)*cos(pi/4), (u+v)*sin(pi/4), .159) for u, v in rail], (0, 0, .04))
    for j in range(3):
        d = (j-1)*.115
        lens = "ceramic" if j < tier else "glass"
        p.cyl("cap_steel", (d, d, .198), (d, d, .217), .081, 10, r2=.066, caps=False)
        p.cyl(lens, (d, d, .217), (d, d, .24), .066, 10, r2=.06, caps=False)
        p.cyl(lens, (d, d, .24), (d, d, .258), .06, 10, r2=.037, caps=False)
        p.face(lens, [(d+.037*cos(i*tau/10), d+.037*sin(i*tau/10), .258) for i in range(10)])
    for u, mat in ((-.154, "green"), (-.105, "yellow")):
        p.pipe(mat, [(u, -.195, .15), (u, -.257, .134), (u, -.261, .077)], .022, 4)
    return p


def insert_atlas(swatches):
    # The module shader reads only base colour. Keep the Foundry UV layout
    # and its padded swatches, but bake just that map at 32 pixels per tile.
    glb = GLB(())
    glb.swatches = {key: i for i, key in enumerate(sorted(swatches))}
    atlas = Image.new("RGB", (128, 128))
    for key, i in glb.swatches.items():
        name = list(finish.PALETTE)[key]
        colour = finish.tile(name, finish.PALETTE[name])[0]
        atlas.paste(colour.resize((32, 32), Image.Resampling.BOX), (i%4*32, i//4*32))
    png = BytesIO()
    atlas.save(png, "PNG")
    glb.data.clear()
    glb.doc["bufferViews"].clear()
    glb.doc["images"] = [dict(bufferView=glb.buffer(png.getvalue()), mimeType="image/png")]
    glb.doc["textures"] = [dict(source=0)]
    glb.doc["materials"] = [dict(name="alloy", pbrMetallicRoughness=dict(
        baseColorTexture=dict(index=0), metallicFactor=.35, roughnessFactor=.38))]
    return glb


def build(path):
    parts = [module(tier) for tier in (1, 2, 3)]
    swatches = {int(u*finish.GRID) + finish.GRID*int(v*finish.GRID)
                for p in parts for _, _, (u, v) in p.groups["alloy"][0]}
    glb = insert_atlas(swatches)
    for p in parts:
        vertices, indices = p.groups["alloy"]
        assert len(vertices) == len(p.masks) and len(indices) <= 350*3
        assert min(xyz[1] for xyz, _, _ in vertices) == 0
        glb.part(p, None, 0)
        attrs = glb.doc["meshes"][-1]["primitives"][0]["attributes"]
        attrs["COLOR_0"] = glb.array(p.masks)
        print(p.name, len(indices)//3, "triangles")
    glb.save(path)
    assert path.stat().st_size < 150_000


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="output folder")
    build(parser.parse_args().out / "beacon-module.glb")
