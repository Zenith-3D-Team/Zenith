# --- shared world schedule (`/f3d-bs sched_world`, G6; belt_sim_sched.lua) -----------------------------------------
# With `sched_world` on, one schedule per surface lives in `storage.f3d_sched[surface_index]` (`src`, `srq`, `srcl`,
# `srcb`, `srqc`, `srq_t`, `src_rn`, `actors_bi`/`mach_bi` cursors, `e.clients` subscriber set). `tick_world` runs once
# per surface per tick: Factorio's `mining_progress` / `crafting_progress` / `drop_lines` are read once per due source
# instead of once per viewing client, and `read_put` / `acted` / `ldr_tell` / `ss` / `sv` / `sb` fan out to each
# subscribed client honoring its own capabilities (`ss`, `sp`, `spm`, `spl`, `sched_plain_reads`).

fresh_world()
sw_bs = g.package.loaded["scripts.belt_sim"]
sw_opts = g.package.loaded["scripts.belt_sim_options"]
sw_sched = g.package.loaded["scripts.belt_sim_sched"]
ST = SM_ST = g.defines.entity_status

check(sw_opts.OPTIONS["sched_world"] is True, "sched_world: defaults to true")

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
SW_X, SW_Y = 700.5, 400.5
SW_PORTS = [CLIENT_PORT, CLIENT_PORT + 31, CLIENT_PORT + 32, CLIENT_PORT + 33]
SW_FULL = {"t": "hello", "v": 1, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}

ld_lane_lua = lua.eval(
    "function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
    "out[#out + 1] = {it.unique_id, it.position} end return out end"
)
sm_lane_lua = ld_lane_lua


def sw_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def sw_msgs_by_port(raw_sent):
    by_p = {}
    for item in raw_sent.values():
        p = int(item[1])
        by_p.setdefault(p, []).extend(protocol.split_datagram(sent_data(item)))
    return by_p


def sw_sched_blocks(msgs):
    out = {"ss": [], "sv": [], "sb": []}
    for m in of_type(msgs, "bs"):
        for f, w in (("ss", 11), ("sv", 12), ("sb", 2)):
            flat = m.get(f, [])
            out[f] += [flat[i:i + w] for i in range(0, len(flat), w)]
    return out


def sw_sl_uids(msgs):
    got = set()
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            got |= {sl[i + 3 + 4 * j] for j in range(n)}
            i += 3 + 4 * n
    return got


def sw_setup_scene(sched_world, client_hellos, ticks=480):
    global ST, SM_ST, ld_lane_lua, sm_lane_lua
    fresh_world()
    ST = SM_ST = g.defines.entity_status
    ld_lane_lua = sm_lane_lua = lua.eval(
        "function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
        "out[#out + 1] = {it.unique_id, it.position} end return out end"
    )
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    F.multiplayer = True
    sw_opt("sched on")
    sw_opt("mach_anchor off")
    sw_opt("sched_mach on")
    sw_opt("sched_loader on")
    sw_opt("sched_send on")
    sw_opt("sched_noread off")
    sw_opt("sched_observe on")
    sw_opt("sched_world " + ("on" if sched_world else "off"))

    uid = 95000
    drills = [Drill(SW_X - 6 + 6 * i, SW_Y, rate=1 / (60 + 15 * i)) for i in range(3)]
    chains = [PutChain(SW_X - 4, SW_Y + 10, 1 / 48), TakeChain(SW_X + 6, SW_Y + 10, 1 / 60)]
    lines = [Line(SW_X, SW_Y - 12, fill=True)]

    for idx, (port, hello) in enumerate(client_hellos):
        h = {**hello, "sid": f"sw-{port}", "w": 0}
        send(h, port=port)
        send({"t": "focus", "x": fixed(SW_X + idx), "y": fixed(SW_Y), "r": 64}, port=port)
        send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=port)

    bsm = g.package.loaded["scripts.belt_sim"]
    sent_by_port = {port: [] for port, _ in client_hellos}
    # Warm up until handshakes complete and belts load (keep sent messages so initial ss is captured).
    for _ in range(80):
        now = int(g.game.tick) + 1
        for obj in (*drills, *chains, *lines):
            cls = type(obj)
            cls.uid = uid
            obj.step(now)
            uid = cls.uid
        tick(1)
        for p, msgs in sw_msgs_by_port(F.take_sent()).items():
            if p in sent_by_port:
                sent_by_port[p].extend(msgs)

    c0 = {k: int(bsm.counts[k] or 0) for k in ("sched_checks", "sm_checks", "sld_checks", "sched_hit", "sm_hit", "sld_hit")}
    for _ in range(ticks):
        now = int(g.game.tick) + 1
        for obj in (*drills, *chains, *lines):
            cls = type(obj)
            cls.uid = uid
            obj.step(now)
            uid = cls.uid
        if now % 100 == 0:
            for port, hello in client_hellos:
                send({**hello, "sid": f"sw-{port}", "w": 1}, port=port)
        tick(1)
        for p, msgs in sw_msgs_by_port(F.take_sent()).items():
            if p in sent_by_port:
                sent_by_port[p].extend(msgs)
    deltas = {k: int(bsm.counts[k] or 0) - c0[k] for k in c0}
    # Drain one extra period after measuring checks so clients whose round lands slightly later flush queued sv/ss.
    cutoff_tick = int(g.game.tick)
    for _ in range(12):
        now = int(g.game.tick) + 1
        for obj in (*drills, *chains, *lines):
            cls = type(obj)
            cls.uid = uid
            obj.step(now)
            uid = cls.uid
        tick(1)
        for p, msgs in sw_msgs_by_port(F.take_sent()).items():
            if p in sent_by_port:
                sent_by_port[p].extend(msgs)
    return deltas, sent_by_port, drills, chains, lines, cutoff_tick


