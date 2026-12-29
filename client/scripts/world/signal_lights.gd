extends Node3D
## Rail signal and chain signal distance glows, a train stop's two lights and machines' status lamps.
## Gives every active `rail-signal` and `rail-chain-signal` (green/yellow/red/blue, from live
## `st` or chunk-snapshot `extra.sg` hints past `focus.r`) an additive billboard glow card drawn
## after screen-space grading (`SignalGlows` MultiMesh). Real `OmniLight3D`s are off by default
## (`--signal-omni-lights=on` restores the pooled LOD-tied real `OmniLight3D`s).
##
## A train stop (`st` 0 to 4) shows two small lamps under its sign, as Factorio blinks them: STOP_GLOWS. A lamp is
## a row of LAMPS, its colour and how it blinks; the row's blink goes along as the colour's alpha (nothing else
## uses it) and signal_glow.gdshader does the blinking on the clock the machines' animations run on, so a light
## that blinks costs no more than one that doesn't. More kinds of lamps are more rows.
##
## A machine whose prototype has a status lamp (the graphics list's `st`: Factorio's electric and big mining drill,
## and mods' machines) shows it in the colour of what it is doing (world.gd machine_state, `mst`), by day as by
## night. A model with a lamp of its own (ModelLibrary.lamp_of: the Zenith pack's drill) has that part lit, drawn
## again in the colour (LampShape); a machine whose model has none, a round glow where the lamp is.
## Machines are many, so the walk over them is native (add_machine_lamps), once a refresh.
##
## A wall on the circuit network beside a gate has a small light on that side (WallPrototype wall_diode_green,
## wall_diode_red): green while the gate opens or is open, red while it is shut (its `st`; none until that is known).

