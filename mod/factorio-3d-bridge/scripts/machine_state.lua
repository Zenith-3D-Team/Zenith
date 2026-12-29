-- What each machine near is doing, and how fast (`mst`, docs/PROTOCOL.md): one number a machine, status + 256 * a second
-- byte, for a client whose hello says `mst`. Fed by the state pass (movers.lua state_region), which reads every
-- machine's status anyway; the speed is read for a share of the machines a pass. A machine goes out only when its
-- number changed, or when nothing is known of it here: the client never forgets one, so a machine that comes back into
-- the area must be said again even when it only works at its normal speed.
--
-- s.mst (unit -> number sent), s.mst_turn (area -> its share's turn), s.mst_power (satisfied()), s.mst_slow (units
-- whose speed was read while their power was short) and s.mst_left (M.forget) are storage, from on_tick and commands. The
-- prototypes' speeds are module-local, the same on every peer. `mst` has no refresh, so whatever starts a client over
-- calls M.reset (session.lua, movers.reset), and lost reliable messages have it said again (M.say_again). There a number
-- below 0 is one to say again: -1 - the number.
--
-- Worms are in s.mst too, from enemies.lua (M.worms), their units in s.mst_worms: the state pass doesn't see them.

local transport = require("scripts.transport")
local perf = require("scripts.perf")
local tracker = require("scripts.tracker")
local obs_cache = require("scripts.obs_cache")
local machine_looks = require("scripts.machine_looks")

local M = {}

-- For tests and probes, never in storage: entities read for their speed, machines sent, beacons' module slots looked at.
M.counts = { speed_reads = 0, sent = 0, power_reads = 0, slot_reads = 0 }

local SLICES_NEAR = 10  -- every machine within 64 tiles once in 10 passes of 30 ticks
local SLICES_FAR = 4  -- and the rest once in 4 of its strip's, 120 ticks apart
-- Machines met for the first time have their speed read at once, this many a pass (one that crosses from one area into
-- the next while walking would else drop to its normal speed for seconds), and so have those whose power falls short or
-- is enough again; the rest wait for their turn, so a big base coming into range is no burst of reads.
local FIRST_READS = 40

local NORMAL = 16  -- 1.0x, or nothing to say
local WORKING, IDLE, NO_POWER, LOW_POWER, RAISED, NO_MODULES, RECHARGING, UNKNOWN = 0, 1, 6, 7, 12, 15, 16, 255

