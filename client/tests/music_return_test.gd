extends SceneTree
## ambience.gd: back on a planet within the fade of its track, the track stays.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/music_return_test.gd


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var a = load("res://scripts/fx/ambience.gd").new()
	a.tracks_for = func(planet: String) -> Array: return [["t.ogg", 1.0, 0, 1.0]] if planet == "nauvis" else []
	root.add_child(a)
	await process_frame
	a.set_planet("nauvis")
	a._last_track = "t.ogg"
	a._music.stream = AudioStreamGenerator.new()
	a._music.volume_db = -6.0
	a._music.play()
	a._layered.active = true
	a.set_planet("gleba")
	var left: bool = a._music_leaving > 0.0 and a._layered._fade_left > 0.0
	a.set_planet("nauvis")
	var ok: bool = left and a._music_leaving < 0.0 and a._layered._fade_left < 0.0 and is_equal_approx(a._music.volume_db, -6.0)
	print(("PASS" if ok else "FAIL") + ": back within the fade, the track stays (left %s, leaving %s)" % [left, a._music_leaving])
	a._layered.active = false
	quit(0 if ok else 1)
