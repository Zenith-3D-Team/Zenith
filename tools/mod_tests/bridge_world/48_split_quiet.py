# Bridge test slice 48_split_quiet.py
# Splitters without reads (`/f3d-bs split_quiet`, belt_sim_splitq.lua): for a client whose hello says `sq`, a splitter
# side that got split_teach crossing hints (2) and has no output priority is settled: no step check, no drift check,
# no hints for its four lanes. It is verified on a doubling interval by a short window in which its lanes are read
# every tick, each crossing told as a hint and held against the rule (two running go to different outputs unless the
# other had no room). A miss, the client's `bre` for one of its lanes, or the splitter set again puts it back on hints.
# One scene (a splitter whose side 0 carries one item at a time, in from alternate halves, out to alternate halves):
#   - a plain client, switch on, and an `sq` client, switch off: the reads and hints of the switch off;
#   - an `sq` client, switch on: settled after two hints, then no read of its lanes and no hint but in the windows,
#     the windows further and further apart, each seeing its crossings and finding them right;
#   - two crossings running into one output with the other empty: a miss, back on hints, held;
#   - an output priority: set again, taught again, never settled; a filter: taught again, settled again;
#   - `bre` for a settled lane: back on hints; the pressure high: no window opened; two peers: the same storage.

SQ_X, SQ_Y = 4200.5, 4200.5
SQ_HELLO = {"t": "hello", "v": 1, "sid": "splitq", "w": 1, "z": 0, "bl": 1, "bs": 1, "sxp": 1}
SQ_COUNTS = ("sq_settled", "sq_unsettled", "sq_windows", "sq_v_ok", "sq_v_miss", "sq_v_idle", "sq_crossings", "sq_reads",
             "sq_hints", "sq_lanes_skipped", "sq_pc_skipped", "sq_quiet_steps", "sq_skip_pressure", "sq_miss_bre", "sq_outprio",
             "sq_un_set", "sq_un_miss", "sq_un_bre", "sx", "read", "pc")


class QSplit:
    """A splitter whose side 0 (lines 1 and 3 in, 5 and 7 out) carries one item at a time: on its input every 16
    ticks (alternate halves), at the front 4 ticks on, across 4 ticks later (alternate outputs: the rule), gone 6 on.
    `same` makes every crossing go to output 5 (a miss when 7 is empty); `kinds` the items' names in turn."""
    uid = 46000

    def __init__(self, x, y):
        self.e = spawn("splitter", x, y, force="player", direction=4, lines=8)
        self.u = int(self.e.unit_number)
        F["raise"]("script_raised_built", lua.table_from({"entity": self.e}))
        self.n = 0
        self.same = False
        self.kinds = ("iron-plate", "copper-plate")
        self.crossings = []
        self.cur = None

    def step(self, now):
        ph = now % 16
        if ph == 0:
            QSplit.uid += 1
            self.n += 1
            line = 1 if self.n % 2 else 3
            self.cur = [QSplit.uid, line, self.kinds[self.n % len(self.kinds)]]
            F.put_on_belt(self.e, line, self.cur[2], 0.5, self.cur[0])
        elif ph == 4 and self.cur:
            F.move_on_belt(self.e, self.cur[1], self.cur[0], 0.02)
        elif ph == 8 and self.cur:
            out = 5 if (self.same or self.n % 2) else 7
            F.move_on_belt(self.e, self.cur[1], self.cur[0], None)
            F.put_on_belt(self.e, out, self.cur[2], 0.3, self.cur[0])
            self.crossings.append((now, self.cur[0], out))
            self.cur.append(out)
        elif ph == 14 and self.cur and len(self.cur) == 4:
            F.move_on_belt(self.e, self.cur[3], self.cur[0], None)
            self.cur = None


def sq_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def sq_side(sp, side=0):
    t = lua.eval("function(u, i) local b = storage.f3d.bs local r = b and b.belts[u] local s = r and r.sq and r.sq[i] "
                 "if not s then return nil end return {s.q and 1 or 0, s.n or 0, s.k or 0, s.v or 0, s.h or 0} end")(sp.u, side + 1)
    return [int(t[i]) for i in range(1, 6)] if t else None


