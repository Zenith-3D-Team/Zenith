"""Bridge test slice 74_bridge_034_corrective_events.py (bridge-034 corrective regression suite).

Covers all corrective fixes A-F and coordinator reconciliation:
  a) Agent A (map & map_inval split): standalone Lua 5.2 load/compile under <200 locals,
     zero circular require or forward-ref errors, chart/invalidation hooks under fake Factorio.
  b) Agent B (assembler event optimization + O(1) chest_grid): anchor_craft_poll_skipped,
     on_craft_event direct output inserter wakes (anchor_craft_direct_ins_wakes) with real
     pickup/deposition verification & safety guards, anc.last_craft bonus/quality/multi fields,
     and O(1) <=4-cell chest_grid targeted invalidation.
  c) Agent C (recipe allowlist & mode independence): runtime register() & data-final-fixes.lua
     strict allowlist without stripping other mods' flags, Disabled/Count-Only/Active mode
     independence, offscreen non-enqueue, quality rank + bonus coalescing.
  d) Agent D (duplicate event suppression & paste delta dedup): H.in_each_client nested fanout
     guard, drop_woken dedup, per-wave geom_dedup_skipped, ordinary & blueprint paste_noop_skipped
     with same-tick/genuine change preservation, bounded ~16K settings_sig cache.
  e) Agent E (surface lifecycle, direct drops/transfers, E5 teleport cleanup): fast_transfer
     from_player & is_split (direct_transfer_wakes), on_player_dropped_item_into_entity
     same-(tick, unit) dedup (was_dropped_into / drop_into_deduped / drop_woken), E4 surface
     clear/delete/player surface change retirement, E5 teleport same-surface A->B->C,
     cross-surface, and deleted-surface cleanup & re-rooting.
  f) Agent F & Coordinator (switch independence & reset='all'): anchor_034 alone does NOT
     force circuit_ev_034 on; opt_034_master=false restores legacy fallbacks with zero
     disabled-feature recipe_events profile overhead; research kind='all' invalidates BOTH
     drills AND inserters (belt_sim.lua & belt_sim_anchor.lua).
"""

import math as _math74
from lupa import lua52 as _lua52_74

CLIENT2_PORT = PORT_B

H74_V2 = {
    "t": "hello",
    "v": 1,
    "sid": "s74-v2",
    "w": 1,
    "z": 1,
    "bl": 1,
    "bs": 1,
    "ss": 1,
    "sp": 1,
    "ef": 1,
    "ho": 1,
    "hp": 1,
    "ie": 2,
}


def _bs_opt(param):
    """Toggle a /f3d-bs option on the active world."""
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def _perf_opt(param):
    """Toggle a /f3d-perf option on the active world."""
    return F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def _build_all(*entities):
    """Raise script_raised_built for every entity in order."""
    for ent in entities:
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))


def _wire_inserter(name, x, y, pickup, drop, p_pos, d_pos, direction=4, status=None):
    """Spawn an inserter and populate pickup/drop targets and positions."""
    ins = spawn(name, x, y, force="player", direction=direction)
    ins.pickup_target = pickup
    ins.drop_target = drop
    ins.pickup_position = lua.table_from({"x": p_pos[0], "y": p_pos[1]})
    ins.drop_position = lua.table_from({"x": d_pos[0], "y": d_pos[1]})
    if status is not None:
        ins.status = status
    return ins


def _wire_drill(x, y, belt_x, belt_y, speed_bonus=0.0, prod_bonus=0.0, mirror=False):
    """Spawn an ore patch, drop belt, and electric mining drill wired together."""
    ore = spawn("iron-ore", x, y, amount=5000)
    dbelt = spawn("transport-belt", belt_x, belt_y, force="player", direction=0)
    drill = spawn("electric-mining-drill", x, y, force="player", direction=0)
    drill.mining_target = ore
    drill.drop_target = dbelt
    drill.drop_position = lua.table_from({"x": belt_x, "y": belt_y})
    drill.mirroring = mirror
    drill.speed_bonus = speed_bonus
    drill.productivity_bonus = prod_bonus
    drill.status = g.defines.entity_status.working
    return ore, dbelt, drill


def _mods_dict():
    """Return loaded bridge module references from the current Lua state."""
    return {
        "bs": g.package.loaded["scripts.belt_sim"],
        "anchor": g.package.loaded["scripts.belt_sim_anchor"],
        "hand": g.package.loaded["scripts.belt_sim_hand"],
        "sched": g.package.loaded["scripts.belt_sim_sched"],
        "ins": g.package.loaded["scripts.inserters"],
        "mv": g.package.loaded["scripts.movers"],
        "cd": g.package.loaded["scripts.change_detect"],
        "obs": g.package.loaded["scripts.obs_cache"],
        "rev": g.package.loaded["scripts.recipe_events"],
        "map": g.package.loaded["scripts.map"],
        "map_inval": g.package.loaded["scripts.map_inval"],
        "world": g.package.loaded["scripts.world"],
        "session": g.package.loaded["scripts.session"],
        "ui": g.package.loaded["scripts.ui_actions"],
        "profile": g.package.loaded["scripts.profile"],
        "perf": g.package.loaded["scripts.perf"],
        "research": g.package.loaded["scripts.research"],
        "lod": g.package.loaded["scripts.lod"],
    }


def _reset_scene(cx, cy, radius=64, ports=(CLIENT_PORT,), chunks=None, bfar_n=64):
    """Start a fresh Factorio world, connect client port(s), focus and subscribe."""
    fresh_world()
    if len(ports) > 1:
        F.multiplayer = True
        g.storage.f3d_extra = lua.table()
    if chunks is None:
        cx_c, cy_c = _math74.floor(cx / 32), _math74.floor(cy / 32)
        chunks = [[cx_c + dx, cy_c + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
    for idx, port in enumerate(ports):
        send({**H74_V2, "sid": f"{H74_V2['sid']}-{port}", "w": 1 if idx == 0 else 0}, port=port)
    tick(2)
    for port in ports:
        send({"t": "budget", "u": 4000}, port=port)
        send({"t": "focus", "x": fixed(cx), "y": fixed(cy), "r": radius}, port=port)
        send({"t": "sub", "c": chunks}, port=port)
        send({"t": "bfar", "r": 0, "n": bfar_n, "m": 0}, port=port)
    tick(3)
    take_by_port()
    return _mods_dict()


def _step(n, cx=None, cy=None, radius=64, ports=(CLIENT_PORT,)):
    """Advance n game ticks while keeping client connections alive and draining packets."""
    out = {}
    for _ in range(n):
        if int(g.game.tick) % 100 == 0:
            for idx, port in enumerate(ports):
                send({**H74_V2, "sid": f"{H74_V2['sid']}-{port}", "w": 1 if idx == 0 else 0}, port=port)
                if cx is not None and cy is not None:
                    send({"t": "focus", "x": fixed(cx), "y": fixed(cy), "r": radius}, port=port)
        tick(1)
        for port, msgs in take_by_port().items():
            out.setdefault(port, []).extend(msgs)
    return out


def _cnt_bs(mods, name):
    """Read an integer counter from belt_sim.counts."""
    v = mods["bs"].counts[name]
    return int(v) if v is not None else 0


def _raise_chunk_charted(cx, cy):
    """Raise on_chunk_charted for chunk (cx, cy) on surface 1."""
    F["raise"]("on_chunk_charted", lua.table_from({
        "surface_index": 1,
        "position": lua.table_from({"x": cx, "y": cy}),
        "area": lua.table_from({
            "left_top": lua.table_from({"x": cx * 32, "y": cy * 32}),
            "right_bottom": lua.table_from({"x": (cx + 1) * 32, "y": (cy + 1) * 32}),
        }),
        "force": g.game.forces.player,
    }))


def _run_data_final_fixes(craft_enabled, allowlist_str):
    """Run mod/factorio-3d-bridge/data-final-fixes.lua in an isolated Lua 5.2 VM."""
    rt = _lua52_74.LuaRuntime(unpack_returned_tuples=True)
    rg = rt.globals()
    rg.package.path = str(MOD / "?.lua") + ";" + rg.package.path
    rt.execute(
        """
        local ce, al = ...
        settings = {
          startup = {
            ["f3d-craft-events"] = { value = ce },
            ["f3d-craft-events-allowlist"] = { value = al },
          },
        }
        data = {
          raw = {
            recipe = {
              ["iron-gear-wheel"] = { type = "recipe", name = "iron-gear-wheel" },
              ["copper-cable"] = { type = "recipe", name = "copper-cable" },
              ["other-mod-recipe"] = { type = "recipe", name = "other-mod-recipe", raise_on_crafted = true },
            },
          },
          extended = {},
        }
        function data:extend(list)
          for _, p in ipairs(list) do
            self.raw[p.type] = self.raw[p.type] or {}
            self.raw[p.type][p.name] = p
            self.extended[#self.extended + 1] = p
          end
        end
        logged = {}
        function log(s) logged[#logged + 1] = tostring(s) end
        """,
        craft_enabled,
        allowlist_str,
    )
    rt.execute((MOD / "data-final-fixes.lua").read_text(encoding="utf-8"))
    return to_py(rg.data.raw.recipe)


# =============================================================================================
# A. Agent A: map & map_inval split (Lua 5.2 load/locals/requires + chart/invalidation hooks)
# =============================================================================================
def test_case_a_map_and_map_inval_split():
    """Verify map & map_inval compile under Lua 5.2, require cleanly, and preserve hooks."""
    # 1) Isolated Lua 5.2 load/compile check (enforces <200 locals, <60 upvalues, no circular require).
    rt = _lua52_74.LuaRuntime(unpack_returned_tuples=True)
    rg = rt.globals()
    rg.F_to_json = to_json
    rg.F_from_json = from_json
    rt.execute(FAKE.read_text(encoding="utf-8"))
    rg.package.path = str(MOD / "?.lua") + ";" + rg.package.path

    for rel_name in ("scripts/map_inval.lua", "scripts/map.lua"):
        compiled = rt.eval("function(p) local fn, err = loadfile(p); return fn ~= nil, err end")(str(MOD / rel_name))
        ok_cmp = bool(compiled[0]) if isinstance(compiled, tuple) else bool(compiled)
        err_cmp = compiled[1] if isinstance(compiled, tuple) and len(compiled) > 1 else None
        check(ok_cmp, f"Agent A: {rel_name} compiles cleanly under Lua 5.2 (err={err_cmp})")

    mi_mod = rt.eval('require("scripts.map_inval")')
    check(mi_mod is not None and rg.package.loaded["scripts.map"] is None,
          "Agent A: require('scripts.map_inval') loads standalone without circular require to scripts.map")
    mp_mod = rt.eval('require("scripts.map")')
    check(mp_mod is not None and mp_mod.register is not None and mp_mod.tick is not None
          and mp_mod.counts is not None and mp_mod.on_chunk_charted is not None,
          "Agent A: require('scripts.map') loads cleanly with all public exports")
    for fn_name in (
        "init", "reset", "sync_perf_if_needed", "map034", "not_on_map", "keep_ttl", "is_chart_kept",
        "prune_fifo_expired", "put_storage_chart_034", "clear_rp_cell_cache", "on_radar_touched",
        "get_net_cells", "touched_skip_entity", "note_chunk_charted", "forget_chunk_charted",
        "forget_surface_charted", "on_chunk_charted", "on_gui_opened", "on_gui_closed_pre", "on_gui_closed_post",
    ):
        check(mi_mod[fn_name] is not None, f"Agent A: map_inval exports {fn_name}")

    # Full control.lua startup & on_init in isolated VM without forward-ref errors.
    rt2 = _lua52_74.LuaRuntime(unpack_returned_tuples=True)
    rg2 = rt2.globals()
    rg2.F_to_json = to_json
    rg2.F_from_json = from_json
    rt2.execute(FAKE.read_text(encoding="utf-8"))
    rg2.package.path = str(MOD / "?.lua") + ";" + rg2.package.path
    rt2.execute((MOD / "control.lua").read_text(encoding="utf-8"))
    rg2.F.add_freeplay()
    rg2.F.on_init()
    check(rg2.package.loaded["scripts.map"] is not None and rg2.package.loaded["scripts.map_inval"] is not None,
          "Agent A: control.lua + map.register() + F.on_init() succeed with zero startup errors")

    # 2) Functional chart, rechart dedup, chunk delete, GUI no-op, touched-skip, & get_net_cells hooks.
    mods = _reset_scene(16.0, 16.0)
    _perf_opt("opt_034_master on")
    _perf_opt("map_inval_034 on")
    lua.execute('F.charted["0,0"] = true; F.charted["1,1"] = true')

    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1})
    charts = of_type(_step(8, 16.0, 16.0).get(CLIENT_PORT, []), "chart")
    check(bool(charts) and charts[0].get("st") is not None,
          "Agent A: map.lua + map_inval.lua produces initial cached chart message")
    stamp0 = charts[0]["st"]

    _raise_chunk_charted(0, 0)
    rskip0 = int(mods["map"].counts["rechart_skipped"])
    rinv0 = int(mods["map"].counts["rechart_invalidated"])
    lb0 = int(mods["world"].counts["lod_bumps"])
    for _ in range(4):
        _raise_chunk_charted(0, 0)
    check(int(mods["map"].counts["rechart_skipped"]) == rskip0 + 4
          and int(mods["map"].counts["rechart_invalidated"]) == rinv0
          and int(mods["world"].counts["lod_bumps"]) == lb0,
          "Agent A: repeated on_chunk_charted deduplicates via map_inval without lod_bumps")

    send({"t": "map", "cx1": 0, "cy1": 0, "cx2": 0, "cy2": 0, "res": 4, "si": 1, "h": [[0, 0, stamp0]]})
    same_msgs = of_type(_step(6, 16.0, 16.0).get(CLIENT_PORT, []), "chart")
    check(any(m.get("same") == stamp0 for m in same_msgs),
          "Agent A: map responds with 'same' when cached chart untouched by radar recharts")

    F["raise"]("on_chunk_deleted", lua.table_from({
        "surface_index": 1,
        "positions": lua.table_from([lua.table_from({"x": 0, "y": 0})]),
    }))
    _raise_chunk_charted(0, 0)
    check(int(mods["map"].counts["rechart_invalidated"]) == rinv0 + 1,
          "Agent A: on_chunk_deleted clears map_inval charted record so re-chart invalidates")

    # not-on-map / non-static entity skips vs real static entity invalidation.
    lua.execute("""
      local p = prototypes.entity["stone-wall"]
      _f3d_wall_flags_prev74 = rawget(p, "flags")
      rawset(p, "flags", { ["not-on-map"] = true })
    """)
    try:
        wall = spawn("stone-wall", 8.5, 8.5, force="player")
        ts0 = int(mods["map"].counts["touched_skipped"])
        inv0 = int(mods["map"].counts["invalidations"])
        F["raise"]("on_built_entity", lua.table_from({"entity": wall, "player_index": 1}))
        check(int(mods["map"].counts["touched_skipped"]) >= ts0 + 1
              and int(mods["map"].counts["invalidations"]) == inv0,
              "Agent A: map_inval skips not-on-map entity invalidation")
    finally:
        lua.execute("""
          local p = prototypes.entity["stone-wall"]
          rawset(p, "flags", _f3d_wall_flags_prev74)
          _f3d_wall_flags_prev74 = nil
        """)

    # GUI open/close no-op suppression vs genuine edit.
    asm = spawn("assembling-machine-1", 12.5, 12.5, force="player")
    ent_gui = int(g.defines.gui_type.entity)
    gskip0 = int(mods["map"].counts["gui_noop_skipped"])
    rb0 = int(mods["world"].counts["revs_bumps"])
    F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
    F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
    check(int(mods["map"].counts["gui_noop_skipped"]) == gskip0 + 1
          and int(mods["world"].counts["revs_bumps"]) == rb0,
          "Agent A: map_inval suppresses no-op on_gui_closed bump")

    F["raise"]("on_gui_opened", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
    asm.set_recipe("iron-gear-wheel")
    F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "gui_type": ent_gui, "entity": asm}))
    check(int(mods["world"].counts["revs_bumps"]) > rb0,
          "Agent A: genuine GUI recipe change propagates through map_inval to world.bump")

    # roboports net.cells cache via map_inval.get_net_cells.
    rp = spawn("roboport", 20.5, 20.5, force="player")
    lua.eval("""function(roboport)
      local cells = {}
      for i = 1, 140 do
        cells[i] = F.make_cell(roboport, 25, 55)
      end
      F.lnets = { nauvis = { F.make_network(77, { 0, 0, 0, 0 }, {}, cells) } }
    end""")(rp)
    send({"t": "budget", "u": 60})
    miss0 = int(mods["map"].counts["rp_cells_misses"])
    hits0 = int(mods["map"].counts["rp_cells_hits"])
    send({"t": "mrp", "q": 17})
    # (140 cells are two slices, a tick each: the list is read once a tick, and kept for the rest of the tick.)
    mrp_msgs = of_type(_step(8, 16.0, 16.0).get(CLIENT_PORT, []), "mrp")
    check(bool(mrp_msgs) and mrp_msgs[-1].get("last") == 1
          and int(mods["map"].counts["rp_cells_misses"]) == miss0 + 2
          and int(mods["map"].counts["rp_cells_hits"]) >= hits0 + 1,
          "Agent A: map.roboports reads net.cells once a tick and reuses it within the tick (map_inval.get_net_cells)")


