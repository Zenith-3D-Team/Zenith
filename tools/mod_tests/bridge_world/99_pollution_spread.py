# Bridge test slice 99_pollution_spread.py
# --- No tick reads much of the map for the pollution (/f3d-perf pol_spread) ------------------------------------------
# The charted chunks round the square were listed anew each time all of them were told: every chunk of the surface asked
# in one tick, 18 to 26 ms on an old save. Here a map of 2,400 chunks, half of them charted, and everything the module asks
# the game counted for each of its ticks: listing and the square stay under a limit, what is told in the end is what was
# told before, and a player who joins half way through either goes on as the others.

fresh_world()
lua.execute("""
F_pol = { asked = 0, lists = 0, extra = {} }
local function counted(read)
  return setmetatable({}, { __index = function(_, k) F_pol.asked = F_pol.asked + 1 return read(k) end })
end
local function place(k)
  local x, y = k:match("^(-?%d+),(-?%d+)$")
  return tonumber(x), tonumber(y)
end
-- 60 x 40 chunks round the start; those with an even x are charted; amounts from the place, none on every third row.
F_pol.amount = function(x, y)
  local own = F_pol.extra[x .. "," .. y]
  if own then return own end
  if x < -30 or x > 29 or y < -20 or y > 19 or y % 3 == 0 then return 0 end
  return (x + 30) * 7 + (y + 20) + (F_pol.more or 0)
end
F.pollution = counted(function(k) return F_pol.amount(place(k)) end)
F.charted = counted(function(k)
  local x, y = place(k)
  return x % 2 == 0 and x >= -30 and x <= 29 and y >= -20 and y <= 19 or F_pol.extra[k] ~= nil
end)
game.surfaces[1].get_chunks = function()
  F_pol.lists = F_pol.lists + 1
  local x, y = -31, -20
  return function()
    x = x + 1
    if x > 29 then x, y = -30, y + 1 end
    if y > 19 then return nil end
    F_pol.asked = F_pol.asked + 1
    return { x = x, y = y, area = { left_top = { x = x * 32, y = y * 32 }, right_bottom = { x = x * 32 + 32, y = y * 32 + 32 } } }
  end
end
-- What the module keeps in a peer's storage, as text.
function F_pol.kept(st)
  local s = st.f3d
  return F_flatten({ job = s.pol_job or 0, sweep = s.pol_sweep or 0, last = s.pol_last or 0, budget = s.bud or 0 })
end
-- The module alone for n ticks: the most it asked the game in one, and in which (from 1).
function F_pol.run(n)
  local P, B, most, when = package.loaded["scripts.pollution"], package.loaded["scripts.budget"], 0, 0
  for i = 1, n do
    game.tick = game.tick + 1
    B.begin()
    F_pol.asked = 0
    P.tick()
    if F_pol.asked > most then most, when = F_pol.asked, i end
  end
  return most, when
end
""")
ps_hello = {"t": "hello", "v": 1, "sid": "pol", "w": 1}
ps_focus = {"t": "focus", "x": fixed(16), "y": fixed(16), "r": 128}
PS_LIMIT = 700  # what one tick may ask: the square's part, or a sweep with every chunk of its last run asked about


def ps_perf(cmd):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": cmd}))


def ps_told(msgs):
    """(the last square, {chunk: the amount told last outside it})."""
    square, rest = None, {}
    for m in msgs:
        if m["t"] == "pol":
            square = {k: v for k, v in m.items() if k not in ("k", "r")}
        elif m["t"] == "pols":
            check(len(m["l"]) <= 95 * 3, f"pol_spread: a `pols` stays under 96 chunks: {len(m['l']) // 3}")
            for i in range(0, len(m["l"]), 3):
                rest[(m["l"][i], m["l"][i + 1])] = m["l"][i + 2]
    return square, rest


def ps_round(on, ticks):
    """A client from its hello on: the most asked in its first tick and in the ticks after, what it was told."""
    send({"t": "bye"})
    tick(1)
    ps_perf(f"pol_spread {'on' if on else 'off'}")
    send(ps_hello)
    send(ps_focus)
    take()
    g.package.loaded["scripts.pollution"].reset()
    # The list the far view goes through: made whole when the first client needs it (session.lua drops it with the last
    # one), so once, by whichever of the two comes first.
    lists = int(g.F_pol.lists)
    g.package.loaded["scripts.lod"].chunk_list(g.game.surfaces[1])
    first = int(g.F_pol.run(1)[0])
    most, when = g.F_pol.run(ticks)
    lists = int(g.F_pol.lists) - lists
    check(lists == 1 if on else lists > 2, f"pol_spread {'on' if on else 'off'}: the map listed {lists} times in {ticks} ticks")
    return first, int(most), int(when), ps_told(take())


check(bool(g.package.loaded["scripts.perf"].on("pol_spread")), "pol_spread is on by default")
ps_off = ps_round(False, 5000)
check(ps_off[1] >= 2400, f"pol_spread off: the whole map is still asked in one tick, so this test sees it: {ps_off[:3]}")
ps_on = ps_round(True, 5000)
check(ps_on[1] <= PS_LIMIT, f"pol_spread: no tick after the first asks more than {PS_LIMIT} things: {ps_on[:3]}")
check(ps_on[3][0] is not None and ps_on[3][0] == ps_off[3][0] and len(ps_on[3][0]["l"]) == ps_on[3][0]["w"] ** 2,
      f"pol_spread: the square is the same, whole: {str(ps_on[3][0])[:120]} | {str(ps_off[3][0])[:120]}")
