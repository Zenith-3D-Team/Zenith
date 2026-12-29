-- Entity record serialization and wire-signature helpers for world.lua.
-- Reads game entities and writes `storage.f3d.stock_ghosts` for rolling stock ghosts.

local registry = require("scripts.registry")
local corpses = require("scripts.corpses")
local transport = require("scripts.transport")
local alt_mode = require("scripts.alt_mode")
local belt_switch = require("scripts.belt_switch")
local entity_ui = require("scripts.entity_ui")
local perf = require("scripts.perf")
local tree_looks = require("scripts.tree_looks")
local teams = require("scripts.map_teams")
local circuits = require("scripts.circuits")

local M = {}

local function fixed(v)
  return math.floor(v * 256 + 0.5)
end

-- Which sides a pipe connects on, as a bitmask: 1 north, 2 east, 4 south, 8 west. Only ordinary
-- connections to something (a pipe-to-ground's underground side isn't one).
local function pipe_mask(entity)
  local mask = 0
  local p = entity.position
  -- 2.1 has no LuaEntity.fluidbox: fluid boxes are counted by fluids_count.
  for i = 1, entity.fluids_count do
    for _, c in pairs(entity.get_fluid_box_pipe_connections(i) or {}) do
      if c.target and c.connection_type == "normal" then
        local dx, dy = c.target_position.x - p.x, c.target_position.y - p.y
        if math.abs(dy) >= math.abs(dx) then
          mask = bit32.bor(mask, dy < 0 and 1 or 4)
        else
          mask = bit32.bor(mask, dx > 0 and 2 or 8)
        end
      end
    end
  end
  return mask
end

-- Types whose colour the player sets (the client tints their paint with it).
local PAINTED = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true,
  ["train-stop"] = true, ["character-corpse"] = true }
local TURRET_TYPES = {
  ["ammo-turret"] = true, ["electric-turret"] = true, ["fluid-turret"] = true, ["artillery-turret"] = true,
}
M.TURRET_TYPES = TURRET_TYPES
M.TURRET_TYPE_LIST = { "ammo-turret", "electric-turret", "fluid-turret", "artillery-turret" }

-- Lightweight lamp colour hint for chunk snapshots (same encoding as movers.lua's `lc`),
-- returning 0xRRGGBB or -1 for Factorio's plain white.
local function lamp_color_rgb(e)
  local c
  local okb, cb = pcall(function() return e.get_control_behavior() end)
  if okb and cb then
    local okc, v = pcall(function() return cb.use_colors and cb.color or nil end)
    c = okc and v or nil
  end
  if type(c) ~= "table" then
    local okc, v = pcall(function() return e.color end)
    c = okc and v or nil
  end
  if type(c) ~= "table" then
    return -1
  end
  local r, g, b = tonumber(c.r or c[1]) or 1, tonumber(c.g or c[2]) or 1, tonumber(c.b or c[3]) or 1
  local scale = (r > 1 or g > 1 or b > 1) and 1 or 255
  local function part(v)
    return math.max(0, math.min(255, math.floor(v * scale + 0.5)))
  end
  local R, G, B = part(r), part(g), part(b)
  if R == 255 and G == 255 and B == 255 then
    return -1
  end
  return R * 65536 + G * 256 + B
end

-- Snapshot hint for distant lamps past `focus.r`: bit 0 powered/connected, bit 1 Always on, plus
-- optional `lc` (0xRRGGBB) when non-white. Omitted on unpowered/unplugged/disabled lamps.
local function lamp_extra(entity)
  local status = entity.status
  local net = entity.electric_network_id
  local st = defines.entity_status
  local powered = net ~= nil and status ~= st.no_power and status ~= st.not_plugged_in_electric_network
    and status ~= st.disabled_by_control_behavior
  if not powered then
    return nil
  end
  local oka, ao = pcall(function() return entity.always_on end)
  local out = { lp = (oka and ao == true) and 3 or 1 }
  local okc, col = pcall(lamp_color_rgb, entity)
  if okc and col and col >= 0 then
    out.lc = col
  end
  return out
end

-- Snapshot hint for distant rail signals past `focus.r`: 1 green, 2 yellow, 3 red, 4 blue
-- (same encoding as movers.lua's `st`), so signals glow and tint accurately at any view distance.
local sig_state_names, chain_state_names
local function signal_colour(entity)
  if not sig_state_names then
    sig_state_names = {}
    for k, v in pairs(defines.signal_state or {}) do
      sig_state_names[v] = k
    end
  end
  local ok, state = pcall(function() return sig_state_names[entity.signal_state] end)
  if ok and state == "reserved" then
    return 2
  end
  if entity.type == "rail-chain-signal" then
    if not chain_state_names then
      chain_state_names = {}
      for k, v in pairs(defines.chain_signal_state or {}) do
        chain_state_names[v] = k
      end
    end
    local ok2, chain = pcall(function() return chain_state_names[entity.chain_signal_state] end)
    if ok2 and chain == "partially_open" then
      return 4
    elseif ok2 and chain == "none_open" then
      return 3
    end
  end
  if ok and (state == "closed" or state == "reserved_by_circuit_network") then
    return 3
  end
  return 1
end

-- B6: whether a drop arrow's entity is flipped (2.1's `mirroring`): which lane its drop goes to where
-- it lands right between a belt's two (LuaEntity.get_item_insert_specification's `mirrored`), and a
-- burner drill's drop the other side. Crafting machines carry it too (`mi`): a flipped recycler has its own
-- pictures, and any flipped one's pipes leave on the other side. So do a flipped storage tank's, on its other two
-- corners (fluid_mix.gd).
local function mirrored(entity)
  return entity.mirroring
