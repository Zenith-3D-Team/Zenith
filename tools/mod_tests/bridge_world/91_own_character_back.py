# Bridge test slice 91_own_character_back.py
# On a server each player gets their own character back when their Zenith comes back with a new session id: after a
# goodbye, after the save was loaded and after a bridge update (the hello's lasting id, `cid`). Nobody gets one that
# waits for another id; two Zeniths with one user folder keep two; clients without an id go as before.

OC_A, OC_B, OC_C = ("a" * 32, "b" * 32, "c" * 32)
OC_PORTS = [CLIENT_PORT + 20 + i for i in range(12)]


def oc_hello(sid, port, cid=None, w=0, **more):
    msg = {"t": "hello", "v": 1, "sid": sid, "w": w, **more}
    if cid is not None:
        msg["cid"] = cid
    send(msg, port=port)
    tick(1)


def oc_bye(port):
    send({"t": "bye"}, port=port)
    tick(1)


def oc_state(port):
    if g.storage.f3d.client and g.storage.f3d.client.port == port:
        return g.storage.f3d
    return g.storage.f3d_extra and g.storage.f3d_extra[port]


def oc_unit(port):
    st = oc_state(port)
    return st.puppet.unit_number if st and st.puppet else None


def oc_told(port, text):
    """Whether that client was sent a `msg` with this text since the last F.take_sent()."""
    return any(text in said for said in texts(take_by_port().get(port, [])))


def oc_first_cmd(arg=None):
    """/f3d-first, as the server's console: what it printed."""
    lua.execute("oc_lines = {} rcon.print = function(t) oc_lines[#oc_lines + 1] = tostring(t) end")
    F.commands["f3d-first"](lua.table_from({"name": "f3d-first", **({"parameter": arg} if arg else {})}))
    return "\n".join(g.oc_lines.values())


def oc_wait(ticks, *alive):
    """Ticks go by; the clients in `alive` (sid, port, cid) say hello every second, as a live Zenith does."""
    for _ in range(ticks // 60):
        tick(59)
        for sid, port, cid in alive:
            oc_hello(sid, port, cid, w=1)


def oc_world():
    fresh_world()
    F.multiplayer = True
    oc_hello("a1", OC_PORTS[0], OC_A)
    oc_hello("b1", OC_PORTS[1], OC_B)
    a, b = oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])
    check(a and b and a != b, f"own character: two Zeniths play two: {a} {b}")
    return a, b


# 1. The second player quits and comes back: a new session and a new port.
oc_a, oc_b = oc_world()
oc_state(OC_PORTS[1]).puppet.get_main_inventory().insert(lua.table_from({"name": "iron-gear-wheel", "count": 7}))
oc_bye(OC_PORTS[1])
oc_hello("b2", OC_PORTS[2], OC_B)
check(oc_unit(OC_PORTS[2]) == oc_b
      and oc_state(OC_PORTS[2]).puppet.get_main_inventory().get_item_count("iron-gear-wheel") == 7,
      f"own character: quit and back, the same one with what it carries: {oc_unit(OC_PORTS[2])}, was {oc_b}")

# 2. The same while the first player is away: its own, not the first one's, whose player gets that one back.
oc_bye(OC_PORTS[2])
oc_bye(OC_PORTS[0])
oc_hello("b3", OC_PORTS[3], OC_B)
check(oc_unit(OC_PORTS[3]) == oc_b and g.storage.f3d.client is None,
      f"own character: back while the first is away, still its own: {oc_unit(OC_PORTS[3])}, was {oc_b}")
oc_hello("a2", OC_PORTS[4], OC_A)
check(oc_unit(OC_PORTS[4]) == oc_a and oc_unit(OC_PORTS[3]) == oc_b,
      f"own character: and the first gets the first one: {oc_unit(OC_PORTS[4])}, was {oc_a}")

