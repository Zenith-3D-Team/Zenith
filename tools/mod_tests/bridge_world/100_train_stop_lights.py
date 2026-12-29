# Bridge test slice 100_train_stop_lights.py
# A train stop's lights (`st` 0 to 4, movers.lua stop_lights) and artillery flares (`gf` rows and `gf.fl`, shots.lua).

fresh_world()
tl_es = g.defines.entity_status


def tl_hear(n=60):
    """What `st` said of each train stop over n ticks: unit -> its last state."""
    got = {}
    for _ in range(n):
        alive(1)
        for m in take():
            if m["t"] == "st":
                got.update({u: v for u, v in zip(m["l"][::2], m["l"][1::2]) if u in tl_units})
            elif m["t"] == "mst":
                tl_mst.update(m["l"][::2])
    return got


tl_mst = set()
tl_rail = spawn("straight-rail", 10, -8, force="player")
tl_stop = spawn("train-stop", 12, -6, force="player", backer_name="Iron", connected_rail=tl_rail)
tl_lone = spawn("train-stop", 20, -6, force="player", backer_name="Coal")
tl_lone.status = tl_es.not_connected_to_rail
tl_asm = spawn("assembling-machine-1", 26.5, -6.5, force="player")
tl_u, tl_units = tl_stop.unit_number, {tl_stop.unit_number, tl_lone.unit_number}
tl_train = lua.table_from({"id": 7})
say(mst=1)
send({"t": "focus", "x": 0, "y": 0, "r": 48})
got = tl_hear(120)
check(got == {tl_u: 1, tl_lone.unit_number: 0}, f"st: a free stop is 1, one without a rail 0: {got}")
tl_stop.trains_count = 1
check(tl_hear().get(tl_u) == 2, "st: 2 with a train on its way")
F.stopped_trains[tl_stop] = tl_train
check(tl_hear().get(tl_u) == 3, "st: 3 once it stands there")
tl_stop.status = tl_es.disabled_by_control_behavior
check(tl_hear().get(tl_u) == 4, "st: 4 switched off by the circuit network, the train still there")
tl_stop.status = None
check(tl_hear().get(tl_u) == 3, "st: and 3 again")
F.stopped_trains[tl_stop] = None
tl_stop.trains_count = 0
check(tl_hear().get(tl_u) == 1, "st: 1 after it left")
check(tl_asm.unit_number in tl_mst and not tl_mst & tl_units, f"mst: machines, never a stop: {tl_mst}")

