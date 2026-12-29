-- Steady packed splitter flow prediction & read-skipping (`/f3d-bs pflow off|shadow|on`, default `on`).
-- Models steady packed splitter sides (`ST_JAM` stationary backed-up, `ST_FLOW` continuous packed flow)
-- across `watch_split` visits without changing the wire schema (`PROTOCOL.md` unchanged).
--
-- Storage state lives in `b.pflow[unit * 2 + side]` (plain integer/boolean fields, deterministic across peers)
-- and is cleared completely when `pflow == "off"`.

local transport = require("scripts.transport")
local registry = require("scripts.registry")
local perf = require("scripts.perf")
local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")

local O = options.O
local LANE_KEYS = write.LANE_KEYS
local S = write.S
local floor = math.floor
local math_max = math.max
local math_min = math.min

if options.OPTIONS.pflow == nil then
  options.OPTIONS.pflow = "on"
  options.OPTION_ORDER[#options.OPTION_ORDER + 1] = "pflow"
  options.OPTION_VALUES.pflow = { off = true, shadow = true, on = true }
end
if options.OPTIONS.pflow_verify == nil then
  options.OPTIONS.pflow_verify = 36
  options.OPTION_ORDER[#options.OPTION_ORDER + 1] = "pflow_verify"
end
-- (pflow_lean) A side with a lane that isn't packed with one kind can't start to flow steady: observe() leaves it at the
-- first such lane, before asking the splitter's settings.
if options.OPTIONS.pflow_lean == nil then
  options.OPTIONS.pflow_lean = true
  options.OPTION_ORDER[#options.OPTION_ORDER + 1] = "pflow_lean"
end
options.read_options()

local GAP = 64
local CONFIRM_NEED = 2
local ST_LEARN = 0
local ST_JAM = 1
local ST_FLOW = 2
local ST_PARTIAL = 3

local ROLE_EMPTY = 0
local ROLE_STAND = 1
local ROLE_FLOW = 2

local FLOW_NONE = 0
local FLOW_VEL = 1
local FLOW_GAP = 2

local CONF_IV = { [0] = 2, [1] = 6, [2] = 30, [3] = 120, [4] = 300, [5] = 600 }

local M = {}
local H, BS = nil, nil

local SCR_LRS = { nil, nil, nil, nil }
local SCR_IDXS = { 0, 0, 0, 0 }
local SCR_INS = { 0, 0 }
local SCR_ROLES = { 0, 0, 0, 0 }
local SCR_PHASE = {}
local PF_INV_KEY = {
  wake = "pf_inv_wake", bre = "pf_inv_bre", edge = "pf_inv_edge",
  config = "pf_inv_config", edit = "pf_inv_edit", verify = "pf_inv_verify",
  downstream = "pf_inv_downstream",
}
local PF_FAIL_KEY = {
  config_change = "pf_fail_config_change", role = "pf_fail_role", unblock = "pf_fail_unblock",
  kind = "pf_fail_kind", gap = "pf_fail_gap", drain = "pf_fail_drain",
  jam = "pf_fail_jam", phase = "pf_fail_phase",
}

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

M.STATE = {
  LEARN = ST_LEARN,
  JAM = ST_JAM,
  FLOW = ST_FLOW,
  PARTIAL = ST_PARTIAL,
}

local function count(name, n)
  local c = BS and BS.counts
  if c then
    c[name] = (c[name] or 0) + (n or 1)
  end
end

local function mode_of()
  local m = O.pflow
  if m == "on" or m == "shadow" then
    return m
  end
  return "off"
end

local function evid034()
  return O.opt_034_master ~= false and O.split_evid_034 == true
end

function M.on()
  return mode_of() == "on"
end

function M.active()
  return mode_of() ~= "off"
end

local function verify_iv_base()
  local v = floor(tonumber(O.pflow_verify) or 36)
  return math_max(6, math_min(300, v))
end

local function adaptive_next_v(b, unit, side, s, now, promote)
  if O.det_split and O.det_adaptive_verify then
    local max_c = (s.st == ST_JAM) and 5 or 4
    local cur
    if promote then
      local recent_err = b and b.pf_err_t and b.pf_err_t[unit * 2 + side]
      cur = (recent_err and now - recent_err < 120) and 0 or 2
    else
      cur = math_min(max_c, (s.conf or 2) + 1)
    end
    local iv = CONF_IV[cur] or 6
    local stagger = (unit * 37 + side * 13) % math_max(1, floor(iv / 4))
    s.conf = cur
    s.iv = iv
    s.next_v = now + iv + stagger
    return
  end
  local base_iv = verify_iv_base()
  local max_iv = math_max(base_iv, math_min(300, base_iv * 4))
  if promote then
    s.iv = base_iv
  else
    s.iv = math_min(max_iv, math_max(base_iv, (s.iv or base_iv) * 2))
  end
  s.next_v = now + s.iv
end

local function cleanup_det_pflow(b, now)
  if not b then
    return
  end
  if b.det_pflow_on or b.det_audits_this_tick ~= nil or b.det_audit_tick ~= nil or b.pf_err_t ~= nil then
    b.det_pflow_on = nil
    b.det_audits_this_tick = nil
    b.det_audit_tick = nil
    b.pf_err_t, b.pf_err_s = nil, nil
    local pf = b.pflow
    if pf then
      local keys = {}
      for k in pairs(pf) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      for i = 1, #keys do
        local k = keys[i]
        local s = pf[k]
        if s then
          if s.st == ST_PARTIAL then
            pf[k] = nil
          else
            s.conf = nil
            s.verify_reason = nil
            if (s.iv or 0) > 300 then
              s.iv = 300
              s.next_v = math_min(s.next_v or (now + 300), now + 300)
            end
          end
        end
      end
    end
  end
end

local function is_steady_pflow_st(st)
  return st == ST_JAM or st == ST_FLOW or st == ST_PARTIAL
end

local function emit_sxp_row(p, unit, side, now, since, f0, f1)
  H.let_note(unit, side, since or now, f0, f1)
  BS.counts.sxp_rows = (BS.counts.sxp_rows or 0) + 1
  if not p then
    return
  end
  local sx = p.sx
  local m = #sx
  sx[m + 1], sx[m + 2], sx[m + 3], sx[m + 4] = S(unit), S(side), S(now), S(-1)
  sx[m + 5], sx[m + 6], sx[m + 7] = S(since or now), S(f0 or 0), S(f1 or 0)
end

local function eligible_unit(b, unit, rec, far)
  if not (b and rec and not far) then
    return false
  end
  local t = rec[14]
  if t ~= "splitter" and t ~= "lane-splitter" then
    return false
  end
  if rec[5] or rec[11] then
    return false
  end
  if rec[18] ~= nil then
    if not perf.on("splitter_fix") or (rec._ex_same or 0) < 2 then
      return false
    end
  end
  if O.freeze_watch and rec[24] and H.req_heat and H.req_heat() then
    return false
  end
  if (b.oset and b.oset[unit]) or (O.feed_edges and b.iset and b.iset[unit]) then
    return false
  end
  if O.crossings == "game" then
    return false
  end
  if not evid034() and O.split_quiet and H.splitq and H.splitq.on() then
    return false
  end
  return true
end

local function get_cur_ex(b, belt, unit, rec)
  if evid034() then
    if H.peek_splitter_meta_snap then
      local snap = H.peek_splitter_meta_snap(unit, game.tick)
      if snap ~= nil and not (rec and rec[19]) then
        return snap
      end
    end
    if rec and rec[20] ~= nil and not rec[19] then
      return rec[20]
    end
    if H.splitter_meta_snap then
      return H.splitter_meta_snap(b, belt, unit, rec)
    end
  end
  return (rec and rec[20]) or H.splitter_extra(belt)
end

local function splitq_owns_side(b, unit, rec, side)
  if not (evid034() and O.split_quiet and H.splitq and H.splitq.on and H.splitq.on() and rec and rec.sq) then
    return false
  end
  local s = rec.sq[side + 1]
  if not s then
    return false
  end
  if (s.st ~= nil and s.st >= 1 and s.st <= 5) or s.q == true then
    return true
  end
  local w = b and b.sqw and b.sqw[unit]
  return w ~= nil and w[side + 1] ~= nil
end

local function side_is_far(b, unit, rec)
  if H.fs and H.fs_band_of_unit then
    return H.fs_band_of_unit(b, unit) >= options.fs_tails_band()
  end
  if not O.splitter_tier then
    return false
  end
  local f = storage.f3d and storage.f3d.focus
  if not (f and rec and type(rec[2]) == "number" and type(rec[3]) == "number") then
    return false
  end
  if H.ahead.has(b, unit) then
    return false
  end
  local dx = rec[2] - f.x
  local dy = rec[3] - f.y
  if dx < 0 then dx = -dx end
  if dy < 0 then dy = -dy end
  return math_max(dx, dy) > options.splitter_near()
end

local function clear_unit_state(b, unit)
  local pf = b and b.pflow
  if not pf then
    return
  end
  pf[unit * 2] = nil
  pf[unit * 2 + 1] = nil
end

local function clear_side_state(b, unit, side)
  local pf = b and b.pflow
  if not pf then
    return
  end
  if side ~= nil then
    pf[unit * 2 + side] = nil
  else
    pf[unit * 2] = nil
    pf[unit * 2 + 1] = nil
  end
end

local function mark_dirty_lanes(b, unit, side, lines)
  if not (b and b.lanes and lines and (lines.input or 0) > 0) then
    return
  end
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  local base = unit * LANE_KEYS
  SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
  for h = 1, 4 do
    local lr = b.lanes[base + SCR_IDXS[h]]
    if lr then
      lr[6], lr[7] = 0, 0
      lr[10], lr[11] = nil, nil
      lr[14] = nil
    end
  end
end

function M.invalidate(b, unit, side, why, full_mark)
  if not (b and unit and b.pflow) then
    return
  end
  local pf = b.pflow
  local a, z = side or 0, side or 1
  local rec = b.belts and b.belts[unit]
  if rec and rec[14] == "lane-splitter" and z > 0 then
    z = 0
  end
  local had_steady = false
  for s_idx = a, z do
    local k = unit * 2 + s_idx
    local s = pf[k]
    if s then
      if is_steady_pflow_st(s.st) then
        had_steady = true
      end
      pf[k] = nil
    end
  end
  if had_steady then
    count("pf_invalidations")
    if why then
      count(PF_INV_KEY[why] or ("pf_inv_" .. why))
    end
    if (full_mark or (O.det_split and H.mark)) and rec and rec[1] and rec[1].valid then
      local lines = H.lines_of(rec[1], unit)
      for s_idx = a, z do
        if full_mark then
          mark_dirty_lanes(b, unit, s_idx, lines)
        end
        if O.det_split and H.mark and lines and (lines.input or 0) > 0 then
          local i0, i1, o0, o1 = H.side_lines(lines, s_idx)
          local base = unit * LANE_KEYS
          H.mark(base + i0, "sp_inval")
          H.mark(base + i1, "sp_inval")
          H.mark(base + o0, "sp_inval")
          H.mark(base + o1, "sp_inval")
        end
      end
    end
  end
end

function M.removed(b, unit)
  clear_unit_state(b, unit)
end

function M.on_bre(b, unit, side)
  if mode_of() == "off" then
    return
  end
  if O.det_split and side ~= nil then
    M.invalidate(b, unit, side, "bre", true)
  else
    M.invalidate(b, unit, nil, "bre", true)
  end
end

function M.wake_side(b, unit, side, why, wake_kind)
  if not M.on() or not (b and unit) then
    return
  end
  local pf = b.pflow
  if not pf then
    return
  end
  local rec = b.belts and b.belts[unit]
  local a, z = side or 0, side or 1
  if rec and rec[14] == "lane-splitter" and z > 0 then
    z = 0
  end
  if O.det_split and wake_kind ~= nil then
    local lines = (H.mark and rec and rec[1] and rec[1].valid) and H.lines_of(rec[1], unit) or nil
    local base = unit * LANE_KEYS
    for s_idx = a, z do
      local s = pf[unit * 2 + s_idx]
      if s then
        local match = (wake_kind == "unblock" and (s.st == ST_JAM or s.st == ST_PARTIAL))
          or (wake_kind == "jam" and (s.st == ST_FLOW or s.st == ST_PARTIAL))
        if match then
          if lines and (lines.input or 0) > 0 then
            local i0, i1, o0, o1 = H.side_lines(lines, s_idx)
            H.mark(base + i0, "sp_wake")
            H.mark(base + i1, "sp_wake")
            H.mark(base + o0, "sp_wake")
            H.mark(base + o1, "sp_wake")
          end
          M.invalidate(b, unit, s_idx, why or "wake", true)
        end
      end
    end
    return
  end
  if O.det_split and H.mark and rec and rec[1] and rec[1].valid then
    local lines = H.lines_of(rec[1], unit)
    if lines and (lines.input or 0) > 0 then
      local base = unit * LANE_KEYS
      for s_idx = a, z do
        if pf[unit * 2 + s_idx] then
          local i0, i1, o0, o1 = H.side_lines(lines, s_idx)
          H.mark(base + i0, "sp_wake")
          H.mark(base + i1, "sp_wake")
          H.mark(base + o0, "sp_wake")
          H.mark(base + o1, "sp_wake")
        end
      end
    end
  end
  if O.det_split and side ~= nil then
    M.invalidate(b, unit, side, why or "wake", true)
  else
    M.invalidate(b, unit, nil, why or "wake", true)
  end
end

function M.steady(b, unit)
  if not (M.on() and b and b.pflow and unit) then
    return false
  end
  local rec = b.belts and b.belts[unit]
  if not (rec and rec[1] and rec[1].valid) then
    return false
  end
  local sides = rec[14] == "lane-splitter" and 1 or 2
  for side = 0, sides - 1 do
    local s = b.pflow[unit * 2 + side]
    if not (s and is_steady_pflow_st(s.st)) then
      return false
    end
  end
  return true
end

local function packed_lane_info(lr)
  if not lr then
    return false, 0, nil, nil
  end
  local n = lr[1] or 0
  if n == 0 then
    return true, 0, nil, nil
  end
  local len = lr[9] or 256
  local p1, pn = lr[2] or -1, lr[3] or -1
  local kind, stack = lr[17], lr[18]
  local single_end = (n == 1 and p1 >= 0 and p1 <= GAP and p1 + GAP >= len and len - p1 <= GAP + 1)
  if (n < H.packed_n(lr) and not single_end) or p1 < 0 or p1 > GAP or len - pn > GAP + 1 or pn - p1 ~= GAP * (n - 1)
      or type(kind) ~= "number" or kind <= 0 or type(stack) ~= "number" or stack <= 0 then
    return false, n, nil, nil
  end
  return true, n, kind, stack
end

local function inspect_side(b, unit, lines, side)
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
  local base = unit * LANE_KEYS
  local kind, stack = nil, nil
  local has_in, has_out = false, false
  local packed = true
  for h = 1, 4 do
    local lr = b.lanes[base + SCR_IDXS[h]]
    SCR_LRS[h] = lr
    if not lr then
      packed = false
    else
      local ok, n, k, st = packed_lane_info(lr)
      if not ok then
        packed = false
      elseif n > 0 then
        if h <= 2 then
          has_in = true
        else
          has_out = true
        end
        if kind == nil then
          kind, stack = k, st
        elseif kind ~= k or stack ~= st then
          packed = false
        end
      end
    end
  end
  if not (has_in and has_out and kind ~= nil) then
    packed = false
  end
  return packed, kind or false, stack or false, SCR_LRS, SCR_IDXS
end

function M.side_steady(b, unit, side)
  if not (M.on() and b and b.pflow and unit and side ~= nil) then
    return false
  end
  local s = b.pflow[unit * 2 + side]
  return s ~= nil and is_steady_pflow_st(s.st)
end

function M.side_claims(b, unit, rec, lines, side)
  if not (evid034() and M.on() and b and rec and lines and (lines.input or 0) > 0 and side ~= nil) then
    return false
  end
  if splitq_owns_side(b, unit, rec, side) then
    return false
  end
  local pf = b.pflow
  local s = pf and pf[unit * 2 + side]
  if s and is_steady_pflow_st(s.st) then
    return true
  end
  if not eligible_unit(b, unit, rec, side_is_far(b, unit, rec)) then
    return false
  end
  local err_t = b.pf_err_t and b.pf_err_t[unit * 2 + side]
  if err_t and game.tick - err_t < 120 then
    return false
  end
  if s and s.st == ST_LEARN and (s.confirm or 0) >= 1 then
    return true
  end
  local packed = inspect_side(b, unit, lines, side)
  return packed == true
end

local function snapshot_lanes(s, lrs, roles, now)
  local lanes = s.lanes
  if not lanes then
    lanes = {}
    s.lanes = lanes
  end
  for h = 1, 4 do
    local lr = lrs[h]
    local n = lr and (lr[1] or 0) or 0
    local fu = lr and (lr[10] or 0) or 0
    local slot = lanes[h]
    if not slot then
      slot = {}
      lanes[h] = slot
    end
    slot.role = roles and roles[h] or (n == 0 and ROLE_EMPTY or ROLE_STAND)
    slot.n = n
    slot.p1 = lr and (lr[2] or -1) or -1
    slot.pn = lr and (lr[3] or -1) or -1
    slot.total = lr and (lr[4] or 0) or 0
    slot.len = lr and (lr[9] or 256) or 256
    slot.fu = fu
    slot.bu = lr and (lr[11] or 0) or 0
    slot.obs_t = lr and math_max(lr[5] or 0, lr[6] or 0, lr[12] or 0) or now
    slot.v_t = now
    slot.v_p1 = lr and (lr[2] or -1) or -1
    slot.v_fu = fu
  end
end

local function lane_fresh(lr, now)
  return lr ~= nil and (lr[5] == now or lr[6] == now or lr[12] == now)
end

local function id_fresh(lr, now)
  return lr ~= nil and (lr[5] == now or lr[12] == now)
end

local function in_id_fresh(b, unit, side, h, lr, now)
  if lr and (lr[5] == now or lr[12] == now) then
    return true
  end
  local st = b and b.sxp and b.sxp[unit * 2 + side]
  if not (st and st.check_t == now and lr) then
    return false
  end
  local si = h == 1 and 7 or 10
  local cur_fu = lr[10] or 0
  if cur_fu == 0 then
    return (st[7 + h] or 0) > 0 and (st[si] or 0) >= 2
  end
  return st[7 + h] == cur_fu and (st[si] or 0) >= 1
end

local function release_holds_for_flow(b, unit, rec, side, lines, p)
  local i0, i1 = H.side_lines(lines, side)
  local base = unit * LANE_KEYS
  local li0, li1 = b.lanes[base + i0], b.lanes[base + i1]
  local fi0 = li0 and (li0[10] or 0) or 0
  local fi1 = li1 and (li1[10] or 0) or 0
  if b.sxp and b.sxp[unit * 2 + side] then
    H.sxp_leave(b, unit, side, p, fi0, fi1, true)
  end
  if H.leave_sh_side then
    H.leave_sh_side(unit, rec, side, p)
  end
  if li0 then li0[14] = nil end
  if li1 then li1[14] = nil end
end

local function release_hold_for_half(b, unit, rec, side, flow_half, lines, p)
  local i0, i1 = H.side_lines(lines, side)
  local base = unit * LANE_KEYS
  local li_idx = flow_half == 1 and i0 or i1
  local li_flow = b.lanes[base + li_idx]
  if li_flow then
    li_flow[14] = nil
  end
  local k = unit * 2 + side
  local st = b.sxp and b.sxp[k]
  if st then
    local stand_half = 3 - flow_half
    local f_stand = st[stand_half] or 0
    if st[flow_half] ~= 0 then
      local now = game.tick
      local since = st[2 + flow_half] or st[6] or now
      local f0 = flow_half == 1 and 0 or f_stand
      local f1 = flow_half == 2 and 0 or f_stand
      st[flow_half] = 0
      st[flow_half == 1 and 7 or 10] = 0
      st[2 + flow_half] = now
      st[5] = now
      st[6] = since
      emit_sxp_row(p, unit, side, now, since, f0, f1)
    end
    if f_stand == 0 then
      b.sxp[k] = nil
      if rec then
        rec[side == 0 and "sh0" or "sh1"] = nil
      end
    end
  end
end

local function pred_flow_p1(pl, rate, flow_mode, dt)
  if flow_mode == FLOW_GAP then
    return pl.p1
  end
  return (pl.p1 - rate * dt) % GAP
end

local function check_shadow_prediction(b, belt, unit, rec, lines, side, s, cur_ex, now, packed, kind, stack, lrs)
  local is_shadow = mode_of() == "shadow"
  if is_shadow then
    count("pf_shadow_checked")
  end
  if cur_ex ~= s.ex then
    if is_shadow then
      count("pf_shadow_mismatch")
      count("pf_mm_ex")
    end
    return false, "ex"
  end

  local dt = now - (s.last_t or now)
  if dt <= 0 then
    return true, nil
  end

  if s.st == ST_JAM then
    local out_moved, in_moved, out_draining = false, false, false
    local in_only_fill, in_draining = true, false
    local outs_fresh, outs_id_fresh = true, true
    local kind_bad, gap_bad = false, false
    for h = 1, 4 do
      local pl = s.lanes[h]
      local lr = lrs[h]
      local n = lr and (lr[1] or 0) or 0
      local p1 = lr and (lr[2] or -1) or -1
      local pn = lr and (lr[3] or -1) or -1
      local total = lr and (lr[4] or 0) or 0
      local fu = lr and (lr[10] or 0) or 0
      local checked = lane_fresh(lr, now)
      local id_ok = id_fresh(lr, now)
      if h >= 3 and pl.n > 0 then
        if not checked then
          outs_fresh = false
        end
        if not id_ok then
          outs_id_fresh = false
        end
      end
      local changed_lane = false
      if checked then
        if n ~= pl.n or p1 ~= pl.p1 or pn ~= pl.pn or total ~= pl.total then
          changed_lane = true
        elseif n > 0 and id_ok and pl.fu > 0 and fu ~= pl.fu then
          changed_lane = true
        end
      end
      if n > 0 then
        local lok, _, lk, lst = packed_lane_info(lr)
        if not lok then
          if h >= 3 and (n < pl.n or p1 < pl.p1) and (not lr[17] or lr[17] == s.kind) then
            out_draining = true
          elseif h <= 2 and pn - p1 == GAP * (n - 1) and (not lr[17] or lr[17] == s.kind) then
            in_draining = true
          else
            gap_bad = true
          end
        elseif lk ~= s.kind or lst ~= s.stack then
          kind_bad = true
        end
      elseif h <= 2 and pl.n > 0 then
        in_draining = true
      end
      if changed_lane then
        if h >= 3 then
          out_moved = true
          if n < pl.n or p1 < pl.p1 or (id_ok and fu ~= pl.fu) then
            out_draining = true
          end
        else
          in_moved = true
          local benign_fill = (pl.n == 0)
            or (n > pl.n and p1 <= pl.p1 and (not id_ok or pl.fu == 0 or fu == pl.fu or pl.p1 > 0))
            or (p1 < pl.p1 and n >= pl.n and pl.p1 > 0)
          if not benign_fill then
            in_only_fill = false
          end
        end
      end
    end

    if out_moved or out_draining then
      if kind_bad then
        if is_shadow then
          count("pf_shadow_mismatch")
          count("pf_mm_kind")
        end
        return false, "kind"
      end
      if is_shadow then
        count("pf_shadow_unblocked")
      end
      return false, "unblock"
    end
    if kind_bad then
      if is_shadow then
        count("pf_shadow_mismatch")
        count("pf_mm_kind")
      end
      return false, "kind"
    end
    if in_moved then
      if not outs_fresh or not outs_id_fresh or in_only_fill or in_draining then
        -- Outputs were quiet-skipped/unchecked by ID (`FLOW_GAP`), or input filled/drained behind jam.
        if is_shadow then
          count("pf_shadow_unblocked")
        end
        return false, "unblock"
      end
      if is_shadow then
        count("pf_shadow_mismatch")
        count("pf_mm_jam_in")
      end
      return false, "jam_in"
    end
    if gap_bad or not packed then
      if in_draining then
        if is_shadow then
          count("pf_shadow_unblocked")
        end
        return false, "unblock"
      end
      if is_shadow then
        count("pf_shadow_mismatch")
        count("pf_mm_gap")
      end
      return false, "gap"
    end
    if is_shadow then
      count("pf_shadow_ok")
    end
    snapshot_lanes(s, lrs, nil, now)
    s.last_t = now
    s.confirm = (s.confirm or CONFIRM_NEED) + 1
    return true, nil
  end

  -- ST_FLOW prediction verification.
  local flow_stopped, flow_draining, in_unblocked, any_moved = false, false, false, false
  local phase_bad, role_bad, kind_bad, gap_bad = false, false, false, false
  local phase_n = 0
  for h = 1, 4 do
    local pl = s.lanes[h]
    local lr = lrs[h]
    local n = lr and (lr[1] or 0) or 0
    local p1 = lr and (lr[2] or -1) or -1
    local pn = lr and (lr[3] or -1) or -1
    local total = lr and (lr[4] or 0) or 0
    local fu = lr and (lr[10] or 0) or 0
    local checked = lane_fresh(lr, now)
    local id_ok = id_fresh(lr, now)
    if n > 0 then
      local lok, _, lk, lst = packed_lane_info(lr)
      if not lok then
        if pn - p1 == GAP * (n - 1) and (not lr[17] or lr[17] == s.kind) then
          flow_draining = true
        else
          gap_bad = true
        end
      elseif lk ~= s.kind or lst ~= s.stack then
        kind_bad = true
      end
    end
    if pl.role == ROLE_EMPTY then
      if n > 0 then
        role_bad = true
      end
    elseif pl.role == ROLE_STAND then
      if checked and (n ~= pl.n or p1 ~= pl.p1 or pn ~= pl.pn or total ~= pl.total
          or (n > 0 and id_ok and pl.fu > 0 and fu ~= pl.fu)) then
        if h >= 3 then
          flow_stopped = true
        else
          in_unblocked = true
        end
      end
    elseif pl.role == ROLE_FLOW then
      if n == 0 then
        flow_draining = true
      elseif checked then
        local lane_dt = (pl.obs_t and pl.obs_t > 0) and (now - pl.obs_t) or dt
        if lane_dt <= 0 then
          lane_dt = dt
        end
        local p1_pred = pred_flow_p1(pl, s.rate, s.flow_mode, lane_dt)
        local moved = (p1 ~= pl.p1) or (id_ok and pl.fu > 0 and fu ~= pl.fu) or (lr and lr[5] == now)
        if moved then
          any_moved = true
        end
        if p1 == pl.p1 and id_ok and pl.fu > 0 and fu == pl.fu then
          flow_stopped = true
        elseif p1 ~= p1_pred then
          -- Could be a mid-interval downstream stop, 1-side jam slowdown, transient stall, or genuine phase error.
          phase_bad = true
          if is_shadow then
            phase_n = phase_n + 1
            local row = SCR_PHASE[phase_n]
            if not row then
              row = {}
              SCR_PHASE[phase_n] = row
            end
            row.h, row.p1, row.fu = h, p1, fu
          end
        end
      end
    end
  end

  if kind_bad then
    if is_shadow then
      count("pf_shadow_mismatch")
      count("pf_mm_kind")
    end
    return false, "kind"
  end
  if flow_stopped and not gap_bad and not role_bad then
    if is_shadow then
      count("pf_shadow_jammed")
    end
    return false, "jam"
  end
  if flow_draining and not gap_bad and not role_bad then
    if is_shadow then
      count("pf_shadow_unblocked")
    end
    return false, "drain"
  end
  if in_unblocked and not gap_bad and not role_bad then
    if is_shadow then
      count("pf_shadow_unblocked")
    end
    return false, "unblock"
  end
  if phase_bad and not gap_bad and not role_bad and packed then
    if is_shadow then
      -- Defer 1 visit to separate mid-interval jam / transient stall from flowing phase bug.
      local pl_copy = {}
      for pi = 1, phase_n do
        local src = SCR_PHASE[pi]
        pl_copy[pi] = { h = src.h, p1 = src.p1, fu = src.fu }
      end
      s.pending_jam = { lanes = pl_copy, rate = s.rate, flow_mode = s.flow_mode, t = now, mm = "pf_mm_phase" }
      return true, "pending"
    end
    return false, "phase"
  end
  if gap_bad then
    if is_shadow then
      count("pf_shadow_mismatch")
      count("pf_mm_gap")
    end
    return false, "gap"
  end
  if role_bad then
    if is_shadow then
      count("pf_shadow_mismatch")
      count("pf_mm_role")
    end
    return false, "role"
  end
  if phase_bad then
    if is_shadow then
      count("pf_shadow_mismatch")
      count("pf_mm_phase")
    end
    return false, "phase"
  end

  if is_shadow then
    count("pf_shadow_ok")
  end
  for h = 1, 4 do
    SCR_ROLES[h] = s.lanes[h].role
  end
  snapshot_lanes(s, lrs, SCR_ROLES, now)
  s.last_t = now
  s.confirm = (s.confirm or CONFIRM_NEED) + 1
  return true, nil
end

local function resolve_pending_jam(s, lrs, now)
  local pj = s.pending_jam
  s.pending_jam = nil
  local lanes = pj and pj.lanes or {}
  local any_stopped = false
  local all_resumed = ((pj.flow_mode == FLOW_VEL or pj.flow_mode == FLOW_GAP)
    and pj.t ~= nil and now > pj.t and #lanes > 0)
  local dt = pj.t and (now - pj.t) or 0
  for i = 1, #lanes do
    local item = lanes[i]
    local lr = lrs[item.h]
    local p1 = lr and (lr[2] or -1) or -1
    local fu = lr and (lr[10] or 0) or 0
    local id_ok = id_fresh(lr, now)
    if (p1 == item.p1) and (not id_ok or item.fu == 0 or fu == item.fu) then
      any_stopped = true
    end
    if all_resumed then
      local p1_resumed = (item.p1 - pj.rate * dt) % GAP
      local moved_step = (p1 ~= item.p1) or (id_ok and item.fu > 0 and fu ~= item.fu)
      if not (lr and (lr[1] or 0) > 0 and p1 == p1_resumed and moved_step) then
        all_resumed = false
      end
    end
  end
  if any_stopped then
    count("pf_shadow_jammed")
  elseif all_resumed then
    count("pf_shadow_unblocked")
  else
    count("pf_shadow_mismatch")
    count(pj.mm)
  end
end

local function learn_step(b, belt, unit, rec, lines, side, pf, k, cur_ex, now, p, packed, kind, stack, lrs)
  if not packed then
    pf[k] = nil
    return
  end
  local s = pf[k]
  local rate = lines.v or 0
  if not (s and s.st == ST_LEARN and s.ex == cur_ex and s.kind == kind and s.stack == stack and s.rate == rate) then
    s = {
      st = ST_LEARN,
      ex = cur_ex,
      kind = kind,
      stack = stack,
      rate = rate,
      flow_mode = FLOW_NONE,
      confirm = 0,
      first_t = now,
      last_t = now,
    }
    snapshot_lanes(s, lrs, nil, now)
    pf[k] = s
    return
  end

  local dt = now - (s.last_t or now)
  if dt <= 0 then
    return
  end

  -- Classify each lane's transition from `s.lanes[h]` to `lrs[h]`.
  local roles = SCR_ROLES
  local any_flow, flow_in, flow_out = false, false, false
  local any_stand_in, any_stand_out = false, false
  local shift_proto = (rate * dt) % GAP
  local cand_mode = s.flow_mode
  local valid = true

  for h = 1, 4 do
    local pl = s.lanes[h]
    local lr = lrs[h]
    local n = lr and (lr[1] or 0) or 0
    local p1 = lr and (lr[2] or -1) or -1
    local pn = lr and (lr[3] or -1) or -1
    local total = lr and (lr[4] or 0) or 0
    local fu = lr and (lr[10] or 0) or 0
    local checked = lane_fresh(lr, now)
    local id_ok = id_fresh(lr, now)

    if n == 0 then
      if pl.n == 0 then
        roles[h] = ROLE_EMPTY
      else
        valid = false
        break
      end
    elseif pl.n == 0 then
      valid = false
      break
    else
      local same_pos = (n == pl.n and p1 == pl.p1 and pn == pl.pn and total == pl.total)
      local fu_changed = (id_ok and pl.fu > 0 and fu ~= pl.fu) or (lr[5] == now)
      local still = same_pos and (not id_ok or pl.fu == 0 or fu == pl.fu)
      if not checked and (lr[7] or 0) == 0 then
        valid = false
        break
      elseif not checked or still then
        roles[h] = ROLE_STAND
        if h <= 2 then any_stand_in = true else any_stand_out = true end
      else
        local lane_dt = (pl.obs_t and pl.obs_t > 0) and (now - pl.obs_t) or dt
        if lane_dt <= 0 then
          lane_dt = dt
        end
        local lane_proto = (rate * lane_dt) % GAP
        local shift_obs = (pl.p1 - p1) % GAP
        if cand_mode == FLOW_NONE then
          if shift_obs == lane_proto and (lane_proto ~= 0 or fu_changed) then
            cand_mode = FLOW_VEL
          elseif shift_obs == 0 and fu_changed then
            cand_mode = FLOW_GAP
          else
            valid = false
            break
          end
        else
          local exp_shift = (cand_mode == FLOW_VEL) and lane_proto or 0
          if shift_obs ~= exp_shift or (exp_shift == 0 and not fu_changed) then
            valid = false
            break
          end
        end
        roles[h] = ROLE_FLOW
        any_flow = true
        if h <= 2 then flow_in = true else flow_out = true end
      end
    end
  end

  if not valid then
    s.confirm = 0
    s.flow_mode = FLOW_NONE
    s.first_t = now
    s.last_t = now
    snapshot_lanes(s, lrs, nil, now)
    return
  end

  if not any_flow and any_stand_in and any_stand_out then
    -- Require fresh input ID confirmation before locking ST_JAM.
    local in_id_ok = true
    for h = 1, 2 do
      if roles[h] == ROLE_STAND and not in_id_fresh(b, unit, side, h, lrs[h], now) then
        in_id_ok = false
        break
      end
    end
    if not in_id_ok then
      s.last_t = now
      snapshot_lanes(s, lrs, roles, now)
      return
    end
    s.confirm = s.confirm + 1
    s.flow_mode = FLOW_NONE
    s.last_t = now
    snapshot_lanes(s, lrs, roles, now)
    if s.confirm >= CONFIRM_NEED then
      s.st = ST_JAM
      s.verify_reason = "jam"
      if mode_of() == "on" and O.det_split and O.det_equiv_flow and H.front_moved then
        local i0, i1, o0, o1 = H.side_lines(lines, side)
        SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
        for h = 1, 2 do
          local lr = lrs[h]
          local pl = s.lanes[h]
          if lr and pl and (lr[1] or 0) > 0 and (lr[5] ~= now and lr[12] ~= now) then
            local li = SCR_IDXS[h]
            local _, fu, bu = H.front_moved(lines[li], lr, H.fns(lines, li), unit, li)
            lr[10], lr[11], lr[12] = fu, bu, now
            pl.fu, pl.bu, pl.v_fu, pl.v_t, pl.v_p1 = fu or 0, bu or 0, fu or 0, now, lr[2] or -1
          end
        end
      end
      adaptive_next_v(b, unit, side, s, now, true)
      count("pf_learned_jam")
    end
    return
  end

  if any_flow and flow_in and flow_out then
    s.flow_mode = cand_mode
    s.confirm = s.confirm + 1
    s.last_t = now
    snapshot_lanes(s, lrs, roles, now)
    if s.confirm >= CONFIRM_NEED then
      local is_partial = O.det_split and O.det_equiv_flow and (any_stand_in or any_stand_out)
      s.st = is_partial and ST_PARTIAL or ST_FLOW
      s.verify_reason = is_partial and "partial" or "flow"
      if mode_of() == "on" and O.det_split and O.det_equiv_flow and H.front_moved then
        local i0, i1, o0, o1 = H.side_lines(lines, side)
        SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
        for h = 1, 4 do
          local lr = lrs[h]
          local pl = s.lanes[h]
          if lr and pl and (lr[1] or 0) > 0 and (lr[5] ~= now and lr[12] ~= now) then
            local li = SCR_IDXS[h]
            local _, fu, bu = H.front_moved(lines[li], lr, H.fns(lines, li), unit, li)
            lr[10], lr[11], lr[12] = fu, bu, now
            pl.fu, pl.bu, pl.v_fu, pl.v_t, pl.v_p1 = fu or 0, bu or 0, fu or 0, now, lr[2] or -1
          end
        end
      end
      adaptive_next_v(b, unit, side, s, now, true)
      count("pf_learned_flow")
      if mode_of() == "on" then
        if is_partial then
          if roles[1] == ROLE_FLOW and roles[2] == ROLE_FLOW then
            release_holds_for_flow(b, unit, rec, side, lines, p)
          else
            if roles[1] == ROLE_FLOW then
              release_hold_for_half(b, unit, rec, side, 1, lines, p)
            end
            if roles[2] == ROLE_FLOW then
              release_hold_for_half(b, unit, rec, side, 2, lines, p)
            end
          end
        else
          release_holds_for_flow(b, unit, rec, side, lines, p)
        end
      end
    end
    return
  end

  s.confirm = 0
  s.flow_mode = FLOW_NONE
  s.first_t = now
  s.last_t = now
  snapshot_lanes(s, lrs, nil, now)
end

-- (pflow_lean) Whether learn_step would only clear side `side`: one of its lanes isn't read yet or isn't packed with one
-- kind (inspect_side's answer "not packed", found at the first such lane).
local function not_packed(b, unit, lines, side)
  local lanes, base = b.lanes, unit * LANE_KEYS
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  local lr = lanes[base + i0]
  if not (lr and packed_lane_info(lr)) then
    return true
  end
  lr = lanes[base + i1]
  if not (lr and packed_lane_info(lr)) then
    return true
  end
  lr = lanes[base + o0]
  if not (lr and packed_lane_info(lr)) then
    return true
  end
  lr = lanes[base + o1]
  return not (lr and packed_lane_info(lr))
end

-- Called from `step_watch` after `watch_split` reads/hints complete (before `clear_step_dc`).
function M.observe(b, belt, unit, rec, lines, now, p, far, meta_changed, _changed)
  if mode_of() == "off" then
    if b and b.pflow then
      b.pflow = nil
    end
    return
  end
  if O.det_split then
    if b then b.det_pflow_on = true end
  else
    cleanup_det_pflow(b, now)
  end
  if not (b and rec and lines and (lines.input or 0) > 0) then
    return
  end
  if meta_changed or not eligible_unit(b, unit, rec, far) then
    clear_unit_state(b, unit)
    return
  end
  local pf = b.pflow
  if not pf then
    pf = {}
    b.pflow = pf
  end
  local cur_ex = nil
  local sides = lines.input == 2 and 1 or 2
  local sq_active = evid034() and O.split_quiet and H.splitq and H.splitq.on and H.splitq.on()
  for side = 0, sides - 1 do
    local k = unit * 2 + side
    if sq_active and splitq_owns_side(b, unit, rec, side) then
      pf[k] = nil
    else
      local err_t = sq_active and b.pf_err_t and b.pf_err_t[k]
      local steady = pf[k] and is_steady_pflow_st(pf[k].st)
      if err_t and now - err_t < 120 and not steady then
        pf[k] = nil
      elseif O.pflow_lean and not steady and not (pf[k] and pf[k].pending_jam) and not_packed(b, unit, lines, side) then
        pf[k] = nil
        count("pf_rested")
      else
        if cur_ex == nil then
          cur_ex = get_cur_ex(b, belt, unit, rec)
        end
        local s = pf[k]
        local packed, kind, stack, lrs = inspect_side(b, unit, lines, side)
        if s and s.pending_jam then
          resolve_pending_jam(s, lrs, now)
          pf[k] = nil
          s = nil
        end
        if s and is_steady_pflow_st(s.st) then
          if s.skip_t ~= now then
            local ok = check_shadow_prediction(b, belt, unit, rec, lines, side, s, cur_ex, now, packed, kind, stack, lrs)
            if not ok then
              pf[k] = nil
              if packed then
                learn_step(b, belt, unit, rec, lines, side, pf, k, cur_ex, now, p, packed, kind, stack, lrs)
              end
            end
          end
        else
          learn_step(b, belt, unit, rec, lines, side, pf, k, cur_ex, now, p, packed, kind, stack, lrs)
        end
      end
    end
  end
end

function M.quiet_side(b, unit, side, now)
  -- (The state first, the switch after: most sides have none, and this is asked several times a lane.)
  local pf = b and b.pflow
  local s = pf and unit and pf[unit * 2 + side]
  return s ~= nil and s ~= false and s.skip_t == (now or game.tick) and is_steady_pflow_st(s.st) and M.on()
end

function M.quiet_lane(b, unit, i, lines, now)
  if not (b and b.pflow and lines and (lines.input or 0) > 0) then
    return false
  end
  return M.quiet_side(b, unit, lines.input == 2 and 0 or (i - 1) % 2, now)
end

local function emit_jam_out_lane(rec, unit, i, now, p, b)
  local key = unit * LANE_KEYS + i
  local lr = b.lanes[key]
  if not lr then
    return
  end
  local qt = H.quiet_for(rec, lr)
  if not (qt > 0 and (lr[7] or 0) >= BS.quiet_after and now - (lr[6] or 0) < qt) then
    local c = (lr[7] or 0) + 1
    lr[6], lr[7] = now, c
    if perf.on("splitter_fix") and p and p.sent[key] ~= now
        and now - (lr[19] or -1e9) >= H.SPLIT_PC_TICKS and now - (lr[5] or -1e9) >= H.SPLIT_PC_TICKS then
      lr[19] = now
      BS.counts.pc = BS.counts.pc + 1
      local pc = p.pc
      local m = #pc
      pc[m + 1], pc[m + 2], pc[m + 3], pc[m + 4], pc[m + 5], pc[m + 6], pc[m + 7] =
        S(key), S(now), S(lr[1] or 0), S(lr[2] or -1), S(lr[3] or -1), 0, 0
      local pf_arr = p.pf
      if pf_arr then
        local pm = #pf_arr
        pf_arr[pm + 1], pf_arr[pm + 2], pf_arr[pm + 3], pf_arr[pm + 4], pf_arr[pm + 5] =
          S(key), S(now), S(lr[4] or 0), S(-1), S(0)
      end
    end
  else
    BS.counts.quiet = BS.counts.quiet + 1
  end
end

local function emit_jam_side(b, unit, rec, lines, side, s, now, p, skip_outs, verified)
  local k = unit * 2 + side
  local st = O.sx_packed and b.sxp and b.sxp[k]
  if O.det_split and not verified then
    if st and now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) and (st[1] ~= 0 or st[2] ~= 0) then
      BS.counts.sxp_beats = (BS.counts.sxp_beats or 0) + 1
      emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
      st[5] = now
    end
    s.last_t = now
    return
  end

  local i0, i1, o0, o1 = H.side_lines(lines, side)
  local base = unit * LANE_KEYS
  if not skip_outs then
    emit_jam_out_lane(rec, unit, o0, now, p, b)
    emit_jam_out_lane(rec, unit, o1, now, p, b)
  end

  SCR_INS[1], SCR_INS[2] = i0, i1
  for h = 1, 2 do
    local i = SCR_INS[h]
    local key = base + i
    local lr = b.lanes[key]
    if lr then
      lr[6] = now
      lr[7] = (lr[7] or 0) + 1
      if not st and O.hold_inputs and lr[14] and (lr[1] or 0) > 0 and p and p.sent[key] ~= now then
        BS.counts.held = (BS.counts.held or 0) + 1
        local sh = p.sh
        local m = #sh
        sh[m + 1], sh[m + 2] = S(key), S(now)
      elseif st then
        BS.counts.sxp_no_sh = (BS.counts.sxp_no_sh or 0) + 1
      end
    end
  end

  if st then
    if st[1] ~= 0 then st[3] = now end
    if st[2] ~= 0 then st[4] = now end
    st.check_t = now
    if now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) and (st[1] ~= 0 or st[2] ~= 0) then
      BS.counts.sxp_rows = (BS.counts.sxp_rows or 0) + 1
      BS.counts.sxp_beats = (BS.counts.sxp_beats or 0) + 1
      if p then
        local sx = p.sx
        local m = #sx
        sx[m + 1], sx[m + 2], sx[m + 3], sx[m + 4] = S(unit), S(side), S(now), S(-1)
        sx[m + 5], sx[m + 6], sx[m + 7] = S(st[6] or now), S(st[1] or 0), S(st[2] or 0)
      end
      st[5] = now
    end
  end
  s.last_t = now
end

local function advance_flow_side(b, unit, rec, lines, side, s, now, p)
  if s.st == ST_PARTIAL and O.det_split and O.det_equiv_flow then
    local st = b.sxp and b.sxp[unit * 2 + side]
    local i0, i1 = H.side_lines(lines, side)
    for h = 1, 2 do
      local pl = s.lanes[h]
      if pl and pl.role == ROLE_FLOW then
        local lr = b.lanes[unit * LANE_KEYS + (h == 1 and i0 or i1)]
        if (st and st[h] ~= 0) or (lr and lr[14]) then
          release_hold_for_half(b, unit, rec, side, h, lines, p)
        end
      end
    end
    st = b.sxp and b.sxp[unit * 2 + side]
    if st and now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) and (st[1] ~= 0 or st[2] ~= 0) then
      BS.counts.sxp_beats = (BS.counts.sxp_beats or 0) + 1
      emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
      st[5] = now
    end
  elseif (b.sxp and b.sxp[unit * 2 + side]) or rec[side == 0 and "sh0" or "sh1"] then
    release_holds_for_flow(b, unit, rec, side, lines, p)
  end
  local dt = now - (s.last_t or now)
  if dt <= 0 then
    return
  end
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
  local base = unit * LANE_KEYS
  for h = 1, 4 do
    local pl = s.lanes[h]
    local lr = b.lanes[base + SCR_IDXS[h]]
    if pl and lr and pl.role == ROLE_FLOW then
      local p1_new = pred_flow_p1(pl, s.rate, s.flow_mode, dt)
      local len = lr[9] or pl.len or 256
      local n_new = floor((len - 1 - p1_new) / GAP) + 1
      if n_new < 2 then n_new = 2 end
      local pn_new = p1_new + GAP * (n_new - 1)
      if pn_new >= len then
        n_new = n_new - 1
        pn_new = p1_new + GAP * (n_new - 1)
      end
      pl.p1, pl.pn, pl.n, pl.total = p1_new, pn_new, n_new, n_new * s.stack
      lr[1], lr[2], lr[3], lr[4] = pl.n, pl.p1, pl.pn, pl.total
      lr[6] = now
    elseif lr and not (O.det_split and s.st == ST_PARTIAL) then
      lr[6] = now
    end
  end
  s.last_t = now
end

local function fail_verify(b, unit, side, base, li, n, is_error, reason)
  count("pf_verify_fail")
  if is_error then
    count("pf_fail_error")
    if O.det_split and b then
      -- (An error counts for 120 ticks: the older ones are left out now and then.)
      local errs, now = b.pf_err_t or {}, game.tick
      if now - (b.pf_err_s or 0) >= 600 then
        local kept = {}
        for k, t in pairs(errs) do
          if now - t < 120 then
            kept[k] = t
          end
        end
        errs, b.pf_err_s = kept, now
      end
      b.pf_err_t = errs
      b.pf_err_t[unit * 2 + side] = game.tick
    end
  else
    count("pf_fail_regime")
  end
  if reason then
    count(PF_FAIL_KEY[reason] or ("pf_fail_" .. reason))
  end
  if O.det_split and H.mark and li then
    H.mark(base + li, "sp_miss", n)
  end
  M.invalidate(b, unit, side, "verify", true)
end

local function verify_side(b, belt, unit, rec, lines, side, s, cur_ex, now, p)
  count("pf_verify_checks")
  local i0, i1, o0, o1 = H.side_lines(lines, side)
  SCR_IDXS[1], SCR_IDXS[2], SCR_IDXS[3], SCR_IDXS[4] = i0, i1, o0, o1
  local base = unit * LANE_KEYS
  if cur_ex ~= s.ex then
    fail_verify(b, unit, side, base, i0, nil, false, "config_change")
    return false, 1
  end
  local units = 0
  local dt = now - (s.last_t or now)
  local det_equiv = O.det_split and O.det_equiv_flow
  local audit_code = O.det_split and "sp_audit" or (s.st == ST_JAM and "pf_verify_jam" or "pf_verify_flow")

  if s.st == ST_JAM then
    for h = 1, 4 do
      local pl = s.lanes[h]
      local li = SCR_IDXS[h]
      local lr = b.lanes[base + li]
      local line = lines[li]
      local f = H.fns(lines, li)
      local n, p1, pn, total = H.check_line(line, f)
      if H.mark then H.mark(base + li, audit_code, n) end
      units = units + H.CHECK_UNITS
      if not lr then
        fail_verify(b, unit, side, base, li, n, true, "role")
        return false, units
      end
      if n ~= pl.n or p1 ~= pl.p1 or pn ~= pl.pn or total ~= pl.total then
        local is_unblock = (n == 0 and pl.n > 0)
          or (h >= 3 and (n < pl.n or p1 < pl.p1) and total == n * s.stack)
          or (h <= 2 and n > pl.n and pn - p1 == GAP * (n - 1) and total == n * s.stack)
        if is_unblock then
          fail_verify(b, unit, side, base, li, n, false, "unblock")
        elseif total ~= n * s.stack then
          fail_verify(b, unit, side, base, li, n, true, "kind")
        else
          fail_verify(b, unit, side, base, li, n, true, "gap")
        end
        return false, units
      end
      if n > 0 and BS.identity and h <= 2 then
        local had_id = lr[10] ~= nil
        local shifted, fu, bu = H.front_moved(line, lr, f, unit, li)
        units = units + n * H.ITEM_UNITS
        lr[12] = now
        if not had_id then
          lr[10], lr[11] = fu, bu
          shifted = (pl.v_fu or 0) > 0 and fu ~= pl.v_fu
        end
        if shifted then
          fail_verify(b, unit, side, base, li, n, false, "unblock")
          return false, units
        end
        pl.v_t, pl.v_p1, pl.v_fu = now, p1, fu or 0
      end
    end
    count("pf_verify_ok")
    emit_jam_side(b, unit, rec, lines, side, s, now, p, false, true)
    adaptive_next_v(b, unit, side, s, now, false)
    return true, units
  end

  -- ST_FLOW / ST_PARTIAL periodic re-verification.
  local st = O.sx_packed and b.sxp and b.sxp[unit * 2 + side]
  for h = 1, 4 do
    local pl = s.lanes[h]
    local li = SCR_IDXS[h]
    local lr = b.lanes[base + li]
    local line = lines[li]
    local f = H.fns(lines, li)
    local n, p1, pn, total = H.check_line(line, f)
    if H.mark then H.mark(base + li, audit_code, n) end
    units = units + H.CHECK_UNITS
    if not lr then
      fail_verify(b, unit, side, base, li, n, true, "role")
      return false, units
    end
    if pl.role == ROLE_EMPTY then
      if n ~= 0 then
        fail_verify(b, unit, side, base, li, n, true, "role")
        return false, units
      end
    elseif pl.role == ROLE_STAND then
      if n ~= pl.n or p1 ~= pl.p1 or pn ~= pl.pn or total ~= pl.total then
        if n > 0 and total ~= n * s.stack then
          fail_verify(b, unit, side, base, li, n, true, "kind")
        elseif n > 0 and pn - p1 ~= GAP * (n - 1) then
          fail_verify(b, unit, side, base, li, n, true, "gap")
        else
          fail_verify(b, unit, side, base, li, n, false, "unblock")
        end
        return false, units
      end
      if det_equiv and n > 0 and BS.identity then
        local had_id = lr[10] ~= nil
        local shifted, fu, bu = H.front_moved(line, lr, f, unit, li)
        units = units + n * H.ITEM_UNITS
        lr[12] = now
        if not had_id then
          lr[10], lr[11] = fu, bu
          shifted = (pl.v_fu or 0) > 0 and fu ~= pl.v_fu
        end
        if shifted then
          fail_verify(b, unit, side, base, li, n, false, "unblock")
          return false, units
        end
        pl.v_t, pl.v_p1, pl.v_fu = now, p1, fu or 0
        if h <= 2 and st and st[h] ~= 0 then
          st[2 + h] = now
          st.check_t = now
        end
      end
    elseif pl.role == ROLE_FLOW then
      local len = lr[9] or pl.len or 256
      local p1_pred = pred_flow_p1(pl, s.rate, s.flow_mode, dt)
      local single_end = (n == 1 and p1 >= 0 and p1 <= GAP and p1 + GAP >= len and len - p1 <= GAP + 1)
      if n == 0 or (n < H.packed_n(lr) and not single_end and pn - p1 == GAP * (n - 1) and total == n * s.stack) then
        fail_verify(b, unit, side, base, li, n, false, "drain")
        return false, units
      end
      if total ~= n * s.stack then
        fail_verify(b, unit, side, base, li, n, true, "kind")
        return false, units
      end
      if (n < H.packed_n(lr) and not single_end) or pn - p1 ~= GAP * (n - 1) or len - pn > GAP + 1 then
        fail_verify(b, unit, side, base, li, n, true, "gap")
        return false, units
      end
      if p1 ~= p1_pred then
        if p1 == pl.v_p1 or p1 == pl.p1 then
          fail_verify(b, unit, side, base, li, n, false, "jam")
        else
          fail_verify(b, unit, side, base, li, n, true, "phase")
        end
        return false, units
      end
      if det_equiv and BS.identity and H.front_moved then
        local v_dt = now - (pl.v_t or s.last_t or now)
        local _, fu, bu, checked_items = H.front_moved(line, lr, f, unit, li, true)
        units = units + n * H.ITEM_UNITS
        lr[12] = now
        local exp_name = registry.item_name(s.kind)
        local kind_ok = checked_items ~= nil and exp_name ~= nil and #checked_items == n
        if kind_ok then
          for ci = 1, n do
            local ist = checked_items[ci].stack
            if not (ist and ist.valid_for_read and ist.name == exp_name and ist.count == s.stack) then
              kind_ok = false
              break
            end
            local okq, qn = pcall(get_stack_quality, ist)
            if okq and qn ~= nil and qn ~= "normal" then
              kind_ok = false
              break
            end
          end
        end
        if not kind_ok then
          fail_verify(b, unit, side, base, li, n, true, "kind")
          return false, units
        end
        if (s.flow_mode == FLOW_GAP or (s.rate > 0 and v_dt > 0 and s.rate * v_dt > (pl.v_p1 or GAP)))
            and (pl.v_fu or 0) > 0 and fu == pl.v_fu then
          fail_verify(b, unit, side, base, li, n, false, "jam")
          return false, units
        end
        lr[10], lr[11] = fu, bu
        pl.fu, pl.bu = fu or 0, bu or 0
        pl.v_t, pl.v_p1, pl.v_fu = now, p1, fu or 0
      elseif (det_equiv or total == n) and H.one_kind then
        local ok_id = H.one_kind(line, f)
        units = units + 1
        if ok_id ~= s.kind then
          fail_verify(b, unit, side, base, li, n, true, "kind")
          return false, units
        end
      end
      pl.n, pl.p1, pl.pn, pl.total = n, p1, pn, total
      lr[1], lr[2], lr[3], lr[4], lr[6] = n, p1, pn, total, now
    end
  end
  if det_equiv and s.st == ST_PARTIAL and st
      and now - (st[5] or -1e9) >= math_max(1, tonumber(O.sx_beat) or 300) and (st[1] ~= 0 or st[2] ~= 0) then
    BS.counts.sxp_beats = (BS.counts.sxp_beats or 0) + 1
    emit_sxp_row(p, unit, side, now, st[6], st[1], st[2])
    st[5] = now
  end
  count("pf_verify_ok")
  s.last_t = now
  adaptive_next_v(b, unit, side, s, now, false)
  return true, units
end

-- Called from `step_watch` when `lines.input > 0` before `begin_step_dc`.
-- Handles any verified steady side(s) (`pflow == "on"`).
-- Returns `true, units` if all sides of splitter `unit` were handled (skipping `watch_lane` / `sxp_side` / `step_dc`).
function M.step(b, belt, unit, rec, lines, now, p, far, leaving_hold)
  local m = mode_of()
  if m == "off" then
    if b and b.pflow then
      b.pflow = nil
    end
    cleanup_det_pflow(b, now)
    return false, 0
  end
  if O.det_split then
    if b then b.det_pflow_on = true end
  else
    cleanup_det_pflow(b, now)
  end
  if m ~= "on" or not (b and b.pflow and lines and (lines.input or 0) > 0) then
    return false, 0
  end
  if leaving_hold or (b.dwake and b.dwake[unit]) or not eligible_unit(b, unit, rec, far) then
    M.invalidate(b, unit, nil, "wake", true)
    return false, 0
  end
  if b.wake and b.wake[unit] then
    local ws = O.det_split and b.wake_side and b.wake_side[unit] or nil
    if (ws == 1 or ws == 2) and lines.input ~= 2 then
      M.invalidate(b, unit, ws - 1, "wake", true)
    else
      M.invalidate(b, unit, nil, "wake", true)
      return false, 0
    end
  end
  local pf = b.pflow
  local sides = lines.input == 2 and 1 or 2
  local cur_ex = nil
  local units, handled = 0, 0
  local all_jam_skip = (sides == 2) and not O.det_split
  if all_jam_skip then
    for side = 0, sides - 1 do
      local s = pf[unit * 2 + side]
      if not (s and s.st == ST_JAM and now < (s.next_v or 0)) then
        all_jam_skip = false
        break
      end
    end
    if all_jam_skip then
      for i = lines.input + 1, #lines do
        emit_jam_out_lane(rec, unit, i, now, p, b)
      end
    end
  end
  if O.det_split and O.det_adaptive_verify and b.det_audit_tick ~= now then
    b.det_audit_tick = now
    b.det_audits_this_tick = 0
  end
  local audit_cap = tonumber(O.det_audit_cap) or 16
  local sq_active = evid034() and O.split_quiet and H.splitq and H.splitq.on and H.splitq.on()
  for side = 0, sides - 1 do
    local s = pf[unit * 2 + side]
    if sq_active and splitq_owns_side(b, unit, rec, side) then
      if s then
        pf[unit * 2 + side] = nil
      end
      if (H.splitq.side_handled and H.splitq.side_handled(b, unit, rec, side, now))
          or (H.splitq.quiet_side and H.splitq.quiet_side(b, unit, rec, side)) then
        handled = handled + 1
      end
    elseif s and is_steady_pflow_st(s.st) then
      local due = now >= (s.next_v or 0)
      local deferred = false
      if due and O.det_split and O.det_adaptive_verify then
        if (b.det_audits_this_tick or 0) >= audit_cap then
          s.next_v = now + 1
          deferred = true
        else
          b.det_audits_this_tick = (b.det_audits_this_tick or 0) + 1
        end
      end
      if due and not deferred then
        if cur_ex == nil then
          cur_ex = get_cur_ex(b, belt, unit, rec)
        end
        local ok, u = verify_side(b, belt, unit, rec, lines, side, s, cur_ex, now, p)
        units = units + (u or 0)
        if ok then
          s.skip_t = now
          handled = handled + 1
        end
      else
        if s.st == ST_JAM then
          emit_jam_side(b, unit, rec, lines, side, s, now, p, all_jam_skip, false)
          count("pf_jam_skipped")
        else
          advance_flow_side(b, unit, rec, lines, side, s, now, p)
          count("pf_flow_skipped")
        end
        if H.mark then
          local why
          if O.det_split then
            why = s.st == ST_JAM and "sp_sleep" or "sp_equiv"
          else
            why = s.st == ST_JAM and "pf_jam" or "pf_flow"
          end
          local a, d, x, y = H.side_lines(lines, side)
          local base = unit * LANE_KEYS
          H.mark(base+a, why)
          H.mark(base+d, why)
          H.mark(base+x, why)
          H.mark(base+y, why)
        end
        if O.det_split then
          count("det_sp_checks_avoided")
          if H.viewer_sp then
            H.viewer_sp(unit, 1, s.verify_reason or "steady")
          end
        end
        count("pf_skipped")
        s.skip_t = now
        units = units + 0.3
        handled = handled + 1
      end
    elseif sq_active and H.splitq.side_handled and H.splitq.side_handled(b, unit, rec, side, now) then
      handled = handled + 1
    end
  end
  return handled == sides, units
end

-- Public checkpoint entrypoint for `belt_sim_cert.lua` when `pflow == "on"`.
function M.checkpoint(b, unit, rec, lines, now, p)
  if not (M.on() and b and b.pflow and rec and lines and (lines.input or 0) > 0) then
    return false, 0
  end
  local belt = rec[1]
  if not (belt and belt.valid) then
    return false, 0
  end
  local cur_ex = get_cur_ex(b, belt, unit, rec)
  local sides = lines.input == 2 and 1 or 2
  local total_u = 0
  for side = 0, sides - 1 do
    local s = b.pflow[unit * 2 + side]
    if not (s and is_steady_pflow_st(s.st)) then
      return false, total_u
    end
    local ok, u = verify_side(b, belt, unit, rec, lines, side, s, cur_ex, now, p)
    total_u = total_u + (u or 0)
    if not ok then
      return false, total_u
    end
  end
  return true, total_u
end

function M.reset()
  if BS and BS.counts then
    BS.counts.pf_shadow_checked = 0
    BS.counts.pf_shadow_mismatch = 0
    BS.counts.pf_skipped = 0
  end
end

function M.init(m, h)
  BS, H = m, h
  if BS and BS.counts then
    BS.counts.pf_shadow_checked = BS.counts.pf_shadow_checked or 0
    BS.counts.pf_shadow_mismatch = BS.counts.pf_shadow_mismatch or 0
    BS.counts.pf_skipped = BS.counts.pf_skipped or 0
  end
end

return M
