# Bridge test slice 33_split_packed.py
# sx_packed (the T6 round, belt_sim_watch.lua sxp_side): a splitter side that gets no crossing hints (packed with one
# kind, or over hint_units) sends packed rows in `bs.sx` to a client whose hello says `sxp`:
# [unit, side, tick, -1, since, f0, f1], the items at its inputs' fronts, from the inputs' records (no API call while
# the side stands), on a side's first row, when a front changes (since: the last tick the old front was seen there),
# and every sx_beat ticks. A side hinted again, the switch off or the client without sxp ends with a row of no fronts.
# Checked: standing packed (one row, then only beats, no reads), crossing slowly (a change row, since before the
# change), priority and filter set (rows as before), over budget (a mixed side's rows instead of hints), hinted again
# (a leave row), no sxp (none), /f3d-bs sx_packed off (leave, then none), two clients (each its own rows and state).

fresh_world()

sp_bs = g.package.loaded["scripts.belt_sim"]
sp_opts = g.package.loaded["scripts.belt_sim_options"]
F.multiplayer = True
sp_port2 = CLIENT_PORT + 13
sp_hello = {"t": "hello", "v": 1, "sid": "sp-a", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
sp_hello2 = {"t": "hello", "v": 1, "sid": "sp-b", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
sp_two = False
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
# Legacy sx_packed responsiveness test expects 6-tick step_watch & 6-tick sxp_side (`sxp_stand_sleep/skip/split_learn/pflow off`; tested on & off in 58_belt_v2_perf_r2.py, 61_split_hrun_cert.py, and 67_pflow_shadow_and_skip.py).
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_stand_sleep off"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_stand_skip off"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_learn off"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "pflow off"}))


def sp_rows(msgs, unit):
    """The packed rows (out0 -1) for splitter `unit` in msgs' bs parts: [side, tick, since, f0, f1]."""
    out = []
    for m in of_type(msgs, "bs"):
        sx = m.get("sx", [])
        for i in range(0, len(sx), 7):
            r = sx[i:i + 7]
            if r[0] == unit and r[3] == -1:
                out.append([r[1], r[2], r[4], r[5], r[6]])
    return out


def sp_sh(msgs):
    """The lane keys in msgs' bs `sh` (splitter inputs held as their last read left them)."""
    out = set()
    for m in of_type(msgs, "bs"):
        sh = m.get("sh", [])
        out.update(sh[i] for i in range(0, len(sh), 2))
    return out


def sp_hints(msgs, unit):
    out = []
    for m in of_type(msgs, "bs"):
        sx = m.get("sx", [])
        for i in range(0, len(sx), 7):
            r = sx[i:i + 7]
            if r[0] == unit and r[3] != -1:
                out.append(r)
    return out


sp_msgs2 = []


def sp_tick(n=1, keep2=False):
    """n ticks, both hellos kept alive; client 1's messages returned (client 2's kept in sp_msgs2)."""
    got = []
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            send(sp_hello)
            if sp_two:
                send(sp_hello2, port=sp_port2)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                for problem in protocol.problems(msg):
                    check(False, f"sx_packed protocol: {problem}")
                if item[1] == CLIENT_PORT:
                    got.append(msg)
                elif keep2:
                    sp_msgs2.append(msg)
    return got


sp_x, sp_y = 4000.5, 4000.5
send(sp_hello)
send({"t": "focus", "x": fixed(sp_x), "y": fixed(sp_y), "r": 48})
sp = spawn("splitter", sp_x, sp_y, force="player", direction=4, lines=8)
su = int(sp.unit_number)
F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
# Side 0 backed up, packed with iron: inputs (179 long) 2 each, outputs (128) 2 each.
for line, base in ((1, 100), (3, 110)):
    F.put_on_belt(sp, line, "iron-plate", 0.25, 33000 + base)
    F.put_on_belt(sp, line, "iron-plate", 0.5, 33000 + base + 1)
for line, base in ((5, 120), (7, 130)):
    F.put_on_belt(sp, line, "iron-plate", 0.125, 33000 + base)
    F.put_on_belt(sp, line, "iron-plate", 0.375, 33000 + base + 1)
# Side 1: an output with mixed items, the rest empty.
F.put_on_belt(sp, 6, "iron-plate", 0.125, 33140)
F.put_on_belt(sp, 6, "copper-plate", 0.375, 33141)
first = sp_tick(150)
r0 = [r for r in sp_rows(first, su) if r[0] == 0]
check(r0 and r0[0][3] == 33100 and r0[0][4] == 33110 and r0[0][2] <= r0[0][1],
      f"sx_packed: a packed side's first row names its inputs' fronts: {r0[:2]}")
check(not [r for r in sp_rows(first, su) if r[0] == 1],
      f"sx_packed: a standing mixed side (hints' job) has no rows: {sp_rows(first, su)}")
check(bool(sp_opts.OPTIONS.sx_packed) and int(sp_opts.OPTIONS.sx_beat) == 300, "sx_packed: on by default, a 300-tick beat")

# Standing: no row but the beat, no id read for it.
reads0, rows0 = int(sp_bs.counts.sxp_reads or 0), int(sp_bs.counts.sxp_rows or 0)
stand = sp_tick(240)
check(len([r for r in sp_rows(stand, su) if r[0] == 0]) <= 1 and int(sp_bs.counts.sxp_reads or 0) - reads0 <= 2 * 240 // 6,
      f"sx_packed: a standing packed side sends at most its beat; its two fronts read at most once an update: "
      f"{sp_rows(stand, su)}, reads {reads0} -> {sp_bs.counts.sxp_reads}")
check(not ({su * 8 + 1, su * 8 + 3} & sp_sh(stand)),
      f"sx_packed: a side going by rows sends no sh for its inputs (the rows hold them): {sorted(sp_sh(stand))}")
beat = sp_tick(300)
br = [r for r in sp_rows(beat, su) if r[0] == 0]
check(br and br[-1][3] == 33100 and br[-1][4] == 33110, f"sx_packed: the beat repeats the fronts: {br}")

# Crossing slowly: half 0's front item crosses into output 5 (whose front left), the line moving up.
F.move_on_belt(sp, 5, 33120, None)
F.move_on_belt(sp, 5, 33121, 0.125)
F.put_on_belt(sp, 5, "iron-plate", 0.375, 33100)
F.move_on_belt(sp, 1, 33100, None)
F.move_on_belt(sp, 1, 33101, 0.25)
F.put_on_belt(sp, 1, "iron-plate", 0.5, 33102)
t_cross = int(g.game.tick)
cross = sp_tick(60)
cr = [r for r in sp_rows(cross, su) if r[0] == 0]
check(cr and cr[0][3] == 33101 and cr[0][4] == 33110 and cr[0][2] <= t_cross and t_cross <= cr[0][1] <= t_cross + 6,
      f"sx_packed: a front that crossed is told within an update (the splitter isn't left quiet while it holds): the new "
      f"front held, since the last tick the old one was seen (<= {t_cross}), the other input still held: {cr}")

# Priority and filter set: rows go on as before (the client holds what the game holds, whatever chose it).
sp.splitter_output_priority = "left"
sp.splitter_filter = lua.table_from({"name": "iron-plate"})
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp, "destination": sp}))
sp_tick(30)
F.move_on_belt(sp, 3, 33110, None)
F.move_on_belt(sp, 3, 33111, 0.25)
F.put_on_belt(sp, 3, "iron-plate", 0.5, 33112)
F.move_on_belt(sp, 7, 33130, None)
F.move_on_belt(sp, 7, 33131, 0.125)
F.put_on_belt(sp, 7, "iron-plate", 0.375, 33110)
pf = sp_tick(60)
pr = [r for r in sp_rows(pf, su) if r[0] == 0]
check(pr and pr[-1][3] == 33101 and pr[-1][4] == 33111, f"sx_packed: with priority and filter set, rows as before: {pr}")
sp.splitter_output_priority = "none"
sp.splitter_filter = None

