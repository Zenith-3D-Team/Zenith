# The bridge governor on the wire (gov.lua, docs/multiplayer/bridge-governor.md): the client's `ups` report reaches
# gov.report through real packets, `wb` carries `gv` for a client the bridge governs, /f3d-status shows the governor's
# line, a report is not input, and the moving-item cap follows the governor's s.gov_updates at both reads.
import re

GW_A = CLIENT_PORT
GW_B = CLIENT_PORT + 31
gw_sids = {GW_A: "gw-a", GW_B: "gw-b"}
GW_LINE = re.compile(
    r"^\[Zenith\] governor: pressure (\d+) of \d+ \(level \d, entity \d+, items \d+, updates \d+\); "
    r"lowest (\d+\.\d|-) UPS of \d+ reports; held \d+ raised \d+ lowered \d+$")


def gw_state(port):
    return "storage.f3d" if port == GW_A else "storage.f3d_extra[%d]" % port


def gw_p():
    return int(lua.eval("storage.f3d_gov and storage.f3d_gov.p or 0"))


def gw_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def gw_drive(n, rd):
    """n ticks; rd: {port: (u, ul, ld, h) or None}: each sends a hello keepalive every 20 ticks and a real `ups` packet
    every 30. Returns {port: [wb messages sent to it]}."""
    wbs = {}
    for _ in range(n):
        now = int(g.game.tick)
        for port, r in rd.items():
            if now % 20 == 0:
                send({"t": "hello", "v": 1, "sid": gw_sids[port], "w": 1}, port=port)
            if r and now % 30 == 5:
                send({"t": "ups", "u": r[0], "ul": r[1], "ld": r[2], "h": r[3]}, port=port)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                if isinstance(msg, dict) and msg.get("t") == "wb":
                    wbs.setdefault(item[1], []).append(msg)
    return wbs


def gw_rep(port):
    v = lua.eval("(function() local r = %s.gov_rep if not r then return 'nil' end "
                 "return r.u .. ',' .. r.ul .. ',' .. r.ld .. ',' .. r.h end)()" % gw_state(port))
    return str(v)


def gw_status():
    F.printed = lua.table()
    F.command(lua.table_from({"name": "f3d-status"}))
    return [str(p)[7:] for p in F.printed.values() if str(p).startswith("STDOUT ") and "governor:" in str(p)]


gw_was_mp = F.multiplayer
F.multiplayer = True
g.storage.f3d_extra = lua.table()
send({"t": "bye"})
tick(2)
send({"t": "hello", "v": 1, "sid": gw_sids[GW_A], "w": 0}, port=GW_A)
tick(3)
send({"t": "hello", "v": 1, "sid": gw_sids[GW_B], "w": 0}, port=GW_B)
tick(3)
F.take_sent()
lua.execute("""storage.f3d_gov = nil
  for _, s in ipairs(package.loaded["scripts.mp"].states()) do s.gov_rep = nil end""")
check(gw_rep(GW_A) == "nil" and gw_rep(GW_B) == "nil", "gov wire: two fresh clients, no report yet")

# A report is stored for the right client only, with its tick.
send({"t": "ups", "u": 500, "ul": 510, "ld": 0, "h": 1}, port=GW_A)
check(gw_rep(GW_A) == "500,510,0,1" and gw_rep(GW_B) == "nil",
      f"gov wire: a report is stored for its client only: {gw_rep(GW_A)} / {gw_rep(GW_B)}")
check(int(lua.eval("storage.f3d.gov_rep.tick")) == int(g.game.tick), "gov wire: the report carries the tick it came in")
send({"t": "ups", "u": 321, "ul": 330, "ld": 1, "h": 0}, port=GW_B)
check(gw_rep(GW_A) == "500,510,0,1" and gw_rep(GW_B) == "321,330,1,0",
      f"gov wire: the other client's report is its own: {gw_rep(GW_A)} / {gw_rep(GW_B)}")

# Bad values are clamped (whole numbers, 0-6000, flags 0/1) and nothing throws; the next report still works.
for bad, want in (
        ({"t": "ups", "u": 99999, "ul": -5, "ld": 7, "h": "x"}, "6000,0,1,0"),
        ({"t": "ups", "u": 12.7, "ul": "88", "ld": -3, "h": 1.9}, "12,88,0,1"),
        ({"t": "ups", "u": "abc", "ul": [1, 2], "ld": {"a": 1}, "h": None}, "0,0,0,0"),
        ({"t": "ups"}, "0,0,0,0")):
    send(bad, port=GW_B)
    check(gw_rep(GW_B) == want, f"gov wire: bad report {bad} clamps to {want}: {gw_rep(GW_B)}")
send({"t": "ups", "u": 400, "ul": 410, "ld": 0, "h": 1}, port=GW_B)
check(gw_rep(GW_B) == "400,410,0,1", "gov wire: a good report after the bad ones is stored")
lua.execute("storage.f3d_extra[%d].gov_rep = nil storage.f3d.gov_rep = nil" % GW_B)

