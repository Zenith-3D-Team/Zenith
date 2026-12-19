extends SceneTree
## The 3D grass chunks' view test (decoratives.gd _grass_view with the behind-view cull on): while the camera
## walks and turns a little, the cached test (the view grown by GRASS_VIEW_MARGIN, run again only once things
## moved on by half that) runs far less often than every frame, and never hides a chunk the exact test of that
## frame shows. With --grass-view-cull=old the test runs every frame, so the count check fails.
## Prints "GRASS VIEW FAILS: n".
##
##   godot --headless --path client -s res://tests/grass_view_cull_test.gd [-- --grass-view-cull=old]

const Decoratives := preload("res://scripts/world/decoratives.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")

var fails := 0


class FakeRig:
	extends Node
	var target: Node3D


class FakeBehind:
	extends Node
	signal chunk_visibility_changed(chunk: Vector2i, drawn: bool)
	var hide := {}

	func is_active() -> bool:
		return true

	func hidden(c: Vector2i) -> bool:
		return hide.has(c)


class FakeWorld:
	extends Node
	var chunks := {}
	var behind_cull: Node


func _check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var world := FakeWorld.new()
	var behind := FakeBehind.new()
	world.behind_cull = behind
	world.add_child(behind)
	root.add_child(world)
	var rig := FakeRig.new()
	root.add_child(rig)
	var d: Node3D = Decoratives.new()
	d.world = world
	d.rig = rig
	root.add_child(d)
	var cam := Camera3D.new()
	cam.fov = 60.0
	cam.far = 1000.0
	root.add_child(cam)
	cam.make_current()
	await process_frame
	d.set_process(false)
	d.grass_range = 48.0
	for x in range(-4, 5):
		for z in range(-4, 5):
			var n := Node3D.new()
			d._grass_root.add_child(n)
			d._grass[Vector2i(x, z)] = n
	d._grass_ver += 1

	var old := not Decoratives.grass_view_cached
	var frames := 120
	var wrong := 0
	var extra := 0
	var start: int = d.grass_view_tests
	for f in frames:
		# Walking east at 9 tiles a second, the camera behind and above, turning slowly.
		var at := Vector2(f * 9.0 / 60.0, 3.0)
		var yaw := 0.002 * f
		cam.global_transform = Transform3D(Basis.from_euler(Vector3(deg_to_rad(-50.0), yaw, 0.0)),
			Vector3(at.x, 30.0, at.y + 25.0))
		if f == 70:
			behind.hide[Vector2i(0, 0)] = true
			behind.chunk_visibility_changed.emit(Vector2i(0, 0), false)
			d._on_behind_visibility(Vector2i(0, 0), false)
		d._grass_view(at)
		var planes: Array[Plane] = ViewPriority.planes(cam)
		for c: Vector2i in d._grass:
			var exact: bool = d._grass_chunk_visible(c, at, planes)
			var shown: bool = d._grass[c].visible
			if exact and not shown:
				wrong += 1
			elif shown and not exact:
				extra += 1
	var tests: int = d.grass_view_tests - start
	print("grass view: %d full tests in %d frames, %d chunk-frames shown by the margin only" % [tests, frames, extra])
	_check(wrong == 0, "no chunk the exact test shows is hidden (%d chunk-frames)" % wrong)
	_check(tests < frames / 4, "the view test runs far less often than every frame (%d of %d)%s" % [tests, frames, " [old]" if old else ""])
	_check(not d._grass[Vector2i(0, 0)].visible, "a chunk the behind-view cull hides stays hidden")
	print("GRASS VIEW FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
