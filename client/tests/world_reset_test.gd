extends Node3D
## world.reset() (a change of planet or platform, a reconnect, another save): no layer that keeps things per
## chunk may go on showing the last place, and the new place's things appear at once at the same coordinates.
## Display panels, stop names, roboport links, Alt-mode's arrows, lamps, the add-ons' terrain watch and the
## blueprint preview's check, three times between a planet and a platform and once empty.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
const StopLabels := preload("res://scripts/world/stop_labels.gd")
const Links := preload("res://scripts/world/roboport_links.gd")
const AltArrows := preload("res://scripts/world/alt_arrows.gd")
const LampLayer := preload("res://scripts/world/lamp_lights.gd")
const AddonTerrain := preload("res://scripts/addons/addon_terrain.gd")
const BlueprintPreview := preload("res://scripts/player/blueprint_preview.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const TestEnv := preload("res://tests/test_env.gd")


class Host:
	extends RefCounted
	var world: Node

	func game_node(_name: String) -> Node:
		return world


var failures := 0
var world: WorldMirror
var panels: DisplayPanels
var stops: StopLabels
var links: Links
var arrows: AltArrows
var lamps: LampLayer
var terrain: AddonTerrain
var preview: BlueprintPreview


func check(ok: bool, what: String) -> void:
	print(("PASS " if ok else "FAIL ") + what)
	if not ok:
		failures += 1


func _ready() -> void:
	_run.call_deferred()


## The prototypes, as the game sends them after a welcome.
func _protos() -> void:
	world.protos.add_entities([[51, "display-panel", "display-panel", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[53, "train-stop", "train-stop", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[54, "roboport", "roboport", -2.0, -2.0, 2.0, 2.0, 120, 120, 120, 4, 4],
		[55, "inserter", "inserter", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[56, "small-lamp", "lamp", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])


## A place's one chunk: a panel, a train stop, a roboport, an inserter and a lamp, at the same coordinates
## and unit numbers in every place.
func _fill(place: String) -> void:
	var cv := ChunkView.new()
	world.add_child(cv)
	world.chunks[Vector2i.ZERO] = cv
	world._add([701, 51, 3 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "iron-plate", place + " sign", 1]}])
	world._add([702, 53, 5 * 256 + 128, 3 * 256 + 128, 0, {"n": place + " stop"}])
	world._add([703, 54, 12 * 256, 12 * 256, 0, {}])
	world._add([704, 55, 9 * 256 + 128, 3 * 256 + 128, 0, {}])
	world._add([705, 56, 7 * 256 + 128, 7 * 256 + 128, 0, {"lp": 3}])
	world.entities_changed.emit(Vector2i.ZERO)


func _wait() -> void:
	await get_tree().create_timer(0.8).timeout


func _shows(place: String, when: String) -> void:
	check(panels.texts() == [place + " sign"] and panels.icons_drawn == 1,
		"%s: the panel's sign is this place's (%s, %d icons)" % [when, panels.texts(), panels.icons_drawn])
	var names := PackedStringArray()
	for l: Label3D in stops._labels:
		if l.visible:
			names.append(l.text)
	check(names == PackedStringArray([place + " stop"]), "%s: the stop's name is this place's (%s)" % [when, names])
	check(links._ports.size() == 1 and arrows.drawn > 0 and lamps._lamps.size() == 1,
		"%s: roboport %d, arrows %d, lamp chunks %d" % [when, links._ports.size(), arrows.drawn, lamps._lamps.size()])


func _gone(when: String) -> void:
	check(panels.texts().is_empty() and panels.icons_drawn == 0,
		"%s: no sign left (%s, %d icons)" % [when, panels.texts(), panels.icons_drawn])
	check(stops.shown() == 0, "%s: no stop name left (%d)" % [when, stops.shown()])
	check(links._ports.is_empty(), "%s: no roboport left to link (%d chunks)" % [when, links._ports.size()])
	check(arrows.drawn == 0 and arrows._chunk_arrows.is_empty(),
		"%s: no arrow left (%d drawn, %d chunks)" % [when, arrows.drawn, arrows._chunk_arrows.size()])
	check(lamps._lamps.is_empty() and lamps._hint_always.is_empty() and lamps._is_lamp.is_empty(),
		"%s: no lamp left (%d chunks, %d lit far)" % [when, lamps._lamps.size(), lamps._hint_always.size()])


func _run() -> void:
	TestEnv.isolate("world-reset")
	Settings.set_value("interface", "alt_inserter_arrows", true)
	StopLabels.enabled = true
	DisplayPanels.enabled = true
	world = WorldMirror.new()
	add_child(world)
	_protos()
	world.surface_index = 1
	var camera := Camera3D.new()
	add_child(camera)
	camera.look_at_from_position(Vector3(8, 30, 8), Vector3(8, 0, 8), Vector3(0, 0, -1))
	camera.make_current()
	panels = DisplayPanels.new()
	panels.world = world
	panels.alt_mode = true
	add_child(panels)
	stops = StopLabels.new()
	stops.world = world
	stops.alt_mode = true
	add_child(stops)
	links = Links.new(world)
	arrows = AltArrows.new()
	arrows.world = world
	arrows.model = UiModel.new()
	arrows.model.eprops[55] = {"x": {"ip": [0, -256], "id": [0, 307]}}
	arrows.alt_mode = true
	add_child(arrows)
	lamps = LampLayer.new()
	lamps.world = world
	lamps.protos = world.protos
	add_child(lamps)
	var host := Host.new()
	host.world = world
	terrain = AddonTerrain.new(host, null)
	terrain.take_changed_chunks()
	preview = BlueprintPreview.new()
	preview.world = world
	add_child(preview)

	_fill("Nauvis")
	await _wait()
	_shows("Nauvis", "first")
	check(terrain.take_changed_chunks() == [Vector2i.ZERO], "first: the terrain watch hears of the chunk")
	for trip in 6:
		var place := "Platform" if trip % 2 == 0 else "Nauvis"
		# A blueprint checked against the last place: 1 entity, nothing left to check.
		preview.visible = true
		preview._shown = [{}]
		preview._check_left = 0
		if trip == 5:
			world.reset(false, 1, true)  # main.gd _on_welcome, the same save
		else:
			world.reset(true, 2 if trip % 2 == 0 else 1, false, false)  # main.gd _on_surface
		check(preview._check_left == 1, "trip %d: the held blueprint is checked again" % trip)
		preview.visible = false
		check(Vector2i.ZERO in terrain.take_changed_chunks(), "trip %d: the terrain watch hears the chunk went" % trip)
		await get_tree().process_frame
		await get_tree().process_frame
		_gone("trip %d, after the reset" % trip)
		if trip == 5:
			_protos()
		_fill(place)
		check(Vector2i.ZERO in terrain.take_changed_chunks(), "trip %d: the terrain watch hears of the new chunk" % trip)
		await _wait()
		_shows(place, "trip %d" % trip)
	world.reset(false, -1, false, false)
	await _wait()
	_gone("an empty place")
	TestEnv.clean()
	print("world_reset_test: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	get_tree().quit(0 if failures == 0 else 1)
