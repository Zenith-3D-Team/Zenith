# Bridge test slice 92_played_in_factorio.py
# A world made in Zenith (a character, no player), opened in Factorio in single-player with the bridge on, and played
# in Zenith again: the bridge stands in for the player who is there now, with everything. Somebody who only joined the
# server is never taken for them, nor is anybody by name alone: the client is told once how to put two characters together.

PF_HELLO = {"t": "hello", "v": 1, "w": 1, "pn": "zen"}
PF_KIT = ("burner-mining-drill", "stone-furnace")


def pf_same(a, b):
    return a is not None and b is not None and a.valid and b.valid and a.unit_number == b.unit_number


def pf_has(c, name):
    if c is None:
        return -1
    return sum(c.get_inventory(i).get_item_count(name) for i in (
        g.defines.inventory.character_main, g.defines.inventory.character_guns, g.defines.inventory.character_ammo,
        g.defines.inventory.character_armor, g.defines.inventory.character_trash))


def pf_give(c, name, count):
    c.get_main_inventory().insert(lua.table_from({"name": name, "count": count}))


def pf_characters():
    return len(list(g.game.surfaces[1].find_entities_filtered(lua.table_from({"type": "character"})).values()))


def pf_hello(sid, **more):
    send({**PF_HELLO, "sid": sid, **more})
    tick(4)
    take()
    return g.storage.f3d.puppet


def pf_made_in_zenith():
    """A new world on Zenith's server, played a while."""
    fresh_world()
    own = pf_hello("pf1")
    own.teleport(lua.table_from({"x": 40.5, "y": 12.5}))
    pf_give(own, "iron-gear-wheel", 30)
    own.get_inventory(g.defines.inventory.character_armor).insert(lua.table_from({"name": "light-armor", "count": 1}))
    return own


def pf_alone(own, index=1, name="zen", lines=True, client=True):
    """The save opened in single-player. `lines`: the save has Zenith's lines for its first player (first_player.lua).
    `client`: Zenith's client is still in the save, as in one saved while it plays."""
    if not client:
        send({"t": "bye"})
        tick(1)
    take()
    F.multiplayer = False
    player, fresh = F.create_player(index, name, 0.5, 0.5)
    if lines:
        player.set_controller(lua.table_from({"type": g.defines.controllers.character, "character": own}))
        fresh.destroy()
    tick(700)  # (longer than a client that is gone is kept)
    take()
    return player


def pf_back(player, sid, keep=False, **more):
    """Loaded on Zenith's server again: its player is away. `keep`: their logged-off character's LuaEntity stays valid."""
    F.disconnect_player(player, keep)
    F.multiplayer = True
    return pf_hello(sid, **more)


def pf_friend_left(name="friend"):
    """A friend joins the server with Factorio as player 1, and leaves with 9 copper plates."""
    friend, _ = F.create_player(1, name, 0.5, 0.5)
    pf_give(friend.character, "copper-plate", 9)
    F.disconnect_player(friend)
    return friend


def pf_copper(player):
    return player.get_main_inventory().get_item_count("copper-plate")


def pf_told():
    """What the client was told of a player of its name, in the messages so far."""
    return [m["text"] for m in of_type(take(), "msg") if "/f3d-player" in m["text"]]


def pf_say(sid, **more):
    """A hello, its whole handshake and two steps, and what it was told: at the first step, once it can be read."""
    send({**PF_HELLO, "sid": sid, **more})
    tick(30)
    check(pf_told() == [], "split: nothing is said while the world still loads")
    send({"t": "walk", "d": 4})
    tick(2)
    send({"t": "walk", "d": 4})
    tick(2)
    send({"t": "walk", "d": -1})
    tick(1)
    return pf_told()


