#!/usr/bin/env python3
"""bench_vet.py: 7-question Benchmark Checklist vetter & harness-freeze enforcer.

Checklist:
  Q1 Limiter            - explicit profiled limiter name + profiling evidence (rejects guesses)
  Q2 Tuned parity       - production/shipped flags & settings match across A and B
  Q3 Amdahl's law       - measured speedup <= 1 / (1 - target_fraction) within noise margin
  Q4 Error counters     - errors == 0 on every run
  Q5 Repeatability      - N >= 5 interleaved (A, B, A, B, ...) samples; median, min-max range,
                          spread overlap, Mann-Whitney U two-sided p-value
  Q6 End-to-end         - micro improvement checked against full-frame / full-tick impact
  Q7 Work-actually-ran  - work_done > 0 on every run and <= 5% A vs B mismatch

Usage:
    python tools/bench/bench_vet.py --mode vet --input <ab.json> [--json]
    python tools/bench/bench_vet.py --mode quick --input <ab.json> [--json]
    python tools/bench/bench_vet.py --vet-results <results.json> --group laps --base <A> --cand <B> [--json]
    python tools/bench/bench_vet.py --freeze-harness <files...> --out <freeze.json>
    python tools/bench/bench_vet.py --check-freeze <freeze.json> [--json]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import pathlib
import sqlite3
import statistics
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import trace_forensics  # noqa: E402

HIGHER_IS_BETTER_METRICS = frozenset({
    "ups", "ups_avg", "ups_min", "fps", "fps_avg", "fps_low1", "throughput", "items_per_sec",
})
LOWER_IS_BETTER_METRICS = frozenset({
    "frame_ms", "frame_p50", "frame_p90", "frame_p95", "frame_p99", "frame_max", "frame_worst",
    "main_ms", "render_wait_ms", "rt_lag_ms", "gpu_ms", "gpu_p50", "gpu_p99",
    "bridge_avg", "bridge_p99", "bridge_worst", "belts_avg", "belts_p99",
    "latency_ms", "duration_ms", "duration_s", "seconds",
})
TIMING_METRIC_KEYS = frozenset({
    "frame_ms", "frame_p50", "frame_p90", "frame_p95", "frame_p99", "frame_max", "frame_worst",
    "main_ms", "render_wait_ms", "rt_lag_ms", "gpu_ms", "gpu_p50", "gpu_p99",
    "bridge_avg", "bridge_p99", "bridge_worst", "belts_avg", "belts_p99",
    "latency_ms", "duration_ms", "duration_s", "seconds", "ups", "fps", "throughput",
})
INVALID_SAMPLE_STATUSES = frozenset({"INVALID", "FAIL", "FAILED", "ERROR", "BLOCKED", "INCOMPLETE", "SKIPPED"})
CONFIG_COMPARISON_KEYS = ("hardware", "route", "profile", "driver", "build", "view", "render_thread")


def _sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _expand_harness_paths(raw_paths: list[str]) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    seen: set[pathlib.Path] = set()
    for raw in raw_paths:
        p = pathlib.Path(raw)
        if not p.exists():
            raise ValueError(f"Harness path does not exist: {raw}")
        if p.is_dir():
            for child in sorted(p.rglob("*")):
                if child.is_file():
                    res = child.resolve()
                    if res not in seen:
                        seen.add(res)
                        files.append(child)
        elif p.is_file():
            res = p.resolve()
            if res not in seen:
                seen.add(res)
                files.append(p)
    if not files:
        raise ValueError("No files found to freeze")
    return files


def _portable_path_label(path: pathlib.Path, base_dir: pathlib.Path | None = None) -> str:
    """Keep frozen path references portable and free of local user directory prefixes."""
    resolved = path.resolve()
    for anchor in (base_dir, ROOT):
        if anchor is None:
            continue
        try:
            rel = resolved.relative_to(anchor.resolve())
            return rel.as_posix()
        except ValueError:
            continue
    return path.name


def freeze_harness(raw_paths: list[str], out_path: pathlib.Path) -> dict[str, Any]:
    files = _expand_harness_paths(raw_paths)
    out_resolved = out_path.resolve()
    entries = []
    for p in files:
        resolved = p.resolve()
        try:
            stored_path = resolved.relative_to(out_resolved.parent).as_posix()
        except ValueError:
            stored_path = _portable_path_label(p)
        entries.append({
            "path": stored_path,
            "raw": p.as_posix() if not p.is_absolute() else stored_path,
            "sha256": _sha256_file(resolved),
            "size": resolved.stat().st_size,
        })
    entries.sort(key=lambda e: e["path"])
    combined = hashlib.sha256(
        "\n".join(f"{e['path']}:{e['sha256']}" for e in entries).encode("utf-8")
    ).hexdigest()
    manifest = {
        "version": 1,
        "bundle_sha256": combined,
        "files": entries,
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


def check_freeze(freeze_path: pathlib.Path) -> dict[str, Any]:
    if not freeze_path.is_file():
        raise ValueError(f"Freeze manifest not found: {freeze_path}")
    try:
        manifest = json.loads(freeze_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"Malformed freeze manifest ({freeze_path}): {exc}") from exc

    files = manifest.get("files")
    if not isinstance(files, list) or not files:
        raise ValueError(f"Invalid freeze manifest (no files): {freeze_path}")

    base_dir = freeze_path.resolve().parent
    changed: list[dict[str, Any]] = []
    for entry in files:
        rel = str(entry.get("path", ""))
        expected = str(entry.get("sha256", ""))
        candidates = [base_dir / rel, ROOT / rel, pathlib.Path(str(entry.get("raw", rel)))]
        target = next((c for c in candidates if c.is_file()), None)
        if target is None:
            changed.append({"path": rel, "reason": "missing", "expected": expected, "actual": None})
            continue
        actual = _sha256_file(target)
        if actual != expected:
            changed.append({"path": rel, "reason": "hash_mismatch", "expected": expected, "actual": actual})

    ok = len(changed) == 0
    return {
        "status": "OK" if ok else "HARNESS_MODIFIED",
        "ok": ok,
        "bundle_sha256": manifest.get("bundle_sha256", ""),
        "checked_files": len(files),
        "modified": changed,
    }


def mann_whitney_u_two_sided(x: list[float], y: list[float]) -> tuple[float, float]:
    """Compute Mann-Whitney U statistic and two-sided p-value in pure Python stdlib.

    Uses exact DP distribution when there are no ties and n1 + n2 <= 40,
    otherwise tie-corrected asymptotic normal approximation with continuity correction.
    """
    n1 = len(x)
    n2 = len(y)
    if n1 == 0 or n2 == 0:
        return 0.0, 1.0

    tagged = [(float(v), 0) for v in x] + [(float(v), 1) for v in y]
    tagged.sort(key=lambda item: item[0])

    total_n = n1 + n2
    ranks = [0.0] * total_n
    tie_counts: list[int] = []
    i = 0
    while i < total_n:
        j = i + 1
        while j < total_n and tagged[j][0] == tagged[i][0]:
            j += 1
        count = j - i
        if count > 1:
            tie_counts.append(count)
        avg_rank = 0.5 * ((i + 1) + j)
        for k in range(i, j):
            ranks[k] = avg_rank
        i = j

    r1 = sum(ranks[idx] for idx, (_, grp) in enumerate(tagged) if grp == 0)
    u1 = r1 - (n1 * (n1 + 1)) / 2.0
    u2 = (n1 * n2) - u1
    u_min = min(u1, u2)

    if not tie_counts and total_n <= 40:
        # Exact null distribution DP: dp[k][u] = ways to pick k items in group 0 with U1 = u.
        max_u = n1 * n2
        dp: list[dict[int, int]] = [{} for _ in range(n1 + 1)]
        dp[0][0] = 1
        for pos in range(total_n):
            next_dp: list[dict[int, int]] = [dict(row) for row in dp]
            for k in range(min(n1 - 1, pos), -1, -1):
                row = dp[k]
                if not row:
                    continue
                g2_so_far = pos - k
                target = next_dp[k + 1]
                for u_val, ways in row.items():
                    nu = u_val + g2_so_far
                    if nu <= max_u:
                        target[nu] = target.get(nu, 0) + ways
            dp = next_dp
        dist = dp[n1]
        total_ways = math.comb(total_n, n1)
        if abs(u_min * 2.0 - max_u) < 1e-9:
            return u_min, 1.0
        u_int = int(round(u_min))
        tail_ways = sum(ways for u_val, ways in dist.items() if u_val <= u_int)
        p_val = min(1.0, (2.0 * tail_ways) / total_ways)
        return u_min, p_val

    mean_u = (n1 * n2) / 2.0
    tie_term = sum((t * t * t - t) for t in tie_counts)
    denom = total_n * (total_n - 1)
    var_factor = (total_n + 1.0) - (tie_term / denom if denom > 0 else 0.0)
    var_u = (n1 * n2 / 12.0) * max(0.0, var_factor)
    if var_u <= 0.0:
        return u_min, 1.0
    sigma_u = math.sqrt(var_u)
    diff = abs(u_min - mean_u)
    z = max(0.0, diff - 0.5) / sigma_u
    p_val = min(1.0, max(0.0, math.erfc(z / math.sqrt(2.0))))
    return u_min, p_val


def _sample_stats(values: list[float]) -> dict[str, float]:
    mn = min(values)
    mx = max(values)
    return {
        "n": len(values),
        "median": round(statistics.median(values), 6),
        "mean": round(statistics.fmean(values), 6),
        "min": round(mn, 6),
        "max": round(mx, 6),
        "range": round(mx - mn, 6),
    }


def _extract_probe_profile(probe_path: pathlib.Path) -> dict[str, Any]:
    probe = trace_forensics.load_probe_json(probe_path)
    conn = sqlite3.connect(":memory:")
    try:
        trace_forensics.ingest_probe_to_conn(probe, conn, source_name=probe_path.name)
        summary = trace_forensics.summarize_conn(conn, top_limit=20)
        subs, phases = trace_forensics._all_aggregates_conn(conn)
    finally:
        conn.close()
    total_frame_ms = float(summary["total_frame_ms"])
    fractions: dict[str, float] = {}
    if total_frame_ms > 0:
        for k, v in subs.items():
            fractions[k] = v / total_frame_ms
        for k, v in phases.items():
            fractions.setdefault(k, v / total_frame_ms)
    return {"summary": summary, "fractions": fractions}


def _is_finite_num(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(float(v))


def _invalid_result(
    mode: str,
    metric: str,
    reasons: list[str],
    *,
    higher_is_better: bool = False,
    checks: dict[str, Any] | None = None,
    detail: dict[str, Any] | None = None,
) -> dict[str, Any]:
    verdict = "BALLPARK_ONLY:INVALID" if mode == "quick" else "INVALID"
    out: dict[str, Any] = {
        "mode": mode,
        "metric": metric,
        "higher_is_better": higher_is_better,
        "verdict": verdict,
        "status": "INVALID",
        "tag": "BALLPARK_ONLY" if mode == "quick" else "VET",
        "reasons": reasons,
        "checks": checks or {},
    }
    if detail:
        out["detail"] = detail
    return out


def _sample_validity(entry: dict[str, Any]) -> tuple[bool, list[str], bool]:
    """Evaluate sample-level validity and contradictory indicators.
    Returns (is_valid, reasons, is_contradictory).
    """
    reasons: list[str] = []
    contradictory = False
    v_flag = entry.get("valid")
    ok_flag = entry.get("ok")
    raw_status = entry.get("status")
    norm_status = str(raw_status).strip().upper() if raw_status is not None else None
    inc_flag = bool(entry.get("incomplete", False))
    warmup_flag = bool(entry.get("warmup_included", False) or entry.get("warmup_contaminated", False))

    if norm_status in INVALID_SAMPLE_STATUSES:
        reasons.append(f"status={norm_status}")
        if v_flag is True or ok_flag is True:
            contradictory = True
    elif norm_status is not None and norm_status not in ("PASS", "OK", "VALID"):
        reasons.append(f"status={norm_status}")
    if v_flag is False:
        reasons.append("valid=false")
        if norm_status in ("PASS", "OK", "VALID") or ok_flag is True:
            contradictory = True
    if ok_flag is False:
        reasons.append("ok=false")
        if v_flag is True or norm_status in ("PASS", "OK", "VALID"):
            contradictory = True
    if inc_flag:
        reasons.append("incomplete=true")
    if warmup_flag:
        reasons.append("warmup_contaminated=true")
    orig_reason = entry.get("reason") or entry.get("invalid_reason")
    if orig_reason and reasons:
        reasons.append(f"origin={orig_reason}")
    return (len(reasons) == 0 and not contradictory), reasons, contradictory


def _resolve_metric_value(item: dict[str, Any], metric: str, schema_has_metric: bool) -> float:
    """Resolve requested metric strictly without substituting another percentile or timing field."""
    if metric in item:
        raw_val = item[metric]
    elif metric != "value" and "value" in item and schema_has_metric and not any(
        k in item and k != metric for k in TIMING_METRIC_KEYS
    ):
        raw_val = item["value"]
    elif metric == "value" and "value" in item:
        raw_val = item["value"]
    else:
        avail = sorted(k for k in item.keys() if k not in ("variant", "arm", "errors", "work_done", "frames", "bridge_ticks"))
        raise KeyError(
            f"Missing requested metric '{metric}' in sample (available keys: {avail or ['<none>']}); "
            f"refusing to substitute another metric"
        )
    if not _is_finite_num(raw_val):
        raise FloatingPointError(f"Sample metric '{metric}' is non-finite or non-numeric: {raw_val!r}")
    return float(raw_val)


def _normalize_ab_spec(raw: dict[str, Any], cli_metric: str) -> dict[str, Any]:
    """Normalize either {a: [...], b: [...]} or {runs: [{variant, ...}, ...]} into uniform samples."""
    schema_has_metric = "metric" in raw or bool(cli_metric)
    metric = str(raw.get("metric") or cli_metric or "value")

    def coerce_sample(item: Any, variant: str, idx: int, default_work: Any = 0) -> dict[str, Any]:
        if isinstance(item, (int, float)) and not isinstance(item, bool):
            if metric != "value" and "metric" not in raw:
                raise KeyError(f"Scalar sample at {variant}[{idx}] cannot establish requested metric '{metric}'")
            val_f = float(item)
            if not _is_finite_num(val_f) or not _is_finite_num(default_work):
                raise FloatingPointError("Sample contains non-finite value or work_done (NaN/Inf)")
            return {
                "value": val_f,
                "work_done": float(default_work),
                "errors": 0,
                "valid": True,
                "invalid_reasons": [],
                "contradictory": False,
                "raw": item,
            }
        if isinstance(item, dict):
            is_valid, inv_reasons, contradictory = _sample_validity(item)
            val_f = _resolve_metric_value(item, metric, schema_has_metric=schema_has_metric)
            wd = item.get("work_done", item.get("frames", item.get("bridge_ticks", default_work)))
            if not _is_finite_num(wd):
                raise FloatingPointError("Sample contains non-finite work_done (NaN/Inf)")
            wd_f = float(wd)
            err_raw = item.get("errors", 0)
            if not _is_finite_num(err_raw):
                raise FloatingPointError("Sample contains non-finite errors")
            err_i = int(err_raw)
            e2e = item.get("e2e")
            if e2e is None and metric not in ("value", "frame_p50", "frame_ms", "e2e"):
                e2e = item.get("frame_p50", item.get("frame_ms"))
            out: dict[str, Any] = {
                "value": val_f,
                "work_done": wd_f,
                "errors": err_i,
                "valid": is_valid,
                "invalid_reasons": inv_reasons,
                "contradictory": contradictory,
                "unit": item.get("unit"),
                "run_id": item.get("run_id", item.get("id")),
                "warmup_contaminated": bool(item.get("warmup_included", False) or item.get("warmup_contaminated", False)),
                "config": {k: item[k] for k in CONFIG_COMPARISON_KEYS if k in item},
                "raw": item,
            }
            if e2e is not None and metric not in ("value", "frame_p50", "frame_ms", "e2e"):
                if not _is_finite_num(e2e):
                    raise FloatingPointError("Sample contains non-finite e2e value (NaN/Inf)")
                out["e2e"] = float(e2e)
            return out
        raise ValueError(f"Invalid sample entry: {type(item).__name__}")

    def_work_a = raw.get("work_done_a", raw.get("work_done", 0))
    def_work_b = raw.get("work_done_b", raw.get("work_done", 0))

    samples_a: list[dict[str, Any]] = []
    samples_b: list[dict[str, Any]] = []
    sequence: list[str] | None = raw.get("sequence")

    if isinstance(raw.get("runs"), list):
        sequence = []
        for idx, entry in enumerate(raw["runs"]):
            if not isinstance(entry, dict):
                raise ValueError("Entries in 'runs' must be objects")
            var = str(entry.get("variant", entry.get("arm", ""))).strip().upper()
            if var not in ("A", "B", "BASE", "CAND"):
                raise ValueError(f"Unknown run variant: {var!r}")
            norm_var = "A" if var in ("A", "BASE") else "B"
            sequence.append(norm_var)
            if norm_var == "A":
                samples_a.append(coerce_sample(entry, "A", idx, def_work_a))
            else:
                samples_b.append(coerce_sample(entry, "B", idx, def_work_b))
    else:
        raw_a = raw.get("a", raw.get("base", []))
        raw_b = raw.get("b", raw.get("cand", []))
        if not isinstance(raw_a, list) or not isinstance(raw_b, list):
            raise ValueError("Input spec must provide list fields 'a'/'b' or 'runs'")
        samples_a = [coerce_sample(x, "A", i, def_work_a) for i, x in enumerate(raw_a)]
        samples_b = [coerce_sample(x, "B", i, def_work_b) for i, x in enumerate(raw_b)]

    out = dict(raw)
    out["metric"] = metric
    out["samples_a"] = samples_a
    out["samples_b"] = samples_b
    out["sequence"] = sequence
    return out


def _is_interleaved(sequence: list[Any] | None, n_a: int, n_b: int, explicit_flag: Any) -> tuple[bool, str]:
    if explicit_flag is False:
        return False, "explicitly marked non-interleaved"
    if sequence is None:
        if explicit_flag is True:
            return False, "unverified interleaved=true flag without recorded execution sequence"
        return False, "execution order unknown (no recorded sequence or chronological evidence)"
    if not isinstance(sequence, list):
        return False, f"invalid sequence type: {type(sequence).__name__}"
    norm: list[str] = []
    for item in sequence:
        tok = str(item).strip().upper()
        if tok in ("A", "BASE"):
            norm.append("A")
        elif tok in ("B", "CAND"):
            norm.append("B")
        else:
            return False, f"mislabeled sequence entry: {item!r}"
    if len(norm) != n_a + n_b:
        return False, f"incomplete/mismatched sequence length: len={len(norm)}, expected={n_a + n_b}"
    if norm.count("A") != n_a or norm.count("B") != n_b:
        return False, f"sequence counts ({norm.count('A')} A, {norm.count('B')} B) do not match variant counts ({n_a} A, {n_b} B)"
    expected_ab = ["A" if i % 2 == 0 else "B" for i in range(len(norm))]
    expected_ba = ["B" if i % 2 == 0 else "A" for i in range(len(norm))]
    if norm == expected_ab or norm == expected_ba:
        return True, "interleaved A/B pairs"
    return False, f"non-interleaved grouped/irregular order: {norm[:12]}"


def vet_benchmark(
    spec_raw: dict[str, Any],
    *,
    mode: str = "vet",
    alpha: float = 0.05,
    min_samples: int = 5,
    amdahl_margin: float = 0.05,
    work_tol: float = 0.05,
    cli_limiter: str = "",
    cli_target_fraction: float | None = None,
    cli_tuned_parity: bool = False,
    cli_higher_is_better: bool | None = None,
    cli_metric: str = "value",
    before_probe: pathlib.Path | None = None,
    after_probe: pathlib.Path | None = None,
    freeze_path: pathlib.Path | None = None,
) -> dict[str, Any]:
    if freeze_path is not None:
        freeze_res = check_freeze(freeze_path)
        if not freeze_res["ok"]:
            return {
                "mode": mode,
                "verdict": "HARNESS_MODIFIED",
                "status": "INVALID",
                "reasons": ["HARNESS_MODIFIED"],
                "freeze": freeze_res,
                "checks": {},
            }

    requested_metric = str(spec_raw.get("metric") or cli_metric or "value")
    try:
        spec = _normalize_ab_spec(spec_raw, cli_metric=cli_metric)
    except KeyError as exc:
        return _invalid_result(mode, requested_metric, ["MISSING_METRIC"], detail={"error": str(exc)})
    except FloatingPointError as exc:
        return _invalid_result(mode, requested_metric, ["NON_FINITE_VALUE"], detail={"error": str(exc)})

    samples_a = spec["samples_a"]
    samples_b = spec["samples_b"]
    if not samples_a or not samples_b:
        return _invalid_result(
            mode,
            spec["metric"],
            ["MISSING_SAMPLES"],
            detail={"n_a": len(samples_a), "n_b": len(samples_b)},
        )

    metric = spec["metric"]
    metric_lower = metric.lower()
    higher_is_better = (
        cli_higher_is_better
        if cli_higher_is_better is not None
        else bool(spec.get("higher_is_better", metric_lower in HIGHER_IS_BETTER_METRICS))
    )

    probe_before_info = _extract_probe_profile(before_probe) if before_probe else None
    probe_after_info = _extract_probe_profile(after_probe) if after_probe else None

    reasons: list[str] = []
    checks: dict[str, Any] = {}

    # --- Sample & spec validity, units, direction, duplicate run_ids, config parity, warmup ---
    spec_valid, spec_inv_reasons, spec_contradictory = _sample_validity(spec)
    excluded_samples: list[dict[str, Any]] = []
    contradictory_any = spec_contradictory
    for var_label, group_samples in (("A", samples_a), ("B", samples_b)):
        for idx, s in enumerate(group_samples):
            if not s["valid"]:
                excluded_samples.append({
                    "variant": var_label,
                    "index": idx,
                    "reasons": s["invalid_reasons"],
                    "raw": s["raw"],
                })
            if s["contradictory"]:
                contradictory_any = True

    checks["sample_validity"] = {
        "ok": spec_valid and len(excluded_samples) == 0 and not contradictory_any,
        "raw_n_a": len(samples_a),
        "raw_n_b": len(samples_b),
        "valid_n_a": sum(1 for s in samples_a if s["valid"]),
        "valid_n_b": sum(1 for s in samples_b if s["valid"]),
        "spec_reasons": spec_inv_reasons,
        "excluded_samples": excluded_samples,
        "contradictory_status": contradictory_any,
    }
    if contradictory_any:
        reasons.append("CONTRADICTORY_STATUS")
    if (not spec_valid or excluded_samples) and "CONTRADICTORY_STATUS" not in reasons:
        reasons.append("INVALID_SAMPLES")
    if spec.get("warmup_included") or spec.get("warmup_contaminated") or any(
        s.get("warmup_contaminated") for s in samples_a + samples_b
    ):
        reasons.append("WARMUP_CONTAMINATION")

    # Unit & optimization direction checks
    units_a = {s.get("unit") for s in samples_a if s.get("unit")} | ({spec.get("unit_a")} if spec.get("unit_a") else set())
    units_b = {s.get("unit") for s in samples_b if s.get("unit")} | ({spec.get("unit_b")} if spec.get("unit_b") else set())
    if (units_a and units_b and units_a != units_b) or len(units_a) > 1 or len(units_b) > 1:
        reasons.append("UNIT_MISMATCH")
    if not spec.get("allow_direction_override"):
        if metric_lower in LOWER_IS_BETTER_METRICS and higher_is_better:
            reasons.append("DIRECTION_MISMATCH")
        elif metric_lower in HIGHER_IS_BETTER_METRICS and not higher_is_better:
            reasons.append("DIRECTION_MISMATCH")

    # Duplicate run_ids across all samples
    seen_ids: set[str] = set()
    dup_ids: list[str] = []
    for s in samples_a + samples_b:
        rid = s.get("run_id")
        if rid is not None and str(rid).strip():
            key_id = str(rid).strip()
            if key_id in seen_ids:
                dup_ids.append(key_id)
            seen_ids.add(key_id)
    if dup_ids:
        reasons.append("DUPLICATE_RUN_ID")
        checks["duplicate_run_ids"] = sorted(set(dup_ids))

    # Configuration comparison mismatch (hardware/route/profile/driver/build)
    cfg_mismatches: list[str] = []
    for ck in CONFIG_COMPARISON_KEYS:
        va = spec.get(f"{ck}_a")
        vb = spec.get(f"{ck}_b")
        if va is not None and vb is not None and va != vb:
            cfg_mismatches.append(f"{ck}: {va!r} != {vb!r}")
        vals_ca = {s["config"][ck] for s in samples_a if ck in s.get("config", {})}
        vals_cb = {s["config"][ck] for s in samples_b if ck in s.get("config", {})}
        if (vals_ca and vals_cb and vals_ca != vals_cb) or len(vals_ca) > 1 or len(vals_cb) > 1:
            cfg_mismatches.append(f"sample.{ck}: {sorted(vals_ca)!r} vs {sorted(vals_cb)!r}")
    if cfg_mismatches:
        reasons.append("CONFIG_MISMATCH")
        checks["config_mismatch"] = cfg_mismatches

    # --- Q4 Error counters (checked in both quick and vet; negative errors never cancel positive ones) ---
    top_err_parts = [spec.get("errors", 0) or 0, spec.get("errors_a", 0) or 0, spec.get("errors_b", 0) or 0]
    neg_errors = any(int(x) < 0 for x in top_err_parts) or any(int(s["errors"]) < 0 for s in samples_a + samples_b)
    top_err = sum(int(x) for x in top_err_parts)
    sample_err = sum(int(s["errors"]) for s in samples_a) + sum(int(s["errors"]) for s in samples_b)
    probe_err = 0
    if probe_before_info:
        probe_err += int(probe_before_info["summary"]["errors"])
    if probe_after_info:
        probe_err += int(probe_after_info["summary"]["errors"])
    total_errors = top_err + sample_err + probe_err
    q4_ok = (not neg_errors) and (total_errors == 0)
    checks["Q4_errors"] = {"ok": q4_ok, "total_errors": total_errors, "negative_errors": neg_errors}
    if neg_errors:
        reasons.append("INVALID_ERROR_COUNT")
    elif not q4_ok:
        reasons.append("ERRORS_NONZERO")

    # --- Q7 Work-actually-ran (checked in both quick and vet) ---
    work_a = [float(s["work_done"]) for s in samples_a]
    work_b = [float(s["work_done"]) for s in samples_b]
    neg_work = any(w < 0.0 for w in work_a) or any(w < 0.0 for w in work_b)
    zero_work = any(w <= 0.0 for w in work_a) or any(w <= 0.0 for w in work_b)
    med_work_a = statistics.median(work_a)
    med_work_b = statistics.median(work_b)
    denom_work = max(med_work_a, med_work_b)
    work_diff_frac = abs(med_work_b - med_work_a) / denom_work if denom_work > 0 else 0.0
    work_mismatch = (not zero_work) and (work_diff_frac > work_tol)
    q7_ok = (not zero_work) and (not work_mismatch)
    checks["Q7_work_done"] = {
        "ok": q7_ok,
        "work_a": work_a,
        "work_b": work_b,
        "median_a": round(med_work_a, 3),
        "median_b": round(med_work_b, 3),
        "mismatch_frac": round(work_diff_frac, 4),
        "tolerance": work_tol,
    }
    if neg_work:
        reasons.append("NEGATIVE_WORK_DONE")
    elif zero_work:
        reasons.append("ZERO_WORK_DONE")
    elif work_mismatch:
        reasons.append("WORK_MISMATCH")

    # Core stats for A and B
    vals_a = [float(s["value"]) for s in samples_a]
    vals_b = [float(s["value"]) for s in samples_b]
    stats_a = _sample_stats(vals_a)
    stats_b = _sample_stats(vals_b)
    med_a = stats_a["median"]
    med_b = stats_b["median"]
    delta = med_b - med_a
    improvement = (med_b - med_a) if higher_is_better else (med_a - med_b)
    if med_a <= 0.0 or med_b <= 0.0:
        reasons.append("INVALID_DENOMINATOR")
        checks["denominator"] = {"ok": False, "med_a": med_a, "med_b": med_b}
        return _invalid_result(
            mode,
            metric,
            reasons,
            higher_is_better=higher_is_better,
            checks=checks,
            detail={"error": f"Non-positive median value cannot compute valid speedup (med_a={med_a}, med_b={med_b})"},
        )
    speedup = (med_b / med_a) if higher_is_better else (med_a / med_b)

    # --- Q1 Limiter ---
    limiter_name = str(cli_limiter or spec.get("limiter") or "").strip()
    guessed = bool(spec.get("guessed", False))
    explicit_profiled = spec.get("profiled")
    evidence = spec.get("limiter_evidence")
    probe_matched = False
    inferred_frac: float | None = None
    if probe_before_info and limiter_name:
        if limiter_name in probe_before_info["fractions"]:
            probe_matched = True
            inferred_frac = probe_before_info["fractions"][limiter_name]
        else:
            # Case-insensitive fallback match on profiled subsystem/phase names
            lower_map = {k.lower(): (k, v) for k, v in probe_before_info["fractions"].items()}
            if limiter_name.lower() in lower_map:
                probe_matched = True
                inferred_frac = lower_map[limiter_name.lower()][1]

    has_evidence = bool(evidence) or (explicit_profiled is True) or probe_matched or (
        bool(limiter_name) and spec.get("target_fraction") is not None and explicit_profiled is not False
    )
    q1_ok = bool(limiter_name) and (not guessed) and (explicit_profiled is not False) and has_evidence
    checks["Q1_limiter"] = {
        "ok": q1_ok,
        "limiter": limiter_name or None,
        "guessed": guessed,
        "has_evidence": has_evidence,
        "probe_matched": probe_matched,
    }
    if mode == "vet" and not q1_ok:
        reasons.append("UNPROFILED_LIMITER")

    # --- Q2 Tuned parity ---
    flags_a = spec.get("flags_a", spec.get("settings_a"))
    flags_b = spec.get("flags_b", spec.get("settings_b"))
    parity_flag = spec.get("tuned_parity")
    if flags_a is not None and flags_b is not None:
        q2_ok = (flags_a == flags_b) and (parity_flag is not False)
    elif parity_flag is not None:
        q2_ok = bool(parity_flag)
    else:
        q2_ok = bool(cli_tuned_parity)
    checks["Q2_tuned_parity"] = {
        "ok": q2_ok,
        "tuned_parity": q2_ok,
    }
    if mode == "vet" and not q2_ok:
        reasons.append("TUNED_PARITY_MISMATCH")

    # --- Q3 Amdahl's law sanity check ---
    raw_frac = cli_target_fraction if cli_target_fraction is not None else spec.get("target_fraction", inferred_frac)
    if raw_frac is not None:
        if not _is_finite_num(raw_frac):
            return _invalid_result(mode, metric, ["NON_FINITE_VALUE"], higher_is_better=higher_is_better, checks=checks,
                                   detail={"error": f"Non-finite target_fraction: {raw_frac!r}"})
        target_fraction = float(raw_frac)
        if not (0.0 <= target_fraction <= 1.0):
            return _invalid_result(mode, metric, ["INVALID_TARGET_FRACTION"], higher_is_better=higher_is_better, checks=checks,
                                   detail={"error": f"target_fraction must be in [0, 1], got {target_fraction}"})
        max_speedup = (1.0 / (1.0 - target_fraction)) if target_fraction < 1.0 else math.inf
        max_allowed = max_speedup * (1.0 + amdahl_margin) if math.isfinite(max_speedup) else math.inf
        amdahl_ok = speedup <= max_allowed
        checks["Q3_amdahl"] = {
            "ok": amdahl_ok,
            "target_fraction": round(target_fraction, 6),
            "measured_speedup": round(speedup, 6),
            "theoretical_max_speedup": round(max_speedup, 6) if math.isfinite(max_speedup) else None,
            "allowed_max_speedup": round(max_allowed, 6) if math.isfinite(max_allowed) else None,
            "margin": amdahl_margin,
        }
        if not amdahl_ok:
            reasons.append("AMDAHL_VIOLATION")
    else:
        checks["Q3_amdahl"] = {"ok": True, "skipped": True, "measured_speedup": round(speedup, 6)}

    # --- Q5 Repeatability ---
    n_a = len(vals_a)
    n_b = len(vals_b)
    interleaved_ok, interleave_note = _is_interleaved(spec.get("sequence"), n_a, n_b, spec.get("interleaved"))
    max_spread = max(stats_a["range"], stats_b["range"])
    overlap = max(0.0, min(stats_a["max"], stats_b["max"]) - max(stats_a["min"], stats_b["min"]))
    u_stat, p_val = mann_whitney_u_two_sided(vals_a, vals_b)
    delta_in_spread = max_spread > 0.0 and abs(delta) <= max_spread

    q5_samples_ok = (n_a >= min_samples and n_b >= min_samples) if mode == "vet" else True
    q5_order_ok = interleaved_ok if mode == "vet" else True
    q5_stat_ok = (p_val <= alpha) and (not delta_in_spread)
    q5_ok = q5_samples_ok and q5_order_ok and q5_stat_ok

    checks["Q5_repeatability"] = {
        "ok": q5_ok,
        "n_a": n_a,
        "n_b": n_b,
        "min_samples": min_samples if mode == "vet" else 1,
        "interleaved": interleaved_ok,
        "interleave_note": interleave_note,
        "a": stats_a,
        "b": stats_b,
        "delta": round(delta, 6),
        "improvement": round(improvement, 6),
        "speedup": round(speedup, 6),
        "max_spread": round(max_spread, 6),
        "spread_overlap": round(overlap, 6),
        "delta_inside_spread": delta_in_spread,
        "mann_whitney_u": round(u_stat, 4),
        "p_value": round(p_val, 8),
        "alpha": alpha,
    }
    if mode == "vet":
        if abs(n_a - n_b) > 1:
            reasons.append("UNEQUAL_SAMPLE_COUNTS")
        if not q5_samples_ok:
            reasons.append("INSUFFICIENT_SAMPLES")
        if not q5_order_ok:
            if spec.get("sequence") is None:
                reasons.append("UNKNOWN_EXECUTION_ORDER")
            else:
                reasons.append("NOT_INTERLEAVED")
        if q5_samples_ok and q5_order_ok:
            if improvement < 0.0 and not q5_stat_ok:
                reasons.append("NO_MEASURABLE_DIFF")
            elif improvement <= 0.0 and q5_stat_ok:
                reasons.append("REGRESSION")
            elif not q5_stat_ok:
                reasons.append("NO_MEASURABLE_DIFF")

    # --- Q6 End-to-end relevance ---
    e2e_a = spec.get("e2e_a") or [s["e2e"] for s in samples_a if "e2e" in s]
    e2e_b = spec.get("e2e_b") or [s["e2e"] for s in samples_b if "e2e" in s]
    is_subsystem_claim = spec.get("scope") == "subsystem" or metric_lower.startswith(("sub_", "w_"))
    if e2e_a and e2e_b and len(e2e_a) == len(samples_a) and len(e2e_b) == len(samples_b):
        if any(not _is_finite_num(v) for v in list(e2e_a) + list(e2e_b)):
            return _invalid_result(mode, metric, ["NON_FINITE_VALUE"], higher_is_better=higher_is_better, checks=checks,
                                   detail={"error": "Non-finite e2e value"})
        e2e_med_a = statistics.median(e2e_a)
        e2e_med_b = statistics.median(e2e_b)
        if e2e_med_a <= 0.0 or e2e_med_b <= 0.0:
            reasons.append("INVALID_DENOMINATOR")
            checks["Q6_end_to_end"] = {"ok": False, "e2e_median_a": e2e_med_a, "e2e_median_b": e2e_med_b}
        else:
            e2e_imp = (e2e_med_b - e2e_med_a) if higher_is_better else (e2e_med_a - e2e_med_b)
            _, e2e_p = mann_whitney_u_two_sided([float(v) for v in e2e_a], [float(v) for v in e2e_b])
            q6_ok = not (improvement > 0 and (e2e_imp <= 0 or e2e_p > alpha))
            checks["Q6_end_to_end"] = {
                "ok": q6_ok,
                "e2e_median_a": round(e2e_med_a, 6),
                "e2e_median_b": round(e2e_med_b, 6),
                "e2e_improvement": round(e2e_imp, 6),
                "e2e_p_value": round(e2e_p, 8),
            }
            if mode == "vet" and not q6_ok:
                reasons.append("NO_E2E_IMPACT" if e2e_imp >= 0 else "E2E_REGRESSION")
    elif mode == "vet" and is_subsystem_claim:
        checks["Q6_end_to_end"] = {"ok": False, "metric": metric, "reason": "subsystem metric without e2e measurements"}
        reasons.append("SUBSYSTEM_WITHOUT_E2E")
    else:
        pct_imp = ((improvement / med_a) * 100.0) if med_a > 0 else 0.0
        checks["Q6_end_to_end"] = {
            "ok": True,
            "metric": metric,
            "impact_pct": round(pct_imp, 3),
        }

    # --- Final Verdict ---
    invalid_codes = {
        "AMDAHL_VIOLATION",
        "ERRORS_NONZERO",
        "INVALID_ERROR_COUNT",
        "ZERO_WORK_DONE",
        "NEGATIVE_WORK_DONE",
        "WORK_MISMATCH",
        "UNPROFILED_LIMITER",
        "TUNED_PARITY_MISMATCH",
        "INSUFFICIENT_SAMPLES",
        "UNEQUAL_SAMPLE_COUNTS",
        "NOT_INTERLEAVED",
        "UNKNOWN_EXECUTION_ORDER",
        "HARNESS_MODIFIED",
        "MISSING_METRIC",
        "MISSING_SAMPLES",
        "NON_FINITE_VALUE",
        "INVALID_DENOMINATOR",
        "INVALID_TARGET_FRACTION",
        "INVALID_SAMPLES",
        "CONTRADICTORY_STATUS",
        "WARMUP_CONTAMINATION",
        "UNIT_MISMATCH",
        "DIRECTION_MISMATCH",
        "DUPLICATE_RUN_ID",
        "CONFIG_MISMATCH",
        "SUBSYSTEM_WITHOUT_E2E",
    }
    if mode == "quick":
        if any(r in invalid_codes for r in reasons):
            verdict = "BALLPARK_ONLY:INVALID"
            status = "INVALID"
        else:
            verdict = "BALLPARK_ONLY"
            status = "BALLPARK_ONLY"
    else:
        if any(r in invalid_codes for r in reasons):
            verdict = "INVALID"
            status = "INVALID"
        elif "NO_MEASURABLE_DIFF" in reasons:
            verdict = "NO_MEASURABLE_DIFF"
            status = "NO_MEASURABLE_DIFF"
        elif "REGRESSION" in reasons or "E2E_REGRESSION" in reasons:
            verdict = "FAIL"
            status = "FAIL"
        elif reasons:
            verdict = "FAIL"
            status = "FAIL"
        else:
            verdict = "PASS"
            status = "PASS"

    return {
        "mode": mode,
        "metric": metric,
        "higher_is_better": higher_is_better,
        "verdict": verdict,
        "status": status,
        "tag": "BALLPARK_ONLY" if mode == "quick" else "VET",
        "reasons": reasons,
        "checks": checks,
    }


def _extract_results_sequence(
    data: dict[str, Any],
    base_runs: list[Any],
    cand_runs: list[Any],
    base_name: str,
    cand_name: str,
) -> tuple[list[str] | None, str]:
    raw_seq = data.get("sequence", data.get("execution_order", data.get("order")))
    if isinstance(raw_seq, list) and raw_seq:
        norm: list[str] = []
        for item in raw_seq:
            s = str(item).strip()
            su = s.upper()
            if s == base_name or su in ("A", "BASE"):
                norm.append("A")
            elif s == cand_name or su in ("B", "CAND"):
                norm.append("B")
            else:
                norm.append(s)
        return norm, "recorded_sequence"

    order_keys = ("run_index", "order", "seq", "started_at", "timestamp")
    for k in order_keys:
        if all(isinstance(r, dict) and k in r and r[k] is not None for r in base_runs + cand_runs):
            tagged = [("A", r[k], idx) for idx, r in enumerate(base_runs)] + [
                ("B", r[k], idx + len(base_runs)) for idx, r in enumerate(cand_runs)
            ]
            try:
                tagged.sort(key=lambda t: (t[1], t[2]))
                return [t[0] for t in tagged], f"reconstructed_from_{k}"
            except TypeError:
                continue
    return None, "unknown"


def build_spec_from_results(
    results_path: pathlib.Path,
    group: str,
    base_name: str,
    cand_name: str,
    metric: str = "frame_p50",
) -> dict[str, Any]:
    if not results_path.is_file():
        raise ValueError(f"Results JSON not found: {results_path}")
    try:
        data = json.loads(results_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"Malformed results JSON ({results_path}): {exc}") from exc

    if not isinstance(data, dict) or group not in data:
        raise ValueError(f"Group {group!r} not found in {results_path}")
    grp = data[group]
    if not isinstance(grp, dict) or base_name not in grp or cand_name not in grp:
        raise ValueError(f"Variants {base_name!r}/{cand_name!r} not found under group {group!r}")

    base_runs = grp[base_name]
    cand_runs = grp[cand_name]
    if not isinstance(base_runs, list) or not isinstance(cand_runs, list):
        raise ValueError("Variant runs in results.json must be lists")

    sequence, provenance = _extract_results_sequence(data, base_runs, cand_runs, base_name, cand_name)
    profiles = data.get("profiles") if isinstance(data.get("profiles"), dict) else None
    spec: dict[str, Any] = {
        "metric": metric,
        "a": base_runs,
        "b": cand_runs,
        "order_provenance": provenance,
    }
    if sequence is not None:
        spec["sequence"] = sequence
    if profiles and base_name in profiles and cand_name in profiles:
        spec["flags_a"] = profiles[base_name]
        spec["flags_b"] = profiles[cand_name]
    return spec


def _format_vet_report(res: dict[str, Any]) -> str:
    lines = [f"VERDICT: {res['verdict']} (mode={res['mode']}, metric={res['metric']})"]
    if res.get("reasons"):
        lines.append("reasons: " + ", ".join(res["reasons"]))
    q5 = res.get("checks", {}).get("Q5_repeatability")
    if q5:
        a = q5["a"]
        b = q5["b"]
        lines.append(
            f"  A (n={a['n']}): median={a['median']:.4f}, range=[{a['min']:.4f}, {a['max']:.4f}] (spread={a['range']:.4f})"
        )
        lines.append(
            f"  B (n={b['n']}): median={b['median']:.4f}, range=[{b['min']:.4f}, {b['max']:.4f}] (spread={b['range']:.4f})"
        )
        lines.append(
            f"  delta={q5['delta']:+.4f}, speedup={q5['speedup']:.4f}x, spread_overlap={q5['spread_overlap']:.4f}, "
            f"U={q5['mann_whitney_u']}, p={q5['p_value']:.6g} (alpha={q5['alpha']})"
        )
    for key, val in res.get("checks", {}).items():
        if key == "Q5_repeatability":
            continue
        lines.append(f"  {key}: {json.dumps(val)}")
    return "\n".join(lines)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Zenith 7-question Benchmark Checklist vetter & harness freeze tool.")
    ap.add_argument("--mode", choices=("quick", "vet"), default="vet", help="quick (N>=1, BALLPARK_ONLY) or vet (rigorous N>=5)")
    ap.add_argument("--input", default="", help="Path to A/B input JSON specification")
    ap.add_argument("--vet-results", default="", help="Path to Zenith results.json")
    ap.add_argument("--group", default="laps", help="Group key inside results.json (default: laps)")
    ap.add_argument("--base", default="", help="Baseline variant name inside results.json group")
    ap.add_argument("--cand", default="", help="Candidate variant name inside results.json group")
    ap.add_argument("--metric", default="frame_p50", help="Metric key for results.json / dict samples")
    ap.add_argument("--higher-is-better", action="store_true", default=None, help="Treat higher values as faster/better")
    ap.add_argument("--limiter", default="", help="Explicit profiled limiter name")
    ap.add_argument("--target-fraction", type=float, default=None, help="Baseline fraction in [0, 1] of target component")
    ap.add_argument("--tuned-parity", action="store_true", help="Assert production/shipped flags parity across A and B")
    ap.add_argument("--before-probe", default="", help="Baseline probe.json for Q1/Q3/Q4 forensics")
    ap.add_argument("--after-probe", default="", help="Candidate probe.json for Q4/Q6 forensics")
    ap.add_argument("--alpha", type=float, default=0.05, help="Mann-Whitney U significance threshold (default: 0.05)")
    ap.add_argument("--amdahl-margin", type=float, default=0.05, help="Allowed noise margin over Amdahl theoretical max (default: 0.05)")
    ap.add_argument("--work-tol", type=float, default=0.05, help="Allowed A vs B work_done mismatch fraction (default: 0.05)")
    ap.add_argument("--freeze-harness", nargs="+", default=[], help="Files/dirs to SHA-256 freeze into --out")
    ap.add_argument("--out", default="", help="Output path for --freeze-harness manifest")
    ap.add_argument("--check-freeze", default="", help="Verify frozen harness manifest (fails with HARNESS_MODIFIED if changed)")
    ap.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        if args.freeze_harness:
            if not args.out:
                raise ValueError("--freeze-harness requires --out <freeze.json>")
            manifest = freeze_harness(args.freeze_harness, pathlib.Path(args.out))
            if args.json:
                print(json.dumps(manifest, indent=2))
            else:
                print(f"froze {len(manifest['files'])} files -> {args.out} (sha256={manifest['bundle_sha256'][:12]})")
            return 0

        if args.check_freeze and not args.input and not args.vet_results:
            res = check_freeze(pathlib.Path(args.check_freeze))
            if args.json:
                print(json.dumps(res, indent=2))
            else:
                print(f"{res['status']}: checked {res['checked_files']} files, modified={len(res['modified'])}")
            return 0 if res["ok"] else 1

        if args.vet_results:
            if not args.base or not args.cand:
                raise ValueError("--vet-results requires --base <name> and --cand <name>")
            spec_raw = build_spec_from_results(
                pathlib.Path(args.vet_results),
                group=args.group,
                base_name=args.base,
                cand_name=args.cand,
                metric=args.metric,
            )
        elif args.input:
            in_path = pathlib.Path(args.input)
            if not in_path.is_file():
                raise ValueError(f"Input JSON not found: {in_path}")
            try:
                spec_raw = json.loads(in_path.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise ValueError(f"Malformed input JSON ({in_path}): {exc}") from exc
            if not isinstance(spec_raw, dict):
                raise ValueError(f"Input JSON must be an object: {in_path}")
        else:
            raise ValueError("Provide --input <ab.json>, --vet-results <results.json>, --freeze-harness, or --check-freeze")

        res = vet_benchmark(
            spec_raw,
            mode=args.mode,
            alpha=args.alpha,
            amdahl_margin=args.amdahl_margin,
            work_tol=args.work_tol,
            cli_limiter=args.limiter,
            cli_target_fraction=args.target_fraction,
            cli_tuned_parity=args.tuned_parity,
            cli_higher_is_better=args.higher_is_better,
            cli_metric=args.metric,
            before_probe=pathlib.Path(args.before_probe) if args.before_probe else None,
            after_probe=pathlib.Path(args.after_probe) if args.after_probe else None,
            freeze_path=pathlib.Path(args.check_freeze) if args.check_freeze else None,
        )
        if args.json:
            print(json.dumps(res, indent=2))
        else:
            print(_format_vet_report(res))
        return 0 if res["status"] in ("PASS", "BALLPARK_ONLY") else 1

    except ValueError as exc:
        msg = str(exc)
        err_status = "BLOCKED" if "not found" in msg.lower() else "INVALID"
        if args.json:
            print(json.dumps({"status": err_status, "error": msg}, indent=2), file=sys.stderr)
        else:
            print(f"{err_status}: {msg}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
