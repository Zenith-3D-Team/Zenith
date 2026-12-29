#!/usr/bin/env python3
"""tools/repo_map_check.py on made-up names, and docs/REPO-MAP.md against the repository's own scripts."""
from __future__ import annotations

import pathlib
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))

import repo_map_check as rm  # noqa: E402

FAILS: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        FAILS.append(msg)
        print(f"FAIL: {msg}")


def test_made_up() -> None:
    src = rm.NATIVE
    files = ["mod/factorio-3d-bridge/scripts/speakers.lua", "client/scripts/fx/screen_flash.gd",
             src + "far_shore.h", src + "joins_native.cpp", src + "joins_native.h", "tools/live/smoke_live.py"]
    whole = "scripts/speakers.lua x\n  screen_flash.gd (y),\n far_shore.h, joins_native.*\n live/smoke_live.py."
    check(rm.missing(whole, files) == [], f"everything named: {rm.missing(whole, files)}")
    check(rm.missing("", files) == [f for f in files if not f.endswith("joins_native.h")],
          f"nothing named: each once, a .cpp with its .h as one: {rm.missing('', files)}")
    # A word of the prose isn't the script of that name, and a longer name doesn't stand for a shorter one.
    check(rm.missing("speakers, my_speakers.lua, speakers.lua2", files[:1]) == files[:1], "only the file's own name counts")
    check(rm.missing("joins_native.h alone", files[3:5]) == [], "a native source by one name or either file")


def test_draft() -> None:
    with tempfile.TemporaryDirectory() as folder:
        root = pathlib.Path(folder)
        (root / "a.gd").write_text("extends Node\n## Draws it: all of\n## it. More.\n\nvar x\n", encoding="utf-8")
        (root / "b.h").write_text("#pragma once\n// SPDX-License-Identifier: GPL-3.0-or-later\n// B: joins things.\n", encoding="utf-8")
        (root / "c.lua").write_text("local x = 1\n", encoding="utf-8")
        check(rm.head(root / "a.gd") == "Draws it: all of it", f"a script's first sentence: {rm.head(root / 'a.gd')!r}")
        check(rm.head(root / "b.h") == "B: joins things", f"the licence line isn't it: {rm.head(root / 'b.h')!r}")
        check(rm.head(root / "c.lua") == "", "no comment, no text")


def test_repo() -> None:
    files = rm.scripts()
    for place in rm.PLACES:
        check(sum(f.startswith(place) for f in files) > 10, f"scripts of {place} are found")
    for f in rm.missing((rm.REPO / rm.MAP).read_text(encoding="utf-8"), files):
        check(False, f"{rm.MAP} doesn't name {f} (python tools/repo_map_check.py --draft suggests the line)")


if __name__ == "__main__":
    test_made_up()
    test_draft()
    test_repo()
    print(f"test_repo_map_check: {len(FAILS)} failure(s)" if FAILS else "test_repo_map_check: OK")
    sys.exit(1 if FAILS else 0)
