# Bridge test slice 119: a schedule changed from its window changes only what the player changed (schedule_edit.lua), with
# the game's single calls: a train under way goes on, a waiting one keeps the time it has waited, a manual one stays
# manual, a group and the interrupts stay. "Rename all stops with this name" takes the schedules along.
import json
import random


def se_lua(value):
    return lua.table_from(json.loads(json.dumps(value)), recursive=True)  # (each record a table of its own)


def se_wait(n, how="and"):
    return {"type": "time", "compare_type": how, "ticks": n * 60}


def se_rec(name, *waits, **more):
    return {"station": name, "wait_conditions": list(waits) or [se_wait(ord(name[0]))], **more}


SE_FULL = {"type": "full", "compare_type": "or"}
SE_ITEMS = {"type": "item_count", "compare_type": "and",
            "condition": {"first_signal": {"type": "item", "name": "iron-plate"}, "comparator": ">=", "constant": 0}}
SE_A, SE_B, SE_C, SE_D = (se_rec(n) for n in "ABCD")
SE_T = se_rec("T", temporary=True, created_by_interrupt=True)
SE_INTS = [{"name": "Fuel", "conditions": [{"type": "empty", "compare_type": "and"}], "targets": [se_rec("F")], "inside_interrupt": False}]
SE_WHOLE = {"set_records", "go_to_station"}

fresh_world()
F.share_groups = True
send({"t": "hello", "v": 1, "sid": "se", "w": 1})
tick(4)
take()
se_me = g.storage.f3d.puppet
se_x, se_y = se_me.position.x, se_me.position.y
se_loco = spawn("locomotive", se_x + 2, se_y + 1, force="player")
se_train = se_loco.train
send(open_cmd(se_loco))
tick(2)
take()


def se_calls():
    calls = [str(c) for c in F.schedule_calls.values()]
    F.schedule_calls = lua.table()
    return calls


def se_put(train, records, current, waited=300, manual=False):
    s = F.train_schedules[train]
    s.records, s.current, s.ticks_in_station = se_lua(records), current, waited
    F.train_data[train].speed = 0.25
    F.train_data[train].manual_mode = manual
    train.get_schedule().set_interrupts(se_lua(SE_INTS))
    se_calls()


def se_plain(rec):
    """A record without what is Factorio's default, as either side may write it."""
    out = {k: v for k, v in rec.items() if v not in (None, False, []) and not (k == "allows_unloading" and v is True)}
    return json.dumps(out, sort_keys=True)


def se_now(train):
    s = train.get_schedule()
    return [se_plain(r) for r in to_py(s.get_records() or lua.table())]


def se_send(records):
    send({"t": "set_schedule", "u": se_loco.unit_number, "records": records})
    tick(1)
    s, td = F.train_schedules[se_train], F.train_data[se_train]
    return s.current, td.speed, s.ticks_in_station, td.manual_mode


