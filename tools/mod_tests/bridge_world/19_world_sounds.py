# Bridge test slice 19_world_sounds.py (v032-snd-w3): who mined an entity goes on its `del` (`by`): "r" a robot
# (on_robot_mined_entity), "p" a player (on_player_mined_entity), none for anything else (a script's destroy).
send({"t": "focus", "x": 0, "y": 0, "r": 48})
send({"t": "sub", "c": [[0, 0]]})
tick(40)
take()
ws_chests = [spawn("wooden-chest", 28.5 + i, 26.5, force="player") for i in range(3)]
for c in ws_chests:
    F["raise"]("script_raised_built", lua.table_from({"entity": c}))
tick(2)
take()


def ws_del(event, entity):
    u = entity.unit_number
    F["raise"](event, lua.table_from({"entity": entity}))
    entity.destroy()
    tick(1)
    return [m for m in of_type(take(), "del") if m.get("u") == u]


got_r = ws_del("on_robot_mined_entity", ws_chests[0])
got_p = ws_del("on_player_mined_entity", ws_chests[1])
got_s = ws_del("script_raised_destroy", ws_chests[2])
check(len(got_r) == 1 and got_r[0].get("by") == "r", f"v032-snd-w3: a robot's mining: del by r: {got_r}")
check(len(got_p) == 1 and got_p[0].get("by") == "p", f"v032-snd-w3: a player's mining: del by p: {got_p}")
check(len(got_s) == 1 and "by" not in got_s[0], f"v032-snd-w3: a script's destroy: del without by: {got_s}")
