extends Node3D
## Live Skeleton3D + AnimationPlayer character loaded from a rigged glTF/GLB (Vasillo's engineer,
## armor overlay, holstered/held pickaxe and animated pistol, and player-color masks).
## rig-weapons: Factorio's character draws one gun for every hand weapon (its idle_gun / running_gun
## sheets, character-animations.lua), shown only while it shoots; set_gun() puts that gun in the hand
## (the Weapon bone) instead of the pack's pistol (`--rig-gun=pistol` = the pistol, holstered, as before).

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const CharacterAnim := preload("res://scripts/player/character_anim.gd")
const CHARACTER_SHADER: Shader = preload("res://shaders/character_rig.gdshader")

const SELF_LAYER := 1 << 19
const PICKAXE_HELD_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PICKAXE_HOLSTER_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PISTOL_HELD_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PISTOL_HOLSTER_XFORM := Transform3D(Basis(Vector3.RIGHT, -PI / 2.0), Vector3.ZERO)
const PISTOL_MUZZLE_LOCAL := Vector3(0.0, 0.167, -0.210)
const DEFAULT_COLOR := Color(0.869, 0.5, 0.13, 1.0)
const BLEND_TIME := 0.12
## Only the skinned engineer's visual loops can be replaced. Exact action keys take
## precedence over shorthand. The state machine still asks for its canonical names.
const PACK_LOOPS := {"Idle1": "Idle", "Idle2": "Idle2", "Idle3": "Idle3",
	"Movement_Forwards": "Walk", "Mining": "Mining"}

const BONE_MAP := {
	"hips": "Pelvis",
	"spine": "Spine.002",
	"head": "Head",
	"right_upper_arm": "UpperArm.R",
	"left_upper_arm": "UpperArm.L",
	"right_lower_arm": "LowerArm.R",
	"left_lower_arm": "LowerArm.L",
	"right_upper_leg": "UpperLeg.R",
	"left_upper_leg": "UpperLeg.L",
	"right_lower_leg": "LowerLeg.R",
	"left_lower_leg": "LowerLeg.L",
	"right_hand": "Hand.R",
	"left_hand": "Hand.L",
	"right_foot": "Foot.R",
	"left_foot": "Foot.L",
	"back": "backpack",
}

var running := false
var mining := false
var aiming := false
var firing := false
var dead := false
var aim_twist := 0.0
var tools_hidden := false

var footfalls := 0
var right_foot := true
var stride := 0.0
var gun_shown := false
var pickaxe_shown := false

var _root: Node3D = null
var _skeleton: Skeleton3D = null
var _anim_player: AnimationPlayer = null
var _armor_meshes: Array[MeshInstance3D] = []
var _masked_mats: Array[ShaderMaterial] = []
# Optional pack overrides. Keep the normal textures for equipment swaps in either direction.
var _power_variants: Array[Dictionary] = []
var _light_mats: Array[ShaderMaterial] = []

var _att_weapon: BoneAttachment3D = null
var _att_pickaxe_back: BoneAttachment3D = null
var _att_weapon_back: BoneAttachment3D = null
var _pickaxe_node: Node3D = null
var _pistol_node: Node3D = null
var _pistol_anim: AnimationPlayer = null
var _muzzle_marker: Marker3D = null
## The hand gun given by set_gun() (avatar.gd's _make_gun()), held only while it shoots; null with the pistol.
var _gun_node: Node3D = null

var _char_color := DEFAULT_COLOR
var _armor_on := false
var _night := 0.0
var _combat := 0.0
var _fire_timer := 0.0
var _fall := 0.0
var _speed := 0.0
var _run_phase := 0.0
var _current_anim := ""
var _pack_loops := {}
var _loop_rates := {}
var _idle_name := "Idle1"
var _idle_cycles := 0
var _last_anim_pos := 0.0
var _rest_height := 1.746
static var _tools_nat: RefCounted = null


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


