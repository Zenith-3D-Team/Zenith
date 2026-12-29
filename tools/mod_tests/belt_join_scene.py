# The scene of the slices 99_belt_join, 99_belt_join_options and 99_belt_join_alone (run in their namespace, after fresh_world()).
# Three slices, so that check.py's parts of the suite can share them out: as one it took 115 s here, and with GitHub's
# machine near five times as slow no part that held it ended within the 600 s a check may take.
#
# A player who joins in the middle of a belt update stays in step (../join_check.py: one course in two games, one's
# modules loaded anew at the joins, all of storage and of the fake world compared after every tick). The update's payload
# and the belt files' other module-local state are empty on a joiner, and none of that may decide what goes in storage or
# what is read. So here belts move: rows with items running along them, a splitter with one output full, an underground
# pair, hands taking and putting, a machine, drills, two clients (one says what today's client says, one hardly anything),
# a small budget (rate level 3), belts mined and teleported, a force's stacking bonus set by a script (no event), an
# error in the middle of a read. Joins: every tick through whole updates, and one now and then, whose peer goes on.
#
# Not covered: Factorio itself (its belts, its Lua's table order, its checksum); side-loads, loaders, trains.
import ast

from join_check import World as JoinWorld, compare as join_compare

BJ_APART = globals().get("BJ_APART", False)  # (each kind of join in a course of its own, to see which are red)
bj_dir = pathlib.Path(join_compare.__code__.co_filename).parent / "bridge_world"
# (Slice 34's drill and slice 35's machine chain, stepped like the game's.)
for bj_file, bj_names in (("34_belt_sched.py", ("Drill",)), ("35_belt_sched_mach.py", ("PutChain", "sm_move", "sm_lane"))):
    bj_src = (bj_dir / bj_file).read_text(encoding="utf-8")
    for bj_node in ast.parse(bj_src).body:
        if isinstance(bj_node, (ast.ClassDef, ast.FunctionDef)) and bj_node.name in bj_names:
            exec(compile(ast.Module([bj_node], []), bj_file, "exec"), globals())
SM_STEP = 0.03125

# The belts: lanes with items {uid, position}, front first, moved a step a tick and handed on to the lane after; a
# splitter's input lanes give in turns to its two outputs.
BJ_LUA = r"""
BJ = { lanes = {}, by = {}, uid = 500000 }
local GAP, STEP = 0.25, 0.03125
function BJ.lane(e, i, len)
  local l = { e = e, i = i, len = len, items = {}, turn = 0, to = {} }
  F.set_line_length(e, i, len)
  BJ.lanes[#BJ.lanes + 1] = l
  BJ.by[e] = BJ.by[e] or {}
  BJ.by[e][i] = l
  return l
end
function BJ.to(a, i, b, j)
  local t = BJ.by[a][i].to
  t[#t + 1] = BJ.by[b][j]
end
local function room(l, pos)
  local last = l.items[#l.items]
  return not l.gone and (not last or pos - last.pos >= GAP - 1e-9)
end
function BJ.put(e, i, name, pos)
  local l = BJ.by[e] and BJ.by[e][i]
  if not l or l.gone then return nil end
  for _, it in ipairs(l.items) do
    if math.abs(it.pos - pos) < GAP then return nil end
  end
  BJ.uid = BJ.uid + 1
  local at = #l.items + 1
  for k, it in ipairs(l.items) do
    if it.pos > pos then at = k break end
  end
  table.insert(l.items, at, { uid = BJ.uid, pos = pos, name = name })
  F.put_on_belt(e, i, name, pos, BJ.uid)
  return BJ.uid
end
function BJ.take(e, i, lo, hi)
  local l = BJ.by[e] and BJ.by[e][i]
  if not l or l.gone then return nil end
  for k, it in ipairs(l.items) do
    if it.pos >= lo and it.pos <= hi then
      table.remove(l.items, k)
      F.take_from_belt(e, i, it.uid)
      return it.name
    end
  end
  return nil
end
function BJ.gone(e)
  for _, l in pairs(BJ.by[e] or {}) do l.gone = true end
end
function BJ.bonus(n)
  rawset(game.forces.player, "belt_stack_size_bonus", n)
end
local hit
function BJ.break_in(within, nth)
  hit = false
  local n = 0
  debug.sethook(function()
    local up = debug.getinfo(3, "n")
    if up and up.name == within then
      n = n + 1
      if n == nth then
        hit = true
        debug.sethook()
        error("the scene stops the bridge here")
      end
    end
  end, "c")
end
function BJ.broke()
  debug.sethook()
  return hit
end
-- (Lanes are stepped as made: the ones after first.)
function BJ.step()
  for _, l in ipairs(BJ.lanes) do
    if not l.gone then
      local first = l.items[1]
      if first and first.pos - STEP < 0 then
        for n = 1, #l.to do
          local t = l.to[(l.turn + n - 1) % #l.to + 1]
          local pos = first.pos - STEP + t.len
          if room(t, pos) then
            table.remove(l.items, 1)
            F.take_from_belt(l.e, l.i, first.uid)
            t.items[#t.items + 1] = { uid = first.uid, pos = pos, name = first.name }
            F.put_on_belt(t.e, t.i, first.name, pos, first.uid)
            l.turn = l.turn + n
            break
          end
        end
      end
      local prev = -GAP
      for _, it in ipairs(l.items) do
        local pos = math.max(prev + GAP, it.pos - STEP, 0)
        if pos < it.pos then
          it.pos = pos
          F.move_on_belt(l.e, l.i, it.uid, pos)
        end
        prev = it.pos
      end
    end
  end
end
"""

