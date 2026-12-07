#!/usr/bin/env python3
"""More drills for tools/bench/sched_load.py and sched_join.py: rows of electric mining drills on iron ore, each row
dropping onto one belt that ends in a sink, built south of the belt truth track's stations D and M (tools/
belt_truth_track.py; its BT helpers must be loaded: the track built first). A drill is two sources of the bridge's
schedule (its item and its productivity bar), so N drills are 2 N sources.

    drills_command(n)  ->  the RCON command that builds n drills (rows of ROW_DRILLS, y from Y0 down, x -62..62)

Rows are 9 tiles apart, inside a square of half side 72 round the middle of D and M for up to five rows (410 drills,
820 sources; with the track's own 180 that is 1,000). Power comes from the track's electric energy interface over
substations between the rows.
"""
from __future__ import annotations

import belt_truth_track as T

Y0 = 104
ROW_GAP = 9
X_FIRST, X_STEP, PER_SIDE = -61.5, 3, 41
ROW_DRILLS = 2 * PER_SIDE

LUA = r"""
local s, f = BT.s, BT.f
local want = %d
local rows = math.ceil(want / %d)
BT.clear(-70, %d - 6, 70, %d + rows * %d)
local function put(name, x, y, d)
  return s.create_entity({name = name, position = {x, y}, direction = d, force = f})
end
local made = 0
BT.more_drills = {}
for r = 0, rows - 1 do
  local by = %d + r * %d
  for x = -64, 63 do for y = by - 3, by + 3 do
    s.create_entity({name = "iron-ore", position = {x + 0.5, y + 0.5}, amount = 4000000000})
  end end
  for _, x in ipairs({-56, -40, -24, -8, 8, 24, 40, 56}) do put("substation", x, by - 4, 0) end
  BT.row("express-transport-belt", -64, 63, by, nil)
  for k = 0, %d - 1 do
    local x = %g + %d * k
    if made < want then BT.more_drills[#BT.more_drills + 1] = put("electric-mining-drill", x, by - 1.5, 8) made = made + 1 end
    if made < want then BT.more_drills[#BT.more_drills + 1] = put("electric-mining-drill", x, by + 2.5, 0) made = made + 1 end
  end
end
rcon.print("sched_scene: " .. made .. " drills in " .. rows .. " rows from y " .. %d)
"""

WORKING = r"""
local w, n = 0, 0
for _, e in ipairs(BT.more_drills or {}) do n = n + 1 if e.valid and e.status == defines.entity_status.working then w = w + 1 end end
rcon.print("sched_scene drills working " .. w .. "/" .. n)
"""


def drills_command(n: int) -> str:
    return T.sc(LUA % (n, ROW_DRILLS, Y0, Y0, ROW_GAP, Y0, ROW_GAP, PER_SIDE, X_FIRST, X_STEP, Y0))


def working_command() -> str:
    return T.sc(WORKING)
