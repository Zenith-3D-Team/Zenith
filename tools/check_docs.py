#!/usr/bin/env python3
"""check_docs.py: lightweight consistency checks for active Zenith documentation.

Checks:
  1. Broken internal Markdown links & missing referenced files (and #anchors on core progress docs).
  2. Binary wire version consistency vs tools/protocol.py WIRE_VERSION.
  3. Bundled add-on consistency in README.md vs tools/release/package.py BUNDLED.
  4. Obsolete github.com/unjustodin/Zenith URLs in active docs (historical archives/release-notes exempt).
  5. Documented CLI flags in AGENTS.md / README.md vs actual script parsers.
"""
from __future__ import annotations

import argparse
import ast
import json
import pathlib
import re
import subprocess
import sys
from typing import Any

REPO = pathlib.Path(__file__).resolve().parents[1]

CORE_DOC_GLOBS = (
    "README.md",
    "ARCHITECTURE.md",
    "AGENTS.md",
    "COORDINATION.md",
    "STATUS.md",
    "PROGRESS.md",
    "docs/*.md",
    "docs/leads/*.md",
    "docs/progress/*.md",
    "docs/decisions/*.md",
)

OLD_REPO_URL_RE = re.compile(r"https?://github\.com/unjustodin/Zenith(?:/|\b)", re.IGNORECASE)
LINK_RE = re.compile(r"\[[^\]]+\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
HEADING_RE = re.compile(r"^#{1,6}\s+(.+?)\s*$")
CUSTOM_ID_RE = re.compile(r"\s*\{#([A-Za-z0-9_.-]+)\}\s*$")
ANCHOR_SPAN_RE = re.compile(r'<a\s+(?:id|name)=["\']([^"\']+)["\']', re.IGNORECASE)


def _slugify_github(heading: str) -> str:
    txt = re.sub(r"`([^`]*)`", r"\1", heading)
    txt = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", txt)
    txt = txt.strip().lower()
    out = []
    for ch in txt:
        if ch.isalnum() or ch in ("-", "_"):
            out.append(ch)
        elif ch.isspace():
            out.append("-")
    return "".join(out)


def _collect_anchors(path: pathlib.Path) -> set[str]:
    anchors: set[str] = set()
    seen_counts: dict[str, int] = {}
    in_fence = False
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for m in ANCHOR_SPAN_RE.finditer(line):
            anchors.add(m.group(1))
        hm = HEADING_RE.match(line)
        if hm:
            raw_heading = hm.group(1)
            cm = CUSTOM_ID_RE.search(raw_heading)
            if cm:
                anchors.add(cm.group(1))
                raw_heading = raw_heading[: cm.start()]
            slug = _slugify_github(raw_heading)
            if slug:
                cnt = seen_counts.get(slug, 0)
                seen_counts[slug] = cnt + 1
                anchors.add(slug if cnt == 0 else f"{slug}-{cnt}")
    return anchors


def _iter_active_docs(repo: pathlib.Path) -> list[pathlib.Path]:
    found: set[pathlib.Path] = set()
    for pat in CORE_DOC_GLOBS:
        for p in repo.glob(pat):
            if p.is_file():
                found.add(p)
    return sorted(found)


def _strip_fences_lines(text: str) -> list[tuple[int, str]]:
    out: list[tuple[int, str]] = []
    in_fence = False
    for idx, line in enumerate(text.splitlines(), 1):
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if not in_fence:
            out.append((idx, line))
    return out


def _read_wire_version(repo: pathlib.Path) -> int | None:
    proto = repo / "tools" / "protocol.py"
    if not proto.is_file():
        return None
    m = re.search(r"^\s*WIRE_VERSION\s*=\s*(\d+)", proto.read_text(encoding="utf-8", errors="replace"), re.M)
    return int(m.group(1)) if m else None


def _read_bundled_addons(repo: pathlib.Path) -> list[str]:
    pkg = repo / "tools" / "release" / "package.py"
    if not pkg.is_file():
        return []
    try:
        tree = ast.parse(pkg.read_text(encoding="utf-8", errors="replace"))
    except SyntaxError:
        return []
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            if node.targets[0].id == "BUNDLED":
                try:
                    items = ast.literal_eval(node.value)
                    return [str(e.get("repo", "")).rsplit("/", 1)[-1] for e in items if isinstance(e, dict)]
                except ValueError:
                    return []
    return []


def check_docs(repo: pathlib.Path | None = None) -> dict[str, Any]:
    root = pathlib.Path(repo).resolve() if repo is not None else REPO
    issues: list[dict[str, Any]] = []
    anchor_cache: dict[pathlib.Path, set[str]] = {}
    docs = _iter_active_docs(root)

    def add_issue(kind: str, path: pathlib.Path, line: int, detail: str) -> None:
        try:
            rel = path.relative_to(root).as_posix()
        except ValueError:
            rel = str(path)
        issues.append({"kind": kind, "file": rel, "line": line, "detail": detail})

    # 1. Links + obsolete repo URLs across active docs
    for doc in docs:
        text = doc.read_text(encoding="utf-8", errors="replace")
        rel = doc.relative_to(root).as_posix()
        for ln, line in _strip_fences_lines(text):
            if OLD_REPO_URL_RE.search(line) and not rel.startswith(("docs/release-notes/", "docs/archive/")):
                add_issue("obsolete_repo_url", doc, ln, f"Obsolete repository URL in active doc: {line.strip()[:120]}")
            for m in LINK_RE.finditer(line):
                target = m.group(1).strip()
                if not target or target.startswith(("http://", "https://", "mailto:", "conversation://")):
                    continue
                if target.startswith("#"):
                    anchor = target[1:]
                    if doc not in anchor_cache:
                        anchor_cache[doc] = _collect_anchors(doc)
                    if anchor and anchor not in anchor_cache[doc]:
                        add_issue("broken_anchor", doc, ln, f"Missing local anchor '#{anchor}'")
                    continue
                file_part, _, frag = target.partition("#")
                norm_part = file_part.replace("\\", "/")
                if norm_part.startswith("art-src/") or "/art-src/" in norm_part:
                    continue
                resolved = (doc.parent / file_part).resolve()
                if not resolved.exists():
                    add_issue("broken_link", doc, ln, f"Missing target '{target}'")
                    continue
                if frag and resolved.is_file() and resolved.suffix.lower() == ".md":
                    if resolved not in anchor_cache:
                        anchor_cache[resolved] = _collect_anchors(resolved)
                    if frag not in anchor_cache[resolved]:
                        add_issue("broken_anchor", doc, ln, f"Missing anchor '#{frag}' in '{file_part}'")

    # 2. Wire version consistency
    wire_ver = _read_wire_version(root)
    if wire_ver is not None:
        for rel_path in ("README.md", "ARCHITECTURE.md", "docs/PLAN.md"):
            p = root / rel_path
            if not p.is_file():
                continue
            for ln, line in _strip_fences_lines(p.read_text(encoding="utf-8", errors="replace")):
                for m in re.finditer(r"(?:wire|Binary Wire)\s*(?:frames\s*\()?\s*`?v1[–-](\d+)", line, re.IGNORECASE):
                    found_v = int(m.group(1))
                    if found_v != wire_ver:
                        add_issue(
                            "wire_version_drift",
                            p,
                            ln,
                            f"Doc cites binary wire v1-{found_v}, but tools/protocol.py WIRE_VERSION={wire_ver}",
                        )

    # 3. Bundled add-ons consistency in README.md vs package.py BUNDLED
    bundled = _read_bundled_addons(root)
    readme = root / "README.md"
    if bundled and readme.is_file():
        rtext = readme.read_text(encoding="utf-8", errors="replace")
        for idx, line in enumerate(rtext.splitlines(), 1):
            if re.search(r"\bfive\s+(?:bundled\s+)?add-?ons\b", line, re.IGNORECASE):
                add_issue("bundled_addons_drift", readme, idx, f"README claims five add-ons while BUNDLED has {len(bundled)}")
        # Check every bundled display name (e.g. Zenith-Cozy-Shaders -> cozy shaders) appears in README.
        rlower = rtext.lower().replace("-", " ")
        for repo_name in bundled:
            display = repo_name.lower()
            if display.startswith("zenith-"):
                display = display[len("zenith-"):]
            display_sp = display.replace("-", " ")
            if display_sp not in rlower:
                add_issue("bundled_addons_drift", readme, 1, f"Bundled add-on '{repo_name}' not mentioned in README.md")

    # 4. CLI example flag verification for check.py & walk_bench.py against AGENTS.md
    agents = root / "AGENTS.md"
    if agents.is_file():
        atext = agents.read_text(encoding="utf-8", errors="replace")
        tool_flags_cache: dict[str, set[str]] = {}
        for script_rel in ("tools/check.py", "tools/bench/walk_bench.py"):
            sp = root / script_rel
            if sp.is_file():
                src = sp.read_text(encoding="utf-8", errors="replace")
                flags: set[str] = set()
                for blk in re.findall(r"add_argument\((.*?)\)", src, re.S):
                    flags.update(re.findall(r"""['"](--[a-zA-Z0-9_-]+)['"]""", blk))
                tool_flags_cache[script_rel] = flags
        for idx, line in enumerate(atext.splitlines(), 1):
            for script_rel, known_flags in tool_flags_cache.items():
                if script_rel in line and "python " in line:
                    for flag in re.findall(r"(--[a-zA-Z0-9_-]+)", line):
                        if flag not in known_flags:
                            add_issue("cli_flag_drift", agents, idx, f"Documented flag '{flag}' not found in {script_rel}")

    return {
        "ok": len(issues) == 0,
        "status": "PASS" if not issues else "FAIL",
        "docs_checked": len(docs),
        "wire_version": wire_ver,
        "bundled_addons_count": len(bundled),
        "issues": issues,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Check Zenith documentation links, versions, add-ons, and CLI flags.")
    ap.add_argument("--repo", default="", help="Repository root (default: auto)")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    args = ap.parse_args(argv)
    res = check_docs(pathlib.Path(args.repo) if args.repo else None)
    if args.json:
        print(json.dumps(res, indent=2))
    else:
        print(f"{res['status']}: checked {res['docs_checked']} docs, {len(res['issues'])} issue(s)")
        for it in res["issues"]:
            print(f"  [{it['kind']}] {it['file']}:{it['line']}: {it['detail']}")
    return 0 if res["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
