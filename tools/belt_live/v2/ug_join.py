#!/usr/bin/env python3
"""Side belts onto an underground belt's visible half (docs/BELT-RULES.md section 5), measured on Factorio 2.1.

Every cell of the scene is one underground pair in a run of belts, with a side belt from the left and one from the
right ending at its entrance or its exit. The run and the side belts are fed in changing ways (nothing, sparse, dense,
packed; the run's end shut and opened again), every tick is recorded on an isolated scratch server (never server/).

    python tools/belt_live/v2/ug_join.py record [--only NAME,...] [--out DIR] [--ticks N]
    python tools/belt_live/v2/ug_join.py rule   DIR/*.jsonl    # the joins, line by line of the rule table
    python tools/belt_live/predict.py DIR/x.jsonl --mode step  # the model against the game
    python tools/belt_live/v2/ug_join.py cut REC.jsonl OUT.json FIRST TICKS   # a piece as a committed test recording
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parents[1]))

import det  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import scenes  # noqa: E402
import topo  # noqa: E402

GAME_PORT, RCON_PORT = 38260, 38261
TIERS = ("yellow", "fast", "express", "turbo")
GAP = 64

# One cell: u runs the way the belt goes, v to its right; o = {x, y, dir, ug tier, side tier, at, opts}
CELL_LUA = """
V.cells = {}
local RIGHT = {e = "s", s = "w", w = "n", n = "e"}
local BACK = {e = "w", w = "e", n = "s", s = "n"}
function cell(o)
  local k = #V.cells + 1
  local dx, dy = step(o.dir)
  local rx, ry = step(RIGHT[o.dir])
  local function tile(u, v) return o.x + dx * u + rx * v, o.y + dy * u + ry * v end
  local function p(name, u, v, dir, opts) local x, y = tile(u, v) return put(name, x, y, dir, opts) end
  local first = o.nobelt and 4 or 0
  local back
  for u = first, 3 do local b = p(o.belt, u, 0, o.dir) back = back or b end
  local a = o.at ~= "plain" and p(o.ug, 4, 0, o.dir, {type = "input"})
  back = back or a
  if o.unpaired then
    E["b" .. k] = nil
  else
    if a then p(o.ug, 6, 0, o.dir, {type = "output"}) end
    for u = a and 7 or 4, 9 do p(o.belt, u, 0, o.dir) end
    local x, y = tile(10, 0)
    local l = put(o.loader, x + 0.5 + dx * 0.5, y + 0.5 + dy * 0.5, o.dir, {centre = true, type = "input"})
    l.update_connections()
    p("steel-chest", 12, 0, o.dir, {name = "box" .. k}).get_inventory(defines.inventory.chest).set_bar(2)
  end
  D.named["main" .. k] = back
  local at = o.at == "exit" and 6 or o.at == "plain" and 5 or 4
  for s = 1, 2 do
    if o.sides == nil or o.sides == s then
      local sg = s == 1 and -1 or 1
      local dir = s == 1 and RIGHT[o.dir] or BACK[RIGHT[o.dir]]
      local f
      for v = 5, o.from and 2 or 1, -1 do local b = p(o.side, at, sg * v, dir) f = f or b end
      D.named["side" .. k .. "_" .. s] = f
      if o.from then
        -- the side "belt" is a splitter's two outputs, onto two belts of the run
        for v = 5, 2, -1 do p(o.side, at + 1, sg * v, dir) end
        local x, y = tile(at, sg)
        put(o.from, x + 0.5 + dx * 0.5, y + 0.5 + dy * 0.5, dir, {centre = true})
      end
      if o.hands then
        -- the side belt is fed by two hands, one from each side of it (each puts on the lane further from it)
        for _, h in ipairs({{4, 3, 3, BACK[o.dir]}, {6, 7, 4, o.dir}}) do
          p("fast-inserter", h[1], sg * h[3], h[4])
          p("infinity-chest", h[2], sg * h[3], "e").infinity_container_filters =
            {{index = 1, name = "copper-plate", count = 100, mode = "exactly"}}
        end
        p("substation", 9, sg * 4, "e")
        local e = p("electric-energy-interface", 9, sg * 7, "e")
        e.power_production, e.electric_buffer_size = 1e9, 1e9
      end
    end
  end
  V.cells[k] = {open = 1, main = 0, side = {0, 0}, sides = o.hands and 3 or o.sides or 0, box = not o.unpaired}
