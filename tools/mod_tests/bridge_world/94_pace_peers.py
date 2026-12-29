# Bridge test slice 94_pace_peers.py
# The same jobs in multiplayer: a player who joins has loaded storage and none of the modules' own values (caches of what a
# radar sees, kept a second). What the jobs write in storage must stay the same on both, tick by tick, in the 3D remote view
# too, as a radar loses its power and gets it back: scorch marks went by the kept statuses and the two drifted apart.

pp_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
fresh_world()
pp_next, pp_pairs = g.next, g.pairs
lua.execute(pp_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
lua.execute("""
-- The first leaf that differs, or nil.
function F_unlike(a, b)
  local x, y = F_flatten(a), F_flatten(b)
  if x == y then return nil end
  local i = 1
  while x:byte(i) == y:byte(i) do i = i + 1 end
  local from = math.max(1, i - 120)
  return "A " .. x:sub(from, i + 60) .. " | B " .. y:sub(from, i + 60)
end""")
pp_hello = {"t": "hello", "v": 1, "sid": "pp", "w": 1, "sk": 1, "skn": 1, "smk": 1, "cx": 1, "tv": 1, "dc": 1}
pp_a = g.F_load_peer(str(MOD / "control.lua"))
pp_handlers0 = F.handlers
F.handlers = pp_a.handlers
pp_a.on_load()

send({**pp_hello, "w": 0})
tick(6)
send(pp_hello)
tick(2)
pp_me = g.storage.f3d.puppet.position
pp_x, pp_y = math.floor(pp_me.x / 32) * 32 + 16 + 640, math.floor(pp_me.y / 32) * 32 + 16
pp_radar = spawn("radar", pp_x + 0.5, pp_y + 0.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": pp_radar}))
pp_biter = spawn("small-biter", pp_x + 8, pp_y + 8, force="enemy")
spawn("fire-sticker", pp_x + 8, pp_y + 8, target=pp_biter, time_to_live=5000)
pp_engine = spawn("steam-engine", pp_x + 14.5, pp_y + 6.5, force="player")
for pp_i in range(5):
    spawn("small-scorchmark-tintable", pp_x + 3 + pp_i, pp_y - 6)
    spawn("tree-01-stump", pp_x - 10 + pp_i, pp_y - 10)
pp_c = [math.floor(pp_x / 32), math.floor(pp_y / 32)]
pp_view = {"t": "focus", "x": fixed(pp_x), "y": fixed(pp_y), "r": 48, "rv": 1}
send(pp_view)
send({"t": "sub", "c": [pp_c, [pp_c[0] + 1, pp_c[1]]]})
for pp_i in range(240):
    if pp_i % 100 == 0:
        send(pp_hello)
    tick(1)
F.take_sent()
check(g.storage.f3d.remote_view is not None and len(list((g.storage.f3d.shots.marks or lua.table()).keys())) == 5, "the remote view sees the five marks by its radar")

pp_working, pp_dark = g.defines.entity_status.working, g.defines.entity_status.no_power

for pp_round in range(6):
    # The radar changes, and in that very tick a player joins: what the host kept says otherwise for up to a second.
    pp_radar.status = pp_dark if pp_round % 2 == 0 else pp_working
    spawn("small-scorchmark-tintable", pp_x + 3 + pp_round, pp_y - 9)
    pp_b = g.F_load_peer(str(MOD / "control.lua"))
    pp_a.storage = g.storage
    pp_b.storage = g.F_deep_copy(g.storage)
    pp_b.on_load()
    pp_unlike = g.F_unlike(pp_a.storage, pp_b.storage)
    check(pp_unlike is None, f"round {pp_round}: the joiner starts alike: {pp_unlike}")
    pp_packets = {
        0: pp_hello,
        20: {"t": "sub", "c": [[pp_c[0] + 1, pp_c[1]]]},
        25: {"t": "sub", "c": [pp_c, [pp_c[0] + 1, pp_c[1]]]},
        40: {"t": "resync", "full": 0, "c": [pp_c]},
        60: {**pp_view, "x": fixed(pp_x + 2)},
        75: pp_view,
        90: pp_hello,
    }
    pp_engine.energy_generated_last_tick = 1500 * (pp_round + 1)
    for pp_step in range(131):  # (odd, so each round begins on another phase)
        if pp_step in pp_packets:
            g.F_two_packet(pp_a, pp_b, json.dumps(pp_packets[pp_step]), CLIENT_PORT)
        g.F_two_tick(pp_a, pp_b)
        pp_unlike = g.F_unlike(pp_a.storage, pp_b.storage)
        if pp_unlike is not None:
            break
    F.take_sent()
    check(pp_unlike is None, f"round {pp_round} (radar {'off' if pp_round % 2 == 0 else 'on'}): the joiner's storage stays the host's: tick {pp_step}: {pp_unlike}")
    g.storage = pp_a.storage
    pp_marks = len(list((g.storage.f3d.shots.marks or lua.table()).keys()))
    check(pp_marks == (0 if pp_round % 2 == 0 else 5 + pp_round + 1), f"round {pp_round}: the marks told are those the radar sees: {pp_marks}")

# Back as 16_two_peer_determinism.py leaves it.
F.handlers = pp_handlers0
g.next, g.pairs = pp_next, pp_pairs
F.on_load()
F.take_sent()
