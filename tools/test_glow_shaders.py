#!/usr/bin/env python3
"""The geometry of the glow shaders (client/shaders/glow_layer.gdshader, glow_ore.gdshader), without a window.

Both find the point of the scene a pixel shows from the depth buffer. This runs the shader's own text up to where it
reads its picture (put into Python line by line, every number 32 bit as on the graphics card) for made-up cameras
looking at a surface whose place and direction are known, and compares. Headless Godot compiles no shader, so nothing
else in the suites would notice a wrong sign, a camera kind forgotten or too few digits far from the map's middle.

  python tools/test_glow_shaders.py
"""
from __future__ import annotations

import pathlib
import re
import sys

import numpy as np

REPO = pathlib.Path(__file__).resolve().parent.parent
LAYER = (REPO / "client/shaders/glow_layer.gdshader").read_text(encoding="utf-8")
ORE = (REPO / "client/shaders/glow_ore.gdshader").read_text(encoding="utf-8")
LAYERS_GD = (REPO / "client/scripts/world/glow_layers.gd").read_text(encoding="utf-8")
NATIVE = (REPO / "client/native/belt_sim/src/anim_native.cpp").read_text(encoding="utf-8")
F = np.float32
SIZE = (1280, 720)
fails = 0


def check(ok: bool, what: str) -> None:
    global fails
    fails += not ok
    print(("PASS " if ok else "FAIL ") + what)


# --- a little GLSL -----------------------------------------------------------------------------------------------

class Vec(np.ndarray):
    """A GLSL vector: its parts by name."""

    def __getattr__(self, name: str):
        if name and len(name) <= 4 and all(c in "xyzw" for c in name):
            at = ["xyzw".index(c) for c in name]
            return F(self[at[0]]) if len(at) == 1 else vec(*[self[i] for i in at])
        raise AttributeError(name)


def vec(*parts) -> Vec:
    flat = np.concatenate([np.atleast_1d(np.asarray(p, F)) for p in parts])
    return flat.astype(F).view(Vec)


def sized(n: int):
    def make(*parts) -> Vec:
        v = vec(*parts)
        return v if len(v) == n else vec(*([v[0]] * n)) if len(v) == 1 else v[:n]
    return make


class Mat(np.ndarray):
    """A GLSL matrix, kept by rows; m[c][r] is the shader's (columns first)."""

    def __mul__(self, v):
        return vec(np.asarray(self, F) @ np.asarray(v, F))

    def __getitem__(self, i):
        return np.asarray(self)[:, i] if isinstance(i, int) else np.ndarray.__getitem__(self, i)


def mat(rows) -> Mat:
    return np.asarray(rows, F).view(Mat)


def smoothstep(a, b, x):
    t = np.clip((F(x) - F(a)) / (F(b) - F(a)), F(0), F(1))
    return F(t * t * (F(3) - F(2) * t))


GLSL = {
    "vec2": sized(2), "vec3": sized(3), "vec4": sized(4), "mat3": lambda m: mat(np.asarray(m)[:3, :3]),
    "step": lambda a, x: F(1) if x >= a else F(0), "smoothstep": smoothstep, "abs": lambda x: np.abs(x),
    "max": lambda a, b: F(max(a, b)), "min": lambda a, b: F(min(a, b)), "length": lambda v: F(np.linalg.norm(v)),
    "normalize": lambda v: vec(v / np.linalg.norm(v)), "dot": lambda a, b: F(np.dot(np.asarray(a), np.asarray(b))),
    "cross": lambda a, b: vec(np.cross(np.asarray(a), np.asarray(b))), "ground_h": lambda xz: F(0),
}


