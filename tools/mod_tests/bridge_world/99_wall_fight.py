# Bridge test slice 99_wall_fight.py
# A wall under attack, what a hit and a scan may cost without changing what the client is told: the repair-pack alert's
# scan asks for no building's networks while every network has a pack (it took 60 ms in one tick at 500 hurt walls),
# a second hit in a tick keeps the first one's record, a hit reads its target's place once and an enemy's place not
# for the turrets, and an explosion already reported isn't read again.

fresh_world()
send({"t": "hello", "v": 1, "sid": "wf", "w": 1})
tick(3)
send({"t": "focus", "x": 0, "y": 0, "r": 48})
tick(3)
take()
wf_prop = lua.eval("""function(e, key)  -- counts the reads of one of the fake's fields
  local d = F.datas[e]
  local real, n = d[key], { 0 }
  d[key] = nil
  setmetatable(d, { __index = function(_, k) if k == key then n[1] = n[1] + 1 return real end end })
  return n
end""")


def wf_raise(e, by=None):
    ev = {"entity": e, "final_damage_amount": 5}
    if by is not None:
        ev.update({"cause": by, "source": by, "force": g.game.forces.enemy})
    F["raise"]("on_entity_damaged", lua.table_from(ev))


wall = spawn("stone-wall", 4.5, 4.5, force="player")
biter = spawn("small-biter", 6.5, 4.5, force="enemy")
wall.health = 40
wf_wall = wf_prop(wall, "position")
wf_biter = wf_prop(biter, "position")
wf_raise(wall, biter)
wf_first = lua.eval("function(u) return storage.f3d.al.attack[u] end")(wall.unit_number)
wf_entry = wf_first.e
wf_w, wf_b = wf_wall[1], wf_biter[1]
wf_raise(wall, biter)
check(lua.eval("rawequal")(wf_first.e, wf_entry), "a second hit in the tick keeps the first one's alert record")
check(wf_wall[1] - wf_w == 1, f"a hit reads its target's place once ({wf_wall[1] - wf_w})")
check(wf_biter[1] - wf_b <= 1, f"an enemy's place isn't read for the turrets ({wf_biter[1] - wf_b})")
tick(1)
wf_raise(wall, biter)
check(not lua.eval("rawequal")(wf_first.e, wf_entry) and wf_first.t == g.game.tick, "the next tick's hit renews it")

# The repair-pack scan: a network over the wall, with a pack and then without.
wf_surface = g.game.surfaces[1]
wf_finds = lua.eval("""function(s)
  local real, n = s.find_logistic_networks_by_construction_area, { 0 }
  s.find_logistic_networks_by_construction_area = function(...) n[1] = n[1] + 1 return real(...) end
  return n
end""")(wf_surface)
port = spawn("roboport", 0.0, 0.0, force="player")


def wf_nets(contents):
    cell = F.make_cell(port, 25, 55)
    net = F.make_network(3, lua.table_from([0, 0, 0, 0]), lua.table_from([lua.table_from(c) for c in contents]),
                         lua.table_from([cell]))
    F.lnets = lua.table_from({"nauvis": lua.table_from([net])})


def wf_alerts():
    got = None
    for i in range(12):
        send({"t": "hello", "v": 1, "sid": "wf", "w": 1})
        for _ in range(20):
            tick(1)
            for m in of_type(take(), "al"):
                got = m
    return got


wf_nets([["repair-pack", 10]])
wf_with = wf_alerts()
check(wf_finds[1] == 0, f"with a pack in every network the scan asks for no building's networks ({wf_finds[1]})")
wf_nets([["iron-plate", 10]])
wf_without = wf_alerts()
wf_kind = {a[0]: a for a in wf_without["l"]} if wf_without else {}
check(wf_finds[1] > 0 and "no_repair" in wf_kind, f"a network without one: the alert as before ({list(wf_kind)})")
F.lnets = lua.table()

# A network without packs and 500 hurt walls: at most 10 are asked a tick, and the alert comes within a second of the
# pass starting with all of them; a wall repaired meanwhile is not in the next one.
wf_walls = []
for i in range(499):
    w = spawn("stone-wall", -20.5 + (i % 40), 6.5 + i // 40, force="player")
    w.health = 40
    wf_raise(w, biter)
    wf_walls.append(w)
wf_hurt = lua.eval("function() return table_size(storage.f3d.al.hurt) end")()
wf_nets([["iron-plate", 10]])
wf_lists = lua.eval("""(function()  -- counts the reads of the network's list of cells
  local n, mt = { 0 }, getmetatable(F.lnets.nauvis[1])
  local real = mt.__index
  mt.__index = function(t, k)
    if k == "cells" then n[1] = n[1] + 1 end
    if type(real) == "function" then return real(t, k) end
    return real[k]
  end
  return n
end)()""")
wf_most, wf_total, wf_first_at, wf_shown_at, wf_got = 0, 0, None, None, None
for i in range(480):
    if i % 20 == 0:
        send({"t": "hello", "v": 1, "sid": "wf", "w": 1})
    before = wf_finds[1]
    tick(1)
    asked = wf_finds[1] - before
    wf_most, wf_total = max(wf_most, asked), wf_total + asked
    if asked and wf_first_at is None:
        wf_first_at = i
    for m in of_type(take(), "al"):
        n = {a[0]: a for a in m["l"]}.get("no_repair")
        if n and n[1] >= 500 and wf_shown_at is None:
            wf_shown_at, wf_got = i, n[1]
check(wf_hurt == 500 and 0 < wf_most <= 10, f"at most 10 buildings' networks asked a tick ({wf_most} of {wf_hurt} hurt)")
check(wf_shown_at is not None and wf_shown_at - wf_first_at <= 120,
      f"all 500 in the alert within the pass and a send ({wf_got}, asked from {wf_first_at}, shown {wf_shown_at})")
wf_listed = wf_lists[1]
check(wf_listed <= wf_total + 8,  # (the fake's own search reads each network's cells once)
      f"a building's ask reads one cell, not the network's list of them ({wf_listed} list reads in {wf_total} asks)")
wf_current = lua.eval("""function()
  for _, a in ipairs(package.loaded["scripts.alerts"].current().l) do
    if a[1] == "no_repair" then return a[2] end
  end
  return 0
end""")
check(wf_current() == 500, f"the pass at once (current) has all of them ({wf_current()})")
for w in wf_walls[:100]:
    w.health = 100
check(wf_current() == 400, f"repaired walls leave it ({wf_current()})")
for w in wf_walls:
    w.destroy()
F.lnets = lua.table()

# An explosion is reported once; while it lasts its place isn't asked for again.
boom = spawn("grenade-explosion", -3.0, 2.0)
wf_boom = wf_prop(boom, "position")
send({"t": "focus", "x": 0, "y": 0, "r": 48})
send({"t": "hello", "v": 1, "sid": "wf", "w": 1})
tick(70)  # (quiet, the scan looks once a second: event_gate)
wf_sent = [m["x"] for m in of_type(take(), "pj") if m["x"]]
wf_read = wf_boom[1]
F.finds = lua.table()
tick(6)
wf_scans = F.finds["projectile,artillery-projectile,stream,beam,explosion"] or 0  # (the fake's search reads it too)
check(wf_sent == [["grenade-explosion", -768, 512]] and wf_scans > 0 and wf_boom[1] - wf_read <= wf_scans,
      f"a reported explosion's place isn't read again ({wf_sent}, {wf_boom[1] - wf_read} reads in {wf_scans} scans)")
boom.destroy()
F.finds = None
