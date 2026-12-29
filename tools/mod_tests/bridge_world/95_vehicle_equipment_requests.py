# Bridge test slice 95_vehicle_equipment_requests.py
# A vehicle built from a blueprint waits for its equipment on its item request proxy (`grid_count` in insert_plan). A
# `modreq` on one of its slots (ammo, fuel, trunk from the remote view) writes the plan anew. Checked: a request, a
# cancel and a removal each leave the equipment asked for as it was, also when nothing else is asked for; without
# equipment the proxy still goes with its last request.

fresh_world()

send({"t": "hello", "v": 1, "sid": "ve", "w": 1})
tick(30)
take()
ve_ammo = g.defines.inventory.car_ammo
ve_trunk = g.defines.inventory.car_trunk


def ve_plans(e):
    """(insert plan, removal plan) as {(item, quality): (sorted (inventory, stack, count), grid_count)}; None: no proxy."""
    proxy = e.item_request_proxy
    if proxy is None:
        return None
    out = []
    for plans in (proxy.insert_plan, proxy.removal_plan):
        by = {}
        for p in plans.values():
            key = (p.id.name, p.id.quality or "normal")
            check(key not in by, f"one plan for an item and quality: {key}")
            slots = p["items"].in_inventory
            by[key] = (sorted((at.inventory, at.stack, at.count) for at in slots.values()) if slots else [], p["items"].grid_count or 0)
        out.append(by)
    return tuple(out)


def ve_req(e, **cmd):
    send({"t": "modreq", **target_of(e), **cmd})
    tick(2)
    return [m["text"] for m in of_type(take(), "msg")]


for ve_name, ve_x in (("tank", 60.0), ("spidertron", 80.0)):
    ve = spawn(ve_name, ve_x, 60.0, force="player")
    ve.get_inventory(ve_trunk).insert(lua.table_from({"name": "wood", "count": 7}))
    # Shields of two qualities, one of them also asked for into the trunk; a battery to come out of the grid.
    spawn("item-request-proxy", ve_x, 60.0, force="player", target=ve,
          modules=[{"id": {"name": "energy-shield-equipment", "quality": "normal"},
                    "items": {"in_inventory": [{"inventory": ve_trunk, "stack": 3, "count": 1}], "grid_count": 2}},
                   {"id": {"name": "energy-shield-equipment", "quality": "rare"}, "items": {"grid_count": 1}},
                   {"id": {"name": "exoskeleton-equipment"}, "items": {"grid_count": 4}}],
          removal_plan=[{"id": {"name": "battery-equipment", "quality": "normal"}, "items": {"grid_count": 1}}])
    grid_in = {("energy-shield-equipment", "normal"): ([(ve_trunk, 3, 1)], 2), ("energy-shield-equipment", "rare"): ([], 1),
               ("exoskeleton-equipment", "normal"): ([], 4)}
    grid_out = {("battery-equipment", "normal"): ([], 1)}
    ammo = {("firearm-magazine", "normal"): ([(ve_ammo, 1, 10)], 0)}
    said = ve_req(ve, role="car_ammo", item="firearm-magazine", n=10, s=2)
    check(ve_plans(ve) == ({**grid_in, **ammo}, grid_out),
          f"{ve_name}: ammo asked for from the remote view leaves the equipment asked for: {ve_plans(ve)} {said}")
    said = ve_req(ve, role="trunk", rm=1, s=1)
    check(ve_plans(ve) == ({**grid_in, **ammo}, {**grid_out, ("wood", "normal"): ([(ve_trunk, 0, 7)], 0)}),
          f"{ve_name}: a trunk slot to be emptied leaves it too: {ve_plans(ve)} {said}")
    ve_req(ve, role="trunk", clr=1, s=1)
    ve_req(ve, role="car_ammo", clr=1, s=2)
    check(ve_plans(ve) == (grid_in, grid_out), f"{ve_name}: both taken back: the equipment is as it was: {ve_plans(ve)}")
    # The last slot request goes: only equipment is left, and the proxy stays for it.
    ve_req(ve, role="trunk", clr=1, s=4)
    grid_in[("energy-shield-equipment", "normal")] = ([], 2)
    check(ve_plans(ve) == (grid_in, grid_out), f"{ve_name}: a proxy that waits only for equipment stays: {ve_plans(ve)}")
    # The same with nothing to come out.
    ve.item_request_proxy.removal_plan = lua.table()
    ve_req(ve, role="car_ammo", clr=1, s=1)
    check(ve_plans(ve) == (grid_in, {}), f"{ve_name}: and with an empty removal plan: {ve_plans(ve)}")
    ve.item_request_proxy.destroy()

    # No equipment asked for: the proxy comes with the first request and goes with the last, as before.
    ve_req(ve, role="car_ammo", item="firearm-magazine", n=10, s=2)
    check(ve_plans(ve) == (ammo, {}), f"{ve_name}: a first request makes the proxy, with no equipment in it: {ve_plans(ve)}")
    ve_req(ve, role="car_ammo", clr=1, s=2)
    check(ve_plans(ve) is None, f"{ve_name}: its last request taken back, the proxy goes: {ve_plans(ve)}")
    ve.destroy()
