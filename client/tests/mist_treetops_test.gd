extends SceneTree
## The treetops standing in the unexplored mist (remote_fog.gd, mist_treetops.gdshader): drawn whenever an unexplored
## chunk is in reach of the view, in the very frame the camera turns, zooms or jumps there, the chart changes or another
## planet comes up, and not drawn at all while everything in reach is explored.
##   godot --headless --path client -s res://tests/mist_treetops_test.gd

const RemoteFog := preload("res://scripts/world/remote_fog.gd")
const RANDOM_VIEWS := 400


## The far terrain's chart, as remote_fog.gd reads it.
class Chart extends Node:
	var _charted_known := true
	var _charted_rows := {}
	var _charted = null
	var _charted_extra := {}
	var map_old := false

	## Explores this square of chunks but for `hole`.
	func explore(square: Rect2i, hole := Rect2i()) -> void:
		_charted_rows = {}
		for y in range(square.position.y, square.end.y):
			if y >= hole.position.y and y < hole.end.y:
				_charted_rows[y] = PackedInt32Array([square.position.x, hole.position.x, hole.end.x, square.end.x])
			else:
				_charted_rows[y] = PackedInt32Array([square.position.x, square.end.x])


## Main's part of a frame: moves the camera and updates the fog, before the fog's own look at the camera.
class Frame extends Node:
	var fog: Node3D
	var camera: Camera3D
	var next := Callable()
	var at := Vector2.ZERO

	func _process(_delta: float) -> void:
		if next.is_valid():
			next.call()
			next = Callable()
		fog.update(false, at)


## What that same frame then draws.
class Drawn extends Node:
	var groves: Node3D
	var shown := false

	func _init() -> void:
		process_priority = 5000

	func _process(_delta: float) -> void:
		shown = groves.is_visible_in_tree()


