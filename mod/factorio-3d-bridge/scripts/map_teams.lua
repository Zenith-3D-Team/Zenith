-- What a client may be told of other teams (docs/decisions/MAP-OTHER-FORCES.md, VIEW-OTHER-FORCES.md): on a
-- server with more than one force, a Zenith player gets no more of another team than Factorio would show them.
--
-- "Another team" is any force but the client's own, `neutral`, and the biters' `enemy` (unless a player is on it).
-- With no such force every function here returns after one flag, read once a tick (M.on).
--
-- In sight: a chunk Factorio says is visible (is_chunk_visible), one within NEAR chunks of a Zenith character of the
-- force, one a working radar or a roboport of the force covers, or one of the force's own platform; and what a
-- friend that shares its chart sees. A headless server with no player reveals nothing itself, so the bridge's own
-- cover is worked out here too.
--
-- Memory: what the force last saw of other teams' buildings, by chunk, in storage.f3d_team_seen[force name]: what
-- stood there, where and which way it faced. The map, the 3D view and the far view draw it out of sight. It is
-- looked at again when Factorio charts the chunk, when a building there changes in sight, and when a map picture
-- or a chunk is made in sight.
--
-- Multiplayer: storage must be the same on every peer. The plain functions read the game as it is and may decide
-- what goes in storage or the outbox, but only from code every peer runs. With `loose` they may use module-local
-- caches (roboports' coverage a second or two old): only for what is sent at once.
--
-- Unknown ground (perf.lua chart_gate, docs/decisions/GROUND-NOT-EXPLORED.md), with one team too: a chunk the force has
-- not charted and doesn't see now. It is sent once it is explored, and generated only round who explores it.

local registry = require("scripts.registry")
local perf = require("scripts.perf")
local budget = require("scripts.budget")
local nests = require("scripts.nests")

local M = {}

-- What was done, since loading (tests).
M.counts = { looks = 0, hidden = 0, evicted = 0, learnt = 0 }

local CHUNK = 32
local NEAR = 2             -- chunks round a character it sees (5 x 5, as Factorio's players)
M.NEAR = NEAR
local LOOK_AGAIN = 1200    -- ticks before a chunk charted again is looked at again, nothing known to have changed
local LATE = 60            -- ticks a waiting look may be late and still count as what was seen then
local LOOKS_PER_TICK = 8
local LOOK_SHARE = 0.3
local QUEUE_MAX = 4096
local BOOK_MAX = 8192      -- chunks remembered for a force
local SEEN_KEPT = 600      -- ticks before the table of chunks looked up is begun afresh (it holds no more than that)
local MARGIN = 32          -- tiles round the chunk a remembered building's middle may lie in
local XY = 32768           -- (x and y in 1/256 tile, 15 bits each)
local HALF = 32768         -- chunk coordinates' offset in a key made of one number
local CLEAR_LEAST = 128    -- tiles round the camera the lists of what is near it reach at least (the live inserters)
local CLEAR_MARGIN = 64    -- and past that (lightning's rods, spiders' legs)
local CLEAR_PIP = 8        -- the small second view's movers are looked for again once it moved this far (movers.lua)
local CLEAR_TICKS = 60     -- how often that ground is looked at again
local AREA_CHUNKS = 4500   -- chunks of an area looked at one by one (a planner's largest square has 4,225)

-- From map.lua (M.init): radars_of(surface, force), reveal_of(radar), roboport_sees(surface, force, cx, cy),
-- roboport_seen (the same, kept a while), charted(surface, force, cx, cy), recorded (the same without what
-- was only asked to be charted), explored(surface, force, cx, cy), which counts a chunk as charted from now on. From session.lua: first_state(), the first client's state, and serve(). From
-- world.lua: shape(entity, type), the part of a record that is the building's own form (nil for most), and
-- remembered(state, si, cx, cy), called for each client whose force's memory of a chunk changed.
local ctx = {}

function M.init(opts)
  for k, v in pairs(opts) do
    ctx[k] = v
  end
  nests.init({ first_state = ctx.first_state, serve = ctx.serve })
end

---------------------------------------------------------------------------------------------
-- Whether there is another team at all

local gate = { tick = -1, on = false }

local function enemy_plays()
  return #game.forces.enemy.players > 0
end

-- Whether other teams have to be looked out for (perf.lua team_sight, and a force besides the game's own three).
function M.on()
  if gate.tick == game.tick then
    return gate.on
  end
  gate.tick = game.tick
  gate.on = perf.on("team_sight") and (#game.forces > 3 or enemy_plays()) or false
  return gate.on
end

---------------------------------------------------------------------------------------------
-- The client's view this tick

local function read_friend(theirs, own)
  return theirs.share_chart and theirs.get_friend(own) or false
end

-- The client's force: its character's, else the one it last had (while it is dead).
local function own_force(s)
  local c = s.puppet
  if c and c.valid then
    return c.force
  end
  return s.team_force and game.forces[s.team_force] or game.forces.player
end
M.own_force = own_force

-- Who is another team for a force, and whose sight is its own too. `rows`: { force, whether it is a friend, whether it
-- shares its sight }, what the rest was made from.
local function learn(own)
  M.counts.learnt = M.counts.learnt + 1
  local forces, own_fi = game.forces, own.index
  local neutral, foe = forces.neutral.index, forces.enemy
  local enemy = #foe.players > 0
  local k = { own = own, own_fi = own_fi, name = own.name, count = #forces, forces = forces, foe = foe, enemy = enemy, rows = {},
    others = {}, friends = {}, names = {}, by_name = {}, watchers = { { force = own, fi = own_fi } } }
  for _, f in pairs(forces) do
    local fi = f.index
    if fi ~= own_fi and fi ~= neutral and (fi ~= foe.index or enemy) then
      local friend, shares = own.get_friend(f), read_friend(f, own)
      k.rows[#k.rows + 1] = { f, friend, shares }
      k.others[fi] = true
      k.names[#k.names + 1] = f.name
      if friend then
        k.friends[fi], k.by_name[f.name] = true, true
      end
      if shares then
        k.watchers[#k.watchers + 1] = { force = f, fi = fi }
      end
    end
  end
  return k
end

-- Whether learn would say the same now. Asked once a tick, a few reads a force: learnt afresh every tick it was
-- most of what another team cost. Read and not told by events, since none tells of share_chart: what is kept is
-- then what any peer would learn this tick, one that has just joined too.
local function still_so(k, s)
  local own, c = k.own, s.puppet
  if not own.valid or k.count ~= #k.forces or k.enemy ~= (#k.foe.players > 0) then
    return false
  end
  if c and c.valid then
    if c.force_index ~= k.own_fi then
      return false
    end
  elseif own_force(s) ~= own then
    return false
  end
  for _, r in ipairs(k.rows) do
    local f = r[1]
    if not f.valid or own.get_friend(f) ~= r[2] or read_friend(f, own) ~= r[3] then
      return false
    end
  end
  return true
end

-- Where the clients' characters are, in place: force, surface, chunk, one after the other.
local function add_near(near, n, state)
  local c = state and state.client and state.puppet
  if c and c.valid then
    local p = c.position
    near[n + 1], near[n + 2] = c.force_index, c.surface_index
    near[n + 3], near[n + 4] = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
    return n + 4
  end
  return n
end

local function new_views()
  return { [true] = setmetatable({}, { __mode = "k" }), [false] = setmetatable({}, { __mode = "k" }) }
end
local views = new_views() -- exact or not -> client's state -> view

-- Whose things are other teams' ones, who sees for the client, and where: looked at once a tick for each client.
-- The exact view goes into storage, so it never takes over what the other one read: that one is asked for from
-- code that goes by what a peer keeps for itself, at another moment of the tick or not at all. (The other way round
-- does no harm, and saves reading it all twice.)
local function view(exact)
  local s, tick = storage.f3d, game.tick
  local v = views[exact][s]
  if v and v.tick == tick then
    return v
  end
  if not v then
    v = { exact = exact, stands = {}, memo = {}, since = tick }
    views[exact][s] = v
  end
  local first = not exact and views[true][s]
  local k = v.known
  if first and first.tick == tick then
    k = first.known
  else
    first = nil
    if not (k and still_so(k, s)) then
      k = learn(own_force(s))
    end
  end
  if k ~= v.known then
    v.known, v.own, v.name, v.others, v.friends = k, k.own, k.name, k.others, k.friends
    v.names, v.by_name, v.watchers = k.names, k.by_name, k.watchers
  end
  if first then
    v.near, v.near_n = first.near, first.near_n
  else
    local n = add_near(v.stands, 0, ctx.first_state and ctx.first_state() or s)
    for _, state in pairs(storage.f3d_extra or {}) do
      n = add_near(v.stands, n, state)
    end
    v.near, v.near_n = v.stands, n
  end
  v.radars = nil
  if tick - v.since >= SEEN_KEPT then
    v.memo, v.since = {}, tick
  end
  v.tick = tick
  return v
end

local function platform_force(surface)
  local platform = surface.platform
  return platform and platform.valid and platform.force or nil
end

-- One surface as this view knows it: whether it is a watcher's own platform (this tick), and the chunks looked up:
-- chunk -> the tick it was looked at, twice, and one more when it was in sight. (Good for that tick only: kept as
-- numbers in one table, so that a tick's looks leave no garbage behind.)
local function memo_of(v, surface)
  local si = surface.index
  local m = v.memo[si]
  if not m then
    m = { seen = {} }
    v.memo[si] = m
  end
  if m.tick ~= v.tick and not m.ground then
    local ok, f = pcall(platform_force, surface)
    m.tick, m.all = v.tick, ok and f ~= nil and f == v.own
    m.ground = ok and f == nil and surface.platform == nil -- (no platform's: it never becomes one's)
  end
  return m, si
end

-- A force's working radars on a surface: [cx, cy, chunks round it, ...].
local function radars_on(v, w, surface, si)
  v.radars = v.radars or {}
  local by = v.radars[w.fi]
  if not by then
    by = {}
    v.radars[w.fi] = by
  end
  local list = by[si]
  if not list then
    list = {}
    for _, r in pairs(ctx.radars_of(surface, w.force)) do
      if ctx.radar_sees(r) then
        local p, n = r.position, #list
        list[n + 1], list[n + 2], list[n + 3] = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK), ctx.reveal_of(r)
      end
    end
    by[si] = list
  end
  return list
end

-- Whether a client's character of that force is near enough.
local function stands_by(v, w, si, cx, cy)
  local near = v.near
  for i = 1, v.near_n, 4 do
    if near[i] == w.fi and near[i + 1] == si and math.abs(near[i + 2] - cx) <= NEAR and math.abs(near[i + 3] - cy) <= NEAR then
      return true
    end
  end
  return false
end

local function watcher_sees(v, w, surface, si, cx, cy)
  if stands_by(v, w, si, cx, cy) then
    return true
  end
  if w.force.is_chunk_visible(surface, { cx, cy }) then
    return true
  end
  local list = radars_on(v, w, surface, si)
  for i = 1, #list, 3 do
    if math.abs(list[i] - cx) <= list[i + 2] and math.abs(list[i + 1] - cy) <= list[i + 2] then
      return true
    end
  end
  return (v.exact and ctx.roboport_sees or ctx.roboport_seen)(surface, w.force, cx, cy)
end

local function sees(v, surface, cx, cy)
  local m, si = memo_of(v, surface)
  if m.all then
    return true
  end
  local k, now = (cx + HALF) * 65536 + cy + HALF, 2 * v.tick
  local at = m.seen[k]
  if at and at >= now then
    return at > now
  end
  for _, w in ipairs(v.watchers) do
    if watcher_sees(v, w, surface, si, cx, cy) then
      m.seen[k] = now + 1
      return true
    end
  end
  m.seen[k] = now
  return false
end

---------------------------------------------------------------------------------------------
-- Unknown ground

-- (`how`: ctx.recorded, without what was only asked to be charted.)
local function charted_by(v, surface, cx, cy, how)
  for _, w in ipairs(v.watchers) do
    if (how or ctx.charted)(surface, w.force, cx, cy) then
      return true
    end
  end
  return false
end

-- Whether the chunk is unknown ground. (Kept for the tick, as `sees` keeps its own.)
local function unknown(v, surface, cx, cy)
  local m = memo_of(v, surface)
  if m.all then
    return false
  end
  local known = m.known
  if not known then
    known = {}
    m.known = known
  end
  local k, now = (cx + HALF) * 65536 + cy + HALF, 2 * v.tick
  local at = known[k]
  if at and at >= now then
    return at == now
  end
  local out = not charted_by(v, surface, cx, cy) and not sees(v, surface, cx, cy)
  known[k] = out and now or now + 1
  return out
end

-- Whether an entity stands on unknown ground and isn't the client's own force's. For a chunk already looked up this
-- tick with few questions to the game, as theirs_hidden.
local function strange(v, e)
  if e.force_index == v.known.own_fi then
    return false
  end
  local p = e.position
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local m = v.memo[e.surface_index]
  local at = m and m.known and m.known[(cx + HALF) * 65536 + cy + HALF]
  if at and at >= 2 * v.tick then
    return at == 2 * v.tick
  end
  return unknown(v, e.surface, cx, cy)
end

-- Whether the client is told nothing of a chunk.
function M.unknown(surface, cx, cy, loose)
  return perf.on("chart_gate") and unknown(view(not loose), surface, cx, cy)
end

function M.unknown_at(surface, p, loose)
  return M.unknown(surface, math.floor((p.x or p[1]) / CHUNK), math.floor((p.y or p[2]) / CHUNK), loose)
end

-- unknown, for many chunks far away at once: by the chart and the clients' characters alone, without radars.
function M.unexplored(surface, cx, cy)
  if not perf.on("chart_gate") then
    return false
  end
  local v = view(true)
  return not charted_by(v, surface, cx, cy) and not M.stands_by(surface.index, cx, cy)
end

-- Whether any chunk of an area (tiles) is unknown (a long thin one of too many chunks: taken to have some).
function M.unknown_in(surface, area)
  if perf.on("chart_gate") then
    local v = view(true)
    local a, b = area[1], area[2]
    local x1, x2, y1, y2 = math.floor(a[1] / CHUNK), math.floor(b[1] / CHUNK), math.floor(a[2] / CHUNK), math.floor(b[2] / CHUNK)
    if (x2 - x1 + 1) * (y2 - y1 + 1) > AREA_CHUNKS then
      return true
    end
    for cy = y1, y2 do
      for cx = x1, x2 do
        if unknown(v, surface, cx, cy) then
          return true
        end
      end
    end
  end
  return false
end

-- A list from an area (tiles) without what stands on unknown ground: wherever the area is, unlike `only`.
function M.known(list, surface, area)
  if not M.unknown_in(surface, area) then
    return list
  end
  local v, out = view(true), {}
  for _, e in pairs(list) do
    if e.valid and not strange(v, e) then
      out[#out + 1] = e
    end
  end
  return out
end

-- The rest of such a list: what stands on unknown ground.
function M.beyond(list)
  local v, out = view(true), {}
  for _, e in pairs(list) do
    if e.valid and strange(v, e) then
      out[#out + 1] = e
    end
  end
  return out
end

-- (map.lua) The first client's state: what a force explored without a player is kept there, for all its clients.
function M.first_state()
  return ctx.first_state and ctx.first_state() or storage.f3d
end

-- What is in sight now, or was asked to be charted, counts as explored from now on: a server without a player charts
-- nothing by itself.
function M.saw(surface, cx, cy)
  local v = perf.on("chart_gate") and view(true)
  if v and not memo_of(v, surface).all and not charted_by(v, surface, cx, cy, ctx.recorded) then
    ctx.explored(surface, v.own, cx, cy)
  end
end

-- A chunk was charted or explored just now: what this tick's looks said of it is void.
function M.look_again(si, cx, cy)
  local k = (cx + HALF) * 65536 + cy + HALF
  for _, by in pairs(views) do
    local v = by[storage.f3d]
    local m = v and v.memo[si]
    if m and m.known then
      m.known[k] = nil
    end
  end
end

-- Whether all the ground round a point (tiles) is charted.
local function charted_round(v, surface, x1, y1, x2, y2)
  for cy = y1, y2 do
    for cx = x1, x2 do
      if not charted_by(v, surface, cx, cy) then
        return false
      end
    end
  end
  return true
end

local function bounds(x, y, r)
  return math.floor((x - r) / CHUNK), math.floor((y - r) / CHUNK), math.floor((x + r) / CHUNK), math.floor((y + r) / CHUNK)
end

local function inside(c, x1, y1, x2, y2)
  return c ~= nil and c[1] == x1 and c[2] == y1 and c[3] == x2 and c[4] == y2
end

-- (Every tick) s.clear: whether all the ground the client's camera and its small second view (`pa`) reach is charted, so
-- that what is near them needs no filter: { si, tick, ok, a = the camera's chunks {x1, y1, x2, y2}, b = the view's }. In
-- storage, since what is filtered decides what goes there.
local function look_clear(s)
  local f = s.focus
  if not (perf.on("chart_gate") and f) then
    s.clear = nil
    return
  end
  local r = math.max(f.r, CLEAR_LEAST) + CLEAR_MARGIN
  local x1, y1, x2, y2 = bounds(f.x, f.y, r)
  local pa = f.pa
  local px1, py1, px2, py2
  if pa then
    px1, py1, px2, py2 = bounds(pa.x, pa.y, pa.r + CLEAR_PIP)
  end
  local c = s.clear
  if c and c.si == s.surface_index and game.tick - c.tick < CLEAR_TICKS and inside(c.a, x1, y1, x2, y2)
      and (not pa or inside(c.b, px1, py1, px2, py2)) then
    return
  end
  local surface = game.get_surface(s.surface_index)
  if not (surface and surface.valid) then
    s.clear = nil
    return
  end
  local v = view(true)
  s.clear = { si = s.surface_index, tick = game.tick, a = { x1, y1, x2, y2 }, b = pa and { px1, py1, px2, py2 } or nil,
    ok = memo_of(v, surface).all
      or charted_round(v, surface, x1, y1, x2, y2) and (not pa or charted_round(v, surface, px1, py1, px2, py2)) }
end

-- Whether what is near the client's camera, or within `reach` tiles of it, has to be looked at for unknown ground.
local function filters(reach)
  if not perf.on("chart_gate") then
    return false
  end
  local s = storage.f3d
  local c, f = s.clear, s.focus
  if reach and f and reach > math.max(f.r, CLEAR_LEAST) then
    return true
  end
  if not (c and c.ok and f and c.si == s.surface_index and game.tick - c.tick <= CLEAR_TICKS) then
    return true
  end
  local pa = f.pa
  return not (inside(c.a, bounds(f.x, f.y, math.max(f.r, CLEAR_LEAST) + CLEAR_MARGIN))
    and (not pa or inside(c.b, bounds(pa.x, pa.y, pa.r + CLEAR_PIP))))
end

---------------------------------------------------------------------------------------------

-- Whether the client's force sees the chunk now (always true with no other team).
function M.sees(surface, cx, cy, loose)
  return not M.on() or sees(view(not loose), surface, cx, cy)
end

-- The same whatever the number of teams, for what the client's player does to the land rather than what it is told: the
-- planners and the copy tool stop at the fog of war (map.lua in_view, area_jobs.lua). And whose sight that is.
function M.looks_at(surface, cx, cy)
  return sees(view(true), surface, cx, cy)
end

function M.force()
  return view(true).own
end

-- (nests.lua) Whose list a client's nests are on, whether its force sees a chunk (with one team too), and whether an
-- entity is no player's: the biters', or a mod's enemies'.
nests.init({
  force_of = own_force,
  sees = function(surface, cx, cy)
    return sees(view(true), surface, cx, cy)
  end,
  nobodys = function(e)
    local v, fi = view(true), e.force_index
    return fi ~= v.known.own_fi and not v.others[fi] and fi ~= game.forces.neutral.index
  end,
})

-- Where the clients' characters are: { force, surface, cx, cy, ... } and how many values (not to be kept: it is
-- written anew each tick), and whether a chunk is in sight of one of them. Both cost next to nothing.
function M.stands()
  local v = view(true)
  return v.near, v.near_n
end

function M.stands_by(si, cx, cy)
  local v = view(true)
  for _, w in ipairs(v.watchers) do
    if stands_by(v, w, si, cx, cy) then
      return true
    end
  end
  return false
end

-- Whether a place is out of sight: for what belongs to nobody but would tell of a team (remnants, items on the
-- ground, shots, sounds). With one team: whether it is on unknown ground.
function M.dark(surface, p, loose)
  if not M.on() then
    return M.unknown_at(surface, p, loose)
  end
  return not sees(view(not loose), surface, math.floor((p.x or p[1]) / CHUNK), math.floor((p.y or p[2]) / CHUNK))
end

local GHOST = { ["entity-ghost"] = true, ["tile-ghost"] = true }

-- Whether another team's entity is hidden. What `sees` says, but for a chunk already looked up this tick with few
-- questions to the game: most entities stand in one, and each costs this every time it is about to be sent.
local function theirs_hidden(v, e)
  if GHOST[e.type] then
    return true
  end
  local p = e.position
  local cx, cy = math.floor(p.x / CHUNK), math.floor(p.y / CHUNK)
  local m = v.memo[e.surface_index]
  if m then
    local at, now = m.seen[(cx + HALF) * 65536 + cy + HALF], 2 * v.tick
    if at and at >= now then
      return at == now
    end
  end
  return not sees(v, e.surface, cx, cy)
end

local function hides(v, e)
  return v.others[e.force_index] and theirs_hidden(v, e) or false
end

-- Whether the client must not be told of this (valid) entity: another team's, out of sight, or a ghost of theirs
-- (Factorio never shows those); or a nest its force has not seen yet (nests.lua); or anything on unknown ground that
-- isn't its force's own.
function M.hides(e, loose)
  if M.on() and hides(view(not loose), e) or perf.on("chart_gate") and strange(view(not loose), e) or nests.hides(e) then
    M.counts.hidden = M.counts.hidden + 1
    return true
  end
  return false
end

-- Whether the entity is another team's (in sight or not).
function M.other(e)
  return M.on() and view(true).others[e.force_index] == true
end

-- Whether it is the client's own force's (always true with no other team).
function M.own(e)
  return not M.on() or view(true).own.index == e.force_index
end

-- The same, asked with one team too.
function M.mine(e)
  return view(true).known.own_fi == e.force_index
end

-- For a loop over many entities near the client's camera: nil with no other team and no unknown ground there, else
-- hidden(entity). `reach` where the list goes further than the camera's radius. (Made once for a view: it is asked for several times a tick. Good for that tick.)
function M.filter(loose, reach)
  local ground = filters(reach)
  if not (M.on() or ground) then
    return nil
  end
  local v = view(not loose)
  v.ground = ground
  if not v.hidden then
    v.hidden = function(e)
      return gate.on and hides(v, e) or v.ground and strange(v, e) or false
    end
  end
  return v.hidden
end

-- The same for loops that may meet nests: those not seen yet are hidden too.
function M.nest_filter(loose)
  local team, nest = M.filter(loose), nests.filter()
  if not (team and nest) then
    return team or nest
  end
  return function(e)
    return nest(e) or team(e)
  end
end

-- The same for what belongs to nobody (shots, fire, items on the ground) and would tell of a team: anything out of
-- sight but the client's own force's. With one team: what stands on unknown ground.
function M.veil(loose, reach)
  local ground = filters(reach)
  if not (M.on() or ground) then
    return nil
  end
  local v = view(not loose)
  v.ground = ground
  if not v.veiled then
    v.veiled = function(e)
      if not gate.on then
        return v.ground and strange(v, e)
      end
      if e.force_index == v.known.own_fi then
        return false
      end
      local p = e.position
      return not sees(v, e.surface, math.floor(p.x / CHUNK), math.floor(p.y / CHUNK))
    end
  end
  return v.veiled
end

-- The client's force by name, or false with no other team: what is kept of who is another team is good while this
-- stays the same.
function M.who()
  return M.on() and view(true).name
end

-- Whether a force is another team.
function M.foreign(force)
  return M.on() and view(true).others[force.index] == true
end

-- What a list has before key `i`.
local function before(list, i)
  local out = {}
  for j, e in pairs(list) do
    if j == i then
      break
    end
    out[#out + 1] = e
  end
  return out
end

-- The list without what `hidden` hides (M.filter, or M.veil): the same table without it or with nothing hidden in it.
-- Entities no longer valid stay, for the caller to deal with as it does.
function M.without(list, hidden)
  local out -- (most have nothing to hide: copied from the first that has on)
  if hidden then
    for i, e in pairs(list) do
      if e.valid and hidden(e) then
        out = out or before(list, i)
      elseif out then
        out[#out + 1] = e
      end
    end
  end
  return out or list
end

-- without(list, filter(loose)), with no call for what isn't another team's. `reach` as filter's.
function M.only(list, loose, reach)
  local team, ground = M.on(), filters(reach)
  if not (team or ground) then
    return list
  end
  local v, out = view(not loose), nil
  local others = v.others
  for i, e in pairs(list) do
    if e.valid and (team and others[e.force_index] and theirs_hidden(v, e) or ground and strange(v, e)) then
      out = out or before(list, i)
    elseif out then
      out[#out + 1] = e
    end
  end
  return out or list
end

-- For the map's colours: "own", "neutral", "friend" or "enemy", by the force's name. `hidden` too: whether that
-- force is another team.
function M.side(force_name)
  local v = view(true)
  if force_name == v.name then
    return "own", false
  end
  if force_name == "neutral" then
    return "neutral", false
  end
  local other = false
  for _, n in ipairs(v.names) do
    other = other or n == force_name
  end
  return v.by_name[force_name] and "friend" or "enemy", other
end

---------------------------------------------------------------------------------------------
-- The memory
--
-- storage.f3d_team_seen[force name] = { c = {["si,cx,cy"] = entry}, n = entries, q = {[si, cx, cy, tick], ...},
-- qs = {["si,cx,cy"] = true} }. An entry is the tick of a look that found nothing of another team, or
-- { t = tick, p = {{prototype name, force name, direction, shape?}, ...}, l = {number, ...}, d = true when changed
-- since }: each number is one building, its place in `p` (from 0) and its middle in 1/256 tile from MARGIN tiles
-- before the chunk's corner. A building over two chunks is in both.

local function chunk_key(si, cx, cy)
  return si .. "," .. cx .. "," .. cy
end

local function book_of(name, create)
  local all = storage.f3d_team_seen
  if not all then
    if not create then
      return nil
    end
    all = {}
    storage.f3d_team_seen = all
  end
  if not all[name] and create then
    all[name] = { c = {}, n = 0, q = {}, qs = {} }
  end
  return all[name]
end

local function age(entry)
  return type(entry) == "table" and entry.t or entry
end

-- Room for more: first the chunks nothing was found in, then the oldest quarter.
local function make_room(b)
  for k, entry in pairs(b.c) do
    if type(entry) ~= "table" then
      b.c[k] = nil
      b.n = b.n - 1
    end
  end
  if b.n < BOOK_MAX * 3 / 4 then
    return
  end
  local keys = {}
  for k in pairs(b.c) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(x, y)
    local tx, ty = b.c[x].t, b.c[y].t
    if tx ~= ty then
      return tx < ty
    end
    return x < y
  end)
  for i = 1, math.floor(BOOK_MAX / 4) do
    b.c[keys[i]] = nil
    b.n = b.n - 1
    M.counts.evicted = M.counts.evicted + 1
  end
end

local function put(b, k, entry)
  if b.c[k] == nil then
    if b.n >= BOOK_MAX then
      make_room(b)
    end
    b.n = b.n + 1
  end
  b.c[k] = entry
end

local function read_flags(proto)
  return proto.flags
end

-- Whether a map or the 3D view keeps such a building out of sight (from prototypes alone): not what moves, nor
-- what Factorio leaves off the map.
local kept_names = {}
local function kept(e)
  local name = e.name
  local keep = kept_names[name]
  if keep == nil then
    local t = e.type
    keep = registry.is_static(t) and not GHOST[t]
    if keep then
      local ok, flags = pcall(read_flags, e.prototype)
      keep = not (ok and type(flags) == "table" and flags["not-on-map"])
    end
    kept_names[name] = keep
  end
  return keep
end

local function shape_key(shape)
  if not shape then
    return ""
  end
  local parts = {}
  for k, v in pairs(shape) do
    parts[#parts + 1] = k .. "=" .. tostring(v)
  end
  table.sort(parts)
  return table.concat(parts, ";")
end

local function pack(e, x0, y0)
  local p = e.position
  local x = math.floor((p.x - x0 + MARGIN) * 256 + 0.5)
  local y = math.floor((p.y - y0 + MARGIN) * 256 + 0.5)
  if x < 0 or x >= XY or y < 0 or y >= XY then
    return nil
  end
  return x * XY + y
end

-- Whether two entries say the same.
local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return type(a) ~= "table" and type(b) ~= "table"
  end
  if #a.l ~= #b.l or #a.p ~= #b.p then
    return false
  end
  for i, n in ipairs(a.l) do
    if n ~= b.l[i] then
      return false
    end
  end
  for i, kind in ipairs(a.p) do
    local other = b.p[i]
    if kind[1] ~= other[1] or kind[2] ~= other[2] or kind[3] ~= other[3] or shape_key(kind[4]) ~= shape_key(other[4]) then
      return false
    end
  end
  return true
end

-- Each client of the force (`v`: it, or its view) hears that what it remembers of the chunk is another thing now
-- (world.lua: its far view).
local function tell(v, si, cx, cy)
  if not ctx.remembered then
    return
  end
  local first = ctx.first_state and ctx.first_state() or storage.f3d
  if own_force(first).name == v.name then
    ctx.remembered(first, si, cx, cy)
  end
  for _, state in pairs(storage.f3d_extra or {}) do
    if own_force(state).name == v.name then
      ctx.remembered(state, si, cx, cy)
    end
  end
end

-- (map.lua) The bridge counted a chunk as explored by a force that had it not: its far view of the region changes.
function M.new_ground(force, si, cx, cy)
  if perf.on("chart_gate") then
    tell(force, si, cx, cy)
  end
end

-- Looks at the chunk as it is now and remembers other teams' buildings in it.
local function look(v, surface, cx, cy)
  local x0, y0 = cx * CHUNK, cy * CHUNK
  local found = surface.find_entities_filtered({ area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, force = v.names })
  local pal, index, list = {}, {}, {}
  for _, e in pairs(found) do
    local at = kept(e) and pack(e, x0, y0)
    if at then
      local shape = ctx.shape and ctx.shape(e, e.type) or nil
      local dir, fname = e.direction or 0, e.force.name
      local pk = e.name .. "|" .. fname .. "|" .. dir .. "|" .. shape_key(shape)
      local i = index[pk]
      if not i then
        pal[#pal + 1] = { e.name, fname, dir, shape }
        i = #pal
        index[pk] = i
      end
      list[#list + 1] = (i - 1) * XY * XY + at
    end
  end
  M.counts.looks = M.counts.looks + 1
  local entry = #list > 0 and { t = game.tick, p = pal, l = list } or game.tick
  local b, k = book_of(v.name, true), chunk_key(surface.index, cx, cy)
  if not same(b.c[k], entry) then
    tell(v, surface.index, cx, cy)
  end
  put(b, k, entry)
  return entry, #found
end

local function enqueue(b, si, cx, cy, k)
  if b.qs[k] or #b.q >= QUEUE_MAX then
    return
  end
  b.qs[k] = true
  b.q[#b.q + 1] = { si, cx, cy, game.tick }
end

local function stale(entry)
  return entry == nil or (type(entry) == "table" and entry.d == true) or game.tick - age(entry) >= LOOK_AGAIN
end

-- A chunk about to be drawn: whether the client's force sees it now, and what it remembers of other teams there
-- (nil: nothing). In sight the memory is brought up to date first. Only with another team (M.on), from code every
-- peer runs.
function M.chunk(surface, cx, cy)
  local v = view(true)
  local seen = sees(v, surface, cx, cy)
  local b = book_of(v.name, false)
  local entry = b and b.c[chunk_key(surface.index, cx, cy)]
  if seen and stale(entry) then
    local found
    entry, found = look(v, surface, cx, cy)
    budget.spend(1 + math.ceil(found / 16), "map")
  end
  return seen, type(entry) == "table" and entry or nil
end

-- Whether another team has a ghost in the chunk (never shown, but the chunk's counts would tell of it).
function M.ghosts(surface, cx, cy)
  local x0, y0 = cx * CHUNK, cy * CHUNK
  return surface.count_entities_filtered({ area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } },
    type = { "entity-ghost", "tile-ghost" }, force = view(true).names, limit = 1 }) > 0
end

-- What is remembered in a chunk as it is, nothing looked at (nil: nothing). Read only.
function M.memory(surface, cx, cy)
  local b = book_of(view(true).name, false)
  local entry = b and b.c[chunk_key(surface.index, cx, cy)]
  return type(entry) == "table" and entry or nil
end

-- The tick the force last looked at a chunk, 0 for never. A chunk out of sight is dated by it: its change counts
-- would tell of what the client is not shown.
function M.looked(surface, cx, cy)
  local b = book_of(view(true).name, false)
  local entry = b and b.c[chunk_key(surface.index, cx, cy)]
  return entry and age(entry) or 0
end

-- The ground a building covers round its middle, faced that way (tiles): {left, top, right, bottom}. From
-- prototypes alone.
local boxes = {}
local TURNS = {
  [0] = function(l, t, r, b) return { l, t, r, b } end,
  function(l, t, r, b) return { -b, l, -t, r } end,
  function(l, t, r, b) return { -r, -b, -l, -t } end,
  function(l, t, r, b) return { t, -r, b, -l } end,
}
function M.box(name, direction)
  local turn = math.floor((direction or 0) / 4 + 0.5) % 4
  local k = name .. "|" .. turn
  if not boxes[k] then
    local c = prototypes.entity[name].collision_box
    local lt, rb = c.left_top, c.right_bottom
    boxes[k] = TURNS[turn](lt.x or lt[1], lt.y or lt[2], rb.x or rb[1], rb.y or rb[2])
  end
  return boxes[k]
end

-- What is remembered in a chunk, one call for each building: fn(prototype name, side, x, y (tiles), direction,
-- shape or nil).
function M.each(entry, cx, cy, fn)
  local x0, y0 = cx * CHUNK - MARGIN, cy * CHUNK - MARGIN
  local sides, own = {}, view(true).name
  for i, kind in ipairs(entry.p) do
    -- (A force merged into the client's own: its buildings are the client's now, and live.)
    sides[i] = kind[2] ~= own and prototypes.entity[kind[1]] and (M.side(kind[2])) or false
  end
  for _, n in ipairs(entry.l) do
    local at = n % (XY * XY)
    local i = (n - at) / (XY * XY) + 1
    if sides[i] then
      local kind = entry.p[i]
      local y = at % XY
      fn(kind[1], sides[i], x0 + (at - y) / XY / 256, y0 + y / 256, kind[3], kind[4])
    end
  end
end

-- Whether a chunk holds anything of another team now, seen or not (for what is drawn from a cache otherwise).
function M.holds(surface, cx, cy)
  local x0, y0 = cx * CHUNK, cy * CHUNK
  return surface.count_entities_filtered({ area = { { x0, y0 }, { x0 + CHUNK, y0 + CHUNK } }, force = view(true).names,
    limit = 1 }) > 0
end

-- (tracker.listeners) Something of another team was built, changed or is about to go. In sight the chunk is looked
-- at again next tick, once it happened; out of sight only the note that the memory is old.
function M.touched(entity)
  if not (M.on() and storage.f3d.client and entity and entity.valid) then
    return
  end
  local v = view(true)
  if not v.others[entity.force_index] or not kept(entity) then
    return
  end
  local surface, box = entity.surface, entity.bounding_box
  local si, b = surface.index, book_of(v.name, true)
  local lt, rb = box.left_top, box.right_bottom
  for cy = math.floor(lt.y / CHUNK), math.floor((rb.y - 0.001) / CHUNK) do
    for cx = math.floor(lt.x / CHUNK), math.floor((rb.x - 0.001) / CHUNK) do
      local k = chunk_key(si, cx, cy)
      if sees(v, surface, cx, cy) then
        enqueue(b, si, cx, cy, k)
      elseif type(b.c[k]) == "table" then
        b.c[k].d = true
      elseif b.c[k] then
        b.c[k] = nil
        b.n = b.n - 1
      end
    end
  end
end

-- Whether what a force charts is on the client's chart: its own, or a friend's that shares it.
function M.charts_for_us(force)
  if not M.on() then
    return true
  end
  for _, w in ipairs(view(true).watchers) do
    if w.force == force then
      return true
    end
  end
  return false
end

local function wants(v, surface, cx, cy)
  local b = book_of(v.name, true)
  local k = chunk_key(surface.index, cx, cy)
  if stale(b.c[k]) then
    enqueue(b, surface.index, cx, cy, k)
  end
end

-- Factorio charted a chunk for a force: seen as it is now, though a radar's sweep shows it for a moment only.
function M.on_chunk_charted(event)
  local force, p = event.force, event.position
  if force and p and nests.any() then
    local si, cx, cy = event.surface_index, p.x or p[1], p.y or p[2]
    if nests.holds(si, cx, cy) and M.charts_for_us(force) then
      nests.charted(si, cx, cy)
    end
    nests.charted_away(force.name, si, cx, cy)
  end
  if not (M.on() and storage.f3d.client and force and p) then
    return
  end
  local surface = game.get_surface(event.surface_index)
  if surface and surface.valid and M.charts_for_us(force) then
    wants(view(true), surface, p.x or p[1], p.y or p[2])
  end
end

-- The ground round a character no player holds, which Factorio does not chart (map.lua charts it itself).
function M.look_round(c)
  if not M.on() then
    return
  end
  local v = view(true)
  local cx, cy = math.floor(c.position.x / CHUNK), math.floor(c.position.y / CHUNK)
  for y = cy - NEAR, cy + NEAR do
    for x = cx - NEAR, cx + NEAR do
      wants(v, c.surface, x, y)
    end
  end
end

-- The looks waiting, a few a tick under the work budget.
function M.tick()
  nests.tick()
  look_clear(storage.f3d)
  if not M.on() then
    return
  end
  local v = view(true)
  storage.f3d.team_force = v.name
  local b = book_of(v.name, false)
  local n = b and #b.q or 0
  if n == 0 then
    return
  end
  local done = 0
  while done < n and done < LOOKS_PER_TICK and (done == 0 or budget.can(2, "map", LOOK_SHARE)) do
    done = done + 1
    local si, cx, cy, at = table.unpack(b.q[done])
    local k = chunk_key(si, cx, cy)
    b.qs[k] = nil
    local surface = game.get_surface(si)
    if surface and surface.valid and surface.is_chunk_generated({ cx, cy }) then
      if game.tick - at <= LATE or sees(v, surface, cx, cy) then
        local _, found = look(v, surface, cx, cy)
        budget.spend(1 + math.ceil(found / 16), "map")
      elseif type(b.c[k]) == "table" then
        b.c[k].d = true
      end
    end
  end
  local rest = {}
  for i = done + 1, n do
    rest[#rest + 1] = b.q[i]
  end
  b.q = rest
end

---------------------------------------------------------------------------------------------
-- Chunks, surfaces and forces that go

function M.forget_chunk(si, cx, cy)
  nests.forget_chunk(si, cx, cy)
  local k = chunk_key(si, cx, cy)
  for _, b in pairs(storage.f3d_team_seen or {}) do
    if b.c[k] ~= nil then
      b.c[k] = nil
      b.n = b.n - 1
    end
  end
end

function M.forget_surface(si)
  nests.forget_surface(si)
  local prefix = si .. ","
  for _, b in pairs(storage.f3d_team_seen or {}) do
    for k in pairs(b.c) do
      if k:sub(1, #prefix) == prefix then
        b.c[k] = nil
        b.n = b.n - 1
      end
    end
  end
end

-- What each client was told and loaded goes by who was another team: looked at afresh (world.lua teams_step,
-- belt_sim_scan.lua team_watch).
local function forget_teams(state)
  if state.tv_who ~= nil then
    state.tv_who = ""
  end
  if state.bs and state.bs.team ~= nil then
    state.bs.team = ""
  end
end

function M.on_forces_merged(event)
  if storage.f3d then
    forget_teams(storage.f3d)
  end
  for _, state in pairs(storage.f3d_extra or {}) do
    forget_teams(state)
  end
  local all, from, into = storage.f3d_team_seen, event.source_name, event.destination
  if from then
    nests.forget_force(from)
  end
  if not (all and from and into and into.valid) then
    return
  end
  all[from] = nil
  for _, b in pairs(all) do
    for _, entry in pairs(b.c) do
      for _, kind in ipairs(type(entry) == "table" and entry.p or {}) do
        if kind[2] == from then
          kind[2] = into.name
        end
      end
    end
  end
end

-- Everything forgotten (a new game's storage).
function M.reset()
  nests.reset()
  gate.tick = -1
  views = new_views()
end

return M
