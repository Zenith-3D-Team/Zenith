"""The belt truth test's built track and the game's recorder (tools/belt_truth.py run).

The track: on a fresh map (lab tiles, peaceful, no enemies near), named regions fed by infinity chests through
loaders (sinks the same way, the chest removing what it gets), so every lane is deterministic and nothing but
the belts' own rules touch them. Two camera stations; each region lies in one station's view.

The recorder: for a station's regions, every tick for N ticks, every item on every transport line of every
belt, underground and splitter inside the rectangles (LuaTransportLine.get_detailed_contents: unique id, place
along the line, stack size, item), written under the scratch server's script-output. Published Lua API only.
The lean recorder (the default, `--recorder-mode lean`, delta format only) reads a line only when its item count
(#line) or its end items (get_item_position) say it did more than stand or move by one step, a standing chain of lines
of one internal line on one look at its front item, and every line whole every `--recorder-verify` ticks: the same
truth (tools/test_belt_truth_recorder.py, and side by side on the bus copy) for about a third of the game's time.
"""

# Region name -> (station, rectangle in tiles x0, y0, x1, y1 (Factorio x east, y south), what it is).
REGIONS = {
    "packed-straight": ("A", (-30, -25, 30, -11), "7 closed racetracks (60-tile straights east and back west, a U-turn "
                        "at each end), filled full once and nothing touching them: yellow iron, yellow iron/copper mixed "
                        "in the lane, fast iron, fast iron/copper/gears mixed, express copper, turbo iron, turbo green "
                        "circuits stacked 4 (Space Age)"),
    "packed-loop": ("L", (-29, -7, 27, 3), "two closed loops (express iron, yellow copper), four curves each, full"),
    "splitter-line": ("S", (-30, 24, 30, 26), "two full express lanes through an express splitter"),
    "side-load": ("S", (-30, 29, 30, 38), "a third-full express line with fast belts side-loading from north and south"),
    "underground": ("U", (-30, 42, 30, 43), "a full express line through an underground pair (4 tiles under)"),
    "sparse": ("U", (-30, 45, 30, 46), "a turbo belt fed by a yellow loader: gapped items"),
    "stop-go": ("U", (-30, 48, 30, 49), "a full express line whose sink stops 5 s and runs 5 s"),
    "loader-line": ("U", (-30, 51, 30, 52), "a full express line from a loader into a loader (sink), nothing else"),
}
# Where the character stands at each station (the camera follows it), never on a belt (a belt carries it off):
# with the default 16-tile view (about the owner's zoom in the video of the bug) each station shows the middle 28
# tiles of its rows. Row -19 is left free in packed-straight for it.
# W: the same rows with the character walking along the free row, there and back (the camera moving along a bus).
WALK = {"W": (-12.5, 12.5, 8.0)}  # station -> (x from, x to, tiles a second)
STATIONS = {"A": (0.5, -18.5), "W": (-12.5, -18.5), "L": (-17.5, -2.5), "S": (0.5, 28.5), "U": (0.5, 47.5)}
PACKED = ("packed-straight", "packed-loop")  # untouched full lanes: the strict gates


def regions_of(station):
    if station == "W":
        station = "A"
    if station == "F":
        station = "Z"  # (station F: the Z loop again, with F picks: v2-own-actions)
    return [n for n, r in REGIONS.items() if r[0] == station]


def rect_arg(names):
    """--belt-truth-rect for the client: x0,y0,x1,y1;..."""
    return ";".join("%g,%g,%g,%g" % REGIONS[n][1] for n in names)


def sc(lua):
    """One /sc command from multi-line Lua (no -- comments; lines joined with spaces)."""
    return "/sc " + " ".join(l.strip() for l in lua.splitlines() if l.strip() and not l.strip().startswith("--"))


# Helpers kept in a global table of the level's Lua state (not saved; the scratch map lives one run).
HELPERS_LUA = r"""
BT = {}
BT.s = game.surfaces.nauvis
BT.f = game.forces.player
BT.D = {[0] = {0, -1}, [4] = {1, 0}, [8] = {0, 1}, [12] = {-1, 0}}
BT.LD = {["transport-belt"] = "loader", ["fast-transport-belt"] = "fast-loader", ["express-transport-belt"] = "express-loader", ["turbo-transport-belt"] = "turbo-loader"}
BT.feeds = {}
BT.stop_go = {}
function BT.clear(x0, y0, x1, y1)
  local tiles = {}
  for x = x0, x1 - 1 do for y = y0, y1 - 1 do tiles[#tiles + 1] = {name = ((x + y) % 2 == 0) and "lab-dark-1" or "lab-dark-2", position = {x, y}} end end
  BT.s.set_tiles(tiles)
  for _, e in pairs(BT.s.find_entities_filtered({area = {{x0, y0}, {x1, y1}}})) do if e.valid and e.type ~= "character" then e.destroy() end end
end
function BT.belt(name, x, y, d) return BT.s.create_entity({name = name, position = {x + 0.5, y + 0.5}, direction = d, force = BT.f}) end
function BT.chest(cx, cy, items, sink)
  local c = BT.s.create_entity({name = "infinity-chest", position = {cx, cy}, force = BT.f})
  for i, it in ipairs(items or {}) do c.set_infinity_container_filter(i, {name = it, count = 100, mode = "exactly"}) end
  if sink then c.remove_unfiltered_items = true end
  return c
end
function BT.loader(name, cx, cy, d, kind)
  local l = BT.s.create_entity({name = name, position = {cx, cy}, direction = d, type = kind, force = BT.f})
  l.update_connections()
  return l
end
function BT.src(belt, x, y, d, items, lname)
  local v = BT.D[d]
  local cx, cy = x + 0.5, y + 0.5
  BT.chest(cx - 3 * v[1], cy - 3 * v[2], items, false)
  return BT.loader(lname or BT.LD[belt], cx - 1.5 * v[1], cy - 1.5 * v[2], d, "output")
end
function BT.sink(belt, x, y, d)
  local v = BT.D[d]
  local cx, cy = x + 0.5, y + 0.5
  BT.chest(cx + 3 * v[1], cy + 3 * v[2], nil, true)
  return BT.loader(BT.LD[belt], cx + 1.5 * v[1], cy + 1.5 * v[2], d, "input")
end
function BT.row(belt, x0, x1, y, items, lname, nosink)
  for x = x0, x1 do BT.belt(belt, x, y, 4) end
  if items then BT.src(belt, x0, y, 4, items, lname) end
  if not nosink then BT.sink(belt, x1, y, 4) end
end
function BT.loop(belt, x0, y0, x1, y1, item)
  for x = x0, x1 - 1 do BT.belt(belt, x, y0, 4) end
  for y = y0, y1 - 1 do BT.belt(belt, x1, y, 8) end
  for x = x1, x0 + 1, -1 do BT.belt(belt, x, y1, 12) end
  for y = y1, y0 + 1, -1 do BT.belt(belt, x0, y, 0) end
  local all = BT.s.find_entities_filtered({area = {{x0, y0}, {x1 + 1, y1 + 1}}, type = "transport-belt"})
  local fill = {}
  for _, b in ipairs(all) do
    if not (b.position.y < y0 + 1 and b.position.x < x0 + 4) then fill[#fill + 1] = b end
  end
  BT.fill(fill, {item}, 1)
end
function BT.loop_ccw(belt, x0, y0, x1, y1, item)
  for x = x0 + 1, x1 do BT.belt(belt, x, y0, 12) end
  for y = y0 + 1, y1 do BT.belt(belt, x0, y, 8) end
  for x = x0, x1 - 1 do BT.belt(belt, x, y1, 4) end
  for y = y0, y1 - 1 do BT.belt(belt, x1, y, 0) end
  local all = BT.s.find_entities_filtered({area = {{x0, y0}, {x1 + 1, y1 + 1}}, type = "transport-belt"})
  local fill = {}
  for _, b in ipairs(all) do
    if not (b.position.y < y0 + 1 and b.position.x > x1 - 4) then fill[#fill + 1] = b end
  end
  BT.fill(fill, {item}, 1)
end
function BT.fill(belts, items, stack)
  local k = 0
  for _, b in ipairs(belts) do
    for i = 1, 2 do
      local l = b.get_transport_line(i)
      local n = math.floor(l.line_length / 0.25 + 0.001)
      for q = 0, n - 1 do
        k = k + 1
        local it = {name = items[(k - 1) % #items + 1], count = stack}
        if stack > 1 then pcall(l.insert_at, q * 0.25 + 0.001, it, stack) else pcall(l.insert_at, q * 0.25 + 0.001, it) end
      end
    end
  end
end
function BT.track(belt, x0, x1, y, items, stack)
  local list = {}
  for x = x0, x1 - 1 do list[#list + 1] = BT.belt(belt, x, y, 4) end
  list[#list + 1] = BT.belt(belt, x1, y, 8)
  for x = x1, x0 + 1, -1 do list[#list + 1] = BT.belt(belt, x, y + 1, 12) end
  list[#list + 1] = BT.belt(belt, x0, y + 1, 0)
  -- (filled once, all but its first three belts: a loop filled to the last gap locks up in the game; the gap goes
  -- round with the items, nothing else touches them)
  local fill = {}
  for k = 4, #list do fill[#fill + 1] = list[k] end
  BT.fill(fill, items, stack)
end
function BT.feed_at(x, y, items, stack)
  local b = BT.s.find_entities_filtered({position = {x, y}, type = "transport-belt"})[1]
  BT.feeds[#BT.feeds + 1] = {b, items, stack, {0, 0}}
end
rcon.print("helpers")
"""

