# --- blast_ground (/f3d-perf, on by default): what a blast does to tiles, cliffs and decoratives (scripts/blasts.lua) ----
# Factorio raises nothing for it; a `script` effect the data stage puts before each such trigger says where it goes
# off, and the ground is compared from the next tick on.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "dc": 1})
tick(4)
bl_early = take()
bl_eid = {rec[1]: rec[0] for m in of_type(bl_early, "protos") for rec in m["l"]}
bl_tid = {rec[1]: rec[0] for m in of_type(bl_early, "tprotos") for rec in m["l"]}
bl_world = g.package.loaded["scripts.world"]
check(g.package.loaded["scripts.perf"].OPTIONS.blast_ground is True, "blast_ground defaults to on")
BL_KEEP = ("function(s, x, y, r) local keep = {} for _, d in ipairs(s.decoratives) do "
                   "if (d.x + 0.5 - x) ^ 2 + (d.y + 0.5 - y) ^ 2 > r * r then keep[#keep + 1] = d end end s.decoratives = keep end")


def bl_keep(*args):  # (in the Lua of the game that runs now)
    lua.eval(BL_KEEP)(*args)


def bl_blast(what, x, y, r, side="-"):
    F["raise"]("on_script_trigger_effect", lua.table_from({
        "effect_id": f"zenith-blast/{what}/{side}/{r * 100:.0f}", "surface_index": 1, "target_position": lua.table_from({"x": x, "y": y})}))


def bl_settle():
    tick(40)
    take()


send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[0, 0], [1, 0]]})
for i in range(6):
    F.add_decorative(F.surface, "green-carpet-grass", 10 + i, 10)
F.add_decorative(F.surface, "small-rock", 50, 20)
bl_settle()

# 1. A grenade on grass: the chunk's plants again, within half a second, and its change count up.
rev = bl_world.rev(1, "0,0")
bl_blast("d", 10.5, 10.5, 2.25)
bl_keep(F.surface, 10.5, 10.5, 2.25)
tick(30)
msgs = take()
decs = of_type(msgs, "dec")
check(len(decs) == 1 and (decs[0]["cx"], decs[0]["cy"]) == (0, 0) and len(decs[0]["l"]) == 3 * 4,
      f"a grenade that cleared grass sends the chunk's decoratives again: {decs}")
check(bl_world.rev(1, "0,0") > rev, "and raises the chunk's change count, for a client that kept a copy")
check(not of_type(msgs, "chunk"), "without sending the chunk again")

# 2. The next one on the same bare spot, and one that clears nothing: nothing goes.
rev = bl_world.rev(1, "0,0")
bl_blast("d", 5.5, 25.5, 2.25)
check(len(g.storage.f3d.blasts or lua.table()) == 0, "a grenade on bare ground isn't even kept to compare")
bl_blast("d", 14.5, 10.5, 1.5)
tick(30)
msgs = take()
check(not of_type(msgs, "dec") and bl_world.rev(1, "0,0") == rev, "nor sent when it cleared nothing")

# 3. An atomic bomb by a cliff: its tiles, the cliff gone, no more.
bl_settle()
cliff = spawn("cliff", 20.0, 12.5, cliff_orientation="west-to-east")
far_cliff = spawn("cliff", 60.0, 12.5, cliff_orientation="west-to-east")
bl_settle()
before = F.surface.get_tile(16, 16).name
burnt = next(n for n in bl_tid if n not in (before, "water") and "grass" not in n)
bl_blast("cd", 16.5, 16.5, 9)
bl_blast("t", 16.5, 16.5, 4)
for y in range(12, 21):
    for x in range(12, 21):
        if (x + 0.5 - 16.5) ** 2 + (y + 0.5 - 16.5) ** 2 <= 16:
            F.surface.set_tile(x, y, burnt)
F.destroyed = None
reg, _, _ = g.script.register_on_object_destroyed(cliff)
cliff.destroy()
F["raise"]("on_object_destroyed", lua.table_from({"registration_number": reg}))
tick(3)
msgs = take()
got = {}
for m in of_type(msgs, "tiles"):
    for i in range(0, len(m["l"]), 3):
        got[(m["l"][i], m["l"][i + 1])] = m["l"][i + 2]
