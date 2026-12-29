# Bridge test slice 95_who_plays.py
# Who a Zenith plays (the order of rules: takeover.lua) and that whoever it stops playing keeps everything: a player who is
# in the game their own character, one who is away what the bridge's stand-in held for them.

WP_HOST, WP_FRIEND = ("a" * 32, "b" * 32)
WP_PORTS = [CLIENT_PORT + 40 + i for i in range(8)]
WP_INVENTORIES = ("character_main", "character_guns", "character_ammo", "character_armor", "character_trash")


def wp_same(a, b):
    return a is not None and b is not None and a.valid and b.valid and a.unit_number == b.unit_number


def wp_has(who, name):
    """How many of an item a character, or an away player, carries."""
    if who is None:
        return -1
    invs = [who.get_inventory(g.defines.inventory[i]) for i in WP_INVENTORIES]
    if invs[0] is None:
        return -1
    return sum(inv.get_item_count(name) for inv in invs if inv is not None)


def wp_give(who, **items):
    for name, count in items.items():
        who.get_inventory(g.defines.inventory.character_main).insert(lua.table_from({"name": name.replace("_", "-"), "count": count}))


def wp_things(who):
    return {n: wp_has(who, n) for n in ("iron-gear-wheel", "steel-plate", "copper-plate", "light-armor")}


def wp_bodies():
    """How many characters stand on Nauvis."""
    return len(list(g.game.surfaces[1].find_entities_filtered(lua.table_from({"type": "character"})).values()))


def wp_spilled():
    return {i["name"]: i["count"] for i in F.spilled.values()} if F.spilled else {}


def wp_hello(sid="w1", port=CLIENT_PORT, ticks=2, **more):
    send({"t": "hello", "v": 1, "sid": sid, "w": 1, **{k: v for k, v in more.items() if v is not None}}, port=port)
    tick(ticks)


def wp_pick(who):
    F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": who}))
    tick(2)


def wp_away(index, name, x=25.5, y=6.5, **items):
    p = F.make_offline_player(index, name, x, y)
    wp_give(p, **items)
    p.get_inventory(g.defines.inventory.character_armor).insert(lua.table_from({"name": "light-armor", "count": 1}))
    return p


def wp_here(index, name, x=-12.5, y=4.5, **items):
    p, c = F.create_player(index, name, x, y)
    wp_give(c, **items)
    c.get_inventory(g.defines.inventory.character_armor).insert(lua.table_from({"name": "light-armor", "count": 1}))
    return p, c


# 1. Zenith plays a friend who is in the game, and is told to play somebody else: the friend's character stays theirs.
for wp_how in ("host", "none", "setting"):
    fresh_world()
    wp_hello()
    wp_host = wp_away(1, "host", steel_plate=11)
    wp_friend, wp_c = wp_here(2, "friend", iron_gear_wheel=30)
    wp_pick("friend")
    check(wp_same(g.storage.f3d.puppet, wp_c), f"who plays, {wp_how}: a friend who is here is played when asked for")
    wp_before = wp_things(wp_c)
    if wp_how == "setting":
        g.settings["global"]["f3d-player"].value = "host"
        F["raise"]("on_runtime_mod_setting_changed", lua.table_from({"setting": "f3d-player", "setting_type": "runtime-global"}))
        tick(2)
    else:
        wp_pick(wp_how)
    wp_now = g.storage.f3d.puppet
    check(wp_c.valid and wp_same(wp_friend.character, wp_c) and wp_things(wp_c) == wp_before and not wp_same(wp_now, wp_c),
          f"who plays, {wp_how}: the friend keeps their character and all it carries: {wp_c.valid and wp_things(wp_c)}, had {wp_before}")
    if wp_how == "none":
        check(wp_now and wp_now.valid and not g.storage.f3d.held_for, "who plays, none: the bridge has a character of its own")
    else:
        check(g.storage.f3d.held_for == 1 and (wp_has(wp_now, "steel-plate"), wp_has(wp_now, "iron-gear-wheel")) == (11, 0),
              f"who plays, {wp_how}: and the host is stood in for with their own things alone: {wp_things(wp_now)}")

# 2. Zenith stands in for a player who is away and is told to play one who is here: the first gets everything back, and
# nobody's things stay on a body in the world.
fresh_world()
wp_hello()
wp_host = wp_away(1, "host", steel_plate=11, copper_plate=3)
wp_friend, wp_c = wp_here(2, "friend", iron_gear_wheel=30)
wp_pick("host")
wp_give(g.storage.f3d.puppet, steel_plate=5)  # (gathered in Zenith)
wp_theirs = wp_things(wp_c)
wp_host_all = {"iron-gear-wheel": 0, "steel-plate": 16, "copper-plate": 3, "light-armor": 1}
check(wp_things(g.storage.f3d.puppet) == wp_host_all, f"stand-in: it holds the host's things: {wp_things(g.storage.f3d.puppet)}")
wp_pick("friend")
check(wp_things(wp_host) == wp_host_all and g.storage.f3d.held_for is None,
      f"stand-in: playing a friend who is here, the host has everything back: {wp_things(wp_host)}")
check(wp_same(g.storage.f3d.puppet, wp_c) and wp_things(wp_c) == wp_theirs and wp_bodies() == 1,
      f"stand-in: the friend has what was theirs, no body is left: {wp_things(wp_c)} {wp_bodies()}")
wp_pick("host")
check(wp_things(g.storage.f3d.puppet) == wp_host_all and wp_things(wp_c) == wp_theirs and wp_bodies() == 2,
      f"stand-in: and back again: {wp_things(g.storage.f3d.puppet)}, {wp_things(wp_c)}")
# ... to a friend who is dead at that moment.
F.player_data[wp_friend].character = None
wp_pick("friend")
check(wp_things(wp_host) == wp_host_all and g.storage.f3d.puppet is None, f"stand-in: to a friend who is dead: the host has everything back: {wp_things(wp_host)}")
F.player_data[wp_friend].character = wp_c
tick(2)
check(wp_same(g.storage.f3d.puppet, wp_c) and wp_things(wp_c) == wp_theirs, "stand-in: and the friend is played once they are back")

