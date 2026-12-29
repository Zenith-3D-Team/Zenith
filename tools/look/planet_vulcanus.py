#!/usr/bin/env python3
"""Vulcanus in Factorio and in Zenith, picture by picture: the ground, lava, plants, machines and demolishers of one scene.

    python tools/look/planet_vulcanus.py                 # both windows, a few minutes, then the pictures side by side
    python tools/look/planet_vulcanus.py --headless      # no window, no pictures: builds the scene, says what each side holds
    python tools/look/planet_vulcanus.py --only lava,machines      --skip-factorio      --skip-zenith

A new map each time (no save is touched). The scene is built by script on a server of its own, then saved: a Factorio window
loads that save and takes its pictures itself (game.take_screenshot, 32 px a tile, by a small mod this script writes), and
Zenith, joined to the server, takes the same places in Factorio's view (F6) and once more from close by. Each place is taken at
noon and at midnight; the demolisher's attack and its death are played on both sides and taken in steps.

Pictures go to the git-ignored art-src/planets/vulcanus/window (they show Factorio's graphics: they stay out of the repo):
factorio-<place>.png, zenith-<place>.png, close-<place>.png and far-<place>.png (Zenith only), pair-<place>.png (left Factorio,
right Zenith). <place>-later is the same place two seconds on, player-<n>-<place>.png what a player of Factorio itself sees there.

Ports 36210-36213. Both windows are muted; Factorio's is the owner's copy with folders of its own (SteamAppId in the
environment, as tools/ui_reference/capture.py does)."""
import argparse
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
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock, ensure_import  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

MAIN = test_profile.main_checkout(REPO)
SIZE = (1920, 1080)
MOD = "/sc __factorio-3d-bridge__ "
NOON, MIDNIGHT = 0.0, 0.5
COLUMNS, STEP_X, STEP_Y, LEFT, TOP = 4, 72, 44, 700, 700  # the places stand in rows, far from the start, each wider than a picture
LONG = 170  # a demolisher's place: a row of its own, this far to the east

TILES = {
    "ground-ash": ["volcanic-ash-dark", "volcanic-ash-flats", "volcanic-ash-light", "volcanic-ash-cracks", "volcanic-ash-soil",
                   "volcanic-soil-dark", "volcanic-soil-light", "volcanic-pumice-stones"],
    "ground-rock": ["volcanic-jagged-ground", "volcanic-folds-flat", "volcanic-folds", "volcanic-folds-warm", "volcanic-smooth-stone",
                    "volcanic-smooth-stone-warm", "volcanic-cracks", "volcanic-cracks-warm", "volcanic-cracks-hot"],
}
DECORATIVES = ["crater-large", "crater-small", "vulcanus-crack-decal-large", "vulcanus-crack-decal-huge-warm", "vulcanus-rock-decal-large",
               "vulcanus-sand-decal", "vulcanus-dune-decal", "pumice-relief-decal", "waves-decal", "vulcanus-lava-fire", "medium-volcanic-rock",
               "small-volcanic-rock", "tiny-volcanic-rock", "tiny-rock-cluster", "v-brown-hairy-grass", "v-green-hairy-grass",
               "v-brown-carpet-grass", "v-red-pita", "sulfur-stain", "sulfur-stain-small", "sulfuric-acid-puddle", "sulfuric-acid-puddle-small",
               "sulfur-rock-cluster", "small-sulfur-rock", "tiny-sulfur-rock", "calcite-stain", "calcite-stain-small"]

# In every piece of Lua below: S the surface, X and Y the place's middle, put(name, dx, dy, more) builds there.
PUT = """local S = game.planets['vulcanus'].surface local X, Y = %d, %d local D = defines.direction
local function put(n, dx, dy, o) o = o or {} o.name = n o.position = { X + dx, Y + dy } o.force = o.force or 'player' o.raise_built = true return S.create_entity(o) end """
START = """
if remote.interfaces.freeplay then remote.call('freeplay', 'set_skip_intro', true) remote.call('freeplay', 'set_disable_crashsite', true) end
local s = game.planets['vulcanus'].surface or game.planets['vulcanus'].create_surface()
s.request_to_generate_chunks({ 0, 0 }, 12) s.force_generate_chunk_requests()
s.request_to_generate_chunks({ %(cx)d, %(cy)d }, %(r)d) s.force_generate_chunk_requests()
for _, u in pairs(s.get_segmented_units()) do local p = u.segments[1].position if p.x > %(x0)d - 250 and p.y > %(y0)d - 250 then u.destroy() end end
s.freeze_daytime = true s.daytime = 0 game.forces.player.research_all_technologies() game.map_settings.pollution.enabled = false
rcon.print('surface')
"""
CLEAR = """
local a = { { X - 36, Y - 22 }, { X + %(east)d, Y + 22 } }
for _, e in pairs(S.find_entities_filtered({ area = a })) do if e.valid and e.type ~= 'character' then e.destroy() end end
local t = {} for x = -36, %(east)d - 1 do for y = -22, 21 do t[#t + 1] = { name = 'volcanic-ash-flats', position = { X + x, Y + y } } end end
S.set_tiles(t) S.destroy_decoratives({ area = a })
"""
POWER = "local i = put('electric-energy-interface', -33, -19) i.power_production = 1e9 i.electric_buffer_size = 1e10 for _, dx in pairs({ -29, -14, 1, 16, 29 }) do put('substation', dx, -13) put('substation', dx, 3) put('substation', dx, 13) end "


