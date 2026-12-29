# Bridge test slice 108: a space platform renamed, deleted and brought back (platform_edit.lua), foundation it lost
# without an event (world.lua hull_check), its damaged tiles and what was thrown overboard (hull.lua `ptd`, `pej`).

PF_HELLO = {"t": "hello", "v": 1, "sid": "pf99", "w": 1, "lv": 1}
fresh_world()
send(PF_HELLO)
tick(6)
pf_first = take()
pf_items = {r[1]: r[0] for m in of_type(pf_first, "iprotos") for r in m["l"]}
pf_force = g.game.forces.player
for pf_n in (1, 2):
    pf_force.create_space_platform(lua.table_from({"planet": "nauvis", "starter_pack": "space-platform-starter-pack"})).apply_starter_pack()
pf_one, pf_two = pf_force.platforms[1], pf_force.platforms[2]
pf_data = F.platform_data[pf_two]


def pf_run(n):
    """n ticks, the client staying alive."""
    out = []
    while n > 0:
        send(PF_HELLO)
        tick(min(n, 50))
        n -= 50
        out += take()
    return out


def pf_plat(msgs):
    """The last `plat`: ({index: name} of the platforms, the ones being deleted)."""
    m = of_type(msgs, "plat")[-1]
    return {r["i"]: r["n"] for r in protocol._items(m["l"])}, protocol._items(m["dl"])


def pf_do(msg):
    send(msg)
    tick(1)
    return take()


pf_run(70)

# 1. Renaming.
msgs = pf_do({"t": "plat_name", "i": 2, "n": "Orbiter [item=iron-plate]"})
check(pf_two.name == "Orbiter [item=iron-plate]" and pf_plat(msgs)[0][2] == pf_two.name,
      f"plat_name: the platform has the name and `plat` says it at once: {of_type(msgs, 'plat')}")
check([r[3] for m in of_type(msgs, "surfs") for r in m["l"] if r[4] == 2] == [pf_two.name], f"and `surfs`: {of_type(msgs, 'surfs')}")
for bad in ("", "   ", "a\nb", "x" * 101, 7, None):
    msgs = pf_do({"t": "plat_name", "i": 2, "n": bad})
    check(pf_two.name == "Orbiter [item=iron-plate]" and any(m.get("rf") == 1 for m in of_type(msgs, "msg")), f"plat_name: {bad!r} is refused")
check("No such platform" in texts(pf_do({"t": "plat_name", "i": 9, "n": "Mine"})), "plat_name: no such platform")

# 2. Deleting: a countdown that is always given, the list of those being deleted, and back.
pf_ticks = int(lua.eval('package.loaded["scripts.platforms"].DELETE_TICKS'))
msgs = pf_do({"t": "plat_del", "i": 2})
names, deleted = pf_plat(msgs)
check(pf_data.destroyed_with == pf_ticks == 18000 and names == {1: "Platform 1"}
      and deleted == [[2, pf_two.name, pf_ticks, deleted[0][3]]] and deleted[0][3] != "" and of_type(msgs, "plat")[-1]["dt"] == pf_ticks,
      f"plat_del: out of the list, into the ones being deleted, with the time left and by whom: {deleted}")
check(not [r for m in of_type(msgs, "surfs") for r in m["l"] if r[4] == 2] and of_type(msgs, "surfs"), "and off the map's list of surfaces")
check(F.force_said[1][1] == "player-deleted-platform" and F.force_said[1][2] == pf_two.name, "the players in Factorio read it in the chat")
pf_data.destroyed_with = None
pf_data.scheduled_for_deletion = 500
msgs = pf_do({"t": "plat_del", "i": 2})
check(pf_data.destroyed_with is None and pf_plat(msgs)[1][0][2] == 500, "plat_del again doesn't start the time afresh")
msgs = pf_do({"t": "plat_del", "i": 2, "c": 1})
names, deleted = pf_plat(msgs)
check(pf_two.scheduled_for_deletion == 0 and 2 in names and deleted == [], f"plat_del c: it is back: {names} {deleted}")
# Deleted here, brought back in Factorio, deleted there: whoever that was, it wasn't this client.
pf_do({"t": "plat_del", "i": 2})
send({"t": "plat_board", "i": 2})
tick(1)
check("That platform is being deleted" in texts(take()), "nobody goes aboard a platform being deleted")
pf_two.cancel_deletion()
pf_run(70)
pf_data.scheduled_for_deletion = 900
deleted = pf_plat(pf_run(70))[1]
check(deleted and deleted[0][3] == "", f"plat dl: a deletion in Factorio isn't put down to whoever deleted it before: {deleted}")
pf_two.cancel_deletion()
pf_data.hidden = True
check(2 not in pf_plat(pf_run(70))[0], "a hidden platform isn't listed, as in Factorio")
pf_data.hidden = False

