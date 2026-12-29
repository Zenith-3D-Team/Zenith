# Bridge test slice 99_map_planning.py
# Planning on the 2D map (Nauvis map-planning): the planning commands with a surface of their own (`si`: ghosts only, no
# reach, refused where the force may not look); marking, upgrading, copying and undoing over big areas in slices under the
# work budget (area_jobs.lua), only what the force sees now, each one undo; and a drag of ghosts as one undo (history.lua).

MP_HELLO = {"t": "hello", "v": 1, "sid": "mp", "w": 1, "ha": 1, "clp": 1}
fresh_world()
send(MP_HELLO)
tick(30)
mp_msgs = take()
mp_eid = {rec[1]: rec[0] for m in of_type(mp_msgs, "protos") for rec in m["l"]}
mp_welcome = of_type(mp_msgs, "welcome")
check(mp_welcome and mp_welcome[0].get("psi") == 1, f"the welcome says the planning commands take a surface: {mp_welcome}")
mp_me = g.storage.f3d.puppet
mp_perf = g.package.loaded["scripts.perf"]
mp_jobs = g.package.loaded["scripts.area_jobs"]
mp_history = g.package.loaded["scripts.history"]
mp_marked = lua.eval("function(e) return F.decon_marks[e] == true end")
mp_running = lua.eval("function() return storage.f3d.area_jobs and #storage.f3d.area_jobs or 0 end")
mp_inventories = lua.eval("function() return F.script_inventories or 0 end")
for mp_cx in range(27, 50):
    for mp_cy in range(27, 50):
        F.charted[f"{mp_cx},{mp_cy}"] = True
        if mp_cx < 45:  # charted further east, but nobody looks there
            F.visible[f"player 1,{mp_cx},{mp_cy}"] = True


def mp_area(x1, y1, x2, y2):
    return {"x1": fixed(x1), "y1": fixed(y1), "x2": fixed(x2), "y2": fixed(y2)}


def mp_finish(limit=4000, hello=None):
    hello = hello or MP_HELLO
    n = 0
    send(hello)
    while mp_running() and n < limit:
        tick(1)
        n += 1
        if n % 60 == 0:
            send(hello)
    tick(1)
    return n


def mp_decon(*spot, **more):
    send({"t": "decon", "i": 0, "cancel": 0, "si": 1, **mp_area(*spot), **more})


# --- a forest far from the character, never streamed: 400 trees over 7 x 7 chunks ---------------------------------------
mp_trees = [spawn("tree-01", 900.5 + 10 * i, 900.5 + 10 * j) for i in range(20) for j in range(20)]
mp_wall = spawn("stone-furnace", 1000, 1004, force="player")
mp_out = spawn("tree-01", 1200.5, 1000.5)
mp_history.scratch()  # (the bridge's own, made the first time it is needed and kept)
mp_had = mp_inventories()
take()
lua.execute("F.decon_modes = nil")
mp_decon(890, 890, 1100, 1100)
tick(1)
mp_first = sum(1 for e in mp_trees if mp_marked(e))
mp_ticks = mp_finish()
mp_all = take()
mp_hist = of_type(mp_all, "hist")
check(all(mp_marked(e) for e in mp_trees) and mp_marked(mp_wall) and not mp_marked(mp_out),
      f"Alt+D and a drag over a forest on the map marks it: {sum(1 for e in mp_trees if mp_marked(e))} of {len(mp_trees)} trees")
check(mp_first < len(mp_trees) and mp_ticks >= 1, f"a chunk at a time, not all in one tick: {mp_first} after the first, {mp_ticks} ticks more")
check(len(mp_hist) == 2 and mp_hist[0]["n"] == 0 and "again" not in mp_hist[0] and mp_hist[1].get("again") == 1
      and mp_hist[0]["h"] == mp_hist[1]["h"] and mp_hist[1]["what"] == "deconstruction" and mp_hist[1]["n"] == len(mp_trees) + 1,
      f"one undo entry, told as it begins and again with its count: {mp_hist}")
check(mp_inventories() == mp_had, "the planner's copy goes with the drag")
check([int(v) for v in F.decon_modes.values()] == [2], f"tiles aren't taken where the drag holds anything else, as Factorio's normal mode: {list(F.decon_modes.values())}")
check(not texts(mp_all), f"nothing refused: {texts(mp_all)}")
send({"t": "undo", "h": mp_hist[-1]["h"]})
tick(1)
mp_left = sum(1 for e in mp_trees if mp_marked(e))
mp_finish()
check(0 < mp_left < len(mp_trees) and not any(mp_marked(e) for e in mp_trees) and not mp_marked(mp_wall),
      f"undo takes every mark away, some at a time: {mp_left} left after a tick")
send({"t": "redo", "h": mp_hist[-1]["h"]})
mp_finish()
check(all(mp_marked(e) for e in mp_trees), "redo puts them back")
take()

