# Bridge test slice 99_roboport_cells_peers.py
# The map's roboport layer (`mrp`, map.lua roboports_step) under two peers: the job's place and the budget are in
# `storage`, so what they depend on must be the same on a peer that has just joined (every module-local fresh) as on
# one that has played since. A cell that goes without an event (another mod's destroy with no raise_destroy) must not
# set them apart: map_inval.get_net_cells' kept list once outlived the tick on the old peer only.
# The same for robots.lua's cargo pass (`rc`): what it read, from module-local tables, once taught the budget its
# cost (with budget_account off).

fresh_world()

rp_raw_next, rp_raw_pairs = g.next, g.pairs
# (Slice 16's Lua: ordered pairs/next, F_load_peer, F_deep_copy, F_flatten, F_two_tick, F_two_packet.)
rp_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(rp_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
lua.execute(r"""
-- A network whose `cells` is a new table each read, as the game's: `live` is what it holds now.
function F_rp_network(n)
  local live = {}
  for i = 1, n do
    local owner = { valid = true, type = "roboport", position = { x = 700 + i, y = 700 } }
    live[i] = F.make_cell(owner, 25, 55)
  end
  local base = F.make_network(5, { 0, 0, 0, 0 }, {}, live)
  local net = setmetatable({}, { __index = function(_, k)
    if k ~= "cells" then
      return base[k]
    end
    local out = {}
    for i = 1, #live do
      out[i] = live[i]
    end
    return out
  end })
  F.lnets = { nauvis = { net } }
  return live
end
function F_rp_state(peer)
  local s = peer.storage.f3d
  return F_flatten({ job = s.map_rp, bud = s.bud })
end
""")

rp_control = str(MOD / "control.lua")
rp_a = g.F_load_peer(rp_control)
rp_handlers0 = F.handlers
F.handlers = rp_a.handlers
rp_a.on_load()
rp_hello = {"t": "hello", "v": 1, "sid": "rp-peers", "w": 0, "b": 1}
send(rp_hello)
send({"t": "focus", "x": fixed(700), "y": fixed(700), "r": 64})
send({"t": "budget", "u": 60})
tick(8)
take()


def rp_diff(a_text, b_text):
    a_lines, b_lines = set(a_text.split("\n")), set(b_text.split("\n"))
    return f"only old peer {sorted(a_lines - b_lines)[:5]}; only joiner {sorted(b_lines - a_lines)[:5]}"


def rp_case(removed, many, what):
    """A job over 600 cells (several slices), `many` cells from `removed` on (1-based) gone without an event after
    the first slice; a joiner starts from a copy of storage then. The job and the budget stay the same on both to the end."""
    global rp_q
    rp_q += 1
    tick(70)  # past ASK_TICKS since the last job
    send(rp_hello)
    live = g.F_rp_network(600)
    send({"t": "mrp", "q": rp_q})
    for _ in range(10):
        tick(1)
        job = g.storage.f3d.map_rp
        if job.cell > 1:
            break
    F.take_sent()
    check(job is not None and job.q == rp_q and not job.done and 1 < job.cell <= 600,
          f"{what}: one slice of the roboport job run, more to go: {job and (job.q, job.cell, job.done)}")
    rp_a.storage = g.storage
    rp_b = g.F_load_peer(rp_control)
    rp_b.storage = g.F_deep_copy(g.storage)
    rp_b.on_load()
    for _ in range(many):
        cell = g.table.remove(live, removed)
        cell.valid = False
    diff, ticks = None, 0
    while ticks < 60 and diff is None and not rp_a.storage.f3d.map_rp.done:
        g.F_two_tick(rp_a, rp_b)
        ticks += 1
        a_text, b_text = g.F_rp_state(rp_a), g.F_rp_state(rp_b)
        if a_text != b_text:
            diff = f"after {ticks} tick(s): {rp_diff(a_text, b_text)}"
    F.take_sent()
    g.storage = rp_a.storage
    check(diff is None, f"{what}: the joiner's map_rp and budget stay the old peer's after every slice: {diff}")
    check(diff is not None or (rp_a.storage.f3d.map_rp.done and rp_b.storage.f3d.map_rp.done and ticks > 1),
          f"{what}: both finish the job, over more slices ({ticks})")


check(bool(rp_a.loaded["scripts.map_inval"].map034()), "map_inval_034 is on (its kept list of cells is the case)")
rp_q = 0
rp_case(1, 1, "a cell already listed goes (the places after it shift)")
rp_case(537, 64, "the last 64 cells go (the price and the end change)")

# robots.lua: cargo pass with budget_account off.
g.storage.f3d_perf = lua.table_from({"budget_account": False})
send({**rp_hello, "w": 1, "rb": 1, "rci": 1})
send({"t": "budget", "u": 2000})
rc_bots = [spawn("construction-robot", 690.5 + (i % 8) * 3, 690.5 + (i // 8) * 3, force="player") for i in range(40)]
for bot in rc_bots:
    bot.get_inventory(g.defines.inventory.robot_cargo).insert(lua.table_from({"name": "iron-plate", "count": 1}))
tick(150)
F.take_sent()
rc_cost = g.storage.f3d.bud.cost
rp_a.storage = g.storage
rc_b = g.F_load_peer(rp_control)
rc_b.storage = g.F_deep_copy(g.storage)
rc_b.on_load()
rc_diff = None
for step in range(120):
    g.F_two_tick(rp_a, rc_b)
    a_text, b_text = g.F_flatten(rp_a.storage.f3d.bud), g.F_flatten(rc_b.storage.f3d.bud)
    if a_text != b_text:
        rc_diff = f"after {step + 1} tick(s): {rp_diff(a_text, b_text)}"
        break
F.take_sent()
g.storage = rp_a.storage
check(bool(g.storage.f3d.client.rb) and bool(g.storage.f3d.client.rci),
      "rc: the client asks for robots and their cargo")
check(rc_diff is None, f"rc, budget_account off: the joiner's budget stays the old peer's: {rc_diff}")

for bot in rc_bots:
    bot.destroy()
g.storage.f3d_perf = None
F.handlers = rp_handlers0
g.next, g.pairs = rp_raw_next, rp_raw_pairs
F.on_load()
F.take_sent()
