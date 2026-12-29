#!/usr/bin/env python3
"""Fulgora in Factorio and in Zenith: a base of our own there, the checks that need no window, and pictures side by side.

    python tools/look/planet_fulgora.py base                   makes the map and the base, <out>/fulgora-base.zip (no window)
    python tools/look/planet_fulgora.py check [--only a,b]     what the bridge says against what the game does there (no window)
    python tools/look/planet_fulgora.py client [--only a,b]    the real client without a window on that base: what it draws and knows
    python tools/look/planet_fulgora.py pictures [--stations a,b] [--skip-factorio] [--skip-zenith] [--dry]
                                                               both games' pictures of each station (windows, muted)
    python tools/look/planet_fulgora.py sheets                 puts the pictures taken before side by side again

The map is new (seed 123456, Space Age). The base stands on a levelled yard; the ruins, coasts and scrap further off are the
map's own. No save of the owner's is opened. The save, the pictures and the logs go to --out (default: art-src/planets/fulgora of
the main checkout; the pictures show Factorio's graphics, so they stay out of the repository). Ports 36300 to 36305."""
from __future__ import annotations

import argparse
import ctypes
import json
import math
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path[:0] = [str(REPO / "tools"), str(REPO / "tools" / "live"), str(REPO)]
import factorio_install  # noqa: E402
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

MAIN = test_profile.main_checkout(REPO)
OUT = MAIN / "art-src" / "planets" / "fulgora"
UDP, GAME, RCON, CLIENT, CLIENT2 = 36300, 36301, 36302, 36303, 36304
SIZE = (1920, 1080)
SCENE = "zenith-fulgora-scene"
# The yard's middle on the map, and its half size in tiles. Everything in BUILD is placed from this middle.
YARD, HALF = (-40, 340), (56, 72)

# The scene mod. `build` runs once on the server; in a Factorio window (MODE "photo") it takes Factorio's own pictures.
CONTROL = r"""
local MODE = "@MODE@"
local SHOTS = helpers.json_to_table([==[@SHOTS@]==])
local OX, OY, HX, HY = @OX@, @OY@, @HX@, @HY@
local D = defines.direction
local missing = {}
local s

local function put(name, x, y, o)
  o = o or {}
  o.name = name o.position = { OX + x, OY + y } o.force = o.force or "player" o.create_build_effect_smoke = false
  if o.quiet == nil then o.raise_built = true end o.quiet = nil
  local ok, e = pcall(function() return s.create_entity(o) end)
  if not ok or not e then missing[#missing + 1] = name .. "@" .. x .. "," .. y .. (ok and "" or " " .. tostring(e)) return nil end
  return e
end
local function floor(name, x1, y1, x2, y2)
  local t = {}
  for x = x1, x2 do for y = y1, y2 do t[#t + 1] = { name = name, position = { OX + x, OY + y } } end end
  s.set_tiles(t, true, true, true)
end
local function filled(x, y, wants)
  local e = put("infinity-chest", x, y)
  if e then for i, w in ipairs(wants) do e.set_infinity_container_filter(i, { index = i, name = w[1], count = w[2] or 50, mode = "exactly" }) end end
  return e
end
local function spot(name, x, y, d) return s.can_place_entity({ name = name, position = { OX + x, OY + y }, direction = d, force = "player" }) end

-- A machine with its recipe, an endless pipe on each fluid connection, an endless chest that feeds it and a chest that takes from it.
local function machine(name, x, y, recipe, wants)
  local e = put(name, x, y)
  if not e then return nil end
  e.set_recipe(recipe)
  local r = prototypes.recipe[recipe]

  for i = 1, e.fluids_count do
    local filter = e.get_fluid_filter(i)
    if filter then for _, c in pairs(e.get_fluid_box_pipe_connections(i) or {}) do
      local pipe = s.create_entity({ name = "infinity-pipe", position = c.target_position, force = "player" })
      if pipe then
        local making = false
        for _, p in pairs(r.products) do if p.name == filter.name then making = true end end
        pipe.set_infinity_pipe_filter({ name = filter.name, percentage = making and 0 or 1, mode = making and "exactly" or "at-least" })
        break
      end
    end end
  end
  local half = e.prototype.tile_width / 2
  local solid = false
  for _, p in pairs(r.products) do solid = solid or p.type == "item" end
  local jobs = {}
  if wants and #wants > 0 then jobs[#jobs + 1] = "in" end
  if solid then jobs[#jobs + 1] = "out" end
  for _, job in ipairs(jobs) do
    local done = false
    for _, side in ipairs({ { 0, -1, D.north, D.south }, { 0, 1, D.south, D.north }, { -1, 0, D.west, D.east }, { 1, 0, D.east, D.west } }) do
      for k = -half + 0.5, half - 0.5 do
        if not done then
          local ix = x + side[1] * (half + 0.5) + (side[1] == 0 and k or 0)
          local iy = y + side[2] * (half + 0.5) + (side[2] == 0 and k or 0)
          if spot("fast-inserter", ix, iy) and spot("steel-chest", ix + side[1], iy + side[2]) then
            -- An inserter's direction is where it takes from.
            put("fast-inserter", ix, iy, { direction = job == "in" and side[3] or side[4] })
            if job == "in" then filled(ix + side[1], iy + side[2], wants) else put("steel-chest", ix + side[1], iy + side[2]) end
            done = true
          end
        end
      end
    end
    if not done then missing[#missing + 1] = job .. " of " .. name .. "@" .. x .. "," .. y end
  end
  return e
end

local TILES = { "fulgoran-dust", "fulgoran-dunes", "fulgoran-sand", "fulgoran-rock", "fulgoran-paving", "fulgoran-walls",
  "fulgoran-conduit", "fulgoran-machinery", "oil-ocean-shallow", "oil-ocean-shallow-2", "oil-ocean-deep", "oil-ocean-deep-2" }
-- name, x: how far along the ruins' row.
local RUINS = { { "fulgoran-ruin-small", -50 }, { "fulgoran-ruin-medium", -46 }, { "fulgoran-ruin-stonehenge", -41 }, { "fulgoran-ruin-big", -36 },
  { "fulgoran-ruin-huge", -29 }, { "fulgoran-ruin-colossal", -21 }, { "fulgoran-ruin-vault", -8 }, { "fulgoran-ruin-attractor", 4 },
  { "fulgurite", 10 }, { "fulgurite-small", 14 }, { "big-fulgora-rock", 18 }, { "fulgora-sunk-ruin-big", 28 }, { "fulgora-sunk-ruin-medium-tall", 36 } }
-- name, x, direction, recipe, what an endless chest gives it.
local KINDS = { { "recycler", -44, D.north }, { "recycler", -40, D.east }, { "electromagnetic-plant", -32, D.north, "supercapacitor" }, { "lightning-rod", -26, D.north },
  { "lightning-collector", -22, D.north }, { "tesla-turret", -17, D.north }, { "accumulator", -12, D.north } }

local function states()
  -- One row per state: working is the chain's; here idle, without power, damaged, marked for removal, ghost.
  for row, state in ipairs({ "idle", "damaged", "marked", "ghost", "off" }) do
    local y = state == "off" and -3 or -34 + (row - 1) * 7
    for _, k in ipairs(KINDS) do
      if state == "ghost" then
        put("entity-ghost", k[2], y, { inner_name = k[1], direction = k[3], quiet = true })
      else
        local e = put(k[1], k[2], y, { direction = k[3] })
        if e then
          if k[4] then e.set_recipe(k[4]) end
          if state == "damaged" then e.health = e.max_health * 0.3 end
          if state == "marked" then e.order_deconstruction("player") end
        end
      end
    end
    if state ~= "off" and state ~= "ghost" then put("substation", -36, y + 3) put("substation", -20, y + 3) end
  end
end

local function chain()
  put("electric-energy-interface", 0, -36) put("substation", -8, -32)
  for x = 3, 51, 16 do for y = -36, 12, 16 do put("substation", x, y) end end
  -- Scrap, two drills, a belt, two recyclers onto a second belt, a filter inserter and a chest for each result.
  for x = 6, 15 do for y = -34, -27 do put("scrap", x + 0.5, y + 0.5, { amount = 50000, quiet = true }) end end
  put("electric-mining-drill", 8.5, -30.5, { direction = D.south }) put("electric-mining-drill", 12.5, -30.5, { direction = D.south })
  for x = 6, 22 do put("transport-belt", x + 0.5, -28.5, { direction = D.east }) end
  for i, x in ipairs({ 17, 21 }) do
    put("fast-inserter", x + 0.5, -27.5, { direction = D.north })
    local r = put("recycler", x + 1, -25, { direction = D.south, quality = i == 2 and "rare" or "normal" })
    if r and i == 2 then local m = r.get_module_inventory() if m then m.insert({ name = "quality-module-3", count = 4 }) end end
  end
  for x = 16, 50 do put("fast-transport-belt", x + 0.5, -22.5, { direction = D.east }) end
  local results = {}
  for _, p in ipairs(prototypes.recipe["scrap-recycling"].products) do results[#results + 1] = p.name end
  for i, name in ipairs(results) do
    local x = 24 + i * 2
    local e = put("fast-inserter", x + 0.5, -21.5, { direction = D.north })
    if e then pcall(function() e.use_filters = true end) e.set_filter(1, { name = name, quality = "normal", comparator = ">=" }) end
    put("steel-chest", x + 0.5, -20.5)
  end
  -- A recycler that feeds a second one, as a line that eats what is left over.
  filled(27.5, -32.5, { { "iron-gear-wheel", 50 }, { "low-density-structure", 20 } })
  put("fast-inserter", 28.5, -32.5, { direction = D.west })
  put("recycler", 31, -33, { direction = D.east }) put("recycler", 35, -33, { direction = D.east })
  put("steel-chest", 37.5, -33.5) put("steel-chest", 37.5, -32.5)
  -- The jam: a recycler whose belt ends, a filter that waits for something that never comes, a full chest.
  filled(41.5, -32.5, { { "scrap", 50 } }) put("fast-inserter", 42.5, -32.5, { direction = D.west })
  put("recycler", 45, -33, { direction = D.east })
  for x = 47, 50 do put("transport-belt", x + 0.5, -33.5, { direction = D.east }) end
  local e = put("fast-inserter", 49.5, -32.5, { direction = D.north })
  if e then pcall(function() e.use_filters = true end) e.set_filter(1, "holmium-ore") end
  local full = put("steel-chest", 49.5, -31.5)
  if full then full.insert({ name = "stone", count = 5000 }) end
  -- The chain from holmium ore to the science pack, each step with endless side ingredients.
  machine("chemical-plant", 8.5, -11.5, "holmium-solution", { { "holmium-ore" }, { "stone" } })
  machine("foundry", 18.5, -11.5, "holmium-plate")
  machine("electromagnetic-plant", 28, -12, "electrolyte", { { "stone" } })
  machine("electromagnetic-plant", 40, -12, "superconductor", { { "holmium-plate" }, { "copper-plate" }, { "plastic-bar" } })
  machine("electromagnetic-plant", 8, 2, "supercapacitor", { { "holmium-plate" }, { "superconductor" }, { "electronic-circuit" }, { "battery" } })
  machine("electromagnetic-plant", 20, 2, "electromagnetic-science-pack", { { "supercapacitor" }, { "accumulator" } })
  machine("electromagnetic-plant", 32, 2, "tesla-ammo", { { "supercapacitor" }, { "plastic-bar" } })
  machine("electromagnetic-plant", 44, 2, "electromagnetic-plant", { { "holmium-plate", 200 }, { "steel-plate" }, { "processing-unit" }, { "refined-concrete" } })
end

local function storm()
  -- A corner of its own: rods and collectors that fill accumulators, lamps on them, and things outside their cover.
  for _, p in ipairs({ { -48, 12 }, { -38, 12 }, { -48, 22 } }) do put("lightning-rod", p[1], p[2]) end
  put("lightning-collector", -30, 16)
  for x = -46, -36, 2 do for y = 15, 17, 2 do put("accumulator", x, y) end end
  put("substation", -41, 20) put("substation", -33, 12)
  put("lightning-rod", 48, -50)
  put("small-lamp", -44.5, 12.5) put("small-lamp", -34.5, 17.5)
  put("assembling-machine-2", -42.5, 24.5) put("solar-panel", -29.5, 25.5)
end

local function guns()
  local t = put("tesla-turret", -10, 14) put("substation", -10, 18) put("electric-energy-interface", -14, 18)
end

local function rails()
  -- Ground rails, a ramp up, elevated rails over shallow and deep oil on supports, a ramp down.
  floor("oil-ocean-shallow", -22, 33, 22, 51) floor("oil-ocean-deep", -10, 33, 10, 51)
  local y = 42
  storage.rail = {}
  local function rail(name, x, d, at) local e = put(name, x, at or y, { direction = d }) storage.rail[#storage.rail + 1] = name .. "@" .. x .. "=" .. tostring(e ~= nil) return e end
  for x = -52, -42, 2 do rail("straight-rail", x + 1, D.east) end
  rail("rail-ramp", -32, D.east)
  for x = -23, 23, 2 do rail("elevated-straight-rail", x, D.east) end
  for x = -24, 24, 8 do rail("rail-support", x + 1, D.east) end
  rail("rail-ramp", 32, D.west)
  -- A train up there, over the deep.
  local loco = rail("locomotive", 4, D.east) rail("cargo-wagon", -3, D.east) rail("fluid-wagon", -10, D.east)
  if loco then loco.get_fuel_inventory().insert({ name = "solid-fuel", count = 50 }) end
  for x = 40, 50, 2 do rail("straight-rail", x + 1, D.east) end
end

local function rocket()
  put("rocket-silo", -44, 62) put("cargo-landing-pad", -30, 62) put("cargo-bay", -24, 62) put("substation", -36, 62) put("electric-energy-interface", -36, 58)
end

local function plants()
  -- What lies on the ground here: rocks, plants and bits of ruin, on their own ground.
  local names = { "medium-fulgora-rock", "small-fulgora-rock", "tiny-fulgora-rock", "medium-fulgoran-gravewort", "small-fulgoran-gravewort", "urchin-cactus",
    "fulgoran-ruin-tiny", "fulgora-sunk-ruin-medium", "fulgora-sunk-ruin-small", "fulgora-sunk-ruin-big-decal" }
  local list = {}
  for i, n in ipairs(names) do
    for k = 0, 2 do list[#list + 1] = { name = n, position = { math.floor(OX - 52 + i * 5 + k % 2 * 2), math.floor(OY - 40 + k) }, amount = 1 } end
  end
  s.create_decoratives({ check_collision = false, decoratives = list })
end

local function build()
  s = game.surfaces.fulgora or game.planets.fulgora.create_surface()
  s.request_to_generate_chunks({ 0, 0 }, 9) s.request_to_generate_chunks({ OX, OY }, 5) s.force_generate_chunk_requests()
  local a = { { OX - HX, OY - HY }, { OX + HX, OY + HY } }
  for _, e in pairs(s.find_entities_filtered({ area = a })) do if e.valid and e.type ~= "character" then e.destroy() end end
  floor("fulgoran-dust", -HX, -HY, HX - 1, HY - 1)
  s.destroy_decoratives({ area = a })
  s.freeze_daytime = true s.daytime = 0
  local f = game.forces.player
  f.research_all_technologies()
  for i, n in ipairs(TILES) do floor(n, -52 + (i - 1) * 8 + 1, -70, -52 + (i - 1) * 8 + 7, -63) end
  -- Two ruins that stand in the oil get some.
  floor("oil-ocean-shallow", 23, -58, 42, -46)
  for _, r in ipairs(RUINS) do put(r[1], r[2], -52, { force = "neutral", quiet = true }) end
  plants() states() chain() storm() guns() rails() rocket()
  f.chart(s, { { OX - HX - 40, OY - HY - 40 }, { OX + HX + 40, OY + HY + 40 } }) f.chart(s, { { -200, -200 }, { 200, 200 } })
  return missing
end

remote.add_interface("zenith_fulgora", { build = build, rails = function() return storage.rail end })

if MODE == "photo" then
  script.on_event(defines.events.on_tick, function(e)
    local p = storage.photo or { i = 0, at = e.tick + 120 }
    storage.photo = p
    if e.tick < p.at then return end
    local f = game.surfaces.fulgora
    if p.i == 0 then for _, x in pairs(f.find_entities_filtered({ force = "player" })) do pcall(function() x.destructible = false end) end end
    local shot = SHOTS[p.i]
    if shot and p.shot ~= p.i then
      p.shot = p.i
      p.at = e.tick + 5  -- the picture is drawn after this tick, so the light of the next place comes later
      local hand = (shot.hold or shot.point) and game.connected_players[1] or nil
      game.take_screenshot({ surface = f, player = hand, by_player = hand, show_cursor_building_preview = hand ~= nil, position = { shot.x, shot.y }, resolution = { @W@, @H@ }, zoom = shot.zoom or 1, show_entity_info = shot.alt or false,
        show_gui = shot.point ~= nil, anti_alias = true, hide_clouds = true, hide_fog = true, path = "zenith-fulgora/" .. shot.name .. ".png", quality = 100 })
      return
    end
    p.i = p.i + 1
    shot = SHOTS[p.i]
    if not shot then
      if not p.done then p.done = true helpers.write_file("zenith-fulgora/done.txt", "done") end
      p.at = math.huge
      return
    end
    f.freeze_daytime = true
    f.daytime = shot.day or 0
    p.at = e.tick + (shot.settle or 45)
    local pl = game.connected_players[1]
    if pl and (shot.hold or shot.point) then
      if pl.character then pl.character.destructible = false end
      pl.teleport({ shot.x, shot.y + 4 }, f)
      if shot.hold then pl.cursor_stack.set_stack({ name = shot.hold, count = 5 }) else pl.clear_cursor() pl.update_selected_entity({ shot.point[1], shot.point[2] }) end
    end
    if shot.fight then
      for i = -2, 2 do f.create_entity({ name = "behemoth-biter", position = { shot.fight[1] + math.abs(i), shot.fight[2] + i * 2 }, force = "enemy" }) end
      p.at = e.tick + 50
    else
      for _, x in pairs(f.find_entities_filtered({ force = "enemy" })) do x.destroy() end
    end
    if shot.bolt then
      -- A bolt lives 36 ticks: the picture is taken 14 after it sets off.
      p.at = e.tick + 60
      storage.bolt = { at = e.tick + 46, x = shot.bolt[1], y = shot.bolt[2] }
    end
  end)
  script.on_nth_tick(1, function(e)
    local b = storage.bolt
    if b and e.tick >= b.at then
      storage.bolt = nil
      game.surfaces.fulgora.execute_lightning({ name = "lightning", position = { b.x, b.y } })
    end
  end)
end
"""

