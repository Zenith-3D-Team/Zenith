#!/usr/bin/env python3
"""Standardized multi-area belt simulation & rendering verification suite across factory spots.

Reuses tools/belt_view_check.py (`bvc`), tools/belt_unison_check.py (`buc`), and tools/belt_walk_check.py
to capture and score six distinct aspects across named spots in `tools/belt_sim_spots.json`:
  - accuracy : visible %, phantoms %, deep kept %, coverage %, drawn other-lane % + splitter split
  - vacuums  : mid-belt full-game/empty-sim vacuums, splitter vacuums, repeating wipe loops (Fix #1)
  - unison   : full-lane spacing gap % + adjacent same-item moving/standing pocket fragmentation (Fix #2)
  - motion   : drawn clock eff_tps spread, margin, straight visible jumps >0.02 tile, frozen t1 stalls (Fix #3)
  - load     : initial `ld=1` load wave vs post-load (0-3s, 3-6s) hole/vacuum scoring (Fix #4)
  - walk     : moving-character age-bucket scoring via belt_walk_check.py (when explicitly selected)

Modes:
  --mode stand-in  Headless Factorio + belt_bench --bs stand-in + belt_bs_replay.gd (fast multi-area sweep)
  --mode live      Headless Factorio + windowed Zenith client (live GPU/clock timings + screenshots)
  --mode analyze   Re-score existing saved run directories (with optional --ab-flags for before/after delta)
  --mode discover  Survey a running Factorio RCON port for candidate 32x32 factory spots

The Zenith client of --mode live and the walk aspect runs "as shipped" by default (tools/test_profile.py: the
Zenith pack, the release's add-ons; --profile bare or --bare: built-in packs, no add-ons), passed on to
belt_view_check / belt_walk_check; the profile is printed and kept in suite_report.json ("profile").
"""
from __future__ import annotations

import argparse
import collections
import json
import math
import pathlib
import shlex
import shutil
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_view_check as bvc  # noqa: E402
import belt_unison_check as buc  # noqa: E402
import check as _check_mod  # noqa: E402
import rcon  # noqa: E402
import test_profile  # noqa: E402

ALL_ASPECTS = ("accuracy", "vacuums", "unison", "motion", "load")
VALID_ASPECTS = ALL_ASPECTS + ("walk",)
VALID_ENGINES = ("v1", "v2")
V2_HELLO_EXTRA = {"sxp": 1, "sp": 1, "ef": 1, "ie": 1, "ho": 1, "lg": 1, "ss": 1}


def engine_args(engine: str, extra_args: list[str] | tuple[str, ...] = ()) -> list[str]:
    """Return replay/client arguments ensuring `--belt-engine=<engine>` is explicitly set unless overridden."""
    if engine not in VALID_ENGINES:
        raise SystemExit(f"Unknown belt engine {engine!r}; valid: {VALID_ENGINES}")
    args = list(extra_args)
    if not any(arg.startswith("--belt-engine=") for arg in args):
        args.append(f"--belt-engine={engine}")
    return args


def engine_hello_extra(engine: str) -> dict[str, int] | None:
    """Return extra hello capability flags needed by stand-in captures for `--engine`."""
    if engine not in VALID_ENGINES:
        raise SystemExit(f"Unknown belt engine {engine!r}; valid: {VALID_ENGINES}")
    return dict(V2_HELLO_EXTRA) if engine == "v2" else None


def parse_v2_metrics(spot_dir: pathlib.Path, stream_path: pathlib.Path | None = None, prefix: str = "") -> dict:
    """Extract Belt v2 telemetry from captured stream fields (`ef`/`sx`/`sh`/`ie`/`sp`) and `[belt-v2]` log lines."""
    wire_counts: dict[str, int] = collections.Counter()
    if stream_path is not None and stream_path.exists():
        with stream_path.open(encoding="utf-8", errors="replace") as f:
            for line in f:
                s = line.strip()
                if not s:
                    continue
                try:
                    msg = json.loads(s)
                except json.JSONDecodeError:
                    continue
                t = msg.get("t")
                if t == "ie":
                    wire_counts["ie"] += 1
                elif t == "bs":
                    for fld in ("ef", "sx", "sh", "sp", "lg", "ss"):
                        if msg.get(fld):
                            wire_counts[fld] += 1
    log_lines: list[str] = []
    fnames = ("client.out", f"{prefix}replay.out", f"{prefix}load_replay.out")
    if prefix:
        fnames += ("replay.out", "load_replay.out")
    seen_files: set[str] = set()
    for fname in fnames:
        if fname in seen_files:
            continue
        seen_files.add(fname)
        lp = spot_dir / fname
        if lp.exists():
            for ln in lp.read_text(encoding="utf-8", errors="replace").splitlines():
                if "[belt-v2]" in ln:
                    log_lines.append(ln.strip())
    return {"wire_msgs": dict(sorted(wire_counts.items())), "log_lines": log_lines[-10:]}

DISCOVER_LUA = r'''/sc
local s = game.surfaces["nauvis"]
local cells = {}
local types = {"transport-belt", "underground-belt", "splitter", "inserter", "lab", "assembling-machine", "furnace", "train-stop"}
local ents = s.find_entities_filtered({type = types})
for _, e in pairs(ents) do
  local cx = math.floor(e.position.x / 32)
  local cy = math.floor(e.position.y / 32)
  local k = cx .. "," .. cy
  local c = cells[k]
  if not c then
    c = {cx=cx, cy=cy, b=0, ug=0, sp=0, ins=0, lab=0, asm=0, fur=0, tr=0, itm={}, spd={}}
    cells[k] = c
  end
  local t = e.type
  if t == "transport-belt" then c.b = c.b + 1
  elseif t == "underground-belt" then c.ug = c.ug + 1
  elseif t == "splitter" then c.sp = c.sp + 1
  elseif t == "inserter" then c.ins = c.ins + 1
  elseif t == "lab" then c.lab = c.lab + 1
  elseif t == "assembling-machine" then c.asm = c.asm + 1
  elseif t == "furnace" then c.fur = c.fur + 1
  elseif t == "train-stop" then c.tr = c.tr + 1 end
  if t == "transport-belt" or t == "underground-belt" or t == "splitter" then
    local spn = e.name
    c.spd[spn] = (c.spd[spn] or 0) + 1
    for li = 1, e.get_max_transport_line_index() do
      local l = e.get_transport_line(li)
      for _, st in ipairs(l.get_contents()) do
        c.itm[st.name] = (c.itm[st.name] or 0) + st.count
      end
    end
  end
end
local list = {}
for _, c in pairs(cells) do
  if c.b + c.ug + c.sp >= 15 then
    list[#list + 1] = c
  end
end
helpers.write_file("f3d_survey.json", helpers.table_to_json(list))
rcon.print("survey cells=" .. #list .. " total_ents=" .. #ents)
'''


