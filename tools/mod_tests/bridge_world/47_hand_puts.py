# Bridge test slice 47_hand_puts.py
# Inserters by the hand (`/f3d-bs hand_puts`, belt_sim_hand.lua): for a client whose hello says `hp`, an inserter at
# a belt is told by its hand (one `hsw` record a swing: what it holds and the tick its item is on the belt, from where
# the hand is) and its belts' reads at each take and put are left out, but for one every hand_verify ticks an inserter
# (none while the governor's pressure is at hand_p or more). One scene (two machine -> inserter -> belt chains whose
# hands move as the game's, one of them blocked for a while, and a belt -> inserter -> machine chain), run with the
# switch off and on, for a plain client and for one that says `hp`:
#   - a plain client, switch on: exactly the reads, drift checks and blocks of the switch off, no `hsw`;
#   - an `hp` client, switch off: the same;
#   - an `hp` client, switch on: one SWING record a swing, its landing tick the put's own tick; the blocked hand a
#     BLOCKED record and its landing a LANDED one, read as before; a TAKE record a take; fewer belt reads;
#   - the pressure held high: no hand read at all; hand_verify 0: every put read (and every forecast judged right);
#   - two peers: a joiner's storage stays the host's with the switch on, an `hp` client and a plain one.
# Uses slice 35's PutChain, TakeChain and lane helpers (made again in each fresh world).

import math

HP_X, HP_Y = 500.5, 500.5
HP_HELLO = {"t": "hello", "v": 1, "sid": "hand", "w": 1, "z": 0, "bl": 1, "bs": 1}
HP_COUNTS = ("hand_swings", "hand_takes", "hand_on_time", "hand_blocked", "hand_late", "hand_early", "hand_missed",
             "hand_skip_put", "hand_skip_take", "hand_put_reads", "hand_take_reads", "hand_skip_pressure", "hand_v_right",
             "hand_v_near", "hand_v_wrong", "hand_v_unseen", "hand_learned", "hand_records", "hand_bytes", "ins_puts",
             "ins_takes", "ins_reads", "ins_belts", "hand_put_unknown", "hand_gone")
HP_LIFT = 0.58


class HandChain(PutChain):
    """PutChain with a hand that moves as the game's: 12 ticks from its pickup point round to its drop point, its
    drawn place lifted mid-swing (held_stack_position), the item on the belt on the 12th tick."""

    def hand_at(self, k):
        cx, cy = self.x, self.y + 2
        left = max(0.0, 0.5 - 0.04 * k)
        r = min(1.2, 1.0 + 0.1 * k)
        ang = 2 * math.pi * (0.25 + left)
        return cx + r * math.cos(ang), cy + r * math.sin(ang) - HP_LIFT * abs(math.sin(2 * math.pi * left))

    def step(self, now):
        if self.phase == "back" and now >= self.t:
            self.phase = "wait"
        if self.phase == "wait":
            if self.out() >= 1:
                self.m.get_output_inventory().remove(lua.table_from({"name": "iron-plate", "count": 1}))
                F.set_hand(self.ins, self.x, self.y + 1, "iron-plate")
                self.ins.status = SM_ST.working
                self.phase, self.t0 = "go", now
            else:
                self.ins.status = SM_ST.waiting_for_source_items
        elif self.phase == "go":
            k = now - self.t0
            if k >= 12:
                if self.blocked:
                    F.set_hand(self.ins, self.x, self.y + 3.2, "iron-plate")
                    self.phase = "hold"
                    self.ins.status = SM_ST.waiting_for_space_in_destination
                else:
                    self.drop(now)
            else:
                hx, hy = self.hand_at(k)
                F.set_hand(self.ins, hx, hy, "iron-plate")
        elif self.phase == "hold" and not self.blocked:
            self.drop(now)
        r = {"working": self.rate, "low": self.rate * 0.45}.get(self.mode, 0)
        self.m.status = {"working": SM_ST.working, "low": SM_ST.low_power, "starved": SM_ST.item_ingredient_shortage,
                         "off": SM_ST.no_power}[self.mode]
        if r > 0:
            self.p += r
            if self.p > 1:
                self.p -= 1
                self.pf += 1
                self.m.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": self.ppc}))
        self.m.crafting_progress = self.p
        self.m.products_finished = self.pf
        sm_move(self.belt)