BJ_X, BJ_Y = 1600.5, 900.5
BJ_P2 = CLIENT_PORT + 41
# (What today's client says, belt v2; the second an older one with nothing but `bs`.)
BJ_HELLO1 = {"t": "hello", "v": 1, "sid": "bj-one", "z": 1, "b": 1, "bs": 1, "dq": 1, "lv": 1, "sxp": 1, "ie": 2, "ho": 1, "clp": 1, "lg": 1,
             "ss": 1, "gh": 1, "gr": 1, "cr": 1, "sp": 1, "ef": 1, "hp": 1}
BJ_HELLO2 = {"t": "hello", "v": 1, "sid": "bj-two", "z": 1, "bs": 1}


# Where the bridge is stopped: at the nth call these functions make (a walk against the flow, the reads after a change; with
# the older reads: the packed run round a lane a client asked for).
BJ_BREAKS = (("wake_upstream", 5), ("catch_up", 9))
BJ_BREAKS_OLD = (("rr_walk", 1),)


class BeltScene:
    """The scene, played on one peer's game (join_check's World)."""

    def __init__(self, w, options=(), level=0, near=64):
        global ST, SM_ST, sm_lane_lua
        self.w, self.level, self.fail = w, level, None
        ST = SM_ST = g.defines.entity_status
        sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                               "out[#out + 1] = {it.unique_id, it.position} end return out end")
        lua.execute(BJ_LUA)
        F.multiplayer = True
        g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
        g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": near})
        Drill.uid, PutChain.uid = 70000, 81000
        for o in options:
            F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": o}))
        self.world()
        for h, port, dx in ((BJ_HELLO1, CLIENT_PORT, 0), (BJ_HELLO2, BJ_P2, 6)):
            w.send({**h, "w": 0}, port)
            w.send({"t": "focus", "x": fixed(BJ_X + dx), "y": fixed(BJ_Y), "r": 64}, port)
            w.send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port)
            if level:
                w.send({"t": "rate", "l": level}, port)

    def built(self, e):
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        return e

    def belt(self, x, y, name="transport-belt", **k):
        return spawn(name, x, y, force="player", direction=4, **k)

    def world(self):
        BJ = g.BJ
        self.belts = []

        def lanes(e, *ls):
            for i, n in ls:
                BJ.lane(e, i, n)
            self.belts.append(e)
            return e

        def join(a, b, over=((1, 1), (2, 2))):
            F.link_belts(a, b)
            for i, j in over:
                BJ.to(a, i, b, j)

        def row(x, y, n, after=None, over=((1, 1), (2, 2))):
            """n belts from x on, the last leading into `after`; made from the end, so that what is after moves first."""
            out = []
            for k in reversed(range(n)):
                e = lanes(self.belt(x + k, y), (1, 1), (2, 1))
                if after is not None:
                    join(e, after, over)
                after, over = e, ((1, 1), (2, 2))
                out.insert(0, e)
            return out

        X, Y = BJ_X, BJ_Y
        # Row 1 into a splitter: one output runs on through an underground pair and off, the other stands full.
        self.out_a = row(X + 6, Y, 6)
        ug_out = lanes(self.belt(X + 5, Y, "underground-belt", type="output"), (1, 0.5), (2, 0.5), (3, 0.5), (4, 0.5))
        join(ug_out, self.out_a[0])
        ug_in = lanes(self.belt(X + 2, Y, "underground-belt", type="input"), (3, 2.5), (4, 2.5), (1, 0.5), (2, 0.5))
        F.pair_undergrounds(ug_in, ug_out)
        for a, b in ((3, 1), (4, 2)):
            BJ.to(ug_in, a, ug_out, b)
            BJ.to(ug_in, a - 2, ug_in, a)
        self.out_b = row(X + 2, Y + 1, 4)
        self.sp = lanes(self.belt(X + 1, Y + 0.5, "splitter", lines=8), *[(i, 0.5) for i in (5, 6, 7, 8)], *[(i, 179 / 256) for i in (1, 2, 3, 4)])
        for i in (1, 2, 3, 4):
            for j in ((5, 7) if i % 2 else (6, 8)):
                BJ.to(self.sp, i, self.sp, j)
        F.link_belts(self.sp, ug_in)
        F.link_belts(self.sp, self.out_b[0])
        for i, b, j in ((5, ug_in, 1), (6, ug_in, 2), (7, self.out_b[0], 1), (8, self.out_b[0], 2)):
            BJ.to(self.sp, i, b, j)
        self.in_a = row(X - 13, Y, 14, self.sp, ((1, 1), (2, 2)))
        self.in_b = row(X - 5, Y + 1, 6, self.sp, ((1, 3), (2, 4)))
        # Row 2, with hands; row 3, packed, whose end is outside a client's square and one belt of which is mined.
        self.r2 = row(X - 12, Y + 6, 16)
        self.r3 = row(X - 12, Y - 5, 18)
        for e in self.belts:
            self.built(e)
        self.hands = []
        for n, (x, put) in enumerate(((X - 6, False), (X - 2, True), (X + 1, False))):
            h = spawn("stack-inserter" if put else "fast-inserter", x, Y + 5, force="player")
            c = spawn("wooden-chest", x, Y + 4, force="player")
            on = self.r2[int(x - (X - 12))]
            src, dst = (c, on) if put else (on, c)
            h.pickup_target, h.drop_target = src, dst
            h.pickup_position = lua.table_from({"x": x, "y": Y + (4 if put else 6)})
            h.drop_position = lua.table_from({"x": x, "y": Y + (6.2 if put else 4)})
            h.status = ST.working
            F.set_hand(h, x, Y + (4 if put else 6), None)
            self.hands.append([h, c, on, put, x, 5 * n])
            self.built(c)
            self.built(h)
        self.drills = [Drill(X + 12 + 5 * k, Y + 14, rate=1 / (23 + 9 * k)) for k in range(3)]
        # (As a big mining drill: it drops full stacks, as many as the force's bonus allows.)
        lua.eval('function(e) rawset(e.prototype, "drops_full_belt_stacks", true) end')(self.drills[0].e)
        self.chain = PutChain(X - 14, Y + 12, 1 / 31)

    def step(self):
        now = int(g.game.tick) + 1
        BJ = g.BJ
        BJ.step()
        if now % 9 == 0:
            BJ.put(self.in_a[0], 1, "iron-plate", 0.95)
            BJ.put(self.r2[0], 2, "copper-plate", 0.95)
        if now % 14 == 0:
            BJ.put(self.in_a[0], 2, "iron-plate" if now % 4 else "copper-plate", 0.95)
            BJ.put(self.in_b[0], 1, "copper-plate", 0.95)
        BJ.put(self.r3[0], 1, "iron-plate", 0.95)
        for h in self.hands:
            e, chest, on, put, x, off = h[:6]
            at = (now + off) % 26
            if at == 0:
                name = "iron-gear-wheel" if put else BJ.take(on, 2, 0.2, 0.8)
                h.append(name)
                F.set_hand(e, x, BJ_Y + (4 if put else 6), name)
            elif at == 12 and len(h) > 6 and h[6]:
                if put:
                    BJ.put(on, 2, h[6], 0.47)
                F.set_hand(e, x, BJ_Y + (6.2 if put else 4), None)
            elif at == 25:
                del h[6:]
        for d in self.drills:
            d.step(now)
            sm_move(d.belt)
        self.chain.step(now)
        if now % 60 == 0:
            self.w.send({**BJ_HELLO1, "w": 1})
            self.w.send({**BJ_HELLO2, "w": 1}, BJ_P2)
        self.w.tick()

    def run(self, n):
        for _ in range(n):
            self.step()

    def mine(self, e):
        links = F.belt_links[e]
        F["raise"]("script_raised_destroy", lua.table_from({"entity": e}))
        for side, back in (("inputs", "outputs"), ("outputs", "inputs")):
            for o in list(links[side].values()):
                l = F.belt_links[o][back]
                for k in range(len(l), 0, -1):
                    if l[k] == e:
                        g.table.remove(l, k)
        g.BJ.gone(e)
        e.destroy()

    def teleport(self, e, x, y):
        old = lua.table_from({"x": e.position.x, "y": e.position.y})
        links = F.belt_links[e]
        for side, back in (("inputs", "outputs"), ("outputs", "inputs")):
            for o in list(links[side].values()):
                l = F.belt_links[o][back]
                for k in range(len(l), 0, -1):
                    if l[k] == e:
                        g.table.remove(l, k)
            for k in range(len(links[side]), 0, -1):
                g.table.remove(links[side], k)
        for i in (1, 2):
            t = g.BJ.by[e][i].to
            while len(t):
                g.table.remove(t)
        e.teleport(lua.table_from({"x": x, "y": y}))
        F["raise"]("script_raised_teleported", lua.table_from({"entity": e, "old_surface_index": e.surface.index, "old_position": old}))

    def bonus(self, n):
        """A script sets the force's stacking bonus: no event."""
        g.BJ.bonus(n)

    def breaks(self, within, nth):
        """The bridge's next tick stops at the nth call made by the function `within` (an error in the game's answer, say):
        the barrier reports it and the game goes on. Whether it got there."""
        # (Its line in the log left out: a peer that joined since tells of the error anew, which no game compares.)
        g.package.loaded["scripts.barrier"].rethrow = False
        lua.execute("BJ.log, log = log, function() end")
        g.BJ.break_in(within, nth)
        self.run(1)
        lua.execute("log = BJ.log")
        g.package.loaded["scripts.barrier"].rethrow = True
        return g.BJ.broke()