## True when `path` is a .glb or .gltf that carries both a skin and at least one animation.
static func is_gltf_character(path: String) -> bool:
	if path == "" or not FileAccess.file_exists(path):
		return false
	var ext := path.get_extension().to_lower()
	var parsed: Variant = null
	if ext == "glb":
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null or f.get_length() < 20:
			return false
		var nat := _nat()
		var chunk_len := -1
		if nat != null:
			var hdr := f.get_buffer(20)
			chunk_len = int(nat.call(&"gltf_check_glb_header", hdr, int(f.get_length())))
			if chunk_len <= 0:
				return false
		else:
			var magic := f.get_32()
			var _version := f.get_32()
			var _total_len := f.get_32()
			if magic != 0x46546C67:
				return false
			chunk_len = f.get_32()
			var chunk_type := f.get_32()
			if chunk_type != 0x4E4F534A or chunk_len <= 0 or chunk_len > int(f.get_length()) - 20:
				return false
		var text := f.get_buffer(chunk_len).get_string_from_utf8()
		parsed = JSON.parse_string(text)
	elif ext == "gltf":
		var text := FileAccess.get_file_as_string(path)
		if text != "":
			parsed = JSON.parse_string(text)
	else:
		return false
	if not (parsed is Dictionary):
		return false
	var doc: Dictionary = parsed
	var skins: Variant = doc.get("skins", [])
	var anims: Variant = doc.get("animations", [])
	return skins is Array and not (skins as Array).is_empty() and anims is Array and not (anims as Array).is_empty()


func load_character(char_path: String, pickaxe_path: String, pistol_path: String) -> bool:
	_clear_loaded()
	var scene := _load_gltf_scene(char_path)
	if scene == null:
		return false
	_root = scene
	add_child(_root)
	_skeleton = _find_node(_root, "Skeleton3D") as Skeleton3D
	_anim_player = _find_node(_root, "AnimationPlayer") as AnimationPlayer
	if _skeleton == null or _anim_player == null:
		_clear_loaded()
		return false

	var base_dir := char_path.get_base_dir()
	var mask0 := _load_companion_texture(base_dir, "char_level_0_Mask.png")
	var mask1 := _load_companion_texture(base_dir, "level_1_mask.png")
	var light_mask := _load_companion_texture(base_dir, "light_mask.png")
	var power_mask := _load_companion_texture(base_dir, "power_mask.png")
	var power_base := _load_companion_texture(base_dir, "power_base.png")
	var suit_base := _load_companion_texture(base_dir, "power_suit_base.png")
	var power_suit := _load_companion_texture(base_dir, "power_suit_mask.png")
	var shell_mask := _load_companion_texture(base_dir, "Armour_Mask.webp")
	if shell_mask == null:
		shell_mask = _load_companion_texture(base_dir, "armour_mask.png")

	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(_root, meshes)
	for mi: MeshInstance3D in meshes:
		mi.extra_cull_margin = 4.0
		var lname := mi.name.to_lower()
		var is_armor := lname.contains("level_1") or lname.contains("armour") or lname.contains("armor")
		var mask := mask0
		if is_armor:
			mask = shell_mask if lname in ["zenith_level_2_armour", "zenith_level_3_armour"] else mask1
			if lname == "zenith_level_2_armour" and light_mask != null:
				mask = light_mask
			_armor_meshes.append(mi)
			mi.visible = _armor_on
		var heavy := lname == "zenith_level_3_armour"
		var alternate := power_mask if heavy else (null if is_armor else power_suit)
		_convert_mesh_materials(mi, mask, alternate, power_base if heavy else suit_base)

	_pack_loops = _loops_for(char_path)
	_setup_animations()
	_setup_attachments(pickaxe_path, pistol_path)
	_compute_rest_height()
	_own_layer(self)
	set_char_color(_char_color)
	set_night(_night)
	_play_anim(_idle_name, 1.0)
	return true


func _clear_loaded() -> void:
	if _root != null and is_instance_valid(_root):
		_root.queue_free()
	_root = null
	_skeleton = null
	_anim_player = null
	_armor_meshes.clear()
	_masked_mats.clear()
	_power_variants.clear()
	_light_mats.clear()
	_att_weapon = null
	_att_pickaxe_back = null
	_att_weapon_back = null
	_pickaxe_node = null
	_pistol_node = null
	_pistol_anim = null
	_muzzle_marker = null
	_gun_node = null
	_current_anim = ""
	_idle_name = "Idle1"
	_last_anim_pos = 0.0
	_idle_cycles = 0
	_pack_loops.clear()
	_loop_rates.clear()


