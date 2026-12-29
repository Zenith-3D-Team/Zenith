# Bridge test slice 83_belt_playback.py
# Belt playback (`/f3d-bs playback`, belt_playback.lua): for a client whose hello says `pb`, every lane near the focus is
# read whole every 6 ticks, a share each tick, and one `pb` goes every tick. One small world: a line of belts through a
# splitter (its own lines) and an underground, a belt feeding it from the side, a standing line and a short one. Checked:
#   - every lane's reading as the client puts it together is the game's own lane at that tick, items' kinds too;
#   - a message every tick, empty on a quiet one; a lane's first reading listed twice, also when it is empty;
#   - one lost message is healed at the next reading, two in a row by the refresh (at most 10 readings);
#   - one phase along a joined line, a new one past a splitter, the same for a lane as long as it stays;
#   - a belt removed (with and without an event) is said in `d` twice; one built joins at once;
#   - the client's rate level: fewer lanes at 1, off (`on` 0 on 3 ticks) from 2 on; back a level at a time, each after 120
#     calm ticks; with one player (its own Hold 60) and with two (their floor, the governor's pressure);
#   - the cap, and standing at a tile's edge without lanes coming and going;
#   - switch off, or a client without `pb`: every datagram byte for byte as without this module;
#   - another force's belts are never read or told, one that changes to it leaves in `d` for good; its own come back;
#     with one force every datagram is as without the test of forces;
#   - Belt v2 takes playback's readings of the tick instead of asking again;
#   - a peer that joined from a save sends the same bytes and keeps the same storage; binary and JSON say the same.

PB_X, PB_Y = 7000.5, 7000.5
PB_HELLO = {"t": "hello", "v": 1, "sid": "play", "w": 1, "z": 0, "bl": 1, "bs": 1}
PB_LANES = """function(units)
  local out = {}
  for _, e in ipairs(units) do
    if e.valid then
      for i = 1, e.get_max_transport_line_index() do
        local s = {}
        for _, it in ipairs(e.get_transport_line(i).get_detailed_contents()) do
          s[#s + 1] = (it.unique_id % 4294967296) .. ":" .. math.floor(it.position * 256 + 0.5) .. ":" .. it.stack.name .. ":" .. it.stack.count
            .. ":" .. it.stack.quality.name
        end
        out[#out + 1] = string.format("%d=%s", e.unit_number * 8 + i, table.concat(s, ","))
      end
    end
  end
  return table.concat(out, ";")
end"""


def pb_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


