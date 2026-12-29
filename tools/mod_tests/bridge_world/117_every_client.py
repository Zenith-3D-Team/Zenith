# Bridge test slice 117_every_client.py
# What a character without a Factorio player does raises no event: the client near by hears it as soon as the one that did
# it, once; the one far away nothing. (The bridge's own counts of the ground are off: they would tell it seconds later.)

fresh_world()
g.package.loaded["scripts.world"].count_interval = 0
g.settings["global"]["f3d-act-as-player"]["value"] = False
g.settings["global"]["f3d-rev-ticks"]["value"] = False  # (a chunk's count up by one each time, not to the tick)
EC_FAR = PORT_B + 1
EC_PORTS = (CLIENT_PORT, PORT_B, EC_FAR)


def ec_alive():
    for port, sid in zip(EC_PORTS, ("s1", "b", "c")):
        send({"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 1}, port=port)


ec_alive()
tick(4)
ec_me = g.storage.f3d.puppet
ec_x, ec_y = math.floor(ec_me.position.x), math.floor(ec_me.position.y)
ec_far = ec_x + 640
g.storage.f3d_extra[PORT_B].puppet.teleport(lua.table_from({"x": ec_x + 0.5, "y": ec_y + 1.5}))
g.storage.f3d_extra[EC_FAR].puppet.teleport(lua.table_from({"x": ec_far + 0.5, "y": ec_y + 0.5}))
for ec_port, ec_at in ((CLIENT_PORT, ec_x), (PORT_B, ec_x), (EC_FAR, ec_far)):
    ec_chunks = [[ec_at // 32 + dx, ec_y // 32 + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
    for ec_cx, ec_cy in ec_chunks:
        F.charted[f"{ec_cx},{ec_cy}"] = True
    send({"t": "sub", "c": ec_chunks}, port=ec_port)
tick(90)


def ec_state(port):
    return g.storage.f3d if port == CLIENT_PORT else g.storage.f3d_extra[port]


def ec_rev(port, x, y):
    """A client's count of changes of the chunk with that place."""
    revs = ec_state(port).revs
    revs = revs[ec_me.surface.index] if revs is not None else None
    return int((revs[f"{int(x // 32)},{int(y // 32)}"] if revs is not None else None) or 0)


def ec_settle():
    ec_alive()
    tick(3)
    take_by_port()


def ec_run(port, cmd, done=None):
    """The command from that port, repeated until done(): what of the world, and the `msg`, each client got by 3 ticks later."""
    got = {p: [] for p in EC_PORTS}

    def gather(n):
        tick(n)
        for p, msgs in take_by_port().items():
            got[p] += [m for m in msgs if m["t"] in ("add", "upd", "del", "tiles", "msg", "aiu")]

    for i in range(60 if done else 1):
        if i % 20 == 0:
            ec_alive()
        send(cmd, port=port)
        if done:
            gather(5)
            if done():
                send({"t": "mine_stop"}, port=port)
                break
    gather(3)
    return got


def ec_recs(got, t, *entities):
    """For each client the records (or `del`s, without their number and tick) of these entities, by unit number."""
    units = {e if isinstance(e, int) else e.unit_number for e in entities}
    return {p: sorted((m["e"] for m in msgs if m["t"] == t and m["e"][0] in units), key=lambda r: r[0]) if t != "del"
            else [{k: v for k, v in m.items() if k not in ("r", "k")} for m in msgs if m["t"] == t and m["u"] in units] for p, msgs in got.items()}


def ec_same(by, n):
    """Both near clients got the same n records, the far one none."""
    return len(by[CLIENT_PORT]) == n and by[CLIENT_PORT] == by[PORT_B] and not by[EC_FAR]


for ec_port, ec_other in ((CLIENT_PORT, PORT_B), (PORT_B, CLIENT_PORT)):
    who = "the first client" if ec_port == CLIENT_PORT else "the second client"
    c = ec_state(ec_port).puppet
    c.insert(lua.table_from({"name": "transport-belt", "count": 5}))
    c.insert(lua.table_from({"name": "fast-transport-belt", "count": 5}))

    # A belt mined.
    belt = spawn("transport-belt", ec_x + 3.5, ec_y + 0.5, force="player")
    unit, x, y = belt.unit_number, belt.position.x, belt.position.y
    ec_settle()
    before = {p: ec_rev(p, x, y) for p in (CLIENT_PORT, PORT_B)}
    got = ec_run(ec_port, {"t": "mine", **target_of(belt)}, lambda: not belt.valid)
    dels = ec_recs(got, "del", unit)
    check([len(dels[p]) for p in EC_PORTS] == [1, 1, 0], f"a belt mined by {who}: each near by hears it once: {dels}")
    check([m.get("by") for m in dels[ec_port]] == [None] and [m.get("by") for m in dels[ec_other]] == ["p"],
          f"and the other as a player's mining (by): {dels}")
    after = {p: ec_rev(p, x, y) - before[p] for p in before}
    check(after == {CLIENT_PORT: 1, PORT_B: 1}, f"its chunk's count goes up once for each: {after}")

    # Ore mined by hand: its amount, each time.
    ore = spawn("iron-ore", ec_x + 1.5, ec_y + 0.5, amount=5)
    at = {"u": 0, "p": target_of(ore)["p"], "x": fixed(ore.position.x), "y": fixed(ore.position.y)}
    ec_settle()
    got = ec_run(ec_port, {"t": "mine", **at}, lambda: ore.amount < 5)
    ups = {p: [m["e"] for m in msgs if m["t"] == "upd" and m["e"][1:4] == [at["p"], at["x"], at["y"]]] for p, msgs in got.items()}
    check(ore.amount < 5 and ec_same(ups, 5 - ore.amount), f"ore mined by {who}: both get its amount: {ups}")
    ore.destroy()

    # An inserter turned.
    ins = spawn("inserter", ec_x + 5.5, ec_y + 0.5, force="player")
    ec_settle()
    ups = ec_recs(ec_run(ec_port, {"t": "rotate", **target_of(ins)}), "upd", ins)
    check(ins.direction == 4 and ec_same(ups, 1) and ups[ec_other][0][4] == 4, f"an inserter turned by {who}: {ups}")

    # A belt laid over itself in another direction, then a faster one over it.
    belt = spawn("transport-belt", ec_x + 3.5, ec_y - 2.5, force="player")
    unit = belt.unit_number
    ec_settle()
    spot = {"x": fixed(belt.position.x), "y": fixed(belt.position.y)}
    ups = ec_recs(ec_run(ec_port, {"t": "build", "item": "transport-belt", "d": 4, **spot}), "upd", unit)
    check(ec_same(ups, 1) and ups[ec_other][0][4] == 4, f"a belt laid over itself by {who}: {ups}")
    got = ec_run(ec_port, {"t": "build", "item": "fast-transport-belt", "d": 4, **spot})
    dels = ec_recs(got, "del", unit)
    adds = {p: [m["e"] for m in msgs if m["t"] == "add" and m["e"][2:4] == [spot["x"], spot["y"]]] for p, msgs in got.items()}
    check(not belt.valid and ec_same(dels, 1) and ec_same(adds, 1), f"a faster belt over it by {who}: the old one goes, the new one comes: {dels} {adds}")

    # Settings pasted.
    src = spawn("assembling-machine-1", ec_x + 4.5, ec_y + 5.5, force="player")
    dst = spawn("assembling-machine-1", ec_x + 8.5, ec_y + 5.5, force="player")
    src.set_recipe("iron-gear-wheel")
    ec_settle()
    at = target_of(src)
    ups = ec_recs(ec_run(ec_port, {"t": "paste_settings", **target_of(dst), "f": [at[k] for k in ("u", "p", "x", "y")]}), "upd", dst)
    check(dst.get_recipe() is not None and ec_same(ups, 1), f"settings pasted by {who}: {ups}")

    # A wire between two poles.
    poles = [spawn("small-electric-pole", ec_x + dx, ec_y + 2.5, force="player") for dx in (4.5, 7.5)]
    ec_settle()
    before = {p: ec_rev(p, poles[0].position.x, poles[0].position.y) for p in (CLIENT_PORT, PORT_B)}
    ends = [{**target_of(p), "mx": fixed(p.position.x), "my": fixed(p.position.y)} for p in poles]
    ups = ec_recs(ec_run(ec_port, {"t": "wire", "k": "w", "a": ends[0], "b": ends[1]}), "upd", *poles)
    check(ec_same(ups, 2), f"a wire drawn by {who}: {ups}")
    after = {p: ec_rev(p, poles[0].position.x, poles[0].position.y) - before[p] for p in before}
    check(all(n > 0 for n in after.values()), f"and a copy of the chunk either client kept is out of date: {after}")

    # A ghost a building takes the place of.
    ghost = spawn("entity-ghost", ec_x - 3.5, ec_y + 0.5, force="player", inner_name="transport-belt")
    unit = ghost.unit_number
    ec_settle()
    got = ec_run(ec_port, {"t": "build", "item": "transport-belt", "d": 0, "x": fixed(ec_x - 3.5), "y": fixed(ec_y + 0.5)})
    dels = ec_recs(got, "del", unit)
    check(not ghost.valid and ec_same(dels, 1), f"a ghost built by {who}: it goes for both: {dels}")

    # A tile and a tile's ghost mined; a ghost taken away on the map; an inserter flipped.
    ec_me.surface.set_tiles(lua.table_from([{"name": "stone-path", "position": {"x": ec_x - 3, "y": ec_y + 3}}], recursive=True), True, False, True, False)
    tile_ghost = spawn("tile-ghost", ec_x - 1.5, ec_y + 3.5, force="player", inner_name="stone-path")
    map_ghost = spawn("entity-ghost", ec_x - 5.5, ec_y + 0.5, force="player", inner_name="wooden-chest")
    units = [tile_ghost.unit_number, map_ghost.unit_number]
    ec_settle()
    got = ec_run(ec_port, {"t": "tile_mine", "x": fixed(ec_x - 2.5), "y": fixed(ec_y + 3.5), "n": 1})
    tiles = {p: [m["l"][:2] for m in msgs if m["t"] == "tiles"] for p, msgs in got.items()}
    check(tiles == {CLIENT_PORT: [[ec_x - 3, ec_y + 3]], PORT_B: [[ec_x - 3, ec_y + 3]], EC_FAR: []}, f"a tile mined by {who}: {tiles}")
    dels = ec_recs(ec_run(ec_port, {"t": "tile_mine", "x": fixed(ec_x - 1.5), "y": fixed(ec_y + 3.5), "n": 1}), "del", units[0])
    check(ec_same(dels, 1), f"a tile's ghost taken away by {who}: {dels}")
    dels = ec_recs(ec_run(ec_port, {"t": "unghost", "q": 1, "x": fixed(ec_x - 5.5), "y": fixed(ec_y + 0.5)}), "del", units[1])
    check(ec_same(dels, 1), f"a ghost taken away on the map by {who}: {dels}")
    ups = ec_recs(ec_run(ec_port, {"t": "flip", **target_of(ins), "v": 0}), "upd", ins)
    check(ins.direction == 12 and ec_same(ups, 1), f"an inserter flipped by {who}: {ups}")

    # A refusal is the acting client's own.
    away = spawn("inserter", ec_x + 25.5, ec_y + 0.5, force="player")
    ec_settle()
    got = ec_run(ec_port, {"t": "rotate", **target_of(away)})
    said = {p: [m["text"] for m in msgs if m["t"] == "msg"] for p, msgs in got.items()}
    check(said == {ec_port: ["Out of reach"], ec_other: [], EC_FAR: []} and away.direction == 0, f"refused to {who} alone: {said}")
    away.destroy()

    for e in (ins, src, dst, *poles):
        e.destroy()
    for e in list(ec_me.surface.find_entities_filtered(lua.table_from({"type": "transport-belt"})).values()):
        e.destroy()
    ec_settle()

# The far client hears its own.
ins = spawn("inserter", ec_far + 3.5, ec_y + 0.5, force="player")
ec_settle()
ups = ec_recs(ec_run(EC_FAR, {"t": "rotate", **target_of(ins)}), "upd", ins)
check([len(ups[p]) for p in EC_PORTS] == [0, 0, 1], f"an inserter turned far away: only the client there: {ups}")
ins.destroy()

# With a Factorio player to act as, Factorio's event tells the others: still once for each.
g.settings["global"]["f3d-act-as-player"]["value"] = True
F.make_player(ec_me)
F.player_events = lua.table_from([])
ins = spawn("inserter", ec_x + 5.5, ec_y + 0.5, force="player")
ec_settle()
ups = ec_recs(ec_run(CLIENT_PORT, {"t": "rotate", **target_of(ins)}), "upd", ins)
check("on_player_rotated_entity" in list(F.player_events.values()) and ec_same(ups, 1), f"turned as a Factorio player: both once: {ups}")
src = spawn("assembling-machine-1", ec_x + 4.5, ec_y + 5.5, force="player")
dst = spawn("assembling-machine-1", ec_x + 8.5, ec_y + 5.5, force="player")
src.set_recipe("iron-gear-wheel")
ec_settle()
at = target_of(src)
got = ec_run(CLIENT_PORT, {"t": "paste_settings", **target_of(dst), "f": [at[k] for k in ("u", "p", "x", "y")]})
ups = ec_recs(got, "upd", dst)
icons = [r for m in got[PORT_B] if m["t"] == "aiu" for r in m["l"] if r[0] == dst.unit_number]
check(len(ups[CLIENT_PORT]) == 1 and not ups[PORT_B] and len(icons) == 1, f"pasted as a Factorio player: the event gives the other its icon, no second record: {ups} {icons}")
for e in (ins, src, dst):
    e.destroy()
tick(2)
take_by_port()
