# Bridge test slice 93: a window's setting writes only what was changed. The client sends a whole list back with every
# change (a constant combinator's sections, an inserter's filters, a schedule's records); what it neither shows nor
# sends must stay as the game has it: a logistic group's maximums, planets and quality comparisons, filters' qualities,
# a manual train's mode.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
wc_me = g.storage.f3d.puppet
wc_x, wc_y = wc_me.position.x, wc_me.position.y


def wc_open(entity):
    send(open_cmd(entity))
    tick(2)
    gui = guis(take(), entity)
    return gui[-1] if gui else {}


# --- a constant combinator in a logistic group that chests and characters use too ---------------------
lua.execute("""
local v = function(name, quality, comparator) return { type = "item", name = name, quality = quality, comparator = comparator } end
F.logistic_groups["Mall"] = {
  { value = v("iron-plate", "rare", "≥"), min = 0, max = 200, import_from = "vulcanus", minimum_delivery_count = 25, request_from = "all" },
  { value = v("copper-plate", "normal", "="), min = 10, max = 20, request_from = "platforms" },
}
F.logistic_groups["Twice"] = {
  { value = v("iron-plate", "rare", "="), min = 50 },
  { value = v("iron-plate", "rare", "≥"), min = 0, max = 200 },
  { value = v("wood"), min = 0, max = 0 },
}""")
wc_comb = spawn("constant-combinator", wc_x + 2, wc_y + 2, force="player")
wc_behavior = wc_comb.get_control_behavior()
wc_behavior.get_section(1).group = "Mall"


def wc_group(name="Mall"):
    return [(f.value.name, f.value.quality, f.value.comparator, f.min, f.max, f.import_from, f.minimum_delivery_count, f.request_from)
            for f in F.logistic_groups[name].values()]


def wc_set(sections, on=True, entity=None):
    """The combinator's sections as the client sends them."""
    send({"t": "set_cb", "u": (entity or wc_comb).unit_number, "cb": {"enabled": on, "sections": sections}})
    tick(1)


wc_before = wc_group()
wc_cb = wc_open(wc_comb).get("cb", {})
wc_secs = wc_cb.get("sections", [])
check([s["s"] for s in wc_secs] == [[["item", "iron-plate", 0, "rare"], ["item", "copper-plate", 10]]], f"the combinator shows the group's signals: {wc_cb}")
wc_writes = F.section_writes
wc_set(wc_secs, on=False)
check(wc_behavior.enabled is False and wc_group() == wc_before and F.section_writes == wc_writes,
      f"turning the output off leaves the group's maximums, planet, sources, smallest delivery and comparison alone: {wc_group()}")
wc_secs.append({"g": "", "on": 1, "m": 1, "s": [["virtual", "signal-A", 3]]})
wc_set(wc_secs)
check(wc_group() == wc_before and wc_behavior.sections_count == 2 and wc_behavior.get_section(2).filters[1].value.name == "signal-A",
      f"so does a change in another section: {wc_group()}")
wc_secs[0]["s"][1][2] = 15
wc_set(wc_secs)
check(wc_group() == [wc_before[0], ("copper-plate", "normal", "=", 15, 20, None, None, "platforms")], f"a changed count changes only that: {wc_group()}")
# (The game takes no range of qualities with a count: SignalFilter in its API.)
wc_secs[0]["s"][0][2] = 80
wc_secs[1]["m"] = 5
wc_set(wc_secs)
check(wc_group()[0] == ("iron-plate", "rare", "=", 80, 200, "vulcanus", 25, "all") and wc_behavior.get_section(2).multiplier == 5,
      f"a count given to a range of qualities asks for the one shown, and the rest of the command goes on: {wc_group()}")
