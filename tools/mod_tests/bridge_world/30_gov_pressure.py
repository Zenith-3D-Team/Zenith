# The bridge governor's core (gov.lua, docs/multiplayer/bridge-governor.md): the clients' `ups` reports drive one pressure
# (0-16) for all, served as a rate level, an entity radius, a belt item distance, a moving-item cap, a work budget and a
# belt level. `ups` packets are not
# wired into session.lua yet, so the reports are made by calling gov.report under session.serve(state, ...).
import re

GP_A = CLIENT_PORT
GP_B = CLIENT_PORT + 23
GOV_LINE = re.compile(
    r"^\[Zenith\] governor: pressure \d+ of \d+ \(level \d, entity \d+, items \d+, updates \d+\); "
    r"lowest (\d+\.\d|-) UPS of \d+ reports; held \d+ raised \d+ lowered \d+$")
g29_sids = {GP_A: "gov-a", GP_B: "gov-b"}


def g29_state(port):
    return "storage.f3d" if port == GP_A else "storage.f3d_extra[%d]" % port


def g29_report(port, u, ul=None, ld=0, h=1):
    lua.execute("""
      package.loaded["scripts.session"].serve(%s, function()
        package.loaded["scripts.gov"].report({ t = "ups", u = %d, ul = %d, ld = %d, h = %d })
      end)""" % (g29_state(port), u, u if ul is None else ul, ld, h))


def g29_p():
    return int(lua.eval("storage.f3d_gov and storage.f3d_gov.p or 0"))


def g29_set(p, **extra):
    fields = "".join(", %s = %s" % (k, v) for k, v in extra.items())
    lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                "last_rep = game.tick, since = game.tick%s }" % (p, fields))


def g29_drive(n, rd, hello=True):
    """n ticks; rd: {port: (u, ul, ld, h) or None} reports each client sends every 30 ticks; returns [(tick, p)] changes."""
    changes = []
    last = g29_p()
    for _ in range(n):
        now = int(g.game.tick)
        if hello and now % 20 == 0:
            for port in rd:
                send({"t": "hello", "v": 1, "sid": g29_sids[port], "w": 1}, port=port)
        if now % 30 == 5:
            for port, r in rd.items():
                if r:
                    g29_report(port, *r)
        tick(1)
        F.take_sent()
        p = g29_p()
        if p != last:
            changes.append((int(g.game.tick), p))
            last = p
    return changes


def g29_drive_fn(n, fn, port=GP_A):
    """n ticks; the client's report each 30 ticks is fn(p) = (u, ul, ld, h) or a bare u: the game's UPS follows the
    pressure it is served. Returns [(tick, p)] changes."""
    changes = []
    last = g29_p()
    for _ in range(n):
        now = int(g.game.tick)
        if now % 20 == 0:
            send({"t": "hello", "v": 1, "sid": g29_sids[port], "w": 1}, port=port)
        if now % 30 == 5:
            r = fn(g29_p())
            if not isinstance(r, tuple):
                r = (r, r, 0, 1)
            g29_report(port, *r)
        tick(1)
        F.take_sent()
        p = g29_p()
        if p != last:
            changes.append((int(g.game.tick), p))
            last = p
    return changes


def g29_reset():
    lua.execute("""storage.f3d_gov = nil
      for _, s in ipairs(package.loaded["scripts.mp"].states()) do s.gov_rep = nil end""")


def g29_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


# (Most of this slice drives ONE client: gov_solo on for it, back to its default at the end.)
g29_perf("gov_solo on")


def g29_fields(port):
    return lua.eval("(function() local s = %s; return tostring(s.gov_level) .. ',' .. tostring(s.gov_entity) .. ',' .. "
                    "tostring(s.gov_items) .. ',' .. tostring(s.gov_updates) end)()" % g29_state(port))


def g29_lines():
    return [str(x) for x in lua.eval("(function() local t = {} for i, l in ipairs(package.loaded['scripts.gov'].report_line()) "
                                     "do t[i] = l end return t end)()").values()]


def g29_gv():
    return lua.eval("(function() local v = package.loaded['scripts.gov'].gv() if not v then return 'nil' end "
                    "return table.concat(v, ',') end)()")


