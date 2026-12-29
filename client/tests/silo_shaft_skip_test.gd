extends SceneTree
## A rocket silo standing with a rocket ready (rockets.gd _update_silos, SILO_UP): once its elevator, clamps
## and glows have settled, its shaft (rocket_vfx.gd update_shaft) is no longer set every frame, and it is set
## again as soon as the silo's state changes, ending where the every-frame way ends. With
## --silo-shaft-skip=off the shaft is set every frame, so the count check fails.
## Prints "SILO SHAFT FAILS: n".
##
##   godot --headless --path client -s res://tests/silo_shaft_skip_test.gd [-- --silo-shaft-skip=off]

const Rockets := preload("res://scripts/world/rockets.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const RocketVfx := preload("res://scripts/world/rocket_vfx.gd")

var fails := 0


class FakeWorld:
	extends RefCounted
	var working := {}
	var silo_positions := {}

	func has_near(_type: String, _at: Vector2, _radius: float) -> bool:
		return true


class FakeMovers:
	extends Node
	var world := FakeWorld.new()

	func units_of_type(_type: String) -> Array:
		return []


func _check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	_run.call_deferred()


func _shaft_state(layer) -> Array:
	var sh = layer._vfx.get_shaft(77) if layer._vfx != null else null
	if sh == null:
		return []
	return [snappedf(sh.lift, 0.0001), snappedf(sh.clamps, 0.0001), snappedf(sh.work_glow, 0.0001),
		snappedf(sh.elevator.position.y, 0.0001), sh.pit_light.visible]


func _run() -> void:
	if not ModelLibrary.rocket_vfx_enhanced:
		print("SKIP: the rocket VFX is off (--rocket-vfx=old)")
		print("SILO SHAFT FAILS: 0")
		quit(0)
		return
	var movers := FakeMovers.new()
	root.add_child(movers)
	var layer = Rockets.new()
	layer.movers = movers
	root.add_child(layer)
	await process_frame
	layer.set_process(false)
	var at := Vector2(10.0, 20.0)
	movers.world.silo_positions[77] = at
	movers.world.working[77] = Rockets.SILO_UP
	var dt := 1.0 / 60.0
	for f in 600:
		layer._sync_world_silos()
		layer._update_silos(dt)
	var settled_from: int = layer.shaft_updates
	for f in 120:
		layer._sync_world_silos()
		layer._update_silos(dt)
	var idle: int = layer.shaft_updates - settled_from
	print("silo shaft: %d updates in 120 settled frames" % idle)
	_check(idle == 0 or (not Rockets.silo_shaft_skip and idle == 120),
		"a settled silo's shaft is set %d times in 120 frames" % idle)
	_check(idle < 10, "a settled silo's shaft is not set every frame (%d of 120)%s" % [idle, "" if Rockets.silo_shaft_skip else " [off]"])
	var before: Array = _shaft_state(layer)
	# The doors close: the shaft follows at once and ends as the every-frame way ends.
	movers.world.working[77] = Rockets.SILO_CLOSING
	var moved_from: int = layer.shaft_updates
	layer._sync_world_silos()
	layer._update_silos(dt)
	_check(layer.shaft_updates > moved_from, "a state change sets the shaft on that frame")
	for f in 300:
		layer._sync_world_silos()
		layer._update_silos(dt)
	var after: Array = _shaft_state(layer)
	_check(not before.is_empty() and before != after, "the shaft moved after the doors closed (%s -> %s)" % [before, after])
	var s: Dictionary = layer._silos.get(77, {})
	if not s.is_empty():
		var sh = layer._vfx.get_shaft(77)
		_check(is_equal_approx(sh.lift, clampf(float(s["lift"]), 0.0, 1.0)) and is_equal_approx(sh.clamps, clampf(float(s["clamps"]), 0.0, 1.0)),
			"the shaft holds the silo's last lift and clamps (%.3f/%.3f vs %.3f/%.3f)" % [sh.lift, sh.clamps, float(s["lift"]), float(s["clamps"])])
	# A launch: fire in the shaft and no cloud over the pad, as in Factorio; the cloud with --launch-cloud=old.
	for cloud: bool in [false, true]:
		RocketVfx.launch_cloud = cloud
		layer._vfx.reset()
		layer._on_launch(1, at, "nauvis")
		var most := 0
		for f in 270:  # nine seconds: the engines start and it lets go
			layer._update_launches(1.0 / 30.0)
			layer._vfx.step(1.0 / 30.0)
			most = maxi(most, layer._vfx._smoke_shown)
		_check((most > 40) == cloud and (most == 0) != cloud, "a rocket lifts off with %d puffs round it, cloud %s" % [most, cloud])
		for l: Dictionary in layer._launches:
			(l["node"] as Node3D).queue_free()
			(l["light"] as Node).queue_free()
		layer._launches.clear()
	print("SILO SHAFT FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
