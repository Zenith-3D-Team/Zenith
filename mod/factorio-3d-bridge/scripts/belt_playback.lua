-- Belt playback (`/f3d-bs playback`, off by default; for a client whose hello says `pb`).
--
-- Near the camera a client can draw belts between two real readings instead of predicting them. So the lanes nearest
-- the focus are each read whole every `playback_every` ticks, a share of them every tick, and one message `pb` goes
-- EVERY tick (docs/PROTOCOL.md), also when nothing changed: a tick missing at the client is a lost reading. The message
-- is never sent again; it heals by itself:
--   * a lane is listed when its items or places differ from its last reading, or differed at the reading before (so each
--     change is told twice), and on every REFRESH'th reading whatever it shows;
--   * an item's kind and stack are told when it is first listed, at its next reading, and on its lane's refresh;
--   * a lane that left is told on the two next ticks of its phase.
--
-- A lane is read on the ticks with tick % every == its phase, which never changes while it stays. A joined line keeps
-- one phase (an item crossing from one lane into the next is then never seen twice or not at all): a lane takes the
-- phase of the lane it leads into, else of one leading into it, else the least used one (phase_for). A splitter's
-- inputs and outputs are not joined. A phase holds at most PHASE_SHARE times its fair share of `playback_lanes`: a line
-- that fills it goes on with another from there.
--
-- Which lanes: whole belts Belt v2 has loaded (bs.belts, found by tile in bs.at), nearest to the focus first, inside
-- the client's view (focus.vr), at most `playback_lanes`. Chosen again when the focus moved a tile or belts changed, at
-- most every CHOOSE_EVERY ticks: rings of tiles outwards, each belt judged as its ring is done (scan_step), then those
-- no longer chosen leave (sweep_step) and the new ones join. A belt already in counts as KEEP tiles nearer than it is,
-- so standing at an edge doesn't flicker.
--
-- All of that is paid for in steps, WORK a tick (about 0.1 us each; the costs C_* are what a thing takes at most), and
-- goes on next tick where it stopped. Steps are counted, never timed, and hang on nothing a peer has only for itself:
-- the same on every peer.
--
-- Never another team's belts: may_play is the one test of that, asked of every belt before it comes in, and of those in
-- the set again every CHOOSE_EVERY ticks (check_step).
--
-- When the game slows it gives way before Belt v2 does: `playback_lanes` lanes at the client's rate level 0 (rate.level_of:
-- its own Hold 60 UPS, the governor's level and the floor several players get), `playback_lanes_1` at 1, `playback_lanes_2`
-- from 2 on; 0 is off. Fewer lanes: the furthest leave, told like any that leave. Off: it stops, and later starts again from
-- nothing. A higher level counts at once, a lower one a level at a time, each after CALM ticks below (level_now).
-- Belt v2 runs on unchanged underneath; what is read here it does not read again this tick (H.share_open).
--
-- State: bs.pb (storage, per client), and storage.f3d's pb_live (a reading was sent since the last stop), pb_stop
-- (stop messages still to send), pb_level (the level gone by, nil for 0) and pb_hold (the last tick the client was at that
-- level or over it). Changed only from on_tick, from game reads
-- and records in storage, in an order that doesn't hang on pairs(): the same on every peer. Module-local, made again
-- when missing: the lanes' read functions (`fn`, `count_fn`), buffers.
local transport = require("scripts.transport")
local profile = require("scripts.profile")
local options = require("scripts.belt_sim_options")
local rate = require("scripts.rate")
local registry = require("scripts.registry")
local spoilage = require("scripts.spoilage")

local M = {}
local H, B = nil, nil
local O = options.O

