# Bridge test slice 91_hands_rules.py
# What the bridge's character may do is what Factorio's own may: how far it mines and builds, which ore it takes, that its
# ore is counted, that it gets into wagons, that lava swallows what it drops, what a refused build says, and that a cargo
# landing pad lights up the map round it.

fresh_world()

send({"t": "hello", "v": 1, "sid": "hr", "w": 1})
tick(30)
hr_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
hr_c = g.storage.f3d.puppet
hr_s = F.surface
hr_main = hr_c.get_main_inventory()
hr_same = lua.eval("function(a, b) return a == b end")
F.inventory_space = 100000
lua.execute("for i = #F.flowed, 1, -1 do F.flowed[i] = nil end")


def hr_at(x, y):
    hr_c.position = lua.table_from({"x": x, "y": y})


def hr_give(name, n=5):
    hr_main.insert(lua.table_from({"name": name, "count": n}))


def hr_alive():
    send({"t": "hello", "v": 1, "sid": "hr", "w": 1})


def hr_mine(e, ticks):
    """Holds the button on `e` for that many ticks; the messages meanwhile."""
    got = []
    for i in range(ticks):
        if i % 300 == 0:
            hr_alive()
        if i % 20 == 0:
            send({"t": "mine", "u": 0, "p": hr_eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y)})
        tick(1)
        got += take()
    send({"t": "mine_stop"})
    tick(1)
    return got + take()


def hr_said(msgs):
    return [(m["text"], m.get("ls")) for m in of_type(msgs, "msg")]


# --- how far ore is mined from: 2.7 tiles to its collision box (0.1 about its middle), nothing added --------------------------------
hr_ore = spawn("iron-ore", 60.5, 0.5, amount=50)
hr_at(60.5 - 0.1 - 2.75, 0.5)
hr_msgs = hr_mine(hr_ore, 200)
check(hr_ore.amount == 50 and any(t == "Out of reach" for t, _ in hr_said(hr_msgs)),
      f"ore whose edge is 2.75 tiles away is out of reach: {hr_ore.amount} {hr_said(hr_msgs)}")
hr_at(60.5 - 0.1 - 2.65, 0.5)
hr_msgs = hr_mine(hr_ore, 1230)
hr_got = 50 - hr_ore.amount
hr_counted = [tuple(r.values()) for r in F.flowed.values()]
check(hr_got >= 10 and not hr_said(hr_msgs), f"at 2.65 tiles it is mined: {hr_got} {hr_said(hr_msgs)}")
check(sum(n for _, name, n in hr_counted if name == "iron-ore") == hr_got,
      f"every ore mined by hand is one more in the production statistics, once: {hr_got} mined, {hr_counted}")

# --- what the hand can't mine -----------------------------------------------------------------------
hr_hard = spawn("tungsten-ore", 60.5, 4.5, amount=50)
hr_at(60.5, 3.0)
hr_msgs = hr_mine(hr_hard, 700)
check(hr_hard.amount == 50 and any(t == "This needs a mining drill" for t, _ in hr_said(hr_msgs)),
      f"tungsten ore isn't mined by hand: {hr_hard.amount} {hr_said(hr_msgs)}")

# --- building: 10 tiles to the building's nearest edge -----------------------------------------------
hr_alive()
hr_at(100.5, 0.4)
hr_give("wooden-chest", 20)


def hr_build(item, x, y, **more):
    send({"t": "build", "item": item, "x": fixed(x), "y": fixed(y), "d": 0, **more})
    tick(1)
    return hr_said(take())


def hr_chests():
    return [e for e in hr_s.entities.values() if e.name == "wooden-chest" and e.position.x > 100]


hr_far = hr_build("wooden-chest", 111.5, 0.5)
check(hr_far and hr_far[0][0] == "Out of reach" and not hr_chests(), f"a chest whose edge is 10.5 tiles away isn't built: {hr_far}")
hr_near = hr_build("wooden-chest", 110.5, 0.5)
check(len(hr_chests()) == 1 and not hr_near, f"one whose edge is 9.5 tiles away is: {hr_near}")

