-- Undo and redo for what Factorio keeps in a player's undo queue: blueprints (and pastes) placed,
-- deconstruction and upgrade marks (and their cancelling), entity settings pasted, rotations, and
-- (QOL U1, wiring.lua and tiles.lua through M.kinds) wires added and removed and tiles placed and
-- removed. LuaUndoRedoStack (2.1) can only read, tag and remove a player's items, not add or apply
-- them, so even a real player's undo queue is no way in.
-- LuaPlayer::undo_redo_stack belongs to a player and the bridge's character has none, so the mod
-- keeps its own entries here and tells the client each one's id (`hist`); the client keeps one
-- undo order for these and its own building and mining, and sends `undo` / `redo` with the id.
--
-- Entries hold the entities they touched (LuaEntity references survive in storage), so undo
-- touches exactly those, as Factorio's does: a mark this action added is removed again, a mark
-- that was there before stays.

local transport = require("scripts.transport")
local tracker = require("scripts.tracker")
local circuits = require("scripts.circuits")
local puppet = require("scripts.puppet")
local teams = require("scripts.map_teams")
local stacks = require("scripts.stacks")

local M = {}

local KEEP = 100 -- entries kept; older ones can no longer be undone
-- A drag's entry takes at most this many parts (tiles, ghosts) before the drag starts another.
local STROKE_MAX = 10000
-- Parts of all entries together: each is a reference and a table in the save. The oldest entries go first.
M.MAX_TOTAL = 60000

-- Kinds of entry other modules undo (wiring.lua's wires, tiles.lua's tiles): what -> function(entry,
-- back); their entries keep `list`, each part with `nm`, its name for the count `hist` sends.
M.kinds = {}

local function state()
  local s = storage.f3d
  s.hist = s.hist or { next = 1, entries = {} }
  return s.hist
end

-- A stack in a script inventory for rebuilding blueprints and taking settings snapshots.
local function scratch()
  local s = storage.f3d
  if not (s.hist_scratch and s.hist_scratch.valid) then
    s.hist_scratch = game.create_inventory(1)
  end
  return s.hist_scratch[1]
end
M.scratch = scratch

