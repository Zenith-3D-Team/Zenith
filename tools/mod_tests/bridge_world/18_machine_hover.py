# Compact machine hover shares hinfo with the side panel. Check a real request
# through the bridge and validator, including live quantities vs. recipe rates.
fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()


def check_machine_hover():
    machine = spawn("assembling-machine-1", 7.5, -8.5, force="player")
    es = g.defines.entity_status

    def read(status):
        machine.status = status
        send({"t": "hinfo", "q": 97, "u": machine.unit_number, "p": 0,
              "x": fixed(machine.position.x), "y": fixed(machine.position.y)})
        tick(2)
        return next((m for m in of_type(take(), "hinfo") if m.get("q") == 97), {})

    empty = read(es.no_recipe)
    check(empty.get("st") == "idle" and empty.get("reason") == "no_recipe" and empty.get("finished") == 0
          and not {"last", "ms", "cs", "io"}.intersection(empty),
          f"an unconfigured machine has zero crafts and no invented user or timing: {empty}")
    machine.last_user = lua.table_from({"name": "Engineer"})
    machine.health, machine.max_health = 349.7, 400
    machine.products_finished = 7
    shortage = read(es.item_ingredient_shortage)
    check([shortage.get(k) for k in ("reason", "st", "finished", "last", "hp", "maxhp")]
          == ["item_ingredient_shortage", "idle", 7, "Engineer", 350, 400],
          f"machine details include the exact shortage, completed crafts, last player and actual health: {shortage}")
    machine.last_user = None
    # Model the two-input, 15 s recipe with the harness's existing items.
    machine.set_recipe("iron-gear-wheel")
    recipe = machine.get_recipe()[0]
    recipe.energy = 15
    recipe.ingredients[2] = lua.table_from({"type": "fluid", "name": "water", "amount": 10})
    data = F.entity_data(machine)
    data.crafting_speed, data.crafting_progress = 0.75, 0.6
    data.electric_emissions_per_joule = lua.table_from({"pollution": 4 / (75000 * 60)})
    machine.get_module_inventory().insert(lua.table_from({"name": "speed-module", "quality": "rare", "count": 2}))
    F.inventories[machine]["input"].insert(lua.table_from({"name": "iron-plate", "count": 5}))
    machine.get_output_inventory().insert(lua.table_from({"name": "iron-gear-wheel", "count": 2}))
    F.set_fluid(machine, 1, lua.table_from({"name": "water", "amount": 40}), 40)
    F.segments[machine] = lua.table_from({"fluid": {"name": "water", "amount": 900}, "capacity": 1000}, recursive=True)
    F.fluid_conns[machine] = lua.table_from([{"filter": "water", "conns": [{"flow_direction": "input"}]}], recursive=True)
    h = read(es.working)
    check([h.get(k) for k in ("cs", "ms", "pr", "ps", "st")] == [750, 20000, 600, 50, "working"]
          and h.get("reason") == "working" and h.get("finished") == 7 and "last" not in h
          and h.get("inv") == [["input", [["iron-plate", 5]]], ["output", [["iron-gear-wheel", 2]]]]
          and h.get("io", {}).get("i") == [["item", "iron-plate", 100], ["fluid", "water", 500]]
          and h.get("fl") == [{"fluid": "water", "amount": 40, "capacity": 40, "temperature": 15, "role": "input"}]
          and h.get("fseg", [])[:3] == ["water", 900, 1000],
          f"hover has local amounts, independent pipeline totals, progress and full craft time: {h}")

    check(h.get("rawq") == -200 and h.get("pollution") == 4000,
          f"installed module penalty survives clamping and active watts exclude drain: {h}")
    beacon = spawn("beacon", machine.position.x + 3, machine.position.y, force="player")
    boosted = read(es.working)
    check(boosted.get("b") == 1 and "rawq" not in boosted,
          f"never guess the unclipped penalty for a machine with beacons: {boosted}")
    beacon.destroy()

    # Distinguish the same fluid on both sides, even when the input box is dry.
    F.set_fluid(machine, 1, None, 40)
    F.set_fluid(machine, 2, lua.table_from({"name": "water", "amount": 12}), 80)
    F.fluid_conns[machine][2] = lua.table_from({"filter": "water", "conns": [{"flow_direction": "output"}]}, recursive=True)
    recipe.products[2] = lua.table_from({"type": "fluid", "name": "water", "amount": 5})
    h = read(es.full_output)
    check(h.get("st") == "full" and h.get("fl") == [
        {"fluid": "water", "amount": 0, "capacity": 40, "role": "input"},
        {"fluid": "water", "amount": 12, "capacity": 80, "temperature": 15, "role": "output"}],
        f"empty filtered and occupied local boxes preserve roles: {h}")
    F.fluid_conns[machine][2].conns[2] = lua.table_from({"flow_direction": "input"})
    h = read(es.fluid_ingredient_shortage)
    check(h.get("st") == "idle" and len(h.get("fl", [])) == 2 and "role" not in h["fl"][1],
          f"ambiguous connections have no guessed direction: {h}")

    # At 0.75x, the 8 s five-input recipe rounds to 10.7 s, not 1000/94.
    F.set_fluids_count(machine, 0)
    recipe.energy = 8
    recipe.ingredients = lua.table_from([{"type": "item", "name": name, "amount": count}
                                         for name, count in (("steel-plate", 15), ("iron-gear-wheel", 10),
                                                             ("stone-brick", 10), ("electronic-circuit", 10), ("pipe", 10))],
                                        recursive=True)
    recipe.products = lua.table_from([{"type": "item", "name": "oil-refinery", "amount": 1}], recursive=True)
    h = read(es.no_power)
    check(h.get("st") == "power" and h.get("ms") == 10667 and h.get("ps") == 94 and "fl" not in h
          and len(h.get("io", {}).get("i", [])) == 5, f"all five inputs and unrounded rate for the clock: {h}")
    data.crafting_speed = 0
    h = read(es.frozen)
    check(h.get("ps") == 0 and h.get("reason") == "frozen" and not {"ms", "cs", "st"}.intersection(h),
          f"unclassified status preserved without guessing a state or zero rate: {h}")


