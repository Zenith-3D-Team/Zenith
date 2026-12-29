-- What the planners and the copy tool do over an area, and the undoing of it: at once when it is small, else a slice at a
-- time under the work budget (budget.lua) from on_tick.
--
-- A drag in the world is a few hundred tiles a side at most; on the map (map_planner.gd) it can be a whole forest or the
-- whole base. Marking reads every entity up to three times (what was marked before, the game's event for each new mark,
-- what changed, for undo), so an area of more than AT_ONCE tiles is done chunk by chunk, a crowded chunk in quarters.
-- storage.f3d.area_jobs holds what still runs, oldest first; each is one undo entry, told to the client as it is taken
-- on and again, with its count, when it is done (`hist` with `again`). Undoing it while it runs stops it. What comes
-- after it over the same ground of the same surface waits for it; jobs that don't meet take turns, a slice each. A client
-- that leaves takes its jobs along (M.reset).
--
-- Only what the force sees now is marked, upgraded or copied: Factorio's planners skip the fog of war (changelog 1.1.15:
-- "Deconstruction planner, blueprint creation and related actions are still limited by the fog of war"; skip_fog_of_war
-- on both planners in its data). What is in view is map.lua's M.in_view. For copying there is only that changelog line, no
-- field in the data: see "Copying and the fog" below. Blueprints and ghosts only need charted land (map.lua
-- check_charted). The game's own
-- skip_fog_of_war can't be used: on a server without players nothing counts as visible, whatever the radars see.
-- /f3d-perf area_slices off: every area in one tick, as before.

local budget = require("scripts.budget")
local depleted = require("scripts.depleted_drills")
local history = require("scripts.history")
local map = require("scripts.map")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local puppet = require("scripts.puppet")
local tracker = require("scripts.tracker")

local M = {}

local CHUNK = 32
-- Tiles an area may have and still be done in one tick: a screenful or less.
M.AT_ONCE = 64 * 64
-- Chunks looked at before a big area is taken on, to refuse one nobody sees at once; and the most a small one may lie in
-- (one may be a strip a million tiles long and next to nothing wide).
local LOOK = 256
local FEW_CHUNKS = 25
-- Jobs at the same time, and parts of one that undo remembers (each is a reference in the save).
local MAX_JOBS = 16
M.MAX_PARTS = 50000
-- Settings strings kept for undo, for a whole job (history.lua keeps as many for a small area).
local MAX_STRINGS = 64
-- An undo or redo of more parts than this is done this many a slice (one blueprint of a drag placed again always whole).
M.REVERSE_AT_ONCE = 300
local REVERSE_SLICE = 100
-- Entities in a slice before it is done in quarters, down to SMALLEST tiles a side: 600 trees read, marked and compared
-- in one go are an estimated 10 to 20 ms.
local CROWD = 150
local SMALLEST = 8
local SHARE = 0.5
-- Units: what a slice is taken to cost before it is looked at, its handful of engine calls whatever stands there, and
-- (budget.lua: an entity read is one) the tiles, one by one in Lua where the game can't pick out those that can be taken up.
local GUESS = 4
local PRICE_SLICE = 4
local PRICE_TILES = CHUNK * CHUNK / budget.TILES_PER_UNIT
local TILES_PER_UNIT = 8

local function jobs()
  local s = storage.f3d
  s.area_jobs = s.area_jobs or {}
  return s.area_jobs
end

local function first_chunk(v)
  return math.floor(v / CHUNK)
end

