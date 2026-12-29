# Bridge test slice 36_two_peer_sched.py
# The schedule (`/f3d-bs sched`, `sched_mach`, `sched_send`; belt_sim_sched.lua) under two peers: every peer of a
# multiplayer game replays the same ticks and packets, so what the schedule keeps in `storage` (per client: src,
# srq, srcl, ...) must depend only on storage and the game. Slice 16's way: peer A plays; a second set of the
# bridge's modules (a joiner: every module-local table fresh) starts from a copy of A's storage, and both run the
# same ticks and packets; their storages are compared leaf by leaf.
#
# What is tried to provoke a difference: the joiner arriving while sources are running, blocked and off; two
# clients, the first saying hello `ss` (it is sent the schedule), the second not; a third client joining and
# leaving; a client's rejoin (bye, then hello with no welcome); `sched_mach`, `sched_send` and `sched` switched
# off and on while both peers run (through storage.f3d_bs, as a console command reaches every peer); a drill
# going off and coming back, one blocked and freed, a chain starved; research finishing (every source measured
# again); the governor's pressure high, then low (sched_shed: parked, then back a few a tick). Limits, as slice 16: both peers get pairs/next in key order and share one fake world.

fresh_world()
# (Slices 34 and 35's Drill, PutChain and TakeChain read the statuses through these: this world's.)
ST = SM_ST = g.defines.entity_status
# (And slice 35's lane reader, a function of the world it was made in.)
sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")
ts_raw_next, ts_raw_pairs = g.next, g.pairs
# (Slice 16's Lua: ordered pairs/next, F_load_peer, F_deep_copy, F_flatten, F_two_tick, F_two_packet.)
ts_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
ts_lua = ts_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0]
lua.execute(ts_lua)

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
ts_control = str(MOD / "control.lua")
ts_a = g.F_load_peer(ts_control)
ts_handlers0 = F.handlers
F.handlers = ts_a.handlers
ts_a.on_load()
ts_mp_was = F.multiplayer
F.multiplayer = True

TX, TY = 600.5, 300.5
ts_port2 = CLIENT_PORT + 21
ts_port3 = CLIENT_PORT + 23
ts_hello1 = {"t": "hello", "v": 1, "sid": "ts-one", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}
# (sched_plain_reads: the first client predicts every kind (sp, spm, spl: its sources off the polls), the second only
# asks for the schedule (ss: looked on, nothing retired), the third neither (nothing armed for it).)
ts_hello2 = {"t": "hello", "v": 1, "sid": "ts-two", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1}
ts_hello3 = {"t": "hello", "v": 1, "sid": "ts-three", "w": 1, "z": 1, "bl": 1, "bs": 1}
ts_peers = [ts_a]


def ts_opt(param):
    """`/f3d-bs <param>` on every peer, as a console command runs on each (it writes storage.f3d_bs)."""
    if len(ts_peers) == 1:
        F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))
        return
    for p in ts_peers:
        g.storage = p.storage
        F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))
        p.storage = g.storage
    g.storage = ts_peers[0].storage


ts_drills = []
ts_chains = []


def ts_world(now):
    for d in ts_drills:
        d.step(now)
    for c in ts_chains:
        c.step(now)


def ts_pkt(msg, port=CLIENT_PORT):
    if len(ts_peers) == 1:
        send(msg) if port == CLIENT_PORT else send(msg, port=port)
    else:
        g.F_two_packet(ts_peers[0], ts_peers[1], json.dumps(msg), port)


def ts_step(hellos):
    now = int(g.game.tick) + 1
    ts_world(now)
    if now % 100 == 0:
        for h, port in hellos:
            ts_pkt(h, port)
    if len(ts_peers) == 1:
        tick(1)
    else:
        g.F_two_tick(ts_peers[0], ts_peers[1])


