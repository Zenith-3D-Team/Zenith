"""Offline analyzer for Section 6 paired AB/BA/ABC bridge-034 runs.

Parses trial directories containing `run.json`, `report.json`, optional `radius.json`,
`bridge_save_start.txt`, `bridge_save_end.txt`, and optional `factorio.log` / trace JSON,
computes median and worst paired deltas without dropping slow or invalid trials, and
enforces Section 6 rejection flags.
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import statistics
import sys
from dataclasses import dataclass
from typing import Any

RE_SWITCH_DUMP = re.compile(r"^\[Zenith\]\s+(belt simulation switches|performance switches):\s*(.+)$")
RE_WORK_BUDGET = re.compile(r"^\[Zenith\]\s+work budget\s+(\d+)\s+units a tick;\s*queues:\s*(.+)$")
RE_DURATION = re.compile(r"^\[Zenith\]\s+([A-Za-z0-9_.:-]+):\s+Duration:\s*([-+]?\d+(?:\.\d+)?)\s*ms(?:\s+per\s+tick)?")
RE_GC_PACE = re.compile(
    r"^\[Zenith\]\s+gc_pace:\s*\w+,\s*heap\s+([\d.]+)\s+MB,\s*after a cycle\s+([\d.]+)\s+MB,\s*([\d.]+)\s+KB a tick allocated"
)
RE_BS_COUNTS = re.compile(r"^\[Zenith\]\s+bs counts\s+(\d+):\s*(.+)$")
RE_PROF_ALLOC = re.compile(r"^\[Zenith\]\s+profile alloc\s+\[(\d+)\.\.(\d+)\]\s+\(KB/tick\):\s*(.+)$")
RE_PROF_CB = re.compile(r"^\[Zenith\]\s+profile callbacks\s+\[(\d+)\.\.(\d+)\]:\s*(.+)$")
RE_PROF_KV = re.compile(r"^\[Zenith\]\s+profile (counts|max)\s+\[(\d+)\.\.(\d+)\]:\s*(.+)$")
RE_PROF_WINDOW = re.compile(r"^\[Zenith\]\s+profile window\s+\[(\d+)\.\.(\d+)\]\s+\((\d+)\s+ticks\):")
RE_F3D_TRACE = re.compile(r"f3dtrace\s+(\d+)\s+([A-Za-z0-9_.:-]+)\s+Duration:\s*([-+]?\d+(?:\.\d+)?)\s*ms")
RE_KV_NUM = re.compile(r"([A-Za-z0-9_.:-]+)=([-+]?\d+(?:\.\d+)?)")
RE_SWITCH_TOK = re.compile(r"^([A-Za-z0-9_]+)\s+(on|off|[-+]?\d+(?:\.\d+)?)(?:\s*\(set\))?$")
RE_TRIAL_SUFFIX = re.compile(r"^(.+?)[_-]([ABCabc])$")

CUMULATIVE_KEYS = frozenset({
    "dc_api_total", "read", "checked", "det_corrections", "corr_bre_light",
    "corr_bre_full", "corr_cert_audit", "sxp_reads", "stale_corrections",
    "stale_replies", "cb_craft_total", "cb_craft_tracked", "cb_craft_offview",
    "scans", "scan_delta", "scan_retain_chunks",
    "cert_watch_skip", "cert_pf_defer", "anchor_chest_audits", "anchor_chest_skipped",
    "anchor_craft_wakes", "lamp_sig_skips", "map_rechart_skipped",
    "scans_retained", "resumes", "cache_hits", "cache_misses",
})
AGE_KEYS = ("age_sched_max", "age_bre_max", "age_scan_max", "max_oldest_age", "oldest_age")


@dataclass(frozen=True)
class MetricSpec:
    key: str
    label: str
    unit: str
    better: str


METRICS: tuple[MetricSpec, ...] = (
    MetricSpec("bridge_ms", "bridge", "ms/t", "low"),
    MetricSpec("gc_ms", "GC", "ms/t", "low"),
    MetricSpec("transport_ms", "transport", "ms/t", "low"),
    MetricSpec("total_update_ms", "total_update", "ms/t", "low"),
    MetricSpec("tick_p95_ms", "tick_p95", "ms", "low"),
    MetricSpec("tick_p99_ms", "tick_p99", "ms", "low"),
    MetricSpec("ups_avg", "ups_avg", "UPS", "high"),
    MetricSpec("ups_min", "ups_min", "UPS", "high"),
    MetricSpec("fps_low1", "fps_low1", "FPS", "high"),
    MetricSpec("alloc_bytes_per_tick", "alloc_bytes", "B/t", "low"),
    MetricSpec("dc_api_total", "dc_api_total", "calls", "low"),
    MetricSpec("queued_work_age_max", "queued_work_age", "ticks", "low"),
    MetricSpec("stale_corrections", "stale_corrections", "count", "low"),
    MetricSpec("cb_outside_view_ms", "cb_outside_view_ms", "ms/t", "low"),
    MetricSpec("cb_outside_view_calls", "cb_outside_view_calls", "calls", "low"),
)


def _fnum(v: Any) -> float | None:
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, (int, float)):
        val = float(v)
        return val if math.isfinite(val) else None
    try:
        val = float(v)
        return val if math.isfinite(val) else None
    except (TypeError, ValueError):
        return None


def _percentile(samples: list[float], q: float) -> float | None:
    if not samples:
        return None
    ordered = sorted(samples)
    idx = min(len(ordered) - 1, max(0, math.ceil(q * len(ordered)) - 1))
    return ordered[idx]


def _read_json(path: pathlib.Path) -> dict[str, Any] | None:
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
        return data if isinstance(data, dict) else {"_list": data}
    except (OSError, json.JSONDecodeError):
        return None


def _parse_switches_text(text: str, out: dict[str, str]) -> None:
    for line in text.splitlines():
        m = RE_SWITCH_DUMP.match(line.strip())
        if not m:
            continue
        for tok in m.group(2).split(","):
            sm = RE_SWITCH_TOK.match(tok.strip())
            if sm:
                out[sm.group(1)] = sm.group(2)


def _parse_save_log(path: pathlib.Path) -> dict[str, Any]:
    data: dict[str, Any] = {
        "exists": path.is_file(), "switches": {}, "durations": {},
        "queues": {}, "bs_counts": {}, "bs_tick": None,
        "gc_alloc_kb": None, "gc_heap_mb": None, "gc_post_mb": None,
        "prof_alloc": {}, "has_prof_alloc": False,
        "prof_callbacks": {}, "prof_counts": {},
        "prof_max": {}, "prof_ticks": None, "prof_t0": None, "prof_t1": None,
        "errors": [],
    }
    if not path.is_file():
        return data
    text = path.read_text(encoding="utf-8", errors="replace")
    _parse_switches_text(text, data["switches"])
    for raw in text.splitlines():
        line = raw.strip()
        if "[Zenith] ERROR:" in line:
            data["errors"].append(line)
        _parse_save_line(line, data)
    return data


def _parse_save_line(line: str, data: dict[str, Any]) -> None:
    if dm := RE_DURATION.match(line):
        data["durations"][dm.group(1)] = float(dm.group(2))
    elif gm := RE_GC_PACE.match(line):
        data["gc_heap_mb"] = float(gm.group(1))
        data["gc_post_mb"] = float(gm.group(2))
        data["gc_alloc_kb"] = float(gm.group(3))
    elif wm := RE_WORK_BUDGET.match(line):
        for part in wm.group(2).split(","):
            toks = [t.strip(":") for t in part.strip().split()]
            if len(toks) == 2 and _fnum(toks[1]) is not None:
                data["queues"][toks[0]] = float(toks[1])
    elif bm := RE_BS_COUNTS.match(line):
        data["bs_tick"] = int(bm.group(1))
        for k, v in RE_KV_NUM.findall(bm.group(2)):
            data["bs_counts"][k] = float(v)
    elif pm := RE_PROF_WINDOW.match(line):
        data["prof_t0"] = int(pm.group(1))
        data["prof_t1"] = int(pm.group(2))
        data["prof_ticks"] = int(pm.group(3))
    elif pa := RE_PROF_ALLOC.match(line):
        data["has_prof_alloc"] = True
        data["prof_alloc"].clear()
        if pa.group(3).strip() != "none":
            for k, v in RE_KV_NUM.findall(pa.group(3)):
                data["prof_alloc"][k] = float(v)
    elif pc := RE_PROF_CB.match(line):
        for k, v in RE_KV_NUM.findall(pc.group(3)):
            data["prof_callbacks"][k] = float(v)
    elif pk := RE_PROF_KV.match(line):
        bucket = data["prof_max"] if pk.group(1) == "max" else data["prof_counts"]
        for k, v in RE_KV_NUM.findall(pk.group(4)):
            bucket[k] = float(v)


def _parse_factorio_log(path: pathlib.Path, start_tick: int | None = None,
                        end_tick: int | None = None) -> dict[str, Any]:
    out: dict[str, Any] = {"total_ms": [], "buckets": {}, "errors": []}
    if not path.is_file():
        return out
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if "[Zenith] ERROR:" in raw:
            out["errors"].append(raw.strip())
        m = RE_F3D_TRACE.search(raw)
        if m:
            tick_n = int(m.group(1))
            if start_tick is not None and tick_n < start_tick:
                continue
            if end_tick is not None and tick_n > end_tick:
                continue
            mod, val = m.group(2), float(m.group(3))
            if mod in ("TOTAL", "whole_tick"):
                out["total_ms"].append(val)
            else:
                out["buckets"].setdefault(mod, []).append(val)
    return out


def _collect_raw_tick_samples(run_j: dict[str, Any] | None, rep_j: dict[str, Any] | None,
                              flog: dict[str, Any], trial_dir: pathlib.Path) -> list[float]:
    samples: list[float] = list(flog["total_ms"])
    for obj in (run_j, rep_j, _read_json(trial_dir / "c1.json"), _read_json(trial_dir / "ticks.json")):
        if not isinstance(obj, dict):
            continue
        for k in ("tick_samples", "tick_ms_samples", "frame_times_ms", "frame_ms"):
            arr = obj.get(k)
            if isinstance(arr, list):
                samples.extend(x for x in (_fnum(v) for v in arr) if x is not None)
    return samples


def _extract_radius_info(trial_dir: pathlib.Path, run_j: dict[str, Any] | None,
                         rep_j: dict[str, Any] | None) -> dict[str, Any]:
    rad_j = _read_json(trial_dir / "radius.json") or {}
    req = _fnum(rad_j.get("req_radius")) or _fnum(rad_j.get("radius"))
    pub = _fnum(rad_j.get("pub_radius"))
    for src in (run_j, rep_j):
        if not isinstance(src, dict):
            continue
        rad_sub = src.get("radius") if isinstance(src.get("radius"), dict) else src
        req = req if req is not None else (_fnum(rad_sub.get("req_radius")) or _fnum(rad_sub.get("requested")))
        pub = pub if pub is not None else (_fnum(rad_sub.get("pub_radius")) or _fnum(rad_sub.get("published")))
    mismatches = []
    for s in rad_j.get("samples", []) if isinstance(rad_j.get("samples"), list) else []:
        if not isinstance(s, dict):
            continue
        sr, sp = _fnum(s.get("requested")), _fnum(s.get("published"))
        if sr is not None and (sp is None or sp != sr):
            mismatches.append({"tick": s.get("tick"), "req": sr, "pub": sp})
        if req is None and sr is not None:
            req = sr
        if sp is not None:
            pub = sp
    if req is not None and pub is not None and pub != req:
        mismatches.append({"tick": "summary", "req": req, "pub": pub})
    return {"req_radius": req, "pub_radius": pub, "mismatches": mismatches}


def _collect_switches(run_j: dict[str, Any] | None, start: dict[str, Any], end: dict[str, Any]) -> dict[str, str]:
    switches: dict[str, str] = {}
    if isinstance(run_j, dict):
        bs = run_j.get("bridge_state")
        if isinstance(bs, dict):
            for text in bs.values():
                if isinstance(text, str):
                    _parse_switches_text(text, switches)
        if isinstance(run_j.get("switches"), dict):
            for k, v in run_j["switches"].items():
                switches[str(k)] = "on" if v is True else ("off" if v is False else str(v))
    switches.update(start["switches"])
    switches.update(end["switches"])
    return switches


def _row_perf_summary(rep_j: dict[str, Any] | None, run_j: dict[str, Any] | None) -> dict[str, Any]:
    rows: list[dict[str, Any]] = []
    if isinstance(rep_j, dict) and isinstance(rep_j.get("rows"), list):
        rows.extend(r for r in rep_j["rows"] if isinstance(r, dict))
    for src in (rep_j, run_j):
        if not isinstance(src, dict) or not isinstance(src.get("stations"), dict):
            continue
        for st_name, st in src["stations"].items():
            if not isinstance(st, dict):
                continue
            val = st.get("validity") if isinstance(st.get("validity"), dict) else {}
            ups = val.get("ups") if isinstance(val.get("ups"), dict) else {}
            fps = val.get("fps") if isinstance(val.get("fps"), dict) else {}
            rows.append({
                "station": st_name, "ups_avg": ups.get("avg"), "ups_min": ups.get("min"),
                "fps_avg": fps.get("avg"), "fps_low1": fps.get("low1"), "fps_low01": fps.get("low01"),
                "slow_pct": fps.get("slow_pct"), "over2x": fps.get("over2x"),
                "why": val.get("why"), "materials": (st.get("matched_bus") or {}).get("materials"),
                "wrong_materials": st.get("wrong_materials"),
            })
    return _aggregate_rows(rows)


def _aggregate_rows(rows: list[dict[str, Any]]) -> dict[str, Any]:
    def vals(key: str) -> list[float]:
        return [x for x in (_fnum(r.get(key)) for r in rows) if x is not None]

    materials = None
    for r in rows:
        if r.get("materials") is not None:
            materials = r.get("materials")
    whys = [str(r["why"]) for r in rows if r.get("why")]
    verdicts = [str(r["verdict"]) for r in rows if r.get("verdict")]
    failed_gates = [g for r in rows for g in (r.get("verdict_gates") or []) if g]
    return {
        "ups_avg": statistics.mean(vals("ups_avg")) if vals("ups_avg") else None,
        "ups_min": min(vals("ups_min")) if vals("ups_min") else None,
        "fps_avg": statistics.mean(vals("fps_avg")) if vals("fps_avg") else None,
        "fps_low1": min(vals("fps_low1")) if vals("fps_low1") else None,
        "slow_pct": max(vals("slow_pct")) if vals("slow_pct") else None,
        "over2x": max(vals("over2x")) if vals("over2x") else 0.0,
        "holes": sum(vals("holes")) + sum(vals("holes_any")),
        "backward": sum(vals("backward")) + sum(vals("setbacks")),
        "frozen_pct": max(vals("frozen_pct")) if vals("frozen_pct") else 0.0,
        "wrong_materials": sum(vals("wrong_materials")) + sum(vals("material_mismatches")),
        "materials": materials,
        "whys": whys,
        "verdicts": verdicts,
        "failed_gates": failed_gates,
    }


def _counter_deltas(start: dict[str, Any], end: dict[str, Any]) -> dict[str, float]:
    out: dict[str, float] = {}
    s_map, e_map = start["bs_counts"], end["bs_counts"]
    all_keys = set(s_map) | set(e_map) | set(end["prof_counts"])
    for k in all_keys:
        if k in end["prof_counts"] and k not in e_map:
            out[k] = end["prof_counts"][k]
            continue
        ev, sv = e_map.get(k), s_map.get(k)
        if ev is None:
            continue
        out[k] = max(0.0, ev - sv) if (sv is not None and k in CUMULATIVE_KEYS) else ev
    return out


def _compute_trial_metrics(run_j: dict[str, Any] | None, rep_j: dict[str, Any] | None,
                           start: dict[str, Any], end: dict[str, Any],
                           flog: dict[str, Any], tick_samples: list[float]) -> dict[str, Any]:
    dur = dict(end["durations"]) if end["durations"] else dict(start["durations"])
    rows = _row_perf_summary(rep_j, run_j)
    deltas = _counter_deltas(start, end)
    bridge_ms = dur.get("bridge")
    gc_ms = dur.get("gc")
    transport_ms = dur.get("transport") if dur.get("transport") is not None else dur.get("tr.udp")
    total_ms = dur["TOTAL"] if dur.get("TOTAL") is not None else dur.get("whole_tick")
    if total_ms is None and tick_samples:
        total_ms = statistics.mean(tick_samples)
    if total_ms is None and bridge_ms is not None:
        total_ms = bridge_ms + (gc_ms or 0.0)
    tick_p95, tick_p99 = _extract_tick_percentiles(run_j, rep_j, tick_samples)
    alloc_bytes = _extract_alloc_bytes(run_j, rep_j, start, end)
    age_max, age_growth = _extract_age_stats(start, end)
    queue_growth = _extract_queue_growth(start, end)
    stale_corr = _extract_stale_corrections(deltas, rep_j)
    cb_ms, cb_calls = _extract_cb_outside_view(dur, end, deltas)
    return {
        "bridge_ms": bridge_ms, "gc_ms": gc_ms, "transport_ms": transport_ms,
        "total_update_ms": total_ms, "tick_p95_ms": tick_p95, "tick_p99_ms": tick_p99,
        "ups_avg": rows["ups_avg"], "ups_min": rows["ups_min"], "fps_low1": rows["fps_low1"],
        "slow_pct": rows["slow_pct"], "over2x": rows["over2x"], "alloc_bytes_per_tick": alloc_bytes,
        "dc_api_total": deltas.get("dc_api_total"), "queued_work_age_max": age_max,
        "age_growth": age_growth, "queue_growth": queue_growth,
        "stale_corrections": stale_corr, "cb_outside_view_ms": cb_ms,
        "cb_outside_view_calls": cb_calls, "rows": rows, "counters": deltas,
    }


def _extract_tick_percentiles(run_j: dict[str, Any] | None, rep_j: dict[str, Any] | None,
                              tick_samples: list[float]) -> tuple[float | None, float | None]:
    p95 = _percentile(tick_samples, 0.95)
    p99 = _percentile(tick_samples, 0.99)
    for src in (rep_j, run_j):
        if not isinstance(src, dict):
            continue
        tm = src.get("tick_ms") if isinstance(src.get("tick_ms"), dict) else src
        p95 = p95 if p95 is not None else _fnum(tm.get("p95")) or _fnum(tm.get("tick_p95_ms"))
        p99 = p99 if p99 is not None else _fnum(tm.get("p99")) or _fnum(tm.get("tick_p99_ms"))
    return p95, p99


def _extract_alloc_bytes(run_j: dict[str, Any] | None, rep_j: dict[str, Any] | None,
                         start: dict[str, Any], end: dict[str, Any]) -> float | None:
    if end.get("has_prof_alloc"):
        return sum(end["prof_alloc"].values()) * 1024.0
    if start.get("has_prof_alloc"):
        return sum(start["prof_alloc"].values()) * 1024.0
    gc_kb = end["gc_alloc_kb"] if end["gc_alloc_kb"] is not None else start["gc_alloc_kb"]
    if gc_kb is not None:
        return gc_kb * 1024.0
    for src in (rep_j, run_j):
        if isinstance(src, dict) and _fnum(src.get("alloc_bytes_per_tick")) is not None:
            return _fnum(src.get("alloc_bytes_per_tick"))
    return None


def _pick_num(a: float | None, b: float | None) -> float | None:
    return a if a is not None else b


def _extract_age_stats(start: dict[str, Any], end: dict[str, Any]) -> tuple[float | None, float]:
    end_vals, growth = [], 0.0
    for k in AGE_KEYS:
        ev = _pick_num(end["bs_counts"].get(k), end["prof_max"].get(k))
        sv = _pick_num(start["bs_counts"].get(k), start["prof_max"].get(k))
        if ev is not None:
            end_vals.append(ev)
            if sv is not None:
                growth = max(growth, ev - sv)
    return (max(end_vals) if end_vals else None), growth


def _extract_queue_growth(start: dict[str, Any], end: dict[str, Any]) -> float:
    growth = 0.0
    for qk, ev in end["queues"].items():
        sv = start["queues"].get(qk)
        if sv is not None:
            growth = max(growth, ev - sv)
    for k, ev in end["bs_counts"].items():
        if k.startswith("que") or k.endswith("_que") or k == "sched_held" or k.endswith("_left"):
            sv = start["bs_counts"].get(k)
            if sv is not None:
                growth = max(growth, ev - sv)
    return growth


def _extract_stale_corrections(deltas: dict[str, float], rep_j: dict[str, Any] | None) -> float | None:
    if "stale_corrections" in deltas:
        return deltas["stale_corrections"]
    if "det_corrections" in deltas:
        return deltas["det_corrections"]
    parts = [deltas[k] for k in ("corr_bre_light", "corr_bre_full", "corr_cert_audit", "stale_replies") if k in deltas]
    if parts:
        return sum(parts)
    if isinstance(rep_j, dict) and _fnum(rep_j.get("stale_corrections")) is not None:
        return _fnum(rep_j.get("stale_corrections"))
    return None


def _extract_cb_outside_view(dur: dict[str, float], end: dict[str, Any],
                             deltas: dict[str, float]) -> tuple[float | None, float | None]:
    ms_keys = [v for k, v in dur.items() if k.startswith("cb.") or "offview" in k or "outside_view" in k]
    if ms_keys:
        cb_ms: float | None = sum(ms_keys)
    elif deltas.get("cb_offview_ms") is not None:
        cb_ms = deltas["cb_offview_ms"]
    else:
        cb_ms = end["prof_counts"].get("cb_offview_ms")
    calls = None
    if deltas.get("cb_craft_offview") is not None:
        calls = deltas["cb_craft_offview"]
    elif end["prof_callbacks"]:
        ov_cb = [v for k, v in end["prof_callbacks"].items() if "offview" in k or "outside" in k]
        calls = sum(ov_cb) if ov_cb else sum(end["prof_callbacks"].values())
    return cb_ms, calls


def _evaluate_trial_rejections(trial: dict[str, Any], args: argparse.Namespace) -> list[tuple[str, str]]:
    flags: list[tuple[str, str]] = []
    m, rad, rows = trial["metrics"], trial["radius"], trial["metrics"]["rows"]
    if rad["mismatches"]:
        flags.append(("INVALID_RADIUS", f"pub_radius != req_radius ({rad['mismatches'][0]})"))
    if m["slow_pct"] is not None and m["slow_pct"] > args.slow_pct_max:
        flags.append(("SLOW_FRAME_VIOLATION", f"slow_pct={m['slow_pct']:.2f}% > {args.slow_pct_max:.2f}%"))
    if m["tick_p99_ms"] is not None and m["tick_p99_ms"] > args.p99_max_ms:
        flags.append(("SLOW_FRAME_VIOLATION", f"tick_p99={m['tick_p99_ms']:.2f}ms > {args.p99_max_ms:.2f}ms"))
    if args.p95_max_ms is not None and m["tick_p95_ms"] is not None and m["tick_p95_ms"] > args.p95_max_ms:
        flags.append(("SLOW_FRAME_VIOLATION", f"tick_p95={m['tick_p95_ms']:.2f}ms > {args.p95_max_ms:.2f}ms"))
    if m["ups_min"] is not None and m["ups_min"] < args.min_ups:
        flags.append(("LOW_UPS", f"ups_min={m['ups_min']:.2f} < {args.min_ups:.2f}"))
    if not trial["switches"]:
        flags.append(("MISSING_FLAGS", "no f3d-bs/f3d-perf switch state found"))
    flags.extend(_check_required_flags(trial, args.require_flag))
    if rows["wrong_materials"] > 0:
        flags.append(("WRONG_MATERIALS", f"wrong_materials={rows['wrong_materials']:.0f}"))
    if rows["holes"] > 0:
        flags.append(("HOLES_REGRESSION", f"holes={rows['holes']:.0f}"))
    if rows["backward"] > 0:
        flags.append(("BACKWARD_REGRESSION", f"backward_or_setbacks={rows['backward']:.0f}"))
    if rows["frozen_pct"] > args.frozen_pct_max:
        flags.append(("FROZEN_REGRESSION", f"frozen_pct={rows['frozen_pct']:.2f}% > {args.frozen_pct_max:.2f}%"))
    if m["age_growth"] > args.max_age_growth or (m["queued_work_age_max"] or 0) > args.max_age_ticks or m["queue_growth"] > args.max_queue_growth:
        flags.append(("HIDDEN_BACKLOG", f"age_max={m['queued_work_age_max']} age_growth={m['age_growth']} q_growth={m['queue_growth']}"))
    flags.extend(_check_validity_errors(trial))
    return flags


def _check_required_flags(trial: dict[str, Any], specs: list[str]) -> list[tuple[str, str]]:
    out: list[tuple[str, str]] = []
    arm = trial["arm"]
    for spec in specs:
        scope_arm, rest = (spec.split(":", 1) if ":" in spec else ("", spec))
        if scope_arm and scope_arm.upper() != arm.upper():
            continue
        if "=" not in rest:
            continue
        k, exp = rest.split("=", 1)
        got = trial["switches"].get(k.strip())
        if got != exp.strip():
            out.append(("MISSING_FLAGS", f"{arm} switch {k.strip()} expected={exp.strip()} got={got}"))
    return out


def _check_validity_errors(trial: dict[str, Any]) -> list[tuple[str, str]]:
    out: list[tuple[str, str]] = []
    rep = trial["report"] or {}
    if rep.get("valid") is False or rep.get("pass") is False:
        out.append(("TRIAL_INVALID", f"report valid={rep.get('valid')} pass={rep.get('pass')} why={rep.get('why')}"))
    for why in trial["metrics"]["rows"]["whys"]:
        out.append(("TRIAL_INVALID", f"station validity: {why}"))
    for v in trial["metrics"]["rows"]["verdicts"]:
        if v.upper() in ("FAIL", "INVALID", "ERROR"):
            out.append(("TRIAL_INVALID", f"row verdict={v}"))
    if trial["metrics"]["rows"]["failed_gates"]:
        out.append(("TRIAL_INVALID", f"failed gates={trial['metrics']['rows']['failed_gates']}"))
    if trial["errors"]:
        out.append(("BRIDGE_ERROR", f"{len(trial['errors'])} [Zenith] ERROR line(s): {trial['errors'][0]}"))
    return out


def load_trial(trial_dir: pathlib.Path, arm: str, args: argparse.Namespace) -> dict[str, Any]:
    run_j = _read_json(trial_dir / "run.json")
    rep_j = _read_json(trial_dir / "report.json")
    start = _parse_save_log(trial_dir / "bridge_save_start.txt")
    end = _parse_save_log(trial_dir / "bridge_save_end.txt")
    flog = _parse_factorio_log(trial_dir / "factorio.log", start_tick=end.get("prof_t0"), end_tick=end.get("prof_t1"))
    tick_samples = _collect_raw_tick_samples(run_j, rep_j, flog, trial_dir)
    metrics = _compute_trial_metrics(run_j, rep_j, start, end, flog, tick_samples)
    trial = {
        "dir": str(trial_dir), "name": trial_dir.name, "arm": arm.upper(),
        "run": run_j, "report": rep_j, "switches": _collect_switches(run_j, start, end),
        "client_args": (run_j or {}).get("client_args") or [],
        "radius": _extract_radius_info(trial_dir, run_j, rep_j),
        "metrics": metrics, "errors": start["errors"] + end["errors"] + flog["errors"],
        "started_at": (run_j or {}).get("started_at"),
    }
    raw_flags = _evaluate_trial_rejections(trial, args)
    trial["rejection_flags"] = sorted({code for code, _ in raw_flags})
    trial["rejection_details"] = [f"{code}: {msg}" for code, msg in raw_flags]
    trial["rejected"] = bool(raw_flags)
    return trial


def _infer_pair_order(arms: dict[str, dict[str, Any]]) -> str:
    a, b = arms.get("A"), arms.get("B")
    for obj in (a, b):
        if obj and isinstance(obj.get("run"), dict) and obj["run"].get("order") in ("AB", "BA"):
            return str(obj["run"]["order"])
    if a and b and a.get("started_at") and b.get("started_at"):
        return "AB" if str(a["started_at"]) <= str(b["started_at"]) else "BA"
    return "unknown"


def _compare_pair_arms(pair_id: str, base: dict[str, Any], cand: dict[str, Any], order: str,
                       require_distinct_flags: bool = False) -> dict[str, Any]:
    bm, cm = base["metrics"], cand["metrics"]
    deltas: dict[str, dict[str, float | None]] = {}
    for spec in METRICS:
        bv, cv = _fnum(bm.get(spec.key)), _fnum(cm.get(spec.key))
        delta = (cv - bv) if (bv is not None and cv is not None) else None
        pct = (delta / bv * 100.0) if (delta is not None and bv not in (None, 0.0)) else None
        deltas[spec.key] = {"base": bv, "cand": cv, "delta": delta, "pct": pct}
    pair_flags: list[tuple[str, str]] = []
    if base["rejected"]:
        pair_flags.extend((f"BASE_{c}", d) for c, d in zip(base["rejection_flags"], base["rejection_details"]))
    if cand["rejected"]:
        pair_flags.extend((f"CAND_{c}", d) for c, d in zip(cand["rejection_flags"], cand["rejection_details"]))
    b_mat, c_mat = bm["rows"]["materials"], cm["rows"]["materials"]
    if b_mat is not None and c_mat is not None and b_mat != c_mat:
        pair_flags.append(("WRONG_MATERIALS", f"candidate materials {c_mat} != baseline {b_mat}"))
    if require_distinct_flags and cand["switches"] and base["switches"] and cand["switches"] == base["switches"] and cand["client_args"] == base["client_args"]:
        pair_flags.append(("MISSING_FLAGS", "paired arms have identical switches and client_args"))
    return {
        "pair_id": pair_id, "order": order, "base_arm": base["arm"], "cand_arm": cand["arm"],
        "deltas": deltas,
        "rejection_flags": sorted({c for c, _ in pair_flags}),
        "rejection_details": [f"{c}: {m}" for c, m in pair_flags],
        "rejected": bool(pair_flags),
    }


def _summarize_comparisons(pairs: list[dict[str, Any]]) -> list[dict[str, Any]]:
    rows = []
    for spec in METRICS:
        entries = [(p["pair_id"], p["deltas"][spec.key]["delta"], p["deltas"][spec.key]["pct"]) for p in pairs]
        vals = [(pid, d, pct) for pid, d, pct in entries if d is not None]
        if not vals:
            rows.append({"key": spec.key, "label": spec.label, "unit": spec.unit, "better": spec.better, "n": 0,
                         "median_delta": None, "worst_delta": None, "best_delta": None, "median_pct": None, "worst_pair": None})
            continue
        deltas = [d for _, d, _ in vals]
        pcts = [pct for _, _, pct in vals if pct is not None]
        worst_pair, worst_delta, _ = (max(vals, key=lambda x: x[1]) if spec.better == "low" else min(vals, key=lambda x: x[1]))
        best_delta = min(deltas) if spec.better == "low" else max(deltas)
        rows.append({
            "key": spec.key, "label": spec.label, "unit": spec.unit, "better": spec.better,
            "n": len(vals), "median_delta": statistics.median(deltas),
            "worst_delta": worst_delta, "best_delta": best_delta,
            "median_pct": statistics.median(pcts) if pcts else None, "worst_pair": worst_pair,
        })
    return rows


def _discover_pairs(args: argparse.Namespace) -> list[tuple[str, dict[str, pathlib.Path], str | None]]:
    if args.arm_a and args.arm_b:
        arms = {"A": pathlib.Path(args.arm_a), "B": pathlib.Path(args.arm_b)}
        if args.arm_c:
            arms["C"] = pathlib.Path(args.arm_c)
        return [(args.name or "pair_1", arms, args.order)]
    if args.pair:
        return [_parse_pair_spec(spec) for spec in args.pair]
    root = pathlib.Path(args.dir or ".")
    manifest = _read_json(root / "manifest.json") or _read_json(root / "pairs.json")
    if manifest and isinstance(manifest.get("pairs"), list):
        return _pairs_from_manifest(root, manifest["pairs"])
    grouped: dict[str, dict[str, pathlib.Path]] = {}
    for child in sorted(root.iterdir()):
        if not child.is_dir():
            continue
        if child.name.upper() in ("A", "B", "C"):
            grouped.setdefault(root.name or "run", {})[child.name.upper()] = child
            continue
        m = RE_TRIAL_SUFFIX.match(child.name)
        if m:
            grouped.setdefault(m.group(1), {})[m.group(2).upper()] = child
    return [(pid, arms, None) for pid, arms in sorted(grouped.items()) if "A" in arms and "B" in arms]


def _parse_pair_spec(spec: str) -> tuple[str, dict[str, pathlib.Path], str | None]:
    name, rest = spec.split("=", 1) if "=" in spec else ("pair", spec)
    parts = [p.strip() for p in rest.split(",") if p.strip()]
    if len(parts) < 2:
        raise ValueError(f"Invalid --pair '{spec}'; expected name=armA,armB[,armC]")
    arms = {"A": pathlib.Path(parts[0]), "B": pathlib.Path(parts[1])}
    if len(parts) >= 3:
        arms["C"] = pathlib.Path(parts[2])
    return name, arms, None


def _pairs_from_manifest(root: pathlib.Path, items: list[Any]) -> list[tuple[str, dict[str, pathlib.Path], str | None]]:
    out = []
    for i, item in enumerate(items, 1):
        if not isinstance(item, dict):
            continue
        pid = str(item.get("pair_id") or item.get("scenario") or f"pair_{i}")
        arms: dict[str, pathlib.Path] = {}
        for k in ("A", "B", "C"):
            raw = item.get(k) or item.get(f"arm_{k.lower()}")
            if raw:
                p = pathlib.Path(str(raw))
                arms[k] = p if p.is_absolute() else (root / p)
        if "A" in arms and "B" in arms:
            out.append((pid, arms, item.get("order")))
    return out


def analyze(args: argparse.Namespace) -> dict[str, Any]:
    discovered = _discover_pairs(args)
    if not discovered:
        raise SystemExit("No paired Arm A / Arm B trial directories found.")
    trials, ab_pairs, c_pairs = [], [], []
    base_arm, cand_arm = args.baseline_arm.upper(), args.candidate_arm.upper()
    for pid, arm_dirs, explicit_order in discovered:
        loaded = {ak: load_trial(p, ak, args) for ak, p in sorted(arm_dirs.items())}
        trials.extend(loaded.values())
        order = explicit_order or _infer_pair_order(loaded)
        if base_arm in loaded and cand_arm in loaded:
            ab_pairs.append(_compare_pair_arms(pid, loaded[base_arm], loaded[cand_arm], order, args.require_distinct_flags))
        if "C" in loaded and base_arm in loaded:
            c_pairs.append(_compare_pair_arms(f"{pid} (C vs {base_arm})", loaded[base_arm], loaded["C"], order, args.require_distinct_flags))
    all_rejected = any(p["rejected"] for p in ab_pairs + c_pairs) or any(t["rejected"] for t in trials)
    return {
        "status": "REJECTED" if all_rejected else "PASS",
        "counts": {
            "trials": len(trials), "rejected_trials": sum(1 for t in trials if t["rejected"]),
            "ab_pairs": len(ab_pairs), "rejected_ab_pairs": sum(1 for p in ab_pairs if p["rejected"]),
            "order_AB": sum(1 for p in ab_pairs if p["order"] == "AB"),
            "order_BA": sum(1 for p in ab_pairs if p["order"] == "BA"),
        },
        "ab_summary": _summarize_comparisons(ab_pairs),
        "c_summary": _summarize_comparisons(c_pairs) if c_pairs else [],
        "ab_pairs": ab_pairs,
        "c_pairs": c_pairs,
        "trials": trials,
    }


def _fmt(v: float | None, unit: str = "") -> str:
    if v is None:
        return "n/a"
    if abs(v) >= 100 or unit in ("calls", "count", "B/t"):
        return f"{v:.1f}"
    return f"{v:.3f}"


def _format_summary_table(title: str, rows: list[dict[str, Any]]) -> list[str]:
    lines = [
        f"## {title}",
        "| Metric | Unit | Better | N | Median Delta | Median % | Worst Delta | Worst Pair |",
        "| --- | --- | --- | --- | --- | --- | --- | --- |",
    ]
    for row in rows:
        pct_s = f"{row['median_pct']:+.2f}%" if row["median_pct"] is not None else "n/a"
        lines.append(
            f"| {row['label']} | {row['unit']} | {row['better']} | {row['n']} | "
            f"{_fmt(row['median_delta'], row['unit'])} | {pct_s} | "
            f"{_fmt(row['worst_delta'], row['unit'])} | {row['worst_pair'] or 'n/a'} |"
        )
    return lines


def format_markdown(report: dict[str, Any]) -> str:
    c = report["counts"]
    lines = [
        f"# Section 6 Paired Bridge-034 Analysis ({report['status']})",
        f"- Pairs: {c['ab_pairs']} (AB={c['order_AB']}, BA={c['order_BA']}, rejected={c['rejected_ab_pairs']})",
        f"- Trials: {c['trials']} (rejected={c['rejected_trials']}, all invalid/slow samples kept visible)",
        "",
    ]
    lines.extend(_format_summary_table("Paired Deltas (Candidate - Baseline)", report["ab_summary"]))
    if report["c_summary"]:
        lines.append("")
        lines.extend(_format_summary_table("Arm C Deltas (C - Baseline)", report["c_summary"]))
    lines.extend(["", "## Trial & Pair Rejection Status"])
    for p in report["ab_pairs"] + report["c_pairs"]:
        flags = ", ".join(p["rejection_flags"]) if p["rejection_flags"] else "PASS"
        lines.append(f"- `{p['pair_id']}` (order={p['order']}): **{flags}**")
        for det in p["rejection_details"]:
            lines.append(f"  - {det}")
    return "\n".join(lines) + "\n"


def _build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Offline Section 6 paired AB/BA/ABC analyzer for bridge-034 benchmarks.")
    p.add_argument("--dir", help="Root run directory holding paired <scenario>_A / _B / _C trial dirs or manifest.json.")
    p.add_argument("--pair", action="append", default=[], help="Explicit pair: name=armA_dir,armB_dir[,armC_dir].")
    p.add_argument("--arm-a", help="Single-pair Arm A directory.")
    p.add_argument("--arm-b", help="Single-pair Arm B directory.")
    p.add_argument("--arm-c", help="Optional Arm C directory.")
    p.add_argument("--name", help="Scenario name when using --arm-a/--arm-b.")
    p.add_argument("--order", choices=["AB", "BA"], help="Explicit AB/BA execution order.")
    p.add_argument("--baseline-arm", default="A", help="Baseline arm label (default: A).")
    p.add_argument("--candidate-arm", default="B", help="Candidate arm label (default: B).")
    p.add_argument("--format", choices=["md", "json", "both"], default="md", help="Stdout report format.")
    p.add_argument("--json-out", help="Write full structured JSON report to path.")
    p.add_argument("--md-out", help="Write Markdown summary report to path.")
    p.add_argument("--slow-pct-max", type=float, default=5.0, help="Max allowed slow-frame %% (default: 5.0).")
    p.add_argument("--p99-max-ms", type=float, default=16.67, help="Max allowed p99 tick ms (default: 16.67).")
    p.add_argument("--p95-max-ms", type=float, default=None, help="Optional max allowed p95 tick ms.")
    p.add_argument("--min-ups", type=float, default=59.5, help="Minimum allowed UPS (default: 59.5).")
    p.add_argument("--max-age-ticks", type=float, default=180.0, help="Max queued work age in ticks (default: 180).")
    p.add_argument("--max-age-growth", type=float, default=10.0, help="Max allowed age_*_max growth start->end (default: 10).")
    p.add_argument("--max-queue-growth", type=float, default=32.0, help="Max queue depth growth start->end (default: 32).")
    p.add_argument("--frozen-pct-max", type=float, default=0.5, help="Max allowed frozen belt %% (default: 0.5).")
    p.add_argument("--require-flag", action="append", default=[], help="Required switch rule: [ARM:]switch=on|off.")
    p.add_argument("--require-distinct-flags", action="store_true", help="Reject pairs when baseline and candidate share identical switches and client_args.")
    p.add_argument("--fail-on-reject", action="store_true", help="Exit 2 if any trial or pair is rejected.")
    return p


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    report = analyze(args)
    md_text = format_markdown(report)
    json_text = json.dumps(report, indent=2)
    if args.json_out:
        pathlib.Path(args.json_out).write_text(json_text, encoding="utf-8")
    if args.md_out:
        pathlib.Path(args.md_out).write_text(md_text, encoding="utf-8")
    if args.format in ("md", "both"):
        sys.stdout.write(md_text)
    if args.format in ("json", "both"):
        sys.stdout.write(json_text + "\n")
    return 2 if (args.fail_on_reject and report["status"] != "PASS") else 0


if __name__ == "__main__":
    raise SystemExit(main())