# --- one thing changed: the single call for it, and nothing else about the train ---------------------------------
se_a9 = se_rec("A", se_wait(9))
SE_CASES = (  # what, before, heading for, sent, heading for then, the calls
    ("nothing", [SE_A, SE_B, SE_C], 2, [SE_A, SE_B, SE_C], 2, []),
    ("a stop added at the end", [SE_A, SE_B], 2, [SE_A, SE_B, SE_C], 2, ["add_record"]),
    ("a stop added before", [SE_A, SE_B], 2, [SE_C, SE_A, SE_B], 3, ["add_record"]),
    ("an earlier stop removed", [SE_A, SE_B, SE_C], 2, [SE_B, SE_C], 1, ["remove_record"]),
    ("a later stop removed", [SE_A, SE_B, SE_C], 2, [SE_A, SE_B], 2, ["remove_record"]),
    ("an earlier stop dragged past it", [SE_A, SE_B, SE_C], 2, [SE_B, SE_C, SE_A], 1, ["drag_record"]),
    ("a later stop dragged before it", [SE_A, SE_B, SE_C], 2, [SE_C, SE_A, SE_B], 3, ["drag_record"]),
    ("itself dragged to the end", [SE_A, SE_B, SE_C], 1, [SE_B, SE_C, SE_A], 3, ["drag_record"] * 2),
    ("itself dragged one up", [SE_A, SE_B, SE_C], 2, [SE_B, SE_A, SE_C], 1, ["drag_record"]),
    ("another stop's wait changed", [SE_A, SE_B], 2, [se_a9, SE_B], 2, ["change_wait_condition"]),
    ("its own wait changed", [SE_A, SE_B], 1, [se_a9, SE_B], 1, ["change_wait_condition"]),
    ("a wait added to its own", [SE_A, SE_B], 1, [se_rec("A", *SE_A["wait_conditions"], SE_FULL), SE_B], 1,
     ["add_wait_condition", "change_wait_condition"]),
    ("one of its waits removed", [se_rec("A", se_wait(1), SE_FULL, SE_ITEMS), SE_B], 1, [se_rec("A", se_wait(1), SE_ITEMS), SE_B], 1,
     ["remove_wait_condition"]),
    ("and made or", [se_rec("A", se_wait(1), se_wait(2)), SE_B], 1, [se_rec("A", se_wait(1), se_wait(2, "or")), SE_B], 1, ["change_wait_condition"]),
    ("a temporary stop shown with the others, one removed", [SE_A, SE_T, SE_B], 2, [SE_T, SE_B], 1, ["remove_record"]),
    ("a temporary stop removed", [SE_A, SE_T, SE_B], 1, [SE_A, SE_B], 1, ["remove_record"]),
    ("a temporary stop's wait changed", [SE_A, SE_T], 2, [SE_A, {**SE_T, "wait_conditions": [se_wait(5)]}], 2, ["change_wait_condition"]),
    ("the defaults left out", [SE_A, SE_B], 2, [{"station": "A", "wait_conditions": [{"type": "time", "ticks": 65 * 60}]}, SE_B], 2, []),
)
for se_manual in (False, True):
    for se_what, se_old, se_cur, se_new, se_want, se_do in SE_CASES:
        se_put(se_train, se_old, se_cur, manual=se_manual)
        se_got = se_send(se_new)
        se_did = se_calls()
        check(se_got == (se_want, 0.25, 300, se_manual) and se_did == se_do,
              f"schedule: {se_what}, manual {se_manual}: goes on to its stop at its speed with its wait: {se_got} by {se_did}")
        if se_what != "the defaults left out":
            check(se_now(se_train) == [se_plain(r) for r in se_new], f"schedule: {se_what}: the list the client sent: {se_now(se_train)}")
        check(len(se_train.get_schedule().get_interrupts()) == 1, f"schedule: {se_what}: the interrupts stay")

# The stop it is heading for removed: on to the next, without stopping dead.
for se_old, se_cur, se_new, se_want in (([SE_A, SE_B, SE_C], 2, [SE_A, SE_C], 2), ([SE_A, SE_B, SE_C], 3, [SE_A, SE_B], 1),
                                        ([SE_A, SE_B], 2, [SE_A, SE_C], 2)):
    se_put(se_train, se_old, se_cur)
    se_got, se_did = se_send(se_new), se_calls()
    check(se_got == (se_want, 0.25, 0, False) and not SE_WHOLE & set(se_did) and se_now(se_train) == [se_plain(r) for r in se_new],
          f"schedule: its own stop gone: {se_got} by {se_did}")

# Every stop removed, and the first ones of an empty schedule.
se_put(se_train, [SE_A, SE_B], 2)
se_send([])
check(se_calls() == ["clear_records"] and se_now(se_train) == [] and len(se_train.get_schedule().get_interrupts()) == 1,
      "schedule: emptied, the interrupts stay")
se_send([SE_A, SE_B])
check(se_calls() == ["add_record"] * 2 and se_now(se_train) == [se_plain(SE_A), se_plain(SE_B)], f"schedule: stops for an empty one: {se_now(se_train)}")

