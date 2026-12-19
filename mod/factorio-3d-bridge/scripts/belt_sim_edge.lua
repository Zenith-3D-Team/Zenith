-- Edge flow (`/f3d-bs edge_flow`, on by default (owner), with edge_flow_dead; for a client whose hello says `ef`; downstream-takes plan phase 2).
--
-- Everything past the simulated square reaches the inside only through the lanes that cross its edge. A lane leading
-- out (lane_out: the belt its items go on into isn't loaded) stops and goes as the takes downstream let it, most of
-- them outside what the client simulates; its bursts last 2-4 ticks, shorter than the 6-tick update, so the wall
-- record (`ew`) can't place them. So each tick the lanes leading out that moved lately are sampled (their entry count,
-- front and second item's places: three cheap reads) and each run of movement is sent as one record of `ef`
-- (docs/PROTOCOL.md): [lane key, start tick, distance, ticks]:
--   distance >= 0: a closed run. The lane moved on the `ticks` ticks from `start` (the step to `start` the first) and
--     stood at start + ticks; `distance` is how far its front went in all (1/256 tile): the front item's advance a
--     tick, and on a tick its front item left the lane, that item's place + 1 and the new front's advance from where it
--     was the tick before.
--   -1: an open run (sent once, at `edge_flow_open` ticks running, default 1): moving since `start`, still moving at
--     start + ticks - 1; its closed record follows (or a -2). With `edge_flow_open` under 6 every record is flushed
--     the tick it is made: the client's drawing is about 14 ticks behind the game, and a run told after its end plus
--     the 4-tick flush was drawn late (its motion played once the record came, not on its own ticks: frz_slack 16.5
--     -> 39.2% on station E). `edge_flow_open 6` = the first version (open at 6 ticks, flushed every 4).
--   -2: handed back to the walls: a run over LONG ticks (a flowing lane; `start`, `ticks` the run so far), a run cut by
--     a gap in the sampling, a lane no longer sampled (idle, gone, over the cap, the pressure: `ticks` 0). The client
--     goes by `ew` and the reads for that lane again.
-- Standing and flowing lanes stay on `ew` as before. Nothing at governor pressure EDGE_P (6) or more: every lane
-- handed back, sampling again below it. `edge_flow_cap` (0: none) caps the lanes sampled a tick.
--
-- A plain client (no `ef`) and the switch off: nothing here runs; its reads and walls are unchanged (this module only
-- reads the game). Known limits: wired (circuit) belts, and an inserter straddling the edge (a put ahead of the front
-- counts as the front moving; a take of the front as it leaving).
--
-- State: b.ef (storage, per client): lanes by key, each {unit, line, seen, moved, sampled, n, p1, p2, run start,
-- run distance, run ticks, open sent, flowing, owned, watch n, watch p1}; q the records waiting, qt the first's tick.
-- Changed only from on_tick (M.tick and the watch's note, both inside belt_sim.lua's tick), from game reads: the same
-- on every peer.
local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")

local M = {}
local H, B = nil, nil
local O = options.O

local WIDTH = 4
local PER = 200
-- Lanes not moved for this long are left to the walls (handed back).
local LATE = 1800
-- A lane the watch hasn't seen leading out for this long is dropped (not loaded, or no longer leading out).
local SEEN_MAX = 60
-- A lane new to the list is sampled this long before the watch has seen it move.
local GRACE = 300
local GRACE_LEAN = 60
-- An open record once a run is this long; a run this long is a flow, handed back.
local OPEN_AT = 6
local LONG = 60
local HEARTBEAT = 12
-- Records wait at most this many ticks to go together.
local FLUSH = 4
-- The governor's pressure at which sampling stops.
local EDGE_P = 6
M.LATE, M.LONG, M.OPEN_AT, M.EDGE_P, M.HEARTBEAT = LATE, LONG, OPEN_AT, EDGE_P, HEARTBEAT

-- rec fields
local UNIT, LINE, SEEN, MOVED, SAMPLED, N, P1, P2, RS, RD, RT, OPEN, FLOW, OWNED, WN, WP, CAPPED, HB_T = 1, 2, 3, 4, 5, 6, 7, 8, 9,
  10, 11, 12, 13, 14, 15, 16, 17, 18

function M.init(h, b)
  H, B = h, b
end

local function count(name, n)
  local c = B.counts
  c[name] = (c[name] or 0) + (n or 1)
end

-- Whether this client is sent edge flow.
function M.on()
  if not O.edge_flow then
    return false
  end
  local c = storage.f3d.client
  return c ~= nil and c.ef == true
end

local function pressure()
  local g = storage.f3d_gov
  return g and g.p or 0
end

local function late_ticks()
  if O.edge_flow_lean then
    return math.max(1, math.floor(tonumber(O.edge_flow_late) or 300))
  end
  return LATE
end

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  return keys
end

-- Whether `edge_flow` actively owns lane `key` on the client (actually sampling and has sent an open/closed run,
-- not shed, not flowing, not capped, not idle).
function M.owns(b, key)
  if not M.on() then
    return false
  end
  local e = b and b.ef
  if not e or e.shed then
    return false
  end
  local r = e.lanes[key]
  if not r or not r[OWNED] or r[FLOW] or r[CAPPED] then
    return false
  end
  local now = game.tick
  if r[SAMPLED] < now - 1 then
    return false
  end
  return now - r[MOVED] <= late_ticks()
end

-- Ticks a run goes before its open record (`edge_flow_open`, 1..59; 6 the first version's OPEN_AT).
local function open_at()
  local n = math.floor(tonumber(O.edge_flow_open) or OPEN_AT)
  if n < 1 then
    return 1
  elseif n >= LONG then
    return LONG - 1
  end
  return n
end

local function push(e, key, a, d, t)
  local q = e.q
  local m = #q
  if m == 0 then
    e.qt = game.tick
  end
  q[m + 1], q[m + 2], q[m + 3], q[m + 4] = key, a, d, t
end

-- Hands a lane back to the walls: its run under way (if any) as a -2 from its start, else a -2 with 0 ticks; only
-- when the client was sent anything of it since its last hand-back.
local function hand_back(e, key, r, now)
  if r[RS] ~= 0 and not r[FLOW] then
    push(e, key, r[RS], -2, r[RT])
  elseif r[OWNED] then
    push(e, key, now, -2, 0)
  end
  r[OWNED], r[RS], r[RD], r[RT], r[OPEN], r[FLOW], r[HB_T] = false, 0, 0, 0, false, false, 0
  r[SAMPLED] = -1
  count("ef_handbacks")
end

-- (The watch, belt_sim_watch.lua watch_lane: a lane leading out checked on `now` with `n` entries, front at `p1`.)
-- Registers it, and marks it moved when the check differs from its last.
function M.note(b, key, unit, i, n, p1)
  local e = b.ef
  if not e then
    e = { lanes = {}, q = {}, qt = 0 }
    b.ef = e
  end
  local now = game.tick
  local r = e.lanes[key]
  local late = late_ticks()
  local grace = O.edge_flow_lean and GRACE_LEAN or GRACE
  if not r then
    r = { unit, i, now, now - late + grace, -1, -1, -1, -1, 0, 0, 0, false, false, false, n, p1 }
    e.lanes[key] = r
    count("ef_lanes")
    return
  end
  r[SEEN] = now
  if n ~= r[WN] or p1 ~= r[WP] then
    r[MOVED] = math.max(r[MOVED], now)
    if O.edge_flow_lean and r[FLOW] and n == 0 then
      r[RS], r[RD], r[RT], r[OPEN], r[FLOW], r[SAMPLED], r[HB_T] = 0, 0, 0, false, false, -1, 0
    end
  end
  r[WN], r[WP] = n, p1
end

-- Called by the watch when a `FLOW` lane is observed standing (`same`): re-arms sampling.
function M.note_still(b, key)
  local e = b.ef
  local r = e and e.lanes[key]
  if r and r[FLOW] then
    r[RS], r[RD], r[RT], r[OPEN], r[FLOW], r[SAMPLED], r[HB_T] = 0, 0, 0, false, false, -1, 0
    r[MOVED] = game.tick
  end
end

-- Called by the watch when a packed edge lane shifted a whole gap (same n/p1, different front uid): keeps `MOVED`
-- current so `edge_flow_lean` doesn't time out a flowing lane every `edge_flow_late` ticks.
function M.note_moved(b, key)
  local e = b.ef
  local r = e and e.lanes[key]
  if r then
    r[MOVED] = math.max(r[MOVED], game.tick)
  end
end

-- One lane sampled on `now`: three reads, the run bookkeeping.
local function sample(e, key, r, line, gip, now)
  local n = #line
  if H.mark then H.mark(key, "edge_sample", n) end
  local p1, p2 = -1, -1
  if n >= 1 then
    p1 = H.fixed(gip(1))
    if n >= 2 then
      p2 = H.fixed(gip(2))
    end
  end
  count("ef_samples")
  if r[SAMPLED] == now - 1 and r[N] >= 0 then
    local n0, a0, b0 = r[N], r[P1], r[P2]
    local d = 0
    if n0 > 0 then
      if n == 0 then
        d = a0 + 1
      elseif p1 > a0 then
        -- (the front item left: its place + 1, and the new front's advance from its place the tick before)
        d = a0 + 1 + (b0 >= 0 and math.max(0, b0 - p1) or 0)
      elseif p1 < a0 then
        d = a0 - p1
      end
    end
    if d > 0 then
      local hb_on = O.edge_heartbeat
      if r[RS] == 0 then
        r[RS], r[RD], r[RT], r[OPEN], r[FLOW] = now, 0, 0, false, false
      end
      r[RD], r[RT] = r[RD] + d, r[RT] + 1
      local tot_t = hb_on and ((r[HB_T] or 0) + 1) or r[RT]
      if hb_on then
        r[HB_T] = tot_t
      end
      r[MOVED] = now
      if not r[FLOW] then
        if tot_t >= LONG then
          push(e, key, r[RS], -2, r[RT])
          r[FLOW], r[OWNED] = true, false
          if hb_on then r[HB_T] = 0 end
          count("ef_flows")
        elseif hb_on and r[RT] >= HEARTBEAT then
          -- Close a bounded 12t segment; the next moving tick opens a fresh segment at start = seg_end + 1
          -- so belt_v2_adapter's [last, mode 2, 0] event is superseded rather than killing a future replay.
          push(e, key, r[RS], r[RD], r[RT])
          r[OWNED] = true
          r[RS], r[RD], r[RT], r[OPEN] = 0, 0, 0, false
          count("ef_hb")
        elseif (r[RT] == open_at() or (hb_on and tot_t > r[RT] and r[RT] == 1)) and not r[OPEN] then
          push(e, key, r[RS], -1, r[RT])
          r[OPEN], r[OWNED] = true, true
          count("ef_open")
        end
      end
    elseif r[RS] ~= 0 then
      if not r[FLOW] then
        push(e, key, r[RS], r[RD], r[RT])
        r[OWNED] = true
        count("ef_runs")
      end
      r[RS], r[RD], r[RT], r[OPEN], r[FLOW], r[HB_T] = 0, 0, 0, false, false, 0
    elseif r[HB_T] and r[HB_T] ~= 0 then
      r[HB_T] = 0
    end
  elseif r[RS] ~= 0 then
    -- (a gap in the sampling: the run's end unknown)
    if not r[FLOW] then
      push(e, key, r[RS], -2, r[RT])
      r[OWNED] = false
      count("ef_gaps")
    end
    r[RS], r[RD], r[RT], r[OPEN], r[FLOW], r[HB_T] = 0, 0, 0, false, false, 0
  elseif r[HB_T] and r[HB_T] ~= 0 then
    r[HB_T] = 0
  end
  r[N], r[P1], r[P2], r[SAMPLED] = n, p1, p2, now
end

local function flush(e, force)
  local q = e.q
  local immediate = open_at() < OPEN_AT and (not O.edge_flow_flush_even or game.tick % 2 == 0)
  if #q == 0 or not (force or game.tick - e.qt >= FLUSH or immediate) then
    return
  end
  e.q, e.qt = {}, 0
  if not storage.f3d.client then
    return
  end
  local bytes = transport.send_groups("ef", q, WIDTH, PER) or 0
  count("ef_bytes", bytes)
  count("ef_msgs")
end

-- Every tick (belt_sim.lua M.tick), this client's lanes leading out that moved lately.
function M.tick(b)
  local e = b.ef
  if not e then
    return
  end
  local now = game.tick
  if not M.on() then
    -- (switch off or the client stopped saying ef: handed back if it still listens, then forgotten)
    local c = storage.f3d.client
    if c and c.ef then
      for _, key in ipairs(sorted_keys(e.lanes)) do
        hand_back(e, key, e.lanes[key], now)
      end
      flush(e, true)
    end
    b.ef = nil
    return
  end
  if pressure() >= EDGE_P or options.edge_shed() then
    if not e.shed then
      for _, key in ipairs(sorted_keys(e.lanes)) do
        hand_back(e, key, e.lanes[key], now)
      end
      e.shed = true
      count("ef_shed")
    end
    flush(e, true)
    return
  end
  e.shed = nil
  local late = late_ticks()
  local cap = options.edge_cap(O.edge_flow_cap)
  local lean = O.edge_flow_lean
  -- Only lanes with work need ordering. Classify without emitting anything, then preserve
  -- the original hand-back, sampling and removal order, including ties at the cap.
  local gone, idle, act = nil, nil, {}
  for key, r in pairs(e.lanes) do
    local belt_rec = b.belts[r[UNIT]]
    local belt = belt_rec and belt_rec[1]
    r[CAPPED] = nil
    if now - r[SEEN] > SEEN_MAX or not (belt and belt.valid and b.lanes[key]) then
      gone = gone or {}
      gone[#gone + 1] = key
    elseif now - r[MOVED] <= late then
      -- (edge_flow_lean: lanes skipped as flowing or empty don't consume `edge_flow_cap` slots from active lanes.)
      if not (lean and (r[FLOW] or (r[N] == 0 and r[WN] == 0 and r[RS] == 0))) then
        act[#act + 1] = key
      end
    elseif r[SAMPLED] >= 0 then
      idle = idle or {}
      idle[#idle + 1] = key
    end
  end
  if idle then
    table.sort(idle)
    for _, key in ipairs(idle) do
      hand_back(e, key, e.lanes[key], now)
      count("ef_idle")
    end
  end
  if cap > 0 and #act > cap then
    -- (over the cap: the lanes that moved last first; the rest handed back)
    local lanes = e.lanes
    table.sort(act, function(x, y)
      local mx, my = lanes[x][MOVED], lanes[y][MOVED]
      if mx ~= my then
        return mx > my
      end
      return x < y
    end)
    for j = cap + 1, #act do
      local r = lanes[act[j]]
      r[CAPPED] = true
      if r[SAMPLED] >= 0 then
        hand_back(e, act[j], r, now)
        count("ef_capped")
      end
      act[j] = nil
    end
  else
    table.sort(act)
  end
  for _, key in ipairs(act) do
    local r = e.lanes[key]
    local belt = b.belts[r[UNIT]][1]
    local lines = H.lines_of(belt, r[UNIT])
    local line = lines[r[LINE]]
    local f = H.fns(lines, r[LINE])
    sample(e, key, r, line, f and f[2] or line.get_item_position, now)
  end
  if gone then
    table.sort(gone)
    for _, key in ipairs(gone) do
      local r = e.lanes[key]
      hand_back(e, key, r, now)
      e.lanes[key] = nil
    end
  end
  flush(e, false)
end

return M
