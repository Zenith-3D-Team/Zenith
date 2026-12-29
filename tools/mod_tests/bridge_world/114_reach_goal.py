# Bridge test slice 114_reach_goal.py
# From how far Enter gets into a vehicle (driving.lua, `/f3d-perf enter_reach`), and the scenario's goal text (`goal`, goal.lua).

fresh_world()
send({"t": "hello", "v": 1, "sid": "rg1", "w": 1})
tick(8)
take()
rg_me = g.storage.f3d.puppet
rg_eq = lua.eval("function(a, b) return a == b end")
for rg_e in list(F.surface.entities.values()):
    if rg_e.type in ("car", "locomotive", "cargo-wagon", "fluid-wagon", "spider-vehicle"):
        rg_e.destroy()


def rg_switch(value):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"enter_reach {value}"}))


def rg_board(x, y):
    """Enter pressed at x, y: the vehicle the character is in then (it gets out again), or None."""
    rg_me.position = lua.table_from({"x": x, "y": y})
    send({"t": "enter"})
    tick(2)
    v = rg_me.vehicle
    if v is not None:
        send({"t": "enter"})
        tick(2)
        check(rg_me.vehicle is None, "and out again")
    take()
    return v


# A car facing north, 1.8 wide here: its east side is 0.9 from its centre.
rg_car = spawn("car", 20.5, 0.5, force="player", orientation=0.0)
check(rg_board(20.5 + 0.9 + 2.95, 0.5) is not None, "enter_reach: 2.95 tiles from the car's side boards")
check(rg_board(20.5 + 0.9 + 3.05, 0.5) is None, "enter_reach: 3.05 doesn't (the prototype says 3)")
lua.execute("storage.f3d.puppet.prototype.enter_vehicle_distance = 4")
check(rg_board(20.5 + 0.9 + 3.95, 0.5) is not None and rg_board(20.5 + 0.9 + 4.05, 0.5) is None,
      "enter_reach: a character prototype with 4 reaches 4")
lua.execute("storage.f3d.puppet.prototype.enter_vehicle_distance = 3")

# A locomotive, 1.8 x 5.8 here: boarded at its end, further from its centre than 5 tiles, and with its box turned.
rg_loco = spawn("locomotive", 20.5, 30.5, force="player", orientation=0.0)
check(rg_board(20.5, 30.5 - 2.9 - 2.95) is not None and rg_board(20.5, 30.5 - 2.9 - 3.05) is None,
      "enter_reach: a locomotive boards within 3 tiles of its end")
check(rg_board(20.5 + 3.9, 30.5 + 3.7) is None, "enter_reach: facing north, too far from its corner")
rg_loco.orientation = 0.25
check(rg_board(20.5 + 3.9, 30.5 + 3.7) is not None, "enter_reach: facing east, the same place is in reach")
check(rg_board(20.5, 30.5 - 5.5) is None, "enter_reach: and north of it no longer")

# With several, the nearest side: the locomotive's end 1 tile away, not the car whose centre is nearer than its centre.
rg_loco.position = lua.table_from({"x": 60.5, "y": 0.5})
rg_loco.orientation = 0.0
rg_car.position = lua.table_from({"x": 64.0, "y": -3.4})
rg_got = rg_board(60.5, -3.4)
check(rg_got is not None and rg_eq(rg_got, rg_loco), "enter_reach: the vehicle with the nearest side is taken")

# Off: 5 tiles between the centres, the nearest centre.
rg_switch("off")
rg_got = rg_board(60.5, -3.4)
check(rg_got is not None and rg_eq(rg_got, rg_car), "enter_reach off: the vehicle with the nearest centre is taken")
rg_car.position = lua.table_from({"x": 20.5, "y": 0.5})
check(rg_board(25.4, 0.5) is not None and rg_board(25.6, 0.5) is None, "enter_reach off: 5 tiles from the car's centre")
rg_car.destroy()
check(rg_board(60.5, 0.5 - 5.2) is None, "enter_reach off: a locomotive's end doesn't board")
rg_switch("default")
check(rg_board(60.5, 0.5 - 5.2) is not None, "enter_reach on again: it does")
fresh_world()

# --- goal ---------------------------------------------------------------------------------------
send({"t": "hello", "v": 1, "sid": "go1", "w": 1})
tick(8)
lua.execute('F.goal = "Launch a rocket"')
tick(130)
check(not of_type(take(), "goal"), "goal: nothing without a real player")

F.multiplayer = False
F.make_player(g.storage.f3d.puppet)
lua.execute("F.goal = nil")
send({"t": "hello", "v": 1, "sid": "go2", "w": 0})
tick(130)
check(not of_type(take(), "goal"), "goal: nothing while the scenario sets none")
lua.execute('F.goal = { "goal-ore", 5, { "item-name.iron-ore" } }')
tick(60)
go = of_type(take(), "goal")
check([[m["text"], m["lv"], m.get("cp")] for m in go] == [[["goal-ore", 5, ["item-name.iron-ore"]], "freeplay", None]],
      f"goal: the player's goal within a second: {go}")
send({"t": "hello", "v": 1, "sid": "go2", "w": 1})
tick(480)
check(not of_type(take(), "goal"), "goal: nothing while it stays the same")
send({"t": "hello", "v": 1, "sid": "go2", "w": 1})
tick(125)
check(len(of_type(take(), "goal")) == 1, "goal: said again after 10 s, since it may have been lost")
lua.execute('F.goal = "Line one\\nLine two" script.level.campaign_name = "tutorial" script.level.level_name = "level-01"')
tick(60)
go = of_type(take(), "goal")
check([[m["text"], m["lv"], m.get("cp")] for m in go] == [["Line one\nLine two", "level-01", "tutorial"]], f"goal: another, of a campaign: {go}")
lua.execute('script.level.campaign_name = nil script.level.level_name = "freeplay"')

# A new handshake tells it again; {""} is none, as Factorio's tutorial clears it; one far too long isn't sent.
send({"t": "hello", "v": 1, "sid": "go3", "w": 0})
tick(130)
check([m["text"] for m in of_type(take(), "goal")] == ["Line one\nLine two"], "goal: a client that joins gets it")
lua.execute('F.goal = { "" }')
send({"t": "hello", "v": 1, "sid": "go3", "w": 1})
tick(60)
check([m["text"] for m in of_type(take(), "goal")] == [""], "goal: cleared -> an empty text")
lua.execute('F.goal = "short"')
tick(60)
take()
lua.execute('F.goal = string.rep("x", 9000)')
tick(60)
check([m["text"] for m in of_type(take(), "goal")] == [""], "goal: a text over 8000 bytes counts as none")
fresh_world()
