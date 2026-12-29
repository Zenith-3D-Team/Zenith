#!/usr/bin/env python3
"""Tiles of the ground join without a line, without a window.

    python tools/test_ground_seams.py

Every tile shows a slot of a sheet with 64 texels a tile (terrain_common.gdshaderinc). Close up the graphics card blends
neighbouring texels, so a tile's last texel must blend into the next tile's first: the slots lie side by side and
Factorio's variants of a ground share their border. Held half a texel inside its slot (as it was), the picture jumped at
every tile's edge, a grid of thin lines. And a ray of the ground's depth that leaves its block of tiles must read on at the
opposite edge, not stand still. Headless Godot compiles no shader, so this works out the shader's own expressions.
"""
from __future__ import annotations

import pathlib
import re
import sys

import numpy as np

SHADER = pathlib.Path(__file__).resolve().parents[1] / "client/shaders/terrain_common.gdshaderinc"
TEXEL = 1.0 / 64.0
fails = 0


def check(ok: bool, what: str) -> None:
    global fails
    fails += not ok
    print(("PASS " if ok else "FAIL ") + what)


def vec2(x, y=None):
    return np.array([x, x if y is None else y], float)


GLSL = {"vec2": vec2, "floor": np.floor, "clamp": np.clip, "min": np.minimum, "max": np.maximum, "fract": lambda x: x - np.floor(x),
        "mod": lambda a, b: a - b * np.floor(a / b)}


def bare(text: str) -> str:
    return re.sub(r"//[^\n]*", "", text)


def inside(text: str, start: int) -> str:
    """From an opening bracket's place to its closing one."""
    depth = 0
    for i in range(start, len(text)):
        depth += {"(": 1, "{": 1, ")": -1, "}": -1}.get(text[i], 0)
        if depth == 0:
            return text[start + 1:i]
    raise ValueError("no closing bracket")


def places(branch: str) -> dict[str, str]:
    """What the depth's branch reads at: the ray (pb), the slope's taps, the sun's (ps)."""
    out = {}
    for m in re.finditer(r"\b(?:pb|ps) = ([^;]+);", branch):
        if m[1] != "fb":
            out[m[1]] = m[1]
    for m in re.finditer(r"\(bo \+", branch):
        at = inside(branch, m.start())[len("bo +"):].strip()
        if at not in ("pb", "ps"):
            out[at] = at
    return out


def main() -> int:
    text = bare(SHADER.read_text(encoding="utf-8"))
    names, straight = dict(GLSL), dict(GLSL, clamp=lambda at, *_: at, block_wrap=lambda at, n: at)
    wrap = re.search(r"vec2 block_wrap\(vec2 at, float n\) \{\s*return ([^;]+);\s*\}", text)
    if wrap:
        names["block_wrap"] = lambda at, n: eval(wrap[1], dict(GLSL), {"at": at, "n": n})
    check(wrap is not None, "block_wrap found")
    branch = inside(text, text.index("{", text.index("if (brick) {")))
    held = re.search(r"vec2 lo_b = ([^;]+?), hi_b = ([^;]+);", branch)  # (the code before block_wrap)
    reads = places(branch)
    check(len(reads) >= 7, "the ray, its hit, the slope's four taps and the sun's ray found: %d places" % len(reads))

    rng = np.random.default_rng(5)
    # A strip of tiles seen close up: slots of variants with a shared border, a pixel every 1/16 texel over the joins.
    sheet = rng.random(32 * 64)
    for slot in range(32):
        sheet[slot * 64:slot * 64 + 8], sheet[slot * 64 + 56:slot * 64 + 64] = sheet[:8], sheet[56:64]
    repeats = re.search(r"uniform sampler2DArray tiles : [^;]*repeat_enable", text) is not None
    colour = [m[1] for m in re.finditer(r"\buv = ([^;]+);", text[text.index("else if (textured && own >= 0)"):text.index("if (continuous) {")])]
    check(len(colour) >= 1, "where a tile reads its own picture found")
    for expr in colour:
        expr = re.sub(r"^top > 0\.5 \? (.*) : UV$", r"\1", expr)
        worst = 0.0
        for left, right in ((3, 11), (31, 0), (7, 31)):
            seen = []
            for x in np.arange(-2.0, 2.0, 1 / 16) + 1 / 32:
                slot, f = (left, 1.0 + x * TEXEL) if x < 0 else (right, x * TEXEL)
                uv = eval(expr, dict(GLSL), {"UV": np.array([slot + f, f]) / 32, "f": np.array([f, f]), "SLOT": 1 / 32})
                at = uv[0] * 32 * 64 - 0.5
                i, part = int(np.floor(at)), at - np.floor(at)
                a, b = ((i % 2048, (i + 1) % 2048) if repeats else (max(i, 0), min(i + 1, 2047)))
                seen.append(sheet[a] * (1 - part) + sheet[b] * part)
            worst = max(worst, float(np.abs(np.diff(seen)).max()))
        check(worst <= 1.01 / 16, "`%s` joins tiles without a step (%.2f, a texel's blend gives at most 0.06)" % (expr, worst))
    for n in (1, 2, 4, 8):
        # Two of a ground's variants: their outer 8 texels the same, as Factorio's are.
        size, rim = n * 64, 8
        here, beside = rng.random((size, size)), rng.random((size, size))
        for edge in (np.s_[:rim], np.s_[-rim:], np.s_[:, :rim], np.s_[:, -rim:]):
            beside[edge] = here[edge]
        mid = (size // 2 + 0.5) * TEXEL
        for what, expr in reads.items():
            worst = 0.0
            for reach in (0.6, 1.6, 3.6, 5.6):
                for x, z, dx, dz in ((n - TEXEL, mid, 1, 0), (TEXEL, mid, -1, 0), (mid, n - TEXEL, 0, 1), (mid, TEXEL, 0, -1)):
                    values = dict(n=float(n), fb=vec2(x, z), pb=vec2(x, z), per=vec2(dx, dz) * reach * TEXEL, depth=1.0, hit=1.0, up=1.0,
                                  sper=vec2(dx, dz) * reach * TEXEL, e=reach * TEXEL)
                    if held:
                        values["lo_b"], values["hi_b"] = (eval(held[k], dict(GLSL), values) for k in (1, 2))
                    really = np.floor(eval(expr, dict(straight), values) / TEXEL).astype(int)
                    read = np.floor(eval(expr, dict(names), values) / TEXEL).astype(int)
                    block = here if (really >= 0).all() and (really < size).all() else beside
                    worst = max(worst, abs(here[read[1], read[0]] - block[really[1] % size, really[0] % size]))
            check(worst < 1e-9, "%d-tile block: `%s` reads what lies there, also past the edge (off by %.2f)" % (n, what, worst))
    print("test_ground_seams: " + ("%d FAILED" % fails if fails else "PASS"))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
