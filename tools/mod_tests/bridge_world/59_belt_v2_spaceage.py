# Bridge test slice 59_belt_v2_spaceage.py
# Tests M5 Space Age mod bridge features:
#   - Part A: Aquilo freeze detection (`entities_require_heating`, `heating_energy > 0`, `defines.entity_status.frozen`),
#     unwatched freeze cursor sweep emitting `of`, circuit splitter staying `rec[18]` while frozen splitter emits `of`,
#     and `/f3d-bs freeze_watch=on|off`.
#   - Part B: Spoiling item `iprotos` 5/6-tuple (`[id, name, place, spoil_result_id, trigger(, next_ticks)]`),
#     `bs.sp` sparse emission + `one_kind` fast-path skip, `ie.sp` on placed spoiling items, and Wire v9 binary roundtrip.
#   - Part C: `linked-belt` `lm` extra=`1` for `"input"`, `next_of` partner link (loaded >0, unloaded/cross-surface <0,
#     unlinked 0), and output side extra=`0`.

import protocol as P

SX, SY = 6500.5, 6500.5
SA_HELLO = {"t": "hello", "v": 1, "sid": "sa-v9", "w": 1, "z": 1, "bl": 1, "bs": 1, "ie": 1, "ho": 1,
            "bin": P.WIRE_VERSION}


def sa_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def sa_decoded(raw_msgs):
    out = []
    for m in raw_msgs:
        if isinstance(m, dict):
            out.append(m)
    return out


fresh_world()
sa_opts = g.package.loaded["scripts.belt_sim_options"]
sa_reg = g.package.loaded["scripts.registry"]
SA_ST = g.defines.entity_status
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 2})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})

check(sa_opts.OPTIONS["freeze_watch"] is True, "freeze_watch defaults to true")

# 1. iprotos 5-tuple (yumako -> spoilage) and trigger-spoil 5-tuple (pentapod-egg)
irecs = {r[2]: list(r.values()) for r in sa_reg.item_records().values()}
check("yumako" in irecs and len(irecs["yumako"]) == 5, f"yumako 5-tuple in item_records: {irecs.get('yumako')}")
check(irecs["yumako"][2] == "" and irecs["yumako"][3] == irecs["spoilage"][0] and irecs["yumako"][4] == 0,
      f"yumako spoil_result -> spoilage id: {irecs['yumako']}")
check("pentapod-egg" in irecs and len(irecs["pentapod-egg"]) == 5
      and irecs["pentapod-egg"][3] == 0 and irecs["pentapod-egg"][4] == 1,
      f"pentapod-egg trigger spoil 5-tuple: {irecs.get('pentapod-egg')}")

# 2. Aquilo frozen belts & splitters (including freeze_watch toggle)
planet_proto = g.game.surfaces[1].planet.prototype
planet_proto.entities_require_heating = True

b_cold = spawn("transport-belt", SX, SY, force="player", direction=4)
b_cold.status = SA_ST.frozen
sp_circ = spawn("splitter", SX + 2, SY, force="player", direction=4)
F.belt_behaviors[sp_circ] = lua.table_from({"disabled": False})
sp_circ.status = SA_ST.disabled_by_control_behavior
sp_cold = spawn("splitter", SX + 4, SY, force="player", direction=4)
sp_cold.status = SA_ST.frozen

for e in (b_cold, sp_circ, sp_cold):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

F.put_on_belt(b_cold, 1, "yumako", 0.4, 59001, 0.1, "normal", 1, 1234)
F.put_on_belt(b_cold, 1, "yumako", 0.65, 59002, 0.2, "normal", 1, 1500)

send({**SA_HELLO, "w": 0})
send({"t": "focus", "x": fixed(SX + 2), "y": fixed(SY), "r": 32})
send({"t": "bfar", "r": 0, "n": 32, "m": 0})

bs_all = []
for _ in range(12):
    tick(1)
    bs_all.extend(of_type(take(), "bs"))

of_seen = {}
sp_seen = {}
for m in bs_all:
    of_l = list(m.get("of", []))
    for i in range(0, len(of_l) - 1, 2):
        of_seen.setdefault(of_l[i], []).append(of_l[i + 1])
    sp_l = list(m.get("sp", []))
    for i in range(0, len(sp_l) - 1, 2):
        sp_seen[sp_l[i]] = sp_l[i + 1]

check(1 in of_seen.get(b_cold.unit_number, []), f"frozen transport-belt emits of=1 on load: {of_seen}")
check(1 in of_seen.get(sp_cold.unit_number, []), f"frozen splitter emits of=1 on load: {of_seen}")
check(sp_circ.unit_number not in of_seen,
      f"circuit-disabled splitter uses rec[18] under splitter_fix (no circuit of): {of_seen}")
check(sp_seen.get(59001) == 1234 and sp_seen.get(59002) == 1500,
      f"yumako items emit sparse bs.sp spoil_ticks (one_kind skipped): {sp_seen}")

