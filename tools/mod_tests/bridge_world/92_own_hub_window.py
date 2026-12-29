# Bridge test slice 92_own_hub_window.py
# The window of the platform hub the character sits in is no remote view, though the client is in its own (`open` with
# `rv`): items go both ways between the character and the hub, as in Factorio. A hub looked at from elsewhere takes and
# gives none (`gui.far`), only its own two inventories trade.

fresh_world()

send({"t": "hello", "v": 1, "sid": "oh", "w": 1})
tick(4)
take()
oh_c = g.storage.f3d.puppet
# As in the game, a character reaches nothing on another surface (the stand-in Factorio measures the distance alone).
lua.eval("""function(c)
  local data = F.entity_data(c)
  local near = data.can_reach_entity
  data.can_reach_entity = function(e) return e.surface.index == data.surface.index and near(e) end
end""")(oh_c)


def oh_platform(name):
    made = g.game.forces.player.create_space_platform(lua.table_from(
        {"name": name, "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
    made.apply_starter_pack()
    return made


oh_mine, oh_other = oh_platform("mine"), oh_platform("other")


def oh_count(inventory, item="iron-plate"):
    return inventory.get_item_count(item)


oh_empty = lua.eval("function(inventory) for i = 1, #inventory do inventory[i].clear() end end")


def oh_parts(hub):
    return (hub.get_inventory(g.defines.inventory.hub_main), hub.get_inventory(g.defines.inventory.hub_trash))


def oh_open(plat):
    """The hub's window as the client opens it from its remote view; its last `gui`."""
    send(dict(open_cmd(plat.hub), rv=1, si=plat.surface.index))
    tick(2)
    shown = guis(take(), plat.hub)
    return shown[-1] if shown else {}


def oh_xfer(plat, role, **more):
    send(dict({"t": "xfer", "k": "stack", "from": role, "fi": 1, "u": plat.hub.unit_number}, **more))
    tick(2)
    return texts(take())


oh_main = oh_c.get_main_inventory()
oh_empty(oh_main)
oh_main.insert(lua.table_from({"name": "iron-plate", "count": 40}))
oh_chest, oh_trash = oh_parts(oh_mine.hub)
oh_empty(oh_chest)

# 1. From the ground: the window is there, for its settings; the character's items stay out of it.
shown = oh_open(oh_mine)
check(shown.get("kind") == "hub" and shown.get("far") == 1, f"own hub: from the ground a hub is far: {shown.get('kind')} {shown.get('far')}")
said = oh_xfer(oh_mine, "main")
check(oh_count(oh_main) == 40 and oh_count(oh_chest) == 0 and "Out of reach" in said, f"own hub: and takes nothing from the character: {said}")
send({"t": "close"})

# 2. Inside it: in reach, though the client says `rv`.
oh_c.teleport(oh_mine.hub.position, oh_mine.surface)
F.entity_data(oh_c).hub = oh_mine.hub
tick(2)
take()
shown = oh_open(oh_mine)
check(shown.get("kind") == "hub" and "far" not in shown, f"own hub: from inside the hub isn't far: {shown.get('far')}")
said = oh_xfer(oh_mine, "main")
check(oh_count(oh_main) == 0 and oh_count(oh_chest) == 40, f"own hub: Shift+click puts the character's stack into the hub: {said}")
said = oh_xfer(oh_mine, "chest")
check(oh_count(oh_main) == 40 and oh_count(oh_chest) == 0 and oh_count(oh_trash) == 0,
      f"own hub: Shift+click takes the hub's stack to the character, not to the hub's trash: {said}")
send({"t": "move", "from": "main", "fi": 1, "to": "chest", "ti": 3, "n": 15, "u": oh_mine.hub.unit_number})
tick(2)
check(oh_count(oh_main) == 25 and oh_chest[3].valid_for_read and oh_chest[3].count == 15, f"own hub: a held stack put down in the hub: {texts(take())}")
send({"t": "move", "from": "chest", "fi": 3, "to": "main", "ti": 4, "n": 0, "u": oh_mine.hub.unit_number})
tick(2)
check(oh_count(oh_main) == 40 and oh_count(oh_chest) == 0, f"own hub: and one taken from it: {texts(take())}")
oh_trash.insert(lua.table_from({"name": "copper-plate", "count": 5}))
said = oh_xfer(oh_mine, "trash")
check(oh_count(oh_main, "copper-plate") == 5 and oh_count(oh_trash, "copper-plate") == 0, f"own hub: its trash goes to the character too: {said}")

# The character's own trash and the hub's have the same slot numbers: with `fc` the character's stack moves, by a click and by Shift+click.
oh_own = oh_c.get_inventory(g.defines.inventory.character_trash)
for oh_cmd in ({"t": "xfer", "from": "trash", "fi": 1, "k": "stack"}, {"t": "move", "from": "trash", "fi": 1, "to": "chest", "ti": 1, "n": 0}):
    for inv in (oh_chest, oh_trash, oh_own):
        oh_empty(inv)
    oh_own[1].set_stack(lua.table_from({"name": "copper-plate", "count": 8}))
    oh_trash[1].set_stack(lua.table_from({"name": "wood", "count": 6}))
    send(dict(oh_cmd, u=oh_mine.hub.unit_number, fc=1))
    tick(2)
    check(oh_count(oh_own, "copper-plate") == 0 and oh_count(oh_chest, "copper-plate") == 8 and oh_count(oh_trash, "wood") == 6,
          f"own hub: {oh_cmd['t']} from the character's own trash leaves the hub's alone: {texts(take())}")

# 3. Another platform's hub, looked at from inside the own one: far, only its two inventories trade.
far_chest, far_trash = oh_parts(oh_other.hub)
oh_empty(far_chest)
far_chest.insert(lua.table_from({"name": "iron-plate", "count": 7}))
send({"t": "view", "si": oh_other.surface.index, "x": 0, "y": 0})
tick(2)
take()
shown = oh_open(oh_other)
check(shown.get("kind") == "hub" and shown.get("far") == 1, f"own hub: another platform's is far: {shown.get('far')}")
said = oh_xfer(oh_other, "main")
check(oh_count(oh_main) == 40 and oh_count(far_chest) == 7 and "Out of reach" in said, f"own hub: which takes nothing from the character: {said}")
said = oh_xfer(oh_other, "chest", trash=1)
check(oh_count(oh_main) == 40 and oh_count(far_chest) == 0 and oh_count(far_trash) == 7, f"own hub: and trades with its own trash only: {said} {oh_count(oh_main)} {oh_count(far_chest)} {oh_count(far_trash)}")