static func _load_gltf_scene(path: String) -> Node3D:
	if path == "" or not FileAccess.file_exists(path):
		return null
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_file(path, state) != OK:
		return null
	var root := doc.generate_scene(state)
	if root is Node3D:
		return root as Node3D
	if root != null:
		root.queue_free()
	return null


static func _find_node(root: Node, type_name: String) -> Node:
	if root.get_class() == type_name:
		return root
	for child in root.get_children():
		var hit := _find_node(child, type_name)
		if hit != null:
			return hit
	return null


static func _collect_meshes(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node as MeshInstance3D)
	for child in node.get_children():
		_collect_meshes(child, out)


static func _load_companion_texture(dir_path: String, filename: String) -> Texture2D:
	if dir_path == "":
		return null
	var full := dir_path.path_join(filename)
	if not FileAccess.file_exists(full):
		var d := DirAccess.open(dir_path)
		if d == null:
			return null
		var want := filename.to_lower()
		var found := ""
		d.list_dir_begin()
		var entry := d.get_next()
		while entry != "":
			if not d.current_is_dir() and entry.to_lower() == want:
				found = dir_path.path_join(entry)
				break
			entry = d.get_next()
		d.list_dir_end()
		full = found
	if full == "" or not FileAccess.file_exists(full):
		return null
	var img := Image.load_from_file(full)
	if img == null or img.is_empty():
		return null
	return ImageTexture.create_from_image(img)


func _convert_mesh_materials(mi: MeshInstance3D, mask: Texture2D,
		alternate: Texture2D = null, alternate_base: Texture2D = null) -> void:
	if mi.mesh == null:
		return
	for s in mi.mesh.get_surface_count():
		var orig := mi.get_active_material(s)
		if orig == null:
			orig = mi.mesh.surface_get_material(s)
		if not (orig is StandardMaterial3D):
			continue
		var std := orig as StandardMaterial3D
		var sm := ShaderMaterial.new()
		sm.shader = CHARACTER_SHADER
		sm.resource_name = std.resource_name
		sm.set_shader_parameter("albedo_color", std.albedo_color)
		sm.set_shader_parameter("metallic_val", std.metallic)
		sm.set_shader_parameter("roughness_val", std.roughness)
		if std.albedo_texture != null:
			sm.set_shader_parameter("albedo_tex", std.albedo_texture)
			sm.set_shader_parameter("use_albedo_tex", true)
		if std.normal_enabled and std.normal_texture != null:
			sm.set_shader_parameter("normal_tex", std.normal_texture)
			sm.set_shader_parameter("use_normal_tex", true)
		if std.metallic_texture != null:
			sm.set_shader_parameter("orm_tex", std.metallic_texture)
			sm.set_shader_parameter("use_orm_tex", true)
		var mname := std.resource_name.to_lower()
		if mname.contains("light") or std.emission_enabled:
			var ecol := std.emission if std.emission.get_luminance() > 0.01 else Color(1.0, 0.96, 0.85)
			sm.set_shader_parameter("emission_color", ecol)
			sm.set_shader_parameter("emission_energy", 1.0)
			_light_mats.append(sm)
		elif mask != null:
			sm.set_shader_parameter("mask_tex", mask)
			sm.set_shader_parameter("use_mask_tex", true)
			_masked_mats.append(sm)
			if alternate != null:
				_power_variants.append({"mat": sm, "regular": mask, "powered": alternate,
					"original": std.albedo_texture, "alternate": alternate_base})
		mi.set_surface_override_material(s, sm)


static func _loops_for(path: String) -> Dictionary:
	var profile := ModelPacks.animation_profile(path, "character")
	var actions: Dictionary = profile.get("actions", {})
	var loops := {}
	for key: String in PACK_LOOPS:
		var entry: Dictionary = actions.get(key, actions.get(PACK_LOOPS[key], {}))
		if not entry.is_empty():
			loops[key] = entry.duplicate()
	return loops


func actions_changed(path: String) -> bool:
	return _pack_loops != _loops_for(path)


