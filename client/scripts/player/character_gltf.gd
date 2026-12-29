extends Node3D
## Live Skeleton3D + AnimationPlayer character loaded from a rigged glTF/GLB (Vasillo's engineer,
## armor overlay, holstered/held pickaxe and animated pistol, and player-color masks).
## rig-weapons: Factorio's character draws one gun for every hand weapon (its idle_gun / running_gun
## sheets, character-animations.lua), shown only while it shoots; set_gun() puts that gun in the hand
## (the Weapon bone) instead of the pack's pistol (`--rig-gun=pistol` = the pistol, holstered, as before).
## A submachine gun (`weapon`) is the pack's character-smg with the character's SMG_ clips, where the pack has both.

const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ModelFile := preload("res://scripts/world/model_file.gd")
const ModelTextures := preload("res://scripts/world/model_textures.gd")
const CharacterAnim := preload("res://scripts/player/character_anim.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SmgRunAim := preload("res://scripts/player/smg_run_aim.gd")
const CHARACTER_SHADER: Shader = preload("res://shaders/character_rig.gdshader")
const HELD_GUN_SHADER: Shader = preload("res://shaders/held_gun.gdshader")

const LOAD_FAILED := -1
const LOAD_PENDING := 0
const LOAD_READY := 1

const SELF_LAYER := 1 << 19
const PICKAXE_HELD_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PICKAXE_HOLSTER_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PISTOL_HELD_XFORM := Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)
const PISTOL_HOLSTER_XFORM := Transform3D(Basis(Vector3.RIGHT, -PI / 2.0), Vector3.ZERO)
const PISTOL_MUZZLE_LOCAL := Vector3(0.0, 0.167, -0.210)
const SMG_MUZZLE_LOCAL := Vector3(0.0, 0.150, -0.599)
const LINEAR_COLOR := "zenith_linear_base_color"  # a material's glTF extra: its base colour texture holds linear values
const SMG_ITEM := "submachine-gun"
## The clips a submachine gun plays in place of the pistol's.
const SMG_CLIPS := {"Pistol Movement": "SMG_Movement", "Pistol_Aim": "SMG_Aim", "Pistol_Fire": "SMG_Fire"}
const DEFAULT_COLOR := Color(0.869, 0.5, 0.13, 1.0)
const BLEND_TIME := 0.12
const PLANT_SAMPLES := 64  # places in a run clip looked at for its planted feet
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
## The selected gun's item name (avatar.gd).
var weapon := ""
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
## The miner's helmet with its lamp and the backpack. Factorio draws them on the engineer without armour
## (its level 1 look) and keeps them under every armour, so they are always on, whatever the mesh's name says.
const PLAIN_GEAR := "level_1_armour"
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
## The pack's submachine gun, in the hand while one is shot; null without it or without the clips for it.
var _smg_node: Node3D = null
var _smg_anim: AnimationPlayer = null
var _smg_muzzle: Node3D = null
var _smg_run: SmgRunAim = null  # keeps it on the target while running, null without the pack's clips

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
var _async_job_id := -1
var _async_job: _AsyncLoadJob = null
static var _tools_nat: RefCounted = null
## The footfalls from the run clip's own place (_count_plants) rather than the distance: `--footfalls=old`.
static var plant_count := Switches.value("--footfalls") != "old"
## Run clip -> where in its loop (0 to 1) each foot is planted: [right, left]. Empty: the clip can't say.
var _plants := {}
## Whether prints and dust wait for the foot to leave the ground (take_lifts): the clips' feet slide a tile or so
## while they are down, so a print from the footfall was left behind by the boot. `--footfalls=lowest`: at the
## footfall, as before.
static var lift_marks := plant_count and Switches.value("--footfalls") != "lowest"
## Run clip -> for the right foot and the left: where in the loop it leaves the ground and where its sole's middle
## is then (tiles right of and ahead of the body), run forwards and run backwards.
var _soles := {}
var _lifts: Array = []
## The boot ahead of the ankle and behind it, and how far up a sole still touches the ground (tiles).
const TOE := 0.25
const HEEL := 0.09
const SOLE_TOUCH := 0.045
var _run_clip := ""  # the run clip the last step played, "" when it didn't run
var _run_at := 0.0  # where in it the frame drawn after that step is, 0 to 1
static var _gltf_char_cache := {}  # String path -> [int ModelPacks.version, bool ok]
static var _gltf_char_parses := 0


