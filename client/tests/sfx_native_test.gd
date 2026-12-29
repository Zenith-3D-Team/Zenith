extends SceneTree
## SfxNative (lt-main-trim): sfx.gd's per-voice hearing maths in C++ (Factorio's fade over the audible distance and
## its curves, spatial sound's gain, the high-frequency loss by distance and from behind, Doppler) give what the
## GDScript they replaced gave: distance_gain, _shape and doppler on 3,000 random points, reaches, curves, listener
## places and turns, flat and spatial, and _process over 120 frames of loop voices fading in and out and moving
## and one-shots playing (each frame's volume_db, attenuation_filter_db and pitch_scale), hashed. EXPECTED was
## taken from the GDScript before the port (values as float32, what the players take); the C++ gives the same.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/sfx_native_test.gd

const Sfx := preload("res://scripts/fx/sfx.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

## By system, as each has a maths library of its own: the digest, or how it begins. (Linux: from 0.3.2's GDScript too.)
const EXPECTED := {"Windows": "8945d503098f197930e9a3306ee5a728", "Linux": "ca444d0d"}
const CURVES := ["", "none", "exponential", "logarithmic", "cosine", "S-curve", "linear"]

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


func _place_listener(sfx: Node, rng: RandomNumberGenerator) -> void:
	sfx.listener.transform = Transform3D(Basis(Vector3.UP, rng.randf_range(-PI, PI)).rotated(Vector3.RIGHT, rng.randf_range(-1.2, 0.2)),
		Vector3(rng.randf_range(-50, 50), rng.randf_range(0, 30), rng.randf_range(-50, 50)))


func _initialize() -> void:
	NativeLibrary.ensure()
	var was_spatial: bool = FxSettings.spatial
	var sfx: Node = Sfx.new()
	root.add_child(sfx)
	await process_frame
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var out := PackedByteArray()
	var probe := AudioStreamPlayer3D.new()
	sfx.add_child(probe)
	var t0 := Time.get_ticks_usec()
	for i in 3000:
		if i % 100 == 0:
			_place_listener(sfx, rng)
			sfx._spatial_on = (i / 100) % 2 == 1
			sfx._hear_focus = Vector3(rng.randf_range(-50, 50), 0.0, rng.randf_range(-50, 50))
			sfx._zoom_height = rng.randf_range(0.0, 40.0)
			sfx._listener_vel = Vector3(rng.randf_range(-20, 20), 0.0, rng.randf_range(-20, 20))
		var pos := Vector3(rng.randf_range(-90, 90), rng.randf_range(0, 5), rng.randf_range(-90, 90))
		var reach := rng.randf_range(0.0, 3.0)
		var curve: String = CURVES[rng.randi_range(0, CURVES.size() - 1)]
		var g: float = sfx.distance_gain(pos, reach, curve)
		probe.global_position = pos
		var heard := g * rng.randf_range(0.0, 1.5)
		sfx._shape(probe, heard)
		var vel := Vector3(rng.randf_range(-30, 30), rng.randf_range(-3, 3), rng.randf_range(-30, 30))
		# float32, as the players take them: pow and cos may differ in a double's last bit between Godot's
		# maths library and the native library's compiler.
		out.append_array(PackedFloat32Array([g, probe.attenuation_filter_db, sfx.doppler(pos, vel)]).to_byte_array())
	var fn_us := Time.get_ticks_usec() - t0
	# _process: loop voices and one-shots.
	for spatial: bool in [false, true]:
		FxSettings.spatial = spatial
		sfx._process(0.016)
		rng.seed = 99 if spatial else 98
		_place_listener(sfx, rng)
		var loops: Array = sfx._loops
		for k in mini(10, loops.size()):
			var v = loops[k]
			v.key = "test-%d" % k
			v.wanted = k % 3 != 0
			v.gain = rng.randf()
			v.volume = rng.randf_range(0.2, 1.0)
			v.reach = rng.randf_range(0.5, 2.0)
			v.curve = CURVES[k % CURVES.size()]
			v.fade_in = rng.randf_range(0.05, 0.5)
			v.fade_out = rng.randf_range(0.05, 0.5)
			v.src = Vector3(rng.randf_range(-40, 40), 1.0, rng.randf_range(-40, 40))
			v.vel = Vector3(rng.randf_range(-5, 5), 0.0, rng.randf_range(-5, 5)) if k % 2 == 0 else Vector3.ZERO
			v.seen_msec = Time.get_ticks_msec()
			v.player.global_position = v.src
		var p_us := 0
		for f in 120:
			if f % 30 == 0:
				_place_listener(sfx, rng)
			var tp := Time.get_ticks_usec()
			sfx._process(rng.randf_range(0.008, 0.03))
			p_us += Time.get_ticks_usec() - tp
			for k in mini(10, loops.size()):
				var v = loops[k]
				if v.key != null and v.vel == Vector3.ZERO:  # (moving ones follow the clock: their place isn't the test's)
					out.append_array(var_to_bytes([k, v.gain, v.player.volume_db, v.player.attenuation_filter_db, v.player.pitch_scale]))
		print("     _process %.3f ms a frame (%s)" % [p_us / 120000.0, "spatial" if spatial else "flat"])
		for k in mini(10, loops.size()):
			var v = loops[k]
			v.key = null
			v.player.stop()
	FxSettings.spatial = was_spatial
	var got := out.hex_encode().md5_text()
	print("     digest %s; distance_gain + _shape + doppler %.2f us a point" % [got, fn_us / 3000.0])
	if EXPECTED.has(OS.get_name()):
		_check(got.begins_with(EXPECTED[OS.get_name()]), "3,000 points and 240 frames of voices: the GDScript's gains, filters, pitches and volumes")
	else:
		print("NOT RUN: no digest was taken from the GDScript on %s" % OS.get_name())
	sfx.queue_free()
	print("sfx_native_test: %s (%d failures)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)