def hp_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def hp_scene(hand, extra=None, n=1500, pin=None, verify=None, block=(600, 760)):
    """Fresh world, hand_puts on or off, a client with hello HP_HELLO + extra. Returns reads [(tick, lane, tick field,
    ids)], pcs, blocks, hsw records [(sent tick, [11 numbers])], counts (deltas), the chains."""
    global ST, SM_ST, sm_lane_lua
    fresh_world()
    ST = SM_ST = g.defines.entity_status
    sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                           "out[#out + 1] = {it.unique_id, it.position} end return out end")
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    # (A small detail radius: the chains are outside inserters.lua's square, where no put is told one by one.)
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
    hp_opt("hand_puts " + ("on" if hand else "off"))
    if verify is not None:
        hp_opt("hand_verify %d" % verify)
    PutChain.uid, TakeChain.uid = 81000, 91000
    puts = [HandChain(HP_X + 10, HP_Y, 1 / 40), HandChain(HP_X + 16, HP_Y, 1 / 55)]
    takes = [TakeChain(HP_X + 22, HP_Y, 1 / 60)]
    h = {**HP_HELLO, **(extra or {})}
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(HP_X), "y": fixed(HP_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    mp_was = F.multiplayer
    if pin is not None:
        # (The governor's pressure is kept only with two clients or more.)
        F.multiplayer = True
        send({**HP_HELLO, "sid": "hand-other", "w": 0}, port=CLIENT_PORT + 43)
        send({"t": "focus", "x": fixed(HP_X + 2), "y": fixed(HP_Y + 2), "r": 64}, port=CLIENT_PORT + 43)
        send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=CLIENT_PORT + 43)
    bsm = g.package.loaded["scripts.belt_sim"]
    c0 = {k: int(bsm.counts[k] or 0) for k in HP_COUNTS}
    reads, pcs, blocks, recs = [], [], {}, []
    for step in range(n):
        now = int(g.game.tick) + 1
        puts[1].blocked = block is not None and block[0] <= step < block[1]
        for obj in (*puts, *takes):
            obj.step(now)
        if now % 100 == 0:
            send(h)
            if pin is not None:
                send({**HP_HELLO, "sid": "hand-other"}, port=CLIENT_PORT + 43)
        if pin is not None:
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % pin)
        tick(1)
        t = int(g.game.tick)
        if pin is not None:
            msgs = [m for item in F.take_sent().values() if int(item[1]) == CLIENT_PORT
                    for m in protocol.split_datagram(sent_data(item))]
        else:
            msgs = take()
        for m in of_type(msgs, "hsw"):
            l = m["l"]
            for i in range(0, len(l), 11):
                recs.append((t, l[i:i + 11]))
        for m in of_type(msgs, "bs"):
            for k, v in m.items():
                if k in ("t", "k", "p", "part", "parts", "r", "dg"):
                    continue
                if isinstance(v, list) and v:
                    blocks[k] = blocks.get(k, 0) + 1
            sl, i = m.get("sl", []), 0
            while i + 2 < len(sl):
                cnt = sl[i + 2]
                reads.append((t, sl[i], sl[i + 1], tuple(sl[i + 3 + 4 * j] for j in range(cnt))))
                i += 3 + 4 * cnt
            if m.get("pc"):
                pcs.append((t, tuple(m["pc"])))
    counts = {k: int(bsm.counts[k] or 0) - c0[k] for k in HP_COUNTS}
    if pin is not None:
        send({"t": "bye"}, port=CLIENT_PORT + 43)
        tick(1)
        F.take_sent()
        F.multiplayer = mp_was
    return {"reads": reads, "pcs": pcs, "blocks": blocks, "recs": recs, "counts": counts, "puts": puts, "takes": takes}


hp_off = hp_scene(False)
check(len(hp_off["reads"]) > 40 and all(len(c.puts) >= 15 for c in hp_off["puts"]) and len(hp_off["takes"][0].takes) >= 10,
      f"hand puts: the scene reads, puts and takes ({len(hp_off['reads'])} reads, puts {[len(c.puts) for c in hp_off['puts']]}, "
      f"takes {len(hp_off['takes'][0].takes)})")
check(hp_off["recs"] == [], "hand puts: switch off, no hsw record")

# 1. A plain client, the switch on: nothing changes.
hp_plain = hp_scene(True)
check(hp_plain["reads"] == hp_off["reads"] and hp_plain["pcs"] == hp_off["pcs"] and hp_plain["blocks"] == hp_off["blocks"],
      f"hand puts: switch on, a plain client (no hp): the same sl reads, drift checks and bs blocks "
      f"({len(hp_plain['reads'])} vs {len(hp_off['reads'])} reads)")