wc_secs[0]["s"][0][2] = 300
wc_set(wc_secs)
check(wc_group()[0][3:5] == (300, 300), f"a count over the maximum takes it along: {wc_group()}")
wc_secs[0]["s"][1] = ["item", "copper-plate", 15, "uncommon"]
wc_set(wc_secs)
check(wc_group()[1] == ("copper-plate", "uncommon", "=", 15, 20, None, None, "platforms"), f"another quality keeps the maximum: {wc_group()}")
del wc_secs[0]["s"][0]
wc_set(wc_secs)
check(wc_group() == [("copper-plate", "uncommon", "=", 15, 20, None, None, "platforms")], f"a signal taken out goes, the other keeps its own: {wc_group()}")
# Deleting the grouped section: the next one moves up and keeps its own signals, the group its requests.
wc_before = wc_group()
wc_set(wc_secs[1:])
wc_left = wc_behavior.get_section(1)
check(wc_behavior.sections_count == 1 and wc_left.group == "" and [f.value.name for f in wc_left.filters.values()] == ["signal-A"]
      and wc_group() == wc_before, f"deleting the section before it leaves a section its own signals: {wc_left.group!r} {wc_group()}")
send({"t": "set_cb", "u": wc_comb.unit_number, "cb": {"enabled": False}})
tick(1)
check([f.value.name for f in wc_left.filters.values()] == ["signal-A"], "a change without signals clears none")
# Joining a group: the first command may still have the section's old signals (clients before 0.3.4), the next has none.
wc_set([{"g": "Mall", "on": 1, "m": 1, "s": [["virtual", "signal-A", 3]]}])
wc_set([{"g": "Mall", "on": 0, "m": 4}])
check(wc_group() == wc_before and wc_left.group == "Mall" and wc_left.multiplier == 4 and wc_left.active is False,
      f"a section that joins a group, and what is set next, leave the group's requests alone: {wc_group()}")
# Leaving it: the section keeps the signals as its own.
wc_set([{"g": "", "on": 1, "m": 1, "s": [["item", "copper-plate", 15, "uncommon"]]}])
check(wc_left.group == "" and wc_left.filters[1].value.name == "copper-plate" and wc_left.filters[1].max == 20, "a section that leaves its group keeps the signals")
wc_set([{"g": "", "on": 1, "m": 1, "s": [["item", "copper-plate", 99, "uncommon"]]}])
check(wc_left.filters[1].min == 99 and wc_group() == wc_before, f"and changes them alone from then on: {wc_group()}")
send({"t": "close"})

# One item twice in a group, and two sections of one combinator in it.
wc_two = spawn("constant-combinator", wc_x + 2, wc_y + 4, force="player")
wc_two.get_control_behavior().get_section(1).group = "Twice"
wc_two.get_control_behavior().add_section("Twice")
wc_secs = wc_open(wc_two).get("cb", {}).get("sections", [])
check(len(wc_secs) == 2 and wc_secs[0]["s"] == wc_secs[1]["s"] and len(wc_secs[0]["s"]) == 3, f"both sections show the group: {wc_secs}")
wc_secs[0]["s"][0][2] = 70
wc_set(wc_secs, entity=wc_two)
check([f[3] for f in wc_group("Twice")] == [70, 0, 0], f"a count changed in the first section isn't put back by the second: {wc_group('Twice')}")
wc_secs[0]["s"] = [list(x) for x in wc_secs[0]["s"]]
wc_secs[1]["s"] = [list(x) for x in wc_secs[0]["s"]]
wc_secs[1]["s"][0][2] = 90
wc_set(wc_secs, entity=wc_two)
check([f[3] for f in wc_group("Twice")] == [90, 0, 0], f"nor one in the second by the first: {wc_group('Twice')}")
for wc_sec in wc_secs:
    wc_sec["s"] = wc_secs[1]["s"][1:]
wc_set(wc_secs, entity=wc_two)
check(wc_group("Twice") == [("iron-plate", "rare", "≥", 0, 200, None, None, None), ("wood", None, None, 0, 0, None, None, None)],
      f"of one item asked for twice, the one left keeps its range and maximum: {wc_group('Twice')}")
for wc_sec in wc_secs:
    wc_sec["s"][1][2] = 5
wc_set(wc_secs, entity=wc_two)
check(wc_group("Twice")[1] == ("wood", "normal", "=", 5, 5, None, None, None), f"any quality with a count becomes the normal one: {wc_group('Twice')}")
send({"t": "close"})