was_mp29 = F.multiplayer
g.storage.f3d_extra = lua.table()
# A fresh client of ours (the world's own leaves with a bye): its first 10 s are the joiner's.
send({"t": "bye"})
tick(2)
send({"t": "hello", "v": 1, "sid": g29_sids[GP_A], "w": 0})
tick(3)
F.take_sent()
g29_reset()
check(g.storage.f3d.gov_seen is not None, "gov: a client's first tick seen is recorded (s.gov_seen)")

# No reports: pressure 0, nothing served, no line, no `gv`. (Also lets the new client pass its first 600 ticks.)
g29_drive(650, {GP_A: None})
check(g29_p() == 0 and g29_fields(GP_A) == "nil,nil,nil,nil" and g29_lines() == [] and g29_gv() == "nil",
      "gov: no reports: pressure 0, nothing served, no status line, no gv")

# h 0 reports show but never act (not counted, no line pressure).
g29_drive(500, {GP_A: (300, 300, 0, 0)})
check(g29_p() == 0 and g29_fields(GP_A) == "nil,nil,nil,nil" and g29_gv() == "nil",
      "gov: h 0 reports never act, and the bridge does not govern that client (no gv)")

# One client (single-player): times are real seconds, from the reported UPS: low for 2 s (u 50.0: 100 ticks, judged on 120),
# then a step every 4 s (200 ticks, judged on 210).
t0 = int(g.game.tick)
ch = g29_drive(900, {GP_A: (500, 500, 0, 1)})
ticks = [t for t, _ in ch]
check([p for _, p in ch][:3] == [1, 2, 3] and ticks[1] - ticks[0] == 210 and ticks[2] - ticks[1] == 210,
      f"gov: one client at 50.0 UPS: p 1, 2, 3, every 4 s (210 ticks judged): {ch}")
check(ticks[0] % 30 == 0 and 120 <= ticks[0] - t0 <= 180,
      f"gov: judged on a multiple of 30 ticks, the first step after 120 low ticks, not at the first reading: {ch}, from {t0}")
g29_reset()
ch = g29_drive(500, {GP_A: (300, 300, 0, 1)})
ticks = [t for t, _ in ch]
check(len(ch) >= 3 and ticks[1] - ticks[0] == 120 and ticks[2] - ticks[1] == 120,
      f"gov: at 30.0 UPS 4 s are 120 ticks: {ch}")
g29_reset()
ch = g29_drive(300, {GP_A: (100, 100, 0, 1)})
ticks = [t for t, _ in ch]
check(len(ch) >= 3 and ticks[1] - ticks[0] == 60 and ticks[2] - ticks[1] == 60,
      f"gov: at 10.0 UPS 4 s are 40 ticks, judged on 60: {ch}")

# Not counted: a loading client (ld 1), a stale report (older than 180 ticks).
g29_reset()
g29_drive(500, {GP_A: (300, 300, 1, 1)})
check(g29_p() == 0, "gov: ld 1 reports are not counted")
g29_report(GP_A, 500, 500, 0, 1)
g29_drive(500, {GP_A: None})
check(g29_p() == 0, "gov: a report older than 180 ticks is not counted (one reading, then silence: no pressure)")
g29_reset()

# Each step's effect, one client: rate level (eased in), entity radius, item distance, item cap.
rate29 = lua.eval('package.loaded["scripts.rate"]')
mp29 = lua.eval('package.loaded["scripts.mp"]')
effects = {
    1: (1, 200, 200, 5000), 2: (2, 200, 200, 5000), 3: (3, 200, 200, 5000), 4: (3, 128, 200, 5000),
    5: (3, 128, 200, 3000), 6: (3, 96, 200, 3000), 7: (3, 96, 64, 1500), 8: (3, 64, 48, 1500), 9: (3, 64, 32, 1500),
    10: (3, 64, 24, 1000), 11: (3, 48, 24, 1000), 12: (3, 48, 16, 600), 13: (3, 32, 16, 600)}
bad = []
for p, (lv, ent, items, upd) in effects.items():
    g29_set(p)
    lua.execute("storage.f3d.focus.r = 200")
    tick(1)
    F.take_sent()
    got = lua.eval("""(function()
      local rate, mp, s = package.loaded["scripts.rate"], package.loaded["scripts.mp"], storage.f3d
      return tostring(rate.level_of(s)) .. "," .. tostring(s.focus.r) .. "," .. tostring(mp.item_r(200)) .. "," ..
        tostring(mp.item_cap(5000)) .. "," .. tostring(mp.item_cap(-1)) .. "," .. tostring(mp.item_cap(nil))
    end)()""")
    if p >= 5:
        want = f"{lv},{ent},{items},{upd},{upd},{upd}"
    else:
        want = f"{lv},{ent},{items},5000,-1,nil"
    if got != want:
        bad.append((p, got, want))