-- defines.entity_status by name -> the first byte; every status not named here is IDLE.
local CODES = {
  working = 0, normal = 0,
  no_research_in_progress = 1,
  no_minable_resources = 2,
  full_output = 3, waiting_for_space_in_destination = 3, not_enough_space_in_output = 3, full_burnt_result_output = 3,
  item_ingredient_shortage = 4, no_ingredients = 4, missing_science_packs = 4,
  disabled = 5, disabled_by_control_behavior = 5, disabled_by_script = 5,
  no_power = 6, not_plugged_in_electric_network = 6,
  low_power = 7,
  no_fuel = 8,
  frozen = 9,
  no_recipe = 10, recipe_not_researched = 10, recipe_is_parameter = 10,
  marked_for_deconstruction = 11,
  -- (12: RAISED, a worm; not a status.)
  fluid_ingredient_shortage = 13, missing_required_fluid = 13, no_input_fluid = 13,
  low_temperature = 14, input_fluid_too_cold = 14, input_fluid_too_hot = 14,
  no_modules_to_transmit = NO_MODULES,
  recharging_after_power_outage = 16,  -- (and a roboport's low_power: recharging())
}
local code_of  -- defines.entity_status value -> code

local function codes()
  if not code_of then
    code_of = {}
    for name, value in pairs(defines.entity_status) do
      code_of[value] = CODES[name] or IDLE
    end
  end
  return code_of
end

local function get_crafting_speed(e) return e.crafting_speed end
local function get_speed_bonus(e) return e.speed_bonus end
local function get_generated(e) return e.energy_generated_last_tick end
local function get_base_speed(proto) return proto.get_crafting_speed() end
local function get_max_power(proto, quality) return proto.get_max_power_output(quality) end
local function get_recharge_minimum(proto) return proto.recharge_minimum end
local function get_energy(e) return e.energy end
-- (secondary_demand: what machines ask for; laser turrets, served first, are not in it.)
local function get_satisfaction(e)
  local net = e.electric_network
  if net.object_name == "LuaElectricSubNetwork" then
    net = net.parent_network
  end
  return net.flow_last_tick.secondary_demand_usage
end

local function sixteenths(factor)
  return math.max(1, math.min(255, math.floor(factor * 16 + 0.5)))
end

-- A crafting machine's speed over its prototype's at normal quality, so a better quality turns faster too (the limits
-- in the prototypes are 0.25 and 5 times that same speed), within the limits its prototype gives its animation.
local bases = {}  -- prototype name -> { speed, min, max }, or false: always drawn at 1.0x
local function crafting(e, _, power)
  local name = e.name
  local base = bases[name]
  if base == nil then
    local looks = machine_looks.of(name)
    local ok, speed = pcall(get_base_speed, e.prototype)
    base = false
    if not looks.fixed and ok and speed and speed > 0 then
      base = { speed, looks.min, looks.max }
    end
    bases[name] = base
  end
  if not base then
    return NORMAL
  end
  local ok, speed = pcall(get_crafting_speed, e)
  if not ok or not speed then
    return NORMAL
  end
  return sixteenths(math.max(base[2], math.min(base[3], speed * power)) / base[1])
end

local function drill(e, _, power)
  local ok, bonus = pcall(get_speed_bonus, e)
  return ok and bonus and sixteenths((1 + bonus) * power) or NORMAL
end

-- Its load in quarters (never under one: Factorio's minimum), another only when it is well past the middle between two:
-- every engine of a network carries the same share, so all of them would change whenever the demand wobbles.
local QUARTER_SLACK = 0.75
local max_power = {}  -- prototype name -> { quality name -> most energy a tick }, false: unknown
local function generator(e, old)
  local ok, now = pcall(get_generated, e)
  if not ok or not now then
    return NORMAL  -- (documented for `generator` only, not for a burner generator)
  end
  local name, quality = e.name, e.quality
  local of = max_power[name]
  if not of then
    of = {}
    max_power[name] = of
  end
  local most = of[quality.name]
  if most == nil then
    local ok2, v = pcall(get_max_power, e.prototype, quality)
    most = ok2 and v and v > 0 and v or false
    of[quality.name] = most
  end
  if not most then
    return NORMAL
  end
  local quarters = math.max(1, math.min(4, now / most * 4))
  if old and math.abs(quarters - old / 4) < QUARTER_SLACK then
    return old
  end
  return 4 * math.floor(quarters + 0.5)
end

-- What a beacon holds in its first two module slots (a mod's beacon may have more): the second byte has the colour of
-- slot 1's module in the low and of slot 2's in the high four bits, 0 an empty one. A colour is its place, from 1, among
-- the modules' different second beacon tints (the one Factorio's own beacon takes), modules by name: the client makes the
-- same list from `looks.bt` (docs/PROTOCOL.md). For a client whose hello says `mt`, above that byte: two bits each for
-- the two modules' tiers, 1 to 3 (a higher one is said as 3, as its highest picture is drawn), 0 an empty slot.
local NO_TINT = 15  -- a module without a tint, or past the fourteenth
local function get_tint(proto) return proto.beacon_tint end
local function get_tier(proto) return proto.tier end
local function channel(v) return math.floor(math.max(0, math.min(1, v or 0)) * 255 + 0.5) end
local tint_codes  -- module's name -> code
local tiers  -- module's name -> 1 to 3

local function make_tint_codes()
  tint_codes, tiers = {}, {}
  local modules, names = prototypes.get_item_filtered({ { filter = "type", type = "module" } }), {}
  for name in pairs(modules) do
    names[#names + 1] = name
  end
  table.sort(names)
  local places, n = {}, 0
  for _, name in ipairs(names) do
    local ok, tints = pcall(get_tint, modules[name])
    local c = ok and tints and tints[2]
    local rgb = c and (channel(c.r or c[1]) * 256 + channel(c.g or c[2])) * 256 + channel(c.b or c[3]) or 0
    local code = NO_TINT
    if rgb > 0 then  -- (black: a tint that isn't set; the client leaves it out too)
      if not places[rgb] then
        n = n + 1
        places[rgb] = n
      end
      code = math.min(places[rgb], NO_TINT)
    end
    tint_codes[name] = code
    local ok2, tier = pcall(get_tier, modules[name])
    tiers[name] = math.max(1, math.min(3, ok2 and tier or 1))
  end
end

local function name_in(inv, i)
  M.counts.slot_reads = M.counts.slot_reads + 1
  local stack = inv[i]
  return stack.valid_for_read and stack.name or nil
end

-- The names in slots 1 and 2. get_contents has no slots, so they are looked at only when it doesn't say by itself: not
-- in an empty beacon, nor in one full of one kind.
local function get_slots(e)
  local inv = e.get_module_inventory()
  local modules = inv and inv.get_contents()
  local first = modules and modules[1]
  if not first then
    return nil, nil
  end
  local size = #inv
  if first.count >= size then
    return first.name, size > 1 and first.name or nil
  end
  return name_in(inv, 1), size > 1 and name_in(inv, 2) or nil
end

local function beacon(e, _, _, with_tiers)
  local ok, a, b = pcall(get_slots, e)
  if not ok or not (a or b) then
    return 0
  end
  if not tint_codes then
    make_tint_codes()
  end
  local v = (a and (tint_codes[a] or NO_TINT) or 0) + 16 * (b and (tint_codes[b] or NO_TINT) or 0)
  if with_tiers then
    v = v + 256 * ((a and (tiers[a] or 1) or 0) + 4 * (b and (tiers[b] or 1) or 0))
  end
  return v
end

-- How much of the energy the machines of its network ask for they get, 1/8 to 1: a machine runs that much slower.
-- Another eighth only when it is well past the middle between two (as for an engine's load): every machine of the network
-- would be sent again. Read once a network and pass. s.mst_power: network id -> { eighths, tick }.
local EIGHTH_SLACK = 0.75
local POWER_KEPT = 1200  -- ticks
local function satisfied(pass, e, unit)
  local id = obs_cache.electric_network_id(e, unit)
  if not id then
    return 1
  end
  local now = pass.power[id]
  if not now then
    M.counts.power_reads = M.counts.power_reads + 1
    pass.reads = pass.reads + 1
    local ok, share = pcall(get_satisfaction, e)
    local eighths = ok and share and math.max(1, math.min(8, share * 8)) or 8
    local kept = pass.power_kept[id]
    now = kept and math.abs(eighths - kept[1]) < EIGHTH_SLACK and kept[1] or math.floor(eighths + 0.5)
    pass.power[id] = now
    pass.power_kept[id] = { now, game.tick }
  end
  return now / 8
end

-- A roboport that starts again after its energy ran out: Factorio shows its battery icon until its buffer holds the
-- prototype's recharge_minimum. While its network is short it reads low_power then too, as does one that is only running
-- down, which shows none. `was`: its code before, nil when nothing is known of it.
local minimums = {}  -- prototype name -> joules, false: none
local function recharging(pass, e, code, was)
  if code ~= LOW_POWER then
    return code
  end
  local name = e.name
  local minimum = minimums[name]
  if minimum == nil then
    local ok, v = pcall(get_recharge_minimum, e.prototype)
    minimum = ok and v or false
    minimums[name] = minimum
  end
  if not minimum then
    return code
  end
  pass.reads = pass.reads + 1
  local ok, energy = pcall(get_energy, e)
  if not (ok and energy) or energy >= minimum then
    return code
  end
  -- (A quarter of it is what a new one starts with, and what one from nothing may have gained since the last look.)
  if was == nil or was == RECHARGING or was == NO_POWER or energy <= minimum / 4 then
    return RECHARGING
  end
  return code
end

local SECOND_OF = {
  ["assembling-machine"] = crafting, furnace = crafting, ["mining-drill"] = drill,
  generator = generator, ["burner-generator"] = generator, beacon = beacon,
}
-- Nothing is said of one before its second byte is read: a guess would be seen (a beacon without modules shines red).
local READ_FIRST = { beacon = true }

-- Everything kept for one client goes: it starts over, looks at another surface, or left.
function M.reset(s)
  s.mst, s.mst_turn, s.mst_power, s.mst_slow, s.mst_left, s.mst_worms = nil, nil, nil, nil, nil, nil
end

-- No more of it (switched off): the client forgets what it heard, once, and draws and shows as without `mst`.
function M.stop(s)
  if s.mst and s.client and s.client.mst then
    transport.send_machine_states({})
  end
  M.reset(s)
end

-- Reliable messages were lost: every machine is said again as its area is looked at, with the speed known of it.
function M.say_again(s)
  for unit, v in pairs(s.mst or {}) do
    if v >= 0 then
      s.mst[unit] = -1 - v
    end
  end
end

-- The client was sent the `del` of a machine that lives on (a mod moved it) and forgot this too.
tracker.on_moved_away = function(s, unit)
  local v = s.mst and s.mst[unit]
  if v and v >= 0 then
    s.mst[unit] = -1 - v
  end
end

local LEFT_KEPT = 600  -- ticks: longer than a round of the far strips when slowed down (480)

-- One area's pass (region 0: near, 1-4: a strip of the rest): what see() and finish() work on, or nil when the client
-- does not ask for `mst` or it is off.
function M.begin(s, region)
  if not (s.client and s.client.mst and perf.on("machine_state")) then
    M.stop(s)
    return nil
  end
  s.mst = s.mst or {}
  s.mst_turn = s.mst_turn or {}
  local slices = region == 0 and SLICES_NEAR or SLICES_FAR
  local turn = ((s.mst_turn[region] or -1) + 1) % slices
  s.mst_turn[region] = turn
  s.mst_power, s.mst_slow, s.mst_left = s.mst_power or {}, s.mst_slow or {}, s.mst_left or {}
  if region == 0 and turn == 0 then
    for id, kept in pairs(s.mst_power) do
      if game.tick - kept[2] > POWER_KEPT then
        s.mst_power[id] = nil
      end
    end
    for unit, left in pairs(s.mst_left) do
      if game.tick - left[2] > LEFT_KEPT then
        s.mst_left[unit], s.mst_slow[unit] = nil, nil
      end
    end
  end
  return { sent = s.mst, slices = slices, turn = turn, first = FIRST_READS, reads = 0, list = {}, codes = codes(),
    power = {}, power_kept = s.mst_power, slow = s.mst_slow, left = s.mst_left, tiers = s.client.mt }
end

-- One gone from its area: said again when it comes back. What it was is kept a while (s.mst_left: unit -> { number, tick }),
-- as walking takes machines from one area into the next: a roboport's code hangs on the one before, and more than a
-- pass's first reads keep their speed till their turn.
function M.forget(pass, unit)
  local v = pass.sent[unit]
  if v then
    pass.left[unit] = { v < 0 and -1 - v or v, game.tick }
    pass.sent[unit] = nil
  end
end

function M.see(pass, e, unit, etype, status)
  local old = pass.sent[unit]
  local again = old and old < 0
  if again then
    old = -1 - old
  end
  local met = not old
  local left = met and pass.left[unit]
  if left then
    old, again = left[1], true
    pass.left[unit] = nil
  end
  local was = old and old % 256
  local code = status and (pass.codes[status] or IDLE) or UNKNOWN
  if etype == "roboport" then
    code = recharging(pass, e, code, was)
  end
  local second = old and math.floor(old / 256) or NORMAL
  local read = SECOND_OF[etype]
  if code == NO_MODULES then  -- (a beacon: told at once when its modules are taken out)
    second = 0
  elseif read then
    -- (Running short of power at the speed read before, or the other way round: read at once too, as one just met. A
    -- beacon's colours don't hang on its power; those of one without modules are read at once when its status changes: it
    -- may have got some, unseen while it had no power.)
    local colours = READ_FIRST[etype]
    local low, slow = not colours and code == LOW_POWER, pass.slow[unit]
    local fresh = met or (low and not slow) or (code == WORKING and slow)
    if unit % pass.slices == pass.turn or (fresh and pass.first > 0)
        or (colours and second == 0 and code ~= was) then
      if fresh then
        pass.first = pass.first - 1
      end
      second = read(e, old and second, low and satisfied(pass, e, unit) or 1, pass.tiers)
      pass.slow[unit] = low or nil
      pass.reads = pass.reads + 1
    elseif not old and colours then
      return
    end
  end
  local v = code + 256 * second
  if v ~= old or again then
    pass.sent[unit] = v
    local list = pass.list
    list[#list + 1] = unit
    list[#list + 1] = v
  end
end

local function say(list)
  if #list > 0 then
    M.counts.sent = M.counts.sent + #list / 2
    transport.send_machine_states(list)
  end
end

-- Sends what changed. Returns the entities read for their speed.
function M.finish(pass)
  M.counts.speed_reads = M.counts.speed_reads + pass.reads
  say(pass.list)
  return pass.reads
end

-- Whether the client hears of worms now.
function M.hears_worms(s)
  return s.client and s.client.mst and perf.on("machine_state") and perf.on("states_near") and perf.on("worm_rise") or false
end

-- Every worm near (enemies.lua): `units` and beside them `up`, 1 raised, 0 folded, -1 not looked at this time. One not
-- among them any more is forgotten here, and said again when it comes back.
function M.worms(s, units, up)
  s.mst = s.mst or {}
  local sent, had, now, list = s.mst, s.mst_worms or {}, {}, {}
  for i, unit in ipairs(units) do
    now[unit] = true
    if up[i] >= 0 then
      local v = up[i] == 1 and RAISED or IDLE
      if sent[unit] ~= v then
        sent[unit] = v
        list[#list + 1] = unit
        list[#list + 1] = v
      end
    end
  end
  for unit in pairs(had) do
    if not now[unit] then
      sent[unit] = nil
    end
  end
  s.mst_worms = now
  say(list)
end

-- No more of them (`worm_rise` switched off): each is unknown to the client again, which guesses as without `mst`.
function M.stop_worms(s)
  local list = {}
  for unit in pairs(s.mst and s.mst_worms or {}) do
    if s.mst[unit] then
      s.mst[unit] = nil
      list[#list + 1] = unit
      list[#list + 1] = UNKNOWN
    end
  end
  s.mst_worms = nil
  if s.client and s.client.mst then
    say(list)
  end
end

return M
