extends SceneTree
## docs/MODEL-PACK-STANDARD.md against the client: the starter pack loads with every part it promises,
## and small changed copies of its models behave as the standard's rules say (what is read, ignored and
## refused). When one of these fails, the page or the client is wrong: change both together.
## godot --headless --path client -s res://tests/pack_standard_test.gd

const Library := preload("res://scripts/world/model_library.gd")
const Packs := preload("res://scripts/world/model_packs.gd")
const Items := preload("res://scripts/world/item_models.gd")
const Creatures := preload("res://scripts/world/creature_models.gd")
const Anim := preload("res://scripts/world/anim.gd")
const Movers := preload("res://scripts/world/movers.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")
const VehicleClips := preload("res://scripts/world/vehicle_clips.gd")
const VehicleKinds := preload("res://scripts/world/vehicle_kinds.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

var checks := 0
var failures := 0
var starter := ""
var dir := ""


func _initialize() -> void:
	TestEnv.isolate("pack-standard")
	_run.call_deferred()


func _run() -> void:
	starter = ProjectSettings.globalize_path("res://").path_join("../model-packs/starter").simplify_path()
	dir = ProjectSettings.globalize_path("user://pack-standard")
	DirAccess.make_dir_recursive_absolute(dir)
	Library.ModelPacks.use([Packs.folder_pack(starter, true)])
	_starter_pack()
	_starter_parts()
	_pieces_and_tiers()
	_refused()
	_homepage()
	_ignored()
	_drawn_wrong()
	_parts_and_clips()
	_vehicle_clips()
	_items()
	print("pack_standard_test: %d checks, %d failures" % [checks, failures])
	TestEnv.clean()
	quit(1 if failures else 0)


func _check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL: ", what)


# --- Reading and changing a model ---------------------------------------------------------------

## `source`'s glTF JSON changed by `edit`, the rest of the file kept, written as `name`.glb; its path.
func _changed(source: String, name: String, edit: Callable) -> String:
	var f := FileAccess.open(starter.path_join(source + ".glb"), FileAccess.READ)
	f.seek(12)
	var size := f.get_32()
	f.get_32()
	var doc: Dictionary = JSON.parse_string(f.get_buffer(size).get_string_from_utf8())
	var rest := f.get_buffer(f.get_length() - f.get_position())
	edit.call(doc)
	var text := JSON.stringify(doc).to_utf8_buffer()
	while text.size() % 4 != 0:
		text.append(0x20)
	var path := dir.path_join(name + ".glb")
	var out := FileAccess.open(path, FileAccess.WRITE)
	for word: int in [0x46546C67, 2, 20 + text.size() + rest.size(), text.size(), 0x4E4F534A]:
		out.store_32(word)
	out.store_buffer(text)
	out.store_buffer(rest)
	out.close()
	return path


func _load(path: String, profile: Dictionary = {}) -> Library.Load:
	var job := Library.Load.new()
	job.path = path
	job.modeller = true
	job.pbr = true
	job.profile = Packs.Motion.parse({"m": profile}).get("m", {}) if not profile.is_empty() else {}
	job.run()
	return job


func _node(doc: Dictionary, name: String) -> Dictionary:
	for n: Dictionary in doc["nodes"]:
		if n["name"] == name:
			return n
	return {}


func _part_names(job: Library.Load) -> Array:
	return job.parts.map(func(p: Array) -> String: return str(p[0]))


func _first(job: Library.Load) -> Array:
	return job.groups[0][1]


# --- The starter pack ---------------------------------------------------------------------------

func _starter_pack() -> void:
	var pack := Packs.folder_pack(starter, true)
	var info: Dictionary = pack["info"]
	_check(info.get("name") == "Starter Pack" and info.get("version") == "1.0.0", "1.4: pack.json is read")
	_check(not info.has("id") and not info.has("preview") and not info.has("standard"),
		"4.2: id, preview and standard are not read by the client yet (gap G10): update the standard when they are")
	var models: Dictionary = pack["models"]
	_check(models.size() == 20 and (pack["items"] as Dictionary).size() == 1, "2.1: 20 models and an item found")
	for name: String in models:
		var mesh := Library.mesh_for(name)
		var top := mesh.get_aabb().end.y if mesh != null else 0.0
		_check(mesh != null and mesh.get_surface_count() > 0 and top > 0.1, "1.4: %s loads" % name)
		_check(Library._source(name).ends_with("model-packs/starter/%s.glb" % name), "11.1: %s comes from the pack" % name)
	for shape: String in Library.PIPE_SHAPES:
		_check(models.has("pipe-" + shape), "9.2: the pipe set has " + shape)
	_check(Items.mesh_for("iron-gear-wheel") != null, "9.8: the item loads")


func _starter_parts() -> void:
	var job := _load(starter.path_join("assembling-machine-1.glb"), _starter_profile())
	_check(job.ok and job.bake.get("animated", false), "8.3: the assembler's clip is read")
	_check(is_equal_approx(float(job.bake.get("duration", 0.0)), 3.2), "8.3: the clip is as long as its last key")
	var names := _part_names(job)
	for name: String in ["anim_spin_gear", "anim_spin_pinion", "anim_press", "anim_baked"]:
		_check(names.has(name), "8.1: the assembler has the part %s (%s)" % [name, names])
	Library.mesh_for("assembling-machine-1")
	var speeds := {}
	for part: Library.AnimPart in Library.parts_for("assembling-machine-1"):
		Anim.setup_part(part)
		speeds[part.kind] = [part.motion, part.rate, part.pivot.origin]
	_check(speeds.has("spin_gear") and speeds["spin_gear"][0] == Anim.MOTION_SPIN
		and is_equal_approx(speeds["spin_gear"][1], -1.0 / 3.5), "8.4: period sets the gear's speed, clockwise from above")
	_check(speeds.has("spin_pinion") and is_equal_approx(speeds["spin_pinion"][1], 1.0 / 1.5), "8.4: a negative speed runs backwards")
	_check(speeds.has("spin_gear") and (speeds["spin_gear"][2] as Vector3).is_equal_approx(Vector3(-0.55, 0.94, -0.35)),
		"8.2: a part turns about its node's origin")
	_check(speeds.has("press") and speeds["press"][0] == Anim.MOTION_CYCLE, "8.4: a bound node of any name cycles")
	var furnace := _load(starter.path_join("stone-furnace.glb"))
	_check(furnace.groups.size() == 2 and furnace.parts.is_empty(), "7.3: a fire is a second surface of a still model")


func _starter_profile() -> Dictionary:
	var info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(starter.path_join("pack.json")))
	return info["animations"]["assembling-machine-1"]


