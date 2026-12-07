#!/usr/bin/env python3
"""Machine chains against their belts (belt/p5-mach, plan P5), on a scratch headless Factorio 2.1 server:

    python tools/belt_live/mach.py run [--ticks 3600] [--warm 600] [--out <dir>]   build scenes/mach.lua, record, analyse
    python tools/belt_live/mach.py analyse <dir>                                    analyse a run again
    python tools/belt_live/mach.py cost                                             the reads' costs (game profiler, 20,000 calls)

A run keeps info.json (the scene's machines and inserters), mach.txt (every tick: each machine's crafting progress,
products finished, status, input/output counts; each inserter's hand), lanes.jsonl (det.py's recording of every
lane) and analysis.txt. Ports 37630 (game) / 37631 (RCON) on 127.0.0.1 (F3D_DET_PORTS="game,rcon" to change), its
own data folder (art-src/belt-p5/det), the worker lock art-src/alt/runs/window.lock. Published Lua API only."""
from __future__ import annotations

import argparse
import collections
import json
import os
import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import det  # noqa: E402

PORTS = [int(v) for v in os.environ.get("F3D_DET_PORTS", "37630,37631").split(",")]
det.GAME_PORT, det.RCON_PORT = PORTS[0], PORTS[1]
det.BASE = det.ROOT / "art-src" / "belt-p5" / "det"
det.DATA = det.BASE / "data"
det.STATE = det.BASE / "server.json"
LOCK = pathlib.Path(os.environ.get("F3D_WINDOW_LOCK", str(pathlib.Path(r"I:/Factorio 3D/art-src/alt/runs/window.lock"))))

COST = r"""
local m, i = E.fast, E.fast_o
local ti = E.take_i
local N = 20000
local out = {}
local function time(name, f)
  local p = helpers.create_profiler()
  for k = 1, N do f(k) end
  p.stop()
  p.divide(N)
  out[#out + 1] = {"", name, ": ", p, "\n"}
end
local x
time("empty loop", function() end)
time("machine.crafting_progress", function() x = m.crafting_progress end)
time("machine.products_finished", function() x = m.products_finished end)
time("machine.status", function() x = m.status end)
time("machine.is_crafting()", function() x = m.is_crafting() end)
time("machine.crafting_speed", function() x = m.crafting_speed end)
time("inserter.held_stack (and valid_for_read, count)", function() local h = i.held_stack x = h.valid_for_read and h.count end)
time("inserter.held_stack_position", function() x = i.held_stack_position end)
time("inserter.pickup_target", function() x = i.pickup_target end)
time("inserter.drop_target", function() x = i.drop_target end)
time("inserter.status", function() x = i.status end)
local line = i.drop_target.get_transport_line(2)
time("drop lane get_detailed_contents", function() x = line.get_detailed_contents() end)
time("put check: crafting_progress + products_finished", function() x = m.crafting_progress + m.products_finished end)
time("put check: progress + finished + hand count", function() local h = i.held_stack x = m.crafting_progress + m.products_finished + (h.valid_for_read and h.count or 0) end)
time("put check: progress + finished + hand + drop lane", function() local h = i.held_stack x = m.crafting_progress + m.products_finished + (h.valid_for_read and h.count or 0) x = line.get_detailed_contents() end)
local tm = E.take
local inv = tm.get_inventory(defines.inventory.crafter_input)
time("take check: source inventory get_item_count", function() x = inv.get_item_count() end)
time("take check: hand count + furnace progress + source count", function() local h = ti.held_stack x = (h.valid_for_read and h.count or 0) + tm.crafting_progress + inv.get_item_count() end)
local msg = {""}
for _, o in ipairs(out) do msg[#msg + 1] = o end
rcon.print(msg)
return "done"
"""


def lock():
    for _ in range(120):
        if not LOCK.exists():
            LOCK.write_text("belt-p5\n")
            return
        print("window.lock held (%s), waiting" % LOCK.read_text().strip(), flush=True)
        time.sleep(30)
    raise SystemExit("window.lock still held")


