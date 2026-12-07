#!/usr/bin/env python3
"""Which item an inserter takes off a belt (belt-predict P5 client half, fix round), on a scratch headless Factorio 2.1:

    python tools/belt_live/takes.py run [--ticks 7200] [--warm 900] [--out <dir>]   build scenes/takes.lua, record, analyse
    python tools/belt_live/takes.py analyse <dir>                                   analyse a run again

Rows of an inserter feeding a machine from a belt (scenes/takes.lua: station M's two rows, belt speeds, standing,
sparse, west, a curve, long-handed across / towards / away, basic and bulk hands). On every take the scene writes
the pickup belt's items (both lanes) on the 3 ticks up to it and the hand's last 16 positions; the analysis names the
taken item (gone from the belt on the take's tick, not run off its exit) and scores rules for it: the rule the client
used (the 4th from the front of a packed lane, else the front one, on the lane of the row's first take), the item
nearest the pickup point, nearest the hand, and the rule written in docs/BELT-DETERMINISM.md section 10, by row,
inserter kind, lane (near / far) and belt state. Ports 37630 / 37631 (F3D_DET_PORTS), its own data folder, the
first free worker slot (art-src/alt/runs/window.lock.1-3; slot 2 ports 37700/37701, slot 3 37800/37801). Published Lua API only."""
from __future__ import annotations

import argparse
import collections
import json
import math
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
det.BASE = det.ROOT / "art-src" / "belt-p5c" / "det"
det.DATA = det.BASE / "data"
det.STATE = det.BASE / "server.json"
LOCKS = [pathlib.Path("I:/Factorio 3D/art-src/alt/runs/window.lock.%d" % k) for k in (1, 2, 3)]
SLOT_PORTS = {1: PORTS, 2: [37700, 37701], 3: [37800, 37801]}
STEP = {"transport-belt": 8, "fast-transport-belt": 16, "express-transport-belt": 24}


def lock():
    """The first free of the three worker slots (owner's rule): its lock file and its ports. Waits while all are taken."""
    for _ in range(480):
        for k, path in enumerate(LOCKS, 1):
            try:
                with open(path, "x") as fh:
                    fh.write("belt-p5c" + chr(10))
                det.GAME_PORT, det.RCON_PORT = SLOT_PORTS[k]
                print("slot %d, ports %s" % (k, SLOT_PORTS[k]), flush=True)
                return path
            except FileExistsError:
                continue
        print("all three worker slots taken, waiting", flush=True)
        time.sleep(30)
    raise SystemExit("no worker slot free")


def run(a):
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    held = lock()
    s = det.Server()
    try:
        s.start(fresh=True)
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        s.lua("P = %s" % (a.params or "{}"))
        info = s.lua((HERE / "scenes" / "takes.lua").read_text())
        if not info.strip().startswith("{"):
            raise SystemExit("scene: " + info[:600])
        (out / "info.json").write_text(info)
        t0 = s.tick()
        s.lua("game.speed = %g" % a.speed)
        s.wait_tick(t0 + a.warm + a.ticks)
        s.lua("game.tick_paused = true")
        time.sleep(0.5)
        shutil.copyfile(det.DATA / "script-output" / "takes.txt", out / "takes.txt")
        (out / "range.json").write_text(json.dumps({"from": t0 + a.warm, "to": t0 + a.warm + a.ticks}))
    finally:
        s.stop()
        held.unlink(missing_ok=True)
    analyse(out)


def parse_items(text):
    out = {}
    for w in text.split()[1:]:
        u, li, pos, x, y = w.split(":")
        out[int(u)] = (int(li), float(pos), float(x), float(y))
    return out


