extends SceneTree
## A flame stream finds the turret it comes from without going through every turret of the base: at the wall of a base
## with 1200 turrets that search made frames of 60-240 ms in an attack. By counts, not by time: how many turrets a
## search looks at, and that a stream already placed isn't searched for again. The turret chosen is the one the old
## search chose (written out below).
## Run:
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> -s res://tests/flame_nozzle_test.gd

const Turrets := preload("res://scripts/world/turrets.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")

const KINDS := ["gun-turret", "gun-turret", "gun-turret", "flamethrower-turret", "laser-turret"]
const COUNT := 1200
const TANKS := 12

var passes := 0
var fails := 0


## turrets.gd, counting how often weapon_fx.gd searches.
class Counted extends "res://scripts/world/turrets.gd":
	var searches := 0
	func flame_nozzle(at: Vector2, reach: float) -> Array:
		searches += 1
		return super(at, reach)


class FakeWorld extends Node:
	var entities := {}
	var chunks := {}
	var animator: Node


class FakeAnimator extends Node:
	var turrets: Node


func _initialize() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


## The searches as they were, turret by turret.
func _old_nozzle(layer: Node, at: Vector2, reach: float) -> Array:
	var best = null
	var best_score := INF
	for u_var in layer._ensure_native().turret_all_units():
		var st = layer.state_of(int(u_var))
		if st == null or st.muzzle == Vector3.ZERO or str(layer._gun_cfg(st).get("kind", st.cfg.get("kind", ""))) != "flame":
			continue
		var muzzle: Vector3 = st.muzzle
		var forward: Vector3 = st.forward
		var to := at - Vector2(muzzle.x, muzzle.z)
		var d := to.length()
		if d > reach:
			continue
		var ahead := Vector2(forward.x, forward.z)
		var off := 0.0 if d < 0.5 or ahead.length() < 0.01 else absf(ahead.angle_to(to))
		var score := off + d * 0.002 + (0.0 if st.flame_left > 0.0 or st.since_shot < 1.0 else 1.0)
		if score < best_score:
			best_score = score
			best = st
	return [] if best == null else [best.muzzle, best.unit]


func _old_near(layer: Node, at: Vector2, radius: float) -> int:
	var best := 0
	var best_d := radius * radius
	for u_var in layer._ensure_native().turret_all_units():
		var st = layer.state_of(int(u_var))
		if st == null or st.vehicle or st.at == Vector2.INF:
			continue
		var place: Vector2 = st.at
		var d := place.distance_squared_to(at)
		if d <= best_d:
			best_d = d
			best = st.unit
	return best


func _put(nat: RefCounted, unit: int, kind: String, rng: RandomNumberGenerator) -> void:
	var at := Vector3(rng.randf_range(-250.0, 250.0), 0.0, rng.randf_range(-250.0, 250.0))
	nat.turret_set_proto(unit, kind, kind == "tank")
	if kind != "tank":
		nat.turret_set_vec3(unit, 3, at)
	if unit % 11 != 0:  # (some haven't been drawn yet: no muzzle)
		nat.turret_set_vec3(unit, 1, at + Vector3(rng.randf_range(-1.5, 1.5), 1.4, rng.randf_range(-1.5, 1.5)))
	nat.turret_set_vec3(unit, 2, Vector3.FORWARD.rotated(Vector3.UP, rng.randf_range(-PI, PI)))
	nat.turret_set_scalar(unit, 3, float(rng.randi_range(1, 4)))
	nat.turret_set_scalar(unit, 7, 0.5 if unit % 5 == 0 else 50.0)


## Every place asked both ways; [flame turrets found, tanks found, none].
func _compare(layer: Node, places: PackedVector2Array, what: String) -> Array:
	var same := true
	var same_near := true
	var out := [0, 0, 0]
	for at in places:
		var now: Array = layer.flame_nozzle(at, 34.0)
		same = same and now == _old_nozzle(layer, at, 34.0)
		same_near = same_near and int(layer.turret_near(at, 8.0)) == _old_near(layer, at, 8.0)
		out[2 if now.is_empty() else 1 if int(now[1]) > 100000 else 0] += 1
	_check(same, what + ": the nozzle the old search chose, at every place")
	_check(same_near, what + ": the nearest turret the old search chose, at every place")
	return out


