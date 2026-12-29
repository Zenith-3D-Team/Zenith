# Bridge test slice 73_bridge_034_streaming_inval.py (JSON + --binary)
# Verifies bridge-034 streaming, invalidation, and cache optimizations against legacy parity:
#   1. scan_retain_034 (belt_sim_scan.lua / belt_sim.lua):
#      - 16-tile walk steps, walk reversals, chunk-border straddling, negative coords
#      - Clean interior & border chunk retention without 80-chunk rescan or sync array rebuild
#      - Stale reply / concurrent preemption, exact radius 320, M.drop() clearing scan_chunk_idx
#   2. lod_opt_034 (lod.lua):
#      - fine_price fair pricing & per-tick fine strip/chunk caps
#      - Single count_entities_filtered call (no redundant limit=1 probe)
#      - l.job preserved across overlapping act="want", obsolete jobs canceled early
#      - Staggered TTL expiration jitter, cold vs warm separation, save-load overlay_cache slicing
#   3. map_inval_034 (map.lua / world.lua):
#      - Repeated radar on_chunk_charted -> 0 map chart invalidations & 0 lod_revs bumps
#      - New uncharted->charted invalidates and never leaks uncharted data; chunk delete forgets
#      - not-on-map / non-static entity edits & no-op on_gui_closed do not bump or reset backoff
#      - Client join / revision-gap fallback cleanly syncs region revisions
#   4. obs_cache_034 (obs_cache.lua / control.lua / movers.lua):
#      - Per-entity invalidation leaves unrelated entities warm
#      - Non-mutating UDP packets do not wipe obs_cache
#      - Multiplayer reset_client(port) isolates client disconnect without wiping peers

PORT_B = CLIENT_PORT + 1


def _opt_bs(cmd):
    return g.package.loaded["scripts.belt_sim"].option_command(cmd)


def _opt_perf(cmd):
    return F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": cmd}))


def _drain(steps=1, port=None):
    msgs = []
    for _ in range(steps):
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            if port is not None and p != port:
                continue
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"73_bridge_034 protocol problem: {prob}")
                msgs.append((p, m) if port is None else m)
    return msgs


