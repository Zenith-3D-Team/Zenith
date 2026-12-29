extends Node3D
## Entity ghosts and planner marks, drawn like Factorio's: a ghost (a record with `extra.gh`, the
## prototype it stands for) is that entity's model, or its picture card when it has none (a mod's
## building, as chunk_view.gd draws it built: sprite_standins.gd), else the placeholder box, in a
## translucent blue-white; an entity marked for deconstruction (`extra.d`) gets Factorio's red cross over
## it, one marked for upgrade (`extra.up`) the green upgrade arrow. Per chunk, rebuilt when the
## world redraws the chunk (chunk_view.gd leaves ghosts out).
##
## A ghost is drawn in two passes (owner's I11, "ghost models look rough"): ghost_depth.gdshader
## lays down every ghost's depth, then ghost.gdshader colours only the nearest surface, so a ghost
## is one clean translucent layer instead of its inner faces and the ghosts behind it showing through
## in whatever order they were drawn. Always the full model (a ghost has no levels of detail).

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const PipeCovers := preload("res://scripts/world/pipe_covers.gd")
const InserterArms := preload("res://scripts/world/inserter_arms.gd")
const FluidsPower := preload("res://scripts/world/fluids_power.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const Slot := preload("res://scripts/ui/factorio/slot.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const Turrets := preload("res://scripts/world/turrets.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const GhostShader := preload("res://shaders/ghost.gdshader")
const GhostDepthShader := preload("res://shaders/ghost_depth.gdshader")
const IconShader := preload("res://shaders/billboard_icon.gdshader")
const UpgradeMarkShader := preload("res://shaders/upgrade_mark.gdshader")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const MirroredModels := preload("res://scripts/world/mirrored_models.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _shared_native: Variant = null


static func _ensure_native() -> Variant:
	if _shared_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_shared_native = ClassDB.instantiate(&"EnvironmentNative")
	return _shared_native

## --ghost-lod=off: keep full-detail meshes for far entity ghosts instead of using coarse LODs.
static var ghost_lod := Switches.on("--ghost-lod")
## A ghost of something destroyed (extra.wk, world_chunk.lua) shows no ghost while its wreck lies there, only
## Factorio's small yellow mark with its icon on the wreck; without the wreck (faded, or a team's sight ended) it
## is a ghost as any. --wreck-ghosts=old: the ghost over the wreck, as before.
static var wreck_marks := not Switches.has("--wreck-ghosts=old")
const GHOST_LOD_DIST := 96.0

const MARK_SIZE := 0.9
## Factorio's mark is a tile wide and 92 / 64 as high (utility sprite `rebuild_mark`), its tip on the entity's middle.
const WRECK_MARK_TALL := 92.0 / 64.0
const WRECK_MARK_Y := MARK_SIZE * WRECK_MARK_TALL * 0.5
const GHOST_TINT := Color(0.58, 0.68, 1.0, 0.42)  # ghost.gdshader's
const REBUILDS_PER_FRAME := 4
## Every ghost's depth first, then their colour: both among the see-through things (up to 2), before
## the smog (pollution.gd, 4) and the remote view's fog (5).
const DEPTH_PRIORITY := 1
const COLOR_PRIORITY := 2
## ghost.gdshader's slow band of light rising through a ghost: faint, as Factorio's ghosts are still.
const SHIMMER := 0.5

var world: WorldMirror

var _nodes := {}  # Vector2i chunk -> Node3D holding that chunk's ghosts and marks
var _dirty := {}
var _ghost_material: ShaderMaterial
var _picture_materials := {}  # [picture, tint] -> the two passes with that picture (_ghost_material's kin)
var _undressed := false  # a ghost of the chunk being built waits for that
var _dressed_baked := -1  # _baked_gen the moving parts' were made for
var _dressed_for := -1  # ModelPacks.version they were made for
var _dressed := {}  # Mesh -> [[Mesh, material], ...] (_dress)
var _mark_materials := {}  # "d" / "up" -> ShaderMaterial
var _upgrade_arrow_tex: Texture2D = null
var _rebuild_tex: Texture2D = null
var _upgrade_materials := {}  # "up_id|upq" -> ShaderMaterial
var _icon_gen := -1
var _pack_icon_ver := -1
var _quad := QuadMesh.new()
var _ghosts := 0

static var _baked_meshes := {}  # [Mesh, Image] -> ArrayMesh
static var _baked_gen := -1
const BAKED_META := &"f3d_baked_gen"


func _ready() -> void:
	_ghost_material = _two_passes()
	var marks := {
		"d": ["core/graphics/cancel.png", Color(0.85, 0.1, 0.1)],
		"up": ["core/graphics/icons/upgrade-symbol.png", Color(0.2, 0.75, 0.2)],
	}
	for key in marks:
		var m := ShaderMaterial.new()
		m.shader = IconShader
		var texture := FluidsPower.core_texture(marks[key][0])
		var final_tex := texture if texture != null else FluidsPower._fallback_texture(marks[key][1])
		m.set_shader_parameter("icon", final_tex)
		_mark_materials[key] = m
		if key == "up":
			_upgrade_arrow_tex = final_tex
	_icon_gen = ModGraphics.generation
	_pack_icon_ver = ModelPacks.icons_version
	_quad.size = Vector2.ONE
	if world != null:
		world.entities_changed.connect(_on_entities_changed)
		world.ghost_hidden.connect(_on_entities_changed)


## Every ghost's depth, then its colour (GhostDepthShader, GhostShader).
static func _two_passes() -> ShaderMaterial:
	var colour := ShaderMaterial.new()
	colour.shader = GhostShader
	colour.render_priority = COLOR_PRIORITY
	colour.set_shader_parameter("shimmer", SHIMMER)
	var depth := ShaderMaterial.new()
	depth.shader = GhostDepthShader
	depth.render_priority = DEPTH_PRIORITY
	depth.next_pass = colour
	return depth


## What a ghost with `mesh` is drawn as: [[mesh, material], ...]. A model without a picture of its own keeps the
## shared material (its part colours are in its vertices), or shares one with all of its
## pack's tone (model_tones.gd). One with a picture gets that picture's: one material for
## all ghosts whose models share it, so as many as there are pictures, not ghosts. A MultiMesh takes one material for
## all its surfaces, so a model with several is drawn as one mesh a picture, made once from its arrays on the CPU.
func _dress(mesh: Mesh) -> Array:
	if _dressed_for != ModelPacks.version:
		_dressed_for = ModelPacks.version  # other packs: their models' meshes and pictures let go
		_dressed.clear()
		_picture_materials.clear()
	if _dressed_baked != _baked_gen:
		_dressed_baked = _baked_gen  # the moving parts' meshes of before went with skinned_part_mesh's cache
		for old: Mesh in _dressed.keys():
			if int(old.get_meta(BAKED_META, _baked_gen)) != _baked_gen:
				_dressed.erase(old)
	var known: Variant = _dressed.get(mesh)
	if known != null:
		return known
	var out: Array = []
	var parts := by_picture(mesh, false)
	if parts.is_empty():
		_undressed = true  # (its turn comes, _rebuild draws its chunk again: this once by its shape alone)
		return [[mesh, _ghost_material]]
	for part: Array in parts:
		out.append([part[0], _picture_material(part[1])])
	_dressed[mesh] = out
	return out


static var _parts := {}  # Mesh -> by_picture's answer, for the packs of _parts_for
static var _parts_for := -1
static var _parts_baked := -1  # _baked_gen the moving parts' were made for
static var _split_frame := -1  # the frame a model was last taken apart in


## A model as one mesh a picture: [[mesh, _picture_of's answer], ...]; made once, for the map's ghosts and
## a held blueprint's (blueprint_preview.gd) alike. Not `now`: [] when another was taken apart this frame already.
static func by_picture(mesh: Mesh, now := true) -> Array:
	if _parts_for != ModelPacks.version:
		_parts_for = ModelPacks.version
		_parts.clear()
	if _parts_baked != _baked_gen:
		_parts_baked = _baked_gen
		for old: Mesh in _parts.keys():
			if int(old.get_meta(BAKED_META, _baked_gen)) != _baked_gen:
				_parts.erase(old)
	var known: Variant = _parts.get(mesh)
	if known != null:
		return known
	var groups := {}  # [picture or null, tint], or null for neither -> its surfaces
	for i in mesh.get_surface_count():
		var key: Variant = _picture_of(mesh.surface_get_material(i))
		if not groups.has(key):
			groups[key] = []
		(groups[key] as Array).append(i)
	var out: Array = []
	if groups.size() < 2 or not (mesh is ArrayMesh):
		out.append([mesh, groups.keys()[0] if groups.size() == 1 else null])
	elif not now and _split_frame == Engine.get_process_frames():
		return []  # one model a frame taken apart
	else:
		_split_frame = Engine.get_process_frames()
		for key: Variant in groups:
			var part := ArrayMesh.new()
			for i: int in groups[key]:
				var flags: int = (mesh as ArrayMesh).surface_get_format(i) & ModelLods.CUSTOM_FORMATS
				part.add_surface_from_arrays((mesh as ArrayMesh).surface_get_primitive_type(i), ModelLods.arrays_of(mesh, i), [], {}, flags)
			out.append([part, key])
	_parts[mesh] = out
	return out


## `made`'s material for a picture (by_picture's key): the shared one's copy with it, made once.
static func with_picture(shared: ShaderMaterial, key: Variant, made: Dictionary) -> ShaderMaterial:
	if key == null:
		return shared
	var id := [shared, key]
	if not made.has(id):
		var m := ModelLods.copy_material(shared)
		var colour := m
		if m.next_pass is ShaderMaterial:
			colour = ModelLods.copy_material(m.next_pass as ShaderMaterial)
			m.next_pass = colour
		_put_picture(colour, key)
		made[id] = m
	return made[id]


## The held item's ghost: `mi` draws `mesh` in `shared`, each surface with its own picture where it has one (one
## material a picture and tint, kept in `made`). Called every frame: nothing is set again while nothing changed.
static func hold(mi: MeshInstance3D, mesh: Mesh, shared: ShaderMaterial, made: Dictionary) -> void:
	if int(made.get("for", -1)) != ModelPacks.version:
		made.clear()  # other packs: their pictures let go
		made["for"] = ModelPacks.version
	var worn := [mesh, shared, ModelPacks.version]
	if mi.get_meta("worn", []) == worn and mi.mesh == mesh:
		return
	mi.mesh = mesh
	mi.set_meta("worn", worn)
	if mesh == null:
		return
	var pictured := false
	for i in mesh.get_surface_count():
		var key: Variant = _picture_of(mesh.surface_get_material(i))
		pictured = pictured or key != null
		mi.set_surface_override_material(i, with_picture(shared, key, made))
	mi.material_override = null if pictured else shared


## [picture, tint] of a model's surface that has a picture of its own; [null, tint] of one with part colours that is drawn
## in another tone than its file's (model_tones.gd, the infinity pipe's blue); else null.
static func _picture_of(material: Material) -> Variant:
	var m := material as ShaderMaterial
	if m == null:
		return null
	var set_tone: Variant = m.get_shader_parameter("model_tint")
	var tone: Color = set_tone if set_tone is Color else Color.WHITE
	var picture: Variant = m.get_shader_parameter("albedo_tex")
	if m.has_meta(ModelLods.ROWS_META) or m.get_shader_parameter("use_albedo_tex") != true or not (picture is Texture2D):
		return [null, tone] if tone != Color.WHITE else null
	var set_tint: Variant = m.get_shader_parameter("albedo")
	var tint: Color = set_tint if set_tint is Color else Color.WHITE
	if tone != Color.WHITE:
		tint = (tint.srgb_to_linear() * tone.srgb_to_linear()).linear_to_srgb()
	return [picture, tint]


static func _put_picture(colour: ShaderMaterial, key: Array) -> void:
	if key[0] != null:
		colour.set_shader_parameter("picture", key[0])
		colour.set_shader_parameter("has_picture", true)
	colour.set_shader_parameter("picture_tint", key[1])


func _picture_material(key: Variant) -> ShaderMaterial:
	if key == null:
		return _ghost_material
	if not _picture_materials.has(key):
		var m := _two_passes()
		var colour := m.next_pass as ShaderMaterial
		_put_picture(colour, key)
		_picture_materials[key] = m
	return _picture_materials[key]


func _sync_icon_cache() -> void:
	if _icon_gen != ModGraphics.generation or _pack_icon_ver != ModelPacks.icons_version:
		_icon_gen = ModGraphics.generation
		_pack_icon_ver = ModelPacks.icons_version
		_upgrade_materials.clear()
		for c in _nodes.keys():
			_dirty[c] = true


## An upgrade's mark, or (`rebuild`) a wreck's: Factorio's frame round the entity's icon and quality.
func _upgrade_material(up_id: int, upq: String, rebuild := false) -> ShaderMaterial:
	_sync_icon_cache()
	var cache_key := "%s%d|%s" % ["w" if rebuild else "", up_id, upq]
	if _upgrade_materials.has(cache_key):
		return _upgrade_materials[cache_key]
	var target: ProtoDB.EntityProto = world.protos.entity(up_id) if world != null and world.protos != null else null
	if rebuild and _rebuild_tex == null:
		var rt := FluidsPower.core_texture("core/graphics/icons/rebuild-symbol.png")
		_rebuild_tex = rt if rt != null else FluidsPower._fallback_texture(Color(0.85, 0.75, 0.1))
	if target == null:
		return _mark_materials["up"]
	var tex := ItemIcons.texture_for(target.name)
	if tex == null:
		tex = ItemIcons.texture_for_kind("entity", target.name)
	var q_tex: Texture2D = Slot.quality_icon(upq) if upq != "" and upq != "normal" else null
	var m := ShaderMaterial.new()
	m.shader = UpgradeMarkShader
	if _upgrade_arrow_tex == null:
		var at := FluidsPower.core_texture("core/graphics/icons/upgrade-symbol.png")
		_upgrade_arrow_tex = at if at != null else FluidsPower._fallback_texture(Color(0.2, 0.75, 0.2))
	m.set_shader_parameter("arrow", _rebuild_tex if rebuild else _upgrade_arrow_tex)
	if rebuild:
		m.set_shader_parameter("tall", WRECK_MARK_TALL)
		m.set_shader_parameter("frame", Vector3(0.485, 0.45, 0.5))  # its square part's middle; the icon in it
	m.set_shader_parameter("has_icon", tex != null)
	if tex != null:
		m.set_shader_parameter("icon", tex)
	m.set_shader_parameter("has_quality", q_tex != null)
	if q_tex != null:
		m.set_shader_parameter("quality_icon", q_tex)
	_icon_gen = ModGraphics.generation
	_pack_icon_ver = ModelPacks.icons_version
	_upgrade_materials[cache_key] = m
	return m


func reset() -> void:
	for n in _nodes.values():
		n.queue_free()
	_nodes.clear()
	_dirty.clear()
	_upgrade_materials.clear()
	_picture_materials.clear()
	_dressed.clear()
	_ghosts = 0


func ghost_count() -> int:
	return _ghosts


func _on_entities_changed(c: Vector2i) -> void:
	_dirty[c] = true


func _process(_delta: float) -> void:
	if world == null or _dirty.is_empty():
		return
	var budget := REBUILDS_PER_FRAME
	for c in _dirty.keys():
		if budget <= 0:
			break
		_dirty.erase(c)
		_rebuild(c)
		budget -= 1


func _rebuild(c: Vector2i) -> void:
	var old: Node3D = _nodes.get(c)
	if old != null:
		_ghosts -= int(old.get_meta("ghosts", 0))
		old.queue_free()
		_nodes.erase(c)
	var cv = world.chunks.get(c)
	if cv == null:
		return
	var by_model := {}  # Mesh -> Array of Transform3D
	var boxes: Array = []
	var cards := {}  # card Mesh -> Array of Transform3D
	var marks_d: Array = []
	var upgrade_marks := {}  # "up_id|upq" -> [up_id, upq, Array of Transform3D]
	var ghosts := 0
	var tiles: Array = []
	var has_capped_belt := false
	var has_pipe_ghost := false
	var belt_check := ModelLibrary.has_belt_ends()
	var wrecks := {}  # where a wreck lies (half tiles)
	var wreck_list := {}  # "id|quality" -> [id, quality, Array of Transform3D]
	for rec: WorldMirror.Rec in cv.entities.values():
		if wreck_marks and rec.extra.has("rm"):
			wrecks[_half_tile(rec.pos)] = true
		if rec.extra.has("hid") or not rec.extra.has("gh"):
			continue
		var gp: ProtoDB.EntityProto = world.protos.entity(int(rec.extra["gh"]))
		if gp == null:
			continue
		if belt_check and WorldMirror.CAPPED_TYPES.has(gp.type):
			has_capped_belt = true
		elif gp.type == "pipe" or gp.type == "infinity-pipe" or gp.type == "heat-pipe":
			has_pipe_ghost = true
	var belt_map := _local_belt_map(c) if has_capped_belt else {}
	var pipe_map := _local_pipe_map(c) if has_pipe_ghost else {}

	for rec: WorldMirror.Rec in cv.entities.values():
		if rec.extra.has("hid"):
			continue  # removed by the player, the game's `del` on its way (predicted.gd)
		if rec.extra.has("tg"):
			# A tile ghost: a flat translucent square on its tile, like Factorio's blue tile ghosts.
			tiles.append(Transform3D(Basis.from_scale(Vector3(0.96, 0.02, 0.96)), Vector3(floorf(rec.pos.x) + 0.5, 0.04, floorf(rec.pos.y) + 0.5)))
			ghosts += 1
			continue
		var shown: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
		if rec.extra.has("gh"):
			shown = world.protos.entity(int(rec.extra["gh"]))
			if shown == null:
				continue
			ghosts += 1
			if rec.extra.has("wk") and wrecks.has(_half_tile(rec.pos)):
				_note_wreck(wreck_list, shown, rec)
				continue
			var g_extra := rec.extra
			if (shown.type == "pipe" or shown.type == "infinity-pipe" or shown.type == "heat-pipe" or shown.type == "pipe-to-ground") \
					and int(rec.extra.get("pc", 0)) == 0 and not pipe_map.is_empty():
				var pm := _ghost_pipe_mask(rec.pos, shown.type == "heat-pipe", pipe_map)
				if shown.type == "heat-pipe":
					pm |= world.joins.heat_sides(Vector2i(floori(rec.pos.x), floori(rec.pos.y)))
				if pm != 0:
					g_extra = rec.extra.duplicate()
					g_extra["pc"] = pm
			var b_ends := _ghost_belt_ends(shown.type, rec.dir, rec.pos, g_extra, belt_map) if not belt_map.is_empty() else 0
			var cb := world.cargo_mask(WorldMirror.cargo_rect(shown, rec.pos), true) if shown.type == "cargo-bay" else -1
			var fb: Variant = world._fluid_ports.get(shown.id)
			if not ModelLibrary.entity_ready(shown.name, shown.type, g_extra, rec.dir):
				cv.waiting_models = true  # drawn again with the chunk once the model is made
				continue
			var pieces := ghost_pieces(shown.name, shown.type, g_extra, rec.dir, rec.pos, b_ends, Basis.IDENTITY, cb, fb)
			if not pieces.is_empty():
				if not ghost_pieces_ready(shown.name, shown.type, g_extra, rec.dir, rec.pos, b_ends, cb, fb):
					cv.waiting_models = true
				for piece: Array in pieces:
					var pm: Mesh = piece[0]
					if not by_model.has(pm):
						by_model[pm] = []
					(by_model[pm] as Array).append(piece[1])
			else:
				# No model: its picture card, as the built one (no box while it is composed, and none
				# at all with a graphics list, as chunk_view.gd).
				var lift := Visuals.flight_lift(shown.type)
				var card := SpriteStandins.card(shown.name, rec.dir, shown.size(), shown.type) if shown.type != "resource" else null
				if card != null:
					if not cards.has(card):
						cards[card] = []
					(cards[card] as Array).append(SpriteStandins.transform(rec.pos, lift))
				elif SpriteStandins.coming(shown.name, rec.dir):
					cv.waiting_models = true
				elif not SpriteStandins.in_use():
					boxes.append(Visuals.placeholder_transform(shown, rec.pos, rec.dir, Visuals.height_for(shown), lift))
		if shown == null:
			continue
		if rec.extra.has("d"):
			var top_d := _top(shown, rec)
			var at_d := Vector3(rec.pos.x, Visuals.flight_lift(shown.type) + top_d * 0.6 + 0.2, rec.pos.y)
			marks_d.append(Transform3D(Basis.from_scale(Vector3.ONE * MARK_SIZE), at_d))
		if rec.extra.has("up"):
			var top_u := _top(shown, rec)
			var at_u := Vector3(rec.pos.x, Visuals.flight_lift(shown.type) + top_u * 0.6 + 0.2, rec.pos.y)
			var up_id := int(rec.extra["up"])
			var upq := str(rec.extra.get("upq", ""))
			var uk := "%d|%s" % [up_id, upq]
			if not upgrade_marks.has(uk):
				upgrade_marks[uk] = [up_id, upq, []]
			(upgrade_marks[uk][2] as Array).append(Transform3D(Basis.from_scale(Vector3.ONE * MARK_SIZE), at_u))
	if ghosts == 0 and marks_d.is_empty() and upgrade_marks.is_empty():
		return
	var node := Node3D.new()
	node.set_meta("ghosts", ghosts)
	add_child(node)
	_nodes[c] = node
	_ghosts += ghosts
	var far_ghost := ghost_lod and world != null and (Vector2(c) * 32.0 + Vector2(16.0, 16.0)).distance_to(world.focus()) > GHOST_LOD_DIST
	for mesh in by_model:
		var draw_mesh: Mesh = mesh
		if far_ghost:
			var lvls := ModelLods.levels(mesh)
			if not lvls.is_empty():
				draw_mesh = lvls[0][0]
		for dressed: Array in _dress(draw_mesh):
			_add(node, dressed[0], by_model[mesh], dressed[1])
	if _undressed:
		_undressed = false
		_dirty[c] = true
	for card in cards:
		_add(node, card, cards[card], SpriteStandins.ghost_material(card, GHOST_TINT))
	_add(node, Visuals.box_mesh(), boxes, _ghost_material)
	_add(node, Visuals.box_mesh(), tiles, _ghost_material)
	if not marks_d.is_empty():
		_add(node, _quad, marks_d, _mark_materials["d"])
	for uk in upgrade_marks:
		var entry: Array = upgrade_marks[uk]
		_add(node, _quad, entry[2], _upgrade_material(int(entry[0]), str(entry[1])))
	for wk in wreck_list:
		var entry: Array = wreck_list[wk]
		_add(node, _quad, entry[2], _upgrade_material(int(entry[0]), str(entry[1]), true))


static func _half_tile(pos: Vector2) -> Vector2i:
	return Vector2i(roundi(pos.x * 2.0), roundi(pos.y * 2.0))


## The mark of a destroyed `shown` still lying at `rec`: low over the wreck, its tip on the middle.
func _note_wreck(list: Dictionary, shown: ProtoDB.EntityProto, rec: WorldMirror.Rec) -> void:
	var quality := str(rec.extra.get("q", ""))
	var key := "%d|%s" % [shown.id, quality]
	if not list.has(key):
		list[key] = [shown.id, quality, []]
	var at := Vector3(rec.pos.x, WRECK_MARK_Y + _top(shown, rec) * 0.2, rec.pos.y)
	(list[key][2] as Array).append(Transform3D(Basis.from_scale(Vector3(1.0, WRECK_MARK_TALL, 1.0) * MARK_SIZE), at))


## CPU-skinned frame-0 mesh for a `baked` AnimPart (ghost.gdshader has no bone skinning pass).
static func skinned_part_mesh(part: ModelLibrary.AnimPart) -> Mesh:
	if part.mesh == null or part.kind != "baked" or part.bake.is_empty():
		return part.mesh
	if _baked_gen != ModelLibrary.generation:
		_baked_meshes.clear()
		_baked_gen = ModelLibrary.generation
	var image: Image = part.bake.get("image")
	if image == null:
		return part.mesh
	var key := [part.mesh, image]
	if _baked_meshes.has(key):
		return _baked_meshes[key]
	var out := ArrayMesh.new()
	var nat: Variant = _ensure_native()
	for s in part.mesh.get_surface_count():
		var arrays := RenderReads.arrays(part.mesh, s).duplicate()  # the CPU copy: no renderer read
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
		var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL] if arrays[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var tangs: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT] if arrays[Mesh.ARRAY_TANGENT] != null else PackedFloat32Array()
		var skin: PackedFloat32Array = arrays[Mesh.ARRAY_CUSTOM3] if arrays[Mesh.ARRAY_CUSTOM3] != null else PackedFloat32Array()
		var has_norms := norms.size() == verts.size()
		var has_tangs := tangs.size() == verts.size() * 4
		var skinned: Array = nat.ghost_skin_surface(verts, norms, tangs, skin, image)
		arrays[Mesh.ARRAY_VERTEX] = skinned[0]
		if has_norms:
			arrays[Mesh.ARRAY_NORMAL] = skinned[1]
		if has_tangs:
			arrays[Mesh.ARRAY_TANGENT] = skinned[2]
		var format: int = part.mesh.surface_get_format(s)
		var flags: int = format & (Mesh.ARRAY_FLAG_USE_2D_VERTICES | Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS)
		for shift in [Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT, Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT,
				Mesh.ARRAY_FORMAT_CUSTOM2_SHIFT, Mesh.ARRAY_FORMAT_CUSTOM3_SHIFT]:
			flags |= format & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << shift)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, flags)
		out.surface_set_material(out.get_surface_count() - 1, part.mesh.surface_get_material(s))
	out.set_meta(BAKED_META, _baked_gen)
	_baked_meshes[key] = out
	return out