## Resolve all sources before installing aliases, so swapping two clips is order-independent.
## Copy replacements to keep their loop settings separate from the source clips. A missing
## requested clip leaves the entire default action (including its speed) unchanged.
func _bind_loops() -> void:
	if _pack_loops.is_empty() or not _anim_player.has_animation_library(&""):
		return
	var library := _anim_player.get_animation_library(&"")
	var replacements := {}
	for key: String in _pack_loops:
		var spec: Dictionary = _pack_loops[key]
		var source := str(spec.get("clip", ""))
		if source.is_empty():
			source = key
		if not library.has_animation(source):
			continue
		if source != key:
			replacements[key] = library.get_animation(source).duplicate()
		_loop_rates[key] = float(spec.get("speed", 1.0))
	for key: String in replacements:
		library.add_animation(key, replacements[key])


func _setup_animations() -> void:
	if _anim_player == null:
		return
	_bind_loops()
	var loop_names := ["Idle1", "Idle2", "Idle3", "Movement_Forwards", "Pistol Movement", "Mining"]
	var once_names := ["Pistol_Aim", "Pistol_Fire"]
	for anim_name in _anim_player.get_animation_list():
		var anim := _anim_player.get_animation(anim_name)
		if anim == null:
			continue
		if anim_name in loop_names:
			anim.loop_mode = Animation.LOOP_LINEAR
		elif anim_name in once_names:
			anim.loop_mode = Animation.LOOP_NONE


func _setup_attachments(pickaxe_path: String, pistol_path: String) -> void:
	if _skeleton == null:
		return
	_att_weapon = _make_attachment("Weapon")
	_att_pickaxe_back = _make_attachment("Pickaxe_Attach")
	_att_weapon_back = _make_attachment("Weapon_Attach")

	if pickaxe_path != "":
		_pickaxe_node = _load_gltf_scene(pickaxe_path)
		if _pickaxe_node != null:
			_pickaxe_node.name = "Pickaxe"
			var target := _att_pickaxe_back if _att_pickaxe_back != null else _root
			target.add_child(_pickaxe_node)
			_pickaxe_node.transform = PICKAXE_HOLSTER_XFORM

	if pistol_path != "":
		_pistol_node = _load_gltf_scene(pistol_path)
		if _pistol_node != null:
			_pistol_node.name = "Pistol"
			_pistol_anim = _find_node(_pistol_node, "AnimationPlayer") as AnimationPlayer
			if _pistol_anim != null:
				for an in _pistol_anim.get_animation_list():
					var pa := _pistol_anim.get_animation(an)
					if pa != null:
						pa.loop_mode = Animation.LOOP_NONE
			_muzzle_marker = Marker3D.new()
			_muzzle_marker.name = "Muzzle"
			_muzzle_marker.position = PISTOL_MUZZLE_LOCAL
			_pistol_node.add_child(_muzzle_marker)
			var target := _att_weapon_back if _att_weapon_back != null else _root
			target.add_child(_pistol_node)
			_pistol_node.transform = PISTOL_HOLSTER_XFORM


## Holds `gun` in the right hand (the Weapon bone, barrel along -Z as the pistol's) while it shoots, its
## muzzle at `muzzle_local` in the gun's frame; no holster (Factorio draws no gun while it doesn't shoot).
## Replaces the pack's pistol, which is freed.
func set_gun(gun: Node3D, muzzle_local: Vector3) -> void:
	if gun == null:
		return
	if _pistol_node != null and is_instance_valid(_pistol_node):
		_pistol_node.queue_free()
	_pistol_node = null
	_pistol_anim = null
	if _gun_node != null and is_instance_valid(_gun_node):
		_gun_node.queue_free()
	_gun_node = gun
	_gun_node.name = "Gun"
	_muzzle_marker = Marker3D.new()
	_muzzle_marker.name = "Muzzle"
	_muzzle_marker.position = muzzle_local
	_gun_node.add_child(_muzzle_marker)
	var target: Node3D = _att_weapon if _att_weapon != null else (_root if _root != null else self)
	target.add_child(_gun_node)
	_gun_node.transform = PISTOL_HELD_XFORM
	_gun_node.visible = gun_shown and not tools_hidden
	_own_layer(_gun_node)


