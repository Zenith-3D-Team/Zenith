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
# A fast camera reversal drops and restores a chunk before far_tick's next round.
# The client discarded its copy, so a static snapshot must arrive even with identical contents.
send({"t": "sub", "c": [[2, 0]]})
tick(2)
check(g.storage.f3d.far.sent["1,0"] is None, "far-static: unsubscribe cleared snapshot")
send({"t": "sub", "c": [[1, 0], [2, 0]]})
restored = fs_chunks(190)
check(restored == [(1, 0)], f"far-static: quick return restores dropped chunk only: {restored}")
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
# The client asks for a chunk again (`bfr`): read promptly (`far.wake`), no Lua error, and sent.
F.put_on_belt(fs_b, 1, "copper-plate", 0.5, 920)
take()
send({"t": "bfr", "c": [2, 0]})
bfr_msgs = take()
check(not any("Bridge error" in str(m.get("text", "")) for m in of_type(bfr_msgs, "msg")),
      f"far-static: `bfr` must not raise a bridge Lua error: {bfr_msgs}")
check(g.storage.f3d.far.wake is True and bool(g.storage.f3d.far.dirty["2,0"]) and bool(g.storage.f3d.far.force["2,0"]),
      "far-static: `bfr` marks dirty/force and sets far.wake")
fs_alive()
asked = fs_chunks(10)
check(asked == [(2, 0)], f"far-static: `bfr` reads the chunks the client names promptly: {asked}")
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


