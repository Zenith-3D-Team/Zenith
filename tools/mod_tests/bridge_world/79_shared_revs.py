# Bridge test slice 79_shared_revs.py (Row 1.5: /f3d-perf shared_revs)
# Verifies shared chunk-revision table (`storage.f3d_revs[si][k]`):
#   1. Switch default false, toggle on/off/default via /f3d-perf shared_revs.
#   2. Legacy behavior with shared_revs=false: per-client storage.f3d.revs (late joiner sees rv=0).
#   3. Multi-client event bumps shared revs ONCE (no Nx double-bump), while still clearing per-client
#      counted/count_bo/count_qstreak for every client.
#   4. Late joiner after an entity rotation in a chunk (same entity count n, bumped rv) gets the
#      full chunk + rotated entity, NEVER stale `same`.
#   5. Rejoining client sending matching sub.h gets `same` with 0 find_entities_filtered entity reads.
#   6. Seeding & migration: existing storage.f3d.revs preserved when toggling shared_revs on and
#      across on_configuration_changed / start_clean.
#   7. Extra-client direct UDP actions (rotate) and extra-client count_check still bump storage.f3d_revs.

PORT_79_B = CLIENT_PORT + 11
PORT_79_C = CLIENT_PORT + 12


def _perf79(param):
    return F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def _drain79(steps=1, port=None):
    out = []
    for _ in range(steps):
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            if port is not None and p != port:
                continue
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"79_shared_revs protocol problem: {prob}")
                out.append((p, m) if port is None else m)
    return out


def _hello79(sid, port=CLIENT_PORT):
    send({"t": "hello", "v": 1, "sid": sid, "w": 0, "b": 1, "lv": 1}, port=port)


# 1. Switch default & legacy behavior (shared_revs=false).
# Note: fake_factorio pre-generates chunks in [-3..3, -3..3]. Chunk (2, 2) = tiles [64..96).
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
P79 = g.package.loaded["scripts.perf"]

check(P79.on("shared_revs") is False, "shared_revs: default is false")

_hello79("sr79-leg-1", CLIENT_PORT)
_drain79(10)
belt_leg = spawn("transport-belt", 80.5, 80.5, force="player", direction=0)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
msgs_leg1 = _drain79(12, port=CLIENT_PORT)
ch_leg1 = [m for m in msgs_leg1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(bool(ch_leg1) and "tiles" in ch_leg1[-1], f"shared_revs off: client 1 got full chunk: {ch_leg1}")
n_leg = int(ch_leg1[-1]["n"])

# Rotate belt -> bumps client 1's per-client revs only when shared_revs=false.
belt_leg.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt_leg, "previous_direction": 0}))
check(int(W79.rev(1, "2,2")) > 0, "shared_revs off: client 1 rev bumped after rotation")