const RecordScan := preload("res://scripts/world/record_scan.gd")
const LIT_TYPES := ["rail-signal", "rail-chain-signal", "train-stop", "wall"]
const ProtoDB := preload("res://scripts/world/protos.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const LampLights := preload("res://scripts/world/lamp_lights.gd")
const ModGraphics := preload("res://scripts/world/mod_graphics.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const GLOW_SHADER := preload("res://shaders/signal_glow.gdshader")
const LAMP_SHADER := preload("res://shaders/machine_lamp.gdshader")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const REFRESH := 0.5
const ON_DARKNESS := 0.3
const DAY_GLOW := 0.25
const DAY_LIGHT := 0.0
const GLOW_INTENSITY := 0.55
const GLOW_SIZE := Vector2(0.36, 0.36)

## LOD tiers scaled from `far_chunks.detail_distance()` by Settings > Graphics > Level of detail.
const LOD_TIERS := {"low": [0.6, 24], "medium": [0.95, 48], "high": [1.25, 96], "ultra": [1.5, 128]}
const DETAIL_DIST_MIN := 24.0
const DETAIL_DIST_MAX := 220.0
const FADE_FRAC := 0.25
const MAX_LIGHTS := 48
const MAX_GLOWS := 8192
const FULL_LIGHTS := 128
const FULL_GLOWS := 32768

const LIGHT_RANGE := 2.2
const LIGHT_ATTENUATION := 2.0
const LIGHT_ENERGY := 0.15

const STATE_COLORS := {
	1: Color(0.22, 1.0, 0.25),   # green
	2: Color(1.0, 0.72, 0.12),   # yellow
	3: Color(1.0, 0.16, 0.12),   # red
	4: Color(0.26, 0.52, 1.0),   # blue
}

## How a light blinks (signal_glow.gdshader): always lit, or lit in the first or the second half of its period;
## or a machine's lamp, always lit and solid.
const STEADY := 1.0
const BLINK_FIRST := 2.0
const BLINK_SECOND := 3.0
const SOLID := 4.0
const STOP_YELLOW := Color(1.0, 0.89, 0.0)
const STOP_RED := Color(1.0, 0.08, 0.02)
const LAMPS := [
	[STOP_YELLOW, STEADY],
	[STOP_YELLOW, BLINK_FIRST],
	[STOP_YELLOW, BLINK_SECOND],
	[STOP_RED, BLINK_FIRST],
	[Color(0.1, 1.0, 0.1), STEADY],
	[STOP_RED, STEADY],
]
const FIRST_LAMP := 5  # their place in the native packer's colours, after the signals' STATE_COLORS (by state)
## A train stop's state (`st`) -> its two lamps, as places in LAMPS: free, a train on its way (in turn), one
## standing there (together), switched off by the circuit network. Without a rail (0) it shows none.
const STOP_GLOWS := {1: [0, 0], 2: [1, 2], 3: [1, 1], 4: [3, 3]}
const WALL_OPEN := 4  # a wall's light, as places in LAMPS
const WALL_SHUT := 5
const GATE_OPEN := [1, 2]  # a gate's `st`: opening, open
const GATE_SIDES: Array[Vector2i] = [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]  # the bits of a wall's `wg`
## A wall's light on Factorio's picture, by the side the gate is on, and the middle of the four, which is on the
## wall's top (tiles from the wall's middle, y down; wall_diode_green_light_top and the others).
const WALL_LIGHTS: Array[Vector2] = [Vector2(0.0, -0.9375), Vector2(0.375, -0.71875), Vector2(0.0, -0.53125), Vector2(-0.375, -0.71875)]
const WALL_TOP := -0.71875
## Where they are on the stop's model (facing north, its rail to the west), by the pack that draws it: under the sign,
## on the side an arriving train sees, as Factorio has them (TrainStopPrototype light1, light2). Other packs' models
## and Factorio's own picture: as on Placeholders', where Factorio's are.
const STOP_OFFSETS := {
	"builtin:placeholders": [Vector3(-2.28, 4.14, 1.33), Vector3(-1.88, 4.14, 1.33)],
	"builtin:fue5": [Vector3(-2.95, 3.65, 0.69), Vector3(-2.55, 3.65, 0.69)],
}

## A machine's status (`mst`, docs/PROTOCOL.md) -> its place in the list's status colours: idle, no_minable_resources,
## full_output, insufficient_input, disabled, no_power, working, low_power. Those not named here are idle, 255 has none.
const STATUS_COLOR := {0: 6, 2: 1, 3: 2, 4: 3, 5: 4, 6: 5, 7: 7, 13: 3}
const STATUS_CODES := 17  # colours kept a prototype: codes 0 to 15, and one for all from 16 on
const MACHINE_GLOW := 0.7  # as bright by day as by night, as Factorio draws it (draw_as_glow)
const LAMP_SWELL := 1.1  # how much larger than the model's own lamp its lit copy is, to hide it
## Where the lamp is on a pack's model (facing north): on the lamp the model has, on Wube's, which has none, on its
## front bar where Factorio's is seen from the south. Any other model: _lamp_by_picture.
const MACHINE_LAMPS := {
	"zip:Zenith.zip": {"electric-mining-drill": Vector3(-0.84, 0.6, -1.44)},
	"builtin:fue5": {"electric-mining-drill": Vector3(-0.6, 1.44, -1.2)},
	"builtin:wube3dp": {"electric-mining-drill": Vector3(-1.0, 0.45, -1.15)},
	"builtin:placeholders": {"big-mining-drill": Vector3(-0.77, 1.19, -1.78)},
	"addon:cozy-shaders": COZY_LAMPS,
	"zip:Cozy.zip": COZY_LAMPS,
}
const COZY_LAMPS := {"electric-mining-drill": Vector3(0.18, 1.7, 0.8)}  # the green light of its control panel
## Where a model's lit lamp stands when not where the model has the part, a box in the model's own frame (facing north):
## the big drill's part is on the inner side of its front beam, hidden by the bracket there; lit, it stands on top of it.
const LAMP_STANDS := {"builtin:placeholders": {"big-mining-drill": AABB(Vector3(-0.895, 1.3, -2.0), Vector3(0.25, 0.14, 0.14))}}

const RAIL_SIGNAL_OFFSETS := {
	1: Vector3(0.03, 0.34, -0.43),
	2: Vector3(0.03, 0.34, 0.0),
	3: Vector3(0.03, 0.34, 0.43),
}
const CHAIN_SIGNAL_OFFSET := Vector3(-0.19, 0.28, -0.02)

## `--signal-lights=off`: disable signal distance glows and lights.
static var disabled_by_arg := not Switches.on("--signal-lights")
## `--signal-omni-lights=on`: restore the 48-128 pooled real `OmniLight3D`s near the camera.
static var omni_lights_enabled := Switches.on("--signal-omni-lights", false)
## `--signal-skip-same=off`: every refresh walks every signal again, as before. On: a refresh whose inputs
## (signal states, signals added or gone, focus, darkness, camera, detail distance, hills, caps) are all as
## last time keeps the glows it has; one in SKIP_MAX_IN_A_ROW + 1 is still done in full, so anything not in
## that list (fog seen, the behind-cull) is at most that many refreshes late.
static var skip_same := Switches.on("--signal-skip-same")
## `--stop-lights=off`: train stops show no lights, as before.
static var stop_lights := Switches.on("--stop-lights")
## `--wall-lights=off`: walls beside a gate show none, as before.
static var wall_lights := Switches.on("--wall-lights")
## `--machine-state=old`: machines have no status lamps, as before.
static var machine_lamps := Switches.value("--machine-state") != "old"
## `--lamp-on-model=off`: every status lamp is a round glow where the lamp is, the model's own left as it is, as before.
static var lamp_on_model := Switches.on("--lamp-on-model")
const SKIP_MAX_IN_A_ROW := 4

var protos: ProtoDB
var world: Node3D
var far_chunks: Node
var fog: Node
var darkness := 0.0
var focus := Vector2.ZERO
var far_lights_enabled := not LampLights.legacy_lights and not disabled_by_arg

var max_lights := MAX_LIGHTS
var max_glows := MAX_GLOWS
var _lights: Array[OmniLight3D] = []
var _glows: MultiMeshInstance3D
var _lod_quality := ""
var _custom_lod_distance := 0.0
var _base_max_lights := MAX_LIGHTS
var _full_detail := false
var _detail_distance := DETAIL_DIST_MIN
var _timer := 0.25
var _lit := 0
## The kept refresh (skip_same): the inputs of the last full refresh, how many were kept since, a count of
## signals' chunks changed (entities_changed), and refreshes done in full or kept (tests and probes).
var _last_inputs: Array = []
var _skipped := 0
var _sig_serial := 0
## The status lamps' machines and the status last heard of each (-1: none since their chunk was read). A redraw is
## due when one of these changes, not for every `mst` of any machine (world.gd machine_serial).
var _lamp_heard := {}  # unit -> status
var _lamp_serial := 0
var refreshes := 0
var refreshes_kept := 0

class SigRec:
	var unit := 0
	var kind := 0
	var pos := Vector2.ZERO
	var p1 := Vector3.ZERO
	var p2 := Vector3.ZERO
	var p3 := Vector3.ZERO
	var h1 := 0.0
	var h2 := 0.0
	var h3 := 0.0
	var gate := Vector2i.ZERO  # the tile of the gate a wall's light is for


## The machines with a status lamp in a chunk: per machine its unit, where its colours start in _status_table, its
## lamp's place, and that place on the ground's height as of `hills` (_hills_of).
class MachineLamps:
	var units := PackedInt64Array()
	var rows := PackedInt32Array()
	var spots := PackedVector3Array()
	var lifted := PackedVector3Array()
	var hills := Vector2i(-1, -1)


## One model's lamp as it stands facing one way: the MultiMesh that lights it, and its machines by chunk (their spots
## are the machines' middles: the mesh has the lamp's place, and the shader the ground's height).
class LampShape:
	var node: MultiMeshInstance3D
	var chunks := {}  # chunk Vector2i -> MachineLamps
	var spots := PackedVector3Array()  # the machines drawn at the last refresh (tests and probes)


var _signals := {}  # chunk Vector2i -> Array of SigRec
var _machines := {}  # chunk Vector2i -> MachineLamps
var _status_rows := {}  # proto_id -> its first place in _status_table
var _status_table := PackedInt32Array()  # STATUS_CODES a prototype: a place in the palette, -1 for no lamp
var _lamp_offsets := {}  # [proto_id, direction, the building's own pack] -> machine_lamp from its middle
var _shapes := {}  # [proto_id, direction, the building's own pack] -> LampShape, or null: no lamp on the model
var _machine_colors: Array[Color] = []  # linear, after LAMPS in the palette
var _redo := {}  # chunks to look through again, a few a frame: another model or graphics list
var _layouts := Vector2i(-1, -1)
var _list := -1  # ModGraphics.generation the machines' colours are from
var _stop_chunks := {}  # chunks with a train stop or a wall's light: their places depend on the model
var _models := Vector3i(-1, -1, -1)
var _chunk_hills := {}  # chunk Vector2i -> Vector2i(GroundHeight.version(), version_in() of the chunk)
## Records read by _on_entities_changed (tests).
var records_read := 0
var _of_ids := PackedInt32Array()  # the prototypes _signal_kind may count, and more: what _of_interest asks for
var _of_version := -1  # the prototypes' version _of_ids is from, -1: to be made again
var _is_signal := {}  # proto_id -> 0 none, 1 rail-signal, 2 rail-chain-signal, 3 train-stop, 4 a machine with a status lamp, 5 a wall
var _state_colors_lin := {}  # state int -> linear Color
var _spots := PackedVector3Array()
var _tints := PackedColorArray()
var _real_weights := PackedFloat32Array()
var _mm_buf := PackedFloat32Array()
var _cand_pos := PackedVector3Array()
var _cand_state := PackedInt32Array()
var _state_colors_lin_arr := PackedColorArray()
var _state_colors_srgb_arr := PackedColorArray()
var _native: Variant = null


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"LightCullNative"):
		_native = ClassDB.instantiate(&"LightCullNative")
	return _native


func _ensure_linear_colors() -> void:
	if _state_colors_lin.is_empty():
		_state_colors_lin_arr.resize(FIRST_LAMP + LAMPS.size())
		_state_colors_srgb_arr.resize(FIRST_LAMP + LAMPS.size())
		for k in STATE_COLORS:
			var sc: Color = STATE_COLORS[k] as Color
			var lc: Color = sc.srgb_to_linear()
			_state_colors_lin[k] = lc
			_state_colors_srgb_arr[int(k)] = sc
			_state_colors_lin_arr[int(k)] = lc
		for i in LAMPS.size():
			var c: Color = LAMPS[i][0]
			var lin: Color = c.srgb_to_linear()
			_state_colors_lin_arr[FIRST_LAMP + i] = Color(lin.r, lin.g, lin.b, float(LAMPS[i][1]))
			_state_colors_srgb_arr[FIRST_LAMP + i] = Color(c.r, c.g, c.b, 0.0)  # (alpha 0: a glow only, never a real light)


func _ready() -> void:
	_ensure_linear_colors()
	var quad := QuadMesh.new()
	quad.size = GLOW_SIZE
	var mat := ShaderMaterial.new()
	mat.shader = GLOW_SHADER
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = quad
	mm.instance_count = 0
	_glows = MultiMeshInstance3D.new()
	_glows.name = "SignalGlows"
	_glows.multimesh = mm
	_glows.material_override = mat
	_glows.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_glows)
	if omni_lights_enabled:
		_add_lights(MAX_LIGHTS)
	if world != null and world.has_signal("entities_changed"):
		world.entities_changed.connect(_on_entities_changed)