# 1. There and back, twice; with the client still in the save, and without; whatever its Factorio's account is called.
for pf_client in (True, False):
    pf_what = "played in Factorio" + ("" if pf_client else ", no client in the save")
    pf_own = pf_made_in_zenith()
    pf_kit = {n: pf_has(pf_own, n) for n in PF_KIT}
    pf_p = pf_alone(pf_own, client=pf_client)
    check(pf_same(pf_p.character, pf_own), f"{pf_what}: the player has Zenith's character")
    pf_give(pf_own, "steel-plate", 11)
    pf_own.teleport(lua.table_from({"x": 60.5, "y": -20.5}))
    pf_c = pf_back(pf_p, "pf2", pn="somebody")
    check(g.storage.f3d.owner_index == 1 and g.storage.f3d.held_for == 1, f"{pf_what}: back in Zenith the bridge stands in for the player: {g.storage.f3d.owner_index}")
    check((pf_has(pf_c, "iron-gear-wheel"), pf_has(pf_c, "steel-plate"), pf_has(pf_c, "light-armor")) == (30, 11, 1)
          and (pf_c.position.x, pf_c.position.y) == (60.5, -20.5),
          f"{pf_what}: with what they had, from both games, where they were: {pf_has(pf_c, 'iron-gear-wheel')} {pf_has(pf_c, 'steel-plate')} {pf_c.position.x}")
    check({n: pf_has(pf_c, n) for n in PF_KIT} == pf_kit and pf_characters() == 1,
          f"{pf_what}: no second starter kit, no second character: {pf_characters()}")
    # Factorio again, now with its player in the save, after an update of the bridge; and Zenith again.
    pf_give(pf_c, "coal", 5)
    F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.4", "new_version": "0.3.5"}}}, recursive=True))
    F.multiplayer = False
    F.connect_player(pf_p, spawn("character", 60.5, -20.5, force="player"))
    if not pf_client:
        pf_hello("pf3")  # (hybrid: Zenith beside the single-player game)
    tick(700)
    take()
    pf_c = pf_back(pf_p, "pf4")
    check(g.storage.f3d.held_for == 1 and (pf_has(pf_c, "iron-gear-wheel"), pf_has(pf_c, "steel-plate")) == (30, 11) and pf_characters() == 1,
          f"{pf_what}: and a second time: {pf_has(pf_c, 'iron-gear-wheel')} {pf_characters()}")

# 2. A save without the lines (not saved by Zenith's own Save): the player starts anew in Factorio, the bridge's
# character stands in the world. Back in Zenith it is one again, where the player was.
pf_own = pf_made_in_zenith()
pf_p = pf_alone(pf_own, lines=False, client=False)
pf_give(pf_p.character, "steel-plate", 11)
pf_p.character.teleport(lua.table_from({"x": 15.5, "y": 3.5}))
check(pf_characters() == 2, "played in Factorio, a character of their own: two in the world")
pf_c = pf_back(pf_p, "pf2")
check(g.storage.f3d.held_for == 1 and (pf_has(pf_c, "iron-gear-wheel"), pf_has(pf_c, "steel-plate"), pf_has(pf_c, "light-armor")) == (30, 11, 1)
      and pf_c.position.x == 15.5 and pf_characters() == 1,
      f"played in Factorio, a character of their own: one in Zenith, with the things of both: {pf_has(pf_c, 'iron-gear-wheel')} {pf_has(pf_c, 'steel-plate')} {pf_characters()}")

# 3. A friend who joined the server and left again: not the bridge's to play, before and after the owner's Factorio.
pf_own = pf_made_in_zenith()
pf_friend = pf_friend_left()
send({"t": "bye"})
tick(1)
g.storage.f3d.recheck = True  # (as after a load)
pf_c = pf_hello("pf2")
check(pf_same(pf_c, pf_own) and not g.storage.f3d.owner_index, "a friend who joined and left: the bridge goes on with its own character")
pf_p = pf_alone(pf_own, index=2)
check(pf_same(pf_p.character, pf_own) and pf_friend.get_main_inventory().get_item_count("copper-plate") == 9 and g.storage.f3d.held_for is None,
      "a friend who joined and left: nobody stands in for them in the owner's single-player game")