# ... while the one it stood in for is here without a character: it waits for them where it is.
for wp_how in ("respawned", "left", "picked"):
    wp_pick("host")
    wp_body = g.storage.f3d.puppet
    F.player_data[wp_host].connected = True
    wp_pick("friend")
    check(wp_body.valid and wp_things(wp_body) == wp_host_all and wp_same(g.storage.f3d.puppet, wp_c),
          f"stand-in, {wp_how}: the host is here, dead: the body waits with everything: {wp_body.valid}")
    if wp_how == "respawned":
        wp_new = spawn("character", 0.5, 0.5, force="player")
        F.player_data[wp_host].character = wp_new
        F["raise"]("on_player_respawned", lua.table_from({"player_index": 1}))
        check(wp_things(wp_new) == wp_host_all and not wp_body.valid, f"stand-in: they respawn and have it all: {wp_things(wp_new)}")
        F.disconnect_player(wp_host)
    elif wp_how == "left":
        send({"t": "bye"})
        F.disconnect_player(wp_host)
        check(wp_body.valid and wp_things(wp_body) == wp_host_all and not wp_spilled(),
              f"stand-in: they leave dead: Factorio has nowhere to put it, so the body waits on: {wp_body.valid} {wp_spilled()}")
        wp_new = spawn("character", 0.5, 0.5, force="player")
        F.connect_player(wp_host, wp_new)
        check(wp_things(wp_new) == wp_host_all and not wp_body.valid, f"stand-in: they are back with a character, and have it all: {wp_things(wp_new)}")
        F.disconnect_player(wp_host)
        wp_hello()
    else:
        wp_pick("host")
        check(wp_same(g.storage.f3d.puppet, wp_body) and wp_things(wp_body) == wp_host_all, "stand-in: played again meanwhile, it is the same one")
        tick(3)
        check(wp_same(g.storage.f3d.puppet, wp_body), "stand-in: and stays")
        F.player_data[wp_host].connected = False

# ... told to play nobody, and somebody again: what was gathered in between goes along.
wp_pick("none")
wp_own = g.storage.f3d.puppet
check(wp_things(wp_host) == wp_host_all and wp_has(wp_own, "steel-plate") == 0, f"stand-in: to nobody: the host has everything back: {wp_things(wp_host)}")
wp_give(wp_own, steel_plate=2)
wp_pick("friend")
check(wp_has(wp_c, "steel-plate") == 2 and not wp_own.valid and wp_bodies() == 1, f"nobody, then the friend: no body stays behind: {wp_bodies()}")

# ... and a player whom it stands in for joins while no Zenith is connected.
wp_pick("host")
send({"t": "bye"})
tick(2)
wp_new = spawn("character", 0.5, 0.5, force="player")
F.connect_player(wp_host, wp_new)
check(wp_things(wp_new) == wp_host_all and g.storage.f3d.held_for is None, f"stand-in: they join, no Zenith connected: everything is theirs at once: {wp_things(wp_new)}")

# 3. A save made with the map open, or aboard a platform (the player reads as `remote`): it is that player all the same.
# Who plays without a character (god) isn't one to stand in for, with the map open either.
for wp_what, wp_kinds, wp_known in (("the map open", ("remote", "character"), True), ("aboard, an engine that doesn't say more", ("remote", None), True),
                                    ("god with the map open", ("remote", "god"), False), ("on foot", ("character", None), True)):
    fresh_world()
    wp_host = wp_away(1, "host", steel_plate=11)
    F.player_data[wp_host].controller_type = g.defines.controllers[wp_kinds[0]]
    F.player_data[wp_host].physical_controller_type = wp_kinds[1] and g.defines.controllers[wp_kinds[1]]
    wp_hello(pn="host")
    wp_now = g.storage.f3d.puppet
    if not wp_known:
        check(F.player_data[wp_host].views_left is None, "god with the map open: isn't played, so stays in the map")
        wp_host.exit_remote_view()  # (to count what is theirs)
    check((g.storage.f3d.held_for == 1) == wp_known and wp_has(wp_now, "steel-plate") == (11 if wp_known else 0)
          and wp_has(wp_host, "steel-plate") == (0 if wp_known else 11),
          f"a save made with {wp_what}: {'its player is played' if wp_known else 'nobody is stood in for'}: {g.storage.f3d.held_for} {wp_things(wp_now)}")

# ... wherever they were, and however they are chosen: Factorio shows nothing of what they carry until they are out of the
# view, so they are taken out of it first, and everything comes along. They get it back the same way.
for wp_by in ("name", "command"):
    for wp_what in ("standing", "in a vehicle", "in a hub"):
        fresh_world()
        wp_host = wp_away(1, "host", steel_plate=11, copper_plate=3)
        wp_other = wp_away(2, "other", 40.5, 4.5, iron_gear_wheel=5)
        wp_d, wp_hub = F.player_data[wp_host], None
        if wp_what == "in a vehicle":
            spawn("car", 25.5, 6.5, force="player")
        elif wp_what == "in a hub":
            wp_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "wp", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
            wp_plat.apply_starter_pack()
            wp_hub = wp_plat.hub
            wp_d.physical_surface, wp_d.physical_position = wp_plat.surface, lua.table_from({"x": 0.5, "y": 0.5})
        for wp_p in (wp_host, wp_other):
            F.player_data[wp_p].controller_type = g.defines.controllers.remote
            F.player_data[wp_p].physical_controller_type = g.defines.controllers.character
        check(wp_has(wp_host, "steel-plate") == 0, "saved in the remote view: the fake shows nothing of theirs")
        if wp_by == "name":
            wp_hello(pn="host")
        else:
            wp_hello(pn="stranger")
            wp_pick("host")
        wp_now = g.storage.f3d.puppet
        wp_all = {"iron-gear-wheel": 0, "steel-plate": 11, "copper-plate": 3, "light-armor": 1}
        check(g.storage.f3d.held_for == 1 and wp_things(wp_now) == wp_all and wp_things(wp_host) == dict.fromkeys(wp_all, 0),
              f"saved in the remote view, {wp_what}, by {wp_by}: everything comes along: {g.storage.f3d.held_for} {wp_things(wp_now)}")
        check(wp_now.surface.name == wp_d.physical_surface.name
              and (wp_same(wp_now.hub, wp_hub) if wp_hub else abs(wp_now.position.x - 25.5) + abs(wp_now.position.y - 6.5) < 8),
              f"saved in the remote view, {wp_what}, by {wp_by}: where they were: {wp_now.position.x}, {wp_now.position.y} on {wp_now.surface.name}")
        check(F.player_data[wp_other].views_left is None, "saved in the remote view: who isn't played is left in it")
        # (Away in the view again, as when they came by and left with the map open: what they get back isn't lost in it.)
        wp_d.controller_type = g.defines.controllers.remote
        wp_pick("none")
        check(wp_things(wp_host) == wp_all, f"saved in the remote view, {wp_what}, by {wp_by}: and all is theirs again: {wp_things(wp_host)}")