def load_spots(path: pathlib.Path, want: str) -> list[dict]:
    """Load named spot definitions from JSON, filtered by comma-separated IDs or 'all'."""
    data = json.loads(path.read_text(encoding="utf-8"))
    spots = data.get("spots", [])
    by_id = {s["id"]: s for s in spots}
    if want == "all" or not want.strip():
        return list(spots)
    out = []
    for raw in want.split(","):
        sid = raw.strip()
        if not sid:
            continue
        if sid not in by_id:
            raise SystemExit(f"Unknown spot id {sid!r}; valid: {sorted(by_id)}")
        out.append(by_id[sid])
    return out


def percentile(vals: list[float], p: float) -> float:
    if not vals:
        return 0.0
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, int(round((len(s) - 1) * p))))
    return float(s[idx])


def _lane_types(truth: dict) -> tuple[dict[int, str], set[int]]:
    """Return ({key: entity_type}, hidden_underground_keys) from truth['lanes']."""
    types: dict[int, str] = {}
    hidden: set[int] = set()
    for m in truth.get("lanes", []):
        k = int(m[0]) * 8 + int(m[5])
        etype = str(m[2])
        types[k] = etype
        if etype == "underground-belt" and int(m[5]) > 2:
            hidden.add(k)
    return types, hidden


def _splitter_adjacent_keys(truth: dict) -> tuple[set[int], set[int]]:
    """Return (splitter_keys, splitter_adjacent_keys) including 1-hop upstream/downstream links."""
    lanes = bvc.lane_meta(truth)
    feeders = bvc.feeders_of(lanes)
    types, _ = _lane_types(truth)
    sp_keys = {k for k, t in types.items() if t in ("splitter", "lane-splitter")}
    adj = set(sp_keys)
    for k, fs in feeders.items():
        if k in sp_keys:
            adj.update(fs)
        elif any(f in sp_keys for f in fs):
            adj.add(k)
    return sp_keys, adj


def score_accuracy(truth: dict, views: list[dict], drawn: dict | None, at: tuple[float, float],
                   live_rep: dict | None = None, every_tick: bool = True) -> dict:
    """Standard belt_view_check accuracy + splitter vs non-splitter visible breakdown."""
    if not views:
        return {"pass": False, "reasons": ["no views captured"], "visible_pct": 0.0, "phantom_pct": 0.0}
    rep = bvc.analyze(truth, views, drawn, at, every_tick=every_tick, live=live_rep)
    _, sp_adj = _splitter_adjacent_keys(truth)
    shows = bvc.visible_lanes(truth)
    names = truth.get("names") or []
    kinds = bvc.kind_map(views, names)
    sp_shows = shows & sp_adj
    non_sp_shows = shows - sp_adj
    sp_vis = collections.Counter()
    non_sp_vis = collections.Counter()
    for v in views:
        if sp_shows:
            sp_vis.update(bvc.visible(v, sp_shows, names, kinds))
        if non_sp_shows:
            non_sp_vis.update(bvc.visible(v, non_sp_shows, names, kinds))
    sp_vp, _ = bvc.visible_pcts(sp_vis)
    non_sp_vp, _ = bvc.visible_pcts(non_sp_vis)
    return {
        "pass": bool(rep["pass"]),
        "visible_pct": round(rep["live"]["visible_pct"] if live_rep else rep["visible_pct"], 2),
        "phantom_pct": round(rep["live"]["phantom_pct"] if live_rep else rep["phantom_pct"], 2),
        "deep_kept_pct": round(rep["deep_kept_pct"], 2),
        "coverage_pct": round(rep["coverage_pct"], 2),
        "wrong_lane_pct": round(rep["drawn_other_lane_pct"], 3),
        "splitter_visible_pct": round(sp_vp, 2) if sp_vis["game"] else None,
        "non_splitter_visible_pct": round(non_sp_vp, 2) if non_sp_vis["game"] else None,
        "reasons": list(rep["reasons"]),
    }


def score_vacuums(truth: dict, views: list[dict]) -> dict:
    """Fix #1 metric: mid-belt full-game/empty-sim vacuums vs splitter vacuums vs wipe loops."""
    shows = bvc.visible_lanes(truth)
    _, sp_adj = _splitter_adjacent_keys(truth)
    types, hidden = _lane_types(truth)
    straight_vis = {k for k in shows if k not in hidden and types.get(k) != "splitter"}

    full_lane_updates = 0
    mid_belt_vacuums = 0
    splitter_vacuums = 0
    prev_vac: dict[int, bool] = {}
    transitions: dict[int, int] = collections.Counter()
    worst_lanes: dict[int, int] = collections.Counter()

    for v in views:
        g_cnt = collections.Counter(int(e[0]) for e in v.get("game", {}).values())
        s_cnt = collections.Counter(int(e[0]) for e in v.get("sim", {}).values())
        for k, gc in g_cnt.items():
            if k not in straight_vis or gc < 4:
                continue
            full_lane_updates += 1
            vac = s_cnt.get(k, 0) <= 1
            if vac:
                if k in sp_adj:
                    splitter_vacuums += 1
                else:
                    mid_belt_vacuums += 1
                    worst_lanes[k] += 1
                    if not prev_vac.get(k, False):
                        transitions[k] += 1
            if k not in sp_adj:
                prev_vac[k] = vac

    wipe_loops = sum(1 for c in transitions.values() if c >= 2)
    max_allow = int(0.001 * full_lane_updates)
    ok = (mid_belt_vacuums <= max_allow) and (wipe_loops == 0)
    return {
        "pass": ok,
        "full_lane_updates": full_lane_updates,
        "mid_belt_vacuums": mid_belt_vacuums,
        "splitter_vacuums": splitter_vacuums,
        "wipe_loops": wipe_loops,
        "top_vacuum_lanes": worst_lanes.most_common(5),
    }


