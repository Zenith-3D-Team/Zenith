# Bridge test slice 96_carriage_ghosts.py
# A carriage built by hand on its own ghost (building.lua, stock_ghost_under): the ghost is filled in where it stands,
# off the rails' centres as a pasted train's carriages are, with what the blueprint gave it; what can't be filled in is
# refused and stays; nothing else built there takes a carriage's ghost away.

fresh_world()
send({"t": "hello", "v": 1, "sid": "cg", "w": 1})
tick(4)
take()
cg_me = g.storage.f3d.puppet
cg_x, cg_y = math.floor(cg_me.position.x / 2) * 2 + 1, math.floor(cg_me.position.y / 2) * 2 + 1
for cg_i in range(-3, 4):
    for cg_j in range(-3, 4):
        F.charted[f"{cg_x // 32 + cg_i},{cg_y // 32 + cg_j}"] = True
cg_y += 3
for cg_dx in range(-6, 16, 2):
    spawn("straight-rail", cg_x + cg_dx, cg_y, force="player", direction=4)
cg_bag = cg_me.get_main_inventory()


def cg_count(name, quality="normal"):
    return cg_bag.get_item_count(lua.table_from({"name": name, "quality": quality}))


def cg_ghost(name, x, y, orientation=0.25):
    e = spawn("entity-ghost", x, y, inner_name=name, orientation=orientation, force="player")
    e.color = lua.table_from({"r": 0, "g": 1, "b": 0, "a": 1})
    return e


def cg_build(item, x, y, **more):
    send({"t": "hello", "v": 1, "sid": "cg", "w": 1})
    take()
    send({"t": "build", "item": item, "x": fixed(x), "y": fixed(y), "d": 4, **more})
    tick(1)
    return [m["text"] for m in of_type(take(), "msg")]


def cg_all(name):
    return [e for e in F.surface.entities.values() if e.valid and e.name == name]


cg_raised = lua.eval("""function(name)
  local id, n = defines.events[name], 0
  local was = F.handlers[id]
  F.handlers[id] = function(e) n = n + 1 return was(e) end
  return function() local k = n n = 0 return k end
end""")("script_raised_revive")

# A locomotive's ghost a tile off a rail's centre, a wagon's seven tiles behind it; clicked near their ends.
cg_bag.insert(lua.table_from({"name": "locomotive", "count": 3}))
cg_bag.insert(lua.table_from({"name": "cargo-wagon", "count": 3}))
cg_l = cg_ghost("locomotive", cg_x + 1, cg_y)
cg_w = cg_ghost("cargo-wagon", cg_x + 8, cg_y)
for cg_name, cg_g, cg_at, cg_off in (("locomotive", cg_l, cg_x + 1, -2.6), ("cargo-wagon", cg_w, cg_x + 8, 2.6)):
    cg_said = cg_build(cg_name, cg_at + cg_off, cg_y + 0.5)
    cg_new = cg_all(cg_name)
    check(not cg_g.valid and len(cg_new) == 1 and cg_new[0].position.x == cg_at and cg_new[0].position.y == cg_y
          and cg_new[0].orientation == 0.25 and cg_new[0].color.g == 1 and cg_raised() == 1 and cg_count(cg_name) == 2 and not cg_said,
          f"a {cg_name} by hand on its ghost: filled in where it stood, turned and coloured as it was, one paid: "
          f"{[(e.position.x, e.orientation) for e in cg_new]} for {cg_at}, {cg_count(cg_name)} left, {cg_said}")
    for e in cg_new:
        e.destroy()

# Another quality in the hand: that one, where the ghost stood.
cg_l = cg_ghost("locomotive", cg_x + 1, cg_y)
cg_bag.insert(lua.table_from({"name": "locomotive", "count": 1, "quality": "rare"}))
cg_build("locomotive", cg_x - 1, cg_y, q="rare")
cg_new = cg_all("locomotive")
check(len(cg_new) == 1 and cg_new[0].quality.name == "rare" and cg_new[0].position.x == cg_x + 1 and cg_new[0].orientation == 0.25
      and cg_count("locomotive", "rare") == 0 and cg_count("locomotive") == 2,
      f"a rare locomotive on a normal ghost: the rare one stands there: {[(e.quality.name, e.position.x) for e in cg_new]}")