def run(a):
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    lock()
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        s.lua("P = %s" % (a.params or "{}"))
        info = s.lua((HERE / "scenes" / "mach.lua").read_text())
        (out / "info.json").write_text(info)
        mf = det.DATA / "script-output" / "mach.txt"
        s.record(a.ticks, out / "lanes.jsonl", speed=a.speed, warm=a.warm)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(mf, out / "mach.txt")
        s.lua("game.tick_paused = false")
        s.lua("game.speed = 1")
        # The game's UPS at speed 1 with the scene's per-tick writes still going (the lane recorder is done): average and
        # lowest over 2 s windows of 10 s. The recording itself runs fast-forward (--speed): its ticks are the game's
        # own whatever the wall clock, so its UPS says nothing; this says whether the scene's writes would hold 60.
        smp = []
        for _ in range(21):
            smp.append((time.perf_counter(), s.tick()))
            time.sleep(0.5)
        ups = (smp[-1][1] - smp[0][1]) / (smp[-1][0] - smp[0][0])
        low = min((smp[i + 4][1] - smp[i][1]) / (smp[i + 4][0] - smp[i][0]) for i in range(len(smp) - 4))
        (out / "ups.txt").write_text("UPS at speed 1 with the scene's per-tick writes: %.1f average, %.1f lowest (2 s)" % (ups, low))
        print((out / "ups.txt").read_text().strip())
        s.lua("game.tick_paused = true")
        if a.cost:
            (out / "costs.txt").write_text(s.cmd("/sc __belt-det__ RUN([==[" + det.one_line(COST) + "]==])", timeout=120))
    finally:
        s.stop()
        LOCK.unlink(missing_ok=True)
    analyse(out)


# ------------------------------------------------------------------ analysis
def series(d):
    m, i = collections.defaultdict(list), collections.defaultdict(list)
    for line in (d / "mach.txt").read_text().split("\n"):
        f = line.split()
        if len(f) == 10 and f[1] == "m":
            m[f[2]].append((int(f[0]), float(f[3]), int(f[4]), int(f[5]), int(f[6]), int(f[7]), int(f[8]), float(f[9])))
        elif len(f) == 7 and f[1] == "i":
            i[f[2]].append((int(f[0]), int(f[3]), float(f[4]), float(f[5]), int(f[6])))
    return m, i


def top(c, n=6):
    return ", ".join("%s: %d" % (k, v) for k, v in c.most_common(n))


def analyse(d):
    d = pathlib.Path(d)
    info = json.loads((d / "info.json").read_text())
    stn = info["status"]
    ms, hs = series(d)
    r = det.load(d / "lanes.jsonl")
    t_rec0, t_rec1 = r.ticks[0], r.ticks[-1]
    lanes_of = collections.defaultdict(list)
    for j, meta in enumerate(r.lanes, 1):
        lanes_of[meta[0]].append(j)
    # per tick: uid -> (lane, pos, count); every uid's first and last sight
    at = {}
    first = {}
    for t, row in zip(r.ticks, r.rows):
        cur = {}
        for j, its in row.items():
            for uid, pos, cnt, nid in its:
                cur[uid] = (j, pos, cnt)
                if uid not in first:
                    first[uid] = (t, j, pos, cnt, r.names[nid - 1])
        at[t] = cur
    windows = {"brownout": (info["t_low"], info["t_low"] + 300), "starve": (info["t_starve"], info["t_starve"] + 400),
               "module": (info["t_mod"], info["t_mod"] + 1), "recipe": (info["t_recipe"], info["t_recipe"] + 1)}
    lines = ["recorded ticks %d-%d; windows %s; mods %s" % (t_rec0, t_rec1, windows, info["mods"])]
    mi = {x[0]: x for x in info["mach"]}
    ii = {x[0]: x for x in info["ins"]}
    summary = {}
    for name, rows in ms.items():
        rows = [x for x in rows if t_rec0 <= x[0] <= t_rec1]
        meta = mi[name]
        lines.append("== %s: %s %s, recipe %s (energy %s, speed %s, quality %s)" % (name, meta[2], meta[1], meta[3], meta[4], meta[5], meta[6]))
        st = collections.Counter(stn.get(str(x[3]), str(x[3])) for x in rows)
        lines.append("   status: %s" % top(st, 8))
        # progress steps, wraps and their carry; finishes (products_finished up)
        steps = collections.Counter()
        carry = collections.Counter()
        fin = []
        for (t0, p0, f0, *_a), (t1, p1, f1, *_b) in zip(rows, rows[1:]):
            if f1 > f0:
                fin.append((t1, f1 - f0, p0, p1))
            if p1 < p0:
                continue
            if p1 > p0:
                steps[round(p1 - p0, 9)] += 1
        step = max(steps, key=steps.get) if steps else 0
        for t1, n, p0, p1 in fin:
            carry[round(p1 - (p0 + step - 1.0), 6) if p1 < p0 else "no wrap (%.4f -> %.4f)" % (p0, p1)] += 1
        lines.append("   progress steps a tick: %s" % top(steps, 4))
        lines.append("   finishes %d; after a finish, progress minus (before + step - 1): %s" % (len(fin), top(carry, 4)))
        gaps = collections.Counter(b[0] - a[0] for a, b in zip(fin, fin[1:]))
        lines.append("   ticks between finishes: %s" % top(gaps, 6))
        # finishes inside each window vs outside
        for w, (w0, w1) in windows.items():
            inside = [x for x in rows if w0 <= x[0] < w1 + 300]
            if inside and name in (w if w != "brownout" else name,):
                pass
        bw = windows["brownout"]
        bst = collections.Counter(stn.get(str(x[3]), str(x[3])) for x in rows if bw[0] <= x[0] < bw[1])
        bsteps = collections.Counter(round(b[1] - a[1], 6) for a, b in zip(rows, rows[1:]) if bw[0] <= b[0] < bw[1] and b[1] >= a[1])
        if bst:
            lines.append("   in the brownout: status %s; steps %s" % (top(bst, 3), top(bsteps, 4)))
        hand = hs.get(name + "_o")
        imeta = ii.get(name + "_o")
        if hand and imeta:
            summary[name] = chain_out(lines, name, hand, imeta, fin, rows, lanes_of, at, first, r, stn, t_rec0, t_rec1)
        hin = hs.get(name + "_i")
        if hin:
            chain_in(lines, name, hin, ii[name + "_i"], rows, lanes_of, at, r, stn, t_rec0, t_rec1)
    lines.append("")
    lines.append("summary (output chains): finish -> put ticks and put lanes: %s" % json.dumps(summary))
    text = "\n".join(lines)
    (d / "analysis.txt").write_text(text + "\n")
    print(text)


