-- Learned splitter timing & zero-poll steady verification (`/f3d-bs split_learn` / `split_quiet`).
--
-- Deterministic 7-state integer state machine on `b.belts[unit].sq[side + 1]`:
--   0 = UNLEARNED
--   1 = STEADY_EMPTY
--   2 = STEADY_BLOCKED
--   3 = STEADY_PACKED_FLOW
--   4 = STEADY_PRIO_SAT
--   5 = STEADY_TRICKLE
--   6 = UNCERTAIN
--
-- Fields per side: `st, ex, n, dt, dv, lt, v, iv, fo0, fo1, fi0, fi1, lo, li` (plus V1 compat `q, k, h, t`).
-- Critical SplitSide Invariant: before entering `st in {3, 4, 5}`, verify `n >= split_teach` and release any
-- open `sh`/`sxp` hold (`sxp_leave` / `leave_sh_side`) BEFORE sleeping; never synthesize fake `sx` hints.

local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")

local M = {}
local H, B = nil, nil
local O = options.O
local LANE_KEYS = write.LANE_KEYS
local floor = math.floor
local math_abs = math.abs
local math_max = math.max
local math_min = math.min

local WINDOW = 48
local WANT = 2
local ROOM = 48

local ST_UNLEARNED = 0
local ST_EMPTY = 1
local ST_BLOCKED = 2
local ST_PACKED_FLOW = 3
local ST_PRIO_SAT = 4
local ST_TRICKLE = 5
local ST_UNCERTAIN = 6

local SQ_IDXS = { 0, 0, 0, 0 }
local SQ_UN_KEY = {
  miss = "sq_un_miss", wake = "sq_un_wake", bre = "sq_un_bre", actor = "sq_un_actor",
  set = "sq_un_set", edit = "sq_un_edit", edge = "sq_un_edge", leave = "sq_un_leave",
  circuit = "sq_un_circuit", downstream = "sq_un_downstream", verify = "sq_un_verify",
  config = "sq_un_config", gre = "sq_un_gre", step = "sq_un_step",
}

M.STATE = {
  UNLEARNED = ST_UNLEARNED,
  STEADY_EMPTY = ST_EMPTY,
  STEADY_BLOCKED = ST_BLOCKED,
  STEADY_PACKED_FLOW = ST_PACKED_FLOW,
  STEADY_PRIO_SAT = ST_PRIO_SAT,
  STEADY_TRICKLE = ST_TRICKLE,
  UNCERTAIN = ST_UNCERTAIN,
}

function M.init(h, b)
  H, B = h, b
end

local function count(name, n)
  local c = B and B.counts
  if c then
    c[name] = (c[name] or 0) + (n or 1)
  end
end

local function emit_sxp_row(p, unit, side, now, since, f0, f1)
  H.let_note(unit, side, since or now, f0, f1)
  count("sxp_rows")
  if not p then
    return
  end
  local S = write.S
  local sx = p.sx
  local m = #sx
  sx[m + 1], sx[m + 2], sx[m + 3], sx[m + 4] = S(unit), S(side), S(now), S(-1)
  sx[m + 5], sx[m + 6], sx[m + 7] = S(since or now), S(f0 or 0), S(f1 or 0)
end

local function cleanup_det_splitq(b)
  if not b then
    return
  end
  b.det_audits_this_tick = nil
  b.det_audit_tick = nil
end

local function sxp_active()
  return H.sxp_client ~= nil and H.sxp_client()
end

local function sxp_is_held(b, unit, side)
  local st = b.sxp and b.sxp[unit * 2 + side]
  return st ~= nil and ((st[1] or 0) ~= 0 or (st[2] or 0) ~= 0)
end

local function learn_on()
  if O.split_quiet ~= true or O.split_learn ~= true then
    return false
  end
  if sxp_active() then
    return true
  end
  local c = storage.f3d and storage.f3d.client
  return c ~= nil and c.sq == true and H.hints_active()
end

local function v1_on()
  if O.split_quiet ~= true then
    return false
  end
  local c = storage.f3d and storage.f3d.client
  return c ~= nil and c.sq == true and H.hints_active()
end

local function evid034()
  return O.opt_034_master ~= false and O.split_evid_034 == true
end

local function pflow_steady_side(b, unit, side)
  if not (evid034() and H.pflow and H.pflow.on and H.pflow.on() and H.pflow.side_steady) then
    return false
  end
  return H.pflow.side_steady(b, unit, side)
end

local function pflow_claims_side(b, unit, rec, lines, side)
  if not (evid034() and H.pflow and H.pflow.on and H.pflow.on()) then
    return false
  end
  if H.pflow.side_claims then
    return H.pflow.side_claims(b, unit, rec, lines, side)
  end
  return H.pflow.side_steady and H.pflow.side_steady(b, unit, side) or false
end

local function get_cur_ex(b, belt, unit, rec)
  if evid034() and H.splitter_meta_snap then
    return H.splitter_meta_snap(b, belt, unit, rec)
  end
  return (belt and belt.valid) and H.splitter_extra(belt) or 0
end

function M.on()
  return learn_on() or v1_on()
end

local function pressure()
  local g = storage.f3d_gov
  return g and g.p or 0
end

local function is_steady_st(st)
  return st ~= nil and st >= ST_EMPTY and st <= ST_TRICKLE
end

local function side_of(rec, side)
  local sq = rec.sq
  if not sq then
    sq = {}
    rec.sq = sq
  end
  local s = sq[side + 1]
  if not s then
    s = {
      st = ST_UNLEARNED,
      ex = 0,
      n = 0,
      dt = 0,
      dv = 0,
      lt = 0,
      v = 0,
      iv = 0,
      fo0 = 0,
      fo1 = 0,
      fi0 = 0,
      fi1 = 0,
      lo = -1,
      li = -1,
      q = false,
      k = 0,
      h = 0,
      t = 0,
    }
    sq[side + 1] = s
  end
  return s
end

local function clear_verifying_win(b, unit, side)
  if b and b.sqw and b.sqw[unit] then
    b.sqw[unit][side + 1] = nil
    if next(b.sqw[unit]) == nil or (b.sqw[unit][1] == nil and b.sqw[unit][2] == nil) then
      b.sqw[unit] = nil
    end
  end
end

local function front_uid_of(unit, i, line, f, lr)
  if lr and (lr[1] or 0) == 0 then
    return 0
  end
  if not line then
    return 0
  end
  if H.mark then H.mark(unit * LANE_KEYS + i, "sq_id") end
  if #line == 0 then
    return 0
  end
  local contents = H.get_dc and H.get_dc(unit * LANE_KEYS + i, line, f) or (f and f[3]() or line.get_detailed_contents())
  return contents[1] and contents[1].unique_id or 0
end

local function get_detailed_cached(unit, i, line, f)
  if H.mark then H.mark(unit * LANE_KEYS + i, "sq_contents") end
  if H.get_dc then
    return pcall(H.get_dc, unit * LANE_KEYS + i, line, f)
  end
  return pcall(f and f[3] or line.get_detailed_contents)
end