for e in cg_new:
    e.destroy()

# Shift+click on it: it is there already.
cg_l = cg_ghost("locomotive", cg_x + 1, cg_y)
cg_build("locomotive", cg_x, cg_y, ghost=1)
check(cg_l.valid and len(cg_all("entity-ghost")) == 1, f"a ghost placed on the same carriage's ghost leaves it: {len(cg_all('entity-ghost'))}")
# A wagon over it stands on the rail, the ghost stays; so it does under a rail built below it.
cg_build("cargo-wagon", cg_x + 1, cg_y)
check(cg_l.valid and len(cg_all("cargo-wagon")) == 1, f"another carriage over the ghost doesn't take it away: {cg_l.valid}, {len(cg_all('cargo-wagon'))}")
for e in cg_all("cargo-wagon"):
    e.destroy()
cg_l.destroy()
cg_me.teleport(lua.table_from({"x": cg_me.position.x, "y": cg_me.position.y + 3}))  # (what is built from here on: within its reach)
cg_l = cg_ghost("locomotive", cg_x + 1, cg_y + 6)
cg_said = cg_build("locomotive", cg_x + 1, cg_y + 6)
check(cg_l.valid and not cg_all("locomotive") and cg_count("locomotive") == 2 and cg_said == ["Locomotive must be built on rails"],
      f"its rails not built yet: refused, the ghost and the locomotive stay: {cg_l.valid}, {cg_count('locomotive')}, {cg_said}")
cg_bag.insert(lua.table_from({"name": "rail", "count": 5}))
cg_rails = len(cg_all("straight-rail"))
cg_build("rail", cg_x + 1, cg_y + 6)
check(cg_l.valid and len(cg_all("straight-rail")) == cg_rails + 1, f"a rail built by hand under a carriage's ghost leaves it: {cg_l.valid}")
cg_l.destroy()

# In the way, and out of reach: refused, both kept.
cg_l = cg_ghost("locomotive", cg_x + 41, cg_y)
cg_said = cg_build("locomotive", cg_x + 41, cg_y)
check(cg_l.valid and cg_said == ["Out of reach"] and cg_count("locomotive") == 2, f"a ghost out of reach: {cg_said}")
cg_l.destroy()

# What the blueprint gave the train (its group, automatic mode, a wagon's filter) stays, whatever the item is: with
# equipment in it (some mods give carriages a grid), in another quality, or both.
F.new_grid = lua.eval("function() return F.make_grid(6, 6) end")
cg_give = lua.eval("""function(ghost)
  F.ghost_trains[ghost] = { group = "ore", manual_mode = false, filter = ghost.ghost_type == "cargo-wagon" and "iron-plate" or nil,
    records = { { station = "A" }, { station = "B" } }, interrupts = { { name = "fuel" } },
    wished = { "exoskeleton-equipment" }, plans = {
      { id = { name = "coal" }, items = { in_inventory = { { inventory = 1, stack = 0, count = 5 } } } },
      { id = { name = "exoskeleton-equipment" }, items = { grid_count = 1 } } } }
end""")
cg_stack = lua.eval("""function(slot, name, quality, equipped)
  local grid = equipped and F.make_grid(6, 6) or nil
  if grid then
    grid.put({ name = "battery-equipment", position = { x = 3, y = 1 }, quality = "rare" }).energy = 5
    grid.put({ name = "energy-shield-equipment", position = { x = 0, y = 0 } }).shield = 7
  end
  storage.f3d.puppet.get_main_inventory()[slot].set_stack({ name = name, count = 1, quality = quality, grid = grid })
end""")
cg_grid = lua.eval("""function(e)
  local out = {}
  for _, eq in ipairs(e.grid.equipment) do
    out[#out + 1] = (eq.type == "equipment-ghost" and "ghost " .. eq.ghost_name or eq.name .. " " .. eq.quality.name .. " " .. math.floor(eq.energy) .. " " .. math.floor(eq.shield))
      .. " at " .. math.floor(eq.position.x) .. "," .. math.floor(eq.position.y)
  end
  return table.concat(out, "; ")
end""")
cg_asked = lua.eval("""function(e)
  local out = {}
  for _, plan in ipairs(e.item_request_proxy and e.item_request_proxy.insert_plan or {}) do out[#out + 1] = plan.id.name end
  return table.concat(out, " ")
end""")
# What is in its grid when the other mods hear of it.
cg_heard = lua.eval("""function()
  local list = {}
  for _, name in ipairs({ "script_raised_built", "script_raised_revive" }) do
    local id = defines.events[name]
    local was = F.handlers[id]
    F.handlers[id] = function(e)
      list[#list + 1] = name .. " " .. (e.entity.grid and #e.entity.grid.equipment or 0)
      return was(e)
    end
  end
  return function() local out = table.concat(list, ", ") list = {} return out end
end""")()
CG_OWN = "battery-equipment rare 5 0 at 3,1; energy-shield-equipment normal 60000 7 at 0,0"


