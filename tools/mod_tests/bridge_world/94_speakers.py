# Bridge test slice 94_speakers.py
# --- Programmable speakers (speakers.lua): `spks` and `al`'s `custom` -----------------------------------------------
# What the game's speaker plays while its circuit condition holds, and its alert, for a client whose hello says `spks`:
# a constant signal, a pulse of one tick, its pitch and volume from signals, "Stop playing sounds", no power, no wire, the
# playback modes by distance and surface, speakers there before the client, removed, set again, a song's 60 at once, what
# is said again (a resync, every 300 ticks), another surface, a fault in one, and the Alert overview's lines (`alov`).

fresh_world()
sk_ids = g.defines.wire_connector_id
sk_hello = {"t": "hello", "v": 1, "sid": "sk", "w": 1, "spks": 1}
SK_ALARM, SK_ALARM2 = ("base/sound/programmable-speaker/alarm-%d.ogg" % n for n in (1, 2))
SK_F3, SK_F3S = ("base/sound/programmable-speaker/piano1-%02d.ogg" % n for n in (1, 2))


def sk_signal(e, **signals):
    """The values on its red network (A=3), and which it was changed on; its condition holds while signal-A > 0."""
    F.signals[e] = lua.table_from({sk_ids.circuit_red: lua.table_from(
        [lua.table_from({"signal": lua.table_from({"type": "virtual", "name": "signal-" + n}), "count": v}) for n, v in signals.items()])})
    F.signals_changed[e] = lua.table_from({sk_ids.circuit_red: g.game.tick + 1})
    b = e.get_or_create_control_behavior()
    b.circuit_condition = lua.table_from({"comparator": ">", "constant": 0, "fulfilled": signals.get("A", 0) > 0,
                                          "first_signal": lua.table_from({"type": "virtual", "name": "signal-A"})})


def sk_set(e, circuit=None, alert=None, **params):
    """Its settings, as a window of Factorio's sets them: no event."""
    for field, values in (("parameters", params), ("alert_parameters", alert or {})):
        p = getattr(e, field)
        for k, v in values.items():
            p[k] = v
        setattr(e, field, p)
    b = e.get_or_create_control_behavior()
    p = b.circuit_parameters
    for k, v in (circuit or {}).items():
        p[k] = v
    b.circuit_parameters = p


sk_nets_n = [0]


def sk_spawn(x, y, built=True, **params):
    e = spawn("programmable-speaker", x, y, force="player")
    sk_nets_n[0] += 1  # (a network of its own: the game answers for a network, not for a speaker)
    F.networks[e] = lua.table_from({sk_ids.circuit_red: lua.table_from({"network_id": 100 + sk_nets_n[0]})})
    sk_signal(e)
    sk_set(e, **params)
    if built:
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return e


def sk_rows(msgs=None):
    return [r for m in of_type(take() if msgs is None else msgs, "spks") for r in to_py(m["l"]) or []]


def sk_short(rows):
    """[state, volume, file] of a row, whichever form it has."""
    return [r[1:2] + (r[8:] if len(r) == 10 else r[2:]) for r in rows]


def sk_on(msgs):
    return [sorted(to_py(m["on"]) or []) for m in of_type(msgs, "spks") if "on" in m]


def sk_custom(msgs):
    return [r for m in of_type(msgs, "al") for r in m["l"] or [] if r[0] == "custom"]


sk_a = sk_spawn(4.5, 4.5, built=False, alert={"show_alert": True, "alert_message": "Out of coal",
                                 "icon_signal_id": lua.table_from({"type": "item", "name": "coal"})})
send(sk_hello)
tick(90)
sk_u, sk_at = sk_a.unit_number, [fixed(4.5), fixed(4.5), 1]
sk_first = take()
check(sk_on(sk_first) == [[]] and not sk_rows(sk_first) and not sk_custom(sk_first),
      f"a speaker there before the client, its condition not met: the whole list, empty, no alert: {of_type(sk_first, 'spks')}")

# 1. A constant signal: one row as it begins, none while it goes on, one as it ends; its alert at once and 10 s after.
sk_signal(sk_a, A=5)
tick(1)
sk_msgs = take()
check(sk_rows(sk_msgs) == [[sk_u, 1, *sk_at, 0, 1, 200, 100, SK_ALARM]], f"it sounds the tick its signal is there: {sk_rows(sk_msgs)}")
tick(7)
sk_msgs += take()
check(sk_custom(sk_msgs)[:1] == [["custom", 1, [[*sk_at, "programmable-speaker", sk_u, "Out of coal", ["item", "coal"], 1]]]],
      f"its alert goes at once, with its message and icon: {sk_custom(sk_msgs)[:1]}")
