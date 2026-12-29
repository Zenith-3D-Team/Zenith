# Bridge test slice 90_hand_craft_counts.py
# What the character makes by hand is counted in the save's production statistics by the bridge (crafting.lua), and that
# sets off research. A recipe with chances (2.1.7: `independent_probability`, `shared_probability`) was counted with
# every possible result as made. Checked: 100 scrap by hand add exactly what landed in the bag, whatever else moves the
# same items meanwhile; no holmium ore is counted before the first real one; what a craft uses
# up is left to the game, which counts it itself (2.1.28).

fresh_world()

send({"t": "hello", "v": 1, "sid": "hc", "w": 1})
tick(30)
take()
hc_c = g.storage.f3d.puppet
hc_main = hc_c.get_main_inventory()
hc_chest = spawn("wooden-chest", 3.5, 0.5, force="player")
hc_box = hc_chest.get_inventory(g.defines.inventory.chest)
F.inventory_space = 100000
lua.execute("""
for _, name in ipairs({ "scrap-recycling", "yumako-processing" }) do game.forces.player.recipes[name].enabled = true end
for i = #F.flowed, 1, -1 do F.flowed[i] = nil end
""")
# One craft of the front entry finishes, as the game does it between two ticks: its products land, the queue shrinks.
hc_finish = lua.eval("""function(...)
  local c = storage.f3d.puppet
  for _, name in ipairs({ ... }) do c.get_main_inventory().insert({ name = name, count = 1 }) end
  c.cancel_crafting({ index = c.crafting_queue[1].index, count = 1 })
end""")


def hc_counted():
    out = {}
    for r in F.flowed.values():
        _, name, n = tuple(r.values())
        out[name] = out.get(name, 0) + n
    return out


send({"t": "craft", "recipe": "scrap-recycling", "n": 100})
hc_box.insert(lua.table_from({"name": "iron-gear-wheel", "count": 60}))
hc_main.insert(lua.table_from({"name": "stone", "count": 40}))
hc_real = {}
hc_early = None
for hc_i in range(100):
    if hc_i % 10 == 0:
        send({"t": "hello", "v": 1, "sid": "hc", "w": 1})
    # A fixed row of outcomes: a gear every 5th, a stone every 25th, holmium ore once, at the 73rd; else nothing.
    hc_out = ["holmium-ore"] if hc_i == 72 else ["iron-gear-wheel"] if hc_i % 5 == 0 else ["stone"] if hc_i % 25 == 3 else []
    for hc_name in hc_out:
        hc_real[hc_name] = hc_real.get(hc_name, 0) + 1
    if hc_i == 72:
        hc_early = hc_counted().get("holmium-ore", 0)
    hc_finish(*hc_out)
    # The player moves the same things about, before the bridge's tick as after it.
    if hc_i % 7 == 0:
        send({"t": "fast", **target_of(hc_chest), "half": 1})
    tick(1)
    if hc_i % 7 == 3:
        send({"t": "fast", **target_of(hc_chest), "item": "stone", "n": 2, "half": 0})
    if hc_i % 7 == 5:
        send({"t": "fast", **target_of(hc_chest), "item": "iron-gear-wheel", "n": 3, "half": 0})
tick(3)
hc_got = hc_counted()
check(hc_early == 0, f"no holmium ore counted before the first real one, so its research stays closed: {hc_early}")
check(hc_got == hc_real,
      f"100 scrap by hand: counted {hc_got}, landed in the bag {hc_real}")

# A certain product beside one with a chance; and a full bag, where a craft that is done waits with its products (the
# game puts them in as room comes, the queue's progress standing at 1): each is counted once.
lua.execute("for i = #F.flowed, 1, -1 do F.flowed[i] = nil end")
send({"t": "craft", "recipe": "yumako-processing", "n": 3})
tick(1)
hc_finish("yumako-mash", "yumako-mash")
tick(1)
check(hc_counted() == {"yumako-mash": 2}, f"no seed landed, none counted: {hc_counted()}")
hc_c.crafting_queue_progress = 1
hc_main.insert(lua.table_from({"name": "yumako-seed", "count": 1}))
tick(4)
check(hc_counted().get("yumako-seed") == 1, f"the seed of a craft that waits for room: {hc_counted()}")
hc_finish("yumako-mash", "yumako-mash")
hc_c.crafting_queue_progress = 0
tick(2)
check(hc_counted() == {"yumako-mash": 4, "yumako-seed": 1}, f"once, not again when it ends: {hc_counted()}")