cg_empty = lua.eval("function(inv) for i = 1, #inv do inv[i].clear() end end")  # (Python's len() says 0 for it)


def cg_clear():
    cg_empty(cg_bag)
    for e in cg_all("locomotive") + cg_all("cargo-wagon") + cg_all("entity-ghost") + cg_all("item-request-proxy"):
        if e.valid:
            e.destroy()


def cg_fill(name, quality="normal", equipped=False):
    """One carriage out of slot 1 onto its ghost with a train: (ghost, the carriages there, what was said, what was heard)."""
    cg_clear()
    ghost = cg_ghost(name, cg_x + 1, cg_y)
    cg_give(ghost)
    cg_stack(1, name, quality, equipped)
    cg_heard()
    said = cg_build(name, cg_x + 1, cg_y, hs=1, q=quality)
    return ghost, cg_all(name), said, cg_heard()


for cg_name in ("locomotive", "cargo-wagon"):
    for cg_q in ("normal", "rare"):
        for cg_eq in (False, True):
            cg_g, cg_new, cg_said, cg_what = cg_fill(cg_name, cg_q, cg_eq)
            cg_e = cg_new[0]
            cg_filter = cg_name == "locomotive" or (cg_e.get_inventory(1).get_filter(1) or {"name": None})["name"] == "iron-plate"
            check(len(cg_new) == 1 and not cg_g.valid and cg_e.quality.name == cg_q and cg_e.train.group == "ore" and not cg_e.train.manual_mode
                  and cg_filter and cg_e.color.g == 1 and cg_count(cg_name, cg_q) == 0 and not cg_said,
                  f"a {cg_q} {cg_name}{' with equipment' if cg_eq else ''} on its ghost keeps the train's settings: {cg_e.quality.name}, "
                  f"group {cg_e.train.group!r}, manual {cg_e.train.manual_mode}, filter {cg_filter}, {cg_count(cg_name, cg_q)} left, {cg_said}")
            check(cg_what == f"script_raised_revive {2 if cg_eq else 1}", f"  other mods hear of it once, with all its equipment: {cg_what}")
            if cg_eq:
                check(cg_grid(cg_e) == CG_OWN, f"  its own equipment is in it as it was, not the ghost's wish: {cg_grid(cg_e)}")
            if cg_eq:
                check(cg_asked(cg_e) == "coal", f"  and robots are asked for its fuel only: {cg_asked(cg_e)}")
            else:
                check(cg_asked(cg_e) == "coal exoskeleton-equipment", f"  and all the ghost asked for is still asked for: {cg_asked(cg_e)}")

# Equipment that finds no room in it goes to the player.
F.new_grid = lua.eval("function() return F.make_grid(3, 3) end")
cg_g, cg_new, cg_said, cg_what = cg_fill("locomotive", "normal", True)
check(cg_grid(cg_new[0]) == "energy-shield-equipment normal 60000 7 at 0,0" and cg_count("battery-equipment", "rare") == 1,
      f"a piece too big for its grid is handed over: {cg_grid(cg_new[0])}; {cg_count('battery-equipment', 'rare')} in the bag")
F.new_grid = lua.eval("function() return F.make_grid(6, 6) end")