# 1. 1 client vs 4 clients (sched_world off vs on): checks stay ~1x with sched_world on, and all 4 clients get ss/sv/sb + sl.
sw_mp_was = F.multiplayer
c1_world, _, _, _, _, _ = sw_setup_scene(True, [(SW_PORTS[0], SW_FULL)], ticks=420)
c4_off, _, _, _, _, _ = sw_setup_scene(False, [(p, SW_FULL) for p in SW_PORTS], ticks=420)
check(lua.eval("storage.f3d_sched == nil"), "sched_world off: storage.f3d_sched stays nil (exact per-client mode)")
c4_world, p4_msgs, sw_drills, sw_chains, sw_lines, sw_cutoff = sw_setup_scene(True, [(p, SW_FULL) for p in SW_PORTS], ticks=420)
check(lua.eval("storage.f3d_sched ~= nil and storage.f3d_sched[1] ~= nil"),
      "sched_world on: world schedule lives in storage.f3d_sched[1]")
check(lua.eval("storage.f3d.bs.src == nil and storage.f3d_extra[34232].bs.src == nil"),
      "sched_world on: per-client bs.src is nil")

print(f"  sched_world checks: 1-client={c1_world['sched_checks']}, 4-client off={c4_off['sched_checks']}, 4-client on={c4_world['sched_checks']}")
check(c4_off["sched_checks"] >= 3 * c1_world["sched_checks"],
      f"sched_world off: 4 clients do ~4x checks ({c4_off['sched_checks']} vs 1-client {c1_world['sched_checks']})")
check(abs(c4_world["sched_checks"] - c1_world["sched_checks"]) <= max(6, int(0.15 * c1_world["sched_checks"]))
      and c4_world["sched_checks"] <= c4_off["sched_checks"] * 0.4,
      f"sched_world on: 4 clients keep ~1x checks ({c4_world['sched_checks']} vs 1-client {c1_world['sched_checks']}, off {c4_off['sched_checks']})")
check(c4_world["sm_checks"] <= c1_world["sm_checks"] * 1.2 + 4 and c4_world["sld_checks"] <= c1_world["sld_checks"] * 1.2 + 4,
      f"sched_world on: chain & loader checks stay ~1x (sm {c4_world['sm_checks']} vs {c1_world['sm_checks']}, sld {c4_world['sld_checks']} vs {c1_world['sld_checks']})")