# The first client (with `ss`) and its drills and chains; the second client (no `ss`) joins beside it.
ts_opt("sched_world off")
ts_opt("mach_anchor off")
ts_opt("sched_noread off")
send({"t": "bye"})
tick(1)
take()
send({**ts_hello1, "w": 0})
send({"t": "focus", "x": fixed(TX), "y": fixed(TY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
for i in range(6):
    ts_drills.append(Drill(TX - 15 + 6 * i, TY, rate=1 / (60 + 17 * i)))
ts_chains += [PutChain(TX - 12, TY + 12, 1 / 96), PutChain(TX - 4, TY + 12, 1 / 20, 2), TakeChain(TX + 4, TY + 12, 1 / 60)]
ts_both = [(ts_hello1, CLIENT_PORT)]
for _ in range(60):
    ts_step(ts_both)
send({**ts_hello2, "w": 0}, port=ts_port2)
send({"t": "focus", "x": fixed(TX + 2), "y": fixed(TY + 4), "r": 64}, port=ts_port2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=ts_port2)
ts_both = [(ts_hello1, CLIENT_PORT), (ts_hello2, ts_port2)]
ts_opt("sched on")
ts_opt("mach_anchor off")
ts_opt("sched_mach on")
ts_opt("sched_send on")
ts_opt("sched_observe on")
for _ in range(400):
    ts_step(ts_both)
ts_msgs = [m for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item))]  # (both clients' ports)
ts_n1 = lua.eval("function() local n = 0 for _ in pairs(storage.f3d.bs and storage.f3d.bs.src or {}) do n = n + 1 end return n end")()
ts_n2 = lua.eval("function(port) local st = storage.f3d_extra and storage.f3d_extra[port] local n = 0 "
                 "for _ in pairs(st and st.bs and st.bs.src or {}) do n = n + 1 end return n end")(ts_port2)
check(ts_n1 >= 6 and ts_n2 >= 6, f"two peers, schedule: both clients keep sources of their own before the joiner comes (client 1: {ts_n1}, client 2: {ts_n2})")
ts_ss = sum(len(m.get("ss", [])) for m in of_type(ts_msgs, "bs"))
check(ts_ss > 0, f"two peers, schedule: the client that said `ss` was sent the schedule ({ts_ss} numbers of ss)")

# A drill blocked and one off as the joiner arrives.
ts_drills[1].mode = "blocked"
ts_drills[2].mode = "off"
for _ in range(40):
    ts_step(ts_both)
F.take_sent()

ts_b = g.F_load_peer(ts_control)
ts_a.storage = g.storage
ts_b.storage = g.F_deep_copy(g.storage)
ts_b.on_load()
ts_peers.append(ts_b)
check(g.F_flatten(ts_a.storage) == g.F_flatten(ts_b.storage), "two peers, schedule: the joiner starts from an exact copy of the host's storage")


# A client that joins while both peers run gets a character from each peer (both make one in the one fake world,
# where a real game has a world a peer), so which entity is its puppet differs by the harness alone, and with it
# everything kept about that character (its unit number, the equipment sent, enemy sight's target...). For a client
# that joined (or rejoined) after the joiner peer came, only its belt state (bs: the schedule's sources, due lists
# and lanes) is compared; the clients that were there before are compared whole.
ts_late = set()


def ts_same(text):
    heads = tuple("/string:f3d_extra/%d/" % p for p in ts_late)
    # (f3d_parked: the character a client left, kept for its return: the same puppet again.)
    return "\n".join(line for line in text.split("\n")
                     if not (heads and (line.startswith(("/string:f3d_parked/", "/string:f3d_parked_rest/"))
                                        or (line.startswith(heads) and "/string:bs/" not in line))))


def ts_diff(a_text, b_text, at):
    a_lines, b_lines = set(a_text.split("\n")), set(b_text.split("\n"))
    return f"tick {at}: only in the host {sorted(a_lines - b_lines)[:6]}; only in the joiner {sorted(b_lines - a_lines)[:6]}"


ts_first = None
ts_what = "running"
ts_pin = None
for step in range(2500):
    if step == 1500:
        ts_what = "the governor's pressure high (sched_shed: the schedule stands down)"
        ts_pin = 14
    elif step == 1620:
        ts_what = "the pressure low again (the sources come back a few a tick)"
        ts_pin = 2
    elif step == 2400:
        ts_pin = None
    if ts_pin is not None:
        # (The governor's one pressure, in storage on every peer: held here, as its own ticks would move it.)
        for p in ts_peers:
            g.storage = p.storage
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % ts_pin)
            p.storage = g.storage
        g.storage = ts_a.storage
    if step == 100:
        ts_what = "a drill freed, one back on"
        ts_drills[1].mode = "working"
        ts_drills[2].mode = "working"
    elif step == 200:
        ts_what = "a third client joins (no ss, predicting nothing)"
        ts_late.add(ts_port3)
        ts_pkt({**ts_hello3, "w": 0}, ts_port3)
        ts_pkt({"t": "focus", "x": fixed(TX - 3), "y": fixed(TY + 6), "r": 64}, ts_port3)
        ts_pkt({"t": "bfar", "r": 0, "n": 48, "m": 0}, ts_port3)
        ts_both.append((ts_hello3, ts_port3))
    elif step == 400:
        ts_what = "sched_mach off"
        ts_opt("sched_mach off")
    elif step == 500:
        ts_what = "sched_mach on again"
        ts_opt("sched_mach on")
    elif step == 600:
        ts_what = "the third client leaves"
        ts_pkt({"t": "bye"}, ts_port3)
        ts_both = ts_both[:2]
    elif step == 700:
        ts_what = "the second client rejoins (bye, hello with no welcome)"
        ts_late.add(ts_port2)
        ts_pkt({"t": "bye"}, ts_port2)
    elif step == 705:
        ts_pkt({**ts_hello2, "w": 0}, ts_port2)
        ts_pkt({"t": "focus", "x": fixed(TX + 2), "y": fixed(TY + 4), "r": 64}, ts_port2)
        ts_pkt({"t": "bfar", "r": 0, "n": 48, "m": 0}, ts_port2)
    elif step == 800:
        ts_what = "sched_send off"
        ts_opt("sched_send off")
    elif step == 900:
        ts_what = "sched off"
        ts_opt("sched off")
    elif step == 1000:
        ts_what = "sched and sched_send on again"
        ts_opt("sched on")
        ts_opt("sched_send on")
    elif step == 1150:
        ts_what = "a chain starved, a drill off"
        ts_chains[0].mode = "starved"
        ts_drills[4].mode = "off"
    elif step == 1250:
        ts_what = "research finished"
        for p in ts_peers:
            g.storage = p.storage
            g.storage.f3d_research_n = int(g.storage.f3d_research_n or 0) + 1
            p.storage = g.storage
        g.storage = ts_a.storage
    elif step == 1350:
        ts_what = "the chain and the drill back"
        ts_chains[0].mode = "working"
        ts_drills[4].mode = "working"
    elif step == 1450:
        ts_what = "the first client's hello no longer says spm (its chains back on the polls, looked on)"
        ts_both[0] = ({k: v for k, v in ts_hello1.items() if k != "spm"}, CLIENT_PORT)
    elif step == 1560:
        ts_what = "the first client's hello says spm again"
        ts_both[0] = (ts_hello1, CLIENT_PORT)
    ts_step(ts_both)
    if step % 5 == 4 or step == 2499:
        a_text, b_text = ts_same(g.F_flatten(ts_a.storage)), ts_same(g.F_flatten(ts_b.storage))
        if a_text != b_text:
            ts_first =f"during '{ts_what}', {ts_diff(a_text, b_text, int(g.game.tick))}"
            break
