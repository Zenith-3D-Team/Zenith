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

local M, H
local mod = {}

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
  local ok = not r or (r.x or 0) < M.extra_units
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
  if not perf.on("splitter_fix") then
    if b.cut then
      c.acc_hint_cut = (c.acc_hint_cut or 0) + 1
      return false
    end
    local r = b.round
    local ok = not r or (r.hx or 0) < M.hint_units
    if ok then
      c.acc_hint_asked = (c.acc_hint_asked or 0) + 1
    else
      c.acc_hint_denied = (c.acc_hint_denied or 0) + 1
    end
    return ok
  end
  local cap = b.cut and math.min(M.hint_units, math.max(120, floor(M.hint_units * 0.5))) or M.hint_units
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
end

local function get_dc(line, f, unit, i)
  if unit and i and step_dc_unit == unit and step_dc_tick == game.tick then
    local cached = step_dc[i]
    if cached ~= nil then
      M.counts.dc_cache_hits = (M.counts.dc_cache_hits or 0) + 1
      return cached
    end
    local contents = f and f[3]() or line.get_detailed_contents()
    step_dc[i] = contents
    if write.bytes.on then write.count_read("split") end
    return contents
  end
  if write.bytes.on then write.count_read("split") end
  return f and f[3]() or line.get_detailed_contents()
end

