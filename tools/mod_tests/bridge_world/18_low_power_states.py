# Low power (v032-low-power): a brownout gives every powered machine and lamp the status low_power (Factorio keeps
# them running, slowed). `st` counts it as working (1) under /f3d-perf st_low_power (on by default), so a dip no
# longer sends 0 for all of them at once; no_power is still 0; with the switch off, only working is 1, as before.
es = g.defines.entity_status
lp_asm = spawn("assembling-machine-1", 6.5, -14.5, force="player")
lp_lamp = spawn("small-lamp", 9.5, -14.5, force="player")
for e in (lp_asm, lp_lamp):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    e.status = es.working
lp_units = (lp_asm.unit_number, lp_lamp.unit_number)
send({"t": "focus", "x": 0, "y": 0, "r": 48})


def lp_states(n, hello=False):
    """What `st` said for the two over n ticks: unit -> list of states, in order. After a hello the world is sent
    again first, so its states can take a few hundred ticks (400 is enough)."""
    if hello:
        send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
        tick(1)
        send({"t": "focus", "x": 0, "y": 0, "r": 48})
    got = {u: [] for u in lp_units}
    for _ in range(n):
        tick(1)
        for m in of_type(take(), "st"):
            lst = m["l"]
            for i in range(0, len(lst) - 1, 2):
                if lst[i] in got:
                    got[lst[i]].append(int(lst[i + 1]))
    return got


def lp_set(status):
    for e in (lp_asm, lp_lamp):
        e.status = status


got = lp_states(400, hello=True)
check(all(got[u] and got[u][-1] == 1 for u in lp_units), f"low power: both start reported working: {got}")
lp_set(es.low_power)
got = lp_states(120)
check(not any(0 in got[u] for u in lp_units), f"low power: a dip sends no 0 for the assembler or the lamp: {got}")
got = lp_states(400, hello=True)
check(all(got[u] and got[u][-1] == 1 for u in lp_units), f"low power: a fresh hello reports both at low power as 1: {got}")
lp_set(es.no_power)
got = lp_states(60)
check(all(got[u] and got[u][-1] == 0 for u in lp_units), f"low power: no_power is still 0: {got}")
lp_set(es.low_power)
got = lp_states(60)
check(all(got[u] and got[u][-1] == 1 for u in lp_units), f"low power: power back at low_power: 1 again: {got}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "st_low_power off"}))
got = lp_states(60)
check(all(got[u] and got[u][-1] == 0 for u in lp_units), f"low power: st_low_power off: 0 as before: {got}")
got = lp_states(400, hello=True)
check(all(got[u] and got[u][-1] == 0 for u in lp_units), f"low power: st_low_power off, fresh hello: 0: {got}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "st_low_power default"}))
lp_set(es.working)
got = lp_states(40)
check(all(got[u] and got[u][-1] == 1 for u in lp_units), f"low power: switch back on, working: 1: {got}")
for e in (lp_asm, lp_lamp):
    e.destroy()
tick(2)
take()