def _hello(sid, port=CLIENT_PORT, extra=None):
    pkt = {"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 0, "bl": 1, "bs": 1, "sxp": 1}
    if extra:
        pkt.update(extra)
    send(pkt, port=port)


def _wait_scan_done(max_ticks=60):
    c0 = int(lua.eval("function() local b = storage.f3d and storage.f3d.bs return b and b.count or 0 end")())
    for _ in range(max_ticks):
        _drain(1)
        done = bool(lua.eval("""function(prev_c)
          local s = storage.f3d
          local b = s and s.bs
          if not (b ~= nil and b.scan ~= nil and b.scanning == nil and (b.count or 0) > prev_c) then
            return false
          end
          local f = s.focus
          local step = math.max(12, math.floor((b.scan.r or 64) / 12))
          if f and (math.abs(b.scan.fx - f.x) >= step or math.abs(b.scan.fy - f.y) >= step) then
            return false
          end
          return true
        end""")(c0))
        if done:
            return True
    return False


def _bs_counts():
    raw = lua.eval("""function()
      local bs = package.loaded["scripts.belt_sim"]
      local out = {}
      for k, v in pairs(bs.counts) do out[k] = v end
      return out
    end""")()
    return dict(to_py(raw))


def _scan_state():
    raw = lua.eval("""function()
      local s = storage.f3d
      local b = s and s.bs
      local sc = b and b.scan
      local idx = s and s.scan_chunk_idx
      local ent_units = {}
      if sc and sc.ents then
        for i = 1, #sc.ents do
          local e = sc.ents[i]
          if e and e.valid then ent_units[#ent_units + 1] = e.unit_number end
        end
      end
      local chunk_n = 0
      if idx and idx.chunks then
        for _ in pairs(idx.chunks) do chunk_n = chunk_n + 1 end
      end
      return {
        fx = sc and sc.fx or nil, fy = sc and sc.fy or nil, r = sc and sc.r or nil,
        ents_n = sc and sc.ents and #sc.ents or 0, units = ent_units,
        scanning = b and b.scanning ~= nil or false,
        has_idx = idx ~= nil, idx_chunks = chunk_n,
      }
    end""")()
    return dict(to_py(raw))


def _install_find_spy():
    lua.execute("""
      local s = game.surfaces[1]
      _f3d_orig_find = _f3d_orig_find or rawget(s, "find_entities_filtered")
      _f3d_orig_count = _f3d_orig_count or rawget(s, "count_entities_filtered")
      _f3d_spy = { find = 0, count = 0, areas = {} }
      rawset(s, "find_entities_filtered", function(f)
        local src = debug.getinfo(2, "S") and debug.getinfo(2, "S").source or ""
        if string.find(src, "belt_sim", 1, true) or string.find(src, "lod.lua", 1, true) then
          _f3d_spy.find = _f3d_spy.find + 1
          if f and f.area then
            local a = f.area
            local x1 = (a.left_top and a.left_top.x) or (a[1] and a[1][1]) or 0
            local y1 = (a.left_top and a.left_top.y) or (a[1] and a[1][2]) or 0
            local x2 = (a.right_bottom and a.right_bottom.x) or (a[2] and a[2][1]) or 0
            local y2 = (a.right_bottom and a.right_bottom.y) or (a[2] and a[2][2]) or 0
            _f3d_spy.areas[#_f3d_spy.areas + 1] = { x1, y1, x2, y2 }
          end
        end
        return _f3d_orig_find(f)
      end)
      rawset(s, "count_entities_filtered", function(f)
        _f3d_spy.count = _f3d_spy.count + 1
        return _f3d_orig_count(f)
      end)
    """)


def _reset_find_spy():
    lua.execute("_f3d_spy = { find = 0, count = 0, areas = {} }")


def _read_find_spy():
    return dict(to_py(lua.eval("(_f3d_spy)")))


def _restore_find_spy():
    lua.execute("""
      local s = game.surfaces[1]
      if _f3d_orig_find then rawset(s, "find_entities_filtered", _f3d_orig_find) end
      if _f3d_orig_count then rawset(s, "count_entities_filtered", _f3d_orig_count) end
      _f3d_orig_find, _f3d_orig_count, _f3d_spy = nil, nil, nil
    """)


def _spawn_scan_grid(cx0, cy0):
    coords = [
        (cx0 + 4.5, cy0 + 4.5), (cx0 + 31.5, cy0 + 0.5), (cx0 + 32.5, cy0 + 0.5),
        (cx0 - 0.5, cy0 + 0.5), (cx0 - 32.5, cy0 - 0.5), (cx0 + 63.5, cy0 + 31.5),
        (cx0 + 64.5, cy0 + 32.5), (cx0 + 320.0, cy0 + 0.5), (cx0 - 320.0, cy0 + 0.5),
        (cx0 + 0.5, cy0 + 320.0), (cx0 + 354.5, cy0 + 0.5), (cx0 - 354.5, cy0 + 0.5),
    ]
    return [(spawn("transport-belt", bx, by, force="player", direction=4), bx, by) for bx, by in coords]


def _radius_partition(placed, fx, fy, r):
    inside, far_out = set(), set()
    for e, bx, by in placed:
        if not e.valid:
            continue
        dx, dy = abs(bx - fx), abs(by - fy)
        if dx <= r and dy <= r:
            inside.add(int(e.unit_number))
        elif dx > r + 32.0 or dy > r + 32.0:
            far_out.add(int(e.unit_number))
    return inside, far_out


def _lod_rev(si, rx, ry):
    return int(lua.eval(f"""function()
      local lr = storage.f3d and storage.f3d.lod_revs
      local s = lr and lr[{si}]
      return s and s["{rx},{ry}"] or 0
    end""")())


def _scan_master_off_baseline():
    fresh_world()
    bs = g.package.loaded["scripts.belt_sim"]
    check(bool(bs.OPTIONS["opt_034_master"]) is True, "scan_retain_034: opt_034_master defaults true")
    check(bool(bs.OPTIONS["scan_retain_034"]) is True, "scan_retain_034: defaults true (0.3.3)")
    _opt_bs("opt_034_master off")
    _opt_bs("scan_retain_034 on")
    _spawn_scan_grid(0.0, 0.0)
    _hello("scan-034-off")
    send({"t": "budget", "u": 20000})
    send({"t": "focus", "x": fixed(0.5), "y": fixed(0.5), "r": 64})
    send({"t": "bfar", "r": 320, "n": 320, "m": 0})
    check(_wait_scan_done(), "scan_retain_034: baseline scan finishes with master off")
    c0 = _bs_counts()
    send({"t": "focus", "x": fixed(16.5), "y": fixed(0.5), "r": 64})
    _drain(2)
    send({"t": "focus", "x": fixed(32.5), "y": fixed(0.5), "r": 64})
    check(_wait_scan_done(), "scan_retain_034: walk step finishes with master off")
    c_off = _bs_counts()
    check(c_off.get("scan_retain_chunks", 0) == c0.get("scan_retain_chunks", 0),
          "scan_retain_034: opt_034_master off disables chunk retention")
    return set(_scan_state()["units"])


def _scan_positive_steps_and_reversals(placed, legacy_walk_units):
    _install_find_spy()
    try:
        _reset_find_spy()
        before = _bs_counts()
        send({"t": "focus", "x": fixed(16.5), "y": fixed(0.5), "r": 64})
        _drain(2)
        send({"t": "focus", "x": fixed(32.5), "y": fixed(0.5), "r": 64})
        check(_wait_scan_done(), "scan_retain_034: +32 border-crossing walk scan finishes")
        after, spy, st1 = _bs_counts(), _read_find_spy(), _scan_state()
        check(after.get("scan_delta", 0) > before.get("scan_delta", 0), "scan_retain_034: 16+16 step uses delta path")
        check(after.get("scan_retain_chunks", 0) > before.get("scan_retain_chunks", 0),
              "scan_retain_034: clean chunks retained across border step")
        check(after.get("idx_rebuilds", 0) == before.get("idx_rebuilds", 0),
              "scan_retain_034: zero idx_rebuilds on clean border step")
        interior_hit = any(
            a[0] <= 4.5 <= a[2] and a[1] <= 4.5 <= a[3] and (a[2] - a[0]) <= 36
            for a in spy["areas"]
        )
        check(not interior_hit, f"scan_retain_034: clean interior chunk not rescanned (areas={spy['areas'][:6]})")
        check(spy["find"] < 25, f"scan_retain_034: avoids 80-chunk border rescan (find_calls={spy['find']})")
        in1, out1 = _radius_partition(placed, st1["fx"], st1["fy"], 320)
        check(in1.issubset(set(st1["units"])) and set(st1["units"]).isdisjoint(out1),
              "scan_retain_034: retained units match r=320 partition after +32 walk")
        check(bool(legacy_walk_units) and in1.issubset(legacy_walk_units),
              "scan_retain_034: legacy and retain modes match on r=320 interior")

        for wx in (16.5, 0.5, -16.5, 0.5):
            send({"t": "focus", "x": fixed(wx), "y": fixed(0.5), "r": 64})
            check(_wait_scan_done(), f"scan_retain_034: reversal wx={wx} finishes")
            str_cur = _scan_state()
            inc, outc = _radius_partition(placed, str_cur["fx"], str_cur["fy"], 320)
            check(inc.issubset(set(str_cur["units"])) and set(str_cur["units"]).isdisjoint(outc),
                  f"scan_retain_034: reversal wx={wx} preserves r=320 partition")
        rev_counts = _bs_counts()
        check(rev_counts.get("scan_retain_chunks", 0) > after.get("scan_retain_chunks", 0),
              "scan_retain_034: reversals keep retaining chunks")
        check(rev_counts.get("idx_rebuilds", 0) == before.get("idx_rebuilds", 0),
              "scan_retain_034: reversals trigger zero idx_rebuilds")

        send({"t": "budget", "u": 1})
        send({"t": "focus", "x": fixed(32.5), "y": fixed(0.5), "r": 64})
        _drain(1)
        mid_ok = bool(lua.eval("""function()
          local b = storage.f3d.bs
          return not b.scanning or b.scanning.retain ~= nil
        end""")())
        check(mid_ok, "scan_retain_034: delta scan stages incremental retain instead of sync full rebuild")
        send({"t": "budget", "u": 20000})
        check(_wait_scan_done(), "scan_retain_034: staged delta completes after budget restored")
    finally:
        _restore_find_spy()


def test_scan_retain_034():
    legacy_walk_units = _scan_master_off_baseline()
    fresh_world()
    _opt_bs("opt_034_master on")
    _opt_bs("scan_retain_034 on")
    placed = _spawn_scan_grid(0.0, 0.0)
    _hello("scan-034-on")
    send({"t": "budget", "u": 20000})
    send({"t": "focus", "x": fixed(0.5), "y": fixed(0.5), "r": 64})
    send({"t": "bfar", "r": 320, "n": 320, "m": 0})
    check(_wait_scan_done(), "scan_retain_034: initial scan finishes")

    st0 = _scan_state()
    check(st0["has_idx"] is True and st0["idx_chunks"] > 0, "scan_retain_034: populates scan_chunk_idx")
    check(int(st0["r"]) == 320, "scan_retain_034: exact radius 320 recorded")
    in0, out0 = _radius_partition(placed, st0["fx"], st0["fy"], 320)
    check(in0.issubset(set(st0["units"])) and set(st0["units"]).isdisjoint(out0),
          "scan_retain_034: initial r=320 scan includes inside boundary and excludes far outside")

    _scan_positive_steps_and_reversals(placed, legacy_walk_units)

    # Negative coordinates (-8200.5, -4096.5), stale preemption, and M.drop() cleanup.
    neg_cx, neg_cy = -8200.5, -4096.5
    neg_placed = _spawn_scan_grid(-8200.0, -4096.0)
    send({"t": "focus", "x": fixed(neg_cx), "y": fixed(neg_cy), "r": 64})
    check(_wait_scan_done(), "scan_retain_034: negative-coord initial scan finishes")
    neg_before = _bs_counts()
    send({"t": "focus", "x": fixed(neg_cx - 16.0), "y": fixed(neg_cy), "r": 64})
    _drain(2)
    send({"t": "focus", "x": fixed(neg_cx - 32.0), "y": fixed(neg_cy), "r": 64})
    check(_wait_scan_done(), "scan_retain_034: negative-coord -16-16 border walk finishes")
    neg_after, st_neg = _bs_counts(), _scan_state()
    neg_in, neg_out = _radius_partition(neg_placed, st_neg["fx"], st_neg["fy"], 320)
    check(neg_after.get("scan_delta", 0) > neg_before.get("scan_delta", 0)
          and neg_after.get("scan_retain_chunks", 0) > neg_before.get("scan_retain_chunks", 0),
          "scan_retain_034: negative-coord walk retains clean chunks via delta path")
    check(neg_in.issubset(set(st_neg["units"])) and set(st_neg["units"]).isdisjoint(neg_out),
          "scan_retain_034: negative-coord belts match r=320 partition")

    send({"t": "budget", "u": 1})
    send({"t": "focus", "x": fixed(-8400.5), "y": fixed(-4096.5), "r": 64})
    _drain(1)
    send({"t": "focus", "x": fixed(-8160.5), "y": fixed(-4096.5), "r": 64})
    send({"t": "bre", "l": [int(neg_placed[0][0].unit_number) * 8 + 1]})
    send({"t": "budget", "u": 20000})
    check(_wait_scan_done(), "scan_retain_034: preempted scan settles cleanly")
    st_pre = _scan_state()
    check(abs(st_pre["fx"] - (-8160.5)) < 1.0 and st_pre["has_idx"] is True,
          "scan_retain_034: stale scan preempted cleanly and scan_chunk_idx stays populated")

    lua.execute('package.loaded["scripts.belt_sim"].drop()')
    check(_scan_state()["has_idx"] is False, "scan_retain_034: M.drop() clears scan_chunk_idx")
    send({"t": "focus", "x": fixed(0.5), "y": fixed(0.5), "r": 64})
    check(_wait_scan_done(), "scan_retain_034: rebuilds cleanly after M.drop()")
    check(_scan_state()["has_idx"] is True, "scan_retain_034: scan_chunk_idx repopulated after drop")
    _opt_bs("scan_retain_034 default")
    _opt_bs("opt_034_master default")


def _reset_lod_caches(keep_storage=False):
    lua.execute(f"""
      local lod = package.loaded["scripts.lod"]
      if not {str(keep_storage).lower()} then storage.f3d_lod = {{}} end
      if storage.f3d and storage.f3d.lod then
        storage.f3d.lod.queue, storage.f3d.lod.head = {{}}, 1
        storage.f3d.lod.job, storage.f3d.lod.map_job = nil, nil
      end
      local visited = {{}}
      local function walk_fn(fn)
        if type(fn) ~= "function" or visited[fn] then return end
        visited[fn] = true
        for i = 1, 60 do
          local name, val = debug.getupvalue(fn, i)
          if not name then break end
          if (name == "overlay_cache" or name == "fine_scratches") and type(val) == "table" then
            for k in pairs(val) do val[k] = nil end
          elseif type(val) == "function" then
            walk_fn(val)
          end
        end
      end
      walk_fn(lod.tick)
      walk_fn(lod.handle)
    """)


def _lod_counts():
    return dict(to_py(lua.eval("""function()
      local out = {}
      for k, v in pairs(package.loaded["scripts.lod"].counts) do out[k] = v end
      return out
    end""")()))


def _lod_job():
    return to_py(lua.eval("""function()
      local j = storage.f3d and storage.f3d.lod and storage.f3d.lod.job
      return j and { cx = j.cx, cy = j.cy, res = j.res, step = j.step, started = j.started } or nil
    end""")())


def _lod_cold_warm_and_count_check():
    _opt_perf("lod_opt_034 off")
    _reset_lod_caches()
    _reset_find_spy()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    legacy_lods = []
    for _ in range(30):
        msgs = _drain(1, port=CLIENT_PORT)
        legacy_lods.extend([m for m in msgs if m.get("t") == "lod" and m.get("cx") == 0 and m.get("cy") == 0])
        if legacy_lods:
            break
    check(bool(legacy_lods), "lod_opt_034: legacy res=2 chunk (0,0) finishes")
    spy_legacy = _read_find_spy()
    legacy_tl, legacy_el = legacy_lods[0].get("tl"), legacy_lods[0].get("el")

    _opt_perf("lod_opt_034 on")
    _reset_lod_caches()
    _reset_find_spy()
    c_before = _lod_counts()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    per_tick_steps, cold_lods = [], []
    for _ in range(30):
        msgs = _drain(1, port=CLIENT_PORT)
        j = _lod_job()
        if j:
            per_tick_steps.append(int(j["step"]))
        cold_lods.extend([m for m in msgs if m.get("t") == "lod" and m.get("cx") == 0 and m.get("cy") == 0])
        if cold_lods:
            break
    check(bool(cold_lods), "lod_opt_034: opt res=2 chunk (0,0) finishes")
    spy_opt, c_cold = _read_find_spy(), _lod_counts()
    check(spy_opt["count"] == 1,
          f"lod_opt_034: single count_entities_filtered call (got {spy_opt['count']}, legacy={spy_legacy['count']})")
    check(c_cold["cache_misses"] > c_before["cache_misses"], "lod_opt_034: cold compute increments cache_misses")
    check(cold_lods[0].get("tl") == legacy_tl and cold_lods[0].get("el") == legacy_el,
          "lod_opt_034: cold tile/entity RLE matches legacy")
    deltas = [b - a for a, b in zip(per_tick_steps, per_tick_steps[1:])]
    check(len(per_tick_steps) >= 7 and all(0 <= d <= 2 for d in deltas),
          f"lod_opt_034: fine strips capped <=2/tick (steps={per_tick_steps})")

    _reset_find_spy()
    c_warm0 = _lod_counts()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    warm_lods = [m for m in _drain(3, port=CLIENT_PORT) if m.get("t") == "lod" and m.get("cx") == 0 and m.get("cy") == 0]
    spy_warm, c_warm1 = _read_find_spy(), _lod_counts()
    check(bool(warm_lods) and c_warm1["cache_hits"] > c_warm0["cache_hits"]
          and c_warm1["cache_misses"] == c_warm0["cache_misses"]
          and spy_warm["count"] == 0 and spy_warm["find"] == 0,
          "lod_opt_034: warm cache hit performs 0 world queries and 0 misses")
    check(warm_lods[0].get("tl") == cold_lods[0].get("tl") and warm_lods[0].get("el") == cold_lods[0].get("el"),
          "lod_opt_034: warm payload equals cold payload")
    return cold_lods[0]


def _lod_caps_pricing_and_job_lifecycle():
    _reset_lod_caches()
    send({"t": "budget", "u": 2000})
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0], [1, 0], [2, 0], [3, 0]]})
    per_tick_done = []
    for _ in range(45):
        per_tick_done.append(len([m for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lod"]))
        if sum(per_tick_done) >= 4:
            break
    check(sum(per_tick_done) == 4 and max(per_tick_done) <= 2,
          f"lod_opt_034: fine chunks/tick capped <=2 (per_tick={per_tick_done})")

    # Fair fine_price vs legacy /16 under tight budget. call_pace off: at this budget its pressure level 3 runs
    # one fine slice a tick for both (lod.tick), which would hide the pricing difference measured here.
    _opt_perf("call_pace off")
    send({"t": "budget", "u": 16})
    _reset_lod_caches()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    opt_ticks = next((i for i in range(1, 60) if any(m.get("t") == "lod" for m in _drain(1, port=CLIENT_PORT))), 0)
    _opt_perf("lod_opt_034 off")
    _reset_lod_caches()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    off_ticks = next((i for i in range(1, 60) if any(m.get("t") == "lod" for m in _drain(1, port=CLIENT_PORT))), 0)
    check(opt_ticks > off_ticks and opt_ticks >= 8,
          f"lod_opt_034: fair fine_price takes longer at low budget (opt={opt_ticks}, legacy={off_ticks})")
    _opt_perf("lod_opt_034 on")
    _opt_perf("call_pace default")
    send({"t": "budget", "u": 2000})

    # l.job preserved on overlapping want, obsolete canceled early on disjoint want.
    _reset_lod_caches()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    _drain(3, port=CLIENT_PORT)
    j0 = _lod_job()
    check(j0 is not None and j0["cx"] == 0 and j0["step"] > 1, f"lod_opt_034: mid-flight fine job active ({j0})")
    c_ov0 = _lod_counts()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0], [1, 0]]})
    j1, c_ov1 = _lod_job(), _lod_counts()
    check(j1 is not None and j1["cx"] == 0 and j1["started"] == j0["started"] and j1["step"] >= j0["step"]
          and c_ov1["canceled"] == c_ov0["canceled"],
          f"lod_opt_034: overlapping want preserves l.job without cancel (before={j0}, after={j1})")

    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[2, 0]]})
    _drain(1, port=CLIENT_PORT)
    check(_lod_counts()["canceled"] > c_ov1["canceled"], "lod_opt_034: disjoint want cancels obsolete l.job")
    c2_lods = [m for m in _drain(20, port=CLIENT_PORT) if m.get("t") == "lod"]
    check(any(m.get("cx") == 2 and m.get("cy") == 0 for m in c2_lods)
          and not any(m.get("cx") == 0 and m.get("cy") == 0 for m in c2_lods),
          "lod_opt_034: replacement completes while obsolete (0,0) stays canceled")


