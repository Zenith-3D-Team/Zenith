#!/usr/bin/env python3
"""Record all canonical Task G2 belt scenes on an isolated scratch Factorio 2.1 server.

Usage:
    python tools/belt_live/v2/record_corpus.py [--only name1,name2] [--speed 40]
"""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import time
from typing import Any

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "tools" / "belt_live"))
sys.path.insert(0, str(REPO / "tools"))

import corpus  # noqa: E402
import det  # noqa: E402
import scenes  # noqa: E402

GAME_PORT = 38110
RCON_PORT = 38111

ENTITY_SNAPSHOT_LUA = r"""
local out = {}
local ents = S.find_entities()
table.sort(ents, function(a, b) return (a.unit_number or 0) < (b.unit_number or 0) end)
local tier_map = {
  ["transport-belt"] = "yellow", ["underground-belt"] = "yellow", ["splitter"] = "yellow", ["loader"] = "yellow", ["loader-1x1"] = "yellow",
  ["fast-transport-belt"] = "fast", ["fast-underground-belt"] = "fast", ["fast-splitter"] = "fast", ["fast-loader"] = "fast",
  ["express-transport-belt"] = "express", ["express-underground-belt"] = "express", ["express-splitter"] = "express", ["express-loader"] = "express",
  ["turbo-transport-belt"] = "turbo", ["turbo-underground-belt"] = "turbo", ["turbo-splitter"] = "turbo", ["turbo-loader"] = "turbo",
}
for _, e in ipairs(ents) do
  if e.valid and e.unit_number then
    local d = {
      unit_number = e.unit_number,
      name = e.name,
      type = e.type,
      position = {e.position.x, e.position.y},
      direction = e.direction,
    }
    if tier_map[e.name] then d.tier = tier_map[e.name] end
    local ok_spd, spd = pcall(function() return e.prototype.belt_speed end)
    if ok_spd and spd and spd > 0 then d.belt_speed_256 = math.floor(spd * 256 + 0.5) end
    if e.type == "transport-belt" then
      d.shape = e.belt_shape
    elseif e.type == "underground-belt" then
      d.belt_to_ground_type = e.belt_to_ground_type
      local ok_nb, nb = pcall(function() return e.neighbours end)
      if ok_nb and nb and nb.valid and nb.unit_number then d.underground_neighbour = nb.unit_number end
    elseif e.type == "loader" or e.type == "loader-1x1" then
      d.loader_type = e.loader_type
    elseif e.type == "linked-belt" then
      d.linked_belt_type = e.linked_belt_type
      local ok_nb, nb = pcall(function() return e.linked_belt_neighbour end)
      if ok_nb and nb and nb.valid and nb.unit_number then d.linked_belt_neighbour = nb.unit_number end
    elseif e.type == "splitter" or e.type == "lane-splitter" then
      d.splitter_input_priority = e.splitter_input_priority
      d.splitter_output_priority = e.splitter_output_priority
      local flt = e.splitter_filter
      if flt and flt.name then
        d.splitter_filter = type(flt.name) == "string" and flt.name or flt.name.name
      else
        d.splitter_filter = ""
      end
    elseif e.type == "inserter" then
      d.inserter_pickup_position = {e.pickup_position.x, e.pickup_position.y}
      d.inserter_drop_position = {e.drop_position.x, e.drop_position.y}
      local ok_ss, ss = pcall(function() return e.inserter_stack_size_override end)
      d.inserter_stack_size = (ok_ss and ss and ss > 0) and ss or 1
    end
    out[#out + 1] = d
  end
end
return helpers.table_to_json({
  mods = script.active_mods,
  entities = out,
})
"""


def _configure_det(scratch_base: pathlib.Path) -> None:
    det.BASE = scratch_base
    det.DATA = scratch_base / "data"
    det.STATE = scratch_base / "server.json"
    det.GAME_PORT = GAME_PORT
    det.RCON_PORT = RCON_PORT