def sq_scene(on, extra=None, n=1500, pin=None, events=None, opts=("split_verify 60", "split_verify_max 480", "split_hold 200")):
    """Fresh world, split_quiet on or off, a client with hello SQ_HELLO + extra; events {step: fn(sp)}. Returns the
    splitter's own sl reads [(tick, lane, ids)], hints [(tick, record)], counts (deltas), the splitter, states."""
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    sq_opt("split_learn off")
    sq_opt("split_quiet " + ("on" if on else "off"))
    for o in opts:
        sq_opt(o)
    h = {**SQ_HELLO, **(extra or {})}
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(SQ_X), "y": fixed(SQ_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    mp_was = F.multiplayer
    if pin is not None:
        F.multiplayer = True
        send({**SQ_HELLO, "sid": "splitq-other", "w": 0}, port=CLIENT_PORT + 47)
        send({"t": "focus", "x": fixed(SQ_X + 2), "y": fixed(SQ_Y + 2), "r": 48}, port=CLIENT_PORT + 47)
        send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=CLIENT_PORT + 47)
    QSplit.uid = 46000
    sp = QSplit(SQ_X, SQ_Y)
    bsm = g.package.loaded["scripts.belt_sim"]
    c0 = {k: int(bsm.counts[k] or 0) for k in SQ_COUNTS}
    reads, hints, states = [], [], []
    for step in range(n):
        now = int(g.game.tick) + 1
        if events and step in events:
            events[step](sp)
        sp.step(now)
        if now % 100 == 0:
            send(h)
            if pin is not None:
                send({**SQ_HELLO, "sid": "splitq-other"}, port=CLIENT_PORT + 47)
        if pin is not None and step >= pin[0]:
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % pin[1])
        tick(1)
        t = int(g.game.tick)
        msgs = [m for item in F.take_sent().values() if int(item[1]) == CLIENT_PORT for m in protocol.split_datagram(sent_data(item))]
        for m in of_type(msgs, "bs"):
            sx = m.get("sx", [])
            for i in range(0, len(sx), 7):
                r = sx[i:i + 7]
                if r[0] == sp.u and r[3] != -1:
                    hints.append((t, tuple(r)))
            sl, i = m.get("sl", []), 0
            while i + 2 < len(sl):
                cnt = sl[i + 2]
                if sl[i] // 8 == sp.u:
                    reads.append((t, sl[i], tuple(sl[i + 3 + 4 * j] for j in range(cnt))))
                i += 3 + 4 * cnt
        if step % 6 == 5:
            states.append((step, sq_side(sp)))
    counts = {k: int(bsm.counts[k] or 0) - c0[k] for k in SQ_COUNTS}
    if pin is not None:
        send({"t": "bye"}, port=CLIENT_PORT + 47)
        tick(1)
        F.take_sent()
        F.multiplayer = mp_was
    return {"reads": reads, "hints": hints, "counts": counts, "sp": sp, "states": states}


sq_off = sq_scene(False)
check(len(sq_off["reads"]) > 100 and len(sq_off["hints"]) > 50 and len(sq_off["sp"].crossings) > 80,
      f"split quiet: the scene reads, hints and crosses ({len(sq_off['reads'])} reads, {len(sq_off['hints'])} hints, "
      f"{len(sq_off['sp'].crossings)} crossings)")

# 1. A plain client with the switch on, an sq client with it off: nothing changes.
sq_plain = sq_scene(True)
check(sq_plain["reads"] == sq_off["reads"] and sq_plain["hints"] == sq_off["hints"],
      f"split quiet: switch on, a plain client (no sq): the same reads and hints ({len(sq_plain['reads'])} vs {len(sq_off['reads'])} reads)")
check(sq_plain["counts"]["sq_settled"] == 0 and sq_plain["counts"]["sq_lanes_skipped"] == 0, "split quiet: ... nothing settled, nothing skipped")
sq_cap = sq_scene(False, {"sq": 1})
check(sq_cap["reads"] == sq_off["reads"] and sq_cap["hints"] == sq_off["hints"],
      "split quiet: switch off, a client saying sq: the same reads and hints")