local function unsettle(b, unit, rec, side, hold, why, new_st)
  local s = rec and rec.sq and rec.sq[side + 1]
  if not s then
    return
  end
  local was_q = s.q or is_steady_st(s.st)
  if was_q then
    count("sq_unsettled")
    if why then
      count(SQ_UN_KEY[why] or ("sq_un_" .. why))
    end
  end
  s.st = new_st or ST_UNLEARNED
  s.q = false
  s.n = 0
  s.t0 = 0
  s.dt = 0
  s.dv = 0
  s.lt = 0
  s.v = 0
  s.iv = 0
  s.k = 0
  s.t = 0
  s.ag = 0
  s.pf = 0
  s.em = 0
  s.sm = 0
  s.lo = -1
  s.li = -1
  if hold then
    s.h = game.tick + hold
  end
  clear_verifying_win(b, unit, side)
  if was_q then
    local belt = rec[1]
    if belt and belt.valid and b.lanes then
      local lines = H.lines_of(belt, unit)
      if lines and (lines.input or 0) > 0 then
        local i0, i1, o0, o1 = H.side_lines(lines, side)
        local base = unit * LANE_KEYS
        local mark_why = nil
        if O.det_split and H.mark then
          if why == "miss" then
            mark_why = "sp_miss"
          elseif why == "wake" or why == "bre" or why == "actor" then
            mark_why = "sp_wake"
          else
            mark_why = "sp_inval"
          end
        end
        SQ_IDXS[1], SQ_IDXS[2], SQ_IDXS[3], SQ_IDXS[4] = i0, i1, o0, o1
        for h = 1, 4 do
          local li = SQ_IDXS[h]
          local lr = b.lanes[base + li]
          if lr then
            lr[6], lr[7] = 0, 0
          end
          if mark_why then
            H.mark(base + li, mark_why)
          end
        end
      end
    end
  end
  if was_q and H.cert then
    H.cert.on_splitq_unsettle(b, unit)
  end
end

-- Event/edge wake helper: moves steady/unlearned splitter side(s) immediately to UNCERTAIN (6).
function M.wake_side(b, unit, side, hold, why)
  local rec = b and b.belts and b.belts[unit]
  if not (rec and rec.sq) then
    return
  end
  local a, z = side or 0, side or 1
  if rec[14] == "lane-splitter" and z > 0 then
    z = 0
  end
  for s_idx = a, z do
    local s = rec.sq[s_idx + 1]
    if s and (is_steady_st(s.st) or s.q or (s.n or 0) > 0 or (s.em or 0) > 0) then
      unsettle(b, unit, rec, s_idx, hold, why or "wake", ST_UNCERTAIN)
    end
  end
end

function M.configured(unit)
  if not O.split_quiet then
    storage.f3d_sq_cfg = nil
    return
  end
  storage.f3d_sq_cfg = storage.f3d_sq_cfg or {}
  storage.f3d_sq_cfg[unit] = game.tick
end

function M.removed(unit)
  local cfg = storage.f3d_sq_cfg
  if cfg and unit and cfg[unit] then
    cfg[unit] = nil
    if next(cfg) == nil then
      storage.f3d_sq_cfg = nil
    end
  end
end

function M.prune()
  if storage.f3d_sq_cfg and not O.split_quiet then
    storage.f3d_sq_cfg = nil
  end
end

local function quiet(b, unit, rec, side)
  local sq = rec.sq
  local s = sq and sq[side + 1]
  if not s then
    return false
  end
  if O.split_learn and s.st ~= nil and (sxp_active() or v1_on()) then
    return is_steady_st(s.st) and game.tick < (s.v or 0)
  end
  if not s.q then
    return false
  end
  local w = b.sqw and b.sqw[unit]
  return not (w and w[side + 1])
end

function M.quiet_lane(b, unit, i, lines)
  local rec = b.belts[unit]
  if not (rec and rec.sq) or lines.input == 0 then
    return false
  end
  if O.det_split and rec[11] then
    return false
  end
  return quiet(b, unit, rec, H.line_side(lines, i))
end

function M.quiet_side(b, unit, rec, side)
  if O.det_split and rec and rec[11] then
    return false
  end
  return rec ~= nil and rec.sq ~= nil and quiet(b, unit, rec, side)
end

function M.side_handled(b, unit, rec, side, now)
  if not (rec and rec.sq) then
    return false
  end
  if O.det_split and rec[11] then
    return false
  end
  if quiet(b, unit, rec, side) then
    return true
  end
  if O.split_learn and (sxp_active() or v1_on()) then
    local s = rec.sq[side + 1]
    if s and is_steady_st(s.st) and s.pw == true then
      return true
    end
  end
  return false
end

-- Exported for `cert_v2`: true when all active sides of splitter `sp_u` are steady (`st in 1..5`, or V1 `q` steady).
function M.steady(b, sp_u)
  local rec = b and b.belts and b.belts[sp_u]
  if not (rec and rec.sq and rec[1] and rec[1].valid) then
    return false
  end
  if O.det_split and rec[11] then
    return false
  end
  local sides = rec[14] == "lane-splitter" and 1 or 2
  if O.split_learn and learn_on() then
    for side = 0, sides - 1 do
      local s = rec.sq[side + 1]
      if not (s and (is_steady_st(s.st) or (s.st == nil and quiet(b, sp_u, rec, side)))) then
        return false
      end
    end
    return true
  end
  if not v1_on() then
    return false
  end
  for side = 0, sides - 1 do
    if not quiet(b, sp_u, rec, side) then
      return false
    end
  end
  return true
end

function M.due_ready(rec, now)
  if not (O.split_learn and rec and rec.sq) then
    return false
  end
  if O.det_split and rec[11] then
    return false
  end
  local sides = rec[14] == "lane-splitter" and 1 or 2
  for side = 0, sides - 1 do
    local s = rec.sq[side + 1]
    if s and is_steady_st(s.st) and now >= (s.v or 0) then
      return true
    end
  end
  return false
end

local function cheap_lane(unit, i, lines, rec)
  if H.mark then H.mark(unit * LANE_KEYS + i, O.det_split and "sp_audit" or "sq_verify") end
  local line = lines[i]
  local f = H.fns(lines, i)
  if O.two_call and rec then
    return H.two_call_line(line, rec, f)
  end
  return H.check_line(line, f)
end

