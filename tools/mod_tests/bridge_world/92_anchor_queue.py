# Bridge test slice 92_anchor_queue.py
# What waits in the belts' queues stays watched (belt_sim_requeue.lua). Checked:
#   1. A player opens an armour's equipment grid (no entity: reading its unit_number throws, checked in 2.1.28) for 10 s
#      beside a running chest line: the chest is looked at in the same rhythm before, during and after.
#   2. One anchor whose check throws stops no other, comes back after a while, is counted and logged once.
#   3. A save whose anchors (and hands, belts, drills) had left every queue: all are put back, a few a tick.
#   4. The same for the other queues: hands (act_q), belts polled for an anchor (anchor_bq), the schedule (srq), the
#      actors without a target (retry_q).
#   5. The electric network's id changes under a machine (a pole built or removed): registered anew, a brownout seen.
#   6. The schedule comes back from standing down while its list has many dead entries: every source is back.
#   7. /f3d-ih trace keeps nothing in storage.  8. A loader handed back to the watch is armed again (sched_world).
#   9. The groups asked for are forgotten with the group.

AQ_X, AQ_Y = 7400.5, 7400.5
AQ_HELLO = {"t": "hello", "v": 1, "sid": "aq", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1, "spm": 1, "spl": 1}


def aq_opt(text):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def aq_go(n):
    for _ in range(n):
        if (int(g.game.tick) + 1) % 100 == 0:
            send(AQ_HELLO)
        tick(1)
        F.take_sent()


def aq_world(rethrow=False):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    lua.execute('package.loaded["scripts.barrier"].rethrow = %s' % ("true" if rethrow else "false"))
    lua.execute("""
      function aq_b() return storage.f3d.bs end
      -- An entity no longer readable: whatever is asked of it throws.
      function aq_broken()
        return setmetatable({}, { __index = function(_, k) error("aq_broken: " .. tostring(k)) end })
      end
      function aq_logged(word)
        local n = 0
        for _, l in ipairs(F_aq_log) do if l:find(word, 1, true) then n = n + 1 end end
        return n
      end
      F_aq_log = {}
      local was = log
      log = function(text) F_aq_log[#F_aq_log + 1] = tostring(text) return was(text) end
    """)
    send({**AQ_HELLO, "w": 0})
    send({"t": "focus", "x": fixed(AQ_X + 8), "y": fixed(AQ_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})


def aq_line(x, name="wooden-chest", y=None):
    """A belt, a hand, a chest or machine, a hand and a belt, from north to south."""
    y = AQ_Y if y is None else y
    st = g.defines.entity_status
    d = 1 if "chest" in name else 2
    bi = spawn("transport-belt", x, y - d - 1, force="player", direction=4)
    hi = spawn("fast-inserter", x, y - d, force="player")
    m = spawn(name, x, y, force="player")
    ho = spawn("fast-inserter", x, y + d, force="player")
    bo = spawn("transport-belt", x, y + d + 1, force="player", direction=4)
    hi.pickup_target, hi.drop_target, ho.pickup_target, ho.drop_target = bi, m, m, bo
    hi.pickup_position, hi.drop_position = lua.table_from({"x": x, "y": y - d - 1}), lua.table_from({"x": x, "y": y})
    ho.pickup_position, ho.drop_position = lua.table_from({"x": x, "y": y}), lua.table_from({"x": x, "y": y + d + 1})
    hi.status, ho.status = st.waiting_for_source_items, st.waiting_for_source_items
    if "chest" in name:
        m.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 50}))
    else:
        m.status = st.working
    for e in (bi, hi, m, ho, bo):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return {"in": bi, "hi": hi, "m": m, "ho": ho, "out": bo, "x": x, "y": y, "d": d, "u": int(m.unit_number)}


