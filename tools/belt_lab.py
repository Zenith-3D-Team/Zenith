#!/usr/bin/env python3
"""Lightweight offline Belt Lab: compile compact belt scenarios, run headless Belt v2 / v1 engines,
detect visual and simulation anomalies, A/B compare switches, and export an interactive HTML viewer.

    python tools/belt_lab.py <scenario_or_path>
    python tools/belt_lab.py --all
    python tools/belt_lab.py splitter_priority_deadend --compare v2 v1 --html
    python tools/belt_lab.py tjunction_merge --set "belts.main.tier=red" --ticks 240 --ascii
    python tools/belt_lab.py splitter_priority_deadend --watch
    python tools/belt_lab.py --new my_test
"""
from __future__ import annotations

import argparse
import copy
import json
import math
import os
import pathlib
import shlex
import subprocess
import sys
import tempfile
import time
from typing import Any

sys.stdout.reconfigure(errors="backslashreplace")

REPO = pathlib.Path(__file__).resolve().parent.parent
SCENARIOS_DIR = REPO / "tools" / "belt_lab_scenarios"

GAP = 64
SPLIT_BUFFER = 51
LANE_KEYS = 8

K_STRAIGHT = 1
K_CURVE = 2
K_SPLIT_IN = 5
K_SPLIT_OUT = 6

TIER_STEPS = {
    "yellow": 8,
    "transport-belt": 8,
    "red": 16,
    "fast-transport-belt": 16,
    "blue": 24,
    "express-transport-belt": 24,
    "turbo": 32,
    "turbo-transport-belt": 32,
}

DEFAULT_ITEMS = {
    "empty": 0,
    "none": 0,
    "copper": 1,
    "copper-plate": 1,
    "plate": 1,
    "iron": 2,
    "iron-plate": 2,
    "coal": 3,
    "stone": 4,
    "circuit": 5,
    "electronic-circuit": 5,
    "gear": 6,
    "wire": 7,
}

DIRS = {
    "E": (1, 0),
    "EAST": (1, 0),
    "S": (0, 1),
    "SOUTH": (0, 1),
    "W": (-1, 0),
    "WEST": (-1, 0),
    "N": (0, -1),
    "NORTH": (0, -1),
}

PRIO_MAP = {"none": 0, "": 0, None: 0, "left": 1, "right": 2}


# --- Path & Godot discovery ---------------------------------------------------------------------

def main_checkout() -> pathlib.Path:
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
            cwd=str(REPO),
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if out:
            return pathlib.Path(out).parent
    except (OSError, subprocess.CalledProcessError):
        pass
    return REPO


def godot_path() -> str | None:
    """Godot 4.8 as tools/check.py finds it ($GODOT, else our 4.8 build, else a 4.8 elsewhere)."""
    if str(REPO / "tools") not in sys.path:
        sys.path.insert(0, str(REPO / "tools"))
    import check  # noqa: E402
    return check.godot_path()


def godot_log_path(name: str = "belt_lab") -> pathlib.Path:
    folder = (main_checkout() / "art-src" / "check-logs").resolve()
    folder.mkdir(parents=True, exist_ok=True)
    safe = "".join(c if c.isalnum() or c in "-_" else "_" for c in name)
    return folder / f"{safe}.godot.log"


# --- Geometry & Scenario Compiler ---------------------------------------------------------------

def _norm_dir(d: Any) -> str:
    s = str(d).strip().upper()
    if s not in DIRS:
        raise ValueError(f"Unknown direction {d!r}; expected N, E, S, or W")
    # Return single letter canonical N/E/S/W
    return s[0]


def _dir_basis(d: str) -> tuple[tuple[int, int], tuple[int, int]]:
    fx, fy = DIRS[d]
    # Looking along (fx, fy) in Factorio (+x east, +y south): right = (-fy, fx)
    return (fx, fy), (-fy, fx)


def _tier_step(t: Any) -> int:
    if isinstance(t, (int, float)):
        return max(1, int(t))
    s = str(t).strip().lower()
    if s not in TIER_STEPS:
        raise ValueError(f"Unknown belt tier {t!r}; expected yellow/red/blue/turbo or int step")
    return TIER_STEPS[s]


def _item_id(v: Any, items_map: dict[str, int]) -> int:
    if isinstance(v, (int, float)):
        return int(v)
    s = str(v).strip().lower()
    if s in items_map:
        return int(items_map[s])
    if s.isdigit():
        return int(s)
    raise ValueError(f"Unknown item name {v!r}")


def _parse_fill(fill_spec: Any, lane_len: int, items_map: dict[str, int], uid_gen: list[int]) -> list[list[int]]:
    """Expand a compact fill specification into [[uid, item_id, pos, stack], ...]."""
    if fill_spec is None or fill_spec == "" or fill_spec == "empty":
        return []
    if isinstance(fill_spec, list):
        # Explicit items list: [[pos, item_id?, stack?], ...] or [uid, item, pos, stack]...
        out: list[list[int]] = []
        for entry in fill_spec:
            if isinstance(entry, dict):
                iid = _item_id(entry.get("item", "copper"), items_map)
                pos = int(entry.get("pos", 0))
                stk = int(entry.get("stack", 1))
                uid = int(entry.get("uid", 0))
                if uid <= 0:
                    uid_gen[0] += 1
                    uid = uid_gen[0]
                if 0 <= pos < lane_len:
                    out.append([uid, iid, pos, stk])
            elif isinstance(entry, (int, float)):
                uid_gen[0] += 1
                pos = int(entry)
                if 0 <= pos < lane_len:
                    out.append([uid_gen[0], _item_id("copper", items_map), pos, 1])
            elif isinstance(entry, list) and len(entry) >= 2:
                pos = int(entry[0])
                iid = _item_id(entry[1], items_map)
                stk = int(entry[2]) if len(entry) >= 3 else 1
                uid_gen[0] += 1
                if 0 <= pos < lane_len:
                    out.append([uid_gen[0], iid, pos, stk])
        out.sort(key=lambda r: r[2])
        return out
    if isinstance(fill_spec, str):
        low = fill_spec.strip().lower()
        if low in ("empty", "none", ""):
            return []
        if low == "sparse":
            spacing = 128
            pos0 = 32
            iid = _item_id("copper", items_map)
            stk = 1
            count = None
        elif low == "packed":
            spacing = GAP
            pos0 = 0
            iid = _item_id("copper", items_map)
            stk = 1
            count = None
        else:
            spacing = GAP
            pos0 = 0
            iid = _item_id(low, items_map)
            stk = 1
            count = None
    elif isinstance(fill_spec, dict):
        iid = _item_id(fill_spec.get("item", "copper"), items_map)
        if iid <= 0:
            return []
        spacing = max(GAP, int(fill_spec.get("spacing", GAP)))
        pos0 = int(fill_spec.get("pos0", 0))
        stk = max(1, int(fill_spec.get("stack", 1)))
        c = fill_spec.get("count")
        count = int(c) if c is not None else None
    else:
        raise ValueError(f"Invalid fill spec: {fill_spec!r}")

    out = []
    pos = pos0
    n = 0
    while pos < lane_len and (count is None or n < count):
        uid_gen[0] += 1
        out.append([uid_gen[0], iid, pos, stk])
        pos += spacing
        n += 1
    return out


def _normalize_fill_pair(fill: Any) -> tuple[Any, Any]:
    if isinstance(fill, list) and len(fill) == 2 and not (
        len(fill) > 0 and isinstance(fill[0], (int, float))
    ):
        return fill[0], fill[1]
    return fill, fill


def _make_lm_record(lane: dict[str, Any]) -> list[int]:
    return [
        int(lane["key"]),
        int(lane["kind"]),
        int(lane["len"]),
        int(lane["step"]),
        int(lane["p0"][0]),
        int(lane["p0"][1]),
        int(lane["pm"][0]),
        int(lane["pm"][1]),
        int(lane["p1"][0]),
        int(lane["p1"][1]),
        int(lane["extra"]),
        int(lane["next"]),
    ]


def _edge_sig(its: list[list[int]]) -> tuple[int, int, int, int, int, int]:
    """Return (n, p1, pn, total, fuid, buid) for an out_edge lane, matching belt_sim_watch.lua."""
    n = len(its)
    if n == 0:
        return (0, 0, 0, 0, 0, 0)
    return (
        n,
        int(its[0][2]),
        int(its[-1][2]),
        sum(int(r[3]) for r in its),
        int(its[0][0]),
        int(its[-1][0]),
    )


def _resolve_targets(target: Any, refs: dict[str, Any]) -> list[int]:
    """Resolve symbolic target strings ('out', 'out[0]', 'out[-1].L2', 'sp1.out', etc.) into lane keys."""
    if isinstance(target, list):
        keys: list[int] = []
        for t in target:
            for k in _resolve_targets(t, refs):
                if k not in keys:
                    keys.append(k)
        return keys
    if isinstance(target, int):
        return [target]
    s = str(target).strip()
    if s.isdigit():
        return [int(s)]

    lane_filter: str | None = None
    if "." in s:
        base, lane_filter = s.split(".", 1)
        lane_filter = lane_filter.strip()
    else:
        base = s

    tile_idx: int | None = None
    if "[" in base and base.endswith("]"):
        bname, idx_str = base[:-1].split("[", 1)
        base = bname.strip()
        tile_idx = int(idx_str.strip())

    if base in refs["runs"]:
        tiles: list[dict[str, Any]] = refs["runs"][base]
        if tile_idx is not None:
            tiles = [tiles[tile_idx]]
        out: list[int] = []
        for tile in tiles:
            if lane_filter in (None, "all"):
                out.extend(tile["lanes"])
            elif lane_filter.upper() in ("L1", "1", "LEFT"):
                out.append(tile["lanes"][0])
            elif lane_filter.upper() in ("L2", "2", "RIGHT"):
                out.append(tile["lanes"][1])
            else:
                raise ValueError(f"Unknown lane selector {lane_filter!r} on belt run {base!r}")
        return out

    if base in refs["splitters"]:
        sp = refs["splitters"][base]
        lanes8: list[int] = sp["lanes"]
        if lane_filter in (None, "all"):
            return list(lanes8)
        lf = lane_filter.lower()
        if lf == "in":
            return lanes8[0:4]
        if lf == "out":
            return lanes8[4:8]
        if lf.startswith("in") and lf[2:].isdigit():
            return [lanes8[int(lf[2:])]]
        if lf.startswith("out") and lf[3:].isdigit():
            return [lanes8[4 + int(lf[3:])]]
        if lf.startswith("l") and lf[1:].isdigit():
            idx = int(lf[1:]) - 1
            if 0 <= idx < 8:
                return [lanes8[idx]]
        raise ValueError(f"Unknown lane selector {lane_filter!r} on splitter {base!r}")

    if base in refs["curves"]:
        cv = refs["curves"][base]
        if lane_filter in (None, "all"):
            return list(cv["lanes"])
        if lane_filter.upper() in ("L1", "1", "LEFT"):
            return [cv["lanes"][0]]
        if lane_filter.upper() in ("L2", "2", "RIGHT"):
            return [cv["lanes"][1]]
        raise ValueError(f"Unknown lane selector {lane_filter!r} on curve {base!r}")

    raise ValueError(f"Unknown target {target!r}")


# --- Python Reference Factorio Truth Stepper ----------------------------------------------------

def _fdiv(a: int, b: int) -> int:
    return a // b