# Over budget: hint_units spent, a mixed side whose output changed goes by rows instead of its hint.
hu_was = sp_bs.hint_units
sp_bs.hint_units = 0
F.put_on_belt(sp, 2, "iron-plate", 0.25, 33150)
F.move_on_belt(sp, 6, 33140, None)  # (its front item went on: one item left, the cheap check sees it)
F.move_on_belt(sp, 6, 33141, 0.125)
ob = sp_tick(60)
sp_bs.hint_units = hu_was
orow = [r for r in sp_rows(ob, su) if r[0] == 1]
check(orow and orow[0][3] == 33150 and not sp_hints(ob, su),
      f"sx_packed: over hint_units, a mixed side sends a row (fronts from its records) and no hint: {orow} {sp_hints(ob, su)}")
# Hinted again: its hint, and a row of no fronts ends its rows.
F.put_on_belt(sp, 6, "copper-plate", 0.375, 33143)
hi = sp_tick(60)
lr = [r for r in sp_rows(hi, su) if r[0] == 1]
check(sp_hints(hi, su) and lr and lr[-1][3] == 0 and lr[-1][4] == 0 and g.storage.f3d.bs.sxp[su * 2 + 1] is None,
      f"sx_packed: hinted again, the side's rows end with fronts 0, 0: hints {sp_hints(hi, su)[:1]} rows {lr}")

