#!/usr/bin/env python3
"""Mechanical rule enforcer for recurring Zenith codebase invariants.

Deterministic, fast (<2 s on Zenith), Python 3.12 stdlib only.
Checks 7 recurring mistake patterns across GDScript, Lua, Python, PowerShell,
and tracked Markdown/JSON docs, with inline milestone allowlists, baseline
tracking, and git-revision diffing.

Usage:
    python tools/rule_enforcer.py --root . --json
    python tools/rule_enforcer.py --rules gd_class_name,mod_lua_global
    python tools/rule_enforcer.py --write-baseline .baseline.json
    python tools/rule_enforcer.py --baseline .baseline.json
    python tools/rule_enforcer.py --compare-rev HEAD~1
"""
from __future__ import annotations

import argparse
import ast
import collections
import dataclasses
import functools
import io
import json
import os
import pathlib
import re
import subprocess
import sys
import tarfile
import tempfile
from typing import Callable, Iterable, Sequence

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(errors="backslashreplace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(errors="backslashreplace")

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
BASELINE_SCHEMA_VERSION = 1

REPLACEMENTS: dict[str, str] = {
    "gd_variant_walrus": (
        "Use explicit type annotation (var x: T = ...) or cast (int(...)/str(...)) "
        "instead of := on Variant."
    ),
    "gd_class_name": 'Remove class_name; reference scripts via const X := preload("res://...").',
    "gd_worker_task": (
        "Start it through client/scripts/world/workers.gd (add, add_droppable, load_request) or job_pool.gd."
    ),
    "junction_unsafe_delete": (
        "Use tools/safe_delete.py (remove_tree/remove_link) or cmd /c rmdir for Windows junction safety."
    ),
    "status_dates": (
        "Remove calendar dates from tracked progress/decision files; use release milestones (e.g., 0.3.4)."
    ),
    "switch_taxonomy": (
        "Document every client --flag in docs/SWITCHES.md + docs/RUNNING.md with its 5-class switch taxonomy."
    ),
    "mod_lua_global": "Replace Factorio 1.1 global with Factorio 2.1 storage.",
    "mod_module_lookup": (
        "require it at load time, or (a circle of requires) loaded.get / loaded.tell (scripts/loaded.lua)."
    ),
    "godot_log_isolation": (
        "Pass --headless --audio-driver Dummy and an absolute --log-file inside art-src/check-logs/ before --."
    ),
}

ALL_RULES: tuple[str, ...] = tuple(REPLACEMENTS.keys())

_ALLOW_RE = re.compile(
    r"(?:#|--|<!--)\s*zenith-allow:\s*([a-z0-9_]+)\s+milestone=(\S+)\s+reason=(.+?)(?:\s*-->)?\s*$"
)

_TYPED_CAST_NAMES = frozenset({"int", "float", "str", "bool"})


@dataclasses.dataclass(frozen=True)
class Violation:
    rule_id: str
    file: str
    line: int
    snippet: str
    message: str
    replacement: str

    def to_dict(self) -> dict[str, object]:
        return {
            "rule_id": self.rule_id,
            "file": self.file,
            "line": self.line,
            "snippet": self.snippet,
            "message": self.message,
            "replacement": self.replacement,
        }

    def normalized_key(self) -> tuple[str, str, str]:
        return (self.rule_id, self.file, " ".join(self.snippet.split()))


def _read_text(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def _rel_posix(path: pathlib.Path, root: pathlib.Path) -> str:
    return path.relative_to(root).as_posix()


def _clip_snippet(text: str, limit: int = 240) -> str:
    s = text.strip()
    if len(s) > limit:
        return s[: limit - 3] + "..."
    return s


def _parse_allow_tag(line: str) -> str | None:
    m = _ALLOW_RE.search(line)
    if not m:
        return None
    rule_id, milestone, reason = m.group(1), m.group(2).strip(), m.group(3).strip()
    if not milestone or not reason:
        return None
    return rule_id


def _is_allowed(lines: Sequence[str], lineno: int, rule_id: str) -> bool:
    """True when `lineno` (1-based) or the preceding line carries a valid milestone allowlist for `rule_id`."""
    if lineno <= 0 or lineno > len(lines):
        return False
    if _parse_allow_tag(lines[lineno - 1]) == rule_id:
        return True
    if lineno >= 2:
        prev = lines[lineno - 2].strip()
        if prev.startswith(("#", "--", "<!--")) and _parse_allow_tag(prev) == rule_id:
            return True
    return False


# ---------------------------------------------------------------------------
# Rule 1 & 2: GDScript checks (gd_variant_walrus, gd_class_name)
# ---------------------------------------------------------------------------

def _strip_gd_strings_and_comment(line: str) -> str:
    """Blank string contents (keeping quotes) and strip `#` comments outside quotes."""
    out: list[str] = []
    i = 0
    n = len(line)
    in_q: str | None = None
    while i < n:
        ch = line[i]
        if in_q is not None:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_q:
                out.append(ch)
                in_q = None
            i += 1
            continue
        if ch == "#":
            break
        if ch in ('"', "'"):
            in_q = ch
            out.append(ch)
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _find_matching(s: str, open_idx: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    for j in range(open_idx, len(s)):
        if s[j] == open_ch:
            depth += 1
        elif s[j] == close_ch:
            depth -= 1
            if depth == 0:
                return j
    return -1


def _strip_outer_parens(s: str) -> str:
    s = s.strip()
    while s.startswith("(") and s.endswith(")"):
        if _find_matching(s, 0, "(", ")") == len(s) - 1:
            s = s[1:-1].strip()
        else:
            break
    return s


def _split_top_level_ternary(s: str) -> list[str] | None:
    """If `s` is `<true_expr> if <cond> else <false_expr>` at depth 0, return [true_expr, false_expr]."""
    depth_p = depth_b = depth_c = 0
    if_idx = -1
    else_idx = -1
    i = 0
    n = len(s)
    while i < n:
        ch = s[i]
        if ch == "(":
            depth_p += 1
        elif ch == ")" and depth_p > 0:
            depth_p -= 1
        elif ch == "[":
            depth_b += 1
        elif ch == "]" and depth_b > 0:
            depth_b -= 1
        elif ch == "{":
            depth_c += 1
        elif ch == "}" and depth_c > 0:
            depth_c -= 1
        elif depth_p == 0 and depth_b == 0 and depth_c == 0:
            if if_idx < 0 and s[i:].startswith(" if ") or (i > 0 and s[i - 1].isspace() and s[i:].startswith("if ")):
                if re.match(r"^\bif\b", s[i:]) and (i == 0 or s[i - 1].isspace()):
                    if_idx = i
            elif if_idx >= 0 and re.match(r"^\belse\b", s[i:]) and (i == 0 or s[i - 1].isspace()):
                else_idx = i
                break
        i += 1
    if if_idx > 0 and else_idx > if_idx:
        true_part = s[:if_idx].strip()
        false_part = s[else_idx + 4 :].strip()
        return [true_part, false_part]
    return None


def _has_top_level_op(s: str, pattern: str) -> bool:
    """True if `pattern` occurs at ()/[]/{} depth 0."""
    rx = re.compile(pattern)
    if not rx.search(s):
        return False
    depth_p = depth_b = depth_c = 0
    i = 0
    n = len(s)
    while i < n:
        ch = s[i]
        if ch == "(":
            depth_p += 1
        elif ch == ")" and depth_p > 0:
            depth_p -= 1
        elif ch == "[":
            depth_b += 1
        elif ch == "]" and depth_b > 0:
            depth_b -= 1
        elif ch == "{":
            depth_c += 1
        elif ch == "}" and depth_c > 0:
            depth_c -= 1
        elif depth_p == 0 and depth_b == 0 and depth_c == 0:
            if rx.match(s, i):
                return True
        i += 1
    return False


def _is_variant_walrus_rhs(rhs_clean: str) -> bool:
    """Return True if RHS of `:=` evaluates to a Variant lookup/call without `as <Type>` or typed cast."""
    if (
        ".get" not in rhs_clean
        and "JSON.parse_string" not in rhs_clean
        and "str_to_var" not in rhs_clean
        and "[" not in rhs_clean
    ):
        return False
    s = _strip_outer_parens(rhs_clean)
    if not s:
        return False

    # Trailing `as <Type>` at top level explicitly resolves Variant type.
    if re.search(r"\bas\s+[A-Za-z_]\w*\s*$", s):
        return False

    # Top-level `is <Type>`, comparisons, or `%` string formatting produce typed bool/String.
    if _has_top_level_op(s, r"\bis\s+[A-Za-z_]\w*\b") or _has_top_level_op(s, r"(?:==|!=|<=|>=|<|>|%)\s*"):
        # Comparisons/formatting yield bool or String, unless left/right is purely Variant in ternary;
        # wait: `a["x"] == 1` is bool, `"%s" % p["x"]` is String.
        if re.match(r'^"[^"]*"\s*%', s) or re.match(r"^'[^']*'\s*%", s) or _has_top_level_op(s, r"(?:==|!=|<=|>=|\bis\b)"):
            return False

    # Wrapped entirely in int(...) / float(...) / str(...) / bool(...).
    cm = re.match(r"^(" + "|".join(_TYPED_CAST_NAMES) + r")\s*\(", s)
    if cm:
        open_i = s.find("(")
        if _find_matching(s, open_i, "(", ")") == len(s) - 1:
            return False

    # Ternary `a if cond else b`: inspect both value branches (not condition).
    ternary = _split_top_level_ternary(s)
    if ternary is not None:
        return any(_is_variant_walrus_rhs(branch) for branch in ternary)

    # Scan depth-0 terms (outside `{...}` dict literals and `[...]` array literals).
    depth_p = depth_b = depth_c = 0
    cur = 0
    i = 0
    n = len(s)
    while i < n:
        ch = s[i]
        if ch == "{":
            depth_c += 1
        elif ch == "}" and depth_c > 0:
            depth_c -= 1
            if depth_p == 0 and depth_b == 0 and depth_c == 0:
                cur = i + 1
        elif ch == "(":
            if depth_p == 0 and depth_b == 0 and depth_c == 0:
                prefix = s[cur:i].rstrip()
                if re.search(r"(?:\bJSON\.parse_string|\bstr_to_var|\.get_value|\.get)\s*$", prefix):
                    end_i = _find_matching(s, i, "(", ")")
                    tail = s[end_i + 1 :].lstrip() if end_i != -1 else ""
                    if not re.match(r"^as\s+[A-Za-z_]\w*\b", tail):
                        return True
            depth_p += 1
        elif ch == ")" and depth_p > 0:
            depth_p -= 1
            if depth_p == 0 and depth_b == 0 and depth_c == 0:
                cur = i + 1
        elif ch == "[":
            if depth_p == 0 and depth_b == 0 and depth_c == 0:
                prefix = s[cur:i]
                if (
                    prefix
                    and re.search(r"[A-Za-z0-9_\]\)]\s*$", prefix)
                    and not re.search(r"(?:^|[^A-Za-z0-9_])(?:in|and|or|not|if|else|return)\s*$", prefix)
                ):
                    inner = s[i + 1 :].lstrip()
                    if inner.startswith(("'", '"')):
                        end_i = _find_matching(s, i, "[", "]")
                        tail = s[end_i + 1 :].lstrip() if end_i != -1 else ""
                        if not re.match(r"^as\s+[A-Za-z_]\w*\b", tail):
                            return True
            depth_b += 1
        elif ch == "]" and depth_b > 0:
            depth_b -= 1
            if depth_p == 0 and depth_b == 0 and depth_c == 0:
                cur = i + 1
        i += 1
    return False


def _strip_gd_multiline_strings(lines: Sequence[str]) -> list[str]:
    """Blank out triple-quoted string contents across lines while preserving line numbers."""
    out: list[str] = []
    in_triple: str | None = None
    for raw in lines:
        buf: list[str] = []
        i = 0
        n = len(raw)
        in_single: str | None = None
        while i < n:
            if in_triple is not None:
                if raw.startswith(in_triple, i):
                    buf.append(in_triple)
                    in_triple = None
                    i += 3
                else:
                    i += 1
                continue
            ch = raw[i]
            if in_single is not None:
                buf.append(ch)
                if ch == "\\" and i + 1 < n:
                    buf.append(raw[i + 1])
                    i += 2
                    continue
                if ch == in_single:
                    in_single = None
                i += 1
                continue
            if ch == "#":
                buf.append(raw[i:])
                break
            if raw.startswith('"""', i) or raw.startswith("'''", i):
                q = raw[i : i + 3]
                buf.append(q)
                in_triple = q
                i += 3
                continue
            if ch in ('"', "'"):
                in_single = ch
                buf.append(ch)
                i += 1
                continue
            buf.append(ch)
            i += 1
        out.append("".join(buf))
    return out


def _bracket_balance_delta(clean_line: str) -> int:
    return (clean_line.count("(") + clean_line.count("[")) - (clean_line.count(")") + clean_line.count("]"))


def check_gd_variant_walrus(root: pathlib.Path) -> list[Violation]:
    scripts_dir = root / "client" / "scripts"
    if not scripts_dir.is_dir():
        return []
    violations: list[Violation] = []
    for path in _walk_files(scripts_dir, (".gd",)):
        text = _read_text(path)
        if ":=" not in text:
            continue
        rel = _rel_posix(path, root)
        raw_lines = text.splitlines()
        has_triple = ('"""' in text) or ("'''" in text)
        masked_lines = _strip_gd_multiline_strings(raw_lines) if has_triple else raw_lines
        i = 0
        n = len(masked_lines)
        while i < n:
            raw = raw_lines[i]
            lineno = i + 1
            joined = masked_lines[i]
            while joined.rstrip().endswith("\\") and i + 1 < n:
                i += 1
                joined = joined.rstrip()[:-1] + " " + masked_lines[i].lstrip()
            clean = _strip_gd_strings_and_comment(joined)
            if ":=" in clean:
                depth = _bracket_balance_delta(clean)
                while depth > 0 and i + 1 < n:
                    i += 1
                    next_clean = _strip_gd_strings_and_comment(masked_lines[i])
                    clean = clean + " " + next_clean.lstrip()
                    depth += _bracket_balance_delta(next_clean)
                rhs = clean.split(":=", 1)[1].strip()
                if _is_variant_walrus_rhs(rhs) and not _is_allowed(raw_lines, lineno, "gd_variant_walrus"):
                    violations.append(
                        Violation(
                            rule_id="gd_variant_walrus",
                            file=rel,
                            line=lineno,
                            snippet=_clip_snippet(raw),
                            message="Type inference (:=) on Variant-returning call/lookup",
                            replacement=REPLACEMENTS["gd_variant_walrus"],
                        )
                    )
            i += 1
    return violations


def check_gd_class_name(root: pathlib.Path) -> list[Violation]:
    scripts_dir = root / "client" / "scripts"
    if not scripts_dir.is_dir():
        return []
    violations: list[Violation] = []
    for path in _walk_files(scripts_dir, (".gd",)):
        text = _read_text(path)
        if "class_name" not in text:
            continue
        rel = _rel_posix(path, root)
        raw_lines = text.splitlines()
        has_triple = ('"""' in text) or ("'''" in text)
        masked_lines = _strip_gd_multiline_strings(raw_lines) if has_triple else raw_lines
        for lineno, (raw, masked) in enumerate(zip(raw_lines, masked_lines), 1):
            stripped = masked.strip()
            if not stripped or stripped.startswith("#"):
                continue
            if re.match(r"^class_name\b", stripped) and not _is_allowed(raw_lines, lineno, "gd_class_name"):
                violations.append(
                    Violation(
                        rule_id="gd_class_name",
                        file=rel,
                        line=lineno,
                        snippet=_clip_snippet(raw),
                        message="GDScript uses forbidden class_name declaration",
                        replacement=REPLACEMENTS["gd_class_name"],
                    )
                )
    return violations


_GD_WORKER_TASK_RE = re.compile(r"\bWorkerThreadPool\.add_(?:group_)?task\(|\bload_threaded_request\(")
_GD_WORKERS = "client/scripts/world/workers.gd"


def check_gd_worker_task(root: pathlib.Path) -> list[Violation]:
    """Work for Godot's worker threads goes through workers.gd: a task it doesn't know of can hang the quit."""
    violations: list[Violation] = []
    for path in _walk_files(root / "client" / "scripts", (".gd",)):
        text = _read_text(path)
        rel = _rel_posix(path, root)
        if rel == _GD_WORKERS or ("WorkerThreadPool.add_" not in text and "load_threaded_request" not in text):
            continue
        raw_lines = text.splitlines()
        for lineno, raw in enumerate(raw_lines, 1):
            if _GD_WORKER_TASK_RE.search(_strip_gd_strings_and_comment(raw)) and not _is_allowed(raw_lines, lineno, "gd_worker_task"):
                violations.append(
                    Violation(
                        rule_id="gd_worker_task",
                        file=rel,
                        line=lineno,
                        snippet=_clip_snippet(raw),
                        message="Work given to Godot's worker threads directly",
                        replacement=REPLACEMENTS["gd_worker_task"],
                    )
                )
    return violations


# ---------------------------------------------------------------------------
# Rule 3: junction_unsafe_delete
# ---------------------------------------------------------------------------

_PS_UNSAFE_REMOVE_RE = re.compile(r"\bRemove-Item\b.*\s-Recurse\b", re.IGNORECASE)
_RM_RF_RE = re.compile(r"\brm\s+-[a-zA-Z]*r[a-zA-Z]*f\b|\brm\s+-[a-zA-Z]*f[a-zA-Z]*r\b")
_ROBOCOPY_UNSAFE_RE = re.compile(r"\brobocopy\b.*/(?:MIR|MOVE)\b", re.IGNORECASE)
_DOC_WARNING_RE = re.compile(r"\b(?:never|do not|don't|avoid|unsafe|warning|forbidden)\b", re.IGNORECASE)


@functools.lru_cache(maxsize=None)
def _parse(text: str, rel: str) -> ast.Module:
    """The file's tree, read once for all rules (they only look at it)."""
    return ast.parse(text, filename=rel)


def _walk(node: ast.AST) -> list[ast.AST]:
    """ast.walk(node), kept with the node: several rules go over the same trees."""
    got = getattr(node, "_walked", None)
    if got is None:
        got = node._walked = list(ast.walk(node))
    return got


def _docstring_lines(tree: ast.AST) -> set[int]:
    lines: set[int] = set()
    for node in _walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            if node.body and isinstance(node.body[0], ast.Expr):
                val = node.body[0].value
                if isinstance(val, ast.Constant) and isinstance(val.value, str):
                    end = getattr(node.body[0], "end_lineno", node.body[0].lineno)
                    lines.update(range(node.body[0].lineno, end + 1))
    return lines


def _extract_cmd_tokens(node: ast.AST) -> list[str]:
    tokens: list[str] = []
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        tokens.append(node.value)
    elif isinstance(node, (ast.List, ast.Tuple)):
        for elt in node.elts:
            if isinstance(elt, ast.Constant) and isinstance(elt.value, str):
                tokens.append(elt.value)
    return tokens


def _walk_files(base: pathlib.Path, suffixes: tuple[str, ...]) -> list[pathlib.Path]:
    if not base.is_dir():
        return []
    found: list[pathlib.Path] = []
    skip_dirs = {"__pycache__", ".git", ".venv", ".godot", "node_modules"}
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in skip_dirs)
        for fname in sorted(filenames):
            if fname.endswith(suffixes):
                found.append(pathlib.Path(dirpath) / fname)
    return found


_JUNC_PREFILTER_RE = re.compile(r"remove-item|robocopy|\brm\b", re.IGNORECASE)


def check_junction_unsafe_delete(root: pathlib.Path) -> list[Violation]:
    files: list[pathlib.Path] = []
    files.extend(_walk_files(root / "tools", (".py", ".ps1")))
    files.extend(_walk_files(root / "server", (".ps1",)))
    files.extend(_walk_files(root / ".agents", (".py", ".ps1")))

    violations: list[Violation] = []
    for path in files:
        rel = _rel_posix(path, root)
        if rel in ("tools/safe_delete.py", "tools/rule_enforcer.py"):
            continue
        text = _read_text(path)
        if not _JUNC_PREFILTER_RE.search(text):
            continue
        lines = text.splitlines()
        if path.suffix == ".ps1":
            in_block_comment = False
            for lineno, raw in enumerate(lines, 1):
                s = raw.strip()
                if in_block_comment:
                    if "#>" in s:
                        in_block_comment = False
                    continue
                if s.startswith("<#"):
                    if "#>" not in s[2:]:
                        in_block_comment = True
                    continue
                code = s.split("#", 1)[0]
                if not code:
                    continue
                if re.match(r"^(?:Write-Host|Write-Output|Write-Warning|echo)\b", code, re.IGNORECASE) and _DOC_WARNING_RE.search(code):
                    continue
                hit = (
                    _PS_UNSAFE_REMOVE_RE.search(code)
                    or _RM_RF_RE.search(code)
                    or (_ROBOCOPY_UNSAFE_RE.search(code) and "/XJ" not in code.upper())
                )
                if hit and not _is_allowed(lines, lineno, "junction_unsafe_delete"):
                    violations.append(
                        Violation(
                            rule_id="junction_unsafe_delete",
                            file=rel,
                            line=lineno,
                            snippet=_clip_snippet(raw),
                            message="Unsafe recursive delete or robocopy without /XJ",
                            replacement=REPLACEMENTS["junction_unsafe_delete"],
                        )
                    )
        elif path.suffix == ".py":
            try:
                tree = _parse(text, rel)
            except SyntaxError:
                tree = None
            doc_lines = _docstring_lines(tree) if tree is not None else set()
            flagged_lines: set[int] = set()
            if tree is not None:
                scopes: list[ast.AST] = [tree]
                for node in _walk(tree):
                    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                        scopes.append(node)
                for func in scopes:
                    body = (
                        [n for n in tree.body if not isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))]
                        if func is tree
                        else list(getattr(func, "body", []))
                    )
                    var_cmds: dict[str, tuple[int, list[str]]] = {}
                    for stmt in body:
                        for sub in _walk(stmt):
                            if isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                                toks = _extract_cmd_tokens(sub.value)
                                if toks:
                                    var_cmds[sub.targets[0].id] = (sub.lineno, toks)
                                else:
                                    var_cmds.pop(sub.targets[0].id, None)
                            elif isinstance(sub, ast.Call):
                                cmd_arg = sub.args[0] if sub.args else next((kw.value for kw in sub.keywords if kw.arg == "args"), None)
                                if cmd_arg is None:
                                    continue
                                var_assign_line: int | None = None
                                if isinstance(cmd_arg, ast.Name) and cmd_arg.id in var_cmds:
                                    var_assign_line, cmd_strs = var_cmds[cmd_arg.id]
                                    cmd_strs = list(cmd_strs)
                                else:
                                    cmd_strs = _extract_cmd_tokens(cmd_arg)
                                if not cmd_strs:
                                    continue
                                joined = " ".join(cmd_strs)
                                upper_tokens = {t.upper() for t in cmd_strs}
                                is_robocopy_unsafe = (
                                    any(t.lower() == "robocopy" for t in cmd_strs)
                                    and bool(upper_tokens & {"/MIR", "/MOVE"})
                                    and "/XJ" not in upper_tokens
                                ) or (bool(_ROBOCOPY_UNSAFE_RE.search(joined)) and "/XJ" not in joined.upper())
                                is_rm_rf = (
                                    any(t.lower() == "rm" for t in cmd_strs)
                                    and any(re.match(r"^-(?:[a-zA-Z]*r[a-zA-Z]*f|[a-zA-Z]*f[a-zA-Z]*r)$", t) for t in cmd_strs)
                                ) or bool(_RM_RF_RE.search(joined))
                                is_ps_remove = bool(_PS_UNSAFE_REMOVE_RE.search(joined))
                                if (is_robocopy_unsafe or is_rm_rf or is_ps_remove) and sub.lineno not in doc_lines:
                                    if not _is_allowed(lines, sub.lineno, "junction_unsafe_delete"):
                                        flagged_lines.add(sub.lineno)
                                        if var_assign_line is not None:
                                            flagged_lines.add(var_assign_line)
                                        violations.append(
                                            Violation(
                                                rule_id="junction_unsafe_delete",
                                                file=rel,
                                                line=sub.lineno,
                                                snippet=_clip_snippet(lines[sub.lineno - 1]),
                                                message="Unsafe recursive delete or robocopy without /XJ",
                                                replacement=REPLACEMENTS["junction_unsafe_delete"],
                                            )
                                        )
            # Fallback line scan for inline shell strings not in docstrings/comments/warning prose/test fixtures.
            if _is_test_file(rel):
                continue
            for lineno, raw in enumerate(lines, 1):
                if lineno in doc_lines or lineno in flagged_lines:
                    continue
                s = raw.strip()
                if s.startswith("#"):
                    continue
                code_only = s.split("#", 1)[0]
                if not code_only:
                    continue
                if re.match(r"^(?:print|logger\.|warnings\.)", code_only) and _DOC_WARNING_RE.search(code_only):
                    continue
                if (
                    _PS_UNSAFE_REMOVE_RE.search(code_only)
                    or _RM_RF_RE.search(code_only)
                    or (_ROBOCOPY_UNSAFE_RE.search(code_only) and "/XJ" not in code_only.upper())
                ):
                    if "robocopy" in code_only.lower() and "/xj" in code_only.lower():
                        continue
                    if not _is_allowed(lines, lineno, "junction_unsafe_delete"):
                        violations.append(
                            Violation(
                                rule_id="junction_unsafe_delete",
                                file=rel,
                                line=lineno,
                                snippet=_clip_snippet(raw),
                                message="Unsafe recursive delete or robocopy without /XJ",
                                replacement=REPLACEMENTS["junction_unsafe_delete"],
                            )
                        )
    return violations


