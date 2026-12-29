# Bridge test slice 20_belt_graph_sleep.py
# Verifies drift_ins_quiet, splitter_tier distance tiering, and per-step dc_cache_hits:
#   1) ins_driven belt grows br.qw under drift_ins_quiet when untouched and resets when woken,
#      and drift_ins_quiet = false preserves legacy behavior.
#   2) splitter_tier ON: far splitter (> splitter_near) increments splitter_tier_skips on off-rounds
#      and skips sh/sx; near splitter (<= splitter_near) checks every round and emits sh/sx.
#   3) splitter_tier OFF: restores legacy behavior (splitter_tier_skips == 0, far splitter emits sh/sx).
#   4) dc_cache_hits > 0 when a near splitter triggers both front_moved and emit_hints on the same tick.


def test_belt_graph_sleep():
    bgs_bs = g.package.loaded["scripts.belt_sim"]
    bgs_opts = g.package.loaded["scripts.belt_sim_options"]
    bgs_watch = g.package.loaded["scripts.belt_sim_watch"]

    saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
    saved_bud = int(g.storage.f3d.bud.limit)
    saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)
    saved_detail_i = int(g.settings["global"]["f3d-detail-interval"].value)
    saved_pc_every = bgs_bs.pc_every
    saved_quiet_ticks = bgs_bs.quiet_ticks
    saved_quiet_after = bgs_bs.quiet_after
    ents = []

    def bgs_tick(n=1):
        for _ in range(n):
            if int(g.game.tick) % 200 == 0:
                send({"t": "hello", "v": 1, "sid": "bgs1", "w": 1, "z": 1, "bl": 1, "bs": 1})
            tick(1)

    def bgs_sync(n=0):
        if n > 0:
            bgs_tick(n)
        st = g.storage.f3d.bs
        while st is not None and st.round is not None:
            bgs_tick(1)

    bx0, by0 = 9400.5, 9400.5
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    g.storage.f3d_bs = None
    bgs_opts.read_options()

    send({"t": "bye"})
    tick(1)
    take()
    send({"t": "hello", "v": 1, "sid": "bgs1", "w": 0, "z": 1, "bl": 1, "bs": 1})
    send({"t": "focus", "x": fixed(bx0), "y": fixed(by0), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    send({"t": "budget", "u": 300})
    send({"t": "rate", "l": 0})
    bgs_bs.reset()

    # Option registration & defaults (`drift_ins_quiet`, `splitter_tier`, `splitter_near`, `splitter_far_skip`).
    check(bool(bgs_opts.OPTIONS["drift_ins_quiet"]) is True,
          "belt_sim_options: drift_ins_quiet defaults to true")
    check(bool(bgs_opts.OPTIONS["splitter_tier"]) is True
          and int(bgs_opts.OPTIONS["splitter_near"]) == 56
          and int(bgs_opts.OPTIONS["splitter_far_skip"]) == 3,
          "belt_sim_options: splitter_tier=true, splitter_near=56, splitter_far_skip=3 defaults")
    check(bgs_opts.OPTIONS["actor_sleep_ext"] is None and bgs_opts.OPTIONS["splitter_upstream_sleep"] is None,
          "belt_sim_options: actor_sleep_ext and splitter_upstream_sleep are removed")
    opts_text = str(bgs_bs.option_command("")[1])
    check("drift_ins_quiet on" in opts_text and "splitter_tier on" in opts_text
          and "splitter_near 56" in opts_text and "splitter_far_skip 3" in opts_text
          and "actor_sleep_ext" not in opts_text and "splitter_upstream_sleep" not in opts_text,
          "/f3d-bs lists drift_ins_quiet on, splitter_tier on, splitter_near 56, splitter_far_skip 3")

    # 1) Strategy 3B (drift_ins_quiet): ins_driven drop belt grows br.qw when untouched, skips via quiet_due,
    # and resets br.qw / br.ql when woken by inserter put (event_belt).
    b_drop = spawn("transport-belt", bx0 - 4, by0 + 2, force="player", direction=4)
    ins_dr = spawn("inserter", bx0 - 4, by0 + 1, force="player")
    ins_dr.drop_target = b_drop
    ents.extend([b_drop, ins_dr])
    for e in (b_drop, ins_dr):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    u_drop = int(b_drop.unit_number)

    bgs_bs.pc_every = 1
    bgs_bs.option_command("quiet_pc_max 200")
    bgs_sync(12)
    take()
    bs_st = g.storage.f3d.bs
    rec_drop = bs_st.belts[u_drop]
    check(bool(rec_drop[16]) is True and int(rec_drop[11] or 0) == 1,
          f"3B setup: drop belt is ins_driven (rec[16]={rec_drop[16]}, rec[11]={rec_drop[11]})")

    pcq0 = int(bgs_bs.counts.pc_quiet or 0)
    for _ in range(10):
        bgs_tick(6)
        take()
    pcq1 = int(bgs_bs.counts.pc_quiet or 0)
    qw_grown = rec_drop.qw
    check(qw_grown is not None and int(qw_grown) > 0 and pcq1 > pcq0,
          f"3B drift_ins_quiet: untouched ins_driven belt grows br.qw={qw_grown} and skips via quiet_due (pc_quiet {pcq0}->{pcq1})")

    # Now inserter puts an item onto b_drop -> event_belt -> wake resets qw and ql to nil!
    F.set_hand(ins_dr, bx0 - 4, by0 + 1.5, "iron-plate")
    bgs_tick(6)
    take()
    F.set_hand(ins_dr, bx0 - 4, by0 + 2.0, None)
    F.put_on_belt(b_drop, 1, "iron-plate", 0.5, 20301)
    bgs_tick(6)
    take()
    check(rec_drop.qw is None and rec_drop.ql is None,
          f"3B drift_ins_quiet: inserter put wakes ins_driven belt and resets qw={rec_drop.qw}, ql={rec_drop.ql}")

    # Legacy preservation: drift_ins_quiet = false.
    bgs_bs.option_command("drift_ins_quiet off")
    F.move_on_belt(b_drop, 1, 20301, None)
    bgs_tick(12)
    take()
    rec_drop.qw, rec_drop.ql = None, None
    drop_pc_key = u_drop * 8 + 1
    drop_pc_hits = 0
    for _ in range(6):
        bgs_tick(6)
        for m in of_type(take(), "bs"):
            pc_arr = m.get("pc", [])
            if any(pc_arr[i] == drop_pc_key for i in range(0, len(pc_arr), 5)):
                drop_pc_hits += 1
    check(rec_drop.qw is None and rec_drop.ql is None and drop_pc_hits >= 4,
          f"legacy drift_ins_quiet=false: ins_driven belt does not set qw/ql and drift-checks every turn (qw={rec_drop.qw}, ql={rec_drop.ql}, hits={drop_pc_hits}/6)")
    bgs_bs.option_command("drift_ins_quiet default")

    # 2) Splitter Distance Tiering (splitter_tier) + per-step get_detailed_contents() cache (dc_cache_hits).
    bgs_bs.option_command("splitter_near 16")
    # (Off: id_handles asks the front item itself, dc_lean answers from the tick's cache: neither comes to the step's own.)
    bgs_bs.option_command("id_handles off")
    bgs_bs.option_command("dc_lean off")
    sp_near = spawn("splitter", bx0 + 2, by0, force="player", direction=4, lines=8)
    sp_far = spawn("splitter", bx0 + 24, by0, force="player", direction=4, lines=8)
    ents.extend([sp_near, sp_far])
    for e in (sp_near, sp_far):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    u_near = int(sp_near.unit_number)
    u_far = int(sp_far.unit_number)

    # Steady front item on input lane 1 triggers hold_inputs/front_moved on near splitter;
    # moving item on output lane 5 triggers emit_hints (sx) on near splitter.
    F.put_on_belt(sp_near, 1, "iron-plate", 0.125, 20500)
    F.put_on_belt(sp_near, 5, "copper-plate", 0.5, 20501)
    F.put_on_belt(sp_far, 1, "iron-plate", 0.125, 20600)
    F.put_on_belt(sp_far, 5, "copper-plate", 0.5, 20601)
    bgs_sync(18)
    take()

    bgs_bs.quiet_ticks = 0
    skips0 = int(bgs_bs.counts.splitter_tier_skips or 0)
    dc0 = int(bgs_bs.counts.dc_cache_hits or 0)
    near_sh_on, far_sh_on = 0, 0
    near_sx_on, far_sx_on = 0, 0
    near_key1 = u_near * 8 + 1
    far_key1 = u_far * 8 + 1
    far_keys = {u_far * 8 + ln for ln in range(1, 5)}

    for step_i in range(6):
        pos = 0.4 if step_i % 2 == 0 else 0.5
        F.move_on_belt(sp_near, 5, 20501, pos)
        F.move_on_belt(sp_far, 5, 20601, pos)
        bgs_sync(6)
        for m in of_type(take(), "bs"):
            sh_arr = m.get("sh", [])
            for idx in range(0, len(sh_arr), 2):
                k_sh = sh_arr[idx]
                if k_sh == near_key1:
                    near_sh_on += 1
                elif k_sh in far_keys:
                    far_sh_on += 1
            sx_arr = m.get("sx", [])
            for idx in range(0, len(sx_arr), 7):
                u_sx = sx_arr[idx]
                if u_sx == u_near:
                    near_sx_on += 1
                elif u_sx == u_far:
                    far_sx_on += 1

    skips1 = int(bgs_bs.counts.splitter_tier_skips or 0)
    dc1 = int(bgs_bs.counts.dc_cache_hits or 0)
    check(skips1 > skips0 and far_sh_on == 0 and far_sx_on == 0,
          f"splitter_tier ON (far): increments splitter_tier_skips ({skips0}->{skips1}) and skips sh/sx (sh={far_sh_on}, sx={far_sx_on})")
    check(near_sh_on >= 4 and near_sx_on >= 4,
          f"splitter_tier ON (near): checks every round and emits sh={near_sh_on}, sx={near_sx_on}")
    check(dc1 > dc0,
          f"dc_cache_hits increments when near splitter triggers front_moved and emit_hints on same tick ({dc0}->{dc1})")
    bgs_bs.option_command("id_handles default")
    bgs_bs.option_command("dc_lean default")

    # step_dc off: no cached reads, the near splitter still sends its holds and hints.
    bgs_bs.option_command("step_dc off")
    dc_off0 = int(bgs_bs.counts.dc_cache_hits or 0)
    near_sh_dc, near_sx_dc = 0, 0
    for step_i in range(6):
        pos = 0.4 if step_i % 2 == 0 else 0.5
        F.move_on_belt(sp_near, 5, 20501, pos)
        bgs_sync(6)
        for m in of_type(take(), "bs"):
            sh_arr = m.get("sh", [])
            near_sh_dc += sum(1 for idx in range(0, len(sh_arr), 2) if sh_arr[idx] == near_key1)
            sx_arr = m.get("sx", [])
            near_sx_dc += sum(1 for idx in range(0, len(sx_arr), 7) if sx_arr[idx] == u_near)
    dc_off1 = int(bgs_bs.counts.dc_cache_hits or 0)
    check(dc_off1 == dc_off0 and near_sh_dc >= 4 and near_sx_dc >= 4,
          f"step_dc off: no cache hits ({dc_off0}->{dc_off1}), near splitter still emits sh={near_sh_dc}, sx={near_sx_dc}")
    bgs_bs.option_command("step_dc on")

    # 3) splitter_tier OFF restores legacy behavior (splitter_tier_skips == 0, far splitter emits sh/sx).
    bgs_bs.option_command("splitter_tier off")
    skips_off0 = int(bgs_bs.counts.splitter_tier_skips or 0)
    far_sh_off, far_sx_off = 0, 0
    for step_i in range(6):
        pos = 0.4 if step_i % 2 == 0 else 0.5
        F.move_on_belt(sp_far, 5, 20601, pos)
        bgs_sync(6)
        for m in of_type(take(), "bs"):
            sh_arr = m.get("sh", [])
            for idx in range(0, len(sh_arr), 2):
                if sh_arr[idx] == far_key1:
                    far_sh_off += 1
            sx_arr = m.get("sx", [])
            for idx in range(0, len(sx_arr), 7):
                if sx_arr[idx] == u_far:
                    far_sx_off += 1
    skips_off1 = int(bgs_bs.counts.splitter_tier_skips or 0)
    check(skips_off1 == skips_off0 and far_sh_off >= 4 and far_sx_off >= 4,
          f"splitter_tier OFF: splitter_tier_skips stays flat ({skips_off0}->{skips_off1}) and far splitter emits sh={far_sh_off}, sx={far_sx_off}")
    bgs_bs.option_command("splitter_tier default")
    bgs_bs.option_command("splitter_near default")
    bgs_bs.quiet_ticks = saved_quiet_ticks

    # Cleanup & restore.
    for e in ents:
        if e.valid:
            e.destroy()
    send({"t": "bye"})
    tick(1)
    take()
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1, "b": 1, "bs": 1})
    send({"t": "rate", "l": 0})
    send({"t": "budget", "u": saved_bud})
    send({"t": "focus", "x": fixed(saved_focus[0]), "y": fixed(saved_focus[1]), "r": saved_focus[2]})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": saved_detail_r})
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": saved_detail_i})
    bgs_bs.pc_every = saved_pc_every
    bgs_bs.quiet_ticks = saved_quiet_ticks
    bgs_bs.quiet_after = saved_quiet_after
    g.storage.f3d_bs = None
    bgs_opts.read_options()
    bgs_bs.reset()
    tick(2)
    take()


test_belt_graph_sleep()
