# Bridge test slice 122_old_client_note.py
# A Zenith of 0.3.3 (no `clp` in its hello) is told once which of the two to update; `/f3d-perf old_client_note off`.

fresh_world()


def oc_hello(sid, **extra):
    F.prints = lua.table()
    take()
    send({"t": "hello", "v": 1, "sid": sid, "w": 0, "z": 1, "b": 1, "bs": 1, "mg": 1, "dq": 1, "lv": 1, "sxp": 1, **extra})
    tick(10)
    told = [m["text"] for m in of_type(take(), "msg") if "update Zenith" in m.get("text", "")]
    return told


oc_first = oc_hello("oc1")
check(len(oc_first) == 1, f"old client: a 0.3.3 hello is told to update Zenith: {oc_first}")
check(not oc_hello("oc2"), "old client: told once, not at its next launch")
g.storage.f3d_old_told = None
check(not oc_hello("oc3", clp=1), "old client: a 0.3.4 hello is told nothing")
g.storage.f3d_perf = lua.table_from({"old_client_note": False})
check(not oc_hello("oc4"), "old client: switched off, nothing")
g.storage.f3d_perf = None
