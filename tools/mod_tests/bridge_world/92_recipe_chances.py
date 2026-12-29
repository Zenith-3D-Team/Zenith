# Bridge test slice 92_recipe_chances.py
# What the game says about things, as Factorio says it. Results with a chance (uranium-235, scrap, seeds, the recycler's
# half plate) in the crafting tooltip (`rdet`), Factoriopedia (`pedia`), a machine's window (`gui` rd) and the pointer's
# card (`hinfo` io); a planet's page with the values it doesn't name, what is its own, what it holds, its asteroids and
# what unlocks it; an entity's own localised name (`names`).

fresh_world()
lua.execute("""
prototypes.technology["planet-discovery-vulcanus"] = { name = "planet-discovery-vulcanus",
  effects = { { type = "unlock-space-location", space_location = "vulcanus" } } }
local function only(name, min, max)
  return { name = name, products = {}, ingredients = {}, categories = {}, surface_conditions = { { property = "pressure", min = min, max = max } } }
end
prototypes.recipe["fc-foundry"] = only("fc-foundry", 4000, 4000)
prototypes.recipe["fc-thin-air"] = only("fc-thin-air", 0, 1000)
prototypes.entity["huge-rock"].surface_conditions = { { property = "magnetic-field", min = 90, max = 99 } }
-- Two of one group whose subgroups' orders are "b" and "ba" (the game's grass and its fluids in the ground).
for name, order in pairs({ ["fc-b"] = "b", ["fc-ba"] = "ba" }) do
  prototypes.item[name] = { name = name, order = order == "b" and "z" or "a", group = { name = "environment", order = "e" },
    subgroup = { name = "of-" .. order, order = order } }
end
-- A mod with long names of its own, and one text no message should carry.
for i = 1, 60 do
  prototypes.recipe["fc-long-" .. i] = only("fc-long-" .. i, 4000, 4000)
  prototypes.recipe["fc-long-" .. i].localised_name = { "", string.rep("long ", 100), { "item-name.iron-plate" } }
end
prototypes.recipe["fc-long-1"].localised_name = { "", string.rep("x", 5000) }
for _, name in ipairs({ "uranium-processing", "kovarex-enrichment-process", "scrap-recycling" }) do game.forces.player.recipes[name].enabled = true end
""")
send({"t": "hello", "v": 1, "sid": "fc", "w": 1})
tick(30)
fc_msgs = take()

# --- the crafting tooltip ----------------------------------------------------------------------------------------
fc_rdet = {r[0]: r for m in of_type(fc_msgs, "rdet") for r in m["l"]}
fc_uran = fc_rdet.get("uranium-processing", [])
check(fc_uran[9:] == [[["item", "uranium-235", 0.007], ["item", "uranium-238", 0.993]], [[0.007, 1, 1], [0.993, 1, 1]]],
      f"rdet: uranium-235 comes in 0.7% of the crafts: {fc_uran[9:]}")
fc_scrap = fc_rdet.get("scrap-recycling", [])
check(fc_scrap[9:] == [[["item", "iron-gear-wheel", 0.2], ["item", "stone", 0.04], ["item", "holmium-ore", 0.01]],
                       [[0.2, 1, 1], [0.04, 1, 1], [0.01, 1, 1]]], f"rdet: scrap's results at their own chances: {fc_scrap[9:]}")
check(len(fc_rdet.get("transport-belt", [])) == 10, f"rdet: a certain recipe has no chances: {fc_rdet.get('transport-belt')}")

# --- Factoriopedia ---------------------------------------------------------------------------------------------------
for fc_n in ("uranium-processing", "iron-gear-wheel-recycling", "yumako-processing", "kovarex-enrichment-process"):
    send({"t": "pedia", "kind": "recipe", "name": fc_n})
for fc_n in ("nauvis", "vulcanus", "solar-system-edge"):
    send({"t": "pedia", "kind": "planet", "name": fc_n})
tick(12)
fc_pages = {m["name"]: m["d"] for m in of_type(take(), "pedia")}
check(fc_pages["uranium-processing"]["prod_detail"] == [[0.007, 1, 1], [0.993, 1, 1]]
      and fc_pages["uranium-processing"]["prod"][0][2] == 0.007, f"pedia: uranium processing: {fc_pages['uranium-processing']}")