def strips(names):
    """One strip of each ground, side by side, with their edges between."""
    w = 56 // len(names)
    return "local t = {} for i, n in pairs({ %s }) do for x = 0, %d do for y = -15, 14 do t[#t + 1] = { name = n, position = { X - 28 + (i - 1) * %d + x, Y + y } } end end end S.set_tiles(t)" % (
        ", ".join("'%s'" % n for n in names), w - 1, w)


def demolisher(size):
    return "local u = S.create_segmented_unit({ name = '%s-demolisher', position = { X - 20, Y }, direction = 12, extended = true }) u.activity_mode = defines.segmented_unit_activity_mode.asleep" % size


def corpses(size, dy):
    return "for i = 0, 7 do local e = put('%s-demolisher-corpse', -25 + i * 7, %d, { force = 'neutral' }) if e then e.graphics_variation = i + 1 end end " % (size, dy)


PLACES = [  # name, what stands there (None: a natural place, by what is searched for), times of day
    ("ground-ash", strips(TILES["ground-ash"]), (NOON, MIDNIGHT)),
    ("ground-rock", strips(TILES["ground-rock"]), (NOON, MIDNIGHT)),
    ("decoratives", "for i, n in pairs({ %s }) do local x, y = (i - 1) %% 7, math.floor((i - 1) / 7) S.create_decoratives({ check_collision = false, decoratives = { { name = n, position = { X - 24 + x * 8, Y - 12 + y * 8 }, amount = 6 } } }) end"
     % ", ".join("'%s'" % n for n in DECORATIVES), (NOON, MIDNIGHT)),
    ("lava", """local t = {} for x = -24, 23 do for y = -12, 11 do local n = 'lava' if math.abs(x) < 9 and math.abs(y) < 6 then n = 'lava-hot' end
if x > 10 and x < 17 and y > -4 and y < 3 then n = 'volcanic-smooth-stone-warm' end t[#t + 1] = { name = n, position = { X + x, Y + y } } end end S.set_tiles(t)
t = {} for x = -24, 9 do for y = 7, 8 do t[#t + 1] = { name = 'foundation', position = { X + x, Y + y } } end end S.set_tiles(t)
put('offshore-pump', -25, 0.5, { direction = 4 }) put('pipe', -26.5, 0.5) put('iron-chest', -4.5, 7.5) put('small-lamp', 0.5, 7.5)""", (NOON, MIDNIGHT)),
    ("nature", """for i, n in pairs({ 'vulcanus-chimney', 'vulcanus-chimney-faded', 'vulcanus-chimney-cold', 'vulcanus-chimney-short', 'vulcanus-chimney-truncated' }) do put(n, -30 + i * 10, -9, { force = 'neutral' }) end
for i, n in pairs({ 'huge-volcanic-rock', 'huge-volcanic-rock-hot', 'big-volcanic-rock', 'big-volcanic-rock-hot' }) do put(n, -30 + i * 7, 0, { force = 'neutral' }) end
for i = 0, 3 do put('ashland-lichen-tree', 5 + i * 5, 0, { force = 'neutral' }) put('ashland-lichen-tree-flaming', 5 + i * 5, 5, { force = 'neutral' }) end
for i = 0, 2 do put('sulfuric-acid-geyser', -24 + i * 6, 10, { force = 'neutral', amount = 300000 }) end
for i, n in pairs({ 'coal', 'calcite', 'tungsten-ore' }) do for x = 0, 5 do for y = 0, 5 do put(n, -10.5 + i * 9 + x, 8.5 + y, { force = 'neutral', amount = 100 + x * y * 200 }) end end end""", (NOON, MIDNIGHT)),
    ("cliffs", None, (NOON, MIDNIGHT)),
    ("shore", None, (NOON, MIDNIGHT)),
    ("chimneys", None, (NOON, MIDNIGHT)),
    ("machines", POWER + """
local function foundry(dx, dy, r, fed) local f = put('foundry', dx, dy) if r then f.set_recipe(r) end if fed then for _, i in pairs(f.get_recipe().ingredients) do
if i.type == 'fluid' then f.insert_fluid({ name = i.name, amount = i.amount * 40, temperature = 1500 }) else f.insert({ name = i.name, count = i.amount * 40 }) end end end return f end
foundry(-24.5, -8.5) foundry(-17.5, -8.5, 'casting-iron', false) foundry(-9.5, -8.5, 'molten-iron-from-lava', true) foundry(-2.5, -8.5, 'molten-copper-from-lava', true)
foundry(5.5, -8.5, 'casting-iron', true) foundry(12.5, -8.5, 'casting-copper-cable', true) foundry(21.5, -8.5, 'tungsten-plate', true)
for x = -26, -9 do for y = -1, 11 do put('tungsten-ore', x + 0.5, y + 0.5, { force = 'neutral', amount = 5000 }) end end
put('steel-chest', -21.5, 4.5) put('steel-chest', -11.5, 7.5) put('big-mining-drill', -21.5, 7.5, { direction = 0 }) put('big-mining-drill', -14.5, 7.5, { direction = 4 })
for i = 0, 11 do local b = put('turbo-transport-belt', -1.5 + i, 0.5, { direction = 4 }) for l = 1, 2 do b.get_transport_line(l).insert_at_back({ name = l == 1 and 'tungsten-plate' or 'metallurgic-science-pack' }) end end
put('turbo-underground-belt', 11.5, 0.5, { direction = 4, type = 'input' }) put('turbo-underground-belt', 16.5, 0.5, { direction = 4, type = 'output' }) put('turbo-splitter', 18.5, 0, { direction = 4 })
local c = put('chemical-plant', 1.5, 7.5) c.set_recipe('acid-neutralisation') c.insert_fluid({ name = 'sulfuric-acid', amount = 2000 }) c.insert({ name = 'calcite', count = 20 })
local a = put('assembling-machine-3', 7.5, 7.5) a.set_recipe('tungsten-carbide') a.insert_fluid({ name = 'sulfuric-acid', amount = 200 }) a.insert({ name = 'tungsten-ore', count = 50 }) a.insert({ name = 'carbon', count = 50 })
put('solar-panel', 14.5, 8.5) put('steam-turbine', 20.5, 8.5) put('artillery-turret', 26.5, 8.5)""", (NOON, MIDNIGHT)),
    ("fluids", """for i, n in pairs({ 'lava', 'molten-iron', 'molten-copper', 'sulfuric-acid', 'steam' }) do local dx = -29 + i * 10
local t = put('storage-tank', dx, -6) t.insert_fluid({ name = n, amount = 20000, temperature = prototypes.fluid[n].default_temperature }) local h = put('storage-tank', dx, 0) h.insert_fluid({ name = n, amount = 6000 })
for k = 0, 7 do local p = put('pipe', dx - 2.5 + k, 5.5) if k == 0 then p.insert_fluid({ name = n, amount = 100 }) end end put('pipe-to-ground', dx - 2.5, 8.5, { direction = 12 }) put('pipe-to-ground', dx + 3.5, 8.5, { direction = 4 })
local w = put('pump', dx, 11, { direction = 4 }) end""", (NOON, MIDNIGHT)),
    ("rocket", POWER + "local r = put('rocket-silo', -14.5, 0.5) r.insert({ name = 'rocket-part', count = 100 }) put('cargo-landing-pad', 8, 0) put('cargo-bay', 14, -2) put('artillery-wagon', 24, 8) put('heat-exchanger', 24.5, -4)", (NOON, MIDNIGHT)),
    ("demolisher-small", demolisher("small"), (NOON, MIDNIGHT)),
    ("demolisher-medium", demolisher("medium"), (NOON,)),
    ("demolisher-big", demolisher("big"), (NOON,)),
    ("remains", corpses("small", -9) + corpses("medium", -1) + corpses("big", 9), (NOON,)),
    ("territory", None, (NOON,)),
    ("attack", POWER + """for i = 0, 5 do put('stone-furnace', -12 + i * 3, 4) put('steel-chest', -12.5 + i * 3, 1.5) end
for i = 0, 2 do local g = put('gun-turret', -10 + i * 7, -3) g.insert({ name = 'uranium-rounds-magazine', count = 100 }) end""", (NOON,)),
]
NATURAL = {  # where: the densest spot of these round the start of the map
    "cliffs": "S.find_entities_filtered({ name = 'cliff-vulcanus', area = A })",
    "chimneys": "S.find_entities_filtered({ name = { 'vulcanus-chimney', 'vulcanus-chimney-faded', 'vulcanus-chimney-short', 'sulfuric-acid-geyser' }, area = A })",
    "shore": "(function() local o = {} for _, t in pairs(S.find_tiles_filtered({ name = 'lava', area = A })) do if (t.position.x + t.position.y) % 5 == 0 then local n = S.get_tile(t.position.x + 1, t.position.y) if n.valid and not n.name:find('lava') then o[#o + 1] = t end end end return o end)()",
    "territory": "(function() local o = {} for _, t in pairs(S.get_territories()) do local own = {} for _, c in pairs(t.get_chunks()) do own[c.x .. ' ' .. c.y] = true end for _, c in pairs(t.get_chunks()) do if not own[(c.x - 1) .. ' ' .. c.y] and math.abs(c.x) < 12 and math.abs(c.y) < 12 then o[#o + 1] = { position = { x = c.x * 32, y = c.y * 32 + 16 } } end end end return o end)()",
}
FIND = """local S = game.planets['vulcanus'].surface local A = { { -300, -300 }, { 300, 300 } } local l = %s local n, best, at = {}, 0, nil
for _, e in pairs(l) do local k = math.floor(e.position.x / 24) .. ' ' .. math.floor(e.position.y / 24) local c = n[k] or { 0, 0, 0 } n[k] = c c[1] = c[1] + 1 c[2] = c[2] + e.position.x c[3] = c[3] + e.position.y if c[1] > best then best = c[1] at = c end end
rcon.print(at and (math.floor(at[2] / at[1]) .. ' ' .. math.floor(at[3] / at[1])) or 'none')"""
# What happens at a place while pictures are taken: after so many ticks from the start of each.
PLAYS = {
    "attack": [("S.create_segmented_unit({ name = 'small-demolisher', position = { X + 26, Y - 2 }, direction = 12, extended = true }) for _, f in pairs(S.find_entities_filtered({ name = 'stone-furnace', area = { { X - 20, Y - 20 }, { X + 20, Y + 20 } } })) do f.health = 40 end", (60, 150, 240, 330, 420, 600)),
               ("for _, u in pairs(S.get_segmented_units()) do local p = u.segments[1].position if math.abs(p.x - X) < 60 and math.abs(p.y - Y) < 60 then u.die() end end", (3, 20, 60, 180, 600))],
}

