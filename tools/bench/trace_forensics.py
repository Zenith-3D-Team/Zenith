#!/usr/bin/env python3
"""trace_forensics.py: Reduce Zenith probe.json (or generic frame traces) into queryable SQLite and forensic reports.

Supports both list-based Zenith stutter_probe.gd `probe.json` rows and dict-based generic frame rows.

Usage:
    python tools/bench/trace_forensics.py --ingest <probe.json> --db <out.sqlite> [--json]
    python tools/bench/trace_forensics.py --summary [<probe.json>] [--db <in.sqlite>] [--json]
    python tools/bench/trace_forensics.py --top-frames <N> [<probe.json>] [--db <in.sqlite>] [--json]
    python tools/bench/trace_forensics.py --diff <before_probe.json> <after_probe.json> [--json]
    python tools/bench/trace_forensics.py --sql "<SELECT ...>" [--db <in.sqlite>] [<probe.json>] [--json]
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import sqlite3
import sys
from typing import Any

STALL_100_MIN_MS = 100.0
STALL_300_MAX_MS = 300.0
STALL_OVER_16_MS = 16.67
STALL_OVER_33_MS = 33.0

PHASE_TIMING_KEYS = frozenset({
    "flush",
    "draw",
    "present",
    "pre_process",
    "after_process",
    "ap_deferred",
    "ap_delete_timers_draw",
    "ap_physics",
    "time_process",
    "rt_lag",
})

CONTRIBUTOR_KEYS = frozenset({"flush", "present", "ap_deferred"})

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT
);
CREATE TABLE IF NOT EXISTS frames (
    idx INTEGER PRIMARY KEY,
    frame_ms REAL NOT NULL,
    main_ms REAL NOT NULL,
    process_ms REAL NOT NULL,
    render_wait_ms REAL NOT NULL,
    render_cpu_ms REAL NOT NULL,
    render_gpu_ms REAL NOT NULL,
    physics_ms REAL NOT NULL,
    server_tick INTEGER NOT NULL,
    focus_x REAL NOT NULL,
    focus_y REAL NOT NULL,
    draw_calls INTEGER NOT NULL,
    primitives INTEGER NOT NULL,
    pipelines INTEGER NOT NULL,
    loads INTEGER NOT NULL,
    rt_lag_ms REAL,
    rt_behind INTEGER NOT NULL,
    errors INTEGER NOT NULL,
    dropped INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS subsystems (
    frame_idx INTEGER NOT NULL,
    name TEXT NOT NULL,
    ms REAL NOT NULL,
    PRIMARY KEY (frame_idx, name)
);
CREATE TABLE IF NOT EXISTS queues (
    frame_idx INTEGER NOT NULL,
    name TEXT NOT NULL,
    value REAL NOT NULL,
    kind TEXT NOT NULL,
    PRIMARY KEY (frame_idx, name)
);
CREATE TABLE IF NOT EXISTS stalls (
    frame_idx INTEGER PRIMARY KEY,
    frame_ms REAL NOT NULL,
    bucket TEXT NOT NULL,
    is_100_300 INTEGER NOT NULL,
    is_over_300 INTEGER NOT NULL,
    top_subsystem TEXT,
    top_subsystem_ms REAL,
    top_phase TEXT,
    top_phase_ms REAL
);
CREATE INDEX IF NOT EXISTS idx_subsystems_name ON subsystems(name);
CREATE INDEX IF NOT EXISTS idx_queues_name_kind ON queues(name, kind);
CREATE INDEX IF NOT EXISTS idx_frames_ms ON frames(frame_ms);
"""


def _safe_float(val: Any, default: float = 0.0) -> float:
    if val is None or isinstance(val, bool):
        return default
    try:
        num = float(val)
        return num if math.isfinite(num) else default
    except (TypeError, ValueError):
        return default


def _safe_int(val: Any, default: int = 0) -> int:
    if val is None or isinstance(val, bool):
        return default
    try:
        return int(val)
    except (TypeError, ValueError):
        return default


def pct(values: list[float], p: float) -> float:
    """Match walk_bench.py percentile: ceil(p * n)-th smallest."""
    if not values:
        return 0.0
    s = sorted(values)
    idx = min(max(int(math.ceil(p * len(s))) - 1, 0), len(s) - 1)
    return s[idx]


def frame_stats(values: list[float]) -> dict[str, Any]:
    if not values:
        return {"n": 0, "p50": 0.0, "p90": 0.0, "p99": 0.0, "max": 0.0, "mean": 0.0, "sum": 0.0}
    total = sum(values)
    return {
        "n": len(values),
        "p50": round(pct(values, 0.50), 3),
        "p90": round(pct(values, 0.90), 3),
        "p99": round(pct(values, 0.99), 3),
        "max": round(max(values), 3),
        "mean": round(total / len(values), 3),
        "sum": round(total, 3),
    }