SETUP_LUA = r"""
local s = BT.s
s.peaceful_mode = true
s.always_day = true
game.map_settings.enemy_expansion.enabled = false
game.map_settings.pollution.enabled = false
game.forces.enemy.kill_all_units()
for _, e in pairs(s.find_entities_filtered({force = "enemy", area = {{-400, -400}, {400, 400}}})) do e.destroy() end
pcall(function() BT.f.belt_stack_size_bonus = 3 end)
BT.clear(-40, -30, 40, 60)
local sa = script.active_mods["space-age"] ~= nil
rcon.print("setup space-age=" .. tostring(sa))
"""

BUILD_A_LUA = r"""
local sa = script.active_mods["space-age"] ~= nil
local top = sa and "turbo-transport-belt" or "express-transport-belt"
BT.track("transport-belt", -30, 29, -25, {"iron-plate"}, 1)
BT.track("transport-belt", -30, 29, -23, {"iron-plate", "copper-plate"}, 1)
BT.track("fast-transport-belt", -30, 29, -21, {"iron-plate"}, 1)
BT.track("fast-transport-belt", -30, 29, -18, {"iron-plate", "copper-plate", "iron-gear-wheel"}, 1)
BT.track("express-transport-belt", -30, 29, -16, {"copper-plate"}, 1)
BT.track(top, -30, 29, -14, {"iron-plate"}, 1)
BT.track(top, -30, 29, -12, {sa and "electronic-circuit" or "iron-plate"}, sa and 4 or 1)
BT.loop("express-transport-belt", -28, -6, -8, 2, "iron-plate")
BT.loop("transport-belt", 2, -6, 26, 2, "copper-plate")
rcon.print("station A built")
"""

BUILD_B_LUA = r"""
BT.row("express-transport-belt", -30, -1, 24, {"iron-plate"}, nil, true)
BT.row("express-transport-belt", -30, -1, 25, {"copper-plate"}, nil, true)
BT.s.create_entity({name = "express-splitter", position = {0.5, 25}, direction = 4, force = BT.f})
BT.row("express-transport-belt", 1, 29, 24, nil)
BT.row("express-transport-belt", 1, 29, 25, nil)
BT.row("express-transport-belt", -30, 29, 33, {"iron-plate"}, "loader")
for y = 29, 32 do BT.belt("fast-transport-belt", -10, y, 8) end
BT.src("fast-transport-belt", -10, 29, 8, {"copper-plate"})
for y = 37, 34, -1 do BT.belt("fast-transport-belt", 10, y, 0) end
BT.src("fast-transport-belt", 10, 37, 0, {"iron-gear-wheel"})
for x = -30, 29 do if x < -5 or x > 0 then BT.belt("express-transport-belt", x, 42, 4) end end
BT.s.create_entity({name = "express-underground-belt", position = {-4.5, 42.5}, direction = 4, type = "input", force = BT.f})
BT.s.create_entity({name = "express-underground-belt", position = {0.5, 42.5}, direction = 4, type = "output", force = BT.f})
BT.src("express-transport-belt", -30, 42, 4, {"copper-plate"})
BT.sink("express-transport-belt", 29, 42, 4)
local sa = script.active_mods["space-age"] ~= nil
BT.row(sa and "turbo-transport-belt" or "express-transport-belt", -30, 29, 45, {"iron-plate"}, "loader")
BT.row("express-transport-belt", -30, 29, 48, {"iron-plate"})
BT.stop_go[1] = BT.s.find_entities_filtered({position = {31, 48.5}, type = "loader"})[1]
BT.row("express-transport-belt", -30, 29, 51, {"copper-plate"})
rcon.print("station B built")
"""

# The feeders (loops filled once, the stacked row fed at its back) and the stop-go sink, every tick.
TICK_LUA = r"""
BT.rec = BT.rec or nil
script.on_nth_tick(1, function(ev)
  for _, fd in ipairs(BT.feeds) do
    local b = fd[1]
    if b and b.valid then
      for i = 1, 2 do
        local l = b.get_transport_line(i)
        if l.can_insert_at_back() then
          local k = fd[4][i] % #fd[2] + 1
          fd[4][i] = k
          if fd[3] > 1 then pcall(l.insert_at_back, {name = fd[2][k], count = fd[3]}, fd[3]) else l.insert_at_back({name = fd[2][k], count = 1}) end
        end
      end
    end
  end
  for _, pu in ipairs(BT.pulse or {}) do
    local ld = pu[1]
    if ld and ld.valid then
      local on = (ev.tick + pu[4]) % pu[3] < pu[2]
      if not pcall(function() ld.active = on end) then pcall(function() ld.disabled_by_script = not on end) end
    end
  end
  local sg = BT.stop_go[1]
  if sg and sg.valid and ev.tick % 300 == 0 then
    local on = (ev.tick / 300) % 2 == 0
    if not pcall(function() sg.active = on end) then pcall(function() sg.disabled_by_script = not on end) end
  end
  local w = BT.walk
  if w then
    if not (w.char and w.char.valid) then
      w.char = BT.s.find_entities_filtered({type = "character", position = w.ax == "y" and {w.y, w.x} or {w.x, w.y}, radius = 6, limit = 1})[1]
    end
    if w.char then
      w.x = w.x + w.v * w.dir
      if w.x >= w.x1 then w.x, w.dir = w.x1, -1 elseif w.x <= w.x0 then w.x, w.dir = w.x0, 1 end
      if w.ax == "y" then w.char.teleport({w.y, w.x}) else w.char.teleport({w.x, w.y}) end
    end
  end
  if BT.rec then BT.rec(ev.tick) end
end)
rcon.print("ticking")
"""

