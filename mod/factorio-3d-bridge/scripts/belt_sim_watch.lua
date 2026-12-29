-- Watched lane checks, drift checks, packed-run rereads, and watch ordering for belt_sim.lua.
-- Shares `M` and `H` via `init(m, h)`.

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local tracker = require("scripts.tracker")
local budget = require("scripts.budget")
local profile = require("scripts.profile")
local write = require("scripts.belt_sim_write")
local options = require("scripts.belt_sim_options")
local perf = require("scripts.perf")
local pflow = require("scripts.belt_sim_pflow")
local grad = require("scripts.belt_sim_graduated")

local floor = math.floor
local ceil = math.ceil
local LANE_KEYS = write.LANE_KEYS
local S = write.S
local O = options.O
local ins_driven = options.ins_driven
local UNITS_PER_BUDGET_UNIT = options.UNITS_PER_BUDGET_UNIT
local GAP = 64
local SPLIT_PC_TICKS = 24
-- (sx_packed) Checks running a side's fronts must read unchanged before they are held (SXP_HOLD) and before an
-- unread one is kept (SXP_STILL; sxp_side).
local SXP_HOLD = 0
local SXP_STILL = 8
-- Exact 31-bit deterministic interior fingerprint (`pf` hash), matching C++ `OBS_CHECK_EX`
-- (max intermediate 2.14e9 * 65599 = 1.4e14 < 2^53, exact in Lua 5.2 IEEE-754 doubles).
local FP_MOD = 2147483647
local FP_MUL = 65599
local FP_INIT = 18652614  -- 2166136261 % 2147483647
local SIG_MOD1, SIG_MUL1 = 67108859, 131071
local SIG_MOD2, SIG_MUL2 = 67108837, 65599
local SIG_SHIFT = 67108864
local EMPTY_T = {}
local SXP_IDXS = { 0, 0, 0, 0 }

local function evid034()
  return O.opt_034_master ~= false and O.split_evid_034 == true
end

local function sig_mix(h1, h2, v)
  local x1 = v % SIG_MOD1
  local x2 = v % SIG_MOD2
  h1 = (h1 * SIG_MUL1 + x1 + 1) % SIG_MOD1
  h2 = (h2 * SIG_MUL2 + x2 + 1) % SIG_MOD2
  return h1, h2
end

local function fp_mix(h, v)
  local x = floor(v) % FP_MOD
  if x < 0 then
    x = x + FP_MOD
  end
  return (h * FP_MUL + x + 1) % FP_MOD
end

local M, H
local mod = {}

local function note_evid_count(key, delta)
  local d = delta or 1
  M.counts[key] = (M.counts[key] or 0) + d
  if profile.note_count then
    profile.note_count(key, d)
  end
end

local function fp_hash(contents, line, f, total)
  local cn = #contents
  if cn == 0 then
    return 0
  end
  local one_id = total == cn and H.one_kind(line, f) or nil
  local h = FP_INIT
  local fixed = H.fixed
  if one_id then
    for idx = 1, cn do
      local item = contents[idx]
      h = fp_mix(h, fixed(item.position))
      h = fp_mix(h, item.unique_id or 0)
      h = fp_mix(h, one_id)
      h = fp_mix(h, 1)
    end
  else
    for idx = 1, cn do
      local item = contents[idx]
      local st = item.stack
      local kind = st and registry.item_id(st.name) or 0
      local c = st and st.count or 1
      if c > 4 then
        c = 4
      end
      h = fp_mix(h, fixed(item.position))
      h = fp_mix(h, item.unique_id or 0)
      h = fp_mix(h, kind)
      h = fp_mix(h, c)
    end
  end
  if h == 0 then
    h = 1
  end
  return h
end

-- True unless BOTH outputs on splitter input `i`'s side are packed (>= 2 items) and quiet (>= quiet_after)
-- (or under splitter_sleep, unconnected quiet dead-ends `per[o] == 0` with `quiet_after`).
-- Dead-stopped backed-up splitters return false so they can sleep via quiet_first instead of spamming `sh`.
local function splitter_side_active(b, unit, is_lane, i)
  local o0, o1
  if is_lane then
    o0, o1 = 3, 4
  else
    local side = (i - 1) % 2
    o0, o1 = 5 + side, 7 + side
  end
  local lanes = b.lanes
  local base = unit * LANE_KEYS
  local per = O.splitter_sleep and b.belts[unit] and b.belts[unit][15] or nil
  local lr0 = lanes[base + o0]
  local need0 = (per and per[o0] == 0) and 1 or 2
  if not lr0 or (lr0[7] or 0) < M.quiet_after or (lr0[1] or 0) < need0 then
    return true
  end
  local lr1 = lanes[base + o1]
  local need1 = (per and per[o1] == 0) and 1 or 2
  if not lr1 or (lr1[7] or 0) < M.quiet_after or (lr1[1] or 0) < need1 then
    return true
  end
  return false
end

-- (acc_*: the accuracy budgets' asks, measured only: how often the share had room, how often not, the units
-- spent; BELT-SIM-FIXES E3-4. Counters only: the answers are as before.)
local function extra_left(b)
  if H.x_ok == false then
    return false
  end
  local r = b.round
  local ok = not r or (r.x or 0) < M.extra_units * options.extra_scale()
  local c = M.counts
  if ok then
    c.acc_tail_asked = (c.acc_tail_asked or 0) + 1
  else
    c.acc_tail_denied = (c.acc_tail_denied or 0) + 1
  end
  return ok
end
local function extra_spend(b, units)
  local r = b.round
  if r then
    r.x = (r.x or 0) + units
  end
  M.counts.acc_tail_units = (M.counts.acc_tail_units or 0) + units
end

-- Crossing hints' own share (hint_units, in b.round.hx: storage, so the same on every peer). Under
-- splitter_fix, a cut square (b.cut) scales the hint share down instead of disabling hints completely.
local function hint_left(b)
  local c = M.counts
  local esc = options.extra_scale()
  local h_max = esc < 1 and math.max(80, floor(M.hint_units * esc)) or M.hint_units
  if not perf.on("splitter_fix") then
    if b.cut then
      c.acc_hint_cut = (c.acc_hint_cut or 0) + 1
      return false
    end
    local r = b.round
    local ok = not r or (r.hx or 0) < h_max
    if ok then
      c.acc_hint_asked = (c.acc_hint_asked or 0) + 1
    else
      c.acc_hint_denied = (c.acc_hint_denied or 0) + 1
    end
    return ok
  end
  local cap = b.cut and math.min(h_max, math.max(120, floor(h_max * 0.5))) or h_max
  local r = b.round
  local ok = not r or (r.hx or 0) < cap
  if ok then
    c.acc_hint_asked = (c.acc_hint_asked or 0) + 1
  else
    c.acc_hint_denied = (c.acc_hint_denied or 0) + 1
  end
  return ok
end
local function hint_spend(b, units)
  local r = b.round
  if r then
    r.hx = (r.hx or 0) + units
  end
  M.counts.acc_hint_units = (M.counts.acc_hint_units or 0) + units
end

-- Per-step scratch cache for get_detailed_contents() within a single splitter step_watch:
-- cleared at step_watch exit and keyed by (unit, game.tick) so references never linger.
local step_dc = {}
local step_dc_unit, step_dc_tick = nil, nil
local step_meta_unit, step_meta_tick, step_meta_ex = nil, nil, 0

local function begin_step_dc(unit)
  for k = 1, LANE_KEYS do
    step_dc[k] = nil
  end
  step_dc_unit = unit
  step_dc_tick = game.tick
end

local function clear_step_dc()
  for k = 1, LANE_KEYS do
    step_dc[k] = nil
  end
  step_dc_unit = nil
  step_dc_tick = nil
  step_meta_unit = nil
  step_meta_tick = nil
  step_meta_ex = 0
end

local function step_unit()
  if step_dc_unit ~= nil and step_dc_tick == game.tick then
    return step_dc_unit
  end
  return nil
end

local function peek_splitter_meta_snap(unit, now)
  if step_meta_unit == unit and step_meta_tick == now then
    return step_meta_ex
  end
  return nil
end

local function splitter_meta_snap(b, belt, unit, rec)
  local now = game.tick
  if step_meta_unit == unit and step_meta_tick == now and not (rec and rec[19]) then
    return step_meta_ex
  end
  local ex = (belt and belt.valid) and H.splitter_extra(belt) or (rec and rec[20]) or 0
  step_meta_unit = unit
  step_meta_tick = now
  step_meta_ex = ex
  if evid034() then
    note_evid_count("sxp_meta_snap", 1)
  end
  return ex
end

local function get_dc(line, f, unit, i)
  local key = unit and i and (unit * LANE_KEYS + i) or nil
  -- (dc_lean: the tick's own cache answers for the step's too, and nothing is worked out for a profile nobody reads.)
  if key and O.dc_lean then
    local c = H.dc_quick(key, unit, line, f)
    if c then
      return c
    end
  end
  local dedup = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  if unit and i and step_dc_unit == unit and step_dc_tick == game.tick then
    local cached = step_dc[i]
    if cached ~= nil then
      M.counts.dc_cache_hits = (M.counts.dc_cache_hits or 0) + 1
      if dedup then
        M.counts.det_dc_reused = (M.counts.det_dc_reused or 0) + 1
        if H.viewer_dc then H.viewer_dc(key, true, "split") end
      end
      return cached
    end
    local hits0 = M.counts.tick_dc_hits or 0
    local contents = H.get_dc and H.get_dc(key, line, f, "split") or (f and f[3]() or line.get_detailed_contents())
    local tick_hit = (M.counts.tick_dc_hits or 0) > hits0
    step_dc[i] = contents
    if not (dedup and tick_hit) then
      if write.bytes.on then write.count_read("split") end
    end
    return contents
  end
  local hits0 = M.counts.tick_dc_hits or 0
  local contents = H.get_dc and H.get_dc(key, line, f, "split") or (f and f[3]() or line.get_detailed_contents())
  local tick_hit = (M.counts.tick_dc_hits or 0) > hits0
  if not (dedup and tick_hit) then
    if write.bytes.on then write.count_read("split") end
  end
  return contents
end

