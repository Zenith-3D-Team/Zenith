# Bridge test slice 91: `paste` in Factorio's build modes and flipped, as a held blueprint (`bm`, `m`;
# /f3d-perf paste_modes).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
pm_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
pm_me = g.storage.f3d.puppet
pm_x, pm_y = math.floor(pm_me.position.x) + 40, math.floor(pm_me.position.y) + 40
for pm_cx in range(pm_x // 32 - 1, pm_x // 32 + 3):
    for pm_cy in range(pm_y // 32 - 1, pm_y // 32 + 3):
        F.charted[f"{pm_cx},{pm_cy}"] = True
send({"t": "sub", "c": [[x, y] for x in range(pm_x // 32 - 1, pm_x // 32 + 3) for y in range(pm_y // 32 - 1, pm_y // 32 + 3)]})
tick(120)
take()


def pm_copy(x1, y1, x2, y2):
    send({"t": "copy", "x1": fixed(pm_x + x1), "y1": fixed(pm_y + y1), "x2": fixed(pm_x + x2), "y2": fixed(pm_y + y2), "cut": 0, "bp": 0})
    tick(2)
    take()


def pm_place(cmd):
    """The ghosts sent, `hist` and messages of a `paste` or `blueprint` command."""
    F.last_build_mode = None
    send({"d": 0, **cmd})
    tick(2)
    msgs = take()
    return ([m["e"] for m in of_type(msgs, "add") if m["e"][1] == pm_eid["entity-ghost"]], of_type(msgs, "hist"),
            [m["text"] for m in of_type(msgs, "msg")])


pm_chest = spawn("wooden-chest", pm_x + 0.5, pm_y + 0.5, force="player")
pm_copy(0, 0, 1, 1)


def pm_paste(tx, **how):
    """Pastes so the copied chest's ghost stands on tile (tx, 20)."""
    return pm_place({"t": "paste", "x": fixed(pm_x + tx), "y": fixed(pm_y + 20), **how})


tree = spawn("tree-01", pm_x + 20.5, pm_y + 20.5)
pm_free = pm_paste(30, bm=0)
check(len(pm_free[0]) == 1 and len(pm_free[1]) == 1 and F.last_build_mode == 0,
      f"paste bm 0 on free ground places the ghost, one undo step: {pm_free}")
ghosts, hist, said = pm_paste(20, bm=0)
check(not ghosts and not hist and not tree.to_be_deconstructed() and said == ["Nothing to place there"],
      f"paste bm 0 over a tree places nothing and marks nothing: {ghosts} {hist} {said}")
ghosts, hist, said = pm_paste(20, bm=1)
check(len(ghosts) == 1 and len(hist) == 1 and tree.to_be_deconstructed(), f"paste bm 1 marks the tree, one undo step: {ghosts} {hist}")
send({"t": "undo", "h": hist[-1]["h"] if hist else 0})
tick(2)
check([m["u"] for m in of_type(take(), "del")] == [e[0] for e in ghosts] and not tree.to_be_deconstructed(),
      "one undo takes the paste's ghost away and its mark off the tree")
wall = spawn("stone-furnace", pm_x + 25, pm_y + 21, force="player")
pm_paste(25, bm=1)
check(not wall.to_be_deconstructed(), "paste bm 1 leaves a building in the way alone")
ghosts, hist, _ = pm_paste(24, bm=2)
check(wall.to_be_deconstructed() and len(ghosts) == 1 and len(hist) == 1, f"paste bm 2 marks a building in the way: {ghosts}")

# A drag's pastes (`st`, the client's number for it) are one undo step, the next drag's another; without it each its own.
def pm_drag(tx, st=None):
    ghosts, hist, _ = pm_paste(tx, bm=0, **({} if st is None else {"st": st}))
    return [g[0] for g in ghosts], hist[-1] if hist else {}


pm_d1, pm_d2, pm_d3, pm_d4, pm_d5 = pm_drag(42, 7), pm_drag(44, 7), pm_drag(46, 8), pm_drag(48), pm_drag(50)
check(pm_d1[1].get("h") == pm_d2[1].get("h") and pm_d2[1].get("n") == 2 and pm_d2[1].get("again") == 1
      and len({d[1].get("h") for d in (pm_d2, pm_d3, pm_d4, pm_d5)}) == 4,
      f"pastes with one st are one undo step, another st or none another: {[d[1] for d in (pm_d1, pm_d2, pm_d3, pm_d4, pm_d5)]}")
send({"t": "undo", "h": pm_d1[1].get("h", 0)})
tick(2)
check(len(pm_d1[0] + pm_d2[0]) == 2 and sorted(m["u"] for m in of_type(take(), "del")) == sorted(pm_d1[0] + pm_d2[0]),
      "one undo takes all of the drag's ghosts away")
g.storage.f3d_perf = lua.table_from({"paste_modes": False})
pm_o1, pm_o2 = pm_drag(52, 9), pm_drag(54, 9)
check(pm_o1[1].get("h") and pm_o2[1].get("h") and pm_o1[1]["h"] != pm_o2[1]["h"], "/f3d-perf paste_modes off: each paste of a drag its own, as before")
g.storage.f3d_perf = None

# Without `bm` (an older client): forced. The switch off: forced whatever is asked.
tree2 = spawn("tree-01", pm_x + 35.5, pm_y + 20.5)
pm_paste(35)
check(tree2.to_be_deconstructed() and F.last_build_mode == 1, "paste without bm is forced, as older clients expect")
tree3 = spawn("tree-01", pm_x + 38.5, pm_y + 20.5)
g.storage.f3d_perf = lua.table_from({"paste_modes": False})
ghosts, _, _ = pm_paste(38, bm=0, m=1)
check(tree3.to_be_deconstructed() and len(ghosts) == 1 and F.last_build_mode == 1, "/f3d-perf paste_modes off: bm 0 is forced, as before")
g.storage.f3d_perf = None
for e in (tree, tree2, tree3, wall, pm_chest):
    e.destroy()
tick(2)
take()

# Flipped (m 1): the clipboard mirrored into a copy, itself unchanged; the same as a held blueprint of it.
pm_ins = spawn("inserter", pm_x + 0.5, pm_y + 5.5, force="player", direction=4)
pm_asm = spawn("assembling-machine-1", pm_x + 3.5, pm_y + 5.5, force="player")
pm_copy(0, 3, 6, 8)


def pm_built():
    return sorted((b.name, b.position.x, b.position.y, b.direction or 0, b.mirror is True) for b in (F.last_built or {}).values())


pm_place({"t": "paste", "x": fixed(pm_x + 20.5), "y": fixed(pm_y + 30.5), "bm": 0, "m": 1})
pm_flipped = pm_built()
check(pm_flipped == [("assembling-machine-1", -(pm_x + 3.5), pm_y + 5.5, 0, True), ("inserter", -(pm_x + 0.5), pm_y + 5.5, 12, False)],
      f"paste m 1 is mirrored east-west, the assembler's mirror flag set: {pm_flipped}")
F.last_built = None
pm_place({"t": "blueprint", "i": -2, "x": fixed(pm_x + 20.5), "y": fixed(pm_y + 45.5), "bm": 0, "m": 1})
check(pm_built() == pm_flipped, "and is what a held blueprint of the same places")
pm_place({"t": "paste", "x": fixed(pm_x + 35.5), "y": fixed(pm_y + 30.5), "bm": 0})
check([b[1] for b in pm_built()] == [pm_x + 3.5, pm_x + 0.5], f"the clipboard itself stays unflipped: {pm_built()}")

# What can't be flipped is refused with the held blueprint's message, and pastes unflipped.
pm_clip = g.storage.f3d.clipboard[1]
for name, kind in (("rail-signal", "rail-signal"), ("train-stop", "train-stop")):
    pm_clip.set_blueprint_entities(lua.table_from([{"entity_number": 1, "name": name, "position": {"x": 1, "y": 1}, "direction": 0}], recursive=True))
    pasted = pm_place({"t": "paste", "x": fixed(pm_x + 50.5), "y": fixed(pm_y + 30.5), "bm": 0, "m": 1})
    held = pm_place({"t": "blueprint", "i": -2, "x": fixed(pm_x + 50.5), "y": fixed(pm_y + 30.5), "bm": 0, "m": 1})
    check(pasted == held == ([], [], [f"Blueprints with {kind} can't be flipped here"]), f"a flipped paste with a {name} is refused as a blueprint: {pasted} {held}")

# Rolling stock is flipped with it.
pm_clip.set_blueprint_entities(lua.table_from([{"entity_number": 1, "name": "locomotive", "position": {"x": 1, "y": 1}, "orientation": 0.25}], recursive=True))
F.last_built = None
pm_place({"t": "paste", "x": fixed(pm_x + 50.5), "y": fixed(pm_y + 30.5), "bm": 0, "m": 1})
pm_loco = [(b.name, b.position.x, b.orientation) for b in (F.last_built or {}).values()]
check(pm_loco == [("locomotive", -1, 0.75)], f"a flipped paste's locomotive is mirrored: {pm_loco}")

# Tiles are flipped with it.
pm_clip.set_blueprint_entities(lua.table_from([{"entity_number": 1, "name": "wooden-chest", "position": {"x": 0.5, "y": 0.5}}], recursive=True))
F.stack_tiles = lua.table_from([{"name": "stone-path", "position": {"x": 2, "y": 0}}], recursive=True)
pm_place({"t": "paste", "x": fixed(pm_x + 50.5), "y": fixed(pm_y + 40.5), "bm": 0, "m": 1})
F.stack_tiles = None
pm_tiles = [(t.name, t.position.x, t.position.y) for t in (F.set_tiles or {}).values()]
check(pm_tiles == [("stone-path", -3, 0)], f"a flipped paste's tiles are mirrored too: {pm_tiles}")
for e in list(F.surface.entities.values()):
    if e.type == "entity-ghost" or e in (pm_ins, pm_asm):
        e.destroy()
tick(2)
take()