def load_probe_json(path: pathlib.Path) -> dict[str, Any]:
    """Load and validate a probe JSON file. Exits with code 2 on missing or malformed input."""
    if not path.is_file():
        raise ValueError(f"Probe file not found: {path}")
    try:
        raw = path.read_text(encoding="utf-8")
        data = json.loads(raw)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"Malformed probe JSON ({path}): {exc}") from exc

    if isinstance(data, list):
        return {"frames": data}
    if not isinstance(data, dict):
        raise ValueError(f"Probe JSON must be an object or frame list: {path}")
    if "frames" not in data and "load_frames" not in data:
        raise ValueError(f"Probe JSON missing 'frames' key: {path}")
    frames = data.get("frames", [])
    if not isinstance(frames, list):
        raise ValueError(f"Probe JSON 'frames' must be a list: {path}")
    return data


def _classify_queue_key(key: str) -> str:
    if key.startswith("q_"):
        return "queue"
    if key.startswith("w_") or key in PHASE_TIMING_KEYS:
        return "timing"
    return "counter"


def _parse_frame_row(idx: int, row: Any) -> tuple[tuple[Any, ...], list[tuple[int, str, float]], list[tuple[int, str, float, str]], dict[str, Any]]:
    """Normalize either a Zenith list row or a generic dict row into DB tuples."""
    subsystems: dict[str, float] = {}
    phases: dict[str, Any] = {}

    if isinstance(row, list):
        if not row:
            raise ValueError(f"Empty frame list at index {idx}")
        frame_ms = _safe_float(row[0])
        render_cpu_ms = _safe_float(row[6]) if len(row) > 6 else 0.0
        render_gpu_ms = _safe_float(row[7]) if len(row) > 7 else 0.0
        loads = _safe_int(row[8]) if len(row) > 8 else 0
        focus_x = _safe_float(row[9]) if len(row) > 9 else 0.0
        focus_y = _safe_float(row[10]) if len(row) > 10 else 0.0
        server_tick = _safe_int(row[11]) if len(row) > 11 else 0
        process_ms = _safe_float(row[12]) if len(row) > 12 else 0.0
        physics_ms = _safe_float(row[13]) if len(row) > 13 else 0.0
        if len(row) > 14 and isinstance(row[14], dict):
            for k, v in row[14].items():
                if isinstance(v, (int, float)) and not isinstance(v, bool):
                    subsystems[str(k)] = _safe_float(v)
        pipelines = _safe_int(row[15]) if len(row) > 15 else 0
        draw_calls = _safe_int(row[16]) if len(row) > 16 else 0
        primitives = _safe_int(row[17]) if len(row) > 17 else 0
        if len(row) > 19 and isinstance(row[19], dict):
            phases = row[19]
        flush_ms = _safe_float(phases.get("flush", 0.0))
        ap_def_ms = _safe_float(phases.get("ap_deferred", 0.0))
        render_wait_ms = max(0.0, flush_ms - ap_def_ms)
        main_ms = max(0.0, frame_ms - render_wait_ms)
        rt_lag_ms = _safe_float(phases["rt_lag"]) if "rt_lag" in phases and phases["rt_lag"] is not None else None
        rt_behind = _safe_int(phases.get("rt_behind", 0))
        errors = _safe_int(phases.get("errors", 0))
        dropped = _safe_int(phases.get("dropped", phases.get("dropped_packets", 0)))
    elif isinstance(row, dict):
        frame_ms = _safe_float(row.get("frame_ms", row.get("frame", row.get("total_ms", row.get("duration_ms", 0.0)))))
        raw_sub = row.get("subsystems", row.get("segments", {}))
        if isinstance(raw_sub, dict):
            for k, v in raw_sub.items():
                if isinstance(v, (int, float)) and not isinstance(v, bool):
                    subsystems[str(k)] = _safe_float(v)
        for src_key in ("phases", "queues", "timings"):
            block = row.get(src_key)
            if isinstance(block, dict):
                phases.update(block)
        for k, v in row.items():
            if k.startswith(("w_", "q_", "c_")) or k in PHASE_TIMING_KEYS:
                phases.setdefault(k, v)
        flush_ms = _safe_float(phases.get("flush", row.get("flush", 0.0)))
        ap_def_ms = _safe_float(phases.get("ap_deferred", row.get("ap_deferred", 0.0)))
        if "render_wait_ms" in row or "render_wait" in row:
            render_wait_ms = max(0.0, _safe_float(row.get("render_wait_ms", row.get("render_wait", 0.0))))
        else:
            render_wait_ms = max(0.0, flush_ms - ap_def_ms)
        process_ms = _safe_float(row.get("process_ms", row.get("script_ms", row.get("main_ms", 0.0))))
        if "main_ms" in row:
            main_ms = max(0.0, _safe_float(row["main_ms"]))
        else:
            main_ms = max(0.0, frame_ms - render_wait_ms)
        render_cpu_ms = _safe_float(row.get("render_cpu_ms", 0.0))
        render_gpu_ms = _safe_float(row.get("render_gpu_ms", 0.0))
        physics_ms = _safe_float(row.get("physics_ms", 0.0))
        server_tick = _safe_int(row.get("server_tick", row.get("tick", 0)))
        focus_x = _safe_float(row.get("focus_x", 0.0))
        focus_y = _safe_float(row.get("focus_y", 0.0))
        draw_calls = _safe_int(row.get("draw_calls", 0))
        primitives = _safe_int(row.get("primitives", 0))
        pipelines = _safe_int(row.get("pipelines", 0))
        loads = _safe_int(row.get("loads", 0))
        rt_raw = row.get("rt_lag_ms", row.get("rt_lag", phases.get("rt_lag")))
        rt_lag_ms = _safe_float(rt_raw) if rt_raw is not None else None
        rt_behind = _safe_int(row.get("rt_behind", phases.get("rt_behind", 0)))
        errors = _safe_int(row.get("errors", phases.get("errors", 0)))
        dropped = _safe_int(row.get("dropped", row.get("dropped_packets", phases.get("dropped", 0))))
    else:
        raise ValueError(f"Unsupported frame row type at index {idx}: {type(row).__name__}")

    frame_tuple = (
        idx,
        frame_ms,
        main_ms,
        process_ms,
        render_wait_ms,
        render_cpu_ms,
        render_gpu_ms,
        physics_ms,
        server_tick,
        focus_x,
        focus_y,
        draw_calls,
        primitives,
        pipelines,
        loads,
        rt_lag_ms,
        rt_behind,
        errors,
        dropped,
    )
    sub_rows = [(idx, name, val) for name, val in subsystems.items()]
    queue_rows: list[tuple[int, str, float, str]] = []
    for k, v in phases.items():
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            queue_rows.append((idx, str(k), _safe_float(v), _classify_queue_key(str(k))))

    stall_info: dict[str, Any] = {}
    if frame_ms > STALL_OVER_16_MS:
        if frame_ms > STALL_300_MAX_MS:
            bucket = "over_300"
        elif frame_ms >= STALL_100_MIN_MS:
            bucket = "100_300"
        elif frame_ms > STALL_OVER_33_MS:
            bucket = "33_100"
        else:
            bucket = "16.67_33"
        top_sub_name, top_sub_ms = max(subsystems.items(), key=lambda kv: kv[1], default=(None, None))
        timing_items = [(k, val) for _, k, val, kind in queue_rows if kind == "timing"]
        top_ph_name, top_ph_val = max(timing_items, key=lambda kv: kv[1], default=(None, None))
        stall_info = {
            "frame_idx": idx,
            "frame_ms": frame_ms,
            "bucket": bucket,
            "is_100_300": 1 if STALL_100_MIN_MS <= frame_ms <= STALL_300_MAX_MS else 0,
            "is_over_300": 1 if frame_ms > STALL_300_MAX_MS else 0,
            "top_subsystem": top_sub_name,
            "top_subsystem_ms": top_sub_ms,
            "top_phase": top_ph_name,
            "top_phase_ms": top_ph_val,
        }
    return frame_tuple, sub_rows, queue_rows, stall_info


