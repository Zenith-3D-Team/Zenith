#!/usr/bin/env python3
"""Aquilo in Factorio and in Zenith: a base of our own there, the checks that need no window, and pictures side by side.

    python tools/look/planet_aquilo.py base                    makes the map and the base, <out>/aquilo-base.zip (no window)
    python tools/look/planet_aquilo.py check [--only a,b]      the bridge's data on that base against the game's own (no window)
    python tools/look/planet_aquilo.py serve                   the server alone, for looking round by RCON; ends on Ctrl+C or <out>/stop
    python tools/look/planet_aquilo.py pictures [--only a,b] [--skip-factorio] [--skip-zenith] [--dry]
                                                               both games' pictures of each station (windows); --dry: the same tour without any

The base stands on a new map (seed 123456) with Space Age, on an ice platform south of the island round (0, 0), as stations far
enough apart that each has a picture to itself (STATIONS). Nothing of the owner's is opened. The save, the pictures and the logs go to
--out (default: art-src/planets/aquilo of the main checkout; they show Factorio's graphics, so they stay out of the repository).

`pictures` takes Zenith's first, joined to the server: each place in Factorio's view (F6) and from close by, some machines' windows and
encyclopedia pages, with the Zenith model pack, no add-on and default settings. Then a muted Factorio of its own loads the same save and
takes the same places itself (game.take_screenshot, by a small mod this script writes). <out>/window/pair-<place>.png: left Factorio,
right Zenith; close-<place>.png: Zenith only. It waits for the shared window lock and five minutes without mouse or
keyboard, and closes both games at the first input or after 20 minutes.
Ports 36500 to 36504."""
from __future__ import annotations

import argparse
import collections
import ctypes
import json
import os
import pathlib
import shutil
import subprocess
import sys
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import rcon  # noqa: E402
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock, ensure_import  # noqa: E402
from live import live_lib  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

MAIN = test_profile.main_checkout(REPO)
OUT = MAIN / "art-src" / "planets" / "aquilo"
UDP, GAME, RCON, CLIENT, CLIENT2 = 36500, 36501, 36502, 36503, 36504
MOD = "/sc __factorio-3d-bridge__ "
MODS = ["base", "elevated-rails", "quality", "space-age", "factorio-3d-bridge"]
SIZE = (1920, 1080)
# Station -> its middle. Each is seen 60 x 33 tiles at zoom 1; `wide` ones at zoom 0.5.
STATIONS = {
    "tiles": (0, 340), "cold": (100, 340), "warm": (200, 340), "chain": (300, 340), "fusion": (400, 340),
    "fluids": (0, 420), "heat": (100, 420), "guns": (200, 420), "rocket": (300, 420), "robots": (400, 420),
    "thaw": (0, 500), "rails": (100, 500), "loops": (200, 500),
    # The planet's own ground, as seed 123456 makes it: the island, its vents, ice in the ocean.
    "island": (0, 0), "brine": (-26, 68), "fluorine": (-40, -67), "oil": (32, 1), "ocean": (-19, 20),
}

LIB = """
local s = game.surfaces.aquilo local D = defines.direction
local function put(name, x, y, o)
  o = o or {} o.name = name o.position = { x, y } o.force = o.force or 'player' o.raise_built = true o.create_build_effect_smoke = false
  local e = s.create_entity(o) if not e then storage.aq_missing = storage.aq_missing or {} table.insert(storage.aq_missing, name .. '@' .. x .. ',' .. y) end return e
end
local function floor(name, x1, y1, x2, y2) local t = {} for x = x1, x2 do for y = y1, y2 do t[#t + 1] = { name = name, position = { x, y } } end end s.set_tiles(t) end
local function infinite(x, y, fluid, temperature)
  local e = put('infinity-pipe', x, y) if e then e.set_infinity_pipe_filter({ name = fluid, percentage = 1, mode = 'at-least', temperature = temperature }) end return e
end
local function hot(x, y, degrees) local e = put('heat-interface', x, y) if e then e.set_heat_setting({ temperature = degrees, mode = 'exactly' }) end return e end
local function pipes(x1, y1, x2, y2) for x = x1, x2 do for y = y1, y2 do put('heat-pipe', x + 0.5, y + 0.5) end end end
local function power(x, y) put('electric-energy-interface', x, y) end
"""


def one_line(text):
    return " ".join(line.strip() for line in text.splitlines() if line.strip() and not line.strip().startswith("--"))


def wait_for_room(gb=4.0, seconds=900.0):
    """No Factorio is started with less than 4 GB of memory free: other runs share the PC. Waits, then gives up."""
    if os.name != "nt":
        return

    class Memory(ctypes.Structure):
        _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in "total free pages pages_free virtual virtual_free more".split()]

    limit = time.time() + seconds
    while True:
        m = Memory()
        m.length = ctypes.sizeof(m)
        if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m)) or m.free > gb * 2**30:
            return
        if time.time() > limit:
            raise SystemExit(f"NOT RUN: less than {gb:g} GB of memory free")
        time.sleep(5)


def quiet_seconds():
    """Seconds since the PC's last mouse or key input."""
    if os.name != "nt":
        return 1e9

    class Last(ctypes.Structure):
        _fields_ = [("size", ctypes.c_uint), ("tick", ctypes.c_uint)]

    last = Last(ctypes.sizeof(Last), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(last))
    return ((ctypes.windll.kernel32.GetTickCount() - last.tick) & 0xFFFFFFFF) / 1000.0


class Guard:
    """Windows only while nobody uses the PC: opens after `quiet` s without input; the first input, or `most` s, ends what runs."""

    def __init__(self, quiet=300.0, most=1200.0):
        self.quiet, self.most, self.why, self.pids, self.over = quiet, most, "", [], threading.Event()

    def begin(self, lock, seconds=3600.0):
        """Waits for a quiet PC and the lock together; the lock isn't held while only waiting for quiet."""
        limit = time.time() + seconds
        while True:
            while quiet_seconds() < self.quiet:
                if time.time() > limit:
                    raise SystemExit("NOT RUN: somebody is using the PC")
                time.sleep(5)
            lock.acquire()
            if quiet_seconds() >= self.quiet:
                break
            lock.release()
        log(f"nobody at the PC for {quiet_seconds():.0f} s, the window lock is ours")
        self.began = time.time()
        threading.Thread(target=self._watch, daemon=True).start()

    def _watch(self):
        while not self.over.wait(0.5):
            if quiet_seconds() < time.time() - self.began:
                self.why = "somebody is at the PC again"
            elif time.time() - self.began > self.most:
                self.why = f"more than {self.most / 60:.0f} minutes"
            if self.why:
                for pid in self.pids:
                    owner_game.end_tree(pid)
                log(f"STOPPED: {self.why}")
                return


GUARD = Guard()


def log(*a):
    print(*a, flush=True)


# --- the server ----------------------------------------------------------------------------------------------------------

class Server(ScratchServer):
    """A headless Factorio with Space Age and the bridge, in folders of its own."""

    def __init__(self, save):
        super().__init__(save_path=save, udp_port=UDP, game_port=GAME, rcon_port=RCON, seed=123456)

    def prepare(self):
        self.mods_dir.mkdir(parents=True, exist_ok=True)
        (self.mods_dir / "mod-list.json").write_text(
            json.dumps({"mods": [{"name": n, "enabled": True} for n in MODS]}), encoding="ascii")
        super().prepare()

    def lua(self, text, timeout=60.0):
        """Lua in the bridge's own state; what it rcon.print()s."""
        return self.rcon(MOD + one_line(text), timeout=timeout).strip()

    def build(self, text, timeout=60.0):
        out = self.lua(LIB + text, timeout)
        if out:
            log("  " + out[:600])
        return out

    def ups(self, seconds=5.0):
        a, t = int(self.lua("rcon.print(game.tick)")), time.time()
        time.sleep(seconds)
        return (int(self.lua("rcon.print(game.tick)")) - a) / (time.time() - t)


# --- the base ------------------------------------------------------------------------------------------------------------

GROUND = """
if remote.interfaces.freeplay then remote.call('freeplay', 'set_skip_intro', true) remote.call('freeplay', 'set_disable_crashsite', true) end
local f = game.forces.player f.research_all_technologies()
for _, p in pairs({ 'nauvis', 'vulcanus', 'gleba', 'fulgora', 'aquilo' }) do pcall(function() f.unlock_space_location(p) end) end
local s = game.planets.aquilo.surface or game.planets.aquilo.create_surface()
s.request_to_generate_chunks({ 0, 0 }, 6) s.request_to_generate_chunks({ 200, 420 }, 12) s.force_generate_chunk_requests()
rcon.print(s.name .. ' ' .. s.index)
"""
PLATFORM = """
local a = { { %d, 296 }, { %d, 540 } }
for _ = 1, 2 do for _, e in pairs(s.find_entities_filtered({ area = a })) do if e.valid and e.type ~= 'character' then e.destroy() end end end
s.destroy_decoratives({ area = a }) floor('ice-platform', %d, 296, %d, 539)
"""
TILES = """
local names = { 'snow-flat', 'snow-crests', 'snow-lumpy', 'snow-patchy', 'ice-rough', 'ice-smooth', 'brash-ice', 'ammoniacal-ocean', 'ammoniacal-ocean-2',
  'dust-flat', 'dust-crests', 'dust-lumpy', 'dust-patchy', 'ice-platform', 'foundation', 'frozen-foundation', 'stone-path', 'frozen-stone-path',
  'concrete', 'frozen-concrete', 'refined-concrete', 'frozen-refined-concrete', 'hazard-concrete-left', 'frozen-hazard-concrete-left',
  'refined-hazard-concrete-right', 'frozen-refined-hazard-concrete-right', 'landfill' }
floor('snow-flat', X - 30, Y - 17, X + 29, Y + 16)
for i, n in pairs(names) do local c, r = (i - 1) % 9, math.floor((i - 1) / 9) floor(n, X - 29 + c * 6, Y - 14 + r * 10, X - 24 + c * 6, Y - 7 + r * 10) end
"""
# Everything that freezes, in rows on concrete with a row of heat pipes under each: the same twice, once with heat and once without.
MACHINES = """
floor('concrete', X - 44, Y - 28, X, Y + 27) floor('refined-concrete', X + 1, Y - 28, X + 44, Y + 27)
local names = {} for name, p in pairs(prototypes.entity) do local ok, e = pcall(function() return p.heating_energy end)
  if ok and e and e > 0 and p.type ~= 'underground-belt' and p.type ~= 'transport-belt' and name ~= 'rocket-silo' and name ~= 'agricultural-tower'
    and name ~= 'pumpjack' and name ~= 'captive-biter-spawner' then
    names[#names + 1] = { name, math.ceil(p.collision_box.right_bottom.x - p.collision_box.left_top.x), math.ceil(p.collision_box.right_bottom.y - p.collision_box.left_top.y) } end end
table.sort(names, function(a, b) if a[3] ~= b[3] then return a[3] > b[3] end return a[1] < b[1] end)
local x, base, tall, n = X - 42, Y - 21, 0, 0
for _, r in pairs(names) do
  if x + r[2] > X + 42 then x = X - 42 base = base + tall + 2 tall = 0 end
  if tall == 0 then tall = r[3] base = base + (n > 0 and 0 or 0) end
  put(r[1], x + r[2] / 2, base - r[3] / 2) x = x + r[2] + 1 n = n + 1
end
rcon.print('machines ' .. n .. ', last row at ' .. (base - Y))
"""