# --- why something can't be built ---------------------------------------------------------------------
lua.execute("""
local solid = { layers = { object = true, item = true, player = true, water_tile = true, lava_tile = true } }
for _, n in ipairs({ "wooden-chest", "stone-furnace", "rail-signal", "pumpjack", "cargo-landing-pad" }) do
  prototypes.entity[n].collision_mask = solid
end
""")
for hr_i in range(103, 106):
    hr_s.set_tile(hr_i, 4, "water")
    hr_s.set_tile(hr_i, 6, "lava")
hr_in_way = ("Wooden chest is in the way", ["cant-build-reason.entity-in-the-way", ["entity-name.wooden-chest"]])
hr_give("stone-furnace")
hr_r = hr_build("stone-furnace", 110, 1)
check(hr_r == [hr_in_way], f"a furnace on a chest: the chest is in the way: {hr_r}")
hr_r = hr_build("wooden-chest", 110.5, 0.5, st=7)
check(hr_r == [hr_in_way], f"a chest on a chest says so too: {hr_r}")
hr_r = hr_build("wooden-chest", 108.5, 0.5, st=8) + hr_build("wooden-chest", 108.5, 0.5, st=8)
check(hr_r == [], f"but not the drag that just built it: {hr_r}")
# Rail signals. Like the game, a search by a type it hasn't got is an error: here one without Elevated Rails.
lua.execute("""
hr_find = F.surface.find_entities_filtered
F.surface.find_entities_filtered = function(f)
  for _, t in pairs(type(f.type) == "table" and f.type or { f.type }) do
    local known = false
    for _, p in pairs(prototypes.entity) do known = known or p.type == t end
    assert(known, "find_entities_filtered: unknown type " .. tostring(t))
  end
  return hr_find(f)
end
hr_elevated = {}
for name, p in pairs(prototypes.entity) do
  if string.find(p.type, "^elevated%-") or p.type == "rail-ramp" or string.find(p.type, "^legacy%-") then hr_elevated[name] = p end
end
for name in pairs(hr_elevated) do prototypes.entity[name] = nil end
""")


def hr_why(name, x, y):
    return tuple(g.package.loaded["scripts.build_refusal"].entity(hr_s, g.prototypes.entity[name], lua.table_from({"x": x, "y": y}), 0, hr_c.force))[0]


check(hr_why("rail-signal", 106.5, -4.5) == "Rail signals must be built next to rails", "a signal away from rails")
hr_rail = spawn("straight-rail", 107, -7, force="player")
check(hr_why("rail-signal", 105.5, -6.5) == "Invalid rail signal position",
      "one beside a rail: the place is wrong, not that there is no rail, also in a game without Elevated Rails")
hr_rail.destroy()
lua.execute("for name, p in pairs(hr_elevated) do prototypes.entity[name] = p end F.surface.find_entities_filtered = hr_find")
hr_row = [spawn("wooden-chest", 102.5 + i, -2.5, force="player") for i in range(4)]
hr_r = [r for i in range(4) for r in hr_build("wooden-chest", 102.5 + i, -2.5, st=9)]
check(hr_r == [hr_in_way], f"a drag over a row of chests says it once: {hr_r}")
for hr_e in hr_row:
    hr_e.destroy()
hr_r = hr_build("wooden-chest", 104.5, 4.5)
check(hr_r == [("Cannot build on Water", ["cant-build-reason.cant-build-on-tile", ["tile-name.water"]])], f"a chest on water: {hr_r}")
hr_r = hr_build("wooden-chest", 104.5, 6.5)
check(hr_r == [("Cannot build on Lava", ["cant-build-reason.cant-build-on-tile", ["tile-name.lava"]])], f"a chest on lava: {hr_r}")

# --- a tile refused says so once a drag ------------------------------------------------------------------
hr_give("concrete")


def hr_tile(x, y, st):
    send({"t": "tile", "item": "concrete", "x": fixed(x), "y": fixed(y), "n": 1, "st": st})
    tick(1)
    return hr_said(take())