func _add_lights(n: int) -> void:
	while _lights.size() < n:
		var light := OmniLight3D.new()
		light.light_energy = LIGHT_ENERGY
		light.light_specular = 1.0
		light.omni_range = LIGHT_RANGE
		light.omni_attenuation = LIGHT_ATTENUATION
		light.shadow_enabled = false
		light.visible = false
		add_child(light)
		_lights.append(light)


func apply_lod_quality(quality: String, custom_distance := 0.0) -> void:
	_lod_quality = quality
	_custom_lod_distance = maxf(custom_distance, 0.0)
	if LampLights.legacy_lights or disabled_by_arg:
		_base_max_lights = MAX_LIGHTS
	else:
		var tier: Array = LOD_TIERS.get(quality, LOD_TIERS["medium"])
		_base_max_lights = int(tier[1])
	if not _full_detail:
		max_lights = _base_max_lights
		if omni_lights_enabled:
			_add_lights(max_lights)
		_timer = REFRESH * 0.5


func set_far_lights_enabled(on: bool) -> void:
	far_lights_enabled = on and not LampLights.legacy_lights and not disabled_by_arg
	if not far_lights_enabled:
		_clear_outputs()
	_timer = REFRESH * 0.5


func set_full_detail(on: bool) -> void:
	_full_detail = on
	max_lights = FULL_LIGHTS if on else _base_max_lights
	max_glows = FULL_GLOWS if on else MAX_GLOWS
	if omni_lights_enabled:
		_add_lights(max_lights)
	_timer = REFRESH if on else REFRESH * 0.5


func reset() -> void:
	_signals.clear()
	_stop_chunks.clear()
	_chunk_hills.clear()
	_is_signal.clear()
	_of_version = -1
	_machines.clear()
	_lamp_heard.clear()
	_redo.clear()
	FrameBudget.effects(&"signals", 0)
	_drop_lamps()
	_redo.clear()  # (the chunks are gone too)
	_clear_status_colors()
	_cand_pos.resize(0)
	_cand_state.resize(0)
	_clear_outputs()
	_timer = REFRESH * 0.5


func _clear_outputs() -> void:
	_last_inputs.clear()  # (--signal-skip-same) what was drawn is gone: the next refresh draws again
	_lit = 0
	_spots = PackedVector3Array()
	_tints = PackedColorArray()
	_real_weights = PackedFloat32Array()
	if _glows != null and _glows.multimesh != null:
		_glows.multimesh.visible_instance_count = 0
		_glows.multimesh.custom_aabb = AABB()
	for shape: Variant in _shapes.values():
		if shape != null:
			(shape as LampShape).node.multimesh.visible_instance_count = 0
			(shape as LampShape).spots = PackedVector3Array()
	for l in _lights:
		l.visible = false


func lit_count() -> int:
	return _lit


## Kept as an empty stub for `lamp_lights.gd` (`far_glows()` caller).
func far_glows() -> Array:
	return []