end
local DROP_MIRROR = { inserter = true, ["mining-drill"] = true, furnace = true, ["assembling-machine"] = true,
  ["storage-tank"] = true }

-- Whether a ghost stands for something destroyed whose wreck still lies there (2.1's created_by_corpse):
-- Factorio shows the wreck with a small mark then, not the ghost.
local function wreck_of(entity)
  local corpse = entity.created_by_corpse
  return corpse ~= nil and corpse.valid
end

-- A land mine not armed yet: the ticks until it is (Factorio arms it LuaEntity.timeout after it was placed). An
-- enemy's, which Factorio draws nearly buried once armed: -1 - those ticks, so -1 when it is armed. nil: armed.
local function mine_state(entity)
  local left = entity.armed and 0 or math.max(entity.timeout, 1)
  local own = teams.own_force(storage.f3d)
  if own ~= entity.force and own.is_enemy(entity.force) then
    return -1 - left
  end
  return left > 0 and left or nil
end

-- A pump the game has joined to rails up on supports (2.1's `pump_output_rail_targets`, `pump_input_rail_targets`):
-- 1 its front, 2 its back, added up. The client can't work that out from the prototypes, as it does for rails on the
-- ground (wagon_arms.gd): nothing published says how the game measures to a wagon up there.
local function elevated_among(rails)
  for _, rail in pairs(rails) do
    if string.sub(rail.type, 1, 9) == "elevated-" then
      return true
    end
  end
  return false
end

local function elevated_ends(pump)
  return (elevated_among(pump.pump_output_rail_targets) and 1 or 0) + (elevated_among(pump.pump_input_rail_targets) and 2 or 0)
end

local function extra_of_type(entity, t)
  if DROP_MIRROR[t] then
    local ok, m = pcall(mirrored, entity)
    return (ok and m) and { mi = 1 } or nil
  end
  if registry.is_pipe(t) then
    local ok, mask = pcall(pipe_mask, entity)
    return ok and { pc = mask } or nil
  end
  if t == "pump" then
    local ok, ends = pcall(elevated_ends, entity)
    return ok and ends > 0 and { er = ends } or nil
  end
  if t == "transport-belt" then
    return { s = string.sub(entity.belt_shape, 1, 1) }
  elseif t == "underground-belt" then
    return { u = string.sub(entity.belt_to_ground_type, 1, 1) }
  elseif t == "linked-belt" then
    return { u = string.sub(entity.linked_belt_type, 1, 1) }
  elseif t == "corpse" or t == "rail-remnants" then
    -- What the remnants were (the client draws its model broken).
    local of = registry.remnant_of(entity.name)
    if of == 0 then
      local was = corpses.wreck_of(entity)  -- a mod's building that leaves shared remnants
      of = was and registry.entity_id(was) or 0
    end
    return of and { rm = of } or nil
  elseif t == "resource" then
    return { a = entity.amount }
  elseif t == "tree" then
    local tv = tree_looks.extra(entity)
    return tv and { tv = tv } or nil
  elseif t == "entity-ghost" then
    local out = { gh = registry.entity_id(entity.ghost_name) }
    local gt = entity.ghost_type
    if gt == "underground-belt" then
      out.u = string.sub(entity.belt_to_ground_type, 1, 1)
    elseif gt == "linked-belt" then
      local ok, lbt = pcall(function() return entity.linked_belt_type end)
      if ok and type(lbt) == "string" and lbt ~= "" then
        out.u = string.sub(lbt, 1, 1)
      end
    elseif registry.is_pipe(gt) then
      local ok, mask = pcall(pipe_mask, entity)
      if ok and mask then
        out.pc = mask
      end
    elseif DROP_MIRROR[gt] then
      local ok, m = pcall(mirrored, entity)
      if ok and m then
        out.mi = 1
      end
    end
    local okw, wreck = pcall(wreck_of, entity)
    if okw and wreck then
      out.wk = 1
    end
    return out
  elseif t == "tile-ghost" then
    return { tg = registry.tile_id(entity.ghost_name) }
  elseif t == "train-stop" then
    return { n = entity.backer_name }
  elseif circuits.OPERATION[t] then
    local op = circuits.operation(entity)
    return op and { op = op } or nil
  elseif t == "land-mine" then
    local ok, lm = pcall(mine_state, entity)
    return ok and lm and { lm = lm } or nil
  elseif t == "cliff" then
    -- Which piece of a cliff chain this is ("west-to-east", "none-to-north", ...).
    return { co = entity.cliff_orientation }
  elseif t == "lamp" then
    local ok, lp = pcall(lamp_extra, entity)
    return ok and lp or nil
  elseif t == "rail-signal" or t == "rail-chain-signal" then
    local ok, sg = pcall(signal_colour, entity)
    local out = (ok and sg and sg >= 1 and sg <= 4) and { sg = sg } or nil
    -- On elevated rails (el = 1): the client stands it at the elevated track's height.
    local okl, elevated = pcall(function() return entity.rail_layer == defines.rail_layer.elevated end)
    if okl and elevated then
      out = out or {}
      out.el = 1
    end
    return out
  end
  return nil
end

-- (map_teams.lua) The part of a record that is a building's own form as it stands: a belt's bend, a pipe's sides,
-- an underground's end. No state, contents or settings; nil for most.
local SHAPED = { ["transport-belt"] = true, ["underground-belt"] = true, ["linked-belt"] = true }
function M.shape(entity, t)
  if SHAPED[t] or DROP_MIRROR[t] or registry.is_pipe(t) then
    return extra_of_type(entity, t)
  elseif t == "rail-signal" or t == "rail-chain-signal" then
    local x = extra_of_type(entity, t)
    return x and x.el and { el = 1 } or nil
  end
  return nil
end

local function quality_of(entity)
  return entity.quality.name
end

-- Marked for deconstruction (d = 1) or for an upgrade (up = the target's prototype id, upq = target quality when not normal).
local function marks(entity)
  local out
  if entity.to_be_deconstructed() then
    out = { d = 1 }
  end
  if entity.to_be_upgraded() then
    local ok, target, qual = pcall(function() return entity.get_upgrade_target() end)
    if ok and target then
      out = out or {}
      out.up = registry.entity_id(target.name)
      if qual and qual.name and qual.name ~= "normal" then
        out.upq = qual.name
      end
    end
  end
  return out
end

-- Every entity has a first wire connector for a kind of wire (a pole's, a chest's, a combinator's input, a
-- power switch's left); only these types have a second one too (the output, the right). Connector ids of
-- different types overlap (a combinator's input is circuit_red), so the client gets one bit an end.
local TWO_CONNECTORS = {
  ["arithmetic-combinator"] = true, ["decider-combinator"] = true, ["selector-combinator"] = true,
  ["power-switch"] = true,
}
M.TWO_CONNECTORS = TWO_CONNECTORS

local KIND_KEYS = { "w", "r", "g" }
local KIND_OF = { w = 0, r = 1, g = 2 }
local FAR_WIRE = 9 -- tiles: only poles that reach further say where a wire's far end is (`wf`)

-- Wire type -> its key in a record; the ids of second connectors; the origin of wires the player sees
-- (a script's and the ones between radars are hidden in Factorio too).
local WIRE_KEYS, SECOND, PLAYER_WIRE
local function wire_defines()
  if not WIRE_KEYS then
    WIRE_KEYS = { [defines.wire_type.copper] = "w", [defines.wire_type.red] = "r", [defines.wire_type.green] = "g" }
    local ids = defines.wire_connector_id
    SECOND = { [ids.combinator_output_red] = true, [ids.combinator_output_green] = true, [ids.power_switch_right_copper] = true }
    PLAYER_WIRE = defines.wire_origin.player
  end
  return WIRE_KEYS, SECOND, PLAYER_WIRE
end
M.wire_defines = wire_defines

-- From prototypes alone, so module-local is fine.
local long_poles = {}
local function long_pole(entity)
  local name = entity.name
  local long = long_poles[name]
  if long == nil then
    local ok, reach = pcall(function() return entity.prototype.get_max_wire_distance() end)
    long = ok and type(reach) == "number" and reach > FAR_WIRE
    long_poles[name] = long
  end
  return long
end

-- Adds [n, dx, dy, prototype id] to `wf` for a wire to another chunk more than FAR_WIRE away.
local function add_far_end(wf, n, entity, owner)
  local p, o = entity.position, owner.position
  local dx, dy = o.x - p.x, o.y - p.y
  if dx * dx + dy * dy <= FAR_WIRE * FAR_WIRE
      or math.floor(p.x / 32) == math.floor(o.x / 32) and math.floor(p.y / 32) == math.floor(o.y / 32) then
    return wf
  end
  local name = owner.name
  if name == "entity-ghost" or owner.surface.index ~= entity.surface.index or teams.hides(owner) then
    return wf
  end
  wf = wf or {}
  local i = #wf
  wf[i + 1], wf[i + 2], wf[i + 3], wf[i + 4] = n, fixed(o.x) - fixed(p.x), fixed(o.y) - fixed(p.y), registry.entity_id(name)
  return wf
end

-- Copper and circuit wires from this entity (of type `t`), by the unit numbers at their other end:
-- {w = copper, r = red, g = green}, or nil without any. 2.x keeps wires on wire connectors.
-- `wn`: at * 12 + kind * 4 + far * 2 + own for each wire not from a first to a first connector (`at`: its place
-- in that kind's list from 0; far, own: 1 for the second connector). `wf`: see add_far_end, n = at * 3 + kind.
-- So nothing may reorder the lists on their way to the client.
-- Wires hidden in Factorio are left out unless `all`; the second result says whether a hidden one is a circuit
-- wire: it can still switch the entity (belt_switch.lua, alt_mode.lua).
local function wires(entity, t, all)
  local keys, second, player = wire_defines()
  local two = TWO_CONNECTORS[t]
  local long = t == "electric-pole" and long_pole(entity)
  local out, wn, wf, hidden
  for id, connector in pairs(entity.get_wire_connectors(false)) do
    local key = keys[connector.wire_type]
    for _, connection in pairs(connector.connections) do
      local target, origin = connection.target, connection.origin
      local owner = target.owner
      local unit = owner.unit_number
      if key and unit and not (all or origin == nil or origin == player) then
        hidden = hidden or key ~= "w"
      elseif key and unit then
        out = out or {}
        local list = out[key] or {}
        out[key] = list
        local at = #list
        list[at + 1] = unit
        if two then
          local code = (second[target.wire_connector_id] and 2 or 0) + (second[id] and 1 or 0)
          if code > 0 then
            wn = wn or {}
            wn[#wn + 1] = at * 12 + KIND_OF[key] * 4 + code
          end
        elseif long then
          wf = add_far_end(wf, at * 3 + KIND_OF[key], entity, owner)
        end
      end
    end
  end
  if out then
    out.wn, out.wf = wn, wf
  end
  return out, hidden
end

-- The entity's wires as a string, to notice when one is added, removed or moved to another connector (no
-- event for that), hidden ones too. tracker.lua's fast_wire_signature gives the same string.
function M.wire_signature(entity)
  local t = entity.type
  local ok, w = pcall(wires, entity, t, true)
  if not ok or not w then
    return ""
  end
  if TWO_CONNECTORS[t] then
    for _, key in ipairs(KIND_KEYS) do
      for i, unit in ipairs(w[key] or {}) do
        w[key][i] = unit * 4
      end
    end
    for _, n in ipairs(w.wn or {}) do
      local list, i = w[KIND_KEYS[math.floor(n / 4) % 3 + 1]], math.floor(n / 12) + 1
      list[i] = list[i] + n % 4
    end
  end
  local parts = {}
  for _, key in ipairs(KIND_KEYS) do
    local units = w[key] or {}
    table.sort(units)
    parts[#parts + 1] = key .. table.concat(units, ",")
  end
  return table.concat(parts, ";")
end

-- Quality (2.x) only when it isn't normal, so most records stay short.
local function quality_extra(entity)
  local q = quality_of(entity)
  return q ~= "normal" and { q = q } or nil
end

-- Quality, marks and, for entities with a unit number, wires: the client draws a wire when
-- either end lists the other. Second: wires' own (a hidden circuit wire).
local function all_extras(entity, has_unit, t)
  local out = quality_extra(entity) or {}
  for k, v in pairs(marks(entity) or {}) do
    out[k] = v
  end
  local hidden
  if has_unit then
    local list
    list, hidden = wires(entity, t)
    for k, v in pairs(list or {}) do
      out[k] = v
    end
  end
  return out, hidden
end

-- What a record carries beyond its id, place and direction; painted things add their colour.
local function turret_color(entity)
  local ok_u, u = pcall(function() return entity.last_user end)
  if ok_u and u then
    local ok_uc, uc = pcall(function() return u.color end)
    if ok_uc and uc then
      return uc
    end
  end
  local s = storage.f3d
  local ok_un, unit = pcall(function() return entity.unit_number end)
  if ok_un and unit and s and s.turret_colors and s.turret_colors[unit] then
    return s.turret_colors[unit]
  end
  local ok_f, f = pcall(function() return entity.force end)
  if ok_f and f then
    local ok_fc, fc = pcall(function() return f.color end)
    if ok_fc and fc then
      return fc
    end
  end
  return nil
end

local function extra(entity, t)
  local x = extra_of_type(entity, t)
  if PAINTED[t] then
    -- The colour the player gave it (H21: trains and stops were drawn in their models' grey).
    local ok, c = pcall(function()
      -- A stop nobody painted still wears its prototype's red, as Factorio draws it.
      return entity.color or (t == "train-stop" and entity.prototype.color) or nil
    end)
    if ok and c then
      x = x or {}
      x.col = entity_ui.color_out(c)
    end
  elseif TURRET_TYPES[t] and perf.on("turret_color") then
    local c = turret_color(entity)
    if c then
      x = x or {}
      x.col = entity_ui.color_out(c)
    end
  end
  return x
end

-- Ghosts of rolling stock (issue #13). Their `direction` stays north whichever way they face, so
-- the record gets the nearest of 16 directions to their orientation. And a train the robots build
-- is a mover, never `add`ed, so the client can't drop its ghost on seeing it built there, as it
-- does for buildings: the ghost is registered for on_object_destroyed when it is sent, and its
-- going sends `del` (tracker.on_object_destroyed). Kept per client, in storage.f3d.stock_ghosts.
local STOCK = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }

local function stock_ghost(entity, rec)
  local ok, orientation = pcall(function() return entity.orientation end)
  if ok and type(orientation) == "number" then
    rec[5] = math.floor(orientation * 16 + 0.5) % 16
  end
  local s = storage.f3d
  local ok_reg, reg = pcall(script.register_on_object_destroyed, entity)
  if s and ok_reg and reg then
    s.stock_ghosts = s.stock_ghosts or {}
    s.stock_ghosts[reg] = { u = rec[1], p = rec[2], x = rec[3], y = rec[4], s = entity.surface.index }
  end
end

-- records_by_prototype (perf.lua): what a record needs of its entity's prototype, read once a name
-- ({type, id, natural}; from prototypes alone, so module-local is fine), not entity.type five or six
-- times a record. Natural entities (trees, rocks, ore, cliffs, fish: most of a chunk away from a base)
-- have no quality, upgrade or wires to read: only their deconstruction mark.
local NATURAL = { tree = true, ["simple-entity"] = true, resource = true, cliff = true, fish = true }
local proto_info = {}

local function info_of(entity)
  local name = entity.name
  local info = proto_info[name]
  if not info then
    local t = entity.type
    info = { t, registry.entity_id(name), NATURAL[t] or false }
    proto_info[name] = info
  end
  return info
end

local function natural_record(entity, info)
  local p = entity.position
  local t = info[1]
  local rec = { entity.unit_number or 0, info[2], fixed(p.x), fixed(p.y), entity.direction or 0 }
  local x = extra_of_type(entity, t)
  local ok, marked = pcall(entity.to_be_deconstructed)
  if ok and marked then
    x = x or {}
    x.d = 1
  end
  if x then
    rec[6] = x
  end
  return rec
end

-- [unit_number or 0, prototype id, x, y, direction, extra?]
-- Entities without a unit number (trees, rocks, ore) are identified by prototype + position.
local record_of
function M.record(entity)
  if perf.on("records_by_prototype") then
    local info = info_of(entity)
    if info[3] then
      return natural_record(entity, info)
    end
    return record_of(entity, info[1], info[2])
  end
  return record_of(entity, entity.type, registry.entity_id(entity.name))
end

record_of = function(entity, t, id)
  local p = entity.position
  local rec = { entity.unit_number or 0, id, fixed(p.x), fixed(p.y), entity.direction or 0 }
  if t == "entity-ghost" and STOCK[entity.ghost_type] then
    stock_ghost(entity, rec)
  end
  local x = extra(entity, t)
  -- Quality, marks and wires (2.x API) in one protected call: a record is made for every entity
  -- in a chunk snapshot, so this is the bridge's busiest path. If it fails, each is tried alone
  -- so one missing API doesn't lose the others.
  local ok, more, hidden_circuit = pcall(all_extras, entity, rec[1] ~= 0, t)
  if not ok then
    more, hidden_circuit = {}, nil
    for _, f in ipairs({ quality_extra, marks, rec[1] ~= 0 and wires or nil }) do
      local ok2, part, hidden = pcall(f, entity, t)
      if ok2 and f == wires then
        hidden_circuit = hidden
      end
      if ok2 and part then
        for k, v in pairs(part) do
          more[k] = v
        end
      end
    end
  end
  if more and next(more) then
    x = x or {}
    for k, v in pairs(more) do
      x[k] = v
    end
  end
  -- Alt-mode's icon (issue #9): with the record, so every loaded machine has it, no scanning.
  -- and its machine or pump arrows (part 2, extra.fa). Ghost drills over fluid-requiring ore also get fa/fc.
  local alt_t = t == "entity-ghost" and entity.ghost_type or t
  if (rec[1] ~= 0 or t == "entity-ghost") and alt_mode.TYPES[alt_t] then
    local icon, arrows, _, spr, dpm = alt_mode.state(entity)
    if icon then
      x = x or {}
      x.ai = icon
    end
    if dpm then
      x = x or {}
      x.dpm = dpm  -- a display panel's message, drawn over it (display_panel.lua)
    end
    if spr then
      x = x or {}
      x.spr = spr  -- a splitter's priorities, for Alt-mode's arrows
    end
    if arrows then
      x = x or {}
      x.fa = arrows
      -- Which fluid each connection takes or gives (L10).
      x.fc = alt_mode.connections(entity)
    end
    if rec[1] ~= 0 and t ~= "entity-ghost" then
      alt_mode.recorded(entity, icon, x, arrows, hidden_circuit)
    end
  end
  if rec[1] ~= 0 and belt_switch.TYPES[t] then
    belt_switch.recorded(entity, x, hidden_circuit)
  end
  if x then
    rec[6] = x
  end
  return rec
end

-- A record as JSON text (chunk_text, perf.lua): its five numbers (integers all) by table.concat, its
-- extras key by key (transport.json_object). Read by the client as what helpers.table_to_json wrote,
-- at a tenth of the cost.
local concat = table.concat
function M.record_text(rec)
  local x = rec[6]
  if x then
    return "[" .. concat(rec, ",", 1, 5) .. "," .. transport.json_object(x) .. "]"
  end
  return "[" .. concat(rec, ",", 1, 5) .. "]"
end

return M
