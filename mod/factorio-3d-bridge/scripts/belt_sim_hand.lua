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
local perf = require("scripts.perf")
local obs_cache = require("scripts.obs_cache")
local ok_cd, cd_mod = pcall(require, "scripts.change_detect")
local change_detect = ok_cd and type(cd_mod) == "table" and cd_mod or nil

local M = {}
local H, B = nil, nil
local O = options.O

local function hand034()
  return O.opt_034_master ~= false and O.hand_geom_034 == true
end

local function obs034()
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.obs_cache_034 == true
end

local function circuit034()
  local f = perf.F
  return f ~= nil and f.opt_034_master == true and f.circuit_ev_034 == true
end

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
local HAND_BACKOFF = { 180, 600, 1800, 3600 }
local CONF_HIGH = 850
local CONF_CB_CAP = 200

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

local function get_cb(e)
  return e.get_control_behavior()
end

local function get_override(e)
  return e.inserter_stack_size_override
end

local function get_belt_stack_ov(e)
  return e.belt_stack_size_override
end

local PROTO_MAX_STACK = {}
-- (Read once a tick: a script or a command changes it with no event, and a peer that joined since would read the new one.)
local FORCE_STACK_BONUS = {}
local force_bonus_t = -1

local function get_max_belt_stack(proto)
  return proto.max_belt_stack_size
end

local function max_belt_stack_of(e)
  if not (e and e.valid) then
    return 1
  end
  local ename = e.name
  local cached = ename and PROTO_MAX_STACK[ename] or nil
  if cached ~= nil then
    return cached
  end
  local ok_p, pm = pcall(get_max_belt_stack, e.prototype)
  local val = (ok_p and type(pm) == "number" and pm > 0) and floor(pm) or 1
  if ename then
    PROTO_MAX_STACK[ename] = val
  end
  return val
end

local function get_force_stack_bonus(f)
  return f.belt_stack_size_bonus
end

local function belt_stack_cap(e)
  local mx = max_belt_stack_of(e)
  if mx <= 1 then
    return 1
  end
  local ok_ov, ov = pcall(get_belt_stack_ov, e)
  if ok_ov and type(ov) == "number" and ov > 0 then
    return math.max(1, math.min(mx, floor(ov)))
  end
  if force_bonus_t ~= game.tick then
    force_bonus_t = game.tick
    for k in pairs(FORCE_STACK_BONUS) do
      FORCE_STACK_BONUS[k] = nil
    end
  end
  local f = e.force
  local fidx = f and f.index or nil
  local bval = fidx and FORCE_STACK_BONUS[fidx] or nil
  if bval == nil then
    local ok_f, bonus = pcall(get_force_stack_bonus, f)
    bval = (ok_f and type(bonus) == "number" and bonus > 0) and floor(bonus) or 0
    if fidx then
      FORCE_STACK_BONUS[fidx] = bval
    end
  end
  local cap = 1 + bval
  return math.max(1, math.min(mx, cap))
end

local function get_mirroring(e)
  return e.mirroring
end

local function get_belt_shape(e)
  return e.belt_shape
end

local function call_insert_spec(belt, pos, mirror)
  return belt.get_item_insert_specification(pos, mirror)
end

local function call_can_insert_at(line, lp)
  return line.can_insert_at(lp)
end

local function get_target_cnt(e)
  return e.inserter_target_pickup_count
end

local function get_status(e)
  return e.status
end

local function get_held_pos(e)
  return e.held_stack_position
end

local function stack_cap(e)
  local ok_o, ov = pcall(get_override, e)
  if ok_o and ov and ov > 0 then
    return ov
  end
  local ok_t, tc = pcall(get_target_cnt, e)
  if ok_t and tc and tc > 0 then
    return tc
  end
  return 1
end
M.stack_cap = stack_cap

local function is_brownout(b, a)
  return H and H.anchor and H.anchor.is_pnet_brownout and H.anchor.is_pnet_brownout(b, a) or false
end

local function check_cb(a)
  local use_cd = (circuit034() and change_detect ~= nil and change_detect.cb_kind ~= nil) and true or false
  if (a.has_cb == nil or a.cb_cd ~= use_cd) and a[1] and a[1].valid then
    a.cb_cd = use_cd
    if use_cd then
      local ok, kind = pcall(change_detect.cb_kind, a[1])
      if ok and (kind == "none" or kind == "readonly") then
        a.has_cb = false
      elseif ok and (kind == "circuit" or kind == "logistic") then
        a.has_cb = true
      else
        local ok_cb, cb = pcall(get_cb, a[1])
        a.has_cb = (ok_cb and cb ~= nil) or false
      end
    else
      local ok, cb = pcall(get_cb, a[1])
      a.has_cb = (ok and cb ~= nil) or false
    end
  end
  return a.has_cb == true