local function checkpoint_single_side(b, unit, rec, lines, side, s, cur_ex, now, p, force)
  if not (s and is_steady_st(s.st)) then
    return false, 0
  end
  if not force and now < (s.v or 0) then
    return true, 0
  end
  if not force and pressure() >= (tonumber(O.split_p) or 6) then
    if not s.pw then
      s.pw = true
      count("sq_skip_pressure")
    end
    return true, 0
  end
  s.pw = nil
  if not force and O.det_split then
    if b.det_audit_tick ~= now then
      b.det_audit_tick = now
      b.det_audits_this_tick = 0
    end
    if (b.det_audits_this_tick or 0) >= (tonumber(O.det_audit_cap) or 16) then
      s.v = now + 1
      count("det_sp_checks_avoided")
      if H.mark then
        local why = (s.st == ST_EMPTY or s.st == ST_BLOCKED) and "sp_sleep" or "sp_equiv"
        local i0, i1, o0, o1 = H.side_lines(lines, side)
        local base = unit * LANE_KEYS
        H.mark(base + i0, why)
        H.mark(base + i1, why)
        H.mark(base + o0, why)
        H.mark(base + o1, why)
      end
      return true, 0
    end
    b.det_audits_this_tick = (b.det_audits_this_tick or 0) + 1
  end
  local cfg = storage.f3d_sq_cfg and storage.f3d_sq_cfg[unit]
  if (cfg and cfg >= (s.t or 0)) or cur_ex ~= (s.ex or 0) then
    unsettle(b, unit, rec, side, nil, "set", ST_UNCERTAIN)
    return false, 1
  end

  local i0, i1, o0, o1 = H.side_lines(lines, side)
  local li0, li1 = b.lanes[unit * LANE_KEYS + i0], b.lanes[unit * LANE_KEYS + i1]
  local lo0, lo1 = b.lanes[unit * LANE_KEYS + o0], b.lanes[unit * LANE_KEYS + o1]
  local max_iv = math_max(60, tonumber(O.split_verify_max) or 3600)
  local units = 0

  if s.st == ST_EMPTY or s.st == ST_BLOCKED then
    local n_i0, p1_i0, _, t_i0 = cheap_lane(unit, i0, lines, li0)
    local n_i1, p1_i1, _, t_i1 = cheap_lane(unit, i1, lines, li1)
    local n_o0, p1_o0, _, t_o0 = cheap_lane(unit, o0, lines, lo0)
    local n_o1, p1_o1, _, t_o1 = cheap_lane(unit, o1, lines, lo1)
    units = units + 4 * H.CHECK_UNITS
    count("sq_cp_checks")
    count("sq_cp_lanes", 4)
    if li0 then li0[6] = now end
    if li1 then li1[6] = now end
    if lo0 then lo0[6] = now end
    if lo1 then lo1[6] = now end

    if s.st == ST_EMPTY then
      if n_i0 ~= 0 or n_i1 ~= 0 or n_o0 ~= 0 or n_o1 ~= 0 then
        count("sq_v_miss")
        unsettle(b, unit, rec, side, nil, "miss", ST_UNCERTAIN)
        return false, units
      end
    else
      if n_i0 ~= s.ci0 or p1_i0 ~= s.pi0 or t_i0 ~= s.ti0
          or n_i1 ~= s.ci1 or p1_i1 ~= s.pi1 or t_i1 ~= s.ti1
          or n_o0 ~= s.co0 or p1_o0 ~= s.po0 or t_o0 ~= s.to0
          or n_o1 ~= s.co1 or p1_o1 ~= s.po1 or t_o1 ~= s.to1 then
        count("sq_v_miss")
        unsettle(b, unit, rec, side, nil, "miss", ST_UNCERTAIN)
        return false, units
      end
      local fo0 = n_o0 > 0 and front_uid_of(unit, o0, lines[o0], H.fns(lines, o0), nil) or 0
      local fo1 = n_o1 > 0 and front_uid_of(unit, o1, lines[o1], H.fns(lines, o1), nil) or 0
      if n_o0 > 0 then units = units + H.ITEM_UNITS end
      if n_o1 > 0 then units = units + H.ITEM_UNITS end
      if fo0 ~= (s.fo0 or 0) or fo1 ~= (s.fo1 or 0) then
        count("sq_v_miss")
        unsettle(b, unit, rec, side, nil, "miss", ST_UNCERTAIN)
        return false, units
      end
      if O.det_split and b.sxp and b.sxp[unit * 2 + side] then
        local st = b.sxp[unit * 2 + side]
        if (st[1] or 0) ~= 0 or (st[2] or 0) ~= 0 then
          local fi0 = n_i0 > 0 and front_uid_of(unit, i0, lines[i0], H.fns(lines, i0), nil) or 0
          local fi1 = n_i1 > 0 and front_uid_of(unit, i1, lines[i1], H.fns(lines, i1), nil) or 0
          if n_i0 > 0 then units = units + H.ITEM_UNITS end
          if n_i1 > 0 then units = units + H.ITEM_UNITS end
          if (st[1] ~= 0 and fi0 ~= st[1]) or (st[2] ~= 0 and fi1 ~= st[2]) then
            count("sq_v_miss")
            unsettle(b, unit, rec, side, nil, "miss", ST_UNCERTAIN)
            return false, units
          end
          if st[1] ~= 0 then st[3] = now end
          if st[2] ~= 0 then st[4] = now end
          st.check_t = now
          if now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) then
            count("sxp_beats")
            emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
            st[5] = now
          end
        end
      end
    end
    count("sq_v_ok")
    if O.det_split then
      local eff_max = s.st == ST_BLOCKED and math_min(max_iv, 1200) or max_iv
      local iv = math_min(eff_max, math_max(24, (s.iv or 24) * 2))
      local stagger = (unit * 37 + side * 13) % math_max(1, floor(iv / 4))
      local step_iv = s.st == ST_BLOCKED and math_min(1200, iv + stagger) or (iv + stagger)
      s.iv = iv
      s.k = math_min(16, (s.k or 0) + 1)
      s.v = now + step_iv
    else
      s.iv = math_min(max_iv, math_max(24, (s.iv or 24) * 2))
      s.k = math_min(16, (s.k or 0) + 1)
      s.v = now + s.iv
    end
    rec[9] = now
    return true, units
  end

  -- Flowing checkpoints (3=STEADY_PACKED_FLOW, 4=STEADY_PRIO_SAT, 5=STEADY_TRICKLE):
  -- Single-tick 4-lane verification check (replaces 48-tick x 4-lane polling window).
  local n_i0, p1_i0, pn_i0 = H.check_line(lines[i0], H.fns(lines, i0))
  local n_i1, p1_i1, pn_i1 = H.check_line(lines[i1], H.fns(lines, i1))
  local n_o0, p1_o0, pn_o0 = H.check_line(lines[o0], H.fns(lines, o0))
  local n_o1, p1_o1, pn_o1 = H.check_line(lines[o1], H.fns(lines, o1))
  if H.mark then
    local vmark = O.det_split and "sp_audit" or "sq_verify"
    H.mark(unit*LANE_KEYS+i0, vmark, n_i0)
    H.mark(unit*LANE_KEYS+i1, vmark, n_i1)
    H.mark(unit*LANE_KEYS+o0, vmark, n_o0)
    H.mark(unit*LANE_KEYS+o1, vmark, n_o1)
  end
  local fo0 = n_o0 > 0 and front_uid_of(unit, o0, lines[o0], H.fns(lines, o0), nil) or 0
  local fo1 = n_o1 > 0 and front_uid_of(unit, o1, lines[o1], H.fns(lines, o1), nil) or 0
  local fi0 = n_i0 > 0 and front_uid_of(unit, i0, lines[i0], H.fns(lines, i0), nil) or 0
  local fi1 = n_i1 > 0 and front_uid_of(unit, i1, lines[i1], H.fns(lines, i1), nil) or 0
  units = units + 4 * H.CHECK_UNITS + (n_o0 + n_o1 + n_i0 + n_i1) * H.ITEM_UNITS
  count("sq_cp_checks")
  count("sq_reads", 4)
  if li0 then li0[6] = now end
  if li1 then li1[6] = now end
  if lo0 then lo0[6] = now end
  if lo1 then lo1[6] = now end

  local missed = false
  if s.st == ST_PRIO_SAT then
    local out_prio = floor(cur_ex / 3) % 3
    local has_flt = cur_ex < 0 or floor(cur_ex / 9) > 0
    if out_prio ~= 0 and not has_flt then
      local n_po = out_prio == 1 and n_o0 or n_o1
      local n_no = out_prio == 1 and n_o1 or n_o0
      local fo_no = out_prio == 1 and fo1 or fo0
      local old_no = out_prio == 1 and (s.fo1 or 0) or (s.fo0 or 0)
      if (s.pf or 0) >= 2 and n_po == 0 then
        missed = true
      elseif n_no > 0 and n_po < 2 and fo_no ~= old_no then
        missed = true
      end
    elseif n_i0 + n_i1 + n_o0 + n_o1 == 0 then
      missed = true
    end
  elseif s.st == ST_PACKED_FLOW then
    if n_i0 + n_i1 + n_o0 + n_o1 == 0 then
      missed = true
    elseif n_o0 >= 2 and n_o1 >= 2 and s.fo0 ~= 0 and s.fo1 ~= 0 and fo0 == s.fo0 and fo1 == s.fo1 then
      -- Flowing packed outputs froze (backed up).
      missed = true
    elseif (n_o0 >= 2 and pn_o0 - p1_o0 > 72 * (n_o0 - 1)) or (n_o1 >= 2 and pn_o1 - p1_o1 > 72 * (n_o1 - 1)) then
      -- Gaps opened past packed slack: flow regime shifted.
      missed = true
    end
  elseif s.st == ST_TRICKLE then
    local total_n = n_i0 + n_i1 + n_o0 + n_o1
    if total_n == 0 and (s.dt or 0) > 0 then
      if (s.em or 0) >= 1 and now >= (s.lt or 0) + s.dt * 2 + 4 then
        missed = true
      else
        s.em = (s.em or 0) + 1
        s.fo0, s.fo1, s.fi0, s.fi1 = fo0, fo1, fi0, fi1
        s.v = now + math_max(4, floor(s.dt / 2))
        rec[9] = now
        return true, units
      end
    elseif n_o0 >= 2 and n_o1 >= 2 and fo0 == s.fo0 and fo1 == s.fo1 then
      missed = true
    elseif (s.dt or 0) >= 4 and (n_o0 > 0 or n_o1 > 0) and (fo0 ~= (s.fo0 or 0) or fo1 ~= (s.fo1 or 0)) then
      s.em = 0
      local elapsed = now - (s.lt or now)
      local diff = (s.dt or 0) > 0 and (elapsed % s.dt) or 0
      local tol = math_max(6, s.dv or 6, floor((s.dt or 0) / 3))
      if elapsed > 0 and (s.dt or 0) > 0 and math_min(diff, s.dt - diff) > tol and (s.lt or 0) > 0 then
        local k_cross = floor(elapsed / s.dt + 0.5)
        if k_cross <= 1 then
          missed = true
        end
      end
      if not missed then
        local ch_o0 = fo0 ~= 0 and fo0 ~= (s.fo0 or 0)
        local ch_o1 = fo1 ~= 0 and fo1 ~= (s.fo1 or 0)
        local co = (ch_o0 and ch_o1) and 2 or (ch_o0 and 0 or (ch_o1 and 1 or -1))
        if co == 0 or co == 1 then
          local other_n = co == 0 and n_o1 or n_o0
          if (s.lo == 0 or s.lo == 1) and s.lo == co and other_n == 0 then
            if elapsed <= (s.dt or 0) + tol or (s.sm or 0) >= 1 then
              missed = true
            else
              -- Ambiguous multi-crossing phase: verify one cadence `s.dt` later before declaring a miss.
              s.sm = 1
              s.fo0, s.fo1, s.fi0, s.fi1 = fo0, fo1, fi0, fi1
              s.lt = now
              s.v = now + math_max(6, s.dt or 16)
              rec[9] = now
              return true, units
            end
          else
            s.sm = 0
            s.lo = co
          end
        elseif co == 2 then
          s.sm = 0
          s.lo = 2
        end
        s.lt = now
      end
    end
  end

  if not missed and O.det_split and b.sxp and b.sxp[unit * 2 + side] then
    local st = b.sxp[unit * 2 + side]
    if (st[1] ~= 0 and fi0 ~= st[1]) or (st[2] ~= 0 and fi1 ~= st[2]) then
      missed = true
    else
      if st[1] ~= 0 then st[3] = now end
      if st[2] ~= 0 then st[4] = now end
      if st[1] ~= 0 or st[2] ~= 0 then
        st.check_t = now
        if now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) then
          count("sxp_beats")
          emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
          st[5] = now
        end
      end
    end
  end

  if missed then
    count("sq_v_miss")
    unsettle(b, unit, rec, side, nil, "miss", ST_UNCERTAIN)
    return false, units
  end

  count("sq_v_ok")
  s.fo0, s.fo1, s.fi0, s.fi1 = fo0, fo1, fi0, fi1
  local base = math_max(24, tonumber(O.split_verify) or 300)
  local raw_iv = math_min(max_iv, math_max(base, (s.iv or base) * 2))
  if s.st == ST_TRICKLE and (s.dt or 0) >= 4 then
    local mult = math_max(1, floor((raw_iv + floor(s.dt / 2)) / s.dt))
    if mult % 2 == 0 and (mult + 1) * s.dt <= max_iv then
      mult = mult + 1
    end
    raw_iv = math_min(max_iv, mult * s.dt)
  end
  s.iv = raw_iv
  s.k = math_min(16, (s.k or 0) + 1)
  if O.det_split then
    local stagger = (unit * 37 + side * 13) % math_max(1, floor(raw_iv / 4))
    s.v = now + s.iv + stagger
  else
    s.v = now + s.iv
  end
  rec[9] = now
  return true, units