# A station's recorder: the lines inside its rectangles (once: unit, line index, length, a polyline of places
# along it, its belt speed, its output lines), then every tick each line's items.
RECORD_LUA = r"""
local s = BT.s
local rects = {%(rects)s}
local name = "%(name)s"
-- (2 s after: setting up the lines stalls the game, which then runs fast to catch up; neither in the window)
local from, to = game.tick + %(lead)d, game.tick + %(lead)d - 1 + %(ticks)d
local lines, meta, idx = {}, {}, {}
local FOLLOW = %(follow)g
local LEAN = %(lean)d
local VERIFY = %(verify)d
local span, step, ends, len256, exact_len = {}, {}, {}, {}, {}
local floor = math.floor
local abs = math.abs
local types = {"transport-belt", "underground-belt", "splitter"}
local function add_ent(e, r)
  if not idx[e.unit_number .. ":1"] then
    for i = 1, e.get_max_transport_line_index() do
      local l = e.get_transport_line(i)
      local len = l.line_length
      local pts = {}
      local n = math.max(2, math.ceil(len / 0.0625))
      for k = 0, n do
        local p = l.get_line_item_position(len * k / n)
        pts[#pts + 1] = math.floor(p.x * 256 + 0.5)
        pts[#pts + 1] = math.floor(p.y * 256 + 0.5)
      end
      lines[#lines + 1] = l
      step[#lines] = math.min(63, math.floor(e.prototype.belt_speed * 256 + 0.5))
      local l256 = floor(len * 256 + 0.5)
      len256[#lines] = l256
      exact_len[#lines] = (abs(len * 256 - l256) < 0.001)
      idx[e.unit_number .. ":" .. i] = #lines
      meta[#meta + 1] = {#lines, e.unit_number, i, r, len, e.prototype.belt_speed, e.type, e.name, pts}
      local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
      for k = 1, #pts, 2 do
        local px, py = pts[k] / 256, pts[k + 1] / 256
        if px < x0 then x0 = px end
        if px > x1 then x1 = px end
        if py < y0 then y0 = py end
        if py > y1 then y1 = py end
      end
      span[#lines] = {x0, y0, x1, y1}
      ends[#lines] = {floor(pts[1] / 8 + 0.5) .. "," .. floor(pts[2] / 8 + 0.5), floor(pts[#pts - 1] / 8 + 0.5) .. "," .. floor(pts[#pts] / 8 + 0.5)}
    end
  end
end
for r, R in ipairs(rects) do
  for _, e in pairs(s.find_entities_filtered({area = {{R[1], R[2]}, {R[3] + 1, R[4] + 1}}, type = types})) do
    add_ent(e, r)
  end
end
-- (--truth-upstream, bus round 21) lanes upstream of the rectangles along the belt graph: breadth first from the
-- rectangles' belts through belt_neighbours.inputs, up to UP[1] splitters back, at most UP[2] lines in all; a splitter
-- reached also brings its outputs' first UP[3] belts (the side's other branch); all in the last rectangle's region
local UP = BT.truth_up
if UP and UP[1] > 0 then
  local q, qi, depth, seen0 = {}, 1, {}, {}
  for _, l in ipairs(lines) do
    local ok, own = pcall(function() return l.owner end)
    if ok and own and own.valid and not seen0[own.unit_number] then seen0[own.unit_number] = true q[#q + 1] = own depth[own.unit_number] = 0 end
  end
  local rr = #rects
  local function fwd_add(e, n)
    local cur = e
    for _ = 1, n do
      if not (cur and cur.valid) or #lines >= UP[2] then return end
      add_ent(cur, rr)
      local nx = nil
      for _, o in pairs(cur.belt_neighbours.outputs or {}) do nx = o break end
      cur = nx
    end
  end
  while qi <= #q and #lines < UP[2] do
    local e = q[qi]
    qi = qi + 1
    local d = depth[e.unit_number]
    for _, src in pairs(e.belt_neighbours.inputs or {}) do
      if src.valid and not seen0[src.unit_number] then
        local d2 = d + ((src.type == "splitter") and 1 or 0)
        if d2 <= UP[1] then
          seen0[src.unit_number] = true
          depth[src.unit_number] = d2
          add_ent(src, rr)
          q[#q + 1] = src
          if src.type == "splitter" then
            for _, o in pairs(src.belt_neighbours.outputs or {}) do fwd_add(o, UP[3]) end
          end
        end
      end
    end
  end
end
local outs = {}
for j, l in ipairs(lines) do
  local o = {}
  local ok, ol = pcall(function() return l.output_lines end)
  if ok and ol then
    for _, x in pairs(ol) do
      local ok2, own = pcall(function() return x.owner end)
      if ok2 and own and own.valid then
        for i = 1, own.get_max_transport_line_index() do
          if own.get_transport_line(i) == x and idx[own.unit_number .. ":" .. i] then o[#o + 1] = idx[own.unit_number .. ":" .. i] end
        end
      end
    end
  end
  outs[j] = o
end
-- (lean) chains: the lines of one internal line in a row, front first (place 0 is a line's front end: the line
-- behind a line starts its front where that line's back ends, on the same internal line); lines in a loop or with
-- no such neighbour are chains of their own
local chains = {}
local prv = {}
if LEAN == 1 then
  local nxt, at_front = {}, {}
  for j = 1, #lines do
    local key = ends[j][1]
    at_front[key] = at_front[key] or {}
    table.insert(at_front[key], j)
  end
  for j, l in ipairs(lines) do
    local k, cnt = nil, 0
    for _, b in ipairs(at_front[ends[j][2]] or {}) do
      local ok, eq = pcall(l.line_equals, lines[b])
      if ok and eq and b ~= j then k = b cnt = cnt + 1 end
    end
    if cnt == 1 and not nxt[k] then prv[j] = k nxt[k] = j end
  end
  local done = {}
  for j = 1, #lines do
    if not nxt[j] then
      local ch, k = {}, j
      while k and not done[k] do ch[#ch + 1] = k done[k] = true k = prv[k] end
      chains[#chains + 1] = ch
    end
  end
  for j = 1, #lines do if not done[j] then chains[#chains + 1] = {j} done[j] = true end end
end
helpers.write_file(name .. "_lanes.json", helpers.table_to_json({lines = meta, outs = outs, from = from, to = to}), false)
helpers.write_file(name .. "_truth.jsonl", "", false)
local names, nidx = {}, {}
local seen = {}
local buf = {}
local buf_bytes = 0
local DELTA = %(delta)d
if DELTA == 1 and LEAN == 1 and VERIFY > 1 and #chains > 0 then
  helpers.write_file(name .. "_truth.jsonl", '{"chains":' .. helpers.table_to_json(chains) .. '}\n', true)
end
local prev, prev_alt, EMPTY = {}, {}, {}
for j = 1, #lines do prev_alt[j] = {n = 0} end
local function new_uid(it, newu)
  local u = it.unique_id
  if not seen[u] then
    seen[u] = true
    local nm = it.stack.name
    if not nidx[nm] then names[#names + 1] = nm nidx[nm] = #names end
    newu[#newu + 1] = u
    newu[#newu + 1] = nidx[nm]
    newu[#newu + 1] = it.stack.count
  end
  return u
end
local function follow_box_now(w)
  if not (FOLLOW > 0 and w) then return nil end
  local wx = (w.ax == "y") and w.y or w.x
  local wy = (w.ax == "y") and w.x or w.y
  local fx = w.fx or ((w.ax == "y") and 1e9 or FOLLOW)
  local fy = w.fy or ((w.ax == "y") and FOLLOW or 1e9)
  return wx, wy, fx, fy
end
local active_max, active_sum, ticks_n = 0, 0, 0
local LS = {reads = 0, kept = 0, verify = 0, miss = 0, chain = 0}
local still, pre, pre_chain, in_box = {}, {}, {}, {}
local seg_pn, seg_dn, seg_en = {}, {}, {}
local row = {}
local function rec_delta(row_out, newu, t)
  local wx, wy, fx, fy = follow_box_now(BT.walk)
  local active = 0
  local rn = 0
  if LEAN == 1 then
    for ci = 1, #chains do
      local ch = chains[ci]
      local ch_n = #ch
      local j1 = ch[1]
      local p1 = prev[j1]
      if still[j1] and p1 then
        local ok = true
        for m = 1, ch_n do
          local j = ch[m]
          local p, sp = prev[j], span[j]
          if not (still[j] and p) or (wx and (sp[3] < wx - fx or sp[1] > wx + fx or sp[4] < wy - fy or sp[2] > wy + fy))
            or not lines[j].valid or #lines[j] ~= p.n then ok = false break end
        end
        if ok then
          for m = 1, ch_n do
            local p = prev[ch[m]]
            if p.n > 0 then
              if floor(lines[ch[m]].get_item_position(1) * 256 + 0.5) ~= p[2] then ok = false end
              break
            end
          end
          if ok then for m = 1, ch_n do pre[ch[m]] = t end end
        end
      end
      if VERIFY > 1 and ch_n >= 2 and pre[j1] ~= t then
        local m = 1
        while m < ch_n do
          local jm = ch[m]
          local sj = step[jm]
          local spm = span[jm]
          local pm = prev[jm]
          if not (sj > 0 and exact_len[jm] and len256[jm] == 256 and in_box[jm] == t - 1 and pm
            and not (wx and (spm[3] < wx - fx or spm[1] > wx + fx or spm[4] < wy - fy or spm[2] > wy + fy))) then
            m = m + 1
          else
            local m0 = m
            local m1 = m + 1
            while m1 <= ch_n do
              local jx = ch[m1]
              local spx = span[jx]
              if not (step[jx] == sj and exact_len[jx] and len256[jx] == 256 and in_box[jx] == t - 1 and prev[jx]
                and not (wx and (spx[3] < wx - fx or spx[1] > wx + fx or spx[4] < wy - fy or spx[2] > wy + fy))) then
                break
              end
              m1 = m1 + 1
            end
            m1 = m1 - 1
            if m1 > m0 then
              local seg_ok = true
              local m_front, m_back = 0, 0
              local front_exp, back_exp, back_pn = 0, 0, 0
              for k = m0, m1 - 1 do
                local jk = ch[k]
                local bk = ch[k + 1]
                local pk, pbk = prev[jk], prev[bk]
                local lk = lines[jk]
                local dn = 0
                while dn < pk.n and pk[2 * (dn + 1)] < sj do dn = dn + 1 end
                local en = 0
                while en < pbk.n and pbk[2 * (en + 1)] < sj do en = en + 1 end
                local pnk = (pk.n - dn) + en
                if not lk.valid or #lk ~= pnk then
                  seg_ok = false
                  break
                end
                seg_pn[k] = pnk
                seg_dn[k] = dn
                seg_en[k] = en
                if pnk > 0 then
                  local fp = (dn < pk.n) and (pk[2 * (dn + 1)] - sj) or (256 + pbk[2] - sj)
                  local bp = (en > 0) and (256 + pbk[2 * en] - sj) or (pk[2 * pk.n] - sj)
                  if m_front == 0 then m_front = k; front_exp = fp end
                  m_back = k; back_exp = bp; back_pn = pnk
                end
              end
              if seg_ok and m_front > 0 then
                if floor(lines[ch[m_front]].get_item_position(1) * 256 + 0.5) ~= front_exp then
                  seg_ok = false
                elseif (m_back ~= m_front or back_pn > 1) and floor(lines[ch[m_back]].get_item_position(back_pn) * 256 + 0.5) ~= back_exp then
                  seg_ok = false
                end
              end
              if seg_ok then
                for k = m0, m1 - 1 do
                  local jk = ch[k]
                  local pk, pbk = prev[jk], prev[ch[k + 1]]
                  local alt = prev_alt[jk]
                  local dn, en, pnk = seg_dn[k], seg_en[k], seg_pn[k]
                  local ak = 0
                  for q = dn + 1, pk.n do
                    ak = ak + 1
                    alt[2 * ak - 1] = pk[2 * q - 1]
                    alt[2 * ak] = pk[2 * q] - sj
                  end
                  for q = 1, en do
                    ak = ak + 1
                    alt[2 * ak - 1] = pbk[2 * q - 1]
                    alt[2 * ak] = 256 + pbk[2 * q] - sj
                  end
                  alt.n = pnk
                  prev[jk] = alt
                  prev_alt[jk] = pk
                  in_box[jk] = t
                  still[jk] = false
                  pre_chain[jk] = t
                  active = active + 1
                  LS.kept = LS.kept + 1
                  LS.chain = LS.chain + 1
                end
                rn = rn + 1; row_out[rn] = ci
                rn = rn + 1; row_out[rn] = -3
                rn = rn + 1; row_out[rn] = m0
                rn = rn + 1; row_out[rn] = m1 - 1
                rn = rn + 1; row_out[rn] = -sj
                for k = m0, m1 - 1 do
                  local jk = ch[k]
                  if (t + jk) %% VERIFY == 0 then
                    local c = lines[jk].get_detailed_contents()
                    LS.reads = LS.reads + 1
                    LS.verify = LS.verify + 1
                    local cur = prev[jk]
                    local ok_v = (#c == cur.n)
                    if ok_v then
                      for q = 1, cur.n do
                        local it = c[q]
                        if it.unique_id ~= cur[2 * q - 1] or floor(it.position * 256 + 0.5) ~= cur[2 * q] then
                          ok_v = false; break
                        end
                      end
                    end
                    if not ok_v then
                      LS.miss = LS.miss + 1
                      local nc = #c
                      local alt = prev_alt[jk]
                      alt.n = nc
                      rn = rn + 1; row_out[rn] = jk
                      rn = rn + 1; row_out[rn] = nc
                      for q = 1, nc do
                        local it = c[q]
                        local u = new_uid(it, newu)
                        local pp = floor(it.position * 256 + 0.5)
                        alt[2 * q - 1] = u
                        alt[2 * q] = pp
                        rn = rn + 1; row_out[rn] = u
                        rn = rn + 1; row_out[rn] = pp
                      end
                      prev[jk] = alt
                      prev_alt[jk] = cur
                    end
                  end
                end
              end
            end
            m = m1 + 1
          end
        end
      end
    end
  end
  for j, l in ipairs(lines) do
    if pre_chain[j] == t then goto continue end
    if pre[j] == t and (t + j) %% VERIFY ~= 0 then
      active = active + 1
      in_box[j] = t
      LS.kept = LS.kept + 1
      LS.chain = LS.chain + 1
      goto continue
    end
    local sp = span[j]
    local p = prev[j]
    if wx and (sp[3] < wx - fx or sp[1] > wx + fx or sp[4] < wy - fy or sp[2] > wy + fy) then
      if not p or p.n == 0 then
        if not p then prev[j] = prev_alt[j]; prev_alt[j] = {n = 0} end
        still[j] = true
      else
        p.n = 0
        rn = rn + 1; row_out[rn] = j
        rn = rn + 1; row_out[rn] = 0
        still[j] = true
      end
      goto continue
    end
    if not l.valid then
      if p and p.n > 0 then
        p.n = 0
        rn = rn + 1; row_out[rn] = j
        rn = rn + 1; row_out[rn] = 0
      elseif not p then
        prev[j] = prev_alt[j]; prev_alt[j] = {n = 0}
      end
      still[j] = true
      goto continue
    end
    active = active + 1
    in_box[j] = t
    local c = EMPTY
    local kept = nil
    local fp = nil
    if LEAN == 1 and p then
      local n = #l
      if pre[j] == t then
        fp = 0
      elseif n == 0 and p.n == 0 then
        if (t + j) %% VERIFY ~= 0 then kept = 0 else fp = 0 end
      elseif n == p.n then
        local s = floor(l.get_item_position(1) * 256 + 0.5) - p[2]
        if s <= 0 and s >= -step[j] and (n == 1 or floor(l.get_item_position(n) * 256 + 0.5) - p[2 * n] == s) then
          if (t + j) %% VERIFY ~= 0 then kept = s else fp = s end
        end
      end
    end
    if kept ~= nil then
      LS.kept = LS.kept + 1
      still[j] = (kept == 0)
      if kept ~= 0 then
        rn = rn + 1; row_out[rn] = j
        rn = rn + 1; row_out[rn] = -1
        rn = rn + 1; row_out[rn] = kept
        for k = 2, 2 * p.n, 2 do p[k] = p[k] + kept end
      end
      goto continue
    end
    c = l.get_detailed_contents()
    LS.reads = LS.reads + 1
    local n = #c
    local kind, s = 0, 0
    if fp ~= nil then LS.verify = LS.verify + 1 end
    if (p and p.n or 0) ~= n then kind = 2
    elseif n > 0 then
      if p[1] ~= c[1].unique_id then kind = 2 else
        s = floor(c[1].position * 256 + 0.5) - p[2]
        for k = 2, n do
          local it = c[k]
          if p[2 * k - 1] ~= it.unique_id or floor(it.position * 256 + 0.5) - p[2 * k] ~= s then kind = 2 break end
        end
        if kind == 0 and s ~= 0 then kind = 1 end
      end
    end
    if kind == 1 then
      rn = rn + 1; row_out[rn] = j
      rn = rn + 1; row_out[rn] = -1
      rn = rn + 1; row_out[rn] = s
      for k = 2, 2 * n, 2 do p[k] = p[k] + s end
    elseif kind == 2 then
      local q = prev_alt[j]
      q.n = n
      rn = rn + 1; row_out[rn] = j
      rn = rn + 1; row_out[rn] = n
      for k = 1, n do
        local it = c[k]
        local u = new_uid(it, newu)
        local pp = floor(it.position * 256 + 0.5)
        q[2 * k - 1] = u
        q[2 * k] = pp
        rn = rn + 1; row_out[rn] = u
        rn = rn + 1; row_out[rn] = pp
      end
      prev[j] = q
      if p then
        prev_alt[j] = p
      else
        prev_alt[j] = {n = 0}
      end
    elseif not p then
      prev[j] = prev_alt[j]
      prev_alt[j] = {n = 0}
    end
    still[j] = (kind == 0)
    if fp ~= nil and (kind == 2 or s ~= fp) then LS.miss = LS.miss + 1 end
    ::continue::
  end
  row_out._n = rn
  if active > active_max then active_max = active end
  active_sum = active_sum + active
  ticks_n = ticks_n + 1
end
BT.rec = function(t)
  if t < from then return end
  if t > to then BT.rec = nil return end
  if (t - from) %% %(every)d ~= 0 and t ~= to then return end
  local newu = {}
  local ln_str
  if DELTA == 1 then
    rec_delta(row, newu, t)
    local rn = row._n or 0
    ln_str = '{"t":' .. t .. ',"d":1,"l":[' .. table.concat(row, ",", 1, rn) .. '],"u":[' .. table.concat(newu, ",") .. ']}'
  else
    local full_row = {}
    for j, l in ipairs(lines) do
      if l.valid then
        local c = l.get_detailed_contents()
        if #c > 0 then
          full_row[#full_row + 1] = j
          full_row[#full_row + 1] = #c
          for _, it in ipairs(c) do
            local u = it.unique_id
            full_row[#full_row + 1] = u
            full_row[#full_row + 1] = floor(it.position * 256 + 0.5)
            if not seen[u] then
              seen[u] = true
              local nm = it.stack.name
              if not nidx[nm] then names[#names + 1] = nm nidx[nm] = #names end
              newu[#newu + 1] = u
              newu[#newu + 1] = nidx[nm]
              newu[#newu + 1] = it.stack.count
            end
          end
        end
      end
    end
    ln_str = '{"t":' .. t .. ',"l":[' .. table.concat(full_row, ",") .. '],"u":[' .. table.concat(newu, ",") .. ']}'
  end
  buf[#buf + 1] = ln_str
  buf_bytes = buf_bytes + #ln_str + 1
  if #buf >= %(flush)d or buf_bytes >= %(flush_bytes)d or t == to then
    helpers.write_file(name .. "_truth.jsonl", table.concat(buf, "\n") .. "\n", true)
    buf = {}
    buf_bytes = 0
  end
  if t == to then
    helpers.write_file(name .. "_truth.jsonl", helpers.table_to_json({done = t, names = names, active_max = active_max, active_avg = ticks_n > 0 and (active_sum / ticks_n) or 0, lean = LEAN, verify = VERIFY, reads = LS.reads, kept = LS.kept, chain = LS.chain, chains = #chains, verified = LS.verify, miss = LS.miss}) .. "\n", true)
  end
end
local wx0, wy0, fx0, fy0 = follow_box_now(BT.walk)
local active0 = #lines
if wx0 then
  active0 = 0
  for j = 1, #lines do
    local sp = span[j]
    if not (sp[3] < wx0 - fx0 or sp[1] > wx0 + fx0 or sp[4] < wy0 - fy0 or sp[2] > wy0 + fy0) then
      active0 = active0 + 1
    end
  end
  BT.active0 = active0
end
local extra = wx0 and (" (follow " .. (BT.walk.fx and string.format("%%.1fx%%.1f", fx0, fy0) or tostring(FOLLOW)) .. ", " .. active0 .. " active)") or ""
rcon.print("recording " .. #lines .. " lines" .. extra .. ", ticks " .. from .. " to " .. to .. (LEAN == 1 and (", lean (verify every " .. VERIFY .. ")") or ""))
"""