# A cancelled part: those marks go, the rest stay.
mp_decon(890, 890, 995, 1100, cancel=1)
mp_finish()
mp_h = of_type(take(), "hist")
mp_left = [e for e in mp_trees if mp_marked(e)]
check(len(mp_left) == 200 and mp_h and mp_h[-1]["what"] == "cancel deconstruction" and mp_h[-1]["n"] == 200,
      f"Shift+drag over part of it: {len(mp_left)} still marked, {mp_h}")
mp_decon(890, 890, 1100, 1100, cancel=1)
mp_finish()
take()

# Undone while it still runs: it stops, and nothing it marked stays. What was done meanwhile doesn't come twice.
mp_decon(890, 890, 1100, 1100)
tick(1)
mp_h = of_type(take(), "hist")
mp_part = sum(1 for e in mp_trees if mp_marked(e))
if mp_h:
    send({"t": "undo", "h": mp_h[-1]["h"]})
mp_finish()
check(mp_h and 0 < mp_part < len(mp_trees) and not any(mp_marked(e) for e in mp_trees) and not mp_running(),
      f"undo in the middle of it stops it: {mp_part} were marked, {sum(1 for e in mp_trees if mp_marked(e))} are now")
take()
for mp_new in (True, False):
    mp_hello = {**MP_HELLO, "ha": 1 if mp_new else 0}
    send(mp_hello)
    mp_decon(890, 890, 1100, 1100)
    send({"t": "build", "item": "wooden-chest", "x": fixed(1150.5), "y": fixed(1160.5), "d": 0, "si": 1, "st": 900 + mp_new})
    mp_finish(hello=mp_hello)
    mp_h = of_type(take(), "hist")
    mp_again = [h["h"] for h in mp_h if h.get("again")]
    check(len({h["h"] for h in mp_h}) == 2 and mp_again == ([min(h["h"] for h in mp_h)] if mp_new else []),
          f"a ghost placed meanwhile: the drag's count comes again {'marked so' if mp_new else 'not at all to a client that would take it for new'}: {mp_h}")
    for mp_one in sorted({h["h"] for h in mp_h}, reverse=True):
        send({"t": "undo", "h": mp_one})
    mp_finish()
    check(not any(mp_marked(e) for e in mp_trees), "and both are undone in their order")
send(MP_HELLO)
take()

# Shift+drag over part of what is still being marked waits its turn: that part ends without marks.
mp_decon(890, 890, 1100, 1100)
mp_decon(1050, 1050, 1100, 1100, cancel=1)
mp_finish()
check(not any(mp_marked(e) for e in mp_trees if e.position.x > 1050 and e.position.y > 1050) and mp_marked(mp_trees[0]),
      "marks cancelled while the drag still runs stay cancelled")
mp_decon(890, 890, 1100, 1100, cancel=1)
mp_finish()
take()

# While a long undo runs, what lies elsewhere goes at once; what lies on the same ground waits for it.
mp_decon(890, 890, 1100, 1100)
mp_decon(1195, 995, 1205, 1005)
send({"t": "build", "item": "wooden-chest", "x": fixed(1170.5), "y": fixed(1160.5), "d": 0, "si": 1, "st": 905})
mp_finish()
mp_h = {h["what"] + str(h["n"]): h["h"] for h in of_type(take(), "hist")}
mp_chest_there = lua.eval("""function() for _, e in ipairs(F.surface.entities) do
  if e.name == "entity-ghost" and e.position.x == 1170.5 and e.position.y == 1160.5 then return true end end return false end""")
check(mp_marked(mp_out) and mp_chest_there() and "deconstruction401" in mp_h and "blueprint1" in mp_h, f"a forest, a tree and a ghost, an undo each: {mp_h}")
send({"t": "undo", "h": mp_h.get("deconstruction401", 0)})
send({"t": "undo", "h": mp_h.get("blueprint1", 0)})
send({"t": "undo", "h": mp_h.get("deconstruction1", 0)})
mp_decon(899, 899, 902, 902)
tick(1)
check(any(mp_marked(e) for e in mp_trees[1:]) and mp_running() == 2 and not mp_chest_there() and not mp_marked(mp_out),
      f"a ghost and a tree elsewhere are undone while the long undo still runs: {mp_running()} running, {mp_chest_there()} {mp_marked(mp_out)}")
mp_finish()
check([e.position.x for e in mp_trees if mp_marked(e)] == [900.5] and mp_marked(mp_trees[0]), "a drag over the same ground is made when the undo is done, and stays")
mp_decon(899, 899, 902, 902, cancel=1)
mp_finish()
take()
# Two drags that don't meet go on side by side; an undo of a team that is gone doesn't stay for ever.
mp_west = [e for e in mp_trees if e.position.x < 990]
mp_decon(890, 890, 990, 1100)
mp_decon(1010, 890, 1100, 1100)
tick(1)
check(0 < sum(1 for e in mp_west if mp_marked(e)) < len(mp_west) and any(mp_marked(e) for e in mp_trees if e.position.x > 1010),
      "two drags apart from each other take turns")
