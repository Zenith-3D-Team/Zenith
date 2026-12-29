extends Node3D
## Arithmetic, decider and selector combinators show what they do, as in Factorio: the symbol of their operation
## (`extra.op`, circuits.lua) on the display on top, and the activity light. Both are dark without power (anim.gd
## `dark`) and frozen (planet_looks.gd), then the display is drawn empty, as FUE5's models have a symbol painted on.
## Factorio lights the light for activity_led_hold_time ticks at a time; the bridge doesn't send when, so it is lit
## while there is power.
##
## The symbols are Factorio's own display pictures, read from the player's install; without it nothing is drawn.
## A mod's combinator shows its own (the game's graphics list, mod_graphics.gd `ents` sy). One drawn as its picture on a
## card (sprite_standins.gd) has the symbol where Factorio puts it on the picture (sp), while there is power.
## They stand upright as seen from the south whichever way the combinator is turned, as in Factorio.
## Combinators are found per chunk when it changes, and the two MultiMeshes filled only when something did.
## Drawn on the built-in packs' models (SPOTS): where a display is on another pack's model isn't known.
## --combinator-display=off: nothing drawn, as before.

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModFiles := preload("res://scripts/world/mod_files.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")
const Switches := preload("res://scripts/switches.gd")
const DISPLAY_SHADER := preload("res://shaders/combinator_display.gdshader")
const LIGHT_SHADER := preload("res://shaders/combinator_light.gdshader")

const SHEET := "__base__/graphics/entity/combinator/combinator-displays.png"
const CELL := Vector2i(30, 22)
## Each symbol's cell in the sheet, in the order of `op`; layer 0 of the texture is the empty display.
const CELLS := {
	"arithmetic-combinator": [[1, 0], [2, 0], [3, 0], [4, 0], [5, 0], [6, 0], [7, 0], [8, 0], [9, 0], [10, 0], [0, 1]],
	"decider-combinator": [[3, 1], [1, 1], [2, 1], [4, 1], [6, 1], [5, 1]],
	"selector-combinator": [[7, 1], [8, 1], [9, 1], [10, 1], [1, 2], [2, 2], [0, 2], [3, 2]],
}
## Pack id -> prototype -> [display's middle, its size (across, along), activity light], on the model facing north.
const SPOTS := {
	"builtin:fue5": {
		"arithmetic-combinator": [Vector3(0.0, 0.666, -0.06), Vector2(0.36, 0.33), Vector3(-0.24, 0.56, -0.53)],
		"decider-combinator": [Vector3(0.0, 0.841, -0.06), Vector2(0.36, 0.33), Vector3(-0.24, 0.755, -0.525)],
	},
	"builtin:placeholders": {
		"arithmetic-combinator": [Vector3(0.0, 0.63, -0.06), Vector2(0.4, 0.35), Vector3(0.23, 0.645, -0.515)],
		"decider-combinator": [Vector3(0.0, 0.78, -0.06), Vector2(0.4, 0.35), Vector3(0.23, 0.795, -0.54)],
		"selector-combinator": [Vector3(0.0, 0.67, -0.06), Vector2(0.4, 0.35), Vector3(0.23, 0.685, -0.52)],
	},
}
const LIGHT_SIZE := 0.34
## Not drawn further from the camera than this, nor where chunks are drawn with less detail (tiles).
const REACH := 128.0
## Whether models changed is looked at this often (seconds), as they come one after the other while a world loads.
const MODELS_EVERY := 0.5

static var enabled := Switches.on("--combinator-display")

var world: WorldMirror
## Chunk -> [display instances, light instances], as the MultiMeshes hold them (16 and 12 numbers each).
var drawn := {}
var _dirty := {}
var _refill := false
var _displays: MultiMeshInstance3D
var _lights: MultiMeshInstance3D
var _layers := {}  # prototype type, or a mod's combinator's name -> the texture layer of its first symbol
var _images: Array[Image] = []  # the texture's layers
var _own_images := 0  # how many of them are Factorio's
var _spots := {}  # [prototype id, the building's own pack] -> SPOTS entry, [] for none
var _models := Vector4i(-1, -1, -1, -1)
var _models_in := 0.0
var _reach := 0.0


