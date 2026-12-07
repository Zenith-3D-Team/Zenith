-- The bridge governor (docs/multiplayer/bridge-governor.md): the bridge holds 60 UPS for every client. Each client
-- reports the UPS it measures (`ups`, once a second; M.report); the bridge keeps ONE pressure for all (storage.f3d_gov.p,
-- 0 = none), raised while the lowest counted report stays under 57 UPS and lowered once they hold 59, and serves every
-- client by it: rate level, then the entity radius, then the belt item distance and moving-item cap (M.STEPS, far and
-- repeated work first, belts last). A mod cannot read a clock, so the clients' readings are the clock: everything here
-- reads storage and game.tick only (reports are packets, the same on every peer); no module-local state.
-- Per client, in its own state (like mp.lua's s.mp_floor): s.gov_rep (last report), s.gov_seen (first tick seen),
-- s.gov_level / s.gov_entity / s.gov_items / s.gov_updates / s.gov_budget / s.gov_belts (what it is served; nil =
-- none).
-- `/f3d-perf gov off`: pressure 0, every s.gov_* field nil.

local perf = require("scripts.perf")
local rate = require("scripts.rate")
local mp = require("scripts.mp")

local M = {}

-- The ladder, cumulative (each step keeps the ones before): level = rate level, entity = radius cap in tiles, items =
-- belt item distance in tiles, updates = moving belt items a client, budget = work units a tick, belts = the belt
-- simulation's own slow-down level (mp.belt_level); 0 = not capped.
M.STEPS = {
  { level = 1, entity = 0, items = 0, updates = 0, budget = 0, belts = 0 },
  { level = 2, entity = 0, items = 0, updates = 0, budget = 0, belts = 0 },
  { level = 3, entity = 0, items = 0, updates = 0, budget = 0, belts = 0 },
  { level = 3, entity = 128, items = 0, updates = 0, budget = 0, belts = 0 },
  { level = 3, entity = 128, items = 0, updates = 3000, budget = 0, belts = 0 },
  { level = 3, entity = 96, items = 0, updates = 3000, budget = 240, belts = 0 },
  { level = 3, entity = 96, items = 64, updates = 1500, budget = 240, belts = 0 },
  { level = 3, entity = 64, items = 48, updates = 1500, budget = 240, belts = 0 },
  { level = 3, entity = 64, items = 32, updates = 1500, budget = 180, belts = 0 },
  { level = 3, entity = 64, items = 24, updates = 1000, budget = 180, belts = 0 },
  { level = 3, entity = 48, items = 24, updates = 1000, budget = 120, belts = 0 },
  { level = 3, entity = 48, items = 16, updates = 600, budget = 120, belts = 0 },
  { level = 3, entity = 32, items = 16, updates = 600, budget = 90, belts = 0 },
  { level = 3, entity = 32, items = 16, updates = 600, budget = 90, belts = 1 },
  { level = 3, entity = 32, items = 16, updates = 600, budget = 90, belts = 2 },
  { level = 3, entity = 32, items = 16, updates = 600, budget = 90, belts = 3 },
}
local ZERO = { level = 0, entity = 0, items = 0, updates = 0, budget = 0, belts = 0 }

local JUDGE = 30         -- ticks between judgments
local LOW_U = 570        -- u (UPS x 10) under this is slow
local VERY_LOW_U = 450
local HIGH_U = 590       -- ul at or over this is healthy
local LOW_SECS = 2        -- real seconds low before the first step up
local SPACE_SECS = 4      -- real seconds between steps up
local PROBE_AFTER = 25    -- real seconds slow at the last step before a probe step down
local PROBE_WATCH = 4     -- real seconds the mean of low is compared over, before and after a probe step
local PROBE_DROP = 15     -- a fall of this much (1.5 UPS) in that mean: the step mattered
local NO_PROBE_SECS = 60  -- real seconds without a new probe after a step mattered
local HOLD_SECS = 60      -- real seconds steps up are held after a probe ends below the last step
local HOLD_DROP = 50      -- low this far (5.0 UPS) under the mean when the probe ended releases the hold
local HOLD_UP = 1800
local HOLD_UP_MAX = 14400
local SEESAW = 3600
local STALE = 180
local PAUSE = 60
local JOINER_SECS = 10   -- real seconds a joiner's readings are ignored (ticks at its own reported UPS, at least 150)
local GOVERNED = 300
local LOST = 1800

-- T real seconds in ticks, from the lowest counted UPS (low = UPS x 10): T * UPS = T * low / 10 (at least 30).
local function secs(T, low)
  return math.max(30, math.floor(T * low / 10))
end

local function whole(v, lo, hi)
  v = tonumber(v)
  if not v or v ~= v then
    return lo
  end
  return math.max(lo, math.min(hi, math.floor(v)))
end

-- The packet handler (`ups`): runs with the reporting client as storage.f3d.
function M.report(msg)
  local s = storage.f3d
  if not s then
    return
  end
  s.gov_rep = {
    u = whole(msg.u, 0, 6000),
    ul = whole(msg.ul, 0, 6000),
    ld = whole(msg.ld, 0, 1) == 1 and 1 or 0,
    h = whole(msg.h, 0, 1) == 1 and 1 or 0,
    tick = game.tick,
  }
end

-- Every client state, live or not (to clear what a gone client left).
local function all_states()
  local out = { storage.f3d }
  local extra = storage.f3d_extra
  if extra then
    for _, st in pairs(extra) do
      out[#out + 1] = st
    end
  end
  return out
end

local function clear(s)
  s.gov_rep, s.gov_seen = nil, nil
  s.gov_level, s.gov_entity, s.gov_items, s.gov_updates = nil, nil, nil, nil
  s.gov_budget, s.gov_belts = nil, nil
end

local function p_cap()
  return math.min(perf.number("gov_max"), #M.STEPS)
end

-- The readings that count now: { low, long, n, fresh, governed } (low/long nil with none).
local function readings(list, tick)
  local r = { n = 0, fresh = false, governed = 0 }
  for _, s in ipairs(list) do
    local rep = s.gov_rep
    if rep and rep.h == 1 then
      local age = tick - rep.tick
      if age <= GOVERNED then
        r.governed = r.governed + 1
      end
      if rep.ld == 0 and rep.u > 0 and age <= STALE and s.gov_seen and tick - s.gov_seen >= math.max(150, math.floor(JOINER_SECS * rep.u / 10)) then
        local ul = rep.ul > 0 and rep.ul or rep.u
        r.n = r.n + 1
        r.low = r.low and math.min(r.low, rep.u) or rep.u
        r.long = r.long and math.min(r.long, ul) or ul
        if age <= PAUSE then
          r.fresh = true
        end
      end
    end
  end
  return r
end

local function new_state(tick)
  return { p = 0, hold_up = HOLD_UP, low_for = 0, high_for = 0, raised = 0, lowered = 0, last_rep = tick,
    slow_for = 0, pb_s = 0, pb_n = 0 }
end

local function step_to(g, p, tick)
  g.p = p
  g.since = tick
  g.high_for = 0
end

-- A probe or a hold that is over (or no longer meaningful).
local function end_probe(g)
  g.pr, g.slow_for, g.pb_s, g.pb_n = nil, 0, 0, 0
end

local function judge(list, tick)
  local r = readings(list, tick)
  local g = storage.f3d_gov
  if r.n == 0 then
    if g then
      g.low_for, g.high_for = 0, 0
      end_probe(g)
      if g.p > 0 and tick - g.last_rep >= LOST then
        g.p, g.hold_until = 0, nil
      end
    end
    return
  end
  if not g then
    g = new_state(tick)
    storage.f3d_gov = g
  end
  if not r.fresh then
    -- A pause or a save: nobody's slowness, the timers start over.
    g.low_for, g.high_for = 0, 0
    g.slow_for, g.pb_s, g.pb_n = 0, 0, 0
    if g.pr then
      g.pr.t0, g.pr.as, g.pr.an = tick, 0, 0
    end
    return
  end
  g.last_rep, g.low, g.long, g.n = tick, r.low, r.long, r.n
  local cap = p_cap()
  if g.p > cap then
    g.p = cap
  end
  g.low_for = r.low < LOW_U and g.low_for + JUDGE or 0
  g.high_for = r.long >= HIGH_U and g.high_for + JUDGE or 0
  local since = g.since or -1000000
  local keep = perf.number("gov_keep")
  -- Steps up held after a probe: released when the time is over, the clients change, or the load got worse.
  if g.hold_until and (tick >= g.hold_until or #list ~= g.hold_n or (r.low + HOLD_DROP) * g.hold_cnt <= g.hold_sum) then
    g.hold_until = nil
  end
  -- A probe under way: one step down, compare the mean of low over the 4 s after with the 4 s before.
  local pr = g.pr
  if pr then
    pr.as, pr.an = pr.as + r.low, pr.an + 1
    if tick - pr.t0 >= secs(PROBE_WATCH, r.low) then
      if pr.bn > 0 and pr.bs * pr.an - pr.as * pr.bn >= PROBE_DROP * pr.bn * pr.an then
        -- It fell: the step mattered. Back up, and no probe for a while.
        end_probe(g)
        g.no_probe_until = tick + secs(NO_PROBE_SECS, r.low)
        step_to(g, math.min(g.p + 1, cap), tick)
        g.raised, g.last_up = g.raised + 1, tick
      elseif g.p > keep then
        -- (Each step is compared with the mean BEFORE the probe began, not with the step before: small losses a step
        -- would otherwise add up unseen. Measured: 4 players, 15 minutes, the probe walked from 16 down to 4.)
        g.pr = { t0 = tick, bs = pr.bs, bn = pr.bn, as = 0, an = 0 }
        step_to(g, g.p - 1, tick)
        g.lowered = g.lowered + 1
      else
        -- Down to gov_keep and it cost nothing: the slowness is the game's own. Hold the steps up for a while.
        g.hold_until, g.hold_n, g.hold_sum, g.hold_cnt = tick + secs(HOLD_SECS, r.low), #list, pr.as, pr.an
        end_probe(g)
      end
    end
    return
  end
  -- Still slow at the last step for 25 s: probe (the 4 s before the step are summed in the last part of the wait).
  if cap > keep and g.p >= cap and tick >= (g.no_probe_until or 0) and r.low < LOW_U then
    local slow_for = (g.slow_for or 0) + JUDGE
    g.slow_for = slow_for
    if slow_for >= secs(PROBE_AFTER, r.low) - secs(PROBE_WATCH, r.low) then
      g.pb_s, g.pb_n = (g.pb_s or 0) + r.low, (g.pb_n or 0) + 1
    end
    if slow_for >= secs(PROBE_AFTER, r.low) then
      g.pr = { t0 = tick, bs = g.pb_s, bn = g.pb_n, as = 0, an = 0 }
      g.slow_for, g.pb_s, g.pb_n = 0, 0, 0
      step_to(g, g.p - 1, tick)
      g.lowered = g.lowered + 1
      return
    end
  else
    g.slow_for, g.pb_s, g.pb_n = 0, 0, 0
  end
  -- Up.
  if g.low_for >= secs(LOW_SECS, r.low) and g.p < cap and tick - since >= secs(SPACE_SECS, r.low) and not g.hold_until then
    if g.last_down and tick - g.last_down <= SEESAW then
      g.hold_up = math.min(g.hold_up * 2, HOLD_UP_MAX)
      g.last_down = nil  -- (once for each step down)
    end
    step_to(g, g.p + 1, tick)
    g.raised, g.last_up = g.raised + 1, tick
    return
  end
  -- Down.
  if g.high_for >= g.hold_up and g.p > 0 and tick - since >= g.hold_up then
    step_to(g, g.p - 1, tick)
    g.lowered, g.last_down = g.lowered + 1, tick
    if g.p == 0 then
      g.hold_until = nil
    end
  end
end

-- What each live client is served at the pressure now.
local function apply(list, tick)
  local g = storage.f3d_gov
  local p = g and g.p or 0
  local st = p > 0 and M.STEPS[p] or ZERO
  for _, s in ipairs(list) do
    local old = rate.level_of(s)
    s.gov_level = st.level > 0 and st.level or nil
    local new = rate.level_of(s)
    if new > old then
      s.rate_from, s.rate_at = old, tick
    end
    s.gov_entity = st.entity > 0 and st.entity or nil
    s.gov_items = st.items > 0 and st.items or nil
    s.gov_updates = st.updates > 0 and st.updates or nil
    s.gov_budget = st.budget > 0 and st.budget or nil
    s.gov_belts = st.belts > 0 and st.belts or nil
    if s.gov_entity and s.focus and s.focus.r then
      s.focus.r = math.min(s.focus.r, s.gov_entity)
    end
  end
end

-- Whether the governor acts: `gov` on, and two or more clients unless `gov_solo` is on. With one client the
-- client's own Hold 60 UPS governs as before: measured on the laptop in single-player (docs/multiplayer/
-- bridge-governor.md), the bridge's governor was no better than the client's there, a little behind on High.
local function active(n)
  return perf.on("gov") and (n >= 2 or perf.on("gov_solo"))
end

-- Once a tick before the clients are served (control.lua, beside mp.tick).
function M.tick()
  local tick = game.tick
  for _, s in ipairs(all_states()) do
    if not s.client then
      clear(s)
    end
  end
  local list = mp.states()
  if not active(#list) then
    storage.f3d_gov = nil
    for _, s in ipairs(list) do
      s.gov_level, s.gov_entity, s.gov_items, s.gov_updates = nil, nil, nil, nil
      s.gov_budget, s.gov_belts = nil, nil
    end
    return
  end
  for _, s in ipairs(list) do
    s.gov_seen = s.gov_seen or tick
  end
  if tick % JUDGE == 0 then
    judge(list, tick)
  end
  apply(list, tick)
end

-- The `wb` field "gv" for the served client (storage.f3d): [p, p_max, level, entity, item, updates], or nil while the
-- bridge does not govern it (no `h` 1 report from it in the last 300 ticks, or `gov` off).
function M.gv()
  local s = storage.f3d
  local rep = s and s.gov_rep
  if not (rep and rep.h == 1 and game.tick - rep.tick <= GOVERNED and active(#mp.states())) then
    return nil
  end
  local g = storage.f3d_gov
  return { g and g.p or 0, p_cap(), rate.level_of(s), s.gov_entity or 0, s.gov_items or 0, s.gov_updates or 0 }
end

-- Lines for /f3d-status: always when `gov` is on and a report was seen.
function M.report_line()
  local list = mp.states()
  if not active(#list) then
    return {}
  end
  local seen = false
  for _, s in ipairs(list) do
    if s.gov_rep then
      seen = true
    end
  end
  if not seen then
    return {}
  end
  local g = storage.f3d_gov
  local p = g and g.p or 0
  local st = p > 0 and M.STEPS[p] or ZERO
  local r = readings(list, game.tick)
  return { string.format(
    "[Zenith] governor: pressure %d of %d (level %d, entity %d, items %d, updates %d); lowest %s UPS of %d reports; held %d raised %d lowered %d",
    p, p_cap(), st.level, st.entity, st.items, st.updates, r.low and string.format("%.1f", r.low / 10) or "-", r.n,
    r.governed, g and g.raised or 0, g and g.lowered or 0) }
end

return M