PLAYS["feed"] = [("""for _, e in pairs(S.find_entities_filtered({ name = { 'foundry', 'chemical-plant', 'assembling-machine-3' }, area = { { X - 36, Y - 22 }, { X + 36, Y + 22 } } })) do
e.get_output_inventory().clear() e.clear_fluid_inside() local r = e.get_recipe() if r then for _, i in pairs(r.ingredients) do
if i.type == 'fluid' then e.insert_fluid({ name = i.name, amount = i.amount * 10, temperature = prototypes.fluid[i.name].default_temperature }) else e.insert({ name = i.name, count = i.amount * 10 }) end end end end""", (90,))]
# What a player of Factorio itself sees there (its window only): place, how far from its middle the player stands, what is done.
PLAYER = [
    ("territory", (6, 0), "", True), ("machines", (-9, -3), "p.opened = S.find_entities_filtered({ name = 'foundry', position = { X - 9.5, Y - 8.5 } })[1]", True),
    ("machines", (-18, 1), "p.opened = S.find_entities_filtered({ name = 'big-mining-drill', position = { X - 14.5, Y + 7.5 } })[1]", True),
    ("demolisher-small", (-20, 8), "for _, u in pairs(S.get_segmented_units()) do local h = u.segments[1] if h.entity and math.abs(h.position.y - Y) < 12 then u.damage(6000, p.force, 'physical') p.selected = h.entity end end", True),
    ("territory", (6, 0), "p.set_controller({ type = defines.controllers.remote, position = { X, Y }, surface = S }) p.zoom = 0.0625", True),
]
MOVING = ("lava", "shore", "nature", "chimneys")  # taken a second time two seconds later: what moves differs
FAR = ("shore", "chimneys")  # Zenith once more from high up, over the edge of its near ground

