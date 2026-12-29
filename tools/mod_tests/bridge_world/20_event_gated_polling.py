# Bridge test slice 20_event_gated_polling.py
# Verifies /f3d-perf event_gate across trains, inventory, logistics, ground_items, shots, pollution, and planets:
# 1) trains.on_train_changed_state bumps trains_ver and wakes stationary train poll backoff;
# 2) inventory fast-path skips slot_list/planner_icons/filter_list when unchanged & dirty clears,
#    catches headless craft/pickup/insert changes + 120t safety sweep;
# 3) logistics on_entity_logistic_slot_changed + ln idle backoff (60 -> 180t);
# 4) ground_items skips redundant item-entity searches when clean and wakes on drop/death/pickup/focus move;
# 5) /f3d-perf event_gate off restores original polling;
# 6) shots peaceful backoff (60t flying/ground), shots.wake() & combat.on_damaged snap back to 2t, off restores 6t/15t;
# 7) pollution numeric chunk keys (incl. negative coords), flat sw.list, 240t sweep & reuse, off restores 60t;
# 8) planets seg 120t idle / 2t busy, pg/sp empty cache & on_tower_planted_seed clear, off restores 2t;
# 9) event_gate_exact: what no event announces is told at the gate-off cadence, unchanged lists are not sent.