func _compute_detail_distance() -> float:
	if _full_detail or LampLights.legacy_lights or _lod_quality == "":
		return DETAIL_DIST_MIN if _lod_quality == "" and not _full_detail and not LampLights.legacy_lights else INF
	var ref_d := 128.0 * clampf(_custom_lod_distance / 48.0, 0.25, 3.0) if _custom_lod_distance > 0.0 else 128.0
	if far_chunks != null and far_chunks.has_method("detail_distance"):
		var fd := float(far_chunks.call("detail_distance"))
		if fd > 0.0:
			ref_d = fd
	var scale := 0.95
	if _custom_lod_distance <= 0.0:
		var tier: Array = LOD_TIERS.get(_lod_quality, LOD_TIERS["medium"])
		scale = float(tier[0])
	return clampf(ref_d * scale, DETAIL_DIST_MIN, DETAIL_DIST_MAX)


## The records of `entities` that may be a signal, a stop, a wall or a machine with a lamp: found in C++, so a chunk full
## of belts costs no pass of its own here (all of them with an older library).
func _of_interest(entities: Dictionary) -> Array:
	if protos == null or not RecordScan.can_of():
		return entities.values()
	if _of_version != protos.version:
		_of_version = protos.version
		_of_ids.clear()
		for id: int in protos.entities:
			var proto: ProtoDB.EntityProto = protos.entities[id]
			if proto.type in LIT_TYPES or (machine_lamps and _status_lamp(proto.name).get("c") is Array):
				_of_ids.append(id)
	return RecordScan.of(entities, _of_ids) if not _of_ids.is_empty() else []


func _signal_kind(proto_id: int) -> int:
	var cached: Variant = _is_signal.get(proto_id)
	if cached != null:
		return int(cached)
	var kind := 0
	if protos != null:
		var proto: ProtoDB.EntityProto = protos.entity(proto_id)
		if proto != null:
			if proto.type == "rail-signal":
				kind = 1
			elif proto.type == "rail-chain-signal":
				kind = 2
			elif proto.type == "train-stop" and stop_lights:
				kind = 3
			elif proto.type == "wall":
				kind = 5 if wall_lights else 0
			elif machine_lamps and _status_lamp(proto.name).get("c") is Array:
				kind = 4
				_add_status_colors(proto_id, _status_lamp(proto.name)["c"])
	_is_signal[proto_id] = kind
	return kind


## What the graphics list says of a prototype's status lamp, {} for none (docs/PROTOCOL.md, `st` in `ents`).
static func _status_lamp(proto_name: String) -> Dictionary:
	var rec: Variant = ModGraphics.ents.get(proto_name)
	var lamp: Variant = (rec as Dictionary).get("st") if rec is Dictionary else null
	return lamp if lamp is Dictionary else {}


func _clear_status_colors() -> void:
	_status_rows.clear()
	_status_table.resize(0)
	_machine_colors.clear()


func _add_status_colors(proto_id: int, colors: Array) -> void:
	_status_rows[proto_id] = _status_table.size()
	for code in STATUS_CODES:
		var at := int(STATUS_COLOR.get(code, 0))
		var v: Variant = colors[at] if at < colors.size() else null
		var place := -1
		if v is Array and (v as Array).size() >= 3:
			var alpha := float(v[3]) if (v as Array).size() > 3 else 1.0
			var lin := Color(float(v[0]), float(v[1]), float(v[2])).srgb_to_linear() * alpha
			lin.a = SOLID
			if maxf(lin.r, maxf(lin.g, lin.b)) > 0.0:
				if not _machine_colors.has(lin):
					_machine_colors.append(lin)
				place = FIRST_LAMP + LAMPS.size() + _machine_colors.find(lin)
		_status_table.append(place)


## The machines' colours in the packer's palette, against its dimming by day.
func _set_machine_colors(glow_share: float) -> void:
	var first := FIRST_LAMP + LAMPS.size()
	_state_colors_lin_arr.resize(first + _machine_colors.size())
	_state_colors_srgb_arr.resize(first + _machine_colors.size())
	var gain := MACHINE_GLOW / glow_share
	for i in _machine_colors.size():
		var c := _machine_colors[i]
		_state_colors_lin_arr[first + i] = Color(c.r * gain, c.g * gain, c.b * gain, c.a)
		_state_colors_srgb_arr[first + i] = Color(c.r, c.g, c.b, 0.0)


## A machine's lamp in the world, on flat ground.
static func machine_lamp(proto: ProtoDB.EntityProto, dir: int, extra: Dictionary, at: Vector3) -> Vector3:
	var pack := str(ModelLibrary.drawing_pack(proto.name, proto.type, extra, dir).get("id", ""))
	var known: Dictionary = MACHINE_LAMPS.get(pack, {})
	if known.has(proto.name):
		return ModelLibrary.placed(proto.name, proto.type, dir, extra, at) * (known[proto.name] as Vector3)
	return _lamp_by_picture(_status_lamp(proto.name), posmod(dir, 16) / 4, proto.size(),
		pack == ModelLibrary.ModelPacks.FACTORIO_ID, at)


## The boxes of the lamps lit on their models at the last refresh, on flat ground (tests and probes).
func model_lamps() -> Array[AABB]:
	var out: Array[AABB] = []
	for shape: Variant in _shapes.values():
		if shape != null:
			for at in (shape as LampShape).spots:
				out.append(Transform3D(Basis.IDENTITY, at) * (shape as LampShape).node.multimesh.mesh.get_aabb())
	return out


## The shape the machine's lamp is lit on: null when its model has none (the round glow), false while its model is
## still being made (the chunk comes again once it is).
func _lamp_shape(key: Array, proto: ProtoDB.EntityProto, rec) -> Variant:
	if not lamp_on_model:
		return null
	if _shapes.has(key):
		return _shapes[key]
	var mesh: Mesh = world.ready_mesh(proto, rec, rec.dir)
	if mesh == null and not ModelLibrary.entity_ready(proto.name, proto.type, rec.extra, rec.dir):
		return false
	var lamp := ModelLibrary.lamp_of(mesh)
	if lamp.is_empty():
		_shapes[key] = null
		return null
	var shape := LampShape.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var pack := str(ModelLibrary.drawing_pack(proto.name, proto.type, rec.extra, rec.dir).get("id", ""))
	var stands: AABB = LAMP_STANDS.get(pack, {}).get(proto.name, AABB())
	mm.mesh = _placed_lamp(lamp, ModelLibrary.placed(proto.name, proto.type, rec.dir, rec.extra, Vector3.ZERO), stands)
	var mat := ShaderMaterial.new()
	mat.shader = LAMP_SHADER
	shape.node = MultiMeshInstance3D.new()
	shape.node.name = "ModelLamps"
	shape.node.multimesh = mm
	shape.node.material_override = mat
	shape.node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(shape.node)
	_shapes[key] = shape
	return shape