PICTURE_MOD = r"""-- Written by tools/look/planet_vulcanus.py: takes the scene's pictures in a Factorio window, one after another.
local SHOTS = helpers.json_to_table([==[%s]==])
local PLAY = { %s }
local VIEW = { %s }
script.on_event(defines.events.on_tick, function(e)
  storage.i = storage.i or 1 storage.at = storage.at or e.tick + 180
  if e.tick < storage.at then return end
  local shot, S = SHOTS[storage.i], game.planets['vulcanus'].surface
  if not shot then if not storage.done then storage.done = true helpers.write_file('vulcanus/done.txt', 'done') end return end
  if not storage.ready then
    S.freeze_daytime = true S.daytime = shot.day
    for _, c in pairs(S.find_entities_filtered({ type = 'character' })) do if not c.player then c.destroy() end end
    if shot.play then PLAY[shot.play](S, shot.x, shot.y) end
    local p = game.get_player(1)
    if shot.stand and p then
      if p.controller_type ~= defines.controllers.character and p.character then p.set_controller({ type = defines.controllers.character, character = p.character }) end
      p.opened = nil p.teleport({ shot.x + shot.stand[1], shot.y + shot.stand[2] }, S) p.zoom = 1
    end
    storage.ready = true storage.at = e.tick + shot.wait return
  end
  local p = game.get_player(1)
  if shot.stand then
    if p and not shot.done then VIEW[shot.view](p, S, shot.x, shot.y) shot.done = true storage.at = e.tick + 40 return end
    if p then game.take_screenshot({ player = p, by_player = p, resolution = { %d, %d }, show_gui = shot.gui, show_entity_info = false, anti_alias = true, path = 'vulcanus/player-' .. shot.name .. '.png', force_render = true, zoom = shot.zoom }) end
  else game.take_screenshot({ surface = S, position = { shot.x, shot.y }, resolution = { %d, %d }, zoom = 1, show_entity_info = false, show_gui = false,
    hide_clouds = true, hide_fog = false, anti_alias = true, path = 'vulcanus/factorio-' .. shot.name .. '.png' }) end
  storage.ready = nil storage.i = storage.i + 1 storage.at = e.tick + 5  -- (the picture is drawn after the tick: the light stays until then)
end)
"""

