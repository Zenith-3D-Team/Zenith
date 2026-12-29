-- Red, green and copper wires, as Factorio's wire tools make them (Alt+R / Alt+G / Alt+C): click
-- one entity, then another, to connect them; the same pair again disconnects them. Shift+click on
-- a pole removes its copper cables, or when it has none its red and green wires
-- (`/f3d-perf pole_clear_circuit off`: never those). In 2.x wires cost nothing; the shortcuts need their research
-- (electronics for copper, circuit network for red and green), as in Factorio.
--
-- Commands run from on_packet, which every peer replays in the same order.
--
-- QOL U1: as Factorio 2.0's undo has wire-added and wire-removed actions, each wire made or taken
-- away (and a pole's cables removed, as one action) is an undo entry (history.lua, `wire` /
-- `wire removal`): undo takes the wire away again or puts it back, redo the other way.
-- `/f3d-perf undo_wires_tiles off`: not remembered, as before.

local puppet = require("scripts.puppet")
local world = require("scripts.world")
local transport = require("scripts.transport")
local history = require("scripts.history")
local perf = require("scripts.perf")

local M = {}

local COMBINATORS = { ["arithmetic-combinator"] = true, ["decider-combinator"] = true, ["selector-combinator"] = true }
local RESEARCH = { w = "electronics", r = "circuit-network", g = "circuit-network" }
-- Factorio's words for the wires in its undo tooltips ([gui-undo-redo-wire-type]).
local WIRE_NAMES = { w = "copper", r = "red", g = "green" }

-- Which of the entity's connectors a click at (mx, my) means: a combinator's output is on the side
-- it faces, its input the other; a power switch has a copper connector on each side.
function M.connector_id(e, kind, mx, my)
  local ids = defines.wire_connector_id
  local p = e.position
  if kind == "w" then
    if e.type == "power-switch" then
      return (mx or p.x) < p.x and ids.power_switch_left_copper or ids.power_switch_right_copper
    end
    return ids.pole_copper
  end
  if COMBINATORS[e.type] then
    local a = (e.direction or 0) / 16 * 2 * math.pi
    local along = ((mx or p.x) - p.x) * math.sin(a) - ((my or p.y) - p.y) * math.cos(a)
    if along > 0 then
      return kind == "r" and ids.combinator_output_red or ids.combinator_output_green
    end
    return kind == "r" and ids.combinator_input_red or ids.combinator_input_green
  end
  return kind == "r" and ids.circuit_red or ids.circuit_green
end

local function researched(c, kind)
  local ok, done = pcall(function() return c.force.technologies[RESEARCH[kind]].researched end)
  return not ok or done ~= false
end