def lanes_at(r, x, y):
    """The recorded lanes whose middle is within 0.75 tile of (x, y): the belt on that tile's lines."""
    out = []
    for j, m in enumerate(r.lanes, 1):
        mx, my = m[8][0] / 256.0, m[8][1] / 256.0
        if abs(mx - x) < 0.75 and abs(my - y) < 0.75:
            out.append(j)
    return out


def near(x, y, px, py, eps=0.02):
    return abs(x - px) < eps and abs(y - py) < eps


def chain_out(lines, name, hand, meta, fin, mrows, lanes_of, at, first, r, stn, t0, t1):
    _, unit, kind, pux, puy, dx, dy, pt, dt = meta[:9]
    rs, es = meta[9], meta[10]
    hand = [x for x in hand if t0 <= x[0] <= t1]
    picks, drops, backs = [], [], []
    for a, b in zip(hand, hand[1:]):
        if b[1] > a[1]:
            picks.append((b[0], b[1] - a[1], a[1]))
        if b[1] < a[1]:
            drops.append((b[0], a[1] - b[1], b[1]))
    for td, _n, _left in drops:
        for x in hand:
            if x[0] > td and near(x[2], x[3], pux, puy):
                backs.append((td, x[0]))
                break
    belt_lanes = set(lanes_at(r, dx, dy))
    puts = sorted((v[0], v[1], v[2], v[3], v[4], u) for u, v in first.items() if v[1] in belt_lanes and v[0] > t0)
    # puts that came on the lane from behind are a feeder's: an item first seen at the drop belt's back edge
    lane_meta = {j: r.lanes[j - 1] for j in belt_lanes}
    mine = [p for p in puts if p[4] != "iron-ore"]
    # each drop to the belt item(s) it made: first seen at tick td or td + 1
    lag = collections.Counter()
    place = collections.Counter()
    for td, n, _left in drops:
        got = [p for p in mine if td - 1 <= p[0] <= td + 2]
        for p in got:
            lag[p[0] - td] += 1
            m = lane_meta[p[1]]
            place[("line %d" % m[5], p[2], "x%d" % p[3])] += 1
    # leg times: pick -> drop and drop -> back at the pickup spot
    legs_pd = collections.Counter()
    for tp, _n, _x in picks:
        nxt = next((d for d in drops if d[0] > tp), None)
        if nxt:
            legs_pd[nxt[0] - tp] += 1
    legs_dp = collections.Counter(b - a for a, b in backs)
    # finish -> pick: the hand takes from the output; finish's tick to the next pick
    fp = collections.Counter()
    for tf, n, _p0, _p1 in fin:
        nxt = next((p for p in picks if p[0] >= tf), None)
        if nxt:
            fp[nxt[0] - tf] += 1
    # what the hand waits for: the output count at each pick
    outs = {x[0]: x[6] for x in mrows}
    at_pick = collections.Counter((outs.get(tp - 1), n) for tp, n, _x in picks)
    hst = collections.Counter(stn.get(str(x[4]), str(x[4])) for x in hand)
    lines.append("   hand %s (rotation %.4f, extension %.4f): status %s" % (kind, rs, es, top(hst, 5)))
    lines.append("   picks %d (output count before, taken): %s" % (len(picks), top(at_pick, 6)))
    lines.append("   drops %d; drop -> item first on the belt (ticks): %s; where (line, pos 1/256, stack): %s" % (
        len(drops), top(lag, 4), top(place, 6)))
    lines.append("   legs: pick -> drop %s; drop -> back at pickup %s" % (top(legs_pd, 4), top(legs_dp, 4)))
    lines.append("   finish -> next pick %s" % top(fp, 8))
    pg = collections.Counter(b[0] - a[0] for a, b in zip(drops, drops[1:]))
    lines.append("   ticks between drops: %s" % top(pg, 8))
    # held over the belt: the hand at the drop spot with items for more than a tick
    waits = 0
    for a, b in zip(hand, hand[1:]):
        if a[1] > 0 and b[1] == a[1] and near(a[2], a[3], dx, dy) and near(b[2], b[3], dx, dy):
            waits += 1
    lines.append("   ticks the hand stood at the drop spot full: %d" % waits)
    return {"lag": dict(lag), "place": {str(k): v for k, v in place.items()}, "pick_drop": dict(legs_pd), "drop_back": dict(legs_dp)}


