# Bridge test slice 91_replace_keeps_items.py
# Building over something (building.lua): what the new building can't hold goes to the player, then on the ground, as
# Factorio's own fast replace does; nothing vanishes and nothing doubles. Checked: a big chest with a smaller one built
# over it, a fuelled burner inserter, a loaded belt and an underground's tunnel, an underground pair whose other end the
# game upgrades too; the old building comes back once, in its quality and as damaged as it stood. And building onto a
# ghost: the item in the hand stands there, with what the ghost had (settings, recipe, wires, requests) and what the
# item has of its own (equipment, name, colour, requests); what lay on the ground there comes to the player.

fresh_world()

send({"t": "hello", "v": 1, "sid": "rk", "w": 1})
send({"t": "sub", "c": [[0, 0], [0, -1]]})
F.charted["0,0"] = F.charted["0,-1"] = True
tick(30)
take()
rk_c = g.storage.f3d.puppet
rk_main = rk_c.get_main_inventory()
F.chest_slots = lua.eval('function(e) return e.quality.name == "legendary" and 12 or 4 end')
lua.execute("""
prototypes.entity["wooden-chest"].fast_replaceable_group = "container"
prototypes.entity["burner-inserter"].fast_replaceable_group = "inserter"
prototypes.entity["bulk-inserter"].fast_replaceable_group = "inserter"
prototypes.item["bulk-inserter"] = prototypes.item["bulk-inserter"] or { name = "bulk-inserter", place_result = prototypes.entity["bulk-inserter"] }
""")
rk_clear = lua.eval("""function()
  local main = storage.f3d.puppet.get_main_inventory()
  for i = 1, #main do main[i].clear() end
  for i = #F.spilled, 1, -1 do F.spilled[i] = nil end
  F.inventory_space = 1000000
end""")

rk_find = lua.eval("""function(name, quality)
  local st = storage.f3d.puppet.get_main_inventory().find_item_stack({ name = name, quality = quality })
  return st
end""")


def rk_bag(name, quality="normal"):
    return rk_main.get_item_count(lua.table_from({"name": name, "quality": quality}))


def rk_ground(name):
    return sum(s.count for s in F.spilled.values() if s.name == name)


def rk_put(name, count=1, slot=1, quality="normal", **data):
    if quality != "normal":
        data["quality"] = quality
    rk_main[slot].set_stack(lua.table_from({"name": name, "count": count, **data}))


def rk_build(item, x, y, d=0, q=None, hs=1):
    send({"t": "hello", "v": 1, "sid": "rk", "w": 1})
    take()
    send({"t": "build", "item": item, "x": fixed(x), "y": fixed(y), "d": d, "hs": hs, **({"q": q} if q else {})})
    tick(1)
    return take()


def rk_at(name, x, y):
    return next((e for e in F.surface.entities.values()
                 if e.valid and e.name == name and e.position.x == x and e.position.y == y), None)


def rk_big_chest(plates=1100):
    old = spawn("wooden-chest", 3.5, 0.5, force="player", quality="legendary")
    old.get_inventory(1).insert(lua.table_from({"name": "iron-plate", "count": plates}))
    return old


# A chest of 12 slots with 11 stacks, one of 4 slots over it.
rk_clear()
rk_old = rk_big_chest()
rk_old.health = 50
rk_unit = rk_old.unit_number
rk_put("wooden-chest")
rk_msgs = rk_build("wooden-chest", 3.5, 0.5)
rk_new = rk_at("wooden-chest", 3.5, 0.5)
rk_in = rk_new.get_inventory(1).get_item_count("iron-plate")
check(rk_new.quality.name == "normal" and rk_in == 400 and rk_bag("iron-plate") == 700 and rk_ground("iron-plate") == 0,
      f"a smaller chest over a full one: its other stacks go to the player: {rk_in} in it, {rk_bag('iron-plate')} in the bag")
rk_back = rk_find("wooden-chest", "legendary")
check(rk_bag("wooden-chest", "legendary") == 1 and rk_bag("wooden-chest") == 0 and rk_back.health == 0.5,
      f"the old chest comes back once, in its quality and as damaged as it stood, the new one is paid for: "
      f"{rk_bag('wooden-chest', 'legendary')}, {rk_bag('wooden-chest')}, {rk_back and rk_back.health}")
check([m["u"] for m in of_type(rk_msgs, "del")] == [rk_unit], f"its `del` is sent once: {of_type(rk_msgs, 'del')}")
rk_new.destroy()

# The bag nearly full: the rest on the ground.
rk_clear()
rk_big_chest()
rk_put("wooden-chest")
F.inventory_space = 101
rk_build("wooden-chest", 3.5, 0.5)
rk_new = rk_at("wooden-chest", 3.5, 0.5)
rk_in = rk_new.get_inventory(1).get_item_count("iron-plate")
check(rk_in + rk_bag("iron-plate") + rk_ground("iron-plate") == 1100 and rk_ground("iron-plate") > 0
      and rk_bag("wooden-chest", "legendary") + rk_ground("wooden-chest") == 1,
      f"a full bag: what doesn't fit is on the ground: {rk_in} in the chest, {rk_bag('iron-plate')} in the bag, {rk_ground('iron-plate')} spilled")
