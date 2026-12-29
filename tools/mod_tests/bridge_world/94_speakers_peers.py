# Bridge test slice 94_speakers_peers.py
# --- Programmable speakers and the Alert overview in multiplayer: two clients, and a player who joins ----------------
# A peer that has just joined has loaded storage and none of the modules' own values (as 16_two_peer_determinism.py, whose
# helpers these are). Joined in the middle of the search for speakers, of the choice which are looked at, and of an
# overview's gathering, its storage must stay the same as the others', tick by tick, while speakers go on and off,
# clients ask, walk and resync, and alerts expire. The two clients look at different places of different surfaces.

sp_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
fresh_world()
sp_next, sp_pairs = g.next, g.pairs
lua.execute(sp_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
lua.execute("""
-- Sets a local that `fn` reaches (a limit, so a job lasts some ticks here).
function F_set(fn, name, value, depth)
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then return false end
    if n == name then debug.setupvalue(fn, i, value) return true end
    if type(v) == "function" and (depth or 3) > 0 and F_set(v, name, value, (depth or 3) - 1) then return true end
  end
  return false
end
-- The first leaf that differs, or nil.
function F_unlike(a, b)
  local x, y = F_flatten(a), F_flatten(b)
  if x == y then return nil end
  local i = 1
  while x:byte(i) == y:byte(i) do i = i + 1 end
  local from = math.max(1, i - 120)
  return "A " .. x:sub(from, i + 60) .. " | B " .. y:sub(from, i + 60)
end""")
sp_ids = g.defines.wire_connector_id
sp_port2 = CLIENT_PORT + 13
sp_hello = {"t": "hello", "v": 1, "sid": "sp-a", "w": 1, "spks": 1}
sp_hello2 = {**sp_hello, "sid": "sp-b"}


def sp_peer():
    p = g.F_load_peer(str(MOD / "control.lua"))
    # Small enough that a choice lasts several ticks and an overview many.
    check(g.F_set(p.loaded["scripts.speakers"].tick, "CHOOSE_A_TICK", 7) and g.F_set(p.loaded["scripts.alerts"].step_overview, "OVERVIEW_A_TICK", 4),
          "(the test's own limits)")
    return p


sp_a = sp_peer()
sp_handlers0 = F.handlers
F.handlers = sp_a.handlers
sp_a.on_load()
sp_other = F.make_surface(50, "sp-other")
sp_all = []


def sp_put(surface, x, y, i):
    e = surface.create_entity(lua.table_from({"name": "programmable-speaker", "position": {"x": x, "y": y}, "force": "player"}, recursive=True))
    F.networks[e] = lua.table_from({sp_ids.circuit_red: lua.table_from({"network_id": 7 + i % 3})})
    p = e.parameters
    p.playback_mode = ("local", "surface", "global")[i % 3]
    e.parameters = p
    a = e.alert_parameters
    a.show_alert, a.alert_message = i % 2 == 0, f"speaker {i % 4}"
    e.alert_parameters = a
    e.get_or_create_control_behavior().circuit_condition = lua.table_from({
        "comparator": "=", "constant": i % 5, "fulfilled": False,
        "first_signal": lua.table_from({"type": "virtual", "name": "signal-A" if i % 7 else "signal-anything"})})
    sp_all.append(e)
    return e


def sp_clock():
    """Every network's signal is another each tick, so each plain speaker is on one tick in five."""
    now = int(g.game.tick) + 1
    sig = lua.table_from({sp_ids.circuit_red: lua.table_from([lua.table_from({
        "signal": lua.table_from({"type": "virtual", "name": "signal-A"}), "count": now % 5})])})
    for i, e in enumerate(sp_all):
        if e.valid:
            F.signals[e], F.signals_changed[e] = sig, lua.table_from({sp_ids.circuit_red: now})
            if i % 7 == 0:
                b = e.get_control_behavior()
                c = b.circuit_condition
                c.fulfilled = now // 20 % 2 == 0
                b.circuit_condition = c


def sp_alone(until, most):
    """Peer A alone until `until()`; whether it came."""
    for _ in range(most):
        if until():
            return True
        sp_clock()
        if int(g.game.tick) % 100 == 0:
            send(sp_hello)
            send(sp_hello2, port=sp_port2)
        tick(1)
    return False


def sp_together(name, ticks, packets=None):
    """A player joins now (peer B); both go on for `ticks`, with the packets at their steps. The first difference."""
    F.take_sent()
    b = sp_peer()
    sp_a.storage = g.storage
    b.storage = g.F_deep_copy(g.storage)
    b.on_load()
    unlike = g.F_unlike(sp_a.storage, b.storage)
    check(unlike is None, f"{name}: the joiner starts alike: {unlike}")
    for step in range(ticks):
        sp_clock()
        if int(g.game.tick) % 100 == 0:
            g.F_two_packet(sp_a, b, json.dumps(sp_hello), CLIENT_PORT)
            g.F_two_packet(sp_a, b, json.dumps(sp_hello2), sp_port2)
        for msg, port in (packets or {}).get(step, ()):
            g.F_two_packet(sp_a, b, json.dumps(msg), port)
        g.F_two_tick(sp_a, b)
        unlike = g.F_unlike(sp_a.storage, b.storage)
        if unlike is not None:
            break
    F.take_sent()
    check(unlike is None, f"{name}: the joiner's storage stays the host's for {ticks} ticks: tick {step}: {unlike}")
    g.storage = sp_a.storage


# 40 speakers no event tells of: some near, some rings away, some on the other surface.
for sp_i in range(40):
    if sp_i % 4 == 3:
        sp_put(sp_other, 10.5 + 9 * sp_i, 20.5, sp_i)
    elif sp_i == 38:
        sp_put(F.surface, 800.5, -700.5, sp_i)
    else:
        sp_put(F.surface, 4.5 + 5 * (sp_i % 8), 4.5 + 5 * (sp_i // 8), sp_i)
send({**sp_hello, "w": 0})
send({**sp_hello2, "w": 0}, port=sp_port2)
sp_walk = {5: [({"t": "focus", "x": fixed(200), "y": fixed(5), "r": 32}, CLIENT_PORT)],
           40: [({"t": "resync", "c": [[0, 0]]}, sp_port2)],
           70: [({"t": "focus", "x": fixed(5), "y": fixed(5), "r": 32}, CLIENT_PORT), ({"t": "alov"}, sp_port2)]}

# 1. In the middle of the search.
sp_there = sp_alone(lambda: g.storage.f3d.spks is not None and g.storage.f3d.spks.scan is not None and g.storage.f3d.spks.n > 0
                    and g.storage.f3d.spks.scan.j > 2, 200)
check(sp_there, "a search is going on")
sp_together("in a search", 130, sp_walk)

check(sp_alone(lambda: all(s.spks is not None and s.spks.n == 40 for s in (g.storage.f3d, g.storage.f3d_extra[sp_port2])), 1500),
      "both clients' searches find all 40, on both surfaces")

# 2. In the middle of a choice, the second client on another surface.
lua.execute(f"local s = storage.f3d_extra[{sp_port2}] s.view_si, s.view_from, s.view_at = 50, 1, {{ x = 40, y = 20 }}")
sp_there = sp_alone(lambda: g.storage.f3d.spks.pick is not None and g.storage.f3d.spks.pick.i > 8, 200)
check(sp_there, "a choice is going on")
sp_together("in a choice", 130, sp_walk)
sp_s2 = g.storage.f3d_extra[sp_port2]
check(int(sp_s2.surface_index) == 50 and int(g.storage.f3d.surface_index) == 1 and int(sp_s2.spks.n) == int(g.storage.f3d.spks.n) == 40,
      "two clients, two surfaces, each its own list of all 40")

# 3. In the middle of an overview, while alerts it holds expire: its job is the module's own, so it may only look.
sp_now = int(g.game.tick)
lua.execute(f"""
storage.f3d.al = storage.f3d.al or {{ destroyed = {{}}, attack = {{}}, fire = {{}}, hurt = {{}} }}
local al = storage.f3d.al
for i = 1, 60 do
  al.destroyed["gone" .. i] = {{ t = {sp_now} - 30 * 60 + 2 + i % 12, e = {{ 256 * i, 0, 1, "stone-wall", 0 }} }}
  al.attack["hit" .. i] = {{ t = {sp_now} - 5 * 60 + 2 + i % 12, e = {{ 256 * i, 0, 1, "stone-wall", 0 }} }}
end""")
F.take_sent()
send({"t": "alov"})
sp_clock()
tick(2)
check(not any(m.get("t") == "alov" for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item))), "an overview is being gathered")
sp_together("in an overview", 150, {step: [({"t": "alov"}, CLIENT_PORT)] for step in range(0, 150, 10)})

# 4. Speakers gone, new ones and a fault meanwhile.
sp_there = sp_alone(lambda: g.storage.f3d.spks.pick is not None, 200)
sp_all[0].destroy()
sp_all[5].destroy()
sp_put(F.surface, 60.5, 60.5, 41)
sp_odd = sp_put(F.surface, 62.5, 60.5, 42)
sp_odd.parameters = lua.table_from({"playback_mode": "global", "playback_volume": "loud"})
sp_together("speakers gone and new", 200, sp_walk)

# Back as 16_two_peer_determinism.py leaves it.
F.handlers = sp_handlers0
g.next, g.pairs = sp_next, sp_pairs
F.on_load()
F.take_sent()