def bj_course(options=(), level=0, bonus=False, breaks=()):
    def course(w):
        # (With the small detail radius the hands are outside inserters.lua's square and told by their swings.)
        s = BeltScene(w, options, level, 4 if bonus else 64)
        w.broke = []
        s.run(150)
        w.marks["mined"] = w.t
        for k, e in enumerate((s.r3[9], s.r2[7], s.in_a[5])):
            s.mine(e)
            s.run(8 + k)
        w.marks["teleported"] = w.t
        for k, e in enumerate((s.r3[3], s.r2[3])):
            s.teleport(e, BJ_X + 3 + 2 * k, BJ_Y - 9)
            s.run(6 + k)
            s.teleport(s.r3[5 + k], BJ_X - 3 + 2 * k, BJ_Y - 11)
            s.run(9)
        w.marks["end"] = w.t
        s.run(12)
        if bonus:
            # (A drill that stands before and one that stands after it: both bonuses' readers.)
            s.drills[0].mode = "blocked"
            s.run(60)
            w.marks["bonus"] = w.t
            s.bonus(3)
            s.drills[1].mode = "blocked"
            s.run(110)
            s.bonus(0)
            s.drills[0].mode = s.drills[1].mode = "working"
            s.run(30)
        w.marks["errors"] = w.t
        for within, nth in breaks:
            for k in range(40):  # (until a tick gets there; the packed row opened at its end now and then)
                if k % 12 == 0:
                    g.BJ.take(s.r3[17], 1, 0, 0.3)
                    g.BJ.take(s.out_b[3], 1, 0, 0.3)
                if within == "rr_walk":
                    w.send({"t": "bre", "l": [int(s.r3[11].unit_number) * 8 + 1]}, BJ_P2)
                if s.breaks(within, nth):
                    w.broke.append((within, w.t))
                    break
            if within == "rr_walk":  # (the belt beside it asked for: its packed run goes over the belt marked read)
                for k in range(3):
                    w.send({"t": "bre", "l": [int(s.r3[12 - 2 * (k % 2)].unit_number) * 8 + 1]}, BJ_P2)
                    s.run(7)
            s.run(9)
    return course