## A model's lamp (ModelLibrary.lamp_of) where `at` puts the model, a little larger about its middle (LAMP_SWELL), or
## filling the box `stands` (LAMP_STANDS). The model's kept lamp is never written: a packed array taken out of an Array
## is the Array's own, so each is copied first (without it, every build grew and turned the lamp again).
static func _placed_lamp(lamp: Array, at: Transform3D, stands := AABB()) -> ArrayMesh:
	var arrays := lamp.duplicate()
	var verts: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	var box := AABB(verts[0], Vector3.ZERO)
	for v in verts:
		box = box.expand(v)
	var middle := box.get_center()
	var to := middle
	var grow := Vector3.ONE * LAMP_SWELL
	if stands.has_volume():
		to = stands.get_center()
		grow = stands.size / box.size
	for i in verts.size():
		verts[i] = at * (to + (verts[i] - middle) * grow)
	var normals: PackedVector3Array = (arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array).duplicate()
	for i in normals.size():
		normals[i] = at.basis * normals[i]
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return out


## The lamps' places and shapes are let go (another model or graphics list): their chunks are looked through again.
func _drop_lamps() -> void:
	for c: Vector2i in _machines:
		_redo[c] = true
	for shape: Variant in _shapes.values():
		if shape == null:
			continue
		for c: Vector2i in (shape as LampShape).chunks:
			_redo[c] = true
		(shape as LampShape).node.queue_free()
	_shapes.clear()
	_machines.clear()
	_lamp_heard.clear()
	_lamp_offsets.clear()


## Where Factorio's picture has the lamp (x to the east, y down, facing `quarter`: north, east, south, west). On a card
## (sprite_standins.gd) that is its place. On a model of unknown shape the picture leaves open how high it is: as high
## as a lamp at the building's south edge would be, at most a quarter of its width (Factorio's two drills have theirs
## so), at least 0.2.
static func _lamp_by_picture(lamp: Dictionary, quarter: int, size: Vector2, on_card: bool, at: Vector3) -> Vector3:
	var pic := Vector2.ZERO
	var p: Variant = lamp.get("p")
	if p is Array and (p as Array).size() >= 8:
		pic = Vector2(float(p[quarter * 2]), float(p[quarter * 2 + 1])) / 64.0
	else:
		var layers: Variant = lamp.get(["n", "e", "s", "w"][quarter], lamp.get("n"))
		if layers is Array and not (layers as Array).is_empty():
			pic = Vector2(float(layers[0][6]), float(layers[0][7]))
	if on_card:
		var pitch := deg_to_rad(SpriteStandins.FACTORIO_PITCH)
		var lift := size.y * 0.5 * cos(pitch) + 0.2  # (the card stands off by its picture's lower edge)
		return SpriteStandins.transform(Vector2(at.x, at.z), at.y) * Vector3(pic.x, -pic.y * sin(pitch), lift)
	var high := maxf(minf(size.y * 0.5 - pic.y, size.x * 0.25), 0.2)
	return at + Vector3(pic.x, high, pic.y + high)


func _on_entities_changed(c: Vector2i) -> void:
	if world == null:
		return
	_sig_serial += 1
	var cv = world.chunks.get(c)
	if cv == null:
		_stop_chunks.erase(c)
		_signals.erase(c)
		_chunk_hills.erase(c)
		_forget_lamps(c)
		_machines.erase(c)
		for shape: Variant in _shapes.values():
			if shape != null:
				(shape as LampShape).chunks.erase(c)
		return
	_forget_lamps(c)
	var recs: Array = []
	var machines: MachineLamps = null
	var on_models := {}  # LampShape -> MachineLamps
	var stops := false
	for rec in _of_interest(cv.entities):
		records_read += 1
		var kind := _signal_kind(rec.proto_id)
		if kind == 0 or (kind == 5 and not rec.extra.has("wg")):  # (most walls have no gate beside them)
			continue
		var proto: ProtoDB.EntityProto = protos.entity(rec.proto_id) if protos != null else null
		if proto == null:
			continue
		if kind == 4:
			if rec.unit != 0:  # (a ghost has none)
				var key := [rec.proto_id, rec.dir, ModelLibrary.entity_pack(rec.extra)]
				var shape: Variant = _lamp_shape(key, proto, rec)
				if shape is bool:
					continue  # (its model isn't made yet)
				var into: MachineLamps = on_models.get(shape) if shape != null else machines
				if into == null:
					into = MachineLamps.new()
					if shape == null:
						machines = into
					else:
						on_models[shape] = into
				into.units.append(rec.unit)
				into.rows.append(int(_status_rows[rec.proto_id]))
				var at := Vector3(rec.pos.x, 0.0, rec.pos.y)
				if shape == null:
					if not _lamp_offsets.has(key):
						_lamp_offsets[key] = machine_lamp(proto, rec.dir, rec.extra, Vector3.ZERO)
					at += _lamp_offsets[key] as Vector3
				into.spots.append(at)
			continue
		if kind == 5:
			if rec.extra.has("r") or rec.extra.has("g"):
				recs.append_array(_wall_recs(rec, proto))
				stops = true
			continue
		var sr := SigRec.new()
		sr.unit = rec.unit
		sr.kind = kind
		sr.pos = rec.pos
		var base_xf := ModelLibrary.placed(proto.name, proto.type, rec.dir, rec.extra, Vector3(rec.pos.x, 0.0, rec.pos.y))
		if kind == 1:
			sr.p1 = base_xf * (RAIL_SIGNAL_OFFSETS[1] as Vector3)
			sr.p2 = base_xf * (RAIL_SIGNAL_OFFSETS[2] as Vector3)
			sr.p3 = base_xf * (RAIL_SIGNAL_OFFSETS[3] as Vector3)
		elif kind == 3:
			var lamps := stop_lamps(str(ModelLibrary.drawing_pack(proto.name, proto.type, rec.extra, rec.dir).get("id", "")))
			sr.p1 = base_xf * (lamps[0] as Vector3)
			sr.p2 = base_xf * (lamps[1] as Vector3)
			stops = true
		else:
			sr.p1 = base_xf * CHAIN_SIGNAL_OFFSET
		recs.append(sr)
	if machines == null:
		_machines.erase(c)
	else:
		_machines[c] = machines
		_hear_lamps(machines.units)
	for shape: Variant in _shapes.values():
		if shape == null:
			continue
		if on_models.has(shape):
			(shape as LampShape).chunks[c] = on_models[shape]
			_hear_lamps((on_models[shape] as MachineLamps).units)
		else:
			(shape as LampShape).chunks.erase(c)
	if stops:
		_stop_chunks[c] = true
	else:
		_stop_chunks.erase(c)
	if recs.is_empty():
		_signals.erase(c)
		_chunk_hills.erase(c)
	else:
		_signals[c] = recs
		_chunk_hills[c] = Vector2i(-1, -1)