end

local function rise_conf(b, a, delta)
  if is_brownout(b, a) then
    a.conf = 0
    return
  end
  local cap = check_cb(a) and CONF_CB_CAP or 1000
  a.conf = math.min(cap, (a.conf or 0) + (delta or 150))
end

local function drop_conf(a)
  a.conf = 0
  a.vstep = 0
end

-- The inserter's own numbers, read once an actor: {x, y, the drop point's turn, its distance, rotation speed,
-- extension speed, the whole leg from the pickup point, its turn, the pickup point's distance, pickup x, pickup y,
-- drop x, drop y, mirroring}.
local function read_geometry(e)
  local q, d, pk, proto = e.position, e.drop_position, e.pickup_position, e.prototype
  local dx, dy = d.x - q.x, d.y - q.y
  local qual = e.quality
  local g = { q.x, q.y, atan2(dy, dx) / TAU, sqrt(dx * dx + dy * dy), proto.get_inserter_rotation_speed(qual),
    proto.get_inserter_extension_speed(qual), 0 }
  local px, py = pk.x - q.x, pk.y - q.y
  g[8] = abs(wrap(atan2(py, px) / TAU - g[3]))
  g[9] = sqrt(px * px + py * py)
  g[7] = math.max(part(g[8], g[5]), part(abs(g[4] - g[9]), g[6]))
  g[10], g[11] = pk.x, pk.y
  g[12], g[13] = d.x, d.y
  local ok_m, mirror = pcall(get_mirroring, e)
  g[14] = (ok_m and mirror == true) or false
  return g
end

local SPEC_CAP = 8192
local GEN_CAP = 65536
local G = {
  specs = {},
  specs_n = 0,
  spec_ring_si = {},
  spec_ring_u = {},
  spec_ring_pos = 0,
  ggen = {},
  ggen_n = 0,
  surf_gen = {},
  global_gen = 0,
  pos = { x = 0, y = 0 },
}

local function clear_actors_hg(actors, surface_index, unit)
  if not actors then
    return
  end
  if unit ~= nil then
    local a = actors[unit]
    if a then
      a.hg = nil
    end
    return
  end
  for _, a in pairs(actors) do
    if a then
      a.hg = nil
    end
  end
end

