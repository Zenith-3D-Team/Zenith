-- Inserters by the hand (`/f3d-bs hand_puts`, off by default; for a client whose hello says `hp`).
--
-- An inserter at a belt is known by its hand: the check that first sees the hand holding says what it holds and, from
-- where the hand is, the tick its first item is on the drop belt (measured on Factorio 2.1, docs/BELT-DETERMINISM.md
-- "Inserters by the hand": exact on a free lane for every inserter, quality and belt shape). So instead of reading the
-- belt at every take and put (H.acted's event_belt, today's reads), the client is sent one record a swing (`hsw`,
-- docs/PROTOCOL.md) and puts the item on its own belt at the tick named, and takes one off at a take. The belt reads
-- become the lowest priority: none while the governor's pressure is at hand_p or more, else one every hand_verify
-- ticks an inserter (stretched by the pressure), and only while the update has room for accuracy reads
-- (H.extra_left). A follow-up record is sent only when the forecast fails: the hand still holding at its landing tick
-- (the lane was blocked), a landing outside its forecast, the inserter gone; those are read as before.
--
-- A plain client (no `hp`), `hand_puts` off, drills, and an inserter whose puts the client is told one by one already
-- (ins_ho, inside inserters.lua's square): today's reads, unchanged.
--
-- State: on the actor (b.actors[unit], storage, per client): a.hg the geometry, a.hs the swing under way, a.hv / a.tv
-- the ticks of the last put / take read, a.sp the spot learned (false: not learnable, a.sn tries); b.hq the records
-- waiting for this tick's `hsw`.
-- Everything from game state and storage on a tick: the same on every peer.
local registry = require("scripts.registry")
local transport = require("scripts.transport")
local options = require("scripts.belt_sim_options")

local M = {}
local H, B = nil, nil
local O = options.O

local TAU = 2 * math.pi
local floor, ceil, abs, sqrt, atan2, sin = math.floor, math.ceil, math.abs, math.sqrt, math.atan2, math.sin
-- (How far the game draws the held item above the hand's true place mid-swing, tiles: held_stack_position is the
-- drawn place, its x true, its y lifted by about this times the sine of the turn left.)
local LIFT = 0.58
local WIDTH = 11
local PER = 180
-- Record kinds (`hsw`, docs/PROTOCOL.md).
local SWING, TAKE, BLOCKED, LANDED, GONE = 1, 2, 3, 4, 5
M.KINDS = { swing = SWING, take = TAKE, blocked = BLOCKED, landed = LANDED, gone = GONE }
M.WIDTH = WIDTH
-- (A verified landing within this of its spot (1/256 tile) is right, within NEAR near.)
local EXACT, NEAR = 16, 64

function M.init(h, b)
  H, B = h, b
end

-- Whether this client's inserters go by the hand.
function M.on()
  if not O.hand_puts then
    return false
  end
  local c = storage.f3d.client
  return c ~= nil and c.hp == true
end

local function count(name, n)
  local c = B.counts
  c[name] = (c[name] or 0) + (n or 1)
end

local function cert_miss(b, u)
  if H.cert and u then
    H.cert.on_hand_miss(b, u)
  end
end

local function part(way, speed)
  if way <= 1e-9 or speed <= 0 then
    return 0
  end
  return math.max(1, ceil(way / speed - 1 - 1e-6))
end

local function wrap(t)
  return t - floor(t + 0.5)
end

-- The inserter's own numbers, read once an actor: {x, y, the drop point's turn, its distance, rotation speed,
-- extension speed, the whole leg from the pickup point, its turn, the pickup point's distance}.
local function read_geometry(e)
  local q, d, pk, proto = e.position, e.drop_position, e.pickup_position, e.prototype
  local dx, dy = d.x - q.x, d.y - q.y
  local qual = e.quality
  local g = { q.x, q.y, atan2(dy, dx) / TAU, sqrt(dx * dx + dy * dy), proto.get_inserter_rotation_speed(qual),
    proto.get_inserter_extension_speed(qual), 0 }
  local px, py = pk.x - q.x, pk.y - q.y
  g[8] = abs(wrap(atan2(py, px) / TAU - g[3]))
  g[9] = sqrt(px * px + py * py)
  g[7] = math.max(part(g[8], g[5]), part(abs(g[4] - sqrt(px * px + py * py)), g[6]))
  return g
end

-- The ticks left until the hand at (hx, hy) (held_stack_position) is at its drop point. The drawn place's x is the
-- hand's true x; its y is drawn lifted mid-swing, so the true y is taken from the drop distance (the arm is at it a
-- few ticks into the swing) with the sign whose lift fits best. Measured: equal to the game on every tick of a swing
-- for the base inserters; within a tick for a pickup off a belt (the hand starts where the item was).
local function turn_left(g, x, y, r)
  local da = g[3]
  local best_left, best_err = nil, nil
  local a = abs(x) < r and sqrt(r * r - x * x) or 0
  for k = 1, 2 do
    local ty = k == 1 and a or -a
    local left = abs(wrap(atan2(ty, x) / TAU - da))
    local err = abs((ty - y) - LIFT * abs(sin(TAU * left)))
    if not best_err or err < best_err then
      best_left, best_err = left, err
    end
    if a == 0 then
      break
    end
  end
  return best_left