## Off-main-thread GLB parse + companion PNG/WEBP CPU image read (JobPool worker only;
## no SceneTree or generate_scene calls here; the models' textures are made as every model's are, read).
class _AsyncLoadJob extends RefCounted:
	var char_path := ""
	var pickaxe_path := ""
	var pistol_path := ""
	var smg_path := ""
	var char_doc: GLTFDocument = null
	var char_state: GLTFState = null
	var char_ok := false
	var pick_doc: GLTFDocument = null
	var pick_state: GLTFState = null
	var pick_ok := false
	var pistol_doc: GLTFDocument = null
	var pistol_state: GLTFState = null
	var pistol_ok := false
	var smg_doc: GLTFDocument = null
	var smg_state: GLTFState = null
	var images := {}

	## The model at `path` read into `state` with `doc` (Godot builds the scene with that same `doc`), its pictures
	## mipmapped and its samplers kept, as a building's are (model_textures.gd prepare). Worker-thread safe.
	static func read(doc: GLTFDocument, state: GLTFState, path: String) -> Error:
		var err := ModelFile.append(doc, state, path)
		if err == OK:
			ModelTextures.prepare(path, state)
		return err

	func run() -> void:
		if char_path == "" or not FileAccess.file_exists(char_path):
			return
		var cdoc := GLTFDocument.new()
		var cstate := GLTFState.new()
		if read(cdoc, cstate, char_path) != OK:
			return
		char_doc = cdoc
		char_state = cstate
		char_ok = true
		if pickaxe_path != "" and FileAccess.file_exists(pickaxe_path):
			var pdoc := GLTFDocument.new()
			var pstate := GLTFState.new()
			if read(pdoc, pstate, pickaxe_path) == OK:
				pick_doc = pdoc
				pick_state = pstate
				pick_ok = true
		if pistol_path != "" and FileAccess.file_exists(pistol_path):
			var gdoc := GLTFDocument.new()
			var gstate := GLTFState.new()
			if read(gdoc, gstate, pistol_path) == OK:
				pistol_doc = gdoc
				pistol_state = gstate
				pistol_ok = true
		if smg_path != "" and FileAccess.file_exists(smg_path):
			var sdoc := GLTFDocument.new()
			var sstate := GLTFState.new()
			if read(sdoc, sstate, smg_path) == OK:
				smg_doc = sdoc
				smg_state = sstate
		var base_dir := char_path.get_base_dir()
		if base_dir == "":
			return
		var lower_map := _scan_dir_lower(base_dir)
		images["mask0"] = _read_image(base_dir, lower_map, "char_level_0_Mask.png")
		images["mask1"] = _read_image(base_dir, lower_map, "level_1_mask.png")
		images["light_mask"] = _read_image(base_dir, lower_map, "light_mask.png")
		images["power_mask"] = _read_image(base_dir, lower_map, "power_mask.png")
		images["power_base"] = _read_image(base_dir, lower_map, "power_base.png")
		images["suit_base"] = _read_image(base_dir, lower_map, "power_suit_base.png")
		images["power_suit"] = _read_image(base_dir, lower_map, "power_suit_mask.png")
		var shell := _read_image(base_dir, lower_map, "Armour_Mask.webp")
		if shell == null:
			shell = _read_image(base_dir, lower_map, "armour_mask.png")
		images["shell_mask"] = shell

	static func _scan_dir_lower(dir_path: String) -> Dictionary:
		var out := {}
		var d := DirAccess.open(dir_path)
		if d == null:
			return out
		d.list_dir_begin()
		var entry := d.get_next()
		while entry != "":
			if not d.current_is_dir():
				out[entry.to_lower()] = dir_path.path_join(entry)
			entry = d.get_next()
		d.list_dir_end()
		return out

	static func _read_image(dir_path: String, lower_map: Dictionary, filename: String) -> Image:
		var full := dir_path.path_join(filename)
		if not FileAccess.file_exists(full):
			full = str(lower_map.get(filename.to_lower(), ""))
		if full == "" or not FileAccess.file_exists(full):
			return null
		var img := Image.load_from_file(full)
		if img == null or img.is_empty():
			return null
		return img