CLIENT = r"""extends SceneTree
## Written by tools/look/planet_vulcanus.py: takes Zenith's pictures at the places it is told of in <dir>/zenith.do.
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
	var limit := Time.get_ticks_msec() + 180000
	while not bridge.world_ready:
		await process_frame
		if Time.get_ticks_msec() > limit:
			print("planet_vulcanus: FAIL no world")
			quit(1)
			return
	load("res://scripts/ui/interface_state.gd").set_hidden(&"clean_shot", true, self)
	_main.hud.visible = false
	print("planet_vulcanus: here")
	await create_timer(10.0).timeout  # the models are read and the first ground is drawn
	while true:
		var lines := FileAccess.get_file_as_string(_dir.path_join("zenith.do")).split("\n", false)
		if lines.size() <= _read:
			await process_frame
			continue
		var cmd: Variant = JSON.parse_string(lines[_read])
		if not cmd is Dictionary:  # (a line still being written)
			await process_frame
			continue
		_read += 1
		if cmd["do"] == "quit":
			break
		if cmd["do"] == "there":
			await _there(Vector2(float(cmd["x"]), float(cmd["y"])))
		elif cmd["do"] == "shot":
			await _shot(str(cmd["name"]), bool(cmd["close"]), bool(cmd["far"]), Vector2(float(cmd["x"]), float(cmd["y"])))
		elif cmd["do"] == "map":
			_main.hud.visible = true
			_main.hud.ui.open_map(true)
			_main.hud.ui.map_view.following = false
			_main.hud.ui.map_view.centre = Vector2(float(cmd["x"]), float(cmd["y"]))
			_main.hud.ui.map_view.zoom = float(cmd["zoom"])
			await create_timer(3.0).timeout
			await _save("zenith-" + str(cmd["name"]))
			_main.hud.ui.open_map(false)
			_main.hud.visible = false
		elif cmd["do"] == "window":
			_main.hud.visible = true
			_main.input._open_name_on_start = str(cmd["what"])
			await create_timer(2.0).timeout
			await _save("zenith-" + str(cmd["name"]))
			_main.hud.ui.close_all()
			_main.hud.visible = false
		print("planet_vulcanus: %d done" % _read)
	for id in _saving:
		WorkerThreadPool.wait_for_task_completion(id)
	print("planet_vulcanus: bye")
	quit()


## Waits until the character and the ground round it are here.
func _there(at: Vector2) -> void:
	var limit := Time.get_ticks_msec() + 25000
	while Time.get_ticks_msec() < limit:
		var p: Vector3 = _main.avatar.position
		var near := Vector2(p.x, p.z).distance_to(at) < 6.0
		if near and _main.world.chunks.has(Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))):
			break
		await process_frame
	await create_timer(1.5).timeout


func _shot(name: String, close: bool, far: bool, at: Vector2) -> void:
	_main.avatar.visible = false
	if not _main.rig.in_factorio_view():
		_main.rig.toggle_factorio_view()
	_main.rig._centre_now()
	await create_timer(0.4).timeout
	print("planet_vulcanus: holds %s %s" % [name, JSON.stringify(_held(at))])
	await _save("zenith-" + name)
	if close:
		_main.rig.leave_factorio_view()
		_main.rig._snap(20.0, 32.0, 26.0, false)
		await create_timer(0.8).timeout
		await _save("close-" + name)
		if far:
			_main.rig._snap(20.0, 30.0, _main.rig.max_distance, false)
			await create_timer(3.0).timeout
			await _save("far-" + name)
		_main.rig.toggle_factorio_view()
	_main.avatar.visible = true


func _save(name: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	var path := _dir.path_join(name + ".png")
	_saving.append(WorkerThreadPool.add_task(func() -> void: image.save_png(path)))


## What Zenith has in the picture: buildings by name, movers by name, the time of day it draws.
func _held(at: Vector2) -> Dictionary:
	var area := Rect2(at - Vector2(30, 17), Vector2(60, 34))
	var ents := {}
	for rec: Variant in _main.world.entities_overlapping(area):
		if not area.has_point(Vector2(rec.fixed) / 256.0):
			continue
		var proto: Variant = _main.world.protos.entity(int(rec.proto_id))
		var called := str(proto.name) if proto != null else "?"
		ents[called] = int(ents.get(called, 0)) + 1
	var units: Dictionary = _main.demolishers.model.demolishers
	for unit: Variant in units:
		for part: Dictionary in units[unit]["segments"]:
			if area.has_point(part["position"] as Vector2):
				ents["demolisher parts"] = int(ents.get("demolisher parts", 0)) + 1
	return {"ents": ents, "fps": Engine.get_frames_per_second(), "planet": str(_main._planet_sky.planet) if _main._planet_sky != null else ""}
"""


class Used(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint), ("tick", ctypes.c_uint)]


def quiet_for():
    """Seconds since the PC's mouse or keyboard was last touched (Windows; elsewhere: long ago)."""
    if os.name != "nt":
        return 1e9
    last = Used(ctypes.sizeof(Used), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(last))
    return ((ctypes.windll.kernel32.GetTickCount() - last.tick) & 0xFFFFFFFF) / 1000.0


def leave_if_used(seconds, watched):
    """Ends the run, and with it its windows, when somebody is at the PC."""
    if watched and quiet_for() < seconds:
        raise SystemExit("STOPPED: somebody is using this PC")


def one_line(lua):
    return " ".join(line.strip() for line in lua.strip().splitlines())


def tag(name, day):
    return name + ("-night" if day == MIDNIGHT else "")