def ingest_probe_to_conn(probe: dict[str, Any], conn: sqlite3.Connection, source_name: str = "") -> None:
    """Populate an open SQLite connection with reduced probe tables."""
    conn.executescript("DROP TABLE IF EXISTS meta; DROP TABLE IF EXISTS frames; DROP TABLE IF EXISTS subsystems; DROP TABLE IF EXISTS queues; DROP TABLE IF EXISTS stalls;")
    conn.executescript(SCHEMA_SQL)

    raw_frames = probe.get("frames", [])
    frame_rows: list[tuple[Any, ...]] = []
    sub_rows: list[tuple[int, str, float]] = []
    queue_rows: list[tuple[int, str, float, str]] = []
    stall_rows: list[tuple[Any, ...]] = []

    frame_errors_sum = 0
    frame_dropped_sum = 0
    for idx, raw in enumerate(raw_frames):
        ft, s_list, q_list, st = _parse_frame_row(idx, raw)
        frame_rows.append(ft)
        frame_errors_sum += ft[17]
        frame_dropped_sum += ft[18]
        sub_rows.extend(s_list)
        queue_rows.extend(q_list)
        if st:
            stall_rows.append((
                st["frame_idx"],
                st["frame_ms"],
                st["bucket"],
                st["is_100_300"],
                st["is_over_300"],
                st["top_subsystem"],
                st["top_subsystem_ms"],
                st["top_phase"],
                st["top_phase_ms"],
            ))

    join_info = probe.get("join") if isinstance(probe.get("join"), dict) else {}
    top_errors = _safe_int(probe.get("errors", 0)) + _safe_int(join_info.get("errors", 0)) + frame_errors_sum
    top_dropped = _safe_int(probe.get("dropped", probe.get("dropped_packets", 0))) + _safe_int(
        join_info.get("dropped", join_info.get("dropped_packets", 0))
    ) + frame_dropped_sum
    work_done = _safe_int(probe.get("work_done", len(frame_rows)))

    meta_items = [
        ("source", source_name),
        ("frame_budget", str(probe.get("frame_budget", ""))),
        ("frames_count", str(len(frame_rows))),
        ("load_frames_count", str(len(probe.get("load_frames", [])) if isinstance(probe.get("load_frames"), list) else 0)),
        ("work_done", str(work_done)),
        ("errors", str(top_errors)),
        ("dropped", str(top_dropped)),
        ("belt_flags", str(join_info.get("belt_flags", ""))),
        ("elapsed_s", str(join_info.get("elapsed_s", ""))),
        ("settled_s", str(join_info.get("settled_s", ""))),
    ]

    with conn:
        conn.executemany("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", meta_items)
        conn.executemany(
            """INSERT INTO frames(
                idx, frame_ms, main_ms, process_ms, render_wait_ms, render_cpu_ms, render_gpu_ms,
                physics_ms, server_tick, focus_x, focus_y, draw_calls, primitives, pipelines,
                loads, rt_lag_ms, rt_behind, errors, dropped
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            frame_rows,
        )
        conn.executemany("INSERT INTO subsystems(frame_idx, name, ms) VALUES (?, ?, ?)", sub_rows)
        conn.executemany("INSERT INTO queues(frame_idx, name, value, kind) VALUES (?, ?, ?, ?)", queue_rows)
        conn.executemany(
            """INSERT INTO stalls(
                frame_idx, frame_ms, bucket, is_100_300, is_over_300,
                top_subsystem, top_subsystem_ms, top_phase, top_phase_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            stall_rows,
        )


def ingest_file(probe_path: pathlib.Path, db_path: pathlib.Path) -> dict[str, Any]:
    probe = load_probe_json(probe_path)
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path))
    try:
        ingest_probe_to_conn(probe, conn, source_name=probe_path.name)
        meta = dict(conn.execute("SELECT key, value FROM meta").fetchall())
    finally:
        conn.close()
    return {
        "db": str(db_path),
        "frames": int(meta.get("frames_count", 0)),
        "work_done": int(meta.get("work_done", 0)),
        "errors": int(meta.get("errors", 0)),
        "dropped": int(meta.get("dropped", 0)),
    }