# ---------------------------------------------------------------------------
# Rule 4: status_dates
# ---------------------------------------------------------------------------

_MONTHS = (
    r"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|"
    r"Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"
)
_COMBINED_DATE_RE = re.compile(
    rf"\b20\d\d-\d\d-\d\d\b|\b\d{{1,2}}\s+{_MONTHS}\b|\b{_MONTHS}\s+\d{{1,2}},?\s+20\d\d\b"
)
_ALLOWED_JSON_ISO_RE = re.compile(
    r'"(?:updated|updated_at|started|ended)"\s*:\s*"20\d\d-\d\d-\d\d(?:T[^"]*)?"'
)


def check_status_dates(root: pathlib.Path) -> list[Violation]:
    targets: list[pathlib.Path] = []
    for rel in (
        "STATUS.md",
        "PROGRESS.md",
        "docs/progress/done.md",
        "docs/SESSION-LOG.md",
        "docs/tracker/roadmap.json",
        "docs/tracker/models.json",
    ):
        p = root / rel
        if p.is_file():
            targets.append(p)
    decisions_dir = root / "docs" / "decisions"
    if decisions_dir.is_dir():
        targets.extend(sorted(decisions_dir.glob("*.md")))

    violations: list[Violation] = []
    for path in targets:
        rel = _rel_posix(path, root)
        lines = _read_text(path).splitlines()
        in_fence: str | None = None
        is_json = path.suffix == ".json"
        for lineno, raw in enumerate(lines, 1):
            stripped = raw.strip()
            if not is_json:
                if in_fence is not None:
                    if stripped.startswith(in_fence):
                        in_fence = None
                    continue
                if stripped.startswith(("```", "~~~")):
                    in_fence = stripped[:3]
                    continue
            scan_line = _ALLOWED_JSON_ISO_RE.sub("", raw) if is_json else raw
            if _COMBINED_DATE_RE.search(scan_line):
                if not _is_allowed(lines, lineno, "status_dates"):
                    violations.append(
                        Violation(
                            rule_id="status_dates",
                            file=rel,
                            line=lineno,
                            snippet=_clip_snippet(raw),
                            message="Calendar date found in tracked progress/decision file",
                            replacement=REPLACEMENTS["status_dates"],
                        )
                    )
    return violations


