# Bridge test slice 99: Factorio's permission groups apply to what a client does (permissions.lua, map setting
# f3d-enforce-permissions).

fresh_world()
send({"t": "hello", "v": 1, "sid": "pg1", "w": 1})
tick(4)
take()
pg_mod = g.package.loaded["scripts.permissions"]
pg_me = g.storage.f3d.puppet
pg_x, pg_y = math.floor(pg_me.position.x), math.floor(pg_me.position.y)
for pg_cx in range(pg_x // 32 - 2, pg_x // 32 + 3):
    for pg_cy in range(pg_y // 32 - 2, pg_y // 32 + 3):
        F.charted[f"{pg_cx},{pg_cy}"] = True
pg_actions = set(g.defines.input_action.keys())

# --- every command has a rule, every rule names actions Factorio has ------------------------------------
pg_commands = [str(n) for n in g.package.loaded["scripts.session"].handler_names().values()]
pg_none = [n for n in pg_commands if pg_mod.ACTION_OF[n] is None and not pg_mod.FREE[n]]
check(not pg_none, f"permissions: a client command without a rule: add it to ACTION_OF or FREE in permissions.lua: {pg_none}")
pg_both = [n for n in pg_commands if pg_mod.ACTION_OF[n] is not None and pg_mod.FREE[n]]
check(not pg_both, f"permissions: commands both with a rule and free: {pg_both}")
pg_gone = [str(n) for t in (pg_mod.ACTION_OF, pg_mod.FREE) for n in t.keys() if str(n) not in pg_commands]
check(not pg_gone, f"permissions: rules for commands the bridge doesn't have: {pg_gone}")


def pg_list(need):
    return [] if need is None else [need] if isinstance(need, str) else [str(v) for v in need.values()]


def pg_can(rule):
    """Every "a|b" a rule may ask for."""
    return pg_list(rule if isinstance(rule, str) or rule["of"] is None else rule["can"])


pg_unknown = [(str(t), a) for t, rule in pg_mod.ACTION_OF.items() for names in pg_can(rule) for a in names.split("|") if a not in pg_actions]
check(not pg_unknown, f"permissions: rules name actions defines.input_action doesn't have: {pg_unknown}")

for pg_msg, pg_want in [
    ({"t": "decon"}, ["deconstruct"]), ({"t": "decon", "cancel": 1}, ["cancel_deconstruct"]), ({"t": "upgrade", "cancel": True}, ["cancel_upgrade"]),
    ({"t": "copy"}, ["copy"]), ({"t": "copy", "cut": 1}, ["copy", "deconstruct"]),
    ({"t": "copy", "bp": 1, "cut": 1}, ["setup_blueprint|select_blueprint_entities"]),
    ({"t": "bp_get", "i": -1}, []), ({"t": "bp_get", "i": -1, "to": 0}, ["import_blueprint_string|import_blueprint|grab_blueprint_record"]),
    ({"t": "bp_set", "i": 3}, ["setup_blueprint"]), ({"t": "bp_set", "i": -1}, ["import_blueprint_string|import_blueprint|setup_blueprint"]),
    ({"t": "xfer", "k": "all", "from": "main"}, ["inventory_transfer"]), ({"t": "xfer", "k": "stack", "from": "main", "trash": 1}, ["send_stack_to_trash"]),
    ({"t": "xfer", "k": "all", "from": "chest", "u": 5, "trash": 1}, ["send_stacks_to_trash", "inventory_transfer"]),
    ({"t": "drive", "a": 1, "s": 0}, ["change_riding_state"]), ({"t": "drive", "a": 1, "s": 0, "rd": 1}, ["toggle_driving", "set_train_stopped", "change_riding_state"]),
    ({"t": "cmd", "text": " /version"}, ["write_to_console"]), ({"t": "cmd", "text": "/f3d-debug state"}, ["write_to_console"]),
    ({"t": "cmd", "text": "/cheat all"}, ["write_to_console", "admin_action", "cheat"]),
    ({"t": "cmd", "text": "f3d-player bob"}, ["write_to_console", "admin_action"]), ({"t": "cmd", "text": "/screenshot"}, ["write_to_console", "admin_action"]),
    ({"t": "set_inserter", "u": 1, "m": "whitelist", "st": 2}, ["switch_inserter_filter_mode_state", "set_inserter_max_stack_size"]),
    ({"t": "set_section", "u": 1, "i": 0.5, "g": "A"}, ["add_logistic_section", "change_logistic_point_group"]),
    ({"t": "set_section", "u": 1, "i": 1, "del": 1}, ["remove_logistic_section"]),
    ({"t": "set_section", "u": 1, "i": 1, "now": ["iron-plate", "normal", 1, 2]}, ["set_logistic_filter_item"]),
    ({"t": "set_section", "u": 1, "i": 1, "was": ["iron-plate", "normal", 1, 2]}, ["set_logistic_filter_item"]),
    ({"t": "set_cc", "u": 1, "f": {"circuit_condition": {}, "read_contents": 1, "nothing": 1}},
     ["set_circuit_condition", "set_circuit_mode_of_operation|set_behavior_mode"]),
    ({"t": "set_stop", "u": 1, "name": "A", "cb": {"cond": {}, "pri_sig": {}}}, ["change_train_stop_station", "set_signal", "set_circuit_condition"]),
    ({"t": "set_hub", "u": 1, "pa": 1}, ["set_train_stopped"]), ({"t": "plat_new"}, ["create_space_platform"]),
    ({"t": "plat_new", "u": 7}, ["create_space_platform", "launch_rocket"]), ({"t": "couple", "c": 1}, ["connect_rolling_stock"]),
]:
    rule = pg_mod.ACTION_OF[pg_msg["t"]]
    got = pg_list(rule["of"](lua.table_from(pg_msg, recursive=True)))
    check(sorted(got) == sorted(pg_want) and set(got) <= set(pg_can(rule)), f"permissions: {pg_msg} asks for {pg_want}: {got}")
check(len(pg_list(pg_mod.ACTION_OF["set_cb"]["of"](lua.table_from({})))) == len(pg_can(pg_mod.ACTION_OF["set_cb"])),
      "permissions: a combinator's settings with no combinator open ask for all of them")


# --- refused and allowed ------------------------------------------------------------------------------
def pg_allow(on, *names, group=None):
    for name in names:
        (group or F.default_group).set_allows_action(g.defines.input_action[name], on)


pg_sids = {CLIENT_PORT: "pg1"}


def pg_hello():
    """The clients are still there (one unheard for 600 ticks is dropped)."""
    for port, sid in pg_sids.items():
        send({"t": "hello", "v": 1, "sid": sid, "w": 1}, port=port)


def pg_take(port=CLIENT_PORT):
    """Everything sent to that client since the last call, what went to the others dropped."""
    msgs = [m for item in F.take_sent().values() if item[1] == port for m in protocol.split_datagram(sent_data(item))]
    for m in msgs:
        for problem in protocol.problems(m):
            check(False, f"protocol: {problem}")
    return msgs


def pg_send(cmd, port=CLIENT_PORT, player=0, ticks=1):
    """Sends a command (as if it came in on that player's machine) and returns the refusals said to that client."""
    if ticks >= 40:
        pg_hello()
    F.packet(json.dumps(cmd), port, player)
    if ticks:
        tick(ticks)
    return [m for m in of_type(pg_take(port), "msg") if "pm" in m]


def pg_things(name, ghosts=False):
    return [e for e in F.surface.entities.values() if (e.name == "entity-ghost" and e.ghost_name == name if ghosts else e.name == name)]


def pg_build(dx, **more):
    return {"t": "build", "item": "wooden-chest", "x": fixed(pg_x + dx + 0.5), "y": fixed(pg_y + 3.5), "d": 0, **more}


pg_me.insert(lua.table_from({"name": "wooden-chest", "count": 20}))
pg_said = pg_send(pg_build(0))
check(len(pg_things("wooden-chest")) == 1 and not pg_said, f"permissions: with every action allowed the chest is built: {pg_said}")
pg_area = {"x1": fixed(pg_x), "y1": fixed(pg_y + 3), "x2": fixed(pg_x + 1), "y2": fixed(pg_y + 4), "cut": 0}
pg_send({"t": "copy", "bp": 0, **pg_area}, ticks=2)
send({"t": "copy", "bp": 1, **pg_area})
tick(2)
pg_slot = of_type(pg_take(), "bp_ok")[-1]["i"]
pg_paste = {"t": "paste", "x": fixed(pg_x + 20), "y": fixed(pg_y + 20), "d": 0}
pg_blueprint = {"t": "blueprint", "i": pg_slot, "x": fixed(pg_x + 24), "y": fixed(pg_y + 20), "d": 0}
pg_allow(False, "build")
for pg_cmd in (pg_build(1), pg_paste, pg_blueprint, pg_build(4, ghost=1)):
    pg_said = pg_send(pg_cmd, ticks=40)
    check(len(pg_said) == 1 and pg_said[0]["pm"] == ["build"] and pg_said[0]["rf"] == 1 and pg_said[0]["s"] == "cannot_build"
          and pg_said[0]["text"] == "Your permission group \"Default\" doesn't allow this: build",
          f"permissions: {pg_cmd['t']} without Build is refused, naming the action and the group: {pg_said}")
check(len(pg_things("wooden-chest")) == 1 and not pg_things("wooden-chest", ghosts=True), "permissions: and none of them placed anything")
pg_allow(True, "build")
pg_send(pg_build(1))
pg_send(pg_paste, ticks=2)
pg_send(pg_blueprint, ticks=2)
check(len(pg_things("wooden-chest")) == 2 and len(pg_things("wooden-chest", ghosts=True)) == 2, "permissions: allowed again, all three place")

# From the remote view: what would be a ghost there.
pg_s = g.storage.f3d
pg_allow(False, "build")
pg_s.view_si, pg_s.view_from = 1, 1
pg_said = pg_send(pg_build(5))
check(pg_said and len(pg_things("wooden-chest", ghosts=True)) == 2, f"permissions: a ghost from the remote view is refused too: {pg_said}")
pg_allow(True, "build")
pg_s.view_si, pg_s.view_from = 1, 1
pg_send(pg_build(5))
check(len(pg_things("wooden-chest", ghosts=True)) == 3, "permissions: and placed when allowed")
pg_allow(False, "remote_view_surface")
check(pg_send({"t": "view", "si": 1}) and pg_s.view_si is None, "permissions: a refused view of another surface ends the one there was")
check(not pg_send({"t": "view", "si": 0}), "permissions: going back to the character's surface is never refused")
pg_allow(True, "remote_view_surface")

# --- held buttons: a refusal ends what an earlier command left running; what only stops passes ---------
pg_furnace = spawn("stone-furnace", pg_x + 1, pg_y - 2, force="player")
pg_mine = {"t": "mine", **target_of(pg_furnace), "ox": 256, "oy": -512}
pg_send(pg_mine, ticks=0)
check(pg_s.mining is not None and pg_s.mine_at is not None, "permissions: mining starts")
pg_allow(False, "begin_mining")
pg_send(pg_mine, ticks=0)
check(pg_s.mining is None and pg_s.mine_at is None and pg_furnace.valid, "permissions: mining forbidden while the button is held ends it at once")
pg_send({"t": "walk", "d": 4}, ticks=0)
pg_send({"t": "pickup"}, ticks=0)
pg_send({"t": "shoot", "m": 0, "x": 0, "y": 0}, ticks=0)
check(pg_s.walk.until_tick > g.game.tick and pg_s.pickup is not None and pg_s.shooting is not None, "permissions: walking, picking up, shooting")
pg_s.repair = lua.table_from({"until_tick": 1e9})
pg_s.drive = lua.table_from({"until_tick": 1e9, "a": 1, "d": 0})
pg_s.remote_drive = lua.table_from({"unit": 1})
pg_allow(False, "start_walking", "change_picking_state", "change_shooting_state", "start_repair", "change_riding_state")
pg_send({"t": "walk", "d": 4}, ticks=0)
pg_send({"t": "pickup"}, ticks=0)
pg_send({"t": "shoot", "m": 0, "x": 0, "y": 0}, ticks=0)
pg_send({"t": "repair", "x": 0, "y": 0, "item": "repair-pack"}, ticks=0)
F.packet(json.dumps({"t": "drive", "a": 1, "s": 0, "rd": 1, "u": 1}), CLIENT_PORT)
check(any(m["u"] == 0 for m in of_type(pg_take(), "rd")), "permissions: a refused remote drive tells the client it isn't driving")
check(pg_s.walk.until_tick == 0 and pg_s.pickup is None and pg_s.shooting is None and pg_s.repair is None and pg_s.drive is None
      and pg_s.remote_drive is None, "permissions: each of them ends with its refusal, a remote drive with the drive")
tick(1)
pg_take()
pg_stops = [pg_send(m) for m in ({"t": "walk", "d": -1}, {"t": "shoot", "m": -1}, {"t": "repair"}, {"t": "drive", "a": 0, "s": 0},
                                 {"t": "drive", "rd": 0, "a": 0, "s": 0}, {"t": "mine_stop"}, {"t": "pickup_stop"}, {"t": "close"})]
check(not any(pg_stops), f"permissions: what only ends something is never refused: {pg_stops}")

# Said once while a button is held.
tick(40)
pg_take()
for _ in range(20):
    send({"t": "walk", "d": 4})
    send(pg_mine)
    tick(3)
pg_said = [m["pm"] for m in of_type(pg_take(), "msg") if "pm" in m]
check(sorted(pg_said) == [["begin_mining"], ["start_walking"]], f"permissions: held for 60 ticks, each is said once: {pg_said}")
tick(40)
pg_take()
check(len(pg_send({"t": "walk", "d": 4})) == 1, "permissions: pressed again later, it is said again")

# A console command is answered with `cmdr`; chat is refused like the rest.
pg_allow(False, "write_to_console")
send({"t": "cmd", "id": 7, "text": "/version"})
tick(1)
pg_cmdr = of_type(pg_take(), "cmdr")
check(len(pg_cmdr) == 1 and pg_cmdr[0]["id"] == 7 and pg_cmdr[0].get("na") == 1 and "write to console" in pg_cmdr[0]["l"][0],
      f"permissions: a console command is answered, not run: {pg_cmdr}")
check(len(pg_send({"t": "chat", "text": "hi"})) == 1, "permissions: chat without write_to_console is refused")

# The character's requests come with both switches: only one that changes asks.
g.game.forces.player.character_logistic_requests = True  # researched: without it the character has no such point
pg_point = pg_me.get_requester_point()
pg_allow(False, "toggle_personal_logistic_requests", "trash_not_requested_items")
pg_req = {"t": "set_char_requests", "l": [["iron-plate", 50, -1]], "on": 1 if pg_point.enabled else 0, "trash": 1 if pg_point.trash_not_requested else 0}
check(not pg_send(pg_req), "permissions: requests change with both switches forbidden, when the switches stay")
pg_said = pg_send({**pg_req, "on": 1 - pg_req["on"]})
check(pg_said and pg_said[0]["pm"] == ["toggle_personal_logistic_requests"], f"permissions: a switch that changes asks: {pg_said}")

# The map setting off: as if there were no groups.
g.settings["global"]["f3d-enforce-permissions"] = lua.table_from({"value": False})
pg_allow(False, "build")
pg_said = pg_send(pg_build(2))
send({"t": "perms"})
tick(2)
pg_perms = of_type(pg_take(), "perms")
check(not pg_said and len(pg_things("wooden-chest")) == 3 and pg_perms[-1]["on"] == 0, f"permissions: f3d-enforce-permissions off: built: {pg_said} {pg_perms}")
g.settings["global"]["f3d-enforce-permissions"] = lua.table_from({"value": True})

# An action this Factorio doesn't have counts as allowed.
pg_rule = pg_mod.ACTION_OF["qb_page"]
pg_mod.ACTION_OF["qb_page"] = "no_such_action"
check(not pg_send({"t": "qb_page", "p": 2}), "permissions: a rule with an action this Factorio lacks lets the command through")
pg_allow(False, "quick_bar_set_selected_page")
pg_mod.ACTION_OF["qb_page"] = "no_such_action|quick_bar_set_selected_page"
check(len(pg_send({"t": "qb_page", "p": 2})) == 1, "permissions: but not one that names a forbidden action beside it")
pg_mod.ACTION_OF["qb_page"] = pg_rule
# Chat alone runs no command that changes something, and picks no other player.
pg_allow(True, "write_to_console")
pg_allow(False, "admin_action", "cheat", "remote_view_surface")
send({"t": "cmd", "id": 8, "text": "/cheat all"})
send({"t": "cmd", "id": 9, "text": "/version"})
tick(1)
pg_cmdr = {m["id"]: m for m in of_type(pg_take(), "cmdr")}
check(pg_cmdr[8].get("na") == 1 and "admin action" in pg_cmdr[8]["l"][0] and "na" not in pg_cmdr[9],
      f"permissions: /cheat needs more than chat, /version doesn't: {pg_cmdr}")
check([m["pm"] for m in pg_send({"t": "unghost", "x": 0, "y": 0, "si": 77, "q": 1})] == [["remote_view_surface"]]
      and not pg_send({"t": "unghost", "x": 0, "y": 0, "si": 1, "q": 1}), "permissions: acting on another surface needs the remote view")
# Planning on the 2D map says which surface it shows: another planet's needs the remote view there too.
PG_PLANS = ("build", "blueprint", "decon", "upgrade", "copy", "paste", "tile", "rails")
pg_plan_no = lua.eval("""function(t, si)
  local no = package.loaded["scripts.permissions"].refused({ t = t, si = si }, 0)
  return no and table.concat(no.names, " ") or ""
end""")
pg_allow(True, "build")
pg_said = {t: (pg_plan_no(t, 77), pg_plan_no(t, 1), pg_plan_no(t, None)) for t in PG_PLANS}
check(all(v == ("remote_view_surface", "", "") for v in pg_said.values()),
      f"permissions: planning on another surface's map needs the remote view, on one's own not: {pg_said}")
tick(40)
pg_count = len(F.surface.entities)
check([m["pm"] for m in pg_send(pg_build(7, si=77, ghost=1))] == [["remote_view_surface"]] and len(F.surface.entities) == pg_count,
      "permissions: and it says so, placing nothing")
pg_allow(True, "remote_view_surface")
check(not any(pg_plan_no(t, 77) for t in PG_PLANS), "permissions: allowed, it plans there")
pg_allow(False, "remote_view_surface")
# A window and a view left open end when the group changes.
pg_s.screen = lua.table_from({"entity": pg_furnace, "unit": pg_furnace.unit_number, "sent": 0, "due": 10 ** 9, "remote": True})
pg_s.view_si, pg_s.view_from = 1, 1
pg_allow(False, "open_gui")
pg_hello()
tick(61)
pg_msgs = pg_take()
pg_said = sorted(m["pm"][0] for m in of_type(pg_msgs, "msg") if "pm" in m)
check(pg_s.screen is None and any(m.get("closed") for m in of_type(pg_msgs, "gui")) and pg_s.view_si is None and pg_said == ["open_gui", "remote_view_surface"],
      f"permissions: an open window and another surface's view end within a second: {pg_said}")

# --- whose group counts ---------------------------------------------------------------------------------
pg_allow(True, *pg_actions)
F.default_group.name = "Everyone"
pg_allow(False, "build")
pg_said = pg_send(pg_build(3), ticks=40)
send({"t": "perms"})
tick(2)
pg_perms = of_type(pg_take(), "perms")
check(pg_said and "\"Everyone\"" in pg_said[0]["text"] and pg_perms[-1]["me"] == "Everyone" and pg_perms[-1]["on"] == 1,
      f"permissions: the bridge's own character counts as in the Default group, whatever it is called: {pg_said} {pg_perms}")
pg_allow(True, "build")

pg_guests = F.add_permission_group("Guests")
pg_allow(False, "build", group=pg_guests)
pg_owner = F.make_offline_player(1, "owner", pg_x + 0.5, pg_y + 0.5)
pg_owner.permission_group = pg_guests
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "owner"}))
tick(2)
pg_take()
check(g.storage.f3d.held_for == 1, "permissions: the bridge stands in for the save's player")
pg_said = pg_send(pg_build(3), ticks=40)
check(pg_said and "\"Guests\"" in pg_said[0]["text"], f"permissions: a stand-in has the away player's group: {pg_said}")
pg_real = spawn("character", pg_x + 0.5, pg_y + 0.5, force="player")
F.connect_player(pg_owner, pg_real)
tick(2)
pg_take()
pg_chat = {"t": "chat", "text": "hi"}
pg_allow(False, "write_to_console", group=pg_guests)
check(g.storage.f3d.puppet.unit_number == pg_real.unit_number and len(pg_send(pg_chat, ticks=40)) == 1,
      "permissions: a connected player's character has their group")