def chain_in(lines, name, hand, meta, mrows, lanes_of, at, r, stn, t0, t1):
    _, unit, kind, pux, puy, dx, dy, pt, dt = meta[:9]
    hand = [x for x in hand if t0 <= x[0] <= t1]
    pick_lanes = set(lanes_at(r, pux, puy))
    ins = {x[0]: x for x in mrows}
    takes = []
    for a, b in zip(hand, hand[1:]):
        if b[1] > a[1]:
            takes.append((b[0], b[1] - a[1]))
    which = collections.Counter()
    behind = collections.Counter()
    inv_at = collections.Counter()
    for tt, n in takes:
        prev, cur = at.get(tt - 1, {}), at.get(tt, {})
        gone = [(u, v) for u, v in prev.items() if v[0] in pick_lanes and u not in cur]
        for u, (j, pos, cnt) in gone:
            m = r.lanes[j - 1]
            # its place among the lane's items (1 = front)
            order = sorted(p for uu, (jj, p, c) in prev.items() if jj == j)
            which[("line %d" % m[5], pos // 16 * 16, "#%d" % (order.index(pos) + 1 if pos in order else 0))] += 1
            # the item behind it on the lane: how far it moved this tick
            back = [(p, uu) for uu, (jj, p, c) in prev.items() if jj == j and p > pos]
            if back:
                p2, u2 = min(back)
                if u2 in cur and cur[u2][0] == j:
                    behind[cur[u2][1] - p2] += 1
        mr = ins.get(tt - 1)
        if mr:
            inv_at[mr[5]] += 1
    drops = [b[0] for a, b in zip(hand, hand[1:]) if b[1] < a[1]]
    legs = collections.Counter()
    for tt, _n in takes:
        nxt = next((x for x in drops if x > tt), None)
        if nxt:
            legs[nxt - tt] += 1
    back = collections.Counter()
    for td in drops:
        for x in hand:
            if x[0] > td and near(x[2], x[3], pux, puy, 0.05):
                back[x[0] - td] += 1
                break
    hst = collections.Counter(stn.get(str(x[4]), str(x[4])) for x in hand)
    gaps = collections.Counter(b[0] - a[0] for a, b in zip(takes, takes[1:]))
    lines.append("   input hand %s: status %s" % (kind, top(hst, 5)))
    lines.append("   takes %d, %s a take; ticks between takes %s" % (len(takes), top(collections.Counter(n for _t, n in takes), 3), top(gaps, 6)))
    lines.append("   machine input count the tick before a take: %s" % top(inv_at, 8))
    lines.append("   item taken (line, pos//16*16, place from the front): %s" % top(which, 8))
    lines.append("   the item behind a taken one moved (1/256) that tick: %s" % top(behind, 5))
    lines.append("   legs: take -> drop into the machine %s; drop -> back at pickup %s" % (top(legs, 4), top(back, 4)))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("run")
    p.add_argument("--ticks", type=int, default=3600)
    p.add_argument("--warm", type=int, default=600)
    p.add_argument("--speed", type=float, default=20)
    p.add_argument("--params", default=None, help="the scene's P table, Lua")
    p.add_argument("--cost", action="store_true", help="the reads' costs after the run")
    p.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-p5" / "mach"))
    p = sub.add_parser("analyse")
    p.add_argument("dir")
    a = ap.parse_args()
    if a.cmd == "run":
        run(a)
    else:
        analyse(a.dir)


if __name__ == "__main__":
    main()