# =============================================================================================
# B. Agent B: Covered assembler event optimization + O(1) <=4-cell chest_grid
# =============================================================================================
def test_case_b_assembler_events_and_chest_grid():
    """Verify craft-covered assemblers skip pred_tick polling, wake output inserters safely, and O(1) chest_grid."""
    # 1) Assembler craft_covered + direct output inserter wakes + safety guards.
    cx, cy = 1000.5, 1000.5
    mods = _reset_scene(cx, cy)
    _bs_opt("opt_034_master on")
    _bs_opt("anchor_034 on")
    _bs_opt("craft_events_034 on")
    _bs_opt("craft_events_count_only off")
    _bs_opt("mach_anchor on")
    _bs_opt("hand_puts on")

    ev_id = 997401
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "iron-gear-wheel"})
    F.craft_events["iron-gear-wheel"] = ev_id
    check(int(mods["rev"].register()) == 1 and bool(mods["rev"].is_recipe_subscribed("iron-gear-wheel")),
          "Agent B: allowlisted craft event registered and active")

    b_in = spawn("transport-belt", cx - 2.0, cy, force="player", direction=4)
    asm = spawn("assembling-machine-1", cx, cy, force="player")
    asm.set_recipe("iron-gear-wheel")
    asm.status = g.defines.entity_status.working
    b_out = spawn("transport-belt", cx + 2.0, cy, force="player", direction=0)
    ins_in = _wire_inserter("fast-inserter", cx - 1.0, cy, b_in, asm, (cx - 2.0, cy), (cx, cy),
                            4, g.defines.entity_status.waiting_for_source_items)
    ins_out = _wire_inserter("fast-inserter", cx + 1.0, cy, asm, b_out, (cx, cy), (cx + 2.0, cy),
                             4, g.defines.entity_status.waiting_for_source_items)
    _build_all(b_in, asm, b_out, ins_in, ins_out)
    _step(4, cx, cy)

    bs = g.storage.f3d.bs
    au = int(asm.unit_number)
    iu_out = int(ins_out.unit_number)
    anc = bs.anchors[au]
    check(anc is not None and anc.pred_tick is not None, "Agent B: initial assembler anchor arms pred_tick")

    # Drive 6 predicted completions so anc.conf crosses CONF_HIGH (850) naturally.
    cskip0 = _cnt_bs(mods, "anchor_craft_poll_skipped")
    for _ in range(6):
        pt = int(anc.pred_tick)
        while int(g.game.tick) + 1 < pt:
            _step(1, cx, cy)
        asm.products_finished = int(asm.products_finished) + 1
        asm.crafting_progress = 0.0
        _step(1, cx, cy)

    check(int(anc.conf or 0) >= 850 and bool(anc.craft_covered) is True
          and anc.pred_tick is None and _cnt_bs(mods, "anchor_craft_poll_skipped") >= cskip0 + 1,
          "Agent B: covered subscribed assembler enters craft_covered, clears pred_tick, increments anchor_craft_poll_skipped")

    # Step quiet ticks well past one 60-tick craft cycle: zero anchor_checks polling.
    achk0 = _cnt_bs(mods, "anchor_checks")
    _step(10, cx, cy)
    check(_cnt_bs(mods, "anchor_checks") == achk0,
          "Agent B: craft_covered assembler does not poll completion APIs while sleeping")

    # Coalesce 2 same-tick craft events with bonus & mixed qualities -> wakes output inserter directly.
    iw0 = _cnt_bs(mods, "anchor_craft_direct_ins_wakes")
    cw0 = _cnt_bs(mods, "anchor_craft_wakes")
    t_ev = int(g.game.tick)
    handler = F.handlers[ev_id]
    rec_gear = g.game.forces.player.recipes["iron-gear-wheel"]
    handler(lua.table_from({
        "name": ev_id, "tick": t_ev, "entity": asm, "recipe": rec_gear,
        "bonus": True, "product_quality": "rare",
    }))
    handler(lua.table_from({
        "name": ev_id, "tick": t_ev, "entity": asm, "recipe": rec_gear,
        "bonus": False, "product_quality": "uncommon",
    }))
    _step(1, cx, cy)

    check(anc.last_craft is not None
          and bool(anc.last_craft.bonus) is True
          and int(anc.last_craft.bonus_count) == 1
          and anc.last_craft.quality == "rare"
          and int(anc.last_craft.qualities["rare"]) == 1
          and int(anc.last_craft.qualities["uncommon"]) == 1
          and int(anc.last_craft.multi_count) == 2,
          "Agent B: anc.last_craft preserves bonus, bonus_count, quality, qualities, and multi_count")
    check(_cnt_bs(mods, "anchor_craft_direct_ins_wakes") == iw0 + 1
          and _cnt_bs(mods, "anchor_craft_wakes") == cw0
          and _cnt_bs(mods, "anchor_checks") == achk0,
          "Agent B: on_craft_event wakes output inserter directly without polling anchor")

    # Verify completion event alone NEVER assumes transfer onto b_out when inserter hand stays empty.
    b_out_u = int(b_out.unit_number)
    l1, l2 = bs.lanes[b_out_u * 8 + 1], bs.lanes[b_out_u * 8 + 2]
    check((l1 is None or int(l1[1] or 0) == 0) and (l2 is None or int(l2[1] or 0) == 0),
          "Agent B: craft event never fabricates items on output belt without real inserter pickup")

    # Real pickup on the woken inserter updates actor tracking cleanly.
    acted0 = _cnt_bs(mods, "acted")
    handler(lua.table_from({"name": ev_id, "tick": int(g.game.tick), "entity": asm, "recipe": rec_gear}))
    _step(1, cx, cy)
    F.set_hand(ins_out, cx + 0.1, cy, "iron-gear-wheel", 1)
    _step(1, cx, cy)
    check(_cnt_bs(mods, "acted") > acted0,
          "Agent B: directly woken output inserter verifies actual pickup on hand change")
    F.set_hand(ins_out, cx + 0.1, cy, None)
    _step(1, cx, cy)

    # Returning output inserter schedules at ret_t + 1 (kind='anchor') instead of premature craft_ev wake.
    now_r = int(g.game.tick)
    lua.eval("""function(b, iu, ret_t)
      local a = b.actors[iu]
      a.hs, a.hp, a.swing_t = nil, nil, nil
      a.ret_t = ret_t
      if b.act_due then b.act_due[iu] = nil end
    end""")(bs, iu_out, now_r + 7)
    anc.conf = 900
    anc.craft_covered = True
    anc.out_blocked = None
    anc.safety_t = now_r + 120
    anc.due = now_r + 120
    iw_ret = _cnt_bs(mods, "anchor_craft_direct_ins_wakes")
    handler(lua.table_from({"name": ev_id, "tick": now_r, "entity": asm, "recipe": rec_gear}))
    _step(1, cx, cy)
    due_ret = bs.act_due[iu_out]
    check(due_ret is not None and int(due_ret.t) == now_r + 8 and due_ret.kind == "anchor"
          and _cnt_bs(mods, "anchor_craft_direct_ins_wakes") == iw_ret,
          "Agent B: returning output inserter schedules at ret_t+1 instead of premature craft_ev")

    # Blocked output / full_output / power loss / stalled safety fallbacks.
    lua.eval("""function(anc_tbl, b, au_id, asm_ent)
      local now = game.tick
      anc_tbl.craft_covered = true
      anc_tbl.out_blocked = true
      anc_tbl.st = "working"
      anc_tbl.due = now + 120
      b.anchors[au_id].safety_t = now + 120
    end""")(anc, bs, au, asm)
    handler(lua.table_from({"name": ev_id, "tick": int(g.game.tick), "entity": asm, "recipe": rec_gear}))
    _step(1, cx, cy)
    check(anc.craft_covered is None,
          "Agent B: out_blocked clears craft_covered and schedules anchor verification")

    # Power loss safety: no_power clears craft_covered and disables craft_covered eligibility.
    anc.conf = 900
    anc.craft_covered = True
    anc.out_blocked = None
    asm.status = g.defines.entity_status.no_power
    anc.due = int(g.game.tick) + 1
    _step(2, cx, cy)
    check(anc.craft_covered is None and anc.st == "stopped",
          "Agent B: power failure clears craft_covered safely")

    # Stall safety: craft_covered with 0 progress & no recent craft at safety_t drops conf=0.
    asm.status = g.defines.entity_status.working
    now_st = int(g.game.tick)
    lua.eval("""function(anc_tbl, asm_ent, t)
      anc_tbl.st = "working"
      anc_tbl.conf = 900
      anc_tbl.craft_covered = true
      anc_tbl.lt = t - 20
      anc_tbl.cp = 0.2
      anc_tbl.pf = 10
      anc_tbl.last_craft = nil
      anc_tbl.safety_t = t + 1
      anc_tbl.craft_audit_t = t + 1
      anc_tbl.due = t + 1
      asm_ent.crafting_progress = 0.2
      asm_ent.products_finished = 10
    end""")(anc, asm, now_st)
    _step(2, cx, cy)
    check(int(anc.conf or 0) == 0 and anc.craft_covered is None,
          "Agent B: stalled craft_covered machine drops conf=0 and exits craft_covered at safety_t")

    # Blocked output lane isolation (#5): mark first output inserter blocked naturally via
    # ACT.schedule_next (waiting_for_space_in_destination), keep second open, verify anc.out_blocked
    # stays nil, craft_covered stays true, and on_craft_event wakes only the open sibling inserter.
    b_out2 = spawn("transport-belt", cx + 4.0, cy + 1.0, force="player", direction=4)
    ins_out2 = _wire_inserter("fast-inserter", cx + 3.0, cy + 1.0, asm, b_out2,
                              (cx + 2.0, cy), (cx + 4.0, cy + 1.0), 4)
    _build_all(b_out2, ins_out2)
    _step(4, cx, cy)
    iu_out2 = int(ins_out2.unit_number)
    ins_out.status = g.defines.entity_status.waiting_for_space_in_destination
    ins_out2.status = g.defines.entity_status.waiting_for_source_items
    F.inventories[asm]["output"].insert(lua.table_from({"name": "iron-gear-wheel", "count": 4}))
    now_iso = int(g.game.tick)
    lua.eval("""function(anc_tbl, b, u1, u2, t)
      anc_tbl.st = "working"
      anc_tbl.conf = 900
      anc_tbl.uncertain = nil
      anc_tbl.has_cb = false
      anc_tbl.out_has = true
      anc_tbl.out_blocked = nil
      anc_tbl.craft_covered = true
      anc_tbl.due = t + 120
      anc_tbl.safety_t = t + 120
      b.actors[u1].out_blk = nil
      b.actors[u2].out_blk = nil
      b.actors[u1].hs, b.actors[u1].hp, b.actors[u1].swing_t, b.actors[u1].ret_t = nil, nil, nil, nil
      b.actors[u2].hs, b.actors[u2].hp, b.actors[u2].swing_t, b.actors[u2].ret_t = nil, nil, nil, nil
      if b.act_due then b.act_due[u1], b.act_due[u2] = nil, nil end
    end""")(anc, bs, iu_out, iu_out2, now_iso)
    # Craft 1 wakes both output inserters through real ACTQ; flush_tick schedules now+1 so 2 ticks run ACT.
    handler(lua.table_from({"name": ev_id, "tick": now_iso, "entity": asm, "recipe": rec_gear}))
    _step(2, cx, cy)
    # Ensure u2 is ready/idle without touching u1.out_blk, then fire Craft 2 and flush it.
    lua.eval("""function(anc_tbl, b, u2, t)
      anc_tbl.out_has = true
      b.actors[u2].hs, b.actors[u2].hp, b.actors[u2].swing_t, b.actors[u2].ret_t = nil, nil, nil, nil
      if b.act_due then b.act_due[u2] = nil end
    end""")(anc, bs, iu_out2, int(g.game.tick))
    t_craft_iso = int(g.game.tick)
    handler(lua.table_from({"name": ev_id, "tick": t_craft_iso, "entity": asm, "recipe": rec_gear}))
    _step(1, cx, cy)
    iso_state = to_py(lua.eval("""function(b, anc_tbl, u1, u2)
      return {
        u1_blk = b.actors[u1] and b.actors[u1].out_blk == true or false,
        step1_blk = anc_tbl.out_blocked == true,
        covered = anc_tbl.craft_covered == true,
        due_u1_kind = b.act_due and b.act_due[u1] and b.act_due[u1].kind or nil,
        due_u2_kind = b.act_due and b.act_due[u2] and b.act_due[u2].kind or nil,
      }
    end""")(bs, anc, iu_out, iu_out2))
    check(iso_state["u1_blk"] is True
          and iso_state["step1_blk"] is False
          and iso_state["covered"] is True
          and iso_state["due_u1_kind"] != "craft_ev"
          and iso_state["due_u2_kind"] == "craft_ev",
          "Agent B (#5): single blocked output lane stays skipped while open sibling output wakes on craft_ev")

    F.craft_events = lua.table()
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})

    # 2) O(1) chest_grid targeted invalidation (<=4 cells, boundary straddling, 0 far scans).
    fx, fy = 1048.5, 1048.5
    chunks_grid = [[cx_i, cy_i] for cx_i in range(31, 36) for cy_i in range(31, 36)]
    _reset_scene(fx, fy, radius=96, chunks=chunks_grid, bfar_n=96)
    _bs_opt("opt_034_master on")
    _bs_opt("anchor_034 on")
    _bs_opt("anchor_chest_034 on")
    _bs_opt("mach_anchor on")
    _bs_opt("anchor_chest_model on")

    # Near chest at (1007.5, 1007.5) lies in cell (62, 62), adjacent to 16-tile boundary (1008, 1008).
    b_near = spawn("transport-belt", 1005.5, 1007.5, force="player", direction=4)
    ch_near = spawn("wooden-chest", 1007.5, 1007.5, force="player")
    ins_near = _wire_inserter("fast-inserter", 1006.5, 1007.5, b_near, ch_near,
                              (1005.5, 1007.5), (1007.5, 1007.5), 4)
    to_build = [b_near, ch_near, ins_near]

    # 20 far chests across distinct 16x16 grid cells (64..68, 64..67), >=23 tiles away from (1009.5, 1009.5).
    far_chests = []
    for kx in range(1, 6):
        for ky in range(1, 5):
            px, py = 1008.0 + 16.0 * kx + 8.5, 1008.0 + 16.0 * ky + 8.5
            bf = spawn("transport-belt", px - 2.0, py, force="player", direction=4)
            cf = spawn("wooden-chest", px, py, force="player")
            inf = _wire_inserter("fast-inserter", px - 1.0, py, bf, cf, (px - 2.0, py), (px, py), 4)
            far_chests.append(cf)
            to_build.extend((bf, cf, inf))

    _build_all(*to_build)
    for _ in range(30):
        _step(1, fx, fy, radius=96)
        ready = lua.eval("""function(near_u, far_list)
          local b = storage.f3d and storage.f3d.bs
          if not (b and b.anchors and b.chest_grid) then return false end
          local an = b.anchors[near_u]
          if not (an and an.chest_closed and an.cg_key ~= nil) then return false end
          for i = 1, #far_list do
            local af = b.anchors[far_list[i].unit_number]
            if not (af and af.chest_closed and af.cg_key ~= nil) then return false end
          end
          return true
        end""")(int(ch_near.unit_number), lua.table_from(far_chests))
        if ready:
            break

    bs_g = g.storage.f3d.bs
    grid_cells_n = int(lua.eval("function(g_tbl) local n = 0; for _ in pairs(g_tbl) do n = n + 1 end; return n end")(bs_g.chest_grid))
    check(grid_cells_n >= 21, f"Agent B: chest_grid holds >=21 distinct cells (got {grid_cells_n})")

    # Prime all chest anchors and spy on far chest position reads after clearing pos_x.
    now_g = int(g.game.tick)
    lua.eval("""function(b, near_u, far_list, t)
      _f3d74_far_pos_reads = 0
      local an = b.anchors[near_u]
      an.chest_closed = true
      an.ext_probe_t = t + 250
      an.chest_need_audit = nil
      an.due = t + 120
      for i = 1, #far_list do
        local ce = far_list[i]
        local af = b.anchors[ce.unit_number]
        af.chest_closed = true
        af.ext_probe_t = t + 250
        af.chest_need_audit = nil
        af.due = t + 120
        af.pos_x, af.pos_y = nil, nil
        local mt = getmetatable(ce)
        local orig_idx = mt.__index
        mt.__index = function(tbl, k)
          if k == "position" then
            _f3d74_far_pos_reads = _f3d74_far_pos_reads + 1
          end
          return orig_idx(tbl, k)
        end
      end
    end""")(bs_g, int(ch_near.unit_number), lua.table_from(far_chests), now_g)

    # Mutate an inserter at (1009.5, 1009.5) in cell (63,63): straddles 4 cells {(62..63),(62..63)} to hit ch_near.
    ins_mut = spawn("fast-inserter", 1009.5, 1009.5, force="player", direction=4)
    _build_all(ins_mut)

    anc_near = bs_g.anchors[int(ch_near.unit_number)]
    check(anc_near.ext_probe_t is None and anc_near.chest_closed is None
          and bool(anc_near.chest_need_audit) is True and int(anc_near.due) == now_g + 1,
          "Agent B: chest_grid invalidates nearby chest across <=4-cell boundary straddle")

    far_ok = bool(lua.eval("""function(b, far_list, t)
      if (_f3d74_far_pos_reads or 0) ~= 0 then return false end
      for i = 1, #far_list do
        local af = b.anchors[far_list[i].unit_number]
        if not (af and af.chest_closed == true and af.ext_probe_t == t + 250
                and af.chest_need_audit == nil and af.due == t + 120) then
          return false
        end
      end
      return true
    end""")(bs_g, lua.table_from(far_chests), now_g))
    check(far_ok, "Agent B: O(1) chest_grid leaves all 20 unrelated far chests untouched with 0 position scans")

    # Destroy ch_near -> grid_unregister deletes empty cell entry.
    near_cell_key = anc_near.cg_key
    F["raise"]("script_raised_destroy", lua.table_from({"entity": ch_near}))
    ch_near.destroy()
    check(bs_g.anchors[int(ch_near.unit_number)] is None and bs_g.chest_grid[near_cell_key] is None,
          "Agent B: drop_anchor unregisters chest_grid cell cleanly on entity destruction")