def score_unison_pockets(truth: dict, dump_path: pathlib.Path, apply_path: pathlib.Path | None = None,
                         max_sample_frames: int = 120) -> dict:
    """Compute velocity-pocket fragmentation across connected full straight same-item lanes."""
    import numpy as np

    straight = buc.straight_lanes(truth)
    lanes = bvc.lane_meta(truth)
    feeders = bvc.feeders_of(lanes)
    types, _ = _lane_types(truth)
    splitter_keys = {k for k, t in types.items() if t in ("splitter", "lane-splitter")}
    pairs: list[tuple[int, int]] = []
    for k in straight:
        if k in splitter_keys:
            continue
        fs = feeders.get(k, [])
        if len(fs) == 1:
            f = fs[0]
            if f in straight and f not in splitter_keys:
                pairs.append((f, k))
    if not pairs or not dump_path.exists():
        return {"adjacent_full_pairs": 0, "pocket_mismatches": 0, "pocket_mismatch_pct": 0.0}

    rows = bvc.truth_rows(truth)
    full_by_tick = {t: buc.full_lanes(rows[t], straight) for t in rows}
    t_lo = min(rows) if rows else 0
    t_hi = max(rows) if rows else -1

    applies = bvc.read_apply(apply_path) if (apply_path and apply_path.exists()) else []
    apply_t = {int(a["n"]): float(a["drawn"]) for a in applies}

    state = bvc.DrawState(None)
    adj_pairs = 0
    pocket_mismatches = 0
    last_t_sampled = -1e9

    for h, ids, recs, gone, paths in bvc.dump_frames(str(dump_path)):
        state.apply(ids, recs, gone, paths)
        t = apply_t.get(int(h.get("n", -1)), float(h.get("fold", -1.0)))
        if t < t_lo or t > t_hi:
            continue
        if abs(t - last_t_sampled) < 5.5 and t < t_hi:
            continue
        last_t_sampled = t
        t_int = min(full_by_tick, key=lambda tk: abs(tk - t))
        if abs(t_int - t) > 3:
            continue
        fl = full_by_tick[t_int]
        if not fl or not state.items:
            continue
        id_arr = np.stack([v[0] for v in state.items.values()])
        r_arr = np.stack([v[1] for v in state.items.values()])
        lat = (r_arr[:, 13] < 0.5) & (r_arr[:, 14] > 0.5) & (r_arr[:, 11] > -0.5)
        if not lat.any():
            continue
        lane_state: dict[int, tuple[int, bool]] = {}
        l_ids = id_arr[lat, 3]
        l_items = id_arr[lat, 1]
        l_recs = r_arr[lat]
        for idx in range(len(l_ids)):
            lk = int(l_ids[idx])
            if lk not in fl:
                continue
            per = float(l_recs[idx, 15])
            t0 = float(l_recs[idx, 3])
            t1 = float(l_recs[idx, 7])
            nper = float(l_recs[idx, 5])
            if per <= 0.0:
                mv = False
            elif t1 > t0:
                hi = t1 + nper * per if nper > 0.0 else math.inf
                mv = (t >= t1) and (t < hi)
            else:
                mv = True
            lane_state[lk] = (int(l_items[idx]), mv)
        for up, dn in pairs:
            su = lane_state.get(up)
            sd = lane_state.get(dn)
            if su is not None and sd is not None and su[0] == sd[0]:
                adj_pairs += 1
                if su[1] != sd[1]:
                    pocket_mismatches += 1

    pct = 100.0 * pocket_mismatches / max(1, adj_pairs)
    return {
        "adjacent_full_pairs": adj_pairs,
        "pocket_mismatches": pocket_mismatches,
        "pocket_mismatch_pct": round(pct, 2),
    }


def score_unison(truth: dict, dump_path: pathlib.Path, apply_path: pathlib.Path | None = None) -> dict:
    """Fix #2 metric: belt_unison_check full-lane gap % + velocity-pocket fragmentation."""
    if not dump_path.exists():
        return {"pass": False, "gap_pct": 0.0, "dev_max": 0.0, "pocket_mismatch_pct": 0.0, "lane_ticks": 0}
    rep = buc.analyze(truth, str(dump_path), str(apply_path) if apply_path and apply_path.exists() else "", every=1)
    pockets = score_unison_pockets(truth, dump_path, apply_path)
    all_row = rep.get("all", {})
    gap_pct = float(all_row.get("gap_pct", 0.0))
    dev_max = float(all_row.get("dev_max", 0.0))
    start_gap = float(rep.get("start", {}).get("gap_pct", 0.0))
    mov_gap = float(rep.get("moving", {}).get("gap_pct", 0.0))
    lt = int(all_row.get("lane_ticks", 0))
    ok = (gap_pct <= 5.0 and pockets["pocket_mismatch_pct"] <= 5.0) if lt > 0 else True
    return {
        "pass": ok,
        "lane_ticks": lt,
        "gap_pct": round(gap_pct, 2),
        "start_gap_pct": round(start_gap, 2),
        "moving_gap_pct": round(mov_gap, 2),
        "dev_max": round(dev_max, 3),
        **pockets,
    }


def _clock_stats(applies: list[dict]) -> dict:
    if len(applies) < 2:
        return {}
    eff: list[float] = []
    margins = [float(a["margin"]) for a in applies if "margin" in a]
    late_jobs = sum(1 for a in applies if a.get("fold", -1) >= 0 and (float(a["drawn"]) - float(a["fold"])) > 0.5)
    for a, b in zip(applies, applies[1:]):
        dt_s = (float(b.get("usec", 0)) - float(a.get("usec", 0))) / 1e6
        dd = float(b["drawn"]) - float(a["drawn"])
        if dt_s > 0.001 and dd >= 0.0:
            eff.append(dd / dt_s)
    if not eff:
        return {"late_jobs": late_jobs}
    p5 = percentile(eff, 0.05)
    p95 = percentile(eff, 0.95)
    return {
        "eff_tps_min": round(min(eff), 1),
        "eff_tps_p5": round(p5, 1),
        "eff_tps_med": round(percentile(eff, 0.50), 1),
        "eff_tps_p95": round(p95, 1),
        "eff_tps_max": round(max(eff), 1),
        "p95_p5_ratio": round(p95 / max(1.0, p5), 2),
        "margin_min": round(min(margins), 1) if margins else 0.0,
        "margin_max": round(max(margins), 1) if margins else 0.0,
        "late_jobs": late_jobs,
    }