pg_owner.permission_group = None
check(not pg_send(pg_chat, ticks=40), "permissions: a player in no group counts as in the Default group")
pg_owner.permission_group = pg_guests
# Not picked by name but found (online last) or named by the client itself: nobody has shown to be that player, so the
# Default group must allow it too; the player's own machine shows it.
pg_owners = F.add_permission_group("Owners")
pg_owner.permission_group = pg_owners
pg_allow(False, "write_to_console")
check(not pg_send(pg_chat, ticks=40), "permissions: a player picked by name needs only their own group")
pg_s.owner_pick = None
check(len(pg_send(pg_chat, ticks=40)) == 1, "permissions: one the bridge found needs the Default group too")
check(not pg_send(pg_chat, player=1, ticks=40), "permissions: but not on the player's own machine")
# Picked from a Zenith's own console it is a client's word, not the server's owner's.
send({"t": "cmd", "id": 11, "text": "/f3d-player owner"})
tick(1)
pg_allow(False, "build")
check(pg_s.owner_pick is None and len(pg_send(pg_build(6), ticks=40)) == 1, "permissions: chat forbidden: no player is picked")
pg_allow(True, "write_to_console")
send({"t": "cmd", "id": 12, "text": "/f3d-player owner"})
tick(1)
check(pg_s.owner_pick == 1 and len(pg_send(pg_build(6), ticks=40)) == 1, "permissions: a player picked from Zenith's console still needs the Default group too")
pg_allow(True, "build")
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "nobody"}))
check(pg_s.client_pick is True, "permissions: a name Factorio's console doesn't find leaves the pick a client's")
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "owner"}))
tick(1)
check(pg_s.client_pick is None, "permissions: picked in Factorio's console, it counts as picked by name")
pg_owner.permission_group = pg_guests
pg_allow(True, "write_to_console")

