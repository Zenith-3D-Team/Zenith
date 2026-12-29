-- Renaming and deleting a space platform (client commands plat_name and plat_del), as Factorio's players do from the
-- surface list and the hub's window: only the force's own, and none somebody is on. A deletion is a countdown that
-- can be cancelled until it ends.
--
-- Everything here runs from on_udp_packet_received, which every peer replays alike.

local platforms = require("scripts.platforms")
local puppet = require("scripts.puppet")
local map = require("scripts.map")

local M = {}

local LONGEST = 100 -- bytes in a name

-- The first client's state, whichever is served now (session.lua sets it).
function M.first_state()
  return storage.f3d
end

-- The characters of every client, and of those that left and may come back.
local function characters()
  local out = {}
  local function add(s)
    if s and s.puppet and s.puppet.valid then
      out[#out + 1] = s.puppet
    end
  end
  add(M.first_state())
  for _, s in pairs(storage.f3d_extra or {}) do
    add(s)
  end
  for _, c in pairs(storage.f3d_parked or {}) do
    if c.valid then
      out[#out + 1] = c
    end
  end
  return out
end

-- Whether a character or player sits in a cargo pod bound for the platform.
local function flying_to(who, p, surface)
  local pod = puppet.pod(who)
  if not pod then
    return false
  end
  local ok, there = pcall(function()
    local dest = pod.cargo_pod_destination
    local station = dest.station
    return station and station.valid and station.surface == surface or dest.surface == surface or dest.space_platform == p
  end)
  return ok and there
end

-- Whether anybody is on the platform, in its hub or on the way there. A remote view of it isn't being there.
local function aboard(p)
  local surface = p.surface
  if not (surface and surface.valid) then
    return false -- (not built yet)
  end
  for _, c in ipairs(characters()) do
    local hub = puppet.hub(c)
    if c.surface == surface or hub and hub.surface == surface or flying_to(c, p, surface) then
      return true
    end
  end
  for _, player in pairs(game.players) do
    if player.physical_surface_index == surface.index or flying_to(player, p, surface)
        or flying_to(player.character, p, surface) then
      return true
    end
  end
  return surface.count_entities_filtered({ type = "character", limit = 1 }) > 0
end

local function who(c)
  local player = puppet.player_of(c)
  local client = storage.f3d.client
  return player and player.name or client and client.pn or "Zenith"
end

-- What the players in Factorio read about it, in their own language.
local function tell(force, key, name, by)
  force.print({ key, name, by })
end

-- {i, c? = 1: cancel}
function M.delete(cmd)
  local p, c = platforms.command_platform(cmd)
  if not p then
    return
  end
  local cancel = cmd.c == 1
  local running = p.scheduled_for_deletion ~= 0
  if cancel ~= running then
    platforms.send() -- somebody else was first: the client's list is out of date
    return
  end
  if not cancel and aboard(p) then
    puppet.refuse_any("Space platforms can't be deleted while passengers are on board.")
    return
  end
  local by = who(c)
  storage.f3d_deleted_by = storage.f3d_deleted_by or {}
  if cancel then
    p.cancel_deletion()
    storage.f3d_deleted_by[platforms.deleter_key(p)] = nil
    tell(c.force, "player-cancelled-platform-deletion", p.name, by)
  else
    storage.f3d_deleted_by[platforms.deleter_key(p)] = by
    tell(c.force, "player-deleted-platform", p.name, by)
    if platforms.DELETE_TICKS then
      p.destroy(platforms.DELETE_TICKS)
    else
      p.destroy()
    end
  end
  platforms.send()
  map.surfaces_now(c.force)
end

-- {i, n}
function M.rename(cmd)
  local p, c = platforms.command_platform(cmd)
  if not p then
    return
  end
  local name = cmd.n
  if type(name) ~= "string" or #name > LONGEST or name:find("%c") or not name:find("%S") then
    puppet.refuse_any("A platform's name has 1 to 100 characters")
    return
  end
  if p.name ~= name then
    p.name = name
  end
  platforms.send()
  map.surfaces_now(c.force)
end

return M
