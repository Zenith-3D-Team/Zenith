#!/usr/bin/env python3
"""Fetch Zenith's own add-ons at the pinned release tags into one folder, for a run with no clones (CI).

Each add-on is its own public repo in the Zenith-3D-Team organization (docs/ADDONS.md); a local run finds its
clone beside the main checkout. CI has none: this writes OUT/<id>/ for every add-on in package.py's BUNDLED
(with --also <id>, that one of OTHER_ADDONS too; --all, every one), each from the same release zip a download
carries (package.fetch_addon), and prints the line that points the tests at them:

    python tools/fetch_addons.py art-src/addons-fetched [--also sprint] [--all]
    ZENITH_ADDON_DIRS=<OUT>  (tools/test_profile.py, client/tests/addon_sources.gd; with
    ZENITH_REQUIRE_ADDONS=1 a test whose add-on is missing fails instead of skipping)

Downloads from GitHub (public release assets); writes nothing outside OUT. An <id>/ folder already holding that
version is kept.
"""
from __future__ import annotations

import argparse
import io
import json
import pathlib
import shutil
import sys
import zipfile

TOOLS = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS / "release"))
import package  # noqa: E402


def unpack(data: bytes, dest: pathlib.Path) -> dict:
    """An add-on zip (addon.json at its root or one folder down, as a tag archive has it) into dest; its manifest."""
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = [n for n in z.namelist() if n == "addon.json" or (n.count("/") == 1 and n.endswith("/addon.json"))]
        if not names:
            raise ValueError("no addon.json in the zip")
        top = sorted(names, key=len)[0][: -len("addon.json")]
        manifest = json.loads(z.read(top + "addon.json"))
        if dest.exists():
            shutil.rmtree(dest)
        dest.mkdir(parents=True)
        root = dest.resolve()
        for info in z.infolist():
            if not info.filename.startswith(top) or info.is_dir():
                continue
            rel = info.filename[len(top):]
            out = (dest / rel).resolve()
            if root not in out.parents:
                raise ValueError(f"unsafe path in the zip: {info.filename}")
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_bytes(z.read(info))
    return manifest


def fetch(out: pathlib.Path, include_other: bool = False, fetcher=None, also=()) -> list:
    """[(id, version, repo@tag)] fetched or kept into out/<id>/: BUNDLED, OTHER_ADDONS' `also` ids (all with
    include_other)."""
    fetcher = fetcher or package.fetch_addon
    others = [e for e in package.OTHER_ADDONS if include_other or package.bundled_id(e["repo"]) in set(also)]
    unknown = set(also) - {package.bundled_id(e["repo"]) for e in package.OTHER_ADDONS}
    if unknown:
        raise SystemExit(f"--also: not in OTHER_ADDONS: {', '.join(sorted(unknown))}")
    entries = list(package.BUNDLED) + others
    done = []
    for e in entries:
        add_id = package.bundled_id(e["repo"])
        dest = out / add_id
        want = e["tag"].lstrip("v")
        try:
            have = json.loads((dest / "addon.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            have = {}
        if str(have.get("id", "")) == add_id and str(have.get("version", "")) == want:
            done.append((add_id, want, f"{e['repo']}@{e['tag']} (kept)"))
            continue
        data, where = fetcher(e["repo"], e["tag"])
        m = unpack(data, dest)
        if str(m.get("id", "")) != add_id:
            raise SystemExit(f"{where}: holds add-on {m.get('id')!r}, not {add_id!r}")
        done.append((add_id, str(m.get("version", "")), where))
    return done


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("out", help="the folder to write <id>/ folders into")
    ap.add_argument("--also", action="append", default=[], metavar="ID", help="one of OTHER_ADDONS too (repeatable)")
    ap.add_argument("--all", action="store_true", help="every one of OTHER_ADDONS too (Sprint)")
    a = ap.parse_args(argv)
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    for add_id, version, where in fetch(out, a.all, also=a.also):
        print(f"{add_id} {version} from {where}")
    print(f"ZENITH_ADDON_DIRS={out.as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