check(hp_plain["recs"] == [] and hp_plain["counts"]["hand_swings"] == 0, "hand puts: ... and no hsw record, nothing counted")

# 2. A client that says hp, the switch off: nothing changes either.
hp_cap = hp_scene(False, {"hp": 1})
check(hp_cap["reads"] == hp_off["reads"] and hp_cap["pcs"] == hp_off["pcs"] and hp_cap["recs"] == [],
      "hand puts: switch off, a client saying hp: the same reads and drift checks, no hsw record")

# 3. A client that says hp, the switch on.
hp_on = hp_scene(True, {"hp": 1})
c = hp_on["counts"]
sw = [(t, r) for t, r in hp_on["recs"] if r[0] == 1]
by_unit = {}
for t, r in sw:
    by_unit.setdefault(r[1], []).append((t, r))
hp_first_off = {}
for _, _, tf, ids in hp_off["reads"]:
    for uid in ids:
        hp_first_off.setdefault(uid, tf)
for chain, chain_off in zip(hp_on["puts"], hp_off["puts"]):
    u = int(chain.ins.unit_number)
    lands = [r[2] + r[6] for _, r in by_unit.get(u, [])]
    put_ticks = [t for t, _ in chain.puts]
    wrong = [t for t in lands if t not in put_ticks]
    # (the one swing held up at the blocked lane lands later than its record said: its BLOCKED and LANDED records)
    check(len(wrong) <= (1 if chain is hp_on["puts"][1] else 0) and len(lands) >= 20,
          f"hand puts: every SWING record's landing tick is a put's own tick ({len(lands)} records, {len(put_ticks)} puts, not a put's: {wrong})")
    # (A swing shorter than the gap between two checks of a backed-off hand is never seen holding: no record. With
    # the switch off such a put is not read either: the same puts.)
    unseen = sorted(t for t in put_ticks if t not in lands and not (chain is hp_on["puts"][1] and 600 <= t - put_ticks[0] <= 900))
    never_off = sorted(t for t, uid in chain_off.puts if uid not in hp_first_off)
    check(set(unseen) <= set(never_off) | {put_ticks[-1]},
          f"hand puts: the puts with no record are ones the switch off never reads either, a swing between two checks "
          f"({len(unseen)} unseen, {len(never_off)} never read with the switch off; not among them: {sorted(set(unseen) - set(never_off))})")
    early = [r[2] + r[6] - t for t, r in by_unit.get(u, [])]
    check(all(e >= 1 for e in early), f"hand puts: ... each sent before its landing tick (ticks ahead {sorted(set(early))})")
    check(all(r[4] == 1 and r[7] == int(chain.belt.unit_number) and r[3] > 0 for _, r in by_unit.get(u, [])),
          "hand puts: ... naming the item, its count and the drop belt")
blocked = [r for _, r in hp_on["recs"] if r[0] == 3]
landed = [r for _, r in hp_on["recs"] if r[0] == 4]
bu = int(hp_on["puts"][1].ins.unit_number)
check(len(blocked) == 1 and blocked[0][1] == bu and len(landed) == 1 and landed[0][1] == bu and c["hand_blocked"] == 1 and c["hand_late"] == 1,
      f"hand puts: the hand held up at a blocked lane: one BLOCKED record, then one LANDED ({blocked} {landed})")
late_tick = [t for t, _ in hp_on["puts"][1].puts if t >= landed[0][2] - landed[0][6] and t <= landed[0][2]] if landed else []
check(len(late_tick) == 1, f"hand puts: ... the LANDED record's window holds the put ({late_tick})")
ids_read = {u for _, _, _, ids in hp_on["reads"] for u in ids}
late_uid = [u for t, u in hp_on["puts"][1].puts if late_tick and t == late_tick[0]]
check(bool(late_uid) and late_uid[0] in ids_read, "hand puts: ... and that put is read as before (its item in an sl read)")
tk = [r for _, r in hp_on["recs"] if r[0] == 2]
tu = int(hp_on["takes"][0].ins.unit_number)
check(len(tk) >= len(hp_on["takes"][0].takes) - 1 and all(r[1] == tu and r[7] == int(hp_on["takes"][0].belt.unit_number) and r[4] == 1 for r in tk),
      f"hand puts: one TAKE record a take, naming the pickup belt ({len(tk)} records, {len(hp_on['takes'][0].takes)} takes)")