# The joiners' first 600 ticks are not judged; let both pass them (keepalives only).
gw_drive(650, {GW_A: None, GW_B: None})
check(gw_p() == 0, "gov wire: no reports, no pressure")

# `wb` carries gv for a client that reports h 1 and none for one that reports h 0 or nothing.
wbs = gw_drive(200, {GW_A: (600, 600, 0, 1), GW_B: (600, 600, 0, 0)})
wa, wb_ = wbs.get(GW_A, []), wbs.get(GW_B, [])
check(len(wa) >= 2 and all("gv" in m for m in wa[-2:]), f"gov wire: wb carries gv for the client reporting h 1: {wa[-1:]}")
gv = wa[-1].get("gv") if wa else None
check(gv and len(gv) == 6 and all(isinstance(v, int) and v >= 0 for v in gv) and gv[0] == 0 and gv[1] == 16
      and gv[3:] == [0, 0, 0], f"gov wire: gv is the six whole numbers [p, p_max, level, entity, items, updates]: {gv}")
bad_wb = [protocol.problems(m) for m in wa if protocol.problems(m)]
check(not bad_wb, f"gov wire: the protocol accepts wb with gv: {bad_wb[:1]}")
check(len(wb_) >= 2 and not any("gv" in m for m in wb_), "gov wire: no gv for the client reporting h 0")
lua.execute("storage.f3d_extra[%d].gov_rep = nil" % GW_B)
wbs = gw_drive(130, {GW_A: None, GW_B: None})
check(wbs.get(GW_B) and not any("gv" in m for m in wbs[GW_B]), "gov wire: no gv for a client that never reported")
wbs = gw_drive(330, {GW_A: None, GW_B: None})
check(wbs.get(GW_A) and not any("gv" in m for m in wbs[GW_A][-1:]),
      "gov wire: no gv once a client's h 1 report is 300 ticks old")
check(len(gw_status()) == 1, "gov wire: the governor line shows while a report was seen, fresh or not")
lua.execute("for _, s in ipairs(package.loaded['scripts.mp'].states()) do s.gov_rep = nil end")
check(gw_status() == [], "gov wire: no governor line when no report was seen")

# A report is not input: it does not wake an idle client; a walk does.
lua.execute("storage.f3d.last_input = nil")
send({"t": "ups", "u": 600, "ul": 600, "ld": 0, "h": 1}, port=GW_A)
check(lua.eval("storage.f3d.last_input") is None, "gov wire: a ups report is not input (mp_idle's last_input untouched)")
send({"t": "walk", "d": 4}, port=GW_A)
check(lua.eval("storage.f3d.last_input") is not None, "gov wire: a walk is input")
send({"t": "walk", "d": 0}, port=GW_A)

# Reports low for long enough raise the pressure; /f3d-status shows the contract's line; gv follows.
t0 = int(g.game.tick)
wbs = gw_drive(500, {GW_A: (300, 300, 0, 1), GW_B: None})
check(gw_p() >= 1, f"gov wire: reports of 30.0 UPS for 500 ticks raise the pressure: {gw_p()} from tick {t0}")
lines = gw_status()
m = GW_LINE.match(lines[0]) if len(lines) == 1 else None
check(m is not None and int(m.group(1)) == gw_p() and m.group(2) == "30.0",
      f"gov wire: /f3d-status shows the contract's line: {lines}")
gva = [m_["gv"] for m_ in wbs.get(GW_A, []) if "gv" in m_]
check(gva and 0 <= gw_p() - gva[-1][0] <= 1 and gva[-1][1] == 16, f"gov wire: gv follows the pressure: {gva[-1:]} (p {gw_p()})")
check(not any("gv" in m_ for m_ in wbs.get(GW_B, [])), "gov wire: the client that has not reported is not told")


# The moving-item cap: belt_sim_options.cap (bfar m) follows s.gov_updates; with none it gives what it gave.
def gw_caps():
    """belt_sim_options.cap(6000) for bi_cap unset, 200, 5000 and -1 (Unlimited)."""
    out = []
    for bi in ("nil", "200", "5000", "-1"):
        lua.execute("storage.f3d.bi_cap = " + bi)
        v = lua.eval('package.loaded["scripts.belt_sim_options"].cap(6000)')
        out.append("inf" if v == float("inf") else int(v))
    lua.execute("storage.f3d.bi_cap = nil")
    return out


F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "full_area off"}))
gw_perf("gov off")
tick(2)
F.take_sent()
plain = gw_caps()
check(plain == [6000, 200, 5000, "inf"], f"gov wire: belt_sim_options.cap with no governor cap is as before: {plain}")
lua.execute("storage.f3d.gov_updates = 3000")
check(gw_caps() == [3000, 200, 3000, 3000], f"gov wire: belt_sim_options.cap follows s.gov_updates (3000): {gw_caps()}")
lua.execute("storage.f3d.gov_updates = nil")
check(gw_caps() == plain, "gov wire: and goes back with it")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "full_area on"}))

