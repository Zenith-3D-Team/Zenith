# Bridge test slice 97: how movers look: a resting unit's facing (`mv`), vehicles' colours (`vc`), worn shields (`hp` s)
# and what sticks to creatures (`sk`).

fresh_world()
say(sk=1)  # (and alive() again: a client unheard for 600 ticks is dropped)
tick(6)
ml_me = g.storage.f3d.puppet
ml_x, ml_y = ml_me.position.x, ml_me.position.y
send({"t": "focus", "x": fixed(ml_x), "y": fixed(ml_y), "r": 64})
tick(4)
take()


def ml_facing(unit, msgs):
    """The orientations sent for `unit`, in order; None where a record has none."""
    return [rec[4] if len(rec) > 4 and rec[4] >= 0 else None for m in of_type(msgs, "mv") for rec in m["l"] if rec[0] == unit]


check(ml_me is not None and g.storage.f3d.client.sk is True, "a client connects, its hello's sk kept (movers.reset runs in the handshake)")

# 1. Units that stand still say where they look; walking ones don't.
ml_biters = [spawn("small-biter", ml_x + 10 + 3 * i, ml_y + 10, force="enemy", orientation=i / 4) for i in range(4)]
alive(40)
ml_msgs = take()
ml_got = [ml_facing(b.unit_number, ml_msgs) for b in ml_biters]
check(all(got and set(got) == {i * 250} for i, got in enumerate(ml_got)),
      f"mv: four resting biters look north, east, south and west, from the first record on: {[got[:3] for got in ml_got]}")
ml_walker = ml_biters[1]
for step in range(20):
    ml_walker.position = lua.table_from({"x": ml_x + 13 + 0.2 * step, "y": ml_y + 10})
    tick(1)
ml_got = ml_facing(ml_walker.unit_number, take())
check(ml_got and all(o is None for o in ml_got[1:]), f"mv: a walking biter carries no orientation, its steps say it: {ml_got}")
ml_walker.orientation = 0.6
tick(8)
ml_got = ml_facing(ml_walker.unit_number, take())
check(ml_got and ml_got[-1] == 600, f"mv: where it looks once it stands again: {ml_got}")
ml_walker.orientation = 0.1
alive(40)
ml_got = ml_facing(ml_walker.unit_number, take())
check(ml_got and ml_got[-1] == 100, f"mv: a unit turning on the spot is read again: {ml_got}")

# 2. Vehicle colours: a new spidertron's own, a car's when it is painted, its driver's while it is driven.
ml_spider = spawn("spidertron", ml_x - 10, ml_y + 10)
ml_car = spawn("car", ml_x - 10, ml_y - 10)
ml_spider.color = lua.table_from({"r": 1, "g": 0.5, "b": 0, "a": 0.5})


def ml_paints(msgs):
    """[{unit: (rgb, alpha)}, ...], one a `vc`."""
    return [{m["l"][i]: (m["l"][i + 1], m["l"][i + 2]) for i in range(0, len(m["l"]), 3)} for m in of_type(msgs, "vc")]


alive(60)
ml_got = ml_paints(take())
check(ml_got and ml_got[0] == {ml_spider.unit_number: (0xFF8000, 128), ml_car.unit_number: (-1, 0)},
      f"vc: a new spidertron is orange, a car nobody painted has none: {ml_got}")
check(1 <= len(ml_got) <= 2, f"vc: said once and once more half a second later, in case it was lost: {ml_got}")
alive(60)
take()
ml_car.color = lua.table_from({"r": 1, "g": 0.2, "b": 0.1, "a": 1})
tick(20)
ml_got = ml_paints(take())
check(ml_got == [{ml_car.unit_number: (0xFF331A, 255)}], f"vc: a car painted red, alone: {ml_got}")
alive(40)
ml_got = ml_paints(take())
check(len(ml_got) == 1 and len(ml_got[0]) == 2, f"vc: the whole list once more soon after a change: {ml_got}")
alive(200)
check(not ml_paints(take()), "vc: then nothing while nothing changes")
alive(120)
ml_got = ml_paints(take())
check(any(set(p) == {ml_car.unit_number, ml_spider.unit_number} for p in ml_got), f"vc: all of them again after 5 s: {ml_got}")
ml_car.color = None
tick(20)
ml_got = ml_paints(take())
check(ml_got and ml_got[-1].get(ml_car.unit_number) == (-1, 0), f"vc: a colour taken off again: {ml_got}")
ml_driver = spawn("character", ml_x - 12, ml_y - 10)
ml_driver.color = lua.table_from({"r": 0, "g": 0, "b": 1, "a": 1})
ml_car.set_driver(ml_driver)
tick(20)
ml_got = ml_paints(take())
check(ml_got and ml_got[-1].get(ml_car.unit_number) == (0x0000FF, 255), f"vc: a driven car wears its driver's colour: {ml_got}")
# The car is driven out of sight, its driver gets out there, and the client comes to it: it must hear the car is bare.
ml_car.position = lua.table_from({"x": ml_x + 300, "y": ml_y})
alive(400)
take()
ml_car.set_driver(None)
alive(400)
take()
ml_car.position = lua.table_from({"x": ml_x - 10, "y": ml_y - 10})
alive(60)
ml_got = ml_paints(take())
check(any(p.get(ml_car.unit_number) == (-1, 0) for p in ml_got), f"vc: a car parked out of sight doesn't keep its last driver's colour: {ml_got}")