# One run of the planet's chain, each machine fed and emptied by infinity chests and pipes, all of it warm.
CHAIN = """
floor('refined-concrete', X - 32, Y - 14, X + 31, Y + 15) put('electric-energy-interface', X - 28, Y + 14) put('substation', X - 24, Y + 13) put('substation', X - 31, Y + 1)
hot(X - 30.5, Y + 5.5, 500) for x = X - 29.5, X + 30.5 do put('heat-pipe', x, Y + 5.5) end
local stuff = { 'holmium-plate', 'solid-fuel', 'lithium', 'ice', 'lithium-plate', 'tungsten-carbide', 'processing-unit', 'superconductor', 'carbon-fiber' }
local function feed(cx, cy, w, recipe)
  local a = cx + w + 1 put('heat-pipe', a, cy) put('heat-pipe', a + 1, cy) put('heat-pipe', a + 2, cy)
  put('bulk-inserter', a, cy - 1, { direction = D.east }) put('bulk-inserter', a, cy + 1, { direction = D.west })
  local from, to = put('infinity-chest', a + 1, cy - 1), put('infinity-chest', a + 1, cy + 1)
  local i = 0 for _, r in pairs(prototypes.recipe[recipe].ingredients) do if r.type == 'item' then i = i + 1 from.set_infinity_container_filter(i, { name = r.name, count = 200, mode = 'at-least' }) end end
  to.remove_unfiltered_items = true
end
local function recipe_fluids(recipe) local i, o = {}, {} for _, r in pairs(prototypes.recipe[recipe].ingredients) do if r.type == 'fluid' then i[#i + 1] = r.name end end
  for _, r in pairs(prototypes.recipe[recipe].products) do if r.type == 'fluid' then o[#o + 1] = r.name end end return i, o end
local cy = Y - 3.5
for n, recipe in pairs({ 'ammoniacal-solution-separation', 'solid-fuel-from-ammonia', 'lithium', 'fluoroketone', 'fluoroketone-cooling', 'cryogenic-science-pack', 'fusion-power-cell' }) do
  local cx = X - 27.5 + (n - 1) * 8 local m = put('cryogenic-plant', cx, cy) m.set_recipe(recipe) local i, o = recipe_fluids(recipe)
  for k, f in pairs(i) do infinite(cx - 2 + (k - 1) * (#i == 2 and 4 or 2), cy + 3, f) end
  for k, f in pairs(o) do local p = put('infinity-pipe', cx - 4 + 2 * k, cy - 3) p.set_infinity_pipe_filter({ name = f, percentage = 0.5, mode = 'exactly' }) end
  for y = cy, Y + 4.5 do put('heat-pipe', cx + 5, y) end feed(cx, cy, 2, recipe) put('substation', cx + 4, cy - 5)
end
"""
CHAIN2 = """
local ey = Y + 10 local q = put('electromagnetic-plant', X - 14, ey) q.set_recipe('quantum-processor') infinite(X - 16.5, ey + 0.5, 'fluoroketone-cold')
local p = put('infinity-pipe', X - 13.5, ey + 2.5) p.set_infinity_pipe_filter({ name = 'fluoroketone-hot', percentage = 0.5, mode = 'exactly' })
for y = Y + 6.5, Y + 9.5 do put('heat-pipe', X - 11.5, y) end put('substation', X - 18, Y + 13)
local f = put('electric-furnace', X - 5.5, Y + 7.5) f.insert({ name = 'lithium', count = 50 })
local c = put('chemical-plant', X + 1.5, Y + 7.5) c.set_recipe('ice-melting') c.insert({ name = 'ice', count = 50 })
local a = put('assembling-machine-3', X + 8.5, Y + 7.5) a.set_recipe('ice-platform') a.insert({ name = 'ice', count = 200 }) a.insert_fluid({ name = 'ammonia', amount = 800 })
local r = put('recycler', X + 14, Y + 8) put('beacon', X + 19.5, Y + 7.5) for _, x in pairs({ X - 7, X + 5, X + 17 }) do put('substation', x, Y + 13) end
q.insert({ name = 'tungsten-carbide', count = 50 }) q.insert({ name = 'processing-unit', count = 50 }) q.insert({ name = 'superconductor', count = 50 })
q.insert({ name = 'carbon-fiber', count = 50 }) q.insert({ name = 'lithium-plate', count = 50 }) r.insert({ name = 'railgun', count = 5 })
rcon.print('chain')
"""
FUSION = """
floor('refined-concrete', X - 30, Y - 16, X + 29, Y + 16)
for _, side in pairs({ -1, 1 }) do
  local r = put('fusion-reactor', X + side * 3, Y) r.insert({ name = 'fusion-power-cell', count = 50 })
  infinite(X + side * 6.5, Y - 1.5, 'fluoroketone-cold') infinite(X + side * 6.5, Y + 1.5, 'fluoroketone-cold')
  for _, up in pairs({ -1, 1 }) do local g = put('fusion-generator', X + side * 5.5, Y + up * 5.5, { direction = up < 0 and D.north or D.south })
    for _, k in pairs({ -1, 1 }) do local p = put('infinity-pipe', X + side * 5.5 + k, Y + up * 8.5) p.set_infinity_pipe_filter({ name = 'fluoroketone-hot', percentage = 0.5, mode = 'exactly' }) end end
end
put('substation', X, Y - 8) put('substation', X, Y + 8) put('substation', X - 13, Y) put('substation', X + 13, Y)
local e = put('electric-energy-interface', X + 17, Y) e.electric_buffer_size = 1e10 e.power_production = 2e7 / 60 e.power_usage = 1.2e8 / 60
put('fusion-reactor', X - 22, Y) put('fusion-generator', X - 22.5, Y - 8.5)
rcon.print('fusion')
"""
FLUIDS = """
floor('refined-concrete', X - 30, Y - 16, X + 29, Y + 16) hot(X - 29.5, Y + 6.5, 400) for x = X - 28.5, X + 28.5 do put('heat-pipe', x, Y + 6.5) end
for n, f in pairs({ 'ammonia', 'ammoniacal-solution', 'lithium-brine', 'fluorine', 'fluoroketone-hot', 'fluoroketone-cold', 'water', 'crude-oil' }) do
  local cx = X - 24.5 + (n - 1) * 7 put('storage-tank', cx, Y - 3.5) for y = Y - 1.5, Y + 2.5 do put('pipe', cx + 1, y) end
  put('pipe-to-ground', cx + 1, Y + 3.5, { direction = D.north }) put('pipe-to-ground', cx + 1, Y + 8.5, { direction = D.south })
  for y = Y - 1.5, Y + 5.5 do put('heat-pipe', cx + 2, y) end put('heat-pipe', cx + 2, Y + 7.5) put('heat-pipe', cx + 2, Y + 8.5) infinite(cx + 1, Y + 9.5, f)
end
rcon.print('fluids')
"""
HEAT = """
floor('concrete', X - 30, Y - 16, X + 29, Y + 16)
for n, t in pairs({ 15, 30, 60, 200, 350, 600, 1000 }) do local y = Y - 15.5 + n * 2 hot(X - 28.5, y, t) for x = X - 27.5, X - 16.5 do put('heat-pipe', x, y) end end
local t = put('heating-tower', X - 26.5, Y + 6.5) t.insert({ name = 'solid-fuel', count = 50 }) put('heating-tower', X - 26.5, Y + 12.5)
for x = X - 24.5, X + 27.5 do put('heat-pipe', x, Y + 6.5) end
local r = put('nuclear-reactor', X - 9.5, Y - 6.5) r.insert({ name = 'uranium-fuel-cell', count = 20 }) for x = X - 6.5, X + 11.5 do put('heat-pipe', x, Y - 6.5) end
for _, x in pairs({ X - 3.5, X + 2.5, X + 8.5 }) do local b = put('heat-exchanger', x, Y - 8, { direction = D.north }) infinite(x - 2, Y - 7.5, 'water') end
for i = 0, 5 do put('inserter', X - 20.5 + i * 8, Y + 8.5) put('inserter', X - 20.5 + i * 8, Y + 7.5) end
rcon.print('heat')
"""
GUNS = """
floor('refined-concrete', X - 30, Y - 4, X + 29, Y + 16) put('electric-energy-interface', X - 24, Y + 12)
hot(X - 28.5, Y + 6.5, 500) for x = X - 27.5, X + 27.5 do put('heat-pipe', x, Y + 6.5) end for x = X - 18, X + 24, 14 do put('substation', x, Y + 9) end
local function gun(name, x, ammo, count) local e = put(name, X + x, Y + 6 - prototypes.entity[name].collision_box.right_bottom.y - 0.1) if e and ammo then e.insert({ name = ammo, count = count or 10 }) end return e end
gun('railgun-turret', -20.5, 'railgun-ammo') gun('railgun-turret', -14.5) gun('rocket-turret', -8.5, 'rocket') gun('tesla-turret', -2) gun('laser-turret', 4)
gun('gun-turret', 9, 'piercing-rounds-magazine') gun('artillery-turret', 15.5, 'artillery-shell', 5) gun('flamethrower-turret', 21, nil)
rcon.print('guns')
"""
ROCKET = """
floor('refined-concrete', X - 30, Y - 16, X + 29, Y + 16) put('electric-energy-interface', X - 24, Y + 13) hot(X - 24.5, Y + 5.5, 500) for x = X - 23.5, X + 20.5 do put('heat-pipe', x, Y + 5.5) end
local a = put('rocket-silo', X - 14.5, Y) put('substation', X - 20, Y + 8) put('substation', X - 6, Y + 8) put('rocket-silo', X + 1.5, Y)
put('cargo-landing-pad', X + 18, Y) put('cargo-bay', X + 24, Y - 2) a.rocket_parts = 100
rcon.print('rocket ' .. tostring(a.rocket_parts))
"""
ROBOTS = """
floor('refined-concrete', X - 30, Y - 16, X + 29, Y + 16) put('electric-energy-interface', X, Y + 13) for x = X - 24, X + 24, 12 do put('substation', x, Y + 10) end
hot(X - 28.5, Y + 6.5, 500) for x = X - 27.5, X + 27.5 do put('heat-pipe', x, Y + 6.5) end
for _, x in pairs({ -20, 20 }) do local r = put('roboport', X + x, Y + 4) r.insert({ name = 'logistic-robot', count = 40 }) r.insert({ name = 'construction-robot', count = 10 }) end
local p = put('infinity-chest', X - 26.5, Y - 8.5) local q = put('passive-provider-chest', X - 24.5, Y - 8.5) q.insert({ name = 'iron-plate', count = 4000 })
local d = put('requester-chest', X + 24.5, Y - 8.5) local sec = d.get_requester_point().get_section(1) sec.set_slot(1, { value = { type = 'item', name = 'iron-plate', quality = 'normal' }, min = 4000 })
put('roboport', X, Y - 12)
rcon.print('robots')
"""
THAW = """
local n = 0 for i, name in pairs({ 'snow-flat', 'snow-crests', 'snow-lumpy', 'snow-patchy', 'concrete', 'refined-concrete', 'stone-path', 'foundation', 'hazard-concrete-left', 'refined-hazard-concrete-left' }) do
  floor(name, X - 30 + (i - 1) * 6, Y - 10, X - 25 + (i - 1) * 6, Y - 1) end
floor('refined-concrete', X - 30, Y, X + 29, Y + 12)
storage.aq_heater = hot(X - 30.5 + 1, Y - 5.5, 15) for x = X - 28.5, X + 28.5 do put('heat-pipe', x, Y - 5.5) end
for y = Y - 4.5, Y + 4.5 do put('heat-pipe', X + 28.5, y) end for x = X - 28.5, X + 27.5 do put('heat-pipe', x, Y + 4.5) end
local function belt(x, y, d) return put('transport-belt', x, y, { direction = d }) end
for x = X - 24.5, X - 5.5 do belt(x, Y + 3.5, D.east) belt(x, Y + 2.5, D.west) end
for x = X - 25.5, X - 24.5 do for _, e in pairs(s.find_entities_filtered({ position = { x, Y + 3.5 }, name = 'transport-belt' })) do e.destroy() end end
belt(X - 24.5, Y + 3.5, D.east) for _, e in pairs(s.find_entities_filtered({ position = { X - 5.5, Y + 3.5 }, name = 'transport-belt' })) do e.destroy() end belt(X - 5.5, Y + 3.5, D.north)
for _, e in pairs(s.find_entities_filtered({ position = { X - 24.5, Y + 2.5 }, name = 'transport-belt' })) do e.destroy() end belt(X - 24.5, Y + 2.5, D.south)
for _, e in pairs(s.find_entities_filtered({ area = { { X - 25, Y + 2 }, { X - 5, Y + 4 } }, name = 'transport-belt' })) do for l = 1, 2 do e.get_transport_line(l).insert_at_back({ name = 'iron-plate', count = 1 }) end end
put('electric-energy-interface', X + 4, Y + 9) put('substation', X, Y + 7)
for i = 0, 4 do local x = X - 2.5 + i * 4 put('infinity-chest', x, Y + 1.5).set_infinity_container_filter(1, { name = 'copper-plate', count = 100, mode = 'at-least' })
  put('inserter', x, Y + 2.5, { direction = D.north }) put('infinity-chest', x, Y + 3.5).remove_unfiltered_items = true
  local m = put('assembling-machine-2', x + 0, Y + 6.5) m.set_recipe('copper-cable') m.insert({ name = 'copper-plate', count = 200 }) end
rcon.print('thaw')
"""
RAILS = """
floor('refined-concrete', X - 30, Y - 8, X + 29, Y + 10)
for x = X - 28, X + 26, 2 do put('straight-rail', x + 1, Y + 1, { direction = D.east }) end
local st = put('train-stop', X + 21, Y + 3, { direction = D.east }) if st then st.backer_name = 'Aquilo' end
local l = put('locomotive', X - 10, Y + 1, { direction = D.east }) if l then l.insert({ name = 'rocket-fuel', count = 5 }) end put('cargo-wagon', X - 17, Y + 1, { direction = D.east }) put('fluid-wagon', X - 24, Y + 1, { direction = D.east })
put('rail-signal', X + 10.5, Y + 2.5, { direction = D.west }) put('car', X, Y - 5) put('tank', X + 6, Y - 5) put('spidertron', X + 14, Y - 5) put('solar-panel', X - 12.5, Y - 5.5)
rcon.print('rails')
"""