# ... somebody who is in the game with the map open stays in it, played or not.
fresh_world()
wp_host, wp_c = wp_here(1, "host", steel_plate=11)
wp_d = F.player_data[wp_host]
wp_d.controller_type, wp_d.physical_controller_type = g.defines.controllers.remote, g.defines.controllers.character
wp_hello(pn="host")
wp_pick("host")
wp_played = g.storage.f3d.puppet
wp_pick("none")
check(wp_same(wp_played, wp_c) and wp_d.views_left is None and wp_d.controller_type == g.defines.controllers.remote,
      f"here with the map open: nobody closes it: {wp_d.views_left}")


# 4. A shared world: a Zenith plays the player its hello names, never somebody who is in the game under another name.
def wp_state(port):
    if g.storage.f3d.client and g.storage.f3d.client.port == port:
        return g.storage.f3d
    return g.storage.f3d_extra and g.storage.f3d_extra[port]


def wp_unit(port):
    st = wp_state(port)
    return st.puppet.unit_number if st and st.puppet else None


def wp_marked(port, name):
    """Gives a client's state something of each kind; returns how to read them again."""
    st = wp_state(port)
    send({"t": "qb_set", "i": 3, "item": name}, port=port)
    tick(1)
    st.hist = lua.table_from({"next": 8, "entries": lua.table_from({})})
    for key in ("hist_scratch", "clipboard", "lib_cursor", "clip_history"):
        st[key] = g.game.create_inventory(1)
        st[key].insert(lua.table_from({"name": "blueprint", "count": 1}))
    st.clip_head, st.clip_count, st.clip_at = 1, 1, 0


def wp_marks(port):
    st = wp_state(port)
    if st is None:
        return None
    qb = st.quickbar and st.quickbar["items"]
    return ([qb and qb[3], st.hist and st.hist.next, st.clip_head, st.clip_count, st.clip_at]
            + [st[k] and st[k].valid and st[k][1].valid_for_read and st[k][1].name for k in ("hist_scratch", "clipboard", "lib_cursor", "clip_history")])


WP_MARKS = ["iron-plate", 8, 1, 1, 0] + ["blueprint"] * 4


fresh_world()
wp_friend = wp_away(1, "friend", 40.5, 4.5, steel_plate=9)
wp_host, wp_c = wp_here(2, "host", iron_gear_wheel=30)
wp_before = wp_things(wp_c)
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
wp_now = g.storage.f3d.puppet
check(not wp_same(wp_now, wp_c) and g.storage.f3d.held_for == 1 and wp_has(wp_now, "steel-plate") == 9
      and wp_same(wp_host.character, wp_c) and wp_things(wp_c) == wp_before,
      f"by name: the host is here, a friend's Zenith plays the friend: {g.storage.f3d.owner_index} {wp_things(wp_now)}")
# ... a name the save doesn't know, and no name: a character of their own; and when the host leaves and comes with Zenith,
# they are the host, and the visitor, here or gone meanwhile, keeps theirs with all it has. Without lasting ids too.
for wp_name, wp_ids, wp_here_too in (("stranger", True, True), ("stranger", True, False), (None, True, True), (None, False, True), ("stranger", False, True)):
    fresh_world()
    wp_host, wp_c = wp_here(1, "host", iron_gear_wheel=30)
    wp_more = {"cid": WP_FRIEND} if wp_ids else {}
    wp_hello("s1", WP_PORTS[0], pn=wp_name, **wp_more)
    wp_now = g.storage.f3d.puppet
    check(g.storage.f3d.guest and g.storage.f3d.guest.sid == "s1", f"by name: {wp_name}: a visitor in the first place")
    check(wp_now and wp_now.valid and not wp_same(wp_now, wp_c) and g.storage.f3d.owner_index is None and wp_has(wp_now, "iron-gear-wheel") == 0,
          f"by name: {wp_name}: the host's character is the host's alone: {g.storage.f3d.owner_index}")
    wp_give(wp_now, copper_plate=7)
    wp_marked(WP_PORTS[0], "iron-plate")
    wp_own = wp_unit(WP_PORTS[0])
    F.disconnect_player(wp_host)
    if not wp_here_too:
        send({"t": "bye"}, port=WP_PORTS[0])
        tick(1)
    wp_hello("h1", WP_PORTS[1], pn="host", **({"cid": WP_HOST} if wp_ids else {}))
    wp_st = wp_state(WP_PORTS[1])
    check(g.storage.f3d.client.sid == "h1" and g.storage.f3d.held_for == 1 and wp_has(wp_st.puppet, "iron-gear-wheel") == 30
          and wp_has(wp_st.puppet, "copper-plate") == 0 and (wp_st.puppet.position.x, wp_st.puppet.position.y) == (-12.5, 4.5),
          f"a visitor first ({wp_name}, ids {wp_ids}, here {wp_here_too}): the host is the host: {g.storage.f3d.held_for} {wp_things(wp_st.puppet)}")
    check(wp_marks(WP_PORTS[1])[1:] == [None] * 8, f"a visitor first: and has nothing the visitor made: {wp_marks(WP_PORTS[1])}")
    wp_hello("s1", WP_PORTS[0], pn=wp_name, **wp_more)
    check(wp_unit(WP_PORTS[0]) == wp_own and wp_has(wp_state(WP_PORTS[0]).puppet, "copper-plate") == 7 and wp_marks(WP_PORTS[0]) == WP_MARKS,
          f"a visitor first: and the visitor goes on with their own: {wp_unit(WP_PORTS[0])}, was {wp_own}, {wp_marks(WP_PORTS[0])}")
    check(g.storage.f3d.client.sid == "h1" and wp_bodies() == 2, f"a visitor first: two characters for two: {wp_bodies()}")
