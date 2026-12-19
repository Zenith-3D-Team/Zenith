extends Node3D
## Fluids and power from the mod: what is in each fluid box near the camera (`fl`) and which
## machines are short of power (`pw`), shown the way Factorio shows them: a blinking red
## lightning icon over a machine with no power, and a level window on storage tanks in the fluid's
## colour (when enabled). Cursor fluid/heat tooltips live in the optional Tooltips add-on. Low power
## has no icon, as in Factorio (a brownout only slows machines; the entity info says "Low power"):
## drawing one put lightning over machines Factorio shows as fine. Machines no pole reaches get
## Factorio's unplugged icon from the alerts (alert_icons.gd). Wires between poles are wires.gd.

const WorldMirror := preload("res://scripts/world/world.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const Looks := preload("res://scripts/world/looks.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const InterfaceState := preload("res://scripts/ui/interface_state.gd")
const AddonUi := preload("res://scripts/addons/addon_ui.gd")
const Kit := preload("res://scripts/ui/factorio/kit.gd")
const LocaleNames := preload("res://scripts/world/locale_names.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
## The red no-power alert, depth tested like alert_icons.gd's (no flicker, hidden behind buildings).
const IconShader := preload("res://shaders/billboard_icon_cut.gdshader")
const PipeFluidShader := preload("res://shaders/pipe_fluid.gdshader")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _shared_native: Variant = null

## Off unless --tank-window=on: the level window on storage tanks (the owner asked for it gone).
static var tank_windows := Switches.has("--tank-window=on")
## On unless --pipe-fluids=off: fluid shown inside windowed straight pipes.
static var pipe_fluids := Switches.on("--pipe-fluids")
## On unless --fluid-windows-index=off (perf-world-8): the units that can show a window (storage tanks,
## straight pipes with Factorio's window) are kept per chunk from entities_changed, _update_windows walks
## those instead of every fluid box in view, and a complete `fl` that changes no such unit's first box
## (fluid, amount, capacity) draws nothing again. The same windows either way.
static var windows_index := Switches.value("--fluid-windows-index", "on") != "off"
## Off in the base game (cursor fluid/heat tooltips are part of the optional Tooltips add-on only).
## Opt-in compatibility overrides via `--fluid-cursor-label`: `styled` (Factorio-styled icon + network
## tooltip) or `old` (raw unstyled text label from `fl`).
static var cursor_label_styled := Switches.value("--fluid-cursor-label").to_lower() == "styled"
static var cursor_label_old := Switches.value("--fluid-cursor-label").to_lower() == "old"
static var hover_run_rate := Switches.on("--hover-rate")
const HOVER_RUN_REBUILD_MSEC := 100
var _cursor_seen_unit := 0
var _cursor_rebuilt_msec := -1000000

const FLUID_PIPE_TYPES := ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe"]
const FLUID_SEGMENT_TYPES := ["pipe", "pipe-to-ground", "storage-tank", "infinity-pipe", "pump", "offshore-pump",
	"boiler", "generator", "assembling-machine", "furnace", "mining-drill", "fluid-turret", "reactor",
	"fusion-reactor", "fusion-generator", "thruster", "valve"]
const CURSOR_FONT_SIZE := 17
const CURSOR_ICON_SIZE := 24

const NO_POWER := 0
## Low power: no icon (Factorio draws none), but the entity info's status and dimmer lamps.
const LOW_POWER := 1
## Not connected to any pole: alert_icons.gd draws Factorio's unplugged icon from the alerts.
const NOT_CONNECTED := 2
## Factorio draws its 64-pixel alert pictures at half size: 32 pixels, one tile.
const ICON_SIZE := 1.0
## Factorio's no-power icon blinks: seconds per blink.
const BLINK := 1.0
## A storage tank's window: width and height in tiles, and how far up its middle is, as a
## share of the tank's height.
const WINDOW_SIZE := Vector2(0.42, 1.1)
const WINDOW_MIDDLE := 0.5

var world: WorldMirror
## The player input, for the hovered entity (`hovered`).
var input: Node
## The UI model (`hinfo.fseg` and `ask_hover_info`), set by main.gd or found via `input.hud.ui.model`.
var model: Variant = null
## unit -> [{"box", "fluid", "amount", "capacity", "temperature"}, ...]
var fluids := {}
## unit -> 0 (no power), 1 (low power) or 2 (not connected); machines with enough power aren't listed.
var unpowered := {}
## unit -> temperature (°C) of heat pipes, reactors and heat interfaces (`ht`).
var heat := {}

var _incoming := {"fl": {}, "pw": {}, "ht": {}}
var _frame := {"fl": -1, "pw": -1, "ht": -1}
var _icons: MultiMeshInstance3D  # the no-power icons
## Where the no-power icons are drawn (tests).
var icon_spots: Array[Transform3D] = []
## [Transform3D, linear Color, fill] for each drawn pipe fluid column (tests, since headless Dummy drops MultiMesh data).
var pipe_fluid_spots: Array = []
## [transforms, colours] of the tank windows last drawn (tests: headless Dummy drops MultiMesh data).
var window_spots: Array = [[], []]
var _windows: MultiMeshInstance3D
var _pipe_fluids: MultiMeshInstance3D
var _pipe_cavities := {}  # [Mesh, horizontal] -> {"cy", "r", "half_len"}
var _wired_world: WorldMirror
var _label := Label.new()
var _tooltip_layer: CanvasLayer = null
var _tooltip_panel: PanelContainer = null
var _tooltip_box: VBoxContainer = null
var _tooltip_sig := ""
var _hover_revision := -1
var _custom_cursor: Control
var _visuals_dirty := false
var _icons_dirty := false
var _windows_dirty := false
var _icon_chunks := {}  # Vector2i chunk -> true (chunks currently contributing no-power icons)
var _window_chunks := {}  # Vector2i chunk -> true (chunks currently contributing fluid windows)
var icon_rebuilds := 0  # (tests) how many times _update_icons ran
var window_rebuilds := 0  # (tests) how many times _update_windows ran
var fl_skips := 0  # (tests) complete `fl`s that changed no window (windows_index)
## (windows_index) chunk -> {unit: true}: its storage tanks and windowed straight pipes (_windowable).
var _win_units := {}
var _indexed_world: WorldMirror
var _kind_of := {}  # (windows_index) proto id -> 0 other, 1 storage tank, 2 pipe
## (windows_index) chunk -> {unit: [Rec, pc, dir, its column's Transform3D or null]} (_pipe_xform), dropped when the
## chunk changes, the models do (ModelLibrary.generation) or the world's records are read again.
var _pipe_xforms := {}
var _model_generation := -1

static var _core_textures := {}  # path under data/ -> Texture2D or null
var _native: Variant = null


static func _ensure_shared_native() -> Variant:
	if _shared_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_shared_native = ClassDB.instantiate(&"EnvironmentNative")
	return _shared_native


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_native = ClassDB.instantiate(&"EnvironmentNative")
	return _native


func _ready() -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var m := ShaderMaterial.new()
	m.shader = IconShader
	var texture := core_texture("core/graphics/icons/alerts/electricity-icon-red.png")
	m.set_shader_parameter("icon", texture if texture != null else _fallback_texture(Color(0.9, 0.2, 0.15)))
	m.set_shader_parameter("blink_period", BLINK)
	_icons = _multimesh(quad, m, false)
	_icons.add_to_group(InterfaceState.GROUP)  # gone while the interface is hidden (interface_state.gd)
	InterfaceState.follow(_icons)

	var window := BoxMesh.new()
	window.size = Vector3.ONE
	var glass := StandardMaterial3D.new()
	glass.vertex_color_use_as_albedo = true
	glass.roughness = 0.25
	glass.metallic = 0.2
	_windows = _multimesh(window, glass, true)

	var pipe_mat := ShaderMaterial.new()
	pipe_mat.shader = Looks.shader_for(PipeFluidShader)
	_pipe_fluids = _multimesh(_pipe_fluid_mesh(), pipe_mat, true, true)

	_tooltip_layer = CanvasLayer.new()
	add_child(_tooltip_layer)
	_label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.7))
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 4)
	_label.visible = false
	_tooltip_layer.add_child(_label)
	_ensure_tooltip_ui()


