# Bridge test slice 95_planner_filter_update.py
# "Depleted mining drills only" on a deconstruction planner is the bridge's own (Factorio drops it from the string),
# kept by the planner's item number. An update of the bridge forgot it, and the next drag marked the whole field.

import json as pf_json

fresh_world()
send({"t": "hello", "v": 1, "sid": "pf", "w": 1})
send({"t": "hello", "v": 1, "sid": "pf-b", "w": 0}, port=PORT_B)
tick(30)
F.take_sent()
pf_filter = "0J" + pf_json.dumps({"deconstruction_planner": {"item": "deconstruction-planner", "version": 1,
                                                          "settings": {"zenith_depleted_drills": True}}})
pf_me = g.storage.f3d.puppet
pf_other = g.storage.f3d_extra[PORT_B].puppet
pf_empty = spawn("electric-mining-drill", 8.5, 0.5, force="player")  # nothing under it
pf_chest = spawn("wooden-chest", 14.5, 0.5, force="player")
F.charted["0,0"] = True  # planners want charted ground
pf_area = {"x1": fixed(4), "y1": fixed(-3), "x2": fixed(17), "y2": fixed(4)}


def pf_marks(slot, port=CLIENT_PORT):
    """What a drag with the planner in that slot marks: (the empty drill, the chest)."""
    send({"t": "decon", "i": slot, "cancel": 0, **pf_area}, port=port)
    tick(2)
    got = (F.decon_marks[pf_empty] is True, F.decon_marks[pf_chest] is True)
    for e in (pf_empty, pf_chest):
        if F.decon_marks[e]:
            e.cancel_deconstruction("player")
    F.take_sent()
    return got


def pf_update(old, new):
    F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": old, "new_version": new}}}, recursive=True))
    tick(5)
    send({"t": "hello", "v": 1, "sid": "pf", "w": 1})
    send({"t": "hello", "v": 1, "sid": "pf-b", "w": 0}, port=PORT_B)
    tick(30)
    F.take_sent()


# As 0.3.3 left it: two players' planners, each noted in its own client's state.
for port, slot in ((CLIENT_PORT, 20), (PORT_B, 21)):
    send({"t": "bp_set", "q": 1, "i": slot, "s": pf_filter}, port=port)
tick(2)
F.take_sent()
pf_no = pf_me.get_main_inventory()[20].item_number
pf_no_b = pf_other.get_main_inventory()[21].item_number
check(pf_marks(20) == (True, False), "planner filter: it marks only the drill with nothing left to mine")
g.storage.f3d_depleted = None
g.storage.f3d.depleted_planners = lua.table_from({pf_no: True})
g.storage.f3d_extra[PORT_B].depleted_planners = lua.table_from({pf_no_b: True})
pf_update("0.3.3", "0.3.4")
check(pf_marks(20) == (True, False), "planner filter: after an update of the bridge it still does")
check(pf_marks(21, PORT_B) == (True, False), "planner filter: and so does the second player's")
pf_update("0.3.4", "0.3.5")
check(pf_marks(20) == (True, False), "planner filter: and after the next update")

# Another player's hands: the same planner, the same filter.
pf_main_b = pf_other.get_main_inventory()
pf_main_b[25].swap_stack(pf_me.get_main_inventory()[20])
check(pf_marks(25, PORT_B) == (True, False), "planner filter: given to another player it keeps it")

# Written again without it, it is an ordinary planner, also after an update.
send({"t": "bp_set", "q": 2, "i": 25, "s": pf_filter.replace("true", "false")}, port=PORT_B)
tick(2)
F.take_sent()
pf_update("0.3.5", "0.3.6")
check(pf_marks(25, PORT_B) == (True, True), "planner filter: taken off, it stays off")