# --- a manual train's schedule: a station removed or dragged leaves it manual, heading for its stop -------------
wc_train_e = spawn("locomotive", wc_x + 6, wc_y + 2, force="player")
wc_open(wc_train_e)
wc_sched = wc_train_e.train.get_schedule()
wc_wait = [{"type": "time", "compare_type": "or", "ticks": 600}]
wc_stop = {n: {"station": n, "wait_conditions": wc_wait} for n in "ABCD"}


def wc_edit(before, current, manual, after, go=None):
    """The schedule `after` in place of `before` while the train heads for record `current`; -> (its stop now, manual)."""
    send({"t": "set_schedule", "u": wc_train_e.unit_number, "records": [wc_stop[n] for n in before]})
    tick(1)
    wc_sched.go_to_station(current)
    wc_train_e.train.manual_mode = manual
    send({"t": "set_schedule", "u": wc_train_e.unit_number, "records": [wc_stop[n] for n in after]})
    if go:
        send({"t": "train_go", "u": wc_train_e.unit_number, "i": go, "keep": 1})
    tick(1)
    return after[wc_sched.current - 1], wc_train_e.train.manual_mode


for wc_manual in (True, False):
    check(wc_edit("ABCD", 3, wc_manual, "BCD", 2) == ("C", wc_manual), f"removing a station before the current one: still C, manual {wc_manual}: {wc_sched.current}")
    check(wc_edit("ABCD", 3, wc_manual, "ABDC", 4) == ("C", wc_manual), f"dragging the current one: still C, manual {wc_manual}: {wc_sched.current}")
    check(wc_edit("ABCD", 3, wc_manual, "BCDA") == ("C", wc_manual), f"dragging another past it, from any client: still C, manual {wc_manual}: {wc_sched.current}")
    check(wc_edit("ABCD", 3, wc_manual, "ABD") == ("D", wc_manual), f"removing the current one: the next, manual {wc_manual}: {wc_sched.current}")
    check(wc_edit("AAB", 2, wc_manual, "AB", 1) == ("A", wc_manual), f"removing one of two equal stops: still A, manual {wc_manual}: {wc_sched.current}")
    check(wc_edit("AAB", 2, wc_manual, "AA") == ("A", wc_manual) and wc_sched.current == 2, f"removing the one after them: still the second A: {wc_sched.current}")
    check(wc_edit("ABCD", 4, wc_manual, "ABC") == ("A", wc_manual), f"removing the last one while it is the current: the first, manual {wc_manual}: {wc_sched.current}")
send({"t": "train_mode", "u": wc_train_e.unit_number, "auto": 0})
send({"t": "train_go", "u": wc_train_e.unit_number, "i": 2})
tick(1)
check(wc_sched.current == 2 and wc_train_e.train.manual_mode is False, "the player's own Go still starts a manual train")
# An interrupt of the force's added, then another changed before the client is shown its contents: the client takes it
# out and adds it again, so that it comes as the force has it both times.
wc_other = spawn("locomotive", wc_x + 6, wc_y + 8, force="player")
wc_int = lambda name, conds=(): {"name": name, "conditions": list(conds), "targets": [], "inside_interrupt": False}
wc_other.train.get_schedule().set_interrupts(lua.table_from([wc_int("Depot", [{"type": "empty", "compare_type": "and"}])], recursive=True))
for wc_list in ([wc_int("Refuel"), wc_int("Depot")], [wc_int("Refuel", wc_wait)], [wc_int("Refuel", wc_wait), wc_int("Depot")]):
    send({"t": "set_interrupts", "u": wc_train_e.unit_number, "interrupts": wc_list})
tick(1)
wc_ints = [{i.name: len(i.conditions) for i in e.train.get_schedule().get_interrupts().values()} for e in (wc_train_e, wc_other)]
check(wc_ints == [{"Refuel": 1, "Depot": 1}, {"Depot": 1}], f"an interrupt added before another is changed is emptied for no train: {wc_ints}")
send({"t": "close"})
take()