mp_finish()
mp_decon(890, 890, 1100, 1100, cancel=1)
mp_finish()
take()
mp_gone = lua.eval("""function()
  local list = {}
  for i = 1, 400 do list[i] = { e = { valid = false } } end
  storage.f3d.area_jobs = { { kind = "reverse", back = true, at = 1, entry = { what = "deconstruction", force = "gone", list = list, tiles = {} } } }
end""")
mp_gone()
mp_ticks = mp_finish(limit=30)
check(not mp_running() and mp_ticks < 30, f"an undo of a force that is gone is let go: {mp_ticks} ticks")
# A strip next to nothing wide lies in many chunks: not small.
check(mp_jobs.small(lua.table_from([[900, 900], [960, 960]], recursive=True)) and not mp_jobs.small(lua.table_from([[900, 900], [900.5, 5000]], recursive=True)),
      "a strip half a tile wide over a hundred chunks isn't a small area")

# Nothing but ground in the drag: a second round looks for tiles alone, and takes those that can be taken up.
for mp_x in range(1300, 1304):
    F.surface.set_tile(mp_x, 1300, "concrete")
lua.execute("F.decon_modes = nil")
mp_decon(1250, 1250, 1400, 1400)
mp_finish()
mp_h = of_type(take(), "hist")
check([int(v) for v in F.decon_modes.values()] == [2, 3], f"a drag over tiles alone goes round again for them: {list(F.decon_modes.values())}")
check(len(mp_h) == 2 and mp_h[1]["n"] == 0 and mp_h[1].get("again") == 1 and not g.storage.f3d.hist.entries[mp_h[0]["h"]],
      f"(the stand-in marks no tiles by area) nothing came of it, so the entry is taken back: {mp_h}")
check(mp_history.decon_snapshot(lua.table_from({"force": g.game.forces.player}), F.surface,
                                lua.table_from([[1290, 1290], [1310, 1310]], recursive=True), False)["by_hand"] is False,
      "the tiles that can be taken up are the game's to find, not read one by one (prototypes.tile is userdata)")
check(not mp_history.decon_snapshot(lua.table_from({"force": g.game.forces.player}), F.surface, lua.table_from([[1290, 1290], [1310, 1310]], recursive=True),
                                    False, None, True)["tiles"][1], "a planner that takes no tiles has none read")
lua.execute("F.decon_modes = nil")
mp_decon(1250, 1250, 1400, 1400, sf=1)
mp_finish()
check([int(v) for v in F.decon_modes.values()] == [1], f"Ctrl+Shift takes tiles whatever else is there: {list(F.decon_modes.values())}")
take()

# --- the fog of war -----------------------------------------------------------------------------------------------------
mp_far = spawn("tree-01", 1500.5, 1300.5)  # chunk 46: charted, not in sight
mp_decon(1190, 990, 1590, 1310)
mp_finish()
mp_said = texts(take())
check(mp_marked(mp_out) and not mp_marked(mp_far) and not mp_said, f"of a big drag only what is in sight is marked: {mp_said}")
mp_edge = [spawn("tree-01", 1435.5, 1000.5), spawn("tree-01", 1445.5, 1000.5)]  # the chunks 44 and 45
mp_decon(1430, 990, 1455, 1010)
tick(1)
check(mp_marked(mp_edge[0]) and not mp_marked(mp_edge[1]), "of a small one too, whichever side its middle is on")
for mp_spot, mp_word in (((1480, 1290, 1510, 1310), "fog"), ((1460, 1200, 1590, 1400), "fog"), ((3000, 3000, 3010, 3010), "uncharted"),
                         ((3000, 3000, 3300, 3300), "uncharted")):
    take()
    mp_decon(*mp_spot)
    mp_finish()
    mp_all = take()
    check(any(mp_word in t for t in texts(mp_all)) and not of_type(mp_all, "hist"), f"{mp_spot}: nothing in sight, said in Factorio's words: {texts(mp_all)}")
mp_radar = spawn("radar", 1504, 1304, force="player")
mp_radar.status = g.defines.entity_status.working
F["raise"]("script_raised_built", lua.table_from({"entity": mp_radar}))
tick(3)
mp_decon(1480, 1290, 1510, 1310)
mp_finish()
check(mp_marked(mp_far), "a working radar of the force's sees there, though the server itself says nothing is visible")
mp_radar.destroy()
take()

# A crowded chunk in quarters: 400 trees in one, never more than 150 read at a time.
mp_dense = [spawn("tree-01", 1121 + 1.5 * i, 1121 + 1.5 * j) for i in range(20) for j in range(20)]
lua.execute("""
F.most_marked = 0
local jobs = package.loaded["scripts.area_jobs"]
local mark = jobs.mark
F.old_mark = mark
jobs.mark = function(surface, force, area, ...)
  F.most_marked = math.max(F.most_marked, surface.count_entities_filtered({ area = area }))
  return mark(surface, force, area, ...)
end
""")
mp_decon(1110, 1110, 1190, 1190)
mp_finish()
lua.execute('package.loaded["scripts.area_jobs"].mark = F.old_mark')
check(all(mp_marked(e) for e in mp_dense) and 0 < F.most_marked <= 150, f"a dense wood is marked in small pieces: {F.most_marked} at most")
take()