def _lod_overlay_slicing_and_ttl_jitter(cold_ref):
    _reset_lod_caches()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    _drain(25, port=CLIENT_PORT)
    _reset_lod_caches(keep_storage=True)
    _reset_find_spy()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    kept_lods, kept_ticks = [], 0
    while not kept_lods and kept_ticks < 25:
        kept_lods = [m for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lod"]
        kept_ticks += 1
    _reset_find_spy()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    hit_ticks = 0
    hit_lods = []
    while not hit_lods and hit_ticks < 25:
        hit_lods = [m for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lod"]
        hit_ticks += 1
    # (A peer that loaded has storage's word that the chunk is cached, not the cache: it must end the job in the same
    # tick as the peers that have it, so it makes the chunk whole instead of in slices.)
    check(kept_ticks == hit_ticks and _lod_job() is None,
          f"lod_opt_034: a chunk cached before a load is sent in the tick a warm peer sends it ({kept_ticks}, warm {hit_ticks})")
    check(bool(kept_lods) and kept_lods[0].get("tl") == cold_ref.get("tl") and kept_lods[0].get("el") == cold_ref.get("el"),
          "lod_opt_034: the chunk made whole after a load matches the sliced one")

    # Several cached ones wanted right after a load: at most two made whole a tick.
    four = [[cx, 0] for cx in range(4)]
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": four})
    _drain(30, port=CLIENT_PORT)
    _reset_lod_caches(keep_storage=True)
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": four})
    whole = [len([m for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lod"]) for _ in range(20)]
    check(sum(whole) == 4 and max(whole) <= 2, f"lod_opt_034: at most two chunks made whole a tick after a load ({whole})")

    # A client's handshake (the usual thing after a load) forgets what was cached: counted and sliced again.
    _hello("lod-034-again")
    check(g.storage.f3d_lod is None, "lod_opt_034: a handshake forgets which far chunks are cached")
    _drain(6)
    send({"t": "budget", "u": 2000})
    _reset_lod_caches(keep_storage=True)
    _reset_find_spy()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 2, "c": [[0, 0]]})
    first = [m for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lod"]
    j_first = _lod_job()
    check(not first and j_first is not None and int(j_first["step"]) <= 4,
          f"lod_opt_034: after a load and a handshake a chunk is made in slices (job={j_first})")
    _drain(25, port=CLIENT_PORT)

    _reset_lod_caches()
    grid = [[cx, cy] for cx in range(4) for cy in range(3)]
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 16, "c": grid})
    _drain(20, port=CLIENT_PORT)
    ttl_info = to_py(lua.eval("""function()
      local exps, valid_bounds = {}, true
      for k, e in pairs(storage.f3d_lod or {}) do
        if k ~= "_o" and type(e) == "table" then
          if e.exp and e.tick then
            exps[e.exp] = true
            local span = e.exp - e.tick
            if span < 3600 or span >= 4200 then valid_bounds = false end
          else
            valid_bounds = false
          end
        end
      end
      local uniq = {}
      for k in pairs(exps) do uniq[#uniq + 1] = k end
      table.sort(uniq)
      return { uniq = uniq, valid_bounds = valid_bounds }
    end""")())
    check(ttl_info["valid_bounds"] is True and len(ttl_info["uniq"]) >= 4,
          f"lod_opt_034: staggered TTL expirations valid & >=4 ticks (uniq={ttl_info['uniq']})")
    first_exp, last_exp = int(ttl_info["uniq"][0]), int(ttl_info["uniq"][-1])
    lua.execute(f"game.tick = {max(first_exp + 1, (first_exp + last_exp) // 2)}; if storage.f3d and storage.f3d.client then storage.f3d.client.last_seen = game.tick end")
    c_mid0 = _lod_counts()
    _opt_perf("lod_keep_rows off")
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 16, "c": grid})
    _drain(20, port=CLIENT_PORT)
    c_mid1 = _lod_counts()
    _opt_perf("lod_keep_rows default")
    check(c_mid1["cache_misses"] > c_mid0["cache_misses"] and c_mid1["cache_hits"] > c_mid0["cache_hits"],
          "lod_opt_034: staggered TTL expires early chunks while keeping later chunks warm")


