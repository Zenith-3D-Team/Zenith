# Bridge test slice 13: TRAIN-GAPS S3, S4, S7. What a train's screen says of its stops (sx: the
# schedule's stations no stop has, sd: the disabled ones), "Change station" (train_station), stops
# added by name or by a Shift+click (train_add_stop), Ctrl+click temporary stops near a rail or a stop
# (train_temp with r) with Factorio's 5 s wait and its messages, and the "Add station" list's
# accessibility (train_access -> tra).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
tp_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
tp_me = g.storage.f3d.puppet
tp_x, tp_y = tp_me.position.x, tp_me.position.y
tp_rail_a = spawn("straight-rail", tp_x + 4, tp_y + 2, force="player")
tp_rail_b = spawn("straight-rail", tp_x + 40, tp_y + 2, force="player")
tp_iron = spawn("train-stop", tp_x + 6, tp_y + 4, force="player", backer_name="Iron", connected_rail=tp_rail_a)
tp_iron2 = spawn("train-stop", tp_x + 30, tp_y + 4, force="player", backer_name="Iron", connected_rail=tp_rail_b)
tp_coal = spawn("train-stop", tp_x + 10, tp_y + 4, force="player", backer_name="Coal")  # on no rail
tp_loco = spawn("locomotive", tp_x + 2, tp_y + 1, force="player")
tp_train = tp_loco.train
tp_sched = tp_train.get_schedule()
tp_open = {"t": "open", "u": tp_loco.unit_number, "p": tp_eid["locomotive"], "x": fixed(tp_loco.position.x), "y": fixed(tp_loco.position.y)}
send(tp_open)
tick(2)


def tp_info(ticks=1):
    tick(ticks)
    gui = [m for m in of_type(take(), "gui") if m["u"] == tp_loco.unit_number]
    return gui[-1]["tr"] if gui else {}


def tp_records():
    return [dict(r) for r in (tp_sched.get_records() or {}).values()]


def tp_waits(rec):
    return [dict(w) for w in (rec.get("wait_conditions") or {}).values()]


def tp_said(msgs):
    return [m["text"] for m in of_type(msgs, "msg")]


tr = tp_info()
check(tr.get("stops") == ["Coal", "Iron"] and "sx" not in tr and "sd" not in tr,
      f"S7: a train's screen lists its stops; nothing missing or disabled: {tr.get('stops')} {tr.get('sx')} {tr.get('sd')}")
waits = [{"type": "time", "compare_type": "or", "ticks": 1800}]
send({"t": "set_schedule", "u": tp_loco.unit_number, "records": [{"station": "Iron", "wait_conditions": waits},
                                                                   {"station": "Nowhere", "wait_conditions": waits}]})
tr = tp_info()
check(tr.get("sx") == ["Nowhere"], f"S7: a station no stop has is listed in sx (Factorio's red 'No stops with this name exist.'): {tr.get('sx')}")
F.disabled_stops[tp_iron] = True
tr = tp_info(31)
check(tr.get("sd") == {"Iron": [2, 1]}, f"S7: sd counts a name's stops and its disabled ones: {tr.get('sd')}")
F.disabled_stops[tp_iron2] = True
tr = tp_info(31)
check(tr.get("sd") == {"Iron": [2, 2]}, f"S7: all of them disabled ('Both stops are disabled.'): {tr.get('sd')}")
F.disabled_stops[tp_iron] = None
F.disabled_stops[tp_iron2] = None

# S3: "Change station" keeps the record's waits, and the train heads for the record it was going to.
send({"t": "train_go", "u": tp_loco.unit_number, "i": 2})
tick(1)
tp_train.manual_mode = True
send({"t": "train_station", "u": tp_loco.unit_number, "i": 2, "station": "Coal"})
tick(1)
recs = tp_records()
check([r.get("station") for r in recs] == ["Iron", "Coal"] and tp_waits(recs[1]) == waits,
      f"S3: train_station changes record 2's stop and keeps its wait conditions: {recs}")
check(tp_sched.current == 2 and tp_train.manual_mode is True,
      f"S3: the train still heads for record 2, and a manual train stays manual: {tp_sched.current} {tp_train.manual_mode}")
tp_train.manual_mode = False
send({"t": "train_station", "u": tp_loco.unit_number, "i": 9, "station": "Coal"})
send({"t": "train_station", "u": tp_loco.unit_number, "i": 1, "station": ""})
tick(1)
said = tp_said(take())
check(len(tp_records()) == 2 and any("Can't change the station" in t for t in said) and "Which station?" in said,
      f"S3: a record that isn't there, or no station, changes nothing: {said}")

# S3 + S4: stops added by name (the dialog) and by a Shift+click near a stop (the map, the camera).
send({"t": "train_add_stop", "u": tp_loco.unit_number, "station": "Iron", "waits": waits})
tick(1)
recs = tp_records()
check(len(recs) == 3 and recs[2].get("station") == "Iron" and tp_waits(recs[2]) == waits,
      f"S3: train_add_stop by name appends the stop with the client's waits: {recs}")
