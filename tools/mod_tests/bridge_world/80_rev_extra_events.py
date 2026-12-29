# Bridge test slice 80_rev_extra_events.py (Row 1.7: /f3d-perf rev_extra_events & silent-destroy tests)
# Verifies:
#   1. Switch default false, toggle on/off/default via /f3d-perf rev_extra_events.
#   2. All 12 missing/gated Factorio 2.1 events do NOT bump world.revs when rev_extra_events=false
#      (with cliff_destroy/circuit_ev_034 off for the 2 gated ones).
#   3. All 12 events DO bump world.revs when rev_extra_events=true:
#      - on_chunk_deleted (also verifies lod_revs not double-bumped)
#      - on_surface_cleared, on_surface_deleted, on_surface_imported (bumps both rv==0 and rv>0 chunks)
#      - on_biter_base_built, on_trigger_created_entity
#      - on_area_cloned (multi-chunk + 2-tile border)
#      - on_brush_cloned (destination_offset - source_offset)
#      - on_pre_ghost_deconstructed, on_pre_ghost_upgraded
#      - on_pre_robot_exploded_cliff (even with cliff_destroy=false)
#      - script_raised_teleported (even with circuit_ev_034=false; both old & new chunks/surfaces)
#   4. Combined rev_extra_events=true + shared_revs=true with 2 clients: single-bump (no Nx double-bump)
#      and late joiner sees bumped rev.
#   5. Silent entity destroy (`e.destroy()` without event):
#      - Resubscribe with stale `sub.h` (matching rv, stale n) is NEVER answered `same` (caught by h.n ~= job.count).
#      - Active subscription `count_check` catches silent destroy, bumps rev, and re-sends full chunk.

PORT_80_B = CLIENT_PORT + 21

# Two scripts of the mod may want the same event (tracker.lua and event_sounds.lua: on_biter_base_built).
_ev_names = {int(i): str(n) for n, i in lua.eval("defines.events").items()}
_dropped80 = sorted(_ev_names.get(int(i), str(i)) for i in F.handlers_dropped.values())
check(not _dropped80, f"no script of the mod throws away the event handler of another: {_dropped80}")
PORT_80_C = CLIENT_PORT + 22


def _perf80(param):
    return F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def _drain80(steps=1, port=None):
    out = []
    for _ in range(steps):
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            if port is not None and p != port:
                continue
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"80_rev_extra_events protocol problem: {prob}")
                out.append((p, m) if port is None else m)
    return out


def _hello80(sid, port=CLIENT_PORT):
    send({"t": "hello", "v": 1, "sid": sid, "w": 0, "b": 1, "lv": 1}, port=port)


def _setup_80(rev_extra_on):
    fresh_world()
    F.multiplayer = True
    _hello80("rev80-1", CLIENT_PORT)
    _drain80(10)
    lua.execute('settings.global["f3d-rev-ticks"].value = false')
    _perf80("cliff_destroy off")
    _perf80("circuit_ev_034 off")
    _perf80("rev_extra_events on" if rev_extra_on else "rev_extra_events off")
    return g.package.loaded["scripts.world"]


# 1. Switch default check.
fresh_world()
check(g.package.loaded["scripts.perf"].on("rev_extra_events") is False, "rev_extra_events: default is false")