INFO = {"name": SCENE, "version": "0.0.1", "title": "Zenith's Fulgora scene", "author": "Zenith", "factorio_version": "2.1",
        "description": "Builds the scene of tools/look/planet_fulgora.py and takes Factorio's own pictures of it.",
        "dependencies": ["base >= 2.1.0", "space-age"]}


def log(*a):
    print(*a, flush=True)


def quiet_seconds():
    """Seconds since anybody touched the mouse or a key of this PC."""
    if os.name != "nt":
        return 1e9

    class Last(ctypes.Structure):
        _fields_ = [("size", ctypes.c_uint), ("tick", ctypes.c_uint)]

    last = Last(ctypes.sizeof(Last), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(last))
    return ((ctypes.windll.kernel32.GetTickCount() - last.tick) & 0xFFFFFFFF) / 1000.0


class Guard:
    """Windows only while nobody uses the PC: they open after `quiet` seconds without input, and the first input, or `most` seconds, ends them."""

    def __init__(self, quiet=300.0, most=1200.0):
        self.quiet, self.most, self.why, self.pids, self.over, self.began = quiet, most, "", [], threading.Event(), 0.0

    def begin(self, lock, seconds=7200.0):
        """Waits for a quiet PC and for the lock; the lock isn't held while only waiting for quiet."""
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
        self.began = time.time()
        log(f"nobody at the PC for {quiet_seconds():.0f} s; the window lock is ours")
        threading.Thread(target=self._watch, daemon=True).start()

    def _watch(self):
        import owner_game
        while not self.over.wait(0.5):
            if quiet_seconds() < time.time() - self.began:
                self.why = "somebody is at the PC again"
            elif time.time() - self.began > self.most:
                self.why = f"more than {self.most / 60:.0f} minutes"
            if self.why:
                log("STOPPED:", self.why)
                for pid in self.pids:
                    owner_game.end_tree(pid)
                return


GUARD = Guard()


def shots(names=None):
    """Every picture: name, the place it shows (map tiles), time of day, zoom. Yard places are from its middle."""
    ox, oy = YARD
    out = []

    def add(name, x, y, day=0.0, yard=True, **more):
        out.append(dict({"name": name, "x": x + (ox if yard else 0), "y": y + (oy if yard else 0), "day": day}, **more))

    # Dusk and night first: if the run has to stop early, these are the ones that matter most.
    for d in (0.0, 0.30, 0.35, 0.40, 0.45, 0.5):
        add("coast-%.2f" % d, 57, -10, d, False)
    add("storm-night", -39, 17, 0.5)
    add("bolt-ground", 26, 54, 0.5, bolt=[ox + 26, oy + 60])
    add("bolt-rod", 44, -54, 0.5, bolt=[ox + 48, oy - 50])
    add("bolt-collector", -30, 11, 0.5, bolt=[ox - 30, oy + 16])
    add("chain-night", 24, -8, 0.5)
    add("tiles-oil", 24, -66)
    add("tiles-land", -29, -66)
    add("rails", 0, 42)
    add("rails-ramp", -32, 42)
    add("chain-machines", 24, -8)
    add("chain-scrap", 28, -27)
    add("ruins-small", -36, -50)
    add("ruins-vault", -8, -50)
    add("ruins-rocks", 26, -50)
    add("states-top", -29, -26)
    add("states-bottom", -29, -9)
    add("storm-day", -39, 17)
    add("plants", -26, -39)
    add("rocket", -34, 62)
    add("vault-place", 30, 96, 0.0, False, zoom=0.75)
    add("fulgurites", -214, -87, 0.0, False)
    add("ruin-field", 136, -9, 0.0, False, zoom=0.75)
    add("sunk-ruins", -70, 50, 0.0, False)
    # What a player sees with something in hand or under the pointer: Factorio's half. Zenith's is PLAY.
    add("train", 0, 40)
    add("tesla", -4, 14, 0.0, fight=[ox + 2, oy + 14])
    add("tesla-night", -4, 14, 0.5, fight=[ox + 2, oy + 14])
    add("hold-rod", -38, 20, hold="lightning-rod", only="factorio")
    add("hold-collector", -38, 20, hold="lightning-collector", only="factorio")
    add("point-rod", -48, 15, point=[ox - 47.5, oy + 12.5], only="factorio")
    add("point-collector", -30, 19, point=[ox - 30, oy + 16], only="factorio")
    add("point-solar", -30, 28, point=[ox - 29.5, oy + 25.5], only="factorio")
    add("point-recycler", 18, -22, point=[ox + 18, oy - 25], only="factorio")
    return [s for s in out if not names or any(s["name"].startswith(n) for n in names)]


