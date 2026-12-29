# Bridge test slice 91_anchor_view.py
# anchor_view (belt_sim_anchor.lua put_off): from this rate level on (2 by default; 0 = off, as before) machines and chests
# out of the client's view aren't followed: at a big base 1,408 of 1,433 were, for about 1 ms a tick. Checked: at level 2 the
# machine in view is still looked at and the far one isn't, whatever its belts do; at level 0 and with the switch off both
# are; a character that runs to the far one has it followed again within 2 s; no hand of a machine put off counts as covered.

AV_X, AV_Y, AV_FAR = 7200.5, 7200.5, 120
AV_HELLO = {"t": "hello", "v": 1, "sid": "av", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1}

fresh_world()
av_opts = g.package.loaded["scripts.belt_sim_options"]
av_bs = g.package.loaded["scripts.belt_sim"]
av_anchor = g.package.loaded["scripts.belt_sim_anchor"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 256})


def av_opt(text):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def av_machine(x, uid):
    """An assembling machine with a belt and a hand on each side; the machine and its hand out."""
    st = g.defines.entity_status
    bi = spawn("transport-belt", x, AV_Y - 3, force="player", direction=4)
    hi = spawn("fast-inserter", x, AV_Y - 2, force="player")
    m = spawn("assembling-machine-1", x, AV_Y, force="player")
    ho = spawn("fast-inserter", x, AV_Y + 2, force="player")
    bo = spawn("transport-belt", x, AV_Y + 3, force="player", direction=4)
    hi.pickup_target, hi.drop_target, ho.pickup_target, ho.drop_target = bi, m, m, bo
    hi.pickup_position, hi.drop_position = lua.table_from({"x": x, "y": AV_Y - 3}), lua.table_from({"x": x, "y": AV_Y - 0.8})
    ho.pickup_position, ho.drop_position = lua.table_from({"x": x, "y": AV_Y + 0.8}), lua.table_from({"x": x, "y": AV_Y + 3})
    m.status, hi.status, ho.status = st.working, st.working, st.waiting_for_source_items
    F.put_on_belt(bi, 1, "iron-plate", 0.3, uid)
    for e in (bi, hi, m, ho, bo):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return m, ho, bi


def av_go(n, level, x):
    for _ in range(n):
        if int(g.game.tick) % 100 == 0:
            send(AV_HELLO)
        if int(g.game.tick) % 10 == 0:
            send({"t": "focus", "x": fixed(x), "y": fixed(AV_Y), "r": 256, "vr": 24})
            send({"t": "rate", "l": level})
        tick(1)
        F.take_sent()


AV_GET = """function(ou, hand)
  local b = storage.f3d.bs
  local a = b.anchors and b.anchors[ou]
  return a and { ran = a.ran or -1, away = a.away == true, due = a.due or -1, covered = package.loaded["scripts.belt_sim_anchor"].covered(b, hand) }
end"""
av_get = lua.eval(AV_GET)
near_m, near_h, near_b = av_machine(AV_X, 91001)
far_m, far_h, far_b = av_machine(AV_X + AV_FAR, 91002)
near_of = lambda: av_get(int(near_m.unit_number), int(near_h.unit_number))
far_of = lambda: av_get(int(far_m.unit_number), int(far_h.unit_number))
send(AV_HELLO)
check(int(av_opts.OPTIONS.anchor_view) == 2, f"anchor_view: 2 by default: {av_opts.OPTIONS.anchor_view}")
av_go(240, 0, AV_X)
n0, f0 = near_of(), far_of()
check(n0 is not None and f0 is not None and n0["ran"] > 0 and f0["ran"] > 0 and not f0["away"],
      f"anchor_view: at level 0 machines in and out of view are followed: {n0 and dict(n0)} {f0 and dict(f0)}")
av_go(200, 2, AV_X)
n1, f1, t1 = near_of(), far_of(), int(g.game.tick)
for k in range(4):  # (what happens on its belts doesn't wake it either)
    lua.eval("function(u) package.loaded['scripts.belt_sim_anchor'].wake_belt(storage.f3d.bs, u) end")(int(far_b.unit_number))
    lua.eval("function(u) package.loaded['scripts.belt_sim_anchor'].wake_belt(storage.f3d.bs, u) end")(int(near_b.unit_number))
    av_go(60, 2, AV_X)
