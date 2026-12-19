# Bridge test slice 37_sched_shed_lean.py
# Two switches of the schedule, found necessary by tools/bench/sched_load.py (docs/bench/laptop-sched-load.md):
# sched_seek_lean (on): a machine chain whose machine made no progress while it was measured and whose hand does not
#   move is not sought (400 hand reads in every 1,000 to 4,000 ticks before, for a chain that never runs): it goes back
#   to polling after its two measuring checks; a chain whose belt the client has not loaded goes back to polling too.
#   Off: as before.
# sched_shed (on): while the governor's pressure is at sched_shed_p or more a client's schedule stands down (no checks,
#   nothing measured again, every source said off, the actors' polls and the belts' watch as with the schedule off), and
#   comes back a few sources a tick once the pressure has stayed at half that or less for 600 ticks. Off: as before.

fresh_world()
ST = SM_ST = g.defines.entity_status
_src35 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "35_belt_sched_mach.py").read_text(encoding="utf-8")
_i = _src35.index("sm_lane_lua = lua.eval(")
exec(_src35[_i:_src35.index("\n\n", _i)])
sl_bs = g.package.loaded["scripts.belt_sim"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
LX, LY = 800.5, 300.5
sl_port2 = CLIENT_PORT + 31
sl_hello = {"t": "hello", "v": 1, "sid": "shed1", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}
sl_hello2 = {"t": "hello", "v": 1, "sid": "shed2", "w": 1, "z": 1, "bl": 1, "bs": 1, "sp": 1, "spm": 1, "spl": 1}
sl_drills, sl_chains = [], []
sl_pin = [None]  # the governor's pressure held at this (None: left alone)


def sl_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def sl_c(name):
    return int(sl_bs.counts[name] or 0)


def sl_run(n):
    for _ in range(n):
        now = int(g.game.tick) + 1
        for d in sl_drills:
            d.step(now)
        for c in sl_chains:
            c.step(now)
        if now % 100 == 0:
            send(sl_hello)
            send(sl_hello2, port=sl_port2)
        if sl_pin[0] is not None:
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % sl_pin[0])
        tick(1)


sl_state = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                    "if not e then return nil end; return {e.s, e.pol and 1 or 0, e.pk and 1 or 0, e.m and 1 or 0, e.sk and 1 or 0} end")


def sl_src(u, k):
    t = sl_state(int(u), k)
    return [int(t[i]) for i in range(1, 6)] if t else None


send({"t": "bye"})
tick(1)
F.take_sent()
sl_mp_was = F.multiplayer
F.multiplayer = True
send({**sl_hello, "w": 0})
send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**sl_hello2, "w": 0}, port=sl_port2)
send({"t": "focus", "x": fixed(LX + 2), "y": fixed(LY + 2), "r": 64}, port=sl_port2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=sl_port2)
for i in range(3):
    sl_drills.append(Drill(LX - 9 + 6 * i, LY, rate=1 / (70 + 20 * i)))
sl_run_chain = PutChain(LX - 12, LY + 12, 1 / 96)
sl_idle = PutChain(LX, LY + 12, 1 / 96)
sl_idle.mode = "starved"
sl_idle.ins.status = ST.waiting_for_source_items
sl_chains += [sl_run_chain, sl_idle]
sl_run(60)
F.take_sent()

# --- sched_seek_lean -----------------------------------------------------------------------------------------------
sl_opt("sched on")
sl_opt("sched_world off")
sl_opt("sched_noread off")
sl_opt("mach_anchor off")
sl_opt("sched_mach on")
sl_opt("sched_send on")
r0, i0 = sl_c("sm_seek_reads"), sl_c("sm_idle")
sl_run(900)
lean_reads, lean_idle = sl_c("sm_seek_reads") - r0, sl_c("sm_idle") - i0
st_idle = sl_src(sl_idle.ins.unit_number, 4)
st_run = sl_src(sl_run_chain.ins.unit_number, 4)
check(lean_idle >= 2 and st_idle is not None and st_idle[1] == 1 and st_idle[4] == 0,
      f"sched_seek_lean: the idle chain is handed back to polling without a seek (idle counted {lean_idle} for two clients, its source {st_idle})")
check(st_run is not None and st_run[0] == 0 and st_run[1] == 0,
      f"sched_seek_lean: the running chain still gets onto the schedule: {st_run}")
