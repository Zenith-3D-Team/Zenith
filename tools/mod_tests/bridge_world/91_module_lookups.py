# Bridge test slice 91_module_lookups.py
# The modules of the bridge that tell each other of what happens (loaded.lua). Factorio keeps a mod's files in
# package.loaded as "__factorio-3d-bridge__/scripts/<name>.lua" and not as "scripts.<name>", and has no require at run
# time: up to 0.3.3 every such look-up worked here and found nothing in the game. In this slice the short names are
# taken away once the mod is loaded, as in the game.
#   1. Each notice arrives: built, rotated, set, moved by a script, researched, put in or taken by hand, and the
#      other look-ups find their module.
#   2. `/f3d-perf world_notices off`: none arrives.
#   3. An error in one is the barrier's: the client still gets the entity.
#   4. An inserter anchored to a machine keeps its next look when something happens to it.
#   5. Another team's research counts once, whichever client's turn comes first.

LX, LY = 4200.5, 4200.5
LU_HELLO = {"t": "hello", "v": 1, "sid": "lookups", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1}


def lu_cmd(name, text):
    out = F.commands[name](lua.table_from({"name": name, "parameter": text}))
    return out


def lu_world():
    fresh_world()
    lua.execute("""
    LU, LU_N = {}, {}
    for k, v in pairs(package.loaded) do
      local n = type(k) == "string" and k:match("^scripts%.(.+)$")
      if n then LU[n] = v end
    end
    for n, v in pairs(LU) do
      package.loaded["scripts." .. n] = nil
      package.loaded["__factorio-3d-bridge__/scripts/" .. n .. ".lua"] = v
    end
    LU_was_require = LU_was_require or require
    require = function() error("Require can't be used outside of control.lua parsing") end
    for m, fns in pairs({ belt_sim = { "on_world_mutated", "on_entity_teleported", "on_research_labs", "on_research_effect" },
        obs_cache = { "invalidate_entity", "invalidate_geometry" }, inserters = { "invalidate_geometry" } }) do
      for _, f in ipairs(fns) do
        local was, key = LU[m][f], m .. "." .. f
        LU[m][f] = function(a, b, ...)
          LU_N[key] = (LU_N[key] or 0) + 1
          if f == "on_world_mutated" then LU_N["reason " .. tostring(b)] = (LU_N["reason " .. tostring(b)] or 0) + 1 end
          return was(a, b, ...)
        end
      end
    end
    """)


def lu_heard(fn):
    lua.execute("LU_N = {}")
    fn()
    return {str(k): int(v) for k, v in g.LU_N.items()}