# --- upgrade, copy and cut in slices ------------------------------------------------------------------------------------
F.upgrades = lua.table_from({"transport-belt": "fast-transport-belt", "assembling-machine-1": "electric-mining-drill",
                             "electric-mining-drill": "assembling-machine-1"})
mp_me.insert(lua.table_from({"name": "upgrade-planner", "count": 1}))
mp_slot = lua.eval("""function(inv)
  for i = 1, #inv do if inv[i].valid_for_read and inv[i].name == "upgrade-planner" then return i end end
end""")(mp_me.get_main_inventory())
mp_belts = [spawn("transport-belt", 1200.5 + i, 1250.5, force="player") for i in range(100)]
# A ghost over the corner of four chunks: upgraded once, not once for each.
F.surface.create_entity(lua.table_from({"name": "entity-ghost", "inner_name": "assembling-machine-1", "force": "player",
                                        "position": {"x": 1248.5, "y": 1248.5}}, recursive=True))
lua.execute("F.upgrade_seen = function(e) return F.upgrade_marks[e] ~= nil end")
take()
send({"t": "upgrade", "i": mp_slot, "cancel": 0, "si": 1, **mp_area(1190, 1200, 1320, 1280)})
mp_finish()
mp_h = of_type(take(), "hist")
mp_ghost = [e.ghost_name for e in F.surface.entities.values() if e.name == "entity-ghost" and e.position.x == 1248.5]
check(all(F.upgrade_seen(b) for b in mp_belts) and mp_ghost == ["electric-mining-drill"],
      f"an upgrade over many chunks marks each once: {sum(1 for b in mp_belts if F.upgrade_seen(b))} belts, the ghost is {mp_ghost}")
check(mp_h and mp_h[-1]["what"] == "upgrade" and mp_h[-1]["n"] == 101, f"one undo: {mp_h}")
send({"t": "undo", "h": mp_h[-1]["h"] if mp_h else 0})
mp_finish()
check(not any(F.upgrade_seen(b) for b in mp_belts), "which takes them all back")
take()
mp_more = [spawn("transport-belt", 1200.5 + i, 1251.5 + j, force="player") for i in range(100) for j in range(6)]
mp_hidden = spawn("transport-belt", 1445.5, 1250.5, force="player")
mp_part_bytes = lua.eval('package.loaded["scripts.ui_actions"].CLIP_PART_BYTES')
lua.execute('package.loaded["scripts.ui_actions"].CLIP_PART_BYTES = 4000')  # (as with some thousands of buildings)
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, **mp_area(1190, 1249, 1340, 1290)})
tick(1)
mp_all = take()
check(of_type(mp_all, "clip") and of_type(mp_all, "clip")[0]["l"] == [], "a big copy without a number: nothing to paste until it is made")
mp_finish()
mp_c = of_type(take(), "clip")
mp_rows = [r for m in mp_c for r in m["l"]]
check(len(mp_c) > 1 and [m["part"] for m in mp_c] == list(range(1, len(mp_c) + 1)) and all(m["parts"] == len(mp_c) for m in mp_c) and len(mp_rows) == 700
      and len({(r[1], r[2]) for r in mp_rows}) == 700, f"then its 700 belts in parts, each once: {len(mp_c)} messages, {len(mp_rows)} rows")
# With a number (0.3.4's clients): not a word until it is made, and asked for meanwhile that it is on its way.
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, "q": 41, **mp_area(1190, 1249, 1340, 1290)})
tick(1)
mp_all = of_type(take(), "clip")
send({"t": "clip_get", "q": 41})
tick(1)
mp_c = of_type(take(), "clip")
check(mp_running() and mp_all == [] and len(mp_c) == 1 and mp_c[0]["l"] == [] and mp_c[0].get("w") == 1 and mp_c[0].get("g") == 41,
      f"a big copy with a number: silence, and 'still being made' when asked: {mp_all} {mp_c}")
mp_finish()
mp_c = of_type(take(), "clip")
check(all(m.get("q") == 41 and "w" not in m for m in mp_c) and sum(len(m["l"]) for m in mp_c) == 700, f"then all of it, with the number: {[(m.get('q'), len(m['l'])) for m in mp_c]}")
# Alt+B's selection (a blueprint, not the clipboard) ends a big copy: the client gets the clipboard back.
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, "q": 42, **mp_area(1190, 1249, 1340, 1290)})
send({"t": "copy", "cut": 0, "bp": 1, "si": 1, **mp_area(1480, 1290, 1510, 1310)})
tick(2)
mp_c = of_type(take(), "clip")
check(not mp_running() and sum(len(m["l"]) for m in mp_c) == 700 and all("q" not in m for m in mp_c), f"a blueprint of another place meanwhile: the clipboard as it was: {[(m.get('q'), len(m['l'])) for m in mp_c]}")
lua.execute(f'package.loaded["scripts.ui_actions"].CLIP_PART_BYTES = {mp_part_bytes}')
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, **mp_area(1190, 1249, 1450, 1290)})
mp_finish()
mp_rows = [r for m in of_type(take(), "clip") for r in m["l"]]
check(len(mp_rows) == 700 and len(g.storage.f3d.clipboard[1].get_blueprint_entities()) == 700,
      f"a belt in the fog isn't copied: {len(mp_rows)} rows, {len(g.storage.f3d.clipboard[1].get_blueprint_entities())} in the clipboard")
