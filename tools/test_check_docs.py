#!/usr/bin/env python3
"""Unit and repo-level tests for tools/check_docs.py."""
from __future__ import annotations

import pathlib
import sys
import tempfile

TOOLS = pathlib.Path(__file__).resolve().parent
REPO = TOOLS.parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import check_docs as cd  # noqa: E402

FAILS: list[str] = []


def check(cond: bool, msg: str) -> None:
    if not cond:
        FAILS.append(msg)
        print(f"FAIL: {msg}")


def _write_min_repo(root: pathlib.Path, *, readme_text: str, roadmap_text: str = "# Roadmap\n") -> None:
    (root / "tools" / "release").mkdir(parents=True, exist_ok=True)
    (root / "docs").mkdir(parents=True, exist_ok=True)
    (root / "tools" / "protocol.py").write_text("WIRE_VERSION = 9\n", encoding="utf-8")
    (root / "tools" / "release" / "package.py").write_text(
        'BUNDLED = [{"repo": "Zenith-3D-Team/Zenith-Cozy-Shaders", "tag": "v0.7.0", "on": True}]\n',
        encoding="utf-8",
    )
    (root / "README.md").write_text(readme_text, encoding="utf-8")
    (root / "docs" / "ROADMAP.md").write_text(roadmap_text, encoding="utf-8")


def test_clean_synthetic_repo_passes() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        _write_min_repo(
            root,
            readme_text="# Zenith\nShips **Cozy shaders** and binary wire frames (`v1–9`). See [Roadmap](docs/ROADMAP.md#summary).\n",
            roadmap_text="# Roadmap\n\n## Summary\n\n[Releases](https://github.com/Zenith-3D-Team/Zenith/releases)\n",
        )
        res = cd.check_docs(root)
        check(res["ok"] is True, f"clean repo should pass: {res}")


def test_detects_broken_link_anchor_wire_addons_and_url() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        _write_min_repo(
            root,
            readme_text=(
                "# Zenith\n"
                "Five add-ons with binary wire `v1-5`.\n"
                "Missing [doc](docs/MISSING.md) and bad [anchor](docs/ROADMAP.md#nope).\n"
            ),
            roadmap_text="# Roadmap\n[Old](https://github.com/unjustodin/Zenith/issues)\n",
        )
        res = cd.check_docs(root)
        kinds = {i["kind"] for i in res["issues"]}
        check(not res["ok"], "defective repo must fail")
        check({"broken_link", "broken_anchor", "wire_version_drift", "bundled_addons_drift", "obsolete_repo_url"} <= kinds,
              f"expected all 5 drift kinds, got {res['issues']}")


def test_real_repo_docs_pass() -> None:
    res = cd.check_docs(REPO)
    check(res["ok"] is True, f"real repo docs should pass: {res['issues']}")
    prog_lines = len((REPO / "PROGRESS.md").read_text(encoding="utf-8").splitlines())
    status_lines = len((REPO / "STATUS.md").read_text(encoding="utf-8").splitlines())
    check(prog_lines < 500, f"PROGRESS.md must stay active-only (<500 lines), got {prog_lines}")
    check(status_lines < 130, f"STATUS.md must stay under 130 lines, got {status_lines}")
    check((REPO / "docs" / "progress" / "archive-0.3.x.md").is_file(), "archive-0.3.x.md must exist")


def main() -> int:
    test_clean_synthetic_repo_passes()
    test_detects_broken_link_anchor_wire_addons_and_url()
    test_real_repo_docs_pass()
    if FAILS:
        print(f"test_check_docs: {len(FAILS)} failure(s)")
        return 1
    print("test_check_docs: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