## Default end-cap bitmask for a lone belt-like entity standing alone.
static func lone_belt_ends(proto_type: String, extra: Dictionary) -> int:
	match proto_type:
		"transport-belt":
			return 3 if str(extra.get("s", "s")) == "s" else 0
		"underground-belt", "linked-belt":
			return 2 if str(extra.get("u", "i")) == "o" else 1
		"lane-splitter":
			return 3
		"splitter":
			return 15
	return 0


static func _resolved_entity_model(proto_name: String, proto_type: String, extra: Dictionary, dir := 0) -> Array:
	for name: String in ModelLibrary.entity_models(proto_name, proto_type, extra, dir):
		var mesh := ModelLibrary.mesh_for(name)
		if mesh != null:
			return [name, mesh]
	return ["", null]


## Whether the base model and every attachment/sub-piece for a ghost entity are ready.
static func ghost_pieces_ready(proto_name: String, proto_type: String, extra: Dictionary, dir: int, pos: Vector2,
		belt_ends: int = 0, cargo_mask := 0, fb: Variant = null, _covers := -1) -> bool:
	if not ModelLibrary.entity_ready(proto_name, proto_type, extra, dir):
		return false
	var res := _resolved_entity_model(proto_name, proto_type, extra, dir)
	var resolved: String = res[0]
	if resolved == "":
		return true
	if proto_type == "inserter":
		var at := resolved.find("@")
		var arm_name := proto_name + (resolved.substr(at) if at >= 0 else "")
		if InserterArms.resting_pieces(arm_name) == null:
			return false
	if WorldMirror.CAPPED_TYPES.has(proto_type):
		if belt_ends > 0:
			var pack := ModelLibrary.entity_pack(extra)
			for place: Array in ModelLibrary.belt_end_places(proto_name, proto_type, dir, pos, belt_ends, 0.0, pack):
				if not ModelLibrary.ready(str(place[0])):
					return false
		elif belt_ends < 0:
			if ModelLibrary.lone_belt_pieces(resolved) == null:
				return false
	if proto_type == "mining-drill":
		var wet_name := ModelLibrary.wet_model(proto_name, proto_type, extra, dir)
		if wet_name != "" and not ModelLibrary.ready(wet_name):
			return false
	if PipeCovers.enabled and proto_type != "pipe" and proto_type != "infinity-pipe" and proto_type != "heat-pipe" \
			and (proto_type == "pipe-to-ground" or not PipeCovers.ports(fb, proto_type, int(extra.get("fa", 0))).is_empty()):
		var cap_ready := func(n: String) -> bool:
			return ModelLibrary.ready(n)
		if not PipeCovers.cover_ready(ModelLibrary.drawing_pack(proto_name, proto_type, extra, dir), cap_ready, proto_name):
			return false
	if proto_type == "cargo-bay" and cargo_mask >= 0:
		for place: Array in ModelLibrary.cargo_places(cargo_mask, Vector3(pos.x, 0.0, pos.y)):
			if not ModelLibrary.ready(str(place[0])):
				return false
	return true