func _ready() -> void:
	set_process(enabled)
	if not enabled:
		return
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE
	_displays = _layer(plane, DISPLAY_SHADER, true)
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE * LIGHT_SIZE
	_lights = _layer(quad, LIGHT_SHADER, false)
	world.entities_changed.connect(func(c: Vector2i) -> void: _dirty[c] = true)
	world.ghost_hidden.connect(func(c: Vector2i) -> void: _dirty[c] = true)
	world.animator.dark_changed.connect(_on_dark_changed)


func _layer(mesh: Mesh, shader: Shader, custom: bool) -> MultiMeshInstance3D:
	var mat := ShaderMaterial.new()
	mat.shader = shader
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = custom
	mm.mesh = mesh
	var out := MultiMeshInstance3D.new()
	out.multimesh = mm
	out.material_override = mat
	out.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	out.visible = false
	add_child(out)
	return out


func reset() -> void:
	drawn.clear()
	_dirty.clear()
	_spots.clear()  # by prototype id, another building in another world
	FrameBudget.effects(&"combinators", 0)
	_refill = true


func _on_dark_changed(units: Array) -> void:
	for unit: int in units:
		var r: WorldMirror.Rec = world.entities.get(unit)
		if r != null and drawn.has(r.chunk) and r.extra.has("op"):
			_dirty[r.chunk] = true


func _process(delta: float) -> void:
	_models_in -= delta
	if _models_in <= 0.0:
		_models_in = MODELS_EVERY
		_look_at_models()
	# Chunks to read again (a big base's when the power fails), one at least with each turn.
	var allow := FrameBudget.effects(&"combinators", _dirty.size())
	if allow > 0:
		var t0 := Time.get_ticks_usec()
		for c: Vector2i in _dirty.keys():
			_dirty.erase(c)
			_read_chunk(c)
			if Time.get_ticks_usec() - t0 >= allow:
				break
		FrameBudget.effects_spent(&"combinators", Time.get_ticks_usec() - t0, _dirty.size())
	if _refill:
		_refill = false
		_fill(_displays, 0, 16)
		_fill(_lights, 1, 12)
	var reach := REACH
	if world.far_chunks != null and world.far_chunks.detail_distance() > 0.0:
		reach = minf(reach, world.far_chunks.detail_distance())
	if reach != _reach:
		_reach = reach
		for layer: MultiMeshInstance3D in [_displays, _lights]:
			(layer.material_override as ShaderMaterial).set_shader_parameter("reach", reach)


func _look_at_models() -> void:
	var models := Vector4i(ModelLibrary.generation, ModelLibrary.layout_generation, ModelLibrary.ModelPacks.version, ModGraphics.generation)
	if models == _models:
		return
	if models.w != _models.w and _own_images > 0:
		_images.resize(_own_images)  # another game's list: its mods' symbols read again
		for of: String in _layers.keys():
			if not CELLS.has(of):
				_layers.erase(of)
	_models = models
	_spots.clear()
	for c: Vector2i in drawn:
		_dirty[c] = true