# =============================================================================================
# C. Agent C: Recipe allowlist enforcement & mode independence
# =============================================================================================
def test_case_c_recipe_allowlist_and_modes():
    """Verify allowlist enforcement in data/runtime stages, mode isolation, offscreen skip, and quality merge."""
    # 1) data-final-fixes.lua allowlist logic & preservation of other mods' raise_on_crafted flags.
    rec_off = _run_data_final_fixes(False, "iron-gear-wheel")
    check(rec_off["iron-gear-wheel"].get("raise_on_crafted") is None
          and rec_off["other-mod-recipe"].get("raise_on_crafted") is True,
          "Agent C (data): f3d-craft-events=false mutates 0 recipes and preserves other mod flags")

    rec_empty = _run_data_final_fixes(True, "   ,  ")
    check(rec_empty["iron-gear-wheel"].get("raise_on_crafted") is None
          and rec_empty["copper-cable"].get("raise_on_crafted") is None
          and rec_empty["other-mod-recipe"].get("raise_on_crafted") is True,
          "Agent C (data): empty allowlist sets 0 recipes and does not strip other mods' raise_on_crafted")

    rec_list = _run_data_final_fixes(True, " iron-gear-wheel , nonexistent-mod-recipe , iron-gear-wheel ")
    check(rec_list["iron-gear-wheel"].get("raise_on_crafted") is True
          and rec_list["copper-cable"].get("raise_on_crafted") is None
          and rec_list["other-mod-recipe"].get("raise_on_crafted") is True,
          "Agent C (data): allowlist sets only allowlisted recipes without mutating unrelated or stripping other mods")

    rec_star = _run_data_final_fixes(True, "*")
    check(rec_star["iron-gear-wheel"].get("raise_on_crafted") is True
          and rec_star["copper-cable"].get("raise_on_crafted") is True
          and rec_star["other-mod-recipe"].get("raise_on_crafted") is True,
          "Agent C (data): allowlist='*' enables all recipes while preserving pre-flagged recipes")

    # 2) Runtime recipe_events.register() allowlist & mode independence.
    cx, cy = 1500.5, 1500.5
    mods = _reset_scene(cx, cy)
    rev = mods["rev"]
    _bs_opt("opt_034_master on")
    _bs_opt("craft_events_034 on")
    _bs_opt("craft_events_count_only off")
    _bs_opt("mach_anchor on")

    ev_gear = 997411
    ev_other = 997412
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    F.craft_events["iron-gear-wheel"] = ev_gear
    F.craft_events["iron-plate"] = ev_gear       # shares ev_gear ID, NOT allowlisted
    F.craft_events["copper-cable"] = ev_other    # unrelated mod recipe with raise_on_crafted=true

    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})
    check(int(rev.register()) == 0 and bool(rev.enabled()) is False
          and bool(rev.is_recipe_subscribed("iron-gear-wheel")) is False,
          "Agent C: empty f3d-craft-events-allowlist subscribes 0 recipes")

    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "  iron-gear-wheel  "})
    check(int(rev.register()) == 1 and bool(rev.enabled()) is True
          and F.handlers[ev_other] is None
          and bool(rev.is_recipe_subscribed("iron-gear-wheel")) is True
          and bool(rev.is_recipe_subscribed("copper-cable")) is False
          and bool(rev.is_recipe_subscribed("iron-plate")) is False,
          "Agent C: allowlist strictly excludes unrelated raise_on_crafted and unallowlisted recipes")

    ro_ok = bool(lua.eval("""function(r)
      local map, n = r.subscribed_recipes()
      if n ~= 1 or not map["iron-gear-wheel"] or map["copper-cable"] then return false end
      local ok = pcall(function() map["copper-cable"] = true end)
      return not ok
    end""")(rev))
    check(ro_ok, "Agent C: subscribed_recipes() returns exact read-only allowlist snapshot")

    asm_gear = spawn("assembling-machine-1", cx, cy, force="player")
    asm_gear.set_recipe("iron-gear-wheel")
    asm_gear.status = g.defines.entity_status.working
    b_gout = spawn("transport-belt", cx + 2.0, cy, force="player")
    ins_gout = _wire_inserter("fast-inserter", cx + 1.0, cy, asm_gear, b_gout, (cx, cy), (cx + 2.0, cy), 4)

    asm_plate = spawn("assembling-machine-1", cx - 4.0, cy, force="player")
    asm_plate.set_recipe("iron-gear-wheel")
    b_pout = spawn("transport-belt", cx - 6.0, cy, force="player")
    ins_pout = _wire_inserter("fast-inserter", cx - 5.0, cy, asm_plate, b_pout, (cx - 4.0, cy), (cx - 6.0, cy), 12)

    asm_off = spawn("assembling-machine-1", cx + 400.0, cy + 400.0, force="player")
    asm_off.set_recipe("iron-gear-wheel")

    _build_all(asm_gear, b_gout, ins_gout, asm_plate, b_pout, ins_pout)
    _step(4, cx, cy)

    # Non-allowlisted recipe sharing event ID does not leak into counters/queues/dispatches.
    cw0 = _cnt_bs(mods, "anchor_craft_wakes")
    F.handlers[ev_gear](lua.table_from({
        "name": ev_gear, "tick": int(g.game.tick), "entity": asm_plate,
        "recipe": g.game.forces.player.recipes["iron-plate"],
    }))
    _step(1, cx, cy)
    st_leak = rev.stats()
    check(int(st_leak.cb_craft_total) == 0 and int(st_leak.enqueued) == 0
          and g.storage.f3d.bs.craft_evq is None and _cnt_bs(mods, "anchor_craft_wakes") == cw0,
          "Agent C: non-allowlisted recipe on shared event ID does not leak into Zenith counters or dispatches")

    # Mode 1: Disabled (craft_events_034=false & craft_events_count_only=false).
    _bs_opt("craft_events_034 off")
    _bs_opt("craft_events_count_only off")
    check(bool(rev.is_recipe_subscribed("iron-gear-wheel")) is False,
          "Agent C (mode disabled): is_recipe_subscribed=false when both switches off")
    F.handlers[ev_gear](lua.table_from({
        "name": ev_gear, "tick": int(g.game.tick), "entity": asm_gear,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
    }))
    _step(1, cx, cy)
    check(int(rev.stats().cb_craft_total) == 0 and int(rev.stats().enqueued) == 0,
          "Agent C (mode disabled): callback performs zero counting or enqueueing")

    # Mode 2: Count-Only (craft_events_034=false & craft_events_count_only=true).
    _bs_opt("craft_events_count_only on")
    check(bool(rev.is_recipe_subscribed("iron-gear-wheel")) is False,
          "Agent C (mode count-only): is_recipe_subscribed=false so anchor keeps normal prediction")
    F.handlers[ev_gear](lua.table_from({
        "name": ev_gear, "tick": int(g.game.tick), "entity": asm_gear,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
    }))
    F.handlers[ev_gear](lua.table_from({
        "name": ev_gear, "tick": int(g.game.tick), "entity": asm_off,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
    }))
    _step(1, cx, cy)
    st_co = rev.stats()
    check(int(st_co.cb_craft_total) == 2 and int(st_co.cb_craft_tracked) == 1
          and int(st_co.cb_craft_offview) == 1 and int(st_co.enqueued) == 0
          and g.storage.f3d.bs.craft_evq is None and _cnt_bs(mods, "anchor_craft_wakes") == cw0,
          "Agent C (mode count-only): operates independently of craft_events_034 with 0 queue/wake work")

    # Mode 3: Active (craft_events_034=true & craft_events_count_only=false).
    _bs_opt("craft_events_034 on")
    _bs_opt("craft_events_count_only off")
    check(bool(rev.is_recipe_subscribed("iron-gear-wheel")) is True,
          "Agent C (mode active): is_recipe_subscribed=true under active mode")

    # Offscreen craft events do not enqueue into craft_evq.
    enq_before = int(rev.stats().enqueued)
    off_before = int(rev.stats().cb_craft_offview)
    F.handlers[ev_gear](lua.table_from({
        "name": ev_gear, "tick": int(g.game.tick), "entity": asm_off,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
    }))
    check(int(rev.stats().cb_craft_offview) == off_before + 1
          and int(rev.stats().enqueued) == enq_before
          and g.storage.f3d.bs.craft_evq is None,
          "Agent C: offscreen craft event never allocates or enqueues craft_evq work")

    # Rank-aware quality merging + bonus_count + qualities map + multi_count.
    t_q = int(g.game.tick)
    for b_flag, q_name in ((False, "epic"), (True, "legendary"), (True, "uncommon")):
        F.handlers[ev_gear](lua.table_from({
            "name": ev_gear, "tick": t_q, "entity": asm_gear,
            "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
            "bonus": b_flag, "product_quality": q_name,
        }))
    evq_entry = g.storage.f3d.bs.craft_evq[t_q][int(asm_gear.unit_number)]
    check(int(evq_entry.multi_count) == 3 and bool(evq_entry.bonus) is True
          and int(evq_entry.bonus_count) == 2 and evq_entry.quality == "legendary"
          and int(evq_entry.qualities["epic"]) == 1
          and int(evq_entry.qualities["legendary"]) == 1
          and int(evq_entry.qualities["uncommon"]) == 1,
          "Agent C: same-tick coalescing preserves highest quality rank, bonus_count, qualities, and multi_count")

    # Switching to count-only before flush drains/clears craft_evq cleanly without dispatching.
    _bs_opt("craft_events_count_only on")
    fl_before = int(rev.stats().flushed)
    _step(1, cx, cy)
    check(g.storage.f3d.bs.craft_evq is None and int(rev.stats().flushed) == fl_before
          and int(rev.stats().pending) == 0,
          "Agent C: switching out of active mode clears pending craft_evq on flush_tick without dispatch")

    # Allowlist='*' subscribes all recipes with on_crafted_event.
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "*"})
    check(int(rev.register()) == 2 and int(rev.stats().recipes_enabled) == 3
          and bool(rev.is_recipe_subscribed("copper-cable")) is False,  # still false while count_only=on
          "Agent C: allowlist='*' binds all dynamic IDs while respecting count-only mode gate")
    _bs_opt("craft_events_count_only off")
    check(bool(rev.is_recipe_subscribed("copper-cable")) is True
          and bool(rev.is_recipe_subscribed("iron-plate")) is True,
          "Agent C: allowlist='*' activates all subscribed recipes once count_only is off")

    F.craft_events = lua.table()
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})