tick(100)
check(not sk_rows(), "nothing more is said while it goes on")
sk_signal(sk_a, A=0)
tick(1)
check(sk_rows() == [[sk_u, 0]], "and one row as its condition no longer holds")
send(sk_hello)
tick(500)
send(sk_hello)
sk_still = sk_custom(take())
tick(200)
take()
tick(60)
check(sk_still and not sk_custom(take()), f"its alert stays 10 s after the last sound, not longer: {len(sk_still)}")
send(sk_hello)

# 2. Pulses of one tick (a song), and what a quiet speaker costs: one question a tick, a whole read every 15.
sk_counts = lua.eval('package.loaded["scripts.speakers"].counts')
sk_got = []
for sk_i in range(8):
    sk_signal(sk_a, A=sk_i % 2)
    tick(1)
    sk_got += [r[1] for r in sk_rows()]
check(sk_got == [1, 0, 1, 0, 1, 0, 1], f"every pulse of one tick is told, begun and ended: {sk_got}")
sk_signal(sk_a, A=0)
tick(5)
sk_whole = sk_counts.whole
tick(60)
check(sk_counts.whole - sk_whole <= 25, f"a quiet speaker is read whole only every so often: {sk_counts.whole - sk_whole} in 60 ticks")

take()
# The game's own word for a condition (`fulfilled`) may be the last tick's: a pulse counts all the same, on the ticks a
# speaker is read whole too. Begun again it is told in short: the client knows the rest.
sk_got = []
for sk_i in range(40):
    sk_signal(sk_a, A=sk_i % 2)
    sk_b = sk_a.get_control_behavior()
    sk_cond = sk_b.circuit_condition
    sk_cond.fulfilled = sk_i % 2 == 0
    sk_b.circuit_condition = sk_cond
    tick(1)
    sk_got += sk_rows()
check([r[1] for r in sk_got] == [1, 0] * 19 + [1] and all(len(r) == 3 for r in sk_got if r[1]), f"20 pulses against a late `fulfilled`: {sk_short(sk_got)}")
take()

# 3. The signal as pitch (1 the first note; a value with no note is silent) and as volume, polyphony, cut short.
sk_set(sk_a, circuit={"signal_value_is_pitch": True, "instrument_id": 1}, allow_polyphony=True, volume_controlled_by_signal=True,
       volume_signal_id=lua.table_from({"type": "virtual", "name": "signal-V"}))
F["raise"]("on_gui_closed", lua.table_from({"entity": sk_a, "gui_type": g.defines.gui_type.entity, "player_index": 1}))
sk_said = []
for sk_v in ({"A": 1, "V": 40}, {"A": 2, "V": 40}, {"A": 2, "V": 250}, {"A": 9, "V": 50}, {"A": 1, "V": 0}):
    sk_signal(sk_a, **sk_v)
    tick(2)
    sk_said += sk_rows()
check(sk_short(sk_said) == [[1, 40, SK_F3], [1, 40, SK_F3S], [1, 100], [0], [1, 0, SK_F3]] and sk_said[0][6] == 10,
      f"pitch and volume from the signals, clamped; no note, no sound: {sk_said}")
# Its alert goes with its sound: a pitch without a note shows none.
take()
sk_signal(sk_a, A=9, V=50)
send(sk_hello)
tick(620)
send(sk_hello)
take()
tick(60)
check(not sk_custom(take()), "no alert while its condition holds but the pitch has no note")
sk_signal(sk_a, A=1, V=0)
tick(7)
check(sk_custom(take()), "a note at volume 0 shows it")
sk_set(sk_a, circuit={"signal_value_is_pitch": False, "instrument_id": 0, "note_id": 1, "stop_playing_sounds": True},
       volume_controlled_by_signal=False, playback_volume=0.5)
sk_reads = g.package.loaded["scripts.speakers"].counts
sk_before = sk_reads.settings
tick(60)
sk_said = sk_short(sk_rows())
check(sk_said == [[1, 25, SK_ALARM2]], f"set with no event: read again in turn, the note's own volume (0.5) counted in: {sk_said}")
tick(240)
check(4 <= sk_reads.settings - sk_before <= 6 * len(g.storage.f3d.spks.order),
      f"with only a few speakers each one's settings are read once a second, not every fourth tick: {sk_reads.settings - sk_before} in 300 ticks")
