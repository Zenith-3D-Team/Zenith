-- The sources' schedule for belt_sim.lua (`/f3d-bs sched`, off by default; belt-predict P1 + P2, docs/PROTOCOL.md `bs`
-- ss / sv / sb). Mining drills put their items on a belt at a rate the game keeps: once two reads of a drill's
-- progress gave its rate, the tick of every later put is known. Each drill (and its productivity bar, a second
-- source) is checked once a put, on the first tick whose read can show it (one progress read and its drop lane's
-- items), instead of being polled every update; its drop belt is read then, the client told as before (the reads
-- belt_sim makes on a put), and the belt, when only drills drop on it, is no longer watched every update.
--
-- What the game does (measured on Factorio 2.1, art-src/alt/runs/belt-p1, plan section 7):
-- * Progress goes up by the same amount every tick and carries its overflow: 0.99569 + 0.01333 reads 0.00902 next.
--   It wraps only once it is past 1 (one that reaches exactly 1.0 reads 1.0 for a tick).
-- * The item is on the belt at the read after the one that shows the wrap, always at the same lane and line
--   position for a drill and belt (side, head-on, curve, underground entrance, splitter alike); a drill holding its
--   item (its spot taken) waits with its progress at one tick's worth past the wrap, status
--   waiting_for_space_in_destination, puts it the tick the spot frees (further back on the lane when that is where
--   the room is) and goes on from there.
-- * The productivity bar wraps the same way and its item comes on the read after its wrap too, a tick later and
--   behind the other when both wrap together.
--
-- Prediction (the client can do the same from `ss`): with prog0 and rate as 2^24 fixed point (p0q, rq) read on tick
-- t0, the k-th wrap is on the read t0 + j, j = floor((k * 2^24 - p0q) / rq) + 1, and its item is first on the
-- belt at the read of tick T_k = t0 + j + 1 (the put's tick, in the sense of an `sl` read on it). Each is checked on
-- T_k: the drop lane's items (a new unique id near the put spot) and the progress (p / rate gives the ticks since
-- the put, so a late check still names the put's tick).
--
-- Machine chains (`sched_mach`, kinds 4 and 5): below, "machine chains".
--
-- Kept per client in storage.f3d.bs (src, srq (the due list by tick: bs.sq is the square), srcl, srcb, srqc, srq_t; src_mach, srcm_bi, srcm_done for the chains), changed only in on_tick (belt_sim.tick)
-- from game reads: the same on every peer. What goes out (ss, sv, sb) is the payload's (module-local).

local registry = require("scripts.registry")
local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")
local profile = require("scripts.profile")
local world = require("scripts.world")
local requeue = require("scripts.belt_sim_requeue")

local function register_option(name, default)
  if options.OPTIONS[name] == nil then
    options.OPTIONS[name] = default
    options.OPTION_ORDER[#options.OPTION_ORDER + 1] = name
  end
  if options.O[name] == nil then
    options.O[name] = default
  end
end

register_option("sched_blocked_sleep", true)
register_option("opt_034_master", true)
register_option("drill_sched_034", true)

local floor, ceil = math.floor, math.ceil
local O = options.O

local M = {}
local H, BS

local function sched034()
  return O.opt_034_master ~= false and O.drill_sched_034 == true
end

local function drop_geom034()
  return sched034()
end

local FORECAST_KEYS = {
  slow = "sched_slow",
  blocked = "sched_blocked",
  unblocked = "sched_unblocked",
  late = "sched_late",
  lost = "sched_lost",
}

local function note_sched_count(name, delta)
  local d = delta or 1
  if sched034() then
    local c = BS and BS.counts
    if c then
      c[name] = (c[name] or 0) + d
    end
  end
  if profile and profile.note_count and (sched034() or (profile.prof034_on and profile.prof034_on())) then
    profile.note_count(name, d)
  end
end

local function note_sched_max(name, val)
  if val == nil or val < 0 then
    return
  end
  if sched034() then
    local c = BS and BS.counts
    if c and val > (c[name] or 0) then
      c[name] = val
    end
  end
  if profile and profile.note_max and (sched034() or (profile.prof034_on and profile.prof034_on())) then
    profile.note_max(name, val)
  end
end

local function note_forecast(kind)
  local key = FORECAST_KEYS[kind]
  if key then
    note_sched_count(key, 1)
  end
end

local LANE_KEYS = 8
local SCALE = 16777216 -- 2^24: rate and progress in ss / sv
M.SCALE = SCALE
-- Kinds (ss): 1 a drill, 6 its productivity bar, 4 an inserter putting a machine's products on a belt, 5 one taking
-- from a belt into a machine (sched_mach, below). A source's id is unit number * 8 + kind.
M.KIND_DRILL, M.KIND_BONUS = 1, 6
-- States (ss / sv): 0 running, 1 blocked on its belt, 2 starved (not for drills), 3 off (no power, no ore,
-- disabled, no fuel, no productivity), 4 gone (the client forgets it).
M.RUNNING, M.BLOCKED, M.STARVED, M.OFF, M.GONE = 0, 1, 2, 3, 4
local MEASURE = 10 -- ticks between the two reads that give a rate
local BACKOFF0, BACKOFF_MAX = 15, 180
local BLOCKED_SAFETY = 180 -- a blocked source looked at in full at least this often
local CHECK_UNITS = 2 -- a progress read and a lane's items
local LATE_TRIES = 3
-- A put held by its spot taken (status waiting_for_space after the wrap): the lane's count looked at every tick for up
-- to HOLD_TICKS, the put found the tick it comes (the cycle goes on from the put: the hold rule), then blocked.
local HOLD_TICKS = 60
-- (sched_noread, belt-predict P8, off by default) A client that predicts the drills' puts itself (hello `sp`, its
-- --belt-verify-predict) gets no read of the drop lane at a put on schedule (nor the tails and the put's watch window
-- after it): the check's sv, sent for every such put, names the game's item and where it is, and the client adopts
-- its own prediction by it. A drop belt goes back to reads (the client told as before) for NOREAD_QUIET ticks when a
-- source on it misses twice running, is held past NOREAD_HOLD ticks, is blocked or off (backed off); a belt something
-- else also puts on (rec[21] unset: an inserter, a loader, a circuit) is always read; a source is NOREAD_STEADY hits
-- on before its reads stop. A client that stops predicting (switched off, a rejoin without `sp`) has every drop belt
-- read again at once (NOREAD_SWEEP a tick). Which puts go unread is decided one put ahead and told: an sv's `hit` + 4
-- says the source's next put goes without a read (the client predicts only those: a put the bridge reads comes with
-- its read), and only a put so announced goes unread (unless a fallback came on its belt since).
local NOREAD_STEADY = 2
local NOREAD_HOLD = 8
local NOREAD_QUIET = 600
local NOREAD_SWEEP = 32

local function sid_of(unit, kind)
  return unit * 8 + kind
end

local function on()
  return O.sched == true
end
M.on = on

local function is_world()
  return O.sched_world == true
end