for (t, r), (now, uid) in zip([x for x in hp_on["recs"] if x[1][0] == 2], hp_on["takes"][0].takes):
    if not (r[2] - r[6] < now <= r[2]):
        check(False, f"hand puts: a TAKE record's window ({r[2] - r[6]}, {r[2]}] holds its take ({now})")
        break
else:
    check(True, "hand puts: every TAKE record's window holds its take")
check(c["hand_skip_put"] >= 20 and c["hand_skip_take"] >= 8 and c["hand_put_reads"] >= 2 and c["hand_put_reads"] <= 8,
      f"hand puts: the belts' reads left out but for the first put of each hand and one every hand_verify ticks ({c})")
check(c["hand_learned"] == 2 and c["hand_v_wrong"] == 0 and c["hand_missed"] == 0 and c["hand_early"] == 0 and c["hand_put_unknown"] <= 2,
      f"hand puts: each hand's spot learned from its first put, no forecast wrong ({c})")
n_off = sum(1 for r in hp_off["reads"])
n_on = sum(1 for r in hp_on["reads"])
check(n_on < n_off * 0.8, f"hand puts: fewer sl reads than with the switch off ({n_on} vs {n_off})")
print(f"  hand puts: sl reads {n_off} -> {n_on}; hsw {c['hand_records']} records, {c['hand_bytes']} bytes "
      f"({c['hand_bytes'] / max(1, c['hand_records']):.1f} a record); counts {c}")
hp_cov = lua.eval("""
function(u)
  local b = storage.f3d.bs
  local a = b and b.actors and b.actors[u]
  local hm = package.loaded["scripts.belt_sim_hand"]
  return { conf = a and a.conf or 0, covered = hm.covered(b, u) }
end
""")(int(hp_on["puts"][0].ins.unit_number))
check(int(hp_cov["conf"]) >= 850 and bool(hp_cov["covered"]),
      f"hand puts: high confidence reaches >=850 and hand.covered() returns true ({dict(hp_cov)})")

# 4. hand_verify 0: every put read, every forecast judged (right: the item where the swing said, on the tick said).
hp_v0 = hp_scene(True, {"hp": 1}, verify=0, block=None)
c = hp_v0["counts"]
check(c["hand_skip_put"] == 0 and c["hand_put_reads"] >= 40 and c["hand_v_right"] >= c["hand_put_reads"] - 4 and c["hand_v_wrong"] == 0
      and c["hand_v_near"] == 0, f"hand puts: hand_verify 0: every put read and judged right ({c})")

# 5. The governor's pressure at hand_p or more: no hand read at all, the records still sent.
hp_hi = hp_scene(True, {"hp": 1}, pin=8, block=None)
c = hp_hi["counts"]
check(c["hand_put_reads"] == 0 and c["hand_take_reads"] == 0 and c["hand_skip_pressure"] > 0 and c["hand_swings"] >= 40,
      f"hand puts: the pressure at hand_p or more: no put or take read, every swing still said ({c})")