# ---------------------------------------------------------------------------
# Rule 5: switch_taxonomy
# ---------------------------------------------------------------------------

def check_switch_taxonomy(root: pathlib.Path) -> list[Violation]:
    switches_path = root / "client" / "scripts" / "switches.gd"
    if not switches_path.is_file():
        return []
    lines = _read_text(switches_path).splitlines()
    text = "\n".join(lines)
    m = re.search(r"const\s+REGISTRY\s*:\s*Dictionary\s*=\s*\{(.*?)\n\}", text, re.S)
    if not m:
        return []

    reg_start_line = text[: m.start(1)].count("\n") + 1
    reg_lines = m.group(1).splitlines()

    doc_parts: list[str] = []
    for doc_rel in ("docs/SWITCHES.md", "docs/RUNNING.md"):
        dp = root / doc_rel
        if dp.is_file():
            doc_parts.append(_read_text(dp))
    doc_text = "\n".join(doc_parts)
    documented_flags = frozenset(re.findall(r"(?<![a-z0-9-])(--[a-z0-9-]+)(?![a-z0-9-])", doc_text))

    rel = "client/scripts/switches.gd"
    violations: list[Violation] = []
    for offset, raw in enumerate(reg_lines):
        lineno = reg_start_line + offset
        fm = re.search(r'"(--[a-z0-9-]+)"\s*:', raw)
        if not fm:
            continue
        flag = fm.group(1)
        if flag not in documented_flags:
            if not _is_allowed(lines, lineno, "switch_taxonomy"):
                violations.append(
                    Violation(
                        rule_id="switch_taxonomy",
                        file=rel,
                        line=lineno,
                        snippet=_clip_snippet(raw),
                        message=f"Switch {flag} in REGISTRY is not documented in docs/SWITCHES.md or docs/RUNNING.md",
                        replacement=REPLACEMENTS["switch_taxonomy"],
                    )
                )
    return violations