lua.execute("prototypes.item.concrete.place_as_tile_result.condition = { layers = { water_tile = true, lava_tile = true } }")
hr_r = hr_tile(104.5, 6.5, 21) + hr_tile(104.5, 6.5, 21)
check(hr_r == [("Cannot build on Lava", ["cant-build-reason.cant-build-on-tile", ["tile-name.lava"]])],
      f"concrete on lava says why, once a drag: {hr_r}")
hr_r = hr_tile(102.5, 2.5, 22) + hr_tile(102.5, 2.5, 22)
check(hr_r == [] and hr_s.get_tile(102, 2).name == "concrete", f"concrete laid, held on where it lies: nothing said: {hr_r}")

hr_r = hr_tile(111.5, 0.5, 23)
check([t for t, _ in hr_r] == ["Out of reach"] and hr_s.get_tile(111, 0).name != "concrete", f"a tile 10.5 tiles off to its edge is out of reach: {hr_r}")
hr_r = hr_tile(110.5, -0.5, 24)
check(hr_s.get_tile(110, -1).name == "concrete", f"one 9.5 off is laid: {hr_r}")

# --- an item dropped on lava burns up ----------------------------------------------------------------------
hr_alive()
hr_give("iron-plate")
hr_plates, hr_spilled = hr_main.get_item_count("iron-plate"), len(F.spilled)
send({"t": "drop", "item": "iron-plate", "x": fixed(104.5), "y": fixed(6.5)})
tick(1)
hr_puff = [m for m in of_type(take(), "esnd") if m["c"] == "bd"]
check(hr_main.get_item_count("iron-plate") == hr_plates - 1 and len(F.spilled) == hr_spilled,
      "an iron plate dropped on lava leaves the hand and lies nowhere")
check(len(hr_puff) == 1 and hr_puff[0]["x"] == fixed(104.5) and F.smokes and F.smokes[1] == "smoke",
      f"with the ground's own puff of smoke, here and in Factorio: {hr_puff}")
send({"t": "drop", "item": "iron-plate", "x": fixed(102.5), "y": fixed(1.5)})
tick(1)
check(len(F.spilled) == hr_spilled + 1 and not [m for m in of_type(take(), "esnd") if m["c"] == "bd"],
      "on land it lies where it was dropped")

# --- a seat in a wagon ----------------------------------------------------------------------------------------
hr_at(140.5, 0.5)
hr_wagon = spawn("cargo-wagon", 142.5, 0.5, force="player")
hr_loco = spawn("locomotive", 152.0, 0.5, force="player")
send({"t": "enter"})
tick(2)
hr_msgs = take()
check(hr_same(hr_wagon.get_driver(), hr_c) and hr_same(hr_c.vehicle, hr_wagon) and hr_loco.get_driver() is None,
      f"Enter beside a wagon takes its seat: {hr_said(hr_msgs)}")
hr_wagon.train.manual_mode = False
send({"t": "drive", "a": 1, "s": 0})
tick(2)
check(hr_wagon.train.manual_mode is False and hr_c.riding_state.acceleration == g.defines.riding.acceleration.nothing,
      "nobody drives from a wagon: its train goes on by itself")
send({"t": "enter"})
tick(2)
check(hr_wagon.get_driver() is None and hr_c.vehicle is None, "Enter again gets out")
hr_at(149.5, 0.5)
send({"t": "enter"})
tick(2)
check(hr_same(hr_loco.get_driver(), hr_c), "the locomotive when it is the nearer")
send({"t": "enter"})
tick(2)
take()
hr_at(152.0, 0.5 + 1 + 3.2)  # (the stand-in's locomotive is 2 wide, 0.9 to its edge, and lies east-west)
send({"t": "enter"})
tick(2)
check(hr_c.vehicle is None and hr_said(take())[:1] == [("No vehicle nearby", None)], "more than 3 tiles from its side there is none")
hr_at(152.0, 0.5 + 0.9 + 2.9)
send({"t": "enter"})
tick(2)
check(hr_same(hr_c.vehicle, hr_loco), "2.9 tiles from it there is")
send({"t": "enter"})
tick(2)
hr_wagon.destroy()
hr_loco.destroy()

