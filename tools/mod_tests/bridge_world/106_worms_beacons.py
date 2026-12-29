# Bridge test slice 106_worms_beacons.py
# `mst` for worms (enemies.lua: raised for any enemy in their prepare range) and beacons (machine_state.lua: their modules'
# colours).

fresh_world()
wb_enemies = lua.eval('package.loaded["scripts.enemies"]')
lua.execute("""rawset(prototypes.item, "efficiency-module", { name = "efficiency-module", get_spoil_ticks = function() return 0 end, type = "module", category = "efficiency",
  module_effects = { consumption = -0.3 }, beacon_tint = { { g = 1 }, { r = 0.37, g = 1, b = 0.37 } } })""")


def wb_hear(n):
    """What `mst` said over n ticks: unit -> [(status, second byte), ...]."""
    got = {}
    for _ in range(n):
        alive(1)
        for m in of_type(take(), "mst"):
            for u, v in zip(m["l"][::2], m["l"][1::2]):
                got.setdefault(u, []).append((v % 256, v // 256))
    return got


def wb_searches(n):
    before = int(wb_enemies.counts.worm_searches)
    wb_hear(n)
    return int(wb_enemies.counts.worm_searches) - before


def wb_perf(value):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"worm_rise {value}"}))


# Far from the character, an enemy of theirs too: five worms in one map square (288 to 320), one alone in another.
wb_nest = [spawn("small-worm-turret", 290.0 + 2 * i, 10.0, force="enemy") for i in range(5)]
wb_alone = spawn("small-worm-turret", 340.0, 10.0, force="enemy")
wb_units = {w.unit_number for w in wb_nest}
say(mst=1)
send({"t": "focus", "x": fixed(310), "y": 0, "r": 64})
got = wb_hear(400)
check(got == {u: [(1, 0)] for u in wb_units | {wb_alone.unit_number}}, f"worms: each once, folded with nobody near: {got}")
got = wb_searches(300)
check(18 <= got <= 22, f"worms: a search a map square every 30 ticks while nobody is near: {got} in 300")

# On ticks of its own: not those of the other jobs that watch the world (rate.lua's phases 9, 18, 27, 36, 45).
wb_ticks = set()
for _ in range(120):
    before = int(wb_enemies.counts.worm_searches)
    alive(1)
    if int(wb_enemies.counts.worm_searches) > before:
        wb_ticks.add((int(g.game.tick) + int(g.storage.f3d.mp_slot or 0)) % 30)
take()
check(wb_ticks and not wb_ticks & {9, 18, 27, 6, 15}, f"worms: looked for apart from trees, stickers, loads, marks and unseen chunks: {wb_ticks}")

# A car 32 tiles west of the first (its prepare range is 33) and 34 of the second; closer, all five; the sixth never.
wb_car = spawn("car", 258.0, 10.0, force="player")
got = wb_hear(60)
check(got == {wb_nest[0].unit_number: [(12, 0)]}, f"worms: a car raises those it is in the prepare range of: {got}")
got = wb_searches(300)
check(54 <= got <= 66, f"worms: then the square's search and one for each the car doesn't settle: {got} in 300")
wb_car.destroy()
wb_car = spawn("car", 270.0, 10.0, force="player")
got = wb_hear(60)
check(got == {w.unit_number: [(12, 0)] for w in wb_nest[1:]}, f"worms: closer, the others too: {got}")
got = wb_searches(300)
check(18 <= got <= 22, f"worms: one search settles a square whose enemy is near all of them: {got} in 300")

# Lost messages: said again. Out of the area and back: said again. One that dies is forgotten.
send({"t": "resync", "full": 0, "c": [[9, 0]]})
got = wb_hear(60)
check({u: v for u, v in got.items() if u in wb_units} == {u: [(12, 0)] for u in wb_units}, f"worms: said again after lost messages: {got}")
send({"t": "focus", "x": fixed(800), "y": 0, "r": 64})
wb_away = wb_hear(400)
send({"t": "focus", "x": fixed(310), "y": 0, "r": 64})
got = wb_hear(400)
check(not wb_away and got == {**{u: [(12, 0)] for u in wb_units}, wb_alone.unit_number: [(1, 0)]},
      f"worms: said again as they come near again: {wb_away} {got}")
wb_gone = wb_nest.pop()
wb_dead = wb_gone.unit_number
wb_units.discard(wb_dead)
wb_gone.destroy()
got = wb_hear(60)
check(not got and g.storage.f3d.mst[wb_dead] is None, f"worms: a dead one is forgotten, the others say nothing: {got}")
wb_car.destroy()
got = wb_hear(60)
check(got == {u: [(1, 0)] for u in wb_units}, f"worms: they fold when it is gone: {got}")