def events(d):
    rng = json.loads((d / "range.json").read_text()) if (d / "range.json").exists() else {"from": 0, "to": 1 << 40}
    cur = None
    for line in (d / "takes.txt").read_text().split("\n"):
        f = line.split(" ", 1)
        if not line:
            continue
        if f[0] == "T":
            _, t, row, c0, c1 = line.split()
            cur = {"t": int(t), "row": row, "c0": int(c0), "c1": int(c1), "belt": [], "hand": []}
        elif f[0] == "B" and cur is not None:
            parts = f[1].split(" ", 1)
            cur["belt"].append((int(parts[0]), parse_items(f[1])))
        elif f[0] == "H" and cur is not None:
            cur["hand"] = [tuple(float(v) for v in h.split(",")) for h in f[1].split()]
            if rng["from"] <= cur["t"] <= rng["to"]:
                yield cur
            cur = None


def lane_state(items, li, step):
    """packed (every gap 64 at the front 4), sparse, by the lane's items' positions (1/256)."""
    ps = sorted(round(p * 256) for (l, p, _x, _y) in items.values() if l == li)
    return ps


def rule_client(items, li):
    ps = sorted(((round(p * 256), u) for u, (l, p, _x, _y) in items.items() if l == li))
    if not ps:
        return None
    if len(ps) >= 4 and all(ps[k][0] - ps[k - 1][0] <= 68 for k in range(1, 4)):
        return ps[3][1]
    return ps[0][1]


def nearest(items, x, y, lanes=None):
    best = sorted(((math.hypot(ix - x, iy - y), u) for u, (l, _p, ix, iy) in items.items() if lanes is None or l in lanes))
    return best