# 2. An sq client, the switch on: settled after two hints; then read and hinted only in the windows, further apart.
sq_on = sq_scene(True, {"sq": 1})
c = sq_on["counts"]
first_q = next((st for st, s in sq_on["states"] if s and s[0] == 1), None)
check(first_q is not None and first_q < 80 and c["sq_settled"] == 1,
      f"split quiet: the side settles once it was hinted twice (step {first_q}, {c})")
check(len(sq_on["reads"]) < len(sq_off["reads"]) * 0.45 and len(sq_on["hints"]) < len(sq_off["hints"]) * 0.45,
      f"split quiet: far fewer reads of its lanes and hints ({len(sq_off['reads'])} -> {len(sq_on['reads'])} reads, "
      f"{len(sq_off['hints'])} -> {len(sq_on['hints'])} hints)")
check(c["sq_windows"] >= 3 and c["sq_v_ok"] >= 3 and c["sq_v_miss"] == 0 and c["sq_unsettled"] == 0,
      f"split quiet: verified in windows, each right ({c})")
ks = [s[2] for _, s in sq_on["states"] if s]
check(max(ks) >= 3 and ks == sorted(ks), f"split quiet: each window right doubles the interval to the next (doublings {sorted(set(ks))})")
# (a window tells each crossing it sees as a hint of the crossing's own tick, beside the step's own hints)
cross_ticks = {t for t, _, _ in sq_on["sp"].crossings}
own_tick = [r for _, r in sq_on["hints"] if r[2] in cross_ticks]
check(c["sq_hints"] >= 6 and len(own_tick) >= c["sq_hints"],
      f"split quiet: a window tells each crossing it sees with the crossing's own tick ({c['sq_hints']} told, "
      f"{len(own_tick)} hints carry a crossing's tick)")
check(c["sq_lanes_skipped"] > 500, f"split quiet: its lanes passed over while settled ({c})")
print(f"  split quiet: the splitter's sl reads {len(sq_off['reads'])} -> {len(sq_on['reads'])}, hints {len(sq_off['hints'])} -> "
      f"{len(sq_on['hints'])}; windows {c['sq_windows']}, per-tick lane reads in them {c['sq_reads']}, crossings seen {c['sq_crossings']}")


# 3. A miss: every crossing into output 5 while 7 stands empty. Back on hints, held, then settled and missed again.
def sq_same(sp):
    sp.same = True


sq_miss = sq_scene(True, {"sq": 1}, events={300: sq_same})
c = sq_miss["counts"]
check(c["sq_v_miss"] >= 1 and c["sq_un_miss"] >= 1, f"split quiet: two crossings running into one output with the other empty: a miss ({c})")
after = [s for st, s in sq_miss["states"] if st > 300 and s]
check(any(s[0] == 0 and s[4] > 0 for s in after), f"split quiet: ... the side back on hints and held")
check(len([1 for t, r in sq_miss["hints"]]) > len(sq_on["hints"]), "split quiet: ... hinted again while it is not settled")


# 4. An output priority: taught again, never settled. A filter: taught again, settled again.
def sq_prio(sp):
    sp.e.splitter_output_priority = "left"
    F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp.e, "destination": sp.e}))


def sq_filter(sp):
    sp.e.splitter_filter = lua.table_from({"name": "iron-plate"})
    F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp.e, "destination": sp.e}))


sq_pr = sq_scene(True, {"sq": 1}, n=900, events={300: sq_prio})
c = sq_pr["counts"]
check(c["sq_un_set"] == 1 and c["sq_outprio"] >= 1 and sq_pr["states"][-1][1][0] == 0,
      f"split quiet: an output priority set: the side taught again and never settled ({c}, {sq_pr['states'][-1]})")
sq_fl = sq_scene(True, {"sq": 1}, n=900, events={300: sq_filter})
c = sq_fl["counts"]
check(c["sq_un_set"] == 1 and c["sq_settled"] == 2 and sq_fl["states"][-1][1][0] == 1,
      f"split quiet: a filter set: taught again, then settled again ({c}, {sq_fl['states'][-1]})")


