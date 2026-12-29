extends RefCounted
## Factorio's flipped buildings: only the pumpjack, the burner mining drill and the recycler have mirrored
## pictures (their prototypes' `graphics_set_flipped`, 2.1); every other building keeps its look when it is
## flipped, only its pipes and drops change sides. A record of one that stands flipped carries `extra.mi`
## (world_chunk.lua), and is drawn with a mirrored copy of its model: the meshes themselves are mirrored across
## x = 0 and wound the other way, their normals and tangents with them, so every instance keeps a plain turn (a
## MultiMesh can't turn single instances inside out) and the levels, stand-ins, contact rings and far copies made
## from the mesh are mirrored by themselves. The copy goes by the model's name with MARK before its "@pack"
## ("pumpjack~mi@builtin:fue5"): model_library.gd's tables all go by that name.
## `--flipped-buildings=old`: drawn unflipped, and any building's preview mirrored, as before.

const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const MARK := "~mi"
const KEY := "mi"
const PROTOS := {"pumpjack": true, "burner-mining-drill": true, "recycler": true}

static var enabled := not Switches.has("--flipped-buildings=old")
static var _nat: Object = null
static var _nat_tried := false


static func _native() -> Object:
	if not _nat_tried:
		_nat_tried = true
		if NativeLibrary.ensure() and ClassDB.class_exists(&"ModelAssetsNative"):
			var made: Object = ClassDB.instantiate(&"ModelAssetsNative")
			if made != null and made.has_method(&"mirror_surface"):
				_nat = made  # (an older library: unflipped, as before)
	return _nat


## Whether a record with this `extra` is drawn mirrored.
static func drawn(proto_name: String, extra: Dictionary) -> bool:
	return extra.has(KEY) and enabled and PROTOS.has(proto_name) and _native() != null


## A model name's mirrored copy's, and back.
static func marked(name: String) -> String:
	var at := name.find("@")
	return name + MARK if at < 0 else name.substr(0, at) + MARK + name.substr(at)


static func plain(name: String) -> String:
	return name.replace(MARK, "")


static func is_marked(name: String) -> bool:
	return name.contains(MARK)


## The turn (16-way) of a mirrored model for one that stands at `turn` for an entity facing `dir`. Factorio
## mirrors a building across the way it faces: a model turned with its entity keeps its turn; one modelled as it
## looks facing that way (ModelLibrary.FACING_MODELS, turned less than its entity) is mirrored across its own north
## here, and comes half way round for an entity facing east or west.
static func turn(dir: int, turned: int) -> int:
	return posmod(2 * dir - turned, 16)


## `extra` as a flipped one's (a preview's, a planned building's).
static func with_flip(extra: Dictionary) -> Dictionary:
	var out := extra.duplicate()
	out[KEY] = 1
	return out


## A prototype's `eprops` overlay for a flipped one: its fluid connections (`fb`) and where it drops (`vp`) on the
## other side. Not an inserter's vectors: they lie on its middle line, its drop's lane is drop_lane.gd's.
static func props(x: Dictionary) -> Dictionary:
	if not enabled or not (x.has("fb") or x.has("vp")):
		return x
	var out := x.duplicate()
	if x.get("fb") is Array:
		var fb: Array = []
		for c in x["fb"]:
			if c is Array and (c as Array).size() >= 4:
				fb.append([-float(c[0]), float(c[1]), posmod(16 - int(c[2]), 16), c[3]])
		out["fb"] = fb
	var vp: Variant = x.get("vp")
	if vp is Array and (vp as Array).size() >= 2:
		out["vp"] = [-float(vp[0]), float(vp[1])]
	return out


## The arithmetic of a mirrored model, on a job thread (model_library.gd _mirror_job): `surfaces`, an Array a mesh of
## its surfaces' arrays, and `images`, its parts' baked clips (null for none), into `out` the same way round. The
## inputs are only read: the library's copies are its own.
static func work(surfaces: Array, images: Array, out: Dictionary) -> void:
	var nat := _native()
	var meshes: Array = []
	for list: Array in surfaces:
		var done: Array = []
		for arrays: Array in list:
			done.append(nat.call(&"mirror_surface", arrays))
		meshes.append(done)
	var clips: Array = []
	for image: Variant in images:
		clips.append(nat.call(&"mirror_bake", image) if image != null else null)
	out["meshes"] = meshes
	out["images"] = clips


## `src` as a mesh of its mirrored surfaces (`surfaces`, from work). `own_materials`: with materials of its own (a
## moving part's: anim.gd writes the part's motion into them).
static func mesh_of(src: ArrayMesh, surfaces: Array, arrays_meta: StringName, own_materials := Callable()) -> ArrayMesh:
	var out := ArrayMesh.new()
	var kept: Array = []
	for i in src.get_surface_count():
		var arrays: Array = surfaces[i]
		var format := src.surface_get_format(i)
		var flags := format & (Mesh.ARRAY_FLAG_USE_2D_VERTICES | Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS)
		for k in 4:
			flags |= format & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + k * Mesh.ARRAY_FORMAT_CUSTOM_BITS))
		out.add_surface_from_arrays(src.surface_get_primitive_type(i), arrays, [], {}, flags)
		var material := src.surface_get_material(i)
		out.surface_set_material(i, own_materials.call(material) if own_materials.is_valid() else material)
		out.surface_set_name(i, src.surface_get_name(i))
		kept.append(arrays)
	for meta in src.get_meta_list():
		out.set_meta(meta, src.get_meta(meta))
	out.set_meta(arrays_meta, kept)
	if src.custom_aabb.has_volume():
		out.custom_aabb = box(src.custom_aabb)
	return out


static func box(b: AABB) -> AABB:
	return AABB(Vector3(-b.end.x, b.position.y, b.position.z), b.size)


static func rect(r: Rect2) -> Rect2:
	return Rect2(Vector2(-r.end.x, r.position.y), r.size)


## A model's feet (contact_shade.gd META: [[Rect2, corner radius, ...], ...]) mirrored.
static func feet(of: Array) -> Array:
	var out: Array = []
	for f: Array in of:
		var g := f.duplicate()
		g[0] = rect(f[0])
		out.append(g)
	return out


## A moving part's place and motion mirrored: turned about the mirrored axis, the other way round. `clip`: its baked
## bones' picture mirrored (work), or null.
static func move_part(part: Object, clip: Image) -> void:
	var m := Transform3D(Basis.from_scale(Vector3(-1.0, 1.0, 1.0)), Vector3.ZERO)
	var pivot: Transform3D = part.get("pivot")
	var axis: Vector3 = part.get("axis")
	var slide: Vector3 = part.get("slide")
	part.set("pivot", m * pivot * m)
	part.set("axis", Vector3(axis.x, -axis.y, -axis.z))
	part.set("slide", Vector3(-slide.x, slide.y, slide.z))
	var bake: Dictionary = part.get("bake")
	if clip == null:
		return
	bake = bake.duplicate()
	bake["image"] = clip
	bake["tex"] = ImageTexture.create_from_image(clip)
	if bake.has("action_anchor"):
		var at: Vector3 = bake["action_anchor"]
		bake["action_anchor"] = Vector3(-at.x, at.y, at.z)
	part.set("bake", bake)