# =============================================================================================
# D. Agent D: Duplicate event suppression, pastes, bounded settings_sig cache
# =============================================================================================
def test_case_d_event_dedup_and_pastes():
    """Verify H.in_each_client, drop_woken, geom_dedup_skipped, paste_noop_skipped, and ~16K sig cap."""
    cx, cy = 2000.5, 2000.5
    mods = _reset_scene(cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    _perf_opt("opt_034_master on")
    _perf_opt("circuit_ev_034 on")
    _perf_opt("obs_cache_034 on")
    _bs_opt("opt_034_master on")
    _bs_opt("hand_geom_034 on")
    _bs_opt("mach_anchor on")
    _bs_opt("det_split on")

    # 1) Nested session.each_client / H.in_each_client guard & exception depth safety.
    ses = mods["session"]
    check(bool(ses.in_each_client()) is False, "Agent D: in_each_client() is false at top level")
    inside_flag = bool(lua.eval("""function(s_mod)
      local seen_in = false
      s_mod.each_client(function()
        if s_mod.in_each_client() then seen_in = true end
      end)
      return seen_in and not s_mod.in_each_client()
    end""")(ses))
    check(inside_flag, "Agent D: in_each_client() true inside each_client and resets afterward")

    err_safe = bool(lua.eval("""function(s_mod)
      local ok = pcall(s_mod.each_client, function() error("boom74") end)
      return (not ok) and (not s_mod.in_each_client())
    end""")(ses))
    check(err_safe, "Agent D: in_each_client() decrements depth cleanly even when client callback errors")

    # 2) Build 2-client machines/inserters/belts and verify no double-fanout + geom_dedup + paste_noop.
    b_in = spawn("transport-belt", cx - 2.0, cy, force="player", direction=4)
    asm_src = spawn("assembling-machine-1", cx - 6.0, cy, force="player")
    asm_src.set_recipe("iron-gear-wheel")
    asm_dst = spawn("assembling-machine-1", cx, cy, force="player")
    asm_dst.set_recipe("iron-gear-wheel")
    ins_src = _wire_inserter("fast-inserter", cx - 5.0, cy, b_in, asm_src, (cx - 2.0, cy), (cx - 6.0, cy), 12)
    ins_dst = _wire_inserter("fast-inserter", cx - 1.0, cy, b_in, asm_dst, (cx - 2.0, cy), (cx, cy), 4)
    asm_dyn = spawn("assembling-machine-1", cx + 6.0, cy, force="player")
    asm_dyn.set_recipe("iron-gear-wheel")
    asm_dyn.get_or_create_control_behavior().circuit_set_recipe = True
    _build_all(b_in, asm_src, asm_dst, ins_src, ins_dst, asm_dyn)
    _step(4, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))

    chars = list(g.game.surfaces[1].find_entities_filtered(lua.table_from({"type": "character"})).values())
    pl = F.make_player(chars[0])

    # Spy on anchor.on_world_mutated_client calls and cd.register_geom_listener calls.
    lua.eval("""function(anc_mod, cd_mod)
      _f3d74_mut_calls = 0
      _f3d74_orig_mut = anc_mod.on_world_mutated_client
      anc_mod.on_world_mutated_client = function(...)
        _f3d74_mut_calls = _f3d74_mut_calls + 1
        return _f3d74_orig_mut(...)
      end
      _f3d74_geom_calls = 0
      cd_mod.register_geom_listener(function(_si, _u, _reason, _ent)
        _f3d74_geom_calls = _f3d74_geom_calls + 1
      end)
    end""")(mods["anchor"], mods["cd"])

    try:
        # 2a) Nested on_world_mutated inside each_client (genuine paste) mutates 2 clients (NOT 2x2=4).
        asm_src.set_recipe("transport-belt")
        mut0 = int(g["_f3d74_mut_calls"])
        asm_dst.copy_settings(asm_src, pl)
        mut1 = int(g["_f3d74_mut_calls"])
        check(mut1 - mut0 == 2,
              f"Agent D: genuine paste under 2 clients runs on_world_mutated_client 2 times, not 4 (got {mut1 - mut0})")

        # 2b) Direct also_bs outside each_client fans out once per client (2 times).
        F.fast_transfer(asm_dst, True, False)
        mut2 = int(g["_f3d74_mut_calls"])
        check(mut2 - mut1 == 2,
              f"Agent D: fast_transfer outside each_client fans out once per client (got {mut2 - mut1})")

        # 2c) Per-wave geometry dedup across 2 clients (geom_dedup_skipped).
        gd0 = int(mods["cd"].counts.geom_dedup_skipped or 0)
        gc0 = int(g["_f3d74_geom_calls"])
        gi0 = int(mods["obs"].counts.geom_invalidations or 0)
        ins_dst.rotate(lua.table_from({"by_player": pl}))
        check(int(mods["cd"].counts.geom_dedup_skipped or 0) == gd0 + 1
              and int(g["_f3d74_geom_calls"]) == gc0 + 1
              and int(mods["obs"].counts.geom_invalidations or 0) == gi0 + 1,
              "Agent D: per-wave geom dedup skips duplicate Client 2 notify_geometry in same tick")

        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        ins_dst.rotate(lua.table_from({"by_player": pl}))
        check(int(g["_f3d74_geom_calls"]) == gc0 + 2
              and int(mods["cd"].counts.geom_dedup_skipped or 0) == gd0 + 2,
              "Agent D: next tick resets geom wave and fires listener once for the new rotation")

        # 2d) Ordinary entity settings no-op paste & same-tick genuine paste.
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        pn0 = int(mods["cd"].counts.paste_noop_skipped or 0)
        mut_p0 = int(g["_f3d74_mut_calls"])
        gi_p0 = int(mods["obs"].counts.geom_invalidations or 0)
        # asm_src & asm_dst are both "transport-belt" right now -> no-op paste!
        asm_dst.copy_settings(asm_src, pl)
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn0 + 1
              and int(g["_f3d74_mut_calls"]) == mut_p0
              and int(mods["obs"].counts.geom_invalidations or 0) == gi_p0,
              "Agent D: identical ordinary entity paste sets paste_noop_skipped and skips configured/geom invalidation")

        # Same-tick genuine change on the SAME entity immediately after no-op paste is NOT suppressed!
        asm_src.set_recipe("iron-gear-wheel")
        asm_dst.copy_settings(asm_src, pl)
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn0 + 1
              and asm_dst.get_recipe()[0].name == "iron-gear-wheel"
              and int(g["_f3d74_mut_calls"]) == mut_p0 + 2,
              "Agent D: distinct same-tick genuine paste after no-op still configures and wakes")

        # Blueprint paste: identical is skipped, changed mirroring/direction is NOT skipped.
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        pn1 = int(mods["cd"].counts.paste_noop_skipped or 0)
        gi_bp0 = int(mods["obs"].counts.geom_invalidations or 0)
        F["raise"]("on_blueprint_settings_pasted", lua.table_from({
            "source": ins_src, "destination": ins_dst, "previous_direction": int(ins_dst.direction),
        }))
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn1 + 1
              and int(mods["obs"].counts.geom_invalidations or 0) == gi_bp0,
              "Agent D: identical blueprint paste sets paste_noop_skipped and skips geom invalidation")

        ins_dst.mirroring = not bool(ins_dst.mirroring)
        F["raise"]("on_blueprint_settings_pasted", lua.table_from({
            "source": ins_src, "destination": ins_dst, "previous_direction": int(ins_dst.direction),
        }))
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn1 + 1
              and int(mods["obs"].counts.geom_invalidations or 0) == gi_bp0 + 1,
              "Agent D: blueprint paste changing mirroring bypasses no-op skip and invalidates geometry")

        # Blueprint paste adding a circuit wire with identical entity settings/direction (#3) MUST NOT skip!
        # Verify BOTH (a) a wired_types entity (constant-combinator) updates wire_sigs on _step(1), AND
        # (b) a non-wired_types entity (inserter) bypasses noop skip and invalidates geometry.
        cc_w = spawn("constant-combinator", cx + 6.0, cy + 4.0, force="player")
        cc_src = spawn("constant-combinator", cx + 8.0, cy + 4.0, force="player")
        _build_all(cc_w, cc_src)
        _step(2, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        pn_w0 = int(mods["cd"].counts.paste_noop_skipped or 0)
        gi_w0 = int(mods["obs"].counts.geom_invalidations or 0)
        ws_cc_before = g.storage.f3d.wire_sigs and g.storage.f3d.wire_sigs[int(cc_w.unit_number)]
        F.connect(cc_w, cc_src, g.defines.wire_type.red)
        F["raise"]("on_blueprint_settings_pasted", lua.table_from({
            "source": cc_src, "destination": cc_w, "previous_direction": int(cc_w.direction),
        }))
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        ws_cc_after = g.storage.f3d.wire_sigs and g.storage.f3d.wire_sigs[int(cc_w.unit_number)]
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn_w0
              and int(mods["obs"].counts.geom_invalidations or 0) == gi_w0 + 1
              and ws_cc_after != ws_cc_before,
              "Agent D (#3a): wire-changing blueprint paste on wired_type updates wire_sigs cleanly")

        pn_w = int(mods["cd"].counts.paste_noop_skipped or 0)
        gi_w = int(mods["obs"].counts.geom_invalidations or 0)
        mut_w = int(g["_f3d74_mut_calls"])
        F.connect(ins_dst, asm_dst, g.defines.wire_type.red)
        F["raise"]("on_blueprint_settings_pasted", lua.table_from({
            "source": ins_src, "destination": ins_dst, "previous_direction": int(ins_dst.direction),
        }))
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn_w
              and int(mods["obs"].counts.geom_invalidations or 0) == gi_w + 1
              and int(g["_f3d74_mut_calls"]) > mut_w,
              "Agent D (#3b): wire-changing blueprint paste on non-wired_type inserter bypasses no-op skip")

        # Dynamic circuit entity: ordinary copy_settings (with pre-paste) suppresses no-op; blueprint paste without pre-paste stays conservative.
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        pn_dyn = int(mods["cd"].counts.paste_noop_skipped or 0)
        asm_src.set_recipe("iron-gear-wheel")
        asm_dyn.copy_settings(asm_src, pl)
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn_dyn + 1,
              "Agent D: dynamic circuit entity with pre-paste suppresses identical ordinary paste")
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        F["raise"]("on_blueprint_settings_pasted", lua.table_from({
            "source": asm_src, "destination": asm_dyn, "previous_direction": int(asm_dyn.direction),
        }))
        check(int(mods["cd"].counts.paste_noop_skipped or 0) == pn_dyn + 1,
              "Agent D: dynamic circuit entity without same-tick pre-paste never falsely skips blueprint paste")

        # 2e) drop_woken dedup prevents double-wake between on_dropped_into and also_bs drop_into
        # across both connected clients (CLIENT_PORT + CLIENT2_PORT => +2 calls/belts, 0 extra mut wakes).
        _step(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
        di_calls0 = int(mods["ui"].counts.drop_into_calls or 0)
        di_belts0 = int(mods["ui"].counts.drop_into_belts or 0)
        di_dedup0 = int(mods["ui"].counts.drop_into_deduped or 0)
        mut_drop0 = int(g["_f3d74_mut_calls"])
        F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": b_in, "player_index": 1}))
        check(int(mods["ui"].counts.drop_into_calls) == di_calls0 + 2
              and int(mods["ui"].counts.drop_into_belts) == di_belts0 + 2
              and int(mods["ui"].counts.drop_into_deduped) == di_dedup0
              and int(g["_f3d74_mut_calls"]) == mut_drop0,
              "Agent D (#6): two-client drop_into wakes once per client without also_bs double-wake")
    finally:
        lua.eval("""function(anc_mod)
          if _f3d74_orig_mut then anc_mod.on_world_mutated_client = _f3d74_orig_mut end
          _f3d74_orig_mut, _f3d74_mut_calls, _f3d74_geom_calls = nil, nil, nil
        end""")(mods["anchor"])

    # 3) Bounded settings_sig ring cache (~16K cap = 16384).
    cache_ok = bool(lua.eval("""function(cd)
      for i = 1, 16420 do
        cd.set_cached_settings_sig(900000 + i, "s" .. i)
      end
      if cd.get_cached_settings_sig(900001) ~= nil then return false end
      if cd.get_cached_settings_sig(900036) ~= nil then return false end
      if cd.get_cached_settings_sig(900037) ~= "s37" then return false end
      if cd.get_cached_settings_sig(916420) ~= "s16420" then return false end
      cd.set_cached_settings_sig(900037, "s37-upd")
      if cd.get_cached_settings_sig(900037) ~= "s37-upd" then return false end
      if cd.get_cached_settings_sig(900038) ~= "s38" then return false end
      cd.forget_settings_sig(900037)
      return cd.get_cached_settings_sig(900037) == nil
    end""")(mods["cd"]))
    check(cache_ok, "Agent D: settings_sig cache enforces bounded 16384-entry ring eviction and in-place update/forget")


# =============================================================================================
# E. Agent E: Direct transfers/drops, E4 surface lifecycle, E5 teleport cleanup & re-rooting
# =============================================================================================
def test_case_e_surface_lifecycle_drops_and_teleports():
    """Verify fast_transfer, drop_into dedup, E4 surface clear/delete/switch, and E5 teleport cleanup."""
    cx, cy = 2500.5, 2500.5
    mods = _reset_scene(cx, cy)
    _bs_opt("opt_034_master on")
    _bs_opt("anchor_034 on")
    _bs_opt("anchor_chest_034 on")
    _bs_opt("mach_anchor on")
    _bs_opt("det_split on")
    _perf_opt("opt_034_master on")
    _perf_opt("map_inval_034 on")
    _perf_opt("circuit_ev_034 on")

    # 1) fast_transfer with from_player & is_split -> BS.counts.direct_transfer_wakes.
    b_in = spawn("transport-belt", cx - 2.0, cy, force="player", direction=4)
    asm = spawn("assembling-machine-1", cx, cy, force="player")
    asm.set_recipe("iron-gear-wheel")
    b_out = spawn("transport-belt", cx + 2.0, cy, force="player", direction=4)
    ins_in = _wire_inserter("fast-inserter", cx - 1.0, cy, b_in, asm, (cx - 2.0, cy), (cx, cy), 4)
    ins_out = _wire_inserter("fast-inserter", cx + 1.0, cy, asm, b_out, (cx, cy), (cx + 2.0, cy), 4)

    b_cin = spawn("transport-belt", cx - 2.0, cy + 6.0, force="player", direction=4)
    ch = spawn("wooden-chest", cx, cy + 6.0, force="player")
    b_cout = spawn("transport-belt", cx + 2.0, cy + 6.0, force="player", direction=4)
    ins_cin = _wire_inserter("fast-inserter", cx - 1.0, cy + 6.0, b_cin, ch, (cx - 2.0, cy + 6.0), (cx, cy + 6.0), 4)
    ins_cout = _wire_inserter("fast-inserter", cx + 1.0, cy + 6.0, ch, b_cout, (cx, cy + 6.0), (cx + 2.0, cy + 6.0), 4)

    _build_all(b_in, asm, b_out, ins_in, ins_out, b_cin, ch, b_cout, ins_cin, ins_cout)
    _step(6, cx, cy)

    bs = g.storage.f3d.bs
    anc_asm = bs.anchors[int(asm.unit_number)]
    anc_ch = bs.anchors[int(ch.unit_number)]
    lua.eval("""function(b, a1, a2, us)
      a1.wake_in, a1.wake_out, a1.uncertain = nil, nil, nil
      a2.wake_in, a2.wake_out, a2.uncertain, a2.chest_swap, a2.chest_need_audit = nil, nil, nil, nil, nil
      if b.act_due then
        for i = 1, #us do b.act_due[us[i]] = nil end
      end
    end""")(bs, anc_asm, anc_ch, lua.table_from([
        int(ins_in.unit_number), int(ins_out.unit_number),
        int(ins_cin.unit_number), int(ins_cout.unit_number),
    ]))

    dt0 = _cnt_bs(mods, "direct_transfer_wakes")
    now_ft = int(g.game.tick)
    # from_player=True transfers player -> entity: adds items so output inserters (out_u) wake (#4).
    F.fast_transfer(asm, True, False)
    check(_cnt_bs(mods, "direct_transfer_wakes") == dt0 + 1
          and bool(anc_asm.wake_out) is True and anc_asm.wake_in is None
          and bs.act_due[int(ins_out.unit_number)] is not None
          and bs.act_due[int(ins_out.unit_number)].kind == "anchor_wake"
          and int(bs.act_due[int(ins_out.unit_number)].t) == now_ft + 1
          and bs.act_due[int(ins_in.unit_number)] is None,
          "Agent E (#4): fast_transfer(from_player=true) wakes anchor output inserters cleanly")

    # from_player=False transfers entity -> player: frees space so input inserters (in_u) wake (#4).
    F.fast_transfer(ch, False, True)
    check(_cnt_bs(mods, "direct_transfer_wakes") == dt0 + 2
          and bool(anc_ch.chest_need_audit) is True
          and bool(anc_ch.wake_in) is True and anc_ch.wake_out is None
          and bs.act_due[int(ins_cin.unit_number)] is not None
          and bs.act_due[int(ins_cin.unit_number)].kind == "anchor_wake"
          and bs.act_due[int(ins_cout.unit_number)] is None,
          "Agent E (#4): fast_transfer(from_player=false, is_split=true) wakes chest audit & input inserters")

    # 2) on_player_dropped_item_into_entity dedup (was_dropped_into / drop_into_deduped / drop_woken).
    ui = mods["ui"]
    b_in_u = int(b_in.unit_number)
    now_d = int(g.game.tick)
    check(bool(ui.was_dropped_into(b_in_u, now_d)) is False,
          "Agent E: was_dropped_into starts false before drop_into event")

    calls0 = int(ui.counts.drop_into_calls)
    belts0 = int(ui.counts.drop_into_belts)
    dedup0 = int(ui.counts.drop_into_deduped)
    nonb0 = int(ui.counts.drop_into_nonbelts)
    F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": b_in, "player_index": 1}))
    check(int(ui.counts.drop_into_calls) == calls0 + 1
          and int(ui.counts.drop_into_belts) == belts0 + 1
          and int(ui.counts.drop_into_deduped) == dedup0
          and bool(ui.was_dropped_into(b_in_u, now_d)) is True
          and bs.bre[b_in_u * 8 + 1] == "hi",
          "Agent E: first drop_into queues belt read, records was_dropped_into, wakes once")

    # Same-(tick, unit) repeat is deduplicated.
    F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": b_in, "player_index": 1}))
    check(int(ui.counts.drop_into_calls) == calls0 + 2
          and int(ui.counts.drop_into_belts) == belts0 + 1
          and int(ui.counts.drop_into_deduped) == dedup0 + 1,
          "Agent E: same-(tick, unit) drop_into repeat increments drop_into_deduped without duplicate wake")

    # Advance ticks so b.bre drains and tick changes; new drop_into processes normally.
    _step(3, cx, cy)
    check(bool(ui.was_dropped_into(b_in_u, int(g.game.tick))) is False,
          "Agent E: was_dropped_into expires on subsequent tick")
    F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": b_in, "player_index": 1}))
    check(int(ui.counts.drop_into_belts) == belts0 + 2,
          "Agent E: drop_into on new tick after bre drain runs normally")

    # Pre-queued b.bre still calls wake_unit on first drop_into of a new tick (#6).
    _step(1, cx, cy)
    dedup_pre = int(ui.counts.drop_into_deduped)
    belts_pre = int(ui.counts.drop_into_belts)
    woke_pre = bool(lua.eval("""function(b, ent, bu)
      b.bre = b.bre or {}
      b.bre[bu * 8 + 1] = "hi"
      if b.drift then b.drift[bu] = 5 end
      F.handlers[defines.events.on_player_dropped_item_into_entity]({ entity = ent, player_index = 1 })
      return b.drift == nil or b.drift[bu] ~= 5
    end""")(bs, b_in, b_in_u))
    check(int(ui.counts.drop_into_belts) == belts_pre + 1
          and int(ui.counts.drop_into_deduped) == dedup_pre
          and woke_pre,
          "Agent E (#6): pre-queued b.bre skips redundant belt_lanes_changed without skipping belt_sim.wake_unit")

    # Multi-client parity (#6): Client 2 receives bre/was_dropped_into identically to Client 1.
    mods_mc = _reset_scene(cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    _perf_opt("opt_034_master on")
    _bs_opt("opt_034_master on")
    _bs_opt("mach_anchor on")
    b_mc = spawn("transport-belt", cx, cy, force="player", direction=4)
    _build_all(b_mc)
    _step(2, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    b_mc_u = int(b_mc.unit_number)
    F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": b_mc, "player_index": 1}))
    mc_ok = bool(lua.eval("""function(p2, bu)
      local s2 = storage.f3d_extra[p2]
      return s2 and s2.bs and s2.bs.bre and s2.bs.bre[bu * 8 + 1] == "hi"
    end""")(CLIENT2_PORT, b_mc_u))
    check(mc_ok, "Agent E (#6): two-client drop_into fans out on_dropped_into cleanly to Client 2")

    # Restore single-client scene & non-belt drop_into onto chest check.
    mods = _reset_scene(cx, cy)
    _perf_opt("opt_034_master on")
    _perf_opt("circuit_ev_034 on")
    _bs_opt("opt_034_master on")
    _bs_opt("mach_anchor on")
    _bs_opt("anchor_chest_034 on")
    _bs_opt("anchor_chest_model on")
    ch = spawn("wooden-chest", cx + 4.0, cy, force="player")
    b_c = spawn("transport-belt", cx + 2.0, cy, force="player", direction=4)
    ins_c0 = _wire_inserter("fast-inserter", cx + 3.0, cy, b_c, ch, (cx + 2.0, cy), (cx + 4.0, cy), 4)
    _build_all(b_c, ch, ins_c0)
    _step(3, cx, cy)
    anc_ch = g.storage.f3d.bs.anchors[int(ch.unit_number)]
    ui = mods["ui"]
    nonb0 = int(ui.counts.drop_into_nonbelts)
    dt_nb = _cnt_bs(mods, "direct_transfer_wakes")
    anc_ch.chest_need_audit = None
    F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"entity": ch, "player_index": 1}))
    check(int(ui.counts.drop_into_nonbelts) == nonb0 + 1
          and _cnt_bs(mods, "direct_transfer_wakes") == dt_nb + 1
          and bool(anc_ch.chest_need_audit) is True,
          "Agent E: drop_into onto chest wakes chest anchor and increments nonbelts")

    # 3) E4: on_surface_cleared / on_surface_deleted / on_player_changed_surface.
    mods2 = _reset_scene(cx, cy, ports=(CLIENT_PORT, PORT_B))
    _perf_opt("opt_034_master on")
    _perf_opt("map_inval_034 on")
    _perf_opt("circuit_ev_034 on")
    _bs_opt("opt_034_master on")
    _bs_opt("mach_anchor on")
    _bs_opt("scan_chunk_idx on")

    vulcanus = g.game.planets.vulcanus.create_surface()
    surf_tmp = F.make_surface(9, "temp_arena")
    nauvis = g.game.surfaces[1]

    # Put PORT_B on Vulcanus (si=2) so we can verify multi-client surface isolation.
    lua.eval("""function(port_b, vulc, ses)
      local st_b = storage.f3d_extra[port_b]
      local cb = st_b.puppet
      cb.teleport({ x = 8.5, y = 8.5 }, vulc)
      ses.serve(st_b, ses.change_surface, cb)
    end""")(PORT_B, vulcanus, mods2["session"])
    _step(3, cx, cy, ports=(CLIENT_PORT, PORT_B))

    # Build Nauvis entities so scan_chunk_idx, anchors, belts, actors, charted, outbox, evq are populated.
    b_s = spawn("transport-belt", cx, cy, force="player", direction=4)
    ch_s = spawn("wooden-chest", cx + 2.0, cy, force="player")
    ins_s = _wire_inserter("fast-inserter", cx + 1.0, cy, b_s, ch_s, (cx, cy), (cx + 2.0, cy), 4)
    _build_all(b_s, ch_s, ins_s)
    _raise_chunk_charted(0, 0)
    _step(4, cx, cy, ports=(CLIENT_PORT, PORT_B))

    # Attach player to Client 1's puppet and test on_player_changed_surface.
    c_a = g.storage.f3d.puppet
    F.make_player(c_a)
    hints0 = int(mods2["session"].counts.surface_player_hints)
    trans0 = int(mods2["session"].counts.surface_player_transitions)

    # Unassociated player ID does not trigger transition.
    F["raise"]("on_player_changed_surface", lua.table_from({"player_index": 999, "surface_index": 1}))
    check(int(mods2["session"].counts.surface_player_hints) == hints0
          and int(g.storage.f3d.surface_index) == 1,
          "Agent E4: unassociated on_player_changed_surface leaves Client 1 on Nauvis")

    # Associated player teleporting Nauvis -> Vulcanus triggers immediate surface switch & belt_sim reset.
    c_a.teleport(lua.table_from({"x": 12.5, "y": 12.5}), vulcanus)
    check(int(mods2["session"].counts.surface_player_hints) == hints0 + 1
          and int(mods2["session"].counts.surface_player_transitions) == trans0 + 1
          and int(g.storage.f3d.surface_index) == 2,
          "Agent E4: associated on_player_changed_surface switches Client 1 surface_index immediately")
    _step(1, 12.5, 12.5, ports=(CLIENT_PORT, PORT_B))
    check(int(g.storage.f3d.bs.si) == 2
          and g.storage.f3d.bs.belts[int(b_s.unit_number)] is None
          and g.storage.f3d.bs.anchors[int(ch_s.unit_number)] is None,
          "Agent E4: surface switch drops stale Nauvis belt/anchor state cleanly on next tick")

    # Return Client 1 to Nauvis and seed pending streaming/refresh/outbox/charted state on both clients.
    c_a.teleport(lua.table_from({"x": cx, "y": cy}), nauvis)
    _step(2, cx, cy, ports=(CLIENT_PORT, PORT_B))
    send({"t": "focus", "x": fixed(cx), "y": fixed(cy), "r": 64}, port=CLIENT_PORT)
    cx_c, cy_c = _math74.floor(cx / 32), _math74.floor(cy / 32)
    send({"t": "sub", "c": [[cx_c, cy_c]]}, port=CLIENT_PORT)
    _step(3, cx, cy, ports=(CLIENT_PORT, PORT_B))

    lua.eval("""function(port_b)
      local s1 = storage.f3d
      s1.subs = { ["0,0"] = true }
      s1.belt_refresh = { { surface = 1, x = 2500.5, y = 2500.5 }, { surface = 2, x = 5, y = 5 } }
      s1.pipe_refresh = { { surface = 1, cx = 2500.5, cy = 2500.5, box = { left_top = { x = 0, y = 0 }, right_bottom = { x = 1, y = 1 } } } }
      s1.evq = {
        list = {
          { key = "1:e1", si = 1 },
          { key = "2:e2", si = 2 },
        },
        pend = { ["1:e1"] = true, ["2:e2"] = true },
      }
      s1.outbox = {
        { t = "chunk", __bin = "BIN1", __kind = 10, __v = 3, __ckey = "0,0", __si = 1 },
        { t = "ents", __bin = "BIN2", __kind = 11, __v = 3, __ckey = "0,0", __si = 1 },
        { t = "surface", si = 2 },
        { t = "chunk", cx = 1, cy = 1, rs = 2, __ckey = "2:1,1" },
      }
      s1.outbox_head, s1.outbox_tail = 1, 4
      s1.outbox_chunks = { ["0,0"] = 2, ["2:1,1"] = 1 }
      s1.outbox_chunk_wait = { ["0,0"] = 10, ["2:1,1"] = 10 }
      -- Sleeping lab anchor & per-surface sched bucket (#7).
      s1.bs.anchors[999001] = { ou = 999001, is_lab = true, due = nil }
      storage.f3d_sched = storage.f3d_sched or {}
      storage.f3d_sched[1] = { si = 1, ag = {}, src = {} }

      local sb = storage.f3d_extra[port_b]
      sb.subs = { ["0,0"] = true }
      sb.evq = { list = { { key = "2:b1", si = 2 } }, pend = { ["2:b1"] = true } }
      sb.outbox = { { t = "chunk", cx = 0, cy = 0, rs = 2, __ckey = "2:0,0" } }
      sb.outbox_head, sb.outbox_tail = 1, 1
    end""")(PORT_B)

    clr0 = int(mods2["session"].counts.surface_clear_retires)
    nauvis.clear()
    # Immediately after clear (before tick), s.bs and storage.f3d_sched[1] must already be retired (#7),
    # and __bin frames for si=1 retired while leaving surface=2 marker and si=2 chunk in s1.outbox.
    clear_ok = bool(lua.eval("""function(port_b)
      local s1 = storage.f3d
      if next(s1.subs or {}) ~= nil then return false end
      if #(s1.belt_refresh or {}) ~= 1 or s1.belt_refresh[1].surface ~= 2 then return false end
      if #(s1.pipe_refresh or {}) ~= 0 then return false end
      if not (s1.evq and #s1.evq.list == 1 and s1.evq.list[1].si == 2) then return false end
      if s1.scan_chunk_idx ~= nil then return false end
      if s1.charted and s1.charted.surfaces and s1.charted.surfaces[1] ~= nil then return false end
      local has_si1, has_si2, has_surf = false, false, false
      for i = (s1.outbox_head or 1), (s1.outbox_tail or 0) do
        local m = s1.outbox[i]
        if m and (m.rs == 1 or m.__si == 1 or m.__ckey == "0,0") then has_si1 = true end
        if m and m.t == "surface" and m.si == 2 then has_surf = true end
        if m and m.rs == 2 then has_si2 = true end
      end
      s1.outbox, s1.outbox_head, s1.outbox_tail = {}, 1, 0
      s1.outbox_chunks, s1.outbox_chunk_wait = {}, {}
      if has_si1 or not has_surf or not has_si2 then return false end
      local sb = storage.f3d_extra[port_b]
      if not (sb.subs and sb.subs["0,0"] and sb.evq and #sb.evq.list == 1) then return false end
      if not (sb.outbox and sb.outbox[1] and sb.outbox[1].rs == 2) then return false end
      sb.outbox, sb.outbox_head, sb.outbox_tail = {}, 1, 0
      sb.outbox_chunks, sb.outbox_chunk_wait = {}, {}
      return true
    end""")(PORT_B))
    check(g.storage.f3d.bs is None
          and lua.eval("storage.f3d_sched and storage.f3d_sched[1]") is None,
          "Agent E4 (#7): on_surface_cleared immediately drops matching s.bs (incl. sleeping anchors) and f3d_sched[si]")
    _step(3, cx, cy, ports=(CLIENT_PORT, PORT_B))
    check(int(mods2["session"].counts.surface_clear_retires) >= clr0 + 2 and clear_ok,
          "Agent E4 (#7): on_surface_cleared retires Nauvis __bin frames before surface markers & preserves Vulcanus")

    # Dead Nauvis belts/actors/anchors clean out cleanly without error on tick.
    check(g.storage.f3d.bs.belts[int(b_s.unit_number)] is None
          and g.storage.f3d.bs.anchors[int(ch_s.unit_number)] is None
          and g.storage.f3d.bs.actors[int(ins_s.unit_number)] is None,
          "Agent E4: cleared-surface belts, actors, and anchors retire cleanly without error")

    # on_surface_deleted retires view_si & charted & pending state for deleted surface 9.
    lua.eval("""function(mi)
      local s1 = storage.f3d
      s1.view_si, s1.view_at, s1.view_from = 9, { x = 1, y = 1 }, { x = 0, y = 0 }
      mi.note_chunk_charted(9, "player", 0, 0)
      s1.outbox[#s1.outbox + 1] = { t = "chunk", cx = 0, cy = 0, rs = 9, __ckey = "9:0,0" }
      s1.outbox_tail = #s1.outbox
    end""")(mods2["map_inval"])
    del0 = int(mods2["session"].counts.surface_delete_retires)
    g.game.delete_surface(surf_tmp)
    check(int(mods2["session"].counts.surface_delete_retires) >= del0 + 2
          and g.storage.f3d.view_si is None
          and lua.eval("storage.f3d.charted and storage.f3d.charted.surfaces[9]") is None,
          "Agent E4: on_surface_deleted clears view_si, charted state, and outbox for deleted surface")

    # 4) E5: on_entity_teleported (same-surface A->B->C, cross-surface, deleted surface).
    ax, ay = 3000.5, 3000.5
    bx, by = 3064.5, 3000.5
    ccx, ccy = 3128.5, 3000.5
    ch_abc = [[_math74.floor(px / 32) + dx, _math74.floor(py / 32) + dy]
              for px, py in ((ax, ay), (bx, by), (ccx, ccy))
              for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
    mods3 = _reset_scene(ax, ay, radius=192, chunks=ch_abc, bfar_n=192)
    _bs_opt("opt_034_master on")
    _bs_opt("anchor_034 on")
    _bs_opt("anchor_chest_034 on")
    _bs_opt("mach_anchor on")
    _bs_opt("hand_geom_034 on")
    _bs_opt("scan_chunk_idx on")
    _bs_opt("det_split on")
    _perf_opt("opt_034_master on")
    _perf_opt("circuit_ev_034 on")
    _perf_opt("obs_cache_034 on")

    # A -> B -> C same-surface chest + belt + inserter links + chest_grid.
    b_src = spawn("transport-belt", ax - 2.0, ay, force="player", direction=4)
    ch_tp = spawn("wooden-chest", ax, ay, force="player")
    ins_a = _wire_inserter("fast-inserter", ax - 1.0, ay, b_src, ch_tp, (ax - 2.0, ay), (ax, ay), 4)
    b_tp = spawn("transport-belt", ax + 4.0, ay, force="player", direction=4)
    ins_btp = _wire_inserter("fast-inserter", ax + 5.0, ay, b_tp, None, (ax + 4.0, ay), (ax + 6.0, ay), 4)
    _build_all(b_src, ch_tp, ins_a, b_tp, ins_btp)
    _step(5, ax, ay, radius=192)

    bs3 = g.storage.f3d.bs
    ch_u, b_tp_u = int(ch_tp.unit_number), int(b_tp.unit_number)
    ins_a_u, ins_btp_u = int(ins_a.unit_number), int(ins_btp.unit_number)
    cg_key_a = bs3.anchors[ch_u].cg_key
    check(bs3.anchors[ch_u] is not None and bool(bs3.chest_grid[cg_key_a][ch_u])
          and bs3.belts[b_tp_u] is not None and int(bs3.actors[ins_btp_u][2]) == b_tp_u,
          "Agent E5: A->B->C setup anchors, chest_grid, and belt links at A")

    # Teleport A -> B.
    ch_tp.position = lua.table_from({"x": bx, "y": by})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": ch_tp, "old_position": lua.table_from({"x": ax, "y": ay}), "old_surface_index": 1,
    }))
    b_tp.position = lua.table_from({"x": bx + 4.0, "y": by})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_tp, "old_position": lua.table_from({"x": ax + 4.0, "y": ay}), "old_surface_index": 1,
    }))
    check(bs3.anchors[ch_u] is None
          and (bs3.chest_grid[cg_key_a] is None or bs3.chest_grid[cg_key_a][ch_u] is None)
          and bs3.belts[b_tp_u] is None
          and bs3.actors[ins_a_u][13] is None
          and bs3.actors[ins_btp_u] is None,
          "Agent E5: teleport A->B cleans old anchor, chest_grid cell, belt, and actor links")

    # Re-root at B with a destination inserter & step ticks at B.
    b_bsrc = spawn("transport-belt", bx - 2.0, by, force="player", direction=4)
    ins_b = _wire_inserter("fast-inserter", bx - 1.0, by, b_bsrc, ch_tp, (bx - 2.0, by), (bx, by), 4)
    _build_all(b_bsrc, ins_b)
    send({"t": "focus", "x": fixed(bx), "y": fixed(by), "r": 64})
    msgs_b = _step(8, bx, by).get(CLIENT_PORT, [])
    dels_b = {m.get("u") for m in of_type(msgs_b, "del")}
    cg_key_b = bs3.anchors[ch_u] and bs3.anchors[ch_u].cg_key
    check(ch_u in dels_b and b_tp_u in dels_b
          and bs3.anchors[ch_u] is not None and cg_key_b is not None and cg_key_b != cg_key_a
          and bool(bs3.chest_grid[cg_key_b][ch_u])
          and bs3.belts[b_tp_u] is not None,
          "Agent E5: teleport A->B emits del for old pos and re-roots chest_grid/anchor/belt at B")

    # Teleport B -> C.
    ch_tp.position = lua.table_from({"x": ccx, "y": ccy})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": ch_tp, "old_position": lua.table_from({"x": bx, "y": by}), "old_surface_index": 1,
    }))
    b_tp.position = lua.table_from({"x": ccx + 4.0, "y": ccy})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_tp, "old_position": lua.table_from({"x": bx + 4.0, "y": by}), "old_surface_index": 1,
    }))
    check(bs3.anchors[ch_u] is None and bs3.chest_grid[cg_key_b] is None and bs3.belts[b_tp_u] is None,
          "Agent E5: teleport B->C cleans B's anchor, chest_grid cell, and belt")

    b_csrc = spawn("transport-belt", ccx - 2.0, ccy, force="player", direction=4)
    ins_c = _wire_inserter("fast-inserter", ccx - 1.0, ccy, b_csrc, ch_tp, (ccx - 2.0, ccy), (ccx, ccy), 4)
    _build_all(b_csrc, ins_c)
    send({"t": "focus", "x": fixed(ccx), "y": fixed(ccy), "r": 64})
    _step(8, ccx, ccy)
    cg_key_c = bs3.anchors[ch_u] and bs3.anchors[ch_u].cg_key
    check(bs3.anchors[ch_u] is not None and cg_key_c is not None and cg_key_c != cg_key_b
          and bs3.belts[b_tp_u] is not None and bs3.chest_grid[cg_key_a] is None and bs3.chest_grid[cg_key_b] is None,
          "Agent E5: teleport B->C re-roots cleanly at C with zero stale A/B grid residue")

    # Cross-surface teleport (Nauvis si=1 -> Vulcanus si=2).
    vulc = g.game.planets.vulcanus.create_surface()
    lua.eval("""function(b_ent, vulc, nx, ny)
      local d = F.datas[b_ent]
      local old_s = d.surface
      for i, other in ipairs(old_s.entities) do
        if other == b_ent then table.remove(old_s.entities, i); break end
      end
      vulc.entities[#vulc.entities + 1] = b_ent
      d.surface = vulc
      d.position = { x = nx, y = ny }
    end""")(b_tp, vulc, 16.5, 16.5)
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_tp, "old_position": lua.table_from({"x": ccx + 4.0, "y": ccy}), "old_surface_index": 1,
    }))
    check(bs3.belts[b_tp_u] is None
          and any(int(entry[1]) == 1 and int(entry[4]) == b_tp_u for entry in (bs3.dirty or {}).values()),
          "Agent E5: cross-surface teleport drops old Nauvis belt and records dirty origin")

    c_main = g.storage.f3d.puppet
    F.make_player(c_main)
    c_main.teleport(lua.table_from({"x": 16.5, "y": 16.5}), vulc)
    send({"t": "focus", "x": fixed(16.5), "y": fixed(16.5), "r": 64})
    send({"t": "sub", "c": [[0, 0]]})
    send({"t": "bfar", "r": 0, "n": 64, "m": 0})
    _step(6, 16.5, 16.5)
    check(int(g.storage.f3d.bs.si) == 2 and g.storage.f3d.bs.belts[b_tp_u] is not None,
          "Agent E5: cross-surface teleport re-roots belt cleanly on destination surface Vulcanus")

    # Deleted old_surface_index teleport: no crash, stale refresh pruned, destination re-roots.
    surf_del = F.make_surface(10, "deleted_tmp")
    b_del_src = spawn("transport-belt", 20.5, 20.5, force="player", direction=4)
    _build_all(b_del_src)
    lua.eval("""function()
      local s = storage.f3d
      s.belt_refresh = { { surface = 10, x = 5.5, y = 5.5 } }
      s.pipe_refresh = { { surface = 10, cx = 5.5, cy = 5.5, box = { left_top = { x = 4.5, y = 4.5 }, right_bottom = { x = 6.5, y = 6.5 } } } }
    end""")()
    g.game.delete_surface(surf_del)
    c_main.teleport(lua.table_from({"x": 20.5, "y": 20.5}), g.game.surfaces[1])
    send({"t": "focus", "x": fixed(20.5), "y": fixed(20.5), "r": 64})
    send({"t": "sub", "c": [[0, 0]]})
    _step(3, 20.5, 20.5)
    b_del_src.position = lua.table_from({"x": 22.5, "y": 20.5})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_del_src, "old_position": lua.table_from({"x": 5.5, "y": 5.5}), "old_surface_index": 10,
    }))
    _step(4, 20.5, 20.5)
    check(len(to_py(g.storage.f3d.belt_refresh or lua.table())) == 0
          and len(to_py(g.storage.f3d.pipe_refresh or lua.table())) == 0
          and g.storage.f3d.bs.belts[int(b_del_src.unit_number)] is not None,
          "Agent E5: teleport from deleted surface safely prunes stale refresh entries and re-roots at destination")

    # Script teleport with anchor_chest_034 ON, hand_geom_034 OFF, and circuit_ev_034 OFF (#8).
    _perf_opt("circuit_ev_034 off")
    _bs_opt("anchor_chest_034 on")
    _bs_opt("hand_geom_034 off")
    dx0, dy0 = 3200.5, 3200.5
    send({"t": "focus", "x": fixed(dx0), "y": fixed(dy0), "r": 64})
    send({"t": "sub", "c": [[99, 99], [100, 99], [99, 100], [100, 100], [101, 100]]})
    _step(8, dx0, dy0)
    b_ind = spawn("transport-belt", dx0, dy0, force="player", direction=4)
    ch_ind = spawn("wooden-chest", dx0 + 2.0, dy0, force="player")
    ins_ind = _wire_inserter("fast-inserter", dx0 + 1.0, dy0, b_ind, ch_ind, (dx0, dy0), (dx0 + 2.0, dy0), 4)
    _build_all(b_ind, ch_ind, ins_ind)
    _step(10, dx0, dy0)
    ch_ind_u, b_ind_u = int(ch_ind.unit_number), int(b_ind.unit_number)
    old_cg = g.storage.f3d.bs.anchors[ch_ind_u].cg_key
    ch_ind.position = lua.table_from({"x": dx0 + 48.0, "y": dy0})
    b_ind.position = lua.table_from({"x": dx0 + 46.0, "y": dy0})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": ch_ind, "old_position": lua.table_from({"x": dx0 + 2.0, "y": dy0}), "old_surface_index": 1,
    }))
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_ind, "old_position": lua.table_from({"x": dx0, "y": dy0}), "old_surface_index": 1,
    }))
    check(g.storage.f3d.bs.anchors[ch_ind_u] is None
          and g.storage.f3d.bs.belts[b_ind_u] is None
          and (g.storage.f3d.bs.chest_grid[old_cg] is None or not g.storage.f3d.bs.chest_grid[old_cg][ch_ind_u]),
          "Agent E5 (#8): script teleport cleans anchor/chest_grid/belt with anchor_chest_034 on & hand/circuit off")