## All [Mesh, Transform3D] pieces that make up a full ghost building at `pos`, facing `dir`:
## base mesh, non-lit moving parts (CPU-skinned if baked), resting inserter arms, belt end caps,
## wet drill attachments, pipe cover caps, and cargo bay edges. Returns [] when the entity has no model.
## A preview's `flip` stands for `extra.mi` (mirrored_models.gd): only the buildings Factorio has mirrored pictures
## of are drawn mirrored, any flipped one's pipe covers change sides.
static func ghost_pieces(proto_name: String, proto_type: String, extra: Dictionary, dir: int, pos: Vector2,
		belt_ends: int = 0, flip := Basis.IDENTITY, cargo_mask := 0, fb: Variant = null, covers := -1) -> Array:
	if MirroredModels.enabled and flip != Basis.IDENTITY:
		extra = MirroredModels.with_flip(extra)
		flip = Basis.IDENTITY
	var res := _resolved_entity_model(proto_name, proto_type, extra, dir)
	var resolved: String = res[0]
	var mesh: Mesh = res[1]
	if mesh == null:
		return []
	var out: Array = []
	var lift := Visuals.flight_lift(proto_type)
	var base_xf := ModelLibrary.placed(proto_name, proto_type, dir, extra, Vector3(pos.x, lift, pos.y), flip)
	out.append([mesh, base_xf])
	var host_parts := ModelLibrary.parts_for(resolved)
	for part: ModelLibrary.AnimPart in host_parts:
		if part.mesh == null or part.lit:
			continue
		var part_xf := base_xf
		if part.kind == "turret_head" and Turrets.head_front(part) == Vector3.LEFT:
			var align := part.pivot * Transform3D(Basis(Vector3.UP, -PI / 2.0), Vector3.ZERO) * part.pivot.affine_inverse()
			part_xf = base_xf * align
		out.append([skinned_part_mesh(part), part_xf])
	if proto_type == "inserter":
		var at := resolved.find("@")
		var arm_name := proto_name + (resolved.substr(at) if at >= 0 else "")
		var arm: Variant = InserterArms.resting_pieces(arm_name)
		if arm is Array:
			var arm_base := base_xf if InserterArms.bp_inserter_arms else Transform3D(Basis(Vector3.UP, Wire.direction_yaw(dir)) * flip, Vector3(pos.x, 0.0, pos.y))
			for p: Array in (arm as Array):
				out.append([p[0], arm_base * (p[1] as Transform3D)])
	if WorldMirror.CAPPED_TYPES.has(proto_type):
		if belt_ends > 0:
			var inverse := base_xf.affine_inverse()
			var pack := ModelLibrary.entity_pack(extra)
			for place: Array in ModelLibrary.belt_end_places(proto_name, proto_type, dir, pos, belt_ends, 0.0, pack):
				var piece: String = place[0]
				if not ModelLibrary.ready(piece):
					continue
				var pm := ModelLibrary.mesh_for(piece)
				if pm == null:
					continue
				var at_xf: Transform3D = place[1]
				out.append([pm, at_xf])
				for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(piece):
					if part.mesh != null and not part.lit and not ModelLibrary.part_doubled(part, inverse * at_xf, host_parts):
						out.append([skinned_part_mesh(part), at_xf])
		elif belt_ends < 0:
			var lone: Variant = ModelLibrary.lone_belt_pieces(resolved)
			if lone is Array:
				for p: Array in (lone as Array):
					var pm: Mesh = skinned_part_mesh(p[2]) if p.size() > 2 and p[2] is ModelLibrary.AnimPart else p[0]
					out.append([pm, base_xf * (p[1] as Transform3D)])
	if proto_type == "mining-drill":
		var wet_name := ModelLibrary.wet_model(proto_name, proto_type, extra, dir)
		if wet_name != "" and ModelLibrary.ready(wet_name):
			var wm := ModelLibrary.mesh_for(wet_name)
			if wm != null:
				out.append([wm, base_xf])
				for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(wet_name):
					if part.mesh != null and not part.lit:
						out.append([skinned_part_mesh(part), base_xf])
	if PipeCovers.enabled and proto_type != "pipe" and proto_type != "infinity-pipe" and proto_type != "heat-pipe" \
			and (proto_type == "pipe-to-ground" or not PipeCovers.ports(fb, proto_type, int(extra.get("fa", 0))).is_empty()):
		var cap_mesh := func(n: String) -> Mesh:
			return ModelLibrary.mesh_for(n)
		out.append_array(PipeCovers.ghost_cap_pieces(proto_type, fb, extra, dir, pos,
			ModelLibrary.drawing_pack(proto_name, proto_type, extra, dir), cap_mesh, covers, flip, lift, proto_name))
	if proto_type == "cargo-bay" and cargo_mask >= 0:
		for place: Array in ModelLibrary.cargo_places(cargo_mask, Vector3(pos.x, 0.0, pos.y)):
			var cname: String = str(place[0])
			if not ModelLibrary.ready(cname):
				continue
			var cm := ModelLibrary.mesh_for(cname)
			if cm != null:
				out.append([cm, Transform3D(Basis(), place[1])])
	return out