# A second Zenith plays a character of its own: the Default group. A packet that came in on another player's machine
# needs that player's group to allow it too.
pg_zenith = F.remote["zenith"]
pg_hello()
pg_sids[PORT_B] = "pg2"
send({"t": "hello", "v": 1, "sid": "pg2", "w": 0}, port=PORT_B)
tick(4)
pg_take()
check(pg_zenith.allows(PORT_B, "build") is True and pg_zenith.allows(CLIENT_PORT, "build") is False and pg_zenith.allows(1, "build") is False,
      "permissions: remote.call(zenith, allows) answers for each client by its own player's group")
pg_bad = lua.eval("function(f, ...) return (pcall(f, ...)) end")
check(pg_bad(pg_zenith.allows, CLIENT_PORT, "bild") is False, "permissions: allows() with an action Factorio doesn't have is an error")
pg_second = F.make_offline_player(2, "second", 0, 0)
pg_second.permission_group = pg_guests
check(not pg_send(pg_chat, PORT_B, ticks=40) and len(pg_send(pg_chat, PORT_B, player=2, ticks=40)) == 1
      and pg_zenith.allows(PORT_B, "write_to_console", 2) is False,
      "permissions: a packet from a player's own machine needs that player's group to allow it as well")
pg_allow(False, "write_to_console")
pg_allow(True, "write_to_console", group=pg_guests)
check(len(pg_send(pg_chat, PORT_B, ticks=40)) == 1 and not pg_send(pg_chat, ticks=40),
      "permissions: two clients at once, each by its own group")