class _RecordTemplate(str):
    """RECORD_LUA % {...}: the keys left out take RECORD_DEFAULTS (lean 0 = the full read every tick as before), so
    older callers and scripts keep working."""

    def __mod__(self, kw):
        return str.__mod__(self, dict(RECORD_DEFAULTS, **kw))


# lean: 1 = (delta format only) a line whose item count is the same and whose two end items moved by one step is
# taken as moved by it without reading it (two get_item_position calls instead of get_detailed_contents), every line
# read whole every `verify` ticks all the same (staggered); 0 = every line read every tick (`--recorder-mode full`).
RECORD_DEFAULTS = {"lean": 0, "verify": 30, "flush_bytes": 65536}
LEAN_VERIFY = 30  # ticks between whole reads of a line in the lean recorder (--recorder-verify)
RECORD_LUA = _RecordTemplate(RECORD_LUA)


RECORD_LEAD = 120  # ticks from the recorder's set-up to its first recorded tick


def build_commands():
    return [sc(HELPERS_LUA), sc(SETUP_LUA), sc(BUILD_A_LUA), sc(BUILD_B_LUA), sc(BUILD_C_LUA), sc(BUILD_Z_LUA),
            sc(BUILD_E_LUA), sc(BUILD_R_LUA), sc(BUILD_H_LUA), sc(BUILD_I_LUA), sc(TICK_LUA)]  # E clears ground R stands on: E first (to move)