# All 4 predicting clients receive identical source schedules (`ss`, `sv`, `sb`) and item `sl` puts.
sv_tuples_per_client = []
ss_ids_per_client = []
sb_ids_per_client = []
drill_uids = {u for d in sw_drills for _, u in d.puts}
for p in SW_PORTS:
    blks = sw_sched_blocks(p4_msgs[p])
    ss_ids = {rec[0] for rec in blks["ss"]}
    sv_sigs = {(rec[0], rec[2], rec[3], rec[6]) for rec in blks["sv"] if rec[2] <= sw_cutoff}
    sb_ids = {rec[0] for rec in blks["sb"]}
    ss_ids_per_client.append(ss_ids)
    sv_tuples_per_client.append(sv_sigs)
    sb_ids_per_client.append(sb_ids)
    got_sl = sw_sl_uids(p4_msgs[p])
    # All drills' put items during the window (excluding very last ticks) arrive via read_put -> sl.
    check(len(got_sl & drill_uids) >= 8, f"sched_world on: client {p} receives drill put sl items ({len(got_sl & drill_uids)})")
check(all(s == ss_ids_per_client[0] and len(s) >= 6 for s in ss_ids_per_client),
      f"sched_world on: all 4 clients received the same ss source ids ({[len(s) for s in ss_ids_per_client]})")
check(all(s == sv_tuples_per_client[0] and len(s) >= 6 for s in sv_tuples_per_client),
      f"sched_world on: all 4 clients received identical sv check records ({[len(s) for s in sv_tuples_per_client]})")
check(all(len(s) >= 4 for s in sb_ids_per_client),
      f"sched_world on: all 4 clients received sb heartbeats ({[len(s) for s in sb_ids_per_client]})")

# 2. Mixed per-client capabilities: full predictor, drills-only, observing (`ss` only), plain (`{}`).
mixed_hellos = [
    (SW_PORTS[0], SW_FULL),
    (SW_PORTS[1], {"t": "hello", "v": 1, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1}),
    (SW_PORTS[2], {"t": "hello", "v": 1, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1}),
    (SW_PORTS[3], {"t": "hello", "v": 1, "w": 1, "z": 1, "bl": 1, "bs": 1}),
]
c_mix, mix_msgs, mix_drills, mix_chains, _, _ = sw_setup_scene(True, mixed_hellos, ticks=360)
mix_b0 = sw_sched_blocks(mix_msgs[SW_PORTS[0]])
mix_b1 = sw_sched_blocks(mix_msgs[SW_PORTS[1]])
mix_b2 = sw_sched_blocks(mix_msgs[SW_PORTS[2]])
mix_b3 = sw_sched_blocks(mix_msgs[SW_PORTS[3]])
check(len(mix_b0["ss"]) > 0 and len(mix_b1["ss"]) > 0 and len(mix_b2["ss"]) > 0,
      f"sched_world mixed caps: ss-capable clients receive ss/sv ({len(mix_b0['ss'])}, {len(mix_b1['ss'])}, {len(mix_b2['ss'])})")
check(len(mix_b3["ss"]) == 0 and len(mix_b3["sv"]) == 0 and len(mix_b3["sb"]) == 0,
      f"sched_world mixed caps: plain client gets zero ss/sv/sb ({mix_b3})")
# Verify per-client lookup helpers (`has`, `mach_has`, `loader_skip`) honor each client's capabilities.
cap_probe = lua.eval("""
function(d_u, m_u, l_u, p1, p2, p3, p4)
  local session = package.loaded["scripts.session"]
  local sched = package.loaded["scripts.belt_sim_sched"]
  local function probe(st)
    local out
    session.serve(st, function()
      local b = storage.f3d.bs
      out = { sched.has(b, d_u), sched.mach_has(b, m_u), sched.loader_skip(b, l_u, b.belts[l_u]) }
    end)
    return out
  end
  return {
    probe(storage.f3d),
    probe(storage.f3d_extra[p2]),
    probe(storage.f3d_extra[p3]),
    probe(storage.f3d_extra[p4]),
  }
end
""")(mix_drills[0].e.unit_number, mix_chains[0].ins.unit_number,
     lua.eval("function() for sid, e in pairs(storage.f3d_sched[1].src) do if e.k == 2 then return e.u end end end")(),
     SW_PORTS[0], SW_PORTS[1], SW_PORTS[2], SW_PORTS[3])