# 3. Somebody with another id, or one that isn't an id, never gets a waiting one: a name (pn) or session copied is no help.
oc_state(OC_PORTS[3]).client.pn = "friend"
oc_bye(OC_PORTS[3])
for oc_i, oc_msg in enumerate(({"cid": OC_C, "pn": "friend"}, {"cid": "b"}, {"cid": OC_B[:31]}, {"cid": "b" * 31 + "%"}, {})):
    oc_hello("b3", OC_PORTS[5 + oc_i], **oc_msg)
    check(oc_unit(OC_PORTS[5 + oc_i]) not in (None, oc_a, oc_b),
          f"own character: another client doesn't get it by its session or name ({oc_msg}): {oc_unit(OC_PORTS[5 + oc_i])}")
    oc_bye(OC_PORTS[5 + oc_i])
oc_hello("b4", OC_PORTS[3], OC_B)
check(oc_unit(OC_PORTS[3]) == oc_b, f"own character: it still waits for its player: {oc_unit(OC_PORTS[3])}, was {oc_b}")

# 4. A save loaded: the clients in it look alive for a moment. The new session waits until they are known to be gone.
oc_a, oc_b = oc_world()
oc_hello("b2", OC_PORTS[2], OC_B)
check(oc_unit(OC_PORTS[2]) is None, "own character: the last session may still live: not answered yet")
for _ in range(5):
    oc_wait(60, ("a1", OC_PORTS[0], OC_A))
    oc_hello("b2", OC_PORTS[2], OC_B)
check(oc_unit(OC_PORTS[2]) == oc_b, f"own character: the save's session is gone, it is this one's: {oc_unit(OC_PORTS[2])}, was {oc_b}")

# 4b. The same session from another port (the link made again) is itself at once, also right after it was let in: no wait,
# no second character.
oc_hello("b2", OC_PORTS[4], OC_B)
check(oc_unit(OC_PORTS[4]) == oc_b and oc_state(OC_PORTS[2]) is None,
      f"own character: the same session from a new port is the same client: {oc_unit(OC_PORTS[4])}, was {oc_b}")
oc_hello("a1", OC_PORTS[5], OC_A)
check(oc_unit(OC_PORTS[5]) == oc_a and g.storage.f3d.client.port == OC_PORTS[5] and len(list(g.storage.f3d_extra.keys())) == 1,
      f"own character: and the first one: {oc_unit(OC_PORTS[5])}, was {oc_a}")

# 5. The first player's Zenith hangs, and another player comes: a character of its own, not the first one's.
oc_a, oc_b = oc_world()
tick(300)
oc_hello("c1", OC_PORTS[3], OC_C)
check(oc_unit(OC_PORTS[3]) not in (None, oc_a, oc_b), f"own character: a silent client's isn't given to another id: {oc_unit(OC_PORTS[3])}")
# ... and on the very port of a client that left without a goodbye.
oc_hello("c2", OC_PORTS[1], OC_C)
oc_hello("b2", OC_PORTS[2], OC_B)
check(oc_unit(OC_PORTS[1]) != oc_b and oc_unit(OC_PORTS[2]) == oc_b,
      f"own character: nor by its port: {oc_unit(OC_PORTS[1])}, {oc_unit(OC_PORTS[2])}, was {oc_b}")
# ... nor for a Zenith that says no id, or no good one.
for oc_more in ({}, {"cid": "b"}):
    oc_a, oc_b = oc_world()
    tick(300)
    oc_hello("c3", OC_PORTS[1], **oc_more)
    oc_hello("b2", OC_PORTS[2], OC_B)
    check(oc_unit(OC_PORTS[1]) != oc_b and oc_unit(OC_PORTS[2]) == oc_b,
          f"own character: nor by its port without an id ({oc_more}): {oc_unit(OC_PORTS[1])}, {oc_unit(OC_PORTS[2])}, was {oc_b}")