func _exit_tree() -> void:
	cancel_async_load()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		cancel_async_load()


static func _nat() -> RefCounted:
	if _tools_nat == null and ClassDB.class_exists(&"PlayerToolsNative"):
		_tools_nat = ClassDB.instantiate(&"PlayerToolsNative")
	return _tools_nat


static func invalidate_gltf_character_cache(path := "") -> void:
	if path == "":
		_gltf_char_cache.clear()
	else:
		_gltf_char_cache.erase(path)


## True when `path` is a .glb or .gltf that carries both a skin and at least one animation.
## Cached by source path and ModelPacks.version so repeated signals/queries avoid sync JSON parses
## and repeated failed opens/parses until the pack generation changes or the cache is invalidated.
static func is_gltf_character(path: String) -> bool:
	if path == "":
		return false
	var pack_ver: int = ModelPacks.version
	var cached: Variant = _gltf_char_cache.get(path)
	if cached is Array and int((cached as Array)[0]) == pack_ver:
		return bool((cached as Array)[1])
	var ok := _probe_gltf_character(path)
	_gltf_char_cache[path] = [pack_ver, ok]
	return ok


static func _probe_gltf_character(path: String) -> bool:
	if not FileAccess.file_exists(path):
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
		_gltf_char_parses += 1
		parsed = JSON.parse_string(text)
	elif ext == "gltf":
		var text := FileAccess.get_file_as_string(path)
		if text != "":
			_gltf_char_parses += 1
			parsed = JSON.parse_string(text)
	else:
		return false
	if not (parsed is Dictionary):
		return false
	var doc: Dictionary = parsed
	var skins: Variant = doc.get("skins", [])
	var anims: Variant = doc.get("animations", [])
	return skins is Array and not (skins as Array).is_empty() and anims is Array and not (anims as Array).is_empty()


func start_async_load(char_path: String, pickaxe_path: String, pistol_path: String, smg_path := "") -> bool:
	cancel_async_load()
	if char_path == "" or not FileAccess.file_exists(char_path):
		return false
	_pack_loops = _loops_for(char_path)
	var job := _AsyncLoadJob.new()
	job.char_path = char_path
	job.pickaxe_path = pickaxe_path
	job.pistol_path = pistol_path
	job.smg_path = smg_path
	_async_job = job
	_async_job_id = JobPool.submit(job.run, JobPool.NEAR, "character gltf", job)
	return true


func is_async_loading() -> bool:
	return _async_job_id >= 0


func poll_async_load() -> int:
	if _async_job_id < 0 or _async_job == null:
		return LOAD_FAILED
	if not JobPool.is_done(_async_job_id):
		return LOAD_PENDING
	return LOAD_READY if _async_job.char_ok else LOAD_FAILED


## Main-thread completion: generates scenes from the worker's GLTFState and uploads textures.
func finish_async_load(next_part := Callable()) -> bool:
	if _async_job_id < 0 or _async_job == null:
		return false
	JobPool.finish(_async_job_id)
	_async_job_id = -1
	var job := _async_job
	_async_job = null
	unread = true  # as load_character: the character's file can't be read
	if not job.char_ok or job.char_doc == null or job.char_state == null:
		return false
	var scene := _scene_from_gltf(job.char_doc, job.char_state)
	unread = scene == null
	var pick_scene := _scene_from_gltf(job.pick_doc, job.pick_state) if job.pick_ok and job.pick_doc != null and job.pick_state != null else null
	var pistol_scene := _scene_from_gltf(job.pistol_doc, job.pistol_state) if job.pistol_ok and job.pistol_doc != null and job.pistol_state != null else null
	var smg_scene := _scene_from_gltf(job.smg_doc, job.smg_state)
	# A pickaxe or gun that can't be read: the next pack's, as load_character does.
	if pick_scene == null and job.pickaxe_path != "":
		pick_scene = _load_part(job.pickaxe_path, next_part)
	if pistol_scene == null and job.pistol_path != "":
		pistol_scene = _load_part(job.pistol_path, next_part)
	if smg_scene == null and job.smg_path != "":
		smg_scene = _load_part(job.smg_path, next_part)
	var textures := {}
	for key: String in job.images:
		var img: Variant = job.images[key]
		if img is Image and not (img as Image).is_empty():
			textures[key] = ImageTexture.create_from_image(img as Image)
	return _assemble_loaded(scene, job.char_path, textures, pick_scene, pistol_scene, smg_scene)


