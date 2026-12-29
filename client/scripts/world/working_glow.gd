extends Node3D
## Fire and glow on working machines near the camera, as Factorio's working_visualisations:
## the furnaces' and boilers' fire animations (their own sprite sheets from the player's install,
## played at the prototype's speed) in the fire mouth, with a flickering light, and labs pulsing
## blue while they research. Shown while the mod reports the machine working (`st`, world.working),
## fading in and out.
##
## The cards are additive and face the camera (fx_sprite_add); the model in front hides them
## where it should, so a fire shows through the mouth's opening only. One MultiMesh per sheet.
## On an add-on's hills (ground_height.gd) the cards are lifted in their shader, as the models are;
## the lights are placed here, so each is lifted by the height under it, read once per machine and
## again only when the hills change.

const ProtoDB := preload("res://scripts/world/protos.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const LampLights := preload("res://scripts/world/lamp_lights.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const ADD_SHADER := preload("res://shaders/fx_sprite_add.gdshader")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Wire := preload("res://scripts/util/wire.gd")
const GlowLayers := preload("res://scripts/world/glow_layers.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const DiscoStorm := preload("res://scripts/world/disco_storm.gd")

const RADIUS := 40.0
## Full detail (full_detail.gd, a screenshot): fires and lab glows this far, with this many lights.
const FULL_RADIUS := 400.0
const FULL_LIGHTS := 48
const REFRESH := 0.25
const MAX_LIGHTS := 16
## Scaled from far_chunks.detail_distance() by Settings > Graphics > Level of detail ([min_radius, max_lights, scale]).
const LOD_TIERS := {"low": [28.0, 16, 0.5], "medium": [88.0, 32, 0.75], "high": [128.0, 48, 1.0], "ultra": [160.0, 64, 1.25]}
const FAR_RADIUS_MAX := 180.0
const FAR_SPLAT_RANGE := 4.5
const FADE_FRAC := 0.25
static var legacy_lights := Switches.has("--far-lights=old")
## --mm-bounds=engine: the MultiMesh's own box left unset, as before; Godot then works its bounds out over
## every instance of its capacity at each buffer upload (perf-render R6). The node's box culls either way.
static var mm_own_bounds := not Switches.has("--mm-bounds=engine")
const FADE_IN := 0.4
const FADE_OUT := 1.2

## Prototype -> [sheet, where in the model (north-facing, tiles), card width, light colour,
## light energy, flicker]. Directional ones (boilers) turn with the entity.
const MACHINES := {
	"stone-furnace": ["stone-fire", Vector3(0.0, 0.3, 0.74), 0.36, Color(1.0, 0.55, 0.2), 1.2, 0.35],
	"steel-furnace": ["steel-fire", Vector3(0.0, 0.42, 0.72), 0.5, Color(1.0, 0.55, 0.2), 1.3, 0.35],
	"boiler": ["boiler-fire", Vector3(0.12, 0.3, 1.0), 0.3, Color(1.0, 0.5, 0.18), 1.0, 0.35],
	"lab": ["", Vector3(0.0, 1.6, 0.0), 0.0, Color(0.35, 0.65, 1.0), 2.5, 0.0],
	"biolab": ["", Vector3(0.0, 1.8, 0.0), 0.0, Color(0.7, 0.4, 1.0), 2.5, 0.0],
	"centrifuge": CENTRIFUGE,
}
## Factorio's light round a working centrifuge (its working_visualisations: green, intensity 0.2, size 9.9), steady
## (flicker below 0). Energy so that the ground 2 tiles from its middle is as much brighter at midnight as in
## Factorio's picture (5 thousandths of white, linear). Not with --glow-layers=old.
const CENTRIFUGE := ["", Vector3(0.0, 1.0, 0.0), 0.0, CENTRIFUGE_GREEN, 0.6, -1.0]
const CENTRIFUGE_GREEN := Color(0.0, 1.0, 0.0)
## Tiles a light reaches: the others', and the centrifuge's (half its size).
const LIGHT_RANGE := 4.0
const CENTRIFUGE_RANGE := 4.95
## Where the fire sits in models drawn one per direction (model_library.gd FACING_MODELS), by
## direction (north, east, south, west), each in its own model's frame: the boiler's grate, as
## tools/models/power.py BOILER_FITS places it in each direction's model.
const FACING_SPOTS := {"boiler": [Vector3(-0.13, 1.11, 0.62), Vector3(-0.04, 1.49, 0.64),
	Vector3(0.23, 0.98, 0.5), Vector3(0.25, 1.4, 0.66)]}
## Sheet -> [file under base/graphics/entity, frame width, height, frames, line length, frames
## a second] (entities.lua: stone and steel furnace fire 48 frames at 1 a tick, the boiler's 64
## at 0.5).
const SHEETS := {
	"stone-fire": ["stone-furnace/stone-furnace-fire.png", 41, 100, 48, 8, 60.0],
	"steel-fire": ["steel-furnace/steel-furnace-fire.png", 57, 81, 48, 8, 60.0],
	"boiler-fire": ["boiler/boiler-N-fire.png", 26, 26, 64, 8, 30.0],
}
## Labs: Factorio's lab animation loops 33 frames at 1/3 a tick (1.65 s); the light pulses with it.
const LAB_LOOP := 33.0 / 20.0

## The world mirror: entities, working states and the focus.
var world: Node3D
var protos: ProtoDB
var far_chunks: Node

var _sheets := {}  # sheet -> [MultiMeshInstance3D, aspect, frames, fps]
var _lights: Array[OmniLight3D] = []
var radius := RADIUS
var max_lights := MAX_LIGHTS
var _lod_quality := ""
var _custom_lod_distance := 0.0
var _base_radius := RADIUS
var _base_max_lights := MAX_LIGHTS
var _full_detail := false
var _far_glows: Array = []  # [[Vector2 xz, Color, energy, range], ...] for lamp_lights' 2D lightmap
var _wg_units := PackedInt32Array()
var _wg_unit_set := {}  # unit -> true
var _wg_chunks: Array[Vector2i] = []
var _wg_pos := PackedVector2Array()
var _wg_dirs := PackedInt32Array()
var _wg_offsets := PackedVector3Array()
var _wg_sheet_idx := PackedInt32Array()
var _wg_card_w := PackedFloat32Array()
var _wg_col := PackedColorArray()
var _wg_energy := PackedFloat32Array()
var _wg_flicker := PackedFloat32Array()
var _wg_seeds := PackedFloat32Array()
var _wg_levels := PackedFloat32Array()
var _wg_gh := PackedFloat32Array()
var _wg_gh_ver := PackedInt32Array()
var _wg_gh_subver := PackedInt32Array()
var _wg_on := PackedByteArray()
var _wg_hidden := PackedByteArray()
var _sheet_mmis: Array[MultiMeshInstance3D] = []
var _sheet_index := {}  # sheet name -> int index
var _sheet_aspect := PackedFloat32Array()
var _sheet_frames := PackedInt32Array()
var _sheet_fps := PackedFloat32Array()
var _native: Variant = null
## Factorio's glow pictures on models without a glow, and over uranium ore.
var layers: GlowLayers
## The mod Disco Science's labs (disco_storm.gd): their storm, and the colours their lights take.
var disco: DiscoStorm
var _disco_revision := 0
## Factorio's darkness (main.gd).
var darkness := 0.0:
	set(v):
		darkness = v
		if layers != null:
			layers.darkness = v
var _chunk_machines := {}  # chunk Vector2i -> Array of [unit, rec, sheet_idx, offset, card_w, col, energy, flicker, seed]
var _proto_machine := {}  # proto_id -> [MACHINES entry, proto_name] or []
var records_read := 0  # records _refresh looked at while listing chunks (tests)
var _ids := PackedInt32Array()  # the prototypes that may glow, here or in the layers
var _ids_key := []  # what _ids is from
var _timer := 0.0
var _clock := 0.0


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"LightCullNative"):
		_native = ClassDB.instantiate(&"LightCullNative")
	return _native


func _on_entities_changed(c: Vector2i) -> void:
	_chunk_machines.erase(c)


func _ready() -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	for name in SHEETS:
		var spec: Array = SHEETS[name]
		var texture := _load(str(spec[0]))
		if texture == null:
			continue
		var material := ShaderMaterial.new()
		material.shader = ADD_SHADER
		material.set_shader_parameter("atlas", texture)
		material.set_shader_parameter("grid", Vector2(float(spec[4]), ceilf(float(spec[3]) / float(spec[4]))))
		material.set_shader_parameter("billboard", true)
		material.render_priority = 1
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = quad
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = material
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.custom_aabb = AABB(Vector3(-1e5, -10, -1e5), Vector3(2e5, 20, 2e5))
		if mm_own_bounds:
			mm.custom_aabb = mmi.custom_aabb
		add_child(mmi)
		var sidx := _sheet_mmis.size()
		_sheet_index[name] = sidx
		_sheet_mmis.append(mmi)
		var asp := float(spec[2]) / float(spec[1])
		var frms := int(spec[3])
		var fps := float(spec[5])
		_sheet_aspect.append(asp)
		_sheet_frames.append(frms)
		_sheet_fps.append(fps)
		_sheets[name] = [mmi, asp, frms, fps]
	_add_lights(MAX_LIGHTS)
	layers = GlowLayers.new()
	layers.name = "GlowLayers"
	layers.world = world
	layers.darkness = darkness
	add_child(layers)
	disco = DiscoStorm.new()
	add_child(disco)
	if world != null and world.has_signal("entities_changed"):
		world.entities_changed.connect(_on_entities_changed)


func _add_lights(n: int) -> void:
	while _lights.size() < n:
		var light := OmniLight3D.new()
		light.omni_range = LIGHT_RANGE
		light.visible = false
		light.shadow_enabled = false
		add_child(light)
		_lights.append(light)


func apply_lod_quality(quality: String, custom_distance := 0.0) -> void:
	var prev := _lod_quality
	var prev_custom := _custom_lod_distance
	_lod_quality = quality
	_custom_lod_distance = maxf(custom_distance, 0.0)
	if legacy_lights:
		_base_radius = RADIUS
		_base_max_lights = MAX_LIGHTS
	else:
		var spec: Array = LOD_TIERS.get(quality, LOD_TIERS["medium"])
		_base_radius = float(spec[0])
		_base_max_lights = int(spec[1])
	if not _full_detail:
		radius = _effective_radius()
		max_lights = _base_max_lights
		_add_lights(max_lights)
		if prev != quality or not is_equal_approx(prev_custom, _custom_lod_distance):
			_timer = REFRESH


func _effective_radius() -> float:
	if _full_detail:
		return FULL_RADIUS
	if legacy_lights or _lod_quality == "":
		return _base_radius
	var scale := 0.75
	var min_r := _base_radius
	var lod_r := _base_radius
	if _custom_lod_distance > 0.0:
		var low_spec: Array = LOD_TIERS["low"]
		min_r = float(low_spec[0])
		lod_r = 128.0 * clampf(_custom_lod_distance / 48.0, 0.25, 3.0) * scale
	else:
		var spec: Array = LOD_TIERS.get(_lod_quality, LOD_TIERS["medium"])
		scale = float(spec[2])
	if far_chunks != null and far_chunks.has_method("detail_distance"):
		var fd := float(far_chunks.call("detail_distance"))
		if fd > 0.0:
			lod_r = fd * scale
	var cap := FAR_RADIUS_MAX
	if world != null and world.get("focus_radius") != null:
		cap = minf(cap, float(world.get("focus_radius")))
	return clampf(lod_r, min_r, maxf(cap, min_r))


func far_glows() -> Array:
	return _far_glows


## Fires and glows out to FULL_RADIUS with FULL_LIGHTS lights (a screenshot), or back to LOD cap.
func set_full_detail(on: bool) -> void:
	_full_detail = on
	radius = FULL_RADIUS if on else _effective_radius()
	max_lights = FULL_LIGHTS if on else _base_max_lights
	_add_lights(max_lights)
	_timer = REFRESH


## Forgets the machines shown (main.gd: a new session or another surface), so the old surface's
## fires don't fade out over the new one.
func reset() -> void:
	_wg_units.resize(0)
	_wg_unit_set.clear()
	_wg_chunks.clear()
	_wg_pos.resize(0)
	_wg_dirs.resize(0)
	_wg_offsets.resize(0)
	_wg_sheet_idx.resize(0)
	_wg_card_w.resize(0)
	_wg_col.resize(0)
	_wg_energy.resize(0)
	_wg_flicker.resize(0)
	_wg_seeds.resize(0)
	_wg_levels.resize(0)
	_wg_gh.resize(0)
	_wg_gh_ver.resize(0)
	_wg_gh_subver.resize(0)
	_far_glows.clear()
	_chunk_machines.clear()
	_proto_machine.clear()
	if layers != null:
		layers.reset()


func count() -> int:
	return _wg_units.size()


func _process(delta: float) -> void:
	if world == null:
		return
	if protos == null:
		protos = world.protos
	if not MomentHold.on:  # (a pause: the light stays as it is; what comes into view meanwhile still fades in)
		_clock += delta
	_timer += delta
	if disco.revision != _disco_revision:  # the mod came or went, or lights other labs: list them anew
		_disco_revision = disco.revision
		reset()
		_timer = REFRESH
	if _timer >= REFRESH:
		_timer = 0.0
		_refresh()
	var n := _wg_units.size()
	disco.step(delta, world.focus(), world.working, world.entities, _wg_units, _wg_pos, _wg_card_w, _wg_col)
	if n == 0:
		for sheet in _sheets:
			var mm_empty: MultiMesh = (_sheets[sheet][0] as MultiMeshInstance3D).multimesh
			if mm_empty.visible_instance_count != 0:
				mm_empty.visible_instance_count = 0
		for l: OmniLight3D in _lights:
			if l.visible:
				l.visible = false
		_far_glows.clear()
		return
	var focus: Vector2 = world.focus()
	var hills := GroundHeight.version()
	var bc: Variant = world.get("behind_cull")
	var check_behind: bool = ViewPriority.tight_cull and not _full_detail and bc != null and is_instance_valid(bc) and bc.is_active()
	var work_map: Dictionary = world.working
	var ents: Dictionary = world.entities
	if _wg_on.size() != n:
		_wg_on.resize(n)
		_wg_hidden.resize(n)
	for i in n:
		var u := _wg_units[i]
		_wg_on[i] = 1 if (int(work_map.get(u, 0)) == 1 and ents.has(u)) else 0
		var hid: bool = check_behind and bool(bc.hidden(_wg_chunks[i]))
		_wg_hidden[i] = 1 if hid else 0
		if not hid and _wg_gh_ver[i] != hills:
			var yaw := Wire.direction_yaw(_wg_dirs[i])
			var off := _wg_offsets[i]
			var cy := cos(yaw)
			var sy := sin(yaw)
			var wx := _wg_pos[i].x + cy * off.x + sy * off.z
			var wz := _wg_pos[i].y - sy * off.x + cy * off.z
			var rv := GroundHeight.version_at(wx, wz)
			if rv != _wg_gh_subver[i]:
				_wg_gh[i] = GroundHeight.at(wx, wz)
				_wg_gh_subver[i] = rv
			_wg_gh_ver[i] = hills
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
	var use_frustum := not legacy_lights and not _full_detail and cam != null
	var fctx := LampLights.frustum_context(cam) if use_frustum else {}
	var fpacked: PackedFloat32Array = fctx.get("packed", PackedFloat32Array()) if not fctx.is_empty() else PackedFloat32Array()
	var keep_r2 := 36.0 if ViewPriority.tight_cull else 256.0
	var eff_r := _effective_radius()
	var mm_caps := PackedInt32Array()
	mm_caps.resize(_sheet_mmis.size())
	for s in _sheet_mmis.size():
		mm_caps[s] = _sheet_mmis[s].multimesh.instance_count
	var nat: Variant = _ensure_native()
	var params := PackedFloat64Array([
		delta, _clock, focus.x, focus.y, eff_r, keep_r2,
		FADE_IN, FADE_OUT, LAB_LOOP, FADE_FRAC, FAR_SPLAT_RANGE,
		float(max_lights),
		1.0 if _full_detail else 0.0,
		1.0 if legacy_lights else 0.0,
		1.0 if ViewPriority.tight_cull else 0.0,
		1.0 if (use_frustum and not fpacked.is_empty()) else 0.0,
	])
	nat.step_working_glow(_wg_on, _wg_hidden, _wg_dirs, _wg_pos, _wg_offsets, _wg_sheet_idx,
		_wg_card_w, _wg_col, _wg_energy, _wg_flicker, _wg_seeds, _wg_levels, _wg_gh,
		_sheet_aspect, _sheet_frames, _sheet_fps, mm_caps, params, fpacked)
	var alive_idx: PackedInt32Array = nat.get_wg_alive_indices()
	var alive_lvl: PackedFloat32Array = nat.get_wg_alive_levels()
	var alive_n := alive_idx.size()
	if alive_n != n:
		for i in n:
			_wg_unit_set.erase(_wg_units[i])
		var new_chunks: Array[Vector2i] = []
		new_chunks.resize(alive_n)
		for k in alive_n:
			var src := alive_idx[k]
			_wg_units[k] = _wg_units[src]
			_wg_unit_set[_wg_units[k]] = true
			new_chunks[k] = _wg_chunks[src]
			_wg_pos[k] = _wg_pos[src]
			_wg_dirs[k] = _wg_dirs[src]
			_wg_offsets[k] = _wg_offsets[src]
			_wg_sheet_idx[k] = _wg_sheet_idx[src]
			_wg_card_w[k] = _wg_card_w[src]
			_wg_col[k] = _wg_col[src]
			_wg_energy[k] = _wg_energy[src]
			_wg_flicker[k] = _wg_flicker[src]
			_wg_seeds[k] = _wg_seeds[src]
			_wg_gh[k] = _wg_gh[src]
			_wg_gh_ver[k] = _wg_gh_ver[src]
			_wg_gh_subver[k] = _wg_gh_subver[src]
		_wg_chunks = new_chunks
		_wg_units.resize(alive_n)
		_wg_pos.resize(alive_n)
		_wg_dirs.resize(alive_n)
		_wg_offsets.resize(alive_n)
		_wg_sheet_idx.resize(alive_n)
		_wg_card_w.resize(alive_n)
		_wg_col.resize(alive_n)
		_wg_energy.resize(alive_n)
		_wg_flicker.resize(alive_n)
		_wg_seeds.resize(alive_n)
		_wg_levels.resize(alive_n)
		_wg_gh.resize(alive_n)
		_wg_gh_ver.resize(alive_n)
		_wg_gh_subver.resize(alive_n)
	for k in alive_n:
		_wg_levels[k] = alive_lvl[k]
	for s in _sheet_mmis.size():
		var mmi := _sheet_mmis[s]
		var mm := mmi.multimesh
		var cnt: int = int(nat.get_wg_sheet_count(s))
		var cap_want: int = int(nat.get_wg_sheet_cap(s))
		if mm.instance_count < cap_want:
			mm.instance_count = cap_want
		if cnt > 0:
			mm.buffer = nat.get_wg_sheet_buf(s)
		mm.visible_instance_count = cnt
		mmi.visible = cnt > 0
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
		light.light_color = disco.color_at(Vector2(lp_arr[i].x, lp_arr[i].z)) if lc_arr[i] == DiscoStorm.MARK else lc_arr[i]
		light.light_energy = le_arr[i]
		light.omni_range = CENTRIFUGE_RANGE if lc_arr[i] == CENTRIFUGE_GREEN else LIGHT_RANGE
	for i in range(slot_n, _lights.size()):
		_lights[i].visible = false
	_far_glows.clear()
	var fp_arr: PackedVector2Array = nat.get_wg_far_pos()
	var fc_arr: PackedColorArray = nat.get_wg_far_col()
	var fe_arr: PackedFloat32Array = nat.get_wg_far_energy()
	# (the far light map's Disco Science labs share one colour: no work per lab per frame)
	var disco_far := disco.color_at(focus) if disco.active else DiscoStorm.MARK
	for i in fp_arr.size():
		var far_col: Color = disco_far if fc_arr[i] == DiscoStorm.MARK else fc_arr[i]
		_far_glows.append([fp_arr[i], far_col, fe_arr[i], FAR_SPLAT_RANGE])


## Which working machines of these kinds are near the focus.
## The records of `entities` that may glow, found in C++: a chunk's belts and the rest are not looked at.
func _of_interest(entities: Dictionary) -> Array:
	if protos == null or not RecordScan.can_of():
		return entities.values()
	var key := [protos.get_instance_id(), protos.version, GlowLayers.enabled, disco.revision]
	if key != _ids_key:
		_ids_key = key
		_ids.clear()
		for id: int in protos.entities:
			var proto_name: String = protos.entities[id].name
			if MACHINES.has(proto_name) or disco.labs.has(proto_name) or (GlowLayers.enabled and (GlowLayers.MACHINES.has(proto_name) or GlowLayers.ORES.has(proto_name))):
				_ids.append(id)
	return RecordScan.of(entities, _ids) if not _ids.is_empty() else []


func _refresh() -> void:
	radius = _effective_radius()
	var focus: Vector2 = world.focus()
	var r2 := radius * radius
	var lo: Vector2i = world.chunk_of(focus - Vector2(radius, radius))
	var hi: Vector2i = world.chunk_of(focus + Vector2(radius, radius))
	var bc: Variant = world.get("behind_cull")
	var check_behind: bool = ViewPriority.tight_cull and not _full_detail and bc != null and is_instance_valid(bc) and bc.is_active()
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			var c := Vector2i(cx, cy)
			if check_behind and bc.hidden(c):
				continue
			var cv = world.chunks.get(c)
			if cv == null:
				_chunk_machines.erase(c)
				continue
			var list: Variant = _chunk_machines.get(c)
			if list == null:
				var found: Array = []
				var layered: Array = []
				for rec in _of_interest(cv.entities):
					records_read += 1
					var pid := int(rec.proto_id)
					if GlowLayers.enabled and layers.kind(pid, protos) != null:
						layered.append(rec)
					var spec: Array = _proto_machine.get(pid, [])
					if spec.is_empty() and not _proto_machine.has(pid) and protos != null:
						var proto: ProtoDB.EntityProto = protos.entity(pid)
						if proto != null and disco.labs.has(proto.name):
							spec = [DiscoStorm.entry(disco.labs[proto.name]), proto.name]
						elif proto != null and MACHINES.has(proto.name) and (GlowLayers.enabled or proto.name != "centrifuge"):
							spec = [MACHINES[proto.name], proto.name]
						_proto_machine[pid] = spec
					if not spec.is_empty():
						var entry: Array = spec[0]
						var pname: String = str(spec[1])
						var offset: Vector3 = entry[1]
						if FACING_SPOTS.has(pname):
							offset = FACING_SPOTS[pname][(int(rec.dir) >> 2) % 4]
						var sname := str(entry[0])
						var sidx: int = int(_sheet_index.get(sname, -1)) if sname != "" else -1
						found.append([rec.unit, rec, sidx, offset, float(entry[2]), entry[3] as Color,
							float(entry[4]), float(entry[5]), fposmod(rec.pos.x * 0.37 + rec.pos.y * 0.71, 1.0)])
				_chunk_machines[c] = found
				layers.set_chunk(c, layered, cv.entities)
				list = found
			for item_var in list as Array:
				var item: Array = item_var
				var unit := int(item[0])
				if int(world.working.get(unit, 0)) != 1 or _wg_unit_set.has(unit):
					continue
				var rec = item[1]
				if not world.entities.has(unit) or rec.pos.distance_squared_to(focus) > r2:
					continue
				_wg_unit_set[unit] = true
				_wg_units.append(unit)
				_wg_chunks.append(rec.chunk)
				_wg_pos.append(rec.pos)
				_wg_dirs.append(rec.dir)
				_wg_offsets.append(item[3] as Vector3)
				_wg_sheet_idx.append(int(item[2]))
				_wg_card_w.append(float(item[4]))
				_wg_col.append(item[5] as Color)
				_wg_energy.append(float(item[6]))
				_wg_flicker.append(float(item[7]))
				_wg_seeds.append(float(item[8]))
				_wg_levels.append(0.0)
				_wg_gh.append(0.0)
				_wg_gh_ver.append(-1)
				_wg_gh_subver.append(-1)
	if _chunk_machines.size() > world.chunks.size() + 64:
		for c_old in _chunk_machines.keys():
			if not world.chunks.has(c_old):
				_chunk_machines.erase(c_old)
	layers.world = world
	layers.refresh(focus, radius)
	var drop_r2 := (radius + 8.0) * (radius + 8.0)
	var keep := 0
	var cur_n := _wg_units.size()
	for i in cur_n:
		if _wg_pos[i].distance_squared_to(focus) <= drop_r2:
			if keep != i:
				_wg_units[keep] = _wg_units[i]
				_wg_chunks[keep] = _wg_chunks[i]
				_wg_pos[keep] = _wg_pos[i]
				_wg_dirs[keep] = _wg_dirs[i]
				_wg_offsets[keep] = _wg_offsets[i]
				_wg_sheet_idx[keep] = _wg_sheet_idx[i]
				_wg_card_w[keep] = _wg_card_w[i]
				_wg_col[keep] = _wg_col[i]
				_wg_energy[keep] = _wg_energy[i]
				_wg_flicker[keep] = _wg_flicker[i]
				_wg_seeds[keep] = _wg_seeds[i]
				_wg_levels[keep] = _wg_levels[i]
				_wg_gh[keep] = _wg_gh[i]
				_wg_gh_ver[keep] = _wg_gh_ver[i]
				_wg_gh_subver[keep] = _wg_gh_subver[i]
			keep += 1
		else:
			_wg_unit_set.erase(_wg_units[i])
	if keep != cur_n:
		_wg_units.resize(keep)
		_wg_chunks.resize(keep)
		_wg_pos.resize(keep)
		_wg_dirs.resize(keep)
		_wg_offsets.resize(keep)
		_wg_sheet_idx.resize(keep)
		_wg_card_w.resize(keep)
		_wg_col.resize(keep)
		_wg_energy.resize(keep)
		_wg_flicker.resize(keep)
		_wg_seeds.resize(keep)
		_wg_levels.resize(keep)
		_wg_gh.resize(keep)
		_wg_gh_ver.resize(keep)
		_wg_gh_subver.resize(keep)


static func _load(file: String) -> Texture2D:
	var dir := SoundBank.data_dir()
	if dir == "":
		return null
	var path := dir.path_join("base/graphics/entity").path_join(file)
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)