# The game won't put the other quality in its place: the carriage stays with its train's settings, and the player is told.
F.wont_build = lua.eval("function(p) return p.fast_replace and 'nil' or nil end")
cg_g, cg_new, cg_said, cg_what = cg_fill("locomotive", "rare", True)
F.wont_build = None
check(len(cg_new) == 1 and cg_new[0].quality.name == "normal" and cg_new[0].train.group == "ore" and cg_grid(cg_new[0]) == CG_OWN
      and cg_count("locomotive", "rare") == 0 and len(cg_said) == 1 and "ghost's quality" in cg_said[0],
      f"not replaced by the rare one: it stands as its ghost was, and that is said: {[e.quality.name for e in cg_new]}, {cg_said}")
# One the game never replaces (a mod's without a fast_replaceable_group): refused before anything is touched.
cg_proto = lua.globals().prototypes.entity.locomotive
cg_proto.fast_replaceable_group = None
cg_g, cg_new, cg_said, cg_what = cg_fill("locomotive", "rare")
check(cg_g.valid and not cg_new and cg_count("locomotive", "rare") == 1 and cg_said == ["This ghost needs one of normal quality"],
      f"a carriage without a group in another quality: refused, ghost and item stay: {cg_g.valid}, {cg_said}")
cg_g, cg_new, cg_said, cg_what = cg_fill("locomotive", "normal", True)
check(len(cg_new) == 1 and cg_new[0].train.group == "ore" and cg_grid(cg_new[0]) == CG_OWN, f"  in the ghost's quality it is filled in: {cg_said}")
cg_proto.fast_replaceable_group = "locomotive"
F.new_grid = None

# Shift+click in another quality on it: nothing changes, and that is said.
cg_clear()
cg_l = cg_ghost("locomotive", cg_x + 1, cg_y)
cg_said = cg_build("locomotive", cg_x, cg_y, ghost=1, q="rare"), cg_build("locomotive", cg_x, cg_y, ghost=1, q="normal")
check(cg_l.valid and len(cg_all("entity-ghost")) == 1 and cg_said == (["There is a ghost of normal quality already"], []),
      f"a rare ghost asked for on a normal one: refused with a reason: {cg_said}")

# What else is built there leaves a carriage's ghost: a rail in another quality than its own ghost, the rail planner's, a
# carriage in another quality in place of one that stands there, and one beside it, out of its own footprint.
cg_l.destroy()
cg_r = cg_y + 7  # (on the rails' grid)
for e in cg_all("straight-rail"):
    if e.position.y == cg_r:
        e.destroy()
cg_group = lua.eval("function(group) prototypes.entity['straight-rail'].fast_replaceable_group = group end")
cg_group("rail")
cg_l = cg_ghost("locomotive", cg_x + 1, cg_r)
spawn("entity-ghost", cg_x, cg_r, inner_name="straight-rail", direction=4, force="player")
cg_bag.insert(lua.table_from({"name": "rail", "count": 2, "quality": "rare"}))
cg_build("rail", cg_x, cg_r, q="rare")
cg_group(None)
cg_new = [e for e in cg_all("straight-rail") if e.position.y == cg_r and e.position.x == cg_x]
check(cg_l.valid and [e.quality.name for e in cg_new] == ["rare"], f"a rare rail on a rail's ghost under it: {cg_l.valid}, {[e.quality.name for e in cg_new]}")
cg_bag.insert(lua.table_from({"name": "rail", "count": 5}))
cg_box = spawn("entity-ghost", cg_x + 2.5, cg_r + 0.5, inner_name="wooden-chest", force="player")
send({"t": "rails", "item": "rail", "l": [["straight-rail", fixed(cg_x + 2), fixed(cg_r), 4]]})
tick(1)
cg_new = [e for e in cg_all("straight-rail") if e.position.y == cg_r and e.position.x == cg_x + 2]
check(cg_l.valid and len(cg_new) == 1 and not cg_box.valid, f"the rail planner's rail under it: {cg_l.valid}, {len(cg_new)} laid; a chest's ghost goes: {not cg_box.valid}")
cg_clear()
cg_l = cg_ghost("locomotive", cg_x + 2, cg_y)
spawn("cargo-wagon", cg_x + 1, cg_y, orientation=0.25, force="player")
cg_stack(1, "cargo-wagon", "rare", False)
cg_build("cargo-wagon", cg_x + 1, cg_y, hs=1, q="rare")
check(cg_l.valid and [e.quality.name for e in cg_all("cargo-wagon")] == ["rare"], f"a rare wagon in place of a normal one: {cg_l.valid}, {[e.quality.name for e in cg_all('cargo-wagon')]}")
cg_clear()
cg_l = cg_ghost("cargo-wagon", cg_x, cg_y - 2)
cg_stack(1, "locomotive", "normal", False)
cg_build("locomotive", cg_x, cg_y + 0.4, hs=1)
check(cg_l.valid and len(cg_all("locomotive")) == 1, f"a locomotive beside another carriage's ghost: {cg_l.valid}, {len(cg_all('locomotive'))}")
cg_clear()

