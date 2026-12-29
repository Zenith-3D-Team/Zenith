extends SceneTree
## Verifies Vasillo's rigged glTF character (character.glb, armor overlay, pickaxe, pistol,
## animations, color masks, CharacterPoints frames, ModelLibrary preview safety, and legacy fallback).
##   godot --headless --audio-driver Dummy --path client -s res://tests/character_gltf_test.gd

const AvatarScript := preload("res://scripts/player/avatar.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const CharacterPoints := preload("res://scripts/player/character_points.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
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
	for path in ["character/Armour_Mask.webp", "character/character-smg.glb"]:
		if files.has(path):
			wanted.append(path)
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


## The mech is bundled. Exercise it even in checkouts without the optional engineer pack.
func _builtin_mech() -> void:
	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	var mesh := ModelLibrary.mesh_for(AvatarScript.MECH_MODEL) as ArrayMesh
	if mesh == null or mesh.get_surface_count() != 1:
		check(false, "Built-in mech loads as a single textured surface")
		return
	var shared := mesh.surface_get_material(0) as ShaderMaterial
	if shared == null or shared.resource_name != "mech_enamel":
		check(false, "Mech uses the masked enamel material")
		return
	var original: Variant = shared.get_shader_parameter("albedo")
	check(shared.get_shader_parameter("rig_mode") == 3, "Textured mech keeps its character pose rig")
	check(shared.get_shader_parameter("modeller_tex") == true and shared.get_shader_parameter("occlusion_mode") == 1,
		"Mech uses pack PBR with occlusion packed into ORM")
	for channel in ["albedo", "orm", "normal"]:
		check(shared.get_shader_parameter("use_%s_tex" % channel) == true
			and shared.get_shader_parameter("%s_tex" % channel) is Texture2D, "Mech binds its %s atlas" % channel)
	var atlas := shared.get_shader_parameter("albedo_tex") as Texture2D
	check(atlas != null and _has_mech_mask(atlas), "Mask covers paint and leaves bare steel untinted")
	var format := mesh.surface_get_format(0)
	check((format & Mesh.ARRAY_FORMAT_TEX_UV) != 0 and (format & Mesh.ARRAY_FORMAT_TEX_UV2) != 0,
		"Mech carries both the bone codes and the texture coordinates")
	var arrays := ModelLibrary.ModelLods.arrays_of(mesh, 0)
	var atlas_uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var rig_uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var bones := {}
	var valid := atlas_uv.size() == rig_uv.size()
	for i in mini(atlas_uv.size(), rig_uv.size()):
		var code := roundi(rig_uv[i].x)
		bones[code % 16] = true
		bones[code >> 4] = true
		valid = valid and code >= 0 and code % 16 < 11 and code >> 4 < 11 and rig_uv[i].x == float(code)
		valid = valid and rig_uv[i].y >= 0.0 and rig_uv[i].y <= 1.0 and Rect2(0, 0, 1, 1).has_point(atlas_uv[i])
	check(valid and bones.size() == 11, "Imported UV samples the atlas and UV2 addresses all 11 mech joints")

	var av := AvatarScript.new()
	root.add_child(av)
	av.set_process(false)
	var blue := Color(0.14, 0.53, 0.96)
	var red := Color(0.82, 0.18, 0.23)
	av.set_char_color(blue)
	av.set_armor("mech-armor")
	if not av.is_mech() or av._materials.size() != 1:
		check(false, "Equipping the mech creates its own masked material")
		av.queue_free()
		return
	var paint: ShaderMaterial = av._materials[0]
	check(paint != shared and paint.get_shader_parameter("albedo") == blue, "Equipped mech inherits player colour")
	av.set_char_color(red)
	check(paint.get_shader_parameter("albedo") == red, "Equipped mech responds to player colour changes")
	av.set_armor("")
	check(not av.is_mech(), "Unequipping the mech restores the engineer")
	av.set_armor("mech-armor")
	check(av.is_mech() and av._materials.size() == 1 and av._materials[0].get_shader_parameter("albedo") == red,
		"Re-equipped mech inherits the latest player colour")
	check(shared.get_shader_parameter("albedo") == original, "Player colour never changes the cached mech")
	av.queue_free()
	_remote_mechs()


## The gun and the pickaxe are made whole: a line that writes what their material doesn't have ends the function, and the
## rigged engineer never held a gun, the old one had no body.
func _hand_tools() -> void:
	var av := AvatarScript.new()
	for made: Array in [["gun", av._make_gun(), 5, 0.7], ["pickaxe", av._make_pickaxe(), 4, 0.6]]:
		var tool := made[1] as Node3D
		check(tool != null, "the %s is made" % made[0])
		if tool == null:
			continue
		var metal := 0
		for part: Node in tool.get_children():
			var m := (part as MeshInstance3D).material_override as ShaderMaterial
			if m != null and is_equal_approx(float(m.get_shader_parameter("metallic")), made[3]):
				metal += 1
		check(tool.get_child_count() == made[2] and metal == int(made[2]) - 1,
			"the %s has its %d parts, all but the wooden one of metal: %d, %d" % [made[0], made[2], tool.get_child_count(), metal])
		tool.free()
	av.free()


func _remote_mechs() -> void:
	var others := Creatures.new()
	var model := AvatarScript.MECH_MODEL
	var first := Node3D.new()
	var second := Node3D.new()
	others.add(901, "character", first)
	others.add(902, "character", second)
	others.set_looks({901: model, 902: model}, {901: Color.RED, 902: Color.BLUE})
	for unit in [901, 902]:
		others._step(others._creatures[unit], 1.0 / 60.0, Vector3.ZERO, true)
	var layer := others._layer(model, others._cell_of(Vector3.ZERO))
	if layer == null or layer.posed.size() != 32:
		check(false, "Two remote mechs share one draw batch")
	else:
		check(layer.posed.slice(12, 16) == PackedFloat32Array([1, 0, -1, 1])
			and layer.posed.slice(28, 32) == PackedFloat32Array([0, 0, -2, 1]),
			"Remote mech colours stay distinct and do not select mover slots")
	others.free()
	first.free()
	second.free()


func _has_mech_mask(atlas: Texture2D) -> bool:
	# Inspect the loader's CPU copy, which is available with the headless renderer too.
	var image := atlas.get_meta(ModelLibrary.ModelTextures.SMALL_META, null) as Image
	if image == null or image.is_empty():
		return false
	var low := 1.0
	var high := 0.0
	var painted := 0
	for y in image.get_height():
		for x in image.get_width():
			var coverage := image.get_pixel(x, y).a
			low = minf(low, coverage)
			high = maxf(high, coverage)
			painted += int(coverage > 0.5)
	# Brown steel with a coloured hood, claw and plates, as Factorio's mask layer: not a suit all in paint.
	var share := float(painted) / (image.get_width() * image.get_height())
	return low < 0.1 and high > 0.9 and share < 0.3


func _run() -> void:
	TestEnv.isolate("character-gltf-test")
	var models_root := "user://test-models"
	# On by default (owner: new features on in 0.3.2): a new settings file leaves the Zenith pack's engineer enabled.
	var dis: Variant = Settings.DEFAULTS["model_packs"]["disabled"]
	check(dis is Dictionary and not (dis as Dictionary).get(ModelPacks.BUNDLED_ID, []).has("character"),
		"a new settings file has the Zenith pack's character enabled")
	_builtin_mech()
	_hand_tools()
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
		check(not gltf._armor_meshes.is_empty() and gltf._armor_meshes.all(func(mi: MeshInstance3D) -> bool:
			return mi.visible == (mi.name == &"level_1_armour")), "Without armour: helmet and backpack on, no shell")

		_file_filters(gltf, ProjectSettings.globalize_path(pack_dir.path_join("character/character-smg.glb")))

		gltf.set_armor_visible(true)
		check(gltf._armor_meshes[0].visible, "Helmet and backpack stay on in armour")
		gltf.set_armor_visible(false)
		check(gltf._armor_meshes[0].visible, "Helmet and backpack stay on once armour is off")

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
			gltf._anim_player.advance(0.016)  # as its own frame does
		check(gltf.footfalls > ff0, "Running advances footfalls (%d -> %d)" % [ff0, gltf.footfalls])
		_check_plants(gltf)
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
		# Other players are drawn with this one mesh: the plain engineer, not all armours over each other.
		var worn: Array = range(preview_mesh.get_surface_count()).map(func(i: int) -> String:
			return preview_mesh.surface_get_material(i).resource_name)
		check(worn.has("level_1"), "The merged character has its helmet and backpack (%s)" % [worn])
		check(not worn.has("ZenithArmor2") and not worn.has("ZenithArmor3"),
			"The merged character wears no armour shell (%s)" % [worn])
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
				var expected := true  # the plain engineer's helmet and backpack, as Factorio draws them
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
	check(av._gltf != null and not av.is_mech() and av._gltf._armor_meshes.all(func(mi: MeshInstance3D) -> bool:
			return mi.visible == (mi.name == &"level_1_armour")),
		"Avatar unequipping mech-armor returns to CharacterGltf without armor")
	av.set_char_color(Color(0.1, 0.9, 0.3, 1.0))
	var av_col_ok: bool = av._gltf != null and not av._gltf._masked_mats.is_empty() and av._gltf._masked_mats[0].get_shader_parameter("char_color").is_equal_approx(Color(0.1, 0.9, 0.3, 1.0))
	check(av_col_ok, "Avatar.set_char_color forwards to CharacterGltf")
	av.queue_free()

	await _rig_weapons()
	await _rig_smg()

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


var _smg_grip := {}  # each hand's place in the gun's frame, standing


## A submachine gun: the pack's own model and clips while it is shot, the plain gun for any other weapon.
## The engineer, the tools and the gun are drawn with the filter their files ask for (the pack's: Closest, the helmet
## and backpack Linear), mipmapped; the gun keeps its mark for linear colours.
func _file_filters(gltf: Node3D, smg_glb: String) -> void:
	var seen := {}
	for mi: Node in gltf.find_children("*", "MeshInstance3D", true, false):
		for s in ((mi as MeshInstance3D).mesh.get_surface_count() if (mi as MeshInstance3D).mesh != null else 0):
			var mat := (mi as MeshInstance3D).get_active_material(s)
			var tex: Texture2D = null
			var crisp := false
			if mat is ShaderMaterial:
				tex = (mat as ShaderMaterial).get_shader_parameter("albedo_tex") as Texture2D
				crisp = (mat as ShaderMaterial).get_shader_parameter("albedo_nearest") == true
			elif mat is BaseMaterial3D:
				tex = (mat as BaseMaterial3D).albedo_texture
				crisp = (mat as BaseMaterial3D).texture_filter == BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
			if tex == null:
				continue
			seen[mat.resource_name] = crisp
			check(crisp == tex.has_meta(ModelLibrary.ModelTextures.NEAREST_META), "%s: drawn as its file asks" % mat.resource_name)
			check(tex.get_image().has_mipmaps(), "%s: mipmapped" % mat.resource_name)
	check(seen.get("Char_Level_0") == true and seen.get("Pickaxe") == true and seen.get("Pistol") == true,
		"the engineer, pickaxe and pistol: Closest (%s)" % seen)
	check(seen.get("level_1") == false, "the helmet and backpack: Linear, as their file says")
	var gun := CharacterGltf._load_gltf_scene(smg_glb) if FileAccess.file_exists(smg_glb) else null
	if gun == null:
		print("SKIP: this Zenith.zip has no submachine gun")
		return
	CharacterGltf._linear_colors(gun)
	var held: Array[MeshInstance3D] = []
	CharacterGltf._collect_meshes(gun, held)
	for mi in held:
		var mat := mi.get_active_material(0) as ShaderMaterial
		check(mat != null and mat.shader == CharacterGltf.HELD_GUN_SHADER, "the gun: still read as linear colours")
		check(mat != null and mat.get_shader_parameter("albedo_nearest") == true and mat.get_shader_parameter("orm_nearest") == true,
			"the gun: Closest")
	gun.free()


func _rig_smg() -> void:
	if ModelLibrary.source_of("character-smg") == "":
		print("SKIP: this models/Zenith.zip has no character/character-smg.glb")
		return
	var av := AvatarScript.new()
	root.add_child(av)
	av.set_process(false)
	var g = av._gltf
	check(g != null and g._smg_node != null and g._gun_node != null, "SMG: the pack's gun loaded beside the plain one")
	if g == null or g._smg_node == null:
		av.queue_free()
		return
	var body := g._smg_node.find_child("Body", true, false) as MeshInstance3D
	var paint := body.get_active_material(0) as ShaderMaterial if body != null else null
	check(paint != null and paint.shader == CharacterGltf.HELD_GUN_SHADER and paint.get_shader_parameter("albedo_tex") != null
		and paint.get_shader_parameter("orm_tex") != null and paint.get_shader_parameter("normal_tex") != null,
		"SMG: its linear colours are read as they are (%s)" % [body.get_active_material(0) if body != null else null])
	var guns := [["pistol", "firearm-magazine", 1, 10, 10], ["submachine-gun", "firearm-magazine", 1, 10, 10], ["", "", 0, 0, 0]]
	av.set_guns(2, guns)
	check(av.weapon == "submachine-gun", "SMG: the selected slot's gun")
	av.set_guns(1, [["tank-cannon", "cannon-shell", 1, 1, 1]], 9)
	check(av.weapon == "submachine-gun", "SMG: a vehicle's guns aren't in the hand")
	av._animate(0.016)
	check(not g._smg_node.visible and not g._gun_node.visible, "SMG: not drawn while not shooting")
	av.firing = true
	av.aim_target = av.position + Vector3(0, 0, -10)
	av.kick()
	av._animate(0.016)
	check(g._anim_player.current_animation == "SMG_Fire", "SMG: SMG_Fire on a shot (%s)" % g._anim_player.current_animation)
	for i in 15:  # 0.24 s of shots 0.1 s apart
		if i % 6 == 0:
			av.kick()
		av._animate(0.016)
		g._anim_player.advance(0.016)
		check(g._anim_player.current_animation == "SMG_Fire" and g._anim_player.is_playing(), "SMG: goes on firing between shots")
	check(g._smg_node.visible and not g._gun_node.visible and g._smg_node.get_parent() == g._att_weapon,
		"SMG: in the hand while shooting, the plain gun not")
	for i in 20:
		av._animate(0.016)
		g._anim_player.advance(0.016)
	check(g._anim_player.assigned_animation == "SMG_Aim", "SMG: SMG_Aim between bursts (%s)" % g._anim_player.assigned_animation)  # (one pose, over at once)
	await process_frame
	await process_frame
	var hand: Vector3 = (av.frame_of("right_hand") as Transform3D).origin
	var mz: Vector3 = av.muzzle_position()
	check(absf(mz.y - hand.y) < 0.3 and hand.z - mz.z > 0.6 and hand.z - mz.z < 1.0,
		"SMG: shots leave its own muzzle, ahead of the hand: muzzle %s hand %s" % [mz, hand])
	av.walking = true
	var f0: int = av.footfalls()
	for i in 40:
		av.position.z -= 0.15
		av._animate(0.016)
		g._anim_player.advance(0.016)
	check(g._anim_player.current_animation == "SMG_Movement" and av.footfalls() > f0,
		"SMG: SMG_Movement while running, with footfalls (%s)" % g._anim_player.current_animation)
	av.walking = false
	await _smg_on_target(av)
	av.position = Vector3.ZERO
	av.rotation = Vector3.ZERO
	av.set_guns(1, guns)
	for i in 30:
		av._animate(0.016)
	check(not g._smg_node.visible and g._gun_node.visible and g._anim_player.current_animation == "Pistol_Aim",
		"SMG: another weapon is the plain gun with the pistol's clips (%s)" % g._anim_player.current_animation)
	av.queue_free()
	# A character without the clips: the pack's gun isn't used.
	var bare := CharacterGltf.new()
	root.add_child(bare)
	var smg := Node3D.new()
	bare._anim_player = AnimationPlayer.new()
	bare._att_weapon = BoneAttachment3D.new()
	bare._setup_smg(smg)
	check(bare._smg_node == null and not is_instance_valid(smg), "SMG: no SMG clips, no pack gun")
	bare._anim_player.free()
	bare._att_weapon.free()
	bare.queue_free()
	AvatarScript.rig_gun_one = true
	var one := AvatarScript.new()
	root.add_child(one)
	one.set_process(false)
	check(one._gltf != null and one._gltf._smg_node == null and one._gltf._gun_node != null, "--rig-gun=one: the plain gun for all")
	one.queue_free()
	AvatarScript.rig_gun_one = false


## Firing at one target 12 tiles north, standing and running each way: the barrel on it, both hands on the gun as in
## the standing clip, the legs the running clip's; then the pack's carry again, and no change to standing.
func _smg_on_target(av) -> void:
	var g = av._gltf
	var skel: Skeleton3D = g._skeleton
	var seen := {}
	var look := func() -> void:  # (what is drawn: a modifier's pose is taken back after the update)
		for bone: String in ["Weapon", "Hand.R", "Hand.L", "Foot.R", "Foot.L", "Pelvis"]:
			seen[bone] = skel.get_bone_global_pose(skel.find_bone(bone))
	skel.skeleton_updated.connect(look)
	av.kick()
	for run: Array in [["standing", Vector3.ZERO], ["forward", Vector3.FORWARD], ["right", Vector3.RIGHT], ["left", Vector3.LEFT], ["backward", Vector3.BACK]]:
		var way: Vector3 = run[1]
		av.position = Vector3.ZERO
		av.aim_target = Vector3(0, 1.2, -12) + way * 2.4
		av.firing = true
		av.walking = way != Vector3.ZERO
		av._yaw_goal = atan2(-way.x, -way.z) if av.walking else 0.0
		av.rotation.y = av._body_yaw()
		av._last = av.position
		var worst := 0.0
		var hands := 0.0
		var legs := 0.0
		var steps := [INF, -INF]
		for i in 60:
			if i % 6 == 0:
				av.kick()
			av.position += way * 0.08
			av._animate(0.016)
			g._anim_player.advance(0.016)
			await process_frame
			await process_frame
			if i < 25:  # (coming up)
				continue
			var gun: Transform3D = seen["Weapon"]
			var barrel: Vector3 = -g._smg_node.global_basis.z
			worst = maxf(worst, rad_to_deg(barrel.angle_to(av.aim_target - g._smg_node.global_position)))
			for hand: String in ["Hand.R", "Hand.L"]:
				var held: Vector3 = gun.affine_inverse() * (seen[hand] as Transform3D).origin
				if run[0] == "standing":
					_smg_grip[hand] = held
				hands = maxf(hands, held.distance_to(_smg_grip[hand]))
			for bone: String in ["Foot.R", "Foot.L", "Pelvis"]:
				legs = maxf(legs, (seen[bone] as Transform3D).origin.distance_to(skel.get_bone_global_pose(skel.find_bone(bone)).origin))
			var apart: float = (seen["Foot.R"] as Transform3D).origin.distance_to((seen["Foot.L"] as Transform3D).origin)
			steps = [minf(steps[0], apart), maxf(steps[1], apart)]
		print("SMG %s: gun off target %.1f degrees at most, hands off the grip %.3f, feet %.2f to %.2f apart" % [run[0], worst, hands, steps[0], steps[1]])
		check(worst < 10.0, "SMG %s and firing: the gun on the target (%.1f degrees off)" % [run[0], worst])
		check(hands < 0.05, "SMG %s and firing: both hands on it (%.3f off)" % [run[0], hands])
		check(legs < 0.001, "SMG %s and firing: the legs stay the clip's (%.3f off)" % [run[0], legs])
		if av.walking:
			check(steps[1] - steps[0] > 0.3 and g._anim_player.current_animation == "SMG_Movement", "SMG %s and firing: the feet run on (%s)" % [run[0], steps])
	av.firing = false
	for i in 80:
		av.position += Vector3.BACK * 0.08
		av._animate(0.016)
		await process_frame
	check(g._smg_run == null or not g._smg_run.active, "SMG: running on without firing is the pack's carry again")
	av.walking = false
	skel.skeleton_updated.disconnect(look)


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
		av._gltf._anim_player.advance(0.016)
	check(av.footfalls() > f0, "on foot: running counts footfalls (%d -> %d)" % [f0, av.footfalls()])
	av.vehicle = 7
	var f1: int = av.footfalls()
	for i in 60:
		av.position += facing * 0.3
		av._animate(0.016)
	check(av.footfalls() == f1, "in a vehicle: no footfalls though `walking` (%d -> %d)" % [f1, av.footfalls()])
	av.vehicle = 0
	av.queue_free()


## Every footfall comes in the frame the named foot is drawn planted: both run clips, each way, slow and with
## exoskeletons, through the loop's seam, two a loop and none lost in a slow frame.
func _check_plants(gltf: Node3D) -> void:
	check(gltf._plants.size() == 2 + int(gltf._anim_player.has_animation("SMG_Movement")), "all run clips say where the feet are planted: %s" % [gltf._plants])
	_check_lifts(gltf)
	var player: AnimationPlayer = gltf._anim_player
	for aim: bool in [false, true]:
		for way: float in [1.0, -1.0]:
			for speed: float in [4.0, 9.0, 19.0]:
				gltf.aiming = aim
				if not aim:
					gltf._combat = 0.0
				gltf.running = true
				gltf._speed = way * speed
				var what := "%s %s at %d tiles/s" % ["aiming" if aim else "running", "forwards" if way > 0.0 else "backwards", speed]
				gltf.step(0.016, way * speed * 0.016)
				player.advance(0.016)
				var from: int = gltf.footfalls
				var wrong := 0
				var high := 0
				var gone := 0.0
				var last_right: bool = gltf.right_foot
				var alternate := true
				var frame := 0
				while gltf.footfalls < from + 60 and gone < 60.0:
					var before: int = gltf.footfalls
					frame += 1
					var dt := 0.04 if frame % 9 == 0 else 0.016
					gltf.step(dt, way * speed * dt)
					player.advance(dt)
					gone += dt * absf(player.get_playing_speed()) / player.current_animation_length
					if gltf.footfalls == before:
						continue
					var r: Vector3 = (gltf.point_frame("right_foot") as Transform3D).origin
					var l: Vector3 = (gltf.point_frame("left_foot") as Transform3D).origin
					wrong += int((r.y < l.y) != bool(gltf.right_foot))
					high += int(minf(r.y, l.y) > (0.35 if speed > 15.0 else 0.2))  # planted: 0.08; with exoskeletons a slow frame runs on past it
					alternate = alternate and gltf.footfalls == before + 1 and (bool(gltf.right_foot) != last_right or before == from)  # the first: turned round just after it
					last_right = gltf.right_foot
				check(wrong == 0 and high == 0 and alternate and absf(gone - 30.0) < 0.6,
					"%s: 60 footfalls on the planted foot (%d wrong, %d in the air, left right %s) in 30 loops: %.2f" % [what, wrong, high, alternate, gone])
	# A hitch over more than a loop: the falls in it are all counted, the last one named.
	gltf._speed = 9.0
	gltf.step(0.016, 0.144)
	player.advance(0.016)
	var n: int = gltf.footfalls
	gltf.step(0.75, 6.75)
	player.advance(0.75)
	check(gltf.footfalls == n + 3, "three footfalls in a frame of a loop and a half: %d" % (gltf.footfalls - n))
	CharacterGltf.plant_count = false
	var walked := 0.0
	n = gltf.footfalls
	while gltf.footfalls < n + 10:
		gltf.step(0.016, 0.144)
		walked += 0.144
	check(absf(walked - 5.0 * 4.767) < 2.5, "--footfalls=old: by the distance, 10 in %.1f tiles" % walked)
	CharacterGltf.plant_count = true
	gltf.aiming = false
	gltf._combat = 0.0


## Prints and dust: each foot is told of once a loop as it leaves the ground, with where its sole is then: the drawn
## foot is on the ground just before and in the air soon after, and has slid well back from where it came down.
func _check_lifts(gltf: Node3D) -> void:
	check(gltf._soles.size() == 2 + int(gltf._anim_player.has_animation("SMG_Movement")), "all run clips say where the feet leave the ground: %s" % [gltf._soles])
	# The engineer's boots, from its mesh: the right one's toe leaves the ground at 0.80 of the run, the left one's at 0.33.
	var run: Array = gltf._soles["Movement_Forwards"]
	check(absf(float(run[0][0][0]) - 0.80) < 0.05 and absf(float(run[1][0][0]) - 0.33) < 0.05, "as the boots do: %s" % [run])
	var player: AnimationPlayer = gltf._anim_player
	for way: float in [1.0, -1.0]:
		gltf.aiming = false
		gltf._combat = 0.0
		gltf.running = true
		gltf._speed = way * 9.0
		gltf.step(0.004, way * 0.036)
		player.advance(0.004)
		gltf.take_lifts()
		var told := 0
		var off := 0.0
		var ankle_up := 0.0
		var last := ""
		var alternate := true
		var gone := 0.0
		while gone < 10.0:
			gltf.step(0.004, way * 0.036)
			player.advance(0.004)
			gone += 0.004 * absf(player.get_playing_speed()) / player.current_animation_length
			for l: Array in gltf.take_lifts():
				var side := "right_foot" if l[0] else "left_foot"
				var foot: Vector3 = (gltf.point_frame(side) as Transform3D).origin
				told += 1
				alternate = alternate and side != last
				last = side
				off = maxf(off, Vector2(foot.x, -foot.z).distance_to(l[2]))
				ankle_up = maxf(ankle_up, foot.y)
				check(float(l[1]) >= 0.0 and float(l[1]) < 1.0, "within the step: %s" % [l])
		check(gltf.tells_lifts() and absi(told - 20) <= 1 and alternate and off < 0.3 and ankle_up < 0.4,
			"run %s: %d feet off the ground in 10 loops, left right %s, the sole %.2f from the ankle, the ankle %.2f up" % [
				"forwards" if way > 0.0 else "backwards", told, alternate, off, ankle_up])
		check(gltf.take_lifts().is_empty(), "asked once")
	gltf.running = false
	gltf.step(0.016, 0.0)
	check(not gltf.tells_lifts() and gltf.take_lifts().is_empty(), "standing: no foot leaves the ground")


func _finish() -> void:
	TestEnv.clean()
	print("CHARACTER_GLTF PASS: %d  FAILS: %d" % [passes, fails])
	quit(1 if fails > 0 else 0)
