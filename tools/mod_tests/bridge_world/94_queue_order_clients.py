# Bridge test slice 94_queue_order_clients.py
# Two clients of one team: one moves the research in progress back (research_move), or a player does it in Factorio itself;
# both get the new queue and, in `techs`, the stopped one's saved progress.

fresh_world()


def qo_alive():
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
    send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)


def qo_got():
    """Each client's last queue and the saved progress of `automation` it was sent."""
    out = {}
    for port, msgs in take_by_port().items():
        rs = of_type(msgs, "rs")
        saved = [r[12] for m in of_type(msgs, "techs") for r in m["l"] if r[0] == "automation"]
        out[port] = (rs[-1]["q"] if rs else None, saved[-1] if saved else None)
    return out


qo_alive()
tick(60)
lua.execute("""
local f = game.forces.player
f.technologies["qo-b"] = F.make_tech("qo-b", {})
rawset(f.technologies["qo-b"], "force", f)
""")
send({"t": "research", "name": "automation"})
send({"t": "research", "name": "qo-b"})
qo_alive()
tick(62)
take_by_port()
g.game.forces.player.research_progress = 0.4
send({"t": "research_move", "name": "automation", "to": 2})
tick(62)
by = qo_got()
check(by == {CLIENT_PORT: (["qo-b", "automation"], 400), PORT_B: (["qo-b", "automation"], 400)},
      f"a move by one client: both get the order and the stopped one's progress: {by}")
qo_alive()
g.game.forces.player.research_progress = 0.7
lua.execute('game.forces.player.research_queue = { "automation", "qo-b" }')
tick(62)
by = qo_got()
check({p: v[0] for p, v in by.items()} == {CLIENT_PORT: ["automation", "qo-b"], PORT_B: ["automation", "qo-b"]}
      and all(v[1] is not None for v in by.values()), f"a move in Factorio itself: both hear of it, `techs` too: {by}")
