-- Splitters without reads (`/f3d-bs split_quiet`, off by default; for a client whose hello says `sq`).
--
-- A splitter side follows a rule with two bits of state (docs/BELT-DETERMINISM.md section 2): once the client has
-- been taught them by crossing hints (`bs` sx), it can carry the side on by itself. Measured (section 13): a single
-- splitter of any tier, with a filter or an input priority, stays right for as long as it was recorded with no read
-- at all; only an output priority does not (its rule is not settled), and in a network the first wrong crossing is a
-- tick's shift handed on by the splitter before, which the belts' own reads put right.
--
-- So a side that got split_teach hints (2) since it was loaded or set, with no output priority, is SETTLED: its
-- four lanes get no step check, no drift check, no hints and no packed rows. It is verified on a doubling interval
-- (split_verify ticks, 300, then twice that ... up to split_verify_max, 3600): for a few ticks its four lanes are read
-- every tick, every crossing is seen as it happens (told to the client as a hint, so it is taught again), and each is
-- held against the rule: two crossings running go to different outputs unless the other had no room. A crossing that
-- breaks it, the client asking for one of its lanes again (`bre`), or the splitter set again puts the side back on
-- hints (split_hold ticks before it may settle again after a miss). No verification is started while the governor's
-- pressure is at split_p or more: the side stays unread.
--
-- State: on the belt's record (b.belts[unit].sq = { [1] = side 0, [2] = side 1 }, a side { q settled, n hints seen,
-- k doublings, v the next verification's tick, h held until, t settled at }), per client, in storage; b.sqw the
-- verifications under way (unit -> { t0, [side + 1] = { lo last output, nx crossings, f the inputs' ids, r0/r1 room } });
-- storage.f3d_sq_cfg[unit] the tick a splitter was last set (an event: the same on every peer); kept only while
-- split_quiet is on, an entry dropped when its splitter is removed, the table when split_quiet is off (M.prune).
local options = require("scripts.belt_sim_options")
local write = require("scripts.belt_sim_write")

local M = {}
local H, B = nil, nil
local O = options.O
local LANE_KEYS = write.LANE_KEYS
local floor = math.floor

local WINDOW = 48 -- a verification lasts this many ticks at most
local WANT = 2 -- or until this many crossings were seen
local ROOM = 48 -- an output whose hindmost item is nearer its end than this (1/256) clearly had room

function M.init(h, b)
  H, B = h, b
end

local function count(name, n)
  local c = B.counts
  c[name] = (c[name] or 0) + (n or 1)
end

-- Whether this client's settled splitter sides go unread.
function M.on()
  if not O.split_quiet then
    return false
  end
  local c = storage.f3d.client
  return c ~= nil and c.sq == true and H.hints_active()
end

local function pressure()
  local g = storage.f3d_gov
  return g and g.p or 0
end

local function side_of(rec, side)
  local sq = rec.sq
  if not sq then
    sq = {}
    rec.sq = sq
  end
  local s = sq[side + 1]
  if not s then
    s = { q = false, n = 0, k = 0 }
    sq[side + 1] = s
  end
  return s
end

local function unsettle(b, unit, rec, side, hold, why)
  local s = rec.sq and rec.sq[side + 1]
  if not s then
    return
  end
  local was_q = s.q
  if was_q then
    count("sq_unsettled")
    count("sq_un_" .. why)
  end
  s.q, s.n, s.k, s.v, s.t = false, 0, 0, nil, nil
  if hold then
    s.h = game.tick + hold
  end
  if was_q and H.cert then
    H.cert.on_splitq_unsettle(b, unit)
  end
end

-- (tracker's configure listener, an event) A splitter was set again: every client's sides of it are taught again.
function M.configured(unit)
  if not O.split_quiet then
    storage.f3d_sq_cfg = nil
    return
  end
  storage.f3d_sq_cfg = storage.f3d_sq_cfg or {}
  storage.f3d_sq_cfg[unit] = game.tick
end

-- (tracker's remove listener, an event) A splitter removed: its last-set tick goes with it.
function M.removed(unit)
  local cfg = storage.f3d_sq_cfg
  if cfg and unit and cfg[unit] then
    cfg[unit] = nil
    if next(cfg) == nil then
      storage.f3d_sq_cfg = nil
    end
  end
end

-- (on_tick) split_quiet off: no last-set ticks kept (a save that had them while it was on, or from before this).
function M.prune()
  if storage.f3d_sq_cfg and not O.split_quiet then
    storage.f3d_sq_cfg = nil
  end
end

-- Whether side `side` of the splitter of record `rec` is settled and not being verified: nothing of it is read.
local function quiet(b, unit, rec, side)
  local sq = rec.sq
  local s = sq and sq[side + 1]
  if not (s and s.q) then
    return false
  end
  local w = b.sqw and b.sqw[unit]
  return not (w and w[side + 1])
end

-- (watch_lane, drift_check) Lane i of a splitter: on a settled side, not read.
function M.quiet_lane(b, unit, i, lines)
  local rec = b.belts[unit]
  if not (rec and rec.sq) or lines.input == 0 then
    return false
  end
  return quiet(b, unit, rec, H.line_side(lines, i))
end

function M.quiet_side(b, unit, rec, side)
  return rec.sq ~= nil and quiet(b, unit, rec, side)
end

-- (step_watch, a splitter's step) Its sides' state brought up to date. Returns whether every side is settled and
-- unread, so the step has nothing to do.
function M.step(b, unit, rec, lines, now)
  if not M.on() then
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
    if s and s.q and cfg and cfg >= (s.t or 0) then
      -- (Set again since it settled: taught again.)
      unsettle(b, unit, rec, side, nil, "set")
      if b.sqw and b.sqw[unit] then
        b.sqw[unit][side + 1] = nil
      end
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
  if all then
    count("sq_quiet_steps")
  end
  return all
end

-- (step_watch) A side packed end to end with one kind gets packed rows, not hints; for this client it is hinted until
-- it has been taught (split_quiet_packed, on; off: such a side keeps its rows and is never settled).
function M.teaching(rec, side, now)
  if O.split_quiet_packed == false or not M.on() then
    return false
  end
  local s = rec.sq and rec.sq[side + 1]
  return not (s and (s.q or s.op or now < (s.h or 0)))
end

-- (step_watch, after a side's hints went) The client was told a crossing of this side: taught once more; settled
-- once it has had split_teach of them, with no output priority and no hold.
function M.taught(b, unit, rec, belt, side, now, p)
  if not M.on() then
    return
  end
  local s = side_of(rec, side)
  s.n = s.n + 1
  if s.q or s.n < (tonumber(O.split_teach) or 2) or now < (s.h or 0) then
    return
  end
  local ex = H.splitter_extra(belt)
  if floor(ex / 3) % 3 ~= 0 then
    -- (An output priority: its rule is not settled; never unread.)
    if not s.op then
      s.op = true
      count("sq_outprio")
    end
    return
  end
  s.op = nil
  -- (An input lane standing full: the client's simulation does not yet hold backed-up lanes at a splitter as the
  -- game does, so such a side keeps its reads.)
  local lines = H.lines_of(belt, unit)
  local i0, i1 = H.side_lines(lines, side)
  for _, i in ipairs({ i0, i1 }) do
    local lr = b.lanes[unit * LANE_KEYS + i]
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
  s.v = now + math.max(1, tonumber(O.split_verify) or 300)
  count("sq_settled")
  if H.cert then
    H.cert.on_splitq_settled(b, unit)
  end
  -- (Its packed rows end with it: the client goes by the rule now.)
  if b.sxp and (b.sxp[unit * 2 + side]) then
    H.sxp_leave(b, unit, side, p)
  end
end

-- (belt_sim.resend, `bre`) The client has a lane otherwise than its checks say: if it is a settled side's, that side
-- goes back on hints.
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
  if s and s.q then
    unsettle(b, unit, rec, side, tonumber(O.split_hold) or 1800, "bre")
    count("sq_miss_bre")
    if b.sqw and b.sqw[unit] then
      b.sqw[unit][side + 1] = nil
    end
  end
end

-- A lane's items by unique id and its hindmost item's place (1/256 from its end; -1: empty).
local function read_line(line, into, half)
  local ok, contents = pcall(line.get_detailed_contents)
  local back, n = -1, 0
  if ok then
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
  s.k = math.min(16, (s.k or 0) + 1)
  local base, top = math.max(1, tonumber(O.split_verify) or 300), tonumber(O.split_verify_max) or 3600
  s.v = game.tick + math.min(top, base * 2 ^ s.k)
end

-- (belt_sim.tick, every tick) The verifications under way: each side's four lanes read, the crossings since the tick
-- before found by their ids, each held against the rule and told to the client.
function M.tick(b, p)
  local ws = b.sqw
  if not ws then
    return
  end
  local now = game.tick
  local any = false
  for unit, w in pairs(ws) do
    local rec = b.belts[unit]
    local belt = rec and rec[1]
    if not (belt and belt.valid and rec.sq) or not M.on() then
      ws[unit] = nil
    else
      local lines = H.lines_of(belt, unit)
      local sides = lines.input == 2 and 1 or 2
      local filter = floor((rec[20] or H.splitter_extra(belt)) / 9) > 0
      local live = false
      for side = 0, sides - 1 do
        local v = w[side + 1]
        if v then
          local i0, i1, o0, o1 = H.side_lines(lines, side)
          local ins, outs = {}, {}
          local _, m0 = read_line(lines[i0], ins, 0)
          local _, m1 = read_line(lines[i1], ins, 1)
          -- (An input holding its two items on every tick of the window: standing full.)
          if v.full ~= false then
            v.full = m0 >= 2 or m1 >= 2
          end
          local b0, n0 = read_line(lines[o0], outs, 0)
          local b1, n1 = read_line(lines[o1], outs, 1)
          count("sq_reads", 4)
          local missed = false
          if v.f then
            -- (The items that were on an input and are on an output now crossed this tick.)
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
                  -- (The same output twice running: only right when the other had no room the tick before.)
                  if v.lo == o and ((o == 0 and v.r1) or (o == 1 and v.r0)) then
                    missed = true
                  end
                  v.lo = o
                elseif got0 == 2 or got1 == 2 then
                  -- (Both inputs' items into one output on one tick: the other had room or it is a miss.)
                  if (got0 == 2 and v.r1) or (got1 == 2 and v.r0) then
                    missed = true
                  end
                  v.lo = got0 == 2 and 0 or 1
                end
              end
              -- (Told as it happened: the client is taught again.)
              if p then
                H.begin_step_dc(unit)
                H.emit_hints(unit, side, lines, p)
                H.clear_step_dc()
                count("sq_hints")
              end
            end
          end
          v.f = ins
          -- (Room an item could clearly have gone into next tick: empty, or its hindmost item well on.)
          v.r0 = n0 == 0 or (n0 == 1 and b0 >= 0 and b0 < ROOM)
          v.r1 = n1 == 0 or (n1 == 1 and b1 >= 0 and b1 < ROOM)
          if missed or v.nx >= WANT or now - w.t0 >= WINDOW then
            local backed = not missed and v.nx == 0 and v.full == true
            finish(b, unit, rec, side, w, missed)
            if backed then
              -- (Nothing crossed and an input stood full all the window: back on its reads, belt_sim_splitq.taught.)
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
