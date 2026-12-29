extends Node3D
## Headless test for display panels' messages in the world (display_panels.gd): the icon over every
## panel with one, batched one MultiMesh a picture; the text only while hovered (all of it) or in
## Alt-mode with "Always show" (its first line); `aiu` dpm changes and clears a message; a chunk with
## nothing new is not drawn again; --display-panels=off draws nothing.

const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const DisplayPanels := preload("res://scripts/world/display_panels.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


class FakePlayer:
	extends RefCounted
	var hovered = null


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("display_panels")
	_test_panels()
	TestEnv.clean()
	await get_tree().process_frame
	print("display_panels_test: %d passed, %d failed" % [passes, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _test_panels() -> void:
	var world := WorldMirror.new()
	add_child(world)
	world.protos.add_entities([[51, "display-panel", "display-panel", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[52, "small-lamp", "lamp", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	world.chunks[Vector2i.ZERO] = ChunkView.new()
	world._add([701, 51, 3 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "iron-plate", "Iron\nsecond line", 1]}])
	world._add([702, 51, 5 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "iron-plate", "More iron", 0]}])
	world._add([703, 51, 7 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["virtual", "signal-A", "", 0]}])
	world._add([704, 51, 9 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["", "", "[item=coal] Text only", 1]}])
	world._add([705, 51, 11 * 256 + 128, 3 * 256 + 128, 0])  # nothing set
	world._add([706, 52, 13 * 256 + 128, 3 * 256 + 128, 0, {"dpm": ["item", "coal", "not a panel", 1]}])
	var panels := DisplayPanels.new()
	panels.world = world
	var player := FakePlayer.new()
	panels.player = player
	add_child(panels)
	var was_on: bool = DisplayPanels.enabled
	DisplayPanels.enabled = true

	panels.refresh()
	check(panels.icons_drawn == 3, "every panel with an icon draws it (a text-only panel, an empty one and a lamp none): %d" % panels.icons_drawn)
	check(panels._layers.size() == 2, "one MultiMesh a picture (iron plate twice, signal A once): %d" % panels._layers.size())
	var iron: MultiMeshInstance3D = panels._layers.get("item:iron-plate")
	check(iron != null and iron.visible and iron.multimesh.visible_instance_count == 2,
		"the iron plate's MultiMesh holds both panels' icons")
	var spots: PackedVector3Array = panels.placed.get("item:iron-plate", PackedVector3Array())
	var at := spots[0] if spots.size() > 0 else Vector3.ZERO
	check(is_equal_approx(at.x, 3.5) and is_equal_approx(at.z, 3.5) and at.y > 0.5, "the icon stands over its panel: %s" % at)
	check(panels.texts_shown() == 0, "no text without Alt-mode or the mouse on a panel: %s" % [panels.texts()])

	var fills := panels.layer_fills
	panels.refresh()
	check(panels.layer_fills == fills, "nothing new: the MultiMeshes are not filled again (%d -> %d)" % [fills, panels.layer_fills])
	panels._on_changed(Vector2i.ZERO)
	panels.refresh()
	check(panels.layer_fills == fills, "a chunk told of again with the same panels fills nothing (%d -> %d)" % [fills, panels.layer_fills])

	panels.alt_mode = true
	panels.refresh()
	var shown := panels.texts()
	shown.sort()
	check(Array(shown) == ["Iron", "Text only"],
		"Alt-mode shows the first line of panels with Always show, rich text tags left out: %s" % [shown])

	panels.alt_mode = false
	player.hovered = world.entities.get(701)
	panels.refresh()
	check(Array(panels.texts()) == ["Iron\nsecond line"], "the hovered panel shows all its text: %s" % [panels.texts()])
	player.hovered = world.entities.get(702)
	panels.refresh()
	check(Array(panels.texts()) == ["More iron"], "a panel without Always show shows its text while hovered: %s" % [panels.texts()])
	player.hovered = null

	# `aiu` dpm: a new message, then none.
	world.handle({"t": "aiu", "l": [[702, ""]], "dpm": [[702, "virtual", "signal-A", "Changed", 0]]})
	panels.refresh()
	check(panels.icons_drawn == 3 and iron.multimesh.visible_instance_count == 1
		and (panels._layers["virtual:signal-A"] as MultiMeshInstance3D).multimesh.visible_instance_count == 2,
		"aiu dpm moves a panel to its new icon: iron %d" % iron.multimesh.visible_instance_count)
	world.handle({"t": "aiu", "l": [[701, ""]], "dpm": [[701, ""]]})
	panels.refresh()
	check(not world.entities.get(701).extra.has("dpm") and panels.icons_drawn == 2 and not iron.visible,
		"aiu dpm [unit, \"\"] clears its message: %d icons" % panels.icons_drawn)

	DisplayPanels.enabled = false
	panels.refresh()
	check(panels.icons_drawn == 0 and panels.texts_shown() == 0 and not (panels._layers["virtual:signal-A"] as MultiMeshInstance3D).visible,
		"--display-panels=off draws nothing")
	DisplayPanels.enabled = was_on
	panels.queue_free()
	world.queue_free()
