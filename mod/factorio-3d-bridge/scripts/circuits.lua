-- The circuit network for machine screens: the signals on an entity's red and green networks,
-- and combinators' settings, which the client can change. Wires themselves ride in the entity
-- records (world.lua, extra.r and extra.g).

local M = {}

local COMBINATORS = {
  ["arithmetic-combinator"] = true, ["decider-combinator"] = true, ["selector-combinator"] = true,
  ["constant-combinator"] = true,
}

function M.is_combinator(e)
  return COMBINATORS[e.type] == true
end

local function signal_list(e, connector)
  local out = {}
  for _, s in pairs(e.get_signals(connector) or {}) do
    local q = s.signal.quality
    q = type(q) == "table" and q.name or q
    out[#out + 1] = { s.signal.type or "item", s.signal.name, s.count, q ~= "normal" and q or nil }
  end
  return out
end

local function network_id(e, connector)
  local ok, net = pcall(function() return e.get_circuit_network(connector) end)
  return ok and net and net.network_id or nil
end

-- {r = [[type, name, count, quality? (not normal)], ...], g = ..., ri?, gi? (network ids)}: what the entity sees on its
-- red and green networks (a combinator's input side), or nil when it is on none. Combinators add
-- `out` = {r, g, ri?, gi?}, their output side.
function M.signals(e)
  local ids = defines.wire_connector_id
  local ok, red = pcall(signal_list, e, ids.circuit_red)
  local ok2, green = pcall(signal_list, e, ids.circuit_green)
  local ri, gi = network_id(e, ids.circuit_red), network_id(e, ids.circuit_green)
  local out_side
  if COMBINATORS[e.type] and e.type ~= "constant-combinator" then
    local ok3, ro = pcall(signal_list, e, ids.combinator_output_red)
    local ok4, go = pcall(signal_list, e, ids.combinator_output_green)
    local roi, goi = network_id(e, ids.combinator_output_red), network_id(e, ids.combinator_output_green)
    if ok3 and ok4 and (roi or goi) then
      out_side = { r = ro, g = go, ri = roi, gi = goi }
    end
  end
  if not (ok and ok2) or (#red == 0 and #green == 0 and not ri and not gi and not out_side) then
    return nil
  end
  return { r = red, g = green, ri = ri, gi = gi, out = out_side }
end

local function section_filters(section)
  local list = {}
  for _, f in pairs(section and section.filters or {}) do
    if f.value and f.value.name then
      local q = f.value.quality
      q = type(q) == "table" and q.name or q
      local entry = { f.value.type or "item", f.value.name, f.min or 0 }
      if q and q ~= "normal" then
        entry[4] = q
      end
      list[#list + 1] = entry
    end
  end
  return list
end

-- What an arithmetic, decider or selector combinator does, as the number of the symbol on its display (a record's
-- `op`, docs/PROTOCOL.md); nil for others and for an operation not known here. Nothing set is Factorio's default.
-- A decider with several conditions gives its first one's.
local ARITHMETIC = { ["+"] = 1, ["-"] = 2, ["*"] = 3, ["/"] = 4, ["%"] = 5, ["^"] = 6, ["<<"] = 7, [">>"] = 8,
  AND = 9, OR = 10, XOR = 11 }
local COMPARE = { ["="] = 1, [">"] = 2, ["<"] = 3, ["\226\137\160"] = 4, ["!="] = 4, ["\226\137\165"] = 5, [">="] = 5,
  ["\226\137\164"] = 6, ["<="] = 6 } -- (the game gives the one-character signs, in UTF-8)
local SELECT = { count = 3, random = 4, ["stack-size"] = 5, ["rocket-capacity"] = 6, ["quality-transfer"] = 7,
  ["quality-filter"] = 7, ["quality-select"] = 7, time = 8 } -- (`select` is 1, the most, or 2, the least)
local OPERATION = {
  ["arithmetic-combinator"] = function(p)
    return ARITHMETIC[p.operation or "*"]
  end,
  ["decider-combinator"] = function(p)
    local first = p.conditions and p.conditions[1]
    return COMPARE[first and first.comparator or "<"]
  end,
  ["selector-combinator"] = function(p)
    if (p.operation or "select") == "select" then
      return p.select_max == false and 2 or 1
    end
    return SELECT[p.operation]
  end,
}
M.OPERATION = OPERATION

function M.operation(e)
  local read = OPERATION[e.type]
  if not read then
    return nil
  end
  local ok, op = pcall(function()
    local b = e.get_control_behavior()
    return read(b and b.parameters or {})
  end)
  return ok and op or nil
end

-- A combinator's settings as plain data: for arithmetic, decider and selector combinators their
-- `parameters` as the game gives them (the client sends the same shape back); for a constant
-- combinator {enabled, signals = [[type, name, count, quality?], ...] (its first section),
-- sections = [{g (group, "" none), on (0/1), m (multiplier), s (signals)}, ...]}.
function M.settings(e)
  local b = e.get_control_behavior()
  if not b then
    return nil
  end
  if e.type == "constant-combinator" then
    local sections = {}
    local ok, count = pcall(function() return b.sections_count end)
    for i = 1, ok and count or 1 do
      local section = b.get_section(i)
      if section then
        local okg, g = pcall(function() return section.group end)
        local oka, on = pcall(function() return section.active end)
        local okm, m = pcall(function() return section.multiplier end)
        sections[#sections + 1] = { g = okg and g or "", on = (not oka or on ~= false) and 1 or 0,
          m = okm and m or 1, s = section_filters(section) }
      end
    end
    return { enabled = b.enabled, signals = sections[1] and sections[1].s or {}, sections = sections }
  end
  return b.parameters
end

local function filters_of(list)
  local filters = {}
  for _, sig in ipairs(list or {}) do
    if type(sig) == "table" and type(sig[2]) == "string" then
      local q = type(sig[4]) == "string" and sig[4] or "normal"
      filters[#filters + 1] = { value = { type = sig[1], name = sig[2], quality = q, comparator = "=" },
        min = math.floor(tonumber(sig[3]) or 0) }
    end
  end
  return filters
end

local function quality_of(value)
  local q = value.quality
  q = type(q) == "table" and q.name or q
  return q or "normal"
end

local function same_signal(a, b)
  return (a.type or "item") == (b.type or "item") and a.name == b.name and quality_of(a) == quality_of(b)
end

-- A section's filters as the game gives them, without its empty slots.
local function filters_in(section)
  local out = {}
  for _, f in pairs(section and section.filters or {}) do
    if f.value and f.value.name then
      out[#out + 1] = f
    end
  end
  return out
end

-- Whether the filters `want` (filters_of's) are what the client is shown of `have` (the game's).
local function shows(want, have)
  if #want ~= #have then
    return false
  end
  for i, w in ipairs(want) do
    if not same_signal(w.value, have[i].value) or w.min ~= (have[i].min or 0) then
      return false
    end
  end
  return true
end

-- The game's filter `f` with the signal and count of `w`; everything else it has stays, whatever a later game adds.
local function changed(f, w)
  local same = same_signal(w.value, f.value)
  if same and w.min == (f.min or 0) then
    return f
  end
  local out = {}
  for k, v in pairs(f) do
    out[k] = v
  end
  out.value, out.min = w.value, w.min
  out.max = f.max and math.max(f.max, w.min)
  -- A range of qualities, or any quality (which has none), can only be asked for with a count of 0 (SignalFilter in
  -- the API): with another count it is that one quality.
  if w.min == 0 and same then
    out.value = f.value
  elseif w.min == 0 and f.value.quality then
    out.value.comparator = f.value.comparator or "="
  end
  return out
end

-- Makes a section's signals those of `list` (as section_filters gives them), where `have` are the filters it had
-- before the command. Only what changed is written: a logistic group's filters are also the requests of the chests,
-- hubs and characters in it, whose maximums, planets, smallest deliveries and quality comparisons the client
-- neither shows nor sends.
local function write_filters(section, list, have)
  local want = filters_of(list)
  if shows(want, filters_in(section)) then
    return
  end
  local used, from = {}, {}
  -- One item can be in it twice ("rare, 50" and "rare or better, 0 to 200"): those with their count first.
  for _, exact in ipairs({ true, false }) do
    for i, w in ipairs(want) do
      for j, f in ipairs(have) do
        if not from[i] and not used[j] and same_signal(w.value, f.value) and (not exact or w.min == (f.min or 0)) then
          used[j], from[i] = true, f
        end
      end
    end
  end
  for i, w in ipairs(want) do
    local f = from[i]
    -- The same item given another quality: its other settings stay.
    if not f and #want == #have and not used[i] and w.value.name == have[i].value.name
      and w.value.type == (have[i].value.type or "item") then
      f, used[i] = have[i], true
    end
    want[i] = f and changed(f, w) or w
  end
  section.filters = want
end

-- Sets what M.settings returns, writing only what differs. With `sections` they are all of them
-- (extra ones are removed); with only `signals`, the first's. Errors (a bad signal name, a wrong
-- shape) are the caller's to report.
function M.apply(e, cb)
  local b = e.get_control_behavior()
  if e.type == "constant-combinator" then
    b = b or e.get_or_create_control_behavior()
    b.enabled = cb.enabled ~= false
    if type(cb.sections) == "table" then
      local want = #cb.sections
      -- All of them read before any is written: of two sections in one group the client changes one and sends
      -- the other as it was, which must not undo the change.
      local had = {}
      for i = 1, want do
        had[i] = filters_in(b.get_section(i))
      end
      for i, sec in ipairs(cb.sections) do
        local section = b.get_section(i) or b.add_section()
        local group = type(sec.g) == "string" and sec.g or ""
        -- A section joined to a group takes the group's signals; editing them edits the group,
        -- as in Factorio. Out of a group it keeps its own (which are another section's when one
        -- before it was deleted).
        local moved = section.group ~= group
        if moved then
          section.group = group
        end
        if type(sec.s) == "table" and not (moved and group ~= "") and (moved or not shows(filters_of(sec.s), had[i])) then
          write_filters(section, sec.s, had[i])
        end
        section.active = sec.on ~= 0
        if tonumber(sec.m) then
          section.multiplier = tonumber(sec.m)
        end
      end
      local ok, count = pcall(function() return b.sections_count end)
      for i = (ok and count or want), want + 1, -1 do
        b.remove_section(i)
      end
      return
    end
    if type(cb.signals) == "table" then
      local section = b.get_section(1) or b.add_section()
      write_filters(section, cb.signals, filters_in(section))
    end
    return
  end
  b = b or e.get_or_create_control_behavior()
  b.parameters = cb
end

return M