# --- Sections 9 and 11: which file is drawn ------------------------------------------------------

func _pieces_and_tiers() -> void:
	# A pack with a straight yellow belt alone: its curves and its faster belts come from other packs.
	var folder := dir.path_join("yellow")
	DirAccess.make_dir_recursive_absolute(folder)
	DirAccess.copy_absolute(starter.path_join("pipe.glb"), folder.path_join("transport-belt.glb"))
	var files: Dictionary = Packs.folder_pack(folder, true)["models"]
	Library.ModelPacks.use([Packs.folder_pack(folder, true)])
	Library._sources.clear()
	_check(files.size() == 1 and Library._source("transport-belt").contains("/yellow/"), "9: the pack's own belt is drawn")
	for name: String in ["transport-belt-curve-left", "fast-transport-belt", "turbo-transport-belt"]:
		var source := Library._source(name)
		_check(source != "" and not source.contains("/yellow/"), "9, 9.1 (gap G12): %s comes from another pack: %s" % [name, source])
	Library.ModelPacks.use([Packs.folder_pack(starter, true)])
	Library._sources.clear()
	for name: String in ["small-biter", "medium-spitter", "behemoth-worm-turret", "small-wriggler-pentapod"]:
		_check(Creatures.base_model(name).begins_with("big-"), "8.12: %s is drawn from the big one" % name)


# --- Sections 5 and 7.5: files that don't load ---------------------------------------------------

func _refused() -> void:
	for ext: String in ["KHR_draco_mesh_compression", "EXT_meshopt_compression", "KHR_mesh_quantization", "MSFT_texture_dds",
			"KHR_materials_clearcoat"]:
		var path := _changed("pipe", "need-" + ext, func(d: Dictionary) -> void:
			d["extensionsUsed"] = [ext]
			d["extensionsRequired"] = [ext])
		_check(not _load(path).ok, "7.5: a model that requires %s doesn't load" % ext)
	for ext: String in ["KHR_texture_transform", "KHR_materials_emissive_strength", "EXT_texture_webp", "KHR_materials_unlit",
			"KHR_lights_punctual"]:
		var path := _changed("pipe", "need-" + ext, func(d: Dictionary) -> void:
			d["extensionsUsed"] = [ext]
			d["extensionsRequired"] = [ext])
		_check(_load(path).ok, "7.5: a model that requires %s loads" % ext)
	var optional := _changed("pipe", "used-clearcoat", func(d: Dictionary) -> void:
		d["extensionsUsed"] = ["KHR_materials_clearcoat"]
		d["materials"][0]["extensions"] = {"KHR_materials_clearcoat": {"clearcoatFactor": 1.0}})
	_check(_load(optional).ok, "7.5: an optional extension does no harm")