h0 = sl_c("sm_hit")
sl_run(600)
check(sl_c("sm_hit") - h0 >= 8, f"sched_seek_lean: the running chain's puts are hits ({sl_c('sm_hit') - h0} in 600 ticks, two clients)")
sl_opt("sched_mach off")
sl_run(4)
sl_opt("sched_seek_lean off")
sl_opt("sched_mach on")
r0 = sl_c("sm_seek_reads")
sl_run(900)
old_reads = sl_c("sm_seek_reads") - r0
check(old_reads >= 700 and lean_reads * 3 < old_reads,
      f"sched_seek_lean off: as before, the idle chain is sought ({old_reads} seek reads in 900 ticks against {lean_reads} with it on)")
sl_opt("sched_seek_lean default")
sl_run(4)
F.take_sent()

# --- sched_shed ----------------------------------------------------------------------------------------------------
sl_run(300)
c0, h0 = sl_c("sched_checks"), sl_c("sched_hit")
sl_run(300)
busy = sl_c("sched_checks") - c0
check(busy > 20 and sl_c("sched_hit") - h0 > 0, f"sched_shed: before, the schedule checks its sources ({busy} checks in 300 ticks)")
has = lua.eval("function(u) return package.loaded['scripts.belt_sim_sched'].has(storage.f3d.bs, u) end")
check(bool(has(int(sl_drills[0].e.unit_number))), "sched_shed: before, the drill is the schedule's (has)")
F.take_sent()
sl_pin[0] = 14
sl_run(3)
c0, m0 = sl_c("sched_checks"), sl_c("sched_miss")
sl_run(600)
shed_msgs = [m for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item))]
check(sl_c("sched_checks") - c0 == 0 and sl_c("sched_miss") - m0 == 0 and sl_c("sched_sheds") >= 2,
      f"sched_shed: at pressure 14 no source is checked or measured again ({sl_c('sched_checks') - c0} checks, sheds {sl_c('sched_sheds')})")
check(not has(int(sl_drills[0].e.unit_number)) and lua.eval("storage.f3d.bs.shed") is not None,
      "sched_shed: the drills are left to the actors' polls (has false)")
st_d = sl_src(sl_drills[0].e.unit_number, 1)
check(st_d is not None and st_d[0] == 3 and st_d[2] == 1, f"sched_shed: a drill's source is parked, said off: {st_d}")
ss_off = [r for m in of_type(shed_msgs, "bs") for r in [m.get("ss", [])[i:i + 11] for i in range(0, len(m.get("ss", [])), 11)] if r and r[10] == 3]
check(len(ss_off) >= 3, f"sched_shed: the client that reads the schedule is told its sources are off ({len(ss_off)} ss records)")
puts = {u for d in sl_drills for t, u in d.puts if t > int(g.game.tick) - 500}
got = set()
for m in of_type(shed_msgs, "bs"):
    sl, i = m.get("sl", []), 0
    while i < len(sl):
        n = sl[i + 2]
        got |= {sl[i + 3 + 4 * j] for j in range(n)}
        i += 3 + 4 * n
check(len(puts) >= 6 and len(puts & got) >= len(puts) - 2,
      f"sched_shed: the drills' puts still reach the client, by the polls ({len(puts & got)} of {len(puts)})")
# The pressure falls: back after 600 calm ticks, a few sources a tick.
sl_pin[0] = 2
sl_run(500)
check(lua.eval("storage.f3d.bs.shed") is not None, "sched_shed: still parked before the pressure has stayed low 600 ticks")
sl_run(200)
check(lua.eval("storage.f3d.bs.shed") is None, "sched_shed: back once the pressure stayed low")
c0, h0 = sl_c("sched_checks"), sl_c("sched_hit")
sl_run(600)
check(sl_c("sched_checks") - c0 > 20 and sl_c("sched_hit") - h0 > 4 and bool(has(int(sl_drills[0].e.unit_number))),
      f"sched_shed: after, the sources are measured and hit again ({sl_c('sched_checks') - c0} checks, {sl_c('sched_hit') - h0} hits in 600 ticks)")
# Off: no standing down.
sl_opt("sched_shed off")
sl_pin[0] = 14
c0 = sl_c("sched_checks")
sl_run(300)
check(sl_c("sched_checks") - c0 > 10 and lua.eval("storage.f3d.bs.shed") is None,
      f"sched_shed off: as before, checks go on at pressure 14 ({sl_c('sched_checks') - c0} in 300 ticks)")
sl_pin[0] = None
for name in ("sched_shed", "sched_send", "sched_mach", "mach_anchor", "sched_world", "sched_noread", "sched"):
    sl_opt(name + " default")
send({"t": "bye"}, port=sl_port2)
lua.execute("storage.f3d_gov = nil")
sl_run(4)
F.multiplayer = sl_mp_was
F.take_sent()
