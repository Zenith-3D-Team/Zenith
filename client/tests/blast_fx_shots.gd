extends SceneTree
## Pictures of blasts with no game or server, drawn into a SubViewport from the player's install: an atomic bomb's wave from
## above and low, grenades, a dying biter, an assembler and a tree. Needs a real driver (not --headless); the window itself shows
## nothing. Also prints the frame times while the wave runs.
##   godot --audio-driver Dummy --path client -s res://tests/blast_fx_shots.gd --log-file <abs> -- --shots-to=<dir> [--blast-fx=old]

const SpriteFx := preload("res://scripts/fx/sprite_fx.gd")
const WeaponFx := preload("res://scripts/fx/weapon_fx.gd")
const TestEnv := preload("res://tests/test_env.gd")

## name -> [camera, looks at, what goes off, frames after it to picture]
const SCENES := {
	"bomb": [Vector3(0, 42, 35), Vector3.ZERO, ["nuke-explosion"], [20, 50, 80, 130]],
	"bomb-low": [Vector3(0, 7, 45), Vector3(0, 3, 0), ["nuke-explosion"], [50, 80]],
	"grenade": [Vector3(0, 12, 10), Vector3.ZERO, ["grenade-explosion"], [8, 20]],
	"dead": [Vector3(0, 12, 10), Vector3.ZERO, ["medium-biter-die", "assembling-machine-1-explosion", "tree-01"], [6, 20, 90]],
}
var _dir := ""


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots-to="):
			_dir = a.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(_dir)
	TestEnv.isolate("blast-fx-shots")
	_run.call_deferred()


func _run() -> void:
	var view := SubViewport.new()
	view.size = Vector2i(1920, 1080)
	view.own_world_3d = true
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(view)
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(400, 400)
	var grass := StandardMaterial3D.new()
	grass.albedo_color = Color8(82, 70, 15)
	grass.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	plane.material = grass
	ground.mesh = plane
	view.add_child(ground)
	var cam := Camera3D.new()
	cam.fov = 35.0
	view.add_child(cam)
	var sprites := SpriteFx.new()
	view.add_child(sprites)
	var fx := WeaponFx.new()
	fx.sprites = sprites
	view.add_child(fx)
	await process_frame
	var ok := true
	for name: String in SCENES:
		var scene: Array = SCENES[name]
		cam.position = scene[0]
		cam.look_at(scene[1])
		fx.prewarm(scene[2])
		for i in 600:
			if fx.pools_pending() == 0:
				break
			await process_frame
		var x := -5.0 if scene[2].size() > 1 else 0.0
		for what: String in scene[2]:
			fx.explode(what, Vector3(x, 0, 0))
			fx.bits(what, "die", Vector3(x, 0, 0))
			x += 5.0
		var frames: Array = scene[3]
		var times: Array = []
		for i in int(frames.back()) + 1:
			var t0 := Time.get_ticks_usec()
			await process_frame
			times.append((Time.get_ticks_usec() - t0) / 1000.0)
			if i in frames:
				ok = view.get_texture().get_image().save_png(_dir.path_join("%s-%d%s.png" % [name, i, "-old" if WeaponFx.blast_old else ""])) == OK and ok
		times.sort()
		print("blast_fx_shots: %s, %d cards at the end, frame ms median %.1f, worst %.1f" % [name, sprites.count(), times[times.size() / 2], times.back()])
		sprites.clear()
		fx.reset()
	print("FAILS: %d" % (0 if ok else 1))
	quit(0 if ok else 1)