# Late joiner with shared_revs=false sees rv=0 and gets legacy stale `same` when sending h.rv=0.
_hello79("sr79-leg-2", PORT_79_B)
_drain79(10)
send({"t": "sub", "c": [[2, 2]], "h": [[1, 2, 2, 0, n_leg]]}, port=PORT_79_B)
msgs_leg2 = _drain79(10, port=PORT_79_B)
ch_leg2 = [m for m in msgs_leg2 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(bool(ch_leg2) and ch_leg2[-1].get("same") == 0,
      f"shared_revs off: preserves exact legacy per-client rev behavior (late joiner sees rv=0): {ch_leg2}")

# 2. Multi-client event bumps shared revs ONCE (no Nx double-bump) & clears per-client state for all.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
P79 = g.package.loaded["scripts.perf"]

_perf79("shared_revs on")
check(P79.on("shared_revs") is True, "shared_revs: /f3d-perf shared_revs on enables switch")
lua.execute('settings.global["f3d-rev-ticks"].value = false')

for sid, port in (("sr79-mc-1", CLIENT_PORT), ("sr79-mc-2", PORT_79_B), ("sr79-mc-3", PORT_79_C)):
    _hello79(sid, port)
_drain79(12)
for port in (CLIENT_PORT, PORT_79_B, PORT_79_C):
    send({"t": "sub", "c": [[2, 2]]}, port=port)
_drain79(15)

# Seed per-client count_check caches on all 3 clients so we can prove all 3 are cleared.
lua.execute("""
  local function seed_client(st)
    st.counted = st.counted or {}
    st.counted["2,2"] = 5
    st.count_bo = st.count_bo or {}
    st.count_bo["2,2"] = { s = 3, n = game.tick + 100 }
    st.count_qstreak = 4
  end
  seed_client(storage.f3d)
  for _, st in pairs(storage.f3d_extra or {}) do
    seed_client(st)
  end
""")
rv_before = int(W79.rev(1, "2,2"))
bumps_before = int(W79.counts.revs_bumps)

ent_mc = spawn("wooden-chest", 80.5, 80.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": ent_mc}))

rv_after = int(W79.rev(1, "2,2"))
bumps_after = int(W79.counts.revs_bumps)
check(rv_after == rv_before + 1,
      f"shared_revs: 3-client event bumps shared rev by +1, not +3 (before={rv_before}, after={rv_after})")
check(bumps_after == bumps_before + 1,
      f"shared_revs: 3-client event records exactly 1 rev bump (before={bumps_before}, after={bumps_after})")

# Verify all 3 clients see the identical rev AND had counted/count_bo cleared.
mc_states_ok = bool(lua.eval("""function(expected_rv)
  local w = package.loaded["scripts.world"]
  local s = package.loaded["scripts.session"]
  local ok = true
  local function check_one()
    local st = storage.f3d
    if w.rev(1, "2,2") ~= expected_rv then ok = false end
    if st.counted and st.counted["2,2"] ~= nil then ok = false end
    if st.count_bo and st.count_bo["2,2"] ~= nil then ok = false end
  end
  s.each_client(check_one)
  return ok
end""")(rv_after))
check(mc_states_ok, "shared_revs: all 3 clients read identical shared rev and had per-client counted/count_bo cleared")

# Repeat with f3d-rev-ticks=true on the same tick -> still +1, not +3.
lua.execute('settings.global["f3d-rev-ticks"].value = true')
rv_tick_before = int(W79.rev(1, "2,2"))
ent_mc2 = spawn("wooden-chest", 82.5, 80.5, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": ent_mc2}))
rv_tick_after = int(W79.rev(1, "2,2"))
expected_tick_rv = max(rv_tick_before + 1, int(g.game.tick))
check(rv_tick_after == expected_tick_rv,
      f"shared_revs: f3d-rev-ticks=true with 3 clients sets exact single-bump rev ({rv_tick_after} vs {expected_tick_rv})")

# 3. Late joiner after entity rotation (same entity count n, bumped rv) gets FULL chunk, NOT `same`.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
_perf79("shared_revs on")

# Place a north-facing belt BEFORE any event (rv=0 in chunk 2,2, n=1).
belt_rot = spawn("transport-belt", 80.5, 80.5, force="player", direction=0)
belt_rot_u = int(belt_rot.unit_number)
_hello79("sr79-rot-1", CLIENT_PORT)
_drain79(10)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
msgs_r1 = _drain79(12, port=CLIENT_PORT)
ch_r1 = [m for m in msgs_r1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(bool(ch_r1) and "tiles" in ch_r1[-1], f"shared_revs rot: client 1 got initial chunk: {ch_r1}")
rv0_rot = int(ch_r1[-1]["rv"])
n0_rot = int(ch_r1[-1]["n"])
check(rv0_rot == 0 and n0_rot >= 1, f"shared_revs rot: initial chunk has rv=0, n={n0_rot}")

# Advance tick and rotate belt in place (entity count n0_rot is UNCHANGED, rev bumps).
_drain79(5)
belt_rot.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt_rot, "previous_direction": 0}))
rv1_rot = int(W79.rev(1, "2,2"))
check(rv1_rot > rv0_rot, f"shared_revs rot: rotation bumped shared rev ({rv0_rot} -> {rv1_rot})")

# Late joiner sends sub.h with old rv=0 and matching entity count n0_rot -> MUST get full chunk, NOT `same`.
_hello79("sr79-rot-late", PORT_79_B)
_drain79(10)
lua.execute(f"""
  local surf = game.surfaces[1]
  _f79_orig_find = rawget(surf, "find_entities_filtered")
  _f79_snap_finds = 0
  _f79_watch_port = {PORT_79_B}
  rawset(surf, "find_entities_filtered", function(f)
    local st = storage and storage.f3d
    -- step >= 1 excludes fake_factorio's count_entities_filtered (step == -1) and counts real entity reads.
    if st and st.client and st.client.port == _f79_watch_port and st.snap ~= nil and (st.snap.step or -1) >= 1 and f and f.invert == true then
      _f79_snap_finds = _f79_snap_finds + 1
    end
    return _f79_orig_find(f)
  end)
""")
send({"t": "sub", "c": [[2, 2]], "h": [[1, 2, 2, rv0_rot, n0_rot]]}, port=PORT_79_B)
msgs_late = _drain79(12, port=PORT_79_B)
snap_finds_late = int(lua.eval("_f79_snap_finds"))
ch_late = [m for m in msgs_late if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
ents_late = [e for m in msgs_late if m.get("t") == "ents" and m.get("cx") == 2 and m.get("cy") == 2 for e in m.get("e", [])]
belt_rec = [e for e in ents_late if e[0] == belt_rot_u]
check(bool(ch_late) and "same" not in ch_late[-1] and "tiles" in ch_late[-1] and int(ch_late[-1]["rv"]) == rv1_rot
      and snap_finds_late >= 1,
      f"shared_revs: late joiner after rotation gets full chunk with rv={rv1_rot}, not stale same: {ch_late} (snap_finds={snap_finds_late})")
check(bool(belt_rec) and int(belt_rec[0][4]) == 4,
      f"shared_revs: late joiner receives rotated belt direction=4: {belt_rec}")

# 4. Rejoining client sending matching sub.h gets `same` with 0 chunk-snapshot entity reads!
send({"t": "bye"}, port=PORT_79_B)
_drain79(2)
_hello79("sr79-rot-late", PORT_79_C)
_drain79(10)

lua.execute(f"_f79_watch_port = {PORT_79_C}; _f79_snap_finds = 0")
send({"t": "sub", "c": [[2, 2]], "h": [[1, 2, 2, rv1_rot, n0_rot]]}, port=PORT_79_C)
msgs_rejoin = _drain79(10, port=PORT_79_C)
snap_finds_rejoin = int(lua.eval("_f79_snap_finds"))
lua.execute('rawset(game.surfaces[1], "find_entities_filtered", _f79_orig_find)')

ch_rejoin = [m for m in msgs_rejoin if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
ents_rejoin = [m for m in msgs_rejoin if m.get("t") == "ents" and m.get("cx") == 2 and m.get("cy") == 2]
check(bool(ch_rejoin) and int(ch_rejoin[-1].get("same", -1)) == rv1_rot and not ents_rejoin,
      f"shared_revs: rejoining client with matching sub.h gets same={rv1_rot} and no ents: {ch_rejoin}")
check(snap_finds_rejoin == 0,
      f"shared_revs: rejoining client `same` path makes 0 chunk-snapshot entity reads (got {snap_finds_rejoin})")

# 5. Migration & toggle seeding: existing storage.f3d.revs preserved on toggle and across start_clean.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
_hello79("sr79-mig-1", CLIENT_PORT)
_drain79(10)
ent_mig = spawn("wooden-chest", 112.5, 112.5, force="player")  # chunk (3, 3)
F["raise"]("script_raised_built", lua.table_from({"entity": ent_mig}))
leg_rv = int(W79.rev(1, "3,3"))
check(leg_rv > 0, f"shared_revs migration: legacy rev populated before toggle ({leg_rv})")

_perf79("shared_revs on")
check(int(W79.rev(1, "3,3")) == leg_rv and int(g.storage.f3d_revs[1]["3,3"]) == leg_rv,
      f"shared_revs migration: toggling on seeds storage.f3d_revs from existing revs ({W79.rev(1, '3,3')} vs {leg_rv})")

# Bridge version upgrade (on_configuration_changed -> start_clean) must preserve storage.f3d_revs!
F.on_config(lua.table_from({
    "mod_changes": {"factorio-3d-bridge": {"old_version": "0.1.0", "new_version": "0.2.0"}}
}, recursive=True))
check(int(W79.rev(1, "3,3")) == leg_rv and int(g.storage.f3d_revs[1]["3,3"]) == leg_rv,
      f"shared_revs migration: storage.f3d_revs survives on_configuration_changed/start_clean ({W79.rev(1, '3,3')} vs {leg_rv})")

# 6. Extra-client direct UDP rotate (outside each_client) AND extra-client count_check still bump shared revs.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
W79.count_interval = 1
_perf79("shared_revs on")

_hello79("sr79-ex-1", CLIENT_PORT)
_hello79("sr79-ex-2", PORT_79_B)
_drain79(12)

# Move extra client's character near chunk (-2, -2) (x=-48.5, y=-48.5) while client 1 stays near (0, 0).
lua.execute(f'storage.f3d_extra[{PORT_79_B}].puppet.teleport({{-48.5, -50.5}})')
belt_ex = spawn("transport-belt", -48.5, -48.5, force="player", direction=0)
chest_ex = spawn("wooden-chest", -46.5, -48.5, force="player")
send({"t": "sub", "c": [[0, 0]]}, port=CLIENT_PORT)
send({"t": "sub", "c": [[-2, -2]]}, port=PORT_79_B)
_drain79(15)

rv_ex0 = int(W79.rev(1, "-2,-2"))
send({
    "t": "rotate",
    "u": int(belt_ex.unit_number),
    "p": int(g.package.loaded["scripts.registry"].entity_id("transport-belt")),
    "x": fixed(-48.5),
    "y": fixed(-48.5),
    "rev": 0,
}, port=PORT_79_B)
_drain79(3)
rv_ex1 = int(W79.rev(1, "-2,-2"))
check(rv_ex1 > rv_ex0, f"shared_revs: extra-client direct UDP rotate bumps shared rev ({rv_ex0} -> {rv_ex1})")

# Now silently destroy chest_ex (no event) in chunk (-2, -2), where only extra client is subscribed.
_drain79(4)
rv_ex_cc0 = int(W79.rev(1, "-2,-2"))
chest_ex.destroy()
_drain79(20)
rv_ex_cc1 = int(W79.rev(1, "-2,-2"))
check(rv_ex_cc1 > rv_ex_cc0,
      f"shared_revs: extra-client count_check on silent destroy bumps shared rev ({rv_ex_cc0} -> {rv_ex_cc1})")

# Restore switch default cleanly.
_perf79("shared_revs default")
check(g.package.loaded["scripts.perf"].on("shared_revs") is False, "shared_revs: default restored to false")

# 7. Multi-client seed_shared_revs takes max across primary & extra clients (including revs_floor),
#    and `/f3d-perf launch shared_revs on` also triggers seeding.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_hello79("sr79-seed-1", CLIENT_PORT)
_hello79("sr79-seed-2", PORT_79_B)
_drain79(10)
lua.execute(f"""
  storage.f3d.revs = {{ [1] = {{ ["0,0"] = 3, ["1,0"] = 7 }} }}
  storage.f3d.revs_floor = {{ [2] = 4 }}
  storage.f3d_extra[{PORT_79_B}].revs = {{ [1] = {{ ["0,0"] = 9, ["2,0"] = 5 }} }}
  storage.f3d_extra[{PORT_79_B}].revs_floor = {{ [2] = 11, [3] = 2 }}
""")
_perf79("launch shared_revs on")
check(int(W79.rev(1, "0,0")) == 9 and int(W79.rev(1, "1,0")) == 7 and int(W79.rev(1, "2,0")) == 5,
      f"shared_revs launch seed: max across primary & extra revs ({W79.rev(1,'0,0')}, {W79.rev(1,'1,0')}, {W79.rev(1,'2,0')})")
check(int(W79.rev(2, "9,9")) == 11 and int(W79.rev(3, "9,9")) == 2,
      f"shared_revs launch seed: max across primary & extra revs_floor ({W79.rev(2,'9,9')}, {W79.rev(3,'9,9')})")
_perf79("launch reset")

# 8. Client 1 disconnects (storage.f3d.client == nil) while Client 2 stays connected:
#    each_client still runs first_state and bumps storage.f3d_revs once on world events.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf79("shared_revs on")
_hello79("sr79-c1-drop-1", CLIENT_PORT)
_hello79("sr79-c1-drop-2", PORT_79_B)
_drain79(12)
send({"t": "bye"}, port=CLIENT_PORT)
_drain79(3)
check(lua.eval("storage.f3d.client == nil") and lua.eval(f"storage.f3d_extra[{PORT_79_B}] ~= nil"),
      "shared_revs: primary client disconnected while extra client stays connected")
belt_drop = spawn("transport-belt", 80.5, 80.5, force="player", direction=0)
rv_drop0 = int(W79.rev(1, "2,2"))
belt_drop.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt_drop, "previous_direction": 0}))
rv_drop1 = int(W79.rev(1, "2,2"))
check(rv_drop1 == rv_drop0 + 1,
      f"shared_revs: rotation with primary client gone and extra client connected bumps shared rev once ({rv_drop0}->{rv_drop1})")