check(not bad, f"gov: each ladder step's effect (level, focus.r, item_r, item_cap): {bad}")
g29_set(0)
tick(1)
F.take_sent()
check(g29_fields(GP_A) == "nil,nil,nil,nil" and int(rate29.level_of(g.storage.f3d)) == 0
      and int(mp29.item_r(200)) == 200 and mp29.item_cap(None) is None, "gov: pressure 0: nothing served")
# A level going up eases in as mp.tick does; a console hold wins.
g29_set(2)
tick(1)
F.take_sent()
check(g.storage.f3d.rate_from is not None and int(g.storage.f3d.rate_from) == 0 and int(g.storage.f3d.rate_at) == int(g.game.tick),
      "gov: a served level going up eases in (rate_from, rate_at)")
lua.execute("storage.f3d.rate_hold = true")
check(int(rate29.level_of(g.storage.f3d)) == 0, "gov: a console hold wins over the governor's level")
lua.execute("storage.f3d.rate_hold = nil")
g29_set(0)
tick(1)
F.take_sent()

# The work budget and the belt level on the ladder (steps 6/9/11/13: 240/180/120/90; steps 14-16: belts 1-3).
bud29 = lua.eval('package.loaded["scripts.budget"]')
opt29 = lua.eval('package.loaded["scripts.belt_sim_options"]')
split29 = bool(lua.eval('package.loaded["scripts.perf"].on("mp_budget_split")'))
bud_want = {}
for p29 in range(1, 17):
    bud_want[p29] = 90 if p29 >= 13 else 120 if p29 >= 11 else 180 if p29 >= 9 else 240 if p29 >= 6 else 0


def g29_serve(p, own, hs, rate_own, share):
    g29_set(p)
    lua.execute("storage.f3d.mp_share, storage.f3d.rate, storage.f3d.hs_stage = %s, %d, %s" % (
        "nil" if share is None else share, rate_own, "'x'" if hs else "nil"))
    lua.execute("storage.f3d.bud = { limit = %d, used = 0, sum = 0, max = 0, n = 0, over = 0, jobs = {}, charged = {}, load = 0 }" % own)
    # (gov.tick is run by the world's tick; the fields are what it writes for this step)
    lua.execute("""(function()
      local st = package.loaded["scripts.gov"].STEPS[%d]
      local s = storage.f3d
      s.gov_budget = st.budget > 0 and st.budget or nil
      s.gov_belts = st.belts > 0 and st.belts or nil
    end)()""" % p)


bad = []
for p29 in range(1, 17):
    for own, hs, rate_own, share in ((300, False, 0, None), (300, True, 0, None), (100, False, 0, None), (300, False, 0, 60),
                                     (300, False, 3, None), (300, False, 1, None)):
        g29_serve(p29, own, hs, rate_own, share)
        got = int(bud29.limit())
        want = own
        if not hs:
            if bud_want[p29]:
                want = min(want, bud_want[p29])
            if share and split29:
                want = min(want, max(50, share))
        want_lvl = max(rate_own, max(0, p29 - 13))
        lvl = int(mp29.belt_level())
        if got != want or lvl != want_lvl:
            bad.append((p29, own, hs, rate_own, share, got, want, lvl, want_lvl))
check(not bad, f"gov: each step's work budget (lowest of own, share, step; a joiner keeps its own) and belt level: {bad[:3]}")
lua.execute("storage.f3d.bud, storage.f3d.mp_share, storage.f3d.rate, storage.f3d.hs_stage = nil, nil, nil, nil")
# Through the real tick: the fields are written by gov.tick, and pressure 0 clears them.
g29_set(14)
lua.execute("storage.f3d.bud = nil")
tick(1)
F.take_sent()
check(int(lua.eval("storage.f3d.gov_budget")) == 90 and int(lua.eval("storage.f3d.gov_belts")) == 1,
      "gov: gov.tick writes s.gov_budget and s.gov_belts (step 14: 90, 1)")
