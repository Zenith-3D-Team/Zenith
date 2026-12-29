# Bridge test slice 93_ending.py
# `won` (ending.lua): Factorio raises on_pre_scenario_finished 1 to 3 times for one ending; every client connected then gets
# one message, on the wire within the event, and none comes with a later handshake.

fresh_world()


def en_finish(won=True):
    F["raise"]("on_pre_scenario_finished", lua.table_from({"player_won": won}))


def en_won(by):
    return {port: [m for m in msgs if m["t"] == "won"] for port, msgs in by.items() if of_type(msgs, "won")}


def en_alive():
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
    send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)


# Nobody connected: nothing sent, no error.
en_finish()
tick(3)
check(not en_won(take_by_port()), "nobody connected: the ending goes to nobody")
tick(100)

en_alive()
tick(60)
en_alive()
tick(2)
by = take_by_port()
check(of_type(by.get(CLIENT_PORT, []), "ready") and of_type(by.get(PORT_B, []), "ready") and not en_won(by),
      f"two clients joined; the ending before that isn't told: {[(p, len(m)) for p, m in by.items()]}")

# One ending, three events in three ticks. (take_by_port checks every message's fields and that r has no gap: a client that
# doesn't know `won` counts it all the same and goes on.)
en_played = int(g.game.ticks_played)
en_finish()
by = take_by_port()
en_first = en_won(by)
check(sorted(en_first) == [CLIENT_PORT, PORT_B], f"on the wire before the event is over, to both: {sorted(en_first)}")
tick(1)
en_finish()
tick(1)
en_finish()
tick(5)
check(not en_won(take_by_port()), "the same ending raised again isn't sent again")
for en_port, en_msgs in en_first.items():
    check([[m["w"], m["played"], m["sa"], m["lv"]] for m in en_msgs] == [[1, en_played, 0, "freeplay"]], f"{en_port}: won: {en_msgs}")

# Lost right after: another ending. Won again more than 60 ticks later: another too. Space Age and a scenario of its own.
en_finish(False)
by = en_won(take_by_port())
check([m["w"] for m in by.get(CLIENT_PORT, [])] == [0] and [m["w"] for m in by.get(PORT_B, [])] == [0], f"lost: w 0: {by}")
en_alive()
tick(61)
take_by_port()
lua.execute('script.active_mods["space-age"] = "2.1.23" script.level.level_name = "supply"')
en_finish(False)
by = en_won(take_by_port())
check([[m["w"], m["sa"], m["lv"]] for m in by.get(CLIENT_PORT, [])] == [[0, 1, "supply"]], f"61 ticks later it is a new ending: {by}")
lua.execute('script.active_mods["space-age"] = nil script.level.level_name = "freeplay"')

# A client that joins the finished game that goes on hears nothing of it.
tick(5)
take_by_port()
send({"t": "hello", "v": 1, "sid": "late", "w": 0}, port=PORT_B + 1)
tick(60)
by = take_by_port()
check(of_type(by.get(PORT_B + 1, []), "ready") and not en_won(by), f"a later handshake brings no `won`: {en_won(by)}")

# One still in its handshake gets it once the handshake is through. (The others are heard from just before: while one is
# silent, a new port's hello waits, as that one may be the same Zenith started again.)
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(61)
en_alive()
send({"t": "hello", "v": 1, "sid": "late", "w": 1}, port=PORT_B + 1)
take_by_port()
send({"t": "hello", "v": 1, "sid": "mid", "w": 0}, port=PORT_B + 2)
en_finish()
tick(60)
en_msgs = [m["t"] for m in take_by_port().get(PORT_B + 2, []) if m["t"] in ("welcome", "ready", "won")]
check(en_msgs == ["welcome", "ready", "won"], f"one joining just then gets it after `ready`: {en_msgs}")