-- The last chunk of what begins at `a` and ends at `b` (ending on a chunk's edge it stays before it).
local function last_chunk(a, b)
  return math.max(first_chunk(a), math.ceil(b / CHUNK) - 1)
end

local function chunks_in(area)
  return (last_chunk(area[1][1], area[2][1]) - first_chunk(area[1][1]) + 1)
    * (last_chunk(area[1][2], area[2][2]) - first_chunk(area[1][2]) + 1)
end

-- What the force sees of the area: "all", "some", "none", or "dark" where nothing of it is even charted; "some" for one
-- with more chunks than `limit`, once they told nothing else.
local function look(surface, force, area, limit)
  local seen, unseen, known, n = false, false, false, 0
  for cy = first_chunk(area[1][2]), last_chunk(area[1][2], area[2][2]) do
    for cx = first_chunk(area[1][1]), last_chunk(area[1][1], area[2][1]) do
      if map.in_view(surface, cx, cy) then
        seen = true
      else
        unseen = true
        known = known or map.chunk_charted(surface, force, cx, cy)
      end
      n = n + 1
      if (seen and unseen) or n >= limit then
        return (seen and unseen or n < chunks_in(area)) and "some" or (seen and "all" or (known and "none" or "dark"))
      end
    end
  end
  return seen and "all" or (known and "none" or "dark")
end

-- Whether an area is small enough for one tick (/f3d-perf area_slices off: all are).
function M.small(area)
  return not perf.on("area_slices")
    or (area[2][1] - area[1][1]) * (area[2][2] - area[1][2]) <= M.AT_ONCE and chunks_in(area) <= FEW_CHUNKS
end

-- Nothing of the area was in sight, in Factorio's words.
local function say_unseen(charted)
  if charted then
    puppet.refuse("Cannot build in fog of war.", { "cant-build-reason.covered-by-fog-of-war" })
  else
    puppet.refuse("Cannot build in an uncharted area", { "cant-build-reason.uncharted-area" })
  end
end

-- Marks the area for deconstruction (`cancel`: unmarks it) with the planner in `stack`, or without one everything of the
-- force and trees and rocks, as Factorio's shortcut. `super`: Ctrl+Shift, tiles and what lies under them too.
function M.mark(surface, force, area, stack, cancel, super)
  local ok, trees_only = pcall(function() return stack and stack.trees_and_rocks_only end)
  if stack and depleted.on(stack) and not (ok and trees_only) then
    for _, e in pairs(depleted.drills(stack, surface, area, force)) do
      if cancel then
        e.cancel_deconstruction(force)
      else
        e.order_deconstruction(force)
      end
    end
    return
  end
  local spec = { force = force, area = area }
  if stack then
    spec.surface = surface
  end
  if cancel then
    (stack or surface).cancel_deconstruct_area(spec)
  else
    if super then
      spec.super_forced = true
    end
    tracker.deconstructing(surface, area, force, function()
      (stack or surface).deconstruct_area(spec)
    end)
  end
end

---------------------------------------------------------------------------------------------
-- Slices

-- Whether the entity is this slice's: its middle is in it, or its middle lies outside the whole area (or in the dark)
-- and no other slice had it. Each is taken once, however many slices it reaches into. `e`: the entity, or nil when it is
-- known to reach into the slice.
local function mine(job, surface, area, p, e)
  local x1, y1, x2, y2 = area[1][1], area[1][2], area[2][1], area[2][2]
  if p.x >= x1 and p.y >= y1 and (p.x < x2 or (p.x == x2 and x2 == job.x2)) and (p.y < y2 or (p.y == y2 and y2 == job.y2)) then
    return true
  end
  if (p.x >= job.x1 and p.x <= job.x2 and p.y >= job.y1 and p.y <= job.y2) or not map.in_view(surface, first_chunk(p.x), first_chunk(p.y)) then
    return false
  end
  local box = e and e.selection_box
  if box and (box.left_top.x >= x2 or box.right_bottom.x <= x1 or box.left_top.y >= y2 or box.right_bottom.y <= y1) then
    return false
  end
  local key = p.x .. "," .. p.y
  if job.edge[key] then
    return false
  end
  job.edge[key] = true
  return true
end

-- What changed joins the job's undo entry. Of trees and rocks only the mark is remembered: what the robots took is not
-- put back, as in Factorio.
local function remember(job, changed, tiles)
  local entry = job.entry
  local rich = entry.rich
  for _, rec in ipairs(changed) do
    if #entry.list + #entry.tiles >= M.MAX_PARTS then
      job.cut = true
      break
    end
    if rec.bp then
      job.strings = job.strings + 1
    end
    if not rich then
      -- (/f3d-perf undo_planners_rich off: the marks alone, as history.lua M.marks keeps them.)
      if not rec.is_ghost then
        entry.list[#entry.list + 1] = { e = rec.e, target = job.kind == "upgrade" and rec.to or nil, nm = rec.nm }
      end
    elseif job.kind == "upgrade" or rec.is_ghost or rec.force_owned then
      entry.list[#entry.list + 1] = rec
    else
      entry.list[#entry.list + 1] = { e = rec.e, nm = rec.nm }
    end
  end
  for _, rec in ipairs(rich and tiles or {}) do
    if #entry.list + #entry.tiles >= M.MAX_PARTS then
      job.cut = true
      break
    end
    entry.tiles[#entry.tiles + 1] = rec
  end
end

-- Whether the planner takes no tiles at all (none are read then).
local function takes_no_tiles(stack)
  return stack ~= nil and stack.tile_selection_mode == defines.deconstruction_item.tile_selection_mode.never
end

local function decon_slice(job, surface, force, area, n)
  local strings = math.max(0, MAX_STRINGS - job.strings)
  local owner = { force = force }
  local stack = job.stack[1]
  local before = history.decon_snapshot(owner, surface, area, job.cancel, strings, takes_no_tiles(stack))
  M.mark(surface, force, area, stack, job.cancel, job.super)
  local changed, tiles = history.decon_changes(owner, surface, before, job.cancel, strings)
  if job.tiles_after then
    -- (A mark that was there before counts where the planner takes such a thing at all.)
    local found = #changed > 0
    for _, snap in ipairs(not found and not job.cancel and before.ents or {}) do
      found = found or not snap.e.valid or (snap.was_marked and depleted.takes(stack, snap.name))
    end
    job.tiles_after = not found
  end
  remember(job, changed, tiles)
  local size = (area[2][1] - area[1][1]) * (area[2][2] - area[1][2]) / (CHUNK * CHUNK)
  return PRICE_SLICE + n + math.floor(#before.tiles / TILES_PER_UNIT) + (before.by_hand and math.ceil(PRICE_TILES * size) or 0)
end

-- Each entity by itself, at its middle: over the slice's area one that reaches into two slices would be upgraded twice
-- (a ghost at once: an assembling machine 1 to 3).
local function upgrade_slice(job, surface, force, area, n)
  local stack = job.stack[1]
  local owner = { force = force }
  if job.cancel then
    local before = history.upgrade_snapshot(surface, area)
    surface.cancel_upgrade_area({ force = force, area = area, item = stack })
    remember(job, history.upgrade_changes(owner, surface, before, true), {})
    return PRICE_SLICE + n
  end
  -- (Half a tile more: the planners take what the selection box touches, a search goes by the collision box.)
  local wide = { { area[1][1] - 0.5, area[1][2] - 0.5 }, { area[2][1] + 0.5, area[2][2] + 0.5 } }
  local list = {}
  for _, e in ipairs(surface.find_entities_filtered({ area = wide, force = force })) do
    if e.valid and mine(job, surface, area, e.position, e) then
      list[#list + 1] = e
    end
  end
  local before = history.upgrade_snapshot(surface, nil, list)
  local done = {}
  for _, snap in ipairs(before) do
    local p = snap.position
    local key = p.x .. "," .. p.y
    if not done[key] then
      done[key] = true
      surface.upgrade_area({ force = force, area = { { p.x, p.y }, { p.x, p.y } }, item = stack })
    end
  end
  remember(job, history.upgrade_changes(owner, surface, before, false), {})
  return PRICE_SLICE + n + #list
end

-- The clipboard's rows for the client, from a blueprint of the slice alone (ui_actions.lua sets M.copy).
local function copy_slice(job, surface, force, area, n)
  M.copy.slice(job, surface, force, area, function(p) return mine(job, surface, area, p, nil) end)
  return PRICE_SLICE + n
end

local SLICE = { decon = decon_slice, upgrade = upgrade_slice, copy = copy_slice }

-- The job's next slice; its price in units. Moved on before the work: a slice that fails is passed over, not tried again
-- every tick (barrier.lua reports it).
local function step(job, surface, force)
  local area = table.remove(job.todo)
  if not area then
    local cx, cy = job.cx, job.cy
    job.cx = cx + 1
    if job.cx > last_chunk(job.x1, job.x2) then
      job.cx, job.cy = first_chunk(job.x1), cy + 1
    end
    if not map.in_view(surface, cx, cy) then
      job.charted = job.charted or map.chunk_charted(surface, force, cx, cy)
      -- Copying and the fog: a copy leaves out what is not in view (job.hidden, ui_actions.lua drop_hidden, MAX_HIDDEN). If
      -- Factorio's turns out to copy there, those go, and copies walk the chunks as if all were in view.
      if job.kind == "copy" and not job.hidden and surface.count_entities_filtered({ force = force, limit = 1,
          area = { { cx * CHUNK, cy * CHUNK }, { cx * CHUNK + CHUNK, cy * CHUNK + CHUNK } } }) > 0 then
        job.hidden = true
      end
      return 1
    end
    job.seen = true
    local x, y = cx * CHUNK, cy * CHUNK
    area = { { math.max(x, job.x1), math.max(y, job.y1) }, { math.min(x + CHUNK, job.x2), math.min(y + CHUNK, job.y2) } }
  end
  local x1, y1, x2, y2 = area[1][1], area[1][2], area[2][1], area[2][2]
  local n = surface.count_entities_filtered({ area = area })
  if n > CROWD and math.max(x2 - x1, y2 - y1) > SMALLEST then
    local mx, my = math.floor((x1 + x2) / 2), math.floor((y1 + y2) / 2)
    for _, q in ipairs({ { { mx, my }, { x2, y2 } }, { { x1, my }, { mx, y2 } }, { { mx, y1 }, { x2, my } }, { { x1, y1 }, { mx, my } } }) do
      if q[2][1] > q[1][1] and q[2][2] > q[1][2] then
        job.todo[#job.todo + 1] = q
      end
    end
    return 1
  end
  return SLICE[job.kind](job, surface, force, area, n)
end

-- Whether every slice is done. A drag of the "normal" tile mode that found nothing but ground goes round once more,
-- for the tiles.
local function over(job)
  if #job.todo > 0 or job.cy <= last_chunk(job.y1, job.y2) then
    return false
  end
  if job.tiles_after and job.seen then
    job.tiles_after = false
    job.stack[1].tile_selection_mode = defines.deconstruction_item.tile_selection_mode.only
    job.cx, job.cy = first_chunk(job.x1), first_chunk(job.y1)
    return false
  end
  return true
end

---------------------------------------------------------------------------------------------
-- Jobs

local function let_go(job)
  if job.stack and job.stack.valid then
    depleted.forget(job.stack[1])
    job.stack.destroy()
  end
  job.stack = nil
end

-- Everything of the job is done: its undo entry told, or why nothing was. `at`: its place in the list, for what follows
-- from it (a cut's marks). The planner goes whatever happens: an error is passed on after it.
local function finish(job, surface, force, at)
  local ok, err = true, nil
  if job.kind == "copy" then
    ok, err = pcall(M.copy.finish, job, surface, force, at)
    if not ok then
      job.send = nil
      pcall(M.copy.failed, job)
    end
  end
  let_go(job)
  if not job.seen then
    say_unseen(job.charted)
  end
  if job.h then
    history.settle(job.h)
  elseif job.entry and #job.entry.list + #job.entry.tiles > 0 then
    history.record(job.entry)
  end
  if job.cut then
    puppet.message("That was a lot: only the first " .. M.MAX_PARTS .. " can be undone")
  end
  if not ok then
    error(err, 0)
  end
end

-- The planner as it is now (its slot may hold something else by the next tick), or a new one.
local function own_planner(job, opts)
  local own = game.create_inventory(1)
  job.stack = own
  if job.kind == "copy" then
    return
  end
  local copy = own[1]
  if opts.stack then
    copy.set_stack(opts.stack)
    depleted.copied(opts.stack, copy)
  else
    copy.set_stack({ name = "deconstruction-planner", count = 1 })
  end
  if job.kind ~= "decon" then
    return
  end
  -- "Normal" tile selection takes tiles only where the drag holds nothing else. A chunk can't know that of the whole
  -- drag: the first round takes no tiles, and a second one only tiles, if the first found nothing. Ctrl+Shift takes
  -- everything, tiles too.
  local modes = defines.deconstruction_item.tile_selection_mode
  if copy.tile_selection_mode == modes.normal then
    job.tiles_after = not job.super and not copy.trees_and_rocks_only and not depleted.on(copy)
    copy.tile_selection_mode = job.super and modes.always or modes.never
  end
end

local function new_entry(kind, surface, force, area, opts)
  return { what = (opts.cancel and "cancel " or "") .. (kind == "decon" and "deconstruction" or "upgrade"),
    force = force.name, upgrade = kind == "upgrade", cancel = opts.cancel or false,
    rich = perf.on("undo_planners_rich") or nil, list = {}, tiles = {},
    ground = { si = surface.index, x1 = area[1][1], y1 = area[1][2], x2 = area[2][1], y2 = area[2][2] } }
end

local function new_job(kind, surface, force, area, opts)
  return {
    kind = kind, si = surface.index, force = force.name, cancel = opts.cancel or false, super = opts.super or nil,
    x1 = area[1][1], y1 = area[1][2], x2 = area[2][1], y2 = area[2][2],
    cx = first_chunk(area[1][1]), cy = first_chunk(area[1][2]), todo = {}, edge = {}, strings = 0,
    entry = kind ~= "copy" and (opts.entry or new_entry(kind, surface, force, area, opts)) or nil, h = opts.h,
  }
end

-- Whether `b` has to wait for `a`, which came before it: they meet on the same surface. A copy only reads what stands
-- there, but a cut marks it when it is made. An undo whose ground can't be told meets everything.
local function meet(a, b)
  if (a.kind == "copy" and not a.cmd.cut) or (b.kind == "copy" and not b.cmd.cut) then
    return false
  elseif not (a.x1 and b.x1) then
    return true
  end
  return a.si == b.si and a.x1 <= b.x2 and a.x2 >= b.x1 and a.y1 <= b.y2 and a.y2 >= b.y1
end

local function waits(job, before)
  local list = jobs()
  for i = 1, before or #list do
    if meet(list[i], job) then
      return true
    end
  end
  return false
end

-- One undivided piece, as Factorio's own call over the whole area.
local function whole(job, surface, force, area, opts)
  local owner = { force = force }
  job.seen = true
  if job.kind == "decon" then
    local before = history.decon_snapshot(owner, surface, area, job.cancel, nil, takes_no_tiles(opts.stack))
    M.mark(surface, force, area, opts.stack, job.cancel, opts.super)
    remember(job, history.decon_changes(owner, surface, before, job.cancel))
  else
    local before = history.upgrade_snapshot(surface, area)
    local spec = { force = force, area = area, item = opts.stack }
    if job.cancel then
      surface.cancel_upgrade_area(spec)
    else
      surface.upgrade_area(spec)
    end
    remember(job, history.upgrade_changes(owner, surface, before, job.cancel), {})
  end
  finish(job, surface, force)
end

-- Marks an area: `kind` "decon" or "upgrade". opts: cancel, stack (the planner; none for "decon": Factorio's shortcut),
-- super (Ctrl+Shift with a deconstruction planner); entry, h (an undo entry told already, for a cut) and at (the place in
-- the list it had).
function M.start(surface, force, kind, area, opts)
  map.watch_radars(surface)
  -- (A small wood can be crowded too.)
  local small = M.small(area) and (not perf.on("area_slices")
    or surface.count_entities_filtered({ area = area, limit = 4 * CROWD + 1 }) <= 4 * CROWD)
  local seen = look(surface, force, area, small and math.huge or LOOK)
  local known = map.radars_known(surface)
  local job = new_job(kind, surface, force, area, opts)
  if known and (seen == "none" or seen == "dark") then
    if job.h then
      history.settle(job.h)
    end
    return say_unseen(seen == "none")
  end
  local list = jobs()
  local at = opts.at or #list + 1
  local wait = waits(job, at - 1)
  if small and seen == "all" and not wait then
    return whole(job, surface, force, area, opts)
  end
  if #list >= MAX_JOBS then
    if job.h then
      history.settle(job.h)
    end
    return puppet.refuse_any("Still busy with the last areas")
  end
  own_planner(job, opts)
  if small and known and not wait then
    while not over(job) do
      step(job, surface, force)
    end
    return finish(job, surface, force)
  end
  -- Told at once, so that an undo in the next moment is this one's; it goes again if nothing comes of it.
  job.h = job.h or history.record(job.entry)
  table.insert(list, at, job)
end

-- A big copy (ui_actions.lua): `job` fields of its own in `extra`. It goes before what still marks: it waits for
-- nothing, and the clipboard is empty until it is done. A cut's undo entry is told now, as M.start's.
function M.start_copy(surface, force, area, extra)
  M.drop_copy()
  map.watch_radars(surface)
  local job = new_job("copy", surface, force, area, {})
  for k, v in pairs(extra) do
    job[k] = v
  end
  if job.cmd.cut then
    job.entry = new_entry("decon", surface, force, area, {})
    job.h = history.record(job.entry)
  end
  own_planner(job, {})
  table.insert(jobs(), 1, job)
end

-- The copy still being made is out of date: another copy, or another one chosen. A cut not made yet marks nothing.
function M.drop_copy()
  local list = jobs()
  for i = #list, 1, -1 do
    if list[i].kind == "copy" then
      local job = table.remove(list, i)
      let_go(job)
      if job.h then
        history.settle(job.h)
      end
    end
  end
end

-- Whether a copy for the clipboard is still being made, or its rows written.
function M.copying()
  for _, job in ipairs(storage.f3d.area_jobs or {}) do
    if job.kind == "copy" and job.cmd.bp ~= 1 then
      return true
    end
  end
  return false
end

-- What the force sees of a small area, for ui_actions.lua's copy: look()'s word. Says why when nothing.
-- "wait": the surface's radars are still being looked for.
function M.look(surface, force, area)
  map.watch_radars(surface)
  local seen = look(surface, force, area, math.huge)
  if seen ~= "all" and not map.radars_known(surface) then
    return "wait"
  end
  if seen == "none" or seen == "dark" then
    say_unseen(seen == "none")
  end
  return seen
end

-- Whether an entry puts back or takes away things, ghosts or marks: such a one keeps its place behind a long undo.
-- (A redo's ghosts are still to be made: its parts tell.)
local function changes(e)
  return e.list or #(e.marked or {}) + #(e.placed or {}) + #(e.parts or {}) > 0
end

-- history.lua's undo and redo: true when it is taken on here. At once goes all but the long ones, one whose own undo or
-- redo still runs, and marks behind an undo of marks over the same ground (each puts back what was there before it).
history.later = function(entry, back)
  local list = jobs()
  local ground = history.ground(entry)
  local job = { kind = "reverse", entry = entry, back = back, at = 1 }
  for k, v in pairs(ground or {}) do
    job[k] = v
  end
  local wait = false
  for i = #list, 1, -1 do
    local other = list[i]
    if other.entry == entry then
      if other.kind == "reverse" then
        wait = true
      elseif other.kind == "copy" then
        -- A cut not made yet: the copy is still made, nothing is marked.
        other.cmd.cut, other.entry, other.h = nil, nil, nil
      else
        table.remove(list, i)
        let_go(other)
      end
    elseif other.kind == "reverse" and meet(other, job) and changes(entry) and changes(other.entry) then
      wait = true
    end
  end
  local weight = 0
  for i = 1, history.size(entry, back) do
    weight = weight + history.weight(entry, back, i)
    if weight > M.REVERSE_AT_ONCE then
      break
    end
  end
  if not wait and (weight <= M.REVERSE_AT_ONCE or not perf.on("area_slices")) then
    return false
  end
  list[#list + 1] = job
  return true
end

-- The next parts of an undo or redo; its price in units.
local function reverse_some(job)
  local size = history.size(job.entry, job.back)
  local from, weight = job.at, 0
  while job.at <= size and weight < REVERSE_SLICE do
    weight = weight + history.weight(job.entry, job.back, job.at)
    job.at = job.at + 1
  end
  if job.at > from then
    history.reverse(job.entry, job.back, from, job.at - 1)
  end
  return PRICE_SLICE + weight
end

local function drop(list, job)
  for i, other in ipairs(list) do
    if other == job then
      table.remove(list, i)
      return i
    end
  end
end

-- One slice of a job; its price in units, and true when the list is another one after it. A job that is done leaves it
-- first: its end may put another one in.
local function run(list, job)
  if job.kind == "reverse" then
    if not game.forces[job.entry.force] or job.at > history.size(job.entry, job.back) then
      drop(list, job)
      return 1, true
    end
    return reverse_some(job)
  end
  if job.send then
    local price = M.copy.send(job)
    if not job.send then
      drop(list, job)
    end
    return price, not job.send
  end
  local surface, force = game.get_surface(job.si), game.forces[job.force]
  -- (The client's force is another one now: what it sees is no longer what this job's would.)
  if not (surface and surface.valid and force and force.valid and teams.force() == force and job.stack and job.stack.valid) then
    drop(list, job)
    let_go(job)
    if job.h then
      history.settle(job.h)
    end
    return 1, true
  end
  if not over(job) then
    return step(job, surface, force)
  end
  local at = drop(list, job)
  finish(job, surface, force, at)
  if job.send then
    table.insert(list, at, job)
  end
  return 1, true
end

-- The jobs that may go on now: none before them meets them, and the surface's radars are known (map.lua still looks for
-- them right after a planet is first asked about; what is in view isn't known until then).
local function ready(list)
  local out = {}
  for i, job in ipairs(list) do
    local surface = job.kind ~= "reverse" and not job.send and game.get_surface(job.si)
    if not (surface and not map.radars_known(surface)) and not waits(job, i - 1) then
      out[#out + 1] = job
    end
  end
  return out
end

function M.tick()
  local list = storage.f3d and storage.f3d.area_jobs
  -- (While the game is saved there is no character, save_back.lua: what it sees would count as fog and be left out.)
  if not (list and list[1]) or storage.f3d.handed then
    return
  end
  local looked = {}
  while list[1] do
    local now = ready(list)
    if #now == 0 then
      return
    end
    -- (They take turns from tick to tick too, however few slices a tick holds.)
    storage.f3d.area_turn = ((storage.f3d.area_turn or 0) % #now) + 1
    local job = now[storage.f3d.area_turn]
    local changed = false
    while not changed do
      if not budget.can(GUESS, "area_jobs", SHARE) then
        return
      end
      if job.si and not looked[job.si] then
        looked[job.si] = true
        local surface = game.get_surface(job.si)
        budget.spend(surface and map.view_price(surface) or 0, "area_jobs")
      end
      local price
      price, changed = run(list, job)
      budget.spend(price, "area_jobs")
      storage.f3d.area_turn = storage.f3d.area_turn % #now + 1
      job = now[storage.f3d.area_turn]
    end
  end
end

-- The client is gone: nothing goes on for it, and nothing of it stays in the save.
function M.reset()
  local s = storage.f3d
  for _, job in ipairs(s.area_jobs or {}) do
    let_go(job)
  end
  s.area_jobs, s.area_turn = nil, nil
end

budget.register_queue("area_jobs", function()
  local list = storage.f3d and storage.f3d.area_jobs
  return list and #list or 0
end)

return M