F.take_sent()
check(ts_first is None,
      f"two peers, schedule: a joiner's storage stays identical to the host's over 2,500 ticks with sched, sched_mach and "
      f"sched_send on, two clients (one predicting every kind, one only sent the schedule: looked on), a third joining and leaving, a rejoin, the switches off "
      f"and on, sources blocked, off and starved, research finishing, the schedule shed and back: {ts_first}")
ts_sheds = [int(p.loaded["scripts.belt_sim"].counts.sched_sheds or 0) for p in (ts_a, ts_b)]
ts_ends = [int(p.loaded["scripts.belt_sim"].counts.sched_shed_ends or 0) for p in (ts_a, ts_b)]
check(min(ts_sheds) >= 2 and min(ts_ends) >= 2, f"two peers, schedule: both peers shed the schedule and brought it back (sheds {ts_sheds}, ends {ts_ends})")
ts_src_b = lua.eval("function(st) local n = 0 for _ in pairs(st.f3d.bs and st.f3d.bs.src or {}) do n = n + 1 end return n end")(ts_b.storage)
check(ts_src_b >= 6, f"two peers, schedule: the joiner keeps the first client's sources too ({ts_src_b})")

# Back to this world's own modules and stock pairs/next (slice 16's ending).
for h, port in ((None, ts_port2),):
    g.F_two_packet(ts_a, ts_b, json.dumps({"t": "bye"}), port)
g.F_two_tick(ts_a, ts_b)
F.take_sent()
ts_peers[:] = [ts_a]
g.storage = ts_a.storage
F.handlers = ts_handlers0
g.next, g.pairs = ts_raw_next, ts_raw_pairs
F.on_load()
for name in ("sched_observe", "sched_send", "sched_mach", "mach_anchor", "sched_world", "sched_noread", "sched"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.multiplayer = ts_mp_was
F.take_sent()
