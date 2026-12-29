# Bridge test slice 93_paste_keeps_items.py
# A blueprint over a crafting machine gives it another recipe. In Factorio the player gets what the new recipe doesn't
# take, a craft under way included, and a full bag leaves it on the ground; built without a player, as the bridge
# builds, the game deletes it (measured in 2.1.28, every build mode; fake_factorio.lua's paste_recipe does the same).
# Checked: whatever way a blueprint gets there, there is as much of everything afterwards, as old, damaged and used as
# it was.

fresh_world()

send({"t": "hello", "v": 1, "sid": "pk", "w": 1})
tick(30)
take()
for pk_x in range(-3, 3):
    for pk_y in range(-3, 3):
        F.charted[f"{pk_x},{pk_y}"] = True
pk_c = g.storage.f3d.puppet
pk_main = pk_c.get_main_inventory()
pk_asm = spawn("assembling-machine-1", 6.5, 1.5, force="player")
pk_from = spawn("assembling-machine-1", 12.5, 1.5, force="player")
pk_trash = pk_asm.get_inventory(g.defines.inventory.crafter_trash)
pk_mods = pk_asm.get_module_inventory()
pk_invs = [pk_asm.get_inventory(2), pk_asm.get_inventory(3), pk_mods, pk_trash]
F.no_modules["iron-gear-wheel"] = True
pk_len = lua.eval("function(inv) return #inv end")
PK_SLOT = pk_len(pk_main)
# {"name/quality/health/spoil/rounds": count} of some inventories, and of what lies on the ground with them
pk_read = lua.eval("""function(ground, ...)
  local out = {}
  local function add(st, ammo)
    local q = st.quality
    q = type(q) == "table" and q.name or q or "normal"
    local k = table.concat({ st.name, q, st.health or 1, st.spoil_percent or 0, ammo or "-" }, "/")
    out[k] = (out[k] or 0) + st.count
  end
  for _, inv in ipairs({ ... }) do
    for i = 1, #inv do
      local st = inv[i]
      if st.valid_for_read and not st.is_blueprint then
        local ok, ammo = pcall(function() return st.ammo end)
        add(st, ok and ammo or nil)
      end
    end
  end
  for _, st in ipairs(ground and F.spilled or {}) do add(st) end
  return out
end""")
pk_clear = lua.eval("""function(...)
  for _, inv in ipairs({ ... }) do for i = 1, #inv do inv[i].clear() end end
  for i = #F.spilled, 1, -1 do F.spilled[i] = nil end
end""")


def pk_all():
    """All of it, with what a craft under way has taken, or a finished one made (plain: the recipes here are)."""
    out = to_py(pk_read(True, pk_main, *pk_invs)) or {}
    if pk_asm.crafting_progress > 0:
        r = pk_asm.get_recipe()[0]
        for it in (r.ingredients if pk_asm.crafting_progress < 1 else r.products).values():
            out[f"{it.name}/normal/1/0/-"] = out.get(f"{it.name}/normal/1/0/-", 0) + it.amount
    return out


def pk_names(ground, *invs):
    out = {}
    for k, n in (to_py(pk_read(ground, *invs)) or {}).items():
        out[k.split("/")[0]] = out.get(k.split("/")[0], 0) + n
    return out


def pk_put(inv, name, n, **more):
    inv.insert(lua.table_from({"name": name, "count": n, **more}))


def pk_fill():
    """A belt assembler with everything a machine can hold: ingredients (damaged, rare and plain), products, modules."""
    pk_clear(pk_main, *pk_invs)
    pk_asm.set_recipe("transport-belt")
    pk_put(pk_invs[0], "iron-plate", 7)
    pk_put(pk_invs[0], "iron-gear-wheel", 9)
    pk_put(pk_invs[0], "iron-gear-wheel", 2, quality="rare")
    pk_put(pk_invs[0], "yumako", 5, spoil_percent=0.5)
    pk_put(pk_invs[1], "transport-belt", 11, health=0.5)
    pk_put(pk_mods, "productivity-module", 2)
    F.inventory_space = 1000


def pk_blueprint(recipe, mode=1, chest=False, quality=None, grid=None, x=6.5, y=1.5):
    st = pk_main[PK_SLOT]
    st.set_stack(lua.table_from({"name": "blueprint", "count": 1}))
    ents = [{"entity_number": 1, "name": "assembling-machine-1", "position": {"x": 0, "y": 0}, "direction": 0,
             "recipe": recipe, "recipe_quality": quality}]
    if chest:
        ents.append({"entity_number": 2, "name": "wooden-chest", "position": {"x": 1, "y": 0}, "direction": 0})
    st.set_blueprint_entities(lua.table_from(ents, recursive=True))
    if grid:
        st.blueprint_absolute_snapping = True
        st.blueprint_snap_to_grid = lua.table_from({"x": grid, "y": grid})
    send({"t": "blueprint", "i": PK_SLOT, "x": fixed(x), "y": fixed(y), "d": 0, "bm": mode})
    tick(2)


