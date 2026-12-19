-- Lane groups for belt_sim.lua (`/f3d-bs grp`, off by default; lane-group verification T1, docs/PROTOCOL.md `bs` lg).
--
-- A group is a maximal chain of loaded lanes each with exactly one feeder into it and one lane it goes on into,
-- the bridge's twin of the client's simulation lines (BeltSimNative::_joinable): cut where a lane is a splitter's
-- or loader's (kinds 5-8: only belts and undergrounds, kinds 1-4, are grouped), where the belt's speed changes,
-- where a lane has a side-load into it or more than one lane feeding it, where a lane leads out of what is sent
-- (its next belt not loaded: lane_out), at actor and circuit belts (bs.wset: inserters' and drills' belts, belts
-- with a control behaviour; their lanes are in no group), and softly every 256 lanes (the pieces flagged). A loop
-- is cut at its lowest lane key, which is its front. A group's id is its front lane key; its lanes go front
-- (where items leave) to back.
--
-- What it goes by, all in storage.f3d.bs.grp (per client, as the rest of bs) and changed only from on_tick
-- (belt_sim.tick) and the reads it makes: each lane's kind, speed and ends (read with its meta, read_lane), the
-- lane it goes on into (the belt's record: rec[15], an underground's next_of), the belts feeding it (rec[8]).
-- A lane read with its meta, or dropped, works out its edges again; the groups round any edge changed dissolve
-- and form again. What is sent (`lg`, with the lanes' lm) is the payload's (module-local): a peer without one
-- sends less, never stores otherwise.

local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")

local floor = math.floor
local O = options.O

local M = {}
local H

local LANE_KEYS = 8
-- Lanes a group holds at most: past it the chain is cut softly (flags 2 front / 4 back), the line in the client not.
M.SOFT = 256
-- Lanes whose ends are read a tick when the switch comes on with lanes loaded (each costs a few game calls).
M.FILL_PER_TICK = 512
M.FLAG_LOOP, M.FLAG_SOFT_FRONT, M.FLAG_SOFT_BACK = 1, 2, 4

-- Whether groups are worked out: bs.grp is there (begin makes it for the switch on and a client that reads `lg`:
-- its hello's `lg`, and a binary one of wire version 6 or later; else drops it). Storage alone decides, so every
-- peer keeps the same, events between ticks included.

local function unit_of(key)
  return floor((key - 1) / LANE_KEYS)
end

local function fixed(v)
  return floor(v * 256 + 0.5)
end

local function sorted_keys(set)
  local list = {}
  for k in pairs(set) do
    list[#list + 1] = k
  end
  table.sort(list)
  return list
end

local function new_state(b)
  -- ln: lane key -> {kind, step, exit x, exit y, entry x, entry y, next_of (0: by geometry), length}
  -- nx / si: the lane it goes on into straight / side-loads into (0 none); fd / sd: who feeds a lane so / from the
  -- side ({key = true}); gid: lane -> group; mem: group -> its keys front first; fl: group -> flags.
  -- ed: lanes whose edges are worked out again; dirty: lanes whose group forms again; fill: loaded lanes not read
  -- yet (the switch came on), fill_at the next of them.
  local g = { ln = {}, nx = {}, si = {}, fd = {}, sd = {}, gid = {}, mem = {}, fl = {}, ed = {}, dirty = {},
    sent = {}, pend_sent = {},
    fill = sorted_keys(b.lanes), fill_at = 1, n_groups = 0, n_lanes = 0 }
  return g
end

-- Called at the start of every belt_sim tick.
function M.begin(b)
  local c = storage.f3d.client
  local on = O.grp and c ~= nil and c.lg == true and (not transport.binary(1) or transport.binary(6))
  if not on then
    if b.grp then
      for _, id in ipairs(sorted_keys(b.grp.mem)) do
        local list = b.grp.mem[id]
        if list then
          for _, k in ipairs(list) do
            if b.grp.gid[k] == id then
              b.grp.gid[k] = nil
            end
          end
          if H.cert then
            H.cert.group_dissolved(b, b.grp, id)
          end
          H.group_sum.dissolved(b.grp, id)
        end
      end
      b.grp = nil
    end
    return
  end
  if not b.grp then
    b.grp = new_state(b)
  end
end

local function mark(g, key)
  if key and key ~= 0 then
    g.dirty[key] = true
  end
end

-- Lane `key`'s kind, speed and ends from the game (belt, its line i).
local function read_ends(g, belt, unit, i, line)
  local key = unit * LANE_KEYS + i
  local step = floor(belt.prototype.belt_speed * 256 + 0.5)
  local kind, len, p0x, p0y, p1x, p1y
  if O.geom_cache and H.geom_of then
    local gm = H.geom_of(belt, unit, i, line)
    local bp = belt.position
    kind, len = gm.kind, gm.len
    p0x, p0y, p1x, p1y = fixed(bp.x + gm.dx0), fixed(bp.y + gm.dy0), fixed(bp.x + gm.dx1), fixed(bp.y + gm.dy1)
  else
    kind = H.kind_of(belt, i)
    len = line.line_length
    local p0 = line.get_line_item_position(0)
    local p1 = line.get_line_item_position(len)
    p0x, p0y, p1x, p1y = fixed(p0.x), fixed(p0.y), fixed(p1.x), fixed(p1.y)
  end
  g.ln[key] = { kind, step, p0x, p0y, p1x, p1y, H.next_of(belt, unit, i, kind), fixed(len) }
  g.ed[key] = true
end

-- The lanes of the belts feeding `unit` (and those fed by its lanes, straight or from the side) work out their
-- edges again: what they go on into may be one of its lanes, or have changed.
local function touch_round(b, g, unit)
  local rec = b.belts[unit]
  if rec and rec[8] then
    for _, u in ipairs(rec[8]) do
      for j = 1, LANE_KEYS do
        local k = u * LANE_KEYS + j
        if g.ln[k] then
          g.ed[k] = true
        end
      end
    end
  end
end

-- (read_lane, a read with its meta) The lane's ends again, its edges and those round it worked out at the step.
function M.meta(b, belt, unit, i, line)
  local g = b.grp
  if not g then
    return
  end
  read_ends(g, belt, unit, i, line)
  local key = unit * LANE_KEYS + i
  for k in pairs(g.fd[key] or {}) do
    g.ed[k] = true
  end
  for k in pairs(g.sd[key] or {}) do
    g.ed[k] = true
  end
  touch_round(b, g, unit)
end

-- (read_lane) The lane's meta goes in this payload: its group goes with it.
function M.sent(p, key)
  local t = p.lgk
  if not t then
    t = {}
    p.lgk = t
  end
  t[key] = true
end

local function dissolve(b, g, id, queue, inq)
  local list = g.mem[id]
  if not list then
    return
  end
  for _, k in ipairs(list) do
    if g.gid[k] == id then
      g.gid[k] = nil
    end
    if queue and not inq[k] then
      inq[k] = true
      queue[#queue + 1] = k
    end
  end
  if H.cert then
    H.cert.group_dissolved(b, g, id)
  end
  g.mem[id], g.fl[id] = nil, nil
  if g.sent then
    g.sent[id] = nil
  end
  if g.pend_sent then
    g.pend_sent[id] = nil
  end
  H.group_sum.dissolved(g, id)
  g.n_groups = g.n_groups - 1
  g.n_lanes = g.n_lanes - #list
end

local function unlink(g, key)
  local o = g.nx[key]
  if o and o ~= 0 then
    local f = g.fd[o]
    if f then
      f[key] = nil
      if next(f) == nil then
        g.fd[o] = nil
      end
    end
    mark(g, o)
  end
  local s = g.si[key]
  if s and s ~= 0 then
    local f = g.sd[s]
    if f then
      f[key] = nil
      if next(f) == nil then
        g.sd[s] = nil
      end
    end
    mark(g, s)
  end
  g.nx[key], g.si[key] = nil, nil
end

-- (drop_belt) A lane left what is sent.
function M.drop(b, key)
  local g = b.grp
  if not g or not g.ln[key] then
    return
  end
  unlink(g, key)
  for k in pairs(g.fd[key] or {}) do
    g.ed[k] = true
  end
  for k in pairs(g.sd[key] or {}) do
    g.ed[k] = true
  end
  local id = g.gid[key]
  if id then
    for _, k in ipairs(g.mem[id] or {}) do
      mark(g, k)
    end
    dissolve(b, g, id)
  end
  g.ln[key], g.ed[key], g.dirty[key] = nil, nil, nil
end

local function near(ax, ay, bx, by)
  return math.abs(ax - bx) <= 4 and math.abs(ay - by) <= 4
end

-- Where lane `key` goes on into: straight (a lane of the belt it leads into whose entry is at its exit, or an
-- underground's next_of) or from the side (the client's _link: its exit beside another belt's straight lane or an
-- underground's visible one, 0.05-0.95 along it, within 140/256 tile).
local function edge(b, g, key)
  unlink(g, key)
  mark(g, key)
  local a = g.ln[key]
  local unit = unit_of(key)
  local rec = b.belts[unit]
  -- (An underground exit's lines 3-4, unused by the belt, lead nowhere: the client's _ug_back_half.)
  if not a or (a[1] == 8 and rec and rec[14] == "underground-belt") then
    return
  end
  local i = key - unit * LANE_KEYS
  local nk, sk = 0, 0
  if rec then
    if a[7] ~= 0 then
      nk = g.ln[a[7]] and a[7] or 0
    else
      local v = rec[15] and rec[15][i]
      if v and v ~= 0 and v ~= unit and b.belts[v] then
        for j = 1, LANE_KEYS do
          local bk = v * LANE_KEYS + j
          local c = g.ln[bk]
          if c and near(a[3], a[4], c[5], c[6]) then
            nk = bk
          end
        end
        if nk == 0 then
          local best_d, best = 0, 0
          for j = 1, LANE_KEYS do
            local bk = v * LANE_KEYS + j
            local c = g.ln[bk]
            if c and ((c[8] == 256 and c[1] <= 2) or c[1] == 3) then
              local vx, vy = c[3] - c[5], c[4] - c[6]
              local n2 = vx * vx + vy * vy
              if n2 > 0 then
                local u = ((a[3] - c[5]) * vx + (a[4] - c[6]) * vy) / n2
                if u > 0.05 and u < 0.95 then
                  local px, py = c[5] + vx * u, c[6] + vy * u
                  local d = math.sqrt((a[3] - px) ^ 2 + (a[4] - py) ^ 2)
                  if d < 140 and (best == 0 or d < best_d) then
                    best_d, best = d, bk
                  end
                end
              end
            end
          end
          sk = best
        end
      end
    end
  end
  g.nx[key], g.si[key] = nk, sk
  if nk ~= 0 then
    local f = g.fd[nk]
    if not f then
      f = {}
      g.fd[nk] = f
    end
    f[key] = true
    mark(g, nk)
  end
  if sk ~= 0 then
    local f = g.sd[sk]
    if not f then
      f = {}
      g.sd[sk] = f
    end
    f[key] = true
    mark(g, sk)
  end
end

-- Whether lane `key` can be in a group: a belt's or an underground's (kinds 1-4) not on an actor or circuit belt.
local function groupable(b, g, key)
  local a = g.ln[key]
  return a ~= nil and a[1] <= 4 and not b.wset[unit_of(key)]
end

local function count(set)
  local n = 0
  for _ in pairs(set or {}) do
    n = n + 1
  end
  return n
end

-- Whether items go from lane x on into lane y as one line (the client's _joinable, the bridge's cuts too).
local function joinable(b, g, x, y)
  if not y or y == 0 or y == x or g.nx[x] ~= y then
    return false
  end
  if not (groupable(b, g, x) and groupable(b, g, y)) then
    return false
  end
  if g.ln[x][2] ~= g.ln[y][2] then
    return false
  end
  return count(g.fd[y]) == 1 and g.sd[y] == nil
end

-- The one lane feeding y that joins it, or nil.
local function joined_feeder(b, g, y)
  local f = g.fd[y]
  if not f then
    return nil
  end
  local only = next(f)
  if only == nil or next(f, only) ~= nil then
    return nil
  end
  return joinable(b, g, only, y) and only or nil
end

-- Forms the group (or its soft pieces) holding lane k; groups met on the way are dissolved into the queue.
local function form(b, g, k, queue, inq, formed)
  local front, seen, loop = k, { [k] = true }, false
  while true do
    local n = g.nx[front]
    if n and joinable(b, g, front, n) then
      if seen[n] then
        loop = true
        break
      end
      if g.gid[n] then
        dissolve(b, g, g.gid[n], queue, inq)
      end
      seen[n] = true
      front = n
    else
      break
    end
  end
  if loop then
    -- (A ring: every lane met is on it; its lowest key is the front.)
    for x in pairs(seen) do
      if x < front then
        front = x
      end
    end
  end
  local list, x = { front }, front
  while true do
    local f = joined_feeder(b, g, x)
    if not f or f == front then
      break
    end
    if g.gid[f] then
      dissolve(b, g, g.gid[f], queue, inq)
    end
    list[#list + 1] = f
    x = f
  end
  local n = #list
  local at = 1
  while at <= n do
    local last = math.min(n, at + M.SOFT - 1)
    local id = list[at]
    local keys = {}
    for j = at, last do
      keys[#keys + 1] = list[j]
      g.gid[list[j]] = id
    end
    local fl = (loop and M.FLAG_LOOP or 0) + (at > 1 and M.FLAG_SOFT_FRONT or 0) + (last < n and M.FLAG_SOFT_BACK or 0)
    g.mem[id], g.fl[id] = keys, fl
    g.pend_sent = g.pend_sent or {}
    g.pend_sent[id] = true
    g.n_groups = g.n_groups + 1
    g.n_lanes = g.n_lanes + #keys
    formed[#formed + 1] = id
    H.group_sum.formed(g, id)
    if H.cert then
      H.cert.group_formed(b, g, id)
    end
    at = last + 1
  end
end

-- Every tick (belt_sim.tick, after its reads): lanes still to fill, edges changed, groups formed again round them.
-- `p`: the payload, told which groups formed (module-local); nil on a peer without one.
function M.step(b, p)
  local g = b.grp
  if not g then
    return
  end
  if g.fill then
    local list, at = g.fill, g.fill_at
    local last = math.min(#list, at + M.FILL_PER_TICK - 1)
    for x = at, last do
      local key = list[x]
      if b.lanes[key] and not g.ln[key] then
        local unit = unit_of(key)
        local rec = b.belts[unit]
        local belt = rec and rec[1]
        if belt and belt.valid then
          local line = belt.get_transport_line(key - unit * LANE_KEYS)
          read_ends(g, belt, unit, key - unit * LANE_KEYS, line)
        end
      end
    end
    g.fill_at = last + 1
    if g.fill_at > #list then
      g.fill, g.fill_at = nil, nil
    end
  end
  if next(g.ed) then
    local list = sorted_keys(g.ed)
    g.ed = {}
    for _, key in ipairs(list) do
      edge(b, g, key)
    end
  end
  if not next(g.dirty) then
    return
  end
  local queue = sorted_keys(g.dirty)
  g.dirty = {}
  local inq = {}
  for _, k in ipairs(queue) do
    inq[k] = true
  end
  for _, k in ipairs(queue) do
    local id = g.gid[k]
    if id then
      dissolve(b, g, id, queue, inq)
    end
  end
  local formed = {}
  local x = 1
  while x <= #queue do
    local k = queue[x]
    if not g.gid[k] and groupable(b, g, k) then
      form(b, g, k, queue, inq, formed)
    end
    x = x + 1
  end
  if p then
    for _, id in ipairs(formed) do
      if g.mem[id] then
        M.sent(p, id)
      end
    end
  end
end

-- (belt_sim's emit, before the parts) The groups of the lanes whose meta went, and of those formed: `lg` records
-- [gid, flags, n, key x n] into p.lg. Module-local: only what is sent.
function M.collect(b, p, S)
  local t = p.lgk
  if not t then
    return
  end
  p.lgk = nil
  local g = b.grp
  if not g then
    return
  end
  local out = p.lg
  if not out then
    out = {}
    p.lg = out
  end
  local done = {}
  for _, key in ipairs(sorted_keys(t)) do
    local id = g.gid[key]
    if id and not done[id] then
      done[id] = true
      local keys = g.mem[id]
      local n = #out
      out[n + 1], out[n + 2], out[n + 3] = S(id), S(g.fl[id] or 0), S(#keys)
      for j = 1, #keys do
        out[n + 3 + j] = S(keys[j])
      end
    end
  end
end

-- `/f3d-bs grp` counts, for the status line: groups, lanes grouped.
function M.counts(b)
  local g = b and b.grp
  if not g then
    return 0, 0
  end
  return g.n_groups, g.n_lanes
end

-- (tests) The group holding lane `key`: id, flags, keys.
function M.group_of(b, key)
  local g = b and b.grp
  local id = g and g.gid[key]
  if not id then
    return nil
  end
  return id, g.fl[id], g.mem[id]
end

M.new_state = new_state  -- (tests)

-- Called unconditionally from finish_round so peer states stay identical regardless of local payload.
function M.mark_sent(b)
  local g = b and b.grp
  if not (g and g.pend_sent) then
    return
  end
  g.sent = g.sent or {}
  for _, id in ipairs(sorted_keys(g.pend_sent)) do
    if g.mem[id] then
      g.sent[id] = true
    end
  end
  g.pend_sent = {}
end

function M.init(h)
  H = h
end

return M