-- World-mode helpers kept in one table (Lua 5.2's 200-local / 60-upvalue limits).
local W = {}

function W.client_key(st)
  return st and st.client and st.client.port or nil
end

function W.client_state(ck)
  if not ck then
    return nil
  end
  local first = H.first_state()
  if first and first.client and first.client.port == ck then
    return first
  end
  local ex = storage.f3d_extra and storage.f3d_extra[ck]
  if ex and ex.client then
    return ex
  end
  return nil
end

function W.world_of(si, create)
  if not si then
    return nil
  end
  if not create then
    return storage.f3d_sched and storage.f3d_sched[si] or nil
  end
  storage.f3d_sched = storage.f3d_sched or {}
  local w = storage.f3d_sched[si]
  if not w then
    w = {
      si = si,
      world = true,
      src = {},
      srq = {},
      srcl = {},
      srcb = {},
      srqc = {},
      srq_t = game.tick,
      src_rn = storage.f3d_research_n or 0,
      actors_bi = {},
      mach_bi = {},
      mach_done = {},
      ldr_list = {},
      ldr_i = {},
      ldr_done = {},
      ag = {},
      srcln = {},
      srnr = {},
    }
    storage.f3d_sched[si] = w
  end
  return w
end

function W.sorted_keys(t)
  local ks = {}
  for k in pairs(t or {}) do
    ks[#ks + 1] = k
  end
  table.sort(ks)
  return ks
end

function W.is_active(st, si)
  return st ~= nil and st.client ~= nil and st.client.bs == true and st.hs_stage == nil
    and st.bs ~= nil and st.bs.si == si
end

function W.serve_raw(st, fn, ...)
  return H.serve_client(st, function(...)
    local old_raw = H.set_raw(transport.binary(2))
    local ok, r1, r2, r3 = pcall(fn, ...)
    H.set_raw(old_raw)
    if not ok then
      error(r1, 0)
    end
    return r1, r2, r3
  end, ...)
end

function W.remove_src(ctx, e)
  W.untrack_blocked(ctx, e)
  ctx.src[e.sid] = nil
  local l = e.drop and ctx.srcb[e.drop]
  if l then
    l[e.sid] = nil
    if next(l) == nil then
      ctx.srcb[e.drop] = nil
    end
  end
  if (e.k == M.KIND_FILL or e.k == M.KIND_DRAIN) and ctx.srcln then
    for _, u in ipairs({ e.u, e.nb }) do
      if u and ctx.srcln[u] == e.sid then
        ctx.srcln[u] = nil
      end
    end
  end
end

function W.unsub_client(w, ck)
  if not (w and ck) then
    return
  end
  if w.ag then w.ag[ck] = nil end
  if w.actors_bi then w.actors_bi[ck] = nil end
  if w.mach_bi then w.mach_bi[ck] = nil end
  if w.mach_done then w.mach_done[ck] = nil end
  if w.ldr_list then w.ldr_list[ck] = nil end
  if w.ldr_i then w.ldr_i[ck] = nil end
  if w.ldr_done then w.ldr_done[ck] = nil end
  if w.srcl and w.src then
    for _, sid in ipairs(w.srcl) do
      local e = w.src[sid]
      if e and e.clients and e.clients[ck] then
        e.clients[ck] = nil
        if next(e.clients) == nil then
          W.remove_src(w, e)
        end
      end
    end
  end
  if (not w.ag or next(w.ag) == nil) and (not w.src or next(w.src) == nil) and storage.f3d_sched then
    storage.f3d_sched[w.si] = nil
  end
end

function M.drop_client(s)
  local b = s and s.bs
  local ck = (b and b.sched_ck) or W.client_key(s)
  local si = b and b.si
  if b then
    b.sched_ck = nil
  end
  if not (ck and si and storage.f3d_sched) then
    return
  end
  local w = storage.f3d_sched[si]
  if w then
    W.unsub_client(w, ck)
  end
end

function M.clear_client(b)
  if b and b.src then
    b.src, b.srq, b.srcl, b.srcb, b.srqc, b.srq_t, b.src_bi, b.src_rn = nil, nil, nil, nil, nil, nil, nil, nil
    b.src_mach, b.srcm_done, b.srcm_bi = nil, nil, nil
    b.src_ldr, b.srcld_done, b.srcld_list, b.srcld_i, b.srcln = nil, nil, nil, nil, nil
    b.srnr, b.src_nr, b.src_rdq, b.src_rdi = nil, nil, nil, nil
    b.src_nrm, b.srnu, b.srnu_n, b.srnu_t = nil, nil, nil, nil
    b.shed, b.shed_low, b.shed_r, b.src_ag, b.src_snd, b.srcbt = nil, nil, nil, nil, nil, nil
    b.sched_blocked_belt = nil
    if H.clear_poll_alist then
      H.clear_poll_alist(b)
    end
  end
end

function M.clear_world()
  if storage.f3d_sched then
    storage.f3d_sched = nil
  end
end

function W.sync_poll_ctx(ctx, e)
  if not (H.sync_poll_actor and e and e.u) then
    return
  end
  if not ctx.world then
    H.sync_poll_actor(ctx, e.u)
    return
  end
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, ctx.si) and st.bs then
      H.sync_poll_actor(st.bs, e.u)
    end
  end
end

function W.clear_poll_world(w)
  if not (w and H.clear_poll_alist) then
    return
  end
  for ck in pairs(w.ag or {}) do
    local st = W.client_state(ck)
    if st and st.bs then
      st.bs.poll_alist = nil
    end
  end
end

function W.blocked_belt_of(e)
  if e.k == M.KIND_FILL then
    return e.nb
  elseif e.k == M.KIND_DRAIN then
    return e.u
  end
  return e.drop
end

function W.untrack_blocked(ctx, e)
  if not (e and e.bsleep) then
    return
  end
  local bu = e.bsleep_belt
  if bu and ctx and ctx.sched_blocked_belt then
    local sb = ctx.sched_blocked_belt[bu]
    if sb then
      sb[e.sid] = nil
      if next(sb) == nil then
        ctx.sched_blocked_belt[bu] = nil
      end
    end
  end
  e.bsleep = nil
  e.bsleep_belt = nil
end

function W.wake_blocked_ctx(ctx, belt_u, now)
  local sb = belt_u and ctx and ctx.sched_blocked_belt and ctx.sched_blocked_belt[belt_u]
  if not sb then
    return
  end
  local sids = {}
  for sid in pairs(sb) do
    sids[#sids + 1] = sid
  end
  ctx.sched_blocked_belt[belt_u] = nil
  table.sort(sids)
  for i = 1, #sids do
    local e = ctx.src and ctx.src[sids[i]]
    if e then
      e.bsleep = nil
      e.bsleep_belt = nil
      if not e.pk and e.s == M.BLOCKED then
        e.bt = nil
        if not e.due or e.due > now + 1 then
          local t = now + 1
          e.due = t
          local q = ctx.srq[t]
          if not q then
            q = {}
            ctx.srq[t] = q
          end
          q[#q + 1] = e.sid
        end
        BS.counts.sched_blocked_wakes = (BS.counts.sched_blocked_wakes or 0) + 1
      end
    end
  end
end

function W.wake_all_blocked(ctx, now)
  local sbb = ctx and ctx.sched_blocked_belt
  if not sbb then
    return
  end
  local belts = W.sorted_keys(sbb)
  for i = 1, #belts do
    W.wake_blocked_ctx(ctx, belts[i], now)
  end
  ctx.sched_blocked_belt = nil
end

function M.wake_belt(b, belt_u)
  if not (on() and O.sched_blocked_sleep and belt_u) then
    return
  end
  local now = game.tick
  if is_world() then
    local w = b and b.si and W.world_of(b.si, false)
    if w then
      W.wake_blocked_ctx(w, belt_u, now)
    end
  elseif b then
    W.wake_blocked_ctx(b, belt_u, now)
  end
end

function M.has_blocked_belt(b, belt_u)
  if not (on() and O.sched_blocked_sleep and belt_u) then
    return false
  end
  local ctx = is_world() and (b and b.si and W.world_of(b.si, false)) or b
  local sb = ctx and ctx.sched_blocked_belt and ctx.sched_blocked_belt[belt_u]
  if not sb then
    return false
  end
  for sid in pairs(sb) do
    local e = ctx.src and ctx.src[sid]
    if e and e.s == M.BLOCKED and (e.k == M.KIND_DRILL or e.k == M.KIND_BONUS) then
      return true
    end
  end
  return false
end

function W.any_client(w, e, fn)
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, w.si) and W.serve_raw(st, fn) then
      return true
    end
  end
  return false
end

function W.belt(w, e, u)
  if not u then
    return nil
  end
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, w.si) then
      local rec = st.bs.belts[u]
      if rec and rec[1].valid then
        return rec
      end
    end
  end
  return nil
end

-- Whether this client gets ss / sv / sb: the switch, the client's hello `ss` 1, a binary client of wire version 7+.
-- Under `sched_observe` off (default), only sent when the client predicts at least one kind (`sp`/`spm`/`spl`)
-- or `sched_plain_reads` is off, so Belt v1 (`ss=1` without `sp`) pays zero overhead.
local PRED = { d = "sp", m = "spm", l = "spl" }
local function sending()
  local c = storage.f3d.client
  if not (O.sched_send == true and c ~= nil and c.ss == true and (not transport.binary(1) or transport.binary(7))) then
    return false
  end
  if O.sched_observe or O.sched_plain_reads == false then
    return true
  end
  return c.sp == true or c.spm == true or c.spl == true
end
M.sending = sending

-- (sched_plain_reads, on; off: as before) Who may have a kind's sources taken off the polls. A client that does not
-- predict a kind itself draws what the reads tell it, so for it the schedule only looks on: the every-update polls,
-- the belt watch, the drift checks, tail reads and lane reads stay as with the schedule off, and the schedule's checks
-- send no reads of their own (the polls make them). Retiring is per client and per kind, for a client whose hello
-- says it predicts them: `sp` drills (and their productivity bars), `spm` machine chains, `spl` loaders
-- (storage.f3d.client, set from the hello: the same on every peer). Off: every client as one that predicts all three.
local function retires(g)
  if O.sched_plain_reads == false then
    return true
  end
  local c = storage.f3d.client
  return c ~= nil and c[PRED[g]] == true
end
M.retires = retires
-- Whether a kind's sources are kept for this client at all: it predicts them, or `sched_observe` is on while sent ss / sv.
-- For a client that neither predicts nor is observed nothing is armed, so the schedule costs it nothing.
local function arms(g)
  return retires(g) or (O.sched_observe and sending())
end
M.arms = arms
local function group_of(e)
  local k = e.k
  if k == 4 or k == 5 then
    return "m"
  elseif k == 2 or k == 3 then
    return "l"
  end
  return "d"
end

-- (sched_noread) In force: the switch, sending, and a client that predicts (hello `sp` 1).
local function noread_on()
  local c = storage.f3d.client
  return O.sched_noread == true and c ~= nil and c.sp == true and sending()
end
M.noread_on = noread_on

local function nr_count(k, v)
  BS.counts[k] = (BS.counts[k] or 0) + (v or 1)
end

-- (sched_noread) Drop belt e.drop back on reads for NOREAD_QUIET ticks (every source on it: a second drill's hold
-- reads the others' puts too).
local function nr_back(b, e, now, why)
  e.ok = 0
  e.nrn = nil
  if not e.drop then
    return
  end
  b.srnr = b.srnr or {}
  b.srnr[e.drop] = now + NOREAD_QUIET
  if noread_on() then
    nr_count("sched_nr_back_" .. why)
  end
  if H.cert and e.drop then
    H.cert.on_sched_miss(b, e.drop)
  end
end

-- (sched_noread) Whether this put's read is left out (counted by why not).
local function noread_ok(b, e, now)
  if not noread_on() then
    return false
  end
  local rec = e.drop and b.belts[e.drop]
  if not (rec and rec[21] == true) then
    nr_count("sched_nr_shared")
    return false
  end
  if not e.nrn then
    nr_count("sched_nr_steady")
    return false
  end
  -- (A fallback on its belt since the put was announced: read after all.)
  local q = b.srnr and b.srnr[e.drop]
  if q and q > now and q - NOREAD_QUIET > e.nrn then
    nr_count("sched_nr_quiet")
    return false
  end
  return true
end
M.noread_ok = noread_ok

-- (sched_noread) After a put is resolved: whether the source's next put goes unread, remembered (e.nrn, the tick of
-- the decision) and told in this put's sv (hit + 4). Steady (NOREAD_STEADY hits on), its belt only drills', no fallback
-- on it now.
local function nr_next(b, e, now)
  e.nrn = nil
  if not noread_on() or (e.ok or 0) < NOREAD_STEADY then
    return false
  end
  local rec = e.drop and b.belts[e.drop]
  if not (rec and rec[21] == true) then
    return false
  end
  local q = b.srnr and b.srnr[e.drop]
  if q then
    if q > now then
      return false
    end
    b.srnr[e.drop] = nil
  end
  e.nrn = now
  return true
end

local function state_of(b)
  if not b.src then
    b.src, b.srq, b.srcl, b.srcb, b.srqc = {}, {}, {}, {}, {}
    b.srq_t = game.tick
    b.src_bi = 1
  end
  return b
end

local function due_at(b, e, t)
  e.due = t
  local q = b.srq[t]
  if not q then
    q = {}
    b.srq[t] = q
  end
  q[#q + 1] = e.sid
end

function W.enter_blocked_sleep(ctx, e, now, fallback)
  e.ci_retry = nil
  if not O.sched_blocked_sleep then
    due_at(ctx, e, now + fallback)
    return
  end
  local bu = W.blocked_belt_of(e)
  if e.bsleep and e.bsleep_belt ~= bu then
    W.untrack_blocked(ctx, e)
  end
  if bu then
    ctx.sched_blocked_belt = ctx.sched_blocked_belt or {}
    local sb = ctx.sched_blocked_belt[bu]
    if not sb then
      sb = {}
      ctx.sched_blocked_belt[bu] = sb
    end
    if not sb[e.sid] then
      sb[e.sid] = true
      BS.counts.sched_blocked_sleeps = (BS.counts.sched_blocked_sleeps or 0) + 1
    end
    e.bsleep = true
    e.bsleep_belt = bu
  end
  due_at(ctx, e, now + fallback)
end

local function drill_progress(ent, kind)
  if kind == M.KIND_BONUS then
    return ent.bonus_mining_progress
  end
  return ent.mining_progress
end

local function status_name(ent)
  local ok, st = pcall(H.get_status, ent)
  if not ok then
    return "gone"
  end
  local S = defines.entity_status
  if st == S.working then
    return "working"
  elseif st == S.low_power then
    return "low_power"
  elseif st == S.waiting_for_space_in_destination then
    return "blocked"
  end
  return "off"
end

-- (Rounded down, rate and progress alike: the quotient in put_tick then errs late, never early, where a put
-- falls on a whole tick (a rate of 1/120 reads exactly 1.0 a tick before its wrap); the rounding drifts the
-- prediction a tick only after thousands of puts, and every miss starts it again from a read.)
local function quant(v)
  return floor(v * SCALE)
end

-- The k-th put after t0 by the sent parameters: its tick (first read with the item).
local function put_tick(e, k)
  local rq = e.rq
  if not rq or rq <= 0 then
    return nil
  end
  local j = floor((k * SCALE - e.p0q) / rq) + 1
  return e.t0 + j + 1
end
M.put_tick = put_tick

local function out_list(p, field)
  local l = p[field]
  if not l then
    l = {}
    p[field] = l
  end
  return l
end

local S = nil -- write.S, given at init

local function send_ss(b, e, p, s_ov, seq_ov)
  if not (p and sending()) then
    return
  end
  local l = out_list(p, "ss")
  local n = #l
  l[n + 1], l[n + 2], l[n + 3], l[n + 4] = S(e.sid), S(e.k), S(e.ln or 0), S(e.lp or -1)
  l[n + 5], l[n + 6], l[n + 7], l[n + 8] = S(e.itn and registry.item_id(e.itn) or 0), S(e.st or 1), S(e.rq or 0), S(e.p0q or 0)
  l[n + 9], l[n + 10], l[n + 11] = S(e.t0 or 0), S(seq_ov or e.seq), S(s_ov or e.s)
  BS.counts.sched_ss = (BS.counts.sched_ss or 0) + 1
end

-- sv: [id, seq, tick, hit, lane count, front pos, new uid, its pos, state, p0q, t0, rq].
local function send_sv(e, p, rec)
  if not (p and sending()) then
    return
  end
  local l = out_list(p, "sv")
  local n = #l
  l[n + 1], l[n + 2], l[n + 3], l[n + 4] = S(e.sid), S(e.seq), S(rec[1]), S(rec[2])
  l[n + 5], l[n + 6], l[n + 7], l[n + 8] = S(rec[3]), S(rec[4]), S(rec[5]), S(rec[6])
  l[n + 9], l[n + 10], l[n + 11], l[n + 12] = S(e.s), S(e.p0q or 0), S(e.t0 or 0), S(e.rq or 0)
  BS.counts.sched_sv = (BS.counts.sched_sv or 0) + 1
end

function W.ss_due(ctx, e)
  if not ctx.world then
    e.ss_due = true
    return
  end
  for _, sub in pairs(e.clients or {}) do
    sub.ss_due = true
  end
end

function W.actor(w, e)
  local best_a, best_drop_a
  local g = group_of(e)
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if not W.is_active(st, w.si) or not W.serve_raw(st, arms, g) then
      e.clients[ck] = nil
    else
      local b_k = st.bs
      local a = b_k.actors and b_k.actors[e.u]
      if not a then
        local sub = e.clients[ck]
        if sub.ss_sent then
          W.serve_raw(st, function()
            if sending() then
              local p_k = H.ensure_payload(st, b_k)
              send_ss(b_k, e, p_k, M.GONE, e.seq + 1)
            end
          end)
        end
        e.clients[ck] = nil
      else
        if not best_a then
          best_a = a
        end
        if not best_drop_a and e.drop and b_k.belts[e.drop] then
          best_drop_a = a
        end
      end
    end
  end
  return best_drop_a or best_a
end

function W.loader_rec(w, e)
  local best
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if not W.is_active(st, w.si) or not W.serve_raw(st, arms, "l") then
      e.clients[ck] = nil
    else
      local b_k = st.bs
      local rec = b_k.belts[e.u]
      if not (rec and rec[1].valid and rec[22]) then
        local sub = e.clients[ck]
        if sub.ss_sent then
          W.serve_raw(st, function()
            if sending() then
              local p_k = H.ensure_payload(st, b_k)
              send_ss(b_k, e, p_k, M.GONE, e.seq + 1)
            end
          end)
        end
        e.clients[ck] = nil
      elseif not best then
        best = rec
      end
    end
  end
  return best
end

function W.sv(ctx, e, p, rec, rep_n, sv_fn)
  if not ctx.world then
    local rec_k = sv_fn and sv_fn(storage.f3d, ctx, e) or rec
    if rep_n then
      e.rep = rep_n
      e.last_sv = rec_k
    end
    if rec_k then
      send_sv(e, p, rec_k)
    end
    return
  end
  if rep_n then
    e.last_sv = rec
  end
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, ctx.si) then
      local sub = e.clients[ck]
      W.serve_raw(st, function()
        local rec_k = sv_fn and sv_fn(st, st.bs, sub) or rec
        if rep_n then
          sub.rep = rep_n
          sub.last_sv = rec_k ~= rec and rec_k or nil
        end
        if rec_k and sending() then
          local p_k = H.ensure_payload(st, st.bs)
          send_sv(e, p_k, rec_k)
          sub.seq = e.seq
        end
      end)
    end
  end
end

function W.nr_back(ctx, e, now, why)
  if not ctx.world then
    return nr_back(ctx, e, now, why)
  end
  e.ok = 0
  e.nrn = nil
  if not e.drop then
    return
  end
  ctx.srnr = ctx.srnr or {}
  ctx.srnr[e.drop] = now + NOREAD_QUIET
  if W.any_client(ctx, e, noread_on) then
    nr_count("sched_nr_back_" .. why)
  end
  if H.cert then
    for _, ck in ipairs(W.sorted_keys(e.clients)) do
      local st = W.client_state(ck)
      if W.is_active(st, ctx.si) then
        W.serve_raw(st, function()
          H.cert.on_sched_miss(st.bs, e.drop)
        end)
      end
    end
  end
end

function W.noread_ok_world(w, drop_rec, e, now)
  if not (drop_rec and drop_rec[21] == true) then
    nr_count("sched_nr_shared")
    return false
  end
  if not e.nrn then
    nr_count("sched_nr_steady")
    return false
  end
  local q = w.srnr and w.srnr[e.drop]
  if q and q > now and q - NOREAD_QUIET > e.nrn then
    nr_count("sched_nr_quiet")
    return false
  end
  return true
end

function W.nr_next_world(w, drop_rec, e, now, any_nr)
  e.nrn = nil
  if not any_nr or (e.ok or 0) < NOREAD_STEADY then
    return false
  end
  if not (drop_rec and drop_rec[21] == true) then
    return false
  end
  local q = w.srnr and w.srnr[e.drop]
  if q then
    if q > now then
      return false
    end
    w.srnr[e.drop] = nil
  end
  e.nrn = now
  return true
end

-- The drop lane(s) to read: the learned one, or every line of the drop belt. Returns lines, from, to, belt record.
local function drop_lines(b, e)
  local rec = nil
  if e.drop then
    rec = b.world and W.belt(b, e, e.drop) or (b.belts and b.belts[e.drop])
  end
  if not (rec and rec[1].valid) then
    return nil
  end
  local lines = H.lines_of(rec[1], e.drop)
  if e.ln and e.ln > 0 then
    local i = e.ln - e.drop * LANE_KEYS
    if lines[i] then
      return lines, i, i, rec
    end
    e.ln, e.lp, e.lp_f, e.lp_spec = nil, nil, nil, nil
  end
  return lines, 1, #lines, rec
end

local function raw_dc(line)
  return line.get_detailed_contents()
end

-- The new item on the drop lanes since the last check (uid above e.ux), the one nearest the put spot. Returns its
-- line index, uid, pos (1/256), stack, the read lane's count and front pos; raises e.ux to the highest seen.
local function find_new(e, lines, i0, i1, late, step)
  local best_i, best_u, best_pos, best_stack, best_d = nil, nil, nil, nil, math.huge
  local top = e.ux or 0
  local cnt, front = 0, -1
  local newest = O.sched_find_newest
  local itn = newest and e.itn and e.itn ~= "" and e.itn or nil
  local use_dc = ((O.det_split and O.det_fullread_opt and O.det_dedup_reads) or sched034()) and H.get_dc and e.drop
  for i = i0, i1 do
    local line = lines[i]
    local f = H.fns and H.fns(lines, i)
    local ok, contents
    if use_dc then
      ok, contents = pcall(H.get_dc, e.drop * LANE_KEYS + i, line, f, "schedule")
    else
      if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
        H.count_dc_api(e.drop and (e.drop * LANE_KEYS + i) or nil, "schedule")
      end
      if f and f[3] then
        ok, contents = pcall(f[3])
      else
        ok, contents = pcall(raw_dc, line)
      end
    end
    if ok then
      if H.mark and e.drop then H.mark(e.drop * LANE_KEYS + i, "schedule", #contents) end
      if i0 == i1 then
        cnt = #contents
        front = contents[1] and floor(contents[1].position * 256 + 0.5) or -1
      end
      for _, it in ipairs(contents) do
        local u = it.unique_id
        if u > (e.ux or 0) then
          local pos = floor(it.position * 256 + 0.5)
          if newest then
            local sname = it.stack and it.stack.name
            if (not itn or sname == itn) and (not best_u or u > best_u) then
              best_i, best_u, best_pos, best_stack = i, u, pos, it.stack
            end
          else
            local d = e.lp and math.abs(pos + late * step - e.lp) or -u
            if (not e.lp or d <= 96 + late * step) and d < best_d then
              best_i, best_u, best_pos, best_stack, best_d = i, u, pos, it.stack, d
            end
          end
        end
        if u > top then
          top = u
        end
      end
    end
  end
  e.ux = top
  return best_i, best_u, best_pos, best_stack, cnt, front
end

local function line_len_raw(line)
  return #line
end

local function lane_count(lines, i, drop)
  local ok, n = pcall(line_len_raw, lines[i])
  if ok and H.mark and drop then H.mark(drop * LANE_KEYS + i, "schedule_count", n) end
  return ok and n or -1
end

-- A miss (or a state change): new parameters from this read, seq up, sv with them now and in two more updates.
local function rebase(b, e, p, now, prog, rate, state, rec, why, sv_fn)
  e.seq = e.seq + 1
  e.s = state
  e.p0q, e.t0 = quant(prog), now
  if rate and rate > 0 then
    e.rq = math.max(1, quant(rate))
  end
  e.kk, e.ev, e.lr = 0, 0, 0
  local rep_n = rec[2] % 4 == 2 and 0 or 2
  W.sv(b, e, p, rec, rep_n, sv_fn)
  if rep_n == 0 then
    -- (A held put: on its schedule by the hold rule, not a miss.)
    if not b.world then
      e.rep = 0
    end
    return
  end
  BS.counts.sched_miss = (BS.counts.sched_miss or 0) + 1
  if why then
    BS.counts["sched_miss_" .. why] = (BS.counts["sched_miss_" .. why] or 0) + 1
    note_forecast(why)
  end
  -- (sched_noread) A miss: this put read (below, as before); two running, or blocked / off: the belt read a while.
  e.ok = 0
  e.nrn = nil
  e.nm = (e.nm or 0) + 1
  if state == M.BLOCKED then
    W.nr_back(b, e, now, "blocked")
  elseif state == M.OFF then
    W.nr_back(b, e, now, "off")
  elseif e.nm >= 2 then
    W.nr_back(b, e, now, "miss")
  end
end

local function next_due(b, e, now)
  local t = put_tick(e, e.kk + 1)
  if not t or t <= now then
    t = now + 1
  end
  due_at(b, e, t)
end

local function drop_src(b, e, p)
  W.remove_src(b, e)
  e.s = M.GONE
  e.seq = e.seq + 1
  if not b.world then
    send_ss(b, e, p)
    if H.sync_poll_actor then
      H.sync_poll_actor(b, e.u)
    end
  else
    for _, ck in ipairs(W.sorted_keys(e.clients)) do
      local st = W.client_state(ck)
      if W.is_active(st, b.si) then
        W.serve_raw(st, function()
          if sending() then
            local p_k = H.ensure_payload(st, st.bs)
            send_ss(st.bs, e, p_k)
          end
          if H.sync_poll_actor then
            H.sync_poll_actor(st.bs, e.u)
          end
        end)
      end
    end
    e.clients = {}
  end
  BS.counts.sched_gone = (BS.counts.sched_gone or 0) + 1
end

local function set_drop(b, e, drop)
  if e.drop == drop then
    return
  end
  W.untrack_blocked(b, e)
  local l = e.drop and b.srcb[e.drop]
  if l then
    l[e.sid] = nil
    if next(l) == nil then
      b.srcb[e.drop] = nil
    end
  end
  e.drop, e.ln, e.lp, e.ux = drop or nil, nil, nil, nil
  e.lp_f, e.lp_spec, e.drop_tgen, e.spec_fb = nil, nil, nil, nil
  if drop then
    b.srcb[drop] = b.srcb[drop] or {}
    b.srcb[drop][e.sid] = true
  end
end

local function get_mining_target(e) return e.mining_target end
local function get_speed_bonus(e) return e.speed_bonus end
local function get_prod_bonus(e) return e.productivity_bonus end
local function get_mining_speed(e) return e.prototype.mining_speed end
local function get_mining_time(t) return t.prototype.mineable_properties.mining_time end
local function get_drops_full_belt_stacks(e) return e.prototype.drops_full_belt_stacks end
local function get_force_belt_stack_bonus(e) return e.force.belt_stack_size_bonus end

local function query_insert_spec(belt, drill)
  local pos = drill.drop_position
  if not pos then
    return nil
  end
  return belt.get_item_insert_specification(pos, drill.mirroring)
end

local function probe_can_insert_at(line, pos)
  return line.can_insert_at(pos)
end

local function line_front_raw(line, f)
  if f and f[2] then
    return f[2](1)
  end
  return line.get_item_position(1)
end

local DRILL_FULL_STACK_PROTO = {}
-- (Read once a tick, as belt_sim_hand.lua's.)
local FORCE_DRILL_STACK_BONUS = {}
local force_bonus_t = -1

function W.drill_non_stacking(ent, e)
  if (e and e.st or 1) > 1 then
    return false
  end
  local ename = ent and ent.name
  local df = ename and DRILL_FULL_STACK_PROTO[ename] or nil
  local has_df = df ~= nil
  if not has_df then
    local ok_d, raw_df = pcall(get_drops_full_belt_stacks, ent)
    if ok_d then
      df = raw_df == true
      has_df = true
      if ename then
        DRILL_FULL_STACK_PROTO[ename] = df
      end
    end
  end
  if has_df and not df then
    return true
  end
  if force_bonus_t ~= game.tick then
    force_bonus_t = game.tick
    for k in pairs(FORCE_DRILL_STACK_BONUS) do
      FORCE_DRILL_STACK_BONUS[k] = nil
    end
  end
  local f = ent and ent.force
  local fidx = f and f.index or nil
  local bonus = fidx and FORCE_DRILL_STACK_BONUS[fidx] or nil
  if bonus == nil then
    local ok_b, raw_b = pcall(get_force_belt_stack_bonus, ent)
    if not ok_b then
      return true
    end
    bonus = type(raw_b) == "number" and raw_b or 0
    if fidx then
      FORCE_DRILL_STACK_BONUS[fidx] = bonus
    end
  end
  return bonus == 0
end

function W.can_probe_blocked(ent, e, lines, i0)
  if not (sched034() and lines and i0 and lines[i0] and e and e.ln and e.lp) then
    return false, nil
  end
  if not W.drill_non_stacking(ent, e) then
    return false, nil
  end
  local lp_pos = e.lp_f or (e.lp / 256)
  local ok_ci, can = pcall(probe_can_insert_at, lines[i0], lp_pos)
  if ok_ci and type(can) == "boolean" then
    return true, can
  end
  return false, nil
end

function W.resolve_drop_spec(ctx, e, ent, rec, bump_ss)
  if not (drop_geom034() and e and e.drop and ent and ent.valid) then
    return false, false
  end
  if not rec then
    rec = ctx.world and W.belt(ctx, e, e.drop) or (ctx.belts and ctx.belts[e.drop])
  end
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return false, false
  end
  local ok, li, lp_raw = pcall(query_insert_spec, belt, ent)
  if not ok or type(li) ~= "number" or type(lp_raw) ~= "number" or li < 1 or li ~= floor(li) or lp_raw < 0 then
    return false, false
  end
  local lines = H.lines_of and H.lines_of(belt, e.drop)
  if not (lines and lines[li]) then
    return false, false
  end
  local new_ln = e.drop * LANE_KEYS + li
  local new_lp = floor(lp_raw * 256 + 0.5)
  local changed = (e.ln ~= new_ln or e.lp ~= new_lp)
  e.ln = new_ln
  e.lp = new_lp
  e.lp_f = lp_raw
  e.lp_spec = true
  e.spec_fb = nil
  if rec._tgen ~= nil then
    e.drop_tgen = rec._tgen
  else
    e.drop_tgen = nil
  end
  if bump_ss and changed and e.seq and e.seq > 0 then
    e.seq = e.seq + 1
    W.ss_due(ctx, e)
  end
  return true, changed
end

function W.seed_ux(ctx, e, lines, i0, i1)
  if not lines then
    return
  end
  if not drop_geom034() then
    find_new(e, lines, i0, i1, 0, lines.v or 8)
    return
  end
  if e.ux ~= nil then
    return
  end
  local step = lines.v or 8
  for i = i0, i1 do
    if lane_count(lines, i, e.drop) > 0 then
      find_new(e, lines, i, i, 0, step)
    end
  end
  e.ux = e.ux or 0
end

function W.lane_summary(lines, i0, i1, drop)
  if not (lines and i0 and i1 and i0 == i1 and lines[i0]) then
    return 0, -1
  end
  local n = lane_count(lines, i0, drop)
  if n <= 0 then
    return 0, -1
  end
  local f = H.fns and H.fns(lines, i0)
  local ok, p1 = pcall(line_front_raw, lines[i0], f)
  local front = (ok and type(p1) == "number") and floor(p1 * 256 + 0.5) or -1
  return n, front
end

function W.rate_matches(e, arate)
  if arate == nil then
    return false
  end
  if arate == 0 then
    return (e.dr_raw == 0 or e.dr_raw == nil) and e.s == M.OFF and (e.rq == nil or e.rq == 0)
  end
  if e.dr_raw ~= nil then
    return e.dr_raw > 0 and math.abs(arate - e.dr_raw) <= 1e-12 and quant(arate) == e.rq
  end
  return e.s == M.RUNNING and e.rq ~= nil and e.rq == math.max(1, quant(arate))
end

function W.can_reuse_drill(ctx, e, ent, drop_u)
  if not (ent and ent.valid) or e.pk or e.m or e.hold or e.low_power then
    return false
  end
  if (e.drop or nil) ~= (drop_u or nil) then
    return false
  end
  local arate = W.drill_rate(ent, e.k)
  if not W.rate_matches(e, arate) then
    return false
  end
  local st = status_name(ent)
  if e.s == M.RUNNING and st == "working" then
    if e.dr_raw == nil then
      e.dr_raw = arate
    end
    return true
  elseif e.s == M.OFF and arate == 0 and e.k == M.KIND_BONUS then
    if e.dr_raw == nil then
      e.dr_raw = 0
    end
    return true
  elseif e.s == M.BLOCKED and st == "blocked" then
    if e.dr_raw == nil then
      e.dr_raw = arate
    end
    return true
  end
  return false
end

-- Analytical tick-0 drill mining rate: mining_speed * (1 + speed_bonus) / (mining_time * 60),
-- scaled by productivity_bonus for KIND_BONUS. Returns nil when mining_target is unset (falls back to MEASURE).
function W.drill_rate(ent, kind)
  if not (ent and ent.valid) then
    return nil
  end
  local ok_ms, ms = pcall(get_mining_speed, ent)
  local ok_mt, mt = pcall(get_mining_target, ent)
  if not (ok_ms and ms and ms > 0 and ok_mt and mt and mt.valid) then
    return nil
  end
  local ok_tm, mtime = pcall(get_mining_time, mt)
  if not (ok_tm and mtime and mtime > 0) then
    return nil
  end
  local ok_sb, sb = pcall(get_speed_bonus, ent)
  local base = ms * (1 + (ok_sb and sb or 0)) / (mtime * 60)
  if kind == M.KIND_BONUS then
    local ok_pb, pb = pcall(get_prod_bonus, ent)
    local pbonus = (ok_pb and pb) or 0
    return pbonus > 0 and (base * pbonus) or 0
  end
  return base
end
M.drill_rate = W.drill_rate

function W.init_analytical(ctx, e, ent, v, now, rate)
  W.untrack_blocked(ctx, e)
  e.lpr, e.lt = v, now
  e.m = nil
  e.ok = 0
  e.nrn = nil
  if sched034() then
    e.hold = nil
    e.dr_raw = rate
    e.low_power = nil
  end
  if rate == 0 then
    e.s = M.OFF
    e.rq = nil
    e.bo = BACKOFF_MAX
    e.seq = e.seq + 1
    W.ss_due(ctx, e)
    due_at(ctx, e, now + e.bo)
    return
  end
  local st = status_name(ent)
  if sched034() and st == "low_power" then
    e.low_power = true
  end
  e.rq = math.max(1, quant(rate))
  e.p0q, e.t0 = quant(v), now
  e.kk, e.ev, e.lr, e.bo = 0, 0, 0, BACKOFF0
  if drop_geom034() and not e.spec_fb then
    W.resolve_drop_spec(ctx, e, ent, nil, false)
  end
  e.seq = e.seq + 1
  W.ss_due(ctx, e)
  local lines, i0, i1 = drop_lines(ctx, e)
  if lines then
    if drop_geom034() then
      W.seed_ux(ctx, e, lines, i0, i1)
    else
      find_new(e, lines, i0, i1, 0, lines.v or 8)
    end
  end
  if st == "blocked" then
    e.s = M.BLOCKED
    if sched034() and W.can_probe_blocked(ent, e, lines, i0) then
      e.bn = -1
    else
      e.bn = lines and lane_count(lines, i0, e.drop) or -1
    end
    e.bt = now
    W.enter_blocked_sleep(ctx, e, now, O.sched_blocked_sleep and BLOCKED_SAFETY or 6)
  elseif st == "off" then
    e.s = M.OFF
    due_at(ctx, e, now + e.bo)
  else
    e.s = M.RUNNING
    next_due(ctx, e, now)
  end
end

function W.on_research_drill(ctx, e, now)
  if e.pk then
    return
  end
  local a = ctx.world and W.actor(ctx, e) or (ctx.actors and ctx.actors[e.u])
  local ent = a and a[1]
  if not (ent and ent.valid) then
    return
  end
  local arate = W.drill_rate(ent, e.k)
  if arate ~= nil then
    if W.rate_matches(e, arate) then
      if e.dr_raw == nil then
        e.dr_raw = arate
      end
      return
    end
    if e.s == M.OFF and arate == 0 and e.dr_raw == 0 then
      return
    end
    local ok, v = pcall(drill_progress, ent, e.k)
    local prog = ok and v or 0
    W.init_analytical(ctx, e, ent, prog, now, arate)
    return
  end
  W.untrack_blocked(ctx, e)
  local ok, v = pcall(drill_progress, ent, e.k)
  e.lpr, e.lt = ok and v or 0, now
  e.dr_raw, e.low_power = nil, nil
  e.m = true
  e.hold = nil
  due_at(ctx, e, now + MEASURE)
end

-- (Re)arms a drill's two sources: uses analytical tick-0 mining rate when mining_target is valid,
-- falling back to MEASURE warmup when mining_target is unavailable.
function M.arm(b, unit, a)
  if not on() or not a or not a[4] or not arms("d") then
    return
  end
  local now = game.tick
  if is_world() then
    local ck = b.sched_ck or W.client_key(storage.f3d)
    if not ck then
      return
    end
    b.sched_ck = ck
    local w = W.world_of(b.si or world.surface().index, true)
    for _, kind in ipairs({ M.KIND_DRILL, M.KIND_BONUS }) do
      local sid = sid_of(unit, kind)
      local e = w.src[sid]
      local measure = false
      local fresh = false
      if not e then
        e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0,
          clients = {} }
        w.src[sid] = e
        w.srcl[#w.srcl + 1] = sid
        measure = true
        fresh = true
      end
      if not e.clients[ck] then
        e.clients[ck] = { ss_due = true, ss_sent = false, seq = 0, rep = 0 }
        if not e.drop and a[3] then
          set_drop(w, e, a[3])
        end
      elseif e.arm_tick ~= now then
        if sched034() and not fresh and W.can_reuse_drill(w, e, a[1], a[3] or nil) then
          e.arm_tick = now
          if drop_geom034() and not e.spec_fb and (not e.ln or not e.lp) then
            W.resolve_drop_spec(w, e, a[1], nil, true)
          end
        else
          measure = true
          set_drop(w, e, a[3] or nil)
        end
      end
      if measure then
        e.arm_tick = now
        local ok, v = pcall(drill_progress, a[1], kind)
        local prog = ok and v or 0
        local arate = W.drill_rate(a[1], kind)
        if arate ~= nil then
          W.init_analytical(w, e, a[1], prog, now, arate)
        else
          W.untrack_blocked(w, e)
          e.lpr, e.lt = prog, now
          e.m = true
          e.ok = 0
          e.nrn = nil
          if drop_geom034() and not e.spec_fb then
            W.resolve_drop_spec(w, e, a[1], nil, false)
          end
          due_at(w, e, now + MEASURE)
        end
        BS.counts.sched_arms = (BS.counts.sched_arms or 0) + 1
      end
    end
    if H.sync_poll_actor then
      H.sync_poll_actor(b, unit)
    end
    return
  end
  state_of(b)
  for _, kind in ipairs({ M.KIND_DRILL, M.KIND_BONUS }) do
    local sid = sid_of(unit, kind)
    local e = b.src[sid]
    local fresh = false
    if not e then
      e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0 }
      b.src[sid] = e
      b.srcl[#b.srcl + 1] = sid
      fresh = true
    end
    if sched034() and not fresh and W.can_reuse_drill(b, e, a[1], a[3] or nil) then
      if drop_geom034() and not e.spec_fb then
        local rec = e.drop and b.belts and b.belts[e.drop]
        if not e.ln or not e.lp or (rec and rec._tgen ~= nil and e.drop_tgen ~= rec._tgen) then
          W.resolve_drop_spec(b, e, a[1], rec, true)
        end
      end
    else
      set_drop(b, e, a[3] or nil)
      local ok, v = pcall(drill_progress, a[1], kind)
      local prog = ok and v or 0
      local arate = W.drill_rate(a[1], kind)
      if arate ~= nil then
        W.init_analytical(b, e, a[1], prog, now, arate)
      else
        W.untrack_blocked(b, e)
        e.lpr, e.lt = prog, now
        e.m = true -- measuring
        e.ok = 0 -- (sched_noread: reads until steady again)
        e.nrn = nil
        if drop_geom034() and not e.spec_fb then
          W.resolve_drop_spec(b, e, a[1], nil, false)
        end
        due_at(b, e, now + MEASURE)
      end
      BS.counts.sched_arms = (BS.counts.sched_arms or 0) + 1
    end
  end
  if H.sync_poll_actor then
    H.sync_poll_actor(b, unit)
  end
end

function M.invalidate_drill(b, unit)
  if not (on() and unit) then
    return
  end
  local now = game.tick
  local ctx = is_world() and W.world_of(b and b.si, false) or b
  if not (ctx and ctx.src) then
    return
  end
  for _, kind in ipairs({ M.KIND_DRILL, M.KIND_BONUS }) do
    local e = ctx.src[sid_of(unit, kind)]
    if e then
      local a = ctx.world and W.actor(ctx, e) or (ctx.actors and ctx.actors[unit])
      local ent = a and a[1]
      if sched034() then
        if ent and ent.valid then
          if a[3] ~= nil and (a[3] or nil) ~= e.drop then
            set_drop(ctx, e, a[3] or nil)
          end
          if drop_geom034() and not e.spec_fb then
            W.resolve_drop_spec(ctx, e, ent, nil, true)
          end
          if not W.can_reuse_drill(ctx, e, ent, e.drop) then
            W.untrack_blocked(ctx, e)
            local ok, v = pcall(drill_progress, ent, kind)
            local prog = ok and v or 0
            local arate = W.drill_rate(ent, kind)
            if arate ~= nil then
              W.init_analytical(ctx, e, ent, prog, now, arate)
            elseif status_name(ent) == "off" then
              e.lpr, e.lt = prog, now
              e.m, e.hold, e.low_power, e.dr_raw = nil, nil, nil, nil
              e.s = M.OFF
              e.bo = BACKOFF0
              e.seq = e.seq + 1
              W.ss_due(ctx, e)
              due_at(ctx, e, now + e.bo)
            else
              e.lpr, e.lt = prog, now
              e.dr_raw, e.low_power = nil, nil
              e.m = true
              e.hold = nil
              due_at(ctx, e, now + MEASURE)
            end
          end
        end
      else
        W.untrack_blocked(ctx, e)
        if ent and ent.valid then
          local ok, v = pcall(drill_progress, ent, kind)
          local prog = ok and v or 0
          local arate = W.drill_rate(ent, kind)
          if arate ~= nil then
            W.init_analytical(ctx, e, ent, prog, now, arate)
          else
            e.lpr, e.lt = prog, now
            e.m = true
            due_at(ctx, e, now + MEASURE)
          end
        end
      end
    end
  end
end

-- Whether the actors' polls leave this drill to the schedule.
function M.has(b, unit)
  if not retires("d") then
    return false
  end
  if is_world() then
    local w = W.world_of(b.si, false)
    if not w or w.shed then
      return false
    end
    local e = w.src[sid_of(unit, M.KIND_DRILL)]
    local ck = b.sched_ck or W.client_key(storage.f3d)
    return e ~= nil and not e.pk and ck ~= nil and e.clients[ck] ~= nil
  end
  if b.src == nil or b.shed then
    return false
  end
  local e = b.src[sid_of(unit, M.KIND_DRILL)]
  return e ~= nil and not e.pk
end

-- (watch_order, drift) A drop belt only drills put on, under the schedule: not watched every update (only for a
-- client that predicts drills: sched_plain_reads).
function M.unwatched(b, rec)
  if not (on() and rec ~= nil and rec[21] == true and retires("d")) then
    return false
  end
  if is_world() then
    local w = W.world_of(b.si, false)
    return not (w and w.shed)
  end
  return not b.shed
end

-- The event read the actors' checks make after a put (the client's sl and tails, as before). Observing (a client
-- that doesn't predict drills, sched_plain_reads): none, the polls read it.
local function read_put(b, e, p, dt)
  if not e.drop or not b.belts[e.drop] or not retires("d") then
    return 0
  end
  local u1, x1 = H.event_belt(b, e.drop, p, math.max(1, dt))
  return (u1 or 0) + (x1 or 0)
end

function W.read_put(ctx, e, p, dt, check_nr, nr_base)
  if not ctx.world then
    if H.cert and e.drop then
      if M.has(ctx, e.u) then
        H.cert.on_read_put(ctx, e.drop)
      else
        H.cert.on_uncovered_actor(ctx, e.drop)
      end
    end
    if check_nr then
      if nr_base then
        nr_count("sched_noread")
        return 0
      end
      nr_count("sched_put_reads")
    end
    return read_put(ctx, e, p, dt)
  end
  local units = 0
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, ctx.si) then
      units = units + W.serve_raw(st, function()
        local b_k = st.bs
        if H.cert and e.drop then
          if M.has(b_k, e.u) then
            H.cert.on_read_put(b_k, e.drop)
          else
            H.cert.on_uncovered_actor(b_k, e.drop)
          end
        end
        if check_nr and nr_base and noread_on() then
          local rec = e.drop and b_k.belts[e.drop]
          if rec and rec[21] == true then
            nr_count("sched_noread")
            return 0
          end
        end
        if retires("d") then
          local p_k = H.ensure_payload(st, b_k)
          local u = read_put(b_k, e, p_k, dt)
          if check_nr then
            nr_count("sched_put_reads")
          end
          return u
        end
        return 0
      end)
    end
  end
  return units
end

function W.on_put(ctx, e, p)
  if not O.grp_sum_sched then
    return 0
  end
  if not ctx.world then
    return H.group_sum.on_put(ctx, e.ln, p)
  end
  local units = 0
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, ctx.si) then
      units = units + W.serve_raw(st, function()
        local p_k = H.ensure_payload(st, st.bs)
        return H.group_sum.on_put(st.bs, e.ln, p_k)
      end)
    end
  end
  return units
end

local function check(b, e, p, now, period)
  local a
  if b.world then
    a = W.actor(b, e)
  elseif b.actors then
    a = b.actors[e.u]
  end
  local ent = a and a[1]
  if not (a and a[4] and ent and ent.valid) then
    drop_src(b, e, p)
    return 1
  end
  if (a[3] or nil) ~= e.drop then
    set_drop(b, e, a[3] or nil)
  end
  BS.counts.sched_checks = (BS.counts.sched_checks or 0) + 1
  local ok, prog = pcall(drill_progress, ent, e.k)
  if not ok then
    drop_src(b, e, p)
    return 1
  end
  local units = CHECK_UNITS
  local dt = now - (e.lt or now)
  local lpr = e.lpr or prog
  -- Measuring: the rate from two reads (a wrap between them counted).
  if e.m then
    local d = prog - lpr
    if d < 0 then
      d = d + 1
    end
    local rate = dt > 0 and d / dt or 0
    e.lpr, e.lt = prog, now
    if rate > 0 then
      e.m = nil
      local fresh = e.seq == 0 or e.s ~= M.RUNNING
      e.s = M.RUNNING
      local st_m = sched034() and status_name(ent) or nil
      if sched034() then
        local arate = st_m ~= "low_power" and W.drill_rate(ent, e.k) or nil
        if arate and arate > 0 then
          rate = arate
          e.dr_raw = arate
          e.low_power = nil
        else
          e.dr_raw = nil
          e.low_power = (st_m == "low_power") or nil
        end
        if not e.spec_fb and (not e.ln or not e.lp) then
          W.resolve_drop_spec(b, e, ent, nil, false)
        end
      end
      e.p0q, e.t0, e.rq = quant(prog), now, math.max(1, quant(rate))
      e.kk, e.ev, e.lr, e.bo = 0, 0, 0, BACKOFF0
      e.seq = e.seq + 1
      if fresh then
        W.ss_due(b, e)
      end
      local lines, i0, i1 = drop_lines(b, e)
      if lines then
        if drop_geom034() then
          W.seed_ux(b, e, lines, i0, i1)
        else
          find_new(e, lines, i0, i1, 0, lines.v or 8)
        end
      end
      next_due(b, e, now)
      return units
    end
    local st = status_name(ent)
    local was = e.s
    e.s = st == "blocked" and M.BLOCKED or M.OFF
    if e.seq == 0 or was ~= e.s then
      e.seq = e.seq + 1
      W.ss_due(b, e)
    end
    e.m = nil
    W.nr_back(b, e, now, e.s == M.BLOCKED and "blocked" or "off")
    if e.s == M.BLOCKED then
      if drop_geom034() and not e.spec_fb and (not e.ln or not e.lp) then
        W.resolve_drop_spec(b, e, ent, nil, false)
      end
      local lines, i0 = drop_lines(b, e)
      if sched034() and W.can_probe_blocked(ent, e, lines, i0) then
        e.bn = -1
      else
        e.bn = lines and lane_count(lines, i0, e.drop) or -1
      end
      e.bt = now
      W.enter_blocked_sleep(b, e, now, O.sched_blocked_sleep and BLOCKED_SAFETY or math.max(1, period))
    else
      e.bo = math.min(BACKOFF_MAX, (e.bo or BACKOFF0))
      due_at(b, e, now + e.bo)
    end
    return units
  end
  if drop_geom034() and e.drop and not e.spec_fb and (not e.ln or not e.lp) then
    W.resolve_drop_spec(b, e, ent, nil, true)
  end
  local lines, i0, i1, drop_rec = drop_lines(b, e)
  if drop_geom034() and drop_rec and drop_rec._tgen ~= nil and e.drop_tgen ~= drop_rec._tgen and not e.spec_fb then
    local ok_s, spec_chg = W.resolve_drop_spec(b, e, ent, drop_rec, true)
    if ok_s and spec_chg then
      lines, i0, i1, drop_rec = drop_lines(b, e)
    end
  end
  local step = lines and lines.v or 8
  local prog_same = (not sched034() and not O.sched_hold_prog) or (e.lpr ~= nil and prog == e.lpr)
  -- Blocked: the lane's count each update; once it changed (or progress advanced, or now and then) the drill looked at again.
  if e.s == M.BLOCKED then
    W.untrack_blocked(b, e)
    local blocked_period = O.sched_blocked_sleep and BLOCKED_SAFETY or math.max(1, period)
    local ok_ci, can = false, nil
    if sched034() then
      ok_ci, can = W.can_probe_blocked(ent, e, lines, i0)
    end
    local n = -1
    if ok_ci then
      if not can and prog_same then
        if now - (e.bt or now) < BLOCKED_SAFETY then
          BS.counts.sched_blocked_checks = (BS.counts.sched_blocked_checks or 0) + 1
          W.enter_blocked_sleep(b, e, now, blocked_period)
          return 1
        end
      end
    else
      n = lines and lane_count(lines, i0, e.drop) or -1
      if n == e.bn and prog_same and now - (e.bt or now) < BLOCKED_SAFETY then
        BS.counts.sched_blocked_checks = (BS.counts.sched_blocked_checks or 0) + 1
        W.enter_blocked_sleep(b, e, now, blocked_period)
        return 1
      end
    end
    e.bt = now
    local st = status_name(ent)
    if st == "working" or st == "low_power" then
      local unblock_rate = e.rq and e.rq / SCALE or nil
      if sched034() then
        if st == "working" then
          local arate = W.drill_rate(ent, e.k)
          if arate == 0 then
            e.dr_raw = 0
            e.low_power = nil
            e.lpr, e.lt = prog, now
            e.rq = nil
            e.bo = BACKOFF_MAX
            rebase(b, e, p, now, prog, nil, M.OFF, { now, 0, 0, -1, 0, -1 }, "off")
            due_at(b, e, now + e.bo)
            return units
          elseif arate and arate > 0 then
            e.dr_raw = arate
            e.low_power = nil
            e.rq = math.max(1, quant(arate))
            unblock_rate = arate
          end
        else
          e.low_power = true
        end
      end
      local since = 0
      if sched034() or O.sched_hold_prog then
        if e.rq and e.rq > 0 then
          since = math.max(0, ceil(prog / (e.rq / SCALE) - 1e-6) - 2)
        else
          since = math.max(1, period)
        end
      end
      local bi, bu, bp, bst, cnt, front = nil, nil, nil, nil, 0, -1
      if lines then
        bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, since, step)
        units = units + (i1 - i0 + 1)
      end
      e.lpr, e.lt = prog, now
      units = units + W.read_put(b, e, p, since + 1, false, false)
      if not (e.rq and e.rq > 0) then
        -- (Blocked since it was armed: no rate yet, measured now.)
        e.m = true
        due_at(b, e, now + MEASURE)
        return units
      end
      if sched034() and bu and (not e.ln or not e.lp or e.itn == nil) then
        if not (e.lp_spec and e.ln == e.drop * LANE_KEYS + bi) then
          e.ln, e.lp = e.drop * LANE_KEYS + bi, bp
        end
        e.itn = bst and bst.name or ""
        e.st = bst and math.min(4, bst.count) or 1
      end
      local since_sv = ((sched034() or O.sched_hold_prog) and bu) and since or 0
      local bp_out = (bp and since_sv > 0 and noread_on()) and (bp + since_sv * step) or (bp or -1)
      e.ci_retry = nil
      rebase(b, e, p, now, prog, unblock_rate, M.RUNNING, { now - since_sv, bu and 2 or 0, cnt, front, bu or 0, bp_out },
        bu and nil or "unblocked")
      if bu then
        BS.counts.sched_held = (BS.counts.sched_held or 0) + 1
        note_forecast("unblocked")
      end
      next_due(b, e, now)
      return units
    end
    if sched034() and st == "off" then
      e.ci_retry = nil
      e.lpr, e.lt = prog, now
      e.low_power = nil
      e.bo = BACKOFF0
      rebase(b, e, p, now, prog, nil, M.OFF, { now, 0, n >= 0 and n or 0, -1, 0, -1 }, "off")
      due_at(b, e, now + e.bo)
      return units
    end
    e.bn = n
    if sched034() or O.sched_hold_prog then
      if e.lpr ~= nil and prog ~= e.lpr then
        units = units + W.read_put(b, e, p, math.max(1, period), false, false)
      end
      e.lpr, e.lt = prog, now
    end
    if sched034() and ok_ci and can then
      local tries = (e.ci_retry or 0) + 1
      e.ci_retry = tries
      if tries <= 3 then
        due_at(b, e, now + 1)
      else
        e.ci_retry = nil
        W.enter_blocked_sleep(b, e, now, blocked_period)
      end
    else
      W.enter_blocked_sleep(b, e, now, blocked_period)
    end
    return units
  end
  -- Off: backed off, doubling; progress moving again starts a measure (or analytical recovery under sched034).
  if e.s == M.OFF then
    e.lpr, e.lt = prog, now
    if prog ~= lpr then
      if sched034() then
        local st_o = status_name(ent)
        local arate = (st_o == "working" or st_o == "blocked") and W.drill_rate(ent, e.k) or nil
        if arate and arate > 0 then
          W.init_analytical(b, e, ent, prog, now, arate)
          return units
        elseif arate == 0 then
          e.dr_raw = 0
          e.bo = BACKOFF_MAX
          due_at(b, e, now + e.bo)
          return units
        end
      end
      e.m = true
      due_at(b, e, now + MEASURE)
    else
      e.bo = math.min(BACKOFF_MAX, (e.bo or BACKOFF0) * 2)
      due_at(b, e, now + e.bo)
    end
    return units
  end
  if not (e.rq and e.rq > 0) then
    -- (Running without a rate: analytical init when available under sched034, else measured.)
    if sched034() then
      local arate = W.drill_rate(ent, e.k)
      if arate ~= nil and (arate == 0 or status_name(ent) ~= "low_power") then
        W.init_analytical(b, e, ent, prog, now, arate)
        return units
      end
    end
    e.lpr, e.lt, e.m, e.hold = prog, now, true, nil
    due_at(b, e, now + MEASURE)
    return units
  end
  -- Held: its put waits for room on the lane; probe via can_insert_at when safe under sched034, else count.
  if e.hold then
    local held = now - e.hold
    local ok_ci, can = false, nil
    if sched034() then
      ok_ci, can = W.can_probe_blocked(ent, e, lines, i0)
    end
    local n = -1
    local st = nil
    if ok_ci then
      if not can and prog_same then
        if held < HOLD_TICKS then
          if held > 0 and held % 16 == 0 then
            local st_fb = status_name(ent)
            if st_fb == "off" then
              e.hold = nil
              e.lpr, e.lt = prog, now
              e.low_power = nil
              e.bo = BACKOFF0
              rebase(b, e, p, now, prog, nil, M.OFF, { now, 0, 0, -1, 0, -1 }, "off")
              due_at(b, e, now + e.bo)
              return units
            elseif st_fb ~= "blocked" then
              st = st_fb
              can = true
            end
          end
          if not can then
            BS.counts.sched_hold_checks = (BS.counts.sched_hold_checks or 0) + 1
            due_at(b, e, now + 1)
            return 1
          end
        end
      end
    else
      n = lines and lane_count(lines, i0, e.drop) or -1
      if n == e.bn and prog_same and held < HOLD_TICKS then
        BS.counts.sched_hold_checks = (BS.counts.sched_hold_checks or 0) + 1
        due_at(b, e, now + 1)
        return 1
      end
      e.bn = n
    end
    st = st or status_name(ent)
    if st == "blocked" then
      if held < HOLD_TICKS then
        if sched034() or O.sched_hold_prog then
          if e.lpr ~= nil and prog ~= e.lpr then
            units = units + W.read_put(b, e, p, math.max(1, period), false, false)
          end
          e.lpr, e.lt = prog, now
        end
        due_at(b, e, now + 1)
        return units
      end
      -- (Held too long: blocked.)
      e.hold = nil
      e.lpr, e.lt = prog, now
      if sched034() and ok_ci then
        e.bn = -1
      end
      local cnt_b, front_b = n >= 0 and n or 0, -1
      rebase(b, e, p, now, prog, nil, M.BLOCKED, { now, 0, cnt_b, front_b, 0, -1 }, "blocked")
      e.bt = now
      W.enter_blocked_sleep(b, e, now, O.sched_blocked_sleep and BLOCKED_SAFETY or math.max(1, period))
      return units
    elseif sched034() and st == "off" then
      e.hold = nil
      e.lpr, e.lt = prog, now
      e.low_power = nil
      e.bo = BACKOFF0
      rebase(b, e, p, now, prog, nil, M.OFF, { now, 0, n >= 0 and n or 0, -1, 0, -1 }, "off")
      due_at(b, e, now + e.bo)
      return units
    end
    local bi, bu, bp, bst, cnt, front = nil, nil, nil, nil, 0, -1
    if lines then
      bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, 0, step)
      units = units + (i1 - i0 + 1)
    end
    e.hold = nil
    e.lpr, e.lt = prog, now
    local rate_h = e.rq / SCALE
    if sched034() then
      if st == "working" then
        local arate = W.drill_rate(ent, e.k)
        if arate and arate > 0 then
          rate_h = arate
          e.dr_raw = arate
          e.low_power = nil
        end
      elseif st == "low_power" then
        e.low_power = true
      end
      if bu and (not e.ln or not e.lp or e.itn == nil) then
        if not (e.lp_spec and e.ln == e.drop * LANE_KEYS + bi) then
          e.ln, e.lp = e.drop * LANE_KEYS + bi, bp
        end
        e.itn = bst and bst.name or ""
        e.st = bst and math.min(4, bst.count) or 1
      end
    end
    local since = bu and math.max(0, ceil(prog / rate_h - 1e-6) - 2) or 0
    if bu then
      BS.counts.sched_held = (BS.counts.sched_held or 0) + 1
      BS.counts.sched_held_ticks = (BS.counts.sched_held_ticks or 0) + held
    end
    -- (sched_noread: a short hold's put told by its sv alone; a long one reads the belt a while.)
    local nr, nxt = false, false
    local sv_fn = nil
    if b.world then
      local any_nr = bu ~= nil and W.any_client(b, e, noread_on)
      if bu ~= nil then
        if held <= NOREAD_HOLD then
          nr = any_nr and W.noread_ok_world(b, drop_rec, e, now) or false
        else
          W.nr_back(b, e, now, "held")
        end
        nxt = W.nr_next_world(b, drop_rec, e, now, any_nr)
      end
      local bp_raw, bp_nr = bp or -1, (bp and since > 0) and (bp + since * step) or (bp or -1)
      sv_fn = function(_, b_k)
        local has_nr = noread_on() and e.drop and b_k.belts[e.drop] and b_k.belts[e.drop][21] == true
        local hit_v = bu and ((nxt and has_nr) and 6 or 2) or 0
        return { now - since, hit_v, cnt, front, bu or 0, (noread_on() and bp_nr) or bp_raw }
      end
      rebase(b, e, p, now, prog, rate_h, M.RUNNING, { now - since, bu and 2 or 0, cnt, front, bu or 0, bp_raw },
        bu and nil or "lost", sv_fn)
    else
      nr = bu ~= nil and held <= NOREAD_HOLD and noread_ok(b, e, now)
      if bu and held > NOREAD_HOLD then
        nr_back(b, e, now, "held")
      end
      nxt = bu ~= nil and nr_next(b, e, now)
      if bp and since > 0 and noread_on() then
        bp = bp + since * step
      end
      rebase(b, e, p, now, prog, rate_h, M.RUNNING, { now - since, bu and (nxt and 6 or 2) or 0, cnt, front, bu or 0, bp or -1 },
        bu and nil or "lost")
    end
    units = units + W.read_put(b, e, p, since + 1, true, nr)
    next_due(b, e, now)
    return units
  end
  -- Running: the k+1-th put, due now.
  local want = put_tick(e, e.kk + 1) or now
  local late = now - want
  -- Wrapped since the last read: well below where the rate would have it unwrapped.
  local rate_s = e.rq / SCALE
  local unwrapped = lpr + dt * rate_s
  local wrapped = prog < unwrapped - 0.5
  local st_w = nil
  if O.sched_find_newest and not O.sched_status_lazy and wrapped then
    st_w = status_name(ent)
  end
  local bi, bu, bp, bst, cnt, front = nil, nil, nil, nil, 0, -1
  if lines and st_w ~= "blocked" and (wrapped or not sched034()) then
    bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, math.max(0, late), step)
    units = units + (i1 - i0 + 1) - 1
  end
  if wrapped and bu then
    local rm = dt > 0 and (prog + 1 - lpr) / dt or rate_s
    if rm <= 0 then
      rm = rate_s
    end
    local since = math.max(0, ceil(prog / rm - 1e-6) - 2)
    local at = now - since
    local jitter = at - want
    e.lpr, e.lt = prog, now
    if not e.ln or not e.lp or e.itn == nil then
      -- (The lane, spot and item learned from the first put seen on time.)
      if since == 0 then
        if not (drop_geom034() and e.lp_spec and e.ln == e.drop * LANE_KEYS + bi) then
          e.ln, e.lp = e.drop * LANE_KEYS + bi, bp
        end
        e.itn = bst and bst.name or ""
        e.st = bst and math.min(4, bst.count) or 1
        e.seq = e.seq + 1
        W.ss_due(b, e)
      end
    elseif O.sched_find_newest and not (drop_geom034() and e.lp_spec) and since == 0 and bp < e.lp then
      e.lp = bp
      e.seq = e.seq + 1
      W.ss_due(b, e)
    end
    BS.counts.sched_jit_sum = (BS.counts.sched_jit_sum or 0) + math.abs(jitter)
    if math.abs(jitter) > (BS.counts.sched_jit_max or 0) then
      BS.counts.sched_jit_max = math.abs(jitter)
    end
    -- (sched_noread: the sv's place is the item's on the put's tick, as its tick: a check a tick or two on found it
    -- `since` ticks further, the lane flowing. The client compares and places it on that tick.)
    local nr = false
    if jitter == 0 then
      -- (sched_noread: no read of the lane, the sv of every put names the game's item for the client's.)
      local was = e.nrn ~= nil
      local nxt
      if b.world then
        local any_nr = W.any_client(b, e, noread_on)
        nr = any_nr and W.noread_ok_world(b, drop_rec, e, now) or false
        e.kk = e.kk + 1
        e.ev = e.ev + 1
        e.lr = 0
        e.ok = (e.ok or 0) + 1
        e.nm = 0
        BS.counts.sched_hit = (BS.counts.sched_hit or 0) + 1
        nxt = W.nr_next_world(b, drop_rec, e, now, any_nr)
      else
        nr = noread_ok(b, e, now)
        e.kk = e.kk + 1
        e.ev = e.ev + 1
        e.lr = 0
        e.ok = (e.ok or 0) + 1
        e.nm = 0
        BS.counts.sched_hit = (BS.counts.sched_hit or 0) + 1
        nxt = nr_next(b, e, now)
      end
      local vmax = tonumber(O.sched_verify_max) or 16
      local ev = e.ev
      local q = ev
      while q > 1 and q % 2 == 0 do
        q = q / 2
      end
      if b.world then
        local bp_raw, bp_nr = bp, (bp and since > 0) and (bp + since * step) or bp
        local rec_base = { at, 1, cnt, front, bu, bp_raw }
        local rec_nr = { at, nxt and 5 or 1, cnt, front, bu, bp_nr }
        W.sv(b, e, p, rec_base, nil, function(_, b_k)
          local on_nr = noread_on()
          local has_nr = on_nr and e.drop and b_k.belts[e.drop] and b_k.belts[e.drop][21] == true
          local nr_ck = nr and has_nr
          local nxt_ck = nxt and has_nr
          if nr_ck or nxt_ck or (was and on_nr) or (ev <= vmax and q == 1) then
            return on_nr and rec_nr or rec_base
          end
          return nil
        end)
      else
        if since > 0 and noread_on() then
          bp = bp + since * step
        end
        local rec = { at, nxt and 5 or 1, cnt, front, bu, bp }
        if nr or nxt or was or (ev <= vmax and q == 1) then
          send_sv(e, p, rec)
        end
      end
      if sched034() and e.low_power then
        local st_lp = st_w or status_name(ent)
        if st_lp == "working" then
          local arate = W.drill_rate(ent, e.k)
          if arate and arate > 0 then
            e.low_power = nil
            e.dr_raw = arate
            if not W.rate_matches(e, arate) then
              e.rq = math.max(1, quant(arate))
              e.p0q, e.t0, e.kk = quant(prog), now, 0
              e.seq = e.seq + 1
              W.ss_due(b, e)
            end
          end
        end
      end
      -- (grp_sum_sched: the put's lane's group, or the one it leads into, summed up on this tick: belt_sim_group_sum.lua.)
      units = units + W.on_put(b, e, p)
    else
      local rate_re = rm
      if sched034() then
        local st_j = st_w or status_name(ent)
        if st_j == "low_power" then
          e.low_power = true
        else
          local arate = W.drill_rate(ent, e.k)
          if arate and arate > 0 then
            rate_re = arate
            e.dr_raw = arate
            e.low_power = nil
          end
        end
      end
      if b.world then
        local bp_raw, bp_nr = bp, (bp and since > 0) and (bp + since * step) or bp
        local rec_base = { at, 0, cnt, front, bu, bp_raw }
        rebase(b, e, p, now, prog, rate_re, M.RUNNING, rec_base, jitter > 0 and "late" or "early", function()
          if since > 0 and noread_on() then
            return { at, 0, cnt, front, bu, bp_nr }
          end
          return rec_base
        end)
      else
        if since > 0 and noread_on() then
          bp = bp + since * step
        end
        rebase(b, e, p, now, prog, rate_re, M.RUNNING, { at, 0, cnt, front, bu, bp }, jitter > 0 and "late" or "early")
      end
    end
    units = units + W.read_put(b, e, p, since + 1, true, nr)
    next_due(b, e, now)
    return units
  end
  local st = st_w or status_name(ent)
  if not wrapped then
    local rn = dt > 0 and (prog - lpr) / dt or 0
    e.lpr, e.lt = prog, now
    if rn > 0 and (st == "working" or st == "low_power") then
      if sched034() then
        local arate = st == "working" and W.drill_rate(ent, e.k) or nil
        if st == "working" and arate ~= nil then
          if arate == 0 then
            e.dr_raw = 0
            e.low_power = nil
            e.rq = nil
            e.bo = BACKOFF_MAX
            cnt, front = W.lane_summary(lines, i0, i1, e.drop)
            rebase(b, e, p, now, prog, nil, M.OFF, { now, 0, cnt, front, 0, -1 }, "off")
            due_at(b, e, now + e.bo)
            return units
          end
          local disturbed = (not W.rate_matches(e, arate)) or e.low_power
          e.dr_raw = arate
          e.low_power = nil
          if not disturbed then
            local left = floor((1 - prog) / arate + 1e-6) + 2
            if left <= 2 and e.lr < LATE_TRIES then
              e.lr = e.lr + 1
              due_at(b, e, now + left)
              return units
            end
          end
          cnt, front = W.lane_summary(lines, i0, i1, e.drop)
          rebase(b, e, p, now, prog, arate, M.RUNNING, { now, 0, cnt, front, 0, -1 }, "slow")
          next_due(b, e, now)
          return units
        end
        if st == "low_power" then
          e.low_power = true
        end
        local left = floor((1 - prog) / rn + 1e-6) + 2
        if left <= 2 and e.lr < LATE_TRIES then
          e.lr = e.lr + 1
          due_at(b, e, now + left)
          return units
        end
        cnt, front = W.lane_summary(lines, i0, i1, e.drop)
        rebase(b, e, p, now, prog, rn, M.RUNNING, { now, 0, cnt, front, 0, -1 }, "slow")
        next_due(b, e, now)
        return units
      end
      local left = floor((1 - prog) / rn + 1e-6) + 2
      if left <= 2 and e.lr < LATE_TRIES then
        -- (Not yet, a tick or two off: looked at again then, nothing told yet.)
        e.lr = e.lr + 1
        due_at(b, e, now + left)
        return units
      end
      rebase(b, e, p, now, prog, rn, M.RUNNING, { now, 0, cnt, front, 0, -1 }, "slow")
      next_due(b, e, now)
      return units
    end
    -- Not moving: off (no power, no ore, disabled, no fuel, no productivity), or held.
    local state = st == "blocked" and M.BLOCKED or M.OFF
    e.bo = BACKOFF0
    if sched034() then
      e.low_power = nil
      cnt, front = W.lane_summary(lines, i0, i1, e.drop)
    end
    rebase(b, e, p, now, prog, nil, state, { now, 0, cnt, front, 0, -1 }, state == M.BLOCKED and "blocked" or "off")
    if state == M.BLOCKED then
      if sched034() and W.can_probe_blocked(ent, e, lines, i0) then
        e.bn, e.bt = -1, now
      else
        e.bn, e.bt = lines and lane_count(lines, i0, e.drop) or -1, now
      end
      W.enter_blocked_sleep(b, e, now, O.sched_blocked_sleep and BLOCKED_SAFETY or math.max(1, period))
    else
      due_at(b, e, now + e.bo)
    end
    return units
  end
  -- Wrapped and nothing new on the lane: held (its spot taken), or put where it wasn't looked for.
  e.lpr, e.lt = prog, now
  if st == "blocked" then
    e.hold = now
    if sched034() and W.can_probe_blocked(ent, e, lines, i0) then
      e.bn = -1
    else
      e.bn = lines and lane_count(lines, i0, e.drop) or -1
    end
    BS.counts.sched_holds = (BS.counts.sched_holds or 0) + 1
    due_at(b, e, now + 1)
    return units
  end
  if e.lr < 1 then
    -- (A tick on: the productivity bar's item comes a tick after the drill's when both wrap together.)
    e.lr = e.lr + 1
    due_at(b, e, now + 1)
    return units
  end
  -- Gone elsewhere: learned again from every line, the belt read for the client.
  local old_ln, old_lp = e.ln, e.lp
  e.ln, e.lp, e.lp_f, e.lp_spec = nil, nil, nil, nil
  local rm = dt > 0 and (prog + 1 - lpr) / dt or rate_s
  if sched034() then
    if st == "low_power" then
      e.low_power = true
    else
      local arate = W.drill_rate(ent, e.k)
      if arate and arate > 0 then
        rm = arate
        e.dr_raw = arate
        e.low_power = nil
      end
    end
  end
  rebase(b, e, p, now, prog, rm > 0 and rm or rate_s, M.RUNNING, { now, 0, cnt, front, 0, -1 }, "lost")
  if drop_geom034() then
    local ok_s = W.resolve_drop_spec(b, e, ent, drop_rec, true)
    if not ok_s or (e.ln == old_ln and e.lp == old_lp) then
      e.ln, e.lp, e.lp_f, e.lp_spec = nil, nil, nil, nil
      e.spec_fb = true
    end
  end
  units = units + W.read_put(b, e, p, dt, false, false)
  next_due(b, e, now)
  return units
