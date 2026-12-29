-- What Zenith writes down about a world for the launcher's Worlds page (`wfacts`, docs/PROTOCOL.md): how long it was
-- played, planets, platforms, rockets, research and its science packs, whether it was won, and its mods. Only read, on request.
--
-- - The technologies are read a part a tick (Space Age's 277 took 0.18 ms in one go on 2.1.28). Where that stands is in
--   storage.f3d.wfacts while an answer is being made and gone with it, so every peer does the same.
-- - The facts are of the character's force. While there is no character (dead, or given back for a save) the answer waits.
-- - A failure is one line in the log: nobody is told, and nothing else stops.
--
-- What Factorio doesn't say, and so isn't sent: achievements (only an event with a player), and which planets somebody has
-- been to. A planet with a surface proves nothing: a platform over it makes one. `vis` has the planet the character is on
-- and those where the force's build statistics have something (to build there somebody had to be there).

local transport = require("scripts.transport")
local puppet = require("scripts.puppet")
local platforms = require("scripts.platforms")

local M = {}

M.TECHS_PER_TICK = 40
M.MODS_PER_MESSAGE = 50
M.MOST_PACKS = 40 -- in the answer, which is one message
local ENDLESS = 4294967295 -- max_level of a technology that goes on for ever
local OWN = "factorio-3d-bridge"

-- Factorio's own order of items: its tab, its row, its place in it.
local function place_of(name)
  local item = prototypes.item[name]
  if not item then
    return { "~", "~", "~", name }
  end
  local tab, row = item.group, item.subgroup
  return { tab and tab.order or "", row and row.order or "", item.order or "", name }
end

local function in_order(names)
  local at = {}
  for _, name in ipairs(names) do
    at[name] = place_of(name)
  end
  table.sort(names, function(a, b)
    for i = 1, 4 do
      if at[a][i] ~= at[b][i] then
        return at[a][i] < at[b][i]
      end
    end
    return false
  end)
  return names
end

-- The technologies that aren't hidden, sorted; of each what it is researched with and whether it goes on for ever; and all
-- science packs in Factorio's order. From the prototypes alone, made once per load (control.lua's warm-up).
local finite, endless, needs, packs
function M.warm()
  if finite then
    return finite
  end
  local list, all, seen = {}, {}, {}
  endless, needs = {}, {}
  for name, t in pairs(prototypes.technology) do
    if not t.hidden then
      list[#list + 1] = name
      endless[name] = t.max_level == ENDLESS
      local with = {}
      local ok, ingredients = pcall(function() return t.research_unit_ingredients end)
      for _, i in pairs(ok and ingredients or {}) do
        with[#with + 1] = i.name
        if not seen[i.name] then
          seen[i.name] = true
          all[#all + 1] = i.name
        end
      end
      needs[name] = with
    end
  end
  table.sort(list)
  packs = in_order(all)
  finite = list
  return list
end

-- {m?}: `wfacts` follows; with m = 1 the mods first.
function M.ask(cmd)
  storage.f3d.wfacts = { m = tonumber(cmd.m) == 1 or nil, i = 0, done = 0, total = 0, sp = {} }
end

function M.reset()
  storage.f3d.wfacts = nil
end

local function send_mods()
  local list = {}
  for name, version in pairs(script.active_mods) do
    if name ~= OWN then
      list[#list + 1] = { name, version }
    end
  end
  table.sort(list, function(a, b) return a[1] < b[1] end)
  local parts = math.max(1, math.ceil(#list / M.MODS_PER_MESSAGE))
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * M.MODS_PER_MESSAGE + 1, math.min(part * M.MODS_PER_MESSAGE, #list) do
      slice[#slice + 1] = list[i]
    end
    transport.send_now({ t = "wfacts", part = part, parts = parts, ml = slice })
  end
end

local function count_techs(w, force)
  local names = M.warm()
  local techs = force.technologies
  local last = math.min(w.i + M.TECHS_PER_TICK, #names)
  for i = w.i + 1, last do
    local t = techs[names[i]]
    -- (a level that is done counts for its packs, also of one that goes on for ever: some packs are for those alone)
    if t and (t.researched or t.level > t.prototype.level) then
      for _, pack in ipairs(needs[names[i]]) do
        w.sp[pack] = true
      end
    end
    if t and t.enabled and not endless[names[i]] then
      w.total = w.total + 1
      if t.researched then
        w.done = w.done + 1
      end
    end
  end
  w.i = last
end

-- Names of planets somebody of the force has been to, as far as it can be told; and of the places unlocked.
local function places(c, force)
  local been, unlocked = {}, {}
  local here = platforms.planet_of(c.surface)
  for name, planet in pairs(game.planets) do
    local surface = planet.surface
    if surface and (name == here or next(force.get_entity_build_count_statistics(surface).input_counts) ~= nil) then
      been[#been + 1] = name
    end
  end
  for name in pairs(prototypes.space_location) do
    if force.is_space_location_unlocked(name) then
      unlocked[#unlocked + 1] = name
    end
  end
  table.sort(been)
  table.sort(unlocked)
  return been, unlocked
end

local function count_platforms(force)
  local n = 0
  for _, p in pairs(force.platforms) do
    if p.valid and p.scheduled_for_deletion == 0 then
      n = n + 1
    end
  end
  return n
end

-- [[name, 1 or 0], ...]: whether something was researched with it.
local function science(w)
  local out = {}
  for i = 1, math.min(#packs, M.MOST_PACKS) do
    out[i] = { packs[i], w.sp[packs[i]] and 1 or 0 }
  end
  return #out > 0 and out or nil
end

-- 1 or 0; nil when it can't be told: a game that was lost and goes on says "finished" too. In free play nothing but winning
-- finishes a game.
local function won()
  if not (game.finished or game.finished_but_continuing) then
    return 0
  end
  return script.level.level_name == "freeplay" and 1 or nil
end

-- `f()`, or nil when this game hasn't got it: that fact is left out, the others are sent.
local function read(f, ...)
  local ok, a, b = pcall(f, ...)
  if ok then
    return a, b
  end
end

local function step(s, w)
  if w.m then
    w.m = nil
    return send_mods()
  end
  local c = puppet.get()
  if not (c and c.valid) then
    return
  end
  local force = c.force
  if w.f ~= force.index then
    w.f, w.i, w.done, w.total, w.sp = force.index, 0, 0, 0, {}
  end
  if w.i < #M.warm() then
    count_techs(w, force)
    return -- (the rest has a tick of its own)
  end
  s.wfacts = nil
  local been, unlocked = read(places, c, force)
  local current = force.current_research
  transport.send_now({
    t = "wfacts",
    tk = read(function() return game.ticks_played end) or game.tick,
    vis = been and #been > 0 and been or nil,
    un = unlocked and #unlocked > 0 and unlocked or nil,
    pf = read(count_platforms, force),
    rk = read(function() return force.rockets_launched end),
    rd = w.done,
    rt = w.total,
    sp = science(w),
    rc = current and current.name or nil,
    won = read(won),
  })
end

function M.tick()
  local s = storage.f3d
  local w = s.wfacts
  if not w then
    return
  end
  local ok, err = pcall(step, s, w)
  if not ok then
    s.wfacts = nil
    log("[factorio-3d-bridge] a world's facts couldn't be read: " .. tostring(err))
  end
end

return M
