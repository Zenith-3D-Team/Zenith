# Bridge test slice 83_nests_seen.py
# `/f3d-perf nests_seen` (nests.lua, docs/decisions/NESTS-NOT-SEEN.md), one team: a nest or worm that biters build out
# of the force's sight is shown once the force sees or charts the ground. The character stands in the corner, in chunk
# -3, -3, and sees 5 x 5 chunks; NEST_C is out of its sight.
#   1. Out of sight: not in the 3D view, live or read afresh, nor on the map, in the far view or the hover panel.
#   2. What brings it: walking up, Factorio's charting, a radar, Factorio's own sight. Sent like something just built.
#   3. In sight it is told of at once, and the switch off: as before, and what was hidden comes.
#   4. Nests from before, other builds, nests destroyed, chunks and surfaces that go.
#   5. Two teams: each its own list, one with no client left too.
#   6. Storage the same with and without module-local caches; many chunks: few looks a tick.

fresh_world()

NEST_C, NEST_KIND = (1, 1), {"biter-spawner": "unit-spawner", "small-worm-turret": "turret"}
nest_hello = {"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, "lod": 1,
              **({"bin": protocol.WIRE_VERSION} if BINARY else {})}


def nest_world(teams=False, switch=None):
    team_world(teams=teams)
    if switch:
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"nests_seen {switch}"}))
    send(nest_hello)
    team_stand(-80.0, -80.0)
    take()


def nest(name="biter-spawner", c=NEST_C, at=(16.0, 16.0), event="on_biter_base_built", force="enemy"):
    e = spawn(name, *team_at(c, *at), force=force)
    team_event(event, entity=e)
    return e


def nest_run(n):
    """n ticks; what was sent."""
    out = []
    for _ in range(n):
        if int(g.game.tick) % 100 == 0:
            send(nest_hello)
        tick(1)
        out += take()
    return out


def nest_ask(msg, want, ok=lambda m: True):
    send(msg)
    for _ in range(30):
        for m in of_type(nest_run(1), want):
            if ok(m):
                return m
    return None


def told(msgs, e, x, y):
    """Which messages are about the nest: its unit number, or its place in a snapshot."""
    out = []
    for m in msgs:
        recs = m["e"] if m["t"] == "ents" else [m["e"]] if m["t"] in ("add", "upd") else []
        if any((r[2], r[3]) == (fixed(x), fixed(y)) for r in recs) or m.get("u") == e.unit_number:
            out.append(m["t"])
        elif m["t"] == "sp" and e.unit_number in m["l"][::2]:
            out.append("sp")
    return out


