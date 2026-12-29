-- Mods' drawings in the world (LuaRendering: text, lines, circles and rectangles), sent to a client whose hello says
-- `dr` 1, near it and on change, as `rdr` (docs/PROTOCOL.md). `/f3d-perf drawings off` stops the reading.
--
-- There is no event for a new or changed drawing. Ids rise one by one across all mods, so an invisible line drawn and
-- destroyed says how far they have got, and each id since the last look is asked for by number. Ones already there
-- are listed once, when the client starts. Removed ones report themselves (on_object_destroyed). Held ones are read
-- again a few a tick. Every number a tick is fixed and paid from the work budget, and the state is in storage, so
-- every peer does the same; only the sending differs.

local transport = require("scripts.transport")
local world = require("scripts.world")
local budget = require("scripts.budget")
local perf = require("scripts.perf")
local puppet = require("scripts.puppet")

local M = {}

M.SCAN = 6           -- ticks between marker lines
M.LOOKUPS = 200      -- ids asked for a tick
M.READS = 16         -- new ones read a tick
M.REREADS = 20       -- held ones read again a tick
M.CAP = 2000         -- sent to one client
M.TRACKED = 10000    -- held (on the client's surface), in range or not
M.BACKLOG = 5000     -- ids behind before the list is taken instead
M.LIST_GAP = 600     -- ticks between two whole listings after a backlog
local TEXT_MAX = 200 -- bytes

local KINDS = { text = 1, line = 2, circle = 3, rectangle = 4 }
local H_ALIGN = { left = 0, center = 1, right = 2 }
local V_ALIGN = { top = 0, middle = 1, baseline = 2, bottom = 3 }

local floor = math.floor

local function fixed(v)
  return floor((v or 0) * 256 + 0.5)
end

local function xy(p)
  if not p then
    return 0, 0
  end
  return p.x or p[1] or 0, p.y or p[2] or 0
end

-- A target as {unit, x, y} in 1/256 tile, the unit 0 when it isn't on an entity; and the point for the range check.
-- nil when its entity is gone.
local function point(t)
  if not t then
    return nil
  end
  if t.type == "cursor" or t.type == "build-cursor" then
    return nil  -- (Factorio's own mouse: there is nowhere to put it)
  end
  local ox, oy = xy(t.offset)
  local e = t.entity
  if e then
    if not e.valid then
      return nil
    end
    local x, y = xy(e.position)
    return e.unit_number or 0, fixed(x + ox), fixed(y + oy), { x = x + ox, y = y + oy }
  end
  local x, y = xy(t.position or t)
  return 0, fixed(x + ox), fixed(y + oy), { x = x + ox, y = y + oy }
end

local function channel(v)
  return floor(math.max(0, math.min(1, v or 0)) * 255 + 0.5)
end

local function has(list, value)
  for _, v in pairs(list) do
    -- (`players` may name them by index or name instead of the player itself.)
    if v == value or v == value.index or v == value.name or (type(v) ~= "number" and type(v) ~= "string" and v.index == value.index) then
      return true
    end
  end
  return false
end

-- Whether the client's force and player are among those the drawing is for.
local function for_us(o)
  local s = storage.f3d
  local c = s.puppet
  local forces, players = o.forces, o.players
  local valid = c ~= nil and c.valid
  if forces and next(forces) ~= nil then
    if not (valid and has(forces, c.force)) then
      return false
    end
  end
  if players and next(players) ~= nil then
    -- (A claimed or hosted player's character has no c.player while Zenith plays it.)
    local player = valid and (puppet.player_of(c) or puppet.held_for())
    if not (player and has(players, player)) then
      return false
    end
  end
  return true
end

local function short(text)
  if type(text) == "string" and #text > TEXT_MAX then
    return (text:sub(1, TEXT_MAX):gsub("[\192-\255][\128-\191]*$", ""))
  end
  return text
end

-- The record of `o` as the client should have it, or nil (not visible, not for us, out of range, gone).
local function read(o)
  if not o.visible or o.render_mode == "chart" or not for_us(o) then
    return nil
  end
  local kind = KINDS[o.type]
  local color = o.color or {}
  local surface = o.surface
  local flags = (o.only_in_alt_mode and 1 or 0)
  local rec = { o.id, kind, 0, channel(color.r or color[1]), channel(color.g or color[2]), channel(color.b or color[3]),
    channel(color.a or color[4] or 1), o.time_to_live or 0 }
  local near, away = false, nil
  local focus = storage.f3d.focus
  local function add(t)
    local unit, x, y, at = point(t)
    if unit == nil then
      return false
    end
    rec[#rec + 1], rec[#rec + 2], rec[#rec + 3] = unit, x, y
    near = near or world.is_subscribed(surface, at)
    if focus then
      local d = (at.x - focus.x) ^ 2 + (at.y - focus.y) ^ 2
      away = away and math.min(away, d) or d
    end
    return true
  end
  if kind == 3 then
    if not add(o.target) then
      return nil
    end
    rec[#rec + 1] = fixed(o.radius)
    rec[#rec + 1] = floor((o.width or 0) * 8 + 0.5) -- pixels (32 a tile) to 1/256 tile
    flags = flags + (o.draw_on_ground and 2 or 0) + (o.filled and 4 or 0)
  elseif kind == 4 then
    if not (add(o.left_top) and add(o.right_bottom)) then
      return nil
    end
    rec[#rec + 1] = floor((o.width or 0) * 8 + 0.5)
    flags = flags + (o.draw_on_ground and 2 or 0) + (o.filled and 4 or 0)
  elseif kind == 2 then
    if not (add(o.from) and add(o.to)) then
      return nil
    end
    rec[#rec + 1] = floor((o.width or 0) * 8 + 0.5)
    rec[#rec + 1] = fixed(o.gap_length)
    rec[#rec + 1] = fixed(o.dash_length)
    rec[#rec + 1] = fixed(o.dash_offset)
    flags = flags + (o.draw_on_ground and 2 or 0)
  else
    if not add(o.target) then
      return nil
    end
    rec[#rec + 1] = floor((o.scale or 1) * 1000 + 0.5)
    rec[#rec + 1] = H_ALIGN[o.alignment] or 0
    rec[#rec + 1] = V_ALIGN[o.vertical_alignment] or 0
    rec[#rec + 1] = floor((o.orientation or 0) * 1000 + 0.5)
    rec[#rec + 1] = short(o.text) or ""
    flags = flags + (o.scale_with_zoom and 8 or 0) + (o.use_rich_text and 16 or 0)
  end
  if not near then
    return nil
  end
  -- (Blinking, in ticks, above the flags' bits; a kind without it keeps 0.)
  local has_blink, blink = pcall(function() return o.blink_interval end)
  rec[3] = flags + 32 * (has_blink and type(blink) == "number" and floor(blink) or 0)
  return rec, away or 0
end

-- What says it changed: everything but the time left.
local function signature(rec)
  local parts = {}
  for i = 2, #rec do
    local v = rec[i]
    if i ~= 8 then
      parts[#parts + 1] = type(v) == "table" and helpers.table_to_json(v) or tostring(v)
    end
  end
  return table.concat(parts, "|")
end

-- An invisible line made and destroyed: its id.
local function marker(surface)
  local o = rendering.draw_line({ color = { 0, 0, 0, 0 }, width = 1, from = { 0, 0 }, to = { 0, 0 },
    surface = surface, visible = false })
  local id = o.id
  o.destroy()
  return id
end

local function list_all(st)
  st.listed = game.tick
  st.join, st.join_i = rendering.get_all_objects(), 1
end

local function fresh(s)
  local surface = world.surface()
  local st = { si = s.surface_index, known = {}, order = {}, cursor = 1, queue = {}, head = 1, tail = 0,
    sent = 0, more = 0, dels = {} }
  st.next = marker(surface) + 1
  st.upto = st.next - 1
  list_all(st)
  s.draw = st
  transport.send_reliable({ t = "rdr", clear = 1 })
  return st
end

local function track(st, o, si)
  if not (o and o.valid) or not KINDS[o.type] or o.surface.index ~= si then
    return
  end
  local id = o.id
  local tags = storage.f3d_tag_ids
  if st.known[id] or (tags and tags[id]) or #st.order >= M.TRACKED then
    return
  end
  st.known[id] = { o = o }
  st.tail = st.tail + 1
  st.queue[st.tail] = id
end

-- One held drawing read again: put in `add` when new or changed, in `del` when it left.
local function look(st, id, add)
  local k = st.known[id]
  if not k then
    return false
  end
  local rec, away
  if k.o.valid then
    local ok, r, d = pcall(read, k.o)
    if ok then
      rec, away = r, d
    end
  else
    st.known[id] = nil
  end
  -- Over the cap the nearest to the focus stay: the farthest one seen gives way to a nearer one.
  if rec and not k.sig and st.sent >= M.CAP then
    st.more = st.more + 1
    local far = st.far and st.known[st.far]
    if far and far.sig and away < st.far_away then
      far.sig = nil
      st.sent = st.sent - 1
      st.dels[#st.dels + 1] = st.far
      st.far = nil
    else
      rec = nil
    end
  end
  if rec and (not st.far or st.far == id or away > st.far_away) then
    st.far, st.far_away = id, away
  end
  if not rec then
    if k.sig then
      k.sig = nil
      st.sent = st.sent - 1
      st.dels[#st.dels + 1] = id
    end
    return st.known[id] ~= nil
  end
  local sig = signature(rec)
  if sig ~= k.sig then
    if not k.sig then
      st.sent = st.sent + 1
    end
    k.sig = sig
    add[#add + 1] = rec
  end
  return true
end

-- A drawing destroyed (control.lua on_object_destroyed), for the client served now.
function M.gone(id)
  local s = storage.f3d
  local st = s and s.draw
  local k = st and st.known[id]
  if not k then
    return
  end
  st.known[id] = nil
  if k.sig then
    st.sent = st.sent - 1
    st.dels[#st.dels + 1] = id
  end
end

function M.tick()
  local s = storage.f3d
  local client = s.client
  if not (client and client.dr and perf.on("drawings")) then
    if s.draw then
      s.draw = nil
      if client then
        transport.send_reliable({ t = "rdr", clear = 1 })
      end
    end
    return
  end
  local st = s.draw
  if not st or st.si ~= s.surface_index then
    st = fresh(s)
  end
  local si = st.si
  local add = {}

  if game.tick % M.SCAN == 0 then
    st.upto = marker(world.surface()) - 1
    if st.upto - st.next > M.BACKLOG and game.tick - (st.listed or 0) >= M.LIST_GAP then
      -- A mod draws faster than they can be asked for: the ones that live are listed instead.
      st.next = st.upto + 1
      list_all(st)
    end
  end

  -- Ones listed at the start (the list's one call is the only cost that can't be spread).
  if st.join and budget.can(10, "draw", 0.1) then
    local n = math.min(#st.join, st.join_i + M.LOOKUPS - 1)
    for i = st.join_i, n do
      track(st, st.join[i], si)
    end
    budget.spend(10, "draw")
    st.join_i = n + 1
    if n >= #st.join then
      st.join, st.join_i = nil, nil
    end
  end

  if st.next <= st.upto and budget.can(10, "draw", 0.1) then
    local last = math.min(st.upto, st.next + M.LOOKUPS - 1)
    for id = st.next, last do
      track(st, rendering.get_object_by_id(id), si)
    end
    budget.spend(math.ceil((last - st.next + 1) / 20), "draw")
    st.next = last + 1
  end

  local reads = 0
  while st.head <= st.tail and reads < M.READS and budget.can(2, "draw", 0.1) do
    local id = st.queue[st.head]
    st.queue[st.head] = nil
    st.head = st.head + 1
    reads = reads + 1
    budget.spend(2, "draw")
    local k = st.known[id]
    if k then
      if k.o.valid then
        script.register_on_object_destroyed(k.o)
      end
      if look(st, id, add) then
        st.order[#st.order + 1] = id
      end
    end
  end
  if st.head > st.tail then
    st.head, st.tail = 1, 0
  end

  local again = 0
  local most = math.min(M.REREADS, #st.order)
  while again < most and #st.order > 0 and budget.can(2, "draw", 0.1) do
    if st.cursor > #st.order then
      st.cursor = 1
    end
    again = again + 1
    budget.spend(2, "draw")
    if look(st, st.order[st.cursor], add) then
      st.cursor = st.cursor + 1
    else
      st.order[st.cursor] = st.order[#st.order]
      st.order[#st.order] = nil
    end
  end

  if #add > 0 or #st.dels > 0 then
    local msg = { t = "rdr" }
    if #add > 0 then
      msg.a = add
    end
    if #st.dels > 0 then
      msg.x = st.dels
      st.dels = {}
    end
    if st.more > 0 then
      msg.more = st.more
      st.more = 0
    end
    transport.send_reliable(msg)
  end
end

return M
