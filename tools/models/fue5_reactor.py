#!/usr/bin/env python3
"""FUE5's nuclear reactor in the colours of Factorio's: a cream dome instead of a grey one, brown hoses instead of copper.

    python tools/models/fue5_reactor.py [--out FILE]

The model is one mesh with one picture, so its parts are told apart by the picture's own colours: the shell is its light
grey, the hoses its orange; the dark metal, the red cables and the black stay. Only the base colour picture inside
client/assets/models/packs/fue5/nuclear-reactor.glb is graded (a JPEG again), once: the file says so in its `asset`.
FUE5's files are CC BY-NC-SA 3.0 and so is the result (the pack's README.md). Needs numpy and Pillow.
"""
import argparse
import io
import json
from pathlib import Path
import struct

import numpy as np
from PIL import Image, ImageFilter

MODEL = Path(__file__).resolve().parents[2] / "client/assets/models/packs/fue5/nuclear-reactor.glb"
DONE = "zenith_grade"
# The means of the two parts in FUE5's picture, and what they become: the shell and the hoses of Factorio's reactor.png
# without the light painted on them.
SHELL, CREAM = (129., 128., 123.), (184., 179., 150.)
HOSE, BROWN = (152., 113., 91.), (112., 74., 52.)


def linear(c):
    return np.where(c <= .04045, c / 12.92, ((c + .055) / 1.055) ** 2.4)


def screen(c):
    c = np.clip(c, 0., 1.)
    return np.where(c <= .0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - .055)


def step(a, b, x):
    t = np.clip((x - a) / (b - a), 0., 1.)
    return t * t * (3 - 2 * t)


def graded(picture):
    rgb = np.asarray(picture.convert("RGB")).astype(float)
    # Asked of a softened picture, or single grey texels between a hose's ribs count as shell.
    soft = np.asarray(picture.convert("RGB").filter(ImageFilter.GaussianBlur(5))).astype(float)
    top, low, mean = soft.max(-1), soft.min(-1), soft.mean(-1)
    vivid = (top - low) / np.maximum(top, 1.)
    shell = step(88., 112., mean) * (1 - step(.20, .28, vivid))
    # Orange: red over green over blue, the green still more than half of the red (the cables' red has less).
    hose = step(.27, .36, vivid) * step(25., 45., mean) * step(.45, .55, soft[..., 1] / np.maximum(soft[..., 0], 1.)) \
        * (soft[..., 0] > soft[..., 1]) * (soft[..., 1] > soft[..., 2])
    out = linear(rgb / 255.)
    for share, was, now in ((shell, SHELL, CREAM), (hose, HOSE, BROWN)):
        gain = linear(np.array(now) / 255.) / linear(np.array(was) / 255.)
        out *= 1 + share[..., None] * (gain - 1)
    return Image.fromarray(np.rint(screen(out) * 255).astype(np.uint8))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=MODEL)
    out = parser.parse_args().out
    raw = MODEL.read_bytes()
    size = struct.unpack_from("<I", raw, 12)[0]
    doc, blob = json.loads(raw[20:20 + size]), raw[28 + size:]
    if doc["asset"].get("extras", {}).get(DONE):
        print("graded already")
        return
    texture = doc["textures"][doc["materials"][0]["pbrMetallicRoughness"]["baseColorTexture"]["index"]]
    image = doc["images"][texture["source"]]
    kept = []
    for i, view in enumerate(doc["bufferViews"]):
        start = view.get("byteOffset", 0)
        part = blob[start:start + view["byteLength"]]
        if i == image["bufferView"]:
            stream = io.BytesIO()
            graded(Image.open(io.BytesIO(part))).save(stream, "JPEG", quality=91, subsampling=0)
            part = stream.getvalue()
        kept.append(part)
    body = bytearray()
    for view, part in zip(doc["bufferViews"], kept):
        body.extend(bytes(-len(body) % 4))
        view["byteOffset"], view["byteLength"] = len(body), len(part)
        body.extend(part)
    body.extend(bytes(-len(body) % 4))
    doc["buffers"][0]["byteLength"] = len(body)
    doc["asset"].setdefault("extras", {})[DONE] = "fue5_reactor.py"
    text = json.dumps(doc, separators=(",", ":"), ensure_ascii=False).encode()
    text += b" " * (-len(text) % 4)
    out.write_bytes(struct.pack("<4sIIII", b"glTF", 2, 28 + len(text) + len(body), len(text), 0x4e4f534a) + text
                    + struct.pack("<II", len(body), 0x004e4942) + body)
    print(f"{out}: {len(raw)} -> {out.stat().st_size} bytes")


if __name__ == "__main__":
    main()