# --- Section 4.2: the pack's page ----------------------------------------------------------------

func _homepage() -> void:
	var read := func(url: Variant) -> String: return str(Packs._parse_info(JSON.stringify({"name": "x", "homepage": url})).get("homepage", ""))
	for url: String in ["https://www.patreon.com/cw/Vasillo", "https://example.com", "https://example.com:8443/a?b=c#d", "https://github.com/a/b"]:
		_check(read.call(url) == url, "4.2: %s is a pack's page" % url)
	for url: Variant in ["http://example.com", "javascript:alert(1)", "file:///C:/x.exe", "https://", "https://a b.com", "https://example.com/\nx", "https://example.com/\n", "https://user@example.com/", " https://example.com",
			"https://example.com/" + "a".repeat(2048), 7, null, ["https://example.com"]]:
		_check(read.call(url) == "", "4.2: %s is no pack's page" % str(url).left(40).c_escape())
	_check(Packs.site_name("https://www.patreon.com/cw/Vasillo") == "Patreon" and Packs.site_name("https://Rusty.example.com/x") == "rusty.example.com"
		and Packs.site_name("https://github.com." + "a".repeat(60) + ".example.com/") == "…" + ("a".repeat(17) + ".example.com"), "4.2: the link is called by its site")
	var res := ProjectSettings.globalize_path("res://")
	for file: String in ["assets/models/packs/fue5", "assets/models/packs/wube3dp", "assets/models/packs/placeholders", "../model-packs/starter", "../model-packs/foundry", "../model-packs/foundry-orbital"]:
		_check(str(Packs._read_info(res.path_join(file).simplify_path(), 0).get("homepage", "")) != "", "4.2: %s has its page" % file.get_file())


# --- Sections 5 to 7: what is ignored ------------------------------------------------------------

func _ignored() -> void:
	var plain := _load(starter.path_join("pipe.glb"))
	var paint := _load(_changed("pipe", "paint", func(d: Dictionary) -> void:
		var a: Dictionary = d["meshes"][0]["primitives"][0]["attributes"]
		a["COLOR_0"] = a["NORMAL"]))
	_check(_first(paint)[Mesh.ARRAY_COLOR] == null, "7.4: vertex colours are ignored")
	var baked := _load(_changed("pipe", "baked", func(d: Dictionary) -> void:
		var a: Dictionary = d["meshes"][0]["primitives"][0]["attributes"]
		a["COLOR_0"] = a["NORMAL"]
		a["TEXCOORD_1"] = a["TEXCOORD_0"]))
	_check(_first(baked)[Mesh.ARRAY_COLOR] != null, "7.4: vertex colours beside a second UV set are kept")
	var lit := _load(_changed("pipe", "light", func(d: Dictionary) -> void:
		d["extensionsUsed"] = ["KHR_lights_punctual"]
		d["extensions"] = {"KHR_lights_punctual": {"lights": [{"type": "point"}]}}
		d["nodes"].append({"name": "Lamp", "extensions": {"KHR_lights_punctual": {"light": 0}}})
		d["scenes"][0]["nodes"].append(1)))
	_check(lit.ok and lit.groups.size() == plain.groups.size() and lit.parts.is_empty(), "7.5: a light in the file is ignored")
	var lines := _load(_changed("pipe", "strip", func(d: Dictionary) -> void:
		d["meshes"][0]["primitives"][0]["mode"] = 5))
	_check(lines.groups.is_empty(), "R5.4: a triangle strip isn't drawn")


func _drawn_wrong() -> void:
	var plain := _first(_load(starter.path_join("pipe-to-ground.glb")))
	var mirrored := _first(_load(_changed("pipe-to-ground", "mirror", func(d: Dictionary) -> void:
		d["nodes"][0]["scale"] = [-1, 1, 1])))
	_check(_facing(plain) > 0.99 and _facing(mirrored) < -0.99, "R5.10 (gap G6): a mirrored object is inside out")
	var extra := _load(_changed("pipe", "lod", func(d: Dictionary) -> void:
		d["nodes"].append({"name": "pipe_LOD1", "mesh": 0})
		d["scenes"][0]["nodes"].append(1)))
	_check((_first(extra)[Mesh.ARRAY_INDEX] as PackedInt32Array).size()
		== 2 * (_first(_load(starter.path_join("pipe.glb")))[Mesh.ARRAY_INDEX] as PackedInt32Array).size(),
		"R5.12: a second level of detail is drawn with the first")