def bj_joins_of(bj_what, bj_args):
    """The course with these arguments, on a host and on joiners at the ticks where a difference would come."""
    bj_c = bj_course(**bj_args)
    bj_host = JoinWorld(globals())
    bj_c(bj_host)
    bj_n = lua.eval("function() local n = 0 for _ in pairs(storage.f3d.bs.belts) do n = n + 1 end return n end")()
    check(bj_n >= 60, f"belt join{bj_what}: the client has the scene's belts loaded ({bj_n})")
    # (view_turn's queue is in storage and was taken from, so the comparisons below go over it.)
    bj_q = lua.eval("function() local c = storage.f3d.bs.cert local n = 0 for _ in pairs(c and c.vt or {}) do n = n + 1 end return n end")()
    bj_v = int(g.package.loaded["scripts.belt_sim"].counts.cert_view or 0)
    check(bj_q >= 60 and bj_v > 0, f"belt join{bj_what}: view_turn has belts queued and has checked some ({bj_q}, {bj_v})")
    m = bj_host.marks
    check(len(bj_host.broke) == len(bj_args.get("breaks", ())), f"belt join{bj_what}: the bridge was stopped in the middle of its reads ({bj_host.broke})")
    bj_parts = {
        "at every tick from an update's start on, and round the belts mined and teleported":
            [*range(m["mined"] - 14, m["mined"] + 4), *range(m["teleported"] - 1, m["teleported"] + 9)],
        "after a stacking bonus set by a script": [m["bonus"], m["bonus"] + 50, m["bonus"] + 112] if "bonus" in m else [],
        "after an error in the middle of a read": [t for _, t in bj_host.broke],
        "now and then": range(100, m["mined"] - 20, 11)}
    if not BJ_APART:
        bj_parts = {"; ".join(bj_parts): sorted({t for ts in bj_parts.values() for t in ts})}
    for bj_how, bj_joins in bj_parts.items():
        bj_d = join_compare(globals(), bj_c, bj_joins, None, bj_host)[0]
        check(bj_d is None, f"belt join{bj_what}, a joiner {bj_how}: {bj_d}")
