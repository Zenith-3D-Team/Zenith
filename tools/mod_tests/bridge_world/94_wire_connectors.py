# Bridge test slice 94: which connector each end of a wire is on (`extra.wn`), where a big pole's long wires
# end (`extra.wf`), and wires Factorio hides left out.

fresh_world()
say(b=1)
send({"t": "focus", "x": fixed(20), "y": fixed(20), "r": 64})
send({"t": "sub", "c": [[0, 0], [1, 0], [0, 1], [1, 1]]})
alive(4)
take()
wn_ids = g.defines.wire_connector_id
wn_world = g.package.loaded["scripts.world"]
wn_all = []


def wn_make(name, x, y, **more):
    e = spawn(name, x, y, force="player", **more)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    wn_all.append(e)
    return e


def wn_connect(a, ida, b, idb):
    check(a.get_wire_connector(ida, True).connect_to(b.get_wire_connector(idb, True)), "connect_to")


def wn_extra(e):
    """The record's extra, checked as a message's."""
    rec = to_py(wn_world.record(e))
    for problem in protocol.entity_record_problems(rec, "record"):
        check(False, problem)
    return rec[5] if len(rec) == 6 else {}


def wn_ends(e):
    return sorted(protocol.wire_ends(wn_extra(e)))


# An arithmetic combinator's green output fed back into its own input: listed twice, once from each side.
loop = wn_make("arithmetic-combinator", 20.5, 40.0)
wn_connect(loop, wn_ids.combinator_output_green, loop, wn_ids.combinator_input_green)
check(wn_ends(loop) == [["g", loop.unit_number, 0, 1], ["g", loop.unit_number, 1, 0]] and len(wn_extra(loop)["wn"]) == 2,
      f"a combinator wired to itself: {wn_extra(loop)}")

# A power switch between two poles: left and right; the poles say nothing.
switch = wn_make("power-switch", 24.0, 40.0)
left, right = wn_make("small-electric-pole", 22.5, 40.5), wn_make("small-electric-pole", 27.5, 40.5)
wn_connect(switch, wn_ids.power_switch_left_copper, left, wn_ids.pole_copper)
wn_connect(right, wn_ids.pole_copper, switch, wn_ids.power_switch_right_copper)
check(wn_ends(switch) == sorted([["w", left.unit_number, 0, 0], ["w", right.unit_number, 1, 0]]), f"a switch's two sides: {wn_extra(switch)}")
check(wn_extra(left) == {"w": [switch.unit_number]} and wn_extra(right) == {"w": [switch.unit_number]},
      f"a pole's record is as it was: {wn_extra(left)} {wn_extra(right)}")

# Output to input both ways between two combinators, in one colour: two wires, each end told apart.
one, two = wn_make("arithmetic-combinator", 30.5, 40.0), wn_make("arithmetic-combinator", 33.5, 40.0)
wn_connect(one, wn_ids.combinator_output_red, two, wn_ids.combinator_input_red)
wn_connect(two, wn_ids.combinator_output_red, one, wn_ids.combinator_input_red)
check(wn_ends(one) == [["r", two.unit_number, 0, 1], ["r", two.unit_number, 1, 0]]
      and wn_ends(two) == [["r", one.unit_number, 0, 1], ["r", one.unit_number, 1, 0]], f"both ways: {wn_extra(one)} {wn_extra(two)}")

# Poles and chests, wired to outputs too: only w, r and g, so their chunks stay byte for byte the same.
chests = [wn_make("wooden-chest", 20.5 + i, 44.5) for i in range(5)]
for chest in chests:
    wn_connect(chest, wn_ids.circuit_red, one, wn_ids.combinator_output_red)
check(all(wn_extra(c) == {"r": [one.unit_number]} for c in chests), f"chests on an output: {[wn_extra(c) for c in chests]}")

# A wire between radars (or a script's) is hidden in Factorio: not in the record.
F.connect(chests[0], chests[1], g.defines.wire_type.green, g.defines.wire_origin.radars)
F.connect(chests[0], chests[2], g.defines.wire_type.green, g.defines.wire_origin.script)
check("g" not in wn_extra(chests[0]) and "g" not in wn_extra(chests[1]) and "g" not in wn_extra(chests[2]), f"hidden wires: {wn_extra(chests[0])}")

