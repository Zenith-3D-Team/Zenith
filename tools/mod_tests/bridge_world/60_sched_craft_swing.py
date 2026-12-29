# Bridge test slice 60_sched_craft_swing.py
# Worker 2-E1 end-to-end verification of Scheduled Crafting v2 + Predicted Inserter Movements + Invalidations:
#   1. Exact analytical craft tick (`crafting_speed / (energy * 60)`), 1-tick tie guard, zero warmup, & productivity bonus
#      (`dt_bonus < dt_craft`).
#   2. Burner fuel depletion (`burner.remaining_burning_fuel` + empty fuel inv -> `dt_fuel < dt_prod`).
#   3. Electric brownout `pnet` monitor (`b.pnet[net_id]`: 6t polling, epoch bump, conf -> 0, 18t clear hysteresis).
#   4. Beacon module hot-swap & built/mined invalidation (`get_beacon_effect_receivers()` -> machine anchor & drill).
#   5. Circuit control behavior (`has_cb`: conf <= 200, 6-12t polling) & `item-request-proxy` (`uncertain = true`).
#   6. `lab` indefinite idle sleep + research wake (`f3d_research_n` / `on_research_finished`) & `rocket-silo` craft vs launch.
#   7. Deduplicated chest anchors (`wooden-chest`, `requester-chest`) + `on_player_fast_transferred` / `dropped_into`.
#   8. `cap > 1` stack pickup, `drop_clear_tick`, `M.left` off_belt `atan2`+extension, `b.act_q` (`SWING_DROP`,
#      `SWING_RETURN`, `BELT_SLEEP` + `wake_belt_actors`), & plain `bs=1` drill analytical drop-tick wake.
#   9. `storage.f3d_extra` multi-client fan-out, 2-peer `F_flatten(storage)` MP determinism, & measured poll reductions.

import math

fresh_world()
SX60, SY60 = 6600.5, 6600.5
ST60 = g.defines.entity_status
RS60 = g.defines.rocket_silo_status
bs60 = g.package.loaded["scripts.belt_sim"]
anc60 = g.package.loaded["scripts.belt_sim_anchor"]
hand60 = g.package.loaded["scripts.belt_sim_hand"]
sch60 = g.package.loaded["scripts.belt_sim_sched"]
opts60 = g.package.loaded["scripts.belt_sim_options"]

H60_V2 = {"t": "hello", "v": 1, "sid": "e1-v2", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1}
H60_V1 = {"t": "hello", "v": 1, "sid": "e1-v1", "w": 1, "z": 1, "bl": 1, "bs": 1}


def opt60(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def tick60(n, hello=H60_V2, port=CLIENT_PORT):
    msgs = []
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send(hello, port=port)
        tick(1)
        msgs.extend(of_type(take(), "bs"))
    return msgs


def cnt60(name):
    return int(bs60.counts[name] or 0)


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})