func cancel_async_load() -> void:
	if _async_job_id >= 0:
		if not JobPool.cancel(_async_job_id):
			JobPool.release(_async_job_id)
		_async_job_id = -1
	_async_job = null


## load_character() failed because the character's file can't be read.
var unread := false


func load_character(char_path: String, pickaxe_path: String, pistol_path: String, next_part := Callable(),
		smg_path := "") -> bool:
	cancel_async_load()
	_clear_loaded()
	var scene := _load_gltf_scene(char_path)
	unread = scene == null
	if scene == null:
		return false
	var base_dir := char_path.get_base_dir()
	var shell_mask := _load_companion_texture(base_dir, "Armour_Mask.webp")
	if shell_mask == null:
		shell_mask = _load_companion_texture(base_dir, "armour_mask.png")
	var textures := {
		"mask0": _load_companion_texture(base_dir, "char_level_0_Mask.png"),
		"mask1": _load_companion_texture(base_dir, "level_1_mask.png"),
		"light_mask": _load_companion_texture(base_dir, "light_mask.png"),
		"power_mask": _load_companion_texture(base_dir, "power_mask.png"),
		"power_base": _load_companion_texture(base_dir, "power_base.png"),
		"suit_base": _load_companion_texture(base_dir, "power_suit_base.png"),
		"power_suit": _load_companion_texture(base_dir, "power_suit_mask.png"),
		"shell_mask": shell_mask,
	}
	var pick_scene := _load_part(pickaxe_path, next_part) if pickaxe_path != "" else null
	var pistol_scene := _load_part(pistol_path, next_part) if pistol_path != "" else null
	var smg_scene := _load_part(smg_path, next_part) if smg_path != "" else null
	return _assemble_loaded(scene, char_path, textures, pick_scene, pistol_scene, smg_scene)


static func _free_orphan_scene(node: Node3D) -> void:
	if node != null and is_instance_valid(node):
		if node.is_inside_tree():
			node.queue_free()
		else:
			node.free()


func _assemble_loaded(scene: Node3D, char_path: String, textures: Dictionary,
		pick_scene: Node3D, pistol_scene: Node3D, smg_scene: Node3D = null) -> bool:
	_clear_loaded()
	if scene == null:
		_free_orphan_scene(pick_scene)
		_free_orphan_scene(pistol_scene)
		_free_orphan_scene(smg_scene)
		return false
	_root = scene
	add_child(_root)
	_skeleton = _find_node(_root, "Skeleton3D") as Skeleton3D
	_anim_player = _find_node(_root, "AnimationPlayer") as AnimationPlayer
	if _skeleton == null or _anim_player == null:
		_clear_loaded()
		_free_orphan_scene(pick_scene)
		_free_orphan_scene(pistol_scene)
		_free_orphan_scene(smg_scene)
		return false

	var mask0: Texture2D = textures.get("mask0") as Texture2D
	var mask1: Texture2D = textures.get("mask1") as Texture2D
	var light_mask: Texture2D = textures.get("light_mask") as Texture2D
	var power_mask: Texture2D = textures.get("power_mask") as Texture2D
	var power_base: Texture2D = textures.get("power_base") as Texture2D
	var suit_base: Texture2D = textures.get("suit_base") as Texture2D
	var power_suit: Texture2D = textures.get("power_suit") as Texture2D
	var shell_mask: Texture2D = textures.get("shell_mask") as Texture2D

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
			mi.visible = _armor_on or lname == PLAIN_GEAR
		var heavy := lname == "zenith_level_3_armour"
		var alternate := power_mask if heavy else (null if is_armor else power_suit)
		_convert_mesh_materials(mi, mask, alternate, power_base if heavy else suit_base)

	_pack_loops = _loops_for(char_path)
	_setup_animations()
	_measure_plants()
	_setup_attachments_scenes(pick_scene, pistol_scene)
	_setup_smg(smg_scene)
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
	_plants.clear()
	_soles.clear()
	_run_clip = ""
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
	_smg_node = null
	_smg_anim = null
	_smg_muzzle = null
	_smg_run = null
	_current_anim = ""
	_idle_name = "Idle1"
	_last_anim_pos = 0.0
	_idle_cycles = 0
	_pack_loops.clear()
	_loop_rates.clear()


