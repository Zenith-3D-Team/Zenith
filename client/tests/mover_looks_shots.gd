extends SceneTree
## Pictures of how movers look with no game or server: cars, tanks and spidertrons bare and painted, Factorio's health and
## shield bars, burning, slowed and acid-splashed biters, drawn into a SubViewport. Needs a real driver (not --headless).
##   godot --audio-driver Dummy --path client -s res://tests/mover_looks_shots.gd --log-file <abs> -- --shots-to=<dir>
## The window itself shows nothing: keep it minimized and unfocusable (an override.cfg in client/).

const TestEnv := preload("res://tests/test_env.gd")
const VIEWS := {
	"factorio": [Vector3(0.0, 26.0, 26.0), Vector3(0.0, 0.0, 0.5), 32.0],
	"low": [Vector3(-9.0, 5.0, 15.0), Vector3(-3.0, 0.5, 0.0), 42.0],
	"spider": [Vector3(9.0, 5.0, 9.0), Vector3(9.0, 1.5, 0.0), 42.0],
	"biters": [Vector3(0.0, 5.0, 14.0), Vector3(0.0, 0.4, 7.0), 42.0],
}

var _dir := ""


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			_dir = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("mover-looks-shots")
	_run.call_deferred()


func _run() -> void:
	var view := SubViewport.new()
	view.size = Vector2i(1600, 900)
	view.own_world_3d = true
	view.msaa_3d = Viewport.MSAA_4X
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.55, 0.65, 0.78)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.62, 0.70, 0.85)
	env.ambient_light_energy = 0.45
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var holder := WorldEnvironment.new()
	holder.environment = env
	view.add_child(holder)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50.0, -40.0, 0.0)
	sun.light_energy = 1.5
	sun.shadow_enabled = true
	view.add_child(sun)
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(80.0, 80.0)
	ground.mesh = plane
	var grass := StandardMaterial3D.new()
	grass.albedo_color = Color(0.27, 0.27, 0.08)
	ground.material_override = grass
	view.add_child(ground)
	var cam := Camera3D.new()
	view.add_child(cam)
	cam.current = true

	var ModelLibrary: GDScript = load("res://scripts/world/model_library.gd")
	var protos = load("res://scripts/world/protos.gd").new()
	protos.add_entities([
		[1, "medium-biter", "unit", -0.7, -1.5, 0.7, 0.3, 1, 1, 1, 1, 1],
		[2, "car", "car", -0.7, -1.0, 0.7, 1.0, 1, 1, 1, 1, 2],
		[3, "tank", "car", -0.9, -1.3, 0.9, 1.3, 1, 1, 1, 2, 3],
		[4, "spidertron", "spider-vehicle", -1.0, -1.0, 1.0, 1.0, 1, 1, 1, 2, 2],
		[5, "behemoth-biter", "unit", -0.7, -1.5, 0.7, 0.3, 1, 1, 1, 1, 1]])
	var world = load("res://scripts/world/world.gd").new()
	world.protos = protos
	var movers = load("res://scripts/world/movers.gd").new()
	movers.protos = protos
	view.add_child(movers)
	var combat = load("res://scripts/world/combat.gd").new()
	combat.world = world
	combat.movers = movers
	view.add_child(combat)
	var weapons = load("res://scripts/fx/weapon_fx.gd").new()
	weapons.data = JSON.parse_string(FileAccess.get_file_as_string("res://data/weapon_fx.json"))
	weapons.sprites = load("res://scripts/fx/sprite_fx.gd").new()
	combat.stickers.weapons = weapons
	# A row of cars, tanks and spidertrons: bare, red, blue, the last two at 45 degrees; below them the biters.
	var list := []
	var hurt := []
	var paint := []
	var colours := [[-1, 0], [0xFF331A, 255], [0x1A4DFF, 255]]
	for i in 3:
		for row: Array in [[100, 2, -11.0 + 3.0 * i, -4.0], [110, 3, -11.0 + 4.0 * i, 1.0], [120, 4, 4.0 + 6.5 * i, -2.0]]:
			var unit: int = row[0] + i
			list.append([unit, row[1], int(row[2] * 256.0), int(row[3] * 256.0), 125 * i])
			hurt.append_array([unit, [250, 500, 900][i]])
			paint.append_array([unit] + (colours[i] if row[1] != 4 or i > 0 else [0xFF8000, 128]))
	for i in 8:
		list.append([130 + i, 1 if i < 4 else 5, int((-7.0 + 2.0 * i) * 256.0), 7 * 256, 125 * i])
	var stuck := []
	for i in 4:
		for unit: int in [130 + i, 134 + i]:
			if i > 0:
				stuck.append_array([unit, ["", "fire-sticker", "slowdown-sticker", "acid-sticker-medium"][i], 100000])
	var tick := 1000
	var ok := true
	movers.handle_colors({"t": "vc", "l": paint})
	var until := Time.get_ticks_msec() + 25000
	var calm := 0
	while calm < 60 and Time.get_ticks_msec() < until:
		tick += 1
		movers.handle({"t": "mv", "k": tick, "p": 1, "part": 1, "parts": 1, "l": list})
		combat.handle_health({"t": "hp", "k": tick, "part": 1, "parts": 1, "l": hurt, "s": [110, 820, 121, 400]})
		combat.stickers.handle({"t": "sk", "k": tick, "l": stuck})
		ModelLibrary.poll()
		await process_frame
		RenderingServer.force_draw(false)
		calm = calm + 1 if movers.waiting() == 0 and combat.stickers._jobs.is_empty() else 0
	print("settled: calm ", calm)
	for name: String in VIEWS:
		var v: Array = VIEWS[name]
		cam.fov = v[2]
		cam.look_at_from_position(v[0], v[1])
		for i in 6:
			await process_frame
			RenderingServer.force_draw(false)
		var img := view.get_texture().get_image()
		ok = img != null and img.save_png(_dir.path_join("movers-%s.png" % name)) == OK and ok
	print("mover_looks_shots: ", "PASS" if ok and calm >= 60 else "FAIL")
	world.free()
	weapons.sprites.free()
	weapons.free()
	view.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	TestEnv.clean()
	quit(0 if ok and calm >= 60 else 1)
