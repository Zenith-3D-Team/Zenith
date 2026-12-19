# Bridge test slice 66_anchor_chest_and_prod.py
# Verifies Team E optimizations in belt_sim_anchor.lua:
#   1. Option defaults (`anchor_chest_model=false`, `anchor_prod_v2=true`) & `/f3d-bs` switches/report.
#   2. `anchor_chest_model`: belt-only ordinary chest transfer ledger + `get_inventory` skip vs `off`.
#   3. Option A (`probe_accessors` -> `has_ext_access` -> 12t audit) for logistic-container, loader, & external inserter,
#      plus dynamic invalidation on nearby build/mine.
#   4. Chest swap guard (constant-count item swap, negative item-key debit, count mismatch) & immediate audit fallback.
#   5. `anchor_prod_v2`: blocked-output backoff under `hp=1` (`ACT.schedule_next`), `full_output` wake order (`ACT.step` /
#      `M.wake_belt`), and mandatory `skip_out` OFF safety bound under `s.client.hp == true` (even with `hand_puts off`).
#   6. Two-peer `F_flatten(storage)` determinism across chest ledger, external accessor, swap audit, and full_output wake.

fresh_world()
X66, Y66 = 7600.5, 7600.5
ST66 = g.defines.entity_status
bs66 = g.package.loaded["scripts.belt_sim"]
opts66 = g.package.loaded["scripts.belt_sim_options"]
anc66 = g.package.loaded["scripts.belt_sim_anchor"]

H66_V2 = {"t": "hello", "v": 1, "sid": "e66-v2", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "ho": 1, "hp": 1}
H66_V1 = {"t": "hello", "v": 1, "sid": "e66-v1", "w": 1, "z": 1, "bl": 1, "bs": 1}


def opt66(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def tick66(n, hello=H66_V2):
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send(hello)
        tick(1)
        F.take_sent()


def cnt66(name):
    return int(bs66.counts[name] or 0)


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})

# ------------------------------------------------------------------------------------------------
# 1. Option defaults, `/f3d-bs` switches, and `/f3d-bs anchor` report
# ------------------------------------------------------------------------------------------------
check(opts66.OPTIONS["anchor_chest_model"] is False and opts66.OPTIONS["anchor_prod_v2"] is True,
      f"defaults: anchor_chest_model={opts66.OPTIONS['anchor_chest_model']}, anchor_prod_v2={opts66.OPTIONS['anchor_prod_v2']}")
opt66("anchor_chest_model on")
check(opts66.O["anchor_chest_model"] is True, "/f3d-bs anchor_chest_model on toggles O.anchor_chest_model=true")
opt66("anchor_chest_model default")
opt66("anchor_prod_v2 off")
check(opts66.O["anchor_prod_v2"] is False, "/f3d-bs anchor_prod_v2 off toggles O.anchor_prod_v2=false")
opt66("anchor_prod_v2 default")
check(opts66.O["anchor_chest_model"] is False and opts66.O["anchor_prod_v2"] is True,
      "/f3d-bs default restores anchor_chest_model=false and anchor_prod_v2=true")