end

-- Public checkpoint entrypoint for `cert_v2` (`dispatch_check`) & tests.
function M.checkpoint(b, unit, rec, side, lines, now, p, force)
  if not (rec and rec.sq and lines and lines.input > 0) then
    return false, 0
  end
  local belt = rec[1]
  if not (belt and belt.valid) then
    return false, 0
  end
  local cur_ex = get_cur_ex(b, belt, unit, rec)
  local sides = lines.input == 2 and 1 or 2
  local a, z = side or 0, side or (sides - 1)
  local ok_all = true
  local total_u = 0
  for s_idx = a, z do
    local s = rec.sq[s_idx + 1]
    local ok, u = checkpoint_single_side(b, unit, rec, lines, s_idx, s, cur_ex, now, p, force ~= false)
    total_u = total_u + u
    if not ok then
      ok_all = false
    end
  end
  return ok_all, total_u
end

local function step_v1(b, unit, rec, lines, now)
  if not v1_on() then
    if rec.sq then
      rec.sq = nil
      if b.sqw then
        b.sqw[unit] = nil
      end
    end
    return false
  end
  local sq = rec.sq
  if not sq then
    return false
  end
  local cfg = storage.f3d_sq_cfg and storage.f3d_sq_cfg[unit]
  local sides = lines.input == 2 and 1 or 2
  local all = true
  for side = 0, sides - 1 do
    local s = sq[side + 1]
    if evid034() and pflow_steady_side(b, unit, side) then
      if s and (s.q or is_steady_st(s.st)) then
        s.st = ST_UNLEARNED
        s.q = false
        clear_verifying_win(b, unit, side)
      end
      all = false
    else
      if s and s.q and cfg and cfg >= (s.t or 0) then
        unsettle(b, unit, rec, side, nil, "set")
        clear_verifying_win(b, unit, side)
      end
      if s and s.q then
        local w = b.sqw and b.sqw[unit]
        if not (w and w[side + 1]) and now >= (s.v or 0) then
          if pressure() >= (tonumber(O.split_p) or 6) then
            if not s.pw then
              s.pw = true
              count("sq_skip_pressure")
            end
          else
            s.pw = nil
            b.sqw = b.sqw or {}
            w = b.sqw[unit] or { t0 = now }
            b.sqw[unit] = w
            w[side + 1] = { nx = 0 }
            count("sq_windows")
          end
        end
        if w and w[side + 1] then
          all = false
        end
      else
        all = false
      end
    end
  end
  if all then
    count("sq_quiet_steps")
  end
  return all