# Not one that somebody is on: the client's own character, in the hub, in the remote view of it, another player.
pf_refused = "Space platforms can't be deleted while passengers are on board."
pf_me = g.storage.f3d.puppet
pf_home = pf_me.surface
pf_me.teleport(lua.table_from({"x": 3, "y": 6}), pf_two.surface)
pf_run(5)
check(pf_refused in texts(pf_do({"t": "plat_del", "i": 2})) and pf_two.scheduled_for_deletion == 0, "plat_del: not with the character on it")
pf_me = g.storage.f3d.puppet
pf_me.teleport(lua.table_from({"x": 3, "y": 6}), pf_home)
pf_run(5)
F.entity_data(pf_me).hub = pf_two.hub
check(pf_refused in texts(pf_do({"t": "plat_del", "i": 2})), "nor with it in the hub")
F.entity_data(pf_me).hub = None
pf_away = F.make_offline_player(7, "Away", 0, 0)
F.player_data[pf_away].physical_surface = pf_two.surface
check(pf_refused in texts(pf_do({"t": "plat_del", "i": 2})), "nor with another player on it")
F.player_data[pf_away].physical_surface = pf_home
send({"t": "view", "si": pf_two.surface.index, "x": 0, "y": 0})
pf_run(5)
check(g.storage.f3d.surface_index == pf_two.surface.index, "the remote view looks at the platform")
pf_do({"t": "plat_del", "i": 2})
check(pf_two.scheduled_for_deletion == pf_ticks, "a remote view of it is nobody on board")
pf_do({"t": "plat_del", "i": 2, "c": 1})

# 3. Foundation lost without an event: the chunk is sent again, with the client on or looking at the platform.
send({"t": "focus", "x": 0, "y": 0, "r": 64})
send({"t": "sub", "c": [[x, y] for x in range(-1, 1) for y in range(-1, 1)]})
msgs = pf_run(60)
pf_tiles = {r[1]: r[0] for m in of_type(pf_first, "tprotos") for r in m["l"]}


def pf_chunk(msgs, cx, cy):
    got = [m for m in of_type(msgs, "chunk") if (m["cx"], m["cy"]) == (cx, cy)]
    return got[-1] if got else None


def pf_tile(chunk, x, y):
    at = (y % 32) * 32 + x % 32
    for i in range(0, len(chunk["tiles"]), 2):
        at -= chunk["tiles"][i + 1]
        if at < 0:
            return chunk["tiles"][i]


pf_was = pf_chunk(msgs, 0, 0)
check(pf_was and pf_tile(pf_was, 7, 7) == pf_tiles["space-platform-foundation"] and pf_was["n"] >= 4096 * (1024 - 64),
      f"a platform's chunk counts its empty tiles in `n`: {pf_was and pf_was['n']}")
msgs = pf_run(200)
check(not of_type(msgs, "chunk"), "nothing is sent again while nothing is lost")
pf_two.surface.set_tile(7, 7, "empty-space")
msgs = pf_run(40)
pf_now = pf_chunk(msgs, 0, 0)
check(pf_now and pf_tile(pf_now, 7, 7) == pf_tiles["empty-space"] and pf_now["n"] == pf_was["n"] + 4096 and pf_now["rv"] > pf_was["rv"],
      f"a tile lost without an event: its chunk again within a second: {pf_now and (pf_now['n'], pf_now['rv'])}")
check(len(of_type(msgs, "chunk")) == 1, "only that chunk")

# A building's event in the same chunk between the loss and the look doesn't hide the loss.
pf_two.surface.set_tile(6, 7, "empty-space")
g.package.loaded["scripts.world"].bump(pf_two.surface.index, lua.table_from({"x": 3, "y": 3}))
pf_now = pf_chunk(pf_run(40), 0, 0)
check(pf_now and pf_tile(pf_now, 6, 7) == pf_tiles["empty-space"], "found although an event raised the chunk's count meanwhile")


