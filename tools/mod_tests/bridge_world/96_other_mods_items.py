# Bridge test slice 96_other_mods_items.py
# Buildings and items that carry another mod's own data (an item-with-tags, as Factorissimo's packed factories): with
# nobody for that mod to hear from, the character doesn't take such a building up bare (stacks.taken_bare); placing such
# an item hands its data to the mod with the building (building.lua, tell_tags).

fresh_world()
send({"t": "hello", "v": 1, "sid": "om", "w": 1})
tick(30)
om_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
om_me = g.storage.f3d.puppet
om_bag = om_me.get_main_inventory()
om_x, om_y = math.floor(om_me.position.x) + 3.5, math.floor(om_me.position.y) - 2.5
send({"t": "sub", "c": [[int(om_x // 32) + dx, int(om_y // 32) + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]})
tick(30)
take()
# A "factory": placed by its plain item, mined as the packed one.
lua.execute("""
local box = prototypes.entity["small-lamp"]
box.fast_replaceable_group = "container"
prototypes.entity["wooden-chest"].fast_replaceable_group = "container"
box.mineable_properties = { minable = true, mining_time = 0.1, products = { { type = "item", name = "packed-factory", amount = 1 } } }
prototypes.item["packed-factory"] = { name = "packed-factory", type = "item-with-tags", place_result = box, stack_size = 1 }
""")
OM_WHY = "Another mod keeps its data in this: let robots take it, or pick it up in Factorio"


def om_mine(e):
    for _ in range(10):
        if not e.valid:
            break
        send({"t": "hello", "v": 1, "sid": "om", "w": 1})
        send({"t": "mine", "u": e.unit_number, "p": om_eid.get(e.name, 0), "x": fixed(e.position.x), "y": fixed(e.position.y)})
        tick(15)
    send({"t": "mine_stop"})
    tick(1)
    return {m["text"] for m in of_type(take(), "msg")}


om_has = lambda name: om_bag.get_item_count(name)

om_box = spawn("small-lamp", om_x, om_y, force="player")
om_said = om_mine(om_box)
check(om_box.valid and om_has("packed-factory") == 0 and om_said == {OM_WHY},
      f"another mod's building isn't mined bare, the player is told why: standing {om_box.valid}, {om_has('packed-factory')} in the bag, {om_said}")
om_bag.insert(lua.table_from({"name": "wooden-chest", "count": 2}))
send({"t": "build", "item": "wooden-chest", "x": fixed(om_x), "y": fixed(om_y), "d": 0})
tick(1)
om_said = {m["text"] for m in of_type(take(), "msg")}
check(om_box.valid and om_has("packed-factory") == 0 and om_has("wooden-chest") == 2 and om_said == {OM_WHY},
      f"nor built over: standing {om_box.valid}, {om_has('wooden-chest')} chests left, {om_said}")
om_plain = spawn("wooden-chest", om_x, om_y + 2, force="player")
om_said = om_mine(om_plain)
check(not om_plain.valid and om_has("wooden-chest") == 3 and not om_said, f"any other building is mined as ever: {om_plain.valid}, {om_said}")
om_box.destroy()

# Placing: what the mod hears, with its tags and how many of its packed items were still in the bag then.
om_heard = lua.eval("""function()
  local list = {}
  for _, name in ipairs({ "script_raised_built", "script_raised_revive" }) do
    local id = defines.events[name]
    local was = F.handlers[id]
    F.handlers[id] = function(e)
      list[#list + 1] = name .. " " .. tostring(e.tags and e.tags.id) .. " "
        .. storage.f3d.puppet.get_main_inventory().get_item_count({ name = "packed-factory", quality = e.entity.quality.name })
      return was(e)
    end
  end
  return function() local out = table.concat(list, ", ") list = {} return out end
end""")()


def om_place(tags=None, quality=None, ghost=None, stuck=False):
    """One packed factory placed at (om_x, om_y), over a ghost with the tags `ghost` (`stuck`: one the game doesn't revive):
    what the mod heard, what stands there."""
    stack = {"name": "packed-factory", "count": 1, **({"tags": tags} if tags else {}), **({"quality": quality} if quality else {})}
    if ghost:
        om_g = spawn("entity-ghost", om_x, om_y, inner_name="small-lamp", tags=ghost, force="player")
        if stuck:
            F.datas[om_g].revive = lua.eval("function() return nil end")
    for i in range(1, 4):
        om_bag[i].clear()
    om_bag[1].set_stack(lua.table_from(stack, recursive=True))
    send({"t": "hello", "v": 1, "sid": "om", "w": 1})
    tick(1)
    take()
    om_heard()
    send({"t": "build", "item": "packed-factory", "x": fixed(om_x), "y": fixed(om_y), "d": 0, "hs": 1, **({"q": quality} if quality else {})})
    tick(1)
    there = [e for e in F.surface.entities.values() if e.valid and e.name in ("small-lamp", "entity-ghost") and e.position.x == om_x and e.position.y == om_y]
    adds = [m for m in of_type(take(), "add") if m["e"][1] == om_eid["small-lamp"]]
    out = (om_heard(), [(e.name, e.quality.name) for e in there], len(adds), om_has("packed-factory"))
    for e in there:
        e.destroy()
    return out


for om_case, om_want in (
        ({"tags": {"id": 7}}, ("script_raised_revive 7 0", [("small-lamp", "normal")], 1, 0)),
        ({"tags": {"id": 7}, "ghost": {"id": 1}}, ("script_raised_revive 7 0", [("small-lamp", "normal")], 1, 0)),
        ({}, ("script_raised_built nil 1", [("small-lamp", "normal")], 1, 0)),
        ({"ghost": {"id": 1}, "stuck": True}, ("script_raised_revive 1 0", [("small-lamp", "normal")], 1, 0)),
        ({"ghost": {"id": 1}, "quality": "rare"}, ("script_raised_revive 1 0", [("small-lamp", "rare")], 1, 0)),
        ({"tags": {"id": 7}, "ghost": {"id": 1}, "quality": "rare"}, ("script_raised_revive 7 0", [("small-lamp", "rare")], 1, 0))):
    om_got = om_place(**om_case)
    check(om_got == om_want, f"placing with {om_case or 'no data'}: its mod hears of it once, with the data, the item spent: {om_got}, wanted {om_want}")
om_box = spawn("small-lamp", om_x, om_y, force="player")

# With a connected player to act as, Factorio tells the mod: mined.
F.multiplayer = False
om_player = F.make_player(om_me)
om_said = om_mine(om_box)
check(not om_box.valid and om_has("packed-factory") == 1 and "on_player_mined_entity" in list(F.player_events.values()),
      f"as a connected player it is mined, its mod hears of it: standing {om_box.valid}, {om_said}")