func _exit_tree() -> void:
	if is_instance_valid(_wired_world) and _wired_world.entities_changed.is_connected(_on_entities_changed):
		_wired_world.entities_changed.disconnect(_on_entities_changed)
	_wired_world = null


func _multimesh(mesh: Mesh, material: Material, colors: bool, custom := false) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = colors
	mm.use_custom_data = custom
	mm.mesh = mesh
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = material
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	return mmi


func reset() -> void:
	fluids.clear()
	unpowered.clear()
	heat.clear()
	_pipe_cavities.clear()
	pipe_fluid_spots.clear()
	_icon_chunks.clear()
	_window_chunks.clear()
	icon_rebuilds = 0
	window_rebuilds = 0
	fl_skips = 0
	_win_units.clear()
	_kind_of.clear()
	_pipe_xforms.clear()
	_indexed_world = null  # read again from the world's chunks on the next frame
	for t in _frame:
		_frame[t] = -1
		_incoming[t] = {}
	_visuals_dirty = true
	_icons_dirty = true
	_windows_dirty = true


func _chunk_has_any(chunk: Vector2i, table: Dictionary) -> bool:
	if world == null or table.is_empty():
		return false
	var cv = world.chunks.get(chunk)
	if cv == null:
		return false
	for rec in cv.entities.values():
		if table.has(rec.unit):
			return true
	return false


func _on_entities_changed(chunk: Vector2i) -> void:
	if _icon_chunks.has(chunk) or _chunk_has_any(chunk, unpowered):
		_icons_dirty = true
	if windows_index and _indexed_world == world:
		_pipe_xforms.erase(chunk)
		var units := _index_chunk(chunk)
		if _windows_dirty or _window_chunks.has(chunk):
			_windows_dirty = true
			return
		for unit in units:
			if fluids.has(unit):
				_windows_dirty = true
				return
		return
	if _window_chunks.has(chunk) or _chunk_has_any(chunk, fluids):
		_windows_dirty = true


