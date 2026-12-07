#!/usr/bin/env python3
"""Loaders against their belts (belt/p4-loader, plan P4), on a scratch headless Factorio 2.1 server:

    python tools/belt_live/loaders.py run [--ticks 2400] [--warm 300] [--cost] [--out <dir>]   build scenes/loaders.lua, record, analyse
    python tools/belt_live/loaders.py analyse <dir>                                            analyse a run again

A run keeps info.json (the scene's loaders, their lanes' lengths and the belts next to them), loaders.txt (every tick
each named chest's item count), lanes.jsonl (det.py's recording of every lane, the loaders' own too), costs.txt (the
reads' costs, the game's profiler, 20,000 calls) and analysis.txt. Ports 37650 (game) / 37651 (RCON) on 127.0.0.1
(F3D_DET_PORTS="game,rcon" to change), its own data folder (art-src/belt-p4/det), the worker lock
art-src/alt/runs/window.lock. Published Lua API only."""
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

PORTS = [int(v) for v in os.environ.get("F3D_DET_PORTS", "37650,37651").split(",")]
det.GAME_PORT, det.RCON_PORT = PORTS[0], PORTS[1]
det.BASE = det.ROOT / "art-src" / "belt-p4" / "det"
det.DATA = det.BASE / "data"
det.STATE = det.BASE / "server.json"
LOCK = pathlib.Path(os.environ.get("F3D_WINDOW_LOCK", str(pathlib.Path(r"I:/Factorio 3D/art-src/alt/runs/window.lock"))))

COST = r"""
local l, c = E["free_express-loader"], E["free_express-loader_box"]
local inf = E.infinity_box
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
local inv = c.get_inventory(defines.inventory.chest)
local l1, l2 = l.get_transport_line(1), l.get_transport_line(2)
local nb = l.belt_neighbours.outputs[1]
local n1 = nb.get_transport_line(1)
time("empty loop", function() end)
time("chest.get_item_count()", function() x = c.get_item_count() end)
time("chest.get_item_count('iron-plate')", function() x = c.get_item_count("iron-plate") end)
time("chest.get_inventory(chest)", function() x = c.get_inventory(defines.inventory.chest) end)
time("inventory.get_item_count() (kept inventory)", function() x = inv.get_item_count() end)
time("inventory.is_empty()", function() x = inv.is_empty() end)
time("infinity chest get_item_count()", function() x = inf.get_item_count() end)
time("loader.loader_type", function() x = l.loader_type end)
time("loader.loader_container", function() x = l.loader_container end)
time("loader.get_filter(1)", function() x = l.get_filter(1) end)
time("loader.valid", function() x = l.valid end)
time("loader lane #line (kept line)", function() x = #l1 end)
time("loader lane get_detailed_contents", function() x = l1.get_detailed_contents() end)
time("loader both lanes get_detailed_contents", function() x = l1.get_detailed_contents() x = l2.get_detailed_contents() end)
time("next belt lane get_detailed_contents", function() x = n1.get_detailed_contents() end)
time("loader lane get_item_count()", function() x = l1.get_item_count() end)
time("loader.get_transport_line(1)", function() x = l.get_transport_line(1) end)
time("fill check: kept inventory count", function() x = inv.get_item_count() end)
time("fill check: loader + next belt lanes, both lanes (4 detailed)", function() x = l1.get_detailed_contents() x = l2.get_detailed_contents()
  x = n1.get_detailed_contents() x = nb.get_transport_line(2).get_detailed_contents() end)
local msg = {""}
for _, o in ipairs(out) do msg[#msg + 1] = o end
rcon.print(msg)
return "done"
"""


def lock():
    for _ in range(120):
        if not LOCK.exists():
            LOCK.write_text("belt-p4\n")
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
        info = s.lua((HERE / "scenes" / "loaders.lua").read_text())
        (out / "info.json").write_text(info)
        lf = det.DATA / "script-output" / "loaders.txt"
        s.record(a.ticks, out / "lanes.jsonl", speed=a.speed, warm=a.warm)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(lf, out / "loaders.txt")
        s.lua("game.tick_paused = false")
        s.lua("game.speed = 1")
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


def top(c, n=6):
    return ", ".join("%s: %d" % (k, v) for k, v in c.most_common(n))