## 1 when a mesh's triangles face the way its normals point (Godot's front is clockwise), -1 when none do.
func _facing(arrays: Array) -> float:
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var n: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var sum := 0.0
	for t in range(0, idx.size(), 3):
		var out := (v[idx[t + 2]] - v[idx[t]]).cross(v[idx[t + 1]] - v[idx[t]])
		sum += signf(out.dot(n[idx[t]] + n[idx[t + 1]] + n[idx[t + 2]]))
	return sum / (idx.size() / 3.0)


# --- Section 8: parts and clips ------------------------------------------------------------------

func _parts_and_clips() -> void:
	var source := "assembling-machine-1"
	var copy := _load(_changed(source, "copy", func(d: Dictionary) -> void:
		_node(d, "Pinion")["name"] = "anim_spin_gear.001"
		_node(d, "Press")["name"] = "anim_glow_panel"))
	_check(copy.parts.size() == 3, "8.2: a .001 copy is a part of its own: %s" % [_part_names(copy)])
	_check(not _part_names(copy).any(func(n: String) -> bool: return n.contains("glow")), "7.3: anim_glow stays in the body")
	_check(Library.anim_kind("anim_spin_gear.001") == "spin_gear" and Library.anim_kind("anim_spin_gear2") == "spin_gear",
		"8.2: copy numbers are dropped")
	var nested := _load(_changed(source, "nested", func(d: Dictionary) -> void:
		var at := (d["nodes"] as Array).find(_node(d, "Pinion"))
		_node(d, "Pinion")["name"] = "anim_spin_drill"
		_node(d, "anim_spin_gear")["children"] = [at]
		d["scenes"][0]["nodes"] = (d["scenes"][0]["nodes"] as Array).filter(func(n: Variant) -> bool: return int(n) != at)))
	_check(_part_names(nested).has("anim_spin_gear") and not _part_names(nested).has("anim_spin_drill"),
		"R8.3: a part inside another moves with it")
	var unknown := Library._new_part("anim_wobble", Transform3D.IDENTITY)
	_check(unknown.axis == Vector3.UP and unknown.slide == Vector3.ZERO, "R8.1: an unknown part spins about Y")
	for kind: String in ["spin_flywheel", "wheel_front", "wheel_rear", "wheel_rail", "wheel_track"]:
		_check(Library._new_part("anim_" + kind, Transform3D.IDENTITY).axis == Vector3.RIGHT, "8.2, 8.6: %s turns about X" % kind)
	for kind: String in ["spin_crank", "rock_beam", "spin_flywheel_ns", "engine_fan"]:
		_check(Library._new_part("anim_" + kind, Transform3D.IDENTITY).axis == Vector3.BACK, "8.2, 8.6: %s turns about Z" % kind)
	var clash := _changed(source, "clash", func(d: Dictionary) -> void:
		var other: Dictionary = (d["animations"][0] as Dictionary).duplicate(true)
		other["name"] = "other"
		d["animations"].append(other))
	_check(not _load(clash).bake.get("animated", false), "R8.4: two actions on one object: nothing moves")
	_check(_load(clash, {"clip": "other"}).bake.get("animated", false), "R8.4: clip picks one, and it moves")
	var short := _load(_changed(source, "short", func(d: Dictionary) -> void:
		var s: Dictionary = d["animations"][0]["samplers"][0]
		var acc: Dictionary = d["accessors"][int(s["input"])]
		var values: Dictionary = d["accessors"][int(s["output"])]
		acc["count"] = 1
		acc["max"] = [0.0]
		values["count"] = 1))
	_check(not short.bake.get("animated", false), "R8.6: a clip without length doesn't move")


