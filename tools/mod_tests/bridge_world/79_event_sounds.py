# --- Sounds of what only the game sees (event_sounds.lua): `esnd` and the utility sounds it says to its player -----
# A tower planting and harvesting, a demolisher's hurt roar as it falls below one of its thresholds, an achievement,
# the expansion alert, space platforms, and in multiplayer the other players coming and going.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(6)
take()
es_ids = {n: int(g.package.loaded["scripts.registry"].entity_id(n)) for n in ("agricultural-tower", "small-demolisher")}
es_me = g.storage.f3d.puppet
es_x, es_y = es_me.position.x, es_me.position.y


def es_said():
    return [m["s"] for m in of_type(take(), "ui_sfx")]


es_plant = spawn("yumako-tree", es_x + 4.5, es_y + 4.5, force="player", tick_grown=g.game.tick + 300)
es_tower = spawn("agricultural-tower", es_x + 2.5, es_y + 6.5, force="player")
es_seed = lua.table_from({"name": "yumako-seed"})
F["raise"]("on_tower_planted_seed", lua.table_from({"tower": es_tower, "plant": es_plant, "seed": es_seed}))
F["raise"]("on_tower_pre_mined_plant", lua.table_from({"tower": es_tower, "plant": es_plant}))
es_got = [[m["p"], m["c"], m["x"], m["y"]] for m in of_type(take(), "esnd")]
check(es_got == [[es_ids["agricultural-tower"], c, fixed(es_x + 4.5), fixed(es_y + 4.5)] for c in ("pl", "hv")],
      f"esnd: a tower plants and harvests, at the plant: {es_got}")
es_far = spawn("agricultural-tower", es_x + 900.5, es_y + 6.5, force="player")
F["raise"]("on_tower_planted_seed", lua.table_from({"tower": es_far, "plant": es_plant, "seed": es_seed}))
es_plant.position = lua.table_from({"x": es_x + 900.5, "y": es_y})
take()
F["raise"]("on_tower_planted_seed", lua.table_from({"tower": es_far, "plant": es_plant, "seed": es_seed}))
check(not of_type(take(), "esnd"), "esnd: not one far from the player")

es_car = spawn("car", es_x + 3.5, es_y - 3.5, force="player")
es_chest = spawn("wooden-chest", es_x + 5.5, es_y - 3.5, force="player")


def es_crash(hit, speed, kind="impact", source=None):
    es_car.speed = speed
    F["raise"]("on_entity_damaged", lua.table_from({"entity": hit, "source": source or es_car, "cause": es_car, "final_damage_amount": 1,
                                                    "final_health": 50, "damage_type": lua.table_from({"name": kind})}))
    return [[m["c"], m["s"], m["v"]] for m in of_type(take(), "esnd")]


es_crashes = [es_crash(es_chest, 0.1), es_crash(es_chest, 0.1)]
tick(4)
take()
es_crashes += [es_crash(es_car, 0.5), es_crash(es_chest, 0.5, "physical"), es_crash(es_tower, -0.5)]
check(es_crashes == [[["im", 4, 50]], [], [], [], [["im", 5, 100]]],
      f"esnd: a crash by what was hit and how fast, once for the two it damages, nothing for other damage: {es_crashes}")

es_worm = F.add_segmented_unit(F.surface, "small-demolisher", "small-demolisher-segment",
                               lua.table_from([lua.table_from([es_x + 6, es_y, 0.25])]))


def es_hit(before, after):
    F["raise"]("on_segmented_unit_damaged", lua.table_from({"segmented_unit": es_worm, "final_health": after,
                                                            "final_damage_amount": before - after}))
    return [m["c"] for m in of_type(take(), "esnd")]


es_hits = [es_hit(1000, 950), es_hit(950, 899), es_hit(899, 501), es_hit(520, 100)]
check(es_hits == [[], ["hr"], [], ["hr"]], f"esnd: a demolisher roars as it falls below 90 % and 50 %, not between: {es_hits}")
F.surface.segmented = lua.table_from([])

