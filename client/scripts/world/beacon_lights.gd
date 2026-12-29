extends Node3D
## A beacon shines in its modules' colours: a glow over every one, and on the models whose mast is measured (FIT) also
## electricity climbing the mast and the modules in their places. One batch for each of these and one a module tier;
## only changed chunks are read again, the shaders do the moving. With --beacon-module-tint=off only the old cyan bands on
## Placeholders are drawn, through the sleeve's mesh.

const WorldMirror := preload("res://scripts/world/world.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const Switches := preload("res://scripts/switches.gd")
const ModelFile := preload("res://scripts/world/model_file.gd")
const MODULE_FILE := "res://assets/models/parts/beacon-module.glb"
const MODULE_SHADER := preload("res://shaders/beacon_module.gdshader")
const SHADER := preload("res://shaders/beacon_light.gdshader")
const GLOW_SHADER := preload("res://shaders/beacon_glow.gdshader")
## The radius of the sleeve on the mast of a pack's beacon, tiles, every 0.05 from 0.75 up to 2.5: the model's widest
## point within 0.05 of that height and 0.008 to clear it (beacon_lights_test.gd holds them to the .glb). A pack
## without a line has the glow alone.
const FIT := {
	"builtin:placeholders": [
		0.221, 0.208, 0.191, 0.161, 0.147, 0.147, 0.147, 0.143, 0.141, 0.140, 0.136, 0.135,
		0.132, 0.129, 0.128, 0.125, 0.123, 0.121, 0.118, 0.117, 0.114, 0.112, 0.109, 0.107,
		0.104, 0.103, 0.055, 0.038, 0.036, 0.034, 0.032, 0.030, 0.028, 0.025, 0.023, 0.021],
	"builtin:fue5": [
		0.260, 0.233, 0.205, 0.200, 0.180, 0.142, 0.117, 0.093, 0.068, 0.049, 0.050, 0.052,
		0.052, 0.085, 0.085, 0.090, 0.090, 0.084, 0.084, 0.078, 0.078, 0.072, 0.072, 0.053,
		0.053, 0.041, 0.036, 0.041, 0.041, 0.030, 0.029, 0.028, 0.027, 0.026, 0.024, 0.023],
}
## How high the glow stands, on the model of a pack, and on any other.
const HEIGHTS := {"builtin:fue5": 1.7}
const HEIGHT := 2.34
const SIZE := 1.5
const SLEEVE_FAR := 34.0  # beacon_pulse.gdshaderinc beacon_thin: no electricity further than this
const NEAR_SLACK := 24.0  # how far the camera may go before the next look without a gap

## The statuses it shines in: working, low power, no modules.
const LIT := {0: true, 7: true, 15: true}
const NO_TINT := 15  # a module's code when it has no colour of its own: white
## Seats in model space. FUE5's two boards slope down towards the corners.
const SOCKETS := {
	"builtin:placeholders": [Vector3(-0.5, 0.24, 0.657), Vector3(0.59375, 0.21, -0.362)],
	"builtin:fue5": [Vector3(-0.665, 0.492, 0.665), Vector3(0.665, 0.492, -0.665)],
}
const MODULE_REACH := 60.0
const ALL := 31  # _refill's bits: 1 the sleeves, 2, 4, 8 the modules' tiers, 16 the glows
const REACH := 128.0  # not drawn further from the camera than this, nor where chunks are drawn with less detail (tiles)
const LOOK_EVERY := 0.5  # seconds between looks at what tells of no change: the models, the colours, the fog

static var enabled := Switches.on("--beacon-module-tint")

var world: WorldMirror
var fog: Node
## Chunk -> its sleeves as the MultiMesh holds them, 20 numbers each.
var drawn := {}
## Chunk -> its glows, 16 numbers each.
var halos := {}
## Tier -> chunk -> transforms, housing and lamp colours (20 numbers each).
var modules: Array[Dictionary] = [{}, {}, {}]
var _layers := {}
var _module_mat: ShaderMaterial
var _beacons := {}  # chunk -> [record, ...]
var _where := {}  # unit -> chunk
var _dirty := {}  # chunk -> true: its records are read again; false: only their colours
var _refill := 0  # the layers to fill again
var _protos := PackedInt32Array()  # the beacons' prototype ids
var _protos_version := -1
var _tints: Array[Color] = []
var _primary: Array[Color] = []
var _models := Vector4i(-1, -1, -1, -1)
var _unseen := {}
var _made := {}  # unit -> [said, sleeve row, tier 1, 2 and 3 rows, glow row], so a chunk's other beacons aren't worked out again
var _sockets := {}  # pack id -> its two seats
var _working := {}  # --beacon-module-tint=off: unit -> true, the beacons whose bands run
var _look_in := 0.0
var _reach := 0.0
var _glows: MultiMeshInstance3D  # the sleeves
var _halos: MultiMeshInstance3D
var _near_was := {}  # chunk -> which of the sleeves and modules are near enough to be drawn


func _ready() -> void:
	set_process(RecordScan.ready())
	if not is_processing():
		return
	var sleeve := CylinderMesh.new()
	sleeve.cap_top = false
	sleeve.cap_bottom = false
	sleeve.height = 2.0
	sleeve.radial_segments = 16
	sleeve.rings = 34  # a row of points at each of FIT's heights
	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	mat.set_shader_parameter("legacy", not enabled)
	var table := PackedFloat32Array()
	for id: String in FIT:
		table.append_array(PackedFloat32Array(FIT[id]))
	mat.set_shader_parameter("fit", table)
	_glows = _layer(sleeve, mat, true)
	if enabled:
		var quad := QuadMesh.new()
		quad.size = Vector2.ONE * SIZE
		var glow := ShaderMaterial.new()
		glow.shader = GLOW_SHADER
		_halos = _layer(quad, glow, false)
		_load_modules()
	world.entities_changed.connect(func(c: Vector2i) -> void: _dirty[c] = true)
	world.ghost_hidden.connect(func(c: Vector2i) -> void: _dirty[c] = true)
	world.machines_said.connect(_on_machines_said)


func _layer(mesh: Mesh, mat: ShaderMaterial, custom: bool) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = custom
	mm.mesh = mesh
	var layer := MultiMeshInstance3D.new()
	layer.multimesh = mm
	layer.material_override = mat
	layer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	layer.visible = false
	add_child(layer)
	return layer


func _load_modules() -> void:
	var state := GLTFState.new()
	if ModelFile.append(GLTFDocument.new(), state, MODULE_FILE) != OK:
		return
	_module_mat = ShaderMaterial.new()
	_module_mat.shader = MODULE_SHADER
	var meshes := state.get_meshes()
	for node: GLTFNode in state.get_nodes():
		if node.mesh < 0:
			continue
		var label := str(node.original_name) if node.original_name != "" else str(node.resource_name)
		var tier: int = ["tier1", "tier2", "tier3"].find(label)
		if tier < 0:
			continue
		var gltf_mesh: GLTFMesh = meshes[node.mesh]
		var source: ImporterMesh = gltf_mesh.mesh
		var overrides: Array = gltf_mesh.instance_materials
		var material := source.get_surface_material(0) as BaseMaterial3D
		if not overrides.is_empty() and overrides[0] != null:
			material = overrides[0] as BaseMaterial3D
		if material == null:
			continue
		var arrays := source.get_surface_arrays(0)
		# MultiMesh multiplies vertex and instance colours. Move the masks to UV2 first.
		var masks: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
		var uv := PackedVector2Array()
		uv.resize(masks.size())
		for i in masks.size():
			uv[i] = Vector2(masks[i].r, masks[i].g)
		arrays[Mesh.ARRAY_TEX_UV2] = uv
		arrays[Mesh.ARRAY_COLOR] = null
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		_module_mat.set_shader_parameter("atlas", material.albedo_texture)
		_layers[tier] = _layer(mesh, _module_mat, true)


func reset() -> void:
	drawn.clear()
	halos.clear()
	_near_was.clear()
	for layer: Dictionary in modules:
		layer.clear()
	_beacons.clear()
	_where.clear()
	_dirty.clear()
	FrameBudget.effects(&"beacons", 0)
	_unseen.clear()
	_working.clear()
	_made.clear()
	_protos_version = -1
	_refill = ALL


## (An empty list: every machine's status forgotten.)
func _on_machines_said(list: Variant) -> void:
	if list.size() == 0:
		_all_dirty(false)
	for i in range(0, list.size() - 1, 2):
		var c: Variant = _where.get(int(list[i]))
		if c != null and not _dirty.has(c):
			_dirty[c] = false


func _all_dirty(read: bool) -> void:
	for c: Vector2i in _beacons:
		_dirty[c] = read or bool(_dirty.get(c, false))


func _process(delta: float) -> void:
	_look_in -= delta
	if _look_in <= 0.0:
		_look_in = LOOK_EVERY
		_look()
	var allow := FrameBudget.effects(&"beacons", _dirty.size())  # (chunks waiting; one at least with each turn)
	if allow > 0:
		var t0 := Time.get_ticks_usec()
		for c: Vector2i in _dirty.keys():
			if _dirty[c]:
				_read_chunk(c)
			_dirty.erase(c)
			_light_chunk(c)
			if Time.get_ticks_usec() - t0 >= allow:
				break
		FrameBudget.effects_spent(&"beacons", Time.get_ticks_usec() - t0, _dirty.size())
	if _refill != 0:
		_fill()
		_refill = 0


func _look() -> void:
	if world.protos.version != _protos_version:
		_protos_version = world.protos.version
		_protos.clear()
		for id: int in world.protos.entities:
			if world.protos.entities[id].type == "beacon":
				_protos.append(id)
		for c: Vector2i in world.chunks:
			_dirty[c] = true
	var models := Vector4i(ModelLibrary.generation, ModelLibrary.layout_generation, ModelLibrary.ModelPacks.version,
		ModGraphics.generation)
	if models != _models:
		_models = models
		_colours()
		_made.clear()
		_all_dirty(false)
	# The old bands ran with `st`'s working state, which has no signal of its own.
	if not enabled:
		for c: Vector2i in _beacons:
			for r: WorldMirror.Rec in _beacons[c]:
				if (world.working.get(r.unit, 0) == 1) != _working.has(r.unit) and not _dirty.has(c):
					_dirty[c] = false
	var unseen := {}
	for c: Vector2i in _beacons:
		if _in_fog(c):
			unseen[c] = true
	if unseen != _unseen:
		_unseen = unseen
		_refill = ALL
	var near := {}
	for c: Vector2i in _beacons:
		near[c] = int(_near(c, SLEEVE_FAR if enabled else REACH)) + 2 * int(_near(c, MODULE_REACH))
	if near != _near_was:
		_near_was = near
		_refill |= 15
	var reach := REACH
	if world.far_chunks != null and world.far_chunks.detail_distance() > 0.0:
		reach = minf(reach, world.far_chunks.detail_distance())
	if reach != _reach:
		_reach = reach
		(_glows.material_override as ShaderMaterial).set_shader_parameter("reach", reach)
		if _halos != null:
			(_halos.material_override as ShaderMaterial).set_shader_parameter("reach", reach)
		if _module_mat != null:
			_module_mat.set_shader_parameter("reach", minf(MODULE_REACH, reach))


## Whether some of a chunk is within `reach` of the camera: further chunks' sleeves and modules aren't sent to be drawn.
func _near(c: Vector2i, reach: float) -> bool:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return true
	var at := camera.global_position
	var low := Vector2(c) * 32.0
	var x := maxf(maxf(low.x - at.x, at.x - low.x - 32.0), 0.0)
	var z := maxf(maxf(low.y - at.z, at.z - low.y - 32.0), 0.0)
	return Vector3(x, at.y, z).length() <= reach + NEAR_SLACK


## Whether the remote view hides a chunk.
func _in_fog(c: Vector2i) -> bool:
	return fog != null and fog.hiding() and not fog.seen(Vector2(c) * 32.0 + Vector2(16.0, 16.0))


## The colours `mst` counts from 1: the modules' different second tints, modules by name (machine_state.lua makes the same).
func _colours() -> void:
	_tints.clear()
	_primary.clear()
	var colours: Dictionary = ModGraphics.looks.get("bt", {})
	var names := colours.keys()
	names.sort()
	var known := {}
	for name: String in names:
		var four: Array = colours[name]
		if four.size() < 2 or four[1] == null:
			continue
		var rgb := str(four[1]).left(6)
		if rgb != "000000" and not known.has(rgb):  # (black: not set)
			known[rgb] = true
			_tints.append(Color(rgb))
			var paint := str(four[0]).left(6) if four[0] != null else "ffffff"
			_primary.append(Color(paint).srgb_to_linear())


func _read_chunk(c: Vector2i) -> void:
	for r: WorldMirror.Rec in _beacons.get(c, []):
		if _where.get(r.unit) == c:
			_where.erase(r.unit)
			_made.erase(r.unit)
	var cv: Object = world.chunks.get(c)
	var recs: Array = RecordScan.of(cv.entities, _protos) if cv != null and not _protos.is_empty() and not RecordScan.none_of(world, c, ["beacon"]) else []
	if recs.is_empty():
		_beacons.erase(c)
		return
	_beacons[c] = recs
	for r: WorldMirror.Rec in recs:
		_where[r.unit] = c
		_made.erase(r.unit)


func _light_chunk(c: Vector2i) -> void:
	var sleeves := PackedFloat32Array()
	var glows := PackedFloat32Array()
	var rows: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
	for r: WorldMirror.Rec in _beacons.get(c, []):
		var said: int = world.machine_state.get(r.unit, -1) if enabled else -1
		if not enabled:  # the bands, as the model's own clip ran: while `st` says working, whatever `mst` says
			if world.working.get(r.unit, 0) == 1:
				said = 0
				_working[r.unit] = true
			else:
				_working.erase(r.unit)
		var made: Variant = _made.get(r.unit)
		if made == null or made[0] != said:
			made = _make(r, said)
			_made[r.unit] = made
		sleeves.append_array(made[1])
		for i in 3:
			rows[i].append_array(made[2 + i])
		glows.append_array(made[5])
	_store(drawn, c, sleeves, 1)
	for i in modules.size():
		_store(modules[i], c, rows[i], 2 << i)
	_store(halos, c, glows, 16)


## One beacon's rows: see _made.
func _make(r: WorldMirror.Rec, said: int) -> Array:
	var rows: Array[PackedFloat32Array] = [PackedFloat32Array(), PackedFloat32Array(), PackedFloat32Array()]
	var none := PackedFloat32Array()
	var proto := world.protos.entity(r.proto_id)
	if said < 0 or proto == null:
		return [said, none, none, none, none, none]
	var pack := ModelLibrary.drawing_pack(proto.name, proto.type, r.extra, r.dir)
	var id := str(pack.get("id", ""))
	if id == ModelLibrary.ModelPacks.FACTORIO_ID or (not enabled and id != ModelLibrary.ModelPacks.LAST_ID):
		return [said, none, none, none, none, none]
	if enabled and SOCKETS.has(id) and (said & 0xff00) != 0:
		var at := ModelLibrary.placed(proto.name, proto.type, r.dir, r.extra, Vector3(r.pos.x, 0.0, r.pos.y))
		_add_modules(rows, said, id, at)
	var sleeve := none
	var glow := none
	if LIT.has(said & 255):
		var light: Variant = _light_of(said, proto.name) if enabled else Color("76d7f9")
		if light != null:
			var col: Color = (light as Color).srgb_to_linear()
			var fit := FIT.keys().find(id)
			if fit >= 0:
				sleeve = PackedFloat32Array([1.0, 0.0, 0.0, r.pos.x, 0.0, 1.0, 0.0,
					0.0, 0.0, 0.0, 1.0, r.pos.y, col.r, col.g, col.b, 1.0, float(fit), 0.0, 0.0, 0.0])
			if enabled:
				glow = PackedFloat32Array([1.0, 0.0, 0.0, r.pos.x, 0.0, 1.0, 0.0, float(HEIGHTS.get(id, HEIGHT)),
					0.0, 0.0, 1.0, r.pos.y, col.r, col.g, col.b, 1.0 if fit >= 0 else 0.0])
	return [said, sleeve, rows[0], rows[1], rows[2], glow]


func _store(layer: Dictionary, c: Vector2i, rows: PackedFloat32Array, bit: int) -> void:
	if rows.is_empty():
		if layer.erase(c):
			_refill |= bit
	elif layer.get(c) != rows:
		if not layer.has(c) and _in_fog(c):
			_unseen[c] = true
		layer[c] = rows
		_refill |= bit


static func _socket(id: String, slot: int) -> Transform3D:
	var seat: Vector3 = SOCKETS[id][slot]
	var basis := Basis(Vector3.UP, -PI/6.0 if slot == 0 else -3.0*PI/8.0)
	if id == ModelLibrary.ModelPacks.FUE5_ID:
		var tilt := Basis(Vector3(1, 0, 1).normalized(), 0.344 if slot == 0 else -0.344)
		basis = tilt * Basis(Vector3.UP, -PI/4.0)
	return Transform3D(basis, seat)


func _add_modules(rows: Array[PackedFloat32Array], said: int, id: String, at: Transform3D) -> void:
	if not SOCKETS.has(id):
		return
	for slot in 2:
		var code := (said >> (8 + 4*slot)) & 15
		if code == 0 or (code > _tints.size() and code != NO_TINT):
			continue
		var tier := maxi(1, (said >> (16 + 2*slot)) & 3) - 1
		var paint: Color = Color.WHITE if code == NO_TINT else _primary[code - 1]
		var lamp: Color = Color.WHITE if code == NO_TINT else _tints[code - 1].srgb_to_linear()
		var power := 1.0 if LIT.has(said & 255) else 0.0
		if not _sockets.has(id):
			_sockets[id] = [_socket(id, 0), _socket(id, 1)]
		var t: Transform3D = at * _sockets[id][slot]
		var b := t.basis
		var p := t.origin
		rows[tier].append_array(PackedFloat32Array([
			b.x.x, b.y.x, b.z.x, p.x, b.x.y, b.y.y, b.z.y, p.y, b.x.z, b.y.z, b.z.z, p.z,
			paint.r, paint.g, paint.b, 1.0, lamp.r, lamp.g, lamp.b, power]))


## The mast takes the mix of the second tints. An empty beacon takes its own colour.
func _light_of(said: int, proto_name: String) -> Variant:
	var codes := [(said >> 8) & 15, (said >> 12) & 15]
	if codes == [0, 0]:
		var own: Variant = (ModGraphics.looks.get("bn", {}) as Dictionary).get(proto_name)
		return Color(str(own).left(6)) if own != null else null
	var sum := Vector3.ZERO
	var n := 0
	for code: int in codes:
		if code == 0:
			continue
		if code > _tints.size() and code != NO_TINT:
			return null
		var tint: Color = Color.WHITE if code == NO_TINT else _tints[code - 1]
		sum += Vector3(tint.r, tint.g, tint.b)
		n += 1
	sum /= n
	return Color(sum.x, sum.y, sum.z)


func _fill() -> void:
	if _refill & 1:
		_upload(_glows, drawn, 20, SLEEVE_FAR if enabled else REACH)
	for tier: int in _layers:
		if _refill & (2 << tier):
			_upload(_layers[tier], modules[tier], 20, MODULE_REACH)
	if _refill & 16 and _halos != null:
		_upload(_halos, halos, 16, 0.0)


## `reach`: only the chunks near the camera (_near), 0: all.
func _upload(layer: MultiMeshInstance3D, chunks: Dictionary, stride: int, reach: float) -> void:
	var all := PackedFloat32Array()
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for c: Vector2i in chunks:
		if _unseen.has(c) or (reach > 0.0 and not _near(c, reach)):
			continue
		all.append_array(chunks[c])
		lo = lo.min(Vector2(c) * 32.0)
		hi = hi.max(Vector2(c) * 32.0 + Vector2(32.0, 32.0))
	var n: int = all.size() / stride
	layer.visible = n > 0
	if n == 0:
		return
	var mm := layer.multimesh
	mm.instance_count = n
	mm.buffer = all
	mm.custom_aabb = AABB(Vector3(lo.x - 2.0, -64.0, lo.y - 2.0), Vector3(hi.x - lo.x + 4.0, 192.0, hi.y - lo.y + 4.0))
