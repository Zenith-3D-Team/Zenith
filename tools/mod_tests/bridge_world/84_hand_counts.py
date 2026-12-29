# Bridge test slice 84_hand_counts.py
# How many items a hand's take records say (`hsw` kind 2, belt_sim_hand.lua M.acted; `/f3d-bs hand_held`): what the hand holds now
# less what it held at the look before, whatever it puts into. A hand that filled a chest or a machine said its whole hand again at every
# look within a swing (8, then 12, for 12), and the client took 20 off the belt. Against real Factorio: tools/belt_live/hand_sums.py.

HC_X, HC_Y = 700.5, 700.5


def hc_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def hc_run(into, steps, held=True):
    """A hand over a belt, put into `into`; steps: (where, item, count), each stood for 40 ticks. The counts its take records say."""
    fresh_world()
    hc_opt("hand_puts on")
    hc_opt("hand_held " + ("on" if held else "off"))
    belt = spawn("transport-belt", HC_X, HC_Y, force="player", direction=4)
    ins = spawn("bulk-inserter", HC_X, HC_Y + 1, force="player")
    to = {"chest": "wooden-chest", "machine": "assembling-machine-1", "belt": "transport-belt", "ground": None}[into]
    target = spawn(to, HC_X, HC_Y + (3 if into == "machine" else 2), force="player") if to else None
    ins.pickup_target, ins.drop_target = belt, target
    ins.pickup_position = lua.table_from({"x": HC_X, "y": HC_Y})
    ins.drop_position = lua.table_from({"x": HC_X, "y": HC_Y + 2.2})
    ins.inserter_stack_size_override = 12
    ins.status = g.defines.entity_status.working
    F.set_hand(ins, HC_X, HC_Y, None)
    F.put_on_belt(belt, 2, "iron-plate", 0.5, 95001)
    for e in (belt, target, ins):
        if e:
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    hello = {"t": "hello", "v": 1, "sid": "hand-counts", "w": 0, "z": 0, "bl": 1, "bs": 1, "hp": 1}
    view = [{"t": "focus", "x": fixed(HC_X), "y": fixed(HC_Y), "r": 64}, {"t": "bfar", "r": 0, "n": 48, "m": 0}]
    for m in (hello, *view):
        send(m)
    hello["w"] = 1
    for _ in range(30):
        tick(1)
    send(hello)
    for _ in range(170):
        tick(1)
    take()
    said = []
    for where, item, count in steps:
        if where == "load":
            F.on_load()
            continue
        if where == "stack":
            ins.inserter_stack_size_override = count
            continue
        F.set_hand(ins, HC_X, HC_Y if where == "pick" else HC_Y + 2.2, item, count)
        send(hello)
        for _ in range(40):
            tick(1)
            for m in of_type(take(), "hsw"):
                l = m["l"]
                said += [int(l[i + 4]) for i in range(0, len(l), 11) if l[i] == 2 and l[i + 1] == ins.unit_number]
    return said


HC_I, HC_C = "iron-plate", "copper-plate"
hc_two = [("pick", HC_I, 1), ("pick", HC_I, 4), ("drop", None, 0), ("pick", HC_I, 8), ("pick", HC_I, 12), ("drop", None, 0)]
for hc_into in ("chest", "machine", "belt"):
    hc_got = hc_run(hc_into, hc_two)
    check(hc_got == [1, 3, 8, 4], f"hand counts, into a {hc_into}: two swings of 4 and 12 in four looks say 1, 3, 8, 4 (got {hc_got})")
hc_got = hc_run("chest", hc_two, held=False)
check(hc_got == [1, 4, 8, 12], f"hand counts, hand_held off: the whole hand at every look, as before (got {hc_got})")
hc_got = hc_run("ground", [("pick", HC_I, 2), ("pick", HC_I, 4), ("drop", HC_I, 3), ("drop", HC_I, 2), ("drop", None, 0), ("pick", HC_I, 4)])
check(hc_got == [2, 2, 4], f"hand counts, onto the ground, one by one: a put is no take (got {hc_got})")
for hc_into in ("chest", "belt"):
    hc_got = hc_run(hc_into, [("pick", HC_I, 12), ("pick", HC_I, 4), ("pick", HC_I, 12), ("drop", None, 0)])
    check(hc_got == [12, 4, 8], f"hand counts, into a {hc_into}: put down and filled again between two looks, 12, 4, 8 (got {hc_got})")
hc_got = hc_run("machine", [("pick", HC_I, 4), ("pick", HC_C, 12), ("drop", HC_C, 5), ("drop", None, 0)])
check(hc_got == [4, 12], f"hand counts: another item in the hand is a new swing, a part put into a machine no take (got {hc_got})")
hc_got = hc_run("chest", [("stack", None, 2), ("pick", HC_I, 2), ("stack", None, 12), ("pick", HC_I, 12), ("drop", None, 0)])
check(hc_got == [2, 10], f"hand counts: the stack bonus raised in the middle of a swing (got {hc_got})")
hc_got = hc_run("chest", [("pick", HC_I, 8), ("load", None, 0), ("pick", HC_I, 12), ("drop", None, 0)])
check(hc_got == [8, 4], f"hand counts: the save loaded in the middle of a swing (got {hc_got})")
