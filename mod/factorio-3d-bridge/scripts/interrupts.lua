-- Schedule interrupts are the force's, one per name: Factorio's "Their configuration is shared
-- globally between all trains or space platforms". The trains' and the platforms' are apart, and so
-- are each force's (checked in 2.1.24). The API keeps a copy in every schedule: set_interrupts and
-- add_interrupt take whatever they are given (two trains can end up with different "Refuel"s),
-- while change_interrupt and rename_interrupt change every schedule of the force that has the name.
-- So the bridge does what the game's own windows do (S2): one added that the force has already
-- comes as it is there, one changed in a schedule changes everywhere, a rename renames them all.
-- There is no API listing the force's interrupts: they are read from its trains (one train of each
-- group, whose trains share a schedule) or its platforms.

local M = {}

-- core.cfg's gui-interrupts: name-cant-be-empty, name-too-long, name-already-used. The engine keeps
-- 200 characters of a longer name (checked in 2.1.24).
M.MAX_NAME = 200
local MAX_NAMES = 400
local NAMES_TICKS = 300
-- "<force index>:<kind>" -> {tick, names}: read only into messages for the client, so a peer whose
-- cache is empty changes nothing in the game.
local names_cache = {}

local function owners(force, kind)
  local out = {}
  if kind == "platform" then
    local ok, list = pcall(function() return force.platforms end)
    for _, p in pairs(ok and list or {}) do
      if p.valid then
        out[#out + 1] = p
      end
    end
    return out
  end
  local groups = {}
  for _, train in pairs(game.train_manager.get_trains({ force = force })) do
    local ok, group = pcall(function() return train.group end)
    group = ok and group or ""
    if group == "" or not groups[group] then
      groups[group] = true
      out[#out + 1] = train
    end
  end
  return out
end

-- fn(interrupt) for each of the force's ScheduleInterrupts of that kind ("train" or "platform")
-- until it returns true.
local function each(force, kind, fn)
  for _, owner in ipairs(owners(force, kind)) do
    local ok, list = pcall(function() return owner.get_schedule().get_interrupts() end)
    for _, int in pairs(ok and list or {}) do
      if fn(int) then
        return
      end
    end
  end
end

-- The force's interrupt of that name, as get_interrupts gives it, or nil.
function M.find(force, kind, name)
  local found = nil
  each(force, kind, function(int)
    if int.name == name then
      found = int
      return true
    end
  end)
  return found
end

-- The names of the force's interrupts, sorted, each once (Factorio's "+ Add interrupt" list).
function M.names(force, kind)
  local key = force.index .. ":" .. kind
  local cached = names_cache[key]
  if cached and game.tick - cached.tick < NAMES_TICKS then
    return cached.names
  end
  local seen, names = {}, {}
  each(force, kind, function(int)
    if not seen[int.name] and #names < MAX_NAMES then
      seen[int.name] = true
      names[#names + 1] = int.name
    end
  end)
  table.sort(names)
  names_cache[key] = { tick = game.tick, names = names }
  return names
end

-- Plain tables compared by contents; anything else (a target's rail, a LuaEntity) as itself.
local function same(a, b)
  if rawequal(a, b) then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" or getmetatable(a) ~= nil or getmetatable(b) ~= nil then
    return a == b
  end
  for k, v in pairs(a) do
    if not same(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end
M.same = same

-- The schedule's interrupts become `list` (ScheduleInterrupts), as the game's window sets them:
-- a name new to this schedule that the force already has comes as the force has it, and one whose
-- contents changed is changed for every schedule that has it.
function M.set(schedule, force, kind, list)
  local had = {}
  for _, int in pairs(schedule.get_interrupts() or {}) do
    had[int.name] = int
  end
  for i, int in ipairs(list) do
    if had[int.name] == nil then
      local shared = M.find(force, kind, int.name)
      if shared then
        list[i] = shared
      end
    end
  end
  schedule.set_interrupts(list)
  for i, int in ipairs(schedule.get_interrupts() or {}) do
    if had[int.name] ~= nil and not same(had[int.name], int) then
      schedule.change_interrupt(i, int)
    end
  end
  names_cache[force.index .. ":" .. kind] = nil
end

-- Factorio's "Edit interrupt name": renamed in every schedule of the force that has it. Returns
-- the game's refusal (gui-interrupts) or nil.
function M.rename(schedule, force, kind, old, new)
  if type(old) ~= "string" or type(new) ~= "string" then
    return "Rename which interrupt?"
  end
  if new == "" then
    return "Interrupt name cannot be empty."
  end
  if #new > M.MAX_NAME then
    return "Interrupt name is too long."
  end
  if new == old then
    return nil
  end
  if M.find(force, kind, new) then
    return "Interrupt names must be unique."
  end
  schedule.rename_interrupt(old, new)
  names_cache[force.index .. ":" .. kind] = nil
  return nil
end

return M