def _record_one(s: det.Server, spec: scenes.SceneSpec, out_path: pathlib.Path, speed: float) -> dict[str, Any]:
    s.lua("game.tick_paused = false")
    s.lua("game.speed = 1")
    s.lua("surface(true)")
    s.lua(det.HELPERS)
    s.lua(spec.lua)

    if spec.warm > 0:
        s.lua("game.speed = %g" % speed)
        s.wait_tick(s.tick() + spec.warm)
        s.lua("game.speed = 1")

    s.lua("game.tick_paused = true")
    snap = json.loads(s.lua(ENTITY_SNAPSHOT_LUA))

    tmp_name = f"v2_{spec.name}_{int(time.time() * 1000)}.jsonl"
    so = det.DATA / "script-output"
    done = so / (tmp_name + ".done")
    raw_file = so / tmp_name

    # belt-det records [t0 .. t0 + n], i.e. n + 1 ticks
    s.lua('return record("%s", %d, nil)' % (tmp_name, spec.ticks - 1))
    s.lua("game.speed = %g" % speed)
    s.lua("game.tick_paused = false")

    deadline = time.time() + spec.ticks / 60.0 * 3 + 120
    while not done.exists():
        if time.time() > deadline:
            raise TimeoutError(f"recording timed out for {spec.name}")
        if not s.alive():
            raise RuntimeError(f"Factorio server exited while recording {spec.name}; see {det.DATA / 'stdout.log'}")
        time.sleep(0.1)

    s.lua("game.speed = 1")
    time.sleep(0.1)
    events_raw = json.loads(s.lua("return helpers.table_to_json(V.events or {})"))
    events = events_raw if isinstance(events_raw, list) else []

    raw_lines = [ln.strip() for ln in raw_file.read_text(encoding="utf-8").splitlines() if ln.strip()]
    raw_file.unlink(missing_ok=True)
    done.unlink(missing_ok=True)

    meta = json.loads(raw_lines[0])
    end = json.loads(raw_lines[-1])
    tick_lines = raw_lines[1:-1]
    names = list(end.get("names") or [])

    row0 = json.loads(tick_lines[0]) if tick_lines else []
    starting_items: list[list[Any]] = []
    for i in range(1, len(row0), 5):
        nid = int(row0[i + 4])
        item_name = names[nid - 1] if 1 <= nid <= len(names) else ""
        starting_items.append([int(row0[i]), int(row0[i + 1]), int(row0[i + 2]), int(row0[i + 3]), item_name])

    mods = dict(snap.get("mods") or {})
    meta_out = {
        "kind": "meta",
        "format": corpus.FORMAT,
        "scene": spec.name,
        "category": spec.category,
        "tier": spec.tier,
        "description": spec.description,
        "tick": int(meta["tick"]),
        "factorio_version": str(mods.get("base", "")),
        "mods": mods,
        "entities": snap.get("entities") or [],
        "lanes": meta["lanes"],
        "starting_items": starting_items,
    }
    marks = end.get("marks") or []
    if isinstance(marks, dict):
        marks = []
    end_out = {
        "kind": "end",
        "names": names,
        "rows": len(tick_lines),
        "marks": marks,
        "events": events,
        "tick": int(end["tick"]),
    }

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(meta_out, separators=(",", ":")) + "\n")
        for ln in tick_lines:
            f.write(ln + "\n")
        f.write(json.dumps(end_out, separators=(",", ":")) + "\n")

    sc = corpus.load(out_path)
    errs = corpus.validate_scene(sc)
    if errs:
        raise RuntimeError(f"validation failed for {spec.name}: {errs[:5]}")

    return {
        "scene": spec.name,
        "file": f"art-src/belt-v2/G2/corpus/{out_path.name}",
        "category": spec.category,
        "tier": spec.tier,
        "ticks": len(sc.ticks),
        "tick_start": sc.t0,
        "tick_end": sc.ticks[-1],
        "bytes": out_path.stat().st_size,
        "sha256": corpus.sha256_file(out_path),
        "lanes": len(sc.lanes),
        "entities": len(sc.entities),
        "item_ticks": sc.item_ticks(),
        "unique_items": len(sc.unique_item_ids()),
        "description": spec.description,
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--only", default="", help="comma-separated scene names to record")
    ap.add_argument("--speed", type=float, default=60.0, help="Factorio game.speed multiplier during recording")
    ap.add_argument("--fresh", action="store_true", help="recreate scratch map before recording")
    a = ap.parse_args()

    only = {x.strip() for x in a.only.split(",") if x.strip()}
    unknown = only - set(scenes.SCENES)
    if unknown:
        raise SystemExit(f"unknown scenes: {sorted(unknown)}")

    root_art = corpus.main_checkout() / "art-src" / "belt-v2" / "G2"
    scratch_base = root_art / "scratch-data"
    corpus_dir = root_art / "corpus"
    corpus_dir.mkdir(parents=True, exist_ok=True)
    _configure_det(scratch_base)

    existing_idx = corpus.load_index() if corpus.INDEX_PATH.is_file() else {"scenes": []}
    by_name = {e["scene"]: e for e in existing_idx.get("scenes", [])}

    s = det.Server()
    s.start(fresh=a.fresh)
    try:
        for name, spec in scenes.SCENES.items():
            if only and name not in only:
                continue
            t_start = time.monotonic()
            out_path = corpus_dir / f"{name}.jsonl"
            entry = _record_one(s, spec, out_path, speed=a.speed)
            by_name[name] = entry
            elapsed = time.monotonic() - t_start
            print(
                f"{name:34s} ticks={entry['ticks']:4d} items={entry['unique_items']:4d} "
                f"it_ticks={entry['item_ticks']:6d} size={entry['bytes']/1024:7.1f} KB ({elapsed:.1f}s)",
                flush=True,
            )
    finally:
        s.stop()

    ordered = [by_name[name] for name in scenes.SCENES if name in by_name]
    index_obj = {
        "format": corpus.FORMAT,
        "corpus_dir": "art-src/belt-v2/G2/corpus",
        "count": len(ordered),
        "total_bytes": sum(e["bytes"] for e in ordered),
        "scenes": ordered,
    }
    corpus.INDEX_PATH.write_text(json.dumps(index_obj, indent=2) + "\n", encoding="utf-8")
    print(f"wrote index {corpus.INDEX_PATH} ({len(ordered)} scenes, {index_obj['total_bytes'] / (1024*1024):.2f} MB)")


if __name__ == "__main__":
    main()
