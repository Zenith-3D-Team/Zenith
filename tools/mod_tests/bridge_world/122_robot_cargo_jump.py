# Bridge test slice 122_robot_cargo_jump.py
# Carried items across a focus jump (robots.lua): the client keeps the last `rc` list, so when the place
# jumped to has no robot carrying anything, an empty list must still be sent.

fresh_world()

cj_x, cj_y = 220, 220
cj_bot = spawn("logistic-robot", cj_x + 2.5, cj_y + 2.5, force="player")
cj_bot.robot_order_queue = lua.table_from([])
cj_bot.get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
    lua.table_from({"name": "iron-plate", "count": 1}))

send({"t": "hello", "v": 1, "sid": "cj1", "w": 0, "b": 1, "rb": 1, "rci": 1})
send({"t": "focus", "x": cj_x * 256, "y": cj_y * 256, "r": 64})
tick(40)
cj_rc = of_type(take(), "rc")
check(any(cj_bot.unit_number in (m.get("l") or []) for m in cj_rc), f"rb: the carried item is sent: {cj_rc}")

send({"t": "focus", "x": (cj_x + 2000) * 256, "y": cj_y * 256, "r": 64})
tick(40)
cj_rc = of_type(take(), "rc")
check(bool(cj_rc) and cj_rc[-1].get("l") == [], f"rb: a jump to a place with nothing carried clears the list: {cj_rc}")