# ---------------------------------------------------------------------------
# Rule 6: mod_lua_global
# ---------------------------------------------------------------------------

_LUA_GLOBAL_RE = re.compile(r"(?<![.\w])global\s*(?:\.|\[)")


def _strip_lua_comments_and_strings(text: str) -> list[str]:
    """Return per-line code with Lua strings and `--` / `--[[...]]` comments blanked."""
    out_lines: list[str] = []
    cur: list[str] = []
    i = 0
    n = len(text)

    def _long_bracket_eqs(pos: int) -> int | None:
        if pos >= n or text[pos] != "[":
            return None
        j = pos + 1
        while j < n and text[j] == "=":
            j += 1
        if j < n and text[j] == "[":
            return j - pos - 1
        return None

    while i < n:
        ch = text[i]
        if ch == "\n":
            out_lines.append("".join(cur))
            cur = []
            i += 1
            continue
        # Lua comments
        if ch == "-" and i + 1 < n and text[i + 1] == "-":
            eqs = _long_bracket_eqs(i + 2)
            if eqs is not None:
                close = "]" + ("=" * eqs) + "]"
                i += 4 + eqs
                while i < n and not text.startswith(close, i):
                    if text[i] == "\n":
                        out_lines.append("".join(cur))
                        cur = []
                    i += 1
                i += len(close)
                continue
            # Single-line comment
            while i < n and text[i] != "\n":
                i += 1
            continue
        # Lua long string [[...]] / [=[...]=]
        if ch == "[":
            eqs = _long_bracket_eqs(i)
            if eqs is not None:
                close = "]" + ("=" * eqs) + "]"
                i += 2 + eqs
                while i < n and not text.startswith(close, i):
                    if text[i] == "\n":
                        out_lines.append("".join(cur))
                        cur = []
                    i += 1
                i += len(close)
                cur.append('""')
                continue
        # Quoted strings
        if ch in ('"', "'"):
            q = ch
            i += 1
            while i < n:
                c2 = text[i]
                if c2 == "\\" and i + 1 < n:
                    i += 2
                    continue
                if c2 == "\n":
                    out_lines.append("".join(cur))
                    cur = []
                    i += 1
                    break
                if c2 == q:
                    i += 1
                    break
                i += 1
            cur.append(q + q)
            continue
        cur.append(ch)
        i += 1
    out_lines.append("".join(cur))
    return out_lines


