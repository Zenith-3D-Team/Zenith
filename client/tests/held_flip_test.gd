extends SceneTree
## H and V on what is held (audit F091): as LuaEntity.flip does (ui_actions.lua engine_flip, measured in the game:
## H turns an east-facing inserter west, V keeps it east). The bridge mirrors first, then turns to the direction.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/held_flip_test.gd

const TestEnv := preload("res://tests/test_env.gd")
var PlayerInput: Script
var Hud: Script

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("PASS: " if ok else "FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("held_flip_test")
	PlayerInput = load("res://scripts/player/player_input.gd")
	Hud = load("res://scripts/ui/hud.gd")
	create_timer(120.0).timeout.connect(func() -> void:
		print("FAIL: timed out (a script error?)")
		quit(1))
	_run.call_deferred()


## Where the thing's own forward (north, before the mirror and the turn) ends up, and its right-hand side.
static func _looks(dir: int, mirrored: bool) -> Array:
	var turn := dir / 16.0 * TAU
	var forward := Vector2(0, -1).rotated(turn)
	var right := Vector2(-1.0 if mirrored else 1.0, 0).rotated(turn)
	return [forward.snappedf(0.001), right.snappedf(0.001)]


func _run() -> void:
	var input = PlayerInput.new()
	input.hud = Hud.new()
	root.add_child(input.hud)  # (show_message uses the tree)
	input.cursor_item = "inserter"
	for dir in [0, 4, 8, 12, 2]:
		for mirrored in [false, true]:
			for vertical in [false, true]:
				input.build_dir = dir
				input.build_mirror = mirrored
				input._flip(vertical)
				# The picture on the ground, flipped: H turns x round, V turns y round.
				var want: Array = _looks(dir, mirrored).map(func(v: Vector2) -> Vector2:
					return (v * (Vector2(1, -1) if vertical else Vector2(-1, 1))).snappedf(0.001))
				var got: Array = _looks(input.build_dir, input.build_mirror)
				check((got[0] as Vector2).is_equal_approx(want[0]) and (got[1] as Vector2).is_equal_approx(want[1]),
					"%s on direction %d%s: direction %d%s" % ["V" if vertical else "H", dir, " mirrored" if mirrored else "",
						input.build_dir, " mirrored" if input.build_mirror else ""])
	input.hud.free()
	input.free()
	TestEnv.clean()
	print("held_flip_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