check(fc_pages["iron-gear-wheel-recycling"]["prod"] == [["item", "iron-plate", 0.5]]
      and fc_pages["iron-gear-wheel-recycling"]["prod_detail"] == [[1, 0, 1, 0.5]],
      f"pedia: a recycled gear wheel gives half a plate: {fc_pages['iron-gear-wheel-recycling']}")
check(fc_pages["yumako-processing"]["prod_detail"] == [[0.02, 1, 1], [1, 2, 2]], f"pedia: seeds in 2%: {fc_pages['yumako-processing']}")
check(fc_pages["kovarex-enrichment-process"]["prod"] == [["item", "uranium-235", 41], ["item", "uranium-238", 2]]
      and "prod_detail" not in fc_pages["kovarex-enrichment-process"], "pedia: Kovarex has no chances")

send({"t": "pedia_index"})
tick(3)
fc_index = [r[1] for m in of_type(take(), "pidx") for r in m["l"]]
check(fc_index.index("fc-b") < fc_index.index("fc-ba"), "pidx: a subgroup of order b stands before one of order ba")
check(of_type(fc_msgs, "welcome")[0].get("pv") == 2, f"welcome: the version of Factoriopedia's pages: {of_type(fc_msgs, 'welcome')}")

# --- a planet's page ---------------------------------------------------------------------------------------------
fc_nauvis, fc_vulcanus = fc_pages["nauvis"], fc_pages["vulcanus"]
check(fc_nauvis["props"] == {"gravity": 10, "pressure": 1000, "magnetic-field": 90, "solar-power": 100, "robot-energy-usage": 1,
                             "day-night-cycle": 25200}, f"pedia: Nauvis has the values it doesn't name too: {fc_nauvis['props']}")
check([fc_vulcanus["props"].get(k) for k in ("gravity", "pressure", "magnetic-field")] == [40, 4000, 25],
      f"pedia: Vulcanus' values: {fc_vulcanus['props']}")
check([n for n in fc_vulcanus.get("only_recipes") if "long" not in n] == ["fc-foundry"] and not fc_vulcanus.get("only_entities")
      and not fc_nauvis.get("only_recipes") and fc_nauvis.get("only_entities") == ["huge-rock"],
      f"pedia: a planet's own recipes and buildings, not what a platform may make too: {fc_vulcanus} {fc_nauvis}")
check(sorted(fc_nauvis["contains"][:-1]) == [["entity", "huge-rock"], ["entity", "iron-ore"], ["entity", "tree-01"]]
      and fc_nauvis["contains"][-1] == ["fluid", "water"],
      f"pedia: what Nauvis holds, its trees once, then the water: {fc_nauvis.get('contains')}")
check(fc_vulcanus["asteroids"] == [["entity", "medium-metallic-asteroid"], ["item", "metallic-asteroid-chunk"]],
      f"pedia: the asteroids over Vulcanus, none that never comes: {fc_vulcanus.get('asteroids')}")
check(fc_vulcanus["unlocked"] == ["planet-discovery-vulcanus"] and not fc_nauvis.get("unlocked"),
      f"pedia: what unlocks a planet: {fc_vulcanus.get('unlocked')}")



def fc_evolution(name):
    send({"t": "pedia", "kind": "planet", "name": name, "live": 1})
    tick(3)
    return [{k: v for k, v in m.items() if k in ("kind", "name", "found", "ev", "d")} for m in of_type(take(), "pedia")]


fc_ev = fc_evolution("nauvis")
check(fc_ev == [{"kind": "planet", "name": "nauvis", "found": 1, "ev": 2500}], f"pedia: a planet's evolution factor by itself: {fc_ev}")
lua.execute("fc_factor = game.forces.enemy.get_evolution_factor game.forces.enemy.get_evolution_factor = function(surface) return 0.34157 end")
check([m["ev"] for m in fc_evolution("nauvis")] == [3416] and "ev" not in fc_nauvis, "pedia: as it is now, not as it was; the kept page has none")
lua.execute("game.forces.enemy.get_evolution_factor = fc_factor")
check([m["ev"] for m in fc_evolution("vulcanus")] == [-1], "pedia: none where no surface is yet")
# It costs two reads, not a page, and asking (the client does so by itself) is no player's input; a page asked for is both.
fc_asked = []
for fc_live in ({"live": 1}, {}):
    g.storage.f3d.last_input = 1
    send({"t": "pedia", "kind": "planet", "name": "nauvis", **fc_live})
    fc_input = int(g.storage.f3d.last_input) != 1
    tick(1)
    fc_asked.append((fc_input, int(g.storage.f3d.bud.jobs.reqs or 0)))