## Has `units`' statuses followed (_on_machines_said).
func _hear_lamps(units: PackedInt64Array) -> void:
	if not world.has_signal(&"machines_said"):
		return
	if not world.is_connected(&"machines_said", _on_machines_said):
		world.connect(&"machines_said", _on_machines_said)
	for unit in units:
		_lamp_heard[unit] = -1


## The lamps' machines by chunk: the round glows', then each shape's on the models.
func _lamp_chunks() -> Array[Dictionary]:
	var out: Array[Dictionary] = [_machines]
	for shape: Variant in _shapes.values():
		if shape != null:
			out.append((shape as LampShape).chunks)
	return out


## Chunk `c` is read again or gone: its lamps' machines are followed anew.
func _forget_lamps(c: Vector2i) -> void:
	for chunks in _lamp_chunks():
		var m: MachineLamps = chunks.get(c)
		if m != null:
			for unit in m.units:
				_lamp_heard.erase(unit)


## `mst` ([unit, status | speed, ...]; empty: no more of any).
func _on_machines_said(list: Variant) -> void:
	if list.size() == 0:
		_lamp_heard.clear()
		for chunks in _lamp_chunks():
			for m: MachineLamps in chunks.values():
				for unit in m.units:
					_lamp_heard[unit] = -1
		_lamp_serial += 1
		return
	for i in range(0, list.size() - 1, 2):
		var unit := int(list[i])
		var heard: Variant = _lamp_heard.get(unit)
		if heard == null:
			continue
		var status := int(list[i + 1]) & 255
		if status != heard:
			_lamp_heard[unit] = status
			_lamp_serial += 1


## A light for each side of the wall with a gate.
func _wall_recs(rec, proto: ProtoDB.EntityProto) -> Array:
	var mesh: Mesh = world.ready_mesh(proto, rec)
	var card: Mesh = null
	if mesh == null and ModelLibrary.entity_ready(proto.name, proto.type, rec.extra, rec.dir):  # (no model, not one still loading)
		card = SpriteStandins.card(proto.name, rec.dir, proto.size(), proto.type)
	var top: float = mesh.get_aabb().end.y if mesh != null else Visuals.height_for(proto)
	var out := []
	for side in 4:
		if int(rec.extra["wg"]) & (1 << side) == 0:
			continue
		var sr := SigRec.new()
		sr.unit = rec.unit
		sr.kind = 5
		sr.pos = rec.pos
		sr.gate = Vector2i(sr.pos.floor()) + GATE_SIDES[side]
		var p := WALL_LIGHTS[side]
		if card != null:
			sr.p1 = SpriteStandins.transform(sr.pos) * Vector3(p.x, -p.y * sin(deg_to_rad(SpriteStandins.FACTORIO_PITCH)), card.get_aabb().position.z)
		else:
			sr.p1 = Vector3(sr.pos.x + p.x, top, sr.pos.y + p.y - WALL_TOP)
		out.append(sr)
	return out


## What a refresh draws from, to compare with the last full one's (skip_same); empty when it can't tell
## (a fogged remote view: what has been seen changes with no other sign).
func _inputs_now(cam: Camera3D) -> Array:
	if world == null or protos == null or (fog != null and fog.hiding()):
		return []
	var anim: Variant = world.get("animator")
	var serial: int = int(anim.state_serial) if anim != null and "state_serial" in anim else -1
	var bc: Variant = world.get("behind_cull")
	var bc_on: bool = bc != null and is_instance_valid(bc) and bc.is_active()
	# (A world without the signal: every `mst` counts.)
	var lamps := not _machines.is_empty()
	for shape: Variant in _shapes.values():
		lamps = lamps or (shape != null and not (shape as LampShape).chunks.is_empty())
	var machines: int = -1
	if lamps:
		machines = _lamp_serial if world.has_signal(&"machines_said") else int(world.machine_serial)
	return [serial, _sig_serial, machines, world.chunks.size(), _signals.size(), focus, darkness, _detail_distance,
		GroundHeight.version(), GroundHeight.lift_range(), max_glows, max_lights, _full_detail,
		ViewPriority.tight_cull, bc_on, omni_lights_enabled, LampLights.legacy_lights,
		cam.global_transform if cam != null else Transform3D(),
		cam.get_frustum() if cam != null and cam.is_inside_tree() else []]


static func stop_lamps(pack: String) -> Array:
	return STOP_OFFSETS.get(pack, STOP_OFFSETS["builtin:placeholders"])


## Another pack may draw the stops and machines now: their lamps are elsewhere. With another graphics list, other
## machines may have one.
func _look_at_models() -> void:
	var models := Vector3i(ModelLibrary.generation, ModelLibrary.layout_generation, ModelLibrary.ModelPacks.version)
	if models != _models:
		_models = models
		for c: Vector2i in _stop_chunks:
			_redo[c] = true
	var layouts := Vector2i(models.y, models.z)  # (a model that comes in changes no machine's pack)
	if layouts != _layouts:
		_layouts = layouts
		_drop_lamps()
	if machine_lamps and _list != ModGraphics.generation and world != null:
		_list = ModGraphics.generation
		_drop_lamps()
		_is_signal.clear()
		_of_version = -1
		_clear_status_colors()
		_sig_serial += 1
		for c: Vector2i in world.chunks:
			_redo[c] = true
	_redo_some()


