#!/usr/bin/env python3
"""Which lane of a belt an inserter takes from and puts onto, on a scratch headless Factorio 2.1:

    python tools/belt_live/hand_lanes.py run [--ticks 1500]   build the scene, record, analyse
    python tools/belt_live/hand_lanes.py analyse              analyse the last run again

Every case stands four times, turned by a quarter each: one belt piece beside a fast inserter (across the hand both ways, towards
it, away from it, the six turns, both halves of an underground, a splitter's halves), its lanes filled as the case says (both, the
near one empty, the near one holding another kind, both mixed; with a filter or feeding a machine), and the same pieces as an
empty drop belt. The result names the lane by its line number and by the inserter's side. Ports 38130 / 38131, its own data
folder. Published Lua API only."""
from __future__ import annotations

import argparse
import collections
import json
import math
import pathlib
import shutil
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "v2"))
import g4_common  # noqa: E402
import det  # noqa: E402

SCENE = r"""
local f = game.forces.player
f.recipes["iron-gear-wheel"].enabled = true
V.hl = {}
local n = 0
local D16 = {n = 0, e = 4, s = 8, w = 12}
local function mk(name, x, y, dir, more)
  local a = {name = name, position = {x, y}, direction = dir, force = f, create_build_effect_smoke = false}
  for k, v in pairs(more or {}) do a[k] = v end
  return S.create_entity(a)
end
-- (c: name, piece, dir of the piece with the hand south of it, inp: the side a turn is fed from, off: which half of a splitter)
local function case(c, r)
  local ox, oy = (n % 20) * 9 + 4, math.floor(n / 20) * 9 + 4
  n = n + 1
  local function at(dx, dy)
    for _ = 1, r do dx, dy = -dy, dx end
    return ox + 0.5 + dx, oy + 0.5 + dy
  end
  local function turn(d) return (D16[d] + 4 * r) % 16 end
  local x, y = at(0, -1)
  local e
  if c.piece == "belt" then
    if c.inp then
      local s = ({n = {0, -2}, e = {1, -1}, w = {-1, -1}})[c.inp]
      local bx, by = at(s[1], s[2])
      mk("transport-belt", bx, by, turn(({n = "s", e = "w", w = "e"})[c.inp]))
    end
    e = mk("transport-belt", x, y, turn(c.dir))
  elseif c.piece == "in" or c.piece == "out" then
    e = mk("underground-belt", x, y, turn(c.dir), {type = c.piece == "in" and "input" or "output"})
  else
    local across = c.dir == "e" or c.dir == "w"
    local sx, sy = at(across and 0 or c.off * 0.5, across and -1.5 or -1)
    e = mk("splitter", sx, sy, turn(c.dir))
  end
  -- (an inserter's direction is the side it picks from)
  local h = mk("fast-inserter", ox + 0.5, oy + 0.5, turn(c.put and "s" or "n"))
  h.inserter_stack_size_override = 1
  local tx, ty = at(0, 1)
  local m
  if c.machine then
    tx, ty = at(0, 2)
    m = mk("assembling-machine-2", tx, ty, 0)
    m.set_recipe("iron-gear-wheel")
  else
    m = mk("infinity-chest", tx, ty, 0)
    if c.put then m.infinity_container_filters = {{index = 1, name = "iron-plate", count = 100, mode = "exactly"}}
    else m.remove_unfiltered_items = true end
  end
  if c.filter then h.use_filters = true h.set_filter(1, "iron-plate") end
  local lines = {}
  for i = 1, e.get_max_transport_line_index() do
    local l = e.get_transport_line(i)
    local len = l.line_length
    local g = {len}
    for _, p in ipairs({0, len / 2, math.max(len - 1 / 256, 0)}) do
      local ok, q = pcall(l.get_line_item_position, p)
      g[#g + 1] = ok and q.x - ox - 0.5 or 0
      g[#g + 1] = ok and q.y - oy - 0.5 or 0
    end
    lines[i] = g
  end
  V.hl[#V.hl + 1] = {name = c.name, r = r, put = c.put, fill = c.fill, e = e, h = h, m = c.machine and m or nil, c = 0, lines = lines, shape = e.type == "transport-belt" and e.belt_shape or e.type,
    px = h.pickup_position.x - ox - 0.5, py = h.pickup_position.y - oy - 0.5, dx = h.drop_position.x - ox - 0.5, dy = h.drop_position.y - oy - 0.5}
end
local pieces = {}
for _, d in ipairs({"e", "w", "s", "n"}) do pieces[#pieces + 1] = {"belt " .. d, "belt", d} end
for _, t in ipairs({{"n", "w"}, {"n", "e"}, {"w", "n"}, {"e", "n"}, {"s", "w"}, {"s", "e"}}) do pieces[#pieces + 1] = {"turn " .. t[2] .. " to " .. t[1], "belt", t[1], t[2]} end
for _, d in ipairs({"e", "w", "s", "n"}) do
  pieces[#pieces + 1] = {"underground in " .. d, "in", d}
  pieces[#pieces + 1] = {"underground out " .. d, "out", d}
  if d == "e" or d == "w" then pieces[#pieces + 1] = {"splitter " .. d, "split", d, nil, 0}
  else for _, o in ipairs({-1, 1}) do pieces[#pieces + 1] = {"splitter " .. d .. (o < 0 and " right half" or " left half"), "split", d, nil, o} end end
end
for r = 0, 3 do
  for _, p in ipairs(pieces) do
    local function c(name, fill, more)
      local a = {name = p[1] .. "|" .. name, piece = p[2], dir = p[3], inp = p[4], off = p[5], fill = fill}
      for k, v in pairs(more or {}) do a[k] = v end
      case(a, r)
    end
    c("take both", {"i", "i"}) c("put", nil, {put = true})
    c("take line 1 only", {"i", ""}) c("take line 2 only", {"", "i"})
    if p[2] == "belt" and not p[4] then
      for _, k in ipairs({"filter", "machine"}) do
        c("take " .. k .. ", line 1 copper", {"c", "i"}, {[k] = true}) c("take " .. k .. ", line 2 copper", {"i", "c"}, {[k] = true})
        c("take " .. k .. ", both mixed", {"m", "m"}, {[k] = true})
      end
    end
  end
end
local eei = mk("electric-energy-interface", -9, 2, 0)
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = 0, math.floor(n / 20) + 1 do for xx = 0, 20 do mk("substation", xx * 9, yy * 9, 0) end end
V.hist = {}
local out = {}
for i, c in ipairs(V.hl) do
  local ep = c.h.pickup_target local ed = c.h.drop_target
  out[i] = {name = c.name, r = c.r, put = c.put or false, lines = c.lines, shape = c.shape, px = c.px, py = c.py, dx = c.dx, dy = c.dy,
    ok = (c.put and ed or ep) == c.e, status = c.h.status}
end
return helpers.table_to_json({cases = out, t0 = game.tick})
"""