_perf79("shared_revs default")
check(g.package.loaded["scripts.perf"].on("shared_revs") is False, "shared_revs: default restored to false after edge cases")

# 9. Fix 1: Toggling shared_revs on -> off (and launch reset, and off -> on -> off -> on)
#    merges storage.f3d_revs & storage.f3d_revs_floor back into EVERY client so revisions never
#    regress and stale `same` is never returned; seed_shared_revs(nil, src_floor) also works.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_hello79("sr79-tog-1", CLIENT_PORT)
_hello79("sr79-tog-2", PORT_79_B)
_drain79(12)

belt_tog = spawn("transport-belt", 80.5, 80.5, force="player", direction=0)
send({"t": "sub", "c": [[2, 2]]}, port=PORT_79_B)
msgs_t0 = _drain79(12, port=PORT_79_B)
ch_t0 = [m for m in msgs_t0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
rv_t0, n_t0 = int(ch_t0["rv"]), int(ch_t0["n"])
send({"t": "sub", "c": []}, port=PORT_79_B)
_drain79(2, port=PORT_79_B)

# Turn shared_revs ON via launch, rotate belt + set a surface floor, then run `/f3d-perf launch reset` (on -> off).
_perf79("launch shared_revs on")
_perf79("rev_extra_events on")
belt_tog.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt_tog, "previous_direction": 0}))
F["raise"]("on_surface_cleared", lua.table_from({"surface_index": 6}))
rv_shared_mid = int(W79.rev(1, "2,2"))
fl_shared_mid = int(W79.rev(6, "0,0"))
check(rv_shared_mid > rv_t0 and fl_shared_mid > 0,
      f"shared_revs toggle: bumped while on (rv={rv_shared_mid}, fl6={fl_shared_mid})")

