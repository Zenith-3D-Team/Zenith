#!/usr/bin/env python3
"""Writes client/data/decoratives.json: which pictures each decorative (grass, flowers, small
rocks, decals) has, read from Factorio's own prototype data like tools/icon_index.py.

    python tools/decor_index.py [--factorio DIR] [--dump data-raw-dump.json] [--out FILE]

Runs `factorio --dump-data` (no window; the headless build works too) and keeps only file names
and numbers: the client loads the pictures from the player's own install at runtime
(decoratives.gd).

Format: {name: {"layer": render layer, "box": [x1, y1, x2, y2] (collision box, tiles),
"pics": [[file, x, y, width, height, scale, shift x, shift y, tint?], ...], "more": [the same, ...]?}} where file is relative to
Factorio's data folder ("base/graphics/decorative/..."), x and y the picture's corner in the file
(sheets hold several), width and height in pixels, scale as in the prototype (0.5 for the usual
high-resolution pictures, so 32 pixels a tile at 1) and shift in tiles. tint is [r, g, b, a, how]: how
1 when Factorio blends it over the picture (`tint_as_overlay`), 0 when it multiplies. Measured in the
game's own pictures (Vulcanus, whole pieces found again pixel by pixel): with `tint_as_overlay` it is an
overlay blend, but not on the "decals" layer, which multiplies all the same. A tint of 1, 1, 1 is left out.
"pics" holds the first MAX_PICS variants and "more" the others: clients before "more" put all of "pics"
side by side in one texture, where 30 big decals don't fit.
"""

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import icon_index  # noqa: E402

OUT = os.path.join(icon_index.REPO, "client", "data", "decoratives.json")
MAX_PICS = 8


def sprites(pictures):
    """The pictures of a SpriteVariations as plain sprites: a list of sprites, or one sheet with
    variation_count variants in rows of line_length, in one file or lines_per_file rows to a file. A sprite
    with layers uses its first."""
    if isinstance(pictures, dict):
        if "sheet" in pictures:
            return sprites(pictures["sheet"])
        if "layers" in pictures:
            return sprites(pictures["layers"][0])
        count = int(pictures.get("variation_count", 1))
        files = pictures.get("filenames")
        if count > 1 and ("filename" in pictures or files):
            per_row = int(pictures.get("line_length", count)) or count
            per_file = int(pictures.get("lines_per_file", 1)) if files else count
            out = []
            for i in range(count):
                s = dict(pictures)
                row = i // per_row
                if files:
                    if row // per_file >= len(files):
                        break
                    s["filename"] = files[row // per_file]
                    row %= per_file
                s["x"] = int(pictures.get("x", 0)) + (i % per_row) * int(pictures["width"])
                s["y"] = int(pictures.get("y", 0)) + row * int(pictures["height"])
                out.append(s)
            return out
        return [pictures]
    out = []
    for p in pictures or []:
        out += sprites(p)
    return out


def tint_of(s, layer):
    t = icon_index.tint_of(s.get("tint"))
    if t is None or t == [1.0, 1.0, 1.0, 1.0]:
        return None
    return t + [1 if s.get("tint_as_overlay") and layer != "decals" else 0]


def record(s, layer="decorative"):
    if "filename" not in s or "width" not in s or "height" not in s:
        size = s.get("size")
        if "filename" not in s or size is None:
            return None
        w, h = (size, size) if isinstance(size, (int, float)) else size
    else:
        w, h = s["width"], s["height"]
    shift = icon_index.shift_of(s.get("shift")) or [0, 0]
    out = [icon_index.file_of(s["filename"]), int(s.get("x", 0)), int(s.get("y", 0)), int(w), int(h),
           float(s.get("scale", 1)), round(float(shift[0]), 4), round(float(shift[1]), 4)]
    tint = tint_of(s, layer)
    return out + [tint] if tint else out


def box_of(b):
    if not b:
        return [-0.5, -0.5, 0.5, 0.5]
    a, z = b[0], b[1]
    a = [a.get("x", 0), a.get("y", 0)] if isinstance(a, dict) else a
    z = [z.get("x", 0), z.get("y", 0)] if isinstance(z, dict) else z
    return [round(float(v), 3) for v in (a[0], a[1], z[0], z[1])]


def entry(proto):
    """A prototype's entry, or None without pictures."""
    layer = proto.get("render_layer", "decorative")
    pics = [r for r in (record(s, layer) for s in sprites(proto.get("pictures"))) if r]
    if not pics:
        return None
    out = {"layer": layer, "box": box_of(proto.get("collision_box")), "pics": pics[:MAX_PICS]}
    if len(pics) > MAX_PICS:
        out["more"] = pics[MAX_PICS:]
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--factorio", default=icon_index.FACTORIO)
    parser.add_argument("--dump", help="a data-raw-dump.json of this install made before, instead of running the game")
    parser.add_argument("--out", default=OUT)
    args = parser.parse_args()
    if args.dump:
        with open(args.dump, encoding="utf-8") as f:
            raw = json.load(f)
    else:
        raw = icon_index.dump(args.factorio)
    index, empty = {}, []
    for name, proto in sorted(raw.get("optimized-decorative", {}).items()):
        rec = entry(proto)
        if rec is None:
            empty.append(name)
            continue
        index[name] = rec
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(index, f, separators=(",", ":"), sort_keys=True)
        f.write("\n")
    print("%d decoratives written to %s; %d without pictures: %s" % (len(index), args.out, len(empty), ", ".join(empty[:10])))


if __name__ == "__main__":
    main()
