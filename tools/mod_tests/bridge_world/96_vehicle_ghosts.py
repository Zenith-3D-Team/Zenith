# Bridge test slice 96_vehicle_ghosts.py
# A car, tank or spidertron built by hand on its pasted ghost (building.lua, vehicle_ghost_under, build_over_ghost): the
# ghost pointed at is filled in where it stands, off the grid too, with what the blueprint gave it, whatever quality the
# item is of; what the item holds stays in it. Nothing is paid twice, doubled or lost. A ghost another force has, or one
# not pointed at, is left alone.

fresh_world()
send({"t": "hello", "v": 1, "sid": "vg", "w": 1})
tick(4)
take()
lua.execute("""for _, n in ipairs({ "car", "tank", "spidertron" }) do
  prototypes.item[n] = { name = n, place_result = prototypes.entity[n], stack_size = 1 }
end""")
vg_me = g.storage.f3d.puppet
vg_x, vg_y = math.floor(vg_me.position.x) + 5, math.floor(vg_me.position.y)
for vg_i in range(-2, 3):
    for vg_j in range(-2, 3):
        F.charted[f"{vg_x // 32 + vg_i},{vg_y // 32 + vg_j}"] = True
vg_bag = vg_me.get_main_inventory()
vg_empty = lua.eval("function(inv) for i = 1, #inv do inv[i].clear() end end")  # (Python's len() says 0 for it)
F.new_grid = lua.eval("function() return F.make_grid(6, 6) end")

vg_give = lua.eval("""function(ghost, filter)
  F.ghost_trains[ghost] = { filter = filter, label = "Bob", color = { r = 0, g = 1, b = 0.25, a = 1 }, gunner = false,
    filters = { { value = { type = "item", name = "iron-plate", quality = "normal" }, min = 50 } },
    wished = ghost.ghost_name ~= "car" and { "exoskeleton-equipment" } or nil, plans = {
      { id = { name = "coal" }, items = { in_inventory = { { inventory = 1, stack = 0, count = 5 } } } },
      ghost.ghost_name ~= "car" and { id = { name = "exoskeleton-equipment" }, items = { grid_count = 1 } } or nil } }
end""")
vg_stack = lua.eval("""function(name, quality, equipped, label)
  local grid = equipped and F.make_grid(6, 6) or nil
  if grid then grid.put({ name = "battery-equipment", position = { x = 3, y = 1 }, quality = "rare" }).energy = 5 end
  storage.f3d.puppet.get_main_inventory()[1].set_stack({ name = name, count = 1, quality = quality, grid = grid,
    own = label and { entity_label = label } or nil })
end""")
# name | trunk filter | requests | gunner | grid | asked for
vg_set = lua.eval("""function(e)
  local filter = e.get_inventory(2).get_filter(1)
  local n, grid, plans = 0, {}, {}
  if e.type == "spider-vehicle" then
    for _, sec in ipairs(e.get_logistic_sections().sections) do for _, f in pairs(sec.filters) do n = n + f.min end end
  end
  for _, eq in ipairs(e.grid.equipment) do
    grid[#grid + 1] = eq.type == "equipment-ghost" and "wish " .. eq.ghost_name or eq.name .. " " .. eq.quality.name .. " " .. math.floor(eq.energy)
  end
  for _, plan in ipairs(e.item_request_proxy and e.item_request_proxy.insert_plan or {}) do plans[#plans + 1] = plan.id.name end
  return table.concat({ e.type == "spider-vehicle" and e.entity_label or "-", filter and filter.name or "-", n, tostring(e.driver_is_gunner),
    table.concat(grid, ","), table.concat(plans, ",") }, " | ")
end""")
vg_heard = lua.eval("""function()
  local list = {}
  for _, name in ipairs({ "script_raised_built", "script_raised_revive" }) do
    local id = defines.events[name]
    local was = F.handlers[id]
    F.handlers[id] = function(e)
      if e.entity.type == "car" or e.entity.type == "spider-vehicle" then
        local f = e.entity.get_inventory(2).get_filter(1)
        list[#list + 1] = e.entity.quality.name .. " " .. (f and f.name or "-")
      end
      return was(e)
    end
  end
  return function() local out = table.concat(list, ", ") list = {} return out end
end""")()


