# Bridge test slice 87_splitter_screen.py
# splitter_screen (belt_sim_options.lua splitter_near): a splitter is told of (packed rows, hints, held inputs) only inside
# the client's view, whatever the rate level: past it news came too late, and an input told late opens a gap after the
# splitter where an untold one stays full by the client's own rules. Checked: rows for a packed splitter in view and none
# for one past it (between focus.vr and splitter_near); off, as before, rows for both; the view growing brings its rows,
# shrinking ends them with one row of no fronts; a splitter_near set by hand counts as it is.

fresh_world()

sv_opts = g.package.loaded["scripts.belt_sim_options"]
sv_hello = {"t": "hello", "v": 1, "sid": "sv", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})


def sv_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


for text in ("sxp_stand_sleep off", "split_learn off", "pflow off", "split_quiet_packed off", "det_split off", "sx_beat 60"):
    sv_set(text)
sv_x, sv_y = 9000.5, 9000.5


def sv_view(vr):
    send({"t": "focus", "x": fixed(sv_x), "y": fixed(sv_y), "r": 64, "vr": vr})


def sv_tick(n):
    """n ticks: {splitter: its packed rows' fronts, in order}"""
    out = {}
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            send(sv_hello)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                sx = msg.get("sx", []) if msg.get("t") == "bs" else []
                for i in range(0, len(sx), 7):
                    if sx[i + 3] == -1:
                        out.setdefault(sx[i], []).append((sx[i + 5], sx[i + 6]))
    return out


send(sv_hello)
sv_view(24)
sv_units = []
for k, dx in enumerate((6, 36)):
    e = spawn("splitter", sv_x + dx, sv_y, force="player", direction=4, lines=8)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    for line, base in ((1, 0), (3, 10)):
        F.put_on_belt(e, line, "iron-plate", 0.25, 70000 + 100 * k + base)
        F.put_on_belt(e, line, "iron-plate", 0.5, 70000 + 100 * k + base + 1)
    for line, base in ((5, 20), (7, 30)):
        F.put_on_belt(e, line, "iron-plate", 0.125, 70000 + 100 * k + base)
        F.put_on_belt(e, line, "iron-plate", 0.375, 70000 + 100 * k + base + 1)
    sv_units.append(int(e.unit_number))
sv_near, sv_far = sv_units
sv_tick(150)
check(sv_opts.OPTIONS.splitter_screen is True and int(sv_opts.splitter_near()) == 24, f"splitter_screen: on by default, the view's 24 tiles: {sv_opts.splitter_near()}")
got = sv_tick(180)
check((70000, 70010) in got.get(sv_near, []) and not any(f != (0, 0) for f in got.get(sv_far, [])),
      f"splitter_screen: rows for the splitter in view, none for the one past it: {got}")
for level in (1, 2, 3):
    send({"t": "rate", "l": level})
    check(int(sv_opts.splitter_near()) == 24, f"splitter_screen: the same at rate level {level}: {sv_opts.splitter_near()}")
send({"t": "rate", "l": 0})
sv_view(44)
got = sv_tick(180)
check((70100, 70110) in got.get(sv_far, []), f"splitter_screen: the view grown to it, its rows come: {got.get(sv_far)}")
sv_view(24)
got = sv_tick(180)
check(got.get(sv_far, [None])[-1] == (0, 0), f"splitter_screen: out of view again, a last row lets its fronts go: {got.get(sv_far)}")
# (sx_leave_now) That row comes with the next update however slowly what is out of view is checked: at level 3 with a small
# work budget, and with nothing out of view checked at all.
def sv_left(text):
    """Ticks until the splitter that left the view lets its fronts go (None: not in 120)."""
    sv_set(text)
    sv_view(44)
    sv_tick(180)
    send({"t": "rate", "l": 3})
    send({"t": "budget", "u": 42})
    lua.execute("F_far0 = package.loaded['scripts.belt_sim_options'].effective_far_tier; package.loaded['scripts.belt_sim_options'].effective_far_tier = function() return true, 24, 0 end")
    sv_view(24)
    n = next((k + 1 for k in range(120) if (0, 0) in sv_tick(1).get(sv_far, [])), None)
    lua.execute("package.loaded['scripts.belt_sim_options'].effective_far_tier = F_far0")
    send({"t": "rate", "l": 0})
    send({"t": "budget", "u": 300})
    sv_tick(60)
    return n


now, late = sv_left("sx_leave_now on"), sv_left("sx_leave_now off")
check(now is not None and now <= 14, f"sx_leave_now: its fronts go with the next update: {now} ticks")
check(late is None or late > now, f"sx_leave_now off: only when it is checked, as before: {late} ticks")
sv_set("sx_leave_now default")
sv_set("splitter_screen off")
got = sv_tick(180)
check(int(sv_opts.splitter_near()) == 56 and (70100, 70110) in got.get(sv_far, []), f"splitter_screen off: as before, rows out to 56 tiles: {got.get(sv_far)}")
sv_set("splitter_screen default")
sv_set("splitter_near 40")
check(int(sv_opts.splitter_near()) == 40, f"a splitter_near set by hand counts as it is: {sv_opts.splitter_near()}")
for text in ("splitter_near", "sxp_stand_sleep", "split_learn", "pflow", "split_quiet_packed", "det_split", "sx_beat"):
    sv_set(text + " default")
