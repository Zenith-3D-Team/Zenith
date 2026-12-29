# Bridge test slice 123_robot_hidden_speed.py
# A robot that goes out of sight in the tick worker robot speed changes (robots.lua): the client has it, so it
# must still be told it is gone.

fresh_world()

rh_x, rh_y = 220, 220
rh_bot = spawn("logistic-robot", rh_x + 2.5, rh_y + 2.5, force="player")
rh_bot.robot_order_queue = lua.table_from([])
set_perf(robot_opt=False)  # the speed is read every tick
send({"t": "hello", "v": 1, "sid": "rh1", "w": 0, "b": 1, "rb": 1})
send({"t": "focus", "x": rh_x * 256, "y": rh_y * 256, "r": 64})
tick(20)
take()
rh_teams = g.package.loaded["scripts.map_teams"]
rh_old = rh_teams.filter
rh_teams.filter = lua.eval("function(u) return function() return function(e) return e.unit_number == u end end end")(rh_bot.unit_number)
g.game.forces["player"].worker_robots_speed_modifier = 0.5
tick(3)
rh_gone = [u for m in of_type(take(), "rb") for u in (m.get("g") or [])]
check(rh_bot.unit_number in rh_gone, f"rb: hidden as the speed changes, the robot is told gone: {rh_gone}")
rh_teams.filter = rh_old
g.game.forces["player"].worker_robots_speed_modifier = 0
set_perf(robot_opt=True)
