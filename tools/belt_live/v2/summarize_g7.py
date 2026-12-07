#!/usr/bin/env python3
"""Summarizes G7 runs (probe.json, ups.jsonl, validity.json, optional diagnostic logs)."""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "bench"))
import walk_bench as wb  # noqa: E402


def pct(vals: list[float], p: float) -> float:
    if not vals:
        return 0.0
    s = sorted(vals)
    return s[min(max(int(math.ceil(p * len(s))) - 1, 0), len(s) - 1)]


def stats_full(vals: list[float]) -> dict:
    if not vals:
        return {"n": 0, "sum": 0.0, "p50": 0.0, "p90": 0.0, "p99": 0.0, "max": 0.0, "mean": 0.0}
    tot = sum(vals)
    return {
        "n": len(vals),
        "sum": round(tot, 3),
        "mean": round(tot / len(vals), 3),
        "p50": round(pct(vals, 0.50), 3),
        "p90": round(pct(vals, 0.90), 3),
        "p99": round(pct(vals, 0.99), 3),
        "max": round(max(vals), 3),
    }


def _by_map(entries: object) -> dict[str, int]:
    out: dict[str, int] = {}
    if isinstance(entries, list):
        for pair in entries:
            if isinstance(pair, list) and len(pair) == 2:
                out[str(pair[1])] = int(pair[0])
    return out


def summarize_census(probe: dict) -> dict:
    """Summarize per-frame drawn-census fields from a --probe-unload --probe-unload-walk run."""
    frames = [r for r in probe.get("frames", []) if isinstance(r, list) and len(r) > 18 and isinstance(r[18], dict) and "c_in_dc" in r[18]]
    if not frames:
        return {}
    c_in_dc = []
    c_in = []
    c_out = []
    c_in_tris = []
    c_cast_tris = []
    cards_tris = []
    lat_tris = []
    bl_dc_in = []
    bl_out = []
    bi_cast_dc = []
    for r in frames:
        c = r[18]
        c_in_dc.append(float(c.get("c_in_dc", 0)))
        c_in.append(float(c.get("c_in", 0)))
        c_out.append(float(c.get("c_out", 0)))
        c_in_tris.append(float(c.get("c_in_tris", 0)))
        c_cast_tris.append(float(c.get("c_cast_tris", 0)))
        tmap = _by_map(c.get("c_in_tris_by"))
        cards_tris.append(float(tmap.get("BeltItems/Cards", 0)))
        lat_tris.append(float(tmap.get("BeltItems/LatticeCards", 0)))
        dcmap = _by_map(c.get("c_in_dc_by"))
        bl_dc_in.append(float(sum(v for k, v in dcmap.items() if k.startswith("BeltLanes"))))
        omap = _by_map(c.get("c_out_by"))
        bl_out.append(float(omap.get("BeltLanes", 0)))
        castmap = _by_map(c.get("c_cast_by"))
        bi_cast_dc.append(float(sum(v for k, v in castmap.items() if k.startswith("BeltItems"))))
    return {
        "n_frames": len(frames),
        "c_in_dc": stats_full(c_in_dc),
        "c_in": stats_full(c_in),
        "c_out": stats_full(c_out),
        "c_in_tris": stats_full(c_in_tris),
        "c_cast_tris": stats_full(c_cast_tris),
        "cards_tris": stats_full(cards_tris),
        "lattice_cards_tris": stats_full(lat_tris),
        "belt_lanes_dc_in_top": stats_full(bl_dc_in),
        "belt_lanes_out_top": stats_full(bl_out),
        "belt_items_cast_tris_top": stats_full(bi_cast_dc),
    }