want = {(x, y): bl_tid[burnt] for y in range(12, 21) for x in range(12, 21) if (x - 16) ** 2 + (y - 16) ** 2 <= 16}
check(got == want, f"a bomb's burnt tiles go within a few ticks, those that changed and no others: {len(got)} of {len(want)}")
dels = [m for m in of_type(msgs, "del") if m["p"] == bl_eid["cliff"]]
check(len(dels) == 1 and dels[0]["x"] == fixed(20.0), f"the blown-up cliff goes at once: {dels}")
check(g.storage.f3d.watched_cliffs is None or all(e.x != 60.0 for e in g.storage.f3d.watched_cliffs.values()),
      "a cliff out of its reach isn't looked at")

# 4. What stood on ground that turned to lava goes without an event: the chunk is sent again whole.
bl_settle()
rock = spawn("tree-01", 8.5, 25.5)
bl_settle()
bl_blast("t", 8.5, 25.5, 2)
F.surface.set_tile(8, 25, burnt)
rock.destroy()
tick(20)
check(any((m["cx"], m["cy"]) == (0, 0) and "tiles" in m for m in of_type(take(), "chunk")),
      "a tree the new ground took away: its chunk again")

# 5. (Tiles changed while their chunk is being read: 15, below.)

# 6. Many at once, or one too big to note: whole chunks, once each, and never a long tick.
say(dc=1)  # (a client unheard for 600 ticks is dropped)
bl_settle()
for i in range(200):
    F.add_decorative(F.surface, "green-carpet-grass", i % 32, 1 + i // 32)
for i in range(200):
    bl_blast("d", 0.5 + i % 32, 1.5 + i // 32, 2.25)
check(len(g.storage.f3d.blasts) <= 48, f"a barrage keeps a bounded list: {len(g.storage.f3d.blasts)}")
bl_keep(F.surface, 16, 4, 40)
tick(60)
msgs = take()
decs = [m for m in of_type(msgs, "dec") if (m["cx"], m["cy"]) == (0, 0)]
check(decs and decs[-1]["l"] in ([], {}) and len(decs) <= 3, f"and the chunk ends bare, sent {len(decs)} times")
bl_settle()
bl_blast("t", 32.5, 16.5, 60)
F.surface.set_tile(33, 16, burnt)
tick(30)
check({(m["cx"], m["cy"]) for m in of_type(take(), "chunk")} >= {(0, 0), (1, 0)}, "a blast of 60 tiles sends the chunks it reaches again")

# One that only clears plants, after it in the same tick, doesn't hide that the ground changed (the chunks beside go by it).
bl_blast("t", 32.5, 16.5, 60)
bl_blast("d", 32.5, 16.5, 60)
check(all(e[5] is True for e in g.storage.f3d.blast_whole.values()), "two big blasts in a tick: that one changed tiles is kept")
tick(30)
take()

# 7. Where no client looks: only the change count, so a copy kept from before isn't used.
bl_settle()
F.add_decorative(F.surface, "green-carpet-grass", 80, 80)
rev = bl_world.rev(1, "2,2")
bl_blast("d", 80.5, 80.5, 2.25)
check(bl_world.rev(1, "2,2") > rev and len(g.storage.f3d.blasts or lua.table()) == 0, "a blast out of view raises the chunk's count")
rev = bl_world.rev(1, "2,2")
bl_blast("d", 90.5, 70.5, 1)
check(bl_world.rev(1, "2,2") == rev, "and one with nothing to clear doesn't")

# 8. The slow look: tiles and plants a script changed, with no event and no blast.
say(dc=1)
bl_settle()
F.surface.set_tile(2, 30, burnt)
alive(1300)
check(any((m["cx"], m["cy"]) == (0, 0) for m in of_type(take(), "chunk")), "tiles a script set unseen are found by the slow look")
F.add_decorative(F.surface, "small-rock", 4, 28)
alive(1300)
check(any(len(m["l"]) == 4 for m in of_type(take(), "dec") if (m["cx"], m["cy"]) == (0, 0)), "and so are plants")

# 9. Other mods' effects are left alone; off: nothing told, as before.
F["raise"]("on_script_trigger_effect", lua.table_from({"effect_id": "some-mod-effect", "surface_index": 1,
                                                       "target_position": lua.table_from({"x": 4, "y": 4})}))
g.storage.f3d_perf = lua.table_from({"blast_ground": False})
bl_settle()
bl_blast("t", 16.5, 28.5, 2)
F.surface.set_tile(16, 28, burnt)
tick(30)
check(not of_type(take(), "tiles") and not (g.storage.f3d.blasts and len(g.storage.f3d.blasts)), "blast_ground off: nothing, as before")
g.storage.f3d_perf = None

# 10. A second client of the same game: one that looks gets the change itself, one that comes back later the ground as it is.
BL_PORT = CLIENT_PORT + 12


def bl_by_port():
    by = {}
    for item in F.take_sent().values():
        by.setdefault(item[1], []).extend(protocol.split_datagram(sent_data(item)))
    return by


fresh_world()
bl_world = g.package.loaded["scripts.world"]
F.multiplayer = True
g.storage.f3d_extra = lua.table()
for port, sid in ((CLIENT_PORT, "bl-a"), (BL_PORT, "bl-b")):
    send({"t": "hello", "v": 1, "sid": sid, "w": 0, "dc": 1}, port=port)
tick(5)
for port in (CLIENT_PORT, BL_PORT):
    send({"t": "hello", "v": 1, "sid": "bl-a" if port == CLIENT_PORT else "bl-b", "w": 1, "dc": 1}, port=port)
    send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32}, port=port)
    send({"t": "sub", "c": [[0, 0]]}, port=port)
