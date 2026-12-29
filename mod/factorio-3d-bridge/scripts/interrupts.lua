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

-- Where new[from..to] has the stop old[i]. A route may have the same stop twice: the one of as many before it,
-- counted from `from`, or the last there is.
local function place_of(old, i, new, from, to, equal)
  local nth, last = 0, nil
  for k = from, i do
    nth = nth + (equal(old[i], old[k]) and 1 or 0)
  end
  for k = from, to do
    if equal(old[i], new[k]) then
      last, nth = k, nth - 1
      if nth <= 0 then
        break
      end
    end
  end
  return last
end

-- Where a train was going (record `current` of `old`) in the records it gets, `new` (compared by `equal`), or nil when
-- it was going nowhere. The player changes one thing at a time: what is the same before
-- and after it tells which record is which. A record that moved is followed; past one that was removed it goes to
-- the next, after the last to the first, as the game's own remove_record does.
function M.still_going_to(old, current, new, equal)
  local n, m = #old, #new
  if m == 0 or not current or current < 1 or current > n then
    return nil
  end
  local head = 0
  while head < math.min(n, m) and equal(old[head + 1], new[head + 1]) do
    head = head + 1
  end
  if current <= head then
    return current
  end
  -- One stop fewer, and where the stop before it was is now one just like it: one before it was removed, or of two
  -- equal ones next to each other either was (which can't be told): it goes to the one left.
  if m < n and current > 1 and current - 1 <= m and equal(old[current], new[current - 1]) then
    return current - 1
  end
  local tail = 0
  while tail < math.min(n, m) - head and equal(old[n - tail], new[m - tail]) do
    tail = tail + 1
  end
  if current > n - tail then
    return current + m - n
  end
  return place_of(old, current, new, head + 1, m - tail, equal) or (current <= m and current or 1)
end

-- Whether two records are the same stop, one as a window sends it back, the other as the game gives it, with every field.
local function same_stop(a, b)
  return a.station == b.station and same(a.rail, b.rail) and (a.allows_unloading ~= false) == (b.allows_unloading ~= false)
    and (a.temporary == true) == (b.temporary == true) and same(a.wait_conditions or {}, b.wait_conditions or {})
end

-- Whether `list` is `old` with one stop taken out, or one changed where it is.
local function one_change(old, list)
  local fewer = #old - #list
  if fewer ~= 0 and fewer ~= 1 then
    return false
  end
  local i = 1
  while i <= #list and same_stop(old[i], list[i]) do
    i = i + 1
  end
  if fewer == 0 and i <= #list and (old[i].temporary == true) ~= (list[i].temporary == true) then
    return false
  end
  for k = i + 1, #old do
    if not same_stop(old[k], list[k - fewer]) then
      return false
    end
  end
  return true
end

-- `list`, the records a window sends back with one thing changed, made right for the temporary stops that came or went
-- since it was drawn: they are the game's (an interrupt's come and go by themselves). One that is over goes out, or the
-- train would go there again; one the window didn't know yet stays where it is in the schedule, `old`.
function M.with_temporary(old, list)
  if one_change(old, list) then
    return
  end
  local known = {}
  for i = 1, #list do
    local at = list[i].temporary and place_of(list, i, old, 1, #old, same_stop)
    if at and not known[at] then
      known[at] = true
    elseif list[i].temporary then
      known[-i] = true
    end
  end
  for i = #list, 1, -1 do
    if known[-i] then
      table.remove(list, i)
    end
  end
  for i, rec in ipairs(old) do
    if rec.temporary and not known[i] then
      local before = i > 1 and place_of(old, i - 1, list, 1, #list, same_stop)
      local after = i < #old and place_of(old, i + 1, list, 1, #list, same_stop)
      table.insert(list, i == 1 and 1 or before and before + 1 or after or math.min(i, #list + 1), rec)
    end
  end
end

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
