-- Lane groups' summaries for belt_sim.lua (`/f3d-bs grp_sum`, off by default; needs `grp`; belt-predict P6, docs/PROTOCOL.md
-- `bs` gs). A summary says what a group (belt_sim_group.lua) holds on one tick, so the client can check its own
-- simulation against it at that tick instead of being written over lane by lane: gs [gid, tick, count, id hash,
-- front pos, hash].
--
-- * Light (count < 0: -1 - count): the group's front and back lanes only (two get_detailed_contents), sent when the
--   cheap two-call check (item count, front item's place) of either changed since the last look; every group looked
--   at once an update, round-robin under the units left (grp_sum_units, shared with the beat). A group whose ends
--   keep changing (flowing) is summed at most every grp_sum_min ticks (belt-predict P7; 0 = every change as P6): a
--   change inside that time is left in the check, so the first look after it sends the state then; a standing group
--   only on change.
-- * Full (count >= 0): every lane of the group, once every grp_beat ticks a group (longer in far bands by fs_mult,
--   and by 2^rate level under the governor), round-robin, a share of the groups an update so never all on one tick.
-- * At a put (grp_sum_sched, off by default): when the drills' schedule (belt_sim_sched.lua) finds a put on time on
--   a lane, the light summary of that lane's group, or (a drill's belt is in no group: actor belts aren't) of the
--   group it leads into, on that tick.
--
-- Hash (belt-predict P7: what is DRAWN, no ids): h = (h * 31 + kind * 8 + stack) mod 2^31 over the items front lane
-- first, front item first (exact in Lua doubles); kind is the item's id as `sl` sends it (registry.item_id), stack
-- the count as `sl` sends it (at most 4). The front item's place along the group (1/256 tile from the front lane's
-- exit: the lengths of the lanes before its own, as `lm` sends them, plus its place on its lane; -1 when the group is
-- empty) is the only position. The id hash, h = (h * 31 + uid * 4 + stack) mod 2^31 (P6's hash), goes along in the
-- fourth number for logs only: the client moves a packed lane without learning which items left, so ids never decide.
--
-- Kept in storage.f3d.bs.grp (per client): ring (the groups' ids in the order formed, compacted as walked), gri /
-- gbi (the light and beat cursors), gsig (gid -> the boundary lanes' last cheap check), glight (gid -> its last light
-- summary's tick), glast (gid -> its last full summary's tick); changed only from on_tick, from game reads, the same
-- on every peer whether a payload is there or not. What goes out (p.gs) and the counters by cause (write.bytes) are
-- module-local.

local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")
local registry = require("scripts.registry")

local floor, ceil = math.floor, math.ceil
local O = options.O

local M = {}
local H, BS, S

local LANE_KEYS = 8
local MOD = 2147483648 -- 2^31
local CHECK_UNITS = 2 -- the two-call check of a lane
local ITEM_UNITS = 4
M.STRIDE = 6

local function unit_of(key)
  return floor((key - 1) / LANE_KEYS)
end

local function fixed(v)
  return floor(v * 256 + 0.5)
end

-- Whether summaries are made for this client: the switch, groups kept (bs.grp: `grp` on and hello `lg`), its
-- hello's `gs`, and a binary client of wire version 8 or later. Storage alone decides.
local function on(b)
  local c = storage.f3d.client
  return O.grp_sum == true and b.grp ~= nil and c ~= nil and c.gs == true
    and (not transport.binary(1) or transport.binary(8))
end
M.on = on

local function count(cause, field)
  local c = BS.counts
  c[field] = (c[field] or 0) + 1
  if write.bytes.on then
    write.count_gs(cause)
  end
end

-- The game's line `i` of the belt that has lane `key`, with its methods (H.fns), or nil.
local function line_of(b, key)
  local unit = unit_of(key)
  local rec = b.belts[unit]
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return nil
  end
  local lines = H.lines_of(belt, unit)
  local i = key - unit * LANE_KEYS
  local line = lines[i]
  if not line then
    return nil
  end
  return line, H.fns(lines, i)
end

-- The two-call check (item count, front item's place) of lane `key`: total, front (-1 empty); nil when gone.
local function cheap(b, key)
  local line, f = line_of(b, key)
  if not line then
    return nil
  end
  local total = f and f[1]() or line.get_item_count()
  if total == 0 then
    return 0, -1
  end
  local gip = f and f[2] or line.get_item_position
  return total, fixed(gip(1))
end

-- The summary over lanes keys[a..z] (front first): count, id hash, front pos (along the group), hash (kinds and
-- stacks), units spent.
local function summary(b, keys, a, z, step)
  local n, ih, fp, h = 0, 0, -1, 0
  local units = 0
  local ln = b.grp and b.grp.ln or {}
  local off, at = 0, 1
  for j = a, z, step do
    -- (The lanes' lengths before lane j: where its exit is along the group.)
    while at < j do
      local m = ln[keys[at]]
      off = off + (m and m[8] or 0)
      at = at + 1
    end
    local line, f = line_of(b, keys[j])
    units = units + 1
    if line then
      local ok, contents = pcall(f and f[3] or line.get_detailed_contents)
      if ok and contents then
        local m = #contents
        units = units + m * ITEM_UNITS
        if m > 0 then
          -- (No stacks on the lane: its count is its items, no stack read an item; one kind of item, normal: its id
          -- from the lane's totals (belt_sim_read.lua one_kind), no name read an item.)
          local total = f and f[1]() or line.get_item_count()
          local single = total == m
          local kind = single and H.one_kind and H.one_kind(line, f) or nil
          for x = 1, m do
            local it = contents[x]
            local st = 1
            local k = kind
            if not single or not k then
              local stack = it.stack
              if not single then
                st = stack.count
                if st > 4 then
                  st = 4
                end
              end
              if not k then
                k = registry.item_id(stack.name)
              end
            end
            if n == 0 then
              fp = off + fixed(it.position)
            end
            n = n + 1
            ih = (ih * 31 + it.unique_id * 4 + st) % MOD
            h = (h * 31 + k * 8 + st) % MOD
          end
        end
      end
    end
  end
  return n, ih, fp, h, units
end

local function emit(p, id, now, n, fu, fp, h)
  if not p then
    return
  end
  local l = p.gs
  if not l then
    l = {}
    p.gs = l
  end
  local m = #l
  l[m + 1], l[m + 2], l[m + 3], l[m + 4], l[m + 5], l[m + 6] = S(id), S(now), S(n), S(fu), S(fp), S(h)
end

-- The light summary of group `id` now (front and back lanes). Returns the units.
local function light(b, g, id, p, now)
  local keys = g.mem[id]
  local z = #keys
  local n, fu, fp, h, units = summary(b, keys, 1, z, z > 1 and z - 1 or 1)
  emit(p, id, now, -1 - n, fu, fp, h)
  return units
end

-- Sorted out: the ring holds each live group once.
local function ring_of(g)
  local ring = g.ring
  if not ring then
    ring, g.inring = {}, {}
    for id in pairs(g.mem) do
      ring[#ring + 1] = id
      g.inring[id] = true
    end
    table.sort(ring)
    g.ring, g.gri, g.gbi = ring, 1, 1
    g.gsig, g.glast, g.glight = g.gsig or {}, g.glast or {}, g.glight or {}
  end
  return ring
end

-- (belt_sim_group.lua form) A group formed: in the ring if not there (no ring yet: made from the groups when the
-- summaries start).
function M.formed(g, id)
  if g.ring and not g.inring[id] then
    g.inring[id] = true
    g.ring[#g.ring + 1] = id
  end
end

-- (belt_sim_group.lua dissolve) A group gone: its checks forgotten (its ring entry goes when next walked).
function M.dissolved(g, id)
  if g.gsig then
    g.gsig[id], g.glast[id] = nil, nil
    if g.glight then
      g.glight[id] = nil
    end
  end
end

-- The ring's entry at `i` if its group lives, else it is taken out (the last moved in); returns id or nil and the
-- ring's size.
local function live_at(g, ring, i)
  while i <= #ring do
    local id = ring[i]
    if g.mem[id] then
      return id
    end
    g.inring[id] = nil
    ring[i] = ring[#ring]
    ring[#ring] = nil
  end
  return nil
end

-- The beat's period in ticks for group `id`: grp_beat, times its far band's (fs_mult) and 2^rate level (at most 3).
local function beat_of(b, id, period)
  local t = math.max(60, floor(tonumber(O.grp_beat) or 300))
  if H.fs and H.fs_band_of_unit then
    local band = H.fs_band_of_unit(b, unit_of(id))
    if band and band > 0 then
      t = t * options.fs_mult(band, period, options.fs_squeeze())
    end
  end
  local lv = math.min(3, storage.f3d.rate or 0)
  return t * 2 ^ lv
end

-- Every due tick (belt_sim.tick, after the groups' step): the beat's share of full summaries, then every group's
-- boundary looked at, under grp_sum_units in all. Returns the units spent.
function M.step(b, p, period)
  local g = b.grp
  if not (g and on(b)) then
    return 0
  end
  local now = game.tick
  local ring = ring_of(g)
  local budget = math.max(1, floor(tonumber(O.grp_sum_units) or 2000))
  -- (grp_read: groups the client asked for, read whole on this tick first, under the same units.)
  local spent = H.group_read and H.group_read.step(b, p, budget) or 0
  local c = BS.counts
  -- The beat: at most its share of the ring an update (ring * period / beat + 1), at most half the units.
  -- Paused when `cert_reads` owns exact scheduling (`H.cert.on(b)`): certainty scheduler calls `check_one` directly.
  if not (H.cert and H.cert.on(b)) then
    local base = math.max(60, floor(tonumber(O.grp_beat) or 300))
    local share = ceil(#ring * math.max(1, period) / base) + 1
    local half = math.max(budget / 2, spent + 1)
    local i = g.gbi or 1
    local seen = 0
    while seen < share and spent < half and #ring > 0 do
      if i > #ring then
        i = 1
      end
      local id = live_at(g, ring, i)
      if not id then
        i = 1
        if #ring == 0 then
          break
        end
      else
        seen = seen + 1
        local last = g.glast[id]
        if not last or now - last >= beat_of(b, id, period) then
          local keys = g.mem[id]
          local n, fu, fp, h, u = summary(b, keys, 1, #keys, 1)
          emit(p, id, now, n, fu, fp, h)
          g.glast[id] = now
          spent = spent + u
          c.gs_full_units = (c.gs_full_units or 0) + u
          count("beat", "gs_full")
        end
        i = i + 1
      end
    end
    g.gbi = i
  end
  -- The boundaries: each group's front and back lanes by the two-call check; a light summary where either changed.
  local min_gap = math.max(0, floor(tonumber(O.grp_sum_min) or 0))
  g.glight = g.glight or {}
  local i = g.gri or 1
  local seen = 0
  local total = #ring
  while seen < total and spent < budget and #ring > 0 do
    if i > #ring then
      i = 1
    end
    local id = live_at(g, ring, i)
    if not id then
      i = 1
      if #ring == 0 then
        break
      end
    else
      seen = seen + 1
      local keys = g.mem[id]
      local fk, bk = keys[1], keys[#keys]
      local tf, pf = cheap(b, fk)
      local tb, pb = tf, pf
      spent = spent + CHECK_UNITS
      if bk ~= fk then
        tb, pb = cheap(b, bk)
        spent = spent + CHECK_UNITS
      end
      c.gs_checks = (c.gs_checks or 0) + 1
      if tf and tb then
        local sig = g.gsig[id]
        if not sig then
          g.gsig[id] = { tf, pf, tb, pb }
        elseif sig[1] ~= tf or sig[2] ~= pf or sig[3] ~= tb or sig[4] ~= pb then
          -- (grp_sum_min: a group summed lightly less than that ago waits, its check left as it was, so the first
          -- look past the wait sends the state then: a flowing group once in grp_sum_min, a standing one on change.)
          local last = g.glight[id]
          if min_gap > 0 and last and now - last < min_gap then
            c.gs_light_held = (c.gs_light_held or 0) + 1
          else
            sig[1], sig[2], sig[3], sig[4] = tf, pf, tb, pb
            g.glight[id] = now
            local u = light(b, g, id, p, now)
            spent = spent + u
            c.gs_light_units = (c.gs_light_units or 0) + u
            count("boundary", "gs_light")
          end
        end
      end
      i = i + 1
    end
  end
  g.gri = i
  c.gs_units = (c.gs_units or 0) + spent
  return spent
end

-- (belt_sim_sched.lua, grp_sum_sched) A put found on time on lane `key`: the light summary of its group, or of the
-- group it leads into, on this tick. Returns the units.
function M.on_put(b, key, p)
  local g = b.grp
  if not (O.grp_sum_sched and key and g and on(b)) then
    return 0
  end
  local id = g.gid[key]
  if not id then
    local nx = g.nx[key]
    id = nx and nx ~= 0 and g.gid[nx] or nil
  end
  if not id or not g.mem[id] then
    BS.counts.gs_sched_none = (BS.counts.gs_sched_none or 0) + 1
    return 0
  end
  local u = light(b, g, id, p, game.tick)
  BS.counts.gs_sched_units = (BS.counts.gs_sched_units or 0) + u
  BS.counts.gs_units = (BS.counts.gs_units or 0) + u
  count("schedule", "gs_sched")
  return u
end

-- Single-group summary check for certainty verification (`is_light == false` forces full exact `gs`).
function M.check_one(b, id, p, is_light)
  local g = b and b.grp
  local keys = g and g.mem[id]
  if not (keys and #keys > 0 and on(b)) then
    return 0
  end
  local now = game.tick
  g.glast = g.glast or {}
  g.glight = g.glight or {}
  if is_light then
    return light(b, g, id, p, now)
  end
  local n, fu, fp, h, u = summary(b, keys, 1, #keys, 1)
  emit(p, id, now, n, fu, fp, h)
  g.glast[id] = now
  local c = BS.counts
  c.gs_full_units = (c.gs_full_units or 0) + u
  count("cert", "gs_full")
  return u
end

-- (`/f3d-bs groups`) The summaries' counts since loading, for the status line.
function M.report(b)
  local c = BS.counts
  return string.format(" grp_sum=%s gs_light=%d gs_full=%d gs_sched=%d gs_checks=%d gs_units=%d",
    tostring(b ~= nil and on(b)), c.gs_light or 0, c.gs_full or 0, c.gs_sched or 0, c.gs_checks or 0, c.gs_units or 0)
end

M.summary = summary -- (tests)

function M.init(h, bs, s_fn)
  H, BS, S = h, bs, s_fn
end

return M