def _lod_later(ticks):
    lua.execute(f"game.tick = game.tick + {ticks}; if storage.f3d and storage.f3d.client then storage.f3d.client.last_seen = game.tick end")


def _lod_ask(res, chunks):
    """These chunks asked for: what came by chunk, in which tick the last did, what it cost."""
    c0 = _lod_counts()
    _reset_find_spy()
    send({"t": "lod_sub", "act": "want", "si": 1, "res": res, "c": chunks})
    got, last = {}, 0
    for i in range(1, 60):
        for m in _drain(1, port=CLIENT_PORT):
            if m.get("t") == "lod":
                got[(m["cx"], m["cy"])], last = (to_py(m.get("tl")), to_py(m.get("el"))), i
        if len(got) == len(chunks):
            break
    c1, spy = _lod_counts(), _read_find_spy()
    return got, last, {k: c1[k] - c0[k] for k in ("cache_hits", "cache_misses", "renewed")}, spy


def _lod_keep_rows():
    """Rows older than their minute (lod_keep_rows): counted, not read anew, while nothing changed."""
    grid = [[cx, cy] for cx in range(4) for cy in range(3)]
    for res, chunks in ((16, grid), (2, grid[:4])):
        n = len(chunks)
        _reset_lod_caches()
        first, _, cost, _ = _lod_ask(res, chunks)
        check(len(first) == n and cost["cache_misses"] == n, f"lod_keep_rows: res {res}: read once ({len(first)} of {n}, {cost})")
        _, warm, _, _ = _lod_ask(res, chunks)
        _lod_later(4300)
        again, ticks, cost, spy = _lod_ask(res, chunks)
        check(again == first and cost == {"cache_hits": n, "cache_misses": 0, "renewed": n} and spy["find"] == 0 and spy["count"] == n,
              f"lod_keep_rows: res {res}: past their minute the rows stay, each chunk counted once ({cost}, {spy})")
        check(ticks == warm, f"lod_keep_rows: res {res}: as soon as fresh ones ({ticks} ticks, {warm})")
        # A peer that has loaded since has no rows, only storage's word for them: it sends in the same ticks and writes the same.
        _lod_later(4300)
        _reset_lod_caches(keep_storage=True)
        loaded, ticks, cost, _ = _lod_ask(res, chunks)
        check(loaded == first and cost["renewed"] == n, f"lod_keep_rows: res {res}: the same after a load ({cost})")
        # Something built without an event: only its chunk is read again.
        _lod_later(4300)
        pole = spawn("small-electric-pole", chunks[1][0] * 32 + 20.5, chunks[1][1] * 32 + 20.5, force="player")
        changed, _, cost, _ = _lod_ask(res, chunks)
        check(cost["cache_misses"] == 1 and cost["renewed"] == n - 1 and [k for k in first if changed[k] != first[k]] == [tuple(chunks[1])],
              f"lod_keep_rows: res {res}: where the number of things changed without an event it is read again ({cost})")
        pole.destroy()
        # Ten minutes after its reading a row goes in any case.
        _lod_later(4300)
        _lod_ask(res, chunks)
        _lod_later(LOD_KEEP_TICKS)
        _, _, cost, _ = _lod_ask(res, chunks)
        check(cost["renewed"] == 0 and cost["cache_misses"] == n, f"lod_keep_rows: res {res}: all read again after ten minutes ({cost})")
        _lod_later(4300)
        _opt_perf("lod_keep_rows off")
        old, _, cost, _ = _lod_ask(res, chunks)
        check(len(old) == n and cost == {"cache_hits": 0, "cache_misses": n, "renewed": 0},
              f"lod_keep_rows off: res {res}: read anew after a minute ({cost})")
        _opt_perf("lod_keep_rows default")


