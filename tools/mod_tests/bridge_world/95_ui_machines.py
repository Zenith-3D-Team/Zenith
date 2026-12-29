# Bridge test slice 95_ui_machines.py
# Covers machine-window parity fields added to the bridge:
# - Tank logistics (`lc`, `trash`, `set_chest_logistics`) vs plain car (no `lc`/`trash`).
# - Asteroid collector limit bar (`bar`, `set_bar` on `output`).
# - Mining drill empty/active productivity bar (`pb` from force bonus or researched mining-productivity tech).
# - Logistic group details (`lgd`) in `gui` and `clog`.
# - Entity preview health (`hp`) on damaged entities.
# - Uncraftable / non-quality recipes (`ru`, `rnq`) in machine recipe lists.

fresh_world()
send({"t": "hello", "v": 1, "sid": "uim", "w": 1})
tick(30)
take()


def uim_open(e):
    send({"t": "open", **target_of(e)})
    tick(4)
    guis = [m for m in of_type(take(), "gui") if m.get("u") == e.unit_number]
    return guis[-1] if guis else {}


def uim_close(e):
    send({"t": "close"})
    tick(2)
    take()
    e.destroy()


# 1. Logistic group details (lgd) in clog and gui.
lua.execute("""
  game.forces.player.character_logistic_requests = true
  F.logistic_groups["Supply"] = {
    members = { {}, {} },
    filters = {
      { value = { type = "item", name = "iron-plate" }, min = 100 },
      { value = { type = "item", name = "coal" }, min = 50 },
    }
  }
  storage.f3d.clog_dirty = true
""")
tick(65)
clogs = of_type(take(), "clog")
check(bool(clogs) and "lgd" not in clogs[-1], f"clog has no group details: {clogs[-1].get('lgd') if clogs else None}")
tick(330)
quiet = [m for m in take() if "lgd" in m or m.get("t") == "lgd"]
check(not quiet, f"no group details are sent with nothing open: {quiet}")
send({"t": "lg_info"})
tick(2)
asked = of_type(take(), "lgd")
check(bool(asked) and asked[-1]["lgd"].get("Supply") == [2, ["iron-plate", "coal"]],
      f"lg_info is answered with the group details: {asked}")

# 2. Tank vs plain car: tank has lc, trash, lgs, lgd and accepts set_chest_logistics; car does not.
car = spawn("car", 4.0, 2.0, force="player")
car_gui = uim_open(car)
check("lc" not in car_gui and "trash" not in car_gui.get("slots", {}),
      f"plain car has no lc or trash: lc={'lc' in car_gui}, slots={list(car_gui.get('slots', {}).keys())}")
uim_close(car)

tank = spawn("tank", 4.0, 2.0, force="player")
tank_gui = uim_open(tank)
check(isinstance(tank_gui.get("lc"), dict) and "trash" in tank_gui.get("slots", {})
      and tank_gui.get("lgd", {}).get("Supply") == [2, ["iron-plate", "coal"]],
      f"tank gui carries lc, trash slots, and lgd: lc={tank_gui.get('lc')}, slots={list(tank_gui.get('slots', {}).keys())}, lgd={tank_gui.get('lgd')}")
send({"t": "set_chest_logistics", "u": tank.unit_number, "on": 0, "tu": 1})
tick(4)
tank_upd = [m for m in of_type(take(), "gui") if m.get("u") == tank.unit_number]
check(bool(tank_upd) and tank_upd[-1]["lc"]["on"] == 0 and tank_upd[-1]["lc"]["tu"] == 1,
      f"set_chest_logistics toggles tank on/tu: {tank_upd[-1].get('lc') if tank_upd else None}")
uim_close(tank)

# 3. Asteroid collector red X limit bar.
col = spawn("asteroid-collector", 4.0, 2.0, force="player")
col_gui = uim_open(col)
check(col_gui.get("kind") == "collector" and col_gui.get("bar") == 39,
      f"asteroid collector sends bar=39: {col_gui.get('bar')}")
send({"t": "set_bar", "u": col.unit_number, "n": 12})
tick(4)
col_upd = [m for m in of_type(take(), "gui") if m.get("u") == col.unit_number]
check(bool(col_upd) and col_upd[-1].get("bar") == 12 and col.get_output_inventory().get_bar() == 13,
      f"set_bar updates collector bar to 12: gui={col_upd[-1].get('bar') if col_upd else None}, inv={col.get_output_inventory().get_bar()}")
uim_close(col)

# 4. Mining drill productivity bar: omitted without research/bonus, sent (including pb=0) once researched or >0.
drill = spawn("burner-mining-drill", 4.0, 2.0, force="player")
d_gui = uim_open(drill)
check("pb" not in d_gui, f"mining drill omits pb before mining productivity: {d_gui.get('pb')}")
lua.execute("game.forces.player.mining_drill_productivity_bonus = 0.2")
tick(35)
d_upd = [m for m in of_type(take(), "gui") if m.get("u") == drill.unit_number]
check(bool(d_upd) and d_upd[-1].get("pb") == 200,
      f"mining drill sends pb=200 for +20% force mining productivity: {d_upd[-1].get('pb') if d_upd else None}")
lua.execute("""
  game.forces.player.mining_drill_productivity_bonus = 0
  game.forces.player.technologies["mining-productivity-1"] = {
    name = "mining-productivity-1", researched = true,
    prototype = { effects = { { type = "mining-drill-productivity-bonus", modifier = 0.1 } } }
  }
""")
tick(35)
d_zero = [m for m in of_type(take(), "gui") if m.get("u") == drill.unit_number]
check(bool(d_zero) and d_zero[-1].get("pb") == 0,
      f"mining drill sends pb=0 when mining productivity tech is researched: {d_zero[-1].get('pb') if d_zero else None}")
uim_close(drill)

# 5. Entity preview health (`hp`) and crafter `rnq` / `ru`.
# Fluids alone in, an item out, in a machine with an input fluid box: craftable, but of no quality.
lua.execute("""
  local fluid = { { type = "fluid", name = "water", amount = 10 } }
  rawset(game.forces.player.recipes["iron-gear-wheel"], "ingredients", fluid)
  rawset(prototypes.recipe["iron-gear-wheel"], "ingredients", fluid)
  rawset(prototypes.entity["assembling-machine-1"], "fluidbox_prototypes", { { production_type = "input", pipe_connections = {} } })
""")
asm = spawn("assembling-machine-1", 4.0, 2.0, force="player")
asm_gui = uim_open(asm)
check("hp" not in asm_gui, f"healthy assembling-machine omits hp: {asm_gui.get('hp')}")
check("iron-gear-wheel" not in (asm_gui.get("ru") or []), f"one input fluid box takes it: {asm_gui.get('ru')}")
check("iron-gear-wheel" in (asm_gui.get("rnq") or []),
      f"recipe of fluids alone is listed in rnq: {asm_gui.get('rnq')}")
asm.health = 40
tick(35)
asm_dmg = [m for m in of_type(take(), "gui") if m.get("u") == asm.unit_number]
check(bool(asm_dmg) and asm_dmg[-1].get("hp") == [40, 100],
      f"damaged entity sends hp=[40, 100]: {asm_dmg[-1].get('hp') if asm_dmg else None}")
uim_close(asm)