local function clear_stored_hg(surface_index, unit)
  if not storage then
    return
  end
  local s0 = storage.f3d
  local b0 = s0 and s0.bs
  if b0 and b0.actors then
    if surface_index == nil or b0.si == nil or b0.si == surface_index then
      clear_actors_hg(b0.actors, surface_index, unit)
    end
  end
  local extra = storage.f3d_extra
  if extra then
    local ports = {}
    for port in pairs(extra) do
      ports[#ports + 1] = port
    end
    if #ports > 1 then
      table.sort(ports)
    end
    for i = 1, #ports do
      local st = extra[ports[i]]
      local b = st and st.bs
      if b and b ~= b0 and b.actors then
        if surface_index == nil or b.si == nil or b.si == surface_index then
          clear_actors_hg(b.actors, surface_index, unit)
        end
      end
    end
  end
end

local function geom_gen_of(si, unit)
  local gb = G.ggen[si]
  return G.global_gen + (G.surf_gen[si] or 0) + (gb and gb[unit] or 0)
end

function M.invalidate_geometry(surface_index, unit)
  clear_stored_hg(surface_index, unit)
  if surface_index == nil and unit == nil then
    G.global_gen = G.global_gen + 1
    FORCE_STACK_BONUS = {}
    G.specs = {}
    G.specs_n = 0
    G.spec_ring_si, G.spec_ring_u, G.spec_ring_pos = {}, {}, 0
    G.surf_gen = {}
    G.ggen = {}
    G.ggen_n = 0
    return
  end
  if surface_index == nil then
    for _, sb in pairs(G.specs) do
      if sb[unit] ~= nil then
        G.specs_n = math.max(0, G.specs_n - 1)
        sb[unit] = nil
      end
    end
    for _, gb in pairs(G.ggen) do
      if gb[unit] ~= nil then
        gb[unit] = gb[unit] + 1
      end
    end
    G.global_gen = G.global_gen + 1
    return
  end
  if unit == nil then
    local sb = G.specs[surface_index]
    if sb then
      local cnt = 0
      for _ in pairs(sb) do cnt = cnt + 1 end
      G.specs_n = math.max(0, G.specs_n - cnt)
      G.specs[surface_index] = nil
    end
    G.surf_gen[surface_index] = (G.surf_gen[surface_index] or 0) + 1
    return
  end
  local sb = G.specs[surface_index]
  if sb and sb[unit] ~= nil then
    sb[unit] = nil
    G.specs_n = math.max(0, G.specs_n - 1)
  end
  if G.ggen_n >= GEN_CAP then
    G.global_gen = G.global_gen + 1
    G.ggen = {}
    G.ggen_n = 0
  end
  local gb = G.ggen[surface_index]
  if not gb then
    gb = {}
    G.ggen[surface_index] = gb
  end
  if gb[unit] == nil then
    G.ggen_n = G.ggen_n + 1
  end
  gb[unit] = (gb[unit] or 0) + 1
end

if change_detect and change_detect.register_geom_listener then
  change_detect.register_geom_listener(M.invalidate_geometry)
end

local function drop_spec(b, belt, belt_u, drop_x, drop_y, mirror)
  if not (belt and belt.valid and belt_u and drop_x ~= nil and drop_y ~= nil) then
    return nil, nil
  end
  local si = (b and b.si) or (belt.surface and belt.surface.index) or 0
  local rec = b and b.belts and b.belts[belt_u] or nil
  local tgen = rec and rec._tgen or 0
  local mgen = obs034() and obs_cache.mutation_gen(si, belt_u) or 0
  local ggen = geom_gen_of(si, belt_u)
  local m = mirror == true
  local sb = G.specs[si]
  local list = sb and sb[belt_u]
  if list then
    if list.belt ~= belt or list.tgen ~= tgen or list.mgen ~= mgen or list.ggen ~= ggen then
      sb[belt_u] = nil
      G.specs_n = math.max(0, G.specs_n - 1)
      list = nil
    else
      for k = 1, #list do
        local ent = list[k]
        if ent.dx == drop_x and ent.dy == drop_y and ent.m == m then
          if ent.ok then
            return ent.li, ent.lp
          end
          return nil, nil
        end
      end
    end
  end
  G.pos.x, G.pos.y = drop_x, drop_y
  local ok, li, lp = pcall(call_insert_spec, belt, G.pos, m)
  local valid_spec = ok and type(li) == "number" and li >= 1 and type(lp) == "number"
  if not sb then
    sb = {}
    G.specs[si] = sb
  end
  if not list then
    G.spec_ring_pos = (G.spec_ring_pos % SPEC_CAP) + 1
    local old_si = G.spec_ring_si[G.spec_ring_pos]
    local old_u = G.spec_ring_u[G.spec_ring_pos]
    local ob = old_si ~= nil and G.specs[old_si]
    if ob and old_u ~= nil and ob[old_u] ~= nil then
      ob[old_u] = nil
      G.specs_n = math.max(0, G.specs_n - 1)
    end
    G.spec_ring_si[G.spec_ring_pos] = si
    G.spec_ring_u[G.spec_ring_pos] = belt_u
    list = { belt = belt, tgen = tgen, mgen = mgen, ggen = ggen }
    sb[belt_u] = list
    G.specs_n = G.specs_n + 1
  end
  if #list < 8 then
    list[#list + 1] = { dx = drop_x, dy = drop_y, m = m, ok = valid_spec, li = valid_spec and li or nil, lp = valid_spec and lp or nil }
  end
  if valid_spec then
    return li, lp
  end
  return nil, nil
end
M.drop_spec = drop_spec

-- The ticks left until the hand at (hx, hy) (held_stack_position) is at its drop point. The drawn place's x is the
-- hand's true x; its y is drawn lifted mid-swing, so the true y is taken from the drop distance (the arm is at it a
-- few ticks into the swing) with the sign whose lift fits best. Measured: equal to the game on every tick of a swing
-- for the base inserters; exact for a pickup off a belt via atan2 + radial extension.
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
  local rd, rs, es = g[4], g[5], g[6] or 0
  if off_belt or rs <= 0 or g[7] <= 0 then
    -- (A pickup off a belt starts where the item was: direct angle via atan2 + radial extension.)
    local d_ang = abs(wrap(atan2(y, x) / TAU - g[3]))
    local d_ext = abs(sqrt(x * x + y * y) - rd)
    local rot_t = rs > 0 and part(d_ang, rs) or 0
    local ext_t = es > 0 and part(d_ext, es) or 0
    return math.max(1, rot_t, ext_t)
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

function M.leg_full(a)
  local g = geometry(a)
  return g and g[7] or 0
end

local function in_pickup_zone(e, g, hx, hy, prev_hp)
  local ok_s, st = pcall(get_status, e)
  local es = defines and defines.entity_status
  if ok_s and es then
    if es.waiting_for_more_items and st == es.waiting_for_more_items then
      return true
    end
    if es.working and st == es.working and prev_hp then
      if abs(hx - prev_hp[5]) + abs(hy - prev_hp[6]) > 0.05 then
        return false
      end
    end
  end
  if g and g[10] and g[11] then
    local dx, dy = hx - g[10], hy - g[11]
    if dx * dx + dy * dy <= 0.36 then
      if prev_hp and game.tick - prev_hp[7] >= 2 then
        return false
      end
      return true
    end
  end
  return false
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

local function push_swing(b, e, unit, now, item, n, ql, left, belt, line, place, since)
  push(b, SWING, unit, now, item, n, ql, left, belt, line, place, since)
  local bs = belt_stack_cap(e)
  if bs > 1 then
    local hbs = b.hbs
    if not hbs then
      hbs = {}
      b.hbs = hbs
    end
    hbs[unit] = bs
  end
end

-- The records waiting sent (belt_sim.tick, for the client whose turn it is): with the update's own parts (force), so
-- they share its datagram, or once the oldest has waited HOLD ticks.
local HOLD = 6
function M.flush(b, force)
  local q = b.hq
  if not q or not (force or game.tick - (b.hqt or 0) >= HOLD) then
    return
  end
  local hbs = b.hbs
  b.hq, b.hqt, b.hbs = nil, nil, nil
  if #q == 0 or not storage.f3d.client then
    return
  end
  local extra = nil
  if hbs and next(hbs) ~= nil then
    local us = {}
    for u in pairs(hbs) do
      us[#us + 1] = u
    end
    table.sort(us)
    local out = {}
    for i = 1, #us do
      local u = us[i]
      out[#out + 1] = tostring(u)
      out[#out + 1] = tostring(hbs[u])
    end
    extra = ',"bs":[' .. table.concat(out, ",") .. ']'
  end
  local bytes = transport.send_groups("hsw", q, WIDTH, PER, extra) or 0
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
  if every > 0 and (a.conf or 0) >= CONF_HIGH and not check_cb(a) and not is_brownout(b, a) then
    local backoff = HAND_BACKOFF[math.min(#HAND_BACKOFF, (a.vstep or 0) + 1)]
    every = math.max(every, backoff)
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

local function belt_step(belt)
  local ok, v = pcall(function() return belt.prototype.belt_speed end)
  return ok and v and v * 256 or 8
end

local function belt_step_of(b, belt_u)
  local rec = belt_u and b.belts and b.belts[belt_u]
  local belt = rec and rec[1]
  if belt and belt.valid then
    return belt_step(belt)
  end
  return 8
end

local function drop_clear_tick(b, belt_u, land_tick, cnt)
  if not cnt or cnt <= 1 then
    return land_tick
  end
  local spd = math.max(1, belt_step_of(b, belt_u))
  return land_tick + (cnt - 1) * ceil(64 / spd)
end

local function min_lane_len(b, u, lines)
  local min_len = math.huge
  for i = 1, #lines do
    local lr = b.lanes and b.lanes[u * 8 + i]
    local len = lr and lr[9]
    if not len then
      local ok, l = pcall(function() return lines[i].line_length end)
      len = ok and l and floor(l * 256 + 0.5) or 256
    end
    if len < min_len then
      min_len = len
    end
  end
  return min_len
end

local function belt_is_curved(b, belt, belt_u)
  local rec = b and b.belts and belt_u and b.belts[belt_u]
  local sh = rec and rec[26]
  if sh == nil and belt and belt.valid and belt.type == "transport-belt" then
    local ok_s, s = pcall(get_belt_shape, belt)
    sh = ok_s and s or false
    if rec then
      rec[26] = sh
    end
  end
  return type(sh) == "string" and sh ~= "" and sh ~= "straight"
end

local function belt_is_contested(b, belt_u)
  local ba = b and ((H and H.ensure_belt_actors and H.ensure_belt_actors(b)) or b.belt_actors)
  local map = ba and belt_u and ba[belt_u]
  if not map then
    return false
  end
  local n_drop = 0
  for u in pairs(map) do
    local act = b.actors and b.actors[u]
    if act and act[3] == belt_u then
      n_drop = n_drop + 1
      if n_drop > 1 then
        return true
      end
    end
  end
  return false
end

local function drop_spec_for_actor(b, a, g)
  if not (hand034() and g and g[12] ~= nil and g[13] ~= nil and a[3]) then
    return nil, nil, nil
  end
  local rec = b and b.belts and b.belts[a[3]]
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return nil, nil, nil
  end
  local li, lp = drop_spec(b, belt, a[3], g[12], g[13], g[14])
  return li, lp, belt
end

local function swing_spot(b, a, g)
  local sp = a.sp
  if type(sp) == "table" then
    return sp[1], sp[2]
  end
  if sp == false or not hand034() then
    return 0, -1
  end
  local li, lp, belt = drop_spec_for_actor(b, a, g)
  if li and lp and belt and max_belt_stack_of(a[1]) <= 1 and not belt_is_contested(b, a[3]) and not belt_is_curved(b, belt, a[3]) then
    local lines = H and H.lines_of and H.lines_of(belt, a[3])
    if lines and lines[li] and min_lane_len(b, a[3], lines) >= 192 then
      return li, floor(lp * 256 + 0.5)
    end
  end
  return 0, -1
end

local function read_line_dc(b, belt, u, i, lines, f)
  local line = lines[i]
  local use_obs = obs034()
  local si, now, mgen
  if use_obs then
    si = (b and b.si) or (belt.surface and belt.surface.index)
    now = game and game.tick or 0
    if si and u then
      mgen = obs_cache.mutation_gen(si, u)
      local obs = obs_cache.get_line_obs(si, u, i, now, mgen)
      if obs and obs.dc and line and line.valid and #line == obs.n then
        return true, obs.dc
      end
    else
      use_obs = false
    end
  end
  local dedup = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  local unit = dedup and (u or belt.unit_number) or nil
  local key = unit and (unit * 8 + i) or nil
  local ok, contents
  if dedup then
    if H.get_dc and key then
      ok, contents = pcall(H.get_dc, key, line, f, "hand", b)
    else
      if H.count_dc_api then
        H.count_dc_api(key, "hand")
      end
      ok, contents = pcall(f and f[3] or line.get_detailed_contents)
    end
  else
    ok, contents = pcall(line.get_detailed_contents)
  end
  if ok and contents and use_obs and si and u then
    obs_cache.put_line_obs(si, u, i, now, mgen, { dc = contents, n = #contents })
  end
  return ok, contents
end

local function search_line(b, belt, u, lines, i, name)
  local dedup = O.det_split and O.det_fullread_opt and O.det_dedup_reads
  local f = dedup and H.fns and H.fns(lines, i) or nil
  local ok, contents = read_line_dc(b, belt, u, i, lines, f)
  local top, best_pos = -1, nil
  if ok and contents then
    for _, it in pairs(contents) do
      local st = it.stack
      if st and st.valid_for_read and st.name == name then
        local id = it.unique_id
        if id > top then
          top, best_pos = id, floor(it.position * 256 + 0.5)
        end
      end
    end
  end
  return top, best_pos
end

local function search_belt(belt, u, name, pos_off, b, skip_line)
  local lines = H.lines_of(belt, u)
  local top, line, pos = -1, nil, nil
  for i = 1, #lines do
    if i ~= skip_line then
      local ltop, lpos = search_line(b, belt, u, lines, i, name)
      if lpos and ltop > top then
        top, line, pos = ltop, i, lpos + pos_off
      end
    end
  end
  return top, line, pos, lines
end

-- The newest item of the kind the hand put, on its drop belt (and connected upstream/downstream pieces when len < 192):
-- line, place (1/256), belt, or nil.
local function newest(b, u, name, a, hs, now)
  local rec = b.belts[u]
  local belt = rec and rec[1]
  if not (belt and belt.valid) then
    return nil
  end
  local lines = H.lines_of(belt, u)
  local pred_li, pred_lp = nil, nil
  if a and hand034() then
    pred_li, pred_lp = drop_spec_for_actor(b, a, geometry(a))
  end
  local top, line, pos = -1, nil, nil
  local u_len = min_lane_len(b, u, lines)
  if pred_li and lines[pred_li] then
    local ptop, ppos = search_line(b, belt, u, lines, pred_li, name)
    if ppos then
      top, line, pos = ptop, pred_li, ppos
    end
    if line and u_len >= 192 and a and hs and now then
      if not belt_is_curved(b, belt, u) and not belt_is_contested(b, u) and max_belt_stack_of(a[1]) <= 1 then
        local at = pos + belt_step(belt) * (now - hs[1])
        local pred_at = pred_lp and floor(pred_lp * 256 + 0.5) or nil
        if not pred_at or abs(at - pred_at) <= NEAR then
          return line, pos, belt
        end
      end
    end
  end
  local rest_top, rest_line, rest_pos = search_belt(belt, u, name, 0, b, pred_li)
  if rest_line and rest_top > top then
    top, line, pos = rest_top, rest_line, rest_pos
  end
  if line then
    return line, pos, belt
  end
  if u_len < 192 then
    -- Short piece (curve / underground): check upstream connected piece(s) first, then downstream.
    for _, wu in ipairs(rec[8] or {}) do
      local wrec = b.belts[wu]
      if wrec and wrec[1].valid then
        local wtop, wline, wpos = search_belt(wrec[1], wu, name, u_len, b)
        if wline and wtop > top then
          top, line, pos = wtop, wline, wpos
        end
      end
    end
    if line then
      return line, pos, belt
    end
    for _, du in ipairs(rec[7] or {}) do
      local drec = b.belts[du]
      if drec and drec[1].valid then
        local dlines = H.lines_of(drec[1], du)
        local dlen = min_lane_len(b, du, dlines)
        local dtop, dline, dpos = search_belt(drec[1], du, name, -dlen, b)
        if dline and dtop > top then
          top, line, pos = dtop, dline, dpos
        end
      end
    end
  end
  return line, pos, belt
end

-- A put read for verification: was the item where its swing said? The spot is learned from the first one seen.
local function judge(b, a, hs, now)
  local line, pos, belt = newest(b, a[3], hs[6], a, hs, now)
  if not line then
    count("hand_v_unseen")
    if a.sp == nil then
      a.sn = (a.sn or 0) + 1
      if a.sn >= 3 then
        a.sp = false
      end
    end
    drop_conf(a)
    cert_miss(b, a[3])
    return
  end
  -- (A lane's places count down as its items move on.)
  local at = pos + belt_step(belt) * (now - hs[1])
  local sp = a.sp
  if sp == false then
    count("hand_v_unjudged")
    drop_conf(a)
    cert_miss(b, a[3])
    return
  end
  if not sp then
    if at >= -NEAR and at <= 256 + NEAR then
      a.sp = { line, floor(at + 0.5) }
      count("hand_learned")
      rise_conf(b, a, 150)
    else
      count("hand_v_unseen")
      a.sn = (a.sn or 0) + 1
      if a.sn >= 3 then
        a.sp = false
      end
      drop_conf(a)
      cert_miss(b, a[3])
    end
    return
  end
  local off = abs(at - sp[2])
  if line == sp[1] and off <= EXACT then
    count("hand_v_right")
    rise_conf(b, a, 150)
    if (a.conf or 0) >= CONF_HIGH then
      a.vstep = math.min(#HAND_BACKOFF - 1, (a.vstep or 0) + 1)
    end
  elseif line == sp[1] and off <= NEAR then
    count("hand_v_near")
  else
    count("hand_v_wrong")
    -- (The spot may have changed: a belt turned or replaced under the hand. Learned again from the next one.)
    a.sp = nil
    drop_conf(a)
    cert_miss(b, a[3])
  end
end

-- A hand that holds less than at its last look, but something: put down one by one (it is at its drop end), or emptied
-- and filled again since (it is at its pickup end): then what it holds now is a take, said here. Returns that count.
local function refilled(b, a, dt, now)
  if not a[2] or O.hand_held == false or O.hand_takes == false then
    return 0
  end
  local g = geometry(a)
  local ok, item, n, ql, hx, hy, name = pcall(read_hand, a[1])
  if not (g and ok and item) then
    return 0
  end
  local px, py, dx, dy = hx - g[10], hy - g[11], hx - g[12], hy - g[13]
  if px * px + py * py >= dx * dx + dy * dy then
    return 0
  end
  push(b, TAKE, a[1].unit_number, now, item, n, ql, dt, a[2], 0, 0, 0)
  count("hand_takes")
  count("hand_refilled")
  a.hc, a.hi = n, item
  if a[3] then
    a.hp = { item, n, ql, name, hx, hy, now }
  end
  return n
end

-- (H.acted) An inserter's hand holds more (took) or less (put) than at its check dt ticks ago. Returns whether the
-- read of its pickup belt and of its drop belt is left out (the hand's record says it). `was`: what the hand held at
-- that check, whatever it puts into (nil: not known there, then what the last call here saw, a.hc).
function M.acted(b, a, took, put, dt, was)
  local e = a[1]
  local unit = e.unit_number
  local now = game.tick
  local skip_take, skip_put = false, false
  if took then
    a.ret_t = nil
    local ok, item, n, ql, hx, hy, name = pcall(read_hand, e)
    if not ok or not item then
      a.hs = nil
      a.hp = nil
      a.hc = nil
      drop_conf(a)
      cert_miss(b, a[2])
      cert_miss(b, a[3])
      return false, false
    end
    local had = (a.hp and a.hp[2]) or (a.hs and a.hs[3]) or 0
    if O.hand_held ~= false then
      -- (hp and hs are kept only for a hand that puts onto a belt. One that fills a machine said its whole hand again
      -- at every look within a swing: 8, then 12, for 12.)
      had = was or a.hc or had
      if had >= n or (had > 0 and a.hi and a.hi ~= item) then
        had = 0 -- (No more than before, or another item: the hand was emptied and filled again in between.)
      end
    end
    a.hc, a.hi = n, item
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
        local cap = a[2] and stack_cap(e) or 1
        if a[2] and cap > 1 and n < cap and in_pickup_zone(e, g, hx, hy, a.hp) then
          a.hp = { item, n, ql, name, hx, hy, a.hp and a.hp[7] or now }
          a.hs = nil
        else
          a.hp = nil
          local left = M.left(g, hx, hy, a[2] and true or false)
          local sp_l, sp_p = swing_spot(b, a, g)
          local clr = drop_clear_tick(b, a[3], now + left, n)
          -- {landing tick, item, count, quality, blocked told, name, first landed, times forecast again, drop clear tick, failed/voided}
          a.hs = { now + left, item, n, ql, false, name, false, 0, clr, false }
          push_swing(b, e, unit, now, item, n, ql, left, a[3], sp_l, sp_p, math.max(0, g[7] - left))
          count("hand_swings")
        end
      else
        a.hs = nil
        a.hp = nil
        drop_conf(a)
        cert_miss(b, a[3])
      end
    end
  end
  if put and a[3] then
    a.hp = nil
    local hs = a.hs
    if not hs then
      -- (A put with no swing known: the hand was holding when the actor was listed. Read as before.)
      count("hand_put_unknown")
      drop_conf(a)
      cert_miss(b, a[3])
      return skip_take, false
    end
    local land = hs[1]
    local okc, cur = pcall(function()
      local st = e.held_stack
      return st.valid_for_read and st.count or 0
    end)
    cur = okc and cur or 0
    a.hc = cur
    if cur > 0 and refilled(b, a, dt, now) > 0 then
      cur = 0 -- (All of the swing before is down.)
    end
    local on_time = (not hs[5] and not hs[10]) and (hs[7] or (land > now - dt and land <= now))
    if on_time then
      if not hs[7] then
        rise_conf(b, a, 150)
      end
      local has_spot = type(a.sp) == "table"
      local under_p = pressure() >= (tonumber(O.hand_p) or 6)
      if not hs[7] and verify_due(b, a, true, now) then
        a.hv = now
        count("hand_put_reads")
        judge(b, a, hs, now)
      elseif has_spot or under_p then
        skip_put = true
        count("hand_skip_put")
      end
      count(hs[7] and "hand_more" or "hand_on_time")
    else
      -- (Not as forecast: said, and read as before.)
      hs[10] = true
      push(b, LANDED, unit, now, hs[2], math.max(1, hs[3] - cur), hs[4], dt, a[3], 0, 0, 0)
      count(hs[5] and "hand_late" or (land > now and "hand_early" or "hand_missed"))
      a.hv = now
      drop_conf(a)
      cert_miss(b, a[3])
    end
    hs[7] = true
    hs[3] = cur
    if cur <= 0 then
      a.hs = nil
      if on_time then
        local lf = M.leg_full(a)
        if lf > 1 then
          a.ret_t = now + lf - 1
        end
      end
    end
  elseif put and not a[3] then
    -- Put into machine/chest: hand returned if empty.
    a.hp = nil
    local okc, cur = pcall(function()
      local st = e.held_stack
      return st.valid_for_read and st.count or 0
    end)
    a.hc = okc and cur or nil
    if okc and cur > 0 then
      refilled(b, a, dt, now)
    end
    if okc and cur == 0 then
      local lf = M.leg_full(a)
      if lf > 1 then
        a.ret_t = now + lf - 1
      end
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
  if a.hp and v > 0 then
    local g = geometry(a)
    local ok, p = pcall(get_held_pos, a[1])
    if ok and p then
      if in_pickup_zone(a[1], g, p.x, p.y, a.hp) then
        return
      end
      local hp = a.hp
      a.hp = nil
      if a[3] and g then
        local left = M.left(g, p.x, p.y, a[2] and true or false)
        local sp_l, sp_p = swing_spot(b, a, g)
        local clr = drop_clear_tick(b, a[3], now + left, v)
        a.hs = { now + left, hp[1], v, hp[3], false, hp[4], false, 0, clr, false }
        push_swing(b, a[1], a[1].unit_number, now, hp[1], v, hp[3], left, a[3], sp_l, sp_p,
          math.max(0, g[7] - left))
        count("hand_swings")
      end
      return
    end
  end
  local hs = a.hs
  if not hs or hs[5] or hs[7] or v <= 0 or now < hs[1] then
    return
  end
  local g = geometry(a)
  if g and (hs[8] or 0) < REFORECASTS then
    local ok, p = pcall(get_held_pos, a[1])
    if ok and p then
      local left = M.left(g, p.x, p.y, a[2] and true or false)
      if left >= 2 then
        hs[1], hs[8] = now + left, (hs[8] or 0) + 1
        hs[9] = drop_clear_tick(b, a[3], hs[1], v)
        local sp_l, sp_p = swing_spot(b, a, g)
        push_swing(b, a[1], a[1].unit_number, now, hs[2], v, hs[4], left, a[3] or 0, sp_l, sp_p,
          math.max(0, g[7] - left))
        count("hand_reforecast")
        drop_conf(a)
        return
      end
      if hand034() and (hs[8] or 0) == 0 and max_belt_stack_of(a[1]) <= 1 then
        local li, lp, belt = drop_spec_for_actor(b, a, g)
        if li and lp and belt then
          local lines = H and H.lines_of and H.lines_of(belt, a[3])
          local line = lines and lines[li]
          if line and line.valid and min_lane_len(b, a[3], lines) >= 192 and not belt_is_curved(b, belt, a[3]) then
            local ok_st, st = pcall(get_status, a[1])
            local es = defines and defines.entity_status
            if ok_st and es and st == es.working then
              local ok_ins, can = pcall(call_can_insert_at, line, lp)
              count("hand_can_insert_probes")
              if ok_ins and can == true then
                hs[1], hs[8] = now + 1, 1
                hs[9] = drop_clear_tick(b, a[3], hs[1], v)
                local sp_l, sp_p = swing_spot(b, a, g)
                push_swing(b, a[1], a[1].unit_number, now, hs[2], v, hs[4], 1, a[3] or 0, sp_l, sp_p,
                  math.max(0, g[7] - 1))
                count("hand_reforecast")
                drop_conf(a)
                return
              end
            end
          end
        end
      end
    end
  end
  hs[5] = true
  push(b, BLOCKED, a[1].unit_number, now, hs[2], v, hs[4], now - hs[1], a[3] or 0, 0, 0, 0)
  count("hand_blocked")
  drop_conf(a)
  cert_miss(b, a[3])
end

-- Predicts landing tick for actor_swing_sleep even when hsw is not emitted (no hp or inside live_radius).
function M.predict_land(b, a, now)
  if a.hp then
    return nil
  end
  if a.hs then
    if a.hs[5] or a.hs[10] then
      return nil
    end
    if a.hs[7] then
      return (a.hs[9] and a.hs[9] > now) and a.hs[9] or nil
    end
    return (a.hs[1] and a.hs[1] > now) and a.hs[1] or nil
  end
  local e = a[1]
  if not (e and e.valid) then
    return nil
  end
  local g = geometry(a)
  if not g then
    return nil
  end
  local ok, p = pcall(get_held_pos, e)
  if not (ok and p) then
    return nil
  end
  local left = M.left(g, p.x, p.y, a[2] and true or false)
  return now + left
end

function M.on_bre(b, belt_u)
  if not (b and b.actors and belt_u) then
    return
  end
  local ba = H.ensure_belt_actors and H.ensure_belt_actors(b) or b.belt_actors
  if ba then
    local map = ba[belt_u]
    if not map then
      return
    end
    for u in pairs(map) do
      local a = b.actors[u]
      if a and (a[2] == belt_u or a[3] == belt_u) then
        drop_conf(a)
      end
    end
    return
  end
  if not b.alist then
    return
  end
  for _, u in ipairs(b.alist) do
    local a = b.actors[u]
    if a and (a[2] == belt_u or a[3] == belt_u) then
      drop_conf(a)
    end
  end
end

function M.invalidate_force_bonuses()
  FORCE_STACK_BONUS = {}
end

function M.invalidate_actor(b, u)
  local a = b and b.actors and b.actors[u]
  if a then
    drop_conf(a)
    a.has_cb = nil
    a.cb_cd = nil
    a.hg = nil
    a.ret_t = nil
  end
end

function M.covered(b, actor_u)
  if not M.on() or not b or not b.actors then
    return false
  end
  local a = b.actors[actor_u]
  if not a or a[4] then
    return false
  end
  if a.hg == false or a.sp == false or check_cb(a) then
    return false
  end
  if is_brownout(b, a) then
    return false
  end
  return (a.conf or 0) >= CONF_HIGH
end

-- (actor_check) The actor is gone with a swing under way.
function M.gone(b, a, unit)
  a.hp = nil
  a.ret_t = nil
  if a.hs then
    a.hs = nil
    push(b, GONE, unit, game.tick)
    count("hand_gone")
  end
end

return M