## A chunk's combinators as instances. One whose model has no known display keeps its chunk in `drawn`, for when
## the models change.
func _read_chunk(c: Vector2i) -> void:
	var cv: Object = world.chunks.get(c)
	var recs: Array = RecordScan.having(cv.entities, "op") if cv != null and not RecordScan.none_of(world, c, CELLS.keys()) else []
	if recs.is_empty() or not _load_symbols():
		if drawn.erase(c):
			_refill = true
		return
	var displays := PackedFloat32Array()
	var lights := PackedFloat32Array()
	for r: WorldMirror.Rec in recs:
		var proto: ProtoDB.EntityProto = world.protos.entity(r.proto_id)
		if proto == null or not CELLS.has(proto.type):
			continue
		var op := int(r.extra["op"])
		if op < 1 or op > (CELLS[proto.type] as Array).size():
			continue
		var lit: bool = not world.animator.dark.has(r.unit) and not world.looks.frozen.has(r.unit)
		var spot := _spot(r, proto)
		if spot.is_empty():
			if lit:
				_add_on_card(displays, r, proto, op)
			continue
		var model := ModelLibrary.placed(proto.name, proto.type, r.dir, r.extra, Vector3(r.pos.x, 0.0, r.pos.y))
		var at: Vector3 = model * (spot[0] as Vector3)
		var size: Vector2 = spot[1]
		if posmod(roundi(r.dir / 4.0), 2) == 1:
			size = Vector2(size.y, size.x)  # turned to the east or west, the display's sides change places
		displays.append_array(PackedFloat32Array([size.x, 0.0, 0.0, at.x, 0.0, 1.0, 0.0, at.y, 0.0, 0.0, size.y, at.z,
			float(_first_layer(proto) + op - 1) if lit else 0.0, 1.0 if lit else 0.0,
			size.y / size.x * CELL.x / CELL.y, 0.0]))
		if lit:
			at = model * (spot[2] as Vector3)
			lights.append_array(PackedFloat32Array([1.0, 0.0, 0.0, at.x, 0.0, 1.0, 0.0, at.y, 0.0, 0.0, 1.0, at.z]))
	# A chunk tells of any change in it: every chunk's displays are only uploaded again when these did.
	if drawn.get(c) != [displays, lights]:
		drawn[c] = [displays, lights]
		_refill = true


## The symbol of a combinator drawn as its own picture, where the list has it on that picture; nothing while the
## card isn't there. (Dark, the picture's own empty display shows.)
func _add_on_card(displays: PackedFloat32Array, r: WorldMirror.Rec, proto: ProtoDB.EntityProto, op: int) -> void:
	var listed: Variant = ModGraphics.ents.get(proto.name)
	if not listed is Dictionary or world.ready_mesh(proto, r) != null or not ModelLibrary.entity_ready(proto.name, proto.type, r.extra, r.dir):
		return
	var place := WorldMirror.Wire.array(listed.get("sp"))
	var first := _symbol_cells(proto.name).filter(func(cell: Array) -> bool: return not cell.is_empty())
	var card := SpriteStandins.card(proto.name, r.dir, proto.size(), proto.type)
	if place.size() != 9 or first.is_empty() or card == null:
		return
	var t := on_card(place, Vector2(float(first[0][3]), float(first[0][4])), r.dir, r.pos, card.get_aabb().position.z)
	var b := t.basis
	displays.append_array(PackedFloat32Array([b.x.x, b.y.x, b.z.x, t.origin.x, b.x.y, b.y.y, b.z.y, t.origin.y, b.x.z, b.y.z, b.z.z, t.origin.z,
		float(_first_layer(proto) + op - 1), 1.0, 1.0, 0.0]))


## The transform that lays the flat display (x to the right, z down the picture) on a card at `pos` facing `dir`, `lift`
## in front of its middle: `place` as the list's `sp`, `pixels` the symbol's size.
static func on_card(place: Array, pixels: Vector2, dir: int, pos: Vector2, lift: float) -> Transform3D:
	var way := 1 + posmod(dir / 4, 4) * 2
	var rows := sin(deg_to_rad(SpriteStandins.FACTORIO_PITCH))  # (a card's rows are squashed as the ground's are)
	var size := Vector2(pixels.x, pixels.y * rows) * float(place[0]) / 32.0
	var card := SpriteStandins.transform(pos)
	return Transform3D(Basis(card.basis.x * size.x, card.basis.z, -card.basis.y * size.y),
		card * Vector3(float(place[way]) / 64.0, -float(place[way + 1]) / 64.0 * rows, lift + 0.01))


## The texture layer of the combinator's first symbol; a mod's own pictures are added as it is first seen.
func _first_layer(proto: ProtoDB.EntityProto) -> int:
	if _layers.has(proto.name):
		return _layers[proto.name]
	var cells := _symbol_cells(proto.name)
	var count := (CELLS[proto.type] as Array).size()
	var images: Array[Image] = []
	var sheets := {}
	for i in count:
		var cell: Array = cells[i] if i < cells.size() else []
		if cell.is_empty():
			break
		if not sheets.has(cell[0]):
			sheets[cell[0]] = _read_sheet(str(cell[0]))
		if sheets[cell[0]] == null:
			break
		images.append(_cell_image(sheets[cell[0]], Rect2i(int(cell[1]), int(cell[2]), int(cell[3]), int(cell[4]))))
	_layers[proto.name] = _layers[proto.type]
	if images.size() == count:  # else Factorio's: the list has none for it, or one can't be read
		_layers[proto.name] = _images.size()
		_images.append_array(images)
		_make_texture()
	return _layers[proto.name]