def score_motion(truth: dict, dump_path: pathlib.Path, apply_path: pathlib.Path | None = None,
                 jump_tol: float = 0.02, big_tol: float = 0.05) -> dict:
    """Fix #3 metric: eff_tps clock stability + straight visible UID jumps (>0.02 / >0.05) + t1 stalls."""
    import numpy as np

    applies = bvc.read_apply(apply_path) if (apply_path and apply_path.exists()) else []
    apply_t = {int(a["n"]): float(a["drawn"]) for a in applies}
    clk = _clock_stats(applies)
    if not dump_path.exists():
        return {"pass": False, "item_frames": 0, "jumps_02": 0, "big_jumps": 0, "frozen_t1": 0, **clk}

    names = truth.get("names") or []
    lane_items: dict[int, str] = {}
    for m in truth.get("lanes", []):
        lane_items[int(m[0]) * 8 + int(m[5])] = str(m[2])
    uid_last: dict[int, tuple[float, float, float]] = {}  # uid -> (t, x, z)
    item_jumps: collections.Counter = collections.Counter()

    state = bvc.DrawState(None)
    item_frames = 0
    jumps_02 = 0
    big_jumps = 0
    bwd_jumps = 0
    frozen_t1 = 0

    for h, ids, recs, gone, paths in bvc.dump_frames(str(dump_path)):
        state.apply(ids, recs, gone, paths)
        if gone is not None:
            for g_uid in gone.tolist():
                uid_last.pop(int(g_uid), None)
        t = apply_t.get(int(h.get("n", -1)), float(h.get("fold", -1.0)))
        if t < 0.0 or not state.items:
            continue
        id_arr = np.stack([v[0] for v in state.items.values()])
        r_arr = np.stack([v[1] for v in state.items.values()])
        # Non-lattice straight visible records (abs(code) < 0.1 and code >= 0)
        straight_vis = (r_arr[:, 13] < 0.5) & (r_arr[:, 14] <= 0.5) & (r_arr[:, 11] >= -0.1) & (r_arr[:, 11] < 0.1)
        if not straight_vis.any():
            continue
        si = id_arr[straight_vis]
        sr = r_arr[straight_vis]
        for j in range(len(si)):
            uid = int(si[j, 0])
            iid = int(si[j, 1])
            v = int(si[j, 6])
            t0 = float(sr[j, 3])
            t1 = float(sr[j, 7])
            g = min(1.0, max(0.0, (t - t0) / (t1 - t0))) if t1 > t0 else 1.0
            sx = float(sr[j, 4])
            sz = float(sr[j, 6])
            x = float(sr[j, 0]) + sx * g
            z = float(sr[j, 2]) + sz * g
            item_frames += 1
            if v > 0 and t1 > t0 and t > t1 + 0.5:
                frozen_t1 += 1
            prev = uid_last.get(uid)
            uid_last[uid] = (t, x, z)
            if prev is None:
                continue
            dt = t - prev[0]
            if dt <= 0.0:
                continue
            dx = x - prev[1]
            dz = z - prev[2]
            step_len = math.hypot(sx, sz)
            if step_len > 1e-6:
                ux, uz = sx / step_len, sz / step_len
                along = dx * ux + dz * uz
                perp = abs(dx * (-uz) + dz * ux)
                exp = (v / 256.0) * dt if v > 0 else 0.0
                err = max(perp, abs(along - exp))
                is_bwd = along < -jump_tol
            else:
                exp = 0.0
                err = math.hypot(dx, dz)
                is_bwd = False
            if err > jump_tol or is_bwd:
                jumps_02 += 1
                if is_bwd:
                    bwd_jumps += 1
                if err > big_tol or is_bwd:
                    big_jumps += 1
                    lbl = names[iid - 1] if 1 <= iid <= len(names) else f"item#{iid}"
                    item_jumps[lbl] += 1

    big_per_1k = 1000.0 * big_jumps / max(1, item_frames)
    frozen_pct = 100.0 * frozen_t1 / max(1, item_frames)
    ok = big_per_1k <= 5.0 and frozen_pct <= 2.0
    return {
        "pass": ok,
        "item_frames": item_frames,
        "jumps_02": jumps_02,
        "big_jumps": big_jumps,
        "bwd_jumps": bwd_jumps,
        "big_jumps_per_1k": round(big_per_1k, 2),
        "frozen_t1": frozen_t1,
        "frozen_pct": round(frozen_pct, 2),
        "top_jump_items": item_jumps.most_common(5),
        **clk,
    }


def score_load(truth: dict, views: list[dict], stream_path: pathlib.Path) -> dict:
    """Fix #4 metric: score updates by initial-load phase (`during_ld`, `post_ld_0_3s`, `post_ld_3_6s`)."""
    ups = bvc.stream_updates(str(stream_path))
    ld_ticks = [k for k, _, ld in ups if ld]
    if not ld_ticks:
        return {"applicable": False, "pass": True, "phases": {}, "summary": "no ld wave in stream"}
    ld_end = max(ld_ticks)
    buckets: dict[str, list[dict]] = {"during_ld": [], "post_ld_0_3s": [], "post_ld_3_6s": []}
    for v in views:
        tk = int(v["tick"])
        if tk <= ld_end:
            buckets["during_ld"].append(v)
        elif tk <= ld_end + 180:
            buckets["post_ld_0_3s"].append(v)
        else:
            buckets["post_ld_3_6s"].append(v)

    shows = bvc.visible_lanes(truth)
    names = truth.get("names") or []
    kinds = bvc.kind_map(views, names)
    phases: dict[str, dict] = {}
    for pname, pv in buckets.items():
        if not pv:
            continue
        vis = collections.Counter()
        for v in pv:
            vis.update(bvc.visible(v, shows, names, kinds))
        vp, pp = bvc.visible_pcts(vis)
        vac = score_vacuums(truth, pv)
        phases[pname] = {
            "updates": len(pv),
            "visible_pct": round(vp, 2),
            "phantom_pct": round(pp, 2),
            "holes": int(vis["holes"]),
            "mid_belt_vacuums": vac["mid_belt_vacuums"],
        }
    ok = True
    if "post_ld_0_3s" in phases and phases["post_ld_0_3s"]["visible_pct"] < 94.0:
        ok = False
    if "post_ld_3_6s" in phases and phases["post_ld_3_6s"]["visible_pct"] < 97.0:
        ok = False
    return {"applicable": True, "pass": ok, "ld_end_tick": ld_end, "phases": phases}


def _replay_spot(godot: str, wt: pathlib.Path, stream: pathlib.Path, truth: pathlib.Path,
                 out_dir: pathlib.Path, prefix: str, extra_args: list[str], every_tick: bool = False) -> tuple[pathlib.Path, list[dict], dict | None]:
    view_out = out_dir / f"{prefix}view.jsonl"
    draw_out = out_dir / f"{prefix}draw.bin"
    log_out = out_dir / f"{prefix}replay.out"
    for p in (view_out, draw_out):
        p.unlink(missing_ok=True)
    args = [f"--belt-draw-dump={draw_out}"] + list(extra_args)
    if every_tick and not any(a.startswith("--inserter-handoff-slack=") for a in args):
        args.append("--inserter-handoff-slack=0")
    bvc.replay(godot, wt, stream, truth, view_out, log_out, every_tick=every_tick, extra=args)
    views, drawn = bvc.read_views(view_out)
    return draw_out, views, drawn


def _reset_bridge_for_spot(wt: pathlib.Path, rcon_port: int, at: tuple[float, float]) -> None:
    """Clear any saved/previous client session so stand-in is the sole client at `at`."""
    bvc.rc(
        str(wt),
        rcon_port,
        "/c __factorio-3d-bridge__ local s = storage.f3d; if s then s.client = nil; s.bs = nil end; "
        "storage.f3d_extra = {}; "
        "package.loaded['__factorio-3d-bridge__/scripts/belt_sim.lua'].reset(); "
        "package.loaded['__factorio-3d-bridge__/scripts/transport.lua'].reset()",
    )
    bvc.teleport(str(wt), rcon_port, at)