# Dead, between two characters: still their group.
pg_allow(False, "write_to_console", group=pg_guests)
pg_allow(True, "write_to_console")
F.player_data[pg_owner].character = None
pg_real.destroy()
check(len(pg_send(pg_chat, ticks=0)) == 1, "permissions: a dead player's commands go by their group")

check(not [str(l) for l in F.printed.values() if "no rule for the command" in str(l)], "permissions: no command was let through for want of a rule")

# A player who joined with their own Factorio: their group lets them open windows, Default doesn't. What stays open is
# asked about again as the command was (by the machine their Zenith says hello from), so it stays open.
fresh_world()
pg_s = g.storage.f3d
pg_guests = F.add_permission_group("Guests")
pg_owner = F.make_offline_player(1, "owner", 0.5, 0.5)
F.connect_player(pg_owner, spawn("character", 0.5, 0.5, force="player"))
pg_owner.permission_group = pg_guests
pg_allow(False, "open_gui", "remote_view_surface")


def pg_mine(ticks):
    F.packet(json.dumps({"t": "hello", "v": 1, "sid": "pg-own", "w": 1, "pn": "owner"}), CLIENT_PORT, 1)
    tick(ticks)


pg_mine(4)
pg_take()
pg_furnace = spawn("stone-furnace", 3, 3, force="player")
check(pg_s.client.pm == 1 and pg_s.puppet.unit_number == pg_owner.character.unit_number,
      f"permissions: the client plays its player from their own machine: {pg_s.client.pm}")


def pg_open():
    pg_s.screen = lua.table_from({"entity": pg_furnace, "unit": pg_furnace.unit_number, "sent": 0, "due": 10 ** 9, "remote": True})
    pg_s.view_si, pg_s.view_from = 1, 1
    pg_mine(61)
    return sorted(m["pm"][0] for m in of_type(pg_take(), "msg") if "pm" in m)


pg_said = pg_open()
check(pg_said == [] and pg_s.screen is not None and pg_s.view_si == 1,
      f"permissions: an allowed player's window and view stay open, whatever Default forbids: {pg_said}")
pg_allow(False, "open_gui", "remote_view_surface", group=pg_guests)
pg_said = pg_open()
check(pg_said == ["open_gui", "remote_view_surface"] and pg_s.screen is None and pg_s.view_si is None,
      f"permissions: and both still end once their own group forbids them: {pg_said}")
