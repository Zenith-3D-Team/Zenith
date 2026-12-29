#!/usr/bin/env python3
"""tools/remnant_tones.py on made-up prototypes and pictures, and what client/data/remnant_tones.json holds.

    python tools/test_remnant_tones.py
"""
import json
import pathlib
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import remnant_tones as tones  # noqa: E402

fails = 0


def check(ok, what):
    global fails
    if not ok:
        fails += 1
        print("FAIL:", what)


half = np.zeros((4, 4, 4), np.uint8)
half[:2] = (255, 255, 255, 255)  # white, solid
half[2] = (0, 0, 0, 255)         # black, solid
half[3] = (255, 0, 0, 100)       # see-through: left out
check(abs(tones.brightness(half) - 2 / 3) < 1e-6, "the solid pixels' mean linear luminance")
check(tones.brightness(np.zeros((2, 2, 4), np.uint8)) is None, "none without a solid pixel")
grey = np.full((2, 2, 4), (128, 128, 128, 255), np.uint8)
check(abs(tones.brightness(grey) - 0.2159) < 1e-3, "worked out in linear light")

RAW = {
    "furnace": {"oven": {"corpse": "oven-remnants"}, "mod-oven": {"corpse": ["small-scorchmark", "oven-remnants"]}, "ghostly": {}},
    "unit": {"biter": {"corpse": "biter-corpse"}},
    "straight-rail": {"rail": {"corpse": "rail-remnants-1"}},
    "corpse": {"oven-remnants": {"animation": [{"layers": [{"filename": "__m__/shadow.png", "draw_as_shadow": True},
                                                          {"filename": "__m__/oven.png"}]}]},
               "biter-corpse": {"animation": {"filename": "__m__/biter.png"}}},
    # As the game has them (base remnants.lua): no animation, a rail's pictures by direction and layer.
    "rail-remnants": {"rail-remnants-1": {"pictures": {"north": {
        "metals": {"filename": "__m__/metals.png", "width": 2, "height": 2, "x": 0, "y": 2},
        "ties": {"filename": "__m__/ties.png", "width": 2, "height": 2, "x": 0, "y": 2}}, "rail_endings": {}}}},
}
asked = []
ties = np.zeros((4, 4, 4), np.uint8)
ties[:2] = (255, 255, 255, 255)        # another direction's row: not looked at
ties[2:, :2] = (128, 128, 128, 255)    # the north one: grey
metals = np.zeros((4, 4, 4), np.uint8)
metals[2, :2] = (0, 0, 0, 255)         # half of it under black metal


def picture(file):
    asked.append(file)
    return {"__m__/oven.png": grey, "__m__/ties.png": ties, "__m__/metals.png": metals}.get(file)


out = tones.build(RAW, picture)
check(out == {"of": {"oven": 0.216, "mod-oven": 0.216, "rail": 0.108}, "other": 0.162}, f"each building its wreck's, a rail by its layers: {out}")
check(asked.count("__m__/oven.png") == 1 and "__m__/biter.png" not in asked and "__m__/shadow.png" not in asked,
      f"each picture once, no creature's, no shadow: {asked}")

DATA = json.loads((pathlib.Path(__file__).resolve().parents[1] / "client/data/remnant_tones.json").read_text(encoding="utf-8"))
check(all(0.02 < v < 0.25 for v in DATA["of"].values()) and 0.06 < DATA["other"] < 0.11, "wrecks are dark: %s" % DATA["other"])
for name in ("gun-turret", "assembling-machine-1", "storage-tank", "solar-panel", "nuclear-reactor", "foundry", "transport-belt", "straight-rail",
             "curved-rail-a", "half-diagonal-rail"):
    check(name in DATA["of"], name + " is measured")

print("remnant_tones: %s" % ("PASS" if fails == 0 else "%d FAILS" % fails))
sys.exit(1 if fails else 0)