def check_mod_lua_global(root: pathlib.Path) -> list[Violation]:
    mod_dir = root / "mod" / "factorio-3d-bridge"
    if not mod_dir.is_dir():
        return []
    violations: list[Violation] = []
    for path in _walk_files(mod_dir, (".lua",)):
        raw_text = _read_text(path)
        if "global" not in raw_text:
            continue
        rel = _rel_posix(path, root)
        raw_lines = raw_text.splitlines()
        code_lines = _strip_lua_comments_and_strings(raw_text)
        for lineno, code in enumerate(code_lines, 1):
            if _LUA_GLOBAL_RE.search(code):
                if not _is_allowed(raw_lines, lineno, "mod_lua_global"):
                    raw_line = raw_lines[lineno - 1] if lineno - 1 < len(raw_lines) else code
                    violations.append(
                        Violation(
                            rule_id="mod_lua_global",
                            file=rel,
                            line=lineno,
                            snippet=_clip_snippet(raw_line),
                            message="Factorio 1.1 `global` reference instead of Factorio 2.1 `storage`",
                            replacement=REPLACEMENTS["mod_lua_global"],
                        )
                    )
    return violations


# ---------------------------------------------------------------------------
# Rule: mod_module_lookup
# ---------------------------------------------------------------------------

# Factorio keeps a mod's files in package.loaded as "__<mod>__/scripts/<name>.lua", the test stand-in as
# "scripts.<name>": a look-up there works in every test and finds nothing in the game.
_LUA_LOADED_RE = re.compile(r"(?<![.\w])package\s*(?:\.\s*loaded\b|\[)")