# A static chunk crosses the simulation edge. The client's icon shader hides near belts now, but
# walking moves the edge without a new snapshot. Check both payloads via the JSON / --binary runs.
def _far_overlap(static, legacy=False, starts_empty=False, mixed=False, cap_change=False):
    fresh_world()
    sim = lua.eval('package.loaded["scripts.belt_sim"]')
    items = lua.eval('package.loaded["scripts.belt_items"]')
    if legacy:
        sim.option_command("walk_far_fix off")
    hello = {"t": "hello", "v": 1, "sid": "far-overlap", "w": 1, "z": 1, "bl": 1, "bs": 1, "ef": 1}
    send(hello)
    tick(5)
    take()
    # Ten belts in moving range, ten in icon range, same chunk. Force a multi-tick read.
    items.far_belts_per_tick = 3
    coords = [(x, y + 0.5) for x in (40.5, 57.5) for y in range(7, 17)]
    for i, (x, y) in enumerate(coords):
        belt = spawn("transport-belt", x, y, direction=4, force="player")
        F.put_on_belt(belt, 1, "iron-plate", 0.5, 8501 + i)
    # A second chunk stays covered. V2 may warm it once and must not poll it.
    inner = spawn("transport-belt", -20.5, 16.5, direction=4, force="player")
    F.put_on_belt(inner, 1, "iron-plate", 0.5, 8550)
    # Chunk zero starts covered and leaves the square once per westward move.
    edge = spawn("transport-belt", 25.5, 16.5, direction=4, force="player")
    if mixed:
        # Another belt in the same warm chunk already has an item. One lane starts empty.
        sibling = spawn("transport-belt", 22.5, 16.5, direction=4, force="player")
        F.put_on_belt(sibling, 1, "iron-plate", 0.5, 8561)
    if not starts_empty:
        F.put_on_belt(edge, 1, "iron-plate", 0.5, 8551)
    send({"t": "sub", "c": [[-1, 0], [0, 0], [1, 0]]})
    send({"t": "focus", "x": fixed(0.5), "y": fixed(16), "r": 128})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0, "st": int(static)})
    tick(32)
    take()
    check(sim.covered() and sim.covered()[3] == 48, "far overlap: near coverage established before bfar")
    send({"t": "bfar", "r": 200, "n": 48, "m": 0, "st": int(static)})
    shots = []
    progress = []
    for i in range(24):
        # Automatic changes the near item cap while the visible chunk is only partway read.
        if cap_change and i in (2, 4, 6, 8):
            send({"t": "bfar", "r": 200, "n": 48, "m": 6000 - 100 * i, "st": 1})
        tick()
        shots += of_type(take(), "bfar")
        cur = g.storage.f3d.far.cur
        done = sum(20 if msg["cx"] == 1 else 1 for msg in shots)
        progress.append(done + (cur.i - 1 if cur else 0))
    warm = [(msg["cx"], msg["l"][::5]) for msg in shots if msg["cx"] != 1]
    check(shots and shots[0]["cx"] == 1, "far overlap: visible straddler before hidden snapshots")
    if cap_change:
        check(progress[8] >= 20 and all(a <= b for a, b in zip(progress, progress[1:])),
              f"far overlap: cap changes keep the in-flight snapshot and its budget: {progress}")
        return
    if mixed:
        initial = sorted(x for cx, xs in warm if cx == 0 for x in xs)
        expected = [fixed(22.5)] if starts_empty else [fixed(22.5), fixed(25.5)]
        check(initial == expected, f"far overlap: mixed warm snapshot before exit: {initial}")
        if starts_empty:
            F.put_on_belt(edge, 1, "iron-plate", 0.5, 8551)
        F.put_on_belt(sibling, 2, "iron-plate", 0.5, 8562)
        send(hello)
        check(fs_chunks(185) == [], "far overlap: no hidden retry while covered")
        send({"t": "focus", "x": fixed(-30), "y": fixed(16), "r": 128})
        returned = []
        for _ in range(185):
            tick()
            for msg in of_type(take(), "bfar"):
                if msg["cx"] == 0:
                    returned.append(sorted((x, bool(a), bool(b)) for x, a, b in zip(
                        msg["l"][::5], msg["l"][3::5], msg["l"][4::5])))
        check(returned == [[(fixed(22.5), True, True), (fixed(25.5), True, False)]],
              f"far overlap: retry partial warm chunk once on exposure, empty belt={starts_empty}: {returned}")
        stamp = g.storage.f3d.far.done["0,0"]
        send(hello)
        check(fs_chunks(185) == [] and stamp and g.storage.f3d.far.done["0,0"] == stamp,
              "far overlap: exposed partial chunk stays static after retry")
        return
    if starts_empty:
        check(warm == [(-1, [fixed(-20.5)])], "far overlap: empty hidden belt sends no icons")
        F.put_on_belt(edge, 1, "iron-plate", 0.5, 8551)
        send({"t": "focus", "x": fixed(-30), "y": fixed(16), "r": 128})
        returned = fs_chunks(185)
        check(returned == [(0, 0)], f"far overlap: initially empty hidden belt populated on first exit: {returned}")
        return
    check(sorted(warm) == ([(-1, [fixed(-20.5)]), (0, [fixed(25.5)])] if static and not legacy else []),
          f"far overlap: V2 covered lanes ready before first move, no prefetch in legacy modes: {warm}")
    shots = [msg for msg in shots if msg["cx"] == 1]
    check(len(shots) == 1 and progress[-1] == 20 + len(warm) and all(0 <= b - a <= 3 for a, b in zip([0] + progress, progress)),
          f"far overlap: one snapshot within 3 belts per tick, progress={progress}")
    lanes = shots[-1]["l"] if shots else []
    actual = set(zip(lanes[::5], lanes[1::5]))
    expected = {(fixed(x), fixed(y)) for x, y in coords if (static and not legacy) or x > 48}
    check(actual == expected, f"far static={static}: {len(actual)}/{len(expected)} belts cached at handoff")
    if not static or legacy:
        return
    first = g.storage.f3d.far.done["1,0"]
    exits = []
    for step, x in enumerate((-30, 0.5, -30, 0.5, -30)):
        send(hello)
        send({"t": "focus", "x": fixed(x), "y": fixed(16), "r": 128})
        if step == 3:
            # Build while covered. Its pending update must survive until the next exit.
            added = spawn("transport-belt", 24.5, 16.5, direction=4, force="player")
            F.put_on_belt(added, 1, "iron-plate", 0.5, 8552)
            lua.eval('package.loaded["scripts.tracker"]').added(added)
        for _ in range(185):
            tick()
            for msg in of_type(take(), "bfar"):
                if msg["cx"] == 0:
                    exits.append((step, sorted(msg["l"][::5])))
                else:
                    shots.append(msg)
        check(sim.covered() and sim.covered()[1] == x, f"far overlap: simulation reaches {x}")
    check(exits == [(3, [fixed(24.5), fixed(25.5)])],
          f"far overlap: quiet on every exit, refresh before exposing covered build: {exits}")
    check(len(shots) == 1 and g.storage.f3d.far.done["1,0"] == first,
          "far overlap: walking back and forth does not poll the static chunk")