es_player = F.make_player(es_me)
es_alerts = F.alerts
F.multiplayer = False
tick(1)
take()
F["raise"]("on_achievement_gained", lua.table_from({"player_index": es_player.index}))
F["raise"]("on_achievement_gained", lua.table_from({"player_index": es_player.index + 1}))
check(es_said() == ["achievement_unlocked"], "ui_sfx: the player's achievement, not another's")


def es_base():
    es_alerts["tick"] = g.game.tick
    for _ in range(3):
        F["raise"]("on_biter_base_built", lua.table_from({}))
    tick(40)
    return es_said()


es_bases = [es_base()]
es_alerts["muted"] = True
es_bases.append(es_base())
es_alerts["muted"] = False
es_old = g.game.tick - 500
F["raise"]("on_biter_base_built", lua.table_from({}))
es_alerts["tick"] = es_old
tick(40)
es_bases.append(es_said())
check(es_bases == [["alert_expansion_base_built"], [], []],
      f"ui_sfx: the expansion alert once for a base; not muted, nor for a base the game raised none for: {es_bases}")

# The alert bar's own "Enemy expansion base detected": one entry a charted chunk, none off the chart or switched off.
es_alerts_mod = lua.eval('package.loaded["scripts.alerts"]')
es_charted = F.charted


def es_expansion(x, on=True):
    es_alerts_mod.reset()
    es_alerts_mod.current()
    g.storage.f3d.al.expansion = lua.table()
    g.storage.f3d_perf = g.storage.f3d_perf or lua.table()
    g.storage.f3d_perf.expansion_alerts = on
    es_nest = spawn("biter-spawner", x, es_y + 0.5, force="enemy")
    F["raise"]("on_biter_base_built", lua.table_from({"entity": es_nest}))
    F["raise"]("on_biter_base_built", lua.table_from({"entity": es_nest}))
    got = [k for k in to_py(es_alerts_mod.current()).get("l", []) if k[0] == "expansion"]
    es_nest.destroy()
    return [k[1] for k in got]


es_cx, es_cy = int((es_x + 8.5) // 32), int((es_y + 0.5) // 32)
es_charted[f"{es_cx},{es_cy}"] = True
es_grown = [es_expansion(es_x + 8.5), es_expansion(es_x + 8.5, False), es_expansion(es_x + 3200.5)]
g.storage.f3d_perf.expansion_alerts = None
check(es_grown == [[1], [], []], f"al: an expansion base on a charted chunk, not off the chart or switched off: {es_grown}")

# The owner's own alerts the game tells no mod of otherwise.
F.owner_alerts = lua.eval("function(f) return { [1] = { [f.type] = { { tick = 0, position = { x = 1, y = 2 } } } } } end")
es_owned = sorted(k[0] for k in to_py(es_alerts_mod.current()).get("l", []) if k[0] in ("unclaimed", "platform_tiles", "fluid_mixing"))
F.owner_alerts = None
check(es_owned == ["fluid_mixing", "platform_tiles", "unclaimed"], f"al: the owner's cargo, tile and fluid alerts: {es_owned}")

# A platform's surface says so as it is made, and no longer as it is about to go.
g.storage.f3d.platform_surfaces = lua.table_from({77: True})
F["raise"]("on_pre_surface_deleted", lua.table_from({"surface_index": 78}))
F["raise"]("on_pre_surface_deleted", lua.table_from({"surface_index": 77}))
F["raise"]("on_pre_surface_deleted", lua.table_from({"surface_index": 77}))
es_gone = es_said()
check(es_gone == ["console_platform_destroyed"], f"ui_sfx: a platform known to be the force's goes, once: {es_gone}")

F["raise"]("on_player_respawned", lua.table_from({"player_index": es_player.index + 1}))
es_alone = es_said()
F.multiplayer = True
g.storage.f3d.owner_checked, g.storage.f3d.owner_index = True, es_player.index
F["raise"]("on_player_respawned", lua.table_from({"player_index": es_player.index + 1}))
F["raise"]("on_player_respawned", lua.table_from({"player_index": es_player.index}))
es_many = es_said()
F.multiplayer = False
check(es_alone == [] and es_many == ["console_player_respawned"], f"ui_sfx: another player back, in multiplayer alone: {es_alone} {es_many}")