# 5. The client's bre for a settled lane: back on hints.
def sq_bre(sp):
    send({"t": "bre", "l": [sp.u * 8 + 5]})


sq_br = sq_scene(True, {"sq": 1}, n=700, events={300: sq_bre})
c = sq_br["counts"]
check(c["sq_miss_bre"] == 1 and c["sq_un_bre"] == 1, f"split quiet: the client asking for a settled side's lane again puts it back on hints ({c})")

# 6. The governor's pressure at split_p or more: no window opened, the side stays unread.
sq_hi = sq_scene(True, {"sq": 1}, n=900, pin=(150, 9))
c = sq_hi["counts"]
check(c["sq_settled"] == 1 and c["sq_skip_pressure"] >= 1 and c["sq_windows"] <= 1 and sq_hi["states"][-1][1][0] == 1,
      f"split quiet: the pressure at split_p or more: no verification started, the side still settled ({c})")

# 6b. The splitters' last-set ticks (storage.f3d_sq_cfg): none kept with the switch off however often a splitter is
# set; with it on, an entry goes with its splitter, and the whole table goes when the switch is turned off.
def sq_cfg(u):
    n = lua.eval("function(u) local c = storage.f3d_sq_cfg if c == nil then return -1 end "
                 "local n = 0 for _ in pairs(c) do n = n + 1 end return n * 100000000 + (c[u] or 0) end")(u)
    n = int(n)
    return (-1, 0) if n < 0 else (n // 100000000, n % 100000000)


sq_cf = sq_scene(False, {"sq": 1}, n=400, events={100: sq_filter, 200: sq_prio, 300: sq_filter})
check(sq_cf["counts"]["sq_settled"] == 0 and sq_cfg(sq_cf["sp"].u) == (-1, 0),
      f"split quiet: switch off, a splitter set three times: no last-set ticks kept in storage ({sq_cfg(sq_cf['sp'].u)})")
sq_cn = sq_scene(True, {"sq": 1}, n=400, events={100: sq_filter})
sq_cn_at = sq_cfg(sq_cn["sp"].u)
F["raise"]("script_raised_destroy", lua.table_from({"entity": sq_cn["sp"].e}))
tick(1)
sq_cn_gone = sq_cfg(sq_cn["sp"].u)
F.take_sent()
check(sq_cn_at[0] == 1 and sq_cn_at[1] > 0 and sq_cn_gone == (-1, 0),
      f"split quiet: switch on, a splitter set: its last-set tick kept ({sq_cn_at}), and gone with the splitter ({sq_cn_gone})")
sq_co = sq_scene(True, {"sq": 1}, n=200, events={100: sq_filter})
sq_co_at = sq_cfg(sq_co["sp"].u)
sq_opt("split_quiet off")
tick(1)
sq_co_off = sq_cfg(sq_co["sp"].u)
F.take_sent()
check(sq_co_at[0] == 1 and sq_co_off == (-1, 0),
      f"split quiet: the switch turned off: the last-set ticks dropped ({sq_co_at} -> {sq_co_off})")

# 7. Two peers: the joiner's storage stays the host's.
fresh_world()
sq_raw_next, sq_raw_pairs = g.next, g.pairs
sq_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(sq_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
sq_control = str(MOD / "control.lua")
sq_a = g.F_load_peer(sq_control)
sq_handlers0 = F.handlers
F.handlers = sq_a.handlers
sq_a.on_load()
sq_mp_was = F.multiplayer
F.multiplayer = True
sq_port2 = CLIENT_PORT + 49
sq_h1 = {**SQ_HELLO, "sid": "splitq-one", "sq": 1}
sq_h2 = {**SQ_HELLO, "sid": "splitq-two"}
sq_peers = [sq_a]


def sq_all(fn):
    if len(sq_peers) == 1:
        fn()
        return
    for p in sq_peers:
        g.storage = p.storage
        fn()
        p.storage = g.storage
    g.storage = sq_peers[0].storage


def sq_pkt(msg, port=CLIENT_PORT):
    if len(sq_peers) == 1:
        send(msg) if port == CLIENT_PORT else send(msg, port=port)
    else:
        g.F_two_packet(sq_peers[0], sq_peers[1], json.dumps(msg), port)


send({"t": "bye"})
tick(1)
take()
for o in ("split_learn off", "split_quiet on", "split_verify 60", "split_verify_max 480", "split_hold 200"):
    sq_all(lambda o=o: sq_opt(o))
send({**sq_h1, "w": 0})
send({"t": "focus", "x": fixed(SQ_X), "y": fixed(SQ_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**sq_h2, "w": 0}, port=sq_port2)
send({"t": "focus", "x": fixed(SQ_X + 2), "y": fixed(SQ_Y + 2), "r": 48}, port=sq_port2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=sq_port2)
QSplit.uid = 46000
sq_sp = QSplit(SQ_X, SQ_Y)
sq_first, sq_what, sq_pin = None, "before the joiner", None
for step in range(1500):
    now = int(g.game.tick) + 1
    if step == 40:
        F.take_sent()
        sq_b = g.F_load_peer(sq_control)
        sq_a.storage = g.storage
        sq_b.storage = g.F_deep_copy(g.storage)
        sq_b.on_load()
        sq_peers.append(sq_b)
        sq_what = "settling and the first windows"
    elif step == 500:
        sq_what = "a miss (every crossing into one output)"
        sq_sp.same = True
    elif step == 700:
        sq_what = "by the rule again"
        sq_sp.same = False
    elif step == 900:
        sq_what = "the pressure high"
        sq_pin = 9
    elif step == 1040:
        sq_what = "the pressure low, a filter set"
        sq_pin = 1
        sq_sp.e.splitter_filter = lua.table_from({"name": "iron-plate"})
        for p in sq_peers:
            g.storage = p.storage
            F.handlers = p.handlers
            F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sq_sp.e, "destination": sq_sp.e}))
            p.storage = g.storage
        g.storage = sq_a.storage
        F.handlers = sq_a.handlers
    elif step == 1200:
        sq_what = "the client's bre, the switch off"
        sq_pin = None
        sq_pkt({"t": "bre", "l": [sq_sp.u * 8 + 5]})
    elif step == 1260:
        sq_all(lambda: sq_opt("split_quiet off"))
    elif step == 1340:
        sq_what = "the switch on again"
        sq_all(lambda: sq_opt("split_quiet on"))
    if sq_pin is not None:
        sq_all(lambda: lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                                   "last_rep = game.tick, since = game.tick }" % sq_pin))
    sq_sp.step(now)
    if now % 100 == 0:
        sq_pkt(sq_h1)
        sq_pkt(sq_h2, sq_port2)
    if len(sq_peers) == 1:
        tick(1)
    else:
        g.F_two_tick(sq_peers[0], sq_peers[1])
        if step % 5 == 4 or step == 1499:
            a_text, b_text = g.F_flatten(sq_a.storage), g.F_flatten(sq_b.storage)
            if a_text != b_text:
                a_l, b_l = set(a_text.split("\n")), set(b_text.split("\n"))
                sq_first = (f"during '{sq_what}', tick {int(g.game.tick)}: only in the host {sorted(a_l - b_l)[:6]}; "
                            f"only in the joiner {sorted(b_l - a_l)[:6]}")
                break