check(cap_probe[1][1] and cap_probe[1][2] and cap_probe[1][3], "sched_world lookup: full client retires drill, chain, loader")
check(cap_probe[2][1] and (not cap_probe[2][2]) and (not cap_probe[2][3]), "sched_world lookup: sp-only client retires drill only")
check((not cap_probe[3][1]) and (not cap_probe[3][2]) and (not cap_probe[3][3]), "sched_world lookup: observing client retires nothing")
check((not cap_probe[4][1]) and (not cap_probe[4][2]) and (not cap_probe[4][3]), "sched_world lookup: plain client retires nothing")
mix_plain_subscribed = lua.eval("""
function(p4)
  for _, e in pairs(storage.f3d_sched[1].src) do
    if e.clients[p4] then return true end
  end
  return false
end
""")(SW_PORTS[3])
check(not mix_plain_subscribed, "sched_world mixed caps: plain client is not subscribed in e.clients")

# 3. Lifecycle: bye, surface change / reset (`bfar` / `drop`), option toggle off -> on, and last-client cleanup.
send({"t": "bye"}, port=SW_PORTS[1])
tick(2)
F.take_sent()
leaked_p2 = lua.eval("""
function(p2)
  local w = storage.f3d_sched and storage.f3d_sched[1]
  if not w then return false end
  if w.ag[p2] or w.actors_bi[p2] or w.mach_bi[p2] then return true end
  for _, e in pairs(w.src) do
    if e.clients[p2] then return true end
  end
  return false
end
""")(SW_PORTS[1])
check(not leaked_p2, "sched_world lifecycle: bye removes client from w.ag and every e.clients")

# Surface change on client 3 (`SW_PORTS[2]`): reset drops client 3 from surface 1's e.clients.
lua.eval("""
function(p3)
  local session = package.loaded["scripts.session"]
  local bs = package.loaded["scripts.belt_sim"]
  session.serve(storage.f3d_extra[p3], function() bs.reset() end)
end
""")(SW_PORTS[2])
leaked_p3 = lua.eval("""
function(p3)
  local w = storage.f3d_sched and storage.f3d_sched[1]
  if not w then return false end
  for _, e in pairs(w.src) do
    if e.clients[p3] then return true end
  end
  return false
end
""")(SW_PORTS[2])
check(not leaked_p3, "sched_world lifecycle: belt_sim.reset() unsubscribes client from world schedule")

# Option toggle off -> on: switches cleanly between per-client and world schedule.
sw_opt("sched_world off")
tick(2)
F.take_sent()
check(lua.eval("storage.f3d_sched == nil and storage.f3d.bs.src ~= nil"),
      "sched_world toggle off: clears storage.f3d_sched and restores per-client bs.src")
sw_opt("sched_world on")
tick(2)
F.take_sent()
check(lua.eval("storage.f3d_sched ~= nil and storage.f3d_sched[1] ~= nil and storage.f3d.bs.src == nil"),
      "sched_world toggle on: clears per-client bs.src and builds storage.f3d_sched[1]")

# Dropping remaining clients cleans up storage.f3d_sched[1].
for p in (SW_PORTS[0], SW_PORTS[2], SW_PORTS[3]):
    send({"t": "bye"}, port=p)
tick(2)
F.take_sent()
check(lua.eval("storage.f3d_sched == nil or storage.f3d_sched[1] == nil"),
      "sched_world lifecycle: last client leaving cleans up surface world schedule")

# 3b. Entity dying while shed in world mode (still in b_k.actors): shed_resume emits M.GONE and removes w.src entry.
_, _, shed_drills, shed_chains, shed_lines, _ = sw_setup_scene(True, [(SW_PORTS[0], SW_FULL), (SW_PORTS[1], SW_FULL)], ticks=60)
shed_sid = int(shed_drills[0].e.unit_number) * 8 + 1
check(lua.eval(f"storage.f3d_sched[1].src[{shed_sid}] ~= nil"), "shed_world dead-entity: drill armed before shed")
for _ in range(3):
    lua.execute("storage.f3d_gov = { p = 14, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                "last_rep = game.tick, since = game.tick }")
    tick(1)
check(lua.eval("storage.f3d_sched[1].shed ~= nil"), "shed_world dead-entity: w.shed active under high pressure")
shed_drills[0].e.destroy()
F.take_sent()
shed_resume_msgs = {SW_PORTS[0]: [], SW_PORTS[1]: []}
for _ in range(620):
    now = int(g.game.tick) + 1
    for obj in (*shed_drills[1:], *shed_chains, *shed_lines):
        obj.step(now)
    if now % 100 == 0:
        for p in (SW_PORTS[0], SW_PORTS[1]):
            send({**SW_FULL, "sid": f"sw-{p}", "w": 1}, port=p)
    lua.execute("storage.f3d_gov = { p = 2, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                "last_rep = game.tick, since = game.tick }")
    tick(1)
    for p, msgs in sw_msgs_by_port(F.take_sent()).items():
        if p in shed_resume_msgs:
            shed_resume_msgs[p].extend(msgs)
