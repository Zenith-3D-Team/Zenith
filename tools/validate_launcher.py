#!/usr/bin/env python3
"""validate_launcher.py: verify a Zenith .cmd/.bat launcher and its resolved dependencies.

Checks Godot executable, client checkout & GDExtension binaries, --addons paths & addon.json
manifests against tools/release/package.py BUNDLED, --saves-dir, model packs via
tools/test_profile.py, and optional vendor upscaler DLLs (reporting FSR 2.2 fallback cleanly).
Zero machine-specific paths are hardcoded in this script.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import sys
from typing import Any

TOOLS = pathlib.Path(__file__).resolve().parent
REPO = TOOLS.parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import test_profile  # noqa: E402

AMD_VENDOR_FILES = (
    "vendor/amd/amd_fidelityfx_loader_dx12.dll",
    "vendor/amd/amd_fidelityfx_upscaler_dx12.dll",
)
NVIDIA_VENDOR_FILES = (
    "vendor/nvidia/sl.interposer.dll",
    "vendor/nvidia/sl.common.dll",
    "vendor/nvidia/sl.dlss.dll",
    "vendor/nvidia/zenith-sl-manifest.txt",
    "vendor/nvidia/nvngx_dlss.dll",
)


def tokenize_cmd_line(line: str) -> list[str]:
    """Split a Windows cmd/bat invocation line preserving quoted segments with spaces."""
    tokens: list[str] = []
    buf: list[str] = []
    in_quotes = False
    i = 0
    while i < len(line):
        ch = line[i]
        if ch == '"':
            in_quotes = not in_quotes
        elif ch.isspace() and not in_quotes:
            if buf:
                tokens.append("".join(buf))
                buf.clear()
        else:
            buf.append(ch)
        i += 1
    if buf:
        tokens.append("".join(buf))
    return tokens


def parse_launcher(cmd_path: pathlib.Path) -> dict[str, Any]:
    """Extract executable, client path, addons, saves_dir, models_dir, and raw args from a .cmd/.bat file."""
    text = cmd_path.read_text(encoding="utf-8", errors="replace")
    launch_line = ""
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s.startswith("@echo") or s.lower().startswith("rem ") or s.startswith("::"):
            continue
        if "godot" in s.lower() or "zenith" in s.lower() or "--path" in s or "--addons=" in s:
            launch_line = s
            break
    if not launch_line:
        raise ValueError(f"No launch invocation line found in {cmd_path}")

    tokens = tokenize_cmd_line(launch_line)
    # Strip Windows `start ""` prefix if present.
    if tokens and tokens[0].lower() == "start":
        tokens = tokens[1:]
        if tokens and tokens[0] == "":
            tokens = tokens[1:]
        elif tokens and not (tokens[0].lower().endswith(".exe") or os.sep in tokens[0] or "/" in tokens[0]):
            # `start "Window Title" exe ...`
            tokens = tokens[1:]

    if not tokens:
        raise ValueError(f"Missing executable token in {cmd_path}")

    exe = tokens[0]
    rest = tokens[1:]
    client_path = ""
    addons: list[str] = []
    saves_dir = ""
    models_dir = ""

    i = 0
    while i < len(rest):
        tok = rest[i]
        if tok == "--path" and i + 1 < len(rest):
            client_path = rest[i + 1]
            i += 2
            continue
        if tok.startswith("--path="):
            client_path = tok.split("=", 1)[1]
        elif tok.startswith("--addons="):
            raw_addons = tok.split("=", 1)[1]
            addons = [a.strip() for a in raw_addons.split(",") if a.strip()]
        elif tok.startswith("--saves-dir="):
            saves_dir = tok.split("=", 1)[1]
        elif tok.startswith("--models-dir="):
            models_dir = tok.split("=", 1)[1]
        i += 1

    return {
        "launcher": str(cmd_path),
        "executable": exe,
        "client_path": client_path,
        "addons": addons,
        "saves_dir": saves_dir,
        "models_dir": models_dir,
        "args": rest,
    }


def _gdext_windows_lib(gdext_path: pathlib.Path) -> pathlib.Path | None:
    if not gdext_path.is_file():
        return None
    for line in gdext_path.read_text(encoding="utf-8", errors="replace").splitlines():
        m = re.match(r'\s*windows\.release\.x86_64\s*=\s*"([^"]+)"', line)
        if m:
            rel = m.group(1)
            if rel.startswith("res://"):
                rel = rel[len("res://"):]
            return gdext_path.parent.parent / rel
    return None


def validate_launcher(cmd_path: pathlib.Path, repo: pathlib.Path | None = None) -> dict[str, Any]:
    """Validate a launcher and report dependency status, warnings, and fallbacks."""
    repo_root = pathlib.Path(repo).resolve() if repo is not None else REPO
    parsed = parse_launcher(cmd_path)
    errors: list[str] = []
    warnings: list[str] = []

    exe_path = pathlib.Path(parsed["executable"])
    if not exe_path.is_absolute():
        exe_path = (cmd_path.parent / exe_path).resolve()
    exe_ok = exe_path.is_file()
    if not exe_ok:
        errors.append(f"Executable missing: {parsed['executable']}")

    client_raw = parsed["client_path"]
    client_path = pathlib.Path(client_raw) if client_raw else (repo_root / "client")
    if not client_path.is_absolute():
        client_path = (cmd_path.parent / client_path).resolve()
    client_ok = (client_path / "project.godot").is_file()
    if not client_ok:
        errors.append(f"Client project.godot missing at: {client_path}")

    belt_gdext = client_path / "native" / "belt_sim.gdextension"
    belt_dll = _gdext_windows_lib(belt_gdext)
    belt_dll_ok = belt_dll is not None and belt_dll.is_file()
    if not belt_dll_ok:
        errors.append(f"belt_sim native DLL missing: {belt_dll or belt_gdext}")

    ups_gdext = client_path / "native" / "upscalers.gdextension"
    ups_dll = _gdext_windows_lib(ups_gdext)
    ups_dll_ok = ups_dll is not None and ups_dll.is_file()

    # Check add-ons against package.py BUNDLED
    _, bundled = test_profile.release_addons(repo_root)
    expected_bundled = {
        test_profile.bundled_id(str(e.get("repo", ""))): str(e.get("tag", "")).lstrip("v")
        for e in bundled if isinstance(e, dict)
    }

    addon_records: list[dict[str, Any]] = []
    seen_ids: dict[str, str] = {}
    for raw_dir in parsed["addons"]:
        norm_slash = raw_dir.replace("\\", "/")
        stale_src = "/addons-src/" in norm_slash.lower() or norm_slash.lower().endswith("/addons-src")
        p = pathlib.Path(raw_dir)
        exists = p.is_dir()
        manifest = test_profile._manifest(p) if exists else {}
        add_id = str(manifest.get("id", ""))
        add_ver = str(manifest.get("version", ""))
        item_ok = exists and bool(add_id) and not stale_src
        if not exists:
            errors.append(f"Add-on directory missing: {raw_dir}")
        elif not add_id:
            errors.append(f"Add-on addon.json missing or lacks 'id': {raw_dir}")
        if stale_src:
            errors.append(f"Stale addons-src reference in launcher: {raw_dir}")
        if add_id:
            seen_ids[add_id] = add_ver
            exp_ver = expected_bundled.get(add_id)
            if exp_ver and add_ver and exp_ver != add_ver:
                warnings.append(f"Add-on {add_id} local version {add_ver} differs from package.py BUNDLED {exp_ver}")
        addon_records.append({
            "path": raw_dir,
            "exists": exists,
            "id": add_id or None,
            "version": add_ver or None,
            "stale_addons_src": stale_src,
            "ok": item_ok,
        })

    missing_bundled = sorted(bid for bid in expected_bundled if bid not in seen_ids)
    if missing_bundled:
        warnings.append(f"Missing bundled add-ons compared to package.py: {', '.join(missing_bundled)}")

    # Saves directory
    saves_raw = parsed["saves_dir"]
    saves_ok = True
    saves_count = 0
    if saves_raw:
        sp = pathlib.Path(saves_raw)
        saves_ok = sp.is_dir()
        if not saves_ok:
            errors.append(f"Saves directory missing: {saves_raw}")
        else:
            saves_count = sum(1 for x in sp.glob("*.zip"))

    # Model packs via test_profile
    main_repo = test_profile.main_checkout(repo_root)
    cfg = test_profile.load_config(main_repo)
    if parsed["models_dir"]:
        mdir = pathlib.Path(parsed["models_dir"])
        mhow = "launcher"
        mdir_ok = mdir.is_dir()
    else:
        mdir, mhow = test_profile.models_dir(repo_root, main_repo, dict(os.environ), cfg)
        mdir_ok = mdir is not None and mdir.is_dir()
    packs_found: list[str] = []
    if mdir_ok and mdir is not None:
        packs_found = sorted(p.name for p in mdir.iterdir() if p.is_dir() or p.suffix.lower() == ".zip")
    else:
        warnings.append("No external model pack directory found (built-in packs only)")

    # Optional vendor upscalers beside executable
    exe_dir = exe_path.parent
    amd_present = [rel for rel in AMD_VENDOR_FILES if (exe_dir / rel).is_file()]
    nvidia_present = [rel for rel in NVIDIA_VENDOR_FILES if (exe_dir / rel).is_file()]
    amd_ok = len(amd_present) == len(AMD_VENDOR_FILES)
    nvidia_ok = len(nvidia_present) == len(NVIDIA_VENDOR_FILES)
    upscaler_fallback = "Godot built-in FSR 2.2 / bilinear (optional vendor/amd and vendor/nvidia runtimes absent beside executable)"
    if amd_ok or nvidia_ok:
        upscaler_fallback = "Vendor upscalers available (" + ", ".join(
            (["AMD FSR 3.1/4.1"] if amd_ok else []) + (["NVIDIA DLSS"] if nvidia_ok else [])
        ) + ")"

    ok = len(errors) == 0
    return {
        "ok": ok,
        "status": "PASS" if ok else "INVALID",
        "launcher": str(cmd_path),
        "errors": errors,
        "warnings": warnings,
        "executable": {"path": parsed["executable"], "exists": exe_ok},
        "client": {
            "path": str(client_path),
            "project_exists": client_ok,
            "belt_sim_dll_exists": belt_dll_ok,
            "upscalers_dll_exists": ups_dll_ok,
        },
        "addons": {
            "count": len(addon_records),
            "expected_bundled_count": len(expected_bundled),
            "missing_bundled": missing_bundled,
            "items": addon_records,
        },
        "saves": {"path": saves_raw or None, "exists": saves_ok, "zip_count": saves_count},
        "models": {"path": str(mdir) if mdir else None, "source": mhow or None, "entries": packs_found},
        "upscalers": {
            "amd_fsr_runtime": amd_ok,
            "nvidia_dlss_runtime": nvidia_ok,
            "fallback": upscaler_fallback,
        },
    }


def _format_report(res: dict[str, Any]) -> str:
    lines = [f"{res['status']}: {res['launcher']}"]
    lines.append(f"  exe: {'OK' if res['executable']['exists'] else 'MISSING'} ({res['executable']['path']})")
    cl = res["client"]
    lines.append(
        f"  client: {'OK' if cl['project_exists'] else 'MISSING'}, "
        f"belt_sim DLL: {'OK' if cl['belt_sim_dll_exists'] else 'MISSING'}, "
        f"upscalers DLL: {'OK' if cl['upscalers_dll_exists'] else 'absent'}"
    )
    ad = res["addons"]
    lines.append(f"  addons: {ad['count']}/{ad['expected_bundled_count']} bundled")
    for item in ad["items"]:
        tag = "OK" if item["ok"] else "FAIL"
        lines.append(f"    [{tag}] {item['id'] or '?'} ({item['version'] or '?'}) -> {item['path']}")
    sv = res["saves"]
    lines.append(f"  saves: {'OK' if sv['exists'] else 'MISSING'} ({sv['path']}, {sv['zip_count']} zips)")
    md = res["models"]
    lines.append(f"  models: {md['path'] or 'none'} ({md['source'] or 'none'}): {', '.join(md['entries']) or 'none'}")
    lines.append(f"  upscalers: {res['upscalers']['fallback']}")
    for w in res["warnings"]:
        lines.append(f"  WARN: {w}")
    for e in res["errors"]:
        lines.append(f"  ERR: {e}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Validate a Zenith .cmd/.bat launcher and its dependencies.")
    ap.add_argument("launcher", help="Path to the .cmd/.bat launcher script")
    ap.add_argument("--repo", default="", help="Optional Zenith checkout root (default: auto)")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args(argv)
    try:
        res = validate_launcher(
            pathlib.Path(args.launcher),
            repo=pathlib.Path(args.repo) if args.repo else None,
        )
    except ValueError as exc:
        if args.json:
            print(json.dumps({"ok": False, "status": "INVALID", "error": str(exc)}, indent=2))
        else:
            print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(res, indent=2))
    else:
        print(_format_report(res))
    return 0 if res["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
