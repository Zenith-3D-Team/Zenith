# Bridge test slice 18: QOL-GAPS B3 (the clipboard history: Ctrl+C / Ctrl+X keep the last 20 copies,
# `clip_cycle` steps through them while pasting, Alt+B and a copy of nothing leave the clipboard alone) and
# B6 (a flipped inserter's record says so, `mi`, for the drop-lane arrow).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
cl_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
cl_me = g.storage.f3d.puppet
cl_x, cl_y = math.floor(cl_me.position.x) + 40, math.floor(cl_me.position.y) + 40
for cl_cx in range(cl_x // 32 - 1, cl_x // 32 + 2):
    for cl_cy in range(cl_y // 32 - 1, cl_y // 32 + 2):
        F.charted[f"{cl_cx},{cl_cy}"] = True
cl_chest = spawn("wooden-chest", cl_x + 0.5, cl_y + 0.5, force="player")
cl_furnace = spawn("stone-furnace", cl_x + 5, cl_y + 1, force="player")
cl_lab = spawn("lab", cl_x + 10.5, cl_y + 1.5, force="player")
CL_AREAS = {"chest": (0, 0, 1, 1), "furnace": (4, 0, 6, 2), "lab": (9, 0, 12, 3)}


def cl_copy(what, cut=0, bp=0):
    x1, y1, x2, y2 = CL_AREAS[what]
    send({"t": "copy", "x1": fixed(cl_x + x1), "y1": fixed(cl_y + y1), "x2": fixed(cl_x + x2), "y2": fixed(cl_y + y2),
          "cut": cut, "bp": bp})
    tick(2)
    return take()


def cl_names(msgs):
    """The prototypes of the last `clip`'s entities, or None without one."""
    clips = of_type(msgs, "clip")
    if not clips:
        return None
    names = {v: k for k, v in cl_eid.items()}
    return sorted(names[e[0]] for e in clips[-1]["l"])


def cl_cycle(s):
    send({"t": "clip_cycle", "s": s})
    tick(1)
    return take()


cl_copy("chest")
cl_copy("furnace")
check(cl_names(cl_copy("lab")) == ["lab"], "B3: a copy sends its entities (`clip`)")
check(cl_names(cl_cycle(-1)) == ["stone-furnace"], "B3: clip_cycle -1 (Previous clipboard): the copy before it")
check(cl_names(cl_cycle(-1)) == ["wooden-chest"], "B3: and again, the one before that")
check(cl_names(cl_cycle(-1)) == ["lab"], "B3: past the oldest, round to the newest")
check(cl_names(cl_cycle(1)) == ["wooden-chest"], "B3: clip_cycle 1 (Next clipboard) from the newest: round to the oldest")
F.last_built = None
send({"t": "paste", "x": fixed(cl_x + 20.5), "y": fixed(cl_y + 20.5), "d": 0})
tick(2)
take()
cl_built = [b.name for b in (F.last_built or {}).values()]
check(cl_built == ["wooden-chest"], f"B3: Ctrl+V pastes the copy the history is on: {cl_built}")

# Alt+B (bp = 1) makes a blueprint without touching the clipboard, as Factorio's does.
cl_msgs = cl_copy("lab", bp=1)
cl_inv = cl_me.get_main_inventory()
cl_bps = [i for i in range(1, 81) if cl_inv[i].valid_for_read and cl_inv[i].name == "blueprint"]
check(len(cl_bps) == 1 and [b["name"] for b in cl_inv[cl_bps[0]].get_blueprint_entities().values()] == ["lab"],
      f"B3: Alt+B still makes its blueprint: {cl_bps} {of_type(cl_msgs, 'msg')}")
check(cl_names(cl_cycle(-1)) == ["lab"] and cl_names(cl_cycle(1)) == ["wooden-chest"],
      "B3: Alt+B leaves the clipboard and its history as they were")
check(g.storage.f3d.clipboard[1].get_blueprint_entities()[1].name == "wooden-chest",
      "B3: the clipboard still holds the copy chosen before Alt+B")

# A copy of nothing keeps the last copy (Factorio's clipboard isn't emptied by it), and says why.
send({"t": "copy", "x1": fixed(cl_x - 30), "y1": fixed(cl_y - 30), "x2": fixed(cl_x - 29), "y2": fixed(cl_y - 29), "cut": 0, "bp": 0})
tick(2)
cl_msgs = take()
check(cl_names(cl_msgs) == ["wooden-chest"] and any(m["text"] == "Nothing to copy there" for m in of_type(cl_msgs, "msg")),
      f"B3: a copy of nothing keeps the clipboard's copy and sends it again: {of_type(cl_msgs, 'clip')}")

# Alt+B over empty ground: it says so and sends no `clip` (an empty one with the last copy's number empties the
# client's clipboard while the game keeps it).
send({"t": "copy", "x1": fixed(cl_x - 30), "y1": fixed(cl_y - 30), "x2": fixed(cl_x - 29), "y2": fixed(cl_y - 29), "cut": 0, "bp": 1})
tick(2)
cl_msgs = take()
check(cl_names(cl_msgs) is None and any(m["text"] == "Nothing to copy there" for m in of_type(cl_msgs, "msg")),
      f"B3: Alt+B over empty ground leaves the client's clipboard alone: {of_type(cl_msgs, 'clip')}")

# Cut adds to the history too; it holds 20 copies.
check(cl_names(cl_copy("furnace", cut=1)) == ["stone-furnace"] and g.storage.f3d.clip_at == 0, "B3: a cut is a copy too, now the newest")
for _ in range(25):
    cl_copy("chest")
check(g.storage.f3d.clip_count == 20, f"B3: the history keeps 20 copies ({g.storage.f3d.clip_count})")
check(all(cl_names(cl_cycle(-1)) == ["wooden-chest"] for _ in range(19)) and cl_names(cl_cycle(-1)) == ["wooden-chest"]
      and g.storage.f3d.clip_at == 0, "B3: 20 back is round to the newest again (the furnace's cut fell out)")

# A save from before the history: its one copy starts it.
g.storage.f3d.clip_history = None
check(cl_names(cl_cycle(-1)) == ["wooden-chest"] and g.storage.f3d.clip_count == 1,
      "B3: an older save's clipboard becomes the history's first copy")

# /f3d-perf clip_history off: one clipboard, as before (no cycling; Alt+B writes the clipboard).
g.storage.f3d_perf = lua.table_from({"clip_history": False})
check(cl_names(cl_cycle(-1)) is None, "B3: clip_history off: clip_cycle does nothing")
cl_copy("lab", bp=1)
check(g.storage.f3d.clipboard[1].get_blueprint_entities()[1].name == "lab", "B3: clip_history off: Alt+B goes through the clipboard as before")
g.storage.f3d_perf = None
for e in (cl_chest, cl_furnace, cl_lab):
    e.destroy()
tick(2)
take()

# B6: H / V go through 2.1.7's LuaEntity.flip, Factorio's own (2.1.24, a headless check: an east-facing
# inserter's H turns it west, its V keeps it east; the old mirroring toggle had them the other way round),
# and a flipped inserter's or drill's record carries `mi` for the drop-lane arrow.
cl_px, cl_py = math.floor(cl_me.position.x), math.floor(cl_me.position.y)


def cl_target(e):
    return {"u": e.unit_number, "p": cl_eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y)}


cl_record = lua.eval('function(e) return package.loaded["scripts.world_chunk"].record(e) end')


def cl_flip(e, v):
    """Flips it as the client asks: its record then (None when refused), and what was sent."""
    send({"t": "flip", **cl_target(e), "v": v})
    tick(2)
    msgs = take()
    refused = any(m["text"] == "This can't be flipped" for m in of_type(msgs, "msg"))
    return None if refused else to_py(cl_record(e)), msgs


cl_ins_e = spawn("inserter", cl_px + 2.5, cl_py + 2.5, force="player", direction=4)
cl_ins_n = spawn("inserter", cl_px + 4.5, cl_py + 2.5, force="player", direction=0)
rec, _ = cl_flip(cl_ins_e, 0)
check(cl_ins_e.direction == 12 and cl_ins_e.mirroring is True and rec and rec[4] == 12 and len(rec) == 6 and rec[5].get("mi") == 1,
      f"B6: H on an east-facing inserter flips it over the map's vertical axis (west, mirrored), its record with mi: {rec}")
rec, _ = cl_flip(cl_ins_e, 0)
check(cl_ins_e.direction == 4 and cl_ins_e.mirroring is False and rec and (len(rec) == 5 or "mi" not in rec[5]),
      f"B6: H again flips it back, its record without mi: {rec}")
rec, _ = cl_flip(cl_ins_e, 1)
check(cl_ins_e.direction == 4 and cl_ins_e.mirroring is True, f"B6: V on an east-facing inserter keeps it facing east, mirrored: {rec}")
rec, _ = cl_flip(cl_ins_n, 1)
check(cl_ins_n.direction == 8 and cl_ins_n.mirroring is True, f"B6: V on a north-facing inserter turns it south, mirrored: {rec}")
cl_chest2 = spawn("wooden-chest", cl_px + 6.5, cl_py + 2.5, force="player")
rec, msgs = cl_flip(cl_chest2, 0)
check(rec is None and any(m["text"] == "This can't be flipped" for m in of_type(msgs, "msg")),
      f"B6: what can't be flipped says so: {of_type(msgs, 'msg')}")
g.storage.f3d_perf = lua.table_from({"engine_flip": False})
cl_ins_e.mirroring = False
rec, _ = cl_flip(cl_ins_e, 0)
check(cl_ins_e.direction == 4 and cl_ins_e.mirroring is True, "B6: engine_flip off: H toggles the mirroring alone, as before")
g.storage.f3d_perf = None
# A ghost's record carries it too.
cl_ghost = spawn("entity-ghost", cl_px + 8.5, cl_py + 2.5, force="player", inner_name="inserter")
cl_ghost.mirroring = True
cl_rec = to_py(cl_record(cl_ghost))
check(len(cl_rec) == 6 and cl_rec[5].get("mi") == 1, f"B6: a flipped inserter ghost's record has mi: {cl_rec}")
cl_tank = spawn("storage-tank", cl_px + 12.5, cl_py + 2.5, force="player")
cl_plain = to_py(cl_record(cl_tank))
cl_tank.mirroring = True
cl_rec = to_py(cl_record(cl_tank))
check((len(cl_plain) == 5 or "mi" not in cl_plain[5]) and len(cl_rec) == 6 and cl_rec[5].get("mi") == 1,
      f"a flipped storage tank's record has mi, an unflipped one's not: {cl_plain} {cl_rec}")
for e in (cl_ins_e, cl_ins_n, cl_chest2, cl_ghost, cl_tank):
    e.destroy()
tick(2)
take()
