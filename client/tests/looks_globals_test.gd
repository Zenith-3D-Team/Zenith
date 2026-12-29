extends SceneTree
## The light's shader globals apply() puts each frame are told to the renderer only when they changed.
##   godot --headless --audio-driver Dummy --path client -s res://tests/looks_globals_test.gd

const Looks := preload("res://scripts/world/looks.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0
var _passes := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		_passes += 1
	else:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("looks-globals-test")
	await process_frame
	var env := Environment.new()
	var sun := DirectionalLight3D.new()
	root.add_child(sun)
	var looks := Looks.new()
	root.add_child(looks)
	looks.attach(env, sun)
	# apply() scales the light it finds, which sky.gd puts anew before every call: so is it here.
	var ambient := env.ambient_light_energy
	var tint := env.ambient_light_color
	var stand := func() -> void:
		sun.light_energy = 1.0
		env.ambient_light_energy = ambient
		env.ambient_light_color = tint
		looks.apply(0.0, 0.0, "nauvis", false)
	stand.call()
	var told := Looks.told_count
	for i in 10:
		stand.call()
	_check(Looks.told_count == told, "a light that stands tells nothing again (%d more)" % (Looks.told_count - told))
	Looks._tell(&"f3d_look_model_fill", 7.0)
	told = Looks.told_count
	stand.call()
	_check(Looks.told_count == told + 1, "a value that differs is told, and only it (%d)" % (Looks.told_count - told))
	Looks.forget_told()
	told = Looks.told_count
	stand.call()
	_check(Looks.told_count >= told + 6, "after forget_told all are told again")
	for n: Node in [looks, sun]:
		n.free()
	print("LOOKS_GLOBALS_TEST: %d passed, %d failed" % [_passes, _fails])
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(1 if _fails > 0 else 0)