rk_new.destroy()

# A burner inserter's coal.
rk_clear()
rk_old = spawn("burner-inserter", 5.5, 0.5, force="player")
F.inventories[rk_old].fuel.insert(lua.table_from({"name": "coal", "count": 5}))
rk_put("bulk-inserter")
rk_build("bulk-inserter", 5.5, 0.5)
check(rk_at("bulk-inserter", 5.5, 0.5) is not None and rk_bag("coal") == 5 and rk_bag("burner-inserter") == 1 and rk_bag("bulk-inserter") == 0,
      f"an inserter over a burner inserter: its fuel comes along: {rk_bag('coal')} coal, {rk_bag('burner-inserter')} burner inserter")

# A belt over an underground's end: what was in the tunnel.
rk_clear()
rk_a = spawn("underground-belt", 0.5, 6.5, force="player", direction=4, type="input")
rk_b = spawn("underground-belt", 3.5, 6.5, force="player", direction=4, type="output")
F.pair_undergrounds(rk_a, rk_b)
F.put_on_belt(rk_a, 3, "iron-plate", 0.5, 88001)
F.put_on_belt(rk_a, 4, "iron-plate", 0.5, 88002)
rk_put("transport-belt")
rk_build("transport-belt", 0.5, 6.5, 4)
check(rk_at("transport-belt", 0.5, 6.5) is not None and rk_bag("iron-plate") == 2 and rk_bag("underground-belt") == 1 and rk_b.valid,
      f"a belt over an underground's end: the tunnel's items come along: {rk_bag('iron-plate')} plates, {rk_bag('underground-belt')} underground")

# An underground over one of a pair: only that end goes, or the game takes the other one with it. Then both are paid for;
# with one in the bag the player keeps no old one for the end that cost nothing.
for rk_both, rk_have, rk_want in ((False, 3, (2, 1)), (True, 3, (1, 2)), (True, 1, (0, 1))):
    rk_clear()
    F.both_ends = rk_both
    for e in list(F.surface.entities.values()):
        if e.valid and e.name in ("underground-belt", "transport-belt"):
            e.destroy()
    rk_a = spawn("underground-belt", 0.5, 6.5, force="player", direction=4, type="input", quality="rare")
    rk_b = spawn("underground-belt", 3.5, 6.5, force="player", direction=4, type="output", quality="rare")
    F.pair_undergrounds(rk_a, rk_b)
    rk_units = {rk_a.unit_number, rk_b.unit_number} if rk_both else {rk_a.unit_number}
    rk_put("underground-belt", rk_have)
    rk_msgs = rk_build("underground-belt", 0.5, 6.5, 4)
    rk_got = (rk_bag("underground-belt"), rk_bag("underground-belt", "rare"))
    rk_far = rk_at("underground-belt", 3.5, 6.5)
    check(rk_got == rk_want and (rk_far.quality.name == "normal") == rk_both,
          f"an underground over one of a rare pair, {rk_have} in the bag, {'both ends' if rk_both else 'one end'} replaced: "
          f"(normal, rare) in it {rk_got}, wanted {rk_want}")
    check({m["u"] for m in of_type(rk_msgs, "del")} == rk_units and (not rk_both or rk_far.unit_number in {m["e"][0] for m in of_type(rk_msgs, "add")}),
          f"  and the client hears of each: del {[m['u'] for m in of_type(rk_msgs, 'del')]}, add {[m['e'][0] for m in of_type(rk_msgs, 'add')]}")
F.both_ends = False

# A faster underground over one end of a pair: a script's build changes only that one, so the bridge changes the other
# too, as Factorio's own fast replace does, when the player has one for it. Both old ones come back.
lua.execute("""
local base = prototypes.entity["underground-belt"]
local fast = {}
for k, v in pairs(base) do fast[k] = v end
fast.name, fast.max_underground_distance = "fast-underground-belt", 7
fast.items_to_place_this = { { name = fast.name, count = 1 } }
fast.mineable_properties = { minable = true, mining_time = 0.5, products = { { type = "item", name = fast.name, amount = 1 } } }
prototypes.entity[fast.name] = fast
prototypes.item[fast.name] = { name = fast.name, place_result = fast, stack_size = 50 }
""")
for rk_x, rk_have in ((0.5, 2), (3.5, 2), (0.5, 1)):
    rk_clear()
    for e in list(F.surface.entities.values()):
        if e.valid and e.name in ("underground-belt", "fast-underground-belt", "transport-belt"):
            e.destroy()
    rk_a = spawn("underground-belt", 0.5, 6.5, force="player", direction=4, type="input")
    rk_b = spawn("underground-belt", 3.5, 6.5, force="player", direction=4, type="output")
    F.pair_undergrounds(rk_a, rk_b)
    rk_put("fast-underground-belt", rk_have)
    rk_build("fast-underground-belt", rk_x, 6.5, 4)
    rk_new = [rk_at("fast-underground-belt", x, 6.5) for x in (0.5, 3.5)]
    rk_got = ([e and e.belt_to_ground_type for e in rk_new], rk_bag("underground-belt"), rk_bag("fast-underground-belt"))
    rk_want = (["input", "output"], 2, 0) if rk_have == 2 else (["input", None], 1, 0)
    check(rk_got == rk_want, f"a faster underground over the end at {rk_x}, {rk_have} in the bag: {rk_got}, wanted {rk_want}")