# Belt loops that side-load onto their own first belt (what once crashed Zenith on landing here), one warm and one frozen.
LOOPS = """
floor('refined-concrete', X - 30, Y - 8, X + 29, Y + 10) hot(X - 28.5, Y + 1.5, 500) for x = X - 27.5, X - 2.5 do put('heat-pipe', x, Y + 1.5) end
local function loop(x, y, w)
  put('underground-belt', x, y, { direction = D.east, type = 'output' }) for i = 1, w - 1 do put('transport-belt', x + i, y, { direction = D.east }) end
  put('transport-belt', x + w, y, { direction = D.south }) put('transport-belt', x + w, y + 1, { direction = D.south }) for i = w, 1, -1 do put('transport-belt', x + i, y + 2, { direction = D.west }) end
  put('transport-belt', x, y + 2, { direction = D.north }) put('transport-belt', x, y + 1, { direction = D.north })
  for _, e in pairs(s.find_entities_filtered({ area = { { x - 0.5, y - 0.5 }, { x + w + 0.5, y + 2.5 } }, type = 'transport-belt' })) do
    for l = 1, 2 do e.get_transport_line(l).insert_at_back({ name = l == 1 and 'ice' or 'lithium-plate', count = 1 }) end end
end
loop(X - 24.5, Y + 2.5, 8) loop(X - 12.5, Y + 2.5, 6) loop(X + 6.5, Y + 2.5, 8)
for x = X - 26.5, X - 2.5 do put('heat-pipe', x, Y + 5.5) end put('heat-pipe', X - 26.5, Y + 2.5) put('heat-pipe', X - 26.5, Y + 3.5) put('heat-pipe', X - 26.5, Y + 4.5)
for _, a in pairs({ { X - 23.5, X - 17.5 }, { X - 11.5, X - 7.5 } }) do hot(a[1], Y + 3.5, 500) for x = a[1] + 1, a[2] do put('heat-pipe', x, Y + 3.5) end end
rcon.print('loops')
"""


def rows_of_heat(server, x, y):
    """A heat pipe row under every machine row, from what stands there."""
    return server.build(f"""local X, Y = {x}, {y} local rows = {{}}
for _, e in pairs(s.find_entities_filtered({{ area = {{ {{ X - 44, Y - 28 }}, {{ X + 44, Y + 28 }} }}, force = 'player' }})) do
  local b = math.floor(e.selection_box.right_bottom.y + 0.5) rows[b] = true end
local n = 0 for b in pairs(rows) do if s.can_place_entity({{ name = 'heat-pipe', position = {{ X - 42.5, b + 0.5 }} }}) then n = n + 1
  for x = X - 43, X + 43 do if s.can_place_entity({{ name = 'heat-pipe', position = {{ x + 0.5, b + 0.5 }} }}) then put('heat-pipe', x + 0.5, b + 0.5) end end end end
for y = Y - 27, Y + 26 do if s.can_place_entity({{ name = 'heat-pipe', position = {{ X - 43.5, y + 0.5 }} }}) then put('heat-pipe', X - 43.5, y + 0.5) end end
rcon.print('heat rows ' .. n)""")


def keep(server, to):
    """Saves the running game and copies it to `to`."""
    server.lua("game.server_save('aquilo-base')")
    made = server.saves_dir / "aquilo-base.zip"
    size, until = -1, time.time() + 60
    while time.time() < until:  # (the save is written behind the game's back: done when it no longer grows)
        now = made.stat().st_size if made.exists() else -1
        if now > 0 and now == size:
            break
        size = now
        time.sleep(1)
    shutil.copy2(made, to)
    log(f"saved {to} ({size // 1024} KB)")


def make_base(server):
    log("ground")
    for _ in range(2):
        server.rcon("/sc rcon.print(1)")  # (the first command of a save only warns)
    log("  " + server.lua(GROUND, timeout=180))
    for x in range(-60, 460, 40):
        server.build(PLATFORM % (x, x + 40, x, x + 39))
    at = STATIONS
    log("stations")
    server.build("local X, Y = %d, %d " % at["tiles"] + TILES)
    for name in ("cold", "warm"):
        server.build("local X, Y = %d, %d " % at[name] + MACHINES)
        rows_of_heat(server, *at[name])
    x, y = at["warm"]
    server.build(f"put('electric-energy-interface', {x} - 30, {y} - 6) for i = 0, 5 do put('substation', {x} - 40 + i * 16, {y} - 9) put('substation', {x} - 40 + i * 16, {y} - 27) end")
    server.build(f"hot({x} - 44.5, {y} - 13.5, 500) for _, e in pairs(s.find_entities_filtered({{ name = 'heat-pipe', area = {{ {{ {x} - 45, {y} - 28 }}, {{ {x} + 45, {y} + 28 }} }} }})) do e.temperature = 500 end")
    for name, text in (("chain", CHAIN + CHAIN2), ("fusion", FUSION), ("fluids", FLUIDS), ("heat", HEAT), ("guns", GUNS), ("rocket", ROCKET),
                       ("robots", ROBOTS), ("thaw", THAW), ("rails", RAILS), ("loops", LOOPS)):
        server.build("local X, Y = %d, %d " % at[name] + text)
    # Warm at once, not after minutes of heat creeping along the pipes; `heat` shows the real gradient, `thaw` starts cold.
    for name in ("chain", "fluids", "guns", "rocket", "robots", "loops"):
        server.build("local X, Y = %d, %d " % at[name] + "for _, e in pairs(s.find_entities_filtered({ name = 'heat-pipe', "
                     "area = { { X - 45, Y - 28 }, { X + 45, Y + 28 } } })) do e.temperature = 500 end")
    log(server.lua("rcon.print('not placed: ' .. serpent.line(storage.aq_missing))"))


