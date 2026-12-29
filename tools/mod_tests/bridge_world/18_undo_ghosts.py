# Bridge test slice 18: undo and redo of ghosts: an upgraded ghost taken back keeps what it was given, and none comes
# back onto ground that is taken.

fresh_world()
send({"t": "hello", "v": 1, "sid": "ug18", "w": 1})
tick(4)
send({"t": "sub", "c": [[dx, dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]})
tick(4)
take()
ug_me = g.storage.f3d.puppet
ug_x, ug_y = math.floor(ug_me.position.x), math.floor(ug_me.position.y)
for ug_i in (-1, 0, 1):
    for ug_j in (-1, 0, 1):
        F.charted[f"{math.floor(ug_x / 32) + ug_i},{math.floor(ug_y / 32) + ug_j}"] = True


def ug_do(cmd):
    send(cmd)
    tick(3)
    return take()


def ug_ghosts(x, y):
    return [e for e in F.surface.entities.values()
            if e.type == "entity-ghost" and e.position.x == x and e.position.y == y]


def ug_last(msgs):
    return of_type(msgs, "hist")[-1]["h"]


# --- an upgraded ghost taken back is the same ghost, with its settings -------------------------------------------------
ug_at = (ug_x + 4.5, ug_y + 4.5)
ug_old = spawn("entity-ghost", *ug_at, force="player", inner_name="transport-belt")
F.upgrades = lua.table_from({"transport-belt": "fast-transport-belt"})
ug_me.get_main_inventory().insert(lua.table_from({"name": "upgrade-planner", "count": 1}))
ug_inv = ug_me.get_main_inventory()
ug_slot = next(i for i in range(1, 200) if ug_inv[i].valid_for_read and ug_inv[i].name == "upgrade-planner")
ug_h = ug_last(ug_do({"t": "upgrade", "i": ug_slot, "x1": fixed(ug_x + 4), "y1": fixed(ug_y + 4),
                      "x2": fixed(ug_x + 5), "y2": fixed(ug_y + 5)}))
ug_ghost = ug_ghosts(*ug_at)[0]
check(ug_ghost.ghost_name == "fast-transport-belt", f"18: (the ghost is upgraded: {ug_ghost.ghost_name})")
ug_ghost.insert_plan = lua.table_from([{"id": {"name": "speed-module"}}], recursive=True)
ug_unit = ug_ghost.unit_number


def ug_kept(want, what):
    now = ug_ghosts(*ug_at)
    check(len(now) == 1 and now[0].ghost_name == want and now[0].unit_number == ug_unit and len(now[0].insert_plan) == 1,
          f"18: {what}: {[(e.ghost_name, e.unit_number, len(e.insert_plan)) for e in now]} (was {ug_unit} with 1)")


ug_msgs = ug_do({"t": "undo", "h": ug_h})
ug_kept("transport-belt", "an upgrade of a ghost undone keeps the ghost and its modules")
check(any(m["e"][0] == ug_unit for m in of_type(ug_msgs, "upd")), "18: and the client is told")
ug_do({"t": "redo", "h": ug_h})
ug_kept("fast-transport-belt", "redone too")

# --- a ghost isn't put back onto ground that is taken -----------------------------------------------------------------
ug_stroke = 0


def ug_redo_over(n, what, block, comes):
    """A ghost placed by a click and undone, `block`(x, y) there, redone: whether it came back."""
    global ug_stroke
    ug_stroke += 1
    at = (ug_x + 0.5 + 3 * n, ug_y + 10.5)
    h = ug_last(ug_do({"t": "build", "item": "wooden-chest", "x": fixed(at[0]), "y": fixed(at[1]), "d": 0, "ghost": 1,
                       "st": ug_stroke}))
    ug_do({"t": "undo", "h": h})
    check(not ug_ghosts(*at), f"18: ({what}: undone first)")
    block(*at)
    ug_do({"t": "redo", "h": h})
    check(len(ug_ghosts(*at)) == (1 if comes else 0), f"18: redo with {what} there: {len(ug_ghosts(*at))} ghost(s)")


def ug_marked_tree(x, y):
    spawn("tree-01", x, y).order_deconstruction("player")


ug_redo_over(0, "a building", lambda x, y: spawn("storage-chest", x, y, force="player"), False)
ug_redo_over(1, "water", lambda x, y: F.surface.set_tiles(lua.table_from(
    [{"name": "water", "position": {"x": math.floor(x), "y": math.floor(y)}}], recursive=True),
    True, True, True, False), False)
ug_redo_over(2, "a tree marked for removal", ug_marked_tree, True)
ug_redo_over(3, "nothing", lambda x, y: None, True)

# The same for a ghost a deconstruction planner took, with a building there by the time it is undone.
ug_at = (ug_x + 0.5, ug_y + 14.5)
spawn("entity-ghost", *ug_at, force="player", inner_name="wooden-chest")
ug_h = ug_last(ug_do({"t": "decon", "i": 0, "x1": fixed(ug_x), "y1": fixed(ug_y + 14), "x2": fixed(ug_x + 1),
                      "y2": fixed(ug_y + 15)}))
spawn("storage-chest", *ug_at, force="player")
ug_do({"t": "undo", "h": ug_h})
check(not ug_ghosts(*ug_at), f"18: nor does undo put a removed ghost back into a building: {len(ug_ghosts(*ug_at))}")

# Ground the planner took too (landfill, a platform's foundation): the tiles come back after the entities, so what stood
# on them is put back whatever lies there now.
ug_at = (ug_x + 6.5, ug_y + 14.5)


def ug_tile(name):
    F.surface.set_tiles(lua.table_from([{"name": name, "position": {"x": ug_x + 6, "y": ug_y + 14}}], recursive=True),
                        True, True, True, False)


ug_tile("concrete")
spawn("entity-ghost", *ug_at, force="player", inner_name="wooden-chest")
ug_h = ug_last(ug_do({"t": "decon", "i": 0, "x1": fixed(ug_x + 6), "y1": fixed(ug_y + 14), "x2": fixed(ug_x + 7),
                      "y2": fixed(ug_y + 15)}))
# (What a planner that takes tiles records; the fake's marks none.)
lua.eval("function(h, x, y) storage.f3d.hist.entries[h].tiles = { { x = x, y = y, name = 'concrete', surface = 1 } } end")(
    ug_h, ug_x + 6, ug_y + 14)
ug_tile("water")
ug_do({"t": "undo", "h": ug_h})
check(len(ug_ghosts(*ug_at)) == 1, f"18: a ghost whose ground went with it comes back: {len(ug_ghosts(*ug_at))}")


# A belt asked for as a ghost is refused even on clear ground: it comes back all the same, and still not onto water.
def ug_redo_belt(n, block, comes):
    global ug_stroke
    ug_stroke += 1
    at = (ug_x + 0.5 + 3 * n, ug_y + 18.5)
    h = ug_last(ug_do({"t": "build", "item": "transport-belt", "x": fixed(at[0]), "y": fixed(at[1]), "d": 0, "ghost": 1,
                       "st": ug_stroke}))
    ug_do({"t": "undo", "h": h})
    block(*at)
    ug_do({"t": "redo", "h": h})
    check(len(ug_ghosts(*at)) == (1 if comes else 0), f"18: a belt ghost redone, comes={comes}: {len(ug_ghosts(*at))}")


ug_redo_belt(0, lambda x, y: None, True)
ug_redo_belt(1, lambda x, y: F.surface.set_tiles(lua.table_from(
    [{"name": "water", "position": {"x": math.floor(x), "y": math.floor(y)}}], recursive=True),
    True, True, True, False), False)


# Splitters and drills are refused as ghosts too: redone, they come back like the belt.
def ug_redo_own(item, at):
    global ug_stroke
    ug_stroke += 1
    h = ug_last(ug_do({"t": "build", "item": item, "x": fixed(at[0]), "y": fixed(at[1]), "d": 0, "ghost": 1,
                       "st": ug_stroke}))
    check(len(ug_ghosts(*at)) == 1, f"18: ({item}: a ghost to begin with)")
    ug_do({"t": "undo", "h": h})
    ug_do({"t": "redo", "h": h})
    check(len(ug_ghosts(*at)) == 1, f"18: a {item} ghost redone comes back: {len(ug_ghosts(*at))}")


ug_redo_own("splitter", (ug_x + 7.0, ug_y + 22.5))
ug_redo_own("electric-mining-drill", (ug_x + 12.5, ug_y + 24.5))