send({"t": "copy", "cut": 1, "bp": 0, "si": 1, **mp_area(1190, 1249, 1450, 1290)})
mp_finish()
check(all(mp_marked(b) for b in mp_more) and not mp_marked(mp_hidden), "a cut marks what it copied, not what lies in the fog")
mp_decon(1190, 1249, 1450, 1290, cancel=1)
mp_finish()
take()
mp_cut = {"t": "copy", "cut": 1, "bp": 0, "si": 1, **mp_area(1190, 1249, 1340, 1290)}
send(mp_cut)
tick(1)
mp_h = of_type(take(), "hist")
check(len(mp_h) == 1 and mp_h[0]["n"] == 0 and mp_h[0]["what"] == "deconstruction", f"a big cut is on the undo list as soon as it begins: {mp_h}")
send({"t": "undo", "h": mp_h[0]["h"] if mp_h else 0})
mp_finish()
mp_rows = [r for m in of_type(take(), "clip") for r in m["l"]]
check(len(mp_rows) == 700 and not any(mp_marked(b) for b in mp_more), f"undone meanwhile it is still a copy, but marks nothing: {len(mp_rows)} rows")
send(mp_cut)
mp_decon(1199, 1249, 1210, 1260, cancel=1)
mp_finish()
mp_h = of_type(take(), "hist")
check(all(mp_marked(b) == (b.position.x > 1210) for b in mp_more), "marks cancelled right after a big cut stay cancelled: the cut's come first")
check(sum(1 for h in mp_h if h["what"] == "deconstruction" and not h.get("again")) == 1, f"the cut is one entry, begun with the copy: {mp_h}")
mp_decon(1190, 1249, 1450, 1290, cancel=1)
mp_finish()
take()
# A big copy dropped for one that finds nothing: the clipboard is what it was.
send({**mp_cut, "cut": 0})
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, **mp_area(1480, 1290, 1510, 1310)})
mp_finish()
mp_all = take()
check(len(of_type(mp_all, "clip")) >= 2 and sum(len(m["l"]) for m in of_type(mp_all, "clip")) == 700 and any("fog" in t for t in texts(mp_all)),
      f"a copy in the fog that stops a big one gives back the clipboard before it: {[len(m['l']) for m in of_type(mp_all, 'clip')]} {texts(mp_all)}")
# A client that can't join parts gets one message.
mp_hello = {**MP_HELLO, "clp": 0}
send(mp_hello)
send({**mp_cut, "cut": 0})
mp_finish(hello=mp_hello)
mp_c = [m for m in of_type(take(), "clip") if m["l"]]
check(len(mp_c) == 1 and len(mp_c[0]["l"]) == 700 and "part" not in mp_c[0], f"an older client gets a big copy in one message: {[(len(m['l']), m.get('part')) for m in mp_c]}")
send(MP_HELLO)
take()
# A copy that fails at its end takes its planner along.
mp_had = mp_inventories()
lua.execute("""
local copy = package.loaded["scripts.area_jobs"].copy
F.old_finish = copy.finish
copy.finish = function() error("as a test") end
package.loaded["scripts.barrier"].rethrow = false
""")
send({**mp_cut, "cut": 0})
mp_finish()
lua.execute('package.loaded["scripts.area_jobs"].copy.finish = F.old_finish package.loaded["scripts.barrier"].rethrow = true')
mp_all = take()
check(not mp_running() and mp_inventories() == mp_had, f"a copy that fails leaves no job and no inventory behind: {mp_running()} {mp_inventories()} of {mp_had}")
check(sum(len(m["l"]) for m in of_type(mp_all, "clip")) == 700 and "The copy failed" in texts(mp_all), f"and the client has the clipboard before it, and why: {texts(mp_all)}")

# Wires, couplings and tiles over the edge of the fog: what stays keeps its own, by its new numbers and in its place.
for mp_x in (1441.5, 1437.5, 1438.5):  # (the first lies in the dark: chunk 45)
    spawn("wooden-chest", mp_x, 1100.5, force="player")
lua.execute("""
F.blueprint_extra = function(slot)
  slot.bp[2].wires = { { 2, 1, 3, 1 }, { 2, 1, 1, 1 } }
  slot.bp[2].stock_connections = { stock = 2, front = 1, back = 3 }
  slot.bp[3].stock_connections = { stock = 3, front = 2 }
  slot.bp[1].stock_connections = { stock = 1, back = 2 }
  slot.tiles = { { name = "concrete", position = { x = 1436, y = 1100 } }, { name = "concrete", position = { x = 1442, y = 1100 } } }
end
""")
send({"t": "copy", "cut": 0, "bp": 0, "si": 1, **mp_area(1430, 1095, 1450, 1105)})
tick(1)
lua.execute("F.blueprint_extra = nil")
mp_bp = g.storage.f3d.clipboard[1]
mp_kept = list(mp_bp.get_blueprint_entities().values())
check([(e.entity_number, e.position.x) for e in mp_kept] == [(1, 1437.5), (2, 1438.5)] and mp_bp.fixed_positions is False,
      f"the two in sight are copied, in their places: {[(e.entity_number, e.position.x) for e in mp_kept]}, positions fixed: {mp_bp.fixed_positions}")