_far_overlap(True)
_far_overlap(True, starts_empty=True)
_far_overlap(True, starts_empty=True, mixed=True)
_far_overlap(True, mixed=True)
_far_overlap(True, cap_change=True)
_far_overlap(False)
_far_overlap(True, legacy=True)


# Walking V2 must cover the unsimulated band even above the walk_near threshold.
fresh_world()
send({"t": "hello", "v": 1, "sid": "edge-coverage", "w": 1, "z": 1, "bl": 1, "bs": 1, "ef": 1})
tick(5)
take()
edge_belt = spawn("transport-belt", 110.5, 16.5, direction=4, force="player")
F.put_on_belt(edge_belt, 1, "copper-plate", 0.5, 8620)
send({"t": "sub", "c": [[3, 0]]})
send({"t": "focus", "x": fixed(0.5), "y": fixed(16), "r": 256})
send({"t": "bfar", "r": 0, "n": 192, "m": 0, "st": 1})
tick(40)
take()
# Hold the scan ahead of actual loading for a far round. The chunk is too far
# inside the requested radius for prefetch, but visible outside the loaded area.
restore_edge_coverage = lua.execute("""
local sim = package.loaded["scripts.belt_sim"]
local covered = sim.covered
sim.covered = function()
  local b = storage.f3d.bs
  local sq, scan, thin, cut = b.sq, b.scan, b.thin, b.cut
  b.sq, b.scan, b.thin, b.cut = {0.5, 16, 96}, {r = 192}, nil, nil
  local c = covered()
  b.sq, b.scan, b.thin, b.cut = sq, scan, thin, cut
  return c
end
return function() sim.covered = covered end
""")
send({"t": "bfar", "r": 320, "n": 192, "m": 0, "st": 1})
edge_shots = []
for _ in range(80):
    tick()
    edge_shots += of_type(take(), "bfar")
check([msg["l"][0] for msg in edge_shots if msg["l"]] == [fixed(110.5)],
      f"V2 moving edge: the loaded radius is 96, a visible lane at 110 needs a snapshot before scan reaches 192: {edge_shots}")
restore_edge_coverage()

# Regression checks:
# 1) drop_sub cancels in-flight far.cur for the unsubscribed chunk and clears edge.partial/force.
# 2) set_far preserves far.dirty for any cancelled far.cur when edge is active.
# 3) warm chunk with single empty lane (#l > 0 and not clipped) does NOT set cur.retry_on_exit.
fresh_world()
send({"t": "hello", "v": 1, "sid": "far-reg", "w": 1, "z": 1, "bl": 1, "bs": 1, "ef": 1,
      **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(5)
take()
# Single-lane-populated belt at x=80.5 (chunk 2,0) in warm margin of focus=0, r=96 -> #l > 0, no clip, must NOT set retry_on_exit.
b_reg1 = spawn("transport-belt", 80.5, 16.5, direction=4, force="player")
F.put_on_belt(b_reg1, 1, "iron-plate", 0.5, 9901)
b_reg2 = spawn("transport-belt", 160.5, 16.5, direction=4, force="player")
F.put_on_belt(b_reg2, 1, "copper-plate", 0.5, 9902)
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0], [5, 0]]})
send({"t": "focus", "x": fixed(0.5), "y": fixed(16.0), "r": 96})
send({"t": "bfar", "r": 256, "n": 96, "m": 0, "st": 1})
tick(12)
take()
# Cancel far.cur via set_far while warm edge active -> dirty[cur.key] must be set; drop_sub cancels cur.
cur_cancel = lua.eval("""function()
  local s = storage.f3d
  s.far = s.far or { queue = {}, next = 1, sent = {}, empty = {}, done = {}, dirty = {}, inside = {}, straddle = {}, force = {} }
  s.far.edge = { tick = game.tick, x = 0, y = 16, r = 96, partial = { ["5,0"] = {160, 16, 160, 16} } }
  s.far.cur = { key = "5,0", c = {5, 0}, belts = {}, i = 1, l = {}, counts = {}, piles = {} }
  package.loaded["scripts.belt_items"].set_far({ r = 200, n = 96, st = 1 })
  local dirty_set = s.far.dirty["5,0"] == true and s.far.cur == nil
  s.far.cur = { key = "5,0", c = {5, 0}, belts = {}, i = 1, l = {}, counts = {}, piles = {} }
  s.far.dirty["5,0"] = true
  s.far.edge.partial["5,0"] = {160, 16, 160, 16}
  return dirty_set
end""")()
check(cur_cancel is True, "set_far cancels active far.cur and preserves far.dirty[cur.key] when edge active")
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
drop_state = lua.eval("""function()
  local far = storage.f3d.far
  return {
    cur_nil = far.cur == nil,
    dirty_nil = far.dirty["5,0"] == nil,
    partial_nil = (far.edge and far.edge.partial and far.edge.partial["5,0"]) == nil,
  }
end""")()
check(bool(drop_state["cur_nil"]) and bool(drop_state["dirty_nil"]) and bool(drop_state["partial_nil"]),
      f"drop_sub clears far.cur, far.dirty, and far.edge.partial for dropped chunk: {dict(drop_state)}")