pf_c = pf_back(pf_p, "pf3")
check(g.storage.f3d.owner_index == 2 and pf_has(pf_c, "iron-gear-wheel") == 30 and pf_has(pf_c, "copper-plate") == 0
      and pf_friend.get_main_inventory().get_item_count("copper-plate") == 9,
      f"a friend who joined and left: back in Zenith the owner is played, the friend keeps their things: {g.storage.f3d.owner_index}")

# 4. `/f3d-player none` said on the server stays: the bridge plays a character of its own.
pf_own = pf_made_in_zenith()
F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": "none"}))
pf_p = pf_alone(pf_own)
pf_c = pf_back(pf_p, "pf2")
check(not g.storage.f3d.owner_index and pf_p.get_main_inventory().get_item_count("iron-gear-wheel") == 30,
      "told to play nobody: that stays, and the player keeps their things")


# 5. A player of the client's name is away with a character of their own while the bridge plays another. The same save may
# be one an older bridge left split or one a friend joined and left: nothing changes hands, the client is told once.
def pf_split(own_name="zen"):
    fresh_world()
    pf_hello("pf1", pn=None)
    loose = g.storage.f3d.puppet
    send({"t": "bye"})
    tick(1)
    take()
    player = F.make_offline_player(1, own_name, 25.5, 6.5)
    player.get_main_inventory().insert(lua.table_from({"name": "steel-plate", "count": 11}))
    pf_give(loose, "iron-gear-wheel", 30)
    return player, loose


def pf_pick(name):
    F.commands["f3d-player"](lua.table_from({"name": "f3d-player", "parameter": name}))
    tick(2)
    take()
    return g.storage.f3d.puppet


pf_p, pf_loose = pf_split()
pf_loose.begin_crafting(lua.table_from({"recipe": "transport-belt", "count": 2}))
g.storage.f3d.quickbar = lua.table_from({"page": 1, "sel": 0, "items": {4: "stone-furnace"}}, recursive=True)
pf_main = pf_loose.get_main_inventory()
while pf_main.insert(lua.table_from({"name": "stone", "count": 50})):  # full: more than fits beside the player's things
    pass
pf_stone, F.spilled = pf_has(pf_loose, "stone"), lua.table_from([])
pf_said = pf_say("pf2")
check(pf_same(g.storage.f3d.puppet, pf_loose) and not g.storage.f3d.owner_index and pf_p.get_main_inventory().get_item_count("steel-plate") == 11,
      "split: the player's name alone puts nothing together, both stay as they are")
check(len(pf_said) == 1 and "zen" in pf_said[0] and "/f3d-player zen" in pf_said[0], f"split: the client is told how to: {pf_said}")
send({"t": "bye"})
tick(1)
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.4", "new_version": "0.3.5"}}}, recursive=True))
pf_said = pf_say("pf3")
check(pf_said == [], f"split: once, also after an update of the bridge: {pf_said}")
pf_c = pf_pick("zen")
check(g.storage.f3d.held_for == 1 and not pf_loose.valid and pf_characters() == 1 and (pf_c.position.x, pf_c.position.y) == (25.5, 6.5),
      f"split: /f3d-player puts them together, one character: {g.storage.f3d.held_for} {pf_characters()}")
pf_ground = {}
for pf_i in F.spilled.values():
    pf_ground[pf_i["name"]] = pf_ground.get(pf_i["name"], 0) + pf_i["count"]
check((pf_has(pf_c, "steel-plate"), pf_has(pf_c, "iron-gear-wheel") + pf_ground.get("iron-gear-wheel", 0)) == (11, 30)
      and pf_has(pf_c, "stone") + pf_ground.get("stone", 0) == pf_stone and pf_ground,
      f"split: the things of both, what doesn't fit on the ground: {pf_ground}, stone {pf_has(pf_c, 'stone')} of {pf_stone}")