## Once a frame: the chunks waiting in _redo, one at least with each turn.
func _redo_some() -> void:
	var allow := FrameBudget.effects(&"signals", _redo.size())
	if allow <= 0:
		return
	var t0 := Time.get_ticks_usec()
	for c: Vector2i in _redo.keys():
		_redo.erase(c)
		_on_entities_changed(c)
		if Time.get_ticks_usec() - t0 >= allow:
			break
	FrameBudget.effects_spent(&"signals", Time.get_ticks_usec() - t0, _redo.size())


## [GroundHeight.version(), its version in this chunk] now, `seen` itself while the hills are as they were. Read again
## only where the heights changed (the chunk and a few tiles round it, as a light may stand off it;
## --ground-version=field: every chunk on every field, as before).
static func _hills_of(c: Vector2i, seen: Vector2i) -> Vector2i:
	var hills := GroundHeight.version()
	if seen.x == hills:
		return seen
	return Vector2i(hills, GroundHeight.version_in(Rect2(c.x * 32.0 - 4.0, c.y * 32.0 - 4.0, 40.0, 40.0)))


## Machines' lamps (`chunks`: chunk -> MachineLamps) handed to the packer, which adds them to the next
## cull_and_pack_signals; how many. `on_ground`: their spots are lifted by the hills here (a lamp on its model is
## lifted by its shader).
func _add_machines(nat: Variant, hidden: Callable, chunks: Dictionary, on_ground: bool) -> int:
	if chunks.is_empty() or nat == null or not nat.has_method("add_machine_lamps"):
		return 0
	var states: Dictionary = world.machine_state
	var count := 0
	for c: Vector2i in chunks.keys():
		if not world.chunks.has(c):
			chunks.erase(c)
			continue
		if hidden.call(c):
			continue
		var m: MachineLamps = chunks[c]
		if on_ground:
			var hills := _hills_of(c, m.hills)
			if hills.y != m.hills.y or m.lifted.is_empty():
				var lifted := PackedVector3Array()
				for at in m.spots:
					lifted.append(at + Vector3(0.0, GroundHeight.at(at.x, at.z), 0.0))
				m.lifted = lifted
			m.hills = hills
		count = int(nat.add_machine_lamps(m.units, m.lifted if on_ground else m.spots, m.rows, _status_table,
			STATUS_CODES, states))
	return count


## The lamps on the models, each shape in its own MultiMesh, before the rest (each pack takes what was added since
## the last): [how many, their places, their colours].
func _pack_shapes(nat: Variant, hidden: Callable, params: PackedFloat64Array, frustum: PackedFloat32Array) -> Array:
	var spots := PackedVector3Array()
	var tints := PackedColorArray()
	var hr := GroundHeight.lift_range()
	for shape_var: Variant in _shapes.values():
		if shape_var == null:
			continue
		var shape: LampShape = shape_var
		var mm := shape.node.multimesh
		var wanted := mini(_add_machines(nat, hidden, shape.chunks, false), max_glows)
		var lit := 0
		if wanted > 0:
			if mm.instance_count < wanted:
				mm.instance_count = maxi(wanted, mm.instance_count * 2)
			params[12] = float(mm.instance_count)
			lit = int(nat.cull_and_pack_signals(PackedVector3Array(), PackedInt32Array(), _state_colors_lin_arr,
				_state_colors_srgb_arr, params, frustum))
		if lit > 0:
			mm.buffer = nat.get_bulb_buf()
			var box: AABB = nat.get_bulb_aabb()
			box.position.y += minf(hr.x, 0.0)
			box.size.y += maxf(hr.y, 0.0) - minf(hr.x, 0.0) + 2.0
			mm.custom_aabb = box.grow(2.0)
			tints.append_array(nat.get_tints())
		shape.spots = nat.get_spots() if lit > 0 else PackedVector3Array()
		spots.append_array(shape.spots)
		mm.visible_instance_count = lit
	return [spots.size(), spots, tints]


## One more light to draw: how many there are then. (Rail signals, the many, are put down in place below.)
func _put(count: int, pos: Vector3, colour: int) -> int:
	if count >= _cand_pos.size():
		var cap := maxi(64, _cand_pos.size() * 2)
		_cand_pos.resize(cap)
		_cand_state.resize(cap)
	_cand_pos[count] = pos
	_cand_state[count] = colour
	return count + 1


static func _lens_offset(kind: int, state: int) -> Vector3:
	if kind == 1:
		return RAIL_SIGNAL_OFFSETS.get(state, RAIL_SIGNAL_OFFSETS[3]) as Vector3
	return CHAIN_SIGNAL_OFFSET


