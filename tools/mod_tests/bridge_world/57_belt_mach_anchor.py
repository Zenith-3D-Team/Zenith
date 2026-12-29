# Bridge test slice 57_belt_mach_anchor.py
# Bridge-only machine anchor (`/f3d-bs mach_anchor`, belt_sim_anchor.lua; Wave 1C Phase 4) + Wave 1A bridge cuts:
#   - Option defaults (`mach_anchor=true, anchor_cap=256, anchor_no_win=true, anchor_put_ir=false, ins_eager=false,
#     edge_next_dirty=true`) and `/f3d-bs anchor` command summary.
#   - Groups assembling-machine and furnace inserters (`a[15] == 1`) by machine `ou` in `storage.f3d.bs.anchors[ou]`,
#     skips per-tick `actor_check` polls (`anchor_polls_skipped > 0`), and calls `H.acted` when hands swing.
#   - Sleeps & wakes cleanly for:
#       * stopped statuses (`no_power`, `no_recipe`, `disabled_by_control_behavior`, `disabled_by_script`,
#         `marked_for_deconstruction`)
#       * `full_output` (sleeps with backoff, wakes via `wake_belt` when output belt drains)
#       * `starved` (`item_ingredient_shortage` / `no_ingredients`, wakes via `wake_belt` when input belt gets items)
#       * mid-craft (`working` steady rate -> sleeps until craft wrap; checks attached inserters on wrap / output / swing /
#         state transition; fewer machine reads than unanchored actor polls).
#   - `anchor_no_win` skips `b.iwin` only for Belt v2 (`sp=1, ef=1`) while keeping `b.iwin` for Belt v1 (`bs=1` only).
#   - `anchor_put_ir` widens `put_told` radius to `live_radius` (`f.ir or 64`).
#   - Machine mined / destroyed cleanup (`anchors`, `anchor_list`, `anchor_belt`, `anchor_actor`).
#   - `mach_anchor off` restores `actor_check` / `sched_mach`.
#   - Two-peer `F_flatten(storage)` determinism across running, sleeping, belt wakes, mined machine, and toggle.

AX, AY = 6200.5, 6200.5
MA_HELLO_V1 = {"t": "hello", "v": 1, "sid": "ma-v1", "w": 1, "z": 1, "bl": 1, "bs": 1}
MA_HELLO_V2 = {"t": "hello", "v": 1, "sid": "ma-v2", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1}
MA_COUNTS = ("anchor_checks", "anchor_sleeps", "anchor_sleep_craft", "anchor_sleep_full",
             "anchor_sleep_starved", "anchor_sleep_stopped", "anchor_wakes", "anchor_polls_skipped", "acted")


def ma_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def ma_c(bsm):
    return {k: int(bsm.counts[k] or 0) for k in MA_COUNTS}


def ma_tick(n, hello=MA_HELLO_V2):
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send(hello)
        tick(1)
        F.take_sent()


fresh_world()
ma_opts = g.package.loaded["scripts.belt_sim_options"]
ma_bs = g.package.loaded["scripts.belt_sim"]
ma_anchor_mod = g.package.loaded["scripts.belt_sim_anchor"]
MA_ST = g.defines.entity_status
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})

# 1. Option defaults & `/f3d-bs anchor` command.
check(ma_opts.OPTIONS["mach_anchor"] is True
      and int(ma_opts.OPTIONS["anchor_cap"]) == 256
      and ma_opts.OPTIONS["anchor_no_win"] is True
      and ma_opts.OPTIONS["anchor_put_ir"] is False
      and ma_opts.OPTIONS["ins_eager"] is False
      and ma_opts.OPTIONS["anchor_swing_sleep"] is True
      and ma_opts.OPTIONS["anchor_pnet"] is True
      and ma_opts.OPTIONS["edge_next_dirty"] is True,
      "mach_anchor defaults: mach_anchor=true, anchor_cap=256, anchor_no_win=true, anchor_put_ir=false, ins_eager=false, anchor_swing_sleep=true, anchor_pnet=true, edge_next_dirty=true")
ma_opt("mach_anchor on")
ma_opt("anchor_no_win on")
ma_opt("anchor_put_ir on")
ma_opt("ins_eager off")