end

-- ================================================================================ machine chains (`/f3d-bs sched_mach`, Deprecated)
-- Deprecated: replaced by `mach_anchor` + `belt_sim_anchor.lua` + `belt_sim_hand.lua`. Kept off (`sched_mach=false`)
-- only as a legacy fallback when `mach_anchor off` is explicitly selected.
-- (belt-predict P5, bridge half; off by default, needs `sched`.) An inserter between a crafting machine and a belt is a
-- source of its own: kind 4 puts the machine's products on the belt (machine -> hand -> belt), kind 5 takes from the
-- belt into the machine (belt -> hand -> machine). Each is checked on the tick its next put or take is due instead of
-- its hand being polled every update; the belt is read then for the client as the polls did (belt_sim's H.acted).
--
-- What the game does (measured on Factorio 2.1, tools/belt_live/mach.py, docs/BELT-DETERMINISM.md "Machine chains"):
-- * A machine's crafting progress goes up by the same amount a tick and wraps past 1 carrying the rest, as a drill's;
--   products_finished goes up (one a craft) on the read that shows the wrap, the products in the output then.
-- * A hand waiting at a machine's output picks the read after the finish and puts on the belt one leg later (its leg
--   pickup -> drop: 12 ticks for a fast inserter, 35 for a basic one, rotation and extension speeds by the prototype,
--   the same back), the item on the belt's far lane at one place on the read the hand empties; a hand back while the
--   output has items picks at once (a put every two legs). A stack inserter waits for its belt stack.
-- * A hand waiting at a belt for room in a machine (machine-limited) takes the read after the machine's finish.
-- * A spot taken: the hand waits above the belt (never the other lane) and puts the read room comes.
-- * Low power slows progress (about 0.45 of the rate, changing tick to tick) and the hands' legs (12 -> 14).
--
-- Prediction: from the machine's progress p and rate r on tick t (doubles), the c-th wrap is on t + floor((c - p) / r) +
-- 1 (where that quotient is a whole number to within float noise, the game's own sums decide: e.tie, learned from a
-- miss one tick off). A put: the c-th wrap gives the items it needs; it lands max(wrap + 1, hand back) + leg, or two
-- legs after the last put when the output has them already. A take: the next wrap + 1, at least the hand's period
-- after the last take. The parameters sent (ss / sv) are the drills' form, so the client's formula is the same:
-- event k after t0 is on t0 + floor((k * 2^24 - prog0) / rate) + 2: a machine-paced chain sends the machine's progress
-- (over the crafts a put needs) with t0 shifted by the chain's lag, a hand-paced one rate = 2^24 / period, prog0 0 and
-- t0 = the last event - 2; t0 is set so the next event is the double-precision one.
--
-- Checks: a put, the drop lane's new item (one lane read) and the machine's progress (two reads) and output count; a
-- take, the hand and the pickup lane on the tick before (the lane's ids) and on the tick (the hand full: taken; the
-- id gone from the lane, the taken item's). A miss (early, late, slow, low_power, starved, blocked, off, lost) plans
-- again from the game's reads; MACH_MISS_MAX misses running hand the source back to today's polling (state 3, or 2
-- starved), looked at again after POLL_BACK0 ticks, doubling to POLL_BACK_MAX.
M.KIND_PUT, M.KIND_TAKE = 4, 5
local MACH_MISS_MAX = 4
local POLL_BACK0, POLL_BACK_MAX = 600, 3600
local SEEK_TICKS = 400
-- (sched_seek_lean, on; off: as before) A chain is not sought while nothing can come of it: one whose machine made no
-- progress while it was measured and whose hand is not moving goes straight back to polling (2 checks, not SEEK_TICKS
-- of them), a seek sleeps to the end of the craft while the hand only waits for it, a seek gives up after SEEK_READS
-- reads (or SEEK_LONG ticks), and a chain whose belt this client has not loaded goes back to polling. Measured on a copy of
-- a real base: 98-341 chains a client, most idle, were sought 400 ticks in every 1,000 to 4,000, 20-34 reads a tick
-- for no hit at all.
local SEEK_READS, SEEK_LONG = 400, 3600
local AMBIG = 1e-9

local function mach_on()
  return O.sched == true and O.sched_mach == true and not O.mach_anchor
end
M.mach_on = mach_on

local function is_mach(e)
  return e.k == M.KIND_PUT or e.k == M.KIND_TAKE
end
M.is_mach = is_mach


local function count(name, n)
  local c = BS.counts
  c[name] = (c[name] or 0) + (n or 1)
end

-- ------------------------------------------------------- the chains' reads left out (sched_noread + hello `spm`, P5)
-- (belt-predict P5, client half; additive to sched_noread's drills.) A client that predicts the machine chains' puts
-- and takes itself (hello `spm` 1 with `sp` 1: its --belt-verify-mach) gets no read of a chain's belt at a put or take
-- on schedule (H.acted left out): every such event's sv names the game's item (a put's new item, a take's taken one)
-- and the client settles its own prediction by it. Read as before (the client told by the lane): an event not on time,
-- a take whose item can't be told apart, a source not NOREAD_STEADY hits on, a belt (by unit) any actor uses that isn't
-- a chain running on the schedule (a drill, an inserter between two belts or a chest, a chain measuring, seeking or
-- polled), a belt not watched for inserters alone (rec[16], ins_driven), and for NOREAD_QUIET ticks after a source on
-- it misses twice running, is held past NOREAD_HOLD ticks or goes back to polling (blocked, starved, off, misses). A
-- client that stops predicting the chains (switched off, a rejoin without `spm`) has every source's belt read again at
-- once (M.tick's sweep). Counts sm_nr_put / sm_nr_take (unread), sm_rd_put / sm_rd_take (read), sm_nr_<why not>.
local MNR_USERS = 600 -- ticks the belts' user counts are kept before they are counted again

local function mach_noread_on()
  local c = storage.f3d.client
  return O.sched_noread == true and c ~= nil and c.sp == true and c.spm == true and mach_on() and sending()
end
M.mach_noread_on = mach_noread_on

-- Actors using each belt (pickup or drop), from the actors' list (in order: the same on every peer; removed ones left
-- out), counted again when the list's length changes or every MNR_USERS ticks.
local function mnr_users(b, now)
  local u = b.srnu
  local list = b.alist or {}
  if u and b.srnu_n == #list and now - (b.srnu_t or 0) < MNR_USERS then
    return u
  end
  u = {}
  if b.actors then
    for _, au in ipairs(list) do
      local a = b.actors[au]
      if a and a[1] and a[1].valid then
        if a[2] then
          u[a[2]] = (u[a[2]] or 0) + 1
        end
        if a[3] and a[3] ~= a[2] then
          u[a[3]] = (u[a[3]] or 0) + 1
        end
      end
    end
  end
  b.srnu, b.srnu_n, b.srnu_t = u, #list, now
  return u
end

-- Whether every actor on belt `belt` is a chain running on the schedule (counts only: the set's order doesn't matter).
local function mnr_belt_ok(ctx, b_k, belt, now)
  local n = mnr_users(b_k, now)[belt] or 0
  local l = ctx.srcb[belt]
  if n == 0 or not l then
    return false
  end
  local m = 0
  for sid in pairs(l) do
    local e = ctx.src[sid]
    if e and is_mach(e) and e.s == M.RUNNING and not e.pol and not e.m and not e.sk then
      m = m + 1
    end
  end
  return m >= n
end

-- Whether this chain event's read is left out (counted by why not).
function W.mach_noread_ok(ctx, b_k, e, now)
  if not mach_noread_on() then
    return false
  end
  local belt = e.drop
  local rec = belt and b_k.belts[belt]
  if not (rec and rec[16] == true and options.ins_driven()) then
    count("sm_nr_watched")
    return false
  end
  local q = ctx.srnr and ctx.srnr[belt]
  if q then
    if q > now then
      count("sm_nr_quiet")
      return false
    end
    ctx.srnr[belt] = nil
  end
  if (e.ok or 0) < NOREAD_STEADY then
    count("sm_nr_steady")
    return false
  end
  if not mnr_belt_ok(ctx, b_k, belt, now) then
    count("sm_nr_shared")
    return false
  end
  return true
end

local function mach_noread_ok(b, e, now)
  return W.mach_noread_ok(b, b, e, now)
end
M.mach_noread_ok = mach_noread_ok

-- A chain's miss: not steady any more; the second running reads its belt a while.
local function mnr_miss(b, e, now)
  e.ok = 0
  e.nmi = (e.nmi or 0) + 1
  if (e.mc or 0) >= 2 then
    W.nr_back(b, e, now, "miss")
    count("sm_nr_back_miss")
  end
end

local function craft_read(m)
  return m.crafting_progress, m.products_finished
end

local function out_count(m)
  local inv = m.get_output_inventory()
  return inv and inv.get_item_count() or 0
end

local function hand_of(ins)
  local s = ins.held_stack
  if s.valid_for_read then
    return s.count
  end
  return 0
end

-- Products a craft of the machine's recipe gives (its first item product; 1 when unknown).
local function ppc_read(m)
  local r = m.get_recipe()
  if not r then
    return 1
  end
  for _, pr in ipairs(r.products) do
    if pr.type == "item" then
      return math.max(1, floor(pr.amount or pr.amount_max or 1))
    end
  end
  return 1
end

-- (inserters.lua sets M.leg_ticks, its own leg_ticks; this copy for a state without it, the same sums.)
local function leg_local(e)
  local p, a, d = e.position, e.pickup_position, e.drop_position
  local proto, q = e.prototype, e.quality
  local rs, es = proto.get_inserter_rotation_speed(q), proto.get_inserter_extension_speed(q)
  local function part(way, sp)
    if way <= 1e-9 or sp <= 0 then
      return 0
    end
    return math.max(1, ceil(way / sp - 1 - 1e-6))
  end
  local ta = math.atan2(a.y - p.y, a.x - p.x) / (2 * math.pi)
  local td = math.atan2(d.y - p.y, d.x - p.x) / (2 * math.pi)
  local t = td - ta
  t = t - floor(t + 0.5)
  local ra = math.sqrt((a.x - p.x) ^ 2 + (a.y - p.y) ^ 2)
  local rd = math.sqrt((d.x - p.x) ^ 2 + (d.y - p.y) ^ 2)
  return math.max(part(math.abs(t), rs), part(math.abs(rd - ra), es))
end

local ST_NAMES = { "working", "low_power", "no_power", "disabled_by_control_behavior", "disabled_by_script",
  "marked_for_deconstruction", "no_recipe", "item_ingredient_shortage", "fluid_ingredient_shortage", "no_ingredients",
  "full_output", "waiting_for_space_in_destination", "waiting_for_source_items", "waiting_for_more_items" }
local ST = nil
local function st_table()
  if ST then
    return ST
  end
  ST = {}
  local es = defines.entity_status
  for _, k in ipairs(ST_NAMES) do
    local ok, v = pcall(function() return es[k] end)
    if ok and v then
      ST[v] = k
    end
  end
  return ST
end

-- An entity's status by name ("gone" when it can't be read).
local function status_of(ent)
  local ok, st = pcall(H.get_status, ent)
  if not ok then
    return "gone"
  end
  return st_table()[st] or "other"
end

-- Why a chain didn't do what it was due to, from the machine's and the hand's status.
local function cause_of(m, ins, fallback)
  local ms = status_of(m)
  if ms == "low_power" or status_of(ins) == "low_power" then
    return "low_power", M.RUNNING
  elseif ms == "item_ingredient_shortage" or ms == "fluid_ingredient_shortage" or ms == "no_ingredients" then
    return "starved", M.STARVED
  elseif ms == "full_output" then
    return "blocked", M.BLOCKED
  elseif ms ~= "working" then
    return "off", M.OFF
  end
  return fallback, M.RUNNING
end

-- Why the event due wasn't there with the hand empty: the machine not yet finished the crafts it needed (slow), finished
-- them before the tick planned (early: the event came and went), or finished in time (lost: put or taken elsewhere).
local function empty_cause(e, prog, pf)
  if not e.pfp then
    return "lost"
  end
  if pf < e.pfp then
    return "slow"
  end
  local r = e.rd or 0
  local at = r > 0 and (e.lt - math.max(0, ceil(prog / r - 1e-6) - 1)) or e.lt
  if e.fpl and at < e.fpl then
    return "early"
  end
  return "lost"
end

-- Ticks from a progress read `prog` (r a tick) to the read showing the c-th wrap after it.
local function wrap_in(e, prog, r, c)
  local x = (c - prog) / r
  local n = floor(x + 0.5)
  if e.tie ~= nil and math.abs(x - n) < AMBIG * math.max(1, x) then
    e.an, e.aj = n, n + e.tie
    return n + e.tie
  end
  local j = floor(x) + 1
  if math.abs(x - n) < AMBIG * math.max(1, x) then
    e.an, e.aj = n, j
  else
    e.an, e.aj = nil, nil
  end
  return j
end

-- The next event's tick from the reads now (te: the last event's tick, nil when unknown). Sets e's parameters (form 1
-- machine-paced, 2 hand-paced; prog0, rate, t0, kk) and e.want; returns whether they changed, or nil when no event
-- can be told (the machine standing and nothing for the hand).
local function plan(b, e, now, m, prog, te)
  local r = e.rd or 0
  local L = e.L
  local T, form, q0, rq_d, lag
  e.fpl, e.pfp = nil, nil
  if e.k == M.KIND_PUT then
    local okc, o = pcall(out_count, m)
    o = okc and o or 0
    local need = e.need or 1
    local ppc = e.ppc or 1
    local ret = te and te + L or now
    if o >= need then
      T, form = math.max(ret, now) + L, 2
    else
      if r <= 0 then
        return nil
      end
      local c = ceil((need - o) / ppc)
      local ctot = math.max(c, ceil(need / ppc))
      local f = now + wrap_in(e, prog, r, c)
      e.fpl, e.pfp = f, e.lpf + c
      local pick = math.max(f + 1, ret)
      T = pick + L
      form = f + 1 >= ret and 1 or 2
      q0, rq_d, lag = ((ctot - c) + prog) / ctot, r / ctot, T - f
    end
  else
    local pmin = e.P or (2 * L - 2)
    local B = te and te + pmin or now + 1
    if r > 0 then
      local f = now + wrap_in(e, prog, r, 1)
      e.fpl, e.pfp = f, e.lpf + 1
      T = f + 1
      if T >= B then
        form, q0, rq_d, lag = 1, prog, r, 1
      else
        T, form = B, 2
      end
    elseif te and e.P then
      T, form = B, 2
    else
      return nil
    end
  end
  if T <= now then
    T = now + 1
  end
  e.want = T
  -- Kept when the parameters sent already give this tick for the next event.
  if e.rq and e.rq > 0 and e.f == form and put_tick(e, e.kk + 1) == T then
    return false
  end
  local old_rq, old_p, old_t = e.rq, e.p0q, e.t0
  if form == 1 then
    e.p0q, e.rq = quant(q0), math.max(1, quant(rq_d))
    e.t0 = now + lag - 1
  else
    local per = te and T - te or (2 * L)
    per = math.max(1, per)
    e.p0q, e.rq = 0, math.max(1, floor(SCALE / per))
    e.t0 = T - per - 2
  end
  e.kk, e.f = 0, form
  local pt = put_tick(e, 1)
  if pt and pt ~= T then
    e.t0 = e.t0 + (T - pt)
  end
  return e.rq ~= old_rq or e.p0q ~= old_p or e.t0 + 0 ~= (old_t or -1)