# Sections 2-4 test the legacy opt-in anchor_chest_model ledger: anchor_chest_034 off, the "Zenith (belt v1)" launch
# file's setting. The 0.3.3 ledger (default) is checked in section 7 and slice 72 Case 5.
opt66("anchor_chest_034 off")
# ------------------------------------------------------------------------------------------------
# 2. Belt-only ordinary chest ledger skip (`anchor_chest_model=on` vs `off`)
# ------------------------------------------------------------------------------------------------
opt66("anchor_chest_model on")
send({**H66_V2, "w": 0})
send({"t": "focus", "x": fixed(X66 + 10), "y": fixed(Y66 + 10), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

ch_in_b = spawn("transport-belt", X66, Y66 - 2, force="player", direction=4)
ch_in_i = spawn("fast-inserter", X66, Y66 - 1, force="player")
ch_box = spawn("wooden-chest", X66, Y66, force="player")
ch_out_i = spawn("fast-inserter", X66, Y66 + 1, force="player")
ch_out_b = spawn("transport-belt", X66, Y66 + 2, force="player", direction=4)

ch_in_i.pickup_target, ch_in_i.drop_target = ch_in_b, ch_box
ch_in_i.pickup_position = lua.table_from({"x": X66, "y": Y66 - 2})
ch_in_i.drop_position = lua.table_from({"x": X66, "y": Y66})
ch_out_i.pickup_target, ch_out_i.drop_target = ch_box, ch_out_b
ch_out_i.pickup_position = lua.table_from({"x": X66, "y": Y66})
ch_out_i.drop_position = lua.table_from({"x": X66, "y": Y66 + 2})

ch_inv = ch_box.get_inventory(g.defines.inventory.chest)
ch_inv.insert(lua.table_from({"name": "iron-plate", "count": 10}))
F.put_on_belt(ch_in_b, 1, "iron-plate", 0.3, 66001)
for e in (ch_in_b, ch_in_i, ch_box, ch_out_i, ch_out_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

tick66(12)
cu = int(ch_box.unit_number)
st_init = lua.eval(f"""
function()
  local anc = storage.f3d.bs.anchors[{cu}]
  return anc and {{
    has_ext = anc.has_ext_access,
    exp = anc.chest_exp,
    cnt = anc.chest_cnt,
    ip = anc.chest_items and anc.chest_items["iron-plate/normal"] or -1,
  }} or nil
end
""")()
check(st_init and st_init["has_ext"] is False and int(st_init["exp"]) == 10
      and int(st_init["cnt"]) == 10 and int(st_init["ip"]) == 10,
      f"chest init: belt-only has_ext_access=false, ledger=10: {dict(st_init) if st_init else None}")

# Simulate active belt->chest deposits and chest->belt pickups over 60 ticks with model ON vs OFF.
sk0 = cnt66("anchor_chest_skipped")
au0 = cnt66("anchor_chest_audits")
for step in range(4):
    # Input inserter picks iron-plate (held=1) and drops into chest (held=0, chest +1)
    F.set_hand(ch_in_i, X66, Y66 - 2, "iron-plate", 1)
    tick66(6)
    F.set_hand(ch_in_i, X66, Y66, None)
    ch_inv.insert(lua.table_from({"name": "iron-plate", "count": 1}))
    tick66(6)
    # Output inserter picks iron-plate from chest (held=1, chest -1) and drops onto belt
    F.set_hand(ch_out_i, X66, Y66, "iron-plate", 1)
    ch_inv.remove(lua.table_from({"name": "iron-plate", "count": 1}))
    tick66(6)
    F.set_hand(ch_out_i, X66, Y66 + 2, None)
    tick66(6)

sk_on = cnt66("anchor_chest_skipped") - sk0
au_on = cnt66("anchor_chest_audits") - au0
live_cnt_on = int(ch_inv.get_item_count())
st_after = lua.eval(f"function() local a = storage.f3d.bs.anchors[{cu}]; return {{exp=a.chest_exp, cnt=a.chest_cnt, ip=a.chest_items and a.chest_items['iron-plate/normal'] or -1}} end")()
check(sk_on >= 6 and au_on == 0 and int(st_after["exp"]) == live_cnt_on and int(st_after["cnt"]) == live_cnt_on
      and int(st_after["ip"]) == live_cnt_on,
      f"chest ledger ON: skipped={sk_on}, audits={au_on}, ledger={dict(st_after)} == live={live_cnt_on}")

# Compare with anchor_chest_model OFF: must not skip and must clear ledger state cleanly.
opt66("anchor_chest_model off")
sk0_off = cnt66("anchor_chest_skipped")
chk0_off = cnt66("anchor_chest_checks")
tick66(30)
sk_off = cnt66("anchor_chest_skipped") - sk0_off
chk_off = cnt66("anchor_chest_checks") - chk0_off
cleared_off = lua.eval(f"function() local a = storage.f3d.bs.anchors[{cu}]; return a.chest_exp == nil and a.has_ext_access == nil end")()
check(chk_off >= 3 and sk_off == 0 and bool(cleared_off),
      f"chest ledger OFF: checks={chk_off}, skipped={sk_off}, state_cleared={cleared_off}")
opt66("anchor_chest_model default")
tick66(6)

rep66 = str(opts66.option_command("anchor", bs66)[1])
check("chest_model=false" in rep66 and "prod_v2=true" in rep66 and "chest_skip=" in rep66,
      f"/f3d-bs anchor reports new switches & chest counters: {rep66}")
opt66("anchor_chest_model on")

# ------------------------------------------------------------------------------------------------
# 3. Option A: external accessor detection (`logistic-container`, `loader-1x1`, unanchored inserter)
# ------------------------------------------------------------------------------------------------
# 3a. Logistic requester-chest -> has_ext_access=true + 12t audits detect silent insert into empty chest.
lbox = spawn("requester-chest", X66 + 6, Y66, force="player")
lb_out = spawn("transport-belt", X66 + 6, Y66 + 2, force="player", direction=4)
li_out = spawn("fast-inserter", X66 + 6, Y66 + 1, force="player")
li_out.pickup_target, li_out.drop_target = lbox, lb_out
li_out.status = ST66.waiting_for_source_items
for e in (lbox, lb_out, li_out):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick66(18)
lcu = int(lbox.unit_number)
lext = lua.eval(f"storage.f3d.bs.anchors[{lcu}].has_ext_access == true")
# Insert into requester chest silently without any event -> 12t audit must catch it within 16 ticks.
lbox.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 4}))
tick66(16)
lcnt_seen = int(lua.eval(f"storage.f3d.bs.anchors[{lcu}].chest_cnt or 0"))
check(bool(lext) and lcnt_seen == 4,
      f"logistic chest Option A: has_ext_access={lext}, 12t audit caught insert ({lcnt_seen}==4)")

