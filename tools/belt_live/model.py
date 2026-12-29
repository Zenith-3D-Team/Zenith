"""A model of Factorio's transport lines for the determinism probe (tools/belt_live): whole segments (the
game's merged transport lines, topo.py), side-loads and splitters, stepped in an explicit order, so that
the order itself (which the game doesn't show) can be tried, inferred and predicted.

Items are [pos, uid, flag]: pos the distance to the segment's front end in 1/256 tile; flag is the tick
the item was put onto this segment by another line (it has moved already this tick).

What comes from the game (never predicted): items appearing at a line's back (a loader out of a chest, a
script's insert), and the front item of a line that ends in a loader into a chest ("sink": whether the
chest took it).
"""
from __future__ import annotations

import collections
import itertools

GAP = 64


class Seg:
    def __init__(self, sid, speed, length):
        self.id = sid
        self.speed = speed
        self.length = length
        self.items: list[list] = []
        self.end = "dead"       # dead | sink | side | split
        self.main = None        # side: the segment joined, N, limit
        self.N = 0
        self.limit = 0
        self.clear = -1         # side: main items in front of this are no obstacle (join_pos)
        self.split = None       # split: (Splitter, half, side)
        self.sources = []       # the updatables that put items onto this segment
        self.tail_tick = -1     # the tick of the last step, and how far its hindmost item moved in it
        self.tail_move = 0

    def __repr__(self):
        return "S%d" % self.id


def join_pos(main_items, N, limit, left, clear=-1):
    """Where a side line's front item lands on the main segment, or None: `left` (what is left of its step past its own
    line's end, at the main lane's speed) on from the point N level with its lane, 64 behind every main item at or ahead
    of N or in its way (an item behind where it lands is no obstacle, however close), and no further back than N + limit
    (else it waits). main_items: front first, after the main line's own move this tick. An item in front of `clear`
    has gone from an underground entrance's visible half under the ground: it counts for whether there is room, but the
    side item lands where its step takes it, not 64 behind it (closer for that one tick: the gap opens in the next)."""
    p = N - left
    under = False
    for it in main_items:
        q = it[0]
        if q <= N or q <= p:
            if q > p - GAP:
                p = q + GAP
                under = q < clear
    if p > N + limit:
        return None
    return N - left if under else p


SPLIT_IN = 51  # a splitter's input line ends this far into its outputs
# Which crossings set a side's `last input` while an input priority is set (inprio_measure.py's hypotheses):
# "always" every crossing; "freeze" none while a priority is set; "normal" none that went in with no room
# (the priority input's squeeze at the output's back); "prio" a crossing while a priority is set leaves the
# priority input to go first once the priority is cleared.
LAST_IN_RULE = ["prio"]  # measured (lt-v2-prio); "always" = before


def tail_rem_if_front_waits(s):
    """What is left of the step at the line's hindmost item if its front item goes to its end and waits."""
    speed = s.speed
    rem = 0
    grow_left = speed
    prev_old = None
    for it in s.items:
        old = it[0]
        if prev_old is None:
            rem = speed - min(old, speed)
        else:
            g = old - prev_old
            if g > GAP:
                if rem > 0:
                    rem -= min(g - GAP, rem)
            elif g < GAP:
                grow = min(GAP - g, grow_left)
                if grow > 0:
                    rem += grow
                    grow_left -= grow
        prev_old = old
    return rem