check(len(ps_on[3][1]) > 300 and ps_on[3][1] == ps_off[3][1],
      f"pol_spread: the same is told of the rest: {len(ps_on[3][1])} chunks, {len(ps_off[3][1])} before; "
      f"unlike {sorted(set(ps_on[3][1].items()) ^ set(ps_off[3][1].items()))[:6]}")
check(all(x % 2 == 0 for x, _ in ps_on[3][1]), "pol_spread: nothing of a chunk that isn't charted")

# Changes: within one round (2,400 chunks, up to 512 every 240 ticks) everything new is told, a chunk with none left as
# 0, one charted since without a new list; and nothing again of what stayed.
ps_lists = int(g.F_pol.lists)
g.F_pol.run(2400)
take()
g.F_pol.run(2400)
check(not of_type(take(), "pols"), "pol_spread: nothing is told again that stayed as it was")
g.F_pol.extra["-28,-17"] = 0
g.F_pol.extra["-26,-17"] = 999
g.F_pol.extra["45,3"] = 77
raise_event = F.handlers[g.defines.events.on_chunk_charted]
raise_event(lua.table_from({"surface_index": 1, "position": lua.table_from({"x": 45, "y": 3}), "force": g.game.forces.player,
                            "name": g.defines.events.on_chunk_charted, "tick": g.game.tick}))
take()
g.F_pol.run(2640)
ps_new = ps_told(take())[1]
check(ps_new == {(-28, -17): 0, (-26, -17): 999, (45, 3): 77}, f"pol_spread: each change is told once, within a round: {ps_new}")
check(int(g.F_pol.lists) == ps_lists, f"pol_spread: the map isn't listed again for it: {int(g.F_pol.lists) - ps_lists} times")

# Moving on while the square is read: it is finished where it was begun, the next follows it.
send({**ps_focus, "x": fixed(16 + 32 * 5)})
g.F_pol.run(1)
ps_job = g.storage.f3d.pol_job
check(ps_job is not None and len(ps_job.l) == 400, "pol_spread: a square takes several ticks")
send({**ps_focus, "x": fixed(16 + 32 * 10)})
take()
ps_most = int(g.F_pol.run(60)[0])
ps_squares = [(m["cx"] + m["w"] // 2, len(m["l"]) == m["w"] ** 2) for m in of_type(take(), "pol")]
check(ps_squares[:2] == [(5, True), (10, True)] and ps_most <= PS_LIMIT, f"pol_spread: both squares come whole, one after the other: {ps_squares}, {ps_most}")

# Off in the middle of one, and on again: as before, then from the start.
send({**ps_focus, "x": fixed(16)})
g.F_pol.run(1)
check(g.storage.f3d.pol_job is not None, "pol_spread: (a square begun)")
ps_perf("pol_spread off")
take()
g.F_pol.run(1)
check(g.storage.f3d.pol_job is None and [m["cx"] + m["w"] // 2 for m in of_type(take(), "pol")] == [0], "pol_spread off: the square in one tick again")
ps_perf("pol_spread default")
g.F_pol.run(300)
check(g.storage.f3d.pol_sweep.list is None, "pol_spread: the old list isn't kept")

# A player who joins in the middle of a square and of the sweep's round: the storage of both stays the same.
ps_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
ps_next, ps_pairs = g.next, g.pairs
lua.execute(ps_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
ps_a = g.F_load_peer(str(MOD / "control.lua"))
ps_handlers = F.handlers
F.handlers = ps_a.handlers
ps_a.on_load()
try:
    send(ps_hello)
    send(ps_focus)
    tick(300)
    send({**ps_focus, "x": fixed(16 + 32 * 6)})
    for _ in range(40):
        tick(1)
        if g.storage.f3d.pol_job is not None:
            break
    check(g.storage.f3d.pol_job is not None and int(g.storage.f3d.pol_sweep["at"]) > 1, "pol_spread: (a square and a round are under way)")
    F.take_sent()
    ps_b = g.F_load_peer(str(MOD / "control.lua"))
    ps_a.storage = g.storage
    ps_b.storage = g.F_deep_copy(g.storage)
    ps_b.on_load()
    ps_same = True
    for ps_step in range(700):
        if ps_step in (100, 220, 340, 460, 580):
            g.F_two_packet(ps_a, ps_b, json.dumps(ps_hello), CLIENT_PORT)
        if ps_step == 350:
            g.F_two_packet(ps_a, ps_b, json.dumps(ps_focus), CLIENT_PORT)
        g.F_pol.more = ps_step // 200
        g.F_two_tick(ps_a, ps_b)
        ps_same = g.F_pol.kept(ps_a.storage) == g.F_pol.kept(ps_b.storage)
        if not ps_same:
            break
    check(ps_same, f"pol_spread: a player who joined half way keeps the same storage: step {ps_step}")
    F.take_sent()
    g.storage = ps_a.storage
finally:
    F.handlers = ps_handlers
    g.next, g.pairs = ps_next, ps_pairs