def _link_lanes(lanes_by_key: dict[int, dict[str, Any]]) -> tuple[dict[int, int], dict[int, tuple[int, int]], list[dict[str, Any]]]:
    """Compute Factorio geometric links matching belt_sim.gd / belt_v2_adapter.gd."""
    entry_grid: dict[tuple[int, int], list[int]] = {}
    target_grid: dict[tuple[int, int], list[int]] = {}

    for key, l in lanes_by_key.items():
        if not l.get("active", True):
            continue
        p1x, p1y = l["p1"]
        entry_grid.setdefault((_fdiv(p1x, 32), _fdiv(p1y, 32)), []).append(key)
        if l["len"] == 256 and l["kind"] <= K_CURVE:
            p0x, p0y = l["p0"]
            target_grid.setdefault((_fdiv(p0x, 512), _fdiv(p0y, 512)), []).append(key)

    nxt: dict[int, int] = {}
    side_tgt: dict[int, tuple[int, int]] = {}  # key -> (main_key, join_pos)

    for key, a in lanes_by_key.items():
        if not a.get("active", True) or a["kind"] == K_SPLIT_IN:
            continue
        p0x, p0y = a["p0"]
        en = a.get("explicit_next", 0)
        if en > 0 and en in lanes_by_key and lanes_by_key[en].get("active", True):
            nxt[key] = en
            continue
        cx, cy = _fdiv(p0x, 32), _fdiv(p0y, 32)
        found = 0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for b_key in entry_grid.get((cx + dx, cy + dy), ()):
                    if b_key == key:
                        continue
                    b = lanes_by_key[b_key]
                    if abs(p0x - b["p1"][0]) <= 4 and abs(p0y - b["p1"][1]) <= 4:
                        found = b_key
        if found:
            nxt[key] = found
            continue
        # Side-load target check
        sx, sy = _fdiv(p0x, 512), _fdiv(p0y, 512)
        best_k = 0
        best_d = 1e9
        best_at = 0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for b_key in target_grid.get((sx + dx, sy + dy), ()):
                    if b_key // LANE_KEYS == key // LANE_KEYS:
                        continue
                    b = lanes_by_key[b_key]
                    ex, ey = b["p0"]
                    nx, ny = b["p1"]
                    vx, vy = ex - nx, ey - ny
                    n2 = vx * vx + vy * vy
                    if n2 == 0:
                        continue
                    u = ((p0x - nx) * vx + (p0y - ny) * vy) / n2
                    if not (0.05 < u < 0.95):
                        continue
                    px = nx + vx * u
                    py = ny + vy * u
                    d = math.hypot(p0x - px, p0y - py)
                    if d < 140.0 and d < best_d:
                        best_d = d
                        best_k = b_key
                        best_at = int(round((b["len"] - 1) * (1.0 - u)))
        if best_k:
            side_tgt[key] = (best_k, best_at)

    # Identify active splitters
    by_unit: dict[int, dict[int, dict[str, Any]]] = {}
    for key, l in lanes_by_key.items():
        if l.get("active", True) and l["kind"] in (K_SPLIT_IN, K_SPLIT_OUT):
            u = key // LANE_KEYS
            by_unit.setdefault(u, {})[key % LANE_KEYS] = l
    splitters: list[dict[str, Any]] = []
    for u, lines in sorted(by_unit.items()):
        any_l = next(iter(lines.values()))
        ex = int(any_l["extra"])
        inp = ex % 3
        outp = (ex // 3) % 3
        flt = ex // 9
        left = 0
        if 5 in lines and 7 in lines:
            l5, l7 = lines[5], lines[7]
            vx = l5["p0"][0] - l5["p1"][0]
            vy = l5["p0"][1] - l5["p1"][1]
            lx, ly = vy, -vx
            left = 0 if (l5["p0"][0] * lx + l5["p0"][1] * ly) > (l7["p0"][0] * lx + l7["p0"][1] * ly) else 1
        sp_in_prio = -1 if inp == 0 else (left if inp == 1 else 1 - left)
        sp_out_prio = -1 if outp == 0 else (left if outp == 1 else 1 - left)
        splitters.append({
            "unit": u,
            "ins": [[u * 8 + 1, u * 8 + 2], [u * 8 + 3, u * 8 + 4]],
            "outs": [[u * 8 + 5, u * 8 + 6], [u * 8 + 7, u * 8 + 8]],
            "in_prio": sp_in_prio,
            "out_prio": sp_out_prio,
            "filter": flt,
            "out_turn": [1, 1],
            "in_turn": [0, 0],
        })
    return nxt, side_tgt, splitters


class _RefSim:
    """Compact exact Factorio 2.1 transport-line stepper for offline truth & bre emulation."""

    def __init__(self, lanes_by_key: dict[int, dict[str, Any]], items_by_key: dict[int, list[list[int]]], uid_gen: list[int]):
        self.lanes = lanes_by_key
        self.items: dict[int, list[list[int]]] = {k: [list(r) for r in v] for k, v in items_by_key.items()}
        self.uid_gen = uid_gen
        self.sp_state: dict[int, dict[str, Any]] = {}  # persist out_turn/in_turn across relinks
        self.nxt: dict[int, int] = {}
        self.side_tgt: dict[int, tuple[int, int]] = {}
        self.splitters: list[dict[str, Any]] = []
        self.relink()

    def relink(self) -> None:
        self.nxt, self.side_tgt, new_sp = _link_lanes(self.lanes)
        for sp in new_sp:
            old = self.sp_state.get(sp["unit"])
            if old:
                sp["out_turn"] = list(old["out_turn"])
                sp["in_turn"] = list(old["in_turn"])
            self.sp_state[sp["unit"]] = sp
        self.splitters = new_sp

    def _step_pure_cycle(self, cyc: list[int]) -> None:
        # Factorio cuts a closed plain belt ring at min(cyc) -> nxt[min(cyc)] and steps it as one ring with ring_seam_place.
        cut_front = min(cyc)
        ordered: list[int] = []
        cur = self.nxt[cut_front]
        while True:
            ordered.append(cur)
            if cur == cut_front:
                break
            cur = self.nxt[cur]
        # Walk backwards from exit of cut_front (offset 0) up to entry of cut_back (offset L_total - 1)
        offsets: dict[int, int] = {}
        spans: list[tuple[int, int, int]] = []  # (start, end, key)
        total_len = 0
        for k in reversed(ordered):
            llen = self.lanes[k]["len"]
            offsets[k] = total_len
            spans.append((total_len, total_len + llen, k))
            total_len += llen

        r_items: list[tuple[int, int, list[int]]] = []  # (rpos, step, item)
        for k in ordered:
            off = offsets[k]
            st = self.lanes[k]["step"]
            for it in self.items.get(k, []):
                r_items.append((off + it[2], st, it))
        if not r_items:
            return
        r_items.sort(key=lambda x: x[0])

        placed: list[tuple[int, list[int]]] = []
        rpos0, step0, it0 = r_items[0]
        nw = rpos0 - step0
        wrapped = False
        if nw < 0:
            if len(r_items) == 1:
                walked = total_len + nw
                seam = max(total_len + 2 * nw, 0)
                at = min(walked, seam)
            else:
                hind = r_items[-1][0]
                walked = max(total_len + nw, hind)
                seam = max(total_len + 2 * nw, hind - step0 + GAP, 0)
                at = min(walked, seam)
            if at < total_len:
                placed.append((at, it0))
                front_bound = 0
                wrapped = True
            else:
                placed.append((0, it0))
                front_bound = GAP
        else:
            placed.append((nw, it0))
            front_bound = nw + GAP

        if not wrapped or len(r_items) > 1:
            for idx in range(1, len(r_items)):
                rpos, st, it = r_items[idx]
                target = max(min(front_bound, rpos), rpos - st)
                placed.append((target, it))
                front_bound = target + GAP

        for k in ordered:
            self.items[k] = []
        for nrpos, it in placed:
            placed_k = ordered[0]
            local_pos = nrpos
            for s0, s1, sk in spans:
                if s0 <= nrpos < s1:
                    placed_k = sk
                    local_pos = nrpos - s0
                    break
            it[2] = local_pos
            self.items[placed_k].append(it)
        for k in ordered:
            if len(self.items[k]) > 1:
                self.items[k].sort(key=lambda r: r[2])

    def step(self) -> None:
        # Step order: downstream / output chains first, then splitters (outputs before inputs).
        # K_SPLIT_IN lanes step inside the splitter phase, so plain-lane traversal stops before K_SPLIT_IN.
        plain_keys = {
            k for k, l in self.lanes.items()
            if l.get("active", True) and not l.get("off", False) and l["kind"] != K_SPLIT_IN
        }
        state_visit: dict[int, int] = {}
        order: list[int] = []

        # Detect and step closed pure plain cycles first using Factorio's ring_seam placement
        for k in sorted(plain_keys):
            if state_visit.get(k, 0) != 0:
                continue
            path: list[int] = []
            idx_map: dict[int, int] = {}
            cur = k
            while cur in plain_keys and state_visit.get(cur, 0) == 0:
                idx_map[cur] = len(path)
                path.append(cur)
                state_visit[cur] = 1
                nx = self.nxt.get(cur, 0)
                if nx in idx_map:
                    cyc = path[idx_map[nx]:]
                    self._step_pure_cycle(cyc)
                    for ck in cyc:
                        state_visit[ck] = 2
                    break
                cur = nx
            for pk in path:
                if state_visit.get(pk, 0) == 1:
                    state_visit[pk] = 0

        def dfs(k: int) -> None:
            if k not in plain_keys:
                return
            st = state_visit.get(k, 0)
            if st != 0:
                return
            state_visit[k] = 1
            nx = self.nxt.get(k, 0)
            if nx in plain_keys:
                dfs(nx)
            state_visit[k] = 2
            order.append(k)

        for k in sorted(plain_keys):
            dfs(k)

        # Partition plain lanes around K_SPLIT_IN: lanes upstream of a splitter input (stopping before
        # K_SPLIT_OUT so output belts still step before splitters in feedback loops) must step AFTER
        # _step_split_input so an item transferring onto K_SPLIT_IN isn't double-stepped in one tick.
        preds: dict[int, list[int]] = {}
        pre_split_seeds: list[int] = []
        for k in plain_keys:
            nx = self.nxt.get(k, 0)
            if nx in plain_keys:
                preds.setdefault(nx, []).append(k)
            elif nx in self.lanes and self.lanes[nx].get("active", True) and self.lanes[nx]["kind"] == K_SPLIT_IN:
                pre_split_seeds.append(k)
        pre_split: set[int] = set()
        stack = list(pre_split_seeds)
        while stack:
            ck = stack.pop()
            if ck in pre_split or self.lanes[ck]["kind"] == K_SPLIT_OUT:
                continue
            pre_split.add(ck)
            for pk in preds.get(ck, []):
                if pk not in pre_split:
                    stack.append(pk)

        for k in order:
            if k not in pre_split:
                self._step_plain(k)

        # Now step splitters (both sides, respecting in_turn / in_prio / out_turn / out_prio / filter)
        for sp in self.splitters:
            u = sp["unit"]
            sp_in0 = self.lanes.get(u * 8 + 1)
            if not sp_in0 or not sp_in0.get("active", True) or sp_in0.get("off", False):
                continue
            for side in (0, 1):
                first = sp["in_prio"] if sp["in_prio"] >= 0 else sp["in_turn"][side]
                for half in (first, 1 - first):
                    in_k = sp["ins"][half][side]
                    self._step_split_input(sp, side, half, in_k)

        for k in order:
            if k in pre_split:
                self._step_plain(k)

    def _lane_front_gap_constraint(self, key: int) -> int:
        """Return minimum allowed front position (in 1/256) before next lane or dead-end wall."""
        l = self.lanes[key]
        nx = self.nxt.get(key, 0)
        if nx == 0:
            if key in self.side_tgt:
                return -10**9  # side-load handled specially
            if l.get("out_edge", False):
                return -10**9  # open square exit
            return 0  # dead end stops at pos 0
        nl = self.lanes[nx]
        if nl.get("off", False):
            return 0
        nitems = self.items.get(nx, [])
        if not nitems:
            return -10**9  # empty next lane
        # Earliest allowed crossing puts item at nx[last] + GAP - len(nl),
        # i.e. on key it cannot go closer than 0 if entering nx would put it > len(nl)-1 (actually back of nl + GAP >= len(nl))
        back_nx = nitems[-1][2]
        # Equivalent distance on key: an item crossing out by delta lands at nl.len - delta
        # Wait: pos 0 -> transfers at < 0: lands at nl.len + new_pos (>= back_nx + GAP -> new_pos >= back_nx + GAP - nl.len)
        return back_nx + GAP - nl["len"]

    def _step_plain(self, key: int) -> None:
        l = self.lanes[key]
        step = l["step"]
        arr = self.items.get(key, [])
        if not arr:
            return
        nx = self.nxt.get(key, 0)
        side = self.side_tgt.get(key)
        limit = -10**9
        if nx == 0 and side is None:
            limit = -10**9 if l.get("out_edge", False) else 0
        elif nx > 0:
            limit = self._lane_front_gap_constraint(key)

        new_arr: list[list[int]] = []
        front_bound = limit
        for idx, it in enumerate(arr):
            pos = it[2]
            if idx == 0 and side is not None and pos - step < 0:
                # Try side-load into main_key at join_at (with limit 63 behind main item ahead)
                main_k, join_at = side
                if self._try_sideload(main_k, join_at, it, step - pos):
                    continue
                np = max(0, pos - step)
                it[2] = np
                new_arr.append(it)
                front_bound = np + GAP
                continue

            if idx == 0 and nx > 0 and pos - step < 0:
                np = pos - step
                if np >= limit:
                    nl = self.lanes[nx]
                    land = nl["len"] + np
                    if land < nl["len"]:
                        self.items.setdefault(nx, []).append([it[0], it[1], land, it[3]])
                        # Maintain sorted invariant in case nx had nothing
                        self.items[nx].sort(key=lambda r: r[2])
                        continue
                np = max(0, np, limit)
                it[2] = np
                new_arr.append(it)
                front_bound = np + GAP
                continue

            if idx == 0 and nx == 0 and side is None and l.get("out_edge", False) and pos - step < 0:
                # Ran off open square edge
                continue

            # (a priority input's item squeezed closer than GAP, see _try_split_cross: held where it is, never pushed back)
            target = max(min(front_bound, pos) if idx > 0 else limit, pos - step)
            it[2] = target
            new_arr.append(it)
            front_bound = target + GAP
        self.items[key] = new_arr

    def _try_sideload(self, main_k: int, join_at: int, it: list[int], rem_step: int) -> bool:
        m = self.lanes.get(main_k)
        if not m or m.get("off", False):
            return False
        m_items = self.items.get(main_k, [])
        # Factorio side-load rule: main lane has priority; item lands at join_at - rem (clamped >= 0),
        # cannot get closer than 63 ahead or 64 behind existing items on main lane
        target = max(0, join_at - min(rem_step, m["step"]))
        for mi in m_items:
            mp = mi[2]
            if mp <= target and target - mp < 63:
                return False
            if mp > target and mp - target < GAP:
                return False
        m_items.append([it[0], it[1], target, it[3]])
        m_items.sort(key=lambda r: r[2])
        self.items[main_k] = m_items
        return True

    def _step_split_input(self, sp: dict[str, Any], side: int, half: int, key: int) -> None:
        l = self.lanes.get(key)
        if not l or not l.get("active", True):
            return
        step = l["step"]
        arr = self.items.get(key, [])
        if not arr:
            return

        new_arr: list[list[int]] = []
        front_bound = 0
        for idx, it in enumerate(arr):
            pos = it[2]
            if idx == 0 and pos - step < 0:
                if self._try_split_cross(sp, side, half, it, step - pos):
                    continue
                np = 0
                it[2] = np
                new_arr.append(it)
                front_bound = np + GAP
            else:
                target = max(min(front_bound, pos) if idx > 0 else 0, pos - step)
                it[2] = target
                new_arr.append(it)
                front_bound = target + GAP
        self.items[key] = new_arr

    def _try_split_cross(self, sp: dict[str, Any], side: int, half: int, it: list[int], rem: int) -> bool:
        outs = [sp["outs"][0][side], sp["outs"][1][side]]
        if sp["filter"] > 0:
            fh = sp["out_prio"] if sp["out_prio"] >= 0 else 0
            cand = [outs[fh if it[1] == sp["filter"] else 1 - fh]]
        elif sp["out_prio"] >= 0:
            p = sp["out_prio"]
            cand = [outs[p], outs[1 - p]]
        else:
            t = sp["out_turn"][side]
            cand = [outs[t], outs[1 - t]]

        for ok_idx, ok_k in enumerate(cand):
            ol = self.lanes.get(ok_k)
            if not ol or not ol.get("active", True) or ol.get("off", False):
                continue
            olen = ol["len"]
            oarr = self.items.get(ok_k, [])
            at = olen - SPLIT_BUFFER - rem
            if oarr:
                at = max(at, oarr[-1][2] + GAP)
            # Input priority (measured on Factorio 2.1, tools/belt_live/v2/inprio_measure.py, docs/BELT-DETERMINISM.md):
            # the priority input's item goes in at the output's very back (olen - 1) even with no room, however close
            # to the hindmost item (63 behind on a full dead end, down to 7 on a moving one), unless that hindmost
            # item is already there. Without a priority, or from the other input, a full output takes nothing.
            if at >= olen and sp["in_prio"] == half and (not oarr or oarr[-1][2] < olen - 1):
                at = olen - 1
            if at < olen:
                oarr.append([it[0], it[1], at, it[3]])
                oarr.sort(key=lambda r: r[2])
                self.items[ok_k] = oarr
                which_half = 0 if ok_k == outs[0] else 1
                sp["out_turn"][side] = 1 - which_half
                # (measured, lt-v2-prio) under an input priority the priority input goes first once it is cleared
                sp["in_turn"][side] = sp["in_prio"] if sp["in_prio"] >= 0 else 1 - half
                return True
        return False


def compile_scenario(spec: dict[str, Any], engine_override: str | None = None,
                     extra_switches: list[str] | None = None,
                     ticks_override: int | None = None) -> dict[str, Any]:
    """Compile a declarative JSON scenario into wire records, truth deltas, and check metadata."""
    s = copy.deepcopy(spec)
    ticks = int(ticks_override if ticks_override is not None else s.get("ticks", 180))
    draw_lag = max(0, min(30, int(s.get("draw_lag", 6))))
    update_every = max(1, int(s.get("update_every", 6)))
    bre_delay = max(1, int(s.get("bre_delay", 2)))
    engine = engine_override or str(s.get("engine", "v2"))
    belt_height = float(s.get("belt_height", 0.16))

    items_map = dict(DEFAULT_ITEMS)
    for k, v in s.get("items", {}).items():
        items_map[str(k).strip().lower()] = int(v)

    uid_gen = [int(s.get("uid_start", 100000))]
    next_unit = int(s.get("unit_start", 1000))

    lanes_by_key: dict[int, dict[str, Any]] = {}
    items_init: dict[int, list[list[int]]] = {}
    refs: dict[str, Any] = {"runs": {}, "splitters": {}, "curves": {}}

    # 1. Expand straight belt runs
    for b in s.get("belts", []):
        bid = str(b["id"])
        d = _norm_dir(b.get("dir", "E"))
        fwd, right = _dir_basis(d)
        step = _tier_step(b.get("tier", "yellow"))
        fx_t, fy_t = int(b["from"][0]), int(b["from"][1])
        if "to" in b and b["to"] is not None:
            tx_t, ty_t = int(b["to"][0]), int(b["to"][1])
            dx, dy = tx_t - fx_t, ty_t - fy_t
            if dx != 0 and dy != 0:
                raise ValueError(f"Belt run {bid!r} must be axis-aligned: {b['from']} -> {b['to']}")
            n_tiles = max(abs(dx), abs(dy)) + 1
            step_x = 0 if dx == 0 else (1 if dx > 0 else -1)
            step_y = 0 if dy == 0 else (1 if dy > 0 else -1)
            if n_tiles > 1 and (step_x, step_y) != fwd:
                raise ValueError(f"Belt run {bid!r} endpoints {b['from']}->{b['to']} disagree with dir {d!r}")
        else:
            n_tiles = max(1, int(b.get("length", 1)))

        f1, f2 = _normalize_fill_pair(b.get("fill", "empty"))
        out_edge = bool(b.get("out_edge", False))
        tiles_ref: list[dict[str, Any]] = []
        for idx in range(n_tiles):
            tx = fx_t + fwd[0] * idx
            ty = fy_t + fwd[1] * idx
            unit = next_unit
            next_unit += 1
            cx = tx * 256 + 128
            cy = ty * 256 + 128
            k1 = unit * LANE_KEYS + 1
            k2 = unit * LANE_KEYS + 2
            for ln_idx, key, off in ((1, k1, -60), (2, k2, +60)):
                p0 = [cx + 128 * fwd[0] + off * right[0], cy + 128 * fwd[1] + off * right[1]]
                pm = [cx + off * right[0], cy + off * right[1]]
                p1 = [cx - 127 * fwd[0] + off * right[0], cy - 127 * fwd[1] + off * right[1]]
                is_last = (idx == n_tiles - 1)
                lanes_by_key[key] = {
                    "key": key,
                    "unit": unit,
                    "line": ln_idx,
                    "kind": K_STRAIGHT,
                    "len": 256,
                    "step": step,
                    "p0": p0,
                    "pm": pm,
                    "p1": p1,
                    "extra": 0,
                    "next": -1 if (is_last and out_edge) else 0,
                    "out_edge": is_last and out_edge,
                    "dir": d,
                    "fwd": list(fwd),
                    "run_id": bid,
                    "tile_idx": idx,
                    "tile": [tx, ty],
                    "active": True,
                    "off": bool(b.get("off", False)),
                }
                items_init[key] = _parse_fill(f1 if ln_idx == 1 else f2, 256, items_map, uid_gen)
            if idx > 0:
                prev_tile = tiles_ref[-1]
                lanes_by_key[prev_tile["lanes"][0]]["explicit_next"] = k1
                lanes_by_key[prev_tile["lanes"][1]]["explicit_next"] = k2
            tiles_ref.append({"unit": unit, "tx": tx, "ty": ty, "lanes": [k1, k2]})
        refs["runs"][bid] = tiles_ref

    # 2. Expand curves (optional)
    for cv in s.get("curves", []):
        cid = str(cv["id"])
        fd = _norm_dir(cv["from_dir"])
        td = _norm_dir(cv["to_dir"])
        fwd_in, right_in = _dir_basis(fd)
        fwd_out, right_out = _dir_basis(td)
        # Turn sign: dot(fwd_out, right_in) > 0 => turning right; < 0 => turning left
        turn = fwd_out[0] * right_in[0] + fwd_out[1] * right_in[1]
        if turn == 0:
            raise ValueError(f"Curve {cid!r} must be a 90-degree turn: {fd} -> {td}")
        tx, ty = int(cv["at"][0]), int(cv["at"][1])
        unit = next_unit
        next_unit += 1
        cx = tx * 256 + 128
        cy = ty * 256 + 128
        step = _tier_step(cv.get("tier", "yellow"))
        f1, f2 = _normalize_fill_pair(cv.get("fill", "empty"))
        # Curve corner: if turning right (+1), corner is at cx + 128*right_in - 128*fwd_in...
        # Using center offset + entry/exit matching straight tile edges:
        k1 = unit * LANE_KEYS + 1
        k2 = unit * LANE_KEYS + 2
        lane_specs = (
            (1, -60, 295 if turn > 0 else 106),
            (2, +60, 106 if turn > 0 else 295),
        )
        for ln_idx, off, llen in lane_specs:
            key = unit * LANE_KEYS + ln_idx
            p1 = [cx - 127 * fwd_in[0] + off * right_in[0], cy - 127 * fwd_in[1] + off * right_in[1]]
            p0 = [cx + 128 * fwd_out[0] + off * right_out[0], cy + 128 * fwd_out[1] + off * right_out[1]]
            pm = [int(round((p0[0] + p1[0]) * 0.5 + turn * 20 * (-fwd_in[0] + fwd_out[0]) * 0.2)),
                  int(round((p0[1] + p1[1]) * 0.5 + turn * 20 * (-fwd_in[1] + fwd_out[1]) * 0.2))]
            # Keep exact arc midpoint along quarter circle around the pivot tile corner
            r = 128 - turn * off
            pivot_x = cx + 128 * turn * right_in[0] - 128 * fwd_in[0]
            pivot_y = cy + 128 * turn * right_in[1] - 128 * fwd_in[1]
            # Midpoint vector along angle bisecting entry (-fwd_in? wait: entry dir - right)
            vx = (p1[0] - pivot_x) + (p0[0] - pivot_x)
            vy = (p1[1] - pivot_y) + (p0[1] - pivot_y)
            vn = math.hypot(vx, vy)
            if vn > 1e-6:
                pm = [int(round(pivot_x + vx / vn * r)), int(round(pivot_y + vy / vn * r))]
            lanes_by_key[key] = {
                "key": key,
                "unit": unit,
                "line": ln_idx,
                "kind": K_CURVE,
                "len": llen,
                "step": step,
                "p0": p0,
                "pm": pm,
                "p1": p1,
                "extra": 0,
                "next": 0,
                "out_edge": False,
                "dir": td,
                "fwd": list(fwd_out),
                "run_id": cid,
                "tile_idx": 0,
                "tile": [tx, ty],
                "active": True,
                "off": bool(cv.get("off", False)),
            }
            items_init[key] = _parse_fill(f1 if ln_idx == 1 else f2, llen, items_map, uid_gen)
        refs["curves"][cid] = {"unit": unit, "lanes": [k1, k2]}

    # 3. Expand splitters (8 lanes: 1..4 SPLIT_IN len 179, 5..8 SPLIT_OUT len 128)
    for sp in s.get("splitters", []):
        sid = str(sp["id"])
        d = _norm_dir(sp.get("dir", "E"))
        fwd, right = _dir_basis(d)
        step = _tier_step(sp.get("tier", "yellow"))
        tx0, ty0 = int(sp["at"][0]), int(sp["at"][1])
        unit = next_unit
        next_unit += 1
        # Center of 2-tile splitter lies halfway between tile at and at + right
        cx = tx0 * 256 + 128 + 128 * right[0]
        cy = ty0 * 256 + 128 + 128 * right[1]
        inp = PRIO_MAP.get(str(sp.get("in_prio", "none")).lower(), 0)
        outp = PRIO_MAP.get(str(sp.get("out_prio", "none")).lower(), 0)
        flt = _item_id(sp.get("filter", 0), items_map)
        extra = inp + 3 * outp + 9 * flt

        def _sp_fills(val: Any) -> list[Any]:
            if isinstance(val, list) and len(val) == 4:
                return val
            return [val, val, val, val]

        fin = _sp_fills(sp.get("fill_in", sp.get("fill", "empty")))
        fout = _sp_fills(sp.get("fill_out", sp.get("fill", "empty")))
        offsets = (-188, -68, 68, 188)
        lanes8: list[int] = []
        for slot in range(8):
            ln_idx = slot + 1
            key = unit * LANE_KEYS + ln_idx
            is_in = slot < 4
            off = offsets[slot % 4]
            llen = 179 if is_in else 128
            kind = K_SPLIT_IN if is_in else K_SPLIT_OUT
            if is_in:
                p0 = [cx + 51 * fwd[0] + off * right[0], cy + 51 * fwd[1] + off * right[1]]
                pm = [cx - 38 * fwd[0] + off * right[0], cy - 38 * fwd[1] + off * right[1]]
                p1 = [cx - 127 * fwd[0] + off * right[0], cy - 127 * fwd[1] + off * right[1]]
                fill_s = fin[slot]
            else:
                p0 = [cx + 128 * fwd[0] + off * right[0], cy + 128 * fwd[1] + off * right[1]]
                pm = [cx + 64 * fwd[0] + off * right[0], cy + 64 * fwd[1] + off * right[1]]
                p1 = [cx + 1 * fwd[0] + off * right[0], cy + 1 * fwd[1] + off * right[1]]
                fill_s = fout[slot - 4]
            out_edge = (not is_in) and bool(sp.get("out_edge", False))
            lanes_by_key[key] = {
                "key": key,
                "unit": unit,
                "line": ln_idx,
                "kind": kind,
                "len": llen,
                "step": step,
                "p0": p0,
                "pm": pm,
                "p1": p1,
                "extra": extra,
                "next": -1 if out_edge else 0,
                "out_edge": out_edge,
                "dir": d,
                "fwd": list(fwd),
                "run_id": sid,
                "tile_idx": 0 if (slot % 4) < 2 else 1,
                "tile": [tx0 + (0 if (slot % 4) < 2 else right[0]), ty0 + (0 if (slot % 4) < 2 else right[1])],
                "active": True,
                "off": bool(sp.get("off", False)),
            }
            items_init[key] = _parse_fill(fill_s, llen, items_map, uid_gen)
            lanes8.append(key)
        refs["splitters"][sid] = {"unit": unit, "lanes": lanes8, "dir": d}

    # 3b. (v2-build-flicker) tiles a "build" event places, or listed in "absent", start without a belt: not loaded
    # at tick 0 (no lm/sl), placed (lm + reads of it and its neighbours, as the bridge's load_belt) at the build's tick
    absent_keys: set[int] = set()
    for tgt in s.get("absent", []):
        absent_keys.update(_resolve_targets(tgt, refs))
    for ev in s.get("events", []):
        if str(ev.get("type", "")).lower() == "build" and not ev.get("present", False):
            absent_keys.update(_resolve_targets(ev["target"], refs))
    for ak in absent_keys:
        if ak in lanes_by_key:
            lanes_by_key[ak]["active"] = False
            items_init[ak] = []

    # 4. Pre-process events & run reference Factorio simulation across [0 .. ticks + draw_lag - 1]
    total_sim_ticks = ticks + draw_lag
    raw_events = list(s.get("events", []))
    by_tick_actions: dict[int, list[dict[str, Any]]] = {}
    for ev in raw_events:
        if ev.get("type") in ("feed", "drain", "pc", "bridge_pc"):
            t0 = int(ev.get("start", ev.get("at", 0)))
            t1 = int(ev.get("end", total_sim_ticks - 1))
            every = max(1, int(ev.get("every", 1)))
            for tt in range(t0, min(t1 + 1, total_sim_ticks), every):
                by_tick_actions.setdefault(tt, []).append(ev)
        else:
            at_t = int(ev.get("at", ev.get("tick", 0)))
            if 0 <= at_t < total_sim_ticks:
                by_tick_actions.setdefault(at_t, []).append(ev)

    # Optional bridge-level automatic pc_every setting
    bridge_cfg = s.get("bridge", {})
    pc_every = int(bridge_cfg.get("pc_every", 24))
    if pc_every > 0:
        pc_keys_default = bridge_cfg.get("pc_target")
        for tt in range(pc_every, total_sim_ticks, pc_every):
            by_tick_actions.setdefault(tt, []).append({
                "type": "_auto_pc",
                "target": pc_keys_default,
                "mode": str(bridge_cfg.get("pc_mode", "current")),
                "include_pu": bool(bridge_cfg.get("include_pu", True)),
            })

    sim_ref = _RefSim(lanes_by_key, items_init, uid_gen)
    # 3c. Trim any t=0 packed tail item closer than GAP behind an active upstream lane's front item
    # (curves len=295/106 and K_SPLIT_IN len=179 leave 39/42/51u tails that collide across seams at t=0)
    for src_k in sorted(sim_ref.nxt.keys()):
        src_l = lanes_by_key.get(src_k)
        if not src_l or not src_l.get("active", True) or src_l["kind"] == K_SPLIT_IN:
            continue
        dst_k = sim_ref.nxt[src_k]
        dst_l = lanes_by_key.get(dst_k)
        if not dst_l or not dst_l.get("active", True):
            continue
        src_its = sim_ref.items.get(src_k, [])
        dst_its = sim_ref.items.get(dst_k, [])
        if not src_its or not dst_its:
            continue
        front_pos = src_its[0][2]
        dst_len = int(dst_l["len"])
        while dst_its and (dst_len - dst_its[-1][2]) + front_pos < GAP:
            dst_its.pop()
    events_by_tick: dict[str, list[dict[str, Any]]] = {}
    pc_by_tick: dict[str, list[dict[str, Any]]] = {}
    truth_deltas: dict[str, dict[str, Any]] = {}
    truth_frames: list[dict[int, list[list[int]]]] = []
    mutated_lanes_by_tick: dict[int, set[int]] = {}
    mined_keys_by_tick: dict[int, list[int]] = {}
    prev_truth: dict[int, list[list[int]] | None] = {}

    # Emit initial tick-0 lm + sl packet
    lm0: list[int] = []
    sl0: list[int] = []
    of0: list[int] = []
    seen_units_off: set[int] = set()
    edge_last: dict[int, tuple[int, int, int, int, int, int]] = {}
    for key in sorted(lanes_by_key.keys()):
        l = lanes_by_key[key]
        if not l.get("active", True):
            continue
        lm0.extend(_make_lm_record(l))
        its = sim_ref.items.get(key, [])
        sl0.extend([key, 0, len(its)])
        for r in its:
            sl0.extend(r)
        if l.get("out_edge", False):
            edge_last[key] = _edge_sig(its)
        if l.get("off", False) and l["unit"] not in seen_units_off:
            seen_units_off.add(l["unit"])
            of0.extend([l["unit"], 1])
    ev0: dict[str, Any] = {"lm": lm0, "sl": sl0}
    if of0:
        ev0["of"] = of0
    events_by_tick.setdefault("0", []).append(ev0)

    for t in range(total_sim_ticks):
        if t > 0:
            sim_ref.step()

        tick_msgs: list[dict[str, Any]] = []
        tick_pcs: list[dict[str, Any]] = []
        muts: set[int] = set()

        for act in by_tick_actions.get(t, []):
            atype = str(act.get("type", "")).lower()
            if atype == "mine":
                tkeys = _resolve_targets(act["target"], refs)
                drop_units = {k // LANE_KEYS for k in tkeys}
                drop_keys = [k for k, l in lanes_by_key.items() if l.get("active", True) and l["unit"] in drop_units]
                # Neighboring loaded lanes whose next pointed to any dropped key get reloaded (`lm` + `sl`)
                neighbors: list[int] = []
                for k, nx_k in list(sim_ref.nxt.items()):
                    if nx_k in drop_keys and k not in drop_keys:
                        neighbors.append(k)
                # Also reload splitter unit if one of its outputs fed the dropped key
                reload_units = {nk // LANE_KEYS for nk in neighbors}
                for dk in drop_keys:
                    lanes_by_key[dk]["active"] = False
                    sim_ref.items.pop(dk, None)
                    muts.add(dk)
                sim_ref.relink()
                reload_lm: list[int] = []
                reload_sl_keys: list[int] = []
                for nk, nl in sorted(lanes_by_key.items()):
                    if nl.get("active", True) and nl["unit"] in reload_units:
                        reload_lm.extend(_make_lm_record(nl))
                        reload_sl_keys.append(nk)
                mined_keys_by_tick.setdefault(t, []).extend(sorted(drop_keys))
                ev_m: dict[str, Any] = {"dl": sorted(drop_keys)}
                if reload_lm:
                    ev_m["lm"] = reload_lm
                    ev_m["sl_truth"] = reload_sl_keys
                tick_msgs.append(ev_m)

            elif atype == "build":
                # (v2-build-flicker) a belt placed: its lanes loaded (lm + an empty read), the lanes that now lead
                # into it sent again with a read (the bridge's next_check), the ones it leads into read (catch-up)
                tkeys = [k for k in _resolve_targets(act["target"], refs) if not lanes_by_key[k].get("active", True)]
                if tkeys:
                    for bk in tkeys:
                        lanes_by_key[bk]["active"] = True
                        sim_ref.items[bk] = []
                        muts.add(bk)
                    sim_ref.relink()
                    ups = sorted(k for k, nx_k in sim_ref.nxt.items() if nx_k in tkeys and k not in tkeys)
                    downs = sorted({sim_ref.nxt[k] for k in tkeys if sim_ref.nxt.get(k, 0)})
                    up_units = {k // LANE_KEYS for k in ups}
                    b_lm: list[int] = []
                    for bk in sorted(tkeys):
                        b_lm.extend(_make_lm_record(lanes_by_key[bk]))
                    for nk, nl in sorted(lanes_by_key.items()):
                        if nl.get("active", True) and nl["unit"] in up_units:
                            b_lm.extend(_make_lm_record(nl))
                    tick_msgs.append({"lm": b_lm, "sl_truth": sorted(set(tkeys) | set(ups) | set(downs))})

            elif atype == "rotate":
                # (v2-underground-relay) a straight belt turned in place (R): its lanes keep their keys and their items
                # (lane and place along it), their geometry turns to `to_dir`; the lanes that fed it no longer do
                # (relinked by geometry). Sent as the bridge does: the belt's lanes again (lm) with a read, and the
                # lanes that fed it read. The analysis scores ticks before it on the old geometry (lanes' "before").
                tkeys = [k for k in _resolve_targets(act["target"], refs) if lanes_by_key[k].get("active", True)]
                nd = _norm_dir(act["to_dir"])
                nfwd, nright = _dir_basis(nd)
                ups = sorted(k for k, nx_k in sim_ref.nxt.items() if nx_k in tkeys and k not in tkeys)
                r_lm: list[int] = []
                for rk in sorted(tkeys):
                    l = lanes_by_key[rk]
                    if l["kind"] != K_STRAIGHT:
                        raise ValueError(f"rotate {act['target']!r}: only straight belts turn here")
                    l.setdefault("before", []).append({"until": t, "p0": list(l["p0"]), "pm": list(l["pm"]),
                                                       "p1": list(l["p1"]), "len": l["len"], "fwd": list(l["fwd"])})
                    tx, ty = l["tile"]
                    cx, cy = tx * 256 + 128, ty * 256 + 128
                    off = -60 if l["line"] == 1 else 60
                    l["p0"] = [cx + 128 * nfwd[0] + off * nright[0], cy + 128 * nfwd[1] + off * nright[1]]
                    l["pm"] = [cx + off * nright[0], cy + off * nright[1]]
                    l["p1"] = [cx - 127 * nfwd[0] + off * nright[0], cy - 127 * nfwd[1] + off * nright[1]]
                    l["dir"] = nd
                    l["fwd"] = list(nfwd)
                    l.pop("explicit_next", None)
                    r_lm.extend(_make_lm_record(l))
                    muts.add(rk)
                for uk in ups:
                    lanes_by_key[uk].pop("explicit_next", None)
                sim_ref.relink()
                tick_msgs.append({"lm": r_lm, "sl_truth": sorted(set(tkeys) | set(ups))})

            elif atype == "set_priority":
                sp_keys = _resolve_targets(act["target"], refs)
                units = {k // LANE_KEYS for k in sp_keys}
                lm_u: list[int] = []
                sl_u: list[int] = []
                for k in sorted(lanes_by_key.keys()):
                    l = lanes_by_key[k]
                    if l["unit"] in units and l.get("active", True):
                        cur = int(l["extra"])
                        inp = PRIO_MAP[str(act["in_prio"]).lower()] if "in_prio" in act else (cur % 3)
                        outp = PRIO_MAP[str(act["out_prio"]).lower()] if "out_prio" in act else ((cur // 3) % 3)
                        flt = _item_id(act["filter"], items_map) if "filter" in act else (cur // 9)
                        l["extra"] = inp + 3 * outp + 9 * flt
                        lm_u.extend(_make_lm_record(l))
                        sl_u.append(k)
                        muts.add(k)
                sim_ref.relink()
                tick_msgs.append({"lm": lm_u, "sl_truth": sl_u})

            elif atype == "take":
                tkeys = _resolve_targets(act["target"], refs)
                near_pos = int(act.get("pos", 0))
                silent = bool(act.get("silent", False))
                sl_keys: list[int] = []
                for tk in tkeys:
                    arr = sim_ref.items.get(tk, [])
                    if not arr:
                        continue
                    best_i = min(range(len(arr)), key=lambda i: abs(arr[i][2] - near_pos))
                    arr.pop(best_i)
                    muts.add(tk)
                    if not silent:
                        sl_keys.append(tk)
                if sl_keys:
                    tick_msgs.append({"sl_truth": sl_keys})

            elif atype in ("put", "feed"):
                tkeys = _resolve_targets(act["target"], refs)
                iid = _item_id(act.get("item", "copper"), items_map)
                stk = max(1, int(act.get("stack", 1)))
                silent = bool(act.get("silent", False))
                sl_keys = []
                for tk in tkeys:
                    l = lanes_by_key.get(tk)
                    if not l or not l.get("active", True):
                        continue
                    pos = int(act.get("pos", l["len"] - 1))
                    arr = sim_ref.items.get(tk, [])
                    if all(abs(pos - r[2]) >= GAP for r in arr) and 0 <= pos < l["len"]:
                        uid_gen[0] += 1
                        arr.append([uid_gen[0], iid, pos, stk])
                        arr.sort(key=lambda r: r[2])
                        sim_ref.items[tk] = arr
                        muts.add(tk)
                        if not silent:
                            sl_keys.append(tk)
                if sl_keys:
                    tick_msgs.append({"sl_truth": sl_keys})

            elif atype == "relabel":
                # (v2-rebuild-frame) the game's ids not the engine's: the items of `target` and of `with` swap ids
                # (pairwise in lane and place order) and both are read, so the engine relabels them all on one tick,
                # each id jumping from one place to the other (as a re-read after a belt is built or mined does when
                # the engine held a packed line's ids a few places off)
                ka = _resolve_targets(act["target"], refs)
                kb = _resolve_targets(act["with"], refs)
                ra = [r for k in ka for r in sorted(sim_ref.items.get(k, []), key=lambda r: r[2])]
                rb = [r for k in kb for r in sorted(sim_ref.items.get(k, []), key=lambda r: r[2])]
                for x, y in zip(ra, rb):
                    x[0], y[0] = y[0], x[0]
                for k in ka + kb:
                    muts.add(k)
                tick_msgs.append({"sl_truth": sorted(set(ka) | set(kb))})

            elif atype == "drain":
                tkeys = _resolve_targets(act["target"], refs)
                max_pos = int(act.get("max_pos", 40))
                silent = bool(act.get("silent", False))
                sl_keys = []
                for tk in tkeys:
                    arr = sim_ref.items.get(tk, [])
                    if arr and arr[0][2] <= max_pos:
                        arr.pop(0)
                        muts.add(tk)
                        if not silent:
                            sl_keys.append(tk)
                if sl_keys:
                    tick_msgs.append({"sl_truth": sl_keys})

            elif atype == "off":
                tkeys = _resolve_targets(act["target"], refs)
                is_off = bool(act.get("state", True))
                units = sorted({k // LANE_KEYS for k in tkeys})
                of_arr: list[int] = []
                for u in units:
                    of_arr.extend([u, 1 if is_off else 0])
                for k, l in lanes_by_key.items():
                    if l["unit"] in units:
                        l["off"] = is_off
                        muts.add(k)
                tick_msgs.append({"of": of_arr})

            elif atype == "sh":
                tkeys = _resolve_targets(act["target"], refs)
                sh_arr: list[int] = []
                for k in tkeys:
                    if lanes_by_key.get(k, {}).get("active", True):
                        sh_arr.extend([k, t])
                if sh_arr:
                    tick_msgs.append({"sh": sh_arr})

            elif atype in ("pc", "bridge_pc", "_auto_pc"):
                if act.get("target") is not None:
                    pkeys = _resolve_targets(act["target"], refs)
                else:
                    pkeys = sorted(k for k, l in lanes_by_key.items() if l.get("active", True))
                if pkeys:
                    tick_pcs.append({
                        "keys": pkeys,
                        "mode": str(act.get("mode", "current")),
                        "include_pu": bool(act.get("include_pu", True)),
                    })

        sl_sent_this_tick: set[int] = set()
        dl_sent_this_tick: set[int] = set()
        for tm in tick_msgs:
            for dk in tm.get("dl", []):
                dl_sent_this_tick.add(int(dk))
            for sk in tm.get("sl_truth", []):
                sl_sent_this_tick.add(int(sk))
            sl_arr = tm.get("sl", [])
            sidx = 0
            while sidx + 2 < len(sl_arr):
                sl_sent_this_tick.add(int(sl_arr[sidx]))
                sidx += 3 + int(sl_arr[sidx + 2]) * 4
        for dk in dl_sent_this_tick:
            edge_last.pop(dk, None)
        for sk in sl_sent_this_tick:
            sl_lane = lanes_by_key.get(sk)
            if sl_lane and sl_lane.get("active", True) and sl_lane.get("out_edge", False):
                edge_last[sk] = _edge_sig(sim_ref.items.get(sk, []))

        if t > 0 and t % update_every == 0:
            ew_out: list[int] = []
            sl_edge_keys: list[int] = []
            for key in sorted(lanes_by_key.keys()):
                l = lanes_by_key[key]
                if not l.get("active", True) or not l.get("out_edge", False) or key in sl_sent_this_tick:
                    continue
                cur = _edge_sig(sim_ref.items.get(key, []))
                prev = edge_last.get(key)
                if prev is None:
                    edge_last[key] = cur
                    continue
                n, p1, pn, total, fuid, buid = cur
                n0, p1_0, pn_0, total_0, fuid_0, buid_0 = prev
                same = (n == n0 and p1 == p1_0 and pn == pn_0 and total == total_0)
                shifted = False
                if same and n > 0 and pn - p1 == GAP * (n - 1):
                    shifted = (fuid != fuid_0 or buid != buid_0)
                    if shifted:
                        same = False
                if not same:
                    if ((n == n0 and total == total_0 and p1 - p1_0 == pn - pn_0 and p1 < p1_0 and fuid_0 != 0)
                            or (shifted and fuid != 0)):
                        ew_out.extend([key, t, fuid if shifted else fuid_0, p1])
                    else:
                        sl_edge_keys.append(key)
                    edge_last[key] = cur
            if ew_out or sl_edge_keys:
                ev_e: dict[str, Any] = {}
                if ew_out:
                    ev_e["ew"] = ew_out
                if sl_edge_keys:
                    ev_e["sl_truth"] = sl_edge_keys
                tick_msgs.append(ev_e)

        if tick_msgs:
            events_by_tick.setdefault(str(t), []).extend(tick_msgs)
        if tick_pcs:
            pc_by_tick.setdefault(str(t), []).extend(tick_pcs)

        # Record truth delta for this tick
        td: dict[str, Any] = {}
        snap_t: dict[int, list[list[int]]] = {}
        for key in sorted(lanes_by_key.keys()):
            l = lanes_by_key[key]
            cur_val = [list(r) for r in sim_ref.items.get(key, [])] if l.get("active", True) else None
            if prev_truth.get(key, "UNSET") != cur_val:
                td[str(key)] = cur_val
                prev_truth[key] = copy.deepcopy(cur_val)
            if cur_val is not None:
                snap_t[key] = cur_val
        if td:
            truth_deltas[str(t)] = td
        if t < ticks:
            truth_frames.append(snap_t)
            mutated_lanes_by_tick[t] = muts

    switches = [str(x) for x in s.get("switches", [])]
    if extra_switches:
        switches.extend(extra_switches)

    watch_static: list[dict[str, Any]] = []
    for ws in s.get("watch_static", []):
        watch_static.append({
            "target": ws["target"],
            "keys": _resolve_targets(ws["target"], refs),
            "after_tick": int(ws.get("after_tick", 0)),
        })

    watch_packed: list[int] = []
    if "watch_packed" in s:
        watch_packed = _resolve_targets(s["watch_packed"], refs)

    return {
        "name": str(s.get("name", s.get("id", "scenario"))),
        "description": str(s.get("description", "")),
        "ticks": ticks,
        "draw_lag": draw_lag,
        "engine_ahead": max(0, min(30, int(s.get("engine_ahead", 0)))),
        "update_every": update_every,
        "bre_delay": bre_delay,
        "auto_bre": bool(bridge_cfg.get("auto_bre", True)),
        # (v2-build-flicker) "live": each tick drawn as a frame draws it, after that tick's update was routed and
        # captured (the client's order); "pre" (default, as before): the ticks behind a lane change sampled before it
        "sample": str(s.get("sample", "pre")),
        "change_ticks": sorted({int(ev.get("at", ev.get("tick", 0))) for ev in raw_events
                                if str(ev.get("type", "")).lower() in ("mine", "build", "relabel", "rotate")}),
        "mined_keys_by_tick": {str(k): v for k, v in mined_keys_by_tick.items()},
        "belt_height": belt_height,
        "engine": engine,
        "switches": switches,
        "lanes": lanes_by_key,
        "events_by_tick": events_by_tick,
        "pc_by_tick": pc_by_tick,
        "truth_deltas": truth_deltas,
        "truth_frames": truth_frames,
        "mutated_by_tick": {str(k): sorted(v) for k, v in mutated_lanes_by_tick.items() if v},
        "watch_static": watch_static,
        "watch_packed": watch_packed,
        "expect": s.get("expect", {}),
        "refs": refs,
    }


# --- Inline Scenario Mutation (`--set path=value`) -----------------------------------------------

def _parse_val(raw: str) -> Any:
    low = raw.strip()
    if low.lower() == "true":
        return True
    if low.lower() == "false":
        return False
    if low.lower() == "null":
        return None
    try:
        return int(low)
    except ValueError:
        pass
    try:
        return float(low)
    except ValueError:
        pass
    if (low.startswith("{") and low.endswith("}")) or (low.startswith("[") and low.endswith("]")):
        try:
            return json.loads(low)
        except json.JSONDecodeError:
            pass
    return low


def apply_set_override(spec: dict[str, Any], expr: str) -> None:
    if "=" not in expr:
        raise ValueError(f"--set expression must be key.path=value, got {expr!r}")
    path_str, raw_val = expr.split("=", 1)
    parts = [p.strip() for p in path_str.split(".") if p.strip()]
    if not parts:
        raise ValueError(f"Empty path in --set {expr!r}")
    val = _parse_val(raw_val)
    cur: Any = spec
    for i, part in enumerate(parts[:-1]):
        if isinstance(cur, dict):
            if part not in cur:
                cur[part] = {}
            cur = cur[part]
        elif isinstance(cur, list):
            matched = None
            if part.isdigit() and 0 <= int(part) < len(cur):
                matched = cur[int(part)]
            else:
                for elem in cur:
                    if isinstance(elem, dict) and str(elem.get("id", "")) == part:
                        matched = elem
                        break
            if matched is None:
                raise KeyError(f"List item {part!r} not found while applying --set {expr!r}")
            cur = matched
        else:
            raise TypeError(f"Cannot traverse into {type(cur).__name__} at {part!r}")
    last = parts[-1]
    if isinstance(cur, dict):
        cur[last] = val
    elif isinstance(cur, list) and last.isdigit():
        cur[int(last)] = val
    else:
        raise KeyError(f"Cannot assign {last!r} on {type(cur).__name__}")


# --- Anomaly Detector & Scorer ------------------------------------------------------------------

def _lane_at(lane: dict[str, Any], t: int) -> dict[str, Any]:
    """(v2-underground-relay) The lane's geometry at tick t: a rotated lane's old geometry before its rotate."""
    for b in lane.get("before", []):
        if t < int(b["until"]):
            return b
    return lane


def _lane_world_pt(lane: dict[str, Any], pos: float) -> tuple[float, float]:
    f = max(0.0, min(1.0, pos / max(1.0, float(lane["len"]))))
    p0 = lane["p0"]
    p1 = lane["p1"]
    x = p0[0] + (p1[0] - p0[0]) * f
    y = p0[1] + (p1[1] - p0[1]) * f
    return x / 256.0, y / 256.0


def _dist_to_seg_sq(px: float, pz: float, ax: float, az: float, bx: float, bz: float) -> tuple[float, float]:
    vx, vz = bx - ax, bz - az
    n2 = vx * vx + vz * vz
    if n2 < 1e-9:
        dx, dz = px - ax, pz - az
        return dx * dx + dz * dz, 0.0
    u = max(0.0, min(1.0, ((px - ax) * vx + (pz - az) * vz) / n2))
    qx, qz = ax + vx * u, az + vz * u
    return (px - qx) ** 2 + (pz - qz) ** 2, u


def _is_tightly_packed(pos_list: list[int], cap: int) -> bool:
    if len(pos_list) < cap:
        return False
    s_pos = sorted(pos_list)
    for idx in range(len(s_pos) - 1):
        if s_pos[idx + 1] - s_pos[idx] > 80:
            return False
    return True


def _normalize_argv(argv: list[str]) -> list[str]:
    out: list[str] = []
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok == "--switches" and i + 1 < len(argv) and argv[i + 1].startswith("-"):
            out.append(f"--switches={argv[i + 1]}")
            i += 2
            continue
        out.append(tok)
        i += 1
    return out


def analyze_trace(compiled: dict[str, Any], trace: dict[str, Any]) -> dict[str, Any]:
    """Compute structural, motion, elevation, phantom, hole, and truth-match metrics."""
    frames: list[dict[str, Any]] = trace.get("frames", [])
    lanes: dict[int, dict[str, Any]] = {int(k): v for k, v in compiled["lanes"].items()}
    truth_frames: list[dict[int, list[list[int]]]] = compiled.get("truth_frames", [])
    muts_raw: dict[str, list[int]] = compiled.get("mutated_by_tick", {})
    muts: dict[int, set[int]] = {int(k): set(v) for k, v in muts_raw.items()}

    def _lane_seg(l: dict[str, Any]) -> tuple[float, float, float, float, float, float]:
        x0, z0 = l["p0"][0] / 256.0, l["p0"][1] / 256.0  # exit
        x1, z1 = l["p1"][0] / 256.0, l["p1"][1] / 256.0  # entry
        if "fwd" in l:
            fx, fz = float(l["fwd"][0]), float(l["fwd"][1])
        else:
            dx, dz = x0 - x1, z0 - z1
            dn = math.hypot(dx, dz)
            fx, fz = (dx / dn, dz / dn) if dn > 1e-9 else (0.0, 0.0)
        return (x0, z0, x1, z1, fx, fz)

    def _nearest_lane(px: float, pz: float, cur_segs: dict[int, tuple[float, float, float, float, float, float]]) -> tuple[int, float, float]:
        best_k = 0
        best_d2 = 0.09  # max 0.30 tile away
        best_u = 0.0
        for k, seg in cur_segs.items():
            d2, u = _dist_to_seg_sq(px, pz, seg[0], seg[1], seg[2], seg[3])
            if d2 < best_d2:
                best_d2 = d2
                best_k = k
                best_u = u
        return best_k, best_u, math.sqrt(best_d2)

    static_watches = compiled.get("watch_static", [])
    watch_packed_set = set(compiled.get("watch_packed", []))

    anomalies: list[dict[str, Any]] = []
    per_tick_anomalies: list[list[dict[str, Any]]] = [[] for _ in frames]

    def _add_anom(t: int, kind: str, detail: str, x: float | None = None, z: float | None = None, key: int = 0) -> None:
        item = {"t": t, "kind": kind, "detail": detail, "key": key}
        if x is not None and z is not None:
            item["x"] = round(x, 4)
            item["z"] = round(z, 4)
        anomalies.append(item)
        if 0 <= t < len(per_tick_anomalies):
            per_tick_anomalies[t].append(item)

    prev_sim: dict[int, tuple[int, int]] = {}
    prev_drawn_uid: dict[int, tuple[float, float, float, int]] = {}  # uid -> (x, y, z, key)
    prev_drawn_pts: list[tuple[float, float, float]] = []
    truth_pts_prev: dict[int, tuple[float, float]] = {}
    truth_lane_prev: dict[int, int] = {}

    sim_rewinds = 0
    drawn_rewinds = 0
    drawn_holes = 0
    phantom_moves = 0
    max_y_pop_mm = 0.0
    sim_count_min = 10**9
    sim_count_max = 0
    drawn_count_min = 10**9
    drawn_count_max = 0

    truth_total = 0
    truth_sim_exact = 0
    truth_drawn_near = 0
    truth_drawn_uid_exact = 0
    is_v2_engine = trace.get("engine") == "v2"
    # (v2-build-flicker) per tick: the game's items with nothing drawn within 0.25 tile (missing), drawn items with no
    # game item within 0.25 tile (extra: a packed fill or a removed belt's items), on lanes the game has
    missing_by_tick: list[int] = []
    extra_by_tick: list[int] = []
    missing_keys_by_tick: list[dict[int, int]] = []

    for t, fr in enumerate(frames):
        cur_lanes: dict[int, dict[str, Any]] = {k: _lane_at(l, t) for k, l in lanes.items()}
        lane_segs: dict[int, tuple[float, float, float, float, float, float]] = {k: _lane_seg(lt) for k, lt in cur_lanes.items()}
        sim_rows: list[list[Any]] = fr.get("sim", [])
        drawn_rows: list[list[Any]] = fr.get("drawn", [])
        cur_muts = muts.get(t, set())

        sim_count_min = min(sim_count_min, len(sim_rows))
        sim_count_max = max(sim_count_max, len(sim_rows))
        drawn_count_min = min(drawn_count_min, len(drawn_rows))
        drawn_count_max = max(drawn_count_max, len(drawn_rows))

        cur_sim: dict[int, tuple[int, int]] = {}
        sim_by_lane: dict[int, list[tuple[int, int]]] = {}
        for r in sim_rows:
            uid, key, pos = int(r[0]), int(r[1]), int(r[2])
            cur_sim[uid] = (key, pos)
            sim_by_lane.setdefault(key, []).append((pos, uid))

            if uid in prev_sim and key not in cur_muts:
                pk, ppos = prev_sim[uid]
                if pk == key and pos > ppos:
                    sim_rewinds += 1
                    wx, wz = _lane_world_pt(cur_lanes[key], pos) if key in cur_lanes else (0.0, 0.0)
                    _add_anom(t, "sim_rewind", f"uid {uid} on lane {key} moved back {ppos} -> {pos}", wx, wz, key)

        # Watch static assertions (dead-end / blocked lane checks)
        for sw in static_watches:
            if t > int(sw["after_tick"]):
                sw_keys = set(sw["keys"])
                for key in sw_keys:
                    for pos, uid in sim_by_lane.get(key, []):
                        if uid in prev_sim:
                            pk, ppos = prev_sim[uid]
                            if pk != key or pos != ppos:
                                phantom_moves += 1
                                wx, wz = _lane_world_pt(cur_lanes[key], pos) if key in cur_lanes else (0.0, 0.0)
                                _add_anom(t, "phantom_move", f"static lane {key} uid {uid} moved ({pk}@{ppos} -> {key}@{pos})", wx, wz, key)

        prev_sim = cur_sim

        truth_pts_cur: dict[int, tuple[float, float]] = {}
        truth_lane_cur: dict[int, int] = {}
        if t < len(truth_frames):
            for tk, titems in truth_frames[t].items():
                tlane = cur_lanes.get(tk)
                if not tlane:
                    continue
                for tr in titems:
                    uid_t = int(tr[0])
                    truth_pts_cur[uid_t] = _lane_world_pt(tlane, int(tr[2]))
                    truth_lane_cur[uid_t] = tk

        # Drawn checks: rewinds, Y-pops, static phantom motion, packed holes
        cur_drawn_uid: dict[int, tuple[float, float, float, int]] = {}
        cur_drawn_pts: list[tuple[float, float, float]] = []
        drawn_by_lane: dict[int, list[tuple[float, float, float, float]]] = {}

        for dr in drawn_rows:
            uid = int(dr[0])
            x, y, z = float(dr[3]), float(dr[4]), float(dr[5])
            vis = int(dr[6]) if len(dr) > 6 else 1
            if vis == 0:
                continue
            cur_drawn_pts.append((x, y, z))
            lk, _, dist = _nearest_lane(x, z, lane_segs)
            if lk:
                lseg = lane_segs[lk]
                # Distance along travel direction inside lane from exit (0 at exit, len/256 at entry)
                along = (x - lseg[0]) * (-lseg[4]) + (z - lseg[1]) * (-lseg[5])
                drawn_by_lane.setdefault(lk, []).append((along, x, y, z))

            if uid >= 0:
                cur_drawn_uid[uid] = (x, y, z, lk)
                if uid in prev_drawn_uid:
                    px, py, pz, pk = prev_drawn_uid[uid]
                    y_jump = abs(y - py) * 1000.0
                    if y_jump > max_y_pop_mm:
                        max_y_pop_mm = y_jump
                    if lk and lk not in cur_muts:
                        fx, fz = lane_segs[lk][4], lane_segs[lk][5]
                        dfwd = (x - px) * fx + (z - pz) * fz
                        if dfwd < -0.03:
                            split_buf_ok = False
                            t_pk = truth_lane_prev.get(uid, 0)
                            t_lk = truth_lane_cur.get(uid, 0)
                            if (
                                cur_lanes.get(t_pk, {}).get("kind") == K_SPLIT_IN
                                and cur_lanes.get(t_lk, {}).get("kind") == K_SPLIT_OUT
                                and uid in truth_pts_prev
                                and uid in truth_pts_cur
                            ):
                                tpx, tpz = truth_pts_prev[uid]
                                tcx, tcz = truth_pts_cur[uid]
                                truth_dfwd = (tcx - tpx) * fx + (tcz - tpz) * fz
                                if truth_dfwd < -0.03 and dfwd >= truth_dfwd - 0.03:
                                    split_buf_ok = True
                            if not split_buf_ok:
                                drawn_rewinds += 1
                                _add_anom(t, "drawn_rewind", f"uid {uid} jumped back {-dfwd:.3f} tiles near lane {lk}", x, z, lk)
                    for sw in static_watches:
                        if t > int(sw["after_tick"]) and lk in sw["keys"]:
                            moved_d = math.hypot(x - px, z - pz)
                            if moved_d > 0.025 and lk not in cur_muts:
                                phantom_moves += 1
                                _add_anom(t, "drawn_phantom", f"static lane {lk} drawn uid {uid} moved {moved_d:.3f} tiles", x, z, lk)
            else:
                # Spatial nearest-neighbor match for v1 when uid == -1
                if prev_drawn_pts:
                    best_p = min(prev_drawn_pts, key=lambda pt: (pt[0] - x) ** 2 + (pt[2] - z) ** 2)
                    d2 = (best_p[0] - x) ** 2 + (best_p[2] - z) ** 2
                    if d2 < 0.16 * 0.16:
                        y_jump = abs(y - best_p[1]) * 1000.0
                        if y_jump > max_y_pop_mm:
                            max_y_pop_mm = y_jump
                        if lk and lk not in cur_muts:
                            fx, fz = lane_segs[lk][4], lane_segs[lk][5]
                            dfwd = (x - best_p[0]) * fx + (z - best_p[2]) * fz
                            if dfwd < -0.04:
                                drawn_rewinds += 1
                                _add_anom(t, "drawn_rewind", f"drawn item jumped back {-dfwd:.3f} tiles near lane {lk}", x, z, lk)
                        for sw in static_watches:
                            if t > int(sw["after_tick"]) and lk in sw["keys"]:
                                moved_d = math.sqrt(d2)
                                if moved_d > 0.03 and lk not in cur_muts:
                                    phantom_moves += 1
                                    _add_anom(t, "drawn_phantom", f"static lane {lk} drawn item moved {moved_d:.3f} tiles", x, z, lk)

        prev_drawn_uid = cur_drawn_uid
        prev_drawn_pts = cur_drawn_pts
        truth_pts_prev = truth_pts_cur
        truth_lane_prev = truth_lane_cur

        # Check packed lanes for holes
        tf_t = truth_frames[t] if t < len(truth_frames) else None
        for lk, l in lanes.items():
            if tf_t is not None:
                if lk not in tf_t:
                    continue
            elif not l.get("active", True):
                continue
            lt = cur_lanes[lk]
            cap = max(1, lt["len"] // GAP)
            sim_pos = [p for p, _ in sim_by_lane.get(lk, [])]
            if tf_t is not None:
                tr_pos = [int(r[2]) for r in tf_t.get(lk, [])]
                is_packed = (_is_tightly_packed(tr_pos, cap) and _is_tightly_packed(sim_pos, cap)) or (
                    lk in watch_packed_set and _is_tightly_packed(sim_pos, cap)
                )
            else:
                is_packed = _is_tightly_packed(sim_pos, cap)
            if not is_packed:
                continue
            dpts = sorted(drawn_by_lane.get(lk, []), key=lambda p: p[0])
            if len(dpts) < cap:
                # Check if missing from end or internal gap
                for idx in range(len(dpts) - 1):
                    gap = dpts[idx + 1][0] - dpts[idx][0]
                    if gap > 0.36:
                        drawn_holes += 1
                        _add_anom(t, "drawn_hole", f"hole of {gap:.2f} tiles on packed lane {lk}", dpts[idx][1], dpts[idx][3], lk)
                if len(dpts) <= max(0, cap - 2):
                    wx, wz = _lane_world_pt(lt, lt["len"] * 0.5)
                    drawn_holes += 1
                    _add_anom(t, "drawn_hole", f"packed lane {lk} has only {len(dpts)}/{cap} drawn items", wx, wz, lk)

        # (v2-build-flicker) missing / extra, by position only (an item drawn under another id counts as drawn)
        if t < len(truth_frames):
            tpts = []
            tkeys_pt = []
            for tk, titems in truth_frames[t].items():
                tlane = lanes.get(tk)
                if tlane:
                    tlane = _lane_at(tlane, t)
                    for tr in titems:
                        tpts.append(_lane_world_pt(tlane, int(tr[2])))
                        tkeys_pt.append(tk)
            miss = 0
            miss_keys: dict[int, int] = {}
            for (wx, wz), tk in zip(tpts, tkeys_pt):
                if not any((dx - wx) ** 2 + (dz - wz) ** 2 <= 0.0625 for dx, _, dz in cur_drawn_pts):
                    miss += 1
                    miss_keys[tk] = miss_keys.get(tk, 0) + 1
            missing_keys_by_tick.append(miss_keys)
            extra = 0
            for dx, _, dz in cur_drawn_pts:
                if not any((dx - wx) ** 2 + (dz - wz) ** 2 <= 0.0625 for wx, wz in tpts):
                    extra += 1
            missing_by_tick.append(miss)
            extra_by_tick.append(extra)
            if miss:
                _add_anom(t, "drawn_missing", f"{miss} game item(s) with nothing drawn within 0.25 tile")
            if extra:
                _add_anom(t, "drawn_extra", f"{extra} drawn item(s) with no game item within 0.25 tile")

        # Truth comparison
        if t < len(truth_frames):
            tf = truth_frames[t]
            for tk, titems in tf.items():
                tlane = cur_lanes.get(tk)
                if not tlane:
                    continue
                for tr in titems:
                    truth_total += 1
                    tuid, _, tpos, _ = tr
                    if tuid in cur_sim and cur_sim[tuid][0] == tk and abs(cur_sim[tuid][1] - tpos) <= 2:
                        truth_sim_exact += 1
                    wx, wz = _lane_world_pt(tlane, tpos)
                    # Check drawn match within 0.25 tile; on v2 never fall back to UID-less spatial match when tuid >= 0
                    if tuid in cur_drawn_uid:
                        dx, _, dz, _ = cur_drawn_uid[tuid]
                        if (dx - wx) ** 2 + (dz - wz) ** 2 <= 0.25 * 0.25:
                            truth_drawn_near += 1
                            truth_drawn_uid_exact += 1
                    elif not (is_v2_engine and tuid >= 0):
                        if any((dx - wx) ** 2 + (dz - wz) ** 2 <= 0.25 * 0.25 for dx, _, dz in cur_drawn_pts):
                            truth_drawn_near += 1

    if sim_count_min == 10**9:
        sim_count_min = 0
    if drawn_count_min == 10**9:
        drawn_count_min = 0

    v2_last = frames[-1]["v2_lanes"] if frames else 0
    v1_last = frames[-1]["v1_lanes"] if frames else 0
    asks_list = trace.get("asks", [])
    bre_asks = sum(len(a.get("keys", [])) for a in asks_list)
    ledger_ok = (int(trace.get("ledger_breaks", 0)) == 0) and (int(trace.get("block_errors", 0)) == 0)

    metrics = {
        "engine": trace.get("engine", "?"),
        "ticks": len(frames),
        "v2_lanes": v2_last,
        "v1_lanes": v1_last,
        "ledger_ok": ledger_ok,
        "bre_asks": bre_asks,
        "phantom_moves": phantom_moves,
        "sim_rewinds": sim_rewinds,
        "drawn_rewinds": drawn_rewinds,
        "drawn_holes": drawn_holes,
        "max_y_pop_mm": round(max_y_pop_mm, 3),
        "sim_items_range": [sim_count_min, sim_count_max],
        "drawn_items_range": [drawn_count_min, drawn_count_max],
        "sim_exact_pct": round(100.0 * truth_sim_exact / truth_total, 2) if truth_total > 0 else 100.0,
        "drawn_near_pct": round(100.0 * truth_drawn_near / truth_total, 2) if truth_total > 0 else 100.0,
        "drawn_uid_exact_pct": round(100.0 * truth_drawn_uid_exact / truth_total, 2) if truth_total > 0 else 100.0,
        "missing_item_ticks": sum(missing_by_tick),
        "missing_ticks": sum(1 for m in missing_by_tick if m),
        "extra_item_ticks": sum(extra_by_tick),
        "extra_ticks": sum(1 for e in extra_by_tick if e),
    }
    # (v2-build-flicker) around each belt built or mined: missing / extra in the 60 ticks from draw_lag before it; the
    # mined belt's own items in the ticks before its mine counted apart (`mined_missing`: the drawing has no geometry
    # for a piece the patch removed, so they go when the patch comes, at most the drawn clock's lag early)
    windows = []
    mined_by = {int(k): set(v) for k, v in compiled.get("mined_keys_by_tick", {}).items()}
    for ct in compiled.get("change_ticks", []):
        a0 = max(0, ct - int(compiled.get("draw_lag", 6)))
        a1 = min(len(missing_by_tick), ct + 60)
        gone = mined_by.get(ct, set())
        mw = []
        mined_w = 0
        for u in range(a0, a1):
            mk = missing_keys_by_tick[u]
            own = sum(n for k, n in mk.items() if k in gone) if u == ct - 1 else 0
            mined_w += own
            mw.append(missing_by_tick[u] - own)
        ew = extra_by_tick[a0:a1]
        windows.append({"tick": ct, "missing_item_ticks": sum(mw), "missing_ticks": sum(1 for m in mw if m),
                        "extra_item_ticks": sum(ew), "extra_ticks": sum(1 for e in ew if e), "mined_missing": mined_w,
                        "missing_by_tick": mw, "extra_by_tick": ew})
    metrics["change_windows"] = windows

    expect = dict(compiled.get("expect", {}))
    if is_v2_engine:
        v2_defaults: dict[str, Any] = {
            "ledger_ok": True,
            "max_phantom_moves": 0,
            "max_rewinds": 0,
            "max_holes": 0,
            "max_missing_item_ticks": 0,
            "max_extra_item_ticks": 0,
            "min_sim_exact_pct": 100.0,
            "min_drawn_near_pct": 100.0,
            "min_drawn_uid_exact_pct": 100.0,
        }
        for ek, ev in v2_defaults.items():
            expect.setdefault(ek, ev)
    failures: list[str] = []
    if expect.get("ledger_ok", False) and not ledger_ok:
        failures.append(f"ledger_ok=False (breaks={trace.get('ledger_breaks')}, block_err={trace.get('block_errors')})")
    if metrics["engine"] == "v2" and "min_v2_lanes" in expect and v2_last < int(expect["min_v2_lanes"]):
        failures.append(f"v2_lanes={v2_last} < min_v2_lanes {expect['min_v2_lanes']}")
    if "max_bre_asks" in expect and bre_asks > int(expect["max_bre_asks"]):
        failures.append(f"bre_asks={bre_asks} > {expect['max_bre_asks']}")
    if "max_phantom_moves" in expect and phantom_moves > int(expect["max_phantom_moves"]):
        failures.append(f"phantom_moves={phantom_moves} > {expect['max_phantom_moves']}")
    if "max_rewinds" in expect and (sim_rewinds + drawn_rewinds) > int(expect["max_rewinds"]):
        failures.append(f"rewinds={sim_rewinds}+{drawn_rewinds} > {expect['max_rewinds']}")
    if "max_holes" in expect and drawn_holes > int(expect["max_holes"]):
        failures.append(f"drawn_holes={drawn_holes} > {expect['max_holes']}")
    if "max_y_pop_mm" in expect and max_y_pop_mm > float(expect["max_y_pop_mm"]):
        failures.append(f"max_y_pop_mm={max_y_pop_mm:.3f} > {expect['max_y_pop_mm']}")
    if "min_sim_exact_pct" in expect and metrics["sim_exact_pct"] < float(expect["min_sim_exact_pct"]):
        failures.append(f"sim_exact_pct={metrics['sim_exact_pct']}% < {expect['min_sim_exact_pct']}%")
    if "max_missing_item_ticks" in expect and metrics["missing_item_ticks"] > int(expect["max_missing_item_ticks"]):
        failures.append(f"missing_item_ticks={metrics['missing_item_ticks']} > {expect['max_missing_item_ticks']}")
    for w in windows:
        if "max_change_missing" in expect and w["missing_item_ticks"] > int(expect["max_change_missing"]):
            failures.append(f"change at {w['tick']}: missing_item_ticks={w['missing_item_ticks']} > {expect['max_change_missing']}")
        if "max_change_extra" in expect and w["extra_item_ticks"] > int(expect["max_change_extra"]):
            failures.append(f"change at {w['tick']}: extra_item_ticks={w['extra_item_ticks']} > {expect['max_change_extra']}")
    if "max_extra_item_ticks" in expect and metrics["extra_item_ticks"] > int(expect["max_extra_item_ticks"]):
        failures.append(f"extra_item_ticks={metrics['extra_item_ticks']} > {expect['max_extra_item_ticks']}")
    if "min_drawn_near_pct" in expect and metrics["drawn_near_pct"] < float(expect["min_drawn_near_pct"]):
        failures.append(f"drawn_near_pct={metrics['drawn_near_pct']}% < {expect['min_drawn_near_pct']}%")
    if "min_drawn_uid_exact_pct" in expect and metrics["drawn_uid_exact_pct"] < float(expect["min_drawn_uid_exact_pct"]):
        failures.append(f"drawn_uid_exact_pct={metrics['drawn_uid_exact_pct']}% < {expect['min_drawn_uid_exact_pct']}%")

    return {
        "status": "PASS" if not failures else "FAIL",
        "failures": failures,
        "metrics": metrics,
        "anomalies": anomalies[:200],
        "per_tick_anomalies": per_tick_anomalies,
    }


# --- Headless Godot Runner Invocation -----------------------------------------------------------

def run_godot_lab(compiled: dict[str, Any], engine_override: str | None = None,
                  extra_switches: list[str] | None = None, name_tag: str = "belt_lab") -> dict[str, Any]:
    godot = godot_path()
    if not godot:
        raise RuntimeError("Godot 4.8 not found: set $GODOT, or build ours into art-src/godot-build/out/4.8-clang/")

    payload = {
        "name": compiled["name"],
        "ticks": compiled["ticks"],
        "draw_lag": compiled["draw_lag"],
        "engine_ahead": compiled.get("engine_ahead", 0),
        "update_every": compiled["update_every"],
        "bre_delay": compiled["bre_delay"],
        "auto_bre": compiled["auto_bre"],
        "belt_height": compiled["belt_height"],
        "engine": engine_override or compiled["engine"],
        "switches": compiled["switches"] + (extra_switches or []),
        "events_by_tick": compiled["events_by_tick"],
        "pc_by_tick": compiled["pc_by_tick"],
        "truth_deltas": compiled["truth_deltas"],
        "sample": compiled.get("sample", "pre"),
    }

    with tempfile.TemporaryDirectory(prefix="belt_lab_") as tmp:
        in_path = pathlib.Path(tmp) / "in.json"
        out_path = pathlib.Path(tmp) / "out.json"
        in_path.write_text(json.dumps(payload), encoding="utf-8")

        log_file = godot_log_path(name_tag)
        cmd = [
            godot,
            "--headless",
            "--audio-driver",
            "Dummy",
            "--path",
            str(REPO / "client"),
            "--log-file",
            str(log_file),
            "-s",
            "res://tests/belt_lab_runner.gd",
            "--",
            f"--in={in_path}",
            f"--out={out_path}",
        ]
        if engine_override:
            cmd.append(f"--engine={engine_override}")

        t0 = time.monotonic()
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
        elapsed_ms = int((time.monotonic() - t0) * 1000)
        combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
        if proc.returncode != 0 or "SCRIPT ERROR" in combined or not out_path.exists():
            raise RuntimeError(
                f"Godot runner failed (rc={proc.returncode}, elapsed={elapsed_ms}ms):\n{combined[-2000:]}"
            )
        trace = json.loads(out_path.read_text(encoding="utf-8"))
        trace["wall_ms"] = elapsed_ms
        return trace


# --- Terminal Printers (Summary, Diff, ASCII) ---------------------------------------------------

def print_report(name: str, analysis: dict[str, Any], wall_ms: int = 0) -> None:
    m = analysis["metrics"]
    st = analysis["status"]
    print(f"[{st}] {name} (engine={m['engine']}, {m['ticks']} ticks, {wall_ms} ms)")
    print(
        f"  lanes v2/v1={m['v2_lanes']}/{m['v1_lanes']} | ledger_ok={m['ledger_ok']} | "
        f"bre_asks={m['bre_asks']} | phantoms={m['phantom_moves']} | "
        f"rewinds(sim/drw)={m['sim_rewinds']}/{m['drawn_rewinds']} | holes={m['drawn_holes']} | "
        f"max_y_pop={m['max_y_pop_mm']}mm"
    )
    print(
        f"  truth match: sim_exact={m['sim_exact_pct']}% | drawn_near={m['drawn_near_pct']}% | "
        f"drawn_uid={m['drawn_uid_exact_pct']}% | miss={m['missing_item_ticks']} | extra={m['extra_item_ticks']} | "
        f"items(sim/drw)={m['sim_items_range']}/{m['drawn_items_range']}"
    )
    for f in analysis["failures"]:
        print(f"  FAIL reason: {f}")
    if analysis["anomalies"]:
        print(f"  First anomalies ({len(analysis['anomalies'])} recorded):")
        for a in analysis["anomalies"][:8]:
            print(f"    t={a['t']:3d} {a['kind']}: {a['detail']}")


def print_compare(name: str, label_a: str, res_a: dict[str, Any], label_b: str, res_b: dict[str, Any]) -> None:
    ma = res_a["analysis"]["metrics"]
    mb = res_b["analysis"]["metrics"]
    print(f"=== Compare: {name} ===")
    print(f"  A ({res_a['analysis']['status']}): {label_a}")
    print(f"  B ({res_b['analysis']['status']}): {label_b}")
    rows = [
        ("v2_lanes", ma["v2_lanes"], mb["v2_lanes"]),
        ("v1_lanes", ma["v1_lanes"], mb["v1_lanes"]),
        ("ledger_ok", ma["ledger_ok"], mb["ledger_ok"]),
        ("bre_asks", ma["bre_asks"], mb["bre_asks"]),
        ("phantom_moves", ma["phantom_moves"], mb["phantom_moves"]),
        ("sim_rewinds", ma["sim_rewinds"], mb["sim_rewinds"]),
        ("drawn_rewinds", ma["drawn_rewinds"], mb["drawn_rewinds"]),
        ("drawn_holes", ma["drawn_holes"], mb["drawn_holes"]),
        ("max_y_pop_mm", ma["max_y_pop_mm"], mb["max_y_pop_mm"]),
        ("sim_exact_pct", ma["sim_exact_pct"], mb["sim_exact_pct"]),
        ("drawn_near_pct", ma["drawn_near_pct"], mb["drawn_near_pct"]),
        ("drawn_uid_exact_pct", ma["drawn_uid_exact_pct"], mb["drawn_uid_exact_pct"]),
        ("missing_item_ticks", ma["missing_item_ticks"], mb["missing_item_ticks"]),
        ("extra_item_ticks", ma["extra_item_ticks"], mb["extra_item_ticks"]),
    ]
    print(f"  {'Metric':<18} {'A':>12} {'B':>12} {'Delta (B-A)':>14}")
    print(f"  {'-' * 58}")
    for key, va, vb in rows:
        if isinstance(va, bool) or isinstance(vb, bool):
            delta = "same" if va == vb else "CHANGED"
        elif isinstance(va, float) or isinstance(vb, float):
            delta = f"{vb - va:+.2f}"
        else:
            delta = f"{vb - va:+d}"
        print(f"  {key:<18} {str(va):>12} {str(vb):>12} {delta:>14}")


def print_ascii(compiled: dict[str, Any], trace: dict[str, Any], sample_ticks: list[int] | None = None) -> None:
    frames = trace.get("frames", [])
    if not frames:
        return
    if not sample_ticks:
        n = len(frames)
        sample_ticks = sorted({0, n // 2, n - 1})
    lanes = {int(k): v for k, v in compiled["lanes"].items()}
    print("--- ASCII snapshots ---")
    for t in sample_ticks:
        if t < 0 or t >= len(frames):
            continue
        fr = frames[t]
        by_k: dict[int, list[int]] = {}
        for r in fr["sim"]:
            by_k.setdefault(int(r[1]), []).append(int(r[2]))
        print(f"  t={t:3d} (sim={len(fr['sim'])}, drawn={len(fr['drawn'])})")
        for key in sorted(lanes.keys()):
            l = lanes[key]
            slots = max(1, l["len"] // GAP)
            chars = ["."] * slots
            for p in by_k.get(key, []):
                si = min(slots - 1, max(0, p // GAP))
                chars[si] = "#" if chars[si] == "." else "+"
            print(f"    {l['run_id']}[{l['tile_idx']}].L{l['line']} ({key:5d}): [{''.join(chars)}] {sorted(by_k.get(key, []))}")


# --- Self-Contained Interactive HTML5 Viewer ----------------------------------------------------

HTML_TEMPLATE = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<title>Belt Lab: __TITLE__</title>
<style>
  :root { --bg:#12151c; --panel:#1b202b; --border:#2b3344; --text:#e5ebf5; --muted:#95a2b8; --accent:#4ea1ff; --bad:#ff5c6c; --ok:#38d399; }
  * { box-sizing: border-box; }
  body { margin:0; background:var(--bg); color:var(--text); font:13px/1.45 system-ui,-apple-system,Segoe UI,Roboto,sans-serif; display:flex; flex-direction:column; height:100vh; }
  header { padding:10px 14px; background:var(--panel); border-bottom:1px solid var(--border); display:flex; align-items:center; gap:14px; flex-wrap:wrap; }
  header h1 { margin:0; font-size:15px; font-weight:600; }
  .badge { padding:2px 8px; border-radius:4px; font-weight:700; font-size:12px; }
  .PASS { background:#12382b; color:var(--ok); border:1px solid #1f6b50; }
  .FAIL { background:#3b1820; color:var(--bad); border:1px solid #752735; }
  .controls { padding:8px 14px; background:#161a23; border-bottom:1px solid var(--border); display:flex; align-items:center; gap:10px; flex-wrap:wrap; }
  button { background:#252c3b; color:var(--text); border:1px solid #39445b; border-radius:4px; padding:4px 10px; cursor:pointer; }
  button:hover { background:#313b50; }
  label { display:inline-flex; align-items:center; gap:4px; color:var(--muted); cursor:pointer; }
  input[type="range"] { width:260px; accent-color:var(--accent); }
  main { flex:1; display:flex; min-height:0; }
  .viewports { flex:1; display:flex; gap:4px; padding:6px; min-width:0; }
  .vp-wrap { flex:1; position:relative; background:#0d1016; border:1px solid var(--border); border-radius:4px; overflow:hidden; display:flex; flex-direction:column; }
  .vp-head { padding:4px 8px; font-size:12px; background:#171c26; border-bottom:1px solid var(--border); display:flex; justify-content:space-between; }
  canvas { width:100%; height:100%; display:block; cursor:grab; }
  canvas:active { cursor:grabbing; }
  aside { width:310px; background:var(--panel); border-left:1px solid var(--border); padding:10px; overflow:auto; font-size:12px; }
  h2 { margin:8px 0 4px; font-size:12px; text-transform:uppercase; letter-spacing:0.04em; color:var(--muted); }
  table { width:100%; border-collapse:collapse; margin-bottom:8px; }
  td, th { padding:3px 4px; border-bottom:1px solid #252c3a; text-align:left; }
  .anom-item { padding:4px 6px; margin:3px 0; background:#251820; border-left:3px solid var(--bad); border-radius:2px; cursor:pointer; }
  .anom-item:hover { background:#33202b; }
  .mono { font-family: ui-monospace, SFMono-Regular, Consolas, monospace; }
</style>
</head>
<body>
<header>
  <h1>Belt Lab: __TITLE__</h1>
  <span id="status-badges"></span>
  <span id="header-info" class="mono" style="color:var(--muted)"></span>
</header>
<div class="controls">
  <button id="btn-play">Play</button>
  <button id="btn-prev">-1</button>
  <button id="btn-next">+1</button>
  <button id="btn-anom">Next Anomaly</button>
  <button id="btn-fit">Fit View</button>
  <input id="scrubber" type="range" min="0" max="1" value="0" />
  <span id="tick-label" class="mono">t=0</span>
  <select id="speed">
    <option value="4">0.25x</option>
    <option value="15">0.5x</option>
    <option value="60" selected>1x (60fps)</option>
    <option value="120">2x</option>
  </select>
  <label><input type="checkbox" id="opt-sim" checked />Sim</label>
  <label><input type="checkbox" id="opt-drawn" checked />Drawn</label>
  <label><input type="checkbox" id="opt-truth" />Truth</label>
  <label><input type="checkbox" id="opt-anom" checked />Anomalies</label>
  <label><input type="checkbox" id="opt-labels" checked />Labels</label>
  <label><input type="checkbox" id="opt-elev" />Elevation Y (mm)</label>
</div>
<main>
  <div class="viewports" id="viewports"></div>
  <aside>
    <h2>Inspector</h2>
    <div id="inspector" class="mono">Hover or click an item on the canvas.</div>
    <h2>Metrics</h2>
    <div id="metrics-table"></div>
    <h2>Anomalies (<span id="anom-count">0</span>)</h2>
    <div id="anom-list"></div>
  </aside>
</main>
<script>
const DATA = __PAYLOAD_JSON__;
const VIEW = { cx: 0, cz: 0, scale: 64 };

function initBounds() {
  let x0 = 1e9, x1 = -1e9, z0 = 1e9, z1 = -1e9;
  for (const k in DATA.lanes) {
    const l = DATA.lanes[k];
    x0 = Math.min(x0, l.p0[0]/256, l.p1[0]/256);
    x1 = Math.max(x1, l.p0[0]/256, l.p1[0]/256);
    z0 = Math.min(z0, l.p0[1]/256, l.p1[1]/256);
    z1 = Math.max(z1, l.p0[1]/256, l.p1[1]/256);
  }
  if (x0 > x1) { x0 = -2; x1 = 6; z0 = -2; z1 = 2; }
  VIEW.cx = (x0 + x1) * 0.5;
  VIEW.cz = (z0 + z1) * 0.5;
  VIEW.x0 = x0; VIEW.x1 = x1; VIEW.z0 = z0; VIEW.z1 = z1;
  fitView();
}
function fitView() {
  const wrap = document.querySelector(".vp-wrap canvas");
  if (!wrap) return;
  const w = wrap.clientWidth || 700, h = wrap.clientHeight || 420;
  const spanX = Math.max(2, (VIEW.x1 - VIEW.x0) + 2);
  const spanZ = Math.max(2, (VIEW.z1 - VIEW.z0) + 2);
  VIEW.scale = Math.max(16, Math.min(w / spanX, h / spanZ) * 0.88);
}

const ITEM_COLORS = ["#ffd166", "#f48c6f", "#7ec8e3", "#9b9b9b", "#a78bfa", "#52b788", "#e76f51", "#f4a261"];
function itemColor(id) { return ITEM_COLORS[Math.abs(id) % ITEM_COLORS.length]; }
function elevColor(y) {
  const mm = (y - (DATA.belt_height || 0.16)) * 1000;
  const t = Math.max(0, Math.min(1, mm / 18.0));
  const r = Math.round(50 + 205 * t), g = Math.round(180 - 90 * Math.abs(t - 0.5)), b = Math.round(240 - 200 * t);
  return `rgb(${r},${g},${b})`;
}

let curTick = 0, playing = false, lastTime = 0, accum = 0;
const maxTick = Math.max(0, Math.min(...DATA.runs.map(r => r.frames.length)) - 1);

const viewportsEl = document.getElementById("viewports");
const canvases = [];
DATA.runs.forEach((run, idx) => {
  const wrap = document.createElement("div");
  wrap.className = "vp-wrap";
  const head = document.createElement("div");
  head.className = "vp-head";
  head.innerHTML = `<span><b>${run.label}</b> (${run.analysis.metrics.engine})</span><span class="badge ${run.analysis.status}">${run.analysis.status}</span>`;
  const cvs = document.createElement("canvas");
  wrap.appendChild(head);
  wrap.appendChild(cvs);
  viewportsEl.appendChild(wrap);
  canvases.push({ cvs, run, idx });
});

function setupHeaderAndSidebar() {
  const badges = document.getElementById("status-badges");
  badges.innerHTML = DATA.runs.map(r => `<span class="badge ${r.analysis.status}">${r.label}: ${r.analysis.status}</span>`).join(" ");
  document.getElementById("header-info").textContent = `${maxTick + 1} ticks | ${Object.keys(DATA.lanes).length} lanes`;
  const sc = document.getElementById("scrubber");
  sc.max = String(maxTick);

  const mt = document.getElementById("metrics-table");
  const keys = ["v2_lanes","v1_lanes","ledger_ok","bre_asks","phantom_moves","sim_rewinds","drawn_rewinds","drawn_holes","max_y_pop_mm","sim_exact_pct","drawn_near_pct","drawn_uid_exact_pct","missing_item_ticks","extra_item_ticks"];
  let html = "<table><tr><th>Metric</th>" + DATA.runs.map(r => `<th>${r.label}</th>`).join("") + "</tr>";
  for (const k of keys) {
    html += `<tr><td class="mono">${k}</td>` + DATA.runs.map(r => `<td class="mono">${r.analysis.metrics[k]}</td>`).join("") + "</tr>";
  }
  html += "</table>";
  mt.innerHTML = html;

  const list = document.getElementById("anom-list");
  let allAnoms = [];
  DATA.runs.forEach(r => r.analysis.anomalies.forEach(a => allAnoms.push({ ...a, runLabel: r.label })));
  allAnoms.sort((a, b) => a.t - b.t);
  document.getElementById("anom-count").textContent = String(allAnoms.length);
  list.innerHTML = "";
  allAnoms.slice(0, 120).forEach(a => {
    const div = document.createElement("div");
    div.className = "anom-item";
    div.innerHTML = `<b>[${a.runLabel}] t=${a.t}</b> ${a.kind}<br/><span style="color:var(--muted)">${a.detail}</span>`;
    div.onclick = () => { playing = false; setTick(a.t); };
    list.appendChild(div);
  });
}

function lanePt(l, pos) {
  const f = Math.max(0, Math.min(1, pos / Math.max(1, l.len)));
  return [(l.p0[0] + (l.p1[0] - l.p0[0]) * f) / 256, (l.p0[1] + (l.p1[1] - l.p0[1]) * f) / 256];
}

let hoveredText = "Hover or click an item on the canvas.";

function drawRun(entry) {
  const { cvs, run } = entry;
  const dpr = window.devicePixelRatio || 1;
  const w = cvs.clientWidth, h = cvs.clientHeight;
  if (cvs.width !== Math.round(w * dpr) || cvs.height !== Math.round(h * dpr)) {
    cvs.width = Math.round(w * dpr); cvs.height = Math.round(h * dpr);
  }
  const ctx = cvs.getContext("2d");
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);

  const toX = x => w * 0.5 + (x - VIEW.cx) * VIEW.scale;
  const toY = z => h * 0.5 + (z - VIEW.cz) * VIEW.scale;
  const showSim = document.getElementById("opt-sim").checked;
  const showDrawn = document.getElementById("opt-drawn").checked;
  const showTruth = document.getElementById("opt-truth").checked;
  const showAnom = document.getElementById("opt-anom").checked;
  const showLabels = document.getElementById("opt-labels").checked;
  const showElev = document.getElementById("opt-elev").checked;

  // Draw tiles & lanes
  const drawnTiles = new Set();
  for (const k in DATA.lanes) {
    const l = DATA.lanes[k];
    const tkey = `${l.tile[0]},${l.tile[1]}`;
    if (!drawnTiles.has(tkey)) {
      drawnTiles.add(tkey);
      const tx = toX(l.tile[0]), ty = toY(l.tile[1]);
      ctx.fillStyle = l.kind >= 5 ? "#262c3d" : "#1c212e";
      ctx.strokeStyle = "#2f374a";
      ctx.lineWidth = 1;
      ctx.fillRect(tx, ty, VIEW.scale, VIEW.scale);
      ctx.strokeRect(tx, ty, VIEW.scale, VIEW.scale);
    }
    const x0 = toX(l.p0[0] / 256), y0 = toY(l.p0[1] / 256);
    const x1 = toX(l.p1[0] / 256), y1 = toY(l.p1[1] / 256);
    ctx.strokeStyle = l.kind === 5 ? "#6b7ea8" : (l.kind === 6 ? "#588b8b" : "#3a465e");
    ctx.lineWidth = Math.max(1.5, VIEW.scale * 0.04);
    ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x0, y0); ctx.stroke();
    // Direction arrowhead at exit p0
    const fx = l.fwd[0], fz = l.fwd[1];
    ctx.fillStyle = "#5c6d8e";
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    ctx.lineTo(x0 - fx * 6 - fz * 4, y0 - fz * 6 + fx * 4);
    ctx.lineTo(x0 - fx * 6 + fz * 4, y0 - fz * 6 - fx * 4);
    ctx.closePath(); ctx.fill();
  }

  if (showLabels) {
    ctx.fillStyle = "#7f8da8";
    ctx.font = "11px ui-monospace, monospace";
    const seenRun = new Set();
    for (const k in DATA.lanes) {
      const l = DATA.lanes[k];
      if (!seenRun.has(l.run_id)) {
        seenRun.add(l.run_id);
        ctx.fillText(`${l.run_id}`, toX(l.tile[0]) + 4, toY(l.tile[1]) + 13);
      }
    }
  }

  const fr = run.frames[curTick] || { sim: [], drawn: [] };
  const tf = (DATA.truth_frames && DATA.truth_frames[curTick]) || {};

  if (showTruth) {
    ctx.strokeStyle = "#88e0ff";
    ctx.lineWidth = 1.5;
    for (const tk in tf) {
      const l = DATA.lanes[tk];
      if (!l) continue;
      for (const r of tf[tk]) {
        const [wx, wz] = lanePt(l, r[2]);
        const sz = Math.max(4, VIEW.scale * 0.14);
        ctx.strokeRect(toX(wx) - sz, toY(wz) - sz, sz * 2, sz * 2);
      }
    }
  }

  if (showDrawn) {
    const rad = Math.max(3, VIEW.scale * 0.11);
    for (const d of fr.drawn) {
      if (d[6] === 0) continue;
      const cx = toX(d[3]), cy = toY(d[5]);
      ctx.fillStyle = showElev ? elevColor(d[4]) : itemColor(d[0] >= 0 ? d[0] : 1);
      ctx.beginPath(); ctx.arc(cx, cy, rad, 0, Math.PI * 2); ctx.fill();
      ctx.strokeStyle = "#090b0f"; ctx.lineWidth = 1; ctx.stroke();
    }
  }

  if (showSim) {
    const rad = Math.max(2.5, VIEW.scale * 0.08);
    ctx.strokeStyle = "#ffffff";
    ctx.lineWidth = 1.25;
    for (const s of fr.sim) {
      const l = DATA.lanes[s[1]];
      if (!l) continue;
      const [wx, wz] = lanePt(l, s[2]);
      ctx.strokeRect(toX(wx) - rad, toY(wz) - rad, rad * 2, rad * 2);
    }
  }

  if (showAnom) {
    const tAnoms = (run.analysis.per_tick_anomalies && run.analysis.per_tick_anomalies[curTick]) || [];
    for (const a of tAnoms) {
      if (a.x == null || a.z == null) continue;
      const ax = toX(a.x), ay = toY(a.z);
      ctx.strokeStyle = "#ff4757";
      ctx.lineWidth = 2.5;
      ctx.beginPath(); ctx.arc(ax, ay, Math.max(10, VIEW.scale * 0.22), 0, Math.PI * 2); ctx.stroke();
    }
  }
}

function renderAll() {
  canvases.forEach(drawRun);
  const fr0 = DATA.runs[0].frames[curTick] || {};
  document.getElementById("tick-label").textContent = `t=${curTick} | sim=${(fr0.sim||[]).length} | drawn=${(fr0.drawn||[]).length}`;
  document.getElementById("scrubber").value = String(curTick);
}

function setTick(t) {
  curTick = Math.max(0, Math.min(maxTick, t));
  renderAll();
}

canvases.forEach(entry => {
  const cvs = entry.cvs;
  let dragging = false, sx = 0, sy = 0;
  cvs.addEventListener("mousedown", e => { dragging = true; sx = e.clientX; sy = e.clientY; });
  window.addEventListener("mouseup", () => { dragging = false; });
  window.addEventListener("mousemove", e => {
    if (dragging) {
      VIEW.cx -= (e.clientX - sx) / VIEW.scale;
      VIEW.cz -= (e.clientY - sy) / VIEW.scale;
      sx = e.clientX; sy = e.clientY;
      renderAll();
    }
  });
  cvs.addEventListener("wheel", e => {
    e.preventDefault();
    VIEW.scale = Math.max(12, Math.min(300, VIEW.scale * (e.deltaY < 0 ? 1.15 : 0.87)));
    renderAll();
  }, { passive: false });
  cvs.addEventListener("click", e => {
    const rect = cvs.getBoundingClientRect();
    const wx = VIEW.cx + (e.clientX - rect.left - cvs.clientWidth * 0.5) / VIEW.scale;
    const wz = VIEW.cz + (e.clientY - rect.top - cvs.clientHeight * 0.5) / VIEW.scale;
    const fr = entry.run.frames[curTick] || { sim: [], drawn: [] };
    let lines = [`world=(${wx.toFixed(3)}, ${wz.toFixed(3)}) @ t=${curTick}`];
    for (const d of fr.drawn) {
      if ((d[3] - wx)**2 + (d[5] - wz)**2 < 0.08) {
        const mm = ((d[4] - (DATA.belt_height || 0.16)) * 1000).toFixed(2);
        lines.push(`DRAWN uid=${d[0]} line=${d[1]} place=${Number(d[2]).toFixed(1)} y=${Number(d[4]).toFixed(4)} (${mm}mm)`);
      }
    }
    for (const s of fr.sim) {
      const l = DATA.lanes[s[1]];
      if (!l) continue;
      const [lx, lz] = lanePt(l, s[2]);
      if ((lx - wx)**2 + (lz - wz)**2 < 0.08) {
        lines.push(`SIM uid=${s[0]} lane=${s[1]} (${l.run_id}) pos=${s[2]}/${l.len}`);
      }
    }
    document.getElementById("inspector").innerHTML = lines.join("<br/>");
  });
});

document.getElementById("btn-play").onclick = () => {
  playing = !playing;
  document.getElementById("btn-play").textContent = playing ? "Pause" : "Play";
};
document.getElementById("btn-prev").onclick = () => { playing = false; setTick(curTick - 1); };
document.getElementById("btn-next").onclick = () => { playing = false; setTick(curTick + 1); };
document.getElementById("btn-fit").onclick = () => { fitView(); renderAll(); };
document.getElementById("btn-anom").onclick = () => {
  let ts = [];
  DATA.runs.forEach(r => r.analysis.anomalies.forEach(a => ts.push(a.t)));
  ts = [...new Set(ts)].sort((a, b) => a - b);
  const nxt = ts.find(x => x > curTick);
  setTick(nxt != null ? nxt : (ts[0] != null ? ts[0] : curTick));
};
document.getElementById("scrubber").oninput = e => { playing = false; setTick(parseInt(e.target.value, 10)); };
["opt-sim","opt-drawn","opt-truth","opt-anom","opt-labels","opt-elev"].forEach(id => {
  document.getElementById(id).onchange = renderAll;
});
window.addEventListener("keydown", e => {
  if (e.code === "Space") { e.preventDefault(); document.getElementById("btn-play").click(); }
  if (e.code === "ArrowLeft") setTick(curTick - 1);
  if (e.code === "ArrowRight") setTick(curTick + 1);
});

function loop(ts) {
  if (playing) {
    if (!lastTime) lastTime = ts;
    const dt = (ts - lastTime) / 1000;
    const fps = parseFloat(document.getElementById("speed").value);
    accum += dt * fps;
    if (accum >= 1) {
      const adv = Math.floor(accum);
      accum -= adv;
      curTick = (curTick + adv) % (maxTick + 1);
      renderAll();
    }
  }
  lastTime = ts;
  requestAnimationFrame(loop);
}

setupHeaderAndSidebar();
initBounds();
renderAll();
requestAnimationFrame(loop);
</script>
</body>
</html>
"""


def write_html(out_path: pathlib.Path, title: str, compiled: dict[str, Any], runs: list[dict[str, Any]]) -> pathlib.Path:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    # Compact truth_frames keys as strings for JSON
    tf_out = []
    for tf in compiled.get("truth_frames", []):
        tf_out.append({str(k): v for k, v in tf.items()})
    payload = {
        "title": title,
        "belt_height": compiled["belt_height"],
        "lanes": {str(k): v for k, v in compiled["lanes"].items()},
        "truth_frames": tf_out,
        "runs": [
            {
                "label": r["label"],
                "frames": r["trace"]["frames"],
                "analysis": r["analysis"],
            }
            for r in runs
        ],
    }
    html = HTML_TEMPLATE.replace("__TITLE__", title).replace("__PAYLOAD_JSON__", json.dumps(payload))
    out_path.write_text(html, encoding="utf-8")
    return out_path


# --- Scenario I/O & CLI -------------------------------------------------------------------------

def resolve_scenario_path(name_or_path: str) -> pathlib.Path:
    p = pathlib.Path(name_or_path)
    if p.exists():
        return p
    cand = SCENARIOS_DIR / (name_or_path if name_or_path.endswith(".json") else f"{name_or_path}.json")
    if cand.exists():
        return cand
    raise FileNotFoundError(f"Scenario not found: {name_or_path} (also checked {cand})")


def parse_compare_arg(arg: str) -> tuple[str | None, list[str]]:
    tokens = shlex.split(arg.strip())
    engine: str | None = None
    switches: list[str] = []
    for tok in tokens:
        if tok in ("v1", "v2"):
            engine = tok
        elif tok.startswith("--belt-engine="):
            engine = tok.split("=", 1)[1]
        else:
            switches.append(tok)
    return engine, switches


def run_single_scenario(
    spec_path: pathlib.Path,
    engine_override: str | None = None,
    extra_switches: list[str] | None = None,
    ticks_override: int | None = None,
    set_exprs: list[str] | None = None,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    for expr in set_exprs or []:
        apply_set_override(spec, expr)
    compiled = compile_scenario(spec, engine_override=engine_override,
                                extra_switches=extra_switches, ticks_override=ticks_override)
    trace = run_godot_lab(compiled, engine_override=engine_override, name_tag=compiled["name"])
    analysis = analyze_trace(compiled, trace)
    return compiled, trace, analysis


def scaffold_scenario(name: str) -> pathlib.Path:
    SCENARIOS_DIR.mkdir(parents=True, exist_ok=True)
    out = pathlib.Path(name) if name.endswith(".json") and ("/" in name or "\\" in name) else (SCENARIOS_DIR / f"{name}.json")
    if out.exists():
        raise FileExistsError(f"Scenario already exists: {out}")
    template = {
        "name": out.stem,
        "description": "Custom Belt Lab scenario",
        "engine": "v2",
        "ticks": 180,
        "draw_lag": 6,
        "update_every": 6,
        "bridge": {"pc_every": 24, "auto_bre": True},
        "belts": [
            {"id": "main", "from": [0, 0], "to": [5, 0], "dir": "E", "tier": "yellow", "fill": ["copper", "empty"]}
        ],
        "splitters": [],
        "events": [],
        "expect": {"ledger_ok": True, "max_rewinds": 0, "max_holes": 0, "max_phantom_moves": 0},
    }
    out.write_text(json.dumps(template, indent=2) + "\n", encoding="utf-8")
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Lightweight offline Belt v2/v1 simulation & draw verification tool")
    ap.add_argument("scenario", nargs="?", help="Scenario name in tools/belt_lab_scenarios/ or JSON file path")
    ap.add_argument("--all", action="store_true", help="Run all scenarios in tools/belt_lab_scenarios/")
    ap.add_argument("--engine", choices=["v2", "v1"], help="Override engine (default: scenario's 'engine' or v2)")
    ap.add_argument("--switches", default="", help="Space-separated extra --belt-* switches")
    ap.add_argument("--ticks", type=int, help="Override simulation tick count")
    ap.add_argument("--set", action="append", default=[], help="Inline JSON field override (e.g. splitters.sp1.in_prio=none)")
    ap.add_argument("--compare", nargs=2, metavar=("SPEC_A", "SPEC_B"), help="Compare two engine/switch configs side-by-side")
    ap.add_argument("--html", nargs="?", const="__AUTO__", help="Write interactive HTML5 viewer (default art-src/belt-lab/<name>.html)")
    ap.add_argument("--ascii", action="store_true", help="Print ASCII belt occupancy snapshots")
    ap.add_argument("--json", help="Save full trace + metrics JSON to path")
    ap.add_argument("--watch", action="store_true", help="Re-run automatically when the scenario JSON changes")
    ap.add_argument("--new", metavar="NAME", help="Create a starter scenario JSON in tools/belt_lab_scenarios/")
    norm_argv = _normalize_argv(sys.argv[1:] if argv is None else argv)
    args = ap.parse_args(norm_argv)

    if args.new:
        created = scaffold_scenario(args.new)
        print(f"Created starter scenario: {created}")
        return 0

    extra_sw = shlex.split(args.switches) if args.switches else []

    if args.all:
        paths = sorted(SCENARIOS_DIR.glob("*.json"))
        if not paths:
            print("No scenarios found in", SCENARIOS_DIR)
            return 1
        any_fail = False
        for p in paths:
            compiled, trace, analysis = run_single_scenario(
                p, engine_override=args.engine, extra_switches=extra_sw,
                ticks_override=args.ticks, set_exprs=args.set
            )
            print_report(p.stem, analysis, trace.get("wall_ms", 0))
            if analysis["status"] != "PASS":
                any_fail = True
        return 1 if any_fail else 0

    if not args.scenario:
        ap.print_help()
        return 2

    spec_path = resolve_scenario_path(args.scenario)

    def _run_once() -> int:
        if args.compare:
            eng_a, sw_a = parse_compare_arg(args.compare[0])
            eng_b, sw_b = parse_compare_arg(args.compare[1])
            compiled_a, trace_a, anal_a = run_single_scenario(
                spec_path, engine_override=eng_a or args.engine,
                extra_switches=extra_sw + sw_a, ticks_override=args.ticks, set_exprs=args.set
            )
            _, trace_b, anal_b = run_single_scenario(
                spec_path, engine_override=eng_b or args.engine,
                extra_switches=extra_sw + sw_b, ticks_override=args.ticks, set_exprs=args.set
            )
            run_a = {"label": args.compare[0], "trace": trace_a, "analysis": anal_a}
            run_b = {"label": args.compare[1], "trace": trace_b, "analysis": anal_b}
            print_compare(spec_path.stem, args.compare[0], run_a, args.compare[1], run_b)
            if args.html:
                out_h = pathlib.Path(args.html) if args.html != "__AUTO__" else (main_checkout() / "art-src" / "belt-lab" / f"{spec_path.stem}_compare.html")
                written = write_html(out_h, f"{spec_path.stem} (A vs B)", compiled_a, [run_a, run_b])
                print(f"HTML viewer: {written}")
            return 0 if (anal_a["status"] == "PASS" and anal_b["status"] == "PASS") else 1

        compiled, trace, analysis = run_single_scenario(
            spec_path, engine_override=args.engine, extra_switches=extra_sw,
            ticks_override=args.ticks, set_exprs=args.set
        )
        print_report(spec_path.stem, analysis, trace.get("wall_ms", 0))
        if args.ascii:
            print_ascii(compiled, trace)
        if args.json:
            jp = pathlib.Path(args.json)
            jp.parent.mkdir(parents=True, exist_ok=True)
            jp.write_text(json.dumps({"compiled": compiled, "trace": trace, "analysis": analysis}, indent=2), encoding="utf-8")
            print(f"Saved JSON: {jp}")
        if args.html:
            out_h = pathlib.Path(args.html) if args.html != "__AUTO__" else (main_checkout() / "art-src" / "belt-lab" / f"{spec_path.stem}.html")
            written = write_html(out_h, spec_path.stem, compiled, [{"label": compiled["engine"], "trace": trace, "analysis": analysis}])
            print(f"HTML viewer: {written}")
        return 0 if analysis["status"] == "PASS" else 1

    if args.watch:
        last_mtime = -1.0
        print(f"Watching {spec_path} (Ctrl+C to stop)...")
        try:
            while True:
                mt = spec_path.stat().st_mtime
                if mt != last_mtime:
                    last_mtime = mt
                    print("\n--- Re-running ---")
                    try:
                        _run_once()
                    except Exception as exc:
                        print(f"ERROR: {exc}")
                time.sleep(0.5)
        except KeyboardInterrupt:
            return 0

    return _run_once()


if __name__ == "__main__":
    raise SystemExit(main())
