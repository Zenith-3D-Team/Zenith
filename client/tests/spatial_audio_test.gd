extends SceneTree
## Spatial 3D sound (sfx.gd SPATIAL_*, Settings > Sound "Spatial 3D sound"), headless and muted:
##   godot --headless --audio-driver Dummy --path client -s res://tests/spatial_audio_test.gd
## Off (the default) the sound system is Factorio's as before: the listener turned only by the camera's
## yaw, Factorio's fade, Godot's own panning and filter values on every player. On: the listener takes
## the camera's full turn (and is the camera in first person), loudness falls as 1/distance, far and
## rear sounds lose their highs, moving loops shift pitch by Doppler, and turning it off puts every
## value back. Needs no Factorio install. Prints "SPATIAL AUDIO FAILS: n".

const Sfx := preload("res://scripts/fx/sfx.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0
var _sfx = null
var _done := false


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _near(a: float, b: float, eps := 0.002) -> bool:
	return absf(a - b) <= eps


func _initialize() -> void:
	TestEnv.isolate("spatial-audio-test")
	_sfx = Sfx.new()
	root.add_child(_sfx)


## The checks run on the first frame: during _initialize nothing is in the tree yet.
func _process(_delta: float) -> bool:
	if _done:
		return false
	_done = true
	_run()
	return false


func _run() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.look_at_from_position(Vector3(0, 25, 18), Vector3.ZERO, Vector3.UP)

	# --- On by default; off: as before.
	_check(FxSettings.spatial, "spatial sound is on by default")
	FxSettings.spatial = false
	_sfx.set_listener(Vector2.ZERO, cam, 30.0)
	_check(not _sfx._spatial_on, "players not spatial while off")
	var fwd: Vector3 = -_sfx.listener.global_transform.basis.z
	_check(_near(fwd.y, 0.0), "off: listener turned by yaw only")
	_check(_near(_sfx.listener.global_position.y, Sfx.LISTENER_HEIGHT), "off: listener above the point looked at")
	_check(_near(_sfx.distance_gain(Vector3(20, 3, 0)), pow(0.5, 1.5)), "off: Factorio's fade at 20 tiles")
	_check(_godot_defaults(), "off: Godot's own panning and filter on every player")

	# --- On.
	FxSettings.spatial = true
	_sfx.set_listener(Vector2.ZERO, cam, 30.0)
	_check(_sfx._spatial_on, "on: applied at the next listener update")
	var ear: Transform3D = _sfx.listener.global_transform
	_check(ear.basis.is_equal_approx(cam.global_transform.basis.orthonormalized()), "on: listener has the camera's full turn")
	_check((-ear.basis.z).y < -0.5, "on: listener looks down with the camera")
	_check(_near(ear.origin.y, Sfx.EAR_HEIGHT), "on: default zoom hears at ear height over the point looked at")
	_check(_sfx.listener_position().is_equal_approx(Vector3(0, Sfx.LISTENER_HEIGHT, 0)), "on: scans still go round the point looked at")
	var dressed := true
	for v in _sfx._loops:
		dressed = dressed and _near(v.player.panning_strength, Sfx.SPATIAL_PANNING) and _near(v.player.attenuation_filter_cutoff_hz, Sfx.SHELF_HZ)
	for s in _sfx._shots:
		dressed = dressed and _near(s.player.panning_strength, Sfx.SPATIAL_PANNING) and _near(s.player.attenuation_filter_cutoff_hz, Sfx.SHELF_HZ)
	_check(dressed, "on: every player gets spatial panning and the air shelf")

	# Distance: full near, 1/distance after, nothing past the range.
	var o: Vector3 = ear.origin
	_check(_near(_sfx.distance_gain(o + Vector3(3, 0, 0)), 1.0), "on: full within the reference distance")
	_check(_near(_sfx.distance_gain(o + Vector3(20, 0, 0)), Sfx.SPATIAL_REF / 20.0), "on: 1/distance at 20 tiles")
	_check(_near(_sfx.distance_gain(o + Vector3(10, 0, 0)), 2.0 * _sfx.distance_gain(o + Vector3(20, 0, 0))), "on: half the distance, twice as loud")
	var edge := Sfx.AUDIBLE_DISTANCE * Sfx.SPATIAL_RANGE
	_check(_sfx.distance_gain(o + Vector3(edge - 1.0, 0, 0)) < 0.01, "on: faded out at the range's edge")
	_check(_sfx.distance_gain(o + Vector3(edge + 1.0, 0, 0)) == 0.0, "on: nothing past the range")
	_check(_sfx.distance_gain(o + Vector3(30, 0, 0), 2.0) > _sfx.distance_gain(o + Vector3(30, 0, 0)), "on: a far-reaching sound carries further")

	# Zooming out pulls the ears back towards the camera: quieter, as in Factorio.
	_sfx.set_listener(Vector2.ZERO, cam, 70.0)
	_check(_sfx.listener.global_position.distance_to(o) > 15.0, "on: zoomed out, the ears move back towards the camera")
	_check(_sfx.distance_gain(Vector3(5, 0, 0)) < 0.4, "on: zoomed out, the ground is quieter")
	_sfx.set_listener(Vector2.ZERO, cam, 30.0)

	# Air absorption and the back of the head, through Godot's high shelf: loss = (1 - heard) * filter dB.
	var p: AudioStreamPlayer3D = _sfx._shots[0].player
	var b: Basis = ear.basis
	p.global_position = o - b.z * 15.0
	_sfx._shape(p, 0.2)
	var front := 0.8 * p.attenuation_filter_db
	p.global_position = o + b.z * 15.0
	_sfx._shape(p, 0.2)
	var back := 0.8 * p.attenuation_filter_db
	p.global_position = o - b.z * 40.0
	_sfx._shape(p, 0.2)
	var far := 0.8 * p.attenuation_filter_db
	_check(_near(front, -15.0 * Sfx.AIR_DB_PER_TILE, 0.01), "on: air takes 0.3 dB a tile of the highs (%.2f dB at 15)" % front)
	_check(_near(back - front, -Sfx.REAR_DB, 0.01), "on: from behind, the highs lose REAR_DB more (%.2f vs %.2f)" % [back, front])
	_check(far < front, "on: farther, more muffled")

	# Doppler: coming near is higher, going away lower; a jump is not a speed.
	var at := o + b.x * 20.0
	var toward := (o - at).normalized() * 30.0
	_check(_sfx.doppler(at, toward) > 1.05, "on: an approaching train sounds higher")
	_check(_sfx.doppler(at, -toward) < 0.95, "on: a receding train sounds lower")
	_check(_near(_sfx.doppler(at, Vector3.ZERO), 1.0), "on: a standing machine keeps its pitch")
	var v = _sfx._loops[0]
	v.seen_msec = Time.get_ticks_msec() - 250
	v.src = at
	_sfx._seen(v, at + Vector3(1000, 0, 0))
	_check(v.vel == Vector3.ZERO, "on: a source that jumped is not moving")
	v.seen_msec = Time.get_ticks_msec() - 250
	v.src = at
	_sfx._seen(v, at + Vector3(5, 0, 0))
	_check(v.vel.x > 10.0 and v.vel.x < 30.0, "on: a source's speed from two scans (%.1f tiles/s)" % v.vel.x)

	# First person: the camera is the listener.
	var eye := Camera3D.new()
	root.add_child(eye)
	eye.look_at_from_position(Vector3(0, 1.7, 0.1), Vector3(0, 1.7, -10), Vector3.UP)
	_sfx.set_listener(Vector2.ZERO, eye, 30.0)
	_check(_sfx.listener.global_position.is_equal_approx(eye.global_position), "on: in first person the camera is the listener")

	# --- Off again: everything as before.
	v.player.pitch_scale = 1.2
	FxSettings.spatial = false
	_sfx.set_listener(Vector2.ZERO, cam, 30.0)
	_check(not _sfx._spatial_on, "off again: not spatial")
	_check(_godot_defaults(), "off again: Godot's own panning and filter put back")
	_check(_near(v.player.pitch_scale, 1.0), "off again: loop pitch back to 1")
	fwd = -_sfx.listener.global_transform.basis.z
	_check(_near(fwd.y, 0.0), "off again: yaw-only listener")
	_check(_near(_sfx.distance_gain(Vector3(20, 3, 0)), pow(0.5, 1.5)), "off again: Factorio's fade")

	print("SPATIAL AUDIO FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


func _godot_defaults() -> bool:
	var ok := true
	var players: Array = []
	for v in _sfx._loops:
		players.append(v.player)
	for s in _sfx._shots:
		players.append(s.player)
	for p: AudioStreamPlayer3D in players:
		ok = ok and _near(p.panning_strength, 1.0) and _near(p.attenuation_filter_db, -24.0) and _near(p.attenuation_filter_cutoff_hz, 5000.0)
	return ok