## The list's pictures of a combinator's operations as [file, x, y, width, height] each, [] for none.
static func _symbol_cells(proto_name: String) -> Array:
	var listed: Variant = ModGraphics.ents.get(proto_name)
	var out := []
	var last := []
	for cell: Variant in WorldMirror.Wire.array(listed.get("sy") if listed is Dictionary else null):
		if not cell is Array:
			out.append([])
			continue
		if (cell as Array).size() == 2 and last.size() == 5:
			last = [last[0], cell[0], cell[1], last[3], last[4]]
		elif (cell as Array).size() == 5:
			last = cell
		else:
			last = []
		out.append(last)
	return out


func _spot(r: WorldMirror.Rec, proto: ProtoDB.EntityProto) -> Array:
	var key := [r.proto_id, ModelLibrary.entity_pack(r.extra)]
	if not _spots.has(key):
		var pack := ModelLibrary.drawing_pack(proto.name, proto.type, r.extra, r.dir)
		_spots[key] = (SPOTS.get(str(pack.get("id", "")), {}) as Dictionary).get(proto.name, [])
	return _spots[key]


func _fill(layer: MultiMeshInstance3D, which: int, stride: int) -> void:
	var all := PackedFloat32Array()
	for c: Vector2i in drawn:
		all.append_array(drawn[c][which])
	var n := all.size() / stride
	layer.visible = n > 0
	if n == 0:
		return
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for c: Vector2i in drawn:
		lo = lo.min(Vector2(c) * 32.0)
		hi = hi.max(Vector2(c) * 32.0 + Vector2(32.0, 32.0))
	var mm := layer.multimesh
	mm.instance_count = n
	mm.buffer = all
	mm.custom_aabb = AABB(Vector3(lo.x - 1.0, -64.0, lo.y - 1.0), Vector3(hi.x - lo.x + 2.0, 192.0, hi.y - lo.y + 2.0))


## The display pictures as a texture's layers, each on black; false without the install.
func _load_symbols() -> bool:
	if not _layers.is_empty():
		return true
	var sheet := _read_sheet(SHEET)
	if sheet == null:
		return false
	var cells: Array = [[0, 0]]
	var firsts := {}
	for type: String in CELLS:
		firsts[type] = cells.size()
		cells.append_array(CELLS[type])
	_images.clear()
	for cell: Array in cells:
		_images.append(_cell_image(sheet, Rect2i(Vector2i(int(cell[0]), int(cell[1])) * CELL, CELL)))
	_own_images = _images.size()
	if not _make_texture():
		return false
	_layers = firsts
	return true


static func _read_sheet(file: String) -> Image:
	var sheet := ModFiles.load_image(file)
	if sheet == null or sheet.is_empty():
		return null
	if sheet.is_compressed():
		sheet.decompress()
	sheet.convert(Image.FORMAT_RGBA8)
	return sheet


## A picture of the sheet as a layer: on black, at the size of Factorio's.
static func _cell_image(sheet: Image, from: Rect2i) -> Image:
	var part := Image.create_empty(maxi(1, from.size.x), maxi(1, from.size.y), false, Image.FORMAT_RGBA8)
	part.fill(Color.BLACK)
	part.blend_rect(sheet, from, Vector2i.ZERO)
	if part.get_size() != CELL:
		part.resize(CELL.x, CELL.y)
	part.generate_mipmaps()
	return part


func _make_texture() -> bool:
	var texture := Texture2DArray.new()
	if texture.create_from_images(_images) != OK:
		return false
	(_displays.material_override as ShaderMaterial).set_shader_parameter("symbols", texture)
	return true
