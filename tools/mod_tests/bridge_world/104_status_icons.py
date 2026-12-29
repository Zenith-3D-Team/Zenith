# Bridge test slice 104_status_icons.py
# `mst` (machine_state.lua) for the warning icons and for low power: fluid turrets and roboports are in it but never in
# `st`, a roboport that starts again after an outage says 16 until it holds its recharge_minimum, and a machine short of
# power runs as much slower as its network is short.

fresh_world()
si_es = g.defines.entity_status
si_mod = lua.eval('package.loaded["scripts.machine_state"]')
si_net = lua.eval("""function(share) return { object_name = "LuaElectricSubNetwork", id = 1,
  parent_network = { object_name = "LuaElectricNetwork", flow_last_tick = { secondary_demand_usage = share } } } end""")
si_in_st = set()


def si_hear(n):
    """What `mst` said over n ticks: unit -> [(status, second byte), ...]."""
    got = {}
    for _ in range(n):
        alive(1)
        for m in take():
            if m["t"] == "st":
                si_in_st.update(m["l"][::2])
            elif m["t"] == "mst":
                for u, v in zip(m["l"][::2], m["l"][1::2]):
                    got.setdefault(u, []).append((v % 256, v // 256))
    return got


def si_focus():
    send({"t": "focus", "x": 0, "y": 0, "r": 48})


si_port = spawn("roboport", 6.0, -14.0, force="player")
si_turret = spawn("flamethrower-turret", 14.0, -14.5, force="player")
si_asm = spawn("assembling-machine-1", 20.5, -14.5, force="player")
si_drill = spawn("electric-mining-drill", 26.5, -14.5, force="player")
si_flow = si_net(0.5)
for e in (si_asm, si_drill):
    e.electric_network = si_flow
for e in (si_port, si_turret, si_asm, si_drill):
    e.status = si_es.working
si_port.energy = 100e6
si_p, si_t, si_a, si_d = (e.unit_number for e in (si_port, si_turret, si_asm, si_drill))

say(mst=1)
si_focus()
got = si_hear(400)
check({u: v[-1] for u, v in got.items()} == {u: (0, 16) for u in (si_p, si_t, si_a, si_d)}, f"status icons: all four heard: {got}")

for status, want in ((si_es.low_input_fluid, 1), (si_es.no_input_fluid, 13), (si_es.frozen, 9), (si_es.working, 0)):
    si_turret.status = status
    got = si_hear(60)
    check(got == {si_t: [(want, 16)]}, f"status icons: the turret says {want}: {got}")

# The roboport: running down it is only low on power; from nothing it recharges until it holds 40 MJ.
for what, status, energy, want in (
        ("running down", si_es.low_power, 30e6, 7), ("empty", si_es.low_power, 0, 16), ("half way", si_es.low_power, 20e6, None),
        ("charged enough", si_es.low_power, 40e6, 7), ("without power", si_es.no_power, 30e6, 6),
        ("power again", si_es.low_power, 30e6, 16), ("full", si_es.working, 100e6, 0),
        ("Factorio's own word", si_es.recharging_after_power_outage, 30e6, 16), ("full again", si_es.working, 100e6, 0)):
    si_port.status, si_port.energy = status, energy
    got = si_hear(60)
    check(got == ({} if want is None else {si_p: [(want, 16)]}), f"status icons: the roboport {what}: {got}")

# Low power: at once as much slower as the network is short, in eighths, never under what the animation may run at.
si_asm.status = si_drill.status = si_es.low_power
got = si_hear(60)
check(got == {si_a: [(7, 8)], si_d: [(7, 8)]}, f"low power: half the power, half the speed: {got}")
reads = int(si_mod.counts.power_reads)
for share in (0.56, 0.45, 0.58):
    si_flow.parent_network.flow_last_tick.secondary_demand_usage = share
    got = si_hear(330)
    check(not got, f"low power: a share that wobbles ({share}) changes nothing: {got}")
reads = int(si_mod.counts.power_reads) - reads
check(3 <= reads <= 34, f"low power: the network is read once a pass at most: {reads}")
si_flow.parent_network.flow_last_tick.secondary_demand_usage = 0.12
got = si_hear(330)
check(got == {si_a: [(7, 4)], si_d: [(7, 2)]}, f"low power: an eighth; the assembler no slower than a quarter: {got}")
si_asm.status = si_drill.status = si_es.working
got = si_hear(60)
check(got == {si_a: [(0, 16)], si_d: [(0, 16)]}, f"low power: over, full speed at once: {got}")
# The same by way of another status: no items or no power between the two.
for status, want in ((si_es.item_ingredient_shortage, (4, 16)), (si_es.low_power, (7, 4)), (si_es.item_ingredient_shortage, None),
                     (si_es.working, (0, 16)), (si_es.no_power, (6, 16)), (si_es.low_power, (7, 4)), (si_es.working, (0, 16))):
    si_asm.status = status
    got = si_hear(60)
    # (None: 4 at the speed it had, or at full speed when its turn to be read came.)
    check(si_a in got and want in (None, got[si_a][-1]), f"low power: the speed follows at once: {want} {got}")

# A new client meets a roboport under its minimum: taken as recharging.
si_port.status, si_port.energy = si_es.low_power, 30e6
say(mst=1, sid="s2")
si_focus()
got = si_hear(400)
check(got.get(si_p) == [(16, 16)], f"status icons: a new client: {got}")

# Switched off with both still in the list kept: neither is said, and neither was ever in `st`.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "machine_state off"}))
got = si_hear(400)
check(not got and g.storage.f3d.mst is None and g.storage.f3d.mst_power is None, f"status icons: machine_state off: {got}")
check({si_a, si_d} <= si_in_st and not {si_p, si_t} & si_in_st, f"status icons: st names machines only: {sorted(si_in_st)}")