for i in range(6):
    F.add_decorative(F.surface, "green-carpet-grass", 10 + i, 10)
tick(60)
first = bl_by_port()
copies = {port: next(m for m in reversed(of_type(msgs, "chunk")) if m.get("rv") is not None) for port, msgs in first.items() if of_type(msgs, "chunk")}
check(set(copies) == {CLIENT_PORT, BL_PORT}, f"both clients have the chunk: {sorted(copies)}")
bl_blast("td", 10.5, 10.5, 3)
bl_two = lua.eval("{ storage.f3d.blasts[1], storage.f3d_extra[%d].blasts[1] }" % BL_PORT)
check(bl_two[1].t is not None and lua.eval("function(a, b) return a ~= b and rawequal(a.t, b.t) and a.n == b.n and a.ds == b.ds end")(bl_two[1], bl_two[2]),
      "the ground of a blast is noted once, whoever sees it")
F.surface.set_tile(10, 12, burnt)
bl_keep(F.surface, 10.5, 10.5, 3)
tick(40)
by = bl_by_port()
for port in (CLIENT_PORT, BL_PORT):
    check([m["l"] for m in of_type(by.get(port, []), "tiles")] == [[10, 12, bl_tid[burnt]]] and len(of_type(by.get(port, []), "dec")) == 1,
          f"each of two clients is told of the blast once: port {port}, {[m['t'] for m in by.get(port, [])][:12]}")
send({"t": "sub", "c": [[2, 2]]}, port=BL_PORT)
tick(20)
bl_blast("t", 20.5, 20.5, 2)
F.surface.set_tile(20, 20, burnt)
tick(40)
by = bl_by_port()
check(not of_type(by.get(BL_PORT, []), "tiles") and of_type(by[CLIENT_PORT], "tiles"), "the one who walked away hears nothing of the next blast")
old = copies[BL_PORT]
send({"t": "sub", "c": [[0, 0]], "h": [[old["rs"], 0, 0, old["rv"], old["n"]]]}, port=BL_PORT)
tick(20)
back = of_type(bl_by_port().get(BL_PORT, []), "chunk")
check(len(back) == 1 and "tiles" in back[0], f"and gets the ground anew when it comes back with its old copy: {[sorted(m) for m in back]}")
for _ in range(2):
    bl_blast("td", 10.5, 10.5, 3)
check(lua.eval("#storage.f3d.blasts == 2 and not rawequal(storage.f3d.blasts[1].t, storage.f3d.blasts[2].t)"), "a second blast on the same spot in one tick is noted anew")
tick(5)
bl_by_port()