def check_mod_module_lookup(root: pathlib.Path) -> list[Violation]:
    mod_dir = root / "mod" / "factorio-3d-bridge"
    if not mod_dir.is_dir():
        return []
    violations: list[Violation] = []
    for path in _walk_files(mod_dir, (".lua",)):
        raw_text = _read_text(path)
        if "package" not in raw_text:
            continue
        raw_lines = raw_text.splitlines()
        for lineno, code in enumerate(_strip_lua_comments_and_strings(raw_text), 1):
            if _LUA_LOADED_RE.search(code) and not _is_allowed(raw_lines, lineno, "mod_module_lookup"):
                raw_line = raw_lines[lineno - 1] if lineno - 1 < len(raw_lines) else code
                violations.append(
                    Violation(
                        rule_id="mod_module_lookup",
                        file=_rel_posix(path, root),
                        line=lineno,
                        snippet=_clip_snippet(raw_line),
                        message="Module looked up in package.loaded: found in the tests, nil in Factorio",
                        replacement=REPLACEMENTS["mod_module_lookup"],
                    )
                )
    return violations


# ---------------------------------------------------------------------------
# Rule 7: godot_log_isolation
# ---------------------------------------------------------------------------

def _ast_contains_str(node: ast.AST, target: str) -> bool:
    for child in _walk(node):
        if isinstance(child, ast.Constant) and isinstance(child.value, str):
            if child.value == target or target in child.value.split():
                return True
    return False


def _ast_strings(node: ast.AST) -> list[str]:
    out: list[str] = []
    for child in _walk(node):
        if isinstance(child, ast.Constant) and isinstance(child.value, str):
            out.append(child.value)
    return out


def _ast_call_names(node: ast.AST) -> list[str]:
    names: list[str] = []
    for child in _walk(node):
        if isinstance(child, ast.Call):
            if isinstance(child.func, ast.Name):
                names.append(child.func.id)
            elif isinstance(child.func, ast.Attribute):
                names.append(child.func.attr)
        elif isinstance(child, ast.Name):
            names.append(child.id)
        elif isinstance(child, ast.Attribute):
            names.append(child.attr)
    return names


def _looks_like_godot_cmd(node: ast.AST) -> bool:
    if not _ast_contains_str(node, "--headless"):
        return False
    strs = _ast_strings(node)
    names = [n.lower() for n in _ast_call_names(node)]
    if any("godot" in n for n in names):
        return True
    if any("godot" in s.lower() for s in strs):
        return True
    if any(s in ("--path", "--import", "--export-release", "--export-pack") or s.startswith("res://") for s in strs):
        return True
    return False


def _has_audio_and_log(nodes: Sequence[ast.AST]) -> tuple[bool, bool]:
    strs: list[str] = []
    names: list[str] = []
    for node in nodes:
        strs.extend(_ast_strings(node))
        names.extend(n.lower() for n in _ast_call_names(node))

    has_audio = "--audio-driver=Dummy" in strs or (
        "--audio-driver" in strs and "Dummy" in strs
    ) or any("audio" in n and "arg" in n for n in names)

    pre_sep_strs = strs
    if "--" in strs:
        sep_idx = strs.index("--")
        pre_sep_strs = strs[:sep_idx]

    has_log = (
        "--log-file" in pre_sep_strs
        or any(s.startswith("--log-file=") for s in pre_sep_strs)
        or any("godot_log" in n or "log_args" in n for n in names)
    )
    return has_audio, has_log


def _is_test_file(rel: str) -> bool:
    name = rel.rsplit("/", 1)[-1]
    return name.startswith("test_")


def _is_non_command_container(node: ast.AST) -> bool:
    if isinstance(node, (ast.Set, ast.Dict, ast.SetComp, ast.DictComp)):
        return True
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id in ("set", "frozenset", "dict"):
        return True
    return False


