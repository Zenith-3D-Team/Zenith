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
            readme_text="# Zenith\nShips **Cozy Look** and binary wire frames (`v1–9`). See [Roadmap](docs/ROADMAP.md#summary).\n",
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


def test_table_cells() -> None:
    text = """| `t` | R | what |
|---|---|:-:|
| `a` | | `x`: `[1, 2]` |
| `b` | R | one | two |
| `c` | R | a bar in code `on|off` counts |
| `d` | R | written `on\\|off` it doesn't |
| `e` | R |

| not | a table |
x | y
--- | ---
1 | 2
1 | 2 | 3"""
    lines = list(enumerate(text.splitlines(), 1))
    check(cd.table_faults(lines) == [(4, 4, 3), (5, 4, 3), (7, 2, 3), (13, 3, 2)], f"each row's cells against its table's: {cd.table_faults(lines)}")
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        _write_min_repo(root, readme_text="# Zenith\nCozy Look\n")
        fenced = "```\n| a | b |\n|---|---|\n| 1 |\n```\n"
        (root / "docs" / "PROTOCOL.md").write_text(fenced + "\n" + text + "\n", encoding="utf-8")
        found = [(i["file"], i["line"]) for i in cd.check_docs(root)["issues"] if i["kind"] == "table_cells"]
        check(found == [("docs/PROTOCOL.md", n + 6) for n in (4, 5, 7, 13)], f"found in the document, not in a fence: {found}")


def test_hello_fields() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        _write_min_repo(root, readme_text="# Zenith\nCozy Look\n")
        (root / "client/scripts/net").mkdir(parents=True)
        (root / "mod/factorio-3d-bridge/scripts").mkdir(parents=True)
        (root / "client/scripts/net/bridge.gd").write_text(
            'func _send_hello() -> void:\n\tvar hello := {"t": "hello", "v": PROTOCOL,\n\t\t"z": 1}\n\thello["cx"] = 1\n\tsend(hello)\n\n'
            'func _handle() -> void:\n\thello["other"] = 1\n', encoding="utf-8")
        (root / "mod/factorio-3d-bridge/scripts/session.lua").write_text(
            "function handlers.hello(msg, port)\n  if msg.v and msg.old == 1 then\n    go()\n  end\nend\n\nfunction handlers.bye(msg)\n  use(msg.no)\nend\n",
            encoding="utf-8")
        table = "## Client\n\n### The fields of `hello`\n\n| Field | Value |\n|---|---|\n| `v` | a |\n| `z` | b |\n%s\n## Mod\n\n| `cx` | not here |\n"
        doc = root / "docs" / "PROTOCOL.md"
        doc.write_text(table % "", encoding="utf-8")
        found = [i["detail"].split("`")[1] for i in cd.check_docs(root)["issues"] if i["kind"] == "hello_field"]
        check(found == ["cx", "old"], f"what the client says and what the bridge reads needs its row: {found}")
        doc.write_text(table % "| `cx` | c |\n| `old` | d |\n", encoding="utf-8")
        check(cd.check_docs(root)["ok"], f"with the rows all is well: {cd.check_docs(root)['issues']}")


def test_real_repo_docs_pass() -> None:
    res = cd.check_docs(REPO)
    check(res["ok"] is True, f"real repo docs should pass: {res['issues']}")
    if not (REPO / "AGENTS.md").exists():
        print("skipped: PROGRESS.md and STATUS.md aren't in the public source")
        return
    prog_lines = len((REPO / "PROGRESS.md").read_text(encoding="utf-8").splitlines())
    status_lines = len((REPO / "STATUS.md").read_text(encoding="utf-8").splitlines())
    check(prog_lines < 500, f"PROGRESS.md must stay active-only (<500 lines), got {prog_lines}")
    check(status_lines < 130, f"STATUS.md must stay under 130 lines, got {status_lines}")
    check((REPO / "docs" / "progress" / "archive-0.3.x.md").is_file(), "archive-0.3.x.md must exist")


def main() -> int:
    test_clean_synthetic_repo_passes()
    test_detects_broken_link_anchor_wire_addons_and_url()
    test_table_cells()
    test_hello_fields()
    test_real_repo_docs_pass()
    if FAILS:
        print(f"test_check_docs: {len(FAILS)} failure(s)")
        return 1
    print("test_check_docs: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