def pk_recipe():
    r = pk_asm.get_recipe()
    r = r[0] if isinstance(r, tuple) else r
    return r.name if r else None


PK_GONE = {"iron-gear-wheel": 11, "yumako": 5, "transport-belt": 11, "productivity-module": 2}
take()

# Every build mode.
for pk_mode in (0, 1, 2):
    pk_fill()
    pk_was = pk_all()
    pk_blueprint("iron-gear-wheel", pk_mode)
    check(pk_recipe() == "iron-gear-wheel" and pk_all() == pk_was,
          f"blueprint over a full machine, build mode {pk_mode}: nothing lost or made: {pk_was} -> {pk_all()}, {pk_recipe()}")
    check(pk_names(False, pk_main) == PK_GONE and pk_names(False, pk_trash) == {} and len(F.spilled) == 0
          and pk_names(False, pk_invs[0]) == {"iron-plate": 7},
          f"mode {pk_mode}: the plates stay in, the rest is in the bag: {pk_names(False, pk_main)}")
check(any(m.get("t") == "slots" for m in take()), "the bag's new items are sent")

# The same recipe: nothing moves. The same in another quality is another recipe.
pk_fill()
pk_was = [to_py(pk_read(False, inv)) for inv in (pk_main, *pk_invs)]
pk_blueprint("transport-belt")
check([to_py(pk_read(False, inv)) for inv in (pk_main, *pk_invs)] == pk_was and len(F.spilled) == 0, "the same recipe: nothing moves")
pk_was = pk_all()
pk_blueprint("transport-belt", quality="rare")
check(pk_all() == pk_was, f"the same recipe, rare: nothing lost or made: {pk_was} -> {pk_all()}")

# Only modules, which the new recipe forbids; a machine without a recipe has them as well.
for pk_old in ("transport-belt", None):
    pk_fill()
    pk_clear(*pk_invs[:2])
    pk_asm.set_recipe(pk_old)
    pk_blueprint("iron-gear-wheel")
    check(pk_names(False, pk_main) == {"productivity-module": 2} and pk_names(False, pk_mods) == {},
          f"forbidden modules land in the bag (recipe before: {pk_old}): {pk_names(False, pk_main)}")

# The bag full: the ground at the machine, marked for the force's robots.
for pk_space in (6, 0):
    pk_fill()
    F.inventory_space = pk_space
    pk_was = pk_all()
    pk_blueprint("iron-gear-wheel")
    pk_ground = [(s.position.x, s.position.y, s.force.name) for s in F.spilled.values()]
    check(pk_all() == pk_was and sum(pk_names(False, pk_main).values()) == pk_space and len(pk_ground) > 0
          and all(p == (6.5, 1.5, "player") for p in pk_ground),
          f"room for {pk_space} in the bag: nothing lost or made: {pk_was} -> {pk_all()}, on the ground {pk_ground}")
F.inventory_space = 1000

# What was in the trash slots before stays, and isn't given twice.
pk_fill()
F.throw_out(pk_asm, lua.table_from({"name": "iron-gear-wheel", "count": 9}))
pk_was = pk_all()
pk_blueprint("iron-gear-wheel")
check(pk_all() == pk_was and pk_names(False, pk_trash) == {"iron-gear-wheel": 9}, f"gears the game threw out before: {pk_was} -> {pk_all()}")
F.resize[pk_trash](0)

# The recipe taken away, and an empty machine.
pk_fill()
pk_was = pk_all()
pk_blueprint(None)
check(pk_recipe() is None and pk_all() == pk_was, f"a blueprint without a recipe: {pk_was} -> {pk_all()}")
pk_clear(pk_main, *pk_invs)
pk_blueprint("iron-gear-wheel")
check(pk_recipe() == "iron-gear-wheel" and not pk_all(), f"an empty machine stays empty: {pk_all()}")

# A craft under way: its ingredients are in no inventory any more, and come back too, also from a machine with nothing
# else in it, and once only where the new recipe takes the same things.
for pk_full in (True, False):
    pk_fill()
    if not pk_full:
        pk_clear(*pk_invs)
    pk_asm.crafting_progress = 0.99
    pk_was = pk_all()
    pk_blueprint("iron-gear-wheel")
    check(len(pk_was) > 0 and pk_all() == pk_was, f"a craft under way, full {pk_full}: {pk_was} -> {pk_all()}")
