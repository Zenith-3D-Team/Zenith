extends SceneTree
## Exercise actual glTF import and playback using the repository's two-box skinned fixture.
## No proprietary character pack, displayed window, live server or saved settings required.
const Avatar := preload("res://scripts/player/avatar.gd")
const Models := preload("res://scripts/world/model_library.gd")
const Rig := preload("res://scripts/player/character_gltf.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const TestEnv := preload("res://tests/test_env.gd")

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, reason: String) -> void:
	checks += 1
	if not ok:
		printerr("FAIL ", reason)
		failures += 1


func _write(path: String, doc: Dictionary) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(doc))
	file.close()


func _fixture(dir: String) -> String:
	DirAccess.make_dir_recursive_absolute(dir)
	var src := FileAccess.get_file_as_bytes("res://tests/fixtures/baked_box.glb")
	var end := 20 + src.decode_u32(12)
	var doc: Dictionary = JSON.parse_string(src.slice(20, end).get_string_from_utf8())
	doc.buffers[0].uri = "data:application/octet-stream;base64," + Marshalls.raw_to_base64(src.slice(end + 8))
	var clip: Dictionary = doc.animations[0]
	doc.animations = []
	for key in ["Idle1", "Stride", "Mining"]:
		var action := clip.duplicate(true)
		action.name = key
		doc.animations.append(action)
	var path := dir.path_join("character.gltf")
	_write(path, doc)
	return path


func _configure(dir: String, actions: Dictionary) -> void:
	_write(dir.path_join("pack.json"), {"name": "Rig fixture",
		"animations": {"character": {"actions": actions}}})
	Packs.configure("", [], [], dir, true)
	Packs.wait()


func _playback(rig: Rig) -> void:
	var player := rig._anim_player
	_check(player.current_animation == "Idle1" and is_equal_approx(player.get_playing_speed(), 1.0),
		"missing source for Idle1 retains its default clip and rate, exact key wins over Idle")
	_check(player.has_animation("Idle2") and not player.has_animation("Idle3"),
		"valid secondary idle is available, invalid optional source stays absent")
	if player.has_animation("Idle2"):
		var idle := player.get_animation("Idle2")
		_check(idle != player.get_animation("Stride") and idle.loop_mode == Animation.LOOP_LINEAR,
			"alias has an independent loop, leaving the imported source untouched")
	rig.running = true
	rig.step(0.2, 1.8)
	_check(player.current_animation == "Movement_Forwards", "Walk binds a missing movement clip")
	_check(is_equal_approx(player.get_playing_speed(), 1.25 * player.speed_scale),
		"walk speed composes with the existing movement rate")
	player.advance(0.2)
	var phase := player.current_animation_position
	rig.step(0.01, 0.12)
	_check(phase > 0.0 and is_equal_approx(player.current_animation_position, phase),
		"changing movement speed keeps the clip phase")
	rig.step(0.25, -2.25)
	_check(player.get_playing_speed() < 0.0 and is_equal_approx(player.get_playing_speed(),
		1.25 * player.speed_scale), "reverse motion keeps its sign and multiplier")
	rig.running = false
	rig.mining = true
	rig.step(0.02, 0)
	_check(player.current_animation == "Mining" and is_equal_approx(player.get_playing_speed(),
		0.5 * player.speed_scale), "speed-only mining uses the existing clip")
	rig.dead = true
	rig.step(0.02, 0)
	_check(not player.is_playing(), "death pauses the configured clip")


func _run() -> void:
	TestEnv.isolate("pack-character-test")
	var dir := ProjectSettings.globalize_path("user://character-fixture")
	var path := _fixture(dir)
	_configure(dir, {"Walk": {"clip": "Stride", "speed": 1.25}, "Mining": {"speed": 0.5},
			"Idle": {"clip": "Stride", "speed": 1.5}, "Idle1": {"clip": "Missing", "speed": 2.0},
			"Idle2": {"clip": "Stride"}, "Idle3": {"clip": "Missing"}})
	Models.choices_changed([])
	_check(Rig.is_gltf_character(path), "fixture was recognised as an animated skin")
	_check(Models.source_of("character") == Models.GLTF_SOURCE + path, "pack owns the active character file")
	_check(not Packs.animation_profile(path, "character").is_empty(), "active file carries its manifest")
	var avatar := Avatar.new()
	root.add_child(avatar)
	avatar.set_process(false)
	var rig := avatar._gltf
	_check(rig != null, "resolved character uses the skinned fixture")
	if rig != null:
		_check(not rig.actions_changed(path), "unchanged pack keeps existing rig")
		_playback(rig)
		_configure(dir, {"Idle": {"clip": "Stride", "speed": 0.75}})
		_check(rig.actions_changed(path), "same-path pack change marks the rig for rebuild")
		avatar._process(0.016)
		var updated := avatar._gltf
		_check(updated != null and updated != rig and is_equal_approx(updated._anim_player.get_playing_speed(), 0.75),
			"Avatar reloads Idle shorthand from the same file on a pack change")
		_check(updated != null and not updated._anim_player.has_animation("Movement_Forwards"),
			"reloading drops aliases from the previous manifest")
		_configure(dir, {"Idle": {"clip": "Stride", "speed": 0.75}})
		avatar._process(0.016)
		_check(avatar._gltf == updated, "reloading identical actions preserves playback")
	Packs.pack_animations = false
	var old := Rig.new()
	root.add_child(old)
	_check(old.load_character(path, "", "") and is_equal_approx(old._anim_player.get_playing_speed(), 1.0),
		"disabling animation profiles restores default clip playback")
	old.queue_free()
	Packs.pack_animations = true
	Packs.configure("", [], [])
	Packs.wait()
	var fresh := Rig.new()
	root.add_child(fresh)
	var ok := fresh.load_character(path, "", "")
	_check(ok and not fresh._anim_player.has_animation("Movement_Forwards")
		and is_equal_approx(fresh._anim_player.get_playing_speed(), 1.0),
		"unregistered file gets unmodified playback")
	fresh.queue_free()
	avatar.queue_free()
	await process_frame
	TestEnv.clean()
	print("PACK_CHARACTER checks ", checks, " failures ", failures)
	quit(int(failures > 0))