# Another player's vehicle: the second seat, and out of it again without throwing them out.
for hr_kind in ("car", "spidertron"):
    hr_at(170.5, 0.5)
    hr_v = spawn(hr_kind, 172.5, 0.5, force="player")
    hr_other = spawn("character", 172.5, 6.5, force="player")
    hr_v.set_driver(hr_other)
    send({"t": "enter"})
    tick(2)
    check(hr_same(hr_v.get_passenger(), hr_c) and hr_same(hr_v.get_driver(), hr_other), f"{hr_kind}: Enter takes the seat beside its driver")
    send({"t": "drive", "a": 1, "s": 0})
    tick(2)
    check(hr_c.riding_state.acceleration == g.defines.riding.acceleration.nothing, f"{hr_kind}: a passenger's keys drive nothing")
    send({"t": "enter"})
    tick(2)
    check(hr_c.vehicle is None and hr_v.get_passenger() is None and hr_same(hr_v.get_driver(), hr_other),
          f"{hr_kind}: Enter again gets the passenger out, the driver stays")
    take()
    hr_v.set_driver(None)
    hr_other.destroy()
    hr_v.destroy()
hr_at(170.5, 0.5)
hr_theirs = spawn("car", 172.5, 0.5, force="enemy")
send({"t": "enter"})
tick(2)
check(hr_c.vehicle is None and hr_said(take()) == [("That vehicle belongs to someone else", ["cant-enter-enemy-vehicles"])], "another force's car isn't entered")
hr_own = spawn("car", 168.0, 0.5, force="player")
send({"t": "enter"})
tick(2)
check(hr_c.vehicle is not None and hr_same(hr_c.vehicle, hr_own) and hr_theirs.get_driver() is None and not hr_said(take()),
      "its own a little further off is, though theirs is nearer")
hr_own.set_driver(None)
hr_own.destroy()
hr_at(170.5, 0.5)
hr_theirs.destroy()
g.prototypes.entity["car"].allow_passengers = False
hr_v = spawn("car", 172.5, 0.5, force="player")
send({"t": "enter"})
tick(2)
check(hr_c.vehicle is None and hr_said(take()) == [("Can't get in", None)], "nor one that takes nobody, which a script could")
g.prototypes.entity["car"].allow_passengers = True

hr_v.set_driver(None)
hr_v.destroy()

# Building on the walk: the client draws the character some ticks late, so the reach counts from where the game had it at
# the tick drawn (`dk`), and nothing is added to it. Here it walks east, 0.15 a tick, away from chests whose edge is at 171.
hr_alive()
hr_give("wooden-chest", 5)
hr_place = {}
hr_c.walking_state = lua.table_from({"walking": True, "direction": 4})
for hr_i in range(13):
    hr_at(180.4 + 0.15 * hr_i, 20.5)
    tick(1)
    hr_place[hr_i] = int(g.game.tick)
take()
hr_r = hr_build("wooden-chest", 170.5, 20.5, dk=hr_place[3])
check(hr_r == [], f"seen 9.85 tiles off, the chest is built, though the game's character is 11.2 off by now: {hr_r}")
hr_r = hr_build("wooden-chest", 170.5, 21.5, dk=hr_place[5])
check([t for t, _ in hr_r] == ["Out of reach"], f"seen 10.15 tiles off it isn't, walking or not: {hr_r}")
hr_r = hr_build("wooden-chest", 170.5, 19.5)
check([t for t, _ in hr_r] == ["Out of reach"], f"a client that doesn't say what it saw: 10.6 tiles off six ticks ago is too far: {hr_r}")
hr_r = hr_build("wooden-chest", 170.5, 19.5, dk=int(g.game.tick) + 1000)
check([t for t, _ in hr_r] == ["Out of reach"], f"nor does a tick that hasn't been: {hr_r}")
hr_c.walking_state = lua.table_from({"walking": False, "direction": 4})
for hr_i in range(70):
    tick(1)