func _make_attachment(bone_name: String) -> BoneAttachment3D:
	if _skeleton == null or _skeleton.find_bone(bone_name) < 0:
		return null
	var att := BoneAttachment3D.new()
	att.name = "Att_" + bone_name
	att.bone_name = bone_name
	_skeleton.add_child(att)
	return att


func _compute_rest_height() -> void:
	if _skeleton == null:
		return
	var idx := _skeleton.find_bone("Head")
	if idx >= 0:
		_rest_height = _skeleton.get_bone_global_pose(idx).origin.y + 0.25


static func _own_layer(node: Node) -> void:
	if node is GeometryInstance3D:
		(node as GeometryInstance3D).layers = SELF_LAYER
	for child in node.get_children():
		_own_layer(child)


func set_armor_visible(on: bool, item: String = "") -> void:
	_armor_on = on
	var powered := on and item in ["power-armor", "power-armor-mk2"]
	for entry: Dictionary in _power_variants:
		var mat: ShaderMaterial = entry.mat
		mat.set_shader_parameter("mask_tex", entry.powered if powered else entry.regular)
		if entry.alternate != null:
			mat.set_shader_parameter("albedo_tex", entry.alternate if powered else entry.original)
	for mi: MeshInstance3D in _armor_meshes:
		if is_instance_valid(mi):
			# The original backpack and headlamp stay on under either shell.
			match mi.name.to_lower():
				"zenith_level_2_armour":
					mi.visible = on and item == "light-armor"
				"zenith_level_3_armour":
					mi.visible = on and item in ["heavy-armor", "modular-armor", "power-armor", "power-armor-mk2"]
				_:
					mi.visible = on


func set_char_color(col: Color) -> void:
	_char_color = col
	for sm: ShaderMaterial in _masked_mats:
		if is_instance_valid(sm):
			sm.set_shader_parameter("char_color", col)


func set_night(night: float) -> void:
	_night = night
	var energy := 1.0 + 2.5 * clampf(night, 0.0, 1.0)
	for sm: ShaderMaterial in _light_mats:
		if is_instance_valid(sm):
			sm.set_shader_parameter("emission_energy", energy)


func kick(_strength := 1.0) -> void:
	_fire_timer = 0.17
	if _anim_player != null and _anim_player.has_animation("Pistol_Fire") and not running and not mining and not dead:
		_anim_player.play("Pistol_Fire", 0.05)
		_current_anim = "Pistol_Fire"
	if _pistol_anim != null and _pistol_anim.has_animation("Pistol_Arm"):
		_pistol_anim.stop()
		_pistol_anim.play("Pistol_Arm")