# 6. Two Zeniths with one user folder: two characters, the same two after both quit.
fresh_world()
F.multiplayer = True
oc_hello("t1", OC_PORTS[0], OC_A)
oc_hello("t2", OC_PORTS[1], OC_A)
oc_wait(60, ("t1", OC_PORTS[0], OC_A))
oc_hello("t2", OC_PORTS[1], OC_A)
oc_two = [oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])]
check(None not in oc_two and len(set(oc_two)) == 2, f"own character: one user folder, two Zeniths, two characters: {oc_two}")
oc_bye(OC_PORTS[1])
oc_bye(OC_PORTS[0])
oc_hello("t3", OC_PORTS[2], OC_A)
check(oc_unit(OC_PORTS[2]) == oc_two[0], f"own character: the first back gets the first one: {oc_unit(OC_PORTS[2])} of {oc_two}")
oc_hello("t4", OC_PORTS[3], OC_A)
oc_wait(60, ("t3", OC_PORTS[2], OC_A))
oc_hello("t4", OC_PORTS[3], OC_A)
check(oc_unit(OC_PORTS[3]) == oc_two[1], f"own character: and the second the other: {oc_unit(OC_PORTS[3])} of {oc_two}")
# The first quits, the second's link is gone for a while: the same session gets its own again, not the first one's.
oc_bye(OC_PORTS[2])
oc_bye(OC_PORTS[3])
oc_hello("t4", OC_PORTS[4], OC_A)
oc_hello("t5", OC_PORTS[5], OC_A)
oc_wait(60, ("t4", OC_PORTS[4], OC_A))
oc_hello("t5", OC_PORTS[5], OC_A)
check([oc_unit(OC_PORTS[5]), oc_unit(OC_PORTS[4])] == oc_two,
      f"own character: a session back after a while keeps its own: {oc_unit(OC_PORTS[5])} {oc_unit(OC_PORTS[4])} of {oc_two}")

# 7. A bridge update drops every client; each comes back to its own, in any order.
oc_a, oc_b = oc_world()
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.3", "new_version": "0.3.4"}}}, recursive=True))
oc_hello("b2", OC_PORTS[1], OC_B)
oc_hello("a2", OC_PORTS[0], OC_A)
check((oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])) == (oc_a, oc_b),
      f"own character: after a bridge update: {oc_unit(OC_PORTS[0])} {oc_unit(OC_PORTS[1])}, were {oc_a} {oc_b}")

# 8. Somebody new, who doesn't say a name, while the only player is away plays the first character, as before (it may be
# the same player on another PC); its owner gets it back, the other one is told and gets one of its own that stays its own.
fresh_world()
F.multiplayer = True
oc_hello("a1", OC_PORTS[0], OC_A)
oc_a = oc_unit(OC_PORTS[0])
oc_bye(OC_PORTS[0])
oc_hello("c1", OC_PORTS[1], OC_C)
check(oc_unit(OC_PORTS[1]) == oc_a, "own character: a new id with the first place empty plays the first one, as before")
F.take_sent()
oc_hello("a2", OC_PORTS[2], OC_A)
check(oc_told(OC_PORTS[1], "came back"), "own character: the one who only played it meanwhile is told why it goes")
oc_hello("c1", OC_PORTS[1], OC_C, w=1)
oc_c = oc_unit(OC_PORTS[1])
check(oc_unit(OC_PORTS[2]) == oc_a and oc_c not in (None, oc_a), f"own character: its owner gets it back: {oc_unit(OC_PORTS[2])} {oc_c}, was {oc_a}")
oc_bye(OC_PORTS[1])
oc_bye(OC_PORTS[2])
oc_hello("c2", OC_PORTS[3], OC_C)
check(oc_unit(OC_PORTS[3]) == oc_c, f"own character: the other one's stays its own: {oc_unit(OC_PORTS[3])}, was {oc_c}")

