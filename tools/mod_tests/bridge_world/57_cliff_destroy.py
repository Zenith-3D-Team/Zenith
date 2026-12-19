# --- Q6 cliff_destroy (/f3d-perf, on by default): on_player_used_capsule & on_pre_robot_exploded_cliff ----
# Hybrid/MP players throwing cliff-explosives raise on_player_used_capsule; construction robots
# exploding cliffs raise on_pre_robot_exploded_cliff. With cliff_destroy on, both send `del`
# immediately and refresh surviving neighbours' cliff_orientation on the next tick.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
cd_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
cd_perf = lua.eval('package.loaded["scripts.perf"]')
check(cd_perf.OPTIONS.cliff_destroy is True, "cliff_destroy defaults to on")

send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[0, 0]]})
tick(4)
take()

# 1. on_player_used_capsule with cliff-explosives watches nearby cliffs, sends `del` on destroy,
# and refreshes surviving neighbours' cliff_orientation (`upd`) on the next tick.
g.storage.f3d_perf = None
F.create_player(2, "hybrid_tester", 10, 10)
c1 = spawn("cliff", 12.0, 12.5, cliff_orientation="west-to-east")
c2 = spawn("cliff", 16.0, 12.5, cliff_orientation="west-to-east")
tick(2)
take()

F["raise"]("on_player_used_capsule", lua.table_from({
    "player_index": 2,
    "item": g.prototypes.item["cliff-explosives"],
    "position": {"x": 12.0, "y": 12.5},
}))
wc_count = sum(1 for _ in (g.storage.f3d.watched_cliffs or {}).values())
check(wc_count >= 2, f"on_player_used_capsule(cliff-explosives) watches nearby cliffs: {wc_count}")

# Simulate c1 destroyed and c2 re-orienting to end piece on next tick.
c1_reg, _, _ = g.script.register_on_object_destroyed(c1)
c1.destroy()
F.entity_data(c2).cliff_orientation = "west-to-none"
F["raise"]("on_object_destroyed", lua.table_from({"registration_number": c1_reg}))
tick(1)
msgs = take()
dels = [m for m in of_type(msgs, "del") if m.get("p") == cd_eid["cliff"]]
check(len(dels) == 1 and dels[0]["x"] == fixed(12.0) and dels[0]["y"] == fixed(12.5),
      f"on_player_used_capsule watched cliff sends del immediately on destroy: {dels}")
upds = [m for m in of_type(msgs, "upd") if m.get("e") and m["e"][1] == cd_eid["cliff"]]
check(len(upds) == 1 and upds[0]["e"][5].get("co") == "west-to-none",
      f"surviving neighbour cliff sends upd with new cliff_orientation on next tick: {upds}")

# 2. Non-destroy-cliffs capsule (grenade) does NOT watch cliffs.
g.storage.f3d.watched_cliffs = None
F["raise"]("on_player_used_capsule", lua.table_from({
    "player_index": 2,
    "item": g.prototypes.item["grenade"],
    "position": {"x": 16.0, "y": 12.5},
}))
check(not g.storage.f3d.watched_cliffs, "on_player_used_capsule(grenade) does not watch cliffs")

# 3. on_pre_robot_exploded_cliff sends del immediately with by="r" and refreshes neighbours next tick.
c3 = spawn("cliff", 20.0, 12.5, cliff_orientation="west-to-east")
tick(2)
take()
F["raise"]("on_pre_robot_exploded_cliff", lua.table_from({"cliff": c3}))
c3.destroy()
F.entity_data(c2).cliff_orientation = "none-to-east"
tick(1)
msgs = take()
rdels = [m for m in of_type(msgs, "del") if m.get("p") == cd_eid["cliff"]]
check(len(rdels) == 1 and rdels[0].get("by") == "r" and rdels[0]["x"] == fixed(20.0),
      f"on_pre_robot_exploded_cliff sends immediate del with by=r: {rdels}")
rupds = [m for m in of_type(msgs, "upd") if m.get("e") and m["e"][1] == cd_eid["cliff"]]
check(len(rupds) == 1 and rupds[0]["e"][5].get("co") == "none-to-east",
      f"on_pre_robot_exploded_cliff refreshes surviving neighbour next tick: {rupds}")

# 4. /f3d-perf cliff_destroy off disables both hooks.
g.storage.f3d_perf = lua.table_from({"cliff_destroy": False})
g.storage.f3d.watched_cliffs = None
F["raise"]("on_player_used_capsule", lua.table_from({
    "player_index": 2,
    "item": g.prototypes.item["cliff-explosives"],
    "position": {"x": 16.0, "y": 12.5},
}))
check(not g.storage.f3d.watched_cliffs, "cliff_destroy=off: on_player_used_capsule does not watch cliffs")
F["raise"]("on_pre_robot_exploded_cliff", lua.table_from({"cliff": c2}))
tick(1)
msgs = take()
check(not any(m.get("p") == cd_eid["cliff"] for m in of_type(msgs, "del")),
      f"cliff_destroy=off: on_pre_robot_exploded_cliff does not send immediate del: {msgs}")
c2.destroy()
g.storage.f3d_perf = None