local function front_moved(line, rec, f, unit, i)
  M.counts.identity = (M.counts.identity or 0) + 1
  local contents = get_dc(line, f, unit, i)
  local first, last = contents[1], contents[#contents]
  local fu, bu = first and first.unique_id, last and last.unique_id
  return fu ~= rec[10] or bu ~= rec[11], fu, bu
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

-- (crossings hints) The item on each of a splitter side's outputs (back first) and at each input's front, by unique
-- id, at this tick: one `sx` record a pair of output items, at least one, [unit, side, tick, out0, out1, in0, in1]
-- (0: none). The inputs are read with get_detailed_contents too (their fronts only used: a splitter's input holds
-- 2-3 items), never sent in full (sl). Returns the units it cost, the inputs' items counted.
local function emit_hints(unit, side, lines, p)
  local i0, i1, o0, o1 = side_lines(lines, side)
  local function dc(i)
    return get_dc(lines[i], H.fns(lines, i), unit, i)
  end
  local c0, c1 = dc(o0), dc(o1)
  local d0, d1 = dc(i0), dc(i1)
  local f0, f1 = d0[1], d1[1]
  local zero = S(0)
  local u0, u1 = f0 and S(f0.unique_id) or zero, f1 and S(f1.unique_id) or zero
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
  return 4 * H.CHECK_UNITS + (n0 + n1 + #d0 + #d1) * H.ITEM_UNITS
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
local function sxp_row(p, unit, side, now, since, f0, f1)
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
  return not r or (r.sxu or 0) < (tonumber(O.sx_units) or 1500) * (share or 1)
end
local function sxp_spend(b, units)
  local r = b.round
  if r then
    r.sxu = (r.sxu or 0) + units
  end
  M.counts.sxp_units = (M.counts.sxp_units or 0) + units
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
  local i0, i1 = side_lines(lines, side)
  local r = { b.lanes[unit * LANE_KEYS + i0], b.lanes[unit * LANE_KEYS + i1] }
  local idx = { i0, i1 }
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
  local units = 0
  local f, known = { 0, 0 }, { true, true }
  for h = 1, 2 do
    local rec = r[h]
    if rec and (rec[1] or 0) > 0 then
      local fresh = rec[5] == now or rec[12] == now
      if fresh then
        f[h] = rec[10] or 0
      elseif sxp_left(b, urgent and 1 or 0.5) then
        -- (Its own copy of the front: the record's ids stay the watch's, which its next check compares with: written
        -- here they would hide a shift from it.)
        local _, fu = front_moved(lines[idx[h]], rec, H.fns(lines, idx[h]), unit, idx[h])
        f[h] = fu or 0
        local u = H.CHECK_UNITS + (rec[1] or 0) * H.ITEM_UNITS
        sxp_spend(b, u)
        units = units + u
        M.counts.sxp_reads = (M.counts.sxp_reads or 0) + 1
      elseif urgent then
        if O.sxp_fix and st[7 + h] >= 0 then
          f[h] = st[7 + h]
        end
        known[h] = false
        M.counts.sxp_stale = (M.counts.sxp_stale or 0) + 1
      else
        -- (Unread, the side standing and its outputs still: the front as last read.)
        f[h] = st[7 + h]
        known[h] = false
        M.counts.sxp_kept = (M.counts.sxp_kept or 0) + 1
      end
    end
  end
  local s = { 0, 0 }
  for h = 1, 2 do
    local si = h == 1 and 7 or 10
    if f[h] ~= st[7 + h] or (not O.sxp_fix and not known[h] and urgent) then
      st[si] = 0
    elseif known[h] then
      st[si] = st[si] + 1
    end
    st[7 + h] = f[h]
    s[h] = st[si] >= SXP_HOLD and f[h] or 0
  end
  for h = 1, 2 do
    if s[h] == st[h] and s[h] ~= 0 and known[h] then
      st[2 + h] = now
    end
  end
  local c0, c1 = s[1] ~= st[1], s[2] ~= st[2]
  if c0 or c1 then
    -- (Each changed hold's old front last seen at seen_h: one row per distinct since, the other front as it was.)
    local s0, s1 = st[3], st[4]
    if c0 and c1 and s0 ~= s1 then
      local a = s0 < s1 and 1 or 2
      local first = { st[1], st[2] }
      first[a] = s[a]
      sxp_row(p, unit, side, now, a == 1 and s0 or s1, first[1], first[2])
      sxp_row(p, unit, side, now, a == 1 and s1 or s0, s[1], s[2])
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

-- (sx_packed) Whether splitter `unit`'s rows hold a front on either side (the client holds it till a row says).
local function sxp_holding(b, unit)
  local sxp = b.sxp
  if not sxp or not O.sx_packed then
    return false
  end
  local a, c = sxp[unit * 2], sxp[unit * 2 + 1]
  return (a ~= nil and (a[1] ~= 0 or a[2] ~= 0)) or (c ~= nil and (c[1] ~= 0 or c[2] ~= 0))
end

-- (sx_packed) Side `side` of splitter `unit` no longer goes by packed rows (hinted again, far, the switch off): one row
-- with no fronts lets the client's holds go from the fronts' last-seen ticks.
local function sxp_leave(b, unit, side, p)
  local sxp = b.sxp
  local k = unit * 2 + side
  local st = sxp and sxp[k]
  if not st then
    return
  end
  sxp[k] = nil
  if st[1] ~= 0 or st[2] ~= 0 then
    sxp_row(p, unit, side, game.tick, math.min(st[3], st[4]), 0, 0)
  end
  M.counts.sxp_left = (M.counts.sxp_left or 0) + 1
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
      return qt * 4
    elseif c >= 2 * qa then
      return qt * 2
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

local function watch_lane(b, belt, unit, i, lines, p, far, side_still)
  local key = unit * LANE_KEYS + i
  local rec = b.lanes[key]
  if not rec then
    return 0
  end
  -- (split_quiet: a settled splitter side's lane is not checked, belt_sim_splitq.lua.)
  if lines.input > 0 and H.splitq.quiet_lane(b, unit, i, lines) then
    M.counts.sq_lanes_skipped = (M.counts.sq_lanes_skipped or 0) + 1
    return 0.05
  end
  local now = game.tick
  -- (A lane leading out is never quiet nor left out for having only flowed: the client's wall
  -- moves only when it is sent.)
  -- (lane_next: the lane itself, lane_out's: a splitter's half feeding a loaded belt isn't one.)
  local brec = b.belts[unit]
  local edge = H.lane_out(b, brec, unit, i, belt)
  -- (An inserter's or drill's belt: what they take or put is what the cheap check can miss.)
  local handled = brec and brec[11]
  -- (A lane fed from outside what is sent: what comes in at its back is news to the client. Never
  -- quiet, never left out for having only flowed, a packed one checked by its ids too.)
  local fed = O.feed_edges and b.iset[unit]
  -- (An input spot whose inserter or drill acted since its last check.)
  local woke = O.inputs_first and b.wake[unit]
  -- (A checkpoint: checked every update, a packed one by its ids, as a lane fed from outside is.)
  local cp = O.checkpoints and checkpoint_lane(brec, belt, i, lines)
  if cp then
    M.counts.checkpoints = (M.counts.checkpoints or 0) + 1
  end
  -- (crossings game: a splitter's output, checked every update by its ids: what crossed shows there.)
  if not cp and crossing_lane(b, unit, i, lines) then
    cp = true
    M.counts.crossings = (M.counts.crossings or 0) + 1
  end
  local quiet_ticks = quiet_for(brec, rec)
  -- A quiet lane (unchanged at its last quiet_after checks: most watched lanes are backed up) is
  -- checked again only quiet_ticks after its last check: a change there is sent at most that much
  -- later, with the tick it was read on.
  local fix = perf.on("splitter_fix")
  local held_in = fix and not far and O.hold_inputs and lines.input >= i and rec[14] and (rec[1] or 0) > 0
      and splitter_side_active(b, unit, lines.input == 2, i)
  if not edge and not fed and not woke and not cp and not held_in and quiet_ticks > 0 and (rec[7] or 0) >= M.quiet_after and now - rec[6] < quiet_ticks then
    M.counts.quiet = M.counts.quiet + 1
    return 0.5
  end
  local n, p1, pn, total
  -- (two_call: not for a lane leading out or fed from outside, a belt woken under wake_strict, or an
  -- active near splitter input when hold_inputs is enabled so pn stays accurate for packed ID checks.)
  local strict_woke = O.wake_strict and woke
  local strict_pickup = strict_woke and brec and brec[11] == 2
  local skip_two = fix and not far and lines.input > 0 and i <= lines.input and O.hold_inputs
  local f = H.fns(lines, i)
  if O.two_call and not edge and not fed and not strict_woke and not skip_two then
    n, p1, pn, total = H.two_call_line(lines[i], rec, f)
  else
    n, p1, pn, total = H.check_line(lines[i], f)
  end
  M.counts.checked = M.counts.checked + 1
  if brec then
    brec[13] = nil
  end
  local same = n == rec[1] and p1 == rec[2] and pn == rec[3] and total == rec[4]
  if same and n == 0 and strict_pickup then
    -- (wake_strict: emit empty sl on a woken pickup belt even if rec was already empty, so the client clears phantoms.)
    same = false
  end
  local extra = 0
  local shifted, sfu, sbu = false, nil, nil
  -- (At most every identity_ticks a lane, but every update for a lane leading out: its wall; wake_strict:
  -- any n >= 1 on a woken pickup belt checks front/back ids so single-item or unpacked swaps are caught.)
  if same and n > 0 and M.identity and (strict_pickup or (pn - p1 == GAP * (n - 1) and (edge or ((fed or woke or cp) and n > 1) or (handled and now - (rec[12] or -1e9) >= M.identity_ticks and extra_left(b))))) then
    rec[12] = now
    if edge then
      M.counts.identity_edge = (M.counts.identity_edge or 0) + 1
    end
    extra = n * H.ITEM_UNITS
    if not edge and not fed and not woke and not cp then
      extra_spend(b, extra + H.CHECK_UNITS)
    end
    shifted, sfu, sbu = front_moved(lines[i], rec, f, unit, i)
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
      shifted, sfu, sbu = front_moved(lines[i], rec, f, unit, i)
      if O.splitter_sleep and shifted and n >= packed_n(rec) and pn - p1 == GAP * (n - 1) then
        local side = line_side(lines, i)
        local _, _, o0, o1 = side_lines(lines, side)
        local lo0, lo1 = b.lanes[unit * LANE_KEYS + o0], b.lanes[unit * LANE_KEYS + o1]
        if ((lo0 and (lo0[1] or 0) > 0) or (lo1 and (lo1[1] or 0) > 0)) and split_packed(b, unit, lines, side) then
          rec[10], rec[11] = sfu, sbu
          rec[6], rec[7] = now, 0
          M.counts.split_pack_flow = (M.counts.split_pack_flow or 0) + 1
          return H.CHECK_UNITS + extra
        end
      end
      same = not shifted
      hold = same
    end
  end
  if same then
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
      local u = H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, read_cause == "edge" and "edge" or "settled")
      rec[7], rec[8] = c, nil
      return H.CHECK_UNITS + extra + u, 2
    elseif c == M.quiet_after and rec[8] and H.cert and H.cert.on(b) then
      rec[8] = nil
    end
    -- Zero-API-cost `pc` drift check on near splitter outputs so client `BeltSim`/`BeltLattice`
    -- never leave a splitter output starving while its inputs are held by `sh`.
    if fix and not far and p and lines.input > 0 and i > lines.input and p.sent[key] ~= now
        and now - (rec[18] or -1e9) >= SPLIT_PC_TICKS and now - (rec[5] or -1e9) >= SPLIT_PC_TICKS then
      rec[18] = now
      M.counts.pc = M.counts.pc + 1
      local pc = p.pc
      local m = #pc
      pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] = S(key), S(now), S(n), S(p1), S(pn), 0, 0
    end
    -- (sx_packed: a side going by packed rows sends no `sh`: the rows hold its fronts, and an `sh` after a packed flow
    -- the watch saw by its ids alone (no `sl`) would put back the lane as its last read had it, the crossed item too.)
    local rows = O.sx_packed and b.sxp and lines.input >= i and b.sxp[unit * 2 + line_side(lines, i)]
    if rows then
      M.counts.sxp_no_sh = (M.counts.sxp_no_sh or 0) + 1
    end
    if hold and p and p.sent[key] ~= now and not rows then
      M.counts.held = (M.counts.held or 0) + 1
      local sh = p.sh
      local m = #sh
      sh[m + 1], sh[m + 2] = S(key), S(now)
    end
    return H.CHECK_UNITS + extra
  end
  -- Every item moved on the same way and nothing came or went: what the client simulates itself,
  -- not sent (in 2.1 a lane's items move on as one; an inserter's take or put changes the count or
  -- breaks the even shift).
  if M.skip_flow and not edge and not fed and not strict_woke and n == rec[1] and total == rec[4] and p1 - rec[2] == pn - rec[3] and p1 < rec[2] then
    M.counts.flow = M.counts.flow + 1
    rec[2], rec[3], rec[6], rec[7], rec[8], rec[14] = p1, pn, now, 0, true, nil
    return H.CHECK_UNITS
  end
  -- A lane leading out whose items only moved on alike (or, packed, a whole gap on: its front item
  -- left, one more came in at the back): its new wall is all the client needs (`ew`), the line behind
  -- following it there; a full read only when items came or went otherwise.
  if edge and M.edge_walls and ((n == rec[1] and total == rec[4] and p1 - rec[2] == pn - rec[3] and p1 < rec[2] and rec[10])
      or (shifted and sfu)) then
    M.counts.walls = (M.counts.walls or 0) + 1
    if shifted then
      rec[10], rec[11] = sfu, sbu
    end
    rec[1], rec[2], rec[3], rec[4], rec[6], rec[7], rec[8], rec[14] = n, p1, pn, total, now, 0, true, nil
    if p and p.sent[key] ~= now then
      p.sent[key] = now
      local ew = p.ew
      local m = #ew
      ew[m + 1], ew[m + 2], ew[m + 3], ew[m + 4] = S(key), S(now), S(rec[10]), S(p1)
    end
    return H.CHECK_UNITS + extra
  end
  M.counts.changed = M.counts.changed + 1
  -- (1: items came or went, 3: they only moved otherwise.)
  local came = n ~= rec[1] or total ~= rec[4]
  local u = H.read_lane(b, belt, unit, i, lines, false, p, n, p1, pn, total, read_cause == "edge" and "edge" or "watched")
  rec[8] = true
  return H.CHECK_UNITS + extra + u, came and 1 or 3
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

local catch_up
-- The packed line behind a belt (the belts feeding it as far back as their lanes are full at the
-- back, at most SETTLE_DEPTH), read again. Returns the units.
local function read_run(b, unit, p)
  local rec = b.belts[unit]
  local units = 0
  local seen = { [unit] = true }
  local function up(u, depth)
    local r = b.belts[u]
    if not r or seen[u] or depth > H.SETTLE_DEPTH then
      return
    end
    seen[u] = true
    units = units + H.catch_up(b, u, 0, p, 0)
    if full_back(b, u) then
      for _, w in ipairs(r[8] or {}) do
        up(w, depth + 1)
      end
    end
  end
  if full_back(b, unit) then
    for _, u in ipairs(rec[8] or {}) do
      up(u, 1)
    end
  end
  return units
end

-- A watched belt settled: the belts it feeds, and the packed line behind it, read once more: what
-- the client's simulation did with the items moving across their ends while they changed (a
-- splitter's turns, a take near the front) shows there, and a packed line standing behind a belt is
-- moved by nothing else. Returns the units.
local function settle_around(b, unit, p)
  local rec = b.belts[unit]
  local units = 0
  local c0 = H.set_cause("settle")
  for _, u in ipairs(rec[7] or {}) do
    units = units + H.catch_up(b, u, 0, p, 0)
  end
  units = units + read_run(b, unit, p)
  H.set_cause(c0)
  return units
end

-- A packed run goes on across a belt's front (a lane's front item within a gap of its exit, its
-- items a gap apart) or its back (its back item within a gap of its entry), by its lanes' records.
-- (RUN_SLACK: the client's PACK_SLACK, how far over a gap packed items may be and still move as one.)
local function packed_at(b, unit, front)
  for i = 1, LANE_KEYS do
    local lr = b.lanes[unit * LANE_KEYS + i]
    if lr and lr[1] > 0 and lr[3] - lr[2] <= (GAP + H.RUN_SLACK) * (lr[1] - 1) then
      if front and lr[2] < GAP + H.RUN_SLACK then
        return true
      elseif not front and lr[9] and lr[3] > lr[9] - GAP - H.RUN_SLACK then
        return true
      end
    end
  end
  return false
end

-- A lane read again: the packed run it belongs to read on the same tick, ahead (the belts it feeds,
-- on while the run goes on across their fronts) and behind (the belts feeding it, on while it goes on
-- across their backs), at most M.run_belts belts each way. The client moves a read's packed run
-- with it; read whole, it replaces the run. Returns the units.
local function read_runs(b, unit, ahead, behind, p)
  if M.run_belts <= 0 then
    return 0
  end
  local units = 0
  local r0, c0 = M.counts.read, H.set_cause("run")
  local function walk(field, front)
    local seen = { [unit] = true }
    local layer = { unit }
    for _ = 1, M.run_belts do
      local nxt = {}
      for _, v in ipairs(layer) do
        local rec = b.belts[v]
        if rec and packed_at(b, v, front) then
          for _, w in ipairs(rec[field] or {}) do
            if not seen[w] and b.belts[w] then
              seen[w] = true
              -- (grp_norun, belt-predict P7) Not read inside a settled group a verifying client checks; walked on.
              if O.grp_norun and H.group_read.quiet_unit(b, w, game.tick) then
                M.counts.run_grp_skipped = (M.counts.run_grp_skipped or 0) + 1
              else
                units = units + H.catch_up(b, w, 0, p, 0)
              end
              nxt[#nxt + 1] = w
            end
          end
        end
      end
      if #nxt == 0 then
        return
      end
      layer = nxt
    end
  end
  if ahead then
    walk(7, true)
  end
  if behind then
    walk(8, false)
  end
  M.counts.r_run = (M.counts.r_run or 0) + M.counts.read - r0
  H.set_cause(c0)
  return units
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
      rec = nil
    end
    if rec and rec[5] ~= now then
      local f = H.fns(lines, i)
      local n, p1, pn = H.check_line(lines[i], f)
      units = units + H.CHECK_UNITS
      M.counts.pc = M.counts.pc + 1
      if b.wset[unit] then
        M.counts.pc_watched = (M.counts.pc_watched or 0) + 1
      end
      if unwatched then
        rec[6] = now
      end
      -- A packed lane: its front and back items' ids too (`pu`), the only way a lane the client has
      -- a whole gap off shows.
      local fu, bu = 0, 0
      if n > 0 and pn - p1 == GAP * (n - 1) and M.identity and (force_pu or O.pc_ids or extra_left(b)) then
        local contents = (f and f[3]() or lines[i].get_detailed_contents())
        if write.bytes.on then write.count_read("pc_ids") end
        units = units + n * H.ITEM_UNITS
        if not O.pc_ids and not force_pu then
          extra_spend(b, n * H.ITEM_UNITS)
        end
        -- (As text; 0, a number, where the lane isn't packed: emit tells them apart by it.)
        fu = contents[1] and S(contents[1].unique_id) or 0
        bu = contents[#contents] and S(contents[#contents].unique_id) or 0
      end
      if p then
        local pc = p.pc
        local m = #pc
        pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] = S(key), S(now), S(n), S(p1), S(pn), fu, bu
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
  clear_step_dc()
end

function mod.init(m, h)
  M, H = m, h
  H.KEEP, H.GROW, H.DROP = 1.25, 0.85, 2
  catch_up = H.catch_up_fn
  M.hints_active = hints_active
  H.SIG_FIELDS = { 1, 2, 3, 4, 10, 11 }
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
  H.checkpoint_lane = checkpoint_lane
  H.crossing_lane = crossing_lane
  H.drift_check = drift_check
  H.standing_long = standing_long
  H.emit_hints = emit_hints
  H.sxp_side = sxp_side
  H.sxp_leave = sxp_leave
  H.sxp_client = sxp_client
  H.sxp_holding = sxp_holding
  H.extra_left = extra_left
  H.extra_spend = extra_spend
  H.far_split = far_split
  H.front_moved = front_moved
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
  H.fs_dist = fs_dist
  H.fs_band_of_unit = fs_band_of_unit
  H.fs_split = fs_split
  H.fs_drift_bands = fs_drift_bands
  H.fs_quotas = fs_quotas
  H.fs_note_loads = fs_note_loads
  H.fs_reloads = fs_reloads
  H.fs_bre_take = fs_bre_take
  M.fs_report = fs_report
end

return mod