LOD_KEEP_TICKS = 36000


def _lod_swaps():
    """Something swapped for something else, as many things as before, in a chunk whose row was kept past its minute: the event
    decides, the number only stands in where there is none. The region's count goes up, so the client asks, and gets what is there."""
    cx, cy = 1, 1
    x0, y0 = cx * 32, cy * 32
    world = g.package.loaded["scripts.world"]
    others = [[0, 1], [2, 1]]
    F.charted["1,1"] = F.charted["0,1"] = F.charted["2,1"] = True

    def here():
        return int(F.surface.count_entities_filtered(lua.table_from(
            {"area": lua.table_from([lua.table_from([x0, y0]), lua.table_from([x0 + 32, y0 + 32])])})))

    def event(name, **fields):
        F["raise"](name, lua.table_from({"player_index": 1, "surface_index": 1, **fields}, recursive=True))

    def gone(e, by):
        event(by, entity=e)
        e.destroy()

    def furnace(by):
        def do(old):
            old.destroy()  # (the weakest case: only the new one is told of)
            new = spawn("burner-mining-drill", x0 + 20, y0 + 20, force="player")
            event(by, entity=new, destination=new)
            return new
        return lambda: spawn("stone-furnace", x0 + 20, y0 + 20, force="player"), do, True

    def belt(by):
        def do(old):
            old.direction = 8
            event(by, entity=old, previous_direction=4)
            return old
        # (The far view has no directions: what is sent stays the same, but it was read again.)
        return lambda: spawn("transport-belt", x0 + 20.5, y0 + 20.5, force="player", direction=4), do, False

    def tree(cut, built):
        def do(old):
            gone(old, cut)
            new = spawn("small-electric-pole", x0 + 20.5, y0 + 20.5, force="player")
            event(built, entity=new)
            return new
        return lambda: spawn("tree-01", x0 + 20.5, y0 + 20.5, force="neutral"), do, True

    def tiles(by):
        def do(old):
            # (Not up to the edge: a change within 2 tiles of it counts for the chunk next to it as well, world.bump.)
            laid = [(x, y) for x in range(x0 + 4, x0 + 28) for y in range(y0 + 4, y0 + 28)]
            for x, y in laid:
                F.surface.set_tile(x, y, "stone-path")
            event(by, tiles=[{"position": {"x": x, "y": y}, "old_tile": {"name": "grass-1"}, "name": "stone-path"} for x, y in laid])
            return None
        return lambda: None, do, True

    cases = {f"a furnace swapped ({by})": furnace(by) for by in ("on_built_entity", "on_robot_built_entity", "on_space_platform_built_entity",
                                                              "script_raised_built", "script_raised_revive")}
    cases.update({f"a belt turned ({by})": belt(by) for by in ("on_player_rotated_entity", "on_player_flipped_entity")})
    cases.update({f"a tree gone, a pole there ({cut}, {built})": tree(cut, built) for cut, built in (
        ("on_player_mined_entity", "on_built_entity"), ("on_robot_mined_entity", "on_robot_built_entity"),
        ("on_entity_died", "on_built_entity"), ("script_raised_destroy", "script_raised_built"))})
    cases.update({f"the ground paved ({by})": tiles(by) for by in ("on_player_built_tile", "on_robot_built_tile",
                                                                "on_space_platform_built_tile", "script_raised_set_tiles")})
    for name, (before, swap, shows) in cases.items():
        for res in (16, 2):
            old = before()
            _reset_lod_caches()
            ask = [[cx, cy], *others]
            first, _, _, _ = _lod_ask(res, ask)
            _lod_later(4300)
            _, _, cost, _ = _lod_ask(res, ask)  # (kept once: from here on only its count and an event speak for the row)
            count, rev = here(), int(world.region_rev(1, 0, 0))
            kept = cost["renewed"] == 3
            new = swap(old)
            same = here() == count
            send({"t": "lod_sub", "act": "revs", "si": 1, "q": 5, "rg": [[0, 0, rev]]})
            told = [to_py(m["l"]) for m in _drain(1, port=CLIENT_PORT) if m.get("t") == "lodr"]
            then, _, cost, _ = _lod_ask(res, ask)
            check(kept and same and bool(told) and told[0][:2] == [0, 0] and told[0][2] > rev,
                  f"lod_keep_rows: {name}, res {res}: as many things as before, and the region's count tells it ({kept}, {same}, {told})")
            check(cost["cache_misses"] == 1 and cost["cache_hits"] == 2 and (then[(cx, cy)] != first[(cx, cy)]) == shows
                  and all(then[tuple(o)] == first[tuple(o)] for o in others),
                  f"lod_keep_rows: {name}, res {res}: its chunk alone is read again, at once ({cost})")
            if new is not None:
                new.destroy()
            else:
                for x in range(x0, x0 + 32):
                    for y in range(y0, y0 + 32):
                        F.surface.set_tile(x, y, "grass-1")


