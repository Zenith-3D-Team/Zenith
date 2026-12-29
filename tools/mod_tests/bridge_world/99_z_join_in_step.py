# Bridge test slice 99_z_join_in_step.py
# A player who joins in the middle of a multiplayer game stays in step (../join_check.py: two games of the same course,
# one's modules loaded anew at the joins, the whole of storage and of the fake world compared after every tick).
# On 0.3.3 the map's chart cache and the entities the bridge remembered from earlier commands gave desyncs here.
#
# Joined at every tick of the course in turn (once, by hand: joins=range(5 + k, 600, 6), k = 0..5) it was as green as here.
#
# Not covered: a belt round cut by the join in earnest (99_belt_join has its own course), a roboport network of
# several cells whose list changes half read (fix/roboport-cells-desync), Factorio itself (its own checksum, its Lua's
# table order), what only a real world does (belts moving, robots flying, biters), other surfaces and platforms, and a
# team other than the player's.

from join_check import World as JoinWorld, compare as join_compare

J_PORT2 = CLIENT_PORT + 7
# Faults being repaired elsewhere: name -> the paths left out. Take a mark out with its repair.
J_KNOWN = {}


def j_course(w):
    """A bit of everything the bridge keeps in storage or does in the game, for two clients."""
    g, F, lua = w.g, w.F, w.lua
    eid = g.package.loaded["scripts.registry"].entity_id
    hello = {"t": "hello", "v": 1, "sid": "join-1", "w": 0, "b": 1, "ie": 2, "ho": 1, "rb": 1, "lod": 1, "fc": 1, "z": 1, "bl": 1, "bs": 1}
    hello2 = {**hello, "sid": "join-2"}

    def ref(e):
        return {"u": int(e.unit_number or 0), "p": int(eid(e.name)), "x": fixed(e.position.x), "y": fixed(e.position.y)}

    def run(n, two=True):
        for _ in range(n):
            if w.t % 100 == 0:
                w.send({**hello, "w": 1})
                if two:
                    w.send({**hello2, "w": 1}, J_PORT2)
            w.tick()

    def skip(n):
        """The game's clock moved on (nothing happens meanwhile): the ages of what is kept."""
        g.game.tick = g.game.tick + n
        for s in [g.storage.f3d, *(g.storage.f3d_extra or {}).values()]:
            if s.client:
                s.client.last_seen = g.game.tick

    def did(cond, what):
        """That the course does what it says (looked at once, on the host): else the comparison says nothing."""
        if w is j_host:
            check(bool(cond), f"join course: {what}")

    def st():
        return g.storage.f3d  # (another table after each load)

    def raised(name, **data):
        F["raise"](name, lua.table_from(data))

    # The world.
    for x in range(-3, 4):
        for y in range(-3, 4):
            F.charted[f"{x},{y}"] = True
    for i in range(30):
        w.spawn("stone-wall", 0.5 + i, 20.5, force="player")
    asm = w.spawn("assembling-machine-1", 6.5, 4.5, force="player")
    asm.status = g.defines.entity_status.working
    asm2 = w.spawn("assembling-machine-1", 10.5, 4.5, force="player")
    chest = w.spawn("wooden-chest", 3.5, 2.5, force="player")
    F.inventories[chest]["chest"].insert(lua.table_from({"name": "iron-plate", "count": 80}))
    chest2 = w.spawn("wooden-chest", 4.5, 2.5, force="player")
    lab = w.spawn("lab", 14.5, 4.5, force="player")
    F.inventories[lab]["input"].insert(lua.table_from({"name": "automation-science-pack", "count": 3}))
    lamp = w.spawn("small-lamp", 1.5, 5.5, force="player")
    lamp.status = g.defines.entity_status.working
    pole = w.spawn("small-electric-pole", 2.5, 6.5, force="player")
    pole2 = w.spawn("small-electric-pole", 5.5, 7.5, force="player")
    tank = w.spawn("storage-tank", 18.5, 8.5, force="player")
    F.set_fluid(tank, 1, lua.table_from({"name": "water", "amount": 400, "temperature": 25}), 25000)
    turret = w.spawn("gun-turret", -4.0, 6.0, force="player")
    radar = w.spawn("radar", -9.5, 9.5, force="player")
    radar.status = g.defines.entity_status.working
    ins = [w.spawn("inserter", -6.5 + i, -5.5, force="player", direction=4) for i in range(4)]
    belts = [w.spawn("transport-belt", -8.5 + i, -7.5, force="player", direction=4) for i in range(10)]
    F.put_on_belt(belts[2], 1, "iron-plate", 0.3, 9001)
    port = w.spawn("roboport", 12.0, 12.0, force="player")
    port2 = w.spawn("roboport", 60.0, 12.0, force="player")
    F.lnets = lua.table_from({"nauvis": lua.table_from([
        F.make_network(3, lua.table_from([2, 4, 1, 3]), lua.table_from([lua.table_from(["iron-plate", 50])]),
                       lua.table_from([F.make_cell(port, 25, 55)])),
        F.make_network(4, lua.table_from([0, 0, 0, 0]), lua.table(), lua.table_from([F.make_cell(port2, 25, 55)]))])})
    bots = [w.spawn("construction-robot", 8.0 + i, 10.0, force="player") for i in range(3)]
    bots += [w.spawn("logistic-robot", 8.0 + i, 13.0, force="player") for i in range(3)]
    stop = w.spawn("train-stop", 20.5, -10.5, force="player", backer_name="Iron")
    loco = w.spawn("locomotive", 18.0, -14.0, force="player")
    car = w.spawn("car", -3.0, 0.0, force="player")
    tree = w.spawn("tree-01", -1.5, -1.5)  # (within Factorio's 2.7 tiles for trees and ore)

    # Two clients in; map, minimap, far view, alt mode, the lists.
    w.send(hello)
    w.send(hello2, J_PORT2)
    w.tick(4)
    sub = [[x, y] for x in (-1, 0, 1) for y in (-1, 0, 1)]
    for p in (CLIENT_PORT, J_PORT2):
        w.send({"t": "focus", "x": 0, "y": 0, "r": 64}, p)
        w.send({"t": "sub", "c": sub}, p)
        w.send({"t": "altc", "on": 1, "g": 1, "lf": 1}, p)
        w.send({"t": "alt", "on": 1}, p)
    c = g.storage.f3d.puppet
    for name, n in (("transport-belt", 50), ("iron-plate", 100), ("stone-wall", 20), ("assembling-machine-1", 5), ("concrete", 20),
                    ("small-electric-pole", 5), ("speed-module", 4), ("repair-pack", 3), ("wood", 10), ("wooden-chest", 5)):
        c.insert(lua.table_from({"name": name, "count": n}))
    run(6)
    stamps, last = {}, {}

    def ask_map(x1, y1, x2, y2, res, held=False, p=None):
        msg = {"t": "map", "cx1": x1, "cy1": y1, "cx2": x2, "cy2": y2, "res": res}
        if held:
            msg["h"] = [[x, y, st] for (x, y), st in sorted(stamps.items())]
        w.send(msg, p)

    def watch(n):
        for _ in range(n):
            run(1)
            for m in w.of_type("hist"):
                last["h"] = m["h"]
            for m in w.of_type("chart"):
                if m.get("st"):
                    stamps[(m["cx"], m["cy"])] = m["st"]

    ask_map(-1, -1, 1, 1, 4)
    ask_map(-2, -2, 1, 1, 8, p=J_PORT2)
    w.send({"t": "mrp", "q": 5})
    w.send({"t": "mtr"})
    w.send({"t": "lod_sub", "si": 1, "q": 11, "act": "map"})
    w.send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[2, 0], [2, 1], [3, 0]]})
    watch(25)
    w.marks["the map's pictures are cached"] = w.t
    ask_map(-1, -1, 1, 1, 4, held=True)  # the minimap again, stamps held
    watch(6)
    w.marks["between two asks of the map"] = w.t
    ask_map(-1, -1, 1, 1, 4)  # another view without stamps
    ask_map(-2, -2, 1, 1, 8, p=J_PORT2)
    w.send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[2, 0], [2, 1], [3, 0]]})
    watch(3)
    w.marks["in the middle of the map's charts"] = w.t
    watch(12)

    # Vehicles: mining one started and stopped, and again where it has moved on; getting in, driving, out.
    w.send({"t": "mine", **ref(car)})
    run(2)
    w.send({"t": "mine_stop"})
    where = ref(car)
    run(2)
    w.send({"t": "hinfo", "q": 1, **ref(car)})
    run(2)
    w.marks["a car hovered and mined"] = w.t
    car.teleport(lua.table_from({"x": c.position.x + 5.0, "y": c.position.y}))
    where = {**where, "x": fixed(car.position.x - 14.0)}
    w.send({"t": "mine", **where})
    run(3)
    did(st().mining is not None and int(st().mining.entity.unit_number) == int(car.unit_number), "the car that moved 14 tiles on is being mined")
    w.send({"t": "mine_stop"})
    w.send({"t": "modreq", "item": "speed-module", **where})
    w.send({"t": "open", **where})
    run(3)
    did(st().screen is not None, "the car's window is open")
    w.send({"t": "close"})
    car.teleport(lua.table_from({"x": c.position.x + 2.0, "y": c.position.y}))  # (getting in reaches less far than a window)
    w.send({"t": "enter", **where})
    run(3)
    w.marks["in the car"] = w.t
    did(car.get_driver() is not None, "the character drives")
    w.send({"t": "drive", "a": 1, "s": 1})
    run(5)
    w.send({"t": "drive", "a": 0, "s": 0})
    w.send({"t": "enter"})
    run(4)
    c.teleport(lua.table_from({"x": 0.0, "y": 0.0}))
    w.send({"t": "pin_q", "l": [int(car.unit_number)]})

    # Building, rotating, mining, wires, tiles, undo and redo.
    w.send({"t": "build", "item": "transport-belt", "x": fixed(2.5), "y": fixed(-3.5), "d": 4})
    w.send({"t": "build", "item": "wooden-chest", "x": fixed(-1.5), "y": fixed(3.5), "d": 0})
    w.send({"t": "build", "item": "assembling-machine-1", "x": fixed(-1.5), "y": fixed(12.5), "d": 0, "ghost": 1})
    w.send({"t": "tile", "item": "concrete", "x": fixed(-5.5), "y": fixed(3.5), "n": 1})
    run(3)
    w.send({"t": "rotate", **ref(belts[3])})
    w.send({"t": "wire", "k": "r", "a": ref(pole), "b": ref(pole2)})
    watch(2)
    w.marks["after building, before the undo"] = w.t
    did(c.surface.find_entity("wooden-chest", lua.table_from({"x": -1.5, "y": 3.5})), "a chest was built")
    did(belts[3].direction != 4, "a belt was turned")
    for what, h in (("undo", 0), ("undo", 1), ("redo", 1)):
        w.send({"t": what, "h": last.get("h", 0) - h})
        watch(2)
        if h == 1:
            did((belts[3].direction == 4) == (what == "undo"), f"the turned belt: {what}")
    w.send({"t": "mine", **ref(tree)})
    for _ in range(4):
        run(10)
        if tree.valid:
            w.send({"t": "mine", **ref(tree)})
    w.send({"t": "mine_stop"})
    did(not tree.valid, "a tree was mined")
    ask_map(-1, -1, 1, 1, 4, held=True)
    watch(10)

    # Inventories, windows, crafting, repair, recipes, logistics.
    w.send({"t": "open", **ref(chest)})
    run(3)
    w.send({"t": "take", "u": int(chest.unit_number), "inv": "chest", "item": "iron-plate", "n": 5})
    w.send({"t": "put", "u": int(chest.unit_number), "item": "wood", "n": 2})
    w.send({"t": "set_bar", "u": int(chest.unit_number), "n": 4})
    run(3)
    w.marks["a chest's window open"] = w.t
    did(st().screen is not None and F.inventories[chest]["chest"].get_item_count("iron-plate") == 75, "items were taken from the chest")
    w.send({"t": "sort", "inv": "main"})
    w.send({"t": "move", "from": "main", "fi": 1, "to": "main", "ti": 40})
    w.send({"t": "close"})
    w.send({"t": "fast", **ref(chest2), "item": "iron-plate", "half": 1})
    w.send({"t": "qb_set", "i": 1, "item": "transport-belt"})
    w.send({"t": "craft", "recipe": "iron-gear-wheel", "n": 3})
    run(3)
    w.send({"t": "modreq", "item": "speed-module", **ref(asm)})
    w.send({"t": "open", **ref(asm)})
    run(2)
    w.send({"t": "set_recipe", "u": int(asm.unit_number), "recipe": "iron-gear-wheel"})
    w.send({"t": "close"})
    w.send({"t": "paste_settings", "f": [int(asm.unit_number), int(eid(asm.name)), fixed(6.5), fixed(4.5)], **ref(asm2)})
    turret.health = 40
    w.send({"t": "repair", **ref(turret), "item": "repair-pack"})
    w.send({"t": "set_char_requests", "l": [["iron-plate", 1, -1]]})
    run(6)
    w.marks["crafting and repairing"] = w.t
    did(st().repair is not None, "the turret is being repaired")
    did(c.crafting_queue_size > 0, "the character crafts")
    run(8)
    w.send({"t": "cancel_craft", "i": 1, "n": 1})

    # Research, tags, searches, statistics, the encyclopedia.
    w.send({"t": "research", "name": "automation"})
    w.send({"t": "research", "name": "logistics"})
    run(3)
    did(g.game.forces.player.current_research is not None, "research goes on")
    w.send({"t": "research_cancel", "name": "logistics"})
    w.send({"t": "tag_add", "x": fixed(5), "y": fixed(6), "text": "base", "icon": ["item", "iron-plate"]})
    w.send({"t": "msearch", "q": 1, "s": "gear", "n": ["iron-gear-wheel"]})
    w.send({"t": "stats", "kind": "item", "prec": 2})
    w.send({"t": "pedia_index"}, J_PORT2)
    w.send({"t": "lnets"})
    run(2)
    w.marks["searches and lists under way"] = w.t
    run(12)

    # Blueprints and planners.
    inv = c.get_inventory(1)
    for i, name in enumerate(("blueprint", "deconstruction-planner", "upgrade-planner")):
        inv[60 + i].set_stack(lua.table_from({"name": name, "count": 1}))
    F.blueprint = lua.table_from([{"name": "transport-belt", "x": 0, "y": 0}, {"name": "wooden-chest", "x": 1, "y": 0}], recursive=True)
    F.upgrades = lua.table_from({"transport-belt": "fast-transport-belt"})
    w.send({"t": "copy", "x1": fixed(5), "y1": fixed(3), "x2": fixed(12), "y2": fixed(6), "cut": 0, "bp": 0})
    run(2)
    w.marks["something on the clipboard"] = w.t
    w.send({"t": "paste", "x": fixed(-8.5), "y": fixed(16.5), "d": 0})
    w.send({"t": "blueprint", "i": 60, "x": fixed(1.5), "y": fixed(14.5), "d": 0})
    area = {"x1": fixed(-9), "y1": fixed(-8), "x2": fixed(2), "y2": fixed(-7)}
    w.send({"t": "upgrade", "i": 62, **area})
    run(2)
    w.send({"t": "decon", "i": 61, **area})
    w.send({"t": "decon", "i": 0, "u": int(car.unit_number), "p": int(eid("car")), "x1": fixed(-3), "y1": 0, "x2": fixed(-2), "y2": fixed(1)})
    run(3)
    w.send({"t": "decon", "i": 61, "cancel": 1, **area})
    watch(1)
    w.send({"t": "undo", "h": last.get("h", 0)})
    run(4)

    # Trains and robots; what comes and goes with no event.
    w.send({"t": "open", **ref(loco)})
    run(2)
    w.send({"t": "set_stop", "u": int(stop.unit_number), "name": "Copper"})
    w.send({"t": "train_mode", "u": int(loco.unit_number), "auto": 0})
    w.send({"t": "trains_list"})
    w.send({"t": "close"})
    w.send({"t": "mtr"})
    w.send({"t": "mrp", "q": 6})
    for i, b in enumerate(bots):
        b.position = lua.table_from({"x": 8.0 + i, "y": 11.0 + i})
    run(4)
    w.marks["trains and roboports read"] = w.t
    did(st().map_rp is not None, "the roboports were asked for")
    bots[0].destroy()
    lamp.destroy()
    w.spawn("small-lamp", 1.5, 8.5, force="player").status = g.defines.entity_status.working
    raised("on_entity_died", entity=ins[0], force=g.game.forces.player)
    ins[0].destroy()
    w.send({"t": "focus", "x": fixed(20), "y": fixed(4), "r": 64})
    w.send({"t": "walk", "d": 4})
    run(30)

    # The second player leaves; the game is saved and loaded; they are back.
    w.send({"t": "bye"}, J_PORT2)
    run(3, two=False)
    w.marks["after a player left"] = w.t
    ask_map(-1, -1, 1, 1, 4, held=True)
    watch(4)
    w.load()
    run(5, two=False)
    w.send(hello2, J_PORT2)
    run(20)
    w.send({"t": "focus", "x": 0, "y": 0, "r": 64}, J_PORT2)
    w.send({"t": "sub", "c": sub}, J_PORT2)
    ask_map(-1, -1, 1, 1, 4, p=J_PORT2)
    watch(20)

    # What is kept grows old: the map asked again as its records and caches run out.
    for n in (1000, 250, 700, 1300):
        w.marks[f"{n} ticks before the next ask"] = w.t
        skip(n)
        ask_map(-1, -1, 1, 1, 4, held=n != 700)
        ask_map(-2, -2, 1, 1, 8, p=J_PORT2)
        w.send({"t": "lod_sub", "si": 1, "res": 8, "act": "want", "c": [[2, 0], [2, 1], [3, 0]]})
        w.send({"t": "mine", **where})
        watch(14)
        w.send({"t": "mine_stop"})
    run(130)


j_host = JoinWorld(globals())
j_course(j_host)
j_joins = sorted(j_host.marks.values())
for j_part in (j_joins[0::2], j_joins[1::2]):
    j_diff, j_seen, _ = join_compare(globals(), j_course, j_part, J_KNOWN, j_host)
    j_where = [k for k, v in j_host.marks.items() if v in j_part]
    check(j_diff is None, f"a joiner stays in step ({', '.join(j_where)}): {j_diff}")
    for j_name, j_first in j_seen.items():
        print(f"known, left out of the comparison: {j_name}: {j_first[:300]}")
