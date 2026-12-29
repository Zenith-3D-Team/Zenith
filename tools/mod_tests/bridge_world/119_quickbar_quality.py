# Bridge test slice 119_quickbar_quality.py
# A quickbar pin keeps its quality; one without stays without.

fresh_world()

send({"t": "hello", "v": 1, "sid": "qq", "w": 1})
tick(30)
take()


def qq_last():
    tick(20)  # (changes go out with the next look at the quickbar)
    return of_type(take(), "qb")[-1]


def qq_quals(m):
    return {p[0]: p[1] for p in m.get("lq", [])}


send({"t": "qb_set", "i": 1, "item": "transport-belt", "q": "rare"})
assert qq_quals(qq_last()) == {1: "rare"}, "a pin keeps its quality"
send({"t": "qb_set", "i": 2, "item": "transport-belt"})
assert qq_quals(qq_last()) == {1: "rare"}, "a pin without one has none"
send({"t": "qb_set", "i": 1, "item": "transport-belt", "q": "no-such-quality"})
assert qq_quals(qq_last()) == {}, "an unknown quality is none"
send({"t": "qb_set", "i": 1, "item": ""})
assert qq_quals(qq_last()) == {}, "clearing a slot clears its quality"