def nest_views(e, c=NEST_C):
    """In which of the views that are read afresh the nest is."""
    seen, p = [], (e.position.x, e.position.y)
    pid = int(g.package.loaded["scripts.registry"].entity_id(e.name))
    m = nest_ask({"t": "map", "cx1": c[0], "cy1": c[1], "cx2": c[0], "cy2": c[1], "res": 2}, "chart",
                 lambda m: (m["cx"], m["cy"]) == c)
    i = int((p[1] - c[1] * 32) // 2) * 16 + int((p[0] - c[0] * 32) // 2)
    if m["px"][i] != m["px"][-1]:  # (the last is bare ground)
        seen.append("map")
    for res in (2, 8):
        m = nest_ask({"t": "lod_sub", "si": 1, "act": "want", "res": res, "c": [list(c)]}, "lod",
                     lambda m: (m["cx"], m["cy"], m["res"]) == (*c, res))
        if pid in m["el"][::3]:
            seen.append(f"far {res}")
    if "hp" in nest_ask({"t": "hinfo", **target_of(e)}, "hinfo"):
        seen.append("hover")
    send({"t": "sub", "c": []})
    nest_run(2)
    send({"t": "sub", "c": [list(c)]})
    if "ents" in told(nest_run(8), e, *p):
        seen.append("3D")
    return seen


def nest_list(force="player"):
    b = (g.storage.f3d_nests or {})[force]
    return int(b.n) if b else None


ALL_VIEWS = ["map", "far 2", "far 8", "hover", "3D"]

# 1. Out of sight: nothing of it, from either event.
for name, event in (("biter-spawner", "on_biter_base_built"), ("small-worm-turret", "on_biter_base_built"),
                    ("biter-spawner", "script_raised_built")):
    nest_world()
    send({"t": "sub", "c": [list(NEST_C)]})
    nest_run(8)
    e = nest(name, event=event)
    check(e.type == NEST_KIND[name], f"{name} is a {e.type}")
    got = told(nest_run(150), e, e.position.x, e.position.y)
    check(not got, f"a {name} built out of sight ({event}) is not told of: {got}")
    check(nest_list() == 1, f"but noted: {nest_list()}")
    got = nest_views(e)
    check(not got, f"nor in anything read afresh: {got}")

    # 2. Walking up to it: sent once, like something just built; the region's count goes up for the far view.
    counts = g.storage.f3d.lod_revs[1] if g.storage.f3d.lod_revs else None
    before = int((counts and counts["0,0"]) or 0)
    team_stand(-16.0, -16.0)  # (chunk -1, -1: NEST_C is in the last column of what is seen from there)
    got = told(nest_run(20), e, e.position.x, e.position.y)
    check([t for t in got if t != "sp"] == ["add"], f"walked up to, the {name} is sent: {got}")
    check(int(g.storage.f3d.lod_revs[1]["0,0"]) > before, "the far view's count for the region goes up")
    check(nest_list() == 0, "and it is off the list")
    check(nest_views(e) == ALL_VIEWS, f"it is in every view now: {nest_views(e)}")
    team_stand(-80.0, -80.0)
    nest_run(20)
    check(nest_views(e) == ALL_VIEWS, "and stays there out of sight again")


def by_chart():
    F.charted[f"{NEST_C[0]},{NEST_C[1]}"] = True
    team_event("on_chunk_charted", force=g.game.forces["player"], surface_index=1,
               position=lua.table_from({"x": NEST_C[0], "y": NEST_C[1]}))


def by_radar():
    team_build("radar", *team_at((3, 3), 8.5, 8.5), force="player").status = g.defines.entity_status.working


def by_sight():
    F.visible[f"player 1,{NEST_C[0]},{NEST_C[1]}"] = True


for how in (by_chart, by_radar, by_sight):
    nest_world()
    send({"t": "sub", "c": [list(NEST_C)]})
    nest_run(8)
    e = nest()
    nest_run(20)
    how()
    got = told(nest_run(18), e, 48.0, 48.0)
    check("add" in got, f"{how.__name__}: the nest is sent within a quarter of a second: {got}")

# 3. In sight: at once. With the switch off nothing is hidden, and turning it off brings what was.
nest_world()
send({"t": "sub", "c": [[-2, -2]]})
nest_run(8)
e = nest(c=(-2, -2))
got = told(nest_run(3), e, e.position.x, e.position.y)
check("add" in got and nest_list() == 0, f"a nest built in sight is sent at once: {got}")
hidden = nest()
nest_run(3)
check(nest_list() == 1, "the other is hidden")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "nests_seen off"}))
check(nest_views(hidden) == ALL_VIEWS and nest_list() == 0, f"the switch off: shown, and off the list: {nest_list()}")
e = nest("small-worm-turret", at=(4.0, 4.0))
nest_run(3)
check(nest_list() == 0 and nest_views(e) == ALL_VIEWS, "and nothing is noted any more")

# 4. What was there before, and what is no nest, is shown as ever. Gone nests, chunks and surfaces leave the list.
nest_world()
old = spawn("biter-spawner", *team_at(NEST_C, 8.0, 8.0), force="enemy")
nest_run(3)
check(nest_views(old) == ALL_VIEWS, "a nest without an event, there before, is shown")
team_build("stone-wall", *team_at(NEST_C, 24.5, 4.5), force="enemy")
team_build("stone-wall", *team_at(NEST_C, 26.5, 4.5), force="player")
check(nest_list() == 0, "a wall is no nest")
send({"t": "sub", "c": [list(NEST_C)]})
nest_run(8)
gone = nest(at=(24.0, 24.0))
kept_one = nest(at=(24.0, 14.0))
check(nest_list() == 2, "two are noted")
team_event("on_entity_died", entity=gone)
gone_unit = gone.unit_number
gone.destroy()
got = [m["t"] for m in nest_run(40) if m.get("u") == gone_unit]
check(not got, f"one that dies unseen is not told of: {got}")
check(nest_list() == 2, "its chunk still waits for the other")
kept_one.destroy()
nest_run(20)
check(nest_list() == 0, "with none left standing the chunk is off the list")
for event, data in (("on_chunk_deleted", {"surface_index": 1, "positions": lua.table_from([lua.table_from({"x": 1, "y": 1})])}),
                    ("on_surface_cleared", {"surface_index": 1})):
    for c in ((3, 3), NEST_C, (3, 1)):
        nest(c=c)
    team_event(event, **data)
    check(nest_list() == (2 if event == "on_chunk_deleted" else 0), f"{event}: {nest_list()} left")
    nest_run(1)
    team_event("on_surface_cleared", surface_index=1)