sk_signal(sk_a, A=7)
tick(1)
sk_said = [r[1] for r in sk_rows()]
sk_signal(sk_a, A=0)
tick(1)
check(sk_said == [3] and sk_rows() == [[sk_u, 2]], f"Stop playing sounds: a changed signal cuts it short, as does its end: {sk_said}")

# 4. Without a wire or without power it is silent.
sk_signal(sk_a, A=1)
tick(1)
take()
sk_a.status = g.defines.entity_status.no_power
tick(16)
sk_off = sk_rows()
sk_a.status = g.defines.entity_status.working
tick(16)
sk_back = [r[1] for r in sk_rows()]
F.networks[sk_a] = None
tick(16)
check(sk_off == [[sk_u, 2]] and sk_back == [1] and sk_rows() == [[sk_u, 2]], f"silent without power and without a wire: {sk_off} {sk_back}")

# 5. Playback modes: local within its audible distance (80 tiles, and 32 more) of the focus, surface anywhere on it,
# universe anywhere; one out of hearing still shows its alert.
sk_set(sk_a, alert={"show_alert": False})
tick(60)
take()
sk_far = {m: sk_spawn(300.5, 4.5 + 4 * i, playback_mode=m, alert={"show_alert": True, "alert_message": m, "show_on_map": False})
          for i, m in enumerate(("local", "surface", "global"))}
for sk_e in sk_far.values():
    sk_signal(sk_e, A=1)
send(sk_hello)
tick(60)
sk_msgs = take()
sk_heard = {r[0]: r[5] for r in sk_rows(sk_msgs) if r[1]}
check(sk_heard == {sk_far["surface"].unit_number: 1, sk_far["global"].unit_number: 2}, f"300 tiles off: surface and universe only: {sk_heard}")
sk_said = sorted([e[5], e[6], e[7]] for r in sk_custom(sk_msgs)[-1:] for e in r[2])
check(sk_said == [["global", "", 0], ["local", "", 0], ["surface", "", 0]], f"each shows its alert, none on the map: {sk_said}")
send({"t": "focus", "x": fixed(290), "y": fixed(4), "r": 32})
tick(31)
check([r[0] for r in sk_rows()] == [sk_far["local"].unit_number], "and the local one as the view comes near")

# 6. Removed: off, cut short, its alert gone; built with an event: found without a search.
sk_gone = sk_far["global"].unit_number
sk_far["global"].destroy()
tick(31)
sk_said = sk_rows()
check(sk_said == [[sk_gone, 2]], f"one that goes stops: {sk_said}")
sk_blocks = sk_counts.blocks
sk_b = sk_spawn(291.5, 8.5)
sk_signal(sk_b, A=1)
tick(3)
check(sk_b.unit_number in [r[0] for r in sk_rows()] and sk_counts.blocks == sk_blocks, "one built is read at once, nothing searched")

# One mined and one placed by a script without an event: the count is the same, and it is found all the same.
sk_b.destroy()
sk_c = sk_spawn(291.5, 12.5, built=False)
sk_signal(sk_c, A=1)
send(sk_hello)
tick(130)
check(sk_c.unit_number in [r[0] for r in sk_rows()], "one placed without an event is found though the count stayed")

# What is on is said every 300 ticks, and again after a resync: an "off" or "on" lost on the way heals.
sk_all = sorted([sk_c.unit_number, sk_far["local"].unit_number, sk_far["surface"].unit_number])
tick(300)
sk_said = sk_on(take())
check(sk_said == [sk_all], f"every 300 ticks: {sk_said}")
send(sk_hello)
send({"t": "resync", "c": [[0, 0]]})
tick(2)
sk_msgs = take()
check(sk_on(sk_msgs) == [sk_all] and sorted(r[0] for r in sk_rows(sk_msgs)) == sk_all and all(len(r) == 10 for r in sk_rows(sk_msgs)),
      f"after a resync all of it: {of_type(sk_msgs, 'spks')}")

