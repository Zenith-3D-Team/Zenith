extends SceneTree
## Boxes of paint and metal by day, by night and by night under a lamp, drawn by the real shaders into a SubViewport and
## measured: under a lamp's whole light each is as bright as by day (lamp_light.gdshaderinc). And a white and a coloured
## lamp's circle in the map (lamp_ground_splat.gdshader). Needs a real driver (not --headless); no game, no server.
##   godot --audio-driver Dummy --path client -s res://tests/lamp_boxes_shots.gd --log-file <abs> -- --shots-to=<dir>
## The window itself shows nothing: keep it minimized and unfocusable.

const Looks := preload("res://scripts/world/looks.gd")
const PlanetSky := preload("res://scripts/world/sky.gd")
const PlainLit := preload("res://scripts/world/plain_lit.gd")

const NIGHT := Vector3(0.051, 0.068, 0.172)  # what Nauvis' midnight leaves (look_luts.gd)
## name -> [colour, roughness, metal]
const BOXES := {
	"white": [Color(0.7, 0.7, 0.7), 0.8, 0.0], "orange": [Color(0.8, 0.45, 0.2), 0.8, 0.0],
	"half metal": [Color(0.7, 0.7, 0.7), 0.6, 0.5], "metal": [Color(0.7, 0.7, 0.7), 0.6, 0.9],
}

var LampLights: GDScript = null  # needs the autoloads, which come after this script
var _view: SubViewport
var _fails := 0


func _check(ok: bool, what: String) -> void:
	print("ok: " if ok else "FAIL: ", what)
	if not ok:
		_fails += 1


func _initialize() -> void:
	LampLights = load("res://scripts/world/lamp_lights.gd")
	_run.call_deferred()


func _run() -> void:
	var dir := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			dir = a.get_slice("=", 1)
	if dir != "":
		DirAccess.make_dir_recursive_absolute(dir)
	_view = SubViewport.new()
	_view.size = Vector2i(800, 300)
	_view.own_world_3d = true
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_view)
	var env := Environment.new()
	env.sky = Sky.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	var holder := WorldEnvironment.new()
	holder.environment = env
	_view.add_child(holder)
	var sky := PlanetSky.new()
	_view.add_child(sky)
	env.sky.sky_material = sky.sky_material
	var sun := DirectionalLight3D.new()
	_view.add_child(sun)
	var cam := Camera3D.new()
	_view.add_child(cam)
	cam.look_at_from_position(Vector3(0.0, 7.0, 6.3), Vector3.ZERO)
	cam.current = true
	var looks := Looks.new()
	_view.add_child(looks)
	looks.attach(env, sun)
	looks.use("factorio", true)
	var x := -4.5
	for name: String in BOXES:
		var box := MeshInstance3D.new()
		box.mesh = BoxMesh.new()
		(box.mesh as BoxMesh).size = Vector3(1.8, 1.0, 1.8)
		box.position = Vector3(x, 0.0, 0.0)
		box.material_override = PlainLit.make(BOXES[name][0], BOXES[name][1], BOXES[name][2])
		_view.add_child(box)
		x += 3.0
	var noon := Looks.plain_noon(Looks.FACTORIO)
	var shots := {}
	for shot: String in ["day", "night", "lamp", "red lamp"]:
		var gain := Vector3.ONE if shot == "day" else NIGHT
		sky.table_light = {"noon_sun": noon.x, "noon_ambient": noon.y, "gain": gain}
		sky.clouds_on = false
		sky.apply(env, sun, 0.0 if shot == "day" else 0.5, 0.0 if shot == "day" else 1.0, 0.0, false)
		looks.apply(0.0 if shot == "day" else 0.5, 0.0 if shot == "day" else 1.0, "nauvis", false, sky.state)
		env.adjustment_enabled = false  # the shaders alone, without the lookup and the player's sliders
		_lamp(shot)
		for i in 8:
			await process_frame
			RenderingServer.force_draw(false)
		var img := _view.get_texture().get_image()
		shots[shot] = img
		if dir != "":
			img.save_png(dir.path_join("lamp-boxes-%s.png" % shot.replace(" ", "-")))
	x = -4.5
	for name: String in BOXES:
		for part: String in ["top", "side"]:
			var at := Vector2i(cam.unproject_position(Vector3(x, 0.5, 0.0) if part == "top" else Vector3(x, 0.0, 0.9)))
			var day := _light(shots["day"], at)
			var dark := _light(shots["night"], at)
			var lamp := _light(shots["lamp"], at)
			var red := _light(shots["red lamp"], at)
			print("%s, %s: day %s, night %s, under a white lamp %s, a red one %s" % [name, part, day, dark, lamp, red])
			_check(day.y > 0.005 and dark.y < day.y * 0.15, "%s, %s: a day and a night to compare" % [name, part])
			_check(absf(lamp.x / day.x - 1.0) < 0.12 and absf(lamp.y / day.y - 1.0) < 0.12 and absf(lamp.z / day.z - 1.0) < 0.12,
				"%s, %s: %.2f of its day's light under a lamp" % [name, part, lamp.y / day.y])
			_check(absf(red.x / day.x - 1.0) < 0.12 and red.y < dark.y * 1.2, "%s, %s: red under a red lamp, not tinted by the white ones' colour" % [name, part])
		x += 3.0
	await _circles()
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_tint", Vector4(1.0, 1.0, 1.0, 0.0))
	print("lamp_boxes_shots: ", "PASS" if _fails == 0 else "FAIL (%d)" % _fails)
	_view.queue_free()
	await process_frame
	load("res://scripts/world/job_pool.gd").quit()
	quit(1 if _fails > 0 else 0)