def play_steps(pump):
    """Zenith's hand steps: name, what is held, where the character stands, what it points at (map tiles), the held thing's direction."""
    ox, oy = YARD
    px, py, pdir = pump
    rows = [("hold-rod", "lightning-rod", -38, 29, -38.5, 26.5), ("hold-collector", "lightning-collector", -38, 29, -39, 27), ("hold-chest-on-oil", "iron-chest", 0, 50, 0.5, 46.5),
            ("point-rod", "", -48, 16, -47.5, 12.5), ("point-collector", "", -30, 20, -30, 16), ("point-solar", "", -30, 29, -29.5, 25.5), ("point-recycler", "", 18, -19, 18, -25)]
    out = [{"name": n, "item": item, "x": ox + x, "y": oy + y, "tx": ox + tx, "ty": oy + ty, "dir": 0} for n, item, x, y, tx, ty in rows]
    out.insert(2, {"name": "hold-pump", "item": "offshore-pump", "x": px, "y": py + 3, "tx": px, "ty": py, "dir": int(pdir)})
    return out


def scene_mod(folder, mode="server", names=None):
    """Writes the scene mod into `folder` and returns its place."""
    mod = pathlib.Path(folder) / SCENE
    mod.mkdir(parents=True, exist_ok=True)
    text = CONTROL
    for key, value in {"MODE": mode, "SHOTS": json.dumps(shots(names)), "OX": YARD[0], "OY": YARD[1], "HX": HALF[0], "HY": HALF[1],
                       "W": SIZE[0], "H": SIZE[1]}.items():
        text = text.replace("@%s@" % key, str(value))
    (mod / "control.lua").write_text(text, encoding="utf-8", newline="\n")
    (mod / "info.json").write_text(json.dumps(INFO), encoding="utf-8", newline="\n")
    return mod


class Server(ScratchServer):
    def __init__(self, work, save=None):
        self.work = pathlib.Path(work)
        copy = None
        if save is not None:
            copy = self.work / "server.zip"
            shutil.copyfile(save, copy)
        super().__init__(udp_port=UDP, game_port=GAME, rcon_port=RCON, seed=123456, save_path=copy, extra_mods=[scene_mod(self.work / "mod")])

    def lua(self, code, timeout=60.0, mod=False):
        """Runs Lua (in the bridge's own state with `mod`) and returns what it prints."""
        body = " ".join(line.strip() for line in code.strip().splitlines() if not line.strip().startswith("--"))
        return self.rcon(("/sc __factorio-3d-bridge__ " if mod else "/sc ") + body, timeout=timeout).strip()

    def ready(self):
        self.start(wait_timeout=240)
        for _ in range(2):
            self.lua("rcon.print(1)")  # a map's first command only warns
        log(self.all_ground())  # the base stands far from where the character has been
        return self


def jam(server):
    """Fills the last recycler's output once it is at work: by itself it takes minutes until a slot is full. Before its first craft it has no slots of its own for the results."""
    return server.lua(f"""local e=game.surfaces.fulgora.find_entities_filtered{{name='recycler',position={{{YARD[0] + 45},{YARD[1] - 33}}},radius=1}}[1]
        for _,p in ipairs(prototypes.recipe['scrap-recycling'].products) do e.get_output_inventory().insert{{name=p.name,count=1000}} end rcon.print(e.get_output_inventory().get_item_count())""")


def make_base(a, work):
    with Server(work) as server:
        server.ready()
        told = server.lua("rcon.print(helpers.table_to_json(remote.call('zenith_fulgora', 'build')))", timeout=240)
        log("not placed:", told)
        log("rails:", server.lua("rcon.print(table.concat(remote.call('zenith_fulgora', 'rails'), ' '))"))
        time.sleep(a.settle)
        log("the stuck recycler holds", jam(server), "results")
        # In a window a new player's welcome stops the game until somebody presses Tab.
        log("no welcome:", server.lua("local ok,e=pcall(function() remote.call('freeplay','set_skip_intro',true) remote.call('freeplay','set_disable_crashsite',true) end) rcon.print(tostring(ok)..' '..tostring(e))"))
        log(server.lua("""local s=game.surfaces.fulgora local o={} for _,e in pairs(s.find_entities_filtered{type={'assembling-machine','furnace'},force='player'})
        do local n for k,v in pairs(defines.entity_status) do if v==e.status then n=k end end o[#o+1]=e.name..'@'..e.position.x..','..e.position.y..' '..tostring(n)..' '..(e.products_finished or 0) end rcon.print(table.concat(o,'\\n'))"""))
        server.rcon("/server-save fulgora-base", timeout=120)
        saved = server.saves_dir / "fulgora-base.zip"
        limit = time.time() + 60
        while not saved.exists() and time.time() < limit:
            time.sleep(0.5)
        time.sleep(2)
        shutil.copyfile(saved, a.out / "fulgora-base.zip")
    log("saved", a.out / "fulgora-base.zip")
    return 0


# --- the checks that need no window ---------------------------------------------------------------

OK = []


def report(ok, what, detail=""):
    OK.append(bool(ok))
    log(("PASS " if ok else "FAIL ") + what + (f"  ({detail})" if detail else ""))


class Player:
    """The bridge's own client, played by this script (tools/live/live_lib.py), its character on Fulgora."""

    def __init__(self, server):
        import live_lib
        import rcon
        rcon.PORT, rcon.PASSWORD = server.rcon_port, server.rcon_password
        live_lib.FACTORIO_PORT, live_lib.CLIENT_PORT = UDP, CLIENT
        self.lib, self.server = live_lib, server
        self.c = live_lib.Client(UDP, CLIENT)
        live_lib.handshake(self.c)
        self.hello = (1.0, {"t": "hello", "v": 1, "sid": self.c.sid, "w": 1})
        self.said = []
        server.lua("game.forces.player.character_running_speed_modifier=0")

    def pump(self, seconds, until=None):
        got = self.c.pump(seconds, every=self.hello, until=until)
        self.said += [m.get("text", "") for m in got if m.get("t") == "msg"]
        return got

    def go(self, x, y, wait=1.0):
        """Puts the character at (x, y) on Fulgora, the chunks round it watched."""
        self.server.lua(f"local c=storage.f3d.puppet c.teleport({{{x},{y}}}, game.surfaces.fulgora)", mod=True)
        got = self.pump(wait)
        cx, cy = math.floor(x / 32), math.floor(y / 32)
        self.c.send({"t": "sub", "c": [[cx + a, cy + b] for a in range(-2, 3) for b in range(-2, 3)]})
        self.c.send({"t": "focus", "x": int(x * 256), "y": int(y * 256), "r": 64})
        return got + self.pump(wait)

    def of(self, msgs, t):
        return [m for m in msgs if m.get("t") == t]


def check_surface(server, player):
    """What the planet is: its properties and what can't be built there, against the prototypes."""
    got = player.go(*YARD, wait=3.0)
    msg = (player.of(got, "planet") or [{}])[-1]
    want = json.loads(server.lua("local s=game.surfaces.fulgora local o={} for k in pairs(prototypes.surface_property) do o[k]=s.get_property(k) end rcon.print(helpers.table_to_json(o))"))
    report(msg.get("name") == "fulgora" and all(abs(msg.get("props", {}).get(k, -1) - v) < 1e-6 for k, v in want.items()),
           "surface: pressure, gravity, magnetic field, solar power and day length as the game says", str(msg.get("props")))
    ids = {i: n for i, (n, _) in player.c.protos.items()}
    ours = sorted(str(ids.get(r[0] if isinstance(r, list) else r, r)) for r in msg.get("nb", []))
    game = sorted(server.lua("""local s=game.surfaces.fulgora local o={} for n,p in pairs(prototypes.entity) do local ok=true for _,c in pairs(p.surface_conditions or {}) do
        local v=s.get_property(c.property) if v<c.min or v>c.max then ok=false end end if not ok and p.items_to_place_this and #p.items_to_place_this>0 then o[#o+1]=n end end rcon.print(table.concat(o,' '))""").split())
    report(set(game) <= set(ours), "surface: what Factorio won't let be built on Fulgora is known", f"game {game}; the bridge {ours}")


def check_chances(server, player):
    """The chance of each result of a recipe, as Factoriopedia, a machine's window and the pointer's panel get it."""
    for name in ("scrap-recycling", "iron-gear-wheel-recycling", "uranium-processing"):
        want = json.loads(server.lua(f"""local o={{}} for _,p in ipairs(prototypes.recipe['{name}'].products) do local a=p.amount or (p.amount_min+p.amount_max)/2
            o[#o+1]={{p.name,(a+(p.extra_count_fraction or 0))*(p.independent_probability or 1)*(p.shared_probability.max-p.shared_probability.min)}} end rcon.print(helpers.table_to_json(o))"""))
        player.c.send({"t": "pedia", "kind": "recipe", "name": name})
        page = (player.of(player.pump(3, until=lambda m: m.get("t") == "pedia"), "pedia") or [{}])[-1].get("d", {})
        have = {r[1]: r[2] for r in page.get("prod", [])}
        wrong = [f"{n} {have.get(n)} for {round(v, 4)}" for n, v in want if abs(float(have.get(n) or 0) - v) > 0.002]
        report(not wrong, f"chances: {name} in Factoriopedia", "; ".join(wrong)[:500] + f" detail {str(page.get('prod_detail'))[:160]}")
    place = server.lua("""local s=game.surfaces.fulgora for _,e in pairs(s.find_entities_filtered{name='recycler',quality='normal'}) do local r=e.get_recipe() or (e.previous_recipe and e.previous_recipe.name)
        local n=r and (type(r)=='string' and r or r.name) if e.position.x-(%d)==18 and n then rcon.print(e.unit_number..' '..e.position.x..' '..e.position.y..' '..n) end end""" % YARD[0]).split()
    if len(place) < 4:
        return report(False, "chances: the chain's recycler", str(place))
    unit, x, y = int(place[0]), float(place[1]), float(place[2])
    player.go(x - 3, y + 6)
    player.c.send({"t": "hinfo", "q": 7, "u": unit, "p": player.c.proto_id("recycler"), "x": round(x * 256), "y": round(y * 256)})
    info = (player.of(player.pump(3, until=lambda m: m.get("t") == "hinfo"), "hinfo") or [{}])[-1]
    rates = {r[1]: r[2] / 1000 for r in (info.get("io") or {}).get("o", [])}
    scrap = {r[1]: r[2] / 1000 for r in (info.get("io") or {}).get("i", [])}
    need = scrap.get("scrap", 0) * 0.2
    report(abs(rates.get("iron-gear-wheel", 0) - need) < 0.02, "chances: gear wheels a second over a recycler of scrap",
           f"{rates.get('iron-gear-wheel')} shown, {need:.3f} right at {scrap}; results together {sum(rates.values()):.2f} a second from {scrap.get('scrap')} scrap")