func _local_belt_map(c: Vector2i) -> Dictionary:
	var out := {}
	var lo := Vector2(c) * 32.0 - Vector2(2.0, 2.0)
	var hi := Vector2(c + Vector2i.ONE) * 32.0 + Vector2(2.0, 2.0)
	var area := Rect2(lo, hi - lo)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var other = world.chunks.get(c + Vector2i(dx, dy))
			if other == null:
				continue
			for r: WorldMirror.Rec in other.entities.values():
				if r.extra.has("hid"):
					continue
				if (dx != 0 or dy != 0) and not area.has_point(r.pos):
					continue
				var p: ProtoDB.EntityProto = world.protos.entity(int(r.extra["gh"])) if r.extra.has("gh") else world.protos.entity(r.proto_id)
				if p == null or not WorldMirror.BELT_TYPES.has(p.type):
					continue
				var row := [p.type, r.dir, str(r.extra.get("u", "")), str(r.extra.get("s", "s"))]
				for t: Vector2i in ModelLibrary.belt_tiles(r.pos):
					out[t] = row
	return out


static func _ghost_belt_ends(proto_type: String, dir: int, pos: Vector2, extra: Dictionary, belt_map: Dictionary) -> int:
	if not WorldMirror.CAPPED_TYPES.has(proto_type):
		return 0
	var step: Vector2i = WorldMirror.PIPE_STEPS[(dir >> 2) & 3]
	var under := str(extra.get("u", "i")) if (proto_type == "underground-belt" or proto_type == "linked-belt") else ""
	var starts := under != "o" and str(extra.get("s", "s")) == "s"
	var ends := under != "i"
	var mask := 0
	var tiles := ModelLibrary.belt_tiles(pos)
	for i in tiles.size():
		var t: Vector2i = tiles[i]
		if starts:
			var back = belt_map.get(t - step)
			if back == null or not WorldMirror.belt_feeds(dir, str(back[0]), int(back[1]), str(back[2])):
				mask |= 1 << (2 * i)
		if ends:
			var front = belt_map.get(t + step)
			if front == null or not WorldMirror.belt_continues(dir, str(front[0]), int(front[1]), str(front[2]), str(front[3])):
				mask |= 2 << (2 * i)
	return mask