## The mean of a few pixels, linear.
static func _light(img: Image, at: Vector2i) -> Vector3:
	var out := Vector3.ZERO
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			var c := img.get_pixel(clampi(at.x + dx, 0, img.get_width() - 1), clampi(at.y + dy, 0, img.get_height() - 1)).srgb_to_linear()
			out += Vector3(c.r, c.g, c.b) / 25.0
	return out


## The circles' map as lamp_lights.gd would set it: all of the day from white lamps, or red's alone from a red one.
func _lamp(shot: String) -> void:
	var img := Image.create(4, 4, false, Image.FORMAT_RGBAF)
	img.fill(Color(0.0, 0.0, 0.0, 1.0) if shot == "lamp" else Color(1.0, 0.0, 0.0, 0.0))
	var lit := shot.ends_with("lamp")
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_ground", ImageTexture.create_from_image(img))
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_light_rect", Vector4(-64.0, -64.0, 32.0, 1.0 if lit else 0.0))
	# White lamps' tint: white for the white lamp's shot; for the red one's a green that must not reach it.
	RenderingServer.global_shader_parameter_set(&"f3d_lamp_tint", Vector4(1.0, 1.0, 1.0, 1.0) if shot == "lamp" else Vector4(0.0, 1.0, 0.0, 1.0))


## A white lamp's circle and a blue one's, drawn beside each other as lamp_lights.gd draws them.
func _circles() -> void:
	var map := SubViewport.new()
	map.disable_3d = true
	map.transparent_bg = true
	map.use_hdr_2d = true
	map.size = Vector2i(64, 32)
	map.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(map)
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/lamp_ground_splat.gdshader")
	mat.set_shader_parameter("light_picture", LampLights.light_picture())
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_custom_data = true
	mm.mesh = quad
	mm.instance_count = 3
	# Two white ones on one spot, which add up, and a blue one: rows as light_look_lut.cpp pack_lamp_ground() writes them.
	mm.buffer = PackedFloat32Array([
		12.0, 0.0, 0.0, 16.0, 0.0, 12.0, 0.0, 16.0, 0.0, 0.0, 0.0, 0.4,
		12.0, 0.0, 0.0, 16.0, 0.0, 12.0, 0.0, 16.0, 0.0, 0.0, 0.0, 0.4,
		12.0, 0.0, 0.0, 48.0, 0.0, 12.0, 0.0, 16.0, 0.1, 0.2, 0.9, 0.0])
	var splats := MultiMeshInstance2D.new()
	splats.multimesh = mm
	splats.material = mat
	map.add_child(splats)
	for i in 4:
		await process_frame
		RenderingServer.force_draw(false)
	var img := map.get_texture().get_image()
	var white := img.get_pixel(16, 16)
	var blue := img.get_pixel(48, 16)
	print("circles: white %s, blue %s" % [white, blue])
	_check(absf(white.a - 0.8) < 0.05 and white.r < 0.01 and white.b < 0.01, "two white lamps add up, in the map's alpha alone")
	_check(absf(blue.b - 0.9) < 0.05 and absf(blue.g - 0.2) < 0.03 and blue.a < 0.01, "a blue lamp's circle is in the colour, and no white one")
	map.queue_free()