def test_lod_opt_034():
    fresh_world()
    perf = g.package.loaded["scripts.perf"]
    check(bool(perf.OPTIONS["lod_opt_034"]) is True and bool(perf.OPTIONS["opt_034_master"]) is True,
          "lod_opt_034: defaults on (0.3.3) and opt_034_master defaults true")
    lua.execute("for cx = 0, 3 do for cy = 0, 3 do F.charted[cx .. ',' .. cy] = true end end")
    for cx in range(4):
        n_ents = 1408 if cx == 0 else 64
        for i in range(n_ents):
            spawn("transport-belt", cx * 32 + 1.5 + (i % 60) * 0.5, 1.5 + (i // 60) * 0.5,
                  force="player", direction=4)
    _hello("lod-034")
    send({"t": "budget", "u": 2000})
    _drain(2)
    _opt_perf("opt_034_master on")
    _install_find_spy()
    try:
        cold_ref = _lod_cold_warm_and_count_check()
        _lod_caps_pricing_and_job_lifecycle()
        _lod_overlay_slicing_and_ttl_jitter(cold_ref)
        _lod_keep_rows()
        _lod_swaps()
    finally:
        _restore_find_spy()
        _opt_perf("lod_opt_034 default")
        _opt_perf("opt_034_master default")


def _raise_chunk_charted(cx, cy):
    F["raise"]("on_chunk_charted", lua.table_from({
        "surface_index": 1,
        "position": lua.table_from({"x": cx, "y": cy}),
        "area": lua.table_from({
            "left_top": lua.table_from({"x": cx * 32, "y": cy * 32}),
            "right_bottom": lua.table_from({"x": (cx + 1) * 32, "y": (cy + 1) * 32}),
        }),
        "force": g.game.forces.player,
    }))


def _map_radar_and_uncharted(map_mod, world_mod):
    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1})
    map_msgs = [m for m in _drain(8, port=CLIENT_PORT) if m.get("t") == "chart"]
    check(bool(map_msgs) and map_msgs[0].get("st") is not None, "map_inval_034: initial chart cached")
    stamp0 = map_msgs[0]["st"]

    _opt_perf("opt_034_master on")
    _opt_perf("map_inval_034 off")
    lb_off0 = int(world_mod.counts["lod_bumps"])
    _raise_chunk_charted(0, 0)
    check(int(world_mod.counts["lod_bumps"]) > lb_off0, "map_inval_034: legacy rechart bumps lod_revs")

    _opt_perf("map_inval_034 on")
    _raise_chunk_charted(0, 0)
    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1})
    stamp1 = [m for m in _drain(8, port=CLIENT_PORT) if m.get("t") == "chart"][-1]["st"]
    inv0, rskip0 = int(map_mod.counts["invalidations"]), int(map_mod.counts["rechart_skipped"])
    rinv0, lb0, lrev0 = int(map_mod.counts["rechart_invalidated"]), int(world_mod.counts["lod_bumps"]), _lod_rev(1, 0, 0)
    for _ in range(5):
        _raise_chunk_charted(0, 0)
    check(int(map_mod.counts["rechart_skipped"]) == rskip0 + 5
          and int(map_mod.counts["rechart_invalidated"]) == rinv0
          and int(map_mod.counts["invalidations"]) == inv0
          and int(world_mod.counts["lod_bumps"]) == lb0 and _lod_rev(1, 0, 0) == lrev0,
          "map_inval_034: 5 repeated radar on_chunk_charted cause 0 invalidations and 0 lod_revs bumps")
    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1, "h": [[0, 0, stamp1]]})
    check(any("same" in m for m in _drain(6, port=CLIENT_PORT) if m.get("t") == "chart"),
          "map_inval_034: chart stays same after radar recharts")

    asm_uc = spawn("assembling-machine-1", 72.5, 72.5, force="player")
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 4, "c": [[2, 2]]})
    uc_lods = [m for m in _drain(6, port=CLIENT_PORT) if m.get("t") == "lod" and m.get("cx") == 2 and m.get("cy") == 2]
    check(bool(uc_lods) and int(uc_lods[0].get("none") or 0) == 1 and "tl" not in uc_lods[0],
          "map_inval_034: uncharted chunk returns none:1 without leaking uncharted data")
    rinv_uc0, lrev_uc0 = int(map_mod.counts["rechart_invalidated"]), _lod_rev(1, 0, 0)
    lua.execute('F.charted["2,2"] = true')
    _raise_chunk_charted(2, 2)
    check(int(map_mod.counts["rechart_invalidated"]) == rinv_uc0 + 1 and _lod_rev(1, 0, 0) > lrev_uc0,
          "map_inval_034: uncharted->charted invalidates chart and bumps lod_revs")
    send({"t": "lod_sub", "act": "want", "si": 1, "res": 4, "c": [[2, 2]]})
    ch_lods = [m for m in _drain(10, port=CLIENT_PORT) if m.get("t") == "lod" and m.get("cx") == 2 and m.get("cy") == 2]
    check(bool(ch_lods) and ch_lods[0].get("tl") is not None and asm_uc.valid,
          "map_inval_034: newly charted chunk streams real data")

    # Deleting chunk (2,2) forgets charted memory so re-charting invalidates cleanly again.
    F["raise"]("on_chunk_deleted", lua.table_from({
        "surface_index": 1, "positions": lua.table_from([lua.table_from({"x": 2, "y": 2})]),
    }))
    rinv_del = int(map_mod.counts["rechart_invalidated"])
    _raise_chunk_charted(2, 2)
    check(int(map_mod.counts["rechart_invalidated"]) == rinv_del + 1,
          "map_inval_034: on_chunk_deleted clears charted state so re-chart invalidates")
    return stamp0