# 60 at once, each on for its own tick of a clock on one network (a song): every note is told, and the game is asked once a
# tick for the network, not 60 times. Read for the first time 8 a tick, they are not gone through again each tick.
sk_signal(sk_c, A=0)
sk_signal(sk_far["local"], A=0)
sk_signal(sk_far["surface"], A=0)
sk_chosen = sk_counts.chosen
sk_song = [sk_spawn(280.5 + i % 10, 20.5 + i // 10, playback_mode="global") for i in range(60)]
for sk_i, sk_e in enumerate(sk_song):
    F.networks[sk_e] = lua.table_from({sk_ids.circuit_red: lua.table_from({"network_id": 9})})
    sk_e.get_or_create_control_behavior().circuit_condition = lua.table_from({"comparator": "=", "constant": sk_i + 1, "fulfilled": False,
                                                                              "first_signal": lua.table_from({"type": "virtual", "name": "signal-A"})})
tick(12)
check(sk_counts.chosen - sk_chosen <= 3 * 70, f"60 new ones: gone through {sk_counts.chosen - sk_chosen} times in 12 ticks, not 60 x 12")
send(sk_hello)
tick(260)
take()
sk_asked, sk_wires, sk_heard = sk_counts.asked, F.signals_changed_asked, []
for sk_now in range(1, 61):
    sk_nets = lua.table_from({sk_ids.circuit_red: lua.table_from([lua.table_from({"signal": lua.table_from({"type": "virtual", "name": "signal-A"}), "count": sk_now})])})
    for sk_e in sk_song:
        F.signals[sk_e], F.signals_changed[sk_e] = sk_nets, lua.table_from({sk_ids.circuit_red: g.game.tick + 1})
        sk_e.get_or_create_control_behavior().circuit_condition = lua.table_from({
            "comparator": "=", "constant": to_py(sk_e.get_or_create_control_behavior().circuit_condition.constant),
            "fulfilled": to_py(sk_e.get_or_create_control_behavior().circuit_condition.constant) == sk_now,
            "first_signal": lua.table_from({"type": "virtual", "name": "signal-A"})})
    tick(1)
    sk_heard += [r[0] for r in sk_rows() if r[1] == 1 and r[0] in {e.unit_number for e in sk_song}]
check(sk_heard == [e.unit_number for e in sk_song], f"60 notes of one tick each: {len(sk_heard)} told, in order")
check(sk_counts.asked - sk_asked <= 60 * 6, f"asked per network: {sk_counts.asked - sk_asked} questions in 60 ticks for {60 + 4} speakers")
check(F.signals_changed_asked - sk_wires == sk_counts.asked - sk_asked,
      f"only the wire that has a network is asked: {F.signals_changed_asked - sk_wires} for {sk_counts.asked - sk_asked} questions")
# A green wire put on later is noticed with the next whole read (REFRESH ticks).
sk_nets = lua.table_from([lua.table_from({"signal": lua.table_from({"type": "virtual", "name": "signal-A"}), "count": 1})])
F.networks[sk_c] = lua.table_from({sk_ids.circuit_red: F.networks[sk_c][sk_ids.circuit_red],
                                   sk_ids.circuit_green: lua.table_from({"network_id": 11})})
F.signals[sk_c] = lua.table_from({sk_ids.circuit_green: sk_nets})
sk_c.get_or_create_control_behavior().circuit_condition.fulfilled = True
tick(16)
check([sk_c.unit_number, 1] in [r[:2] for r in sk_rows()], "a second wire put on later is heard within 16 ticks")
F.networks[sk_c] = lua.table_from({sk_ids.circuit_red: F.networks[sk_c][sk_ids.circuit_red]})
sk_signal(sk_c, A=0)
tick(16)
take()

# On another surface: what is heard on the old one only stops at once, the universe's goes on.
sk_uni = sk_spawn(292.5, 14.5, playback_mode="global")
sk_signal(sk_far["surface"], A=1)
sk_signal(sk_uni, A=1)
tick(3)
take()
F.make_surface(50, "sk-other")
lua.execute("storage.f3d.view_si, storage.f3d.view_from, storage.f3d.view_at = 50, 1, { x = 0, y = 0 }")
tick(2)
sk_msgs = take()
sk_said = sk_rows(sk_msgs)
check([sk_far["surface"].unit_number, 2] in sk_said and sk_uni.unit_number not in [r[0] for r in sk_said] and of_type(sk_msgs, "surface"),
      f"another surface: {sk_said}")
sk_kinds = [m["t"] for m in sk_msgs if m["t"] in ("surface", "spks")]
check(sk_kinds and sk_kinds[0] == "surface", f"told after its `surface`: {sk_kinds}")
lua.execute("storage.f3d.view_si, storage.f3d.view_from, storage.f3d.view_at = nil, nil, nil")
tick(3)
check([sk_far["surface"].unit_number, 1] in [r[:2] for r in sk_rows()], "and it is heard again on the way back")

# 150 whose condition is the game's to judge (Anything), on a circuit that changes every tick: 100 are read a tick, in turn,
# so all of them begin within a few ticks and none waits for good.
sk_wild = [sk_spawn(270.5 + i % 15, 40.5 + i // 15, playback_mode="global") for i in range(150)]
for sk_e in sk_wild:
    F.networks[sk_e] = lua.table_from({sk_ids.circuit_red: lua.table_from({"network_id": 11})})


def sk_wild_state(on):
    for e in sk_wild:
        F.signals_changed[e] = lua.table_from({sk_ids.circuit_red: g.game.tick + 1})
        e.get_or_create_control_behavior().circuit_condition = lua.table_from({
            "comparator": ">", "constant": 0, "fulfilled": on, "first_signal": lua.table_from({"type": "virtual", "name": "signal-anything"})})


sk_wild_state(False)
tick(25)
send(sk_hello)
tick(60)
take()
sk_begun = set()
for sk_i in range(6):
    sk_wild_state(True)
    tick(1)
    sk_begun |= {r[0] for r in sk_rows() if r[1] == 1}
check(sk_begun >= {e.unit_number for e in sk_wild}, f"150 with a wildcard on a restless circuit: {len(sk_begun)} begun in 6 ticks")

# More than are looked at every tick (here 20 of them): those of the rest that are on are, so their end is told at once;
# after a resync they are said at once too, whole; and what a message can't hold goes in several.
lua.execute("""
function F_set(fn, name, value, depth)
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then return false end
    if n == name then debug.setupvalue(fn, i, value) return true end
    if type(v) == "function" and (depth or 3) > 0 and F_set(v, name, value, (depth or 3) - 1) then return true end
  end
  return false
end""")
sk_mod = g.package.loaded["scripts.speakers"]
check(g.F_set(sk_mod.tick, "EVERY", 20) and g.F_set(sk_mod.tick, "PART_BYTES", 1000), "(the test's own limits)")
tick(31)
send(sk_hello)
tick(60)
sk_units = sorted(e.unit_number for e in sk_wild)
check(set(sk_units) <= set(int(u) for u in g.storage.f3d.spks.on.keys()) and len(g.storage.f3d.spks.slow) >= 130, "150 on, most of them looked at in turn")
take()
send({"t": "resync", "c": [[0, 0]]})
tick(2)
sk_msgs = of_type(take(), "spks")
sk_parts = [m for m in sk_msgs if "on" in m]
sk_whole = [r[0] for m in sk_msgs for r in to_py(m["l"]) if len(r) == 10 and r[1] == 1]
check(set(sk_units) <= set(sk_whole) and len(sk_msgs) > 3, f"after a resync all {len(sk_units)} whole with the next tick, in {len(sk_msgs)} messages")
check(len(sk_parts) > 1 and [(m["p"], m["ps"]) for m in sk_parts] == [(i + 1, len(sk_parts)) for i in range(len(sk_parts))]
      and set(sk_units) <= {u for m in sk_parts for u in m["on"]} and not any(to_py(m["l"]) for m in sk_parts),
      f"those that are on in parts: {[(m.get('p'), m.get('ps'), len(m['on'])) for m in sk_parts]}")
check(all(len(json.dumps(m)) < 4000 for m in sk_msgs), f"each within its size: {[len(json.dumps(m)) for m in sk_msgs]}")
sk_wild_state(False)
tick(4)
sk_ended = {r[0] for r in sk_rows() if r[1] in (0, 2)}
check(set(sk_units) <= sk_ended, f"and all ended within 4 ticks: {len(sk_ended)}")
check(g.F_set(sk_mod.tick, "EVERY", 400) and g.F_set(sk_mod.tick, "PART_BYTES", 40000), "(and back)")
for sk_e in sk_wild:
    sk_e.destroy()
tick(31)
send(sk_hello)
take()

# A fault in one (a mod's odd speaker) leaves that one out, once logged; the others go on.
sk_logs = lua.eval("(function() local n = { 0 } log = function(m) if tostring(m):find('speaker') then n[1] = n[1] + 1 end end return n end)()")
sk_odd = sk_spawn(293.5, 16.5, playback_mode="global", alert={"alert_message": "x"})
sk_odd.parameters = lua.table_from({"playback_mode": "global", "playback_volume": "loud"})
sk_signal(sk_odd, A=1)
sk_signal(sk_uni, A=0)
tick(30)
sk_signal(sk_uni, A=1)
tick(2)
check([sk_uni.unit_number, 1] in [r[:2] for r in sk_rows()] and sk_logs[1] == 1, f"a fault in one speaker: the rest sound, logged {sk_logs[1]} time(s)")

# A fault in the module itself: the client is told and /f3d-status keeps it, the list is taken back, and the rest of the alerts go on.
sk_barrier, sk_speakers = g.package.loaded["scripts.barrier"], g.package.loaded["scripts.speakers"]
sk_barrier.rethrow = False
sk_tick = sk_speakers.tick
sk_speakers.tick = lua.eval("function() error('speakers broken for a test') end")
tick(1)
sk_msgs = take()
sk_speakers.tick = sk_tick
check(any("speakers" in m and "broken for a test" in m for m in texts(sk_msgs)) and sk_on(sk_msgs)[-1:] == [[]] and g.storage.f3d.spks is None,
      f"a fault in the speakers is told to the client, and nothing sounds on: {texts(sk_msgs)}")
check(any("speakers" in str(line) for line in sk_barrier.report().values()) and int(g.storage.f3d.spks_wait) == int(g.game.tick) + 600,
      "it stays in /f3d-status, and the speakers rest")
tick(62)
check(of_type(take(), "al"), "the alerts go on")
sk_alerts0 = g.package.loaded["scripts.alerts"]
sk_step = sk_alerts0.step_overview
sk_alerts0.step_overview = lua.eval("function() error('overview broken for a test') end")
tick(1)
sk_alerts0.step_overview = sk_step
check(any("overview" in m for m in texts(take())), "and one in the alert overview")
for sk_name in ("speakers", "alert_overview"):
    sk_barrier.forget(sk_name)
sk_barrier.rethrow = True
g.storage.f3d.spks_wait = None
send(sk_hello)
tick(130)  # (all found again)
take()

# The Alert overview (`alov`): every kind on every surface, though `al` lists only the 40 nearest of a kind.
sk_alerts = g.package.loaded["scripts.alerts"]
sk_other = g.game.get_surface(50)
for sk_i in range(45):
    spawn("gun-turret", 2.5 + 3 * (sk_i % 9), 2.5 + 3 * (sk_i // 9), force="player")
for sk_i in range(3):
    sk_other.create_entity(lua.table_from({"name": "gun-turret", "position": {"x": 2.5 + 3 * sk_i, "y": 2.5}, "force": "player", "raise_built": True}, recursive=True))
sk_other.create_entity(lua.table_from({"name": "gun-turret", "position": {"x": 90.5, "y": 2.5}, "force": "player", "raise_built": True}, recursive=True))
sk_alerts.current()
send(sk_hello)
tick(70)  # (the turrets near the player come from the read once a second)
take()
send({"t": "alov"})
tick(4)
sk_over = of_type(take(), "alov")
sk_lines = [[r[1], r[2], r[5] != 0, r[6]] for m in sk_over for r in to_py(m["l"]) if r[0] == "no_ammo"]
check(len(sk_over) == 1 and sk_lines == [[1, 45, False, [["gun-turret", 45]]], [50, 3, False, [["gun-turret", 3]]], [50, 1, True, [["gun-turret", 1]]]],
      f"the overview: 45 turrets as one line, 3 and 1 on the other surface: {sk_lines}")
check(any(r[0] == "custom" and r[7] == "surface" for m in sk_over for r in to_py(m["l"])), "with the speakers' alerts and their message")
tick(5)
check(not of_type(take(), "alov"), "and only when asked")

# 7. Switched off (/f3d-perf speakers): the list empty and no alert; a client that doesn't ask gets neither.
g.storage.f3d_perf = lua.table_from({"speakers": False})
tick(61)
sk_msgs = take()
check(sk_on(sk_msgs)[:1] == [[]] and not sk_rows(sk_msgs) and not sk_custom(of_type(sk_msgs, "al")[-1:]),
      f"/f3d-perf speakers off: {of_type(sk_msgs, 'spks')}")
g.storage.f3d_perf = None
send({"t": "hello", "v": 1, "sid": "sk-old", "w": 1})
tick(90)
sk_msgs = take()
check(not of_type(sk_msgs, "spks") and not sk_custom(sk_msgs), "an older client: neither")