-- (id_handles) The front and back items of a lane as they were last read here: { line, front's stack, front's id, back's
-- stack, back's id, the count }, by lane key. A stack from get_detailed_contents stays valid only while its item is on that line in the
-- same place counted from the front (measured in 2.1 on every kind of belt line: never valid for an item that had gone), so
-- with the count unchanged two property reads tell what a whole new list of the lane's items would. Module-local: a peer
-- without an entry (it joined, or loaded the save) reads the list and comes to the same answer, so storage doesn't differ.
-- Two game objects held a lane, against one made and thrown away for every item of every list (each a finalizer in the
-- collector's last step). Only for lanes that stand (one that flows would never find its ends still there), and at most
-- ENDS_MOST lanes: past it all are forgotten and those still checked come back with their next list.
local ends = {}
local ends_n = 0
local ENDS_MOST = 1024
local function forget_ends(unit)
  for i = 1, LANE_KEYS do
    local key = unit * LANE_KEYS + i
    if ends[key] then
      ends[key] = nil
      ends_n = ends_n - 1
    end
  end
end

-- `full`: the caller goes through the items, so they are read.
local function front_moved(line, rec, f, unit, i, full)
  M.counts.identity = (M.counts.identity or 0) + 1
  local key = O.id_handles and unit and i and unit * LANE_KEYS + i
  local e = key and not full and ends[key]
  if e and e[1] == line then
    if e[6] == #line and e[2].valid and e[4].valid then
      M.counts.idh_kept = (M.counts.idh_kept or 0) + 1
      if O.id_handles_check then
        local now_there = line.get_detailed_contents()
        local x, y = now_there[1], now_there[#now_there]
        if not (x and x.unique_id == e[3] and y.unique_id == e[5]) then
          M.counts.idh_wrong = (M.counts.idh_wrong or 0) + 1
        end
      end
      if H.mark then H.mark(key, "identity", rec[1]) end
      return e[3] ~= rec[10] or e[5] ~= rec[11], e[3], e[5], nil
    end
  end
  local contents = get_dc(line, f, unit, i)
  if H.mark and unit and i then H.mark(unit * LANE_KEYS + i, "identity", #contents) end
  local first, last = contents[1], contents[#contents]
  local fu, bu = first and first.unique_id, last and last.unique_id
  local moved = fu ~= rec[10] or bu ~= rec[11]
  if key then
    e = ends[key]
    if moved or not first then
      if e then
        ends[key] = nil
        ends_n = ends_n - 1
      end
    elseif e then
      e[1], e[2], e[3], e[4], e[5], e[6] = line, first.stack, fu, last.stack, bu, #contents
    else
      if ends_n >= ENDS_MOST then
        ends, ends_n = {}, 0
      end
      ends[key] = { line, first.stack, fu, last.stack, bu, #contents }
      ends_n = ends_n + 1
    end
    M.counts.idh_lanes = ends_n
  end
  return moved, fu, bu, contents
end

-- How long a quiet lane goes unchecked: spot_quiet_ticks at an input spot (its inserters and drills
-- wake it), else quiet_ticks, twice that once it stood for 2 * quiet_after checks and four times at
-- 4 * quiet_after (quiet_backoff: splitters' and loaders' lanes, circuit belts, the outer ring that
-- stand backed up for minutes).
-- checkpoints: whether lane i is one where our copy of the belt rules is known to go a tick from the
-- game's (docs/BELT-SIM-PLAN.md, the fronts round): a splitter's input (an item crossing a tick early),
-- a lane an inserter takes from (its front), an underground entrance an inserter drops on.
local function checkpoint_lane(brec, belt, i, lines)
  if lines.input >= i then
    return true
  end
  local used = brec and brec[11]
  if used == 2 then
    return true
  end
  return used == 1 and belt.type == "underground-belt"
end

-- A splitter's side: its input and output line indices (half 0, half 1). A splitter's lines 1 + side and 3 + side
-- are its inputs, 5 + side and 7 + side its outputs; a lane splitter (one side) has 1, 2 in and 3, 4 out.
local function side_lines(lines, side)
  if lines.input == 2 then
    return 1, 2, 3, 4
  end
  return 1 + side, 3 + side, 5 + side, 7 + side
end

-- The side of a splitter's line i.
local function line_side(lines, i)
  if lines.input == 2 then
    return 0
  end
  return (i - 1) % 2
end

-- (crossings hints) The items a lane of record r holds packed end to end: its length (r[9], 1/256 tile) a gap
-- each, two at least. A real splitter's outputs are 128 long and its inputs 179 (2 items), a belt's lanes 256 (4).
local function packed_n(r)
  return math.max(2, floor((r[9] or 256) / GAP))
end

-- (crossings hints) Whether a splitter side's lanes with items are all packed end to end (packed_n items or more, a
-- gap apart, from its front to its back) with the same one kind of item, stacked or not, as their records last had
-- them: the client draws those alike (BeltLattice) whichever way an item crosses, so no hints go and its outputs go
-- quiet. A lane whose kind isn't known isn't packed.
local function packed_kind(b, unit, i, kind)
  local r = b.lanes[unit * LANE_KEYS + i]
  local n = r and r[1] or 0
  if n == 0 then
    return kind
  end
  local len = r[9] or 256
  if n < packed_n(r) or r[2] > GAP or len - r[3] > GAP + 1 or r[3] - r[2] ~= GAP * (n - 1) or not r[17]
      or (kind and kind ~= r[17]) then
    return false
  end
  return r[17]
end

local function split_packed(b, unit, lines, side)
  local i0, i1, o0, o1 = side_lines(lines, side)
  local kind = packed_kind(b, unit, i0, nil)
  if kind ~= false then
    kind = packed_kind(b, unit, i1, kind)
  end
  if kind ~= false then
    kind = packed_kind(b, unit, o0, kind)
  end
  if kind ~= false then
    kind = packed_kind(b, unit, o1, kind)
  end
  return kind ~= false
end

-- crossings hints, and a client that reads them: one taking JSON (bs.sx) or binary frames of wire version 5 or later
-- (an older binary client gets none, so none are made for it). storage.f3d.client: the same on every peer.
local function hints_active()
  return O.crossings == "hints" and (not transport.binary(1) or transport.binary(5))
end

-- crossings game: whether lane i is a splitter's output (checked every update, never quiet: what crossed
-- shows there). Under hints none is: an output is watched as under sim (two_call catches it moving, quiet_first
-- passes it over standing), a packed side with mixed items checked by its ids too (watch_lane, hint_ids).
local function crossing_lane(b, unit, i, lines)
  if lines.input == 0 or i <= lines.input then
    return false
  end
  return O.crossings == "game"
end

-- (crossings hints) A splitter's output records' count, front, back, totals and front and back ids before its
-- lanes are watched (out[(i - 1) * 6 + 1..6], line i), and whether one changed since. Module-local scratch: only
-- what is sent depends on it.
local sig_before = {}
local function note_sig(r, i)
  local at = (i - 1) * 6
  for f = 1, 6 do
    sig_before[at + f] = r and r[H.SIG_FIELDS[f]] or false
  end
end
local function sig_changed(r, i)
  local at = (i - 1) * 6
  for f = 1, 6 do
    local v = r and r[H.SIG_FIELDS[f]] or false
    if v ~= sig_before[at + f] then
      return true
    end
  end
  return false
end

local function hint_dc(unit, lines, i)
  if H.mark then H.mark(unit * LANE_KEYS + i, "cross") end
  return get_dc(lines[i], H.fns(lines, i), unit, i)
end

-- (crossings hints) The item on each of a splitter side's outputs (back first) and at each input's front, by unique
-- id, at this tick: one `sx` record a pair of output items, at least one, [unit, side, tick, out0, out1, in0, in1]
-- (0: none). The inputs are read with get_detailed_contents too (their fronts only used: a splitter's input holds
-- 2-3 items), never sent in full (sl). Returns the units it cost, the inputs' items counted.
local function emit_hints(unit, side, lines, p)
  local i0, i1, o0, o1 = side_lines(lines, side)
  local c0, c1 = hint_dc(unit, lines, o0), hint_dc(unit, lines, o1)
  local d0, d1 = hint_dc(unit, lines, i0), hint_dc(unit, lines, i1)
  local f0, f1 = d0[1], d1[1]
  local zero = S(0)
  local id0, id1 = f0 and f0.unique_id, f1 and f1.unique_id
  local fo0, fo1 = c0[1] and c0[1].unique_id or 0, c1[1] and c1[1].unique_id or 0
  local u0, u1 = id0 and S(id0) or zero, id1 and S(id1) or zero
  local sx, now, su, ss = p.sx, S(game.tick), S(unit), S(side)
  local n0, n1 = #c0, #c1
  local rows = math.max(1, n0, n1)
  local m = #sx
  for r = 0, rows - 1 do
    local a, z = c0[n0 - r], c1[n1 - r]
    sx[m + 1], sx[m + 2], sx[m + 3] = su, ss, now
    sx[m + 4], sx[m + 5] = a and S(a.unique_id) or zero, z and S(z.unique_id) or zero
    sx[m + 6], sx[m + 7] = u0, u1
    m = m + 7
  end
  M.counts.sx = (M.counts.sx or 0) + rows
  return 4 * H.CHECK_UNITS + (n0 + n1 + #d0 + #d1) * H.ITEM_UNITS, id0, id1, fo0, fo1
end

-- (sx_packed, the T6 round) A side with no hints (packed with one kind, or over hint_units) still tells a client that
-- says `sxp` which items stand at its inputs' fronts: a packed row of sx, [unit, side, tick, -1, since, f0, f1], from the
-- input lanes' records (rec[10], their front ids: read by the watch's own id checks), so it costs no API call while
-- the side stands, and is sent only when a front changed (an item crossed), on the side's first row, and every
-- sx_beat ticks (lost datagrams, a client that joined). The client holds f0 and f1 (they don't cross) until a later
-- row names another front; an item a row no longer has at its front crossed after `since`, the last tick the bridge
-- had it there, and may cross from since + 1. b.sxp (storage, per client): unit * 2 + side -> { f0, f1, seen0, seen1,
-- sent, since } (seen: the last tick each front was known there; since: the last change's). 0: no item; -1 (out0):
-- the row's mark, a uid the game never gives.
-- (let_repeat) A row with no fronts lets a side's holds go; it was sent once, and `bs` is unreliable: a client that missed
-- it held the splitter's input until the next row or read of that side, 1800 ticks at most. Every packed row passes here (each
-- file's own row function): b.let[side key] = { its since, updates left to say it in again, the round it went in }, dropped by
-- a row that names a front and by a hint (H.let_off: the client holds the fronts a hint of the same tick names, and a row
-- after it would let those go). In storage, and noted whether or not this peer has the payload: the same on every peer.
local function let_note(unit, side, since, f0, f1)
  local b = storage.f3d and storage.f3d.bs
  if not b then
    return
  end
  local k = unit * 2 + side
  local n = floor(tonumber(O.let_repeat) or 0)
  if n > 0 and (f0 or 0) == 0 and (f1 or 0) == 0 then
    local let = b.let
    if not let then
      let = {}
      b.let = let
    end
    let[k] = { since, n, b.round and b.round.start or game.tick }
  elseif b.let then
    b.let[k] = nil
  end
end

local function let_off(b, unit, side)
  if b.let then
    b.let[unit * 2 + side] = nil
  end
end

-- (let_repeat) Once an update, before its parts are made: the rows of earlier updates that let a side go, said again as of
-- now; left out once the side is held again (its own rows, `sh`) or its splitter is gone.
local function let_again(b, p)
  local let = b.let
  if not let then
    return
  end
  local round = b.round and b.round.start or game.tick
  local keys = {}
  for k, e in pairs(let) do
    if e[3] ~= round then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local e = let[k]
    local unit, side = floor(k / 2), k % 2
    local rec, st = b.belts[unit], b.sxp and b.sxp[k]
    if not rec or rec[side == 0 and "sh0" or "sh1"] or (st and (st[1] ~= 0 or st[2] ~= 0)) then
      let[k] = nil
    else
      e[2] = e[2] - 1
      if e[2] <= 0 then
        let[k] = nil
      end
      M.counts.sxp_let_rep = (M.counts.sxp_let_rep or 0) + 1
      if p then
        local sx = p.sx
        local m = #sx
        sx[m + 1], sx[m + 2], sx[m + 3], sx[m + 4] = S(unit), S(side), S(game.tick), S(-1)
        sx[m + 5], sx[m + 6], sx[m + 7] = S(e[1]), S(0), S(0)
      end
    end
  end
  if next(let) == nil then
    b.let = nil
  end
end

local function sxp_row(p, unit, side, now, since, f0, f1)
  let_note(unit, side, since, f0, f1)
  M.counts.sxp_rows = (M.counts.sxp_rows or 0) + 1
  if not p then
    return
  end
  local sx = p.sx
  local m = #sx
  sx[m + 1], sx[m + 2], sx[m + 3], sx[m + 4] = S(unit), S(side), S(now), S(-1)
  sx[m + 5], sx[m + 6], sx[m + 7] = S(since), S(f0), S(f1)
end

-- (sx_packed) Whether the current client reads packed rows: it says `sxp` in its hello (an older one would take a
-- row for an ordinary hint).
local function sxp_client()
  local c = storage.f3d and storage.f3d.client
  return O.sx_packed and c ~= nil and c.sxp == true
end

-- (sx_packed) The rows' own share of an update (sx_units, in b.round.sxu: storage, the same on every peer): the
-- inputs' front ids read for them where the watch didn't this tick.
local function sxp_left(b, share)
  local r = b.round
  return not r or (r.sxu or 0) < (tonumber(O.sx_units) or 1500) * options.extra_scale() * (share or 1)
end
local function sxp_spend(b, units)
  local r = b.round
  if r then
    r.sxu = (r.sxu or 0) + units
  end
  M.counts.sxp_units = (M.counts.sxp_units or 0) + units
end

-- (sx_turns) The updates between two reads of one side's fronts: 1 while the last update's sides wanted no more than
-- their share, else as many as it takes for all of them to be read once (sx_turns at most; 0: no turns, as before).
-- The queue goes nearest first, so without turns a share cut by the work budget read the same near sides on every
-- update and the rest never. b.sxw: the units wanted this update; b.sxn: the updates between reads (both in storage).
local function sxp_turns(b, units)
  local most = tonumber(O.sx_turns) or 0
  local r = b.round
  if most <= 1 or not r then
    return 1
  end
  if not r.sxw then
    r.sxw = true
    local share = math.max(1, (tonumber(O.sx_units) or 1500) * options.extra_scale())
    -- (Down one step an update: the sides the watch read itself want nothing for that one update.)
    b.sxn = math.min(math.floor(most), math.max(1, math.ceil((b.sxw or 0) / share), (b.sxn or 1) - 1))
    b.sxw = 0
  end
  b.sxw = b.sxw + units
  return b.sxn
end

-- As with sig_before, the two inputs are checked synchronously. Keep only numbers and
-- booleans here, never lane or client references. Each pass writes both slots.
local sx_front, sx_known, sx_selected = {}, {}, {}

local function side_uniform_kind_stack(b, unit, lines, side)
  local i0, i1, o0, o1 = side_lines(lines, side)
  SXP_IDXS[1], SXP_IDXS[2], SXP_IDXS[3], SXP_IDXS[4] = i0, i1, o0, o1
  local base = unit * LANE_KEYS
  local lanes = b.lanes
  local kind, stack = nil, nil
  for m = 1, 4 do
    local r = lanes[base + SXP_IDXS[m]]
    local n = r and r[1] or 0
    if n > 0 then
      local k, st = r[17], r[18]
      if type(k) ~= "number" or k <= 0 or type(st) ~= "number" or st <= 0 or (r[4] or 0) ~= n * st then
        return false, nil, nil
      end
      if kind == nil then
        kind, stack = k, st
      elseif kind ~= k or stack ~= st then
        return false, nil, nil
      end
    end
  end
  if kind == nil then
    return false, nil, nil
  end
  return true, kind, stack
end

local function side_outputs_blocked(b, unit, brec, lines, side, kind, now)
  local _, _, o0, o1 = side_lines(lines, side)
  local base = unit * LANE_KEYS
  local lanes = b.lanes
  local per = O.splitter_sleep and brec and brec[15] or nil
  local lo0, lo1 = lanes[base + o0], lanes[base + o1]
  local need0 = (per and per[o0] == 0) and 1 or 2
  local need1 = (per and per[o1] == 0) and 1 or 2
  local v = lines.v or 0
  if not lo0 or (now ~= nil and (v <= 0 or lo0[6] == nil or (now - lo0[6]) * v >= GAP)) or (lo0[7] or 0) < M.quiet_after or (lo0[1] or 0) < need0 then
    return false
  end
  if not lo1 or (now ~= nil and (v <= 0 or lo1[6] == nil or (now - lo1[6]) * v >= GAP)) or (lo1[7] or 0) < M.quiet_after or (lo1[1] or 0) < need1 then
    return false
  end
  if (lo0[2] or GAP + 1) > GAP or (lo1[2] or GAP + 1) > GAP then
    return false
  end
  local len0, len1 = lo0[9] or 128, lo1[9] or 128
  if (len0 - (lo0[3] or -1)) > GAP + 1 or (len1 - (lo1[3] or -1)) > GAP + 1 then
    return false
  end
  if (lo0[1] or 0) >= 2 and (lo0[3] or -1) - (lo0[2] or -1) ~= GAP * ((lo0[1] or 0) - 1) then
    return false
  end
  if (lo1[1] or 0) >= 2 and (lo1[3] or -1) - (lo1[2] or -1) ~= GAP * ((lo1[1] or 0) - 1) then
    return false
  end
  if kind ~= nil and (lo0[17] ~= kind or lo1[17] ~= kind) then
    return false
  end
  return true
end

-- (sx_packed) Side `side` of splitter `unit` after its lanes were watched this tick (moved: its outputs changed).
-- Each input's front on this tick: read by the watch (in full or by its ids), else its ids read here out of sx_units.
-- A packed output that flows whole gaps between checks looks the same to the cheap check (a turbo lane every check,
-- a balancer's single crossing too), so the fronts are read every update while the share lasts: a side whose outputs
-- changed, on its beat, or not yet standing (fronts unchanged at SXP_STILL checks running) from all of it, a standing
-- one from its first half; past that an unread front counts as unknown, a standing side's as it was (no room to cross
-- into but by a whole-gap flow, which the watch's own id checks see within SPLIT_PC_TICKS).
-- An input's front is sent (held) once read unchanged at SXP_HOLD checks running (0: at once; sending 0 for a flowing
-- input, nothing held, left it to the client's rules and without `sh`: more holes than before on the bus); a front that
-- changes or can't be read lets its hold go from the tick it was last seen there.
-- st = { sent0, sent1, seen0, seen1, sent at, since, still0, front0, front1, still1 } (seen: the last tick each sent
-- front was read there; still: checks running each front read unchanged; front: as last read). Returns the units.
local function sxp_side(b, unit, side, lines, p, moved)
  local now = game.tick
  if H.pflow and H.pflow.quiet_side(b, unit, side, now) then
    return 0
  end
  local i0, i1 = side_lines(lines, side)
  local k = unit * 2 + side
  local sxp = b.sxp
  if not sxp then
    sxp = {}
    b.sxp = sxp
  end
  local st = sxp[k]
  if not st then
    st = { 0, 0, now, now, -1e9, now, 0, -1, -1, 0 }
    sxp[k] = st
    M.counts.sxp_new = (M.counts.sxp_new or 0) + 1
  end
  local beat = now - st[5] >= math.max(1, tonumber(O.sx_beat) or 300)
  local urgent = moved or beat or math.min(st[7], st[10]) < SXP_STILL
  local stand_skip = O.sxp_stand_skip and not urgent and st.check_t and now - st.check_t < SPLIT_PC_TICKS
  local evid = evid034()
  local cur_ex, evid_kind, evid_stack = nil, nil, nil
  local evid_side_ok, evid_blocked, all_exact = false, false, true
  local brec = b.belts[unit]
  if evid and not moved and not beat and not b.recheck_all then
    local woken = b.wake and b.wake[unit]
        and (not (O.det_split and b.wake_side and b.wake_side[unit] and lines.input ~= 2)
          or bit32.band(b.wake_side[unit], side == 0 and 1 or 2) ~= 0)
    local handled_or_edge = (brec and (brec[11] or brec[19]))
        or (b.oset and b.oset[unit])
        or (O.feed_edges and b.iset and b.iset[unit])
    if not woken and not handled_or_edge then
      cur_ex = splitter_meta_snap(b, brec and brec[1], unit, brec)
      local ok_u, k_u, st_u = side_uniform_kind_stack(b, unit, lines, side)
      if ok_u then
        evid_kind, evid_stack = k_u, st_u
      end
      if st.ex ~= nil and cur_ex == st.ex
          and ok_u and st.kind ~= nil and k_u == st.kind and st.stack ~= nil and st_u == st.stack then
        evid_side_ok = true
        evid_blocked = side_outputs_blocked(b, unit, brec, lines, side, k_u, now)
      end
    end
  end
  local checked = false
  local units = 0
  -- (sx_turns: not_turn: its fronts stay as last read, nothing let go; waited: passed over when its turn came, so it
  -- may use the whole share; keep_unread: refused, but read lately enough to keep its fronts.)
  local want = 0
  for h = 1, 2 do
    local rec = b.lanes[unit * LANE_KEYS + (h == 1 and i0 or i1)]
    if rec and (rec[1] or 0) > 0 and rec[5] ~= now and rec[12] ~= now then
      want = want + H.CHECK_UNITS + rec[1] * H.ITEM_UNITS
    end
  end
  local turns = want > 0 and sxp_turns(b, want) or 1
  local since_read = st.turn and b.count - st.turn or math.huge
  local not_turn = turns > 1 and since_read < turns
  local take_turns = (tonumber(O.sx_turns) or 0) > 1
  local waited = take_turns and since_read > turns
  local keep_unread = take_turns and since_read <= 2 * turns + 2
  local f, known, s = sx_front, sx_known, sx_selected
  local sxp_keep = O.sxp_fix or (O.det_split and not (storage.f3d_bs and storage.f3d_bs.sxp_fix == false))
  local evid_v = lines.v or 0
  for h = 1, 2 do
    f[h], known[h] = 0, true
    local i = h == 1 and i0 or i1
    local rec = b.lanes[unit * LANE_KEYS + i]
    if rec and (rec[1] or 0) > 0 then
      local fresh = rec[5] == now or rec[12] == now
      if fresh then
        f[h] = rec[10] or 0
        checked = true
        if evid then
          note_evid_count("sxp_fresh_hit", 1)
        end
      elseif stand_skip then
        -- (sxp_stand_skip: side standing >= SXP_STILL with fresh check within SPLIT_PC_TICKS; reuse last read front.)
        f[h] = st[7 + h] >= 0 and st[7 + h] or 0
        known[h] = false
        all_exact = false
        M.counts.sxp_kept = (M.counts.sxp_kept or 0) + 1
      elseif evid_side_ok and evid_blocked and not urgent and st[7 + h] >= 0 and (rec[7] or 0) >= 1
          and (rec[2] or GAP + 1) <= GAP
          and evid_v > 0
          and st.check_t ~= nil and now - st.check_t < SPLIT_PC_TICKS and (now - st.check_t) * evid_v < GAP
          and rec[5] ~= nil and (rec[5] == now or (rec[12] ~= nil and now - rec[12] < SPLIT_PC_TICKS)) then
        f[h] = st[7 + h]
        known[h] = false
        all_exact = false
        note_evid_count("sxp_blocked_skip", 1)
      elseif not_turn then
        f[h] = st[7 + h] >= 0 and st[7 + h] or 0
        known[h] = false
        all_exact = false
        M.counts.sxp_turn_skips = (M.counts.sxp_turn_skips or 0) + 1
      elseif sxp_left(b, (urgent or waited) and 1 or 0.5) then
        -- (Its own copy of the front: the record's ids stay the watch's, which its next check compares with: written
        -- here they would hide a shift from it.)
        local _, fu = front_moved(lines[i], rec, H.fns(lines, i), unit, i)
        if H.mark then H.mark(unit * LANE_KEYS + i, moved and "sx_move" or beat and "sx_beat" or "sx_front") end
        f[h] = fu or 0
        local u = H.CHECK_UNITS + (rec[1] or 0) * H.ITEM_UNITS
        sxp_spend(b, u)
        units = units + u
        M.counts.sxp_reads = (M.counts.sxp_reads or 0) + 1
        checked = true
      elseif urgent then
        if (sxp_keep or keep_unread) and st[7 + h] >= 0 then
          f[h] = st[7 + h]
        elseif sxp_keep and O.det_split and st[h] > 0 then
          f[h] = st[h]
        end
        known[h] = false
        all_exact = false
        if keep_unread then
          M.counts.sxp_waits = (M.counts.sxp_waits or 0) + 1
        else
          M.counts.sxp_stale = (M.counts.sxp_stale or 0) + 1
        end
      else
        -- (Unread, the side standing and its outputs still: the front as last read.)
        f[h] = st[7 + h] >= 0 and st[7 + h] or 0
        known[h] = false
        all_exact = false
        M.counts.sxp_kept = (M.counts.sxp_kept or 0) + 1
      end
    end
  end
  if checked then
    st.check_t = now
  end
  if known[1] and known[2] then
    st.turn = b.count
  end
  if evid and all_exact then
    if cur_ex == nil then
      cur_ex = splitter_meta_snap(b, brec and brec[1], unit, brec)
      local ok_u, k_u, st_u = side_uniform_kind_stack(b, unit, lines, side)
      if ok_u then
        evid_kind, evid_stack = k_u, st_u
      end
    end
    st.ex = cur_ex
    st.kind = evid_kind
    st.stack = evid_stack
  end
  for h = 1, 2 do
    local si = h == 1 and 7 or 10
    if f[h] ~= st[7 + h] or (not sxp_keep and not not_turn and not keep_unread and not known[h] and urgent) then
      st[si] = 0
    elseif known[h] then
      st[si] = st[si] + 1
    end
    if evid and known[h] then
      local lr = b.lanes[unit * LANE_KEYS + (h == 1 and i0 or i1)]
      if lr and lr._spf_hold ~= nil and lr._spf_hold < now and f[h] ~= lr[10] then
        lr[14] = nil
        lr._spf_hold = nil
      end
    end
    st[7 + h] = f[h]
    s[h] = st[si] >= SXP_HOLD and f[h] or 0
  end
  st.stand = (not moved and math.min(st[7], st[10]) >= SXP_STILL) or nil
  for h = 1, 2 do
    if s[h] == st[h] and s[h] ~= 0 and known[h] then
      st[2 + h] = now
    end
  end
  local c0, c1 = s[1] ~= st[1], s[2] ~= st[2]
  if c0 or c1 then
    b.belts[unit][side == 0 and "sh0" or "sh1"] = nil
    -- (Each changed hold's old front last seen at seen_h: one row per distinct since, the other front as it was.)
    local s0, s1 = st[3], st[4]
    if c0 and c1 and s0 ~= s1 then
      if s0 < s1 then
        sxp_row(p, unit, side, now, s0, s[1], st[2])
      else
        sxp_row(p, unit, side, now, s1, st[1], s[2])
      end
      sxp_row(p, unit, side, now, math.max(s0, s1), s[1], s[2])
      st[6] = math.max(s0, s1)
    else
      local since = c0 and s0 or s1
      sxp_row(p, unit, side, now, since, s[1], s[2])
      st[6] = since
    end
    for h = 1, 2 do
      if s[h] ~= st[h] then
        st[2 + h] = now
      end
    end
    st[1], st[2], st[5] = s[1], s[2], now
    M.counts.sxp_changes = (M.counts.sxp_changes or 0) + 1
  elseif beat and (s[1] ~= 0 or s[2] ~= 0) then
    sxp_row(p, unit, side, now, st[6], s[1], s[2])
    st[5] = now
    M.counts.sxp_beats = (M.counts.sxp_beats or 0) + 1
  end
  return units
end

-- (sx_packed) Whether splitter `unit`'s rows hold a front on either side (the client holds it till a row says),
-- and whether every holding side is standing (`not moved` and `still >= SXP_STILL`).
local function sxp_holding(b, unit)
  local sxp = b.sxp
  if not sxp or not O.sx_packed then
    return false, false
  end
  local a, c = sxp[unit * 2], sxp[unit * 2 + 1]
  local ah = a ~= nil and (a[1] ~= 0 or a[2] ~= 0)
  local ch = c ~= nil and (c[1] ~= 0 or c[2] ~= 0)
  if not ah and not ch then
    return false, false
  end
  return true, (not ah or a.stand == true) and (not ch or c.stand == true)
end

-- (sxp_fine) The splitters whose rows hold a front, checked again once their last check is `every` ticks old (nearest
-- first by unit key, sxp_fine_units a tick at most): the watch's own check, so the rows (sxp_side) say a crossing within
-- `every` ticks. The keys are sorted: storage tables' pairs order can differ between peers.
local function sxp_fine_pass(b, p, every, step)
  local now = game.tick
  local sxp = b.sxp
  local units, seen = {}, {}
  for k in pairs(sxp) do
    local u = math.floor(k / 2)
    if not seen[u] and sxp_holding(b, u) then
      seen[u] = true
      units[#units + 1] = u
    end
  end
  table.sort(units)
  local cap = tonumber(O.sxp_fine_units) or 600
  local spent = 0
  for _, v in ipairs(units) do
    if spent >= cap then
      break
    end
    local rec = b.belts[v]
    if rec and now - (rec[9] or -1e9) >= every and not b.oset[v] then
      local belt = rec[1]
      if belt and belt.valid then
        local u = step(b, belt, v, rec, p, false)
        spent = spent + (u or 0)
        M.counts.sxp_fine = (M.counts.sxp_fine or 0) + 1
      end
    end
  end
  return spent
end

-- (sx_packed) Side `side` of splitter `unit` no longer goes by packed rows (hinted again, far, the switch off): one row
-- with no fronts lets the client's holds go from the fronts' last-seen ticks.
local function sxp_leave(b, unit, side, p, id0, id1, force_all)
  local sxp = b.sxp
  local k = unit * 2 + side
  local st = sxp and sxp[k]
  if evid034() and b.lanes and b.belts then
    local brec = b.belts[unit]
    local belt = brec and brec[1]
    if belt and belt.valid then
      local lines = H.lines_of(belt, unit)
      if lines and (lines.input or 0) > 0 then
        local i0, i1 = side_lines(lines, side)
        local base = unit * LANE_KEYS
        local lr0, lr1 = b.lanes[base + i0], b.lanes[base + i1]
        if lr0 and lr0._spf_hold then
          if lr0._spf_hold > (lr0[5] or -1) then
            lr0[14] = nil
          end
          lr0._spf_hold = nil
        end
        if lr1 and lr1._spf_hold then
          if lr1._spf_hold > (lr1[5] or -1) then
            lr1[14] = nil
          end
          lr1._spf_hold = nil
        end
      end
    end
  end
  if not st then
    return
  end
  sxp[k] = nil
  -- An empty input has no hold and its seen tick can still be the first sample.
  -- Release each active front at its own last observation, as in sxp_side.
  -- A fresh hint may itself confirm that the held item is still the front.
  local t0 = st[1] ~= 0 and (st[1] == id0 and game.tick or st[3]) or nil
  local t1 = st[2] ~= 0 and (st[2] == id1 and game.tick or st[4]) or nil
  if t0 and t1 and t0 ~= t1 then
    sxp_row(p, unit, side, game.tick, math.min(t0, t1), t0 < t1 and 0 or st[1], t1 < t0 and 0 or st[2])
    sxp_row(p, unit, side, game.tick, math.max(t0, t1), 0, 0)
  elseif t0 or t1 then
    sxp_row(p, unit, side, game.tick, t0 or t1, 0, 0)
  end
  M.counts.sxp_left = (M.counts.sxp_left or 0) + 1
end

-- A mixed splitter can go far with sh but without an sxp record. Its far checks can miss a
-- one-slot crossing with unchanged count and positions. End the hold at the transition only,
-- without claiming a particular crossing or backdating through previously observed ticks.
local function leave_sh(unit, rec, p)
  if not sxp_client() or not hints_active() then
    return
  end
  for side = 0, 1 do
    local k = side == 0 and "sh0" or "sh1"
    if rec[k] then
      if p then
        sxp_row(p, unit, side, game.tick, game.tick, 0, 0)
      end
      rec[k] = nil
    end
  end
end

local function leave_sh_side(unit, rec, side, p)
  local k = side == 0 and "sh0" or "sh1"
  if rec and rec[k] then
    if p and sxp_client() and hints_active() then
      sxp_row(p, unit, side, game.tick, game.tick, 0, 0)
    end
    rec[k] = nil
  end
end

local function quiet_for(brec, rec)
  if O.inputs_first and brec and brec[12] and brec[11] then
    return M.spot_quiet_ticks
  end
  local qt = M.quiet_ticks
  if O.quiet_backoff then
    local c = rec[7] or 0
    local qa = M.quiet_after
    if c >= 4 * qa then
      qt = qt * 4
    elseif c >= 2 * qa then
      qt = qt * 2
    end
  end
  if qt >= 6 and brec and not brec[12] and not brec[5] and not brec[18] then
    local s3d = storage and storage.f3d
    local slot = (s3d and s3d.mp_slot and perf.on("mp_phase")) and s3d.mp_slot or 0
    local due_mod = (1 - slot) % 6
    local x = floor(brec[2] or 0)
    local y = floor(brec[3] or 0)
    local h = (math.abs(x * 31 + y * 17)) % 5
    local last = rec[6] or 0
    local t_wake = last + qt
    local due_t = t_wake + ((due_mod - t_wake) % 6)
    local new_t = due_t - 5 + h
    if new_t - last >= 6 then
      qt = new_t - last
    end
  end
  return qt
end

-- (drift_quiet) Whether every lane of a belt that holds items has stood unchanged for 4 * quiet_after checks (at
-- least one lane does, its record's count of them: rec[7]).
local function standing_long(b, unit)
  local need, any = 4 * M.quiet_after, false
  for i = 1, LANE_KEYS do
    local rec = b.lanes[unit * LANE_KEYS + i]
    if rec then
      if (rec[7] or 0) < need then
        return false
      end
      any = true
    end
  end
  return any
end

local function lane_topo_sig(brec, rec, speed)
  if not (brec and rec) then
    return nil
  end
  local h1, h2 = brec._bsig1, brec._bsig2
  if h1 == nil or h2 == nil then
    if H.compute_belt_sig then
      h1, h2 = H.compute_belt_sig(brec)
    else
      h1, h2 = 17, 31
      h1, h2 = sig_mix(h1, h2, brec[25] or 0)
      h1, h2 = sig_mix(h1, h2, brec[20] or 0)
      local outs = brec[7]
      local n_out = outs and #outs or 0
      h1, h2 = sig_mix(h1, h2, 1000003)
      h1, h2 = sig_mix(h1, h2, n_out)
      for k = 1, n_out do
        h1, h2 = sig_mix(h1, h2, outs[k] or 0)
      end
      local ins = brec[8]
      local n_in = ins and #ins or 0
      h1, h2 = sig_mix(h1, h2, 2000003)
      h1, h2 = sig_mix(h1, h2, n_in)
      for k = 1, n_in do
        h1, h2 = sig_mix(h1, h2, ins[k] or 0)
      end
      brec._bsig1, brec._bsig2 = h1, h2
    end
  end
  h1, h2 = sig_mix(h1, h2, speed or 0)
  h1, h2 = sig_mix(h1, h2, rec[9] or 0)
  h1, h2 = sig_mix(h1, h2, rec[16] and 1 or 0)
  return h1 * SIG_SHIFT + h2
end

local function topo_gen_valid(b, brec, rec, speed)
  if not (brec and rec and rec[5]) or brec[23] then
    if rec then rec._topo_gen = nil end
    return false
  end
  local cur_topo = H.cur_topo_of and H.cur_topo_of(b, brec) or (b and b.topo_gen or 0)
  if b and cur_topo ~= nil and rec._topo ~= nil and rec._topo ~= cur_topo then
    rec._topo_gen = nil
    return false
  end
  local sig = lane_topo_sig(brec, rec, speed)
  if rec._topo_gen == nil or type(rec._topo_gen) ~= "number" then
    rec._topo_gen = sig
    return true
  end
  return rec._topo_gen == sig
end

local function emit_pc_light(p, key, rec, now, n, p1, pn, total)
  if not (p and p.sent[key] ~= now) then
    return
  end
  if O.det_dedup_reads and p.sent_sl and p.sent_sl[key] == now then
    return
  end
  rec[19] = now
  M.counts.pc = M.counts.pc + 1
  local pc = p.pc
  local m = #pc
  pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
    S(key), S(now), S(n or 0), S(p1 or -1), S(pn or -1), 0, 0
  local pf = p.pf
  if pf then
    local pm = #pf
    pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] =
      S(key), S(now), S(total or 0), S(-1), S(0)
  end
end

local function l3_uniform_ok(line, rec, n, f, total)
  if n == 0 then
    return true
  end
  if type(rec[17]) ~= "number" or rec[17] <= 0 or type(rec[18]) ~= "number" or rec[18] <= 0 then
    return false
  end
  local exp_name = registry.item_name(rec[17])
  if not exp_name then
    return false
  end
  local ok3, fn, fc, bn, bc, uni = grad.probe_l3_ends(line, n, true, f, total)
  if not (ok3 and fn == exp_name and fc == rec[18] and bn == exp_name and bc == rec[18]) then
    return false
  end
  if n > 2 and uni ~= rec[17] and not grad.verify_uniform_kind(line, f, rec[17]) then
    return false
  end
  return true
end

local function spf_hold_valid(b, brec, unit, lines, side, rec, now, side_still)
  if not (evid034() and sxp_client() and hints_active() and O.splitter_sleep and side_still == true) then
    return false
  end
  if (b.wake and b.wake[unit]) or (brec and brec[19]) then
    return false
  end
  if not (b.sxp and b.sxp[unit * 2 + side] ~= nil) then
    return false
  end
  local v = lines.v or 0
  if v <= 0 or rec[5] == nil or now - rec[5] >= SPLIT_PC_TICKS or (now - rec[5]) * v >= GAP then
    return false
  end
  local _, _, o0, o1 = side_lines(lines, side)
  if sig_changed(b.lanes[unit * LANE_KEYS + o0], o0) or sig_changed(b.lanes[unit * LANE_KEYS + o1], o1) then
    return false
  end
  if lines.input == 4 then
    local _, _, oo0, oo1 = side_lines(lines, 1 - side)
    if sig_changed(b.lanes[unit * LANE_KEYS + oo0], oo0) or sig_changed(b.lanes[unit * LANE_KEYS + oo1], oo1) then
      return false
    end
  end
  return true
end

local function keep_sxp_hold(b, brec, unit, lines, side, rec, now, p, side_still)
  if p == nil or not spf_hold_valid(b, brec, unit, lines, side, rec, now, side_still) then
    return false
  end
  if (O.split_quiet or O.split_learn) and H.splitq and H.splitq.teaching and H.splitq.teaching(brec, side, now) then
    return false
  end
  return true
end

local function skip_flow_blocked(b, brec, rec, lines, n, now, was_still)
  if brec and (brec[22] or brec[27] or (H.LOADERS and H.LOADERS[brec[14]])) then
    return true
  end
  if n <= 0 then
    return false
  end
  local ref_t = (not was_still and rec[5]) or rec[6] or now
  local dt = now - ref_t
  if dt * (lines.v or 0) < GAP then
    return false
  end
  local ins = brec and brec[8]
  if type(ins) ~= "table" or #ins == 0 then
    return true
  end
  for j = 1, #ins do
    local ur = b.belts[ins[j]]
    if not ur or (H.LOADERS and H.LOADERS[ur[14]]) then
      return true
    end
  end
  return false
end

local function watch_lane(b, belt, unit, i, lines, p, far, side_still, leaving_hold, edge_pass)
  local key = unit * LANE_KEYS + i
  local rec = b.lanes[key]
  if not rec then
    return 0
  end
  local brec = b.belts[unit]
  local now = game.tick
  if rec._spf_hold then
    if rec._spf_hold <= (rec[5] or -1) then
      rec._spf_hold = nil
    elseif lines.input < i or now - rec._spf_hold >= SPLIT_PC_TICKS
        or (now - rec._spf_hold) * (lines.v or 0) >= GAP
        or not spf_hold_valid(b, brec, unit, lines, line_side(lines, i), rec, now, side_still)
        or not split_packed(b, unit, lines, line_side(lines, i)) then
      rec[14] = nil
      rec._spf_hold = nil
    end
  end
  if not O.det_split then
    if rec._topo_gen ~= nil then
      rec._topo_gen = nil
    end
    if brec and (brec._bsig1 ~= nil or brec._bsig2 ~= nil) then
      brec._bsig1, brec._bsig2 = nil, nil
    end
  end
  local was_still = (rec[7] or 0) >= 1
  local was_empty = (rec[1] or 0) == 0
  -- (split_quiet: a settled splitter side's lane is not checked, belt_sim_splitq.lua.)
  if lines.input > 0 and brec and brec.sq and H.splitq.quiet_lane(b, unit, i, lines) then
    M.counts.sq_lanes_skipped = (M.counts.sq_lanes_skipped or 0) + 1
    if H.mark then H.mark(key, O.det_split and "sp_sleep" or "quiet_split") end
    return 0.05
  end
  if lines.input > 0 and H.pflow and H.pflow.quiet_lane(b, unit, i, lines, now) then
    return 0.05
  end
  local why_w = edge_pass and "edge" or "watched"
  local why_s = edge_pass and "edge" or "settled"
  -- (A lane leading out is never quiet nor left out for having only flowed: the client's wall
  -- moves only when it is sent.)
  -- (lane_next: the lane itself, lane_out's: a splitter's half feeding a loaded belt isn't one.)
  local edge = H.lane_out(b, brec, unit, i, belt)
  if O.det_split and O.det_fullread_opt and O.det_dedup_reads and rec[5] == now then
    if edge and H.edge.on() then
      H.edge.note(b, key, unit, i, rec[1] or 0, rec[2] or -1)
    end
    M.counts.det_dup_suppressed = (M.counts.det_dup_suppressed or 0) + 1
    if H.viewer_dup then
      H.viewer_dup(key, why_w)
    end
    return 0.2
  end
  -- (An inserter's or drill's belt: what they take or put is what the cheap check can miss.)
  local handled = brec and brec[11]
  -- (A lane fed from outside what is sent: what comes in at its back is news to the client. Never
  -- quiet, never left out for having only flowed, a packed one checked by its ids too.)
  local fed = O.feed_edges and b.iset[unit]
  -- (An input spot whose inserter or drill acted since its last check.)
  local woke = leaving_hold or (O.inputs_first and b.wake[unit])
  -- (A checkpoint: checked every update, a packed one by its ids, as a lane fed from outside is.)
  local cp = O.checkpoints and checkpoint_lane(brec, belt, i, lines)
  if cp then
    M.counts.checkpoints = (M.counts.checkpoints or 0) + 1
  end
  -- (crossings game: a splitter's output, checked every update by its ids: what crossed shows there.)
  if not cp and O.crossings == "game" and crossing_lane(b, unit, i, lines) then
    cp = true
    M.counts.crossings = (M.counts.crossings or 0) + 1
  end
  local edge_owned = edge and O.edge_watch_lean and not fed and not woke and not cp and H.edge.owns(b, key)
      and not options.edge_ids()
  local edge_raw = edge and not edge_owned
  -- A quiet lane (unchanged at its last quiet_after checks: most watched lanes are backed up) is
  -- checked again only quiet_ticks after its last check: a change there is sent at most that much
  -- later, with the tick it was read on.
  local fix = perf.on("splitter_fix")
  local held_in = fix and not far and O.hold_inputs and lines.input >= i and rec[14] and (rec[1] or 0) > 0
      and splitter_side_active(b, unit, lines.input == 2, i)
  local teach_hold = O.split_learn and lines.input > 0 and brec and brec.sq and H.splitq.teaching_active and H.splitq.teaching_active(brec, line_side(lines, i), now)
  if (rec[7] or 0) >= M.quiet_after and not edge and not fed and not woke and not cp and not held_in and not teach_hold then
    -- (How long it may wait is worked out only for a lane that stands.)
    local quiet_ticks = quiet_for(brec, rec)
    if quiet_ticks > 0 and now - rec[6] < quiet_ticks then
      M.counts.quiet = M.counts.quiet + 1
      if H.mark then H.mark(key, "quiet") end
      return 0.5
    end
  end
  local n, p1, pn, total
  -- (two_call: not for a lane leading out or fed from outside, a belt woken under wake_strict, or an
  -- active near splitter input when hold_inputs is enabled so pn stays accurate for packed ID checks.)
  local strict_woke = O.wake_strict and woke
  local strict_pickup = strict_woke and brec and brec[11] == 2
  local skip_two = false
  if lines.input > 0 and not far then
    if i <= lines.input then
      skip_two = O.det_split or (fix and O.hold_inputs)
    elseif O.det_split then
      local rn = rec[1] or 0
      if rn > 1 then
        local rp1, rpn, rtot, rstack = rec[2] or -1, rec[3] or -1, rec[4] or 0, rec[18]
        if (rpn - rp1 ~= GAP * (rn - 1)) or type(rstack) ~= "number" or rstack <= 0 or rtot ~= rn * rstack then
          skip_two = true
        end
      end
    end
  end
  local f = H.fns(lines, i)
  if O.two_call and not edge_raw and not fed and not strict_woke and not skip_two then
    n, p1, pn, total = H.two_call_line(lines[i], rec, f, true)
  else
    n, p1, pn, total = H.check_line(lines[i], f)
  end
  M.counts.checked = M.counts.checked + 1
  if H.mark then
    local cause = edge_pass and "edge_pass" or leaving_hold and "release" or woke and "wake"
        or fed and "feed" or edge and "boundary" or held_in and "held_input"
        or teach_hold and "learn" or cp and (lines.input > 0 and "split_checkpoint" or "checkpoint")
        or lines.input > 0 and (i <= lines.input and "split_in" or "split_out")
        or handled and (handled == 2 and "pickup" or handled == 3 and "behind" or "drop") or "watch"
    H.mark(key, cause, n)
  end
  if brec then
    brec[13] = nil
  end
  -- (edge_flow: a lane leading out, registered for sampling every tick and marked moved, belt_sim_edge.lua.)
  if edge and H.edge.on() then
    H.edge.note(b, key, unit, i, n, p1)
  end
  local same = n == rec[1] and p1 == rec[2] and pn == rec[3] and total == rec[4]
  if same and n == 0 and strict_pickup then
    -- (wake_strict: emit empty sl on a woken pickup belt even if rec was already empty, so the client clears phantoms.)
    same = false
  end
  local extra = 0
  local shifted, sfu, sbu, checked_items = false, nil, nil, nil
  -- (At most every identity_ticks a lane, but every update for a lane leading out: its wall; wake_strict:
  -- any n >= 1 on a woken pickup belt checks front/back ids so single-item or unpacked swaps are caught.)
  -- A crossing can replace even a single item at the same position. Far splitters have
  -- no hints, and near single-item outputs are below the packed hint threshold.
  -- Check their IDs on existing visits within the extra read budget.
  local check_splitter_ids = fix and lines.input > 0 and (far or (i > lines.input and n == 1))
      and not (brec and brec.sq and H.splitq.quiet_lane(b, unit, i, lines))
  -- A fresh near-tier ID can already be stale on the first far visit.
  -- Verify a released splitter even if a single item still fills the same slot.
  if same and n > 0 and M.identity and (strict_pickup or leaving_hold or (pn - p1 == GAP * (n - 1)
      and (edge_raw or ((fed or woke or cp) and n > 1)
        or ((handled or check_splitter_ids) and now - (rec[12] or -1e9) >= M.identity_ticks and extra_left(b))))) then
    rec[12] = now
    if edge_raw then
      M.counts.identity_edge = (M.counts.identity_edge or 0) + 1
    end
    extra = n * H.ITEM_UNITS
    if not edge_raw and not fed and not woke and not cp then
      extra_spend(b, extra + H.CHECK_UNITS)
    end
    shifted, sfu, sbu, checked_items = front_moved(lines[i], rec, f, unit, i)
    same = not shifted
  elseif same and M.identity and p and lines.input > 0 and i > lines.input and n >= 2 and pn - p1 == GAP * (n - 1)
      and not ((fix or O.splitter_tier) and far) and n >= packed_n(rec) and hints_active() and hint_left(b) and not split_packed(b, unit, lines, line_side(lines, i)) then
    -- (crossings hints: a splitter's output packed with mixed items, unchanged by the cheap check, by its ids too:
    -- a packed flow a gap on looks the same. Shifted, its new ids are all that changes in its record, so do_step's
    -- sig_changed sends the side's sx and nothing else (no sl: the client simulates the flow itself). Under
    -- hint_units, their own share: never over the bound. Not edge, fed or woke: those take the
    -- identity branch above.)
    rec[12] = now
    extra = n * H.ITEM_UNITS
    hint_spend(b, extra + H.CHECK_UNITS)
    M.counts.hint_ids = (M.counts.hint_ids or 0) + 1
    shifted, sfu, sbu = front_moved(lines[i], rec, f, unit, i)
    if shifted then
      M.counts.hint_shifts = (M.counts.hint_shifts or 0) + 1
      rec[10], rec[11] = sfu, sbu
      rec[6], rec[7] = now, 0
      return H.CHECK_UNITS + extra
    end
  end
  -- (hold_inputs: a splitter's input as the client last had it; a packed one only by its ids too, as a
  -- lane flowing a whole gap between checks looks the same. Skipped on far splitters to avoid spam.)
  local hold = not ((fix or O.splitter_tier) and far) and same and O.hold_inputs and rec[14] and n > 0 and lines.input >= i
  local hold_ids = fix and (p1 <= GAP or (n >= 2 and pn - p1 == GAP * (n - 1)))
      or (n > 1 and pn - p1 == GAP * (n - 1))
  if hold and not shifted and hold_ids and rec[12] ~= now then
    if O.splitter_sleep and side_still and rec[12] and now - rec[12] < SPLIT_PC_TICKS then
      M.counts.split_id_skip = (M.counts.split_id_skip or 0) + 1
    else
      rec[12] = now
      extra = extra + n * H.ITEM_UNITS
      shifted, sfu, sbu, checked_items = front_moved(lines[i], rec, f, unit, i)
      if O.splitter_sleep and shifted and n >= packed_n(rec) and pn - p1 == GAP * (n - 1) then
        local side = line_side(lines, i)
        local _, _, o0, o1 = side_lines(lines, side)
        local lo0, lo1 = b.lanes[unit * LANE_KEYS + o0], b.lanes[unit * LANE_KEYS + o1]
        if ((lo0 and (lo0[1] or 0) > 0) or (lo1 and (lo1[1] or 0) > 0)) and split_packed(b, unit, lines, side) then
          rec[10], rec[11] = sfu, sbu
          if O.det_split then
            if keep_sxp_hold(b, brec, unit, lines, side, rec, now, p, side_still) then
              rec._spf_hold = now
            else
              rec[14] = nil
              rec._spf_hold = nil
            end
          end
          rec[6], rec[7] = now, 0
          M.counts.split_pack_flow = (M.counts.split_pack_flow or 0) + 1
          if H.mark then H.mark(key, "shift", n) end
          return H.CHECK_UNITS + extra
        end
      end
      same = not shifted
      hold = same
    end
  end
  if same then
    if edge and O.edge_flow_lean and H.edge.on() then
      H.edge.note_still(b, key)
    end
    local c = (rec[7] or 0) + 1
    rec[6], rec[7] = now, c
    -- Settled (unchanged at quiet_after checks running) after changing: read and sent once more. The
    -- client simulated it on from the reads made while it changed, each on a tick of its own, while
    -- the lanes round it were read on others; once it stands its last state goes, which nothing else
    -- would send (it no longer changes). With settled_flow_only (default on), skip that re-read when
    -- rec[14] says the lane's resting state was already sent by `sl`, still sending it after skip_flow
    -- (where rec[14] was cleared).
    if c == M.quiet_after and rec[8] and not (O.settled_flow_only and rec[14]) then
      M.counts.settled = (M.counts.settled or 0) + 1
      if O.det_split and O.det_fullread_opt and O.det_watched_opt and not b.recheck_all
          and (n == 0 or (rec[10] ~= nil and rec[11] ~= nil))
          and (n == 0 or (type(rec[17]) == "number" and rec[17] > 0 and type(rec[18]) == "number" and rec[18] > 0 and total == n * rec[18]))
          and topo_gen_valid(b, brec, rec, lines.v)
          and (n == 0 or not O.det_graduated_verify or l3_uniform_ok(lines[i], rec, n, f, total)) then
        emit_pc_light(p, key, rec, now, n, p1, pn, total)
        rec[7], rec[8] = c, nil
        M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
        if H.viewer_avoid then H.viewer_avoid(key, why_s, n) end
        return H.CHECK_UNITS + extra + (n > 0 and 1 or 0), 2, "jam"
      end
      local u = H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, why_s)
      if O.det_split then rec._topo_gen = lane_topo_sig(brec, rec, lines.v) end
      rec[7], rec[8] = c, nil
      return H.CHECK_UNITS + extra + u, 2, "jam"
    elseif c == M.quiet_after and rec[8] and H.cert and H.cert.on(b) then
      rec[8] = nil
    end
    -- Zero-API-cost `pc` drift check on near splitter outputs so client `BeltSim`/`BeltLattice`
    -- never leave a splitter output starving while its inputs are held by `sh`.
    if fix and not far and p and lines.input > 0 and i > lines.input and p.sent[key] ~= now
        and now - (rec[19] or -1e9) >= SPLIT_PC_TICKS and now - (rec[5] or -1e9) >= SPLIT_PC_TICKS then
      rec[19] = now
      M.counts.pc = M.counts.pc + 1
      local pc = p.pc
      local m = #pc
      pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] = S(key), S(now), S(n), S(p1), S(pn), 0, 0
      local pf = p.pf
      if pf then
        local pm = #pf
        pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] = S(key), S(now), S(total), S(-1), S(0)
      end
    end
    -- (sx_packed: a side going by packed rows sends no `sh`: the rows hold its fronts, and an `sh` after a packed flow
    -- the watch saw by its ids alone (no `sl`) would put back the lane as its last read had it, the crossed item too.)
    local rows = O.sx_packed and b.sxp and lines.input >= i and b.sxp[unit * 2 + line_side(lines, i)]
    if rows then
      M.counts.sxp_no_sh = (M.counts.sxp_no_sh or 0) + 1
    end
    if hold and p and p.sent[key] ~= now and not rows then
      -- sh opens a hold even on sides that never sent a packed row. Remember it per client until
      -- a row supersedes it or this splitter moves out of range of input identity checks.
      if brec and sxp_client() and hints_active() then
        brec[line_side(lines, i) == 0 and "sh0" or "sh1"] = true
      end
      M.counts.held = (M.counts.held or 0) + 1
      local sh = p.sh
      local m = #sh
      sh[m + 1], sh[m + 2] = S(key), S(now)
      if H.mark then H.mark(key, "hold", n) end
    end
    return H.CHECK_UNITS + extra
  end
  if H.anchor then
    H.anchor.wake_belt(b, unit)
  end
  -- Every item moved on the same way and nothing came or went: what the client simulates itself,
  -- not sent (in 2.1 a lane's items move on as one; an inserter's take or put changes the count or
  -- breaks the even shift).
  if M.skip_flow and not edge_raw and not fed and not strict_woke and n == rec[1] and total == rec[4] and p1 - rec[2] == pn - rec[3] and p1 < rec[2]
      and not skip_flow_blocked(b, brec, rec, lines, n, now, was_still) then
    M.counts.flow = M.counts.flow + 1
    rec[2], rec[3], rec[6], rec[7], rec[8], rec[14] = p1, pn, now, 0, true, nil
    return H.CHECK_UNITS
  end
  -- A lane leading out whose items only moved on alike (or, packed, a whole gap on: its front item
  -- left, one more came in at the back): its new wall is all the client needs (`ew`), the line behind
  -- following it there; a full read only when items came or went otherwise.
  if edge and M.edge_walls and ((n == rec[1] and total == rec[4] and p1 - rec[2] == pn - rec[3] and p1 < rec[2] and rec[10])
      or (shifted and sfu)) then
    if shifted then
      rec[10], rec[11] = sfu, sbu
      if H.edge.on() and H.edge.note_moved then
        H.edge.note_moved(b, key)
      end
    end
    rec[1], rec[2], rec[3], rec[4], rec[6], rec[7], rec[8], rec[14] = n, p1, pn, total, now, 0, true, nil
    if not edge_owned then
      M.counts.walls = (M.counts.walls or 0) + 1
      if p and p.sent[key] ~= now then
        p.sent[key] = now
        local ew = p.ew
        local m = #ew
        ew[m + 1], ew[m + 2], ew[m + 3], ew[m + 4] = S(key), S(now), S(rec[10]), S(p1)
        if H.mark then H.mark(key, "advance", n) end
      end
    end
    return H.CHECK_UNITS + extra
  end
  M.counts.changed = M.counts.changed + 1
  -- (1: items came or went, 3: they only moved otherwise.)
  local came = n ~= rec[1] or total ~= rec[4]
  if O.det_split and O.det_fullread_opt and O.det_watched_opt
      and not shifted and not came and lines.input == 0
      and not handled and not cp and not woke and not (brec and (brec[22] or brec[27]))
      and not skip_flow_blocked(b, brec, rec, lines, n, now, was_still)
      and not strict_pickup and not leaving_hold and not fed and not b.recheck_all
      and not (edge and not edge_owned and M.edge_walls and p1 >= (rec[2] or 0))
      and type(rec[17]) == "number" and rec[17] > 0 and type(rec[18]) == "number" and rec[18] > 0
      and topo_gen_valid(b, brec, rec, lines.v) then
    local dt = now - (rec[6] or now)
    local pred_ok = grad.predict_packed_match(rec, n, p1, pn, total, lines.v, dt, rec[9], nil, rec[12] == now)
    if pred_ok and (n == 0 or not O.det_graduated_verify or l3_uniform_ok(lines[i], rec, n, f, total)) then
      local prev_n, prev_p1 = rec[1], rec[2]
      rec[1], rec[2], rec[3], rec[4], rec[6], rec[7], rec[8], rec[14] = n, p1, pn, total, now, 0, true, nil
      if sfu ~= nil then
        rec[10], rec[11] = sfu, sbu
      elseif n == 0 or n ~= prev_n or p1 >= (prev_p1 or 0) then
        rec[10], rec[11] = nil, nil
      end
      local can_ew = edge and not edge_owned and M.edge_walls and type(rec[10]) == "number" and rec[10] > 0
      if can_ew then
        if p and p.sent[key] ~= now then
          p.sent[key] = now
          M.counts.walls = (M.counts.walls or 0) + 1
          local ew = p.ew
          local m = #ew
          ew[m + 1], ew[m + 2], ew[m + 3], ew[m + 4] = S(key), S(now), S(rec[10]), S(p1)
          if H.mark then H.mark(key, "advance", n) end
        end
      elseif now - (rec[19] or -1e9) >= SPLIT_PC_TICKS and now - (rec[5] or -1e9) >= SPLIT_PC_TICKS then
        emit_pc_light(p, key, rec, now, n, p1, pn, total)
      end
      local wake_kind = nil
      if not was_empty and n == 0 then
        wake_kind = "unblock"
      elseif was_empty and n > 0 and p1 <= GAP and pn >= (rec[9] or 256) - GAP - 8 and (n == 1 or pn - p1 == GAP * (n - 1)) then
        wake_kind = "jam"
      elseif was_still and not was_empty then
        wake_kind = "unblock"
      end
      M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
      if H.viewer_avoid then H.viewer_avoid(key, why_w, n) end
      return H.CHECK_UNITS + extra + (n > 0 and 1 or 0), came and 1 or 3, wake_kind
    end
  end
  local u = H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, why_w, checked_items)
  if O.det_split then rec._topo_gen = lane_topo_sig(brec, rec, lines.v) end
  rec[8] = true
  local wake_kind = nil
  if not was_empty and n == 0 then
    wake_kind = "unblock"
  elseif was_empty and n > 0 and p1 <= GAP and pn >= (rec[9] or 256) - GAP - 8 and (n == 1 or pn - p1 == GAP * (n - 1)) then
    wake_kind = "jam"
  elseif was_still and not was_empty then
    wake_kind = "unblock"
  end
  return H.CHECK_UNITS + extra + u, came and 1 or 3, wake_kind
end

-- Whether a belt's lanes hold an item within two gaps of where items come in (a packed line goes on
-- behind it).
local function full_back(b, unit)
  for i = 1, LANE_KEYS do
    local lr = b.lanes[unit * LANE_KEYS + i]
    if lr and lr[1] > 0 and lr[9] and lr[3] >= lr[9] - 128 then
      return true
    end
  end
  return false
end

local bm_key, bm_lr, bm_n, bm_p1, bm_pn, bm_tot = {}, {}, {}, {}, {}, {}

local function boundary_lanes_match(b, w, next_side, cause, settle_only)
  local rw = b.belts[w]
  if not (rw and rw[1] and rw[1].valid) or rw[23] or b.recheck_all then
    return false, 0
  end
  local belt_w = rw[1]
  local lines_w = H.lines_of(belt_w, w)
  local now = game.tick
  local cost = 0
  local bm_len = 0
  for li = 1, #lines_w do
    if next_side == nil or ((li - 1) % 2) == next_side then
      local key_w = w * LANE_KEYS + li
      local lr_w = b.lanes[key_w]
      if not lr_w then
        for idx = 1, bm_len do bm_lr[idx] = nil end
        return false, cost
      end
      if lr_w[5] ~= now then
        if (lr_w[1] or 0) ~= 0 and (type(lr_w[17]) ~= "number" or lr_w[17] <= 0 or type(lr_w[18]) ~= "number" or lr_w[18] <= 0) then
          for idx = 1, bm_len do bm_lr[idx] = nil end
          return false, cost
        end
        if not topo_gen_valid(b, rw, lr_w, lines_w.v) then
          for idx = 1, bm_len do bm_lr[idx] = nil end
          return false, cost
        end
        local n, p1, pn, total = grad.probe_l2(lines_w[li], H.fns(lines_w, li))
        cost = cost + H.CHECK_UNITS
        local matched
        if settle_only then
          matched = n == (lr_w[1] or 0) and p1 == (lr_w[2] or -1) and pn == (lr_w[3] or -1) and total == (lr_w[4] or 0)
        else
          local dt_w = now - (lr_w[6] or now)
          matched = grad.predict_packed_match(lr_w, n, p1, pn, total, lines_w.v, dt_w, lr_w[9])
        end
        if not matched then
          for idx = 1, bm_len do bm_lr[idx] = nil end
          return false, cost
        end
        if n > 0 and (type(lr_w[17]) ~= "number" or lr_w[17] <= 0 or type(lr_w[18]) ~= "number" or lr_w[18] <= 0 or total ~= n * lr_w[18]) then
          for idx = 1, bm_len do bm_lr[idx] = nil end
          return false, cost
        end
        if n > 0 and O.det_graduated_verify and not l3_uniform_ok(lines_w[li], lr_w, n, H.fns(lines_w, li), total) then
          for idx = 1, bm_len do bm_lr[idx] = nil end
          return false, cost
        end
        bm_len = bm_len + 1
        bm_key[bm_len] = key_w
        bm_lr[bm_len] = lr_w
        bm_n[bm_len] = n
        bm_p1[bm_len] = p1
        bm_pn[bm_len] = pn
        bm_tot[bm_len] = total
      end
    end
  end
  for idx = 1, bm_len do
    local lr_w = bm_lr[idx]
    bm_lr[idx] = nil
    local p1_v = bm_p1[idx]
    if lr_w[2] ~= p1_v then
      lr_w[14] = nil
    end
    lr_w[1], lr_w[2], lr_w[3], lr_w[4], lr_w[6] = bm_n[idx], p1_v, bm_pn[idx], bm_tot[idx], now
    M.counts.det_reads_avoided = (M.counts.det_reads_avoided or 0) + 1
    if H.viewer_avoid then
      H.viewer_avoid(bm_key[idx], cause, bm_n[idx])
    end
  end
  return true, cost
end

local function step_next_side(r, rw, side)
  if side == nil or not (r and rw) then
    return nil
  end
  if r[14] == "splitter" or r[14] == "lane-splitter" or rw[14] == "splitter" or rw[14] == "lane-splitter" then
    return nil
  end
  local cur_dir = r[25] or (r[1] and r[1].valid and r[1].direction)
  local nxt_dir = rw[25] or (rw[1] and rw[1].valid and rw[1].direction)
  if cur_dir and nxt_dir and cur_dir == nxt_dir then
    return side
  end
  return nil
end

local catch_up
local rr_seen = {}
local rr_seen_list = {}
local rr_cur_u, rr_cur_s = {}, {}
local rr_nxt_u, rr_nxt_s = {}, {}

-- (As H.clear_marks, belt_sim_read.lua.)
local function clear_seen()
  for i = #rr_seen_list, 1, -1 do
    rr_seen[rr_seen_list[i]] = nil
    rr_seen_list[i] = nil
  end
end

local function read_run_up(b, p, u, depth, side, tail_opt, seen_n)
  local r = b.belts[u]
  if not r or rr_seen[u] then
    return 0, seen_n
  end
  if depth > H.SETTLE_DEPTH then
    if tail_opt then
      if H.mark_wake_side then
        H.mark_wake_side(b, u, side)
      else
        b.wake[u] = true
      end
    end
    return 0, seen_n
  end
  rr_seen[u] = true
  seen_n = seen_n + 1
  rr_seen_list[seen_n] = u
  local units = 0
  if tail_opt then
    local ok, probe_u = boundary_lanes_match(b, u, side, "settle", true)
    units = units + probe_u
    if not ok then
      units = units + H.catch_up(b, u, 0, p, 0, side, true)
    end
  else
    units = units + H.catch_up(b, u, 0, p, 0, nil, true)
  end
  if full_back(b, u) then
    for _, w in ipairs(r[8] or EMPTY_T) do
      local rw = b.belts[w]
      local ns = tail_opt and step_next_side(r, rw, side) or nil
      local du
      du, seen_n = read_run_up(b, p, w, depth + 1, ns, tail_opt, seen_n)
      units = units + du
    end
  end
  return units, seen_n
end

-- The packed line behind a belt (the belts feeding it as far back as their lanes are full at the
-- back, at most SETTLE_DEPTH), read again. Returns the units.
local function read_run(b, unit, p, only_side)
  local rec = b.belts[unit]
  local units = 0
  local tail_opt = O.det_split and O.det_fullread_opt and O.det_tail_opt
  rr_seen[unit] = true
  rr_seen_list[1] = unit
  local seen_n = 1
  if full_back(b, unit) then
    for _, u in ipairs(rec[8] or EMPTY_T) do
      local ru = b.belts[u]
      local ns = tail_opt and step_next_side(rec, ru, only_side) or nil
      local du
      du, seen_n = read_run_up(b, p, u, 1, ns, tail_opt, seen_n)
      units = units + du
    end
  end
  for si = 1, seen_n do
    rr_seen[rr_seen_list[si]] = nil
    rr_seen_list[si] = nil
  end
  return units
end

-- A watched belt settled: the belts it feeds, and the packed line behind it, read once more: what
-- the client's simulation did with the items moving across their ends while they changed (a
-- splitter's turns, a take near the front) shows there, and a packed line standing behind a belt is
-- moved by nothing else. Returns the units.
local function settle_around(b, unit, p, only_side)
  local rec = b.belts[unit]
  local units = 0
  local c0 = H.set_cause("settle")
  local tail_opt = O.det_split and O.det_fullread_opt and O.det_tail_opt
  for _, u in ipairs(rec[7] or EMPTY_T) do
    if tail_opt then
      local ru = b.belts[u]
      local ns = step_next_side(rec, ru, only_side)
      local ok, probe_u = boundary_lanes_match(b, u, ns, "settle", true)
      units = units + probe_u
      if not ok then
        units = units + H.catch_up(b, u, 0, p, 0, ns, true)
      end
    else
      units = units + H.catch_up(b, u, 0, p, 0, nil, true)
    end
  end
  units = units + read_run(b, unit, p, only_side)
  H.set_cause(c0)
  return units
end

-- A packed run goes on across a belt's front (a lane's front item within a gap of its exit, its
-- items a gap apart) or its back (its back item within a gap of its entry), by its lanes' records.
-- (RUN_SLACK: the client's PACK_SLACK, how far over a gap packed items may be and still move as one.)
local function packed_at(b, unit, front, only_side)
  for i = 1, LANE_KEYS do
    if only_side == nil or ((i - 1) % 2) == only_side then
      local lr = b.lanes[unit * LANE_KEYS + i]
      if lr and lr[1] > 0 and lr[3] - lr[2] <= (GAP + H.RUN_SLACK) * (lr[1] - 1) then
        if front and lr[2] < GAP + H.RUN_SLACK then
          return true
        elseif not front and lr[9] and lr[3] > lr[9] - GAP - H.RUN_SLACK then
          return true
        end
      end
    end
  end
  return false
end

-- A lane read again: the packed run it belongs to read on the same tick, ahead (the belts it feeds,
-- on while the run goes on across their fronts) and behind (the belts feeding it, on while it goes on
-- across their backs), at most M.run_belts belts each way. The client moves a read's packed run
-- with it; read whole, it replaces the run. Returns the units.
local function rr_walk(b, unit, p, field, front, only_side, single, tail_opt)
  rr_seen[unit] = true
  rr_seen_list[1] = unit
  local seen_n = 1
  local cur_n = 1
  rr_cur_u[1] = unit
  rr_cur_s[1] = single and only_side or nil
  local units = 0
  local now = game.tick
  for hop = 1, M.run_belts do
    local nxt_n = 0
    for ci = 1, cur_n do
      local v, v_side = rr_cur_u[ci], rr_cur_s[ci]
      local rec = b.belts[v]
      if rec and packed_at(b, v, front, v_side) then
        local cur_dir = v_side ~= nil and (rec[25] or (rec[1].valid and rec[1].direction)) or nil
        local cur_sp = v_side ~= nil and (rec[14] == "splitter" or rec[14] == "lane-splitter") or false
        for _, w in ipairs(rec[field] or EMPTY_T) do
          local rw = b.belts[w]
          if not rr_seen[w] and rw then
            rr_seen[w] = true
            seen_n = seen_n + 1
            rr_seen_list[seen_n] = w
            local next_side = nil
            if v_side ~= nil and not cur_sp and rw[14] ~= "splitter" and rw[14] ~= "lane-splitter"
                and (rw[25] or (rw[1].valid and rw[1].direction)) == cur_dir then
              next_side = v_side
            end
            -- (grp_norun, belt-predict P7) Not read inside a settled group a verifying client checks; walked on.
            if O.grp_norun and H.group_read.quiet_unit(b, w, now) then
              M.counts.run_grp_skipped = (M.counts.run_grp_skipped or 0) + 1
              nxt_n = nxt_n + 1
              rr_nxt_u[nxt_n], rr_nxt_s[nxt_n] = w, next_side
            elseif tail_opt then
              local ok, probe_u = boundary_lanes_match(b, w, next_side, "run", false)
              units = units + probe_u
              if not ok then
                units = units + H.catch_up(b, w, 0, p, 0, next_side, true)
                nxt_n = nxt_n + 1
                rr_nxt_u[nxt_n], rr_nxt_s[nxt_n] = w, next_side
              end
            else
              units = units + H.catch_up(b, w, 0, p, 0, next_side, true)
              nxt_n = nxt_n + 1
              rr_nxt_u[nxt_n], rr_nxt_s[nxt_n] = w, next_side
            end
          end
        end
      end
    end
    if nxt_n == 0 then
      break
    end
    if hop == M.run_belts and tail_opt then
      for ni = 1, nxt_n do
        local v, v_side = rr_nxt_u[ni], rr_nxt_s[ni]
        local rec = b.belts[v]
        if rec and packed_at(b, v, front, v_side) then
          for _, w in ipairs(rec[field] or EMPTY_T) do
            if not rr_seen[w] and b.belts[w] then
              if H.mark_wake_side then
                H.mark_wake_side(b, w, nil)
              else
                b.wake[w] = true
              end
            end
          end
        end
      end
      break
    end
    for ni = 1, nxt_n do
      rr_cur_u[ni], rr_cur_s[ni] = rr_nxt_u[ni], rr_nxt_s[ni]
    end
    cur_n = nxt_n
  end
  for si = 1, seen_n do
    rr_seen[rr_seen_list[si]] = nil
    rr_seen_list[si] = nil
  end
  return units
end

local function read_runs(b, unit, ahead, behind, p, only_side)
  if M.run_belts <= 0 then
    return 0
  end
  local units = 0
  local r0, c0 = M.counts.read, H.set_cause("run")
  local tail_opt = O.det_split and O.det_fullread_opt and O.det_tail_opt
  local single = (O.bre_single_lane or tail_opt) and only_side ~= nil
  if ahead then
    units = units + rr_walk(b, unit, p, 7, true, only_side, single, tail_opt)
  end
  if behind then
    units = units + rr_walk(b, unit, p, 8, false, only_side, single, tail_opt)
  end
  M.counts.r_run = (M.counts.r_run or 0) + M.counts.read - r0
  H.set_cause(c0)
  return units
end

local function get_stack_quality(st)
  local q = st.quality
  if q == nil then
    return nil
  end
  if type(q) == "string" then
    return q
  end
  return q.name
end

local function slot_sig(name, cnt, qual)
  if (cnt == nil or cnt == 1) and (qual == nil or qual == "normal") then
    return name
  end
  if qual == nil or qual == "normal" then
    return name .. "\1" .. tostring(cnt)
  end
  return name .. "\1" .. tostring(cnt) .. "\1" .. qual
end

local function read_line_slot(line, idx)
  local stk = line[idx]
  if not (stk and stk.valid_for_read) then
    return nil, nil, nil
  end
  local okq, qn = pcall(get_stack_quality, stk)
  return stk.name, stk.count or 1, (okq and qn) or "normal"
end

local function sig_matches_rec(rec, n, total)
  local sig = rec._mid_sig
  return type(sig) == "table"
      and rec._mid_t == rec[5]
      and rec._mid_n == n
      and rec._mid_tot == total
      and rec._mid_fu == rec[10]
      and rec._mid_bu == rec[11]
      and sig[n] ~= nil
end

local function cache_mid_sig(rec, contents, total)
  local cn = #contents
  if cn <= 0 then
    rec._mid_sig, rec._mid_t = nil, nil
    return false
  end
  local ordered = true
  local prev_p = -1e9
  for k = 1, cn do
    local cp = contents[k].position or 0
    if cp < prev_p then
      ordered = false
      break
    end
    prev_p = cp
  end
  local order
  if not ordered then
    order = {}
    for k = 1, cn do
      order[k] = k
    end
    table.sort(order, function(a, b)
      return (contents[a].position or 0) < (contents[b].position or 0)
    end)
  end
  local first_it = ordered and contents[1] or contents[order[1]]
  local last_it = ordered and contents[cn] or contents[order[cn]]
  if not (first_it and last_it) or first_it.unique_id ~= rec[10] or last_it.unique_id ~= rec[11] then
    rec._mid_sig, rec._mid_t = nil, nil
    return false
  end
  local sig = rec._mid_sig
  if type(sig) ~= "table" then
    sig = {}
    rec._mid_sig = sig
  end
  local old_len = #sig
  for k = 1, cn do
    local item = ordered and contents[k] or contents[order[k]]
    local st = item.stack
    if not (st and st.valid_for_read) then
      rec._mid_sig, rec._mid_t = nil, nil
      return false
    end
    local okq, qn = pcall(get_stack_quality, st)
    sig[k] = slot_sig(st.name, st.count or 1, (okq and qn) or "normal")
  end
  for k = cn + 1, old_len do
    sig[k] = nil
  end
  rec._mid_t = rec[5]
  rec._mid_n = cn
  rec._mid_tot = total
  rec._mid_fu = rec[10]
  rec._mid_bu = rec[11]
  return true
end

-- A drift check of every lane of a belt (`pc`). (A watched belt's (drift_watched) last check stays as its
-- own checks left it: their quiet turns go by it.)
local function drift_check(b, belt, unit, p, force_pu)
  -- (grp_nopc, belt-predict P7) A belt inside a settled group whose summaries a verifying client gets: no check.
  if not force_pu and O.grp_nopc and H.group_read.quiet_unit(b, unit, game.tick) then
    M.counts.pc_grp_skipped = (M.counts.pc_grp_skipped or 0) + 1
    return 0
  end
  local lines = H.lines_of(belt, unit)
  -- (lane_next: each lane's next as the client was told, looked at too: a table look a lane.)
  local units = H.next_check(b, unit, p, "next_fix")
  local now = game.tick
  local unwatched = not b.wset[unit] or (ins_driven() and (b.belts[unit] or {})[16])
  -- (quiet_pc: nothing touched it since its last check: twice as long to the next, up to quiet_pc_max ticks.)
  local br = b.belts[unit]
  if not force_pu and br and (O.drift_ins_quiet and unwatched or not b.wset[unit]) then
    if O.quiet_pc and br.ql and now > br.ql and not (O.drift_ins_quiet and (b.wake[unit] or (O.wake_strict and br[11] == 2))) then
      br.qw = math.min(tonumber(O.quiet_pc_max) or 0, 2 * (now - br.ql))
    end
    br.ql = now
  end
  for i = 1, #lines do
    local key = unit * LANE_KEYS + i
    local rec = b.lanes[key]
    -- (split_quiet: a settled splitter side's lane gets no drift check either.)
    if not force_pu and rec and lines.input > 0 and H.splitq.quiet_lane(b, unit, i, lines) then
      M.counts.sq_pc_skipped = (M.counts.sq_pc_skipped or 0) + 1
      if H.mark then H.mark(key, "quiet_split") end
      rec = nil
    end
    if rec and rec[5] ~= now then
      local f = H.fns(lines, i)
      local n, p1, pn, total = H.check_line(lines[i], f)
      if H.mark then H.mark(key, force_pu and "cert_drift" or "drift", n) end
      units = units + H.CHECK_UNITS
      M.counts.pc = M.counts.pc + 1
      if b.wset[unit] then
        M.counts.pc_watched = (M.counts.pc_watched or 0) + 1
      end
      if unwatched then
        rec[6] = now
      end
      if H.anchor and (rec[1] ~= n or rec[2] ~= p1 or rec[3] ~= pn or rec[4] ~= total) then
        H.anchor.wake_belt(b, unit)
      end
      -- A packed lane: its front and back items' ids too (`pu`), the only way a lane the client has
      -- a whole gap off shows. Whenever detailed contents are read (packed path, or rotating n >= 3
      -- lanes under spare extra_units), also emit the 31-bit interior fingerprint (`pf` hash);
      -- otherwise for n >= 3 perform one cheap interior position probe (`pf` mid_pos).
      local fu, bu = 0, 0
      local want_pf = (p and p.pf ~= nil) or (not p and (O.pf_verify ~= false) and (not transport.binary(2) or transport.binary(10)))
      local mid_pos, hash = -1, 0
      local packed = n > 0 and pn - p1 == GAP * (n - 1)
      local is_settled_packed = packed and not force_pu and not O.pc_ids
          and rec[1] == n and rec[2] == p1 and rec[3] == pn and rec[4] == total
          and rec[10] ~= nil and rec[11] ~= nil
          and (not H.cur_topo_of or rec._topo == nil or rec._topo == H.cur_topo_of(b, br))
      local settled_unchanged = O.settled_packed_noread and is_settled_packed
      local read_packed = packed and M.identity and (force_pu or O.pc_ids or (not settled_unchanged and extra_left(b)))
      local fp_cost = H.CHECK_UNITS + n * H.ITEM_UNITS
      local read_cost = n * H.ITEM_UNITS
      local spare = H.x_ok ~= false and (M.extra_units - (b.round and b.round.x or 0)) or 0
      local read_rot = want_pf and not read_packed and n >= 3 and M.identity and not b.thin
          and (force_pu or (not settled_unchanged and (b.count + key) % 8 == 0 and spare >= read_cost + fp_cost))
      local mid_mismatch = false
      local sig_seed = false
      local uni_id, uni_cnt = rec[17], rec[18]
      local uni_name = (type(uni_id) == "number" and uni_id > 0 and type(uni_cnt) == "number" and uni_cnt > 0 and total == n * uni_cnt)
          and registry.item_name(uni_id) or nil
      -- The item the client compares `mid_pos` with: by the check's tick, as everywhere (lines_v2_wire.cpp pf_check_matches).
      local mid_rot = now + key
      if not read_packed and not read_rot and want_pf and n >= 3 then
        units = units + 1
        local gip = f and f[2] or lines[i].get_item_position
        local mid_idx = 2 + (mid_rot % (n - 2))
        -- A settled lane is looked at by turns of its own, every update another item (ticks 6 apart would always give
        -- the same of two); packed as it is, the client's item then stands where its place in the row says.
        local look_idx = settled_unchanged and 2 + (((b and b.count or now) + key) % (n - 2)) or mid_idx
        mid_pos = H.fixed(gip(look_idx))
        if H.mark then H.mark(key, "middle", n) end
        if settled_unchanged then
          if mid_pos ~= p1 + GAP * (look_idx - 1) then
            mid_mismatch = true
          else
            mid_pos = p1 + GAP * (mid_idx - 1)
            local slot_r = (rec._mid_rot or 0) % (n - 2)
            local slot_idx = 2 + slot_r
            if uni_name then
              rec._mid_rot = (slot_r + 1) % (n - 2)
              units = units + 1
              local ok_s, sn, sc, sq = pcall(read_line_slot, lines[i], slot_idx)
              if not ok_s or sn ~= uni_name or sc ~= uni_cnt or sq ~= "normal" then
                mid_mismatch = true
              end
            elseif sig_matches_rec(rec, n, total) then
              rec._mid_rot = (slot_r + 1) % (n - 2)
              units = units + 1
              local ok_s, sn, sc, sq = pcall(read_line_slot, lines[i], slot_idx)
              if not ok_s or not sn or slot_sig(sn, sc, sq) ~= rec._mid_sig[slot_idx] then
                mid_mismatch = true
              end
            else
              sig_seed = true
            end
          end
          if mid_mismatch then
            read_packed = M.identity
            if H.anchor then H.anchor.wake_belt(b, unit) end
          end
        end
      end
      if read_packed or read_rot or sig_seed or mid_mismatch then
        if sig_seed and M.identity then
          read_packed = true
        end
        local dc_cause = (read_packed or sig_seed or mid_mismatch) and "pc_ids" or "pc_rot"
        local contents = H.get_dc and H.get_dc(key, lines[i], f, dc_cause) or (f and f[3]() or lines[i].get_detailed_contents())
        if write.bytes.on then
          write.count_read(dc_cause)
          if is_settled_packed and not mid_mismatch and not sig_seed then
            write.count_cause(read_packed and "dc_packed_interior" or "dc_rot_interior")
          end
        end
        units = units + n * H.ITEM_UNITS
        if read_rot or (not O.pc_ids and not force_pu) then
          extra_spend(b, n * H.ITEM_UNITS)
        end
        local cn = #contents
        if H.mark then H.mark(key, "fingerprint", cn) end
        local sig_ok = true
        if O.settled_packed_noread and not mid_mismatch and is_settled_packed and cn == n and not uni_name then
          sig_ok = cache_mid_sig(rec, contents, total)
        end
        if read_packed then
          -- (As text; 0, a number, where the lane isn't packed: emit tells them apart by it.)
          fu = contents[1] and S(contents[1].unique_id) or 0
          bu = contents[cn] and S(contents[cn].unique_id) or 0
        end
        if want_pf and cn >= 3 then
          local mid_idx = 2 + (mid_rot % (cn - 2))
          mid_pos = H.fixed(contents[mid_idx].position)
        end
        if want_pf and cn > 0 and (force_pu or mid_mismatch or not sig_ok or (H.x_ok ~= false and
            (b.round and b.round.x or 0) + fp_cost <= M.extra_units)) then
          hash = fp_hash(contents, lines[i], f, total)
          units = units + fp_cost
          extra_spend(b, fp_cost)
        end
      end
      if p then
        local pc = p.pc
        local m = #pc
        pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] = S(key), S(now), S(n), S(p1), S(pn), fu, bu
        local pf = p.pf
        if pf then
          local pm = #pf
          pf[pm + 1], pf[pm + 2], pf[pm + 3], pf[pm + 4], pf[pm + 5] = S(key), S(now), S(total), S(mid_pos), S(hash)
        end
      end
    end
  end
  return units
end

---------------------------------------------------------------------------------------------
-- The scan: the square's belts by ring, nearest first.
--
-- bs.scan = {fx, fy, r, tick, ents, units, xs, ys, rings, first (ring -> index of its first belt),
-- n, idx (unit -> index)}; bs.scanning, one being made.

-- (full_area off.) The client's cap (`bfar` m: items + lanes), its edge holding still: kept while the
-- rings inside it hold up to KEEP times the cap, grown again only once they hold less than GROW times
-- it; belts more than DROP rings past it dropped.

local function quiet_due(rec, now)
  local gap = now - (rec.qt or now)
  rec.qt = now
  if not (rec.qw and rec.ql) then
    return true
  end
  if now - rec.ql + gap > rec.qw then
    return true
  end
  M.counts.pc_quiet = (M.counts.pc_quiet or 0) + 1
  return false
end

-- Drift checks' bands of rings {from, to, how many times pc_every apart} (drift_far), and without it.

-- The watched belts in the order they are checked (input spots first, then nearest first: the
-- scan's order, so the reads for accuracy alone (extra_units) go where the player is looking before
-- they run out), with those fed from outside what is sent when feed_edges is off. Kept in storage
-- and sorted again only when a belt was loaded or dropped or a scan taken (bs.wver): sorting every
-- update cost more than the checks themselves at 160 tiles.
local function watch_order(b)
  local c = b.wcache
  local nosort = O.watch_nosort
  -- (watch_nosort: by wlver, raised only when the watched set, a watched belt's spot or the scan changed;
  -- wver, raised by every belt loaded or dropped, made it again on every update of a walk.)
  local ver = nosort and -(b.wlver or 0) - 1 or (b.wver or 0)
  -- (ins_driven: the belts watched for inserters alone left out; their inserters' checks read them.)
  local driven = ins_driven()
  local fix = perf.on("splitter_fix")
  local sr = fix and options.screen_ring() or 0
  if c and c.ver == ver and c.fe == O.feed_edges and c.inf == O.inputs_first and c.ins == driven and c.sr == sr then
    return c.list
  end
  if nosort then
    -- Spots (and on-screen splitters under `splitter_fix`) first, then the rest, each nearest first.
    local idx = b.scan and b.scan.idx
    local rings = b.scan and b.scan.rings
    local units = b.scan and b.scan.units
    local spot = O.inputs_first
    local belts = b.belts
    local si, so, ri, ro = {}, {}, {}, {}
    local function add(u)
      local r = belts[u]
      local j = idx and idx[u]
      local bt = r and r[14]
      local on_sp = fix and j and rings and rings[j] < sr and (bt == "splitter" or bt == "lane-splitter")
      -- (Without a scan, by unit number alone, as the sort below.)
      local first = not idx or not spot or (r and r[12]) or on_sp
      if j then
        local t = first and si or ri
        t[#t + 1] = j
      else
        local t = first and so or ro
        t[#t + 1] = u
      end
    end
    for unit in pairs(b.wset) do
      if not (driven and belts[unit] and belts[unit][16]) then
        add(unit)
      end
    end
    if not O.feed_edges then
      for unit in pairs(b.iset) do
        if not b.wset[unit] then
          add(unit)
        end
      end
    end
    table.sort(si)
    table.sort(so)
    table.sort(ri)
    table.sort(ro)
    local w = {}
    for _, j in ipairs(si) do
      w[#w + 1] = units[j]
    end
    for _, u in ipairs(so) do
      w[#w + 1] = u
    end
    for _, j in ipairs(ri) do
      w[#w + 1] = units[j]
    end
    for _, u in ipairs(ro) do
      w[#w + 1] = u
    end
    b.wcache = { ver = ver, fe = O.feed_edges, inf = O.inputs_first, ins = driven, sr = sr, list = w }
    return w
  end
  local w = {}
  for unit in pairs(b.wset) do
    local r = b.belts[unit]
    if not (driven and r and r[16]) then
      w[#w + 1] = unit
    end
  end
  if not O.feed_edges then
    for unit in pairs(b.iset) do
      if not b.wset[unit] then
        w[#w + 1] = unit
      end
    end
  end
  local sc0 = b.scan
  local order = sc0 and sc0.idx
  local rings0 = sc0 and sc0.rings
  if order then
    -- (Sort keys worked out once, not in the comparison.)
    local big = math.huge
    local belts = b.belts
    local spot = O.inputs_first
    local key = {}
    for _, u in ipairs(w) do
      local r = belts[u]
      local j = order[u]
      local bt = r and r[14]
      local on_sp = fix and j and rings0 and rings0[j] < sr and (bt == "splitter" or bt == "lane-splitter")
      key[u] = ((spot and not ((r and r[12]) or on_sp)) and 1e9 or 0) + (j or 5e8)
    end
    table.sort(w, function(x, y)
      local kx, ky = key[x], key[y]
      if kx ~= ky then
        return kx < ky
      end
      return x < y
    end)
  else
    table.sort(w)
  end
  b.wcache = { ver = ver, fe = O.feed_edges, inf = O.inputs_first, ins = driven, sr = sr, list = w }
  return w
end

-- (sx_turns) The watched belts of this update, `list` (watch_order's order: the input spots and the splitters on screen,
-- then the rest), going on where the last update's queue stopped (b.wleft): what it didn't get to comes first, then the
-- others of the same part. Started from the nearest every time, a queue cut by the work budget or a scan never got to the
-- farther splitters for as long as that lasted. The same list when the last update got through.
local function watch_turn(b, list)
  local left = b.wleft
  if not left or (tonumber(O.sx_turns) or 0) <= 1 then
    b.wleft = nil
    return list
  end
  local at = nil
  for k = 1, #list do
    if list[k] == left then
      at = k
      break
    end
  end
  if not at or at == 1 then
    return list
  end
  local sc, belts = b.scan, b.belts
  local sr = perf.on("splitter_fix") and options.screen_ring() or 0
  local nf = 0
  for k = 1, #list do
    local r = belts[list[k]]
    local j = sc and sc.idx and sc.idx[list[k]]
    local first = r and (r[12] or (j and sc.rings and sc.rings[j] < sr and (r[14] == "splitter" or r[14] == "lane-splitter")))
    if not first then
      break
    end
    nf = k
  end
  local out = {}
  local function put(x, y)
    for k = x, y do
      out[#out + 1] = list[k]
    end
  end
  if at <= nf then
    put(at, nf)
    put(1, at - 1)
    put(nf + 1, #list)
  else
    put(1, nf)
    put(at, #list)
    put(nf + 1, at - 1)
  end
  M.counts.watch_turns = (M.counts.watch_turns or 0) + 1
  return out
end

-- far_tier: the watched belts and actors (inserters, drills) split by their ring (far_ring): {near_w, near_a,
-- kinds, units (the far ones, actor before its belt, nearest first), i (the cursor, carried across updates)},
-- made again when the watched list, the actors' list or the scan changed, at most every FAR_REBUILD updates
-- for the same scan (an actor or watched belt new meanwhile waits that long for its first check). In
-- storage (bs.ft), from the scan and the lists.
local function far_split(b, w)
  local ft = b.ft
  local sc = b.scan
  local _, edge = options.effective_far_tier()
  local fix = perf.on("splitter_fix")
  local key = (b.wlver or 0) .. ":" .. #b.alist .. ":" .. edge .. ":" .. tostring(O.inputs_first) .. ":" .. #w .. ":" .. tostring(fix)
  if ft and ft.scan == sc.tick and ft.edge == edge and (ft.key == key or b.count - ft.built < H.FAR_REBUILD) then
    return ft
  end
  local idx, rings = sc.idx, sc.rings
  local near_split, near_w, near_a = {}, {}, {}
  local far_b, far_a = {}, {}
  local jmin, jmax = math.huge, 0
  for _, u in ipairs(w) do
    local j = idx[u]
    if j and rings[j] >= edge then
      local slot = far_b[j]
      if slot == nil then
        far_b[j] = u
      elseif type(slot) == "number" then
        far_b[j] = { slot, u }
      else
        slot[#slot + 1] = u
      end
      if j < jmin then jmin = j end
      if j > jmax then jmax = j end
    elseif fix then
      local br = b.belts[u]
      local bt = br and br[14]
      if bt == "splitter" or bt == "lane-splitter" then
        near_split[#near_split + 1] = u
      else
        near_w[#near_w + 1] = u
      end
    else
      near_w[#near_w + 1] = u
    end
  end
  if fix and #near_split > 0 then
    for _, u in ipairs(near_w) do
      near_split[#near_split + 1] = u
    end
    near_w = near_split
  end
  if O.inputs_first then
    for _, u in ipairs(b.alist) do
      local a = b.actors[u]
      if a then
        local j1, j2 = a[2] and idx[a[2]], a[3] and idx[a[3]]
        local j = j1 and j2 and math.min(j1, j2) or j1 or j2
        if j and rings[j] >= edge then
          local slot = far_a[j]
          if slot == nil then
            far_a[j] = u
          elseif type(slot) == "number" then
            far_a[j] = { slot, u }
          else
            slot[#slot + 1] = u
          end
          if j < jmin then jmin = j end
          if j > jmax then jmax = j end
        else
          near_a[#near_a + 1] = u
        end
      end
    end
  end
  local kinds, units = {}, {}
  for j = jmin, jmax do
    local sa = far_a[j]
    if sa then
      if type(sa) == "number" then
        kinds[#kinds + 1] = 7
        units[#units + 1] = sa
      else
        table.sort(sa)
        for _, u in ipairs(sa) do
          kinds[#kinds + 1] = 7
          units[#units + 1] = u
        end
      end
    end
    local sb = far_b[j]
    if sb then
      if type(sb) == "number" then
        kinds[#kinds + 1] = 3
        units[#units + 1] = sb
      else
        table.sort(sb)
        for _, u in ipairs(sb) do
          kinds[#kinds + 1] = 3
          units[#units + 1] = u
        end
      end
    end
  end
  local i = ft and ft.i or 1
  b.ft = { key = key, edge = edge, scan = sc.tick, built = b.count, near_w = near_w, near_a = near_a, kinds = kinds, units = units,
    i = #units > 0 and (i - 1) % #units + 1 or 1 }
  M.counts.far_lists = (M.counts.far_lists or 0) + 1
  return b.ft
end

---------------------------------------------------------------------------------------------
-- Full-view bands (fs_bands, options.fs_geometry): the watched belts and the actors split by their distance from
-- the client's focus now (max(|dx|, |dy|) of the belt; an actor by its nearer belt). Band 0 keeps the watched
-- belts' order (watch_order) and the actors' (bs.alist) and is checked whole every update, as without full-view;
-- each band k >= 1 is a list (its actors, then its watched belts, each in that order: nearest first) with a cursor
-- carried across updates, of which an update checks size / its period (M.tick, segment 10). In storage (bs.fsb),
-- made again when the watched set, the actors, the scan or the bands' sizes changed, or the focus moved a sixth
-- of a band (a belt coming into band 0 from far gets its band on that move: the plan's band sweep).

-- A belt's distance from the focus (0 for one unknown).
local function fs_dist(b, u, fx, fy)
  local r = b.belts[u]
  if not (r and type(r[2]) == "number" and type(r[3]) == "number") then
    return 0
  end
  local dx, dy = r[2] - fx, r[3] - fy
  return math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy)
end

-- A belt's band now (0 under no full-view bands).
local function fs_band_of_unit(b, u)
  if not H.fs then
    return 0
  end
  local f = storage.f3d.focus
  local near, width = options.fs_geometry()
  return options.fs_band_of(fs_dist(b, u, f.x, f.y), near, width)
end

local function fs_split(b, w)
  local f = storage.f3d.focus
  local near, width = options.fs_geometry()
  local fb = b.fsb
  local sc = b.scan
  local fix = perf.on("splitter_fix")
  local key = (b.wlver or 0) .. ":" .. #b.alist .. ":" .. near .. ":" .. width .. ":" .. tostring(O.inputs_first) .. ":"
    .. #w .. ":" .. tostring(fix)
  local move = math.max(4, floor(width / 6))
  if fb and fb.key == key and fb.scan == (sc and sc.tick) and math.abs(fb.fx - f.x) < move and math.abs(fb.fy - f.y) < move then
    return fb
  end
  local fx, fy = f.x, f.y
  local near_w, near_a = {}, {}
  local fa, fw = {}, {}
  local top = 0
  for _, u in ipairs(w) do
    local k = options.fs_band_of(fs_dist(b, u, fx, fy), near, width)
    if k == 0 then
      near_w[#near_w + 1] = u
    else
      local t = fw[k]
      if not t then
        t = {}
        fw[k] = t
      end
      t[#t + 1] = u
      if k > top then
        top = k
      end
    end
  end
  if O.inputs_first then
    for _, u in ipairs(b.alist) do
      local a = b.actors[u]
      if a then
        local k
        for x = 2, 3 do
          if a[x] and b.belts[a[x]] then
            local kx = options.fs_band_of(fs_dist(b, a[x], fx, fy), near, width)
            k = k and math.min(k, kx) or kx
          end
        end
        k = k or 0
        if k == 0 then
          near_a[#near_a + 1] = u
        else
          local t = fa[k]
          if not t then
            t = {}
            fa[k] = t
          end
          t[#t + 1] = u
          if k > top then
            top = k
          end
        end
      end
    end
  end
  local bands = {}
  for k = 1, top do
    local kinds, units = {}, {}
    for _, u in ipairs(fa[k] or {}) do
      kinds[#kinds + 1] = 7
      units[#units + 1] = u
    end
    for _, u in ipairs(fw[k] or {}) do
      kinds[#kinds + 1] = 3
      units[#units + 1] = u
    end
    local old = fb and fb.bands and fb.bands[k]
    local i = old and old.i or 1
    bands[k] = { kinds = kinds, units = units, i = #units > 0 and (i - 1) % #units + 1 or 1 }
  end
  b.fsb = { key = key, scan = sc and sc.tick, fx = fx, fy = fy, near = near, width = width, near_w = near_w,
    near_a = near_a, bands = bands, top = top }
  M.counts.fs_lists = (M.counts.fs_lists or 0) + 1
  return b.fsb
end

-- Drift checks' bands of rings {from, to, how many times pc_every apart} under full-view: drift_far's (or one)
-- within band 0, then each band's period (squeezed from band 2), every turn at most fs_max ticks apart.
local function fs_drift_bands(period)
  local near, width = options.fs_geometry()
  local out = {}
  for _, band in ipairs(O.drift_far and H.DRIFT_BANDS or H.DRIFT_ONE) do
    if band[1] < near then
      out[#out + 1] = { band[1], math.min(band[2], near), band[3] }
    end
  end
  local sq = options.fs_squeeze()
  local most = math.max(1, floor((tonumber(O.fs_max) or 3600) / math.max(1, period) / math.max(1, M.pc_every)))
  local r, k = near, 1
  while r <= options.FS_MAX_R do
    out[#out + 1] = { r, r + width, math.max(1, math.min(options.fs_mult(k, period, sq), most)) }
    r, k = r + width, k + 1
  end
  out[#out + 1] = { r, math.huge, math.max(1, math.min(options.fs_mult(k, period, sq), most)) }
  return out
end

-- (fs_bands) The update's share of each band: {k, quota} for M.tick's segments 10.
local function fs_quotas(fb, period)
  local out = {}
  local sq = options.fs_squeeze()
  for k = 1, fb.top do
    local n = #fb.bands[k].units
    if n > 0 then
      out[#out + 1] = { k, ceil(n / options.fs_mult(k, period, sq)) }
    end
  end
  return out
end

-- `/f3d-bs bands`: the simulated radius, lanes, squeeze, and per band its size, period (updates), checks and full
-- reads a second and quotas missed since the last `/f3d-bs bands` (module-local: measuring only).
local fs_last = nil
local function fs_report(period)
  local s = storage.f3d
  local b = s.bs
  local fb = b and b.fsb
  local lanes = 0
  for _ in pairs(b and b.lanes or {}) do
    lanes = lanes + 1
  end
  local c = M.counts
  local now = game.tick
  local dt = fs_last and math.max(1, now - fs_last.tick) / 60 or nil
  local prev = fs_last or {}
  local sq = options.fs_squeeze()
  local parts = {}
  local snap = { tick = now }
  local top = fb and fb.top or 0
  for k = 0, top do
    local n = 0
    if fb then
      n = k == 0 and (#fb.near_w + #fb.near_a) or (fb.bands[k] and #fb.bands[k].units or 0)
    end
    local ck, rk, mk = c["fs_c" .. k] or 0, c["fs_r" .. k] or 0, c["fs_miss" .. k] or 0
    snap[k] = { ck, rk, mk }
    local was = prev[k] or { 0, 0, 0 }
    local rate_c = dt and string.format("%.0f", (ck - was[1]) / dt) or "-"
    local rate_r = dt and string.format("%.0f", (rk - was[2]) / dt) or "-"
    parts[#parts + 1] = k .. ":" .. n .. "/" .. options.fs_mult(k, period, sq) .. " c" .. rate_c .. " r" .. rate_r
      .. " miss" .. (mk - was[3])
  end
  fs_last = snap
  local near, width = options.fs_geometry()
  return { "[Zenith] bs bands " .. now .. ": " .. (options.fs_on() and "on" or "off")
    .. (options.fs_bands_on() and "" or " (no bands)") .. ", radius " .. options.radius() .. " (wanted "
    .. options.wanted_radius() .. ", draw " .. options.draw_radius() .. "), near " .. near .. ", band " .. width
    .. ", lanes " .. lanes .. ", squeeze " .. sq .. " (bound " .. (b and b.fsq or 1) .. ")"
    .. "; band:size/period checks/s reads/s: " .. table.concat(parts, ", ") }
end

-- (Full-view) The far first loads' numbers (about: 15 a lane, 4 an item: its `lm` and `sl`) added to those waiting to
-- be sent (bs.fsp): the scan's belts j0..j1 the load pointer passed, past the draw window and loaded.
local function fs_note_loads(b, j0, j1)
  local sc = b.scan
  local draw = options.draw_radius()
  local n = 0
  for j = j0, math.min(j1, sc.n) do
    local unit = sc.units[j]
    if sc.rings[j] >= draw and b.belts[unit] then
      for i = 1, LANE_KEYS do
        local rec = b.lanes[unit * LANE_KEYS + i]
        if rec then
          n = n + 15 + 4 * (rec[1] or 0)
        end
      end
    end
  end
  if n > 0 then
    b.fsn = (b.fsn or 0) + n
    M.counts.fs_far_numbers = (M.counts.fs_far_numbers or 0) + n
  end
end

-- (Full-view) The round's reloads (belts touched by events, bs.reload): nearest first, those from fs_tails_band at
-- most fs_reload_far, the rest left in bs.reload for the next round. Returns the round's list.
local function fs_reloads(b)
  local f = storage.f3d.focus
  local near, width = options.fs_geometry()
  local tb = options.fs_tails_band()
  local most = math.max(0, floor(tonumber(O.fs_reload_far) or 64))
  local list = b.reload
  local d = {}
  for _, u in ipairs(list) do
    d[u] = fs_dist(b, u, f.x, f.y)
  end
  local order = {}
  for x = 1, #list do
    order[x] = list[x]
  end
  table.sort(order, function(x, y)
    local dx, dy = d[x], d[y]
    if dx ~= dy then
      return dx < dy
    end
    return x < y
  end)
  local take, rest, far = {}, {}, 0
  for _, u in ipairs(order) do
    if options.fs_band_of(d[u], near, width) >= tb then
      if far < most then
        far = far + 1
        take[#take + 1] = u
      else
        rest[#rest + 1] = u
      end
    else
      take[#take + 1] = u
    end
  end
  b.reload = rest
  M.counts.fs_reload_held = (M.counts.fs_reload_held or 0) + #rest
  return take
end

-- (Full-view) bre's lanes for this update: in the order asked, up to cap_n, those past the draw window at most a
-- quarter of it; the far ones over that keep their place at the queue's head. Returns the queue, head and last as
-- queue_bre goes on with them.
local function fs_bre_take(b, queue, head, cap_n, asked)
  local f = storage.f3d.focus
  local draw = options.draw_radius()
  local far_most = math.max(1, floor(cap_n / 4))
  local held, far, k = {}, 0, head
  while k <= #queue and #asked < cap_n do
    local key = queue[k]
    local unit = floor((key - 1) / LANE_KEYS)
    if fs_dist(b, unit, f.x, f.y) > draw then
      if far < far_most then
        far = far + 1
        asked[#asked + 1] = key
        b.bre[key] = nil
      else
        held[#held + 1] = key
      end
    else
      asked[#asked + 1] = key
      b.bre[key] = nil
    end
    k = k + 1
  end
  M.counts.fs_bre_far = (M.counts.fs_bre_far or 0) + far
  M.counts.fs_bre_held = (M.counts.fs_bre_held or 0) + #held
  for x = k, #queue do
    held[#held + 1] = queue[x]
  end
  return held, 1, 0
end

-- The steady work's queue: segments {kind, list} worked through in order (1 belts touched by events,
-- loaded again whole; 2 groups of lanes the client asked for again; 7 inserters and drills; 3
-- watched belts, then the outermost ring's; 4 drift checks), lists of unit numbers (groups for 2):
-- no table a step.

function mod.reset()
  sig_before = {}
  ends, ends_n = {}, 0
  clear_step_dc()
  pflow.reset()
end

function mod.init(m, h)
  M, H = m, h
  H.KEEP, H.GROW, H.DROP = 1.25, 0.85, 2
  catch_up = H.catch_up_fn
  M.hints_active = hints_active
  H.SIG_FIELDS = { 1, 2, 3, 4, 10, 11 }
  H.SPLIT_PC_TICKS = SPLIT_PC_TICKS
  H.SETTLE_DEPTH = 1
  H.RUN_SLACK = 8
  M.max_items = 6000
  M.bound_min = 16
  M.bound = nil
  H.DRIFT_NEAR = 48
  H.DRIFT_BANDS = { { 0, H.DRIFT_NEAR, 1 }, { H.DRIFT_NEAR, 2 * H.DRIFT_NEAR, 2 }, { 2 * H.DRIFT_NEAR, math.huge, 4 } }
  H.DRIFT_ONE = { { 0, math.huge, 1 } }
  H.FAR_REBUILD = 16
  H.begin_step_dc = begin_step_dc
  H.clear_step_dc = clear_step_dc
  H.step_unit = step_unit
  H.splitter_meta_snap = splitter_meta_snap
  H.peek_splitter_meta_snap = peek_splitter_meta_snap
  H.checkpoint_lane = checkpoint_lane
  H.crossing_lane = crossing_lane
  H.drift_check = drift_check
  H.standing_long = standing_long
  H.emit_hints = emit_hints
  H.sxp_side = sxp_side
  H.sxp_leave = sxp_leave
  H.let_note, H.let_off, H.let_again = let_note, let_off, let_again
  H.leave_sh = leave_sh
  H.leave_sh_side = leave_sh_side
  H.sxp_client = sxp_client
  H.sxp_holding = sxp_holding
  H.sxp_fine_pass = sxp_fine_pass
  H.extra_left = extra_left
  H.extra_spend = extra_spend
  H.far_split = far_split
  H.front_moved = front_moved
  H.forget_ends = forget_ends
  H.clear_seen = clear_seen
  H.full_back = full_back
  H.hint_left = hint_left
  H.hint_spend = hint_spend
  H.hints_active = hints_active
  H.line_side = line_side
  H.note_sig = note_sig
  H.packed_at = packed_at
  H.packed_kind = packed_kind
  H.packed_n = packed_n
  H.quiet_due = quiet_due
  H.quiet_for = quiet_for
  H.read_run = read_run
  H.read_runs = read_runs
  H.settle_around = settle_around
  H.side_lines = side_lines
  H.sig_changed = sig_changed
  H.split_packed = split_packed
  H.splitter_side_active = splitter_side_active
  H.watch_lane = watch_lane
  H.watch_order = watch_order
  H.watch_turn = watch_turn
  H.fs_dist = fs_dist
  H.fs_band_of_unit = fs_band_of_unit
  H.fs_split = fs_split
  H.fs_drift_bands = fs_drift_bands
  H.fs_quotas = fs_quotas
  H.fs_note_loads = fs_note_loads
  H.fs_reloads = fs_reloads
  H.fs_bre_take = fs_bre_take
  M.fs_report = fs_report
  H.pflow = pflow
  M.pflow = pflow
  pflow.init(M, H)
  grad.init(M, H)
end

return mod
