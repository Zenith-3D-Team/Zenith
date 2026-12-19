extends SceneTree
## Verifies Vasillo's rigged glTF character (character.glb, armor overlay, pickaxe, pistol,
## animations, color masks, CharacterPoints frames, ModelLibrary preview safety, and legacy fallback).
##   godot --headless --audio-driver Dummy --path client -s res://tests/character_gltf_test.gd

const AvatarScript := preload("res://scripts/player/avatar.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const CharacterPoints := preload("res://scripts/player/character_points.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const TestEnv := preload("res://tests/test_env.gd")
const AddonSources := preload("res://tests/addon_sources.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")

var fails := 0
var passes := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _extract_character_pack(dest_root: String) -> String:
	var zip_path := Paths.repo_dir().path_join("models/Zenith.zip")
	if not FileAccess.file_exists(zip_path):
		zip_path = AddonSources.main_checkout().path_join("models/Zenith.zip")  # a worktree: the main checkout's
	if not FileAccess.file_exists(zip_path):
		return ""
	var zr := ZIPReader.new()
	if zr.open(zip_path) != OK:
		return ""
	var pack_dir := dest_root.path_join("ZenithCharTest")
	var char_dir := pack_dir.path_join("character")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(char_dir))
	var files := zr.get_files()
	var wanted := ["pack.json", "character/character.glb", "character/character-pickaxe.glb",
		"character/character-pistol.glb", "character/char_level_0_Mask.png", "character/level_1_mask.png"]
	for extra in ["armour_mask", "light_mask", "power_mask", "power_base", "power_suit_mask", "power_suit_base"]:
		var path := "character/%s.png" % extra
		if files.has(path):
			wanted.append(path)
	if files.has("character/Armour_Mask.webp"):
		wanted.append("character/Armour_Mask.webp")
	var found := 0
	for wf in wanted:
		if not files.has(wf):
			continue
		var bytes := zr.read_file(wf)
		var out_path := pack_dir.path_join(wf)
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		if f != null:
			f.store_buffer(bytes)
			f.close()
			found += 1
	zr.close()
	return pack_dir if found == wanted.size() else ""


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	TestEnv.isolate("character-gltf-test")
	var models_root := "user://test-models"
	# On by default (owner: new features on in 0.3.2): a new settings file leaves the Zenith pack's engineer enabled.
	var dis: Variant = Settings.DEFAULTS["model_packs"]["disabled"]
	check(dis is Dictionary and not (dis as Dictionary).get(ModelPacks.BUNDLED_ID, []).has("character"),
		"a new settings file has the Zenith pack's character enabled")
	var pack_dir := _extract_character_pack(models_root)
	if pack_dir == "":
		print("SKIP: no models/Zenith.zip with character/ here or in the main checkout")
		_finish()
		return

	var char_glb := ProjectSettings.globalize_path(pack_dir.path_join("character/character.glb"))
	var pick_glb := ProjectSettings.globalize_path(pack_dir.path_join("character/character-pickaxe.glb"))
	var pistol_glb := ProjectSettings.globalize_path(pack_dir.path_join("character/character-pistol.glb"))
	var wube_glb := ProjectSettings.globalize_path("res://assets/models/packs/wube3dp/character.glb")

	check(CharacterGltf.is_gltf_character(char_glb), "is_gltf_character true for Vasillo character.glb")
	check(not CharacterGltf.is_gltf_character(wube_glb), "is_gltf_character false for Wube3DP character.glb")

	# Direct CharacterGltf load and state checks
	var gltf := CharacterGltf.new()
	root.add_child(gltf)
	var loaded := gltf.load_character(char_glb, pick_glb, pistol_glb)
	check(loaded, "CharacterGltf.load_character succeeds")
	if loaded:
		check(gltf._skeleton != null and gltf._skeleton.get_bone_count() >= 55,
			"Skeleton3D loaded with bones (%d)" % [gltf._skeleton.get_bone_count() if gltf._skeleton != null else 0])
		check(gltf._anim_player != null and gltf._anim_player.has_animation("Idle1")
			and gltf._anim_player.has_animation("Movement_Forwards")
			and gltf._anim_player.has_animation("Mining")
			and gltf._anim_player.has_animation("Pistol_Aim")
			and gltf._anim_player.has_animation("Pistol_Fire"),
			"AnimationPlayer has core character clips")
		check(gltf._masked_mats.size() >= 2, "Base and armor color-mask ShaderMaterials bound (%d)" % gltf._masked_mats.size())
		check(gltf._light_mats.size() >= 1, "Headlamp light ShaderMaterial bound")
		check(not gltf._armor_meshes.is_empty() and gltf._armor_meshes.all(func(mi): return not mi.visible), "level_1_armour hidden by default")

		gltf.set_armor_visible(true)
		check(gltf._armor_meshes[0].visible, "level_1_armour visible when armor equipped")
		gltf.set_armor_visible(false)
		check(not gltf._armor_meshes[0].visible, "level_1_armour hidden again when unequipped")

		var col := Color(0.2, 0.6, 1.0, 1.0)
		gltf.set_char_color(col)
		for mat: ShaderMaterial in gltf._masked_mats:
			var mat_col: Color = mat.get_shader_parameter("char_color")
			check(mat_col.is_equal_approx(col), "%s follows player colour" % mat.resource_name)
		for light: ShaderMaterial in gltf._light_mats:
			check(light not in gltf._masked_mats, "Headlamp stays independent of player colour")
		var masks := {}
		for layer: MeshInstance3D in gltf._armor_meshes:
			if not layer.name.to_lower().begins_with("zenith_level_"):
				continue
			var mat := layer.get_active_material(0) as ShaderMaterial
			check(mat in gltf._masked_mats and mat.get_shader_parameter("use_mask_tex"),
				"%s uses a player paint mask" % layer.name)
			var tex := mat.get_shader_parameter("mask_tex") as Texture2D
			check(tex != null, "Shell has a paint mask")
			masks[layer.name.to_lower()] = tex
		if FileAccess.file_exists(pack_dir.path_join("character/Armour_Mask.webp")):
			check(masks.size() == 2, "Artist armour mask covers both wearable shells")
			var source := Image.load_from_file(pack_dir.path_join("character/Armour_Mask.webp"))
			for tex: Texture2D in masks.values():
				check(tex != null and tex.get_image().get_data() == source.get_data(), "Artist coverage retained")
		if masks.size() == 2:
			var separate := FileAccess.file_exists(pack_dir.path_join("character/light_mask.png"))
			check((masks.values()[0] != masks.values()[1]) == separate, "Optional light mask or shared fallback")
		if FileAccess.file_exists(pack_dir.path_join("character/power_mask.png")):
			check(not gltf._power_variants.is_empty(), "Power shell variant registered")
		if FileAccess.file_exists(pack_dir.path_join("character/power_suit_base.png")):
			check(gltf._power_variants.size() >= 2, "Power shell and suit textures registered")
		for equipment: String in ["power-armor", "heavy-armor", "power-armor-mk2", "light-armor"]:
			gltf.set_armor_visible(true, equipment)
			var powered := equipment.begins_with("power-")
			for variant: Dictionary in gltf._power_variants:
				var expected: Texture2D = variant.powered if powered else variant.regular
				check(variant.mat.get_shader_parameter("mask_tex") == expected, equipment + " mask")
				var changed: bool = powered and variant.alternate != null
				var base: Texture2D = variant.alternate if changed else variant.original
				check(variant.mat.get_shader_parameter("albedo_tex") == base, equipment + " texture")
		gltf.set_armor_visible(false)

		# Idle -> holstered
		gltf.step(0.016, 0.0)
		check(gltf._pickaxe_node != null and gltf._pickaxe_node.get_parent() == gltf._att_pickaxe_back,
			"Idle: pickaxe holstered on Pickaxe_Attach")
		check(gltf._pistol_node != null and gltf._pistol_node.get_parent() == gltf._att_weapon_back,
			"Idle: pistol holstered on Weapon_Attach")

		# Running -> footfalls advance
		gltf.running = true
		var ff0 := gltf.footfalls
		for i in 30:
			gltf.step(0.016, 0.15)
		check(gltf.footfalls > ff0, "Running advances footfalls (%d -> %d)" % [ff0, gltf.footfalls])
		gltf.running = false

		# Mining -> pickaxe moves to Weapon bone
		gltf.mining = true
		gltf.step(0.016, 0.0)
		check(gltf.pickaxe_shown and gltf._pickaxe_node.get_parent() == gltf._att_weapon
			and gltf._pistol_node.get_parent() == gltf._att_weapon_back,
			"Mining: pickaxe held in Weapon bone, pistol holstered")
		gltf.mining = false

		# Aiming / Firing + kick -> pistol moves to Weapon bone & Pistol_Arm plays
		gltf.aiming = true
		gltf.firing = true
		gltf.kick(1.0)
		gltf.step(0.016, 0.0)
		check(gltf.gun_shown and gltf._pistol_node.get_parent() == gltf._att_weapon
			and gltf._pickaxe_node.get_parent() == gltf._att_pickaxe_back,
			"Aiming/firing: pistol held in Weapon bone, pickaxe holstered")
		var mp: Variant = gltf.muzzle_world_position()
		check(mp is Vector3 and (mp as Vector3).y > 0.5, "Muzzle world position valid while aiming (%s)" % [mp])
		if gltf._pistol_anim != null:
			check(gltf._pistol_anim.is_playing(), "Pistol_Arm animation plays on kick()")

		# Dead -> alive
		gltf.aiming = false
		gltf.firing = false
		gltf.dead = true
		for i in 15:
			gltf.step(0.05, 0.0)
		check(gltf._root.rotation.x > 0.5, "Dead state tilts character backwards")
		gltf.dead = false
		for i in 20:
			gltf.step(0.05, 0.0)
		check(absf(gltf._root.rotation.x) < 0.01, "Alive state resets root rotation")

		# CharacterPoints mapping
		for pname in ["hips", "spine", "head", "back", "head_top", "eyes", "right_hand", "left_hand"]:
			var pf: Variant = gltf.point_frame(pname)
			check(pf is Transform3D, "point_frame('%s') returns Transform3D" % pname)

	gltf.queue_free()

	# Configure ModelPacks with extracted pack and test Avatar + ModelLibrary integration
	ModelPacks.configure(ProjectSettings.globalize_path(models_root), [], [])
	ModelPacks.wait()
	ModelLibrary._sources.clear()
	ModelLibrary._cache.clear()

	# Test ModelLibrary.mesh_for("character") (used by ModelPreview / multiplayer) doesn't crash or use rig_mode=3
	var preview_mesh := ModelLibrary.mesh_for("character")
	check(preview_mesh is ArrayMesh, "ModelLibrary.mesh_for('character') builds cleanly for preview")
	if preview_mesh is ArrayMesh:
		var rm: Variant = (preview_mesh as ArrayMesh).surface_get_material(0).get_shader_parameter("rig_mode")
		check(rm == null or int(rm) != 3, "Textured glTF character does not receive legacy rig_mode=3")

	# Test Avatar uses CharacterGltf by default, toggles armor, swaps to mech-armor, and falls back with switch off
	var av := AvatarScript.new()
	root.add_child(av)
	av.set_process(false)
	check(av._gltf != null and av._rig == null, "Avatar uses CharacterGltf when pack provides rigged character")
	check(av.frame_of("back") is Transform3D and av.frame_of("head_top") is Transform3D,
		"Avatar.frame_of works with CharacterGltf")
	if av._gltf != null and av._gltf._armor_meshes.size() == 3:
		for item in ["light-armor", "heavy-armor", "modular-armor", "power-armor", "power-armor-mk2", ""]:
			var tint := Color(0.1, 0.8, 0.9) if item == "light-armor" else Color(0.9, 0.1, 0.25)
			av.set_char_color(tint)
			av.set_armor(item)
			for layer in av._gltf._armor_meshes:
				var expected: bool = item != ""
				if layer.name == &"zenith_level_2_armour":
					expected = item == "light-armor"
				elif layer.name == &"zenith_level_3_armour":
					expected = item != "" and item != "light-armor"
				if expected and layer.name.to_lower().begins_with("zenith_level_"):
					var mat := layer.get_active_material(0) as ShaderMaterial
					var actual: Color = mat.get_shader_parameter("char_color")
					check(actual.is_equal_approx(tint), "%s inherits current tint when equipped" % item)
				check(layer.visible == expected, "%s visibility for %s" % [layer.name, item])
	av.set_armor("light-armor")
	check(av._gltf != null and av._gltf._armor_meshes[0].visible, "Avatar light-armor shows level_1_armour")
	av.set_armor("heavy-armor")
	check(av._gltf != null and av._gltf._armor_meshes[0].visible, "Avatar heavy-armor keeps level_1_armour")
	av.set_armor("power-armor-mk2")
	check(av._gltf != null and av._gltf._armor_meshes[0].visible, "Avatar power-armor-mk2 keeps level_1_armour")
	av.set_armor("mech-armor")
	check(av._gltf == null and av.is_mech() and av._rig != null, "Avatar mech-armor swaps to legacy mech rig")
	av.set_armor("")
	check(av._gltf != null and not av.is_mech() and not av._gltf._armor_meshes[0].visible,
		"Avatar unequipping mech-armor returns to CharacterGltf without armor")
	av.set_char_color(Color(0.1, 0.9, 0.3, 1.0))
	var av_col_ok: bool = av._gltf != null and not av._gltf._masked_mats.is_empty() and av._gltf._masked_mats[0].get_shader_parameter("char_color").is_equal_approx(Color(0.1, 0.9, 0.3, 1.0))
	check(av_col_ok, "Avatar.set_char_color forwards to CharacterGltf")
	av.queue_free()

	await _rig_weapons()

	# Disabled in its pack (the default for the Zenith pack): Wube's rigged character, as before.
	ModelPacks.set_disabled({"dir:ZenithCharTest": ["character"]})
	ModelLibrary._sources.clear()
	var off_av := AvatarScript.new()
	root.add_child(off_av)
	off_av.set_process(false)
	check(off_av._gltf == null and off_av._rig != null, "pack's character disabled: legacy Wube rig")
	off_av.queue_free()
	ModelPacks.set_disabled({})
	ModelLibrary._sources.clear()

	# Legacy fallback via gltf_rig_enabled = false (--character-rig=old)
	AvatarScript.gltf_rig_enabled = false
	var old_av := AvatarScript.new()
	root.add_child(old_av)
	old_av.set_process(false)
	check(old_av._gltf == null and old_av._rig != null, "--character-rig=old uses legacy Wube rig")
	old_av.queue_free()
	AvatarScript.gltf_rig_enabled = true

	ModelPacks.configure("", [], [])
	ModelLibrary._sources.clear()
	ModelLibrary._cache.clear()
	_finish()