# Single-lane warm chunk at [2,0] (x=80.5): after warm read finishes, far.done["2,0"] should be a tick number (> 0), not false!
b_reg_done = lua.eval("""function()
  local far = storage.f3d.far
  return far.done["2,0"]
end""")()
check(isinstance(b_reg_done, int) and b_reg_done > 0,
      f"warm chunk with #l > 0 and single empty lane does not set retry_on_exit (far.done[2,0]={b_reg_done!r})")
b_reg1.destroy()
b_reg2.destroy()

# 4) Non-static bfar (no `st` or `bfar_rounds on`) keeps FAR_ROUND_TICKS (180) cadence and must NOT set far.wake
#    on subscribe, subscribe_square, or tracker edits; static (`st=1`) DOES wake promptly on re-subscribe.
fresh_world()
send({"t": "hello", "v": 1, "sid": "far-wake-gate", "w": 1, "z": 1,
      **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(5)
take()
wk_perf = lua.eval('package.loaded["scripts.perf"]')
wk_tracker = lua.eval('package.loaded["scripts.tracker"]')
wk_b = spawn("transport-belt", 40.5, 10.5, direction=4, force="player")
F.put_on_belt(wk_b, 1, "iron-plate", 0.5, 9951)
send({"t": "sub", "c": [[0, 0], [1, 0]]})
send({"t": "bfar", "r": 200})
check(len(fs_chunks(10)) == 1, "far-wake-gate: initial non-static bfar sends chunk (1,0)")
tick(10)
take()
send({"t": "sub", "c": [[0, 0]]})
tick(2)
send({"t": "sub", "c": [[0, 0], [1, 0]]})
check(g.storage.f3d.far.wake is None and fs_chunks(20) == [],
      "far-wake-gate: non-static subscribe does not set far.wake or break 180-tick round cadence")
send({"t": "sub", "o": [0, 0], "r": 1, "w": [[0, 0, 1]]})
tick(2)
send({"t": "sub", "o": [0, 0], "r": 1, "w": [[0, 0, 2]]})
check(g.storage.f3d.far.wake is None and fs_chunks(20) == [],
      "far-wake-gate: non-static subscribe_square does not set far.wake or wake early")
wk_b2 = spawn("transport-belt", 41.5, 10.5, direction=4, force="player")
wk_tracker.added(wk_b2)
check(g.storage.f3d.far.wake is None and fs_chunks(20) == [],
      "far-wake-gate: non-static tracker edit does not set far.wake or wake early")
# Even with st=1, bfar_rounds=on obeys round cadence without waking early.
wk_perf.command("bfar_rounds on")
send({"t": "bfar", "r": 200, "st": 1})
check(len(fs_chunks(10)) == 1, "far-wake-gate: bfar_rounds on initial round sends (1,0)")
send({"t": "sub", "c": [[0, 0]]})
tick(2)
send({"t": "sub", "c": [[0, 0], [1, 0]]})
check(g.storage.f3d.far.wake is None and fs_chunks(20) == [],
      "far-wake-gate: bfar_rounds on does not set far.wake or wake early on re-subscribe")
wk_perf.command("bfar_rounds default")
# Static (`st=1`, bfar_rounds off) wakes promptly on re-subscribe instead of waiting 180 ticks.
send({"t": "bfar", "r": 200, "st": 1})
fs_chunks(10)
send({"t": "sub", "c": [[0, 0]]})
tick(2)
send({"t": "sub", "c": [[0, 0], [1, 0]]})
check(g.storage.f3d.far.wake is True and fs_chunks(10) == [(1, 0)],
      "far-wake-gate: static subscribe wakes far_tick promptly without waiting 180 ticks")
wk_b2.destroy()
wk_b.destroy()

# 5) `bfr` (M.far_request) coverage: static & dynamic modes, nil/zero guards, and first-visit / reversal / re-entry.
fresh_world()
bfr_hello = {"t": "hello", "v": 1, "sid": "bfr-suite", "w": 1, "z": 1, "bl": 1, "bs": 1, "ef": 1,
             **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send(bfr_hello)
tick(5)
take()
bfr_perf = lua.eval('package.loaded["scripts.perf"]')
bfr_sim = lua.eval('package.loaded["scripts.belt_sim"]')
bfr_items = lua.eval('package.loaded["scripts.belt_items"]')
bfr_b1 = spawn("transport-belt", 40.5, 16.5, direction=4, force="player")
bfr_b2 = spawn("transport-belt", 50.5, 16.5, direction=4, force="player")
bfr_b3 = spawn("transport-belt", 70.5, 16.5, direction=4, force="player")
F.put_on_belt(bfr_b1, 1, "iron-plate", 0.5, 9701)
F.put_on_belt(bfr_b2, 1, "copper-plate", 0.5, 9702)
F.put_on_belt(bfr_b3, 1, "iron-plate", 0.5, 9703)
send({"t": "sub", "c": [[0, 0], [1, 0], [2, 0]]})
send({"t": "focus", "x": fixed(0.5), "y": fixed(16.0), "r": 48})
send({"t": "bfar", "r": 256, "n": 48, "m": 0, "st": 1})

# First visit: complete boundary chunk (1, 0) and far chunk (2, 0) delivered promptly without errors.
bfr_first_msgs = []
for _ in range(25):
    tick()
    bfr_first_msgs += take()
check(not any("Bridge error" in str(m.get("text", "")) for m in of_type(bfr_first_msgs, "msg")),
      f"bfr first visit: zero Bridge errors: {bfr_first_msgs}")
bfr_first = {m["cx"]: sorted(m["l"][::5]) for m in of_type(bfr_first_msgs, "bfar")}
check(bfr_first.get(1) == [fixed(40.5), fixed(50.5)] and bfr_first.get(2) == [fixed(70.5)],
      f"bfr first visit: boundary and far chunks sent complete: {bfr_first}")

# Static `bfr` with unchanged contents must force re-read and wake promptly without waiting 180 ticks.
tick(10)
take()
send({"t": "bfr", "c": [2, 0]})
bfr_err1 = of_type(take(), "msg")
check(not any("Bridge error" in str(m.get("text", "")) for m in bfr_err1),
      f"bfr static: zero Lua/Bridge errors: {bfr_err1}")
check(g.storage.f3d.far.wake is True and bool(g.storage.f3d.far.dirty["2,0"])
      and g.storage.f3d.far.done["2,0"] is None and bool(g.storage.f3d.far.force["2,0"]),
      "bfr static: sets dirty, clears done, sets force and far.wake")
check(fs_chunks(10) == [(2, 0)], "bfr static: forces re-send promptly even when contents unchanged")

# Reversal: walk east toward boundary, then reverse west and issue `bfr` for (1, 0); no blank/double-drawn frames.
send({"t": "focus", "x": fixed(36.0), "y": fixed(16.0), "r": 48})
for _ in range(20):
    tick()
    take()
F.put_on_belt(bfr_b1, 2, "copper-plate", 0.5, 9704)
send({"t": "focus", "x": fixed(0.5), "y": fixed(16.0), "r": 48})
for _ in range(10):
    tick()
    take()
send({"t": "bfr", "c": [1, 0]})
bfr_rev_errs = of_type(take(), "msg")
check(not any("Bridge error" in str(m.get("text", "")) for m in bfr_rev_errs),
      f"bfr reversal: zero Lua/Bridge errors: {bfr_rev_errs}")
check(g.storage.f3d.far.wake is True and bool(g.storage.f3d.far.edge and g.storage.f3d.far.edge.changed),
      "bfr reversal: wakes far_tick and marks edge.changed")
bfr_rev = []
for _ in range(10):
    tick()
    bfr_rev += of_type(take(), "bfar")
rev_c1 = [m for m in bfr_rev if m["cx"] == 1]
check(len(rev_c1) == 1 and sorted(rev_c1[0]["l"][::5]) == [fixed(40.5), fixed(50.5)],
      f"bfr reversal: single prompt snapshot for boundary chunk (1,0) with no blank/duplicate frames: {rev_c1}")

# Re-entry: walk east so (1, 0) enters near coverage, mutate lane inside, then walk west to exit again.
send(bfr_hello)
send({"t": "focus", "x": fixed(60.0), "y": fixed(16.0), "r": 48})
for _ in range(40):
    tick()
    take()
check(bool(g.storage.f3d.far.inside["1,0"]), "bfr re-entry: chunk (1,0) enters near coverage")
F.put_on_belt(bfr_b2, 2, "iron-plate", 0.5, 9705)
send({"t": "focus", "x": fixed(-30.0), "y": fixed(16.0), "r": 48})
bfr_reexit = []
for _ in range(40):
    tick()
    bfr_reexit += of_type(take(), "bfar")
c1_exit = [m for m in bfr_reexit if m["cx"] == 1]
c1_exit_lanes = {m_x: (m_a > 0, m_b > 0) for m_x, m_a, m_b in zip(
    c1_exit[0]["l"][::5], c1_exit[0]["l"][3::5], c1_exit[0]["l"][4::5])} if c1_exit else {}
check(not g.storage.f3d.far.inside["1,0"] and len(c1_exit) == 1
      and c1_exit_lanes == {fixed(40.5): (True, True), fixed(50.5): (True, True)},
      f"bfr re-entry: exiting after re-entry refreshes (1,0) once cleanly: {c1_exit}")

# Dynamic `bfr` (`st` omitted AND `bfar_rounds on`): zero Lua errors, sets dirty/force, keeps wake nil & 180-tick cadence.
send({"t": "focus", "x": fixed(0.5), "y": fixed(16.0), "r": 48})
send({"t": "bfar", "r": 256, "n": 48, "m": 0})
fs_chunks(15)
check(g.storage.f3d.far.started is not None, "bfr dynamic: initial dynamic round runs")
tick(5)
take()
send({"t": "bfr", "c": [2, 0]})
bfr_dyn_errs = of_type(take(), "msg")
check(not any("Bridge error" in str(m.get("text", "")) for m in bfr_dyn_errs),
      f"bfr dynamic (st=0): zero Lua/Bridge errors: {bfr_dyn_errs}")
check(g.storage.f3d.far.wake is None and bool(g.storage.f3d.far.dirty["2,0"]) and bool(g.storage.f3d.far.force["2,0"]),
      "bfr dynamic (st=0): sets dirty/force without setting far.wake")
check(fs_chunks(20) == [], "bfr dynamic (st=0): preserves 180-tick cadence without waking early")
check((2, 0) in fs_chunks(190), "bfr dynamic (st=0): refreshes forced chunk on next round")

bfr_perf.command("bfar_rounds on")
send({"t": "bfar", "r": 256, "n": 48, "m": 0, "st": 1})
fs_chunks(15)
send({"t": "bfr", "c": [2, 0]})
bfr_rnd_errs = of_type(take(), "msg")
check(not any("Bridge error" in str(m.get("text", "")) for m in bfr_rnd_errs),
      f"bfr dynamic (bfar_rounds on): zero Lua/Bridge errors: {bfr_rnd_errs}")
check(g.storage.f3d.far.wake is None and fs_chunks(20) == [] and (2, 0) in fs_chunks(190),
      "bfr dynamic (bfar_rounds on): keeps far.wake nil and refreshes on next round")
bfr_perf.command("bfar_rounds default")

# Guards: `far_r == 0` keeps far.wake nil; nil `storage.f3d` does not crash M.far_request.
send({"t": "bfar", "r": 0, "n": 48, "m": 0, "st": 1})
send({"t": "bfr", "c": [2, 0]})
bfr_zero_errs = of_type(take(), "msg")
check(not any("Bridge error" in str(m.get("text", "")) for m in bfr_zero_errs) and g.storage.f3d.far.wake is None,
      f"bfr far_r=0: zero Lua errors and far.wake stays nil: {bfr_zero_errs}")
nil_guard_ok = lua.eval("""function()
  local saved = storage.f3d
  storage.f3d = nil
  local ok = pcall(package.loaded["scripts.belt_items"].far_request, { c = { 2, 0 } })
  storage.f3d = saved
  return ok
end""")()
check(nil_guard_ok is True, "bfr nil storage.f3d: far_request returns cleanly without Lua error")
bfr_b3.destroy()
bfr_b2.destroy()
bfr_b1.destroy()