static func _scene_from_gltf(doc: GLTFDocument, state: GLTFState) -> Node3D:
	if doc == null or state == null:
		return null
	var root := doc.generate_scene(state)
	if root is Node3D:
		return root as Node3D
	if root != null:
		root.free()
	return null


static func _load_gltf_scene(path: String) -> Node3D:
	if path == "" or not FileAccess.file_exists(path):
		return null
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if _AsyncLoadJob.read(doc, state, path) != OK:
		return null
	return _scene_from_gltf(doc, state)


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
			ModelTextures.set_nearest(sm, "albedo", std.albedo_texture)
		if std.normal_enabled and std.normal_texture != null:
			sm.set_shader_parameter("normal_tex", std.normal_texture)
			sm.set_shader_parameter("use_normal_tex", true)
		if std.metallic_texture != null:
			sm.set_shader_parameter("orm_tex", std.metallic_texture)
			sm.set_shader_parameter("use_orm_tex", true)
			ModelTextures.set_nearest(sm, "orm", std.metallic_texture)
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
	var loop_names := ["Idle1", "Idle2", "Idle3", "Movement_Forwards", "Pistol Movement", "Mining",
		"SMG_Movement", "SMG_Fire"]  # (SMG_Fire is one shot of a gun that fires as fast as the clip runs)
	var once_names := ["Pistol_Aim", "Pistol_Fire", "SMG_Aim"]
	for anim_name in _anim_player.get_animation_list():
		var anim := _anim_player.get_animation(anim_name)
		if anim == null:
			continue
		if anim_name in loop_names:
			anim.loop_mode = Animation.LOOP_LINEAR
		elif anim_name in once_names:
			anim.loop_mode = Animation.LOOP_NONE


## The scene of the pickaxe or pistol at `path`, or else of the file `next_part` gives for one that can't be read.
static func _load_part(path: String, next_part: Callable) -> Node3D:
	var scene := _load_gltf_scene(path)
	while scene == null and path != "" and next_part.is_valid():
		path = str(next_part.call(path))
		scene = _load_gltf_scene(path)
	return scene


func _setup_attachments(pickaxe_path: String, pistol_path: String, next_part := Callable()) -> void:
	var pick_scene := _load_part(pickaxe_path, next_part) if pickaxe_path != "" else null
	var pistol_scene := _load_part(pistol_path, next_part) if pistol_path != "" else null
	_setup_attachments_scenes(pick_scene, pistol_scene)


func _setup_attachments_scenes(pick_scene: Node3D, pistol_scene: Node3D) -> void:
	if _skeleton == null:
		_free_orphan_scene(pick_scene)
		_free_orphan_scene(pistol_scene)
		return
	_att_weapon = _make_attachment("Weapon")
	_att_pickaxe_back = _make_attachment("Pickaxe_Attach")
	_att_weapon_back = _make_attachment("Weapon_Attach")

	if pick_scene != null:
		_pickaxe_node = pick_scene
		_pickaxe_node.name = "Pickaxe"
		var target := _att_pickaxe_back if _att_pickaxe_back != null else _root
		target.add_child(_pickaxe_node)
		_pickaxe_node.transform = PICKAXE_HOLSTER_XFORM

	if pistol_scene != null:
		_pistol_node = pistol_scene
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