func step(delta: float, distance: float) -> void:
	if _anim_player == null or _root == null:
		return
	var nat := _nat()
	if nat != null:
		var st: Dictionary = nat.call(&"gltf_step_math", delta, distance, running, mining, aiming, firing, dead,
			_speed, _combat, _fire_timer, _fall, _run_phase, footfalls, right_foot)
		_speed = float(st["speed"])
		_combat = float(st["combat"])
		_fire_timer = float(st["fire_timer"])
		_fall = float(st["fall"])
		_root.rotation.x = float(st["root_rot_x"])
		_root.position = st["root_pos"] as Vector3
		_run_phase = float(st["run_phase"])
		footfalls = int(st["footfalls"])
		right_foot = bool(st["right_foot"])
		stride = float(st["stride"])
		if dead:
			if _anim_player.is_playing():
				_anim_player.pause()
			_update_tools(false, false)
			return
		var hold_pickaxe: bool = bool(st["hold_pickaxe"])
		var hold_pistol: bool = bool(st["hold_pistol"])
		var choice: int = int(st["anim_choice"])
		var rate: float = float(st["anim_rate"])
		match choice:
			1:
				_play_anim("Mining", rate)
			2:
				_play_anim("Pistol Movement", rate)
			3:
				_play_anim("Movement_Forwards", rate)
			4:
				if _anim_player.has_animation("Pistol_Fire"):
					_play_anim("Pistol_Fire", 1.0)
				else:
					_play_anim("Pistol_Aim", 1.0)
			5:
				_play_anim("Pistol_Aim", 1.0)
			_:
				if _current_anim == _idle_name and _anim_player.is_playing():
					var pos := _anim_player.current_animation_position
					if pos + 0.05 < _last_anim_pos:
						_idle_cycles += 1
						if _idle_cycles % 5 == 4 and _anim_player.has_animation("Idle2"):
							_idle_name = "Idle2"
						elif _idle_cycles % 9 == 8 and _anim_player.has_animation("Idle3"):
							_idle_name = "Idle3"
						else:
							_idle_name = "Idle1"
					_last_anim_pos = pos
				else:
					_idle_name = "Idle1"
					_last_anim_pos = 0.0
				_play_anim(_idle_name, 1.0)
		_update_tools(hold_pickaxe, hold_pistol)
		return
	var dt := maxf(delta, 0.0001)
	var ks := 1.0 - exp(-dt * 10.0)
	_speed += (clampf(distance / dt, -90.0, 90.0) - _speed) * ks
	if aiming or firing:
		_combat = CharacterAnim.COMBAT_SECONDS
	else:
		_combat = maxf(0.0, _combat - delta)
	_fire_timer = maxf(0.0, _fire_timer - delta)
	_fall = move_toward(_fall, 1.0 if dead else 0.0, delta / CharacterAnim.FALL_SECONDS if dead else delta * 2.0)

	if _fall > 0.0:
		var f := _fall * _fall
		_root.rotation.x = 1.42 * f
		_root.position = Vector3(0.0, 0.32 * f, 0.18 * f)
	else:
		_root.rotation.x = 0.0
		_root.position = Vector3.ZERO

	if dead:
		if _anim_player.is_playing():
			_anim_player.pause()
		_update_tools(false, false)
		return

	var hold_pickaxe := false
	var hold_pistol := false

	if mining and not running and not aiming:
		hold_pickaxe = true
		_play_anim("Mining", 0.5 / CharacterAnim.MINE_LOOP)
	elif running:
		var turn := distance / CharacterAnim.RUN_LOOP * TAU
		var half := floori(_run_phase / PI)
		_run_phase = fposmod(_run_phase + turn, TAU)
		var now_half := floori(_run_phase / PI)
		if now_half != half:
			footfalls += 1
			right_foot = (now_half if turn > 0.0 else half) == 0
		stride = _run_phase / TAU
		var rate := clampf(absf(_speed) / CharacterAnim.RUN_SPEED, 0.35, 2.2)
		if _speed < -0.5:
			rate = -rate
		if aiming or _combat > 0.0:
			hold_pistol = true
			_play_anim("Pistol Movement", rate)
		else:
			_play_anim("Movement_Forwards", rate)
	elif aiming or firing or _fire_timer > 0.0:
		hold_pistol = true
		if _fire_timer > 0.0 and _anim_player.has_animation("Pistol_Fire"):
			_play_anim("Pistol_Fire", 1.0)
		else:
			_play_anim("Pistol_Aim", 1.0)
	elif _combat > 0.0:
		hold_pistol = true
		_play_anim("Pistol_Aim", 1.0)
	else:
		if _current_anim == _idle_name and _anim_player.is_playing():
			var pos := _anim_player.current_animation_position
			if pos + 0.05 < _last_anim_pos:
				_idle_cycles += 1
				if _idle_cycles % 5 == 4 and _anim_player.has_animation("Idle2"):
					_idle_name = "Idle2"
				elif _idle_cycles % 9 == 8 and _anim_player.has_animation("Idle3"):
					_idle_name = "Idle3"
				else:
					_idle_name = "Idle1"
			_last_anim_pos = pos
		else:
			_idle_name = "Idle1"
			_last_anim_pos = 0.0
		_play_anim(_idle_name, 1.0)

	_update_tools(hold_pickaxe, hold_pistol)


func _play_anim(anim_name: String, speed_scale: float) -> void:
	if _anim_player == null or not _anim_player.has_animation(anim_name):
		return
	if _current_anim != anim_name or not _anim_player.is_playing():
		# Playback's per-clip multiplier composes with the existing signed movement rate.
		_anim_player.play(anim_name, BLEND_TIME, float(_loop_rates.get(anim_name, 1.0)))
		_current_anim = anim_name
	_anim_player.speed_scale = speed_scale