# Built facing back over an end, the new one can't join the other: that one stays, and only one is paid.
rk_clear()
for e in list(F.surface.entities.values()):
    if e.valid and e.name in ("underground-belt", "fast-underground-belt", "transport-belt"):
        e.destroy()
rk_a = spawn("underground-belt", 0.5, 6.5, force="player", direction=4, type="input")
rk_b = spawn("underground-belt", 3.5, 6.5, force="player", direction=4, type="output")
F.pair_undergrounds(rk_a, rk_b)
rk_put("fast-underground-belt", 2)
rk_build("fast-underground-belt", 0.5, 6.5, 12)
check(rk_b.valid and rk_bag("underground-belt") == 1 and rk_bag("fast-underground-belt") == 1,
      f"a faster underground built back over an end leaves the other: {rk_bag('underground-belt')} old, "
      f"{rk_bag('fast-underground-belt')} fast in the bag")

# A vehicle with equipment built onto its own ghost: made of the stack itself, so its grid comes along; the stack read is
# the one that goes, whichever slot it lies in, so the equipment isn't there twice either.
lua.execute("""
prototypes.item.tank = { name = "tank", place_result = prototypes.entity.tank, stack_size = 1 }
prototypes.entity.tank.fast_replaceable_group = nil
""")
rk_tank = lua.eval("""function(slot)
  local grid = F.make_grid(6, 6)
  grid.put({ name = "battery-equipment" })
  storage.f3d.puppet.get_main_inventory()[slot].set_stack({ name = "tank", count = 1, health = 0.5, grid = grid })
end""")
rk_grid = lua.eval("function(o) return o.grid and #o.grid.equipment or 0 end")
for rk_hs, rk_how in ((1, "out of the hand"), (0, "with none in the hand")):
    rk_clear()
    rk_tank(1)
    rk_put("tank", slot=2)
    rk_build("tank", 3.5, -5, hs=1 if rk_hs else 0)  # (the way it always worked: free ground)
    check(rk_grid(rk_at("tank", 3.5, -5)) == 1 and rk_bag("tank") == 1 and rk_grid(rk_find("tank", "normal")) == 0,
          f"a tank with a battery on free ground, {rk_how}: it is that one that goes")
    rk_at("tank", 3.5, -5).destroy()
    rk_clear()
    rk_tank(1)
    rk_put("tank", slot=2)
    send({"t": "build", "item": "tank", "x": fixed(3.5), "y": fixed(-5), "d": 0, "ghost": 1})
    rk_ghost = next(e for e in F.surface.entities.values() if e.valid and e.type == "entity-ghost" and e.ghost_name == "tank")
    rk_ghost.insert_plan = lua.table_from([{"id": {"name": "coal"}, "items": {"in_inventory": [{"inventory": 1, "stack": 0, "count": 5}]}}],
                                          recursive=True)
    rk_unit = rk_ghost.unit_number
    rk_msgs = rk_build("tank", 3.5, -5, hs=rk_hs)
    rk_new = rk_at("tank", 3.5, -5)
    check(rk_new is not None and rk_grid(rk_new) == 1 and rk_new.health / rk_new.max_health == 0.5 and not rk_ghost.valid,
          f"onto its own ghost, {rk_how}: the battery is in it, as damaged as it was: {rk_new and rk_grid(rk_new)}")
    check(rk_bag("tank") == 1 and rk_grid(rk_find("tank", "normal")) == 0,
          f"  the tank left in the bag is the empty one: {rk_bag('tank')} with {rk_grid(rk_find('tank', 'normal'))} equipment")
    check(rk_unit in {m["u"] for m in of_type(rk_msgs, "del")}, "  the ghost's `del` is sent")
    rk_proxy = F.proxies[rk_new] if rk_new else None
    check(rk_proxy is not None and rk_proxy.insert_plan[1].id.name == "coal", "  what the ghost asked robots for, the tank asks for")
    rk_new.destroy()