_perf79("launch reset")
check(g.package.loaded["scripts.perf"].on("shared_revs") is False, "shared_revs toggle: launch reset turned shared_revs off")
revs_after_off = bool(lua.eval(f"""function(rv_exp, fl_exp)
  local s = package.loaded["scripts.session"]
  local w = package.loaded["scripts.world"]
  local ok = true
  s.each_client(function()
    if w.rev(1, "2,2") < rv_exp or w.rev(6, "0,0") < fl_exp then ok = false end
  end)
  return ok
end""")(rv_shared_mid, fl_shared_mid))
check(revs_after_off, "shared_revs toggle on->off: every client retained shared revs & surface floor without regressing")

# Client 2 resubscribing with pre-rotation sub.h AFTER toggling off must STILL get full chunk, NOT stale `same`!
send({"t": "sub", "c": [[2, 2]], "h": [[1, 2, 2, rv_t0, n_t0]]}, port=PORT_79_B)
msgs_t1 = _drain79(12, port=PORT_79_B)
ch_t1 = [m for m in msgs_t1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
check("same" not in ch_t1 and "tiles" in ch_t1 and int(ch_t1["rv"]) >= rv_shared_mid,
      f"shared_revs toggle on->off: resubscribe with old sub.h never returns stale same: {ch_t1}")

# Bump again while off, toggle back ON -> off -> on: monotonically advances.
belt_tog.direction = 8
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt_tog, "previous_direction": 4}))
rv_off_bump = int(W79.rev(1, "2,2"))
_perf79("shared_revs on")
check(int(W79.rev(1, "2,2")) == rv_off_bump and int(W79.rev(6, "0,0")) == fl_shared_mid,
      f"shared_revs off->on->off->on: preserves off-mode bump ({W79.rev(1,'2,2')} vs {rv_off_bump})")
