# Bridge test slice 81_team_sight_world.py
# `/f3d-perf team_sight` (map_teams.lua, docs/decisions/VIEW-OTHER-FORCES.md), the 3D view: nothing of another team
# out of the force's sight. The world of slice 80: "red" hostile, "blue" a friend, the character at 0, 0.
#   1. Snapshots: live in sight, from memory out of sight, never ghosts; no change counts out of sight.
#   2. Live changes: `add`, `upd`, `del`, remnants, corpses.
#   3. Coming into sight: the chunk is sent again, once.
#   4. Dropped chunks (`kept`), refreshes and a client that offers an old copy (`h`).
#   5. The looks at chunks out of sight: each within a quarter of a second, few a tick.

fresh_world()
team_world()


def names_of(records):
    return {r[1]: r for r in records}


def pid(name):
    return int(g.package.loaded["scripts.registry"].entity_id(name))


def records_at(records, x, y):
    return [r for r in records if (r[2], r[3]) == (fixed(x), fixed(y))]


class View:
    """What a client that only listens has of the chunks it asked for."""

    def __init__(self):
        self.head, self.recs, self.sent, self.log = {}, {}, {}, []

    def read(self, msgs):
        for m in msgs:
            c = (m.get("cx"), m.get("cy"))
            if m["t"] == "chunk":
                self.head[c], self.sent[c] = m, self.sent.get(c, 0) + 1
                if "same" not in m:
                    self.recs[c] = []
            elif m["t"] == "ents":
                self.recs[c] += m["e"]
            elif m["t"] in ("add", "upd", "del", "kept", "dec"):
                self.log.append(m)

    def run(self, n):
        for _ in range(n):
            if int(g.game.tick) % 100 == 0:
                send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1})
            tick(1)
            self.read(take())

    def at(self, c, x, y):
        return records_at(self.recs.get(c, []), *team_at(c, x, y))

    def news(self):
        out, self.log = self.log, []
        return out


def subscribe(*chunks, h=None):
    msg = {"t": "sub", "c": [list(c) for c in chunks]}
    if h:
        msg["h"] = h
    send(msg)


def about(msgs, x, y):
    """Messages about something at that place."""
    out = []
    for m in msgs:
        e = m.get("e") or [0, 0, m.get("x"), m.get("y")]
        if (e[2], e[3]) == (fixed(x), fixed(y)):
            out.append(m["t"])
    return out


send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(2)
take()

# 1. Snapshots.
WALLS = {"red": 4.5, "blue": 8.5, "player": 12.5, "enemy": 16.5}
stands = {}
for c in (TEAM_NEAR, TEAM_FAR):
    for force, x in WALLS.items():
        stands[c, force] = team_build("stone-wall", *team_at(c, x, 8.5), force=force)
        team_build("entity-ghost", *team_at(c, x, 20.5), force=force, ghost_name="stone-wall", inner_name="stone-wall")
    team_build("assembling-machine-1", *team_at(c, 24.5, 8.5), force="red")
view = View()
subscribe(TEAM_NEAR, TEAM_FAR)
view.run(12)
for force, x in WALLS.items():
    near, far = view.at(TEAM_NEAR, x, 8.5), view.at(TEAM_FAR, x, 8.5)
    other = force in ("red", "blue")
    check(len(near) == 1 and near[0][0] > 0, f"in sight, {force}'s wall is sent live: {near}")
    check(len(far) == (0 if other else 1), f"out of sight, {force}'s wall never seen: {far}")
    check(len(view.at(TEAM_NEAR, x, 20.5)) == (0 if other else 1), f"{force}'s ghost in sight")
    check(len(view.at(TEAM_FAR, x, 20.5)) == (0 if other else 1), f"{force}'s ghost out of sight")
check(not view.at(TEAM_FAR, 24.5, 8.5), "nor a hostile machine out of sight")
check(view.at(TEAM_NEAR, 24.5, 8.5), "but one in sight")
check(not {"rv", "n"} & set(view.head[TEAM_FAR]) and view.head[TEAM_FAR]["rs"] == 1,
      f"a chunk out of sight has no counts: {view.head[TEAM_FAR].keys()}")