def check_all_machine_hovers():
    es = g.defines.entity_status

    def ask(ent):
        send({"t": "hinfo", "q": 98, "u": ent.unit_number, "p": 0,
              "x": fixed(ent.position.x), "y": fixed(ent.position.y)})
        tick(2)
        msgs = of_type(take(), "hinfo")
        h = next((m for m in msgs if m.get("q") == 98), {})
        check(bool(h) and not protocol.problems(h), f"valid hinfo for {ent.name}: {h}")
        return h

    # Solid mining drill with target, progress, speed/productivity bonuses.
    iron = spawn("iron-ore", 15.5, -8.5, force="neutral")
    drill = spawn("electric-mining-drill", 15.5, -8.5, force="player")
    dd = F.entity_data(drill)
    dd.mining_target = iron
    dd.mining_progress = 0.25
    dd.speed_bonus = 0.5
    dd.productivity_bonus = 0.2
    hd = ask(drill)
    check(hd.get("cs") == 750 and hd.get("ms") == 1333 and hd.get("pr") == 250 and hd.get("ps") == 750
          and hd.get("st") == "working" and hd.get("io", {}).get("o") == [["item", "iron-ore", 900]],
          f"solid drill reports mining speed, progress and productivity rate: {hd}")

    # Uranium mining drill (required fluid + fluid box).
    uranium = spawn("uranium-ore", 20.5, -8.5, force="neutral")
    udrill = spawn("electric-mining-drill", 20.5, -8.5, force="player")
    ud = F.entity_data(udrill)
    ud.mining_target = uranium
    ud.mining_progress = 0.5
    F.set_fluids_count(udrill, 1)
    F.set_fluid(udrill, 1, lua.table_from({"name": "sulfuric-acid", "amount": 50}), 100)
    hu = ask(udrill)
    check(hu.get("ms") == 4000 and hu.get("pr") == 250 and hu.get("ps") == 250
          and hu.get("io", {}).get("i") == [["fluid", "sulfuric-acid", 250]]
          and hu.get("io", {}).get("o") == [["item", "uranium-ore", 250]]
          and len(hu.get("fl", [])) == 1,
          f"uranium drill reports required fluid rate and local box: {hu}")

    # Pumpjack on infinite crude-oil (yield-scaled output rate).
    oil = spawn("crude-oil", 25.5, -8.5, force="neutral", amount=600000)
    pj = spawn("pumpjack", 25.5, -8.5, force="player")
    F.entity_data(pj).mining_target = oil
    hpj = ask(pj)
    check(hpj.get("cs") == 1000 and hpj.get("io", {}).get("o") == [["fluid", "crude-oil", 20000]],
          f"pumpjack reports yield-scaled crude oil rate: {hpj}")
    # mr (the production panel's /s figure, machine_info.lua) follows the pumpjack's speed and productivity bonuses.
    def pumpjack_mr():
        msg = lua.table_from({})
        g.package.loaded["scripts.machine_info"].fill(msg, pj, "drill", None, False)
        return msg.mr

    pjd = F.entity_data(pj)
    check(pumpjack_mr() == 2000, f"pumpjack mr is the base yield rate: {pumpjack_mr()}")
    pjd.speed_bonus, pjd.productivity_bonus = 0.5, 0.2
    check(pumpjack_mr() == 3600, f"pumpjack mr counts speed x1.5 and productivity x1.2: {pumpjack_mr()}")
    pjd.speed_bonus, pjd.productivity_bonus = 0, 0

    # Lab with active research.
    lab = spawn("lab", 30.5, -8.5, force="player")
    g.game.forces.player.add_research("automation")
    g.game.forces.player.research_progress = 0.4
    lab.get_inventory(g.defines.inventory.lab_input).insert(
        lua.table_from({"name": "automation-science-pack", "count": 5}))
    hl = ask(lab)
    check(hl.get("cs") == 1000 and hl.get("ms") == 10000 and hl.get("pr") == 400 and hl.get("ps") == 10
          and hl.get("io", {}).get("i") == [["item", "automation-science-pack", 100]]
          and hl.get("inv") == [["input", [["automation-science-pack", 5]]]],
          f"lab reports research speed, progress, pack rate and inventory: {hl}")

    # Boiler with water input, steam output and burner fuel.
    boiler = spawn("boiler", 35.5, -8.5, force="player")
    F.set_fluids_count(boiler, 2)
    F.set_fluid(boiler, 1, lua.table_from({"name": "water", "amount": 150}), 200)
    F.set_fluid(boiler, 2, lua.table_from({"name": "steam", "amount": 80, "temperature": 165}), 200)
    F.fluid_conns[boiler] = lua.table_from([
        {"filter": "water", "conns": [{"flow_direction": "input"}]},
        {"filter": "steam", "conns": [{"flow_direction": "output"}]},
    ], recursive=True)
    boiler.get_fuel_inventory().insert(lua.table_from({"name": "coal", "count": 5}))
    boiler.burner.currently_burning = lua.table_from({"name": "coal"})
    boiler.burner.remaining_burning_fuel = 2000000
    hb = ask(boiler)
    check(hb.get("bn") == 500 and len(hb.get("fl", [])) == 2
          and hb["fl"][0].get("role") == "input" and hb["fl"][1].get("role") == "output"
          and hb["fl"][1].get("temperature") == 165,
          f"boiler reports input/output fluid roles and burner fuel: {hb}")

    # Steam engine (`pw`).
    engine = spawn("steam-engine", 40.5, -8.5, force="player")
    F.entity_data(engine).power_production = 10000
    hse = ask(engine)
    check(hse.get("pw") == {"out": 600000, "max": 900000} and hse.get("st") == "working",
          f"steam engine reports power output and max: {hse}")

    # The game gives a gate no status: no `reason`, and `maxhp` says the bridge looked (the card then has no state line).
    gate = spawn("gate", 52.5, -8.5, force="player")
    gate.health, gate.max_health = 350, 350
    hg = ask(gate)
    check("reason" not in hg and hg.get("maxhp") == 350, f"a gate has no reason: {hg}")
    gate.destroy()

    # Nuclear reactor (`temp`, `tc`, `bn`, fuel/burnt).
    reactor = spawn("nuclear-reactor", 45.5, -8.5, force="player")
    F.entity_data(reactor).temperature = 671.69
    reactor.get_fuel_inventory().insert(lua.table_from({"name": "uranium-fuel-cell", "count": 2}))
    reactor.get_burnt_result_inventory().insert(lua.table_from({"name": "depleted-uranium-fuel-cell", "count": 1}))
    reactor.burner.currently_burning = lua.table_from({"name": "uranium-fuel-cell"})
    reactor.burner.remaining_burning_fuel = 4000000000
    hnr = ask(reactor)
    check(hnr.get("temp") == [672, 1000] and hnr.get("tc") == 67169 and hnr.get("bn") == 500 and "pw" not in hnr
          and len(hnr.get("inv", [])) == 2,
          f"reactor reports temperature, burner fuel and fuel/burnt inventories without electric pw: {hnr}")

    # A mod's heat machine whose heat buffer has a least working temperature (none in the base game and Space Age has).
    g.prototypes.entity["heating-tower"].heat_buffer_prototype.min_working_temperature = 500
    tower = spawn("heating-tower", 45.5, -14.5, force="player")
    F.entity_data(tower).temperature = 212.6
    hht = ask(tower)
    check(hht.get("temp") == [213, 1000, 500], f"a heat machine with a least temperature is answered with it: {hht}")
    g.prototypes.entity["heating-tower"].heat_buffer_prototype.min_working_temperature = None
    tower.destroy()

    # Solar panel & Accumulator (`pw`).
    solar = spawn("solar-panel", 50.5, -8.5, force="player")
    F.entity_data(solar).power_production = 700
    hsp = ask(solar)
    check(hsp.get("pw") == {"out": 42000, "max": 60000}, f"solar panel reports pw: {hsp}")

    acc = spawn("accumulator", 54.5, -8.5, force="player")
    F.entity_data(acc).power_production = 0
    hac = ask(acc)
    check(hac.get("pw") == {"e": 2500000, "b": 5000000} and hac.get("st") == "working",
          f"accumulator reports charge e/b and charging status: {hac}")

    # Beacon (`de`, `n`, `m`, `eff`).
    beacon = spawn("beacon", 15.5, -12.5, force="player")
    beacon.get_module_inventory().insert(lua.table_from({"name": "speed-module", "count": 2}))
    hbc = ask(beacon)
    check(hbc.get("de") == 1500 and hbc.get("n", 0) >= 1 and len(hbc.get("m", [])) == 1,
          f"beacon reports distribution effectivity, receivers and modules: {hbc}")

    # Roboport (`ln`, `inv`).
    F.network = F.make_network(7, lua.table_from([1, 2, 3, 4]), lua.table_from({}))
    rp = spawn("roboport", 60.5, -8.5, force="player")
    hrp = ask(rp)
    F.network = None
    check(isinstance(hrp.get("ln"), dict) and hrp["ln"].get("id") == 7
          and hrp["ln"].get("log") == [1, 2] and hrp["ln"].get("con") == [3, 4],
          f"roboport reports logistic network summary: {hrp}")

    # Gun turret (`kills`, `inv`).
    turret = spawn("gun-turret", 65.5, -8.5, force="player")
    F.entity_data(turret).kills = 12
    turret.get_inventory(g.defines.inventory.turret_ammo).insert(
        lua.table_from({"name": "firearm-magazine", "count": 10}))
    ht = ask(turret)
    check(ht.get("kills") == 12 and ht.get("inv") == [["ammo", [["firearm-magazine", 10]]]],
          f"gun turret reports kills and ammo inventory: {ht}")

    # Inserter (`held`).
    ins = spawn("inserter", 70.5, -8.5, force="player")
    F.entity_data(ins).held_stack.set_stack(lua.table_from({"name": "iron-plate", "count": 2}))
    hi = ask(ins)
    check(hi.get("held") == ["iron-plate", 2], f"inserter reports held stack: {hi}")

    # Offshore pump (`cs`, `io`).
    op = spawn("offshore-pump", 74.5, -8.5, force="player")
    F.set_fluids_count(op, 1)
    F.set_fluid(op, 1, lua.table_from({"name": "water", "amount": 100}), 100)
    hop = ask(op)
    check(hop.get("cs") == 1200000 and hop.get("io", {}).get("o") == [["fluid", "water", 1200000]],
          f"offshore pump reports pumping speed and water rate: {hop}")

    # Repeated hinfo on same assembler hits cached unit lookup and returns identical fields.
    h_rep1 = ask(op)
    h_rep2 = ask(op)
    check({k: v for k, v in h_rep1.items() if k != "k"} == {k: v for k, v in h_rep2.items() if k != "k"},
          f"repeated hinfo returns identical fields: {h_rep1} vs {h_rep2}")

    # Vehicle moved 2 tiles away from requested/cached position is still found via r=3 fallback.
    car = spawn("car", 80.5, -8.5, force="player")
    orig_x, orig_y = fixed(car.position.x), fixed(car.position.y)
    send({"t": "hinfo", "q": 99, "u": car.unit_number, "p": 0, "x": orig_x, "y": orig_y})
    tick(2)
    h_car1 = next((m for m in of_type(take(), "hinfo") if m.get("q") == 99), {})
    car.teleport(lua.table_from({"x": 82.5, "y": -8.5}))
    send({"t": "hinfo", "q": 100, "u": car.unit_number, "p": 0, "x": orig_x, "y": orig_y})
    tick(2)
    h_car2 = next((m for m in of_type(take(), "hinfo") if m.get("q") == 100), {})
    check(h_car1.get("u") == car.unit_number and h_car1.get("maxhp") is not None
          and h_car2.get("u") == car.unit_number and h_car2.get("maxhp") is not None,
          f"find_target locates vehicle after 2-tile move via r=3 fallback: {h_car2}")

    # Vehicle moved 8 tiles away is still found via cached unit ref.
    car.teleport(lua.table_from({"x": 88.5, "y": -8.5}))
    send({"t": "hinfo", "q": 101, "u": car.unit_number, "p": 0, "x": orig_x, "y": orig_y})
    tick(2)
    h_car3 = next((m for m in of_type(take(), "hinfo") if m.get("q") == 101), {})
    check(h_car3.get("u") == car.unit_number and h_car3.get("maxhp") is not None,
          f"vehicle moved 8 tiles away is still found: {h_car3}")

    # Urgent front-of-queue: even behind 32 queued pedia requests, newest hinfo jumps straight to front & answers on tick 1.
    for i in range(32):
        send({"t": "pedia", "q": 500 + i, "k": "item", "n": "iron-plate"})
    send({"t": "hinfo", "q": 102, "u": turret.unit_number, "p": 0,
          "x": fixed(turret.position.x), "y": fixed(turret.position.y)})
    send({"t": "hinfo", "q": 103, "u": op.unit_number, "p": 0,
          "x": fixed(op.position.x), "y": fixed(op.position.y)})
    tick(1)
    got_q = [m.get("q") for m in of_type(take(), "hinfo")]
    check(103 in got_q, f"urgent hinfo jumps full 32-entry pedia queue and answers on tick 1: got {got_q}")
    if 102 not in got_q:
        tick(2)
        got_q = got_q + [m.get("q") for m in of_type(take(), "hinfo")]
    check(102 in got_q, f"earlier queued hinfo also drains cleanly right behind it: got {got_q}")


check_machine_hover()
check_all_machine_hovers()
