# Bridge test slice 99_mod_alerts.py
# --- Mods' custom alerts (mod_alerts.lua): `al`'s `custom` for a real player and a client that says `calerts` -------

fresh_world()
send({"t": "hello", "v": 1, "sid": "ca", "w": 1, "calerts": 1})
tick(6)
take()
ca_chest = spawn("wooden-chest", 4.5, 4.5, force="player")


def ca_custom():
    return [r for m in of_type(take(), "al") for r in m["l"] or [] if r[0] == "custom"]


def ca_raise():
    F.custom_alerts = lua.table_from({1: lua.table_from({g.defines.alert_type.custom: lua.table_from([lua.table_from({
        "target": ca_chest, "tick": g.game.tick, "icon": lua.table_from({"type": "item", "name": "coal"}),
        "message": lua.table_from(["mod.low", 3])}, recursive=False)])})})


ca_raise()
tick(120)
check(not ca_custom(), "none without a real player")
F.make_player(g.storage.f3d.puppet)
ca_raise()
tick(120)
ca_got = ca_custom()
check(ca_got[-1:] == [["custom", 1, [[fixed(4.5), fixed(4.5), 1, "wooden-chest", ca_chest.unit_number, ["mod.low", 3],
                                      ["item", "coal"], 1]]]], f"a mod's alert in `al` with its icon and message: {ca_got[-1:]}")
send({"t": "hello", "v": 1, "sid": "ca", "w": 1})
tick(120)
check(not ca_custom(), "none for a client that doesn't say `calerts`")

# A second client on a server plays a character of its own, which no player has: none for it (puppet.alert_player), and
# the first client's player is still read at most once a tick.
fresh_world()
ca_port = CLIENT_PORT + 1
ca_chest = spawn("wooden-chest", 4.5, 4.5, force="player")
send({"t": "hello", "v": 1, "sid": "ca-a", "w": 1, "calerts": 1})
send({"t": "hello", "v": 1, "sid": "ca-b", "w": 1, "calerts": 1}, ca_port)
tick(6)
ca_player = F.make_player(g.storage.f3d.puppet)
g.storage.f3d.owner_checked, g.storage.f3d.owner_index = True, ca_player.index
ca_raise()
F.take_sent()
F.custom_alert_reads, ca_most = 0, 0
for _ in range(60):
    ca_before = F.custom_alert_reads
    tick(1)
    ca_most = max(ca_most, F.custom_alert_reads - ca_before)
ca_by = take_by_port()
for ca_at, ca_want in ((CLIENT_PORT, True), (ca_port, False)):
    ca_got = [r for m in ca_by.get(ca_at, []) if m["t"] == "al" for r in m["l"] or [] if r[0] == "custom"]
    check(bool(ca_got) == ca_want, f"the player's client gets the mod alert, the other none (port {ca_at}): {ca_got[-1:]}")
check(ca_most == 1, f"at most one read of a player a tick: {ca_most}")
F.custom_alerts = None
fresh_world()