# A ghost of one quality, an item of another: the item in the hand is what stands there, with the ghost's settings. Both
# for a machine the game can replace (fast_replaceable_group) and for one it can't.
rk_group = lua.eval('function(g) prototypes.entity["assembling-machine-1"].fast_replaceable_group = g end')
for rk_g in ("assembling-machine", None):
    rk_group(rk_g)
    for rk_gq, rk_q in (("normal", "legendary"), ("legendary", "normal"), ("rare", "rare")):
        rk_clear()
        send({"t": "build", "item": "assembling-machine-1", "x": fixed(3.5), "y": fixed(-4.5), "d": 0, "ghost": 1, "q": rk_gq})
        rk_ghost = next(e for e in F.surface.entities.values()
                        if e.valid and e.type == "entity-ghost" and e.ghost_name == "assembling-machine-1")
        check(rk_ghost.quality.name == rk_gq, f"a {rk_gq} ghost stands there: {rk_ghost.quality.name}")
        rk_ghost.set_recipe("iron-gear-wheel")
        rk_unit = rk_ghost.unit_number
        rk_put("assembling-machine-1", 2, quality=rk_q, health=0.5)
        rk_msgs = rk_build("assembling-machine-1", 3.5, -4.5, q=rk_q)
        rk_all = [e for e in F.surface.entities.values() if e.valid and e.name == "assembling-machine-1"]
        rk_new = rk_at("assembling-machine-1", 3.5, -4.5)
        rk_recipe = lua.eval("function(e) local r = e and e.get_recipe() return r and r.name end")(rk_new)
        check(len(rk_all) == 1 and rk_new.quality.name == rk_q and rk_recipe == "iron-gear-wheel" and not rk_ghost.valid
              and rk_new.health / rk_new.max_health == 0.5,
              f"a {rk_q} machine onto a {rk_gq} ghost, group {rk_g}: a {rk_new and rk_new.quality.name} one stands there, "
              f"its recipe {rk_recipe}")
        check(rk_bag("assembling-machine-1", rk_q) == 1 and (rk_q == rk_gq or rk_bag("assembling-machine-1", rk_gq) == 0)
              and rk_ground("assembling-machine-1") == 0,
              f"  one is paid, none comes back for the ghost: {rk_bag('assembling-machine-1', rk_q)} left")
        check([m["u"] for m in of_type(rk_msgs, "del")] == [rk_unit]
              and [m["e"][0] for m in of_type(rk_msgs, "add")] == [rk_new.unit_number],
              f"  the client hears of the ghost going and of one machine: {of_type(rk_msgs, 'del')}, {len(of_type(rk_msgs, 'add'))} add")
        rk_new.destroy()
rk_group(None)

# --- what the ghost had -------------------------------------------------------------------------------------------
lua.execute("""
for _, n in pairs({ "display-panel", "spidertron" }) do
  prototypes.item[n] = prototypes.item[n] or { name = n, place_result = prototypes.entity[n], stack_size = 1 }
  prototypes.entity[n].fast_replaceable_group = nil
end
""")
RK_RED, RK_GREEN = g.defines.wire_connector_id.circuit_red, g.defines.wire_connector_id.circuit_green
rk_wire = lua.eval("function(a, ida, b, idb) a.get_wire_connector(ida, true).connect_to(b.get_wire_connector(idb, true), false) end")
# How many wires of an entity end at the other.
rk_wired = lua.eval("""function(e, id, other)
  local n = 0
  for _, conn in pairs(e.get_wire_connector(id, true).connections) do
    if conn.target.owner == other then n = n + 1 end
  end
  return n
end""")
rk_pole = spawn("small-electric-pole", 9.5, -4.5, force="player")


def rk_ghost_of(name, x, y, q="normal"):
    send({"t": "build", "item": name, "x": fixed(x), "y": fixed(y), "d": 0, "ghost": 1, "q": q})
    tick(1)
    return next(e for e in F.surface.entities.values() if e.valid and e.type == "entity-ghost" and e.ghost_name == name)


def rk_gone(name):
    for e in list(F.surface.entities.values()):
        if e.valid and (e.name == name or e.type == "entity-ghost" and e.ghost_name == name):
            e.destroy()


# Its wires: a panel of another quality has no fast replace, so it is made anew.
for rk_q in ("rare", "normal"):
    rk_clear()
    rk_ghost = rk_ghost_of("display-panel", 3.5, -4.5)
    rk_ghost.display_panel_text = "iron"
    rk_wire(rk_ghost, RK_RED, rk_pole, RK_RED)
    rk_wire(rk_ghost, RK_GREEN, rk_pole, RK_GREEN)
    rk_put("display-panel", 2, quality=rk_q)
    rk_build("display-panel", 3.5, -4.5, q=rk_q)
    rk_new = rk_at("display-panel", 3.5, -4.5)
    check(rk_new is not None and rk_new.quality.name == rk_q and rk_wired(rk_new, RK_RED, rk_pole) == 1
          and rk_wired(rk_new, RK_GREEN, rk_pole) == 1 and rk_bag("display-panel", rk_q) == 1 and not rk_ghost.valid
          and (rk_q == "normal" or rk_new.display_panel_text == "iron"),
          f"a {rk_q} display panel onto a normal ghost wired to a pole: both wires are on it, and its text")
    rk_gone("display-panel")