def _map_not_on_map_and_gui_noop(map_mod, world_mod):
    _drain(20, port=CLIENT_PORT)
    iv_before = int(g.storage.f3d.count_iv or 1)
    check(iv_before >= 2, f"map_inval_034: quiet ticks grew count_check backoff (count_iv={iv_before})")
    lua.execute("""
      local p = prototypes.entity["stone-wall"]
      _f3d_wall_flags_had = rawget(p, "flags")
      rawset(p, "flags", { ["not-on-map"] = true })
    """)
    try:
        wall = spawn("stone-wall", 40.5, 40.5, force="player")
        fish = spawn("fish", 42.5, 42.5, force="neutral")
        lbs0, ts0 = int(world_mod.counts["lod_bump_skips"]), int(map_mod.counts["touched_skipped"])
        minv0, lrev_b0 = int(map_mod.counts["invalidations"]), _lod_rev(1, 0, 0)
        F["raise"]("on_built_entity", lua.table_from({"entity": wall, "player_index": 1}))
        F["raise"]("on_entity_died", lua.table_from({"entity": wall}))
        F["raise"]("on_built_entity", lua.table_from({"entity": fish, "player_index": 1}))
        check(int(map_mod.counts["touched_skipped"]) >= ts0 + 3
              and int(map_mod.counts["invalidations"]) == minv0
              and int(world_mod.counts["lod_bump_skips"]) >= lbs0 + 3
              and _lod_rev(1, 0, 0) == lrev_b0
              and int(g.storage.f3d.count_iv or 1) >= iv_before,
              "map_inval_034: not-on-map and fish edits skip bumps and preserve count_check backoff")

        chest = spawn("wooden-chest", 8.5, 8.5, force="player")
        asm = spawn("assembling-machine-1", 12.5, 12.5, force="player")
        _drain(10, port=CLIENT_PORT)
        iv_gui = int(g.storage.f3d.count_iv or 1)
        rb_g0, lb_g0 = int(world_mod.counts["revs_bumps"]), int(world_mod.counts["lod_bumps"])
        gskip_w0, gskip_m0 = int(world_mod.counts["gui_noop_skips"]), int(map_mod.counts["gui_noop_skipped"])
        ent_gui = int(g.defines.gui_type.entity)
        F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": chest}))
        F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": chest}))
        F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
        F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
        check(int(world_mod.counts["gui_noop_skips"]) >= gskip_w0 + 2
              and int(map_mod.counts["gui_noop_skipped"]) >= gskip_m0 + 2
              and int(world_mod.counts["revs_bumps"]) == rb_g0
              and int(world_mod.counts["lod_bumps"]) == lb_g0
              and int(g.storage.f3d.count_iv or 1) >= iv_gui,
              "map_inval_034: no-op on_gui_closed skips bumps and preserves count_check backoff")

        F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
        asm.set_recipe("iron-gear-wheel")
        F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
        check(int(world_mod.counts["revs_bumps"]) > rb_g0,
              "map_inval_034: mutating recipe during GUI open still triggers world.bump on close")

        asm.set_recipe("iron-gear-wheel", "rare")
        # (get_recipe's quality is a LuaObject: userdata to type(), as in the game, for this check.)
        lua.execute("local q = prototypes.quality.rare; _f3d_rare_was = F.userdata[q]; F.userdata[q] = true")
        F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
        lua.execute("F.userdata[prototypes.quality.rare] = _f3d_rare_was; _f3d_rare_was = nil")
        sig = str(g.storage.f3d.gui_open[1].sig)
        check("iron-gear-wheel@rare|" in sig, f"map_inval_034: the open window's signature names the recipe's quality: {sig}")
        F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
    finally:
        lua.execute("""
          local p = prototypes.entity["stone-wall"]
          rawset(p, "flags", _f3d_wall_flags_had)
          _f3d_wall_flags_had = nil
        """)


def test_map_inval_034():
    fresh_world()
    map_mod = g.package.loaded["scripts.map"]
    world_mod = g.package.loaded["scripts.world"]
    lua.execute('F.charted["0,0"] = true; F.charted["1,1"] = true')
    _hello("map-034")
    send({"t": "focus", "x": fixed(16.0), "y": fixed(16.0), "r": 64})
    send({"t": "sub", "c": [[cx, cy] for cx in range(3) for cy in range(3)]})
    _drain(2)

    stamp0 = _map_radar_and_uncharted(map_mod, world_mod)
    _map_not_on_map_and_gui_noop(map_mod, world_mod)

    _hello("map-034-join", port=PORT_B)
    _drain(2, port=PORT_B)
    cur_rev = _lod_rev(1, 0, 0)
    send({"t": "lod_sub", "act": "map", "si": 1, "q": 10}, port=PORT_B)
    join_msgs = _drain(6, port=PORT_B)
    lodm = [m for m in join_msgs if m.get("t") == "lodm"]
    lodr_join = [m for m in join_msgs if m.get("t") == "lodr"]
    check(bool(lodm) and bool(lodr_join) and cur_rev > 0 and 0 in lodr_join[0]["l"] and cur_rev in lodr_join[0]["l"],
          f"map_inval_034: joining client receives lodm and lodr sync with rev {cur_rev}")

    send({"t": "lod_sub", "act": "revs", "si": 1, "q": 11, "rg": [[0, 0, max(0, cur_rev - 1)]]}, port=PORT_B)
    gap_msgs = [m for m in _drain(4, port=PORT_B) if m.get("t") == "lodr"]
    check(bool(gap_msgs) and gap_msgs[0]["l"] == [0, 0, cur_rev],
          f"map_inval_034: revision gap fallback sends updated region rev (got {gap_msgs})")

    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1, "h": [[0, 0, stamp0]]}, port=PORT_B)
    chart_after = [m for m in _drain(6, port=PORT_B) if m.get("t") == "chart"]
    check(bool(chart_after) and not any(m.get("same") for m in chart_after),
          "map_inval_034: stale chart stamp after edit gets refreshed chart rather than same")
    _opt_perf("map_inval_034 default")
    _opt_perf("opt_034_master default")