# ... or somebody types /f3d-player instead: the visitor's character isn't put into the host's; it waits, and can be had again.
fresh_world()
wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
wp_hello("s1", WP_PORTS[0], cid=WP_FRIEND, pn="stranger")
wp_own, wp_body = wp_unit(WP_PORTS[0]), g.storage.f3d.puppet
wp_give(wp_body, copper_plate=7)
wp_pick("host")
check(wp_body.valid and wp_has(wp_body, "copper-plate") == 7 and g.storage.f3d.held_for == 2 and wp_has(g.storage.f3d.puppet, "copper-plate") == 0,
      f"a visitor first, /f3d-player host: the visitor's character waits: {wp_body.valid} {wp_things(g.storage.f3d.puppet)}")
wp_pick("none")
check(wp_unit(WP_PORTS[0]) == wp_own and wp_has(wp_host, "iron-gear-wheel") == 30 and wp_bodies() == 1,
      f"a visitor first, /f3d-player none: and is theirs again: {wp_unit(WP_PORTS[0])}, was {wp_own}, {wp_bodies()}")
# ... opened in single-player by its host meanwhile: the visitor's character isn't the host's then either.
fresh_world()
wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
wp_hello("s1", WP_PORTS[0], cid=WP_FRIEND, pn="stranger")
wp_body = g.storage.f3d.puppet
wp_give(wp_body, copper_plate=7)
F.multiplayer = False
F.connect_player(wp_host, spawn("character", 25.5, 6.5, force="player"))
wp_give(wp_host.character, iron_gear_wheel=30)
tick(3)
check(wp_body.valid and wp_has(wp_body, "copper-plate") == 7 and wp_has(wp_host.character, "copper-plate") == 0,
      f"a visitor first, then single-player: their character stays theirs: {wp_body.valid} {wp_things(wp_host.character)}")
F.multiplayer = True

# ... asked before any Zenith is there (/f3d-status, an achievement), while everybody is in the game: nothing is decided.
for wp_how in ("status", "achievement"):
    fresh_world()
    wp_host, wp_c = wp_here(1, "host", iron_gear_wheel=30)
    if wp_how == "status":
        F.commands["f3d-status"](lua.table_from({"name": "f3d-status"}))
    else:
        F["raise"]("on_achievement_gained", lua.table_from({"player_index": 1, "achievement": lua.table_from({"name": "x"})}))
    check(wp_bodies() == 1, f"{wp_how} without a Zenith: no character is made for nobody: {wp_bodies()}")
    F.disconnect_player(wp_host)
    wp_hello("h1", WP_PORTS[0], cid=WP_HOST, pn="host")
    check(g.storage.f3d.held_for == 1 and wp_has(g.storage.f3d.puppet, "iron-gear-wheel") == 30 and wp_bodies() == 1,
          f"{wp_how} without a Zenith: the host is played when they come: {g.storage.f3d.held_for}")

