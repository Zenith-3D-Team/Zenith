# --- far-static: far belt icons as static snapshots ------------------------------------------------------
# A client that says `bfar` st 1 gets each far chunk's lanes once; the chunk is read again only when a belt in
# it is built, removed, rotated or upgraded, when the client asks (`bfr`), or by the slow safety refresh
# (`/f3d-perf bfar_safety`). `/f3d-perf bfar_rounds on`: every round, sent whenever its counts changed, as before.

fresh_world()
send({"t": "hello", "v": 1, "sid": "fs1", "w": 1})
tick(10)
take()
fs_perf = lua.eval('package.loaded["scripts.perf"]')
fs_tracker = lua.eval('package.loaded["scripts.tracker"]')
fs_a = spawn("transport-belt", 40.5, 10.5, force="player")
fs_b = spawn("transport-belt", 70.5, 4.5, force="player")
F.put_on_belt(fs_a, 1, "iron-plate", 0.5, 901)
F.put_on_belt(fs_b, 2, "iron-plate", 0.5, 902)
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
send({"t": "bfar", "r": 200, "n": 16, "m": 0, "st": 1})
tick(3)


def fs_chunks(n):
    out = []
    for _ in range(n):
        tick()
        out += [(m["cx"], m["cy"]) for m in of_type(take(), "bfar")]
    return out


def fs_alive():
    send({"t": "hello", "v": 1, "sid": "fs1", "w": 1})  # keep-alive (a hello keeps the client and its far state)


first = fs_chunks(200)
check(sorted(set(first)) == [(1, 0), (2, 0)], f"far-static: one first snapshot per chunk: {first}")
# Items moving on (counts changing) don't make a static chunk read or sent again, round after round.
fs_skipped0 = lua.eval('package.loaded["scripts.belt_items"]').counts.far_skipped
quiet = []
for i in range(4):
    F.put_on_belt(fs_a, 2, "copper-plate", 0.25, 910 + i)
    fs_alive()
    quiet += fs_chunks(190)
check(quiet == [] and lua.eval('package.loaded["scripts.belt_items"]').counts.far_skipped > fs_skipped0,
      f"far-static: a standing view sends no bfar for minutes though the lanes changed: {quiet}")
# A belt built in a far chunk: that chunk alone is read and sent again (with what its lanes carry now).
fs_new = spawn("transport-belt", 41.5, 10.5, force="player")
fs_tracker.added(fs_new)
fs_alive()
built = fs_chunks(200)
check(built == [(1, 0)], f"far-static: building a belt in a far chunk re-sends that chunk only: {built}")
fs_alive()
check(fs_chunks(200) == [], "far-static: and then it is quiet again")
# A belt rotated or removed marks its chunk too (tracker.listeners).
fs_tracker.rotated(fs_new)
fs_alive()
fs_marked = bool(g.storage.f3d.far.dirty["1,0"])
fs_chunks(200)
check(fs_marked and not g.storage.f3d.far.dirty["1,0"], "far-static: a rotation marks the chunk, read again next round")
# The client asks for a chunk again (`bfr`): read and, as its lanes changed, sent.
F.put_on_belt(fs_b, 1, "copper-plate", 0.5, 920)
send({"t": "bfr", "c": [2, 0]})
fs_alive()
asked = fs_chunks(200)
check(asked == [(2, 0)], f"far-static: `bfr` reads the chunks the client names again: {asked}")
# The safety refresh: a snapshot older than bfar_safety seconds is read again, a few chunks a round.
fs_perf.command("bfar_safety=5")
F.put_on_belt(fs_a, 1, "copper-plate", 0.25, 930)
fs_alive()
safe = fs_chunks(200) + fs_chunks(200)
fs_alive()
safe += fs_chunks(200)
check((1, 0) in safe, f"far-static: the safety refresh reads a chunk again after bfar_safety seconds: {safe}")
fs_perf.command("bfar_safety 0")
F.put_on_belt(fs_b, 1, "copper-plate", 0.75, 931)
fs_alive()
off = fs_chunks(400)
check(off == [], f"far-static: bfar_safety 0 turns the safety refresh off: {off}")
check(fs_perf.number("bfar_safety")[0] == 0, "far-static: /f3d-perf takes name=value and name value")
fs_perf.command("bfar_safety default")
# bfar_rounds on: as before, every round, and a chunk whose lanes changed is sent.
fs_perf.command("bfar_rounds on")
fs_alive()
fs_chunks(200)
F.put_on_belt(fs_a, 2, "iron-plate", 0.75, 940)
fs_alive()
rounds = fs_chunks(200)
check(rounds == [(1, 0)], f"far-static: bfar_rounds on polls in rounds again (changed chunk sent): {rounds}")
fs_perf.command("bfar_rounds default")
# A client without st (an older one, or --far-static=off) keeps the rounds.
send({"t": "bfar", "r": 200, "n": 16, "m": 0})
fs_alive()
fs_chunks(200)
F.put_on_belt(fs_b, 2, "iron-plate", 0.25, 950)
fs_alive()
old = fs_chunks(200)
check(old == [(2, 0)], f"far-static: a client without st gets the rounds as before: {old}")