check(not {"rv", "n"} & set(view.head[TEAM_NEAR]), "nor one with another team's ghost in it")
subscribe(TEAM_NEAR, TEAM_FAR, (0, 1))
view.run(6)
check({"rv", "n"} <= set(view.head[0, 1]), "a chunk in sight without has them")

# 2. Live changes. In sight each is told; out of sight only the force's own and the biters'.
view.news()
for c, told in ((TEAM_NEAR, True), (TEAM_FAR, False)):
    for force in WALLS:
        see = told or force in ("player", "enemy")
        x = WALLS[force]
        e = team_build("stone-wall", *team_at(c, x, 12.5), force=force)
        view.run(3)
        got = about(view.news(), *team_at(c, x, 12.5))
        check(got == (["add"] if see else []), f"{force} builds {'in' if told else 'out of'} sight: {got}")
        F["raise"]("on_player_rotated_entity", lua.table_from({"entity": e, "previous_direction": 0, "player_index": 1}))
        view.run(3)
        got = about(view.news(), *team_at(c, x, 12.5))
        check(got == (["upd"] if see else []), f"{force} turns it: {got}")
        team_remove(e)
        view.run(3)
        got = about(view.news(), *team_at(c, x, 12.5))
        check(got == (["del"] if see else []), f"{force} takes it away: {got}")
ghost = team_build("entity-ghost", *team_at(TEAM_NEAR, 4.5, 24.5), force="red", ghost_name="stone-wall", inner_name="stone-wall")
view.run(3)
team_remove(ghost)
view.run(3)
check(not about(view.news(), *team_at(TEAM_NEAR, 4.5, 24.5)), "another team's ghost in sight is never told of")
check(view.sent[TEAM_FAR] == 1, f"none of it had the chunk out of sight sent again: {view.sent}")

# A belt of theirs beside the force's own out of sight: only its own is told of, whatever bends.
own_belt = team_build("transport-belt", *team_at(TEAM_FAR, 4.5, 16.5), force="player", direction=0)
view.run(3)
view.news()
red_belt = team_build("transport-belt", *team_at(TEAM_FAR, 3.5, 16.5), force="red", direction=4)
view.run(4)
check(not about(view.news(), *team_at(TEAM_FAR, 3.5, 16.5)), "a hostile belt beside the force's own is not told of")

# 3. Coming into sight: sent again with what is there now, and not again after.
sent_before = dict(view.sent)
team_shown("player", True)
view.run(20)
check(view.sent[TEAM_FAR] == sent_before[TEAM_FAR] + 1, f"the chunk is sent again once in sight: {view.sent}")
check(view.sent[TEAM_NEAR] == sent_before[TEAM_NEAR], "and no other")
for force, x in WALLS.items():
    check([r[0] > 0 for r in view.at(TEAM_FAR, x, 8.5)] == [True], f"{force}'s wall is there, live")
check(view.at(TEAM_FAR, 3.5, 16.5), "and the hostile belt")
view.run(30)
check(view.sent[TEAM_FAR] == sent_before[TEAM_FAR] + 1, "and stays so")

# Out of sight again: nothing goes, whatever they do; asked for again, it is as last seen.
view.news()
team_shown("player", False)
view.run(12)
check(view.sent[TEAM_FAR] == sent_before[TEAM_FAR] + 1 and not view.news(), "leaving sight sends nothing")
team_remove(stands[TEAM_FAR, "red"])
team_build("stone-wall", *team_at(TEAM_FAR, 28.5, 28.5), force="red")
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": red_belt, "previous_direction": 0, "player_index": 1}))
view.run(12)
check(not [m for m in view.news() if m["t"] != "dec"] and view.sent[TEAM_FAR] == sent_before[TEAM_FAR] + 1, "changes there are not told")
subscribe(TEAM_NEAR, (0, 1))
view.run(6)
kept = [m["l"][i:i + 2] for m in view.news() if m["t"] == "kept" for i in range(0, len(m["l"]), 4)]
check(list(TEAM_FAR) not in kept, f"a dropped chunk out of sight is not confirmed: {kept}")
subscribe(TEAM_NEAR, TEAM_FAR, (0, 1))
view.run(12)
last = view.at(TEAM_FAR, 4.5, 8.5)
check(last == [[0, pid("stone-wall"), *(fixed(v) for v in team_at(TEAM_FAR, 4.5, 8.5)), 0]],
      f"the wall that went is there as last seen, without a unit number: {last}")