check(pf_c.crafting_queue is not None and pf_c.crafting_queue[1].recipe == "transport-belt" and pf_c.crafting_queue[1].count == 2,
      "split: what the other one was crafting is made on")
check(pf_p.get_quick_bar_slot(1, 4) is not None, "split: and Zenith's quickbar is the player's")
# The name said late, as a client may in its first hellos: told then. Another name, or the switch off: nothing.
pf_split()
check(pf_say("pf2", pn=None) == [], "split: a client that says no name is told nothing")
pf_said = pf_say("pf2", w=1)
check(len(pf_said) == 1, f"split: and is once it says it: {pf_said}")
pf_split("me")
check(pf_say("pf2") == [], "split, the player has another name: nothing is said")
pf_split()
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "zenith_join off"}))
check(pf_say("pf2") == [], "split, zenith_join off: nothing is said")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "zenith_join default"}))
pf_split()
pf_pick("none")
check(pf_say("pf2") == [], "split, told to play nobody: nothing is said")

# 6. The friend's own Zenith says the first hello after an update: the host's character stays whole.
pf_own = pf_made_in_zenith()
pf_friend = pf_friend_left()
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.3", "new_version": "0.3.4"}}}, recursive=True))
pf_c = pf_hello("pf2", pn="friend")
check(pf_same(pf_c, pf_own) and (pf_has(pf_own, "iron-gear-wheel"), pf_has(pf_own, "light-armor")) == (30, 1) and not g.storage.f3d.owner_index
      and g.storage.f3d.held_for is None and pf_copper(pf_friend) == 9,
      "a friend's Zenith first after an update: the host's character isn't touched, nor the friend's things")

# 7. A logged-off character whose LuaEntity stays valid is the player's: not emptied, not removed.
for pf_client in (True, False):
    pf_what = "logged off but valid" + ("" if pf_client else ", no client in the save")
    pf_own = pf_made_in_zenith()
    pf_p = pf_alone(pf_own, client=pf_client)
    pf_c = pf_back(pf_p, "pf2", keep=True)
    check(pf_own.valid and not pf_same(pf_c, pf_own) and g.storage.f3d.held_for == 1 and pf_has(pf_c, "iron-gear-wheel") == 30,
          f"{pf_what}: it stays, the bridge's stand-in has the things: {pf_own.valid} {pf_has(pf_c, 'iron-gear-wheel')}")
# As an older bridge in the player's Factorio leaves it, with nothing noted.
pf_own = pf_made_in_zenith()
pf_p = pf_alone(pf_own, client=False)
pf_s = g.storage.f3d
pf_s.alone, pf_s.played_for, pf_s.owner_checked, pf_s.own_character = None, None, True, pf_own
pf_back(pf_p, "pf2", keep=True)
pf_c = pf_pick("zen")
check(pf_own.valid and not pf_same(pf_c, pf_own) and pf_has(pf_c, "iron-gear-wheel") == 30,
      "logged off but valid, played with an older bridge: /f3d-player leaves it alone too")

# 8. Player 1 is a friend who is away, the owner is player 2 and known as the client's (by joining, or picked), and the
# save is opened in single-player with the client still in it.
for pf_how in ("claim", "pick"):
    pf_own = pf_made_in_zenith()
    pf_friend = pf_friend_left()
    if pf_how == "claim":
        pf_p, _ = F.create_player(2, "zen", 0.5, 0.5)
        tick(2)
        F.disconnect_player(pf_p)
    else:
        pf_p = F.make_offline_player(2, "zen", 25.5, 6.5)
        pf_pick("zen")
    tick(2)
    take()
    pf_held = g.storage.f3d.held_for
    F.multiplayer = False
    tick(2)  # (their player isn't there yet)
    check(pf_held == 2 and pf_copper(pf_friend) == 9 and pf_characters() == 1, f"{pf_how}, single-player: nobody there yet, nothing changes hands: {pf_held}")
    F.connect_player(pf_p, spawn("character", 25.5, 6.5, force="player"))
    tick(3)
    check(pf_same(g.storage.f3d.puppet, pf_p.character) and pf_has(pf_p.character, "iron-gear-wheel") == 30 and pf_copper(pf_friend) == 9
          and g.storage.f3d.held_for is None and pf_characters() == 1,
          f"{pf_how}, single-player: the owner has their things, the friend's stay with the friend: {pf_copper(pf_friend)} {g.storage.f3d.held_for}")
    # Dead in single-player: they are told, and the Respawn button works for player 2.
    pf_d = F.player_data[pf_p]
    pf_d.character.destroy()
    pf_d.character = None
    pf_d.ticks_to_respawn = 0
    g.storage.f3d.recheck = True
    take()
    tick(40)
    check(of_type(take(), "dead"), f"{pf_how}, single-player: the owner as player 2 is dead, and the client is told")
    send({"t": "respawn"})
    tick(1)
    check(pf_d.ticks_to_respawn is None, f"{pf_how}, single-player: Respawn works for them")

