# Bridge test slice 97_craftable_dirty.py
# crafting.lua: the craftable counts read again only for the recipes a changed item can reach. An item no hand recipe
# uses (the robots taking a repair pack in a fight) costs no get_craftable_count at all; one that is used reads its
# recipes alone, and the list sent is the same as reading them all.

fresh_world()
send({"t": "hello", "v": 1, "sid": "cr", "w": 1})
tick(40)
take()
cr_me = g.storage.f3d.puppet
cr_bag = cr_me.get_main_inventory()
lua.execute("""
local c = F.datas[storage.f3d.puppet]  -- (the fake's own table: the entity itself refuses the write)
local real = c.get_craftable_count
cr_reads = {}
c.get_craftable_count = function(name) cr_reads[#cr_reads + 1] = name return real(name) end
cr_real = real
""")


def cr_run(n=70):
    got = None
    for i in range(n):
        if i % 30 == 0:
            send({"t": "hello", "v": 1, "sid": "cr", "w": 1})
        tick(1)
        for m in of_type(take(), "craftable"):
            got = {e[0]: e[1] for e in m["l"]}
    reads = list(g.cr_reads.values())
    lua.execute("cr_reads = {}")
    return got, reads


def cr_all():
    out = {}
    for name in g.storage.f3d.hand_recipes.values():
        n = g.cr_real(name)
        if n > 0:
            out[name] = n
    return out


cr_bag.insert(lua.table_from({"name": "iron-plate", "count": 40}))
cr_sent, cr_reads_first = cr_run()
check(cr_sent is not None and cr_sent == cr_all(), f"the craftable list after iron plates: {cr_sent}, read at once {cr_all()}")

cr_bag.insert(lua.table_from({"name": "repair-pack", "count": 5}))
cr_sent, cr_reads_none = cr_run()
check(cr_sent is None and cr_reads_none == [], f"an item no recipe uses reads no counts: {cr_reads_none}, sent {cr_sent}")

cr_bag.insert(lua.table_from({"name": "iron-gear-wheel", "count": 10}))
cr_sent, cr_reads_gear = cr_run()
cr_hand = len(list(g.storage.f3d.hand_recipes.values()))
check(cr_sent is None or cr_sent == cr_all(), f"the list after gears: {cr_sent}, read at once {cr_all()}")
check(0 < len(cr_reads_gear) < cr_hand, f"gears read only the recipes using them: {cr_reads_gear} of {cr_hand}")

cr_bag.remove(lua.table_from({"name": "iron-plate", "count": 40}))
cr_sent, _ = cr_run()
check(cr_sent is not None and cr_sent == cr_all(), f"the list after the plates left: {cr_sent}, read at once {cr_all()}")