# Finished, waiting for room in the output: the game puts its products there, the ingredients don't come back, and the
# products made before are given back all the same, also when they are just as many as the new ones.
for pk_plain in (False, True):
    pk_fill()
    if pk_plain:
        pk_clear(*pk_invs)
        pk_put(pk_invs[1], "transport-belt", 2)
    pk_asm.crafting_progress = 1
    pk_was, pk_had = pk_all(), pk_names(False, *pk_invs)
    pk_blueprint("iron-gear-wheel")
    check(pk_all() == pk_was and pk_names(False, pk_invs[1]) == {"transport-belt": 2}
          and pk_names(False, pk_main) == {k: n for k, n in pk_had.items() if k != "iron-plate"},
          f"a finished craft, plain {pk_plain}: {pk_was} -> {pk_all()}, output {pk_names(False, pk_invs[1])}, bag {pk_names(False, pk_main)}")
# ... and where the new recipe takes what it made: all of it stays in, none comes twice.
pk_fill()
pk_clear(*pk_invs)
pk_asm.set_recipe("iron-gear-wheel")
pk_put(pk_invs[1], "iron-gear-wheel", 100)
pk_asm.crafting_progress = 1
pk_was = pk_all()
pk_blueprint("transport-belt")
check(pk_all() == pk_was and pk_names(False, pk_main) == {}, f"a finished craft the new recipe takes: {pk_was} -> {pk_all()}")
pk_fill()
pk_asm.crafting_progress = 0.4
pk_was = pk_all()
pk_blueprint("transport-belt")
check(pk_all() == pk_was and pk_asm.crafting_progress == 0.4, f"the same recipe leaves the craft alone: {pk_was} -> {pk_all()}")

# A blueprint with a snap grid lies in the grid's square, here 60 tiles from where it is placed; its redo as well.
pk_near, pk_near_invs = pk_asm, pk_invs
pk_asm = spawn("assembling-machine-1", 0, 0, force="player")
pk_invs = [pk_asm.get_inventory(2), pk_asm.get_inventory(3), pk_asm.get_module_inventory(),
           pk_asm.get_inventory(g.defines.inventory.crafter_trash)]
pk_mods = pk_invs[2]
pk_fill()
take()
pk_was = pk_all()
pk_blueprint("iron-gear-wheel", chest=True, grid=64, x=60, y=60)
check(pk_recipe() == "iron-gear-wheel" and pk_all() == pk_was, f"snap grid: {pk_was} -> {pk_all()}, {pk_recipe()}")
pk_hist = [m for m in of_type(take(), "hist") if m.get("what") == "blueprint"]
send({"t": "undo", "h": pk_hist[-1]["h"] if pk_hist else 0})
pk_fill()
pk_was = pk_all()
send({"t": "redo", "h": pk_hist[-1]["h"] if pk_hist else 0})
check(len(pk_hist) == 1 and pk_recipe() == "iron-gear-wheel" and pk_all() == pk_was,
      f"snap grid, redo: {pk_was} -> {pk_all()}, {pk_recipe()}")
pk_asm.destroy()
pk_asm, pk_invs, pk_mods = pk_near, pk_near_invs, pk_near_invs[2]

# A long blueprint turned a quarter: both its ends are looked at, and nothing beside it.
pk_ends = [spawn("assembling-machine-1", x, -40.5, force="player") for x in (-39.5, 0.5)]
pk_aside = spawn("assembling-machine-1", -19.5, -60.5, force="player")
pk_clear(pk_main)
pk_stood = {"x": pk_c.position.x, "y": pk_c.position.y}
pk_c.teleport(lua.table_from({"x": -39.5, "y": -37.5}))
for i in range(len(F.spilled), 0, -1):
    F.spilled[i] = None
for pk_e in (*pk_ends, pk_aside):
    pk_e.set_recipe("transport-belt")
    pk_put(pk_e.get_inventory(3), "transport-belt", 5)
pk_st = pk_main[PK_SLOT]
pk_st.set_stack(lua.table_from({"name": "blueprint", "count": 1}))
pk_st.set_blueprint_entities(lua.table_from([
    {"entity_number": i + 1, "name": "assembling-machine-1", "position": {"x": 0, "y": y}, "direction": 0, "recipe": "iron-gear-wheel"}
    for i, y in enumerate((-20, 20))], recursive=True))
