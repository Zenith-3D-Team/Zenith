#!/usr/bin/env python3
"""Nothing the client draws lit is forgotten by the lamps, and what the lamps' shader gives is each thing's day.

    python tools/test_lamp_light.py [--table]

Under Factorio's lamp circles (client/scripts/world/lamp_lights.gd) the lamps' real lights stay at a quarter and every shader
takes the light from their map itself. A shader or material without that line is nearly black beside bright ground, so:

1. every lit spatial shader calls the lamps' light (lamp_light.gdshaderinc), or stands in NO_LAMPS with its reason;
2. it does so after the last word on ALBEDO and METALLIC (in the open or through a function that is given them to change),
   or a lamp would light a colour the surface doesn't have;
3. one that can be metal calls it with its metal (LAMP_DAY_EMISSION, lamp_day_surface);
4. no script makes a lit StandardMaterial3D for the world (plain_lit.gd is there for that), but those in PLAIN with their reason;
5. the sums themselves, read from lamp_light.gdshaderinc and worked out here, bring paint and metal, tops and sides alike to
   their day under a lamp and never far over it. --table prints them.
"""
from __future__ import annotations

import math
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
CLIENT = ROOT / "client"
SHADERS = CLIENT / "shaders"
CALLS = r"\b(?:lamp_light_emission|lamp_day_emission|lamp_day_surface)\s*\(|\bLAMP_DAY_EMISSION\b"
WITH_METAL = r"\blamp_day_surface\s*\(|\bLAMP_DAY_EMISSION\b"

# Lit shaders without lamps' light, and why that is right.
NO_LAMPS = {
    "item_shadow.gdshader": "drawn into the shadow map only",
}
# Shaders that can be metal and call the lamps' light without it, and why.
NO_METAL = {
    "terrain.gdshader": "metal only as a platform's floor in space, where there is no night",
    "terrain_shore.gdshader": "as terrain.gdshader",
    "terrain_old.gdshader": "as terrain.gdshader",
}
# Scripts that make a lit StandardMaterial3D, how many, and why it never stands under a lamp of the world.
PLAIN = {
    "scripts/world/cliff_wall.gd": (1, "only handed to model_library.gd, which makes it factorio_material"),
    "scripts/world/inserter_arms.gd": (1, "pieces for previews and blueprints, drawn in the ghosts' shader"),
    "scripts/world/item_models.gd": (1, "the Model packs preview and the menu"),
    "scripts/world/model_library.gd": (3, "warm_up(): handed to _factorio, which makes them factorio_material"),
    "scripts/world/passing_asteroids.gd": (1, "in space"),
    "scripts/world/sprite_standins.gd": (1, "item_card(): the Model packs preview"),
}

failures: list[str] = []
passes = 0


def check(ok: bool, what: str) -> None:
    global passes
    if ok:
        passes += 1
    else:
        failures.append(what)
        print("FAIL:", what)


def bare(text: str) -> str:
    """Without comments; a path in quotes ("res://...") is no comment."""
    return re.sub(r'"[^"\n]*"|//[^\n]*|/\*.*?\*/', lambda m: m[0] if m[0][0] == '"' else " ", text, flags=re.S)


def whole(path: pathlib.Path, seen: set[str] | None = None) -> str:
    """A shader with its includes in place, each once."""
    seen = set() if seen is None else seen

    def put(m: re.Match) -> str:
        if m[1] in seen:
            return ""
        seen.add(m[1])
        return whole(SHADERS / m[1], seen)
    return re.sub(r'#include\s+"res://shaders/([^"]+)"', put, bare(path.read_text(encoding="utf-8")))


def body(text: str, name: str) -> str:
    """The inside of the last function of that name."""
    found = list(re.finditer(r"\b%s\s*\([^)]*\)\s*\{" % name, text))
    if not found:
        return ""
    at = found[-1].end()
    depth, i = 1, at
    while depth and i < len(text):
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
    return text[at:i - 1]


def changers(text: str) -> dict[str, list[int]]:
    """The functions that change what they are given: name -> the places of their inout and out arguments."""
    out: dict[str, list[int]] = {}
    for m in re.finditer(r"\b\w+\s+(\w+)\s*\(([^()]*)\)\s*\{", text):
        places = [i for i, a in enumerate(m[2].split(",")) if re.match(r"\s*(?:inout|out)\b", a)]
        if places:
            out[m[1]] = places
    return out