_perf79("shared_revs off")
check(int(W79.rev(1, "2,2")) == rv_off_bump and int(W79.rev(6, "0,0")) == fl_shared_mid,
      "shared_revs off->on->off->on: second toggle off keeps monotonic rev and floor")

# seed_shared_revs(nil, src_floor) merges floor even when src_revs is nil.
lua.execute('package.loaded["scripts.world"].seed_shared_revs(nil, { [14] = 23 })')
check(int(g.storage.f3d_revs_floor[14]) == 23,
      f"seed_shared_revs(nil, src_floor): merges src_floor when src_revs is nil (got {g.storage.f3d_revs_floor[14]})")

# 10. Fix 2: Extra-client watched_cliffs (on_object_destroyed), refresh_cliffs_at, and refresh_turrets
#     pass force_shared=true so extra clients bump storage.f3d_revs even when Client 1 didn't watch.
fresh_world()
F.multiplayer = True
W79 = g.package.loaded["scripts.world"]
T79 = g.package.loaded["scripts.tracker"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf79("shared_revs on")
_hello79("sr79-exf-1", CLIENT_PORT)
_hello79("sr79-exf-2", PORT_79_B)
_drain79(12)

# (a) Extra-client watched_cliffs destroyed via on_object_destroyed (Client 1 has no watched_cliffs entry).
rv_wc0 = int(W79.rev(1, "2,2"))
lua.execute(f"""
  local st = storage.f3d_extra[{PORT_79_B}]
  st.watched_cliffs = {{ [99901] = {{ s = 1, x = 80.5, y = 80.5, u = 0, p = 1, exp = game.tick + 100 }} }}
""")
F["raise"]("on_object_destroyed", lua.table_from({"registration_number": 99901, "useful_id": 0, "type": 1}))
rv_wc1 = int(W79.rev(1, "2,2"))
check(rv_wc1 == rv_wc0 + 1,
      f"shared_revs Fix 2: extra-client watched_cliffs on_object_destroyed bumps shared rev ({rv_wc0}->{rv_wc1})")

# (b) Extra-client cliff_refresh (refresh_cliffs_at during tracker.tick inside each_client).
cliff_nb = spawn("cliff", -48.5, -48.5, force="neutral")  # chunk (-2, -2)
rv_cr0 = int(W79.rev(1, "-2,-2"))
lua.execute(f"""
  local st = storage.f3d_extra[{PORT_79_B}]
  st.cliff_refresh = {{ {{ surface = 1, x = -48.5, y = -48.5 }} }}
""")
_drain79(2)
rv_cr1 = int(W79.rev(1, "-2,-2"))
check(rv_cr1 == rv_cr0 + 1,
      f"shared_revs Fix 2: extra-client refresh_cliffs_at bumps shared rev ({rv_cr0}->{rv_cr1})")

# (c) Extra-client turret_colors on on_player_changed_color (M.refresh_turrets inside each_client).
tur_ex = spawn("gun-turret", 48.5, 48.5, force="player")  # chunk (1, 1)
tur_u = int(tur_ex.unit_number)
rv_tc0 = int(W79.rev(1, "1,1"))
lua.execute(f"""
  local st = storage.f3d_extra[{PORT_79_B}]
  st.turret_colors = {{ [{tur_u}] = {{ r = 1, g = 0, b = 0, a = 1 }} }}
  local p = F.make_offline_player(77, "color-test", 48.5, 48.5)
  F.player_data[p].color = {{ r = 0, g = 1, b = 0, a = 1 }}
""")
F["raise"]("on_player_changed_color", lua.table_from({"player_index": 77}))
rv_tc1 = int(W79.rev(1, "1,1"))
check(rv_tc1 == rv_tc0 + 1,
      f"shared_revs Fix 2: extra-client refresh_turrets bumps shared rev ({rv_tc0}->{rv_tc1})")

# 11. Review Fixes 3 & 4:
#     (a) Overlapping 2-client watched_cliffs, refresh_cliffs_at, and refresh_turrets bump shared
#         rev by EXACTLY +1 per tick (deduplicated per (tick, tag, si, k), no +2/+3/+4 double-bump),
#         and reset on tick advance.
tick()  # advance tick so dedup table starts fresh
rv_owc0 = int(W79.rev(1, "2,2"))
lua.execute(f"""
  local e = {{ s = 1, x = 80.5, y = 80.5, u = 0, p = 1, exp = game.tick + 100 }}
  storage.f3d.watched_cliffs = {{ [99902] = e }}
  storage.f3d_extra[{PORT_79_B}].watched_cliffs = {{ [99902] = {{ s = 1, x = 80.5, y = 80.5, u = 0, p = 1, exp = game.tick + 100 }} }}
""")
F["raise"]("on_object_destroyed", lua.table_from({"registration_number": 99902, "useful_id": 0, "type": 1}))
rv_owc1 = int(W79.rev(1, "2,2"))
check(rv_owc1 == rv_owc0 + 1,
      f"shared_revs dedup: 2-client overlapping watched_cliffs bumps rev by +1 ({rv_owc0}->{rv_owc1})")

tick()
rv_ocr0 = int(W79.rev(1, "-2,-2"))
lua.execute(f"""
  storage.f3d.cliff_refresh = {{ {{ surface = 1, x = -48.5, y = -48.5 }} }}
  storage.f3d_extra[{PORT_79_B}].cliff_refresh = {{ {{ surface = 1, x = -48.5, y = -48.5 }} }}
""")
_drain79(2)
rv_ocr1 = int(W79.rev(1, "-2,-2"))
check(rv_ocr1 == rv_ocr0 + 1,
      f"shared_revs dedup: 2-client overlapping refresh_cliffs_at bumps rev by +1 ({rv_ocr0}->{rv_ocr1})")

tick()
rv_otc0 = int(W79.rev(1, "1,1"))
lua.execute(f"""
  storage.f3d.turret_colors = {{ [{tur_u}] = {{ r = 1, g = 0, b = 0, a = 1 }} }}
  storage.f3d_extra[{PORT_79_B}].turret_colors = {{ [{tur_u}] = {{ r = 1, g = 0, b = 0, a = 1 }} }}
  F.player_data[game.get_player(77)].color = {{ r = 0, g = 0, b = 1, a = 1 }}
""")
F["raise"]("on_player_changed_color", lua.table_from({"player_index": 77}))
rv_otc1 = int(W79.rev(1, "1,1"))
check(rv_otc1 == rv_otc0 + 1,
      f"shared_revs dedup: 2-client overlapping refresh_turrets bumps rev by +1, not +3/+4 ({rv_otc0}->{rv_otc1})")
# Next tick resets dedup cleanly so a subsequent color change bumps by +1 again.
tick()
lua.execute('F.player_data[game.get_player(77)].color = { r = 1, g = 1, b = 0, a = 1 }')
F["raise"]("on_player_changed_color", lua.table_from({"player_index": 77}))
rv_otc2 = int(W79.rev(1, "1,1"))
check(rv_otc2 == rv_otc1 + 1,
      f"shared_revs dedup: tick advance resets dedup cleanly ({rv_otc1}->{rv_otc2})")

#     (b) merge_dec_sig_into keeps higher-rv dec_sig regardless of client order, and tie-breaks
#         deterministically by sorted extra port order.
_perf79("shared_revs off")
lua.execute(f"""
  storage.f3d_dec_sig = nil
  storage.f3d.dec_sig = {{ [1] = {{ ["2,2"] = {{ dn = 1, dh = 111, rv = 2 }} }} }}
  storage.f3d_extra[{PORT_79_B}].dec_sig = {{ [1] = {{ ["2,2"] = {{ dn = 3, dh = 333, rv = 5 }} }} }}
""")
_perf79("shared_revs on")
check(bool(lua.eval('storage.f3d_dec_sig[1]["2,2"].dn == 3 and storage.f3d_dec_sig[1]["2,2"].dh == 333 and storage.f3d_dec_sig[1]["2,2"].rv == 5')),
      "merge_dec_sig_into: higher-rv extra client wins over lower-rv primary")

# Swap order: primary has higher rv (5), extra has lower rv (2) -> primary still wins!
_perf79("shared_revs off")
lua.execute(f"""
  storage.f3d_dec_sig = nil
  storage.f3d.dec_sig = {{ [1] = {{ ["2,2"] = {{ dn = 3, dh = 333, rv = 5 }} }} }}
  storage.f3d_extra[{PORT_79_B}].dec_sig = {{ [1] = {{ ["2,2"] = {{ dn = 1, dh = 111, rv = 2 }} }} }}
""")
_perf79("shared_revs on")
check(bool(lua.eval('storage.f3d_dec_sig[1]["2,2"].dn == 3 and storage.f3d_dec_sig[1]["2,2"].dh == 333 and storage.f3d_dec_sig[1]["2,2"].rv == 5')),
      "merge_dec_sig_into: higher-rv primary wins over lower-rv extra (order-independent)")

# Deterministic sorted-port tie-break when two extra clients share equal rv (primary has none).
_perf79("shared_revs off")
lua.execute(f"""
  storage.f3d_dec_sig = nil
  storage.f3d.dec_sig = nil
  storage.f3d_extra[{PORT_79_B + 5}] = {{ extra = true, dec_sig = {{ [1] = {{ ["3,3"] = {{ dn = 9, dh = 999, rv = 4 }} }} }} }}
  storage.f3d_extra[{PORT_79_B}].dec_sig = {{ [1] = {{ ["3,3"] = {{ dn = 4, dh = 444, rv = 4 }} }} }}
""")
_perf79("shared_revs on")
check(bool(lua.eval('storage.f3d_dec_sig[1]["3,3"].dn == 4 and storage.f3d_dec_sig[1]["3,3"].dh == 444 and storage.f3d_dec_sig[1]["3,3"].rv == 4')),
      "merge_dec_sig_into: equal-rv tie-break deterministically picks lowest sorted port")
lua.execute(f"storage.f3d_extra[{PORT_79_B + 5}] = nil")

_perf79("shared_revs default")
_perf79("rev_extra_events default")
check(g.package.loaded["scripts.perf"].on("shared_revs") is False, "shared_revs: final default restored to false")