def _verify_stream_focus(stream: pathlib.Path, at: tuple[float, float], spot_id: str, tol_tiles: float = 3.0) -> None:
    """Verify no dual-client spool interleaving occurred and focus converged near `at`."""
    ticks_focus: dict[int, set[tuple[int, int]]] = {}
    tail_coords: list[tuple[float, float]] = []
    with stream.open(encoding="utf-8", errors="replace") as f:
        for line in f:
            s = line.strip()
            if not s or '"bs"' not in s:
                continue
            try:
                msg = json.loads(s)
            except json.JSONDecodeError:
                continue
            if msg.get("t") != "bs":
                continue
            if "fx" in msg and "fy" in msg:
                fx, fy = int(msg["fx"]), int(msg["fy"])
                k = msg.get("k")
                if isinstance(k, int):
                    seen = ticks_focus.setdefault(k, set())
                    seen.add((fx, fy))
                    if len(seen) > 1:
                        raise SystemExit(
                            f"[{spot_id}] stream {stream} has multiple focus origins on tick k={k}: {sorted(seen)}"
                        )
                tail_coords.append((fx / 256.0, fy / 256.0))
    if not tail_coords:
        raise SystemExit(f"[{spot_id}] stream {stream} contains no bs focus coordinates")
    tail = tail_coords[-30:]
    near_count = sum(1 for x, y in tail if abs(x - at[0]) <= tol_tiles and abs(y - at[1]) <= tol_tiles)
    last_xy = tail[-1]
    last_ok = abs(last_xy[0] - at[0]) <= tol_tiles and abs(last_xy[1] - at[1]) <= tol_tiles
    if near_count * 2 <= len(tail) or not last_ok:
        raise SystemExit(
            f"[{spot_id}] stream {stream} focus mismatch vs {at}: "
            f"{near_count}/{len(tail)} tail msgs near target, last={last_xy}"
        )