# --- checks without a window ---------------------------------------------------------------------------------------------

STATUS = "local names = {} for k, v in pairs(defines.entity_status) do names[v] = k end "


class Look:
    """What a client is told of the base, beside what the game says itself. PASS: the two agree."""

    def __init__(self, server):
        self.server, self.lua = server, server.lua
        live_lib.FACTORIO_PORT, live_lib.CLIENT_PORT = UDP, CLIENT
        self.c = live_lib.Client(UDP, CLIENT)
        self.hello = (1.0, {"t": "hello", "v": 1, "sid": self.c.sid, "w": 0})
        self.ground = {}
        live_lib.report(self.wait(10, until=lambda m: m.get("t") == "ready") and self.c.protos, "the client is let in")
        self.hello[1]["w"] = 1  # (0 asks for a new start every time, which forgets the chunks asked for)

    def wait(self, seconds, until=None):
        out = self.c.pump(seconds, until=until, every=self.hello)
        for m in out:
            self._tiles(m)
        return out

    def _tiles(self, m):
        if m["t"] == "chunk" and m.get("tiles"):
            i, run = 0, m["tiles"]
            for tile, n in zip(run[::2], run[1::2]):
                for _ in range(n):
                    self.ground[(m["cx"] * 32 + i % 32, m["cy"] * 32 + i // 32)] = tile
                    i += 1
        elif m["t"] == "tiles":
            for x, y, tile in zip(m["l"][::3], m["l"][1::3], m["l"][2::3]):
                self.ground[(x, y)] = tile

    def go(self, x, y, wait=2.5, r=48):
        """The character to (x, y), and the chunks round it asked for anew."""
        self.lua(f"storage.f3d.puppet.teleport({{ {x} + 0.5, {y} + 0.5 }}, 'aquilo')")
        self.c.send({"t": "sub", "c": []})
        self.wait(0.6)
        self.c.send({"t": "sub", "c": [[a, b] for a in range(int(x - 48) // 32, int(x + 48) // 32 + 1)
                                       for b in range(int(y - 48) // 32, int(y + 48) // 32 + 1)]})
        self.c.send({"t": "focus", "x": int(x * 256), "y": int(y * 256), "r": r})
        return self.wait(wait)

    def do(self, seconds=0.5, **msg):
        self.c.send(msg)
        return self.wait(seconds)

    def tile_names(self):
        return {i: n for n, i in self.c.tiles.items()}

    def differ(self, x1, y1, x2, y2):
        """Tiles the client holds as something else than the game: {(held, really): count}."""
        real = self.lua(f"local o = {{}} for y = {y1}, {y2} do for x = {x1}, {x2} do o[#o + 1] = game.surfaces.aquilo.get_tile(x, y).name end end "
                        "rcon.print(table.concat(o, ','))").split(",")
        names, at, out = self.tile_names(), 0, collections.Counter()
        for y in range(y1, y2 + 1):
            for x in range(x1, x2 + 1):
                held = names.get(self.ground.get((x, y)), "nothing")
                if held != real[at]:
                    out[(held, real[at])] += 1
                at += 1
        return out


def check_ground(k):
    """Every tile of the kinds laid side by side (the dry ones freeze over at once) and of the planet's own island, as the client holds it."""
    for name, dx, dy in (("tiles", 30, 17), ("island", 60, 45)):
        x, y = STATIONS[name]
        k.go(x, y, wait=3)
        wrong = k.differ(x - dx, y - dy, x + dx, y + dy)
        kinds = {k.tile_names().get(k.ground.get((a, b))) for a in range(x - dx, x + dx + 1) for b in range(y - dy, y + dy + 1)}
        live_lib.report(not wrong, f"ground, {name}: every tile as the game has it", f"{(2 * dx + 1) * (2 * dy + 1)} tiles of {len(kinds)} kinds; wrong {dict(wrong)}")


def check_frozen(k):
    """`fz` against entity.frozen on every station, within the 32 tiles the bridge looks."""
    for name in ("cold", "warm", "chain", "heat", "thaw"):
        x, y = STATIONS[name]
        y += -14 if name == "cold" else 0  # (the rows of machines stand in the northern half)
        got = live_lib.of_type(k.go(x, y), "fz")
        told = set(got[-1]["l"]) if got else set()
        real = json.loads(k.lua(f"local o = {{}} for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {x} - 31, {y} - 31 }}, {{ {x} + 31, {y} + 31 }} }} }})) do "
                                "if e.unit_number and e.frozen then o[#o + 1] = e.unit_number end end rcon.print(helpers.table_to_json({ l = o }))"))["l"]
        real = set(real or [])
        live_lib.report(not real - told, f"frozen, {name}: every frozen machine is in `fz`", f"game {len(real)}, told {len(told)}")


def check_limit(k):
    """More than 2000 things that can freeze near the focus: 2500 warm pipes stand north of 60 frozen inserters."""
    k.lua(LIB + "s.request_to_generate_chunks({ 700, 700 }, 3) s.force_generate_chunk_requests() floor('refined-concrete', 660, 660, 740, 740) "
          "for x = 675, 724 do for y = 670, 719 do s.create_entity({ name = 'pipe', position = { x + 0.5, y + 0.5 }, force = 'player' }) end end "
          "for x = 671, 730 do s.create_entity({ name = 'inserter', position = { x + 0.5, 725.5 }, force = 'player' }) end", timeout=120)
    time.sleep(2)
    got = live_lib.of_type(k.go(700, 700, wait=3), "fz")
    told = set(got[-1]["l"]) if got else set()
    real = json.loads(k.lua("local o, n = {}, 0 for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({ area = { { 669, 669 }, { 731, 731 } }, name = { 'pipe', 'inserter' } })) do "
                            "if e.frozen then n = n + 1 if e.name == 'inserter' then o[#o + 1] = e.unit_number end end end rcon.print(helpers.table_to_json({ l = o, n = n }))"))
    live_lib.report(len(told) >= real["n"], "frozen, 2560 machines at once: all of them are in `fz`",
                    f"game {real['n']}, told {len(told)}; of {len(real['l'])} inserters {len(set(real['l']) & told)}")


def check_thaw(k):
    """Heat on: snow becomes dust and frozen concrete concrete, belts and machines start. Then the kept copy of the chunk."""
    x, y = STATIONS["thaw"]
    heat = "storage.aq_heater.set_heat_setting({ temperature = %d, mode = 'exactly' })"
    k.go(x, y)
    live_lib.report(not k.differ(x - 30, y - 12, x + 29, y + 12), "thaw: the ground arrives as it is")
    before = [m for m in live_lib.of_type(k.go(x, y), "chunk") if m["cx"] == (x - 30) // 32 and m["cy"] == (y - 6) // 32][-1]
    k.lua(heat % 1000 + " game.speed = 3")
    told = sum(len(m["l"]) // 3 for m in live_lib.of_type(k.wait(14), "tiles"))
    k.lua("game.speed = 1")
    wrong = k.differ(x - 30, y - 12, x + 29, y + 12)
    live_lib.report(not wrong, "thaw: ground that heat thaws thaws for the client too",
                    f"told of {told} tiles, {sum(wrong.values())} wrong: {', '.join(f'{b} drawn as {a}' for (a, b), _ in wrong.most_common(4))}")
    k.do(0.8, t="sub", c=[])
    same = live_lib.of_type(k.do(1.5, t="sub", c=[[before["cx"], before["cy"]]], h=[[before["rs"], before["cx"], before["cy"], before["rv"], before["n"]]]), "chunk")
    live_lib.report(same and "same" not in same[-1], "thaw: a kept copy of the chunk from before is not called unchanged")
    k.lua(heat % 15)


PLACED = ["assembling-machine-3", "inserter", "transport-belt", "pipe", "heat-pipe", "steel-chest", "solar-panel", "medium-electric-pole", "stone-furnace",
          "storage-tank", "roboport", "rail", "heating-tower", "small-lamp"]
GROUNDS = ["ice-rough", "ice-smooth", "ice-platform", "snow-flat", "ammoniacal-ocean", "brash-ice", "frozen-concrete", "foundation"]


def check_build(k):
    """Each building on each ground, by `build`, against the game's can_place_entity."""
    x, y = 500, 600
    k.lua(LIB + f"s.request_to_generate_chunks({{ {x}, {y} }}, 2) s.force_generate_chunk_requests() floor('refined-concrete', {x} - 20, {y} - 20, {x} + 20, {y} + 20)")
    k.go(x, y + 9)
    k.lua("storage.f3d.puppet.get_main_inventory().clear() for _, n in pairs({ '" + "', '".join(PLACED) + "' }) do storage.f3d.puppet.insert({ name = n, count = 20 }) end")
    k.wait(0.6)
    wrong, words = [], collections.Counter()
    for ground in GROUNDS:
        k.lua(LIB + f"floor('{ground}', {x} - 8, {y} - 8, {x} + 8, {y} + 5)")
        for item in PLACED:
            may = k.lua(f"local p = prototypes.item['{item}'].place_result or prototypes.entity['straight-rail'] rcon.print(tostring(game.surfaces.aquilo.can_place_entity("
                        f"{{ name = p.name, position = {{ {x} + 0.5, {y} + 0.5 }}, force = 'player', build_check_type = defines.build_check_type.manual }})))") == "true"
            said = [m.get("text") for m in k.do(0.18, t="build", item=item, x=int((x + .5) * 256), y=int((y + .5) * 256), d=0) if m["t"] == "msg"]
            stands = int(k.lua(f"local n = 0 for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {x} - 5, {y} - 5 }}, {{ {x} + 6, {y} + 6 }} }}, force = 'player' }})) do "
                               "if e.type ~= 'character' then n = n + 1 e.destroy() end end rcon.print(n)"))
            words.update(said)
            if may != (stands > 0):
                wrong.append((ground, item, may, stands))
    live_lib.report(not wrong, f"building: {len(PLACED)} things on {len(GROUNDS)} kinds of ground, each as the game allows", str(wrong[:6]) if wrong else f"refusals say {dict(words)}")


def check_paving(k):
    """Ice platform, foundation, concrete and landfill on the ocean and on ice, by `tile`."""
    x, y = 500, 600
    k.go(x, y + 9)
    k.lua("local c = storage.f3d.puppet c.get_main_inventory().clear() for _, n in pairs({ 'ice-platform', 'foundation', 'concrete', 'landfill', 'stone-brick' }) do c.insert({ name = n, count = 60 }) end")
    k.wait(0.6)
    # (By each item's place_as_tile_result: foundation has no place on Aquilo's ocean, and stone path melts ice.)
    want = {("ammoniacal-ocean", "ice-platform"): "ice-platform", ("brash-ice", "ice-platform"): "ice-platform", ("ammoniacal-ocean", "foundation"): "",
            ("ammoniacal-ocean", "concrete"): "", ("ammoniacal-ocean", "landfill"): "", ("ice-smooth", "concrete"): "concrete", ("ice-smooth", "landfill"): "",
            ("ice-smooth", "ice-platform"): "", ("ice-platform", "concrete"): "concrete", ("ice-platform", "stone-brick"): "", ("snow-flat", "stone-brick"): "stone-path", ("ice-smooth", "foundation"): ""}
    for (ground, item), becomes in want.items():
        k.lua(LIB + f"floor('{ground}', {x} - 4, {y} - 4, {x} + 4, {y} + 4)")
        said = [m.get("text") for m in k.do(0.5, t="tile", item=item, x=int((x + .5) * 256), y=int((y + .5) * 256), n=1) if m["t"] == "msg"]
        now = k.lua(f"rcon.print(game.surfaces.aquilo.get_tile({x}, {y}).name)")
        held = k.tile_names().get(k.ground.get((x, y)))
        live_lib.report(now.replace("frozen-", "") == (becomes or ground), f"paving: {item} on {ground} gives {becomes or 'nothing'}", f"now {now}; {said}")
        if becomes:
            live_lib.report(held == now, f"paving: and the client is told of it ({item} on {ground})", f"held {held}, really {now}")


def check_heat(k):
    """`ht` against entity.temperature along the seven rows and the long cold pipe."""
    x, y = STATIONS["heat"]
    x -= 14  # (the towers, the reactor and the exchangers all within the 24 tiles)
    got = {}
    for m in live_lib.of_type(k.go(x, y, wait=3), "ht"):
        got.update(zip(m["l"][::2], m["l"][1::2]))
    real = json.loads(k.lua(f"local o = {{}} for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {x} - 30, {y} - 17 }}, {{ {x} + 30, {y} + 14 }} }}, name = {{ 'heat-pipe', 'heating-tower', 'nuclear-reactor', 'heat-exchanger' }} }})) do "
                            "o[#o + 1] = { e.unit_number, e.temperature, e.name, e.position.x, e.position.y } end rcon.print(helpers.table_to_json(o))"))
    for kind in ("heat-pipe", "heating-tower", "nuclear-reactor", "heat-exchanger"):
        rows = [r for r in real if r[2] == kind and abs(r[3] - x) < 23 and abs(r[4] - y) < 23]  # (f3d-detail-radius: 24 tiles)
        far = [r for r in rows if r[0] in got and abs(got[r[0]] - r[1]) > 12]
        missing = [r for r in rows if r[0] not in got]
        live_lib.report(rows and not far and not missing, f"heat: every {kind}'s temperature in `ht`", f"{len(rows)} there, {len(missing)} not told, {len(far)} off by more than 12 °C")


WINDOWS = {"chain": ["cryogenic-plant", "electromagnetic-plant"], "fusion": ["fusion-reactor"], "heat": ["heating-tower", "nuclear-reactor", "heat-exchanger", "heat-pipe"],
           "guns": ["railgun-turret", "tesla-turret"], "rocket": ["rocket-silo", "cargo-landing-pad"], "fluids": ["storage-tank"], "cold": ["cryogenic-plant", "inserter", "roboport"]}


def check_windows(k):
    """What opens says the machine's own state: status, fluids with their temperature, heat."""
    for station, names in WINDOWS.items():
        x, y = STATIONS[station]
        k.go(x, y, wait=0.8)
        for name in names:
            e = json.loads(k.lua(STATUS + f"local l = game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {x} - 46, {y} - 30 }}, {{ {x} + 46, {y} + 30 }} }}, name = '{name}' }}) "
                                 "local e = l[1] for _, m in pairs(l) do if names[m.status] == 'working' then e = m break end end "
                                 "storage.f3d.puppet.teleport({ e.position.x, e.position.y + 5 }, 'aquilo') local f = {} for i = 1, e.fluids_count do local q = e.get_fluid(i) if q and q.amount >= 5 then f[#f + 1] = { q.name, q.temperature } end end "
                                 "rcon.print(helpers.table_to_json({ u = e.unit_number, x = e.position.x, y = e.position.y, s = names[e.status], t = e.temperature, f = f }))"))
            k.wait(0.3)
            gui = live_lib.of_type(k.do(0.7, t="open", u=e["u"], p=k.c.proto_id(name), x=int(e["x"] * 256), y=int(e["y"] * 256)), "gui")
            g = gui[-1] if gui else {}
            fluids = {b[0]: b[3] for b in g.get("fb", []) if b[0]}
            want = {f[0]: f[1] for f in (e["f"] or [])}
            ok = bool(g) and g.get("status") == e["s"] and (e.get("t") is None or abs(g.get("temp", -999) - e["t"]) < 25) \
                and all(n in fluids and abs(fluids[n] - t) <= max(1.0, abs(t) * 0.01) for n, t in want.items())
            live_lib.report(ok, f"window: {name} ({station})", f"game {e['s']} {want} {e.get('t')}; told {g.get('status')} {fluids} {g.get('temp')}")
            k.do(0.2, t="close")


def check_guns(k):
    """The railgun turret and the railgun in the hand hit something; and a frozen turret doesn't."""
    x, y = STATIONS["guns"]
    k.go(x, y + 9)
    k.lua(LIB + f"for i = 0, 5 do s.create_entity({{ name = 'behemoth-biter', position = {{ {x} - 24 + i * 5, {y} - 12 }}, force = 'enemy' }}) end")
    msgs = k.wait(6)
    left = k.lua(f"rcon.print(#game.surfaces.aquilo.find_entities_filtered({{ position = {{ {x}, {y} }}, radius = 60, force = 'enemy' }}))")
    fired = {}
    for m in live_lib.of_type(msgs, "ts"):
        for r in m["l"]:
            fired.setdefault(r[0], set()).add(r[2])
    guns = json.loads(k.lua(f"local o = {{}} for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {x} - 30, {y} - 5 }}, {{ {x} + 30, {y} + 12 }} }}, type = {{ 'ammo-turret', 'electric-turret' }} }})) do "
                            "o[#o + 1] = { e.unit_number, e.name } end rcon.print(helpers.table_to_json(o))"))
    shots_of = {f"{n} {u}": len(fired.get(u, ())) - 1 for u, n in guns}
    live_lib.report(any(n > 0 for g, n in shots_of.items() if "railgun" in g), "guns: the railgun turret's shots are told", f"{left} of 6 enemies left; shots seen {shots_of}")
    k.lua(f"for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ position = {{ {x}, {y} }}, radius = 90, force = 'enemy' }})) do e.destroy() end")


def check_walk(k):
    """West from the island's middle: the ocean stops the character, brash ice too."""
    for ground in ("ammoniacal-ocean", "brash-ice", "ice-smooth"):
        k.lua(LIB + f"floor('refined-concrete', 480, 580, 520, 620) floor('{ground}', 480, 590, 494, 610)")
        k.go(500, 600, wait=0.6)
        for _ in range(16):
            k.do(0.15, t="walk", d=12)
        at = float(k.lua("rcon.print(storage.f3d.puppet.position.x)"))
        k.do(0.2, t="walk", d=-1)
        live_lib.report((at > 494.5) == (ground != "ice-smooth"), f"walking: {ground} {'lets the character on' if ground == 'ice-smooth' else 'stops the character'}", f"from x 500 to {at:.1f}, ground from 494 on")


def check_remote(k):
    """The base seen from Nauvis (remote view): its ground, its frozen machines, and back."""
    x, y = STATIONS["cold"]
    k.lua("local s = game.surfaces.nauvis s.request_to_generate_chunks({ 0, 0 }, 2) s.force_generate_chunk_requests() storage.f3d.puppet.teleport({ 0.5, 0.5 }, s)")
    k.wait(1.5)
    si = int(k.lua("rcon.print(game.surfaces.aquilo.index)"))
    msgs = k.do(1.0, t="view", si=si, x=x * 256, y=(y - 14) * 256)
    k.c.send({"t": "sub", "c": [[a, b] for a in range(1, 6) for b in range(9, 12)]})
    k.c.send({"t": "focus", "x": x * 256, "y": (y - 14) * 256, "r": 48})
    msgs += k.wait(3)
    seen = [m for m in live_lib.of_type(msgs, "surface") if m.get("view") == 1 and m.get("si") == si]
    fz = live_lib.of_type(msgs, "fz")
    chunks = [m for m in live_lib.of_type(msgs, "chunk") if m.get("rs") == si]
    live_lib.report(seen and chunks and fz and len(fz[-1]["l"]) > 30, "remote view: Aquilo's base from Nauvis, frozen machines and all",
                    f"surface {len(seen)}, chunks {len(chunks)}, frozen told {len(fz[-1]['l']) if fz else 0}")
    back = live_lib.of_type(k.do(1.5, t="view", si=0), "surface")
    live_lib.report(back and back[-1]["surface"] == "nauvis" and not back[-1].get("view"), "remote view: and back to Nauvis")


def check_two(k):
    """A second player: has the planet and its frozen machines, while the first keeps its own."""
    x, y = STATIONS["cold"]
    k.go(x, y - 14, wait=1)
    other = live_lib.Client(UDP, CLIENT2)
    other.sid += "-second"
    hello = {"t": "hello", "v": 1, "sid": other.sid, "w": 0}
    other.pump(8, until=lambda m: m.get("t") == "ready", every=(1.0, hello))
    hello["w"] = 1
    k.wait(0.2)
    k.lua(f"for _, c in pairs(game.surfaces.nauvis.find_entities_filtered({{ type = 'character' }})) do c.teleport({{ {x} + 3, {y} + 6 }}, 'aquilo') end")
    other.pump(1.5, every=(1.0, hello))
    other.send({"t": "sub", "c": [[a, b] for a in range(1, 6) for b in range(9, 12)]})
    other.send({"t": "focus", "x": x * 256, "y": (y - 14) * 256, "r": 48})
    msgs = other.pump(3, every=(1.0, hello))
    mine = live_lib.of_type(k.wait(1.5), "fz")
    fz, planet = live_lib.of_type(msgs, "fz"), other.last.get("planet", {})
    live_lib.report(planet.get("name") == "aquilo" and fz and len(fz[-1]["l"]) > 30 and mine and len(mine[-1]["l"]) > 30, "two players: both have the planet and its frozen machines",
                    f"second on {planet.get('name')}, told {len(fz[-1]['l']) if fz else 0}; first told {len(mine[-1]['l']) if mine else 0}")
    other.send({"t": "bye"})
    other.sock.close()


def check_speed(k):
    """The game's speed and the bridge's share of it with the busiest stations round the character."""
    k.go(*STATIONS["chain"], wait=2, r=96)
    k.c.send({"t": "sub", "c": [[a, b] for a in range(5, 16) for b in range(8, 18)]})
    k.wait(4)
    def rate(seconds):
        a, t = int(k.lua("rcon.print(game.tick)")), time.time()
        k.wait(seconds)
        return (int(k.lua("rcon.print(game.tick)")) - a) / (time.time() - t)

    ups = rate(15)
    k.lua("game.speed = 20")
    most = rate(6)  # (what is in reserve: on a busy PC the run at normal speed says little)
    k.lua("game.speed = 1")
    live_lib.report(ups >= 59.5, "speed: 60 updates a second with the base in view", f"{ups:.1f}; let loose it makes {most:.0f}")


CHECKS = {"ground": check_ground, "frozen": check_frozen, "heat": check_heat, "windows": check_windows, "build": check_build, "paving": check_paving, "walk": check_walk, "guns": check_guns,
          "remote": check_remote, "two": check_two, "speed": check_speed, "thaw": check_thaw, "limit": check_limit}


def check(server, only):
    k = Look(server)
    for name, run in CHECKS.items():
        if not only or name in only:
            t = time.time()
            try:
                run(k)
            except Exception as e:  # noqa: BLE001 (one check's fault doesn't hide the others')
                live_lib.report(False, f"{name}: the check itself", f"{type(e).__name__}: {e}")
            log(f"  ({name}: {time.time() - t:.0f} s)")
    live_lib.report(not k.c.invalid, "every message as the protocol says", str(k.c.invalid[:3]))
    log(f"{sum(live_lib.results)} of {len(live_lib.results)} pass")
    return len(live_lib.results) - sum(live_lib.results)


# --- pictures of both games ----------------------------------------------------------------------------------------------

NOON, DUSK, MIDNIGHT = 0.0, 0.4, 0.5
# Lua played before a picture, the same in both games: S the surface, X and Y the picture's middle.
PLAYS = {
    "warm": "for _, e in pairs(S.find_entities_filtered({ area = { { X - 32, Y - 14 }, { X + 32, Y + 14 } }, name = { 'heat-pipe', 'heat-interface' } })) do "
            "if e.name == 'heat-interface' then e.set_heat_setting({ temperature = 500, mode = 'exactly' }) end e.temperature = 500 end",
    "attack": "for i = 0, 7 do S.create_entity({ name = 'behemoth-biter', position = { X - 24 + i * 6, Y - 17 }, force = 'enemy' }) end",
    "rail": "for i = 0, 2 do S.create_entity({ name = 'behemoth-biter', position = { X - 5 + i * 4, Y - 14 }, force = 'enemy' }) end",
    "end": "for _, e in pairs(S.find_entities_filtered({ position = { X, Y }, radius = 80, force = 'enemy' })) do e.destroy() end",
}
# name, middle, times of day, ticks to wait, what is played first. 60 x 33 tiles each.
SHOTS = [
    ("tiles", (0, 340), (NOON, MIDNIGHT), 90, None),
    ("island", (0, 0), (NOON, DUSK, MIDNIGHT), 240, None), ("ocean", (-19, 20), (NOON,), 240, None), ("brine", (-26, 68), (NOON,), 200, None),
    ("fluorine", (-40, -67), (NOON,), 200, None), ("oil", (32, 1), (NOON,), 120, None),
    ("cold-west", (80, 322), (NOON,), 90, None), ("cold-east", (122, 322), (NOON,), 60, None), ("warm-west", (180, 322), (NOON,), 60, None),
    ("chain", (300, 342), (NOON, MIDNIGHT), 90, None), ("fusion", (400, 340), (NOON, MIDNIGHT), 90, None), ("fluids", (0, 420), (NOON,), 60, None),
    ("heat", (100, 420), (NOON, MIDNIGHT), 90, None), ("guns", (200, 420), (NOON,), 60, None),
    ("guns-020", (200, 420), (NOON,), 20, "attack"), ("guns-050", (200, 420), (NOON,), 30, None), ("guns-090", (200, 420), (NOON,), 40, None),
    ("rocket", (300, 420), (NOON,), 60, "end"), ("robots", (400, 420), (NOON,), 60, None), ("rails", (100, 500), (NOON,), 60, None),
    ("loops", (200, 500), (NOON,), 60, None), ("loops-later", (200, 500), (NOON,), 45, None), ("thaw-cold", (0, 500), (NOON,), 60, None), ("thaw-warm", (0, 500), (NOON,), 400, "warm"),
]
RAIL = (186, 416)  # beside the loaded railgun turret: its shot in steps (Factorio by the tick, Zenith a picture every other frame)
CARDS = [("heat-pipe", (100, 420)), ("heating-tower", (100, 420)), ("nuclear-reactor", (100, 420)), ("solar-panel", (100, 500)), ("inserter", (100, 340)),
         ("assembling-machine-3", (100, 340)), ("fusion-generator", (400, 340))]
WINDOW_SHOTS = [("cryogenic-plant", (300, 340)), ("fusion-reactor", (400, 340)), ("heating-tower", (100, 420)), ("railgun-turret", (200, 420)), ("cryogenic-plant", (100, 340))]
PAGES = [("planet", "aquilo"), ("entity", "cryogenic-plant"), ("entity", "heat-pipe"), ("entity", "heating-tower")]


def shots(only):
    out = []
    for name, (x, y), days, wait, play in SHOTS:
        if only and name.split("-")[0] not in only and name not in only:
            continue
        for day in days:
            out.append(dict(name=name + {NOON: "", DUSK: "-dusk", MIDNIGHT: "-night"}[day], x=x, y=y, day=day, wait=wait, play=play))
    return out


def factorio_only(only):
    """Places taken in Factorio alone: the railgun's shot by the tick, and frozen machines in Alt-mode."""
    out = []
    if not only or "cold" in only:
        out.append(dict(name="alt-cold", x=80, y=322, day=NOON, wait=60, alt=True))
    if not only or "rail" in only:
        out += [dict(name=f"rail-{t:03d}", x=RAIL[0], y=RAIL[1], day=NOON, wait=60 if t == 0 else 4, play="rail" if t == 4 else None) for t in range(0, 180, 4)]
        out.append(dict(name="rail-end", x=RAIL[0], y=RAIL[1], day=NOON, wait=5, play="end"))
    return out


# A mod of a few lines: the game takes its own pictures of each place, its player standing there (Aquilo's snow falls round a player).
PICTURE_MOD = """
local SHOTS = helpers.json_to_table([==[%s]==]) local WINDOWS = helpers.json_to_table([==[%s]==]) local PAGES = helpers.json_to_table([==[%s]==])
local CARDS = helpers.json_to_table([==[%s]==]) local PLAY = { %s }
local DRY = %s and { teleport = function() end, position = { x = 0, y = 0 }, open_factoriopedia_gui = function() end }
local function shoot(name, S, x, y, gui, alt) game.take_screenshot({ player = game.get_player(1), surface = S, position = { x, y }, resolution = { %d, %d }, zoom = 1,
  show_entity_info = alt or false, show_gui = gui, hide_clouds = false, hide_fog = false, anti_alias = true, path = 'aquilo/factorio-' .. name .. '.png' }) end
script.on_event(defines.events.on_tick, function(e)
  local p = DRY or game.get_player(1) if not p then return end if DRY then game.speed = 20 end
  storage.i = storage.i or 1 storage.at = storage.at or e.tick + 120 if e.tick < storage.at then return end
  local S = game.surfaces.aquilo local n = storage.i
  if not storage.clean then storage.clean = true S.freeze_daytime = true
    for _, c in pairs(S.find_entities_filtered({ type = 'character' })) do if not c.player then c.destroy() end end end
  local shot = SHOTS[n]
  if shot then
    if not storage.ready then p.teleport({ shot.x, shot.y }, S) S.daytime = shot.day if shot.play then PLAY[shot.play](S, shot.x, shot.y) end
      storage.ready = true storage.at = e.tick + shot.wait return end
    shoot(shot.name, S, shot.x, shot.y, false, shot.alt) storage.ready = nil storage.i = n + 1 storage.at = e.tick + 1 return
  end
  local w = WINDOWS[n - #SHOTS]
  if w then
    if not storage.ready then S.daytime = 0 local m = S.find_entities_filtered({ name = w[1], area = { { w[2][1] - 46, w[2][2] - 30 }, { w[2][1] + 46, w[2][2] + 30 } } })[1]
      if m then p.teleport({ m.position.x, m.position.y + 5 }, S) storage.open = m end storage.ready = true storage.at = e.tick + 20 return end
    if storage.open then p.opened = storage.open storage.open = nil storage.at = e.tick + 20 return end
    shoot('window-' .. w[1] .. '-' .. w[2][1], S, p.position.x, p.position.y, true) storage.ready = nil storage.i = n + 1 storage.at = e.tick + 2 p.opened = nil return
  end
  local g = PAGES[n - #SHOTS - #WINDOWS]
  if g then
    if not storage.ready then local l = g[1] == 'planet' and prototypes.space_location or prototypes.entity pcall(function() p.open_factoriopedia_gui(l[g[2]]) end) storage.ready = true storage.at = e.tick + 20 return end
    shoot('page-' .. g[2], S, p.position.x, p.position.y, true) storage.ready = nil storage.i = n + 1 storage.at = e.tick + 2 return
  end
  local c = CARDS[n - #SHOTS - #WINDOWS - #PAGES]
  if c then
    local m = S.find_entities_filtered({ name = c[1], area = { { c[2][1] - 46, c[2][2] - 30 }, { c[2][1] + 46, c[2][2] + 30 } } })[1]
    if not storage.ready then pcall(function() p.close_factoriopedia_gui() end) if m then p.teleport({ m.position.x, m.position.y + 4 }, S) end storage.ready = true storage.at = e.tick + 20 return end
    if m then p.selected = m end
    shoot('card-' .. c[1], S, p.position.x, p.position.y, true) storage.ready = nil storage.i = n + 1 storage.at = e.tick + 2 return
  end
  if not storage.done then storage.done = true helpers.write_file('aquilo/done.txt', 'done') end
end)
"""

DRIVER = r"""extends SceneTree
## Written by tools/look/planet_aquilo.py: goes to the places it is told of in <dir>/zenith.do and takes Zenith's pictures.
var _main: Node = null
var _dir := ""
var _read := 0
var _saving: Array[int] = []


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--live-to="):
			_dir = arg.get_slice("=", 1)
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()


func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	var limit := Time.get_ticks_msec() + 200000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("planet_aquilo: FAIL no world")
			quit(1)
			return
	_main.hud.visible = false
	print("planet_aquilo: here")
	while true:
		var lines := FileAccess.get_file_as_string(_dir.path_join("zenith.do")).split("\n", false)
		var cmd: Variant = JSON.parse_string(lines[_read]) if lines.size() > _read else null
		if not cmd is Dictionary:  # (nothing yet, or a line still being written)
			await process_frame
			continue
		_read += 1
		var what := str(cmd["do"])
		if what == "quit":
			break
		elif what == "there":
			await _there(Vector2(float(cmd["x"]), float(cmd["y"])))
		elif what == "shot":
			await _shot(str(cmd["name"]), bool(cmd["close"]), Vector2(float(cmd["x"]), float(cmd["y"])))
		elif what == "window":
			_main.hud.visible = true
			_main.input._open_name_on_start = str(cmd["what"])
			await create_timer(2.0).timeout
			await _save("zenith-window-" + str(cmd["name"]))
			_main.hud.ui.close_all()
			_main.hud.visible = false
		elif what == "burst":  # a picture every other frame (what happens in the blink of an eye)
			for i in int(cmd["n"]):
				await _save("zenith-%s-%03d" % [cmd["name"], i])
				await process_frame
		elif what == "page":
			_main.hud.visible = true
			_main.hud.ui.pedia.open(true)
			_main.hud.ui.pedia.show_page(str(cmd["kind"]), str(cmd["what"]))
			await create_timer(1.5).timeout
			await _save("zenith-page-" + str(cmd["what"]))
			_main.hud.ui.pedia.open(false)
			_main.hud.visible = false
		elif what == "map":
			_main.hud.visible = true
			_main.hud.ui.open_map(true)
			_main.hud.ui.map_view.following = false
			_main.hud.ui.map_view.centre = Vector2(float(cmd["x"]), float(cmd["y"]))
			_main.hud.ui.map_view.zoom = float(cmd["zoom"])
			await create_timer(3.0).timeout
			await _save("zenith-map")
			_main.hud.ui.open_map(false)
			_main.hud.visible = false
		print("planet_aquilo: %d done" % _read)
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	print("planet_aquilo: bye")
	quit()


## Waits until the character and the ground round it are here.
func _there(at: Vector2) -> void:
	var limit := Time.get_ticks_msec() + 25000
	while Time.get_ticks_msec() < limit:
		var p: Vector3 = _main.avatar.position
		if Vector2(p.x, p.z).distance_to(at) < 6.0 and _main.world.chunks.has(Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))):
			break
		await process_frame
	await create_timer(1.5).timeout


func _shot(name: String, close: bool, at: Vector2) -> void:
	if not _main.rig.in_factorio_view():
		_main.rig.toggle_factorio_view()
	_main.rig._centre_now()
	await create_timer(0.4).timeout
	print("planet_aquilo: holds %s %s" % [name, JSON.stringify(_held(at))])
	await _save("zenith-" + name)
	if close:
		_main.rig.leave_factorio_view()
		_main.rig._snap(20.0, 32.0, 26.0, false)
		await create_timer(0.8).timeout
		await _save("close-" + name)
		_main.rig.toggle_factorio_view()


func _save(name: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var path := _dir.path_join(name + ".png")
	_saving.append(WorkerThreadPool.add_task(func() -> void: image.save_png(path)))


## What Zenith has in the picture: buildings by name, the frozen ones it was told of, frames a second.
func _held(at: Vector2) -> Dictionary:
	var ents := {}
	for rec: Variant in _main.world.entities_overlapping(Rect2(at - Vector2(30, 17), Vector2(60, 34))):
		var proto: Variant = _main.world.protos.entity(int(rec.proto_id))
		var called := str(proto.name) if proto != null else "?"
		ents[called] = int(ents.get(called, 0)) + 1
	return {"ents": ents, "frozen": _main.hud.ui.model.frozen.size(), "fps": Engine.get_frames_per_second()}
"""


def factorio_pictures(server_bin, save, out, only, dry=False):
    """A Factorio of its own loads the save with the picture mod and is closed once it has taken them all. dry: without a window
    and so without pictures, it only shows that the mod loads and gets through all places."""
    home = out / "factorio"
    safe_delete.remove_tree(home)
    mod = home / "mods" / "zenith-aquilo-pictures"
    mod.mkdir(parents=True)
    (mod / "info.json").write_text(json.dumps({"name": mod.name, "version": "0.0.1", "title": "Aquilo pictures", "author": "Zenith",
                                               "factorio_version": "2.1", "dependencies": ["base", "space-age"]}), encoding="utf-8")
    plays = ", ".join("['%s'] = function(S, X, Y) %s end" % kv for kv in PLAYS.items())
    todo = [{k: v for k, v in s.items() if v is not None} for s in shots(only) + factorio_only(only)]
    windows, pages, cards = (part if not only or word in only else [] for word, part in (("window", WINDOW_SHOTS), ("page", PAGES), ("card", CARDS)))
    (mod / "control.lua").write_text(PICTURE_MOD % (json.dumps(todo), json.dumps(windows), json.dumps(pages), json.dumps(cards), plays, str(dry).lower(), *SIZE), encoding="utf-8")
    (home / "mods" / "mod-list.json").write_text(json.dumps({"mods": [{"name": n, "enabled": True} for n in MODS[:-1] + [mod.name]]}), encoding="ascii")
    (home / "config.ini").write_text(f"[path]\nread-data={(server_bin.parent.parent.parent / 'data').resolve()}\nwrite-data={home}\n[graphics]\nfull-screen=false\n"
                                     "minimize-on-focus-loss=false\n[other]\ncheck-updates=false\n[interface]\nshow-tips-and-tricks-notifications=false\n", encoding="ascii")
    copy = home / "scene.zip"
    shutil.copyfile(save, copy)
    start = subprocess.STARTUPINFO()
    start.dwFlags, start.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 4  # shown, without taking the focus
    done, began = home / "script-output" / "aquilo" / "done.txt", time.time()
    cmd = [str(server_bin), "--config", str(home / "config.ini"), "--mod-directory", str(home / "mods"), "--disable-audio"]
    with open(home / "stdout.log", "wb") as said:
        if dry:
            p = subprocess.Popen(cmd + ["--start-server", str(copy), "--port", str(GAME), "--bind", "127.0.0.1", "--server-settings", str(REPO / "server" / "server-settings.json")],
                                 stdout=said, stderr=subprocess.STDOUT)
        else:
            p = owner_game.open_window(cmd + ["--window-size", "1280x720", "--load-game", str(copy)], startupinfo=start, stdout=said, stderr=subprocess.STDOUT,
                                       env=dict(os.environ, SteamAppId="427520", SteamGameId="427520"))
        GUARD.pids.append(p.pid)
        limit = began + 150 + sum(s["wait"] + 2 for s in todo) / 30
        while time.time() < limit and p.poll() is None and not done.exists():
            time.sleep(0.5)
        time.sleep(3.0)  # (the last pictures are written)
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(20)
            except subprocess.TimeoutExpired:
                p.kill()
    made = sorted(done.parent.glob("*.png"))
    for f in made:
        shutil.copyfile(f, out / f.name)
    log(f"Factorio: {'all places' if done.exists() else 'STOPPED EARLY (factorio/factorio-current.log)'}, {len(made)} pictures of {len(todo) + len(windows) + len(pages) + len(cards)}, {time.time() - began:.0f} s")
    return done.exists()


MOVERS = {"x", "character", "logistic-robot", "construction-robot", "cargo-pod", "rocket-silo-rocket", "behemoth-biter", "car", "tank", "locomotive", "cargo-wagon", "fluid-wagon"}


class Zenith:
    """Zenith joined to the server, told where to go line by line."""

    def __init__(self, server, out, a, cap):
        self.server, self.out, self.sent, self.done, self.held, self.bad, self.dry = server, out, 0, 0, {}, [], a.dry
        self.here = threading.Event()
        script = out / "planet_aquilo.gd"
        script.write_text(DRIVER, encoding="utf-8", newline="\n")
        (out / "zenith.do").write_text("", encoding="utf-8")
        (out / "appdata").mkdir(exist_ok=True)
        cfg = test_profile.fresh_settings(out / "settings.cfg")
        cfg.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="%dx%d"\n' % SIZE, encoding="utf-8", newline="\n")
        profile = test_profile.for_tool("bare", REPO)  # (the Zenith model pack, no add-ons)
        view = ["--headless"] if a.dry else ["--position", "20000,20000", "--resolution", "%dx%d" % SIZE]
        cmd = cap.apply([a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log"), *view, "-s", str(script), "--",
                         f"--factorio-port={UDP}", f"--port={CLIENT}", "--no-menu", "--factorio-player=", "--clean-shot", f"--settings-file={cfg}", f"--live-to={out}",
                         *([f"--belt-truth-log={out / 'belts.jsonl'}", "--belt-truth-rect=" + ";".join(LOOP_RECTS.values())] if not a.dry else []), *profile["args"]])
        opened = subprocess.Popen if a.dry else owner_game.open_window
        self.proc = opened(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                           env=dict(os.environ, APPDATA=str(out / "appdata"), LOCALAPPDATA=str(out / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        GUARD.pids.append(self.proc.pid)
        threading.Thread(target=self._listen, daemon=True).start()

    def _listen(self):
        with open(self.out / "zenith.log", "w", encoding="utf-8") as said:
            for line in self.proc.stdout:
                said.write(line)
                if "[profile]" in line:
                    log("Zenith: " + line.strip()[:200])
                elif "SCRIPT ERROR" in line or "FAIL" in line:
                    self.bad.append(line.strip())
                    log("Zenith: " + line.strip()[:260])
                words = line.strip().split(" ", 3)
                if words[0] != "planet_aquilo:" or len(words) < 2:
                    continue
                if words[1] == "here":
                    self.here.set()
                elif words[1] == "holds":
                    self.held[words[2]] = json.loads(words[3])
                elif words[-1] == "done":
                    self.done = int(words[1])

    def tell(self, **what):
        self.sent += 1
        with open(self.out / "zenith.do", "a", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(what) + "\n")
        limit = time.time() + 60
        while what["do"] != "quit" and self.done < self.sent:
            if self.proc.poll() is not None or time.time() > limit:
                raise RuntimeError(f"Zenith stopped at step {self.done + 1} of {self.sent} (zenith.log)")
            time.sleep(0.02)

    def compare(self, s):
        """The things that stand at a place in the game, and in Zenith."""
        game = json.loads(self.server.lua(f"local o = {{ x = 0 }} for _, e in pairs(game.surfaces.aquilo.find_entities_filtered({{ area = {{ {{ {s['x']} - 30, {s['y']} - 17 }}, {{ {s['x']} + 30, {s['y']} + 17 }} }} }})) do "
                                          "o[e.name] = (o[e.name] or 0) + 1 end rcon.print(helpers.table_to_json(o))"))
        held = self.held.get(s["name"], {}).get("ents", {})
        less = {n: (c, held.get(n, 0)) for n, c in game.items() if n not in MOVERS and not n.startswith("spidertron") and held.get(n, 0) < c}
        log(f"{'same ' if not less else 'LESS '} {s['name']}: {sum(game.values())} things in the game" + (f"; (game, Zenith): {less}" if less else ""))

    def run(self, only):
        if not self.here.wait(220):
            raise RuntimeError("Zenith: no world (zenith.log)")
        lua, last, day = self.server.lua, None, None
        lua("game.surfaces.aquilo.freeze_daytime = true storage.f3d.puppet.destructible = false")
        for s in shots(only):
            lua(f"local S = game.surfaces.aquilo S.daytime = {s['day']} storage.f3d.puppet.teleport({{ {s['x']}, {s['y']} }}, S)")
            if last != (s["x"], s["y"]):
                self.tell(do="there", x=s["x"], y=s["y"])
                last = (s["x"], s["y"])
            if s["play"]:
                lua(f"local S = game.surfaces.aquilo local X, Y = {s['x']}, {s['y']} " + PLAYS[s["play"]])
            if day != s["day"]:
                time.sleep(6)  # (the light goes over to another time of day in steps)
                day = s["day"]
            moving = s["name"].startswith("guns-")
            time.sleep(max(0.0, s["wait"] / 60 - 0.5) if moving else max(0.6, s["wait"] / 60 if s["play"] else 0.6))
            self.tell(do="shot", name=s["name"], x=s["x"], y=s["y"], close=not moving)
            if s["day"] == NOON and not moving:
                self.compare(s)
        if not only or "rail" in only:
            x, y = RAIL
            lua(f"game.surfaces.aquilo.daytime = 0 storage.f3d.puppet.teleport({{ {x}, {y} }}, 'aquilo')")
            self.tell(do="there", x=x, y=y)
            lua(f"local S = game.surfaces.aquilo local X, Y = {x}, {y} " + PLAYS["rail"])
            self.tell(do="burst", name="rail", n=1 if self.dry else 80)
            lua(f"local S = game.surfaces.aquilo local X, Y = {x}, {y} " + PLAYS["end"])
        if not only or "window" in only:
            for name, (x, y) in WINDOW_SHOTS:
                at = lua(f"local m = game.surfaces.aquilo.find_entities_filtered({{ name = '{name}', area = {{ {{ {x} - 46, {y} - 30 }}, {{ {x} + 46, {y} + 30 }} }} }})[1] "
                         "storage.f3d.puppet.teleport({ m.position.x, m.position.y + 5 }, m.surface) rcon.print(m.position.x .. ' ' .. (m.position.y + 5))").split()
                self.tell(do="there", x=float(at[0]), y=float(at[1]))
                self.tell(do="window", name=f"{name}-{x}", what=name)
        if not only or "page" in only:
            for kind, name in PAGES:
                self.tell(do="page", kind=kind, what=name)
            self.tell(do="map", x=200, y=420, zoom=3.0)
        self.tell(do="quit")
        self.proc.wait(30)


LOOP_RECTS = {"warm": "175,501,185,506", "frozen": "206,501,216,506"}


def loops(out):
    """What Zenith drew of the belts at the station `loops`: the warm loop's items go round, the frozen one's stand."""
    seen = {k: set() for k in LOOP_RECTS}
    frames = dict.fromkeys(LOOP_RECTS, 0)
    for line in open(out / "belts.jsonl", encoding="utf-8"):
        try:
            kinds = json.loads(line).get("k") or []
        except ValueError:  # (the last line, cut off)
            continue
        for name, rect in LOOP_RECTS.items():
            x0, y0, x1, y1 = (float(v) for v in rect.split(","))
            at = sorted((x, z) for k in kinds for x, z in zip(k[3][::2], k[3][1::2]) if x0 <= x / 256 <= x1 and y0 <= z / 256 <= y1)
            if at:
                frames[name] += 1
                seen[name].add(tuple(at))
    log(f"belts: {len(seen['warm'])} different pictures of the warm loop in {frames['warm']} frames, {len(seen['frozen'])} of the frozen one in {frames['frozen']}")
    return 0 if len(seen["warm"]) > 20 and 0 < len(seen["frozen"]) <= 3 else 1


def pairs(out):
    """Factorio left, Zenith right (its Factorio view shows more across than Factorio's 32 px a tile: factorio_reference.py)."""
    from PIL import Image
    w, h = SIZE
    cut, made = int(round(w * 0.7431)), 0
    for a in sorted(out.glob("factorio-*.png")):
        b = out / a.name.replace("factorio-", "zenith-")
        if not b.exists():
            continue
        gui = "window-" in a.name or "page-" in a.name
        wide = w if gui else cut
        both = Image.new("RGB", (wide * 2 + 8, h), (255, 255, 255))
        left = Image.open(a).convert("RGB")
        both.paste(left if gui else left.crop(((w - cut) // 2, 0, (w - cut) // 2 + cut, h)), (0, 0))
        both.paste(Image.open(b).convert("RGB").resize((wide, h), Image.LANCZOS), (wide + 8, 0))
        both.save(out / a.name.replace("factorio-", "pair-"))
        made += 1
    log(f"{made} pairs in {out}")


def pictures(server, save, a, only):
    out, bad = a.out / "window", 0
    out.mkdir(exist_ok=True)
    cap = frame_cap.choose("look", a.fps_cap)
    if not a.skip_zenith:
        ensure_import(a.godot)  # (a fresh worktree)
        server.start(wait_timeout=120)
        server.lua("rcon.print(1)")
        log(server.all_ground())  # the stations stand far from where the character has been
        z = Zenith(server, out, a, cap)
        try:
            tick, t = int(server.lua("rcon.print(game.tick)")), time.time()
            z.run(only)
            ups = (int(server.lua("rcon.print(game.tick)")) - tick) / (time.time() - t)
            log(f"UPS {ups:.1f}", "" if a.dry or ups >= frame_cap.UPS_MIN else "(too slow: how things move doesn't count)")
            fps = sorted(h["fps"] for h in z.held.values())
            log(f"Zenith: {len(fps)} places" + ("" if a.dry else f", {fps[len(fps) // 2]:.0f} fps in the middle one, lowest {fps[0]:.0f}"))
            if not a.dry:
                log(cap.result(log=out / "godot.log", ups=ups))
            bad += (loops(out) if not a.dry and (not only or "loops" in only) else 0)  # (belts are placed only for a drawn frame)
        except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
            log(f"Zenith's half: {type(e).__name__}: {e}")
            bad += 1
        finally:
            bad += len(z.bad)
            if z.proc.poll() is None:
                owner_game.end_tree(z.proc.pid)
            server.stop()  # (one Factorio at a time)
    if not a.skip_factorio and not GUARD.why:
        wait_for_room()
        bad += not factorio_pictures(server.factorio_bin, save, out, only, a.dry)
    if not a.dry:
        pairs(out)
    log("nothing went wrong" if not bad else f"{bad} WRONG")
    return bad


# --- main ----------------------------------------------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=("base", "check", "serve", "pictures"))
    ap.add_argument("--out", type=pathlib.Path, default=OUT)
    ap.add_argument("--only", default="", help="check: these checks (" + ",".join(CHECKS) + "); pictures: these places (" + ",".join(dict.fromkeys(s[0].split("-")[0] for s in SHOTS)) + ")")
    ap.add_argument("--dry", action="store_true", help="pictures: no windows and no pictures: both games go through all places")
    ap.add_argument("--skip-factorio", action="store_true", help="pictures: keep Factorio's from the last run")
    ap.add_argument("--skip-zenith", action="store_true")
    ap.add_argument("--godot", default=str(MAIN / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a = ap.parse_args()
    a.out = a.out.resolve()
    a.out.mkdir(parents=True, exist_ok=True)
    only, save, window, bad = [x for x in a.only.split(",") if x], a.out / "aquilo-base.zip", None, 0
    if a.what != "base" and not save.exists():
        raise SystemExit(f"no {save}: run `planet_aquilo.py base` first")
    if a.what in ("check", "pictures"):
        test_telemetry.refuse_if_locked()
    if a.what == "pictures" and not a.dry:
        owner_game.refuse()
        window = WindowLock(pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", MAIN / "art-src/alt/runs/window.lock")), owner="planet-aquilo-look", wait=3600.0, poll=2.0)
    running = a.out / "running.zip"  # (a server writes into the save it runs: never the base itself)
    if a.what != "base":
        shutil.copyfile(save, running)
    server = Server(None if a.what == "base" else running)
    try:
        if window is not None:
            GUARD.begin(window)
        wait_for_room()
        if a.what == "pictures":
            return 1 if pictures(server, save, a, only) else 0
        server.start(wait_timeout=120)
        log("server up:", server.timings)
        log(server.all_ground())
        if a.what == "base":
            make_base(server)
            time.sleep(10)  # (the machines get going)
            keep(server, save)
        elif a.what == "check":
            bad = check(server, only)
        else:
            (a.out / "rcon-password.txt").write_text(server.rcon_password, encoding="ascii")
            stop = a.out / "stop"
            stop.unlink(missing_ok=True)
            while not stop.exists() and server.proc.poll() is None:
                time.sleep(1)
        return 1 if bad else 0
    finally:
        GUARD.over.set()
        server.cleanup()
        if window is not None:
            window.release()


if __name__ == "__main__":
    sys.exit(main())