end
"""

DRIVE_LUA = """
every(1, [[
  for k, c in ipairs(V.cells) do
    local t = game.tick + k * 37
    if t % 240 == 0 then
      c.phase = ((c.phase or k) % 6) + 1
      c.main = ({0, 12, 45, 100, 100, 30})[c.phase]
      local open = c.phase == 5 and 0 or 1
      if c.box and open == 0 and c.open == 1 then
        E["box" .. k].get_inventory(defines.inventory.chest).insert({name = "iron-plate", count = 100})
      end
      c.open = open
    end
    if t % 97 == 0 then
      for s = 1, 2 do
        local m = rnd("m" .. k .. s, 6)
        c.side[s] = ({{100, 100}, {30, 30}, {100, 0}, {0, 100}, {30, 100}, {0, 0}})[m + 1]
      end
    end
    if c.box and c.open == 1 then E["box" .. k].get_inventory(defines.inventory.chest).clear() end
    for l = 1, 2 do
      if c.main > 0 and rnd("mm" .. k .. l, 100) < c.main then feed(E["main" .. k], l, "iron-plate") end
      for s = 1, 2 do
        local r = c.side[s] ~= 0 and c.side[s][l] or 0
        if (c.sides == 0 or c.sides == s) and r > 0 and rnd("s" .. k .. s .. l, 100) < r then
          feed(E["side" .. k .. "_" .. s], l, l == 1 and "copper-plate" or "steel-plate")
        end
      end
    end
  end
]])
"""


# The same, but every item is put at any 1/256 of the first belt: places and leftovers of a step no feed at the back gives
FINE_LUA = """
function feed(e, line, item)
  local l = e.get_transport_line(line)
  local at = (8 + rnd("fine", 240)) / 256
  if l.can_insert_at(at) then return l.insert_at(at, {name = item, count = 1}) end
  return false
end
"""


def _cell(n: int, ug: str, side: str, at: str, dir_: str = "e", **more) -> str:
    tu, ts = scenes.TIERS[ug], scenes.TIERS[side]
    extra = "".join(", %s = %s" % (k, str(v).lower()) for k, v in more.items())
    return ('cell({x = %d, y = %d, dir = "%s", belt = "%s", ug = "%s", loader = "%s", side = "%s", at = "%s"%s})' % (
        -60 + 30 * (n % 5), -60 + 30 * (n // 5), dir_, tu["belt"], tu["ug"], tu["loader"], ts["belt"], at, extra))


def catalog() -> dict[str, str]:
    out = {}
    for at in ("entrance", "exit"):
        same = [(t, t) for t in TIERS]
        mixed = [(u, s) for u in TIERS for s in TIERS if u != s]
        out[at + "_same"] = [_cell(i, u, s, at) for i, (u, s) in enumerate(same + same)]
        out[at + "_mixed"] = [_cell(i, u, s, at) for i, (u, s) in enumerate(mixed)]
        # the other directions, one side belt only, no belt behind the entrance
        odd = [("w", {}), ("n", {}), ("s", {}), ("e", {"sides": 1}), ("e", {"sides": 2})]
        if at == "entrance":
            odd += [("e", {"nobelt": True}), ("e", {"unpaired": True})]
        out[at + "_odd"] = [_cell(i, t, t, at, d, **m)
                            for i, (t, (d, m)) in enumerate((t, o) for t in ("yellow", "turbo") for o in odd)]
        out[at + "_fine"] = [_cell(i, u, s, at) for i, (u, s) in enumerate(same + mixed)]
    # plain belts: the side belt onto a belt; all 16 pairs of speeds, each cell of plain_all in its own direction; plain_split:
    # a splitter's outputs are what ends beside the run; plain_hands: inserters feed the side belt
    pairs = [(u, s) for u in TIERS for s in TIERS]
    turn = [(p, "ewns"[(i + i // 4) % 4]) for i, p in enumerate(pairs)]
    out["plain_all"] = [_cell(i, u, s, "plain", d) for i, ((u, s), d) in enumerate(turn)]
    out["plain_one"] = [_cell(i, u, s, "plain", d, sides=1 + i % 2) for i, ((u, s), d) in enumerate(turn)]
    out["plain_fine"] = [_cell(i, u, s, "plain") for i, (u, s) in enumerate(pairs)]
    out["plain_split"] = [_cell(i, u, s, "plain", d, **{"from": '"%s"' % scenes.TIERS[s]["splitter"]})
                          for i, ((u, s), d) in enumerate(turn)]
    out["plain_hands"] = [_cell(i, u, s, "plain", d, hands=True) for i, ((u, s), d) in enumerate(turn)]
    # the committed test recordings (client/tests/data/belt_ug_join_*.json, `cut`): two cells each
    out["entrance_sample_fine"] = [_cell(0, "turbo", "fast", "entrance"), _cell(1, "yellow", "express", "entrance")]
    out["exit_sample_fine"] = [_cell(0, "turbo", "fast", "exit"), _cell(1, "yellow", "express", "exit")]
    out["plain_sample_fine"] = [_cell(0, "fast", "express", "plain"), _cell(1, "turbo", "express", "plain", sides=1)]
    return {k: CELL_LUA + (FINE_LUA if k.endswith("_fine") else "") + "\n".join(v) + DRIVE_LUA for k, v in out.items()}


def record(only: set[str], out: pathlib.Path, ticks: int, speed: float) -> None:
    det.BASE = out / "scratch"
    det.DATA, det.STATE = det.BASE / "data", det.BASE / "server.json"
    det.GAME_PORT, det.RCON_PORT, det.BRIDGE_UDP = GAME_PORT, RCON_PORT, None
    s = det.Server()
    s.start(fresh=True)
    try:
        for name, lua in catalog().items():
            if only and name not in only:
                continue
            p = s.scene(lua, ticks, out / (name + ".jsonl"), speed=speed, warm=60)
            print("%s: %.1f MB" % (name, p.stat().st_size / 1e6), flush=True)
    finally:
        s.stop()


class Stream:
    """A recording read a tick at a time (a scene is some GB when loaded whole): .lanes, and rows() gives each tick's
    [(lane, unique id, place)] as {segment: [(place in it, unique id)] front first} and {unique id: (segment, place)}."""

    def __init__(self, path: str):
        self.path = path
        with open(path, encoding="utf-8") as f:
            self.lanes = json.loads(f.readline())["lanes"]

    def rows(self, T):
        at = {j: (s.id, s.off[j]) for j, s in T.seg_of.items()}
        with open(self.path, encoding="utf-8") as f:
            for line in f:
                if line[0] != "[":
                    continue
                r = json.loads(line)
                segs, where = collections.defaultdict(list), {}
                for i in range(1, len(r), 5):
                    sid, off = at[r[i]]
                    segs[sid].append((off + r[i + 2], r[i + 1]))
                    where[r[i + 1]] = (sid, off + r[i + 2])
                for v in segs.values():
                    v.sort()
                yield segs, where


WORDS = ("in, nothing ahead closer than 64", "in, 64 behind the one ahead", "waits")


def says(main: list, s, left: int):
    """(where the rule lets the side item in or None, that word) with the main lane's items at `main`."""
    p = model.join_pos(main, s.N, s.limit, left, s.clear)
    return p, WORDS[2] if p is None else WORDS[0] if p == s.N - left else WORDS[1]