check(len(mp_kept) == 2 and [list(w.values()) for w in mp_kept[0].wires.values()] == [[1, 1, 2, 1]], "the wire between them stays, the one into the dark goes")
check(len(mp_kept) == 2 and (mp_kept[0].stock_connections.stock, mp_kept[0].stock_connections.front, mp_kept[0].stock_connections.back) == (1, None, 2)
      and (mp_kept[1].stock_connections.stock, mp_kept[1].stock_connections.front) == (2, 1), "so do a train's couplings")
check([t.position.x for t in mp_bp.get_blueprint_tiles().values()] == [1436], "and of the tiles those in sight")
take()

# --- ghosts from the map ------------------------------------------------------------------------------------------------


def mp_ghosts(name, surface=None):
    return [e for e in (surface or F.surface).entities.values() if e.name == "entity-ghost" and e.ghost_name == name]


def mp_chest(x, **more):
    send({"t": "build", "item": "wooden-chest", "x": fixed(x), "y": fixed(1150.5), "d": 0, "si": 1, **more})


mp_me.insert(lua.table_from({"name": "wooden-chest", "count": 5}))
mp_count = mp_me.get_main_inventory().get_item_count("wooden-chest")
mp_was = len(mp_ghosts("wooden-chest"))
for mp_x in (1150.5, 1151.5, 1152.5):
    mp_chest(mp_x, st=77)
tick(1)
mp_h = of_type(take(), "hist")
check(len(mp_ghosts("wooden-chest")) == mp_was + 3 and mp_me.get_main_inventory().get_item_count("wooden-chest") == mp_count,
      "from the map an item places ghosts, out of reach, and stays in the bag")
check(len({h["h"] for h in mp_h}) == 1 and [h["n"] for h in mp_h] == [1, 2, 3] and [h.get("again") for h in mp_h] == [None, 1, 1],
      f"a drag of three is one undo entry: {mp_h}")
send({"t": "undo", "h": mp_h[0]["h"] if mp_h else 0})
tick(1)
check(len(mp_ghosts("wooden-chest")) == mp_was, "undo takes all three away")
send({"t": "redo", "h": mp_h[0]["h"] if mp_h else 0})
tick(1)
check(sorted(e.position.x for e in mp_ghosts("wooden-chest") if e.position.y == 1150.5) == [1150.5, 1151.5, 1152.5], "redo puts them back in their places")
take()
# Robots built one of a drag meanwhile: redo leaves it be, unmarked, and puts a ghost for the other.
for mp_x in (1163.5, 1164.5):
    mp_chest(mp_x, st=80)
tick(1)
mp_h = of_type(take(), "hist")
send({"t": "undo", "h": mp_h[-1]["h"] if mp_h else 0})
tick(1)
mp_built = spawn("wooden-chest", 1163.5, 1150.5, force="player")
mp_built.order_deconstruction(g.game.forces.player)
send({"t": "redo", "h": mp_h[-1]["h"] if mp_h else 0})
tick(1)
check(mp_built.valid and not mp_marked(mp_built) and [e.position.x for e in mp_ghosts("wooden-chest") if e.position.x > 1163 and e.position.y == 1150.5] == [1164.5],
      f"redo over what was built since: no ghost on it, its mark gone: {[e.position.x for e in mp_ghosts('wooden-chest') if e.position.y == 1150.5]}")
take()
# A thing whose mod is gone: the game raises on its name. The rest of the entry is put back all the same.
for mp_x in (1166.5, 1167.5):
    mp_chest(mp_x, st=81)
tick(1)
mp_h = of_type(take(), "hist")
send({"t": "undo", "h": mp_h[-1]["h"] if mp_h else 0})
tick(1)
lua.execute("""
F_find_entity = F.surface.find_entity
F.surface.find_entity = function(name, position)
  if (position.x or position[1]) == 1166.5 then error("Unknown entity name: gone-with-its-mod") end
  return F_find_entity(name, position)
end""")
send({"t": "redo", "h": mp_h[-1]["h"] if mp_h else 0})
tick(1)
lua.execute("F.surface.find_entity = F_find_entity")
check(1167.5 in [e.position.x for e in mp_ghosts("wooden-chest") if e.position.y == 1150.5], "redo with a name the game no longer has: the others come back")
take()
mp_chest(1155.5)
send({"t": "build", "item": "wooden-chest", "x": fixed(1156.5), "y": fixed(1150.5), "d": 0, "ghost": 1})
tick(1)
check(not of_type(take(), "hist"), "one without a drag's number (the client's own undo of something mined, an older client) is no undo entry")
mp_perf.command("ghost_undo off")
mp_chest(1158.5, st=78)
tick(1)
check(not of_type(take(), "hist"), "ghost_undo off: not remembered, as before")
mp_perf.command("ghost_undo default")

