# Bridge test slice 93_new_worlds.py
# A server world nobody joined yet starts with Factorio's crash site (takeover.lua make_crash_site), and the character
# the bridge plays has a name over it for its own force (name_tag.lua). Each person new to it gets freeplay's first words
# with the welcome (intro.lua).

hello_new = {"t": "hello", "v": 1, "sid": "nw", "w": 1, "pn": "zen"}


def new_world(before=None):
    fresh_world()
    F.add_crash_site()
    if before:
        before()
    send(hello_new)
    tick(4)
    take()
    return g.storage.f3d.puppet


def carried(c, name):
    return c.get_item_count(name)


def ships():
    return len(F.crash_sites)


def again(sid):
    """The client starts over: another handshake."""
    tick(130)
    send(dict(hello_new, sid=sid))
    tick(4)
    take()


def tag_text():
    tag = g.storage.f3d.tag
    return tag.o.text if tag and tag.o.valid else None


def tags():
    return [t.text for t in F.texts.values() if t.valid]


# 1. Nothing near the spawn: one ship, once.
c = new_world()
check(ships() == 1 and g.storage.f3d_crash_site is True, f"a new server world gets the crash site ({ships()})")
site = F.crash_sites[1]
check((site.position[1], site.position[2]) == (-5, -6) and site.surface.index == 1 and g.game.surfaces[1].daytime == 0.7,
      "at freeplay's place and time of day")
check(site.ship["firearm-magazine"] == 8 and site.debris["iron-plate"] == 8 and site.parts is not None,
      "with the items and parts freeplay (or a mod through it) says")
check(carried(c, "firearm-magazine") == 2 and carried(c, "iron-plate") == 0 and carried(c, "stone-furnace") == 1,
      f"what lies in the wrecks is not in the character's kit too ({carried(c, 'firearm-magazine')}, {carried(c, 'iron-plate')})")
check(F.freeplay.disable_crashsite is True, "and freeplay is told not to make another")
again("nw2")
check(ships() == 1 and carried(c, "firearm-magazine") == 2, "a client that comes back makes no second ship and loses nothing")
F.create_player(2, "guest", 0.5, 0.5)
send(dict(hello_new, sid="nw2"))
tick(2)
take()
check(F.freeplay.crash_sites == 0 and ships() == 1, "nor does the first player who joins from Factorio")

# The character stands in what fell: out of it, and never into flames. (Fakes: chests that go by those names.)
def falls(*things):
    def drop(surface):
        for name, x, y in things:
            F.datas[spawn("wooden-chest", x, y, force="neutral")].name = name

    def before():
        F.on_crash_site = drop
    return before


FLAME = "crash-site-fire-flame"
c = new_world(falls((FLAME, 0.5, 0.5), (FLAME, 3.5, 0.5)))
check(c.position.x == 6 and c.position.y == 0, f"flames at the spawn: beside them ({c.position.x}, {c.position.y})")
c = new_world(falls(("crash-site-spaceship", 0.0, 0.0)))
check(c.position.x == 3 and c.position.y == 0, f"in the ship: out of it ({c.position.x}, {c.position.y})")
c = new_world(falls((FLAME, -8.5, 0.5)))
check(c.position.x == 0 and c.position.y == 0, "nothing burns where it stands: it stays")

# 2. Something is built near the spawn: nothing falls on it.
c = new_world(lambda: spawn("wooden-chest", 30.5, 0.5, force="player"))
check(ships() == 0 and F.freeplay.disable_crashsite is True and carried(c, "firearm-magazine") == 10,
      "a building near the spawn: no crash site, now or when a player joins, and the whole kit")
for e in list(g.game.surfaces[1].entities.values()):
    if e.name == "wooden-chest":
        e.destroy()
again("nw3")
check(ships() == 0, "nor later, when the building is gone")
new_world(lambda: (F.add_team("red"), spawn("wooden-chest", 30.5, 0.5, force="red")))
check(ships() == 0, "another team's building counts too")
new_world(lambda: spawn("wooden-chest", 90.5, 0.5, force="player"))
check(ships() == 1, "one far from the spawn does not")

# 3. Where there is nothing to do.
new_world(lambda: g.remote.call("freeplay", "set_disable_crashsite", True))
check(ships() == 0, "a mod turned the crash site off: none")
new_world(lambda: F.create_player(1, "first", 0.5, 0.5))
check(ships() == 0, "freeplay's first player was there already: none from the bridge")
c = new_world(lambda: F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "crash_site off"})))
check(ships() == 0 and F.freeplay.disable_crashsite is True and carried(c, "firearm-magazine") == 10,
      "/f3d-perf crash_site off: skipped, as before")