# 9. An older bridge's save whose player is there already (no event names them), played in single-player with this one.
for pf_index in (1, 2):
    pf_own = pf_made_in_zenith()
    pf_friend = pf_friend_left() if pf_index == 2 else None
    send({"t": "bye"})
    tick(1)
    take()
    pf_p = F.make_offline_player(pf_index, "zen", 25.5, 6.5)
    F.multiplayer = False
    F.connect_player(pf_p, spawn("character", 25.5, 6.5, force="player"))
    pf_give(pf_p.character, "steel-plate", 11)
    tick(5)
    pf_c = pf_back(pf_p, "pf2", pn="somebody")
    check(g.storage.f3d.held_for == pf_index and (pf_has(pf_c, "iron-gear-wheel"), pf_has(pf_c, "steel-plate"), pf_has(pf_c, "copper-plate")) == (30, 11, 0)
          and pf_characters() == 1 and (not pf_friend or pf_copper(pf_friend) == 9),
          f"player {pf_index} of an older save, played in single-player: theirs from then on: {g.storage.f3d.held_for} {pf_has(pf_c, 'iron-gear-wheel')}")

# 10. The quickbar set in Zenith comes along, once: a slot the player empties in Factorio stays empty.
pf_own = pf_made_in_zenith()
g.storage.f3d.quickbar = lua.table_from({"page": 1, "sel": 0, "items": {3: "transport-belt", 5: "coal"}}, recursive=True)
pf_p = pf_alone(pf_own, client=False)
check(pf_p.get_quick_bar_slot(1, 3) is not None and pf_p.get_quick_bar_slot(1, 5) is not None, "Zenith's quickbar is the player's in Factorio")
pf_p.set_quick_bar_slot(1, 5, None)
tick(5)
F.disconnect_player(pf_p)
F.multiplayer = True
send({**PF_HELLO, "sid": "pf2"})
tick(30)
pf_qb = of_type(take(), "qb")
check(pf_qb and "transport-belt" in json.dumps(pf_qb[-1]) and "coal" not in json.dumps(pf_qb[-1]) and pf_p.get_quick_bar_slot(1, 5) is None,
      f"and in Zenith again, without the slot they emptied: {pf_qb[-1:]}")

# 11. Saved in Zenith while its character was dead, played on in Factorio: stood in for where the player is, not at the spawn.
pf_own = pf_made_in_zenith()
F["raise"]("on_entity_died", lua.table_from({"entity": pf_own}))
pf_own.destroy()
tick(1)
check(g.storage.f3d.respawn is not None, "dead in Zenith")
pf_p = pf_alone(None, lines=False, client=False)
pf_p.character.teleport(lua.table_from({"x": 33.5, "y": 9.5}))
pf_c = pf_back(pf_p, "pf2")
check((pf_c.position.x, pf_c.position.y) == (33.5, 9.5) and g.storage.f3d.held_for == 1, f"dead in Zenith, played in Factorio: {pf_c.position.x}, {pf_c.position.y}")