# 3b. Belt-only wooden chest gets a nearby loader -> on_world_mutated re-probes -> has_ext_access=true -> 12t audit!
ldr = spawn("loader", X66 + 1, Y66, force="player", direction=4, type="output")
ldr.loader_container = ch_box
F["raise"]("script_raised_built", lua.table_from({"entity": ldr}))
tick66(6)
ext_ldr = lua.eval(f"storage.f3d.bs.anchors[{cu}].has_ext_access == true")
# Silent external insert via loader (without event) must be caught within 16 ticks by 12t audit!
ch_inv.insert(lua.table_from({"name": "iron-plate", "count": 5}))
tick66(16)
cnt_after_ldr = int(lua.eval(f"storage.f3d.bs.anchors[{cu}].chest_cnt or 0"))
check(bool(ext_ldr) and cnt_after_ldr == int(ch_inv.get_item_count()),
      f"loader Option A: has_ext_access={ext_ldr}, 12t audit synced cnt={cnt_after_ldr}")

# Mine loader -> re-probes -> has_ext_access returns to false!
F["raise"]("script_raised_destroy", lua.table_from({"entity": ldr}))
ldr.destroy()
tick66(6)
ext_after_mine = lua.eval(f"storage.f3d.bs.anchors[{cu}].has_ext_access == false")
check(bool(ext_after_mine), f"loader mined: re-probe restores has_ext_access=false ({ext_after_mine})")