# 2 & 3. Run all 12 events with rev_extra_events=false (legacy) and rev_extra_events=true (bumped).
for extra_on in (False, True):
    tag = "on" if extra_on else "off"
    W80 = _setup_80(extra_on)
    surf1 = g.game.surfaces[1]

    # (a) on_chunk_deleted
    r0 = int(W80.rev(1, "2,1"))
    lr0 = int(W80.region_rev(1, 0, 0))
    F["raise"]("on_chunk_deleted", lua.table_from({
        "surface_index": 1, "positions": [{"x": 2, "y": 1}, {"x": 2, "y": 1}],
    }, recursive=True))
    r1 = int(W80.rev(1, "2,1"))
    lr1 = int(W80.region_rev(1, 0, 0))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_chunk_deleted rev {r0}->{r1}")
    check(lr1 == lr0 + 1,
          f"rev_extra ({tag}): on_chunk_deleted bumps region_rev once (no double-bump): {lr0}->{lr1}")

    # (b) on_biter_base_built (chunk 1,2 => tiles 32..64, 64..96)
    r0 = int(W80.rev(1, "1,2"))
    spawner = spawn("wooden-chest", 48.5, 80.5, force="enemy")
    F["raise"]("on_biter_base_built", lua.table_from({"entity": spawner}))
    r1 = int(W80.rev(1, "1,2"))
    # +1 either way: nests_seen (on by default) sends and counts a settled nest itself, rev_extra or not.
    check(r1 == r0 + 1, f"rev_extra ({tag}): on_biter_base_built rev {r0}->{r1}")

    # (c) on_trigger_created_entity (chunk 2,2 => tiles 64..96, 64..96)
    r0 = int(W80.rev(1, "2,2"))
    trig_e = spawn("wooden-chest", 80.5, 80.5, force="player")
    F["raise"]("on_trigger_created_entity", lua.table_from({"entity": trig_e}))
    r1 = int(W80.rev(1, "2,2"))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_trigger_created_entity rev {r0}->{r1}")

    # (d) on_area_cloned across chunks (0, 3) and (1, 3) plus 2-tile border into (-1, 3)
    ra0, rb0, rc0 = int(W80.rev(1, "0,3")), int(W80.rev(1, "1,3")), int(W80.rev(1, "-1,3"))
    F["raise"]("on_area_cloned", lua.table_from({
        "source_surface": surf1,
        "destination_surface": surf1,
        "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 10, "y": 10}},
        "destination_area": {"left_top": {"x": 1.0, "y": 100.0}, "right_bottom": {"x": 40.0, "y": 110.0}},
    }, recursive=True))
    ra1, rb1, rc1 = int(W80.rev(1, "0,3")), int(W80.rev(1, "1,3")), int(W80.rev(1, "-1,3"))
    if extra_on:
        check(ra1 == ra0 + 1 and rb1 == rb0 + 1 and rc1 == rc0 + 1,
              f"rev_extra (on): on_area_cloned bumps overlapped chunks + 2-tile border ({ra0}->{ra1}, {rb0}->{rb1}, {rc0}->{rc1})")
    else:
        check(ra1 == ra0 and rb1 == rb0 and rc1 == rc0,
              f"rev_extra (off): on_area_cloned does not bump ({ra0}->{ra1}, {rb0}->{rb1}, {rc0}->{rc1})")

    # (e) on_brush_cloned: source (10,10) with source_offset (2,2) and destination_offset (100, -50) -> dest (108, -42) -> chunk (3, -2)
    r0 = int(W80.rev(1, "3,-2"))
    F["raise"]("on_brush_cloned", lua.table_from({
        "source_surface": surf1,
        "destination_surface": surf1,
        "source_positions": [{"x": 10, "y": 10}, {"x": 11, "y": 10}],
        "source_offset": {"x": 2, "y": 2},
        "destination_offset": {"x": 100, "y": -50},
    }, recursive=True))
    r1 = int(W80.rev(1, "3,-2"))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_brush_cloned rev {r0}->{r1}")

    # (f) on_pre_ghost_deconstructed (event.ghost!)
    r0 = int(W80.rev(1, "-2,1"))
    ghost_d = spawn("wooden-chest", -48.5, 48.5, force="player")
    F["raise"]("on_pre_ghost_deconstructed", lua.table_from({"ghost": ghost_d}))
    r1 = int(W80.rev(1, "-2,1"))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_pre_ghost_deconstructed rev {r0}->{r1}")

    # (g) on_pre_ghost_upgraded (event.ghost!)
    r0 = int(W80.rev(1, "-2,2"))
    ghost_u = spawn("wooden-chest", -48.5, 80.5, force="player")
    F["raise"]("on_pre_ghost_upgraded", lua.table_from({"ghost": ghost_u}))
    r1 = int(W80.rev(1, "-2,2"))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_pre_ghost_upgraded rev {r0}->{r1}")

    # (h) on_pre_robot_exploded_cliff with cliff_destroy=false
    r0 = int(W80.rev(1, "-1,-2"))
    cliff_e = spawn("cliff", -16.5, -48.5, force="neutral")
    F["raise"]("on_pre_robot_exploded_cliff", lua.table_from({"cliff": cliff_e}))
    r1 = int(W80.rev(1, "-1,-2"))
    check((r1 == r0 + 1) if extra_on else (r1 == r0),
          f"rev_extra ({tag}): on_pre_robot_exploded_cliff (cliff_destroy=off) rev {r0}->{r1}")

    # (i) script_raised_teleported with circuit_ev_034=false (old chunk (-3,-3) -> new chunk (3,-3))
    ro0, rn0 = int(W80.rev(1, "-3,-3")), int(W80.rev(1, "3,-3"))
    tp_e = spawn("wooden-chest", 112.5, -80.5, force="player")
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": tp_e,
        "old_surface_index": 1,
        "old_position": {"x": -80.5, "y": -80.5},
    }, recursive=True))
    ro1, rn1 = int(W80.rev(1, "-3,-3")), int(W80.rev(1, "3,-3"))
    if extra_on:
        check(ro1 == ro0 + 1 and rn1 == rn0 + 1,
              f"rev_extra (on): script_raised_teleported (circuit_ev_034=off) bumps old & new ({ro0}->{ro1}, {rn0}->{rn1})")
    else:
        check(ro1 == ro0 and rn1 == rn0,
              f"rev_extra (off): script_raised_teleported (circuit_ev_034=off) does not bump ({ro0}->{ro1}, {rn0}->{rn1})")

    # (j) on_surface_imported (bumps both rv==0 chunk AND previously-bumped chunk on surface 7)
    W80.bump(7, lua.table_from({"x": 16, "y": 16}))  # chunk (0,0) on surface 7 -> rv=1; chunk (5,5) -> rv=0
    rz0, rb_s0 = int(W80.rev(7, "5,5")), int(W80.rev(7, "0,0"))
    check(rz0 == 0 and rb_s0 == 1, f"rev_extra ({tag}): surface 7 setup rz={rz0}, rb={rb_s0}")
    F["raise"]("on_surface_imported", lua.table_from({"surface_index": 7, "original_name": "imp"}))
    rz1, rb_s1 = int(W80.rev(7, "5,5")), int(W80.rev(7, "0,0"))
    if extra_on:
        check(rz1 > rz0 and rb_s1 > rb_s0,
              f"rev_extra (on): on_surface_imported bumps both rv==0 ({rz0}->{rz1}) and rv>0 ({rb_s0}->{rb_s1})")
    else:
        check(rz1 == rz0 and rb_s1 == rb_s0,
              f"rev_extra (off): on_surface_imported does not bump ({rz0}->{rz1}, {rb_s0}->{rb_s1})")

    # (k) on_surface_cleared (bumps both rv==0 and rv>0 chunks on surface 8)
    W80.bump(8, lua.table_from({"x": 16, "y": 16}))
    rz0, rb_s0 = int(W80.rev(8, "4,4")), int(W80.rev(8, "0,0"))
    F["raise"]("on_surface_cleared", lua.table_from({"surface_index": 8}))
    rz1, rb_s1 = int(W80.rev(8, "4,4")), int(W80.rev(8, "0,0"))
    if extra_on:
        check(rz1 > rz0 and rb_s1 > rb_s0 and (g.storage.f3d.revs is None or g.storage.f3d.revs[8] is None),
              f"rev_extra (on): on_surface_cleared bumps both rv==0 ({rz0}->{rz1}) and rv>0 ({rb_s0}->{rb_s1}) and clears table")
    else:
        check(rz1 == rz0 and rb_s1 == rb_s0,
              f"rev_extra (off): on_surface_cleared does not bump ({rz0}->{rz1}, {rb_s0}->{rb_s1})")

    # (l) on_surface_deleted (bumps both rv==0 and rv>0 chunks on surface 9)
    W80.bump(9, lua.table_from({"x": 16, "y": 16}))
    rz0, rb_s0 = int(W80.rev(9, "4,4")), int(W80.rev(9, "0,0"))
    F["raise"]("on_surface_deleted", lua.table_from({"surface_index": 9}))
    rz1, rb_s1 = int(W80.rev(9, "4,4")), int(W80.rev(9, "0,0"))
    if extra_on:
        check(rz1 > rz0 and rb_s1 > rb_s0 and (g.storage.f3d.revs is None or g.storage.f3d.revs[9] is None),
              f"rev_extra (on): on_surface_deleted bumps both rv==0 ({rz0}->{rz1}) and rv>0 ({rb_s0}->{rb_s1}) and clears table")
    else:
        check(rz1 == rz0 and rb_s1 == rb_s0,
              f"rev_extra (off): on_surface_deleted does not bump ({rz0}->{rz1}, {rb_s0}->{rb_s1})")

# 4. Combined rev_extra_events=true + shared_revs=true with 2 clients -> single-bump & late joiner visibility.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")
_hello80("rev80-mc-1", CLIENT_PORT)
_hello80("rev80-mc-2", PORT_80_B)
_drain80(12)

r_del0 = int(W80.rev(1, "2,2"))
F["raise"]("on_chunk_deleted", lua.table_from({"surface_index": 1, "positions": [{"x": 2, "y": 2}]}, recursive=True))
r_del1 = int(W80.rev(1, "2,2"))
check(r_del1 == r_del0 + 1,
      f"rev_extra + shared_revs: 2-client on_chunk_deleted bumps shared rev once ({r_del0}->{r_del1})")

r_ac0 = int(W80.rev(1, "1,1"))
F["raise"]("on_area_cloned", lua.table_from({
    "source_surface": g.game.surfaces[1],
    "destination_surface": g.game.surfaces[1],
    "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 4, "y": 4}},
    "destination_area": {"left_top": {"x": 40, "y": 40}, "right_bottom": {"x": 48, "y": 48}},
}, recursive=True))
r_ac1 = int(W80.rev(1, "1,1"))
check(r_ac1 == r_ac0 + 1,
      f"rev_extra + shared_revs: 2-client on_area_cloned bumps shared rev once ({r_ac0}->{r_ac1})")

r_sc0 = int(W80.rev(5, "0,0"))
F["raise"]("on_surface_cleared", lua.table_from({"surface_index": 5}))
r_sc1 = int(W80.rev(5, "0,0"))
check(r_sc1 == r_sc0 + 1,
      f"rev_extra + shared_revs: 2-client on_surface_cleared bumps shared floor once ({r_sc0}->{r_sc1})")

