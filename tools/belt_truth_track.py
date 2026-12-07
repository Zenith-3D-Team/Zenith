"""The belt truth test's built track and the game's recorder (tools/belt_truth.py run).

The track: on a fresh map (lab tiles, peaceful, no enemies near), named regions fed by infinity chests through
loaders (sinks the same way, the chest removing what it gets), so every lane is deterministic and nothing but
the belts' own rules touch them. Two camera stations; each region lies in one station's view.

The recorder: for a station's regions, every tick for N ticks, every item on every transport line of every
belt, underground and splitter inside the rectangles (LuaTransportLine.get_detailed_contents: unique id, place
along the line, stack size, item), written under the scratch server's script-output. Published Lua API only.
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
  local sg = BT.stop_go[1]
  if sg and sg.valid and ev.tick % 300 == 0 then
    local on = (ev.tick / 300) % 2 == 0
    if not pcall(function() sg.active = on end) then pcall(function() sg.disabled_by_script = not on end) end
  end
  local w = BT.walk
  if w then
    if not (w.char and w.char.valid) then
      w.char = BT.s.find_entities_filtered({type = "character", position = {w.x, w.y}, radius = 6, limit = 1})[1]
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
local span = {}
local types = {"transport-belt", "underground-belt", "splitter"}
for r, R in ipairs(rects) do
  for _, e in pairs(s.find_entities_filtered({area = {{R[1], R[2]}, {R[3] + 1, R[4] + 1}}, type = types})) do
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
helpers.write_file(name .. "_lanes.json", helpers.table_to_json({lines = meta, outs = outs, from = from, to = to}), false)
helpers.write_file(name .. "_truth.jsonl", "", false)
local names, nidx = {}, {}
local seen = {}
local buf = {}
local DELTA = %(delta)d
local prev, EMPTY = {}, {}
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
local function rec_delta(row, newu)
  local wx, wy, fx, fy = follow_box_now(BT.walk)
  local active = 0
  for j, l in ipairs(lines) do
    local c = EMPTY
    local sp = span[j]
    if wx and (sp[3] < wx - fx or sp[1] > wx + fx or sp[4] < wy - fy or sp[2] > wy + fy) then
      c = EMPTY
    elseif l.valid then
      active = active + 1
      c = l.get_detailed_contents()
    end
    local n = #c
    local p = prev[j]
    local kind, s = 0, 0
    if (p and p.n or 0) ~= n then kind = 2
    elseif n > 0 then
      if p[1] ~= c[1].unique_id then kind = 2 else
        s = math.floor(c[1].position * 256 + 0.5) - p[2]
        for k = 2, n do
          local it = c[k]
          if p[2 * k - 1] ~= it.unique_id or math.floor(it.position * 256 + 0.5) - p[2 * k] ~= s then kind = 2 break end
        end
        if kind == 0 and s ~= 0 then kind = 1 end
      end
    end
    if kind == 1 then
      row[#row + 1] = j
      row[#row + 1] = -1
      row[#row + 1] = s
      for k = 2, 2 * n, 2 do p[k] = p[k] + s end
    elseif kind == 2 then
      local q = {n = n}
      row[#row + 1] = j
      row[#row + 1] = n
      for k, it in ipairs(c) do
        local u = new_uid(it, newu)
        local pp = math.floor(it.position * 256 + 0.5)
        q[2 * k - 1] = u
        q[2 * k] = pp
        row[#row + 1] = u
        row[#row + 1] = pp
      end
      prev[j] = q
    end
  end
  if active > active_max then active_max = active end
  active_sum = active_sum + active
  ticks_n = ticks_n + 1
end
BT.rec = function(t)
  if t < from then return end
  if t > to then BT.rec = nil return end
  if (t - from) %% %(every)d ~= 0 and t ~= to then return end
  local row, newu = {}, {}
  if DELTA == 1 then rec_delta(row, newu) else
  for j, l in ipairs(lines) do
    if l.valid then
      local c = l.get_detailed_contents()
      if #c > 0 then
        row[#row + 1] = j
        row[#row + 1] = #c
        for _, it in ipairs(c) do
          local u = it.unique_id
          row[#row + 1] = u
          row[#row + 1] = math.floor(it.position * 256 + 0.5)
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
  end
  buf[#buf + 1] = '{"t":' .. t .. (DELTA == 1 and ',"d":1' or '') .. ',"l":[' .. table.concat(row, ",") .. '],"u":[' .. table.concat(newu, ",") .. ']}'
  if #buf >= %(flush)d or t == to then
    helpers.write_file(name .. "_truth.jsonl", table.concat(buf, "\n") .. "\n", true)
    buf = {}
  end
  if t == to then
    helpers.write_file(name .. "_truth.jsonl", helpers.table_to_json({done = t, names = names, active_max = active_max, active_avg = ticks_n > 0 and (active_sum / ticks_n) or 0}) .. "\n", true)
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
rcon.print("recording " .. #lines .. " lines" .. extra .. ", ticks " .. from .. " to " .. to)
"""


RECORD_LEAD = 120  # ticks from the recorder's set-up to its first recorded tick


def build_commands():
    return [sc(HELPERS_LUA), sc(SETUP_LUA), sc(BUILD_A_LUA), sc(BUILD_B_LUA), sc(BUILD_C_LUA), sc(BUILD_Z_LUA), sc(TICK_LUA)]


def record_command(station, ticks, name, view=None, delta=0, flush=30, follow=0.0, every=1):
    """The recorder over the station's regions, cut to `view` (x0, y0, x1, y1: what the camera can show, with a
    margin) when given: recording every line of the whole track every tick slowed the game to about 27 UPS.
    delta=1: a tick lists only the lines that changed (a line whose items all moved by one step: `j, -1, step`), so
    standing and flowing lanes cost no text (tools/belt_truth_compare.read_truth rebuilds every tick exactly).
    follow > 0 (delta only, while the character walks, BT.walk): only the lines within `follow` tiles of the
    character along the walk are read each tick (the rest are written empty): what the camera can show of a long
    walk, at a fraction of the cost."""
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
                            "follow": follow})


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
BT.clear(-40, 56, 40, 100)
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
               "record_s": 45.0}}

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
