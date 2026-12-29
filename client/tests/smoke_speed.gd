extends SceneTree
## What the smoke of 120 machines costs the graphics card, and how it looks: 40 steel furnaces, 40 boilers and 40 steam
## engines, all in Factorio's view (60 x 34 tiles, 1920 x 1080), over grass, sand and snow, drawn into a SubViewport.
## Without a game or models. Needs a real driver (not --headless): run it through window_turn.py or on the second PC.
##   godot --audio-driver Dummy --path client -s res://tests/smoke_speed.gd --log-file <abs> -- --shots-to=<dir> [--smoke-data=old]
## Prints the smoke's own milliseconds a frame (the picture with it less the picture without) and PASS up to LIMIT_MS on a
## GTX 1070, else what to turn: SOURCE_BUDGET in machine_plumes.gd. --night: at midnight, with Factorio's lamp circles over the
## western half; then it also checks that the smoke there has its day back and the rest is dark.

const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const SceneLight := preload("res://scripts/fx/scene_light.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")
const KINDS := [["steel-furnace", "furnace", 2.0], ["boiler", "boiler", 3.0], ["steam-engine", "generator", 3.0]]
const FRAMES := 240
const LIMIT_MS := 3.0
const MAP := 64  # texels of the lamps' map, two tiles each


class Rec extends RefCounted:
	var unit := 0
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}


class Animator extends RefCounted:
	var arm_working := {}


class Chunk extends RefCounted:
	var entities := {}


class World extends RefCounted:
	signal entities_changed(chunk: Vector2i)
	var protos: ProtoDB = ProtoDB.new()
	var entities := {}
	var working := {}
	var chunks := {}
	var animator := Animator.new()

	func working_near(_at: Vector2, _radius: float) -> Array:
		return working.keys()

	func tile_at(_x: int, _y: int) -> int:
		return 0

var _lamp_map: ImageTexture = null


func _initialize() -> void:
	TestEnv.isolate("smoke-speed")
	_run.call_deferred()