def _open_readonly_db(db_path: pathlib.Path) -> sqlite3.Connection:
    if not db_path.is_file():
        raise ValueError(f"SQLite DB not found: {db_path}")
    uri = f"{db_path.resolve().as_uri()}?mode=ro"
    return sqlite3.connect(uri, uri=True)


def summarize_conn(conn: sqlite3.Connection, top_limit: int = 5) -> dict[str, Any]:
    meta = dict(conn.execute("SELECT key, value FROM meta").fetchall())
    rows = conn.execute("SELECT frame_ms, main_ms, render_wait_ms, process_ms FROM frames ORDER BY idx").fetchall()
    frame_vals = [float(r[0]) for r in rows]
    main_vals = [float(r[1]) for r in rows]
    wait_vals = [float(r[2]) for r in rows]
    proc_vals = [float(r[3]) for r in rows]

    total_frame_ms = sum(frame_vals)
    n_frames = len(frame_vals)
    stalls_100_300 = sum(1 for x in frame_vals if STALL_100_MIN_MS <= x <= STALL_300_MAX_MS)
    stalls_over_300 = sum(1 for x in frame_vals if x > STALL_300_MAX_MS)
    stalls_over_16_67 = sum(1 for x in frame_vals if x > STALL_OVER_16_MS)
    stalls_over_33 = sum(1 for x in frame_vals if x > STALL_OVER_33_MS)

    sub_rows = conn.execute(
        "SELECT name, SUM(ms) AS total_ms, COUNT(*) AS hits, MAX(ms) AS max_ms FROM subsystems GROUP BY name ORDER BY total_ms DESC LIMIT ?",
        (top_limit,),
    ).fetchall()
    top_subsystems = []
    for name, total_ms, hits, max_ms in sub_rows:
        t_ms = float(total_ms)
        top_subsystems.append({
            "name": name,
            "total_ms": round(t_ms, 3),
            "mean_ms": round(t_ms / n_frames, 3) if n_frames else 0.0,
            "max_ms": round(float(max_ms), 3),
            "share_pct": round((100.0 * t_ms / total_frame_ms), 2) if total_frame_ms > 0 else 0.0,
            "frames_present": int(hits),
        })

    contrib_rows = conn.execute(
        """SELECT name, SUM(value) AS total_ms, COUNT(*) AS hits, MAX(value) AS max_ms
           FROM queues
           WHERE name LIKE 'w_%' OR name IN ('flush', 'present', 'ap_deferred')
           GROUP BY name
           ORDER BY total_ms DESC
           LIMIT ?""",
        (top_limit * 2,),
    ).fetchall()
    top_contributors = []
    for name, total_ms, hits, max_ms in contrib_rows:
        t_ms = float(total_ms)
        top_contributors.append({
            "name": name,
            "total_ms": round(t_ms, 3),
            "mean_ms": round(t_ms / n_frames, 3) if n_frames else 0.0,
            "max_ms": round(float(max_ms), 3),
            "share_pct": round((100.0 * t_ms / total_frame_ms), 2) if total_frame_ms > 0 else 0.0,
            "frames_present": int(hits),
        })

    work_done = _safe_int(meta.get("work_done", n_frames), n_frames)
    errors = _safe_int(meta.get("errors", 0), 0)
    dropped = _safe_int(meta.get("dropped", 0), 0)

    return {
        "frames_count": n_frames,
        "work_done": work_done,
        "errors": errors,
        "dropped": dropped,
        "total_frame_ms": round(total_frame_ms, 3),
        "frame": frame_stats(frame_vals),
        "main": frame_stats(main_vals),
        "render_wait": frame_stats(wait_vals),
        "process": frame_stats(proc_vals),
        "stalls": {
            "100_300": stalls_100_300,
            "over_300": stalls_over_300,
            "over_16_67": stalls_over_16_67,
            "over_33": stalls_over_33,
        },
        "top_subsystems": top_subsystems,
        "top_contributors": top_contributors,
    }