F.take_sent()
check(sq_first is None,
      f"two peers, split quiet: a joiner's storage stays identical to the host's over 1,460 ticks with split_quiet on, a client saying sq "
      f"and a plain one, settling, windows, a miss, the pressure high and low, a filter set, a bre, the switch off and on: {sq_first}")
sq_w = [int(p.loaded["scripts.belt_sim"].counts.sq_windows or 0) for p in (sq_a, sq_b)]
check(min(sq_w) >= 2, f"two peers, split quiet: both peers ran verifications ({sq_w})")

g.F_two_packet(sq_a, sq_b, json.dumps({"t": "bye"}), sq_port2)
g.F_two_tick(sq_a, sq_b)
F.take_sent()
sq_peers[:] = [sq_a]
g.storage = sq_a.storage
F.handlers = sq_handlers0
g.next, g.pairs = sq_raw_next, sq_raw_pairs
F.on_load()
for name in ("split_learn", "split_quiet", "split_verify", "split_verify_max", "split_hold"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.multiplayer = sq_mp_was
F.take_sent()

# V2 split_learn checks (default ON): sxp=1 without sq=1 settles ST_TRICKLE (state 5) and ST_PRIO_SAT (state 4),
# skips 48-tick sq_windows in favor of lightweight checkpoints, catches alternation misses, and wakes on bre.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
sq_opt("split_learn on")
sq_opt("split_quiet on")
sq_opt("split_verify 48")
sq_opt("split_verify_max 480")
h_learn = {"t": "hello", "v": 1, "sid": "split-learn", "w": 0, "z": 0, "bl": 1, "bs": 1, "sxp": 1}
send(h_learn)
send({"t": "focus", "x": fixed(SQ_X), "y": fixed(SQ_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
QSplit.uid = 47000
sp_l = QSplit(SQ_X, SQ_Y)
bsm_l = g.package.loaded["scripts.belt_sim"]
c_l0 = {k: int(bsm_l.counts[k] or 0) for k in ("sq_windows", "sq_cp_checks", "sq_v_ok", "sq_v_miss", "sq_settled")}
learn_states = []
for step in range(420):
    now = int(g.game.tick) + 1
    sp_l.step(now)
    if now % 100 == 0:
        send({**h_learn, "w": 1})
    tick(1)
    F.take_sent()
    if step in (120, 360):
        st_v = lua.eval("function(u) local s = storage.f3d.bs.belts[u].sq[1] return {s and s.st or -1, s and s.k or 0, s and s.iv or 0} end")(sp_l.u)
        learn_states.append([int(st_v[1]), int(st_v[2]), int(st_v[3])])
check(learn_states[0][0] == 5 and int(bsm_l.counts.sq_windows or 0) == c_l0["sq_windows"]
      and int(bsm_l.counts.sq_cp_checks or 0) > c_l0["sq_cp_checks"] and learn_states[-1][1] >= 1,
      f"split_learn ST_TRICKLE settles without sq_windows and runs lightweight checkpoints: states={learn_states}, counts={(int(bsm_l.counts.sq_windows or 0), int(bsm_l.counts.sq_cp_checks or 0))}")
sp_l.same = True
for _ in range(520):
    now = int(g.game.tick) + 1
    sp_l.step(now)
    if now % 100 == 0:
        send({**h_learn, "w": 1})
    tick(1)
    F.take_sent()
check(int(bsm_l.counts.sq_v_miss or 0) > c_l0["sq_v_miss"],
      f"split_learn ST_TRICKLE catches sp.same miss: miss {c_l0['sq_v_miss']} -> {int(bsm_l.counts.sq_v_miss or 0)}")

# Priority & filter learning into STEADY_PRIO_SAT (state 4) + bre immediate wake to UNCERTAIN (state 6).
sp_l.same = False
sp_l.e.splitter_filter = lua.table_from({"name": "iron-plate"})
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp_l.e, "destination": sp_l.e}))
for _ in range(180):
    now = int(g.game.tick) + 1
    sp_l.step(now)
    if now % 100 == 0:
        send({**h_learn, "w": 1})
    tick(1)
    F.take_sent()
prio_st = int(lua.eval("function(a1) local s = storage.f3d.bs.belts[a1].sq[1]; return s and s.st or -1 end")(sp_l.u))
check(prio_st == 4, f"split_learn filter settles into ST_PRIO_SAT (state 4), got {prio_st}")
send({"t": "bre", "l": [sp_l.u * 8 + 5]})
tick(1)
F.take_sent()
woke_st = int(lua.eval("function(a1) local s = storage.f3d.bs.belts[a1].sq[1]; return s and s.st or -1 end")(sp_l.u))
check(woke_st == 6, f"split_learn bre wakes ST_PRIO_SAT immediately to ST_UNCERTAIN (6), got {woke_st}")
for name in ("split_learn", "split_quiet", "split_verify", "split_verify_max", "split_hold"):
    sq_opt(name + " default")