# Late joiner sees surface 5's bumped floor and chunk (2,2)'s bumped rev!
_hello80("rev80-mc-late", PORT_80_C)
_drain80(10)
late_ok = bool(lua.eval(f"""function(r_del, r_sc)
  local s = package.loaded["scripts.session"]
  local w = package.loaded["scripts.world"]
  return s.serve(storage.f3d_extra[{PORT_80_C}], function()
    return w.rev(1, "2,2") == r_del and w.rev(5, "0,0") == r_sc
  end)
end""")(r_del1, r_sc1))
check(late_ok, "rev_extra + shared_revs: late joiner sees bumped shared chunk rev and surface floor")

# 5. Silent entity destroy (`e.destroy()` without raise_destroy event) is NEVER answered `same`.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
W80.count_interval = 1
_perf80("shared_revs on")
_perf80("rev_extra_events on")

_hello80("rev80-silent", CLIENT_PORT)
_drain80(10)

# Spawn two wooden chests in chunk (2, 2) = [64..96) and get initial snapshot (rv0, n0).
chest_s1 = spawn("wooden-chest", 76.5, 76.5, force="player")
chest_s2 = spawn("wooden-chest", 82.5, 76.5, force="player")
u_s1, u_s2 = int(chest_s1.unit_number), int(chest_s2.unit_number)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
msgs_s0 = _drain80(12, port=CLIENT_PORT)
ch_s0 = [m for m in msgs_s0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(bool(ch_s0) and "tiles" in ch_s0[-1], f"silent destroy: got initial chunk: {ch_s0}")
rs_s0, rv_s0, n_s0 = int(ch_s0[-1]["rs"]), int(ch_s0[-1]["rv"]), int(ch_s0[-1]["n"])

# (A) Unsubscribe, silently destroy chest_s1 (NO event -> rv stays rv_s0, entity count drops to n_s0 - 1),
# then resubscribe with sub.h=[rs_s0, 2, 2, rv_s0, n_s0] -> MUST get FULL chunk (NOT `same`)!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
chest_s1.destroy()
check(int(W80.rev(rs_s0, "2,2")) == rv_s0, "silent destroy (A): rev unchanged without event")
send({"t": "sub", "c": [[2, 2]], "h": [[rs_s0, 2, 2, rv_s0, n_s0]]}, port=CLIENT_PORT)
msgs_s1 = _drain80(12, port=CLIENT_PORT)
ch_s1 = [m for m in msgs_s1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
ents_s1 = [e[0] for m in msgs_s1 if m.get("t") == "ents" and m.get("cx") == 2 and m.get("cy") == 2 for e in m.get("e", [])]
check(bool(ch_s1) and "same" not in ch_s1[-1] and "tiles" in ch_s1[-1] and int(ch_s1[-1]["n"]) == n_s0 - 1,
      f"silent destroy (A): resubscribe with stale n is NEVER answered `same` (caught by h.n ~= job.count): {ch_s1}")
check(u_s1 not in ents_s1 and u_s2 in ents_s1,
      f"silent destroy (A): fresh chunk omits destroyed entity {u_s1} and keeps {u_s2}: {ents_s1}")

# (B) While still subscribed, silently destroy chest_s2 -> count_check catches it (within max 32t backoff), bumps rev, re-sends chunk!
rv_before_cc = int(W80.rev(rs_s0, "2,2"))
chest_s2.destroy()
msgs_s2 = _drain80(48, port=CLIENT_PORT)
ch_s2 = [m for m in msgs_s2 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
ents_s2 = [e[0] for m in msgs_s2 if m.get("t") == "ents" and m.get("cx") == 2 and m.get("cy") == 2 for e in m.get("e", [])]
check(int(W80.rev(rs_s0, "2,2")) > rv_before_cc and bool(ch_s2) and "tiles" in ch_s2[-1] and u_s2 not in ents_s2,
      f"silent destroy (B): count_check catches silent destroy, bumps rev, and re-sends chunk: {ch_s2}")

# 6. End-to-end sub.h verification after on_surface_cleared / on_surface_deleted / on_surface_imported:
#    a client holding rv=0 AND a client holding rv=5 before surface invalidation NEVER gets `same`.
for ev_name_80 in ("on_surface_cleared", "on_surface_deleted", "on_surface_imported"):
    for sr_80 in ("off", "on"):
        fresh_world()
        F.multiplayer = True
        W80 = g.package.loaded["scripts.world"]
        lua.execute('settings.global["f3d-rev-ticks"].value = false')
        _perf80(f"shared_revs {sr_80}")
        _perf80("rev_extra_events on")
        _hello80(f"rev80-sf-{ev_name_80}-{sr_80}-1", CLIENT_PORT)
        _hello80(f"rev80-sf-{ev_name_80}-{sr_80}-2", PORT_80_B)
        _drain80(10)
        for _ in range(5):
            F["raise"]("script_raised_built", lua.table_from({"entity": spawn("wooden-chest", 80.5, 80.5, force="player")}))
        send({"t": "sub", "c": [[1, 1], [2, 2]]}, port=PORT_80_B)
        m_sf0 = _drain80(15, port=PORT_80_B)
        c11_0 = [m for m in m_sf0 if m.get("t") == "chunk" and m.get("cx") == 1 and m.get("cy") == 1][-1]
        c22_0 = [m for m in m_sf0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
        check(int(c11_0["rv"]) == 0 and int(c22_0["rv"]) == 5,
              f"{ev_name_80} (shared_revs={sr_80}): baseline chunks have rv=0 and rv=5 ({c11_0['rv']}, {c22_0['rv']})")
        send({"t": "sub", "c": []}, port=PORT_80_B)
        _drain80(3, port=PORT_80_B)
        F["raise"](ev_name_80, lua.table_from({"surface_index": 1, "original_name": "nauvis"}))
        send({"t": "sub", "c": [[1, 1], [2, 2]], "h": [
            [1, 1, 1, int(c11_0["rv"]), int(c11_0["n"])],
            [1, 2, 2, int(c22_0["rv"]), int(c22_0["n"])],
        ]}, port=PORT_80_B)
        m_sf1 = _drain80(15, port=PORT_80_B)
        c11_1 = [m for m in m_sf1 if m.get("t") == "chunk" and m.get("cx") == 1 and m.get("cy") == 1][-1]
        c22_1 = [m for m in m_sf1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
        check("same" not in c11_1 and "tiles" in c11_1 and int(c11_1["rv"]) > int(c11_0["rv"])
              and "same" not in c22_1 and "tiles" in c22_1 and int(c22_1["rv"]) > int(c22_0["rv"]),
              f"{ev_name_80} (shared_revs={sr_80}): sub.h with rv=0 and rv=5 never gets same ({c11_1}, {c22_1})")

# 7. Boundary cases: huge on_area_cloned (>4096 chunks) floor fallback, swapped negative coords,
#    empty/malformed on_brush_cloned, and cross-surface script_raised_teleported.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")
_perf80("circuit_ev_034 off")
_hello80("rev80-edge", CLIENT_PORT)
_drain80(10)
surf1_e = g.game.surfaces[1]

r_huge0 = int(W80.rev(1, "50,50"))
F["raise"]("on_area_cloned", lua.table_from({
    "source_surface": surf1_e, "destination_surface": surf1_e,
    "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 10, "y": 10}},
    "destination_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 3000, "y": 3000}},
}, recursive=True))
r_huge1 = int(W80.rev(1, "50,50"))
check(r_huge1 > r_huge0, f"on_area_cloned >4096 chunks falls back to surface floor ({r_huge0}->{r_huge1})")

r_neg0 = int(W80.rev(1, "-3,-3"))
F["raise"]("on_area_cloned", lua.table_from({
    "source_surface": surf1_e, "destination_surface": surf1_e,
    "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 1, "y": 1}},
    "destination_area": {"left_top": {"x": -70, "y": -70}, "right_bottom": {"x": -90, "y": -90}},
}, recursive=True))
r_neg1 = int(W80.rev(1, "-3,-3"))
check(r_neg1 == r_neg0 + 1, f"on_area_cloned handles swapped negative coords ({r_neg0}->{r_neg1})")

# Empty and malformed on_brush_cloned inputs must not raise Lua errors.
F["raise"]("on_brush_cloned", lua.table_from({
    "source_surface": surf1_e, "destination_surface": surf1_e,
    "source_positions": [], "source_offset": {"x": 0, "y": 0}, "destination_offset": {"x": 0, "y": 0},
}, recursive=True))
F["raise"]("on_brush_cloned", lua.table_from({
    "source_surface": surf1_e, "destination_surface": surf1_e,
    "source_positions": ["bad", {}, {"x": "nan", "y": 1}],
}, recursive=True))
check(True, "on_brush_cloned tolerates empty and malformed source_positions without Lua error")

# Cross-surface script_raised_teleported with circuit_ev_034=off bumps both old and new surfaces.
surf2_e = lua.eval("game.planets.vulcanus.create_surface()")
s2_idx_e = int(surf2_e.index)
tp_s2_e = surf2_e.create_entity(lua.table_from({
    "name": "wooden-chest", "position": {"x": 48.5, "y": 48.5}, "force": "player",
}, recursive=True))
r_xs_old0, r_xs_new0 = int(W80.rev(1, "-2,-2")), int(W80.rev(s2_idx_e, "1,1"))
F["raise"]("script_raised_teleported", lua.table_from({
    "entity": tp_s2_e, "old_surface_index": 1, "old_position": {"x": -48.5, "y": -48.5},
}, recursive=True))
r_xs_old1, r_xs_new1 = int(W80.rev(1, "-2,-2")), int(W80.rev(s2_idx_e, "1,1"))
check(r_xs_old1 == r_xs_old0 + 1 and r_xs_new1 == r_xs_new0 + 1,
      f"script_raised_teleported cross-surface bumps both old ({r_xs_old0}->{r_xs_old1}) and new ({r_xs_new0}->{r_xs_new1})")

# Restore switch defaults cleanly.
_perf80("shared_revs default")
_perf80("rev_extra_events default")
_perf80("cliff_destroy default")
_perf80("circuit_ev_034 default")
check(g.package.loaded["scripts.perf"].on("rev_extra_events") is False, "rev_extra_events: default restored to false")

# 8. Fix 3: Silent decorative edits by other mods (create_decoratives / destroy_decoratives / amount change)
#    are caught by deterministic decorative signature on `same` & `kept` when rev_extra_events=on & dc=1,
#    and pay zero find_decoratives_filtered cost when rev_extra_events=off.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")

send({"t": "hello", "v": 1, "sid": "rev80-dec", "w": 0, "b": 1, "lv": 1, "dc": 1}, port=CLIENT_PORT)
_drain80(12)

# Subscribe to chunk (2, 2) = [64..96) with 0 decoratives initially -> chunk + dec sent, dec_sig recorded as (0, 0).
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
m_d0 = _drain80(12, port=CLIENT_PORT)
ch_d0 = [m for m in m_d0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
dec_d0 = [m for m in m_d0 if m.get("t") == "dec" and m.get("cx") == 2 and m.get("cy") == 2]
check("tiles" in ch_d0 and bool(dec_d0), f"silent dec: initial chunk + dec arrived (dec count={len(dec_d0)})")
rs_d0, rv_d0, n_d0 = int(ch_d0["rs"]), int(ch_d0["rv"]), int(ch_d0["n"])

# (a) Unsubscribe, silently add a decorative (no event!), resubscribe with sub.h -> NEVER `same`!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
lua.execute('F.add_decorative(game.surfaces[1], "green-carpet-grass", 70, 70, 2)')
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_d0, n_d0]]}, port=CLIENT_PORT)
check(lua.eval('storage.f3d.have["2,2"] ~= nil and storage.f3d.have["2,2"].dn == 0'),
      "silent dec: take_have stores decorative signature (dn, dh) inside storage.f3d.have[k]")
m_d1 = _drain80(12, port=CLIENT_PORT)
ch_d1_all = [m for m in m_d1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(len(ch_d1_all) == 1, f"silent dec (create): sends exactly 1 chunk snapshot, not duplicate (got {len(ch_d1_all)})")
ch_d1 = ch_d1_all[-1]
dec_d1 = [m for m in m_d1 if m.get("t") == "dec" and m.get("cx") == 2 and m.get("cy") == 2]
check("same" not in ch_d1 and "tiles" in ch_d1 and int(ch_d1["rv"]) > rv_d0 and bool(dec_d1) and len(dec_d1[-1]["l"]) == 4,
      f"silent dec (create): never answered `same`, rev bumped and updated dec sent: ch={ch_d1}, dec={dec_d1[-1:]}")
rv_d1, n_d1 = int(ch_d1["rv"]), int(ch_d1["n"])

# (b) Unsubscribe, no decorative change -> resubscribe with matching sub.h DOES answer `same`!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_d1, n_d1]]}, port=CLIENT_PORT)
m_d_same = _drain80(10, port=CLIENT_PORT)
ch_d_same = [m for m in m_d_same if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
check(int(ch_d_same.get("same", -1)) == rv_d1,
      f"silent dec (unchanged): matching decorative signature still answers `same`: {ch_d_same}")

# (c) Unsubscribe, silently change decorative amount (same count=1, different hash!) -> NEVER `same`!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
lua.execute('game.surfaces[1].decoratives[1].amount = 5')
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_d1, n_d1]]}, port=CLIENT_PORT)
m_d2 = _drain80(12, port=CLIENT_PORT)
ch_d2_all = [m for m in m_d2 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(len(ch_d2_all) == 1, f"silent dec (amount changed): sends exactly 1 chunk snapshot, not duplicate (got {len(ch_d2_all)})")
ch_d2 = ch_d2_all[-1]
check("same" not in ch_d2 and "tiles" in ch_d2 and int(ch_d2["rv"]) > rv_d1,
      f"silent dec (same count, amount changed): hash mismatch prevents stale `same`: {ch_d2}")
rv_d2, n_d2 = int(ch_d2["rv"]), int(ch_d2["n"])

# (d) Unsubscribe, silently destroy decorative -> NEVER `same`, updated empty `dec` sent!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
lua.execute('game.surfaces[1].decoratives = {}')
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_d2, n_d2]]}, port=CLIENT_PORT)
m_d3 = _drain80(12, port=CLIENT_PORT)
ch_d3_all = [m for m in m_d3 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(len(ch_d3_all) == 1, f"silent dec (destroy): sends exactly 1 chunk snapshot, not duplicate (got {len(ch_d3_all)})")
ch_d3 = ch_d3_all[-1]
dec_d3 = [m for m in m_d3 if m.get("t") == "dec" and m.get("cx") == 2 and m.get("cy") == 2]
check("same" not in ch_d3 and "tiles" in ch_d3 and int(ch_d3["rv"]) > rv_d2 and bool(dec_d3) and len(dec_d3[-1]["l"]) == 0,
      f"silent dec (destroy): never answered `same`, empty dec sent: ch={ch_d3}, dec={dec_d3[-1:]}")
rv_d3 = int(ch_d3["rv"])

# (e) kept_step suppresses `kept` and bumps rev when decoratives change silently before kept_step runs.
send({"t": "sub", "c": []}, port=CLIENT_PORT)  # queues (2,2) into s.kept
lua.execute('F.add_decorative(game.surfaces[1], "brown-asterisk", 72, 72, 1)')
m_kept = _drain80(5, port=CLIENT_PORT)
kept_msgs = [m for m in m_kept if m.get("t") == "kept"]
check(not kept_msgs and int(W80.rev(rs_d0, "2,2")) > rv_d3,
      f"silent dec (kept_step): suppresses stale kept and bumps rev ({W80.rev(rs_d0,'2,2')} vs {rv_d3}): {kept_msgs}")

# (f) When rev_extra_events=off, `same` pays zero find_decoratives_filtered calls.
_perf80("rev_extra_events off")
rv_off_d = int(W80.rev(rs_d0, "2,2"))
lua.execute("""
  local surf = game.surfaces[1]
  _f80_orig_dec = rawget(surf, "find_decoratives_filtered")
  _f80_dec_calls = 0
  rawset(surf, "find_decoratives_filtered", function(f)
    _f80_dec_calls = _f80_dec_calls + 1
    return _f80_orig_dec(f)
  end)
""")
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_off_d, n_d2]]}, port=CLIENT_PORT)
m_off_same = _drain80(10, port=CLIENT_PORT)
dec_calls_off = int(lua.eval("_f80_dec_calls"))
lua.execute('rawset(game.surfaces[1], "find_decoratives_filtered", _f80_orig_dec)')
ch_off_same = [m for m in m_off_same if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
check(int(ch_off_same.get("same", -1)) == rv_off_d and dec_calls_off == 0,
      f"silent dec (rev_extra_events=off): zero find_decoratives_filtered calls on `same` (calls={dec_calls_off})")

# (g) Defensive pcall guard: if find_decoratives_filtered throws, snapshot_step does not error.
_perf80("rev_extra_events on")
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(3, port=CLIENT_PORT)
lua.execute("""
  local surf = game.surfaces[1]
  _f80_orig_dec2 = rawget(surf, "find_decoratives_filtered")
  rawset(surf, "find_decoratives_filtered", function() error("boom") end)
""")
send({"t": "sub", "c": [[2, 2]], "h": [[rs_d0, 2, 2, rv_off_d, n_d2]]}, port=CLIENT_PORT)
_drain80(8, port=CLIENT_PORT)
lua.execute('rawset(game.surfaces[1], "find_decoratives_filtered", _f80_orig_dec2)')
check(True, "silent dec: pcall cleanly guards absent/throwing find_decoratives_filtered")

# (h) Review Fix 1: 2-client silent decorative destroy + Client 2 fresh load MUST bump rev inside
#     send_decoratives (never poisoning dec_sig with matching rv) so Client 1 resubscribing with
#     stale sub.h gets a full chunk (not stale `same`)! Also verify after entity rotation + `kept`.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")
send({"t": "hello", "v": 1, "sid": "rev80-2c-1", "w": 0, "b": 1, "lv": 1, "dc": 1}, port=CLIENT_PORT)
send({"t": "hello", "v": 1, "sid": "rev80-2c-2", "w": 0, "b": 1, "lv": 1, "dc": 1}, port=PORT_80_B)
_drain80(12)

lua.execute('F.add_decorative(game.surfaces[1], "green-carpet-grass", 70, 70, 2)')
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
m_2c0 = _drain80(12, port=CLIENT_PORT)
ch_2c0 = [m for m in m_2c0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
rs_2c0, rv_2c0, n_2c0 = int(ch_2c0["rs"]), int(ch_2c0["rv"]), int(ch_2c0["n"])
check(bool(lua.eval(f'storage.f3d_dec_sig[1]["2,2"].dn == 1 and storage.f3d_dec_sig[1]["2,2"].rv == {rv_2c0}')),
      f"2-client silent dec: dec_sig stores dn=1 and rv={rv_2c0}")

# Client 1 unsubscribes, mod silently destroys grass, Client 2 loads (2,2) fresh!
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(4, port=CLIENT_PORT)
lua.execute('game.surfaces[1].decoratives = {}')
send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
_drain80(12, port=PORT_80_B)
rv_after_c2 = int(W80.rev(rs_2c0, "2,2"))
check(rv_after_c2 > rv_2c0
      and bool(lua.eval(f'storage.f3d_dec_sig[1]["2,2"].dn == 0 and storage.f3d_dec_sig[1]["2,2"].rv == {rv_after_c2}')),
      f"2-client silent dec: Client 2 send_decoratives bumped rev ({rv_2c0}->{rv_after_c2}) instead of poisoning dec_sig")

# Client 1 resubscribes with stale sub.h (rv_2c0) -> MUST get 1 full chunk + empty dec, NOT stale `same`!
send({"t": "sub", "c": [[2, 2]], "h": [[rs_2c0, 2, 2, rv_2c0, n_2c0]]}, port=CLIENT_PORT)
m_2c1 = _drain80(12, port=CLIENT_PORT)
ch_2c1_all = [m for m in m_2c1 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
dec_2c1 = [m for m in m_2c1 if m.get("t") == "dec" and m.get("cx") == 2 and m.get("cy") == 2]
check(len(ch_2c1_all) == 1 and "same" not in ch_2c1_all[0] and "tiles" in ch_2c1_all[0]
      and bool(dec_2c1) and len(dec_2c1[-1]["l"]) == 0,
      f"2-client silent dec: Client 1 resubscribe after Client 2 fresh load gets full chunk, not stale same: {ch_2c1_all}")

# Also test after entity rotation + `kept` advances Client 1's rv without touching decoratives:
send({"t": "sub", "c": []}, port=PORT_80_B)
_drain80(4, port=PORT_80_B)
lua.execute('F.add_decorative(game.surfaces[1], "green-carpet-grass", 71, 71, 3)')
rot_b = spawn("transport-belt", 74.5, 74.5, force="player")
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(4, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
_drain80(12, port=CLIENT_PORT)
# If send_decoratives bumped rev for the silently added grass above, re-subscribe once so Client 1's
# snapshot rev matches dec_sig.rv before the synced rotation below.
send({"t": "sub", "c": []}, port=CLIENT_PORT)
_drain80(4, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
_drain80(12, port=CLIENT_PORT)
# Rotate entity -> bumps rev without changing decoratives; Client 1 drops chunk and receives `kept`.
rot_b.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": rot_b, "previous_direction": 0}))
rv_rot = int(W80.rev(rs_2c0, "2,2"))
send({"t": "sub", "c": []}, port=CLIENT_PORT)
m_krot = _drain80(6, port=CLIENT_PORT)
kept_rot = [m for m in m_krot if m.get("t") == "kept"]
check(bool(kept_rot) and bool(lua.eval(f'storage.f3d_dec_sig[1]["2,2"].rv == {rv_rot}')),
      f"2-client rotation+kept: kept_step advanced dec_sig.rv to {rv_rot}")
n_rot = int(kept_rot[-1]["l"][3])
# Now silently destroy grass, Client 2 loads (2,2) fresh, Client 1 resubscribes with kept rv_rot -> MUST get full chunk!
lua.execute('game.surfaces[1].decoratives = {}')
send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
_drain80(12, port=PORT_80_B)
send({"t": "sub", "c": [[2, 2]], "h": [[rs_2c0, 2, 2, rv_rot, n_rot]]}, port=CLIENT_PORT)
m_2c2 = _drain80(12, port=CLIENT_PORT)
ch_2c2_all = [m for m in m_2c2 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
check(len(ch_2c2_all) == 1 and "same" not in ch_2c2_all[0] and "tiles" in ch_2c2_all[0],
      f"2-client rotation+kept+silent dec destroy: Client 1 gets full chunk, not stale same: {ch_2c2_all}")

# 9. Fix 4: on_blueprint_settings_pasted (with circuit_ev_034=off & hand_geom_034=off) AND
#    watch_wires / watch_wire_strip wire deltas bump world.revs when rev_extra_events=on.
# (hand_geom_034 off takes the early return with both gates off; "default" takes the `not c_on` one.)
for extra_on, hand in ((False, "off"), (True, "off"), (False, "default"), (True, "default")):
    tag = f"{'on' if extra_on else 'off'}, hand_geom_034={hand}"
    W80 = _setup_80(extra_on)
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": f"hand_geom_034 {hand}"}))
    bp_ent = spawn("assembling-machine-1", 48.5, 48.5, force="player")  # chunk (1, 1)
    r_bp0 = int(W80.rev(1, "1,1"))
    F["raise"]("on_blueprint_settings_pasted", lua.table_from({"entity": bp_ent, "previous_direction": 0}))
    r_bp1 = int(W80.rev(1, "1,1"))
    check((r_bp1 == r_bp0 + 1) if extra_on else (r_bp1 == r_bp0),
          f"rev_extra ({tag}): on_blueprint_settings_pasted (circuit_ev_034=off) rev {r_bp0}->{r_bp1}")
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "hand_geom_034 default"}))

# watch_wires (wire_strips=off) & watch_wire_strip (wire_strips=on), including extra client with shared_revs=on.
for wire_strips_mode in ("off", "on"):
    for extra_on in (False, True):
        tag = f"strips={wire_strips_mode},extra={'on' if extra_on else 'off'}"
        fresh_world()
        F.multiplayer = True
        W80 = g.package.loaded["scripts.world"]
        lua.execute('settings.global["f3d-rev-ticks"].value = false')
        _perf80("shared_revs on")
        _perf80("mp_rate_floor off")
        _perf80(f"wire_strips {wire_strips_mode}")
        _perf80("rev_extra_events on" if extra_on else "rev_extra_events off")
        _hello80("rev80-w1", CLIENT_PORT)
        _hello80("rev80-w2", PORT_80_B)
        _drain80(12)
        # Client 1 focuses near (0,0); extra client focuses near chunk (2,2) where the poles sit!
        pole_a = spawn("small-electric-pole", 76.5, 76.5, force="player")
        pole_b = spawn("small-electric-pole", 80.5, 76.5, force="player")
        send({"t": "focus", "x": fixed(0.0), "y": fixed(0.0), "r": 16}, port=CLIENT_PORT)
        send({"t": "focus", "x": fixed(78.5), "y": fixed(76.5), "r": 24}, port=PORT_80_B)
        send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
        _drain80(260)  # let wire_sigs seed across all 8 strips
        send({"t": "hello", "v": 1, "sid": "rev80-w1", "w": 1}, port=CLIENT_PORT)
        send({"t": "hello", "v": 1, "sid": "rev80-w2", "w": 1}, port=PORT_80_B)
        rv_w0 = int(W80.rev(1, "2,2"))
        # Add a wire between pole_a and pole_b silently (no event).
        pole_a.get_wire_connector(g.defines.wire_connector_id.circuit_red, True).connect_to(
            pole_b.get_wire_connector(g.defines.wire_connector_id.circuit_red, True)
        )
        _drain80(260)
        rv_w1 = int(W80.rev(1, "2,2"))
        check((rv_w1 > rv_w0) if extra_on else (rv_w1 == rv_w0),
              f"watch_wires ({tag}): silent wire delta rev {rv_w0}->{rv_w1}")

# Review Fix 4: 2 overlapping clients watching the SAME chunk on the SAME tick bump rev by
# EXACTLY +1 (not +2 / +4) on silent wire delta in both watch_wires and watch_wire_strip.
for wire_strips_mode in ("off", "on"):
    fresh_world()
    F.multiplayer = True
    W80 = g.package.loaded["scripts.world"]
    lua.execute('settings.global["f3d-rev-ticks"].value = false')
    _perf80("shared_revs on")
    _perf80("mp_rate_floor off")
    _perf80("mp_phase off")
    _perf80(f"wire_strips {wire_strips_mode}")
    _perf80("rev_extra_events on")
    _hello80("rev80-wd1", CLIENT_PORT)
    _hello80("rev80-wd2", PORT_80_B)
    _drain80(12)
    pole_a = spawn("small-electric-pole", 76.5, 76.5, force="player")
    pole_b = spawn("small-electric-pole", 80.5, 76.5, force="player")
    send({"t": "focus", "x": fixed(78.5), "y": fixed(76.5), "r": 24}, port=CLIENT_PORT)
    send({"t": "focus", "x": fixed(78.5), "y": fixed(76.5), "r": 24}, port=PORT_80_B)
    send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
    send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
    _drain80(260)
    send({"t": "hello", "v": 1, "sid": "rev80-wd1", "w": 1}, port=CLIENT_PORT)
    send({"t": "hello", "v": 1, "sid": "rev80-wd2", "w": 1}, port=PORT_80_B)
    rv_wd0 = int(W80.rev(1, "2,2"))
    pole_a.get_wire_connector(g.defines.wire_connector_id.circuit_red, True).connect_to(
        pole_b.get_wire_connector(g.defines.wire_connector_id.circuit_red, True)
    )
    _drain80(260)
    rv_wd1 = int(W80.rev(1, "2,2"))
    check(rv_wd1 == rv_wd0 + 1,
          f"watch_wires dedup (strips={wire_strips_mode}): 2 overlapping clients bump rev by +1 ({rv_wd0}->{rv_wd1})")

# 10. Revision safety (kept / same): with rev_extra_events=on, a rev-only event (no delta sent to client)
#     while subscribed MUST NEVER let a stale client snapshot be recertified via `kept` when the client
#     leaves before rotating refresh, and returning with the old (or kept) snapshot MUST receive a full chunk.
def _test_no_kept_after_rev_only(label, setup_fn, mutate_fn):
    fresh_world()
    F.multiplayer = True
    W80 = g.package.loaded["scripts.world"]
    lua.execute('settings.global["f3d-rev-ticks"].value = false')
    _perf80("shared_revs on")
    _perf80("rev_extra_events on")
    _perf80("cliff_destroy off")
    _perf80("circuit_ev_034 off")
    _hello80(f"rev80-rk-{label}", CLIENT_PORT)
    _drain80(10)
    extra = setup_fn()
    send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
    m0 = _drain80(12, port=CLIENT_PORT)
    ch0 = [m for m in m0 if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
    check("tiles" in ch0, f"kept safety ({label}): got initial chunk")
    rs0, rv0, n0 = int(ch0["rs"]), int(ch0["rv"]), int(ch0["n"])
    # Mutate world via rev_extra_events hook WITHOUT sending add/upd/del/tiles delta.
    mutate_fn(extra)
    rv1 = int(W80.rev(rs0, "2,2"))
    check(rv1 > rv0, f"kept safety ({label}): event bumped rev ({rv0}->{rv1})")
    # Leave before rotating refresh (next_refresh runs every REFRESH_INTERVAL ticks).
    send({"t": "sub", "c": []}, port=CLIENT_PORT)
    m_drop = _drain80(6, port=CLIENT_PORT)
    kept_msgs = [m for m in m_drop if m.get("t") == "kept"]
    check(not kept_msgs,
          f"kept safety ({label}): rev-only bump MUST NOT emit kept for stale client snapshot: {kept_msgs}")
    # Return offering either the original (rv0, n0) OR any poisoned kept tuple -> MUST get full chunk, never `same`.
    offer_rv, offer_n = (int(kept_msgs[-1]["l"][2]), int(kept_msgs[-1]["l"][3])) if kept_msgs else (rv0, n0)
    send({"t": "sub", "c": [[2, 2]], "h": [[rs0, 2, 2, offer_rv, offer_n]]}, port=CLIENT_PORT)
    m_ret = _drain80(12, port=CLIENT_PORT)
    ch_ret = [m for m in m_ret if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
    check(bool(ch_ret) and "same" not in ch_ret[-1] and "tiles" in ch_ret[-1] and int(ch_ret[-1]["rv"]) >= rv1,
          f"kept safety ({label}): returning after rev-only bump gets full chunk, never same: {ch_ret}")


# (a) Static entity creation via on_biter_base_built
_test_no_kept_after_rev_only(
    "biter_base_built",
    # nests_seen off: with it on, its handler sends the nest's `add`, so the bump is no longer rev-only and `kept` is right.
    lambda: _perf80("nests_seen off"),
    lambda _: F["raise"]("on_biter_base_built", lua.table_from({"entity": spawn("wooden-chest", 76.5, 76.5, force="enemy")})),
)
# (b) Static entity creation via on_trigger_created_entity
_test_no_kept_after_rev_only(
    "trigger_created",
    lambda: None,
    lambda _: F["raise"]("on_trigger_created_entity", lua.table_from({"entity": spawn("wooden-chest", 78.5, 76.5, force="player")})),
)
# (c) Tile-only on_area_cloned (entity count unchanged!)
def _tile_only_area_clone(_):
    lua.execute("""
      local surf = game.surfaces[1]
      surf.set_tiles({{ name = "stone-path", position = { x = 70, y = 70 } }}, true, false, false, false)
    """)
    F["raise"]("on_area_cloned", lua.table_from({
        "source_surface": g.game.surfaces[1],
        "destination_surface": g.game.surfaces[1],
        "source_area": {"left_top": {"x": 0, "y": 0}, "right_bottom": {"x": 4, "y": 4}},
        "destination_area": {"left_top": {"x": 68, "y": 68}, "right_bottom": {"x": 76, "y": 76}},
    }, recursive=True))

_test_no_kept_after_rev_only("area_cloned_tiles", lambda: None, _tile_only_area_clone)

# (d) on_brush_cloned (entity count unchanged!)
_test_no_kept_after_rev_only(
    "brush_cloned",
    lambda: None,
    lambda _: F["raise"]("on_brush_cloned", lua.table_from({
        "source_surface": g.game.surfaces[1],
        "destination_surface": g.game.surfaces[1],
        "source_positions": [{"x": 10, "y": 10}],
        "source_offset": {"x": 0, "y": 0},
        "destination_offset": {"x": 66, "y": 66},
    }, recursive=True)),
)

# (e) on_pre_robot_exploded_cliff with cliff_destroy=off
_test_no_kept_after_rev_only(
    "cliff_no_destroy",
    lambda: spawn("cliff", 76.5, 76.5, force="neutral"),
    lambda cliff: F["raise"]("on_pre_robot_exploded_cliff", lua.table_from({"cliff": cliff})),
)

# (f) on_blueprint_settings_pasted with circuit_ev_034=off
_test_no_kept_after_rev_only(
    "bp_paste_no_cev",
    lambda: spawn("assembling-machine-1", 76.5, 76.5, force="player"),
    lambda asm: F["raise"]("on_blueprint_settings_pasted", lua.table_from({"entity": asm, "previous_direction": 0})),
)

# (g) script_raised_teleported with circuit_ev_034=off
_test_no_kept_after_rev_only(
    "teleport_no_cev",
    lambda: spawn("wooden-chest", 76.5, 76.5, force="player"),
    lambda ch: F["raise"]("script_raised_teleported", lua.table_from({
        "entity": ch, "old_surface_index": 1, "old_position": {"x": 80.5, "y": 80.5},
    }, recursive=True)),
)

# (h) on_surface_imported
_test_no_kept_after_rev_only(
    "surface_imported",
    lambda: None,
    lambda _: F["raise"]("on_surface_imported", lua.table_from({"surface_index": 1, "original_name": "nauvis"})),
)

# (i) Mixed sequence: tile-only on_area_cloned followed by synced on_player_rotated_entity before leaving
#     MUST still suppress `kept` (because the chunk has an unsynced tile change).
def _area_clone_then_rotate(belt):
    _tile_only_area_clone(None)
    belt.direction = 4
    F["raise"]("on_player_rotated_entity", lua.table_from({"entity": belt, "previous_direction": 0}))

_test_no_kept_after_rev_only(
    "area_clone_then_rotate",
    lambda: spawn("transport-belt", 76.5, 76.5, force="player"),
    _area_clone_then_rotate,
)

# (j) Sanity check: a normal synced event (on_player_rotated_entity alone) STILL emits `kept`.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")
_hello80("rev80-rk-synced", CLIENT_PORT)
_drain80(10)
sync_belt = spawn("transport-belt", 76.5, 76.5, force="player")
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
_drain80(12, port=CLIENT_PORT)
sync_belt.direction = 4
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": sync_belt, "previous_direction": 0}))
send({"t": "sub", "c": []}, port=CLIENT_PORT)
m_sync_drop = _drain80(6, port=CLIENT_PORT)
check(bool([m for m in m_sync_drop if m.get("t") == "kept"]),
      f"kept safety (synced_rotate): normal synced event still emits kept: {m_sync_drop}")

# (k) 2-client kept safety: with shared_revs=on & rev_extra_events=on, tile-only on_area_cloned
#     clears s.sent for BOTH clients so neither receives a bogus `kept` on drop.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("shared_revs on")
_perf80("rev_extra_events on")
_hello80("rev80-rk-mc1", CLIENT_PORT)
_hello80("rev80-rk-mc2", PORT_80_B)
_drain80(12)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
m_mc0 = _drain80(12)
ch_mc1 = [m for p, m in m_mc0 if p == CLIENT_PORT and m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
ch_mc2 = [m for p, m in m_mc0 if p == PORT_80_B and m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2][-1]
_tile_only_area_clone(None)
send({"t": "sub", "c": []}, port=CLIENT_PORT)
send({"t": "sub", "c": []}, port=PORT_80_B)
m_mc_drop = _drain80(8)
kept_mc = [(p, m) for p, m in m_mc_drop if m.get("t") == "kept"]
check(not kept_mc, f"kept safety (2-client area_cloned_tiles): neither client receives bogus kept: {kept_mc}")
send({"t": "sub", "c": [[2, 2]], "h": [[int(ch_mc1["rs"]), 2, 2, int(ch_mc1["rv"]), int(ch_mc1["n"])]]}, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]], "h": [[int(ch_mc2["rs"]), 2, 2, int(ch_mc2["rv"]), int(ch_mc2["n"])]]}, port=PORT_80_B)
m_mc_ret = _drain80(12)
for cp in (CLIENT_PORT, PORT_80_B):
    c_ret = [m for p, m in m_mc_ret if p == cp and m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2]
    check(bool(c_ret) and "same" not in c_ret[-1] and "tiles" in c_ret[-1],
          f"kept safety (2-client area_cloned_tiles): port {cp} gets full chunk on return: {c_ret}")

# (l) Stationary subscriber timely invalidation (without waiting for rotating f3d-rev-ticks refresh):
#     - on_trigger_created_entity while rev_extra_events=on queues & resends chunk (2,2) within <=15 ticks
#     - tile-only on_area_cloned while rev_extra_events=on queues & resends chunk (2,2) within <=15 ticks
#     - rev_extra_events=off does NOT queue/resend on those events.
for trig_on in (False, True):
    tag = "on" if trig_on else "off"
    fresh_world()
    F.multiplayer = True
    W80 = g.package.loaded["scripts.world"]
    lua.execute('settings.global["f3d-rev-ticks"].value = false')
    _perf80("rev_extra_events on" if trig_on else "rev_extra_events off")
    _hello80(f"rev80-stat-trig-{tag}", CLIENT_PORT)
    _drain80(10, port=CLIENT_PORT)
    send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
    _drain80(12, port=CLIENT_PORT)
    check(not g.storage["f3d"]["queued"]["2,2"], f"stationary ({tag}): setup chunk (2,2) not queued before trigger")
    stat_chest = spawn("wooden-chest", 80.5, 80.5, force="player")
    F["raise"]("on_trigger_created_entity", lua.table_from({"entity": stat_chest}))
    if trig_on:
        check(bool(g.storage["f3d"]["queued"]["2,2"]), "stationary (on): on_trigger_created_entity queues active chunk (2,2) immediately")
        m_trig = _drain80(15, port=CLIENT_PORT)
        ch_trig = [m for m in m_trig if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2 and "same" not in m]
        check(bool(ch_trig), f"stationary (on): on_trigger_created_entity re-sends active chunk (2,2) within 15 ticks: {m_trig}")
    else:
        check(not g.storage["f3d"]["queued"]["2,2"], "stationary (off): on_trigger_created_entity does not immediately queue chunk (2,2)")
        _drain80(15, port=CLIENT_PORT)

    # Now tile-only on_area_cloned on the same stationary subscriber:
    _drain80(6, port=CLIENT_PORT)
    check(not g.storage["f3d"]["queued"]["2,2"], f"stationary ({tag}): setup chunk (2,2) not queued before area clone")
    _tile_only_area_clone(None)
    if trig_on:
        check(bool(g.storage["f3d"]["queued"]["2,2"]), "stationary (on): tile-only on_area_cloned queues active chunk (2,2) immediately")
        m_area = _drain80(15, port=CLIENT_PORT)
        ch_area = [m for m in m_area if m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2 and "same" not in m]
        check(bool(ch_area), f"stationary (on): tile-only on_area_cloned re-sends active chunk (2,2) within 15 ticks: {m_area}")
    else:
        check(not g.storage["f3d"]["queued"]["2,2"], "stationary (off): tile-only on_area_cloned does not immediately queue chunk (2,2)")
        _drain80(15, port=CLIENT_PORT)

# (m) 2-client (f3d_extra) stationary subscriber invalidation via real `enqueue` (clears count_bo)
#     and marks in-flight `st.snap.touched = true` when event hits chunk currently being snapshotted.
fresh_world()
F.multiplayer = True
W80 = g.package.loaded["scripts.world"]
lua.execute('settings.global["f3d-rev-ticks"].value = false')
_perf80("rev_extra_events on")
_hello80("rev80-2c-a", CLIENT_PORT)
_hello80("rev80-2c-b", PORT_80_B)
_drain80(12)
send({"t": "sub", "c": [[2, 2]]}, port=CLIENT_PORT)
send({"t": "sub", "c": [[2, 2]]}, port=PORT_80_B)
_drain80(12)
st_a = g.storage["f3d"]
st_b = g.storage["f3d_extra"][PORT_80_B]
st_a["count_bo"] = lua.table_from({"2,2": 999})
st_b["count_bo"] = lua.table_from({"2,2": 999})
stat_chest_2c = spawn("wooden-chest", 80.5, 80.5, force="player")
F["raise"]("on_trigger_created_entity", lua.table_from({"entity": stat_chest_2c}))
check(bool(st_a["queued"]["2,2"]) and bool(st_b["queued"]["2,2"]),
      "stationary 2-client (on): on_trigger_created_entity queues (2,2) on both primary and f3d_extra")
check(st_a["count_bo"]["2,2"] is None and st_b["count_bo"]["2,2"] is None,
      "stationary 2-client (on): real enqueue (not fallback append) cleared count_bo on both clients")
m_2c_trig = _drain80(15)
for cp in (CLIENT_PORT, PORT_80_B):
    ch_2c = [m for p, m in m_2c_trig if p == cp and m.get("t") == "chunk" and m.get("cx") == 2 and m.get("cy") == 2 and "same" not in m]
    check(bool(ch_2c), f"stationary 2-client (on): port {cp} received chunk (2,2) after trigger")

# Tile-only area clone with in-flight snapshot on f3d_extra must set st.snap.touched = true.
_drain80(6)
st_b["snap"] = lua.table_from({"k": "2,2", "cx": 2, "cy": 2, "touched": False})
st_a["count_bo"] = lua.table_from({"2,2": 999})
_tile_only_area_clone(None)
check(bool(st_a["queued"]["2,2"]) and st_a["count_bo"]["2,2"] is None,
      "stationary 2-client (on): tile-only area clone invokes real enqueue on primary client")
check(bool(st_b["snap"]["touched"]),
      "stationary 2-client (on): tile-only area clone sets st.snap.touched=true on f3d_extra in-flight snapshot")
st_b["snap"] = None

# Restore switch defaults cleanly.
_perf80("shared_revs default")
_perf80("rev_extra_events default")
_perf80("wire_strips default")
_perf80("mp_rate_floor default")
_perf80("mp_phase default")
_perf80("cliff_destroy default")
_perf80("circuit_ev_034 default")
check(g.package.loaded["scripts.perf"].on("rev_extra_events") is False, "rev_extra_events: final default restored to false")