REC = r"""
local out = {}
local NAME = {i = "iron-plate", c = "copper-plate"}
for i, c in ipairs(V.hl) do
  local st = c.h.held_stack
  local cnt = st.valid_for_read and st.count or 0
  local now = {}
  local lines = {}
  for li = 1, c.e.get_max_transport_line_index() do
    lines[li] = c.e.get_transport_line(li)
    for _, it in ipairs(lines[li].get_detailed_contents()) do now[it.unique_id] = {li, math.floor(it.position * 256 + 0.5), it.stack.name} end
  end
  if c.put then
    if cnt < c.c then
      for u, v in pairs(now) do out[#out + 1] = string.format("[%d,%d,%q,%d,%d]", i, game.tick, "put", v[1], v[2]) end
      for _, l in ipairs(lines) do l.clear() end
    end
  else
    if cnt > c.c and c.last then
      local by, gone = {}, nil
      for u, v in pairs(c.last) do
        by[v[1]] = by[v[1]] or {0, 0}
        local q = v[3] == "iron-plate" and 1 or 2
        by[v[1]][q] = by[v[1]][q] + 1
        if not now[u] then gone = v end
      end
      if gone then
        local b = {}
        for li, q in pairs(by) do b[#b + 1] = string.format("[%d,%d,%d]", li, q[1], q[2]) end
        out[#out + 1] = string.format("[%d,%d,%q,%d,%d,%q,[%s]]", i, game.tick, "take", gone[1], gone[2], gone[3], table.concat(b, ","))
      end
    end
    if c.m then c.m.get_output_inventory().clear() end
    if game.tick % 20 == 0 then
      for li, l in ipairs(lines) do
        local w = c.fill[(li - 1) % 2 + 1]
        for p = 0, l.line_length - 0.01, 0.25 do
          if w ~= "" and l.can_insert_at(p) then
            c.k = (c.k or 0) + 1
            l.insert_at(p, {name = NAME[w] or (c.k % 2 == 0 and "iron-plate" or "copper-plate"), count = 1})
          end
        end
      end
      now = {}
      for li, l in ipairs(lines) do for _, it in ipairs(l.get_detailed_contents()) do now[it.unique_id] = {li, math.floor(it.position * 256 + 0.5), it.stack.name} end end
    end
    c.last = now
  end
  c.c = cnt
end
if #out > 0 then helpers.write_file("hand_lanes.jsonl", table.concat(out, "\n") .. "\n", true) end
"""