end

-- Measuring: the machine's progress read now, again MEASURE ticks on for its rate.
local function mach_measure(b, e, now, m)
  local ok, prog, pf = pcall(craft_read, m)
  e.lpr, e.lpf, e.lt = ok and prog or 0, ok and pf or 0, now
  e.m, e.sk, e.hold, e.ph, e.pre, e.lr = true, nil, nil, nil, nil, 0
  due_at(b, e, now + MEASURE)
end

-- (Re)arms an inserter as a machine chain: one end a belt, the other an assembling machine or furnace (a[15] 1).
function M.arm_mach(b, unit, a)
  if not (mach_on() and a and not a[4] and arms("m")) then
    return
  end
  local m, mk = a[13], a[15]
  if mk == nil or mk == 0 then
    if retires("m") then
      H.resolve_machine_end(a)
      m, mk = a[13], a[15]
    else
      -- (Observing, sched_plain_reads: looked up on a copy, the actor's own machine end left to the polls, which
      -- look it up on their own clock; the source keeps it, e.mm.)
      local t = { a[1], a[2], a[3] }
      H.resolve_machine_end(t)
      m, mk = t[13], t[15]
    end
  end
  if mk ~= 1 or not (m and m.valid) then
    return
  end
  local kind
  if a[3] and not a[2] then
    kind = M.KIND_PUT
  elseif a[2] and not a[3] then
    kind = M.KIND_TAKE
  else
    return
  end
  local now = game.tick
  if is_world() then
    local ck = b.sched_ck or W.client_key(storage.f3d)
    if not ck then
      return
    end
    b.sched_ck = ck
    local w = W.world_of(b.si or world.surface().index, true)
    local sid = sid_of(unit, kind)
    local e = w.src[sid]
    local measure = false
    if not e then
      e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0, mc = 0,
        pb = POLL_BACK0, clients = {} }
      w.src[sid] = e
      w.srcl[#w.srcl + 1] = sid
      measure = true
    end
    local belt = kind == M.KIND_PUT and a[3] or a[2]
    if not e.clients[ck] then
      e.clients[ck] = { ss_due = true, ss_sent = false, seq = 0, rep = 0 }
      e.mm = e.mm or m
      if not e.drop and belt then
        set_drop(w, e, belt)
      end
    elseif e.arm_tick ~= now then
      measure = true
      set_drop(w, e, belt)
    end
    if measure then
      e.arm_tick = now
      e.mm = m
      local okl, legs = pcall(M.leg_ticks or leg_local, a[1])
      e.L = okl and legs and legs > 0 and legs or 12
      local okp, ppc = pcall(ppc_read, m)
      e.ppc = okp and ppc or 1
      e.pol = nil
      w.src_mach = true
      mach_measure(w, e, now, m)
      count("sched_arms")
      count("sm_arms")
    end
    return
  end
  state_of(b)
  local sid = sid_of(unit, kind)
  local e = b.src[sid]
  if not e then
    e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0, mc = 0,
      pb = POLL_BACK0 }
    b.src[sid] = e
    b.srcl[#b.srcl + 1] = sid
  end
  set_drop(b, e, kind == M.KIND_PUT and a[3] or a[2])
  e.mm = a[15] ~= 1 and m or nil
  local okl, legs = pcall(M.leg_ticks or leg_local, a[1])
  e.L = okl and legs and legs > 0 and legs or 12
  local okp, ppc = pcall(ppc_read, m)
  e.ppc = okp and ppc or 1
  e.pol = nil
  b.src_mach = true
  mach_measure(b, e, now, m)
  count("sched_arms")
  count("sm_arms")
end

-- Whether the actors' polls leave this inserter to the schedule: a chain running on it (not measuring, seeking or
-- handed back to polling).
function M.mach_has(b, unit)
  if not mach_on() or not retires("m") then
    return false
  end
  if is_world() then
    local w = W.world_of(b.si, false)
    if not w or w.shed then
      return false
    end
    local ck = b.sched_ck or W.client_key(storage.f3d)
    if not ck then
      return false
    end
    for _, kind in ipairs({ M.KIND_PUT, M.KIND_TAKE }) do
      local e = w.src[unit * 8 + kind]
      if e and e.clients[ck] and e.s == M.RUNNING and not e.m and not e.sk and not e.pol then
        return true
      end
    end
    return false
  end
  local src = b.src
  if not src or b.shed then
    return false
  end
  for _, kind in ipairs({ M.KIND_PUT, M.KIND_TAKE }) do
    local e = src[unit * 8 + kind]
    if e and e.s == M.RUNNING and not e.m and not e.sk and not e.pol then
      return true
    end
  end
  return false