var fails := 0
var fog: Node3D
var chart := Chart.new()
var frame := Frame.new()
var drawn := Drawn.new()
var camera := Camera3D.new()


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	fog = RemoteFog.new()
	fog.distant_horizon = chart
	frame.fog = fog
	frame.camera = camera
	for n: Node in [camera, fog, frame, drawn]:
		root.add_child(n)
	drawn.groves = fog._groves
	camera.current = true
	camera.far = 8000.0

	var wide := Rect2i(-60, -60, 120, 120)
	check(not await _shown(func() -> void: chart.explore(wide); _look(Vector2.ZERO, 55.0, 60.0)), \
		"not drawn with everything explored for 60 chunks round, looking down")
	check(not await _shown(func() -> void: _look(Vector2.ZERO, 5.0, 60.0)), \
		"nor looking over the horizon: no treetop stands that far away")
	check(await _shown(func() -> void: chart.explore(wide, Rect2i(1, 0, 1, 1)); _look(Vector2.ZERO, 85.0, 60.0)), \
		"drawn in the frame an unexplored chunk comes in reach of the view")
	chart.explore(wide, Rect2i(0, -20, 1, 1))
	check(not await _settled(func() -> void: _look(Vector2.ZERO, 85.0, 60.0)), "not drawn for one 20 chunks away, looking down")
	check(await _shown(func() -> void: _look(Vector2.ZERO, 5.0, 60.0)), "drawn in the frame the camera looks up at it")
	check(not await _shown(func() -> void: _look(Vector2.ZERO, 85.0, 60.0)), "gone again looking down")
	check(await _shown(func() -> void: _look(Vector2.ZERO, 85.0, 1200.0)), "drawn in the frame the camera zooms far out")
	check(not await _shown(func() -> void: _look(Vector2.ZERO, 85.0, 60.0)), "gone again zoomed in")
	check(await _shown(func() -> void: _look(Vector2(16.0, -19.0 * 32.0), 85.0, 60.0)), "drawn in the frame of a jump beside it")
	check(await _shown(func() -> void: _look(Vector2(32.0 * 300.0, 0.0), 85.0, 60.0)), \
		"drawn in the frame of a jump past the chart's edge, to unexplored ground")
	check(not await _settled(func() -> void: _look(Vector2.ZERO, 85.0, 60.0)), "and gone back home")

	check(not await _shown(func() -> void: fog.reset({"planet": "vulcanus"})), "not drawn on another planet")
	check(not await _shown(func() -> void: chart.explore(Rect2i(-2, -2, 5, 5))), "nor with its ground unexplored")
	check(await _shown(func() -> void: fog.reset({"planet": "nauvis"})), "drawn in the frame of the way back, with 5 x 5 explored")
	check(await _shown(func() -> void: chart.explore(wide)), "still drawn while those on just explored ground fade out")
	check(not await _settled(func() -> void: pass), "gone once they have")
	check(await _shown(func() -> void: chart.explore(Rect2i(-2, -2, 5, 5))), "drawn in the frame the chart shrinks round the view")

	await _random_views()
	print("mist_treetops: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)


func _look(at: Vector2, pitch: float, distance: float, yaw := 0.0) -> void:
	frame.at = at
	camera.rotation_degrees = Vector3(-pitch, yaw, 0.0)
	camera.position = Vector3(at.x, 0.0, at.y) + camera.basis.z * distance


## Whether the frame that does `change` draws the treetops.
func _shown(change: Callable) -> bool:
	await process_frame
	frame.next = change
	await process_frame
	return drawn.shown


## The same once a fade that `change` starts is over.
func _settled(change: Callable) -> bool:
	await _shown(change)
	for i in 600:
		if fog._reveal >= 1.0:
			break
		await process_frame
	await process_frame
	return drawn.shown


## Any camera, any chart: a place where a treetop would show is never without them.
func _random_views() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var hidden := 0
	var due := 0
	var missing := 0
	for i in RANDOM_VIEWS:
		var hole := Rect2i(rng.randi_range(-30, 29), rng.randi_range(-30, 29), 1, 1)
		var at := Vector2(rng.randf_range(-300.0, 300.0), rng.randf_range(-300.0, 300.0))
		var pitch := rng.randf_range(2.0, 90.0)
		var distance := rng.randf_range(5.0, 500.0)
		var yaw := rng.randf_range(0.0, 360.0)
		var flat := i % 4 == 0
		var shown: bool = await _shown(func() -> void:
			fog._can_blend = false  # no fade to wait out
			chart.explore(Rect2i(-60, -60, 120, 120), hole)
			camera.projection = Camera3D.PROJECTION_ORTHOGONAL if flat else Camera3D.PROJECTION_PERSPECTIVE
			camera.size = clampf(distance, 20.0, 400.0)
			_look(at, pitch, distance, yaw))
		var wanted := _treetop_in_view(hole)
		hidden += int(not shown)
		due += int(wanted)
		missing += int(wanted and not shown)
	print("random views: %d of %d without treetops, %d with an unexplored place in view" % [hidden, RANDOM_VIEWS, due])
	check(missing == 0, "%d random views see unexplored ground without its treetops" % missing)
	check(hidden > RANDOM_VIEWS / 4 and due > RANDOM_VIEWS / 10, "the random views cover both cases")


## Whether a treetop (up to 15 tiles round its middle, which is 1 to 12 tiles up) on chunk `hole` is in the picture.
func _treetop_in_view(hole: Rect2i) -> bool:
	var planes := camera.get_frustum()
	for x in range(0, 33, 4):
		for z in range(0, 33, 4):
			for y: float in [0.62, 12.0]:
				var p := Vector3(hole.position.x * 32.0 + x, y, hole.position.y * 32.0 + z)
				if Vector2(p.x - camera.position.x, p.z - camera.position.z).length() > 860.0:
					continue
				if planes.all(func(plane: Plane) -> bool: return plane.distance_to(p) < 0.0):
					return true
	return false