g29_set(0)
tick(1)
F.take_sent()
check(lua.eval("storage.f3d.gov_budget") is None and lua.eval("storage.f3d.gov_belts") is None and int(mp29.belt_level()) == 0
      and g29_fields(GP_A) == "nil,nil,nil,nil", "gov: pressure 0: no budget cap, belt level 0")


# rate_cap: 12 at belt level 3 from the governor whatever the budget; from the client's own rate only at a budget <= 60.
def g29_rc(rate_own, belts, limit):
    lua.execute("storage.f3d_bs = nil storage.f3d.rate = %d storage.f3d.gov_belts = %s storage.f3d.gov_budget = nil" % (
        rate_own, "nil" if belts is None else belts))
    lua.execute("storage.f3d.bud = { limit = %d, used = 0, sum = 0, max = 0, n = 0, over = 0, jobs = {}, charged = {}, load = 0 }" % limit)
    return lua.eval("package.loaded['scripts.belt_sim_options'].rate_cap()")


rc_on = lua.eval("package.loaded['scripts.belt_sim_options'].rate_cap() ~= nil") or g29_rc(0, 3, 300) is not None
if rc_on:
    rcs_pace = [g29_rc(0, 3, 300), g29_rc(3, None, 60), g29_rc(3, None, 300), g29_rc(0, 2, 300), g29_rc(3, 1, 300), g29_rc(0, None, 300)]
    check(rcs_pace == [24, 6, 6, 12, 6, 6],
          f"gov (call_pace on): rate_cap scales with the governor's own belt level 2-3, not with the client's rate (view_pace 1): {rcs_pace}")
    lua.execute("package.loaded['scripts.belt_sim_options'].OPTIONS.view_pace = 3 package.loaded['scripts.belt_sim_options'].mark_dirty() package.loaded['scripts.belt_sim_options'].read_options()")
    rcs_pace = [g29_rc(0, 3, 300), g29_rc(3, None, 60), g29_rc(3, None, 300), g29_rc(0, 2, 300), g29_rc(3, 1, 300), g29_rc(0, None, 300)]
    lua.execute("package.loaded['scripts.belt_sim_options'].OPTIONS.view_pace = 1 package.loaded['scripts.belt_sim_options'].mark_dirty() package.loaded['scripts.belt_sim_options'].read_options()")
    check(rcs_pace == [24, 24, 18, 12, 18, 6],
          f"gov (call_pace on, view_pace 3): rate_cap scales at belt levels 2-3: {rcs_pace}")
    g29_perf("call_pace off")
    rcs = [g29_rc(0, 3, 300), g29_rc(3, None, 60), g29_rc(3, None, 300), g29_rc(0, 2, 300), g29_rc(3, 1, 300), g29_rc(0, None, 300)]
    g29_perf("call_pace on")
    check(rcs[0] == 12 and rcs[1] == 12 and rcs[2] != 12 and rcs[3] != 12 and rcs[4] != 12 and rcs[5] != 12,
          f"gov (call_pace off): rate_cap is 12 at belt level 3 from the governor at any budget, and as before from the own rate: {rcs}")
else:
    print("gov: belt_sim_options.O.own_rate is off in this world: rate_cap not checked")
lua.execute("storage.f3d.bud, storage.f3d.mp_share, storage.f3d.rate, storage.f3d.hs_stage = nil, nil, nil, nil")
lua.execute("storage.f3d.gov_belts, storage.f3d.gov_budget = nil, nil")
g29_set(0)
tick(1)
F.take_sent()

# The joiner's wait is 10 real seconds at the client's own reported UPS (at least 150 ticks): u 600 -> 600, u 250 -> 250, u 100 -> 150.
for u, wait in ((600, 600), (250, 250), (100, 150)):
    g29_reset()
    lua.execute("storage.f3d.gov_seen = game.tick")
    g29_report(GP_A, u, u, 0, 1)
    g29_drive(wait - 2, {GP_A: None})
    g29_report(GP_A, u, u, 0, 1)
    early = g29_lines()[0]
    g29_drive(3, {GP_A: None})
    g29_report(GP_A, u, u, 0, 1)
    late = g29_lines()[0]
    F.take_sent()
    check(" of 0 reports" in early and " of 1 reports" in late, f"gov: a joiner's readings count after {wait} ticks at u {u}: {early} / {late}")