# Build an assembling-machine-1 with 1 input + 1 output inserter AND a stone-furnace with 1 input + 1 output inserter.
asm_in_b = spawn("transport-belt", AX, AY - 3, force="player", direction=4)
asm_ins_in = spawn("fast-inserter", AX, AY - 2, force="player")
asm = spawn("assembling-machine-1", AX, AY, force="player")
asm_ins_out = spawn("fast-inserter", AX, AY + 2, force="player")
asm_out_b = spawn("transport-belt", AX, AY + 3, force="player", direction=4)
asm_ins_in.pickup_target, asm_ins_in.drop_target = asm_in_b, asm
asm_ins_in.pickup_position = lua.table_from({"x": AX, "y": AY - 3})
asm_ins_in.drop_position = lua.table_from({"x": AX, "y": AY - 0.8})
asm_ins_out.pickup_target, asm_ins_out.drop_target = asm, asm_out_b
asm_ins_out.pickup_position = lua.table_from({"x": AX, "y": AY + 0.8})
asm_ins_out.drop_position = lua.table_from({"x": AX, "y": AY + 3})
asm.status = MA_ST.working
asm_ins_in.status = MA_ST.working
asm_ins_out.status = MA_ST.waiting_for_source_items

furn_in_b = spawn("transport-belt", AX + 8, AY - 3, force="player", direction=4)
furn_ins_in = spawn("fast-inserter", AX + 8, AY - 2, force="player")
furn = spawn("stone-furnace", AX + 8, AY, force="player")
furn_ins_out = spawn("fast-inserter", AX + 8, AY + 2, force="player")
furn_out_b = spawn("transport-belt", AX + 8, AY + 3, force="player", direction=4)
furn_ins_in.pickup_target, furn_ins_in.drop_target = furn_in_b, furn
furn_ins_in.pickup_position = lua.table_from({"x": AX + 8, "y": AY - 3})
furn_ins_in.drop_position = lua.table_from({"x": AX + 8, "y": AY - 0.8})
furn_ins_out.pickup_target, furn_ins_out.drop_target = furn, furn_out_b
furn_ins_out.pickup_position = lua.table_from({"x": AX + 8, "y": AY + 0.8})
furn_ins_out.drop_position = lua.table_from({"x": AX + 8, "y": AY + 3})
furn.status = MA_ST.working
furn_ins_in.status = MA_ST.working
furn_ins_out.status = MA_ST.waiting_for_source_items