# Any list for any other: always exactly what was sent, and never as a whole.
se_dice = random.Random(119)
se_bad = []
for se_i in range(150):
    se_pick = lambda: [se_rec(se_dice.choice("ABC"), se_wait(se_dice.randint(1, 3))) for _ in range(se_dice.randint(1, 6))]
    se_old, se_new = se_pick(), se_pick()
    if se_i % 3:  # (an order of the same ones)
        se_new = se_dice.sample(se_old, len(se_old))
    se_cur = se_dice.randint(1, len(se_old))
    se_put(se_train, se_old, se_cur)
    se_got, se_did = se_send(se_new), se_calls()
    if "set_records" in se_did or se_now(se_train) != [se_plain(r) for r in se_new]:
        se_bad.append((se_i, texts(take()), [se_plain(r) for r in se_old], se_cur, [se_plain(r) for r in se_new], se_got, se_did, se_now(se_train)))
    if se_i % 10 == 0:
        send({"t": "hello", "v": 1, "sid": "se", "w": 1})
check(not se_bad, f"schedule: 150 random changes, {len(se_bad)} went wrong: {[b[:2] for b in se_bad]} {se_bad[:1]}")

# --- when the single calls don't do it: the whole list, as before --------------------------------------------------
for se_manual in (False, True):
    se_put(se_train, [SE_A, SE_B, SE_C], 2, manual=se_manual)
    F.schedule_breaks = "drag_record"
    se_got, se_did = se_send([SE_B, SE_C, SE_A]), se_calls()
    F.schedule_breaks = None
    check(se_got[0] == 1 and se_got[3] is se_manual and "set_records" in se_did and se_now(se_train) == [se_plain(r) for r in (SE_B, SE_C, SE_A)],
          f"schedule: a call the game refuses: the whole list is set, still to its stop, manual {se_manual}: {se_got} by {se_did}")
F.drag_in_front = True
se_put(se_train, [SE_A, SE_B, SE_C], 2)
se_got, se_did = se_send([SE_B, SE_C, SE_A]), se_calls()
F.drag_in_front = False
check(se_got == (1, 0.25, 300, False) and "set_records" not in se_did and se_now(se_train) == [se_plain(r) for r in (SE_B, SE_C, SE_A)],
      f"schedule: a drag that falls one short is put right: {se_got} by {se_did}")
take()
se_put(se_train, [SE_A, SE_B], 2)
se_got = se_send([SE_A, {"wait_conditions": []}])
check(se_now(se_train) == [se_plain(SE_A), se_plain(SE_B)] and se_got == (2, 0.25, 300, False)
      and any("Can't set the schedule" in t for t in texts(take())), f"schedule: a record of nowhere is refused, all stays: {se_got}")
se_got = se_send([SE_A, SE_B, {"station": "C", "wait_conditions": [{"ticks": 5}]}])
check(se_now(se_train) == [se_plain(SE_A), se_plain(SE_B)] and se_got[0] == 2, f"schedule: nor a wait of no kind: {se_now(se_train)} {se_got}")
se_calls()

# --- a train of a group: the others keep theirs too -----------------------------------------------------------------
se_mates = [spawn("locomotive", se_x + 40 + 10 * i, se_y + 1, force="player").train for i in range(2)]
se_put(se_train, [SE_A, SE_B, SE_C], 2)
se_train.group = "Ore"
for se_i, se_mate in enumerate(se_mates):
    se_mate.group = "Ore"
    F.train_schedules[se_mate].current = 3 - 2 * se_i
    F.train_schedules[se_mate].ticks_in_station = 77
    F.train_data[se_mate].speed = 0.5
se_calls()
se_got = se_send([SE_C, SE_A, SE_B])
check(se_got == (3, 0.25, 300, False) and se_train.group == "Ore" and se_calls() == ["drag_record"], f"group: a stop dragged: {se_got}")
check([(F.train_schedules[m].current, F.train_schedules[m].ticks_in_station, F.train_data[m].speed, m.group, se_now(m) == se_now(se_train))
       for m in se_mates] == [(1, 77, 0.5, "Ore", True), (2, 77, 0.5, "Ore", True)], "group: the others have it too and go on to their stops")

# "Change station": what was heading for the old one goes to the new one, in the whole group.
send({"t": "train_station", "u": se_loco.unit_number, "i": 1, "station": "D"})
tick(1)
check([F.train_schedules[t].current for t in (se_train, *se_mates)] == [3, 1, 2] and not SE_WHOLE & set(se_calls())
      and to_py(se_train.get_schedule().get_records())[0]["station"] == "D", "train_station: each train of the group still goes to its stop")

