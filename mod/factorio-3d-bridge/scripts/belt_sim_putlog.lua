-- The put log (`/f3d-bs put_log on`, off by default; measuring only, tools/belt_sched_live.py): for every item a source
-- puts on a belt this client has loaded, the tick it was first on the belt (the game's) and the tick the client was
-- first sent it in an `sl` read (belt_sim_read.lua), so a run can say how late a put reaches the client.
-- `/f3d-bs putlog` gives the latencies by kind since the last time (and forgets what it gave).
--
-- What counts as a put: the belts sampled every tick are the drop belts of the client's drills (kind 1) and of its
-- inserters putting onto a belt from anything not a belt (kind 4), and its loaders (kind 2). An item on one of them with a
-- unique id above every id seen on any of them up to the tick before was made since: a put that tick (the read of
-- that tick shows it, as an `sl` read on it would). Items coming in from upstream are older than the puts around
-- them, so they don't count (they can, while no sampled belt has had a put for a while).
--
-- Module-local only (never in storage, never sent): reading the game changes nothing, so peers stay the same.
local M = { on = false }

local H = nil
local SET_EVERY = 60
local NEVER_AFTER = 300 -- a put not read this many ticks on: never read
local HIST_MAX = 60

local P = nil

local function reset()
  P = { puts = {}, set = nil, set_t = -1e9, maxu = nil, n = 0 }
end

function M.init(h)
  H = h
  reset()
end

local function make_set(b)
  local set = {}
  for _, a in pairs(b.actors or {}) do
    local d = a[3]
    if d then
      if a[4] then
        set[d] = 1
      elseif not a[2] and set[d] ~= 1 then
        -- (an inserter putting on a belt from something not a belt: a machine, mostly; not by a[15], which the
        -- schedule's arming can set where the polls hadn't yet)
        set[d] = 4
      end
    end
  end
  for u, rec in pairs(b.belts or {}) do
    if H.LOADERS[rec[14]] and not set[u] then
      local ent = rec[1]
      local ok, lt = pcall(function() return ent.valid and ent.loader_type end)
      if ok and lt == "output" then
        set[u] = 2
      end
    end
  end
  return set
end

-- Every tick (belt_sim.tick, on_tick) while put_log is on.
function M.sample(b, now)
  if not M.on then
    M.on = true
    reset()
  end
  -- (Made again when a belt was loaded (b.wver) or every SET_EVERY ticks: actors come without a belt load.)
  if not P.set or now - P.set_t >= SET_EVERY or P.set_v ~= b.wver then
    P.set, P.set_t, P.set_v = make_set(b), now, b.wver
  end
  local prev = P.maxu
  local top = prev or 0
  local puts = P.puts
  for u, kind in pairs(P.set) do
    local rec = b.belts[u]
    local ent = rec and rec[1]
    if ent and ent.valid then
      local lines = H.lines_of(ent, u)
      for i = 1, #lines do
        local ok, contents = pcall(lines[i].get_detailed_contents)
        if ok then
          if H and H.count_dc_api then H.count_dc_api(u * 8 + i, "putlog") end
          for _, it in pairs(contents) do
            local id = it.unique_id
            if prev and id > prev and not puts[id] then
              puts[id] = { now, kind }
              P.n = P.n + 1
            end
            if id > top then
              top = id
            end
          end
        end
      end
    end
  end
  P.maxu = top
end

-- (belt_sim_read.read_lane) An item sent in an sl read on tick now.
function M.read(id, now)
  local r = P and P.puts[id]
  if r and not r[3] then
    r[3] = now
  end
end

-- put_log off: everything forgotten.
function M.stop()
  if M.on then
    M.on = false
    reset()
  end
end

local function pct(sorted, q)
  if #sorted == 0 then
    return -1
  end
  return sorted[math.max(1, math.min(#sorted, math.ceil(q * #sorted)))]
end

-- By kind: puts, read, never read, latency (read tick - put tick) mean / p50 / p90 / p99 / max and its histogram
-- (0 .. 60, "61+"); puts still waiting (put under NEVER_AFTER ticks ago, not read) are kept for the next report.
function M.report_and_clear()
  local now = game.tick
  local out = { tick = now, on = M.on }
  if not P then
    return out
  end
  local by = {}
  local keep = {}
  for id, r in pairs(P.puts) do
    local k = tostring(r[2])
    local s = by[k]
    if not s then
      s = { n = 0, never = 0, lat = {}, hist = {} }
      by[k] = s
    end
    if r[3] then
      s.n = s.n + 1
      s.lat[#s.lat + 1] = r[3] - r[1]
    elseif now - r[1] > NEVER_AFTER then
      s.n = s.n + 1
      s.never = s.never + 1
    else
      keep[id] = r
    end
  end
  for k, s in pairs(by) do
    table.sort(s.lat)
    local sum = 0
    for _, v in ipairs(s.lat) do
      sum = sum + v
      local key = v > HIST_MAX and "61+" or tostring(v)
      s.hist[key] = (s.hist[key] or 0) + 1
    end
    out[k] = { n = s.n, read = #s.lat, never = s.never, mean = #s.lat > 0 and sum / #s.lat or -1,
      p50 = pct(s.lat, 0.5), p90 = pct(s.lat, 0.9), p99 = pct(s.lat, 0.99), max = s.lat[#s.lat] or -1, hist = s.hist }
  end
  P.puts = keep
  return out
end

return M