# Another mod that builds every ghost the moment it is raised: no error, and nothing to undo.
lua.execute("""
local id = defines.events.script_raised_built
F.old_built = F.handlers[id]
F.handlers[id] = function(data)
  F.old_built(data)
  local e = data.entity
  if e.valid and e.name == "entity-ghost" and e.position.x ~= 1174.5 then
    local spec = { name = e.ghost_name, position = e.position, force = e.force }
    local surface = e.surface
    e.destroy()
    surface.create_entity(spec)
  end
end
""")
mp_n = len(mp_ghosts("wooden-chest"))
mp_chest(1172.5, st=82)
tick(1)
mp_all = take()
check(len(mp_ghosts("wooden-chest")) == mp_n and not of_type(mp_all, "hist") and not texts(mp_all), f"a ghost another mod builds at once: no undo entry, no error: {of_type(mp_all, 'hist')} {texts(mp_all)}")
# (A path, as rail_planner.lua hands it over: one of the two is gone.)
lua.eval("""function(c)
  local made = {}
  for i, x in ipairs({ 1173.5, 1174.5 }) do
    local spec = { name = "entity-ghost", inner_name = "wooden-chest", position = { x = x, y = 1150.5 }, force = c.force, raise_built = true }
    made[i] = { c.surface.create_entity(spec), { name = "entity-ghost", inner_name = "wooden-chest", position = spec.position } }
  end
  package.loaded["scripts.history"].ghosts(c, made, c.surface.index)
end""")(mp_me)
lua.execute("F.handlers[defines.events.script_raised_built] = F.old_built")
tick(1)
mp_h = of_type(take(), "hist")
check(len(mp_h) == 1 and mp_h[0]["n"] == 1, f"a path of ghosts keeps its undo for those that are left: {mp_h}")

# --- another surface ----------------------------------------------------------------------------------------------------
mp_there = lua.eval("function() return game.planets.vulcanus.create_surface() end")()
F.charted["0,0"] = True
mp_n = len(mp_ghosts("wooden-chest"))
send({"t": "build", "item": "wooden-chest", "x": fixed(5.5), "y": fixed(5.5), "d": 0, "si": mp_there.index, "st": 79})
tick(1)
check(len(mp_ghosts("wooden-chest", mp_there)) == 1 and len(mp_ghosts("wooden-chest")) == mp_n and mp_me.surface.name == "nauvis",
      f"another planet's map: the ghost lands there: {len(mp_ghosts('wooden-chest', mp_there))} {texts(take())}")
for mp_si in (77, -1, 0):
    send({"t": "build", "item": "wooden-chest", "x": fixed(1160.5), "y": fixed(1150.5), "d": 0, "si": mp_si})
    tick(1)
    mp_said = texts(take())
    check("You can't build on that surface" in mp_said and len(mp_ghosts("wooden-chest")) == mp_n,
          f"surface {mp_si}, which isn't there, is refused, nothing lands on the character's: {mp_said}")
check(g.storage.f3d.act_si is None, "the surface ends with the command")

# --- the save -----------------------------------------------------------------------------------------------------------
mp_history.MAX_TOTAL = 450
for mp_i in range(3):
    mp_decon(890, 890, 1100, 1100, cancel=1 if mp_i % 2 else 0)
    mp_finish()
mp_sum = lua.eval("""function()
  local n = 0
  for _, e in pairs(storage.f3d.hist.entries) do n = n + #(e.list or {}) + #(e.tiles or {}) + #(e.placed or {}) + #(e.parts or {}) end
  return n
end""")()
check(401 <= mp_sum <= 450 + 401, f"all entries together have an upper limit, the oldest go: {mp_sum} parts kept of some 1,900")
mp_history.MAX_TOTAL = 60000
take()
mp_had = mp_inventories()
mp_decon(890, 890, 1100, 1100, cancel=1)
tick(1)
mp_mid = mp_running()
send({"t": "bye"})
tick(2)
mp_stopped = [e for e in mp_trees if mp_marked(e)]
send(MP_HELLO)
tick(120)
check(mp_mid == 1 and mp_inventories() <= mp_had and not mp_running() and len([e for e in mp_trees if mp_marked(e)]) == len(mp_stopped) > 0,
      f"a client that leaves takes its drag along; the next one's joining doesn't go on with it: {mp_mid} {mp_inventories()} of {mp_had}, {len(mp_stopped)}")

# --- what the force sees round its characters ----------------------------------------------------------------------------
# A server without a player of its own: is_chunk_visible says nothing, only the bridge's own sight counts.
fresh_world()
send(MP_HELLO)
tick(30)
take_by_port()
mp_me = g.storage.f3d.puppet
mp_marked = lua.eval("function(e) return F.decon_marks[e] == true end")
mp_running = lua.eval("function() return storage.f3d.area_jobs and #storage.f3d.area_jobs or 0 end")
for mp_cx in range(20, 100):
    for mp_cy in range(20, 100):
        F.charted[f"{mp_cx},{mp_cy}"] = True