class Splitter:
    """Halves 0 (lines 1-2 in, 5-6 out) and 1 (lines 3-4, 7-8); sides 0 (lines 1, 3, 5, 7) and 1."""

    def __init__(self, unit):
        self.unit = unit
        self.ins = [[None, None], [None, None]]
        self.outs = [[None, None], [None, None]]
        self.out_turn = [0, 0]   # per side: the half whose output the next item is meant for
        self.last_in = [None, None]  # per side: the half whose input an item last crossed from (the other goes first)
        self.log = []            # (tick, side, input half, output half, uid)
        self.in_prio = None      # the half whose input goes first always (splitter_input_priority)
        self.out_prio = None     # the half whose output is tried first always (splitter_output_priority)
        self.filter = None       # an item name: those go to out_prio's output only, the rest to the other only

    def set_prio(self, inp, outp, flt):
        side = {"left": 0, "right": 1}
        self.in_prio = side.get(inp)
        self.out_prio = side.get(outp)
        self.filter = flt or None

    def first_input(self, side, model):
        """The half whose input is stepped first this tick: the one an item didn't cross from last. Not known
        before the side's first crossing: then the game's own next state says (the input whose front item it
        sent to the output whose turn it is)."""
        if self.in_prio is not None:
            return self.in_prio
        li = self.last_in[side]
        if li is not None:
            return 1 - li
        t = self.out_turn[side]
        gn = model.game_next
        if t is not None and gn:
            for h in (0, 1):
                sg = self.ins[h][side]
                o = self.outs[t][side]
                if sg is not None and sg.items and o is not None:
                    g = gn.get(sg.items[0][1])
                    if g is not None and g[0] == o.id:
                        return h
        return 0

    def cross(self, model, s, it, new, now):
        """Input segment s's front item `it` would pass its end by -new: put it on an output, or say no."""
        _, half, side = s.split
        t = self.out_turn[side]
        if t is None:
            # not known yet (the game doesn't show it): the way the game sends this item says it
            g = model.game_next.get(it[1]) if model.game_next else None
            t = 0
            for h in (0, 1):
                if g is not None and self.outs[h][side] is not None and g[0] == self.outs[h][side].id:
                    t = h
        tries = (t, 1 - t)
        if self.filter:
            fh = self.out_prio if self.out_prio is not None else 0
            tries = (fh,) if model.kind.get(it[1]) == self.filter else (1 - fh,)
        elif self.out_prio is not None:
            tries = (self.out_prio, 1 - self.out_prio)
        for n, h in enumerate(tries):
            o = self.outs[h][side]
            if o is None:
                continue
            if n == 1 and self.out_prio is not None and not self.filter:
                # NOT SETTLED (see the report): the best simple rule found. The other output only for an item
                # standing at its line's end with the item behind it closed up to 64 (or none behind);
                # else it waits there for the priority output. About 94% of the recorded decisions.
                if it[0] > 0 or (len(s.items) > 1 and s.items[1][0] - it[0] > GAP):
                    break
            at = o.length - SPLIT_IN + new
            if o.items:
                at = max(at, o.items[-1][0] + GAP)
            squeezed = False
            if at >= o.length and self.in_prio == half and (not o.items or o.items[-1][0] < o.length - 1):
                at = o.length - 1  # the priority input's item goes in at the output's very back, however close
                squeezed = True
            if at < o.length:
                o.items.append([at, it[1], now, "split"])
                self.out_turn[side] = 1 - h
                rule = LAST_IN_RULE[0]
                if self.in_prio is None or rule == "always" or (rule == "normal" and not squeezed):
                    self.last_in[side] = half
                elif rule == "prio":
                    self.last_in[side] = 1 - self.in_prio
                self.log.append((now, side, half, h, it[1]))
                return True
        return False