# Also test unanchored chest-to-chest inserter next to belt-only chest.
ch_aux = spawn("wooden-chest", X66 - 2, Y66, force="player")
ins_c2c = spawn("inserter", X66 - 1, Y66, force="player", direction=4)
ins_c2c.pickup_target, ins_c2c.drop_target = ch_aux, ch_box
F["raise"]("script_raised_built", lua.table_from({"entity": ch_aux}))
F["raise"]("script_raised_built", lua.table_from({"entity": ins_c2c}))
tick66(6)
ext_c2c = lua.eval(f"storage.f3d.bs.anchors[{cu}].has_ext_access == true")
F["raise"]("script_raised_destroy", lua.table_from({"entity": ins_c2c}))
ins_c2c.destroy()
F["raise"]("script_raised_destroy", lua.table_from({"entity": ch_aux}))
ch_aux.destroy()
tick66(6)
ext_c2c_cleared = lua.eval(f"storage.f3d.bs.anchors[{cu}].has_ext_access == false")
check(bool(ext_c2c) and bool(ext_c2c_cleared),
      f"unanchored c2c inserter Option A: detected={ext_c2c}, cleared_on_mine={ext_c2c_cleared}")

# ------------------------------------------------------------------------------------------------
# 4. Chest swap guard (constant-count swap + negative item debit + count mismatch)
# ------------------------------------------------------------------------------------------------
# Constant-count swap: remove 1 iron-plate and insert 1 copper-plate (total count stays identical!).
ch_inv.remove(lua.table_from({"name": "iron-plate", "count": 1}))
ch_inv.insert(lua.table_from({"name": "copper-plate", "count": 1}))
sw0 = cnt66("anchor_chest_swaps")
mm0 = cnt66("anchor_chest_mismatches")
# Advance past the safety audit boundary (set chest_audit_t to now+2 so test doesn't wait 180t, and verify audit catches it!).
lua.execute(f"storage.f3d.bs.anchors[{cu}].chest_audit_t = game.tick + 2; storage.f3d.bs.anchors[{cu}].due = game.tick + 2")
tick66(4)
sw1 = cnt66("anchor_chest_swaps")
mm1 = cnt66("anchor_chest_mismatches")
sw_state = lua.eval(f"""
function()
  local a = storage.f3d.bs.anchors[{cu}]
  return {{
    swap = a.chest_swap == true,
    exp = a.chest_exp,
    ip = a.chest_items and a.chest_items["iron-plate/normal"] or -1,
    cp = a.chest_items and a.chest_items["copper-plate/normal"] or -1,
  }}
end
""")()
check(sw1 > sw0 and mm1 > mm0 and bool(sw_state["swap"])
      and int(sw_state["exp"]) == int(ch_inv.get_item_count()) and int(sw_state["cp"]) == 1,
      f"swap guard: constant-count swap detected (swaps {sw0}->{sw1}, mm {mm0}->{mm1}, state={dict(sw_state)})")

# Negative item debit in CHEST.on_take: output inserter suddenly picks up steel-plate (not in ledger!).
ch_inv.insert(lua.table_from({"name": "steel-plate", "count": 1}))
sw2 = cnt66("anchor_chest_swaps")
F.set_hand(ch_out_i, X66, Y66, "steel-plate", 1)
ch_inv.remove(lua.table_from({"name": "steel-plate", "count": 1}))
tick66(8)
F.set_hand(ch_out_i, X66, Y66 + 2, None)
tick66(8)
sw3 = cnt66("anchor_chest_swaps")
check(sw3 > sw2, f"swap guard: out-of-ledger item pickup triggers immediate swap fallback ({sw2}->{sw3})")
opt66("anchor_chest_034 default")

# ------------------------------------------------------------------------------------------------
# 5. `anchor_prod_v2`: blocked-output backoff under hp=1, full_output wake order, skip_out safety bound
# ------------------------------------------------------------------------------------------------
send(H66_V2)
tick66(4)
MX66, MY66 = X66 + 20, Y66 + 20
asm_b_in = spawn("transport-belt", MX66, MY66 - 3, force="player", direction=4)
asm_i_in = spawn("fast-inserter", MX66, MY66 - 2, force="player")
asm66 = spawn("assembling-machine-1", MX66, MY66, force="player")
asm66.set_recipe("iron-gear-wheel")
asm_i_out = spawn("fast-inserter", MX66, MY66 + 2, force="player")
asm_b_out = spawn("transport-belt", MX66, MY66 + 3, force="player", direction=4)

