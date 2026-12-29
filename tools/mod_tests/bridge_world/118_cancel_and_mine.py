# Bridge test slice 118_cancel_and_mine.py
# A cancel that names another recipe than the entry now at that index (the queue moved under the click) cancels nothing.

fresh_world()

send({"t": "hello", "v": 1, "sid": "cm", "w": 1})
tick(30)
take()
cm_c = g.storage.f3d.puppet
lua.execute('game.forces.player.recipes["iron-gear-wheel"].enabled = true')
cm_c.get_main_inventory().insert(lua.table_from({"name": "iron-plate", "count": 40}))
send({"t": "craft", "recipe": "iron-gear-wheel", "n": 3})
cm_i = cm_c.crafting_queue[1].index
send({"t": "cancel_craft", "i": cm_i, "n": 1, "r": "copper-cable"})
assert cm_c.crafting_queue[1].count == 3, "a stale cancel took a craft"
send({"t": "cancel_craft", "i": cm_i, "n": 1, "r": "iron-gear-wheel"})
assert cm_c.crafting_queue[1].count == 2, "a cancel naming its recipe did nothing"
send({"t": "cancel_craft", "i": cm_i, "n": 1})
assert cm_c.crafting_queue[1].count == 1, "a cancel from an older client did nothing"

# An ore that gives several at a time, mined with room for one: the rest lies on the ground.
cm_ore = spawn("iron-ore", cm_c.position.x + 1.5, cm_c.position.y, amount=5)
cm_ore.prototype.mineable_properties.products[1].amount = 4
F.inventory_space = 1
cm_spilled = len(F.spilled)
cm_at = (fixed(cm_ore.position.x), fixed(cm_ore.position.y))
for cm_t in range(40):
    if cm_ore.amount < 5:
        break
    send({"t": "mine", "u": 0, "p": int(g.package.loaded["scripts.registry"].entity_id("iron-ore")), "x": cm_at[0], "y": cm_at[1]})
    tick(10)
assert cm_ore.amount == 4, "one ore was mined"
assert sum(F.spilled[i].count for i in range(cm_spilled + 1, len(F.spilled) + 1)) == 3, "three went on the ground"
cm_ore.prototype.mineable_properties.products[1].amount = 1
F.inventory_space = float("inf")
