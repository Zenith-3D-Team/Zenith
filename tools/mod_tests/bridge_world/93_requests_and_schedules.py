# Bridge test slice 93_requests_and_schedules.py
# A change to a platform's schedule or to a logistic section changes only what the player changed: the platform goes on
# to where it was going, temporary stops stay temporary, "Unload" stays off, a section's other requests stay as they are,
# the ones past what is shown too, and a dead character's requests come back with it.


def rq_lua(value):
    return lua.table_from(value, recursive=True)


def rq_platform():
    """A new world with the character aboard platform 1, its hub's window open: (platform, hub)."""
    fresh_world()
    send({"t": "hello", "v": 1, "sid": "rq", "w": 1})
    tick(2)
    F.commands["f3d-platform"](rq_lua({"name": "f3d-platform", "parameter": "new"}))
    plat = g.game.forces.player.platforms[1]
    F.commands["f3d-platform"](rq_lua({"name": "f3d-platform", "parameter": "board 1"}))
    tick(2)
    send(open_cmd(plat.hub))
    tick(2)
    take()
    return plat, plat.hub


def rq_hub(hub):
    """The hub's window as the client shows it after its last change."""
    send({"t": "hello", "v": 1, "sid": "rq", "w": 1})  # (the client is still there)
    send({"t": "close"})
    send(open_cmd(hub))  # (opened again: sent even when it is as it was)
    tick(31)
    out = guis(take(), hub)
    return out[-1]["hub"] if out else {}


def rq_wait(secs):
    return [{"type": "time", "compare_type": "and", "ticks": secs * 60}]


# --- a platform's schedule: it goes on to where it was going ---------------------------------------
RQ_STOPS = [{"station": "nauvis", "wait_conditions": rq_wait(1)}, {"station": "vulcanus", "wait_conditions": rq_wait(2)},
            {"station": "nauvis", "wait_conditions": rq_wait(3)}]


def rq_heading(plat):
    """What the current stop waits for, in seconds: which one of RQ_STOPS it is."""
    s = plat.get_schedule()
    recs = to_py(s.get_records())
    return recs[int(s.current) - 1]["wait_conditions"][0]["ticks"] // 60 if recs else None


def rq_edited(current, change, paused=False):
    """The platform is on its way to stop `current`; the client sends the list it shows with one thing changed."""
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": RQ_STOPS})
    tick(1)
    rq_p.get_schedule().go_to_station(current)
    rq_p.paused = paused
    shown = rq_hub(rq_h)["sched"]["records"]
    change(shown)
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": shown})
    tick(1)
    return rq_p.get_schedule()


rq_p, rq_h = rq_platform()
rq_p.paused = False


def rq_unload_off(records):
    records[1]["allows_unloading"] = False