end

function M.step(b, unit, rec, lines, now, p)
  if not O.det_split then
    cleanup_det_splitq(b)
  end
  if not M.on() then
    if rec.sq then
      rec.sq = nil
      if b.sqw then
        b.sqw[unit] = nil
      end
    end
    return false
  end
  if O.det_split and rec[11] then
    if rec.sq then
      local sides = lines.input == 2 and 1 or 2
      for s_idx = 0, sides - 1 do
        local s = rec.sq[s_idx + 1]
        if s and (s.q or is_steady_st(s.st)) then
          unsettle(b, unit, rec, s_idx, nil, "actor", ST_UNCERTAIN)
        end
      end
    end
    return false
  end
  if not O.split_learn then
    return step_v1(b, unit, rec, lines, now)
  end
  local sq = rec.sq
  if not sq then
    return false
  end
  local cfg = storage.f3d_sq_cfg and storage.f3d_sq_cfg[unit]
  local belt = rec[1]
  local cur_ex = evid034() and nil or ((belt and belt.valid) and H.splitter_extra(belt) or 0)
  local sides = lines.input == 2 and 1 or 2
  local all = true
  for side = 0, sides - 1 do
    local s = sq[side + 1]
    if evid034() and pflow_steady_side(b, unit, side) then
      if s and (s.q or is_steady_st(s.st)) then
        s.st = ST_UNLEARNED
        s.q = false
        clear_verifying_win(b, unit, side)
      end
      all = false
    elseif s and is_steady_st(s.st) then
      if cur_ex == nil then
        cur_ex = get_cur_ex(b, belt, unit, rec)
      end
      if (cfg and cfg >= (s.t or 0)) or cur_ex ~= (s.ex or 0) then
        unsettle(b, unit, rec, side, nil, "set", ST_UNCERTAIN)
        all = false
      elseif now >= (s.v or 0) then
        local ok = checkpoint_single_side(b, unit, rec, lines, side, s, cur_ex, now, p, false)
        if not ok then
          all = false
        end
      else
        if O.det_split then
          count("det_sp_checks_avoided")
          local st = b.sxp and b.sxp[unit * 2 + side]
          if st and (st[1] ~= 0 or st[2] ~= 0) and now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) then
            count("sxp_beats")
            emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
            st[5] = now
          end
          if H.viewer_sp then
            local vr = s.st == ST_BLOCKED and "sq_blocked" or s.st == ST_EMPTY and "sq_empty" or "sq_flow"
            H.viewer_sp(unit, 1, vr)
          end
        end
        if H.mark then
          local i0, i1, o0, o1 = H.side_lines(lines, side)
          local mark_code = O.det_split and ((s.st == ST_EMPTY or s.st == ST_BLOCKED) and "sp_sleep" or "sp_equiv") or "quiet_split"
          local base = unit * LANE_KEYS
          H.mark(base + i0, mark_code)
          H.mark(base + i1, mark_code)
          H.mark(base + o0, mark_code)
          H.mark(base + o1, mark_code)
        end
      end
    else
      all = false
    end
  end
  if all then
    count("sq_quiet_steps")
  end
  return all
end

function M.teaching(rec, side, now)
  if O.split_quiet_packed == false or not M.on() then
    return false
  end
  if evid034() and rec and rec[1] and rec[1].valid then
    local b = storage and storage.f3d and storage.f3d.bs
    local unit = H.step_unit and H.step_unit()
    if not (unit and b and b.belts and b.belts[unit] == rec) then
      unit = rec[1].unit_number
    end
    if b and unit and pflow_steady_side(b, unit, side) then
      return false
    end
  end
  local s = rec.sq and rec.sq[side + 1]
  if not s then
    return true
  end
  if O.split_learn then
    return not ((is_steady_st(s.st) and now < (s.v or 0)) or now < (s.h or 0))
  end
  return not (s.q or s.op or now < (s.h or 0))
end

function M.teaching_active(rec, side, now)
  if not (O.split_learn and M.on() and rec and rec.sq) then
    return false
  end
  local s = rec.sq[side + 1]
  if not s or is_steady_st(s.st) then
    return false
  end
  return (s.n or 0) >= 1 and (s.lt or 0) > 0 and now - s.lt <= 64
end

local function release_holds_and_sleep(b, unit, rec, side, target_st, cur_ex, now, p, n_fi0, n_fi1, base_iv)
  -- Critical SplitSide Invariant: verify taught count and release any open sh/sxp hold BEFORE sleeping.
  local s = side_of(rec, side)
  if (s.n or 0) < (tonumber(O.split_teach) or 2) then
    return false
  end
  if O.det_split and target_st == ST_PRIO_SAT then
    local belt = rec[1]
    local lines = belt and belt.valid and H.lines_of(belt, unit)
    local li0, li1
    if lines and (lines.input or 0) > 0 then
      local i0, i1 = H.side_lines(lines, side)
      li0 = b.lanes and b.lanes[unit * LANE_KEYS + i0]
      li1 = b.lanes and b.lanes[unit * LANE_KEYS + i1]
    end
    local k = unit * 2 + side
    local st = b.sxp and b.sxp[k]
    local keep0 = li0 ~= nil and (li0[1] or 0) > 0 and ((li0[7] or 0) >= 2 or (st ~= nil and st[1] ~= 0 and n_fi0 == st[1]))
    local keep1 = li1 ~= nil and (li1[1] or 0) > 0 and ((li1[7] or 0) >= 2 or (st ~= nil and st[2] ~= 0 and n_fi1 == st[2]))
    if st and (keep0 or keep1) then
      if not keep0 then
        if li0 then li0[14] = nil end
        if st[1] ~= 0 then
          local since = st[3] or st[6] or now
          st[1] = 0
          st[7] = 0
          st[3] = now
          st[5] = now
          st[6] = since
          emit_sxp_row(p, unit, side, now, since, 0, st[2])
        end
      elseif not keep1 then
        if li1 then li1[14] = nil end
        if st[2] ~= 0 then
          local since = st[4] or st[6] or now
          st[2] = 0
          st[10] = 0
          st[4] = now
          st[5] = now
          st[6] = since
          emit_sxp_row(p, unit, side, now, since, st[1], 0)
        end
      end
    elseif not st and (keep0 or keep1) then
      if not keep0 and li0 then li0[14] = nil end
      if not keep1 and li1 then li1[14] = nil end
      if not keep0 and not keep1 and H.leave_sh_side then
        H.leave_sh_side(unit, rec, side, p)
      end
    else
      if st then
        H.sxp_leave(b, unit, side, p, n_fi0, n_fi1, true)
      end
      if H.leave_sh_side then
        H.leave_sh_side(unit, rec, side, p)
      end
    end
  else
    if b.sxp and b.sxp[unit * 2 + side] then
      H.sxp_leave(b, unit, side, p, n_fi0, n_fi1)
    end
    if H.leave_sh_side then
      H.leave_sh_side(unit, rec, side, p)
    end
  end
  local max_iv = math_max(60, tonumber(O.split_verify_max) or 3600)
  local iv = math_min(max_iv, math_max(24, base_iv))
  if target_st == ST_TRICKLE and (s.dt or 0) >= 4 then
    local mult = math_max(1, floor((iv + floor(s.dt / 2)) / s.dt))
    if mult % 2 == 0 and (mult + 1) * s.dt <= max_iv then
      mult = mult + 1
    end
    iv = math_min(max_iv, mult * s.dt)
  end
  s.st = target_st
  s.ex = cur_ex
  s.q = true
  s.t = now
  s.k = 0
  s.iv = iv
  if O.det_split then
    local stagger = (unit * 37 + side * 13) % math_max(1, floor(iv / 4))
    s.v = now + iv + stagger
  else
    s.v = now + iv
  end
  s.em = 0
  count("sq_settled")
  if target_st == ST_PACKED_FLOW then
    count("sq_steady_packed")
  elseif target_st == ST_PRIO_SAT then
    count("sq_steady_prio")
  elseif target_st == ST_TRICKLE then
    count("sq_steady_trickle")
  end
  if H.cert then
    H.cert.on_splitq_settled(b, unit)
  end
  return true