# 8b. Known by its name (pn) to be somebody else: a character of its own from the start, told so, and nobody loses one
# in the middle of play. The owner's name with another id (another PC) still plays the first one.
fresh_world()
F.multiplayer = True
oc_hello("a1", OC_PORTS[0], OC_A, pn="ann")
oc_a = oc_unit(OC_PORTS[0])
oc_bye(OC_PORTS[0])
F.take_sent()
oc_hello("c1", OC_PORTS[1], OC_C, pn="cid")
oc_c = oc_unit(OC_PORTS[1])
check(oc_c not in (None, oc_a) and g.storage.f3d.client is None and oc_told(OC_PORTS[1], "ann's"),
      f"own character: another name doesn't play an away player's: {oc_c}, the first is {oc_a}")
oc_hello("a2", OC_PORTS[2], OC_A, pn="ann")
oc_hello("c1", OC_PORTS[1], OC_C, w=1, pn="cid")
check((oc_unit(OC_PORTS[2]), oc_unit(OC_PORTS[1])) == (oc_a, oc_c),
      f"own character: the owner is back, the other goes on with its own: {oc_unit(OC_PORTS[2])} {oc_unit(OC_PORTS[1])}")
oc_bye(OC_PORTS[2])
oc_hello("d1", OC_PORTS[3], "d" * 32, pn="ann")
check(oc_unit(OC_PORTS[3]) == oc_a, f"own character: the owner on another PC gets it by the name: {oc_unit(OC_PORTS[3])}, was {oc_a}")

# 8c. A visitor's own Factorio doesn't take the first character over (L13): only its owner's does.
for oc_when in ("before", "after"):
    fresh_world()
    F.multiplayer = True
    oc_hello("a1", OC_PORTS[0], OC_A)
    oc_a = oc_unit(OC_PORTS[0])
    oc_bye(OC_PORTS[0])
    if oc_when == "before":
        oc_cp, _ = F.create_player(1, "cid", 0.5, 0.5)
    oc_hello("c1", OC_PORTS[1], OC_C, pn="cid")
    if oc_when == "after":
        oc_cp, _ = F.create_player(1, "cid", 0.5, 0.5)
    oc_hello("c1", OC_PORTS[1], OC_C, w=1, pn="cid")
    tick(4)
    check(oc_unit(OC_PORTS[1]) == oc_a and oc_cp.character.unit_number != oc_a and not g.storage.f3d.zenith_owner,
          f"own character: a visitor's player joining {oc_when} it doesn't take the first one")
    oc_hello("a2", OC_PORTS[2], OC_A)
    oc_hello("c1", OC_PORTS[1], OC_C, w=1, pn="cid")
    check(oc_unit(OC_PORTS[2]) == oc_a and oc_unit(OC_PORTS[1]) not in (None, oc_a) and oc_cp.character.unit_number != oc_a,
          f"own character: its owner still gets it back ({oc_when}): {oc_unit(OC_PORTS[2])}, was {oc_a}")
fresh_world()
F.multiplayer = True
oc_hello("a1", OC_PORTS[0], OC_A, pn="ann")
oc_a = oc_unit(OC_PORTS[0])
oc_ap, _ = F.create_player(1, "ann", 0.5, 0.5)
tick(4)
check(oc_ap.character.unit_number == oc_a and g.storage.f3d.zenith_owner == 1, "own character: the owner's player does, as before")


# 8d. A save from 0.3.3, which knew no ids, and the other player connects first after the update.
def oc_update(a=None, b=None):
    """Two Zeniths of 0.3.3 (names a, b) with the first and another character, then the update to 0.3.4."""
    fresh_world()
    F.multiplayer = True
    oc_hello("a1", OC_PORTS[0], **({"pn": a} if a else {}))
    oc_hello("b1", OC_PORTS[1], **({"pn": b} if b else {}))
    units = oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])
    g.storage.f3d_parked_cid = g.storage.f3d_parked_pn = None
    F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.3", "new_version": "0.3.4"}}}, recursive=True))
    check(g.storage.f3d.client is None and None not in units, "own character: the update dropped both")
    return units