def vg_all(name):
    return [e for e in F.surface.entities.values() if e.valid and e.name == name]


def vg_clear():
    vg_empty(vg_bag)
    for e in vg_all("car") + vg_all("tank") + vg_all("spidertron") + vg_all("entity-ghost") + vg_all("item-request-proxy"):
        if e.valid:
            e.destroy()
    vg_heard()


def vg_ghost(name, x, y, orientation=0.0, filter="iron-plate", force="player", **more):
    e = spawn("entity-ghost", x, y, inner_name=name, orientation=orientation, force=force, **more)
    vg_give(e, filter)
    return e


def vg_build(name, x, y, **more):
    send({"t": "hello", "v": 1, "sid": "vg", "w": 1})
    take()
    send({"t": "build", "item": name, "x": fixed(x), "y": fixed(y), "d": 0, "hs": 1, **more})
    tick(1)
    return [m["text"] for m in of_type(take(), "msg")]


def vg_left(name, quality):
    return vg_bag.get_item_count(lua.table_from({"name": name, "quality": quality}))


for vg_name in ("car", "tank", "spidertron"):
    for vg_where, vg_spot in (("on whole tiles", None), ("between the tiles", (0.297, 0.699))):
        # (Whole tiles: where the bridge itself puts one.)
        vg_dx, vg_dy = vg_spot or {"car": (0, 0.5), "tank": (0.5, 0), "spidertron": (0.5, 0.5)}[vg_name]
        for vg_q in ("normal", "rare"):
            for vg_eq, vg_label in ((False, None), (True, None)) + (((False, "Ann"),) if vg_name == "spidertron" else ()):
                if vg_eq and vg_name == "car":
                    continue
                vg_clear()
                vg_g = vg_ghost(vg_name, vg_x + vg_dx, vg_y + vg_dy, 0.3)
                vg_stack(vg_name, vg_q, vg_eq, vg_label)
                vg_said = vg_build(vg_name, vg_x + vg_dx + 0.4, vg_y + vg_dy - 0.4, q=vg_q)
                vg_new = vg_all(vg_name)
                vg_e = vg_new[0] if vg_new else None
                vg_spider = vg_name == "spidertron"
                vg_want = " | ".join((vg_label or "Bob" if vg_spider else "-", "iron-plate", "50" if vg_spider else "0", "false",
                                      "battery-equipment rare 5" if vg_eq else "" if vg_name == "car" else "wish exoskeleton-equipment",
                                      "coal" if vg_eq or vg_name == "car" else "coal,exoskeleton-equipment"))
                vg_got = vg_e and vg_set(vg_e)
                vg_what = f"a {vg_q} {vg_name}{' with a battery' if vg_eq else ''}{' named Ann' if vg_label else ''} on its ghost {vg_where}"
                check(len(vg_new) == 1 and vg_got == vg_want and not vg_said, f"{vg_what}: {vg_got}, wanted {vg_want}; {vg_said}")
                check(vg_e is not None and vg_e.quality.name == vg_q and abs(vg_e.position.x - vg_x - vg_dx) < 0.01
                      and abs(vg_e.position.y - vg_y - vg_dy) < 0.01 and (vg_spider or vg_e.orientation == 0.3) and not vg_g.valid
                      and vg_left(vg_name, vg_q) == 0 and not vg_all("entity-ghost") and len(vg_all("item-request-proxy")) == 1,
                      f"  it stands where the ghost stood, one paid, the ghost gone: {len(vg_new)} there, {vg_left(vg_name, vg_q)} left, "
                      f"{len(vg_all('item-request-proxy'))} request")
                vg_told = vg_heard()
                check(vg_told == f"{vg_q} iron-plate", f"  other mods hear of it once, as it is: {vg_told!r}")

