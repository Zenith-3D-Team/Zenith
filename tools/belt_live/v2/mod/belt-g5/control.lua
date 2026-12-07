-- Scratch measurement mod for Belt v2 G5 (Space Age: spoilage & Aquilo frozen belts).
-- Published Factorio 2.1 Lua API only. Driven over RCON via /sc __belt-g5__ RUN(...).

CHUNKS = {}
local compiled = {}

local function st()
  if not storage.g5 then
    storage.g5 = {
      named = {},
      sched = {},
      rec = nil,
      spy = false,
      events = {},
      marks = {},
    }
  end
  return storage.g5
end

ENV = setmetatable({}, { __index = _G })

local function env()
  local d = st()
  ENV.D = d
  ENV.E = d.named
  return ENV
end

local function compile(code)
  local f = compiled[code]
  if not f then
    local err
    f, err = load(code, "=g5_snippet", "t", ENV)
    if not f then
      error("snippet compile error: " .. tostring(err))
    end
    compiled[code] = f
  end
  return f
end

local EVENT_NAMES = {}
for name, id in pairs(defines.events) do
  EVENT_NAMES[id] = name
end

local STATUS_NAMES = {}
for name, id in pairs(defines.entity_status) do
  STATUS_NAMES[id] = name
end

ENV.EVENT_NAMES = EVENT_NAMES
ENV.STATUS_NAMES = STATUS_NAMES
ENV.DIR = {
  n = defines.direction.north,
  e = defines.direction.east,
  s = defines.direction.south,
  w = defines.direction.west,
}

function ENV.surface_of(name, radius)
  local s = game.get_surface(name)
  if not s then
    local planet = game.planets[name]
    if not planet then
      error("unknown surface/planet: " .. tostring(name))
    end
    s = planet.create_surface()
  end
  local r = radius or 4
  s.request_to_generate_chunks({ 0, 0 }, r)
  s.force_generate_chunk_requests()
  ENV.S = s
  return s
end

function ENV.clear_area(s, area)
  for _, e in pairs(s.find_entities_filtered({ area = area })) do
    if e.valid and e.type ~= "character" then
      e.destroy()
    end
  end
end

function ENV.at(tick, code)
  table.insert(st().sched, { at = tick, code = code })
end

function ENV.every(n, code, from, to, phase)
  table.insert(st().sched, {
    every = n,
    phase = phase or game.tick,
    from = from or 0,
    to = to or 4000000000,
    code = code,
  })
end