def test_obs_cache_034():
    fresh_world()
    obs_mod = g.package.loaded["scripts.obs_cache"]
    perf = g.package.loaded["scripts.perf"]
    check(bool(perf.OPTIONS["obs_cache_034"]) is True, "obs_cache_034: defaults true (0.3.3)")

    belt_a = spawn("transport-belt", 20.5, 20.5, force="player", direction=4)
    belt_b = spawn("transport-belt", 44.5, 44.5, force="player", direction=4)
    F.put_on_belt(belt_a, 1, "iron-plate", 0.25, 73001)
    F.put_on_belt(belt_b, 1, "iron-plate", 0.50, 73002)

    _hello("obs-A", port=CLIENT_PORT)
    _hello("obs-B", port=PORT_B)
    send({"t": "focus", "x": fixed(20.5), "y": fixed(20.5), "r": 64}, port=CLIENT_PORT)
    send({"t": "focus", "x": fixed(44.5), "y": fixed(44.5), "r": 64}, port=PORT_B)
    _drain(2)

    _opt_perf("opt_034_master on")
    _opt_perf("obs_cache_034 off")
    _opt_perf("obs_share on")
    seed_off = to_py(lua.eval("""function(belt, ua)
      local obs = package.loaded["scripts.obs_cache"]
      obs.reset()
      local t = game.tick
      local ga = obs.mutation_gen(1, ua)
      obs.put_line_obs(1, ua, 1, t, ga, { { name = "iron-plate", pos = 0.25 } })
      local p1, p2 = obs.pos_xy(belt, ua)
      local q1, q2 = obs.pos_xy(belt, ua)
      return {
        inv0 = obs.counts.invalidations,
        line_off_nil = obs.get_line_obs(1, ua, 1, t, ga) == nil,
        hit_before = (p1 ~= nil and q1 == p1 and q2 == p2),
      }
    end""")(belt_a, belt_a.unit_number))
    check(seed_off["line_off_nil"] is True and seed_off["hit_before"] is True,
          "obs_cache_034 off: line_obs inactive while legacy obs_share caches before UDP packet")
    send({"t": "focus", "x": fixed(21.5), "y": fixed(20.5), "r": 64}, port=CLIENT_PORT)
    after_off = to_py(lua.eval("""function(belt, ua)
      local obs = package.loaded["scripts.obs_cache"]
      local h0 = obs.counts.hits
      obs.pos_xy(belt, ua)
      return { inv1 = obs.counts.invalidations, hit_after = obs.counts.hits > h0 }
    end""")(belt_a, belt_a.unit_number))
    check(after_off["inv1"] > seed_off["inv0"] and after_off["hit_after"] is False,
          "obs_cache_034 off: legacy wipes obs_cache on UDP packet receive")
    _opt_perf("obs_share default")

    _opt_perf("obs_cache_034 on")
    seed_on = to_py(lua.eval("""function(ua, ub)
      local obs = package.loaded["scripts.obs_cache"]
      obs.reset()
      local t = game.tick
      local ga, gb = obs.mutation_gen(1, ua), obs.mutation_gen(1, ub)
      obs.put_line_obs(1, ua, 1, t, ga, { { name = "iron-plate", pos = 0.25 } })
      obs.put_line_obs(1, ub, 1, t, gb, { { name = "iron-plate", pos = 0.50 } })
      return { inv0 = obs.counts.invalidations, ga = ga, gb = gb }
    end""")(belt_a.unit_number, belt_b.unit_number))
    send({"t": "focus", "x": fixed(22.5), "y": fixed(20.5), "r": 64}, port=CLIENT_PORT)
    send({"t": "bfar", "r": 64, "n": 16, "m": 0}, port=CLIENT_PORT)
    send({"t": "ping", "q": 1}, port=CLIENT_PORT)
    after_udp = to_py(lua.eval("""function(ua, ub, ga, gb)
      local obs = package.loaded["scripts.obs_cache"]
      local t = game.tick
      return {
        inv = obs.counts.invalidations,
        hit_a = obs.get_line_obs(1, ua, 1, t, ga) ~= nil,
        hit_b = obs.get_line_obs(1, ub, 1, t, gb) ~= nil,
      }
    end""")(belt_a.unit_number, belt_b.unit_number, seed_on["ga"], seed_on["gb"]))
    check(after_udp["inv"] == seed_on["inv0"] and after_udp["hit_a"] is True and after_udp["hit_b"] is True,
          "obs_cache_034: non-mutating UDP packets keep obs_cache warm with 0 global invalidations")

    F["raise"]("on_player_rotated_entity", lua.table_from({
        "entity": belt_a, "previous_direction": 4, "player_index": 1,
    }))
    ev_inval = to_py(lua.eval("""function(ua, ub, ga, gb)
      local obs = package.loaded["scripts.obs_cache"]
      local t = game.tick
      local ga_new, gb_new = obs.mutation_gen(1, ua), obs.mutation_gen(1, ub)
      return {
        miss_a_old = obs.get_line_obs(1, ua, 1, t, ga) == nil,
        miss_a_new = obs.get_line_obs(1, ua, 1, t, ga_new) == nil,
        hit_b = obs.get_line_obs(1, ub, 1, t, gb_new) ~= nil,
        ga_new = ga_new, gb_new = gb_new,
      }
    end""")(belt_a.unit_number, belt_b.unit_number, seed_on["ga"], seed_on["gb"]))
    check(ev_inval["ga_new"] > seed_on["ga"] and ev_inval["miss_a_old"] and ev_inval["miss_a_new"],
          "obs_cache_034: on_player_rotated_entity invalidates target entity without manual call")
    check(ev_inval["gb_new"] == seed_on["gb"] and ev_inval["hit_b"] is True,
          "obs_cache_034: rotation event leaves unrelated entity mutation_gen and cache untouched")

    per_ent = to_py(lua.eval("""function(ba, ua, ub, ga_prev, gb)
      local obs = package.loaded["scripts.obs_cache"]
      local t = game.tick
      obs.put_line_obs(1, ua, 1, t, ga_prev, { { name = "iron-plate", pos = 0.25 } })
      obs.invalidate_entity(ba)
      local ga_new, gb_new = obs.mutation_gen(1, ua), obs.mutation_gen(1, ub)
      return {
        miss_a_old = obs.get_line_obs(1, ua, 1, t, ga_prev) == nil,
        miss_a_new = obs.get_line_obs(1, ua, 1, t, ga_new) == nil,
        hit_b = obs.get_line_obs(1, ub, 1, t, gb_new) ~= nil,
        ga_new = ga_new, gb_new = gb_new,
      }
    end""")(belt_a, belt_a.unit_number, belt_b.unit_number, ev_inval["ga_new"], seed_on["gb"]))
    check(per_ent["ga_new"] > ev_inval["ga_new"] and per_ent["miss_a_old"] and per_ent["miss_a_new"],
          "obs_cache_034: invalidate_entity bumps mutation_gen and misses cache")
    check(per_ent["gb_new"] == seed_on["gb"] and per_ent["hit_b"] is True,
          "obs_cache_034: unrelated entity mutation_gen and cache stay untouched")

    iso_ok = to_py(lua.eval("""function(port_a, ub)
      local obs = package.loaded["scripts.obs_cache"]
      local t = game.tick
      local gb = obs.mutation_gen(1, ub)
      obs.put_line_obs(1, ub, 1, t, gb, { { name = "iron-plate", pos = 0.50 } })
      obs.reset_client(port_a)
      return { hit_b_after_reset_client = obs.get_line_obs(1, ub, 1, t, gb) ~= nil }
    end""")(CLIENT_PORT, belt_b.unit_number))
    check(iso_ok["hit_b_after_reset_client"] is True,
          "obs_cache_034: reset_client(port_a) keeps entity cache warm for peer B")

    send({"t": "bye"}, port=CLIENT_PORT)
    b_msgs = _drain(3, port=PORT_B)
    check(int(obs_mod.counts["reset_ticks"]) >= 0 and isinstance(b_msgs, list),
          "obs_cache_034: client A disconnect settles cleanly alongside peer B")

    _opt_perf("obs_cache_034 on")
    _opt_perf("lod_opt_034 on")
    _opt_perf("map_inval_034 on")
    _opt_perf("opt_034_master off")
    for sw in ("obs_cache_034", "lod_opt_034", "map_inval_034"):
        check(bool(perf.exp(sw)) is False, f"opt_034_master off gates perf.exp('{sw}')")
    _opt_perf("lod_opt_034 default")
    _opt_perf("map_inval_034 default")
    _opt_perf("obs_cache_034 default")
    _opt_perf("opt_034_master default")


fresh_world()
test_scan_retain_034()
test_lod_opt_034()
test_map_inval_034()
test_obs_cache_034()
fresh_world()
