extends SceneTree
## The soak driver's own work each frame (tools/bench/soak/driver), in a big made-up world. Run by
## tools/test_soak_driver.py, with the render thread on its own. Each frame the renderer is given work just
## before the driver's turn: if that work is done when the turn ends, the driver waited for the renderer (the
## engine's own "synchronizations on every frame" warning counts drawn frames, and headless draws none).
##   godot --headless --audio-driver Dummy --render-thread separate --path client -s res://tests/soak_driver_probe.gd
##       -- --soak=<steps.json> --soak-out=<frames.jsonl> [--driver=<main.gd>]

const RenderStats := preload("res://scripts/debug/render_stats.gd")

const ENTITIES := 400000
const CHUNKS := 1600
const FRAMES := 120


class FakeWorld extends RefCounted:
	var fetches := 0
	var _entities := {}

	func _init() -> void:
		for i in ENTITIES:
			_entities[i] = i

	func _get(property: StringName):
		if property == &"entities":
			fetches += 1
			return _entities
		return null


class FakeApiWorld extends RefCounted:
	var listed := 0
	var _chunks := []

	func _init() -> void:
		_chunks.resize(CHUNKS)

	func chunks() -> Array:
		listed += 1
		return _chunks.duplicate()

	func character() -> Dictionary:
		return {}


## Before the driver's turn: the renderer gets 20 ms of work, and `done[0]` says when it has run.
class GiveWork extends Node:
	var done := [false]

	func _process(_delta: float) -> void:
		var flag := [false]
		done = flag
		var work := func() -> void:
			OS.delay_msec(20)
			flag[0] = true
		RenderingServer.call_on_render_thread(work)


## After the driver's turn.
class LookWork extends Node:
	var give: GiveWork
	var frames := 0
	var waited := 0

	func _process(_delta: float) -> void:
		frames += 1
		if bool(give.done[0]):
			waited += 1


class FakeApi extends RefCounted:
	var world := FakeApiWorld.new()

	func in_game() -> bool:
		return true


func _initialize() -> void:
	_go.call_deferred()


func _go() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../tools/bench/soak/driver/main.gd")
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--driver="):
			path = arg.substr(9)
	var script: Script = load(path)
	if script == null or not script.can_instantiate():
		print("[probe] FAIL: can't load ", path)
		quit(1)
		return
	Engine.max_fps = 60  # (the steps' second falls inside the run)
	var driver: Node = script.new()
	var world := FakeWorld.new()
	var api := FakeApi.new()
	var give := GiveWork.new()
	var look := LookWork.new()
	look.give = give
	root.add_child(give)
	root.add_child(driver)
	root.add_child(look)
	driver.world = world
	driver.addon_start(api)
	for i in FRAMES:
		await process_frame
	driver._close_phase()
	print("[probe] threaded %s frames %d main_thread_reads %d entity_fetches %d chunk_lists %d waited %d of %d" % [
		RenderStats.threaded(), FRAMES, RenderStats.main_thread_reads, world.fetches, api.world.listed,
		look.waited, look.frames])
	driver.queue_free()
	await process_frame
	quit(0)