# 12. With the Zeniths' lasting ids (91_own_character_back.py). The owner played alone in Factorio, and a friend's Zenith is the
# first on the server again: it gets a character of its own, and the owner's Zenith the player's, with everything.
PF_ME = "a" * 32
PF_THEIRS = {"sid": "fr1", "cid": "b" * 32, "pn": "friend"}
for pf_pn in ("zen", None):  # (None: the owner's Zenith knows no account, so nothing but the id says whose it is)
    fresh_world()
    pf_own = pf_hello("pf1", cid=PF_ME, pn=pf_pn)
    pf_give(pf_own, "iron-gear-wheel", 30)
    pf_p = pf_alone(pf_own)
    pf_give(pf_p.character, "steel-plate", 11)
    F.disconnect_player(pf_p)
    F.multiplayer = True
    for pf_more, pf_port in ((PF_THEIRS, PORT_B), ({"sid": "pf2", "cid": PF_ME, "pn": pf_pn}, CLIENT_PORT), (PF_THEIRS, PORT_B)):
        send({**PF_HELLO, **pf_more}, port=pf_port)  # (one who played the owner's meanwhile says hello again)
        tick(4)
        take_by_port()
    pf_c, pf_other = g.storage.f3d.puppet, g.storage.f3d_extra and g.storage.f3d_extra[PORT_B]
    pf_other = pf_other and pf_other.puppet
    check(g.storage.f3d.client.cid == PF_ME and g.storage.f3d.held_for == 1 and (pf_has(pf_c, "iron-gear-wheel"), pf_has(pf_c, "steel-plate")) == (30, 11),
          f"played in Factorio, a friend's Zenith first on the server ({pf_pn}): the owner's has the player's things: {g.storage.f3d.held_for} {pf_has(pf_c, 'iron-gear-wheel')}")
    check(pf_other and not pf_same(pf_other, pf_c) and pf_has(pf_other, "iron-gear-wheel") == 0,
          f"played in Factorio, a friend's Zenith first on the server ({pf_pn}): the friend's has a character of its own: {pf_has(pf_other, 'iron-gear-wheel')}")
# A friend who once joined with Factorio plays the host's character in Zenith while the host is away: they aren't told to
# put it together with their own. The host is, in a save that is split.
fresh_world()
pf_own = pf_hello("pf1", cid=PF_ME, pn=None)
pf_friend = pf_friend_left()
send({"t": "bye"})
tick(1)
take()
pf_said = pf_say(**PF_THEIRS)
check(pf_same(g.storage.f3d.puppet, pf_own) and pf_said == [], f"a friend's Zenith plays the host's character meanwhile: not told to take it: {pf_said}")
pf_split()
pf_said = pf_say("pf2", cid=PF_ME)
check(len(pf_said) == 1, f"split, with an id: the client is told how to: {pf_said}")

# 13. The player who played alone was looking at the map when it was saved; or is gone from the game: then nobody, not
# whoever joined last.
pf_own = pf_made_in_zenith()
pf_p = pf_alone(pf_own)
F.player_data[pf_p].controller_type = g.defines.controllers.remote
pf_c = pf_back(pf_p, "pf2")
check(g.storage.f3d.held_for == 1 and pf_has(pf_c, "iron-gear-wheel") == 30, "saved in the remote view: they are stood in for as well")
pf_own = pf_made_in_zenith()
pf_friend = pf_friend_left()
pf_p = pf_alone(pf_own, index=2)
F.disconnect_player(pf_p)
F.players[2], F.players_by[2], F.players_by["zen"] = None, None, None
F.multiplayer = True
pf_c = pf_hello("pf2", pn="somebody")
check(not g.storage.f3d.owner_index and pf_copper(pf_friend) == 9 and pf_has(pf_c, "copper-plate") == 0,
      f"who played alone was removed from the game: the friend isn't played instead: {g.storage.f3d.owner_index}")
F.multiplayer = True