def analyse(d):
    d = pathlib.Path(d)
    info = json.loads((d / "info.json").read_text())
    rows = {r[0]: r for r in info["rows"]}
    tally = collections.defaultdict(collections.Counter)
    first_lane = {}
    examples = collections.defaultdict(list)
    n_all = 0
    for ev in events(d):
        row = rows[ev["row"]]
        name, kind, px, py = row[0], row[1], row[2], row[3]
        belt = row[6]
        step = STEP.get(belt, 8)
        bt = dict(ev["belt"])
        t = ev["t"]
        if t - 1 not in bt or t not in bt:
            continue
        before, now = bt[t - 1], bt[t]
        gone = [u for u, v in before.items() if u not in now and round(v[1] * 256) > step + 1]
        if not gone:
            continue
        hx, hy = ev["hand"][-1][0], ev["hand"][-1][1]
        # the taken one: the gone item nearest the hand on the take's tick (a bulk hand takes several)
        taken = min(gone, key=lambda u: math.hypot(before[u][2] - hx, before[u][3] - hy))
        tl, tp = before[taken][0], round(before[taken][1] * 256)
        n_all += 1
        if name not in first_lane:
            first_lane[name] = tl
        key = name
        c = tally[key]
        c["takes"] += 1
        c["lane%d" % tl] += 1
        rc = rule_client(before, first_lane[name])
        c["client_rule"] += rc == taken
        npick = nearest(before, px, py)
        c["near_pick"] += bool(npick) and npick[0][1] == taken
        h1 = ev["hand"][-2] if len(ev["hand"]) >= 2 else ev["hand"][-1]
        nh = nearest(before, h1[0], h1[1])
        c["near_hand_t-1"] += bool(nh) and nh[0][1] == taken
        nl = nearest(before, px, py, {tl})
        c["near_pick_its_lane"] += bool(nl) and nl[0][1] == taken
        ps = lane_state(before, tl, step)
        packed = len(ps) >= 4 and all(b - a <= 68 for a, b in zip(ps, ps[1:4]))
        c["packed" if packed else "sparse"] += 1
        moved = t - 2 in bt and taken in bt[t - 2] and abs(bt[t - 2][taken][1] - before[taken][1]) > 1e-6
        c["moving" if moved else "standing"] += 1
        # the rule written in docs/BELT-DETERMINISM.md section 10: the hindmost item (highest line position) on the lane
        # of the row's first take, on the tick before; "unsure" when another item is within a tick's travel of it
        # (behind it on the same lane, or the next lane's front within a step of this lane's end)
        lane_items = sorted(((round(v[1] * 256), u) for u, v in before.items() if v[0] == first_lane[name]), reverse=True)
        back = lane_items[0][1] if lane_items else None
        c["back_rule"] += back == taken
        # the client applies it on the take's tick: unsure there when the lane's hindmost then is within a step of its end
        # (256 here, straight belts) and its items neither all moved nor all stood (BeltSim.pred_take_at)
        on_t = {u: round(v[1] * 256) for u, v in now.items() if v[0] == first_lane[name]}
        both = [u for u in on_t if u in before and before[u][0] == first_lane[name]]
        mv = sum(1 for u in both if on_t[u] < round(before[u][1] * 256))
        unsure = bool(on_t) and max(on_t.values()) >= 256 - step and 0 < mv < len(both)
        c["unsure"] += unsure
        if back != taken:
            c["back_wrong"] += 1
            if len(examples["wrong " + key]) < 4:
                examples["wrong " + key].append((t, tl, tp, [(v[0], round(v[1] * 256)) for v in sorted(before.values(), key=lambda v: (v[0], v[1]))],
                                                 (round(hx, 3), round(hy, 3)), (round(px, 3), round(py, 3))))
        # rank of the taken one from the lane's front, and its position
        order = sorted(round(v[1] * 256) for v in before.values() if v[0] == tl)
        c["rank%d" % (order.index(tp) + 1 if tp in order else 0)] += 1
        if len(examples[key]) < 6:
            examples[key].append((t, tl, tp, [(v[0], round(v[1] * 256)) for v in sorted(before.values(), key=lambda v: (v[0], v[1]))],
                                  (round(hx, 3), round(hy, 3)), (round(px, 3), round(py, 3))))
    tot = collections.Counter()
    for c in tally.values():
        tot.update(c)
    lines = ["takes analysed: %d; hindmost-item rule %d of %d (%.2f%%), unsure on the client (its hindmost within a step of the end, the lane neither moving whole nor standing) %d; client's old rule %d" % (
        n_all, tot["back_rule"], tot["takes"], 100 * tot["back_rule"] / max(1, tot["takes"]), tot["unsure"], tot["client_rule"])]
    for key in sorted(k for k in tally if not k.startswith("wrong ")):
        c = tally[key]
        n = c["takes"]
        row = rows[key]
        lines.append("== %s (%s, belt %s dir %s): takes %d; lanes %s; %s; client rule %.1f%%, nearest pickup point %.1f%% (its lane %.1f%%), "
                     "nearest hand t-1 %.1f%%; hindmost %.1f%% (unsure %d); rank from the front %s" % (
                         key, row[1], row[6], row[8], n, {k: v for k, v in c.items() if k.startswith("lane")},
                         {k: c[k] for k in ("packed", "sparse", "moving", "standing")},
                         100 * c["client_rule"] / n, 100 * c["near_pick"] / n, 100 * c["near_pick_its_lane"] / n,
                         100 * c["near_hand_t-1"] / n, 100 * c["back_rule"] / n, c["unsure"], {k: v for k, v in sorted(c.items()) if k.startswith("rank")}))
        for e in examples[key][:2] + examples["wrong " + key]:
            lines.append("   t %d: took lane %d at %d; belt %s; hand %s pickup %s" % e)
    text = "\n".join(lines)
    (d / "analysis.txt").write_text(text)
    print(text)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--ticks", type=int, default=7200)
    r.add_argument("--warm", type=int, default=900)
    r.add_argument("--speed", type=float, default=20)
    r.add_argument("--params", default="")
    r.add_argument("--out", default=str(det.ROOT / "art-src" / "belt-p5c" / "takes"))
    an = sub.add_parser("analyse")
    an.add_argument("dir")
    a = ap.parse_args()
    if a.cmd == "run":
        run(a)
    else:
        analyse(a.dir)


if __name__ == "__main__":
    main()
