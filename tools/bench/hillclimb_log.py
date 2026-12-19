#!/usr/bin/env python3
"""hillclimb_log.py: Persistent, git-ignored experiment decision logs for Zenith hillclimbing.

Schema (TSV, append-only):
    id  ts_utc  phase  hypothesis  change  harness_sha  before  after  delta  errors  work_done  tests  verdict  note

Subcommands:
    init       Create a new TSV decision log in art-src/experiments/<slug>.tsv
    append     Sanitize & append an experiment record
    summary    Compute kept vs reverted counts, total delta, and plateau check
    export-md  Export a dateless markdown table & summary ready for docs/decisions/
"""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import math
import pathlib
import re
import subprocess
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
DEFAULT_EXPERIMENTS_DIR = ROOT / "art-src" / "experiments"

COLUMNS = (
    "id",
    "ts_utc",
    "phase",
    "hypothesis",
    "change",
    "harness_sha",
    "before",
    "after",
    "delta",
    "errors",
    "work_done",
    "tests",
    "verdict",
    "note",
)

NUMERIC_COLUMNS = frozenset({"id", "before", "after", "delta", "errors", "work_done"})
KEPT_VERDICTS = frozenset({"KEEP", "KEPT", "PASS"})
REVERTED_VERDICTS = frozenset({"REVERT", "REVERTED", "FAIL", "INVALID", "NO_MEASURABLE_DIFF", "HARNESS_MODIFIED"})

_NUMBER_RE = re.compile(r"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$")
_FORMULA_PREFIXES = ("=", "+", "-", "@")
_SLUG_RE = re.compile(r"^[A-Za-z0-9._-]+$")
_ISO_DATE_RE = re.compile(r"\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?Z?)?\b")


def sanitize_cell(value: Any, *, numeric: bool = False) -> str:
    """Strip tabs/newlines and neutralize spreadsheet formula prefixes (=, +, -, @)."""
    if value is None:
        return ""
    text = str(value).replace("\t", " ").replace("\r", " ").replace("\n", " ").strip()
    if numeric and _NUMBER_RE.match(text):
        try:
            if math.isfinite(float(text)):
                return text
        except ValueError:
            pass
    if text and (text[0] in _FORMULA_PREFIXES or text.lstrip()[0] in _FORMULA_PREFIXES):
        return "'" + text
    return text


def resolve_log_path(slug: str, log_path: str) -> pathlib.Path:
    if log_path:
        return pathlib.Path(log_path)
    if not slug:
        raise ValueError("Provide either --slug <name> or --log <path>")
    if not _SLUG_RE.match(slug) or slug in (".", ".."):
        raise ValueError(f"Invalid experiment slug: {slug!r}")
    return DEFAULT_EXPERIMENTS_DIR / f"{slug}.tsv"


def _find_git_root(path: pathlib.Path) -> pathlib.Path | None:
    cur = path.resolve()
    while not cur.exists():
        parent = cur.parent
        if parent == cur:
            return None
        cur = parent
    if cur.is_file():
        cur = cur.parent
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            cwd=cur,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return pathlib.Path(proc.stdout.strip()).resolve()
    except (OSError, subprocess.SubprocessError):
        pass
    return None


def ensure_safe_write_path(target: pathlib.Path, *, allow_path: bool = False) -> None:
    """Refuse writing inside tracked/unignored git paths unless --allow-path is set."""
    if allow_path:
        return
    resolved = target.resolve()
    git_root = _find_git_root(resolved)
    if git_root is None:
        return
    try:
        rel = resolved.relative_to(git_root)
    except ValueError:
        return

    rel_posix = rel.as_posix()
    if rel_posix == ".git" or rel_posix.startswith(".git/"):
        raise ValueError(f"Refusing to write inside .git directory: {target}")

    try:
        tracked = subprocess.run(
            ["git", "ls-files", "--error-unmatch", rel_posix],
            cwd=git_root,
            capture_output=True,
            text=True,
            timeout=5,
        )
        if tracked.returncode == 0:
            raise ValueError(
                f"Refusing to write inside tracked git path '{rel_posix}'. "
                "Use art-src/experiments/<slug>.tsv or pass --allow-path explicitly."
            )
        ignored = subprocess.run(
            ["git", "check-ignore", "-q", rel_posix],
            cwd=git_root,
            capture_output=True,
            text=True,
            timeout=5,
        )
        if ignored.returncode != 0:
            raise ValueError(
                f"Refusing to write inside non-ignored git path '{rel_posix}'. "
                "Use art-src/experiments/<slug>.tsv or pass --allow-path explicitly."
            )
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"Unable to verify git ignore safety for {target}: {exc}") from exc