oc_a, oc_b = oc_update("ann", "bob")
oc_hello("b2", OC_PORTS[1], OC_B, pn="bob")
oc_hello("a2", OC_PORTS[0], OC_A, pn="ann")
check((oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])) == (oc_a, oc_b),
      f"own character: from 0.3.3, both get their own by their names: {oc_unit(OC_PORTS[0])} {oc_unit(OC_PORTS[1])}, were {oc_a} {oc_b}")
oc_bye(OC_PORTS[0])
oc_bye(OC_PORTS[1])
oc_hello("b3", OC_PORTS[2], OC_B)
oc_hello("a3", OC_PORTS[3], OC_A)
check((oc_unit(OC_PORTS[3]), oc_unit(OC_PORTS[2])) == (oc_a, oc_b), "own character: and by their ids from then on")
# The save knows the first one's name, and somebody who says none comes first: only until the owner is there.
oc_a, oc_b = oc_update("ann")
oc_hello("b2", OC_PORTS[1], OC_B)
oc_hello("a2", OC_PORTS[0], OC_A, pn="ann")
oc_hello("b2", OC_PORTS[1], OC_B, w=1)
check(oc_unit(OC_PORTS[0]) == oc_a and oc_unit(OC_PORTS[1]) not in (None, oc_a),
      f"own character: the owner by name gets the first one from a nameless one: {oc_unit(OC_PORTS[0])}, was {oc_a}")
# No name was kept (nobody was connected when it was saved): the save's own player says it.
for oc_saved in (True, False):
    fresh_world()
    F.multiplayer = True
    if oc_saved:
        F.make_offline_player(1, "ann", 4.5, 4.5)
    oc_hello("b2", OC_PORTS[1], OC_B, pn="bob")
    oc_first = oc_unit(OC_PORTS[1])
    oc_hello("a2", OC_PORTS[0], OC_A, pn="ann")
    oc_hello("b2", OC_PORTS[1], OC_B, w=1, pn="bob")
    oc_got = oc_unit(OC_PORTS[0])
    check(oc_first and (oc_got == oc_first) == oc_saved and oc_unit(OC_PORTS[1]) != oc_got,
          f"own character: the save's player by name gets the first one ({oc_saved}): {oc_got}, the first is {oc_first}")
# Nothing says it: the host does (/f3d-first), and the two change characters, for good.
oc_own = oc_got
check("bob" in oc_first_cmd() and "ann" in oc_first_cmd() and g.storage.f3d.first_sid is None, "own character: /f3d-first lists the Zeniths")
oc_first_cmd("ann")
oc_hello("a2", OC_PORTS[0], OC_A, w=1, pn="ann")
oc_hello("b2", OC_PORTS[1], OC_B, w=1, pn="bob")
check((oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])) == (oc_first, oc_own) and g.storage.f3d.client.sid == "a2",
      f"own character: /f3d-first changes the two: {oc_unit(OC_PORTS[0])} {oc_unit(OC_PORTS[1])}, were {oc_own} {oc_first}")
oc_bye(OC_PORTS[0])
oc_bye(OC_PORTS[1])
oc_hello("b3", OC_PORTS[1], OC_B, pn="bob")
oc_hello("a3", OC_PORTS[0], OC_A, pn="ann")
check((oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])) == (oc_first, oc_own), "own character: and it stays so")
# ... also with the first one's player away, and then its own waits for that one.
oc_bye(OC_PORTS[0])
oc_first_cmd("1")
oc_hello("b3", OC_PORTS[1], OC_B, w=1, pn="bob")
oc_hello("a4", OC_PORTS[0], OC_A, pn="ann")
check((oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])) == (oc_own, oc_first),
      f"own character: /f3d-first with the owner away: {oc_unit(OC_PORTS[0])} {oc_unit(OC_PORTS[1])}, want {oc_own} {oc_first}")

