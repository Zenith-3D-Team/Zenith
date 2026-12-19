extends Node
## Regression checks for ported add-on performance opts and switches:
##   1) Lazy add-on host hooks & events (--addon-lazy-hooks=off)
##   2) Look pass pre-AA gating (--look-pre-aa=auto|on|off|old)
##   3) Gleba anim_parts pre-cutting in AddonCreatures.precut()
##
## Run via scene: godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/megabase_addons_test.tscn

const AddonHost := preload("res://scripts/addons/addon_host.gd")
const AddonApi := preload("res://scripts/addons/addon_api.gd")
const AddonCreatures := preload("res://scripts/addons/addon_creatures.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const CreaturesScript := preload("res://scripts/world/creatures.gd")
const WeaponFxScript := preload("res://scripts/fx/weapon_fx.gd")
const SpriteFxScript := preload("res://scripts/fx/sprite_fx.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Looks := preload("res://scripts/world/looks.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


class FakeUiModel extends RefCounted:
	signal trains_changed
	signal rocket_launched(silo: int, at: Vector2, surface: String)
	signal platform_state_changed(platform: int, state: String, old_state: String, location: String)
	signal players_changed
	signal inventory_changed
	signal guns_changed
	var trains := {}
	var players := []
	var guns := []
	var selected_gun := 1
	var guns_vehicle := 0

	func knows_slots(_slot: String) -> bool:
		return false


class FakeHud extends Node:
	var ui := FakeUiHolder.new()


class FakeUiHolder extends RefCounted:
	var model := FakeUiModel.new()


class FakeFx extends Node:
	var on_damaged_hook := Callable()
	var weapons: Node = null


class FakeMovers extends Node:
	var creatures: Node = null


class FakeMain extends Node:
	var movers: Node = null
	var fx: Node = null
	var hud: Node = null
	var world: Node = null


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	print("--- Running megabase_addons_test ---")
	TestEnv.isolate("megabase-addons-test")
	Settings.use_file("user://megabase_addons_test.cfg")
	_test_lazy_hooks()
	_test_look_pre_aa()
	_test_gleba_precut()
	Switches.reset_cache()
	await get_tree().process_frame
	TestEnv.clean()
	print("megabase_addons_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _test_lazy_hooks() -> void:
	Switches.set_test_args(PackedStringArray())
	var fake := FakeMain.new()
	add_child(fake)
	var cr := CreaturesScript.new()
	var movers := FakeMovers.new()
	movers.creatures = cr
	fake.movers = movers
	fake.add_child(movers)
	fake.add_child(cr)

	var sprites := SpriteFxScript.new()
	var weapons := WeaponFxScript.new()
	weapons.sprites = sprites
	var fx := FakeFx.new()
	fx.weapons = weapons
	fake.fx = fx
	fake.add_child(sprites)
	fake.add_child(weapons)
	fake.add_child(fx)
	fake.hud = FakeHud.new()
	fake.add_child(fake.hud)

	var host := AddonHost.new()
	host.autoload = false
	host.main = fake
	add_child(host)

	# No add-on connected: all hooks & fight event processing stay OFF.
	host.game_started()
	check(not cr.on_died_hook.is_valid()
		and not fx.on_damaged_hook.is_valid()
		and not weapons.on_stream_hook.is_valid()
		and not weapons.on_ground_hook.is_valid(),
		"lazy hooks: creature/weapon hooks stay uninstalled when no add-on listens")
	check(not Bridge.message_received.is_connected(host.events._on_message)
		and not host.events.is_processing(),
		"lazy hooks: events Bridge listener and _process stay off when no add-on listens")
	Bridge.message_received.emit({"t": "en", "l": [11, 2560, 1280]})
	Bridge.message_received.emit({"t": "tf", "u": 12, "x": 2560, "y": 1280})
	check(host.events._fights.is_empty() and host.events.recent(10.0).is_empty(),
		"lazy hooks: en/tf packets skipped when no add-on listens")

	# Connecting to fight_started turns on en/tf + _process synchronously; disconnecting turns off.
	var seen_fights: Array = []
	var fight_cb := func(at: Vector3, _sz: int) -> void: seen_fights.append(at)
	host.events.fight_started.connect(fight_cb)
	check(Bridge.message_received.is_connected(host.events._on_message) and host.events.is_processing(),
		"lazy hooks: connecting fight_started attaches Bridge listener and _process")
	Bridge.message_received.emit({"t": "en", "l": [11, 2560, 1280]})
	check(seen_fights.size() == 1 and host.events._fights.size() == 1,
		"lazy hooks: fight_started receives en packet once connected")
	host.events.fight_started.disconnect(fight_cb)
	host.events.refresh()
	check(not Bridge.message_received.is_connected(host.events._on_message)
		and not host.events.is_processing() and host.events._fights.is_empty(),
		"lazy hooks: disconnecting fight_started detaches Bridge listener, _process, and clears _fights")

	# Connecting an add-on's creatures.died installs ONLY on_died_hook on host sync.
	var dummy_addon := Node.new()
	var api = AddonApi.new()
	api._setup(host, {"id": "lazy-probe", "name": "Lazy Probe", "version": "1.0", "dir": "res://"})
	var entry := {"id": "lazy-probe", "name": "Lazy Probe", "version": "1.0", "ok": true, "object": api, "node": dummy_addon}
	host.addons.append(entry)
	var die_cb := func(_info: Dictionary) -> void: pass
	api.creatures.died.connect(die_cb)
	host._process(0.016)
	check(cr.on_died_hook.is_valid()
		and not fx.on_damaged_hook.is_valid()
		and not weapons.on_stream_hook.is_valid()
		and not weapons.on_ground_hook.is_valid(),
		"lazy hooks: connecting died installs only on_died_hook")
	api.creatures.died.disconnect(die_cb)
	host._process(0.016)
	check(not cr.on_died_hook.is_valid(),
		"lazy hooks: disconnecting died removes on_died_hook")

	# Stopping an add-on while in-game tears down its listeners and drops idle hooks.
	api.creatures.died.connect(die_cb)
	host._process(0.016)
	check(cr.on_died_hook.is_valid(), "lazy hooks: on_died_hook active before stop")
	host.stop(entry)
	check(not cr.on_died_hook.is_valid(), "lazy hooks: host.stop refreshes and drops idle on_died_hook")
	host.addons.clear()

	# Fallback --addon-lazy-hooks=off installs all hooks eagerly as before.
	host.game_ended()
	Switches.set_test_args(PackedStringArray(["--addon-lazy-hooks=off"]))
	host.game_started()
	check(cr.on_died_hook.is_valid()
		and fx.on_damaged_hook.is_valid()
		and weapons.on_stream_hook.is_valid()
		and weapons.on_ground_hook.is_valid()
		and Bridge.message_received.is_connected(host.events._on_message)
		and host.events.is_processing(),
		"lazy hooks: --addon-lazy-hooks=off restores eager hooks and events listeners")
	host.game_ended()
	Switches.set_test_args(PackedStringArray())
	host.queue_free()
	fake.queue_free()


func _test_look_pre_aa() -> void:
	var inc_src := FileAccess.get_file_as_string("res://shaders/look_pass.gdshaderinc")
	check(inc_src.contains("uniform float look_pre_aa_old")
		and inc_src.contains("look_fsr2 > 0.5 || look_pre_aa < 0.9"),
		"look_pass.gdshaderinc declares look_pre_aa_old and skips AA_STEPS under FSR2/DLSS/SMAA")

	var probe_shader := Shader.new()
	probe_shader.code = "shader_type spatial;\n#include \"res://shaders/look_pass.gdshaderinc\"\nvoid fragment() {\n\tALBEDO = scene_color(SCREEN_UV);\n}\n"
	var probe_id := "test_pre_aa_probe/look"
	var look_before := str(Settings.get_value("graphics", "look"))
	Looks.register(probe_id, {"name": "Pre-AA Probe", "passes": [{"shader": probe_shader}]}, "test_pre_aa_probe")

	var vp := SubViewport.new()
	add_child(vp)
	var look_env := Environment.new()
	var look_sun := DirectionalLight3D.new()
	var shadows := SunShadows.new()
	var game_looks := Looks.new()
	vp.add_child(look_sun)
	vp.add_child(shadows)
	vp.add_child(game_looks)
	game_looks.shadows = shadows
	game_looks.attach(look_env, look_sun)

	Switches.set_test_args(PackedStringArray())
	game_looks.use(probe_id, true)
	check(game_looks._pass_nodes.size() == 1, "look_pre_aa probe pass created")
	var mat := (game_looks._pass_nodes[0] as MeshInstance3D).material_override as ShaderMaterial
	check(mat != null, "look_pre_aa probe ShaderMaterial present")
	if mat != null:
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.use_taa = false

		# Default (auto): FXAA enables pre-AA (1.0, old=0), SMAA gives 0.75 (skipped by shader <0.9), FSR2 gives 0.0.
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		game_looks.sync_pre_aa(vp)
		check(is_equal_approx(float(mat.get_shader_parameter("look_pre_aa")), 1.0)
			and is_zero_approx(float(mat.get_shader_parameter("look_pre_aa_old")))
			and is_zero_approx(float(mat.get_shader_parameter("look_fsr2"))),
			"look_pre_aa auto + FXAA sets look_pre_aa=1.0, look_pre_aa_old=0.0")

		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
		game_looks.sync_pre_aa(vp)
		check(is_equal_approx(float(mat.get_shader_parameter("look_pre_aa")), 0.75)
			and is_zero_approx(float(mat.get_shader_parameter("look_pre_aa_old"))),
			"look_pre_aa auto + SMAA sets look_pre_aa=0.75, look_pre_aa_old=0.0 (shader skips <0.9)")

		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
		game_looks.sync_pre_aa(vp)
		check(is_zero_approx(float(mat.get_shader_parameter("look_pre_aa")))
			and is_zero_approx(float(mat.get_shader_parameter("look_pre_aa_old")))
			and is_equal_approx(float(mat.get_shader_parameter("look_fsr2")), 1.0),
			"look_pre_aa auto + FSR2 sets look_pre_aa=0.0, look_fsr2=1.0")

		# --look-pre-aa=old restores pre-AA under SMAA (look_pre_aa_old=1.0).
		Switches.set_test_args(PackedStringArray(["--look-pre-aa=old"]))
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
		game_looks.sync_pre_aa(vp)
		check(is_equal_approx(float(mat.get_shader_parameter("look_pre_aa")), 0.75)
			and is_equal_approx(float(mat.get_shader_parameter("look_pre_aa_old")), 1.0),
			"look_pre_aa=old + SMAA sets look_pre_aa=0.75, look_pre_aa_old=1.0")

		# --look-pre-aa=off forces look_pre_aa=0.0 even under FXAA.
		Switches.set_test_args(PackedStringArray(["--look-pre-aa=off"]))
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		game_looks.sync_pre_aa(vp)
		check(is_zero_approx(float(mat.get_shader_parameter("look_pre_aa")))
			and is_zero_approx(float(mat.get_shader_parameter("look_pre_aa_old"))),
			"look_pre_aa=off + FXAA sets look_pre_aa=0.0, look_pre_aa_old=0.0")

		# --look-pre-aa=on forces pre-AA on (1.0, old=1.0) even under FSR2.
		Switches.set_test_args(PackedStringArray(["--look-pre-aa=on"]))
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
		game_looks.sync_pre_aa(vp)
		check(is_equal_approx(float(mat.get_shader_parameter("look_pre_aa")), 1.0)
			and is_equal_approx(float(mat.get_shader_parameter("look_pre_aa_old")), 1.0),
			"look_pre_aa=on + FSR2 sets look_pre_aa=1.0, look_pre_aa_old=1.0")

	Switches.set_test_args(PackedStringArray())
	Looks.remove_owner("test_pre_aa_probe")
	Settings.set_value("graphics", "look", look_before)
	remove_child(vp)
	vp.free()


func _test_gleba_precut() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("CreatureMeshSliceNative"):
		print("megabase_addons_test: CreatureMeshSliceNative not built, gleba precut skipped")
		return
	var host := AddonHost.new()
	host.autoload = false
	add_child(host)
	var api = AddonApi.new()
	api._setup(host, {"id": "gleba-precut-probe", "name": "Probe", "version": "1.0", "dir": "res://"})
	var checked := 0
	for proto: String in ["big-strafer-pentapod", "big-stomper-pentapod"]:
		var m := ModelLibrary.mesh_for(proto)
		if m == null or ModelLibrary.parts_for(proto).is_empty():
			continue
		checked += 1
		var done := false
		for _i in 240:
			JobPool.pump(0)
			if api.creatures.precut(proto, 0):
				done = true
				break
			OS.delay_msec(5)
		var key := "%s:anim_parts" % proto
		var rec: Variant = AddonCreatures._leg_cache.get(key)
		var parts_out: Array = api.creatures.make_ragdoll_part_nodes(proto)
		check(done and rec is Dictionary and (rec as Dictionary).has("parts") and not parts_out.is_empty(),
			"gleba precut: %s pre-cuts anim_parts into cache (%d parts)" % [proto, parts_out.size()])
		for p_obj in parts_out:
			var n: Variant = (p_obj as Dictionary).get("node")
			if n is Node:
				(n as Node).queue_free()
	check(checked > 0, "gleba precut: at least one Gleba pentapod model with anim_parts tested")
	api._teardown()
	api._let_go()
	host.queue_free()