def judge(path: str, c: collections.Counter, shut: collections.Counter, far: dict, runs: list) -> None:
    """Every tick an item stood at the end of its side lane, ready to leave: what the rule says against what the game did
    (from the game's own state of the tick before, so one difference counts once). The game moves the main lane first or,
    more rarely, the side lane first: counted apart, and `runs` has when, a side lane a row."""
    r = Stream(path)
    T = topo.V2Topo(r)
    M = model.Model(T)
    predict.wire(T, M)
    L = r.lanes
    halves = [(j, m) for j, m in enumerate(L, 1) if m[2] == "underground-belt" and m[5] <= 2]
    sides, shuts = [], []
    for sg in T.segs:
        s, f = M.segs[sg.id], L[sg.lanes[0] - 1]
        if f[2] not in ("transport-belt", "splitter"):
            continue
        if s.end == "side":
            ms = T.segs[s.main.id]
            j = next(k for k in ms.lanes if ms.off[k] <= s.N < ms.off[k] + L[k - 1][6])
            m = L[j - 1]
            if m[2] == "underground-belt":
                at = "entrance" if m[3] == "input" else "exit"
            else:
                at = "upstream" if s.N - ms.off[j] > 128 else "downstream"
            sides.append((sg.id, s, at, [], f[2] == "splitter"))
            continue
        for j, m in halves:  # the lane that faces the hood
            if f[4] % 8 != m[4] % 8 and (abs(f[7][0] - (m[7][0] + m[9][0]) / 2)
                                         + abs(f[7][1] - (m[7][1] + m[9][1]) / 2) < 330):
                shuts.append((sg.id, "entrance" if m[3] == "input" else "exit"))
                shut[(shuts[-1][1], "lanes")] += 1
                break
    before = None
    for i, (now, W) in enumerate(r.rows(T)):
        if before is None:
            before = (now, W)
            continue
        was, V = before
        before = (now, W)
        for sid, at in shuts:
            a = was.get(sid)
            if a:
                shut[(at, "ticks an item stood at its end")] += a[0][0] == 0
                shut[(at, "items that left it")] += sum(1 for _, u in a if W.get(u, (sid,))[0] != sid)
        for sid, s, at, when, split in sides:
            a = was.get(sid)
            if not a or a[0][0] >= s.speed or a[0][1] not in W:
                continue
            old, u = a[0]
            ms, step = s.main.id, s.main.speed
            went = W[u][1] if W[u][0] == ms else None
            left = (s.speed - old) * step // s.speed or step  # (rounds down to nothing: a whole step)
            c[("left 0", at)] += (s.speed - old) * step < s.speed and went is not None
            here = [x for x in now.get(ms, []) if x[1] != u]
            # (what the other side lane put in on this tick was there before this one's turn, or not yet)
            new = [x for x in here if x[1] in V and V[x[1]][0] != ms]
            mains = [here] + ([[x for x in here if x not in new]] if new else [])
            key = (at, s.speed, step)
            word = next((w for p, w in (says(m, s, left) for m in mains) if p == went), None)
            old_main = was.get(ms, [])
            first = [old_main] + ([sorted(old_main + [(x[0] + step, x[1]) for x in new])] if new else [])
            other = None
            for m in first:
                p, w = says(m, s, left)
                # (then the main lane moves, the new item with it: a whole step, or less behind one that waits)
                if (p is None) == (went is None) and (p is None or p - step <= went < p):
                    other = w
            if went is not None:
                far.setdefault(at, collections.Counter())[went - s.N] += 1
            c[key + (word or ("side lane first" if other else "neither"),)] += 1
            if bool(word) != bool(other):
                k = "main" if word else "side"
                if when and when[-1][0] == k:
                    when[-1][2:] = [i, when[-1][3] + 1]
                else:
                    when.append([k, i, i, 1])
    for sid, s, at, when, split in sides:
        if any(k[0] == "side" for k in when):
            runs.append((pathlib.Path(path).stem, at, s.speed, s.main.speed, when))