# ... and from an older Zenith without an id, which goes on with the other one's.
fresh_world()
F.multiplayer = True
oc_hello("o1", OC_PORTS[0])
oc_hello("a1", OC_PORTS[1], OC_A)
oc_wait(60, ("o1", OC_PORTS[0], None))
oc_hello("a1", OC_PORTS[1], OC_A)
oc_two = [oc_unit(OC_PORTS[0]), oc_unit(OC_PORTS[1])]
oc_first_cmd("2")
oc_hello("a1", OC_PORTS[1], OC_A, w=1)
oc_hello("o1", OC_PORTS[0], w=1)
check(None not in oc_two and [oc_unit(OC_PORTS[1]), oc_unit(OC_PORTS[0])] == oc_two,
      f"own character: /f3d-first with an older Zenith: {oc_unit(OC_PORTS[1])} {oc_unit(OC_PORTS[0])} of {oc_two}")

# 8e. Single-player notes the id too: hosted later, the world's player is the first, whoever connects first.
fresh_world(multiplayer=False)
F.make_player(spawn("character", 0.5, 0.5, force="player"))
oc_hello("a1", OC_PORTS[0], OC_A)
check(g.storage.f3d.cids and g.storage.f3d.cids[1] == OC_A, "own character: single-player notes whose the world is")

# 8f. A session without an id (an older Zenith) that is gone, and its player back with one: the same character. One that
# lives keeps its own.
for oc_live in (False, True):
    fresh_world()
    F.multiplayer = True
    oc_hello("a1", OC_PORTS[0])
    oc_a = oc_unit(OC_PORTS[0])
    for _ in range(6):
        oc_hello("a2", OC_PORTS[1], OC_A)
        oc_wait(60, *([("a1", OC_PORTS[0], None)] if oc_live else []))
    check((oc_unit(OC_PORTS[1]) == oc_a) != oc_live and oc_unit(OC_PORTS[1]) and (not oc_live or oc_unit(OC_PORTS[0]) == oc_a),
          f"own character: an old session without an id, alive {oc_live}: {oc_unit(OC_PORTS[1])}, it was {oc_a}")

# 9. An old save and old clients: what waits by session id alone is found by it, and a client without an id gets nobody
# else's character, whatever the session id.
fresh_world()
F.multiplayer = True
oc_hello("o1", OC_PORTS[0])
oc_hello("o2", OC_PORTS[1])
oc_o = oc_unit(OC_PORTS[1])
oc_bye(OC_PORTS[1])
g.storage.f3d_parked_cid = None  # (a bridge before it kept none)
oc_hello("o2", OC_PORTS[2])
check(oc_unit(OC_PORTS[2]) == oc_o, f"own character: an old client's session finds its own, as before: {oc_unit(OC_PORTS[2])}, was {oc_o}")

# 10. Ids made up one after the other: a bounded number of characters, and the ones without an id don't count in.
fresh_world()
F.multiplayer = True
oc_hello("a1", OC_PORTS[0], OC_A, w=1)
oc_units = set()
for oc_i in range(100):
    if oc_i % 50 == 0:
        oc_hello("a1", OC_PORTS[0], OC_A, w=1)
    oc_hello(f"m{oc_i}", OC_PORTS[1], f"{oc_i:032d}")
    oc_units.add(oc_unit(OC_PORTS[1]))
    oc_bye(OC_PORTS[1])
oc_n = len(list(g.storage.f3d_parked.keys()))
check(oc_n <= 64 and len(oc_units) <= 65 and len(list(g.storage.f3d_parked_cid.keys())) == oc_n,
      f"own character: 100 made-up ids park 64 at most ({oc_n}) and make {len(oc_units)}")
F.take_sent()
F.multiplayer = False
