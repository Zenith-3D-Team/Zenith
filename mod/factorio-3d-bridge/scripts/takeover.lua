-- Taking over a save's own character on a headless server.
--
-- When a player disconnects, Factorio "logs off" their character: it leaves the world
-- (LuaPlayer::character is nil, get_associated_characters is empty), so nothing can walk or mine
-- with it. Its inventories, logistic requests, crafting queue and quickbar stay with the
-- LuaPlayer, which is a LuaControl and can still be read and written (checked in 2.1.23 on the
-- owner's save). So the bridge stands in for that player: its own character appears where the
-- player's was and the player's things move onto it. When the player connects again (with the
-- real game) everything moves back onto their character, and the bridge controls that one, as in
-- single-player.
--
-- Everything here runs from on_tick or from commands and events, and only touches storage, so
-- it stays deterministic in multiplayer.
--
-- Who a Zenith plays: the first of these that fits.
-- 1. The character it had, by the client's lasting id or its running session (session.lua place_client): its own
--    place, or the character that waits for it. One that waits for another id is nobody else's.
-- 2. The player somebody chose for this world: /f3d-player, or the f3d-player setting (M.choose).
-- 3. The player its hello names (`pn`: the account its PC's Factorio plays under), here or away.
-- 4. The player chosen for this world before, but nobody who is in the game under another name: that is somebody else.
-- 5. Nobody was chosen yet: the player of a save with only one, whatever their name; for a hello without a name the
--    one who was online last. Never one who is in the game.
-- 6. A new character. In a save that has players its Zenith is a visitor in the first place (`s.guest`): when one of the
--    save's own players comes, by the name of their hello, the place is theirs and the visitor goes on beside it with the
--    same character (session.lua guest_out).
-- A Zenith that says no name goes on with whom it stood in for when they join: it may be theirs (Ctrl+F9). It is told
-- (puppet.lua tell_shared).
-- 2 to 5 are the first client's: the bridge stands in for one player, further clients have characters of their own.
-- A world where the bridge plays a character of its own is by rule 1 that client's: a name in a hello takes that
-- character over only for a player who is in the game (puppet.lua claim).
--
-- Whoever isn't played any more keeps everything (puppet.lua let_go): a player's own character is only let go of, and
-- what a stand-in holds goes back to the player it stood in for.
--
-- A world Zenith made has no player of its own: the bridge plays its own character there. The player
-- who later joins with the client's own Factorio (Ctrl+F9) takes that character over (puppet.lua claim,
-- L13), and from then on is that world's player here, handed back and forth as a save's player is. So is the
-- player Factorio makes when that world is opened in single-player (puppet.lua played_alone).

local perf = require("scripts.perf")
local crash_site = require("crash-site") -- Factorio's own (core/lualib)

local M = {}

-- The armour last: see move_all.
local INVENTORIES = { "character_guns", "character_ammo", "character_trash", "character_main", "character_armor" }

-- Per-character bonuses a script may have set on the player's character (LuaControl).
local BONUSES = {
  "character_inventory_slots_bonus", "character_trash_slot_count_bonus", "character_crafting_speed_modifier",
  "character_mining_speed_modifier", "character_running_speed_modifier", "character_build_distance_bonus",
  "character_item_drop_distance_bonus", "character_reach_distance_bonus", "character_resource_reach_distance_bonus",
  "character_item_pickup_distance_bonus", "character_loot_pickup_distance_bonus",
  "character_maximum_following_robot_count_bonus", "character_health_bonus",
}

local function get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  if ok then
    return v
  end
  return nil
end

local function inventory(control, name)
  local id = defines.inventory[name]
  if not id then
    return nil
  end
  local ok, inv = pcall(control.get_inventory, id)
  return ok and inv or nil
end

-- Where things that don't fit go: on the ground at `at` (an entity), so nothing is lost.
local function spill(stack, at)
  if at and at.valid then
    pcall(function()
      at.surface.spill_item_stack({ position = at.position, stack = stack, enable_looted = true, allow_belts = false })
    end)
  end
end

-- Inserts a stack into `to` (its main inventory, or guns and ammo where they go) and spills
-- the rest at `ground`, then empties it.
local function give(stack, to, ground)
  local ok, n = pcall(to.insert, stack)
  n = ok and n or 0
  if n < stack.count then
    stack.count = stack.count - n
    spill(stack, ground)
  end
  stack.clear()
end

-- Moves one inventory's stacks slot for slot (swap_stack keeps armour grids, blueprints and
-- spoilage), then its slot filters. What doesn't fit goes into `to`'s main inventory or on the
-- ground at `ground`.
local function move_inventory(a, b, to, ground)
  local moved = 0
  for i = 1, #a do
    local ok = pcall(function()
      local stack = a[i]
      if stack.valid_for_read then
        local done = false
        if i <= #b and not b[i].valid_for_read then
          done = stack.swap_stack(b[i])
        end
        if not done then
          give(stack, to, ground)
        end
        moved = moved + 1
      end
    end)
    if not ok then
      log("[factorio-3d-bridge] couldn't move slot " .. i)
    end
  end
  local ok, filters = pcall(function() return a.supports_filters() end)
  if ok and filters then
    for i = 1, math.min(#a, #b) do
      -- The whole ItemFilter: a name alone would mean normal quality only (2.1), so a slot kept for
      -- a rare item, or for any quality, would change each time the things move.
      local okf, f = pcall(a.get_filter, i)
      if okf and f then
        local okb, set = pcall(b.set_filter, i, f)
        if okb and set ~= false then
          pcall(a.set_filter, i, nil)
        end
      end
    end
  end
  return moved
end

-- Copies logistic requests: every section (groups by name, so they stay linked to the group),
-- whether requests are on, and auto-trash.
function M.copy_requests(from, to)
  local oka, a = pcall(function() return from.get_requester_point() end)
  local okb, b = pcall(function() return to.get_requester_point() end)
  if not (oka and a and okb and b) then
    return false
  end
  pcall(function()
    for i = b.sections_count, 1, -1 do
      b.remove_section(i)
    end
  end)
  for _, sec in pairs(a.sections or {}) do
    pcall(function()
      local group = sec.group
      local new
      if group and group ~= "" then
        new = b.add_section(group)
      else
        new = b.add_section()
        new.filters = sec.filters
      end
      if new then
        new.active = sec.active
        new.multiplier = sec.multiplier
      end
    end)
  end
  pcall(function() b.enabled = a.enabled end)
  pcall(function() b.trash_not_requested = a.trash_not_requested end)
  return true
end

-- A character's logistic requests as plain data, for storage: in Factorio they are the player's and outlive the
-- character; the bridge's own character has no player (puppet.lua on_died). nil without character logistics.
function M.saved_requests(from)
  local ok, point = pcall(function() return from.get_requester_point() end)
  if not (ok and point) then
    return nil
  end
  local function name_of(v)
    return type(v) == "string" and v or v and v.name or nil
  end
  local out = { enabled = get(point, "enabled"), trash = get(point, "trash_not_requested"), sections = {} }
  for _, sec in pairs(point.sections or {}) do
    if get(sec, "is_manual") ~= false then
      local filters = {}
      for _, f in pairs(sec.filters or {}) do
        local v = f.value
        if type(v) == "table" and v.name then
          filters[#filters + 1] = {
            value = { type = v.type, name = name_of(v.name), quality = name_of(v.quality), comparator = v.comparator },
            min = f.min, max = f.max, minimum_delivery_count = f.minimum_delivery_count,
            import_from = name_of(f.import_from), request_from = f.request_from,
          }
        end
      end
      out.sections[#out.sections + 1] = { group = sec.group, active = sec.active, multiplier = sec.multiplier, filters = filters }
    end
  end
  return out
end

-- Whether what a saved filter names is still in the game (a mod may be gone since). A section that was in a group shared
-- with a combinator may hold signals and fluids too.
local PROTOTYPES_OF = {
  item = "item", fluid = "fluid", virtual = "virtual_signal", entity = "entity", recipe = "recipe", quality = "quality",
  ["space-location"] = "space_location", ["asteroid-chunk"] = "asteroid_chunk",
}
local function still_there(value)
  local kind = PROTOTYPES_OF[value.type or "item"]
  return (not kind or prototypes[kind][value.name] ~= nil) and (not value.quality or prototypes.quality[value.quality] ~= nil)
end

-- Adds saved sections to a requester point. A group's requests are the group's own (others may have changed them
-- since), written only when it is gone.
local function add_sections(to, point, sections)
  local groups = {}
  pcall(function()
    for _, name in pairs(to.force.get_logistic_groups()) do
      groups[name] = true
    end
  end)
  for _, sec in ipairs(sections) do
    pcall(function()
      local group = sec.group ~= "" and sec.group or nil
      local new = group and point.add_section(group) or not group and point.add_section() or nil
      if not new then
        return
      end
      new.active = sec.active
      new.multiplier = sec.multiplier
      if not (group and groups[group]) then
        local filters, items = {}, {}
        for _, f in ipairs(sec.filters) do
          if still_there(f.value) then
            filters[#filters + 1] = f
            if (f.value.type or "item") == "item" then
              items[#items + 1] = f
            end
          end
        end
        if not pcall(function() new.filters = filters end) and #items < #filters then
          new.filters = items -- (the requests at least)
        end
      end
    end)
  end
end

-- Puts saved_requests onto a character or a player, in place of what it requests.
function M.put_requests(to, saved)
  local ok, point = pcall(function() return to.get_requester_point() end)
  if not (ok and point) then
    return false
  end
  pcall(function()
    for i = point.sections_count, 1, -1 do
      point.remove_section(i)
    end
  end)
  add_sections(to, point, saved.sections) -- (after that: a group may go with its last section)
  pcall(function() point.enabled = saved.enabled end)
  pcall(function() point.trash_not_requested = saved.trash end)
  return true
end

-- Puts saved_requests beside what a player's character requests already, which stays as it is, its switches too: only
-- the groups it isn't in and the requests for what it doesn't request are added.
function M.join_requests(to, saved)
  local now = M.saved_requests(to)
  if not now then
    return false
  end
  local function key(f)
    return (f.value.type or "item") .. "/" .. f.value.name .. "/" .. tostring(f.value.quality) .. "/" .. tostring(f.value.comparator)
  end
  local has, asks = {}, false
  for _, sec in ipairs(now.sections) do
    local grouped = (sec.group or "") ~= ""
    asks = asks or grouped or #sec.filters > 0
    if grouped then
      has["group/" .. sec.group] = true
    end
    for _, f in ipairs(sec.filters) do
      has[key(f)] = true
    end
  end
  local new = {}
  for _, sec in ipairs(saved.sections) do
    if (sec.group or "") ~= "" then
      if not has["group/" .. sec.group] then
        new[#new + 1] = sec
      end
    else
      local filters = {}
      for _, f in ipairs(sec.filters) do
        if not has[key(f)] then
          filters[#filters + 1] = f
        end
      end
      if #filters > 0 then
        new[#new + 1] = { group = "", active = sec.active, multiplier = sec.multiplier, filters = filters }
      end
    end
  end
  if #new == 0 then
    return true
  end
  if not asks then
    return M.put_requests(to, saved) -- (it asks for nothing: the switches come along)
  end
  add_sections(to, to.get_requester_point(), new)
  return true
end

-- Cancels `from`'s crafting queue (refunding its ingredients) and returns what was queued, to
-- start again on the other character once the ingredients moved too.
local function take_queue(from)
  local queue = get(from, "crafting_queue")
  if not queue then
    return {}
  end
  local out = {}
  for _, item in ipairs(queue) do
    if not item.prerequisite then
      out[#out + 1] = { recipe = item.recipe, count = item.count }
    end
  end
  for _ = 1, 200 do
    local q = get(from, "crafting_queue")
    if not q or #q == 0 then
      break
    end
    local last = q[#q]
    if not pcall(from.cancel_crafting, { index = last.index, count = last.count }) then
      return {} -- left with the player; nothing is lost
    end
  end
  return out
end

local function restart_queue(to, queue)
  for _, item in ipairs(queue) do
    pcall(to.begin_crafting, { recipe = item.recipe, count = item.count, silent = true })
  end
end

-- Moves everything a character carries from one LuaControl to another: a player (connected or
-- not) or a character entity. `ground` is where overflow is spilled. Returns the number of
-- stacks moved.
function M.move_all(from, to, ground)
  for _, key in ipairs(BONUSES) do
    local v = get(from, key)
    if v ~= nil then
      pcall(function() to[key] = v end)
    end
  end
  local queue = take_queue(from)
  -- Armour adds main inventory slots, and taking it off a character whose extra slots are in use
  -- would lose their place. So `to` gets as many main slots as `from` for the move, the main
  -- inventory moves before the armour, and the bonus goes back afterwards (by then the extra
  -- slots past the armour's are empty).
  local bonus = get(to, "character_inventory_slots_bonus")
  local am, bm = inventory(from, "character_main"), inventory(to, "character_main")
  if bonus and am and bm and #am > #bm then
    pcall(function() to.character_inventory_slots_bonus = bonus + #am - #bm end)
  end
  local moved = 0
  for _, name in ipairs(INVENTORIES) do
    local a, b = inventory(from, name), inventory(to, name)
    if a and b then
      moved = moved + move_inventory(a, b, to, ground)
    end
  end
  if bonus then
    pcall(function() to.character_inventory_slots_bonus = bonus end)
  end
  M.copy_requests(from, to)
  restart_queue(to, queue)
  return moved
end

-- Puts whatever an unrelated character carries (an earlier bridge character in this save) into
-- `to` (nil: on the ground there), with what it was crafting, then removes it. Never a character somebody plays: that
-- one is left as it is.
function M.absorb(old, to)
  if get(old, "player") then
    log("[Zenith] a player's own character is left alone")
    return
  end
  local queue = take_queue(old) -- (its ingredients would go with the character)
  for _, name in ipairs(INVENTORIES) do
    local a = inventory(old, name)
    if a then
      for i = 1, #a do
        pcall(function()
          local stack = a[i]
          if stack.valid_for_read and to then
            give(stack, to, to)
          elseif stack.valid_for_read then
            spill(stack, old)
            stack.clear()
          end
        end)
      end
    end
  end
  pcall(old.destroy)
  if to then
    restart_queue(to, queue)
  end
end

-- Whether an away player still has something of their own: true or false, nil when Factorio shows no inventories (who left
-- while dead has none).
function M.left_with(player)
  if not inventory(player, "character_main") then
    return nil
  end
  for _, name in ipairs(INVENTORIES) do
    local a = inventory(player, name)
    for i = 1, a and #a or 0 do
      if a[i].valid_for_read then
        return true
      end
    end
  end
  local queue = get(player, "crafting_queue")
  return queue ~= nil and #queue > 0
end

---------------------------------------------------------------------------------------------
-- Whose character

-- How a player plays, below the map: one who left (or was saved) with the map open, or as a platform's passenger, reads
-- as `remote`, and what the view covers is told apart (character where this Factorio doesn't say, or says `remote` again).
local function body_kind(p)
  local kind, remote = get(p, "controller_type"), defines.controllers.remote
  if kind == remote then
    kind = get(p, "physical_controller_type")
    return (kind == nil or kind == remote) and defines.controllers.character or kind
  end
  return kind
end

-- Before anything is read or moved from an away player: one who left (or was saved) in the remote view or with the map open
-- shows a script nothing but empty inventories until they are out of it (real 2.1). What they are is told without that
-- (body_kind). Never somebody who is in the game: it would close the map in front of them.
function M.leave_view(p)
  if not p.connected and get(p, "controller_type") == defines.controllers.remote then
    pcall(function() p.exit_remote_view() end)
  end
end

-- The platform hub an away player sits in, or nil: said by the player, else by where they are. On a platform a player
-- without a character on the deck is its passenger, and nobody stands where the hub is.
function M.hub_of(p)
  local hub = get(p, "hub")
  if hub and get(hub, "valid") then
    return hub
  end
  local surface, at = get(p, "physical_surface"), get(p, "physical_position")
  local platform = surface and get(surface, "platform")
  hub = platform and get(platform, "hub")
  if not (hub and get(hub, "valid")) then
    return nil
  end
  local box = get(hub, "bounding_box")
  local inside = box and at and at.x >= box.left_top.x and at.x <= box.right_bottom.x
    and at.y >= box.left_top.y and at.y <= box.right_bottom.y
  return (inside or get(p, "controller_type") == defines.controllers.remote) and hub or nil
end

-- The name of the connected Zenith's own player (its hello's `pn`), or nil.
function M.hello_name(s)
  local name = perf.on("zenith_join") and s.client and s.client.pn
  return type(name) == "string" and name ~= "" and name or nil
end

-- Whether there is a character to play as: also one who is dead, while they are here.
local function has_character(p)
  local kind, kinds = body_kind(p), defines.controllers
  if p.connected then
    return kind ~= kinds.god and kind ~= kinds.editor and kind ~= kinds.spectator
  end
  return kind == kinds.character
end

-- The player of that name, when there is a character to play as.
function M.named(name)
  local p = name and game.get_player(name) or nil
  return p and p.valid and has_character(p) and p or nil
end

-- Whether the save has players of its own with a character.
function M.anybody()
  for _, p in pairs(game.players) do
    if has_character(p) then
      return true
    end
  end
  return false
end

-- Whether somebody chose for this world whom to play: rule 2, never decided over.
function M.explicit(s)
  if s.owner_pick then
    return s.owner_pick == 0 or game.get_player(s.owner_pick) ~= nil
  end
  local wanted = settings.global["f3d-player"] and settings.global["f3d-player"].value or ""
  return wanted ~= "" and game.get_player(wanted) ~= nil
end

-- Which player the bridge plays as: in single-player the player, on a server rules 2 to 5 above. nil: a character of its
-- own (a new map nobody joined, or players of whom none is this Zenith's).
function M.choose(s)
  if not game.is_multiplayer() then
    return game.get_player(1)
  end
  if s.owner_pick == 0 then
    return nil
  end
  if s.owner_pick then
    return game.get_player(s.owner_pick)
  end
  local wanted = settings.global["f3d-player"] and settings.global["f3d-player"].value or ""
  if wanted ~= "" then
    local p = game.get_player(wanted)
    if p then
      return p
    end
  end
  local name = M.hello_name(s)
  local own = M.named(name)
  if own then
    return own
  end
  -- Somebody who is in the game under another name than this Zenith's.
  local function anothers(p)
    return name ~= nil and p.connected and p.name ~= name
  end
  -- The player who joined with the client's own Factorio and took its character over (L13).
  if s.zenith_owner then
    local p = game.get_player(s.zenith_owner)
    if p and not anothers(p) then
      return p
    end
  end
  -- The player who played this world in single-player after the bridge had it to itself (puppet.lua played_alone).
  -- They or nobody: were they removed from the game, whoever joined last isn't them.
  if s.alone then
    local alone = game.get_player(s.alone)
    if not alone or anothers(alone) then
      return nil
    end
    local kind = body_kind(alone)
    return kind ~= defines.controllers.god and kind ~= defines.controllers.editor and alone or nil
  end
  local best, best_seen
  local players = 0
  for _, p in pairs(game.players) do
    players = players + 1
    local seen = get(p, "last_online") or 0
    if not p.connected and body_kind(p) == defines.controllers.character and (not best or seen > best_seen) then
      best, best_seen = p, seen
    end
  end
  return (not name or players == 1) and best or nil
end

-- Whether the server's owner picked `p` by name: by /f3d-player in Factorio or over RCON, or the f3d-player setting. Not
-- one a client picked (its console), named (`pn`) or M.choose found.
function M.picked(s, p)
  if s.owner_pick then
    return s.owner_pick == p.index and not s.client_pick
  end
  local wanted = settings.global["f3d-player"].value
  return wanted ~= "" and wanted == p.name
end

-- Whether the server's owner picked the bridge's own character, in the same places.
function M.none_picked(s)
  return s.owner_pick == 0 and not s.client_pick
end

-- Whether `p` is played because a Zenith's own console picked them.
function M.client_picked(s, p)
  return s.owner_pick == p.index and s.client_pick == true
end

-- A line per player for /f3d-player.
function M.describe(s)
  local lines = {}
  for _, p in pairs(game.players) do
    local mark = (s.owner_index == p.index) and " (playing as)" or ""
    if s.zenith_owner == p.index then
      mark = mark .. " (joined with Zenith's Factorio)"
    end
    lines[#lines + 1] = string.format("[Zenith] %d %s, %s%s", p.index, p.name,
      p.connected and "connected" or "not connected", mark)
  end
  if #lines == 0 then
    lines[1] = "[Zenith] no players in this game: the bridge plays its own character"
  end
  return lines
end

---------------------------------------------------------------------------------------------
-- Joining a world Zenith made (L13)

-- Freeplay (base/script/freeplay/freeplay.lua) makes its crash site, the crashed ship with its fires
-- and the intro's cutscene, when its first player is created. On a map a headless server made for
-- Zenith that is the first time anyone joins from Factorio, long after the base round the spawn was
-- built: the ship landed in it and set it burning. So on a server where the bridge plays its own
-- character before any player was created, freeplay is told not to, through its own remote interface
-- (as mods do from on_init): nothing on the map changes, only what would have happened. A map whose
-- intro already ran (a player was created) is left alone, and single-player creates its player before
-- a client can connect, so it keeps its intro. True when freeplay was told.
function M.no_crash_site()
  if not (game.is_multiplayer() and perf.on("no_crash_site")) then
    return false
  end
  local fp = remote.interfaces["freeplay"]
  if not (fp and fp.set_disable_crashsite) then
    return false -- not freeplay (another scenario), or one without the switch
  end
  if fp.get_init_ran then
    local ok, ran = pcall(remote.call, "freeplay", "get_init_ran")
    if not ok or ran then
      return false
    end
  else
    for _ in pairs(game.players) do
      return false
    end
  end
  if fp.get_disable_crashsite then
    local ok, off = pcall(remote.call, "freeplay", "get_disable_crashsite")
    if ok and off then
      return false
    end
  end
  local ok = pcall(remote.call, "freeplay", "set_disable_crashsite", true)
  if ok then
    log("[Zenith] the bridge plays this server's world before anyone joined: freeplay's crash site is off")
  end
  return ok
end

-- Whether a player's force has anything but characters within BUILT_NEAR tiles of one of `places`.
-- (Wrecks land up to 48 tiles from the ship.)
local BUILT_NEAR = 64
local function built_near(surface, places)
  local teams = {}
  for _, force in pairs(game.forces) do
    if force.name ~= "enemy" and force.name ~= "neutral" then
      teams[#teams + 1] = force.name
    end
  end
  for _, at in ipairs(places) do
    local all = surface.count_entities_filtered({ position = at, radius = BUILT_NEAR, force = teams })
    local people = surface.count_entities_filtered({ position = at, radius = BUILT_NEAR, force = teams, type = "character" })
    if all > people then
      return true
    end
  end
  return false
end

-- Whether the world was played before this handshake: the bridge's character has charted a chunk of the first
-- surface further from the spawn than it can chart from there (map.lua explore; Factorio itself charts nothing on
-- a server without a player). Its age says nothing: a server may have waited a night for its first player.
local CHART_REACH = 5
local function played(spawn)
  local scx, scy = math.floor(spawn.x / 32), math.floor(spawn.y / 32)
  local explored = storage.f3d.explored
  for cx, column in pairs(explored and explored[1] or {}) do
    for cy in pairs(column) do
      if math.abs(cx - scx) > CHART_REACH or math.abs(cy - scy) > CHART_REACH then
        return true
      end
    end
  end
  return false
end

local function take_items(c, items)
  for name, count in pairs(items) do
    if type(name) == "string" and tonumber(count) and prototypes.item[name] then
      pcall(c.remove_item, { name = name, count = tonumber(count) })
    end
  end
end

-- Whether a character at `at` would be in the crashed ship or in flames.
local function in_wreckage(surface, at)
  return surface.count_entities_filtered({ name = "crash-site-spaceship", limit = 1,
      area = { { at.x - 0.5, at.y - 0.5 }, { at.x + 0.5, at.y + 0.5 } } }) > 0
    or surface.count_entities_filtered({ name = "crash-site-fire-flame", limit = 1, position = at, radius = 2 }) > 0
end

-- The character out of the wreckage, to the nearest free place by the spawn, further east while it burns there
-- (the wrecks fall to the west).
local function step_clear(c, spawn)
  local surface = c.surface
  if not in_wreckage(surface, c.position) then
    return
  end
  for east = 0, 24, 3 do
    local at = surface.find_non_colliding_position("character", { x = spawn.x + east, y = spawn.y }, 32, 0.5)
    if at and not in_wreckage(surface, at) then
      c.teleport(at)
      return
    end
  end
end

-- A new server world starts as Factorio's freeplay does for its first player: the crashed ship and its
-- wrecks with their loot at the spawn, the ship's and the wrecks' items taken from the bridge's own
-- character `c`, early morning, the starting area charted. Freeplay itself makes them only when a player joins
-- from Factorio, so the bridge does it here and tells freeplay not to: there is never a second ship.
-- Looked at once in a save, whatever comes out. Nothing happens where something is built near the spawn,
-- in a world that was played (`played`, and session.lua on_configuration_changed for an older bridge's),
-- or where a player was created before; where freeplay (or another mod through it) has the crash site off, only the
-- start is charted.
-- Runs from the handshake, so every peer does the same. True when it was made.
local SHIP_AT = { x = -5, y = -6 } -- freeplay's place and time of day
local CRASH_DAYTIME = 0.7
local CHARTED = 200

-- A server world of freeplay that nobody has played, for the bridge's own character `c`.
function M.is_new(c)
  local fp = remote.interfaces["freeplay"]
  if not (game.is_multiplayer() and fp and fp.get_init_ran) or remote.call("freeplay", "get_init_ran") then
    return false
  end
  local surface = game.surfaces[1]
  local spawn = c.force.get_spawn_position(surface)
  return not played(spawn) and not built_near(surface, { SHIP_AT, spawn })
end

-- The ship and its wrecks, with freeplay's own lists. True when they were made.
local function crash_here(c, surface, fp)
  for _, name in ipairs({ "get_disable_crashsite", "set_disable_crashsite", "get_ship_items",
      "get_debris_items", "get_ship_parts" }) do
    if not fp[name] then
      return false
    end
  end
  if remote.call("freeplay", "get_disable_crashsite") then
    return false
  end
  remote.call("freeplay", "set_disable_crashsite", true)
  surface.request_to_generate_chunks({ 0, 0 }, 2)
  surface.force_generate_chunk_requests()
  local ship, debris = remote.call("freeplay", "get_ship_items"), remote.call("freeplay", "get_debris_items")
  local parts = remote.call("freeplay", "get_ship_parts")
  take_items(c, ship)
  take_items(c, debris) -- before the ship is made: the library empties this table
  surface.daytime = CRASH_DAYTIME
  -- (Another mod can have put parts in the list that the library can't make.)
  local ok, err = pcall(crash_site.create_crash_site, surface, { SHIP_AT.x, SHIP_AT.y }, ship, debris, parts)
  if not ok then
    log("[Zenith] the crash site couldn't be finished: " .. tostring(err))
  end
  step_clear(c, c.force.get_spawn_position(surface))
  return ok
end

-- Freeplay has the start charted, whatever its crash site setting says: CHARTED tiles round the spawn. Whether a chart
-- request generates ground on a server nobody plays on from Factorio isn't published, so the ground is asked for too;
-- it comes a few chunks a tick (so after crash_here, which waits for its own).
local function chart_start(c, surface)
  local spawn = c.force.get_spawn_position(surface)
  surface.request_to_generate_chunks(spawn, math.ceil(CHARTED / 32))
  c.force.chart(surface, { { spawn.x - CHARTED, spawn.y - CHARTED }, { spawn.x + CHARTED, spawn.y + CHARTED } })
end

function M.make_crash_site(c)
  if not game.is_multiplayer() or storage.f3d_crash_site ~= nil then
    return false
  end
  storage.f3d_crash_site = false
  local surface = game.surfaces[1]
  if c.surface ~= surface or not M.is_new(c) then
    return false
  end
  local made = perf.on("crash_site") and crash_here(c, surface, remote.interfaces["freeplay"])
  chart_start(c, surface)
  storage.f3d_crash_site = made
  return made
end

-- What freeplay gave a new player (its created items), taken off the character it gave them to: a
-- player taking over the client's character isn't new to the world, and it had its kit already.
function M.drop_created_items(c)
  local fp = remote.interfaces["freeplay"]
  if not (fp and fp.get_created_items) then
    return
  end
  local ok, items = pcall(remote.call, "freeplay", "get_created_items")
  if not (ok and type(items) == "table") then
    return
  end
  take_items(c, items)
end

-- The quickbar the bridge kept for its own character (inventory.lua, storage) onto the player taking
-- that character over: its items into the player's slots where those are empty.
function M.copy_quickbar(qb, player)
  if not (qb and qb.items) then
    return
  end
  for i, name in pairs(qb.items) do
    if type(i) == "number" and type(name) == "string" and name ~= "" and prototypes.item[name] then
      local page, slot = math.ceil(i / 10), (i - 1) % 10 + 1
      local ok, now = pcall(player.get_quick_bar_slot, page, slot)
      if ok and not now then
        local q = qb.quals and qb.quals[i]
        local value = q and q ~= "normal" and { type = "filter", filter = { name = name, quality = q } } or name
        if not pcall(player.set_quick_bar_slot, page, slot, value) then
          pcall(player.set_quick_bar_slot, page, slot, name)
        end
      end
    end
  end
  if qb.page then
    pcall(player.set_active_quick_bar_page, 1, qb.page)
  end
end

return M