def check_oil(server, player):
    """The oil ocean: walking, what may stand on it, an offshore pump."""
    found = server.lua("""local s=game.surfaces.fulgora local best for _,t in pairs(s.find_tiles_filtered{name={'fulgoran-rock','fulgoran-dust','fulgoran-sand','fulgoran-dunes'},area={{-190,-190},{190,190}}}) do local x,y=t.position.x+0.5,t.position.y+0.5
        for _,d in pairs{0,4,8,12} do if not best and s.can_place_entity{name='offshore-pump',position={x,y},direction=d,force='player',build_check_type=defines.build_check_type.manual} then best={x,y,d} end end if best then break end end
        rcon.print(best and (best[1]..' '..best[2]..' '..best[3]) or 'none')""", timeout=90).split()
    if len(found) == 3:
        x, y, d = float(found[0]), float(found[1]), int(found[2])
        server.lua("local c=storage.f3d.puppet c.insert{name='offshore-pump',count=5} c.insert{name='iron-chest',count=5}", mod=True)
        player.go(x, y, wait=1.5)
        spot = server.lua(f"local c=storage.f3d.puppet local p=c.surface.find_non_colliding_position('character',{{{x}+2,{y}+2}},8,0.5) c.teleport(p) rcon.print(p.x..' '..p.y)", mod=True)
        player.pump(0.5)
        player.c.send({"t": "build", "item": "offshore-pump", "x": round(x * 256), "y": round(y * 256), "d": d})
        player.pump(1.5)
        made = server.lua(f"local e=game.surfaces.fulgora.find_entities_filtered{{name='offshore-pump',position={{{x},{y}}},radius=2}}[1] rcon.print(e and (e.name..' '..tostring(e.get_fluid_source_fluid())) or 'none')")
        report(made == "offshore-pump heavy-oil", "oil: an offshore pump the client asks for stands on the shore and pumps heavy oil", f"{made}; at {x}, {y} facing {d}, character {spot}; {player.said[-2:]}")
    # Walking 1.2 s east on each ground of the tile strip would leave it, so a wide patch of each is used.
    speeds = {}
    for name in ("fulgoran-dust", "oil-ocean-shallow", "oil-ocean-deep"):
        server.lua(f"local s=game.surfaces.fulgora local t={{}} for x=-10,10 do for y=-4,4 do t[#t+1]={{name='{name}',position={{{YARD[0]}+40+x,{YARD[1]}+28+y}}}} end end s.set_tiles(t)")
        player.go(YARD[0] + 33, YARD[1] + 28.5, wait=0.6)
        code = "local p=storage.f3d.puppet.position rcon.print(p.x..' '..p.y..' '..game.tick)"
        end = time.time() + 1.6
        first = None
        while time.time() < end:
            player.c.send({"t": "walk", "d": 4})
            player.pump(0.12)
            if first is None and end - time.time() < 1.2:
                first = [float(v) for v in server.lua(code, mod=True).split()]
        last = [float(v) for v in server.lua(code, mod=True).split()]
        player.c.send({"t": "walk", "d": -1})
        speeds[name] = (last[0] - first[0]) / max(1.0, last[2] - first[2]) * 60
    base = speeds["fulgoran-dust"]
    report(abs(speeds["oil-ocean-shallow"] / base - 0.8) < 0.05 and abs(speeds["oil-ocean-deep"] / base - 0.5) < 0.05,
           "oil: the character wades at 0.8 of its speed in the shallow and 0.5 in the deep", str({k: round(v, 2) for k, v in speeds.items()}))
    player.c.send({"t": "build", "item": "iron-chest", "x": round((YARD[0] + 38.5) * 256), "y": round((YARD[1] + 28.5) * 256), "d": 0})
    player.said.clear()
    player.pump(1.0)
    report(server.lua(f"rcon.print(game.surfaces.fulgora.count_entities_filtered{{name='iron-chest',position={{{YARD[0] + 38.5},{YARD[1] + 28.5}}},radius=1}})") == "0" and player.said,
           "oil: a chest on the deep oil is refused, with a reason", str(player.said))


STORM = """local s=game.surfaces.fulgora FS={seen={},n=0,list={},e={},ticks=0}
script.on_nth_tick(1,function() FS.ticks=FS.ticks+1 for _,b in pairs(s.find_entities_filtered{type='lightning',area={{%d,%d},{%d,%d}}}) do local p=b.position local k=p.x..','..p.y
if not FS.seen[k] then FS.seen[k]=true FS.n=FS.n+1 FS.list[#FS.list+1]={math.floor(p.x*256),math.floor((p.y+25)*256),game.tick} end end
for _,a in pairs(FS.rods) do if a.valid then local was=FS.e[a.unit_number] or a.energy if a.energy>was+5e6 then FS.hits=(FS.hits or 0)+1 FS.at=FS.at or {} local k=a.name FS.at[k]=(FS.at[k] or 0)+1
FS.log=FS.log or {} FS.log[#FS.log+1]={math.floor(a.position.x*256),math.floor(a.position.y*256),game.tick} end FS.e[a.unit_number]=a.energy a.energy=0 FS.e[a.unit_number]=0 end end end)"""


def check_storm(server, player):
    """A real storm over the yard: every bolt the game makes against every strike the bridge tells, caught ones on their rod."""
    ox, oy = YARD
    player.go(ox - 38, oy + 17)
    r = 64
    server.lua("FR={} for _,e in pairs(game.surfaces.fulgora.find_entities_filtered{name={'lightning-rod','lightning-collector'},force='player'}) do FR[#FR+1]=e end")
    server.lua("local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime=0.5 " + (STORM % (ox - 38 - r, oy + 17 - r - 25, ox - 38 + r, oy + 17 + r - 25)).replace("FS.rods", "FR"))
    told = []
    start = time.time()
    while time.time() - start < 40:
        told += [r for m in player.of(player.pump(1.0), "lt") for r in m["l"]]
    truth = json.loads(server.lua("script.on_nth_tick(1,nil) rcon.print(helpers.table_to_json({n=FS.n,list=FS.list,hits=FS.hits or 0,at=FS.at or {},log=FS.log or {},ticks=FS.ticks}))"))
    caught = [r for r in told if r[2] == 1]
    log(f"     storm: {truth['ticks']} ticks, the game made {truth['n']} bolts near, the bridge told {len(told)}, {len(caught)} of them caught; "
        f"rods took {truth['hits']} strikes: {truth['at']}")
    report(abs(len(told) - truth["n"]) <= max(3, 0.1 * truth["n"]) and truth["n"] > 10, "storm: every bolt is told once", f"{len(told)} of {truth['n']}")
    rods = {(r[0], r[1]) for r in truth["log"]}
    ours = [r for r in caught if (r[0], r[1]) in rods]
    report(abs(len(ours) - truth["hits"]) <= max(2, 0.1 * truth["hits"]), "storm: strikes that charged one of our rods are told as caught there", f"{len(ours)} told, {truth['hits']} real")
    from collections import Counter
    place = lambda rows: ", ".join(f"({round(x / 256 - ox, 1)}, {round(y / 256 - oy, 1)}) x{n}" for (x, y), n in Counter((r[0], r[1]) for r in rows).items())
    log("     struck in the game, from the yard's middle:", place(truth["log"]))
    log("     told as caught there:", place(caught))
    log("     told as in the ground:", place([r for r in told if r[2] == 0]))
    server.lua("local s=game.surfaces.fulgora s.daytime=0")


def check_day(server, player):
    """When lightning strikes: bolts a minute at each time of day (the game itself, for the plan)."""
    out = []
    server.lua("local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime=0")
    player.pump(3.0)  # what is left of a storm before
    for d in (0.0, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5, 0.6, 0.7, 0.75):
        server.lua(f"local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime={d} FD=0 FDS={{}} script.on_nth_tick(6,function() for _,b in pairs(s.find_entities_filtered{{type='lightning'}}) do local k=b.position.x..','..b.position.y if not FDS[k] then FDS[k]=1 FD=FD+1 end end end)")
        player.pump(3.0)
        out.append((d, int(server.lua("script.on_nth_tick(6,nil) rcon.print(FD)")), server.lua("rcon.print(string.format('%.2f',game.surfaces.fulgora.darkness))")))
    log("     bolts on the whole map in 3 s by time of day (daytime, bolts, darkness):", out)
    server.lua("game.surfaces.fulgora.daytime=0")
    report(out[0][1] == 0 and out[6][1] > 0, "day: storms come at night and not at noon")


def check_jam(server, player):
    """A recycling line that is stuck: what the game says of the recycler, and what the bridge shows of it."""
    jam(server)
    player.pump(4)
    place = server.lua(f"local e=game.surfaces.fulgora.find_entities_filtered{{name='recycler',position={{{YARD[0] + 45},{YARD[1] - 33}}},radius=1}}[1] local n for k,v in pairs(defines.entity_status) do if v==e.status then n=k end end rcon.print(e.unit_number..' '..e.position.x..' '..e.position.y..' '..n)").split()
    unit, x, y = int(place[0]), float(place[1]), float(place[2])
    player.go(x, y + 6, wait=1.5)
    player.c.send({"t": "open", "u": unit, "p": player.c.proto_id("recycler"), "x": round(x * 256), "y": round(y * 256)})
    gui = [m for m in player.pump(2.0) if m.get("t") == "gui" and m.get("u") == unit]
    shown = gui[-1] if gui else {}
    said = shown.get("status")
    report(place[3] in ("full_output", "waiting_for_space_in_destination"), "jam: the stuck recycler stands still in the game", place[3])
    report(said == place[3], "jam: the recycler's window says the same as the game", f"{said}; its output {shown.get('inv', {}).get('output')}")
    player.c.send({"t": "close"})