g29_reset()
lua.execute("storage.f3d.gov_seen = 0")   # (long seen again: not a joiner)

# A pause (no report newer than 60 ticks) resets the timers without stepping: 30 low ticks counted, then a silence, then the
# low readings must count 120 afresh (the timers kept, the silence would have taken it over 120).
g29_reset()
g29_set(0, low_for=30)
while int(g.game.tick) % 30 != 5:
    tick(1)
g29_report(GP_A, 500, 500, 0, 1)
g29_drive(100, {GP_A: None})
check(g29_p() == 0 and int(lua.eval("storage.f3d_gov.low_for")) == 0,
      "gov: a pause resets the timers without stepping (a report, then 100 ticks of silence: p 0, low_for 0)")
g29_drive(60, {GP_A: (500, 500, 0, 1)})
check(g29_p() == 0, "gov: after a pause the low readings count 120 ticks afresh (60 are not enough)")
g29_drive(150, {GP_A: (500, 500, 0, 1)})
check(g29_p() == 1, f"gov: and then they step up ({g29_p()})")
g29_reset()

# gv() and the status line.
g29_set(3)
g29_report(GP_A, 412, 420, 0, 1)
tick(1)
F.take_sent()
check(g29_gv() == "3,16,3,0,0,0",
      f"gov: gv is [p, p_max, level, entity, item, updates] while h 1: {g29_gv()}")
lines = g29_lines()
check(len(lines) == 1 and GOV_LINE.match(lines[0]) is not None, f"gov: the status line has the contract's form: {lines}")
check(lines and lines[0] == "[Zenith] governor: pressure 3 of 16 (level 3, entity 0, items 0, updates 0); lowest 41.2 UPS of 1 reports; "
      "held 1 raised 0 lowered 0", f"gov: the status line's exact text: {lines}")
g29_report(GP_A, 412, 420, 0, 0)
check(g29_gv() == "nil", "gov: no gv for a client that reports h 0")
g29_report(GP_A, 412, 420, 0, 1)
tick(301)
F.take_sent()
check(g29_gv() == "nil", "gov: no gv 300 ticks after the last h 1 report")
g29_reset()

# Down after hold_up (1800) high ticks, and the doubling when a step up follows soon after; up again at once after the step.
g29_set(1)
ch = g29_drive(2000, {GP_A: (600, 600, 0, 1)})
check(ch and ch[0][1] == 0 and 1800 <= ch[0][0] - (int(g.game.tick) - 2000) <= 1860,
      f"gov: the pressure goes down after hold_up (1800) ticks at 59.0 UPS: {ch}")
ch = g29_drive(240, {GP_A: (400, 400, 0, 1)})
check(ch and ch[0][1] == 1 and len(ch) == 1 and int(lua.eval("storage.f3d_gov.hold_up")) == 3600,
      f"gov: a step up soon after a step down doubles hold_up: {ch}, hold_up {lua.eval('storage.f3d_gov.hold_up')}")
ch = g29_drive(3300, {GP_A: (600, 600, 0, 1)})
check(not ch and g29_p() == 1, f"gov: with hold_up 3600, 3300 healthy ticks do not step down: {ch}")
ch = g29_drive(600, {GP_A: (600, 600, 0, 1)})
check(ch and ch[0][1] == 0, f"gov: and 3600 do: {ch}")
g29_reset()

# The ladder has 16 steps and gov_max is 16 by default.
check(int(lua.eval('#package.loaded["scripts.gov"].STEPS')) == 16 and int(lua.eval('(package.loaded["scripts.perf"].number("gov_max"))')) == 16,
      "gov: 16 steps, gov_max 16")

# Healthy at the last step (near 57-59, not slow): no probe at all, the pressure never unwinds because the game is near its target.
g29_reset()
g29_set(16)
ch = g29_drive(3000, {GP_A: (580, 580, 0, 1)})
check(not ch and g29_p() == 16 and lua.eval("storage.f3d_gov.pr") is None, f"gov: 58.0 UPS at the last step: no probe, no change: {ch}")
g29_reset()
# Slow at the last step and the steps down cost nothing (the game's own slowness): a probe at 25 s, then a step down
# every 4 s to gov_keep, and steps up held for 60 s.
g29_set(16)
t0 = int(g.game.tick)
ch = g29_drive_fn(3000, lambda p: 300)
ps = [p for _, p in ch]
check(ps == [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3], f"gov: probe, nothing lost: unwinds to gov_keep (3) a step at a time: {ch}")
check(750 <= ch[0][0] - t0 <= 810 and all(b_[0] - a_[0] == 120 for a_, b_ in zip(ch, ch[1:])),
      f"gov: the probe starts after 25 s (750 ticks at 30.0 UPS) and steps down every 4 s (120): {ch}, from {t0}")