def lines_of(shader: str, last: str) -> list[tuple[str, str]]:
    """fragment()'s statements up to the one that sets `last`, as [name, Python expression]."""
    body = re.sub(r"//[^\n]*", "", shader.split("void fragment() {", 1)[1])
    out = []
    for statement in body.split(";"):
        statement = " ".join(statement.split())
        m = re.fullmatch(r"(?:float|vec[234]) (\w+) = (.+)|(\w+) (\*?=) (.+)", statement)
        if m is None:
            raise SystemExit(f"FAIL a statement this test can't read: {statement!r}")
        name = m[1] or m[3]
        expr = m[2] or (m[5] if m[4] == "=" else f"{name} * ({m[5]})")
        pick = re.fullmatch(r"(.+?) \? (.+) : (.+)", expr)
        if pick:
            expr = f"({pick[2]}) if ({pick[1]}) else ({pick[3]})"
        out.append((name, re.sub(r"texture\(depth_texture, SCREEN_UV\)\.r", "DEPTH", expr)))
        if name == last:
            return out
    raise SystemExit(f"FAIL fragment() sets no {last}")


class Camera:
    """A camera at `eye` (kept relative to `middle`, the thing looked at) turned down by `pitch`, facing north."""

    def __init__(self, middle, back: float, pitch: float, ortho: float = 0.0, fov: float = 50.0):
        self.middle = np.array(middle, float)
        a = np.radians(pitch)
        ahead = np.array([0.0, -np.sin(a), -np.cos(a)])
        self.basis = np.stack([[1.0, 0.0, 0.0], np.cross([1.0, 0.0, 0.0], ahead), -ahead], 1)  # columns: right, up, back
        self.eye = -ahead * back  # from the middle, all digits
        self.ortho = ortho
        near, far, wide = 0.05, 4000.0, SIZE[0] / SIZE[1]
        if ortho:
            p = np.diag([2.0 / (ortho * wide), -2.0 / ortho, 1.0 / (far - near), 1.0])
            p[2, 3] = far / (far - near)
        else:
            t = np.tan(np.radians(fov) / 2.0)
            p = np.zeros((4, 4))
            p[0, 0], p[1, 1], p[2, 2], p[2, 3], p[3, 2] = 1.0 / (t * wide), -1.0 / t, near / (far - near), near * far / (far - near), -1.0
        self.p = p
        inv_view = np.eye(4)
        inv_view[:3, :3] = self.basis
        inv_view[:3, 3] = self.eye + self.middle  # rounded to 32 bit by mat(), as the engine hands it over
        self.uniforms = {"PROJECTION_MATRIX": mat(p), "INV_PROJECTION_MATRIX": mat(np.linalg.inv(p)), "INV_VIEW_MATRIX": mat(inv_view)}

    def pixel_of(self, point) -> np.ndarray:
        v = self.basis.T @ (np.asarray(point, float) - self.eye)
        clip = self.p @ np.append(v, 1.0)
        return np.floor((clip[:2] / clip[3] * 0.5 + 0.5) * SIZE) + 0.5

    def ray(self, pixel) -> tuple[np.ndarray, np.ndarray]:
        ndc = np.asarray(pixel) / SIZE * 2.0 - 1.0
        x, y = ndc[0] / self.p[0, 0], ndc[1] / self.p[1, 1]
        if self.ortho:
            return self.eye + self.basis @ [x, y, 0.0], self.basis @ [0.0, 0.0, -1.0]
        return self.eye, self.basis @ [x, y, -1.0]

    def depth(self, pixel, point, normal) -> tuple[float, np.ndarray]:
        """The depth buffer's value at a pixel that shows the plane through `point`, and the point it shows."""
        start, way = self.ray(pixel)
        hit = start + way * (np.dot(np.asarray(point) - start, normal) / np.dot(way, normal))
        clip = self.p @ np.append(self.basis.T @ (hit - self.eye), 1.0)
        return F(clip[2] / clip[3]), hit


