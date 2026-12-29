# Bridge test slice 92_save_name.py
# The welcome's two names for a save. `wid`: pins, building models and look-only turns are kept under it, so it stays
# when the bridge's version changes, and every client gets the same. `sid`: this client's copies of chunks and the far
# view, checked against counts that start over with a new version or a client dropped and back, so it changes with them.

fresh_world()


def hello(sid, port=CLIENT_PORT, w=0):
    """The welcome a client's hello gets."""
    send({"t": "hello", "v": 1, "sid": sid, "w": w}, port=port)
    tick(4)
    got = of_type(take_by_port().get(port, []), "welcome")
    check(len(got) == 1, f"save name: {sid} gets one welcome: {len(got)}")
    return got[0] if got else {}


def update(old, new):
    F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": old, "new_version": new}}}, recursive=True))
    tick(5)
    take_by_port()


# 1. A save as 0.3.0 to 0.3.3 leave it: a name for each client in its state, none for the save.
hello("first")
hello("second", PORT_B)
g.storage.f3d.save_id = "777-1200"
g.storage.f3d_extra[PORT_B].save_id = "777-5000"
g.storage.f3d_save_name = None
update("0.3.3", "0.3.4")
check(g.storage.f3d.save_id is None, "save name: the update drops the client's own name, as every other thing of its connection")
a = hello("first")
check(a.get("wid") == "777-1200", f"save name: the first start after the update still has the old name, so pins are found: {a.get('wid')}")
check(a.get("sid") not in (None, "777-1200"), f"save name: copies of chunks from before the update aren't trusted: {a.get('sid')}")

# 2. The next updates.
update("0.3.4", "0.3.5")
b = hello("first")
check(b.get("wid") == "777-1200" and b.get("sid") != a.get("sid"), f"save name: nor does a later update change it: {b.get('wid')}")

# 3. Another client: the same name, also when it comes back after it was dropped, its copies under a new one.
seen = []
for _ in range(2):
    m = hello("second", PORT_B)
    seen.append((m.get("wid"), m.get("sid")))
    send({"t": "bye"}, port=PORT_B)
    tick(3)
    take_by_port()
check([w for w, _ in seen] == ["777-1200"] * 2 and seen[0][1] != seen[1][1],
      f"save name: a second player who comes back finds the same name: {seen}")

# 4. A resync by the same client, and a mod update that isn't the bridge's, change neither.
F.on_config(lua.table_from({"mod_changes": {"another-mod": {"old_version": "1.0.0", "new_version": "1.1.0"}}}, recursive=True))
c = hello("first again")
check((c.get("wid"), c.get("sid")) == ("777-1200", b.get("sid")), f"save name: both stay without an update of the bridge: {c.get('wid')} {c.get('sid')}")

# 5. A new world has a name of its own, from its first client.
fresh_world()
tick(50)
d = hello("first")
check(d.get("wid") and d["wid"] == d.get("sid") != "777-1200", f"save name: a new world's name is its first client's: {d.get('wid')} {d.get('sid')}")
