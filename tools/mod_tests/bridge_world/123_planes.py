# Bridge test slice 123_planes.py
# Mods' vehicles that fly (scripts/flight.lua): told by their collision masks and AircraftRealism's own data, sent as
# `eprops` `air`; the other car of one that takes off is sent at once.

fresh_world()
lua.execute('''
local P = prototypes.entity
-- (A strict prototype: a plain copy of the car's, with what these tests need of its own.)
local function copy(from, name, mask, more)
  local p = {}
  for k, v in pairs(P[from]) do p[k] = v end
  p.name, p.collision_mask = name, { layers = mask }
  for k, v in pairs(more or {}) do p[k] = v end
  P[name] = setmetatable(p, getmetatable(P[from]))
end
local solid = { object = true, player = true, train = true, water_tile = true }
P.car.collision_mask = { layers = solid }
copy("car", "fake-jet", solid)
copy("car", "fake-jet-flying", {})
copy("car", "fake-glider", { ["some-mods-own"] = true })
copy("car", "fake-boat", { ground_tile = true, object = true })
copy("car", "fake-leg", { object = true }, { type = "spider-leg" })
copy("spidertron", "fake-walker", {}, { spider_engine = { legs = { { leg = "fake-leg" } } }, height = 1.5 })
copy("car", "fake-air-leg", {}, { type = "spider-leg" })
copy("spidertron", "fake-hoverer", {}, { spider_engine = { legs = { { leg = "fake-air-leg" } } }, height = 2 })
-- (SpidertronEnhancements' dummy on the car or train one rides in: nothing stops it, but it doesn't fly.)
copy("spidertron", "fake-dummy", {}, { spider_engine = { legs = { { leg = "fake-air-leg" } } }, height = 0 })
local kept = '{data={{transitionSpeedSetting="speed-fake-jet",groundedName="fake-jet",airborneName="fake-jet-flying",shadowEndSpeed=1.2}}}'
copy("car", "aircraft-realism-plane-properties-0", {}, { type = "simple-entity", order = kept:sub(1, 40) })
copy("car", "aircraft-realism-plane-properties-1", {}, { type = "simple-entity", order = kept:sub(41) })
settings.global["speed-fake-jet"] = { value = 108 }
settings.global["aircraft-speed-unit"] = { value = "km/h" }
if not rawget(_G, "serpent") then serpent = { load = function(s) return true, load("return " .. s)() end } end
''')
pl_flight = lua.eval('package.loaded["scripts.flight"]')
pl_air = lambda name: to_py(pl_flight.air(g.prototypes.entity[name])) if pl_flight.air(g.prototypes.entity[name]) is not None else None
pl_twin = lua.eval('package.loaded["scripts.registry"].entity_id("fake-jet")')
check(pl_air("fake-jet-flying") == [0.5, 1.7, 0, pl_twin], f"planes: the airborne car's speeds are the mod's, in tiles a tick: {pl_air('fake-jet-flying')}")
check(pl_air("fake-jet") is None and pl_air("car") is None and pl_air("fake-boat") is None, "planes: the grounded one, a car and a boat don't fly")
check(pl_air("fake-glider") == [0, 0, 0, 0], f"planes: a mod's car nothing solid stops flies, its speeds not known: {pl_air('fake-glider')}")
check(pl_air("fake-hoverer") == [0, 0, 2, 0] and pl_air("fake-walker") is None, "planes: a legged one flies when its legs touch nothing, at its own height")
lua.execute('settings.global["aircraft-speed-unit"].value = "mile/h"')
check(abs(pl_air("fake-jet-flying")[0] - 0.8045) < 0.0002, "planes: a take-off speed in miles an hour")
check(pl_flight.sets("speed-fake-jet") and pl_flight.sets("aircraft-speed-unit") and not pl_flight.sets("f3d-player"),
      "planes: the settings a take-off speed comes from")
check(pl_flight.swaps("fake-jet") and pl_flight.swaps("fake-jet-flying") and not pl_flight.swaps("car"), "planes: the cars that take each other's place")
check(pl_air("fake-dummy") is None, f"planes: the dummy spidertron on a ridden car doesn't fly: {pl_air('fake-dummy')}")
pl_problems = __import__("protocol").eprops_overlay_problems
check(pl_problems({"air": [0.5, 1.7, 0, 12]}) == [] and pl_problems({"air": [0.5, 0.2, 0, 12]}) and pl_problems({"air": [0.5]}),
      "planes: the protocol's `air`")

# A take-off speed changed on the map: every client is sent the list again, also from a peer that hadn't made its own
# yet (one that has just joined), or its `storage` would go another way than the others'.
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1})
send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)
tick(30)
pl_ui = lua.eval('package.loaded["scripts.ui_actions"]')


def pl_changed(setting):
    """How often each client is sent the whole list after that setting is changed."""
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1})
    send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)
    tick(3)
    take_by_port()
    F["raise"]("on_runtime_mod_setting_changed", lua.table_from({"setting": setting, "setting_type": "runtime-global"}))
    tick(3)
    got = take_by_port()
    return [sum(m["t"] == "eprops" and m["part"] == 1 for m in got.get(p, [])) for p in (CLIENT_PORT, PORT_B)]


pl_sent = pl_changed("speed-fake-jet")
check(pl_sent == [1, 1], f"planes: both clients hear of a changed take-off speed: {pl_sent}")
pl_sent = pl_changed("f3d-name-tag")
check(pl_sent == [0, 0], f"planes: other settings send nothing: {pl_sent}")
# (As a peer fresh from joining: its list not made. The setting's event empties it; nobody asks before the next.)
pl_empty = lua.table_from({"setting": "speed-fake-jet"})
pl_ui.on_setting(pl_empty, lua.eval("function(f) end"))
pl_sent = pl_changed("speed-fake-jet")
check(pl_sent == [1, 1], f"planes: the same from a peer that had no list yet: {pl_sent}")

# The other car of a plane that takes off: the movers' search comes at once, for each client.
pl_states = lambda: (g.storage.f3d, g.storage.f3d_extra[PORT_B])
pl_was = [s.mv_scan is not None for s in pl_states()]
F["raise"]("script_raised_built", lua.table_from({"entity": spawn("car", 6.5, 3.5, force="player")}))
pl_car = [s.mv_scan is not None for s in pl_states()]
F["raise"]("script_raised_built", lua.table_from({"entity": spawn("fake-jet-flying", 3.5, 3.5, force="player")}))
pl_plane = [s.mv_scan is not None for s in pl_states()]
check(pl_was == [True, True] and pl_car == [True, True] and pl_plane == [False, False],
      f"planes: one that takes off is looked for at once, a car as before: {pl_was} {pl_car} {pl_plane}")