check(int(lua.eval("storage.f3d_gov.hold_until")) - int(g.game.tick) <= 1800 and lua.eval("storage.f3d_gov.pr") is None,
      "gov: the probe ended and steps up are held (60 s = 1800 ticks at 30.0 UPS)")
held_until = int(lua.eval("storage.f3d_gov.hold_until"))
ch = g29_drive_fn(held_until - int(g.game.tick) - 40, lambda p: 300)
check(not ch and g29_p() == 3, f"gov: held for 60 s: still slow, no step up: {ch}")
ch = g29_drive_fn(120, lambda p: 300)
check(ch and ch[0][1] == 4, f"gov: and the hold is over: a step up: {ch}")
g29_reset()
# A step down that costs 1.5 UPS (the mean fell by 15) or more: the step mattered, back up, no probe for 60 s.
for drop, want in ((15, [15, 16]), (14, [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3])):
    g29_set(16)
    ch = g29_drive_fn(3000 if drop == 14 else 1000, lambda p: 300 if p >= 16 else 300 - drop)
    check([p for _, p in ch][:len(want)] == want, f"gov: a step down that costs {drop / 10:.1f} UPS: {[p for _, p in ch]} (want {want})")
    if drop == 15:
        check(int(lua.eval("storage.f3d_gov.no_probe_until")) - int(g.game.tick) > 600 and lua.eval("storage.f3d_gov.pr") is None
              and lua.eval("storage.f3d_gov.hold_until") is None and g29_p() == 16,
              "gov: back at the last step, probing stopped, no hold, no probe for 60 s")
        ch = g29_drive_fn(900, lambda p: 300)
        check(not ch, f"gov: no new probe within 60 s: {ch}")
    g29_reset()


# Small losses a step add up: each step is compared with the mean before the probe began, so a probe that loses 0.6 UPS a
# step stops at the third step down (1.8 lost) and goes back up, instead of walking to gov_keep 7.8 UPS poorer.
g29_set(16)
ch = g29_drive_fn(1600, lambda p: 300 - 6 * (16 - p))
check([p for _, p in ch][:4] == [15, 14, 13, 14], f"gov: a probe losing 0.6 UPS a step stops once 1.5 is lost in all: {[p for _, p in ch]}")
g29_reset()
# A hold, directly: released by time, by a client joining or leaving, and by low falling 5.0 UPS under the mean.
def g29_held():
    g29_set(3, hold_until="game.tick + 300", hold_n=1, hold_sum=3000, hold_cnt=10)


g29_held()
ch = g29_drive(270, {GP_A: (300, 300, 0, 1)})
check(not ch, f"gov: held: no step up before the hold's end: {ch}")
ch = g29_drive(60, {GP_A: (300, 300, 0, 1)})
check(ch and ch[0][1] == 4, f"gov: the hold's end releases the steps up: {ch}")
g29_held()
ch = g29_drive(200, {GP_A: (251, 251, 0, 1)})
check(not ch, f"gov: low 4.9 UPS under the mean: still held: {ch}")
ch = g29_drive(60, {GP_A: (250, 250, 0, 1)})
check(ch and ch[0][1] == 4, f"gov: low 5.0 UPS under the mean: released at once: {ch}")
g29_held()
g29_drive(100, {GP_A: (300, 300, 0, 1)})
F.multiplayer = True
send({"t": "hello", "v": 1, "sid": g29_sids[GP_B], "w": 0}, port=GP_B)
ch = g29_drive(70, {GP_A: (300, 300, 0, 1)})
check(ch and ch[0][1] == 4, f"gov: a client joining releases the hold: {ch}")
lua.execute("storage.f3d_gov.hold_until, storage.f3d_gov.hold_n, storage.f3d_gov.hold_sum, storage.f3d_gov.hold_cnt = "
            "game.tick + 600, 2, 3000, 10")
