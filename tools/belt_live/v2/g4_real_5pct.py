#!/usr/bin/env python3
"""Diagnostic probe on a copy of a real save (e.g. Ep16) to explain hand_rec's
'hand emptied, nothing new on the belt' (the 5.1% in BELT-DETERMINISM.md s12).

Tracks only inserters whose drop_target is a belt/underground/splitter, using a
shared per-tick belt snapshot cache so full-base 36,000-tick runs stay fast.
On any put transition where no new/changed item is seen on drop_target itself,
checks upstream inputs (1-2 hops), downstream outputs (1-2 hops + underground
pair), and drop_target status/changes.

Usage:
    python tools/belt_live/v2/g4_real_5pct.py [--save <path>] [--ticks 36000] [--area x0,y0,x1,y1]
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import shutil
import sys
import time

V2_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(V2_DIR))
import g4_common  # noqa: E402
import det  # noqa: E402

LUA_REC = r"""
local BELT = {["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true}
local ALL_BELT = {
  ["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true,
  ["loader"] = true, ["loader-1x1"] = true, ["linked-belt"] = true, ["lane-splitter"] = true,
}

local function snap_belt(e)
  if not (e and e.valid and ALL_BELT[e.type]) then return nil end
  local out = {}
  local ok_m, ml = pcall(function() return e.get_max_transport_line_index() end)
  if not ok_m then return nil end
  for i = 1, ml do
    local t = {}
    for _, it in ipairs(e.get_transport_line(i).get_detailed_contents()) do
      t[it.unique_id] = {math.floor(it.position * 256 + 0.5), it.stack.count, it.stack.name}
    end
    out[i] = t
  end
  return out
end

local function collect_nb(dt)
  local list, seen = {}, {}
  local function add(e, tag)
    if e and e.valid and e.unit_number and not seen[e.unit_number] then
      seen[e.unit_number] = true
      list[#list + 1] = {e = e, u = e.unit_number, tag = tag}
    end
  end
  local function walk(cur, dir_key, tag, depth)
    if depth > 2 or not (cur and cur.valid) then return end
    local ok_b, bns = pcall(function() return cur.belt_neighbours end)
    if ok_b and bns and bns[dir_key] then
      for _, x in ipairs(bns[dir_key]) do
        add(x, tag .. depth)
        walk(x, dir_key, tag, depth + 1)
      end
    end
    local ok_m, ml = pcall(function() return cur.get_max_transport_line_index() end)
    if ok_m and ml then
      for li = 1, ml do
        local line = cur.get_transport_line(li)
        local key = (dir_key == "inputs") and "input_lines" or "output_lines"
        local ok_l, ls = pcall(function() return line[key] end)
        if ok_l and ls then
          for _, xl in ipairs(ls) do
            local xo = xl.owner
            if xo and xo.valid and xo.unit_number ~= cur.unit_number then
              add(xo, (dir_key == "inputs" and "line_in" or "line_out") .. depth)
              walk(xo, dir_key, tag, depth + 1)
            end
          end
        end
      end
    end
  end
  if dt and dt.valid then
    walk(dt, "inputs", "in", 1)
    walk(dt, "outputs", "out", 1)
  end
  return list
end

if not V.g4_init then
  local s = game.get_surface(V.g4_surface or "nauvis")
  local find_opts = {type = "inserter"}
  if V.g4_area then find_opts.area = V.g4_area end
  local list, hdr, belts = {}, {}, {}
  local function reg_belt(e)
    if e and e.valid and e.unit_number and ALL_BELT[e.type] then
      belts[e.unit_number] = e
    end
  end
  for _, e in ipairs(s.find_entities_filtered(find_opts)) do
    local dt = e.drop_target
    if dt and BELT[dt.type] then
      local p, pp, dp = e.position, e.pickup_position, e.drop_position
      local pt = e.pickup_target
      local nbs = collect_nb(dt)
      reg_belt(dt)
      for _, nb in ipairs(nbs) do reg_belt(nb.e) end
      local h = {
        e = e, u = e.unit_number, name = e.name,
        dpx = dp.x, dpy = dp.y,
        dt = dt, dt_u = dt.unit_number, nbs = nbs,
        c = 0, item = nil,
      }
      list[#list + 1] = h
      hdr[#hdr + 1] = string.format("I %d %s %.3f %.3f %.3f %.3f %.3f %.3f %d %d %s %s",
        h.u, e.name, p.x, p.y, pp.x, pp.y, dp.x, dp.y,
        pt and pt.unit_number or 0, dt.unit_number,
        pt and pt.type or "-", dt.type)
    end
  end
  V.g4_list = list
  V.g4_belts = belts
  V.g4_prev = {}
  V.g4_init = true
  helpers.write_file(V.g4_file, table.concat(hdr, "\n") .. "\n", false)
  return #list
end

local now = game.tick
local out = {}
local prev = V.g4_prev
local cur_cache = {}
local function get_cur(e, u)
  local s = cur_cache[u]
  if s == nil then
    s = snap_belt(e) or false
    cur_cache[u] = s
  end
  return s or nil
end

for _, h in ipairs(V.g4_list) do
  local e = h.e
  if not e.valid then
    if not h.gone then
      h.gone = true
      out[#out + 1] = string.format("G %d %d", now, h.u)
    end
  else
    local hs = e.held_stack
    local c = hs.valid_for_read and hs.count or 0
    local iname = hs.valid_for_read and hs.name or ""
    if c < h.c and h.had_snap then
      local dt = e.drop_target
      local dt_u = dt and dt.valid and dt.unit_number or 0
      local cur = dt_u > 0 and get_cur(dt, dt_u) or nil
      local old_dt = prev[h.snap_u]
      local new_dt = {}
      if cur and old_dt and h.snap_u == dt_u then
        for i, t in pairs(cur) do
          local old = old_dt[i] or {}
          for uid, v in pairs(t) do
            if not old[uid] or old[uid][2] ~= v[2] then
              new_dt[#new_dt + 1] = string.format("%d:%d:%d:%d:%s", i, uid, v[1], v[2], v[3])
            end
          end
        end
      end
      if #new_dt > 0 then
        out[#out + 1] = string.format("D %d %d %d %d %d %s", now, h.u, h.c, c, #new_dt, table.concat(new_dt, " "))
      else
        if dt_u ~= h.dt_u then
          h.dt = dt
          h.dt_u = dt_u
          h.nbs = collect_nb(dt)
          for _, nb in ipairs(h.nbs) do V.g4_belts[nb.u] = nb.e end
        end
        local known_uids = {}
        if old_dt then
          for _, t in pairs(old_dt) do for uid, _ in pairs(t) do known_uids[uid] = true end end
        end
        for _, nb in ipairs(h.nbs) do
          local nold = prev[nb.u]
          if nold then
            for _, t in pairs(nold) do for uid, _ in pairs(t) do known_uids[uid] = true end end
          end
        end
        local found_nb = {}
        for _, nb in ipairs(h.nbs) do
          local nold = prev[nb.u]
          local ncur = get_cur(nb.e, nb.u)
          if ncur and nold then
            for i, t in pairs(ncur) do
              local old = nold[i] or {}
              for uid, v in pairs(t) do
                if (not old[uid] and not known_uids[uid]) or (old[uid] and old[uid][2] ~= v[2]) then
                  found_nb[#found_nb + 1] = {
                    tag = nb.tag, unit = nb.u, type = nb.e.type, name = nb.e.name,
                    line = i, uid = uid, pos = v[1], cnt = v[2], item = v[3],
                  }
                end
              end
            end
          end
        end
        -- Check other inserters/entities at drop_position if still empty
        local near_ins = {}
        if #found_nb == 0 and e.valid then
          for _, ne in ipairs(e.surface.find_entities_filtered({position = e.drop_position, radius = 2.5, type = "inserter"})) do
            if ne.unit_number ~= h.u then
              local nhs = ne.held_stack
              near_ins[#near_ins + 1] = {u = ne.unit_number, name = ne.name,
                pt = ne.pickup_target and ne.pickup_target.unit_number or 0,
                held = nhs.valid_for_read and (nhs.name .. ":" .. nhs.count) or ""}
            end
          end
        end
        local diag = {
          t = now, u = h.u, ins = h.name, old_c = h.c, new_c = c, item = h.item,
          status = e.status, dpx = h.dpx, dpy = h.dpy,
          snap_unit = h.snap_u or 0, dt_unit = dt_u,
          dt_type = dt and dt.valid and dt.type or "-",
          dt_shape = dt and dt.valid and dt.type == "transport-belt" and dt.belt_shape or "",
          found_nb = found_nb, near_ins = near_ins,
        }
        out[#out + 1] = "Z " .. helpers.table_to_json(diag)
      end
    end

    if c > 0 then
      local dt = e.drop_target
      local dt_u = dt and dt.valid and dt.unit_number or 0
      if dt_u > 0 and BELT[dt.type] then
        if dt_u ~= h.dt_u then
          h.dt = dt
          h.dt_u = dt_u
          h.nbs = collect_nb(dt)
          V.g4_belts[dt_u] = dt
          for _, nb in ipairs(h.nbs) do V.g4_belts[nb.u] = nb.e end
        end
        h.had_snap = true
        h.snap_u = dt_u
        get_cur(dt, dt_u)
        for _, nb in ipairs(h.nbs) do get_cur(nb.e, nb.u) end
      else
        h.had_snap = false
        h.snap_u = nil
      end
    else
      h.had_snap = false
      h.snap_u = nil
    end
    h.c = c
    h.item = iname
  end
end

for u, s in pairs(cur_cache) do
  prev[u] = s or nil
end

if #out > 0 then
  helpers.write_file(V.g4_file, table.concat(out, "\n") .. "\n", true)
end
"""


def run(args):
    g4_common.configure_det(game_port=args.game_port, rcon_port=args.rcon_port, slot_name="scratch-real")
    out = g4_common.G4_ART / args.out_name
    out.mkdir(parents=True, exist_ok=True)
    src_save = pathlib.Path(args.save)
    if not src_save.is_absolute():
        src_save = g4_common.MAIN_ROOT / src_save
    copy_save = g4_common.G4_ART / "scratch-real" / "save-copy.zip"
    copy_save.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src_save, copy_save)

    s = det.Server()
    try:
        s.start(save=str(copy_save))
        s.lua("game.speed = 1")
        s.lua(det.HELPERS)
        if args.area:
            x0, y0, x1, y1 = [float(v) for v in args.area.split(",")]
            area_lua = "{{%g, %g}, {%g, %g}}" % (x0, y0, x1, y1)
        else:
            area_lua = "nil"
        s.lua(
            "V.g4_surface = '%s' V.g4_area = %s V.g4_file = 'g4_ep16.txt' V.g4_init = nil"
            % (args.surface, area_lua)
        )
        s.lua("every(1, [=[" + det.one_line(LUA_REC) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = %g" % args.speed)
        deadline = time.time() + args.ticks / 60.0 * 6 + 300
        while s.tick() < t0 + args.ticks:
            if time.time() > deadline:
                raise SystemExit("Timed out waiting for ticks")
            time.sleep(0.5)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "g4_ep16.txt", out / "g4_ep16.txt")
    finally:
        s.stop()
        copy_save.unlink(missing_ok=True)

    analyse(out / "g4_ep16.txt", out / "summary.txt")


def analyse(log_path: pathlib.Path, out_summary: pathlib.Path):
    ins_count = 0
    drops_seen = 0
    zero_drops = []
    causes = collections.Counter()
    by_tag = collections.Counter()
    by_ins = collections.Counter()
    for line in log_path.read_text(encoding="utf-8").splitlines():
        if line.startswith("I "):
            ins_count += 1
        elif line.startswith("D "):
            drops_seen += 1
        elif line.startswith("Z "):
            d = json.loads(line[2:])
            zero_drops.append(d)
            by_ins[(d["u"], d["ins"], d["dt_type"], d.get("dt_shape", ""))] += 1
            if d["dt_unit"] == 0:
                causes["drop_target_nil"] += 1
            elif d["dt_unit"] != d["snap_unit"]:
                causes["drop_target_changed"] += 1
            else:
                nb = d.get("found_nb", [])
                same_item = [x for x in nb if x["item"] == d["item"]]
                if same_item:
                    tags = tuple(sorted({x["tag"] for x in same_item}))
                    causes["found_on_neighbour_" + "+".join(tags)] += 1
                    for x in same_item:
                        by_tag[(x["tag"], x["type"], x["line"], x["pos"])] += 1
                else:
                    causes["unexplained"] += 1

    total_puts = drops_seen + len(zero_drops)
    lines = [
        f"Belt-drop inserters tracked: {ins_count}",
        f"Put transitions (c < old_c): {total_puts} (new on dt: {drops_seen}, 0 new on dt: {len(zero_drops)} = {100.0*len(zero_drops)/max(1,total_puts):.2f}%)",
        "Causes:",
    ]
    for k, v in causes.most_common():
        lines.append(f"  {k}: {v}")
    lines.append("By (unit, inserter, dt_type, shape):")
    for k, v in by_ins.most_common():
        lines.append(f"  {k}: {v}")
    lines.append("By neighbour (tag, type, line, pos) top 15:")
    for k, v in by_tag.most_common(15):
        lines.append(f"  {k}: {v}")
    unexp = [d for d in zero_drops if not [x for x in d.get("found_nb", []) if x["item"] == d["item"]]]
    if unexp:
        lines.append(f"\nUnexplained samples ({len(unexp)}, showing up to 10):")
        for d in unexp[:10]:
            lines.append("  " + json.dumps(d))
    text = "\n".join(lines)
    out_summary.write_text(text, encoding="utf-8")
    print(text[:6000])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--save", default="server/saves/Lets Play Ep16 mid copy.zip")
    ap.add_argument("--surface", default="nauvis")
    ap.add_argument("--area", default="")
    ap.add_argument("--ticks", type=int, default=36000)
    ap.add_argument("--speed", type=float, default=60)
    ap.add_argument("--out-name", default="ep16_5pct")
    ap.add_argument("--game-port", type=int, default=38130)
    ap.add_argument("--rcon-port", type=int, default=38131)
    ap.add_argument("--analyse-only", action="store_true")
    args = ap.parse_args()
    if args.analyse_only:
        out = g4_common.G4_ART / args.out_name
        analyse(out / "g4_ep16.txt", out / "summary.txt")
    else:
        run(args)


if __name__ == "__main__":
    main()
