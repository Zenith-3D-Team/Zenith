extends RefCounted
## Corpses that are nothing but a splash on the ground, drawn with Factorio's own corpse picture lying flat, read from
## the player's install. Placeholders' model of Gleba's dead spawners has only the splash's outline, one long strip for
## every column of it with one colour an end: over the crater's ten tiles that shows as striped sheets.
## Another pack's model of them is drawn as it is, and so is Placeholders' without an install or with --corpses=old.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const CreatureModels := preload("res://scripts/world/creature_models.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const Switches := preload("res://scripts/switches.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const PictureShader := preload("res://shaders/corpse_picture.gdshader")

const FILE := "space-age/graphics/entity/gleba-spawner/gleba-spawner-corpse.png"
## Corpse model -> its picture's scale (Factorio's gleba-spawner-corpse and gleba-spawner-corpse-small).
const SCALES := {"gleba-spawner-corpse": 0.9, "gleba-spawner-small-corpse": 0.3}
const HEIGHT := 0.02
const CUTS := 12  # each way, to lie over an add-on's hills

static var old := Switches.value("--corpses") == "old"
static var _task := -1  # reading the picture on a worker thread; -2 once done
static var _read: Array = []  # what that made: the Image, or nothing
static var _texture: ImageTexture
static var _meshes := {}


## Whether the corpse model `model` is to be a picture (as far as there is one).
static func wanted(model: String) -> bool:
	if not SCALES.has(model) or old:
		return false
	var source := ModelLibrary.source_of(model)
	if source == "":
		source = ModelLibrary.source_of(CreatureModels.base_model(model))
	return str(ModelPacks.pack_of(source).get("id", "")) == ModelPacks.LAST_ID


## True while the picture is still being read (asked for by this).
static func coming() -> bool:
	if _task == -1:
		_task = JobPool.task(_load.bind(ItemIcons.factorio_data_dir(), _read), JobPool.FAR, "corpse picture", null, "tex")
		return true
	if _task >= 0 and not JobPool.task_done(_task, "tex"):
		return true
	finish()
	# (The texture is made here, not on the worker: creatures.gd _poll_puddles.)
	if not _read.is_empty():
		_texture = ImageTexture.create_from_image(_read[0])
		_read.clear()
	return false


## Waits for the reading under way, if any.
static func finish() -> void:
	if _task >= 0:
		JobPool.task_finish(_task, "tex")
		_task = -2


## The picture's mesh, flat on the ground, its middle on the corpse's place; null without one.
static func mesh(model: String) -> ArrayMesh:
	if _texture == null or not SCALES.has(model):
		return null
	if not _meshes.has(model):
		var plane := PlaneMesh.new()
		plane.size = Vector2(_texture.get_size()) * float(SCALES[model]) / 32.0
		plane.center_offset.y = HEIGHT
		plane.subdivide_width = CUTS - 1
		plane.subdivide_depth = CUTS - 1
		var out := ArrayMesh.new()
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, plane.get_mesh_arrays())
		var material := ShaderMaterial.new()
		material.shader = PictureShader
		material.render_priority = -1  # on the ground, as the puddles
		material.set_shader_parameter("sheet", _texture)
		out.surface_set_material(0, material)
		_meshes[model] = out
	return _meshes[model]


## An add-on's node of it (api.creatures.make_ragdoll_node), its materials its own; null when it is no picture. The
## picture is waited for: the death was asked about once.
static func node(model: String) -> MeshInstance3D:
	if not wanted(model):
		return null
	if coming():
		finish()
		coming()
	var picture := mesh(model)
	if picture == null:
		return null
	var out := MeshInstance3D.new()
	out.mesh = picture
	out.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := (picture.surface_get_material(0) as ShaderMaterial).duplicate() as ShaderMaterial
	material.set_shader_parameter("on_ground", true)
	out.set_surface_override_material(0, material)
	return out


static func _load(data_dir: String, out: Array) -> void:
	var path := data_dir.path_join(FILE)
	if data_dir == "" or not FileAccess.file_exists(path):
		return
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		return
	image.convert(Image.FORMAT_RGBA8)
	image.fix_alpha_edges()
	image.generate_mipmaps()
	out.append(image)