def init_log(target: pathlib.Path, *, force: bool = False, allow_path: bool = False) -> dict[str, Any]:
    ensure_safe_write_path(target, allow_path=allow_path)
    if target.exists() and not force:
        raise ValueError(f"Decision log already exists (pass --force to overwrite): {target}")
    target.parent.mkdir(parents=True, exist_ok=True)
    header = "\t".join(COLUMNS) + "\n"
    target.write_text(header, encoding="utf-8")
    return {"path": str(target), "columns": list(COLUMNS), "initialized": True}


def read_rows(target: pathlib.Path) -> list[dict[str, str]]:
    if not target.is_file():
        raise ValueError(f"Decision log not found: {target}")
    text = target.read_text(encoding="utf-8")
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if not lines:
        raise ValueError(f"Decision log is empty (missing header): {target}")
    reader = csv.reader(lines, delimiter="\t", quoting=csv.QUOTE_NONE)
    header = next(reader)
    if tuple(header) != COLUMNS:
        raise ValueError(f"Unexpected TSV header in {target}: {header!r}")
    rows: list[dict[str, str]] = []
    for row_num, vals in enumerate(reader, start=2):
        if len(vals) != len(COLUMNS):
            raise ValueError(f"Malformed TSV row {row_num} in {target}: expected {len(COLUMNS)} columns, got {len(vals)}")
        rows.append(dict(zip(COLUMNS, vals)))
    return rows


def append_row(
    target: pathlib.Path,
    *,
    phase: str,
    hypothesis: str,
    change: str,
    harness_sha: str,
    before: str,
    after: str,
    delta: str | None,
    errors: str,
    work_done: str,
    tests: str,
    verdict: str,
    note: str,
    allow_path: bool = False,
    ts_utc: str | None = None,
) -> dict[str, Any]:
    ensure_safe_write_path(target, allow_path=allow_path)
    existing = read_rows(target)
    next_id = 1
    for r in existing:
        try:
            next_id = max(next_id, int(r["id"]) + 1)
        except ValueError:
            next_id = len(existing) + 1

    if delta is None or delta == "":
        try:
            b_num = float(before)
            a_num = float(after)
            if math.isfinite(b_num) and math.isfinite(a_num):
                delta_str = f"{a_num - b_num:.6g}"
            else:
                delta_str = ""
        except ValueError:
            delta_str = ""
    else:
        delta_str = str(delta)

    stamp = ts_utc or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    raw_record = {
        "id": str(next_id),
        "ts_utc": stamp,
        "phase": phase,
        "hypothesis": hypothesis,
        "change": change,
        "harness_sha": harness_sha,
        "before": before,
        "after": after,
        "delta": delta_str,
        "errors": errors,
        "work_done": work_done,
        "tests": tests,
        "verdict": verdict.strip().upper(),
        "note": note,
    }
    sanitized = {
        col: sanitize_cell(raw_record[col], numeric=(col in NUMERIC_COLUMNS))
        for col in COLUMNS
    }
    line = "\t".join(sanitized[col] for col in COLUMNS) + "\n"
    with target.open("a", encoding="utf-8", newline="\n") as f:
        f.write(line)
    return sanitized


def _try_float(val: str) -> float | None:
    try:
        num = float(val)
        return num if math.isfinite(num) else None
    except (TypeError, ValueError):
        return None