end

-- Called from `step_watch` when a side received crossing hints (`emit_hints`).
function M.taught(b, unit, rec, belt, side, now, p, id0, id1, out_fo0, out_fo1)
  if not M.on() then
    return
  end
  if O.det_split and rec and rec[11] then
    return
  end
  local lines = H.lines_of(belt, unit)
  if evid034() and pflow_steady_side(b, unit, side) then
    local s_pf = rec and rec.sq and rec.sq[side + 1]
    if s_pf and (s_pf.n or 0) > 0 and not is_steady_st(s_pf.st) then
      s_pf.n, s_pf.t0, s_pf.dt, s_pf.dv, s_pf.lt, s_pf.ag, s_pf.pf, s_pf.lo, s_pf.li, s_pf.sm =
        0, 0, 0, 0, 0, 0, 0, -1, -1, 0
    end
    return
  end
  local s = side_of(rec, side)
  if not O.split_learn then
    s.n = s.n + 1
    if s.q or s.n < (tonumber(O.split_teach) or 2) or now < (s.h or 0) then
      return
    end
    local ex = get_cur_ex(b, belt, unit, rec)
    if floor(ex / 3) % 3 ~= 0 then
      if not s.op then
        s.op = true
        count("sq_outprio")
      end
      return
    end
    s.op = nil
    local i0, i1 = H.side_lines(lines, side)
    SQ_IDXS[1], SQ_IDXS[2] = i0, i1
    for h = 1, 2 do
      local lr = b.lanes[unit * LANE_KEYS + SQ_IDXS[h]]
      if lr and (lr[1] or 0) >= 2 and (lr[7] or 0) >= 1 then
        if not s.bk then
          s.bk = true
          count("sq_backed")
        end
        return
      end
    end
    s.bk = nil
    s.q, s.t, s.k = true, now, 0
    s.v = now + math_max(1, tonumber(O.split_verify) or 300)
    count("sq_settled")
    if H.cert then
      H.cert.on_splitq_settled(b, unit)
    end
    if b.sxp and (b.sxp[unit * 2 + side]) then
      H.sxp_leave(b, unit, side, p)
    end
    return
  end

  if is_steady_st(s.st) and now < (s.v or 0) then
    return
  end
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  local lo0, lo1 = b.lanes[unit * LANE_KEYS + o0], b.lanes[unit * LANE_KEYS + o1]
  local li0, li1 = b.lanes[unit * LANE_KEYS + i0], b.lanes[unit * LANE_KEYS + i1]
  local cur_ex = get_cur_ex(b, belt, unit, rec)
  if (s.n or 0) > 0 and cur_ex ~= (s.ex or 0) then
    s.n, s.t0, s.dt, s.dv, s.lt, s.ag, s.pf, s.lo, s.li, s.sm = 0, 0, 0, 0, 0, 0, 0, -1, -1, 0
  end
  s.ex = cur_ex
  s.em = 0

  local n_fo0 = out_fo0 or (lo0 and lo0[10]) or 0
  local n_fo1 = out_fo1 or (lo1 and lo1[10]) or 0
  local n_fi0 = id0 or (li0 and li0[10]) or 0
  local n_fi1 = id1 or (li1 and li1[10]) or 0

  local ch0 = n_fo0 ~= 0 and (n_fo0 ~= (s.fo0 or 0) or (H.sig_changed ~= nil and H.sig_changed(lo0, o0)))
  local ch1 = n_fo1 ~= 0 and (n_fo1 ~= (s.fo1 or 0) or (H.sig_changed ~= nil and H.sig_changed(lo1, o1)))
  if not ch0 and not ch1 then
    s.fo0, s.fo1, s.fi0, s.fi1 = n_fo0, n_fo1, n_fi0, n_fi1
    return
  end
  local cur_o = (ch0 and ch1) and 2 or (ch0 and 0 or 1)
  local ci0 = n_fi0 ~= (s.fi0 or 0)
  local ci1 = n_fi1 ~= (s.fi1 or 0)
  local cur_i = (ci0 and ci1) and 2 or (ci0 and 0 or (ci1 and 1 or -1))

  s.n = (s.n or 0) + 1
  if s.n == 1 or (s.t0 or 0) == 0 then
    s.t0 = now
  end
  local prev_dt = s.dt or 0
  local dt_cur = (s.lt and s.lt > 0) and (now - s.lt) or 0
  if (s.lt or 0) > 0 and dt_cur > 0 then
    if s.n >= 2 and now > s.t0 then
      local mean_dt = floor((now - s.t0) / (s.n - 1) + 0.5)
      if prev_dt > 0 then
        local diff = math_abs(dt_cur - prev_dt)
        s.dv = floor(((s.dv or 0) * 3 + diff + 1) / 4)
      else
        s.dv = 0
      end
      s.dt = mean_dt
    else
      s.dt = dt_cur
      s.dv = 0
    end
  end
  s.lt = now
  s.sm = 0
  local dt_match = prev_dt > 0 and dt_cur > 0 and math_abs(dt_cur - prev_dt) <= math_max(6, floor(prev_dt / 2))

  local out_prio = floor(cur_ex / 3) % 3
  local has_flt = cur_ex < 0 or floor(cur_ex / 9) > 0
  local prio_or_flt = out_prio ~= 0 or has_flt

  if prio_or_flt then
    s.ag = (s.ag or 0) + 1
    if out_prio ~= 0 then
      local po = out_prio == 1 and lo0 or lo1
      if po and (po[1] or 0) >= 2 and (po[7] or 0) >= 2 then
        s.pf = (s.pf or 0) + 1
      end
    end
  else
    local room0 = not lo0 or (lo0[1] or 0) == 0 or ((lo0[1] or 0) == 1 and (lo0[3] or 0) < ROOM)
    local room1 = not lo1 or (lo1[1] or 0) == 0 or ((lo1[1] or 0) == 1 and (lo1[3] or 0) < ROOM)
    if cur_o == 2 or s.lo == -1 or s.lo == 2 or (cur_o >= 0 and cur_o ~= s.lo)
        or (cur_o == 0 and not room1) or (cur_o == 1 and not room0) then
      s.ag = (s.ag or 0) + 1
    else
      s.ag = 0
    end
  end

  if cur_o >= 0 then
    s.lo = cur_o
  end
  if cur_i >= 0 then
    s.li = cur_i
  end
  s.fo0, s.fo1, s.fi0, s.fi1 = n_fo0, n_fo1, n_fi0, n_fi1

  local teach = math_max(1, tonumber(O.split_teach) or 2)
  if s.n < teach or now < (s.h or 0) then
    return
  end

  local is_sxp = sxp_active()
  if not is_sxp then
    -- V1 clients still cannot hold backed inputs or output priority reliably.
    if out_prio ~= 0 then
      if not s.op then
        s.op = true
        count("sq_outprio")
      end
      return
    end
    SQ_IDXS[1], SQ_IDXS[2] = i0, i1
    for h = 1, 2 do
      local lr = b.lanes[unit * LANE_KEYS + SQ_IDXS[h]]
      if lr and (lr[1] or 0) >= 2 and (lr[7] or 0) >= 1 then
        if not s.bk then
          s.bk = true
          count("sq_backed")
        end
        return
      end
    end
  end
  s.op, s.bk = nil, nil

  local base_iv = math_max(24, tonumber(O.split_verify) or 300)
  if prio_or_flt then
    if (s.pf or 0) >= 2 or (s.ag or 0) >= 4 then
      release_holds_and_sleep(b, unit, rec, side, ST_PRIO_SAT, cur_ex, now, p, n_fi0, n_fi1, base_iv)
    end
    return
  end

  if (s.ag or 0) >= teach and dt_match then
    local packed_side = (H.split_packed and H.split_packed(b, unit, lines, side))
        or ((li0 and (li0[1] or 0) >= 2) or (li1 and (li1[1] or 0) >= 2))
    local target = packed_side and ST_PACKED_FLOW or ST_TRICKLE
    release_holds_and_sleep(b, unit, rec, side, target, cur_ex, now, p, n_fi0, n_fi1, base_iv)
  end
