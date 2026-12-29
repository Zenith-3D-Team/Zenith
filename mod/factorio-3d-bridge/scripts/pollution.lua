-- Pollution round the client's focus (`pol`), so the client can draw what Factorio's pollution does
-- to the land: trees greying and losing their leaves, lakes turning green, a smog over the worst of
-- it. One number a chunk (`surface.get_pollution`), a square of chunks round the focus, every few
-- seconds: pollution spreads and changes slowly, and a read is a lookup per chunk, so this is cheap.
-- Nothing on a space platform or with pollution switched off in the map settings: the client clears
-- it then.
--
-- Read-only: what this keeps in `storage` (rate.lua's schedule, the budget's learned cost) is written
-- only in on_tick from what the game has, so it is safe in multiplayer.

local transport = require("scripts.transport")
local world = require("scripts.world")
local rate = require("scripts.rate")
local map = require("scripts.map")
local lod = require("scripts.lod")
local budget = require("scripts.budget")
local teams = require("scripts.map_teams")
local puppet = require("scripts.puppet")
local perf = require("scripts.perf")

if perf.OPTIONS.pol_cache == nil then
  perf.OPTIONS.pol_cache = true
  local seen = false
  for i = 1, #perf.ORDER do
    if perf.ORDER[i] == "pol_cache" then
      seen = true
      break
    end
  end
  if not seen then
    perf.ORDER[#perf.ORDER + 1] = "pol_cache"
  end
end

-- pol_spread (Compatibility, on): no tick reads much of the map at once. The charted chunks round the square were listed
-- anew each time all were told (every 2 to 3 minutes on an old save), every chunk of the surface in one tick: 18 to 26 ms
-- there, more on a larger map. The sweep now goes through the list of chunks the far view keeps up from the chunk events
-- (lod.lua chunk_list: in storage, so a peer that joins goes on alike), SWEEP_CHUNKS at a time, and asks whether one is
-- charted only when there is something to tell of it. The square itself is read SQUARE_A_TICK chunks a tick and sent
-- once it is whole. Off: as before.
perf.OPTIONS.pol_spread = true
perf.ORDER[#perf.ORDER + 1] = "pol_spread"

local M = {}

M.counts = { queries = 0, cache_hits = 0, total_skips = 0, delta_skips = 0, idle_skips = 0 }

local INTERVAL = 300
local MOVE_INTERVAL = 30
local MOVE_CHUNKS = 4
-- Chunks either side of the focus' chunk: covers up to view_radius + 4 margin (max ±24 chunks),
-- keeping live pollution synchronized beyond full-detail chunk loading.
local MOST_CHUNKS = 24
local SWEEP_INTERVAL = 60
local EVENT_SWEEP_INTERVAL = 240
local SWEEP_LIST_TTL = 1800
local SWEEP_BATCH = 96
local MAX_SPARSE = 80
-- (pol_spread) Chunks of the square a tick, and of the rest each time the sweep is due (one asked whether it is charted
-- counts as two); no further run of 32 is begun once SWEEP_TELL are to be told, so as many are told at a time as before.
local SQUARE_A_TICK = 400
local SWEEP_CHUNKS = 512
local SWEEP_TELL = 64
local PRICE = 0.02         -- work units a chunk (rate.lua's price of `pol`)
-- Factorio's default for map_settings.pollution.min_pollution_to_damage_trees.
local DEFAULT_DAMAGE = 60
local pol_pos = { 0, 0 }
local pol_samples = {}  -- si -> { tick = t, map = { [key] = v } }
local pol_l_buf = {}

local function get_map_pol() return game.map_settings.pollution end
local function get_min_dmg(p) return p.min_pollution_to_damage_trees end
local function get_platform(surface) return surface.platform end
local function get_pollutant_name(surface)
  local k = surface.pollutant_type
  return k and k.name
end
local function get_total_pol(surface) return surface.get_total_pollution() end

local function settings()
  local ok, p = pcall(get_map_pol)
  if not ok or not p then
    return true, DEFAULT_DAMAGE
  end
  local okd, md = pcall(get_min_dmg, p)
  return p.enabled ~= false, okd and tonumber(md) or DEFAULT_DAMAGE
end

function M.reset()
  pol_samples = {}
  local s = storage.f3d
  if not s then
    return
  end
  s.pol_last = nil
  s.pol_sweep = nil
  s.pol_job = nil
end

local function surface_total_zero(surface, share)
  if not share then
    return false
  end
  local ok, total = pcall(get_total_pol, surface)
  return ok and type(total) == "number" and total <= 0
end

local function sample_chunk(surface, si, x, y, share, use_pcall)
  local key = (x + 131072) * 262144 + (y + 131072)
  if share then
    local sc = pol_samples[si]
    if sc and sc.tick == game.tick then
      local cached = sc.map[key]
      if cached ~= nil then
        M.counts.cache_hits = M.counts.cache_hits + 1
        return cached, key
      end
    end
  end
  pol_pos[1], pol_pos[2] = x * 32 + 16, y * 32 + 16
  M.counts.queries = M.counts.queries + 1
  local v
  if use_pcall then
    local okv, raw = pcall(surface.get_pollution, pol_pos)
    v = (okv and raw) and math.floor(raw + 0.5) or 0
  else
    v = math.floor(surface.get_pollution(pol_pos) + 0.5)
  end
  if share then
    local sc = pol_samples[si]
    if not sc or sc.tick ~= game.tick then
      sc = { tick = game.tick, map = {} }
      pol_samples[si] = sc
    end
    sc.map[key] = v
  end
  return v, key
end

local function in_square(cx, cy, sq)
  if not sq or (sq.w or 0) <= 0 then
    return false
  end
  return cx >= sq.cx and cx < sq.cx + sq.w and cy >= sq.cy and cy < sq.cy + sq.w
end

local function sweep_charted(surface, damage, last_sq, share)
  local s = storage.f3d
  local si = surface.index
  local sw = s.pol_sweep
  if not sw or sw.si ~= si then
    sw = { si = si, next_tick = 0, list = nil, idx = 1, sent = {}, list_tick = 0 }
    s.pol_sweep = sw
  end
  if sw.list and type(sw.list[1]) == "table" then
    sw.list = nil
    sw.idx = 1
    sw.list_tick = 0
  end
  if sw.sent and type(next(sw.sent)) == "string" then
    sw.sent = {}
  end
  if game.tick < (sw.next_tick or 0) then
    return
  end
  local gate = perf.gate_waits()
  local interval = gate and EVENT_SWEEP_INTERVAL or SWEEP_INTERVAL
  sw.next_tick = game.tick + interval * math.max(1, rate.factor("pol"))
  if share and next(sw.sent) == nil and surface_total_zero(surface, true) then
    M.counts.total_skips = M.counts.total_skips + 1
    return
  end
  local c = puppet.get()
  local force = (c and c.force) or (game.forces and game.forces.player)
  local need_rebuild = not sw.list
  if not need_rebuild and sw.idx > #sw.list then
    if gate and #sw.list > 0 and game.tick - (sw.list_tick or 0) < SWEEP_LIST_TTL then
      sw.idx = 1
    else
      need_rebuild = true
    end
  end
  if need_rebuild then
    local list = {}
    local okc, iter = pcall(surface.get_chunks)
    if okc and iter then
      for ch in iter do
        if not force or map.chunk_charted(surface, force, ch.x, ch.y) then
          list[#list + 1] = ch.x
          list[#list + 1] = ch.y
        end
      end
    end
    sw.list = list
    sw.idx = 1
    sw.list_tick = game.tick
  end
  local list = sw.list
  local total = #list
  if total == 0 then
    return
  end
  local sparse = {}
  local sent = sw.sent
  local limit = math.min(total, sw.idx + SWEEP_BATCH * 2 - 1)
  local idx = sw.idx
  while idx <= limit and idx + 1 <= total do
    local x, y = list[idx], list[idx + 1]
    idx = idx + 2
    if not in_square(x, y, last_sq) then
      local v, key = sample_chunk(surface, si, x, y, share, true)
      local prev = sent[key] or 0
      if v >= 1 then
        if not share or v ~= prev then
          sparse[#sparse + 1] = x
          sparse[#sparse + 1] = y
          sparse[#sparse + 1] = v
          sent[key] = v
          if #sparse >= MAX_SPARSE * 3 then
            break
          end
        else
          M.counts.delta_skips = M.counts.delta_skips + 1
        end
      elseif prev > 0 then
        sparse[#sparse + 1] = x
        sparse[#sparse + 1] = y
        sparse[#sparse + 1] = 0
        sent[key] = nil
        if #sparse >= MAX_SPARSE * 3 then
          break
        end
      end
    end
  end
  sw.idx = idx
  if #sparse > 0 then
    transport.send_now({ t = "pols", si = si, md = math.floor(damage + 0.5), l = sparse })
  end
end

-- (pol_spread) The sweep: up to SWEEP_CHUNKS of the surface's chunks from where the last one stopped, those outside the
-- square. Told: a charted chunk whose amount changed since it was last told, as with the list made anew.
local function sweep_runs(surface, damage, last_sq)
  local s = storage.f3d
  local si = surface.index
  local sw = s.pol_sweep
  if not sw or sw.si ~= si then
    sw = { si = si, next_tick = 0, sent = {} }
    s.pol_sweep = sw
  end
  if sw.sent and type(next(sw.sent)) == "string" then
    sw.sent = {}
  end
  if game.tick < (sw.next_tick or 0) then
    return
  end
  local interval = perf.gate_waits() and EVENT_SWEEP_INTERVAL or SWEEP_INTERVAL
  sw.next_tick = game.tick + interval * math.max(1, rate.factor("pol"))
  sw.list, sw.idx, sw.list_tick = nil, nil, nil
  local sent = sw.sent
  if next(sent) == nil and surface_total_zero(surface, true) then
    M.counts.total_skips = M.counts.total_skips + 1
    return
  end
  local list = lod.chunk_list(surface)
  local keys, bits, runs = list.k, list.b, #list.k
  local at = sw.at or 1
  if sw.lt ~= list.tick or at > runs then
    sw.lt, at = list.tick, 1
  end
  local c = puppet.get()
  local force = (c and c.force) or (game.forces and game.forces.player)
  local get = surface.get_pollution
  local sparse, n, looked = {}, 0, 0
  -- (A run at a time; those whose chunks were deleted count too.)
  while at <= runs and n < SWEEP_CHUNKS and looked < SWEEP_CHUNKS and #sparse < SWEEP_TELL * 3 do
    local x, y = lod.run_at(keys[at])
    local left = bits[at]
    while left > 0 do
      if left % 2 == 1 and not in_square(x, y, last_sq) then
        n = n + 1
        pol_pos[1], pol_pos[2] = x * 32 + 16, y * 32 + 16
        local v = math.floor(get(pol_pos) + 0.5)
        local key = (x + 131072) * 262144 + (y + 131072)
        local prev = sent[key] or 0
        if v ~= prev and (v >= 1 or prev > 0) then
          n = n + 1
          if not force or map.chunk_charted(surface, force, x, y) then
            local k = #sparse
            sparse[k + 1], sparse[k + 2], sparse[k + 3] = x, y, math.max(0, v)
            sent[key] = v >= 1 and v or nil
          end
        elseif v >= 1 then
          M.counts.delta_skips = M.counts.delta_skips + 1
        end
      end
      left = math.floor(left / 2)
      x = x + 1
    end
    at, looked = at + 1, looked + 1
  end
  sw.at = at
  M.counts.queries = M.counts.queries + n
  budget.commit(math.ceil(n * PRICE), "pol")
  if #sparse > 0 then
    transport.send_now({ t = "pols", si = si, md = math.floor(damage + 0.5), l = sparse })
  end
end

-- (pol_spread) The square being read, storage.f3d.pol_job = { si, cx, cy, w, md, l (what is read, row by row), any }: the
-- next SQUARE_A_TICK chunks of it, sent when the last is in.
local function read_square(s, surface)
  local job = s.pol_job
  local w, l = job.w, job.l
  local get, at = surface.get_pollution, #l
  local last = math.min(w * w, at + SQUARE_A_TICK)
  local cx, cy = job.cx, job.cy
  M.counts.queries = M.counts.queries + last - at
  if at > 0 then  -- (the first part: rate.read, below)
    budget.commit(math.ceil((last - at) * PRICE), "pol")
  end
  for i = at, last - 1 do
    local x, y = cx + i % w, cy + math.floor(i / w)
    pol_pos[1], pol_pos[2] = x * 32 + 16, y * 32 + 16
    local v = math.floor(get(pol_pos) + 0.5)
    if v > 0 and teams.unknown(surface, x, y) then
      v = 0
    elseif v > 0 then
      job.any = true
    end
    l[i + 1] = v
  end
  if last < w * w then
    return
  end
  s.pol_job = nil
  if job.any then
    transport.send_now({ t = "pol", si = job.si, cx = cx, cy = cy, w = w, l = l, md = job.md })
  else
    if s.pol_last then
      s.pol_last.w = 0
    end
    transport.send_now({ t = "pol", si = job.si, w = 0 })
  end
end

function M.tick()
  local s = storage.f3d
  local f = s.focus
  local surface = world.surface()
  local share = perf.on("pol_cache")
  local spread = perf.on("pol_spread")
  local job = s.pol_job
  if job then
    if not spread or job.si ~= surface.index or f.r <= 0 then
      s.pol_job, s.pol_last = nil, nil  -- (read afresh)
    else
      read_square(s, surface)
      return
    end
  end
  local fx, fy = math.floor(f.x / 32), math.floor(f.y / 32)
  local last = s.pol_last
  local due = rate.due("pol", INTERVAL)
  local prompt_geom = false
  if not due and f.r > 0 then
    if not last or last.si ~= surface.index then
      prompt_geom = true
    elseif math.max(math.abs(fx - last.fx), math.abs(fy - last.fy)) >= MOVE_CHUNKS
        and game.tick - last.tick >= MOVE_INTERVAL then
      prompt_geom = true
    end
  end
  if share then
    local sw = s.pol_sweep
    local sweep_due = f.r > 0 and (not sw or sw.si ~= surface.index or game.tick >= (sw.next_tick or 0))
    if not due and not prompt_geom and not sweep_due then
      M.counts.idle_skips = M.counts.idle_skips + 1
      return
    end
  end
  local okp, platform = pcall(get_platform, surface)
  -- Only Nauvis' kind of pollution greys trees and greens lakes: Gleba's spores are another
  -- pollutant (2.0's LuaSurface.pollutant_type), and Vulcanus, Fulgora and Aquilo have none.
  local okt, kind = pcall(get_pollutant_name, surface)
  local other = okt and kind ~= nil and kind ~= "pollution"
  local enabled, damage = settings()
  local disabled = f.r <= 0 or (okp and platform) or other or not enabled
  local prompt = prompt_geom and not disabled

  if due or prompt then
    if disabled then
      rate.read("pol", 0)
      s.pol_sweep = nil
      s.pol_last = { tick = game.tick, fx = fx, fy = fy, cx = 0, cy = 0, w = 0, si = surface.index }
      if due or (last and (last.w or 0) > 0) then
        transport.send_now({ t = "pol", si = surface.index, w = 0 })
      end
      return
    end
    local sub_r = s.sub_r or 10
    local n = math.min(MOST_CHUNKS, math.max(math.ceil(f.r / 32) + 2, sub_r + 4))
    local cx, cy = fx - n, fy - n
    local w = 2 * n + 1
    if surface_total_zero(surface, share) then
      M.counts.total_skips = M.counts.total_skips + 1
      rate.read("pol", w * w)
      s.pol_last = { tick = game.tick, fx = fx, fy = fy, cx = cx, cy = cy, w = 0, si = surface.index }
      transport.send_now({ t = "pol", si = surface.index, w = 0 })
    elseif spread then
      rate.read("pol", SQUARE_A_TICK)
      s.pol_last = { tick = game.tick, fx = fx, fy = fy, cx = cx, cy = cy, w = w, si = surface.index }
      s.pol_job = { si = surface.index, cx = cx, cy = cy, w = w, md = math.floor(damage + 0.5), l = {} }
      read_square(s, surface)
      return
    else
      local l = share and pol_l_buf or {}
      local ln, any = 0, false
      local si = surface.index
      for j = 0, w - 1 do
        local cj = cy + j
        for i = 0, w - 1 do
          local v = sample_chunk(surface, si, cx + i, cj, share, false)
          if v > 0 and teams.unknown(surface, cx + i, cj) then
            v = 0
          elseif v > 0 then
            any = true
          end
          ln = ln + 1
          l[ln] = v
        end
      end
      if share then
        for k = #l, ln + 1, -1 do
          l[k] = nil
        end
      end
      rate.read("pol", w * w)
      s.pol_last = { tick = game.tick, fx = fx, fy = fy, cx = cx, cy = cy, w = any and w or 0, si = si }
      if not any then
        transport.send_now({ t = "pol", si = si, w = 0 })
      else
        transport.send_now({ t = "pol", si = si, cx = cx, cy = cy, w = w, l = l, md = math.floor(damage + 0.5) })
      end
    end
  elseif disabled then
    s.pol_sweep = nil
  end

  if not disabled then
    if spread then
      sweep_runs(surface, damage, s.pol_last)
    else
      sweep_charted(surface, damage, s.pol_last, share)
    end
  end
end

return M