local VERSION = 3  -- (bs.pb's form)
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local pack, unpack, concat = string.pack, table.unpack, table.concat

local LANE_KEYS = 8
local REFRESH = 10
local CHOOSE_EVERY = 15
local KEEP = 2
local CALM = 120
local STOP_TICKS = 3
-- Steps a tick: for all of the choosing; and how much of it leaving and joining may take before the scan goes on.
local WORK = 3000
local WORK_SET = 1800
local C_CHECK, C_NOTE, C_SWEEP, C_LEAVE, C_JOIN, C_LANE = 8, 15, 2, 20, 20, 40
local C_IN, C_NEW, C_NEXT, C_ENDS, C_FEED = 4, 14, 8, 60, 4
local JOIN_BELTS = 12
-- The set is asked whose it is (may_play) in rounds this long, so each belt within twice that less one: 13 ticks.
local CHECK_EVERY = 7
-- Belts passed over as another force's are asked again this often.
local HELD_EVERY = 120
-- Lanes a joining lane looks down its line for a phase, at most.
local WALK = 40
local PHASE_SHARE = 1.5
-- Belts built that wait to be looked at; more, and they are left for the next scan.
local NOTES = 40
-- How long an item not listed is remembered as told (up to twice this); longer than any refresh (12 * REFRESH).
local TOLD_TICKS = 600
-- A belt with a longer line is left to Belt v2 (a lane's count is one byte, a place two).
local LINE_MAX = 60
local ASPECT = 1.78
local VIEW_MAX = 96
local PART_BYTES = { bin = 48000, json = 16000 }
local HEAD_BYTES = 20
local W32 = 4294967296
-- info[uid] = item id * 16 + (8: it spoils, read again when told) + stack; + PEND while it was told once only.
local PEND = 1099511627776
M.REFRESH, M.CALM, M.STOP_TICKS, M.CHOOSE_EVERY, M.KEEP, M.TOLD_TICKS = REFRESH, CALM, STOP_TICKS, CHOOSE_EVERY, KEEP, TOLD_TICKS

function M.init(h, b)
  H, B = h, b
end

local function count(name, n)
  local c = B.counts
  c[name] = (c[name] or 0) + (n or 1)
end

local spent = 0  -- steps this tick
M.work, M.WORK = 0, WORK  -- (tests: the last tick's steps)

local fn, count_fn = {}, {}  -- lane key -> its line's get_detailed_contents / get_item_count
local fmts = setmetatable({}, { __index = function(t, n)
  local f = "<I6B" .. string.rep("I4I2", n)
  t[n] = f
  return f
end })
local item_fmts = setmetatable({}, { __index = function(t, n)
  local f = "<" .. string.rep("I4I2B", n)
  t[n] = f
  return f
end })

local function every()
  return max(4, min(12, floor(tonumber(O.playback_every) or 6)))
end

local CAPS = { [0] = { "playback_lanes", 900 }, { "playback_lanes_1", 450 }, { "playback_lanes_2", 0 } }

-- The most lanes at a level: never more than at the one below it.
local function lane_cap(level)
  local cap = 8000
  for l = 0, level do
    cap = min(cap, max(0, floor(tonumber(O[CAPS[l][1]]) or CAPS[l][2])))
  end
  return cap
end

-- The level playback goes by, 0 to 2: up with the client's rate level at once, down one after CALM ticks below it, so a
-- rate level going up and down doesn't bring lanes in and out.
local function level_now(s, now)
  local l, was = min(#CAPS, rate.level_of(s)), s.pb_level or 0
  if l < was then
    if now - s.pb_hold < CALM then
      return was
    end
    l = was - 1
  end
  s.pb_level, s.pb_hold = l > 0 and l or nil, l > 0 and now or nil
  return l
end

-- A belt's lines from Belt v2's cache, looked up again when they are dead (their belt stands, but the game made it new
-- lines): a peer that has just joined has only live ones.
local function lines_of(belt, unit)
  local lines = H.lines_of(belt, unit)
  if #lines > 0 and not lines[1].valid then
    H.forget_lines(unit)
    lines = H.lines_of(belt, unit)
  end
  return lines
end

local function bind(b, key)
  local unit = floor((key - 1) / LANE_KEYS)
  local lines = lines_of(b.belts[unit][1], unit)
  local line = lines[key - unit * LANE_KEYS]
  local f = H.fns(lines, key - unit * LANE_KEYS)
  fn[key] = f and f[3] or line.get_detailed_contents
  count_fn[key] = f and f[1] or line.get_item_count
  return fn[key]
end

---------------------------------------------------------------------------------------------
-- Where a lane's items go on into, from the belts' records (rec[15]: the belt each exit lane leads to).

local function near(ax, ay, bx, by)
  return math.abs(ax - bx) <= 0.016 and math.abs(ay - by) <= 0.016
end

-- By the lines' ends: the lane of belt `v` that starts at this one's end, else the one it runs into from the side.
local function next_by_ends(rec, unit, i, to, v)
  local a, c = rec[1], to[1]
  if not (a.valid and c.valid) then
    return 0
  end
  local ga = H.geom_of(a, unit, i, lines_of(a, unit)[i])
  local pa, pc = a.position, c.position
  local ex, ey = pa.x + ga.dx0, pa.y + ga.dy0
  local lines = lines_of(c, v)
  spent = spent + C_ENDS * (1 + #lines)
  local best, best_d = 0, 0.55
  for j = 1, #lines do
    local g = H.geom_of(c, v, j, lines[j])
    local sx, sy = pc.x + g.dx1, pc.y + g.dy1
    if near(ex, ey, sx, sy) then
      return v * LANE_KEYS + j
    end
    if g.kind <= 3 then
      local vx, vy = pc.x + g.dx0 - sx, pc.y + g.dy0 - sy
      local n2 = vx * vx + vy * vy
      local u = n2 > 0 and ((ex - sx) * vx + (ey - sy) * vy) / n2 or 0
      if u > 0.05 and u < 0.95 then
        local d = math.sqrt((ex - sx - vx * u) ^ 2 + (ey - sy - vy * u) ^ 2)
        if d < best_d then
          best, best_d = v * LANE_KEYS + j, d
        end
      end
    end
  end
  return best
end

-- The lane that lane `key` leads into, 0 for none (a splitter's input, the end of a line, a belt not loaded).
local function next_lane(b, key)
  local unit = floor((key - 1) / LANE_KEYS)
  local i = key - unit * LANE_KEYS
  local rec = b.belts[unit]
  local per = rec and rec[15]
  spent = spent + C_NEXT
  if not per then
    return 0
  end
  local t = rec[14]
  local v = per[i]
  if t == "underground-belt" then
    if per[1] == nil then  -- (an entrance: its visible lines into its hidden ones, those into the exit's visible ones)
      if i <= 2 then
        return key + 2
      end
      return v and v ~= 0 and b.belts[v] and v * LANE_KEYS + i - 2 or 0
    elseif i > 2 then
      return 0
    end
  end
  local to = v and v ~= 0 and v ~= unit and b.belts[v]
  if not to then
    return 0
  end
  if i <= 2 and (t == "transport-belt" or t == "underground-belt") then
    local tt = to[14]
    local entrance = tt == "underground-belt" and to[15] and to[15][1] == nil
    if (tt == "transport-belt" or entrance) and rec[25] == to[25]
        or tt == "transport-belt" and to[26] and to[26] ~= "straight" then
      return v * LANE_KEYS + i
    end
  end
  local nk = next_by_ends(rec, unit, i, to, v)
  if nk == 0 and t == "linked-belt" and to[14] == "linked-belt" then
    nk = v * LANE_KEYS + i
  end
  return nk
end
M.next_lane = next_lane  -- (tests)

---------------------------------------------------------------------------------------------
-- Whose belts.

-- Whether loaded belt `rec` may be read and told to this client: its own force's and neutral ones only, in sight or not;
-- any other force's are Belt v2's, which leaves out what this force can't see (map_teams.lua). This is the only place that
-- asks. To let other teams' belts in while in sight, the last line's answer for any other force would be
-- `teams.on() and not teams.hides(entity)`: without `loose`, as the set is in storage, and with on(), as hides() is
-- always false while team sight is off, which would let every team's belts in.
-- (Its filter(), made afresh each tick and never stored, is for check_step's loop.)
-- (A belt that is gone is not this test's matter: it can't be read, and leaves as removed.)
local function may_play(b, rec)
  local belt = rec[1]
  if not belt.valid then
    return true
  end
  local i = belt.force_index
  return i == b.pb.own or i == b.pb.neutral
end

-- The client's force, from its character; without one (dead) the last known, and before any only neutral belts. True when
-- it is another than before.
local function own_force(pb)
  local c = storage.f3d.puppet
  if c and c.valid then
    local i = c.force_index
    if pb.own and i ~= pb.own then
      return true
    elseif not pb.own then
      pb.own, pb.again = i, true
    end
  end
  return false
end

---------------------------------------------------------------------------------------------
-- The set of lanes.

local function new_state(e, now)
  -- belts: unit -> its lanes; ul / ui: the belts as a dense list and each one's place in it; stamp: the last pass that
  -- kept it. ph: lane -> phase; pos: its place in the phase's lists: keys, last (its last reading's bytes), more
  -- (changed at that reading), off (which reading of REFRESH is its refresh). load: lanes a phase has, was promised
  -- (pre: lane -> promised phase) or has still to tell gone; most: what it may have. dq / gone: lanes that left, still
  -- to be told. info / info0: items told. note / ni: belts loaded or dropped, and the first not looked at. own /
  -- neutral: the forces whose belts may be in; ck, cn, ct: check_step's place in ul, belts a tick, next round. held: a
  -- belt that may not be in was passed over. scan: the pass running (change_set); sw: sweep_step's place in ul, 0 done;
  -- q / qi: belts to join, pend: they as a set; q1: belts built, to join.
  local pb = { v = VERSION, e = e, n = 0, belts = {}, ul = {}, ui = {}, stamp = {}, ph = {}, pos = {}, keys = {}, last = {}, more = {},
    off = {}, rr = {}, load = {}, pre = {}, dq = {}, gone = {}, info = {}, info0 = {}, info_t = now, qn = {}, note = {}, ni = 1,
    neutral = game.forces.neutral.index, ck = 0, cn = 0, ct = now, held_t = now,
    pass = 0, next_t = now, pend = {}, q1 = {}, q = {}, qi = 1, sw = 0, most = 1, again = true }
  for p = 1, e do
    pb.keys[p], pb.last[p], pb.more[p], pb.off[p], pb.dq[p] = {}, {}, {}, {}, {}
    pb.rr[p], pb.load[p] = 0, 0
  end
  return pb
end

local path, on_path = {}, {}
-- The phase lane `key` joins with (0 .. e - 1). The walk down the line promises the same phase to the lanes on it that
-- are still to join, so each lane is walked once; one it didn't get to takes its phase from its neighbour when it joins.
local function phase_for(b, pb, key)
  local ph, pre, gone, load, most = pb.ph, pb.pre, pb.gone, pb.load, pb.most
  local found = pre[key]
  if found then
    return found
  end
  found = gone[key]
  if found then
    -- (Back before its leaving was told out: it carries on as it was, in the place it still has.)
    local list = pb.dq[found + 1]
    for j = 1, #list, 2 do
      if list[j] == key then
        table.remove(list, j)
        table.remove(list, j)
        spent = spent + floor(j / 8)
        break
      end
    end
    gone[key] = nil
    return found
  end
  if next(on_path) then
    on_path = {}  -- (a join that failed left them)
  end
  local n, k = 0, key
  local own = floor((key - 1) / LANE_KEYS)
  while k ~= 0 and n < WALK and (n == 0 or spent < WORK) do
    local u = floor((k - 1) / LANE_KEYS)
    local joins = u == own or pb.pend[u]
    local f = ph[k] or pre[k] or joins and gone[k]
    if f then
      if load[f + 1] < most then
        found = f
      end
      break
    end
    if on_path[k] or not joins then
      break
    end
    n = n + 1
    path[n], on_path[k] = k, true
    k = next_lane(b, k)
  end
  for j = 1, n do
    if found or spent >= WORK then
      break
    end
    local y = path[j]
    local rec = b.belts[floor((y - 1) / LANE_KEYS)]
    local feeds = rec and rec[8]
    for m = 1, feeds and #feeds or 0 do
      spent = spent + C_FEED
      for x = feeds[m] * LANE_KEYS + 1, feeds[m] * LANE_KEYS + LANE_KEYS do
        local f = ph[x] or pre[x]
        if f and not found and load[f + 1] < most and next_lane(b, x) == y then
          found = f
        end
      end
    end
  end
  if not found then
    found = 0
    for p = 1, pb.e - 1 do
      if load[p + 1] < load[found + 1] then
        found = p
      end
    end
  end
  local room = max(1, most - load[found + 1])
  for j = 1, n do
    if j <= room then
      pre[path[j]] = found
    end
    on_path[path[j]] = nil
  end
  load[found + 1] = load[found + 1] + min(n, room)
  return found
end

local function add_lane(b, pb, key)
  spent = spent + C_LANE
  local p = phase_for(b, pb, key)
  pb.pre[key] = nil
  local q = p + 1
  local j = #pb.keys[q] + 1
  pb.keys[q][j], pb.last[q][j], pb.more[q][j], pb.off[q][j] = key, false, false, pb.rr[q]
  pb.rr[q] = (pb.rr[q] + 1) % REFRESH
  pb.ph[key], pb.pos[key] = p, j
  pb.n = pb.n + 1
end

local function remove_lane(pb, key)
  local p = pb.ph[key]
  if not p then
    return
  end
  local q, j = p + 1, pb.pos[key]
  local keys, last, more, off = pb.keys[q], pb.last[q], pb.more[q], pb.off[q]
  local n = #keys
  if j < n then
    keys[j], last[j], more[j], off[j] = keys[n], last[n], more[n], off[n]
    pb.pos[keys[j]] = j
  end
  keys[n], last[n], more[n], off[n] = nil, nil, nil, nil
  pb.ph[key], pb.pos[key] = nil, nil
  pb.n = pb.n - 1
  spent = spent + C_LEAVE
  fn[key], count_fn[key] = nil, nil
  local dq = pb.dq[q]
  dq[#dq + 1], dq[#dq + 2] = key, 2
  pb.gone[key] = p
end

local function forget_lines(unit)
  local base = unit * LANE_KEYS
  for i = 1, LANE_KEYS do
    fn[base + i], count_fn[base + i] = nil, nil
  end
end

local function leave_belt(pb, unit)
  local n = pb.belts[unit]
  if not n then
    return
  end
  for i = 1, n do
    remove_lane(pb, unit * LANE_KEYS + i)
  end
  local ul, ui = pb.ul, pb.ui
  local j, m = ui[unit], #ul
  if j < m then
    ul[j] = ul[m]
    ui[ul[j]] = j
  end
  ul[m], ui[unit], pb.belts[unit], pb.stamp[unit] = nil, nil, nil, nil
  count("pb_left")
end

local function count_lines(rec, unit)
  local belt = rec[1]
  if not belt.valid then
    return 0
  end
  local lines = lines_of(belt, unit)
  for i = 1, #lines do
    if H.line_len(lines, i) > LINE_MAX then
      return 0
    end
  end
  return #lines
end

-- How many lanes a loaded belt has, 0 when it can't be read here.
local function lanes_of(rec, unit)
  local ok, n = pcall(count_lines, rec, unit)
  return ok and n or 0
end

local function join_lanes(b, pb, unit, n)
  for i = 1, n do
    add_lane(b, pb, unit * LANE_KEYS + i)
  end
end

-- (Whether there was room.)
local function join_belt(b, pb, unit, cap)
  spent = spent + C_JOIN
  pb.pend[unit] = nil
  local rec = b.belts[unit]
  if not rec then
    return true
  end
  if pb.belts[unit] then
    if not pb.scan then
      pb.stamp[unit] = pb.pass
    end
    return true
  end
  if not may_play(b, rec) then
    pb.held = true
    return true
  end
  local n = lanes_of(rec, unit)
  if n == 0 then
    return true
  end
  if pb.n + n > cap then
    return false
  end
  -- (Of the pass before while one runs: that one says itself whether it stays.)
  pb.belts[unit], pb.stamp[unit] = n, pb.scan and pb.pass - 1 or pb.pass
  pb.ul[#pb.ul + 1] = unit
  pb.ui[unit] = #pb.ul
  if not pcall(join_lanes, b, pb, unit, n) then
    leave_belt(pb, unit)
    count("pb_errors")
    return true
  end
  count("pb_joined")
  return true
end

---------------------------------------------------------------------------------------------
-- Choosing.

-- Ring d: the tiles whose max(|dx| / ASPECT, |dy|) rounds up to d. Its run `s`: the first tile, the step to the next (of
-- a tile key, belt_sim.lua tile_key) and how many; nil past the last. The rows above and below, then the columns beside.
local TILE_X = 4194304
local function ring_run(d, s)
  if d == 0 then
    if s == 1 then
      return 0, 1, 1
    end
    return nil
  end
  local w = floor(ASPECT * d)
  if s <= 2 then
    return -w * TILE_X + (s == 1 and -d or d), TILE_X, 2 * w + 1
  end
  local dx = w - floor((s - 3) / 2)
  if dx <= floor(ASPECT * (d - 1)) then
    return nil
  end
  return (s % 2 == 1 and -dx or dx) * TILE_X - d + 1, 1, 2 * d - 1
end

local function ring_at(dx, dy)
  return max(ceil(math.abs(dx) / ASPECT - 1e-9), math.abs(dy))
end

local function view_ring()
  local vr = tonumber(storage.f3d.focus.vr) or VIEW_MAX
  return ceil(min(vr, VIEW_MAX) / ASPECT)
end

-- The pass is over: those chosen join from now on, those not stamped leave.
local function end_scan(pb, sc)
  pb.edge = sc.full and max(0, min(sc.d - KEEP, sc.R)) or sc.R
  pb.q, pb.qi, pb.pend, pb.pre = sc.q, 1, sc.pend, {}
  for _, u in ipairs(pb.q1) do
    pb.pend[u] = true
  end
  for p = 1, pb.e do
    pb.load[p] = #pb.keys[p] + #pb.dq[p] / 2
  end
  pb.scan, pb.sw = nil, #pb.ul
end

-- Rings outwards. A belt in the set counts when its ring is seen; a new one waits in sc.f (unit, ring, lanes) until the
-- rings KEEP further out are done, which is when it is its turn. Over at the cap, or at the view's edge.
local function scan_step(b, pb)
  local sc = pb.scan
  local at, belts, base, f = b.at or {}, pb.belts, sc.base, sc.f
  while spent < WORK do
    local d = sc.d
    local from, step, n = ring_run(d, sc.s)
    if sc.full then
      return end_scan(pb, sc)
    elseif from then
      from = from + base
      local i = sc.i
      local to = min(n, i + WORK - spent)
      spent = spent + to - i
      for j = i, to - 1 do
        local u = at[from + step * j]
        if u then
          local m = belts[u]
          if m then
            spent = spent + C_IN
            if sc.total + m > sc.cap then
              sc.full = true
              break
            end
            sc.total = sc.total + m
            pb.stamp[u] = pb.pass
          elseif d <= sc.R then
            spent = spent + C_NEW
            local rec = b.belts[u]
            if rec and not may_play(b, rec) then
              pb.held, rec = true, nil
            end
            m = rec and (rec[14] == "transport-belt" and 2 or lanes_of(rec, u)) or 0
            if m > 0 then
              local k = #f
              f[k + 1], f[k + 2], f[k + 3] = u, d, m
            end
          end
          if spent >= WORK then
            to = j + 1
            break
          end
        end
      end
      if to >= n then
        sc.s, sc.i = sc.s + 1, 0
      else
        sc.i = to
      end
    else
      local k = sc.fi
      while f[k] and f[k + 1] <= d - KEEP and not sc.full and spent < WORK do
        local u, m = f[k], f[k + 2]
        spent = spent + C_IN
        if sc.total + m > sc.cap then
          sc.full = true
        else
          sc.total = sc.total + m
          if belts[u] then
            pb.stamp[u] = pb.pass
          else
            sc.q[#sc.q + 1] = u
            sc.pend[u] = true
          end
          k = k + 3
        end
      end
      sc.fi = k
      if not sc.full and not (f[k] and f[k + 1] <= d - KEEP) then
        if d >= sc.R + KEEP then
          return end_scan(pb, sc)
        end
        sc.d, sc.s, sc.i = d + 1, 1, 0
      end
    end
  end
end

-- After a pass, the belts it didn't keep leave. From the list's end down, as check_step.
local function sweep_step(pb)
  local ul = pb.ul
  local j = min(pb.sw, #ul)
  while j > 0 and spent < WORK_SET do
    local u = ul[j]
    spent = spent + C_SWEEP
    if pb.stamp[u] ~= pb.pass and not pb.pend[u] then
      leave_belt(pb, u)
    end
    j = j - 1
  end
  pb.sw = j
end

-- (belt_sim_read.lua, load_belt and drop_belt.) A belt was loaded, loaded again or dropped.
function M.note(b, unit)
  local pb = b.pb
  forget_lines(unit)
  if not pb.belts[unit] then
    if not b.belts[unit] then
      return
    elseif pb.again or #pb.note - pb.ni >= NOTES then
      pb.again = true
      return
    end
  end
  pb.note[#pb.note + 1] = unit
end

local function take_notes(b, pb, fx, fy, R)
  local l, j = pb.note, pb.ni
  if not l[j] then
    return
  end
  while l[j] and spent < WORK_SET do
    local unit = l[j]
    j = j + 1
    spent = spent + C_NOTE
    local rec = b.belts[unit]
    local n = pb.belts[unit]
    if n then
      local now_n = rec and may_play(b, rec) and lanes_of(rec, unit) or 0
      if now_n ~= n then
        leave_belt(pb, unit)
        pb.again = pb.again or now_n > 0
      end
    elseif rec and not may_play(b, rec) then
      pb.held = true
    elseif rec and not pb.pend[unit] then
      local d = ring_at(floor(rec[2]) - fx, floor(rec[3]) - fy)
      if pb.scan or not pb.edge then
        pb.again = pb.again or d <= R
      elseif d <= pb.edge then
        pb.q1[#pb.q1 + 1] = unit
        pb.pend[unit] = true
      end
    end
  end
  if l[j] then
    pb.ni = j
  else
    pb.note, pb.ni = {}, 1
  end
end

-- The belts in the set asked again whether they may be, all of them every CHECK_EVERY ticks, a share a tick; one that
-- may not leaves at once. From the list's end down: leave_belt fills a hole with the last one, which was asked already.
local function check_step(b, pb, now)
  local ul = pb.ul
  if now >= pb.ct then
    pb.ck, pb.cn, pb.ct = #ul, ceil(#ul / CHECK_EVERY), now + CHECK_EVERY
  end
  local j = min(pb.ck, #ul)
  local to = max(1, j - pb.cn + 1)
  spent = spent + min(WORK_SET / 2, C_CHECK * max(0, j - to + 1))
  while j >= to do
    local unit = ul[j]
    local rec = b.belts[unit]
    if not rec then
      leave_belt(pb, unit)
    elseif not may_play(b, rec) then
      leave_belt(pb, unit)
      pb.held = true
    end
    j = j - 1
  end
  pb.ck = j
end

local function change_set(b, pb, now, cap)
  spent = 0
  local f = storage.f3d.focus
  local fx, fy = floor(f.x), floor(f.y)
  local R = view_ring()
  pb.most = max(1, floor(PHASE_SHARE * cap / pb.e))
  check_step(b, pb, now)
  take_notes(b, pb, fx, fy, R)
  if pb.sw > 0 then
    sweep_step(pb)
  end
  local left = JOIN_BELTS
  local q1 = pb.q1
  if #q1 > 0 then
    local rest = {}
    for j = 1, #q1 do
      if left > 0 and spent < WORK_SET then
        left = left - 1
        if not join_belt(b, pb, q1[j], cap) then
          pb.again = true
        end
      else
        rest[#rest + 1] = q1[j]
      end
    end
    pb.q1 = rest
  end
  while left > 0 and spent < WORK_SET and pb.q[pb.qi] do
    if not join_belt(b, pb, pb.q[pb.qi], cap) then
      if pb.sw > 0 then
        pb.pend[pb.q[pb.qi]] = true
        break  -- (room is still being made)
      end
      pb.again = true
    end
    pb.qi = pb.qi + 1
    left = left - 1
  end
  if not pb.scan and pb.sw == 0 and now >= pb.next_t
      and (pb.again or pb.held and now >= pb.held_t or fx ~= pb.fx or fy ~= pb.fy or R ~= pb.R or cap ~= pb.cap) then
    -- (`held`: such a belt may be let in without any event, so it is looked at again, every HELD_EVERY ticks.)
    pb.held_t = now + HELD_EVERY
    pb.again, pb.held, pb.next_t, pb.pass = nil, nil, now + CHOOSE_EVERY, pb.pass + 1
    pb.fx, pb.fy, pb.R, pb.cap = fx, fy, R, cap
    pb.scan = { base = H.tile_key(fx, fy), R = R, cap = cap, d = 0, s = 1, i = 0, total = 0, f = {}, fi = 1, q = {}, pend = {} }
  end
  if pb.scan then
    scan_step(b, pb)
  end
  M.work = spent
end

---------------------------------------------------------------------------------------------
-- Reading.

local vals = {}
local out, out_n, out_b = {}, 0, 0  -- the lanes listed this tick, their bytes
local told, told_n = {}, 0      -- the items told this tick: uid, item id, stack
local got = nil                 -- this tick's readings by lane key, for Belt v2 (H.share_open)
local at_j = 0                  -- the lane being read (after an error)

local function stack_quality(st)
  return st.quality.name
end

local function read_item(pb, it, id)
  local st = it.stack
  local name = st.name
  local v = min(registry.item_id(name), 65535) * 16 + max(1, min(4, st.count))
  if spoilage.spoils(name) then
    v = v + 8
  end
  local ok, q = pcall(stack_quality, st)
  pb.qn[id] = ok and q ~= "normal" and q or nil
  return v
end

-- The items of a lane listed: told when new, at their next reading, all of them on the lane's refresh, and each on its
-- own turn of REFRESH too, as one that moves may miss the refreshes of all the lanes it passes.
local function tell_items(pb, c, n, key, refresh, turn)
  local info, info0 = pb.info, pb.info0
  local again = false
  if refresh then
    -- (The kinds are kept; one call tells whether a stack on the lane changed its size.)
    local sum = 0
    for i = 1, n do
      local id = vals[2 * i + 1]
      local v = info[id] or info0[id]
      sum = sum + (v and v % 8 or 0)
    end
    again = sum ~= count_fn[key]()
  end
  local m = told_n
  for i = 1, n do
    local id = vals[2 * i + 1]
    local v = info[id]
    if not v then
      v = info0[id]
      if v then
        info[id] = v
      end
    end
    local tell = refresh or (turn + id) % REFRESH == 0
    if not v then
      v = read_item(pb, c[i], id)
      info[id] = v + PEND
      tell = true
    else
      local first = v >= PEND
      if first then
        v = v - PEND
        tell = true
      end
      if tell then
        if again or v % 16 >= 8 then
          v = read_item(pb, c[i], id)
        end
        info[id] = v
      end
    end
    if tell then
      told[m + 1], told[m + 2], told[m + 3] = id, floor(v / 16), v % 8
      m = m + 3
    end
  end
  told_n = m
end

local function read_lanes(b, pb, q, from, turn)
  local keys, last, more, off = pb.keys[q], pb.last[q], pb.more[q], pb.off[q]
  for j = from, #keys do
    at_j = j
    local key = keys[j]
    local c = (fn[key] or bind(b, key))()
    got[key] = c
    local n = #c
    vals[1], vals[2] = key, n
    local k = 2
    for i = 1, n do
      local it = c[i]
      vals[k + 1], vals[k + 2] = it.unique_id % W32, floor(it.position * 256 + 0.5)
      k = k + 2
    end
    local p = pack(fmts[n], unpack(vals, 1, k))
    local refresh = off[j] == turn
    local list = refresh
    if p ~= last[j] then
      last[j], more[j], list = p, true, true
    elseif more[j] then
      more[j], list = false, true
    end
    if list then
      out_n = out_n + 1
      out[out_n] = p
      out_b = out_b + #p
      if n > 0 then
        tell_items(pb, c, n, key, refresh, turn)
      end
    end
  end
end

-- A lane that can't be read stops the loop: its belt's lines are looked up once more, as a peer that has just joined has
-- them, then the belt, gone without an event,
-- leaves; the others are read all the same.
local function read_all(b, pb, q, turn)
  local from, tried, bad = 1, 0, nil
  while true do
    if pcall(read_lanes, b, pb, q, from, turn) then
      break
    end
    local key = pb.keys[q][at_j]
    local unit = floor((key - 1) / LANE_KEYS)
    forget_lines(unit)
    H.forget_lines(unit)
    if tried == at_j or not b.belts[unit] then
      bad = bad or {}
      bad[#bad + 1] = unit
      from = at_j + 1
    else
      from, tried = at_j, at_j
    end
  end
  if bad then
    for _, unit in ipairs(bad) do
      local rec = b.belts[unit]
      if rec and rec[1].valid and pb.belts[unit] then
        count("pb_errors")
      end
      leave_belt(pb, unit)
    end
  end
end

---------------------------------------------------------------------------------------------
-- Sending.

local buf = {}

local function qualities(pb, i0, i1)
  local qn = pb and pb.qn
  if not qn or next(qn) == nil then
    return nil
  end
  local t = nil
  for i = i0, i1 do
    local id = told[3 * i - 2]
    local q = qn[id]
    if q then
      t = t or {}
      t[#t + 1] = id
      t[#t + 1] = transport.json_string(q)
    end
  end
  return t and "[" .. concat(t, ",") .. "]" or nil
end

-- One part: items i0..i1 of `told`, lanes l0..l1 of `out`, the lanes gone.
local function send_part(e, on, part, parts, qu, i0, i1, l0, l1, gone)
  local ng = gone and #gone or 0
  if transport.binary(11) then
    qu = qu or ""
    buf[1] = pack("<I4BBBBI4I4I4", game.tick, e, on, part, parts, i1 - i0 + 1, l1 - l0 + 1, ng)
    local n = 1
    for i = i0, i1, 50 do
      local j = min(i + 49, i1)
      n = n + 1
      buf[n] = pack(item_fmts[j - i + 1], unpack(told, 3 * i - 2, 3 * j))
    end
    for i = 1, ng do
      n = n + 1
      buf[n] = pack("<I6", gone[i])
    end
    for i = l0, l1 do
      n = n + 1
      buf[n] = out[i]
    end
    buf[n + 1] = qu
    local body = concat(buf, "", 1, n + 1)
    for i = 1, n + 1 do
      buf[i] = nil
    end
    transport.send_frame(transport.KIND_PB, "pb", body)
    return #body
  end
  local l = {}
  for i = l0, l1 do
    local s = out[i]
    local v = { string.unpack(fmts[s:byte(7)], s) }
    l[#l + 1] = concat(v, ",", 1, 2 + 2 * s:byte(7))
  end
  local text = concat({ ',"e":', e, ',"on":', on, ',"part":', part, ',"parts":', parts, ',"n":[', concat(told, ",", 3 * i0 - 2, 3 * i1),
    '],"l":[', concat(l, ","), '],"d":[', gone and concat(gone, ",") or "", "]", qu and ',"qu":' .. qu or "" })
  transport.send_text("pb", text)
  return #text
end

local function send(pb, e, on, gone)
  local items = told_n / 3
  local limit = transport.binary(11) and PART_BYTES.bin or PART_BYTES.json
  local qual = pb and next(pb.qn) ~= nil
  local a_item = qual and 47 or 7
  local bytes = HEAD_BYTES + items * a_item + (gone and #gone or 0) * 6 + out_b
  local sent = 0
  if bytes <= limit then
    sent = send_part(e, on, 1, 1, qualities(pb, 1, items), 1, items, 1, out_n, gone)
  else
    -- (Items first, then lanes; what left goes in the first part.)
    local cuts = {}
    local size, i, l = HEAD_BYTES + (gone and #gone or 0) * 6, 0, 0
    local c = { 1, 0, 1, 0 }
    while i < items or l < out_n do
      local s = i < items and a_item or #out[l + 1]
      if size + s > limit and size > HEAD_BYTES then
        c[2], c[4] = i, l
        cuts[#cuts + 1] = c
        c = { i + 1, 0, l + 1, 0 }
        size = HEAD_BYTES
      end
      size = size + s
      if i < items then
        i = i + 1
      else
        l = l + 1
      end
    end
    c[2], c[4] = i, l
    cuts[#cuts + 1] = c
    for p, x in ipairs(cuts) do
      sent = sent + send_part(e, on, p, #cuts, qualities(pb, x[1], x[2]), x[1], x[2], x[3], x[4], p == 1 and gone or nil)
    end
  end
  count("pb_msgs")
  count("pb_bytes", sent)
end

---------------------------------------------------------------------------------------------

-- Not playing back: a client that was, and still listens, is told on STOP_TICKS ticks.
local function stopped(s, c)
  if s.pb_live then
    s.pb_live = nil
    s.pb_stop = STOP_TICKS
    count("pb_stops")
  end
  if s.pb_stop then
    if not (c and c.pb) then
      s.pb_stop = nil
      return
    end
    out_n, out_b, told_n = 0, 0, 0
    send(nil, every(), 0, nil)
    s.pb_stop = s.pb_stop > 1 and s.pb_stop - 1 or nil
  end
end

-- Every tick (belt_sim.lua M.tick) for the client served, while the switch is on or a stop is still to be told.
-- `b`: its bs, nil when it gets no belts at all.
function M.tick(b)
  local s = storage.f3d
  local c = s.client
  local now = game.tick
  local run = b ~= nil and O.playback == true and c ~= nil and c.pb == true and s.focus ~= nil
  local cap = 0
  if run then
    cap = lane_cap(level_now(s, now))
    run = cap > 0
  else
    s.pb_level, s.pb_hold = nil, nil
  end
  local pb = b and b.pb
  local e = every()
  if not run or (pb and (pb.e ~= e or pb.v ~= VERSION)) then
    if b then
      b.pb = nil
    end
    return stopped(s, c)
  end
  if not pb then
    -- (bs made anew under a running playback, another surface, or a client that joined: stopped first.)
    if s.pb_live or s.pb_stop then
      return stopped(s, c)
    end
    pb = new_state(e, now)
    b.pb = pb
    fn, count_fn = {}, {}
  end
  if own_force(pb) then
    -- (Another team's now: nothing of the old one's is read from this tick on. Stopped, and all of it chosen anew.)
    b.pb = nil
    return stopped(s, c)
  end
  if now - pb.info_t >= TOLD_TICKS then
    pb.info0, pb.info, pb.info_t = pb.info, {}, now
    for id in pairs(pb.qn) do
      if not pb.info0[id] then
        pb.qn[id] = nil
      end
    end
  end
  local timed = profile.active
  local t = timed and profile.start()
  change_set(b, pb, now, cap)
  if t then
    profile.stop("bs.play.set", t)
  end
  t = timed and profile.start()
  local q = now % e + 1
  out_n, out_b, told_n = 0, 0, 0
  got = H.share_open(now)
  local n = #pb.keys[q]
  read_all(b, pb, q, floor(now / e) % REFRESH)
  local gone, dq = nil, pb.dq[q]
  if #dq > 0 then
    gone = {}
    local rest = {}
    for j = 1, #dq, 2 do
      gone[#gone + 1] = dq[j]
      if dq[j + 1] > 1 then
        rest[#rest + 1], rest[#rest + 2] = dq[j], dq[j + 1] - 1
      else
        pb.gone[dq[j]] = nil
        pb.load[q] = pb.load[q] - 1
      end
    end
    pb.dq[q] = rest
  end
  if t then
    profile.stop("bs.play.read", t)
  end
  t = timed and profile.start()
  B.counts.pb_lanes = pb.n
  count("pb_read", n)
  count("pb_listed", out_n)
  count("pb_told", told_n / 3)
  s.pb_live = true
  send(pb, e, 1, gone)
  for i = 1, out_n do
    out[i] = nil
  end
  if t then
    profile.stop("bs.play.send", t)
  end
end

return M
