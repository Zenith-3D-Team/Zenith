# Bridge test slice 125_disco_science.py
# The mod Disco Science (disco_science.lua): `rs` carries `ds` (the research's pack colours, asked of the mod, its
# high quality setting, the labs it lights) only while the mod is in the game.

fresh_world()
send({"t": "hello", "v": 1, "sid": "ds1", "w": 0})
tick(20)


def disco_rs():
    take()
    send({"t": "research", "name": "automation"})
    tick(2)
    return [m for m in of_type(take(), "rs")]


got = disco_rs()
check(got and "ds" not in got[-1], f"disco: without the mod `rs` has no ds: {got[-1:]}")

lua.execute("""
script.active_mods.DiscoScience = "2.1.0"
settings.global["discoscience-high-quality"] = { value = true }
-- A lab the mod's data stage prepared (its script trigger), and one it didn't.
prototypes.entity["ds-lab"] = { name = "ds-lab", type = "lab", tile_width = 6, created_effect = { { type = "direct",
  action_delivery = { { type = "instant", source_effects = { { type = "script", effect_id = "ds-create-lab" } } } } } } }
prototypes.entity["plain-lab"] = { name = "plain-lab", type = "lab", tile_width = 3 }
ds_colors = { ["automation-science-pack"] = { r = 0.91, g = 0.16, b = 0.20 } }
remote.add_interface("DiscoScience", { getIngredientColor = function(name) return ds_colors[name] end })
""")
got = disco_rs()
ds = got[-1].get("ds") if got else None
check(ds and ds["c"] == [232, 41, 51] and ds["q"] == 1, f"disco: the research's pack colours, from the mod: {ds}")
check(ds and ds["l"] == [["ds-lab", 2]], f"disco: the labs it lights, at their size: {ds}")

lua.execute("""
settings.global["discoscience-high-quality"].value = false
ds_colors["automation-science-pack"] = { 10, 200, 30 }  -- another mod's, as an array of 0..255
""")
got = disco_rs()
ds = got[-1].get("ds") if got else None
check(ds and ds["c"] == [10, 200, 30] and ds["q"] == 0, f"disco: a colour given 0..255, high quality off: {ds}")

lua.execute('ds_colors = {}')
got = disco_rs()
ds = got[-1].get("ds") if got else None
check(ds and ds["c"] == [255, 0, 255], f"disco: no known colour is magenta, as the mod: {ds}")

lua.execute("""
script.active_mods.DiscoScience = nil
settings.global["discoscience-high-quality"] = nil
F.remote.DiscoScience = nil
prototypes.entity["ds-lab"], prototypes.entity["plain-lab"] = nil, nil
""")
got = disco_rs()
check(got and "ds" not in got[-1], f"disco: gone with the mod: {got[-1:]}")
fresh_world()