function ENV.mark(text)
  local d = st()
  d.marks[#d.marks + 1] = { game.tick, text }
end

function ENV.set_spy(enabled)
  local d = st()
  d.spy = enabled and true or false
  if enabled then
    d.events = {}
  end
end

local function safe_read(fn)
  local ok, val = pcall(fn)
  if ok then
    return true, val
  end
  return false, tostring(val)
end

local function summarize_event(ev)
  local out = { tick = ev.tick, name = EVENT_NAMES[ev.name] or tostring(ev.name) }
  for k, v in pairs(ev) do
    if k ~= "name" and k ~= "tick" then
      local tv = type(v)
      if tv == "number" or tv == "string" or tv == "boolean" then
        out[k] = v
      elseif tv == "userdata" then
        local ok_u, un = pcall(function() return v.unit_number end)
        local ok_n, nm = pcall(function() return v.name end)
        local ok_p, pos = pcall(function() return v.position end)
        out[k] = {
          unit_number = ok_u and un or nil,
          name = ok_n and nm or nil,
          position = ok_p and pos or nil,
        }
      end
    end
  end
  return out
end

-- Register spy on all non-tick events once at module load
local IGNORE_EVENTS = {
  [defines.events.on_tick] = true,
  [defines.events.on_chunk_generated] = true,
  [defines.events.on_chunk_charted] = true,
  [defines.events.on_ai_command_completed] = true,
}

for name, id in pairs(defines.events) do
  if not IGNORE_EVENTS[id] and type(id) == "number" then
    script.on_event(id, function(ev)
      local d = storage.g5
      if d and d.spy then
        d.events[#d.events + 1] = summarize_event(ev)
      end
    end)
  end
end

-- Record belt entities + their transport lines + any spawned units in area every tick
function ENV.start_record(file, ticks, surface_name, area, opts)
  opts = opts or {}
  local s = game.get_surface(surface_name)
  if not s then error("surface not found: " .. tostring(surface_name)) end
  local belt_types = opts.types or {
    "transport-belt", "underground-belt", "splitter",
    "loader", "loader-1x1", "linked-belt", "lane-splitter",
  }
  local ents = s.find_entities_filtered({ area = area, type = belt_types })
  table.sort(ents, function(a, b) return (a.unit_number or 0) < (b.unit_number or 0) end)

  local extra = {}
  if opts.extra_types then
    extra = s.find_entities_filtered({ area = area, type = opts.extra_types })
    table.sort(extra, function(a, b) return (a.unit_number or 0) < (b.unit_number or 0) end)
  end

  local ent_meta = {}
  for _, e in ipairs(ents) do
    local lines_meta = {}
    for i = 1, e.get_max_transport_line_index() do
      local l = e.get_transport_line(i)
      lines_meta[#lines_meta + 1] = {
        index = i,
        line_length = l.line_length,
        total_segment_length = l.total_segment_length,
      }
    end
    local ok_hb, hb = safe_read(function() return e.heat_buffer_prototype and true or false end)
    ent_meta[#ent_meta + 1] = {
      unit_number = e.unit_number,
      name = e.name,
      type = e.type,
      position = e.position,
      direction = e.direction,
      lines = lines_meta,
      has_heat_proto = ok_hb and hb or false,
    }
  end

  local d = st()
  d.rec = {
    file = file,
    surface_name = surface_name,
    area = area,
    ents = ents,
    extra = extra,
    track_units = opts.track_units and true or false,
    t_start = game.tick,
    t_end = game.tick + ticks,
    rows = 0,
  }
  local header = {
    kind = "meta",
    tick = game.tick,
    surface = surface_name,
    entities = ent_meta,
  }
  helpers.write_file(file, helpers.table_to_json(header) .. "\n", false)
  return #ents
end

local buf = {}
local function flush(rec)
  if #buf > 0 then
    helpers.write_file(rec.file, table.concat(buf, "\n") .. "\n", true)
    buf = {}
  end
end

local function read_ent_row(e)
  if not (e and e.valid) then
    return { valid = false }
  end
  local ok_fz, fz = pcall(function() return e.frozen end)
  local ok_fb, fb = pcall(function() return e.frozen_by end)
  local ok_st, st_id = pcall(function() return e.status end)
  local ok_temp, temp = pcall(function() return e.temperature end)
  local ok_nb, nb = pcall(function()
    local bn = e.belt_neighbours
    return bn and { inputs = #bn.inputs, outputs = #bn.outputs } or nil
  end)

  local lines = {}
  local max_idx = 0
  pcall(function() max_idx = e.get_max_transport_line_index() end)
  for i = 1, max_idx do
    local l = e.get_transport_line(i)
    local items = {}
    if l and l.valid then
      local contents = l.get_detailed_contents()
      for k = 1, #contents do
        local it = contents[k]
        local stack = it.stack
        local ok_st2, spoil_tick = pcall(function() return stack.spoil_tick end)
        local ok_sp, spoil_pct = pcall(function() return stack.spoil_percent end)
        local ok_sr, spoil_res = pcall(function()
          local sr = stack.prototype.spoil_result
          return sr and sr.name or nil
        end)
        items[#items + 1] = {
          uid = it.unique_id,
          pos = it.position,
          pos256 = math.floor(it.position * 256 + 0.5),
          name = stack.name,
          count = stack.count,
          quality = stack.quality and stack.quality.name or "normal",
          spoil_tick = ok_st2 and spoil_tick or nil,
          spoil_percent = ok_sp and spoil_pct or nil,
          spoil_result = ok_sr and spoil_res or nil,
        }
      end
    end
    lines[#lines + 1] = {
      idx = i,
      len = l and l.valid and l.line_length or nil,
      seg_len = l and l.valid and l.total_segment_length or nil,
      items = items,
    }
  end

  local fb_out = nil
  if ok_fb and fb then
    if type(fb) == "userdata" then
      local ok_u, un = pcall(function() return fb.unit_number end)
      local ok_nm, nm = pcall(function() return fb.name end)
      fb_out = { unit_number = ok_u and un or nil, name = ok_nm and nm or nil }
    else
      fb_out = fb
    end
  end

  return {
    valid = true,
    u = e.unit_number,
    name = e.name,
    frozen = ok_fz and fz or false,
    frozen_by = fb_out,
    status = ok_st and (STATUS_NAMES[st_id] or st_id) or nil,
    temp = ok_temp and temp or nil,
    nb = ok_nb and nb or nil,
    lines = lines,
  }
end

local function record_tick(d, t)
  local rec = d.rec
  local ents_out = {}
  for _, e in ipairs(rec.ents) do
    ents_out[#ents_out + 1] = read_ent_row(e)
  end
  local extra_out = {}
  for _, e in ipairs(rec.extra) do
    if e and e.valid then
      local ok_temp, temp = pcall(function() return e.temperature end)
      local ok_fz, fz = pcall(function() return e.frozen end)
      local ok_st, st_id = pcall(function() return e.status end)
      extra_out[#extra_out + 1] = {
        u = e.unit_number,
        name = e.name,
        temp = ok_temp and temp or nil,
        frozen = ok_fz and fz or nil,
        status = ok_st and (STATUS_NAMES[st_id] or st_id) or nil,
      }
    else
      extra_out[#extra_out + 1] = { valid = false }
    end
  end

  local units_out = nil
  if rec.track_units then
    local s = game.get_surface(rec.surface_name)
    if s then
      local found = s.find_entities_filtered({ area = rec.area, type = { "unit", "spider-unit" } })
      if #found > 0 then
        units_out = {}
        for _, u in ipairs(found) do
          units_out[#units_out + 1] = {
            unit_number = u.unit_number,
            name = u.name,
            type = u.type,
            position = u.position,
          }
        end
      end
    end
  end

  local events_out = nil
  if d.spy and #d.events > 0 then
    events_out = d.events
    d.events = {}
  end

  local row = {
    kind = "tick",
    t = t,
    ents = ents_out,
    extra = #extra_out > 0 and extra_out or nil,
    units = units_out,
    events = events_out,
  }
  buf[#buf + 1] = helpers.table_to_json(row)
  rec.rows = rec.rows + 1
  if #buf >= 50 then
    flush(rec)
  end
  if t >= rec.t_end then
    flush(rec)
    helpers.write_file(rec.file, helpers.table_to_json({
      kind = "end",
      rows = rec.rows,
      marks = d.marks,
      tick = t,
    }) .. "\n", true)
    helpers.write_file(rec.file .. ".done", tostring(rec.rows), false)
    d.rec = nil
  end
end

script.on_event(defines.events.on_tick, function(ev)
  local d = storage.g5
  if not d then return end
  local t = ev.tick
  local sched = d.sched
  if #sched > 0 then
    env()
    local i = 1
    while i <= #sched do
      local s = sched[i]
      if s.at then
        if s.at <= t then
          compile(s.code)(t)
          d.marks[#d.marks + 1] = { t, s.code }
          table.remove(sched, i)
          i = i - 1
        end
      elseif t >= s.from and t < s.to and (t - s.phase) % s.every == 0 then
        compile(s.code)(t)
      end
      i = i + 1
    end
  end
  if d.rec then
    record_tick(d, t)
  end
end)

script.on_load(function()
  compiled = {}
  buf = {}
end)

function RUN(code)
  env()
  local f, err = load(code, "=g5_run", "t", ENV)
  if not f then
    rcon.print("ERR compile: " .. tostring(err))
    return
  end
  local ok, res = pcall(f)
  if not ok then
    rcon.print("ERR run: " .. tostring(res))
    return
  end
  if res ~= nil then
    rcon.print(type(res) == "table" and helpers.table_to_json(res) or tostring(res))
  else
    rcon.print("ok")
  end
end

function RUN_CHUNKS()
  local code = table.concat(CHUNKS)
  CHUNKS = {}
  RUN(code)
end
