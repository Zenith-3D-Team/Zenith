-- Items on belts near the client's camera, a few times a second. Positions come from the game
-- (`get_line_item_position`), so curves, splitters and undergrounds need no geometry here; the
-- client glides each item, tracked by its `unique_id`, between updates.
--
-- This is the bridge's busiest module on a big base: reading every item near the focus, and
-- writing them out, in the tick an update was due cost 40-75 ms on the owner's save at its
-- busiest belts (5,600 items), the server's worst tick. So an update is read over several ticks,
-- a few milliseconds a tick (a round): belts are found a band of rings at a time from the focus
-- outwards, their items read and the message text written as they go, timed to end on the tick
-- the update is sent. Each item is carried on from the tick it was read to the update's tick at
-- the speed it moved between its last two reads, so the update is one moment of the game.
--
-- Lanes that didn't change aren't read again (for a client that says `bl` in its hello). On a busy
-- base most lanes are backed up: on the owner's save at its busiest belts 86% of 3,352 lanes held
-- the same items in the same places between two reads seconds apart, 11% were empty and only 3-5%
-- moved (2.1.23). Reading a lane's items costs about 11 us; its count (`#line`) and its front and
-- back items' positions (`get_item_position`) about 2. So each lane is checked that cheaply first,
-- and read in full only when the check differs from the last read, or once more after a change to
-- see that it has settled, or every LANE_REFRESH updates; the client keeps a lane's items until it
-- is sent again (`ln`) or dropped (`dl`). (Factorio itself stores a lane as the gaps between its
-- items and touches only what changes: FFF #176.)
--
-- Multiplayer: what decides when and how much is read (the round: where it got to, its belts,
-- the counts; each lane's last check, storage.f3d.bl) lives in storage and changes only from
-- on_tick, from game reads. What is sent (the items read so far, their last positions, the text)
-- is module-local: a peer that loaded mid-round only sends less, and only the host sends at all.

local spoilage = require("scripts.spoilage")
local registry = require("scripts.registry")
local transport = require("scripts.transport")
local world = require("scripts.world")
local map = require("scripts.map")
local rate = require("scripts.rate")
local mp = require("scripts.mp")
local belt_sim = require("scripts.belt_sim")
local bs_options = require("scripts.belt_sim_options")
local bs_write = require("scripts.belt_sim_write")
local perf = require("scripts.perf")
local teams = require("scripts.map_teams")
local tracker = require("scripts.tracker")
local work_budget = require("scripts.budget")

local M = {}

local floor = math.floor
local ceil = math.ceil

-- Items a `bi` part holds (a field for tests).
M.items_per_message = 300
-- A fully compressed 48x48 area is ~18k items. Past this the square is made smaller rather than
-- stalling the game: belts are read from the focus outwards, ring by ring, and the update stops at
-- the last whole ring, saying so in `fr`, so the far lane icons take over from there. (Cut short
-- in the order Factorio lists belts, whole patches of a dense base went bare: items neither drawn
-- nor shown as far icons.)
M.max_items = 6000
-- Every lane checked counts one towards the cap as well as its items: a sparse area of empty belts
-- costs a check a lane, and the moving area may reach as far as the client draws belt items.
M.lane_weight = 1
-- The cap's edge holds still (owner: the two zones went back and forth standing still, as the count
-- near the cap moved by a few items each update): the last update's edge is kept while its rings
-- hold up to KEEP times the cap, and it grows only by rings that fit within GROW times the cap.
local KEEP, GROW = 1.25, 0.85
-- A belt line that moved on by whole slots looks the same to the cheap check on every belt (the
-- items shuffled forward one place each), so every lane is held; when one of them is read in full
-- later (a refresh, a change) it lists items the client still has on the lane behind, which then
-- showed one item short until its own read (owner: items "stop and jump", lines not moving together
-- "over time"). So a lane read in full whose front or back item is another one than at its last
-- full read has the same lane of the belts either side (belt_neighbours) read in full too, in the
-- same update, and so on along the line as far as the items shifted. At most FORCE_MAX such lanes an update.
local FORCE_MAX = 4000
-- Factorio's utility constant max_belt_stack_size: a stack inserter puts up to 4 items in one place.
local MAX_STACK = 4

-- How much is read a tick, in work units of 1.5-2.5 us (2.1.23, the owner's save at its busiest
-- belts): an item read is one, written out three more, one more off a straight belt (the game is
-- asked for its position); a belt and each of its transport lines cost a few (API calls), and a
-- belt found one. A round takes as many ticks as its units fill. Only what the game holds is
-- counted, never what this peer happens to have written, so every peer reads the same slices.
M.units_per_tick = 1000
local BELT_UNITS = 2
local LINE_UNITS = 2
local OFF_STRAIGHT_UNITS = 1
local WRITE_UNITS = 3
local FIND_UNITS = 5  -- per find_entities_filtered call, besides 1 per belt found
-- Belts are found a band of this many rings at a time, so a round cut short (the cap, or time)
-- never looked for the belts it doesn't read.
local BAND = 4
-- On the tick an update is due, whatever is left of the round is read up to this many times a
-- tick's units; past it the square shrinks to the last whole ring read (`fr`), as at the cap.
local DUE_BURST = 2
-- A lane checked by its count and end items costs about this many units (#line and two
-- get_item_position, about 2 us in 2.1.23).
local CHECK_UNITS = 1
-- Every lane is read in full at least every this many updates even when it looks the same (on a
-- busy base updates come every 12-30 ticks: 15-30 s): the
-- client may have missed it (bi isn't resent), or its items changed kind without moving.
M.lane_refresh = 64
-- Lane keys: unit number * LANE_KEYS + line index (a splitter has 8 lines).
local LANE_KEYS = 8
-- An item moving faster than this (tiles a tick) between two reads was moved some other way.
local FASTEST = 0.2
-- A lane flowing full looks exactly the same whenever its items moved a whole number of item gaps
-- (0.25 on a full lane) since the last check: a turbo belt every 2 ticks, red every 4, yellow and
-- blue every 8. Checked every 12 or 24 ticks, full belts that flowed were held still on the client
-- (seen in 2.1.23). So rounds start a tick earlier every other update (the time between two checks
-- of a lane is then odd: never a whole number of gaps at these speeds), and a check whose time is
-- a whole number of gaps anyway (a round read over several ticks, other mods' speeds) reads the
-- lane in full rather than trusting it. BLIND is how near a whole number of gaps counts.
M.lane_jitter = true
local GAP = 0.25
local BLIND = 0.02

-- Quiet lanes. Most of a busy base's lanes are backed up and hold still, update after update, and each check costs as much as the last (2.1.24, the owner's save at
-- its busiest belts: about 1,300 of 1,480 lanes checked an update). A lane unchanged at its last
-- quiet_after checks isn't checked again until quiet_ticks after its last one: with Smooth belt
-- items' updates every 6 ticks, every other update; with updates that far apart or more (a busy
-- server, `rate`), every one as before. A change there shows at most quiet_ticks later. Never on
-- its refresh round. (Fields for tests; 0 ticks: every lane checked every update.)
M.quiet_after = 3
M.quiet_ticks = 12

-- Underground belts also hold the items travelling under the ground. Those belong to the
-- entrance's lines 3 and 4, which aren't read at all (read_belt: their items are out of sight from
-- the entrance's middle on, and one at the very edge of its tile was put on the belt it passes
-- under: truth-findings 7); anything else outside the entity is dropped.
local function inside(box, x, y)
  return x >= box.left_top.x - 0.05 and x <= box.right_bottom.x + 0.05
    and y >= box.left_top.y - 0.05 and y <= box.right_bottom.y + 0.05
end

-- unique_id -> {item id, spoils, quality, x, y, tick read, speed x, speed y, carried, stack, lane
-- key, read on an underground's entrance (never carried on: it goes under, out of sight)}: an item
-- keeps its id while it rides (verified in 2.1.23), and spoiling turns it into a new item. Rebuilt
-- every update from the items seen, so it stays small. The last place an item was read, and when,
-- gives how it moves.
local known = {}
-- Lane key -> the unique ids its last full read sent (kept in `known` while it is held), and
-- lanes whose items have a quality (0) or spoil (the tick the first of them does): those are read in
-- full for what is sent (special_due), though counted as the check decided.
local lane_uids = {}
local lane_special = {}

-- Whether a held lane is read in full all the same: always with quality items, or spoiling ones while
-- /f3d-perf belt_fresh is on (bq and bf are whole lists every update); else from the tick its first item
-- spoils, which can put another item in the same place, unseen by the lane's check.
local function special_due(p, key, now)
  local from = lane_special[key]
  return from and (p.belt_fresh or from <= now)
end

local function spoil_tick(stack)
  return stack.spoil_tick
end

-- Unit number -> the belt's LuaTransportLines, for the belts the last round and this one read (a
-- belt not read in a round is forgotten: gone, or out of the square).
local line_cache = {}
local next_cache = {}
-- Lanes checked, held and read in full (for quality or spoiling items, or settling, or changed),
-- and items read, since loading: module-local, for /c probes.
M.counts = { checked = 0, held = 0, blind = 0, special = 0, full = 0, items = 0, belts = 0, quiet = 0, far_skipped = 0 }

-- A straight belt's lines run straight along it, so an item's map position is where its line
-- starts plus its position along the belt. Where the lines start, relative to the belt's centre
-- and turned with it, is read from the game on the first straight belt of each update (the
-- same for every straight belt), instead of asking for every item.
local DIR = {}
for d = 0, 15, 4 do
  local a = d / 16 * 2 * math.pi
  DIR[d] = { math.floor(math.sin(a) + 0.5), math.floor(-math.cos(a) + 0.5) }
end

-- {along, across, step} of line i in the belt's own frame (forward, right): where position 0 is,
-- and how far forward one unit of position goes. Both are read, not assumed: in 2.1.23 a line's
-- positions don't run the way the fake API had them.
local function line_starts(belt)
  local d = DIR[belt.direction]
  if not d then
    return nil
  end
  local c = belt.position
  local starts = {}
  for i = 1, 2 do
    local line = belt.get_transport_line(i)
    -- (The step from position 0.5, twice over: the game clamps position 1 to 255/256 of the lane,
    -- which put every plain lane's items 1/256 short a lane: truth-findings 6.)
    local p0, p1 = line.get_line_item_position(0), line.get_line_item_position(0.5)
    local dx, dy = p0.x - c.x, p0.y - c.y
    starts[i] = { dx * d[1] + dy * d[2], -dx * d[2] + dy * d[1], 2 * ((p1.x - p0.x) * d[1] + (p1.y - p0.y) * d[2]) }
  end
  return starts
end

-- For tools/busy_base.py and live_check.py: the positions the shortcut above gives for a
-- straight belt's items next to the game's own, [[x, y, game x, game y], ...].
function M.check_straight(belt)
  local starts = line_starts(belt)
  local d = DIR[belt.direction]
  local c = belt.position
  local out = {}
  for i = 1, 2 do
    local line = belt.get_transport_line(i)
    local s = starts[i]
    for _, item in pairs(line.get_detailed_contents()) do
      local g = line.get_line_item_position(item.position)
      local sx = c.x + d[1] * s[1] - d[2] * s[2]
      local sy = c.y + d[2] * s[1] + d[1] * s[2]
      out[#out + 1] = { sx + d[1] * s[3] * item.position, sy + d[2] * s[3] * item.position, g.x, g.y }
    end
  end
  return out
end




-- A round.
--
-- storage.f3d.bi = {m, dues, last, work, round}: m, how many of the job's due ticks (rate.lua) an
-- update takes (more on a big base); dues, due ticks since the last update; last, its tick; work,
-- the last round's units. round = {start, si, fx, fy, r, target (the tick it is meant to be sent
-- on), band (the next band's first ring), last_band, belts and rings (the band being read), i
-- (next belt), ring (being read), ring_items, items (read so far: the cap's count), units, cut
-- (fr when cut short), short (cut short for time), done}.

-- What a round has read, for sending: module-local, keyed by the round's start tick. Items are
-- [unique id, item id, x, y] in `raw` (x, y as read) with their speed and read tick in vx, vy, at,
-- written as text at the target tick into `bodies`, 300 at a time, as they are read; `mark`, the
-- counts where the ring being read began (what a cut goes back to). By client state: storage.f3d is
-- swapped per client (session.serve) and two clients' rounds start on the same ticks, so one keyed
-- by the tick alone had both clients write into, and send, the one update.
local pays = setmetatable({}, { __mode = "k" })
-- Whether the last update sent qualities (one empty `bq` clears them): only what is sent.
local bq_sent = false

local function payload(round)
  local pay = pays[storage.f3d]
  return pay and pay.id == round.start and pay or nil
end


-- The next band of rings: finds its belts (in up to four rectangles round the ones before) and
-- lists them nearest ring first. Returns the units it cost.
local function find_band(round, surface)
  local types = registry.belt_types()
  local a = round.band
  local b = math.min(a + BAND, round.r)
  local last = b >= round.r
  local fx, fy = round.fx, round.fy
  local areas
  if a == 0 then
    areas = { { { fx - b, fy - b }, { fx + b, fy + b } } }
  else
    areas = {
      { { fx - b, fy - b }, { fx + b, fy - a } },
      { { fx - b, fy + a }, { fx + b, fy + b } },
      { { fx - b, fy - a }, { fx - a, fy + a } },
      { { fx + a, fy - a }, { fx + b, fy + a } },
    }
  end
  -- A belt is found by every rectangle its box touches, so it is kept only in the band its centre
  -- is in (the last band keeps what sticks out past the square, as one search of it did).
  local buckets, seen, top, units = {}, {}, a, 0
  for _, area in ipairs(areas) do
    units = units + FIND_UNITS
    if #types > 0 then
      -- The belts found go in storage (the round): the remote view's filter as the game is now, not
      -- its module-local cache (map.view_filter).
      for _, belt in pairs(map.view_only(surface.find_entities_filtered({ area = area, type = types }), true, b)) do
        units = units + 1
        local p = belt.position
        local dx, dy = p.x - fx, p.y - fy
        local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
        local id = belt.unit_number
        if ring >= a and (last or ring < b) and not seen[id] then
          seen[id] = true
          local list = buckets[ring]
          if not list then
            list = {}
            buckets[ring] = list
            if ring > top then
              top = ring
            end
          end
          list[#list + 1] = belt
        end
      end
    end
  end
  local belts, rings = {}, {}
  for ring = a, top do
    for _, belt in ipairs(buckets[ring] or {}) do
      belts[#belts + 1] = belt
      rings[#belts] = ring
    end
  end
  round.belts, round.rings, round.i = belts, rings, 1
  round.band, round.last_band = b, last
  return units
end

-- Writes the next part's text: up to M.items_per_message items at the target tick, delta-coded
-- for a `z` client (transport.encode_groups, written straight from what was read).
local function write_part(p, target)
  local raw, vx, vy, at = p.raw, p.vx, p.vy, p.at
  local first = p.written + 1
  local last = math.min(#vx, p.written + M.items_per_message)
  local out, n = {}, 0
  local z, small = transport.compact(), transport.small
  local pu, pi, px, py = 0, 0, 0, 0
  local st, sts = p.st, nil
  for j = first, last do
    local m = j * 4
    local dt = target - at[j]
    local u, i = raw[m - 3], raw[m - 2]
    if st[j] then
      sts = sts or {}
      sts[#sts + 1] = u
      sts[#sts + 1] = st[j]
    end
    local x = floor((raw[m - 1] + vx[j] * dt) * 256 + 0.5)
    local y = floor((raw[m] + vy[j] * dt) * 256 + 0.5)
    if z and j > first then
      local du, di, dx, dy = u - pu, i - pi, x - px, y - py
      out[n + 1], out[n + 2], out[n + 3], out[n + 4] = small[du] or du, small[di] or di, small[dx] or dx, small[dy] or dy
    else
      out[n + 1], out[n + 2], out[n + 3], out[n + 4] = u, i, x, y
    end
    n = n + 4
    pu, pi, px, py = u, i, x, y
  end
  p.bodies[#p.bodies + 1] = table.concat(out, ",")
  -- Stacks of more than one item (a stack inserter's), by unique id; an item not listed is one.
  local tail = sts and (',"st":[' .. table.concat(sts, ",") .. "]") or ""
  if p.lanes then
    -- Which lane each run of this part's items came from: [key, count, ...] (0: none, an item
    -- carried on); lanes read with nothing to send since the part before come first, with count 0.
    -- (Only the first part had them, and lanes read later in the round, the lines read along their
    -- length at its end above all, were never told: the client kept their old items, a belt one
    -- short or doubled.)
    local lk, ln, m = p.lk, {}, 0
    local part = #p.bodies
    for x = (p.emptied_upto[part - 1] or 0) + 1, #p.emptied do
      ln[m + 1], ln[m + 2] = p.emptied[x], 0
      m = m + 2
    end
    p.emptied_upto[part] = #p.emptied
    local j = first
    while j <= last do
      local key, c = lk[j], 0
      while j <= last and lk[j] == key do
        c = c + 1
        j = j + 1
      end
      ln[m + 1], ln[m + 2] = key, c
      m = m + 2
    end
    p.tails[#p.bodies] = ',"ln":[' .. table.concat(ln, ",") .. "]" .. tail
  elseif tail ~= "" then
    p.tails[#p.bodies] = tail
  end
  p.written = last
end

-- Reads one belt's items into the round (and `p`, what is sent, when this peer has it). Returns
-- the items counted and the units spent.
local function read_belt(belt, p, now, round, lanes, force)
  local items, units, held, weight = 0, 0, 0, 0
  local unit = belt.unit_number
  -- A belt's line objects are kept from round to round (getting them cost about 2 us a line, as
  -- much as the check), and its kind, shape and place read only for a lane read in full.
  local lines = unit and line_cache[unit]
  if not lines then
    lines = {}
    for i = 1, belt.get_max_transport_line_index() do
      lines[i] = belt.get_transport_line(i)
    end
    -- Tiles (line positions) its items move a tick: a prototype's, the same on every peer.
    lines.v = belt.prototype.belt_speed
    if unit then
      line_cache[unit] = lines
    end
  end
  if unit then
    next_cache[unit] = lines
  end
  local known_belt, underground, box, d, c, starts = false, false, nil, nil, nil, nil
  local raw, vx, vy, at, seen = p and p.raw, p and p.vx, p and p.vy, p and p.at, p and p.seen
  -- An underground's entrance: its lines 3 and 4 run under the ground, from its middle to the exit's
  -- (docs/BELT-RULES.md section 3), so their items are never seen and aren't read; the client carries
  -- an item that went in on under the ground itself, and it comes up on the exit's lines 1 and 2.
  local hidden_from = #lines == 4 and belt.type == "underground-belt" and belt.belt_to_ground_type == "input" and 3 or nil
  for i = 1, #lines do
    if hidden_from and i >= hidden_from then
      goto next_line
    end
    if force and not force[i] then
      weight = weight + M.lane_weight
      goto next_line
    end
    do
    units = units + LINE_UNITS
    weight = weight + M.lane_weight
    local line = lines[i]
    local key, full = nil, true
    local n, p1, pn, total = 0, -1, -1, 0
    if lanes and unit then
      -- The cheap check first (storage: only game reads decide it).
      key = unit * LANE_KEYS + i
      -- A quiet lane (unchanged at its last quiet_after checks: backed up) isn't checked again within
      -- quiet_ticks of its last check (see M.quiet_ticks). (Decided from storage only. A lane
      -- special_due is still read for what is sent, uncounted, as a held one is.)
      local quiet = lanes[key]
      local skip = quiet and not force and (quiet[12] or 0) >= M.quiet_after and quiet[6] and now - quiet[6] < M.quiet_ticks
        and (key + round.count) % M.lane_refresh ~= 0
      if skip then
        quiet[4] = round.start
        local keys = round.ring_keys
        keys[#keys + 1] = key
        held = held + quiet[1]
        M.counts.quiet = M.counts.quiet + 1
        if p and special_due(p, key, now) then
          full = "send"
          M.counts.special = M.counts.special + 1
        else
          if p then
            local seen, held_only = p.seen, p.held_only
            for _, uid in ipairs(lane_uids[key] or {}) do
              seen[uid] = known[uid]
              held_only[uid] = true
            end
          end
          goto next_line
        end
      else
      -- n counts stacks (2.1.23: a stack inserter's stack of up to 4 is one entry); the lane's
      -- items too, since an inserter taking part of a stack moves nothing.
      n = #line
      if n > 0 then
        p1 = line.get_item_position(1)
        pn = n > 1 and line.get_item_position(n) or p1
        total = line.get_item_count()
      end
      units = units + CHECK_UNITS
      local rec = lanes[key]
      -- rec: {count, front, back, round checked, settled, tick checked, items, first uid, last uid,
      -- round read in full, -, checks unchanged}
      local same = rec and rec[6] and rec[1] == n and rec[2] == p1 and rec[3] == pn and rec[7] == total
      local blind, unchanged = false, false
      if same and n > 0 then
        -- Would a lane flowing at its belt's speed look the same after this long? (Whole gaps on a
        -- full lane, or whole average gaps between its end items on one evenly filled.)
        local moved = (now - rec[6]) * (lines.v or 0)
        local slots = moved / GAP
        blind = slots - floor(slots + 0.5) < BLIND and slots - floor(slots + 0.5) > -BLIND
        if not blind and n > 1 and pn ~= p1 then
          slots = moved * (n - 1) / (pn > p1 and pn - p1 or p1 - pn)
          blind = slots - floor(slots + 0.5) < BLIND and slots - floor(slots + 0.5) > -BLIND
        end
      end
      local counts = M.counts
      counts.checked = counts.checked + 1
      if force then
        if not rec then
          rec = { n, p1, pn, 0, false }
          lanes[key] = rec
        end
      elseif blind then
        counts.blind = counts.blind + 1  -- read in full, settled or not as it was
      elseif same and rec[5] and (key + round.count) % M.lane_refresh ~= 0 then
        full = false
        unchanged = true
        held = held + n
        counts.held = counts.held + 1
      elseif same then
        rec[5] = true  -- read again unchanged: settled, held from the next update
      else
        -- Changed: a fresh record, keeping the end items of its last full read (FORCE_MAX).
        rec = { n, p1, pn, 0, false, nil, nil, rec and rec[8], rec and rec[9], rec and rec[10] }
        lanes[key] = rec
      end
      rec[4] = round.start
      rec[6] = now
      rec[7] = total
      local keys = round.ring_keys
      keys[#keys + 1] = key
      if not full and p then
        if special_due(p, key, now) then
          full = "send"  -- read for what is sent only: counted as held
          M.counts.special = M.counts.special + 1
        else
          -- Its items stay as the client has them: kept in `known`, not carried on as missing
          -- (and written after all if a lane read in full later this update has them: held_only).
          local seen, held_only = p.seen, p.held_only
          for _, uid in ipairs(lane_uids[key] or {}) do
            seen[uid] = known[uid]
            held_only[uid] = true
          end
        end
      end
      -- How many checks in a row found it unchanged.
      rec[12] = unchanged and (rec[12] or 0) + 1 or 0
      end
    end
    if full then
    if not known_belt then
      known_belt = true
      underground = belt.type == "underground-belt"
      box = underground and belt.selection_box
      if belt.type == "transport-belt" and belt.belt_shape == "straight" then
        d = DIR[belt.direction]
        if p and d and not p.starts then
          p.starts = line_starts(belt)
        end
        c = belt.position
      end
      starts = p and p.starts
    end
    local s = d and starts and starts[i]
    -- The start of this line on the map, and its direction.
    local sx, sy, fx, fy
    if s then
      sx = c.x + d[1] * s[1] - d[2] * s[2]
      sy = c.y + d[2] * s[1] + d[1] * s[2]
      fx, fy = d[1] * s[3], d[2] * s[3]
    end
    M.counts.full = M.counts.full + 1
    local sent_uids, special = key and p and {}, nil
    local wrote_from = p and #p.raw
    local counted = full ~= "send"
    local first_uid, last_uid = 0, 0
    local held_only = p and p.held_only
    for _, item in pairs(line.get_detailed_contents()) do
      if first_uid == 0 then
        first_uid = item.unique_id
      end
      last_uid = item.unique_id
      -- The hottest loop in the bridge: plain locals, few tables. (What is counted depends only
      -- on the game, never on `p`, so every peer's round goes the same way.)
      local x, y
      if s then
        x, y = sx + fx * item.position, sy + fy * item.position
      elseif not d then
        local q = line.get_line_item_position(item.position)
        x, y = q.x, q.y
        if counted then
          units = units + OFF_STRAIGHT_UNITS
        end
      end
      if not underground or inside(box, x, y) then
        if counted then
          items = items + 1
        end
        local uid = item.unique_id
        -- An item that moved on to a belt read later in the round is sent once, from its first read
        -- (one only kept with a held lane is written here: it moved on to this lane).
        if p and (not seen[uid] or held_only[uid]) then
          held_only[uid] = nil
          local k = known[uid]
          local ux, uy = 0, 0
          if not k then
            local name = item.stack.name
            -- An item's quality doesn't change while it rides, so it is read once too.
            k = { registry.item_id(name), spoilage.spoils(name), item.stack.quality.name }
          elseif k[6] then
            local dt = now - k[6]
            if dt > 0 and dt <= 240 then
              ux, uy = (x - k[4]) / dt, (y - k[5]) / dt
              if ux > FASTEST or ux < -FASTEST or uy > FASTEST or uy < -FASTEST then
                ux, uy = 0, 0
              end
            end
          end
          k[4], k[5], k[6], k[7], k[8], k[9], k[11], k[12] = x, y, now, ux, uy, nil, key, hidden_from
          local stack = item.stack.count
          k[10] = stack > 1 and (stack < MAX_STACK and stack or MAX_STACK) or nil
          seen[uid] = k
          local m = #raw
          raw[m + 1] = uid
          raw[m + 2] = k[1]
          raw[m + 3] = x
          raw[m + 4] = y
          local j = m / 4 + 1
          vx[j], vy[j], at[j] = ux, uy, now
          p.lk[j] = key or 0
          p.st[j] = k[10]
          if sent_uids then
            sent_uids[#sent_uids + 1] = uid
            if k[3] ~= "normal" then
              special = 0
            elseif k[2] and special ~= 0 then
              local ok, at_tick = pcall(spoil_tick, item.stack)
              at_tick = ok and at_tick or 0
              special = special and special < at_tick and special or at_tick
            end
          end
          if k[2] and p.belt_fresh then
            local fr = spoilage.freshness(item.stack)
            if fr then
              local fresh = p.fresh
              fresh[#fresh + 1] = uid
              fresh[#fresh + 1] = fr
            end
          end
          if k[3] ~= "normal" then
            p.quality[#p.quality + 1] = { uid, k[3] }
          end
        elseif sent_uids and seen[uid] then
          -- Read already this round (it moved on to this lane): it belongs here now.
          sent_uids[#sent_uids + 1] = uid
        end
      end
    end
    -- Read in full: if its end items are other items than last time, the line moved on by whole
    -- slots and the lanes either side are read in full too (FORCE_MAX). From game reads only, and
    -- not for a lane read only for what is sent (full == "send": quality or spoiling items on a
    -- held lane): whether that read happens depends on `p` and lane_special, module-local, so a
    -- peer that loaded since would leave its record and the line alone.
    local rec = key and lanes and lanes[key]
    if rec and counted then
      local shifted = rec[8] ~= nil and (rec[8] ~= first_uid or rec[9] ~= last_uid)
      rec[8], rec[9], rec[10] = first_uid, last_uid, round.start
      if shifted and (round.forced or 0) < FORCE_MAX then
        -- The belts either side (belt_neighbours: LuaTransportLine's input_lines and output_lines
        -- name the ends of the whole segment of straight belts in 2.1.23, skipping the belts between).
        local q = round.force_q or {}
        round.force_q = q
        -- A splitter's or an underground's lanes don't line up with a belt's by number (a belt's
        -- lane 1 feeds a splitter's 3; a splitter moves items from its lane 4 to its 6): with
        -- more than two lanes on either side, every lane of it is read (2.1.23, the owner's save).
        if #lines > 2 then
          for o = 1, #lines do
            if o ~= i then
              q[#q + 1] = { belt, o }
            end
          end
        end
        local ok, nb = pcall(function() return belt.belt_neighbours end)
        if ok and nb then
          for _, list in pairs({ nb.inputs or {}, nb.outputs or {} }) do
            for _, e in pairs(list) do
              local count = #lines > 2 and 8 or (e.valid and e.get_max_transport_line_index() or 0)
              if count > 2 then
                for o = 1, count do
                  q[#q + 1] = { e, o }
                end
              elseif count > 0 then
                q[#q + 1] = { e, i }
              end
            end
          end
        end
      end
    end
    if sent_uids then
      lane_uids[key] = sent_uids
      lane_special[key] = special
      if #p.raw == wrote_from then
        p.emptied[#p.emptied + 1] = key
      end
    end
    end
    end
    ::next_line::
  end
  -- What counts towards the cap: its items (stacks), held ones too, and a weight a lane.
  return items + held + weight, units + items * (1 + WRITE_UNITS)
end

-- Ends the round at the start of ring `ring`: what was read of it is dropped, and `fr` says the
-- square reaches only that far.
local function cut(round, ring)
  -- Lanes still queued along lines that moved on are read on the ticks left (read), not all on
  -- the due tick (on the owner's save 500-2,400 lanes, 3-26 ms in one tick).
  round.cut, round.done = ring, not (round.force_q and #round.force_q > 0)
  -- What of the ring was read before it went over (at least what it holds), for the next round.
  round.edge_need = round.items - round.ring_items
  round.items = round.ring_items
  -- Lanes checked in the ring that is dropped are read in full next time: the client won't have
  -- what they hold now.
  local lanes = storage.f3d.bl
  if lanes then
    for _, key in ipairs(round.ring_keys) do
      lanes[key] = nil
    end
  end
  local p = payload(round)
  if not p then
    return
  end
  local n = p.mark[1]
  for j = n * 4 + 1, #p.raw do
    p.raw[j] = nil
  end
  for j = n + 1, #p.vx do
    p.vx[j], p.vy[j], p.at[j], p.lk[j], p.st[j] = nil, nil, nil, nil, nil
  end
  for j = p.mark[4] + 1, #p.emptied do
    p.emptied[j] = nil
  end
  for j = p.mark[2] + 1, #p.fresh do
    p.fresh[j] = nil
  end
  for j = p.mark[3] + 1, #p.quality do
    p.quality[j] = nil
  end
  -- Parts already written that reach into the dropped ring are written again.
  if p.written > n then
    local keep = floor(n / M.items_per_message)
    for j = keep + 1, #p.bodies do
      p.bodies[j], p.tails[j], p.emptied_upto[j] = nil, nil, nil
    end
    if (p.emptied_upto[keep] or 0) > #p.emptied then
      p.emptied_upto[keep] = #p.emptied
    end
    p.written = keep * M.items_per_message
  end
end

-- Writes out every whole part read (all that is left with `all`).
local function write_parts(p, target, all)
  while #p.vx - p.written >= M.items_per_message or (all and #p.vx > p.written) do
    write_part(p, target)
  end
end

-- One lane queued by a line that moved on (read_belt's FORCE_MAX): {belt, line index}, read in
-- full if it is within the square and wasn't read in full this round. Returns what read_belt does,
-- or 0, 0.
local function force_lane(entry, p, now, round)
  local belt, i = entry[1], entry[2]
  if not (belt and belt.valid and belt.unit_number) or i > belt.get_max_transport_line_index() then
    return 0, 0
  end
  local pos = belt.position
  local dx, dy = pos.x - round.fx, pos.y - round.fy
  local ring = floor(math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy))
  if ring >= (round.cut or round.r) then
    return 0, 0
  end
  local lanes = storage.f3d.bl
  if not lanes then
    return 0, 0
  end
  local rec = lanes[belt.unit_number * LANE_KEYS + i]
  if rec and rec[10] == round.start then
    return 0, 0  -- read in full already this round
  end
  round.forced = (round.forced or 0) + 1
  if round.forced > FORCE_MAX then
    return 0, 0
  end
  return read_belt(belt, p, now, round, lanes, { [i] = true })
end

-- Reads belts (finding the next band's when one runs out) until `budget` units are spent or the
-- round is done.
local function read(round, budget, now, surface)
  local p = payload(round)
  -- The client's Belt updates (-1: Unlimited, every belt within its distance), else the mod's own.
  local cap = mp.item_cap(storage.f3d.bi_cap or M.max_items)
  if cap < 0 then
    cap = math.huge
  end
  local spent = 0
  while spent < budget do
    if round.cut or round.i > #round.belts then
      if round.cut or round.last_band then
        -- Lanes along lines that moved on, read in full before the update goes (see FORCE_MAX).
        local q = round.force_q
        if q and #q > 0 then
          local nl = table.remove(q)
          spent = spent + BELT_UNITS
          round.units = round.units + BELT_UNITS
          local n, units = force_lane(nl, p, now, round)
          round.items = round.items + n
          round.units = round.units + units
          spent = spent + units
          if p then
            write_parts(p, round.target)
          end
          goto continue
        end
        round.done = true
        return
      end
      local units = find_band(round, surface)
      round.units = round.units + units
      spent = spent + units
    else
      local ring = round.rings[round.i]
      if ring ~= round.ring then
        round.ring, round.ring_items, round.ring_keys = ring, round.items, {}
        if p then
          p.mark = { #p.raw / 4, #p.fresh, #p.quality, #p.emptied }
        end
        -- The ring the last update stopped at, which held too much to grow into then: left out
        -- again before it is read (its lanes are read in full each time, never sent: on the
        -- owner's save 108 of 264 lanes read in full an update), unless the rings inside it now
        -- hold less.
        local need = round.prev and ring == round.prev and storage.f3d.bi.edge_need
        if need and round.items + need > cap * GROW then
          cut(round, ring)
          round.edge_need = need
          return
        end
      end
      local belt = round.belts[round.i]
      round.i = round.i + 1
      spent = spent + BELT_UNITS
      round.units = round.units + BELT_UNITS
      if belt.valid then
        local n, units = read_belt(belt, p, now, round, storage.f3d.bl)
        round.items = round.items + n
        round.units = round.units + units
        spent = spent + units
        local limit = cap
        if round.prev then
          limit = ring < round.prev and cap * KEEP or cap * GROW
        end
        if round.items > limit then
          -- Back to the last whole ring: everything inside it, nothing of this one.
          cut(round, ring)
          return
        end
        -- Written out as they come (a cut writes again what it drops): their cost is counted
        -- with their reading, so the text is spread over the round's ticks too.
        if p then
          write_parts(p, round.target)
        end
      end
    end
    ::continue::
  end
end

-- On the tick an update is due and the round isn't finished: the ring being read is left out
-- unless it was just finished.
local function cut_short(round)
  round.short = true
  local next_ring = round.i <= #round.belts and round.rings[round.i] or round.band
  if next_ring ~= round.ring then
    round.cut, round.done = next_ring, true
  else
    cut(round, round.ring)
  end
end

-- Sends the round as one update, stamped `now`. What was written out for another tick (the
-- `rate` level changed the job's ticks meanwhile) is written again.
local function emit(round, now, period, lanes_left)
  local p = payload(round)
  pays[storage.f3d] = nil
  line_cache, next_cache = next_cache, {}
  if not p then
    return -- loaded mid-round: nothing to send this time
  end
  local k = now
  if round.target ~= now then
    p.bodies, p.tails, p.written, p.emptied_upto = {}, {}, 0, {}
  end
  -- An item that moved from a belt read later in the round on to one read earlier was read on
  -- neither. Missing from an update, the client would stop it for one and then jump it on, so an
  -- item read last time and not this time is carried on along its way, once, where it would be.
  -- (An item taken off the belt goes on for one update too, and then is gone.)
  local edge = floor(round.cut or round.r)
  local seen, raw, vx, vy, at = p.seen, p.raw, p.vx, p.vy, p.at
  for uid, c in pairs(known) do
    -- (Nor one last read on an underground's entrance: not read again, it went under the ground,
    -- and carried on it would be put over the gap, on the belt it passes under: truth-findings 7.)
    if not seen[uid] and not c[9] and not c[12] and c[6] and c[7] then
      local dt = k - c[6]
      local x, y = c[4] + c[7] * dt, c[5] + c[8] * dt
      if math.abs(x - round.fx) < edge and math.abs(y - round.fy) < edge then
        c[9] = true
        seen[uid] = c
        local m = #raw
        raw[m + 1], raw[m + 2], raw[m + 3], raw[m + 4] = uid, c[1], c[4], c[5]
        local j = m / 4 + 1
        vx[j], vy[j], at[j] = c[7], c[8], c[6]
        p.lk[j] = 0
        p.st[j] = c[10]
      end
    end
  end
  write_parts(p, k, true)
  if p.lanes and #p.emptied > (p.emptied_upto[#p.bodies] or 0) then
    -- Lanes read with nothing to send after the last part: one more part, with no items.
    local ln = {}
    for x = (p.emptied_upto[#p.bodies] or 0) + 1, #p.emptied do
      ln[#ln + 1] = p.emptied[x] .. ",0"
    end
    p.bodies[#p.bodies + 1] = ""
    p.tails[#p.bodies] = ',"ln":[' .. table.concat(ln, ",") .. "]"
    p.emptied_upto[#p.bodies] = #p.emptied
  end
  known = seen
  if p.lanes then
    -- Lanes no longer read (out of the square, their belt gone): the client drops their items.
    local dropped = {}
    for key, rec in pairs(lanes_left or {}) do
      dropped[#dropped + 1] = key
    end
    table.sort(dropped)
    for _, key in ipairs(dropped) do
      lane_uids[key], lane_special[key] = nil, nil
    end
    p.tails[1] = (p.tails[1] or ',"ln":[]') .. ',"dl":[' .. table.concat(dropped, ",") .. "]"
  end
  -- Like `mv`, every update is the full list, split into parts that share the tick `k`. Each part
  -- says which square it covers, so the client hands over to the far lane icons exactly where
  -- these items stop rather than round its own focus, which runs ahead while panning (G16), and
  -- `p`, the ticks between updates, so the client draws items far enough behind to glide evenly,
  -- and `w`, the work units the update took (w / p a tick; with what a round cut short for time
  -- would have needed), which Moving belt items' Automatic keeps within its share of the tick.
  transport.send_parts("bi", k, p.bodies,
    ',"fx":' .. world.fixed(round.fx) .. ',"fy":' .. world.fixed(round.fy) .. ',"fr":' .. floor(round.cut or round.r) .. ',"p":' .. period
      .. ',"w":' .. floor(round.need or round.units),
    p.tails)
  -- Quality (Space Age) only where some item has one, plus one empty list to clear it.
  local quality, fresh = p.quality, p.fresh
  if #quality > 0 or bq_sent then
    transport.send_now({ t = "bq", l = quality })
  end
  bq_sent = #quality > 0
  -- Only with /f3d-perf belt_fresh, and where something spoils.
  local per = 600  -- numbers a part: 300 items
  local parts = math.ceil(#fresh / per)
  for part = 1, parts do
    local slice = {}
    for i = (part - 1) * per + 1, math.min(part * per, #fresh) do
      slice[#slice + 1] = fresh[i]
    end
    transport.send_now({ t = "bf", part = part, parts = parts, l = slice })
  end
end

-- Tiles round the focus within which every item is sent: the client's choice (`bfar` n) if it
-- made one, as it asked (owner: the setting goes as far as it says, no other cap than its own Belt
-- updates); else the map setting, within the focus radius.
local function near_radius()
  local s = storage.f3d
  if s.near_r then
    return mp.item_r(s.near_r)
  end
  return math.min(settings.global["f3d-detail-radius"].value, s.focus.r)
end

-- Units read a tick: the client's choice (`bfar` u) if it made one. Smooth belt items (a u of
-- SMOOTH_FROM or more) wants an update every interval: each round is spread evenly over the
-- interval's ticks, sized by what the last round needed (b.work), never less than the mod's own
-- slice. (It read the whole round in one tick, which on the owner's save was a 50-90 ms tick
-- every 12-24 ticks; the game caught up to 59 UPS but its ticks came unevenly.)
local SMOOTH_FROM = 1000000
local function smooth()
  local u = storage.f3d.bi_units
  return u ~= nil and u >= SMOOTH_FROM
end
local function units_per_tick()
  local u = storage.f3d.bi_units
  if smooth() then
    local b = storage.f3d.bi
    local period = rate.period("bi", settings.global["f3d-detail-interval"].value)
    -- Half as much again: a round bigger than the last still ends before its due tick.
    return math.max(M.units_per_tick, ceil(((b and b.work) or 0) * 1.5 / math.max(1, period - 1)))
  end
  return u or M.units_per_tick
end
M.read_units = function() return units_per_tick() end  -- for tests

-- Belt units per work-budget unit (budget.lua): measured on the owner's save, belt items' share
-- of 60 such units a tick took 3.7 ms, a budget unit being ~20 us.
M.UNITS_PER_BUDGET_UNIT = 20

-- What reading belts will take this tick, in work-budget units: charged before the tick's other
-- jobs ask for room (budget.admit), so they keep off it. From storage alone.
function M.planned_units()
  local s = storage.f3d
  if s.client and s.client.bs then
    return belt_sim.planned_units()
  end
  local b = storage.f3d.bi
  if not b or near_radius() <= 0 then
    return 0
  end
  return math.floor(units_per_tick() / M.UNITS_PER_BUDGET_UNIT)
end

-- How many ticks a round of `work` units takes.
local function ticks_for(work)
  if smooth() then
    -- Started a whole interval ahead whatever the headroom in its share.
    return math.max(1, rate.period("bi", settings.global["f3d-detail-interval"].value) - 1)
  end
  return math.max(1, ceil(work / units_per_tick()))
end

-- For tests: the round in progress, or nil.
function M.round()
  return storage.f3d.bi and storage.f3d.bi.round
end

function M.tick()
  local r = near_radius()
  local s = storage.f3d
  -- A client that simulates belts itself (`bs` in its hello) gets `bs` instead (belt_sim.lua).
  if s.client and s.client.bs then
    s.bi, s.bl, pays[s] = nil, nil, nil
    return belt_sim.tick_with_viewer()
  elseif s.bs then
    belt_sim.reset()
  end
  if r <= 0 then
    s.bi, pays[s] = nil, nil
    return
  end
  local interval = settings.global["f3d-detail-interval"].value
  local b = s.bi
  if not b then
    b = { m = 1, dues = 0, work = 0 }
    s.bi = b
  end
  -- Lanes are kept for a client that keeps them (`bl` in its hello).
  if s.client and s.client.bl then
    s.bl = s.bl or {}
  else
    s.bl = nil
  end
  local now = game.tick
  -- The job's ticks: every detail interval, stretched by the client's `rate` level. An update is
  -- sent on every m-th of them, m as many as a round of this size needs.
  local period = rate.period("bi", interval)
  if rate.due("bi", interval) then
    b.dues = b.dues + 1
  end
  local due = b.dues >= b.m
  local surface = world.surface()
  local round = b.round
  -- (A round saved by a bridge before 0.1.2, the public 0.1.1 among them, has no ring_keys or
  -- count, which reading with kept lanes indexes: it starts over.)
  if round and (round.si ~= surface.index or not round.ring_keys) then
    round, b.round = nil, nil
  end
  -- A round starts as late as it can and still be read by the tick it is due; with lanes kept, a
  -- tick earlier every other update (M.lane_jitter: the time between a lane's checks is then odd).
  local target = b.last and b.last + b.m * period
  local early = (s.bl and M.lane_jitter and (b.count or 0) % 2 == 1) and 1 or 0
  if not round and (due or (target and now >= target - ticks_for(b.work) + 1 - early)) then
    local f = s.focus
    round = { start = now, si = surface.index, fx = f.x, fy = f.y, r = r, target = due and now or target,
      band = 0, belts = {}, rings = {}, i = 1, ring = -1, ring_items = 0, items = 0, units = 0,
      ring_keys = {}, count = b.count or 0, prev = b.fr }
    b.round = round
    pays[s] = { id = now, raw = {}, vx = {}, vy = {}, at = {}, bodies = {}, written = 0, lk = {}, st = {}, tails = {}, emptied = {},
      lanes = s.bl ~= nil, belt_fresh = perf.on("belt_fresh"), fresh = {}, quality = {}, seen = {}, held_only = {}, emptied_upto = {}, mark = { 0, 0, 0, 0 } }
  end
  if round and not round.done then
    -- On its due tick what is left is read up to DUE_BURST slices, smooth or not; past that the
    -- square stops at the last whole ring read (cut short), and the next round, sized from what this
    -- one would have needed, catches up in a round or two. (Smooth read whatever was left: running
    -- from an empty stretch, where a round is small and Automatic grows its cap, into the busy belts
    -- of Zenith Test, one due tick read 50,000 units, 374 ms.)
    local burst = units_per_tick() * DUE_BURST
    read(round, due and burst or units_per_tick(), now, surface)
    -- (A round the cap already cut has only lanes queued along lines left, which the update reads
    -- below: cutting it again would drop what they read and let go of the cap's edge.)
    if due and not round.done and not round.cut then
      cut_short(round)
    end
  elseif round and not due and payload(round) then
    -- Read ahead of time: the last part is written now rather than on the tick it is sent.
    write_parts(payload(round), round.target, true)
  end
  if not due then
    return
  end
  -- What the next round will need, from this one. It takes more due ticks at once when it needs
  -- them; fewer only once it fits well within them, so m doesn't flip back and forth (each change
  -- moves the client's glide). A round cut short for time would have needed more: it is taken as
  -- needing up to twice what it read (by the area it covered), so m catches up in a few rounds.
  local work = round.units
  if round.short and round.cut < round.r then
    work = ceil(round.units * math.min(2, (round.r * round.r) / math.max(1, round.cut * round.cut)))
  end
  -- What the update needed, for `bi` w: a round cut short for time would have needed more.
  local short_of = work - round.units
  local need = smooth() and 1 or ceil(ticks_for(work) / period)
  if smooth() then
    b.m = 1
  elseif need > b.m then
    b.m = need
  elseif need < b.m and ticks_for(work * 1.1) <= (b.m - 1) * period then
    b.m = b.m - 1
  end
  -- Lanes not checked this round are forgotten (and the client told to drop them).
  local left = nil
  if s.bl then
    left = {}
    for key, rec in pairs(s.bl) do
      if rec[4] ~= round.start then
        left[key] = true
      end
    end
    for key in pairs(left) do
      s.bl[key] = nil
    end
  end
  -- Lanes along lines that moved on, not read yet (the cap or time ended the round first): read
  -- now, so the update has whole lines (FORCE_MAX).
  local q = round.force_q
  if q and #q > 0 then
    local p = payload(round)
    while #q > 0 do
      local _, units = force_lane(table.remove(q), p, now, round)
      round.units = round.units + units
    end
    if p then
      write_parts(p, round.target)
    end
  end
  round.need = round.units + short_of
  emit(round, now, b.m * period, left)
  b.round, b.dues, b.last, b.work = nil, 0, now, work
  -- The square it covered, where far lane icons needn't be read (far_tick).
  b.sq = { round.fx, round.fy, floor(round.cut or round.r) }
  -- Where this update stopped, if the cap stopped it: the next keeps it unless well past the cap.
  b.fr = round.cut and not round.short and floor(round.cut) or nil
  b.edge_need = b.fr and round.edge_need or nil
  b.count = (b.count or 0) + 1
end


---------------------------------------------------------------------------------------------
-- Belts far away (`bfar`): past the detail radius the client draws each lane as one icon of what
-- it carries, as Factorio's zoomed-out view reads. The client sets how far (`bfar` command, r in
-- tiles, 0 off). Subscribed chunks within r of the focus are read far_belts_per_tick belts a tick
-- (fewer at a slower `rate`), round and round, and a chunk is sent only when what its lanes carry changed:
-- {t = "bfar", cx, cy, l = [x, y (1/256 tile), direction, lane 1 item id, lane 2 item id, ...],
-- c = [lane 1 count, lane 2 count, ...]}, 0 for an empty lane; an empty l clears the chunk. The
-- counts (items on that lane of that belt, at most 4) let the client draw a full belt full (G17),
-- and h how high to pile them when there are more items than that (stack inserters' stacks). By
-- items, not stacks: counted by stacks, a lane of a few stacks of 4 drew a few icons with holes
-- between them, which from afar read as gaps on a full belt (owner: "we didn't have gaps in 0.1.1").

-- What a far lane carries changes slowly and is drawn small, so a round over the chunks starts at
-- most every FAR_ROUND_TICKS, reading far_belts_per_tick belts a tick. A belt costs about 12-25 us
-- (two get_contents) on the owner's save, and a busy chunk holds 700: read whole in one tick (and
-- written out at its end), one chunk cost up to 48 ms. So a chunk is read over as many ticks as it
-- needs too.
M.far_belts_per_tick = 100
local FAR_ROUND_TICKS = 180
local FAR_WAKE_TICKS = 6
local FAR_FRESH_WARM_TICKS = 60
local FAR_MIN_BELTS = 10
-- Finding a chunk's belts costs about a twentieth of reading them.
local FAR_FIND_PER_BELT = 20
local FAR_FINDS_PER_TICK = 6
local FAR_FIND_EXTRA_COST = 4
local FAR_FINISH_PER_TICK = 2
-- Chunks this far past r are read too (a chunk's half diagonal is 23): the round is fixed round the
-- focus where it began, and while the camera pans chunks coming into r must already be there (G17).
local FAR_MARGIN = 48
-- Coalesce camera and subscription changes. Only the schedule is reconsidered,
-- never the per-tick read budget or the safety/empty-chunk polling cadence.
local EDGE_PLAN_TICKS = 15

-- The round in progress (queue, next; cur, the chunk being read: {key, c, belts, i, l, counts, piles,
-- stacked}) and what each chunk last sent, per client (storage.f3d is the client being served),
-- changed only from on_tick and commands.
local function far_state()
  local s = storage.f3d
  s.far = s.far or { queue = {}, next = 1, sent = {}, empty = {} }
  s.far.empty = s.far.empty or {}
  s.far.done = s.far.done or {}
  s.far.dirty = s.far.dirty or {}
  s.far.inside = s.far.inside or {}
  s.far.straddle = s.far.straddle or {}
  s.far.force = s.far.force or {}
  return s.far
end

local function forget_far_chunk(far, key)
  far.sent[key] = nil
  far.done[key] = nil
  far.dirty[key] = nil
  far.empty[key] = nil
  far.inside[key] = nil
  far.straddle[key] = nil
  far.force[key] = nil
  if far.edge and far.edge.partial then
    far.edge.partial[key] = nil
  end
end

-- Static far icons (far-static, the default for a client that says `bfar` st 1): a far lane icon is a picture
-- of what its lane carried, not polled. A chunk is read once (its first snapshot: far.done = the tick), then
-- again only when a belt in it is built, removed, rotated or upgraded (far.dirty, tracker.listeners), when the
-- client asks (`bfr`), or by the slow safety refresh (`/f3d-perf bfar_safety <seconds>`, 300 by default, 0
-- off), a few chunks a round so they spread out. V2 also warms the inside edge before it moves.
-- The standard walk handoff caches both sides of the edge for the client to clip in its shader. `/f3d-perf
-- bfar_rounds on` (or a client without st): every chunk read again every round and sent when it changed, as
-- before.
-- (Full-view) The square whose far lanes aren't read: a full-view client simulates out to fs_r but draws items
-- only within the draw window (`bfar` n), so past it its far lanes are far-static snapshots: the square the
-- simulation covered, cut to the draw window. Not full-view: the square as given.
local function draw_cover(sq)
  if not sq or not bs_options.fs_on() then
    return sq
  end
  local d = bs_options.draw_radius()
  if sq[3] <= d then
    return sq
  end
  return { sq[1], sq[2], d }
end

local function far_static(s)
  return s and s.far_st and not perf.on("bfar_rounds")
end

-- Re-check chunks cached as having no belts every this many rounds (catches script-spawned belts;
-- normal builds/mines clear the chunk at once through tracker.listeners).
local FAR_EMPTY_EVERY = 10

local function mark_far_dirty(cs, key)
  if cs and cs.far and cs.far.empty then
    cs.far.empty[key] = nil
    if cs.far.dirty then
      cs.far.dirty[key] = true
      if far_static(cs) then
        cs.far.wake = true
      end
    end
  end
end

tracker.listeners[#tracker.listeners + 1] = function(entity)
  if not (entity and entity.valid and registry.BELT_SET[entity.type]) or teams.hides(entity) then
    return
  end
  local p = entity.position
  local key = floor(p.x / 32) .. "," .. floor(p.y / 32)
  mark_far_dirty(storage.f3d, key)
  if storage.f3d_clients then
    for _, cs in pairs(storage.f3d_clients) do
      mark_far_dirty(cs, key)
    end
  end
end

-- (map_teams.lua) A chunk that came into sight: another team's belts in it have not been read.
world.sight_listeners[#world.sight_listeners + 1] = function(key)
  mark_far_dirty(storage.f3d, key)
end

-- A full lane holds 4 items (or stacks) a belt.
local FAR_MAX_COUNT = 4

-- The item a lane carries most of, by id (0: empty), how many icons it gets (its items, at most
-- FAR_MAX_COUNT) and how high they are piled (the items over those icons, rounded up: 1 to MAX_STACK).
local function lane_item(line, f)
  if #line == 0 then
    return 0, 0, 1
  end
  if bs_write.bytes.on then
    bs_write.count_read("bfar")
  end
  local gc = f and f[4]
  if f and not gc then
    gc = line.get_contents
    f[4] = gc
  end
  local contents = gc and gc() or line.get_contents()
  local n = #contents
  local best, most, all = nil, 0, 0
  if n == 1 then
    local it = contents[1]
    best, all = it.name, it.count
  elseif n > 1 then
    for idx = 1, n do
      local it = contents[idx]
      local c = it.count
      all = all + c
      if c > most or (c == most and (best == nil or it.name < best)) then
        best, most = it.name, c
      end
    end
  end
  local icons = math.min(all, FAR_MAX_COUNT)
  local pile = icons > 0 and math.min(MAX_STACK, ceil(all / icons)) or 1
  return best and registry.item_id(best) or 0, icons, pile
end

-- Starts reading a chunk: its belts. Reuses belt_sim's deterministic chunk belt cache (`b.bc`) when clean
-- and fresh so walking doesn't issue duplicate `find_entities_filtered` calls. Returns cur, found_count, from_cache.
local function far_find(surface, types, key, c, cached)
  local belts = {}
  local hidden = teams.filter() -- (map_teams.lua: another team's belts out of sight)
  if teams.unknown(surface, c[1], c[2]) then -- (read once it is explored: sight_listeners)
    return { key = key, c = c, belts = belts, i = 1, l = {}, counts = {}, piles = {}, bin = transport.binary(2) or nil }, 0, true
  end
  if cached then
    local cn = #cached
    for idx = 1, cn do
      local belt = cached[idx][1]
      if not (hidden and belt.valid and hidden(belt)) then
        belts[#belts + 1] = belt
      end
    end
    return { key = key, c = c, belts = belts, i = 1, l = {}, counts = {}, piles = {}, bin = transport.binary(2) or nil }, cn, true
  end
  local x0, y0 = c[1] * 32, c[2] * 32
  local found = surface.find_entities_filtered({ area = { { x0, y0 }, { x0 + 32, y0 + 32 } }, type = types })
  local fn = #found
  for idx = 1, fn do
    local belt = found[idx]
    local p = belt.position
    if p.x >= x0 and p.x < x0 + 32 and p.y >= y0 and p.y < y0 + 32 and not (hidden and hidden(belt)) then
      belts[#belts + 1] = belt
    end
  end
  return { key = key, c = c, belts = belts, i = 1, l = {}, counts = {}, piles = {}, bin = transport.binary(2) or nil }, fn, false
end

local function read_far_lane(belt, clines, get_line, idx)
  if clines and clines[idx] then
    return lane_item(clines[idx], belt_sim.cached_fns(clines, idx))
  end
  return lane_item((get_line or belt.get_transport_line)(idx))
end

-- Reads up to `budget` of the chunk's belts; returns how many it read. Each belt's numbers are
-- written as text as it is read: turning a busy chunk's 5,000 numbers into text at its end cost
-- 7 ms in one tick (2.1.23, the owner's save). For a client that gets binary frames (cur.bin) they
-- stay numbers, packed at the end (string.pack: about 31 ns a number). `sq` (optional, for a belt-simulating
-- client): belts strictly inside the simulation's square are already drawn moving, so skip reading them.
local function far_read(cur, budget, sq)
  -- A chunk half read in a save from before piles (0.1.1) has none: the save keeps its client, and
  -- this runs for it until that client times out or says hello again (far_reset).
  cur.piles = cur.piles or {}
  local bin = transport.binary(2)
  if (cur.bin or false) ~= bin then
    -- (The client's hello changed the format while the chunk was half read: read again from its start.)
    cur.i, cur.l, cur.counts, cur.piles, cur.stacked, cur.bin = 1, {}, {}, {}, nil, bin or nil
    cur.retry_on_exit, cur.clipped, cur.partial, cur.masked = nil, nil, nil, nil
  end
  local belts, l, counts, piles = cur.belts, cur.l, cur.counts, cur.piles
  local small = transport.small
  local read = 0
  local sx, sy, sr
  if sq then
    sx, sy, sr = sq[1], sq[2], sq[3] - 1
  end
  local split_fix = perf.on("splitter_fix")
  local nb = #belts
  while read < budget and cur.i <= nb do
    local belt = belts[cur.i]
    cur.i = cur.i + 1
    read = read + 1
    -- (A belt belt_sim loads outside its square (area trace) has no icons: its items are drawn moving.)
    if belt.valid then
      local unit = belt.unit_number
      if not (unit and belt_sim.hidden(unit)) then
        local p = belt.position
        if sx and math.abs(p.x - sx) < sr and math.abs(p.y - sy) < sr then
          cur.clipped = true
        else
          local a, na, ha, b, nb_cnt, hb
          local clines = unit and belt_sim.cached_lines(unit)
          local get_line = clines == nil and belt.get_transport_line or nil
          local ws = cur.warm_bs and unit and cur.warm_bs[unit] or nil
          if ws and ws[1] ~= nil and ws[4] ~= nil then
            a, na, ha, b, nb_cnt, hb = ws[1], ws[2], ws[3], ws[4], ws[5], ws[6]
            if belt_sim.counts then
              belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 2
            end
          else
            local bt = split_fix and belt.type or nil
            if split_fix and (bt == "splitter" or bt == "lane-splitter") then
              local max_l = clines and #clines or belt.get_max_transport_line_index()
              if bt == "splitter" and max_l >= 8 then
                if ws and ws[1] ~= nil then
                  a, na, ha = ws[1], ws[2], ws[3]
                  if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
                else
                  a, na, ha = read_far_lane(belt, clines, get_line, 5)
                  if a == 0 then
                    a, na, ha = read_far_lane(belt, clines, get_line, 7)
                  end
                  if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
                end
                if ws and ws[4] ~= nil then
                  b, nb_cnt, hb = ws[4], ws[5], ws[6]
                  if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
                else
                  b, nb_cnt, hb = read_far_lane(belt, clines, get_line, 6)
                  if b == 0 then
                    b, nb_cnt, hb = read_far_lane(belt, clines, get_line, 8)
                  end
                  if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
                end
              elseif bt == "lane-splitter" and max_l >= 4 then
                if ws and ws[1] ~= nil then
                  a, na, ha = ws[1], ws[2], ws[3]
                  if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
                else
                  a, na, ha = read_far_lane(belt, clines, get_line, 3)
                  if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
                end
                if ws and ws[4] ~= nil then
                  b, nb_cnt, hb = ws[4], ws[5], ws[6]
                  if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
                else
                  b, nb_cnt, hb = read_far_lane(belt, clines, get_line, 4)
                  if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
                end
              else
                a, na, ha = read_far_lane(belt, clines, get_line, 1)
                b, nb_cnt, hb = read_far_lane(belt, clines, get_line, 2)
              end
            else
              if ws and ws[1] ~= nil then
                a, na, ha = ws[1], ws[2], ws[3]
                if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
              else
                a, na, ha = read_far_lane(belt, clines, get_line, 1)
                if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
              end
              if ws and ws[4] ~= nil then
                b, nb_cnt, hb = ws[4], ws[5], ws[6]
                if belt_sim.counts then belt_sim.counts.warm_bs_hits = (belt_sim.counts.warm_bs_hits or 0) + 1 end
              else
                b, nb_cnt, hb = read_far_lane(belt, clines, get_line, 2)
                if cur.warm_bs and belt_sim.counts then belt_sim.counts.warm_bs_fallbacks = (belt_sim.counts.warm_bs_fallbacks or 0) + 1 end
              end
            end
          end
          -- A complete snapshot can straddle the edge. Remember only the bounds
          -- of missing lanes hidden at the time, not all the belts in the chunk.
          -- A repeat consumes the exposed gaps but keeps any still hidden.
          if cur.edge and (a == 0 or b == 0) then
            cur.partial = true
            local mask = cur.mask
            if mask and math.abs(p.x - mask[1]) < mask[3] - 1 and math.abs(p.y - mask[2]) < mask[3] - 1 then
              local m = cur.masked
              if m then
                m[1], m[2] = math.min(m[1], p.x), math.min(m[2], p.y)
                m[3], m[4] = math.max(m[3], p.x), math.max(m[4], p.y)
              else
                cur.masked = { p.x, p.y, p.x, p.y }
              end
            end
          end
          if a ~= 0 or b ~= 0 then
            if bin then
              local m = #l
              l[m + 1], l[m + 2], l[m + 3], l[m + 4], l[m + 5] = world.fixed(p.x), world.fixed(p.y), belt.direction, a, b
              m = #counts
              counts[m + 1], counts[m + 2] = na, nb_cnt
              piles[m + 1], piles[m + 2] = ha, hb
            else
              l[#l + 1] = world.fixed(p.x) .. "," .. world.fixed(p.y) .. "," .. small[belt.direction] .. ","
                .. (small[a] or a) .. "," .. (small[b] or b)
              counts[#counts + 1] = small[na] .. "," .. small[nb_cnt]
              piles[#piles + 1] = small[ha] .. "," .. small[hb]
            end
            cur.stacked = cur.stacked or ha > 1 or hb > 1
          end
        end
      end
    end
  end
  -- Warm chunks mark retry_on_exit ONLY when clipped or completely empty (#cur.l == 0),
  -- never when an arbitrary visible belt happens to have one empty lane.
  if cur.warm and cur.i > nb and (cur.clipped or (#belts > 0 and #l == 0)) then
    cur.retry_on_exit = true
  end
  return read
end

-- A binary chunk's blocks (docs/PROTOCOL.md, kind 18): l, c, then h (empty when no lane is piled).
local far_blocks_out = {}
local EMPTY_FAR_LIST = {}
local function far_blocks_pack(out, list)
  local n = #list
  out[#out + 1] = string.pack("<BI4", 4, n)
  if n > 0 then
    transport.pack_runs(out, list, 1, n, 4)
  end
end

local function far_blocks(cur)
  local out = far_blocks_out
  for i = #out, 1, -1 do
    out[i] = nil
  end
  far_blocks_pack(out, cur.l)
  far_blocks_pack(out, cur.counts)
  far_blocks_pack(out, cur.stacked and #cur.piles == #cur.counts and cur.piles or EMPTY_FAR_LIST)
  local res = table.concat(out)
  for i = #out, 1, -1 do
    out[i] = nil
  end
  return res
end

-- A chunk read whole: sent if what its lanes carry changed (or if explicitly forced via `bfr`).
local function far_finish(cur, far_sent)
  if cur.bin and transport.binary(2) then
    -- (Packed in pcall: a number string.pack refuses sends the chunk as text, below, its lists joined.)
    local ok, sig = pcall(far_blocks, cur)
    if ok then
      -- (An empty chunk never sent is not sent: as the text's ";", unless forced.)
      if cur.force or sig ~= (far_sent[cur.key] or (#cur.l == 0 and sig)) then
        far_sent[cur.key] = sig
        transport.send_frame(transport.KIND_BFAR, "bfar", string.pack("<I4i4i4", game.tick, cur.c[1], cur.c[2]) .. sig)
      end
      return
    else
      for i = #far_blocks_out, 1, -1 do
        far_blocks_out[i] = nil
      end
    end
  end
  local l, counts = table.concat(cur.l, ","), table.concat(cur.counts, ",")
  -- How high each lane's stacks are piled, only where some are (a stack inserter's).
  local h = cur.stacked and #cur.piles == #cur.counts and (',"h":[' .. table.concat(cur.piles, ",") .. "]") or ""
  local sig = l .. ";" .. counts .. h
  if cur.force or sig ~= (far_sent[cur.key] or ";") then
    far_sent[cur.key] = sig
    transport.send_text("bfar", ',"cx":' .. cur.c[1] .. ',"cy":' .. cur.c[2] .. ',"l":[' .. l .. '],"c":[' .. counts .. "]" .. h)
  end
end

-- {r, n, m, u}: how far (tiles) the client draws belt lanes, 0 stopping them; n, optional, how far
-- every item may be sent moving (MAX_NEAR at most; without n the map setting f3d-detail-radius,
-- within the focus radius); m, optional, the most items (stacks) and lanes an update reads before
-- it stops at the last whole ring (the client's Belt updates; 0: no cap, every belt within n;
-- without m, M.max_items): items move as far out as m allows and the far lane icons start there;
-- u, optional, the units of belt items read a tick (units_per_tick).
local MAX_NEAR = 640
local MIN_CAP, MAX_CAP = 200, 100000

-- `bre` {l = [lane key, ...]}: lanes a simulating client (`bs`) has otherwise than their drift
-- check says (belt_sim.lua).
function M.resend(cmd)
  belt_sim.resend(cmd)
end

-- `gre` {l = [group id, ...]}: lane groups a simulating client found otherwise than their summary (`gs`) says: each
-- read whole on one tick and sent as `gr` (belt_sim_group_read.lua, `/f3d-bs grp_read`).
function M.group_read(cmd)
  belt_sim.group_read(cmd)
end

function M.set_far(cmd)
  local s = storage.f3d
  local old_far, old_near, old_cap, old_st, old_fs = s.far_r, s.near_r, s.bi_cap, s.far_st, s.fs_r
  s.far_r = math.max(0, math.min(1024, math.floor(tonumber(cmd.r) or 0)))
  local n = tonumber(cmd.n)
  s.near_r = n and math.max(0, math.min(MAX_NEAR, math.floor(n))) or nil
  local m = tonumber(cmd.m)
  if m == 0 then
    s.bi_cap = -1  -- Unlimited
  else
    s.bi_cap = m and m > 0 and math.max(MIN_CAP, math.min(MAX_CAP, math.floor(m))) or nil
  end
  local u = tonumber(cmd.u)
  s.bi_units = u and u > 0 and math.max(100, math.min(10000000, math.floor(u))) or nil
  -- st 1: the client draws far icons as static snapshots (far_static).
  s.far_st = tonumber(cmd.st) == 1 or nil
  -- fs, optional: full-view belt simulation's simulated radius (tiles; `--belt-fullsim`), never less than the
  -- draw window n, at most FS_MAX_R (640). 0 or absent: off, everything as before (belt_sim_options.fs_on).
  local fs = tonumber(cmd.fs)
  s.fs_r = fs and fs > 0 and math.min(bs_options.FS_MAX_R, math.max(s.near_r or 0, math.floor(fs))) or nil
  local far = far_state()
  -- Changing the moving-item cap cannot change the contents of a complete static
  -- snapshot. Restarting here can starve dense chunks under Automatic.
  if far.complete and s.far_st and old_st and not old_fs and not s.fs_r and old_cap ~= s.bi_cap
    and old_far == s.far_r and old_near == s.near_r and (far.cur or far.next <= #far.queue) then
    return
  end
  if far.edge and far.cur then
    far.dirty[far.cur.key] = true  -- A cancelled refresh never reached far_finish.
  end
  if s.far_r == 0 then
    far.sent, far.done, far.inside, far.straddle, far.force, far.empty = {}, {}, {}, {}, {}, {}
    if far.edge and far.edge.partial then
      far.edge.partial = {}
    end
  end
  far.queue, far.next, far.started, far.cur, far.wake = {}, 1, nil, nil, (s.far_r > 0 and far_static(s)) or nil
end

-- `bfr` {c = [cx, cy, ...]}: chunks whose far icons the client wants read again (far_static), at most 256.
function M.far_request(cmd)
  local c = cmd.c
  local s = storage.f3d
  if type(c) ~= "table" or not s then
    return
  end
  local far = far_state()
  local any = false
  for i = 1, math.min(#c - 1, 511), 2 do
    local cx, cy = tonumber(c[i]), tonumber(c[i + 1])
    if cx and cy then
      local key = floor(cx) .. "," .. floor(cy)
      far.dirty[key] = true
      far.done[key] = nil
      far.empty[key] = nil
      far.force[key] = true
      if far.edge then
        far.edge.changed = true
      end
      any = true
    end
  end
  if any then
    local wake = ((s.far_r or 0) > 0 and far_static(s)) or nil
    far.wake = wake
    if wake then
      far.started = nil
    end
  end
end

local function far_queue_cmp(a, b)
  local pa, pb = a.prio or 1, b.prio or 1
  if pa ~= pb then
    return pa < pb
  end
  if a[3] == b[3] then
    return a[1] < b[1]
  end
  if a.warm then
    return a[3] > b[3]
  end
  return a[3] < b[3]
end

local function far_due_cmp(a, b)
  return a[4] < b[4] or (a[4] == b[4] and a[1] < b[1])
end

-- A masked empty lane has reached the one-tile handoff margin. A chunk
-- snapshot is atomic on the wire, so a refresh must include both lanes.
local function exposed(bounds, sq)
  if not sq then
    return true
  end
  local x, y, r = sq[1], sq[2], sq[3] - 1
  return bounds[1] <= x - r or bounds[2] <= y - r or bounds[3] >= x + r or bounds[4] >= y + r
end

local function edge_due(edge, s, cover, pending)
  if not edge or game.tick - edge.tick < EDGE_PLAN_TICKS * rate.factor("lanes") then
    return false
  end
  -- Never discard a safety refresh or periodic empty-chunk recheck.
  if pending and not pending.warm and edge.maintenance then
    return false
  end
  local sq = (s.bi and s.bi.sq) or cover or draw_cover(belt_sim.square())
  local x, y = sq and sq[1] or s.focus.x, sq and sq[2] or s.focus.y
  return edge.changed or x ~= edge.x or y ~= edge.y or (sq and sq[3]) ~= edge.r
end

function M.far_tick()
  local s = storage.f3d
  local r = mp.item_r(s.far_r or 0)
  local types = registry.belt_types()
  if r <= 0 or #types == 0 or not s.subs then
    return
  end
  local far = far_state()
  -- (far_lanes, perf.lua) A belt-simulating client draws lane icons only between the simulation's square
  -- and the far distance, round the square's middle: once the square reaches that far there is nothing
  -- to read (with the belt item distance equal to the far one, the client's own, every chunk once
  -- loaded). Joining, after a jump or with the square cut the icons fill in as before.
  local far_opt = perf.on("far_lanes")
  local bs_lanes = s.client and s.client.bs and far_opt
  local cover = bs_lanes and draw_cover(belt_sim.covered())
  if cover and cover[3] >= r then
    if far.edge then
      far.edge.changed = true
      if far.cur then
        far.dirty[far.cur.key] = true
      end
    end
    if far.cur or far.next <= #far.queue then
      far.queue, far.next, far.cur = {}, 1, nil
    end
    far.full_cover = true
    return
  elseif far.full_cover then
    far.full_cover = nil
    far.done = {}
    far.started = nil
    far.wake = nil
  end
  local account = perf.on("budget_account")
  local rlevel = rate.level()
  local bleft = account and work_budget.left() or nil
  if account and rlevel >= 2 and bleft <= 0 then
    return
  end
  local f = s.focus
  local static = far_static(s)
  local sq = (s.bi and s.bi.sq) or (bs_lanes and cover) or draw_cover(belt_sim.square())
  local cx0, cy0 = sq and sq[1] or f.x, sq and sq[2] or f.y
  local sq_r = sq and sq[3] or 0
  local idle_q = far.next > #far.queue and not far.cur
  local pending = far.queue[far.next]
  local edge = far.edge
  local lsq = far.last_sq
  local sq_moved = lsq == nil or math.abs(cx0 - lsq[1]) >= 8 or math.abs(cy0 - lsq[2]) >= 8
    or math.abs(sq_r - lsq[3]) >= 8 or sq_r < lsq[3]
  local sq_moved_far = lsq == nil or math.abs(cx0 - lsq[1]) >= 16 or math.abs(cy0 - lsq[2]) >= 16 or sq_r < lsq[3] - 4
  local wake_ready = far.started == nil or game.tick - far.started >= FAR_WAKE_TICKS
  local early = not far.cur and edge_due(edge, s, cover, pending)
  if not static and far.wake then
    far.wake = nil
  end
  local start_new = false
  local round_start = false
  if idle_q then
    if (static and far.wake) or early or (static and sq_moved and wake_ready)
      or far.started == nil or game.tick - far.started >= FAR_ROUND_TICKS * rate.factor("lanes") then
      start_new = true
      round_start = true
    else
      return
    end
  elseif not far.cur and (early or (static and (far.wake
      or (sq_moved_far and (far.started == nil or game.tick - far.started >= FAR_WAKE_TICKS * 2))))) then
    -- Between chunks while draining distant outer chunks: reprioritize so newly exposed handover
    -- chunks or explicit `bfr` requests jump ahead without interrupting any in-progress chunk read.
    start_new = true
  end
  local round_cost = 0
  if start_new then
    far.started = game.tick
    far.wake = nil
    far.last_sq = { cx0, cy0, sq_r }
    if idle_q then
      far.rounds = (far.rounds or 0) + 1
    end
    local recheck = round_start and (far.rounds or 0) % FAR_EMPTY_EVERY == 0
    local safety = round_start and static and perf.number("bfar_safety") * 60 or 0
    local due = {}
    -- The next round: subscribed chunks within r, nearest first; forget chunks no longer subscribed
    -- (the client dropped them, so they are sent again when they come back).
    far.queue, far.next = {}, 1
    bs_options.read_options()
    local walk_far_fix = bs_options.O.walk_far_fix
    -- Freeze the mask for this round, including multi-tick reads. Full-view simulation has
    -- its own draw window. On switching to complete snapshots, old clipped ones need a refresh.
    local complete = static and bs_lanes and walk_far_fix and not bs_options.fs_on()
    -- V2 (ef) has no V1 lane snapshots on exit. Read the inside margin once while the
    -- near renderer still owns it, rather than waiting a whole round after exposure.
    local warm_edge = complete and s.client.ef
    if warm_edge then
      edge = edge or { partial = {} }
      edge.tick, edge.changed = game.tick, nil
      edge.x, edge.y, edge.r = cx0, cy0, sq and sq[3]
      edge.mask = sq and { sq[1], sq[2], sq[3] }
    else
      edge = nil
    end
    far.edge = edge
    if complete and not far.complete then
      far.done, far.inside, far.straddle, far.empty = {}, {}, {}, {}
    end
    far.complete = complete
    local n_subs = 0
    local r2_lim = (r + FAR_MARGIN) * (r + FAR_MARGIN)
    local r2_out = r * r
    local near_prio_r = sq and math.max(sq_r + 96, 192) or 192
    local near_prio_r2 = near_prio_r * near_prio_r
    local sq_lo_x = sq and sq[1] - sq_r + 1
    local sq_hi_x = sq and sq[1] + sq_r - 1
    local sq_lo_y = sq and sq[2] - sq_r + 1
    local sq_hi_y = sq and sq[2] + sq_r - 1
    for key, c in pairs(s.subs) do
      n_subs = n_subs + 1
      local x0, y0 = c[1] * 32, c[2] * 32
      local dx, dy = x0 + 16 - f.x, y0 + 16 - f.y
      local d2 = dx * dx + dy * dy
      local outside = false
      if bs_lanes then
        local nx = math.max(x0 - cx0, 0, cx0 - x0 - 32)
        local ny = math.max(y0 - cy0, 0, cy0 - y0 - 32)
        outside = nx * nx + ny * ny > r2_out
      end
      local inside = sq and x0 + 0.5 > sq_lo_x and x0 + 31.5 < sq_hi_x
        and y0 + 0.5 > sq_lo_y and y0 + 31.5 < sq_hi_y
      local overlaps = sq and x0 + 31.5 > sq_lo_x and x0 + 0.5 < sq_hi_x
        and y0 + 31.5 > sq_lo_y and y0 + 0.5 < sq_hi_y
      local partial = edge and edge.partial[key]
      local retry = partial and exposed(partial, sq)
      if inside then
        far.straddle[key] = nil
        local in_warm_margin = warm_edge and not outside
          and math.max(math.abs(x0 + 16 - cx0), math.abs(y0 + 16 - cy0)) + 16 >= sq_r - FAR_MARGIN
        if not far.inside[key] then
          -- Re-entering near coverage invalidates any pre-entry far snapshot so belts that fill
          -- or change while covered are never reused stale on later departure.
          far.inside[key] = true
          if not (static and bs_lanes and not walk_far_fix) then
            far.done[key] = nil
          end
        elseif not in_warm_margin and far.done[key] ~= nil and not (static and bs_lanes and not walk_far_fix) then
          -- Moved deep into the inner core: drop entry-edge warm timestamp so the opposite exit
          -- margin will warm freshly when approached.
          far.done[key] = nil
        end
        if (in_warm_margin or (warm_edge and far.force[key])) and (far.done[key] == nil or far.dirty[key] or partial == false)
          and not (far_opt and not recheck and far.empty[key] and not far.sent[key] and not far.dirty[key]) then
          far.queue[#far.queue + 1] = { key, c, d2, warm = true, prio = 2 }
        else
          if static and bs_lanes then
            if walk_far_fix and not warm_edge then
              far.done[key] = nil
            elseif not walk_far_fix then
              far.done[key] = far.done[key] or game.tick
              far.dirty[key] = nil
            end
          else
            far.sent[key] = nil
            far.done[key] = nil
          end
          M.counts.far_skipped = M.counts.far_skipped + 1
        end
      else
        if far.inside[key] then
          far.inside[key] = nil
          local d = far.done[key]
          if type(d) ~= "number" or (not complete and game.tick - d > FAR_FRESH_WARM_TICKS) then
            far.done[key] = nil
          end
        end
        if overlaps then
          far.straddle[key] = true
        elseif far.straddle[key] then
          far.straddle[key] = nil
          local d = far.done[key]
          if type(d) ~= "number" or (not complete and game.tick - d > FAR_FRESH_WARM_TICKS) then
            far.done[key] = nil
          end
        end
        if static and far.done[key] and not far.dirty[key] and not retry then
          if safety > 0 and game.tick - far.done[key] >= safety and not outside and d2 <= r2_lim then
            due[#due + 1] = { key, c, d2, far.done[key], prio = 4 }
          else
            M.counts.far_skipped = M.counts.far_skipped + 1
          end
        elseif far_opt and not recheck and far.empty[key] and not far.sent[key] and not far.dirty[key] then
          M.counts.far_skipped = M.counts.far_skipped + 1
        elseif not outside and d2 <= r2_lim then
          local prio = (far.force[key] or retry or d2 <= near_prio_r2) and 1 or 3
          far.queue[#far.queue + 1] = { key, c, d2, prio = prio, first = edge and (retry or not far.sent[key]) or nil }
        end
      end
    end
    -- (static) The safety refresh: the oldest snapshots first, as many a round as spread them all over
    -- the safety period.
    if #due > 0 then
      if #due > 1 then
        table.sort(due, far_due_cmp)
      end
      local per_round = math.max(1, ceil(n_subs * FAR_ROUND_TICKS * rate.factor("lanes") / safety))
      for i = 1, math.min(#due, per_round) do
        far.queue[#far.queue + 1] = due[i]
      end
      M.counts.far_skipped = M.counts.far_skipped + math.max(0, #due - per_round)
    end
    if edge then
      edge.maintenance = recheck or #due > 0
    end
    -- Priority order: exposed near-handover & `bfr` (1) -> warm inside edge (2, outermost first) ->
    -- distant outer exposed chunks (3) -> slow safety refreshes (4).
    if #far.queue > 1 then
      table.sort(far.queue, far_queue_cmp)
    end
    for key in pairs(far.sent) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.done) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.dirty) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.empty) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.inside) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.straddle) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    for key in pairs(far.force) do
      if not s.subs[key] then
        forget_far_chunk(far, key)
      end
    end
    if n_subs > 40 then
      round_cost = ceil(n_subs / 80)
    end
  end
  local surface = world.surface()
  -- Static chunks are not polled as the square moves. Keep the near side of a straddling
  -- chunk in its one snapshot: v2 does not hand every departing tile to the icon renderer.
  -- far_read charges every belt, including the warm margin.
  local read_sq = bs_lanes and not far.complete and (cover or belt_sim.square()) or nil
  -- Slowed down (rate.lua): rounds start less often and read fewer belts a tick.
  local per = M.far_belts_per_tick
  local cap = math.max(math.min(FAR_MIN_BELTS, per), math.floor(per / rate.factor("lanes")))
  if account then
    if rlevel >= 2 then
      cap = math.min(cap, math.floor(bleft))
    elseif bleft > 0 then
      cap = math.min(cap, math.max(math.min(FAR_MIN_BELTS, per), math.floor(bleft)))
    else
      cap = math.min(cap, math.min(FAR_MIN_BELTS, per))
    end
  end
  local belts_left = cap
  local spent = round_cost
  local live_finds = 0
  local finished_nonempty = 0
  edge = far.edge
  while belts_left > 0 do
    local cur = far.cur
    if cur then
      local r_n = far_read(cur, belts_left, read_sq)
      belts_left = belts_left - r_n
      spent = spent + r_n
      if cur.i > #cur.belts then
        far.cur = nil
        -- A chunk the client dropped meanwhile is left for when it comes back.
        if s.subs[cur.key] then
          far_finish(cur, far.sent)
          if edge then
            if cur.edge then
              -- nil = complete, false = partial but visible (warm on return),
              -- bounds = partial and hidden (one refresh on actual exposure).
              edge.partial[cur.key] = cur.partial and (cur.masked or false)
            else
              edge.partial[cur.key] = nil
            end
          end
          local n_belts = cur.bin and floor(#cur.l / 5) or #cur.l
          if n_belts > 0 then
            local fin_cost = math.max(1, ceil(n_belts / 40))
            belts_left = belts_left - fin_cost
            spent = spent + fin_cost
            finished_nonempty = finished_nonempty + 1
          end
          -- False means a hidden lane was empty or clipped during a multi-tick read. Don't poll it
          -- under the square, but check again on exposure in case items arrived in the meantime.
          if not cur.masked and (cur.retry_on_exit or (cur.warm and #cur.belts > 0 and #cur.l == 0)) then
            far.done[cur.key] = false
          elseif cur.clipped then
            local cc = cur.c
            local x0, y0 = cc[1] * 32, cc[2] * 32
            local still_inside = sq and x0 + 0.5 > sq[1] - sq[3] + 1 and x0 + 31.5 < sq[1] + sq[3] - 1
              and y0 + 0.5 > sq[2] - sq[3] + 1 and y0 + 31.5 < sq[2] + sq[3] - 1
            far.done[cur.key] = still_inside and game.tick or false
          else
            far.done[cur.key] = game.tick
          end
          if finished_nonempty >= FAR_FINISH_PER_TICK then
            break
          end
        else
          forget_far_chunk(far, cur.key)
        end
      end
    elseif far.next <= #far.queue then
      local entry = far.queue[far.next]
      local ekey = entry[1]
      if edge_due(edge, s, cover, entry) then
        break  -- Replan next tick before starting another multi-tick read.
      end
      if not s.subs[ekey] then
        far.next = far.next + 1
        forget_far_chunk(far, ekey)
      else
        local is_dirty = far.dirty[ekey]
        local cached = not is_dirty and not far.force[ekey] and belt_sim.cached_chunk_belts(entry[2][1], entry[2][2])
        -- An empty scan may predate the subscription by up to CHUNK_REFRESH.
        -- Never promote it to a permanent static empty without a live lookup.
        if cached and static and #cached == 0 then
          cached = nil
        end
        if not cached and live_finds >= FAR_FINDS_PER_TICK then
          break
        end
        far.next = far.next + 1
        local found, from_cache
        far.cur, found, from_cache = far_find(surface, types, ekey, entry[2], cached)
        far.cur.warm = entry.warm
        far.cur.force = far.force[ekey] or nil
        far.force[ekey] = nil
        if entry.warm and not is_dirty and not far.cur.force and belt_sim.warm_chunk_lanes then
          far.cur.warm_bs = belt_sim.warm_chunk_lanes(storage.f3d.bs, entry[2][1], entry[2][2])
        end
        if edge and entry.warm then
          far.cur.edge = true
          far.cur.mask = edge.mask
        end
        -- (A change while it is read marks it again: read again next round.)
        far.dirty[ekey] = nil
        if far_opt then
          far.empty[ekey] = #far.cur.belts == 0 or nil
        end
        local find_cost
        if from_cache then
          find_cost = math.max(1, ceil(found / (FAR_FIND_PER_BELT * 2)))
        else
          live_finds = live_finds + 1
          find_cost = math.max(1, ceil(found / FAR_FIND_PER_BELT)) + (live_finds > 1 and FAR_FIND_EXTRA_COST or 0)
        end
        belts_left = belts_left - find_cost
        spent = spent + find_cost
      end
    else
      break
    end
  end
  if account and spent > 0 then
    work_budget.spend(spent, "bfar")
  end
end

-- A new world (handshake, surface change, resync): everything is sent again, and a round of belt
-- items in progress starts over.
function M.far_reset()
  storage.f3d.far = nil
  storage.f3d.bi = nil
  storage.f3d.bl = nil
  -- (A save from a bridge with straight runs kept these.)
  storage.f3d.bw, storage.f3d.bt, storage.f3d.bw_dirty, storage.f3d.bc = nil, nil, nil, nil
  pays[storage.f3d] = nil
  belt_sim.reset()
end

function M.cert_wb()
  return belt_sim.cert_wb()
end

return M