def check_solar(server, player):
    """What the pointer's panel says a solar panel gives here, against the prototype's output times the planet's solar power."""
    x, y = YARD[0] - 12, YARD[1] + 27
    unit = server.lua(f"""local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime=0 for _,e in pairs(s.find_entities_filtered{{area={{{{{x - 3},{y - 3}}},{{{x + 6},{y + 3}}}}}}}) do if e.type~='character' then e.destroy() end end
        local p=s.create_entity{{name='solar-panel',position={{{x}+0.5,{y}+0.5}},force='player',raise_built=true}} rcon.print(p.unit_number)""")
    share = float(server.lua("rcon.print(game.surfaces.fulgora.get_property('solar-power'))")) / 100
    full = float(server.lua("rcon.print(prototypes.entity['solar-panel'].get_max_energy_production()*60)"))
    player.go(x, y + 6, wait=1.0)
    player.c.send({"t": "hinfo", "q": 9, "u": int(unit), "p": player.c.proto_id("solar-panel"), "x": round((x + 0.5) * 256), "y": round((y + 0.5) * 256)})
    info = (player.of(player.pump(3, until=lambda m: m.get("t") == "hinfo"), "hinfo") or [{}])[-1]
    says = (info.get("pw") or {}).get("max", 0)
    report(abs(says - full * share) < 1, "solar: the pointer's panel gives a solar panel's output here", f"{full * share / 1000:.0f} of {full / 1000:.0f} kW at noon; the bridge says {info.get('pw')} in {info}")


def check_rods(server, player):
    """What the pointer and Factoriopedia say of a lightning rod and collector: reach and efficiency."""
    for name in ("lightning-rod", "lightning-collector"):
        want = server.lua(f"""local p=prototypes.entity['{name}'] local ok,r=pcall(function() return p.get_attraction_range_elongation() end) local ok2,q=pcall(function() return p.get_attraction_range_elongation('legendary') end)
            local ok3,e=pcall(function() return p.get_energy_distribution_efficiency() end) rcon.print(tostring(r)..' '..tostring(q)..' '..tostring(e))""")
        place = server.lua(f"local e=game.surfaces.fulgora.find_entities_filtered{{name='{name}',force='player',position={{{YARD[0] - 38},{YARD[1] + 14}}},radius=14}}[1] rcon.print(e.unit_number..' '..e.position.x..' '..e.position.y)").split()
        x, y = float(place[1]), float(place[2])
        player.go(x + 2, y + 2, wait=0.8)
        player.c.send({"t": "hinfo", "q": 11, "u": int(place[0]), "p": player.c.proto_id(name), "x": round(x * 256), "y": round(y * 256)})
        info = (player.of(player.pump(3, until=lambda m: m.get("t") == "hinfo"), "hinfo") or [{}])[-1]
        player.c.send({"t": "pedia", "kind": "entity", "name": name})
        page = (player.of(player.pump(3, until=lambda m: m.get("t") == "pedia"), "pedia") or [{}])[-1].get("d", {})
        props = (player.c.eprops or {}).get(player.c.proto_id(name))
        report(bool(info.get("la")) and "lrange" in page, f"rods: {name}'s reach and efficiency are told",
               f"the game: reach {want.split()[0]}, legendary {want.split()[1]}, efficiency {want.split()[2]}; pointer {info.get('la')}, page {page.get('lrange')} {page.get('leff')}, drawn area {str(props)[:120]}")


def check_elsewhere(server, player):
    """Fulgora's buildings on another planet: Factorio takes no rod where there is no lightning; the client has to know."""
    server.lua("game.surfaces.nauvis.request_to_generate_chunks({0,0},2) game.surfaces.nauvis.force_generate_chunk_requests()")
    server.lua("local c=storage.f3d.puppet local s=game.surfaces.nauvis c.teleport(s.find_non_colliding_position('character',{0,0},64,0.5) or {0,0},s)", mod=True)
    got = player.pump(12, until=lambda m: m.get("t") == "planet" and m.get("name") == "nauvis")
    msg = (player.of(got, "planet") or [{}])[-1]
    ids = {i: n for i, (n, _) in player.c.protos.items()}
    ours = {str(ids.get(r[0] if isinstance(r, list) else r, r)) for r in msg.get("nb", [])}
    for name in ("lightning-rod", "lightning-collector", "recycler", "electromagnetic-plant"):
        may = server.lua(f"local s=game.surfaces.nauvis local p=s.find_non_colliding_position('{name}',{{0,0}},64,0.5) rcon.print(tostring(p~=nil and s.can_place_entity{{name='{name}',position=p,force='player',build_check_type=defines.build_check_type.manual}}))")
        report((may == "true") == (name not in ours), f"elsewhere: {name} on Nauvis", f"Factorio lets it stand: {may}; the bridge lists it as forbidden: {name in ours}")
    player.go(*YARD, wait=3.0)


def check_floors(server, player):
    """Floors on the oil: foundation goes on it, concrete and landfill don't; and an elevated track over the deep, with and without the research."""
    ox, oy = YARD
    player.go(ox, oy + 56, wait=1.5)
    server.lua("local c=storage.f3d.puppet for _,n in pairs{'foundation','concrete','landfill','rail','rail-ramp','rail-support'} do pcall(function() c.insert{name=n,count=50} end) end", mod=True)
    row = {"oil-ocean-shallow": -14, "oil-ocean-deep": -6}
    for tile, x in row.items():
        for k, (item, want) in enumerate((("concrete", tile), ("landfill", None), ("foundation", "foundation"))):
            px, py = ox + x + k * 2 + 0.5, oy + 50.5
            may = server.lua(f"local i=prototypes.item['{item}'].place_as_tile_result local ok=false for _,n in pairs(i.tile_condition or {{}}) do if (type(n)=='string' and n or n.name)=='{tile}' then ok=true end end rcon.print(tostring(i.tile_condition and ok))")
            player.c.send({"t": "tile", "item": item, "x": round(px * 256), "y": round(py * 256), "n": 1})
            player.pump(0.8)
            now = server.lua(f"rcon.print(game.surfaces.fulgora.get_tile({math.floor(px)},{math.floor(py)}).name)")
            laid = now != tile
            right = laid == (item == "foundation") if item != "landfill" else laid == (may == "true")
            report(right, f"floors: {item} on {tile}", f"now {now}; its list of tiles holds {tile}: {may}; {player.said[-1:]}")
    for known in (True, False):
        server.lua("game.forces.player.technologies['rail-support-foundations'].researched=%s" % str(known).lower())
        spot = f"{{name='rail-support',position={{{ox}+1,{oy}+48}},direction=4,force='player',build_check_type=defines.build_check_type.manual}}"
        may = server.lua(f"rcon.print(tostring(game.surfaces.fulgora.can_place_entity{spot}))")
        player.said.clear()
        player.c.send({"t": "rails", "item": "rail", "l": [["rail-support", (ox + 1) * 256, (oy + 48) * 256, 4]]})
        player.pump(1.2)
        there = server.lua(f"local e=game.surfaces.fulgora.find_entities_filtered{{name='rail-support',position={{{ox}+1,{oy}+48}},radius=1}}[1] rcon.print(tostring(e~=nil)) if e then e.destroy() end")
        report(there == may, f"floors: a rail support on the deep oil {'with' if known else 'without'} its research", f"Factorio allows {may}, built {there}; {player.said[-1:]}")
    server.lua("game.forces.player.technologies['rail-support-foundations'].researched=true")


def check_ruins(server, player):
    """Mining the ruins: each kind's loot in the character's bag, against what the prototype gives."""
    server.lua("game.forces.player.manual_mining_speed_modifier=100")
    ox, oy = YARD
    for name, at in (("fulgoran-ruin-vault", -8), ("fulgoran-ruin-colossal", -21), ("fulgoran-ruin-attractor", 4), ("fulgurite", 10), ("big-fulgora-rock", 18), ("fulgora-sunk-ruin-big", 28)):
        info = server.lua(f"local e=game.surfaces.fulgora.find_entities_filtered{{name='{name}',position={{{ox + at},{oy - 52}}},radius=3}}[1] if e then local o={{}} for _,p in pairs(e.prototype.mineable_properties.products or {{}}) do o[#o+1]=p.name end "
                          "rcon.print(e.position.x..' '..e.position.y..' '..tostring(e.unit_number)..' '..tostring(e.prototype.mineable_properties.minable)..' '..(e.selection_box.right_bottom.y+0.8)..' '..table.concat(o,',')) end").split()
        if len(info) < 5:
            report(False, f"ruins: {name} stands in the row", str(info))
            continue
        x, y = float(info[0]), float(info[1])
        player.go(x, float(info[4]), wait=0.8)
        before = json.loads(server.lua("rcon.print(helpers.table_to_json(storage.f3d.puppet.get_main_inventory().get_contents()))", mod=True) or "[]")
        reach = server.lua(f"local c=storage.f3d.puppet local e=game.surfaces.fulgora.find_entities_filtered{{name='{name}',position={{{x},{y}}},radius=1}}[1] rcon.print(c.position.x..' '..c.position.y..' reach '..c.reach_distance..' the game says '..tostring(c.can_reach_entity(e)))", mod=True)
        player.said.clear()
        end = time.time() + 5
        gone = False
        while time.time() < end and not gone:
            player.c.send({"t": "mine", "u": int(info[2]) if info[2].isdigit() else 0, "p": player.c.proto_id(name), "x": round(x * 256), "y": round(y * 256)})
            player.pump(0.15)
            gone = server.lua(f"rcon.print(game.surfaces.fulgora.count_entities_filtered{{name='{name}',position={{{x},{y}}},radius=2}})") == "0"
        player.c.send({"t": "mine_stop"})
        after = json.loads(server.lua("rcon.print(helpers.table_to_json(storage.f3d.puppet.get_main_inventory().get_contents()))", mod=True) or "[]")
        had = {r["name"]: r["count"] for r in before} if isinstance(before, list) else {}
        got = {r["name"]: r["count"] - had.get(r["name"], 0) for r in after if r["count"] != had.get(r["name"], 0)} if isinstance(after, list) else {}
        report(gone and (got or len(info) < 6), f"ruins: {name} is mined and gives its loot", f"got {got}, may give {info[5:]}, says {player.said[-1:]}, character at {reach}, ruin at {x} {y}")
    server.lua("game.forces.player.manual_mining_speed_modifier=0")


def check_land(server, player):
    """From a platform over Fulgora down in a cargo pod, onto the force's landing pad."""
    told = server.rcon("/f3d-platform new", timeout=30)
    index = int(told.split("platform ")[1].split(" ")[0])
    server.lua(f"game.forces.player.platforms[{index}].space_location='fulgora'")
    player.pump(3)
    player.said.clear()
    log("     aboard:", server.rcon(f"/f3d-platform board {index}", timeout=20).strip(), "| the platform:",
        server.lua(f"local p=game.forces.player.platforms[{index}] rcon.print(tostring(p.space_location and p.space_location.name)..' hub '..tostring(p.hub~=nil))"))
    player.pump(6, until=lambda m: m.get("t") == "surface")
    player.pump(2)
    player.c.send({"t": "land"})
    got = player.pump(30, until=lambda m: m.get("t") == "surface" and m.get("planet") == "fulgora")
    down = [m for m in player.of(got, "surface") if m.get("planet") == "fulgora"]
    end = time.time() + 40  # the pod hangs high over the pad when the planet comes; it takes ten seconds down
    while time.time() < end and server.lua("local c=storage.f3d.puppet local ok,p=pcall(function() return c.cargo_pod end) rcon.print(tostring(ok and p~=nil))", mod=True) == "true":
        player.pump(1)
    where = server.lua("local c=storage.f3d.puppet rcon.print(c.surface.name..' '..math.floor(c.position.x)..' '..math.floor(c.position.y))", mod=True)
    x, y = (float(v) for v in where.split()[1:3])
    report(bool(down) and where.startswith("fulgora") and math.hypot(x - YARD[0] + 30, y - YARD[1] - 62) < 10, "land: a cargo pod brings the character down to Fulgora's landing pad", f"{where}, pad at {YARD[0] - 30}, {YARD[1] + 62}; {player.said}")
    server.lua(f"game.forces.player.platforms[{index}].destroy()")