end

function M.left(g, hx, hy, off_belt)
  local x, y = hx - g[1], hy - g[2]
  local rd, rs = g[4], g[5]
  if off_belt or rs <= 0 or g[7] <= 0 then
    -- (A pickup off a belt starts where the item was, not at the pickup point: the plain sum on the turn left.)
    return math.max(1, part(turn_left(g, x, y, rd), rs))
  end
  -- The turn left is a whole number of steps short of the whole turn: the steps gone, to the nearest (plain rounding
  -- up put a long-handed or legendary hand, whose turn is a whole number of steps, a tick out).
  local gone = floor((g[8] - turn_left(g, x, y, rd)) / rs + 0.5)
  -- Then the swing's own model round that guess, both ways round: after k steps the hand has g[8] - k steps of turn
  -- left, the arm has reached k steps of g[6] from the pickup distance (g[9]) towards the drop distance, and the
  -- drawn place is that, lifted. The k whose place is nearest the one read. (In its first ticks the arm is still
  -- reaching out, and a hand swinging across the screen hardly moves in x there: x alone was up to two ticks out.)
  local rp, es, da, full = g[9] or rd, g[6], g[3], g[7]
  local best_k, best_err = nil, nil
  -- (While the arm reaches out the first guess is several steps ahead: those are tried from the pickup on.)
  local reach = es > 0 and ceil(abs(rd - rp) / es) or 0
  for k = (gone <= 2 * reach + 3) and 0 or math.max(0, gone - 3), math.min(full - 1, gone + 3) do
    local left = g[8] - k * rs
    if left < 0 then
      left = 0
    end
    local r = rd
    if es > 0 and abs(rd - rp) > es * k then
      r = rp + (rd > rp and 1 or -1) * es * k
    end
    local lift = LIFT * abs(sin(TAU * left))
    for side = 1, 2 do
      local ang = TAU * (da + (side == 1 and left or -left))
      local ex, ey = r * math.cos(ang) - x, r * sin(ang) - lift - y
      local err = ex * ex + ey * ey
      if not best_err or err < best_err then
        best_k, best_err = k, err
      end
    end
  end
  if not best_k then
    best_k = math.max(0, math.min(full - 1, gone))
  end
  return math.max(1, full - best_k)
end

local function geometry(a)
  local g = a.hg
  if g == nil then
    local ok, got = pcall(read_geometry, a[1])
    g = ok and got or false
    a.hg = g
  end
  return g
end

