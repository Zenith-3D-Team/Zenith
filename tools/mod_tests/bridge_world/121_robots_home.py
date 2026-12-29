# Bridge test slice 121_robots_home.py
# Many robots flying home without orders (a big order to take down has come to its end; robots.lua resolve_personal_owner):
# whether their network is a character's own is asked of the network once in a while, not of each robot at each check.
# `cells` lists every roboport of the base's network, so the robots step took more the more robots went home.

fresh_world()

hr_x, hr_y = 220, 220
hr_port = spawn("roboport", hr_x - 1.5, hr_y - 1.5, force="player")
hr_char = spawn("character", hr_x + 10.5, hr_y + 5.5, force="player")
# (A network that counts how often its list of roboports is asked for.)
hr_net, hr_asked = lua.eval("""function(net)
  local n = { cells = 0 }
  return setmetatable({}, { __index = function(_, k)
    if k == "cells" then
      n.cells = n.cells + 1
    end
    return net[k]
  end }), n
end""")(F.make_network(98, lua.table_from([0, 0, 40, 40]), lua.table_from([]),
                      lua.table_from([F.make_cell(hr_port, 25, 55) for _ in range(50)])))
hr_robots = []
for i in range(40):
    e = spawn("construction-robot", hr_x + 8.5 + i % 10, hr_y + 12.5 + i // 10, force="player")
    e.logistic_network, e.orientation, e.robot_order_queue = hr_net, 0.9, lua.table_from([])
    hr_robots.append(e)


def hr_run(ticks):
    """The last thing said of each robot."""
    tick(ticks)
    out = {}
    for m in of_type(take(), "rb"):
        u = m.get("u") or []
        for i in range(0, len(u) - 10, 11):
            out[u[i]] = u[i:i + 11]
    return out


send({"t": "hello", "v": 1, "sid": "hr1", "w": 0, "b": 1, "rb": 1})
send({"t": "focus", "x": hr_x * 256, "y": hr_y * 256, "r": 64})
hr_counts = g.package.loaded["scripts.robots"].counts
hr_checks = int(hr_counts.robot_checks)
hr_said = hr_run(140)
hr_checks = int(hr_counts.robot_checks) - hr_checks
check(all(e.unit_number in hr_said and (hr_said[e.unit_number][10] & 1024) == 0 for e in hr_robots),
      "robots of the base's own network fly home without following anybody")
check(hr_checks > 200 and int(hr_asked.cells) <= 4,
      f"the network's roboports are listed once a second, not for each robot: {int(hr_asked.cells)} times in {hr_checks} checks")

# One that comes to a character's network flies after the character, though that network's own list hasn't got it yet.
hr_cell = F.make_cell(hr_char, 0, 30)
hr_own = F.make_network(99, lua.table_from([0, 0, 1, 1]), lua.table_from([]), lua.table_from([hr_cell]))
hr_char.logistic_cell, hr_char.logistic_network = hr_cell, hr_own
hr_robots[0].logistic_network = hr_own
hr_one = hr_run(80).get(hr_robots[0].unit_number)
check(hr_one is not None and (hr_one[10] & 7) == 4 and (hr_one[10] & 1024) != 0 and hr_one[7] == hr_char.unit_number,
      f"a robot of a character's network flies after the character: {hr_one}")
# And one whose character is gone no longer does.
hr_char.destroy()
hr_one = hr_run(140).get(hr_robots[0].unit_number)
check(hr_one is not None and (hr_one[10] & 1024) == 0, f"its character gone, it follows nobody: {hr_one}")