ch = g29_drive(100, {GP_A: (300, 300, 0, 1), GP_B: (300, 300, 0, 1)})
check(not ch, f"gov: two clients, hold made for two: held: {ch}")
send({"t": "bye"}, port=GP_B)
tick(3)
F.take_sent()
ch = g29_drive(70, {GP_A: (300, 300, 0, 1)})
check(ch and ch[0][1] >= 5, f"gov: a client leaving releases the hold: {ch}")
F.multiplayer = was_mp29
g29_reset()

# gov_max: the last step allowed; lowering it while above clamps.
g29_perf("gov_max 4")
g29_drive(800, {GP_A: (300, 300, 0, 1)})
check(g29_p() == 4, f"gov: gov_max 4: the pressure stops at 4 ({g29_p()})")
g29_perf("gov_max 2")
g29_drive(70, {GP_A: (300, 300, 0, 1)})
check(g29_p() == 2 and g29_gv().startswith("2,2,"), f"gov: lowering gov_max clamps the pressure ({g29_p()}, {g29_gv()})")
g29_perf("gov_max default")
# gov off clears everything.
g29_set(5)
g29_drive(3, {GP_A: (300, 300, 0, 1)})
g29_perf("gov off")
g29_drive(3, {GP_A: (300, 300, 0, 1)})
check(g29_p() == 0 and lua.eval("storage.f3d_gov") is None and g29_fields(GP_A) == "nil,nil,nil,nil" and g29_gv() == "nil"
      and g29_lines() == [], "gov: gov off: no pressure, every s.gov_* field nil, no gv, no line")
g29_drive(500, {GP_A: (300, 300, 0, 1)})
check(g29_p() == 0, "gov: off: reports do nothing")
g29_perf("gov default")
g29_reset()

# Several clients: the lowest reading decides, and a joiner's first 10 s (at its own reported UPS) are not counted.
F.multiplayer = True
send({"t": "hello", "v": 1, "sid": g29_sids[GP_B], "w": 0}, port=GP_B)
tick(3)
F.take_sent()
joined = int(g.game.tick)
ch = g29_drive(270, {GP_A: (600, 600, 0, 1), GP_B: (300, 300, 0, 1)})
check(g29_p() == 0, f"gov: a joiner's first 10 s (300 ticks at 30.0 UPS) are not counted: {ch}")
ch = g29_drive(400, {GP_A: (600, 600, 0, 1), GP_B: (300, 300, 0, 1)})
check(ch and ch[0][1] == 1 and ch[0][0] - joined >= 300, f"gov: then the lowest of the clients decides (A is healthy): {ch}")
check(int(g.storage.f3d_extra[GP_B].gov_level) >= 1 and int(g.storage.f3d.gov_level) >= 1,
      "gov: every live client is served the level, each in its own state")
g29_reset()
ch = g29_drive(600, {GP_A: (600, 600, 0, 1), GP_B: (600, 600, 0, 1)})
check(g29_p() == 0, "gov: both clients healthy: no pressure")
# A client that is gone takes its report and first-seen tick with it.
send({"t": "bye"}, port=GP_B)
tick(3)
F.take_sent()
check(lua.eval("(function() local s = storage.f3d_extra[%d] or {} "
               "return s.gov_rep == nil and s.gov_seen == nil and s.gov_level == nil end)()" % GP_B),
      "gov: a client that said bye: no report, no first-seen tick")

# Leave the world as found.
g29_reset()
for _k in ("gov", "gov_max", "gov_keep"):
    g29_perf(_k + " default")
send({"t": "bye"})
tick(2)
F.multiplayer = was_mp29
g.storage.f3d_extra = lua.table()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(3)
take()

# gov_solo off (the default): one client's low reports raise nothing and it gets no gv: its own Hold 60 UPS governs.
g29_perf("gov_solo default")
gov_mod30 = g.package.loaded["scripts.gov"]
for _ in range(40):
    lua.execute("package.loaded['scripts.gov'].report({ u = 300, ul = 300, ld = 0, h = 1 })")
    tick(30)
solo_gv = lua.eval("package.loaded['scripts.gov'].gv()")
check(g.storage.f3d_gov is None and solo_gv is None and g.storage.f3d.gov_level is None
      and list(gov_mod30.report_line().values()) == [],
      f"gov: one client and gov_solo off (the default): no pressure, no gv, no status line (gv {solo_gv})")
g.storage.f3d.gov_rep = None
take()