## (windows_index) Whether a record can show a window: a storage tank, or a straight pipe with Factorio's
## window (world.gd sets `pw`, `pc` its connections), what _update_windows draws from.
func _windowable(rec: WorldMirror.Rec) -> bool:
	var kind: Variant = _kind_of.get(rec.proto_id)
	if kind == null:
		var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
		kind = 0 if proto == null else (1 if proto.type == "storage-tank" else (2 if proto.type == "pipe" else 0))
		if proto != null:
			_kind_of[rec.proto_id] = kind
	if int(kind) == 1:
		return true
	return int(kind) == 2 and rec.extra.has("pw") and (int(rec.extra.get("pc", 0)) & 15) in [5, 10]


## (windows_index) A chunk's windowable units read again (one pass over its records); returns them.
func _index_chunk(chunk: Vector2i) -> Dictionary:
	var units := {}
	var cv = world.chunks.get(chunk)
	if cv != null:
		for rec in cv.entities.values():
			if _windowable(rec):
				units[rec.unit] = true
	if units.is_empty():
		_win_units.erase(chunk)
	else:
		_win_units[chunk] = units
	return units


## (windows_index) Every chunk read (a new world, or after reset()).
func _index_all() -> void:
	_win_units.clear()
	_pipe_xforms.clear()
	_indexed_world = world
	for c in world.chunks:
		_index_chunk(c)


## (windows_index) Whether a complete `fl` changes what a window shows: a windowable unit gained or lost
## its boxes, or its first box's fluid, amount or capacity moved (all _update_windows reads of `fl`).
func _fl_changes_windows(before: Dictionary, after: Dictionary) -> bool:
	var units := PackedInt32Array()
	for c in _win_units:
		for unit in _win_units[c]:
			units.append(int(unit))
	var nat: Variant = _ensure_native()
	return bool(nat.fp_fl_windows_changed(units, before, after))


## True when the machine has no power or isn't connected (low power counts as powered, dimly).
func has_no_power(unit: int) -> bool:
	var state := int(unpowered.get(unit, -1))
	return state == NO_POWER or state == NOT_CONNECTED


func power_state(unit: int) -> int:
	return int(unpowered.get(unit, -1))