# A replace the game refuses, by answering nothing or by an error: the machine is made anew, with recipe, wire, request.
rk_group("assembling-machine")
rk_refuse = lua.eval("""function(how, all)
  F.wont_build = how and function(p)
    return p.name == "assembling-machine-1" and p.item and (all or p.fast_replace) and how or nil
  end or nil
end""")
rk_recipe_of = lua.eval("function(e) local r = e and e.get_recipe() return r and r.name end")
for rk_how in ("nil", "error"):
    for rk_all in (False, True):
        rk_clear()
        rk_ghost = rk_ghost_of("assembling-machine-1", 3.5, -4.5)
        rk_ghost.set_recipe("iron-gear-wheel")
        rk_wire(rk_ghost, RK_RED, rk_pole, RK_RED)
        rk_unit = rk_ghost.unit_number
        rk_put("assembling-machine-1", 2, quality="rare")
        rk_refuse(rk_how, rk_all)
        rk_msgs = rk_build("assembling-machine-1", 3.5, -4.5, q="rare")
        rk_refuse(None, False)
        rk_new = rk_at("assembling-machine-1", 3.5, -4.5)
        rk_dels = [m["u"] for m in of_type(rk_msgs, "del")]
        if rk_all:
            check(rk_new is None and rk_bag("assembling-machine-1", "rare") == 2 and rk_unit in rk_dels
                  and len(of_type(rk_msgs, "msg")) == 1,
                  f"nothing can be built there ({rk_how}): nothing stands there, nothing is paid, the player is told: "
                  f"{rk_bag('assembling-machine-1', 'rare')} left, del {rk_dels}, {of_type(rk_msgs, 'msg')}")
        else:
            check(rk_new is not None and rk_new.quality.name == "rare" and rk_recipe_of(rk_new) == "iron-gear-wheel"
                  and rk_wired(rk_new, RK_RED, rk_pole) == 1 and rk_bag("assembling-machine-1", "rare") == 1 and rk_unit in rk_dels,
                  f"the fast replace refused ({rk_how}): a rare one all the same, its recipe {rk_recipe_of(rk_new)}, its wire")
        rk_gone("assembling-machine-1")
rk_group(None)

# Another mod takes the building away as it hears of it: it is paid for once, the ghost is gone and its `del` is sent.
rk_clear()
rk_ghost = rk_ghost_of("display-panel", 3.5, -4.5)
rk_unit = rk_ghost.unit_number
rk_put("display-panel", 2, quality="rare")
lua.execute("F.other_mod = function(e) F.datas[e].copy_settings = nil e.destroy() end")
rk_msgs = rk_build("display-panel", 3.5, -4.5, q="rare")
lua.execute("F.other_mod = nil")
check(rk_bag("display-panel", "rare") == 1 and not rk_ghost.valid and rk_unit in {m["u"] for m in of_type(rk_msgs, "del")},
      f"a building another mod removes at once is paid for, its ghost gone: {rk_bag('display-panel', 'rare')} left")
rk_gone("display-panel")

# What lies on the ground under the ghost: with the player when the building took it, else where it lay; never both.
for rk_crushes in (True, False):
    rk_clear()
    F.crushes = rk_crushes
    rk_ghost_of("display-panel", 3.5, -4.5)
    rk_lying = F.surface.create_entity(lua.table_from({"name": "item-on-ground", "position": {"x": 3.5, "y": -4.5},
                                                       "stack": {"name": "iron-plate", "count": 7}}, recursive=True))
    rk_put("display-panel", quality="rare")
    rk_build("display-panel", 3.5, -4.5, q="rare")
    check(rk_at("display-panel", 3.5, -4.5) is not None and not rk_lying.valid
          and rk_bag("iron-plate") == 7 and rk_ground("iron-plate") == 0,
          f"7 plates under a ghost built over, where the game {'deletes' if rk_crushes else 'leaves'} them: {rk_bag('iron-plate')} in the bag")
    rk_gone("display-panel")
F.crushes = None

