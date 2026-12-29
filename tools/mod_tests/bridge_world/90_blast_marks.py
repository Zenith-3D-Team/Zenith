# Bridge test slice 90: scorch marks (`gf.m`, shots.lua) and the fullscreen flash of far blasts (`lt.f`, flashes.lua).

fresh_world()
say()  # (and alive() again: a client unheard for 600 ticks is dropped)
tick(4)
send({"t": "focus", "x": 0, "y": 0, "r": 64})
alive(60)
MARK = "small-scorchmark-tintable"


def bm_told(msgs):
    """[(places told, `ma` or None), ...], one a `gf` with marks."""
    out = []
    for m in of_type(msgs, "gf"):
        if "m" in m:
            l, names = list(m["m"] or []), list(m["mn"] or [])
            out.append(([(names[l[i + 2] - 1], l[i] / 256, l[i + 1] / 256) for i in range(0, len(l), 3)], m.get("ma")))
    return out


check(not bm_told(take()), "gf.m: nothing is said of marks where there never were any")


def bm_shot(x, y):
    """A projectile that is seen in flight and ends there."""
    e = spawn("rocket", x, y)
    alive(60)
    take()
    e.destroy()


# A shot into the water: the client has put a mark down there, the game hasn't. Said twice, not at once (the client takes
# back only what is over a second old), then nothing.
bm_shot(30.0, 30.0)
alive(60)
check(not bm_told(take()), "gf.m: nothing yet a second after a shot that left no mark")
alive(180)  # (a quiet bridge looks once a second: at most 150 ticks after the shot, and once more)
bm_got = bm_told(take())
check(bm_got == [([], [0, 0, 48 * 256])] * 2, f"gf.m: then twice that there is none in the square: {bm_got}")
alive(240)
check(not bm_told(take()), "gf.m: and no more of it")
bm_first = spawn(MARK, 3.5, 4.0)
alive(60)
bm_got = bm_told(take())
check(bm_got == [([(MARK, 3.5, 4.0)], [0, 0, 48 * 256])], f"gf.m: the first mark, with the square looked at: {bm_got}")
alive(120)
check(not bm_told(take()), "gf.m: a mark that lies there isn't told again")
bm_more = [spawn(MARK, -10.0 + i, 8.0) for i in range(3)]
alive(60)
bm_got = bm_told(take())
check(bm_got == [([(MARK, -10.0 + i, 8.0) for i in range(3)], None)], f"gf.m: only the new ones, none said to be gone: {bm_got}")
send({"t": "focus", "x": 256, "y": 0, "r": 64})
alive(60)
check(not bm_told(take()), "gf.m: a step to the side tells nothing again")
bm_other = spawn("big-scorchmark-tintable", -9.0, 8.0)
alive(60)
bm_got = bm_told(take())
check(bm_got == [([("big-scorchmark-tintable", -9.0, 8.0)], None)], f"gf.m: a mark of another kind on the very place of an old one is new: {bm_got}")
bm_other.destroy()
bm_more[0].destroy()
alive(660)
bm_got = bm_told(take())
check(len(bm_got) == 1 and len(bm_got[0][0]) == 3 and bm_got[0][1] == [256, 0, 48 * 256],
      f"gf.m: the whole list now and then, without the one that is gone: {bm_got}")