lua.execute("storage.f3d_gov = nil")
check(lua.eval(f"storage.f3d_sched[1].shed == nil and storage.f3d_sched[1].src[{shed_sid}] == nil"),
      "shed_world dead-entity: shed resumed and orphaned w.src entry removed")
for p in (SW_PORTS[0], SW_PORTS[1]):
    gone_ss = [r for r in sw_sched_blocks(shed_resume_msgs[p])["ss"] if r[0] == shed_sid and r[10] == 4]
    check(len(gone_ss) >= 1, f"shed_world dead-entity: client {p} received M.GONE ss for sid {shed_sid}: {gone_ss}")
for p in (SW_PORTS[0], SW_PORTS[1]):
    send({"t": "bye"}, port=p)
tick(2)
F.take_sent()

# 4. Two-peer determinism check with sched_world on.
fresh_world()
ST = SM_ST = g.defines.entity_status
ld_lane_lua = sm_lane_lua = lua.eval(
    "function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
    "out[#out + 1] = {it.unique_id, it.position} end return out end"
)
sw_raw_next, sw_raw_pairs = g.next, g.pairs
sw_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(sw_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
sw_a = g.F_load_peer(str(MOD / "control.lua"))
sw_handlers0 = F.handlers
F.handlers = sw_a.handlers
sw_a.on_load()
F.multiplayer = True

sw_peers = [sw_a]
sw_tp2, sw_tp3 = CLIENT_PORT + 41, CLIENT_PORT + 42
sw_h1 = {**SW_FULL, "sid": "swtp-1"}
sw_h2 = {"t": "hello", "v": 1, "sid": "swtp-2", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1}
sw_h3 = {"t": "hello", "v": 1, "sid": "swtp-3", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1}


def sw_tp_opt(param):
    if len(sw_peers) == 1:
        F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))
        return
    for p in sw_peers:
        g.storage = p.storage
        F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))
        p.storage = g.storage
    g.storage = sw_peers[0].storage


def sw_tp_pkt(msg, port=CLIENT_PORT):
    if len(sw_peers) == 1:
        send(msg) if port == CLIENT_PORT else send(msg, port=port)
    else:
        g.F_two_packet(sw_peers[0], sw_peers[1], json.dumps(msg), port)


sw_tp_drills = [Drill(SW_X - 9 + 6 * i, SW_Y, rate=1 / (60 + 19 * i)) for i in range(4)]
sw_tp_chains = [PutChain(SW_X - 4, SW_Y + 12, 1 / 72), TakeChain(SW_X + 6, SW_Y + 12, 1 / 60)]
sw_tp_lines = [Line(SW_X, SW_Y - 12, fill=True)]