# A client without sxp gets none (its rows end: no stale holds).
sp_hello = {k: v for k, v in sp_hello.items() if k != "sxp"}
send(sp_hello)
nos = sp_tick(60)
send(sp_hello)
nos2 = sp_tick(400)
check(not [r for r in sp_rows(nos2, su) if r[3] or r[4]],
      f"sx_packed: a hello without sxp gets no rows (one of no fronts at most): {sp_rows(nos, su)} {sp_rows(nos2, su)}")
sp_hello["sxp"] = 1
send(sp_hello)
sp_tick(60)

# /f3d-bs sx_packed off: the side's rows end (fronts 0, 0), then none; on again: a first row.
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_packed off"}))
off = sp_tick(60)
off2 = sp_tick(400)
ofr = [r for r in sp_rows(off, su) if r[0] == 0]
check(ofr and ofr[-1][3] == 0 and ofr[-1][4] == 0 and not sp_rows(off2, su),
      f"/f3d-bs sx_packed off: a row of no fronts, then none: {ofr} {sp_rows(off2, su)}")
check({su * 8 + 1, su * 8 + 3} & sp_sh(off2), f"/f3d-bs sx_packed off: the inputs' sh as before: {sorted(sp_sh(off2))}")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_packed default"}))
on = sp_tick(60)
check([r for r in sp_rows(on, su) if r[0] == 0 and r[3] == 33101], f"/f3d-bs sx_packed on again: a first row: {sp_rows(on, su)}")

# Two clients: the second gets its own first row and keeps its own state (storage.f3d is each client's).
sp_two = True
send(sp_hello2, port=sp_port2)
send({"t": "focus", "x": fixed(sp_x), "y": fixed(sp_y), "r": 48}, port=sp_port2)
sp_msgs2.clear()
both = sp_tick(240, keep2=True)
st2 = g.storage.f3d_extra and g.storage.f3d_extra[sp_port2]
r2 = [r for r in sp_rows(sp_msgs2, su) if r[0] == 0]
check(st2 is not None and r2 and r2[0][3] == 33101 and st2.bs.sxp is not None and st2.bs.sxp[su * 2] is not None,
      f"sx_packed two clients: the second has its own first row and state: {r2[:1]}")
check(not [r for r in sp_rows(both, su) if r[0] == 0 and r[2] == r[1] and r[1] > int(g.game.tick) - 200 and r[3] == 33101
           and len([q for q in sp_rows(both, su) if q[0] == 0]) > 2],
      f"sx_packed two clients: the first isn't sent the second's first row again: {sp_rows(both, su)}")
send({"t": "bye"}, port=sp_port2)
sp_two = False
sp_tick(30)

# /f3d-bs sxp_fix (default false): when sx_units budget is exhausted during an urgent round (beat),
# sxp_fix off drops held fronts to 0,0 and resets st[si]; sxp_fix on preserves prior held fronts & streak.
check(not bool(sp_opts.OPTIONS.sxp_fix), f"sxp_fix: off by default: {sp_opts.OPTIONS.sxp_fix}")
# (sx_turns off here: with turns a side passed over keeps its fronts for a few updates; 84_split_turns.py.)
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_turns 0"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_fix off"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_beat 12"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_units 0"}))
drop_rows = sp_tick(30)
dr = [r for r in sp_rows(drop_rows, su) if r[0] == 0]
check(any(r[3] == 0 and r[4] == 0 for r in dr),
      f"sxp_fix off: urgent beat under 0 sx_units drops held fronts to 0,0: {dr}")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_units default"}))
sp_tick(30)
st_before = g.storage.f3d.bs.sxp[su * 2]
check(st_before is not None and int(st_before[1]) == 33101 and int(st_before[2]) == 33111,
      f"sxp_fix setup: fronts held before budget exhaust: {list(st_before.values()) if st_before else None}")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_fix on"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_units 0"}))
keep_rows = sp_tick(30)
kr = [r for r in sp_rows(keep_rows, su) if r[0] == 0]
st_after = g.storage.f3d.bs.sxp[su * 2]
check(st_after is not None and int(st_after[1]) == 33101 and int(st_after[2]) == 33111
      and not [r for r in kr if r[3] == 0 or r[4] == 0],
      f"sxp_fix on: urgent beat under 0 sx_units keeps held fronts (rows={kr}, state={list(st_after.values()) if st_after else None})")

# sxp_fix unseen guard: st[7+h] == -1 (unseen) under urgent beat with 0 sx_units never leaks -1 onto wire.
st_after[9] = -1
unseen_rows = sp_tick(18)
ur = [r for r in sp_rows(unseen_rows, su) if r[0] == 0]
check(int(st_after[9]) >= 0 and int(st_after[8]) == 33101
      and all(r[3] >= 0 and r[4] >= 0 for r in ur),
      f"sxp_fix on: unseen st[9]==-1 never leaks -1 into sxp rows (rows={ur}, state={list(st_after.values())})")
