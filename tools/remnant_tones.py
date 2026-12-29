#!/usr/bin/env python3
"""Writes client/data/remnant_tones.json: how bright the wreck of each building is in Factorio, measured from the
remnants' sprites in the player's install. Only these numbers are kept, nothing of the pictures.

    python tools/remnant_tones.py [--factorio DIR] [--dump data-raw-dump.json]

{"of": {building: brightness}, "other": the middle one of all, for mods' buildings}. Brightness: the mean over the
sprite's solid pixels of its linear luminance (Rec. 709), shadows, player colours and lights left out. The client darkens
the wrecks it makes of its own models to it (client/scripts/world/model_library.gd _tones_of)."""
import argparse
import json
import os
import statistics
import sys

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import icon_index  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "client", "data", "remnant_tones.json")
LEFT_OUT = ("draw_as_shadow", "draw_as_glow", "draw_as_light", "apply_runtime_tint")
SOLID = 0.9


def sheet_of(anim):
    """The first picture of an animation that is the wreck itself, or None."""
    if isinstance(anim, list):
        return next((s for s in map(sheet_of, anim) if s), None)
    if not isinstance(anim, dict):
        return None
    if "layers" in anim:
        return sheet_of(anim["layers"])
    if "filename" in anim or anim.get("filenames"):
        return None if any(anim.get(k) for k in LEFT_OUT) else anim.get("filename") or anim["filenames"][0]
    return next((s for k in ("north", "sheet", "sheets") for s in [sheet_of(anim.get(k))] if s), None)


RAIL_LAYERS = ("stone_path_background", "stone_path", "ties", "backplates", "metals")  # as Factorio draws them, bottom first


def rail_layers(pictures):
    """A rail's wreck facing north as its pictures one over another, or [] (RailPictureSet)."""
    north = pictures.get("north") if isinstance(pictures, dict) else None
    return [north[k] for k in RAIL_LAYERS if isinstance(north, dict) and isinstance(north.get(k), dict) and north[k].get("filename")]


def laid(layers, picture):
    """Pictures of one size and place laid over each other, as one RGBA array, or None. Each is cut to its first variation."""
    out = None
    for layer in layers:
        pixels = picture(layer["filename"])
        if pixels is None:
            continue
        x, y = layer.get("x", 0), layer.get("y", 0)
        cut = pixels[y:y + layer.get("height", layer.get("size", 0)), x:x + layer.get("width", layer.get("size", 0))].astype(np.float64)
        if out is None:
            out = np.zeros_like(cut)
        if cut.shape != out.shape:
            continue  # (a mod's of another size)
        over = cut[..., 3:] / 255
        alpha = over + out[..., 3:] / 255 * (1 - over)
        colour = cut[..., :3] * over + out[..., :3] * out[..., 3:] / 255 * (1 - over)
        out = np.concatenate([colour / np.maximum(alpha, 1e-6), alpha * 255], -1)
    return out


def brightness(rgba):
    """The mean linear luminance of the solid pixels of an 8-bit RGBA array, or None without any."""
    solid = rgba[rgba[..., 3] >= SOLID * 255][:, :3].astype(np.float64) / 255
    if not len(solid):
        return None
    linear = np.where(solid <= 0.04045, solid / 12.92, ((solid + 0.055) / 1.055) ** 2.4)
    return float((linear @ [0.2126, 0.7152, 0.0722]).mean())


def build(d, picture):
    """`picture(file)`: its RGBA array, or None when the install hasn't got it."""
    seen, of = {}, {}
    for protos in d.values():
        for name, proto in protos.items():
            corpse = proto.get("corpse") if isinstance(proto, dict) else None
            for c in corpse if isinstance(corpse, list) else [corpse]:
                if not isinstance(c, str) or "remnants" not in c:
                    continue
                if c not in seen:
                    remains = next((d[t][c] for t in ("corpse", "rail-remnants") if c in d.get(t, {})), {})
                    file = sheet_of(remains.get("animation")) if remains else None
                    pixels = picture(file) if file else laid(rail_layers(remains.get("pictures")), picture)
                    seen[c] = brightness(pixels) if pixels is not None else None
                if seen[c]:
                    of[name] = round(seen[c], 3)
                    break
    known = [v for v in seen.values() if v]
    return {"of": of, "other": round(statistics.median(known), 3) if known else 0.084}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--factorio", default=icon_index.FACTORIO)
    parser.add_argument("--dump", help="read a data-raw-dump.json instead of running Factorio")
    args = parser.parse_args()
    if args.dump:
        with open(args.dump, encoding="utf-8") as f:
            d = json.load(f)
    else:
        d = icon_index.dump(args.factorio)

    def picture(file):
        path = os.path.join(args.factorio, "data", *file.replace("__", "").split("/"))
        return np.asarray(Image.open(path).convert("RGBA")) if os.path.exists(path) else None

    out = build(d, picture)
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, separators=(",", ":"), sort_keys=True)
        f.write("\n")
    print("wrote %s: %d buildings, the middle one %.3f" % (OUT, len(out["of"]), out["other"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
