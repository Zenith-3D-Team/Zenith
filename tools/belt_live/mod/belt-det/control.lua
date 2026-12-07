-- Zenith belt determinism probe (tools/belt_live/det.py drives it over RCON: /sc __belt-det__ <lua>).
-- Everything that must survive a save and load is in storage.det: named entities, scheduled Lua
-- snippets (strings, compiled again after a load) and the recorder's lane list. Published Lua API only.
local compiled = {}
local lanes = nil
CHUNKS = {}

local function st()
  if not storage.det then
    storage.det = {named = {}, sched = {}, vars = {}, rec = nil, marks = {}}
  end
  return storage.det
end

ENV = setmetatable({}, {__index = _G})
local function env()
  local d = st()
  ENV.E, ENV.V, ENV.D = d.named, d.vars, d
  ENV.S = game.get_surface("det")
  return ENV
end

local function compile(code)
  local f = compiled[code]
  if not f then
    local err
    f, err = load(code, "=snippet", "t", ENV)
    if not f then error("snippet: " .. tostring(err) .. " in: " .. string.sub(code, 1, 200)) end
    compiled[code] = f
  end
  return f
end

-- ---------------------------------------------------------------- helpers the snippets use
DIR = {n = defines.direction.north, e = defines.direction.east, s = defines.direction.south, w = defines.direction.west}

function ENV.surface(reset)
  local s = game.get_surface("det")
  if not s then
    s = game.create_surface("det", {width = 1024, height = 1024})
    s.generate_with_lab_tiles = true
    s.always_day = true
    s.request_to_generate_chunks({0, 0}, 10)
    s.force_generate_chunk_requests()
  end
  if reset then
    for _, e in pairs(s.find_entities()) do e.destroy() end
    local d = st()
    d.named, d.sched, d.vars, d.rec, d.marks = {}, {}, {}, nil, {}
    lanes = nil
  end
  ENV.S = s
  env()
  return s
end

-- put("transport-belt", x, y, "e", {name = "a"}): tile coordinates of a 1x1 entity's tile (its centre is
-- x + 0.5, y + 0.5); pass centre = true in opts to give the centre itself (splitters, 1x2 loaders).
function ENV.put(name, x, y, dir, opts)
  opts = opts or {}
  local t = {name = name, position = opts.centre and {x, y} or {x + 0.5, y + 0.5}, direction = DIR[dir or "e"],
    force = game.forces.player, create_build_effect_smoke = false}
  if opts.type then t.type = opts.type end
  if opts.fast_replace then t.fast_replace = true t.spill = false end
  local e = ENV.S.create_entity(t)
  if not e then error("could not place " .. name .. " at " .. x .. "," .. y) end
  if opts.name then st().named[opts.name] = e end
  if opts.set then for k, v in pairs(opts.set) do e[k] = v end end
  return e
end

local function step(dir)
  return (dir == "e" and 1 or dir == "w" and -1 or 0), (dir == "s" and 1 or dir == "n" and -1 or 0)
end
ENV.step = step

-- a straight run of belts from (x, y), n long, going dir; returns the list (first = the back)
function ENV.run(x, y, n, dir, belt, name)
  local dx, dy = step(dir)
  local l = {}
  for i = 0, n - 1 do
    l[#l + 1] = ENV.put(belt or "transport-belt", x + dx * i, y + dy * i, dir)
  end
  if name then st().named[name] = l[1] st().named[name .. "_end"] = l[#l] end
  return l
end

-- an infinity chest of `item` unloaded by a 1x1 loader standing at (x, y), onto the tile in front (going dir)
function ENV.source(x, y, dir, item, loader, name)
  local dx, dy = step(dir)
  local c = ENV.put("infinity-chest", x - dx, y - dy, dir)
  c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}}
  local l = ENV.put(loader or "loader-1x1", x, y, dir, {type = "output", name = name})
  return l, c
end

-- a 1x1 loader at (x, y) taking the belt behind it (going dir) into a chest in front. kind "chest": a steel
-- chest that fills (a scheduled snippet empties it); else an infinity chest that deletes everything.
function ENV.sink(x, y, dir, kind, loader, name)
  local dx, dy = step(dir)
  local l = ENV.put(loader or "loader-1x1", x, y, dir, {type = "input"})
  local c
  if kind == "chest" then
    c = ENV.put("steel-chest", x + dx, y + dy, dir, {name = name})
  else
    c = ENV.put("infinity-chest", x + dx, y + dy, dir, {name = name})
    c.remove_unfiltered_items = true
  end
  return l, c
end

function ENV.feed(e, line, item, count)
  local l = e.get_transport_line(line)
  if l.can_insert_at_back() then l.insert_at_back({name = item, count = count or 1}) return true end
  return false
end

function ENV.take_front(e, line)
  local l = e.get_transport_line(line)
  local c = l.get_detailed_contents()
  local it = c[1]
  for _, x in ipairs(c) do if x.position < it.position then it = x end end
  if it and it.position < 0.02 then l.remove_item({name = it.stack.name, count = it.stack.count}) return true end
  return false
end

-- a small deterministic generator kept in storage (V), for sparse or mixed feeds: one stream a key
function ENV.rnd(key, n)
  local v = st().vars
  local x = v[key]
  if not x then
    x = 12345
    for i = 1, #key do x = (x * 31 + string.byte(key, i)) % 2147483648 end
  end
  x = (x * 1103515245 + 12345) % 2147483648
  v[key] = x
  return math.floor(x / 65536) % n