def analyse(d):
    d = pathlib.Path(d)
    info = json.loads((d / "info.json").read_text())
    r = det.load(d / "lanes.jsonl")
    chests = info["chests"]
    counts = {}
    for line in (d / "loaders.txt").read_text().split("\n"):
        f = line.split()
        if len(f) == len(chests) + 1:
            counts[int(f[0])] = [int(v) for v in f[1:]]
    lanes_of = collections.defaultdict(dict)  # unit -> line index -> lane number
    for j, meta in enumerate(r.lanes, 1):
        lanes_of[meta[0]][meta[5]] = j
    # every uid's sightings: tick -> lane, pos, count, name
    seen = collections.defaultdict(list)
    for t, row in zip(r.ticks, r.rows):
        for j, its in row.items():
            for uid, pos, cnt, nid in its:
                seen[uid].append((t, j, pos, cnt, nid))
    t0, t1 = r.ticks[0], r.ticks[-1]
    L = ["recorded ticks %d-%d; t_refill %d, t_filter %d, t_empty %d; filter api %s, stack override api %s, max_belt_stack_size %s" % (
        t0, t1, info["t_refill"], info["t_filter"], info["t_empty"], info["filter_api"], info["stack_api"], info["stack_proto"])]
    for ld in info["loaders"]:
        name, unit, proto, typ, ltype, step, lines, nb, cont = ld
        L.append("== %s: %s (%s, %s), step %d/256 a tick, container %s" % (name, proto, typ, ltype, step, cont))
        L.append("   its lanes (index, line_length, total_segment_length): %s; next to it: %s" % (lines, nb))
        mine = lanes_of[unit]
        own = set(mine.values())
        nbu = [x[1] for x in nb]
        near = set(own)
        for u in nbu:
            near |= set(lanes_of[u].values())
        ci = chests.index(name + "_box") if (name + "_box") in chests else None
        if ltype == "output":
            # a put: an uid first seen on the loader's own lane
            puts = collections.defaultdict(list)
            for uid, sg in seen.items():
                tt, j, pos, cnt, nid = sg[0]
                if j in own and tt > t0:
                    li = [k for k, v in mine.items() if v == j][0]
                    puts[li].append((tt, pos, cnt, r.names[nid - 1], uid))
            for li in sorted(puts):
                ps = sorted(puts[li])
                gaps = collections.Counter(b[0] - a[0] for a, b in zip(ps, ps[1:]))
                L.append("   lane %d: %d puts; ticks between: %s; at pos: %s; stack: %s; items: %s" % (
                    li, len(ps), top(gaps, 6), top(collections.Counter(p[1] for p in ps), 4), top(collections.Counter(p[2] for p in ps), 3),
                    top(collections.Counter(p[3] for p in ps), 3)))
                # the gap to the item ahead on the loader's lane+the next belt at the put (the 64 rule)
                ahead = collections.Counter()
                for tt, pos, cnt, nm, uid in ps[:400]:
                    k = r.ticks.index(tt)
                    row = r.rows[k]
                    others = [x for x in row.get(mine[li], []) if x[0] != uid and x[1] > pos]
                    ahead[min(x[1] for x in others) - pos if others else -1] += 1
                L.append("        gap to the item ahead on the loader's lane at the put: %s" % top(ahead, 5))
            both = sorted(set(p[0] for li in puts for p in puts[li]))
            same = sum(1 for tt in both if all(any(p[0] == tt for p in puts[li]) for li in puts))
            L.append("   put ticks %d, of them both lanes the same tick %d" % (len(both), same))
            if ci is not None:
                dl = collections.Counter()
                for tt in range(t0 + 1, t1 + 1):
                    if tt in counts and tt - 1 in counts:
                        dl[counts[tt][ci] - counts[tt - 1][ci]] += 1
                n_put = sum(len(v) for v in puts.values())
                L.append("   chest count change a tick: %s; puts seen %d vs chest drop (excluding top-ups) ~" % (top(dl, 6), n_put))
                # chest drop vs puts over windows of 16 ticks, skipping windows with a top-up (+)
                ok = bad = 0
                put_ticks = collections.Counter(p[0] for li in puts for p in puts[li] for _ in range(p[2]))
                for w0 in range(t0 + 20, t1 - 20, 16):
                    if any(counts.get(x + 1, [0] * len(chests))[ci] > counts.get(x, [0] * len(chests))[ci] for x in range(w0, w0 + 16)):
                        continue
                    drop = counts[w0][ci] - counts[w0 + 16][ci]
                    np_ = sum(put_ticks[x] for x in range(w0 + 1, w0 + 17))
                    if drop == np_:
                        ok += 1
                    else:
                        bad += 1
                # the chest's drop against the lane: offset from each tick the chest went down to the nearest put tick
                offs = collections.Counter()
                pts = sorted(put_ticks)
                for tt in range(t0 + 1, t1 + 1):
                    if tt in counts and tt - 1 in counts and counts[tt][ci] < counts[tt - 1][ci] and pts:
                        near_t = min(pts, key=lambda x: abs(x - tt))
                        offs[near_t - tt] += 1
                L.append("   put tick minus the tick the chest went down: %s" % top(offs, 5))
                st = [p for li in puts for p in puts[li] if p[0] >= info.get("t_stack", 1e9)]
                if st:
                    L.append("   after the stack bonus: stacks %s" % top(collections.Counter(p[2] for p in st), 3))
                L.append("   16-tick windows without a top-up: chest drop == items put (same window): %d, differ %d" % (ok, bad))
                if name == "empty":
                    zero = [tt for tt in sorted(counts) if counts[tt][ci] == 0]
                    if zero:
                        last = max((p[0] for li in puts for p in puts[li] if p[0] < info["t_refill"]), default=None)
                        first_after = min((p[0] for li in puts for p in puts[li] if p[0] >= info["t_refill"]), default=None)
                        L.append("   chest empty first at %d; last put before refill %s; refill at %d, first put after %s" % (
                            zero[0], last, info["t_refill"], first_after))
        else:
            # a take: an uid last seen on the loader's own lane, never seen after
            takes = collections.defaultdict(list)
            for uid, sg in seen.items():
                tt, j, pos, cnt, nid = sg[-1]
                if j in own and tt < t1:
                    li = [k for k, v in mine.items() if v == j][0]
                    takes[li].append((tt + 1, pos, cnt, r.names[nid - 1]))
            for li in sorted(takes):
                ts = sorted(takes[li])
                gaps = collections.Counter(b[0] - a[0] for a, b in zip(ts, ts[1:]))
                L.append("   lane %d: %d takes; ticks between: %s; last pos before: %s; items %s" % (
                    li, len(ts), top(gaps, 6), top(collections.Counter(p[1] for p in ts), 4), top(collections.Counter(p[3] for p in ts), 3)))
            if ci is not None:
                full = [tt for tt in sorted(counts) if tt > t0 and counts[tt][ci] == counts[tt - 1][ci] if tt - 1 in counts]
                c_ = [counts[tt][ci] for tt in sorted(counts)]
                tk = sorted(p[0] for li in takes for p in takes[li])
                before = [x for x in tk if x < info["t_empty"]]
                after = [x for x in tk if x >= info["t_empty"]]
                L.append("   chest max %d; last take before empty %s; empty at %d; first take after %s; takes then %d" % (
                    max(c_) if c_ else -1, before[-1] if before else None, info["t_empty"], after[0] if after else None, len(after)))
                # where the front items stood while full
                if before:
                    k = r.ticks.index(min(t1, before[-1] + 30))
                    L.append("   lanes while full (30 ticks after the last take): %s" % {li: [x[1] for x in r.rows[k].get(mine[li], [])] for li in mine})
                dl = collections.Counter()
                for tt in range(t0 + 1, t1 + 1):
                    if tt in counts and tt - 1 in counts:
                        dl[counts[tt][ci] - counts[tt - 1][ci]] += 1
                L.append("   chest count change a tick: %s; takes %d (chest the same tick as the lane: see takes vs +)" % (top(dl, 5), len(tk)))
        # do uids cross from the loader to the next belt (one line)?
        cross = 0
        keep = 0
        for uid, sg in seen.items():
            js = [x[1] for x in sg]
            if any(j in own for j in js) and any(j in near - own for j in js):
                cross += 1
                for a, b in zip(sg, sg[1:]):
                    if a[1] != b[1] and (a[1] in own or b[1] in own):
                        keep += 1
                        break
        L.append("   ids seen on the loader's lane and the belt next to it (the same id across): %d" % cross)
    txt = "\n".join(L)
    (d / "analysis.txt").write_text(txt)
    print(txt)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("run")
    p.add_argument("--ticks", type=int, default=2400)
    p.add_argument("--warm", type=int, default=300)
    p.add_argument("--speed", type=float, default=20)
    p.add_argument("--cost", action="store_true")
    p.add_argument("--params", default=None)
    p.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-p4" / "run"))
    p = sub.add_parser("analyse")
    p.add_argument("dir")
    a = ap.parse_args()
    if a.cmd == "run":
        run(a)
    else:
        analyse(a.dir)


if __name__ == "__main__":
    main()