asm_i_in.pickup_target, asm_i_in.drop_target = asm_b_in, asm66
asm_i_in.pickup_position = lua.table_from({"x": MX66, "y": MY66 - 3})
asm_i_in.drop_position = lua.table_from({"x": MX66, "y": MY66 - 0.8})
asm_i_out.pickup_target, asm_i_out.drop_target = asm66, asm_b_out
asm_i_out.pickup_position = lua.table_from({"x": MX66, "y": MY66 + 0.8})
asm_i_out.drop_position = lua.table_from({"x": MX66, "y": MY66 + 3})
asm66.status = ST66.working
asm_i_in.status = ST66.waiting_for_source_items
asm_i_out.status = ST66.waiting_for_source_items
F.put_on_belt(asm_b_out, 1, "iron-gear-wheel", 0.5, 66101)
for e in (asm_b_in, asm_i_in, asm66, asm_i_out, asm_b_out):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick66(12)

au66 = int(asm66.unit_number)
ou_out = int(asm_i_out.unit_number)
bo_u = int(asm_b_out.unit_number)

def measure_blocked_polls(prod_v2_on, ins_driven_on):
    opt66("anchor_prod_v2 " + ("on" if prod_v2_on else "off"))
    opt66("ins_driven " + ("on" if ins_driven_on else "off"))
    asm66.status = ST66.working
    asm_i_out.status = ST66.working
    F.set_hand(asm_i_out, MX66, MY66 + 0.8, "iron-gear-wheel", 1)
    tick66(2)
    asm66.status = ST66.full_output
    asm_i_out.status = ST66.waiting_for_space_in_destination
    # Let hand finish REFORECASTS=3 and get marked blocked (hs[5]=true), then measure ramp-up (120t) + steady (120t).
    tick66(60)
    polls = 0
    for _ in range(120):
        tick66(1)
        if int(lua.eval(f"storage.f3d.bs.actors[{ou_out}][8] or 0")) == int(g.game.tick):
            polls += 1
    steady = 0
    for _ in range(120):
        tick66(1)
        if int(lua.eval(f"storage.f3d.bs.actors[{ou_out}][8] or 0")) == int(g.game.tick):
            steady += 1
    reg_belt = lua.eval(f"function() local d = storage.f3d.bs.act_due and storage.f3d.bs.act_due[{ou_out}]; return d and d.belt_u or false end")()
    F.set_hand(asm_i_out, MX66, MY66 + 3, None)
    asm66.status = ST66.working
    asm_i_out.status = ST66.working
    tick66(12)
    return polls, steady, reg_belt

polls_v2_off, steady_v2_off, _ = measure_blocked_polls(False, False)
polls_v2_on, steady_v2_on, reg_belt_on = measure_blocked_polls(True, False)
polls_ins_off, steady_ins_off, _ = measure_blocked_polls(False, True)
polls_ins_on, steady_ins_on, reg_belt_ins = measure_blocked_polls(True, True)
opt66("anchor_prod_v2 default")
opt66("ins_driven default")
check(polls_v2_off >= 15 and polls_v2_on <= 8 and steady_v2_off >= 18 and steady_v2_on <= 5 and reg_belt_on == bo_u
      and polls_ins_off >= 15 and polls_ins_on <= 8 and steady_ins_off >= 18 and steady_ins_on <= 6 and reg_belt_ins == bo_u,
      f"anchor_prod_v2 blocked-output backoff: watched off={polls_v2_off}/{steady_v2_off} on={polls_v2_on}/{steady_v2_on} (belt={reg_belt_on}=={bo_u}), "
      f"ins_driven off={polls_ins_off}/{steady_ins_off} on={polls_ins_on}/{steady_ins_on} (belt={reg_belt_ins}=={bo_u})")