## The pack's submachine gun in the hand, hidden until it is shot (as set_gun's gun, no holster).
func _setup_smg(scene: Node3D) -> void:
	if scene == null:
		return
	if _att_weapon == null or not SMG_CLIPS.values().all(func(clip: String) -> bool: return _anim_player.has_animation(clip)):
		_free_orphan_scene(scene)
		return
	_smg_node = scene
	_smg_node.name = "SMG"
	_smg_anim = _find_node(_smg_node, "AnimationPlayer") as AnimationPlayer
	_smg_muzzle = _smg_node.find_child("Muzzle", true, false) as Node3D  # the file's own, on the part that kicks
	if _smg_muzzle == null:
		_smg_muzzle = Marker3D.new()
		_smg_muzzle.name = "Muzzle"
		_smg_muzzle.position = SMG_MUZZLE_LOCAL
		_smg_node.add_child(_smg_muzzle)
	_att_weapon.add_child(_smg_node)
	_smg_node.transform = PISTOL_HELD_XFORM
	_smg_node.visible = false
	_linear_colors(_smg_node)
	_smg_run = SmgRunAim.new()
	_smg_run.name = "SmgRunAim"
	if _smg_run.setup(_skeleton, _anim_player, _local_xform_of(_skeleton).basis.inverse() * Vector3.UP):
		_skeleton.add_child(_smg_run)
	else:
		_smg_run.free()
		_smg_run = null


## Vasillo's submachine gun was baked with linear colours, which glTF reads as sRGB: such materials (the pack marks
## them) get a shader that reads the same texture as it is.
static func _linear_colors(gun: Node3D) -> void:
	var made := {}
	var meshes: Array[MeshInstance3D] = []
	_collect_meshes(gun, meshes)
	for mi: MeshInstance3D in meshes:
		for s in (mi.mesh.get_surface_count() if mi.mesh != null else 0):
			var std := mi.mesh.surface_get_material(s) as StandardMaterial3D
			if std == null or not std.has_meta("extras") or not bool((std.get_meta("extras") as Dictionary).get(LINEAR_COLOR, false)):
				continue
			if not made.has(std):
				var sm := ShaderMaterial.new()
				sm.shader = HELD_GUN_SHADER
				sm.resource_name = std.resource_name
				sm.set_shader_parameter("albedo_tex", std.albedo_texture)
				sm.set_shader_parameter("orm_tex", std.metallic_texture)
				sm.set_shader_parameter("normal_tex", std.normal_texture)
				ModelTextures.set_nearest(sm, "albedo", std.albedo_texture)
				ModelTextures.set_nearest(sm, "orm", std.metallic_texture)
				made[std] = sm
			mi.set_surface_override_material(s, made[std])


## The gun in the hand is the pack's submachine gun.
func has_smg() -> bool:
	return weapon == SMG_ITEM and _smg_node != null and is_instance_valid(_smg_node)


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
			var base: Texture2D = entry.alternate if powered else entry.original
			mat.set_shader_parameter("albedo_tex", base)
			ModelTextures.set_nearest(mat, "albedo", base)
	for mi: MeshInstance3D in _armor_meshes:
		if is_instance_valid(mi):
			match mi.name.to_lower():
				"zenith_level_2_armour":
					mi.visible = on and item == "light-armor"
				"zenith_level_3_armour":
					mi.visible = on and item in ["heavy-armor", "modular-armor", "power-armor", "power-armor-mk2"]
				PLAIN_GEAR:
					mi.visible = true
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
		_current_anim = SMG_CLIPS["Pistol_Fire"] if has_smg() else "Pistol_Fire"
		_anim_player.play(_current_anim, 0.05)
	if has_smg():
		if _smg_anim != null and _smg_anim.has_animation("SMG_Arm"):
			_smg_anim.stop()
			_smg_anim.play("SMG_Arm")
	elif _pistol_anim != null and _pistol_anim.has_animation("Pistol_Arm"):
		_pistol_anim.stop()
		_pistol_anim.play("Pistol_Arm")


func step(delta: float, distance: float) -> void:
	if _anim_player == null or _root == null:
		return
	var falls := footfalls
	var right := right_foot
	_lifts.clear()
	_step(delta, distance)
	if _smg_run != null:
		_smg_run.update(delta, running and gun_shown and has_smg() and not dead, firing, _fire_timer > 0.0, aim_twist)
	_count_plants(delta, falls, right)