# Two ghosts beside each other: the one pointed at, or the nearer one where both are under the pointer.
for vg_name in ("car", "tank", "spidertron"):
    for vg_side in (0, 1):
        vg_clear()
        vg_two = [vg_ghost(vg_name, vg_x + 0.3, vg_y + 0.3), vg_ghost(vg_name, vg_x + 1.9, vg_y + 0.3, filter="copper-plate")]
        vg_stack(vg_name, "rare", False, None)
        vg_build(vg_name, vg_x + (0.3 if vg_side == 0 else 1.9) + (0.6 if vg_side == 0 else -0.6), vg_y + 0.3, q="rare")
        vg_new = vg_all(vg_name)
        check(len(vg_new) == 1 and vg_two[1 - vg_side].valid and not vg_two[vg_side].valid
              and vg_set(vg_new[0]).split(" | ")[1] == ("iron-plate", "copper-plate")[vg_side],
              f"two {vg_name} ghosts close together: number {vg_side + 1} is filled in, the other stays: {[e.valid for e in vg_two]}")

# Another force's ghost, another vehicle's, and one not pointed at: a vehicle of its own, set to nothing.
for vg_what, vg_kind, vg_force, vg_dx in (("another force's ghost", "tank", "enemy", 0.0), ("a car's ghost", "car", "player", 0.0),
                                          ("a tank's ghost three tiles away", "tank", "player", 3.3)):
    vg_clear()
    vg_g = vg_ghost(vg_kind, vg_x + 0.297 + vg_dx, vg_y + 0.699, force=vg_force)
    vg_stack("tank", "normal", False, None)
    vg_build("tank", vg_x + 0.297, vg_y + 0.699)
    vg_new = vg_all("tank")
    check(len(vg_new) == 1 and vg_set(vg_new[0]).split(" | ")[1] == "-" and vg_left("tank", "normal") == 0 and (vg_g.valid or vg_kind == "car"),
          f"a tank by {vg_what}: built as ever: {[vg_set(e) for e in vg_new]}, the ghost {vg_g.valid}")

# Out of reach: refused, ghost and item stay. Shift+click on it: it is there already.
vg_clear()
vg_g = vg_ghost("tank", vg_x + 40.297, vg_y + 0.699)
vg_stack("tank", "rare", True, None)
vg_said = vg_build("tank", vg_x + 40.297, vg_y + 0.699, q="rare")
check(vg_g.valid and vg_said == ["Out of reach"] and vg_left("tank", "rare") == 1, f"out of reach: {vg_said}")
vg_clear()
vg_g = vg_ghost("spidertron", vg_x + 0.297, vg_y + 0.699)
vg_build("spidertron", vg_x + 0.5, vg_y + 0.9, ghost=1)
check(vg_g.valid and len(vg_all("entity-ghost")) == 1, f"a ghost placed on the same spidertron's ghost leaves it: {len(vg_all('entity-ghost'))}")

# The game won't make it of the item: it stands as its ghost was, with the item's equipment, and that is said.
vg_clear()
vg_g = vg_ghost("tank", vg_x + 0.297, vg_y + 0.699)
vg_stack("tank", "rare", True, None)
F.wont_build = lua.eval("function(p) return p.item and 'nil' or nil end")
vg_said = vg_build("tank", vg_x + 0.297, vg_y + 0.699, q="rare")
F.wont_build = None
vg_new = vg_all("tank")
check(len(vg_new) == 1 and vg_set(vg_new[0]) == "- | iron-plate | 0 | false | battery-equipment rare 5 | coal" and vg_left("tank", "rare") == 0
      and len(vg_said) == 1 and "as its ghost was" in vg_said[0], f"not made of the item: {[vg_set(e) for e in vg_new]}, {vg_said}")

# What lies under the ghost is with the player afterwards, once.
vg_clear()
vg_ghost("tank", vg_x + 0.297, vg_y + 0.699)
F.surface.create_entity(lua.table_from({"name": "item-on-ground", "position": {"x": vg_x + 0.3, "y": vg_y + 0.7}, "stack": {"name": "iron-plate", "count": 7}}, recursive=True))
vg_stack("tank", "rare", False, None)
vg_build("tank", vg_x + 0.297, vg_y + 0.699, q="rare")
check(vg_left("iron-plate", "normal") == 7 and not vg_all("item-on-ground"), f"7 plates under it are in the bag: {vg_left('iron-plate', 'normal')}")
vg_clear()
F.new_grid = None