func _run() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 34
	var layer := Counted.new()
	var nat: RefCounted = layer._ensure_native()
	_check(nat != null, "the native library is there")
	if nat == null:
		quit(1)
		return
	for unit in range(1, COUNT + 1):
		_put(nat, unit, KINDS[unit % KINDS.size()], rng)
	var flamer: int = (Turrets.TURRETS["tank"]["guns"] as Array).find("tank-flamethrower") + 1
	for i in TANKS:
		_put(nat, 100001 + i, "tank", rng)
		nat.turret_set_scalar(100001 + i, 3, float(flamer if i % 3 > 0 else 1))
	var places := PackedVector2Array()
	for i in 200:
		places.append(Vector2(rng.randf_range(-290.0, 290.0), rng.randf_range(-290.0, 290.0)))

	var t0 := Time.get_ticks_usec()
	for at in places:
		layer.flame_nozzle(at, 34.0)
	var took := Time.get_ticks_usec() - t0
	# 240 flamethrowers on 500 x 500 tiles: about 5 within reach, and the tanks.
	var looked = layer.get("_looked_at")
	var a_search := float(looked) / places.size() if looked != null else float(COUNT + TANKS)
	_check(a_search < 30.0, "a search looks at the few turrets near it (%.1f of %d)" % [a_search, COUNT + TANKS])
	_check(layer._states.size() < COUNT / 2, "a search makes no states for the rest (%d)" % layer._states.size())
	t0 = Time.get_ticks_usec()
	for at in places:
		_old_nozzle(layer, at, 34.0)
	print("flame_nozzle_test: a search took %.3f ms, the old one %.3f ms" % [took / 200000.0, (Time.get_ticks_usec() - t0) / 200000.0])

	for unit in range(3, COUNT + 1, 40):
		var st = layer.state_of(unit)
		layer._flame_on(st, layer._gun_cfg(st))
	var found := _compare(layer, places, "at first")
	_check(int(found[0]) > 50 and int(found[1]) > 0 and int(found[2]) > 0, "turrets, tanks and nothing were found %s" % [found])
	# Some go, as many come (the count stays), and a tank drives off.
	for unit in range(1, 301):
		layer.forget(unit)
	for unit in range(2001, 2301):
		_put(nat, unit, KINDS[unit % KINDS.size()], rng)
	nat.turret_set_vec3(100001, 1, Vector3(places[0].x, 1.4, places[0].y))
	_compare(layer, places, "after 300 went and 300 came")
	layer.reset()
	_check(layer.flame_nozzle(places[0], 34.0).is_empty() and int(layer.turret_near(places[0], 500.0)) == 0, "a new game has none of them")

	# A stream searches once; after that its ends follow the turret it was found for.
	_put(nat, 3, "flamethrower-turret", rng)
	nat.turret_set_vec3(3, 3, Vector3(10.0, 0.0, 0.0))
	nat.turret_set_vec3(3, 1, Vector3(10.0, 1.4, -1.0))
	var fx: Node = WeaponFx.new()
	var world := FakeWorld.new()
	world.animator = FakeAnimator.new()
	(world.animator as FakeAnimator).turrets = layer
	fx.world = world
	var stream = WeaponFx.Stream.new()
	stream.name = "flamethrower-fire-stream"
	stream.pos = Vector2(10.0, -12.0)
	layer.searches = 0
	fx._place_stream(stream)
	_check(int(stream.shooter_unit) == 3 and stream.from == Vector3(10.0, 1.4, -1.0), "the stream starts at its turret's nozzle")
	nat.turret_set_vec3(3, 1, Vector3(10.5, 1.4, -1.0))
	for i in 20:
		fx._place_stream(stream)
	_check(stream.from == Vector3(10.5, 1.4, -1.0), "and follows it as the head turns")
	_check(layer.searches == 1, "one search for a stream placed 21 times (%d)" % layer.searches)
	layer.forget(3)
	fx._place_stream(stream)
	_check(layer.searches == 2, "its turret gone, it is looked for again")
	fx.world = null
	fx.free()
	world.animator.free()
	world.free()
	layer.free()
	print("flame_nozzle_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
