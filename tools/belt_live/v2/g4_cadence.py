#!/usr/bin/env python3
"""How a hand takes and puts a whole stack, item by item: every bus inserter x every belt speed, on a moving and on a standing full lane.

    python tools/belt_live/v2/g4_cadence.py run        build the rows on a scratch headless Factorio 2.1, record, analyse
    python tools/belt_live/v2/g4_cadence.py analyse    analyse the last run again

g4_takes.py says which item goes; this one says when: ticks between the items of one swing, from which place each, how far apart the
items beside the gap are afterwards and for how long, and the same for puts (moving empty lane, lane that backs up). Published Lua API
only. Ports 38134 / 38135, its own data folder. Results: art-src/belt-v2/G4/cadence."""
from __future__ import annotations

import collections
import json
import pathlib
import shutil
import statistics
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import g4_common  # noqa: E402
import det  # noqa: E402

STACK = {"inserter": 4, "long-handed-inserter": 4, "fast-inserter": 4, "bulk-inserter": 12, "stack-inserter": 16}
BELTS = {"transport-belt": 8, "fast-transport-belt": 16, "express-transport-belt": 24, "turbo-transport-belt": 32}

SCENE = r"""
local f = game.forces.player
f.inserter_stack_size_bonus = 3
f.bulk_inserter_capacity_bonus = 11
f.belt_stack_size_bonus = 0
V.cad = {}
local n = 0
local function chest(x, y, item)
  local c = put("infinity-chest", x, y, "n")
  if item then c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}} else c.remove_unfiltered_items = true end
end
local function row(kind, stack, belt, standing, puts)
  local y = n * 9
  n = n + 1
  local long = kind == "long-handed-inserter"
  local name = kind .. "|" .. belt .. "|" .. (standing and "standing" or "moving") .. "|" .. (puts and "put" or "take")
  if puts then run(0, y, 14, "e", belt, name .. "_feed") else source(0, y, "e", "iron-plate") run(1, y, 13, "e", belt, name .. "_feed") end
  if not standing then sink(14, y, "e") end
  local hy = y + (long and 2 or 1)
  chest(6, hy + (long and 2 or 1), puts and "iron-plate" or nil)
  local h = put(kind, 6, hy, puts and "s" or "n", {name = name})
  h.inserter_stack_size_override = stack
  local ps = {}
  for x = (puts and standing) and 3 or 4, 8 do
    local e = S.find_entities_filtered({position = {x + 0.5, y + 0.5}, type = "transport-belt"})[1]
    ps[#ps + 1] = e
  end
  V.cad[n] = {h = h, ps = ps, c = 0, name = name}
end
for kind, stack in pairs(ARG) do
  for _, belt in ipairs({"transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt"}) do
    for _, st in ipairs({false, true}) do row(kind, stack, belt, st, false) row(kind, stack, belt, st, true) end
  end
end
local eei = put("electric-energy-interface", -9, 2, "e")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = 0, n * 9 + 9, 9 do put("substation", -4, yy + 3, "e") put("substation", 10, yy + 4, "e") end
local out = {}
for i, c in ipairs(V.cad) do out[i] = {name = c.name, n = #c.ps} end
return helpers.table_to_json(out)
"""

# (per row and tick: the hand's count and both lanes' items on the five belts, tiles joined: place = 256 * belt number - place on it)
REC = r"""
local out = {}
local floor = math.floor
for i, c in ipairs(V.cad) do
  local st = c.h.held_stack
  local l = {i, game.tick, st.valid_for_read and st.count or 0}
  for li = 1, 2 do
    l[#l + 1] = -li
    for b, e in ipairs(c.ps) do
      for _, it in ipairs(e.get_transport_line(li).get_detailed_contents()) do
        l[#l + 1] = it.unique_id
        l[#l + 1] = 256 * b - floor(it.position * 256 + 0.5)
      end
    end
  end
  out[i] = "[" .. table.concat(l, ",") .. "]"
end
helpers.write_file("cadence.jsonl", table.concat(out, "\n") .. "\n", true)
"""


def folder():
    g4_common.configure_det(game_port=38134, rcon_port=38135, slot_name="scratch-cadence")
    out = g4_common.G4_ART / "cadence"
    out.mkdir(parents=True, exist_ok=True)
    return out