def folder():
    g4_common.configure_det(slot_name="scratch-lanes")
    out = g4_common.G4_ART / "lanes"
    out.mkdir(parents=True, exist_ok=True)
    return out


def run(a):
    out = folder()
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        info = s.lua(SCENE)
        if not info.strip().startswith("{"):
            raise SystemExit("scene: " + info[:800])
        (out / "info.json").write_text(info, encoding="utf-8")
        s.lua('helpers.write_file("hand_lanes.jsonl", "", false)')
        s.lua("every(1, [=[" + det.one_line(REC) + "]=])")
        t0 = s.tick()
        s.lua("game.speed = 4")
        s.wait_tick(t0 + a.ticks)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "hand_lanes.jsonl", out / "hand_lanes.jsonl")
    finally:
        s.stop()
    analyse()


def line_dist(g, x, y):
    """The distance of (x, y) from a line's three points."""
    best = 1e9
    for (ax, ay), (bx, by) in (((g[1], g[2]), (g[3], g[4])), ((g[3], g[4]), (g[5], g[6]))):
        dx, dy = bx - ax, by - ay
        ll = dx * dx + dy * dy
        t = min(max(((x - ax) * dx + (y - ay) * dy) / ll, 0), 1) if ll else 0
        best = min(best, math.hypot(ax + dx * t - x, ay + dy * t - y))
    return best


def analyse():
    out = folder()
    cases = json.loads((out / "info.json").read_text(encoding="utf-8"))["cases"]
    got = collections.defaultdict(collections.Counter)
    per = collections.Counter()
    for line in (out / "hand_lanes.jsonl").read_text(encoding="utf-8").splitlines():
        e = json.loads(line)
        c = cases[e[0] - 1]
        if per[e[0]] >= 20:
            continue
        per[e[0]] += 1
        d = sorted((round(line_dist(g, 0, 0), 2), i + 1) for i, g in enumerate(c["lines"]) if i + 1 == e[3] or g[0] > 0)
        mine = line_dist(c["lines"][e[3] - 1], 0, 0)
        side = "nearest the hand" if mine <= d[0][0] + 0.02 else "not the nearest"
        key = "line %d at %3d, %s" % (e[3], e[4], side) if e[2] == "put" else "line %d, %s" % (e[3], side)
        got[(c["name"], c["shape"])][("turned %d" % c["r"], key)] += 1
    for (name, shape), v in sorted(got.items()):
        keys = collections.defaultdict(list)
        for (r, k), n in sorted(v.items()):
            keys[k].append("%s x%d" % (r[7:], n))
        print("%-46s %-16s %s" % (name, shape, " | ".join("%s (turns %s)" % (k, ", ".join(q)) for k, q in keys.items())))
    for i, c in enumerate(cases, 1):
        if not per[i]:
            print("nothing seen: %s turned %d (target right: %s)" % (c["name"], c["r"], c["ok"]))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("what", choices=["run", "analyse"])
    ap.add_argument("--ticks", type=int, default=1500)
    a = ap.parse_args()
    run(a) if a.what == "run" else analyse()


if __name__ == "__main__":
    main()