def test_event_gated_polling():
    fresh_world()
    send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})
    tick(10)
    take()

    eg_perf = g.package.loaded["scripts.perf"]
    eg_inv = g.package.loaded["scripts.inventory"]
    eg_log = g.package.loaded["scripts.logistics"]
    eg_gi = g.package.loaded["scripts.ground_items"]
    eg_puppet = g.storage.f3d.puppet

    check(bool(eg_perf.on("event_gate")) is True, "event_gate: on by default")
    check("event_gate on" in str(eg_perf.command("")[1]), "event_gate: listed in /f3d-perf output")

    # --- 1. trains: on_train_changed_state bumps trains_ver & wakes stationary backoff (120 -> 30) ---
    loco = spawn("locomotive", 10.5, 10.5, force="player")
    F["raise"]("script_raised_built", lua.table_from({"entity": loco}))
    send({"t": "focus", "x": fixed(10.5), "y": fixed(10.5), "r": 48})
    train = loco.train
    check(train is not None, "event_gate trains: spawned locomotive has a train")
    tick(35)
    tr0 = of_type(take(), "tr")
    check(len(tr0) >= 1 and any(r[0] == train.id for m in tr0 for r in m["l"]),
          f"event_gate trains: initial tr sent: {tr0}")

    # Wait past IDLE_DELAY (120t) with speed == 0, then align to a 60t window off phase 37 mod 120.
    tick(130)
    while int(g.game.tick) % 120 != 40:
        tick(1)
    take()
    tick(60)  # ticks 41..100: crosses two 30t phases (67, 97) and zero 120t phase (37)
    check(len(of_type(take(), "tr")) == 0,
          "event_gate trains: stationary train backs off from 30t to 120t")
    loco.set_driver(eg_puppet)
    tick(35)
    check(len(of_type(take(), "tr")) >= 1, "event_gate trains: no backoff while the player is in a train")
    loco.set_driver(None)
    send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})  # (a client silent for 600 ticks is gone, and the rounds below with it)
    tick(130)
    take()

    v0 = int(g.storage.f3d.trains_ver or 0)
    F["raise"]("on_train_changed_state", lua.table_from({"train": train}))
    check(int(g.storage.f3d.trains_ver or 0) == v0 + 1 and bool(g.storage.f3d.trains_dirty) is True,
          "event_gate trains: on_train_changed_state bumps trains_ver and sets trains_dirty")
    tick(35)
    tr_wake = of_type(take(), "tr")
    check(len(tr_wake) >= 1 and g.storage.f3d.trains_dirty is None,
          f"event_gate trains: wakes immediately to 30t cadence on event and clears trains_dirty: {tr_wake}")

    # Leaving a stop near the focus goes out on the next tick, far away it waits its turn (the wagon doors go by it).
    wait_station = int(g.defines.train_state.wait_station)
    F["raise"]("on_train_changed_state", lua.table_from({"train": train, "old_state": wait_station}))
    tick(1)
    check(len(of_type(take(), "tr")) == 1, "a train leaving a stop near the focus is sent at once")
    send({"t": "focus", "x": fixed(500.5), "y": fixed(500.5), "r": 48})
    tick(2)
    F["raise"]("on_train_changed_state", lua.table_from({"train": train, "old_state": wait_station}))
    check(g.storage.f3d.trains_now is None, "one far from the focus isn't hurried")
    send({"t": "focus", "x": fixed(10.5), "y": fixed(10.5), "r": 48})
    tick(35)
    take()

    # --- 2. inventory: fast-path skips slot_list/planner_icons/filter_list, catches headless + 120t sweep ---
    lua.execute("""
    eg_slot_list_calls = 0
    local sc = package.loaded["scripts.screens"]
    eg_orig_sl = sc.slot_list
    sc.slot_list = function(inv)
      eg_slot_list_calls = eg_slot_list_calls + 1
      return eg_orig_sl(inv)
    end
    """)
    try:
        tick(20)
        while int(g.game.tick) - int(g.storage.f3d.inv_filter_tick) > 20:  # (the filters' own round of 120 ticks, not in between)
            tick(1)
        take()
        sl0 = int(g.eg_slot_list_calls)
        fs0 = int(eg_inv.counts.fast_skips)
        pr0 = int(eg_inv.counts.planner_reads)
        fr0 = int(eg_inv.counts.filter_reads)

        tick(50)
        check(int(g.eg_slot_list_calls) == sl0
              and int(eg_inv.counts.planner_reads) == pr0
              and int(eg_inv.counts.filter_reads) == fr0
              and int(eg_inv.counts.fast_skips) >= fs0 + 4,
              f"event_gate inv: fast-path skips slot_list/planner/filter when unchanged "
              f"(sl {sl0}->{g.eg_slot_list_calls}, skips {fs0}->{eg_inv.counts.fast_skips})")

        # Player inventory event sets inv_dirty and clears on next scan, while keeping main planner/filter cached.
        F["raise"]("on_player_main_inventory_changed", lua.table_from({"player_index": 1}))
        check(bool(g.storage.f3d.inv_dirty) is True, "event_gate inv: event sets inv_dirty")
        tick(10)
        check(g.storage.f3d.inv_dirty is None
              and int(g.eg_slot_list_calls) > sl0
              and int(eg_inv.counts.planner_reads) == pr0
              and int(eg_inv.counts.filter_reads) == fr0,
              "event_gate inv: dirty triggers slot_list & clears, planner_icons & filter_list remain cached")

        # Headless direct inventory insert (no event) caught by fast total-count signature + planner_icons runs.
        pr1 = int(eg_inv.counts.planner_reads)
        eg_puppet.insert(lua.table_from({"name": "iron-plate", "count": 4}))
        tick(10)
        sl_msgs = of_type(take(), "slots")
        check(len(sl_msgs) >= 1 and int(eg_inv.counts.planner_reads) == pr1 + 1,
              f"event_gate inv: fast_sig detects headless insert and re-reads planner_icons: {len(sl_msgs)}")

        # Headless craft marks dirty, and finishing a craft triggers record_crafts -> mark_dirty + slots update.
        send({"t": "craft", "recipe": "iron-gear-wheel", "n": 1})
        tick(2)
        check(bool(g.storage.f3d.inv_dirty) is True, "event_gate inv: headless craft marks inv_dirty")
        eg_puppet.cancel_crafting(lua.table_from({"index": 1, "count": 1}))
        eg_puppet.insert(lua.table_from({"name": "iron-gear-wheel", "count": 1}))
        tick(10)
        check(eg_puppet.get_main_inventory().get_item_count("iron-gear-wheel") >= 1
              and any(of_type(take(), "slots")),
              "event_gate inv: headless craft finishes and updates inventory")

        # Headless pickup catches ground item without player event.
        eg_drop = spawn("item-on-ground", eg_puppet.position.x + 0.5, eg_puppet.position.y,
                        stack={"name": "copper-plate", "count": 1})
        send({"t": "pickup"})
        tick(15)
        send({"t": "pickup_stop"})
        tick(10)
        check(not eg_drop.valid and any(of_type(take(), "slots")),
              "event_gate inv: headless pickup updates slots")

        # 120t safety sweep runs full send_slots + filter_list even while fast_sig matches.
        send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})
        tick(20)
        take()
        sl_pre = int(g.eg_slot_list_calls)
        fr_pre = int(eg_inv.counts.filter_reads)
        tick(130)
        check(int(g.eg_slot_list_calls) == sl_pre + 5 and int(eg_inv.counts.filter_reads) == fr_pre + 1,
              f"event_gate inv: 120t safety sweep refreshes full slots and filters "
              f"(sl {sl_pre}->{g.eg_slot_list_calls}, fr {fr_pre}->{eg_inv.counts.filter_reads})")

        # --- 3. logistics: on_entity_logistic_slot_changed + ln idle backoff ---
        send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})
        g.game.forces.player.character_logistic_requests = True
        tick(35)
        take()
        cc0 = int(eg_log.counts.clog_checks)
        cs0 = int(eg_log.counts.clog_skips)
        tick(90)
        check(int(eg_log.counts.clog_checks) == cc0 and int(eg_log.counts.clog_skips) >= cs0 + 2,
              f"event_gate logistics: clog skips when clean (<300t): checks {cc0}->{eg_log.counts.clog_checks}")

        F["raise"]("on_entity_logistic_slot_changed", lua.table_from({"entity": eg_puppet}))
        check(bool(g.storage.f3d.clog_dirty) is True,
              "event_gate logistics: on_entity_logistic_slot_changed sets clog_dirty")
        tick(30)
        check(int(eg_log.counts.clog_checks) == cc0 + 1 and g.storage.f3d.clog_dirty is None,
              "event_gate logistics: clog_dirty runs send_character on next 30t and clears")

        # ln backs off from 60t to 180t while character moves < 1 tile and 0 active bots.
        lc_wait = int(eg_log.counts.ln_checks)
        while int(eg_log.counts.ln_checks) == lc_wait:
            tick(1)
        take()
        lc0 = int(eg_log.counts.ln_checks)
        ls0 = int(eg_log.counts.ln_skips)
        tick(120)
        check(int(eg_log.counts.ln_checks) == lc0 and int(eg_log.counts.ln_skips) == ls0 + 2
              and len(of_type(take(), "ln")) == 0,
              f"event_gate logistics: ln backs off to 180t when idle (checks {lc0}->{eg_log.counts.ln_checks}, skips {ls0}->{eg_log.counts.ln_skips})")
        tick(60)
        check(int(eg_log.counts.ln_checks) == lc0 + 1 and len(of_type(take(), "ln")) == 1,
              "event_gate logistics: ln runs on 180t sweep")
        eg_puppet.teleport(lua.table_from({"x": eg_puppet.position.x + 3, "y": eg_puppet.position.y}))
        tick(60)
        check(int(eg_log.counts.ln_checks) == lc0 + 2,
              "event_gate logistics: moving >= 1 tile wakes ln on next 60t tick")

        # --- 4. ground_items: skips item-entity searches when clean, wakes on drop/death/pickup/focus move ---
        send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})
        lua.execute("""
        eg_item_entity_queries = 0
        local sf = F.surface
        eg_orig_find = sf.find_entities_filtered
        sf.find_entities_filtered = function(q)
          if q and q.type == "item-entity" then
            eg_item_entity_queries = eg_item_entity_queries + 1
          end
          return eg_orig_find(q)
        end
        """)
        try:
            tick(35)
            take()
            gs0 = int(eg_gi.counts.scans)
            gsk0 = int(eg_gi.counts.skips)
            ie0 = int(g.eg_item_entity_queries)

            tick(90)
            check(int(eg_gi.counts.scans) == gs0
                  and int(g.eg_item_entity_queries) == ie0
                  and int(eg_gi.counts.skips) >= gsk0 + 2
                  and len(of_type(take(), "gi")) == 0,
                  f"event_gate gi: skips redundant item-entity scans when clean "
                  f"(scans {gs0}->{eg_gi.counts.scans}, ie {ie0}->{g.eg_item_entity_queries})")

            # Wake on on_player_dropped_item
            F["raise"]("on_player_dropped_item", lua.table_from({"player_index": 1}))
            check(bool(g.storage.f3d.gi_dirty) is True, "event_gate gi: drop event sets gi_dirty")
            tick(36)
            check(int(eg_gi.counts.scans) == gs0 + 1 and g.storage.f3d.gi_dirty is None,
                  f"event_gate gi: wakes on drop event ({gs0}->{eg_gi.counts.scans})")

            # Wake on headless drop command
            eg_puppet.insert(lua.table_from({"name": "iron-plate", "count": 2}))
            send({"t": "drop", "item": "iron-plate", "x": fixed(eg_puppet.position.x + 1), "y": fixed(eg_puppet.position.y)})
            tick(1)
            check(bool(g.storage.f3d.gi_dirty) is True, "event_gate gi: headless drop sets gi_dirty")
            tick(36)
            check(int(eg_gi.counts.scans) == gs0 + 2 and g.storage.f3d.gi_dirty is None,
                  f"event_gate gi: wakes on headless drop command ({gs0 + 1}->{eg_gi.counts.scans})")

            # Wake on on_entity_died
            chest = spawn("wooden-chest", eg_puppet.position.x + 2, eg_puppet.position.y, force="player")
            F["raise"]("on_entity_died", lua.table_from({"entity": chest}))
            chest.destroy()
            check(bool(g.storage.f3d.gi_dirty) is True, "event_gate gi: on_entity_died sets gi_dirty")
            tick(36)
            check(int(eg_gi.counts.scans) == gs0 + 3 and g.storage.f3d.gi_dirty is None,
                  f"event_gate gi: wakes on entity death ({gs0 + 2}->{eg_gi.counts.scans})")

            # Wake on pickup active
            send({"t": "pickup"})
            tick(15)
            check(int(eg_gi.counts.scans) > gs0 + 3, "event_gate gi: scans while pickup active")
            send({"t": "pickup_stop"})
            tick(36)

            # Wake on focus move > 2 tiles
            gs_fm = int(eg_gi.counts.scans)
            send({"t": "focus", "x": fixed(eg_puppet.position.x + 12), "y": fixed(eg_puppet.position.y), "r": 48})
            tick(36)
            check(int(eg_gi.counts.scans) == gs_fm + 1,
                  f"event_gate gi: wakes when focus moves > 2 tiles ({gs_fm}->{eg_gi.counts.scans})")

            # --- 5. /f3d-perf event_gate off restores original polling ---
            send({"t": "hello", "v": 1, "sid": "eg1", "w": 1})
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate off"}))
            check(bool(eg_perf.on("event_gate")) is False, "/f3d-perf event_gate off disables switch")
            # Advance past trains' 120t window too so trains is verified at 30t cadence
            tick(130)
            take()
            sl_off = int(g.eg_slot_list_calls)
            gs_off = int(eg_gi.counts.scans)
            cc_off = int(eg_log.counts.clog_checks)
            lc_off = int(eg_log.counts.ln_checks)

            tick(125)
            tr_off = of_type(take(), "tr")
            check(len(tr_off) >= 3
                  and int(g.eg_slot_list_calls) > sl_off + 30
                  and int(eg_log.counts.clog_checks) >= cc_off + 3
                  and int(eg_log.counts.ln_checks) >= lc_off + 2
                  and int(eg_gi.counts.scans) >= gs_off + 3,
                  f"event_gate off: restores original polling "
                  f"(tr={len(tr_off)}, sl={int(g.eg_slot_list_calls) - sl_off}, "
                  f"clog={int(eg_log.counts.clog_checks) - cc_off}, "
                  f"ln={int(eg_log.counts.ln_checks) - lc_off}, "
                  f"gi={int(eg_gi.counts.scans) - gs_off})")
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate default"}))
            check(bool(eg_perf.on("event_gate")) is True, "/f3d-perf event_gate default restores on")
        finally:
            lua.execute("F.surface.find_entities_filtered = eg_orig_find")
    finally:
        lua.execute('package.loaded["scripts.screens"].slot_list = eg_orig_sl')