# Verify wake_belt clears full_output & wakes both machine anchor and blocked output actor cleanly.
asm66.status = ST66.full_output
asm_i_out.status = ST66.waiting_for_space_in_destination
F.set_hand(asm_i_out, MX66, MY66 + 0.8, "iron-gear-wheel", 1)
send({"t": "bre", "l": [bo_u * 8 + 1]})
tick66(16)
w0 = cnt66("anchor_wakes")
F.take_from_belt(asm_b_out, 1, 66101)
send({"t": "bre", "l": [bo_u * 8 + 1]})
tick66(6)
w1 = cnt66("anchor_wakes")
F.set_hand(asm_i_out, MX66, MY66 + 3, None)
asm66.status = ST66.working
asm_i_out.status = ST66.working
tick66(8)
out_blk_clr = lua.eval(f"storage.f3d.bs.anchors[{au66}].out_blocked == nil")
check(w1 > w0 and bool(out_blk_clr),
      f"full_output wake_belt: wakes={w0}->{w1}, out_blocked cleared={out_blk_clr}")

# Verify ACT.step `out_pending` wake order under `anchor_prod_v2` (when hp=0 / out_pending set).
lua.execute(f"""
local b = storage.f3d.bs
local anc = b.anchors[{au66}]
local a = b.actors[{ou_out}]
anc.st = "full_output"
anc.out_blocked = true
anc.due = game.tick + 120
a.out_pending = game.tick - 5
a[5] = 0
package.loaded["scripts.belt_sim_anchor"].step_actor(b, {ou_out}, nil, 6)
""")
op_state = lua.eval(f"""
function()
  local b = storage.f3d.bs
  local anc = b.anchors[{au66}]
  return {{
    out_blocked = anc.out_blocked,
    due_dt = anc.due and (anc.due - game.tick) or -1,
  }}
end
""")()
check(op_state["out_blocked"] is None and int(op_state["due_dt"]) == 1,
      f"ACT.step out_pending full_output wake: {dict(op_state)}")
asm66.status = ST66.working
tick66(6)

# Verify `skip_out` stays OFF under `hp=1` EVEN WHEN `hand_puts` is toggled `off`!
opt66("hand_puts off")
lua.execute(f"""
local b = storage.f3d.bs
local anc = b.anchors[{au66}]
anc.has_cb = false
anc.uncertain = nil
anc.st = "working"
anc.cp = 0.99
anc.pf = 0
local pa = b.actors[{ou_out}]
pa[5] = 0
pa.hs = nil
pa.hp = nil
pa.ret_t = nil
pa.out_pending = nil
""")
asm66.crafting_progress = 0.01
asm66.products_finished = int(asm66.products_finished) + 1
tick66(8)
skip_under_hp1 = lua.eval(f"storage.f3d.bs.actors[{ou_out}].out_pending ~= nil")
check(not bool(skip_under_hp1), f"skip_out safety bound: remains OFF when s.client.hp=true even with hand_puts=off (armed={skip_under_hp1})")
opt66("hand_puts default")