end

function ENV.at(tick, code) table.insert(st().sched, {at = tick, code = code}) end
-- every n ticks counted from the tick it was made (so a scene runs the same whenever it is built)
function ENV.every(n, code, from, to, phase)
  table.insert(st().sched, {every = n, phase = phase or game.tick, from = from or 0, to = to or 4000000000, code = code})
end
function ENV.mark(text) local d = st() d.marks[#d.marks + 1] = {game.tick, text} end

local BELT_TYPES = {"transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter"}

-- start recording every lane of every belt-like entity in the area for `ticks` ticks into script-output/<file>
function ENV.record(file, ticks, area)
  local s = ENV.S
  local ents = s.find_entities_filtered({area = area or {{-500, -500}, {500, 500}}, type = BELT_TYPES})
  table.sort(ents, function(a, b) return a.unit_number < b.unit_number end)
  local meta, list = {}, {}
  for _, e in ipairs(ents) do
    for i = 1, e.get_max_transport_line_index() do
      local l = e.get_transport_line(i)
      local len = l.line_length
      local function pt(q)
        local p = l.get_line_item_position(q)
        return {math.floor(p.x * 256 + 0.5), math.floor(p.y * 256 + 0.5)}
      end
      local shape = ""
      if e.type == "transport-belt" then shape = e.belt_shape
      elseif e.type == "underground-belt" then shape = e.belt_to_ground_type
      elseif e.type == "loader" or e.type == "loader-1x1" then shape = e.loader_type end
      local split = {}
      if e.type == "splitter" or e.type == "lane-splitter" then
        local flt = e.splitter_filter
        local fname = ""
        if flt and flt.name then fname = type(flt.name) == "string" and flt.name or flt.name.name end
        split = {e.splitter_input_priority, e.splitter_output_priority, fname}
      end
      list[#list + 1] = {e, i}
      meta[#meta + 1] = {e.unit_number, e.name, e.type, shape, e.direction, i, math.floor(len * 256 + 0.5),
        pt(0), pt(len / 2), pt(len), math.floor(e.prototype.belt_speed * 256 + 0.5), 0, split}
    end
  end
  local d = st()
  d.rec = {file = file, list = list, t_end = game.tick + ticks, names = {}, name_ids = {}, rows = 0}
  lanes = nil
  helpers.write_file(file, helpers.table_to_json({kind = "meta", tick = game.tick, lanes = meta}) .. "\n", false)
  return #list
end

local function rec_lanes(rec)
  if not lanes then
    lanes = {}
    for j, p in ipairs(rec.list) do
      lanes[j] = p[1].valid and p[1].get_transport_line(p[2]) or false
    end
  end
  return lanes
end
function ENV.relane() lanes = nil end

local buf = {}
local function flush(rec)
  if #buf > 0 then
    helpers.write_file(rec.file, table.concat(buf, "\n") .. "\n", true)
    buf = {}
  end
end

local function record_tick(d, t)
  local rec = d.rec
  local ls = rec_lanes(rec)
  local row = {t}
  local n = 1
  local floor = math.floor
  for j = 1, #ls do
    local l = ls[j]
    if l and l.valid then
      local c = l.get_detailed_contents()
      for k = 1, #c do
        local it = c[k]
        local stack = it.stack
        local nm = stack.name
        local id = rec.name_ids[nm]
        if not id then rec.names[#rec.names + 1] = nm id = #rec.names rec.name_ids[nm] = id end
        row[n + 1] = j
        row[n + 2] = it.unique_id
        row[n + 3] = floor(it.position * 256 + 0.5)
        row[n + 4] = stack.count
        row[n + 5] = id
        n = n + 5
      end
    elseif l then
      lanes = nil
    end
  end
  buf[#buf + 1] = "[" .. table.concat(row, ",") .. "]"
  rec.rows = rec.rows + 1
  if #buf >= 50 then flush(rec) end
  if t >= rec.t_end then
    flush(rec)
    helpers.write_file(rec.file, helpers.table_to_json({kind = "end", names = rec.names, rows = rec.rows,
      marks = d.marks, tick = t}) .. "\n", true)
    helpers.write_file(rec.file .. ".done", tostring(rec.rows), false)
    d.rec = nil
    lanes = nil
  end
end

script.on_event(defines.events.on_tick, function(ev)
  local d = storage.det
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
          d.marks[#d.marks + 1] = {t, s.code}
          table.remove(sched, i)
          lanes = nil
          i = i - 1
        end
      elseif t >= s.from and t < s.to and (t - s.phase) % s.every == 0 then
        compile(s.code)(t)
      end
      i = i + 1
    end
  end
  if d.rec then record_tick(d, t) end
end)

script.on_load(function() compiled = {} lanes = nil buf = {} end)

-- /sc __belt-det__ RUN([==[ code ]==]) : run a snippet now, with the helpers; prints what it returns
function RUN(code)
  env()
  local f, err = load(code, "=run", "t", ENV)
  if not f then rcon.print("ERR compile: " .. tostring(err)) return end
  local ok, res = pcall(f)
  if not ok then rcon.print("ERR run: " .. tostring(res)) return end
  if res ~= nil then rcon.print(type(res) == "table" and helpers.table_to_json(res) or tostring(res)) else rcon.print("ok") end
end
function RUN_CHUNKS()
  local code = table.concat(CHUNKS)
  CHUNKS = {}
  RUN(code)
end