def check_godot_log_isolation(root: pathlib.Path) -> list[Violation]:
    tools_dir = root / "tools"
    if not tools_dir.is_dir():
        return []
    violations: list[Violation] = []

    for path in _walk_files(tools_dir, (".py",)):
        rel = _rel_posix(path, root)
        if rel == "tools/rule_enforcer.py" or rel.startswith("tools/test_") or _is_test_file(rel):
            continue
        text = _read_text(path)
        if "--headless" not in text:
            continue
        lines = text.splitlines()
        try:
            tree = _parse(text, rel)
        except SyntaxError:
            continue
        doc_lines = _docstring_lines(tree)
        flagged_lines: set[int] = set()

        # Analyze each function/module scope so incremental `cmd = [godot]; cmd.append("--headless"); cmd += ...`
        # builders are evaluated together rather than per-fragment.
        scopes: list[ast.AST] = [tree]
        for node in _walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                scopes.append(node)

        # Track variable assignments per function scope to check incremental command building.
        for func in scopes:
            if func is tree:
                body = [n for n in tree.body if not isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))]
            else:
                body = list(getattr(func, "body", []))
            # Split assignments into independent generations so `c = [unsafe]; run(c); c = [safe]`
            # never merges the later safe assignment back onto the unsafe one.
            var_gens: dict[str, list[tuple[int | None, list[ast.AST]]]] = collections.defaultdict(list)
            for stmt in body:
                for sub in _walk(stmt):
                    if isinstance(sub, ast.Assign) and len(sub.targets) == 1 and isinstance(sub.targets[0], ast.Name):
                        if _is_non_command_container(sub.value):
                            continue
                        vname = sub.targets[0].id
                        first_hl = sub.lineno if _ast_contains_str(sub.value, "--headless") else None
                        var_gens[vname].append((first_hl, [sub.value]))
                    elif isinstance(sub, ast.AugAssign) and isinstance(sub.target, ast.Name):
                        vname = sub.target.id
                        if not var_gens[vname]:
                            var_gens[vname].append((None, []))
                        hl, nodes_list = var_gens[vname][-1]
                        nodes_list.append(sub.value)
                        if hl is None and _ast_contains_str(sub.value, "--headless"):
                            var_gens[vname][-1] = (sub.lineno, nodes_list)
                    elif isinstance(sub, ast.Expr) and isinstance(sub.value, ast.Call):
                        c = sub.value
                        if (
                            isinstance(c.func, ast.Attribute)
                            and isinstance(c.func.value, ast.Name)
                            and c.func.attr in ("append", "extend")
                        ):
                            vname = c.func.value.id
                            if not var_gens[vname]:
                                var_gens[vname].append((None, []))
                            hl, nodes_list = var_gens[vname][-1]
                            nodes_list.extend(c.args)
                            if hl is None and any(_ast_contains_str(a, "--headless") for a in c.args):
                                var_gens[vname][-1] = (c.lineno, nodes_list)

            for vname, gens in var_gens.items():
                for first_hl, nodes in gens:
                    if first_hl is None:
                        continue
                    if not any(_looks_like_godot_cmd(n) for n in nodes):
                        combined = ast.Tuple(elts=list(nodes), ctx=ast.Load())
                        if not _looks_like_godot_cmd(combined):
                            continue
                    has_audio, has_log = _has_audio_and_log(nodes)
                    if not (has_audio and has_log):
                        ln = first_hl
                        if ln not in doc_lines and ln not in flagged_lines and not _is_allowed(lines, ln, "godot_log_isolation"):
                            flagged_lines.add(ln)
                            missing = []
                            if not has_audio:
                                missing.append("--audio-driver Dummy")
                            if not has_log:
                                missing.append("--log-file")
                            violations.append(
                                Violation(
                                    rule_id="godot_log_isolation",
                                    file=rel,
                                    line=ln,
                                    snippet=_clip_snippet(lines[ln - 1]),
                                    message=f"Headless Godot command missing {', '.join(missing)}",
                                    replacement=REPLACEMENTS["godot_log_isolation"],
                                )
                            )

            # Also check direct subprocess.* calls with positional or keyword args=[...] commands
            for stmt in body:
                for sub in _walk(stmt):
                    if not isinstance(sub, ast.Call):
                        continue
                    fname = ""
                    if isinstance(sub.func, ast.Attribute):
                        fname = sub.func.attr
                    elif isinstance(sub.func, ast.Name):
                        fname = sub.func.id
                    if fname not in ("run", "Popen", "check_call", "check_output", "call", "system"):
                        continue
                    cmd_arg = sub.args[0] if sub.args else next((kw.value for kw in sub.keywords if kw.arg == "args"), None)
                    if cmd_arg is None:
                        continue
                    if isinstance(cmd_arg, ast.Name) and cmd_arg.id in var_gens:
                        continue  # already evaluated via var_gens above
                    if _looks_like_godot_cmd(cmd_arg):
                        has_audio, has_log = _has_audio_and_log([cmd_arg])
                        if not (has_audio and has_log):
                            ln = sub.lineno
                            if ln not in doc_lines and ln not in flagged_lines and not _is_allowed(lines, ln, "godot_log_isolation"):
                                flagged_lines.add(ln)
                                missing = []
                                if not has_audio:
                                    missing.append("--audio-driver Dummy")
                                if not has_log:
                                    missing.append("--log-file")
                                violations.append(
                                    Violation(
                                        rule_id="godot_log_isolation",
                                        file=rel,
                                        line=ln,
                                        snippet=_clip_snippet(lines[ln - 1]),
                                        message=f"Headless Godot command missing {', '.join(missing)}",
                                        replacement=REPLACEMENTS["godot_log_isolation"],
                                    )
                                )
    return violations


RULE_CHECKS: dict[str, Callable[[pathlib.Path], list[Violation]]] = {
    "gd_variant_walrus": check_gd_variant_walrus,
    "gd_class_name": check_gd_class_name,
    "gd_worker_task": check_gd_worker_task,
    "junction_unsafe_delete": check_junction_unsafe_delete,
    "status_dates": check_status_dates,
    "switch_taxonomy": check_switch_taxonomy,
    "mod_lua_global": check_mod_lua_global,
    "mod_module_lookup": check_mod_module_lookup,
    "godot_log_isolation": check_godot_log_isolation,
}


# ---------------------------------------------------------------------------
# Engine, Baseline, and Git Revision Comparison
# ---------------------------------------------------------------------------

def run_rules(root: pathlib.Path, rules: Sequence[str] | None = None) -> list[Violation]:
    selected = list(rules) if rules is not None else list(ALL_RULES)
    for r in selected:
        if r not in RULE_CHECKS:
            raise ValueError(f"Unknown rule_id: {r}")
    results: list[Violation] = []
    for r in selected:
        results.extend(RULE_CHECKS[r](root))
    results.sort(key=lambda v: (v.rule_id, v.file, v.line, v.snippet))
    return results


def counts_by_rule(violations: Iterable[Violation], rules: Sequence[str] = ALL_RULES) -> dict[str, int]:
    counts = {r: 0 for r in rules}
    for v in violations:
        counts[v.rule_id] = counts.get(v.rule_id, 0) + 1
    return counts


def diff_against_baseline(
    current: Sequence[Violation], baseline_items: Sequence[tuple[str, str, str]]
) -> tuple[list[Violation], list[Violation]]:
    """Return (new_violations, suppressed_violations) using count-aware normalized key matching."""
    remaining = collections.Counter(baseline_items)
    new_v: list[Violation] = []
    suppressed: list[Violation] = []
    for v in current:
        k = v.normalized_key()
        if remaining[k] > 0:
            remaining[k] -= 1
            suppressed.append(v)
        else:
            new_v.append(v)
    return new_v, suppressed