# A platform's hub: the same command leaves a paused platform paused.
fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(2)
F.commands["f3d-platform"](lua.table_from({"name": "f3d-platform", "parameter": "new"}))
wc_p = g.game.forces.player.platforms[1]
F.commands["f3d-platform"](lua.table_from({"name": "f3d-platform", "parameter": "board 1"}))
tick(2)
send(open_cmd(wc_p.hub))
tick(2)
wc_wait = lambda n: [{"type": "time", "compare_type": "and", "ticks": n * 60}]
wc_recs = [{"station": "nauvis", "wait_conditions": wc_wait(1)}, {"station": "vulcanus", "wait_conditions": wc_wait(2)},
           {"station": "nauvis", "wait_conditions": wc_wait(3)}]
for wc_paused in (True, False):
    send({"t": "set_schedule", "u": wc_p.hub.unit_number, "records": wc_recs})
    tick(1)
    wc_p.get_schedule().go_to_station(2)
    wc_p.paused = wc_paused
    send({"t": "set_schedule", "u": wc_p.hub.unit_number, "records": wc_recs[1:]})
    send({"t": "train_go", "u": wc_p.hub.unit_number, "i": 2, "keep": 1})  # (as from a window that is behind)
    tick(1)
    check(wc_p.get_schedule().current == 1 and wc_p.paused is wc_paused,
          f"a platform keeps its stop when one before it is removed, paused {wc_paused}: {wc_p.get_schedule().current} {wc_p.paused}")
wc_p.paused = True
send({"t": "train_go", "u": wc_p.hub.unit_number, "i": 2})
tick(1)
check(wc_p.get_schedule().current == 2 and wc_p.paused is False, "the player's own Go starts it")
take()

# --- an inserter's filters: the client sends every slot's item; only the changed slot is written ----------------
fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
wc_me = g.storage.f3d.puppet
wc_ins = spawn("fast-inserter", wc_me.position.x + 2, wc_me.position.y + 1, force="player")
wc_ins.set_filter(1, lua.table_from({"name": "iron-plate", "quality": "rare", "comparator": "≥"}))
wc_ins.set_filter(2, lua.table_from({"name": "coal", "quality": "uncommon"}))
wc_ins.set_filter(4, lua.table_from({"quality": "epic"}))
send(open_cmd(wc_ins))
tick(2)
send({"t": "set_inserter", "u": wc_ins.unit_number, "f": ["iron-plate", "copper-plate", "coal", "", ""]})
tick(1)


def wc_filters():
    return [(f.name, f.quality, f.comparator) if f else None for f in (wc_ins.get_filter(i) for i in range(1, 5))]


check(wc_filters() == [("iron-plate", "rare", "≥"), ("copper-plate", "normal", "="), ("coal", "normal", "="), (None, "epic", "=")],
      f"changing one filter keeps the others' quality: {wc_filters()}")
send({"t": "set_inserter", "u": wc_ins.unit_number, "f": ["", "copper-plate", "coal", "", ""]})
tick(1)
check(wc_filters()[0] is None and wc_filters()[3] == (None, "epic", "="), f"a cleared one is cleared: {wc_filters()}")

# A train stop's signals keep their quality: the client sends a condition back whole when its number is changed.
wc_st = spawn("train-stop", wc_me.position.x + 4, wc_me.position.y + 2, force="player", backer_name="Q")
wc_st.get_or_create_control_behavior().circuit_condition = lua.table_from({"comparator": ">", "constant": 5,
    "first_signal": {"type": "item", "name": "iron-plate", "quality": "rare"}}, recursive=True)
send(open_cmd(wc_st))
tick(2)
wc_cond = (guis(take(), wc_st) or [{}])[-1].get("stop", {}).get("cb", {}).get("cond", {})
check(wc_cond.get("first_signal") == {"type": "item", "name": "iron-plate", "quality": "rare"}, f"a stop's condition shows its signal's quality: {wc_cond}")
send({"t": "set_stop", "u": wc_st.unit_number, "cb": {"cond": dict(wc_cond, constant=9)}})
tick(1)
wc_cond = wc_st.get_control_behavior().circuit_condition
check(wc_cond.constant == 9 and wc_cond.first_signal.quality == "rare", "and keeps it when the number is changed")
send({"t": "close"})
take()