class Model:
    def __init__(self, topo):
        self.T = topo
        self.segs = {s.id: Seg(s.id, s.speed, s.length) for s in topo.segs}
        self.tick_no = 0
        # options (the hypotheses under test)
        self.game_next = None
        self.kind = {}             # uid -> item name
        self.side_double = False   # a side item put onto a main line not stepped yet this tick moves again with it

    # ------------------------------------------------------------ wiring
    def side(self, side_id, main_id, N, limit, clear=-1):
        s = self.segs[side_id]
        s.end, s.main, s.N, s.limit, s.clear = "side", self.segs[main_id], N, limit, clear
        self.segs[main_id].sources.append(s)

    def sink(self, seg_id):
        self.segs[seg_id].end = "sink"

    def splitter(self, unit, ins, outs):
        """ins / outs: {(half, side): seg id}. Returns the Splitter."""
        sp = Splitter(unit)
        for (h, sd), i in ins.items():
            sg = self.segs[i]
            sg.end, sg.split = "split", (sp, h, sd)
            sp.ins[h][sd] = sg
        for (h, sd), i in outs.items():
            sp.outs[h][sd] = self.segs[i]
        return sp

    # ------------------------------------------------------------ state
    def load(self, items_by_seg, only=None):
        for s in self.segs.values():
            if only is None or s.id in only:
                s.items = [[p, u, -1] for p, u, c, k in items_by_seg.get(s.id, [])]

    def snapshot(self, ids):
        return {i: [(it[0], it[1]) for it in self.segs[i].items] for i in ids}

    # ------------------------------------------------------------ one line's step
    def step_seg(self, s, now, game_next):
        """Moves s's items one tick, as the game's own line does: a walk from the front with what is left of
        the step (`rem`): an item moves speed - rem. A gap wider than 64 takes up what is left; a gap narrower
        than 64 (an item put in closer by a side-load or an inserter) opens by as much as the item in front
        of it moves, a step in all over the line's narrow gaps in one tick, the items behind closing up again
        from the wider gaps further back.
        game_next: {uid: (seg id, pos)} for what the game decides (sinks)."""
        items = s.items
        if not items:
            return
        speed = s.speed
        out = []
        rem = 0
        grow_left = speed
        prev_old = None
        for it in items:
            old = it[0]
            if it[2] == now and not (self.side_double and len(it) > 3):
                # put here this tick by a line stepped earlier: it has moved
                rem = speed
                prev_old = old
                out.append(it)
                continue
            if prev_old is None:
                new = old - speed
                if s.end == "sink":
                    g = game_next.get(it[1])
                    if g is None or g[0] != s.id:
                        prev_old = None
                        continue  # the chest took it (the next item is the front now)
                    new = g[1]
                elif s.end == "side":
                    if new < 0:
                        M = s.main
                        # (what is left of the step goes on at the main lane's speed, rounded down; to nothing: a whole step)
                        p = join_pos(M.items, s.N, s.limit, (speed - old) * M.speed // speed or M.speed, s.clear)
                        if p is not None:
                            M.items.append([p, it[1], now, "side"])
                            M.items.sort()
                            continue
                        new = 0
                elif s.end == "split":
                    if new < 0:
                        if s.split[0].cross(self, s, it, new, now):
                            continue
                        new = 0
                elif new < 0:
                    new = 0
                rem = speed - (old - new)
            else:
                g = old - prev_old
                if g > GAP:
                    if rem > 0:
                        rem -= min(g - GAP, rem)
                elif g < GAP:
                    grow = min(GAP - g, grow_left)
                    if grow > 0:
                        rem += grow
                        grow_left -= grow
                new = old - (speed - rem)
            if new > old and new > s.length - 1:
                new = old  # (a gap can't open past the line's back end)
            it[0] = new
            prev_old = old
            out.append(it)
        s.items = out
        s.tail_tick, s.tail_move = now, speed - rem

    # ------------------------------------------------------------ inference
    def infer(self, rows_a, rows_b, ids, now, game_next, variants=(False, True)):
        """Which step orders of the segments `ids` (and side_double settings) turn state a into state b.
        Returns the list of (order, side_double) that do."""
        want = {i: [(p, u) for p, u, c, k in rows_b.get(i, [])] for i in ids}
        known = {u for i in ids for p, u, c, k in rows_a.get(i, [])}
        ok = []
        for dbl in variants:
            self.side_double = dbl
            for order in itertools.permutations(ids):
                self.load(rows_a, only=set(ids))
                for i in order:
                    self.step_seg(self.segs[i], now, game_next)
                good = True
                for i in ids:
                    got = sorted((it[0], it[1]) for it in self.segs[i].items)
                    if got != [x for x in want[i] if x[1] in known]:
                        good = False
                        break
                if good:
                    ok.append((order, dbl))
        return ok