-- How many things an entry touched and, when they are all the same, its name (the client's undo
-- confirmation words it as Factorio's undo tooltip does: "Undo placement of Concrete (× 40)").
local function summary(entry)
  if entry.sum then
    return entry.sum.n, entry.sum.nm
  end
  local names = {}
  if entry.what == "blueprint" then
    for _, rec in pairs(entry.placed) do
      names[#names + 1] = rec.name
    end
  elseif entry.what == "settings" then
    names[1] = entry.name
  elseif entry.what == "rotation" then
    names[1] = entry.e.valid and entry.e.name or "?"
  elseif M.kinds[entry.what] then
    for _, rec in ipairs(entry.list) do
      names[#names + 1] = rec.nm
    end
  else
    for _, rec in pairs(entry.list or {}) do
      local n = rec.nm
      if not n and rec.e and rec.e.valid then
        n = rec.e.type == "entity-ghost" and rec.e.ghost_name or rec.e.name
      end
      names[#names + 1] = n or rec.ghost_name or rec.name or (rec.to and rec.to.name) or (rec.from and rec.from.name) or "?"
    end
    for _, trec in pairs(entry.tiles or {}) do
      names[#names + 1] = trec.name or "?"
    end
  end
  local nm = names[1]
  for _, name in ipairs(names) do
    if name ~= nm then
      nm = nil
      break
    end
  end
  return #names, nm
end

-- `again`: the client has this entry already, only its count changed (0: it holds nothing and goes). A client from
-- before `again` (its hello has no `ha`) takes a repeated id for a new action unless it is the last one it heard of, so
-- it hears of no other.
local function tell(id, entry, again)
  local s = storage.f3d
  if again and id ~= state().next - 1 and not (s.client and s.client.ha) then
    return
  end
  local n, nm = summary(entry)
  transport.send_reliable_priority({ t = "hist", h = id, what = entry.what, n = n, nm = nm, again = again and 1 or nil })
end

-- A drag's entry keeps its count, `sum` {n, nm}: it is told for every piece, and grows to thousands.
local function count_in(entry, names)
  local sum = entry.sum or { n = 0 }
  entry.sum = sum
  for _, name in ipairs(names) do
    if sum.n == 0 then
      sum.nm = name
    elseif name ~= sum.nm then
      sum.nm = nil
    end
    sum.n = sum.n + 1
  end
end

local function parts_in(entry)
  return #(entry.list or {}) + #(entry.tiles or {}) + #(entry.placed or {}) + #(entry.marked or {}) + #(entry.parts or {})
end

-- Lets the oldest entries go once all together hold more than MAX_TOTAL parts (never the newest).
function M.trim()
  local h = state()
  local sum = 0
  for id = h.next - 1, h.next - KEEP, -1 do
    local entry = h.entries[id]
    if entry then
      sum = sum + parts_in(entry)
      if sum > M.MAX_TOTAL and id < h.next - 1 then
        h.entries[id] = nil
      end
    end
  end
end

-- Stores an entry and tells the client its id. `what` names it for the client's messages.
function M.record(entry)
  local h = state()
  local id = h.next
  h.next = id + 1
  h.entries[id] = entry
  h.entries[id - KEEP] = nil
  M.trim()
  tell(id, entry)
  return id
end

-- An entry that is whole now (area_jobs.lua): the client gets its count under the same id. One that stayed empty goes.
function M.settle(id)
  local h = state()
  local entry = h.entries[id]
  if entry then
    if parts_in(entry) == 0 then
      h.entries[id] = nil
    end
    tell(id, entry, true)
  end
end

-- An entry made by one drag of the client's (`stroke`, its number for the drag): the drag's later
-- parts join it while it is the newest entry, as Factorio 2.0 merges a whole drag into one undo
-- action; `hist` is sent again with the same id and the new count. Without a stroke, an entry of its own.
function M.record_stroke(entry, stroke)
  local h = state()
  local s = h.stroke
  local last = s and h.entries[s.id]
  if stroke and last and s.st == stroke and s.what == entry.what and s.id == h.next - 1
      and #last.list + #entry.list <= STROKE_MAX then
    for _, rec in ipairs(entry.list) do
      last.list[#last.list + 1] = rec
    end
    tell(s.id, last, true)
    return s.id
  end
  local id = M.record(entry)
  h.stroke = stroke and { st = stroke, what = entry.what, id = id } or nil
  return id
end

local function quality_name(e)
  local ok, q = pcall(function() return e.quality and e.quality.name end)
  return (ok and type(q) == "string" and q ~= "") and q or "normal"
end

local function read_upgrade_target(e)
  local ok, proto, quality = pcall(function() return e.get_upgrade_target() end)
  if ok and proto then
    local q = "normal"
    if quality then
      -- (A LuaQualityPrototype: "userdata" to Lua since 2.0.7.)
      local okq, qn = pcall(function() return type(quality) == "string" and quality or quality.name end)
      if okq and type(qn) == "string" and qn ~= "" then
        q = qn
      end
    end
    return { name = proto.name, quality = q }
  end
  return nil
end

local function target_eq(a, b)
  if a == nil and b == nil then
    return true
  end
  if a == nil or b == nil then
    return false
  end
  return a.name == b.name and (a.quality or "normal") == (b.quality or "normal")
end

local function to_target_spec(t)
  return { name = t.name, quality = t.quality or "normal" }
end

local function surface_of(ref)
  if type(ref) == "number" then
    return game.get_surface(ref)
  end
  if ref and ref.valid then
    return ref
  end
  return nil
end

local function area_bounds(area)
  local a1, a2 = area[1] or area.left_top, area[2] or area.right_bottom
  local x1, y1 = a1.x or a1[1], a1.y or a1[2]
  local x2, y2 = a2.x or a2[1], a2.y or a2[2]
  return math.min(x1, x2), math.min(y1, y2), math.max(x1, x2), math.max(y1, y2)
end

local DECON_BP_CAP = 64
local DECON_TILE_MAX_SIDE = 256
local DECON_TILE_FALLBACK_CELLS = 4096

-- Only these take a recipe from a blueprint (foundries, chemical plants, biochambers... are assembling machines).
local TAKES_RECIPE = { "assembling-machine", "rocket-silo" }

-- LuaItemStack.build_blueprint(spec) for a blueprint that may lie over machines: what it gives another recipe keeps
-- its items (stacks.keep_contents). Every blueprint the bridge builds goes through here. `area`, `types`: reach_of's,
-- without them a tile round the position (a blueprint of one entity). It isn't built as the player (`by_player`): the
-- stand-in often has none, and the player's own undo list would get it too.
local function build_blueprint(bp, spec, area, types)
  if types and not (types[TAKES_RECIPE[1]] or types[TAKES_RECIPE[2]]) then
    return bp.build_blueprint(spec)
  end
  local x, y = spec.position.x or spec.position[1], spec.position.y or spec.position[2]
  local machines = spec.surface.find_entities_filtered({ area = area or { { x - 1, y - 1 }, { x + 1, y + 1 } },
    type = TAKES_RECIPE, force = spec.force })
  local ghosts, bagged = stacks.keep_contents(machines, puppet.get(), function() return bp.build_blueprint(spec) end)
  if bagged then
    puppet.send_inventory_now()
  end
  return ghosts
end

---------------------------------------------------------------------------------------------
-- Recording

-- Where an entry's things stand, to know what may not overtake it: {si, x1, y1, x2, y2}. area_jobs.lua gives its own
-- entries theirs. Nil when it can't be told.
function M.ground(entry)
  if entry.ground then
    return entry.ground
  end
  local g
  local function add(si, p)
    if not (si and p) or (g and g.si ~= si) then
      return false
    end
    local x, y = p.x or p[1], p.y or p[2]
    g = g or { si = si, x1 = x, y1 = y, x2 = x, y2 = y }
    -- (Its middle, and a rocket silo's half width round it.)
    g.x1, g.y1 = math.min(g.x1, x - 5), math.min(g.y1, y - 5)
    g.x2, g.y2 = math.max(g.x2, x + 5), math.max(g.y2, y + 5)
    return true
  end
  for _, list in ipairs({ entry.placed or {}, entry.list or {} }) do
    for _, rec in ipairs(list) do
      if not add(rec.surface, rec.position) then
        return nil
      end
    end
  end
  for _, rec in ipairs(entry.tiles or {}) do
    if not add(rec.surface, rec) then
      return nil
    end
  end
  for _, part in ipairs(entry.what == "blueprint" and entry.parts or {}) do
    if part.spec and not (add(part.spec.surface, part.spec.area[1]) and add(part.spec.surface, part.spec.area[2])) then
      return nil
    end
  end
  return g
end

-- After build_blueprint: the ghosts it made (with what they stand for, so robots having built
-- one doesn't lose it) and the trees, rocks and buildings it marked for deconstruction.
-- `part`: how redo makes them again, {data (exchange string), spec} or {ghost, si}. With `stroke` they join the newest
-- entry of the same drag.
function M.blueprint(c, ghosts, marked, part, stroke)
  if #ghosts == 0 and #marked == 0 then
    return
  end
  local placed, names = {}, {}
  for _, g in pairs(ghosts) do
    if g.valid then
      local name = g.type == "entity-ghost" and g.ghost_name or g.name
      placed[#placed + 1] = { e = g, name = name, position = g.position, surface = g.surface.index }
      names[#names + 1] = name
    end
  end
  if #placed == 0 and #marked == 0 then
    return -- (another mod built or took them all as they were raised)
  end
  part.n = #placed + #marked -- (what redoing it costs)
  local h = state()
  stroke = tonumber(stroke)
  local s = stroke and h.stroke
  local last = s and s.st == stroke and s.what == "blueprint" and s.id == h.next - 1 and h.entries[s.id]
  if last and #last.placed + #placed <= STROKE_MAX then
    for _, rec in ipairs(placed) do
      last.placed[#last.placed + 1] = rec
    end
    for _, e in ipairs(marked) do
      last.marked[#last.marked + 1] = e
    end
    last.parts[#last.parts + 1] = part
    count_in(last, names)
    tell(s.id, last, true)
    return
  end
  local entry = { what = "blueprint", force = c.force.name, placed = placed, marked = marked, parts = { part } }
  count_in(entry, names)
  local id = M.record(entry)
  h.stroke = stroke and { st = stroke, what = "blueprint", id = id } or nil
end

-- A ghost put down by a plain click or a drag of them (building.lua; `spec`: what it was made with; `stroke`: the
-- client's number for the drag, one undo action for all of it as in Factorio 2.0.34). Redo makes it again.
-- `si`: its surface. Another mod may have revived or removed it in script_raised_built: then there is nothing to undo.
function M.ghost(c, e, spec, stroke, si)
  if e.valid then
    M.blueprint(c, { e }, {}, { ghost = spec, si = si }, stroke)
  end
end

-- Several ghosts made in one go (a rail path), one entry: `made` = {{entity, what it was made with}, ...} on surface `si`,
-- without those that another mod built or took at once.
function M.ghosts(c, made, si)
  local placed, parts = {}, {}
  for _, m in ipairs(made) do
    local e = m[1]
    if e.valid then
      placed[#placed + 1] = { e = e, name = e.ghost_name, position = e.position, surface = si }
      parts[#parts + 1] = { ghost = m[2], si = si }
    end
  end
  if #placed == 0 then
    return
  end
  M.record({ what = "blueprint", force = c.force.name, placed = placed, marked = {}, parts = parts })
end

-- (What counts here is what stands on explored ground: map_teams.lua `known`.)
local function in_area(surface, area)
  return teams.known(surface.find_entities_filtered({ area = area }), surface, area)
end

-- Entities in an area that aren't marked for deconstruction (or upgrade) yet, to compare after.
function M.unmarked(surface, area, upgrade)
  local out = {}
  for _, e in pairs(in_area(surface, area)) do
    local marked = upgrade and e.to_be_upgraded() or (not upgrade and e.to_be_deconstructed())
    if not marked then
      out[#out + 1] = e
    end
  end
  return out
end

function M.marked(surface, area, upgrade)
  local out = {}
  for _, e in pairs(in_area(surface, area)) do
    if (upgrade and e.to_be_upgraded()) or (not upgrade and e.to_be_deconstructed()) then
      out[#out + 1] = e
    end
  end
  return out
end

-- After a deconstruction or upgrade planner: which of `before` changed their mark. `cancel`: the
-- action took marks away.
function M.marks(c, before, upgrade, cancel)
  local changed = {}
  for _, e in pairs(before) do
    if e.valid then
      local now = upgrade and e.to_be_upgraded() or (not upgrade and e.to_be_deconstructed())
      if now ~= cancel then
        local rec = { e = e }
        if upgrade and not cancel then
          local ok, proto, quality = pcall(function() return e.get_upgrade_target() end)
          if ok and proto then
            rec.target = { name = proto.name, quality = quality and quality.name or nil }
          end
        end
        changed[#changed + 1] = rec
      end
    end
  end
  if #changed > 0 then
    M.record({ what = (cancel and "cancel " or "") .. (upgrade and "upgrade" or "deconstruction"), force = c.force.name,
      upgrade = upgrade, cancel = cancel, list = changed })
  end
end

local UPGRADE_SKIP = { resource = true, character = true, tree = true, cliff = true, ["tile-ghost"] = true }
local DECON_SKIP = { resource = true, character = true, ["deconstructible-tile-proxy"] = true }

-- Prototype-only cache of minable tile prototype names so find_tiles_filtered filters natural terrain in C++.
local minable_tile_names_cache
local function minable_tile_names()
  if minable_tile_names_cache ~= nil then
    return minable_tile_names_cache
  end
  local names = {}
  local ok, tile_protos = pcall(function() return prototypes and prototypes.tile end)
  if ok and tile_protos then -- (a LuaCustomTable: "userdata" to Lua since 2.0.7)
    for name, proto in pairs(tile_protos) do
      local okm, minable = pcall(function() return proto.mineable_properties and proto.mineable_properties.minable end)
      if okm and minable then
        names[#names + 1] = name
      end
    end
    table.sort(names)
  end
  minable_tile_names_cache = names
  return names
end

-- Q8: snapshot of entities (including ghosts and any existing upgrade targets) before an upgrade
-- planner or cancel-upgrade runs, so undo can reverse re-targets, cancels, ghost upgrades, and
-- upgrades that construction robots have already completed.
-- (`list`: these entities instead of all in the area.)
function M.upgrade_snapshot(surface, area, list)
  local out = {}
  for _, e in ipairs(list or in_area(surface, area)) do
    if e.valid and not UPGRADE_SKIP[e.type] then
      local is_ghost = e.type == "entity-ghost"
      out[#out + 1] = {
        e = e,
        is_ghost = is_ghost,
        name = e.name,
        ghost_name = is_ghost and e.ghost_name or nil,
        quality = quality_name(e),
        position = { x = e.position.x, y = e.position.y },
        direction = e.direction,
        surface = surface.index,
        prev_target = (not is_ghost) and read_upgrade_target(e) or nil,
      }
    end
  end
  return out
end

-- Q8: compares `before` against the surface after `upgrade_area` / `cancel_upgrade_area` and
-- records a rich upgrade undo entry for real entities and ghosts that changed.
function M.upgrade_finish(c, surface, before, cancel)
  local changed = M.upgrade_changes(c, surface, before, cancel)
  if #changed > 0 then
    M.record({
      what = (cancel and "cancel " or "") .. "upgrade",
      force = c.force.name,
      upgrade = true,
      cancel = cancel,
      rich = true,
      list = changed,
    })
  end
end

function M.upgrade_changes(c, surface, before, cancel)
  local changed = {}
  for _, snap in ipairs(before or {}) do
    if snap.is_ghost then
      if snap.e.valid then
        local now_name = snap.e.ghost_name
        local now_q = quality_name(snap.e)
        if now_name ~= snap.ghost_name or now_q ~= snap.quality then
          changed[#changed + 1] = {
            is_ghost = true,
            e = snap.e,
            from = { name = snap.ghost_name, quality = snap.quality },
            to = { name = now_name, quality = now_q },
            position = snap.position,
            direction = snap.e.direction,
            surface = snap.surface,
            nm = snap.ghost_name,
          }
        end
      else
        -- Factorio 2.x replaces upgraded ghosts with a new entity-ghost at the same position.
        for _, g in ipairs(surface.find_entities_filtered({
          position = snap.position, radius = 0.25, type = "entity-ghost", force = c.force,
        })) do
          if g.valid and math.abs(g.position.x - snap.position.x) < 0.1 and math.abs(g.position.y - snap.position.y) < 0.1 then
            local now_name = g.ghost_name
            local now_q = quality_name(g)
            if now_name ~= snap.ghost_name or now_q ~= snap.quality then
              changed[#changed + 1] = {
                is_ghost = true,
                e = g,
                from = { name = snap.ghost_name, quality = snap.quality },
                to = { name = now_name, quality = now_q },
                position = snap.position,
                direction = g.direction,
                surface = snap.surface,
                nm = snap.ghost_name,
              }
              break
            end
          end
        end
      end
    elseif snap.e.valid then
      local now_target = read_upgrade_target(snap.e)
      if not target_eq(snap.prev_target, now_target) then
        changed[#changed + 1] = {
          e = snap.e,
          from = { name = snap.name, quality = snap.quality },
          to = now_target,
          prev = snap.prev_target,
          position = snap.position,
          surface = snap.surface,
          cancel = cancel,
          nm = snap.name,
        }
      end
    end
  end
  return changed
end

-- Q10: records manual fast-replace upgrade/downgrade builds, grouped by drag stroke id (`stroke`)
-- into one undo entry with `what = "upgrade"`.
function M.fast_replace(c, recs, stroke)
  if not (recs and #recs > 0) then
    return
  end
  local list = {}
  local default_si = puppet.surface(c).index
  for _, rec in ipairs(recs) do
    local si = type(rec.surface) == "number" and rec.surface
      or (rec.surface and rec.surface.valid and rec.surface.index) or default_si
    list[#list + 1] = {
      e = rec.e,
      from = { name = rec.from.name, quality = rec.from.quality or "normal" },
      to = { name = rec.to.name, quality = rec.to.quality or "normal" },
      position = { x = rec.position.x, y = rec.position.y },
      surface = si,
      cancel = false,
      nm = rec.nm or rec.to.name,
    }
  end
  M.record_stroke({
    what = "upgrade",
    force = c.force.name,
    upgrade = true,
    cancel = false,
    rich = true,
    list = list,
  }, tonumber(stroke))
end

local function read_entity_extras(e, gtype)
  local t = gtype or e.type
  local utype, recipe, mirror
  if t == "underground-belt" then
    local oku, u = pcall(function() return e.belt_to_ground_type end)
    if oku and type(u) == "string" then
      utype = u
    end
  end
  if t == "assembling-machine" then
    local okr, r = pcall(function() return e.get_recipe() end)
    if okr and r then
      recipe = r.name
    end
  end
  local okmir, mir = pcall(function() return e.mirroring end)
  if okmir and mir == true then
    mirror = true
  end
  return utype, recipe, mirror
end

-- Q9: snapshot of entities (real + ghosts) and minable tiles before a deconstruction planner,
-- cancel-deconstruction, or Ctrl+X cut runs.
-- `strings`: how many settings strings it may take (DECON_BP_CAP without it). `c`: whose force's marks. `no_tiles`: the
-- planner takes none, so none are read.
function M.decon_snapshot(c, surface, area, cancel, strings, no_tiles)
  strings = strings or DECON_BP_CAP
  local force = c.force
  local ents = {}
  local ghost_bps = 0
  for _, e in ipairs(in_area(surface, area)) do
    if e.valid and not DECON_SKIP[e.type] then
      local is_entity_ghost = e.type == "entity-ghost"
      local is_tile_ghost = e.type == "tile-ghost"
      local is_ghost = is_entity_ghost or is_tile_ghost
      local gname = is_ghost and e.ghost_name or nil
      local gtype = is_entity_ghost and e.ghost_type or nil
      local ok_m, marked = pcall(function() return e.to_be_deconstructed() end)
      local utype, recipe, mirror
      if not is_tile_ghost then
        utype, recipe, mirror = read_entity_extras(e, gtype)
      end
      local bp
      if not cancel and is_entity_ghost and e.force == force and ghost_bps < strings then
        local snap_bp = M.snapshot(e)
        if snap_bp ~= "" then
          bp = snap_bp
          ghost_bps = ghost_bps + 1
        end
      end
      ents[#ents + 1] = {
        e = e,
        is_ghost = is_ghost,
        is_tile_ghost = is_tile_ghost,
        name = e.name,
        ghost_name = gname,
        quality = quality_name(e),
        position = { x = e.position.x, y = e.position.y },
        direction = e.direction,
        force_owned = (e.force == force),
        was_marked = (ok_m and marked == true) or false,
        surface = surface.index,
        underground_type = utype,
        recipe = recipe,
        mirror = mirror,
        bp = bp,
      }
    end
  end
  local tiles = {}
  if no_tiles then
    return { ents = ents, tiles = tiles, by_hand = false }
  end
  local by_hand = #minable_tile_names() == 0 -- (every tile read in Lua: area_jobs.lua's price)
  local x1, y1, x2, y2 = area_bounds(area)
  local aw, ah = x2 - x1, y2 - y1
  if aw <= DECON_TILE_MAX_SIDE and ah <= DECON_TILE_MAX_SIDE then
    local mnames = minable_tile_names()
    local filter = { area = area }
    if #mnames > 0 then
      filter.name = mnames
    end
    if cancel then
      filter.to_be_deconstructed = true
    end
    local ok_ft, found_tiles = pcall(function() return surface.find_tiles_filtered(filter) end)
    if ok_ft and type(found_tiles) == "table" then
      for _, t in ipairs(found_tiles) do
        local is_minable = (#mnames > 0)
        if not is_minable then
          local ok_min, minable = pcall(function() return t.prototype.mineable_properties.minable end)
          is_minable = ok_min and minable == true
        end
        if is_minable then
          local ok_tm, tm = pcall(function() return t.to_be_deconstructed(force) end)
          tiles[#tiles + 1] = {
            x = t.position.x,
            y = t.position.y,
            name = t.name,
            was_marked = (ok_tm and tm == true) or false,
            surface = surface.index,
          }
        end
      end
    else
      local tx1, ty1 = math.floor(x1), math.floor(y1)
      local tx2, ty2 = math.max(tx1, math.ceil(x2) - 1), math.max(ty1, math.ceil(y2) - 1)
      if (tx2 - tx1 + 1) * (ty2 - ty1 + 1) <= DECON_TILE_FALLBACK_CELLS then
        for ty = ty1, ty2 do
          for tx = tx1, tx2 do
            local ok_gt, t = pcall(function() return surface.get_tile(tx, ty) end)
            if ok_gt and t and t.valid then
              local ok_min, minable = pcall(function() return t.prototype.mineable_properties.minable end)
              if ok_min and minable then
                local ok_tm, tm = pcall(function() return t.to_be_deconstructed(force) end)
                local marked = (ok_tm and tm == true) or false
                if (not cancel) or marked then
                  tiles[#tiles + 1] = {
                    x = tx,
                    y = ty,
                    name = t.name,
                    was_marked = marked,
                    surface = surface.index,
                  }
                end
              end
            end
          end
        end
      end
    end
  end
  if teams.unknown_in(surface, area) then
    local known = {}
    for _, t in ipairs(tiles) do
      if not teams.unknown_at(surface, t) then
        known[#known + 1] = t
      end
    end
    tiles = known
  end
  return { ents = ents, tiles = tiles, by_hand = by_hand }
end

-- Q9: compares `before` against the surface after `deconstruct_area` / `cancel_deconstruct_area`
-- (or Ctrl+X cut) and records entities that flipped marks, ghosts that were destroyed, and tiles
-- whose deconstruction marks changed.
function M.decon_finish(c, surface, before, cancel)
  if not before then
    return
  end
  local changed, changed_tiles = M.decon_changes(c, surface, before, cancel)
  if #changed > 0 or #changed_tiles > 0 then
    M.record({
      what = (cancel and "cancel " or "") .. "deconstruction",
      force = c.force.name,
      upgrade = false,
      cancel = cancel,
      rich = true,
      list = changed,
      tiles = #changed_tiles > 0 and changed_tiles or nil,
    })
  end
end

-- decon_finish's comparison: the entities and the tiles that changed since `before` (also area_jobs.lua's, a slice at a
-- time).
function M.decon_changes(c, surface, before, cancel, strings)
  strings = strings or DECON_BP_CAP
  local force = c.force
  local changed = {}
  local bp_count = 0
  for _, snap in ipairs(before.ents or {}) do
    if snap.e.valid then
      local ok_m, now_marked = pcall(function() return snap.e.to_be_deconstructed() end)
      now_marked = (ok_m and now_marked == true) or false
      if now_marked ~= snap.was_marked and now_marked ~= cancel then
        local bp = snap.bp
        if not cancel and not bp and snap.force_owned and not snap.is_ghost and bp_count < strings then
          local snap_bp = M.snapshot(snap.e)
          if snap_bp ~= "" then
            bp = snap_bp
            bp_count = bp_count + 1
          end
        end
        changed[#changed + 1] = {
          e = snap.e,
          is_ghost = snap.is_ghost,
          is_tile_ghost = snap.is_tile_ghost,
          name = snap.name,
          ghost_name = snap.ghost_name,
          quality = snap.quality,
          position = snap.position,
          direction = snap.direction,
          force_owned = snap.force_owned,
          surface = snap.surface,
          underground_type = snap.underground_type,
          recipe = snap.recipe,
          mirror = snap.mirror,
          bp = bp,
          nm = snap.ghost_name or snap.name,
        }
      end
    elseif not cancel and snap.is_ghost then
      -- Ghosts are destroyed immediately by deconstruct_area; record them so Undo restores them.
      changed[#changed + 1] = {
        e = snap.e,
        is_ghost = true,
        is_tile_ghost = snap.is_tile_ghost,
        name = snap.name,
        ghost_name = snap.ghost_name,
        quality = snap.quality,
        position = snap.position,
        direction = snap.direction,
        force_owned = snap.force_owned,
        surface = snap.surface,
        underground_type = snap.underground_type,
        recipe = snap.recipe,
        mirror = snap.mirror,
        bp = snap.bp,
        nm = snap.ghost_name or snap.name,
      }
    end
  end
  local changed_tiles = {}
  for _, ts in ipairs(before.tiles or {}) do
    local ok_gt, t = pcall(function() return surface.get_tile(ts.x, ts.y) end)
    if ok_gt and t and t.valid then
      local ok_tm, now_marked = pcall(function() return t.to_be_deconstructed(force) end)
      now_marked = (ok_tm and now_marked == true) or false
      if (not cancel and ((now_marked and not ts.was_marked) or t.name ~= ts.name))
          or (cancel and not now_marked and ts.was_marked) then
        changed_tiles[#changed_tiles + 1] = {
          x = ts.x,
          y = ts.y,
          name = ts.name,
          surface = ts.surface,
        }
      end
    end
  end
  return changed, changed_tiles
end

-- A one-entity blueprint of the entity's settings, as an exchange string ("" if it can't).
function M.snapshot(e)
  local stack = scratch()
  stack.set_stack({ name = "blueprint", count = 1 })
  local p = e.position
  local ok = pcall(function()
    stack.create_blueprint({ surface = e.surface, force = e.force,
      area = { { p.x - 0.05, p.y - 0.05 }, { p.x + 0.05, p.y + 0.05 } },
      include_modules = true, include_station_names = true, include_trains = false, include_fuel = false })
  end)
  if not (ok and stack.is_blueprint_setup()) then
    stack.clear()
    return ""
  end
  local data = stack.export_stack()
  stack.clear()
  return data
end

-- A paste that was refused or changed nothing isn't an action: undone later, it would put back what the entity had then.
function M.settings(c, e, before, after)
  if before ~= "" and after ~= "" and before ~= after then
    M.record({ what = "settings", force = c.force.name, e = e, name = e.name, position = e.position,
      surface = e.surface.index, before = before, after = after })
  end
end

function M.rotate(e, reverse)
  M.record({ what = "rotation", force = e.force.name, e = e, reverse = reverse })
end

-- The area a blueprint covers placed there and turned so, with some room round it, and the types of entity in it
-- ({[type] = true}).
local function reach_of(bp, position, direction)
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  local names, types = {}, {}
  local function take(ok, list)
    for _, e in pairs(ok and list or {}) do
      names[e.name] = true
      x1, y1 = math.min(x1, e.position.x), math.min(y1, e.position.y)
      x2, y2 = math.max(x2, e.position.x), math.max(y2, e.position.y)
    end
  end
  take(pcall(function() return bp.get_blueprint_entities() end))
  for name in pairs(names) do
    local proto = prototypes.entity[name]
    if proto then
      types[proto.type] = true
    end
  end
  take(pcall(function() return bp.get_blueprint_tiles() end))
  if x2 < x1 then
    x1, y1, x2, y2 = 0, 0, 0, 0
  end
  local w, h = (x2 - x1) / 2, (y2 - y1) / 2
  local ok, grid = pcall(function() return bp.blueprint_snap_to_grid end)
  if ok and grid then -- (it lies in the grid's square, not round the position)
    w = math.max(math.abs(x1), math.abs(y1), math.abs(x2), math.abs(y2)) + math.max(grid.x or grid[1], grid.y or grid[2])
    h = w
  elseif direction % 8 ~= 0 then
    w, h = h, w
  end
  w, h = w + 6, h + 6
  return { { position[1] - w, position[2] - h }, { position[1] + w, position[2] + h } }, types
end

-- Runs `act`, which marks an area for deconstruction, on explored ground only: what stands beyond keeps its state.
function M.on_explored(surface, area, force, act)
  local beyond = {}
  if teams.unknown_in(surface, area) then
    for _, e in pairs(teams.beyond(surface.find_entities_filtered({ area = area }))) do
      if not e.to_be_deconstructed() then
        beyond[#beyond + 1] = e
      end
    end
  end
  act()
  for _, e in ipairs(beyond) do
    if e.valid and e.to_be_deconstructed() then
      e.cancel_deconstruction(force)
    end
  end
end

-- The ghosts a blueprint made, without those past explored ground: they go where a single one does (map.lua
-- check_charted).
local function on_known(ghosts, surface, area)
  if not (ghosts and teams.unknown_in(surface, area)) then
    return ghosts
  end
  local kept = {}
  for _, g in pairs(ghosts) do
    if g.valid and teams.unknown_at(g.surface, g.position) then
      g.destroy()
    else
      kept[#kept + 1] = g
    end
  end
  return kept
end

-- Whether a blueprint placed there would reach past explored ground. From its own places, turned, with some room for
-- where the game puts its middle and for what is big (MIDDLE tiles), and for half the grid it snaps to.
local MIDDLE = 8
local function reaches_past(bp, surface, position, direction, area)
  if not teams.unknown_in(surface, area) then
    return false
  end
  local at = {}
  for _, read in ipairs({ "get_blueprint_entities", "get_blueprint_tiles" }) do
    local ok, list = pcall(function() return bp[read]() end)
    for _, e in pairs(ok and list or {}) do
      at[#at + 1] = { e.position.x or e.position[1], e.position.y or e.position[2] }
    end
  end
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(at) do
    x1, y1, x2, y2 = math.min(x1, p[1]), math.min(y1, p[2]), math.max(x2, p[1]), math.max(y2, p[2])
  end
  local ok, grid = pcall(function()
    local g = bp.blueprint_absolute_snapping and bp.blueprint_snap_to_grid
    return g and { g.x or g[1], g.y or g[2] } or { 0, 0 }
  end)
  local gx, gy = 0, 0
  if ok then
    gx, gy = grid[1], grid[2]
  end
  if (direction or 0) % 8 == 4 then
    gx, gy = gy, gx
  end
  gx, gy = MIDDLE + gx / 2, MIDDLE + gy / 2
  local turn = (direction or 0) / 16 * 2 * math.pi
  local c, s = math.cos(turn), math.sin(turn)
  for _, p in ipairs(at) do
    local dx, dy = p[1] - (x1 + x2) / 2, p[2] - (y1 + y2) / 2
    local x, y = position[1] + dx * c - dy * s, position[2] + dx * s + dy * c
    if teams.unknown_in(surface, { { x - gx, y - gy }, { x + gx, y + gy } }) then
      return true
    end
  end
  return false
end

-- Builds a blueprint stack as a player would, remembering it for undo. `mode`: a defines.build_mode.
-- `stroke`: as M.ghost's.
function M.place(c, bp, position, direction, mode, stroke)
  local area, types = reach_of(bp, position, direction)
  -- (A normal placement goes down whole or not at all; the other modes leave out what lies past explored ground.)
  if mode == defines.build_mode.normal and reaches_past(bp, puppet.surface(c), position, direction, area) then
    puppet.refuse_any("You can't build in an uncharted area")
    return nil
  end
  local before = M.unmarked(puppet.surface(c), area, false)
  local ghosts
  tracker.deconstructing(puppet.surface(c), area, c.force, function()
    M.on_explored(puppet.surface(c), area, c.force, function()
      ghosts = build_blueprint(bp, {
        surface = puppet.surface(c), force = c.force, position = position, direction = direction,
        build_mode = mode, raise_built = true,
      }, area, types)
    end)
  end)
  ghosts = on_known(ghosts, puppet.surface(c), area)
  local marked = {}
  for _, e in pairs(before) do
    if e.valid and e.to_be_deconstructed() then
      marked[#marked + 1] = e
    end
  end
  local ok, data = pcall(function() return bp.export_stack() end)
  M.blueprint(c, ghosts, marked, { data = ok and data or nil, spec = { surface = puppet.surface(c).index, position = position,
    direction = direction, mode = mode, area = area, types = types } }, stroke)
  return ghosts
end

---------------------------------------------------------------------------------------------
-- Undoing

-- Puts a settings snapshot back onto the entity: the one-entity blueprint built over it pastes
-- its settings, as building a blueprint over a matching entity does in the game.
local function apply_snapshot(entry, data)
  local e = entry.e
  if not (e and e.valid) then
    return false
  end
  local stack = scratch()
  if stack.import_stack(data) == 1 then
    return false
  end
  local operation = circuits.operation(e)
  pcall(function()
    build_blueprint(stack, { surface = e.surface, force = e.force, position = e.position,
      build_mode = defines.build_mode.forced, raise_built = true })
  end)
  stack.clear()
  tracker.settings_changed(e, operation)
  return true
end

-- The entity of that name there; nil also for a name the game no longer has (its mod was removed: it raises on that).
local function found_there(surface, name, position)
  local ok, e = pcall(surface.find_entity, name, position)
  return ok and e or nil
end

-- What an entry's ghosts became: still a ghost, or a building the robots finished.
local function placed_now(rec)
  if rec.e.valid then
    return rec.e
  end
  local surface = game.get_surface(rec.surface)
  return surface and found_there(surface, rec.name, rec.position) or nil
end

-- A ghost a script makes goes anywhere, over buildings and water too: asked first, as a forced blueprint would (2.1.28,
-- measured: trees, rocks and what is marked don't stop it). Elevated rails stand on what may not be back yet.
-- (Asked for as an "entity-ghost", these are refused even on clear ground (a pumpjack on its oil too): by their own
-- name they answer as the rest do.)
local OWN_NAME = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["lane-splitter"] = true,
  loader = true, ["loader-1x1"] = true, ["linked-belt"] = true, ["mining-drill"] = true, ["offshore-pump"] = true }

local function ghost_fits(surface, spec)
  local proto = prototypes.entity[spec.inner_name]
  if proto and string.sub(proto.type, 1, 9) == "elevated-" then
    return true
  end
  local own = proto and OWN_NAME[proto.type]
  local ok, fits = pcall(surface.can_place_entity, { name = own and spec.inner_name or "entity-ghost",
    inner_name = not own and spec.inner_name or nil,
    position = spec.position, direction = spec.direction, force = spec.force,
    build_check_type = defines.build_check_type.blueprint_ghost, forced = true })
  return not ok or fits
end

-- One part of a "blueprint" entry made again; what it makes joins the entry's.
local function rebuild_part(entry, part, force)
  if part.ghost then
    local surface = game.get_surface(part.si)
    if not surface then
      return
    end
    -- What the robots built of it meanwhile stays, unmarked; no ghost goes over it.
    local q = part.ghost.quality
    local built = found_there(surface, q and { name = part.ghost.inner_name, quality = q } or part.ghost.inner_name, part.ghost.position)
    if built and built.valid then
      if built.to_be_deconstructed() then
        built.cancel_deconstruction(force)
      end
      entry.placed[#entry.placed + 1] = { e = built, name = built.name, position = built.position, surface = part.si }
      return
    end
    local spec = { force = force, raise_built = true }
    for k, v in pairs(part.ghost) do
      spec[k] = v
    end
    if not ghost_fits(surface, spec) then
      return
    end
    local ok, g = pcall(function() return surface.create_entity(spec) end)
    if ok and g and g.valid then
      entry.placed[#entry.placed + 1] = { e = g, name = spec.inner_name, position = g.position, surface = part.si }
    end
    return
  end
  local stack = scratch()
  if not part.data or stack.import_stack(part.data) == 1 then
    return
  end
  local spec = part.spec
  local surface = game.get_surface(spec.surface)
  if not spec.types then -- (an entry of an older bridge's)
    spec.area, spec.types = reach_of(stack, spec.position, spec.direction)
  end
  local before = surface and M.unmarked(surface, spec.area, false) or {}
  local ghosts
  local ok = surface ~= nil and pcall(M.on_explored, surface, spec.area, force, function()
    ghosts = build_blueprint(stack, { surface = surface, force = force, position = spec.position, direction = spec.direction,
      build_mode = spec.mode, raise_built = true }, spec.area, spec.types)
  end)
  stack.clear()
  ghosts = ok and on_known(ghosts, surface, spec.area)
  for _, g in pairs(ok and ghosts or {}) do
    if g.valid then
      local name = g.type == "entity-ghost" and g.ghost_name or g.name
      entry.placed[#entry.placed + 1] = { e = g, name = name, position = g.position, surface = g.surface.index }
    end
  end
  for _, e in pairs(before) do
    if e.valid and e.to_be_deconstructed() then
      entry.marked[#entry.marked + 1] = e
    end
  end
end

-- Finds a live building at `pos` when the original LuaEntity was replaced by construction robots
-- (or fast-replace) before Undo/Redo ran.
local function find_upgraded_entity(surface, pos, force, expected, desired)
  if not surface then
    return nil
  end
  local found = surface.find_entities_filtered({ position = pos, radius = 0.5, force = force })
  local exp_proto = expected and prototypes.entity[expected.name]
  local des_proto = desired and prototypes.entity[desired.name]
  local ok_eg, exp_group = pcall(function() return exp_proto and exp_proto.fast_replaceable_group end)
  local ok_dg, des_group = pcall(function() return des_proto and des_proto.fast_replaceable_group end)
  exp_group = ok_eg and exp_group or nil
  des_group = ok_dg and des_group or nil
  local fallback = nil
  for _, e in ipairs(found) do
    if e.valid and e.type ~= "entity-ghost" and e.type ~= "tile-ghost" then
      if expected and e.name == expected.name and quality_name(e) == (expected.quality or "normal") then
        return e
      end
      if expected and e.name == expected.name then
        fallback = fallback or e
      elseif not fallback then
        local ok_g, g = pcall(function() return e.prototype.fast_replaceable_group end)
        if ok_g and g and g ~= "" and (g == exp_group or g == des_group) then
          fallback = e
        end
      end
    end
  end
  return fallback
end

-- Orders `e` to become `desired`, or cancels any pending upgrade if `e` is already `desired`.
local function apply_upgrade_state(e, desired, force)
  if not (e and e.valid and desired) then
    return
  end
  if e.name == desired.name and quality_name(e) == (desired.quality or "normal") then
    pcall(function() e.cancel_upgrade(force) end)
  else
    pcall(function() e.order_upgrade({ target = to_target_spec(desired), force = force }) end)
  end
end

local function reverse_rich_upgrade(entry, back, force, from, to)
  for i = from, math.min(to, #entry.list) do
    local rec = entry.list[i]
    if rec.is_ghost then
      local desired = back and rec.from or rec.to
      local expected = back and rec.to or rec.from
      local surf = surface_of(rec.surface)
      local g = (rec.e and rec.e.valid and rec.e.type == "entity-ghost") and rec.e or nil
      if not g and surf then
        for _, cand in ipairs(surf.find_entities_filtered({
          position = rec.position, radius = 0.25, type = "entity-ghost", force = force,
        })) do
          if cand.valid and math.abs(cand.position.x - rec.position.x) < 0.1
              and math.abs(cand.position.y - rec.position.y) < 0.1 then
            g = cand
            if expected and cand.ghost_name == expected.name then
              break
            end
          end
        end
      end
      if g and g.valid and desired then
        if g.ghost_name ~= desired.name or quality_name(g) ~= (desired.quality or "normal") then
          -- In place: it stays the same ghost, with its modules, wires, filters and the rest (2.1.28, measured). No
          -- event says so.
          local ok, done = pcall(function() return g.order_upgrade({ target = to_target_spec(desired), force = force }) end)
          if ok and done and g.valid then
            rec.e = g
            tracker.everyone(tracker.changed, g)
          end
        end
      elseif surf and desired then
        -- Robots may have already built the ghost into a real building: order an upgrade on it.
        local now_e = find_upgraded_entity(surf, rec.position, force, expected, desired)
        if now_e then
          apply_upgrade_state(now_e, desired, force)
          rec.e = now_e
        end
      end
    else
      local desired, expected
      if rec.cancel then
        desired = back and rec.prev or rec.from
        expected = back and rec.from or rec.prev
      else
        desired = back and (rec.prev or rec.from) or rec.to
        expected = back and rec.to or (rec.prev or rec.from)
      end
      local e = (rec.e and rec.e.valid) and rec.e or nil
      if not e then
        e = find_upgraded_entity(surface_of(rec.surface), rec.position, force, expected, desired)
        if e then
          rec.e = e
        end
      end
      if e and e.valid then
        if desired then
          apply_upgrade_state(e, desired, force)
        else
          pcall(function() e.cancel_upgrade(force) end)
        end
      end
    end
  end
end

local function restore_from_bp(surface, force, pos, data)
  local stack = scratch()
  local ok_imp, res = pcall(function() return stack.import_stack(data) end)
  if not ok_imp or res == 1 then
    stack.clear()
    return nil
  end
  local ok_b, ghosts = pcall(function()
    return build_blueprint(stack, {
      surface = surface,
      force = force,
      position = { pos.x, pos.y },
      build_mode = defines.build_mode.normal,
      raise_built = true,
    })
  end)
  stack.clear()
  if ok_b and ghosts and ghosts[1] and ghosts[1].valid then
    return ghosts[1]
  end
  return nil
end

-- Whether a tile the action took from under `rec` is still gone (landfill, a platform's foundation): tiles come back
-- after the entities, and as ghosts, so a check now would lose what stood on them.
local function ground_gone(surface, tiles, rec)
  local proto = prototypes.entity[rec.ghost_name or rec.name]
  local half = proto and math.max(proto.tile_width or 1, proto.tile_height or 1) / 2 or 0.5
  local x, y = rec.position.x, rec.position.y
  for _, t in ipairs(tiles or {}) do
    if t.x < x + half and t.x + 1 > x - half and t.y < y + half and t.y + 1 > y - half then
      local ok, now = pcall(surface.get_tile, t.x, t.y)
      if ok and now and now.valid and now.name ~= t.name then
        return true
      end
    end
  end
  return false
end

local function restore_decon_entity(surface, force, rec, tiles)
  local target_name = rec.ghost_name or rec.name
  if rec.is_tile_ghost then
    local tx, ty = math.floor(rec.position.x), math.floor(rec.position.y)
    local ok_gt, t = pcall(surface.get_tile, tx, ty)
    if ok_gt and t and t.valid and t.name ~= target_name then
      local ok_hg, has = pcall(function() return t.has_tile_ghost(force) end)
      if not (ok_hg and has) then
        local ok_c, new_g = pcall(surface.create_entity, {
          name = "tile-ghost",
          inner_name = target_name,
          position = rec.position,
          force = force,
          raise_built = true,
        })
        if ok_c and new_g and new_g.valid then
          return new_g
        end
      end
    end
    return nil
  end
  -- Skip if a matching entity or ghost is already at that position (cancel its decon if marked).
  for _, existing in ipairs(surface.find_entities_filtered({
    position = rec.position, radius = 0.25, force = force,
  })) do
    if existing.valid and math.abs(existing.position.x - rec.position.x) < 0.1
        and math.abs(existing.position.y - rec.position.y) < 0.1 then
      if existing.name == target_name then
        pcall(function() existing.cancel_deconstruction(force) end)
        return existing
      elseif existing.type == "entity-ghost" and existing.ghost_name == target_name then
        return existing
      end
    end
  end
  if rec.bp and rec.bp ~= "" then
    local g = restore_from_bp(surface, force, rec.position, rec.bp)
    if g and g.valid then
      local bp_mismatch = (rec.quality and rec.quality ~= "normal" and quality_name(g) ~= rec.quality)
        or (rec.direction and rec.direction ~= 0 and g.direction ~= rec.direction)
      if not bp_mismatch and rec.recipe then
        local okr, gr = pcall(function() return g.get_recipe() end)
        if not (okr and gr and gr.name == rec.recipe) then
          bp_mismatch = true
        end
      end
      if bp_mismatch then
        g.destroy({ raise_destroy = true })
      else
        return g
      end
    end
  end
  local spec = {
    name = "entity-ghost",
    inner_name = target_name,
    position = rec.position,
    direction = rec.direction or 0,
    force = force,
    raise_built = true,
  }
  if rec.quality and rec.quality ~= "normal" then
    spec.quality = rec.quality
  end
  if rec.underground_type then
    spec.type = rec.underground_type
  end
  if rec.mirror then
    spec.mirror = true
  end
  if not (ghost_fits(surface, spec) or ground_gone(surface, tiles, rec)) then
    return nil
  end
  local ok_c, new_g = pcall(surface.create_entity, spec)
  if ok_c and new_g and new_g.valid then
    if rec.recipe then
      local okg, gt = pcall(function() return new_g.ghost_type end)
      if okg and gt == "assembling-machine" then
        pcall(function() new_g.set_recipe(rec.recipe) end)
      end
    end
    return new_g
  end
  return nil
end

local function reverse_rich_decon(entry, back, force, from, to)
  local add = (entry.cancel == back) -- undoing a cancel puts marks back
  for i = from, math.min(to, #entry.list) do
    local rec = entry.list[i]
    local e = (rec.e and rec.e.valid) and rec.e or nil
    if e then
      if add then
        if e.type == "entity-ghost" or e.type == "tile-ghost" then
          e.destroy({ raise_destroy = true })
        else
          pcall(function() e.order_deconstruction(force) end)
        end
      elseif e.type ~= "entity-ghost" and e.type ~= "tile-ghost" then
        pcall(function() e.cancel_deconstruction(force) end)
      end
    elseif not add and (rec.is_ghost or rec.force_owned) then
      local surf = surface_of(rec.surface)
      if surf then
        local restored = restore_decon_entity(surf, force, rec, entry.tiles)
        if restored then
          rec.e = restored
        end
      end
    elseif add and (rec.is_ghost or rec.force_owned) then
      local surf = surface_of(rec.surface)
      local target_name = rec.ghost_name or rec.name
      if surf then
        for _, cand in ipairs(surf.find_entities_filtered({
          position = rec.position, radius = 0.25, force = force,
        })) do
          if cand.valid and math.abs(cand.position.x - rec.position.x) < 0.1
              and math.abs(cand.position.y - rec.position.y) < 0.1 then
            if (cand.type == "entity-ghost" or cand.type == "tile-ghost") and cand.ghost_name == target_name then
              cand.destroy({ raise_destroy = true })
              break
            elseif cand.name == target_name then
              pcall(function() cand.order_deconstruction(force) end)
              rec.e = cand
              break
            end
          end
        end
      end
    end
  end
  local tiles = entry.tiles or {}
  for i = math.max(from, #entry.list + 1), math.min(to, #entry.list + #tiles) do
    local trec = tiles[i - #entry.list]
    local surf = surface_of(trec.surface)
    if surf then
      local ok_gt, t = pcall(surf.get_tile, trec.x, trec.y)
      if ok_gt and t and t.valid then
        if t.name == trec.name then
          if add then
            pcall(function() t.order_deconstruction(force) end)
          else
            pcall(function() t.cancel_deconstruction(force) end)
          end
        elseif not add then
          local ok_hg, has = pcall(function() return t.has_tile_ghost(force) end)
          if not (ok_hg and has) then
            pcall(function()
              surf.create_entity({
                name = "tile-ghost",
                inner_name = trec.name,
                position = { x = trec.x + 0.5, y = trec.y + 0.5 },
                force = force,
                raise_built = true,
              })
            end)
          end
        else
          local ok_g, tghosts = pcall(function() return t.get_tile_ghosts(force) end)
          for _, tg in pairs(ok_g and tghosts or {}) do
            if tg.valid and tg.ghost_name == trec.name then
              tg.destroy({ raise_destroy = true })
            end
          end
        end
      end
    end
  end
end

-- How many parts undoing (`back`) or redoing the entry goes through; 1 for what goes in one piece.
function M.size(entry, back)
  if M.kinds[entry.what] or entry.what == "settings" or entry.what == "rotation" then
    return 1
  elseif entry.what == "blueprint" then
    return back and #entry.placed + #entry.marked or #(entry.parts or { 1 })
  end
  return #(entry.list or {}) + #(entry.tiles or {})
end

-- What part `i` of that costs: one, but for a blueprint placed again.
function M.weight(entry, back, i)
  local part = entry.what == "blueprint" and not back and entry.parts and entry.parts[i]
  return part and math.max(1, part.n or 1) or 1
end

-- Undoes (`back`) or redoes the entry's parts `from` to `to` (all without them).
function M.reverse(entry, back, from, to)
  local kind = M.kinds[entry.what]
  if kind then
    return kind(entry, back)
  end
  from, to = from or 1, to or M.size(entry, back)
  local force = entry.force
  if entry.what == "blueprint" then
    if back then
      for i = from, math.min(to, #entry.placed) do
        local e = placed_now(entry.placed[i])
        if e and e.valid then
          if e.type == "entity-ghost" or e.type == "tile-ghost" then
            e.destroy({ raise_destroy = true })
          else
            e.order_deconstruction(force)
          end
        end
      end
      for i = math.max(from, #entry.placed + 1), math.min(to, #entry.placed + #entry.marked) do
        local e = entry.marked[i - #entry.placed]
        if e.valid then
          e.cancel_deconstruction(force)
        end
      end
    else
      if from == 1 then
        entry.placed, entry.marked = {}, {}
      end
      local parts = entry.parts or { { data = entry.data, spec = entry.spec } } -- (a save from before `parts`)
      for i = from, math.min(to, #parts) do
        rebuild_part(entry, parts[i], force)
      end
    end
  elseif entry.what == "settings" then
    apply_snapshot(entry, back and entry.before or entry.after)
  elseif entry.what == "rotation" then
    if entry.e.valid then
      local r = entry.reverse
      if back then
        r = not r
      end
      entry.e.rotate({ reverse = r })
      tracker.everyone(tracker.rotated, entry.e)
    end
  elseif entry.rich and entry.upgrade then
    reverse_rich_upgrade(entry, back, force, from, to)
  elseif entry.rich then
    reverse_rich_decon(entry, back, force, from, to)
  else -- marks
    local add = (entry.cancel == back) -- undoing a cancel puts marks back
    for i = from, math.min(to, #entry.list) do
      local rec = entry.list[i]
      local e = rec.e
      if e.valid then
        if entry.upgrade then
          if add and rec.target then
            pcall(function() e.order_upgrade({ target = rec.target, force = force }) end)
          elseif not add then
            e.cancel_upgrade(force)
          end
        elseif add then
          e.order_deconstruction(force)
        else
          e.cancel_deconstruction(force)
        end
      end
    end
  end
end

-- Set by area_jobs.lua: fn(entry, back) -> true when it takes the undo or redo on (a long one, or one that has to wait
-- for what is still being marked).
M.later = nil

local function step(entry, back)
  if not (M.later and M.later(entry, back)) then
    M.reverse(entry, back)
  end
end

-- {h}: undoes that entry.
function M.undo(cmd)
  local h = state()
  local entry = h.entries[math.floor(tonumber(cmd.h) or 0)]
  if not entry then
    return puppet.refuse_any("That can no longer be undone")
  end
  h.stroke = nil -- a drag still going on starts an entry of its own
  step(entry, true)
end

-- {h}: does it again.
function M.redo(cmd)
  local h = state()
  local entry = h.entries[math.floor(tonumber(cmd.h) or 0)]
  if not entry then
    return puppet.refuse_any("That can no longer be redone")
  end
  h.stroke = nil
  step(entry, false)
end

return M