# 6. Two peers: the joiner's storage stays the host's (slice 16's way, as slice 36).
fresh_world()
ST = SM_ST = g.defines.entity_status
sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")
hp_raw_next, hp_raw_pairs = g.next, g.pairs
hp_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(hp_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
hp_control = str(MOD / "control.lua")
hp_a = g.F_load_peer(hp_control)
hp_handlers0 = F.handlers
F.handlers = hp_a.handlers
hp_a.on_load()
hp_mp_was = F.multiplayer
F.multiplayer = True
hp_port2 = CLIENT_PORT + 41
hp_h1 = {**HP_HELLO, "sid": "hand-one", "hp": 1}
hp_h2 = {**HP_HELLO, "sid": "hand-two"}
hp_peers = [hp_a]


def hp_all(fn):
    if len(hp_peers) == 1:
        fn()
        return
    for p in hp_peers:
        g.storage = p.storage
        fn()
        p.storage = g.storage
    g.storage = hp_peers[0].storage


def hp_pkt(msg, port=CLIENT_PORT):
    if len(hp_peers) == 1:
        send(msg) if port == CLIENT_PORT else send(msg, port=port)
    else:
        g.F_two_packet(hp_peers[0], hp_peers[1], json.dumps(msg), port)


send({"t": "bye"})
tick(1)
take()
hp_all(lambda: hp_opt("hand_puts on"))
hp_all(lambda: hp_opt("hand_verify 120"))
send({**hp_h1, "w": 0})
send({"t": "focus", "x": fixed(HP_X), "y": fixed(HP_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**hp_h2, "w": 0}, port=hp_port2)
send({"t": "focus", "x": fixed(HP_X + 2), "y": fixed(HP_Y + 2), "r": 64}, port=hp_port2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=hp_port2)
PutChain.uid, TakeChain.uid = 81000, 91000
hp_chains = [HandChain(HP_X + 10, HP_Y, 1 / 40), HandChain(HP_X + 16, HP_Y, 1 / 55), TakeChain(HP_X + 22, HP_Y, 1 / 60)]
hp_first = None
hp_what = "before the joiner"
hp_pin = None
for step in range(1260):
    now = int(g.game.tick) + 1
    if step == 60:
        F.take_sent()
        hp_b = g.F_load_peer(hp_control)
        hp_a.storage = g.storage
        hp_b.storage = g.F_deep_copy(g.storage)
        hp_b.on_load()
        hp_peers.append(hp_b)
        hp_what = "running"
    elif step == 300:
        hp_what = "a hand held up at a blocked lane"
        hp_chains[1].blocked = True
    elif step == 420:
        hp_what = "the lane free again"
        hp_chains[1].blocked = False
    elif step == 560:
        hp_what = "the pressure high (no hand read)"
        hp_pin = 9
    elif step == 700:
        hp_what = "the pressure low again"
        hp_pin = 1
    elif step == 820:
        hp_what = "hand_puts off"
        hp_pin = None
        hp_all(lambda: hp_opt("hand_puts off"))
    elif step == 900:
        hp_what = "hand_puts on again"
        hp_all(lambda: hp_opt("hand_puts on"))
    elif step == 1000:
        hp_what = "the first client's hello no longer says hp"
        hp_h1 = {k: v for k, v in hp_h1.items() if k != "hp"}
    elif step == 1100:
        hp_what = "the first client's hello says hp again"
        hp_h1 = {**hp_h1, "hp": 1}
    if hp_pin is not None:
        hp_all(lambda: lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                                   "last_rep = game.tick, since = game.tick }" % hp_pin))
    for ch in hp_chains:
        ch.step(now)
    if now % 100 == 0:
        hp_pkt(hp_h1)
        hp_pkt(hp_h2, hp_port2)
    if len(hp_peers) == 1:
        tick(1)
    else:
        g.F_two_tick(hp_peers[0], hp_peers[1])
        if step % 5 == 4 or step == 1259:
            a_text, b_text = g.F_flatten(hp_a.storage), g.F_flatten(hp_b.storage)
            if a_text != b_text:
                a_l, b_l = set(a_text.split("\n")), set(b_text.split("\n"))
                hp_first = (f"during '{hp_what}', tick {int(g.game.tick)}: only in the host {sorted(a_l - b_l)[:6]}; "
                            f"only in the joiner {sorted(b_l - a_l)[:6]}")
                break
F.take_sent()
check(hp_first is None,
      f"two peers, hand puts: a joiner's storage stays identical to the host's over 1,200 ticks with hand_puts on, a client saying hp "
      f"and a plain one, a blocked lane, the pressure high and low, the switch off and on, the hello without hp and with it: {hp_first}")
hp_sw = [int(p.loaded["scripts.belt_sim"].counts.hand_swings or 0) for p in (hp_a, hp_b)]
check(min(hp_sw) >= 20, f"two peers, hand puts: both peers told swings ({hp_sw})")

g.F_two_packet(hp_a, hp_b, json.dumps({"t": "bye"}), hp_port2)
g.F_two_tick(hp_a, hp_b)
F.take_sent()
hp_peers[:] = [hp_a]
g.storage = hp_a.storage
F.handlers = hp_handlers0
g.next, g.pairs = hp_raw_next, hp_raw_pairs
F.on_load()
for name in ("hand_puts", "hand_verify"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.multiplayer = hp_mp_was
F.take_sent()

# Stack-inserter `hsw.bs`, `a.sp == false` put-read non-skip under normal pressure:
fresh_world()
ST = SM_ST = g.defines.entity_status
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
hp_opt("hand_puts on")
hp_opt("hand_p 6")
hp_opt("mach_anchor off")
PutChain.uid = 83000

def _spawn_stack_chain(cx, cy, bs_cap):
    m = spawn("wooden-chest", cx, cy, force="player")
    m.get_inventory(g.defines.inventory.chest).insert(lua.table_from({"name": "iron-plate", "count": 50}))
    b = spawn("transport-belt", cx, cy + 3, force="player", direction=4)
    ins = spawn("stack-inserter", cx, cy + 2, force="player")
    ins.belt_stack_size_override = bs_cap
    ins.pickup_target, ins.drop_target = m, b
    ins.pickup_position = lua.table_from({"x": cx, "y": cy + 1})
    ins.drop_position = lua.table_from({"x": cx, "y": cy + 3.2})
    ins.status = SM_ST.waiting_for_source_items
    F.set_hand(ins, cx, cy + 1, None)
    for ent in (b, m, ins):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    return m, ins, b

st_m1, st_i1, st_b1 = _spawn_stack_chain(HP_X + 12, HP_Y, 4)
st_m2, st_i2, st_b2 = _spawn_stack_chain(HP_X + 16, HP_Y, 3)
u_st1, u_st2 = int(st_i1.unit_number), int(st_i2.unit_number)
h_bs = {**HP_HELLO, "sid": "hand-bs", "hp": 1, "w": 0}
send(h_bs)
send({"t": "focus", "x": fixed(HP_X), "y": fixed(HP_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(1)
take()
for _ in range(60):
    tick(1)
    take()
    ready = lua.eval(f"function() local b = storage.f3d.bs return b and not b.scanning and b.actors[{u_st1}] ~= nil and b.actors[{u_st2}] ~= nil end")()
    if ready:
        break

# Seed st_i1 actor with a.sp = false and recent a.hv = game.tick under normal pressure (p = 0 < hand_p):
# verify_due() returns false, yet has_spot (type(a.sp) == "table") is false so skip_put must stay false.
lua.execute(f"""
  local a = storage.f3d.bs.actors[{u_st1}]
  assert(a ~= nil, "st_i1 actor not registered")
  a.sp = false
  a.hv = game.tick
""")
bsm_st = g.package.loaded["scripts.belt_sim"]
skip_put_0 = int(bsm_st.counts.hand_skip_put or 0)
ins_reads_0 = int(bsm_st.counts.ins_reads or 0)

# Perform simultaneous swings on st_i1 (stack=4) and st_i2 (stack=3) under normal pressure:
# drop on step 11 (matches HandChain 12-tick swing landing window from step 0 pickup) so st_i2 judges on-time and learns a.sp.
# Ensure pickup begins on an actor check boundary (`tick % 6 == 0`) by aligning first.
while int(g.game.tick) % 6 != 5:
    tick(1)
    take()
F.set_hand(st_i1, HP_X + 12, HP_Y + 1, "iron-plate", 4)
F.set_hand(st_i2, HP_X + 16, HP_Y + 1, "iron-plate", 3)
hsw_bs_msgs = []
for step in range(25):
    if step == 6:
        F.set_hand(st_i1, HP_X + 12, HP_Y + 2.5, "iron-plate", 4)
        F.set_hand(st_i2, HP_X + 16, HP_Y + 2.5, "iron-plate", 3)
    elif step == 12:
        F.put_on_belt(st_b1, 2, "iron-plate", 0.5, 83001, None, None, 4)
        F.set_hand(st_i1, HP_X + 12, HP_Y + 3.2, None, 0)
        F.put_on_belt(st_b2, 2, "iron-plate", 0.5, 83002, None, None, 3)
        F.set_hand(st_i2, HP_X + 16, HP_Y + 3.2, None, 0)
    tick(1)
    hsw_bs_msgs.extend(of_type(take(), "hsw"))

skip_put_1 = int(bsm_st.counts.hand_skip_put or 0)
ins_reads_1 = int(bsm_st.counts.ins_reads or 0)
sp_st2 = lua.eval(f"function() local a = storage.f3d.bs.actors[{u_st2}] return a and type(a.sp) or 'nil' end")()
bs_seen = [m.get("bs") for m in hsw_bs_msgs if m.get("bs")]
expected_sorted = sorted([(u_st1, 4), (u_st2, 3)])
expected_bs = [v for pair in expected_sorted for v in pair]
check(skip_put_1 == skip_put_0 and ins_reads_1 > ins_reads_0 and sp_st2 == "table",
      f"hand_puts sp=false does not skip put read (skip_put {skip_put_0}->{skip_put_1}, ins_reads {ins_reads_0}->{ins_reads_1}, sp_st2={sp_st2})")
check(any(bs == expected_bs for bs in bs_seen),
      f"hand_puts hsw emits sorted bs [unit, belt_stack, ...] for stack-inserters: seen={bs_seen}, expected={expected_bs}")

# Reset options cleanly
for name in ("hand_puts", "hand_verify", "hand_p", "mach_anchor"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.take_sent()
