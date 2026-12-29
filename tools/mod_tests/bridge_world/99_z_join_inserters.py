# Bridge test slice 99_z_join_inserters.py
# A player who joins stays in step after /f3d-ih <name> <value> (../join_check.py): `every` decides when the `ih` job is
# due, which rate.due writes into storage.

from join_check import World as JoinWorld, compare as join_compare


def ji_course(w):
    g, F, lua = w.g, w.F, w.lua
    hello = {"t": "hello", "v": 1, "sid": "join-ih", "w": 1, "ie": 1}

    def run(n):
        for _ in range(n):
            if w.t % 100 == 0:
                w.send(hello)
            w.tick()

    w.send(hello)
    run(4)
    w.send({"t": "focus", "x": 0, "y": 0, "r": 64})
    w.spawn("inserter", 2.5, 2.5, built=True, force="player", direction=4)
    run(10)
    F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "every 7"}))
    run(20)
    w.marks["set"] = w.t
    run(60)
    F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "every default"}))
    run(10)


ji_host = JoinWorld(globals())
ji_course(ji_host)
ji_diff, _, _ = join_compare(globals(), ji_course, joins=(ji_host.marks["set"],), host=ji_host)
check(ji_diff is None, f"join: an /f3d-ih value set before the join holds on the joiner: {ji_diff}")
