# --- remains: tree stumps and dead enemies of a chunk (`crp`, scripts/remains.lua; hello `cx`, map setting) ----

fresh_world()
rm_corpses = [spawn("small-biter-corpse", 4.0 + i, 6.25, direction=i) for i in range(3)]
rm_stump = spawn("tree-01-stump", 40.5, 8.5)
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
rm_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
tick(30)
check(not of_type(take(), "crp"), "a client that doesn't say `cx` gets no `crp`")


def rm_start(sid):
    say(sid=sid, cx=1)  # (and alive() says it again: a client unheard for 600 ticks is dropped)
    tick(4)
    send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
    send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
    tick(30)
    return take()


msgs = rm_start("s2")
crp = {(m["cx"], m["cy"]): m["l"] for m in of_type(msgs, "crp")}
check(set(crp) == {(0, 0), (1, 0)}, f"with it, one for each chunk where something lies: {crp}")
rows = [crp[(0, 0)][i:i + 6] for i in range(0, 18, 6)]
check([r[:4] for r in rows] == [[rm_eid["small-biter-corpse"], rm_eid["small-biter"], fixed(4.0 + i), fixed(6.25)] for i in range(3)],
      f"each corpse with its prototype, what died and where: {rows}")
check(crp[(1, 0)][:2] == [rm_eid["tree-01-stump"], rm_eid["tree-01"]], f"and a tree's stump: {crp[(1, 0)]}")
kinds = [m["t"] for m in msgs]
check(kinds.index("crp") > kinds.index("ents"), "after the chunk's snapshot")
check(not any(e[1] == rm_eid["small-biter-corpse"] for m in of_type(msgs, "ents") for e in m["e"]), "not among its entities")

# A tree felled in view leaves its stump, told within a second.
tree = spawn("tree-01", 70.5, 10.5)
tick(60)
take()
F["raise"]("on_player_mined_entity", lua.table_from({"entity": tree}))
tree.destroy()
spawn("tree-01-stump", 70.5, 10.5)
tick(20)
crp = of_type(take(), "crp")
check(len(crp) == 1 and crp[0]["cx"] == 2 and crp[0]["l"][2:4] == [fixed(70.5), fixed(10.5)], f"a felled tree's stump comes at once: {crp}")

# Built over: Factorio takes it away without an event.
gone = [e for e in F.surface.entities.values() if e.name == "tree-01-stump" and e.position.x == 70.5]
gone[0].destroy()
F["raise"]("script_raised_built", lua.table_from({"entity": spawn("wooden-chest", 70.5, 10.5, force="player")}))
tick(80)  # (a chunk just told of rests a second)
crp = of_type(take(), "crp")
check(len(crp) == 1 and crp[0]["cx"] == 2 and crp[0]["l"] in ([], {}) and crp[0]["off"] == 0, f"a stump built over goes, the empty list saying nothing lies there: {crp}")

# Messages lost on the way: a resync brings the chunk's remains again, unchanged as they are (one lost empty list too).
send({"t": "resync", "full": 0, "c": [[0, 0], [2, 0]]})
tick(30)
crp = {m["cx"]: len(m["l"]) for m in of_type(take(), "crp")}
check(crp.get(0) == 18 and crp.get(2) == 0, f"a resync tells the remains again, a chunk told empty as well: {crp}")
# The client lists what it knows it lacks; a lost `crp` it knows nothing of: the chunks it doesn't list come at the slow look.
alive(1300)
crp.update({m["cx"]: len(m["l"]) for m in of_type(take(), "crp")})
check(crp.get(1) == 6, f"a chunk the resync didn't name is told again too, in its turn: {crp}")
alive(1300)
check(not of_type(take(), "crp"), "and then no more")
# A chunk that leaves the square is forgotten on both sides, and told again at once as it comes back, though told a moment ago.
for rm_again in (1, 2):
    send({"t": "sub", "c": [[1, 0]]})
    tick(5)
    check(g.storage.f3d.crp["2,0"] is None or int(g.storage.f3d.crp["2,0"]) == -1, "of one left behind only that something was told is kept")
    send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
    tick(30)
    msgs = take()
    crp = {m["cx"]: len(m["l"]) for m in of_type(msgs, "crp")}
    check(crp.get(0) == 18 and 1 not in crp and not crp.get(2), f"back in the square ({rm_again}): told again, the one that stayed isn't: {crp}")
# Its remains gone meanwhile: an empty list, for one under way as it left may have come after the client let it go.
tick(120)
take()
send({"t": "sub", "c": [[0, 0], [2, 0]]})
rm_gone = [e for e in F.surface.entities.values() if e.name == "tree-01-stump" and 32 <= e.position.x < 64]
rm_gone_at = [(e.position.x, e.position.y) for e in rm_gone]
for e in rm_gone:
    e.destroy()