## The legs' own footfalls. The clip runs by time at a clamped rate, so counted by distance the falls drift
## off the feet. `falls` and `right` are the count before this step; the player moves the clip on by `delta`
## after it, so a foot planted in that stretch is counted now, for the frame that draws it.
func _count_plants(delta: float, falls: int, right: bool) -> void:
	var plants: Array = _plants.get(_current_anim, [])
	if not plant_count or not running or dead or plants.is_empty():
		_run_clip = ""
		return
	var now := _anim_player.current_animation_position / _anim_player.current_animation_length
	if _run_clip != _current_anim:
		_run_clip = _current_anim
		_run_at = now
	# On from where the last step's stretch ended, so none is missed or counted twice.
	var on := delta * _anim_player.get_playing_speed() / _anim_player.current_animation_length
	var travel := on + wrapf(now - _run_at, -0.5, 0.5)
	if travel * on <= 0.0:
		travel = 0.0
	var end := _run_at + travel
	footfalls = falls
	right_foot = right
	var nearest := INF
	for foot in 2:
		var at := float(plants[foot])
		var n := absi(floori(end - at) - floori(_run_at - at)) if travel > 0.0 else absi(ceili(end - at) - ceili(_run_at - at))
		footfalls += n
		var since := fposmod((end - at) * signf(travel), 1.0)
		if n > 0 and since < nearest:
			nearest = since
			right_foot = foot == 0
	_run_at = fposmod(end, 1.0)
	stride = fposmod(end - float(plants[0]), 1.0)
	if _soles.has(_current_anim) and travel != 0.0:
		for foot in 2:
			var lift: Array = _soles[_current_anim][foot][0 if travel > 0.0 else 1]
			var ago := fposmod((end - float(lift[0])) * signf(travel), 1.0) / absf(travel)
			if ago < 1.0:
				_lifts.append([foot == 0, ago, lift[1]])


## The run now says when a foot leaves the ground.
func tells_lifts() -> bool:
	return lift_marks and running and not dead and _soles.has(_current_anim)


## The feet that left the ground in the last step, each [the right one, how far back in that step (0 its end, 1 its
## start), where its sole's middle was: tiles right of and ahead of the body]. Asked once.
func take_lifts() -> Array:
	var out := _lifts
	_lifts = []
	return out


## Where in each run clip a foot is planted (its bone at its lowest) and where it leaves the ground, read from the
## clip's tracks (nothing is played).
func _measure_plants() -> void:
	if not plant_count:
		return
	for clip: String in ["Movement_Forwards", "Pistol Movement", "SMG_Movement"]:
		var anim := _anim_player.get_animation(clip) if _anim_player.has_animation(clip) else null
		if anim == null or anim.length <= 0.0:
			continue
		var feet: Array = []
		for foot: String in ["right_foot", "left_foot"]:
			feet.append(_bone_path(anim, str(BONE_MAP[foot])))
		if (feet[0] as Array).is_empty() or (feet[1] as Array).is_empty():
			continue
		var right := _lowest(feet[0])
		var left := _lowest(feet[1])
		if absf(wrapf(float(right - left) / PLANT_SAMPLES, -0.5, 0.5)) <= 0.2:
			continue
		_plants[clip] = [float(right) / PLANT_SAMPLES, float(left) / PLANT_SAMPLES]
		if lift_marks:
			_soles[clip] = [_sole_lifts(feet[0], right, str(BONE_MAP["right_foot"])), _sole_lifts(feet[1], left, str(BONE_MAP["left_foot"]))]