class Scene:
    """The server with the scene on it, and where each place is."""

    def __init__(self, a, out):
        self.a, self.out, self.at = a, out, {}
        self.server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=4242)
        self.places = [p for p in PLACES if not a.only or p[0] in a.only.split(",")]

    def lua(self, text, timeout=90):
        return self.server.rcon(MOD + one_line(text), timeout=timeout).strip()

    def build(self):
        self.server.start(wait_timeout=180)
        for _ in range(2):
            self.server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        print(self.server.all_ground(), flush=True)  # the places stand far from where the character has been
        long = [p[0] for p in PLACES if p[0].startswith("demolisher")]
        short = [p[0] for p in PLACES if p[1] is not None and p[0] not in long]
        rows = (len(short) + COLUMNS - 1) // COLUMNS
        spots = {n: (LEFT + i % COLUMNS * STEP_X, TOP + i // COLUMNS * STEP_Y) for i, n in enumerate(short)}
        spots.update({n: (LEFT, TOP + (rows + i) * STEP_Y) for i, n in enumerate(long)})
        cx, cy = LEFT + COLUMNS * STEP_X // 2, TOP + (rows + len(long)) * STEP_Y // 2
        print(self.lua(START % dict(cx=cx, cy=cy, r=9, x0=LEFT, y0=TOP)), flush=True)
        bad = 0
        for name, what, _ in PLACES:
            if name not in [p[0] for p in self.places]:
                continue
            if what is None:
                said = self.lua(FIND % NATURAL[name])
                ok = said != "none" and len(said.split()) == 2
                if ok:
                    self.at[name] = tuple(int(v) for v in said.split())
            else:
                x, y = self.at[name] = spots[name]
                said = self.lua(PUT % (x, y) + CLEAR % dict(east=LONG if name in long else 36) + what + " rcon.print('built')")
                ok = said == "built"
            bad += not ok
            print(f"{'ok    ' if ok else 'WRONG '} {name}: {said[:300]} at {self.at.get(name)}", flush=True)
        self.places = [p for p in self.places if p[0] in self.at]
        time.sleep(3.0)  # the machines get going
        return bad

    def held(self, name):
        x, y = self.at[name]
        text = self.lua("local S = game.planets['vulcanus'].surface local o = {} for _, e in pairs(S.find_entities_filtered({ area = { { %d, %d }, { %d, %d } } })) do local p = e.position "
                        "if p.x >= %d and p.x < %d and p.y >= %d and p.y < %d then "
                        "local n = e.type:find('segment') and 'demolisher parts' or e.name o[n] = (o[n] or 0) + 1 end end rcon.print(helpers.table_to_json(o))"
                        % (x - 30, y - 17, x + 30, y + 17, x - 30, x + 30, y - 17, y + 17))
        got = json.loads(text)
        return got if isinstance(got, dict) else {}

    def save(self):
        """The scene's save, copied from the server's own folder."""
        self.server.rcon("/server-save")
        limit, last = time.time() + 60, -1
        while time.time() < limit:  # written when it stops growing
            time.sleep(1.0)
            size = self.server.save_path.stat().st_size if self.server.save_path.exists() else -1
            if size > 0 and size == last and not list(self.server.save_path.parent.glob("*.tmp*")):
                break
            last = size
        shutil.copyfile(self.server.save_path, self.out / "scene.zip")
        return self.out / "scene.zip"

    def shots(self):
        """What is taken, in order: name, place, time of day, ticks to wait before it, and what is played first."""
        out = []
        for name, _, days in self.places:
            x, y = self.at[name]
            if name in PLAYS:
                for n, (_, after) in enumerate(PLAYS[name]):
                    for k, ticks in enumerate(after):
                        out.append(dict(name=f"{name}-{n + 1}-{ticks:03d}", x=x, y=y, day=NOON, wait=ticks - (after[k - 1] if k else 0),
                                        play=f"{name}{n + 1}" if k == 0 else None))
                continue
            for day in days:
                out.append(dict(name=tag(name, day), x=x, y=y, day=day, wait=90, play=None))
                if name == "machines":  # fed again: at work
                    out.append(dict(name=tag("machines-working", day), x=x, y=y, day=day, wait=90, play="feed1"))
                if name in MOVING and day == NOON:
                    out.append(dict(name=name + "-later", x=x, y=y, day=day, wait=120, play=None))
        return out


def factorio_pictures(scene, save, out, headless):
    """A Factorio of its own loads the save with the picture mod; headless only shows that the mod loads and runs through."""
    home = out / "factorio"
    safe_delete.remove_tree(home)
    mod = home / "mods" / "zenith-vulcanus-pictures"
    mod.mkdir(parents=True)
    (mod / "info.json").write_text(json.dumps({"name": mod.name, "version": "0.0.1", "title": "Vulcanus pictures", "author": "Zenith",
                                               "factorio_version": "2.1", "dependencies": ["base", "space-age"]}), encoding="utf-8")
    plays = ", ".join("['%s%d'] = function(S, X, Y) %s end" % (k, n + 1, lua) for k, v in PLAYS.items() for n, (lua, _) in enumerate(v))
    shots = [{k: v for k, v in s.items() if v is not None} for s in scene.shots()]
    views = ", ".join("function(p, S, X, Y) %s end" % lua for _, _, lua, _ in PLAYER)
    for i, (name, stand, _, gui) in enumerate(PLAYER):
        if name in scene.at:
            x, y = scene.at[name]
            shots.append(dict(name=f"{i + 1}-{name}", x=x, y=y, day=NOON, wait=150, stand=stand, view=i + 1, gui=gui, zoom=0.0625 if "remote" in PLAYER[i][2] else 1))
    (mod / "control.lua").write_text(PICTURE_MOD % (json.dumps(shots), plays, views, *SIZE, *SIZE), encoding="utf-8")
    names = ["base", "elevated-rails", "quality", "space-age", mod.name]
    (home / "mods" / "mod-list.json").write_text(json.dumps({"mods": [{"name": n, "enabled": True} for n in names]}), encoding="ascii")
    exe = scene.server.factorio_bin
    (home / "config.ini").write_text(f"[path]\nread-data={(exe.parent.parent.parent / 'data').resolve()}\nwrite-data={home}\n[graphics]\nfull-screen=false\n"
                                     "minimize-on-focus-loss=false\n[other]\ncheck-updates=false\nenable-blueprint-storage-cloud-sync=false\n", encoding="ascii")
    cmd = [str(exe), "--config", str(home / "config.ini"), "--mod-directory", str(home / "mods"), "--disable-audio"]
    done, log = home / "script-output" / "vulcanus" / "done.txt", open(home / "stdout.log", "wb")
    began = time.time()
    if headless:
        cmd += ["--start-server", str(save), "--port", str(scene.a.port + 3), "--bind", "127.0.0.1", "--server-settings", str(REPO / "server" / "server-settings.json")]
        p = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT)
    else:
        start = subprocess.STARTUPINFO()
        start.dwFlags, start.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 4  # shown, without taking the focus
        p = owner_game.open_window(cmd + ["--window-size", "1280x720", "--load-game", str(save)], startupinfo=start, stdout=log, stderr=subprocess.STDOUT,
                                   env=dict(os.environ, SteamAppId="427520", SteamGameId="427520"))
    limit = began + 120 + sum(s["wait"] + 2 for s in scene.shots()) / 30
    while time.time() < limit and p.poll() is None and not done.exists():
        if not headless and quiet_for() < 3.0 and scene.a.watched:
            p.kill()
        time.sleep(0.5)
    leave_if_used(3.0, not headless and scene.a.watched)
    time.sleep(3.0)
    if p.poll() is None:
        p.terminate()
        try:
            p.wait(20)
        except subprocess.TimeoutExpired:
            p.kill()
    log.close()
    made = sorted(done.parent.glob("*.png"))
    for f in made:
        shutil.copyfile(f, out / f.name)
    print(f"Factorio: {'through all places' if done.exists() else 'STOPPED EARLY (see factorio/factorio-current.log)'}, {len(made)} pictures of {len(shots)}, "
          f"{time.time() - began:.0f} s", flush=True)
    return done.exists()


class Zenith:
    def __init__(self, scene, out, headless, cap, rest):
        self.scene, self.out, self.sent, self.done, self.held = scene, out, 0, 0, {}
        self.here, self.bad = threading.Event(), []
        script = out / "planet_vulcanus.gd"
        script.write_text(CLIENT, encoding="utf-8", newline="\n")
        (out / "zenith.do").write_text("", encoding="utf-8")
        (out / "appdata").mkdir(exist_ok=True)
        cfg = test_profile.fresh_settings(out / "settings.cfg")
        cfg.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="%dx%d"\n' % SIZE, encoding="utf-8", newline="\n")
        profile = test_profile.for_tool("bare", REPO)
        print(profile["line"], flush=True)
        view = ["--headless"] if headless else ["--position", "20000,20000", "--resolution", "%dx%d" % SIZE]
        a = scene.a
        cmd = cap.apply([a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log"), *view, "-s", str(script), "--",
                         f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu", "--factorio-player=", "--clean-shot", f"--settings-file={cfg}",
                         f"--live-to={out}", *profile["args"], *rest])
        self.proc = owner_game.open_window(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                           env=dict(os.environ, APPDATA=str(out / "appdata"), LOCALAPPDATA=str(out / "appdata")),
                                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        threading.Thread(target=self._listen, daemon=True).start()

    def _listen(self):
        with open(self.out / "zenith.log", "w", encoding="utf-8") as log:
            for line in self.proc.stdout:
                log.write(line)
                if "SCRIPT ERROR" in line or "[profile]" in line or "FAIL" in line:
                    self.bad += [line.strip()] if "[profile]" not in line else []
                    print("Zenith: " + line.strip()[:260], flush=True)
                words = line.strip().split(" ", 3)
                if words[0] != "planet_vulcanus:":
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
        while self.done < self.sent:
            leave_if_used(3.0, not self.scene.a.headless and self.scene.a.watched)
            if self.proc.poll() is not None or time.time() > limit:
                raise RuntimeError(f"Zenith stopped at step {self.done + 1} of {self.sent} (see zenith.log)")
            time.sleep(0.02)

    def run(self):
        if not self.here.wait(200):
            raise RuntimeError("Zenith: no world (see zenith.log)")
        scene, last = self.scene, None
        time.sleep(12.0)  # (the client reads its models)
        tick0, t0 = int(scene.lua("rcon.print(game.tick)")), time.time()
        for s in scene.shots():
            here = (s["x"], s["y"])
            scene.lua("local s = game.planets['vulcanus'].surface s.daytime = %s local c = storage.f3d.puppet c.destructible = false c.teleport({ %d.5, %d.5 }, s) rcon.print(1)" % (s["day"], *here))
            if here != last:
                self.tell(do="there", x=here[0], y=here[1])
                last = here
            else:
                time.sleep(0.2 if "attack" in s["name"] else 1.2)
            if s["play"]:
                name, n = s["play"][:-1], int(s["play"][-1])
                scene.lua(PUT % here + PLAYS[name][n - 1][0] + " rcon.print(1)")
            if "attack" in s["name"]:
                time.sleep(max(0.0, s["wait"] / 60 - 0.6))  # (a picture itself takes about 0.6 s)
            self.tell(do="shot", name=s["name"], x=here[0], y=here[1], close="attack" not in s["name"] and "later" not in s["name"],
                      far=s["name"].replace("-night", "") in FAR)
        if "machines" in scene.at:
            x, y = scene.at["machines"]
            scene.lua("local s = game.planets['vulcanus'].surface s.daytime = 0 storage.f3d.puppet.teleport({ %d.5, %d.5 }, s) rcon.print(1)" % (x - 9, y - 3))
            self.tell(do="there", x=x - 9, y=y - 3)
            for what in ("foundry", "big-mining-drill"):
                self.tell(do="window", name="window-" + what, what=what)
        if "territory" in scene.at:
            x, y = scene.at["territory"]
            self.tell(do="map", name="map", x=x, y=y, zoom=2.0)
        self.ups = (int(scene.lua("rcon.print(game.tick)")) - tick0) / (time.time() - t0)
        self.sent += 1
        with open(self.out / "zenith.do", "a", encoding="utf-8", newline="\n") as f:
            f.write('{"do": "quit"}\n')
        self.proc.wait(30)


def compare(scene, zenith):
    """What the game has at each place against what Zenith holds there (no picture needed)."""
    for name, _, _ in scene.places:
        got = zenith.held.get(name)
        if got is None:
            continue
        game = scene.held(name)
        skip = {"character", "item-on-ground"}
        less = {k: (n, got["ents"].get(k, 0)) for k, n in game.items() if got["ents"].get(k, 0) != n and k not in skip}
        print(f"{'same  ' if not less else 'OTHER '} {name}: {sum(game.values())} things in the game, {sum(got['ents'].values())} in Zenith"
              + (f"; (in the game, in Zenith): {less}" if less else ""), flush=True)


def moved(out):
    """How much of the picture differs two seconds later, in each game: whether lava flows and smoke drifts."""
    import numpy as np
    from PIL import Image
    for name in MOVING:
        said = []
        for who in ("factorio", "zenith"):
            files = [out / f"{who}-{name}{end}.png" for end in ("", "-later")]
            if all(f.exists() for f in files):
                a, b = (np.asarray(Image.open(f).convert("RGB")).astype(int) for f in files)
                said.append(f"{who} {float((np.abs(a - b).max(-1) > 12).mean()) * 100:.1f} %")
        print(f"moves in two seconds, {name}: " + (", ".join(said) or "no pictures"), flush=True)


def pairs(scene, out):
    """Factorio left, Zenith right: Zenith's Factorio view is wider across than Factorio's 32 px a tile (tools/look/factorio_reference.py)."""
    from PIL import Image
    w, h = SIZE
    cut = int(round(w * 0.7431))
    made = 0
    for s in scene.shots():
        a, b = out / f"factorio-{s['name']}.png", out / f"zenith-{s['name']}.png"
        if not (a.exists() and b.exists()):
            continue
        both = Image.new("RGB", (cut * 2 + 8, h), (255, 255, 255))
        both.paste(Image.open(a).convert("RGB").crop(((w - cut) // 2, 0, (w - cut) // 2 + cut, h)), (0, 0))
        both.paste(Image.open(b).convert("RGB").resize((cut, h), Image.LANCZOS), (cut + 8, 0))
        both.save(out / f"pair-{s['name']}.png")
        made += 1
    print(f"{made} pairs in {out}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", default=str(MAIN / "art-src" / "planets" / "vulcanus" / "window"))
    ap.add_argument("--port", type=int, default=36210)
    ap.add_argument("--only", default="", help="these places only: " + ",".join(p[0] for p in PLACES))
    ap.add_argument("--headless", action="store_true", help="no windows and no pictures: the scene is built and gone through")
    ap.add_argument("--skip-factorio", action="store_true", help="keep Factorio's pictures from the last run")
    ap.add_argument("--skip-zenith", action="store_true")
    ap.add_argument("--while-used", dest="watched", action="store_false", help="go on when somebody uses the mouse or keyboard (else the run ends)")
    ap.add_argument("--no-lock", action="store_true", help="the shared window lock is already held (tools started through with_lock.py)")
    ap.add_argument("--godot", default=str(MAIN / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    unknown = set(filter(None, a.only.split(","))) - {p[0] for p in PLACES}
    if unknown:
        ap.error("no such place: " + ", ".join(sorted(unknown)))
    cap = frame_cap.choose("look", a.fps_cap)
    test_telemetry.refuse_if_locked()
    if not a.headless:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    window = None
    if not a.no_lock:
        window = WindowLock(pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", MAIN / "art-src/alt/runs/window.lock")), owner="planet-vulcanus-look", wait=7200.0)
        window.acquire()
    scene, zenith, began, bad = None, None, time.time(), 0
    try:
        leave_if_used(120.0, not a.headless and a.watched)
        print(f"windows from {time.strftime('%H:%M:%S')}" if not a.headless else "no windows", flush=True)
        if not a.skip_zenith:
            ensure_import(a.godot)  # (a fresh worktree)
        scene = Scene(a, out)
        bad += scene.build()
        save = scene.save()
        if not a.skip_zenith:
            zenith = Zenith(scene, out, a.headless, cap, [r for r in rest if r != "--"])
            zenith.run()
            ups = zenith.ups
            print(f"UPS {ups:.1f}", "" if ups >= frame_cap.UPS_MIN else "(too slow: how things move doesn't count)", flush=True)
            if not a.headless:
                print(cap.result(log=out / "godot.log", ups=ups), flush=True)
            compare(scene, zenith)
            bad += len(zenith.bad)
        scene.server.stop()  # one Factorio at a time
        if not a.skip_factorio:
            bad += not factorio_pictures(scene, save, out, a.headless)
        if not a.headless:
            pairs(scene, out)
            moved(out)
        print(f"{time.time() - began:.0f} s, " + ("nothing went wrong" if not bad else f"{bad} WRONG"), flush=True)
        return 1 if bad else 0
    finally:
        if zenith is not None and zenith.proc.poll() is None:
            zenith.proc.kill()
        if scene is not None:
            scene.server.cleanup()
        if window is not None:
            window.release()


if __name__ == "__main__":
    sys.exit(main())