check(F.chart_asked["player 6,6"] and F.chart_asked["player -7,-7"], "the start is charted all the same, as freeplay does for its first player")

for lines in (["crash_site off"], ["crash_site off", "no_crash_site off"]):
    new_world(lambda: [F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": p})) for p in lines])
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "crash_site on"}))
    again("on-again")
    check(ships() == 0, f"switched on later ({lines}): the world was looked at already, none")


# Worlds that were played, with nothing built near the spawn. An older bridge's says so by what it kept of its client,
# and has freeplay's flags untouched (up to 0.2.1 nothing turned the crash site off).
def updated(old="0.2.1", **kept):
    for k, v in kept.items():
        g.storage.f3d[k] = v
    F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": old, "new_version": "0.3.4"}}}, recursive=True))


for kept in ("save_id", "puppet", "own_character"):
    c = new_world(lambda: updated(**{kept: "1-20" if kept == "save_id" else spawn("character", 300.5, 0.5, force="player")}))
    check(ships() == 0 and g.game.surfaces[1].daytime != 0.7 and g.storage.f3d_crash_site is False,
          f"a world an older bridge played ({kept}): none, and the day stays")
new_world(updated)
check(ships() == 1, "a world an older bridge was in but nobody played: still new")


def old_tick():
    g.game.tick = 12 * 60 * 60 * 60


new_world(old_tick)
check(ships() == 1, "a server that waited for hours for its first player: still new")


def explored(cx, cy):
    g.storage.f3d.explored = lua.table_from({1: {cx: {cy: True}}}, recursive=True)


new_world(lambda: explored(0, -6))
check(ships() == 0, "a world whose character has been further than it sees from the spawn: none")
new_world(lambda: explored(-5, 5))
check(ships() == 1, "what it sees from the spawn does not count")

# 4. The name over the character.
c = new_world()
check(tags() == ["zen (Zenith)"] and tag_text() == "zen (Zenith)", f"the account's name, never bare ({tags()})")
tag = g.storage.f3d.tag.o
check(tag.target.entity.unit_number == c.unit_number and [f.name for f in tag.forces.values()] == ["player"],
      "over the character, for its own force only")
again("nt2")
check(len(F.texts) == 1 and tags() == ["zen (Zenith)"], "a new handshake keeps the one there is")
for name, want in (("[color=red]Bob[/color]", "Bob (Zenith)"), ("[item=iron-plate]", "Zenith"), ("a\n[b", "ab (Zenith)"),
                   ("é" * 50, "é" * 19 + " (Zenith)"), (None, "Zenith")):
    msg = dict(hello_new, sid="nt2", pn=name)
    if name is None:
        del msg["pn"]
    send(msg)
    tick(1)
    take()
    check(tags() == [want], f"the hello says {name!r}: {tags()}")


def set_tag(on):
    g.settings["global"]["f3d-name-tag"].value = on
    F["raise"]("on_runtime_mod_setting_changed", lua.table_from({"setting": "f3d-name-tag", "setting_type": "runtime-global"}))


set_tag(False)
check(tags() == [] and g.storage.f3d.tag is None, "the map setting off takes it away")
set_tag(True)
check(tags() == ["Zenith"], "and on brings it back")
c.destroy()
send(dict(hello_new, sid="nt2"))
tick(4)
take()
check(g.storage.f3d.puppet is not None and tags() == ["zen (Zenith)"], f"another character gets its own ({tags()})")
# The owner of the account joins from Factorio and takes the character over: Factorio writes their name.
F.create_player(3, "zen", 0.5, 0.5)
send(dict(hello_new, sid="nt2"))
tick(2)
take()
check(g.storage.f3d.puppet.player is not None and tags() == [], f"a player's own character has no tag ({tags()})")
F.disconnect_player(F.players[3])
send(dict(hello_new, sid="nt2"))
tick(2)
take()
check(tags() == ["zen (Zenith)"], f"the stand-in for a player who left has one ({tags()})")

# A save gives the character to its away player: Factorio's name only, then the stand-in has its own again.
F.commands["f3d-save"](lua.table_from({"name": "f3d-save", "parameter": "w"}))
check(g.storage.f3d.puppet is None and g.storage.f3d.tag is None and tags() == [], f"none in the saved file ({tags()})")
tick(10)
take()
check(tags() == ["zen (Zenith)"], f"and one again after it ({tags()})")

