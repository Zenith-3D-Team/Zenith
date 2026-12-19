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
local puppet = require("scripts.puppet")

local M = {}

local KEEP = 100 -- entries kept; older ones can no longer be undone
-- A drag's entry takes at most this many parts (tiles) before the drag starts another.
local STROKE_MAX = 10000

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

local function tell(id, entry)
  local n, nm = summary(entry)
  transport.send_reliable_priority({ t = "hist", h = id, what = entry.what, n = n, nm = nm })
end

-- Stores an entry and tells the client its id. `what` names it for the client's messages.
function M.record(entry)
  local h = state()
  local id = h.next
  h.next = id + 1
  h.entries[id] = entry
  h.entries[id - KEEP] = nil
  tell(id, entry)
  return id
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
    tell(s.id, last)
    return s.id
  end
  local id = M.record(entry)
  h.stroke = stroke and { st = stroke, what = entry.what, id = id } or nil
  return id
end

local function valid(list)
  local out = {}
  for _, e in pairs(list or {}) do
    if e.valid then
      out[#out + 1] = e
    end
  end
  return out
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
      local okq, qn = pcall(function() return type(quality) == "table" and quality.name or tostring(quality) end)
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

---------------------------------------------------------------------------------------------
-- Recording

-- After build_blueprint: the ghosts it made (with what they stand for, so robots having built
-- one doesn't lose it) and the trees, rocks and buildings it marked for deconstruction.
function M.blueprint(c, ghosts, marked, data, spec)
  if #ghosts == 0 and #marked == 0 then
    return
  end
  local placed = {}
  for _, g in pairs(ghosts) do
    if g.valid then
      local name = g.type == "entity-ghost" and g.ghost_name or g.name
      placed[#placed + 1] = { e = g, name = name, position = g.position, surface = g.surface.index }
    end
  end
  M.record({ what = "blueprint", force = c.force.name, placed = placed, marked = marked, data = data, spec = spec })
end

-- Entities in an area that aren't marked for deconstruction (or upgrade) yet, to compare after.
function M.unmarked(surface, area, upgrade)
  local out = {}
  for _, e in pairs(surface.find_entities_filtered({ area = area })) do
    local marked = upgrade and e.to_be_upgraded() or (not upgrade and e.to_be_deconstructed())
    if not marked then
      out[#out + 1] = e
    end
  end
  return out
end

function M.marked(surface, area, upgrade)
  local out = {}
  for _, e in pairs(surface.find_entities_filtered({ area = area })) do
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
  if ok and type(tile_protos) == "table" then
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
function M.upgrade_snapshot(surface, area)
  local out = {}
  for _, e in ipairs(surface.find_entities_filtered({ area = area })) do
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
function M.decon_snapshot(c, surface, area, cancel)
  local force = c.force
  local ents = {}
  local ghost_bps = 0
  for _, e in ipairs(surface.find_entities_filtered({ area = area })) do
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
      if not cancel and is_entity_ghost and e.force == force and ghost_bps < DECON_BP_CAP then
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
  return { ents = ents, tiles = tiles }
end

-- Q9: compares `before` against the surface after `deconstruct_area` / `cancel_deconstruct_area`
-- (or Ctrl+X cut) and records entities that flipped marks, ghosts that were destroyed, and tiles
-- whose deconstruction marks changed.
function M.decon_finish(c, surface, before, cancel)
  if not before then
    return
  end
  local force = c.force
  local changed = {}
  local bp_count = 0
  for _, snap in ipairs(before.ents or {}) do
    if snap.e.valid then
      local ok_m, now_marked = pcall(function() return snap.e.to_be_deconstructed() end)
      now_marked = (ok_m and now_marked == true) or false
      if now_marked ~= snap.was_marked and now_marked ~= cancel then
        local bp = snap.bp
        if not cancel and not bp and snap.force_owned and not snap.is_ghost and bp_count < DECON_BP_CAP then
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
  if #changed > 0 or #changed_tiles > 0 then
    M.record({
      what = (cancel and "cancel " or "") .. "deconstruction",
      force = force.name,
      upgrade = false,
      cancel = cancel,
      rich = true,
      list = changed,
      tiles = #changed_tiles > 0 and changed_tiles or nil,
    })
  end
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

function M.settings(c, e, before, after)
  if before ~= "" and after ~= "" then
    M.record({ what = "settings", force = c.force.name, e = e, name = e.name, position = e.position,
      surface = e.surface.index, before = before, after = after })
  end
end

function M.rotate(e, reverse)
  M.record({ what = "rotation", force = e.force.name, e = e, reverse = reverse })
end

-- How far a blueprint reaches from where it is placed, whichever way it is turned (tiles).
local function reach_of(bp)
  local r = 1
  local ok, entities = pcall(function() return bp.get_blueprint_entities() end)
  for _, e in pairs(ok and entities or {}) do
    r = math.max(r, math.abs(e.position.x), math.abs(e.position.y))
  end
  local ok_t, tiles = pcall(function() return bp.get_blueprint_tiles() end)
  for _, t in pairs(ok_t and tiles or {}) do
    r = math.max(r, math.abs(t.position.x), math.abs(t.position.y))
  end
  return r + 6
end

-- Builds a blueprint stack as a player would, remembering it for undo. `mode`: a defines.build_mode.
function M.place(c, bp, position, direction, mode)
  local r = reach_of(bp)
  local area = { { position[1] - r, position[2] - r }, { position[1] + r, position[2] + r } }
  local before = M.unmarked(puppet.surface(c), area, false)
  local ghosts
  tracker.deconstructing(puppet.surface(c), area, c.force, function()
    ghosts = bp.build_blueprint({
      surface = puppet.surface(c), force = c.force, position = position, direction = direction,
      build_mode = mode, raise_built = true,
    })
  end)
  local marked = {}
  for _, e in pairs(before) do
    if e.valid and e.to_be_deconstructed() then
      marked[#marked + 1] = e
    end
  end
  local ok, data = pcall(function() return bp.export_stack() end)
  M.blueprint(c, ghosts, marked, ok and data or nil, { surface = puppet.surface(c).index, position = position,
    direction = direction, mode = mode, area = area })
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
  pcall(function()
    stack.build_blueprint({ surface = e.surface, force = e.force, position = e.position,
      build_mode = defines.build_mode.forced, raise_built = true })
  end)
  stack.clear()
  tracker.changed(e)
  return true
end

-- What an entry's ghosts became: still a ghost, or a building the robots finished.
local function placed_now(rec)
  if rec.e.valid then
    return rec.e
  end
  local surface = game.get_surface(rec.surface)
  return surface and surface.find_entity(rec.name, rec.position) or nil
end

local function rebuild_blueprint(c, entry)
  local stack = scratch()
  if stack.import_stack(entry.data) == 1 then
    return
  end
  local spec = entry.spec
  local surface = game.get_surface(spec.surface)
  local before = surface and M.unmarked(surface, spec.area, false) or {}
  local ok, ghosts = pcall(function()
    return stack.build_blueprint({ surface = surface, force = c.force, position = spec.position, direction = spec.direction,
      build_mode = spec.mode, raise_built = true })
  end)
  stack.clear()
  entry.placed = {}
  for _, g in pairs(ok and ghosts or {}) do
    if g.valid then
      local name = g.type == "entity-ghost" and g.ghost_name or g.name
      entry.placed[#entry.placed + 1] = { e = g, name = name, position = g.position, surface = g.surface.index }
    end
  end
  entry.marked = {}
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

local function reverse_rich_upgrade(entry, back, force)
  for _, rec in ipairs(entry.list or {}) do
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
          local pos = { x = g.position.x, y = g.position.y }
          local dir = g.direction
          local utype, recipe, mirror = read_entity_extras(g, g.ghost_type)
          local gsurf = g.surface
          g.destroy({ raise_destroy = true })
          local spec = {
            name = "entity-ghost",
            inner_name = desired.name,
            position = pos,
            direction = dir,
            force = force,
            raise_built = true,
          }
          if desired.quality and desired.quality ~= "normal" then
            spec.quality = desired.quality
          end
          if utype then
            spec.type = utype
          end
          if mirror then
            spec.mirror = true
          end
          local ok_c, new_g = pcall(gsurf.create_entity, spec)
          if ok_c and new_g and new_g.valid then
            if recipe then
              local okg, gt = pcall(function() return new_g.ghost_type end)
              if okg and gt == "assembling-machine" then
                pcall(function() new_g.set_recipe(recipe) end)
              end
            end
            rec.e = new_g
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
    return stack.build_blueprint({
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

local function restore_decon_entity(surface, force, rec)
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

local function reverse_rich_decon(entry, back, force)
  local add = (entry.cancel == back) -- undoing a cancel puts marks back
  for _, rec in ipairs(entry.list or {}) do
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
        local restored = restore_decon_entity(surf, force, rec)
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
  for _, trec in ipairs(entry.tiles or {}) do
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

local function reverse(entry, back)
  local kind = M.kinds[entry.what]
  if kind then
    return kind(entry, back)
  end
  local c = puppet.get()
  local force = entry.force
  if entry.what == "blueprint" then
    if back then
      for _, rec in pairs(entry.placed) do
        local e = placed_now(rec)
        if e and e.valid then
          if e.type == "entity-ghost" or e.type == "tile-ghost" then
            e.destroy({ raise_destroy = true })
          else
            e.order_deconstruction(force)
          end
        end
      end
      for _, e in pairs(valid(entry.marked)) do
        e.cancel_deconstruction(force)
      end
    elseif c and entry.data then
      rebuild_blueprint(c, entry)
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
      tracker.rotated(entry.e)
    end
  elseif entry.rich and entry.upgrade then
    reverse_rich_upgrade(entry, back, force)
  elseif entry.rich then
    reverse_rich_decon(entry, back, force)
  else -- marks
    local add = (entry.cancel == back) -- undoing a cancel puts marks back
    for _, rec in pairs(entry.list) do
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

-- {h}: undoes that entry.
function M.undo(cmd)
  local h = state()
  local entry = h.entries[math.floor(tonumber(cmd.h) or 0)]
  if not entry then
    return puppet.refuse_any("That can no longer be undone")
  end
  h.stroke = nil -- a drag still going on starts an entry of its own
  reverse(entry, true)
end

-- {h}: does it again.
function M.redo(cmd)
  local h = state()
  local entry = h.entries[math.floor(tonumber(cmd.h) or 0)]
  if not entry then
    return puppet.refuse_any("That can no longer be redone")
  end
  h.stroke = nil
  reverse(entry, false)
end

return M
