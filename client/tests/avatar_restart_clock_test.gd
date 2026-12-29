extends SceneTree
## Audit F022: after a new welcome (snap_to) from a server that came back on an older save, the character's clock
## starts anew, so it is drawn between the new `me`s instead of stepping from message to message until the game
## passes the old tick. Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/avatar_restart_clock_test.gd

const Avatar := preload("res://scripts/player/avatar.gd")

var fails := 0


func check(cond: bool, msg: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	process_frame.connect(_run, CONNECT_ONE_SHOT)


## `me` every 2 ticks from tick `k`, a quarter tile apart going north, two frames after each; how many frames of the
## second half the character drawn between them (drawn_speed) stood still.
func _walk(avatar, k: int, messages: int) -> int:
	var still := 0
	for i in messages:
		avatar.update_from({"t": "me", "u": 1, "k": k + 2 * i, "x": 0, "y": -64 * i, "w": 1})
		for f in 2:
			avatar._clock.advance(1.0 / 60.0)
			if i >= messages / 2 and is_zero_approx(avatar.drawn_speed()):
				still += 1
	return still


func _run() -> void:
	var avatar = Avatar.new()
	root.add_child(avatar)
	avatar.set_process(false)
	var before := _walk(avatar, 100000, 60)
	check(before == 0, "walking before: it moves every frame (%d of 60 still)" % before)
	avatar.snap_to(Vector2.ZERO)  # (main.gd _on_welcome)
	var after := _walk(avatar, 500, 60)
	var newest := 500 + 2 * 59
	var tick: int = avatar.drawn_tick()
	check(tick >= 500 and tick <= newest, "after the older save: drawn tick %d among the new ticks 500..%d" % [tick, newest])
	check(after == 0, "after the older save: it moves every frame (%d of 60 still)" % after)
	avatar.free()
	print("AVATAR RESTART CLOCK FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