class PbWorld:
    """The belts and what moves on them. `flow`: lines of belts whose lane 1 and 2 items run on at 8/256 tile a tick."""

    def __init__(self, seed=0):
        self.uid = 4294967296 * 3 + 70000 + seed  # (over 32 bits: the message has them mod 2^32)
        self.all, self.flows = [], []
        s = lambda name, dx, dy, d, **kw: self.add(spawn(name, PB_X + dx, PB_Y + dy, force="player", direction=d, **kw))
        # An eastward line, a splitter in it (its input on the left half), on past it, an underground at its end.
        self.row = [s("transport-belt", x, 0, 4) for x in range(-8, 0)]
        self.split = s("splitter", 0, 0.5, 4, lines=8)
        self.tail = [s("transport-belt", x, 0, 4) for x in range(1, 5)]
        self.ug_in, self.ug_out = s("underground-belt", 5, 0, 4, type="input"), s("underground-belt", 8, 0, 4, type="output")
        F.pair_undergrounds(self.ug_in, self.ug_out)
        self.end = s("transport-belt", 9, 0, 4)
        chain = self.row + [self.split] + self.tail + [self.ug_in]
        for a, b in zip(chain, chain[1:]):
            F.link_belts(a, b)
        F.link_belts(self.ug_out, self.end)
        # From the side into the row's third belt, and a line that stands, full.
        self.side = [s("transport-belt", -6, y, 0) for y in (3, 2, 1)]
        for a, b in zip(self.side, self.side[1:] + [self.row[2]]):
            F.link_belts(a, b)
        self.still = [s("transport-belt", x, -4, 4) for x in range(-5, 5)]
        for a, b in zip(self.still, self.still[1:]):
            F.link_belts(a, b)
        for e in self.still:
            for ln in (1, 2):
                for k in range(4):
                    self.put(e, ln, k * 0.25, "copper-plate")
        self.flows = [(self.row, []), (self.tail, []), (self.side, [])]

    def add(self, e):
        self.all.append(e)
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        return e

    def put(self, e, ln, pos, name="iron-plate", quality=None, n=None):
        self.uid += 1
        F.put_on_belt(e, ln, name, pos, self.uid, None, quality, n)
        return self.uid

    def step(self, now):
        for belts, items in self.flows:
            if not all(b.valid for b in belts):
                continue
            for it in items:
                old = it[1]
                it[1] -= getattr(self, "speed", 8)
                a, b = belts[len(belts) - 1 - old // 256], belts[len(belts) - 1 - max(0, it[1]) // 256]
                if it[1] < 0 or a.unit_number != b.unit_number:
                    F.take_from_belt(a, it[2], it[0])
                    if it[1] >= 0:
                        F.put_on_belt(b, it[2], it[3], (it[1] % 256) / 256, it[0], None, it[4], it[5])
                else:
                    F.move_on_belt(a, it[2], it[0], (it[1] % 256) / 256)
            items[:] = [it for it in items if it[1] >= 0]
            if now % 13 == 0:
                s = len(belts) * 256 - 8
                name, q, n = ("iron-plate", None, 1) if now % 3 else ("copper-plate", "rare", 3)
                items.append([self.put(belts[0], 1 + now % 2, (s % 256) / 256, name, q, n), s, 1 + now % 2, name, q, n])

    def lanes(self):
        """{lane key: [(uid, place, name, stack, quality)]} as the game has it now."""
        out = {}
        for rec in pb_lanes_lua(lua.table_from([e for e in self.all])).split(";"):
            key, _, rest = rec.partition("=")
            out[int(key)] = [(int(a), int(b), c, int(d), q) for a, b, c, d, q in (it.split(":") for it in rest.split(",") if it)]
        return out


class PbClient:
    """What a client knows from the messages it got: lanes (places as last listed), the ticks they were read on, kinds."""

    def __init__(self):
        self.lanes, self.phase, self.kinds, self.qual, self.first, self.on = {}, {}, {}, {}, {}, 0
        self.gone = []

    def take(self, m):
        self.on = m["on"]
        if not m["on"]:
            self.lanes, self.phase = {}, {}
            return
        for key in m["d"]:
            self.gone.append((m["k"], key))
            self.lanes.pop(key, None)
            self.phase.pop(key, None)
        qu = dict(zip(m.get("qu", [])[::2], m.get("qu", [])[1::2]))
        for i in range(0, len(m["n"]), 3):
            uid, item, stack = m["n"][i:i + 3]
            self.kinds[uid] = (item, stack, qu.get(uid, "normal"))
        for key, items in protocol.pb_lanes(m["l"]):
            ph = m["k"] % m["e"]
            if key in self.phase and self.phase[key] != ph:
                check(False, f"playback: lane {key} changed its phase {self.phase[key]} -> {ph}")
            self.phase[key] = ph
            self.lanes[key] = items
            self.first.setdefault(key, []).append(m["k"])

    def wrong(self, now, truth, e=6, kinds=True):
        """The lanes read on tick `now` that the client has otherwise than the game."""
        ids = g.package.loaded["scripts.registry"].item_id
        bad = []
        for key, ph in self.phase.items():
            if now % e != ph:
                continue
            want = truth.get(key)
            have = self.lanes[key]
            if want is None or [(u, p) for u, p, *_ in want] != have:
                bad.append((key, have, want))
            elif kinds and any(self.kinds.get(u) != (int(ids(name)), min(4, n), q) for u, _, name, n, q in want):
                bad.append((key, "kinds", [(self.kinds.get(w[0]), w) for w in want]))
        return bad


pb_lanes_lua = None


class PbRun:
    """A fresh world with a client; go(n) runs ticks, `lose(tick)` says which messages the client never gets."""

    def __init__(self, on=True, hello=None, binary=True, opts=(), r=48, vr=40, start=True, raw=False):
        global pb_lanes_lua
        fresh_world()
        pb_lanes_lua = lua.eval(PB_LANES)
        g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
        g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
        if on:
            pb_opt("playback on")
        for o in opts:
            pb_opt(o)
        self.w = PbWorld()
        self.c = PbClient()
        self.hello = {**PB_HELLO, **({"pb": 1} if hello is None else hello), **({"bin": protocol.WIRE_VERSION} if binary else {})}
        self.binary, self.msgs, self.raw, self.keep = binary, [], [], raw
        self.sizes = []  # after each tick: the lanes the client knows, None with no message on it
        self.lose = lambda t: False
        self.at = (PB_X, PB_Y)
        self.vr = vr
        self.r = r
        self.send_raw({**self.hello, "w": 0})
        self.focus()
        self.send_raw({"t": "bfar", "r": 0, "n": 48, "m": 0})
        if start:
            self.go(150)

    def send_raw(self, msg):
        F.packet(json.dumps(msg), CLIENT_PORT)

    def focus(self, x=None, y=None):
        self.at = (self.at[0] if x is None else x, self.at[1] if y is None else y)
        self.send_raw({"t": "focus", "x": fixed(self.at[0]), "y": fixed(self.at[1]), "r": self.r, "vr": self.vr})

    def rate(self, level):
        self.send_raw({"t": "rate", "l": level})

    def counts(self, name):
        return int(g.package.loaded["scripts.belt_sim"].counts[name] or 0)

    def go(self, n, verify=False, each=None):
        """Runs n ticks; the lanes wrong on each (verify) as [(tick, wrong)]."""
        bad = []
        for _ in range(n):
            now = int(g.game.tick) + 1
            self.w.step(now)
            if each:
                each(now)
            if now % 100 == 0:
                self.send_raw(self.hello)
            tick(1)
            if self.keep:
                items = list(F.take_sent().values())
                self.raw.append([(int(i[1]), sent_data(i)) for i in items])
                got = [m for i in items for m in protocol.split_datagram(sent_data(i))]
            else:
                got = take()
            pbs = of_type(got, "pb")
            self.msgs.append((now, pbs))
            for m in pbs:
                if not self.lose(now):
                    self.c.take(m)
            self.sizes.append(len(self.c.phase) if pbs else None)
            if verify:
                wrong = self.c.wrong(now, self.w.lanes())
                if wrong:
                    bad.append((now, wrong))
        return bad


# --- It says what the game has ---------------------------------------------------------------------------------------
pb_first = PbRun()
bad = pb_first.go(400, verify=True)
check(bad == [], f"playback: each lane as read is the game's own at that tick, kinds, stacks and qualities too: {bad[:1]}")
want_lanes = 2 * (8 + 4 + 1 + 3 + 10) + 8 + 4 + 4
check(len(pb_first.c.phase) == want_lanes, f"playback: every lane in view is read ({len(pb_first.c.phase)} of {want_lanes})")
check(pb_first.counts("pb_errors") == 0, "playback: no lane failed to read")
check(any(q != "normal" for _, _, q in pb_first.c.kinds.values()), "playback: qualities told")
pb_ticks = [(t, len(m)) for t, m in pb_first.msgs if t > pb_first.msgs[0][0] + 5]
check(all(n == 1 for _, n in pb_ticks), f"playback: one message every tick: {[x for x in pb_ticks if x[1] != 1][:5]}")
check(all(m["k"] == t and m["on"] == 1 for t, ms in pb_first.msgs[5:] for m in ms), "playback: k is the tick read")
if BINARY:
    check(protocol.KIND_PB in binary_kinds, "playback: sent as kind 24")
check(pb_first.counts("pb_saved") > 0, "playback: Belt v2 takes a lane read this tick from playback")

# (A lane's first reading twice, 6 ticks apart, empty lanes too.)
once = {k: v[:2] for k, v in pb_first.c.first.items() if len(v) < 2 or v[1] - v[0] != 6}
check(once == {}, f"playback: a lane's first reading is listed twice: {dict(list(once.items())[:3])}")
check(any(not items for items in pb_first.c.lanes.values()), "playback: (some lanes are empty)")
# (Every lane again within 10 readings.)
seen = {}
gaps = 0
for t, ms in pb_first.msgs:
    for m in ms:
        for key, _ in protocol.pb_lanes(m["l"]):
            gaps = max(gaps, t - seen.get(key, t))
            seen[key] = t
check(gaps <= 60, f"playback: every lane listed again within 10 readings (longest gap {gaps} ticks)")


# --- One phase along a joined line -----------------------------------------------------------------------------------
def pb_phases(run, belts, ln):
    return {run.c.phase.get(int(b.unit_number) * 8 + ln) for b in belts}


for ln in (1, 2):
    row = pb_phases(pb_first, pb_first.w.row, ln)
    into = run_in = pb_first.c.phase.get(int(pb_first.w.split.unit_number) * 8 + ln)
    check(len(row) == 1 and row == {into}, f"playback: lane {ln} of a row and the splitter's input it runs into share a phase: {row} {into}")
    tail = pb_phases(pb_first, pb_first.w.tail + [pb_first.w.ug_in, pb_first.w.ug_out, pb_first.w.end], ln)
    tail |= {pb_first.c.phase.get(int(pb_first.w.ug_in.unit_number) * 8 + ln + 2)}
    out_ = pb_first.c.phase.get(int(pb_first.w.split.unit_number) * 8 + ln + 4)
    check(len(tail) == 1 and tail == {out_}, f"playback: the splitter's output {ln} and the line past it, through an underground: {tail} {out_}")
side = pb_phases(pb_first, pb_first.w.side, 1) | pb_phases(pb_first, pb_first.w.side, 2)
check(len(side) == 1 and side <= pb_phases(pb_first, pb_first.w.row, 1) | pb_phases(pb_first, pb_first.w.row, 2),
      f"playback: both lanes of a belt from the side go with the lane they run into: {side}")
load = [sum(1 for p in pb_first.c.phase.values() if p == q) for q in range(6)]
check(all(load), f"playback: lines spread over the 6 ticks: {load}")


# --- Lost messages ---------------------------------------------------------------------------------------------------
def pb_loss(lost):
    run = pb_first
    t0 = int(g.game.tick) + 1
    run.lose = lambda t: t - t0 in lost
    out = [t - t0 for t, _ in run.go(140, verify=True)]
    run.lose = lambda t: False
    return out


one = [pb_loss({30 + d}) for d in range(6)]
check(any(one) and all(w in ([], [30 + d]) for d, w in enumerate(one)),
      f"playback: a lane whose message was lost is right again at its next reading (lost 30 .. 35, wrong at {one})")
burst = pb_loss(set(range(30, 36)))
check(burst and min(burst) >= 30 and max(burst) <= 35, f"playback: six ticks lost, each lane once: right at the next reading ({burst})")
two = pb_loss({30, 36})
check(two and max(two) <= 30 + 66 and 36 in two, f"playback: two readings in a row lost: right within the refresh ({two})")

# --- Quiet -----------------------------------------------------------------------------------------------------------
pb_first.w.flows = []
pb_first.go(80)
n0 = len(pb_first.msgs)
pb_first.go(60)
quiet = [ms[0] for _, ms in pb_first.msgs[n0:] if len(ms) == 1]
check(len(quiet) == 60, f"playback: nothing moves, a message every tick all the same ({len(quiet)})")
listed = [len(protocol.pb_lanes(m["l"])) for m in quiet]
check(sum(listed) == want_lanes, f"playback: at rest each lane once in 10 readings, no more ({sum(listed)} of {want_lanes} lanes)")
check(max(listed) <= 6, f"playback: the refresh spread out: {listed}")

# --- A stack's size, a belt removed, one built -------------------------------------------------------------------------
st_e = pb_first.w.still[3]
st_uid = pb_first.w.lanes()[int(st_e.unit_number) * 8 + 1][0][0]
F.set_stack_count(st_e, 1, st_uid + 4294967296 * 3, 3)
pb_first.go(66)
check(pb_first.c.kinds[st_uid][1] == 3, f"playback: a stack that changed its size on the belt is told on the refresh: {pb_first.c.kinds[st_uid]}")

for how in ("event", "none"):
    e = pb_first.w.still[9 if how == "event" else 8]
    unit = int(e.unit_number)
    pb_first.c.gone = []
    if how == "event":
        F["raise"]("script_raised_destroy", lua.table_from({"entity": e}))
    e.destroy()
    pb_first.go(20)
    said = sorted(pb_first.c.gone)
    check(sorted(k for _, k in said) == [unit * 8 + 1] * 2 + [unit * 8 + 2] * 2
          and all(b[0] - a[0] == 6 for a, b in zip(said, said[1:]) if a[1] == b[1]),
          f"playback: a belt removed ({how}): each lane in d twice, 6 ticks apart: {said}")
    check(pb_first.go(30, verify=True) == [], f"playback: a belt removed ({how}): the rest reads on")
new = pb_first.w.add(spawn("transport-belt", PB_X + 4, PB_Y - 4, force="player", direction=4))
pb_first.w.put(new, 1, 0.5)
t0 = int(g.game.tick)
pb_first.go(12)
seen_new = pb_first.c.first.get(int(new.unit_number) * 8 + 1, [0])[0]
check(0 < seen_new - t0 <= 9, f"playback: a belt built is read at once ({seen_new - t0} ticks)")

# --- The rate level: one player ---------------------------------------------------------------------------------------
pb_first.rate(2)
n0 = len(pb_first.msgs)
pb_first.go(50)
stop = [(i, m["on"], len(m["n"]) + len(m["l"]) + len(m["d"])) for i, (_, ms) in enumerate(pb_first.msgs[n0:]) for m in ms]
check(stop == [(0, 0, 0), (1, 0, 0), (2, 0, 0)], f"playback: rate level 2: on 0 on 3 ticks, then nothing: {stop}")
check(g.storage.f3d.bs.pb is None, "playback: stopped: nothing kept")
pb_first.rate(1)
n0 = len(pb_first.msgs)
pb_first.go(200)
back = [i for i, (_, ms) in enumerate(pb_first.msgs[n0:]) if ms]
check(back and back[0] == 119 and len(back) == 200 - 119, f"playback: back after 120 calm ticks: {back[:3]}")
check(pb_first.go(60, verify=True) == [] and len(pb_first.c.phase) > 40, "playback: and right again")
pb_opt("playback off")
n0 = len(pb_first.msgs)
pb_first.go(20)
check([m["on"] for _, ms in pb_first.msgs[n0:] for m in ms] == [0, 0, 0], "playback: switched off: on 0 on 3 ticks")
check(all(g.storage.f3d[k] is None for k in ("pb_live", "pb_stop", "pb_hold", "pb_level")) and g.storage.f3d.bs.pb is None,
      "playback: switched off: nothing left in storage")


PB_FEW = ("playback_lanes 40", "playback_lanes_1 20")
pb_lv = PbRun(opts=PB_FEW)
full = dict(pb_lv.c.phase)
check(36 <= len(full) <= 40, f"playback: level 0: playback_lanes ({len(full)} of 40)")
pb_lv.c.gone, n0 = [], len(pb_lv.msgs)
pb_lv.rate(1)
bad = pb_lv.go(60, verify=True)
few = dict(pb_lv.c.phase)
check(bad == [] and 16 <= len(few) <= 20 and few.items() <= full.items(),
      f"playback: level 1: playback_lanes_1, of those it had, on the ticks they had, all right: {len(few)} of 20 {bad[:1]}")
check(all(len(ms) == 1 and ms[0]["on"] == 1 for _, ms in pb_lv.msgs[n0:]), "playback: fewer lanes: it doesn't stop, a message every tick")
said = sorted((k, t) for t, k in pb_lv.c.gone)
check(sorted({k for k, _ in said}) == sorted(full.keys() - few.keys()) and len(said) == 2 * (len(full) - len(few))
      and all(b[1] - a[1] == 6 for a, b in zip(said[::2], said[1::2])), "playback: fewer lanes: each that leaves is in d twice, 6 ticks apart")
at_ = {int(e.unit_number): max(-(-abs(float(e.position.x) - PB_X) // 1.78), abs(float(e.position.y) - PB_Y)) for e in pb_lv.w.all}
ring_ = lambda keys: [at_[(k - 1) // 8] for k in keys]
check(max(ring_(few)) <= min(ring_(full.keys() - few.keys())) + 3, f"playback: fewer lanes: the furthest leave ({max(ring_(few))}, {min(ring_(full.keys() - few.keys()))})")

# (Back: only after 120 calm ticks, and not at all while the level goes up and down.)
n0 = len(pb_lv.sizes)
pb_lv.rate(0)
pb_lv.go(119)
check(pb_lv.sizes[n0:] == [len(few)] * 119, "playback: level 0 again: 119 ticks on, still as at 1")
bad = pb_lv.go(60, verify=True)
check(bad == [] and len(pb_lv.c.phase) == len(full) and few.items() <= pb_lv.c.phase.items(),
      f"playback: and then as many as before, right, those it kept on their ticks: {len(pb_lv.c.phase)} {bad[:1]}")


def pb_flip(low, high, every=60):
    """The level up and down for 10 minutes' worth of a restless Hold 60, in short."""
    out = len(pb_lv.sizes), len(pb_lv.c.gone)
    for step in range(12):
        pb_lv.rate(low if step % 2 else high)
        pb_lv.go(every)
    return pb_lv.sizes[out[0]:], pb_lv.c.gone[out[1]:]


sizes, gone_ = pb_flip(0, 1)
check(set(sizes[60:]) == {len(few)} and len({k for _, k in gone_}) == len(full) - len(few) and len(gone_) == 2 * (len(full) - len(few)),
      f"playback: between 0 and 1 every second: fewer lanes once, then none comes or goes: {sorted(set(sizes[60:]))}")
pb_lv.rate(0)
pb_lv.go(200)
sizes, _ = pb_flip(0, 2)
check(sizes[:3] == [0, 0, 0] and set(sizes[3:]) == {None}, f"playback: between 0 and 2 every second: off once, not a message after: {set(sizes[3:])}")
n0 = len(pb_lv.sizes)
pb_lv.rate(3)
pb_lv.go(30)
pb_lv.rate(0)
pb_lv.go(119)
check(set(pb_lv.sizes[n0:]) == {None}, "playback: level 3 is off as 2 is, and off for 119 calm ticks")
bad = pb_lv.go(119, verify=True)
check(bad == [] and max(pb_lv.sizes[-119:]) == len(pb_lv.c.phase) <= 20 and pb_lv.sizes[-119] is not None, f"playback: then level 1's lanes: {len(pb_lv.c.phase)} {bad[:1]}")
bad = pb_lv.go(60, verify=True)
check(bad == [] and len(pb_lv.c.phase) >= 36, f"playback: and 120 calm ticks later all of them: {len(pb_lv.c.phase)} {bad[:1]}")

# (The numbers are options: the same at every level is as if there were none, and a higher level never gets more.)
pb_opt("playback_lanes_1 40")
pb_opt("playback_lanes_2 40")
pb_lv.c.gone, n0 = [], len(pb_lv.sizes)
pb_lv.rate(3)
pb_lv.go(60)
check(pb_lv.c.gone == [] and len(set(pb_lv.sizes[n0:])) == 1, "playback: playback_lanes_1 and _2 as playback_lanes: the level changes nothing")
pb_opt("playback_lanes 12")
pb_lv.go(60)
check(len(pb_lv.c.phase) <= 12, f"playback: never more lanes at a higher level than at a lower one ({len(pb_lv.c.phase)} of 12)")


# --- The rate level: two players ----------------------------------------------------------------------------------------
class PbPair(PbRun):
    """Two clients of one game, at the same place; each has its own messages, lanes and level."""

    def __init__(self, opts=()):
        super().__init__(opts=opts, start=False)
        self.first, self.cs, self.on = self.c, {CLIENT_PORT: self.c}, {CLIENT_PORT: []}
        self.ups = {}

    def join(self, port):
        self.cs[port], self.on[port] = PbClient(), []
        for m in ({**self.hello, "sid": "play-b", "w": 0}, {"t": "focus", "x": fixed(PB_X), "y": fixed(PB_Y), "r": self.r, "vr": self.vr},
                  {"t": "bfar", "r": 0, "n": 48, "m": 0}):
            F.packet(json.dumps(m), port)

    def go(self, n, verify=False):
        bad = []
        for _ in range(n):
            now = int(g.game.tick) + 1
            self.w.step(now)
            for port in self.cs:
                if now % 100 == 0:
                    F.packet(json.dumps({**self.hello, "sid": "play" if port == CLIENT_PORT else "play-b"}), port)
                if now % 30 == 5 and port in self.ups:
                    F.packet(json.dumps({"t": "ups", "u": self.ups[port], "ul": self.ups[port], "ld": 0, "h": 1}), port)
            tick(1)
            by = {port: [] for port in self.cs}
            for item in F.take_sent().values():
                by[int(item[1])] += of_type(protocol.split_datagram(sent_data(item)), "pb")
            truth = self.w.lanes() if verify else None
            for port, ms in by.items():
                for m in ms:
                    self.cs[port].take(m)
                self.on[port].append([m["on"] for m in ms])
                if verify and self.cs[port].wrong(now, truth):
                    bad.append((now, port, self.cs[port].wrong(now, truth)[:1]))
        return bad

    def lanes_of(self):
        return [len(c.phase) for c in self.cs.values()]


PB_B = CLIENT_PORT + 1
pb_pair = PbPair(opts=PB_FEW)
pb_pair.go(150)
check(36 <= pb_pair.lanes_of()[0] <= 40, f"playback: two players, one here yet: all lanes ({pb_pair.lanes_of()})")
pb_pair.join(PB_B)
bad = pb_pair.go(200, verify=True)
check(bad == [] and all(16 <= n <= 20 for n in pb_pair.lanes_of()),
      f"playback: with two, each is served at level 1 at least (mp_rate_floor): fewer lanes each, right for both: {pb_pair.lanes_of()} {bad[:1]}")
# (One client says it is slow: its own level, the other's lanes stay.)
F.packet(json.dumps({"t": "rate", "l": 2}), PB_B)
pb_pair.go(20)
check(pb_pair.on[PB_B][-20:-15] == [[0], [0], [0], [], []] and pb_pair.on[CLIENT_PORT][-20:] == [[1]] * 20 and pb_pair.lanes_of()[1] == 0,
      f"playback: one of two at level 2: off for that one alone: {pb_pair.lanes_of()}")
F.packet(json.dumps({"t": "rate", "l": 0}), PB_B)
pb_pair.go(200)
check(all(16 <= n <= 20 for n in pb_pair.lanes_of()), f"playback: and back: {pb_pair.lanes_of()}")
# (The governor: one of them reports a slow game, so the one pressure for all rises. No level by hand here.)
pb_pair.ups = {CLIENT_PORT: 600, PB_B: 300}
for _ in range(80):
    pb_pair.go(10)
    if int(lua.eval("storage.f3d_gov and storage.f3d_gov.p or 0")) >= 2:
        break
pb_pair.go(5)
check(int(lua.eval("storage.f3d_gov.p")) == 2 and pb_pair.lanes_of() == [0, 0] and pb_pair.on[CLIENT_PORT][-1] == pb_pair.on[PB_B][-1] == [],
      f"playback: the governor's pressure 2 is level 2 for both: off for both: {pb_pair.lanes_of()}")
# (Healthy again; its pressure falls after 30 s, here at once.)
pb_pair.ups = {CLIENT_PORT: 600, PB_B: 600}
pb_pair.go(40)
lua.execute("storage.f3d_gov.p, storage.f3d_gov.since = 1, game.tick")
bad = pb_pair.go(200, verify=True)
back = [[i for i, ms in enumerate(pb_pair.on[p][-200:]) if ms][:1] for p in (CLIENT_PORT, PB_B)]
check(back == [[119], [119]] and bad == [] and all(16 <= n <= 20 for n in pb_pair.lanes_of()),
      f"playback: 120 calm ticks after the pressure fell, both have their lanes again: {back} {pb_pair.lanes_of()} {bad[:1]}")

# --- The cap, the edge, walking --------------------------------------------------------------------------------------
pb_cap = PbRun(opts=("playback_lanes 24",))
check(20 <= len(pb_cap.c.phase) <= 24, f"playback: at most playback_lanes ({len(pb_cap.c.phase)} of 24)")
near_ = [k for k in pb_cap.c.phase if k // 8 == int(pb_cap.w.split.unit_number) or (k - 1) // 8 == int(pb_cap.w.split.unit_number)]
check(len(near_) == 8, f"playback: nearest first: the splitter at the focus is in ({len(near_)} of 8)")
pb_cap.go(100)
held = set(pb_cap.c.phase)
pb_cap.c.gone = []


def pb_jitter(now):
    pb_cap.focus(PB_X + (0.45 if now % 40 < 20 else 0.55))


pb_cap.go(200, each=pb_jitter)
check(pb_cap.c.gone == [] and set(pb_cap.c.phase) == held, f"playback: standing at a tile's edge, no lane comes or goes: {pb_cap.c.gone[:4]}")


def pb_walk(now):
    if now % 4 == 0:
        pb_cap.focus(pb_cap.at[0] - 0.5)


over = []
pb_cap.go(90, verify=False, each=lambda now: (pb_walk(now), over.append(int(g.storage.f3d.bs.pb.n))))
bad = pb_cap.go(90, verify=True)
check(bad == [] and pb_cap.c.gone, f"playback: after a walk of 11 tiles, lanes changed and every one right: {bad[:1]}")
check(max(over) <= 24, f"playback: never over the cap on the way ({max(over)})")

# --- A big set: the work of choosing spread, a phase's share ------------------------------------------------------------
# (One line of 440 belts to and fro over 10 rows, all joined, and 200 tiles east a field of 480 in 12 short rows.)
class PbSnake(PbWorld):
    def __init__(self):
        self.uid, self.all, self.flows = 4294967296 * 3 + 900000, [], []
        self.snake = []
        for y in range(10):
            xs = range(-22, 22) if y % 2 == 0 else range(21, -23, -1)
            for i, x in enumerate(xs):
                d = 8 if i == 43 else (4 if y % 2 == 0 else 12)
                self.snake.append(self.add(spawn("transport-belt", PB_X + x, PB_Y - 5 + y, force="player", direction=d)))
        for a, b in zip(self.snake, self.snake[1:]):
            F.link_belts(a, b)
        self.far = [[self.add(spawn("transport-belt", PB_X + 200 + x, PB_Y - 6 + y, force="player", direction=4)) for x in range(-20, 20)]
                    for y in range(12)]
        for row in self.far:
            for a, b in zip(row, row[1:]):
                F.link_belts(a, b)
        for e in self.all[::7]:
            self.put(e, 1, 0.5)


def pb_works(run, n, each=None):
    """The steps of choosing each of n ticks took."""
    out = []
    for _ in range(n):
        run.go(1, each=each)
        out.append(int(g.package.loaded["scripts.belt_playback"].work))
    return out


PbSmall, PbWorld = PbWorld, PbSnake
pb_big = PbRun(start=False, vr=96, opts=("playback_lanes 900",))
pb_most = int(g.package.loaded["scripts.belt_playback"].WORK) + 700  # (a step begun is finished: a belt's lanes, a turn's geometry)
work = pb_works(pb_big, 140)
check(max(work) <= pb_most, f"playback: the start: choosing takes at most its steps a tick: {sorted(work)[-5:]}")
check(len(pb_big.c.phase) == 880, f"playback: the whole line is in ({len(pb_big.c.phase)} of 880 lanes)")


def pb_load(run, e=6):
    return [sum(1 for p in run.c.phase.values() if p == q) for q in range(e)]


check(max(pb_load(pb_big)) <= 225, f"playback: a phase holds at most 1.5 times its share, one line of 440 belts or not: {pb_load(pb_big)}")
# (New phases come seldom: the line is cut into long pieces.)
for ln in (1, 2):
    ph = [pb_big.c.phase.get(int(e.unit_number) * 8 + ln) for e in pb_big.w.snake]
    cuts = sum(a != b for a, b in zip(ph, ph[1:]))
    check(cuts <= 24, f"playback: lane {ln} of the line changes its phase seldom: {cuts} times in 440 belts")
bad = pb_big.go(12, verify=True)
check(bad == [], f"playback: a big set reads right: {str(bad[:1])[:300]}")
pb_big.focus(PB_X + 200)
work = pb_works(pb_big, 200)
check(max(work) <= pb_most, f"playback: a camera jump: choosing takes at most its steps a tick: {sorted(work)[-5:]}")
bad = pb_big.go(12, verify=True)
check(bad == [] and len(pb_big.c.phase) == 900 and max(pb_load(pb_big)) <= 225,
      f"playback: after the jump the new belts are in, right: {len(pb_big.c.phase)} {pb_load(pb_big)} {str(bad[:1])[:300]}")
work = pb_works(pb_big, 240, each=lambda now: pb_big.focus(pb_big.at[0] - 0.15) if now % 2 else None)
check(max(work) <= pb_most, f"playback: moving at 4.5 tiles a second: at most its steps a tick: {sorted(work)[-5:]}")
bad = pb_big.go(72) + pb_big.go(12, verify=True)
check(bad == [] and max(pb_load(pb_big)) <= 225, f"playback: and right after it: {pb_load(pb_big)} {str(bad[:1])[:300]}")
check(pb_big.counts("pb_errors") == 0, "playback: no lane failed to read")


# (One line of 440 belts, a spiral out from the focus, so it joins along itself; read every 12 ticks a phase's share is 112 lanes.)
class PbLong(PbWorld):
    def __init__(self):
        self.uid, self.all, self.flows = 4294967296 * 3 + 900000, [], []
        at, side, ways = [(0, 0)], 1, ((1, 0), (0, 1), (-1, 0), (0, -1))
        while len(at) < 441:
            for w in range(4):
                for _ in range((side + 1) // 2):
                    at.append((at[-1][0] + ways[(side - 1) % 4][0], at[-1][1] + ways[(side - 1) % 4][1]))
                side += 1
        self.row = [self.add(spawn("transport-belt", PB_X + a[0], PB_Y + a[1], force="player",
                                   direction={(1, 0): 4, (0, 1): 8, (-1, 0): 12, (0, -1): 0}[(b[0] - a[0], b[1] - a[1])]))
                    for a, b in zip(at[:440], at[1:441])]
        for a, b in zip(self.row, self.row[1:]):
            F.link_belts(a, b)


PbWorld = PbLong
pb_long = PbRun(start=False, vr=96, opts=("playback_lanes 900", "playback_every 12"))
pb_long.go(200)
check(len(pb_long.c.phase) == 880 and max(pb_load(pb_long, 12)) == 112,
      f"playback: a line of 440 belts fills a phase to its share, then takes another: {len(pb_long.c.phase)} {pb_load(pb_long, 12)}")
for ln in (1, 2):
    ph = [pb_long.c.phase.get(int(e.unit_number) * 8 + ln) for e in pb_long.w.row]
    ph = [p for p in ph if p is not None]
    check(sum(a != b for a, b in zip(ph, ph[1:])) <= 24, f"playback: and seldom: lane {ln}: {[a for a, b in zip(ph, ph[1:]) if a != b]}")


# (Items on a line at blue belt speed: whatever is lost when they come in, their kinds are known 10 readings later.)
class PbFast(PbWorld):
    def __init__(self):
        self.uid, self.all = 4294967296 * 3 + 950000, []
        self.row = [self.add(spawn("fast-transport-belt", PB_X + x, PB_Y, force="player", direction=4)) for x in range(-50, 50)]
        for a, b in zip(self.row, self.row[1:]):
            F.link_belts(a, b)
        self.flows = [(self.row, [])]
        self.speed = 24


PbWorld = PbFast
pb_fast = PbRun(start=False, vr=60, r=100)
pb_fast.go(220)
late_kinds = []
for moment in range(12):
    pb_fast.go(5 * moment % 13 + 1)
    t0 = int(g.game.tick)
    pb_fast.lose = lambda t: t0 < t <= t0 + 14
    pb_fast.go(14)
    pb_fast.lose = lambda t: False
    pb_fast.go(60)
    late_kinds += [(moment, w[0], str(w[1][:1])[:120]) for w in pb_fast.go(6, verify=True)]
check(late_kinds == [], f"playback: an item's kind missed twice is told within 10 readings, moving at 0.094 a tick: {len(late_kinds)} {late_kinds[:2]}")
PbWorld = PbSmall

# --- Whose belts ------------------------------------------------------------------------------------------------------
def pb_keys(belts):
    return {int(e.unit_number) * 8 + i for e in belts for i in range(1, 9)}


def pb_told(run, n0):
    """Every lane listed and every one in `d` from message tick n0 on, the lane's and the item's ids."""
    ms = [m for _, x in run.msgs[n0:] for m in x]
    return ({k for m in ms for k, _ in protocol.pb_lanes(m["l"])}, {k for m in ms for k in m["d"]}, {u for m in ms for u in m["n"][::3]})


pb_team = PbRun(start=False)
foe, foe_uids = [], set()


def pb_foe(dx, dy, force="enemy"):
    e = spawn("transport-belt", PB_X + dx, PB_Y + dy, force=force, direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    uid = pb_team.w.put(e, 1, 0.5) % 4294967296
    if force != "neutral":
        foe.append(e)
        foe_uids.add(uid)
    return e, uid


for x in range(-3, 3):
    pb_foe(x, 2 if x > -3 else 3)
pb_foe(1, 4, "ally")
nobody, nobody_uid = pb_foe(3, 4, "neutral")
pb_team.w.all.append(nobody)
pb_team.go(150)
for x in range(-3, 3):  # (built beside playback, not found by its scan)
    pb_foe(x, 5)
pb_team.go(150)
listed_, gone_, items_ = pb_told(pb_team, 0)
v2_has = lua.eval("function(u) return storage.f3d.bs.belts[u] ~= nil end")
check(all(v2_has(e.unit_number) for e in foe), "playback: (Belt v2 has the other force's belts)")
check(not (listed_ | gone_) & pb_keys(foe) and not items_ & foe_uids, "playback: another force's belts in view: nothing of them in l, d or n")
check(int(nobody.unit_number) * 8 + 1 in listed_ and nobody_uid in items_, "playback: a neutral belt is played back")
r0 = pb_team.counts("pb_read")
pb_team.go(6)
check(pb_team.counts("pb_read") - r0 == len(pb_team.c.phase) == want_lanes + 2 and pb_team.counts("pb_errors") == 0,
      f"playback: another force's belts are not read ({pb_team.counts('pb_read') - r0} lanes read in 6 ticks)")

# (Three of its own change to the other force, with no event, the camera standing: one with items passing over it.)
turned = [pb_team.w.row[3], pb_team.w.still[4], pb_team.w.split]
turned_keys = {k for k in pb_team.c.phase if k in pb_keys(turned)}
check(len(turned_keys) == 12, f"playback: (all three are in: {len(turned_keys)} lanes)")
pb_team.go(3)
pb_team.c.gone = []
n0, t0 = len(pb_team.msgs), int(g.game.tick)
for e in turned:
    F.set_force(e, "enemy")
bad = pb_team.go(200, verify=True)
said = {}
for k_, key in pb_team.c.gone:
    said.setdefault(key, []).append(k_)
check(set(said) == turned_keys and all(len(v) == 2 and v[1] - v[0] == 6 and v[0] - t0 <= 15 + 6 for v in said.values()),
      f"playback: belts that changed to another force: their lanes in d twice: {said}")
late = [(m["k"] - t0, key) for _, ms in pb_team.msgs[n0:] for m in ms for key, _ in protocol.pb_lanes(m["l"])
        if key in turned_keys and (m["k"] - t0 > 15 or m["k"] >= said.get(key, [0])[0])]
check(late == [], f"playback: and never listed again, not once more and not on the refresh: {late[:4]}")
check(bad == [] and not pb_keys(turned) & set(pb_team.c.phase), f"playback: the rest reads on: {bad[:1]}")
for e in turned:
    F.set_force(e, "player")
pb_team.go(180)  # (asked again every 120 ticks)
bad = pb_team.go(30, verify=True)
check(turned_keys <= set(pb_team.c.phase) and bad == [], f"playback: back with their own force, they are in again: {bad[:1]}")
# (Of a set of 28 belts: 4 a tick, and the character's.)
pb_team.w.flows = []
for e in foe:
    e.destroy()
pb_team.go(60)
f0 = int(F.force_reads)
pb_team.go(60)
check(int(F.force_reads) - f0 <= 60 * 6, f"playback: forces are read in the pass over the set, not a lane: {int(F.force_reads) - f0} in 60 ticks")
# (The player's own force changes: what it may see is the other's.)
n0, t0 = len(pb_team.msgs), int(g.game.tick)
F.force_ids = lua.eval("{ [storage.f3d.puppet] = 4 }")
r0 = pb_team.counts("pb_read")
pb_team.go(1)
check(pb_team.counts("pb_read") == r0, "playback: the player changed force: no belt is read from that tick on")
pb_team.go(59)
listed_, gone_, items_ = pb_told(pb_team, n0)
check(listed_ == {int(nobody.unit_number) * 8 + i for i in (1, 2)}, f"playback: nor is one of the old team's told: {len(listed_)}")
check([m["on"] for _, ms in pb_team.msgs[n0:n0 + 4] for m in ms] == [0, 0, 0, 1], "playback: it is stopped and started again")
check(set(pb_team.c.phase) == {int(nobody.unit_number) * 8 + i for i in (1, 2)}, f"playback: the player changed force: {len(pb_team.c.phase)} lanes")
n0 = len(pb_team.msgs)
pb_team.go(60)
empty = [len(ms) == 1 and not (ms[0]["l"] or ms[0]["n"] or ms[0]["d"]) for _, ms in pb_team.msgs[n0:]]
check(all(len(ms) == 1 for _, ms in pb_team.msgs[n0:]) and sum(empty) == 60 - 2, f"playback: a tick with nothing to say has its message: {sum(empty)}")
F.force_ids = None
pb_team.go(60)
bad = pb_team.go(12, verify=True)
check(bad == [] and len(pb_team.c.phase) == want_lanes + 2, f"playback: and back: {len(pb_team.c.phase)} {bad[:1]}")

# (Nor do they take places under the cap: ten of them nearest the focus, all 24 lanes are its own.)
pb_team = PbRun(start=False, opts=("playback_lanes 24",))
for x in range(-5, 5):
    pb_foe(x, -1)
pb_team.go(100)
check(20 <= len(pb_team.c.phase) <= 24, f"playback: another force's belts take no place under the cap ({len(pb_team.c.phase)} of 24)")

# --- A lane that can't be read, a join that fails ------------------------------------------------------------------------
# (The game made a belt new lines: the old line objects are dead, the belt stands.)
pb_dead = PbRun()
pb_dead.w.flows = []
F.renew_lines(pb_dead.w.still[4])
pb_dead.c.gone = []
bad = pb_dead.go(70, verify=True)
check(bad == [] and pb_dead.c.gone == [] and pb_dead.counts("pb_errors") == 0,
      f"playback: a belt with new lines stays and reads on: {pb_dead.c.gone[:3]} {str(bad[:1])[:200]}")
# (A belt's second lane fails as it joins: the first goes out again, the tick goes on.)
lua.execute("""
local seen = {}
local function walk(f)
  if seen[f] then return end
  seen[f] = true
  for i = 1, 250 do
    local n, v = debug.getupvalue(f, i)
    if not n then break end
    if n == "phase_for" then
      debug.setupvalue(f, i, function(b, pb, key)
        if PB_FAIL and key % 8 == 2 then
          PB_FAIL = PB_FAIL - 1
          if PB_FAIL <= 0 then PB_FAIL = nil end
          error("a line that fails")
        end
        return v(b, pb, key)
      end)
    elseif type(v) == "function" and debug.getinfo(v, "S").source == debug.getinfo(f, "S").source then walk(v) end
  end
end
walk(package.loaded["scripts.belt_playback"].tick)
PB_FAIL = 1
""")
fail = pb_dead.w.add(spawn("transport-belt", PB_X + 6, PB_Y - 4, force="player", direction=4))
n0 = len(pb_dead.msgs)
bad = pb_dead.go(30, verify=True)
pb_s = g.storage.f3d.bs.pb
check(pb_dead.counts("pb_errors") == 1 and pb_s.belts[fail.unit_number] is None and pb_s.ph[fail.unit_number * 8 + 1] is None and pb_s.n == len(pb_dead.c.phase),
      f"playback: a join that fails leaves nothing behind: {pb_dead.counts('pb_errors')} {pb_s.n} {len(pb_dead.c.phase)}")
check(bad == [] and all(len(ms) == 1 for _, ms in pb_dead.msgs[n0:]), f"playback: and the tick goes on: {str(bad[:1])[:200]}")
pb_dead.focus(PB_X - 1)
pb_dead.go(40)
check(int(fail.unit_number) * 8 + 2 in pb_dead.c.phase, "playback: it joins when the belts are chosen next")

# --- Off, or a client that can't: byte for byte as before --------------------------------------------------------------
# (Each datagram's frames: a binary one's bytes as they are, a JSON one read, as the fake writes its keys in any order;
# the prototypes' `eprops` records too, listed in its tables' order.)
def pb_json(msg):
    if msg.get("t") == "eprops":
        return {**msg, "l": sorted(msg["l"], key=lambda rec: rec[0])}
    return msg


def pb_frames(data):
    out, at = [data[:2]], 2
    while at < len(data):
        kind, _, n = struct.unpack_from("<BBI", data, at)
        body = data[at + 6:at + 6 + n]
        out.append((data[at:at + 6] if kind else kind, body if kind else pb_json(json.loads(body))))
        at += 6 + n
    return out


def pb_raw(on, hello):
    run = PbRun(on=on, hello=hello, raw=True)
    run.go(200)
    return [[(p, pb_frames(d)) for p, d in ds] for ds in run.raw]


pb_plain = pb_raw(False, {})
check(pb_raw(False, {"pb": 1}) == pb_plain, "playback: switch off, a client that says pb: every datagram as before")
check(pb_raw(True, {}) == pb_plain, "playback: switch on, a client without pb: every datagram as before")
check(not any(m.get("t") == "pb" for ds in pb_plain for _, fr in ds for _, m in fr[1:] if isinstance(m, dict)),
      "playback: and no pb")


# (One force: the same with the test of forces taken out.)
pb_no_test = lua.eval("""function()
  local seen = {}
  local function walk(f)
    if seen[f] then return end
    seen[f] = true
    for i = 1, 250 do
      local n, v = debug.getupvalue(f, i)
      if not n then break end
      if n == "may_play" then debug.setupvalue(f, i, function() return true end)
      elseif type(v) == "function" and debug.getinfo(v, "S").source == debug.getinfo(f, "S").source then walk(v) end
    end
  end
  walk(package.loaded["scripts.belt_playback"].tick)
end""")
pb_one = PbRun(raw=True)
pb_one.go(200)
pb_two = PbRun(raw=True, start=False)
pb_no_test()
pb_two.go(350)
pb_one, pb_two = ([[(p, pb_frames(d)) for p, d in ds] for ds in run.raw] for run in (pb_one, pb_two))
check(pb_one == pb_two, "playback: one force: every datagram as without the test of forces")

# (With it on, everything else goes as before too: the switch adds its messages, Belt v2's stay.)
def pb_rest(on):
    run = PbRun(on=on, raw=True)
    run.go(200)
    return [[pb_json(m) for _, d in ds for m in protocol.split_datagram(d) if m.get("t") not in ("pb", "dg")] for ds in run.raw]


check(pb_rest(True) == pb_rest(False), "playback: on, the messages beside it are the same")

# --- JSON says what binary says ---------------------------------------------------------------------------------------
pb_forms = []
for binary in (True, False):
    run = PbRun(binary=binary)
    run.go(120)
    pb_forms.append([{k: v for k, v in m.items() if v != [] or k in ("n", "l", "d")} for _, ms in run.msgs for m in ms])
check(pb_forms[0] == pb_forms[1] and len(pb_forms[0]) > 250, "playback: the binary and the JSON form say the same")

# --- Parts ------------------------------------------------------------------------------------------------------------
pb_big = PbRun(start=False)
lua.execute("""
local play = package.loaded["scripts.belt_playback"]
for i = 1, 60 do
  local n, v = debug.getupvalue(play.tick, i)
  if n == "send" then
    for j = 1, 60 do
      local m, w = debug.getupvalue(v, j)
      if m == "PART_BYTES" then w.bin = 200 end
    end
  end
end
""")
bad = pb_big.go(300, verify=True)
multi = [ms for _, ms in pb_big.msgs if len(ms) > 1]
check(bad == [] and multi and all([m["part"] for m in ms] == list(range(1, len(ms) + 1)) and all(m["parts"] == len(ms) for m in ms)
                                  for ms in multi), f"playback: in parts, still right: {len(multi)} {bad[:1]}")

# --- Two peers: one that loaded the save --------------------------------------------------------------------------------
pb_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
fresh_world()
pb_lanes_lua = lua.eval(PB_LANES)
pb_next, pb_pairs = g.next, g.pairs
lua.execute(pb_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
pb_a = g.F_load_peer(str(MOD / "control.lua"))
F.handlers = pb_a.handlers
pb_a.on_load()
g.storage.f3d_bs = lua.table_from({"playback": True, "playback_lanes": 54})
pb_w = PbWorld()
pb_h = {**PB_HELLO, "pb": 1, "bin": protocol.WIRE_VERSION}
for m in ({**pb_h, "w": 0}, {"t": "focus", "x": fixed(PB_X), "y": fixed(PB_Y), "r": 48, "vr": 40}, {"t": "bfar", "r": 0, "n": 48, "m": 0}):
    F.packet(json.dumps(m), CLIENT_PORT)
for step in range(233):
    pb_w.step(int(g.game.tick) + 1)
    if step % 100 == 99:
        F.packet(json.dumps(pb_h), CLIENT_PORT)
    tick(1)
F.take_sent()
# (The game gave a belt new lines: this peer's line objects are dead, the one that loads next gets live ones.)
F.renew_lines(pb_w.still[6])
F.renew_lines(pb_w.row[5])
pb_b = g.F_load_peer(str(MOD / "control.lua"))
pb_a.storage = g.storage
pb_b.storage = g.F_deep_copy(g.storage)
pb_b.on_load()
# (The first leaf that differs; the last readings kept are bytes, not text.)
pb_flat_same = lua.eval("""function(a, b)
  local x, y = F_flatten(a), F_flatten(b)
  if x == y then return true end
  local i = 1
  while x:byte(i) == y:byte(i) do i = i + 1 end
  local function show(s) return (s:sub(math.max(1, i - 80), i + 60):gsub("[^%g ]", "?")) end
  return "A " .. show(x) .. " B " .. show(y)
end""")
pb_diff, pb_same = None, 0
for step in range(420):
    now = int(g.game.tick) + 1
    pb_w.step(now)
    if step % 100 == 99:
        g.F_two_packet(pb_a, pb_b, json.dumps(pb_h), CLIENT_PORT)
    if step in (60, 64, 68, 72, 200):  # (a walk west and back)
        fx = PB_X - {60: 2, 64: 4, 68: 6, 72: 8, 200: 0}[step]
        g.F_two_packet(pb_a, pb_b, json.dumps({"t": "focus", "x": fixed(fx), "y": fixed(PB_Y), "r": 48, "vr": 40}), CLIENT_PORT)
    if step == 120:
        pb_w.still[5].destroy()
    if step in (150, 160):
        # (the rate level up, then none: stopped, and started again)
        g.F_two_packet(pb_a, pb_b, json.dumps({"t": "rate", "l": 2 if step == 150 else 0}), CLIENT_PORT)
    g.F_two_tick(pb_a, pb_b)
    pbs = [m for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item)) if m.get("t") == "pb"]
    half = len(pbs) // 2
    if pbs[:half] != pbs[half:]:
        pb_diff = pb_diff or f"tick {step}: messages differ"
    pb_same += half
    if step % 7 == 0 and pb_diff is None:
        same = pb_flat_same(pb_a.storage, pb_b.storage)
        if same is not True:
            pb_diff = f"tick {step}: storage differs: {same}"
check(pb_diff is None and pb_same > 250, f"playback: a peer that loaded the save sends the same bytes, keeps the same storage: {pb_diff} ({pb_same})")
g.next, g.pairs = pb_next, pb_pairs
fresh_world()