# Switched off: unknown again, once, and nothing searched for; on again, all of them.
wb_perf("off")
got = wb_hear(5)
check(got == {u: [(255, 0)] for u in wb_units | {wb_alone.unit_number}}, f"worms: worm_rise off: each unknown again: {got}")
got = wb_searches(120)
check(got == 0, f"worms: ... and none searched for: {got}")
wb_perf("default")
got = wb_hear(60)
check(got == {u: [(1, 0)] for u in wb_units | {wb_alone.unit_number}}, f"worms: on again: {got}")
say(sid="s2")
send({"t": "focus", "x": fixed(310), "y": 0, "r": 64})
got = wb_searches(120)
check(got == 0, f"worms: none searched for, for a client that doesn't ask for `mst`: {got}")

# 600 worms with enemies all round: a run's searches have a limit, and all are looked at within a few runs.
for i in range(600):
    spawn("small-worm-turret", 250.0 + 5 * (i % 24), -60.0 + 4.5 * (i // 24), force="enemy")
for i in range(12):
    spawn("car", 235.0 + 13 * i, -95.0, force="player")
say(mst=1, sid="s3")
send({"t": "focus", "x": fixed(310), "y": 0, "r": 64})
wb_most, wb_said = 0, set()
for _ in range(20):
    before = int(wb_enemies.counts.worm_searches)
    wb_said |= set(wb_hear(30))
    wb_most = max(wb_most, int(wb_enemies.counts.worm_searches) - before)
check(wb_most <= 100, f"worms: a run stops at the end of the square its searches ran out in: {wb_most}")
check(len(wb_said) >= 600, f"worms: every one was looked at within 20 runs: {len(wb_said)}")

# Beacons (a module whose second tint is black has none and takes no number): efficiency is colour 1 and speed 2 (by name), a module without a tint 15.
fresh_world()
lua.execute("""rawset(prototypes.item, "efficiency-module", { name = "efficiency-module", get_spoil_ticks = function() return 0 end, type = "module", category = "efficiency",
  module_effects = { consumption = -0.3 }, beacon_tint = { { g = 1 }, { r = 0.37, g = 1, b = 0.37 } } })""")
lua.execute("""rawset(prototypes.item, "dark-module", { name = "dark-module", get_spoil_ticks = function() return 0 end, type = "module", category = "x", module_effects = {},
  beacon_tint = { { r = 1 }, { r = 0, g = 0, b = 0, a = 0 } } })""")
wb_beacons = {}
for i, (held, want) in enumerate((
        ((), 0), (("speed-module", "speed-module"), 34), (("speed-module",), 2), (("efficiency-module", "efficiency-module"), 17),
        (("speed-module", "efficiency-module"), 18), (("productivity-module",), 15))):
    b = spawn("beacon", 6.5 + 4 * i, -14.5, force="player")
    b.status = g.defines.entity_status.working if held else g.defines.entity_status.no_modules_to_transmit
    for name in held:
        b.get_module_inventory().insert(lua.table_from({"name": name, "count": 1}))
    wb_beacons[b.unit_number] = (b, 0 if held else 15, want)
say(mst=1)
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = wb_hear(400)
check(got == {u: [(status, want)] for u, (b, status, want) in wb_beacons.items()}, f"beacons: each one's modules' colours, once: {got}")
wb_first = next(iter(wb_beacons.values()))[0]
wb_first.get_module_inventory().insert(lua.table_from({"name": "speed-module", "count": 1}))
wb_first.status = g.defines.entity_status.working
got = wb_hear(330).get(wb_first.unit_number)
check(got == [(0, 2)], f"beacons: a module put in shows at once, never as an empty one that works: {got}")
wb_first.get_module_inventory().remove(lua.table_from({"name": "speed-module", "count": 1}))
wb_first.status = g.defines.entity_status.no_modules_to_transmit
got = wb_hear(330).get(wb_first.unit_number)
check(got == [(15, 0)], f"beacons: and taken out, once: {got}")
wb_first.get_module_inventory().insert(lua.table_from({"name": "speed-module", "count": 1}))
wb_first.status = g.defines.entity_status.working
wb_hear(60)
wb_first.status = g.defines.entity_status.no_power
got = wb_hear(60)
check(got == {wb_first.unit_number: [(6, 2)]}, f"beacons: without power: {got}")

# A client whose hello says `mt` also hears each slot's tier: bits 16-17 slot 1's, 18-19 slot 2's, 1 to 3 (a higher one
# is 3), 0 an empty slot. Without `mt` (the checks above) the number stays 16 bits.
fresh_world()
for name, tier, tint in (("efficiency-module", 1, "{ { g = 1 }, { r = 0.37, g = 1, b = 0.37 } }"),
                         ("speed-module-3", 3, "{ { b = 1 }, { r = 0.388, g = 0.976, b = 1, a = 1 } }"),
                         ("zz-module", 5, "nil")):
    lua.execute(f"""rawset(prototypes.item, "{name}", {{ name = "{name}", get_spoil_ticks = function() return 0 end, type = "module",
      category = "x", tier = {tier}, module_effects = {{}}, beacon_tint = {tint} }})""")
wb_ms = lua.eval('package.loaded["scripts.machine_state"]')


def wb_mods(beacon, put, take_out=()):
    inv = beacon.get_module_inventory()
    for name in put:
        inv.insert(lua.table_from({"name": name, "count": 1}))
    for name in take_out:
        inv.remove(lua.table_from({"name": name, "count": 1}))
    beacon.status = g.defines.entity_status.working if put or not inv.is_empty() else g.defines.entity_status.no_modules_to_transmit


def wb_slots(one, two, tier_one, tier_two):
    return one + 16 * two + 256 * (tier_one + 4 * tier_two)


wb_beacons = {}
for i, (put, take_out, want) in enumerate((
        ((), (), 0),
        (("speed-module",), (), wb_slots(2, 0, 1, 0)),
        (("speed-module", "speed-module"), (), wb_slots(2, 2, 1, 1)),
        (("speed-module-3", "efficiency-module"), (), wb_slots(2, 1, 3, 1)),
        (("efficiency-module", "speed-module-3"), (), wb_slots(1, 2, 1, 3)),
        (("efficiency-module", "speed-module-3"), ("efficiency-module",), wb_slots(0, 2, 0, 3)),  # slot 2 alone
        (("zz-module", "zz-module"), (), wb_slots(15, 15, 3, 3)))):
    b = spawn("beacon", 6.5 + 4 * i, -14.5, force="player")
    wb_mods(b, put, take_out)
    wb_beacons[b.unit_number] = (b, want)
say(mst=1, mt=1, bin=12, sid="t1")
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = wb_hear(400)
check({u: [second for _, second in v] for u, v in got.items()} == {u: [want] for u, (_, want) in wb_beacons.items()},
      f"beacon tiers: each slot's colour and tier, once: {got}")
# The empty one is not read at all; of the six others only the four that are not full of one kind have their two slots
# looked at.
wb_looks, wb_reads = int(wb_ms.counts.slot_reads), int(wb_ms.counts.speed_reads)
wb_hear(300)  # (10 passes: every near machine's turn once)
wb_looks, wb_reads = int(wb_ms.counts.slot_reads) - wb_looks, int(wb_ms.counts.speed_reads) - wb_reads
check(wb_reads == 6 and wb_looks == 8, f"beacon tiers: two looks each for four, none for the two full of one kind: {wb_looks} of {wb_reads}")
# A module moved to the other slot, upgraded or taken out is told within a round (10 passes of 30 ticks near).
wb_b = list(wb_beacons.values())[1][0]
for put, take_out, want, what in (
        (("speed-module-3",), (), wb_slots(2, 2, 1, 3), "a second one put in"),
        ((), ("speed-module",), wb_slots(0, 2, 0, 3), "slot 1's taken out"),
        (("speed-module",), ("speed-module-3",), wb_slots(2, 0, 1, 0), "slot 2's taken out and one put in slot 1"),
        (("speed-module-3",), ("speed-module",), wb_slots(0, 2, 0, 3), "upgraded in the other slot")):
    wb_mods(wb_b, put, take_out)
    got = wb_hear(330).get(wb_b.unit_number)
    check(got == [(0, want)], f"beacon tiers: {what}: {got}")
# The same client saying hello again with `mt`: it hears the tiers from then on.
say(mst=1, sid="t2")
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = wb_hear(400)
check(got.get(wb_b.unit_number) == [(0, 2 * 16)], f"beacon tiers: a client without mt hears none: {got.get(wb_b.unit_number)}")
say(mst=1, mt=1, sid="t2")
got = wb_hear(330).get(wb_b.unit_number)
check(got == [(0, wb_slots(0, 2, 0, 3))], f"beacon tiers: a second hello with mt: {got}")