## rig-weapons: Factorio's one gun in the hand (not the pistol) for every weapon, shots from its muzzle at
## the hand (the hills not added twice), and no footfalls in a vehicle.
func _rig_weapons() -> void:
	var av := AvatarScript.new()
	root.add_child(av)
	av.set_process(false)
	var g = av._gltf
	check(g != null and g._gun_node != null and g._pistol_node == null,
		"rig gun: Factorio's one gun (_make_gun) given to the rig, no pistol (--rig-gun=pistol for that)")
	if g == null or g._gun_node == null:
		av.queue_free()
		return
	av._animate(0.016)
	check(not g._gun_node.visible, "rig gun: not drawn while not shooting (Factorio has no holstered gun)")
	av.firing = true
	av.aim_target = av.position + Vector3(0, 0, -10)
	for i in 20:
		av._lift_lights()
		av._animate(0.016)
		await process_frame
	check(g._gun_node.visible and g._gun_node.get_parent() == g._att_weapon, "rig gun: in the hand (Weapon bone) while shooting")
	var hand: Vector3 = (av.frame_of("right_hand") as Transform3D).origin
	var head: Vector3 = (av.frame_of("head_top") as Transform3D).origin
	var mz: Vector3 = av.muzzle_position()
	var flat := Vector2(mz.x - hand.x, mz.z - hand.z).length()
	check(absf(mz.y - hand.y) < 0.3 and flat < 1.0 and mz.y < head.y - 0.2,
		"rig muzzle at the gun in the hand, below the head: muzzle %s hand %s head %s" % [mz, hand, head])
	# On a hill 3 tiles up: the body is lifted by its node, the muzzle given flat (shots' shaders lift it).
	var img := Image.create(16, 16, false, Image.FORMAT_RF)
	img.fill(Color(3.0, 0, 0))
	GroundHeight.set_field(img, Vector2(av.position.x - 8.0, av.position.z - 8.0), 1.0)
	for i in 5:
		await process_frame
	var hills := GroundHeight.at(av.position.x, av.position.z)
	for i in 4:
		av._lift_lights()
		av._animate(0.016)
		await process_frame
	var hand_up: Vector3 = (av.frame_of("right_hand") as Transform3D).origin
	var mz_up: Vector3 = av.muzzle_position()
	check(hills > 2.5 and absf(hand_up.y - hand.y - hills) < 0.05 and absf(mz_up.y + hills - hand_up.y) < 0.3,
		"rig muzzle on hills: flat, the hills added once by the shots (hills %.2f, hand %s, muzzle %s)" % [hills, hand_up, mz_up])
	GroundHeight.clear()
	av.firing = false
	av.aim_target = null
	# Footfalls: counted running on foot, none in a vehicle (`me` w 1 just after getting in).
	av.walking = true
	var facing := -av.global_transform.basis.z
	var f0: int = av.footfalls()
	for i in 40:
		av.position += facing * 0.15
		av._animate(0.016)
	check(av.footfalls() > f0, "on foot: running counts footfalls (%d -> %d)" % [f0, av.footfalls()])
	av.vehicle = 7
	var f1: int = av.footfalls()
	for i in 60:
		av.position += facing * 0.3
		av._animate(0.016)
	check(av.footfalls() == f1, "in a vehicle: no footfalls though `walking` (%d -> %d)" % [f1, av.footfalls()])
	av.vehicle = 0
	av.queue_free()


func _finish() -> void:
	TestEnv.clean()
	print("CHARACTER_GLTF PASS: %d  FAILS: %d" % [passes, fails])
	quit(1 if fails > 0 else 0)