test_event_gated_polling()


def test_event_gate_expansion():
    fresh_world()
    send({"t": "hello", "v": 1, "sid": "eg2", "w": 1})
    tick(10)
    take()

    eg_perf = g.package.loaded["scripts.perf"]
    eg_shots = g.package.loaded["scripts.shots"]
    eg_pol = g.package.loaded["scripts.pollution"]
    eg_planets = g.package.loaded["scripts.planets"]
    eg_puppet = g.storage.f3d.puppet
    px, py = float(eg_puppet.position.x), float(eg_puppet.position.y)
    send({"t": "focus", "x": fixed(px), "y": fixed(py), "r": 48})

    # --- 6. shots: peaceful backoff stretches flying/ground scans to 60t, wake/combat snaps back to 2t ---
    lua.execute("""
    eg_pj_queries = 0
    eg_gf_queries = 0
    eg_plant_queries = 0
    eg_spawner_queries = 0
    local sf = F.surface
    eg_exp_orig_find = sf.find_entities_filtered
    sf.find_entities_filtered = function(q)
      if q then
        if type(q.type) == "table" then
          local t1 = q.type[1]
          if t1 == "projectile" then
            eg_pj_queries = eg_pj_queries + 1
          elseif t1 == "fire" then
            eg_gf_queries = eg_gf_queries + 1
          end
        elseif q.type == "plant" then
          eg_plant_queries = eg_plant_queries + 1
        elseif q.type == "unit-spawner" then
          eg_spawner_queries = eg_spawner_queries + 1
        end
      end
      return eg_exp_orig_find(q)
    end
    """)
    try:
        tick(65)
        while int(g.game.tick) % 60 != 1:
            tick(1)
        pj0, gf0 = int(g.eg_pj_queries), int(g.eg_gf_queries)
        tick(58)
        check(int(g.eg_pj_queries) == pj0 and int(g.eg_gf_queries) == gf0,
              f"event_gate shots: peaceful backoff stretches flying & ground scans to 60t "
              f"(pj {pj0}->{g.eg_pj_queries}, gf {gf0}->{g.eg_gf_queries})")
        tick(2)
        check(int(g.eg_pj_queries) == pj0 + 1 and int(g.eg_gf_queries) == gf0 + 1,
              f"event_gate shots: flying & ground scans run at 60t boundary "
              f"(pj {pj0}->{g.eg_pj_queries}, gf {gf0}->{g.eg_gf_queries})")

        # shots.wake() snaps flying scan back to 2-tick cadence
        eg_shots.wake()
        pj_w = int(g.eg_pj_queries)
        tick(2)
        check(int(g.eg_pj_queries) == pj_w + 1,
              f"event_gate shots: shots.wake() snaps back to 2t scan ({pj_w}->{g.eg_pj_queries})")

        # combat.on_damaged near focus wakes shots back to 2-tick cadence
        tick(65)
        while int(g.game.tick) % 60 != 1:
            tick(1)
        biter = spawn("small-biter", px + 4.0, py, force="enemy")
        try:
            pj_d = int(g.eg_pj_queries)
            F["raise"]("on_entity_damaged", lua.table_from({"entity": biter}))
            tick(2)
            check(int(g.eg_pj_queries) == pj_d + 1,
                  f"event_gate shots: combat.on_damaged snaps back to 2t scan ({pj_d}->{g.eg_pj_queries})")
        finally:
            biter.destroy()

        # event_gate off restores 6t flying / 15t ground intervals
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate off"}))
        tick(65)
        while int(g.game.tick) % 60 != 1:
            tick(1)
        pj_off, gf_off = int(g.eg_pj_queries), int(g.eg_gf_queries)
        tick(30)
        check(int(g.eg_pj_queries) == pj_off + 5 and int(g.eg_gf_queries) == gf_off + 2,
              f"event_gate off shots: restores 6t flying and 15t ground intervals "
              f"(pj={int(g.eg_pj_queries) - pj_off}, gf={int(g.eg_gf_queries) - gf_off})")
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate default"}))

        # --- 7. pollution: numeric keys (incl. negative coords), flat sw.list, 240t sweep & reuse ---
        send({"t": "hello", "v": 1, "sid": "eg2", "w": 1})
        send({"t": "focus", "x": fixed(50 * 32 + 16), "y": fixed(50 * 32 + 16), "r": 48})
        lua.execute("""
        eg_pol_saved_chunks = game.surfaces[1].get_chunks
        eg_pol_saved_charted = F.charted
        eg_pol_get_chunks_calls = 0
        local c_list = { { x = -1, y = -2 }, { x = 50, y = 50 } }
        F.charted = { ["-1,-2"] = true, ["50,50"] = true }
        game.surfaces[1].get_chunks = function()
          eg_pol_get_chunks_calls = eg_pol_get_chunks_calls + 1
          local i = 0
          return function()
            i = i + 1
            return c_list[i]
          end
        end
        """)
        try:
            # (The list made anew, /f3d-perf pol_spread off; the sweep by the far view's list: 99_pollution_spread.py.)
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_spread off"}))
            eg_pol.reset()
            F.pollution = lua.table_from({"-1,-2": 180.0})
            tick(2)
            pols0 = of_type(take(), "pols")
            sw = g.storage.f3d.pol_sweep
            list_tick0 = int(sw.list_tick)
            neg_key = (-1 + 131072) * 262144 + (-2 + 131072)
            sw_list_vals = [int(v) for v in sw.list.values()]
            sent_keys_all_int = lua.eval("""function(t)
              for k in pairs(t) do
                if type(k) ~= "number" then return false end
              end
              return true
            end""")(sw.sent)
            check(pols0 and pols0[-1]["l"] == [-1, -2, 180]
                  and sw_list_vals == [-1, -2, 50, 50]
                  and bool(sent_keys_all_int) is True
                  and int(sw.sent[neg_key]) == 180
                  and int(g.eg_pol_get_chunks_calls) == 1,
                  f"event_gate pollution: flat sw.list and numeric chunk key for (-1,-2) work "
                  f"(list={sw_list_vals}, pols={pols0})")

            F.pollution["-1,-2"] = 0.0
            take()
            tick(120)
            check(len(of_type(take(), "pols")) == 0,
                  "event_gate pollution: 240t sweep interval skips 120t window")
            send({"t": "hello", "v": 1, "sid": "eg2", "w": 1})
            tick(125)
            pols_clr = of_type(take(), "pols")
            check(pols_clr and pols_clr[-1]["l"] == [-1, -2, 0]
                  and sw.sent[neg_key] is None
                  and int(sw.list_tick) == list_tick0,
                  f"event_gate pollution: clears on 240t sweep and reuses sw.list ({pols_clr}, list_tick={sw.list_tick} vs {list_tick0})")

            # event_gate off restores 60t sweep interval
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate off"}))
            eg_pol.reset()
            F.pollution["-1,-2"] = 90.0
            tick(2)
            take()
            F.pollution["-1,-2"] = 0.0
            tick(65)
            pols_off = of_type(take(), "pols")
            check(pols_off and pols_off[-1]["l"] == [-1, -2, 0],
                  f"event_gate off pollution: restores 60t sweep interval: {pols_off}")
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate default"}))
        finally:
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_spread default"}))
            F.pollution = lua.eval("{}")
            lua.execute("game.surfaces[1].get_chunks = eg_pol_saved_chunks; F.charted = eg_pol_saved_charted; eg_pol_saved_chunks = nil; eg_pol_saved_charted = nil")

        # --- 8. planets: seg 120t idle / 2t busy + event_gate off restores 2t; pg/sp empty cache ---
        send({"t": "hello", "v": 1, "sid": "eg2", "w": 1})
        send({"t": "focus", "x": fixed(px), "y": fixed(py), "r": 48})
        lua.execute("""
        eg_seg_queries = 0
        eg_orig_get_seg = F.surface.get_segmented_units
        F.surface.get_segmented_units = function()
          eg_seg_queries = eg_seg_queries + 1
          return eg_orig_get_seg()
        end
        """)
        try:
            F.surface.segmented = lua.table_from([])
            eg_planets.territories_soon()
            while int(g.game.tick) % 120 != 18:
                tick(1)
            sq0 = int(g.eg_seg_queries)
            tick(110)
            check(int(g.eg_seg_queries) == sq0,
                  f"event_gate planets seg: backs off to 120t when 0 segmented units on Nauvis ({sq0}->{g.eg_seg_queries})")
            tick(10)
            check(int(g.eg_seg_queries) == sq0 + 1,
                  f"event_gate planets seg: scans at 120t idle phase ({sq0}->{g.eg_seg_queries})")

            # When segmented units exist, seg snaps to 2-tick cadence
            F.add_segmented_unit(F.surface, "small-demolisher", "small-demolisher-segment",
                                 lua.table_from([lua.table_from([px + 4, py, 0.25])]))
            while int(g.game.tick) % 120 != 17:
                tick(1)
            tick(1)
            sq_busy = int(g.eg_seg_queries)
            tick(10)
            check(int(g.eg_seg_queries) == sq_busy + 5,
                  f"event_gate planets seg: runs at 2t when segmented units exist ({sq_busy}->{g.eg_seg_queries})")

            # event_gate off restores 2-tick cadence even with 0 segmented units
            send({"t": "hello", "v": 1, "sid": "eg2", "w": 1})
            F.surface.segmented = lua.table_from([])
            eg_planets.territories_soon()
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate off"}))
            sq_off = int(g.eg_seg_queries)
            tick(10)
            check(int(g.eg_seg_queries) == sq_off + 5,
                  f"event_gate off planets seg: restores 2t cadence ({sq_off}->{g.eg_seg_queries})")
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate default"}))

            # pg / sp empty cache skips repeat searches within 300t and clears pg on on_tower_planted_seed
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "life_sp on"}))  # (spawners: off without it)
            eg_planets.territories_soon()
            while int(g.game.tick) % 60 != 0:
                tick(1)
            tick(3)
            pq0, spq0 = int(g.eg_plant_queries), int(g.eg_spawner_queries)
            tick(65)
            check(int(g.eg_plant_queries) == pq0 and int(g.eg_spawner_queries) == spq0,
                  f"event_gate planets pg/sp: skips empty searches within 300t (pg={int(g.eg_plant_queries) - pq0}, sp={int(g.eg_spawner_queries) - spq0})")
            plant = spawn("yumako-tree", px + 4.5, py + 4.5, force="player", tick_grown=int(g.game.tick) + 300)
            try:
                F["raise"]("on_tower_planted_seed", lua.table_from({"plant": plant}))
                check(g.storage.f3d.planets_empty.pg is None and g.storage.f3d.planets_empty.sp is not None,
                      "event_gate planets pg: on_tower_planted_seed clears planets_empty.pg only")
            finally:
                plant.destroy()
        finally:
            F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "life_sp default"}))
            F.surface.segmented = lua.table_from([])
            lua.execute("F.surface.get_segmented_units = eg_orig_get_seg; eg_orig_get_seg = nil")
    finally:
        lua.execute("F.surface.find_entities_filtered = eg_exp_orig_find; eg_exp_orig_find = nil")
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate default"}))
        check(bool(eg_perf.on("event_gate")) is True, "event_gate: restored to default on")