def top_frames_conn(conn: sqlite3.Connection, limit: int) -> list[dict[str, Any]]:
    rows = conn.execute(
        """SELECT idx, frame_ms, main_ms, process_ms, render_wait_ms, rt_lag_ms, server_tick, draw_calls, primitives, errors, dropped
           FROM frames ORDER BY frame_ms DESC, idx ASC LIMIT ?""",
        (max(1, limit),),
    ).fetchall()
    out: list[dict[str, Any]] = []
    for r in rows:
        idx = int(r[0])
        subs = conn.execute(
            "SELECT name, ms FROM subsystems WHERE frame_idx = ? ORDER BY ms DESC, name ASC LIMIT 8",
            (idx,),
        ).fetchall()
        phases = conn.execute(
            """SELECT name, value FROM queues
               WHERE frame_idx = ? AND (name LIKE 'w_%' OR name IN ('flush', 'present', 'ap_deferred', 'after_process', 'draw'))
               ORDER BY value DESC, name ASC LIMIT 8""",
            (idx,),
        ).fetchall()
        queues = conn.execute(
            "SELECT name, value FROM queues WHERE frame_idx = ? AND kind = 'queue' AND value != 0 ORDER BY value DESC, name ASC",
            (idx,),
        ).fetchall()
        out.append({
            "frame_idx": idx,
            "frame_ms": round(float(r[1]), 3),
            "main_ms": round(float(r[2]), 3),
            "process_ms": round(float(r[3]), 3),
            "render_wait_ms": round(float(r[4]), 3),
            "rt_lag_ms": round(float(r[5]), 3) if r[5] is not None else None,
            "server_tick": int(r[6]),
            "draw_calls": int(r[7]),
            "primitives": int(r[8]),
            "errors": int(r[9]),
            "dropped": int(r[10]),
            "subsystems": {k: round(float(v), 3) for k, v in subs},
            "phases": {k: round(float(v), 3) for k, v in phases},
            "nonzero_queues": {k: round(float(v), 3) for k, v in queues},
        })
    return out


def _all_aggregates_conn(conn: sqlite3.Connection) -> tuple[dict[str, float], dict[str, float]]:
    subs = {
        name: float(total)
        for name, total in conn.execute("SELECT name, SUM(ms) FROM subsystems GROUP BY name").fetchall()
    }
    phases = {
        name: float(total)
        for name, total in conn.execute(
            "SELECT name, SUM(value) FROM queues WHERE name LIKE 'w_%' OR name IN ('flush', 'present', 'ap_deferred') GROUP BY name"
        ).fetchall()
    }
    return subs, phases