def pf_event(event, x, y, old, new):
    pf_two.surface.set_tile(x, y, new)
    F["raise"](event, lua.table_from({"surface_index": pf_two.surface.index, "tiles": lua.table_from([
        lua.table_from({"position": lua.table_from({"x": x, "y": y}), "old_tile": g.prototypes.tile[old]})])}))


pf_event("on_space_platform_built_tile", 7, 7, "empty-space", "space-platform-foundation")
msgs = pf_run(100)
check(of_type(msgs, "tiles") and not of_type(msgs, "chunk"), "a tile built with its event is told as before, and the chunk isn't sent again")
# (The next loss is found after it: the count followed the event.)
pf_two.surface.set_tile(5, 5, "empty-space")
check(pf_chunk(pf_run(40), 0, 0), "and the count goes on from there")
# A blast that breaks a tile says what was there (blasts.lua): the tile goes alone.
F["raise"]("on_script_trigger_effect", lua.table_from({"effect_id": "zenith-blast/t/-/100", "surface_index": pf_two.surface.index,
                                                       "target_position": lua.table_from({"x": 2.5, "y": 2.5})}))
pf_two.surface.set_tile(2, 2, "empty-space")
msgs = pf_run(100)
check([m["l"] for m in of_type(msgs, "tiles")] == [[2, 2, pf_tiles["empty-space"]]] and not of_type(msgs, "chunk"),
      f"a tile lost to a blast is told as a tile, its chunk isn't sent again: {of_type(msgs, 'tiles')}, {len(of_type(msgs, 'chunk'))} chunks")
# (The tiles above moved the chunk's revision: next_refresh sends it once more on its turn, one chunk every 300 ticks. First let that pass.
# Which chunk is next is chance: measured straight away, half the runs saw it.)
pf_run(300 * (len(dict(lua.globals().storage.f3d.subs)) + 1))
# The deck is counted, so of the two looks at a chunk's tiles in 300 ticks (near, far) only the far round's is taken.
pf_reads = lua.eval("""function(surface)
  local raw, count, n = surface.get_tile, surface.count_tiles_filtered, 0
  surface.get_tile = function(...) n = n + 1 return raw(...) end
  surface.count_tiles_filtered = function(...) -- (the stand-in's asks its own get_tile)
    local was, got = n, count(...)
    n = was
    return got
  end
  return function() surface.get_tile, surface.count_tiles_filtered = raw, count return n end
end""")(pf_two.surface)
pf_run(300)
pf_read = int(pf_reads())
check(pf_read <= 1024, f"a deck near by isn't read tile by tile while its tiles are counted: {pf_read} reads")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_damage off"}))
send({"t": "sub", "c": []})
pf_run(5)
send({"t": "sub", "c": [[0, 0]]})
pf_now = pf_chunk(pf_run(60), 0, 0)
check(pf_now and pf_now["n"] < 4096, f"plat_damage off: `n` is the entities alone, as before: {pf_now and pf_now['n']}")
# (The slow look at every chunk's ground, blast_ground, takes five seconds to come round: off, it finds nothing either.)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "blast_ground off"}))
pf_two.surface.set_tile(4, 4, "empty-space")
check(not of_type(pf_run(400), "chunk"), "and nobody looks for lost tiles")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "blast_ground default"}))
pf_now = pf_chunk(pf_run(400), 0, 0)
check(pf_now and pf_tile(pf_now, 4, 4) == pf_tiles["empty-space"], "with blast_ground on its slow look still finds one")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_damage default"}))

# 4. Damaged tiles.
def pf_damage(*rows):
    pf_data.damaged_tiles = lua.table_from([{"position": {"x": x, "y": y}, "damage": d} for x, y, d in rows], recursive=True)


pf_run(700)
pf_damage((3, 2, 35.0), (-4, 2, 0.2), (0, -5, 49.9))
msgs = of_type(pf_run(120), "ptd")
check([m["l"] for m in msgs] == [[0, -5, 49, -4, 2, 1, 3, 2, 35]] and msgs[0]["si"] == pf_two.surface.index,
      f"ptd: each tile with the health it lost, row by row, once: {msgs}")