send({"t": "train_add_stop", "u": tp_loco.unit_number, "x": fixed(tp_x + 10.4), "y": fixed(tp_y + 3.6), "r": 512, "waits": waits})
tick(1)
recs = tp_records()
check(len(recs) == 4 and recs[3].get("station") == "Coal", f"S4: a Shift+click near a stop adds that stop: {recs}")
send({"t": "train_add_stop", "u": tp_loco.unit_number, "x": fixed(tp_x + 20), "y": fixed(tp_y + 20), "r": 512})
send({"t": "train_add_stop", "u": tp_loco.unit_number, "x": fixed(tp_x + 10.4), "y": fixed(tp_y + 3.6), "r": 512, "si": 99})
tick(1)
check(len(tp_records()) == 4, "S4: a Shift+click away from any stop, or on another surface, adds nothing")

# S7: a temporary stop gets Factorio's wait, 5 s (utility constant train_temporary_stop_wait_time).
send({"t": "set_schedule", "u": tp_loco.unit_number, "records": [{"station": "Iron", "wait_conditions": waits}]})
send({"t": "train_temp", "u": tp_loco.unit_number, "station": "Coal"})
tick(1)
recs = tp_records()
check(len(recs) == 2 and recs[1].get("temporary") is True and recs[1].get("station") == "Coal"
      and tp_waits(recs[1]) == [{"type": "time", "compare_type": "and", "ticks": 300}] and tp_sched.current == 2,
      f"S7: a temporary stop waits 5 s passed, as Factorio's, and the train goes there: {recs}")

# S4: Ctrl+click near a rail / a stop (train_temp with r), Factorio's two messages.
F.reachable = lua.eval("function(goal) if rawget(goal, 'rail') then return F.rail_ok == true end return goal.unit_number == %d end"
                       % tp_iron.unit_number)
F.rail_ok = True
F.path_requests = lua.table_from([])
send({"t": "set_schedule", "u": tp_loco.unit_number, "records": [{"station": "Iron", "wait_conditions": waits}]})
send({"t": "train_temp", "u": tp_loco.unit_number, "rail": [fixed(tp_x + 40.6), fixed(tp_y + 1.2)], "r": 512})
tick(1)
recs = tp_records()
req = F.path_requests[1]
check(len(recs) == 2 and recs[1].get("rail") is not None and recs[1]["rail"].position.x == tp_rail_b.position.x
      and recs[1].get("temporary") is True and tp_waits(recs[1])[0]["ticks"] == 300
      and req is not None and req.type == "any-goal-accessible" and req.goals[1].rail.position.x == tp_rail_b.position.x,
      f"S4: a Ctrl+click near a rail goes there as a temporary rail stop, its path checked first: {recs}")
F.rail_ok = False
send({"t": "train_temp", "u": tp_loco.unit_number, "rail": [fixed(tp_x + 40.6), fixed(tp_y + 1.2)], "r": 512})
send({"t": "train_temp", "u": tp_loco.unit_number, "rail": [fixed(tp_x + 60), fixed(tp_y + 60)], "r": 512})
tick(1)
said = tp_said(take())
check(len(tp_records()) == 2 and "No path to destination" in said and "No rail nearby" in said,
      f"S4: Factorio's 'No path to destination' and 'No rail nearby', and no stop added: {said}")
send({"t": "train_temp", "u": tp_loco.unit_number, "rail": [fixed(tp_x + 6.3), fixed(tp_y + 4.2)], "r": 512})
tick(1)
recs = tp_records()
check(len(recs) == 3 and recs[2].get("station") == "Iron" and recs[2].get("temporary") is True,
      f"S4: a Ctrl+click on a stop goes to that stop (by name) as a temporary one: {recs}")
send({"t": "train_temp", "u": tp_loco.unit_number, "rail": [fixed(tp_x + 10.3), fixed(tp_y + 4.2)], "r": 256})
tick(1)
check(len(tp_records()) == 3 and "No path to destination" in tp_said(take()),
      "S4: a stop on no rail (Coal) can't be got to: No path to destination")

# S3: the dialog's accessibility, one queued pathfinder search for every stop on a rail.
send({"t": "train_access", "u": tp_loco.unit_number})
tick(2)
tra = of_type(take(), "tra")
check(tra and tra[-1]["u"] == tp_loco.unit_number and sorted(map(tuple, tra[-1]["l"])) == [("Coal", 0, 1), ("Iron", 1, 2)],
      f"S3: tra lists the names not every stop of which the train can get to: [name, accessible, stops]: {tra}")
F.path_steps = 200000
send({"t": "train_access", "u": tp_loco.unit_number})
tick(2)
check(not of_type(take(), "tra"), "S3: a search the step cap cut off says nothing (unknown isn't inaccessible)")
F.path_steps = None
F.reachable = None
send({"t": "close"})
tick(1)
take()
