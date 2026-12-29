#!/usr/bin/env python3
"""Locals of a shader function that have the name of one of the shader's uniforms.

Godot's shader compiler writes the uniform for every variable of that name in the whole shader, a local one too: only a
function's parameters are left alone (servers/rendering/shader_compiler.cpp, NODE_TYPE_VARIABLE, 4.8). With the uniform
declared first Godot refuses the local ("Redefinition"); with the function first, as in an include above the uniforms,
it says nothing: of another type the shader does not compile on the graphics card (an empty one ends Zenith), of the
same type the function silently reckons with the uniform. A run without a screen sees neither.

  python tools/shader_names.py [folder of shaders ...]    default client/shaders; exit 1 when there are any
"""
from __future__ import annotations

import pathlib
import re
import sys
from collections import namedtuple

ROOT = pathlib.Path(__file__).resolve().parent.parent
CLIENT = ROOT / "client"
TYPE = re.compile(r"(?:void|bool|int|uint|float|[biu]?vec[234]|mat[234]|[iu]?sampler\w+)$")
PRECISION = {"lowp", "mediump", "highp"}
TOKEN = re.compile(r"[A-Za-z_]\w*|\d[\w.]*|[^\s\w]")
Hidden = namedtuple("Hidden", "name type where function uniform_type uniform_where")


def bare(text: str) -> str:
    """Without comments, every line where it was. (Not the // of an include's "res://".)"""
    return re.sub(r'"[^"\n]*"|/\*.*?\*/|//[^\n]*', lambda m: m.group(0) if m.group(0)[0] == '"' else "\n" * m.group(0).count("\n"),
                  text, flags=re.S)


def tokens(path: pathlib.Path, seen: set[pathlib.Path] | None = None) -> list[tuple[str, str]]:
    """[(token, "file:line")] of a shader with its includes in place, each once."""
    seen = set() if seen is None else seen
    path = path.resolve()
    if path in seen:
        return []
    seen.add(path)
    out: list[tuple[str, str]] = []
    for number, line in enumerate(bare(path.read_text(encoding="utf-8")).split("\n"), 1):
        put = re.match(r'\s*#\s*include\s+"([^"]+)"', line)
        if put:
            to = put.group(1)
            out += tokens(CLIENT / to[6:] if to.startswith("res://") else path.parent / to, seen)
        elif not line.lstrip().startswith("#"):  # (every branch of an #ifdef counts)
            out += [(t, f"{path.name}:{number}") for t in TOKEN.findall(line)]
    return out


def _past(toks: list, i: int, ends: str) -> int:
    """The next of `ends` outside brackets, from i on."""
    depth = 0
    while i < len(toks):
        t = toks[i][0]
        if depth == 0 and t in ends:
            return i
        depth += t in "([{"
        depth -= t in ")]}"
        i += 1
    return i


def hidden(path: pathlib.Path) -> list[Hidden]:
    toks = tokens(path)
    uniforms: dict[str, tuple[str, str]] = {}
    structs: set[str] = set()
    local: list[tuple[str, str, str, str]] = []
    depth, function, params, before = 0, "", set(), ""

    def is_type(k: int) -> bool:
        return k < len(toks) and (TYPE.match(toks[k][0]) is not None or toks[k][0] in structs)

    def name_at(k: int) -> int:
        """Where the name stands after a type at k (past an array's size), -1 when none does."""
        k += 1
        if k < len(toks) and toks[k][0] == "[":
            k = _past(toks, k + 1, "]") + 1
        return k if k < len(toks) and re.match(r"[A-Za-z_]", toks[k][0]) else -1

    i = 0
    while i < len(toks):
        t = toks[i][0]
        if depth == 0:
            if t == "struct":
                structs.add(toks[i + 1][0])
                i = _past(toks, _past(toks, i, "{") + 1, "}")
            elif t == "uniform":
                k = i + 1
                while toks[k][0] in PRECISION:
                    k += 1
                n = name_at(k)
                if n >= 0:
                    uniforms[toks[n][0]] = (toks[k][0], toks[n][1])
                i = _past(toks, i, ";")
            elif is_type(i) and name_at(i) >= 0 and toks[name_at(i) + 1][0] == "(":
                n = name_at(i)
                end = _past(toks, n + 2, ")")
                function = toks[n][0]
                params = {toks[k - 1][0] for k in range(n + 3, end + 1) if toks[k][0] in ",)" and re.match(r"\w", toks[k - 1][0])}
                i = end
            elif t == "{":
                depth = 1
        elif t == "{":
            depth += 1
        elif t == "}":
            depth -= 1
        elif is_type(i) and before in ("{", "}", ";", "(", ")", "const", "else", ":", *PRECISION) and name_at(i) >= 0:
            kind, n = t, name_at(i)
            while True:
                if toks[n][0] not in params:
                    local.append((toks[n][0], kind, toks[n][1], function))
                i = _past(toks, n + 1, ",;:)")
                if toks[i][0] != ",":
                    break
                n = i + 1
        before = toks[i][0] if i < len(toks) else ""
        i += 1
    return [Hidden(n, k, w, f, *uniforms[n]) for n, k, w, f in local if n in uniforms]


def main(folders: list[str]) -> int:
    found: dict[Hidden, list[str]] = {}
    shaders = [p for f in (folders or [str(CLIENT / "shaders")]) for p in sorted(pathlib.Path(f).rglob("*.gdshader"))]
    for p in shaders:
        for h in hidden(p):
            found.setdefault(h, []).append(p.name)
    for h, where in found.items():
        print(f"FAIL {h.where} {h.function}(): the local {h.type} {h.name} is compiled as the uniform {h.uniform_type} {h.name} "
              f"({h.uniform_where}) in {', '.join(where)}")
    print(f"{len(shaders)} shaders, {len(found)} locals with a uniform's name")
    return 1 if found or not shaders else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