hr_r = hr_build("wooden-chest", 170.5, 19.5, dk=hr_place[3])
check([t for t, _ in hr_r] == ["Out of reach"], f"a second later where it was no longer counts: {hr_r}")
hr_mem = [e for e in g.storage.f3d.trail.values()]
check(len(hr_mem) == 60, f"and no more than a second of it is kept: {len(hr_mem)}")
# Another character for the client: where the one before it stood counts for nothing, from the first moment.
hr_puppet, hr_old = g.package.loaded["scripts.puppet"], g.storage.f3d.puppet
hr_other = spawn("character", hr_old.position.x + 60, hr_old.position.y, force="player")
hr_far = [hr_puppet.reach_to(hr_other, hr_old.position.x, hr_old.position.y, hr_old.position.x + 1, hr_old.position.y + 1)]
g.storage.f3d.puppet = hr_other
tick(1)
hr_far.append(hr_puppet.reach_to(hr_other, hr_old.position.x, hr_old.position.y, hr_old.position.x + 1, hr_old.position.y + 1))
tick(40)  # (another character: a new handshake first)
check(all(d > 50 for d in hr_far) and int(g.storage.f3d.trail_of) == hr_other.unit_number, f"another character's reach doesn't count from the first one's places: {hr_far}")
g.storage.f3d.puppet = hr_old
hr_other.destroy()
hr_alive()
tick(40)
take()

# F: Factorio's item_pickup_distance, 1 tile, to the item's middle.
hr_at(180.5, 30.5)
hr_close = spawn("item-on-ground", 181.48, 30.5, stack={"name": "wood", "count": 1})
hr_past1 = spawn("item-on-ground", 179.45, 30.5, stack={"name": "wood", "count": 1})
send({"t": "pickup"})
tick(2)
send({"t": "pickup_stop"})
tick(1)
check(not hr_close.valid and hr_past1.valid, "F takes what lies 0.98 tiles off, not what lies 1.05 off")
hr_past1.destroy()
take()

# With a real player's cursor the game measures from where the character is; its no is then about reach.
hr_at(200.4, 0.5)
hr_c.player = F.make_player(hr_c)
hr_c.walking_state = lua.table_from({"walking": True, "direction": 4})
hr_r = hr_build("wooden-chest", 211.5, 0.5)
check(hr_r and hr_r[0][0] == "Out of reach", f"a walking player's cursor just too far: {hr_r}")
hr_c.walking_state = lua.table_from({"walking": False, "direction": 4})
hr_c.player = None

# Rail pieces past the build distance become ghosts: the nearest edge of the two tiles a rail lies on.
hr_at(230.0, 0.5)
hr_give("rail", 5)
send({"t": "rails", "item": "rail", "l": [["straight-rail", fixed(241), fixed(1), 0], ["straight-rail", fixed(243), fixed(1), 0]]})
tick(2)
take()
hr_laid = {e.position.x: e.name for e in hr_s.entities.values() if e.position.x > 235 and e.position.y == 1}
check(hr_laid == {241: "straight-rail", 243: "entity-ghost"}, f"a rail 10 tiles off is laid, one 12 off is a ghost: {hr_laid}")

# A planner's and a capsule's quality (`q`, the client's cursor's): built, paid for and thrown in that quality (2.1.28
# counts, finds and removes a bare name as normal only, so rare rails alone built normal ghosts). Without `q`, normal.
def hr_count(name, q):
    return hr_main.get_item_count(lua.table_from({"name": name, "quality": q}))


hr_main.insert(lua.table_from({"name": "rail", "count": 4, "quality": "rare"}))
hr_normal = hr_count("rail", "normal")
send({"t": "rails", "item": "rail", "q": "rare",
      "l": [["straight-rail", fixed(233), fixed(3), 4], ["straight-rail", fixed(245), fixed(3), 4]]})