def aq_swing(l, step):
    """The chest's output hand's cycle of 24 ticks: a plate out of the chest, onto the belt."""
    p, inv = step % 24, l["m"].get_inventory(g.defines.inventory.chest)
    if p == 0:
        F.set_hand(l["ho"], l["x"], l["y"], "iron-plate", 1)
        inv.remove(lua.table_from({"name": "iron-plate", "count": 1}))
        inv.insert(lua.table_from({"name": "iron-plate", "count": 1}))
    elif p == 12:
        F.set_hand(l["ho"], l["x"], l["y"] + l["d"] + 1, None)


def aq_ran_of(u):
    return int(lua.eval("function(u) local a = aq_b().anchors and aq_b().anchors[u]; return a and a.ran or -1 end")(u))


def aq_looks(lines, n, swing=None):
    """How often each line's anchor was looked at in n ticks."""
    seen, last = {l["u"]: 0 for l in lines}, {l["u"]: aq_ran_of(l["u"]) for l in lines}
    for i in range(n):
        if swing:
            aq_swing(swing, i)
        aq_go(1)
        for l in lines:
            r = aq_ran_of(l["u"])
            if r != last[l["u"]]:
                seen[l["u"]], last[l["u"]] = seen[l["u"]] + 1, r
    return [seen[l["u"]] for l in lines]


def aq_c(name):
    return int(g.package.loaded["scripts.belt_sim"].counts[name] or 0)


