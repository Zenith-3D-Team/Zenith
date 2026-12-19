#!/usr/bin/env python3
"""Unit tests for tools/validate_launcher.py using isolated temp directories (including spaces)."""
from __future__ import annotations

import json
import pathlib
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import validate_launcher as vl  # noqa: E402

FAILS: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        FAILS.append(msg)
        print(f"FAIL: {msg}")


def _make_fake_repo(root: pathlib.Path, *, include_bundled_stubs: bool = True) -> dict[str, pathlib.Path]:
    repo = root / "Factorio 3D"
    client = repo / "client"
    (client / "native" / "bin").mkdir(parents=True, exist_ok=True)
    (client / "project.godot").write_text("[application]\n", encoding="utf-8")
    (client / "native" / "belt_sim.gdextension").write_text(
        '[libraries]\nwindows.release.x86_64 = "res://native/bin/belt_sim.windows.template_release.x86_64.dll"\n',
        encoding="utf-8",
    )
    (client / "native" / "bin" / "belt_sim.windows.template_release.x86_64.dll").write_bytes(b"MZ")
    (repo / "tools" / "release").mkdir(parents=True, exist_ok=True)
    (repo / "tools" / "release" / "package.py").write_text(
        'IN_REPO_ADDONS = {}\n'
        'BUNDLED = [\n'
        '  {"repo": "Zenith-3D-Team/Zenith-Cozy-Shaders", "tag": "v0.7.0", "on": True},\n'
        '  {"repo": "Zenith-3D-Team/Zenith-Grim-Industrial", "tag": "v0.1.0", "on": True},\n'
        ']\n'
        'OTHER_ADDONS = []\n',
        encoding="utf-8",
    )
    saves = repo / "server" / "saves"
    saves.mkdir(parents=True, exist_ok=True)
    (saves / "bus.zip").write_bytes(b"PK")
    models = repo / "models"
    models.mkdir(parents=True, exist_ok=True)
    (models / "Zenith.zip").write_bytes(b"PK")

    exe = repo / "godot build" / "godot_editor_x86_64.exe"
    exe.parent.mkdir(parents=True, exist_ok=True)
    exe.write_bytes(b"MZ")

    cozy = root / "Zenith-Cozy-Shaders"
    grim = root / "Zenith-Grim-Industrial"
    if include_bundled_stubs:
        for d, aid, ver in ((cozy, "cozy-shaders", "0.7.0"), (grim, "grim-industrial", "0.1.0")):
            d.mkdir(parents=True, exist_ok=True)
            (d / "addon.json").write_text(json.dumps({"id": aid, "version": ver}), encoding="utf-8")

    return {"repo": repo, "client": client, "exe": exe, "saves": saves, "cozy": cozy, "grim": grim}


def test_valid_launcher_with_spaces() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        p = _make_fake_repo(root)
        cmd = root / "launch test.cmd"
        cmd.write_text(
            "@echo off\n"
            f'start "" "{p["exe"]}" --path "{p["client"]}" -- '
            f'"--addons={p["cozy"].as_posix()},{p["grim"].as_posix()}" '
            f'"--saves-dir={p["saves"].as_posix()}" --turret-ranges=off\n',
            encoding="utf-8",
        )
        res = vl.validate_launcher(cmd, repo=p["repo"])
        check(res["ok"] is True and res["status"] == "PASS", f"valid launcher with spaces passes: {res}")
        check(res["addons"]["count"] == 2 and res["addons"]["missing_bundled"] == [], f"addons counted: {res['addons']}")
        check(res["saves"]["zip_count"] == 1, f"saves counted: {res['saves']}")
        check("FSR 2.2" in res["upscalers"]["fallback"], f"upscaler fallback reported: {res['upscalers']}")


def test_stale_addons_src_and_missing_dir_rejected() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        p = _make_fake_repo(root)
        stale = p["repo"] / "addons-src" / "cozy-shaders"
        stale.mkdir(parents=True, exist_ok=True)
        (stale / "addon.json").write_text(json.dumps({"id": "cozy-shaders", "version": "0.7.0"}), encoding="utf-8")
        missing = root / "does-not-exist"
        cmd = root / "bad.cmd"
        cmd.write_text(
            f'start "" "{p["exe"]}" --path "{p["client"]}" -- '
            f'"--addons={stale.as_posix()},{missing.as_posix()}" '
            f'"--saves-dir={p["saves"].as_posix()}"\n',
            encoding="utf-8",
        )
        res = vl.validate_launcher(cmd, repo=p["repo"])
        check(res["ok"] is False and res["status"] == "INVALID", f"stale/missing launcher rejected: {res}")
        joined = " | ".join(res["errors"])
        check("Stale addons-src reference" in joined and "Add-on directory missing" in joined, f"actionable errors: {res['errors']}")


def test_missing_exe_and_dll_rejected() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        p = _make_fake_repo(root)
        p["exe"].unlink()
        (p["client"] / "native" / "bin" / "belt_sim.windows.template_release.x86_64.dll").unlink()
        cmd = root / "broken.cmd"
        cmd.write_text(
            f'"{p["exe"]}" --path "{p["client"]}" -- "--addons={p["cozy"].as_posix()},{p["grim"].as_posix()}"\n',
            encoding="utf-8",
        )
        res = vl.validate_launcher(cmd, repo=p["repo"])
        check(res["ok"] is False and any("Executable missing" in e for e in res["errors"]), f"missing exe caught: {res['errors']}")
        check(any("belt_sim native DLL missing" in e for e in res["errors"]), f"missing dll caught: {res['errors']}")


def main() -> int:
    test_valid_launcher_with_spaces()
    test_stale_addons_src_and_missing_dir_rejected()
    test_missing_exe_and_dll_rejected()
    if FAILS:
        print(f"test_validate_launcher: {len(FAILS)} failure(s)")
        return 1
    print("test_validate_launcher: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