def arguments(text: str, at: int) -> list[str]:
    """What stands between the bracket at `at` and its other half, comma by comma."""
    out, depth, start = [], 0, at + 1
    for i in range(at, len(text)):
        c = text[i]
        depth += {"(": 1, "[": 1, ")": -1, "]": -1}.get(c, 0)
        if depth == 0 or (c == "," and depth == 1):
            out.append(text[start:i].strip())
            start = i + 1
            if depth == 0:
                break
    return out


def through_functions(draw: str, functions: dict[str, list[int]]) -> list[tuple[int, str]]:
    """Where in fragment() a function is given ALBEDO or METALLIC to change: [place, "function(ALBEDO)"]."""
    found = []
    for m in re.finditer(r"\b(\w+)\s*\(", draw):
        given = arguments(draw, m.end() - 1) if m[1] in functions else []
        found += [(m.start(), f"{m[1]}({given[i]})") for i in functions.get(m[1], []) if i < len(given)
                  and re.match(r"(?:ALBEDO|METALLIC)\b", given[i])]
    return found


def lit(text: str) -> bool:
    return bool(re.search(r"shader_type\s+spatial", text)) and not re.search(r"render_mode[^;]*\bunshaded\b", text)


def shaders() -> None:
    known = set()
    for path in sorted(SHADERS.glob("*.gdshader")):
        text = whole(path)
        if not lit(text):
            continue
        known.add(path.name)
        draw = body(text, "fragment")
        calls = list(re.finditer(CALLS, draw))
        if path.name in NO_LAMPS:
            check(not calls, f"{path.name} has the lamps' light by now: take it off NO_LAMPS")
            continue
        check(bool(calls), f"{path.name} is lit and never asks for the lamps' light: end its fragment() with EMISSION += LAMP_DAY_EMISSION;")
        if not calls:
            continue
        after = draw[calls[-1].end():]
        # (Making sure a number is one, and fading the horizon out with its light, change no colour.)
        late = [m[0].strip() for m in re.finditer(r"\b(?:ALBEDO|METALLIC)\s*[*+\-]?=[^=][^;]*;", after)
                if not re.search(r"f3d_finite|\(1\.0 - fade\)|METALLIC\s*=\s*(?:metal|0\.0)\s*;", m[0])]
        late += [what for at, what in through_functions(draw, changers(text)) if at > calls[-1].end()]
        if path.name in NO_METAL:
            late = [v for v in late if not v.startswith("METALLIC")]
        check(not late, f"{path.name} changes its colour after the lamps' light: {late[:2]}")
        metal = [m[1].strip() for m in re.finditer(r"\bMETALLIC\s*=\s*([^;]+);", draw)]
        if any(v not in ("0.0", "0") for v in metal) and path.name not in NO_METAL:
            check(bool(re.search(WITH_METAL, draw)), f"{path.name} can be metal and the lamps' light doesn't know: {metal[:2]}")
    for name in (*NO_LAMPS, *NO_METAL):
        check(name in known, f"{name} is no lit shader any more: take it off the list")


def the_finder() -> None:
    """The search itself, on a shader made up for it."""
    text = "void rain(float w, inout vec3 colour, out float r) { colour *= w; }\nvoid fragment() { EMISSION = lamp_light_emission(ALBEDO, a, b, c); rain(min(w, 1.0), ALBEDO, ROUGHNESS); }"
    got = through_functions(body(text, "fragment"), changers(text))
    check(changers(text) == {"rain": [1, 2]} and [w for _, w in got] == ["rain(ALBEDO)"], f"a change through a function is found: {got}")