def run(program: list[tuple[str, str]], cam: Camera, point, normal, values: dict) -> tuple[dict, np.ndarray]:
    """The statements at the pixel that shows `point` of a plane, its neighbours giving dFdx and dFdy."""
    pixel = cam.pixel_of(point)
    scopes = []
    hit = None
    for step in ((0, 0), (1, 0), (0, 1)):
        at = pixel + step
        d, shown = cam.depth(at, point, normal)
        hit = shown if step == (0, 0) else hit
        scopes.append({**GLSL, **cam.uniforms, **values, "DEPTH": d, "SCREEN_UV": vec(at / SIZE)})
    for name, expr in program:
        for scope in reversed(scopes):
            if "dFd" in expr:
                if scope is not scopes[0]:
                    continue
                scope["dFdx"] = lambda v, n=re.search(r"dFdx\((\w+)\)", expr): scopes[1][n[1]] - scopes[0][n[1]]
                scope["dFdy"] = lambda v, n=re.search(r"dFdy\((\w+)\)", expr): scopes[2][n[1]] - scopes[0][n[1]]
            elif scope is not scopes[0] and any("dFd" in e for _, e in program[:program.index((name, expr))]):
                continue  # (the neighbours are only needed for the differences)
            scope[name] = eval(expr, scope)  # noqa: S307 (this repository's own shader)
    return scopes[0], hit


# --- what the two shaders say of themselves ----------------------------------------------------------------------

for label, text in (("machines", LAYER), ("ore", ORE)):
    modes = re.search(r"render_mode ([^;]+);", text)[1]
    faint = float(re.search(r"const float FAINT = ([\d.]+);", text)[1])
    check("blend_add" in modes and re.search(r"ALPHA = FAINT;", text) is not None and re.search(r"ALBEDO = [^;]+ / FAINT;", text) is not None and 0.0 < faint <= 0.1,
          f"{label}: the alpha is next to nothing ({faint}) and the light made up for it, so FSR 2.2 goes on smoothing what is under the box")
    check("cull_front" in modes and "depth_test_disabled" in modes, f"{label}: the box is drawn by its far sides, also with the camera inside it")
priority = int(re.search(r"const PRIORITY := (-?\d+)", LAYERS_GD)[1])
check(-101 < priority < 0 and len(re.findall(r"render_priority = PRIORITY", LAYERS_GD)) == 2, f"both are drawn before smoke, plumes and sprites (0 and more): {priority}")

# --- machines ----------------------------------------------------------------------------------------------------

LAYER_LINES = lines_of(LAYER, "screen")
S45 = np.sqrt(0.5)
FACES = {"a roof": [0.0, 1.0, 0.0], "a south wall": [0.0, 0.0, 1.0], "a slope": [0.3, 0.6, np.sqrt(1 - 0.45)], "a north slope": [0.0, 0.6, -0.8]}
VIEWS = []
for far in (0.0, 5000.0, 100000.0):
    VIEWS += [(f"{back} tiles off, {pitch} degrees down, at x {far:.0f}", Camera((far + 0.5, 0.0, 0.5), back, pitch)) for back, pitch in ((2.5, 35.0), (20.0, 48.0), (30.0, 80.0))]
VIEWS += [(f"orthographic, {pitch} degrees down", Camera((0.5, 0.0, 0.5), 60.0, pitch, ortho=24.0)) for pitch in (48.0, 75.0, 85.0)]
for label, cam in VIEWS:
    worst_place = worst_seen = 0.0
    asked = 0
    digits = np.spacing(F(abs(cam.middle[0]) + 1.0))
    middles = [0.0] if not cam.ortho else [0.0, 11.0, -11.0]  # (a machine at the bottom and one at the top of the picture)
    for away in middles:
        # The middle of the machine, south of the camera's: worked out from the middle of the view for all digits.
        reach = {"middle": vec(cam.middle[0], 0.0, cam.middle[2] + away / np.sin(np.radians(80.0)) if away else cam.middle[2]),
                 "reach": vec(2.6, 4.0, 2.6), "fit_y": vec(0.0, 1.0)}
        shift = float(reach["middle"][2]) - cam.middle[2]
        for face, normal in FACES.items():
            normal = np.array(normal)
            for x, y, z in ((0.0, 1.5, 0.0), (0.7, 1.0, 0.6), (-0.8, 2.0, -0.4)):
                point = np.array([x, y, z + shift])
                start, way = cam.ray(cam.pixel_of(point))
                if np.dot(way, normal) > -0.05 * np.linalg.norm(way):
                    continue  # turned away from this camera
                got, hit = run(LAYER_LINES, cam, point, normal, reach)
                want = np.array([hit[0], hit[2] - shift - hit[1]])
                seen = float(smoothstep(0.02, 0.3, np.dot(normal, [0.0, S45, S45])))
                worst_place = max(worst_place, float(np.abs(np.asarray(got["screen"], float) - want).max()))
                worst_seen = max(worst_seen, abs(float(got["on"]) - seen))
                asked += 1
    check(asked >= 6 and worst_place < 0.01 + 3.0 * digits and worst_seen < 0.05,
          f"machines, {label}: the picture lies where Factorio's camera has it ({worst_place:.4f} tiles off at most) and only on what it sees ({worst_seen:.3f}), {asked} points")