## 8.6: a clip on a car plays in the world too, drawn as one timed instance (a MultiMesh's custom data), and
## a wheel that it moves keeps rolling and steering. With --vehicle-clips=off it is a plain mesh that stands still.
func _vehicle_clips() -> void:
	var pack := dir.path_join("car-pack")
	DirAccess.make_dir_recursive_absolute(pack)
	DirAccess.copy_absolute(starter.path_join("assembling-machine-1.glb"), pack.path_join("car.glb"))
	var info := FileAccess.open(pack.path_join("pack.json"), FileAccess.WRITE)
	info.store_string(JSON.stringify({"name": "Cars", "animations": {"car": {"parts": {
		"spin_gear": {"mode": "spin", "period": 2.0}, "baked": {"drive": "clock"}}}}}))
	info.close()
	Library.ModelPacks.use([Packs.folder_pack(pack, true)])
	var car := ProtoDB.EntityProto.new()
	car.name = "car"
	car.type = "car"
	var layer := Movers.new()
	var was := VehicleClips._steps
	var boxes: Array[AABB] = []
	for steps in [0, 1]:  # a native library that can't step clips, and one that can
		VehicleClips._steps = steps
		var node: Node3D = layer._make_node(car)
		var clip := _clip_of(node)
		_check(clip != null and float((clip.get_meta("part") as Library.AnimPart).bake.get("duration", 0.0)) > 0.0, "8.6: the car's clip is read")
		_check(clip is MultiMeshInstance3D if steps == 1 else clip is MeshInstance3D, "8.6: a car's clip has a clock in the world: %d" % steps)
		_check(Movers._lift_meshes_of(node).has(clip), "8.6: the clip's part stays on the car over hills")
		boxes.append(Movers.pick_box(node, car))
		var anim := VehicleAnim.new()
		anim.attach(1, node, "car")
		var rig: VehicleAnim.Rig = anim._rigs[1]
		_check(rig.pack_parts.size() == 1, "8.6: a named part with an entry in pack.json moves on a car")
		_check(rig.clips.size() == steps, "8.6: the clip is stepped with the car")
		if steps == 1 and rig.clips.size() == 1:
			_check(not rig.clips[0][4], "8.4: drive picks the clock")
		anim.free()
		node.free()
	_check(boxes[0].is_equal_approx(boxes[1]), "8.6: the car is picked as before")
	VehicleClips._steps = was
	layer.free()
	Library.ModelPacks.use([Packs.folder_pack(starter, true)])
	_driven_parts()


func _clip_of(node: Node3D) -> Node3D:
	for child in node.get_children():
		if child.has_meta("part") and (child.get_meta("part") as Library.AnimPart).kind == "baked":
			return child
	return null


## 8.6: a clip that also moves a wheel, a steering part or a track leaves it to the driving; anything else is the clip's.
func _driven_parts() -> void:
	for kept: String in ["anim_wheel_front", "anim_wheel_rear.001", "anim_wheel_rail", "anim_wheel_track", "anim_steer_front", "anim_tread_l"]:
		var path := _changed("assembling-machine-1", "driven", func(d: Dictionary) -> void: _node(d, "Arm")["name"] = kept)
		var kinds := _part_names(_load(path)).map(func(n: String) -> String: return Library.anim_kind(n))
		_check(kinds.has(Library.anim_kind(kept)) and not kinds.has("baked"), "8.6: %s keeps its own motion" % kept)
		VehicleKinds.clips = false
		_check(_part_names(_load(path)).has(Library.BAKED_NODE), "--vehicle-clips=off: the clip takes %s" % kept)
		VehicleKinds.clips = true
	for taken: String in ["Arm", "anim_spin_gear.002", "anim_turret_head", "anim_engine_fan"]:
		var path := _changed("assembling-machine-1", "taken", func(d: Dictionary) -> void: _node(d, "Arm")["name"] = taken)
		_check(_part_names(_load(path)).has(Library.BAKED_NODE), "8.6: the clip moves %s" % taken)


func _items() -> void:
	var plain := Items._read_gltf(starter.path_join("items/iron-gear-wheel.glb"), true, true)
	var scaled := Items._read_gltf(_changed("items/iron-gear-wheel", "scaled", func(d: Dictionary) -> void:
		d["nodes"][0]["scale"] = [0.1, 0.1, 0.1]), true, true)
	_check(plain != null and scaled != null and plain.get_aabb().size.is_equal_approx(scaled.get_aabb().size),
		"R9.10: an item object's own scale is ignored")
	var two := Items._read_gltf(_changed("items/iron-gear-wheel", "two", func(d: Dictionary) -> void:
		var second: Dictionary = (d["nodes"][0] as Dictionary).duplicate(true)
		second["name"] = "second"
		second["translation"] = [0.0, 1.0, 0.0]
		d["nodes"].append(second)
		d["scenes"][0]["nodes"].append(1)), true, true)
	_check(two != null and two.get_aabb().size.y < 0.2, "R9.6: only an item's first object is drawn")