# ... a save made while a friend's Zenith was connected: its client looks alive after loading. The host waits until it is
# known to be gone, and is then the host; when the friend's Zenith really is there, it keeps the place.
for wp_live in (False, True):
    fresh_world()
    wp_friend, wp_host = wp_away(1, "friend", 40.5, 4.5, steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
    wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
    wp_marked(WP_PORTS[0], "iron-plate")
    F.on_load()
    wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
    check(wp_state(WP_PORTS[1]) is None, "a loaded save's client: the host's hello waits")
    for _ in range(6):
        tick(50)
        if wp_live:
            wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
        wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
    if wp_live:
        check(g.storage.f3d.client.sid == "f1" and g.storage.f3d.held_for == 1 and wp_unit(WP_PORTS[1]),
              f"a loaded save's client: it lives, and goes on: {g.storage.f3d.held_for}")
        F.take_sent()
        send({"t": "walk", "d": 4}, port=WP_PORTS[1])
        tick(1)
        check(any("/f3d-first host" in t for t in texts(take_by_port().get(WP_PORTS[1], []))), "a loaded save's client: the host is told how to be the host")
        F.commands["f3d-first"](lua.table_from({"name": "f3d-first", "parameter": "host"}))
        wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
    check(g.storage.f3d.client.sid == "h1" and g.storage.f3d.held_for == 2 and wp_has(g.storage.f3d.puppet, "iron-gear-wheel") == 30
          and wp_has(wp_friend, "steel-plate") == 9 and wp_marks(WP_PORTS[1])[1:] == [None] * 8,
          f"a loaded save's client (alive {wp_live}): the host is played, the friend has everything back: {g.storage.f3d.held_for} {wp_marks(WP_PORTS[1])}")
    wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
    if wp_live:
        check(wp_marks(WP_PORTS[0])[1:] == WP_MARKS[1:], f"/f3d-first: undo and clipboard stay with who made them: {wp_marks(WP_PORTS[0])}")

# ... whoever is switched away from by a name is where they were when they are back: far off, on another planet, in a hub.
for wp_what in ("far off", "another planet", "in a hub", "refused"):
    fresh_world()
    wp_host, wp_friend = wp_away(1, "host", steel_plate=11), wp_away(2, "friend", -30.5, 4.5, iron_gear_wheel=30)
    wp_hello("h1", WP_PORTS[0], cid=WP_HOST, pn="host")
    wp_body = g.storage.f3d.puppet
    wp_give(wp_body, copper_plate=3)
    wp_where, wp_hub = g.game.surfaces[1], None
    if wp_what == "far off" or wp_what == "refused":
        wp_body.teleport(lua.table_from({"x": 900.5, "y": -300.5}))
    elif wp_what == "another planet":
        wp_where = g.game.planets["vulcanus"].create_surface()
        wp_body.teleport(lua.table_from({"x": 70.5, "y": 20.5}), wp_where)
    else:
        wp_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "wp", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
        wp_plat.apply_starter_pack()
        wp_where, wp_hub = wp_plat.surface, wp_plat.hub
        wp_body.teleport(wp_hub.position, wp_where)
        F.entity_data(wp_body).hub = wp_hub
    wp_at = (wp_body.position.x, wp_body.position.y)
    send({"t": "bye"}, port=WP_PORTS[0])
    tick(1)
    F.refuse_set_controller = wp_what == "refused"
    wp_hello("f1", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
    F.refuse_set_controller = False
    wp_p = wp_host.physical_position
    check(g.storage.f3d.held_for == 2 and (wp_p.x, wp_p.y) == wp_at and wp_host.physical_surface.name == wp_where.name
          and (wp_has(wp_host, "steel-plate"), wp_has(wp_host, "copper-plate")) == (11, 3) and not wp_body.valid,
          f"switched away, {wp_what}: everything is theirs, where they were: {wp_p.x}, {wp_p.y} on {wp_host.physical_surface.name}, {wp_things(wp_host)}")
    send({"t": "bye"}, port=WP_PORTS[1])
    tick(1)
    wp_hello("h2", WP_PORTS[0], cid=WP_HOST, pn="host")
    wp_now = g.storage.f3d.puppet
    check(g.storage.f3d.held_for == 1 and wp_now.surface.name == wp_where.name and wp_has(wp_now, "copper-plate") == 3
          and ((wp_now.position.x, wp_now.position.y) == wp_at if wp_hub is None else wp_now.hub is not None and wp_same(wp_now.hub, wp_hub)),
          f"switched away, {wp_what}: and back in Zenith they are there: {wp_now.position.x}, {wp_now.position.y} on {wp_now.surface.name}, hub {wp_now.hub}")
# ... in a cargo pod at that moment: given back when it has arrived.
fresh_world()
wp_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "wp", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
wp_plat.apply_starter_pack()
wp_host, wp_friend = wp_away(1, "host", steel_plate=11), wp_away(2, "friend", -30.5, 4.5, iron_gear_wheel=30)
wp_hello("h1", WP_PORTS[0], cid=WP_HOST, pn="host")
wp_body = g.storage.f3d.puppet
wp_pod = wp_plat.hub.create_cargo_pod()
wp_pod.set_passenger(wp_body)
wp_pod.cargo_pod_destination = lua.table_from({"type": g.defines.cargo_destination.station, "station": wp_plat.hub})
send({"t": "bye"}, port=WP_PORTS[0])
tick(1)
wp_hello("f1", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
check(wp_body.valid and wp_has(wp_body, "steel-plate") == 11 and g.storage.f3d.held_for == 2, "switched away in a pod: it flies on with everything")
F.pod_arrive(wp_pod)
tick(4)  # (the friend's handshake is still going on)
check(not wp_body.valid and wp_has(wp_host, "steel-plate") == 11 and wp_host.physical_surface.name == wp_plat.surface.name,
      f"switched away in a pod: and is theirs where it arrived: {wp_things(wp_host)} {wp_host.physical_surface.name}")

# ... a death is the dead one's, whoever is played next: they stand where they are, not at a spawn; and the dead one is back
# on the planet they died on.
for wp_how in ("by name", "picked"):
    fresh_world()
    wp_host, wp_friend = wp_away(1, "host", steel_plate=11), wp_away(2, "friend", -30.5, 4.5, iron_gear_wheel=30)
    wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
    wp_body = g.storage.f3d.puppet
    wp_there = g.game.planets["vulcanus"].create_surface()
    wp_body.teleport(lua.table_from({"x": 70.5, "y": 20.5}), wp_there)
    F["raise"]("on_entity_died", lua.table_from({"entity": wp_body}))
    wp_body.destroy()
    tick(1)
    check(g.storage.f3d.respawn is not None and g.storage.f3d.puppet is None, f"a death, {wp_how}: the friend waits to respawn")
    if wp_how == "by name":
        send({"t": "bye"}, port=WP_PORTS[0])
        tick(1)
        wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
    else:
        wp_pick("host")
    wp_now = g.storage.f3d.puppet
    check(g.storage.f3d.held_for == 1 and wp_now and wp_now.surface.name == "nauvis" and (wp_now.position.x, wp_now.position.y) == (25.5, 6.5)
          and g.storage.f3d.respawn is None and wp_has(wp_now, "steel-plate") == 11,
          f"a death, {wp_how}: the host is where they were: {wp_now and wp_now.surface.name} {wp_now and wp_now.position.x}")
    check(wp_friend.physical_surface.name == "vulcanus", f"a death, {wp_how}: the friend is on the planet they died on: {wp_friend.physical_surface.name}")

# ... two older Zeniths (no ids) whose names say who they are: after both were cut off, neither is taken for the other.
fresh_world()
for _ in range(2):
    wp_hello("a1", WP_PORTS[0], pn="ann")
    wp_hello("b1", WP_PORTS[1], pn="bob")
wp_units = [wp_unit(WP_PORTS[i]) for i in (0, 1)]
tick(300)
wp_hello("b2", WP_PORTS[2], pn="bob")
wp_hello("a2", WP_PORTS[3], pn="ann")
check(None not in wp_units and [wp_unit(WP_PORTS[3]), wp_unit(WP_PORTS[2])] == wp_units,
      f"no ids, two names: each their own after an outage: {wp_unit(WP_PORTS[3])} {wp_unit(WP_PORTS[2])}, were {wp_units}")

# ... a Zenith without a name goes on when the player it stands in for joins (they may be the same), and is told what to do.
fresh_world()
wp_host = wp_away(1, "host", iron_gear_wheel=30)
wp_hello("n1", WP_PORTS[0], cid=WP_FRIEND)
F.take_sent()
wp_c = spawn("character", 0.5, 0.5, force="player")
F.connect_player(wp_host, wp_c)
tick(5)
wp_said = [t for t in texts(take_by_port().get(WP_PORTS[0], [])) if "/f3d-player none" in t]
check(wp_same(g.storage.f3d.puppet, wp_c) and len(wp_said) == 1 and "host" in wp_said[0], f"no name, the player joins: told once: {wp_said}")
wp_pick("none")
check(wp_same(wp_host.character, wp_c) and wp_has(wp_c, "iron-gear-wheel") == 30 and not wp_same(g.storage.f3d.puppet, wp_c),
      "no name, the player joins: /f3d-player none gives a character of its own")
# ... several players away, of whom another was online last.
fresh_world()
wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
F.player_data[wp_host].last_online = 900
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
check(g.storage.f3d.held_for == 1 and wp_has(wp_host, "iron-gear-wheel") == 30, f"by name: not the one who was here last: {g.storage.f3d.held_for}")
send({"t": "bye"}, port=WP_PORTS[0])
tick(1)
fresh_world()
wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
wp_hello("s1", WP_PORTS[0], cid=WP_FRIEND, pn="stranger")
check(g.storage.f3d.held_for is None and (wp_has(wp_friend, "steel-plate"), wp_has(wp_host, "iron-gear-wheel")) == (9, 30),
      f"by name: nobody of that name among several: a character of its own, theirs untouched: {g.storage.f3d.held_for}")
# ... the save's only player has another name (the account was renamed): theirs, as Factorio does it. A Zenith without a
# name: whoever was here last; and when it says its name later, that one, the other gets everything back.
fresh_world()
wp_host = wp_away(1, "old name", iron_gear_wheel=30)
wp_hello("h1", WP_PORTS[0], cid=WP_HOST, pn="new name")
check(g.storage.f3d.held_for == 1, "by name: the save's only player is played, whatever their name")
fresh_world()
wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
F.player_data[wp_host].last_online = 900
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND)
check(g.storage.f3d.held_for == 2, f"by name: a hello without one: the one who was here last: {g.storage.f3d.held_for}")
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
check(g.storage.f3d.held_for == 1 and wp_has(wp_host, "iron-gear-wheel") == 30 and wp_has(g.storage.f3d.puppet, "steel-plate") == 9 and wp_bodies() == 1,
      f"by name: said later, its own player is played and the other has everything back: {g.storage.f3d.held_for} {wp_things(wp_host)}")
# ... an earlier bridge had chosen the host for this save (the last one here): the name sets it right; a choice stays.
for wp_chosen in (False, True):
    fresh_world()
    wp_friend, wp_host = wp_away(1, "friend", steel_plate=9), wp_away(2, "host", iron_gear_wheel=30)
    F.player_data[wp_host].last_online = 900
    wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND)
    send({"t": "bye"}, port=WP_PORTS[0])
    tick(1)
    if wp_chosen:
        wp_pick("host")
    wp_hello("f2", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
    check(g.storage.f3d.held_for == (2 if wp_chosen else 1), f"by name: the save's choice was another, /f3d-player {wp_chosen}: {g.storage.f3d.held_for}")

# ... a world the host played alone in Factorio, the bridge's own character still in it with what came before: a friend's
# Zenith that comes first plays the friend, and what that character carries is the host's.
fresh_world()
wp_hello("h1", WP_PORTS[0], cid=WP_HOST, pn="host")
wp_give(g.storage.f3d.puppet, iron_gear_wheel=30)
send({"t": "bye"}, port=WP_PORTS[0])
tick(1)
wp_friend = wp_away(2, "friend", steel_plate=9)
F.multiplayer = False
wp_host, _ = F.create_player(1, "host", 0.5, 0.5)
tick(5)
F.disconnect_player(wp_host)
F.multiplayer = True
wp_hello("f1", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
wp_st = wp_state(WP_PORTS[1])
wp_got = [sum(wp_has(w, n) for w in [wp_host, wp_friend] + [c for c in [wp_st.puppet] if c]) for n in ("iron-gear-wheel", "steel-plate")]
check(wp_has(wp_st.puppet, "iron-gear-wheel") == 0 and not wp_same(wp_host.character, wp_st.puppet) and wp_has(wp_friend, "steel-plate") + wp_has(wp_st.puppet, "steel-plate") == 9,
      f"by name: the host's world: a friend first has nothing of the host's: {wp_things(wp_st.puppet)}, together {wp_got}")
wp_hello("f1", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
wp_hello("h2", WP_PORTS[0], cid=WP_HOST, pn="host")
wp_hello("f1", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
check(g.storage.f3d.client.sid == "h2" and g.storage.f3d.held_for == 1 and wp_has(g.storage.f3d.puppet, "iron-gear-wheel") == 30
      and wp_has(g.storage.f3d.puppet, "steel-plate") == 0,
      f"by name: and the host, coming after, has everything: {g.storage.f3d.held_for} {wp_things(g.storage.f3d.puppet)}")

# 5. A visitor's Zenith stands in for the host, the save's only player, who then joins with Factorio: everything is the
# host's, nobody steers them but themselves, and the visitor gets a character of their own that stays theirs.
fresh_world()
wp_host = wp_away(1, "host", iron_gear_wheel=30)
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
wp_give(g.storage.f3d.puppet, steel_plate=2)
check(g.storage.f3d.held_for == 1, "a visitor: stands in for the only player")
wp_c = spawn("character", 0.5, 0.5, force="player")
F.connect_player(wp_host, wp_c)
tick(3)
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
wp_own = wp_unit(WP_PORTS[0])
check((wp_has(wp_c, "iron-gear-wheel"), wp_has(wp_c, "steel-plate"), wp_has(wp_c, "light-armor")) == (30, 2, 1) and wp_same(wp_host.character, wp_c),
      f"a visitor: the host joins and has everything: {wp_things(wp_c)}")
check(wp_own and wp_own != wp_c.unit_number and g.storage.f3d.client is None and wp_bodies() == 2, f"a visitor: and gets one of their own: {wp_own}")
send({"t": "bye"}, port=WP_PORTS[0])
tick(1)
wp_hello("f2", WP_PORTS[1], cid=WP_FRIEND, pn="friend")
check(wp_unit(WP_PORTS[1]) == wp_own and wp_has(wp_c, "iron-gear-wheel") == 30, f"a visitor: their own again after quitting, the host still here: {wp_unit(WP_PORTS[1])}, was {wp_own}")
F.disconnect_player(wp_host)
wp_hello("h1", WP_PORTS[2], cid=WP_HOST, pn="host")
check(wp_unit(WP_PORTS[1]) == wp_own and g.storage.f3d.held_for == 1 and g.storage.f3d.client.port == WP_PORTS[2]
      and wp_has(g.storage.f3d.puppet, "iron-gear-wheel") == 30,
      f"a visitor: the host leaves and comes with Zenith: stood in for, the visitor keeps theirs: {g.storage.f3d.held_for}")
# ... and the host in the game with both, Factorio and Zenith: the visitor's hello doesn't take the first place from them.
fresh_world()
wp_host = wp_away(1, "host", iron_gear_wheel=30)
wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
wp_c = spawn("character", 0.5, 0.5, force="player")
F.connect_player(wp_host, wp_c)
tick(3)
wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
for _ in range(3):
    wp_hello("f1", WP_PORTS[0], cid=WP_FRIEND, pn="friend")
    wp_hello("h1", WP_PORTS[1], cid=WP_HOST, pn="host")
check(wp_unit(WP_PORTS[1]) == wp_c.unit_number and wp_unit(WP_PORTS[0]) not in (None, wp_c.unit_number),
      f"a visitor: beside the host's Factorio and Zenith: {wp_unit(WP_PORTS[0])}, the host's {wp_unit(WP_PORTS[1])} is {wp_c.unit_number}")

# 6. Two players lose the network together for longer than a client is kept, and come back in either order, on the same
# ports or others, with a lasting id or (older Zeniths) without: each has their own character and what it carries.
for wp_ids in ((WP_HOST, WP_FRIEND), (None, None), (WP_HOST, None), (None, WP_FRIEND)):
    for wp_order in ((1, 0), (0, 1)):
        for wp_shift in (0, 2):
            fresh_world()
            wp_more = [{"cid": i} if i else {} for i in wp_ids]
            for wp_i in (0, 1, 0, 1, 0, 1):  # (one with an id beside one without waits until that one is known to live)
                wp_hello(f"n{wp_i}", WP_PORTS[wp_i], w=0, **wp_more[wp_i])
            wp_units = [wp_unit(WP_PORTS[i]) for i in (0, 1)]
            wp_give(wp_state(WP_PORTS[0]).puppet, steel_plate=11)
            tick(700)
            check(g.storage.f3d.client is None and None not in wp_units and len(set(wp_units)) == 2, "network lost: both are gone")
            for wp_i in wp_order:
                wp_hello(f"n{wp_i}", WP_PORTS[wp_i + wp_shift], **wp_more[wp_i])
            wp_after = [wp_unit(WP_PORTS[i + wp_shift]) for i in (0, 1)]
            check(wp_after == wp_units and wp_has(wp_state(WP_PORTS[wp_shift]).puppet, "steel-plate") == 11,
                  f"network lost: each their own again (ids {[bool(i) for i in wp_ids]}, order {wp_order}, ports +{wp_shift}): {wp_after}, were {wp_units}")
# ... and for a moment only: the same session from another port is the same client at once, without an id too.
fresh_world()
for wp_i in (0, 1):
    wp_hello(f"n{wp_i}", WP_PORTS[wp_i], w=0)
wp_units = [wp_unit(WP_PORTS[i]) for i in (0, 1)]
tick(300)
for wp_i in (1, 0):
    wp_hello(f"n{wp_i}", WP_PORTS[wp_i + 2])
check([wp_unit(WP_PORTS[i + 2]) for i in (0, 1)] == wp_units and [wp_state(WP_PORTS[i]) for i in (0, 1)] == [None, None],
      f"network lost for a moment: each their own from another port: {[wp_unit(WP_PORTS[i + 2]) for i in (0, 1)]}, were {wp_units}")


# 7. What the second player made comes back with their character: quickbar, clipboard with its history, undo; after a
# dropout, after a goodbye and with a new session, and also when they were dead at the time.
for wp_cid in (WP_FRIEND, None):
    for wp_how in ("dropout", "goodbye", "dead"):
        fresh_world()
        F.script_inventories = 0
        wp_more = {"cid": wp_cid} if wp_cid else {}
        wp_hello("h1", WP_PORTS[0], cid=WP_HOST)
        for wp_i in range(2):
            wp_hello("h1", WP_PORTS[0], cid=WP_HOST)
            wp_hello("f1", WP_PORTS[1], **wp_more)
        wp_marked(WP_PORTS[1], "iron-plate")
        wp_had = wp_unit(WP_PORTS[1])
        check(wp_marks(WP_PORTS[1]) == WP_MARKS, f"their things: there to begin with: {wp_marks(WP_PORTS[1])}")
        if wp_how == "dead":
            wp_state(WP_PORTS[1]).death = lua.table_from({"tick": g.game.tick, "x": 3.5, "y": 3.5, "surface": 1})
            wp_state(WP_PORTS[1]).respawn = lua.table_from({"tick": g.game.tick + 400, "surface": 1})
            wp_state(WP_PORTS[1]).puppet.destroy()
            tick(1)
        if wp_how == "goodbye":
            send({"t": "bye"}, port=WP_PORTS[1])
            tick(1)
        else:
            for _ in range(11):
                tick(60)
                wp_hello("h1", WP_PORTS[0], ticks=1, cid=WP_HOST)
        check(wp_state(WP_PORTS[1]) is None, "their things: the client is gone")
        wp_new_sid = "f2" if wp_how == "goodbye" and wp_cid else "f1"
        wp_hello(wp_new_sid, WP_PORTS[2], **wp_more)
        check(wp_marks(WP_PORTS[2]) == WP_MARKS and F.script_inventories == 4,
              f"their things: back after a {wp_how} (id {bool(wp_cid)}), quickbar, undo and clipboard are theirs: {wp_marks(WP_PORTS[2])}")
        check((wp_unit(WP_PORTS[2]) == wp_had) == (wp_how != "dead") and wp_unit(WP_PORTS[2]), f"their things: with a character after a {wp_how}")
        check(not list((g.storage.f3d_parked_rest or {}).keys()), "their things: nothing is left waiting")
# ... never somebody else's, who gets only a character when too many wait; what nobody comes back for is freed.
fresh_world()
F.script_inventories = 0
wp_hello("h1", WP_PORTS[0], cid=WP_HOST)
for wp_i in range(17):
    if wp_i % 8 == 0:
        wp_hello("h1", WP_PORTS[0], cid=WP_HOST)
    wp_hello(f"m{wp_i}", WP_PORTS[1])
    check(wp_marks(WP_PORTS[1])[5:] == [None] * 4, f"their things: a new client has nobody else's: {wp_marks(WP_PORTS[1])}")
    wp_marked(WP_PORTS[1], "iron-plate")
    send({"t": "bye"}, port=WP_PORTS[1])
    tick(1)
wp_n = len(list(g.storage.f3d_parked_rest.keys()))
check(wp_n == 16 and F.script_inventories == 16 * 4, f"their things: 16 wait, what the others had is freed: {wp_n}, {F.script_inventories} inventories")
# ... from an older bridge, which kept the characters alone.
g.storage.f3d_parked_rest = None
wp_hello("m16", WP_PORTS[2])
check(wp_unit(WP_PORTS[2]) and wp_marks(WP_PORTS[2])[5:] == [None] * 4, "their things: a save without them: the character alone, as before")


# 8. The save's player sits in a platform's hub: so does the bridge's character, and in the file after Save game too. One
# who stands on the deck stays there.
for wp_what, wp_kind, wp_at, wp_says, wp_in in (
        ("the player says it", "remote", (0.5, 0.5), True, True), ("only a view over a platform", "remote", (0.5, 0.5), False, True),
        ("only where the hub is", "character", (0.5, 0.5), False, True), ("on the deck", "character", (6.5, 6.5), False, False)):
    fresh_world()
    wp_plat = g.game.forces.player.create_space_platform(lua.table_from({"name": "wp", "planet": "nauvis", "starter_pack": "space-platform-starter-pack"}))
    wp_plat.apply_starter_pack()
    wp_host = wp_away(1, "host", steel_plate=11)
    wp_d = F.player_data[wp_host]
    wp_d.controller_type = g.defines.controllers[wp_kind]
    wp_d.physical_surface = wp_plat.surface
    wp_d.physical_position = lua.table_from({"x": wp_at[0], "y": wp_at[1]})
    wp_d.hub = wp_plat.hub if wp_says else None
    wp_hello(pn="host")
    wp_now = g.storage.f3d.puppet
    check(g.storage.f3d.held_for == 1 and wp_has(wp_now, "steel-plate") == 11 and wp_now.surface.name == wp_plat.surface.name
          and (wp_now.hub is not None and wp_same(wp_now.hub, wp_plat.hub)) == wp_in,
          f"saved aboard ({wp_what}): {'in the hub' if wp_in else 'beside it'}: {wp_now.surface.name} {wp_now.hub}")
    check(not list(wp_plat.surface.find_entities_filtered(lua.table_from({"type": "cargo-pod"})).values()), "saved aboard: no pod is left")

# 9. /f3d-first while the chosen one is dead, or was cut off since: they have the first character and keep it over the next
# dropout, and the one who played it has theirs.
for wp_how in ("dead", "cut off"):
    fresh_world()
    for _ in range(2):
        wp_hello("a1", WP_PORTS[0], cid=WP_HOST)
        wp_hello("b1", WP_PORTS[1], cid=WP_FRIEND)
    wp_marked(WP_PORTS[1], "iron-plate")
    wp_first, wp_second = wp_unit(WP_PORTS[0]), wp_unit(WP_PORTS[1])
    if wp_how == "dead":
        wp_body = wp_state(WP_PORTS[1]).puppet
        F["raise"]("on_entity_died", lua.table_from({"entity": wp_body}))
        wp_body.destroy()
        tick(1)
    F.commands["f3d-first"](lua.table_from({"name": "f3d-first", "parameter": "2"}))
    if wp_how == "cut off":
        for _ in range(11):
            tick(60)
            wp_hello("a1", WP_PORTS[0], ticks=1, cid=WP_HOST)
        check(wp_state(WP_PORTS[1]) is None, "/f3d-first, cut off: the chosen one is gone")
    wp_hello("b1", WP_PORTS[1], cid=WP_FRIEND)
    wp_hello("a1", WP_PORTS[0], cid=WP_HOST)
    check(wp_unit(WP_PORTS[1]) == wp_first and (wp_unit(WP_PORTS[0]) == wp_second) == (wp_how != "dead"),
          f"/f3d-first, {wp_how}: the two change: {wp_unit(WP_PORTS[1])} {wp_unit(WP_PORTS[0])}, were {wp_second} {wp_first}")
    check(wp_marks(WP_PORTS[1])[1:] == WP_MARKS[1:], f"/f3d-first, {wp_how}: and undo and clipboard go with their player: {wp_marks(WP_PORTS[1])}")
    tick(700)
    wp_hello("b1", WP_PORTS[1], cid=WP_FRIEND)
    check(wp_unit(WP_PORTS[1]) == wp_first and g.storage.f3d.client.sid == "b1",
          f"/f3d-first, {wp_how}: also after the next dropout: {wp_unit(WP_PORTS[1])}, the first is {wp_first}")

# 10. Somebody who says no name plays the first character while its player is away: undo and clipboard are each one's own.
fresh_world()
F.script_inventories = 0
wp_hello("a1", WP_PORTS[0], cid=WP_HOST)
wp_first = wp_unit(WP_PORTS[0])
wp_marked(WP_PORTS[0], "iron-plate")
send({"t": "bye"}, port=WP_PORTS[0])
tick(1)
wp_hello("b1", WP_PORTS[1], cid=WP_FRIEND)
check(wp_unit(WP_PORTS[1]) == wp_first and wp_marks(WP_PORTS[1])[1:] == [None] * 8, f"played meanwhile: the visitor has nobody's clipboard: {wp_marks(WP_PORTS[1])}")
wp_marked(WP_PORTS[1], "iron-plate")
g.storage.f3d.hist.next = 9
wp_hello("a2", WP_PORTS[2], cid=WP_HOST)
check(wp_unit(WP_PORTS[2]) == wp_first and wp_marks(WP_PORTS[2]) == WP_MARKS, f"played meanwhile: the owner has their own again: {wp_marks(WP_PORTS[2])}")
wp_hello("b1", WP_PORTS[1], cid=WP_FRIEND)
check(wp_unit(WP_PORTS[1]) != wp_first and wp_marks(WP_PORTS[1])[1:] == [9] + WP_MARKS[2:] and F.script_inventories == 8,
      f"played meanwhile: and the visitor theirs, with a character of their own: {wp_marks(WP_PORTS[1])} {F.script_inventories}")
F.multiplayer = False