## One part of `fl` ([unit, box, fluid id, amount, capacity, temperature, ...]), `pw`
## ([unit, 0|1|2, ...]) or `ht` ([unit, temperature, ...]); a complete update replaces the last.
func handle(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if not _frame.has(t):
		return
	var k := int(msg.get("k", 0))
	if k != int(_frame[t]):
		_frame[t] = k
		_incoming[t] = {}
	var into: Dictionary = _incoming[t]
	var list = msg.get("l")
	if list is Array:
		if t == "fl":
			var i := 0
			while i + 5 < list.size():
				var unit := int(list[i])
				if not into.has(unit):
					into[unit] = []
				(into[unit] as Array).append({"box": int(list[i + 1]), "fluid": world.protos.fluid_name(int(list[i + 2])),
					"amount": int(list[i + 3]), "capacity": int(list[i + 4]), "temperature": int(list[i + 5])})
				i += 6
		else:
			var i := 0
			while i + 1 < list.size():
				into[int(list[i])] = int(list[i + 1])
				i += 2
	if int(msg.get("part", 1)) < int(msg.get("parts", 1)):
		return
	if t == "fl":
		var before := fluids
		fluids = into
		if not windows_index or world == null or _indexed_world != world or _windows_dirty \
				or _fl_changes_windows(before, into):
			_windows_dirty = true
		else:
			fl_skips += 1
	elif t == "ht":
		heat = into
		if world != null and world.animator != null:
			world.animator.heat_changed(heat)
	else:
		unpowered = into
		_icons_dirty = true
	_incoming[t] = {}


func _process(delta: float) -> void:
	InterfaceState.follow(_icons)
	if world == null:
		return
	if _wired_world != world:
		if is_instance_valid(_wired_world) and _wired_world.entities_changed.is_connected(_on_entities_changed):
			_wired_world.entities_changed.disconnect(_on_entities_changed)
		_wired_world = world
		if not world.entities_changed.is_connected(_on_entities_changed):
			world.entities_changed.connect(_on_entities_changed)
	if windows_index and _indexed_world != world:
		_index_all()
		_windows_dirty = true
	if _model_generation != ModelLibrary.generation:
		_model_generation = ModelLibrary.generation  # tops of models that were still being made
		_pipe_cavities.clear()
		_pipe_xforms.clear()
		_icons_dirty = true
		_windows_dirty = true
	if _visuals_dirty:
		_visuals_dirty = false
		_icons_dirty = true
		_windows_dirty = true
	if _icons_dirty:
		_icons_dirty = false
		_update_icons()
	if _windows_dirty:
		_windows_dirty = false
		_update_windows()
	_update_label(delta)


## Icons sit just above the machine, like Factorio's alerts over the entity; only for no power.
func _update_icons() -> void:
	icon_rebuilds += 1
	_icon_chunks.clear()
	var list: Array[Transform3D] = []
	var pos_arr := PackedVector2Array()
	var tops_arr := PackedFloat32Array()
	for unit in unpowered:
		var rec: WorldMirror.Rec = world.entities.get(unit)
		if rec == null or int(unpowered[unit]) != NO_POWER:
			continue
		_icon_chunks[rec.chunk] = true
		var top := entity_top(rec)
		pos_arr.append(rec.pos)
		tops_arr.append(top)
		list.append(Transform3D(Basis.from_scale(Vector3.ONE * ICON_SIZE), Vector3(rec.pos.x, top + 0.25 + ICON_SIZE * 0.5, rec.pos.y)))
	icon_spots = list
	var mm := _icons.multimesh
	mm.instance_count = list.size()
	if list.size() > 0:
		var nat: Variant = _ensure_native()
		mm.buffer = nat.fp_pack_no_power_icons(pos_arr, tops_arr, ICON_SIZE)


## How many no-power icons are drawn (tests).
func icon_count() -> int:
	return _icons.multimesh.instance_count if _icons != null else 0


## How many windowed pipe fluid columns are drawn (tests).
func pipe_fluid_count() -> int:
	return _pipe_fluids.multimesh.instance_count if _pipe_fluids != null else 0


## Storage tanks show how full they are through a window on their south face (the side the
## camera looks at), the fluid's colour rising behind dark glass; windowed straight pipes show a
## flowing column inside their glass window.
func _update_windows() -> void:
	window_rebuilds += 1
	_window_chunks.clear()
	var xforms: Array[Transform3D] = []
	var colors: Array[Color] = []
	var tank_pos := PackedVector2Array()
	var tank_tops := PackedFloat32Array()
	var tank_faces := PackedFloat32Array()
	var tank_ghs := PackedFloat32Array()
	var tank_amounts := PackedFloat32Array()
	var tank_caps := PackedFloat32Array()
	var tank_cols := PackedColorArray()
	var pipe_xforms: Array[Transform3D] = []
	var pipe_colors: Array[Color] = []
	var pipe_custom: Array[Color] = []
	var want_pipes := pipe_fluids and ModelLibrary.pipe_windows
	if windows_index and _indexed_world == world:
		for c in _win_units:
			var kept: Dictionary = _pipe_xforms.get(c, {})
			if kept.is_empty():
				_pipe_xforms[c] = kept
			for unit in _win_units[c]:
				var boxes: Variant = fluids.get(unit)
				if boxes == null:
					continue
				var rec: WorldMirror.Rec = world.entities.get(unit)
				if rec == null or rec.chunk != c:
					continue
				var box: Dictionary = (boxes as Array)[0]
				if int(_kind_of.get(rec.proto_id, 0)) != 2:
					_window_of(rec, box, want_pipes, tank_pos, tank_tops, tank_faces, tank_ghs,
						tank_amounts, tank_caps, tank_cols, pipe_xforms, pipe_colors, pipe_custom)
					continue
				if not want_pipes:
					continue
				# A pipe: where its column stands is kept until its chunk changes or the models do.
				_window_chunks[rec.chunk] = true
				var at: Variant = kept.get(unit)
				var pc := int(rec.extra.get("pc", 0))
				if at == null or (at as Array)[0] != rec or int((at as Array)[1]) != pc or int((at as Array)[2]) != rec.dir:
					at = [rec, pc, rec.dir, _pipe_xform(rec, world.protos.entity(rec.proto_id))]
					kept[unit] = at
				if (at as Array)[3] != null:
					_pipe_column((at as Array)[3], box, pipe_xforms, pipe_colors, pipe_custom)
	else:
		for unit in fluids:
			var rec: WorldMirror.Rec = world.entities.get(unit)
			if rec == null:
				continue
			_window_of(rec, (fluids[unit] as Array)[0], want_pipes, tank_pos, tank_tops, tank_faces, tank_ghs,
				tank_amounts, tank_caps, tank_cols, pipe_xforms, pipe_colors, pipe_custom)
	if not tank_pos.is_empty():
		var nat: Variant = _ensure_native()
		var packed: Array = nat.fp_pack_tank_windows(tank_pos, tank_tops, tank_faces, tank_ghs,
			tank_amounts, tank_caps, tank_cols, WINDOW_SIZE.x, WINDOW_SIZE.y, WINDOW_MIDDLE)
		var px: Array = packed[0] as Array
		var pc: PackedColorArray = packed[1] as PackedColorArray
		xforms.assign(px)
		for i in pc.size():
			colors.append(pc[i])
	_draw_windows(xforms, colors, pipe_xforms, pipe_colors, pipe_custom)


## One fluid box's window (`box` the unit's first): a tank's level, or a windowed straight pipe's column,
## into the arrays _draw_windows draws.
func _window_of(rec: WorldMirror.Rec, box: Dictionary, want_pipes: bool, tank_pos: PackedVector2Array,
		tank_tops: PackedFloat32Array, tank_faces: PackedFloat32Array, tank_ghs: PackedFloat32Array,
		tank_amounts: PackedFloat32Array, tank_caps: PackedFloat32Array, tank_cols: PackedColorArray,
		pipe_xforms: Array[Transform3D], pipe_colors: Array[Color], pipe_custom: Array[Color]) -> void:
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id)
	if proto == null:
		return
	if proto.type == "storage-tank":
		if not tank_windows:
			return
		_window_chunks[rec.chunk] = true
		var top := entity_top(rec)
		var face := _south_face(rec, proto)
		tank_pos.append(rec.pos)
		tank_tops.append(top)
		tank_faces.append(face)
		tank_ghs.append(GroundHeight.at(rec.pos.x, face))
		tank_amounts.append(float(box["amount"]))
		tank_caps.append(float(box["capacity"]))
		tank_cols.append(world.protos.fluid_colors.get(str(box["fluid"]), Color(0.3, 0.5, 0.8)) as Color)
	elif want_pipes and proto.type == "pipe" and rec.extra.has("pw"):
		_window_chunks[rec.chunk] = true
		var at: Variant = _pipe_xform(rec, proto)
		if at != null:
			_pipe_column(at, box, pipe_xforms, pipe_colors, pipe_custom)


