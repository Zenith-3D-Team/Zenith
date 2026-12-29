#!/usr/bin/env python3
"""Cozy's cliffs. The shapes stay as shipped, so every piece still joins its neighbours; the colours say what is
what: light tops, blocks in three tones, layers in the rock face, a darker foot."""

import os

import numpy as np

import build_cozy_pack as pack
import cozy_kit as kit
import cozy_repaint
from cozy_repaint import Roles

# The client seats a cliff on the low side of a hill by its material's name, so Nauvis's pieces keep theirs; the
# colours are then on the corners (cozy_repaint, `one`).
NAMES = {"cliff_stone_tan": "cliff-nauvis", "cliff_stone_tan-old": "cliff-rock"}
kit.PALETTE.update({
    "cliff-nauvis": ("#EBD3A2", 0.92, 0.00), "cliff-rock": ("#EBD3A2", 0.92, 0.00),
    "cliff_stone_tan": ("#C9A074", 0.92, 0.00), "cliff_stone_tan_light": ("#DDBB8C", 0.92, 0.00), "cliff_stone_tan_dark": ("#A67C58", 0.94, 0.00), "cliff_stone_tan_top": ("#EBD3A2", 0.92, 0.00),
    "cliff_stone_red": ("#C46A55", 0.92, 0.00), "cliff_stone_red_light": ("#DC8D6E", 0.92, 0.00), "cliff_stone_red_dark": ("#7C4650", 0.94, 0.00), "cliff_stone_red_top": ("#EDAE88", 0.92, 0.00),
    "cliff_stone_marsh": ("#98957A", 0.92, 0.00), "cliff_stone_marsh_light": ("#B9B48F", 0.92, 0.00), "cliff_stone_marsh_dark": ("#6B6C5C", 0.94, 0.00), "cliff_moss": ("#93B455", 0.94, 0.00), "cliff_moss_light": ("#B4CC6E", 0.94, 0.00), "cliff_root": ("#B98A62", 0.90, 0.00),
    "cliff_stone_ash": ("#8C8181", 0.92, 0.00), "cliff_stone_ash_light": ("#A99C98", 0.92, 0.00), "cliff_stone_ash_dark": ("#5C5359", 0.94, 0.00), "cliff_stone_ash_top": ("#CABDB2", 0.92, 0.00),
})
TOPS = {"cliff_stone_marsh": ("cliff_moss", "cliff_moss_light")}  # what lies on top, where it isn't just lighter rock


def _colours(rock):
    """A function that colours one surface: every loose part is a block or the hill behind them."""
    top = TOPS.get(rock, (rock + "_top", rock + "_top"))

    def faces(s):
        w, part = s["world"], s["part"]
        n = np.cross(w[:, 1] - w[:, 0], w[:, 2] - w[:, 0])
        up = n[:, 1] / np.maximum(np.linalg.norm(n, axis=1), 1e-12)
        mid, high = w.mean(axis=1), w[:, :, 1].max()
        end = np.abs(n[:, ::2]).max(axis=1) > 0.985 * np.linalg.norm(n, axis=1)
        count = np.bincount(part)
        hill = part == count.argmax()
        tone = np.array([rock, rock + "_light", rock, rock + "_dark"], dtype=object)[(part * 7 + part // 3) % 4]
        # the hill behind the blocks: layers of rock, a finger thick, waving a little
        wave = mid[:, 1] + 0.07 * np.sin(mid[:, 0] * 2.3 + mid[:, 2] * 1.7)
        tone[hill] = np.array([rock + "_dark", rock, rock + "_dark", rock + "_light"], dtype=object)[np.floor(wave[hill] / high * 5.0).astype(int) % 4]
        roots = _thin(s) if rock == "cliff_stone_marsh" else np.zeros(len(part), dtype=bool)
        lies = (up > 0.72) & (mid[:, 1] > 0.34 * high)
        tone[lies] = np.array(top, dtype=object)[part[lies] % 2]
        tone[(up > 0.72) & (mid[:, 1] <= 0.34 * high) & ~hill] = rock + "_light"
        tone[hill & ((mid[:, 1] < 0.10 * high) | ((s["area"] > 0.12) & end))] = rock + "_dark"  # (the cut ends too)
        tone[roots] = "cliff_root"
        s["paint"][:] = tone
    return faces


def _thin(s):
    """The roots on Gleba's cliffs: parts with little surface for their length."""
    out = np.zeros(len(s["part"]), dtype=bool)
    for p in range(int(s["part"].max()) + 1):
        on = s["part"] == p
        q = s["world"][on].reshape(-1, 3)
        out[on] = s["area"][on].sum() < 0.42 * np.linalg.norm(np.ptp(q, axis=0)) ** 2 * 0.5 and np.linalg.norm(np.ptp(q, axis=0)) > 0.35 and _slim(q)
    return out


def _slim(q):
    """Whether points lie along a line or a bent one: their middle one third is far narrower than they are long."""
    c = q - q.mean(axis=0)
    size = np.sqrt(np.maximum(np.linalg.eigvalsh(c.T @ c / len(c)), 0.0))
    return size[0] < 0.22 * size[2] and size[1] < 0.55 * size[2]


def rock_of(name):
    for planet, rock in (("fulgora", "cliff_stone_red"), ("gleba", "cliff_stone_marsh"), ("vulcanus", "cliff_stone_ash")):
        if planet in name:
            return rock
    return "cliff_stone_tan"


def _write(path, name):
    source = os.path.join(pack.PLACEHOLDERS_DIR, name + ".glb")
    n = sum(cozy_repaint.triangles_of(source))
    rock = rock_of(name)
    return cozy_repaint.repaint(source, path, Roles(rock, trim=rock, dark=rock, metal=rock, warm=rock, small=rock), lambda part: rock, budget=int(n * 1.25), width=0.045, faces=_colours(rock), one=NAMES.get(rock + ("-old" if name.endswith("-old") else "")))


def models():
    """{model name: a function that writes it to a path and returns its triangles}"""
    names = (f[:-4] for f in sorted(os.listdir(pack.PLACEHOLDERS_DIR)) if f.startswith("cliff-") and f.endswith(".glb"))
    return {name: lambda path, name=name: _write(path, name) for name in names}