# 200 free stops: the train standing there is never asked for, only how many there are for each.
lua.execute("F_stop_asks = 0")
tl_ask = lua.eval("function() F_stop_asks = F_stop_asks + 1 return nil end")
tl_many = [spawn("train-stop", -44 + 4 * (i % 20), 10 + 3 * (i // 20), force="player", backer_name="Iron", connected_rail=tl_rail) for i in range(200)]
for e in tl_many:
    F.entity_data(e).get_stopped_train = tl_ask
tl_units |= {e.unit_number for e in tl_many}
got = tl_hear(330)
check(all(got.get(e.unit_number) == 1 for e in tl_many), f"st: 200 free stops all said free: {len(got)}")
check(lua.eval("F_stop_asks") == 0, f"st: and none asked for its train: {lua.eval('F_stop_asks')}")
tl_many[0].trains_count = 1
check(tl_hear().get(tl_many[0].unit_number) == 2 and lua.eval("F_stop_asks") > 0, "st: one with a train on its way is")
for e in tl_many:
    e.destroy()

# --- artillery flares ----------------------------------------------------------------------------------------------
fl_me = g.storage.f3d.puppet
fl_x, fl_y = fl_me.position.x, fl_me.position.y
fl_searches = "projectile,artillery-projectile,stream,beam,explosion"


def fl_hear(n):
    """The `gf` messages of n ticks."""
    got = []
    for _ in range(n):
        alive(1)
        got += of_type(take(), "gf")
    return got


def fl_throw(dx):
    send({"t": "throw", "item": "artillery-targeting-remote", "x": fixed(fl_x + dx), "y": fixed(fl_y)})


send({"t": "focus", "x": fixed(fl_x), "y": fixed(fl_y), "r": 48})
check(fl_hear(130) == [], "gf: nothing without fires or flares")
fl_throw(10)
got = fl_hear(3)
fl_id = got[0]["l"][0] if got and got[0]["l"] else None
check(got and got[0]["l"] == [fl_id, "artillery-flare", fixed(fl_x + 10), fixed(fl_y), -1]
      and got[0].get("fl") == [fl_id, fixed(fl_x + 10), fixed(fl_y)] and got[0].get("si") == F.surface.index,
      f"gf: the remote's flare lies there at once, and is on the map: {got}")
fl_throw(300)
got = fl_hear(3)
check(got and len(got[0]["l"]) == 5 and sorted(got[0]["fl"][1::3]) == [fixed(fl_x + 10), fixed(fl_x + 300)],
      f"gf: one far away is only on the map: {got}")

# A flare lies there for a minute: that alone keeps nothing awake.
fl_hear(120)
F.finds = lua.table_from({})
got = fl_hear(240)
check(len(got) == 4 and all(len(m["l"]) == 5 and len(m["fl"]) == 6 for m in got), f"gf: said once a second meanwhile: {len(got)}")
finds = to_py(F.finds)
F.finds = None
check(finds.get(fl_searches, 0) <= 4, f"flares: projectiles are searched for once a second, not at every other tick: {finds}")
check("artillery-flare" not in finds, f"flares: no search for them alone: {finds}")

# A client that starts over hears of both again.
say(sid="s2")
send({"t": "focus", "x": fixed(fl_x), "y": fixed(fl_y), "r": 48})
got = fl_hear(130)
check(got and len(got[-1]["fl"]) == 6, f"gf: a new client hears of the flares there are: {got[-1:]}")

for e in [e for e in F.surface.entities.values() if e.name == "artillery-flare"]:
    e.destroy()
got = fl_hear(300)
check([len(m["l"] or []) + len(m["fl"] or []) for m in got] == [0, 0, 0], f"gf: their end is said three times, then nothing: {got}")
check(g.storage.f3d_flares is None, "flares: and nothing of them is kept")

# A player's remote in Factorio itself: the flare is found where it was thrown, on the next tick.
F.create_player(2, "hybrid_tester", 10, 10)
F["raise"]("on_player_used_capsule", lua.table_from({
    "player_index": 2, "item": g.prototypes.item["artillery-targeting-remote"], "position": {"x": 400.0, "y": 20.0}}, recursive=True))
fl_theirs = spawn("artillery-flare", 400.0, 20.0, force="player")
got = fl_hear(5)
check(got and got[0]["l"] in ([], {}) and got[0]["fl"][1:] == [fixed(400), fixed(20)], f"gf.fl: a flare thrown in Factorio itself: {got}")
fl_theirs.destroy()
fl_hear(300)

# Many thrown while no client is there to look: only so many places are kept.
for _ in range(400):
    F["raise"]("on_player_used_capsule", lua.table_from({
        "player_index": 2, "item": g.prototypes.item["artillery-targeting-remote"], "position": {"x": 400.0, "y": 20.0}}, recursive=True))
looks = to_py(g.storage.f3d_flares.looks)
check(len(looks) == 300, f"flares: at most 300 places to look at: {len(looks)}")
fl_hear(5)
check(g.storage.f3d_flares is None, "flares: looked at once, and with none there nothing is kept")
fl_hear(60)

# Another team's flare is never told of, near and in sight as it may be.
F.add_team("red")
fl_red = spawn("artillery-flare", fl_x + 6, fl_y, force="red")
got = fl_hear(130)
check(not any(m["l"] or m.get("fl") for m in got), f"gf: another team's flare: {got}")
fl_red.destroy()