test_event_gate_expansion()


def test_event_gate_exact():
    fresh_world()
    send({"t": "hello", "v": 1, "sid": "eg3", "w": 1})
    tick(10)
    take()

    eg_perf = g.package.loaded["scripts.perf"]
    eg_inv = g.package.loaded["scripts.inventory"]
    eg_puppet = g.storage.f3d.puppet
    px, py = float(eg_puppet.position.x), float(eg_puppet.position.y)
    send({"t": "focus", "x": fixed(px), "y": fixed(py), "r": 48})

    check(bool(eg_perf.on("event_gate_exact")) is False, "event_gate_exact: off by default")
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate_exact on"}))
    try:
        F.network = F.make_network(9, lua.table_from([5, 5, 2, 2]), lua.table_from([]))
        loco = spawn("locomotive", 10.5, 10.5, force="player")
        F["raise"]("script_raised_built", lua.table_from({"entity": loco}))
        tick(300)
        send({"t": "hello", "v": 1, "sid": "eg3", "w": 1})
        send({"t": "focus", "x": fixed(px), "y": fixed(py), "r": 48})
        tick(200)
        take()

        # An item put on the ground with no event: told at the next 30t look, then not sent again.
        item = spawn("item-on-ground", px + 3.5, py + 0.5, stack={"name": "iron-plate", "count": 1})
        tick(31)
        gi = of_type(take(), "gi")
        check(len(gi) == 1 and fixed(px + 3.5) in gi[0]["l"],
              f"event_gate_exact gi: an item with no event is told within 30 ticks: {gi}")
        tick(90)
        check(not of_type(take(), "gi"), "event_gate_exact gi: an unchanged list is not sent again")
        item.destroy()
        tick(31)
        gi = of_type(take(), "gi")
        check(len(gi) == 1 and fixed(px + 3.5) not in gi[0]["l"],
              f"event_gate_exact gi: an item gone with no event is told within 30 ticks: {gi}")

        # Robot counts: read every 60t, sent when they change.
        tick(61)
        take()
        F.network = F.make_network(9, lua.table_from([4, 5, 2, 2]), lua.table_from([]))
        tick(61)
        ln = of_type(take(), "ln")
        check(len(ln) >= 1 and ln[0]["log"] == [4, 5],
              f"event_gate_exact ln: a robot leaving is told within 60 ticks: {ln}")

        # Inventory: no fast skip.
        fs = int(eg_inv.counts.fast_skips)
        full = int(eg_inv.counts.full_scans)
        tick(50)
        check(int(eg_inv.counts.fast_skips) == fs and int(eg_inv.counts.full_scans) >= full + 5,
              "event_gate_exact inv: the slots are read every 10 ticks")

        # A stationary train that starts with no event: told within 30 ticks.
        take()
        F.train_data[loco.train].speed = 0.5
        tick(31)
        tr = of_type(take(), "tr")
        check(len(tr) >= 1 and any(r[3] == 500 for m in tr for r in m["l"]),
              f"event_gate_exact tr: a train driven with no event is told within 30 ticks: {tr}")
    finally:
        F.network = None
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "event_gate_exact default"}))


test_event_gate_exact()
