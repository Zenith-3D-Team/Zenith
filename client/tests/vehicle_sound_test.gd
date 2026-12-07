extends SceneTree
## The owner's "footstep sound while driving the tank": Zenith played only the first layer of the tank's
## working sound (its driving loop) at one pitch while it moved. Now every main_sounds layer of the install's
## vehicle prototypes plays, volume and pitch following the vehicle's activity (vehicle_sounds.gd):
## - the tank's working_sound read from the install has its three layers (engine driving, tracks, idle engine)
##   with their modifiers, the car's two;
## - standing with the engine on (someone inside) the layers play, the driving layer at pitch 1; at full speed
##   its pitch is higher, the idle engine quieter; a parked, empty tank is silent;
## - activity is the speed in tiles a tick: the driving and tracks layers get louder with speed (about twice
##   their file's volume at the tank's top speed; the first reading held them at it, so the idle engine's beat
##   stood out), the driving layer's pitch tops out at 1.2 near 29 km/h, not at a crawl;
## - sfx.gd's loop voices take a source's pitch (and 1 without one);
## - a vehicle's loop voices are moved onto it between scans (sfx.place_loops with fx.gd's key -> unit,
##   VehicleSounds.unit_of): placed only at the 0.25 s scans they pulsed at a fixed rate while it moved;
## - `--vehicle-sound=old` keeps the single loop (fx.gd's table; checked through VehicleSounds.old's switch).
##   godot --headless --audio-driver Dummy --path client -s res://tests/vehicle_sound_test.gd
## Prints "VEHICLE SOUND FAILS: 0" when all pass; quits with 1 otherwise. Without a Factorio install: skipped.

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const VehicleSounds := preload("res://scripts/fx/vehicle_sounds.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const Tones := preload("res://tests/sound_fixtures.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0
var _wait := 0.0
var _done := false


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("vehicle-sound-test")
	SoundBank.prepare()
	if not SoundBank.available():
		print("skip: no Factorio install")
		print("VEHICLE SOUND FAILS: 0")
		quit(0)


func _process(delta: float) -> bool:
	if _done:
		return false
	_wait += delta
	if not SoundBank.ready() and _wait < 60.0:
		return false
	_done = true
	_run()
	print("VEHICLE SOUND FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
	return false


func _files(rules: SoundBank.Loop) -> Array:
	var out: Array = []
	for l: SoundBank.Layer in rules.layers:
		out.append(l.sound.files[0].get_file() if not l.sound.files.is_empty() else "")
	return out


func _by_file(srcs: Array, file: String) -> Dictionary:
	for s: Dictionary in srcs:
		if str(s["path"]).get_file() == file:
			return s
	return {}


func _run() -> void:
	_check(SoundBank.ready(), "the install's sound rules read")
	var tank: SoundBank.Loop = SoundBank.working_sound("tank")
	_check(tank != null and tank.layers.size() == 3, "tank: three main_sounds layers (%s)" % [_files(tank) if tank != null else []])
	if tank == null or tank.layers.size() < 3:
		return
	_check(_files(tank) == ["tank-engine-driving.ogg", "tank-tracks.ogg", "tank-engine.ogg"],
		"tank: engine driving, tracks, idle engine in order (%s)" % [_files(tank)])
	var drive: SoundBank.Layer = tank.layers[0]
	var idle: SoundBank.Layer = tank.layers[2]
	_check(drive.match_speed and drive.match_volume and drive.speed_mods.size() == 5
		and is_equal_approx(float(drive.speed_mods[0]), 3.0) and is_equal_approx(float(drive.speed_mods[3]), 1.2),
		"tank: the driving layer's activity_to_speed_modifiers read (%s)" % [drive.speed_mods])
	_check(idle.match_volume and not idle.match_speed and bool(idle.volume_mods[4]) and is_equal_approx(idle.fade_in, 22.0 / 60.0),
		"tank: the idle layer's inverted volume and fade_in_ticks read (%s, %.3f)" % [idle.volume_mods, idle.fade_in])
	var car: SoundBank.Loop = SoundBank.working_sound("car")
	_check(car != null and car.layers.size() == 2, "car: two main_sounds layers (%s)" % [_files(car) if car != null else []])

	var at := Vector3(3, 1, 0)
	var parked := VehicleSounds.sources(tank, "tank", 7, at, 0.0, false)
	_check(parked.is_empty(), "a parked, empty tank is silent (%d)" % parked.size())
	var standing := VehicleSounds.sources(tank, "tank", 7, at, 0.0, true)
	_check(standing.size() == 3, "standing with the engine on: every layer plays (%d)" % standing.size())
	# Tiles a second: 5 km/h (the owner's crawl), 25 km/h, about the tank's top (14 tiles a second, 50 km/h).
	var slow := VehicleSounds.sources(tank, "tank", 7, at, 1.4, true)
	var mid := VehicleSounds.sources(tank, "tank", 7, at, 7.0, true)
	var full := VehicleSounds.sources(tank, "tank", 7, at, 14.0, true)
	var p0 := float(_by_file(standing, "tank-engine-driving.ogg").get("pitch", 0.0))
	var p1 := float(_by_file(slow, "tank-engine-driving.ogg").get("pitch", 0.0))
	var p2 := float(_by_file(mid, "tank-engine-driving.ogg").get("pitch", 0.0))
	var p3 := float(_by_file(full, "tank-engine-driving.ogg").get("pitch", 0.0))
	_check(is_equal_approx(p0, 1.0) and p1 <= p2 and p2 < p3 and p3 > 1.1,
		"the driving layer's pitch rises with speed (%.3f, %.3f, %.3f, %.3f)" % [p0, p1, p2, p3])
	var i0 := float(_by_file(standing, "tank-engine.ogg").get("volume", 0.0))
	var i3 := float(_by_file(full, "tank-engine.ogg").get("volume", 0.0))
	_check(i0 > i3 and i3 > 0.0, "the idle engine gets quieter with speed (%.3f -> %.3f)" % [i0, i3])
	var d0 := float(_by_file(standing, "tank-engine-driving.ogg").get("volume", 0.0))
	var d1 := float(_by_file(slow, "tank-engine-driving.ogg").get("volume", 0.0))
	var d3 := float(_by_file(full, "tank-engine-driving.ogg").get("volume", 0.0))
	var t3 := float(_by_file(full, "tank-tracks.ogg").get("volume", 0.0))
	_check(d0 > 0.0 and d1 >= d0 and d3 > d0 * 1.6 and t3 > d0 * 1.6 and d3 <= 1.0,
		"the driving and tracks layers get louder with speed (driving %.3f, %.3f -> %.3f; tracks %.3f)" % [d0, d1, d3, t3])
	_check(d3 > i3, "at speed the driving layer is louder than the idle engine (%.3f vs %.3f)" % [d3, i3])
	_check(p1 < 1.1, "a 5 km/h crawl is not at the top pitch (%.3f)" % p1)
	var keys := {}
	for s: Dictionary in full:
		keys[s["key"]] = true
	_check(keys.size() == 3 and keys.has("v7:0") and keys.has("v7:2"), "a key per layer (%s)" % [keys.keys()])
	_check(not VehicleSounds.old and not VehicleSounds.by_top, "new layers by default (--vehicle-sound=old/top not given)")
	_check(VehicleSounds.follow, "layers follow the vehicle by default (--vehicle-sound-follow=off not given)")
	_check(VehicleSounds.unit_of("v42294:2") == 42294 and VehicleSounds.unit_of("v7") == 7 and VehicleSounds.unit_of(12) == 0
		and VehicleSounds.unit_of("r5") == 0 and VehicleSounds.unit_of("vx") == 0, "a voice's key -> its vehicle")

	# sfx.gd's loop voices take the pitch (a test tone, not Factorio's).
	var sfx = Sfx.new()
	root.add_child(sfx)
	sfx.set_listener(Vector2.ZERO, null)
	var path := "user://tone-loop.ogg"
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(Tones.bytes(Tones.LONG))
	f.close()
	var stream := AudioStreamOggVorbis.load_from_file(ProjectSettings.globalize_path(path))
	stream.loop = true
	# (The first asks may find the mods and start the stream cache afresh: tried a few times.)
	var pa := -1.0
	var pb := -1.0
	for i in 5:
		SoundBank.stream_soon("res://no-such-file.ogg", true)
		SoundBank._streams["%s|1" % path] = stream
		sfx.set_loops([{"key": "a", "pos": Vector3(1, 1, 0), "path": path, "volume": 0.5, "pitch": 1.15},
			{"key": "b", "pos": Vector3(1, 1, 0), "path": path, "volume": 0.5}])
		for v in sfx._loops:
			if v.key == "a":
				pa = v.player.pitch_scale
			elif v.key == "b":
				pb = v.player.pitch_scale
		if pa > 0.0 and pb > 0.0:
			break
	_check(is_equal_approx(pa, 1.15) and is_equal_approx(pb, 1.0), "loop voices take a source's pitch (%.2f, %.2f)" % [pa, pb])
	# A vehicle's voices follow it between scans; others stay where set_loops put them.
	var moved := Vector3(9, 1, 4)
	var keyed := {}
	for v in sfx._loops:
		if v.key != null:
			keyed[str(v.key)] = v
	if keyed.has("a") and keyed.has("b"):
		keyed["a"].key = "v7:0"
		sfx.place_loops(func(k: Variant) -> Variant: return moved if VehicleSounds.unit_of(k) == 7 else null)
		_check(keyed["a"].player.global_position.is_equal_approx(moved) and keyed["b"].player.global_position.is_equal_approx(Vector3(1, 1, 0)),
			"place_loops moves a vehicle's voice, leaves the rest (%s, %s)" % [keyed["a"].player.global_position, keyed["b"].player.global_position])
	else:
		_check(false, "loop voices playing to move (%s)" % [keyed.keys()])
	sfx.stop_all()
	sfx.queue_free()