end

-- Observe idle empty / standing blocked sides (and priority-saturated standing sides) in `step_watch`.
function M.observe_standing(b, unit, rec, belt, lines, now, p)
  if not O.det_split then
    cleanup_det_splitq(b)
  end
  if not (O.split_learn and M.on() and sxp_active()) or not (belt and belt.valid) then
    return
  end
  if O.det_split and rec and rec[11] then
    return
  end
  local sides = lines.input == 2 and 1 or 2
  local evid = evid034()
  local cur_ex = evid and nil or H.splitter_extra(belt)
  local per = rec[15]
  local base_iv = math_min(24, math_max(6, tonumber(O.split_verify) or 300))
  local max_iv = math_max(60, tonumber(O.split_verify_max) or 3600)
  local out_prio, has_flt = nil, nil
  if cur_ex ~= nil then
    out_prio = floor(cur_ex / 3) % 3
    has_flt = cur_ex < 0 or floor(cur_ex / 9) > 0
  end

  for side = 0, sides - 1 do
    if not (evid and pflow_claims_side(b, unit, rec, lines, side)) then
      local s = side_of(rec, side)
      if not is_steady_st(s.st) and now >= (s.h or 0) then
        if cur_ex == nil then
          cur_ex = get_cur_ex(b, belt, unit, rec)
          out_prio = floor(cur_ex / 3) % 3
          has_flt = cur_ex < 0 or floor(cur_ex / 9) > 0
        end
        local i0, i1, o0, o1 = H.side_lines(lines, side)
        local li0 = b.lanes[unit * LANE_KEYS + i0]
        local li1 = b.lanes[unit * LANE_KEYS + i1]
        local lo0 = b.lanes[unit * LANE_KEYS + o0]
        local lo1 = b.lanes[unit * LANE_KEYS + o1]
        if li0 and li1 and lo0 and lo1 then
          local n_i0, n_i1 = li0[1] or 0, li1[1] or 0
          local n_o0, n_o1 = lo0[1] or 0, lo1[1] or 0
          if n_i0 == 0 and n_i1 == 0 and n_o0 == 0 and n_o1 == 0 then
            local any_live = false
            if (s.em or 0) >= 1 then
              SQ_IDXS[1], SQ_IDXS[2], SQ_IDXS[3], SQ_IDXS[4] = i0, i1, o0, o1
              for h = 1, 4 do
                local li = SQ_IDXS[h]
                local lr = b.lanes[unit * LANE_KEYS + li]
                local line = lines[li]
                if lr and lr[5] ~= now and lr[6] ~= now and line and #line > 0 then
                  lr[6], lr[7] = 0, 0
                  H.read_lane(b, belt, unit, li, lines, false, p, nil, nil, nil, nil, O.det_split and "split_wake" or nil)
                  any_live = true
                end
              end
            end
            if any_live then
              s.em = 0
            else
              s.em = (s.em or 0) + 1
            end
            if s.em >= 2 and not sxp_is_held(b, unit, side) and not rec[side == 0 and "sh0" or "sh1"] then
              s.st = ST_EMPTY
              s.ex = cur_ex
              s.q = true
              s.t = now
              s.k = 0
              s.iv = math_min(max_iv, base_iv)
              if O.det_split then
                local stagger = (unit * 37 + side * 13) % math_max(1, floor(s.iv / 4))
                s.v = now + s.iv + stagger
              else
                s.v = now + s.iv
              end
              s.fo0, s.fo1, s.fi0, s.fi1 = 0, 0, 0, 0
              count("sq_settled")
              count("sq_steady_empty")
              if H.cert then
                H.cert.on_splitq_settled(b, unit)
              end
            end
          else
            s.em = 0
            local need0 = (per and per[o0] == 0) and 1 or 2
            local need1 = (per and per[o1] == 0) and 1 or 2
            local still = (li0[7] or 0) >= 2 and (li1[7] or 0) >= 2 and (lo0[7] or 0) >= 2 and (lo1[7] or 0) >= 2
            local o0_blk = n_o0 >= need0 and (lo0[7] or 0) >= 2
            local o1_blk = n_o1 >= need1 and (lo1[7] or 0) >= 2
            local in_backed = (n_i0 >= 1 and (li0[7] or 0) >= 2) or (n_i1 >= 1 and (li1[7] or 0) >= 2)
            local blocked = in_backed and ((o0_blk and o1_blk)
                or (has_flt and out_prio == 0 and still and (o0_blk or o1_blk) and (s.n or 0) == 0))
            if blocked then
              local fo0 = n_o0 > 0 and front_uid_of(unit, o0, lines[o0], H.fns(lines, o0), lo0) or 0
              local fo1 = n_o1 > 0 and front_uid_of(unit, o1, lines[o1], H.fns(lines, o1), lo1) or 0
              local fi0 = n_i0 > 0 and (li0[10] or front_uid_of(unit, i0, lines[i0], H.fns(lines, i0), li0)) or 0
              local fi1 = n_i1 > 0 and (li1[10] or front_uid_of(unit, i1, lines[i1], H.fns(lines, i1), li1)) or 0
              local shifted_blk = (fo0 > 0 and (lo0[10] or 0) > 0 and fo0 ~= lo0[10])
                or (fo1 > 0 and (lo1[10] or 0) > 0 and fo1 ~= lo1[10])
              if not shifted_blk then
                s.ci0, s.pi0, s.ti0 = n_i0, li0[2] or -1, li0[4] or 0
                s.ci1, s.pi1, s.ti1 = n_i1, li1[2] or -1, li1[4] or 0
                s.co0, s.po0, s.to0 = n_o0, lo0[2] or -1, lo0[4] or 0
                s.co1, s.po1, s.to1 = n_o1, lo1[2] or -1, lo1[4] or 0
                s.fo0, s.fo1, s.fi0, s.fi1 = fo0, fo1, fi0, fi1
                s.st = ST_BLOCKED
                s.ex = cur_ex
                s.q = true
                s.t = now
                s.k = 0
                if O.det_split then
                  local blocked_max = math_min(max_iv, 1200)
                  local iv = math_min(blocked_max, base_iv)
                  local stagger = (unit * 37 + side * 13) % math_max(1, floor(iv / 4))
                  s.iv = iv
                  s.v = now + math_min(1200, iv + stagger)
                else
                  s.iv = math_min(max_iv, base_iv)
                  s.v = now + s.iv
                end
                count("sq_settled")
                count("sq_steady_blocked")
                if H.cert then
                  H.cert.on_splitq_settled(b, unit)
                end
              end
            elseif (out_prio ~= 0 or has_flt) and (s.n or 0) >= (tonumber(O.split_teach) or 2) then
              local po = out_prio == 1 and lo0 or lo1
              if out_prio ~= 0 and po and (po[1] or 0) >= 2 and (po[7] or 0) >= 2 then
                s.pf = (s.pf or 0) + 1
                if s.pf >= 2 then
                  local flow_base = math_max(24, tonumber(O.split_verify) or 300)
                  local fi0 = n_i0 > 0 and (li0[10] or 0) or 0
                  local fi1 = n_i1 > 0 and (li1[10] or 0) or 0
                  release_holds_and_sleep(b, unit, rec, side, ST_PRIO_SAT, cur_ex, now, p, fi0, fi1, flow_base)
                end
              end
            end
          end
        end
      end
    end
  end