def summarize_log(
    target: pathlib.Path,
    *,
    plateau_window: int = 3,
    min_improvement: float = 1e-6,
) -> dict[str, Any]:
    rows = read_rows(target)
    kept = [r for r in rows if r["verdict"].upper() in KEPT_VERDICTS]
    reverted = [r for r in rows if r["verdict"].upper() in REVERTED_VERDICTS]
    other = len(rows) - len(kept) - len(reverted)

    baseline_before = _try_float(rows[0]["before"]) if rows else None
    latest_kept_after = _try_float(kept[-1]["after"]) if kept else baseline_before
    kept_deltas = [d for d in (_try_float(r["delta"]) for r in kept) if d is not None]
    total_delta = sum(kept_deltas) if kept_deltas else 0.0
    net_change = (
        (latest_kept_after - baseline_before)
        if (baseline_before is not None and latest_kept_after is not None)
        else total_delta
    )

    plateau = False
    plateau_reason = ""
    if plateau_window > 0 and len(rows) >= plateau_window:
        tail = rows[-plateau_window:]
        tail_kept = [r for r in tail if r["verdict"].upper() in KEPT_VERDICTS]
        if not tail_kept:
            plateau = True
            plateau_reason = f"last {plateau_window} experiments had 0 kept improvements"
        else:
            tail_deltas = [abs(_try_float(r["delta"]) or 0.0) for r in tail_kept]
            if max(tail_deltas) < min_improvement:
                plateau = True
                plateau_reason = f"last {plateau_window} kept deltas all below {min_improvement}"

    return {
        "path": str(target),
        "total": len(rows),
        "kept": len(kept),
        "reverted": len(reverted),
        "other": other,
        "baseline_before": baseline_before,
        "latest_kept_after": latest_kept_after,
        "total_kept_delta": round(total_delta, 6),
        "net_change": round(net_change, 6),
        "plateau": plateau,
        "plateau_window": plateau_window,
        "plateau_reason": plateau_reason,
    }


def _md_escape(text: str) -> str:
    # Strip ISO dates when exporting dateless decision markdown for docs/decisions/.
    clean = _ISO_DATE_RE.sub("[redacted-date]", text)
    return clean.replace("|", "\\|").replace("\r", " ").replace("\n", " ").strip()


