"""Tests of the Cozy pack's builder (tools/models/stylized/) that need no built pack:

- items lie on the belts' surface (pack.json's belt_item_height), not on their rails;
- every heat pipe piece has a part that glows, seen from above: the client lights it once the pipe is hot;
- the combinators' signs look the same from all four sides, as the sign turns with the machine;
- a worm's eyes are over its mouth, standing and bent at its target as the client bends it, and its colours aren't neon;
- iron ore is a grey blue, not a sky blue.

    python3 tools/models/test_cozy_pack.py
"""

import colorsys
import math
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(HERE, "stylized"))
import build_cozy_pack as pack  # noqa: E402
import cozy_belts  # noqa: E402
import cozy_creatures  # noqa: E402
import cozy_extras  # noqa: E402
import cozy_kit as kit  # noqa: E402
import cozy_ores  # noqa: E402,F401  (its colours)
import cozy_pipes  # noqa: E402
import cozy_rig  # noqa: E402

fails = 0


def check(ok, what):
    global fails
    if not ok:
        fails += 1
        print("FAIL:", what)


def corners(k, *mats):
    """The corners of a kit's parts of these materials, one row each (all of them with none named)."""
    got = [b[1].reshape(-1, 3) for b in k.batches if not mats or b[0] in mats]
    return np.concatenate(got) if got else np.zeros((0, 3))


def srgb(linear):
    return [12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055 for c in np.clip(linear, 0.0, 1.0)]


def test_belt_height():
    check(pack.PACK_JSON.get("belt_item_height") == cozy_belts.BELT_TOP, "items lie at the belts' surface")


def seen_from_above(k, mats):
    """Whether something of `mats` is the topmost at one of its triangles' middles."""
    tris = np.concatenate([b[1] for b in k.batches])
    glows = np.concatenate([np.full(len(b[1]), b[0] in mats) for b in k.batches])
    clear = np.concatenate([np.full(len(b[1]), b[0] == "Glass") for b in k.batches])
    a, b, c = (tris[:, i][:, [0, 2]] for i in range(3))
    area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    for p in tris[glows].mean(axis=1):
        q = p[[0, 2]]
        w = [((v[:, 0] - u[:, 0]) * (q[1] - u[:, 1]) - (v[:, 1] - u[:, 1]) * (q[0] - u[:, 0])) / np.where(np.abs(area) < 1e-9, np.inf, area)
             for u, v in ((b, c), (c, a), (a, b))]
        over = (np.min(w, axis=0) > 1e-6) & ~clear
        high = sum(w[i] * tris[:, i, 1] for i in range(3))
        if not (over & (high > p[1] + 1e-4)).any():
            return True
    return False


def test_heat_pipes():
    for shape, dirs in cozy_pipes.SHAPES.items():
        check(seen_from_above(cozy_pipes.build_heat_pipe(dirs), kit.EMISSIVE), f"heat-pipe-{shape} glows, seen from above")
    for dirs in ("ns", "ew"):
        k = cozy_pipes.build_heat_window(dirs)
        check(seen_from_above(k, kit.EMISSIVE), f"the {dirs} heat pipe with a window glows")


def test_signs():
    for name in ("arithmetic", "decider", "selector"):
        sign = cozy_extras.SIGNS[name + "-combinator"]
        k = kit.Kit()
        sign(k, 0.5)
        for name_of, only in [("its shape", None)] + [(m, m) for m in sorted({b[0] for b in k.batches})]:
            p = (corners(k, only) if only else corners(k)) - (0.0, 0.0, cozy_extras.SIGN_Z)
            rows = lambda q: {tuple(r) for r in np.round(q, 3) + 0.0}
            check(rows(p) == rows(np.stack([p[:, 2], p[:, 1], -p[:, 0]], axis=1)), f"the {name} combinator's sign is the same after a quarter turn ({name_of})")


def bent(p, high):
    """factorio_material.gdshaderinc's attacking worm (rig_mode 4), at rest between two breaths."""
    step = lambda a, b, x: (lambda t: t * t * (3.0 - 2.0 * t))(np.clip((x - a) / (b - a), 0.0, 1.0))
    t = step(0.06 * high, 0.9 * high, p[:, 1]) * (1.0 - step(0.3 * high, 0.55 * high, np.hypot(p[:, 0], p[:, 2])))
    a = cozy_creatures.WORM_BEND * t * t
    c, s = np.cos(a), np.sin(a)
    return np.stack([p[:, 0], p[:, 1] * c + p[:, 2] * s, -p[:, 1] * s + p[:, 2] * c], axis=1)


def test_worm():
    with open(os.path.join(ROOT, "client", "shaders", "factorio_material.gdshaderinc"), encoding="utf-8") as f:
        lunge = re.search(r"attack \* \(([0-9.]+) \+ [0-9.]+ \* spit\)", f.read())
    check(lunge is not None and float(lunge.group(1)) == cozy_creatures.WORM_BEND, "WORM_BEND is the shader's")
    k = cozy_creatures.build_worm()
    high = corners(k)[:, 1].max()
    eyes, mouth = corners(k, "egg_yolk"), corners(k, "mouth_worm")
    check(len(eyes) > 0, "a worm has eyes")
    check(eyes[:, 1].min() > mouth[:, 1].mean(), "standing, its eyes are over its mouth")
    eyes, mouth = bent(eyes, high), bent(mouth, high)
    check(eyes[:, 1].min() > mouth[:, 1].mean() and eyes[:, 1].mean() > mouth[:, 1].max() - 0.1, "bent at its target, its eyes are over its mouth, not under its chin")
    pupils = bent(corners(k, "pupil"), high)
    check(pupils[:, 2].mean() < eyes[:, 2].mean() - 0.05, "and they look where it bends")
    own = np.array(pack.hex_to_linear(kit.PALETTE["flesh_worm"][0]))
    for tier, tints in cozy_rig._data("creature_skins")["big-worm-turret"]["tiers"].items():
        for what, (shade, cover) in (("back", cozy_creatures.HIDE), ("ridges", cozy_creatures.RIDGE)):
            cover *= tints[1][3]
            _h, s, v = colorsys.rgb_to_hsv(*srgb(own * (1.0 - cover) + np.array(tints[0][:3]) * shade * cover))
            check(s * v < 0.60, f"{tier}'s {what}: a calm colour (saturation {s:.2f}, brightness {v:.2f})")


def test_iron():
    for name, most in (("ore_blue", 0.30), ("ore_blue_light", 0.30), ("ore_blue_dark", 0.38)):
        h, s, v = colorsys.rgb_to_hsv(*pack.hex_to_srgb(kit.PALETTE[name][0]))
        check(0.10 < s < most and 0.53 < h < 0.63, f"{name} is a grey blue (hue {math.degrees(h * math.tau):.0f}, saturation {s:.2f})")


if __name__ == "__main__":
    for test in (test_belt_height, test_heat_pipes, test_signs, test_worm, test_iron):
        test()
    print("COZY PACK FAILS:", fails)
    sys.exit(1 if fails else 0)