## A windowed straight pipe's fluid column where it stands (its glass's cavity), or null: not straight, its
## model has no window, or no mesh yet. Nothing here reads `fl` (_pipe_xforms keeps it, windows_index).
func _pipe_xform(rec: WorldMirror.Rec, proto: ProtoDB.EntityProto) -> Variant:
	var pc := int(rec.extra.get("pc", 0)) & 15
	if not (pc in [5, 10]):
		return null
	if not ModelLibrary.model_name(proto.name, proto.type, rec.extra, rec.dir).ends_with("-window"):
		return null
	var mesh := world.ready_mesh(proto, rec)
	if mesh == null:
		return null
	var horizontal := pc == 10
	var cav := _pipe_cavity(mesh, horizontal)
	var rot := Basis(Vector3.UP, PI * 0.5) if horizontal else Basis.IDENTITY
	var basis := rot * Basis.from_scale(Vector3(float(cav["r"]), float(cav["r"]), float(cav["half_len"]) * 2.0))
	return Transform3D(basis, Vector3(rec.pos.x, float(cav["cy"]), rec.pos.y))


## A pipe's column at `at` in its fluid's colour, as full as its box (`box` its first); none without a fluid.
func _pipe_column(at: Transform3D, box: Dictionary, pipe_xforms: Array[Transform3D], pipe_colors: Array[Color],
		pipe_custom: Array[Color]) -> void:
	var fluid_name := str(box.get("fluid", ""))
	if fluid_name == "":
		return
	var amount := float(box["amount"])
	var capacity := maxf(float(box["capacity"]), 1.0)
	var fill := clampf(amount / capacity, 0.08, 1.0) if amount > 0.0 else 0.06
	pipe_xforms.append(at)
	var fc: Color = world.protos.fluid_colors.get(fluid_name, Color(0.3, 0.5, 0.8))
	pipe_colors.append(fc.srgb_to_linear())
	pipe_custom.append(Color(fill, 0.0, 0.0, 0.0))


## The windows and pipe columns drawn (_update_windows).
func _draw_windows(xforms: Array[Transform3D], colors: Array[Color], pipe_xforms: Array[Transform3D],
		pipe_colors: Array[Color], pipe_custom: Array[Color]) -> void:
	window_spots = [xforms, colors]
	var mm := _windows.multimesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		mm.set_instance_color(i, colors[i])
	if _pipe_fluids != null:
		pipe_fluid_spots.clear()
		var pmm := _pipe_fluids.multimesh
		pmm.instance_count = pipe_xforms.size()
		for i in pipe_xforms.size():
			pmm.set_instance_transform(i, pipe_xforms[i])
			pmm.set_instance_color(i, pipe_colors[i])
			pmm.set_instance_custom_data(i, pipe_custom[i])
			pipe_fluid_spots.append([pipe_xforms[i], pipe_colors[i], pipe_custom[i].r])


## Unit horizontal Z-axis cylinder (radius 1, z in [-0.5, +0.5], 24 segments) with closed end caps,
## clockwise front-face winding for Godot cull_back.
static func _pipe_fluid_mesh() -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	var parts: Array = nat.fp_build_pipe_fluid_mesh()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = parts[0]
	arrays[Mesh.ARRAY_NORMAL] = parts[1]
	arrays[Mesh.ARRAY_INDEX] = parts[2]
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return out


