#!/usr/bin/env python3
"""docs/REPO-MAP.md names every script of the running parts: the mod's Lua files, the client's scripts, the native
library's sources and the live runs in tools/live. A new file is missing there until somebody writes its line.

    python tools/repo_map_check.py            names what is missing; exit 1 if anything is
    python tools/repo_map_check.py --draft    a line for each, made from the comment at the file's head, to read
                                              through and paste into the map's list of its folder

A script counts as named when its file name stands in the map (`rail_ends.gd`), a native source also by its name
without the ending (`rail_ends_native`, for the .cpp and the .h). Reads files only: no Godot, no Factorio.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")  # (a pipe on Windows takes the code page)

REPO = pathlib.Path(__file__).resolve().parents[1]
MAP = "docs/REPO-MAP.md"
NATIVE = "client/native/belt_sim/src/"
# Folder -> the endings of its scripts.
PLACES = {
    "mod/factorio-3d-bridge/": (".lua",),
    "client/scripts/": (".gd",),
    NATIVE: (".cpp", ".h"),
    "tools/live/": (".py",),
}
LOCAL_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]*")


def scripts(repo: pathlib.Path = REPO) -> list[str]:
    """The tracked scripts of PLACES, or without git (a source zip) those that lie there."""
    try:
        out = subprocess.run(["git", "-C", str(repo), "ls-files", "--", *PLACES], capture_output=True, text=True,
                             encoding="utf-8", check=True).stdout.splitlines()
    except (OSError, subprocess.CalledProcessError):
        out = []
    if not out:
        out = [p.relative_to(repo).as_posix() for place in PLACES for p in (repo / place).rglob("*") if p.is_file()]
    return sorted(f for f in out for place, ends in PLACES.items()
                  if f.startswith(place) and f.endswith(ends) and not f.endswith("/__init__.py"))


def missing(text: str, files: list[str]) -> list[str]:
    """The files the map's text doesn't name. A native .cpp and .h of one name count as one, listed once."""
    words = {w.rstrip(".") for w in LOCAL_NAME.findall(text)}
    out, listed = [], set()
    for f in files:
        name = f.rsplit("/", 1)[1]
        stem = name.rsplit(".", 1)[0]
        names = {name} if not f.startswith(NATIVE) else {stem, stem + ".cpp", stem + ".h"}
        if names & words or names & listed:
            continue
        listed |= names
        out.append(f)
    return out


def head(path: pathlib.Path) -> str:
    """The first sentence of the comment at a script's head, or ""."""
    text = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix == ".py":
        found = re.search(r'"""(.+?)(?:"""|\n\s*\n)', text, re.S)
        lines = found.group(1).splitlines() if found else []
    else:
        mark = {".lua": "--", ".gd": "#"}.get(path.suffix, "//")
        lines = []
        for line in text.splitlines()[:60]:
            line = line.strip()
            if line.startswith(mark):
                line = line.lstrip("-#/").strip()
                if not line and lines:
                    break
                if line and not line.startswith(("[[", "SPDX-")):
                    lines.append(line)
            elif lines:
                break
    whole = " ".join(line.strip() for line in lines)
    return re.split(r"(?<=[a-z0-9)`])\.\s+(?=[A-Z`(])", whole, maxsplit=1)[0].rstrip(".")


def draft(repo: pathlib.Path, files: list[str]) -> str:
    out = []
    for f in files:
        path = repo / f
        name = f.rsplit("/", 1)[1]
        says = head(path)
        if f.startswith(NATIVE):
            name = name.rsplit(".", 1)[0]
            says = (head(path.with_suffix(".h")) if path.with_suffix(".h").is_file() else "") or says
        out.append(f"{f.rsplit('/', 1)[0]}: {name}  {says}")
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--draft", action="store_true", help="a line for each missing script from its head comment")
    args = parser.parse_args(argv)
    files = scripts()
    lost = missing((REPO / MAP).read_text(encoding="utf-8"), files)
    if args.draft:
        print(draft(REPO, lost))
        return 0
    for f in lost:
        print(f"{MAP} doesn't name {f}: add it to the list of its folder (--draft suggests the line)")
    print(f"{'FAIL' if lost else 'OK'}: {len(files)} scripts, {len(lost)} not in the map")
    return 1 if lost else 0


if __name__ == "__main__":
    sys.exit(main())