check(not view.at(TEAM_FAR, 28.5, 28.5), "the new one is not")
check([r[0] for r in view.at(TEAM_FAR, 24.5, 8.5)] == [0], "the machine is a bare building")
check(len(view.at(TEAM_FAR, 24.5, 8.5)[0]) == 5, f"without recipe or icon: {view.at(TEAM_FAR, 24.5, 8.5)}")
check([r[4] for r in view.at(TEAM_FAR, 3.5, 16.5)] == [4], "the belt faces as it did")
check(view.at(TEAM_FAR, 12.5, 8.5)[0][0] > 0, "the force's own stays live")

# 4. A client that offers an old copy of a chunk out of sight gets a snapshot, not `same`, whatever counts it names.
world_mod = g.package.loaded["scripts.world"]
for c, same in (((0, 1), True), (TEAM_FAR, False)):
    subscribe(TEAM_NEAR)
    view.run(6)
    rv = int(world_mod.rev(1, f"{c[0]},{c[1]}"))
    n = int(g.game.surfaces[1].count_entities_filtered(lua.eval(
        "{area = {{%d, %d}, {%d, %d}}, type = package.loaded['scripts.registry'].excluded_types(), invert = true}"
        % (c[0] * 32, c[1] * 32, c[0] * 32 + 32, c[1] * 32 + 32))))
    subscribe(TEAM_NEAR, c, h=[[1, c[0], c[1], rv, n]])
    view.run(8)
    check(("same" in view.head[c]) == same, f"an old copy of {c} offered: {view.head[c].keys()}")

# A refresh comes to a chunk out of sight on its turn whether or not something changed there.
sent_before = dict(view.sent)
view.run(1300)
check(view.sent[TEAM_FAR] > sent_before[TEAM_FAR], f"a chunk out of sight is refreshed on its turn: {view.sent}")
check(view.sent.get((0, 1), 0) <= sent_before.get((0, 1), 0), "one in sight only when it changed")

# Remnants: a building destroyed out of sight.
remnant = None
for name in g.package.loaded["scripts.registry"].remnant_names().values():
    remnant = name
if remnant:
    for c, told in ((TEAM_NEAR, True), (TEAM_FAR, False)):
        view.news()
        x, y = team_at(c, 20.5, 26.5)
        corpse = spawn(remnant, x, y)
        F["raise"]("on_post_entity_died", lua.table_from({"corpses": lua.table_from([corpse]), "surface_index": 1,
                   "position": team_pos(x, y), "prototype": lua.table_from({"type": "wall", "name": "stone-wall"})}))
        view.run(3)
        check(about(view.news(), x, y) == (["add"] if told else []), f"remnants {'in' if told else 'out of'} sight")
        subscribe((0, 1))
        view.run(3)
        subscribe(TEAM_NEAR, TEAM_FAR, (0, 1))
        view.run(12)
        check(bool(records_at(view.recs[c], x, y)) == told, f"and in a snapshot: {told}")