func _run() -> void:
	var dir := ""
	var args := OS.get_cmdline_user_args()
	for a in args:
		if a.begins_with("--shots-to="):
			dir = a.get_slice("=", 1)
	var view := SubViewport.new()
	view.size = Vector2i(1920, 1080)
	view.own_world_3d = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	RenderingServer.viewport_set_measure_render_time(view.get_viewport_rid(), true)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 1080.0 / 32.0
	view.add_child(cam)
	cam.look_at_from_position(Vector3(0, 60, 35), Vector3.ZERO)
	cam.current = true
	var grounds: Array[StandardMaterial3D] = []
	for i in 3:
		var ground := MeshInstance3D.new()
		var plane := PlaneMesh.new()
		plane.size = Vector2(24, 60)
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.albedo_color = [Color(0.29, 0.27, 0.06), Color(0.62, 0.52, 0.36), Color(0.80, 0.82, 0.85)][i]
		ground.mesh = plane
		ground.material_override = m
		grounds.append(m)
		ground.position = Vector3(i * 24 - 24, 0, 0)
		view.add_child(ground)
	var w := World.new()
	for k in KINDS.size():
		w.protos.add_entities([[k + 1, KINDS[k][0], KINDS[k][1], -1.0, -1.0, 1.0, 1.0, 100, 100, 100, int(KINDS[k][2]), int(KINDS[k][2])]])
	for i in 120:
		var r := Rec.new()
		r.unit = i + 1
		r.proto_id = i % 3 + 1
		r.pos = Vector2(i % 15 * 4 - 28, i / 15 * 4 - 14)
		w.entities[r.unit] = r
		w.working[r.unit] = 1
		var c := Vector2i((r.pos / 32.0).floor())
		if not w.chunks.has(c):
			w.chunks[c] = Chunk.new()
		(w.chunks[c] as Chunk).entities[r.unit] = r
	var plumes := MachinePlumes.new()
	MachinePlumes.enabled = true
	MachinePlumes._setting_read = true
	MachinePlumes._setting_on = true
	view.add_child(plumes)
	if "--night" in args:
		SceneLight.left = SceneLight.of(PlanetSky.PLANETS["nauvis"], 1.0)
		plumes.night = 1.0
		_lamps_in_the_west()
	# The engines at a quarter load without the bridge's word: the furnaces and boilers at full.
	for i in 280:
		plumes.step(w, Vector2.ZERO, 0.05)
	var with := await _measure(view, plumes, w)
	if dir != "":
		DirAccess.make_dir_recursive_absolute(dir)
		view.get_texture().get_image().save_png(dir.path_join("smoke-%s%s.png" % ["old" if "--smoke-data=old" in args else "new", "-night" if "--night" in args else ""]))
	var puffs: int = plumes._mm.visible_instance_count
	var ok := true
	if "--night" in args and not "--smoke-data=old" in args:
		for m in grounds:
			m.albedo_color = Color.BLACK
		for i in 10:
			await process_frame
		var img := view.get_texture().get_image()
		var west := _brightness(img, Rect2i(200, 100, 640, 880))
		var east := _brightness(img, Rect2i(1080, 100, 640, 880))
		ok = west > 0.05 and west > east * 2.5
		print("smoke_speed: %s: smoke under lamps %.3f bright on the screen, in the dark %.3f (at least 2.5 times)" % ["PASS" if ok else "FAIL", west, east])
	plumes.visible = false
	var without := await _measure(view, plumes, w)
	print("smoke_speed: 120 machines, %s: %d puffs, %.2f ms GPU a frame at 1920x1080 (%.2f with, %.2f without), on %s" % [
		"--smoke-data=old" if "--smoke-data=old" in args else "as Factorio's", puffs, with - without, with, without, RenderingServer.get_video_adapter_name()])
	var ms := with - without
	if "--smoke-data=old" in args:
		print("smoke_speed: for comparison only")
	elif with <= 0.0:
		ok = false
		print("smoke_speed: INVALID: this driver doesn't time the graphics card")
	elif ms <= LIMIT_MS:
		print("smoke_speed: PASS: up to %.1f ms (it counts on the GTX 1070)" % LIMIT_MS)
	else:
		ok = false
		print("smoke_speed: TOO SLOW: over %.1f ms. Lower SOURCE_BUDGET in client/scripts/fx/machine_plumes.gd from %.0f to about %.0f; under 8000 the smoke needs another way" % [
			LIMIT_MS, MachinePlumes.SOURCE_BUDGET, MachinePlumes.SOURCE_BUDGET * LIMIT_MS / ms])
	view.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok else 1)


## Factorio's circles as lamp_lights.gd tells the shaders of them: the whole day back west of the middle, nothing east of it.
func _lamps_in_the_west() -> void:
	var img := Image.create_empty(MAP, MAP, false, Image.FORMAT_RGBAH)
	for y in MAP:
		for x in MAP:
			img.set_pixel(x, y, Color(0.0, 0.0, 0.0, 1.0 if x < MAP / 2 else 0.0))
	var left := SceneLight.left
	_lamp_map = ImageTexture.create_from_image(img)
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_ground", _lamp_map)
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_light_rect", Vector4(-MAP, -MAP, 2.0, 1.0))
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_day", Vector4(left.x, left.y, left.z, 1.4))
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_tint", Vector4(1.0, 1.0, 1.0, 1.0))


## The mean of a part of the picture, 0 to 1 as shown.
func _brightness(img: Image, part: Rect2i) -> float:
	var small := img.get_region(part)
	small.convert(Image.FORMAT_RGB8)
	small.resize(16, 16, Image.INTERPOLATE_TRILINEAR)
	var sum := 0.0
	for y in 16:
		for x in 16:
			sum += small.get_pixel(x, y).get_luminance()
	return sum / 256.0


## The mean GPU time of FRAMES frames, the smoke moving on.
func _measure(view: SubViewport, plumes: MachinePlumes, w: World) -> float:
	var sum := 0.0
	for i in FRAMES + 20:
		plumes.step(w, Vector2.ZERO, 1.0 / 60.0)
		await process_frame
		if i >= 20:
			sum += RenderingServer.viewport_get_measured_render_time_gpu(view.get_viewport_rid())
	return sum / FRAMES