tick(2)
take()
hr_laid = {e.position.x: (e.name, e.quality.name) for e in hr_s.entities.values() if e.position.y == 3 and e.position.x > 230}
check(hr_laid == {233: ("straight-rail", "rare"), 245: ("entity-ghost", "rare")}, f"a rare planner's rails and ghosts: {hr_laid}")
check((hr_count("rail", "rare"), hr_count("rail", "normal")) == (3, hr_normal),
      f"the rare rail is paid with a rare one: {hr_count('rail', 'rare')} rare, {hr_count('rail', 'normal')} normal")
hr_main.insert(lua.table_from({"name": "grenade", "count": 2}))
hr_main.insert(lua.table_from({"name": "grenade", "count": 2, "quality": "rare"}))
hr_thrown = len(F.capsules)
send({"t": "throw", "item": "grenade", "q": "rare", "x": fixed(233.0), "y": fixed(0.5)})
tick(2)
take()
check(len(F.capsules) == hr_thrown + 1 and F.capsules[len(F.capsules)].quality == "rare" and hr_count("grenade", "rare") == 1,
      f"a rare grenade is thrown from the cursor's quality: {len(F.capsules) - hr_thrown} thrown, {hr_count('grenade', 'rare')} rare left")

# As fast as the capsule's cooldown lets (30 ticks), whoever sends them; a throw a few ticks early counts, the next waits
# longer.
hr_main.insert(lua.table_from({"name": "grenade", "count": 9}))
tick(40)
hr_alive()
hr_thrown = len(F.capsules)
for _ in range(10):
    send({"t": "throw", "item": "grenade", "x": fixed(233.0), "y": fixed(0.5)})
hr_paced = [len(F.capsules) - hr_thrown]
for hr_wait in (15, 6, 9, 30, 30):
    tick(hr_wait)
    hr_alive()
    send({"t": "throw", "item": "grenade", "x": fixed(233.0), "y": fixed(0.5)})
    hr_paced.append(len(F.capsules) - hr_thrown)
check(hr_paced == [1, 1, 2, 2, 3, 4], f"one capsule a cooldown: {hr_paced} after ten at once, then 15, 21, 30, 60 and 90 ticks on")
take()

