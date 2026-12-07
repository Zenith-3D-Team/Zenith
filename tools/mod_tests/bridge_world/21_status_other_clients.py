# --- /f3d-status: each other client's own load (tools/bench/bridge_load.py reads it) ------------------
# Its last seen, chunks subscribed, queued, messages waiting and rate level, as the first client's line
# has them, read with its state served and nothing changed.


def test_status_other_clients():
    port_x = CLIENT_PORT + 7
    was_mp = F.multiplayer
    F.multiplayer = True
    g.storage.f3d_extra = lua.table()  # (none left from the slices before: the new port is a new client)
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
    send({"t": "hello", "v": 1, "sid": "status-x", "w": 0}, port=port_x)
    tick(3)
    send({"t": "sub", "c": [[0, 0], [1, 0], [0, 1]]}, port=port_x)
    send({"t": "rate", "l": 2}, port=port_x)
    tick(2)
    take_by_port()
    first_subs = len(g.storage.f3d.subs)
    F.printed = lua.table()
    F.command(lua.table_from({"name": "f3d-status"}))
    lines = [str(p) for p in F.printed.values()]
    other = [p for p in lines if f"another client on port {port_x}" in p]
    check(other and "3 chunks subscribed" in other[0] and "messages waiting" in other[0] and "rate level 2" in other[0]
          and "last seen" in other[0],
          f"/f3d-status gives another client's subscriptions, queue, backlog and rate level: {other}")
    check(g.storage.f3d.client.port == CLIENT_PORT and len(g.storage.f3d.subs) == first_subs,
          "reading another client's load leaves the first client's state served and unchanged")
    send({"t": "bye"}, port=port_x)
    tick(2)
    take_by_port()
    F.multiplayer = was_mp


test_status_other_clients()