-- Whether the character may change an entity's wires: its own force's, nobody's, and those of a force that lists
-- its own as a friend. (Factorio: enemy wires can't be changed, friends have unrestricted access to buildings.)
local function may_wire(c, e)
  local force = e.force
  return force == c.force or force.name == "neutral" or force.get_friend(c.force)
end

-- The entity at one end ({u, p, x, y, mx?, my?}), if the character can reach it and may wire it.
local function end_entity(c, ref)
  if type(ref) ~= "table" then
    return nil
  end
  local e = puppet.find_target(c.surface, ref)
  if not (e and e.valid) then
    puppet.refuse_any("Nothing to wire there")
    return nil
  end
  if not puppet.can_reach(c, e) then
    puppet.refuse("Out of reach")
    return nil
  end
  if not may_wire(c, e) then
    puppet.refuse_any("That belongs to another force")
    return nil
  end
  return e
end

local function resend_here(...)
  local s = storage.f3d
  local seen = {}
  for _, e in ipairs({ ... }) do
    if e.valid and e.unit_number and not seen[e.unit_number] then
      seen[e.unit_number] = true
      world.touched(e) -- (a copy of the chunk a client kept, or one being read now, has the old wires)
      if world.is_subscribed(e.surface, e.position) and not world.hidden(e) then
        local p = e.position
        transport.send_reliable_priority({ t = "upd", e = world.record(e) }, math.floor(p.x / 32), math.floor(p.y / 32))
        if s.wire_sigs then
          s.wire_sigs[e.unit_number] = world.wire_signature(e)
        end
      end
    end
  end
end

-- To every client: no event tells of a wire.
local function resend(...)
  world.everyone(resend_here, ...)
end

-- One end of a wire for its undo entry: the entity (and where it stood, should it be rebuilt) and
-- which of its connectors.
local function end_of(e, id)
  return { e = e, name = e.name, position = e.position, surface = e.surface.index, id = id }
end

local function remember(c, added, list)
  if #list > 0 and perf.on("undo_wires_tiles") then
    history.record({ what = added and "wire" or "wire removal", force = c.force.name, list = list })
  end
end

-- The connector an end names now: its entity, or one of the same name built where it stood. Nil where the character
-- may not wire it (any more).
local function connector_of(rec)
  local e = rec.e
  if not (e and e.valid) then
    local surface = game.get_surface(rec.surface)
    e = surface and surface.find_entity(rec.name, rec.position) or nil
  end
  local c = puppet.get()
  if not (e and e.valid) or c and not may_wire(c, e) then
    return nil
  end
  local ok, conn = pcall(function() return e.get_wire_connector(rec.id, true) end)
  return ok and conn or nil
end

-- Undo of an addition and redo of a removal take the wires away; the other two put them back.
local function reverse(entry, back)
  local connect = (entry.what == "wire") ~= back
  local touched = {}
  for _, w in ipairs(entry.list) do
    local ca, cb = connector_of(w.a), connector_of(w.b)
    if ca and cb then
      if not connect then
        ca.disconnect_from(cb)
      elseif not ca.is_connected_to(cb) then
        ca.connect_to(cb, false)
      end
      touched[#touched + 1] = ca.owner
      touched[#touched + 1] = cb.owner
    end
  end
  resend(table.unpack(touched))
end
history.kinds["wire"] = reverse
history.kinds["wire removal"] = reverse

-- {k = "r" | "g" | "w", a = {u, p, x, y, mx?, my?}, b = {...}}: connects the two ends, or
-- disconnects them if that wire is already there.
function M.wire(cmd)
  local c = puppet.get()
  local kind = cmd.k
  if not (c and RESEARCH[kind]) then
    return
  end
  if not researched(c, kind) then
    return puppet.refuse_any("Requires research: " .. (kind == "w" and "Electronics" or "Circuit network"))
  end
  local a = end_entity(c, cmd.a)
  local b = a and end_entity(c, cmd.b)
  if not b then
    return
  end
  local ida = M.connector_id(a, kind, (tonumber(cmd.a.mx) or 0) / 256, (tonumber(cmd.a.my) or 0) / 256)
  local idb = M.connector_id(b, kind, (tonumber(cmd.b.mx) or 0) / 256, (tonumber(cmd.b.my) or 0) / 256)
  local ca = a.get_wire_connector(ida, true)
  local cb = b.get_wire_connector(idb, true)
  if not (ca and cb) or ca == cb then
    return puppet.refuse_any(kind == "w" and "Copper wire connects electric poles and power switches" or "That can't take a circuit wire")
  end
  local added = not ca.is_connected_to(cb)
  local sound = "wire_disconnect"
  if not added then
    ca.disconnect_from(cb)
  else
    if not ca.can_wire_reach(cb) then
      return puppet.refuse_any("Wire can't reach that far")
    end
    if not ca.connect_to(cb, false) then
      return puppet.refuse_any("Can't connect these")
    end
    sound = "wire_connect_pole"
  end
  remember(c, added, { { a = end_of(a, ida), b = end_of(b, idb), nm = WIRE_NAMES[kind] } })
  resend(a, b)
  -- v032-snd-w2: Factorio's wire sound for what happened (UDP only).
  transport.send_now({ t = "ui_sfx", s = sound })
end

-- {u, p, x, y}: Factorio's "remove pole cables": every copper cable of a pole, or when it has none every
-- red and green wire. What the pole has now decides, not the client's record, which may be a moment old.
function M.clear(cmd)
  local c = puppet.get()
  if not c then
    return
  end
  local e = end_entity(c, cmd)
  if not e then
    return
  end
  if e.type ~= "electric-pole" then
    return puppet.refuse_any("Only electric poles have cables to remove")
  end
  local ids = defines.wire_connector_id
  local others, list = {}, {}
  local function clear(id, name)
    local conn = e.get_wire_connector(id, false)
    if not conn then
      return
    end
    for _, connection in pairs(conn.connections) do
      -- (A mod's or a radar's own wires stay: disconnect_all takes the player's.)
      if (connection.origin or defines.wire_origin.player) == defines.wire_origin.player then
        local target = connection.target
        others[#others + 1] = target.owner
        list[#list + 1] = { a = end_of(e, id), b = end_of(target.owner, target.wire_connector_id), nm = name }
      end
    end
    conn.disconnect_all()
  end
  clear(ids.pole_copper, WIRE_NAMES.w)
  if #list == 0 and perf.on("pole_clear_circuit") then
    clear(ids.circuit_red, WIRE_NAMES.r)
    clear(ids.circuit_green, WIRE_NAMES.g)
  end
  remember(c, false, list)
  resend(e, table.unpack(others))
  if #others > 0 then
    transport.send_now({ t = "ui_sfx", s = "wire_disconnect" })
  end
end

return M