# belt_items' read goes through mp.item_cap too: a recorder in its place sees the caller, what it asked and what it got,
# with the governor's cap served (step 5, set to 40 here) and without it.
gw_perf("gov default")
gw_belts = []
for gw_i in range(8):
    gw_b = spawn("transport-belt", 700.5 + gw_i, 700.5, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": gw_b}))
    F.put_on_belt(gw_b, 1, "iron-plate", 0.25, 9000 + gw_i)
    gw_belts.append(gw_b)
send({"t": "focus", "x": fixed(704.0), "y": fixed(700.5), "r": 64}, port=GW_A)
send({"t": "sub", "c": [[21, 21], [22, 21]]}, port=GW_A)
lua.execute("""
  gw_calls = {}
  local mp = package.loaded["scripts.mp"]
  gw_real_cap = mp.item_cap
  mp.item_cap = function(n)
    local r = gw_real_cap(n)
    local src = debug.getinfo(2, "S").short_src
    if src:find("belt_items", 1, true) then
      gw_calls[#gw_calls + 1] = tostring(n) .. ">" .. tostring(r)
    end
    return r
  end""")


def gw_bi_calls(gov_cap, m):
    send({"t": "bfar", "r": 0, "n": 64, "m": m}, port=GW_A)
    if gov_cap:
        lua.execute("storage.f3d_gov = { p = 5, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                    "last_rep = game.tick, since = game.tick } package.loaded['scripts.gov'].STEPS[5].updates = %d" % gov_cap)
    else:
        lua.execute("storage.f3d_gov = nil")
    lua.execute("gw_calls = {}")
    for _ in range(120):
        if int(g.game.tick) % 20 == 0:
            send({"t": "hello", "v": 1, "sid": gw_sids[GW_A], "w": 1}, port=GW_A)
            send({"t": "hello", "v": 1, "sid": gw_sids[GW_B], "w": 1}, port=GW_B)
        tick(1)
        F.take_sent()
    got = {str(v) for v in lua.eval("gw_calls").values()}
    return got


gw_none = gw_bi_calls(0, 0), gw_bi_calls(0, 300), gw_bi_calls(0, 6000)
gw_cap = gw_bi_calls(40, 0), gw_bi_calls(40, 300), gw_bi_calls(40, 6000)
# (The 6000 entries are the other client's, which asked for nothing: the mod's own cap.)
check(gw_none == ({"-1>-1", "6000>6000"}, {"300>300", "6000>6000"}, {"6000>6000"}),
      f"gov wire: belt_items' read gets the client's cap unchanged without the governor's (Unlimited, 300, 6000): {gw_none}")
check(gw_cap == ({"-1>40", "6000>40"}, {"300>40", "6000>40"}, {"6000>40"}),
      f"gov wire: belt_items' read follows the governor's cap (40): {gw_cap}")
lua.execute("""package.loaded["scripts.mp"].item_cap = gw_real_cap gw_calls, gw_real_cap = nil, nil
  storage.f3d_gov = nil package.loaded["scripts.gov"].STEPS[5].updates = 3000""")
send({"t": "bfar", "r": 0}, port=GW_A)
for b in gw_belts:
    b.destroy()

# gov off restores everything: nothing served, no gv, no line; a report is still stored but acts on nothing.
gw_perf("gov default")
lua.execute("storage.f3d_gov = { p = 5, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
            "last_rep = game.tick, since = game.tick }")
tick(1)
F.take_sent()
check(lua.eval("storage.f3d.gov_updates") == 3000, "gov wire: the pressure at step 5 serves a 3000-item cap")
gw_perf("gov off")
wbs = gw_drive(130, {GW_A: (300, 300, 0, 1)})
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "full_area off"}))
gw_off = [gw_p(), lua.eval("storage.f3d_gov"), lua.eval("storage.f3d.gov_updates"), [m_.get("gv") for m_ in wbs.get(GW_A, [])][-2:],
          gw_status(), gw_caps()]
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "full_area on"}))
check(gw_off == [0, None, None, [None, None], [], plain],
      f"gov wire: gov off: no pressure, no cap, no gv, no line, the reads as before: {gw_off}")

# Leave the world as found.
gw_perf("gov default")
lua.execute("""storage.f3d_gov = nil
  for _, s in ipairs(package.loaded["scripts.mp"].states()) do s.gov_rep = nil end""")
send({"t": "bye"}, port=GW_B)
send({"t": "bye"})
tick(2)
F.multiplayer = gw_was_mp
g.storage.f3d_extra = lua.table()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(3)
take()