# --- "rename all stops with this name" ------------------------------------------------------------------------------
se_stops = [spawn("train-stop", se_x + 4 + 4 * i, se_y + 4, force="player", backer_name="Old") for i in range(2)]
se_old, se_other = se_rec("Old"), se_rec("B", {"type": "at_station", "compare_type": "and", "station": "Old"})
se_ints = [{"name": "Go", "conditions": [{"type": "not_at_station", "compare_type": "and", "station": "Old"}],
            "targets": [se_rec("Old"), se_rec("X", {"type": "specific_destination_full", "compare_type": "and", "station": "Old"})], "inside_interrupt": True}]
se_put(se_train, [se_old, se_other, se_old], 1, manual=True)
se_single = spawn("locomotive", se_x + 80, se_y + 1, force="player").train
se_put(se_single, [SE_A, {**se_old, "temporary": True}], 2)
for se_t in (se_train, se_single):
    se_t.get_schedule().set_interrupts(se_lua(se_ints))
for se_mate in se_mates:
    se_mate.group = ""
for se_mate, se_i in zip(se_mates, (2, 3)):
    se_mate.group = "Ore"
    F.train_schedules[se_mate].current = se_i
send({"t": "close"})
send(open_cmd(se_stops[0]))
tick(2)
se_calls()


def se_rename(name, stop=0, **more):
    send({"t": "set_stop", "u": se_stops[stop].unit_number, "name": name, **more})
    tick(1)


def se_names(train):
    s = train.get_schedule()
    out = []
    for r in to_py(s.get_records()) + [r for i in to_py(s.get_interrupts()) for r in i["targets"] + [{"station": "if", "wait_conditions": i["conditions"]}]]:
        out += [r["station"]] + [w["station"] for w in r["wait_conditions"] if "station" in w]
    return out


se_rename("One")
check(se_names(se_train) == ["Old", "B", "Old", "Old", "Old", "X", "Old", "if", "Old"] and se_calls() == [],
      f"a stop renamed alone: no schedule changes, as in Factorio: {se_names(se_train)}")
se_rename("Old")
se_rename("New", all=1)
check([s.backer_name for s in se_stops] == ["New", "New"] and g.storage.f3d_renames is None, "all stops of the name are renamed, and it is done at once")
for se_t in (se_train, *se_mates):
    check(se_names(se_t) == ["New", "B", "New", "New", "New", "X", "New", "if", "New"], f"rename all: records, waits and interrupts: {se_names(se_t)}")
check(se_names(se_single) == ["A", "New", "New", "X", "New", "if", "New"] and se_single.get_schedule().get_record(se_lua({"schedule_index": 2})).temporary is True,
      f"rename all: a train of no group, with a temporary stop: {se_names(se_single)}")
se_did = se_calls()
check(se_did.count("set_interrupts") == 2 and se_did.count("add_record") == 3 and not SE_WHOLE & set(se_did),
      f"rename all: a group's schedule is changed once: {se_did}")
check([F.train_schedules[t].current for t in (se_train, *se_mates, se_single)] == [1, 2, 3, 2] and se_train.manual_mode is True
      and se_train.get_schedule().get_interrupts()[1].inside_interrupt is True, "rename all: each goes to the stop it was going to, a manual one stays manual")

# Many trains: a share of them each tick, to the end also when the client leaves; two renames one after the other.
se_many = [spawn("locomotive", se_x + 100 + 8 * i, se_y + 20, force="player").train for i in range(120)]
for se_t in se_many:
    se_put(se_t, [SE_A, se_rec("New")], 2)
send({"t": "hello", "v": 1, "sid": "se", "w": 1})
send({"t": "set_stop", "u": se_stops[0].unit_number, "name": "Mid", "all": 1})
send({"t": "set_stop", "u": se_stops[0].unit_number, "name": "End", "all": 1})
tick(1)
se_done = sum("New" not in se_names(t) for t in se_many)
check(0 < se_done < 120 and len(g.storage.f3d_renames) == 2, f"rename all, 120 trains: some of them each tick: {se_done}")
send({"t": "bye"})
tick(60)
check(all(se_names(t)[:2] == ["A", "End"] for t in se_many) and g.storage.f3d_renames is None, "rename all: every train in the end, without a client")