tick(2)
take()

# A trash slot's request goes to the entity's own trash slots: hub_trash's number is a spidertron's trunk and a silo's
# input, so asking from the remote view filled those, and emptying a trash slot emptied their slot of the same place.
for ve_name, ve_define, ve_x in (("spidertron", "spider_trash", 100.0), ("rocket-silo", "rocket_silo_trash", 130.0)):
    ve = spawn(ve_name, ve_x, 60.0, force="player")
    ve_bin = g.defines.inventory[ve_define]
    said = ve_req(ve, role="trash", item="iron-plate", n=5, s=2)
    check(ve_plans(ve) == ({("iron-plate", "normal"): ([(ve_bin, 1, 5)], 0)}, {}),
          f"{ve_name}: a request into a trash slot is for its trash: {ve_plans(ve)} {said}")
    ve_req(ve, role="trash", clr=1, s=2)
    ve.get_inventory(ve_bin).insert(lua.table_from({"name": "wood", "count": 3}))
    said = ve_req(ve, role="trash", rm=1, s=1)
    check(ve_plans(ve) == ({}, {("wood", "normal"): ([(ve_bin, 0, 3)], 0)}),
          f"{ve_name}: a trash slot to be emptied is its trash's: {ve_plans(ve)} {said}")
    ve.destroy()
tick(2)
take()

# A request onto a slot that holds another item has the old one taken out, or robots never bring the new one; not
# where the slot would not take it (a machine's input, by its recipe): there the old item would only be taken.
ve = spawn("spidertron", 160.0, 60.0, force="player")
ve.get_inventory(ve_trunk).insert(lua.table_from({"name": "wood", "count": 7}))
ve_iron = {("iron-plate", "normal"): ([(ve_trunk, 0, 5)], 0)}
ve_wood = {("wood", "normal"): ([(ve_trunk, 0, 7)], 0)}
said = ve_req(ve, role="trunk", item="iron-plate", n=5, s=1)
check(ve_plans(ve) == (ve_iron, ve_wood), f"a request onto another item takes it out: {ve_plans(ve)} {said}")
ve_req(ve, role="trunk", item="wood", n=3, s=1)
check(ve_plans(ve) == ({("wood", "normal"): ([(ve_trunk, 0, 3)], 0)}, {}),
      f"asking for what is there again leaves it there: {ve_plans(ve)}")
ve.destroy()
ve = spawn("assembling-machine-1", 190.0, 60.0, force="player")
ve_input = g.defines.inventory.assembling_machine_input
ve_slot = ve.get_inventory(ve_input)
ve_slot.insert(lua.table_from({"name": "iron-plate", "count": 2}))
lua.eval("function(slots) F.slot_takes = setmetatable({[slots] = {['iron-plate'] = true}}, {__mode = 'k'}) end")(ve_slot[1]._slots)
said = ve_req(ve, role="input", item="copper-plate", n=5, s=1)
check(ve_plans(ve) == ({("copper-plate", "normal"): ([(ve_input, 0, 5)], 0)}, {}),
      f"an input slot keeps the ingredient its recipe filters it to: {ve_plans(ve)} {said}")
ve.destroy()
tick(2)
take()