def lu_stand():
    lu_world()
    send(LU_HELLO)
    send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    send({"t": "sub", "c": [[int(LX // 32), int(LY // 32)]]})
    tick(4)
    take()


def lu_research(done=True, effects=None):
    tech = lua.table_from({"name": "mining-productivity-1", "valid": True, "researched": done,
                           "force": g.game.forces["player"],
                           "prototype": lua.table_from({"effects": lua.table_from(effects or [])})})
    return tech


try:
    lu_stand()
    check(lua.eval("package.loaded['scripts.belt_sim'] == nil") is True, "module look-ups: the short names are gone, as in the game")
    lu_belt = spawn("transport-belt", LX, LY, force="player", direction=4)
    lu_ins = spawn("inserter", LX, LY + 1, force="player")
    lu_chest = spawn("wooden-chest", LX, LY + 2, force="player")

    lu_kinds = {
        "built": (lambda: F["raise"]("script_raised_built", lua.table_from({"entity": lu_belt})),
                  ("reason entity",)),
        "rotated": (lambda: F["raise"]("on_player_rotated_entity", lua.table_from({"entity": lu_belt, "player_index": 1})),
                    ("reason entity", "obs_cache.invalidate_entity", "obs_cache.invalidate_geometry")),
        "a building's screen closed": (lambda: F["raise"]("on_gui_closed", lua.table_from({"entity": lu_ins, "player_index": 1})),
                                       ("reason configured", "obs_cache.invalidate_geometry")),
        "fast transfer": (lambda: F["raise"]("on_player_fast_transferred", lua.table_from(
            {"entity": lu_chest, "player_index": 1, "from_player": True, "is_split": False})), ("reason fast_transfer",)),
        "dropped into": (lambda: F["raise"]("on_player_dropped_item_into_entity", lua.table_from(
            {"entity": lu_chest, "player_index": 1})), ("reason drop_into",)),
        "moved by a script": (lambda: F["raise"]("script_raised_teleported", lua.table_from(
            {"entity": lu_belt, "old_surface_index": 1, "old_position": lua.table_from({"x": LX - 3, "y": LY})})),
            ("belt_sim.on_entity_teleported", "obs_cache.invalidate_geometry")),
        "research done": (lambda: F["raise"]("on_research_finished", lua.table_from(
            {"research": lu_research(effects=[lua.table_from({"type": "mining-drill-productivity-bonus"})])})),
            ("belt_sim.on_research_labs", "belt_sim.on_research_effect")),
        "research started": (lambda: F["raise"]("on_research_started", lua.table_from({"research": lu_research(False)})),
                             ("belt_sim.on_research_labs",)),
    }
    for lu_what, (lu_do, lu_want) in lu_kinds.items():
        lu_got = lu_heard(lu_do)
        check(all(lu_got.get(w, 0) >= 1 for w in lu_want), f"module look-ups, {lu_what}: told ({lu_want}; heard {lu_got})")

    # (The path a session with circuit_ev_034 off takes: the hands' and the observations' own notices.)
    lu_cmd("f3d-perf", "circuit_ev_034 off")
    lu_got = lu_heard(lambda: F["raise"]("script_raised_teleported", lua.table_from(
        {"entity": lu_ins, "old_surface_index": 1, "old_position": lua.table_from({"x": LX - 3, "y": LY})})))
    check(all(lu_got.get(w, 0) >= 1 for w in ("inserters.invalidate_geometry", "obs_cache.invalidate_geometry",
                                              "belt_sim.on_entity_teleported")),
          f"module look-ups, circuit_ev_034 off: a moved inserter's hand forgotten ({lu_got})")
    lu_cmd("f3d-perf", "circuit_ev_034 default")
    check(lua.eval("""(function()
      local r, s, b = LU.loaded.get("recipe_events"), LU.loaded.get("session"), LU.loaded.get("belt_sim")
      return r == LU.recipe_events and s == LU.session and b == LU.belt_sim and r ~= nil and s.first_state() == storage.f3d
        and LU.belt_sim_options.fs_cap_share() ~= nil
    end)()""") is True, "module look-ups: recipe events, session and belt_sim are found")

    # 2. The switch.
    lu_cmd("f3d-perf", "world_notices off")
    lu_silent = {}
    for lu_what, (lu_do, lu_want) in lu_kinds.items():
        lu_got = lu_heard(lu_do)
        lu_silent.update({f"{lu_what}: {k}": n for k, n in lu_got.items() if k.startswith(("belt_sim.", "obs_cache.invalidate_geometry"))})
    check(not lu_silent, f"/f3d-perf world_notices off: none is told, as up to 0.3.3 ({lu_silent})")
    lu_cmd("f3d-perf", "world_notices default")

    # 3. An error.
    lua.execute("LU_was = LU.belt_sim.on_world_mutated; LU.belt_sim.on_world_mutated = function() error('lookups test') end; "
                "LU.barrier.rethrow = false")
    take()
    lu_new = spawn("wooden-chest", LX + 4, LY, force="player")
    F["raise"]("script_raised_built", lua.table_from({"entity": lu_new}))
    tick(3)
    lu_msgs = take()
    lu_sent = [m for m in of_type(lu_msgs, "add") if lu_new.unit_number in m["e"][:2]]
    lu_said = [str(line) for line in lua.eval("LU.barrier.report()").values()]
    lua.execute("LU.belt_sim.on_world_mutated = LU_was; LU.barrier.rethrow = true; LU.barrier.forget('notice_on_world_mutated')")
    check(len(lu_sent) == 1 and any("notice_on_world_mutated" in t for t in lu_said),
          f"module look-ups: a notice's error is logged and the building still sent ({len(lu_sent)}, {lu_said})")

    # 4. An inserter anchored to its machine, looked at again on the next tick after it is marked, set or rotated.
    lu_stand()
    lu_b = spawn("transport-belt", LX, LY - 3, force="player", direction=4)
    lu_i = spawn("fast-inserter", LX, LY - 2, force="player")
    lu_m = spawn("assembling-machine-1", LX, LY, force="player")
    lu_i.pickup_target, lu_i.drop_target = lu_b, lu_m
    lu_i.pickup_position = lua.table_from({"x": LX, "y": LY - 3})
    lu_i.drop_position = lua.table_from({"x": LX, "y": LY - 0.8})
    lu_m.status = g.defines.entity_status.no_ingredients
    lu_i.status = g.defines.entity_status.waiting_for_source_items
    for lu_e in (lu_b, lu_m, lu_i):
        F["raise"]("script_raised_built", lua.table_from({"entity": lu_e}))
    tick(40)
    lu_u = lu_i.unit_number
    lu_due = lua.eval(f"function() local d = storage.f3d.bs.act_due local x = d and d[{lu_u}] return x and x.t - game.tick or -1 end")
    check(lua.eval(f"LU.belt_sim_anchor.has(storage.f3d.bs, {lu_u})") is True, "anchored inserter: it is anchored to its machine")
    for lu_what, lu_event in (("marked", "on_marked_for_deconstruction"), ("rotated", "on_player_rotated_entity"),
                              ("its screen closed", "on_gui_closed")):
        F["raise"](lu_event, lua.table_from({"entity": lu_i, "player_index": 1}))
        check(int(lu_due()) == 1, f"anchored inserter {lu_what}: looked at on the next tick (due in {int(lu_due())})")
        tick(5)

    # 5. The first client's turn skips another force's research; the second client's, of that force, counts it.
    lu_n = lambda: int(g.storage.f3d_research_n or 0)
    lua.execute("LU_f = game.forces.player")
    lu_n0 = lu_n()
    lua.execute("""
    local t = { name = "steel-processing", valid = true }
    LU.research.on_effect_wake("craft_speed", LU_f, t)
    storage.f3d.extra = true
    LU.research.on_effect_wake("craft_speed", LU_f, t)
    storage.f3d.extra = nil""")
    lu_n1 = lu_n()
    lua.execute("""
    storage.f3d.extra = true
    LU.research.on_effect_wake("craft_speed", LU_f, { name = "advanced-material-processing", valid = true })
    storage.f3d.extra = nil""")
    check(lu_n1 == lu_n0 + 1 and lu_n() == lu_n0 + 2,
          f"research: one change counts once, and one only the second client's team has counts too ({lu_n0}, {lu_n1}, {lu_n()})")
finally:
    lua.execute("""
    if LU_was_require then require = LU_was_require end
    for n, v in pairs(LU or {}) do
      package.loaded["__factorio-3d-bridge__/scripts/" .. n .. ".lua"] = nil
      package.loaded["scripts." .. n] = v
    end""")
    fresh_world()