# 11. Teams, the blast in a chunk the client's force doesn't see: the ground is nobody's, so its change comes all the same.
F.multiplayer = False
team_world()
bl_world = g.package.loaded["scripts.world"]
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[TEAM_FAR[0], TEAM_FAR[1]]]})
tick(40)
take()
x, y = team_at(TEAM_FAR, 10, 10)
bl_blast("t", x + 0.5, y + 0.5, 2)
F.surface.set_tile(x, y, burnt)
tick(10)
got = [m["l"] for m in of_type(take(), "tiles")]
check([l[:2] for l in got] == [[x, y]], f"a blast in the dark: its tiles come, as all ground does: {got}")

# 12. A place the client's force never charted: with one force the bridge sends the chunk whole all the same, so its blast too;
# with teams the ground still comes, as in 11.
for teams in (False, True):
    team_world(teams)
    bl_world = g.package.loaded["scripts.world"]
    F.charted[f"{TEAM_FAR[0]},{TEAM_FAR[1]}"] = None
    send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
    send({"t": "sub", "c": [list(TEAM_FAR)]})
    tick(40)
    check(any("tiles" in m for m in of_type(take(), "chunk")), f"a chunk never charted is sent (teams: {teams})")
    bl_blast("t", x + 0.5, y + 0.5, 2)
    F.surface.set_tile(x, y, burnt)
    tick(10)
    got = [m["l"] for m in of_type(take(), "tiles")]
    check([l[:2] for l in got] == [[x, y]], f"a blast where the force never charted (teams: {teams}): {got}")

# 13. A blast at the edge of the generated map: what is there is told, what isn't there is no error (the harness rethrows them).
fresh_world()
bl_world = g.package.loaded["scripts.world"]
F.ungenerated["1,0"] = True
for w in (0, 1):
    send({"t": "hello", "v": 1, "sid": "bl-edge", "w": w, "dc": 1})
    tick(5)
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[0, 0], [1, 0]]})
tick(40)
take()
bl_blast("t", 30.5, 10.5, 3)
F.surface.set_tile(30, 10, burnt)
tick(5)
got = [m["l"] for m in of_type(take(), "tiles")]
check([l[:2] for l in got] == [[30, 10]], f"a blast at the edge of the map tells the tiles that are there: {got}")
# The chunk is deleted between the blast and the look at it: the list goes on, and the slow look asks before it reads.
bl_blast("t", 10.5, 10.5, 3)
F.ungenerated["0,0"] = True
tick(3)
check(len(g.storage.f3d.blasts) == 0 and not of_type(take(), "tiles"), "a chunk deleted under a blast: nothing told, nothing stuck")
say(sid="bl-edge", dc=1)
alive(700)
check(any(m.get("none") for m in of_type(take(), "chunk") if (m["cx"], m["cy"]) == (0, 0)), "the slow look finds it gone and tells the client")
asked = int(F.chunk_generate_requests or 0)
bl_world.resend_chunk(F.surface, 0, 0)
tick(10)
check(any(m.get("none") for m in of_type(take(), "chunk") if (m["cx"], m["cy"]) == (0, 0)) and int(F.chunk_generate_requests or 0) == asked,
      "a chunk a mod deleted isn't asked for again")
F.ungenerated["0,0"] = None
F["raise"]("on_chunk_generated", lua.table_from({"surface": F.surface, "position": lua.table_from({"x": 0, "y": 0})}))
tick(20)
check(any("tiles" in m for m in of_type(take(), "chunk") if (m["cx"], m["cy"]) == (0, 0)), "made again by the game: sent")
F.ungenerated["0,0"] = None
F.ungenerated["1,0"] = None

# 14. A blast's tiles wait for a snapshot of their chunk that is still in the outbox: sent before it, they were undone by it.
bl_settle()
tr = g.package.loaded["scripts.transport"]
s3 = g.storage.f3d
s3.outbox_chunks = s3.outbox_chunks or lua.table()
s3.outbox_chunks["0,0"] = 1
bl_world.tiles_changed(F.surface, lua.table_from([lua.table_from({"x": 3, "y": 3}), lua.table_from({"x": 33, "y": 3})]))
wait = s3.outbox_chunk_wait["0,0"]
check(wait is not None and len(wait) == 1 and wait[1].t == "tiles" and list(wait[1].l.values())[:2] == [3, 3],
      "tiles of a chunk whose snapshot waits to be sent wait behind it")
s3.outbox_chunks["0,0"] = None
s3.outbox_chunk_wait["0,0"] = None
tick(2)
check([m["l"][:2] for m in of_type(take(), "tiles")] == [[33, 3]], "those of another chunk don't")