def check_time(server, player):
    """The game's speed over the yard by day and in a storm, in turns, so that the PC's other work falls on both alike: with the bridge's client there, then without."""
    def ups(seconds, client):
        a = int(server.lua("rcon.print(game.tick)")), time.time()
        if client:
            player.pump(seconds)
        else:
            time.sleep(seconds)
        b = int(server.lua("rcon.print(game.tick)")), time.time()
        return round((b[0] - a[0]) / (b[1] - a[1]), 1)

    player.go(YARD[0] + 10, YARD[1] - 5, wait=2)
    seen = {}
    for client in (True, False):
        if not client:
            time.sleep(12)  # the bridge lets go of a client that says nothing
        for _ in range(2):
            for name, d in (("day", 0.0), ("storm", 0.5)):
                server.lua(f"local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime={d}")
                player.pump(1.5) if client else time.sleep(1.5)
                seen.setdefault((name, client), []).append(ups(4.0, client))
    log("     updates a second:", "; ".join(f"{n} {'with' if c else 'without'} a client {v}" for (n, c), v in seen.items()))
    log("     " + " | ".join(line.strip() for line in server.rcon("/f3d-perf").splitlines())[:1500])
    report(min(seen[("storm", True)]) > 59.5, "time: 60 updates a second over the base in a storm (no window, a shared PC)", str(seen[("storm", True)]))
    server.lua("game.surfaces.fulgora.daytime=0")


CHECKS = {"surface": check_surface, "chances": check_chances, "oil": check_oil, "storm": check_storm, "day": check_day, "jam": check_jam, "solar": check_solar, "rods": check_rods,
          "elsewhere": check_elsewhere, "floors": check_floors, "ruins": check_ruins, "land": check_land, "time": check_time}


def run_checks(a, work):
    names = [n for n in (a.only.split(",") if a.only else CHECKS) if n]
    with Server(work, a.out / "fulgora-base.zip") as server:
        server.ready()
        player = Player(server)
        for name in names:
            log(f"-- {name}")
            try:
                CHECKS[name](server, player)
            except Exception as error:  # one check's trouble is not the next one's
                report(False, f"{name}: the check itself", repr(error)[:600])
        errors = [line for line in server.rcon("/f3d-status").splitlines() if "ERROR" in line]
        report(not errors, "no step of the bridge failed", " | ".join(errors)[:600])
        report(not player.c.invalid, "every message is as the protocol says", str(player.c.invalid[:3])[:600])
    log(f"{sum(OK)} of {len(OK)} passed")
    return 0 if all(OK) else 1


# --- the real client without a window -------------------------------------------------------------

# Written to the work folder and run with `-s`; it says what it wants ("cue ...") and the runner answers by RCON.
CLIENT_GD = r"""
extends SceneTree
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
var _main: Node = null
var _strikes := 0
var _caught := 0
var _drawn := 0
var _flashes := 0

func _initialize() -> void:
	_run.call_deferred()

func say(what: String) -> void:
	print("planet_fulgora: ", what)

func _until(done: Callable, seconds: float) -> bool:
	var limit := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call():
		await process_frame
		if Time.get_ticks_msec() > limit:
			return false
	return true

func _go(name: String, wait := 4.0) -> void:
	say("cue go " + name)
	await create_timer(wait).timeout

func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	if not await _until(func() -> bool: return bridge.world_ready, 120.0):
		say("FAIL no world")
		quit(1)
		return
	await _go("yard")
	await _until(func() -> bool: return str(_main.hud.ui.model.planet.get("name", "")) == "fulgora", 30.0)
	await _go("yard", 8.0)
	var world = _main.world
	_who("yard", world)
	_ground(world)
	_areas(world)
	await _go("chain", 6.0)
	_who("chain", world)
	await _go("ruins", 6.0)
	_who("ruins", world)
	await _go("shore", 6.0)
	_pump(world)
	await _go("rails", 6.0)
	_who("rails", world)
	_rails(world)
	await _storm()
	_sky()
	_sounds()
	say("done")
	quit(0)

func _who(where: String, world) -> void:
	var by := {}
	for cv in world.chunks.values():
		for r in cv.entities.values():
			var proto = world.protos.entity(r.proto_id)
			if proto == null:
				continue
			var key: String = proto.name
			if proto.type == "entity-ghost" or by.has(key):
				if by.has(key):
					by[key][1] += 1
				continue
			var res: Array = ModelLibrary.resolve_entity(proto.name, proto.type, r.extra, r.dir)
			var how := "not ready"
			if ModelLibrary.hidden(proto.name):
				how = "hidden"
			elif bool(res[0]):
				if res[1] != null:
					how = "model"
				else:
					how = "picture card" if SpriteStandins.card(proto.name, r.dir, proto.size(), proto.type) != null else ("picture coming" if SpriteStandins.coming(proto.name, r.dir) else "box")
			by[key] = [how, 1, proto.type]
	var lines := {}
	for k: String in by:
		var how: String = by[k][0]
		if not lines.has(how):
			lines[how] = []
		lines[how].append("%s x%d" % [k, by[k][1]])
	for how: String in lines:
		lines[how].sort()
		say("drawn %s as %s: %s" % [where, how, ", ".join(lines[how])])

func _ground(world) -> void:
	var out: Array[String] = []
	for id in world.protos.tile_names.size():
		var name: String = world.protos.tile_names[id]
		if name.begins_with("oil-ocean"):
			out.append("%s liquid=%s" % [name, world.protos.is_water(id)])
	say("oil tiles for the client: " + ", ".join(out))

func _areas(world) -> void:
	var input = _main.input
	for name in ["lightning-rod", "lightning-collector", "fulgoran-ruin-attractor", "roboport", "substation"]:
		var proto = _proto(world, name)
		if proto == null:
			say("area %s: no prototype" % name)
			continue
		var marks: Array = input.hover_marks(proto, Vector2(0.5, 0.5), 0)
		var kinds: Array[String] = []
		for m: Dictionary in marks:
			kinds.append(str(m["k"]))
		say("area marks over %s: %s" % [name, ", ".join(kinds)])

func _proto(world, name: String):
	for id in 6000:
		var p = world.protos.entity(id)
		if p != null and p.name == name:
			return p
	return null

func _pump(world) -> void:
	var input = _main.input
	var spec := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--fulgora-pump="):
			spec = arg.get_slice("=", 1)
	if spec == "":
		return
	var at := Vector2(float(spec.get_slice(",", 0)), float(spec.get_slice(",", 1)))
	var dir := int(spec.get_slice(",", 2))
	var pump = _proto(world, "offshore-pump")
	var res: Array = input.tile_rule_check(pump, at, dir)
	var bad := 0
	for m: Dictionary in res[1]:
		if (m["edge"] as Color).r > (m["edge"] as Color).g:
			bad += 1
	say("offshore pump where Factorio allows it (%s): client says %s, %d of its %d tiles red" % [spec, "fine" if res[0] else "refused", bad, (res[1] as Array).size()])
	var chest = _proto(world, "iron-chest")
	for t in ["oil-ocean-shallow", "oil-ocean-deep"]:
		var spot := _tile_near(world, t)
		if spot != Vector2.INF:
			say("a chest on %s at %s: client says %s" % [t, spot, "blocked" if input._blocked(chest, spot, Vector2i.ONE) else "free"])

func _tile_near(world, name: String) -> Vector2:
	var c: Vector3 = _main.avatar.position
	for r in range(1, 60):
		for a in 32:
			var p := Vector2(c.x, c.z) + Vector2.from_angle(a * TAU / 32.0) * r
			var id: int = world.tile_at(floori(p.x), floori(p.y))
			if id >= 0 and id < world.protos.tile_names.size() and world.protos.tile_names[id] == name:
				return p.floor() + Vector2(0.5, 0.5)
	return Vector2.INF

func _rails(world) -> void:
	# The planner's path from the ramp's top over the oil: where it would put its supports.
	var planner = _main.input.rail_planner
	var from := Vector2i.ZERO
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--fulgora-rail="):
			from = Vector2i(int(arg.get_slice("=", 1).get_slice(",", 0)), int(arg.get_slice(",", 1)))
	var path: Array = planner.find_path(from, 4, 1, Vector2(from.x + 48, from.y))
	var supports: Array = planner.supports_for(path, "rail-support", true)
	var out: Array[String] = []
	for s: Dictionary in supports:
		var at := Vector2(s["pos"])
		var id: int = world.tile_at(floori(at.x), floori(at.y))
		out.append("%d,%d on %s" % [int(at.x), int(at.y), world.protos.tile_names[id] if id >= 0 else "?"])
	say("supports the rail planner puts over the oil: %d pieces, %s" % [path.size(), "; ".join(out)])

func _storm() -> void:
	_main.hud.ui.model.lightning_struck.connect(func(_at: Vector2, caught: bool) -> void:
		_strikes += 1
		_caught += 1 if caught else 0)
	await _go("storm", 4.0)
	_strikes = 0
	_caught = 0
	var sky = _main._planet_sky
	var was := 0.0
	var most := 0
	var t0 := Time.get_ticks_msec()
	var real_flash := 0
	var last_strikes := 0
	while Time.get_ticks_msec() - t0 < 25000:
		await process_frame
		most = maxi(most, _main.fx.lightning.bolts.size())
		if sky._flash > was + 0.05:
			_flashes += 1
			if _strikes > last_strikes:
				real_flash += 1
		last_strikes = _strikes
		was = sky._flash
	say("storm: %d strikes in 25 s, %d caught, at most %d bolts at once, %d sky flashes of which %d with a strike" % [_strikes, _caught, most, _flashes, real_flash])
	await _go("quiet", 3.0)
	_strikes = 0
	_flashes = 0
	was = sky._flash
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 20000:
		await process_frame
		if sky._flash > was + 0.05:
			_flashes += 1
		was = sky._flash
	say("night with no strike near: %d strikes, %d sky flashes in 20 s" % [_strikes, _flashes])

func _sky() -> void:
	var out: Array[String] = []
	for d in [0.0, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5]:
		out.append("%.2f %.2f" % [d, PlanetSky.darkness_at(d)])
	say("sky: planet %s, darkness by daytime %s" % [_main._planet_sky.planet, ", ".join(out)])

func _sounds() -> void:
	var fx = _main.fx
	for name in ["space-age/sound/explosions/lightning-effect", "space-age/sound/world/semi-persistent/distant-thunder"]:
		say("sound %s: %s" % [name, SoundBank.pick(name) != null])
	var out: Array[String] = []
	for t in ["oil-ocean-shallow", "oil-ocean-deep", "fulgoran-dust", "fulgoran-machinery"]:
		var at := _tile_near(_main.world, t)
		if at != Vector2.INF:
			var g: Array = fx._ground_under(at)
			out.append("%s -> %s%s" % [t, g[0], " (its own)" if g[2] != null else ""])
	say("steps: " + "; ".join(out))
"""


