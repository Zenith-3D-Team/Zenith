-- Changes to the schedules of trains and space platforms, made as Factorio's own windows make them.
--
-- The client sends a schedule's whole list of records. LuaSchedule.set_records with it, then go_to_station, makes a
-- train under way stop dead and a waiting one wait from the start again; the single calls (add_record, remove_record,
-- drag_record, change_wait_condition...) keep its speed, its stop, the time it has waited, its group and its
-- interrupts (checked in 2.1.28). So `M.apply` finds what differs and makes only that, and `M.rename_station` follows a
-- "rename all stops with this name" in every schedule, which backer_name alone does not.
--
-- storage.f3d_renames (shared by every client, nil when there are none): the renames not done with yet, in order:
-- {{force, old, new, trains = {LuaTrain...}, at (the next one), groups = {[name] = true}, gone, passes}, ...}.

local interrupts = require("scripts.interrupts")

local M = {}

---------------------------------------------------------------------------------------------
-- Comparing records: the game's have every field, a client's may leave out what is Factorio's default.

-- (`type` is a signal's: a wait condition always has one.)
local DEFAULTS = { compare_type = "and", allows_unloading = true, temporary = false, created_by_interrupt = false,
  type = "item", quality = "normal", comparator = "<", constant = 0 }
local SPELLED = { [">="] = "≥", ["<="] = "≤", ["!="] = "≠" }

local function plain(v)
  return type(v) == "table" and getmetatable(v) == nil
end

local function value(t, k)
  local v = t[k]
  if v == nil or plain(v) and next(v) == nil then
    v = DEFAULTS[k]
  end
  return SPELLED[v] or v
end

-- Whether `game`, as the game gives it, is `sent`. `fresh`: it was written from `sent` just now, so a field `sent`
-- doesn't have is the game's own default.
local function agree(game, sent, fresh)
  if not (plain(game) and plain(sent)) then
    return game == sent
  end
  for k in pairs(sent) do
    if not agree(value(game, k), value(sent, k), fresh) then
      return false
    end
  end
  for k in pairs(game) do
    if sent[k] == nil and (not fresh or type(k) == "number") and value(game, k) ~= DEFAULTS[k] then
      return false
    end
  end
  return true
end

-- The same stop, whatever it waits for there: such a record can be changed where it is.
local function same_place(a, b)
  return a.station == b.station and a.rail == b.rail and a.rail_direction == b.rail_direction
    and value(a, "temporary") == value(b, "temporary") and value(a, "created_by_interrupt") == value(b, "created_by_interrupt")
end

local function same_record(a, b, fresh)
  return same_place(a, b) and value(a, "allows_unloading") == value(b, "allows_unloading")
    and agree(a.wait_conditions or {}, b.wait_conditions or {}, fresh)
end

local function is_now(schedule, new)
  local now = schedule.get_records() or {}
  if #now ~= #new then
    return false
  end
  for i, rec in ipairs(new) do
    if not same_record(now[i], rec, true) then
      return false
    end
  end
  return true
end

---------------------------------------------------------------------------------------------
-- The single calls

local function at(i)
  return { schedule_index = i }
end

local function add(schedule, rec, i)
  schedule.add_record({ station = rec.station, rail = rec.rail, rail_direction = rec.rail_direction, temporary = rec.temporary,
    created_by_interrupt = rec.created_by_interrupt, allows_unloading = rec.allows_unloading,
    wait_conditions = rec.wait_conditions, index = at(i) })
end

-- Record i becomes `rec`, another stop. LuaSchedule can't change a record's station: the new one goes in after it and
-- the old one out, so that whatever was heading for it (every train of a group) goes on to the new one.
function M.replace(schedule, i, rec)
  add(schedule, rec, i + 1)
  schedule.remove_record(at(i))
end

local function drag(schedule, from, to, rec)
  schedule.drag_record(from, to)
  if from < to and not same_record(schedule.get_record(at(to)), rec) and same_record(schedule.get_record(at(to - 1)), rec) then
    -- (Taken as "in front of what is at `to`": one short.)
    schedule.remove_record(at(to - 1))
    add(schedule, rec, to)
  end
end

local function set_wait(schedule, i, k, condition)
  schedule.change_wait_condition(at(i), k, condition)
  local mode = value(condition, "compare_type")
  if value(schedule.get_wait_condition(at(i), k), "compare_type") ~= mode then
    schedule.set_wait_condition_mode(at(i), k, mode)
  end
end

-- Record i, which waits for `old`, waits for `new`: only the conditions between what is the same at both ends.
local function set_waits(schedule, i, old, new)
  local head, tail = 0, 0
  local least = math.min(#old, #new)
  while head < least and agree(old[head + 1], new[head + 1]) do
    head = head + 1
  end
  while tail < least - head and agree(old[#old - tail], new[#new - tail]) do
    tail = tail + 1
  end
  for k = #old - tail, #new - tail + 1, -1 do
    schedule.remove_wait_condition(at(i), k)
  end
  for k = head + 1, #new - tail do
    if k > #old - tail then
      schedule.add_wait_condition(at(i), k, new[k].type)
    end
    set_wait(schedule, i, k, new[k])
  end
end

---------------------------------------------------------------------------------------------
-- The difference between two lists

-- Which record of `new` each of `old` becomes ({[old] = new}), and which of `new` are taken ({[new] = true}). The one
-- the train is heading for (`current`) becomes `want` or nothing.
local function match(old, current, new, want)
  local to, taken = {}, {}
  local function pair(i, k, same)
    if to[i] == nil and not taken[k] and (i ~= current or k == want) and same(old[i], new[k]) then
      to[i], taken[k] = k, true
    end
    return to[i] == k
  end
  local function rest(same)
    for i = 1, #old do
      for k = 1, to[i] and 0 or #new do
        if pair(i, k, same) then
          break
        end
      end
    end
  end
  if want then
    pair(current, want, same_record)
  end
  local least, shift = math.min(#old, #new), #new - #old
  local i = 1
  while i <= least and pair(i, i, same_record) do
    i = i + 1
  end
  i = #old
  while i > #old - least and pair(i, i + shift, same_record) do
    i = i - 1
  end
  rest(same_record)
  rest(same_place)
  return to, taken
end

-- Marks (`keep`) the most records of `work` that are in the new order already, the current one always among them.
local function mark_in_order(work, current)
  local mine = work[current] and work[current].at
  local length, before, last = {}, {}, nil
  for i, e in ipairs(work) do
    if e.at and (not mine or i == current or (i < current) == (e.at < mine)) then
      length[i] = 1
      for k = 1, i - 1 do
        if length[k] and work[k].at < e.at and length[k] >= length[i] then
          length[i], before[i] = length[k] + 1, k
        end
      end
      if not last or length[i] > length[last] then
        last = i
      end
    end
  end
  while last do
    work[last].keep = true
    last = before[last]
  end
end

-- Where in `work` record k of the new list belongs: after the last one before it.
local function place_after(work, k)
  local p = 1
  for i, e in ipairs(work) do
    if e.keep and e.at < k then
      p = i + 1
    end
  end
  return p
end

local function step_by_step(schedule, old, current, new, want)
  local to, taken = match(old, current, new, want)
  local work = {} -- the schedule as it is after each call: {at = its place in `new` (nil: goes), rec = it as it was}
  for i, rec in ipairs(old) do
    work[i] = { at = to[i], rec = rec, current = i == current }
  end
  mark_in_order(work, current)
  local i = 1
  while i <= #work do
    local e = work[i]
    if e.at and not e.keep then
      table.remove(work, i)
      local p = place_after(work, e.at)
      e.keep = true
      table.insert(work, p, e)
      if p ~= i then
        drag(schedule, i, p, e.rec)
      end
      i = 1
    else
      i = i + 1
    end
  end
  for k, rec in ipairs(new) do
    if not taken[k] then
      local p = place_after(work, k)
      while work[p] and not work[p].at do
        p = p + 1 -- (after the ones that go: a train of the group heading for one goes on to this, as in M.replace)
      end
      add(schedule, rec, p)
      table.insert(work, p, { at = k, rec = rec, keep = true })
    end
  end
  for p, e in ipairs(work) do
    local rec = e.at and new[e.at]
    if rec and not same_record(e.rec, rec) then
      set_waits(schedule, p, e.rec.wait_conditions or {}, rec.wait_conditions or {})
      if value(e.rec, "allows_unloading") ~= value(rec, "allows_unloading") then
        schedule.set_allow_unloading(at(p), value(rec, "allows_unloading"))
      end
    end
  end
  -- The one it is heading for last: it goes on to the next at once.
  for _, last in ipairs({ false, true }) do
    for p = #work, 1, -1 do
      if not work[p].at and work[p].current == last then
        schedule.remove_record(at(p))
        table.remove(work, p)
      end
    end
  end
end

-- The records of `schedule` become `new`. `owner` is its train or platform, `stopped` the field that says it stands
-- ("manual_mode", "paused"): it stays as it is. It goes on to the stop it was going to, `want` when the caller knows
-- which one that is in `new`. Raises the game's error for a list it doesn't take, with the schedule as before.
function M.apply(schedule, owner, stopped, new, want)
  local old, current, stands = schedule.get_records() or {}, schedule.current, owner[stopped]
  want = want or interrupts.still_going_to(old, current, new, same_record)
  local single = #old == 0 or #new == 0 or want ~= nil
  for _, rec in ipairs(new) do
    single = single and (type(rec.station) == "string" or rec.rail ~= nil)
  end
  local done = false
  if single then
    done = pcall(function()
      if #new == 0 then
        schedule.clear_records()
      else
        step_by_step(schedule, old, current, new, want)
      end
    end) and is_now(schedule, new)
  end
  if not done then
    local ok, err = pcall(schedule.set_records, new)
    if not ok then
      if single then
        schedule.set_records(old)
        if old[current] then
          schedule.go_to_station(current)
        end
        owner[stopped] = stands
      end
      error(err, 0)
    end
  end
  if want and schedule.current ~= want then
    schedule.go_to_station(want)
  end
  if owner[stopped] ~= stands then
    owner[stopped] = stands -- (go_to_station starts it)
  end
end

---------------------------------------------------------------------------------------------
-- "Rename all stops with this name": the schedules and interrupts that name the station follow.

-- One tick's work, in budget.lua's units (15-30 us each): about 70 trains looked at. The rest waits for the next ticks:
-- 2,000 trains take half a second, the ones going to that station first. It is no client's work, and must end when
-- the client leaves, so it has its own share and not the client's budget.
local TICK_UNITS = 150
local TRAIN_UNITS = 2
local EDIT_UNITS = 4
local MAX_PASSES = 3

-- Wait conditions that name `old` name `new`: which ones.
local function rename_waits(list, old, new)
  local changed = {}
  for i, w in ipairs(list or {}) do
    if w.station == old then
      w.station = new
      changed[#changed + 1] = i
    end
  end
  return changed
end

local function rename_in_records(schedule, old, new)
  local edits = 0
  for i, rec in ipairs(schedule.get_records() or {}) do
    local waits = rename_waits(rec.wait_conditions, old, new)
    if rec.station == old then
      rec.station = new
      M.replace(schedule, i, rec)
      edits = edits + 1
    else
      for _, k in ipairs(waits) do
        set_wait(schedule, i, k, rec.wait_conditions[k])
        edits = edits + 1
      end
    end
  end
  return edits
end

-- (set_interrupts, not change_interrupt: that would give every train this one's copy.)
local function rename_in_interrupts(schedule, old, new)
  local list = schedule.get_interrupts() or {}
  local edits = 0
  for _, int in ipairs(list) do
    edits = edits + #rename_waits(int.conditions, old, new)
    for _, rec in ipairs(int.targets or {}) do
      edits = edits + #rename_waits(rec.wait_conditions, old, new)
      if rec.station == old then
        rec.station = new
        edits = edits + 1
      end
    end
  end
  if edits > 0 then
    schedule.set_interrupts(list)
  end
  return edits
end

-- One train's; returns what it cost. A group's trains share their records and interrupts: after the first there is
-- nothing left to change but a temporary stop of its own.
local function rename_in_train(train, job)
  local schedule, manual = train.get_schedule(), train.manual_mode
  local edits = rename_in_records(schedule, job.old, job.new)
  local group = train.group or ""
  if group == "" or not job.groups[group] then
    edits = edits + rename_in_interrupts(schedule, job.old, job.new)
    if group ~= "" then
      job.groups[group] = true
    end
  end
  if train.manual_mode ~= manual then
    train.manual_mode = manual
  end
  return TRAIN_UNITS + EDIT_UNITS * edits
end

-- The force's trains, those of `first` before the others.
local function trains_of(force, first)
  local out, seen = {}, {}
  for _, list in ipairs({ first or {}, game.train_manager.get_trains({ force = force }) }) do
    for _, train in pairs(list) do
      if train.valid and not seen[train.id] then
        seen[train.id] = true
        out[#out + 1] = train
      end
    end
  end
  return out
end

-- Goes on with the renames. Every tick (control.lua).
function M.tick()
  local jobs = storage.f3d_renames
  local units = TICK_UNITS
  while jobs and jobs[1] and units > 0 do
    local job = jobs[1]
    local train = job.trains[job.at]
    job.at = job.at + 1
    if train and train.valid then
      local ok, cost = pcall(rename_in_train, train, job)
      if not ok then
        log("[Zenith] a renamed station in train " .. train.id .. "'s schedule: " .. tostring(cost))
      end
      units = units - (ok and cost or TRAIN_UNITS)
    elseif train then
      job.gone = true
      units = units - 1
    elseif job.gone and job.passes < MAX_PASSES and job.force.valid then
      -- Trains were coupled or taken apart meanwhile, which makes new ones of them: once more.
      job.trains, job.at, job.groups, job.gone, job.passes = trains_of(job.force), 1, {}, nil, job.passes + 1
      units = 0
    else
      table.remove(jobs, 1)
    end
  end
  if jobs and not jobs[1] then
    storage.f3d_renames = nil
  end
end

-- Every stop of `force` called `old` is called `new` now: its trains' schedules follow, those of `first` (the trains
-- going there) before the others, from this tick on.
function M.rename_station(force, old, new, first)
  local jobs = storage.f3d_renames or {}
  storage.f3d_renames = jobs
  jobs[#jobs + 1] = { force = force, old = old, new = new, trains = trains_of(force, first), at = 1, groups = {}, passes = 1 }
  M.tick()
end

return M