end

function M.asked(b, key)
  local unit, i = floor((key - 1) / LANE_KEYS), (key - 1) % LANE_KEYS + 1
  local rec = b.belts and b.belts[unit]
  if not (rec and rec.sq and rec[1] and rec[1].valid) then
    return
  end
  local lines = H.lines_of(rec[1], unit)
  if lines.input == 0 or not lines[i] then
    return
  end
  local side = H.line_side(lines, i)
  local s = rec.sq[side + 1]
  if s and (s.q or is_steady_st(s.st)) then
    unsettle(b, unit, rec, side, tonumber(O.split_hold) or 1800, "bre", O.split_learn and ST_UNCERTAIN or ST_UNLEARNED)
    count("sq_miss_bre")
  elseif s and O.split_learn then
    s.ag = 0
    s.pf = 0
  end
end

local function read_line(unit, idx, line, into, half)
  local ok, contents = get_detailed_cached(unit, idx, line, nil)
  local back, n = -1, 0
  if ok and contents then
    for _, it in pairs(contents) do
      n = n + 1
      into[it.unique_id] = half
      local p = it.position * 256
      if p > back then
        back = p
      end
    end
  end
  return back, n
end

local function finish(b, unit, rec, side, w, missed)
  local s = rec.sq and rec.sq[side + 1]
  w[side + 1] = nil
  if not s then
    return
  end
  if missed then
    count("sq_v_miss")
    unsettle(b, unit, rec, side, tonumber(O.split_hold) or 1800, "miss")
    return
  end
  count(w.seen and "sq_v_ok" or "sq_v_idle")
  s.k = math_min(16, (s.k or 0) + 1)
  local base, top = math_max(1, tonumber(O.split_verify) or 300), tonumber(O.split_verify_max) or 3600
  s.v = game.tick + math_min(top, base * 2 ^ s.k)
end

function M.tick(b, p)
  local ws = b.sqw
  if not ws then
    return
  end
  local now = game.tick
  local units = {}
  for unit in pairs(ws) do
    units[#units + 1] = unit
  end
  table.sort(units)
  local any = false
  for _, unit in ipairs(units) do
    local w = ws[unit]
    local rec = b.belts[unit]
    local belt = rec and rec[1]
    if not (belt and belt.valid and rec.sq) or not M.on() then
      ws[unit] = nil
    else
      local lines = H.lines_of(belt, unit)
      local sides = lines.input == 2 and 1 or 2
      local ex = rec[20] or H.splitter_extra(belt)
      local filter = ex >= 9 or ex <= -10 -- (<= -10: an exact quality filter, belt_sim_read.lua)
      local live = false
      for side = 0, sides - 1 do
        local v = w[side + 1]
        if v then
          local i0, i1, o0, o1 = H.side_lines(lines, side)
          local ins, outs = {}, {}
          local _, m0 = read_line(unit, i0, lines[i0], ins, 0)
          local _, m1 = read_line(unit, i1, lines[i1], ins, 1)
          if v.full ~= false then
            v.full = m0 >= 2 or m1 >= 2
          end
          local b0, n0 = read_line(unit, o0, lines[o0], outs, 0)
          local b1, n1 = read_line(unit, o1, lines[o1], outs, 1)
          count("sq_reads", 4)
          local missed = false
          if v.f then
            local got0, got1 = 0, 0
            for uid in pairs(v.f) do
              local o = outs[uid]
              if o == 0 then
                got0 = got0 + 1
              elseif o == 1 then
                got1 = got1 + 1
              end
            end
            local n = got0 + got1
            if n > 0 then
              w.seen = true
              v.nx = v.nx + n
              count("sq_crossings", n)
              if not filter then
                if n == 1 then
                  local o = got0 == 1 and 0 or 1
                  if v.lo == o and ((o == 0 and v.r1) or (o == 1 and v.r0)) then
                    missed = true
                  end
                  v.lo = o
                elseif got0 == 2 or got1 == 2 then
                  if (got0 == 2 and v.r1) or (got1 == 2 and v.r0) then
                    missed = true
                  end
                  v.lo = got0 == 2 and 0 or 1
                end
              end
              if p then
                H.begin_step_dc(unit)
                H.emit_hints(unit, side, lines, p)
                H.clear_step_dc()
                count("sq_hints")
              end
            end
          end
          v.f = ins
          v.r0 = n0 == 0 or (n0 == 1 and b0 >= 0 and b0 < ROOM)
          v.r1 = n1 == 0 or (n1 == 1 and b1 >= 0 and b1 < ROOM)
          if missed or v.nx >= WANT or now - w.t0 >= WINDOW then
            local backed = not missed and v.nx == 0 and v.full == true
            finish(b, unit, rec, side, w, missed)
            if backed then
              unsettle(b, unit, rec, side, nil, "backed")
              local s = rec.sq and rec.sq[side + 1]
              if s then
                s.bk = true
              end
              count("sq_backed")
            end
          else
            live = true
          end
        end
      end
      if not live then
        ws[unit] = nil
      else
        any = true
      end
    end
  end
  if not any and next(ws) == nil then
    b.sqw = nil
  end
end

return M