send({"t": "bye"})
tick(1)
take()
send({**sw_h1, "w": 0})
send({"t": "focus", "x": fixed(SW_X), "y": fixed(SW_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**sw_h2, "w": 0}, port=sw_tp2)
send({"t": "focus", "x": fixed(SW_X + 2), "y": fixed(SW_Y + 2), "r": 64}, port=sw_tp2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=sw_tp2)

sw_tp_opt("sched on")
sw_tp_opt("mach_anchor off")
sw_tp_opt("sched_mach on")
sw_tp_opt("sched_loader on")
sw_tp_opt("sched_send on")
sw_tp_opt("sched_world on")

sw_tp_hellos = [(sw_h1, CLIENT_PORT), (sw_h2, sw_tp2)]
sw_uid = 98000
for _ in range(180):
    now = int(g.game.tick) + 1
    for obj in (*sw_tp_drills, *sw_tp_chains, *sw_tp_lines):
        cls = type(obj)
        cls.uid = sw_uid
        obj.step(now)
        sw_uid = cls.uid
    if now % 100 == 0:
        for h, port in sw_tp_hellos:
            sw_tp_pkt(h, port)
    tick(1)
F.take_sent()

sw_b = g.F_load_peer(str(MOD / "control.lua"))
sw_a.storage = g.storage
sw_b.storage = g.F_deep_copy(g.storage)
sw_b.on_load()
sw_peers.append(sw_b)
check(g.F_flatten(sw_a.storage) == g.F_flatten(sw_b.storage),
      "two peers, sched_world: joiner starts with identical storage (including f3d_sched)")

sw_late = set()


def sw_same(text):
    heads = tuple("/string:f3d_extra/%d/" % p for p in sw_late)
    return "\n".join(line for line in text.split("\n")
                     if not (heads and (line.startswith("/string:f3d_parked/")
                                        or (line.startswith(heads) and "/string:bs/" not in line))))


sw_first = None
sw_what = "running"
sw_pin = None
for step in range(1200):
    now = int(g.game.tick) + 1
    for obj in (*sw_tp_drills, *sw_tp_chains, *sw_tp_lines):
        cls = type(obj)
        cls.uid = sw_uid
        obj.step(now)
        sw_uid = cls.uid
    if step == 100:
        sw_what = "third client joins"
        sw_late.add(sw_tp3)
        sw_tp_pkt({**sw_h3, "w": 0}, sw_tp3)
        sw_tp_pkt({"t": "focus", "x": fixed(SW_X - 2), "y": fixed(SW_Y + 4), "r": 64}, sw_tp3)
        sw_tp_pkt({"t": "bfar", "r": 0, "n": 48, "m": 0}, sw_tp3)
        sw_tp_hellos.append((sw_h3, sw_tp3))
    elif step == 250:
        sw_what = "drill blocked & off"
        sw_tp_drills[1].mode = "blocked"
        sw_tp_drills[2].mode = "off"
    elif step == 350:
        sw_what = "drill freed & working"
        sw_tp_drills[1].mode = "working"
        sw_tp_drills[2].mode = "working"
    elif step == 450:
        sw_what = "third client leaves"
        sw_tp_pkt({"t": "bye"}, sw_tp3)
        sw_tp_hellos = sw_tp_hellos[:2]
    elif step == 550:
        sw_what = "research finished"
        for p in sw_peers:
            g.storage = p.storage
            g.storage.f3d_research_n = int(g.storage.f3d_research_n or 0) + 1
            p.storage = g.storage
        g.storage = sw_a.storage
    elif step == 650:
        sw_what = "sched_mach off then on"
        sw_tp_opt("sched_mach off")
    elif step == 720:
        sw_tp_opt("sched_mach on")
    elif step == 800:
        sw_what = "governor shed high"
        sw_pin = 14
    elif step == 900:
        sw_what = "governor shed low"
        sw_pin = 2
    elif step == 1100:
        sw_pin = None
    if sw_pin is not None:
        for p in sw_peers:
            g.storage = p.storage
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % sw_pin)
            p.storage = g.storage
        g.storage = sw_a.storage
    if now % 100 == 0:
        for h, port in sw_tp_hellos:
            sw_tp_pkt(h, port)
    g.F_two_tick(sw_peers[0], sw_peers[1])
    if step % 10 == 9 or step == 1199:
        at, bt = sw_same(g.F_flatten(sw_a.storage)), sw_same(g.F_flatten(sw_b.storage))
        if at != bt:
            al, bl = set(at.split("\n")), set(bt.split("\n"))
            sw_first = f"during '{sw_what}' at tick {now}: host={sorted(al - bl)[:4]} joiner={sorted(bl - al)[:4]}"
            break
F.take_sent()
check(sw_first is None, f"two peers, sched_world: storage identical over 1,200 ticks: {sw_first}")

# Restore world & Lua globals for any subsequent slices.
for port in (sw_tp2, sw_tp3):
    g.F_two_packet(sw_a, sw_b, json.dumps({"t": "bye"}), port)
g.F_two_tick(sw_a, sw_b)
F.take_sent()
sw_peers[:] = [sw_a]
g.storage = sw_a.storage
F.handlers = sw_handlers0
g.next, g.pairs = sw_raw_next, sw_raw_pairs
F.on_load()
for name in ("sched_world", "sched_observe", "sched_noread", "sched_send", "sched_loader", "sched_mach", "mach_anchor", "sched"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.multiplayer = sw_mp_was
F.take_sent()