# =============================================================================================
# F. Agent F & Coordinator: Switch independence, opt_034_master=false, & reset kind='all'
# =============================================================================================
def test_case_f_switches_master_and_reset_all():
    """Verify anchor_034/circuit_ev_034 independence, opt_034_master=false + zero profile overhead, and kind='all'."""
    # 1) Enabling anchor_034 alone does NOT force circuit_ev_034 on.
    cx, cy = 3500.5, 3500.5
    mods = _reset_scene(cx, cy)
    _bs_opt("opt_034_master on")
    _bs_opt("anchor_034 on")
    _bs_opt("mach_anchor on")
    _perf_opt("opt_034_master on")
    _perf_opt("circuit_ev_034 off")

    check(bool(mods["perf"].exp("circuit_ev_034")) is False,
          "Agent F: anchor_034=on leaves perf.exp('circuit_ev_034')=false")

    b_ro = spawn("transport-belt", cx - 2.0, cy, force="player", direction=4)
    asm_ro = spawn("assembling-machine-1", cx, cy, force="player")
    asm_ro.get_or_create_control_behavior().circuit_read_contents = True
    ins_ro = _wire_inserter("fast-inserter", cx - 1.0, cy, b_ro, asm_ro, (cx - 2.0, cy), (cx, cy), 4)
    _build_all(b_ro, asm_ro, ins_ro)
    _step(4, cx, cy)

    anc_ro = g.storage.f3d.bs.anchors[int(asm_ro.unit_number)]
    check(anc_ro.cb_kind is None and bool(anc_ro.has_cb) is True,
          "Agent F: anchor_034=on alone keeps circ034()=false (readonly CB uses legacy has_cb=true)")

    g.game.forces.player.technologies["automation"].researched = True
    F["raise"]("on_research_finished", lua.table_from({"research": g.game.forces.player.technologies["automation"]}))
    check(g.storage.f3d_research_kind is None,
          "Agent F: anchor_034=on alone does not activate circuit_ev_034 research classifier")

    _perf_opt("circuit_ev_034 on")
    _step(2, cx, cy)
    check(anc_ro.cb_kind == "readonly" and bool(anc_ro.has_cb) is False,
          "Agent F: explicitly enabling circuit_ev_034 classifies readonly CB independently")

    # 2) opt_034_master=false restores legacy fallback behavior across modules with zero recipe_events profile overhead.
    mods2 = _reset_scene(cx, cy)
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "iron-gear-wheel"})
    F.craft_events["iron-gear-wheel"] = 997491
    mods2["rev"].register()

    for bs_sw in ("anchor_034 on", "anchor_chest_034 on", "craft_events_034 on",
                  "craft_events_count_only on", "hand_geom_034 on", "drill_sched_034 on"):
        _bs_opt(bs_sw)
    for pf_sw in ("obs_cache_034 on", "lod_opt_034 on", "map_inval_034 on", "circuit_ev_034 on", "prof_034 on"):
        _perf_opt(pf_sw)

    # First check zero recipe_events profile overhead when f3d-craft-events is disabled/unregistered.
    mods2["profile"].toggle()
    mods2["profile"].trace(3)
    _step(3, cx, cy)
    _perf_opt("opt_034_master off")
    _bs_opt("opt_034_master off")

    for sw in ("obs_cache_034", "lod_opt_034", "map_inval_034", "circuit_ev_034", "prof_034"):
        check(bool(mods2["perf"].exp(sw)) is False, f"Agent F: opt_034_master=off forces perf.exp('{sw}')=false")
    check(bool(mods2["profile"].prof034_on()) is False
          and bool(mods2["map_inval"].map034()) is False
          and bool(mods2["rev"].is_recipe_subscribed("iron-gear-wheel")) is False,
          "Agent F: opt_034_master=off disables prof034, map034, and recipe_events subscription")

    # Legacy map rechart invalidation vs dedup.
    lua.execute('F.charted["0,0"] = true')
    lb0 = int(mods2["world"].counts["lod_bumps"])
    rskip0 = int(mods2["map"].counts["rechart_skipped"])
    _raise_chunk_charted(0, 0)
    check(int(mods2["world"].counts["lod_bumps"]) > lb0
          and int(mods2["map"].counts["rechart_skipped"]) == rskip0,
          "Agent F: opt_034_master=off restores legacy rechart lod_bumps without rechart_skipped")

    # Legacy obs_cache invalidation on non-mutating UDP packet.
    b_obs = spawn("transport-belt", cx, cy, force="player", direction=4)
    lua.eval("""function(u)
      local obs = package.loaded["scripts.obs_cache"]
      obs.reset()
      local t = game.tick
      obs.put_line_obs(1, u, 1, t, obs.mutation_gen(1, u), { { name = "iron-plate", pos = 0.25 } })
    end""")(int(b_obs.unit_number))
    inv_obs0 = int(mods2["obs"].counts.invalidations)
    send({"t": "focus", "x": fixed(cx + 1.0), "y": fixed(cy), "r": 64})
    check(int(mods2["obs"].counts.invalidations) > inv_obs0,
          "Agent F: opt_034_master=off restores legacy obs_cache UDP packet invalidation")

    # Legacy chest fallback (anchor_chest_034 on + opt_034_master off + anchor_chest_model off).
    ch_leg = spawn("wooden-chest", cx + 2.0, cy, force="player")
    ins_leg = _wire_inserter("fast-inserter", cx + 1.0, cy, b_obs, ch_leg, (cx, cy), (cx + 2.0, cy), 4)
    asm_leg = spawn("assembling-machine-1", cx + 6.0, cy, force="player")
    asm_leg.set_recipe("iron-gear-wheel")
    _build_all(b_obs, ch_leg, ins_leg, asm_leg)
    _step(4, cx, cy)
    anc_leg = g.storage.f3d.bs.anchors[int(ch_leg.unit_number)]
    check(bool(anc_leg.chest_closed) is False,
          "Agent F: opt_034_master=off keeps closed-chest prediction off (legacy chest fallback)")

    # Craft event callback under opt_034_master=off records zero craft stats and zero cb.craft profile overhead.
    F.handlers[997491](lua.table_from({
        "name": 997491, "tick": int(g.game.tick), "entity": asm_leg,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
    }))
    _step(2, cx, cy)
    snap_off = to_py(mods2["profile"].snapshot())
    check(int(mods2["rev"].stats().cb_craft_total) == 0
          and g.storage.f3d.bs.craft_evq is None
          and "craft" not in ((snap_off.get("callbacks") if isinstance(snap_off, dict) else None) or {}),
          "Agent F: opt_034_master=off produces zero craft stats and zero cb.craft profile overhead")

    # Also verify disabled f3d-craft-events=false skips profile.run('recipe_events', ...) completely.
    mods_z = _reset_scene(cx, cy)
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})
    mods_z["rev"].register()
    _perf_opt("opt_034_master on")
    _perf_opt("prof_034 on")
    mods_z["profile"].toggle()
    _step(5, cx, cy)
    snap_z = to_py(mods_z["profile"].snapshot())
    check(bool(mods_z["rev"].enabled()) is False
          and "recipe_events" not in (snap_z.get("alloc") or {})
          and "craft" not in (snap_z.get("callbacks") or {}),
          "Agent F: disabled f3d-craft-events incurs zero recipe_events profile overhead")

    # 3) Research effect kind='all' invalidates BOTH drills AND inserters (belt_sim.lua & belt_sim_anchor.lua).
    for sched_w_mode in ("on", "off"):
        mods_r = _reset_scene(cx, cy)
        _perf_opt("opt_034_master on")
        _perf_opt("circuit_ev_034 on")
        _bs_opt("opt_034_master on")
        _bs_opt("mach_anchor on")
        _bs_opt("drill_sched_034 on")
        _bs_opt("hand_puts on")
        _bs_opt("hand_takes on")
        _bs_opt("det_split on")
        _bs_opt(f"sched_world {sched_w_mode}")

        ore, dbelt, drill = _wire_drill(cx - 6.0, cy, cx - 4.0, cy, speed_bonus=1.0, prod_bonus=0.25)
        b_in = spawn("transport-belt", cx - 2.0, cy + 4.0, force="player", direction=4)
        asm_r = spawn("assembling-machine-1", cx, cy + 4.0, force="player")
        asm_r.set_recipe("iron-gear-wheel")
        asm_r.status = g.defines.entity_status.working
        b_out = spawn("transport-belt", cx + 2.0, cy + 4.0, force="player", direction=4)
        ins_in = _wire_inserter("fast-inserter", cx - 1.0, cy + 4.0, b_in, asm_r, (cx - 2.0, cy + 4.0), (cx, cy + 4.0), 4)
        ins_out = _wire_inserter("fast-inserter", cx + 1.0, cy + 4.0, asm_r, b_out, (cx, cy + 4.0), (cx + 2.0, cy + 4.0), 4)
        _build_all(ore, dbelt, drill, b_in, asm_r, b_out, ins_in, ins_out)
        _step(6, cx, cy)

        bs_r = g.storage.f3d.bs
        sched_r = mods_r["sched"]
        dr_u = int(drill.unit_number)
        asm_u = int(asm_r.unit_number)
        in_u, out_u = int(ins_in.unit_number), int(ins_out.unit_number)

        # Warm actors/anchor and schedule act_due entries so we verify full cancellation + invalidation.
        now_r = int(g.game.tick)
        info0 = to_py(lua.eval("""function(b, dr_u, asm_u, in_u, out_u, sched, t)
          local actq = b.act_due or {}
          b.actors[in_u].conf = 1000
          b.actors[out_u].conf = 1000
          local anc = b.anchors[asm_u]
          anc.conf = 900
          anc.r_energy = 0.5
          anc.spd = 0.5
          anc.pb = 0.1
          anc.pred_tick = t + 40
          anc.craft_covered = true
          anc.wake_in, anc.wake_out = nil, nil
          b.act_due = b.act_due or {}
          b.act_due[dr_u] = { t = t + 20, kind = "sched" }
          b.act_due[in_u] = { t = t + 20, kind = "hand" }
          b.act_due[out_u] = { t = t + 20, kind = "hand" }
          local sctx = (storage.f3d_sched and storage.f3d_sched[1]) or b
          local kd = sctx.src[dr_u * 8 + sched.KIND_DRILL]
          local kb = sctx.src[dr_u * 8 + sched.KIND_BONUS]
          return {
            seq_d = kd and kd.seq or -1,
            seq_b = kb and kb.seq or -1,
            raw_b = kb and kb.dr_raw or -1,
          }
        end""")(bs_r, dr_u, asm_u, in_u, out_u, sched_r, now_r))
        check(info0["seq_d"] >= 0 and info0["seq_b"] >= 0 and float(info0["raw_b"]) > 0,
              f"Agent F (sched_world={sched_w_mode}): drill primary & bonus sources active before reset")

        # Simulate research reset changing both drill bonus and force state -> raises kind='all'.
        drill.productivity_bonus = 0.0
        drill.speed_bonus = 0.0
        F["raise"]("on_force_reset", lua.table_from({"force": g.game.forces.player}))

        res_all = to_py(lua.eval("""function(b, dr_u, asm_u, in_u, out_u, sched, t)
          local sctx = (storage.f3d_sched and storage.f3d_sched[1]) or b
          local kd = sctx.src[dr_u * 8 + sched.KIND_DRILL]
          local kb = sctx.src[dr_u * 8 + sched.KIND_BONUS]
          local anc = b.anchors[asm_u]
          return {
            kind = storage.f3d_research_kind,
            seq_d = kd and kd.seq or -1,
            seq_b = kb and kb.seq or -1,
            raw_b = kb and kb.dr_raw or -1,
            s_b = kb and kb.s or -1,
            in_conf = b.actors[in_u].conf,
            out_conf = b.actors[out_u].conf,
            due_dr = b.act_due[dr_u] ~= nil,
            due_in = b.act_due[in_u] ~= nil,
            due_out = b.act_due[out_u] ~= nil,
            anc_conf = anc.conf,
            anc_re = anc.r_energy,
            anc_spd = anc.spd,
            anc_pb = anc.pb,
            anc_pt = anc.pred_tick,
            anc_cc = anc.craft_covered,
            anc_wi = anc.wake_in == true,
            anc_wo = anc.wake_out == true,
            anc_due = anc.due,
          }
        end""")(bs_r, dr_u, asm_u, in_u, out_u, sched_r, now_r))

        check(res_all["kind"] == "all",
              f"Agent F (sched_world={sched_w_mode}): on_force_reset classifies research kind='all'")
        check(int(res_all["seq_d"]) > int(info0["seq_d"])
              and int(res_all["seq_b"]) > int(info0["seq_b"])
              and float(res_all["raw_b"]) == 0.0
              and int(res_all["s_b"]) == int(sched_r.OFF)
              and res_all["due_dr"] is False,
              f"Agent F (sched_world={sched_w_mode}): kind='all' invalidates drills & cancels drill ACTQ")
        check(int(res_all.get("in_conf") or 0) == 0 and int(res_all.get("out_conf") or 0) == 0
              and res_all["due_in"] is False and res_all["due_out"] is False,
              f"Agent F (sched_world={sched_w_mode}): kind='all' invalidates inserters & cancels inserter ACTQ")
        check(int(res_all.get("anc_conf") or 0) == 0 and res_all.get("anc_re") is None
              and res_all.get("anc_spd") is None and res_all.get("anc_pb") is None
              and res_all.get("anc_pt") is None and res_all.get("anc_cc") is None
              and res_all["anc_wi"] is True and res_all["anc_wo"] is True
              and int(res_all["anc_due"]) == now_r + 1,
              f"Agent F (sched_world={sched_w_mode}): kind='all' invalidates machine anchor AND wakes inserter links")

    F.craft_events = lua.table()
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})


fresh_world()
test_case_a_map_and_map_inval_split()
test_case_b_assembler_events_and_chest_grid()
test_case_c_recipe_allowlist_and_modes()
test_case_d_event_dedup_and_pastes()
test_case_e_surface_lifecycle_drops_and_teleports()
test_case_f_switches_master_and_reset_all()
fresh_world()