end

-- The lane's items as a flat list [uid, pos, line index, item name, ...] (a take's ids on the tick before).
local function snapshot(lines, i0, i1, e)
  local out = {}
  for i = i0, i1 do
    local line = lines[i]
    local f = H.fns and H.fns(lines, i)
    local ok, contents
    if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.get_dc and e.drop then
      ok, contents = pcall(H.get_dc, e.drop * LANE_KEYS + i, line, f, "schedule_before")
    else
      if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
        H.count_dc_api(e.drop and (e.drop * LANE_KEYS + i) or nil, "schedule_before")
      end
      ok, contents = pcall(f and f[3] or line.get_detailed_contents)
    end
    if ok then
      if H.mark and e.drop then H.mark(e.drop * LANE_KEYS + i, "schedule_before", #contents) end
      for _, it in ipairs(contents) do
        out[#out + 1] = it.unique_id
        out[#out + 1] = floor(it.position * 256 + 0.5)
        out[#out + 1] = i
        out[#out + 1] = it.stack.name
      end
    end
  end
  return out
end

-- (P5 client half, measuring) The client's take rules against the game's take of item `tu` (kind `name`) from line
-- `ti`, from the snapshot `pre` (the tick before) and the line's items on the take's tick (`now_pos`: uid -> pos):
-- the rule (BeltSim.pred_take_at: the hindmost of its kind the tick before; counted sm_rule_same / sm_rule_other), and
-- whether the client, which applies it on the take's tick, could call it (an item within a step of the line's end then,
-- the line neither moved whole nor stood: sm_rule_unsure); the first rule (the 4th from the front on a packed lane,
-- else the front one) as sm_rule_old_same / sm_rule_old_other. Per source too (e.rs, e.ro, e.ru, e.oo).
local RULE_DEEP, RULE_GAP = 4, 68
local function rule_check(e, pre, ti, tu, name, now_pos, step, len)
  local xs, us = {}, {}
  for x = 1, #(pre or {}), 4 do
    if pre[x + 2] == ti and pre[x + 3] == name then
      local k = #xs + 1
      while k > 1 and xs[k - 1] > pre[x + 1] do
        xs[k], us[k] = xs[k - 1], us[k - 1]
        k = k - 1
      end
      xs[k], us[k] = pre[x + 1], pre[x]
    end
  end
  if #us == 0 then
    return
  end
  local m = 1
  if #us >= RULE_DEEP then
    m = RULE_DEEP
    for k = 2, RULE_DEEP do
      if xs[k] - xs[k - 1] > RULE_GAP then
        m = 1
        break
      end
    end
  end
  if us[m] == tu then
    count("sm_rule_old_same")
  else
    count("sm_rule_old_other")
    e.oo = (e.oo or 0) + 1
  end
  -- the client's view on the take's tick: its line's hindmost, and whether the line moved whole or stood
  local back, moved, still = -1, 0, 0
  for k = 1, #us do
    local p1 = now_pos[us[k]]
    if p1 then
      if p1 > back then
        back = p1
      end
      if p1 < xs[k] then
        moved = moved + 1
      else
        still = still + 1
      end
    end
  end
  if back >= len - step and moved > 0 and still > 0 then
    count("sm_rule_unsure")
    e.ru = (e.ru or 0) + 1
  elseif us[#us] == tu then
    count("sm_rule_same")
    e.rs = (e.rs or 0) + 1
  else
    count("sm_rule_other")
    e.ro = (e.ro or 0) + 1
  end
end

-- The item a take took: the one id of the snapshot `pre` gone from the lanes now that wasn't at the lane's exit end
-- (where an item goes on to the next belt). Returns uid, pos, line index, the read lane's count and front (or 0s), and
-- its item name.
local function taken_of(pre, lines, i0, i1, step, now_pos, e)
  local now_ids = {}
  local cnt, front = 0, -1
  for i = i0, i1 do
    local line = lines[i]
    local f = H.fns and H.fns(lines, i)
    local ok, contents
    if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.get_dc and e.drop then
      ok, contents = pcall(H.get_dc, e.drop * LANE_KEYS + i, line, f, "schedule_after")
    else
      if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
        H.count_dc_api(e.drop and (e.drop * LANE_KEYS + i) or nil, "schedule_after")
      end
      ok, contents = pcall(f and f[3] or line.get_detailed_contents)
    end
    if ok then
      if H.mark and e.drop then H.mark(e.drop * LANE_KEYS + i, "schedule_after", #contents) end
      if i0 == i1 then
        cnt = #contents
        front = contents[1] and floor(contents[1].position * 256 + 0.5) or -1
      end
      for _, it in ipairs(contents) do
        now_ids[it.unique_id] = true
        if now_pos then
          now_pos[it.unique_id] = floor(it.position * 256 + 0.5)
        end
      end
    end
  end
  local tu, tp, ti, tn, n = 0, -1, 0, nil, 0
  for x = 1, #(pre or {}), 4 do
    local u, pos = pre[x], pre[x + 1]
    if not now_ids[u] and pos > step + 1 then
      n = n + 1
      tu, tp, ti, tn = u, pos, pre[x + 2], pre[x + 3]
    end
  end
  if n ~= 1 then
    return 0, -1, 0, cnt, front, nil
  end
  return tu, tp, ti, cnt, front, tn
end

-- Back to polling (state by the cause), looked at again after e.pb ticks (doubling).
local function to_polling(b, e, p, now, state, why)
  e.pol, e.m, e.sk, e.hold, e.ph, e.pre = true, nil, nil, nil, nil, nil
  -- (sched_noread, chains: its belt read a while.)
  W.nr_back(b, e, now, "polled")
  count("sm_nr_back_polled")
  e.seq = e.seq + 1
  e.s = state == M.RUNNING and M.OFF or state
  W.ss_due(b, e)
  e.mc = 0
  count("sm_polled")
  if why then
    count("sm_polled_" .. why)
  end
  if O.sched_blocked_sleep and e.s == M.BLOCKED then
    W.enter_blocked_sleep(b, e, now, e.pb)
  else
    due_at(b, e, now + e.pb)
  end
  e.pb = math.min(POLL_BACK_MAX, e.pb * 2)
  W.sync_poll_ctx(b, e)
end

-- A miss: counted by cause; seeking the next event (the hand read every tick) to plan from, or after
-- MACH_MISS_MAX in a row back to polling.
local function mach_miss(b, e, p, now, why, state, rec)
  count("sm_miss")
  count("sm_miss_" .. why)
  e.mc = (e.mc or 0) + 1
  mnr_miss(b, e, now)
  if rec then
    e.seq = e.seq + 1
    e.s = state == M.RUNNING and M.RUNNING or state
    W.sv(b, e, p, rec, 2)
  end
  if state ~= M.RUNNING or e.mc >= MACH_MISS_MAX then
    to_polling(b, e, p, now, state, state ~= M.RUNNING and why or "misses")
    return
  end
  e.sk, e.hold, e.ph, e.pre, e.lr = now, nil, nil, nil, 0
  e.lh = nil
  due_at(b, e, now + 1)
end

-- An event found (te: its tick; hit 1 on time, 2 held, 0 not predicted, -1 the first after a seek: the actors' polls
-- had it, nothing counted or sent but the new parameters in ss): the client's reads (H.acted), the next planned; sv by
-- the drills' rule (1st, 2nd, 4th ... on time) or always when the parameters changed (quiet: none).
local function mach_event(b, e, p, now, a, m, prog, te, hit, rec, quiet, held)
  local took = e.k == M.KIND_TAKE
  local units = 0
  -- (sched_noread, chains: an event on time (or held a moment) whose item the sv names, not read.)
  local nr = false
  local nr_map = nil
  local check_nr = (hit == 1 or hit == 2) and rec and (rec[5] or 0) > 0
  if hit == 2 and (held or 0) > NOREAD_HOLD then
    W.nr_back(b, e, now, "held")
    count("sm_nr_back_held")
    check_nr = false
  end
  if hit == 0 then
    mnr_miss(b, e, now)
  end
  if b.world then
    nr_map = {}
    local v_once = nil
    if hit == -1 and O.sched_plain_reads ~= false and W.any_client(b, e, function() return retires("m") end) then
      v_once = H.actor_value(a)
    end
    for _, ck in ipairs(W.sorted_keys(e.clients)) do
      local st = W.client_state(ck)
      if W.is_active(st, b.si) then
        units = units + W.serve_raw(st, function()
          local b_k = st.bs
          local a_k = b_k.actors and b_k.actors[e.u]
          if not a_k then
            return 0
          end
          local u = 0
          local tell = retires("m")
          local first = hit == -1 and O.sched_plain_reads ~= false
          if first and tell then
            first = v_once == nil or a_k[5] ~= v_once
          end
          if tell and (hit >= 0 or first) then
            local nr_ck = check_nr and W.mach_noread_ok(b, b_k, e, now) or false
            if nr_ck and hit >= 0 then
              nr_map[ck] = true
              count(took and "sm_nr_take" or "sm_nr_put")
              e.nnr = (e.nnr or 0) + 1
            else
              local p_k = H.ensure_payload(st, b_k)
              local u1, x1 = H.acted(b_k, a_k, took, not took, math.max(1, now - (e.la or now - 1)), p_k)
              u = (u1 or 0) + (x1 or 0)
              if hit < 0 then
                count("sm_seek_read")
              else
                count(took and "sm_rd_take" or "sm_rd_put")
                e.nrd = (e.nrd or 0) + 1
              end
            end
          end
          if tell then
            a_k[5], a_k[7] = nil, nil
          end
          return u
        end)
      end
    end
    e.la = now
  else
    if check_nr then
      nr = mach_noread_ok(b, e, now)
    end
    -- (Observing, sched_plain_reads: nothing read, the polls' state left alone; they read this event themselves.)
    local tell = retires("m")
    local first = hit == -1 and O.sched_plain_reads ~= false
    if first and tell then
      -- (sched_plain_reads: the first event a seek finds is read as any other unless the polls saw it already (their
      -- hand count is the hand's now). Before, it was left to the polls, whose count is forgotten below while the chain
      -- leaves them: a put or take found while seeking was never read.)
      local v = H.actor_value(a)
      first = v == nil or a[5] ~= v
    end
    if tell and (hit >= 0 or first) then
      -- (belt-all2: the no-read choice inside the read condition; nr only for a client that predicts chains, spm.)
      if nr and hit >= 0 then
        count(took and "sm_nr_take" or "sm_nr_put")
        e.nnr = (e.nnr or 0) + 1
      else
        local u1, x1 = H.acted(b, a, took, not took, math.max(1, now - (e.la or now - 1)), p)
        units = (u1 or 0) + (x1 or 0)
        if hit < 0 then
          count("sm_seek_read")
        else
          count(took and "sm_rd_take" or "sm_rd_put")
          e.nrd = (e.nrd or 0) + 1
        end
      end
    end
    e.la = now
    if tell then
      a[5], a[7] = nil, nil
    end
  end
  if e.te and te - e.te > 0 then
    local per = te - e.te
    -- (A take's own period: learned from two equal gaps while the hand, not the machine, set the pace.)
    if took and e.lper == per and (e.f == 2 or (e.rd or 0) <= 0) then
      e.P = per
    end
    e.lper = per
  end
  e.te = te
  if hit == 1 then
    e.kk = e.kk + 1
  end
  local changed = plan(b, e, now, m, prog, te)
  if changed == nil then
    local why, state = cause_of(m, a[1], "off")
    to_polling(b, e, p, now, state, why)
    return units
  end
  if hit == 1 then
    e.ev = e.ev + 1
    e.mc, e.pb = 0, POLL_BACK0
    e.ok = (e.ok or 0) + 1
    e.nh = (e.nh or 0) + 1
    count("sm_hit")
    local vmax = tonumber(O.sched_verify_max) or 16
    local q = e.ev
    while q > 1 and q % 2 == 0 do
      q = q / 2
    end
    if changed then
      e.seq = e.seq + 1
      count("sm_replans")
      if not quiet then
        W.sv(b, e, p, rec, 2)
      else
        W.ss_due(b, e)
      end
    elseif not quiet then
      if b.world then
        W.sv(b, e, p, rec, nil, function(st)
          local ck = W.client_key(st)
          return (nr_map[ck] or (e.ev <= vmax and q == 1)) and rec or nil
        end)
      elseif nr or (e.ev <= vmax and q == 1) then
        -- (sched_noread: every unread event's sv.)
        send_sv(e, p, rec)
      end
    end
  elseif hit == 2 then
    count("sm_held")
    e.seq = e.seq + 1
    W.sv(b, e, p, rec)
  elseif hit == 0 then
    e.seq = e.seq + 1
    W.sv(b, e, p, rec, 2)
  else
    e.seq = e.seq + 1
    W.ss_due(b, e)
  end
  if e.s ~= M.RUNNING then
    e.s = M.RUNNING
    W.ss_due(b, e)
  end
  e.lr, e.hold = 0, nil
  if took then
    e.ph = 1
    due_at(b, e, math.max(now + 1, e.want - 1))
  else
    e.ph = nil
    due_at(b, e, e.want)
  end
  W.sync_poll_ctx(b, e)
  return units
end

local function check_mach(b, e, p, now, period)
  local a
  if b.world then
    a = W.actor(b, e)
  elseif b.actors then
    a = b.actors[e.u]
  end
  local ins = a and a[1]
  if not (a and ins and ins.valid and not a[4]) then
    drop_src(b, e, p)
    return 1
  end
  local belt = e.k == M.KIND_PUT and a[3] or a[2]
  local m, mk = a[13], a[15]
  if mk ~= 1 and e.mm then
    -- (Observing: the machine end the source looked up itself, arm_mach.)
    m, mk = e.mm, 1
  end
  if not belt or mk ~= 1 or not (m and m.valid) then
    drop_src(b, e, p)
    return 1
  end
  if belt ~= e.drop then
    set_drop(b, e, belt)
  end
  local lean = O.sched_seek_lean ~= false
  if lean and not (b.world and W.belt(b, e, belt) or b.belts[belt]) then
    -- (Its belt is not loaded for this client, not yet or no longer: nothing to seek or tell. Back to polling, looked
    -- at again after its back-off; it goes when its inserter leaves the client's actors.)
    count("sm_unloaded")
    e.lpr, e.lpf, e.lt = nil, nil, nil
    to_polling(b, e, p, now, M.OFF, "unloaded")
    return 1
  end
  count("sched_checks")
  count("sm_checks")
  local ok, prog, pf = pcall(craft_read, m)
  if not ok then
    drop_src(b, e, p)
    return 1
  end
  local units = CHECK_UNITS
  local dt = now - (e.lt or now)
  if dt > 0 and e.lpr then
    local d = prog - e.lpr + (pf - (e.lpf or pf))
    if d > 0 then
      e.rd = d / dt
    elseif e.m then
      e.rd = 0
    end
  end
  e.lpr, e.lpf, e.lt = prog, pf, now
  -- Handed back to polling: armed again.
  if e.pol then
    W.untrack_blocked(b, e)
    local okp, ppc = pcall(ppc_read, m)
    e.ppc = okp and ppc or e.ppc
    e.pol = nil
    mach_measure(b, e, now, m)
    W.sync_poll_ctx(b, e)
    return units
  end
  -- Measured: seeking the first event, the hand read every tick.
  if e.m then
    e.m = nil
    if lean and (e.rd or 0) <= 0 and status_of(ins) ~= "working" then
      -- (Nothing moved while it was measured: no seek. Polled as today, looked at again after its back-off.)
      local why, state = cause_of(m, ins, "idle")
      count("sm_idle")
      to_polling(b, e, p, now, state == M.RUNNING and M.OFF or state, state == M.RUNNING and "idle" or why)
      return units
    end
    e.sk, e.lh = now, nil
    due_at(b, e, now + 1)
    return units
  end
  local lines, i0, i1 = drop_lines(b, e)
  local step = lines and lines.v or 8
  if e.sk then
    local h = hand_of(ins)
    local lh = e.lh
    e.lh = h
    count("sm_seek_reads")
    if lh ~= nil and ((e.k == M.KIND_PUT and h < lh) or (e.k == M.KIND_TAKE and h > lh)) then
      e.sk = nil
      local rec = { now, 0, 0, -1, 0, -1 }
      if e.k == M.KIND_PUT and lines then
        local bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, 0, step)
        units = units + (i1 - i0 + 1)
        if bu then
          e.ln, e.lp = e.drop * LANE_KEYS + bi, bp
          e.itn = bst and bst.name or ""
          e.st = bst and math.min(4, bst.count) or 1
          e.need = (e.st or 1) > 1 and e.st or 1
        end
        rec = { now, bu and 1 or 0, cnt, front, bu or 0, bp or -1 }
      end
      return units + mach_event(b, e, p, now, a, m, prog, now, -1, rec)
    end
    if e.skt ~= e.sk then
      e.skt, e.skn = e.sk, 0
    end
    e.skn = e.skn + 1
    if (lean and (e.skn > SEEK_READS or now - e.sk > SEEK_LONG)) or (not lean and now - e.sk > SEEK_TICKS) then
      local why, state = cause_of(m, ins, "lost")
      to_polling(b, e, p, now, state, why)
      return units
    end
    local waits
    if e.k == M.KIND_PUT then
      local okc, oc = pcall(out_count, m)
      waits = h == 0 and okc and oc == 0
    else
      waits = h == 0 and status_of(ins) == "waiting_for_space_in_destination"
    end
    -- (A craft just ended: the hand acts on the next read or two, while its status still says waiting.)
    if pf ~= e.spf then
      e.spf, e.sno = pf, now + 3
    end
    if lean and (e.rd or 0) > 0 and waits and now >= (e.sno or 0) then
      -- (The hand waits for the machine, nothing to pick or no room to put: nothing before the craft ends.)
      local left = floor((1 - prog) / e.rd) - 2
      if left > 4 then
        count("sm_seek_sleeps")
        due_at(b, e, now + math.min(left, 600))
        return units
      end
    end
    due_at(b, e, now + 1)
    return units
  end
  -- A take: the tick before, the hand and the lane's ids; on the tick, the hand.
  if e.k == M.KIND_TAKE then
    if not lines then
      to_polling(b, e, p, now, M.OFF, "lost")
      return units
    end
    local h = hand_of(ins)
    if e.ph == 1 then
      e.ph, e.h0 = 2, h
      e.pre = snapshot(lines, i0, i1, e)
      units = units + (i1 - i0 + 1)
      due_at(b, e, math.max(now + 1, e.want))
      return units
    end
    local want = e.want or now
    if e.h0 and e.h0 > 0 then
      local why, state = cause_of(m, ins, "early")
      mach_miss(b, e, p, now, why, state, { now - 1, 0, 0, -1, 0, -1 })
      return units
    end
    if h > 0 then
      local now_pos = {}
      local tu, tp, ti, cnt, front, tn = taken_of(e.pre, lines, i0, i1, step, now_pos, e)
      units = units + (i1 - i0 + 1)
      if ti > 0 and not e.ln then
        e.ln, e.lp = e.drop * LANE_KEYS + ti, tp
        -- (P5 client half: the item it takes, so the client's rule looks only at those; ss item id.)
        e.itn = tn
        W.ss_due(b, e)
      end
      if tu > 0 and tn then
        local okl, len = pcall(function() return lines[ti].line_length end)
        rule_check(e, e.pre, ti, tu, tn, now_pos, step, okl and floor(len * 256 + 0.5) or 256)
      end
      local jitter = now - want
      count("sm_jit_sum", math.abs(jitter))
      if math.abs(jitter) > (BS.counts.sm_jit_max or 0) then
        BS.counts.sm_jit_max = math.abs(jitter)
      end
      local hit = jitter == 0 and 1 or 0
      if hit == 0 then
        local why = cause_of(m, ins, "late")
        count("sm_miss")
        count("sm_miss_" .. why)
        e.mc = (e.mc or 0) + 1
        if e.an and math.abs(jitter) == 1 then
          e.tie = e.aj + jitter - e.an
        end
      end
      -- (The taken id not told apart (tu 0): a hit counted, its sv not sent.)
      local rec = { now, hit, cnt, front, tu, tp }
      units = units + mach_event(b, e, p, now, a, m, prog, now, hit, rec, hit == 1 and tu == 0)
      if hit == 0 and e.mc >= MACH_MISS_MAX then
        to_polling(b, e, p, now, M.RUNNING, "misses")
      end
      e.h0, e.pre = nil, nil
      return units
    end
    if e.lr < LATE_TRIES then
      e.lr = e.lr + 1
      e.h0, e.pre = 0, snapshot(lines, i0, i1, e)
      units = units + (i1 - i0 + 1)
      due_at(b, e, now + 1)
      return units
    end
    local why, state = cause_of(m, ins, empty_cause(e, prog, pf))
    mach_miss(b, e, p, now, why, state, { now, 0, 0, -1, 0, -1 })
    return units
  end
  -- A put held above the belt (its spot taken): the lane's count every tick, the put found when room comes.
  if e.hold then
    local n = lines and lane_count(lines, i0, e.drop) or -1
    if n == e.bn and now - e.hold < HOLD_TICKS then
      count("sm_hold_checks")
      due_at(b, e, now + 1)
      return 1
    end
    e.bn = n
    local bi, bu, bp, bst, cnt, front = nil, nil, nil, nil, 0, -1
    if lines then
      bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, 0, step)
      units = units + (i1 - i0 + 1)
    end
    if bu then
      local since = e.lp and math.max(0, floor((e.lp - bp) / step + 0.5)) or 0
      count("sched_held")
      count("sm_held_ticks", now - e.hold)
      return units + mach_event(b, e, p, now, a, m, prog, now - since, 2, { now - since, 2, cnt, front, bu, bp }, nil, now - e.hold)
    end
    if now - e.hold >= HOLD_TICKS then
      e.hold = nil
      to_polling(b, e, p, now, M.BLOCKED, "blocked")
      return units
    end
    due_at(b, e, now + 1)
    return units
  end
  -- A put due: the drop lane's new item.
  local want = e.want or now
  local late = math.max(0, now - want)
  local bi, bu, bp, bst, cnt, front = nil, nil, nil, nil, 0, -1
  if lines then
    bi, bu, bp, bst, cnt, front = find_new(e, lines, i0, i1, late, step)
    units = units + (i1 - i0 + 1)
  end
  if bu then
    local since = e.lp and math.max(0, floor((e.lp - bp) / step + 0.5)) or 0
    local at = now - since
    local jitter = at - want
    if not e.ln or not e.lp then
      e.ln, e.lp = e.drop * LANE_KEYS + bi, bp
      e.itn = bst and bst.name or ""
      e.st = bst and math.min(4, bst.count) or 1
      W.ss_due(b, e)
    end
    count("sm_jit_sum", math.abs(jitter))
    if math.abs(jitter) > (BS.counts.sm_jit_max or 0) then
      BS.counts.sm_jit_max = math.abs(jitter)
    end
    local rec = { at, jitter == 0 and 1 or 0, cnt, front, bu, bp }
    if jitter ~= 0 then
      local why = jitter < 0 and "early" or cause_of(m, ins, "late")
      count("sm_miss")
      count("sm_miss_" .. why)
      e.mc = (e.mc or 0) + 1
      if e.an and math.abs(jitter) == 1 then
        e.tie = e.aj + jitter - e.an
      end
    end
    units = units + mach_event(b, e, p, now, a, m, prog, at, jitter == 0 and 1 or 0, rec)
    if jitter ~= 0 and e.mc >= MACH_MISS_MAX then
      to_polling(b, e, p, now, M.RUNNING, "misses")
    end
    return units
  end
  local h = hand_of(ins)
  local hs = status_of(ins)
  if h > 0 and hs == "waiting_for_space_in_destination" then
    e.hold, e.bn = now, lines and lane_count(lines, i0, e.drop) or -1
    count("sm_holds")
    due_at(b, e, now + 1)
    return units
  end
  if e.lr < LATE_TRIES then
    e.lr = e.lr + 1
    due_at(b, e, now + 1)
    return units
  end
  local why, state = cause_of(m, ins, h > 0 and "late" or empty_cause(e, prog, pf))
  mach_miss(b, e, p, now, why, state, { now, 0, cnt, front, 0, -1 })
  return units
end
M.check_mach = check_mach

-- `/f3d-bs sched` second line: the machine chains.
function M.report_mach(b)
  local by = { [0] = 0, 0, 0, 0 }
  local nk = { [4] = 0, [5] = 0 }
  local pol, run = 0, 0
  local src = is_world() and ((W.world_of((b and b.si) or (world.surface() and world.surface().index), false) or {}).src or {})
    or (b and b.src or {})
  for _, e in pairs(src) do
    if is_mach(e) then
      nk[e.k] = nk[e.k] + 1
      by[e.s] = (by[e.s] or 0) + 1
      if e.pol then
        pol = pol + 1
      elseif e.s == M.RUNNING and not e.m and not e.sk then
        run = run + 1
      end
    end
  end
  local c = BS.counts
  local hit, miss, held = c.sm_hit or 0, c.sm_miss or 0, c.sm_held or 0
  local why = {}
  for _, k in ipairs({ "early", "late", "slow", "low_power", "starved", "blocked", "off", "lost" }) do
    why[#why + 1] = k .. "=" .. (c["sm_miss_" .. k] or 0)
  end
  local n = hit + held + miss
  local nrl = string.format(" noread (chains) in force %s: unread puts=%d takes=%d, read puts=%d takes=%d, read because watched=%d quiet=%d steady=%d shared=%d, back to reads miss=%d held=%d polled=%d; take rule same=%d other=%d",
    tostring(mach_noread_on()), c.sm_nr_put or 0, c.sm_nr_take or 0, c.sm_rd_put or 0, c.sm_rd_take or 0, c.sm_nr_watched or 0,
    c.sm_nr_quiet or 0, c.sm_nr_steady or 0, c.sm_nr_shared or 0, c.sm_nr_back_miss or 0, c.sm_nr_back_held or 0,
    c.sm_nr_back_polled or 0, c.sm_rule_same or 0, c.sm_rule_other or 0) .. string.format(" unsure=%d (first rule same=%d other=%d)",
    c.sm_rule_unsure or 0, c.sm_rule_old_same or 0, c.sm_rule_old_other or 0)
  return string.format("[Zenith] bs sched_mach %d: sched_mach=%s puts=%d takes=%d scheduled=%d polled=%d hit=%d held=%d miss=%d (%s) "
    .. "(%.1f%% hit, %.1f%% with held) replans=%d checks=%d seek_reads=%d hold_checks=%d polls_skipped=%d backoffs=%d (blocked=%d starved=%d off=%d misses=%d lost=%d) jitter_mean=%.2f jitter_max=%d",
    game.tick, tostring(mach_on()), nk[4], nk[5], run, pol, hit, held, miss, table.concat(why, " "),
    n > 0 and 100 * hit / n or 0, n > 0 and 100 * (hit + held) / n or 0, c.sm_replans or 0, c.sm_checks or 0,
    c.sm_seek_reads or 0, c.sm_hold_checks or 0, c.sched_mach_polls_skipped or 0, c.sm_polled or 0, c.sm_polled_blocked or 0, c.sm_polled_starved or 0,
    c.sm_polled_off or 0, c.sm_polled_misses or 0, c.sm_polled_lost or 0,
    n > 0 and (c.sm_jit_sum or 0) / n or 0, c.sm_jit_max or 0) .. nrl
end

-- ================================================================================ loaders (`/f3d-bs sched_loader`)
-- (belt-predict P4, bridge half; off by default, needs `sched`.) A loader is a source of its own: kind 2 fills its belt
-- from its chest (loader_type output), kind 3 drains its belt into the chest (input). One source a loader: both its
-- lanes go on the same ticks. Each is checked every few ticks (an interval its belt's speed gives) instead of the
-- loader and the belt next to it being watched every update; at a check both are read for the client as the watch did.
--
-- What the game does (measured on Factorio 2.1, tools/belt_live/loaders.py, docs/BELT-DETERMINISM.md "Loaders"):
-- * A filling loader puts on both lanes on the same tick, one stack-1 item a lane, as a progress A (1/256 tile) going up
--   by the lane's speed v a tick and wrapping at 64: the item is on its lane at line position 120 - A (lane 128 long)
--   the tick A wraps, so its lane is packed 64 apart behind the last item (put when that one is at 56 or less). Yellow
--   8 ticks a put, red 4, blue 3, 3, 2; a turbo loader onto a line ending in a blue loader went at blue's speed (the
--   line's). A chest running empty stops it (no put), items again: puts from the next tick. A filter or the chest's
--   items change only the item. No stacking (belt stack bonus 3: stacks of 1).
-- * A draining loader takes every item that reaches its lane's end the tick it gets there (free lane: at the lane's
--   rate); a full chest stops it with its items standing at 0 and 64, an emptied one takes again the next tick. A
--   filter that doesn't pass the item stops it the same way.
-- * A loader's lanes are pieces of their belt's line (total_segment_length from the loader through the belts to the
--   loader at the far end); items keep their unique ids across.
--
-- Prediction (ss: the drills' form, so the client's formula is the same): rate rq = v * 2^18 (v / 64 x 2^24), prog0
-- p0q = (A0 + 1) * 2^18 and t0 = T - 1 for A0 read on tick T (A0 = 120 - the newest item's position), normalised to
-- 0 <= p0q < 2^24 + rq by moving t0; put k after t0 is then on its lane at the read of t0 + floor((k * 2^24 - p0q) / rq)
-- + 2 (= T + ceil((64k - A0) / v)), at line position 120 - ((A0 + v (t - T)) mod 64) of the loader's lane (line pos in ss
-- is 120). A drain's ss has the lane's rate (the most it takes) with prog0 0: running means its lane's end takes
-- whatever comes.
--
-- Checks (why these intervals): a fill every N = floor(57 / v) + floor(the next belt's lane length / its speed) - 1
-- ticks (11 for blue, 18 red, 38 yellow onto their own belts; 14 yellow onto turbo): an item put since the last check is then still on the loader's lane or the belt in front, so the
-- new unique ids there (above the last seen) are every put since, counted exactly; the check is those four lanes'
-- items (both lanes, loader and next belt): the count of new ids a lane = the puts predicted since, the newest at the
-- predicted position, the item the one sent. A drain every N = ceil(lane length / v) + 2 ticks (8 blue, 18 yellow): an
-- item on the loader's lane at one check has reached the end by the next, so none of them may still be there (its two
-- lanes' items). A chest's count is no check: an infinity chest's never changes, and inserters or trains filling the
-- chest or a second loader on it make its drop differ from the puts (measured: 20 of 30 windows off with an inserter).
-- A miss (empty, blocked, full, filter, item, lost) seeks again (fill: the lanes two ticks running give v and A);
-- LDR_MISS_MAX misses in a row or a cause that stops the loader (empty, blocked, full, filter) hand it back to the watch
-- (state 1 blocked, 2 starved, 3 off), looked at again after e.pb ticks (600, doubling to 3600).
M.KIND_FILL, M.KIND_DRAIN = 2, 3
local LDR_MISS_MAX = 3
local LDR_SEEK_TICKS = 30
local LDR_TOP_GAP = 8 -- the put spot: the loader's lane length - 8 (120 of 128)
local LDR_PACK = 64

local function ldr_on()
  return O.sched == true and O.sched_loader == true
end
M.ldr_on = ldr_on

local function is_ldr(e)
  return e.k == M.KIND_FILL or e.k == M.KIND_DRAIN
end
M.is_ldr = is_ldr

-- A lane's items: list of {uid, pos (1/256), name}, front first as the game lists them.
local function ldr_items(line, f, key)
  local ok, contents
  if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.get_dc and key then
    ok, contents = pcall(H.get_dc, key, line, f, "loader")
  else
    if O.det_split and O.det_fullread_opt and O.det_dedup_reads and H.count_dc_api then
      H.count_dc_api(key, "loader")
    end
    ok, contents = pcall(f and f[3] or line.get_detailed_contents)
  end
  local out = {}
  if ok then
    for _, it in ipairs(contents) do
      out[#out + 1] = { it.unique_id, floor(it.position * 256 + 0.5), it.stack.name }
    end
  end
  return out
end

-- The loader's container's item count (its chest inventory; 0 for none or an error).
local function ldr_container_count(ent)
  local ok, c = pcall(function() return ent.loader_container end)
  if not (ok and c and c.valid) then
    return 0
  end
  local ok2, n = pcall(function() return c.get_inventory(defines.inventory.chest).get_item_count() end)
  return ok2 and n or 0
end

-- Whether the loader's filter lets `name` through (true with no filter set or no filter API).
local function ldr_passes(ent, name)
  local ok, f = pcall(ent.get_filter, 1)
  if not ok or f == nil then
    return true
  end
  local fname = type(f) == "table" and (type(f.name) == "table" and f.name.name or f.name) or f
  local okm, mode = pcall(function() return ent.loader_filter_mode end)
  local pass = fname == name
  if okm and mode == "blacklist" then
    return not pass
  end
  return pass
end

-- The belt next to a loader the source reads with it (the one in front of a filling loader, behind a draining one):
-- its unit, when it is the only one and nothing but the loader has it watched (rec[22]).
local function ldr_neighbour(b, rec, kind)
  local list = kind == M.KIND_FILL and rec[7] or rec[8]
  if type(list) ~= "table" or #list ~= 1 then
    return nil
  end
  local u = list[1]
  local nr = b.belts[u]
  if not (nr and nr[22] and nr[1].valid) then
    return nil
  end
  local t = nr[14]
  if t ~= "transport-belt" and t ~= "underground-belt" then
    return nil
  end
  -- (the next belt fed by the loader alone / feeding the loader alone)
  local other = kind == M.KIND_FILL and nr[8] or nr[7]
  if type(other) == "table" and #other ~= 1 then
    return nil
  end
  return u
end

-- (sched_noread + hello `spl`, belt-predict P4 client half; additive to the drills' and chains') A client that runs the
-- loaders itself (its --belt-verify-loader with --belt-verify-predict) gets no read of a scheduled loader's lanes and the
-- belt next to it at a check that hits: the check still runs here, and its sv (sent for every such check, `hit` + 8 =
-- unread) carries what the client needs to check its own and take the game's ids: a fill's `lane count` the puts a lane
-- since the check before, `new uid` lane 1's newest item and `front pos` lane 2's, `its pos` where the newest is; a drain's
-- `lane count` the items taken (of those there at the check before) and `new uid` the newest of them. Read as before (the
-- client told by the lanes' `sl`): a miss (the source's fallback: reads till it is LDR_NR_STEADY hits on again), the
-- first LDR_NR_STEADY hits after (re)arming, a loader whose belt in front runs at another speed (a turbo row ending in
-- a blue loader went at blue's speed: not understood), a loader or belt next to it that an actor (inserter, drill) uses,
-- and with the client not saying `spl` (live or a rejoin: the join's lanes come whole). Counts sld_nr (unread),
-- sld_nr_<why read>.
local LDR_NR_STEADY = 2
local SV_UNREAD = 8

local function ldr_noread_on()
  local c = storage.f3d.client
  return O.sched_noread == true and c ~= nil and c.sp == true and c.spl == true and ldr_on() and sending()
end
M.ldr_noread_on = ldr_noread_on

-- Whether this check's reads are left out (the check a hit), counted by why not.
function W.ldr_noread_ok(ctx, b_k, e, now)
  if not ldr_noread_on() then
    return false
  end
  if (e.nrh or 0) < LDR_NR_STEADY then
    count("sld_nr_steady")
    return false
  end
  if e.k == M.KIND_FILL and e.nv and e.nv ~= e.v then
    count("sld_nr_speed")
    return false
  end
  local users = mnr_users(b_k, now)
  if (users[e.u] or 0) > 0 or (e.nb and (users[e.nb] or 0) > 0) then
    count("sld_nr_shared")
    return false
  end
  return true
end

local function ldr_noread_ok(b, e, now)
  return W.ldr_noread_ok(b, b, e, now)
end

local function ldr_map(b, e, on_)
  b.srcln = b.srcln or {}
  for _, u in ipairs({ e.u, e.nb }) do
    if u then
      if on_ then
        b.srcln[u] = e.sid
      elseif b.srcln[u] == e.sid then
        b.srcln[u] = nil
      end
    end
  end
end

local function ldr_drop(b, e, p)
  ldr_map(b, e, false)
  drop_src(b, e, p)
end

-- (Re)arms a loader as a source (a loaded belt record of a loader, rec[22]: nothing but the schedule watches it).
function M.arm_loader(b, unit, rec)
  if not ldr_on() or not arms("l") then
    return
  end
  rec = rec or b.belts[unit]
  local ent = rec and rec[1]
  local kind
  if rec and rec[22] and ent and ent.valid and H.LOADERS[rec[14]] then
    local ok, lt = pcall(function() return ent.loader_type end)
    kind = ok and (lt == "output" and M.KIND_FILL or lt == "input" and M.KIND_DRAIN) or nil
  end
  -- (the other kind's source after a flip, or one whose loader has no belt to read with it any more: dropped, said
  -- gone, at its check on the next tick, which has the update's payload)
  local nb = kind and ldr_neighbour(b, rec, kind)
  local now = game.tick
  if is_world() then
    local ck = b.sched_ck or W.client_key(storage.f3d)
    if not ck then
      return
    end
    b.sched_ck = ck
    local w = W.world_of(b.si or world.surface().index, true)
    for _, k in ipairs({ M.KIND_FILL, M.KIND_DRAIN }) do
      local old = w.src[sid_of(unit, k)]
      if old and (k ~= kind or not nb) then
        old.dead = true
        due_at(w, old, now + 1)
      end
    end
    if not nb then
      return
    end
    local sid = sid_of(unit, kind)
    local e = w.src[sid]
    local arm_it = false
    if not e then
      e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0, mc = 0,
        pb = POLL_BACK0, clients = {} }
      w.src[sid] = e
      w.srcl[#w.srcl + 1] = sid
      arm_it = true
    elseif e.dead or e.nb ~= nb or e.pol then
      if e.arm_tick ~= now or not e.clients[ck] then
        arm_it = true
      end
    end
    if not e.clients[ck] then
      e.clients[ck] = { ss_due = true, ss_sent = false, seq = 0, rep = 0 }
    end
    if arm_it then
      e.arm_tick = now
      ldr_map(w, e, false)
      e.dead = nil
      e.nb = nb
      ldr_map(w, e, true)
      set_drop(w, e, unit)
      e.ln, e.lp = unit * LANE_KEYS + 1, kind == M.KIND_FILL and 120 or 0
      e.m, e.pol, e.sk, e.pre = true, nil, nil, nil
      e.nrh = 0
      w.src_ldr = true
      due_at(w, e, now + 1)
      count("sched_arms")
      count("sld_arms")
    end
    return
  end
  state_of(b)
  for _, k in ipairs({ M.KIND_FILL, M.KIND_DRAIN }) do
    local old = b.src[sid_of(unit, k)]
    if old and (k ~= kind or not nb) then
      old.dead = true
      due_at(b, old, now + 1)
    end
  end
  if not nb then
    return
  end
  local sid = sid_of(unit, kind)
  local e = b.src[sid]
  if not e then
    e = { sid = sid, u = unit, k = kind, seq = 0, s = M.OFF, kk = 0, ev = 0, rep = 0, lr = 0, bo = BACKOFF0, mc = 0,
      pb = POLL_BACK0 }
    b.src[sid] = e
    b.srcl[#b.srcl + 1] = sid
  end
  ldr_map(b, e, false)
  e.dead = nil
  e.nb = nb
  ldr_map(b, e, true)
  set_drop(b, e, unit)
  e.ln, e.lp = unit * LANE_KEYS + 1, kind == M.KIND_FILL and 120 or 0
  e.m, e.pol, e.sk, e.pre = true, nil, nil, nil
  e.nrh = 0
  b.src_ldr = true
  due_at(b, e, now + 1)
  count("sched_arms")
  count("sld_arms")
end

-- Whether the watch leaves this belt (a scheduled loader or the belt next to it) to the loader's checks.
function M.loader_skip(b, unit, rec)
  if not (rec and rec[22] and ldr_on()) or not retires("l") then
    return false
  end
  if is_world() then
    local w = W.world_of(b.si, false)
    if not w or w.shed then
      return false
    end
    local sid = w.srcln and w.srcln[unit]
    local e = sid and w.src[sid]
    local ck = b.sched_ck or W.client_key(storage.f3d)
    return e ~= nil and ck ~= nil and e.clients[ck] ~= nil and e.s == M.RUNNING and not e.m and not e.pol
  end
  local sid = b.srcln and b.srcln[unit]
  local e = sid and b.src and b.src[sid]
  return e ~= nil and e.s == M.RUNNING and not e.m and not e.pol and not b.shed
end

-- The client told: the loader's lanes and the belt next to it read in full (sl, cause "loader"), as a drill's put check
-- reads its belt. (Not the watch's own lane check: between two checks a packed lane can show the same count, front and
-- back with every item new, and the watch would send nothing.)
local function ldr_tell(b, e, p)
  local units = 0
  -- (Observing, sched_plain_reads: nothing, the watch reads the loader's lanes every update as before.)
  if not retires("l") then
    return units
  end
  for _, u in ipairs({ e.u, e.nb or false }) do
    local rec = u and b.belts[u]
    if rec and rec[1].valid then
      local lines = H.lines_of(rec[1], u)
      for i = 1, #lines do
        units = units + H.read_lane(b, rec[1], u, i, lines, false, p, nil, nil, nil, nil, "loader")
      end
      rec[9] = game.tick
    end
  end
  return units
end

-- Puts up to tick t from the reference (A0 on tick T0, speed v): floor((A0 + v (t - T0)) / 64).
local function ldr_puts(e, t)
  return floor((e.a0 + e.v * (t - e.t0r)) / LDR_PACK)
end

-- The ss parameters from the reference (A0 read on T0): rq = v * 2^18, p0q = (A0 + 1) * 2^18, t0 = T0 - 1, p0q
-- brought under 2^24 by moving t0 on.
local function ldr_params(e)
  local q = SCALE / LDR_PACK
  e.rq = e.v * q
  local p0q, t0 = (e.a0 + 1) * q, e.t0r - 1
  while p0q > SCALE do
    p0q = p0q - e.rq
    t0 = t0 + 1
  end
  e.p0q, e.t0 = p0q, t0
end

local function ldr_to_polling(b, e, now, state, why)
  e.pol, e.m, e.pre, e.sk = true, nil, nil, nil
  e.seq = e.seq + 1
  e.s = state == M.RUNNING and M.OFF or state
  W.ss_due(b, e)
  e.mc = 0
  count("sld_polled")
  count("sld_polled_" .. (why or "misses"))
  if O.sched_blocked_sleep and e.s == M.BLOCKED then
    W.enter_blocked_sleep(b, e, now, e.pb)
  else
    due_at(b, e, now + e.pb)
  end
  e.pb = math.min(POLL_BACK_MAX, e.pb * 2)
end

local function ldr_miss(b, e, p, now, why, state, rec)
  count("sld_miss")
  count("sld_miss_" .. why)
  e.mc = (e.mc or 0) + 1
  e.seq = e.seq + 1
  local st = state
  e.s = st
  W.sv(b, e, p, rec, 2)
  if H.cert then
    local miss_one = function(bk)
      if e.u then
        H.cert.on_sched_miss(bk, e.u)
      end
      if e.nb then
        H.cert.on_sched_miss(bk, e.nb)
      end
    end
    if b.world then
      for _, ck in ipairs(W.sorted_keys(e.clients)) do
        local cs = W.client_state(ck)
        if W.is_active(cs, b.si) then
          W.serve_raw(cs, function()
            miss_one(cs.bs)
          end)
        end
      end
    else
      miss_one(b)
    end
  end
  if st ~= M.RUNNING or e.mc >= LDR_MISS_MAX then
    ldr_to_polling(b, e, now, st, st ~= M.RUNNING and why or "misses")
    return
  end
  e.m, e.pre = true, nil
  e.s = M.RUNNING
  due_at(b, e, now + 1)
end

local function ldr_hit(e, p, rec)
  count("sld_hit")
  e.mc = 0
  e.pb = POLL_BACK0
  e.ev = e.ev + 1
  local vmax = tonumber(O.sched_verify_max) or 16
  local q = e.ev
  while q > 1 and q % 2 == 0 do
    q = q / 2
  end
  -- (an sv names an item: a check that saw none sends nothing)
  if e.ev <= vmax and q == 1 and (rec[5] or 0) > 0 then
    send_sv(e, p, rec)
  end
end

function W.ldr_tell_all(ctx, e, p)
  if not ctx.world then
    return ldr_tell(ctx, e, p)
  end
  local units = 0
  for _, ck in ipairs(W.sorted_keys(e.clients)) do
    local st = W.client_state(ck)
    if W.is_active(st, ctx.si) then
      units = units + W.serve_raw(st, function()
        local p_k = H.ensure_payload(st, st.bs)
        return ldr_tell(st.bs, e, p_k)
      end)
    end
  end
  return units
end

-- A fill's lanes: per lane the loader's items and the next belt's. Returns {i -> {loader items, next items}} or nil.
local function ldr_read(b, e, both)
  local rec = b.world and W.belt(b, e, e.u) or b.belts[e.u]
  if not (rec and rec[1].valid) then
    return nil
  end
  local lines = H.lines_of(rec[1], e.u)
  local nlines = nil
  local nrec = both and e.nb and (b.world and W.belt(b, e, e.nb) or b.belts[e.nb]) or nil
  if nrec and nrec[1].valid then
    nlines = H.lines_of(nrec[1], e.nb)
  end
  local out = {}
  for i = 1, 2 do
    if not lines[i] then
      return nil
    end
    local f = H.fns and H.fns(lines, i)
    local nf = nlines and nlines[i] and H.fns and H.fns(nlines, i)
    out[i] = { ldr_items(lines[i], f, e.u * LANE_KEYS + i), nlines and nlines[i] and ldr_items(nlines[i], nf, e.nb * LANE_KEYS + i) or {} }
    if H.mark then
      H.mark(e.u * LANE_KEYS + i, "loader", #out[i][1])
      if nlines and nlines[i] then H.mark(e.nb * LANE_KEYS + i, "loader_next", #out[i][2]) end
    end
  end
  return out, lines
end

-- The newest (highest id) item of a list and the count of ids above `ux`; the highest id; a name other than `itn`.
local function ldr_new(list, ux, itn)
  local top, tp, n, other = 0, -1, 0, nil
  for _, it in ipairs(list) do
    if it[1] > (ux or 0) then
      n = n + 1
      if itn and it[3] ~= itn then
        other = it[3]
      end
    end
    if it[1] > top then
      top, tp = it[1], it[2]
    end
  end
  return n, top, tp, other
end

-- A filling loader: seek (two reads a tick apart: v from an item that moved, A0 from the newest), then a check every
-- e.N ticks.
local function check_fill(b, e, p, now, period)
  local rec = b.world and W.belt(b, e, e.u) or b.belts[e.u]
  local ent = rec and rec[1]
  local units = 1
  local r = ldr_read(b, e, not e.m)
  if not r then
    ldr_drop(b, e, p)
    return units
  end
  if e.m then
    count("sld_seek_reads")
    units = units + 2
    local pre = e.pre
    local cur = { {}, {} }
    for i = 1, 2 do
      for _, it in ipairs(r[i][1]) do
        cur[i][it[1]] = it[2]
      end
    end
    e.pre = cur
    e.sk = e.sk or now
    if pre and e.pret == now - 1 then
      -- v: an item on both reads moved by it; the newest's place gives A0.
      local v = nil
      for i = 1, 2 do
        for u, pos in pairs(cur[i]) do
          local was = pre[i][u]
          if was and was > pos and (v == nil or was - pos < v) then
            v = was - pos
          end
        end
      end
      local n1, top1, tp1 = ldr_new(r[1][1], 0)
      local n2, top2, tp2 = ldr_new(r[2][1], 0)
      local len = floor(H.line_len(H.lines_of(ent, e.u), 1) * 256 + 0.5)
      local topp = len - LDR_TOP_GAP
      if v and v > 0 and v < LDR_PACK and tp1 > topp - LDR_PACK and tp1 <= topp and tp1 == tp2 then
        e.m, e.sk, e.pre, e.pret = nil, nil, nil, nil
        e.v, e.top = v, topp
        e.a0, e.t0r = topp - tp1, now
        e.kk = 0
        e.lc = now
        e.ux1, e.ux2 = top1, top2
        local it = nil
        for _, x in ipairs(r[1][1]) do
          if x[1] == top1 then
            it = x[3]
          end
        end
        local fresh = e.s ~= M.RUNNING or e.seq == 0 or e.itn ~= it
        e.itn, e.st = it, 1
        e.s = M.RUNNING
        ldr_params(e)
        e.ev, e.lr = 0, 0
        e.seq = e.seq + 1
        W.ss_due(b, e)
        -- (an item put at 57 or more is on the loader's lane at v, then on the next belt's at that belt's speed, the
        -- faster of the two: a yellow loader onto a turbo belt goes off it in 8 ticks)
        local nr = b.world and W.belt(b, e, e.nb) or b.belts[e.nb]
        local nlen, nv = 256, v
        if nr and nr[1].valid then
          local nl = H.lines_of(nr[1], e.nb)
          nlen = floor(H.line_len(nl, 1) * 256 + 0.5)
          nv = math.max(v, nl.v or v)
        end
        e.nv = nv
        e.N = math.max(2, floor((LDR_PACK - LDR_TOP_GAP + 1) / v) + floor(nlen / nv) - 1)
        if fresh then
          count("sld_found")
        end
        due_at(b, e, now + e.N)
        return units
      end
    end
    e.pret = now
    if now - e.sk >= LDR_SEEK_TICKS then
      -- Not putting: empty, blocked or off.
      e.sk = nil
      local why, st = "lost", M.OFF
      if ldr_container_count(ent) == 0 then
        why, st = "empty", M.STARVED
      elseif next(cur[1]) or next(cur[2]) then
        why, st = "blocked", M.BLOCKED
      end
      ldr_to_polling(b, e, now, st, why)
      return units
    end
    due_at(b, e, now + 1)
    return units
  end
  -- A check: every put since the last check counted by its new id, the newest where predicted, the item the one sent.
  count("sld_checks")
  count("sched_checks")
  units = units + 4
  local k0, k1 = ldr_puts(e, e.lc), ldr_puts(e, now)
  local want = k1 - k0
  local a_now = e.a0 + e.v * (now - e.t0r) - LDR_PACK * k1
  local want_pos = e.top - a_now
  local dt = now - e.lc
  e.lc = now
  local miss, why = false, nil
  local got = {}
  local tops = {}
  for i = 1, 2 do
    local ux = i == 1 and e.ux1 or e.ux2
    local n_l, top_l, tp_l, oth_l = ldr_new(r[i][1], ux, e.itn)
    local n_n, top_n, _, oth_n = ldr_new(r[i][2], ux, e.itn)
    got[i] = n_l + n_n
    tops[i] = math.max(top_l, top_n, ux or 0)
    if got[i] ~= want then
      miss = true
      why = why or (got[i] < want and "late" or "early")
    elseif want > 0 and tp_l ~= want_pos then
      miss = true
      why = why or "place"
    end
    if oth_l or oth_n then
      miss = true
      why = "item"
    end
  end
  e.ux1, e.ux2 = tops[1], tops[2]
  local front = r[1][1][1] and r[1][1][1][2] or -1
  local rec2 = { now, miss and 0 or 1, #r[1][1], front, tops[1], want_pos }
  if b.world then
    if not miss then
      e.kk = e.kk + want
      local prev_nrh = e.nrh or 0
      count("sld_hit")
      e.mc = 0
      e.pb = POLL_BACK0
      e.ev = e.ev + 1
      local vmax = tonumber(O.sched_verify_max) or 16
      local q = e.ev
      while q > 1 and q % 2 == 0 do
        q = q / 2
      end
      local rec_nr = { now, 1 + SV_UNREAD, want, tops[2], tops[1], want_pos }
      for _, ck in ipairs(W.sorted_keys(e.clients)) do
        local st_c = W.client_state(ck)
        if W.is_active(st_c, b.si) then
          units = units + W.serve_raw(st_c, function()
            local b_k = st_c.bs
            local p_k = H.ensure_payload(st_c, b_k)
            e.nrh = prev_nrh
            if W.ldr_noread_ok(b, b_k, e, now) then
              count("sld_nr")
              if sending() then
                send_sv(e, p_k, rec_nr)
                e.clients[ck].seq = e.seq
              end
              return 0
            end
            local u = ldr_tell(b_k, e, p_k)
            if e.ev <= vmax and q == 1 and (rec2[5] or 0) > 0 and sending() then
              send_sv(e, p_k, rec2)
              e.clients[ck].seq = e.seq
            end
            return u
          end)
        end
      end
      e.nrh = prev_nrh + 1
      due_at(b, e, now + e.N)
      return units
    end
    units = units + W.ldr_tell_all(b, e, p)
    e.nrh = 0
  else
    -- (sched_noread + `spl`: a hit told by its sv alone, the puts a lane and both lanes' newest.)
    if not miss and ldr_noread_ok(b, e, now) then
      e.kk = e.kk + want
      e.nrh = (e.nrh or 0) + 1
      count("sld_hit")
      count("sld_nr")
      e.mc = 0
      e.pb = POLL_BACK0
      e.ev = e.ev + 1
      send_sv(e, p, { now, 1 + SV_UNREAD, want, tops[2], tops[1], want_pos })
      due_at(b, e, now + e.N)
      return units
    end
    units = units + ldr_tell(b, e, p)
    if not miss then
      e.kk = e.kk + want
      e.nrh = (e.nrh or 0) + 1
      ldr_hit(e, p, rec2)
      due_at(b, e, now + e.N)
      return units
    end
    e.nrh = 0
  end
  -- The cause: no put at all and the chest empty, the lane not moving (backed up), the filter's or chest's item
  -- changed; else lost (put elsewhere, other items on the lanes, a stall in between).
  local st = M.RUNNING
  if why == "late" and got[1] == 0 and got[2] == 0 then
    if ldr_container_count(ent) == 0 then
      why, st = "empty", M.STARVED
    elseif #r[1][1] > 0 or #r[2][1] > 0 then
      why, st = "blocked", M.BLOCKED
    end
  elseif why ~= "item" then
    why = why == "place" and "lost" or why
  end
  ldr_miss(b, e, p, now, why, st, rec2)
  return units
end

-- A draining loader: every item on its lanes at the last check gone by this one.
local function check_drain(b, e, p, now, period)
  local rec = b.world and W.belt(b, e, e.u) or b.belts[e.u]
  local ent = rec and rec[1]
  local r = ldr_read(b, e, false)
  local units = 3
  if not r then
    ldr_drop(b, e, p)
    return 1
  end
  local cur = { {}, {} }
  for i = 1, 2 do
    for _, it in ipairs(r[i][1]) do
      cur[i][it[1]] = it
    end
  end
  if e.m then
    count("sld_seek_reads")
    local lines = H.lines_of(ent, e.u)
    local v = lines.v or 8
    local len = floor(H.line_len(lines, 1) * 256 + 0.5)
    e.N = math.max(2, ceil(len / math.max(1, v)) + 2)
    e.v = v
    e.m, e.sk = nil, nil
    e.pre, e.lc = cur, now
    e.kk, e.ev, e.lr = 0, 0, 0
    local fresh = e.s ~= M.RUNNING or e.seq == 0
    e.s = M.RUNNING
    e.rq, e.p0q, e.t0 = v * (SCALE / LDR_PACK), 0, now - 2
    e.seq = e.seq + 1
    W.ss_due(b, e)
    if fresh then
      count("sld_found")
    end
    due_at(b, e, now + e.N)
    return units
  end
  count("sld_checks")
  count("sched_checks")
  local pre = e.pre or { {}, {} }
  local stuck, stuck_name, taken, tu, tp = nil, nil, 0, 0, -1
  for i = 1, 2 do
    for u, it in pairs(pre[i]) do
      if cur[i][u] then
        if not stuck or u < stuck then
          stuck, stuck_name = u, it[3]
        end
      else
        taken = taken + 1
        if u > tu then
          tu, tp = u, it[2]
        end
      end
    end
  end
  local dt = now - (e.lc or now)
  e.pre, e.lc = cur, now
  local front = r[1][1][1] and r[1][1][1][2] or -1
  -- (sv: the newest item taken since the last check and where it was then; a miss names the one standing)
  local rec2 = { now, stuck and 0 or 1, #r[1][1], front, stuck or tu, stuck and -1 or tp }
  if b.world then
    if not stuck then
      e.kk = e.kk + taken
      local prev_nrh = e.nrh or 0
      count("sld_takes", taken)
      count("sld_hit")
      e.mc = 0
      e.pb = POLL_BACK0
      e.ev = e.ev + 1
      local vmax = tonumber(O.sched_verify_max) or 16
      local q = e.ev
      while q > 1 and q % 2 == 0 do
        q = q / 2
      end
      local rec_nr = tu > 0 and { now, 1 + SV_UNREAD, taken, front, tu, tp } or nil
      for _, ck in ipairs(W.sorted_keys(e.clients)) do
        local st_c = W.client_state(ck)
        if W.is_active(st_c, b.si) then
          units = units + W.serve_raw(st_c, function()
            local b_k = st_c.bs
            local p_k = H.ensure_payload(st_c, b_k)
            e.nrh = prev_nrh
            if W.ldr_noread_ok(b, b_k, e, now) then
              count("sld_nr")
              if rec_nr and sending() then
                send_sv(e, p_k, rec_nr)
                e.clients[ck].seq = e.seq
              end
              return 0
            end
            local u = ldr_tell(b_k, e, p_k)
            if e.ev <= vmax and q == 1 and (rec2[5] or 0) > 0 and sending() then
              send_sv(e, p_k, rec2)
              e.clients[ck].seq = e.seq
            end
            return u
          end)
        end
      end
      e.nrh = prev_nrh + 1
      due_at(b, e, now + e.N)
      return units
    end
    units = units + W.ldr_tell_all(b, e, p)
    e.nrh = 0
  else
    if not stuck and ldr_noread_ok(b, e, now) then
      e.kk = e.kk + taken
      e.nrh = (e.nrh or 0) + 1
      count("sld_takes", taken)
      count("sld_hit")
      count("sld_nr")
      e.mc = 0
      e.pb = POLL_BACK0
      e.ev = e.ev + 1
      if tu > 0 then
        send_sv(e, p, { now, 1 + SV_UNREAD, taken, front, tu, tp })
      end
      due_at(b, e, now + e.N)
      return units
    end
    units = units + ldr_tell(b, e, p)
    if stuck then
      e.nrh = 0
    else
      e.nrh = (e.nrh or 0) + 1
    end
    if not stuck then
      e.kk = e.kk + taken
      count("sld_takes", taken)
      ldr_hit(e, p, rec2)
      due_at(b, e, now + e.N)
      return units
    end
  end
  local why = ldr_passes(ent, stuck_name) and "full" or "filter"
  ldr_miss(b, e, p, now, why, M.BLOCKED, rec2)
  return units
end

local function check_ldr(b, e, p, now, period)
  local rec = b.world and W.loader_rec(b, e) or b.belts[e.u]
  if e.dead or not (rec and rec[1].valid and rec[22]) then
    ldr_drop(b, e, p)
    return 1
  end
  -- Handed back to the watch: armed again (from the record: a flip, a new neighbour).
  if e.pol then
    W.untrack_blocked(b, e)
    if b.world then
      local pick
      for _, ck in ipairs(W.sorted_keys(e.clients)) do
        local st = W.client_state(ck)
        if W.is_active(st, b.si) and st.bs.belts[e.u] then
          if not e.nb or st.bs.belts[e.nb] then
            pick = st
            break
          elseif not pick then
            pick = st
          end
        end
      end
      if pick then
        W.serve_raw(pick, function()
          e.arm_tick = nil
          M.arm_loader(pick.bs, e.u, pick.bs.belts[e.u])
        end)
      end
    else
      M.arm_loader(b, e.u, rec)
    end
    e.pol = nil  -- (after: arm_loader arms one that is there already only when it was handed back)
    return 1
  end
  if e.k == M.KIND_FILL then
    return check_fill(b, e, p, now, period)
  end
  return check_drain(b, e, p, now, period)
end
M.check_ldr = check_ldr

-- `/f3d-bs sched` third line: the loaders.
function M.report_loader(b)
  local nk = { [2] = 0, [3] = 0 }
  local run, pol = 0, 0
  local src = is_world() and ((W.world_of((b and b.si) or (world.surface() and world.surface().index), false) or {}).src or {})
    or (b and b.src or {})
  for _, e in pairs(src) do
    if is_ldr(e) then
      nk[e.k] = nk[e.k] + 1
      if e.pol then
        pol = pol + 1
      elseif e.s == M.RUNNING and not e.m then
        run = run + 1
      end
    end
  end
  local c = BS.counts
  local hit, miss = c.sld_hit or 0, c.sld_miss or 0
  local why = {}
  for _, k in ipairs({ "late", "early", "item", "empty", "blocked", "full", "filter", "lost" }) do
    why[#why + 1] = k .. "=" .. (c["sld_miss_" .. k] or 0)
  end
  local n = hit + miss
  return string.format("[Zenith] bs sched_loader %d: sched_loader=%s fills=%d drains=%d scheduled=%d polled=%d hit=%d miss=%d (%s) (%.1f%% hit) "
    .. "checks=%d seek_reads=%d takes=%d found=%d watch_skipped=%d backoffs=%d (empty=%d blocked=%d full=%d filter=%d misses=%d lost=%d)"
    .. " noread (loaders) in force %s: unread checks=%d, read because steady=%d speed=%d shared=%d",
    game.tick, tostring(ldr_on()), nk[2], nk[3], run, pol, hit, miss, table.concat(why, " "), n > 0 and 100 * hit / n or 0,
    c.sld_checks or 0, c.sld_seek_reads or 0, c.sld_takes or 0, c.sld_found or 0, c.sched_loader_watch_skipped or 0,
    c.sld_polled or 0, c.sld_polled_empty or 0, c.sld_polled_blocked or 0, c.sld_polled_full or 0, c.sld_polled_filter or 0,
    c.sld_polled_misses or 0, c.sld_polled_lost or 0, tostring(ldr_noread_on()), c.sld_nr or 0, c.sld_nr_steady or 0,
    c.sld_nr_speed or 0, c.sld_nr_shared or 0)
end

-- (M.tick) sched_loader switched on: the loaded loaders armed, 256 a tick from a list made once; switched off: their
-- sources dropped, said gone.
local function ldr_tick(b, p)
  local units = 0
  if ldr_on() and arms("l") then
    if not b.srcld_list and not b.srcld_done then
      local list = {}
      for u, rec in pairs(b.belts or {}) do
        if rec[22] and H.LOADERS[rec[14]] then
          list[#list + 1] = u
        end
      end
      table.sort(list)
      b.srcld_list, b.srcld_i = list, 1
    end
    local list = b.srcld_list
    if list then
      local i = b.srcld_i or 1
      local stop = math.min(#list, i + 255)
      for j = i, stop do
        local u = list[j]
        if not b.src[sid_of(u, M.KIND_FILL)] and not b.src[sid_of(u, M.KIND_DRAIN)] and b.belts[u] then
          M.arm_loader(b, u, b.belts[u])
          units = units + 1
        end
      end
      if stop >= #list then
        b.srcld_list, b.srcld_i, b.srcld_done = nil, nil, true
      else
        b.srcld_i = stop + 1
      end
    end
  elseif b.src_ldr or b.srcld_done or b.srcld_list then
    for _, sid in ipairs(b.srcl) do
      local e = b.src[sid]
      if e and is_ldr(e) then
        ldr_drop(b, e, p)
      end
    end
    b.src_ldr, b.srcld_done, b.srcld_list, b.srcld_i, b.srcln = nil, nil, nil, nil, nil
  end
  return units
end

-- (belt_sim_read.load_belt) A belt (re)loaded: a loader's source (re)armed while sched_loader is on.
function M.loader_seen(b, unit, rec)
  local has_sched = is_world() and (W.world_of(b.si, false) ~= nil) or (b.src ~= nil)
  if not (ldr_on() and has_sched) then
    return
  end
  if H.LOADERS[rec[14]] then
    M.arm_loader(b, unit, rec)
    return
  end
  -- (the belt next to one, loaded after it or again: the loaders it feeds or is fed by armed again, their neighbour
  -- worked out again)
  for _, list in ipairs({ rec[7], rec[8] }) do
    if type(list) == "table" then
      for _, u in ipairs(list) do
        local lr = b.belts[u]
        if lr and lr[22] and H.LOADERS[lr[14]] then
          M.arm_loader(b, u, lr)
        end
      end
    end
  end
end

function M.belt_added(b, unit, rec)
  if not (drop_geom034() and b and unit and rec) then
    return
  end
  local ctx = is_world() and W.world_of(b.si, false) or b
  local list = ctx and ctx.srcb and ctx.srcb[unit]
  if not list then
    return
  end
  for _, sid in ipairs(W.sorted_keys(list)) do
    local e = ctx.src and ctx.src[sid]
    if e and (e.k == M.KIND_DRILL or e.k == M.KIND_BONUS) and not e.spec_fb and (not e.ln or not e.lp) then
      local a = b.actors and b.actors[e.u]
      local ent = a and a[1]
      if ent and ent.valid then
        local ok_s = W.resolve_drop_spec(ctx, e, ent, rec, true)
        if ok_s and e.ux == nil then
          local lines, i0, i1 = drop_lines(ctx, e)
          if lines then
            W.seed_ux(ctx, e, lines, i0, i1)
          end
        end
      end
    end
  end
end

-- (sched_shed, on; off: as before) Under load the schedule stands down instead of thrashing. Measured with 8 players
-- (the governor at the top of its ladder, 40 UPS): the drills' hits fell from 87% to 46%, every miss measured its source
-- again, and the bridge spent 5-16% more time than with the schedule off. While the governor's pressure
-- (storage.f3d_gov.p, the same on every peer) is at sched_shed_p (12 of 16) or more, a client's sources are parked: no
-- check, nothing measured again, every one said off (ss) and left to today's polling (M.has, mach_has, loader_skip and
-- unwatched say no), the belts' own reads as they are. Once the pressure has been at half that or less for SHED_CALM
-- ticks they come back SHED_REARM a tick: a drill measured again, a chain or loader looked at as one handed back to
-- polling is. b.shed (the tick it began), b.shed_low, b.shed_r (the cursor): per client, storage, on_tick only.
local SHED_CALM, SHED_REARM = 600, 8

local function shed_start(b, now)
  b.shed, b.shed_low, b.shed_r = now, nil, nil
  b.srq, b.srqc, b.srq_t = {}, {}, now + 1
  b.sched_blocked_belt = nil
  for _, sid in ipairs(b.srcl) do
    local e = b.src[sid]
    if e then
      e.due = nil
      e.m, e.sk, e.hold, e.ph, e.pre = nil, nil, nil, nil, nil
      e.bsleep, e.bsleep_belt = nil, nil
      if not e.pk then
        e.seq = e.seq + 1
        e.s = M.OFF
        W.ss_due(b, e)
      end
      e.pk = true
    end
  end
  if b.world then
    W.clear_poll_world(b)
  else
    b.poll_alist = nil
  end
  count("sched_sheds")
end

local function shed_resume(b, now)
  local list = b.srcl
  local stop = math.min(#list, b.shed_r + SHED_REARM - 1)
  local units = 0
  for j = b.shed_r, stop do
    local e = b.src[list[j]]
    if e and e.pk then
      e.pk = nil
      if is_mach(e) or is_ldr(e) then
        e.pol, e.pb = true, POLL_BACK0
        due_at(b, e, now + 1)
      else
        local a
        if b.world then
          a = W.actor(b, e)
        elseif b.actors then
          a = b.actors[e.u]
        end
        if not b.world or (a and a[1] and a[1].valid) then
          local ent = a and a[1]
          local ok, v = pcall(drill_progress, ent, e.k)
          local prog = ok and v or 0
          local arate = (sched034() and ent and ent.valid) and W.drill_rate(ent, e.k) or nil
          if arate ~= nil then
            e.spec_fb = nil
            W.init_analytical(b, e, ent, prog, now, arate)
          else
            e.lpr, e.lt = prog, now
            e.m = true
            e.hold, e.low_power = nil, nil
            due_at(b, e, now + MEASURE)
          end
        elseif next(e.clients) == nil then
          W.remove_src(b, e)
        else
          drop_src(b, e, nil)
        end
      end
      units = units + 1
    end
  end
  b.shed_r = stop < #list and stop + 1 or nil
  return units
end

-- (requeue.look) A source past due though not carried over to the next tick is in no queue: checked next tick.
local function look_lost(ctx, sid, now)
  local e = ctx.src[sid]
  if e and not e.pk and e.due and e.due <= now and e.car ~= now then
    due_at(ctx, e, now + 1)
    return true
  end
  return false
end

local function run_due_queue(ctx, p, now, period)
  local cap = options.sched_cap(O.sched_cap)
  local carry = ctx.srqc
  local done, units = 0, 0
  local new_carry = {}
  local max_age = -1
  local function run(sid, t)
    local e = ctx.src[sid]
    if not e or e.due ~= t then
      return
    end
    local age = now - t
    if age > max_age then
      max_age = age
    end
    if done >= cap then
      new_carry[#new_carry + 1] = sid
      new_carry[#new_carry + 1] = t
      e.car = now
      return
    end
    done = done + 1
    local ok, r = requeue.run(ctx, "source", sid, is_mach(e) and check_mach or is_ldr(e) and check_ldr or check, ctx, e, p, now, period)
    if ok then
      units = units + r
    else
      due_at(ctx, e, now + r)
      requeue.say()
    end
  end
  for x = 1, #carry, 2 do
    run(carry[x], carry[x + 1])
  end
  for t = ctx.srq_t, now do
    local q = ctx.srq[t]
    if q then
      ctx.srq[t] = nil
      for x = 1, #q do
        run(q[x], t)
      end
    end
  end
  ctx.srq_t = now + 1
  ctx.srqc = new_carry
  requeue.look(ctx, "src_li", ctx.srcl, look_lost, now)
  local c = BS.counts
  if max_age >= 0 then
    note_sched_max("age_sched_max", max_age)
  end
  if done > 0 then
    c.sched_ticks = (c.sched_ticks or 0) + 1
    if done > (c.sched_max_tick or 0) then
      c.sched_max_tick = done
    end
  end
  if #new_carry > 0 then
    c.sched_carry = (c.sched_carry or 0) + #new_carry / 2
  end
  return units
end

-- Every tick (belt_sim.tick, on_tick): the checks due, at most sched_cap a tick, the rest carried to the next in
-- order. Returns the units.
function M.tick(b, p, period)
  if not on() then
    M.clear_client(b)
    return 0
  end
  if not b.src and not arms("d") and not arms("m") and not arms("l") then
    return 0
  end
  state_of(b)
  local now = game.tick
  local units = 0
  -- (sched_shed: parked while the governor's pressure is high, back a few a tick once it has stayed low.)
  if O.sched_shed ~= false then
    local g = storage.f3d_gov
    local pr = g and g.p or 0
    local p_on = math.max(1, floor(tonumber(O.sched_shed_p) or 12))
    if not b.shed then
      if pr >= p_on or options.sched_solo_shed() then
        shed_start(b, now)
      end
    elseif pr <= floor(p_on / 2) and not options.sched_solo_shed() then
      b.shed_low = b.shed_low or now
      if now - b.shed_low >= SHED_CALM then
        b.shed, b.shed_low, b.shed_r = nil, nil, 1
        count("sched_shed_ends")
      end
    else
      b.shed_low = nil
    end
  elseif b.shed then
    b.shed, b.shed_low, b.shed_r = nil, nil, 1
  end
  if b.shed then
    count("sched_shed_ticks")
    return 0
  end
  if b.shed_r then
    units = units + shed_resume(b, now)
  end
  -- (sched_plain_reads: the kinds kept for this client follow its hello and sched_send. A kind no longer kept: its
  -- sources dropped (said gone); a kind kept again: armed again from the actors' and belts' lists.)
  local ag = (arms("d") and 1 or 0) + (arms("m") and 2 or 0) + (arms("l") and 4 or 0)
  if b.src_ag ~= ag then
    if b.src_ag ~= nil then
      for _, sid in ipairs(b.srcl) do
        local e = b.src[sid]
        if e and not arms(group_of(e)) then
          if is_ldr(e) then
            ldr_drop(b, e, p)
          else
            drop_src(b, e, p)
          end
        end
      end
      if ag % 2 == 1 and b.src_ag % 2 == 0 then
        b.src_bi = 1
      end
    end
    b.src_ag = ag
  end
  -- (sched_noread) No longer in force (switched off, the client stopped predicting or rejoined without `sp`): every
  -- drop belt of the sources read again at once, NOREAD_SWEEP a tick, in unit order (the same on every peer).
  local nr = noread_on()
  -- (P5: the chains' too: a client no longer predicting them (no `spm`) has every source's belt read again.)
  local mnr = mach_noread_on()
  if (b.src_nr and not nr) or (b.src_nrm and not mnr) then
    local q = {}
    for u in pairs(b.srcb) do
      q[#q + 1] = u
    end
    table.sort(q)
    b.src_rdq, b.src_rdi = q, 1
    nr_count("sched_nr_sweeps")
  end
  b.src_nr = nr or nil
  b.src_nrm = mnr or nil
  if b.src_rdq then
    local q, i = b.src_rdq, b.src_rdi or 1
    local stop = math.min(#q, i + NOREAD_SWEEP - 1)
    for j = i, stop do
      if b.belts[q[j]] then
        local u1, x1 = H.event_belt(b, q[j], p, 1)
        units = units + (u1 or 0) + (x1 or 0)
        nr_count("sched_nr_swept")
      end
    end
    if stop >= #q then
      b.src_rdq, b.src_rdi = nil, nil
    else
      b.src_rdi = stop + 1
    end
  end
  -- (Switched on with drills listed: armed a few hundred a tick from the actors' list.)
  local bi = b.src_bi
  if bi and b.actors then
    local list = b.alist
    local stop = math.min(#list, bi + 255)
    for j = bi, stop do
      local u = list[j]
      local a = b.actors[u]
      if a and a[4] and not b.src[sid_of(u, M.KIND_DRILL)] then
        M.arm(b, u, a)
        units = units + 1
      end
    end
    b.src_bi = stop < #list and stop + 1 or nil
  end
  -- (sched_mach switched on: the actors' inserters armed as machine chains a few hundred a tick; switched off: the
  -- chains dropped, said gone.)
  if mach_on() and arms("m") then
    if not b.srcm_done and not b.srcm_bi then
      b.srcm_bi = 1
    end
    local mi = b.srcm_bi
    if mi and b.actors then
      local list = b.alist
      local stop = math.min(#list, mi + 255)
      for j = mi, stop do
        local u = list[j]
        local a = b.actors[u]
        if a and not a[4] and not b.src[sid_of(u, M.KIND_PUT)] and not b.src[sid_of(u, M.KIND_TAKE)] then
          M.arm_mach(b, u, a)
          units = units + 1
        end
      end
      b.srcm_bi = stop < #list and stop + 1 or nil
      b.srcm_done = b.srcm_bi == nil or nil
    end
  elseif b.src_mach or b.srcm_done or b.srcm_bi then
    for _, sid in ipairs(b.srcl) do
      local e = b.src[sid]
      if e and is_mach(e) then
        drop_src(b, e, p)
      end
    end
    b.src_mach, b.srcm_done, b.srcm_bi = nil, nil, nil
  end
  -- (sched_loader: loaders armed, or dropped when it is switched off.)
  units = units + ldr_tick(b, p)
  -- (Research finished since: every source measured again, its rate or productivity may have changed.)
  local rn = storage.f3d_research_n or 0
  if b.src_rn ~= rn then
    if b.src_rn ~= nil then
      for _, sid in ipairs(b.srcl) do
        local e = b.src[sid]
        if e and is_ldr(e) then
          -- (A loader: nothing research changes.)
        elseif e and is_mach(e) then
          -- (A chain: measured again, then the next event sought.)
          local a = b.actors and b.actors[e.u]
          local mm = a and (a[15] == 1 and a[13] or e.mm)
          if mm and mm.valid and not e.m and not e.pol then
            mach_measure(b, e, now, mm)
          end
        elseif e and not e.m then
          if sched034() then
            W.on_research_drill(b, e, now)
          else
            W.untrack_blocked(b, e)
            e.lpr, e.lt = nil, now
            local a = b.actors and b.actors[e.u]
            local ok, v = pcall(drill_progress, a and a[1], e.k)
            e.lpr = ok and v or 0
            e.m = true
            due_at(b, e, now + MEASURE)
          end
        end
      end
      BS.counts.sched_research = (BS.counts.sched_research or 0) + 1
    end
    b.src_rn = rn
  end
  if not O.sched_blocked_sleep and b.sched_blocked_belt then
    W.wake_all_blocked(b, now)
  end
  units = units + run_due_queue(b, p, now, period)
  BS.counts.sched_units = (BS.counts.sched_units or 0) + units
  return units
end

-- Shared per-surface world schedule (sched_world): runs once per tick per surface, reads Factorio entities/lines once
-- per due source, and fans out read_put / acted / ldr_tell / ss / sv to subscribed clients in deterministic order.
function M.tick_world(surface, period)
  if not on() then
    M.clear_world()
    return 0
  end
  local si = surface.index
  local w = W.world_of(si, true)
  local now = game.tick
  if w.tick == now then
    return 0
  end
  w.tick = now
  local active_map = {}
  local first = H.first_state()
  if W.is_active(first, si) then
    local ck = W.client_key(first)
    if ck then
      first.bs.sched_ck = ck
      active_map[ck] = first
    end
  end
  for port, st in pairs(storage.f3d_extra or {}) do
    if W.is_active(st, si) then
      local ck = W.client_key(st) or port
      st.bs.sched_ck = ck
      active_map[ck] = st
    end
  end
  local active_cks = W.sorted_keys(active_map)
  local stale = {}
  for _, t in ipairs({ w.ag, w.actors_bi, w.mach_bi, w.ldr_i }) do
    for ck in pairs(t) do
      if not active_map[ck] then
        stale[ck] = true
      end
    end
  end
  for _, ck in ipairs(W.sorted_keys(stale)) do
    W.unsub_client(w, ck)
  end
  if #active_cks == 0 then
    return 0
  end
  if H.rate_period then
    local min_p
    for _, ck in ipairs(active_cks) do
      local p_k = H.serve_client(active_map[ck], H.rate_period)
      if p_k and (not min_p or p_k < min_p) then
        min_p = p_k
      end
    end
    if min_p then
      period = min_p
    end
  end
  local units = 0
  -- (sched_shed: global pressure parked once for the surface.)
  if O.sched_shed ~= false then
    local g = storage.f3d_gov
    local pr = g and g.p or 0
    local p_on = math.max(1, floor(tonumber(O.sched_shed_p) or 12))
    if not w.shed then
      if pr >= p_on or options.sched_solo_shed() then
        shed_start(w, now)
      end
    elseif pr <= floor(p_on / 2) and not options.sched_solo_shed() then
      w.shed_low = w.shed_low or now
      if now - w.shed_low >= SHED_CALM then
        w.shed, w.shed_low, w.shed_r = nil, nil, 1
        count("sched_shed_ends")
      end
    else
      w.shed_low = nil
    end
  elseif w.shed then
    w.shed, w.shed_low, w.shed_r = nil, nil, 1
  end
  if w.shed then
    count("sched_shed_ticks")
    return 0
  end
  if w.shed_r then
    units = units + shed_resume(w, now)
  end
  -- Sync per-client capabilities (ag) and noread sweeps.
  for _, ck in ipairs(active_cks) do
    local st = active_map[ck]
    units = units + W.serve_raw(st, function()
      local b_k = st.bs
      local u_k = 0
      local ag = (arms("d") and 1 or 0) + (arms("m") and 2 or 0) + (arms("l") and 4 or 0)
      if w.ag[ck] ~= ag then
        if w.ag[ck] ~= nil then
          for _, sid in ipairs(w.srcl) do
            local e = w.src[sid]
            if e and e.clients[ck] and not arms(group_of(e)) then
              e.clients[ck] = nil
              if next(e.clients) == nil then
                W.remove_src(w, e)
              end
            end
          end
          if ag % 2 == 1 and w.ag[ck] % 2 == 0 then
            w.actors_bi[ck] = 1
          end
          if floor(ag / 2) % 2 == 1 and floor(w.ag[ck] / 2) % 2 == 0 then
            w.mach_done[ck] = nil
            w.mach_bi[ck] = 1
          end
          if floor(ag / 4) % 2 == 1 and floor(w.ag[ck] / 4) % 2 == 0 then
            w.ldr_done[ck] = nil
            w.ldr_list[ck] = nil
            w.ldr_i[ck] = nil
          end
        else
          if ag % 2 == 1 then
            w.actors_bi[ck] = 1
          end
          if floor(ag / 2) % 2 == 1 then
            w.mach_bi[ck] = 1
          end
        end
        w.ag[ck] = ag
      end
      local nr = noread_on()
      local mnr = mach_noread_on()
      if (b_k.src_nr and not nr) or (b_k.src_nrm and not mnr) then
        local q = {}
        for u in pairs(w.srcb) do
          q[#q + 1] = u
        end
        table.sort(q)
        b_k.src_rdq, b_k.src_rdi = q, 1
        nr_count("sched_nr_sweeps")
      end
      b_k.src_nr = nr or nil
      b_k.src_nrm = mnr or nil
      if b_k.src_rdq then
        local q, i = b_k.src_rdq, b_k.src_rdi or 1
        local stop = math.min(#q, i + NOREAD_SWEEP - 1)
        local p_k = H.ensure_payload(st, b_k)
        for j = i, stop do
          if b_k.belts[q[j]] then
            local u1, x1 = H.event_belt(b_k, q[j], p_k, 1)
            u_k = u_k + (u1 or 0) + (x1 or 0)
            nr_count("sched_nr_swept")
          end
        end
        if stop >= #q then
          b_k.src_rdq, b_k.src_rdi = nil, nil
        else
          b_k.src_rdi = stop + 1
        end
      end
      return u_k
    end)
  end
  -- Arm drills from each subscribed client's actors list.
  for _, ck in ipairs(active_cks) do
    local bi = w.actors_bi[ck]
    if bi then
      local st = active_map[ck]
      units = units + W.serve_raw(st, function()
        local b_k = st.bs
        local list = b_k.alist
        local stop = math.min(#list, bi + 255)
        local u_k = 0
        if arms("d") then
          for j = bi, stop do
            local u = list[j]
            local a = b_k.actors and b_k.actors[u]
            local e = w.src[sid_of(u, M.KIND_DRILL)]
            if a and a[4] and not (e and e.clients[ck]) then
              M.arm(b_k, u, a)
              u_k = u_k + 1
            end
          end
        end
        w.actors_bi[ck] = stop < #list and stop + 1 or nil
        return u_k
      end)
    end
  end
  -- Arm or drop machine chains.
  if mach_on() then
    for _, ck in ipairs(active_cks) do
      local st = active_map[ck]
      units = units + W.serve_raw(st, function()
        local b_k = st.bs
        local u_k = 0
        if arms("m") then
          if not w.mach_done[ck] and not w.mach_bi[ck] then
            w.mach_bi[ck] = 1
          end
          local mi = w.mach_bi[ck]
          if mi then
            local list = b_k.alist
            local stop = math.min(#list, mi + 255)
            for j = mi, stop do
              local u = list[j]
              local a = b_k.actors and b_k.actors[u]
              local ep = w.src[sid_of(u, M.KIND_PUT)]
              local et = w.src[sid_of(u, M.KIND_TAKE)]
              if a and not a[4] and not (ep and ep.clients[ck]) and not (et and et.clients[ck]) then
                M.arm_mach(b_k, u, a)
                u_k = u_k + 1
              end
            end
            w.mach_bi[ck] = stop < #list and stop + 1 or nil
            w.mach_done[ck] = w.mach_bi[ck] == nil or nil
          end
        end
        return u_k
      end)
    end
  elseif w.src_mach or next(w.mach_done) or next(w.mach_bi) then
    for _, sid in ipairs(w.srcl) do
      local e = w.src[sid]
      if e and is_mach(e) then
        drop_src(w, e, nil)
      end
    end
    w.src_mach = nil
    w.mach_done, w.mach_bi = {}, {}
  end
  -- Arm or drop loaders.
  if ldr_on() then
    for _, ck in ipairs(active_cks) do
      local st = active_map[ck]
      units = units + W.serve_raw(st, function()
        local b_k = st.bs
        local u_k = 0
        if arms("l") then
          if not w.ldr_list[ck] and not w.ldr_done[ck] then
            local list = {}
            for u, rec in pairs(b_k.belts or {}) do
              if rec[22] and H.LOADERS[rec[14]] then
                list[#list + 1] = u
              end
            end
            table.sort(list)
            w.ldr_list[ck], w.ldr_i[ck] = list, 1
          end
          local list = w.ldr_list[ck]
          if list then
            local i = w.ldr_i[ck] or 1
            local stop = math.min(#list, i + 255)
            for j = i, stop do
              local u = list[j]
              local ef = w.src[sid_of(u, M.KIND_FILL)]
              local ed = w.src[sid_of(u, M.KIND_DRAIN)]
              if not (ef and ef.clients[ck]) and not (ed and ed.clients[ck]) and b_k.belts[u] then
                M.arm_loader(b_k, u, b_k.belts[u])
                u_k = u_k + 1
              end
            end
            if stop >= #list then
              w.ldr_list[ck], w.ldr_i[ck], w.ldr_done[ck] = nil, nil, true
            else
              w.ldr_i[ck] = stop + 1
            end
          end
        end
        return u_k
      end)
    end
  elseif w.src_ldr or next(w.ldr_done) or next(w.ldr_list) or next(w.ldr_i) then
    for _, sid in ipairs(w.srcl) do
      local e = w.src[sid]
      if e and is_ldr(e) then
        ldr_drop(w, e, nil)
      end
    end
    w.src_ldr = nil
    w.ldr_done, w.ldr_list, w.ldr_i, w.srcln = {}, {}, {}, {}
  end
  -- Research finished since: re-measure every source once.
  local rn = storage.f3d_research_n or 0
  if w.src_rn ~= rn then
    if w.src_rn ~= nil then
      for _, sid in ipairs(w.srcl) do
        local e = w.src[sid]
        if e and is_ldr(e) then
        elseif e and is_mach(e) then
          local a = W.actor(w, e)
          local mm = a and (a[15] == 1 and a[13] or e.mm)
          if mm and mm.valid and not e.m and not e.pol then
            mach_measure(w, e, now, mm)
          end
        elseif e and not e.m then
          if sched034() then
            W.on_research_drill(w, e, now)
          else
            W.untrack_blocked(w, e)
            local a = W.actor(w, e)
            if a and a[1] and a[1].valid then
              e.lpr, e.lt = nil, now
              local ok, v = pcall(drill_progress, a[1], e.k)
              e.lpr = ok and v or 0
              e.m = true
              due_at(w, e, now + MEASURE)
            end
          end
        end
      end
      BS.counts.sched_research = (BS.counts.sched_research or 0) + 1
    end
    w.src_rn = rn
  end
  if not O.sched_blocked_sleep and w.sched_blocked_belt then
    W.wake_all_blocked(w, now)
  end
  units = units + run_due_queue(w, nil, now, period)
  -- Compact w.srcl when sparse (not while shed_resume's cursor stands in it: sources would be passed over).
  local live = 0
  for _, sid in ipairs(w.srcl) do
    if w.src[sid] then
      live = live + 1
    end
  end
  if not w.shed_r and #w.srcl > 2 * live + 64 then
    local fresh = {}
    for _, sid in ipairs(w.srcl) do
      if w.src[sid] then
        fresh[#fresh + 1] = sid
      end
    end
    w.srcl = fresh
  end
  BS.counts.sched_units = (BS.counts.sched_units or 0) + units
  return units
end

-- On an update's due tick, before its parts go (belt_sim.tick): ss of the sources whose belt's lm goes in this update
-- or that were (re)armed, a miss's sv again (twice), and the beat [id, seq] for a share of the sources so each goes
-- every grp_beat ticks. The storage side (flags, repeats, the beat's cursor) moves whether a payload is there or not.
function M.collect(b, p, period)
  if not on() then
    return
  end
  if is_world() then
    local w = W.world_of(b.si, false)
    local ck = b.sched_ck or W.client_key(storage.f3d)
    if not (w and ck) then
      return
    end
    local snd = sending()
    local send = p ~= nil and snd
    local list = w.srcl
    local again = snd and not b.src_snd
    b.src_snd = snd or nil
    -- (The belts whose meta goes, as the round keeps them in storage: the payload is empty on a peer that joined since.)
    local with_lm = send and b.round and b.round.lm or nil
    for _, sid in ipairs(list) do
      local e = w.src[sid]
      local sub = e and e.clients and e.clients[ck]
      if sub then
        if again or sub.ss_due or (with_lm and e.drop and with_lm[e.drop] and w.srcb[e.drop]) then
          sub.ss_due = nil
          if send then
            send_ss(b, e, p)
            sub.ss_sent = true
            sub.seq = e.seq
          end
        end
        if sub.rep and sub.rep > 0 then
          sub.rep = sub.rep - 1
          local sv_rec = sub.last_sv or e.last_sv
          if sv_rec then
            send_sv(e, send and p or nil, sv_rec)
          end
        end
      end
    end
    local beat = floor(tonumber(O.grp_beat) or 300)
    if beat > 0 and #list > 0 then
      local n = math.min(#list, ceil(#list * math.max(1, period) / beat))
      local at = b.srcbt or 1
      local out = send and out_list(p, "sb") or nil
      for _ = 1, n do
        if at > #list then
          at = 1
        end
        local e = w.src[list[at]]
        if e and e.clients and e.clients[ck] and out then
          out[#out + 1] = S(e.sid)
          out[#out + 1] = S(e.seq)
        end
        at = at + 1
      end
      b.srcbt = at
    end
    return
  end
  if not b.src then
    return
  end
  local snd = sending()
  local send = p ~= nil and snd
  local list = b.srcl
  -- (Sending turned on, or a new client: every source's ss again.)
  local again = snd and not b.src_snd
  b.src_snd = snd or nil
  -- (The list without the sources gone, now and then.)
  local live = 0
  for _, sid in ipairs(list) do
    if b.src[sid] then
      live = live + 1
    end
  end
  if #list > 2 * live + 64 then
    local fresh = {}
    for _, sid in ipairs(list) do
      if b.src[sid] then
        fresh[#fresh + 1] = sid
      end
    end
    b.srcl, list = fresh, fresh
    b.srcbt = 1
  end
  -- Lanes whose meta goes: their belts' sources' ss.
  local with_lm = send and b.round and b.round.lm or nil
  for _, sid in ipairs(list) do
    local e = b.src[sid]
    if e then
      if again or e.ss_due or (with_lm and e.drop and with_lm[e.drop] and b.srcb[e.drop]) then
        e.ss_due = nil
        send_ss(b, e, send and p or nil)
      end
      if e.rep and e.rep > 0 then
        e.rep = e.rep - 1
        if e.last_sv then
          send_sv(e, send and p or nil, e.last_sv)
        end
      end
    end
  end
  -- The beat: [id, seq] for #list * period / grp_beat sources an update, by the cursor.
  local beat = floor(tonumber(O.grp_beat) or 300)
  if beat > 0 and #list > 0 then
    local n = math.min(#list, ceil(#list * math.max(1, period) / beat))
    local at = b.srcbt or 1
    local out = send and out_list(p, "sb") or nil
    for _ = 1, n do
      if at > #list then
        at = 1
      end
      local e = b.src[list[at]]
      if e and out then
        out[#out + 1] = S(e.sid)
        out[#out + 1] = S(e.seq)
      end
      at = at + 1
    end
    b.srcbt = at
  end
end

-- `/f3d-bs sched` line: sources, by state, the counters.
function M.report(b)
  local by = { [0] = 0, 0, 0, 0 }
  local n = 0
  local src = is_world() and ((W.world_of((b and b.si) or (world.surface() and world.surface().index), false) or {}).src or {})
    or (b and b.src or {})
  for _, e in pairs(src) do
    n = n + 1
    by[e.s] = (by[e.s] or 0) + 1
  end
  local c = BS.counts
  local hit, miss, held = c.sched_hit or 0, c.sched_miss or 0, c.sched_held or 0
  local why = {}
  for _, k in ipairs({ "late", "early", "slow", "blocked", "off", "lost", "unblocked" }) do
    why[#why + 1] = k .. "=" .. (c["sched_miss_" .. k] or 0)
  end
  return string.format("[Zenith] bs sched %d: sched=%s send=%s sources=%d running=%d blocked=%d off=%d hit=%d held=%d (%d ticks) miss=%d (%s) (%.1f%% hit, %.1f%% with held) "
    .. "checks=%d ticks=%d max/tick=%d carry=%d units=%d jitter_mean=%.2f jitter_max=%d arms=%d ss=%d sv=%d",
    game.tick, tostring(on()), tostring(O.sched_send == true), n, by[0], by[1], by[3], hit, held, c.sched_held_ticks or 0,
    miss, table.concat(why, " "), hit + held + miss > 0 and 100 * hit / (hit + held + miss) or 0,
    hit + held + miss > 0 and 100 * (hit + held) / (hit + held + miss) or 0, c.sched_checks or 0, c.sched_ticks or 0, c.sched_max_tick or 0,
    c.sched_carry or 0, c.sched_units or 0, (hit + miss) > 0 and (c.sched_jit_sum or 0) / (hit + miss) or 0,
    c.sched_jit_max or 0, c.sched_arms or 0, c.sched_ss or 0, c.sched_sv or 0)
    .. string.format(" noread=%s (in force %s) puts unread=%d read=%d, read because shared=%d quiet=%d steady=%d, back to reads miss=%d held=%d blocked=%d off=%d, sweeps=%d swept=%d",
      tostring(O.sched_noread == true), tostring(noread_on()), c.sched_noread or 0, c.sched_put_reads or 0,
      c.sched_nr_shared or 0, c.sched_nr_quiet or 0, c.sched_nr_steady or 0, c.sched_nr_back_miss or 0,
      c.sched_nr_back_held or 0, c.sched_nr_back_blocked or 0, c.sched_nr_back_off or 0, c.sched_nr_sweeps or 0,
      c.sched_nr_swept or 0)
end

function M.invalidate_mach(ctx, _kind)
  if not (ctx and ctx.src and ctx.srcl) then
    return
  end
  local now = game and game.tick or 0
  for _, sid in ipairs(ctx.srcl) do
    local e = ctx.src[sid]
    if e and is_mach(e) and not e.m and not e.pol then
      local a = ctx.world and W.actor(ctx, e) or (ctx.actors and ctx.actors[e.u])
      local mm = a and (a[15] == 1 and a[13] or e.mm)
      if mm and mm.valid then
        mach_measure(ctx, e, now, mm)
      end
    end
  end
end

function M.sync_research(b, _kind, rn)
  FORCE_DRILL_STACK_BONUS = {}
  if b and rn ~= nil then
    b.src_rn = rn
  end
end

function M.sync_world_research(w, kind, rn)
  FORCE_DRILL_STACK_BONUS = {}
  if not w then
    return
  end
  if rn ~= nil and rn > 0 and w.src_rn == rn then
    return
  end
  local now = game and game.tick or 0
  if (kind == "mining_prod" or kind == "belt_stack" or kind == "all") and w.src and w.srcl then
    for _, sid in ipairs(w.srcl) do
      local e = w.src[sid]
      if e and not is_ldr(e) and not is_mach(e) and not e.m then
        if sched034() then
          W.on_research_drill(w, e, now)
        else
          W.untrack_blocked(w, e)
          local a = W.actor(w, e)
          if a and a[1] and a[1].valid then
            e.lpr, e.lt = nil, now
            local ok, v = pcall(drill_progress, a[1], e.k)
            e.lpr = ok and v or 0
            e.m = true
            due_at(w, e, now + MEASURE)
          end
        end
      end
    end
  end
  if (kind == "craft_speed" or kind == "all") and w.src and w.srcl then
    M.invalidate_mach(w, kind)
  end
  if rn ~= nil then
    w.src_rn = rn
  end
end

function M.invalidate_force_bonuses()
  FORCE_DRILL_STACK_BONUS = {}
end

function M.init(h, bs, s_fn)
  H, BS, S = h, bs, s_fn
end

return M