def diff_probes(before_path: pathlib.Path, after_path: pathlib.Path) -> dict[str, Any]:
    before_probe = load_probe_json(before_path)
    after_probe = load_probe_json(after_path)
    conn_a = sqlite3.connect(":memory:")
    conn_b = sqlite3.connect(":memory:")
    try:
        ingest_probe_to_conn(before_probe, conn_a, source_name=before_path.name)
        ingest_probe_to_conn(after_probe, conn_b, source_name=after_path.name)
        sum_a = summarize_conn(conn_a, top_limit=10)
        sum_b = summarize_conn(conn_b, top_limit=10)
        subs_a, ph_a = _all_aggregates_conn(conn_a)
        subs_b, ph_b = _all_aggregates_conn(conn_b)
    finally:
        conn_a.close()
        conn_b.close()

    def metric_delta(key: str) -> dict[str, Any]:
        a = sum_a[key]
        b = sum_b[key]
        out: dict[str, Any] = {}
        for stat_k in ("p50", "p90", "p99", "max", "mean"):
            va = float(a[stat_k])
            vb = float(b[stat_k])
            d = vb - va
            pct_chg = (100.0 * d / va) if va > 0 else 0.0
            out[stat_k] = {
                "before": round(va, 3),
                "after": round(vb, 3),
                "delta_ms": round(d, 3),
                "delta_pct": round(pct_chg, 2),
            }
        return out

    na = max(1, sum_a["frames_count"])
    nb = max(1, sum_b["frames_count"])

    def attr_deltas(map_a: dict[str, float], map_b: dict[str, float]) -> list[dict[str, Any]]:
        names = sorted(set(map_a) | set(map_b))
        rows = []
        for name in names:
            ta = map_a.get(name, 0.0)
            tb = map_b.get(name, 0.0)
            ma = ta / na
            mb = tb / nb
            rows.append({
                "name": name,
                "before_total_ms": round(ta, 3),
                "after_total_ms": round(tb, 3),
                "delta_total_ms": round(tb - ta, 3),
                "before_mean_ms": round(ma, 3),
                "after_mean_ms": round(mb, 3),
                "delta_mean_ms": round(mb - ma, 3),
            })
        rows.sort(key=lambda r: (-abs(r["delta_mean_ms"]), r["name"]))
        return rows

    stall_deltas = {
        k: {
            "before": sum_a["stalls"][k],
            "after": sum_b["stalls"][k],
            "delta": sum_b["stalls"][k] - sum_a["stalls"][k],
        }
        for k in ("100_300", "over_300", "over_16_67", "over_33")
    }

    return {
        "before_frames": sum_a["frames_count"],
        "after_frames": sum_b["frames_count"],
        "before_work_done": sum_a["work_done"],
        "after_work_done": sum_b["work_done"],
        "before_errors": sum_a["errors"],
        "after_errors": sum_b["errors"],
        "frame_deltas": metric_delta("frame"),
        "main_deltas": metric_delta("main"),
        "render_wait_deltas": metric_delta("render_wait"),
        "stall_deltas": stall_deltas,
        "subsystem_deltas": attr_deltas(subs_a, subs_b),
        "contributor_deltas": attr_deltas(ph_a, ph_b),
    }


_COMMENT_LINE_RE = re.compile(r"--[^\n]*")
_COMMENT_BLOCK_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
_FORBIDDEN_SQL_RE = re.compile(
    r"\b(PRAGMA|INSERT|UPDATE|DELETE|REPLACE|DROP|ALTER|CREATE|ATTACH|DETACH|VACUUM|REINDEX|BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE|ANALYZE|EXPLAIN|LOAD_EXTENSION)\b",
    re.IGNORECASE,
)


def _strip_sql_strings_and_comments(sql: str) -> str:
    """Remove SQL comments and string literal contents for structural validation."""
    no_block = _COMMENT_BLOCK_RE.sub(" ", sql)
    no_line = _COMMENT_LINE_RE.sub(" ", no_block)
    # Replace single- and double-quoted literals so semicolons/keywords inside strings don't false-positive.
    cleaned = re.sub(r"'(?:''|[^'])*'", "''", no_line)
    cleaned = re.sub(r'"(?:""|[^"])*"', '""', cleaned)
    return cleaned.strip()


