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
local HR_OFF, HR_STANDING, HR_MOVING = 0, 1, 2
M.STRIDE = 6
M.HR_OFF, M.HR_STANDING, M.HR_MOVING = HR_OFF, HR_STANDING, HR_MOVING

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
  if H.mark then H.mark(key, "summary") end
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
      local ok, contents
      if H.get_dc then
        ok, contents = pcall(H.get_dc, keys[j], line, f, "group_scan")
      else
        if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
          H.count_dc_api(keys[j], "group_scan")
        end
        ok, contents = pcall(f and f[3] or line.get_detailed_contents)
      end
      if ok and contents then
        local m = #contents
        if H.mark then H.mark(keys[j], "group_scan", m) end
        units = units + m * ITEM_UNITS
        if m > 0 then
          -- (No stacks on the lane: its count is its items, no stack read an item; one kind of item, normal: its id
          -- from the lane's totals (belt_sim_read.lua one_kind), no name read an item.)
          local total = f and f[1]() or line.get_item_count()
          local single = total == m
          local kind
          if O.det_split and O.det_fullread_opt and O.det_dedup_reads and m == 1 and contents[1] then
            kind = single and registry.item_id(contents[1].stack.name) or nil
          else
            kind = single and H.one_kind and H.one_kind(line, f) or nil
          end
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

local function sorted_keys(set)
  local out = {}
  if not set then
    return out
  end
  for k in pairs(set) do
    out[#out + 1] = k
  end
  table.sort(out)
  return out
end

local function hrun_on(b)
  if O.hrun_compress ~= true or not (b and b.grp) then
    return false
  end
  local c = storage.f3d and storage.f3d.client
  return (c ~= nil and c.gh == true) or (H.cert ~= nil and H.cert.on(b))
end

local function hrun_emit_enabled()
  local c = storage.f3d and storage.f3d.client
  return O.hrun_compress == true and c ~= nil and c.gh == true
    and (not transport.binary(1) or transport.binary(10))
end

local function emit_gh(p, id, now, hr)
  if not (p and hr and hrun_emit_enabled()) then
    return
  end
  local l = p.gh
  if not l then
    l = {}
    p.gh = l
  end
  local m = #l
  l[m + 1] = S(id)
  l[m + 2] = S(now)
  l[m + 3] = S((hr.state or 0) * 8 + (hr.stack or 0))
  l[m + 4] = S(hr.kind or 0)
  l[m + 5] = S(hr.total_n or 0)
  l[m + 6] = S(hr.front_uid or 0)
  l[m + 7] = S(hr.front_pos or -1)
  l[m + 8] = S(hr.back_pos or -1)
end

local function hrun_front_uid(key, line, f)
  if H.mark and line then H.mark(key, "run_id") end
  if not line or #line == 0 then
    return 0
  end
  local ok, contents
  if H.get_dc then
    ok, contents = pcall(H.get_dc, key, line, f, "run_id")
  else
    if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
      H.count_dc_api(key, "run_id")
    end
    ok, contents = pcall(f and f[3] or line.get_detailed_contents)
  end
  if ok and contents and contents[1] then
    return contents[1].unique_id or 0
  end
  return 0
end

local function is_hrun_lane(b, g, key, want_kind, want_stack, want_step)
  local ln = g.ln and g.ln[key]
  if not ln or (ln[1] or 9) > 4 then
    return false
  end
  local lr = b.lanes and b.lanes[key]
  if not lr then
    return false
  end
  local n = lr[1] or 0
  if n < 1 then
    return false
  end
  local kind, stack = lr[17], lr[18]
  if type(kind) ~= "number" or kind <= 0 or type(stack) ~= "number" or stack < 1 or stack > 4 then
    return false
  end
  if want_kind and (kind ~= want_kind or stack ~= want_stack) then
    return false
  end
  if H.spoils_id and H.spoils_id(kind) then
    return false
  end
  local step = ln[2] or 15
  if want_step and step ~= want_step then
    return false
  end
  local len = lr[9] or ln[8] or 256
  local p1, pn = lr[2], lr[3]
  if p1 == nil or pn == nil or p1 < 0 or pn < p1 then
    return false
  end
  local max_gap = 64 + step
  if p1 > max_gap or (len - pn) > max_gap then
    return false
  end
  if n > 1 and (pn - p1) > max_gap * (n - 1) then
    return false
  end
  return true, kind, stack, step, n, p1, pn, len
end

local function try_promote_hrun(b, g, id, now, p)
  local keys = g.mem and g.mem[id]
  if not (keys and #keys >= 3) then
    return nil
  end
  local f_lr, b_lr = b.lanes[keys[1]], b.lanes[keys[#keys]]
  if not (f_lr and f_lr[10] and b_lr) then
    return nil
  end
  local want_kind, want_stack, want_step
  local prev_pn, prev_len
  local total_n = 0
  for j = 1, #keys do
    local ok, kind, stack, step, n, p1, pn, len = is_hrun_lane(b, g, keys[j], want_kind, want_stack, want_step)
    if not ok then
      return nil
    end
    if j == 1 then
      want_kind, want_stack, want_step = kind, stack, step
    elseif (prev_len - prev_pn) + p1 > 64 + want_step then
      return nil
    end
    prev_pn, prev_len = pn, len
    total_n = total_n + n * stack
  end
  local standing = (f_lr[7] or 0) >= 2 and (b_lr[7] or 0) >= 2
  local state = standing and HR_STANDING or HR_MOVING
  local hr = {
    kind = want_kind,
    stack = want_stack,
    state = state,
    total_n = total_n,
    front_uid = f_lr[10] or 0,
    front_pos = f_lr[2] or -1,
    back_uid = b_lr[11] or 0,
    back_pos = b_lr[3] or -1,
    step = want_step,
    v_tick = now + 24,
    v_iv = 24,
    sent = false,
    s_idx = 2,
  }
  g.hr = g.hr or {}
  g.hr[id] = hr
  BS.counts.hrun_promoted = (BS.counts.hrun_promoted or 0) + 1
  if p and hrun_emit_enabled() then
    emit_gh(p, id, now, hr)
    hr.sent = true
  end
  if H.cert and H.cert.on_hrun_change then
    H.cert.on_hrun_change(b, id, true)
  end
  return hr
end

function M.hrun_active(b, id)
  local g = b and b.grp
  local hr = g and g.hr and g.hr[id]
  return hr ~= nil and (hr.state or 0) > 0
end

function M.hrun_break(b, id, p, why, unit_hint)
  local g = b and b.grp
  local hr = g and g.hr and g.hr[id]
  if not hr then
    return 0
  end
  if hr.state == 0 and not hr.dirty then
    return 0
  end
  local now = game.tick
  local was_sent = hr.sent
  hr.state = HR_OFF
  hr.dirty = nil
  hr.v_tick = now + 24
  hr.v_iv = 24
  if g.hr_dirty then
    g.hr_dirty[id] = nil
  end
  BS.counts.hrun_breaks = (BS.counts.hrun_breaks or 0) + 1
  if was_sent then
    emit_gh(p, id, now, hr)
    if p then
      hr.sent = false
    end
  end
  if H.cert and H.cert.on_hrun_break then
    H.cert.on_hrun_break(b, id)
  end
  local units = 0
  local keys = g.mem and g.mem[id]
  if keys and #keys > 0 and why ~= "gre" then
    if H.group_read and H.group_read.on(b) and p then
      units = units + H.group_read.emit_one(b, id, p)
    else
      local read_keys = { keys[1] }
      if keys[#keys] ~= keys[1] then
        read_keys[#read_keys + 1] = keys[#keys]
      end
      if type(unit_hint) == "number" then
        for _, k in ipairs(keys) do
          if unit_of(k) == unit_hint and k ~= keys[1] and k ~= keys[#keys] then
            read_keys[#read_keys + 1] = k
          end
        end
      end
      for _, rk in ipairs(read_keys) do
        local u = unit_of(rk)
        local li = rk - u * LANE_KEYS
        local br = b.belts and b.belts[u]
        local belt = br and br[1]
        if belt and belt.valid and H.read_lane then
          local lines = H.lines_of(belt, u)
          if lines[li] then
            units = units + H.read_lane(b, belt, u, li, lines, false, p, nil, nil, nil, nil, "hrun")
          end
        end
      end
    end
  end
  return units
end

local function check_packed_bounds(n, p1, pn, tot, lr, ln, hr, is_back)
  if not n or n < 1 or tot ~= n * hr.stack then
    return false
  end
  local len = (lr and lr[9]) or (ln and ln[8]) or 256
  local max_gap = 64 + hr.step
  if p1 == nil or pn == nil or p1 < 0 or pn < p1 or pn > len then
    return false
  end
  if not is_back and p1 > max_gap then
    return false
  end
  if is_back and (len - pn) > max_gap then
    return false
  end
  if n > 1 and (pn - p1) > max_gap * (n - 1) then
    return false
  end
  return true
end

-- O(1) boundary + 1-rotating-interior-sentinel verification check for a compressed HRUN group.
-- Never calls `get_detailed_contents()` on interior tiles `keys[2..L-1]`.
function M.hrun_check(b, id, p, now, force)
  local g = b and b.grp
  local hr = g and g.hr and g.hr[id]
  local keys = g and g.mem and g.mem[id]
  if not (hr and (hr.state or 0) > 0 and keys and #keys >= 3) then
    return false, 0
  end
  if hr.dirty then
    local uh = hr.dirty_u
    hr.dirty_u = nil
    local u = M.hrun_break(b, id, p, "event", uh)
    return false, u
  end
  now = now or game.tick
  if not force and now < (hr.v_tick or 0) then
    return true, 0
  end

  local fk, bk = keys[1], keys[#keys]
  local f_line, f_fn = line_of(b, fk)
  local b_line, b_fn = line_of(b, bk)
  if not (f_line and b_line) then
    return false, M.hrun_break(b, id, p, "gone")
  end

  local units = 0
  local n1, p1_1, pn_1, tot1 = H.check_line(f_line, f_fn)
  if H.mark then H.mark(fk, "run_f", n1) end
  local k1 = H.one_kind and H.one_kind(f_line, f_fn)
  units = units + CHECK_UNITS + 1
  local lr1 = b.lanes[fk]
  if k1 ~= hr.kind or not check_packed_bounds(n1, p1_1, pn_1, tot1, lr1, g.ln[fk], hr, false) then
    return false, M.hrun_break(b, id, p, "front")
  end

  local standing_now = hr.state == HR_STANDING
  local f_uid = hr.front_uid or 0
  if standing_now then
    f_uid = hrun_front_uid(fk, f_line, f_fn)
    units = units + ITEM_UNITS
    if p1_1 == hr.front_pos and f_uid ~= (hr.front_uid or 0) then
      return false, M.hrun_break(b, id, p, "front_uid")
    end
  end

  local nL, p1_L, pn_L, totL = H.check_line(b_line, b_fn)
  if H.mark then H.mark(bk, "run_b", nL) end
  local kL = H.one_kind and H.one_kind(b_line, b_fn)
  units = units + CHECK_UNITS + 1
  local lrL = b.lanes[bk]
  if kL ~= hr.kind or not check_packed_bounds(nL, p1_L, pn_L, totL, lrL, g.ln[bk], hr, true) then
    return false, M.hrun_break(b, id, p, "back")
  end

  -- 1 rotating interior sentinel via `cheap()` (`check_line`) only: ZERO `get_detailed_contents()` calls.
  local L = #keys
  local si = (hr.s_idx or 1) + 1
  if si < 2 or si >= L then
    si = 2
  end
  hr.s_idx = si
  local sk = keys[si]
  local s_line, s_fn = line_of(b, sk)
  if not s_line then
    return false, M.hrun_break(b, id, p, "sentinel_gone")
  end
  local nS, p1_S, pn_S, totS = H.check_line(s_line, s_fn)
  if H.mark then H.mark(sk, "run_s", nS) end
  units = units + CHECK_UNITS
  if not check_packed_bounds(nS, p1_S, pn_S, totS, b.lanes[sk], g.ln[sk], hr, false) then
    return false, M.hrun_break(b, id, p, "sentinel")
  end

  local next_st = (standing_now and p1_1 == hr.front_pos and pn_L == hr.back_pos) and HR_STANDING or HR_MOVING
  hr.state = next_st
  hr.front_pos = p1_1
  hr.back_pos = pn_L
  if standing_now then
    hr.front_uid = f_uid
  end
  if lr1 then
    lr1[1], lr1[2], lr1[3], lr1[4], lr1[6] = n1, p1_1, pn_1, tot1, now
  end
  if lrL then
    lrL[1], lrL[2], lrL[3], lrL[4], lrL[6] = nL, p1_L, pn_L, totL, now
  end
  if b.lanes[sk] then
    b.lanes[sk][1], b.lanes[sk][2], b.lanes[sk][3], b.lanes[sk][4], b.lanes[sk][6] = nS, p1_S, pn_S, totS, now
  end
  local max_iv = math.max(60, floor(tonumber(O.split_verify_max) or 3600))
  if O.cert_reads then
    max_iv = math.min(max_iv, math.max(60, floor(tonumber(O.cert_ceil) or 240)))
  end
  hr.v_iv = math.min(max_iv, math.max(24, (hr.v_iv or 24) * 2))
  hr.v_tick = now + hr.v_iv
  BS.counts.hrun_checks = (BS.counts.hrun_checks or 0) + 1
  if p and hrun_emit_enabled() then
    emit_gh(p, id, now, hr)
    hr.sent = true
  end
  return true, units
end

local function mark_unit_hrun_dirty(b, u, why)
  local g = b and b.grp
  if not (g and g.hr and g.gid and u) then
    return
  end
  local base = u * LANE_KEYS
  for i = 1, LANE_KEYS do
    local id = g.gid[base + i]
    local hr = id and g.hr[id]
    if hr and ((hr.state or 0) > 0 or hr.sent) then
      hr.state = HR_OFF
      hr.dirty = why or "event"
      hr.dirty_u = u
      hr.v_tick = game.tick + 24
      g.hr_dirty = g.hr_dirty or {}
      g.hr_dirty[id] = true
      if H.cert and H.cert.on_hrun_break then
        H.cert.on_hrun_break(b, id)
      end
    end
  end
end

function M.hrun_wake_unit(b, unit, why)
  mark_unit_hrun_dirty(b, unit, why)
end

function M.hrun_on_mutated(b, ent, reason)
  if not (b and b.grp and b.grp.hr and ent and ent.valid) then
    return
  end
  local u = ent.unit_number
  if u then
    mark_unit_hrun_dirty(b, u, reason or "event")
    local rec = b.belts and b.belts[u]
    if rec then
      for _, du in ipairs(rec[7] or {}) do
        mark_unit_hrun_dirty(b, du, reason or "edge")
      end
      for _, uu in ipairs(rec[8] or {}) do
        mark_unit_hrun_dirty(b, uu, reason or "edge")
      end
    end
  end
end

function M.hrun_mark_bre(b, key)
  local g = b and b.grp
  local id = g and g.gid and g.gid[key]
  if not (id and g.hr and g.hr[id]) then
    return
  end
  local hr = g.hr[id]
  if (hr.state or 0) > 0 or hr.sent then
    hr.state = HR_OFF
    hr.dirty = "bre"
    hr.dirty_u = unit_of(key)
    hr.v_tick = game.tick + 24
    g.hr_dirty = g.hr_dirty or {}
    g.hr_dirty[id] = true
    if H.cert and H.cert.on_hrun_break then
      H.cert.on_hrun_break(b, id)
    end
  end
end

function M.hrun_flush_bre(b, key, p)
  local g = b and b.grp
  local id = g and g.gid and g.gid[key]
  if not (id and g.hr and g.hr[id] and g.hr[id].dirty) then
    return 0
  end
  local u = g.hr[id].dirty_u
  g.hr[id].dirty_u = nil
  return M.hrun_break(b, id, p, "bre", u)
end

function M.hrun_on_gre(b, id, cmd_u)
  if cmd_u == 1 then
    return
  end
  local g = b and b.grp
  local hr = g and g.hr and g.hr[id]
  if hr and ((hr.state or 0) > 0 or hr.sent) then
    hr.state = HR_OFF
    hr.dirty = "gre"
    hr.v_tick = game.tick + 24
    g.hr_dirty = g.hr_dirty or {}
    g.hr_dirty[id] = true
    if H.cert and H.cert.on_hrun_break then
      H.cert.on_hrun_break(b, id)
    end
  end
end

function M.hrun_flush_gre(b, id, p)
  local g = b and b.grp
  local hr = g and g.hr and g.hr[id]
  if not hr then
    return
  end
  if hr.dirty == "gre" or hr.sent then
    M.hrun_break(b, id, p, "gre")
  end
end

function M.hrun_step(b, p)
  local g = b and b.grp
  if not (g and hrun_on(b)) then
    if g and g.hr and O.hrun_compress ~= true then
      g.hr = nil
      g.hr_dirty = nil
    end
    return 0
  end
  local now = game.tick
  local units = 0
  if g.hr_dirty and next(g.hr_dirty) ~= nil then
    for _, id in ipairs(sorted_keys(g.hr_dirty)) do
      g.hr_dirty[id] = nil
      local hr = g.hr and g.hr[id]
      if hr and hr.dirty then
        local uh = hr.dirty_u
        hr.dirty_u = nil
        units = units + M.hrun_break(b, id, p, hr.dirty, uh)
      end
    end
  end
  local ring = ring_of(g)
  local cert_owns = H.cert ~= nil and H.cert.on(b)
  local budget = math.max(1, floor(tonumber(O.grp_sum_units) or 2000))
  for i = 1, #ring do
    local id = ring[i]
    local keys = g.mem and g.mem[id]
    if keys and #keys >= 3 then
      local hr = g.hr and g.hr[id]
      if hr and (hr.state or 0) > 0 then
        if p and not hr.sent and hrun_emit_enabled() then
          emit_gh(p, id, now, hr)
          hr.sent = true
        end
        if not cert_owns and now >= (hr.v_tick or 0) and units < budget then
          local _, u = M.hrun_check(b, id, p, now, false)
          units = units + u
        end
      elseif not hr or now >= (hr.v_tick or 0) then
        try_promote_hrun(b, g, id, now, p)
      end
    end
  end
  return units
end

-- (belt_sim_group.lua dissolve) A group gone: its checks forgotten (its ring entry goes when next walked).
function M.dissolved(g, id)
  if g.gsig then
    g.gsig[id], g.glast[id] = nil, nil
    if g.glight then
      g.glight[id] = nil
    end
  end
  if g.hr then
    g.hr[id] = nil
  end
  if g.hr_dirty then
    g.hr_dirty[id] = nil
  end
  if g.glastgre then
    g.glastgre[id] = nil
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
  if not g then
    return 0
  end
  local spent = M.hrun_step(b, p)
  if not on(b) then
    return spent
  end
  local now = game.tick
  local ring = ring_of(g)
  local budget = math.max(1, floor(tonumber(O.grp_sum_units) or 2000))
  -- (grp_read: groups the client asked for, read whole on this tick first, under the same units.)
  spent = spent + (H.group_read and H.group_read.step(b, p, budget) or 0)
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
      local hr = g.hr and g.hr[id]
      if hr and (hr.state or 0) > 0 and now < (hr.v_tick or 0) then
        i = i + 1
      else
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