# 3. A shield worn down with full health: in `s` of the update's last part, not in `l`.
ml_spider.grid = lua.table_from({"shield": 123, "max_shield": 150})
F["raise"]("on_entity_damaged", lua.table_from({"entity": ml_spider}))
tick(10)
ml_got = of_type(take(), "hp")
check(ml_got and ml_got[-1].get("s") == [ml_spider.unit_number, 820] and ml_spider.unit_number not in (ml_got[-1]["l"] or []),
      f"hp: a worn shield goes in s, thousandths, its full health unsaid: {ml_got[-1:]}")
ml_spider.grid.shield = 150
tick(10)
ml_got = of_type(take(), "hp")
check(ml_got and "s" not in ml_got[-1], f"hp: no s once it is charged again: {ml_got[-1:]}")
ml_wall = spawn("stone-wall", ml_x + 4, ml_y - 4)
ml_wall.health = 10
F["raise"]("on_entity_damaged", lua.table_from({"entity": ml_wall}))
tick(10)
check(ml_wall.unit_number in of_type(take(), "hp")[-1]["l"] and not (g.storage.f3d.grids and g.storage.f3d.grids[ml_wall.unit_number]),
      "hp: a wall has its health read, never a shield")

# 4. Stickers: the flames on a burning biter, one search for all of them, an empty list at the end, then nothing.
ml_fire = spawn("fire-sticker", ml_x + 10, ml_y + 10, target=ml_biters[0], time_to_live=900)
F.finds = lua.table_from({})
alive(60)
ml_got = of_type(take(), "sk")
check(ml_got and ml_got[-1]["l"] == [ml_biters[0].unit_number, "fire-sticker", 900], f"sk: who burns, with what and how long: {ml_got[-1:]}")
check(1 <= int(F.finds["sticker"] or 0) <= 4, f"sk: at most a search every 15 ticks, none a unit: {F.finds['sticker']}")
alive(60)
check(len(of_type(take(), "sk")) == 4, "sk: four times a second while something is stuck")
# For a client that says `skn` the names once, their numbers in the list.
say(sk=1, skn=1)
ml_slowed = [spawn("slowdown-sticker", ml_x + 13, ml_y + 10, target=ml_biters[i], time_to_live=900) for i in (1, 2)]
alive(30)
ml_got = of_type(take(), "sk")
ml_named = {(ml_got[-1]["l"][i], ml_got[-1]["n"][ml_got[-1]["l"][i + 1] - 1]) for i in range(0, len(ml_got[-1]["l"]), 3)} if ml_got else None
check(ml_named == {(ml_biters[0].unit_number, "fire-sticker"), (ml_biters[1].unit_number, "slowdown-sticker"), (ml_biters[2].unit_number, "slowdown-sticker")}
      and sorted(ml_got[-1]["n"]) == ["fire-sticker", "slowdown-sticker"], f"sk: names as numbers of the list n: {ml_got[-1:]}")
for ml_e in ml_slowed:
    ml_e.destroy()
say(sk=1)
alive(30)
check(all("n" not in m for m in of_type(take(), "sk")[-1:]), "sk: names as before for one that doesn't")
ml_fire.destroy()
alive(60)
ml_got = of_type(take(), "sk")
check([m["l"] for m in ml_got] in ([[]], [{}]), f"sk: one empty list once it is gone, then nothing: {ml_got}")
F.finds = lua.table_from({})
alive(240)
check(int(F.finds["sticker"] or 0) <= 4, f"sk: a search a second while it is quiet: {F.finds['sticker']}")
F.finds = None
ml_slow = spawn("slowdown-sticker", ml_x + 10, ml_y + 10, target=ml_biters[0])
set_perf(stickers=False)
alive(120)
check(not of_type(take(), "sk"), "sk: none with /f3d-perf stickers off")
set_perf()
say()
alive(120)
check(not of_type(take(), "sk"), "sk: none for a client that doesn't ask")
ml_slow.destroy()