# Check Wire v9 binary roundtrip via protocol.py
for m in bs_all:
    if "sp" in m:
        dec = P.decode_frames(P.encode_datagram([P.encode_message(m, version=P.WIRE_VERSION)], P.WIRE_VERSION))[0]
        check(list(dec.get("sp", [])) == list(m["sp"]), f"wire v9 bs.sp binary roundtrip preserves sp: {dec.get('sp')}")
        break

# Unfreeze then refreeze unwatched b_cold -> freeze_step cursor picks up both transitions
b_cold.status = SA_ST.working
of_thaw = []
for _ in range(16):
    tick(1)
    for m in of_type(take(), "bs"):
        if "of" in m:
            of_l = list(m["of"])
            for i in range(0, len(of_l) - 1, 2):
                if of_l[i] == b_cold.unit_number:
                    of_thaw.append(of_l[i + 1])
check(0 in of_thaw, f"unwatched belt thaw emits of=0 via freeze_step: {of_thaw}")

sa_opt("freeze_watch off")
tick(1)
take()
b_cold.status = SA_ST.frozen
of_off_switch = []
for _ in range(12):
    tick(1)
    for m in of_type(take(), "bs"):
        if "of" in m:
            of_l = list(m["of"])
            for i in range(0, len(of_l) - 1, 2):
                if of_l[i] == b_cold.unit_number:
                    of_off_switch.append(of_l[i + 1])
check(not of_off_switch, f"freeze_watch=off suppresses freeze of toggles: {of_off_switch}")
sa_opt("freeze_watch on")
planet_proto.entities_require_heating = False

# 3. linked-belt lm metadata (input r[10]=1 + partner key, output r[10]=0, unlinked r[10]=1 next=0)
lb_in = spawn("linked-belt", SX + 10, SY, force="player", direction=4, linked_belt_type="input")
lb_out = spawn("linked-belt", SX + 14, SY, force="player", direction=4, linked_belt_type="output")
lb_un = spawn("linked-belt", SX + 10, SY + 4, force="player", direction=4, linked_belt_type="input")
lb_in.linked_belt_neighbour = lb_out
lb_out.linked_belt_neighbour = lb_in
for e in (lb_in, lb_out, lb_un):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

lm_by_key = {}
for _ in range(12):
    tick(1)
    for m in of_type(take(), "bs"):
        if "lm" in m:
            lm = list(m["lm"])
            for i in range(0, len(lm) - 11, 12):
                lm_by_key[lm[i]] = lm[i:i + 12]

k_in1 = lb_in.unit_number * 8 + 1
k_out1 = lb_out.unit_number * 8 + 1
k_un1 = lb_un.unit_number * 8 + 1
check(k_in1 in lm_by_key and lm_by_key[k_in1][10] == 1 and lm_by_key[k_in1][11] == k_out1,
      f"linked-belt input emits extra=1, next=partner: {lm_by_key.get(k_in1)}")
check(k_out1 in lm_by_key and lm_by_key[k_out1][10] == 0,
      f"linked-belt output emits extra=0: {lm_by_key.get(k_out1)}")
check(k_un1 in lm_by_key and lm_by_key[k_un1][10] == 1 and lm_by_key[k_un1][11] == 0,
      f"unlinked input emits extra=1, next=0: {lm_by_key.get(k_un1)}")

# 4. ie["sp"] when an inserter places a spoiling yumako stack onto a belt
drop_b = spawn("transport-belt", SX + 20, SY, force="player", direction=4)
drop_ins = spawn("fast-inserter", SX + 20, SY - 1, force="player")
src_ch = spawn("wooden-chest", SX + 20, SY - 2, force="player")
drop_ins.pickup_target, drop_ins.drop_target = src_ch, drop_b
drop_ins.pickup_position = lua.table_from({"x": SX + 20, "y": SY - 2})
drop_ins.drop_position = lua.table_from({"x": SX + 20, "y": SY})
for e in (drop_b, drop_ins, src_ch):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
tick(32)
take()

# Simulate hand dropping yumako with spoil_tick=2468 onto drop_b
drop_ins.held_stack.set_stack(lua.table_from({"name": "yumako", "count": 1}))
drop_ins.held_stack_position = lua.table_from({"x": SX + 20, "y": SY - 1})
tick(32)
take()
drop_ins.held_stack.clear()
drop_ins.held_stack_position = lua.table_from({"x": SX + 20, "y": SY})
F.put_on_belt(drop_b, 1, "yumako", 0.5, 59100, 0.1, "normal", 1, 2468)
ie_sp = {}
for _ in range(10):
    tick(1)
    for m in of_type(take(), "ie"):
        if "sp" in m:
            sp_l = list(m["sp"])
            for i in range(0, len(sp_l) - 1, 2):
                ie_sp[sp_l[i]] = sp_l[i + 1]
check(ie_sp.get(59100) == 2468, f"ie emits optional sp for placed spoiling stack: {ie_sp}")