# The switch off part way: everything is sent, once.
sent_before = dict(view.sent)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "team_sight off"}))
view.run(20)
check([r[0] > 0 for r in view.at(TEAM_FAR, 28.5, 28.5)] == [True], "the switch off: another team's buildings out of sight, live")
check(view.sent[TEAM_FAR] == sent_before[TEAM_FAR] + 1, f"sent again once: {view.sent}, {sent_before}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "team_sight on"}))

# 5. Chunks out of sight that lack something at the client are looked at in turn: each once in 15 ticks, and not all of
# them every tick (a look asks Factorio, the radars and the roboports). Those a character walks up to: at once.
LOOKS = """function()
  local T, log = package.loaded["scripts.map_teams"], {}
  local was = T.sees
  T.sees = function(surface, cx, cy, loose)
    log[#log + 1] = game.tick .. " " .. cx .. "," .. cy
    return was(surface, cx, cy, loose)
  end
  return log, function() T.sees = was end
end"""
# (The character in the corner sees 9 of the 49 chunks there are.)
for least, most in ((2, 4 / 15), (-3, 40 / 15)):
    team_world()
    send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "lv": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    team_stand(-80.0, -80.0)
    dark = [(x, y) for x in range(least, 4) for y in range(least, 4) if x > -1 or y > -1]
    for c in dark:
        team_build("stone-wall", *team_at(c, 4.5, 4.5), force="red")
    view = View()
    subscribe(*dark)
    view.run(300)
    held = {tuple(int(v) for v in k.split(",")) for k in (g.storage.f3d.tv or {}).keys()}
    check(held == set(dark), f"{len(dark)} chunks out of sight lack a wall: {len(held)}")
    log, done = lua.eval(LOOKS)()
    start = int(g.game.tick)
    view.run(120)
    done()
    ticks = {}
    for at, c in (line.split(" ") for line in log.values()):
        ticks.setdefault(tuple(int(v) for v in c.split(",")), set()).add(int(at) - start)
    waits = [max(b - a for a, b in zip([0, *sorted(ticks.get(c, ()))], [*sorted(ticks.get(c, ())), 120])) for c in dark]
    check(max(waits) <= 18, f"{len(dark)} chunks: each looked at within a quarter of a second: {max(waits)} ticks")
    # (count_check and next_refresh look too, a chunk every few ticks.)
    check(len(log) <= 120 * (most + 0.5), f"{len(dark)} chunks: about {most:.1f} looks a tick, not 8: {len(log) / 120:.1f}")
    F.visible[f"player 1,{dark[-1][0]},{dark[-1][1]}"] = True
    view.run(60)
    check(view.at(dark[-1], 4.5, 4.5), f"{len(dark)} chunks: one that comes into sight is sent again within a second")
    F.visible[f"player 1,{dark[-1][0]},{dark[-1][1]}"] = None

    # Walking: 1, 1 is out of sight from the corner, in the last column of what is seen from -1, -1.
    c = (1, 1) if (1, 1) in dark else dark[0]
    view.run(30)
    before = view.sent.get(c, 0)
    team_stand(c[0] * 32 - 48.0, c[1] * 32 - 48.0)  # (that is a tick)
    queued = int(g.game.tick)
    view.read(take())
    while view.sent.get(c, 0) == before and int(g.game.tick) < queued + 30:
        view.run(1)
    check(int(g.game.tick) - queued <= 5, f"{len(dark)} chunks: one a character walks up to is there {int(g.game.tick) - queued} ticks later")
    view.run(3)
    check([r[0] > 0 for r in view.at(c, 4.5, 4.5)] == [True], "with the wall in it, live")

    # And back: from the next tick nothing of theirs there is told.
    view.news()
    team_stand(-80.0, -80.0)
    unseen = team_build("stone-wall", *team_at(c, 9.5, 9.5), force="red")
    view.run(1)
    team_remove(unseen)
    view.run(20)
    told = [m["t"] for m in view.news() if m["t"] in ("add", "upd", "del")]
    check(not told and view.sent[c] == before + 1, f"{len(dark)} chunks: out of sight again, nothing is told: {told}")

# 6. Hovering another team's roboport or logistic chest in sight doesn't tell where its network's roboports are.
team_world()


def hover_rn(e):
    send({"t": "hinfo", "q": 6, "u": e.unit_number, "p": 0, "x": fixed(e.position.x), "y": fixed(e.position.y)})
    tick(1)
    return [m.get("rn") for m in of_type(take(), "hinfo") if m["u"] == e.unit_number]


for force, own in (("player", True), ("red", False)):
    y = 4.0 if own else 20.0
    port, other = (team_build("roboport", *team_at(TEAM_NEAR, x, y), force=force) for x in (4.0, 14.0))
    F.network = F.make_network(9, lua.table_from([0, 0, 0, 0]), lua.table_from([]), lua.table_from([port.logistic_cell, other.logistic_cell]))
    chest = team_build("requester-chest", *team_at(TEAM_NEAR, 7.5, y + 0.5), force=force)
    F.network = None
    by_port, by_chest = hover_rn(port), hover_rn(chest)
    if own:
        check(by_port[0] and by_chest[0], f"the player's own roboport and chest have rn: {by_port} {by_chest}")
    else:
        check(by_port == [None] and by_chest == [None], f"another team's roboport and chest have none: {by_port} {by_chest}")
    for e in (port, other, chest):
        team_remove(e)