F.put_on_belt(asm_in_b, 1, "iron-plate", 0.3, 57001)
F.put_on_belt(asm_out_b, 1, "iron-plate", 0.5, 57002)
F.put_on_belt(furn_in_b, 1, "iron-ore", 0.3, 57003)
for ent in (asm_in_b, asm_ins_in, asm, asm_ins_out, asm_out_b,
            furn_in_b, furn_ins_in, furn, furn_ins_out, furn_out_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

send({**MA_HELLO_V2, "w": 0})
send({"t": "focus", "x": fixed(AX + 4), "y": fixed(AY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
ma_tick(24)

# 2. Anchor creation grouping in_u/out_u for assembling-machine and furnace + skipped actor_check polls.
anc_probe = lua.eval("""
function(au, fu, ai_in, ai_out, fi_in, fi_out)
  local b = storage.f3d.bs
  local a1, a2 = b.anchors and b.anchors[au], b.anchors and b.anchors[fu]
  return {
    has_a1 = a1 ~= nil,
    has_a2 = a2 ~= nil,
    a1_in = a1 and #a1.in_u or 0,
    a1_out = a1 and #a1.out_u or 0,
    a2_in = a2 and #a2.in_u or 0,
    a2_out = a2 and #a2.out_u or 0,
    actor_a1_in = b.anchor_actor and b.anchor_actor[ai_in] == au,
    actor_a1_out = b.anchor_actor and b.anchor_actor[ai_out] == au,
    actor_a2_in = b.anchor_actor and b.anchor_actor[fi_in] == fu,
    actor_a2_out = b.anchor_actor and b.anchor_actor[fi_out] == fu,
  }
end
""")
ap = anc_probe(int(asm.unit_number), int(furn.unit_number),
               int(asm_ins_in.unit_number), int(asm_ins_out.unit_number),
               int(furn_ins_in.unit_number), int(furn_ins_out.unit_number))
check(ap["has_a1"] and ap["has_a2"] and ap["a1_in"] == 1 and ap["a1_out"] == 1
      and ap["a2_in"] == 1 and ap["a2_out"] == 1
      and ap["actor_a1_in"] and ap["actor_a1_out"] and ap["actor_a2_in"] and ap["actor_a2_out"],
      f"mach_anchor: assembling-machine and furnace grouped into anchors ({dict(ap)})")

c0 = ma_c(ma_bs)
ma_tick(120)
c1 = ma_c(ma_bs)
check(c1["anchor_polls_skipped"] - c0["anchor_polls_skipped"] >= 40,
      f"mach_anchor: actor_check skipped for anchored inserters ({c1['anchor_polls_skipped'] - c0['anchor_polls_skipped']} skipped)")
ma_cov = lua.eval("""
function(au, u)
  local b = storage.f3d.bs
  local am = package.loaded["scripts.belt_sim_anchor"]
  return { cov = am.covered(b, u), has = am.has(b, u), b_anc = b.anchors and b.anchors[au] ~= nil }
end
""")(int(asm.unit_number), int(asm_ins_out.unit_number))
check(bool(ma_cov["has"]) and bool(ma_cov["b_anc"]), f"mach_anchor: anchor tracks actor ({dict(ma_cov)})")
ma_opt("anchor")
rep = str(ma_opts.option_command("anchor", ma_bs)[1])
check("mach_anchor=true" in rep and "anchors=2" in rep and "actors=4" in rep,
      f"/f3d-bs anchor prints summary: {rep}")

# 3. Mid-craft sleep + H.acted on craft wrap + swing.
# With ins_driven=on and unwatched input belt br[16], working machine enters craft sleep while
# input arm is tracked independently via ACTQ; with ins_driven=off it also sleeps until wrap.
asm_rate = 1 / 90
c0_sleep = ma_c(ma_bs)
for _ in range(18):
    asm.crafting_progress = float(asm.crafting_progress) + asm_rate
    ma_tick(1)
c1_sleep = ma_c(ma_bs)
check(c1_sleep["anchor_sleep_craft"] - c0_sleep["anchor_sleep_craft"] >= 1,
      f"mach_anchor: mid-craft working machine enters craft sleep with ins_driven=on ({c1_sleep['anchor_sleep_craft'] - c0_sleep['anchor_sleep_craft']})")
# Input inserter swing while machine anchor is craft-sleeping must still trigger H.acted without waking anchor.
c0_in = ma_c(ma_bs)
F.take_from_belt(asm_in_b, 1, 57001)
F.set_hand(asm_ins_in, AX, AY - 2.0, "iron-plate")
ma_tick(12)
F.set_hand(asm_ins_in, AX, AY - 1.0, None)
ma_tick(12)
c1_in = ma_c(ma_bs)
check(c1_in["acted"] - c0_in["acted"] >= 2,
      f"mach_anchor: ACTQ tracks input inserter swing during anchor craft sleep ({c1_in['acted'] - c0_in['acted']})")
# Wrap the active craft, then test ins_driven=off craft sleep cleanly on a fresh craft cycle.
asm.crafting_progress = 0.05
asm.products_finished = int(asm.products_finished) + 1
ma_tick(18)
ma_opt("ins_driven off")
c0 = ma_c(ma_bs)
for s in range(60):
    asm.crafting_progress = float(asm.crafting_progress) + asm_rate
    ma_tick(1)
c1 = ma_c(ma_bs)
check(c1["anchor_sleep_craft"] - c0["anchor_sleep_craft"] >= 1,
      f"mach_anchor: mid-craft working machine enters craft sleep ({c1['anchor_sleep_craft'] - c0['anchor_sleep_craft']})")
ma_opt("ins_driven default")

# Wrap craft -> output inventory gets item -> output inserter picks & puts onto belt -> H.acted called!
c0 = ma_c(ma_bs)
asm.crafting_progress = 0.05
asm.products_finished = int(asm.products_finished) + 1
asm.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": 1}))
# Give anchor enough ticks to wake at predicted craft wrap / safety, observe wrap, check output inserter!
ma_tick(120)
F.set_hand(asm_ins_out, AX, AY + 0.8, "iron-plate")
ma_tick(12)
F.set_hand(asm_ins_out, AX, AY + 3, None)
F.put_on_belt(asm_out_b, 1, "iron-plate", 0.25, 57010)
asm.get_output_inventory().remove(lua.table_from({"name": "iron-plate", "count": 1}))
ma_tick(12)
c1 = ma_c(ma_bs)
check(c1["acted"] - c0["acted"] >= 2, f"mach_anchor: output inserter hand swing triggers H.acted ({c1['acted'] - c0['acted']})")

# 4. Stopped statuses (`no_power`, `no_recipe`, `disabled_by_control_behavior`, `disabled_by_script`, `marked_for_deconstruction`).
for st_name in ("no_power", "no_recipe", "disabled_by_control_behavior", "disabled_by_script", "marked_for_deconstruction"):
    asm.status = MA_ST[st_name]
    ma_tick(24)
    c0 = ma_c(ma_bs)
    ma_tick(190)
    c1 = ma_c(ma_bs)
    st_val = lua.eval(f"function() return storage.f3d.bs.anchors[{int(asm.unit_number)}].st end")()
    check(st_val == "stopped" and c1["anchor_sleep_stopped"] > c0["anchor_sleep_stopped"],
          f"mach_anchor: status {st_name} sleeps as stopped (st={st_val}, sleeps={c1['anchor_sleep_stopped'] - c0['anchor_sleep_stopped']})")
asm.status = MA_ST.working
ma_tick(190)

# 5. full_output sleep & wake_belt when output belt drains (watched lane -> watch_lane wakes anchor).
ma_opt("ins_driven off")
ma_opt("quiet_backoff off")
ma_tick(12)
asm.status = MA_ST.full_output
asm_ins_out.status = MA_ST.waiting_for_space_in_destination
asm.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": 1}))
c0 = ma_c(ma_bs)
ma_tick(100)
c1 = ma_c(ma_bs)
check(c1["anchor_sleep_full"] > c0["anchor_sleep_full"],
      f"mach_anchor: full_output enters full sleep ({c1['anchor_sleep_full'] - c0['anchor_sleep_full']})")
w0 = int(ma_bs.counts.anchor_wakes or 0)
F.take_from_belt(asm_out_b, 1, 57010)
ma_tick(70)
check(int(ma_bs.counts.anchor_wakes or 0) > w0, "mach_anchor: output belt change triggers watch_lane -> wake_belt on full_output machine")
asm.get_output_inventory().remove(lua.table_from({"name": "iron-plate", "count": 1}))
asm.status = MA_ST.working
asm_ins_out.status = MA_ST.working
ma_tick(190)

# 6. starved sleep (`item_ingredient_shortage` / `no_ingredients`) & wake_belt when input belt gets items (`read_lane` via `bre`).
F.take_from_belt(asm_in_b, 1, 57001)
send({"t": "bre", "l": [int(asm_in_b.unit_number) * 8 + 1]})
ma_tick(12)
asm.status = MA_ST.item_ingredient_shortage
c0 = ma_c(ma_bs)
ma_tick(190)
c1 = ma_c(ma_bs)
check(c1["anchor_sleep_starved"] > c0["anchor_sleep_starved"],
      f"mach_anchor: starved machine enters starved sleep ({c1['anchor_sleep_starved'] - c0['anchor_sleep_starved']})")
w0 = int(ma_bs.counts.anchor_wakes or 0)
F.put_on_belt(asm_in_b, 1, "iron-plate", 0.3, 57020)
send({"t": "bre", "l": [int(asm_in_b.unit_number) * 8 + 1]})
ma_tick(12)
check(int(ma_bs.counts.anchor_wakes or 0) > w0, "mach_anchor: input belt arrival triggers wake_belt on starved machine")
asm.status = MA_ST.working
ma_opt("quiet_backoff default")
ma_opt("ins_driven default")
ma_tick(6)

# 7. anchor_no_win: Belt v2 (`sp=1, ef=1`) skips b.iwin; Belt v1 (`bs=1` only) keeps b.iwin. Also anchor_put_ir widens put_told.
# Put a standing belt next to `asm_out_b` within 64 tiles so put_told/iwin can be checked.
b_v2_near = spawn("transport-belt", AX + 1, AY + 3, force="player", direction=4)
F.put_on_belt(b_v2_near, 1, "iron-plate", 0.4, 57030)
F["raise"]("script_raised_built", lua.table_from({"entity": b_v2_near}))
ma_tick(12)
# Trigger acted pickup+drop on asm_ins_out (Belt v2 session): b.iwin should stay empty when anchor_no_win=true.
lua.execute("storage.f3d.bs.iwin = {}")
F.set_hand(asm_ins_out, AX, AY + 0.8, "iron-plate")
ma_tick(8)
F.set_hand(asm_ins_out, AX, AY + 3, None)
ma_tick(8)
iwin_v2 = lua.eval("function() local n = 0 for _ in pairs(storage.f3d.bs.iwin or {}) do n = n + 1 end return n end")()
check(iwin_v2 == 0, f"anchor_no_win: Belt v2 (sp=1, ef=1) skips b.iwin (count={iwin_v2})")

# Verify anchor_put_ir: when f3d-detail-radius=4 and inserter is 10 tiles away (<= ir=64), put_told skips read when anchor_put_ir=on.
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
ir_hello = {**MA_HELLO_V2, "ie": 1, "ho": 1}
send(ir_hello)
send({"t": "focus", "x": fixed(AX + 14), "y": fixed(AY), "r": 64})
b_ir = spawn("transport-belt", AX + 4, AY + 5, force="player", direction=4)
ins_ir = spawn("fast-inserter", AX + 4, AY + 4, force="player")
ins_ir.drop_target = b_ir
ins_ir.drop_position = lua.table_from({"x": AX + 4, "y": AY + 5})
F["raise"]("script_raised_built", lua.table_from({"entity": b_ir}))
F["raise"]("script_raised_built", lua.table_from({"entity": ins_ir}))
ma_tick(12, hello=ir_hello)
# Measure put_told behavior by toggling anchor_put_ir around an acted put outside detail_radius=4 (distance 10 <= ir=64).
def test_put_ir(on_flag):
    ma_opt("anchor_put_ir " + ("on" if on_flag else "off"))
    r0 = int(ma_bs.counts.ins_told or 0)
    F.set_hand(ins_ir, AX + 4, AY + 3, "iron-plate")
    ma_tick(16, hello=ir_hello)  # (a fast inserter's half turn takes 13 ticks; before it could land it isn't looked at)
    F.set_hand(ins_ir, AX + 4, AY + 5, None)
    ma_tick(8, hello=ir_hello)
    return int(ma_bs.counts.ins_told or 0) - r0
told_on = test_put_ir(True)
told_off = test_put_ir(False)
ma_opt("anchor_put_ir default")
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({"t": "focus", "x": fixed(AX + 4), "y": fixed(AY), "r": 64})
check(told_on >= 1 and told_off == 0, f"anchor_put_ir: widens put_told to live_radius ({told_on} vs off={told_off})")

# Switch to Belt v1 hello (no sp/ef): b.iwin IS populated on acted drop!
send({"t": "bye"})
ma_tick(2, hello=None)
send({**MA_HELLO_V1, "w": 0})
send({"t": "focus", "x": fixed(AX + 4), "y": fixed(AY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
ma_tick(24, hello=MA_HELLO_V1)
lua.execute("storage.f3d.bs.iwin = {}")
asm.products_finished = int(asm.products_finished) + 1
asm.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": 1}))
ma_tick(12, hello=MA_HELLO_V1)
F.set_hand(asm_ins_out, AX, AY + 0.8, "iron-plate")
ma_tick(8, hello=MA_HELLO_V1)
F.set_hand(asm_ins_out, AX, AY + 3, None)
ma_tick(14, hello=MA_HELLO_V1)
iwin_v1 = lua.eval("function() local n = 0 for _ in pairs(storage.f3d.bs.iwin or {}) do n = n + 1 end return n end")()
check(iwin_v1 >= 1, f"anchor_no_win: Belt v1 (no sp+ef) still populates b.iwin ({iwin_v1})")

# 8. Machine mined / destroyed cleanup.
asm_u = int(asm.unit_number)
F["raise"]("script_raised_destroy", lua.table_from({"entity": asm}))
asm.destroy()
ma_tick(6, hello=MA_HELLO_V1)
cleaned = lua.eval(f"""
function()
  local b = storage.f3d.bs
  local in_list = false
  for _, u in ipairs(b.anchor_list or {{}}) do if u == {asm_u} then in_list = true end end
  local in_belt = false
  for _, m in pairs(b.anchor_belt or {{}}) do if m[{asm_u}] then in_belt = true end end
  return (b.anchors == nil or b.anchors[{asm_u}] == nil) and not in_list and not in_belt
end
""")()
check(bool(cleaned), "mach_anchor: mined machine cleans anchors, anchor_list, and anchor_belt")

# 8b. Re-targeting an anchored inserter to a non-machine (chest) drops b.anchor_actor[u] and restores actor_check.
furn_in_u = int(furn_ins_in.unit_number)
furn_u = int(furn.unit_number)
check(bool(ma_anchor_mod.has(g.storage.f3d.bs, furn_in_u)),
      "mach_anchor: furn_ins_in is anchored before rotation")
retarget_turret = spawn("gun-turret", AX + 8, AY - 1, force="player")
F["raise"]("script_raised_built", lua.table_from({"entity": retarget_turret}))
furn_ins_in.drop_target = retarget_turret
furn_ins_in.drop_position = lua.table_from({"x": AX + 8, "y": AY - 1})
furn_ins_in.direction = 8
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": furn_ins_in}))
ma_tick(24, hello=MA_HELLO_V1)
retarget_state = lua.eval(f"""
function()
  local b = storage.f3d.bs
  local anc = b.anchors and b.anchors[{furn_u}]
  local in_anc = false
  if anc then
    for _, u in ipairs(anc.in_u or {{}}) do if u == {furn_in_u} then in_anc = true end end
  end
  return {{
    actor_entry = b.anchor_actor and b.anchor_actor[{furn_in_u}],
    in_anc = in_anc,
  }}
end
""")()
check(retarget_state["actor_entry"] is None and not bool(retarget_state["in_anc"]),
      f"mach_anchor: re-targeting anchored inserter to non-machine turret drops b.anchor_actor[u] ({dict(retarget_state)})")
a0 = int(ma_bs.counts.acted or 0)
F.set_hand(furn_ins_in, AX + 8, AY - 3, "iron-ore")
ma_tick(12, hello=MA_HELLO_V1)
F.set_hand(furn_ins_in, AX + 8, AY - 1, None)
ma_tick(12, hello=MA_HELLO_V1)
check(int(ma_bs.counts.acted or 0) > a0,
      f"mach_anchor: unanchored inserter resumes actor_check polling and H.acted ({a0} -> {int(ma_bs.counts.acted or 0)})")

# 9. `mach_anchor off` clears anchor state and restores actor_check polling.
ma_opt("mach_anchor off")
ma_tick(2, hello=MA_HELLO_V1)
check(lua.eval("storage.f3d.bs.anchors == nil and storage.f3d.bs.anchor_actor == nil"),
      "mach_anchor off: clears anchor storage tables cleanly")
c0 = int(ma_bs.counts.actors or 0)
c_skip0 = int(ma_bs.counts.anchor_polls_skipped or 0)
ma_tick(24, hello=MA_HELLO_V1)
check(int(ma_bs.counts.actors or 0) > c0 and int(ma_bs.counts.anchor_polls_skipped or 0) == c_skip0,
      "mach_anchor off: restores normal actor_check polling")
ma_opt("mach_anchor default")
ma_opt("anchor_swing_sleep default")
ma_opt("anchor_pnet default")
ma_opt("anchor_no_win default")
ma_opt("anchor_put_ir default")
ma_opt("ins_eager default")

# 10. Two-peer F_flatten(storage) determinism across running, sleeping, belt wakes, mined machine, and mach_anchor toggle.
fresh_world()
ma_opt("mach_anchor on")
ma_opt("anchor_no_win on")
ma_opt("anchor_put_ir on")
ma_opt("ins_eager off")
MA_ST = g.defines.entity_status
src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
ma_raw_next, ma_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
ma_ctrl = str(MOD / "control.lua")
ma_pa = g.F_load_peer(ma_ctrl)
ma_h0 = F.handlers
F.handlers = ma_pa.handlers
ma_pa.on_load()

send({"t": "bye"})
tick(1)
F.take_sent()
send({**MA_HELLO_V2, "sid": "ma-det", "w": 0})
send({"t": "focus", "x": fixed(AX), "y": fixed(AY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

det_in_b = spawn("transport-belt", AX, AY - 3, force="player", direction=4)
det_ins_in = spawn("fast-inserter", AX, AY - 2, force="player")
det_asm = spawn("assembling-machine-1", AX, AY, force="player")
det_ins_out = spawn("fast-inserter", AX, AY + 2, force="player")
det_out_b = spawn("transport-belt", AX, AY + 3, force="player", direction=4)
det_ins_in.pickup_target, det_ins_in.drop_target = det_in_b, det_asm
det_ins_in.pickup_position = lua.table_from({"x": AX, "y": AY - 3})
det_ins_in.drop_position = lua.table_from({"x": AX, "y": AY - 0.8})
det_ins_out.pickup_target, det_ins_out.drop_target = det_asm, det_out_b
det_ins_out.pickup_position = lua.table_from({"x": AX, "y": AY + 0.8})
det_ins_out.drop_position = lua.table_from({"x": AX, "y": AY + 3})
det_asm.status = MA_ST.working
F.put_on_belt(det_in_b, 1, "iron-plate", 0.3, 57901)
for ent in (det_in_b, det_ins_in, det_asm, det_ins_out, det_out_b):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
for _ in range(30):
    tick(1)
F.take_sent()

ma_pb = g.F_load_peer(ma_ctrl)
ma_pa.storage = g.storage
ma_pb.storage = g.F_deep_copy(g.storage)
ma_pb.on_load()
ma_peers = [ma_pa, ma_pb]
ma_diff = None
for step in range(240):
    now = int(g.game.tick) + 1
    if step < 60:
        det_asm.crafting_progress = float(det_asm.crafting_progress) + 1 / 40
        if float(det_asm.crafting_progress) >= 1.0:
            det_asm.crafting_progress = float(det_asm.crafting_progress) - 1.0
            det_asm.products_finished = int(det_asm.products_finished) + 1
            det_asm.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": 1}))
    elif step == 60:
        det_asm.status = MA_ST.full_output
    elif step == 90:
        F.put_on_belt(det_out_b, 1, "iron-plate", 0.5, 57902)
    elif step == 110:
        F.take_from_belt(det_out_b, 1, 57902)
    elif step == 130:
        det_asm.status = MA_ST.no_power
    elif step == 160:
        for p in ma_peers:
            g.storage = p.storage
            ma_opt("mach_anchor off")
            p.storage = g.storage
        g.storage = ma_pa.storage
    elif step == 180:
        for p in ma_peers:
            g.storage = p.storage
            ma_opt("mach_anchor on")
            p.storage = g.storage
        g.storage = ma_pa.storage
    elif step == 210:
        for p in ma_peers:
            g.storage = p.storage
            F.handlers = p.handlers
            F["raise"]("script_raised_destroy", lua.table_from({"entity": det_asm}))
            p.storage = g.storage
        g.storage = ma_pa.storage
        F.handlers = ma_pa.handlers
        det_asm.destroy()
    if now % 100 == 0:
        g.F_two_packet(ma_pa, ma_pb, json.dumps(MA_HELLO_V2), CLIENT_PORT)
    g.F_two_tick(ma_pa, ma_pb)
    if step % 10 == 9 or step == 239:
        ta, tb = g.F_flatten(ma_pa.storage), g.F_flatten(ma_pb.storage)
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            ma_diff = f"tick {now}: host={sorted(la - lb)[:4]} joiner={sorted(lb - la)[:4]}"
            break
F.take_sent()
check(ma_diff is None, f"two peers, mach_anchor: F_flatten(storage) stays identical across states, wakes, toggle, destroy ({ma_diff})")
g.storage = ma_pa.storage
F.handlers = ma_h0
g.next, g.pairs = ma_raw_next, ma_raw_pairs
F.on_load()
ma_opt("mach_anchor default")
ma_opt("anchor_swing_sleep default")
ma_opt("anchor_pnet default")
ma_opt("anchor_no_win default")
ma_opt("anchor_put_ir default")
ma_opt("ins_eager default")
tick(2)
F.take_sent()

# 11. Chest & machine anchors dropping onto `ins_driven` belts (`UNWATCHED_OUT_CAP = 24`) and chest multi-out `out_blocked`:
#     - Chest anchor with 2 output inserters sets `out_blocked` only when ALL idle checked output inserters report
#       `waiting_for_space_in_destination`.
#     - Both chest and machine anchors dropping onto `ins_driven` belts (`rb[16] == true`, which get no `wake_belt`)
#       cap backoff at <= 24 ticks (`UNWATCHED_OUT_CAP`) and wake promptly once unblocked.
fresh_world()
ma_opts_11 = g.package.loaded["scripts.belt_sim_options"]
ma_bs_11 = g.package.loaded["scripts.belt_sim"]
MA_ST_11 = g.defines.entity_status
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 8})
ma_opt("mach_anchor on")
ma_opt("anchor_no_win on")
ma_opt("anchor_put_ir off")
ma_opt("ins_eager off")
ma_opt("hand_puts on")
send({**MA_HELLO_V2, "hp": 1, "sid": "ma-unwatched", "w": 0})
send({"t": "focus", "x": fixed(AX), "y": fixed(AY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

# Case A: Machine anchor dropping onto standalone ins_driven belt 20 tiles away (outside detail_radius=8)
u_asm_in_b = spawn("transport-belt", AX + 20, AY - 3, force="player", direction=4)
u_asm_in_i = spawn("fast-inserter", AX + 20, AY - 2, force="player")
u_asm = spawn("assembling-machine-1", AX + 20, AY, force="player")
u_asm_out_i = spawn("fast-inserter", AX + 20, AY + 2, force="player")
u_asm_out_b = spawn("transport-belt", AX + 20, AY + 3, force="player", direction=4)
u_asm_in_i.pickup_target, u_asm_in_i.drop_target = u_asm_in_b, u_asm
u_asm_in_i.pickup_position = lua.table_from({"x": AX + 20, "y": AY - 3})
u_asm_in_i.drop_position = lua.table_from({"x": AX + 20, "y": AY - 0.8})
u_asm_out_i.pickup_target, u_asm_out_i.drop_target = u_asm, u_asm_out_b
u_asm_out_i.pickup_position = lua.table_from({"x": AX + 20, "y": AY + 0.8})
u_asm_out_i.drop_position = lua.table_from({"x": AX + 20, "y": AY + 3})
u_asm.status = MA_ST_11.full_output
u_asm_out_i.status = MA_ST_11.waiting_for_space_in_destination
F.set_hand(u_asm_out_i, AX + 20, AY + 3, "iron-plate")

# Case B: Chest anchor with 2 output inserters dropping onto standalone ins_driven belts 26 tiles away
u_ch = spawn("wooden-chest", AX + 26, AY, force="player")
u_ch.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 50}))
u_ch_b1 = spawn("transport-belt", AX + 26, AY + 3, force="player", direction=4)
u_ch_i1 = spawn("fast-inserter", AX + 26, AY + 2, force="player")
u_ch_b2 = spawn("transport-belt", AX + 29, AY, force="player", direction=4)
u_ch_i2 = spawn("fast-inserter", AX + 28, AY, force="player")
u_ch_i1.pickup_target, u_ch_i1.drop_target = u_ch, u_ch_b1
u_ch_i1.pickup_position = lua.table_from({"x": AX + 26, "y": AY})
u_ch_i1.drop_position = lua.table_from({"x": AX + 26, "y": AY + 3})
u_ch_i2.pickup_target, u_ch_i2.drop_target = u_ch, u_ch_b2
u_ch_i2.pickup_position = lua.table_from({"x": AX + 26, "y": AY})
u_ch_i2.drop_position = lua.table_from({"x": AX + 29, "y": AY})
u_ch_i1.status = MA_ST_11.waiting_for_space_in_destination
F.set_hand(u_ch_i1, AX + 26, AY + 3, "iron-plate")
u_ch_i2.status = MA_ST_11.waiting_for_source_items
F.set_hand(u_ch_i2, AX + 26, AY, None)

for ent in (u_asm_in_b, u_asm_in_i, u_asm, u_asm_out_i, u_asm_out_b, u_ch, u_ch_b1, u_ch_i1, u_ch_b2, u_ch_i2):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

# Let belts load and check chest with 1 blocked + 1 unblocked output inserter
ma_tick(36, hello={**MA_HELLO_V2, "hp": 1, "sid": "ma-unwatched"})
ch_u = int(u_ch.unit_number)
asm_uw_u = int(u_asm.unit_number)
ch_state_partial = lua.eval(f"""
function()
  local b = storage.f3d.bs
  local anc = b.anchors and b.anchors[{ch_u}]
  return anc and {{ out_blocked = anc.out_blocked, bo = anc.bo }} or nil
end
""")()
check(ch_state_partial is not None and not bool(ch_state_partial["out_blocked"]),
      f"chest anchor multi-out: one wait_dest + one waiting_for_source leaves out_blocked=false ({dict(ch_state_partial or {})})")

# Now block BOTH chest output inserters and hold both anchors for 180 ticks -> bo must stay capped at <= 24
u_ch_i2.status = MA_ST_11.waiting_for_space_in_destination
F.set_hand(u_ch_i2, AX + 29, AY, "iron-plate")
ma_tick(180, hello={**MA_HELLO_V2, "hp": 1, "sid": "ma-unwatched"})
uw_caps = lua.eval(f"""
function()
  local b = storage.f3d.bs
  local ac = b.anchors and b.anchors[{ch_u}]
  local am = b.anchors and b.anchors[{asm_uw_u}]
  local rb_ch = b.belts and b.belts[{int(u_ch_b1.unit_number)}]
  local rb_asm = b.belts and b.belts[{int(u_asm_out_b.unit_number)}]
  return {{
    ch_blocked = ac and ac.out_blocked,
    ch_bo = ac and ac.bo,
    asm_bo = am and am.bo,
    rb_ch_ins = rb_ch and rb_ch[16],
    rb_asm_ins = rb_asm and rb_asm[16],
  }}
end
""")()
check(bool(uw_caps["rb_ch_ins"]) and bool(uw_caps["rb_asm_ins"])
      and bool(uw_caps["ch_blocked"])
      and int(uw_caps["ch_bo"] or 999) <= 24 and int(uw_caps["asm_bo"] or 999) <= 24,
      f"unwatched ins_driven out_blocked caps chest & machine anchor bo <= 24 ticks ({dict(uw_caps)})")

# Unblock without touching any belt line (`wake_belt` never fires) and confirm both anchors observe the drop + pick swing within <= 30 ticks
acted_before = int(ma_bs_11.counts.acted or 0)
hsw_before = int(ma_bs_11.counts.hand_swings or 0)
u_ch_i1.status = MA_ST_11.working
F.put_on_belt(u_ch_b1, 2, "iron-plate", 0.5, 57981)
F.set_hand(u_ch_i1, AX + 26, AY + 3, None, 0)
u_asm.status = MA_ST_11.working
u_asm.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": 2}))
u_asm_out_i.status = MA_ST_11.working
F.put_on_belt(u_asm_out_b, 2, "iron-plate", 0.5, 57982)
F.set_hand(u_asm_out_i, AX + 20, AY + 3, None, 0)
ma_tick(24, hello={**MA_HELLO_V2, "hp": 1, "sid": "ma-unwatched"})
F.set_hand(u_ch_i1, AX + 26, AY, "iron-plate", 1)
F.set_hand(u_asm_out_i, AX + 20, AY + 0.8, "iron-plate", 1)
ma_tick(18, hello={**MA_HELLO_V2, "hp": 1, "sid": "ma-unwatched"})
acted_after = int(ma_bs_11.counts.acted or 0)
hsw_after = int(ma_bs_11.counts.hand_swings or 0)
check(acted_after >= acted_before + 4 and hsw_after >= hsw_before + 2,
      f"unwatched ins_driven out_blocked wakes both chest and machine anchors promptly (acted {acted_before}->{acted_after}, hsw {hsw_before}->{hsw_after})")

for name in ("mach_anchor", "anchor_no_win", "anchor_put_ir", "ins_eager", "hand_puts"):
    ma_opt(name + " default")
tick(2)
F.take_sent()