static func _is_glass_material(mat: Material) -> bool:
	if mat is BaseMaterial3D:
		return (mat as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
	if mat is ShaderMaterial:
		var sm := mat as ShaderMaterial
		var sh := sm.shader
		if sh == ModelLibrary.FactorioAlphaShader or sh == Looks.shader_for(ModelLibrary.FactorioAlphaShader):
			return true
		if sm.resource_name.to_lower().contains("glass"):
			return true
	return false


## Inner cylinder centre height, radius, and half-length under a windowed pipe mesh's glass.
func _pipe_cavity(mesh: Mesh, horizontal: bool) -> Dictionary:
	var key := [mesh, horizontal]
	if _pipe_cavities.has(key):
		return _pipe_cavities[key]
	var kept: Variant = mesh.get_meta(ModelLods.ARRAYS_META) if mesh.has_meta(ModelLods.ARRAYS_META) else null
	var glass_verts: Array = []
	for s in mesh.get_surface_count():
		if not _is_glass_material(mesh.surface_get_material(s)):
			continue
		var arrays: Array = kept[s] if kept is Array and s < (kept as Array).size() and (kept as Array)[s] is Array else mesh.surface_get_arrays(s)
		var v_var: Variant = arrays[Mesh.ARRAY_VERTEX] if arrays.size() > Mesh.ARRAY_VERTEX else null
		if v_var is PackedVector3Array:
			glass_verts.append(v_var)
	var nat: Variant = _ensure_native()
	var out: Dictionary = nat.fp_compute_pipe_cavity(glass_verts, horizontal, mesh.get_aabb())
	_pipe_cavities[key] = out
	return out


func _south_face(rec: WorldMirror.Rec, proto: ProtoDB.EntityProto) -> float:
	var mesh := world.ready_mesh(proto, rec)
	if mesh != null:
		return rec.pos.y + mesh.get_aabb().end.z + 0.02
	var rect := WorldMirror.selection_rect(proto, rec.pos, rec.dir)
	return rect.end.y - rect.size.y * (1.0 - Visuals.SHRINK) * 0.5 + 0.02


func _ensure_tooltip_ui() -> void:
	if _tooltip_panel != null:
		return
	if _tooltip_layer == null:
		_tooltip_layer = CanvasLayer.new()
		add_child(_tooltip_layer)
	_tooltip_panel = PanelContainer.new()
	_tooltip_panel.name = "FluidCursorTooltip"
	_tooltip_panel.theme = Kit.theme()
	_tooltip_panel.theme_type_variation = "FTooltip"
	_tooltip_panel.add_theme_stylebox_override("panel", Kit.style_with_margins("tooltip", 8, 5, 8, 5))
	_tooltip_panel.texture_filter = Kit.FILTER
	_tooltip_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tooltip_panel.visible = false
	_tooltip_box = VBoxContainer.new()
	_tooltip_box.add_theme_constant_override("separation", Kit.px(3))
	_tooltip_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tooltip_box.visible = false
	_tooltip_panel.add_child(_tooltip_box)
	_tooltip_layer.add_child(_tooltip_panel)


func _ui_model() -> Variant:
	if model != null:
		return model
	if input == null:
		return null
	var hud: Variant = input.get("hud")
	if hud == null:
		return null
	var ui: Variant = hud.get("ui")
	return ui.get("model") if ui != null else null


func _wants_hinfo(rec: WorldMirror.Rec, ptype: String) -> bool:
	if fluids.has(rec.unit):
		return true
	var provider: Node = AddonUi.hover_provider
	if _custom_cursor != null and is_instance_valid(provider):
		var wanted: bool = provider.call("wants_hinfo", ptype) if provider.has_method("wants_hinfo") else provider.handles_entity(ptype, {})
		if wanted:
			return true
	return ptype in FLUID_SEGMENT_TYPES


func _fl_rows_for(unit: int) -> Array:
	var out: Array = []
	for box in fluids.get(unit, []):
		var fname := str(box.get("fluid", ""))
		if fname == "":
			continue
		out.append({
			"fluid": fname,
			"amount": int(box.get("amount", 0)),
			"capacity": int(box.get("capacity", 0)),
			"temp": int(box.get("temperature", 15)),
		})
	return out


func _hide_cursor_tooltip() -> void:
	_label.visible = false
	if _tooltip_panel != null:
		_tooltip_panel.visible = false


func _rebuild_tooltip(fluid_rows: Array, heat_temp: Variant) -> void:
	for c in _tooltip_box.get_children():
		_tooltip_box.remove_child(c)
		c.queue_free()
	var font := Kit.font("semibold")
	var font_sz := Kit.px(CURSOR_FONT_SIZE)
	var icon_sz := Kit.pxv(CURSOR_ICON_SIZE, CURSOR_ICON_SIZE)
	for entry in fluid_rows:
		var fd: Dictionary = entry
		var fname := str(fd["fluid"])
		var amt := int(fd["amount"])
		var cap := int(fd["capacity"])
		var temp := int(fd["temp"])
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", Kit.px(6))
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var icon := TextureRect.new()
		Kit.icon_into(icon, fname)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = icon_sz
		icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		icon.texture_filter = Kit.ICON_FILTER
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(icon)
		var txt := "%s / %s" % [_amount(amt), _amount(cap)] if cap > 0 else _amount(amt)
		if temp != 15:
			txt += " (%d °C)" % temp
		var lbl := Kit.label(txt)
		lbl.add_theme_font_override("font", font)
		lbl.add_theme_font_size_override("font_size", font_sz)
		lbl.add_theme_color_override("font_color", Kit.WHITE)
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		row.add_child(lbl)
		_tooltip_box.add_child(row)
	if heat_temp != null:
		var hlbl := Kit.label("Temperature: %d °C" % int(heat_temp))
		hlbl.add_theme_font_override("font", font)
		hlbl.add_theme_font_size_override("font_size", font_sz)
		hlbl.add_theme_color_override("font_color", Kit.WHITE)
		hlbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_tooltip_box.add_child(hlbl)


## Currently hovered static entity or mover (trains/vehicles), matching EntityInfo.
func _hovered_rec() -> WorldMirror.Rec:
	if input == null:
		return null
	if input.has_method("_selected_entity"):
		return input.call("_selected_entity")
	return input.get("hovered")


## The hovered entity's cursor tooltip host for an active `AddonUi.hover_provider` (the optional
## Tooltips add-on). Hidden in the base game unless `--fluid-cursor-label=styled` or `=old` is set.
func _update_label(delta := 0.0) -> void:
	var rec: WorldMirror.Rec = _hovered_rec()
	if rec == null or InterfaceState.hidden():
		_cursor_seen_unit = 0
		_hide_cursor_tooltip()
		return
	var proto: ProtoDB.EntityProto = world.protos.entity(rec.proto_id) if world != null and world.protos != null else null
	var ptype := proto.type if proto != null else ""
	var eff_unit: int = rec.unit
	if eff_unit == 0:
		if ptype != "resource":
			_cursor_seen_unit = 0
			_hide_cursor_tooltip()
			return
		eff_unit = -1 - (absi(rec.fixed.x * 73856093 ^ rec.fixed.y * 19349663) % 1000000000)
	var mouse := get_viewport().get_mouse_position() if get_viewport() != null else Vector2.ZERO
	var fast: bool = input != null and input.get("hover_fast") == true
	var running: bool = input != null and input.get("hover_running") == true
	var now := Time.get_ticks_msec()
	if not cursor_label_old:
		if fast and eff_unit != _cursor_seen_unit:
			if _tooltip_panel != null and _tooltip_panel.visible:
				_tooltip_panel.visible = false
			return
		if running and hover_run_rate and eff_unit != _cursor_seen_unit and now - _cursor_rebuilt_msec < HOVER_RUN_REBUILD_MSEC:
			if _tooltip_panel != null and _tooltip_panel.visible and _custom_cursor != null and _custom_cursor.has_method("reposition"):
				_custom_cursor.reposition(self, mouse)
			return
	if cursor_label_old:
		if _tooltip_panel != null:
			_tooltip_panel.visible = false
		if rec.unit == 0:
			_label.visible = false
			return
		var lines: PackedStringArray = []
		for box in fluids.get(rec.unit, []):
			var line := "%s: %s / %s" % [LocaleNames.item(str(box["fluid"])), _amount(int(box["amount"])), _amount(int(box["capacity"]))]
			if int(box["temperature"]) != 15:
				line += " at %d °C" % int(box["temperature"])
			lines.append(line)
		if heat.has(rec.unit):
			lines.append("Temperature: %d °C" % int(heat[rec.unit]))
		# Power is the entity info's status line, as in Factorio (entity_info.gd), not this one.
		if lines.is_empty():
			_label.visible = false
			return
		_label.text = "\n".join(lines)
		_label.position = mouse + Vector2(18, 18)
		_label.visible = true
		return

	_label.visible = false
	_ensure_tooltip_ui()
	if _hover_revision != AddonUi.hover_revision:
		_hover_revision = AddonUi.hover_revision
		if is_instance_valid(_custom_cursor):
			_tooltip_panel.remove_child(_custom_cursor)
			_custom_cursor.queue_free()
		_custom_cursor = null
		_tooltip_box.visible = false
		_tooltip_panel.scale = Vector2.ONE
		_tooltip_sig = ""
		if is_instance_valid(AddonUi.hover_provider):
			_custom_cursor = AddonUi.hover_provider.create_cursor()
			if _custom_cursor != null:
				_tooltip_panel.add_child(_custom_cursor)
	if _custom_cursor == null and not cursor_label_styled:
		_hide_cursor_tooltip()
		return
	Kit.poll_icons()
	var m: Variant = _ui_model()
	if m != null and _wants_hinfo(rec, ptype):
		if m.has_method("ask_hover_info_ex"):
			m.ask_hover_info_ex(eff_unit, rec.proto_id, rec.fixed, running, rec.extra.hash())
		else:
			m.ask_hover_info(eff_unit, rec.proto_id, rec.fixed)
	var hinfo_var: Variant = m.get("hover_info") if m != null else null
	var hinfo: Dictionary = hinfo_var if hinfo_var is Dictionary else {}
	var has_hinfo := int(hinfo.get("u", 0)) == eff_unit
	var fluid_rows: Array = []
	if rec.unit == 0:
		pass
	elif has_hinfo and hinfo.get("fseg") is Array and (hinfo["fseg"] as Array).size() >= 3:
		var fseg: Array = hinfo["fseg"]
		var fname := str(fseg[0])
		if fname != "":
			fluid_rows.append({
				"fluid": fname,
				"amount": int(fseg[1]),
				"capacity": int(fseg[2]),
				"temp": int(fseg[3]) if fseg.size() >= 4 else 15,
			})
		elif not (ptype in FLUID_PIPE_TYPES):
			fluid_rows = _fl_rows_for(rec.unit)
	elif has_hinfo and hinfo.get("fl") is Array and not (hinfo["fl"] as Array).is_empty():
		for box in hinfo["fl"]:
			if box is Dictionary:
				var bd: Dictionary = box
				var fname := str(bd.get("fluid", ""))
				if fname != "":
					fluid_rows.append({
						"fluid": fname,
						"amount": int(bd.get("amount", 0)),
						"capacity": int(bd.get("capacity", 0)),
						"temp": int(bd.get("temperature", 15)),
					})
	else:
		fluid_rows = _fl_rows_for(rec.unit)

	var heat_temp: Variant = heat[rec.unit] if rec.unit != 0 and heat.has(rec.unit) else null
	if _custom_cursor != null and not cursor_label_styled:
		if _custom_cursor.present_hover(self, hinfo if has_hinfo else {}, fluid_rows, heat_temp, mouse, delta):
			if eff_unit != _cursor_seen_unit:
				_cursor_seen_unit = eff_unit
				_cursor_rebuilt_msec = now
			return
		if _custom_cursor.visible:
			_custom_cursor.hide()
			_tooltip_panel.scale = Vector2.ONE
			_tooltip_sig = ""
		_tooltip_panel.visible = false
		return
	if _custom_cursor != null and _custom_cursor.visible:
		_custom_cursor.hide()
		_tooltip_panel.scale = Vector2.ONE
		_tooltip_sig = ""
	if fluid_rows.is_empty() and heat_temp == null:
		_tooltip_panel.visible = false
		return
	_tooltip_box.visible = true

	var sig_parts := PackedStringArray()
	for entry in fluid_rows:
		var fd: Dictionary = entry
		sig_parts.append("%s|%d|%d|%d" % [str(fd["fluid"]), int(fd["amount"]), int(fd["capacity"]), int(fd["temp"])])
	if heat_temp != null:
		sig_parts.append("H|%d" % int(heat_temp))
	sig_parts.append("S|%d" % Kit.px(100))
	var sig := ";".join(sig_parts)
	if sig != _tooltip_sig:
		_tooltip_sig = sig
		_rebuild_tooltip(fluid_rows, heat_temp)
		_tooltip_panel.reset_size()
	var pos := mouse + Vector2(Kit.px(18), Kit.px(18))
	var vp := get_viewport()
	if vp != null:
		var vp_size := vp.get_visible_rect().size
		var tip_size := _tooltip_panel.get_combined_minimum_size()
		if vp_size.x > 0 and tip_size.x > 0:
			pos.x = minf(pos.x, maxf(0.0, vp_size.x - tip_size.x - Kit.px(4)))
		if vp_size.y > 0 and tip_size.y > 0:
			pos.y = minf(pos.y, maxf(0.0, vp_size.y - tip_size.y - Kit.px(4)))
	_tooltip_panel.position = pos
	_tooltip_panel.visible = true
	if eff_unit != _cursor_seen_unit:
		_cursor_seen_unit = eff_unit
		_cursor_rebuilt_msec = now


## Like Factorio's fluid amounts: 180, 1.5k, 12.4k, 25k, 1.2M.
static func _amount(n: int) -> String:
	if n < 1000:
		return str(n)
	if n >= 1000000:
		return ("%.1f" % (n / 1000000.0)).trim_suffix(".0") + "M"
	return ("%.1f" % (n / 1000.0)).trim_suffix(".0") + "k"


## The top of the entity as drawn: its full model (body, moving parts and arm rig; for a ghost, the
## entity it will build), or its placeholder box.
func entity_top(rec: WorldMirror.Rec) -> float:
	return entity_top_in(world, rec)


static func entity_top_in(w: WorldMirror, rec: WorldMirror.Rec) -> float:
	if w == null or rec == null:
		return 1.0
	var proto: ProtoDB.EntityProto = w.protos.entity(rec.proto_id)
	if proto == null:
		return 1.0
	if proto.type == "entity-ghost" and rec.extra.has("gh"):
		var inner: ProtoDB.EntityProto = w.protos.entity(int(rec.extra["gh"]))
		if inner != null:
			proto = inner
	var mesh := w.ready_mesh(proto, rec, rec.dir)
	var top := ModelLibrary.top_for_entity(proto.name, proto.type, rec.extra, rec.dir)
	if top <= 0.0:
		top = mesh.get_aabb().end.y if mesh != null else Visuals.height_for(proto)
	if proto.type == "inserter":
		top = maxf(top, 1.15)  # unrigged inserter arms rise above the 0.3 base (inserter_arms.gd)
	return top


## A texture from Factorio's own data folder (`core/graphics/...`), read at runtime from the
## player's install like item icons; null without one. Icons that carry their smaller mipmaps
## to the right (a 120x64 image) are cut to the square on the left.
static func core_texture(path: String) -> Texture2D:
	if _core_textures.has(path):
		return _core_textures[path]
	var texture: Texture2D = null
	var dir := ItemIcons.factorio_data_dir()
	if dir != "" and FileAccess.file_exists(dir.path_join(path)):
		var image := Image.load_from_file(dir.path_join(path))
		if image != null:
			image.convert(Image.FORMAT_RGBA8)
			var h := image.get_height()
			if image.get_width() > h * 3 / 2:
				image = image.get_region(Rect2i(0, 0, h, h))
			image.fix_alpha_edges()  # as GuiAssets: no dark rim in the smaller mipmaps
			image.generate_mipmaps()
			texture = ImageTexture.create_from_image(image)
	_core_textures[path] = texture
	return texture


## Without a Factorio install: a plain disc in the icon's colour.
static func _fallback_texture(color: Color) -> Texture2D:
	var image := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	for y in 32:
		for x in 32:
			var d := Vector2(x - 15.5, y - 15.5).length()
			image.set_pixel(x, y, color if d < 14.0 else Color(0, 0, 0, 0))
	return ImageTexture.create_from_image(image)