def scripts() -> None:
    counted: dict[str, int] = {}
    for path in sorted((CLIENT / "scripts").rglob("*.gd")):
        text = path.read_text(encoding="utf-8")
        name = path.relative_to(CLIENT).as_posix()
        for m in re.finditer(r"(\w+)(?:\s*:\s*\w+)?\s*:?=\s*[^\n]*\b(?:StandardMaterial3D|ORMMaterial3D)\.new\(\)", text):
            nearby = text[m.end():m.end() + 900].split("\nfunc ")[0].split("\nstatic func ")[0]
            if not re.search(r"\b%s\.shading_mode\s*=\s*BaseMaterial3D\.SHADING_MODE_UNSHADED" % re.escape(m[1]), nearby):
                counted[name] = counted.get(name, 0) + 1
        for m in re.finditer(r'"""\s*shader_type\s+spatial;.*?"""', text, re.S):
            if lit(m[0]) and not re.search(r"ambient_light_disabled, specular_disabled", m[0]):
                check(False, f"{name}: a lit shader in the script's text, without the lamps' light")
    for name, n in counted.items():
        check(n <= PLAIN.get(name, (0, ""))[0], f"{name} makes {n} lit StandardMaterial3D, {PLAIN.get(name, (0, ''))[0]} known: "
              "dark under lamps, use scripts/world/plain_lit.gd")
    for name in PLAIN:
        check(name in counted, f"{name} makes none any more: take it off PLAIN")


# --- the sums, from the shader's own text ---------------------------------------------------------------------------------------

class V:
    """A vec2 to vec4 as far as lamp_light.gdshaderinc needs one."""
    def __init__(self, *v):
        self.v = [float(x) for x in v]

    def __getattr__(self, name):
        if name.startswith("__") or any(c not in "xyzwrgba" for c in name):
            raise AttributeError(name)
        got = [self.v["xyzw".index(c) if c in "xyzw" else "rgba".index(c)] for c in name]
        return got[0] if len(got) == 1 else V(*got)

    def _with(self, o, f):
        return V(*(f(a, b) for a, b in zip(self.v, o.v if isinstance(o, V) else [o] * len(self.v))))

    def __add__(self, o): return self._with(o, lambda a, b: a + b)
    def __sub__(self, o): return self._with(o, lambda a, b: a - b)
    def __mul__(self, o): return self._with(o, lambda a, b: a * b)
    def __truediv__(self, o): return self._with(o, lambda a, b: a / b)
    def __rsub__(self, o): return self._with(o, lambda a, b: b - a)
    def __rtruediv__(self, o): return self._with(o, lambda a, b: b / a)
    __radd__, __rmul__ = __add__, __mul__


def each(f):
    def go(*a):
        n = next((len(x.v) for x in a if isinstance(x, V)), 0)
        return V(*(f(*(x.v[i] if isinstance(x, V) else x for x in a)) for i in range(n))) if n else f(*a)
    return go


def vec(n):
    def make(*a):
        flat = [c for x in a for c in (x.v if isinstance(x, V) else [x])]
        return V(*(flat * n if len(flat) == 1 else flat))
    return make