# 1. The armour's grid open for 10 s.
aq_world(rethrow=False)
aq_chest = aq_line(AQ_X)
aq_mach = aq_line(AQ_X + 6, "assembling-machine-1")
aq_player = F.make_player(spawn("character", AQ_X, AQ_Y + 12, force="player"))
F.players[1] = aq_player
aq_go(600)
aq_all = [aq_chest, aq_mach]
aq_before = aq_looks(aq_all, 600, aq_chest)
aq_player.opened = F.make_grid(5, 5)
aq_during = aq_looks(aq_all, 600, aq_chest)
aq_player.opened = None
aq_after = aq_looks(aq_all, 600, aq_chest)
check(aq_before[0] >= 20 and all(abs(d - b) <= max(3, b // 10) for b, d in zip(aq_before + aq_before, aq_during + aq_after)),
      f"an armour's grid open for 10 s: the chest and the machine are looked at as often before {aq_before}, during {aq_during} and after {aq_after}")
check(aq_c("belt_requeued_errors") == 0 and aq_c("belt_lost_found") == 0 and int(lua.eval("aq_logged")("ERROR")) == 0,
      f"an armour's grid open: no error, nothing to put back ({aq_c('belt_requeued_errors')}, {aq_c('belt_lost_found')}, log {lua.eval('table.concat(F_aq_log, string.char(10))')})")

# 2. One anchor's check throws, on every look, for 10 s.
aq_world()
aq_ls = [aq_line(AQ_X + 4 * i) for i in range(5)]
aq_go(600)
aq_b0 = aq_looks(aq_ls, 300)
aq_bad = aq_ls[1]
lua.eval("""function(u) AQ_THROW = true
  setmetatable(aq_b().anchors[u], { __index = function(_, k)
    if AQ_THROW and tostring(k):sub(1, 6) == "chest_" then error("aq_broken: " .. k) end end }) end""")(aq_bad["u"])
aq_b1 = aq_looks(aq_ls, 600)
aq_logs = int(lua.eval("aq_logged")("aq_broken"))
aq_errs = aq_c("belt_requeued_errors")
lua.execute("AQ_THROW = false")
aq_b2 = aq_looks(aq_ls, 700)
aq_others = [0, 2, 3, 4]
check(all(aq_b1[i] >= aq_b0[i] and aq_b1[i] > 0 for i in aq_others),
      f"an anchor that fails stops no other: looks in 300 ticks {aq_b0}, in 600 with number 1 failing {aq_b1}")
check(2 <= aq_errs <= 12 and aq_logs == 1, f"an anchor that fails is tried again with a delay ({aq_errs} times in 600 ticks) and logged once ({aq_logs})")
check(aq_b2[1] > 0, f"an anchor that failed for 10 s is looked at again when it can be read: {aq_b2}")

# 3. A save whose anchors had left every queue; nothing else wakes them.
aq_world()
aq_ls = [aq_line(AQ_X + 2 * (i % 20) - 10, y=AQ_Y - 20 + 8 * (i // 20)) for i in range(60)]
aq_go(600)
lua.execute("""
  local b, i = aq_b(), 0
  for _, u in ipairs(b.anchor_list) do
    i = i + 1
    b.anchors[u].due = i % 2 == 0 and game.tick - 100 or nil
  end
  b.anchor_q, b.anchor_qc, b.anchor_qt = {}, {}, game.tick + 1
""")
aq_most, aq_seen = 0, set()
aq_t0 = int(g.game.tick)
for _ in range(120):
    aq_go(1)
    now = {l["u"] for l in aq_ls if aq_ran_of(l["u"]) == int(g.game.tick)}
    aq_most = max(aq_most, len(now - aq_seen))
    aq_seen |= now
check(len(aq_seen) == 60, f"a save with lost anchors: all are looked at again within 120 ticks ({len(aq_seen)} of 60)")
check(0 < aq_most <= 10, f"a save with lost anchors: a few a tick ({aq_most} at most)")
aq_l0 = aq_c("belt_lost_found")
aq_go(1200)
check(aq_c("belt_lost_found") == aq_l0, f"then nothing more is found lost ({aq_c('belt_lost_found') - aq_l0} in 1200 ticks)")

# 4. The other queues.
aq_world()
aq_opt("mach_anchor off")
aq_opt("sched off")
aq_hands = []
for i in range(4):
    b1 = spawn("transport-belt", AQ_X + 3 * i, AQ_Y, force="player", direction=4)
    h = spawn("fast-inserter", AQ_X + 3 * i, AQ_Y + 1, force="player")
    b2 = spawn("transport-belt", AQ_X + 3 * i, AQ_Y + 2, force="player", direction=4)
    h.pickup_target, h.drop_target = b1, b2
    h.pickup_position, h.drop_position = lua.table_from({"x": AQ_X + 3 * i, "y": AQ_Y}), lua.table_from({"x": AQ_X + 3 * i, "y": AQ_Y + 2})
    h.status = g.defines.entity_status.waiting_for_source_items
    for e in (b1, h, b2):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    aq_hands.append(h)
aq_go(60)
aq_due = lua.eval("function(u) local d = aq_b().act_due and aq_b().act_due[u]; return d and d.t or -1 end")
aq_us = [int(h.unit_number) for h in aq_hands]
lua.eval("""function(a, b_, c, d) local b = aq_b()
  b.act_due, b.act_q, b.act_qt, b.act_belt = {}, {}, {}, {}
  local l = { a, b_, c, d }
  b.act_q[game.tick + 1] = l; b.act_qt[1] = game.tick + 1
  for _, u in ipairs(l) do b.act_due[u] = { t = game.tick + 1 } end
  local r = b.actors[a]
  r[17], AQ_THROW = nil, true
  setmetatable(r, { __index = function(_, k) if AQ_THROW and k == 17 then error("aq_broken: 17") end end })
end""")(*sorted(aq_us))
aq_go(1)
aq_ranh = [int(lua.eval("function(u) return aq_b().act_ran and aq_b().act_ran[u] or -1 end")(u)) for u in sorted(aq_us)]
check(all(r == int(g.game.tick) for r in aq_ranh[1:]), f"a hand's check that fails stops no other due the same tick: {aq_ranh} at {int(g.game.tick)}")
check(aq_due(sorted(aq_us)[0]) > int(g.game.tick), f"a hand whose check failed is due again: {aq_due(sorted(aq_us)[0])}, errors {aq_c('belt_requeued_errors')}")
lua.execute("AQ_THROW = false")
lua.eval("""function(us) local b = aq_b()
  b.act_due, b.act_q, b.act_qt = {}, {}, {}
  for _, u in ipairs(b.alist) do b.act_due[u] = { t = game.tick - 50 } end
end""")(None)
aq_go(30)
aq_left = [u for u in aq_us if 0 <= aq_due(u) <= int(g.game.tick)]
check(not aq_left, f"hands lost from their queue in a save are put back: {aq_left} still lost")
for name in ("mach_anchor", "sched"):
    aq_opt(name + " default")

aq_world()
aq_ls = [aq_line(AQ_X + 4 * i, "assembling-machine-1") for i in range(4)]
aq_go(120)
lua.execute("""
  local b = aq_b()
  b.anchor_bdue, b.anchor_bq, b.anchor_bqt = {}, {}, game.tick + 1
  AQ_BUS = {}
  for _, u in ipairs(b.anchor_list) do
    local anc = b.anchors[u]
    local bu = anc.belts[1]
    b.anchor_bdue[bu] = { t = game.tick - 40, ou = u }
    AQ_BUS[#AQ_BUS + 1] = bu
  end
""")
aq_go(30)
aq_left = int(lua.eval("function() local n = 0; for _, bu in ipairs(AQ_BUS) do local e = aq_b().anchor_bdue[bu]; if e and e.t <= game.tick then n = n + 1 end end return n end")())
check(aq_left == 0, f"belts lost from an anchor's queue are put back or let go: {aq_left} still lost")

# The schedule, one client's and the surface's.
for aq_w in ("off", "on"):
    aq_world()
    aq_opt("sched on")
    aq_opt("sched_world " + aq_w)
    aq_dr = []
    for i in range(6):
        ore = spawn("iron-ore", AQ_X + 5 * i, AQ_Y)
        d = spawn("electric-mining-drill", AQ_X + 5 * i, AQ_Y, force="player")
        db = spawn("transport-belt", AQ_X + 5 * i, AQ_Y - 2, force="player", direction=4)
        d.drop_target, d.mining_target, d.status = db, ore, g.defines.entity_status.working
        for e in (db, d):
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        aq_dr.append(d)

    def aq_mine(n):
        for _ in range(n):
            for d in aq_dr:
                d.mining_progress = (float(d.mining_progress) + 1 / 60) % 1.0
            aq_go(1)

    lua.execute("function aq_ctx() local si = storage.f3d.bs.si; return storage.f3d_sched and storage.f3d_sched[si] or storage.f3d.bs end")
    aq_mine(200)
    aq_n = int(lua.eval("function() return #aq_ctx().srcl end")())
    check(aq_n >= 6, f"sched_world {aq_w}: the drills are sources ({aq_n})")
    lua.execute("""
      local c = aq_ctx()
      AQ_BAD = c.src[c.srcl[1]]
      for _, sid in ipairs(c.srcl) do c.src[sid].due = game.tick + 1 end
      c.srq, c.srqc, c.srq_t = { [game.tick + 1] = {} }, {}, game.tick + 1
      for i, sid in ipairs(c.srcl) do c.srq[game.tick + 1][i] = sid end
      AQ_THROW = true
      for _, k in ipairs({ "pol", "hold", "low_power", "spec_fb" }) do AQ_BAD[k] = nil end
      setmetatable(AQ_BAD, { __index = function(_, k)
        if AQ_THROW and (k == "pol" or k == "hold" or k == "low_power" or k == "spec_fb") then error("aq_broken: " .. k) end end })
    """)
    aq_mine(1)
    aq_late = int(lua.eval("function() local c, n = aq_ctx(), 0; for _, sid in ipairs(c.srcl) do local e = c.src[sid]; if e and e.due and e.due <= game.tick then n = n + 1 end end return n end")())
    check(aq_late == 0, f"sched_world {aq_w}: a source whose check fails stops no other and is due again ({aq_late} left behind)")
    lua.execute("""
      AQ_THROW = false
      setmetatable(AQ_BAD, nil)
      local c = aq_ctx()
      for _, sid in ipairs(c.srcl) do c.src[sid].due = game.tick - 30 end
      c.srq, c.srqc = {}, {}
    """)
    aq_mine(40)
    aq_late = int(lua.eval("function() local c, n = aq_ctx(), 0; for _, sid in ipairs(c.srcl) do local e = c.src[sid]; if e and e.due and e.due <= game.tick then n = n + 1 end end return n end")())
    check(aq_late == 0, f"sched_world {aq_w}: sources lost from the queue in a save are put back ({aq_late} still lost)")
    if aq_w == "on":
        # 6. Back from standing down while the list is compacted.
        lua.execute("""
          local c = aq_ctx()
          local fresh = {}
          for i = 1, 8 do fresh[i] = 900000000 + i end
          for _, sid in ipairs(c.srcl) do fresh[#fresh + 1] = sid; c.src[sid].pk = true; c.src[sid].due = nil end
          for i = 9, 200 do fresh[#fresh + 1] = 900000000 + i end
          c.srcl, c.shed, c.shed_low, c.shed_r = fresh, nil, nil, 1
          c.srq, c.srqc, c.srq_t = {}, {}, game.tick + 1
        """)
        aq_mine(60)
        aq_pk = int(lua.eval("function() local c, n = aq_ctx(), 0; for _, sid in ipairs(c.srcl) do local e = c.src[sid]; if e and e.pk then n = n + 1 end end return n end")())
        check(aq_pk == 0, f"the schedule back from standing down: every source is back though its list was compacted ({aq_pk} passed over)")
        check(int(lua.eval("function() return #aq_ctx().srcl end")()) < 60, "the list is still compacted afterwards")
    for name in ("sched", "sched_world"):
        aq_opt(name + " default")

# The actors without a target.
aq_world()
aq_lone = []
for i in range(3):
    h = spawn("fast-inserter", AQ_X + 4 * i, AQ_Y + 1, force="player")
    b1 = spawn("transport-belt", AQ_X + 4 * i, AQ_Y, force="player", direction=4)
    h.pickup_target = b1
    h.pickup_position, h.drop_position = lua.table_from({"x": AQ_X + 4 * i, "y": AQ_Y}), lua.table_from({"x": AQ_X + 4 * i, "y": AQ_Y + 2})
    for e in (b1, h):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    aq_lone.append(int(h.unit_number))
aq_go(60)
aq_retry = lua.eval("function(u) local e = aq_b().retry and aq_b().retry[u]; return e and e[3] or -1 end")
check(all(aq_retry(u) > 0 for u in aq_lone), f"inserters without a drop target are looked at again: {[aq_retry(u) for u in aq_lone]}")
lua.eval("""function(a, b_, c)
  local b = aq_b()
  local t = game.tick + 1
  b.retry_q = { [t] = { a, b_, c } }
  for _, u in ipairs({ a, b_, c }) do b.retry[u][3] = t end
  b.retry[a][1] = aq_broken()
end""")(*sorted(aq_lone))
aq_go(12)
check(all(aq_retry(u) > int(g.game.tick) for u in aq_lone), f"one that fails stops no other and stays: {[aq_retry(u) for u in aq_lone]} at {int(g.game.tick)}")

# 5. The network's id changes.
aq_world()
aq_m = aq_line(AQ_X, "assembling-machine-1")
aq_n2 = aq_line(AQ_X + 8, "assembling-machine-1")
for l in (aq_m, aq_n2):
    l["m"].electric_buffer_size, l["m"].energy = 1000, 1000
aq_go(120)
aq_net = lua.eval("""function(u, hand) local b = aq_b(); local a, h = b.anchors[u], b.actors[hand]
  local pn = a.net_id and b.pnet and b.pnet[a.net_id]
  return { net = a.net_id or -1, hand = h.net_id or -1, brown = pn ~= nil and pn.brownout == true,
    said = package.loaded["scripts.belt_sim_anchor"].is_pnet_brownout(b, a) } end""")
aq_ho = int(aq_m["ho"].unit_number)
aq_net0 = aq_net(aq_m["u"], aq_ho)
for e in (aq_m["m"], aq_m["hi"], aq_m["ho"]):  # split off: the other machine keeps the old id
    e.electric_network_id = 7
F["raise"]("on_player_mined_entity", lua.table_from({"entity": spawn("small-electric-pole", AQ_X + 4, AQ_Y, force="player"), "player_index": 1}))
aq_go(60)
aq_net1 = aq_net(aq_m["u"], aq_ho)
check(int(aq_net0["net"]) == 1 and int(aq_net1["net"]) == 7, f"a split network: the machine is registered with its new id ({int(aq_net0['net'])} -> {int(aq_net1['net'])})")
for l in (aq_m, aq_n2):
    for e in (l["m"], l["hi"], l["ho"]):  # joined: both old ids gone
        e.electric_network_id = 9
aq_go(60)
aq_net2 = aq_net(aq_m["u"], aq_ho)
check(int(aq_net2["net"]) == 9, f"joined networks: the machine has the new id ({int(aq_net2['net'])})")
aq_m["m"].energy, aq_m["m"].status = 200, g.defines.entity_status.low_power
aq_go(24)
aq_net3 = aq_net(aq_m["u"], aq_ho)
check(aq_net3["brown"] and aq_net3["said"], f"a brownout in the new network is seen: {dict(aq_net3)}")
check(int(aq_net3["hand"]) in (-1, 9), f"a hand doesn't keep the old id: {int(aq_net3['hand'])}")

# 7. The trace.
F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "trace 7 24"}))
aq_go(3)
aq_ih = lua.eval('package.loaded["scripts.inserters"]')
check(lua.eval("storage.f3d.ih_trace") is None and "running" in str(aq_ih.command("")[1]), f"/f3d-ih trace runs and keeps nothing in storage: {aq_ih.command('')[1]}")
aq_go(6)
check("trace off" in str(aq_ih.command("")[1]), "/f3d-ih trace ends")

# 8. A loader handed back to the watch.
aq_world()
aq_opt("sched on")
aq_opt("sched_loader on")
aq_ch = spawn("wooden-chest", AQ_X - 1.5, AQ_Y, force="player")
aq_ch.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 400}))
aq_ld = spawn("loader", AQ_X, AQ_Y, force="player", direction=4, type="output")
aq_ld.loader_container = aq_ch
aq_lb = [spawn("transport-belt", AQ_X + 1 + i, AQ_Y, force="player", direction=4) for i in range(3)]
F.link_belts(aq_ld, aq_lb[0])
F.link_belts(aq_lb[0], aq_lb[1])
F.link_belts(aq_lb[1], aq_lb[2])
for e in (aq_ch, aq_ld, *aq_lb):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
aq_go(200)
lua.execute("function aq_ldr() local w = storage.f3d_sched and storage.f3d_sched[storage.f3d.bs.si]; for _, sid in ipairs(w and w.srcl or {}) do local e = w.src[sid]; if e and (e.k == 2 or e.k == 3) then return e, w end end end")
if check(lua.eval("aq_ldr() ~= nil"), "the loader is a source of the surface's schedule") is not False and lua.eval("aq_ldr() ~= nil"):
    lua.execute("""local e, w = aq_ldr(); e.pol, e.m, e.due = true, nil, game.tick + 1
      w.srq[e.due] = w.srq[e.due] or {}; table.insert(w.srq[e.due], e.sid); AQ_ARM = e.arm_tick""")
    aq_go(1)
    check(lua.eval("aq_ldr().due > game.tick and aq_ldr().m == true and not aq_ldr().pol"), f"a loader handed back is armed again: due {lua.eval('aq_ldr().due')} at {int(g.game.tick)}, m {lua.eval('aq_ldr().m')}")

# 9. The groups asked for.
lua.execute("""
  local grp = { mem = { [5] = {} }, glastgre = { [5] = 1 } }
  package.loaded["scripts.belt_sim_group_sum"].dissolved(grp, 5)
  AQ_GRE = grp.glastgre[5] == nil
""")
check(lua.eval("AQ_GRE"), "a dissolved group's last request is forgotten")
for name in ("sched", "sched_loader"):
    aq_opt(name + " default")
fresh_world()
