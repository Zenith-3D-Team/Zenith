#!/usr/bin/env python3
"""Whether the bridge says as many items as the hands take: every `hsw` take record against real Factorio, headless.

    python tools/belt_live/hand_sums.py [--ticks 3600] [--old] [--save <zip> --focus x,y]

A stand-in client whose hello says `hp`, on a scratch Factorio 2.1 with this checkout's bridge. Rows: each bus inserter with its
stack (4, 4, 4, 12, 16) off a full belt into a chest, a machine, a belt and onto the ground, two items on one belt, and a stack
bonus raised half-way. Or a copy of a save, the hands within 64 tiles of --focus. A hand counts from its first record to its
last. exit 0: every hand within two swings (24 items) of the
game's and all of them within 2 %, 1: not, 2: nothing was compared. (Short by about 1 % on the bus: a hand that put its items down and
picked up again between two looks shows only what it holds now, so the first swing, or its last picks, are never seen.)
--old: with `/f3d-bs hand_held off`. Published Lua API only; ports 38136-38138, its own data folder."""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import shutil
import socket
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "v2"))
import g4_common  # noqa: E402
import det  # noqa: E402

SCENE = r"""
local f = game.forces.player
f.inserter_stack_size_bonus = 3
f.bulk_inserter_capacity_bonus = 11
f.belt_stack_size_bonus = 3
V.sum = {}
local n = 0
local function chest(x, y, item)
  local c = put("infinity-chest", x, y, "n")
  if item then c.infinity_container_filters = {{index = 1, name = item, count = 100, mode = "exactly"}} else c.remove_unfiltered_items = true end
end
local function row(kind, stack, belt, into)
  local y = (n % 12) * 11 - 60
  local x0 = math.floor(n / 12) * 22 - 22
  n = n + 1
  local long = kind == "long-handed-inserter"
  if into == "mixed" then
    run(x0, y, 14, "e", belt, "feed" .. n)
    every(8, string.format("local w = (math.floor(game.tick / 90) %% 2 == 0) and 'iron-plate' or 'copper-plate' feed(E[%q], 1, w) feed(E[%q], 2, w)", "feed" .. n, "feed" .. n))
  else
    source(x0, y, "e", "iron-plate") run(x0 + 1, y, 13, "e", belt)
  end
  if n % 2 == 0 then sink(x0 + 14, y, "e") end
  local hy = y + (long and 2 or 1)
  local dy = hy + (long and 2 or 1)
  if into == "machine" then
    local m = S.create_entity({name = "assembling-machine-3", position = {x0 + 6.5, dy + 1.5}, force = f, create_build_effect_smoke = false})
    m.set_recipe("iron-gear-wheel")
    put("bulk-inserter", x0 + 9, dy + 1, "w") chest(x0 + 10, dy + 1)
  elseif into == "belt" then
    run(x0 + 4, dy, 8, "e", belt) sink(x0 + 12, dy, "e")
  elseif into ~= "ground" then
    chest(x0 + 6, dy)
  end
  local h = put(kind, x0 + 6, hy, "n")
  h.inserter_stack_size_override = stack
  V.sum[#V.sum + 1] = {h = h, name = kind .. " " .. stack .. "|" .. belt .. "|" .. into}
end
for _, k in ipairs({{"inserter", 4}, {"long-handed-inserter", 4}, {"fast-inserter", 4}, {"bulk-inserter", 12}, {"stack-inserter", 16}}) do
  for _, into in ipairs({"chest", "machine", "belt", "ground", "mixed"}) do row(k[1], k[2], into == "chest" and "transport-belt" or "turbo-transport-belt", into) end
end
for _, k in ipairs({"inserter", "bulk-inserter"}) do
  row(k, 2, "fast-transport-belt", "chest")
  V.sum[#V.sum].name = V.sum[#V.sum].name .. ", raised to 4 or 12"
  V.sum[#V.sum].raise = k == "inserter" and 4 or 12
end
local eei = put("electric-energy-interface", -34, 2, "e")
eei.power_production = 1e9
eei.electric_buffer_size = 1e9
for yy = -66, 80, 11 do for xx = -28, 44, 14 do pcall(put, "substation", xx, yy + 5, "e") end end
return "ok"
"""

SAVE = r"""
V.sum = {}
for _, h in pairs(game.surfaces.nauvis.find_entities_filtered({type = "inserter", area = {{%d, %d}, {%d, %d}}})) do
  local p = h.pickup_target
  if p and p.valid and (p.type == "transport-belt" or p.type == "underground-belt" or p.type == "splitter") then
    local d = h.drop_target
    V.sum[#V.sum + 1] = {h = h, name = h.name .. "|" .. p.name .. "|" .. (d and d.valid and d.type or "nothing")}
  end
end
return "ok"
"""

# (the game: a hand's count up, or its item changed, between two ticks, is a take)
REC = r"""
local out = {}
for _, c in ipairs(V.sum) do
  local h = c.h
  if h.valid then
    local st = h.held_stack
    local n, item = 0, nil
    if st.valid_for_read then n, item = st.count, st.name end
    local d = (item == c.item or not c.item) and n - (c.n or 0) or n
    if c.n and d > 0 then out[#out + 1] = "[" .. h.unit_number .. "," .. game.tick .. "," .. d .. "]" end
    c.n, c.item = n, item
    if c.raise and game.tick >= V.raise then h.inserter_stack_size_override = c.raise c.raise = nil end
  end
end
if #out > 0 then helpers.write_file("hand_sums.jsonl", table.concat(out, "\n") .. "\n", true) end
"""