# ------------------------------------------------------------------------------------------------
# 1. Exact analytical craft tick, tie guard, productivity bonus, confidence >= 850, anchor.covered
# ------------------------------------------------------------------------------------------------
send({**H60_V2, "w": 0})
send({"t": "focus", "x": fixed(SX60 + 20), "y": fixed(SY60 + 20), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

# Recipe iron-gear-wheel has energy=0.5, crafting_speed=0.5 -> dp = 1/60 (60t craft).
# With productivity_bonus=0.25 and bonus_progress=0.90 -> dp_b = 1/240 -> dt_bonus = 24t (< 60t).
asm_p = spawn("assembling-machine-1", SX60, SY60, force="player")
asm_p.set_recipe("iron-gear-wheel")
asm_p.crafting_progress = 0.0
asm_p.bonus_progress = 0.90
asm_p.productivity_bonus = 0.25
asm_p.status = ST60.working
asm_p.electric_network_id = 1
asm_p.electric_buffer_size = 1000
asm_p.energy = 1000
in_b1 = spawn("transport-belt", SX60, SY60 - 3, force="player", direction=4)
in_ins1 = spawn("fast-inserter", SX60, SY60 - 2, force="player")
in_ins1.pickup_target, in_ins1.drop_target = in_b1, asm_p
in_ins1.pickup_position = lua.table_from({"x": SX60, "y": SY60 - 3})
in_ins1.drop_position = lua.table_from({"x": SX60, "y": SY60 - 0.8})
in_ins1.status = ST60.waiting_for_space_in_destination
out_ins1 = spawn("fast-inserter", SX60, SY60 + 2, force="player")
out_b1 = spawn("transport-belt", SX60, SY60 + 3, force="player", direction=4)
out_ins1.pickup_target, out_ins1.drop_target = asm_p, out_b1
out_ins1.pickup_position = lua.table_from({"x": SX60, "y": SY60 + 0.8})
out_ins1.drop_position = lua.table_from({"x": SX60, "y": SY60 + 3})
out_ins1.status = ST60.waiting_for_source_items
for e in (in_b1, in_ins1, asm_p, out_ins1, out_b1):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

while g.storage.f3d.hs_stage is not None:  # how many ticks the handshake takes isn't what is checked
    tick60(1)
tick60(3)
au1 = int(asm_p.unit_number)
inu1 = int(in_ins1.unit_number)
pr1 = lua.eval("""
function(au)
  local b = storage.f3d.bs
  local anc = b and b.anchors and b.anchors[au]
  return anc and { due = anc.due, pred = anc.pred_tick, conf = anc.conf or 0, now = game.tick } or nil
end
""")(au1)
# On first check at t0, bonus completes in ~24t (< 60t craft): zero 10t warmup!
check(pr1 and pr1["pred"] is not None and 20 <= int(pr1["pred"]) - int(pr1["now"]) <= 26,
      f"sched craft: productivity bonus predicts dt_bonus wake (~24t, zero warmup): {dict(pr1) if pr1 else None}")

# Step exact bonus & craft ticks to earn conf >= 850.
c0 = cnt60("anchor_checks")
dp = 0.5 / (0.5 * 60)
dp_b = dp * 0.25
for step in range(420):
    now = int(g.game.tick) + 1
    cp = float(asm_p.crafting_progress) + dp
    if cp >= 1.0 - 1e-9:
        cp -= 1.0
        asm_p.products_finished = int(asm_p.products_finished) + 1
    asm_p.crafting_progress = cp
    bp = float(asm_p.bonus_progress) + dp_b
    if bp >= 1.0 - 1e-9:
        bp -= 1.0
        asm_p.products_finished = int(asm_p.products_finished) + 1
    asm_p.bonus_progress = bp
    tick60(1)
c_checks = cnt60("anchor_checks") - c0
cov_info = lua.eval("""
function(au, iu)
  local b = storage.f3d.bs
  local anc = b.anchors and b.anchors[au]
  local am = package.loaded["scripts.belt_sim_anchor"]
  return { conf = anc and anc.conf or 0, covered = am.covered(b, iu) }
end
""")(au1, inu1)
check(int(cov_info["conf"]) >= 850 and bool(cov_info["covered"]),
      f"sched craft: matched wraps build conf >= 850 and anchor.covered(b, iu)=true: {dict(cov_info)}")
check(c_checks < 30, f"sched craft: mid-craft sleep keeps anchor_checks low over 420t ({c_checks} checks)")

# ------------------------------------------------------------------------------------------------
# 2. Burner fuel depletion (`dt_fuel < dt_prod`)
# ------------------------------------------------------------------------------------------------
furn_b = spawn("stone-furnace", SX60 + 6, SY60, force="player")
furn_b.get_inventory(g.defines.inventory.furnace_source).insert(lua.table_from({"name": "iron-ore", "count": 10}))
furn_b.status = ST60.working
furn_b.crafting_progress = 0.0
furn_b.burner.remaining_burning_fuel = 1500.0 * 12.0  # 12t remaining, fuel inv empty (1500/t at 90kW)
f_in_b = spawn("transport-belt", SX60 + 6, SY60 - 3, force="player", direction=4)
f_in = spawn("inserter", SX60 + 6, SY60 - 2, force="player")
f_in.pickup_target, f_in.drop_target = f_in_b, furn_b
f_in.status = ST60.waiting_for_space_in_destination
for e in (f_in_b, f_in, furn_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(2)
fu_info = lua.eval("function(u) local anc = storage.f3d.bs.anchors[u]; return anc and {dt = (anc.due or 0) - game.tick} or nil end")(int(furn_b.unit_number))
check(fu_info and 10 <= int(fu_info["dt"]) <= 13,
      f"burner fuel: predicts dt_fuel (~12t) before craft wrap: {dict(fu_info) if fu_info else None}")

# ------------------------------------------------------------------------------------------------
# 3. Electric brownout `pnet` monitor + 18t recovery hysteresis
# ------------------------------------------------------------------------------------------------
ep0 = lua.eval("function() local pn = storage.f3d.bs.pnet; return pn and pn[1] and pn[1].epoch or 0 end")()
asm_p.energy = 200  # < 0.99 * 1000 -> brownout!
asm_p.status = ST60.low_power
tick60(8)
brown_state = lua.eval("""
function(au, iu)
  local b = storage.f3d.bs
  local pn = b.pnet and b.pnet[1]
  local anc = b.anchors and b.anchors[au]
  local am = package.loaded["scripts.belt_sim_anchor"]
  return {
    epoch = pn and pn.epoch or 0,
    brown = pn and pn.brownout or false,
    conf = anc and anc.conf or -1,
    covered = am.covered(b, iu),
  }
end
""")(au1, inu1)
check(bool(brown_state["brown"]) and int(brown_state["epoch"]) > int(ep0) and int(brown_state["conf"]) == 0
      and not bool(brown_state["covered"]),
      f"pnet brownout: bumps epoch, drops conf=0, covered=false: {dict(brown_state)}")

# Restore power: stays in brownout for < 18t clean hysteresis, clears after 18t clean.
asm_p.energy = 1000
asm_p.status = ST60.working
tick60(10)
early_clr = lua.eval("function() return storage.f3d.bs.pnet[1].brownout == true end")()
tick60(16)
late_clr = lua.eval("function() return storage.f3d.bs.pnet[1].brownout == false end")()
check(bool(early_clr) and bool(late_clr),
      f"pnet recovery: 18t clean hysteresis holds early ({early_clr}) then clears ({late_clr})")

# ------------------------------------------------------------------------------------------------
# 4. Beacon module hot-swap & build/mine (`get_beacon_effect_receivers()`) invalidating machine & drill
# ------------------------------------------------------------------------------------------------
# Build ore & drill in beacon range + push asm_p conf back up first.
ore60 = spawn("iron-ore", SX60 + 12, SY60)
dr_b = spawn("electric-mining-drill", SX60 + 12, SY60, force="player")
dr_belt = spawn("transport-belt", SX60 + 12, SY60 - 2, force="player", direction=4)
dr_b.drop_position = lua.table_from({"x": SX60 + 12, "y": SY60 - 1.8})
dr_b.drop_target = dr_belt
dr_b.mining_target = ore60
dr_b.status = ST60.working
dr_b.electric_network_id = 1
dr_b.electric_buffer_size = 1000
dr_b.energy = 1000
for e in (dr_belt, dr_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(12)
lua.execute(f"storage.f3d.bs.anchors[{au1}].conf = 950; storage.f3d.bs.anchors[{au1}].r_energy = 0.5")

bcn = spawn("beacon", SX60 + 2, SY60, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": bcn}))
bcn_inv = lua.eval("""
function(au, du)
  local b = storage.f3d.bs
  local anc = b.anchors and b.anchors[au]
  return {
    conf = anc and anc.conf or -1,
    r_energy = anc and anc.r_energy,
    unc = anc and anc.uncertain or false,
    has_drill = storage.f3d_sched and storage.f3d_sched[1] and storage.f3d_sched[1].src[du * 8 + 1] ~= nil or false,
  }
end
""")(au1, int(dr_b.unit_number))
check(int(bcn_inv["conf"]) == 0 and bcn_inv["r_energy"] is None and bool(bcn_inv["has_drill"]),
      f"beacon invalidation: build drops receiver conf=0 & clears cached recipe meta ({dict(bcn_inv)})")

# Also test on_gui_closed (module swap inside beacon) & beacon mined
lua.execute(f"storage.f3d.bs.anchors[{au1}].conf = 900")
F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "entity": bcn}))
conf_after_gui = lua.eval(f"storage.f3d.bs.anchors[{au1}].conf")
check(int(conf_after_gui) == 0, f"beacon module swap (on_gui_closed): drops receiver conf=0 ({conf_after_gui})")

# ------------------------------------------------------------------------------------------------
# 5. Circuit `has_cb` cap <= 200 & `item-request-proxy` uncertainty
# ------------------------------------------------------------------------------------------------
# An unused control behaviour controls nothing (circuit_ev_034 classifies it "none"): give it a circuit condition.
asm_p.get_or_create_control_behavior().circuit_enable_disable = True
F["raise"]("on_gui_closed", lua.table_from({"player_index": 1, "entity": asm_p}))
lua.execute(f"storage.f3d.bs.anchors[{au1}].conf = 950")  # test enforcement during next check
tick60(16)
cb_st = lua.eval("""
function(au, iu)
  local b = storage.f3d.bs
  local anc = b.anchors[au]
  local am = package.loaded["scripts.belt_sim_anchor"]
  return { has_cb = anc.has_cb or false, conf = anc.conf or 0, covered = am.covered(b, iu), dt = (anc.due or 0) - game.tick }
end
""")(au1, inu1)
check(bool(cb_st["has_cb"]) and int(cb_st["conf"]) <= 200 and not bool(cb_st["covered"]) and int(cb_st["dt"]) <= 12,
      f"circuit has_cb: caps conf <= 200, covered=false, polls <= 12t ({dict(cb_st)})")

# item-request-proxy on furn_b
proxy = F.surface.create_entity(lua.table_from({
    "name": "item-request-proxy",
    "position": lua.table_from({"x": SX60 + 6, "y": SY60}),
    "force": "player",
    "target": furn_b,
    "modules": lua.table_from([]),
}))
F["raise"]("script_raised_built", lua.table_from({"entity": proxy}))
px_on = lua.eval(f"function() local a = storage.f3d.bs.anchors[{int(furn_b.unit_number)}]; return a and {{unc = a.uncertain or false, conf = a.conf or 0}} or nil end")()
F["raise"]("script_raised_destroy", lua.table_from({"entity": proxy}))
proxy.destroy()
tick60(14)
px_off = lua.eval(f"function() local a = storage.f3d.bs.anchors[{int(furn_b.unit_number)}]; return a and {{unc = a.uncertain or false}} or nil end")()
check(bool(px_on and px_on["unc"]) and int(px_on["conf"]) == 0 and px_off and not bool(px_off["unc"]),
      f"item-request-proxy: sets uncertain=true/conf=0 then clears on destroy ({dict(px_on)} -> {dict(px_off)})")

# ------------------------------------------------------------------------------------------------
# 6. `lab` indefinite idle sleep + research wake & `rocket-silo` craft vs launch animation
# ------------------------------------------------------------------------------------------------
lab60 = spawn("lab", SX60 + 18, SY60, force="player")
lab60.status = ST60.no_research_in_progress
lab_in_b = spawn("transport-belt", SX60 + 18, SY60 - 3, force="player", direction=4)
lab_in = spawn("inserter", SX60 + 18, SY60 - 2, force="player")
lab_in.pickup_target, lab_in.drop_target = lab_in_b, lab60
lab_in.status = ST60.waiting_for_space_in_destination
for e in (lab_in_b, lab_in, lab60):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(12)
lab_u = int(lab60.unit_number)
c_lab0 = cnt60("anchor_checks")
lab_due0 = lua.eval(f"function() local a = storage.f3d.bs.anchors[{lab_u}]; return a and {{is_lab=a.is_lab, due=a.due}} or nil end")()
tick60(60)
lab_idle_checks = cnt60("anchor_checks") - c_lab0
# Trigger research finished -> wakes lab immediately
F["raise"]("on_research_finished", lua.table_from({"research": g.game.forces.player.technologies.automation}))
lab_woke = lua.eval(f"function() local a = storage.f3d.bs.anchors[{lab_u}]; return a ~= nil and a.due ~= nil and a.due <= game.tick + 1 end")()
check(lab_due0 and bool(lab_due0["is_lab"]) and lab_due0["due"] is None and bool(lab_woke),
      f"lab anchor: sleeps indefinitely on idle (due=nil), wakes on research event ({dict(lab_due0)}, woke={lab_woke}, idle_dt_checks={lab_idle_checks})")
# circuit_ev_034 (0.3.3 default): a research whose effects classify as "none" and a research start still wake labs.
tick60(30)
lab_due1 = lua.eval(f"function() local a = storage.f3d.bs.anchors[{lab_u}]; return a and a.due end")()
F["raise"]("on_research_started", lua.table_from({"research": g.game.forces.player.technologies.automation}))
lab_woke_st = lua.eval(f"function() local a = storage.f3d.bs.anchors[{lab_u}]; return a ~= nil and a.due ~= nil and a.due <= game.tick + 1 end")()
check(lab_due1 is None and bool(lab_woke_st),
      f"lab anchor: back asleep (due={lab_due1}), research started wakes it (woke={lab_woke_st}, circuit_ev_034={bool(lua.eval('function() return package.loaded[\"scripts.perf\"].exp(\"circuit_ev_034\") end')())})")

# Working lab packs sleep
lab60.status = ST60.working
lab60.researching_speed = 1.0
g.game.forces.player.research_progress = 0.0
tick60(6)
lab_work_due = lua.eval(f"function() local a = storage.f3d.bs.anchors[{lab_u}]; return a and (a.due - game.tick) or 0 end")()
check(int(lab_work_due) >= 12, f"lab anchor: working sleeps toward research boundary ({lab_work_due}t)")

# Rocket silo: crafting vs launching animation
silo = spawn("rocket-silo", SX60 + 26, SY60, force="player")
silo.set_recipe("rocket-part")
silo.rocket_silo_status = RS60.building_rocket
silo.status = ST60.working
silo.crafting_progress = 0.2
silo.crafting_speed = 1.0
silo_b = spawn("transport-belt", SX60 + 26, SY60 - 6, force="player", direction=4)
silo_in = spawn("inserter", SX60 + 26, SY60 - 5, force="player")
silo_in.pickup_target, silo_in.drop_target = silo_b, silo
silo_in.status = ST60.waiting_for_space_in_destination
for e in (silo_b, silo_in, silo):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(6)
silo_u = int(silo.unit_number)
silo_st1 = lua.eval(f"function() local a = storage.f3d.bs.anchors[{silo_u}]; return a and {{is_silo=a.is_silo, conf=a.conf or 0, pred=a.pred_tick ~= nil, due=a.due - game.tick}} or nil end")()
lua.execute(f"storage.f3d.bs.anchors[{silo_u}].conf = 900; storage.f3d.bs.anchors[{silo_u}].pred_tick = game.tick")
silo.rocket_silo_status = RS60.launch_started
tick60(2)
silo_st2 = lua.eval(f"function() local a = storage.f3d.bs.anchors[{silo_u}]; return a and {{conf=a.conf or 0}} or nil end")()
check(silo_st1 and bool(silo_st1["is_silo"]) and int(silo_st1["due"]) > 30 and silo_st2 and int(silo_st2["conf"]) == 900,
      f"rocket-silo anchor: crafts predicted, launch animation ignored safely ({dict(silo_st1)} -> {dict(silo_st2)})")

# ------------------------------------------------------------------------------------------------
# 7. Deduplicated chest anchor (3 inserters -> 1 anchor) + fast_transferred / dropped_into wake
# ------------------------------------------------------------------------------------------------
wchest = spawn("wooden-chest", SX60 + 34, SY60, force="player")
lchest = spawn("requester-chest", SX60 + 34, SY60 + 6, force="player")
ch_belts, ch_ins = [], []
for dy, tgt in ((-2, wchest), (-2, lchest)):
    cb = spawn("transport-belt", SX60 + 34, tgt.position.y + dy - 1, force="player", direction=4)
    ci = spawn("fast-inserter", SX60 + 34, tgt.position.y + dy, force="player")
    ci.pickup_target, ci.drop_target = cb, tgt
    ci.status = ST60.waiting_for_source_items
    ch_belts.append(cb); ch_ins.append(ci)
for dx in (-1, 1):
    cb = spawn("transport-belt", SX60 + 34 + dx * 2, SY60, force="player", direction=4)
    ci = spawn("fast-inserter", SX60 + 34 + dx, SY60, force="player")
    ci.pickup_target, ci.drop_target = wchest, cb
    ci.status = ST60.waiting_for_source_items
    ch_belts.append(cb); ch_ins.append(ci)
for e in [wchest, lchest] + ch_belts + ch_ins:
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(12)
ch_info = lua.eval("""
function(wu, lu)
  local b = storage.f3d.bs
  local aw, al = b.anchors[wu], b.anchors[lu]
  return {
    w_chest = aw and aw.is_chest or false,
    w_ins = aw and (#aw.in_u + #aw.out_u) or 0,
    l_logi = al and al.is_logistic or false,
  }
end
""")(int(wchest.unit_number), int(lchest.unit_number))
check(bool(ch_info["w_chest"]) and int(ch_info["w_ins"]) == 3 and bool(ch_info["l_logi"]),
      f"chest anchor: deduplicates 3 inserters into 1 wooden-chest anchor & flags logistic chest ({dict(ch_info)})")

F["raise"]("on_player_fast_transferred", lua.table_from({"player_index": 1, "entity": wchest, "from_player": True}))
ft_due = lua.eval(f"storage.f3d.bs.anchors[{int(wchest.unit_number)}].due <= game.tick + 1")
F["raise"]("on_player_dropped_item_into_entity", lua.table_from({"player_index": 1, "entity": lchest}))
di_due = lua.eval(f"storage.f3d.bs.anchors[{int(lchest.unit_number)}].due <= game.tick + 1")
check(bool(ft_due) and bool(di_due),
      f"chest events: fast_transferred ({ft_due}) and dropped_item_into_entity ({di_due}) wake anchor")

# ------------------------------------------------------------------------------------------------
# 8. M.left off_belt, cap > 1 pickup wait + drop_clear_tick, b.act_q swing/return/belt & plain drill
# ------------------------------------------------------------------------------------------------
# 8a. cap > 1 pickup wait + drop_clear_tick on bulk-inserter
blk_b1 = spawn("transport-belt", SX60 - 10, SY60 + 10, force="player", direction=4)
blk_b2 = spawn("transport-belt", SX60 - 10, SY60 + 12, force="player", direction=4)
blk_ins = spawn("bulk-inserter", SX60 - 10, SY60 + 11, force="player")
blk_ins.pickup_target, blk_ins.drop_target = blk_b1, blk_b2
blk_ins.pickup_position = lua.table_from({"x": SX60 - 10, "y": SY60 + 10})
blk_ins.drop_position = lua.table_from({"x": SX60 - 10, "y": SY60 + 12})
blk_ins.inserter_target_pickup_count = 3
F.put_on_belt(blk_b1, 1, "iron-plate", 0.5, 60001)
for e in (blk_b1, blk_b2, blk_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(8)

# Hand stays inside pickup zone with held_count=1 (< cap=3): NO hsw SWING yet!
sw0 = cnt60("hand_swings")
F.set_hand(blk_ins, SX60 - 10, SY60 + 10.1, "iron-plate", 1)
tick60(2)
sw_mid = cnt60("hand_swings")
# Now reaches cap=3: emits hsw SWING with hs[9] drop_clear_tick > hs[1]!
F.set_hand(blk_ins, SX60 - 10, SY60 + 10.1, "iron-plate", 3)
tick60(4)
blk_st = lua.eval(f"function() local a = storage.f3d.bs.actors[{int(blk_ins.unit_number)}]; return a and {{hs1 = a.hs and a.hs[1], hs9 = a.hs and a.hs[9], hp = a.hp ~= nil}} or nil end")()
sw1 = cnt60("hand_swings")
check(sw_mid == sw0 and sw1 == sw0 + 1 and blk_st and blk_st["hs9"] is not None and int(blk_st["hs9"]) > int(blk_st["hs1"]),
      f"cap>1 pickup: waits at count=1 ({sw_mid}=={sw0}), swings at count=3 ({sw1}), drop_clear_tick hs9>hs1 ({dict(blk_st) if blk_st else None})")

while g.game.tick % 6 != 4:  # the hands below move between two looks at them (every 6 ticks)
    tick60(1)

# Check b.act_q SWING_DROP (zero mid-swing polls) and SWING_RETURN (zero empty-return polls) on unanchored belt-to-belt inserter
b2b_1 = spawn("transport-belt", SX60 - 16, SY60 + 10, force="player", direction=4)
b2b_2 = spawn("transport-belt", SX60 - 16, SY60 + 12, force="player", direction=4)
b2b_ins = spawn("fast-inserter", SX60 - 16, SY60 + 11, force="player")
b2b_ins.pickup_target, b2b_ins.drop_target = b2b_1, b2b_2
b2b_ins.pickup_position = lua.table_from({"x": SX60 - 16, "y": SY60 + 10})
b2b_ins.drop_position = lua.table_from({"x": SX60 - 16, "y": SY60 + 12})
F.put_on_belt(b2b_1, 1, "iron-plate", 0.5, 60002)
for e in (b2b_1, b2b_2, b2b_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(12)
b2b_u = int(b2b_ins.unit_number)
F.set_hand(b2b_ins, SX60 - 16, SY60 + 10, "iron-plate")
tick60(6)
q_sw = lua.eval(f"function() local d = storage.f3d.bs.act_due and storage.f3d.bs.act_due[{b2b_u}]; return d and {{kind=d.kind, dt=d.t - game.tick}} or nil end")()
t_pick = int(lua.eval(f"storage.f3d.bs.actors[{b2b_u}][8]"))
tick60(4)  # still before land_tick -> must be ZERO extra polls of b2b_u while sleeping!
t_mid = int(lua.eval(f"storage.f3d.bs.actors[{b2b_u}][8]"))
tick60(5)  # passes land_tick=12
F.set_hand(b2b_ins, SX60 - 16, SY60 + 12, None)
tick60(6)
q_ret = lua.eval(f"function() local d = storage.f3d.bs.act_due and storage.f3d.bs.act_due[{b2b_u}]; return d and {{kind=d.kind, dt=d.t - game.tick}} or nil end")()
t_land = int(lua.eval(f"storage.f3d.bs.actors[{b2b_u}][8]"))
tick60(4)
t_ret = int(lua.eval(f"storage.f3d.bs.actors[{b2b_u}][8]"))
check(q_sw and q_sw["kind"] == "swing" and t_mid == t_pick and q_ret and q_ret["kind"] == "return" and t_ret == t_land,
      f"b.act_q swing/return: pickup sleep ({q_sw}), 0 mid-swing (a[8] {t_pick}->{t_mid}), return sleep ({q_ret}), 0 mid-return (a[8] {t_land}->{t_ret})")

# M.left off_belt check: unanchored gun-turret inserter with radial offset predicts max(rot_ticks, ext_ticks)
off_ins = spawn("fast-inserter", SX60 - 20, SY60 + 11, force="player")
off_b = spawn("transport-belt", SX60 - 20, SY60 + 12, force="player", direction=4)
off_c = spawn("gun-turret", SX60 - 20, SY60 + 10, force="player")
off_ins.pickup_target, off_ins.drop_target = off_b, off_c
off_ins.pickup_position = lua.table_from({"x": SX60 - 20, "y": SY60 + 12})
off_ins.drop_position = lua.table_from({"x": SX60 - 20, "y": SY60 + 10})
for e in (off_c, off_b, off_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick60(6)
# Drop north (+0, -1 -> angle 0.75, rd=1.0). Hand at east (+1.5, 0 -> angle 0, r=1.5):
# rot diff = 0.25/0.04 = 7t, ext diff = 0.5/0.05 = 10t -> predict_land = now + 10t.
F.set_hand(off_ins, SX60 - 20 + 1.5, SY60 + 11, "iron-plate")
tick60(6)
off_t = lua.eval(f"""
function(u)
  local b = storage.f3d.bs
  local a = b.actors[u]
  local d = b.act_due and b.act_due[u]
  local lt = (a and a.hs and a.hs[1]) or (d and d.t)
  return lt and (lt - game.tick) or -1
end
""")(int(off_ins.unit_number))
check(3 <= int(off_t) <= 10, f"M.left off_belt: radial+angle predicts accurate remaining ticks ({off_t})")

# 8b. Plain bs=1 client analytical drill drop-tick schedule via b.act_q
send({"t": "bye"})
tick(2)
take()
send({**H60_V1, "w": 0})
send({"t": "focus", "x": fixed(SX60 + 12), "y": fixed(SY60), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
dr_b.mining_progress = 0.0
ds0 = cnt60("act_q_drill_sleeps")
tick60(14, hello=H60_V1)
ds1 = cnt60("act_q_drill_sleeps")
d_due = lua.eval(f"function() local d = storage.f3d.bs.act_due and storage.f3d.bs.act_due[{int(dr_b.unit_number)}]; return d and {{kind=d.kind, dt=d.t - game.tick}} or nil end")()
check(ds1 > ds0 and d_due and d_due["kind"] == "drill" and int(d_due["dt"]) > 30,
      f"plain bs=1 drill: analytical tick-0 drop-tick sleep in b.act_q ({dict(d_due) if d_due else None}, sleeps +{ds1 - ds0})")

# ------------------------------------------------------------------------------------------------
# 9. `f3d_extra` multi-client fan-out, 2-peer F_flatten(storage) determinism, & measured poll reduction
# ------------------------------------------------------------------------------------------------
# Connect primary H60_V2 and secondary extra client on CLIENT_PORT + 51
send({"t": "bye"})
tick(2)
take()
mp60_was = F.multiplayer
F.multiplayer = True
p2 = CLIENT_PORT + 51
send({**H60_V2, "w": 0})
send({"t": "focus", "x": fixed(SX60), "y": fixed(SY60), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**H60_V2, "sid": "e1-extra", "w": 0}, port=p2)
send({"t": "focus", "x": fixed(SX60 + 1), "y": fixed(SY60), "r": 64}, port=p2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=p2)
for _ in range(12):
    tick(1)
    F.take_sent()
lua.execute(f"""
storage.f3d.bs.anchors[{au1}].conf = 900
if storage.f3d_extra and storage.f3d_extra[{p2}] and storage.f3d_extra[{p2}].bs and storage.f3d_extra[{p2}].bs.anchors[{au1}] then
  storage.f3d_extra[{p2}].bs.anchors[{au1}].conf = 900
end
""")
# Direct call to belt_sim.on_world_mutated (e.g. from un-wrapped event) must fan out to BOTH clients!
lua.eval("function(bcn) package.loaded['scripts.belt_sim'].on_world_mutated(bcn, 'configured') end")(bcn)
fan_out = lua.eval(f"""
function()
  local c1 = storage.f3d.bs.anchors[{au1}].conf
  local st2 = storage.f3d_extra and storage.f3d_extra[{p2}]
  local c2 = st2 and st2.bs and st2.bs.anchors[{au1}] and st2.bs.anchors[{au1}].conf or -1
  return {{ c1 = c1, c2 = c2 }}
end
""")()
check(int(fan_out["c1"]) == 0 and int(fan_out["c2"]) == 0,
      f"f3d_extra fan-out: belt_sim.on_world_mutated invalidates BOTH storage.f3d and f3d_extra ({dict(fan_out)})")
send({"t": "bye"}, port=p2)
send({"t": "bye"})
tick(2)
F.take_sent()
F.multiplayer = mp60_was

# Poll reduction measurement: E1 ON vs legacy OFF on clean steady factory (4 assemblers + 2 b2b + 2 drills)
def measure_polls(e1_on):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    ST_m = g.defines.entity_status
    opt60("mach_anchor " + ("on" if e1_on else "off"))
    opt60("anchor_swing_sleep " + ("on" if e1_on else "off"))
    opt60("anchor_pnet " + ("on" if e1_on else "off"))
    opt60("sched " + ("on" if e1_on else "off"))
    mx, my = 6800.5, 6800.5
    asms = []
    for i in range(4):
        ax = mx + i * 8
        am = spawn("assembling-machine-1", ax, my, force="player")
        am.set_recipe("iron-gear-wheel")
        am.status = ST_m.working
        bi = spawn("transport-belt", ax, my - 3, force="player", direction=4)
        bo = spawn("transport-belt", ax, my + 3, force="player", direction=4)
        ii = spawn("fast-inserter", ax, my - 2, force="player")
        io = spawn("fast-inserter", ax, my + 2, force="player")
        ii.pickup_target, ii.drop_target = bi, am
        ii.status = ST_m.waiting_for_space_in_destination
        io.pickup_target, io.drop_target = am, bo
        io.status = ST_m.waiting_for_source_items
        for e in (bi, bo, ii, io, am):
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        asms.append(am)
    b2b_ins_m = []
    for i in range(2):
        bx = mx + i * 4
        b1 = spawn("transport-belt", bx, my + 8, force="player", direction=4)
        b2 = spawn("transport-belt", bx, my + 10, force="player", direction=4)
        bi = spawn("fast-inserter", bx, my + 9, force="player")
        bi.pickup_target, bi.drop_target = b1, b2
        bi.pickup_position = lua.table_from({"x": bx, "y": my + 8})
        bi.drop_position = lua.table_from({"x": bx, "y": my + 10})
        for e in (b1, b2, bi):
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        b2b_ins_m.append((bi, bx, my + 8, my + 10))
    drills_m = []
    for i in range(2):
        dx = mx + 20 + i * 5
        o = spawn("iron-ore", dx, my)
        d = spawn("electric-mining-drill", dx, my, force="player")
        db = spawn("transport-belt", dx, my - 2, force="player", direction=4)
        d.drop_target, d.mining_target, d.status = db, o, ST_m.working
        for e in (db, d):
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        drills_m.append((d, db))
    send({**H60_V2, "w": 0})
    send({"t": "focus", "x": fixed(mx + 12), "y": fixed(my + 4), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    bs_m = g.package.loaded["scripts.belt_sim"]
    tick60(30)
    a0 = int(bs_m.counts["actors"] or 0)
    ac0 = int(bs_m.counts["anchor_checks"] or 0)
    mc0 = int(bs_m.counts["mach_checks"] or 0)
    dp_m = 0.5 / (0.5 * 60)
    duid = 68000
    for step in range(300):
        for am in asms:
            cp = float(am.crafting_progress) + dp_m
            if cp >= 1.0 - 1e-9:
                cp -= 1.0
                am.products_finished = int(am.products_finished) + 1
            am.crafting_progress = cp
        for d, db in drills_m:
            mp = float(d.mining_progress) + 1.0 / 60.0
            if mp >= 1.0 - 1e-9:
                mp -= 1.0
                duid += 1
                F.put_on_belt(db, 1, "iron-ore", 0.5, duid)
            d.mining_progress = mp
        phase = step % 24
        if phase == 0:
            for bi, bx, y0, _ in b2b_ins_m:
                F.set_hand(bi, bx, y0, "iron-plate")
        elif phase == 12:
            for bi, bx, _, y1 in b2b_ins_m:
                F.set_hand(bi, bx, y1, None)
        tick60(1)
    return (
        int(bs_m.counts["actors"] or 0) - a0,
        int(bs_m.counts["anchor_checks"] or 0) - ac0,
        int(bs_m.counts["mach_checks"] or 0) - mc0,
        int(bs_m.counts["sched_checks"] or 0),
        int(bs_m.counts["anchor_polls_skipped"] or 0),
        int(bs_m.counts["act_q_skipped"] or 0),
        int(bs_m.counts["sched_polls_skipped"] or 0),
    )

m_off = measure_polls(False)
m_on = measure_polls(True)
total_off = m_off[0] + m_off[1] + m_off[2] + m_off[3]
total_on = m_on[0] + m_on[1] + m_on[2] + m_on[3]
for k in ("mach_anchor", "anchor_swing_sleep", "anchor_pnet", "sched"):
    opt60(k + " default")
print(f"  E1 poll reduction (300t steady factory): total checks {total_off} -> {total_on} "
      f"(off={m_off}, on={m_on}; -{100.0 * (total_off - total_on) / max(1, total_off):.1f}%)")
check(total_off >= 200 and total_on < total_off and m_on[1] < 80 and m_on[5] > 0,
      f"E1 poll reduction verified (non-vacuous): {total_off} -> {total_on} (act_q_skipped={m_on[5]})")

# Two-peer F_flatten(storage) determinism with E1 features active
fresh_world()
ST60 = g.defines.entity_status
raw_next60, raw_pairs60 = g.next, g.pairs
src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
pa = g.F_load_peer(str(MOD / "control.lua"))
h0 = F.handlers
F.handlers = pa.handlers
pa.on_load()
mp_w = F.multiplayer
F.multiplayer = True

TX60, TY60 = 6700.5, 6700.5
det_asm = spawn("assembling-machine-1", TX60, TY60, force="player")
det_asm.set_recipe("iron-gear-wheel")
det_asm.status = ST60.working
det_asm.electric_network_id = 1
det_asm.electric_buffer_size = 1000
det_asm.energy = 1000
det_b_in = spawn("transport-belt", TX60, TY60 - 3, force="player", direction=4)
det_ins = spawn("fast-inserter", TX60, TY60 - 2, force="player")
det_ins.pickup_target, det_ins.drop_target = det_b_in, det_asm
det_b2b1 = spawn("transport-belt", TX60 + 5, TY60 - 1, force="player", direction=4)
det_b2b2 = spawn("transport-belt", TX60 + 5, TY60 + 1, force="player", direction=4)
det_b2bi = spawn("fast-inserter", TX60 + 5, TY60, force="player")
det_b2bi.pickup_target, det_b2bi.drop_target = det_b2b1, det_b2b2
det_ch = spawn("wooden-chest", TX60 + 10, TY60, force="player")
det_ch_i = spawn("inserter", TX60 + 10, TY60 - 1, force="player")
det_ch_b = spawn("transport-belt", TX60 + 10, TY60 - 2, force="player", direction=4)
det_ch_i.pickup_target, det_ch_i.drop_target = det_ch_b, det_ch
for e in (det_b_in, det_ins, det_asm, det_b2b1, det_b2b2, det_b2bi, det_ch, det_ch_b, det_ch_i):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

send({**H60_V2, "w": 0})
send({"t": "focus", "x": fixed(TX60), "y": fixed(TY60), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
pa.storage = g.storage
F.take_sent()
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(pa.storage)
pb.on_load()

diff60 = None
for step in range(180):
    now = int(g.game.tick) + 1
    det_asm.crafting_progress = ((float(det_asm.crafting_progress) + 1.0 / 60.0) % 1.0)
    if step == 40:
        det_asm.energy = 300
        det_asm.status = ST60.low_power
    elif step == 70:
        det_asm.energy = 1000
        det_asm.status = ST60.working
    elif step == 100:
        F.set_hand(det_b2bi, TX60 + 5, TY60 - 1, "iron-plate")
    elif step == 115:
        F.set_hand(det_b2bi, TX60 + 5, TY60 + 1, None)
    if now % 100 == 0:
        g.F_two_packet(pa, pb, json.dumps(H60_V2), CLIENT_PORT)
    g.F_two_tick(pa, pb)
    if step % 15 == 14 or step == 179:
        ta, tb = g.F_flatten(pa.storage), g.F_flatten(pb.storage)
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            diff60 = f"tick {now}: host={sorted(la - lb)[:4]} joiner={sorted(lb - la)[:4]}"
            break
F.take_sent()
check(diff60 is None, f"two peers, E1 craft+swing+pnet+act_q: F_flatten(storage) identical ({diff60})")
g.storage = pa.storage
F.handlers = h0
g.next, g.pairs = raw_next60, raw_pairs60
F.on_load()
F.multiplayer = mp_w
tick(2)
F.take_sent()

# Independent recipe-backed craft test variant (consuming real recipe ingredients, speed, energy, and burner fuel,
# with fallback HELLO lacking `hp` so `bs.sl` snapshots are verified directly on every take and put).
R60_HELLO = {"t": "hello", "v": 1, "sid": "craft-recipe", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "lg": 1}


def run_recipe_variant(kind):
    fresh_world()
    st_r = g.defines.entity_status
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
    RX, RY = 6800.5, 6800.5
    furnace = (kind == "fuel")
    m = spawn("stone-furnace" if furnace else "assembling-machine-1", RX, RY, force="player")
    feed = spawn("transport-belt", RX, RY - 3, force="player", direction=4)
    arm_in = spawn("fast-inserter", RX, RY - 2, force="player")
    arm_out = spawn("fast-inserter", RX, RY + 2, force="player")
    exit_belt = spawn("transport-belt", RX, RY + 3, force="player", direction=4)

    in_inv = m.get_inventory(2)
    out_inv = m.get_output_inventory()
    if furnace:
        in_inv.insert(lua.table_from({"name": "iron-ore", "count": 12}))
        fuel_item = "wood"
        m.burner.remaining_burning_fuel = 45000
    else:
        m.set_recipe("iron-gear-wheel")
        in_inv.insert(lua.table_from({"name": "iron-plate", "count": 2}))
    rec_pair = m.get_recipe()
    rec = rec_pair[0] if isinstance(rec_pair, tuple) else rec_pair
    check(rec is not None and float(rec.energy) > 0, f"recipe_craft[{kind}]: machine has active LuaRecipe")
    dp = float(m.crafting_speed) / (float(rec.energy) * 60.0)
    craft_ticks = max(1, round(1.0 / dp))
    prod_name = str(rec.products[1].name)
    prod_amt = int(rec.products[1].amount or 1)
    ing_name = "iron-ore" if furnace else str(rec.ingredients[1].name)
    ing_amt = 1 if furnace else int(rec.ingredients[1].amount or 1)

    in_item = fuel_item if furnace else ing_name
    total_feed = 3 if (furnace or kind == "space_released") else 6
    feed_uids = [68100 + i for i in range(total_feed)]
    out_uids = [68200 + i for i in range(3)]
    for i, uid in enumerate(feed_uids):
        F.put_on_belt(feed, 2, in_item, min(0.85, 0.22 * (i + 1)), uid)

    for arm, src, dest, y0, y1 in [(arm_in, feed, m, -3, -1), (arm_out, m, exit_belt, 1, 3)]:
        arm.pickup_target, arm.drop_target = src, dest
        arm.pickup_position = lua.table_from({"x": RX, "y": RY + y0})
        arm.drop_position = lua.table_from({"x": RX, "y": RY + y1})
        F.set_hand(arm, RX, RY + y0, None)
    arm_in.status = st_r.working if furnace else st_r.waiting_for_space_in_destination
    arm_out.status = st_r.waiting_for_source_items
    m.status = st_r.working
    m.crafting_progress = 0.25

    for ent in (feed, arm_in, m, arm_out, exit_belt):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

    send({**R60_HELLO, "w": 0})
    send({"t": "focus", "x": fixed(RX - 10), "y": fixed(RY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})

    lanes = (int(feed.unit_number) * 8 + 2, int(exit_belt.unit_number) * 8 + 2)
    snapshots = []

    def step_tick(sim_t):
        if (int(g.game.tick) + 1) % 100 == 0:
            send(R60_HELLO)
        tick(1)
        for msg in of_type(take(), "bs"):
            blocks = msg.get("sl", [])
            i = 0
            while i < len(blocks):
                key, _, n = blocks[i:i + 3]
                if key in lanes:
                    snapshots.append((sim_t, lanes.index(key), [(blocks[j], blocks[j + 2]) for j in range(i + 3, i + 3 + 4 * n, 4)]))
                i += 3 + 4 * n

    def move_hand(arm, oy, tick_in_leg, item_name):
        ang = math.pi * tick_in_leg / 12.0
        F.set_hand(arm, RX + math.sin(ang), RY + oy - math.cos(ang), item_name)

    for w in range(-47, 1):
        step_tick(w)

    bsm = g.package.loaded["scripts.belt_sim"]
    feed_rec = g.storage.f3d.bs.belts[feed.unit_number]
    check(bool(feed_rec and feed_rec[16]), f"recipe_craft[{kind}]: input belt remains ins_driven (belt[16]=true)")
    c0_anchor = int(bsm.counts["anchor_sleep_craft"] or 0)
    c0_polls = sum(int(bsm.counts[k] or 0) for k in ("mach_checks", "mach_wakes", "anchor_checks", "actors"))

    in_idx, out_idx = 0, 0
    in_swing, out_swing, out_block_left = -1, -1, 0
    pending_takes = 0
    pickup_delay = 2 if kind == "plus2" else (6 if kind == "plus6" else 0)
    take_wait = -1
    phase_on_take = []
    cur_craft_start = 0

    max_ticks = 320
    for sim_t in range(1, max_ticks + 1):
        # Advance recipe progress and consume ingredients at craft start / completion.
        cur_p = float(m.crafting_progress) + dp
        if cur_p >= 1.0 - 1e-9:
            out_inv.insert(lua.table_from({"name": prod_name, "count": prod_amt}))
            m.products_finished = int(m.products_finished) + 1
            if in_inv.get_item_count(ing_name) >= ing_amt:
                in_inv.remove(lua.table_from({"name": ing_name, "count": ing_amt}))
                m.crafting_progress = cur_p - 1.0
                m.status = st_r.working
            else:
                m.crafting_progress = 0.0
                m.status = st_r.item_ingredient_shortage
            cur_craft_start = sim_t
            if kind in ("steady", "plus2", "plus6", "blocked"):
                pending_takes += 2
                if pending_takes == 2 and in_idx == len(feed_uids):
                    pending_takes = 0
                take_wait = pickup_delay
        else:
            m.crafting_progress = cur_p

        if furnace:
            rem_f = float(m.burner.remaining_burning_fuel) - float(m.prototype.energy_usage or 1500)
            if rem_f <= 0:
                if m.burner.inventory.get_item_count("wood") > 0:
                    m.burner.inventory.remove(lua.table_from({"name": "wood", "count": 1}))
                    rem_f = 90000
                else:
                    rem_f = 45000
            m.burner.remaining_burning_fuel = max(0, rem_f)
            if in_idx < len(feed_uids) and (sim_t - cur_craft_start == 12) and in_swing < 0 and sim_t > 12:
                pending_takes = 1
                take_wait = 0

        if kind == "space_released" and in_idx < 3 and sim_t - cur_craft_start == 20 and sim_t > 20:
            pending_takes = 1
            take_wait = 0

        # Output arm extraction & belt delivery
        if out_swing < 0 and out_inv.get_item_count(prod_name) > 0 and out_idx < 3:
            out_inv.remove(lua.table_from({"name": prod_name, "count": 1}))
            arm_out.status = st_r.working
            out_swing = 0
        if out_swing >= 0:
            if out_swing < 12:
                move_hand(arm_out, 2.0, out_swing, prod_name)
                out_swing += 1
            elif out_swing == 12:
                if kind == "blocked" and out_block_left == 0 and out_inv.get_item_count(prod_name) == 0:
                    out_block_left = 14
                if out_block_left > 0:
                    move_hand(arm_out, 2.0, 12, prod_name)
                    arm_out.status = st_r.waiting_for_space_in_destination
                    out_block_left -= 1
                    if out_block_left == 0:
                        for prev_i in range(out_idx):
                            F.move_on_belt(exit_belt, 2, out_uids[prev_i], 0.75 - 0.25 * (out_idx - prev_i))
                        F.put_on_belt(exit_belt, 2, prod_name, 0.75, out_uids[out_idx])
                        F.set_hand(arm_out, RX, RY + 3, None)
                        arm_out.status = st_r.waiting_for_source_items
                        out_idx += 1
                        out_swing = -1
                else:
                    for prev_i in range(out_idx):
                        F.move_on_belt(exit_belt, 2, out_uids[prev_i], 0.75 - 0.25 * (out_idx - prev_i))
                    F.put_on_belt(exit_belt, 2, prod_name, 0.75, out_uids[out_idx])
                    F.set_hand(arm_out, RX, RY + 3, None)
                    arm_out.status = st_r.waiting_for_source_items
                    out_idx += 1
                    out_swing = -1

        # Input arm pickup & machine insertion
        if in_swing < 0 and pending_takes > 0 and in_idx < len(feed_uids):
            if take_wait > 0:
                take_wait -= 1
            else:
                F.take_from_belt(feed, 2, feed_uids[in_idx])
                for rem_i, rem_uid in enumerate(feed_uids[in_idx + 1:]):
                    F.move_on_belt(feed, 2, rem_uid, min(0.85, 0.22 * (rem_i + 1)))
                arm_in.status = st_r.working
                in_swing = 0
                phase_on_take.append((in_idx, sim_t))
        if in_swing >= 0:
            if in_swing < 12:
                move_hand(arm_in, -2.0, in_swing, in_item)
                in_swing += 1
            else:
                F.set_hand(arm_in, RX, RY - 1, None)
                if furnace:
                    m.burner.inventory.insert(lua.table_from({"name": "wood", "count": 1}))
                    arm_in.status = st_r.working
                else:
                    in_inv.insert(lua.table_from({"name": ing_name, "count": 1}))
                    # As in the game: a starved machine given its ingredients works again (the fake kept it starved,
                    # and the anchor_034 put-wake then read "starved" and backed off).
                    if m.status == st_r.item_ingredient_shortage and in_inv.get_item_count(ing_name) >= ing_amt:
                        m.status = st_r.working
                    arm_in.status = st_r.waiting_for_space_in_destination if pending_takes <= 1 else st_r.working
                in_idx += 1
                pending_takes = max(0, pending_takes - 1)
                in_swing = -1

        step_tick(sim_t)
        if out_idx >= 3 and in_idx >= len(feed_uids) and int(m.products_finished) >= 3 and out_swing < 0 and in_swing < 0:
            for extra_t in range(1, 14):
                step_tick(sim_t + extra_t)
            break

    c1_anchor = int(bsm.counts["anchor_sleep_craft"] or 0)
    c1_polls = sum(int(bsm.counts[k] or 0) for k in ("mach_checks", "mach_wakes", "anchor_checks", "actors"))
    cycles = int(m.products_finished)
    check(cycles >= 3 and c1_anchor > c0_anchor,
          f"recipe_craft[{kind}]: completed >=3 crafts ({cycles}) and used craft sleep ({c1_anchor - c0_anchor})")
    check(bool(feed_rec and feed_rec[16]), f"recipe_craft[{kind}]: input belt stayed ins_driven")

    in_snaps = [(t, [uid for uid, _ in items]) for t, side, items in snapshots if side == 0 and t > 0]
    out_snaps = [(t, [uid for uid, _ in items]) for t, side, items in snapshots if side == 1 and t > 0]
    check(len(in_snaps) > 0 and sorted(in_snaps[-1][1]) == [],
          f"recipe_craft[{kind}]: all feed items consumed in fallback bs.sl (last={in_snaps[-1] if in_snaps else None})")
    check(len(out_snaps) > 0 and sorted(out_snaps[-1][1]) == sorted(out_uids),
          f"recipe_craft[{kind}]: all output products seen in fallback bs.sl (last={out_snaps[-1] if out_snaps else None})")
    if kind == "space_released":
        # Each mid-craft pickup snapshot must arrive strictly before the next craft completion!
        wrap_ticks = [45 + craft_ticks * i for i in range(1, 4)]
        seen_counts = []
        for idx_t, (u_idx, tk) in enumerate(phase_on_take):
            nxt_wrap = tk + (craft_ticks - ((tk - 45) % craft_ticks or craft_ticks))
            hit = [t for t, ids in in_snaps if tk <= t < nxt_wrap and len(ids) == len(feed_uids) - (u_idx + 1)]
            seen_counts.append(bool(hit))
        check(all(seen_counts) and len(phase_on_take) == 3,
              f"recipe_craft[space_released]: mid-craft feed changes emitted before craft wrap ({phase_on_take}, hits={seen_counts})")
    polls_per_craft = (c1_polls - c0_polls) / max(1, cycles)
    if kind == "steady":
        check(polls_per_craft <= 8.0, f"recipe_craft[steady]: low polls/craft ({polls_per_craft:.2f})")


for rkind in ("steady", "plus2", "plus6", "space_released", "blocked", "fuel"):
    run_recipe_variant(rkind)

# Recipe-backed 2-peer MP determinism check with burner + space_released + BQ
fresh_world()
ST_R2 = g.defines.entity_status
raw_next_r2, raw_pairs_r2 = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
pa_r = g.F_load_peer(str(MOD / "control.lua"))
h0_r = F.handlers
F.handlers = pa_r.handlers
pa_r.on_load()
mp_r0 = F.multiplayer
F.multiplayer = True

R2X, R2Y = 6900.5, 6900.5
r2_asm = spawn("assembling-machine-1", R2X, R2Y, force="player")
r2_asm.set_recipe("iron-gear-wheel")
r2_asm.status = ST_R2.working
r2_feed = spawn("transport-belt", R2X, R2Y - 3, force="player", direction=4)
r2_take = spawn("fast-inserter", R2X, R2Y - 2, force="player")
r2_put = spawn("fast-inserter", R2X, R2Y + 2, force="player")
r2_exit = spawn("transport-belt", R2X, R2Y + 3, force="player", direction=4)
r2_take.pickup_target, r2_take.drop_target = r2_feed, r2_asm
r2_put.pickup_target, r2_put.drop_target = r2_asm, r2_exit
r2_take.status = ST_R2.waiting_for_space_in_destination
r2_put.status = ST_R2.waiting_for_source_items
r2_asm.get_inventory(2).insert(lua.table_from({"name": "iron-plate", "count": 6}))
F.put_on_belt(r2_feed, 2, "iron-plate", 0.25, 69101)
F.put_on_belt(r2_feed, 2, "iron-plate", 0.50, 69102)
for e in (r2_feed, r2_take, r2_asm, r2_put, r2_exit):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

send({**R60_HELLO, "w": 0})
send({"t": "focus", "x": fixed(R2X - 10), "y": fixed(R2Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
pa_r.storage = g.storage
F.take_sent()
pb_r = g.F_load_peer(str(MOD / "control.lua"))
pb_r.storage = g.F_deep_copy(pa_r.storage)
pb_r.on_load()

diff_r2 = None
r2_rec_pair = r2_asm.get_recipe()
r2_rec = r2_rec_pair[0] if isinstance(r2_rec_pair, tuple) else r2_rec_pair
r2_dp = float(r2_asm.crafting_speed) / (float(r2_rec.energy) * 60.0)
for step in range(150):
    now = int(g.game.tick) + 1
    p_nxt = float(r2_asm.crafting_progress) + r2_dp
    if p_nxt >= 1.0 - 1e-9:
        r2_asm.products_finished = int(r2_asm.products_finished) + 1
        r2_asm.crafting_progress = p_nxt - 1.0
    else:
        r2_asm.crafting_progress = p_nxt
    if step == 30:
        F.take_from_belt(r2_feed, 2, 69101)
    if step == 60:
        F.set_hand(r2_put, R2X, R2Y + 2, "iron-gear-wheel")
    elif step == 72:
        F.set_hand(r2_put, R2X, R2Y + 3, None)
        F.put_on_belt(r2_exit, 2, "iron-gear-wheel", 0.75, 69201)
    if now % 100 == 0:
        g.F_two_packet(pa_r, pb_r, json.dumps(R60_HELLO), CLIENT_PORT)
    g.F_two_tick(pa_r, pb_r)
    if step % 15 == 14 or step == 149:
        ta, tb = g.F_flatten(pa_r.storage), g.F_flatten(pb_r.storage)
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            diff_r2 = f"tick {now}: host={sorted(la - lb)[:4]} joiner={sorted(lb - la)[:4]}"
            break
F.take_sent()
check(diff_r2 is None, f"two peers, recipe-backed anchor+BQ+ACTQ: F_flatten(storage) identical ({diff_r2})")

# Regression (live 320 walk crash): sched_world drill leaves client focus square while check() runs (b.actors == nil on world context).
D60_X, D60_Y = 740.0, 200.0
d60_belt = spawn("transport-belt", D60_X, D60_Y + 2, force="player", direction=4)
d60_drill = spawn("electric-mining-drill", D60_X, D60_Y, force="player", drop_target=d60_belt)
for e in (d60_belt, d60_drill):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
send({**R60_HELLO, "w": 0})
send({"t": "focus", "x": fixed(D60_X), "y": fixed(D60_Y), "r": 32})
tick(12)
F.take_sent()
# Move focus far away so client prunes the drill from b.actors while world.src still ticks check()
send({"t": "focus", "x": fixed(D60_X + 500.0), "y": fixed(D60_Y), "r": 32})
for _ in range(30):
    d60_drill.mining_progress = (float(d60_drill.mining_progress) + 0.12) % 1.0
    tick(1)
errs60 = [m for m in F.take_sent() if isinstance(m, str) and "attempt to index" in m]
w_src = getattr(g.storage.f3d, "bsw", None)
check(len(errs60) == 0, f"sched_world drill leaving square causes 0 b.actors nil errors ({errs60})")

g.storage = pa_r.storage
F.handlers = h0_r
g.next, g.pairs = raw_next_r2, raw_pairs_r2
F.on_load()
F.multiplayer = mp_r0
tick(2)
F.take_sent()