# --- a landing pad's sight ---------------------------------------------------------------------------------------
hr_at(0.5, 0.5)
take()
hr_map = lua.eval('package.loaded["scripts.map"]')
hr_spot = lua.table_from({"x": 1000 + 4 * 32, "y": 1000})
hr_past = lua.table_from({"x": 1000 + 5 * 32, "y": 1000})
hr_map.watch_radars(hr_s)
check(hr_map.covered(hr_s, hr_c.force, hr_spot) is False, "nothing sees the far spot without a pad")
hr_pad = spawn("cargo-landing-pad", 1000, 1000, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": hr_pad}))
tick(1)
check(hr_map.covered(hr_s, hr_c.force, hr_spot) is True and hr_map.covered(hr_s, hr_c.force, hr_past) is False,
      "a landing pad sees 4 chunks round it, and no further")
hr_pad.destroy()

# --- two pipelines with different fluids ----------------------------------------------------------------
# The connections of 2.1's pipe and pipe-to-ground (base data: at the entity's middle, each facing its side).
lua.execute("""
local function at_middle(direction, kind, reach)
  local o = { x = 0, y = 0 }
  return { connection_type = kind or "normal", flow_direction = "input-output", direction = direction, max_underground_distance = reach,
    positions = { o, o, o, o } }
end
prototypes.entity.pipe.fluidbox_prototypes = { { pipe_connections = { at_middle(0), at_middle(4), at_middle(8), at_middle(12) } } }
prototypes.entity["pipe-to-ground"].fluidbox_prototypes = { { pipe_connections = { at_middle(0), at_middle(8, "underground", 10) } } }
""")
hr_water, hr_oil = {"name": "water", "amount": 50}, {"name": "crude-oil", "amount": 50}
hr_mixing = ("Cannot connect pipelines with different fluids", ["cant-build-reason.mixing-fluids"])


def hr_joining(name, x, y, d=0, mirror=False):
    got = tuple(g.package.loaded["scripts.build_refusal"].entity(
        hr_s, g.prototypes.entity[name], lua.table_from({"x": x, "y": y}), d, hr_c.force, mirror))
    return got[0], json.loads(to_json(got[1]))


hr_left, hr_right = spawn("pipe", 102.5, 8.5, force="player"), spawn("pipe", 104.5, 8.5, force="player")
F.set_fluid(hr_left, 1, lua.table_from(hr_water))
check(hr_joining("pipe", 103.5, 8.5)[0] == "Cannot build here", "a pipe between a full pipe and an empty one mixes nothing")
F.set_fluid(hr_right, 1, lua.table_from(hr_water))
check(hr_joining("pipe", 103.5, 8.5)[0] == "Cannot build here", "nor between two of the same fluid")
F.set_fluid(hr_right, 1, lua.table_from(hr_oil))
check(hr_joining("pipe", 103.5, 8.5) == hr_mixing, f"between water and oil: Factorio's own words: {hr_joining('pipe', 103.5, 8.5)}")
check(hr_joining("pipe-to-ground", 103.5, 8.5, 4)[0] == "Cannot build here", "a pipe to ground there joins only the side it faces")
hr_end = spawn("pipe-to-ground", 99.5, 8.5, direction=12, force="player")
F.set_fluid(hr_end, 1, lua.table_from(hr_water))
check(hr_joining("pipe-to-ground", 103.5, 8.5, 4) == hr_mixing, "but underground too, with the end four tiles behind it, which has water")
check(hr_joining("pipe-to-ground", 103.5, 8.5, 0)[0] == "Cannot build here", "turned to the north it meets neither")
check(hr_joining("pipe", 103.5, 9.5)[0] == "Cannot build here", "a pipe beside them, not between, meets nothing")
for hr_e in (hr_left, hr_right, hr_end):
    hr_e.destroy()

# --- a refusal tells nothing the client must not know ---------------------------------------------------------------
team_world()
lua.execute("""
for _, n in ipairs({ "wooden-chest", "stone-wall" }) do
  prototypes.entity[n].collision_mask = { layers = { object = true, item = true, player = true, water_tile = true } }
end
""")
hr_wall = team_build("stone-wall", *team_at((1, 1), 8.5, 8.5), force="red")


def hr_ghost(x, y):
    send({"t": "build", "item": "wooden-chest", "x": fixed(x), "y": fixed(y), "d": 0, "ghost": 1})
    tick(1)
    return hr_said(take())


team_stand(-80.0, -80.0)
take()
hr_r = hr_ghost(*team_at((1, 1), 8.5, 8.5))
check(hr_r == [("Cannot build here", ["cant-build-reason.cant-build-here"])], f"a ghost on another team's wall out of sight: {hr_r}")
team_stand(30.0, 30.0)
take()
hr_r = hr_ghost(*team_at((1, 1), 8.5, 8.5))
check(hr_r and hr_r[0][1] == ["cant-build-reason.entity-in-the-way", ["entity-name.stone-wall"]], f"in sight it is named: {hr_r}")

# An enemy unit on charted ground nobody sees now: the client is never sent it, so it isn't named either.
hr_wall.destroy()
lua.execute("prototypes.entity['small-biter'].collision_mask = { layers = { object = true, player = true } }")
hr_biter = spawn("small-biter", *team_at((1, 1), 8.5, 8.5), force="enemy")
team_stand(-80.0, -80.0)
take()
hr_r = hr_ghost(*team_at((1, 1), 8.5, 8.5))
check(hr_r == [("Cannot build here", ["cant-build-reason.cant-build-here"])], f"a ghost on a biter out of sight: {hr_r}")
team_stand(30.0, 30.0)
take()
hr_r = hr_ghost(*team_at((1, 1), 8.5, 8.5))
check(hr_r and hr_r[0][1] == ["cant-build-reason.entity-in-the-way", ["entity-name.small-biter"]], f"in sight it is named: {hr_r}")
