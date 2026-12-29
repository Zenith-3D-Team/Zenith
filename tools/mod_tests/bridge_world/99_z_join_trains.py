# Bridge test slice 99_z_join_trains.py
# A player who joins stays in step about idle trains (../join_check.py): a train moving that the movers' last search
# did not see (made with no event) is in the joiner's own list and not in the host's; `tr_idle` in storage must not
# hang on that list.

from join_check import World as JoinWorld, compare as join_compare


def jt_course(w):
    g, F = w.g, w.F
    hello = {"t": "hello", "v": 1, "sid": "join-tr", "w": 1}

    def run(n):
        for _ in range(n):
            if w.t % 100 == 0:
                w.send(hello)
            w.tick()

    w.send(hello)
    run(4)
    w.send({"t": "focus", "x": 0, "y": 0, "r": 64})
    w.spawn("locomotive", 4.5, 4.5, built=True, force="player")
    run(200)
    last = g.storage.f3d.mv_scan.tick
    for _ in range(600):
        if g.storage.f3d.mv_scan.tick != last:
            break
        run(1)
    w.marks["just searched"] = w.t
    new = w.spawn("locomotive", 56.5, 56.5, force="player")
    F.train_data[new.train].speed = 0.5
    run(70)


jt_host = JoinWorld(globals())
jt_course(jt_host)
jt_diff, _, _ = join_compare(globals(), jt_course, joins=(jt_host.marks["just searched"],), host=jt_host)
check(jt_diff is None, f"join: a train the movers' last search missed leaves storage the same on a joiner: {jt_diff}")