def _capture_load_standin(wt: pathlib.Path, ports: tuple[int, int, int], spot: dict, out_dir: pathlib.Path,
                          load_seconds: float, cap: int, near: int, sample: str = "6@1",
                          hello_extra: dict[str, int] | None = None) -> tuple[pathlib.Path, pathlib.Path]:
    """Reset mod belt state, record `sample` from tick 0 while stand-in connects cleanly (`ld=1` -> `ld=0`)."""
    stream = out_dir / "load_stream.jsonl"
    truth = out_dir / "load_truth.json"
    for p in (stream, truth):
        p.unlink(missing_ok=True)
    at = (float(spot["at"][0]), float(spot["at"][1]))
    _reset_bridge_for_spot(wt, ports[2], at)
    size = float(spot.get("size", 64))
    h = size / 2.0
    area = f"{at[0] - h},{at[1] - h},{at[0] + h},{at[1] + h}"

    rec_proc = subprocess.Popen(
        [sys.executable, str(ROOT / "tools" / "belt_sim" / "record.py"),
         "--rcon-port", str(ports[2]),
         "--password-file", str(wt / "server" / "data" / "rcon-password.txt"),
         "--script-output", str(wt / "server" / "data" / "script-output"),
         f"--area={area}", "--ticks", str(int(load_seconds * 60)), "--out", str(truth), "--sample", sample],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    time.sleep(0.6)
    bench_cmd = [
        sys.executable, str(ROOT / "tools" / "belt_bench.py"),
        "--udp-port", str(ports[0]), "--rcon-port", str(ports[2]),
        "--password-file", str(wt / "server" / "data" / "rcon-password.txt"),
        "--bs", "--capture", str(stream),
        f"--teleport={at[0]},{at[1]}", "--warmup", str(max(4.0, load_seconds - 1.0)), "--seconds", "1",
        "--cap", str(cap), "--near", str(near),
    ]
    if hello_extra:
        bench_cmd += ["--hello-extra", json.dumps(hello_extra, separators=(",", ":"))]
    br = subprocess.run(bench_cmd, capture_output=True, text=True)
    rec_out, _ = rec_proc.communicate(timeout=180)
    (out_dir / "load_capture.out").write_text((br.stdout or "") + (br.stderr or "") + "\n---REC---\n" + (rec_out or ""))
    if rec_proc.returncode != 0 or not truth.exists() or not stream.exists():
        raise SystemExit(f"load capture failed for {spot['id']}: see {out_dir / 'load_capture.out'}")
    _verify_stream_focus(stream, at, spot["id"])
    return stream, truth


def _capture_steady_standin(wt: pathlib.Path, ports: tuple[int, int, int], spot: dict, out_dir: pathlib.Path,
                            seconds: float, settle: float, cap: int, near: int, sample: str = "6@1",
                            hello_extra: dict[str, int] | None = None) -> tuple[pathlib.Path, pathlib.Path]:
    """Capture steady-state stand-in `stream.jsonl` and `truth.json` against the shared running server."""
    stream = out_dir / "stream.jsonl"
    truth = out_dir / "truth.json"
    for p in (stream, truth):
        p.unlink(missing_ok=True)
    at = (float(spot["at"][0]), float(spot["at"][1]))
    size = float(spot.get("size", 64))
    _reset_bridge_for_spot(wt, ports[2], at)
    bench_cmd = [
        sys.executable, str(ROOT / "tools" / "belt_bench.py"),
        "--udp-port", str(ports[0]), "--rcon-port", str(ports[2]),
        "--password-file", str(wt / "server" / "data" / "rcon-password.txt"),
        "--bs", "--capture", str(stream),
        f"--teleport={at[0]},{at[1]}", "--warmup", "100000", "--seconds", "1",
        "--cap", str(cap), "--near", str(near),
    ]
    if hello_extra:
        bench_cmd += ["--hello-extra", json.dumps(hello_extra, separators=(",", ":"))]
    client = subprocess.Popen(bench_cmd, cwd=str(wt), stdout=open(out_dir / "client.out", "w"), stderr=subprocess.STDOUT)
    try:
        t0 = time.time()
        while not bvc.first_bs(stream):
            if client.poll() is not None:
                raise SystemExit(f"stand-in stopped waiting for bs: see {out_dir / 'client.out'}")
            if time.time() - t0 > 60:
                raise SystemExit(f"no bs captured in 60s for {spot['id']}")
            time.sleep(0.5)
        bvc.teleport(str(wt), ports[2], at)
        t_s = time.time()
        while True:
            loading = bvc.stream_loading(stream)
            if time.time() - t_s >= settle and loading is False:
                break
            if time.time() - t_s > 180:
                raise SystemExit(f"first load didn't settle in 180s for {spot['id']}")
            time.sleep(0.5)
        h = size / 2.0
        area = f"{at[0] - h},{at[1] - h},{at[0] + h},{at[1] + h}"
        rec = subprocess.run(
            [sys.executable, str(ROOT / "tools" / "belt_sim" / "record.py"),
             "--rcon-port", str(ports[2]),
             "--password-file", str(wt / "server" / "data" / "rcon-password.txt"),
             "--script-output", str(wt / "server" / "data" / "script-output"),
             f"--area={area}", "--ticks", str(int(seconds * 60)), "--out", str(truth), "--sample", sample],
            capture_output=True, text=True,
        )
        (out_dir / "record.out").write_text((rec.stdout or "") + (rec.stderr or ""))
        if rec.returncode != 0:
            raise SystemExit(f"record.py failed for {spot['id']}: see {out_dir / 'record.out'}")
        last = bvc.truth_last_tick(truth)
        t_w = time.time()
        while last is not None and time.time() - t_w < 30:
            k = bvc.stream_last_k(stream)
            if k is not None and k >= last:
                break
            time.sleep(0.5)
    finally:
        bvc.kill_tree(client.pid)
    _verify_stream_focus(stream, at, spot["id"])
    return stream, truth


def evaluate_spot(godot: str, wt: pathlib.Path, spot: dict, spot_dir: pathlib.Path, aspects: tuple[str, ...],
                  replay_args: list[str], prefix: str = "", every_tick: bool = False,
                  engine: str = "v1") -> dict:
    """Replay saved capture(s) for a spot and score requested aspects under `engine` (v1|v2)."""
    at = tuple(spot["at"])
    eff_args = engine_args(engine, replay_args)
    out: dict = {"id": spot["id"], "at": spot["at"], "engine": engine, "aspects": {}}
    steady_aspects = [a for a in aspects if a in ("accuracy", "vacuums", "unison", "motion")]
    stream = spot_dir / "stream.jsonl"
    truth_p = spot_dir / "truth.json"
    if steady_aspects and stream.exists() and truth_p.exists():
        truth = json.loads(truth_p.read_text(encoding="utf-8"))
        draw_p, views, drawn = _replay_spot(godot, wt, stream, truth_p, spot_dir, prefix, eff_args, every_tick=every_tick)
        apply_p = pathlib.Path(str(draw_p) + ".apply.jsonl")
        if "accuracy" in steady_aspects:
            out["aspects"]["accuracy"] = score_accuracy(truth, views, drawn, at, every_tick=every_tick)
        if "vacuums" in steady_aspects:
            out["aspects"]["vacuums"] = score_vacuums(truth, views)
        if "unison" in steady_aspects:
            out["aspects"]["unison"] = score_unison(truth, draw_p, apply_p if apply_p.exists() else None)
        if "motion" in steady_aspects:
            out["aspects"]["motion"] = score_motion(truth, draw_p, apply_p if apply_p.exists() else None)
    if "load" in aspects:
        l_stream = spot_dir / "load_stream.jsonl"
        l_truth_p = spot_dir / "load_truth.json"
        if l_stream.exists() and l_truth_p.exists():
            l_truth = json.loads(l_truth_p.read_text(encoding="utf-8"))
            _, l_views, _ = _replay_spot(godot, wt, l_stream, l_truth_p, spot_dir, prefix + "load_", eff_args, every_tick=every_tick)
            out["aspects"]["load"] = score_load(l_truth, l_views, l_stream)
    if "walk" in aspects:
        walk_p = spot_dir / "walk.json"
        if walk_p.exists():
            wdata = json.loads(walk_p.read_text(encoding="utf-8"))
            out["aspects"]["walk"] = {
                "pass": bool(wdata.get("pass", True)),
                "buckets": wdata.get("buckets", wdata.get("live_buckets", {})),
            }
    if engine == "v2":
        out["v2"] = parse_v2_metrics(spot_dir, stream if stream.exists() else None, prefix=prefix)
        missing_v2_logs = []
        for rname in (f"{prefix}replay.out", f"{prefix}load_replay.out"):
            rp = spot_dir / rname
            if rp.exists() and "[belt-v2]" not in rp.read_text(encoding="utf-8", errors="replace"):
                missing_v2_logs.append(rname)
        if missing_v2_logs:
            out["aspects"]["v2_engine"] = {
                "pass": False,
                "error": f"{', '.join(missing_v2_logs)} missing [belt-v2] telemetry (silent V1 fallback)",
            }
    out["pass"] = all(bool(v.get("pass", True)) for v in out["aspects"].values())
    return out


def walk_cmd(wt: pathlib.Path, save_path: pathlib.Path, ports: tuple[int, int, int], spot: dict,
             spot_dir: pathlib.Path, extra_args: list[str], profile: str | None = None,
             engine: str = "v1") -> list[str]:
    """tools/belt_walk_check.py's command for a spot, with the suite's --profile and --engine."""
    walk_dir = spot_dir / "walk"
    walk_json = spot_dir / "walk.json"
    at = spot["at"]
    eff_args = engine_args(engine, extra_args)
    return [
        sys.executable, str(ROOT / "tools" / "belt_walk_check.py"),
        "--worktree", str(wt), "--save", str(save_path),
        "--ports", f"{ports[0]},{ports[1]},{ports[2]}",
        f"--at={at[0]},{at[1]}", "--size", str(int(spot.get("size", 64))),
        "--keep", str(walk_dir), "--json", str(walk_json),
    ] + ([f"--profile={profile}"] if profile else []) + [f"--client-arg={x}" for x in eff_args]


def _run_walk_spot(wt: pathlib.Path, save_path: pathlib.Path, ports: tuple[int, int, int], spot: dict,
                   spot_dir: pathlib.Path, extra_args: list[str], profile: str | None = None,
                   engine: str = "v1") -> None:
    """Delegate walking-character verification to tools/belt_walk_check.py for a spot."""
    (spot_dir / "walk").mkdir(parents=True, exist_ok=True)
    walk_json = spot_dir / "walk.json"
    cmd = walk_cmd(wt, save_path, ports, spot, spot_dir, extra_args, profile, engine=engine)
    r = subprocess.run(cmd, cwd=str(wt))
    if r.returncode != 0 and not walk_json.exists():
        raise SystemExit(f"belt_walk_check failed for {spot['id']}")


def format_suite_table(results: list[dict], title: str = "Zenith Belt Sim Multi-Area Suite",
                       engine: str | None = None) -> str:
    eng = engine or (results[0].get("engine") if results else None)
    full_title = f"{title} [engine={eng}]" if eng else title
    lines = [full_title, "=" * len(full_title)]
    hdr = f"{'Spot':<22} {'Vis%':>6} {'Ph%':>5} {'MidVac':>6} {'Wipe':>4} {'Gap%':>5} {'Pkt%':>5} {'Jmp/1k':>6} {'Load0-3s':>8} {'Status':>6}"
    lines.append(hdr)
    lines.append("-" * len(hdr))
    for r in results:
        a = r["aspects"]
        acc = a.get("accuracy", {})
        vac = a.get("vacuums", {})
        uni = a.get("unison", {})
        mot = a.get("motion", {})
        ld = a.get("load", {})
        ld_s = "-"
        if ld.get("applicable") and ld.get("phases"):
            p0 = ld["phases"].get("post_ld_0_3s") or ld["phases"].get("during_ld") or {}
            if p0:
                ld_s = f"{p0.get('visible_pct', 0):.1f}%"
        lines.append(
            f"{r['id']:<22} "
            f"{acc.get('visible_pct', 0):>6.1f} "
            f"{acc.get('phantom_pct', 0):>5.2f} "
            f"{vac.get('mid_belt_vacuums', 0):>6d} "
            f"{vac.get('wipe_loops', 0):>4d} "
            f"{uni.get('gap_pct', 0):>5.1f} "
            f"{uni.get('pocket_mismatch_pct', 0):>5.1f} "
            f"{mot.get('big_jumps_per_1k', 0):>6.2f} "
            f"{ld_s:>8} "
            f"{'PASS' if r['pass'] else 'FAIL':>6}"
        )
    v2_rows = [r for r in results if r.get("v2")]
    if v2_rows:
        lines.append("")
        lines.append("Belt v2 Telemetry:")
        for r in v2_rows:
            v2 = r["v2"]
            wm = ", ".join(f"{k}={v}" for k, v in (v2.get("wire_msgs") or {}).items()) or "none"
            tail = (v2.get("log_lines") or [])[-1] if v2.get("log_lines") else "no [belt-v2] log"
            lines.append(f"  {r['id']}: wire[{wm}]; {tail}")
    return "\n".join(lines)


def format_ab_table(new_res: list[dict], old_res: list[dict]) -> str:
    old_by_id = {r["id"]: r for r in old_res}
    lines = ["A/B Comparison (Baseline Flags OFF -> Current Default ON)", "-" * 72]
    lines.append(f"{'Spot':<22} {'Vis% old->new':>15} {'MidVac old->new':>16} {'Pkt% old->new':>15} {'Jmp/1k old->new':>17}")
    for nr in new_res:
        or_ = old_by_id.get(nr["id"], {"aspects": {}})
        na, oa = nr["aspects"], or_["aspects"]
        lines.append(
            f"{nr['id']:<22} "
            f"{oa.get('accuracy', {}).get('visible_pct', 0):>5.1f}->{na.get('accuracy', {}).get('visible_pct', 0):<5.1f}   "
            f"{oa.get('vacuums', {}).get('mid_belt_vacuums', 0):>6d}->{na.get('vacuums', {}).get('mid_belt_vacuums', 0):<6d}   "
            f"{oa.get('unison', {}).get('pocket_mismatch_pct', 0):>5.1f}->{na.get('unison', {}).get('pocket_mismatch_pct', 0):<5.1f}   "
            f"{oa.get('motion', {}).get('big_jumps_per_1k', 0):>6.2f}->{na.get('motion', {}).get('big_jumps_per_1k', 0):<6.2f}"
        )
    return "\n".join(lines)


def run_discover(wt: pathlib.Path, ports: tuple[int, int, int], save_path: pathlib.Path, out_dir: pathlib.Path) -> int:
    out_dir.mkdir(parents=True, exist_ok=True)
    bvc.sync_mod(wt)
    save = wt / "server" / "saves" / "suite-discover.zip"
    save.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(save_path, save)
    proc = bvc.start_server(wt, save, ports, out_dir)
    try:
        print(bvc.rc(wt, ports[2], DISCOVER_LUA.replace("\n", " "), timeout=120), flush=True)
        raw = json.loads((wt / "server" / "data" / "script-output" / "f3d_survey.json").read_text(encoding="utf-8"))
        rows = list(raw.values()) if isinstance(raw, dict) else raw
        for label, key, fn in (
            ("Top splitters", "sp", lambda x: -x["sp"]),
            ("Top labs", "lab", lambda x: -x["lab"]),
            ("Top furnaces", "fur", lambda x: -x["fur"]),
            ("Top undergrounds", "ug", lambda x: -x["ug"]),
            ("Top train stops", "tr", lambda x: -x["tr"]),
        ):
            top = sorted([x for x in rows if x[key] > 0], key=fn)[:5]
            print(f"=== {label} ===")
            for x in top:
                print(f"  at=({x['cx']*32+16},{x['cy']*32+16}) b={x['b']} ug={x['ug']} sp={x['sp']} ins={x['ins']} lab={x['lab']} fur={x['fur']} tr={x['tr']}")
    finally:
        bvc.stop_server(wt)
        bvc.kill_tree(proc.pid)
        save.unlink(missing_ok=True)
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--mode", choices=["stand-in", "live", "analyze", "discover"], default="stand-in")
    ap.add_argument("--worktree", default=str(ROOT))
    ap.add_argument("--save", default="")
    ap.add_argument("--ports", default="34220,34221,34228", help="UDP,Game,RCON ports")
    ap.add_argument("--spots", default="all", help="all or comma-separated spot IDs from --spots-file")
    ap.add_argument("--spots-file", default=str(ROOT / "tools" / "belt_sim_spots.json"))
    ap.add_argument("--aspects", default="accuracy,vacuums,unison,motion,load")
    ap.add_argument("--seconds", type=float, default=10.0)
    ap.add_argument("--settle", type=float, default=30.0)
    ap.add_argument("--load-seconds", type=float, default=15.0)
    ap.add_argument("--stand-in-cap", type=int, default=6000)
    ap.add_argument("--stand-in-near", type=int, default=160)
    ap.add_argument("--keep", default="")
    ap.add_argument("--dir", default="", help="(--mode analyze) directory containing per-spot capture subfolders")
    ap.add_argument("--replay", choices=["update", "every-tick"], default="update",
                    help="replay job cadence: update (fast, job per update tick) or every-tick (--inserter-handoff-slack=0)")
    ap.add_argument("--sample", default="6@1", help="tools/belt_sim/record.py --sample (default 6@1)")
    ap.add_argument("--replay-arg", action="append", default=[])
    ap.add_argument("--engine", choices=VALID_ENGINES, default="v1",
                    help="belt engine under test: v1 (default, existing behavior) or v2 (--belt-engine=v2 + v2 capabilities/telemetry)")
    ap.add_argument("--ab-flags", default="", help="(--mode analyze) baseline CLI flags string for before/after delta")
    ap.add_argument("--godot", default="")
    ap.add_argument("--json", default="")
    test_profile.add_arguments(ap)
    a = ap.parse_args()
    if a.mode != "analyze":
        import test_telemetry
        test_telemetry.refuse_if_locked()
    profile_name = test_profile.chosen(a)
    # Only the live and walk runs start Zenith; stand-in and analyze have no client to give a profile.
    client_runs = a.mode == "live" or "walk" in a.aspects
    profile = test_profile.for_tool(profile_name, pathlib.Path(a.worktree).resolve()) if client_runs else None
    if profile is not None:
        print(profile["line"], flush=True)

    wt = pathlib.Path(a.worktree).resolve()
    ports = tuple(int(p) for p in a.ports.split(","))  # type: ignore[assignment]
    aspects = tuple(x.strip() for x in a.aspects.split(",") if x.strip())
    for asp in aspects:
        if asp not in VALID_ASPECTS:
            raise SystemExit(f"Unknown aspect {asp!r}; valid: {VALID_ASPECTS}")

    saves = wt / "server" / "saves"  # (the standard save; the old one where it is missing)
    save_path = pathlib.Path(a.save) if a.save else next(
        (saves / n for n in ("Zenith Test Nauvis.zip", "Zenith Test.zip") if (saves / n).exists()), saves / "Zenith Test.zip")
    out_dir = pathlib.Path(a.dir or a.keep or (ROOT / "art-src" / "sim-suite" / f"run_{int(time.time())}")).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    if a.mode == "discover":
        return run_discover(wt, ports, save_path, out_dir)

    try:
        godot = bvc.godot_exe(a.godot)
    except SystemExit:
        godot = _check_mod.godot_path() or ""
        if not godot:
            raise
    spots = load_spots(pathlib.Path(a.spots_file), a.spots)
    telemetry = None
    try:
        if str(ROOT / "tools") not in sys.path:
            sys.path.insert(0, str(ROOT / "tools"))
        import test_telemetry  # noqa: E402
        spot_steps = [str(s["id"]) for s in spots]
        telemetry = test_telemetry.start_telemetry(
            f"belt_sim_suite.py --mode {a.mode} --engine {a.engine}",
            f"belt_sim_suite:{a.mode}:{a.engine}",
            checks=spot_steps,
        )
    except Exception:
        telemetry = None

    all_pass = False
    try:
        if a.mode == "stand-in":
            hello_extra = engine_hello_extra(a.engine)
            bvc.sync_mod(wt)
            save = wt / "server" / "saves" / "suite-serve.zip"
            save.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(save_path, save)
            proc = bvc.start_server(wt, save, ports, out_dir)
            try:
                for spot in spots:
                    if telemetry is not None:
                        try:
                            telemetry.set_current(f"capture:{spot['id']}")
                        except Exception:
                            pass
                    sdir = out_dir / spot["id"]
                    sdir.mkdir(parents=True, exist_ok=True)
                    spot_aspects = [x for x in aspects if x in spot.get("aspects", ALL_ASPECTS)] or list(aspects)
                    if any(x in ("accuracy", "vacuums", "unison", "motion") for x in spot_aspects):
                        print(f"[{spot['id']}] capturing steady stand-in ({a.engine}) at {spot['at']}...", flush=True)
                        _capture_steady_standin(wt, ports, spot, sdir, a.seconds, a.settle, a.stand_in_cap,
                                                a.stand_in_near, a.sample, hello_extra=hello_extra)
                    if "load" in aspects and "load" in spot.get("aspects", []):
                        print(f"[{spot['id']}] capturing initial load wave ({a.engine}) at {spot['at']}...", flush=True)
                        _capture_load_standin(wt, ports, spot, sdir, a.load_seconds, a.stand_in_cap,
                                              a.stand_in_near, a.sample, hello_extra=hello_extra)
            finally:
                bvc.stop_server(wt)
                bvc.kill_tree(proc.pid)
                save.unlink(missing_ok=True)
            if "walk" in aspects:
                for spot in spots:
                    if telemetry is not None:
                        try:
                            telemetry.set_current(f"walk:{spot['id']}")
                        except Exception:
                            pass
                    _run_walk_spot(wt, save_path, ports, spot, out_dir / spot["id"], list(a.replay_arg),
                                   profile_name, engine=a.engine)
        elif a.mode == "live":
            bvc.sync_mod(wt)
            save = wt / "server" / "saves" / "suite-serve.zip"
            save.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(save_path, save)
            proc = bvc.start_server(wt, save, ports, out_dir)
            live_client_args = engine_args(a.engine, list(a.replay_arg))
            try:
                for spot in spots:
                    if telemetry is not None:
                        try:
                            telemetry.set_current(f"live:{spot['id']}")
                        except Exception:
                            pass
                    sdir = out_dir / spot["id"]
                    sdir.mkdir(parents=True, exist_ok=True)
                    print(f"[{spot['id']}] capturing windowed live client ({a.engine}) at {spot['at']}...", flush=True)
                    la = argparse.Namespace(
                        worktree=str(wt), ports=a.ports, client_port=ports[0] + 3, at=tuple(spot["at"]),
                        size=float(spot.get("size", 64)), seconds=a.seconds, settle=a.settle, settle_max=180.0,
                        first_bs=60.0, hold60="on", settings="automatic", client_setting=[], record="updates",
                        camera="top", daytime="0", stand_in=False, stand_in_cap=a.stand_in_cap, stand_in_near=a.stand_in_near,
                        reuse_server=True, stop_server=False, save=str(save_path), shots="", json="", main="",
                        record_main=False, tail_wait=30.0, lock="", keep=str(sdir), record_bounds="view",
                        draw_dump="on", dump="", gate_by_id="off", godot_arg=[], client_arg=live_client_args,
                        replay="every-tick", replay_arg=[], godot=godot, analyze=False, stream="", truth="",
                        profile=profile_name, bare=False,
                    )
                    bvc.live(la, wt, ports, sdir, sdir / "shots", "", True, bvc.Lock("", "suite"))
            finally:
                bvc.stop_server(wt)
                bvc.kill_tree(proc.pid)
                save.unlink(missing_ok=True)
            if "walk" in aspects:
                for spot in spots:
                    if telemetry is not None:
                        try:
                            telemetry.set_current(f"walk:{spot['id']}")
                        except Exception:
                            pass
                    _run_walk_spot(wt, save_path, ports, spot, out_dir / spot["id"], list(a.replay_arg),
                                   profile_name, engine=a.engine)

        every_tick = a.replay == "every-tick"
        results = []
        for spot in spots:
            sdir = out_dir / spot["id"]
            if not sdir.exists():
                continue
            if telemetry is not None:
                try:
                    telemetry.set_current(str(spot["id"]))
                except Exception:
                    pass
            results.append(evaluate_spot(godot, wt, spot, sdir, aspects, list(a.replay_arg),
                                         every_tick=every_tick, engine=a.engine))
            if telemetry is not None:
                try:
                    telemetry.mark_done(str(spot["id"]))
                except Exception:
                    pass

        print(format_suite_table(results, engine=a.engine))
        ab_results = None
        if a.ab_flags:
            old_args = shlex.split(a.ab_flags)
            ab_results = []
            for spot in spots:
                sdir = out_dir / spot["id"]
                if not sdir.exists():
                    continue
                ab_results.append(evaluate_spot(godot, wt, spot, sdir, aspects, old_args, prefix="ab_old_",
                                                every_tick=every_tick, engine=a.engine))
            print()
            print(format_ab_table(results, ab_results))

        payload = {"mode": a.mode, "engine": a.engine, "dir": str(out_dir), "results": results, "ab_old": ab_results,
                   "profile": test_profile.record(profile) if profile is not None else None}
        out_json = pathlib.Path(a.json) if a.json else (out_dir / "suite_report.json")
        out_json.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        all_pass = all(r["pass"] for r in results) if results else False
        return 0 if all_pass else 1
    finally:
        if telemetry is not None:
            try:
                telemetry.finish(ok=all_pass)
            except Exception:
                pass


if __name__ == "__main__":
    sys.exit(main())
