# QOL batch 2, the tooltip items. Factorio's "Show missing logistic network icon": the alerts' pass lists a
# logistic chest whose status is out_of_logistic_network as `no_network` (net_icons off: not read, none).
# E4: the hover panel's answer (`hinfo`) for a ghost has its pending deliveries (`rq`, item_requests: the
# modules asked for with it) and what construction robots are bringing (`ow`, their robot_order_queue: a
# construct order for it, the item that builds it); a building's item request proxy its pending deliveries
# and pickups (`pu`, its removal_plan) and the modules a robot is delivering (a deliver_items order); ghost_info
# off: none of them.
qa = g.package.loaded["scripts.alerts"]
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(2)
take()


def kinds_now():
    qa.reset()
    return {kind: [r[4] for r in shown] for kind, _, shown in to_py(qa.current())["l"]}


q_lone = spawn("requester-chest", 30.5, -30.5, force="player")
q_lone.status = g.defines.entity_status.out_of_logistic_network
q_inside = spawn("storage-chest", 32.5, -30.5, force="player")
q_inside.status = g.defines.entity_status.working
k = kinds_now()
check(q_lone.unit_number in k.get("no_network", []) and q_inside.unit_number not in k.get("no_network", []),
      f"a logistic chest out of every logistic network is `no_network` (Factorio's no-network icon), one in one isn't: {k}")
g.storage.f3d_perf = lua.table_from({"net_icons": False})
k = kinds_now()
check("no_network" not in k, f"net_icons off: none, as before: {k}")
g.storage.f3d_perf = None
for e in (q_lone, q_inside):
    e.destroy()
qa.reset()

# E4: a ghost of an assembler with two speed modules asked for, a construction robot on its way to build it.
q_ghost = spawn("entity-ghost", 40.5, 40.5, force="player", inner_name="assembling-machine-1",
                item_requests=[{"name": "speed-module", "count": 2, "quality": "normal"}])
q_net = F.make_network(9, lua.table_from([0, 0, 1, 3]), lua.table())
q_bot = spawn("construction-robot", 38.0, 38.0, force="player")
q_bot.robot_order_queue = lua.table_from([
    {"type": g.defines.robot_order_type.pickup, "target": q_ghost, "target_count": 1},
    {"type": g.defines.robot_order_type.construct, "target": q_ghost}], recursive=True)
q_net.construction_robots[1] = q_bot
F.construction_networks = lua.table_from([q_net])


def hover(e, q):
    send({"t": "hinfo", "q": q, "u": e.unit_number or 0, "p": eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y)})
    tick(4)
    return {m["q"]: m for m in of_type(take(), "hinfo")}.get(q, {})


h = hover(q_ghost, 81)
check(h.get("rq") == [["speed-module", 2]] and h.get("ow") == [["assembling-machine-1", 1]] and "pu" not in h,
      f"E4: a ghost's hinfo: its module requests pending and the robot bringing what builds it: {h}")

# A built assembler with an item request proxy: two speed modules to go in (one on a robot now), one to come out.
q_asm = spawn("assembling-machine-1", 50.5, 40.5, force="player")
q_proxy = spawn("item-request-proxy", 50.5, 40.5, force="player", target=q_asm,
                modules=[{"id": {"name": "speed-module", "quality": "normal"},
                          "items": {"in_inventory": [{"inventory": 4, "stack": 0, "count": 1},
                                                     {"inventory": 4, "stack": 1, "count": 1}]}}],
                removal_plan=[{"id": {"name": "productivity-module", "quality": "normal"},
                               "items": {"in_inventory": [{"inventory": 4, "stack": 2, "count": 1}]}}])
q_bot.robot_order_queue = lua.table_from([
    {"type": g.defines.robot_order_type.deliver_items, "target": q_proxy,
     "target_item": {"name": "speed-module", "quality": "normal"}, "target_count": 1}], recursive=True)
h = hover(q_asm, 82)
check(h.get("rq") == [["speed-module", 2]] and h.get("pu") == [["productivity-module", 1]] and h.get("ow") == [["speed-module", 1]],
      f"E4: a building's item request proxy: pending deliveries, pickups and the module on its way: {h}")
q_net2 = F.make_network(10, lua.table_from([0, 0, 1, 1]), lua.table())  # every robot free: none read
q_net2.construction_robots[1] = q_bot
F.construction_networks = lua.table_from([q_net2])
h = hover(q_asm, 83)
check(h.get("rq") == [["speed-module", 2]] and "ow" not in h, f"E4: no robot busy, none is read: {h}")
F.construction_networks = lua.table_from([q_net])
g.storage.f3d_perf = lua.table_from({"ghost_info": False})
h1, h2 = hover(q_ghost, 84), hover(q_asm, 85)
check(not any(k_ in h1 or k_ in h2 for k_ in ("rq", "pu", "ow")), f"E4: ghost_info off: none of them, as before: {h1} {h2}")
g.storage.f3d_perf = None
plain = spawn("assembling-machine-1", 60.5, 40.5, force="player")
h = hover(plain, 86)
check(not any(k_ in h for k_ in ("rq", "pu", "ow")), f"E4: a building with nothing asked for has none: {h}")
for e in (q_bot, q_proxy, q_asm, q_ghost, plain):
    if e.valid:
        e.destroy()
F.construction_networks = None
tick(2)
take()