def validate_readonly_sql(sql: str) -> str:
    """Validate that SQL is strictly a single read-only SELECT (or WITH ... SELECT) query."""
    if not sql or not sql.strip():
        raise ValueError("Empty SQL query")
    cleaned = _strip_sql_strings_and_comments(sql)
    if cleaned.endswith(";"):
        cleaned = cleaned[:-1].strip()
    if ";" in cleaned:
        raise ValueError("Multiple SQL statements are not allowed")
    if not re.match(r"^(?:SELECT|WITH)\b", cleaned, re.IGNORECASE):
        raise ValueError("Only read-only SELECT queries are permitted")
    if _FORBIDDEN_SQL_RE.search(cleaned):
        raise ValueError("Forbidden SQL keyword detected; only read-only SELECT queries are permitted")
    return sql.strip().rstrip(";")


def run_readonly_sql(conn: sqlite3.Connection, sql: str) -> dict[str, Any]:
    validated = validate_readonly_sql(sql)
    allowed_actions = {sqlite3.SQLITE_SELECT, sqlite3.SQLITE_READ, sqlite3.SQLITE_FUNCTION}

    def authorizer(action: int, arg1: str | None, arg2: str | None, _db: str | None, _trig: str | None) -> int:
        if action not in allowed_actions:
            return sqlite3.SQLITE_DENY
        if action == sqlite3.SQLITE_FUNCTION and arg2 and arg2.lower() == "load_extension":
            return sqlite3.SQLITE_DENY
        return sqlite3.SQLITE_OK

    conn.set_authorizer(authorizer)
    try:
        cur = conn.execute(validated)
        cols = [d[0] for d in (cur.description or [])]
        rows = [list(r) for r in cur.fetchall()]
    except sqlite3.Error as exc:
        raise ValueError(f"SQL query failed: {exc}") from exc
    finally:
        conn.set_authorizer(None)
    return {"columns": cols, "rows": rows, "row_count": len(rows)}


def _open_conn_from_args(args: argparse.Namespace, positional_probe: str | None) -> tuple[sqlite3.Connection, bool]:
    """Open either --db (read-only) or ingest probe.json into an in-memory DB. Returns (conn, should_close)."""
    if args.db and not positional_probe:
        return _open_readonly_db(pathlib.Path(args.db)), True
    probe_file = pathlib.Path(positional_probe) if positional_probe else None
    if probe_file is None:
        raise ValueError("Provide either a <probe.json> path or --db <file.sqlite>")
    probe = load_probe_json(probe_file)
    conn = sqlite3.connect(":memory:")
    ingest_probe_to_conn(probe, conn, source_name=probe_file.name)
    return conn, True


def _format_summary(s: dict[str, Any]) -> str:
    f = s["frame"]
    m = s["main"]
    w = s["render_wait"]
    st = s["stalls"]
    lines = [
        f"frames: {s['frames_count']} (work_done={s['work_done']}, errors={s['errors']}, dropped={s['dropped']})",
        f"  frame       p50 {f['p50']:7.2f}  p90 {f['p90']:7.2f}  p99 {f['p99']:7.2f}  max {f['max']:8.2f} ms",
        f"  main        p50 {m['p50']:7.2f}  p90 {m['p90']:7.2f}  p99 {m['p99']:7.2f}  max {m['max']:8.2f} ms",
        f"  render_wait p50 {w['p50']:7.2f}  p90 {w['p90']:7.2f}  p99 {w['p99']:7.2f}  max {w['max']:8.2f} ms",
        f"stalls: >16.67ms={st['over_16_67']}  >33ms={st['over_33']}  100-300ms={st['100_300']}  >300ms={st['over_300']}",
        "top-5 subsystems:",
    ]
    for sub in s["top_subsystems"]:
        lines.append(
            f"  {sub['name']:<24} {sub['total_ms']:9.2f} ms total  ({sub['share_pct']:5.2f}% of frame time, mean {sub['mean_ms']:.3f} ms, max {sub['max_ms']:.2f} ms)"
        )
    lines.append("top w_*/flush/present/ap_deferred contributors:")
    for c in s["top_contributors"]:
        lines.append(
            f"  {c['name']:<24} {c['total_ms']:9.2f} ms total  ({c['share_pct']:5.2f}% of frame time, mean {c['mean_ms']:.3f} ms, max {c['max_ms']:.2f} ms)"
        )
    return "\n".join(lines)


def _format_top_frames(rows: list[dict[str, Any]]) -> str:
    lines = [f"top {len(rows)} worst frames:"]
    for r in rows:
        lines.append(
            f"  frame #{r['frame_idx']:<5} {r['frame_ms']:7.2f} ms (main {r['main_ms']:.2f}, wait {r['render_wait_ms']:.2f}, tick {r['server_tick']}) "
            f"subs={json.dumps(r['subsystems'])} phases={json.dumps(r['phases'])}"
        )
    return "\n".join(lines)