tick(5)
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
tick(30)
crp = [m["l"] for m in of_type(take(), "crp") if m["cx"] == 1]
check(rm_gone and len(crp) == 1 and crp[0] in ([], {}), f"nothing lies there any more: an empty list: {crp}")
for rm_x, rm_y in rm_gone_at:
    spawn("tree-01-stump", rm_x, rm_y)
alive(1300)
take()

# The order: by the time they are asked for, an earlier wish wins, and nothing is kept once none waits.
rem = g.package.loaded["scripts.remains"]
tick((46 - int(g.game.tick)) % 60)  # (just after the slow look, the next is 59 ticks off)
take()
rem.unsure()
rm_t = int(g.game.tick)
for rm_k, rm_at in (("0,0", 20), ("1,0", 10), ("2,0", 30), ("2,0", 5), ("0,0", 25)):
    if rm_k == "2,0":
        g.storage.f3d.crp[rm_k] = -1
    rem.ask(rm_k, rm_t + rm_at)
rm_order = []
for _ in range(40):
    tick(1)
    rm_order += [(m["cx"], int(g.game.tick) - rm_t) for m in of_type(take(), "crp")]
check([c for c, _ in rm_order] == [2, 1, 0] and all(0 <= t - at <= 3 for (_, t), at in zip(rm_order, (5, 10, 20))),
      f"looked at in the order of their times: {rm_order}")
check(g.storage.f3d.crp_due is None and g.storage.f3d.crp_q is None, "and the queue is gone once none waits")
# A save from before the queue has crp_due alone.
rem.unsure()
g.storage.f3d.crp_due = lua.table_from({"0,0": int(g.game.tick) + 3})
g.storage.f3d.crp_wait = None
tick(8)
check([m["cx"] for m in of_type(take(), "crp")] == [0], "an older save's list goes on")
alive(1300)
take()
# One whose time was up is seen by the slow look.
for c in rm_corpses:
    c.destroy()
alive(1300)
crp = [m for m in of_type(take(), "crp") if m["cx"] == 0]
check(len(crp) == 1 and crp[0]["l"] in ([], {}), f"gone ones are told by an empty list, once: {crp}")

# A worm killed raised and one killed down in its hole leave different corpses: both are told of, as a worm's.
rm_worms = [spawn("small-worm-corpse", 6.0, 6.0), spawn("small-worm-corpse-burrowed", 12.0, 6.0)]
crp = [m["l"] for m in of_type(rm_start("s2w"), "crp") if (m["cx"], m["cy"]) == (0, 0)]
rm_got = [crp[0][i:i + 4] for i in range(0, len(crp[0]), 6)] if crp else []
rm_id = g.package.loaded["scripts.registry"].entity_id
check(sorted(rm_got) == sorted([rm_id(n), rm_id("small-worm-turret"), fixed(x), fixed(6.0)] for n, x in
                               (("small-worm-corpse", 6.0), ("small-worm-corpse-burrowed", 12.0))),
      f"dead worms, raised or not as they died: {rm_got}")
for e in rm_worms:
    e.destroy()