# Things under a belt go onto its lanes, as far as they fit, the rest into the bag: on its ghost, on a ghost of another
# quality, on bare ground. (Left lying there, the game deletes some and pushes others off.) Everything is there once.
rk_census = lua.eval("""function()
  local out = {}
  local function add(where, st)
    local k = st.name .. "/" .. (st.quality and st.quality.name or "normal") .. "/" .. (st.spoil_percent or 0) .. "/" .. (st.health or 1)
    out[k] = (out[k] or 0) + st.count
    out[where] = (out[where] or 0) + st.count
  end
  local main = storage.f3d.puppet.get_main_inventory()
  for i = 1, #main do
    if main[i].valid_for_read and not prototypes.item[main[i].name].place_result then add("bag", main[i]) end
  end
  for _, e in ipairs(F.surface.entities) do
    if e.type == "item-entity" then add("ground", e.stack) end
    if e.type == "underground-belt" or e.type == "transport-belt" then
      for l = 1, e.get_max_transport_line_index() do
        local line = e.get_transport_line(l)
        for k = 1, #line do add("belt", line[k]) end
      end
    end
  end
  return out
end""")
for rk_kind in ("underground-belt", "transport-belt"):
    for rk_had, rk_q in (("normal", "rare"), ("rare", "normal"), ("normal", "normal"), (None, "normal")):
        for rk_heaps in (1, 40):
            rk_clear()
            rk_gone("underground-belt")
            rk_gone("transport-belt")
            for rk_e in list(F.surface.entities.values()):
                if rk_e.type == "item-entity":
                    rk_e.destroy()
            if rk_had:
                rk_ghost_of(rk_kind, 3.5, -4.5, q=rk_had)
            for rk_st in ({"name": "iron-plate"}, {"name": "yumako", "spoil_percent": 0.5}, {"name": "iron-plate", "quality": "rare"},
                          {"name": "iron-plate"}, {"name": "coal", "health": 0.5}, {"name": "wood"}):
                F.surface.create_entity(lua.table_from({"name": "item-on-ground", "position": {"x": 3.5, "y": -4.5},
                                                        "stack": {"count": rk_heaps, **rk_st}}, recursive=True))
            rk_was = to_py(rk_census())
            F.takes_up = 4
            rk_put(rk_kind, quality=rk_q)
            rk_build(rk_kind, 3.5, -4.5, q=rk_q)
            F.takes_up = None
            rk_now = to_py(rk_census())
            rk_made = rk_at(rk_kind, 3.5, -4.5)
            rk_places = {k: rk_now.pop(k, 0) for k in ("bag", "ground", "belt")}
            rk_was = {k: v for k, v in rk_was.items() if "/" in k}
            check(rk_made is not None and rk_made.quality.name == rk_q and rk_now == rk_was
                  and rk_places == {"bag": max(6 * rk_heaps - 8, 0), "ground": 0, "belt": min(6 * rk_heaps, 8)},
                  f"a {rk_q} {rk_kind} on {rk_had} ghost over 6 stacks of {rk_heaps}: {rk_was} -> {rk_now}, {rk_places}")
rk_clear()
rk_gone("underground-belt")
rk_gone("transport-belt")
for rk_e in list(F.surface.entities.values()):
    if rk_e.type == "item-entity":
        rk_e.destroy()

# Nothing built, a build that fails with an error, one that leaves some of it free: what isn't under it lies as it did,
# marks for the robots too. A full bag: the rest lies at the character's feet. Nothing is left in a script inventory.
rk_keep = lua.eval("""function(how)
  local s, c = F.surface, storage.f3d.puppet
  for i = 1, 3 do
    local e = s.create_entity({ name = "item-on-ground", position = { x = 3.1 + i * 0.4, y = -4.5 }, stack = { name = "yumako", count = i * 9, spoil_percent = i / 8 } })
    if i == 2 then e.order_deconstruction(c.force) else e.to_be_looted = true end
  end
  local function listed()
    local out = {}
    for _, e in ipairs(s.entities) do
      if e.type == "item-entity" then
        out[#out + 1] = table.concat({ e.stack.name, e.stack.count, e.stack.spoil_percent, e.position.x, e.position.y,
          tostring(e.to_be_deconstructed()), tostring(e.to_be_looted) }, " ")
      end
    end
    table.sort(out)
    return table.concat(out, ", ")
  end
  local was, clear = listed(), nil
  local ok = pcall(package.loaded["scripts.under_buildings"].keep, s, { { 3, -5 }, { 4, -4 } }, c, function()
    clear = listed()
    if how == "error" then error("no") end
    return how == "chest" and s.create_entity({ name = "wooden-chest", position = { x = 5.5, y = -4.5 }, force = c.force }) or nil
  end)
  local now = listed()
  for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do e.destroy() end
  return tostring(ok), clear, was == now, now
end""")
for rk_how in ("nothing", "error", "chest"):
    rk_ok, rk_free, rk_same, rk_now = rk_keep(rk_how)
    check(rk_ok == ("false" if rk_how == "error" else "true") and rk_free == "" and rk_same and "true" in rk_now,
          f"{rk_how} built where things lie: lifted {rk_free == ''}, as they lay {rk_same}: {rk_now}")
rk_gone("wooden-chest")
rk_clear()
F.inventory_space = 5
F.surface.create_entity(lua.table_from({"name": "item-on-ground", "position": {"x": 3.5, "y": -4.5}, "stack": {"name": "iron-plate", "count": 30}}, recursive=True))
rk_put("wooden-chest")
rk_build("wooden-chest", 3.5, -4.5)
check(rk_bag("iron-plate") == 5 and rk_ground("iron-plate") == 25, f"room for 5 of 30: {rk_bag('iron-plate')} in the bag, {rk_ground('iron-plate')} at the feet")
rk_clear()
rk_gone("wooden-chest")
check((F.script_inventories or 0) == 0, f"no script inventory is left: {F.script_inventories}")