# A carriage that is a train by itself loses schedule, group and interrupts in a fast replace (coupled it keeps them): they
# are put back, whether it was just revived from a pasted train's ghost or stood there.
cg_sched = lua.eval("""function(e)
  local s, out = e.train.get_schedule(), {}
  for _, r in ipairs(s.get_records() or {}) do out[#out + 1] = r.station end
  return s.group .. ":" .. table.concat(out, ",") .. ":" .. #s.get_interrupts() .. ":" .. s.current .. ":" .. tostring(e.train.manual_mode)
end""")
cg_set = lua.eval("""function(e, group, second, current, manual)
  e.train.group = group
  local s = e.train.get_schedule()
  s.set_records({ { station = "A" }, { station = second } }) s.set_interrupts({ { name = "fuel" } })
  s.go_to_station(current) e.train.manual_mode = manual
end""")
for cg_name in ("locomotive", "cargo-wagon"):
    cg_g, cg_new, cg_said, cg_what = cg_fill(cg_name, "rare")
    check(len(cg_new) == 1 and cg_sched(cg_new[0]) == "ore:A,B:1:1:false", f"a rare {cg_name} on a pasted train's first ghost: its schedule stays: {cg_sched(cg_new[0])}")
for cg_group, cg_manual in (("", False), ("ore", False), ("ore", True)):
    cg_clear()
    cg_set(spawn("locomotive", cg_x + 1, cg_y, orientation=0.25, force="player"), cg_group, "B", 2, cg_manual)
    cg_stack(1, "locomotive", "rare", False)
    cg_build("locomotive", cg_x + 1, cg_y, hs=1, q="rare")
    cg_new = cg_all("locomotive")
    check([e.quality.name for e in cg_new] == ["rare"] and cg_sched(cg_new[0]) == f"{cg_group}:A,B:1:2:{str(cg_manual).lower()}",
          f"a rare locomotive in place of a lone one, group {cg_group!r}, manual {cg_manual}: {cg_sched(cg_new[0])}")
# Another train is in the group: its schedule is the group's and is not written over.
cg_clear()
cg_old = spawn("locomotive", cg_x + 1, cg_y, orientation=0.25, force="player")
cg_set(cg_old, "ore", "B", 2, False)
cg_far = spawn("locomotive", cg_x + 11, cg_y, orientation=0.25, force="player")
cg_set(cg_far, "ore", "C", 1, False)
cg_stack(1, "locomotive", "rare", False)
cg_build("locomotive", cg_x + 1, cg_y, hs=1, q="rare")
cg_new = [e for e in cg_all("locomotive") if e.quality.name == "rare"]
check(len(cg_new) == 1 and cg_sched(cg_new[0]) == "ore:A,C:1:1:false" and cg_sched(cg_far) == "ore:A,C:1:1:false",
      f"in a group with another train: the group's own schedule: {cg_sched(cg_new[0])}, the other {cg_sched(cg_far)}")
# Coupled, the game keeps it all, in manual mode; nothing is written.
cg_clear()
cg_old = spawn("locomotive", cg_x + 1, cg_y, orientation=0.25, force="player")
F.couple(cg_old, spawn("cargo-wagon", cg_x + 8, cg_y, orientation=0.25, force="player"))
cg_set(cg_old, "ore", "B", 2, False)
cg_stack(1, "locomotive", "rare", False)
cg_build("locomotive", cg_x + 1, cg_y, hs=1, q="rare")
cg_new = cg_all("locomotive")
check(len(cg_new) == 1 and cg_sched(cg_new[0]) == "ore:A,B:1:2:true", f"one coupled to a wagon: as the game leaves it: {cg_sched(cg_new[0])}")
cg_clear()