# Thousands in one chunk: capped.
for i in range(400):
    spawn("small-biter-corpse", 1.0 + (i % 30), 1.0 + i // 30)
msgs = rm_start("s3")
crp = [m for m in of_type(msgs, "crp") if (m["cx"], m["cy"]) == (0, 0)]
check(len(crp) == 1 and len(crp[0]["l"]) == 256 * 6, f"at most 256 a chunk: {[len(m['l']) // 6 for m in crp]}")

# What a full chunk costs: in slices, each tick within its share of the budget, and the reads counted.
rem = g.package.loaded["scripts.remains"]
bud = g.package.loaded["scripts.budget"]
rem.lost("0,0")
most, ticks = 0, 0
while not of_type(take(), "crp") and ticks < 60:
    tick(1)
    ticks += 1
    most = max(most, int(g.storage.f3d.bud.jobs["remains"] or 0))
check(4 <= ticks < 60 and 0 < most <= 0.2 * int(bud.limit()) + 8, f"a full chunk is read over {ticks} ticks, at most {most} units a tick")

# A wood that burns: twenty trees in one chunk over two seconds bring a few lists, not one at each tree.
alive(400)
take()
burning = [spawn("tree-01", 64.5 + i, 20.5) for i in range(20)]
tick(60)
take()
sent = 0
for i, e in enumerate(burning):
    F["raise"]("on_player_mined_entity", lua.table_from({"entity": e}))
    e.destroy()
    spawn("tree-01-stump", 64.5 + i, 20.5)
    tick(6)
    sent += len(of_type(take(), "crp"))
tick(100)
last = of_type(take(), "crp")
check(1 <= sent <= 3 and last and len(last[-1]["l"]) == 20 * 6, f"twenty trees in two seconds: {sent} lists meanwhile, all twenty in the last")

# A wood that burns on over 150 stumps: a tree every other tick, so that some always fall while the chunk is being read. The wait
# after a list (60 ticks and one for each row) holds all the same.
for i in range(150):
    spawn("tree-01-stump", 32.5 + i % 30, 2.5 + i // 30)
burning = [spawn("tree-01", 32.5 + i % 30, 12.5 + i // 30) for i in range(90)]
alive(1300)
take()
sent = 0
for i, e in enumerate(burning):
    F["raise"]("on_player_mined_entity", lua.table_from({"entity": e}))
    e.destroy()
    spawn("tree-01-stump", 32.5 + i % 30, 12.5 + i // 30)
    tick(2)
    sent += sum(1 for m in of_type(take(), "crp") if m["cx"] == 1)
check(1 <= sent <= 2, f"90 trees in three seconds over 150 stumps: {sent} lists")
alive(500)
last = [m for m in of_type(take(), "crp") if m["cx"] == 1]
check(last and len(last[-1]["l"]) == 241 * 6, f"and in the end all of them: {[len(m['l']) // 6 for m in last]}")

# Turned off in play: what was told is taken back; on again: told again.
g.settings["global"]["f3d-corpses-streamed"] = lua.table_from({"value": False})
tick(5)
crp = of_type(take(), "crp")
check(crp and all(m["l"] in ([], {}) and m["off"] == 1 for m in crp), f"the setting turned off takes them back: {[(m['cx'], len(m['l'])) for m in crp]}")
g.settings["global"]["f3d-corpses-streamed"] = lua.table_from({"value": True})
tick(60)
check(sum(1 for m in of_type(take(), "crp") if len(m["l"])) >= 2, "and turned on again tells them again")

# The map setting off: none.
g.settings["global"]["f3d-corpses-streamed"] = lua.table_from({"value": False})
check(not of_type(rm_start("s4"), "crp"), "f3d-corpses-streamed off: none sent, as before")
g.settings["global"]["f3d-corpses-streamed"] = lua.table_from({"value": True})

# Two clients: each is told, and one that felled nothing itself too.
fresh_world()
F.multiplayer = True
g.storage.f3d_extra = lua.table()
RM_PORT = CLIENT_PORT + 13


def rm_by_port():
    by = {}
    for item in F.take_sent().values():
        by.setdefault(item[1], []).extend(protocol.split_datagram(sent_data(item)))
    return by


spawn("small-biter-corpse", 4.5, 6.5)
for w in (0, 1):
    for port, sid in ((CLIENT_PORT, "rm-a"), (RM_PORT, "rm-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": w, "cx": 1}, port=port)
    tick(5)
for port in (CLIENT_PORT, RM_PORT):
    send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32}, port=port)
    send({"t": "sub", "c": [[0, 0]]}, port=port)
tick(40)
by = rm_by_port()
check(all(len(of_type(by.get(p, []), "crp")) == 1 for p in (CLIENT_PORT, RM_PORT)), f"both clients are told what lies there: { {p: len(of_type(m, 'crp')) for p, m in by.items()} }")
tree = spawn("tree-01", 20.5, 10.5)
F["raise"]("on_player_mined_entity", lua.table_from({"entity": tree}))
tree.destroy()
spawn("tree-01-stump", 20.5, 10.5)
tick(80)
by = rm_by_port()
check(all([len(m["l"]) for m in of_type(by.get(p, []), "crp")] == [12] for p in (CLIENT_PORT, RM_PORT)), "and both of a stump one of them made")
F.multiplayer = False

# Teams: what lies where the client's force doesn't see isn't told (Factorio's fog hides it), and is once it looks there.
team_world()
send({"t": "hello", "v": 1, "sid": "team-80", "w": 1, "cx": 1})
x, y = team_at(TEAM_FAR, 10, 10)
spawn("small-biter-corpse", x + 0.5, y + 0.5)
send({"t": "hello", "v": 1, "sid": "team-85", "w": 0, "cx": 1})
tick(5)
send({"t": "hello", "v": 1, "sid": "team-85", "w": 1, "cx": 1})
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [list(TEAM_FAR)]})
tick(40)
check(not of_type(take(), "crp"), "a corpse in the dark isn't told")
team_stand(*team_at(TEAM_FAR, 16, 16))
tick(400)
check(len(of_type(take(), "crp")) == 1, "and is once the force sees the place")

# Never charted: with one force there is no hiding, so a corpse is told; with teams not until the force sees the place.
for teams, want in ((False, 1), (True, 0)):
    team_world(teams)
    F.charted[f"{TEAM_FAR[0]},{TEAM_FAR[1]}"] = None
    spawn("small-biter-corpse", x + 0.5, y + 0.5)
    for w in (0, 1):
        send({"t": "hello", "v": 1, "sid": "team-86", "w": w, "cx": 1})
        tick(5)
    send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
    send({"t": "sub", "c": [list(TEAM_FAR)]})
    tick(40)
    n = len(of_type(take(), "crp"))
    check(n == want, f"a corpse where the force never charted (teams: {teams}): told {n} times")
