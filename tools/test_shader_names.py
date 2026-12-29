#!/usr/bin/env python3
"""No local of a shader has the name of one of its uniforms (shader_names.py), and the search finds those there are."""
from __future__ import annotations

import pathlib
import sys
import tempfile

import shader_names

fails = 0


def check(ok: bool, what: str) -> None:
    global fails
    fails += not ok
    print(("ok    " if ok else "FAIL  ") + what)


INCLUDE = """
struct Lamp { vec3 colour; float far; };
// vec3 said_only;
vec3 ground(vec2 xz, float free) {
\tvec3 tint = vec3(xz, 1.0);  /* vec4 tint */
\tfloat one = 1.0, two = max(one, 2.0), rim = 3.0;
\tfloat parts[3];
\tfor (int step = 0; step < 3; step++) { parts[step] = float(step); }
\tLamp lamp;
\tif (free > 0.5)
\t\tconst float shut = 2.0;
\treturn tint * two + vec3(rim);
}
"""
SHADER = """shader_type spatial;
#include "res://shaders/part.gdshaderinc"
global uniform vec3 f3d_all;
uniform vec4 tint : source_color = vec4(1.0);
uniform float rim = 0.14; uniform highp float parts[4];
instance uniform int step;
uniform float free = 0.0, said_only;
uniform float lamp; uniform float shut; uniform float fine; uniform float vec_of;
void fragment() {
\tfloat fine_too = vec3(fine).x + dot(vec3(vec_of), vec3(1.0));
\tALBEDO = ground(UV, fine_too);
}
"""


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="zenith-shader-names-") as t:
        folder = pathlib.Path(t) / "shaders"
        folder.mkdir()
        client, shader_names.CLIENT = shader_names.CLIENT, pathlib.Path(t)
        (folder / "part.gdshaderinc").write_text(INCLUDE, encoding="utf-8", newline="\n")
        (folder / "all.gdshader").write_text(SHADER, encoding="utf-8", newline="\n")
        got = shader_names.hidden(folder / "all.gdshader")
        names = sorted(h.name for h in got)
        check(names == ["lamp", "parts", "rim", "shut", "step", "tint"],
              f"another type, a third name of a line, an array, a loop's, a struct's and a const one, no parameter, comment or call: {names}")
        tint = [h for h in got if h.name == "tint"]
        check(len(tint) == 1 and tint[0].where == "part.gdshaderinc:5" and tint[0].uniform_where == "all.gdshader:4"
              and tint[0].function == "ground" and (tint[0].type, tint[0].uniform_type) == ("vec3", "vec4"), f"with both places: {tint}")
        shader_names.CLIENT = client
    # Every include is read: the terrain's holds most of it.
    of = {where.split(":")[0] for _t, where in shader_names.tokens(client / "shaders/terrain.gdshader")}
    check({"terrain.gdshader", "terrain_common.gdshaderinc", "lamp_light.gdshaderinc", "ground_height.gdshaderinc"} <= of, f"includes are read: {len(of)} files")
    check(shader_names.main([]) == 0, "client/shaders has none")
    print(f"test_shader_names: {fails} failed")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
