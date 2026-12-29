# Bridge test slice 86_view_pace.py
# view_pace (belt_sim_options.lua view_level): the highest rate level whose slow-down the belts on screen feel, 1 by
# default (3: as before, 13_belts_ups_budget.py). call_pace's levels 2 and 3 made the belts' updates 12 to 24 ticks apart and
# cut the splitters' reads to 30 and 15 %: gaps of up to 16 tiles in the drawing. Checked, by the helpers, at rate levels 0
# to 3 and with a low work budget alone: the updates' period, the reads' share and the queue's units stay as at level 1,
# every belt on screen is in the near tier and the square is never cut inside the screen; what is off screen is cut as
# before; call_pace off changes nothing.

fresh_world()

vp_opts = g.package.loaded["scripts.belt_sim_options"]
vp_bs = g.package.loaded["scripts.belt_sim"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
send({"t": "hello", "v": 1, "sid": "vp", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1})
send({"t": "focus", "x": fixed(100), "y": fixed(100), "r": 96, "vr": 33})
tick(12)
lua.execute("storage.f3d.bs.work = 30000")


def vp_at(level, units):
    """Period, reads' share, near tier's ring, its far units, the queue's units a tick, how far the square may be cut, its bound."""
    send({"t": "rate", "l": level})
    send({"t": "budget", "u": units})
    vp_opts.read_options()
    tier = tuple(vp_opts.effective_far_tier())
    b = lua.table_from({})
    for _ in range(60):
        vp_opts.bound(b, 999999, 1, False, vp_bs)
    return int(vp_opts.rate_cap()), vp_opts.extra_scale(), tier[1], tier[2], int(vp_bs.planned_units()), int(b["cut"]), int(vp_opts.bound_units())


def vp_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


check(int(vp_opts.OPTIONS.view_pace) == 1, f"view_pace: 1 by default: {vp_opts.OPTIONS.view_pace}")
one = vp_at(1, 200)
two, three, low = vp_at(2, 200), vp_at(3, 200), vp_at(0, 60)
check(one[0] == two[0] == three[0] == 6, f"view_pace 1: updates 6 ticks apart at every level: {one} {two} {three}")
check(two[1] == three[1] == low[1] == one[1] == 0.6, f"view_pace 1: the splitters' reads keep level 1's share, at a low budget too: {two} {three} {low}")
check(two[4] == three[4] == one[4], f"view_pace 1: so do the queue's units: {one} {two} {three}")
check(two[2] >= 33 and three[2] >= 33 and two[3] == 280 and three[3] == 120,
      f"view_pace 1: every belt on screen in the near tier, the far ones cut by the level itself: {two} {three}")
check(two[5] >= 33 and three[5] >= 33, f"view_pace 1: the square is never cut inside the screen: {two} {three}")
two60, three60 = vp_at(2, 60), vp_at(3, 60)
check(one[6] == two[6] == three[6] == two60[6] == three60[6] == 3600,
      f"view_pace 1: a shrunk budget doesn't lower the bound that cuts the square, at any level: {one} {two60} {three60}")


def vp_ahead(level, units):
    """What a tick may spend on belts ahead of the view that aren't loaded yet: loads, their floor, the scan's units, its new chunks."""
    vp_at(level, units)
    return tuple(int(x) for x in vp_opts.walk_load_cap(1200)) + (int(vp_opts.scan_cap(1000)), int(vp_opts.walk_finds_cap(2)))


ahead1, ahead = vp_ahead(1, 200), [vp_ahead(2, 200), vp_ahead(3, 200), vp_ahead(3, 42), vp_ahead(0, 42)]
check(ahead1 == (500, 250, 256, 2) and all(a == ahead1 for a in ahead), f"view_pace 1: belts about to come into view load as fast as at level 1: {ahead1} {ahead}")
vp_set("view_pace 3")
old2, old3 = vp_at(2, 200), vp_at(3, 60)
check(vp_ahead(3, 42) == (150, 80, 128, 1), f"view_pace 3: they are slowed by the level, as before: {vp_ahead(3, 42)}")
check(old2[0] == 12 and old2[1] == 0.3 and old3[6] == 540 and old3[0] == 24 and old3[1] == 0.15 and old3[2] == 28,
      f"view_pace 3: as before: {old2} {old3}")
vp_set("view_pace 0")
none = vp_at(3, 60)
check(none[0] == 6 and none[1] == 1, f"view_pace 0: the belts on screen never slowed: {none}")
vp_set("view_pace default")
lua.execute("storage.f3d.gov_belts = 3")
gov = vp_at(0, 200)
lua.execute("storage.f3d.gov_belts = nil")
check(gov[0] == 24 and gov[1] == 0.15, f"view_pace: the governor's belt level, its last step with several players, counts in full: {gov}")
g.storage.f3d_perf = lua.table_from({"call_pace": False})
off1 = vp_at(3, 60)
vp_set("view_pace 3")
off3 = vp_at(3, 60)
check(off1 == off3, f"call_pace off: view_pace changes nothing: {off1} {off3}")
g.storage.f3d_perf = None
vp_set("view_pace default")
send({"t": "rate", "l": 0})