# 15. A chunk being paved while it is read: a tile changed in every tick of the reading. One `chunk`, the tiles after its last
# part, each once, and in the end the client has the ground the game has. (Each used to have the chunk read again, without end.)


def bl_paved(entity_too=False):
    """Reads chunk 2,0, full of chests, under the smallest budget with a tile changed every tick: the messages, what was changed."""
    send({"t": "budget", "u": 50})
    send({"t": "sub", "c": [[0, 0]]})
    bl_settle()
    tick((310 - int(g.game.tick) % 300) % 300)  # (just past the slow refresh, which sends a changed chunk again every 300 ticks)
    take()
    send({"t": "sub", "c": [[0, 0], [2, 0]]})
    msgs, changed, reading = [], {}, 0
    for i in range(400):
        if i % 100 == 0:
            say(sid="bl-pave")
        job = g.storage.f3d.snap
        busy = job is not None and job.k == "2,0"
        if busy and job.step > 0:
            reading += 1
        if busy or not changed or i < 5:
            x, y = 64 + len(changed) % 32, len(changed) // 32
            F.surface.set_tile(x, y, burnt)
            changed[(x, y)] = True
            bl_world.tiles_changed(F.surface, lua.table_from([lua.table_from({"x": x + 0.5, "y": y + 0.5})]))
            if busy and job.step > 1 and reading == 3:
                # The same tile again within the reading: told once, as it is at the end.
                F.surface.set_tile(x, y, "concrete")
                bl_world.tiles_changed(F.surface, lua.table_from([lua.table_from({"x": x + 0.5, "y": y + 0.5})]))
                if entity_too:
                    bl_world.touched(paved_chest)
        tick(1)
        msgs += take()
        if not busy and any("tiles" in m for m in of_type(msgs, "chunk") if m["cx"] == 2) and i > 60:
            break
    for _ in range(60):
        tick(1)
        msgs += take()
    send({"t": "budget", "u": 300})
    return msgs, changed, reading


fresh_world()
bl_world = g.package.loaded["scripts.world"]
for w in (0, 1):
    send({"t": "hello", "v": 1, "sid": "bl-pave", "w": w})
    tick(5)
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
for i in range(400):
    paved_chest = spawn("wooden-chest", 64.5 + i % 32, 10.5 + i // 32, force="player")
for entity_too in (False, True):
    msgs, changed, reading = bl_paved(entity_too)
    whole = [i for i, m in enumerate(msgs) if m["t"] == "chunk" and m["cx"] == 2 and "tiles" in m]
    parts = [i for i, m in enumerate(msgs) if m["t"] == "ents" and m["cx"] == 2]
    check(reading >= 4, f"the chunk is read over several ticks: {reading}")
    check(len(whole) == (2 if entity_too else 1), f"tiles alone don't have it read again, a changed building once: {len(whole)} (building: {entity_too})")
    ground, told = {}, {}
    for i, m in enumerate(msgs):
        if i in whole:
            n = 0
            for k in range(0, len(m["tiles"]), 2):
                for _ in range(m["tiles"][k + 1]):
                    ground[(64 + n % 32, n // 32)] = m["tiles"][k]
                    n += 1
        elif m["t"] == "tiles":
            for k in range(0, len(m["l"]), 3):
                at = (m["l"][k], m["l"][k + 1])
                ground[at] = m["l"][k + 2]
                told[at] = told.get(at, 0) + 1
                if len(whole) == 1:
                    check(not whole[0] < i < parts[-1], f"tiles between the chunk's own parts: {i} in {whole[0]}..{parts[-1]}")
    truth = {(64 + x, y): bl_tid[F.surface.get_tile(64 + x, y).name] for y in range(32) for x in range(32)}
    wrong = {at: (ground.get(at), v) for at, v in truth.items() if ground.get(at) != v}
    check(not wrong, f"nothing lost: {len(wrong)} tiles wrong, {list(wrong.items())[:3]}")
    if not entity_too:
        check(set(told) <= set(changed) and all(n == 1 for n in told.values()) and len(told) >= reading,
              f"nothing doubled: {len(changed)} changed, {len(told)} told, most {max(told.values(), default=0)} times")
    F.surface.tiles = lua.table()