pf_damage((3, 2, 35.0))
msgs = of_type(pf_run(700), "ptd")
check([m["l"] for m in msgs] == [[3, 2, 35]] * 2, f"ptd: on a change, and again after ten seconds: {msgs}")
pf_damage()
msgs = of_type(pf_run(60), "ptd")
check(len(msgs) == 1 and not msgs[0]["l"], f"ptd: an empty list when the last is mended: {msgs}")
pf_damage(*[(x, y, 10.0) for x in range(-30, 30) for y in range(-8, 8)])
msgs = of_type(pf_run(60), "ptd")
check(msgs and len(msgs[0]["l"]) == 900, f"ptd: at most 300 tiles: {msgs and len(msgs[0]['l'])}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_damage off"}))
msgs = of_type(pf_run(60), "ptd")
check(len(msgs) == 1 and not msgs[0]["l"], f"ptd: switched off, the list is emptied: {msgs}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_damage default"}))
pf_damage()

# 5. Thrown overboard.
def pf_throw(*rows):
    pf_data.ejected_items = lua.table_from([{"item": {"name": n, "quality": "normal"}, "position": {"x": x, "y": y},
                                             "movement": {"x": vx, "y": vy}, "platform_speed_at_creation": 0.0,
                                             "creation_tick": t, "expiration_tick": t + 1500} for n, x, y, vx, vy, t in rows], recursive=True)


pf_run(610)
pf_now = int(g.game.tick)
pf_a = ("iron-plate", 9.5, 1.0, 0.005, -0.001, pf_now - 3)
pf_throw(pf_a)
msgs = of_type(pf_run(60), "pej")
pf_row = [pf_items["iron-plate"], 2432, 256, 77, -15, pf_now - 3, pf_now + 1497]
check(len(msgs) == 1 and msgs[0]["l"] == [pf_row], f"pej: the item, its launch, its movement a second and its two ticks, once: {msgs}")
g.storage.f3d.hull_said.all_at = g.game.tick
pf_throw(pf_a, ("copper-plate", 9.5, 3.0, 0.005, 0.0, int(g.game.tick)))
msgs = of_type(pf_run(60), "pej")
check([r[0] for m in msgs for r in m["l"]] == [pf_items["copper-plate"]], f"pej: then only the new one: {msgs}")
msgs = of_type(pf_run(660), "pej")
check(any(len(m["l"]) == 2 for m in msgs), f"pej: all of them again within ten seconds, for what got lost: {msgs}")
# The game's own form: the movement as a plain pair (it stopped this step on every platform something was thrown from).
pf_run(610)
pf_throw()
pf_data.eject_item(lua.table_from({"name": "iron-plate", "count": 1}), lua.table_from([9.5, 1.0]), lua.table_from([0.005, -0.001]))
msgs = of_type(pf_run(60), "pej")
check([r[3:5] for m in msgs for r in m["l"]] == [[77, -15]], f"pej: a movement as a plain pair reads the same: {msgs}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_ejected off"}))
check(not of_type(pf_run(700), "pej"), "plat_ejected off: not sent")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "plat_ejected default"}))

# The character travels while the view is on the platform: the view stays, as Factorio's.
pf_me = g.storage.f3d.puppet
pf_other = pf_one.surface
pf_me.teleport(lua.table_from({"x": 3, "y": 6}), pf_other)
pf_run(5)
check(g.storage.f3d.view_si == pf_two.surface.index and g.storage.f3d.surface_index == pf_two.surface.index,
      "the character moves to a third surface: the remote view stays")
check(of_type(pf_run(5), "me")[-1].get("csi") == pf_other.index, "and `me` says where the character is (`csi`)")
pf_me = g.storage.f3d.puppet
pf_me.teleport(lua.table_from({"x": 3, "y": 6}), pf_home)
pf_run(5)

# 6. The platform is gone while the client looks at it: the view goes home.
F["raise"]("on_surface_deleted", lua.table_from({"surface_index": pf_two.surface.index}))
pf_run(5)
check(g.storage.f3d.view_si is None and g.storage.f3d.surface_index == pf_home.index and g.storage.f3d.hull is None,
      "the watched platform deleted: the world is the character's again")

# 7. The last platform gone: `plat` says so at the next second, not ten later.
pf_run(70)
for pf_n in (1, 2):
    pf_force.platforms[pf_n] = None
msgs = pf_run(60)
check(bool(of_type(msgs, "plat")) and pf_plat(msgs) == ({}, []), f"the last platform gone: an empty `plat` at once: {of_type(msgs, 'plat')}")