def analyze_run(run_dir: pathlib.Path) -> dict:
    probe_path = run_dir / "probe.json"
    probe = json.loads(probe_path.read_text(encoding="utf-8"))
    summary_path = run_dir / "summary.json"
    summary = json.loads(summary_path.read_text(encoding="utf-8")) if summary_path.exists() else wb.summarize(probe)
    validity_path = run_dir / "validity.json"
    validity = json.loads(validity_path.read_text(encoding="utf-8")) if validity_path.exists() else {}

    frames = [r for r in probe.get("frames", []) if isinstance(r, list) and len(r) > 19]
    bi_seg = []
    bl_seg = []
    bi_phases: dict[str, list[float]] = {}
    lanes_fb_us = []
    belt_lods_fb_us = []
    for r in frames:
        segs = r[14] if isinstance(r[14], dict) else {}
        bi_seg.append(float(segs.get("BeltItems", 0.0)))
        bl_seg.append(float(segs.get("BeltLanes", 0.0)))
        ph = r[19] if isinstance(r[19], dict) else {}
        for k, v in ph.items():
            if k.startswith("w_bi_") and isinstance(v, (int, float)):
                bi_phases.setdefault(k, []).append(float(v))
        fb = ph.get("fb")
        if isinstance(fb, dict):
            if "lanes" in fb and isinstance(fb["lanes"], list) and fb["lanes"]:
                lanes_fb_us.append(float(fb["lanes"][0]))
            if "belt_lods" in fb and isinstance(fb["belt_lods"], list) and fb["belt_lods"]:
                belt_lods_fb_us.append(float(fb["belt_lods"][0]))

    join = probe.get("join") or {}
    bs = join.get("belt_stats") or {}
    jobs = max(int(bs.get("jobs", 0)), 1)
    bframes = max(int(bs.get("frames", 0)), 1)

    ups_rows = []
    ups_path = run_dir / "ups.jsonl"
    if ups_path.exists():
        for ln in ups_path.read_text(encoding="utf-8").splitlines():
            if ln.strip():
                ups_rows.append(json.loads(ln))

    # Detect any big UPS drops in ups.jsonl
    ups_intervals = []
    for a, b in zip(ups_rows, ups_rows[1:]):
        dt = b["t"] - a["t"]
        dk = b["tick"] - a["tick"]
        if dt > 0:
            ups_intervals.append({"t_rel": round(b["t"] - ups_rows[0]["t"], 1), "dt": round(dt, 2), "dk": dk, "ups": round(dk / dt, 2)})

    return {
        "dir": str(run_dir),
        "validity": validity,
        "walk_summary": {
            "frames": summary.get("frames"),
            "seconds": summary.get("seconds"),
            "frame": summary.get("frame"),
            "main": summary.get("main"),
            "render_wait": summary.get("render_wait"),
            "rt_lag": summary.get("rt_lag"),
            "over": summary.get("over"),
            "stalls": summary.get("stalls"),
        },
        "belt_draw_ms": {
            "BeltItems_seg": stats_full(bi_seg),
            "BeltLanes_seg": stats_full(bl_seg),
            "lanes_fb_ms": stats_full([x / 1000.0 for x in lanes_fb_us]),
            "belt_lods_fb_ms": stats_full([x / 1000.0 for x in belt_lods_fb_us]),
            "w_bi_parts": {
                k: {**stats_full(v), "mean_per_frame": round(sum(v) / max(len(frames), 1), 4)}
                for k, v in sorted(bi_phases.items())
            },
            "cum_main_ms_per_frame": round(float(bs.get("main_usec", 0)) / 1000.0 / bframes, 3),
        },
        "belt_job_ms_cum": {
            "jobs": int(bs.get("jobs", 0)),
            "worker_ms_per_job": round(float(bs.get("worker_usec", 0)) / 1000.0 / jobs, 3),
            "worst_job_ms": round(float(bs.get("worst_job_usec", 0)) / 1000.0, 3),
            "sim_ms_per_job": round(float(bs.get("sim_usec", 0)) / 1000.0 / jobs, 3),
            "write_ms_per_job": round(float(bs.get("write_usec", 0)) / 1000.0 / jobs, 3),
            "handle_ms_per_job": round(float(bs.get("handle_usec", 0)) / 1000.0 / jobs, 3),
            "apply_ms_per_job": round(float(bs.get("apply_usec", 0)) / 1000.0 / jobs, 3),
            "renew_ms_per_job": round(float(bs.get("renew_usec", 0)) / 1000.0 / jobs, 3),
            "cap_ms_per_job": round(float(bs.get("cap_usec", 0)) / 1000.0 / jobs, 3),
            "upload_ms_per_job": round(float(bs.get("upload_usec", 0)) / 1000.0 / jobs, 3),
        },
        "records_and_counts": {
            "slots": int(bs.get("slots", 0)),
            "slots_hidden": int(bs.get("slots_hidden", 0)),
            "lat_slots": int(bs.get("lat_slots", 0)),
            "lat_lanes": int(bs.get("lat_lanes", 0)),
            "items": int(bs.get("items", 0)),
            "parked_view": int(bs.get("parked_view", 0)),
            "parked_lat": int(bs.get("parked_lat", 0)),
            "records_written_total": int(bs.get("records_written", 0)),
            "records_written_per_job": round(float(bs.get("records_written", 0)) / jobs, 1),
            "pages_total": int(bs.get("pages", 0)),
            "asked_total": int(bs.get("asked", 0)),
        },
        "belt_flags": join.get("belt_flags", ""),
        "join_timings": {k: join.get(k) for k in ("settled_s", "belt_load_done_s", "drawn_s", "elapsed_s")},
        "ups_low_intervals": [u for u in ups_intervals if u["ups"] < 58.0],
        "ups_intervals_n": len(ups_intervals),
    }