def cue(server, words, pump, rail):
    """What the client asked for."""
    ox, oy = YARD
    where = {"yard": (ox - 28, oy - 17), "chain": (ox + 26, oy - 14), "ruins": (ox - 10, oy - 47), "shore": (pump[0] + 2, pump[1] + 2),
             "rails": (ox - 20, oy + 38), "storm": (ox - 38, oy + 17), "quiet": (ox - 38, oy + 17)}
    if words[0] == "go":
        x, y = where[words[1]]
        server.lua(f"local c=storage.f3d.puppet local s=game.surfaces.fulgora local p=s.find_non_colliding_position('character',{{{x},{y}}},12,0.5) or {{x={x},y={y}}} c.teleport(p,s)", mod=True)
        server.lua("local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime=%s" % ("0.5" if words[1] in ("storm", "quiet") else "0"))
        if words[1] == "quiet":  # night, and every bolt taken away before anyone sees it
            server.lua("script.on_nth_tick(1,function() for _,b in pairs(game.surfaces.fulgora.find_entities_filtered{type='lightning'}) do b.destroy() end end)")


def pump_spot(server):
    """A place on the map's own shore where Factorio lets an offshore pump stand: x, y, direction."""
    return [float(v) for v in server.lua("""local s=game.surfaces.fulgora local best for _,t in pairs(s.find_tiles_filtered{name={'fulgoran-rock','fulgoran-dust','fulgoran-sand','fulgoran-dunes'},area={{-190,-190},{190,190}}}) do local x,y=t.position.x+0.5,t.position.y+0.5
        for _,d in pairs{0,4,8,12} do if not best and s.can_place_entity{name='offshore-pump',position={x,y},direction=d,force='player',build_check_type=defines.build_check_type.manual} then best={x,y,d} end end if best then break end end
        rcon.print(best[1]..' '..best[2]..' '..best[3])""", timeout=90).split()]


