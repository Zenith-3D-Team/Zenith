# Bridge test slice 123_capsules_two_players.py
# Capsules' cooldown (capsules.lua): each player has their own, one for every kind of capsule, as in the game. A new
# character starts afresh, and so does a player who comes back.

fresh_world()
lua.execute("""prototypes.item["poison-capsule"] = { name = "poison-capsule", capsule_action = prototypes.item.grenade.capsule_action }""")


def cp_alive():
    send({"t": "hello", "v": 1, "sid": "a", "w": 1})
    send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)


def cp_puppet(port):
    return (g.storage.f3d if port == CLIENT_PORT else g.storage.f3d_extra[port]).puppet


def cp_throw(port, item="grenade", times=1):
    """How many of `times` throws in this tick were used."""
    before, c = len(F.capsules), cp_puppet(port)
    for _ in range(times):
        send({"t": "throw", "item": item, "x": fixed(c.position.x + 5), "y": fixed(c.position.y)}, port=port)
    return len(F.capsules) - before


def cp_give(port):
    for item in ("grenade", "poison-capsule"):
        cp_puppet(port).insert(lua.table_from({"name": item, "count": 50}))


cp_alive()
tick(4)
check(cp_puppet(CLIENT_PORT).unit_number != cp_puppet(PORT_B).unit_number, "two players, two characters")
for cp_port in (CLIENT_PORT, PORT_B):
    cp_give(cp_port)
g.storage.f3d["capsule_last"] = None  # (a save from before)
got = [cp_throw(CLIENT_PORT), cp_throw(PORT_B)]
check(got == [1, 1], f"both throw in one tick, both count: {got}")
tick(40)
got = [cp_throw(CLIENT_PORT, times=10), cp_throw(PORT_B, times=10), cp_throw(CLIENT_PORT, "poison-capsule")]
check(got == [1, 1, 0], f"ten of each in one tick, one of each counts, and no other kind after it: {got}")
tick(12)
got = [cp_throw(CLIENT_PORT), cp_throw(PORT_B)]
check(got == [0, 0], f"12 ticks on: none: {got}")
tick(18)
cp_alive()
got = [cp_throw(PORT_B, "poison-capsule"), cp_throw(CLIENT_PORT, "poison-capsule")]
check(got == [1, 1], f"30 ticks on, another kind: both: {got}")
# Another character of the same player: the old one's cooldown isn't its own.
cp_old = g.storage.f3d.capsule_last
check(cp_old.unit == cp_puppet(CLIENT_PORT).unit_number and g.storage.f3d_extra[PORT_B].capsule_last.unit == cp_puppet(PORT_B).unit_number,
      "each player's own, with their state")
cp_old.unit = cp_old.unit + 100000
got = [cp_throw(CLIENT_PORT), cp_throw(PORT_B)]
check(got == [1, 0], f"a new character throws at once, the other player still waits: {got}")
# A player who leaves takes it along.
for cp_i in range(12):
    send({"t": "hello", "v": 1, "sid": "a", "w": 1})
    tick(120)
check(g.storage.f3d_extra is None or g.storage.f3d_extra[PORT_B] is None or g.storage.f3d_extra[PORT_B].client is None,
      "the second player is gone")