rq_s = rq_edited(2, rq_unload_off)
check(rq_s.current == 2 and rq_s.get_records()[2].allows_unloading is False and not rq_p.paused,
      f"schedule: Unload unticked at the stop the platform is at: it stays there: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r[1].update(wait_conditions=rq_wait(9)))
check(rq_s.current == 2 and rq_heading(rq_p) == 9, f"schedule: a condition changed at the current stop: {rq_s.current}")
rq_s = rq_edited(3, lambda r: r.append({"station": "vulcanus", "wait_conditions": rq_wait(4)}))
check(rq_s.current == 3 and rq_heading(rq_p) == 3, f"schedule: a stop added at the end: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r.pop(0))
check(rq_s.current == 1 and rq_heading(rq_p) == 2, f"schedule: an earlier stop removed: still the same stop: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r.append(r.pop(0)))
check(rq_s.current == 1 and rq_heading(rq_p) == 2, f"schedule: an earlier stop dragged past it: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r.insert(0, r.pop(1)))
check(rq_s.current == 1 and rq_heading(rq_p) == 2, f"schedule: the current stop dragged: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r.pop(1))
check(rq_s.current == 2 and rq_heading(rq_p) == 3, f"schedule: the current stop removed: on to the next: {rq_s.current}")
rq_s = rq_edited(3, lambda r: r.pop(2))
check(rq_s.current == 1 and rq_heading(rq_p) == 1, f"schedule: the last one removed while it is the current one: the first: {rq_s.current}")
rq_s = rq_edited(2, lambda r: r[0].update(station="vulcanus"), paused=True)
check(rq_s.current == 2 and rq_p.paused, f"schedule: a paused platform stays paused: {rq_s.current} {rq_p.paused}")
rq_s = rq_edited(3, lambda r: r.insert(0, r.pop(1)))
check(rq_s.current == 3 and rq_heading(rq_p) == 3, f"schedule: another stop dragged: {rq_s.current}")

# The same stop twice in a route, with the same conditions: still the same one of the two.
RQ_A, RQ_B, RQ_C = ({"station": s, "wait_conditions": rq_wait(n)} for s, n in (("nauvis", 1), ("vulcanus", 2), ("vulcanus", 3)))


def rq_route(old, current, new):
    """The platform goes to stop `current` of `old`; the client sends `new`: the stop it goes to then."""
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": old})
    tick(1)
    rq_p.get_schedule().go_to_station(current)
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": new})
    tick(1)
    return rq_p.get_schedule().current


rq_to = rq_route([RQ_A, RQ_B, RQ_A, RQ_C], 3, [RQ_C, RQ_A, RQ_B, RQ_A])
check(rq_to == 4, f"schedule: the last stop dragged to the front, at the second of two equal stops: still that one: {rq_to}")
rq_to = rq_route([RQ_A, RQ_B, RQ_A, RQ_C], 1, [RQ_C, RQ_A, RQ_B, RQ_A])
check(rq_to == 2, f"schedule: the same at the first of them: {rq_to}")
rq_to = rq_route([RQ_A, RQ_A, RQ_B], 2, [RQ_A, RQ_B])
check(rq_to == 1, f"schedule: one of two equal stops next to each other removed: the one left: {rq_to}")

# The client sends train_go after it, for a bridge that keeps only the number: with `keep` that changes nothing, also
# when the platform went on since the window was drawn.
for rq_paused, rq_live in ((True, 2), (False, 2), (False, 3), (True, 3)):
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": RQ_STOPS})
    tick(1)
    rq_p.get_schedule().go_to_station(2)  # (what the window shows)
    rq_shown = rq_hub(rq_h)["sched"]["records"]
    rq_p.get_schedule().go_to_station(rq_live)
    rq_p.paused = rq_paused
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": rq_shown[1:]})
    send({"t": "train_go", "u": rq_h.unit_number, "i": 1, "keep": 1})
    tick(1)
    check(rq_heading(rq_p) == rq_live and rq_p.paused == rq_paused,
          f"schedule: an earlier stop removed and train_go keep, going to stop {rq_live}, paused {rq_paused}: {rq_heading(rq_p)} {rq_p.paused}")
send({"t": "train_go", "u": rq_h.unit_number, "i": 2})
tick(1)
check(rq_p.get_schedule().current == 2 and not rq_p.paused, "schedule: the Go button still sends it there and starts it")

# A temporary stop that came or went since the window was drawn is the game's, whatever else the player changes.
RQ_T = {"station": "vulcanus", "wait_conditions": rq_wait(7), "temporary": True, "created_by_interrupt": True}
RQ_A2 = {**RQ_A, "wait_conditions": rq_wait(4)}


def rq_since(live, current, sent):
    """The schedule is `live` by now; the client sends `sent`: what every stop waits for, and which is the current one."""
    rq_p.get_schedule().set_records(rq_lua(live))
    rq_p.get_schedule().go_to_station(current)
    send({"t": "set_schedule", "u": rq_h.unit_number, "records": sent})
    tick(1)
    s = rq_p.get_schedule()
    return [r["wait_conditions"][0]["ticks"] // 60 for r in to_py(s.get_records())], s.current


for rq_what, rq_args, rq_want in (
        ("over since, a condition changed", ([RQ_A, RQ_B], 2, [RQ_A2, RQ_T, RQ_B]), ([4, 2], 2)),
        ("over since, the stop after it removed", ([RQ_A, RQ_B], 1, [RQ_A, RQ_T]), ([1], 1)),
        ("over since, the stop before it removed", ([RQ_A, RQ_B], 2, [RQ_T, RQ_B]), ([2], 1)),
        ("new since, a condition changed", ([RQ_A, RQ_T, RQ_B], 2, [RQ_A2, RQ_B]), ([4, 7, 2], 2)),
        ("new since, the stop before it removed", ([RQ_A, RQ_T, RQ_B], 2, [RQ_B]), ([7, 2], 1)),
        ("new since, a stop added", ([RQ_A, RQ_T, RQ_B], 2, [RQ_A, RQ_B, RQ_C]), ([1, 7, 2, 3], 2)),
        ("new since, stops dragged", ([RQ_A, RQ_T, RQ_B], 2, [RQ_B, RQ_A]), ([2, 1, 7], 3)),
        ("shown, a condition changed", ([RQ_A, RQ_T, RQ_B], 2, [RQ_A2, RQ_T, RQ_B]), ([4, 7, 2], 2)),
        ("shown, its own condition changed", ([RQ_A, RQ_T, RQ_B], 2, [RQ_A, {**RQ_T, "wait_conditions": rq_wait(9)}, RQ_B]), ([1, 9, 2], 2)),
        ("shown, removed by the player", ([RQ_A, RQ_T, RQ_B], 2, [RQ_A, RQ_B]), ([1, 2], 2))):
    rq_got = rq_since(*rq_args)
    check(rq_got == rq_want, f"schedule: an interrupt's stop {rq_what}: {rq_got}, not {rq_want}")

rq_s = rq_edited(2, lambda r: r.clear())
check(len(to_py(rq_s.get_records())) == 0, "schedule: the last stop removed: an empty schedule")

# --- an interrupt's temporary stops stay temporary, and Unload stays off at an interrupt's target ---
rq_p.get_schedule().set_records(rq_lua([
    {"station": "nauvis", "wait_conditions": rq_wait(1)},
    {"station": "vulcanus", "wait_conditions": rq_wait(2), "temporary": True, "created_by_interrupt": True}]))
rq_p.get_schedule().go_to_station(2)
rq_ints = [{"name": "Fuel", "conditions": rq_wait(5), "targets": [
    {"station": "vulcanus", "wait_conditions": rq_wait(6), "allows_unloading": False}], "inside_interrupt": False},
    {"name": "Ammo", "conditions": rq_wait(7), "targets": [{"station": "nauvis", "wait_conditions": []}], "inside_interrupt": False}]
rq_p.get_schedule().set_interrupts(rq_lua(rq_ints))
# (interrupts are the force's: another platform has the first one too)
F.commands["f3d-platform"](rq_lua({"name": "f3d-platform", "parameter": "new"}))
rq_other = g.game.forces.player.platforms[2]
rq_other.get_schedule().set_interrupts(rq_lua(rq_ints[:1]))
rq_shown = rq_hub(rq_h)["sched"]
rq_shown["records"][0]["wait_conditions"] = rq_wait(8)
rq_shown["interrupts"][1]["conditions"] = rq_wait(9)
send({"t": "set_schedule", "u": rq_h.unit_number, "records": rq_shown["records"]})
send({"t": "set_interrupts", "u": rq_h.unit_number, "interrupts": rq_shown["interrupts"]})
tick(1)
rq_recs = to_py(rq_p.get_schedule().get_records())
check([(r["temporary"], r["created_by_interrupt"]) for r in rq_recs] == [(False, False), (True, True)]
      and rq_recs[0]["wait_conditions"] == rq_wait(8) and rq_p.get_schedule().current == 2,
      f"schedule: an interrupt's stop stays temporary when another stop is changed: {rq_recs}")
rq_now = [to_py(p.get_schedule().get_interrupts()) for p in (rq_p, rq_other)]
check(rq_now[0][1]["conditions"] == rq_wait(9) and [i[0]["targets"][0].get("allows_unloading") for i in rq_now] == [False, False],
      f"interrupts: Unload stays off at another interrupt's target, on every platform that has it: {rq_now}")

# --- a section's requests: one changed changes that one ---------------------------------------------
RQ_BIG = 130


def rq_filter(item, low=1, quality="normal", **more):
    value = {"type": "item", "name": item, "comparator": "=", "quality": quality} if quality else {"type": "item", "name": item}
    return {"value": value, "min": low, **more}


def rq_requests(sec):
    """{item: (min, max)} of a section as the game holds it."""
    return {f.value.name: (f.min, f.max) for f in sec.filters.values()}


def rq_character():
    """A new world where the character has its logistics: (character, requester point)."""
    fresh_world()
    g.game.forces.player.character_logistic_requests = True
    send({"t": "hello", "v": 1, "sid": "rq", "w": 1})
    tick(2)
    take()
    c = g.storage.f3d.puppet
    return c, c.get_requester_point()


def rq_clog(cmd):
    send({"t": "set_section", "u": 0, **cmd})
    tick(1)
    msgs = take()
    out = of_type(msgs, "clog")
    return (out[-1]["sec"] if out else None), texts(msgs)


rq_c, rq_point = rq_character()
rq_items = [f"rq-item-{k:03d}" for k in range(RQ_BIG)]  # (the harness has fewer)
for rq_name in rq_items:
    g.prototypes.item[rq_name] = rq_lua({"name": rq_name})
rq_sec = rq_point.add_section("Main")
rq_all = [rq_filter(n, k + 1) for k, n in enumerate(rq_items)]
rq_all[3] = rq_filter(rq_items[3], 0, quality=None, max=0)
rq_all[4]["request_from"] = "all"
rq_sec.filters = rq_lua(rq_all)
rq_twin = rq_point.add_section("Main")  # (the same group, as a chest's or a spidertron's)
rq_before = rq_requests(rq_sec)
rq_seen, _ = rq_clog({"i": 2, "on": 0})
check(rq_seen and rq_seen[0]["n"] == RQ_BIG and len(rq_seen[0]["f"]) == RQ_BIG, f"clog.sec: every request of a section of {RQ_BIG}, and how many: {rq_seen and (rq_seen[0]['n'], len(rq_seen[0]['f']))}")
rq_shown = rq_seen[0]["f"]
_, rq_said = rq_clog({"i": 1, "was": rq_shown[0], "now": [rq_items[0], "normal", 77, 90, "", -1]})
check(rq_requests(rq_sec) == {**rq_before, rq_items[0]: (77, 90)} and rq_requests(rq_twin) == rq_requests(rq_sec) and not rq_said,
      f"set_section was/now: one amount changed, {len(rq_requests(rq_sec))} of {RQ_BIG} requests left in the group: {rq_said}")
rq_f = {f.value.name: f for f in rq_sec.filters.values()}
check(rq_f[rq_items[3]].value.quality is None and rq_f[rq_items[4]].request_from == "all",
      "set_section was/now: a request for any quality and one from other platforms stay as they are")
_, rq_said = rq_clog({"i": 1, "was": rq_shown[4], "now": [rq_items[4], "normal", 8, -1, "", -1]})
rq_f = {f.value.name: f for f in rq_sec.filters.values()}
check(rq_f[rq_items[4]].min == 8 and rq_f[rq_items[4]].request_from == "all", "set_section was/now: what the window doesn't show of the changed one stays too")
rq_clog({"i": 1, "was": rq_shown[3]})
check(rq_items[3] not in rq_requests(rq_sec) and len(rq_requests(rq_sec)) == RQ_BIG - 1, "set_section was: the one request is taken away")
_, rq_said = rq_clog({"i": 1, "was": rq_shown[3], "now": [rq_items[3], "normal", 5, -1, "", -1]})
check(rq_said == ["That request isn't in the section any more"] and rq_items[3] not in rq_requests(rq_sec), f"set_section was/now: gone meanwhile: said, nothing changed: {rq_said}")
_, rq_said = rq_clog({"i": 1, "now": [rq_items[9], "normal", 5, -1, "", -1]})
check(rq_said == ["That is requested in this section already"] and rq_requests(rq_sec)[rq_items[9]] == (10, None), f"set_section now: requested already: {rq_said}")
_, rq_said = rq_clog({"i": 1, "now": [rq_items[3], "normal", 6, -1, "", -1]})
check(rq_requests(rq_sec)[rq_items[3]] == (6, None) and len(rq_requests(rq_sec)) == RQ_BIG and not rq_said, f"set_section now: a new one beside the others: {rq_said}")

# More than one message shows: counted, and kept by either way of changing a section.
rq_kinds = ["normal", "uncommon", "rare", "epic", "legendary"]
rq_kinds = [q for q in rq_kinds if q in {str(n) for n in g.prototypes.quality}]
rq_many = [rq_filter(n, 1, quality=q) for q in rq_kinds for n in rq_items][:500]
rq_sec.filters = rq_lua(rq_many)
rq_seen, _ = rq_clog({"i": 2, "on": 0})
check(rq_seen[0]["n"] == len(rq_many) and len(rq_seen[0]["f"]) == min(400, len(rq_many)) and len(rq_seen[1]["f"]) == min(100, len(rq_many)),
      f"clog.sec: a section of {len(rq_many)} shows its first ones and counts all: {rq_seen[0]['n']} {[len(x['f']) for x in rq_seen]}")
# A client from before 0.3.4: it sends the list it shows, with one changed; the second section shows 100.
rq_old = [list(f) for f in rq_seen[1]["f"]]
rq_old[0][2] = 33
rq_old.pop(1)
rq_clog({"i": 2, "f": rq_old})
rq_now = list(rq_sec.filters.values())
check(len(rq_now) == len(rq_many) - 1 and rq_now[0].min == 33 and rq_now[1].value.name == rq_items[2],
      f"set_section f: an older client's list changes what it showed, the rest stays: {len(rq_now)} of {len(rq_many)}")

# A group shared with a combinator holds signals and fluids too: not shown as items, counted, and kept as they are by
# either way of changing a section. One is named as an item is.
def rq_all_of(sec):
    return [(f.value.type, f.value.name, f.value.quality, f.min, f.max) for f in sec.filters.values()]


def rq_others(sec):
    return [f for f in rq_all_of(sec) if f[0] != "item"]


rq_signals = [{"value": {"type": kind, "name": name, "quality": "normal", "comparator": "="}, "min": low}
              for kind, name, low in (("recipe", "coal", 3), ("virtual", "signal-A", -20), ("fluid", "water", 5000))]
rq_mixed = [rq_signals[0], rq_filter("coal", 10), rq_signals[1], rq_filter("wood", 20), rq_signals[2]]
rq_sec.filters = rq_lua(rq_mixed)
rq_kept = rq_others(rq_sec)
rq_seen, _ = rq_clog({"i": 2, "on": 0})
check(len(rq_kept) == 3 and [f[0] for f in rq_seen[0]["f"]] == ["coal", "wood"] and rq_seen[0]["n"] == 5,
      f"clog.sec: a shared group's signals and fluids aren't shown as items, but counted: {rq_seen[0]}")
rq_shown = rq_seen[0]["f"]
_, rq_said = rq_clog({"i": 1, "was": rq_shown[0], "now": ["coal", "normal", 11, -1, "", -1]})
check(rq_all_of(rq_sec) == [rq_kept[0], ("item", "coal", "normal", 11, None), rq_kept[1], ("item", "wood", "normal", 20, None), rq_kept[2]] and not rq_said,
      f"set_section was/now: a request changed, the group's signals and fluids stay: {rq_all_of(rq_sec)} {rq_said}")
_, rq_said = rq_clog({"i": 1, "was": rq_shown[1]})
check(rq_others(rq_sec) == rq_kept and list(rq_requests(rq_sec)) == ["coal", "signal-A", "water"] and not rq_said,
      f"set_section was: a request taken away, they stay: {rq_all_of(rq_sec)} {rq_said}")
rq_clog({"i": 1, "was": ["coal", "normal", 11, -1, "", -1]})
_, rq_said = rq_clog({"i": 1, "was": ["coal", "normal", 3, -1, "", -1]})
check(rq_all_of(rq_sec) == rq_kept and rq_said == ["That request isn't in the section any more"],
      f"set_section was: a signal isn't taken for the item of its name: {rq_all_of(rq_sec)} {rq_said}")
_, rq_said = rq_clog({"i": 1, "now": ["coal", "normal", 7, -1, "", -1]})
check(rq_all_of(rq_sec) == [*rq_kept, ("item", "coal", "normal", 7, None)] and not rq_said,
      f"set_section now: nor is one added: {rq_all_of(rq_sec)} {rq_said}")
rq_sec.filters = rq_lua(rq_mixed)
_, rq_said = rq_clog({"i": 1, "f": [["coal", "normal", 12, -1, "", -1]]})
check(rq_others(rq_sec) == rq_kept and [f for f in rq_all_of(rq_sec) if f[0] == "item"] == [("item", "coal", "normal", 12, None)] and not rq_said,
      f"set_section f: an older client's list leaves a group's signals and fluids: {rq_all_of(rq_sec)} {rq_said}")
rq_clog({"i": 1, "f": []})
check(rq_all_of(rq_sec) == rq_kept, f"set_section f: an empty one too: {rq_all_of(rq_sec)}")

# A section filled to the game's limit, with long names and qualities: its message still fits in a datagram.
rq_long = [f"rq-an-item-of-a-mod-{k:03d}" for k in range(200)]
for rq_name in rq_long:
    g.prototypes.item[rq_name] = rq_lua({"name": rq_name})
rq_sec.filters = rq_lua([rq_filter(n, 1000, quality=q) for q in rq_kinds for n in rq_long])
send({"t": "set_section", "u": 0, "i": 2, "on": 0})
tick(1)
rq_msg = (of_type(take(), "clog") or [{}])[-1]
rq_size = len(json.dumps(rq_msg, separators=(",", ":")))
check(len(rq_msg.get("l", [])) == 200 * len(rq_kinds) == 1000 and rq_msg["sec"][0]["n"] == 1000 and len(rq_msg["sec"][0]["f"]) >= 100 and rq_size < 62000,
      f"clog: a section of 1000 requests is sent, in {rq_size} bytes, {len(rq_msg.get('sec', [{'f': []}])[0]['f'])} of them shown")


# --- a death: the requests are the player's, not the body's ----------------------------------------
def rq_wanted(point):
    """What a character requests, as plain values."""
    return {"on": point.enabled, "trash": point.trash_not_requested,
            "sec": [(s.group, s.active, s.multiplier,
                     [(f.value.name, f.value.quality, f.min, f.max, f.request_from) for f in s.filters.values()])
                    for s in point.sections.values()]}


def rq_ask(point):
    """Requests in a group and out of one, both switches changed from a new character's."""
    a = point.add_section("Mall")
    a.filters = rq_lua([rq_filter("iron-plate", 100, max=200), rq_filter("coal", 0, quality=None, max=0)])
    b = point.add_section()
    b.filters = rq_lua([{**rq_filter("copper-plate", 50), "request_from": "all"}])
    b.multiplier = 2
    b.active = False
    point.trash_not_requested = True


def rq_kill():
    dead = g.storage.f3d.puppet
    F["raise"]("on_entity_died", lua.table_from({"entity": dead}))
    dead.destroy()
    return dead


def rq_die(meanwhile=None):
    """The bridge's character dies and comes back after its respawn time."""
    dead = rq_kill()
    if meanwhile:
        meanwhile()
    for _ in range(8):
        tick(100)
        send({"t": "hello", "v": 1, "sid": "rq", "w": 1})
    tick(2)
    take()
    now = g.storage.f3d.puppet
    check(now is not None and now.valid and now != dead, "(the character came back after its death)")
    return now


rq_c, rq_point = rq_character()
rq_ask(rq_point)
rq_before = rq_wanted(rq_point)
rq_c = rq_die()
check(rq_wanted(rq_c.get_requester_point()) == rq_before,
      f"a death: the bridge's own character still requests what it did, its switches too: {rq_wanted(rq_c.get_requester_point())}")
check(g.storage.f3d.dead_requests is None, "and nothing of it stays in the save")
rq_twin = rq_c.get_requester_point().add_section("Mall")
rq_die()
rq_twin.filters = rq_lua([rq_filter("iron-gear-wheel", 7)])
check([f.value.name for f in g.storage.f3d.puppet.get_requester_point().sections[1].filters.values()] == ["iron-gear-wheel"],
      "a second death: its sections are still in their group")

# A section taken out of a group shared with a combinator keeps the signals and fluids, over a death too; what a removed
# mod had is left out alone.
def rq_other(kind, name, low):
    return {"value": {"type": kind, "name": name, "quality": "normal", "comparator": "="}, "min": low}


rq_c, rq_point = rq_character()
rq_point.add_section().filters = rq_lua([rq_other("virtual", "signal-skull", -20), rq_filter("coal", 10), rq_other("fluid", "water", 5000),
                                         rq_other("virtual", "rq-gone", 1), rq_other("fluid", "rq-gone", 1), rq_other("fluid", "coal", 1)])
rq_c = rq_die()
rq_now = rq_all_of(rq_c.get_requester_point().sections[1])
check(rq_now == [("virtual", "signal-skull", "normal", -20, None), ("item", "coal", "normal", 10, None), ("fluid", "water", "normal", 5000, None)],
      f"a death: a section's signals and fluids come back with its requests, without what is gone from the game: {rq_now}")

# Standing in for a player who is away: what they changed since is kept, and goes back to them.
fresh_world()
g.game.forces.player.character_logistic_requests = True
rq_owner = F.make_offline_player(1, "owner", 20.5, 5.5)
rq_owner.get_requester_point().add_section().filters = rq_lua([rq_filter("wood", 5)])
send({"t": "hello", "v": 1, "sid": "rq", "w": 1})
tick(2)
F.commands["f3d-player"](rq_lua({"name": "f3d-player", "parameter": "owner"}))
tick(2)
rq_point = g.storage.f3d.puppet.get_requester_point()
check(g.storage.f3d.held_for == 1 and rq_requests(rq_point.sections[1]) == {"wood": (5, None)}, "(standing in for the owner, with their requests)")
rq_point.remove_section(1)
rq_ask(rq_point)
rq_before = rq_wanted(rq_point)
rq_c = rq_die()
check(rq_wanted(rq_c.get_requester_point()) == rq_before, f"a death standing in for a player: what they changed since is kept: {rq_wanted(rq_c.get_requester_point())}")

# The player has them back at once: Factorio alone may open the save, or they join without Zenith and change them.
rq_mine = rq_owner.get_requester_point()


def rq_change_mine():
    check(rq_wanted(rq_mine) == rq_before and g.storage.f3d.dead_requests is None,
          f"a death standing in for a player: they have their requests before the next one stands in: {rq_wanted(rq_mine)}")
    for i in range(int(rq_mine.sections_count), 0, -1):
        rq_mine.remove_section(i)
    rq_mine.add_section().filters = rq_lua([rq_filter("stone-brick", 9)])
    rq_mine.trash_not_requested = False


rq_c = rq_die(rq_change_mine)
rq_now = rq_wanted(rq_c.get_requester_point())
check([s[3] for s in rq_now["sec"]] == [[("stone-brick", "normal", 9, None, None)]] and not rq_now["trash"],
      f"a death standing in for a player: what they changed before the respawn wins: {rq_now}")

# The player is here without a character when their stand-in dies: theirs with the next character, before they change any.
for rq_leaves in (False, True):
    rq_point = g.storage.f3d.puppet.get_requester_point()
    rq_point.sections[1].filters = rq_lua([rq_filter("coal", 11 + rq_leaves)])
    rq_before = rq_wanted(rq_point)
    F.player_data[rq_owner].connected = True
    rq_kill()
    if rq_leaves:
        F.disconnect_player(rq_owner)
        rq_point = rq_mine
    else:
        rq_c = F.spawn("character", 3.5, 3.5, rq_lua({"force": "player"}))
        F.player_data[rq_owner].character = rq_c
        rq_c.player = rq_owner
        F["raise"]("on_player_respawned", lua.table_from({"player_index": 1}))
        rq_point = rq_c.get_requester_point()
    check(rq_wanted(rq_point) == rq_before and g.storage.f3d.dead_requests is None,
          f"a stand-in's death while its player is here without a character, leaving {rq_leaves}: {rq_wanted(rq_point)}")
    if not rq_leaves:  # (away again, with a stand-in as before)
        F.disconnect_player(rq_owner)
        g.storage.f3d.respawn = None
        tick(2)
        check(g.storage.f3d.held_for == 1 and g.storage.f3d.puppet.valid, "(standing in for them again)")


def rq_taken_over(asks, theirs=None):
    """The bridge's own character dies; a player with `theirs` takes over before it is back: (their point, what it was)."""
    _, point = rq_character()
    asks(point)
    rq_kill()
    _, c = F.create_player(1, "owner", 9.5, 9.5)
    point = c.get_requester_point()
    if theirs:
        theirs(point)
    before = rq_wanted(point)
    F.commands["f3d-player"](rq_lua({"name": "f3d-player", "parameter": "owner"}))
    tick(1)
    check(lua.eval("rawequal")(g.storage.f3d.puppet, c) and g.storage.f3d.dead_requests is None, "(the player took over)")
    return rq_wanted(point), before


def rq_theirs(point):
    a = point.add_section("Theirs")
    a.filters = rq_lua([rq_filter("stone-brick", 3)])
    b = point.add_section()
    b.filters = rq_lua([rq_filter("copper-plate", 4)])
    b.multiplier = 3


def rq_ask_more(point):
    rq_ask(point)
    point.sections[2].filters = rq_lua([rq_filter("copper-plate", 50), rq_filter("wood", 6)])


rq_now, rq_was = rq_taken_over(rq_ask_more, rq_theirs)
check(rq_now["sec"][:2] == rq_was["sec"] and (rq_now["on"], rq_now["trash"]) == (rq_was["on"], rq_was["trash"]),
      f"the bridge's own character died, a player with requests took over: theirs stay as they are: {rq_now}")
check([(s[0], s[1], s[2], [f[0] for f in s[3]]) for s in rq_now["sec"][2:]] == [("Mall", True, 1, ["iron-plate", "coal"]), ("", False, 2, ["wood"])],
      f"and what they don't request yet comes beside it: {rq_now['sec'][2:]}")
rq_now, rq_was = rq_taken_over(lambda point: None, rq_theirs)
check(rq_now == rq_was, f"it died without any requests: the player's stay: {rq_now}")
rq_now, rq_was = rq_taken_over(rq_ask, lambda point: point.add_section() and None)
check([s[0] for s in rq_now["sec"]] == ["Mall", ""] and rq_now["trash"], f"the player requests nothing: they get the dead character's: {rq_now}")


def rq_ask_water(point):
    g.prototypes.item["water"] = rq_lua({"name": "water"})  # (an item named as the fluid is)
    point.add_section().filters = rq_lua([rq_filter("water", 6), rq_filter("coal", 5)])


def rq_their_water(point):
    point.add_section().filters = rq_lua([rq_other("fluid", "water", 4), rq_filter("coal", 9)])


rq_now, rq_was = rq_taken_over(rq_ask_water, rq_their_water)
check([[(f[0], f[2]) for f in s[3]] for s in rq_now["sec"]] == [[("water", 4), ("coal", 9)], [("water", 6)]],
      f"a fluid the player has isn't taken for the item of its name: {rq_now['sec']}")

# A Factorio that takes no signals in a character's section still gets its requests back.
rq_strict = lua.eval("""function()
  local sec = setmetatable({}, { __newindex = function(t, k, v)
    for _, f in ipairs(k == "filters" and v or {}) do assert(f.value.type == "item", "only items") end
    rawset(t, k, v)
  end })
  return { force = { get_logistic_groups = function() return {} end },
    get_requester_point = function() return { sections_count = 0, add_section = function() return sec end } end }, sec
end""")
rq_to, rq_sec = rq_strict()
lua.eval('package.loaded["scripts.takeover"]').put_requests(rq_to, rq_lua({"enabled": True, "trash": False, "sections": [
    {"group": "", "active": True, "multiplier": 1, "filters": [rq_other("virtual", "signal-skull", 1), rq_filter("coal", 5)]}]}))
check(rq_sec.filters is not None and [f.value.name for f in rq_sec.filters.values()] == ["coal"], "put_requests: a section that takes no signals gets its requests")

# A group that goes with its last section is made again with its requests.
_, rq_point = rq_character()
rq_point.add_section("Alone").filters = rq_lua([rq_filter("coal", 5)])
F.drop_empty_groups = True
rq_takeover = lua.eval('package.loaded["scripts.takeover"]')
rq_takeover.put_requests(g.storage.f3d.puppet, rq_takeover.saved_requests(g.storage.f3d.puppet))
check(rq_requests(rq_point.sections[1]) == {"coal": (5, None)}, f"put_requests: a group's requests outlive its last section: {rq_wanted(rq_point)}")