check(fc_asked == [(False, 1), (True, 150)], f"pedia: the evolution's question and a page, player's input and units: {fc_asked}")
take()
check(not fc_pages["solar-system-edge"]["props"], f"pedia: the edge is no planet and has no values: {fc_pages['solar-system-edge']}")

# --- a machine's window and the pointer's card ----------------------------------------------------------------------
fc_asm = spawn("assembling-machine-1", 3.5, -4.5, force="player")
fc_data = F.entity_data(fc_asm)


def fc_card(recipe, energy, speed=1, productivity=0):
    fc_asm.set_recipe(recipe)
    fc_recipe = fc_asm.get_recipe()
    (fc_recipe[0] if isinstance(fc_recipe, tuple) else fc_recipe).energy = energy
    fc_data.crafting_speed, fc_data.crafting_progress, fc_data.productivity_bonus = speed, 0.5, productivity
    send({"t": "hinfo", "q": 5, "u": fc_asm.unit_number, "p": 0, "x": fixed(3.5), "y": fixed(-4.5)})
    tick(2)
    return next((m for m in of_type(take(), "hinfo") if m.get("q") == 5), {}).get("io", {}).get("o")


fc_o = fc_card("uranium-processing", 12)
check(fc_o == [["item", "uranium-235", 1, 0.007], ["item", "uranium-238", 83, 0.993]],
      f"hinfo: a centrifuge's 0.6 uranium-235 a thousand seconds is not nothing, and says its 0.7%: {fc_o}")
fc_o = fc_card("scrap-recycling", 0.2, speed=0.5)
check(fc_o == [["item", "iron-gear-wheel", 500, 0.2], ["item", "stone", 100, 0.04], ["item", "holmium-ore", 25, 0.01]],
      f"hinfo: 2.5 scrap a second give half a gear wheel: {fc_o}")
fc_o = fc_card("scrap-recycling", 0.2, speed=0.5, productivity=0.5)
check([r[2] for r in fc_o] == [750, 150, 38], f"hinfo: scrap with +50% productivity: {fc_o}")
fc_o = fc_card("iron-gear-wheel-recycling", 1, productivity=1)
check(fc_o == [["item", "iron-plate", 1000]], f"hinfo: the half plate, and the bonus craft's half: {fc_o}")
fc_o = fc_card("kovarex-enrichment-process", 1, productivity=0.5)
check(fc_o == [["item", "uranium-235", 41500], ["item", "uranium-238", 2000]],
      f"hinfo: productivity gives Kovarex half an uranium-235 more, not 20: {fc_o}")
fc_asm.set_recipe("uranium-processing")
send(open_cmd(fc_asm))
tick(3)
fc_gui = [m for m in of_type(take(), "gui") if m.get("rd")]
check(fc_gui and fc_gui[-1]["rd"]["o"] == [["item", "uranium-235", 0.007], ["item", "uranium-238", 0.993]]
      and fc_gui[-1]["rd"]["od"] == [[0.007, 1, 1], [0.993, 1, 1]], f"gui: the machine's window has the chances: {fc_gui[-1:]}")

# --- names -----------------------------------------------------------------------------------------------------------
fc_parts = of_type(fc_msgs, "names")
fc_all = [r for m in fc_parts for r in m["l"]]
fc_names = [r for r in fc_all if "long" not in r[1]]
check([m["part"] for m in fc_parts] == list(range(1, len(fc_parts) + 1)) and all(m["parts"] == len(fc_parts) for m in fc_parts)
      and len(fc_parts) > 4 and max(len(json.dumps(m)) for m in fc_parts) < 8000 and len(fc_all) - len(fc_names) == 59,
      f"names: cut by bytes, not by count, a text of 5000 left out: {[len(json.dumps(m)) for m in fc_parts]}, {len(fc_all)}")
check(fc_names == [["entity", "tree-01", ["entity-name.tree"]], ["entity", "tree-02-red", ["entity-name.tree-red"]],
                   ["recipe", "iron-gear-wheel-recycling", ["recipe-name.recycling", ["item-name.iron-gear-wheel"]]]],
      f"names: a tree's own name, a recipe's; none where the inner name's text is it: {fc_names}")