def record_command(station, ticks, name, view=None, delta=0, flush=30, follow=0.0, every=1, lean=0, verify=LEAN_VERIFY, flush_bytes=65536):
    """The recorder over the station's regions, cut to `view` (x0, y0, x1, y1: what the camera can show, with a
    margin) when given: recording every line of the whole track every tick slowed the game to about 27 UPS.
    delta=1: a tick lists only the lines that changed (a line whose items all moved by one step: `j, -1, step`), so
    standing and flowing lanes cost no text (tools/belt_truth_compare.read_truth rebuilds every tick exactly).
    follow > 0 (delta only, while the character walks, BT.walk): only the lines within `follow` tiles of the
    character along the walk are read each tick (the rest are written empty): what the camera can show of a long
    walk, at a fraction of the cost.
    lean=1 (delta only): lines whose count and end items say they moved by one step are not read (RECORD_DEFAULTS);
    every line is still read whole every `verify` ticks."""
    out = []
    for n in regions_of(station):
        x0, y0, x1, y1 = REGIONS[n][1]
        if view:
            x0, y0, x1, y1 = max(x0, view[0]), max(y0, view[1]), min(x1, view[2]), min(y1, view[3])
            if x0 > x1 or y0 > y1:
                continue
        out.append("{%g, %g, %g, %g}" % (x0, y0, x1, y1))
    rects = ", ".join(out)
    return sc(RECORD_LUA % {"rects": rects, "name": name, "ticks": int(ticks), "delta": delta, "flush": max(1, flush // every), "lead": RECORD_LEAD, "every": every,
                            "follow": follow, "lean": 1 if (lean and delta) else 0, "verify": max(1, int(verify)), "flush_bytes": max(1024, int(flush_bytes))})


TIGHT_WALK_RADIUS = (12.0, 8.0)  # lean 2D half-box (fx, fy) in tiles around the walking camera


def tight_follow_box(size, window="1920x1080", margin=2.0):
    """Lean 2D follow half-extents (fx, fy) in tiles around the walking camera."""
    w, h = (float(v) for v in window.split("x"))
    hw = size * w / h / 2.0
    hh = size / 2.0
    return (round(min(hw + margin, TIGHT_WALK_RADIUS[0]), 1),
            round(min(hh + margin, TIGHT_WALK_RADIUS[1]), 1))


def tight_walk_rect(at, walk, fx, fy):
    """Tight 2D corridor (x0, y0, x1, y1) along a walk (axis, a0, a1, ...) with (fx, fy) half-extents."""
    ax, a0, a1 = walk[0], float(walk[1]), float(walk[2])
    lo, hi = min(a0, a1), max(a0, a1)
    if ax == "y":
        return (at[0] - fx, lo - fy, at[0] + fx, hi + fy)
    return (lo - fx, at[1] - fy, hi + fx, at[1] + fy)


def walk_command(station, y, fx=None, fy=None):
    x0, x1, v = WALK[station]
    extra = (", fx = %g, fy = %g" % (fx, fy)) if (fx is not None and fy is not None) else ""
    return sc("BT.walk = {x0 = %g, x1 = %g, x = %g, y = %g, v = %g, dir = 1%s} rcon.print('walking')" % (x0, x1, x0, y, v / 60.0, extra))


def walk_save_command(axis, a0, a1, other, v=8.0, start=None, fx=None, fy=None):
    """--walk on a save: the character walks along x (axis "x", at y = other) or y (at x = other) between a0 and a1
    and back, v tiles a second (TICK_LUA's BT.walk; its x is the place along the axis), from `start` (where the
    character stands: the walk finds it within 6 tiles of its place; default a0)."""
    extra = (", fx = %g, fy = %g" % (fx, fy)) if (fx is not None and fy is not None) else ""
    return sc("BT.walk = {x0 = %g, x1 = %g, x = %g, y = %g, v = %g, dir = 1, ax = %s%s} rcon.print('walking')"
              % (a0, a1, a0 if start is None else min(max(start, min(a0, a1)), max(a0, a1)), other, v / 60.0,
                 '"y"' if axis == "y" else '"x"', extra))


def view_rect(at, size, walk=None, margin=(3.0, 2.0), aspect=16.0 / 9.0):
    """What the camera shows round `at` (size tiles top to bottom, the window's aspect) with a margin, widened along
    a walk (axis, a0, a1): x0, y0, x1, y1 (a fixture's region: the recorder cut to the view)."""
    hw, hh = size * aspect / 2.0 + margin[0], size / 2.0 + margin[1]
    x0, x1, y0, y1 = at[0] - hw, at[0] + hw, at[1] - hh, at[1] + hh
    if walk:
        ax, a0, a1 = walk
        if ax == "x":
            x0, x1 = min(a0, a1) - hw, max(a0, a1) + hw
        else:
            y0, y1 = min(a0, a1) - hh, max(a0, a1) + hh
    return (x0, y0, x1, y1)


# --- Sources and sinks other than loaders (predictive belt verification P0a): station D, drills dropping onto belts;
# station M, machines fed and emptied by inserters. Their own ground (y 56-100, cleared by BUILD_C_LUA), powered by an
# electric energy interface and substations; ore under the drills that never runs out in a run. Not in the default
# stations (`--stations D,M`, or with the others); gate "other".
REGIONS["drill-line"] = ("D", (-30, 64, 30, 68), "electric mining drills on iron ore (plain, 3 speed modules, 3 speed "
                         "modules 2) dropping from both sides onto an empty express belt (row 64) and from the south onto "
                         "a fast belt already carrying copper plates from a loader (row 68); a sink at each end")
REGIONS["machine-line"] = ("M", (-30, 80, 30, 95), "assembling machines 2 making copper cable, fed by fast inserters "
                           "from a full fast copper belt (row 80) and emptied by inserters onto a belt (row 86); electric "
                           "furnaces fed by fast inserters from a fast iron-ore belt (row 89), emptied onto a belt (row 95)")
STATIONS["D"] = (0.5, 66.5)
STATIONS["M"] = (0.5, 87.5)

BUILD_C_LUA = r"""
local s, f = BT.s, BT.f
BT.clear(-40, 61, 40, 100)
local ore = {}
for x = -33, 32 do for y = 58, 73 do ore[#ore + 1] = {x, y} end end
for _, p in ipairs(ore) do s.create_entity({name = "iron-ore", position = {p[1] + 0.5, p[2] + 0.5}, amount = 4000000000}) end
local function put(name, x, y, d, extra)
  local t = {name = name, position = {x, y}, direction = d, force = f}
  for k, v in pairs(extra or {}) do t[k] = v end
  return s.create_entity(t)
end
for _, r in ipairs({"copper-cable", "iron-plate"}) do f.recipes[r].enabled = true end
local eei = put("electric-energy-interface", -30, 76, 0)
eei.power_production = 1000000000
eei.electric_buffer_size = 1000000000
for _, y in ipairs({60, 74, 88}) do for _, x in ipairs({-36, -24, -8, 8, 24}) do put("substation", x, y, 0) end end
local xs = {}
for k = 0, 8 do xs[#xs + 1] = -2.5 - 3 * k xs[#xs + 1] = 3.5 + 3 * k end
local mods = {nil, "speed-module", "speed-module-2"}
local drills = {}
local function drill(x, y, d, k)
  local e = put("electric-mining-drill", x, y, d)
  local m = mods[k % 3 + 1]
  if m then e.get_module_inventory().insert({name = m, count = 3}) end
  drills[#drills + 1] = e
end
for k, x in ipairs(xs) do drill(x, 62.5, 8, k) drill(x, 66.5, 0, k + 1) drill(x, 70.5, 0, k + 2) end
BT.row("express-transport-belt", -30, 29, 64, nil)
BT.row("fast-transport-belt", -30, 29, 68, {"copper-plate"}, "loader")
BT.row("fast-transport-belt", -30, 29, 80, {"copper-plate"})
BT.row("fast-transport-belt", -30, 29, 86, nil)
BT.row("fast-transport-belt", -30, 29, 89, {"iron-ore"})
BT.row("fast-transport-belt", -30, 29, 95, nil)
local machines = {}
for k, x in ipairs(xs) do
  local a = put("assembling-machine-2", x, 83.5, 0)
  a.set_recipe("copper-cable")
  machines[#machines + 1] = a
  put("fast-inserter", x, 81.5, 0)
  put(k % 2 == 0 and "inserter" or "fast-inserter", x, 85.5, 0)
  machines[#machines + 1] = put("electric-furnace", x, 92.5, 0)
  put("fast-inserter", x, 90.5, 0)
  put(k % 2 == 0 and "inserter" or "fast-inserter", x, 94.5, 0)
end
BT.drills, BT.machines = drills, machines
local ins = s.find_entities_filtered({area = {{-31, 80}, {31, 96}}, type = "inserter"})
local i1 = ins[1]
rcon.print("station D/M built: " .. #drills .. " drills, " .. #machines .. " machines, " .. #ins .. " inserters; drill drop "
  .. string.format("%.2f,%.2f", drills[1].drop_position.x, drills[1].drop_position.y) .. " from " .. string.format("%.1f,%.1f", drills[1].position.x, drills[1].position.y)
  .. "; inserter at " .. string.format("%.1f,%.1f", i1.position.x, i1.position.y) .. " picks " .. string.format("%.2f,%.2f", i1.pickup_position.x, i1.pickup_position.y)
  .. " drops " .. string.format("%.2f,%.2f", i1.drop_position.x, i1.drop_position.y))
"""

# (After a few seconds: how many of station D/M's drills and machines work, a check the build is right.)
STATUS_C_LUA = r"""
local w, n, st, nm = 0, 0, {}, {}
for k, v in pairs(defines.entity_status) do nm[v] = k end
for _, e in ipairs(BT.drills or {}) do n = n + 1 if e.status == defines.entity_status.working then w = w + 1 else st[e.status] = (st[e.status] or 0) + 1 end end
for _, e in ipairs(BT.machines or {}) do n = n + 1 if e.status == defines.entity_status.working then w = w + 1 else st[e.status] = (st[e.status] or 0) + 1 end end
local o = {}
for k, v in pairs(st) do o[#o + 1] = (nm[k] or k) .. "=" .. v end
rcon.print("station D/M working " .. w .. "/" .. n .. " (others by status: " .. table.concat(o, " ") .. ")")
"""


def save_case_rect(at, size):
    """--save: one region round a point (the Zenith Test bus): x0, y0, x1, y1."""
    h = size / 2.0
    return (at[0] - h, at[1] - h, at[0] + h, at[1] + h)


# --- Station Z (the owner's video of items vanishing): a small closed yellow loop with a splitter on its top run and
# two T junctions, empty, the character at its bottom-right corner Z-dropping single circuits onto its bottom-right curve and right run
# through the CLIENT's own Z path (belt_truth_log.gd `zdrop`, player_input.gd _truth_drop: the bridge's `drop`, the
# flight and the simulation's stand-in, as the key's). Layout (x east, y south; the video's at about the owner's
# zoom): top row y 106 from x -6 to -1 east into a splitter at x 0 (tiles y 105-106) whose top input is one lone
# belt (-1,105); its top output (1,105) turns south and side-loads onto its bottom output (1,106) from the north;
# (2,106) turns south, x 2 runs down to y 109, the bottom row runs west to x -3, x -4 runs north from y 109 and
# side-loads onto the top row at (-4,106) from the south. Not in the default stations (`--stations Z`).
REGIONS["zdrop-loop"] = ("Z", (-7, 104, 3, 110), "a closed yellow loop (about 9 x 5) with a splitter on its top run, its top "
                         "output side-loading onto the bottom one and the loop's return side-loading onto the line into "
                         "the splitter; single circuits Z-dropped by the client's own Z path every ZDROP_EVERY s onto "
                         "its bottom-right curve and right run")
STATIONS["Z"] = (3.5, 110.5)
LONE = ("zdrop-loop",)  # regions of single, sparse items: gated on lone items vanishing (compare.LONE_GATE)
# (where the owner dropped in the video: the bottom-right curve (2,109), the cursor wandering over it; then the run
# above it)
ZDROP = {"Z": {"items": ("electronic-circuit", "advanced-circuit"),
               "at": ((2.5, 109.5), (2.3, 109.3), (2.7, 109.7), (2.6, 109.25), (2.35, 109.65), (2.5, 108.5)),
               "every": 1.2, "max": 40,
               "record_s": 45.0},
         # (v2-own-actions) Station F: the Z loop with the client's own Z drops on its top row and left run (out of the
         # character's reach) and F held through the client's own F path for `pick` seconds every `pick_every` s, the
         # character's pickup reach raised by `pick_bonus` tiles (1 + 1.5: the right run and the bottom-right curve);
         # what is measured: how many game ticks after the game's own put / take the client's drawing shows it
         # (belt_truth_actions.py), both against the client's game clock (each frame's "g").
         "F": {"items": ("electronic-circuit", "advanced-circuit"),
               "at": ((-3.5, 106.3), (-2.5, 106.7), (-5.5, 106.5), (-3.7, 108.5), (-1.5, 106.4)),
               "every": 1.0, "max": 44,
               "pick": 0.3, "pick_every": 2.5, "pick_bonus": 1.5,
               "record_s": 45.0}}
STATIONS["F"] = STATIONS["Z"]

BUILD_Z_LUA = r"""
local s, f = BT.s, BT.f
BT.clear(-12, 101, 12, 114)
local b = "transport-belt"
for x = -6, -1 do BT.belt(b, x, 106, 4) end
BT.belt(b, -1, 105, 4)
s.create_entity({name = "splitter", position = {0.5, 106}, direction = 4, force = f})
BT.belt(b, 1, 105, 8)
BT.belt(b, 1, 106, 4)
for y = 106, 108 do BT.belt(b, 2, y, 8) end
BT.belt(b, 2, 109, 12)
for x = 1, -3, -1 do BT.belt(b, x, 109, 12) end
for y = 109, 107, -1 do BT.belt(b, -4, y, 0) end
local n = #s.find_entities_filtered({area = {{-7, 104}, {3, 110}}, type = {"transport-belt", "splitter"}})
rcon.print("station Z built: " .. n .. " belts and splitters")
"""


# --- Station R (v2-rebuild-frame, the owner's video of a reroute): a packed, standing yellow line shaped as a U, the
# belts the owner mines and places (curves, an underground pair) set by `--toggle "<t>:rcon:<name>=<lua>"` (REROUTE
# below, in the order of the video). Layout (x east, y south): top row y 118 east from x -12 to 7, (8,118) south (a
# curve), x 8 down to y 121, (8,122) west (a curve), bottom row y 122 west to x -12, a dead end there; filled full once,
# so the whole line stands until a change gives it room. Not in the default stations (`--stations R`).
REGIONS["reroute-line"] = ("R", (-14, 117, 10, 124), "a packed, standing yellow U (two 20-tile rows, two curves, a dead "
                           "end) where belts are mined and placed live: curves, an underground pair (REROUTE)")
STATIONS["R"] = (-2.5, 120.5)
BUILD_R_LUA = r"""
local s, f = BT.s, BT.f
BT.clear(-20, 115, 14, 127)
local b = "transport-belt"
local list = {}
for x = -12, 7 do list[#list + 1] = BT.belt(b, x, 118, 4) end
for y = 118, 121 do list[#list + 1] = BT.belt(b, 8, y, 8) end
for x = 8, -12, -1 do list[#list + 1] = BT.belt(b, x, 122, 12) end
BT.fill(list, {"iron-plate"}, 1)
rcon.print("station R built: " .. #list .. " belts")
"""
# The video's changes, as `--toggle` rcon lines (seconds into the station): a belt mined on the top row and placed
# again, the dead end's last belt turned north with two more north of it (a new curve: the line runs into them), an underground pair on the bottom row.
REROUTE = (
    (3, "mine", "local e=BT.s.find_entities_filtered{position={0.5,118.5},type='transport-belt'}[1] "
                "if e then e.destroy{raise_destroy=true} end rcon.print('mined')"),
    (5, "build", "local e=BT.s.create_entity{name='transport-belt',position={0.5,118.5},direction=4,force=BT.f,"
                 "raise_built=true} rcon.print(e and 'built' or 'no')"),
    (7, "curve", "local e=BT.s.find_entities_filtered{position={-11.5,122.5},type='transport-belt'}[1] "
                 "if e then e.destroy{raise_destroy=true} end local n=0 for y=122,120,-1 do if BT.s.create_entity{"
                 "name='transport-belt',position={-11.5,y+0.5},direction=0,force=BT.f,raise_built=true} then n=n+1 end "
                 "end rcon.print('curve '..n)"),
    (9, "under", "for _,x in ipairs({2,3,4}) do local e=BT.s.find_entities_filtered{position={x+0.5,122.5},"
                 "type='transport-belt'}[1] if e then e.destroy{raise_destroy=true} end end "
                 "local a=BT.s.create_entity{name='underground-belt',position={4.5,122.5},direction=12,type='input',"
                 "force=BT.f,raise_built=true} local c=BT.s.create_entity{name='underground-belt',position={2.5,122.5},"
                 "direction=12,type='output',force=BT.f,raise_built=true} rcon.print('under '..tostring(a~=nil)..tostring(c~=nil))"),
    # (v2-underground-relay) a top-row belt turned with R, as the client's R does (puppet.rotate: rotate, then the
    # bridge's tracker.rotated), in the bridge's own Lua state; then turned back
    (11, "rotate", "__factorio-3d-bridge__ local n=0 for _,s in pairs(game.surfaces) do for _,e in pairs(s.find_entities_filtered{position={-4.5,118.5},type='transport-belt'}) do e.rotate{} package.loaded['__factorio-3d-bridge__/scripts/tracker.lua'].rotated(e) n=n+1 end end rcon.print('rotated '..n)"),
    (13, "unrotate", "__factorio-3d-bridge__ local n=0 for _,s in pairs(game.surfaces) do for _,e in pairs(s.find_entities_filtered{position={-4.5,118.5},type='transport-belt'}) do e.rotate{reverse=true} package.loaded['__factorio-3d-bridge__/scripts/tracker.lua'].rotated(e) n=n+1 end end rcon.print('unrotated '..n)"),
)


def reroute_toggles():
    """belt_truth.py `--toggle` values for station R's changes."""
    return ['%g:rcon:%s=%s' % (t, n, lua) for t, n, lua in REROUTE]


# --- Station H (inserter picks, fix/inserter-pick-one): hands taking from belts as they fill. Three rows on their own
# ground: an express belt fed packed with stacks of 4 iron plates at its back (y 140), basic inserters picking from it
# (hands of 4 with the station's bonus: one stack a pick) into deleting chests; the same with bulk inserters (y 146:
# hands of 12, three stacks a pick each, picked on consecutive ticks); an express belt of single copper plates from a
# loader (y 150) with fast inserters (hands of 4: four single items a fill). The capacity bonuses are set only while
# station H records (STATION_LUA) so the other stations' inserters keep their hands of 1. Not in the default stations
# (`--stations H`). The bridge's per-tick hand trace (/f3d-ih trace) runs over the station's recording and is kept
# beside the truth (`f3d-ih-trace.jsonl`), for tools/inserter_check.py --picks.
REGIONS["hand-takes"] = ("H", (-17, 139, 16, 152), "stacked express belts (stacks of 4) with basic inserters (hands of 4) "
                         "and bulk inserters (hands of 12) taking from them, and single items with fast inserters (hands "
                         "of 4), into deleting chests")
STATIONS["H"] = (0.5, 144.5)
HAND_X = (-9, -5, -1, 3, 7)

BUILD_H_LUA = r"""
local s, f = BT.s, BT.f
BT.clear(-20, 135, 20, 155)
BT.row("express-transport-belt", -16, 15, 140, nil)
BT.feed_at(-15.5, 140.5, {"iron-plate"}, 4)
BT.row("express-transport-belt", -16, 15, 146, nil)
BT.feed_at(-15.5, 146.5, {"iron-plate"}, 4)
BT.row("express-transport-belt", -16, 15, 150, {"copper-plate"})
local eei = s.create_entity({name = "electric-energy-interface", position = {-17, 144}, force = f})
eei.power_production = 1000000000
eei.electric_buffer_size = 1000000000
for _, x in ipairs({-13, -3, 9}) do s.create_entity({name = "substation", position = {x, 144}, force = f}) end
local n = 0
for _, x in ipairs({%(xs)s}) do
  for _, r in ipairs({{"inserter", 141}, {"bulk-inserter", 147}, {"fast-inserter", 151}}) do
    s.create_entity({name = r[1], position = {x + 0.5, r[2] + 0.5}, direction = 0, force = f})
    BT.chest(x + 0.5, r[2] + 1.5, nil, true)
    n = n + 1
  end
end
rcon.print("station H built: " .. n .. " inserters")
""" % {"xs": ", ".join(str(x) for x in HAND_X)}

# Lua run as a station starts recording and after it ends (station H: the hands' capacity bonuses, as task lt-v2hand's
# scene: inserter 1 + 3 = 4, bulk 2 + 10 = 12).
STATION_LUA = {
    "H": ("local f = game.forces.player f.inserter_stack_size_bonus = 3 f.bulk_inserter_capacity_bonus = 10 "
          "rcon.print('hand bonuses set')",
          "local f = game.forces.player f.inserter_stack_size_bonus = 0 f.bulk_inserter_capacity_bonus = 0 "
          "rcon.print('hand bonuses back')"),
}
# Stations whose recording also runs the bridge's hand trace (/f3d-ih trace <ticks> <radius>).
HAND_TRACE = {"H": 14}
# --- Station E (task lt-v2edge, edge flow): full lanes whose consumer stands far outside the client's simulated square,
# taking in short bursts (a sink loader let run a few ticks then stopped, as an inserter's pickups or a machine's
# takes), so the lanes leading out of the square move 2-4 ticks at a time on ticks the client can't see. What is in view
# is the stand-and-go of the queue behind them. Its own ground east to x 160, south of station H (y 166..178); not in the default stations
# (`--stations E`).
REGIONS["edge-out"] = ("E", (-30, 170, 30, 174), "full lanes running east out of the simulated square to sinks that take "
                       "in short bursts: express iron to a sink at x 151 let run 3 ticks in 47, fast copper to a sink at "
                       "x 101 let run 2 ticks in 31")
STATIONS["E"] = (0.5, 171.5)

BUILD_E_LUA = r"""
local s = BT.s
s.request_to_generate_chunks({64, 172}, 4)
s.force_generate_chunk_requests()
BT.clear(-40, 166, 160, 178)
BT.row("express-transport-belt", -30, 150, 170, {"iron-plate"})
BT.row("fast-transport-belt", -30, 100, 173, {"copper-plate"})
BT.pulse = BT.pulse or {}
local a = s.find_entities_filtered({position = {152, 170.5}, type = "loader"})[1]
local b = s.find_entities_filtered({position = {102, 173.5}, type = "loader"})[1]
BT.pulse[#BT.pulse + 1] = {a, 3, 47, 0}
BT.pulse[#BT.pulse + 1] = {b, 2, 31, 0}
rcon.print("station E built: " .. (a and "sink 151" or "NO sink 151") .. ", " .. (b and "sink 101" or "NO sink 101"))
"""

# --- Station I (owner's report: an inserter putting onto a belt right where another one picks up bugs the lane). Three
# rows, each cut into two belts: on the left ("put-pick-*") every pair puts and picks on the same tile; on the right
# ("put-apart-*", the control) the pick is 3 tiles further on. Both use the same lane: a hand puts on the belt's far
# lane, which is the near lane of the inserter across from it. Rows: nothing else on the belt; a full moving belt; a
# full standing queue (no sink), where a pick's gap is filled by the put. Each belt has a pair of fast inserters and one
# with a basic inserter putting. Not in the default stations (`--stations I`).
for _row, _y, _what in (("empty", 187, "a fast belt with nothing else on it"), ("full", 192, "a full moving express belt"),
                        ("queue", 197, "a full standing fast belt (no sink)")):
    REGIONS["put-pick-" + _row] = ("I", (-16, _y - 1, -4, _y + 2), _what + ": inserters put and pick on the same tile")
    REGIONS["put-apart-" + _row] = ("I", (3, _y - 1, 15, _y + 2), _what + ": the pick 3 tiles after the put (control)")
STATIONS["I"] = (0.5, 192.5)

BUILD_I_LUA = r"""
local s, f = BT.s, BT.f
s.request_to_generate_chunks({0, 192}, 2)
s.force_generate_chunk_requests()
BT.clear(-24, 180, 24, 205)
local eei = s.create_entity({name = "electric-energy-interface", position = {0, 184}, force = f})
eei.power_production = 1000000000
eei.electric_buffer_size = 1000000000
for _, y in ipairs({184, 201}) do for _, x in ipairs({-8, 8}) do s.create_entity({name = "substation", position = {x, y}, force = f}) end end
local n = 0
local function pair(put, xa, xb, y)
  BT.chest(xa + 0.5, y - 1.5, {"iron-plate"}, false)
  s.create_entity({name = put, position = {xa + 0.5, y - 0.5}, direction = 0, force = f})
  s.create_entity({name = "fast-inserter", position = {xb + 0.5, y + 1.5}, direction = 0, force = f})
  BT.chest(xb + 0.5, y + 2.5, nil, true)
  n = n + 2
end
for _, r in ipairs({{187, "fast-transport-belt", false, false}, {192, "express-transport-belt", true, false}, {197, "fast-transport-belt", true, true}}) do
  local y, belt = r[1], r[2]
  local items = r[3] and {"iron-plate"} or nil
  BT.row(belt, -15, -5, y, items, nil, r[4])
  BT.row(belt, 4, 14, y, items, nil, r[4])
  pair("fast-inserter", -13, -13, y)
  pair("inserter", -8, -8, y)
  pair("fast-inserter", 5, 8, y)
  pair("inserter", 10, 13, y)
end
rcon.print("station I built: " .. n .. " inserters")
"""
