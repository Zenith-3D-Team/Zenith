# Bridge test slice 18: QOL E2 and E5. Factorio's "Toggle entity" over the entity under the mouse
# (toggle_entity: a constant combinator's and a power switch's on/off, a locomotive's automatic / manual;
# a power switch the circuit network controls, out of reach and anything else left as it is); where
# prototypes come from for tooltips' mod owners (`phist` with the handshake, from prototypes.get_history);
# Factoriopedia's "Show unresearched" (pedia_locked -> plock, kept per save in storage).

fresh_world()
# Histories as 2.1.24's get_history gives them (measured: assembling-machine-2 {created base, changed
# {space-age}}); everything else is the base mod's own, which phist leaves out.
F.prototype_history = lua.table_from({
    "assembling-machine/assembling-machine-1": lua.table_from({"created": "base", "changed": lua.table_from(["space-age"])}),
    "module/speed-module": lua.table_from({"created": "base", "changed": lua.table_from(["quality", "space-age"])}),
    "recipe/oil-processing": lua.table_from({"created": "space-age", "changed": lua.table_from([])}),
    "item/pipe": False,
})
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(8)
te_msgs = take()
te_eid = {rec[1]: rec[0] for m in of_type(te_msgs, "protos") for rec in m["l"]}
te_hist = of_type(te_msgs, "phist")
te_rows = [r for m in te_hist for r in m["l"]]
te_owners = {(r[2], n): [r[0]] + list(r[1] or []) for r in te_rows for n in r[3]}
check(te_hist and te_hist[0]["part"] == 1 and te_hist[-1]["part"] == te_hist[-1]["parts"]
      and te_owners.get(("entity", "assembling-machine-1")) == ["base", "space-age"]
      and te_owners.get(("item", "speed-module")) == ["base", "quality", "space-age"]
      and te_owners.get(("recipe", "oil-processing")) == ["space-age"]
      and ("item", "iron-plate") not in te_owners and ("item", "pipe") not in te_owners,
      f"E5: phist with the handshake lists who made and changed each prototype, the base mod's own unchanged ones and "
      f"one without a history left out: {te_rows}")
check(te_hist and min(i for i, m in enumerate(te_msgs) if m.get("t") == "phist") > min(i for i, m in enumerate(te_msgs) if m.get("t") == "ready"),
      "E5: phist comes after ready, with the handshake's other prototype lists")

te_me = g.storage.f3d.puppet
te_x, te_y = te_me.position.x, te_me.position.y


def te_target(e):
    return {"t": "toggle_entity", "u": e.unit_number, "p": te_eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y)}


def te_said(msgs):
    return [m["text"] for m in of_type(msgs, "msg")]


te_cc = spawn("constant-combinator", te_x + 2.5, te_y + 0.5, force="player")
te_cb = te_cc.get_control_behavior()
send(te_target(te_cc))
tick(1)
check(te_cb.enabled is False, "E2: Toggle entity switches a constant combinator off (its control behaviour's enabled)")
send(te_target(te_cc))
tick(1)
check(te_cb.enabled is True and not te_said(take()), "E2: ... and on again, without a word")

te_ps = spawn("power-switch", te_x - 3, te_y + 3, force="player")
send(te_target(te_ps))
tick(1)
check(te_ps.power_switch_state is True, "E2: Toggle entity switches a power switch on")
te_psb = te_ps.get_or_create_control_behavior()
te_psb.circuit_enable_disable = True
send(te_target(te_ps))
tick(1)
check(te_ps.power_switch_state is False, "E2: a power switch with enable/disable set but no wire is still the player's to switch")
te_ids = g.defines.wire_connector_id
F.networks[te_ps] = lua.table_from({te_ids.circuit_red: lua.table_from({"network_id": 7})})
take()
send(te_target(te_ps))
tick(1)
check(te_ps.power_switch_state is False and "Controlled by circuit network" in te_said(take()),
      "E2: a power switch the circuit network controls keeps its state (2.1 greys its switch)")
F.networks[te_ps] = None

te_loco = spawn("locomotive", te_x + 4, te_y - 4, force="player")
te_manual = te_loco.train.manual_mode
send(te_target(te_loco))
tick(1)
check(te_loco.train.manual_mode == (not te_manual), f"E2: Toggle entity turns a locomotive's train between automatic and manual: {te_manual}")
send(te_target(te_loco))
tick(1)
check(te_loco.train.manual_mode == te_manual, "E2: ... and back")

te_far = spawn("constant-combinator", te_x + 60.5, te_y + 0.5, force="player")
take()
send(te_target(te_far))
tick(1)
check(te_far.get_control_behavior().enabled is True and "Out of reach" in te_said(take()), "E2: out of reach it is refused")

te_asm = spawn("assembling-machine-1", te_x - 6.5, te_y - 6.5, force="player")
send(te_target(te_asm))
tick(1)
check(not te_said(take()), "E2: anything else (an assembler) is left as it is, without a word")
for e in (te_cc, te_ps, te_loco, te_far, te_asm):
    e.destroy()

# E5: Factoriopedia's "Show unresearched".
send({"t": "pedia_locked"})
tick(3)
te_lock = of_type(take(), "plock")
check(te_lock and te_lock[-1]["hide"] == 0 and not te_lock[-1]["l"], f"E5: a new save shows unresearched things: {te_lock}")
send({"t": "pedia_locked", "hide": 1})
tick(3)
te_lock = of_type(take(), "plock")
te_locked = {(r[0], r[1]) for m in te_lock for r in m["l"]}
te_auto = g.game.forces["player"].technologies["automation"].researched
check(te_lock and te_lock[-1]["hide"] == 1 and g.storage.f3d.pedia_hide is True
      and ("recipe", "uranium-processing") in te_locked and ("recipe", "oil-processing") not in te_locked
      and ("quality", "epic") in te_locked and ("quality", "normal") not in te_locked
      and ("planet", "nauvis") not in te_locked and ("space-location", "solar-system-edge") in te_locked
      and ("item", "iron-plate") not in te_locked and (("technology", "automation") in te_locked) == (not te_auto),
      f"E5: hiding, plock lists the index entries the force hasn't unlocked (kept in storage): {sorted(te_locked)}")
send({"t": "pedia_locked"})
tick(3)
te_lock = of_type(take(), "plock")
check(te_lock and te_lock[-1]["hide"] == 1, "E5: the save keeps the choice")
send({"t": "pedia_locked", "hide": 0})
tick(3)
te_lock = of_type(take(), "plock")
check(te_lock and te_lock[-1]["hide"] == 0 and not te_lock[-1]["l"] and g.storage.f3d.pedia_hide is None,
      "E5: shown again, nothing is listed")
send({"t": "pedia_locked", "all": 1})
tick(3)
te_lock = of_type(take(), "plock")
te_all = {(r[0], r[1]) for m in te_lock for r in m["l"]}
check(te_lock and te_lock[-1]["hide"] == 0 and te_lock[-1].get("all") == 1
      and ("recipe", "uranium-processing") in te_all
      and ("space-connection", "nauvis-solar-system-edge") in te_all,
      f"plock with all=1 still lists locked entries (including space connections) for red slots while hide=0: {sorted(te_all)}")