def print_timeline(run_dir: pathlib.Path) -> None:
    ups_path = run_dir / "ups.jsonl"
    if not ups_path.exists():
        return
    rows = [json.loads(ln) for ln in ups_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    print(f"=== timeline {run_dir.name} ({len(rows)} polls) ===")
    for a, b in zip(rows, rows[1:]):
        dt = b["t"] - a["t"]
        dk = b["tick"] - a["tick"]
        u = dk / dt if dt > 0 else 0.0
        if u < 58.0 or "status" in b:
            st = (b.get("status") or "").replace("\n", " | ")
            print(f"  t={b['t'] - rows[0]['t']:5.1f}s dt={dt:4.2f}s dk={dk:3d} ups={u:5.1f}  {st[:220]}")


def print_list(root: pathlib.Path) -> None:
    for d in sorted(root.iterdir()):
        vf = d / "validity.json"
        if vf.exists():
            v = json.loads(vf.read_text(encoding="utf-8"))
            print(
                f"{d.name:16s} valid={str(v.get('valid')):5s} "
                f"ups_rcon={v.get('ups_rcon')} (min {v.get('ups_rcon_min')}) "
                f"ups_client={v.get('ups_client')} fps={v.get('fps_avg')} "
                f"slow={v.get('slow_pct')}% ({v.get('slow_n')}/{v.get('frames')}) why={v.get('why')}"
            )


def median_and_range(vals: list[float]) -> dict:
    s = sorted(vals)
    n = len(s)
    med = s[n // 2] if n % 2 == 1 else (s[n // 2 - 1] + s[n // 2]) / 2.0
    return {"median": round(med, 3), "min": round(s[0], 3), "max": round(s[-1], 3), "vals": [round(v, 3) for v in vals]}


def parse_item_bench(client_out: pathlib.Path, warmup_s: float = 70.0) -> list[dict]:
    """Parse 5s item-bench lines; approximate post-warmup lines after `warmup_s` elapsed."""
    pat = re.compile(
        r"item-bench:\s+(\d+)\s+items,\s+(\d+)\s+kinds,\s+frame\s+([\d.]+)\s+ms\s+avg,\s+([\d.]+)\s+ms\s+worst,\s+"
        r"(\d+)\s+FPS,\s+belt items\s+([\d.]+)\s+ms/frame,\s+worker\s+([\d.]+)\s+ms/job\s+\((\d+)\s+jobs\)"
    )
    rows = []
    if not client_out.exists():
        return rows
    # Wait for JOIN/settled or count 5s windows after world_ready (first item-bench line is ~5s after world_ready)
    text = client_out.read_text(encoding="utf-8", errors="replace")
    for idx, m in enumerate(pat.finditer(text)):
        rows.append({
            "win": idx + 1,
            "approx_s": (idx + 1) * 5.0,
            "items": int(m.group(1)),
            "kinds": int(m.group(2)),
            "frame_avg_ms": float(m.group(3)),
            "frame_worst_ms": float(m.group(4)),
            "fps": int(m.group(5)),
            "belt_main_ms": float(m.group(6)),
            "worker_ms_per_job": float(m.group(7)),
            "jobs": int(m.group(8)),
        })
    return [r for r in rows if r["approx_s"] > warmup_s]


def parse_belt_path_probe(client_out: pathlib.Path) -> dict:
    if not client_out.exists():
        return {}
    text = client_out.read_text(encoding="utf-8", errors="replace")
    out = {}
    m1 = re.search(
        r"belt-path-probe:\s+(\d+)\s+items now,\s+belt items\s+([\d.]+)\s+ms a frame on the main thread,\s+"
        r"([\d.]+)\s+ms a job on a worker\s+\(([\d.]+)\s+jobs a second,\s+worst\s+([\d.]+)\s+ms;\s+"
        r"simulating\s+([\d.]+)\s+ms,\s+writing\s+([\d.]+)\s+ms a job\),\s+([\d.]+)\s+changes and\s+([\d.]+)\s+records a job,\s+(\d+)\s+lanes asked again",
        text,
    )
    if m1:
        out.update({
            "items_end": int(m1.group(1)),
            "main_ms_per_frame": float(m1.group(2)),
            "worker_ms_per_job": float(m1.group(3)),
            "jobs_per_s": float(m1.group(4)),
            "worst_job_ms": float(m1.group(5)),
            "sim_ms_per_job": float(m1.group(6)),
            "write_ms_per_job": float(m1.group(7)),
            "changes_per_job": float(m1.group(8)),
            "records_per_job": float(m1.group(9)),
            "lanes_asked": int(m1.group(10)),
        })
    m2 = re.search(
        r"belt-path-probe: a job: handling\s+([\d.]+),\s+simulating\s+([\d.]+)\s+\(relinking\s+([\d.]+),\s+"
        r"loads and checks\s+([\d.]+),\s+stepping\s+([\d.]+)\),\s+records\s+([\d.]+),\s+renewing\s+([\d.]+),\s+"
        r"cap\s+([\d.]+),\s+writing\s+([\d.]+)\s+ms;\s+([\d.]+)\s+ticks a job,\s+([\d.]+)\s+line steps a tick",
        text,
    )
    if m2:
        out.update({
            "handle_ms_per_job": float(m2.group(1)),
            "relink_ms_per_job": float(m2.group(3)),
            "loads_checks_ms_per_job": float(m2.group(4)),
            "stepping_ms_per_job": float(m2.group(5)),
            "apply_records_ms_per_job": float(m2.group(6)),
            "renew_ms_per_job": float(m2.group(7)),
            "cap_ms_per_job": float(m2.group(8)),
            "ticks_per_job": float(m2.group(10)),
            "line_steps_per_tick": float(m2.group(11)),
        })
    return out


def aggregate_scene(runs: list[dict]) -> dict:
    def grab(fn):
        return median_and_range([fn(r) for r in runs])

    def frame_pct(key: str) -> dict:
        return grab(lambda r: 100.0 * r["walk_summary"]["over"][key] / max(r["walk_summary"]["frames"], 1))

    all_w_bi = sorted({k for r in runs for k in r["belt_draw_ms"]["w_bi_parts"]})
    w_bi_agg = {}
    for k in all_w_bi:
        w_bi_agg[k] = {
            "n": grab(lambda r, k=k: r["belt_draw_ms"]["w_bi_parts"].get(k, {}).get("n", 0)),
            "mean_per_frame": grab(lambda r, k=k: r["belt_draw_ms"]["w_bi_parts"].get(k, {}).get("mean_per_frame", 0.0)),
            "mean_when_present": grab(lambda r, k=k: r["belt_draw_ms"]["w_bi_parts"].get(k, {}).get("mean", 0.0)),
            "p99": grab(lambda r, k=k: r["belt_draw_ms"]["w_bi_parts"].get(k, {}).get("p99", 0.0)),
            "max": grab(lambda r, k=k: r["belt_draw_ms"]["w_bi_parts"].get(k, {}).get("max", 0.0)),
        }

    return {
        "runs": [pathlib.Path(r["dir"]).name for r in runs],
        "frames": grab(lambda r: r["walk_summary"]["frames"]),
        "seconds": grab(lambda r: r["walk_summary"]["seconds"]),
        "fps_avg": grab(lambda r: r["validity"]["fps_avg"]),
        "fps_low1": grab(lambda r: r["validity"]["fps_low1"]),
        "ups_rcon": grab(lambda r: r["validity"]["ups_rcon"]),
        "ups_rcon_min": grab(lambda r: r["validity"]["ups_rcon_min"]),
        "ups_client": grab(lambda r: r["validity"]["ups_client"]),
        "slow_pct": grab(lambda r: r["validity"]["slow_pct"]),
        "slow_n": grab(lambda r: r["validity"]["slow_n"]),
        "frame_p50_ms": grab(lambda r: r["walk_summary"]["frame"]["p50"]),
        "frame_p90_ms": grab(lambda r: r["walk_summary"]["frame"]["p90"]),
        "frame_p99_ms": grab(lambda r: r["walk_summary"]["frame"]["p99"]),
        "frame_max_ms": grab(lambda r: r["walk_summary"]["frame"]["max"]),
        "main_p50_ms": grab(lambda r: r["walk_summary"]["main"]["p50"]),
        "main_p90_ms": grab(lambda r: r["walk_summary"]["main"]["p90"]),
        "main_p99_ms": grab(lambda r: r["walk_summary"]["main"]["p99"]),
        "main_max_ms": grab(lambda r: r["walk_summary"]["main"]["max"]),
        "render_wait_p50_ms": grab(lambda r: r["walk_summary"]["render_wait"]["p50"]),
        "render_wait_p90_ms": grab(lambda r: r["walk_summary"]["render_wait"]["p90"]),
        "render_wait_p99_ms": grab(lambda r: r["walk_summary"]["render_wait"]["p99"]),
        "render_wait_max_ms": grab(lambda r: r["walk_summary"]["render_wait"]["max"]),
        "rt_lag_p50_ms": grab(lambda r: r["walk_summary"]["rt_lag"]["p50"]),
        "rt_lag_p99_ms": grab(lambda r: r["walk_summary"]["rt_lag"]["p99"]),
        "over_16_7_n": grab(lambda r: r["walk_summary"]["over"]["16.7"]),
        "over_16_7_pct": frame_pct("16.7"),
        "over_33_n": grab(lambda r: r["walk_summary"]["over"]["33"]),
        "over_33_pct": frame_pct("33"),
        "over_50_n": grab(lambda r: r["walk_summary"]["over"]["50"]),
        "over_50_pct": frame_pct("50"),
        "stalls_100_300": grab(lambda r: r["walk_summary"]["stalls"]["100_300"]),
        "stalls_over_300": grab(lambda r: r["walk_summary"]["stalls"]["over_300"]),
        "stalls_share": grab(lambda r: r["walk_summary"]["stalls"]["share"]),
        "belt_items_mean_ms": grab(lambda r: r["belt_draw_ms"]["BeltItems_seg"]["mean"]),
        "belt_items_p50_ms": grab(lambda r: r["belt_draw_ms"]["BeltItems_seg"]["p50"]),
        "belt_items_p90_ms": grab(lambda r: r["belt_draw_ms"]["BeltItems_seg"]["p90"]),
        "belt_items_p99_ms": grab(lambda r: r["belt_draw_ms"]["BeltItems_seg"]["p99"]),
        "belt_items_max_ms": grab(lambda r: r["belt_draw_ms"]["BeltItems_seg"]["max"]),
        "cum_main_ms_per_frame": grab(lambda r: r["belt_draw_ms"]["cum_main_ms_per_frame"]),
        "belt_lanes_mean_ms": grab(lambda r: r["belt_draw_ms"]["BeltLanes_seg"]["mean"]),
        "belt_lanes_p99_ms": grab(lambda r: r["belt_draw_ms"]["BeltLanes_seg"]["p99"]),
        "belt_lanes_max_ms": grab(lambda r: r["belt_draw_ms"]["BeltLanes_seg"]["max"]),
        "belt_lods_fb_n": grab(lambda r: r["belt_draw_ms"]["belt_lods_fb_ms"]["n"]),
        "belt_lods_fb_mean_ms": grab(lambda r: r["belt_draw_ms"]["belt_lods_fb_ms"]["mean"]),
        "w_bi_parts": w_bi_agg,
        "worker_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["worker_ms_per_job"]),
        "sim_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["sim_ms_per_job"]),
        "write_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["write_ms_per_job"]),
        "handle_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["handle_ms_per_job"]),
        "apply_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["apply_ms_per_job"]),
        "renew_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["renew_ms_per_job"]),
        "cap_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["cap_ms_per_job"]),
        "upload_ms_per_job_cum": grab(lambda r: r["belt_job_ms_cum"]["upload_ms_per_job"]),
        "worst_job_ms_cum": grab(lambda r: r["belt_job_ms_cum"]["worst_job_ms"]),
        "jobs_total_cum": grab(lambda r: r["belt_job_ms_cum"]["jobs"]),
        "slots": grab(lambda r: r["records_and_counts"]["slots"]),
        "slots_hidden": grab(lambda r: r["records_and_counts"]["slots_hidden"]),
        "lat_slots": grab(lambda r: r["records_and_counts"]["lat_slots"]),
        "lat_lanes": grab(lambda r: r["records_and_counts"]["lat_lanes"]),
        "items": grab(lambda r: r["records_and_counts"]["items"]),
        "parked_view": grab(lambda r: r["records_and_counts"]["parked_view"]),
        "records_written_total": grab(lambda r: r["records_and_counts"]["records_written_total"]),
        "records_written_per_job_cum": grab(lambda r: r["records_and_counts"]["records_written_per_job"]),
        "pages_total": grab(lambda r: r["records_and_counts"]["pages_total"]),
        "asked_total": grab(lambda r: r["records_and_counts"]["asked_total"]),
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("dirs", nargs="+", help="run directories (or root dir with --list / --report)")
    ap.add_argument("--json", default="", help="optional output JSON file")
    ap.add_argument("--timeline", action="store_true", help="print UPS/status timeline")
    ap.add_argument("--list", action="store_true", help="list validity of all runs in root dir")
    ap.add_argument("--report", action="store_true", help="aggregate 3 valid standing + 3 valid walking + diagnostics")
    a = ap.parse_args(argv)
    if a.list:
        for d in a.dirs:
            print_list(pathlib.Path(d))
        return 0
    if a.report:
        root = pathlib.Path(a.dirs[0])
        stand_runs = [analyze_run(root / n) for n in ("stand-r2", "stand-r6", "stand-r8")]
        fast_runs = [analyze_run(root / n) for n in ("fast-r2", "fast-r3", "fast-r5")]
        stand_ib = parse_item_bench(root / "stand-diag-bc-r1" / "client.out")
        fast_ib = parse_item_bench(root / "fast-diag-bc-r1" / "client.out")
        stand_census = summarize_census(json.loads((root / "stand-diag-bc-r1" / "probe.json").read_text(encoding="utf-8")))
        fast_census = summarize_census(json.loads((root / "fast-diag-bc-r1" / "probe.json").read_text(encoding="utf-8")))
        validity_all = {}
        for d in sorted(root.iterdir()):
            vf = d / "validity.json"
            if vf.exists():
                validity_all[d.name] = json.loads(vf.read_text(encoding="utf-8"))
        rep = {
            "stand": aggregate_scene(stand_runs),
            "fast": aggregate_scene(fast_runs),
            "validity": validity_all,
            "diag": {
                "stand_path": parse_belt_path_probe(root / "stand-diag-path-r1" / "client.out"),
                "fast_path": parse_belt_path_probe(root / "fast-diag-path-r1" / "client.out"),
                "stand_item_bench": {
                    "n_windows": len(stand_ib),
                    "kinds": median_and_range([r["kinds"] for r in stand_ib]) if stand_ib else {},
                    "items": median_and_range([r["items"] for r in stand_ib]) if stand_ib else {},
                    "worker_ms_per_job": median_and_range([r["worker_ms_per_job"] for r in stand_ib]) if stand_ib else {},
                    "belt_main_ms": median_and_range([r["belt_main_ms"] for r in stand_ib]) if stand_ib else {},
                },
                "fast_item_bench": {
                    "n_windows": len(fast_ib),
                    "kinds": median_and_range([r["kinds"] for r in fast_ib]) if fast_ib else {},
                    "items": median_and_range([r["items"] for r in fast_ib]) if fast_ib else {},
                    "worker_ms_per_job": median_and_range([r["worker_ms_per_job"] for r in fast_ib]) if fast_ib else {},
                    "belt_main_ms": median_and_range([r["belt_main_ms"] for r in fast_ib]) if fast_ib else {},
                },
                "stand_census": stand_census,
                "fast_census": fast_census,
            },
        }
        txt = json.dumps(rep, indent=1)
        if a.json:
            pathlib.Path(a.json).write_text(txt, encoding="utf-8")
        else:
            print(txt)
        return 0
    if a.timeline:
        for d in a.dirs:
            print_timeline(pathlib.Path(d))
        return 0
    out = [analyze_run(pathlib.Path(d)) for d in a.dirs]
    txt = json.dumps(out, indent=1)
    if a.json:
        pathlib.Path(a.json).write_text(txt, encoding="utf-8")
    else:
        print(txt)
    return 0


if __name__ == "__main__":
    sys.exit(main())