def load_baseline(path: pathlib.Path) -> list[tuple[str, str, str]]:
    if not path.is_file():
        raise ValueError(f"Baseline file does not exist: {path}")
    try:
        data = json.loads(_read_text(path))
    except json.JSONDecodeError as exc:
        raise ValueError(f"Malformed baseline JSON in {path}: {exc}") from exc
    if isinstance(data, dict):
        if "violations" not in data or not isinstance(data["violations"], list):
            raise ValueError(f"Malformed baseline schema in {path}: missing 'violations' list")
        items = data["violations"]
    elif isinstance(data, list):
        items = data
    else:
        raise ValueError(f"Malformed baseline schema in {path}: expected JSON object or list")

    keys: list[tuple[str, str, str]] = []
    for idx, item in enumerate(items):
        if not isinstance(item, dict) or not all(isinstance(item.get(k), str) for k in ("rule_id", "file", "snippet")):
            raise ValueError(f"Malformed baseline entry #{idx} in {path}")
        keys.append((item["rule_id"], item["file"], " ".join(item["snippet"].split())))
    return keys


def write_baseline(path: pathlib.Path, violations: Sequence[Violation], rules: Sequence[str]) -> None:
    payload = {
        "schema_version": BASELINE_SCHEMA_VERSION,
        "rules": list(rules),
        "total_violations": len(violations),
        "counts_by_rule": counts_by_rule(violations, rules),
        "violations": [v.to_dict() for v in violations],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _extract_git_rev_violations(repo_root: pathlib.Path, rev: str, rules: Sequence[str]) -> list[Violation]:
    top = subprocess.run(
        ["git", "ls-tree", "--name-only", rev],
        cwd=repo_root,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if top.returncode != 0:
        raise ValueError(f"Invalid git revision '{rev}': {top.stderr.strip()}")

    want_entries = {"STATUS.md", "docs", "mod", "tools", "server", ".agents"}
    archive_paths: list[str] = []
    for entry in top.stdout.splitlines():
        if entry == "client":
            sub = subprocess.run(
                ["git", "ls-tree", "--name-only", f"{rev}:client"],
                cwd=repo_root,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            if sub.returncode == 0 and "scripts" in sub.stdout.splitlines():
                archive_paths.append("client/scripts")
        elif entry in want_entries:
            archive_paths.append(entry)

    if not archive_paths:
        return []

    proc = subprocess.run(
        ["git", "archive", "--format=tar", rev, *archive_paths],
        cwd=repo_root,
        capture_output=True,
    )
    if proc.returncode != 0:
        raise ValueError(f"git archive failed for '{rev}': {proc.stderr.decode('utf-8', 'replace').strip()}")

    with tempfile.TemporaryDirectory(prefix="zenith-enforcer-rev-") as tmp:
        tmp_path = pathlib.Path(tmp)
        with tarfile.open(fileobj=io.BytesIO(proc.stdout), mode="r:*") as tf:
            tf.extractall(tmp_path, filter="data")
        return run_rules(tmp_path, rules)


def _parse_rules_arg(raw: str | None) -> list[str]:
    if not raw:
        return list(ALL_RULES)
    rules = [part.strip() for part in raw.split(",") if part.strip()]
    if not rules:
        raise ValueError("--rules must name at least one rule")
    unknown = [r for r in rules if r not in RULE_CHECKS]
    if unknown:
        raise ValueError(f"Unknown rule(s): {', '.join(unknown)}. Valid: {', '.join(ALL_RULES)}")
    return rules


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Zenith mechanical rule enforcer")
    parser.add_argument("--root", type=pathlib.Path, default=REPO_ROOT, help="Repository root to inspect")
    parser.add_argument("--rules", type=str, default=None, help="Comma-separated rule IDs to run")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    parser.add_argument("--write-baseline", type=pathlib.Path, default=None, help="Write baseline JSON and exit 0")
    parser.add_argument("--baseline", type=pathlib.Path, default=None, help="Fail only on violations not in baseline")
    parser.add_argument("--compare-rev", type=str, default=None, help="Compare against git revision; fail on net-new")
    parser.add_argument("--strict", action="store_true", help="Fail on any violation, even if baselined")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    if not root.is_dir():
        print(f"error: --root is not an existing directory: {args.root}", file=sys.stderr)
        return 2

    try:
        selected_rules = _parse_rules_arg(args.rules)
        all_violations = run_rules(root, selected_rules)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    if args.write_baseline is not None:
        try:
            write_baseline(args.write_baseline, all_violations, selected_rules)
        except OSError as exc:
            print(f"error: failed writing baseline {args.write_baseline}: {exc}", file=sys.stderr)
            return 2
        if args.json:
            print(json.dumps({
                "wrote_baseline": str(args.write_baseline),
                "total_violations": len(all_violations),
                "counts_by_rule": counts_by_rule(all_violations, selected_rules),
            }, indent=2))
        else:
            print(f"Wrote {len(all_violations)} baseline violations to {args.write_baseline}")
        return 0

    baseline_mode = args.baseline is not None or args.compare_rev is not None
    suppressed: list[Violation] = []
    active_violations: list[Violation] = list(all_violations)

    if args.baseline is not None and args.compare_rev is not None:
        print("error: use either --baseline or --compare-rev, not both", file=sys.stderr)
        return 2

    if args.baseline is not None:
        try:
            base_keys = load_baseline(args.baseline)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        active_violations, suppressed = diff_against_baseline(all_violations, base_keys)
    elif args.compare_rev is not None:
        try:
            rev_violations = _extract_git_rev_violations(root, args.compare_rev, selected_rules)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        base_keys = [v.normalized_key() for v in rev_violations]
        active_violations, suppressed = diff_against_baseline(all_violations, base_keys)

    failing = all_violations if args.strict else active_violations

    if args.json:
        payload = {
            "root": str(root),
            "rules": selected_rules,
            "strict": args.strict,
            "baseline_mode": baseline_mode,
            "total_violations": len(all_violations),
            "new_violations": len(active_violations),
            "suppressed_by_baseline": len(suppressed),
            "counts_by_rule": counts_by_rule(failing, selected_rules),
            "all_counts_by_rule": counts_by_rule(all_violations, selected_rules),
            "violations": [v.to_dict() for v in failing],
        }
        print(json.dumps(payload, indent=2))
    else:
        print(
            f"rule_enforcer: {len(failing)} failing "
            f"(total={len(all_violations)}, baselined={len(suppressed)})"
        )
        for v in failing:
            print(f"  [{v.rule_id}] {v.file}:{v.line}: {v.message}")
            print(f"    snippet: {v.snippet}")
            print(f"    fix:     {v.replacement}")

    return 1 if failing else 0


if __name__ == "__main__":
    raise SystemExit(main())