sp_u = spawn("splitter", sp_x + 4, sp_y, force="player", direction=4, lines=8)
su_u = int(sp_u.unit_number)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_u}))
for line, base in ((1, 300), (3, 310), (5, 320), (7, 330)):
    F.put_on_belt(sp_u, line, "iron-plate", 0.25, 33000 + base)
    F.put_on_belt(sp_u, line, "iron-plate", 0.5, 33000 + base + 1)
fresh_rows = sp_tick(20)
fr_u = [r for r in sp_rows(fresh_rows, su_u) if r[0] == 0]
st_u = g.storage.f3d.bs.sxp[su_u * 2]
check(all(r[3] >= 0 and r[4] >= 0 for r in fr_u)
      and (st_u is None or (int(st_u[8]) >= 0 and int(st_u[9]) >= 0)),
      f"sxp_fix on: freshly spawned splitter under 0 sx_units never emits -1 (rows={fr_u})")

# /f3d-bs sxp_fine <n> (default 0): a splitter whose rows hold a front is checked again every n ticks between the round's
# checks, so a crossing's row is sent within n ticks (the update is 6): off = at most an update, none of the extra checks.
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_fix default"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sx_beat default"}))
check(int(sp_opts.OPTIONS.sxp_fine) == 0, f"sxp_fine: off by default: {sp_opts.OPTIONS.sxp_fine}")
# (Legacy lane looks: lane_wake_034 off, the "Zenith (belt v1)" launch file's setting. With it on, an input lane that
# stood keeps its quiet streak and is looked at on its backoff or woken by its outputs: the default run below.)
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "lane_wake_034 off"}))
sp_tick(60)
sp_lags = {}
sp_next_id = [34000]
for fine in (0, 2):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": f"sxp_fine {fine}"}))
    n0 = int(sp_bs.counts.sxp_fine or 0)
    lags = []
    for wait in (0, 1, 2, 3, 4, 5):
        sp_tick(6 + wait)
        front = int(g.storage.f3d.bs.sxp[su * 2][1])
        t0 = int(g.game.tick)
        F.move_on_belt(sp, 1, front, None)
        sp_next_id[0] += 1
        F.put_on_belt(sp, 1, "iron-plate", 0.75, sp_next_id[0])
        got = [r for r in sp_rows(sp_tick(8), su) if r[0] == 0 and r[3] != front]
        if got:
            lags.append(got[0][1] - t0)
    sp_lags[fine] = (lags, int(sp_bs.counts.sxp_fine or 0) - n0)
check(sp_lags[0][1] == 0 and sp_lags[2][1] > 0, f"sxp_fine: the extra checks run only when on: {sp_lags}")
check(sp_lags[2][0] and max(sp_lags[2][0]) <= 3 and max(sp_lags[2][0]) <= max(sp_lags[0][0] or [99]),
      f"sxp_fine 2: a crossing's row within 3 ticks (off: up to an update): {sp_lags}")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "sxp_fine default"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "lane_wake_034 default"}))
# lane_wake_034 on (0.3.3 default): a lane that stood is looked at by its count and woken by its neighbours' changes, not
# re-read in full on a timer. A crossing whose count is unchanged (front gone, a new item at the back, nothing else moving:
# only this fake world does that, in the game the output it crosses onto changes too) is not re-read; one that changes the
# input's count has its row sent within the quiet backoff (4 x 12 ticks) and an update.
sp_tick(30)
lw_lags = []
for wait in (0, 1, 2):
    sp_tick(6 + wait)
    front = int(g.storage.f3d.bs.sxp[su * 2][1])
    t0 = int(g.game.tick)
    F.move_on_belt(sp, 1, front, None)
    lag = None
    for _ in range(60):
        got = [r for r in sp_rows(sp_tick(1), su) if r[0] == 0 and r[3] != front]
        if got:
            lag = got[0][1] - t0
            break
    lw_lags.append(lag)
    sp_next_id[0] += 1
    F.put_on_belt(sp, 1, "iron-plate", 0.75, sp_next_id[0])
    sp_tick(60)
check(all(x is not None and x <= 54 for x in lw_lags),
      f"lane_wake_034 on: a crossing that changes the input's count has its row sent within 54 ticks: {lw_lags}")

for opt_name in ("sxp_stand_sleep", "sxp_stand_skip", "split_learn", "pflow"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": opt_name + " default"}))
g.storage.f3d_bs = None
sp_opts.read_options()
sp_bs.reset()
F.multiplayer = False