def run_client(a, work):
    """The real client, headless, on the base: one line per thing it knows or draws."""
    import check
    godot = check.godot_path()
    script = work / "planet_fulgora_client.gd"
    script.write_text(CLIENT_GD.strip() + "\n", encoding="utf-8", newline="\n")
    profile = test_profile.for_tool("bare", REPO)
    lines, bad = [], 0
    with Server(work, a.out / "fulgora-base.zip") as server:
        server.ready()
        x, y, d = pump_spot(server)
        rail = (YARD[0] - 24, YARD[1] + 42)
        cmd = [godot, "--headless", "--audio-driver", "Dummy", "--path", str(REPO / "client"), "--log-file", str(a.out / "client.godot.log"), "-s", str(script), "--",
               f"--factorio-port={UDP}", f"--port={CLIENT}", "--no-menu", f"--settings-file={work / 'settings.cfg'}", *profile["args"],
               f"--fulgora-pump={x},{y},{int(d)}", f"--fulgora-rail={rail[0]},{rail[1]}"]
        (work / "appdata").mkdir()
        client = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                  env=dict(os.environ, APPDATA=str(work / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        try:
            for line in client.stdout:
                line = line.rstrip()
                if "SCRIPT ERROR" in line or "Parse Error" in line:
                    bad += 1
                if "planet_fulgora: cue " in line:
                    cue(server, line.split("cue ", 1)[1].split(), (x, y), rail)
                elif "planet_fulgora: " in line or "SCRIPT ERROR" in line or "[profile]" in line or "Parse Error" in line or line.startswith("          at:"):
                    log(line[:1500])
                    lines.append(line)
            code = client.wait(timeout=20)
        finally:
            if client.poll() is None:
                client.kill()
    (a.out / "client-says.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    log(f"client ended with {code}, {bad} script errors")
    return 1 if bad or code else 0


# --- pictures side by side (windows) --------------------------------------------------------------

PICTURES_GD = r"""
extends SceneTree
const PITCH := 48.0
var _main: Node = null
var _out := ""
var _shots: Array = []
var _saving: Array[int] = []
var _steps: Array = []

func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--fulgora-steps="):
			_steps = JSON.parse_string(FileAccess.get_file_as_string(arg.get_slice("=", 1)))
		elif arg.begins_with("--fulgora-out="):
			_out = arg.get_slice("=", 1)
		elif arg.begins_with("--fulgora-shots="):
			_shots = JSON.parse_string(FileAccess.get_file_as_string(arg.get_slice("=", 1)))
	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
	_run.call_deferred()

func say(what: String) -> void:
	print("planet_fulgora: ", what)

func _until(done: Callable, seconds: float) -> bool:
	var limit := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call():
		await process_frame
		if Time.get_ticks_msec() > limit:
			return false
	return true

func _save(name: String) -> void:
	if DisplayServer.get_name() == "headless":
		say("would save " + name)
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	_saving.append(WorkerThreadPool.add_task(func() -> void: image.save_png(_out.path_join(name + ".png"))))

func _hud(on: bool) -> void:
	for layer in _main.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).visible = on
	_main.avatar.visible = on

func _view(yaw: float, pitch: float, dist: float, ortho: bool) -> void:
	var rig = _main.rig
	rig.max_distance = 400.0
	rig._saved_view = {}
	rig._snap(yaw, pitch, dist, ortho)
	rig._centre_now()

func _run() -> void:
	_main = (load("res://scenes/main.tscn") as PackedScene).instantiate()
	root.add_child(_main)
	var bridge := root.get_node("Bridge")
	if not await _until(func() -> bool: return bridge.world_ready, 120.0):
		say("FAIL no world")
		quit(1)
		return
	say("cue warm")
	await _until(func() -> bool: return str(_main.hud.ui.model.planet.get("name", "")) == "fulgora", 30.0)
	await create_timer(8.0).timeout
	_hud(false)
	for i in _shots.size():
		var s: Dictionary = _shots[i]
		say("cue shot %d" % i)
		var tall: float = root.get_visible_rect().size.y
		var flat: float = tall / 32.0 * sin(deg_to_rad(PITCH)) / _main.rig.ORTHO_SCALE / float(s.get("zoom", 1.0))
		_view(0.0, PITCH, flat, true)
		await create_timer(6.0 if i == 0 else 3.5).timeout
		if s.has("bolt") or s.has("fight"):
			say("cue bolt %d" % i)
			for k in 8:
				await create_timer(0.09).timeout
				await _save("%s-f6-%d" % [s["name"], k])
			_view(20.0, 30.0, 34.0, false)
			await create_timer(1.0).timeout
			say("cue bolt %d" % i)
			for k in 8:
				await create_timer(0.09).timeout
				await _save("%s-3d-%d" % [s["name"], k])
			continue
		await _save("%s-f6" % s["name"])
		if float(s.get("day", 0.0)) in [0.0, 0.5]:
			_view(25.0, 32.0, 30.0 / float(s.get("zoom", 1.0)), false)
			await create_timer(0.8).timeout
			await _save("%s-3d" % s["name"])
	if not _steps.is_empty():
		await _play()
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	say("done")
	quit(0)

## What a player sees with the windows and the hand: a held rod, a held pump at the shore, a recycler's window, the map.
func _play() -> void:
	_hud(true)
	var input = _main.input
	for i in _steps.size():
		var step: Dictionary = _steps[i]
		say("cue hand %d" % i)
		_view(0.0, 55.0, 26.0, false)
		await create_timer(3.0).timeout
		# The camera's own pointer (VR's), straight down on the spot: the PC's mouse isn't touched.
		_main.rig.vr_pointer = [Vector3(float(step["tx"]), 60.0, float(step["ty"])), Vector3.DOWN]
		input.build_dir = int(step["dir"])
		input.hold(str(step["item"]))
		await create_timer(1.6).timeout
		say("hand %s: pointer on %s, says '%s', preview shown %s at %s" % [step["name"], input.ground.snapped(Vector2(0.1, 0.1)),
			input._build_refusal, input._ghost_model.visible, input._ghost_model.position.snapped(Vector3(0.1, 0.1, 0.1))])
		await _save("play-" + str(step["name"]))
	_main.rig.vr_pointer = []
	input.hold("")
	say("cue play recycler")
	await create_timer(3.0).timeout
	var best = null
	for cv in _main.world.chunks.values():
		for r in cv.entities.values():
			var proto = _main.world.protos.entity(r.proto_id)
			var at := Vector2(_main.avatar.position.x, _main.avatar.position.z)
			if proto != null and proto.name == "recycler" and (best == null or r.pos.distance_to(at) < best.pos.distance_to(at)):
				best = r
	if best != null:
		input._open(best)
	await create_timer(1.5).timeout
	await _save("play-recycler-window")
	_main.hud.ui.close_all()
	_main.hud.ui.open_map(true)
	await create_timer(4.0).timeout
	await _save("play-map")
	_main.hud.ui.open_map(false)
	await create_timer(1.0).timeout
	say("cue play storm")
	for d in [12.0, 60.0]:
		_view(200.0, 14.0 if d < 20.0 else 28.0, d, false)
		await create_timer(2.0).timeout
		for k in 10:
			await create_timer(0.35).timeout
			await _save("play-storm-%d-%d" % [int(d), k])
"""


def make_config(work):
    data = pathlib.Path(factorio_install.exe()).parent.parent.parent / "data"
    (work / "write").mkdir(parents=True, exist_ok=True)
    config = work / "config.ini"
    # Its own folder, a window, no sound.
    config.write_text(f"[path]\nread-data={data}\nwrite-data={work / 'write'}\n[graphics]\nfull-screen=false\nminimize-on-focus-loss=false\n"
                      "[other]\ncheck-updates=false\nenable-blueprint-storage-cloud-sync=false\n[interface]\nshow-tips-and-tricks-notifications=false\n[sound]\nmaster-volume=0\nmusic-volume=0\n", encoding="ascii")
    return config


def pace(a, work, names):
    """The game's speed by day and in a storm, in turns, while nothing else runs under the lock."""
    folder = work / "pace"
    folder.mkdir()
    with Server(folder, a.out / "fulgora-base.zip") as server:
        server.ready()
        player = Player(server)
        try:
            check_time(server, player)
            check_land(server, player)
        finally:
            player.c.sock.close()
    return True


def factorio_dry(a, work, names):
    """Factorio's half without a window: the scene mod goes through its pictures on a headless server, which saves none."""
    server = ScratchServer(udp_port=UDP, game_port=GAME, rcon_port=RCON, save_path=work / "dry.zip", extra_mods=[scene_mod(work / "dry-mod", "photo", names)])
    shutil.copyfile(a.out / "fulgora-base.zip", work / "dry.zip")
    try:
        server.start(wait_timeout=240)
        done = server.data_dir / "script-output" / "zenith-fulgora" / "done.txt"
        limit = time.time() + 40 + 4 * len(shots(names))
        while time.time() < limit and not done.exists():
            time.sleep(1)
        log("Factorio's half went through its", len(shots(names)), "pictures:", done.exists())
        return done.exists()
    finally:
        server.cleanup()


def factorio_pictures(a, work, names):
    """Factorio's own pictures of the base, taken by the scene mod in a muted window of its own."""
    import owner_game
    exe = pathlib.Path(factorio_install.exe())
    home = work / "factorio"
    config = make_config(home)
    scene_mod(home / "mods", "photo", names)
    (home / "mods" / "mod-list.json").write_text(json.dumps({"mods": [{"name": n, "enabled": True} for n in
                                                 ("base", "elevated-rails", "quality", "space-age", SCENE)]}), encoding="ascii")
    save = home / "photo.zip"
    shutil.copyfile(a.out / "fulgora-base.zip", save)
    start = subprocess.STARTUPINFO()
    start.dwFlags, start.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 4  # shown, without taking the focus
    out = home / "write" / "script-output" / "zenith-fulgora"
    game = None
    try:
        game = owner_game.open_window([str(exe), "--config", str(config), "--mod-directory", str(home / "mods"), "--load-game", str(save), "--disable-audio",
                                       "--window-size", "1280x720"], startupinfo=start, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                      env=dict(os.environ, SteamAppId="427520", SteamGameId="427520"))  # Steam's Factorio keeps its own --config with these
        GUARD.pids.append(game.pid)
        limit = time.time() + 300
        while time.time() < limit and game.poll() is None and not (out / "done.txt").exists():
            time.sleep(1)
        time.sleep(4)  # the last pictures are still being written
    finally:
        if game is not None and game.poll() is None:
            game.kill()
            game.wait(timeout=30)
    (a.out / "factorio").mkdir(exist_ok=True)
    got = sorted(out.glob("*.png")) if out.exists() else []
    for shot in got:
        shutil.copyfile(shot, a.out / "factorio" / shot.name)
    log(f"Factorio's pictures: {len(got)}")
    return bool(got)


def zenith_pictures(a, work, names):
    """Zenith's of the same places: Factorio's view and an angled one."""
    import check
    import frame_cap
    import owner_game
    godot = check.godot_path()
    todo = [s for s in shots(names) if s.get("only") != "factorio"]
    (work / "shots.json").write_text(json.dumps(todo), encoding="utf-8")
    script = work / "planet_fulgora_pictures.gd"
    script.write_text(PICTURES_GD.strip() + "\n", encoding="utf-8", newline="\n")
    (work / "settings.cfg").write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="%dx%d"\n' % SIZE, encoding="utf-8", newline="\n")
    profile = test_profile.for_tool("bare", REPO)
    out = a.out / "zenith"
    out.mkdir(exist_ok=True)
    cap = frame_cap.choose("look", a.fps_cap)
    ox, oy = YARD
    bad = 0
    with Server(work, a.out / "fulgora-base.zip") as server:
        server.ready()
        steps = [] if names else play_steps(pump_spot(server))  # only with the whole round
        (work / "steps.json").write_text(json.dumps(steps), encoding="utf-8")
        play = {"recycler": (ox + 18, oy - 19), "storm": (ox - 38, oy + 18)}

        def there(x, y, day):
            # A strike beside it would kill the character, and the view with it.
            server.lua(f"local c=storage.f3d.puppet c.destructible=false c.teleport({{{x},{y}}},game.surfaces.fulgora)", mod=True)
            server.lua(f"local s=game.surfaces.fulgora s.freeze_daytime=true s.daytime={day}")

        cmd = [godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(a.out / "pictures.godot.log"), *([] if a.dry else ["--position", "20000,20000"]),
               "--resolution", "%dx%d" % SIZE, "-s", str(script), "--", f"--factorio-port={UDP}", f"--port={CLIENT}", "--no-menu", f"--settings-file={work / 'settings.cfg'}", *profile["args"],
               f"--fulgora-out={out}", f"--fulgora-shots={work / 'shots.json'}", f"--fulgora-steps={work / 'steps.json'}"]
        (work / "appdata").mkdir(exist_ok=True)
        if a.dry:
            cmd.insert(1, "--headless")
        client = (subprocess.Popen if a.dry else owner_game.open_window)(cap.apply(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                        env=dict(os.environ, APPDATA=str(work / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        GUARD.pids.append(client.pid)
        try:
            ticks = int(server.lua("rcon.print(game.tick)")), time.time()
            for line in client.stdout:
                line = line.rstrip()
                bad += "SCRIPT ERROR" in line
                if "SCRIPT ERROR" in line or "[profile]" in line or "planet_fulgora: " in line:
                    log(line[:300])
                words = line.split("planet_fulgora: cue ", 1)[1].split() if "planet_fulgora: cue " in line else []
                if words[:1] == ["warm"]:
                    # Lightning would take the base apart from one night place to the next.
                    server.lua("for _,e in pairs(game.surfaces.fulgora.find_entities_filtered{force='player'}) do pcall(function() e.destructible=false end) end")
                    there(ox, oy, 0)
                elif words[:1] == ["shot"]:
                    if words[1] == "0":
                        ticks = int(server.lua("rcon.print(game.tick)")), time.time()  # from here on everything is loaded
                    s = todo[int(words[1])]
                    server.lua("for _,e in pairs(game.surfaces.fulgora.find_entities_filtered{force='enemy'}) do e.destroy() end")
                    there(s["x"], s["y"], s["day"])
                elif words[:1] == ["bolt"] and "fight" in todo[int(words[1])]:
                    x, y = todo[int(words[1])]["fight"]
                    server.lua(f"local f=game.surfaces.fulgora for i=-2,2 do f.create_entity{{name='behemoth-biter',position={{{x}+math.abs(i),{y}+i*2}},force='enemy'}} end")
                elif words[:1] == ["bolt"]:
                    x, y = todo[int(words[1])]["bolt"]
                    server.lua(f"game.surfaces.fulgora.execute_lightning{{name='lightning',position={{{x},{y}}}}}")
                elif words[:1] == ["hand"]:
                    step = steps[int(words[1])]
                    there(step["x"], step["y"], 0)
                    server.lua("local c=storage.f3d.puppet for _,n in pairs{'lightning-rod','lightning-collector','offshore-pump','iron-chest'} do c.insert{name=n,count=5} end", mod=True)
                elif words[:1] == ["play"]:
                    there(*play[words[1]], 0.5 if words[1] == "storm" else 0)
            code = client.wait(timeout=30)
            ups = (int(server.lua("rcon.print(game.tick)")) - ticks[0]) / (time.time() - ticks[1])
        finally:
            if client.poll() is None:
                client.kill()
    if not a.dry:
        log(cap.result(log=a.out / "pictures.godot.log", ups=ups))
    log(f"Zenith's pictures: {len(list(out.glob('*.png')))}, {bad} script errors, ended with {code}, {ups:.1f} UPS")
    return not bad and not code


# Zenith's view (F6) has Factorio's 32 px a tile down the screen but 32 / sin(48 degrees) across.
NARROW = 0.7431


def make_sheets(a, work=None):
    """Factorio left, Zenith's Factorio view in the middle, its angled view right."""
    from PIL import Image, ImageDraw
    out = a.out / "sheets"
    out.mkdir(exist_ok=True)
    made = 0
    for s in shots([n for n in a.stations.split(",") if n]):
        name = s["name"]
        hand = a.out / "zenith" / f"play-{name}.png"
        if s.get("only") == "factorio" and hand.exists() and (a.out / "factorio" / f"{name}.png").exists():
            pair = [Image.open(q).convert("RGB").resize((1280, 720), Image.LANCZOS) for q in (a.out / "factorio" / f"{name}.png", hand)]
            sheet = Image.new("RGB", (2560, 720))
            for i, im in enumerate(pair):
                ImageDraw.Draw(im).text((8, 6), ("Factorio", "Zenith")[i] + " - " + name, fill="yellow")
                sheet.paste(im, (1280 * i, 0))
            sheet.save(out / f"{name}.jpg", quality=90)
            made += 1
            continue
        left = a.out / "factorio" / f"{name}.png"
        mids = [a.out / "zenith" / f"{name}-f6{e}.png" for e in ("", "-2")]
        rights = [a.out / "zenith" / f"{name}-3d{e}.png" for e in ("", "-2")]
        parts = []
        h = 720
        for path, narrow in ((left, False), (next((m for m in mids if m.exists()), mids[0]), True), (next((r for r in rights if r.exists()), rights[0]), None)):
            if not path.exists():
                continue
            im = Image.open(path).convert("RGB")
            w = round(im.width * h / im.height)
            im = im.resize((round(w * NARROW) if narrow else w, h), Image.LANCZOS)
            if narrow is False:  # only what Zenith's view shows too
                cut = round(w * NARROW)
                im = im.crop(((w - cut) // 2, 0, (w - cut) // 2 + cut, h))
            ImageDraw.Draw(im).text((8, 6), {False: "Factorio", True: "Zenith, Factorio's view", None: "Zenith"}[narrow] + " - " + name, fill="yellow")
            parts.append(im)
        if parts:
            sheet = Image.new("RGB", (sum(p.width for p in parts), h))
            x = 0
            for part in parts:
                sheet.paste(part, (x, 0))
                x += part.width
            sheet.save(out / f"{name}.jpg", quality=90)
            made += 1
    log("sheets:", made)
    return 0


def run_pictures(a, work):
    import owner_game
    import test_telemetry
    from belt_truth_run import WindowLock
    test_telemetry.refuse_if_locked()
    names = [n for n in a.stations.split(",") if n]
    ok = True
    if a.dry:
        if not a.skip_factorio:
            ok = factorio_dry(a, work, names)
        return 0 if (a.skip_zenith or zenith_pictures(a, work, names)) and ok else 1
    owner_game.refuse()
    window = WindowLock(MAIN / "art-src/alt/runs/window.lock", owner="planet-fulgora-look", wait=7200.0)
    try:
        GUARD.begin(window)
        for wanted, part in ((not a.skip_pace, pace), (not a.skip_factorio, factorio_pictures), (not a.skip_zenith, zenith_pictures)):
            if wanted and not GUARD.why:
                ok = part(a, work, names) and ok
        log(f"the whole run took {time.time() - GUARD.began:.0f} s" + (f"; it was stopped: {GUARD.why}" if GUARD.why else ""))
    finally:
        GUARD.over.set()
        if window.held:
            window.release()
    ok = ok and not GUARD.why
    make_sheets(a)
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["base", "check", "client", "pictures", "sheets"])
    ap.add_argument("--out", type=pathlib.Path, default=OUT)
    ap.add_argument("--only", default="")
    ap.add_argument("--stations", default="")
    ap.add_argument("--settle", type=float, default=25.0, help="seconds the base runs before it is saved")
    ap.add_argument("--skip-factorio", action="store_true", help="keep Factorio's pictures from the last run")
    ap.add_argument("--skip-pace", action="store_true", help="don't measure the game's speed by day and in a storm first")
    ap.add_argument("--dry", action="store_true", help="go through both games' pictures without a window and without saving any")
    ap.add_argument("--skip-zenith", action="store_true", help="only take Factorio's")
    import frame_cap
    frame_cap.add_argument(ap, "look")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    work = pathlib.Path(tempfile.mkdtemp(prefix="zenith-fulgora-"))
    try:
        return {"base": make_base, "check": run_checks, "client": run_client, "pictures": run_pictures, "sheets": make_sheets}[a.what](a, work)
    finally:
        safe_delete.remove_tree(work)


if __name__ == "__main__":
    sys.exit(main())