func _update_tools(hold_pickaxe: bool, hold_pistol: bool) -> void:
	pickaxe_shown = hold_pickaxe
	gun_shown = hold_pistol
	if _pickaxe_node != null and is_instance_valid(_pickaxe_node):
		var want_parent := _att_weapon if hold_pickaxe else _att_pickaxe_back
		if want_parent != null and _pickaxe_node.get_parent() != want_parent:
			_reparent_tool(_pickaxe_node, want_parent, PICKAXE_HELD_XFORM if hold_pickaxe else PICKAXE_HOLSTER_XFORM)
		_pickaxe_node.visible = not tools_hidden
	if _pistol_node != null and is_instance_valid(_pistol_node):
		var want_parent := _att_weapon if hold_pistol else _att_weapon_back
		if want_parent != null and _pistol_node.get_parent() != want_parent:
			_reparent_tool(_pistol_node, want_parent, PISTOL_HELD_XFORM if hold_pistol else PISTOL_HOLSTER_XFORM)
		_pistol_node.visible = not tools_hidden
	if _gun_node != null and is_instance_valid(_gun_node):
		_gun_node.visible = hold_pistol and not tools_hidden


static func _reparent_tool(node: Node3D, parent_node: Node3D, local_xform: Transform3D) -> void:
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	parent_node.add_child(node)
	node.transform = local_xform


## World-space muzzle position when the gun (or pistol) is held and visible, else null. In this node's
## world, which avatar.gd lifts onto the hills by its position (the rig's shader doesn't lift).
func muzzle_world_position():
	if _muzzle_marker != null and is_instance_valid(_muzzle_marker) and gun_shown and not tools_hidden and _muzzle_marker.is_inside_tree():
		return _muzzle_marker.global_position
	return null


## Local frame (in CharacterGltf space) for a CharacterPoints bone or point name, or null.
func point_frame(point_name: String):
	if _skeleton == null:
		return null
	if point_name == "muzzle":
		var mp: Variant = muzzle_world_position()
		if mp is Vector3:
			return Transform3D(Basis.IDENTITY, to_local(mp as Vector3) if is_inside_tree() else (mp as Vector3))
		return null
	var bone_name := ""
	var offset := Vector3.ZERO
	var basis := Basis.IDENTITY
	match point_name:
		"head_top":
			bone_name = "Head"
			offset = Vector3(0.0, 0.25, 0.0)
		"eyes":
			bone_name = "Head"
			offset = Vector3(0.0, 0.12, -0.10)
		"chest":
			bone_name = "Spine.003"
			offset = Vector3(0.0, 0.0, -0.14)
		"right_hip":
			bone_name = "Pelvis"
			offset = Vector3(0.16, 0.0, 0.0)
		"left_hip":
			bone_name = "Pelvis"
			offset = Vector3(-0.16, 0.0, 0.0)
		"right_hand", "left_hand":
			bone_name = str(BONE_MAP.get(point_name, ""))
			basis = Basis(Vector3.RIGHT, -PI / 2.0)
		_:
			bone_name = str(BONE_MAP.get(point_name, ""))
	if bone_name == "":
		return null
	var idx := _skeleton.find_bone(bone_name)
	if idx < 0:
		return null
	var skel_xform := _local_xform_of(_skeleton)
	var nat := _nat()
	if nat != null:
		return nat.call(&"gltf_compose_point_frame", skel_xform, _skeleton.get_bone_global_pose(idx), basis, offset)
	return skel_xform * _skeleton.get_bone_global_pose(idx) * Transform3D(basis, offset)


func _local_xform_of(node: Node3D) -> Transform3D:
	var nat := _nat()
	if nat != null:
		var chain: Array = []
		var cur: Node = node
		while cur != null and cur != self:
			if cur is Node3D:
				chain.append((cur as Node3D).transform)
			cur = cur.get_parent()
		return nat.call(&"gltf_local_xform_chain", chain)
	var xf := Transform3D.IDENTITY
	var cur: Node = node
	while cur != null and cur != self:
		if cur is Node3D:
			xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf


func height() -> float:
	return _rest_height