mp_me.teleport(lua.table_from({"x": 1951, "y": 1951}))  # (31, 31) of chunk 60: the far corner of what it sees is the longest way off
mp_decon(1900, 1900, 1910, 1910)  # (the surface's radars are looked for from the first drag on)
tick(60)
take_by_port()
for mp_chr, mp_reach in ((2, 2), (3, 3), (5, 5)):
    send({**MP_HELLO, "chr": mp_chr})
    tick(1)
    mp_at = (60 - mp_reach) * 32
    mp_in, mp_dark = spawn("tree-01", mp_at + 0.5, mp_at + 0.5), spawn("tree-01", mp_at - 1.5, mp_at + 0.5)
    mp_decon(mp_at - 3, mp_at - 1, mp_at + 3, mp_at + 3)
    tick(1)
    check(mp_marked(mp_in) and not mp_marked(mp_dark),
          f"'Explored around you' at {mp_chr}: a tree in the corner of what the 3D view shows is marked, the next chunk's isn't: {mp_marked(mp_in)} {mp_marked(mp_dark)}")
    mp_box = spawn("wooden-chest", mp_at + 1.5, mp_at + 1.5, force="player")
    take_by_port()
    send({"t": "copy", "cut": 0, "bp": 0, **mp_area(mp_at + 0.5, mp_at + 0.5, mp_at + 3, mp_at + 3)})
    tick(1)
    check([len(m["l"]) for m in of_type(take_by_port().get(CLIENT_PORT, []), "clip")] == [1], f"and a chest there is copied ({mp_chr})")
# Another Zenith player's character of the same force sees for it too.
send(MP_HELLO)
send({**MP_HELLO, "sid": "mate"}, port=PORT_B)
tick(3)
mp_mate = [s for s in g.storage.f3d_extra.values()][0]
mp_mate.puppet.teleport(lua.table_from({"x": 2575, "y": 2575}))  # chunk 80
mp_tree = spawn("tree-01", 78 * 32 + 0.5, 78 * 32 + 0.5)
mp_decon(78 * 32 - 1, 78 * 32 - 1, 78 * 32 + 3, 78 * 32 + 3)
tick(1)
check(mp_marked(mp_tree), f"what a teammate's character sees is in sight: {texts(take_by_port().get(CLIENT_PORT, []))}")
send({"t": "bye"}, port=PORT_B)
tick(2)
take_by_port()

# --- a save loaded in the middle of it -----------------------------------------------------------------------------------
F_RELOAD = """
function F_reload(path)
  local memo = {}
  local function copy(v)
    if type(v) ~= "table" or getmetatable(v) ~= nil then return v end
    if not memo[v] then
      local out = {}
      memo[v] = out
      for k, x in pairs(v) do out[copy(k)] = copy(x) end
    end
    return memo[v]
  end
  storage = copy(storage)
  for k in pairs(package.loaded) do
    if type(k) == "string" and k:sub(1, 8) == "scripts." then package.loaded[k] = nil end
  end
  local guard = require
  F.handlers, F.commands, F.remote.zenith = {}, {}, nil
  require = function(name)
    if package.loaded[name] ~= nil then return package.loaded[name] end
    for _, searcher in ipairs(package.searchers) do
      local loader, extra = searcher(name)
      if type(loader) == "function" then
        local r = loader(name, extra)
        if package.loaded[name] == nil then package.loaded[name] = r == nil and true or r end
        return package.loaded[name]
      end
    end
    error("no module " .. tostring(name))
  end
  assert(loadfile(path))()
  require = guard
  package.loaded["scripts.barrier"].rethrow = true
  F.on_load()
end
"""
lua.execute(F_RELOAD)
mp_wood = [spawn("tree-01", 1860.5 + 9 * i, 1860.5 + 9 * j) for i in range(18) for j in range(18)]
mp_decon(1858, 1858, 2016, 2016)
tick(1)
mp_h = of_type(take_by_port().get(CLIENT_PORT, []), "hist")
mp_first = sum(1 for e in mp_wood if mp_marked(e))
mp_mid = mp_running()
g.F_reload(str(MOD / "control.lua"))
for mp_i in range(200):
    if mp_i % 40 == 0:
        send(MP_HELLO)
    tick(1)
mp_all = take_by_port().get(CLIENT_PORT, [])
mp_last = of_type(mp_all, "hist")
check(mp_mid == 1 and 0 < mp_first < len(mp_wood) and all(mp_marked(e) for e in mp_wood) and not mp_running(),
      f"a drag saved in the middle goes on after loading: {mp_first} of {len(mp_wood)} marked before, {sum(1 for e in mp_wood if mp_marked(e))} after")
check(mp_h and mp_last and mp_last[-1]["h"] == mp_h[0]["h"] and mp_last[-1]["n"] >= len(mp_wood), f"its one undo entry holds what came before and after: {mp_h} {mp_last}")
send({"t": "undo", "h": mp_h[0]["h"] if mp_h else 0})
tick(1)
mp_left = sum(1 for e in mp_wood if mp_marked(e))
g.F_reload(str(MOD / "control.lua"))
tick(20)
check(0 < mp_left < len(mp_wood) and not any(mp_marked(e) for e in mp_wood) and not mp_running(), f"and so does its undo: {mp_left} left when saved")