# A temporary stop's rail comes back to the bridge as a position alone: an elevated rail over a ground one stays elevated.
se_low = spawn("straight-rail", se_x + 21, se_y + 21, force="player")
se_high = spawn("elevated-straight-rail", se_x + 21, se_y + 21, force="player")
F.train_schedules[se_train].records = lua.table_from([se_lua(SE_A),
    lua.table_from({"rail": se_high, "temporary": True, "wait_conditions": se_lua([se_wait(5)])})])
F.train_schedules[se_train].current = 1
se_at = [round(se_high.position.x * 256), round(se_high.position.y * 256)]
se_send([SE_A, {"rail": se_at, "temporary": True, "wait_conditions": [se_wait(6)]}])
se_got = se_train.get_schedule().get_records()[2].rail
check(se_got.name == se_high.name, f"a temporary stop on an elevated rail keeps its rail: {se_got and se_got.name}")

# --- a platform, from its hub's window ------------------------------------------------------------------------------
fresh_world()
send({"t": "hello", "v": 1, "sid": "se", "w": 1})
tick(2)
F.commands["f3d-platform"](se_lua({"name": "f3d-platform", "parameter": "new"}))
se_p = g.game.forces.player.platforms[1]
F.commands["f3d-platform"](se_lua({"name": "f3d-platform", "parameter": "board 1"}))
tick(2)
send(open_cmd(se_p.hub))
tick(2)
take()
SE_N, SE_V, SE_N2 = se_rec("nauvis", se_wait(1)), se_rec("vulcanus", se_wait(2)), se_rec("nauvis", se_wait(3))
SE_VT = se_rec("vulcanus", se_wait(4), temporary=True, created_by_interrupt=True)
for se_paused in (False, True):
    for se_what, se_live, se_new, se_want, se_do in (
            ("a stop added", [SE_N, SE_V], [SE_N, SE_V, SE_N2], 2, ["add_record"]),
            ("an earlier stop removed", [SE_N, SE_V, SE_N2], [SE_V, SE_N2], 1, ["remove_record"]),
            ("a stop dragged", [SE_N, SE_V, SE_N2], [SE_N2, SE_N, SE_V], 3, ["drag_record"]),
            ("its own wait changed", [SE_N, SE_V], [SE_N, se_rec("vulcanus", se_wait(9))], 2, ["change_wait_condition"]),
            ("Unload turned off", [SE_N, SE_V], [SE_N, {**SE_V, "allows_unloading": False}], 2, ["set_allow_unloading"]),
            ("a temporary stop the window didn't show", [SE_N, SE_VT, SE_V], [se_rec("nauvis", se_wait(9)), SE_V], 2, ["change_wait_condition"]),
            ("a place nobody knows", [SE_N, SE_V], [SE_N, SE_V, se_rec("nowhere")], 2, [])):
        se_s = se_p.get_schedule()
        se_s.set_records(se_lua(se_live))
        se_s.set_interrupts(se_lua([{"name": "Ammo", "conditions": [se_wait(7)], "targets": [SE_N]}]))
        se_s.go_to_station(2)
        se_p.paused = se_paused
        F.platform_data[se_p].schedule.ticks_in_station = 300
        se_calls()
        send({"t": "set_schedule", "u": se_p.hub.unit_number, "records": se_new})
        tick(1)
        se_did = se_calls()
        se_full = [r for r in se_new if r["station"] != "nowhere"]
        if len(se_live) == 3 and SE_VT in se_live:
            se_full.insert(1, SE_VT)
        se_got = (se_s.current, se_s.ticks_in_station, se_p.paused, len(se_s.get_interrupts()))
        check(se_got == (se_want, 300, se_paused, 1) and se_did == se_do and [se_plain(r) for r in to_py(se_s.get_records())] == [se_plain(r) for r in se_full],
              f"platform, {se_what}, paused {se_paused}: goes on, its wait and interrupts stay: {se_got} by {se_did}")
take()