func _local_pipe_map(c: Vector2i) -> Dictionary:
	var out := {}
	var lo := Vector2(c) * 32.0 - Vector2(2.0, 2.0)
	var hi := Vector2(c + Vector2i.ONE) * 32.0 + Vector2(2.0, 2.0)
	var area := Rect2(lo, hi - lo)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var other = world.chunks.get(c + Vector2i(dx, dy))
			if other == null:
				continue
			for r: WorldMirror.Rec in other.entities.values():
				if r.extra.has("hid"):
					continue
				if (dx != 0 or dy != 0) and not area.has_point(r.pos):
					continue
				var p: ProtoDB.EntityProto = world.protos.entity(int(r.extra["gh"])) if r.extra.has("gh") else world.protos.entity(r.proto_id)
				if p == null:
					continue
				if p.type == "pipe" or p.type == "infinity-pipe" or p.type == "heat-pipe" or p.type == "pipe-to-ground":
					out[Vector2i(floori(r.pos.x), floori(r.pos.y))] = [p.type, r.dir]
	return out


static func _ghost_pipe_mask(pos: Vector2, heat: bool, pipe_map: Dictionary) -> int:
	var tile := Vector2i(floori(pos.x), floori(pos.y))
	var mask := 0
	for i in 4:
		var other = pipe_map.get(tile + WorldMirror.PIPE_STEPS[i])
		if other == null:
			continue
		var ot := str(other[0])
		if heat != (ot == "heat-pipe"):
			continue
		if ot == "pipe-to-ground" and int(other[1]) != ((i + 2) % 4) * 4:
			continue
		mask |= 1 << i
	return mask


func _top(proto: ProtoDB.EntityProto, rec: WorldMirror.Rec) -> float:
	var mesh := world.ready_mesh(proto, rec)
	if mesh != null:
		return mesh.get_aabb().end.y
	return Visuals.height_for(proto)


static func _add(parent: Node3D, mesh: Mesh, xforms: Array, material: Material) -> void:
	if xforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	var nat: Variant = _ensure_native()
	var typed_xf: Array[Transform3D] = []
	typed_xf.assign(xforms)
	mm.buffer = nat.ghost_pack_xforms(typed_xf)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = material
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.lod_bias = 1.0 if ghost_lod else 8.0  # coarse levels save far ghosts when enabled; old keeps full mesh
	parent.add_child(mmi)
