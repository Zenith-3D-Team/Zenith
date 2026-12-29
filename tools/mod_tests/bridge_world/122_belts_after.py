# Bridge test slice 122_belts_after.py
# belts_after (perf.lua; off by default): belts give way last. Off: levels 2 and 3 as before. On: the belts' updates,
# reads' share and edge and queue caps stay at their full values at levels 1 and 2, level 3 gives level 1's, the jobs a
# player sees least slow from level 1, the governor's belt level counts in full, and call_pace off changes nothing.

fresh_world()

ba_opts = g.package.loaded["scripts.belt_sim_options"]
ba_rate = g.package.loaded["scripts.rate"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
send({"t": "hello", "v": 1, "sid": "ba", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1})
send({"t": "focus", "x": fixed(100), "y": fixed(100), "r": 96, "vr": 33})
tick(12)


def ba_at(level):
    """Belt update cap, reads' share, edge cap, queue caps, and the factors of two quiet jobs."""
    send({"t": "rate", "l": level})
    send({"t": "budget", "u": 200})
    ba_opts.read_options()
    return (int(ba_opts.rate_cap()), ba_opts.extra_scale(), int(ba_opts.edge_cap(512)), int(ba_opts.anchor_cap(256)),
            int(ba_opts.sched_cap(256)), int(ba_rate.factor("life")), int(ba_rate.factor("pol")))


off = [ba_at(level) for level in range(4)]
check(off[1][2] == 128 and off[1][5] == 1, f"belts_after off: as before: {off}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "belts_after on"}))
on = [ba_at(level) for level in range(4)]
check(on[1][:5] == on[2][:5] == on[0][:5], f"belts_after on: levels 1 and 2 cost the belts nothing: {on}")
check(on[3][:5] == off[1][:5], f"belts_after on: level 3 is level 1's on the belts: {on[3]} {off[1]}")
check(on[1][5] == 2 and on[1][6] == 2, f"belts_after on: the jobs least seen slow from level 1: {on[1]}")
lua.execute("storage.f3d.gov_belts = 3")
gov = ba_at(0)
lua.execute("storage.f3d.gov_belts = nil")
check(gov[0] > 6 and gov[1] == 0.15, f"belts_after: the governor's belt level counts in full: {gov}")
g.storage.f3d_perf = lua.table_from({"belts_after": True, "call_pace": False})
without = ba_at(3)
g.storage.f3d_perf = lua.table_from({"call_pace": False})
check(without == ba_at(3), f"call_pace off: belts_after changes nothing: {without}")
g.storage.f3d_perf = None
send({"t": "rate", "l": 0})