def rule(paths: list[str]) -> None:
    c, shut, far, runs = collections.Counter(), collections.Counter(), {}, []
    for p in paths:
        judge(p, c, shut, far, runs)
    kinds = list(WORDS) + ["side lane first", "neither"]
    print("| piece | side -> main (steps a tick) | " + " | ".join(kinds) + " |")
    keys = sorted({x[:3] for x in c if len(x) == 4})
    for k in keys + [(at, "all") for at in sorted({k[0] for k in keys})]:
        n = [c[k + (w,)] if len(k) == 3 else sum(v for x, v in c.items() if len(x) == 4 and x[0] == k[0] and x[3] == w)
             for w in kinds]
        print("| %s | %s | %s |" % (k[0], "%d -> %d" % k[1:] if len(k) == 3 else "all", " | ".join(map(str, n))))
    for at, n in sorted(far.items()):
        print("%s: furthest back an item went in, past N: %s; with a leftover rounded to nothing: %d" % (
            at, sorted(n.items())[-4:], c[("left 0", at)]))
    for k, v in sorted(shut.items()):
        print("lane facing the hood:", *k, v)
    print("side lanes that some tick moved before the main lane: order, first and last tick, ticks that tell")
    for name, at, a, b, when in runs:
        print("  %s %s %d -> %d: %s" % (name, at, a, b, ", ".join("%s %d-%d (%d)" % tuple(x) for x in when[:12])))


def cut(rec: str, out: str, first: int, ticks: int) -> None:
    """`ticks` ticks from tick index `first` as tools/belt_sim/record.py's JSON."""
    head, rows, names, i = None, [], [], 0
    with open(rec, encoding="utf-8") as f:
        for line in f:
            if line[0] == "{":
                o = json.loads(line)
                head, names = (o, names) if o["kind"] == "meta" else (head, o["names"])
                continue
            if first <= i < first + ticks:
                rows.append(json.loads(line))
            i += 1
    pathlib.Path(out).write_text(json.dumps({"sample": "tick", "lanes": head["lanes"], "ticks": rows, "names": names,
                                             "rows": len(rows)}, separators=(",", ":")))


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("record")
    p.add_argument("--only", default="")
    p.add_argument("--out", default=str(HERE.parents[2] / "art-src" / "belt-v2" / "UGJ"))
    p.add_argument("--ticks", type=int, default=3000)
    p.add_argument("--speed", type=float, default=20)
    p = sub.add_parser("rule")
    p.add_argument("paths", nargs="+")
    p = sub.add_parser("cut")
    p.add_argument("rec")
    p.add_argument("out")
    p.add_argument("first", type=int)
    p.add_argument("ticks", type=int)
    a = ap.parse_args()
    if a.cmd == "cut":
        cut(a.rec, a.out, a.first, a.ticks)
    elif a.cmd == "record":
        record({x for x in a.only.split(",") if x}, pathlib.Path(a.out), a.ticks, a.speed)
    else:
        rule(a.paths)


if __name__ == "__main__":
    main()