# Contrast: with `hp=0` client (H66_V1), `skip_out` CAN arm cleanly!
send({"t": "bye"})
tick66(2, hello=None)
send({**H66_V1, "w": 0})
send({"t": "focus", "x": fixed(MX66), "y": fixed(MY66), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick66(10, hello=H66_V1)
lua.execute(f"""
local b = storage.f3d.bs
local anc = b.anchors[{au66}]
anc.has_cb = false
anc.uncertain = nil
anc.st = "working"
anc.cp = 0.99
anc.pf = {int(asm66.products_finished)}
local nt = game.tick + 1
anc.due = nt
b.anchor_q[nt] = b.anchor_q[nt] or {{}}
b.anchor_q[nt][#b.anchor_q[nt] + 1] = {au66}
b.anchor_qt = math.min(b.anchor_qt or nt, nt)
local pa = b.actors[{ou_out}]
pa[5] = 0
pa.hs = nil
pa.hp = nil
pa.ret_t = nil
pa.out_pending = nil
""")
asm66.crafting_progress = 0.01
asm66.products_finished = int(asm66.products_finished) + 1
tick66(1, hello=H66_V1)
skip_under_hp0 = lua.eval(f"storage.f3d.bs.actors[{ou_out}].out_pending ~= nil")
check(bool(skip_under_hp0), f"skip_out contrast: arms when s.client.hp is nil/false ({skip_under_hp0})")

# ------------------------------------------------------------------------------------------------
# 6. Two-peer `F_flatten(storage)` determinism
# ------------------------------------------------------------------------------------------------
fresh_world()
ST66 = g.defines.entity_status
raw_next66, raw_pairs66 = g.next, g.pairs
src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
pa66 = g.F_load_peer(str(MOD / "control.lua"))
h0_66 = F.handlers
F.handlers = pa66.handlers
pa66.on_load()
mp_w66 = F.multiplayer
F.multiplayer = True

DX66, DY66 = 7700.5, 7700.5
db_in = spawn("transport-belt", DX66, DY66 - 2, force="player", direction=4)
di_in = spawn("fast-inserter", DX66, DY66 - 1, force="player")
d_ch = spawn("wooden-chest", DX66, DY66, force="player")
di_out = spawn("fast-inserter", DX66, DY66 + 1, force="player")
db_out = spawn("transport-belt", DX66, DY66 + 2, force="player", direction=4)
di_in.pickup_target, di_in.drop_target = db_in, d_ch
di_out.pickup_target, di_out.drop_target = d_ch, db_out
d_ch.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 5}))

da_in_b = spawn("transport-belt", DX66 + 6, DY66 - 3, force="player", direction=4)
da_in = spawn("fast-inserter", DX66 + 6, DY66 - 2, force="player")
da_m = spawn("assembling-machine-1", DX66 + 6, DY66, force="player")
da_m.set_recipe("iron-gear-wheel")
da_m.status = ST66.working
da_out = spawn("fast-inserter", DX66 + 6, DY66 + 2, force="player")
da_out_b = spawn("transport-belt", DX66 + 6, DY66 + 3, force="player", direction=4)
da_in.pickup_target, da_in.drop_target = da_in_b, da_m
da_out.pickup_target, da_out.drop_target = da_m, da_out_b

for e in (db_in, di_in, d_ch, di_out, db_out, da_in_b, da_in, da_m, da_out, da_out_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

send({**H66_V2, "w": 0})
send({"t": "focus", "x": fixed(DX66 + 3), "y": fixed(DY66), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
pa66.storage = g.storage
F.take_sent()
pb66 = g.F_load_peer(str(MOD / "control.lua"))
pb66.storage = g.F_deep_copy(pa66.storage)
pb66.on_load()
peers66 = [pa66, pb66]

diff66 = None
d_ldr = None
for step in range(90):
    now66 = int(g.game.tick) + 1
    if step == 10:
        F.set_hand(di_in, DX66, DY66 - 2, "iron-plate", 1)
    elif step == 16:
        F.set_hand(di_in, DX66, DY66, None)
        d_ch.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 1}))
    elif step == 25:
        d_ldr = spawn("loader", DX66 + 1, DY66, force="player", direction=4, type="output")
        d_ldr.loader_container = d_ch
        for pr in peers66:
            g.storage = pr.storage
            F.handlers = pr.handlers
            F["raise"]("script_raised_built", lua.table_from({"entity": d_ldr}))
            pr.storage = g.storage
        g.storage = pa66.storage
        F.handlers = pa66.handlers
    elif step == 45 and d_ldr is not None:
        for pr in peers66:
            g.storage = pr.storage
            F.handlers = pr.handlers
            F["raise"]("script_raised_destroy", lua.table_from({"entity": d_ldr}))
            pr.storage = g.storage
        g.storage = pa66.storage
        F.handlers = pa66.handlers
        d_ldr.destroy()
        d_ldr = None
    elif step == 50:
        da_m.status = ST66.full_output
        F.set_hand(da_out, DX66 + 6, DY66 + 0.8, "iron-gear-wheel", 1)
    elif step == 75:
        da_m.status = ST66.working
        F.set_hand(da_out, DX66 + 6, DY66 + 3, None)
    if now66 % 100 == 0:
        g.F_two_packet(pa66, pb66, g.helpers.table_to_json(lua.table_from(H66_V2)), CLIENT_PORT)
    g.F_two_tick(pa66, pb66)
    if step % 10 == 9 or step == 89:
        g.next, g.pairs = raw_next66, raw_pairs66
        fa = g.F_flatten(pa66.storage)
        fb = g.F_flatten(pb66.storage)
        if fa != fb:
            la, lb = set(fa.split("\n")), set(fb.split("\n"))
            diff66 = f"tick {now66}: host={sorted(la - lb)[:4]} joiner={sorted(lb - la)[:4]}"
            break