def smooth(a, b, x):
    t = min(max((x - a) / (b - a), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)


def dot(a, b): return sum(x * y for x, y in zip(a.v, b.v))


BUILTINS = {
    "vec2": vec(2), "vec3": vec(3), "vec4": vec(4), "dot": dot, "normalize": lambda a: a * (1.0 / math.sqrt(dot(a, a))),
    "min": each(min), "max": each(max), "pow": each(lambda a, b: a ** b), "mix": each(lambda a, b, t: a + (b - a) * t),
    "clamp": each(lambda x, a, b: min(max(x, a), b)), "smoothstep": each(smooth), "exp2": each(lambda a: 2.0 ** a),
}


def python_of(text: str, name: str) -> str:
    """One of the include's functions as Python: declarations, assignments, ifs and returns are all it may use."""
    m = re.search(r"\w+ %s\(([^)]*)\) \{\n(.*?)\n\}" % name, text, re.S)
    if m is None:
        raise ValueError(f"lamp_light.gdshaderinc has no {name}()")
    args = ", ".join(a.split()[-1] for a in m[1].split(","))
    code = re.sub(r"\n\t+(?=[+*]|\s*\+)", " ", m[2])  # a sum going on in the next line
    out = [f"def {name}({args}):"]
    for line in code.split("\n"):
        indent = len(line) - len(line.lstrip("\t"))
        s = line.strip()
        if s in ("", "}"):
            continue
        s = re.sub(r"^if \((.*)\) \{$", r"if \1:", s).rstrip(";")
        s = re.sub(r"^(?:float|vec[234]) (\w+ =)", r"\1", s).replace("||", "or").replace("&&", "and")
        out.append("    " * indent + s)
    return "\n".join(out)


# Noon in the Factorio look (looks.gd FACTORIO on sky.gd's Nauvis): plain_noon(), the sun held at 42 degrees, the fill light, the
# highlights' strength, LIGHT_ENV_GROUND's brightness. planet_light_test.gd checks that the client's own come to the same.
SUN, SKY, FILL, SUN_SHINE, FILL_SHINE, GROUND = 1.496, 0.249, 0.35, 0.5, 0.25, 0.2314
PITCH, YAW, FILL_PITCH, FILL_YAW = 42.0, -112.0, 35.0, 20.0
LEFT = 0.065  # of it at Nauvis' midnight, as brightness
REAL, REAL_HIGH, REAL_RANGE, REAL_DECAY = 0.9 * 0.25, 0.9, 18.0, 0.42  # a lamp's real light (lamp_lights.gd)


def towards(pitch: float, yaw: float) -> V:
    p, y = math.radians(pitch), math.radians(yaw)
    return V(math.cos(p) * math.sin(y), math.sin(p), math.cos(p) * math.cos(y))


def scene(text: str) -> dict:
    full = SUN * math.sin(math.radians(PITCH)) + SKY
    side = (SUN * math.cos(math.radians(PITCH)) / math.pi + SKY + FILL * math.cos(math.radians(FILL_PITCH)) * math.cos(math.radians(FILL_YAW))) / full
    top = 1.0 + FILL * math.sin(math.radians(FILL_PITCH)) / full
    world = dict(BUILTINS)
    world.update(f3d_lamp_day=V(LEFT, LEFT, LEFT, full), f3d_lamp_tint=V(1, 1, 1, 1), f3d_lamp_shape=V(side, top, SKY, GROUND * full),
                 f3d_lamp_sun=V(*towards(PITCH, YAW).v, SUN), f3d_lamp_fill=V(*towards(FILL_PITCH, FILL_YAW).v, FILL),
                 f3d_lamp_shine=V(SUN_SHINE, FILL_SHINE, 0, 0), share=0.0, FULL=full)
    world["lamp_circles"] = lambda xz: V(0, 0, 0, world["share"])  # one white lamp
    for name in ("lamp_ground_light", "lamp_day_emission", "lamp_highlight", "lamp_day_surface"):
        exec(python_of(text, name), world)
    return world


def circle(tiles: float) -> float:
    """light-medium.png's strength (lamp_lights.gd light_picture()'s formula) for the small lamp's light."""
    at = tiles / 16.8
    return 0.9 * math.exp(-4.83 * at ** 3.24) if at < 1.0 else 0.0


def sums(table: bool) -> None:
    text = bare((SHADERS / "lamp_light.gdshaderinc").read_text(encoding="utf-8"))
    try:
        w = scene(text)
    except (ValueError, SyntaxError) as e:
        check(False, f"lamp_light.gdshaderinc can't be worked out here any more: {e}")
        return
    eye = towards(48.0, 0.0)  # Factorio's view
    grey = V(0.4, 0.4, 0.4)
    full = w["FULL"]
    things = {
        "ground": (None, 0.0, 0.9, 0.0), "belt top": (V(0, 1, 0), 0.0, 0.7, 0.25), "machine top": (V(0, 1, 0), 0.0, 0.7, 1.0),
        "side, south": (V(0, 0, 1), 0.0, 0.7, 0.6), "gear (metal 0.9)": (V(0, 1, 0), 0.9, 0.6, 0.3), "drill (metal 0.5)": (V(0, 1, 0), 0.5, 0.6, 1.0),
        "pipe side (0.46)": (V(0, 0, 1), 0.46, 0.5, 0.4), "tyre tracks": (V(0, 1, 0), 0.0, 0.92, 0.02), "blood": (V(0, 1, 0), 0.0, 0.35, 0.02),
        "stump side": (V(0, 0, 1), 0.0, 0.95, 0.3), "wire (metal 0.3)": (V(0, 0.7071, 0.7071), 0.3, 0.55, 3.0),
    }
    if table:
        print("Share of each thing's own day on the screen, one white lamp at Nauvis' midnight (with the real light's quarter; the last: without the lamps' line)")
        print("%-20s" % "tiles" + "".join("%7d" % r for r in (0, 4, 6, 10, 16)) + "     without the line   noon's light")
    for name, (n, metal, rough, high) in things.items():
        # The day it has, by the shader's own sum with the light of a whole day.
        w["share"], day_left = 1.0, w["f3d_lamp_day"]
        w["f3d_lamp_day"] = V(0, 0, 0, full)
        noon = full * grey.r if n is None else w["lamp_day_surface"](grey, metal, rough, V(0, 0), n, eye).r
        w["f3d_lamp_day"] = day_left
        row, bareness = [], []
        for r in (0.0, 4.0, 6.0, 10.0, 16.0):
            w["share"] = circle(r)
            xz = V(0, 0)
            got = grey.r * w["lamp_ground_light"](xz).r if n is None else w["lamp_day_surface"](grey, metal, rough, xz, n, eye).r
            real = 0.0
            if n is not None:
                to = V(0.0, REAL_HIGH - high, r)  # the lamp to its south
                d = max(math.sqrt(dot(to, to)), 0.3)
                real = grey.r * (1.0 - metal) * REAL * max(dot(n, to) / d, 0.0) * max(1.0 - (d / REAL_RANGE) ** 4, 0.0) ** 2 * d ** -REAL_DECAY
            row.append(((LEFT * noon + got + real) / noon) ** (1 / 2.2))
            bareness.append(((LEFT * noon + real) / noon) ** (1 / 2.2))
        want = [LEFT ** (1 / 2.2) + (1 - LEFT ** (1 / 2.2)) * circle(r) for r in (0.0, 4.0, 6.0, 10.0, 16.0)]
        if table:
            print("%-20s" % name + "".join("%6.0f%%" % (100 * v) for v in row) + "     " + " ".join("%.0f%%" % (100 * v) for v in bareness)
                  + "%10.2f" % (noon / grey.r))
        for r, v, day in zip((0, 4, 6, 10, 16), row, want):
            check(-0.03 < v - day < 0.13, f"{name}, {r} tiles from a lamp: {v:.2f} of its day, the ground {day:.2f}")
    # Where no lamp reaches (all day, too) the ground's sum is left at once: it ran for every pixel of the world.
    pow_was, powers = w["pow"], []
    w["share"], w["pow"] = 0.0, lambda x, y: (powers.append(1), pow_was(x, y))[1]
    dark = w["lamp_ground_light"](V(0, 0))
    w["pow"] = pow_was
    check(dark.v == [0.0, 0.0, 0.0] and not powers, f"no lamp reaching: {dark.v} and {len(powers)} powers worked out")
    # Metal by day is far below paint: a lamp must not make it paint.
    w["share"] = 1.0
    paint, steel = (w["lamp_day_surface"](grey, m, 0.6, V(0, 0), V(0, 1, 0), eye).r for m in (0.0, 0.9))
    check(steel < 0.75 * paint, f"metal under a lamp is lit as paint is ({steel:.3f} of {paint:.3f})")
    # The mean the cards take stands for the real sides and tops.
    mean = w["lamp_day_emission"](grey, V(0, 0), 1.0).r
    check(abs(mean / w["lamp_day_surface"](grey, 0.0, 0.6, V(0, 0), V(0, 1, 0), eye).r - 1.0) < 0.1, "a card's top is as bright as a true one")


def splat() -> None:
    """A lamp's circle in the map: Godot adds colour times alpha to the colour and alpha times alpha to the alpha."""
    text = bare((SHADERS / "lamp_ground_splat.gdshader").read_text(encoding="utf-8"))
    white = re.search(r"COLOR = vec4\(0\.0, 0\.0, 0\.0, sqrt\((.+?)\)\);", text)
    other = re.search(r"COLOR = vec4\((.+?) \* ([\d.]+), 1\.0 / ([\d.]+)\);", text)
    check("blend_add" in text and white is not None and "splat_data.a" in white[1] and "here" in white[1], "a white lamp's share goes into the alpha")
    check(other is not None and "splat_data.rgb" in other[1] and other[2] == other[3] and float(other[2]) >= 64.0,
          "a coloured lamp's goes into the colour, and nearly nothing into the alpha")


def main() -> int:
    the_finder()
    shaders()
    scripts()
    sums("--table" in sys.argv)
    splat()
    print(f"test_lamp_light: {passes} passed, {len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