# Over 300 near: no whole list any more, and still every new one.
bm_many = [spawn(MARK, -40.0 + (i % 40) * 2, -40.0 + i // 40 * 2) for i in range(320)]
alive(240)
bm_got = bm_told(take())
check(len({p for places, _ in bm_got for p in places}) == 320 and all(ma is None for _, ma in bm_got[1:]),
      f"gf.m: all of the 320 new ones told, a hundred a message at most: {[len(p) for p, _ in bm_got]}")
check(all(len(places) <= 100 for places, _ in bm_got), "gf.m: no message over a hundred")
spawn(MARK, 20.5, 30.5)
alive(60)
bm_more = bm_told(take())
check(bm_more and (MARK, 20.5, 30.5) in bm_more[0][0], f"gf.m: a new hit among hundreds is told at once: {[len(p) for p, _ in bm_more]}")
# No whole list heals a lost message there, so each goes twice, and then no more.
alive(400)
bm_more += bm_told(take())
bm_times = {}
for places, _ in bm_got + bm_more:
    for p in places:
        bm_times[p] = bm_times.get(p, 0) + 1
check(bm_times.get((MARK, 20.5, 30.5)) == 2 and all(bm_times[(MARK, -40.0 + (i % 40) * 2, -40.0 + i // 40 * 2)] == 2 for i in range(320)),
      f"gf.m: every new one twice, in case one is lost: {sorted(set(bm_times.values()))}")
alive(130)
check(not bm_told(take()), "gf.m: and then nothing")

# All gone: said twice, then nothing.
say()
for e in [e for e in F.surface.entities.values() if e.name == MARK]:
    e.destroy()
tick(240)
bm_got = bm_told(take())
check(len(bm_got) == 2 and all(places == [] and ma for places, ma in bm_got), f"gf.m: none any more, said twice: {bm_got}")

# Another team about: a mark on ground out of sight is hidden, so the list says nothing of what is gone (`ma`), or the
# client would drop the marks it was told of while it saw them.
g.storage.f3d.puppet.teleport(lua.table_from({"x": 0.5, "y": 0.5}))
F.add_team("red")
bm_dark = spawn(MARK, 5.5, 40.5) and spawn(MARK, -45.5, 104.5)
send({"t": "focus", "x": fixed(-10), "y": fixed(70), "r": 64})
alive(720)
bm_got = bm_told(take())
check(bm_got and all((MARK, -45.5, 104.5) not in places and ma is None for places, ma in bm_got),
      f"gf.m: with a mark hidden by the fog nothing is said to be gone: {bm_got}")
bm_dark.destroy()
alive(660)
bm_got = bm_told(take())
check(bm_got and bm_got[-1][1] is not None, f"gf.m: with none hidden the whole list says so again: {bm_got}")
g.game.forces["red"] = None
F.force_count -= 1


# The fullscreen flash of a blast anywhere on the surface.
def bm_flash(x, y, numbers="6000/60/5/60/0/200/800", surface=1):
    F["raise"]("on_script_trigger_effect", lua.table_from({
        "effect_id": f"zenith-flash/{numbers}", "surface_index": surface, "target_position": lua.table_from({"x": x, "y": y})}))
    return [m["f"] for m in of_type(take(), "lt") if "f" in m]


for bm_cx in range(-2, 40):  # (explored: a flash beyond is not told)
    for bm_cy in range(-2, 4):
        F.charted[f"{bm_cx},{bm_cy}"] = True
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 64})
tick(2)
bm_got = bm_flash(500, 0)
check(bm_got == [[500 * 256, 0, 6000, 60, 5, 60, 0, 200, 800]], f"lt.f: a bomb 500 tiles off, at once: {bm_got}")
check(not bm_flash(900, 0), "lt.f: none beyond where it can be seen")
check(not bm_flash(60, 60, "750/20/10/7/0/10/70"), "lt.f: lightning only inside its own 70 tiles")
check(not bm_flash(5, 5, surface=2), "lt.f: none of another surface")
F["raise"]("on_script_trigger_effect", lua.table_from({"effect_id": "zenith-flash/nonsense", "surface_index": 1}))
F["raise"]("on_script_trigger_effect", lua.table_from({"effect_id": "somebody-elses", "surface_index": 1}))
check(not of_type(take(), "lt"), "lt.f: other mods' effects say nothing")
bm_got = bm_flash(20, 0, "1000/9/0/0/0/0/0")
check(bm_got == [[20 * 256, 0, 1000, 9, 0, 0, 0, 48, 48]] and not bm_flash(60, 0, "1000/9/0/0/0/0/0"),
      f"lt.f: a mod's effect without any distance is told near by: {bm_got}")

# Two clients of one game: each hears of the flashes round its own view, and the second still does once the first has left.
BM_PORT = CLIENT_PORT + 13


def bm_flashes(x):
    """Who is told of a bomb at (x, 0): {port: how often}."""
    F.take_sent()
    F["raise"]("on_script_trigger_effect", lua.table_from({
        "effect_id": "zenith-flash/6000/60/5/60/0/200/800", "surface_index": 1, "target_position": lua.table_from({"x": x, "y": 0})}))
    told = {}
    for item in F.take_sent().values():
        for m in protocol.split_datagram(sent_data(item)):
            if m["t"] == "lt" and "f" in m:
                told[item[1]] = told.get(item[1], 0) + 1
    return told


fresh_world()
F.multiplayer = True
g.storage.f3d_extra = lua.table()
for w in (0, 1):
    for port, sid in ((CLIENT_PORT, "bm-a"), (BM_PORT, "bm-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": w}, port=port)
    tick(5)
send({"t": "focus", "x": 0, "y": 0, "r": 32}, port=CLIENT_PORT)
send({"t": "focus", "x": fixed(600), "y": 0, "r": 32}, port=BM_PORT)
tick(4)
check(bm_flashes(500) == {CLIENT_PORT: 1, BM_PORT: 1}, "lt.f: both of two clients hear of a bomb both can see, once each")
check(bm_flashes(1200) == {BM_PORT: 1}, "lt.f: only the one in reach of it hears of another")
send({"t": "bye"}, port=CLIENT_PORT)
tick(4)
check(bm_flashes(500) == {BM_PORT: 1}, "lt.f: the one who stays still hears of them when the first has left")
F.multiplayer = False

# A tank shell that hits close by after a long quiet, with nobody hurt by it (no event but its going): the once-a-second
# look would find its fireball, 34 ticks long, only now and then. The spent shell has the bridge look again at once.
fresh_world()
say()
send({"t": "focus", "x": 0, "y": 0, "r": 64})
bm_tank = spawn("tank", 6.0, 0.0, force="player")
bm_ammo = bm_tank.get_inventory(g.defines.inventory.car_ammo)
bm_ammo[1].set_stack(lua.table_from({"name": "firearm-magazine", "count": 5}))
alive(180)
bm_seen = []
for bm_round in range(3):
    alive(121)
    while int(g.game.tick) % 60 != 2:  # just after the look of a quiet second
        alive(1)
    take()
    bm_ammo[1].count = bm_ammo[1].count - 1
    alive(3)
    bm_ball = spawn("grenade-explosion", 12.5, 0.5)
    alive(34)
    bm_ball.destroy()
    bm_seen.append([m["x"] for m in of_type(take(), "pj") if m.get("x")])
check(bm_seen == [[["grenade-explosion", fixed(12.5), fixed(0.5)]]] * 3, f"pj.x: every fireball of a tank's shells after a quiet time, once: {bm_seen}")
alive(121)
check(g.game.tick - g.storage.f3d.shots.busy_tick > 60, "pj: and it is quiet again when nothing is fired")
bm_ammo[1].count = bm_ammo[1].count + 3
alive(12)
check(g.game.tick - g.storage.f3d.shots.busy_tick > 60, "pj: loading the tank isn't a shot")