n2, f2 = near_of(), far_of()
check(f1["away"] and f2["away"] and f2["ran"] == f1["ran"] and not f2["covered"],
      f"anchor_view: at level 2 the machine out of view isn't looked at, and its hand not taken for followed: {dict(f1)} {dict(f2)}")
check(not n2["away"] and n2["ran"] > t1, f"anchor_view: the one in view is: {dict(n1)} {dict(n2)}")
check(f2["due"] > int(g.game.tick) and f2["due"] <= int(g.game.tick) + 75, f"anchor_view: it is looked at by its place again soon: {f2['due'] - int(g.game.tick)} ticks")
t2 = int(g.game.tick)
av_go(120, 2, AV_X + AV_FAR)
n3, f3 = near_of(), far_of()
check(not f3["away"] and f3["ran"] > t2 and n3["away"], f"anchor_view: the character there, it is followed again within 2 s, the other one not: {dict(f3)} {dict(n3)}")
av_go(120, 0, AV_X)
n4, f4 = near_of(), far_of()
check(not f4["away"] and not n4["away"], f"anchor_view: at level 0 again all are: {dict(f4)} {dict(n4)}")
av_opt("anchor_view 0")
t3 = int(g.game.tick)
av_go(300, 3, AV_X)
n5, f5 = near_of(), far_of()
check(not f5["away"] and not n5["away"], f"anchor_view 0: all are followed at every level, as before: {dict(f5)} {dict(n5)}")
av_opt("anchor_view default")

# Two peers, one of them loaded in the middle: storage stays the same while machines are put off, come back and are put off
# again (what is kept of a machine put off is in storage alone).
fresh_world()
av_get = lua.eval(AV_GET)  # (a world of its own)
src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
av_raw_next, av_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 256})
av_pa = g.F_load_peer(str(MOD / "control.lua"))
av_h0 = F.handlers
F.handlers = av_pa.handlers
av_pa.on_load()
near_m, near_h, near_b = av_machine(AV_X, 91003)
far_m, far_h, far_b = av_machine(AV_X + AV_FAR, 91004)
send({**AV_HELLO, "sid": "av-det"})
for k in range(150):
    if k % 10 == 1:
        send({"t": "focus", "x": fixed(AV_X), "y": fixed(AV_Y), "r": 256, "vr": 24})
        send({"t": "rate", "l": 2})
    tick(1)
F.take_sent()
av_put_off = far_of()
av_pb = g.F_load_peer(str(MOD / "control.lua"))
av_pa.storage, av_pb.storage = g.storage, g.F_deep_copy(g.storage)
av_pb.on_load()
av_diff, av_back = None, False
for step in range(420):
    if step % 10 == 0:
        x = AV_X + (AV_FAR if 120 <= step < 260 else 0)
        for m in ({"t": "focus", "x": fixed(x), "y": fixed(AV_Y), "r": 256, "vr": 24}, {"t": "rate", "l": 0 if step >= 380 else 2}):
            g.F_two_packet(av_pa, av_pb, json.dumps(m), CLIENT_PORT)
    if step % 100 == 0:
        g.F_two_packet(av_pa, av_pb, json.dumps({**AV_HELLO, "sid": "av-det"}), CLIENT_PORT)
    g.F_two_tick(av_pa, av_pb)
    g.storage = av_pa.storage
    av_back = av_back or (step >= 120 and not far_of()["away"])
    if step % 20 == 19:
        ta, tb = g.F_flatten(av_pa.storage), g.F_flatten(av_pb.storage)
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            av_diff = f"step {step}: host={sorted(la - lb)[:4]} joiner={sorted(lb - la)[:4]}"
            break
F.take_sent()
check(av_put_off is not None and av_put_off["away"] and av_back, f"two peers, anchor_view: the far machine was put off and came back: {av_put_off and dict(av_put_off)}")
check(av_diff is None, f"two peers, anchor_view: storage stays the same on both ({av_diff})")
F.handlers = av_h0
g.next, g.pairs = av_raw_next, av_raw_pairs
fresh_world()