# 5. A second client's character stays when it leaves: without the name, which comes back with the client.
new_world()
hello_b = {"t": "hello", "v": 1, "sid": "second", "w": 1, "pn": "bea"}
for i in range(3):
    send(hello_b, port=PORT_B)
    tick(4)
    take_by_port()
    check(sorted(tags()) == ["bea (Zenith)", "zen (Zenith)"], f"two clients, two names, visit {i + 1} ({tags()})")
    send({"t": "bye"}, port=PORT_B)
    tick(1)
    take_by_port()
    check(tags() == ["zen (Zenith)"] and g.storage.f3d_parked["second"].valid, f"the one who left has none ({tags()})")
send({"t": "bye"})
tick(1)
take()
check(tags() == [] and g.storage.f3d.puppet.valid, f"nor has the first client's when it leaves ({tags()})")
F.create_player(4, "other", 0.5, 0.5)
tick(2)
check(tags() == [], f"or while others come and go ({tags()})")
again("back")
check(tags() == ["zen (Zenith)"], f"it is back with the client ({tags()})")


# 6. Freeplay's first words: `welcome.intro`, for each person the first time they come to a new world.
here = {}  # port -> the hello of the client there


def met(port=CLIENT_PORT, **hello):
    """What `intro` the welcome of a client that starts has; None for a welcome without."""
    if port in here:
        del here[port]
    for other, said in here.items():
        send(said, port=other)  # (still there: a silent one's place is taken)
    here[port] = {k: v for k, v in dict(hello_new, **hello).items() if v is not None}
    send(here[port], port=port)
    tick(4)
    found = [m.get("intro") for m in take_by_port().get(port, []) if m["t"] == "welcome"]
    check(len(found) == 1, f"one welcome for {hello}: {found}")
    return found[0] if found else "no welcome"


def left(port=CLIENT_PORT):
    del here[port]
    send({"t": "bye"}, port=port)
    tick(1)
    take_by_port()


def intro_world(before=None):
    here.clear()
    fresh_world()
    F.add_crash_site()
    if before:
        before()


intro_world()
check(met(sid="i1") == ["msg-intro"], "a new world: the first person is told")
check(met(sid="i2") == ["msg-intro"], "a welcome within 10 s of it, as after a lost one, has it again")
tick(700)
check(met(sid="i3") is None, "later ones don't")
check(met(port=PORT_B, sid="b1", pn="bea") == ["msg-intro"], "a second person is told when they come")
left(PORT_B)
tick(700)
check(met(port=PORT_B, sid="b2", pn="bea") is None, "and not again the next day")
left(PORT_B)
left()
check(met(sid="i4", pn="cy") == ["msg-intro"], "nor does it matter whose character they get")
F.create_player(7, "dee", 0.5, 0.5)
check(met(port=PORT_B, sid="b3", pn="dee") is None, "one who joined from Factorio was told there")
left(PORT_B)
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.4", "new_version": "0.3.5"}}}, recursive=True))
tick(700)
check(met(sid="i5", pn="cy") is None, "a new bridge remembers who was told")

intro_world()
check(met(sid="u1", pn=None) == ["msg-intro"], "a client that names no account is told")
tick(700)
check(met(sid="u2", pn=None) is None and met(sid="u3") is None, "once, also when it names one later")
left()
check(met(sid="u4", pn="eve") == ["msg-intro"], "the next name is somebody else")
intro_world()
met(sid="n1", pn=None)
send(dict(hello_new, sid="n1"))  # the same client, its name found
tick(700)
check(met(port=PORT_B, sid="n2", pn="bea") == ["msg-intro"], "one who named themselves meanwhile isn't taken for the next to come")

for what, before in (
        ("someone built near the spawn", lambda: spawn("wooden-chest", 30.5, 0.5, force="player")),
        ("a player was there before", lambda: F.create_player(1, "first", 0.5, 0.5)),
        ("an older bridge played it", lambda: updated(save_id="1-20")),
        ("a mod skips it", lambda: g.remote.call("freeplay", "set_skip_intro", True))):
    intro_world(before)
    check(met(sid="o1", pn=None) is None, f"{what}: no intro")



def space_age():
    g.script.active_mods["space-age"] = "2.1.23"


intro_world(space_age)
check(met(sid="s1") == ["msg-intro-space-age"], "with Space Age its own text")
intro_world(lambda: g.remote.call("freeplay", "set_custom_intro_message", lua.table_from(["", ["my-mod.hello", 3], "!"], recursive=True)))
check(met(sid="m1") == ["", ["my-mod.hello", 3], "!"], "a mod's own words go as they are")
intro_world(lambda: g.remote.call("freeplay", "set_custom_intro_message", "x" * 9000))
check(met(sid="m2") is None, "but not a text the welcome couldn't carry")
intro_world(lambda: F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "crash_site off"})))
check(met(sid="c1") == ["msg-intro"], "without the crash site the world is as new")