func _process(delta: float) -> void:
	_timer += delta
	if _timer < REFRESH:
		_redo_some()  # (else in _look_at_models)
		return
	_timer = 0.0
	if disabled_by_arg or not far_lights_enabled:
		if _lit > 0:
			_clear_outputs()
		return
	_ensure_linear_colors()
	_look_at_models()
	var cand_count := 0
	var cap := _cand_pos.size()
	var night := clampf(darkness / ON_DARKNESS, 0.0, 1.0)
	var glow_share := lerpf(DAY_GLOW, 1.0, night) * GLOW_INTENSITY
	var light_share := lerpf(DAY_LIGHT, 1.0, night)
	_detail_distance = _compute_detail_distance()
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
	if skip_same:
		var inputs := _inputs_now(cam)
		if _skipped < SKIP_MAX_IN_A_ROW and not inputs.is_empty() and inputs == _last_inputs:
			_skipped += 1
			refreshes_kept += 1
			return
		_last_inputs = inputs
		_skipped = 0
	refreshes += 1
	var use_frustum := not LampLights.legacy_lights and not _full_detail and cam != null
	var fctx := LampLights.frustum_context(cam) if use_frustum else {}
	var fpacked: PackedFloat32Array = fctx.get("packed", PackedFloat32Array()) if not fctx.is_empty() else PackedFloat32Array()
	var hr := GroundHeight.lift_range()
	var margin := LIGHT_RANGE + absf(hr.y - hr.x) + 4.0
	var nat: Variant = _ensure_native()
	var machine_count := 0
	var near2 := 36.0 if ViewPriority.tight_cull else LIGHT_RANGE * LIGHT_RANGE * 4.0
	var params := PackedFloat64Array([
		focus.x, focus.y, _detail_distance, near2, margin,
		glow_share, light_share, night, LIGHT_ENERGY, FADE_FRAC,
		float(max_glows), float(max_lights), 0.0,
		1.0 if _full_detail else 0.0,
		1.0 if LampLights.legacy_lights else 0.0,
		1.0 if ViewPriority.tight_cull else 0.0,
		0.0,  # (real lights: none for the lamps on models)
		0.0,
	])
	var on_models := [0, PackedVector3Array(), PackedColorArray()]
	if world != null and protos != null:
		var fogging: bool = fog != null and fog.hiding()
		var bc: Variant = world.get("behind_cull")
		var check_behind: bool = ViewPriority.tight_cull and not _full_detail and bc != null and is_instance_valid(bc) and bc.is_active()
		var work_map: Dictionary = world.working
		var hidden := func(c: Vector2i) -> bool:
			return (check_behind and bc.hidden(c)) or (fogging and not fog.seen(Vector2(c) * 32.0 + Vector2(16.0, 16.0)))
		for c in _signals.keys():
			if not world.chunks.has(c):
				_signals.erase(c)
				_chunk_hills.erase(c)
				continue
			if hidden.call(c):
				continue
			var chunk_recs: Array = _signals[c]
			var seen_hills: Vector2i = _chunk_hills.get(c, Vector2i(-1, -1))
			var hills := _hills_of(c, seen_hills)
			_chunk_hills[c] = hills
			if hills.y != seen_hills.y:
				for sr_var in chunk_recs:
					var srh: SigRec = sr_var
					srh.h1 = GroundHeight.at(srh.p1.x, srh.p1.z)
					if srh.kind == 3:
						srh.h2 = GroundHeight.at(srh.p2.x, srh.p2.z)
					elif srh.kind == 1:
						srh.h2 = GroundHeight.at(srh.p2.x, srh.p2.z)
						srh.h3 = GroundHeight.at(srh.p3.x, srh.p3.z)
			for sr_var in chunk_recs:
				var sr: SigRec = sr_var
				var rec = world.entities.get(sr.unit)
				if rec == null:
					continue
				if sr.kind == 5:
					var gate = world.wall_at(sr.gate)
					if gate != null and work_map.has(gate.unit):  # (not heard of: anim.gd guesses whether it opens)
						cand_count = _put(cand_count, Vector3(sr.p1.x, sr.p1.y + sr.h1, sr.p1.z),
							FIRST_LAMP + (WALL_OPEN if int(work_map[gate.unit]) in GATE_OPEN else WALL_SHUT))
						cap = _cand_pos.size()
					continue
				var sig_state: int = int(work_map[sr.unit]) if work_map.has(sr.unit) else int(rec.extra.get("sg", 0))
				if sig_state < 1 or sig_state > 4:
					continue
				if sr.kind == 3:
					var two: Array = STOP_GLOWS[sig_state]
					cand_count = _put(cand_count, Vector3(sr.p1.x, sr.p1.y + sr.h1, sr.p1.z), FIRST_LAMP + int(two[0]))
					cand_count = _put(cand_count, Vector3(sr.p2.x, sr.p2.y + sr.h2, sr.p2.z), FIRST_LAMP + int(two[1]))
					cap = _cand_pos.size()
					continue
				var wpos: Vector3
				if sr.kind == 1:
					if sig_state == 1:
						wpos = Vector3(sr.p1.x, sr.p1.y + sr.h1, sr.p1.z)
					elif sig_state == 2:
						wpos = Vector3(sr.p2.x, sr.p2.y + sr.h2, sr.p2.z)
					else:
						wpos = Vector3(sr.p3.x, sr.p3.y + sr.h3, sr.p3.z)
				else:
					wpos = Vector3(sr.p1.x, sr.p1.y + sr.h1, sr.p1.z)
				var idx := cand_count
				if idx >= cap:
					cap = maxi(64, cap * 2)
					_cand_pos.resize(cap)
					_cand_state.resize(cap)
				_cand_pos[idx] = wpos
				_cand_state[idx] = sig_state
				cand_count += 1
		_set_machine_colors(glow_share)
		on_models = _pack_shapes(nat, hidden, params, fpacked)
		machine_count = _add_machines(nat, hidden, _machines, true)
	var mm := _glows.multimesh
	var wanted := mini(cand_count + machine_count, max_glows)
	if wanted > 0 and mm.instance_count < wanted:
		mm.instance_count = maxi(wanted, mm.instance_count * 2)
	params[12] = float(mm.instance_count)
	params[16] = 1.0 if omni_lights_enabled else 0.0
	params[17] = float(cand_count)
	_lit = int(nat.cull_and_pack_signals(_cand_pos, _cand_state, _state_colors_lin_arr, _state_colors_srgb_arr, params, fpacked))
	_mm_buf = nat.get_bulb_buf()
	_spots = nat.get_spots()
	_tints = nat.get_tints()
	_real_weights = nat.get_real_weights()
	if _lit > 0:
		mm.buffer = _mm_buf
		mm.custom_aabb = nat.get_bulb_aabb()
	else:
		mm.custom_aabb = AABB()
	mm.visible_instance_count = _lit
	_lit += int(on_models[0])
	_spots.append_array(on_models[1])
	_tints.append_array(on_models[2])
	if not omni_lights_enabled:
		for l in _lights:
			if l.visible:
				l.visible = false
		return
	if _lights.size() < max_lights:
		_add_lights(max_lights)
	var lv: PackedByteArray = nat.get_light_visible()
	var lp_arr: PackedVector3Array = nat.get_light_pos()
	var lc_arr: PackedColorArray = nat.get_light_col()
	var le_arr: PackedFloat32Array = nat.get_light_energy()
	var slot_n := mini(_lights.size(), lv.size())
	for i in slot_n:
		var light := _lights[i]
		if lv[i] == 0:
			light.visible = false
			continue
		light.visible = true
		light.position = lp_arr[i]
		light.light_color = lc_arr[i]
		light.light_energy = le_arr[i]
	for i in range(slot_n, _lights.size()):
		_lights[i].visible = false