lua.execute("""F_kept = package.loaded["scripts.stacks"].keep_contents
package.loaded["scripts.stacks"].keep_contents = function(list, ...) F_looked = #list return F_kept(list, ...) end""")
send({"t": "blueprint", "i": PK_SLOT, "x": fixed(-19.5), "y": fixed(-40.5), "d": 4, "bm": 1})
pk_got = pk_names(False, pk_main)
pk_out = {(s.position.x, s.position.y, s.name): s.count for s in F.spilled.values()}
check(pk_got == {"transport-belt": 5} and pk_out == {(0.5, -40.5, "transport-belt"): 5} and g.F_looked == 2,
      f"turned: the belts of the end in reach are in the bag {pk_got}, the other's lie beside it {pk_out}, {g.F_looked} machines looked at")

# A blueprint without such a machine doesn't look for any.
g.F_looked = None
pk_st.set_blueprint_entities(lua.table_from([{"entity_number": 1, "name": "wooden-chest", "position": {"x": 0, "y": 0}, "direction": 0}], recursive=True))
send({"t": "blueprint", "i": PK_SLOT, "x": fixed(-19.5), "y": fixed(-50.5), "d": 0, "bm": 1})
check(g.F_looked is None, f"a chest's blueprint looks at no machine: {g.F_looked}")
lua.execute("""package.loaded["scripts.stacks"].keep_contents = F_kept""")

# A rocket silo's recipe is always the same; in another quality it counts as another. What it
# loses goes to the bag, then the ground, as in the game: not to its trash slots, though one is free here.
pk_silo = spawn("rocket-silo", -40.5, 40.5, force="player")
pk_c.teleport(lua.table_from({"x": -40.5, "y": 34.5}))
pk_sinv = [pk_silo.get_inventory(2), pk_silo.get_inventory(3), pk_silo.get_inventory(g.defines.inventory.rocket_silo_trash)]
for pk_space in (1000, 3):
    pk_clear(pk_main, *pk_sinv)
    F.inventory_space = pk_space
    pk_silo.set_recipe("rocket-part")
    pk_put(pk_sinv[0], "copper-cable", 12, spoil_percent=0.5)
    pk_put(pk_sinv[0], "iron-gear-wheel", 7)
    pk_put(pk_sinv[2], "wood", 1900)
    pk_was = to_py(pk_read(True, pk_main, *pk_sinv))
    pk_st = pk_main[PK_SLOT]
    pk_st.set_stack(lua.table_from({"name": "blueprint", "count": 1}))
    pk_st.set_blueprint_entities(lua.table_from([{"entity_number": 1, "name": "rocket-silo", "position": {"x": 0, "y": 0}, "direction": 0,
                                                  "recipe": "rocket-part", "recipe_quality": "rare"}], recursive=True))
    send({"t": "blueprint", "i": PK_SLOT, "x": fixed(-40.5), "y": fixed(40.5), "d": 0, "bm": 1})
    pk_now = to_py(pk_read(True, pk_main, *pk_sinv))
    check(pk_now == pk_was and pk_silo.get_recipe()[1].name == "rare" and pk_names(False, *pk_sinv) == {"wood": 1900}
          and pk_names(False, pk_main) == ({"copper-cable": 3} if pk_space == 3 else {"copper-cable": 12, "iron-gear-wheel": 7}) and len(F.spilled) == 2 * (pk_space < 7),
          f"a silo's rare recipe, room for {pk_space} in the bag: {pk_was} -> {pk_now}, silo {pk_names(False, *pk_sinv)}, bag {pk_names(False, pk_main)}")
F.inventory_space = 1000

# Pasted settings (Shift+click), undone and done again: each goes through a blueprint of the machine.
pk_from.set_recipe("iron-gear-wheel")
pk_fill()
take()
send({"t": "paste_settings", "f": [pk_from.unit_number, 0, fixed(12.5), fixed(1.5)], **target_of(pk_asm)})
tick(2)
pk_hist = [m for m in of_type(take(), "hist") if m.get("what") == "settings"]
check(len(pk_hist) == 1 and pk_recipe() == "iron-gear-wheel", f"settings pasted: {pk_hist}, {pk_recipe()}")
for pk_step, pk_to in (("undo", "transport-belt"), ("redo", "iron-gear-wheel")):
    pk_fill()
    if pk_step == "undo":
        pk_asm.set_recipe("iron-gear-wheel")
        pk_put(pk_invs[0], "iron-plate", 8)
        pk_put(pk_invs[1], "copper-cable", 4)
    pk_was = pk_all()
    send({"t": pk_step, "h": pk_hist[-1]["h"] if pk_hist else 0})
    check(pk_recipe() == pk_to and pk_all() == pk_was, f"{pk_step} of pasted settings: {pk_was} -> {pk_all()}, {pk_recipe()}")