F.take_sent()
F.handlers = h0_66
g.storage = pa66.storage
g.next, g.pairs = raw_next66, raw_pairs66
F.on_load()
F.multiplayer = mp_w66
opt66("anchor_chest_model default")
check(diff66 is None, f"two-peer determinism (anchor_chest_model + anchor_prod_v2): {diff66}")

# ------------------------------------------------------------------------------------------------
# 7. On-path (`anchor_chest_034`, 0.3.3 default): closed belt-only chest ledger, swap found by its audit -> live reads.
# ------------------------------------------------------------------------------------------------
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({**H66_V2, "w": 0})
send({"t": "focus", "x": fixed(X66 + 10), "y": fixed(Y66 + 10), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
c7_in_b = spawn("transport-belt", X66, Y66 - 2, force="player", direction=4)
c7_in_i = spawn("fast-inserter", X66, Y66 - 1, force="player")
c7_box = spawn("wooden-chest", X66, Y66, force="player")
c7_out_i = spawn("fast-inserter", X66, Y66 + 1, force="player")
c7_out_b = spawn("transport-belt", X66, Y66 + 2, force="player", direction=4)
c7_in_i.pickup_target, c7_in_i.drop_target = c7_in_b, c7_box
c7_out_i.pickup_target, c7_out_i.drop_target = c7_box, c7_out_b
c7_inv = c7_box.get_inventory(g.defines.inventory.chest)
c7_inv.insert(lua.table_from({"name": "iron-plate", "count": 10}))
for e in (c7_in_b, c7_in_i, c7_box, c7_out_i, c7_out_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
bs66 = g.package.loaded["scripts.belt_sim"]
c7u = int(c7_box.unit_number)
c7_st = lua.eval(f"function(k) local a = storage.f3d.bs.anchors[{c7u}]; return a and {{closed=a.chest_closed == true, ext=a.has_ext_access == true, exp=a.chest_exp or -1, cnt=a.chest_cnt or -1}} end")
c7_sk0 = cnt66("anchor_chest_skipped")
tick66(400)
s7a = c7_st()
check(bool(s7a["closed"]) and not bool(s7a["ext"]) and int(s7a["exp"]) == 10 and cnt66("anchor_chest_skipped") > c7_sk0,
      f"anchor_chest_034: closed belt-only chest keeps a ledger and skips inventory reads ({dict(s7a)})")
c7_inv.remove(lua.table_from({"name": "iron-plate", "count": 1}))
c7_inv.insert(lua.table_from({"name": "copper-plate", "count": 1}))
c7_sw0 = cnt66("anchor_chest_swaps")
for _ in range(400):
    tick66(1)
    if cnt66("anchor_chest_swaps") > c7_sw0:
        break
tick66(2)
s7b = c7_st()
check(cnt66("anchor_chest_swaps") > c7_sw0 and not bool(s7b["closed"]) and bool(s7b["ext"]) and int(s7b["exp"]) == -1
      and int(s7b["cnt"]) == int(c7_inv.get_item_count()),
      f"anchor_chest_034: constant-count swap found by the audit falls back to live reads ({dict(s7b)})")