# --- a vehicle: its item's own, then the ghost's ------------------------------------------------------------------
rk_filter = lua.eval("function(e) local f = e.get_inventory(2).get_filter(1) return f and f.name end")
rk_asks = lua.eval("""function(e)
  local out = {}
  for _, sec in ipairs(e.get_logistic_sections().sections) do
    for _, f in pairs(sec.filters) do out[#out + 1] = f.value.name .. ":" .. f.min end
  end
  return table.concat(out, ",")
end""")
rk_ask = lua.eval("""function(name, n)
  return { { value = { type = "item", name = name, quality = "normal" }, min = n } }
end""")
rk_spider = lua.eval("""function(own, battery)
  local grid
  if battery then grid = F.make_grid(6, 6) grid.put({ name = "battery-equipment" }) end
  storage.f3d.puppet.get_main_inventory()[1].set_stack({ name = "spidertron", count = 1, grid = grid, own = own })
end""")
rk_own = lua.eval("""function(filters) return { entity_label = "Ann", entity_color = { r = 0, g = 0, b = 1, a = 1 },
  entity_logistic_sections = { sections = { { index = 1, filters = filters } } } } end""")
# (what the item holds: its own values, a battery; what then stands there: label, blue, requests)
for rk_what, rk_values, rk_battery, rk_want in (
        ("a name, a colour and requests, no equipment", True, False, ("Ann", 1, "coal:20")),
        ("equipment alone", False, True, ("Ghost", 0.25, "iron-plate:50"))):
    rk_clear()
    rk_ghost = rk_ghost_of("spidertron", 3.5, -5.5)
    F.ghost_trains[rk_ghost] = lua.table_from({"label": "Ghost", "color": {"r": 0, "g": 1, "b": 0.25, "a": 1}, "filter": "iron-plate",
                                               "filters": rk_ask("iron-plate", 50)}, recursive=True)
    rk_spider(rk_own(rk_ask("coal", 20)) if rk_values else None, rk_battery)
    rk_build("spidertron", 3.5, -5.5)
    rk_new = rk_at("spidertron", 3.5, -5.5)
    rk_got = rk_new and (rk_new.entity_label, rk_new.color.b, rk_asks(rk_new))
    check(rk_got == rk_want and rk_filter(rk_new) == "iron-plate" and rk_grid(rk_new) == (1 if rk_battery else 0)
          and rk_bag("spidertron") == 0 and not rk_ghost.valid,
          f"a spidertron with {rk_what}, onto its ghost: what the item lacks is the ghost's: {rk_got}, wanted {rk_want}; "
          f"trunk filter {rk_new and rk_filter(rk_new)}")
    rk_gone("spidertron")

# A tank without equipment of another quality: the ghost's wishes for its grid, and what robots are to bring for it. One
# with equipment keeps its grid as it is, without them.
F.new_grid = lua.eval("function() return F.make_grid(6, 6) end")
rk_wishes = lua.eval("""function(e)
  local n = 0
  for _, eq in pairs(e.grid.equipment) do if eq.type == "equipment-ghost" then n = n + 1 end end
  local proxy = e.item_request_proxy
  local plan = proxy and proxy.insert_plan[1]
  return n .. " " .. (plan and plan.id.name .. ":" .. (plan.items.grid_count or 0) or "-")
end""")
for rk_battery, rk_want in ((False, "1 battery-equipment:1"), (True, "0 -")):
    rk_clear()
    rk_ghost = rk_ghost_of("tank", 3.5, -5)
    F.ghost_trains[rk_ghost] = lua.table_from({"filter": "coal", "wished": ["battery-equipment"]}, recursive=True)
    rk_ghost.insert_plan = lua.table_from([{"id": {"name": "battery-equipment"}, "items": {"grid_count": 1}}], recursive=True)
    if rk_battery:
        rk_tank(1)
        rk_build("tank", 3.5, -5)
    else:
        rk_put("tank", quality="rare")
        rk_build("tank", 3.5, -5, q="rare")
    rk_new = rk_at("tank", 3.5, -5)
    rk_got = rk_new and rk_wishes(rk_new)
    check(rk_got == rk_want and rk_filter(rk_new) == "coal" and rk_grid(rk_new) == 1,
          f"a tank {'with a battery' if rk_battery else 'of another quality'} onto a ghost that wishes for one: {rk_got}, wanted "
          f"{rk_want}; trunk filter {rk_new and rk_filter(rk_new)}")
    rk_gone("tank")
F.new_grid = None

# Another force's ghost of it is not the character's: it is neither filled in nor destroyed, and doesn't stand in the
# way of the character's own.
rk_clear()