## `bone_name`'s frames through `anim` (PLANT_SAMPLES of them, in this node's space); [] when the skeleton or the
## clip doesn't move it.
func _bone_path(anim: Animation, bone_name: String) -> Array:
	var bones: Array = []  # [rest, position track, rotation track, scale track], the bone first, then its parents
	var node_path := ""
	for i in anim.get_track_count():
		if anim.track_get_type(i) == Animation.TYPE_ROTATION_3D:
			node_path = String(anim.track_get_path(i).get_concatenated_names())
			break
	var moved := false
	var bone := _skeleton.find_bone(bone_name)
	while bone >= 0:
		var path := NodePath("%s:%s" % [node_path, _skeleton.get_bone_name(bone)])
		var tracks := [anim.find_track(path, Animation.TYPE_POSITION_3D), anim.find_track(path, Animation.TYPE_ROTATION_3D),
			anim.find_track(path, Animation.TYPE_SCALE_3D)]
		moved = moved or int(tracks[1]) >= 0
		bones.append([_skeleton.get_bone_rest(bone)] + tracks)
		bone = _skeleton.get_bone_parent(bone)
	if not moved:
		return []
	var skel := _local_xform_of(_skeleton)
	var out: Array = []
	for k in PLANT_SAMPLES:
		var t := anim.length * k / PLANT_SAMPLES
		var frame := Transform3D.IDENTITY
		for b: Array in bones:
			var rest: Transform3D = b[0]
			var o := anim.position_track_interpolate(b[1], t) if int(b[1]) >= 0 else rest.origin
			var q := anim.rotation_track_interpolate(b[2], t) if int(b[2]) >= 0 else rest.basis.get_rotation_quaternion()
			var s := anim.scale_track_interpolate(b[3], t) if int(b[3]) >= 0 else rest.basis.get_scale()
			frame = Transform3D(Basis(q) * Basis.from_scale(s), o) * frame
		out.append(skel * frame)
	return out


## The sample of `path` where the bone is lowest.
static func _lowest(path: Array) -> int:
	var at := 0
	for k in path.size():
		if (path[k] as Transform3D).origin.y < (path[at] as Transform3D).origin.y:
			at = k
	return at


## _soles' entry for the foot that goes through `path` and is planted at sample `planted`: the toe and the heel
## are where the standing skeleton has them, on the ground ahead of and behind the ankle.
func _sole_lifts(path: Array, planted: int, bone_name: String) -> Array:
	var stand := _local_xform_of(_skeleton) * _skeleton.get_bone_global_rest(_skeleton.find_bone(bone_name))
	var to_foot := stand.affine_inverse()
	var toe := to_foot * Vector3(stand.origin.x, 0.0, stand.origin.z - TOE)
	var heel := to_foot * Vector3(stand.origin.x, 0.0, stand.origin.z + HEEL)
	var low := func(k: int) -> float:
		var foot: Transform3D = path[posmod(k, path.size())]
		return minf((foot * toe).y, (foot * heel).y)
	var ground := INF  # the standing skeleton's, 0; the run's soles dip a little into it, or never come down that far
	for k in path.size():
		ground = minf(ground, low.call(k))
	var out: Array = []
	for way: int in [1, -1]:
		var k := planted
		while absi(k - planted) < path.size() and float(low.call(k + way)) <= maxf(ground, 0.0) + SOLE_TOUCH:
			k += way
		var foot: Transform3D = path[posmod(k, path.size())]
		var tip := foot * toe
		var back := foot * heel
		var half := (TOE + HEEL) * 0.5  # from whichever end still touches to the sole's middle
		var mid := Vector2(tip.x, -tip.z - half) if tip.y <= back.y else Vector2(back.x, -back.z + half)
		out.append([fposmod(float(k) / path.size(), 1.0), mid])
	return out


func _step(delta: float, distance: float) -> void:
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
	if has_smg():
		anim_name = str(SMG_CLIPS.get(anim_name, anim_name))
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
		_gun_node.visible = hold_pistol and not tools_hidden and not has_smg()
	if _smg_node != null and is_instance_valid(_smg_node):
		_smg_node.visible = hold_pistol and not tools_hidden and has_smg()


static func _reparent_tool(node: Node3D, parent_node: Node3D, local_xform: Transform3D) -> void:
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	parent_node.add_child(node)
	node.transform = local_xform


## World-space muzzle position when the gun (or pistol) is held and visible, else null. In this node's
## world, which avatar.gd lifts onto the hills by its position (the rig's shader doesn't lift).
func muzzle_world_position():
	var marker: Node3D = _smg_muzzle if has_smg() else _muzzle_marker
	if marker != null and is_instance_valid(marker) and gun_shown and not tools_hidden and marker.is_inside_tree():
		return marker.global_position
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