def listen(s, a, x, y):
    """The stand-in client's take records until --ticks are over: {unit: [(tick, count)]}"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    sock.settimeout(0.02)
    hello = {"t": "hello", "v": 1, "sid": "hand-sums", "w": 0, "bl": 1, "bs": 1, "hp": 1}
    view = [{"t": "focus", "x": x * 256, "y": y * 256, "r": 64}, {"t": "bfar", "r": 0, "n": 64, "m": 0}]
    said, end, last = collections.defaultdict(list), s.tick() + a.ticks, 0.0
    while True:
        if time.time() - last > 1.0:
            last = time.time()
            for m in (hello, *view):
                sock.sendto(json.dumps(m).encode(), ("127.0.0.1", det.BRIDGE_UDP))
            if s.tick() >= end:
                return said
        try:
            data, _ = sock.recvfrom(70000)
        except (socket.timeout, ConnectionError):
            continue
        for part in data.split(b"\n"):
            if not part.startswith(b"{"):
                continue
            m = json.loads(part)
            if m.get("t") == "welcome" and not hello["w"]:
                hello["w"], last = 1, 0.0
            if m.get("t") != "hsw":
                continue
            l = m["l"]
            for i in range(0, len(l), 11):
                if l[i] == 2:
                    said[l[i + 1]].append((l[i + 2], l[i + 4]))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--ticks", type=int, default=3600)
    ap.add_argument("--old", action="store_true")
    ap.add_argument("--save", default="")
    ap.add_argument("--focus", default="0,0")
    a = ap.parse_args()
    g4_common.configure_det(game_port=38136, rcon_port=38137, slot_name="scratch-hand-sums")
    det.BRIDGE_UDP = 38138
    x, y = (int(v) for v in a.focus.split(","))
    s = det.Server()
    try:
        if a.save:
            (det.DATA / "saves").mkdir(parents=True, exist_ok=True)
            shutil.copyfile(a.save, det.DATA / "saves" / "hand_sums.zip")
            s.start(save=str(det.DATA / "saves" / "hand_sums.zip"))
        else:
            s.start(fresh=True)
            s.lua("surface(true)")
        s.lua("game.speed = 1 game.tick_paused = false")
        s.lua(det.HELPERS)
        got = s.lua(SAVE % (x - 64, y - 64, x + 64, y + 64) if a.save else SCENE)
        if got.strip() != "ok":
            raise SystemExit("scene: " + got[:800])
        if not a.save:
            s.cmd('/sc __factorio-3d-bridge__ settings.global["f3d-surface"] = {value = "det"}')
        print("hand_held:", s.cmd("/f3d-bs hand_held " + ("off" if a.old else "on")).strip()[:100])
        s.lua('helpers.write_file("hand_sums.jsonl", "", false) V.raise = game.tick + %d' % (a.ticks // 2))
        s.lua("every(1, [=[" + det.one_line(REC) + "]=])")
        said = listen(s, a, x, y)
        print("the hands' counters:", *[w for w in s.cmd("/f3d-bs counts").split() if w.startswith("hand")])
        s.lua("game.tick_paused = true")
        time.sleep(1.0)
        names = dict(json.loads(s.lua("local o = {} for i, c in ipairs(V.sum) do o[i] = {c.h.unit_number, c.name} end return helpers.table_to_json(o)")))
        real = collections.defaultdict(list)
        for line in (det.DATA / "script-output" / "hand_sums.jsonl").read_text().splitlines():
            u, t, n = json.loads(line)
            real[u].append((t, n))
    finally:
        s.stop()
    rows, bad = collections.defaultdict(lambda: [0, 0, 0, 0]), []
    for u, r in said.items():
        if u not in names or len(r) < 3:
            continue
        t0, t1 = r[0][0], r[-1][0]
        a_, b_ = sum(n for t, n in r if t > t0), sum(n for t, n in real[u] if t0 < t <= t1)
        for i, v in enumerate((1, a_, b_, len(r))):
            rows[names[u]][i] += v
        if abs(a_ - b_) > max(24, 0.1 * b_):
            bad.append("%d %s: said %d, taken %d" % (u, names[u], a_, b_))
    for k, v in sorted(rows.items()):
        print("%-75s hands %3d records %5d said %6d taken %6d%s" % (k, v[0], v[3], v[1], v[2], "" if v[1] == v[2] else "  %+d" % (v[1] - v[2])))
    a_, b_ = sum(v[1] for v in rows.values()), sum(v[2] for v in rows.values())
    print("all: said %d, taken %d (%+.1f %%); %d hands out by more than a swing%s" % (a_, b_, 100.0 * (a_ - b_) / max(1, b_), len(bad), "".join("\n  " + x for x in bad[:12])))
    return 2 if not b_ else 1 if bad or abs(a_ - b_) > 0.02 * b_ else 0


if __name__ == "__main__":
    sys.exit(main())