# But it can switch a belt all the same: the belt is watched, though its record shows no wire.
belt = wn_make("transport-belt", 28.5, 44.5)
F.connect(belt, chests[3], g.defines.wire_type.red, g.defines.wire_origin.script)
check("r" not in wn_extra(belt) and g.storage.f3d.beltw and g.storage.f3d.beltw[belt.unit_number] is not None,
      f"a belt on a script's wire is watched: {wn_extra(belt)}")
F.connect(two, loop, g.defines.wire_type.green, g.defines.wire_origin.script)
check("g" not in wn_extra(two), f"a combinator's hidden wire: {wn_extra(two)}")

# A long wire into another chunk: a big pole says where it ends, a small one never, nor a short wire.
big, far = wn_make("big-electric-pole", 20.0, 50.0), wn_make("big-electric-pole", 50.0, 51.0)
near = wn_make("big-electric-pole", 25.0, 50.0)
wn_connect(big, wn_ids.pole_copper, near, wn_ids.pole_copper)
wn_connect(big, wn_ids.pole_copper, far, wn_ids.pole_copper)
big_id = to_py(wn_world.record(big))[1]
check(wn_extra(big).get("wf") == [3, 30 * 256, 256, big_id] and wn_extra(far).get("wf") == [0, -30 * 256, -256, big_id]
      and "wf" not in wn_extra(near), f"wf: {wn_extra(big)} {wn_extra(far)} {wn_extra(near)}")
small = wn_make("small-electric-pole", 20.5, 53.5)
wn_connect(small, wn_ids.circuit_red, far, wn_ids.circuit_red)
check("wf" not in wn_extra(small) and set(wn_extra(far).get("wf", [])[::4]) == {0, 1}, f"wf on the big pole's side only: {wn_extra(small)} {wn_extra(far)}")

# Moving a wire from the input to the output of the same pair is noticed by the wire look, once; both of the
# bridge's signatures agree, else the look would send every combinator again each round.
for _ in range(300):
    alive(1)
take()
sigs = g.storage.f3d.wire_sigs
wired = [loop, switch, left, right, one, two, big, far, near, small]
check(all(sigs[e.unit_number] == wn_world.wire_signature(e) for e in wired),
      f"the wire look's signature is world.wire_signature's: {[(sigs[e.unit_number], wn_world.wire_signature(e)) for e in wired]}")
one.get_wire_connector(wn_ids.combinator_output_red, False).disconnect_from(chests[0].get_wire_connector(wn_ids.circuit_red, False))
wn_connect(one, wn_ids.combinator_input_red, chests[0], wn_ids.circuit_red)
moved = []
for _ in range(600):
    alive(1)
    moved += [m["e"] for m in of_type(take(), "upd")]
check([e[0] for e in moved] == [one.unit_number] and ["r", chests[0].unit_number, 0, 0] in protocol.wire_ends(moved[0][5]),
      f"a wire moved to the other connector: the combinator is sent again, once: {moved}")

for e in wn_all:
    e.destroy()
alive(2)
take()

# Another team's pole in sight, wired to one out of it: where that one stands isn't told, until it is seen.
team_world()
wn_world = g.package.loaded["scripts.world"]  # (a new game: the module of the one before is another Lua's)
theirs, hidden_pole = (spawn("big-electric-pole", *team_at(c, 16.0, 16.0), force="red") for c in (TEAM_NEAR, TEAM_FAR))
wn_connect(theirs, wn_ids.pole_copper, hidden_pole, wn_ids.pole_copper)
team_stand(0, 0)
check(wn_extra(theirs) == {"w": [hidden_pole.unit_number]}, f"a pole out of sight isn't told: {wn_extra(theirs)}")
team_shown("player", True)
check(wn_extra(theirs).get("wf", [])[1:3] == [64 * 256, 64 * 256], f"in sight, it is: {wn_extra(theirs)}")
team_shown("player", False)
theirs.destroy()
hidden_pole.destroy()
tick(2)
take()