got, _ = run(LAYER_LINES, VIEWS[1][1], np.array([0.0, 0.0, 0.0]), np.array([0.0, 1.0, 0.0]), {"middle": vec(0.5, 0, 0.5), "reach": vec(2.6, 4.0, 2.6), "fit_y": vec(0, 1)})
check(float(got["on"]) == 0.0, "machines: the bare ground takes none")
got, _ = run(LAYER_LINES, VIEWS[1][1], np.array([3.0, 1.0, 0.0]), np.array([0.0, 1.0, 0.0]), {"middle": vec(0.5, 0, 0.5), "reach": vec(2.6, 4.0, 2.6), "fit_y": vec(0, 1)})
check(float(got["on"]) == 0.0, "machines: what stands beside it takes none")

# --- ore ---------------------------------------------------------------------------------------------------------

ORE_LINES = lines_of(ORE, "on")
box = [float(v) for v in re.search(r"const ORE_BOX := Vector3\(([^)]+)\)", LAYERS_GD)[1].split(",")]
lie = float(re.search(r"constexpr float LIE = ([\d.]+)f;", NATIVE)[1])
rich = float(re.search(r"constexpr float ROCKS_RICH = ([\d.]+)f;", NATIVE)[1])
check(re.search(r"low\.size = ORE_BOX", LAYERS_GD) is not None, "ore: drawn as a box")
UP = np.array([0.0, 1.0, 0.0])
for label, cam in (("from a man's eyes", Camera((0.5, 0.0, 0.5), 14.0, 6.0)), ("2 degrees over the ground", Camera((0.5, 0.0, 0.5), 25.0, 2.0)),
                   ("as Factorio", Camera((0.5, 0.0, 0.5), 30.0, 48.0)), ("far from the middle", Camera((100000.5, 0.0, 0.5), 30.0, 48.0))):
    lit = cut = high = 0
    for x in np.linspace(-1.3, 1.3, 14):
        for z in np.linspace(-1.3, 1.3, 14):
            for h in (0.0, 0.1, 0.19, 0.25, 0.34):
                got, hit = run(ORE_LINES, cam, np.array([x, h, z]), UP, {"middle": vec(cam.middle[0], cam.middle[2]), "across": F(2.0), "rocks": F(rich), "BESIDE": F(re.search(r"const float BESIDE = ([\d.]+);", ORE)[1])})
                if float(got["on"]) <= 0.0:
                    continue
                lit += 1
                # A pixel is only worked out where the box covers it; a point inside the box always has it before or behind it.
                cut += abs(hit[0]) > box[0] / 2 + 0.01 or abs(hit[2]) > box[2] / 2 + 0.01 or not lie - box[1] / 2 <= hit[1] <= lie + box[1] / 2
                high += h >= 0.19 and max(abs(hit[0]), abs(hit[2])) > 0.52
    check(lit > 150 and cut == 0, f"ore, {label}: all the light falls inside the box it is drawn in ({lit} points, {cut} outside)")
    check(high == 0, f"ore, {label}: beside its own tile nothing as high as a belt takes any")

print(f"{fails} failure(s)")
sys.exit(1 if fails else 0)