def run(warm=900, ticks=1500):
    out, s = folder(), det.Server()
    try:
        s.start(fresh=True)
        for code in ("game.speed = 1", "surface(true)", det.HELPERS):
            s.lua(code)
        arg = "{%s}" % ",".join('["%s"]=%d' % kv for kv in STACK.items())
        info = s.lua(SCENE.replace("ARG", arg))
        if not info.strip().startswith("["):
            raise SystemExit("scene: " + info[:800])
        (out / "info.json").write_text(info, encoding="utf-8")
        s.lua('helpers.write_file("cadence.jsonl", "", false) game.speed = 20')
        s.wait_tick(s.tick() + warm)
        s.lua("every(1, [=[" + det.one_line(REC) + "]=])")
        s.wait_tick(s.tick() + ticks)
        s.lua("game.tick_paused = true")
        time.sleep(1.0)
        shutil.copyfile(det.DATA / "script-output" / "cadence.jsonl", out / "cadence.jsonl")
    finally:
        s.stop()
    analyse()


def lanes(v):
    """{line: {uid: place}} of one row's record, and the hand's count."""
    got, li = {1: {}, 2: {}}, 1
    i = 3
    while i < len(v):
        if v[i] < 0:
            li, i = -v[i], i + 1
            continue
        got[li][v[i]] = v[i + 1]
        i += 2
    return v[2], got


def common(c, n=4):
    return " ".join("%sx%d" % kv for kv in c.most_common(n))


def analyse():
    out = folder()
    info = json.loads((out / "info.json").read_text(encoding="utf-8"))
    rows = collections.defaultdict(list)
    with open(out / "cadence.jsonl", encoding="utf-8") as f:
        for line in f:
            v = json.loads(line)
            rows[v[0]].append((v[1], *lanes(v)))
    for i, c in enumerate(info, 1):
        kind, belt, how, what = c["name"].split("|")
        r, speed, mid = rows[i], BELTS[belt], 256 * (c["n"] - 2)
        dts, whole, first, lane, amount, swing = (collections.Counter() for _ in range(6))
        places, gaps, lasts, moved = collections.defaultdict(list), [], [], []
        last, start, n = None, None, 0
        for (_, c0, a), (t, c1, b) in zip(r, r[1:]):
            d = c1 - c0 if what == "take" else c0 - c1
            if d <= 0:
                if d < 0:
                    if n:
                        swing[n] += 1
                        whole[last - start] += 1
                    n, start = 0, None
                continue
            old, new = (a, b) if what == "take" else (b, a)
            hit = [(li, u, p) for li in (1, 2) for u, p in old[li].items() if u not in new[li] and mid - 256 - speed - 1 <= p <= mid + speed + 1]
            amount[d] += 1
            if start is None:
                start = t
            else:
                dts[t - last] += 1
            last = t
            for li, u, p in hit[:d]:
                lane[li] += 1
                places[n].append(p - (mid - 256))
                if what == "take":  # (the two beside it: how far apart, and until when)
                    ahead = min((q for q in old[li].values() if q > p), default=None)
                    behind = max((q for q in old[li].values() if q < p), default=None)
                    if ahead is not None and behind is not None:
                        ua = next(k for k, q in old[li].items() if q == ahead)
                        ub = next(k for k, q in old[li].items() if q == behind)
                        k0, ends = t - r[0][0], None
                        for tt, _, x in r[k0:k0 + 200]:
                            if ua not in x[li] or ub not in x[li]:
                                break
                            if x[li][ua] - x[li][ub] <= 66:
                                ends = tt - t
                                break
                        gaps.append(ahead - behind)
                        lasts.append(ends)
                n += 1
        closed = [x for x in lasts if x is not None]
        text = "%-21s %-22s %-8s %-4s | swings of %s | ticks between items %s | first to last %s | lane %s" % (
            kind, belt, how, what, common(swing, 3), common(dts, 5), common(whole, 3), dict(lane))
        text += " | place on the tile by item " + " ".join("%d:%d" % (k + 1, statistics.median(v)) for k, v in sorted(places.items())[:6])
        if what == "take" and gaps:
            text += " | gap %d/256, closed in %s of %d after %s ticks" % (statistics.median(gaps), len(closed), len(lasts), statistics.median(closed) if closed else "-")
        print(text if amount else "%-21s %-22s %-8s %-4s | none: %s" % (kind, belt, how, what, "the lane is full and stands" if how == "standing" else "?"))


if __name__ == "__main__":
    if sys.argv[1:] not in (["run"], ["analyse"]):
        raise SystemExit(__doc__)
    run() if sys.argv[1] == "run" else analyse()