# A blueprint placed again (redo).
pk_fill()
take()
pk_blueprint("iron-gear-wheel", chest=True)
pk_hist = [m for m in of_type(take(), "hist") if m.get("what") == "blueprint"]
send({"t": "undo", "h": pk_hist[-1]["h"] if pk_hist else 0})
pk_fill()
pk_was = pk_all()
send({"t": "redo", "h": pk_hist[-1]["h"] if pk_hist else 0})
check(len(pk_hist) == 1 and pk_recipe() == "iron-gear-wheel" and pk_all() == pk_was,
      f"redo of a blueprint: {pk_was} -> {pk_all()}, {pk_recipe()}")

# Nobody to give to (the save being written): the ground.
pk_keep = lua.eval("""function(asm, c)
  return package.loaded["scripts.stacks"].keep_contents({ asm }, c, function()
    F.stack_blueprint.paste_recipe(asm, { name = asm.name, recipe = "iron-gear-wheel" })
  end)
end""")
pk_fill()
pk_was = pk_all()
pk_keep(pk_asm, None)
check(pk_all() == pk_was and pk_names(False, pk_main) == {} and len(F.spilled) == 5,
      f"nobody there: all of it lies at the machine: {pk_was} -> {pk_all()}, {len(F.spilled)}")

# An error on the way: what is gone by then still comes back, and the caller hears of the error.
pk_fill()
pk_was = pk_all()
pk_err = lua.eval("""function(asm, c)
  return pcall(package.loaded["scripts.stacks"].keep_contents, { asm }, c, function()
    F.stack_blueprint.paste_recipe(asm, { name = asm.name, recipe = "iron-gear-wheel" })
    error("another mod's handler", 0)
  end)
end""")(pk_asm, pk_c)
check(tuple(pk_err)[:2] == (False, "another mod's handler") and pk_all() == pk_was, f"an error in the build: {pk_err}, {pk_was} -> {pk_all()}")

# Out of the character's reach (the map's view, a paste or a blueprint from afar) the bag gets nothing: what the machine gives
# out lies on the ground beside it, for its force's robots. In reach it is all in the bag.
F.charted["3,0"] = True
pk_radar = spawn("radar", 100.5, 12.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": pk_radar}))
lua.eval('package.loaded["scripts.map"]').watch_radars(pk_c.surface)
pk_c.teleport(lua.table_from(pk_stood))
for pk_far in (False, True):
    pk_x = 100.5 if pk_far else 6.5
    pk_asm = spawn("assembling-machine-1", 100.5, 1.5, force="player") if pk_far else pk_near
    pk_invs = [pk_asm.get_inventory(2), pk_asm.get_inventory(3), pk_asm.get_module_inventory(),
               pk_asm.get_inventory(g.defines.inventory.crafter_trash)]
    pk_mods = pk_invs[2]
    for pk_how in ("paste", "blueprint", "window"):
        pk_fill()
        F.no_modules["iron-gear-wheel"] = None
        pk_was = pk_all()
        if pk_how == "window":
            send({"t": "hello", "v": 1, "sid": "pk", "w": 1})
            send({"t": "open", **target_of(pk_asm), "rv": 1, "si": pk_c.surface.index})
            send({"t": "set_recipe", "u": pk_asm.unit_number, "recipe": "iron-gear-wheel"})
        elif pk_how == "paste":
            pk_from.set_recipe("iron-gear-wheel")
            send({"t": "paste_settings", "f": [pk_from.unit_number, 0, fixed(12.5), fixed(1.5)], **target_of(pk_asm)})
        else:
            pk_blueprint("iron-gear-wheel", x=pk_x)
        tick(2)
        pk_ground = {(s.position.x, s.position.y, s.force and s.force.name) for s in F.spilled.values()}
        pk_out = sum(s.count for s in F.spilled.values())
        pk_bag = sum(pk_names(False, pk_main).values())
        check(pk_recipe() == "iron-gear-wheel" and pk_all() == pk_was
              and (pk_bag == 0 and pk_out > 0 and pk_ground == {(100.5, 1.5, "player")} if pk_far else pk_bag > 0 and pk_out == 0),
              f"recipe by {pk_how}, out of reach {pk_far}: {pk_was} -> {pk_all()}, {pk_bag} in the bag, {pk_out} on the ground at {pk_ground}, "
              f"{pk_recipe()}, said {texts(take())}")
        send({"t": "close"})

check((F.script_inventories or 0) <= 1, f"no script inventory is left behind but history's scratch: {F.script_inventories}")