def _format_diff(d: dict[str, Any]) -> str:
    lines = [
        f"diff: frames {d['before_frames']} -> {d['after_frames']}, work_done {d['before_work_done']} -> {d['after_work_done']}, "
        f"errors {d['before_errors']} -> {d['after_errors']}"
    ]
    for metric_key in ("frame_deltas", "main_deltas", "render_wait_deltas"):
        lines.append(f"{metric_key}:")
        for stat_k, v in d[metric_key].items():
            lines.append(
                f"  {stat_k:<4}: {v['before']:8.3f} -> {v['after']:8.3f} ms (delta {v['delta_ms']:+8.3f} ms, {v['delta_pct']:+6.2f}%)"
            )
    lines.append("stalls:")
    for sk, sv in d["stall_deltas"].items():
        lines.append(f"  {sk:<10}: {sv['before']} -> {sv['after']} ({sv['delta']:+d})")
    lines.append("top subsystem deltas (by |mean delta|):")
    for row in d["subsystem_deltas"][:10]:
        lines.append(
            f"  {row['name']:<24} mean {row['before_mean_ms']:6.3f} -> {row['after_mean_ms']:6.3f} ms ({row['delta_mean_ms']:+7.3f} ms)"
        )
    lines.append("top contributor deltas (by |mean delta|):")
    for row in d["contributor_deltas"][:10]:
        lines.append(
            f"  {row['name']:<24} mean {row['before_mean_ms']:6.3f} -> {row['after_mean_ms']:6.3f} ms ({row['delta_mean_ms']:+7.3f} ms)"
        )
    return "\n".join(lines)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Zenith trace forensics (SQLite reduction, summary, diff, read-only SQL).")
    ap.add_argument("--ingest", default="", help="Ingest <probe.json> into --db <out.sqlite>")
    ap.add_argument("--db", default="", help="SQLite DB path (output for --ingest, input for --summary/--top-frames/--sql)")
    ap.add_argument("--summary", action="store_true", help="Print compact forensic summary of <probe.json> or --db")
    ap.add_argument("--top-frames", type=int, default=None, metavar="N", help="Print worst N frames with subsystem attribution")
    ap.add_argument("--diff", nargs=2, metavar=("BEFORE_PROBE", "AFTER_PROBE"), help="Paired percentile + subsystem delta")
    ap.add_argument("--sql", default="", help="Run read-only SELECT query against --db or <probe.json>")
    ap.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    ap.add_argument("inputs", nargs="*", help="Optional <probe.json> path for --summary, --top-frames, or --sql")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    positional = args.inputs[0] if args.inputs else None

    try:
        modes = sum([
            bool(args.ingest),
            bool(args.summary),
            args.top_frames is not None,
            bool(args.diff),
            bool(args.sql),
        ])
        if modes == 0:
            raise ValueError("Specify one of --ingest, --summary, --top-frames, --diff, or --sql")
        if modes > 1:
            raise ValueError("Specify only one action per invocation")

        if args.ingest:
            if not args.db:
                raise ValueError("--ingest requires --db <out.sqlite>")
            result = ingest_file(pathlib.Path(args.ingest), pathlib.Path(args.db))
            if args.json:
                print(json.dumps(result, indent=2))
            else:
                print(f"ingested {result['frames']} frames into {result['db']} (work_done={result['work_done']}, errors={result['errors']}, dropped={result['dropped']})")
            return 0

        if args.diff:
            result = diff_probes(pathlib.Path(args.diff[0]), pathlib.Path(args.diff[1]))
            if args.json:
                print(json.dumps(result, indent=2))
            else:
                print(_format_diff(result))
            return 0

        conn, should_close = _open_conn_from_args(args, positional)
        try:
            if args.summary:
                result = summarize_conn(conn)
                if args.json:
                    print(json.dumps(result, indent=2))
                else:
                    print(_format_summary(result))
                return 0

            if args.top_frames is not None:
                rows = top_frames_conn(conn, args.top_frames)
                if args.json:
                    print(json.dumps({"top_frames": rows}, indent=2))
                else:
                    print(_format_top_frames(rows))
                return 0

            if args.sql:
                result = run_readonly_sql(conn, args.sql)
                if args.json:
                    print(json.dumps(result, indent=2))
                else:
                    print("\t".join(result["columns"]))
                    for r in result["rows"]:
                        print("\t".join("" if v is None else str(v) for v in r))
                return 0
        finally:
            if should_close:
                conn.close()

    except ValueError as exc:
        if args.json:
            print(json.dumps({"error": str(exc)}, indent=2), file=sys.stderr)
        else:
            print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
