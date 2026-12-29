# Bridge test slice 97: recipes the surface's conditions forbid (`rdet` sc, refused in a machine and by hand;
# /f3d-perf recipe_conditions), `planet` ic, and lightning rods where there is no lightning.

fresh_world()
lua.execute("""
prototypes.recipe["iron-gear-wheel"].surface_conditions = { { property = "gravity", min = 0, max = 0 } }
prototypes.recipe["transport-belt"].surface_conditions = { { property = "pressure", min = 1000, max = 1.7976931348623157e308 } }
prototypes.entity["lightning-rod"].items_to_place_this = { { name = "lightning-rod", count = 1 } }
""")


def sc_wait(n):
    """n ticks with the client still there (it is dropped after 600 without a hello)."""
    for _ in range(n // 10):
        send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
        tick(10)


sc_wait(60)
sc_msgs = take()
sc_eid = {rec[1]: rec[0] for m in of_type(sc_msgs, "protos") for rec in m["l"]}
sc_rdet = of_type(sc_msgs, "rdet")
check(sc_rdet and sc_rdet[0]["part"] == 1 and sc_rdet[0].get("sc") == {"iron-gear-wheel": [["gravity", 0, 0]], "transport-belt": [["pressure", 1000, 1e9]]},
      f"rdet sc: the recipes with surface conditions, an open side 1e9, the others left out: {sc_rdet[:1] and sc_rdet[0].get('sc')}")
sc_planet = of_type(sc_msgs, "planet")
check(sc_planet and "ic" not in sc_planet[-1] and [sc_eid["lightning-rod"], "lightning", 1, 1e9] in sc_planet[-1]["nb"],
      f"planet: no ic, and a lightning rod isn't for a planet without lightning: {sc_planet[-1:]}")
sc_wait(610)
check(not of_type(take(), "rdet"), "rdet isn't sent again while nothing changes")

sc_me = g.storage.f3d.puppet
sc_asm = spawn("assembling-machine-1", sc_me.position.x + 4.5, sc_me.position.y + 0.5, force="player")
send(open_cmd(sc_asm))
tick(2)
take()


def sc_try(recipe):
    """What setting a recipe in the machine and crafting it by hand say, and whether each was done."""
    send({"t": "set_recipe", "u": sc_asm.unit_number, "recipe": recipe})
    tick(2)
    said = texts(take())
    now = sc_asm.get_recipe()
    set_it = now is not None and (now[0] if isinstance(now, tuple) else now).name == recipe
    before = sc_me.crafting_queue_size
    send({"t": "craft", "recipe": recipe, "n": 1})
    tick(2)
    return set_it, sc_me.crafting_queue_size > before, said, texts(take())


sc_got = sc_try("transport-belt")
check(sc_got == (True, True, [], []), f"a recipe whose conditions Nauvis meets is set and crafted: {sc_got}")
sc_got = sc_try("iron-gear-wheel")
check(sc_got[:2] == (False, False) and all(len(s) == 1 and "gravity is 10" in s[0] and "at most 0" in s[0] for s in sc_got[2:]),
      f"one for space only is refused in a machine and by hand, with the reason: {sc_got}")
check((sc_asm.get_recipe()[0] if isinstance(sc_asm.get_recipe(), tuple) else sc_asm.get_recipe()).name == "transport-belt",
      "and the machine keeps the recipe it had")

for sc_kind, sc_name, sc_want in (("recipe", "iron-gear-wheel", [["gravity", 0, 0]]), ("recipe", "iron-plate", None),
                                  ("entity", "burner-inserter", [["gravity", 0.1, 1e9]]), ("entity", "wooden-chest", None)):
    send({"t": "pedia", "kind": sc_kind, "name": sc_name})
    tick(4)
    sc_page = of_type(take(), "pedia")
    check(sc_page and sc_page[-1]["found"] == 1 and sc_page[-1]["d"].get("sc") == sc_want,
          f"pedia sc of {sc_name}: {sc_page and sc_page[-1]['d'].get('sc')}")

# A surface Factorio checks no conditions on (`ignore_surface_conditions`).
sc_planets, sc_space = g.package.loaded["scripts.planets"], g.package.loaded["scripts.space"]
F.surface.ignore_surface_conditions = True
sc_msg = sc_planets.planet_message(F.surface)
check(sc_msg.ic == 1 and len(sc_msg.nb) == 0, f"planet ic 1 and nothing forbidden: {to_py(sc_msg)}")
sc_got = sc_try("iron-gear-wheel")
check(sc_got == (True, True, [], []), f"nor is a recipe: {sc_got}")
F.surface.ignore_surface_conditions = False

# The switch off: as before, and the client hears that nothing is forbidden.
sc_asm.set_recipe("transport-belt")
g.storage.f3d_perf = lua.table_from({"recipe_conditions": False})
sc_got = sc_try("iron-gear-wheel")
check(sc_got == (True, True, [], []), f"/f3d-perf recipe_conditions off: set and crafted, as before: {sc_got}")
sc_wait(610)
sc_rdet = of_type(take(), "rdet")
check(sc_rdet and all("sc" not in m for m in sc_rdet), f"and rdet comes again without sc: {[m.get('sc') for m in sc_rdet]}")
g.storage.f3d_perf = None
sc_wait(610)
sc_rdet = of_type(take(), "rdet")
check(sc_rdet and "sc" in sc_rdet[0], "on again: with it")

# Lightning rods: refused where the planet has none, not where it has.
sc_rod = g.prototypes.entity["lightning-rod"]
check("no lightning" in str(sc_space.cant_build(F.surface, sc_rod)), f"a lightning rod on Nauvis: {sc_space.cant_build(F.surface, sc_rod)}")
F.planet_data.lightning = lua.table_from(["nauvis"])
forget(sc_planets.tick, "lightning_cache")
check(sc_space.cant_build(F.surface, sc_rod) is None and len(sc_space.blocked(F.surface)) == 0, "and where the planet has lightning")

# The character lands on the surface the remote view shows: told as its own surface, so by hand that one counts now.
sc_other = g.game.planets["vulcanus"].create_surface()
send({"t": "view", "si": sc_other.index, "x": 0, "y": 0})
tick(2)
sc_surf = of_type(take(), "surface")
check(sc_surf and sc_surf[-1].get("view") == 1, f"the remote view on Vulcanus: {sc_surf}")
sc_me.teleport(lua.table_from({"x": 1.5, "y": 1.5}), sc_other)
tick(2)
sc_msgs = take()
sc_surf = of_type(sc_msgs, "surface")
check(sc_surf and sc_surf[-1]["si"] == sc_other.index and "view" not in sc_surf[-1] and of_type(sc_msgs, "planet"),
      f"landing there: `surface` without view, and `planet`: {sc_surf}")
tick(2)
check(not of_type(take(), "surface"), "once")

# What protocol.py takes.
sc_ok = {"t": "rdet", "k": 1, "r": 1, "part": 1, "parts": 1, "l": [], "sc": {"a": [["gravity", 0, 0]]}}
check(not protocol.problems(sc_ok) and protocol.problems({**sc_ok, "sc": {"a": [["gravity", 2, 1]]}})
      and protocol.problems({**sc_ok, "part": 2, "parts": 2}), "rdet sc: min over max, and one on another part, are faults")
sc_asm.destroy()
tick(2)
take()