-- What the hand holds and where it is: item id, count, quality level, x, y (nil: nothing, or it can't be read).
local function read_hand(e)
  local stack = e.held_stack
  if not stack.valid_for_read then
    return nil
  end
  local q = stack.quality
  local p = e.held_stack_position
  return registry.item_id(stack.name), stack.count, q and q.level or 0, p.x, p.y, stack.name
end

local function push(b, kind, unit, tick, v1, v2, v3, v4, v5, v6, v7, v8)
  local q = b.hq
  if not q then
    q = {}
    b.hq, b.hqt = q, game.tick
  end
  local n = #q
  q[n + 1], q[n + 2], q[n + 3], q[n + 4], q[n + 5], q[n + 6] = kind, unit, tick, v1 or 0, v2 or 0, v3 or 0
  q[n + 7], q[n + 8], q[n + 9], q[n + 10], q[n + 11] = v4 or 0, v5 or 0, v6 or 0, v7 or 0, v8 or 0
  count("hand_records")
end

-- The records waiting sent (belt_sim.tick, for the client whose turn it is): with the update's own parts (force), so
-- they share its datagram, or once the oldest has waited HOLD ticks.
local HOLD = 6
function M.flush(b, force)
  local q = b.hq
  if not q or not (force or game.tick - (b.hqt or 0) >= HOLD) then
    return
  end
  b.hq, b.hqt = nil, nil
  if #q == 0 or not storage.f3d.client then
    return
  end
  local bytes = transport.send_groups("hsw", q, WIDTH, PER) or 0
  count("hand_bytes", bytes)
end

local function pressure()
  local g = storage.f3d_gov
  return g and g.p or 0
end

-- Whether a read of this actor's belt (put: its drop belt; else its pickup belt) is due now: never while the pressure
-- is at hand_p or more, else every hand_verify ticks, stretched by the pressure, while the update has room.
local function verify_due(b, a, put, now)
  local last = put and a.hv or a.tv
  local every = math.max(0, tonumber(O.hand_verify) or 0)
  local p = pressure()
  if p >= (tonumber(O.hand_p) or 6) then
    if not last or now - last >= every then
      count("hand_skip_pressure")
    end
    return false
  end
  if last and now - last < every * (1 + p) then
    return false
  end
  if not H.extra_left(b) then
    count("hand_skip_budget")
    return false
  end
  return true
end

-- The newest item of the kind the hand put, on its drop belt: line, place (1/256), or nil.
local function newest(b, u, name)
  local rec = b.belts[u]
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return nil
  end
  local lines = H.lines_of(belt, u)
  local top, line, pos = -1, nil, nil
  for i = 1, #lines do
    local ok, contents = pcall(lines[i].get_detailed_contents)
    if ok then
      for _, it in pairs(contents) do
        local id = it.unique_id
        if id > top and it.stack.name == name then
          top, line, pos = id, i, floor(it.position * 256 + 0.5)
        end
      end
    end
  end
  return line, pos, belt
end

local function belt_step(belt)
  local ok, v = pcall(function() return belt.prototype.belt_speed end)
  return ok and v and v * 256 or 8
end

-- A put read for verification: was the item where its swing said? The spot is learned from the first one seen.
local function judge(b, a, hs, now)
  local line, pos, belt = newest(b, a[3], hs[6])
  if not line then
    count("hand_v_unseen")
    if a.sp == nil then
      a.sn = (a.sn or 0) + 1
      if a.sn >= 3 then
        a.sp = false
      end
    end
    cert_miss(b, a[3])
    return
  end
  -- (A lane's places count down as its items move on.)
  local at = pos + belt_step(belt) * (now - hs[1])
  local sp = a.sp
  if sp == false then
    count("hand_v_unjudged")
    cert_miss(b, a[3])
    return
  end
  if not sp then
    if at >= -NEAR and at <= 256 + NEAR then
      a.sp = { line, floor(at + 0.5) }
      count("hand_learned")
    else
      count("hand_v_unseen")
      a.sn = (a.sn or 0) + 1
      if a.sn >= 3 then
        a.sp = false
      end
      cert_miss(b, a[3])
    end
    return
  end
  local off = abs(at - sp[2])
  if line == sp[1] and off <= EXACT then
    count("hand_v_right")
  elseif line == sp[1] and off <= NEAR then
    count("hand_v_near")
  else
    count("hand_v_wrong")
    -- (The spot may have changed: a belt turned or replaced under the hand. Learned again from the next one.)
    a.sp = nil
    cert_miss(b, a[3])
  end
end

-- (H.acted) An inserter's hand holds more (took) or less (put) than at its check dt ticks ago. Returns whether the
-- read of its pickup belt and of its drop belt is left out (the hand's record says it).
function M.acted(b, a, took, put, dt)
  local e = a[1]
  local unit = e.unit_number
  local now = game.tick
  local skip_take, skip_put = false, false
  if took then
    local ok, item, n, ql, hx, hy, name = pcall(read_hand, e)
    if not ok or not item then
      a.hs = nil
      cert_miss(b, a[2])
      cert_miss(b, a[3])
      return false, false
    end
    local had = a.hs and a.hs[3] or 0
    if a[2] and O.hand_takes ~= false then
      -- (uid 0: which item went isn't known without reading the lane; a read names it by its absence.)
      push(b, TAKE, unit, now, item, math.max(1, n - had), ql, dt, a[2], 0, 0, 0)
      count("hand_takes")
      if verify_due(b, a, false, now) then
        a.tv = now
        count("hand_take_reads")
      else
        skip_take = true
        count("hand_skip_take")
      end
    end
    if a[3] then
      local g = geometry(a)
      if g then
        local left = M.left(g, hx, hy, a[2] and true or false)
        local sp = a.sp
        -- {landing tick, item, count, quality, blocked told, name, first landed, times forecast again}
        a.hs = { now + left, item, n, ql, false, name, false }
        push(b, SWING, unit, now, item, n, ql, left, a[3], sp and sp[1] or 0, sp and sp[2] or -1, math.max(0, g[7] - left))
        count("hand_swings")
      else
        a.hs = nil
        cert_miss(b, a[3])
      end
    end
  end
  if put and a[3] then
    local hs = a.hs
    if not hs then
      -- (A put with no swing known: the hand was holding when the actor was listed. Read as before.)
      count("hand_put_unknown")
      cert_miss(b, a[3])
      return skip_take, false
    end
    local land = hs[1]
    local okc, cur = pcall(function()
      local st = e.held_stack
      return st.valid_for_read and st.count or 0
    end)
    cur = okc and cur or 0
    local on_time = hs[7] or (not hs[5] and land > now - dt and land <= now)
    if on_time then
      if not hs[7] and (a.sp == nil or verify_due(b, a, true, now)) and pressure() < (tonumber(O.hand_p) or 6) then
        a.hv = now
        count("hand_put_reads")
        judge(b, a, hs, now)
      else
        skip_put = true
        count("hand_skip_put")
      end
      count(hs[7] and "hand_more" or "hand_on_time")
    else
      -- (Not as forecast: said, and read as before.)
      push(b, LANDED, unit, now, hs[2], math.max(1, hs[3] - cur), hs[4], dt, a[3], 0, 0, 0)
      count(hs[5] and "hand_late" or (land > now and "hand_early" or "hand_missed"))
      a.hv = now
      cert_miss(b, a[3])
    end
    hs[7] = true
    hs[3] = cur
    if cur <= 0 then
      a.hs = nil
    end
  end
  return skip_take, skip_put
end

-- (actor_check) The hand holds what it held at its last check. Before its landing tick: nothing (no read). At it or
-- past it: the hand is looked at once more. Still on its way (a stack hand that waited for more items before it
-- swung, a swing slowed by low power): forecast again from where it is, a swing record that replaces the one before,
-- REFORECASTS times at most; at its drop end: the lane is blocked, said once.
local REFORECASTS = 3
function M.idle(b, a, v, now)
  local hs = a.hs
  if not hs or hs[5] or hs[7] or v <= 0 or now < hs[1] then
    return
  end
  local g = a.hg
  if g and (hs[8] or 0) < REFORECASTS then
    local ok, p = pcall(function() return a[1].held_stack_position end)
    if ok and p then
      local left = M.left(g, p.x, p.y, a[2] and true or false)
      if left >= 2 then
        hs[1], hs[8] = now + left, (hs[8] or 0) + 1
        local sp = a.sp
        push(b, SWING, a[1].unit_number, now, hs[2], v, hs[4], left, a[3] or 0, sp and sp[1] or 0, sp and sp[2] or -1,
          math.max(0, g[7] - left))
        count("hand_reforecast")
        return
      end
    end
  end
  hs[5] = true
  push(b, BLOCKED, a[1].unit_number, now, hs[2], v, hs[4], now - hs[1], a[3] or 0, 0, 0, 0)
  count("hand_blocked")
  cert_miss(b, a[3])
end

-- (actor_check) The actor is gone with a swing under way.
function M.gone(b, a, unit)
  if a.hs then
    a.hs = nil
    push(b, GONE, unit, game.tick)
    count("hand_gone")
  end
end

return M