def rk_machines(kind="assembling-machine-1"):
    return [e for e in F.surface.entities.values() if e.valid and e.type == "entity-ghost" and e.ghost_name == kind]


rk_theirs = F.surface.create_entity(lua.table_from({"name": "entity-ghost", "inner_name": "assembling-machine-1",
                                                    "position": {"x": 3.5, "y": -4.5}, "force": "enemy"}, recursive=True))
send({"t": "build", "item": "assembling-machine-1", "x": fixed(3.5), "y": fixed(-4.5), "d": 0, "ghost": 1})
tick(1)
check(sorted(e.force.name for e in rk_machines()) == ["enemy", "player"],
      f"a ghost over another force's: the character's own is made: {[e.force.name for e in rk_machines()]}")
for e in rk_machines():
    if e.force.name == "player":
        e.destroy()
rk_put("assembling-machine-1", 2)
rk_build("assembling-machine-1", 3.5, -4.5)
rk_new = rk_at("assembling-machine-1", 3.5, -4.5)
check(rk_theirs.valid and rk_new is not None and rk_new.force.name == "player" and rk_bag("assembling-machine-1") == 1,
      f"building on another force's ghost leaves it: it stands {rk_theirs.valid}, the machine is "
      f"{rk_new and rk_new.force.name}'s, {rk_bag('assembling-machine-1')} left")
rk_gone("assembling-machine-1")

# What Factorio replaces and can_fast_replace says no to: the same entity in a better quality, and an underground's
# exit. Each costs the one built and gives back the one that stood there.
rk_group("assembling-machine")


def rk_swap(name, x, y, had, new, d=4, **kind):
    rk_clear()
    for e in list(F.surface.entities.values()):
        if e.valid and e.name in (name, "transport-belt", "underground-belt"):
            e.destroy()
    old = spawn(name, x, y, force="player", direction=d, quality=had, **kind)
    rk_put(name, quality=new)
    said = of_type(rk_build(name, x, y, d, q=new), "msg")
    made = rk_at(name, x, y)
    what = kind.get("type", "")
    check(not old.valid and made is not None and made.quality.name == new and made.direction == d
          and (not what or made.belt_to_ground_type == what) and rk_bag(name, had) == 1 and rk_bag(name, new) == 0,
          f"a {new} {name} over a {had} one {what}: {made and made.quality.name} stands there, "
          f"{rk_bag(name, had)} {had} and {rk_bag(name, new)} {new} in the bag, said {said}")
    made and made.destroy()


rk_swap("transport-belt", 0.5, 6.5, "normal", "rare")
rk_swap("wooden-chest", 3.5, 0.5, "normal", "rare", d=0)
rk_swap("assembling-machine-1", 3.5, -4.5, "normal", "rare", d=0)
for rk_end in ("input", "output"):
    rk_swap("underground-belt", 0.5, 6.5, "normal", "rare", type=rk_end)
    rk_swap("underground-belt", 0.5, 6.5, "rare", "normal", type=rk_end)
rk_group(None)

# One not square, turned across the old one, covers other tiles: with a wall there it is refused, with room it replaces.
lua.execute("""
prototypes.item["steam-engine"] = prototypes.item["steam-engine"] or { name = "steam-engine", place_result = prototypes.entity["steam-engine"] }
prototypes.entity["steam-engine"].fast_replaceable_group = "steam-engine"
""")
for rk_wall, rk_d in ((True, 4), (False, 4), (True, 8)):
    rk_clear()
    for e in list(F.surface.entities.values()):
        if e.valid and e.name in ("steam-engine", "stone-wall"):
            e.destroy()
    rk_old = spawn("steam-engine", 20.5, 0.5, force="player", direction=0)
    rk_walls = [spawn("stone-wall", 20.5 + dx, 0.5, force="player") for dx in ((-2, 2) if rk_wall else ())]
    rk_put("steam-engine", quality="rare")
    rk_c.teleport(lua.table_from({"x": 17.5, "y": 5.5}))
    rk_build("steam-engine", 20.5, 0.5, rk_d, q="rare")
    rk_new = rk_at("steam-engine", 20.5, 0.5)
    rk_refused = rk_wall and rk_d == 4
    check(rk_new is not None and rk_new.quality.name == ("normal" if rk_refused else "rare")
          and rk_bag("steam-engine", "rare") == (1 if rk_refused else 0)
          and rk_bag("steam-engine") == (0 if rk_refused else 1) and all(w.valid for w in rk_walls),
          f"a rare engine turned to {rk_d} over a normal one, walls beside {rk_wall}: "
          f"{rk_new and rk_new.quality.name} stands, {rk_bag('steam-engine', 'rare')} rare and "
          f"{rk_bag('steam-engine')} normal in the bag")
    rk_new and rk_new.destroy()
    for w in rk_walls:
        w.destroy()

check((F.script_inventories or 0) == 0, f"no script inventory is left behind: {F.script_inventories}")