# 5. Two teams with a client each: what one sees the other does not, and who left goes on not knowing.
nest_world(teams=True)
send({"t": "hello", "v": 1, "sid": "team-80-red", "w": 0, "lv": 1}, port=PORT_B)
tick(3)
F.whole_team("red")
g.storage.f3d_extra[PORT_B].puppet.force = g.game.forces["red"]
g.storage.f3d_extra[PORT_B].puppet.teleport(lua.table_from({"x": 48.0, "y": 48.0}))
tick(3)
take_by_port()
for port in (CLIENT_PORT, PORT_B):
    send({"t": "sub", "c": [list(NEST_C)]}, port=port)
tick(8)
take_by_port()
e = nest()
tick(3)
got = {port: told(msgs, e, 48.0, 48.0) for port, msgs in take_by_port().items()}
check("add" in got.get(PORT_B, []) and not got.get(CLIENT_PORT), f"only the team that sees it is told: {got}")
check((nest_list("player"), nest_list("red")) == (1, 0), "and only the other has it on its list")
team_stand(16.0, 16.0)
tick(20)
got = {port: told(msgs, e, 48.0, 48.0) for port, msgs in take_by_port().items()}
check("add" in got.get(CLIENT_PORT, []) or "ents" in got.get(CLIENT_PORT, []), f"until it walks up: {got}")
check(nest_list("player") == 0, "then it is off that list too")
send({"t": "bye"}, port=PORT_B)
tick(5)
check(g.storage.f3d_extra[PORT_B] is None, "red's client left")
far = nest(c=(3, 3))
check(nest_list("red") == 1, f"noted for red all the same: {nest_list('red')}")
team_event("on_chunk_charted", force=g.game.forces["red"], surface_index=1, position=lua.table_from({"x": 3, "y": 3}))
check(nest_list("red") == 0, "and off its list when Factorio charts the ground for it")
take_by_port()


# 6. A peer that joined has no caches: the same storage. Many chunks: at most 8 looks a tick, each its turn.
def nest_play(forget_caches):
    nest_world()
    for i in range(24):
        nest("small-worm-turret", c=(i % 4, i // 4 - 2), at=(5.0 + i, 7.0))
    for i in range(60):
        if i == 20:
            team_stand(-16.0, -16.0)
        if forget_caches:
            check(forget(g.package.loaded["scripts.nests"].hides, "own"), "the force's name can be forgotten")
            g.package.loaded["scripts.nests"].reset()
        tick(1)
    take()
    return team_text("storage.f3d_nests")


alone, joined = nest_play(False), nest_play(True)
check(alone == joined and "u=" in alone, "what is on the list is the same on a peer without the caches")
nest_world()
for i in range(400):
    nest("small-worm-turret", c=(i % 20 + 4, i // 20 + 4), at=(5.0, 7.0))
check(nest_list() == 400, f"400 chunks wait: {nest_list()}")
LOOKS_COUNTED = """function()
  local n = { 0 }
  package.loaded["scripts.nests"].init({ sees = function() n[1] = n[1] + 1 return false end })
  return n
end"""
looks = lua.eval(LOOKS_COUNTED)()
nest_run(100)
check(700 <= int(looks[1]) <= 800, f"with 400 chunks waiting, 8 looks a tick: {int(looks[1]) / 100}")

# 7. A mod moves a hidden nest without saying so and raises it as built: it is on two chunks' lists, both looked at.
nest_world()
twice = nest("small-worm-turret", c=(3, 3))
twice.position = lua.table_from(dict(zip(("x", "y"), team_at((4, 3), 16.0, 16.0))))
team_event("script_raised_built", entity=twice)
check(nest_list() == 2, f"noted in both chunks: {nest_list()}")
twice.destroy() # (dies out of sight: the look finds nothing standing, without the character going there)
nest_run(40)
check(nest_list() == 0, f"gone: both entries off the list, no error: {nest_list()}")