def export_markdown(target: pathlib.Path, *, plateau_window: int = 3) -> str:
    rows = read_rows(target)
    stats = summarize_log(target, plateau_window=plateau_window)
    md_cols = [c for c in COLUMNS if c != "ts_utc"]

    lines = [
        f"# Experiment Decision Log: {target.stem}",
        "",
        f"- Total experiments: {stats['total']} (kept: {stats['kept']}, reverted: {stats['reverted']}, other: {stats['other']})",
        f"- Baseline -> latest kept: {stats['baseline_before']} -> {stats['latest_kept_after']} (total kept delta: {stats['total_kept_delta']:+.4g}, net: {stats['net_change']:+.4g})",
        f"- Plateau status: {'PLATEAU (' + stats['plateau_reason'] + ')' if stats['plateau'] else 'active'}",
        "",
        "| " + " | ".join(md_cols) + " |",
        "| " + " | ".join("---" for _ in md_cols) + " |",
    ]
    for r in rows:
        lines.append("| " + " | ".join(_md_escape(r[c]) for c in md_cols) + " |")
    return "\n".join(lines) + "\n"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Persistent git-ignored hillclimbing TSV decision log tool.")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add_target_args(p: argparse.ArgumentParser, allow_flag: bool = True) -> None:
        p.add_argument("--slug", default="", help="Experiment slug -> art-src/experiments/<slug>.tsv")
        p.add_argument("--log", default="", help="Explicit TSV path (overrides --slug)")
        if allow_flag:
            p.add_argument("--allow-path", action="store_true", help="Allow writing inside tracked/unignored git paths")

    p_init = sub.add_parser("init", help="Initialize a new TSV decision log")
    add_target_args(p_init)
    p_init.add_argument("--force", action="store_true", help="Overwrite existing TSV file")
    p_init.add_argument("--json", action="store_true", help="Emit JSON output")

    p_app = sub.add_parser("append", help="Append one sanitized decision row")
    add_target_args(p_app)
    p_app.add_argument("--phase", default="", help="Optimization phase")
    p_app.add_argument("--hypothesis", default="", help="Hypothesis tested")
    p_app.add_argument("--change", default="", help="Code/config change summary")
    p_app.add_argument("--harness-sha", default="", help="Frozen harness SHA-256 prefix")
    p_app.add_argument("--before", required=True, help="Baseline measurement")
    p_app.add_argument("--after", required=True, help="Candidate measurement")
    p_app.add_argument("--delta", default=None, help="Delta (auto-computed as after - before if omitted)")
    p_app.add_argument("--errors", default="0", help="Error counter")
    p_app.add_argument("--work-done", default="0", help="Work-done counter")
    p_app.add_argument("--tests", default="", help="Verification tests run")
    p_app.add_argument("--verdict", required=True, help="Decision verdict (KEEP, REVERT, PASS, FAIL, INVALID, ...)")
    p_app.add_argument("--note", default="", help="Optional notes")
    p_app.add_argument("--json", action="store_true", help="Emit JSON output")

    p_sum = sub.add_parser("summary", help="Summarize kept vs reverted experiments and plateau status")
    add_target_args(p_sum, allow_flag=False)
    p_sum.add_argument("--plateau-window", type=int, default=3, help="Trailing window size for plateau check (default: 3)")
    p_sum.add_argument("--min-improvement", type=float, default=1e-6, help="Minimum |delta| considered non-plateau")
    p_sum.add_argument("--json", action="store_true", help="Emit JSON output")

    p_exp = sub.add_parser("export-md", help="Export dateless markdown table/summary for docs/decisions/")
    add_target_args(p_exp, allow_flag=False)
    p_exp.add_argument("--plateau-window", type=int, default=3, help="Trailing window size for plateau status")
    p_exp.add_argument("--out", default="", help="Optional output markdown file path (default: stdout)")

    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        target = resolve_log_path(args.slug, args.log)
        if args.cmd == "init":
            res = init_log(target, force=args.force, allow_path=args.allow_path)
            if args.json:
                print(json.dumps(res, indent=2))
            else:
                print(f"initialized {res['path']}")
            return 0

        if args.cmd == "append":
            rec = append_row(
                target,
                phase=args.phase,
                hypothesis=args.hypothesis,
                change=args.change,
                harness_sha=args.harness_sha,
                before=args.before,
                after=args.after,
                delta=args.delta,
                errors=args.errors,
                work_done=args.work_done,
                tests=args.tests,
                verdict=args.verdict,
                note=args.note,
                allow_path=args.allow_path,
            )
            if args.json:
                print(json.dumps(rec, indent=2))
            else:
                print(f"appended id={rec['id']} verdict={rec['verdict']} delta={rec['delta']} -> {target}")
            return 0

        if args.cmd == "summary":
            res = summarize_log(
                target,
                plateau_window=args.plateau_window,
                min_improvement=args.min_improvement,
            )
            if args.json:
                print(json.dumps(res, indent=2))
            else:
                print(
                    f"experiments={res['total']} kept={res['kept']} reverted={res['reverted']} other={res['other']} | "
                    f"baseline={res['baseline_before']} -> latest_kept={res['latest_kept_after']} "
                    f"(kept_delta={res['total_kept_delta']:+.4g}) | "
                    f"plateau={'YES: ' + res['plateau_reason'] if res['plateau'] else 'no'}"
                )
            return 0

        if args.cmd == "export-md":
            md = export_markdown(target, plateau_window=args.plateau_window)
            if args.out:
                out_path = pathlib.Path(args.out)
                out_path.parent.mkdir(parents=True, exist_ok=True)
                out_path.write_text(md, encoding="utf-8")
                print(f"exported dateless markdown -> {out_path}")
            else:
                print(md, end="")
            return 0

    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
