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
const Wire := preload("res://scripts/util/wire.gd")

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
}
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
## entity key -> [rec, MACHINES entry, level 0-1, seed, prototype name, the hills' height under its
## light, GroundHeight.version() it was read at, GroundHeight.version_at() it was read at]
var _shown := {}
var _chunk_machines := {}  # chunk Vector2i -> Array of [unit, rec, MACHINES entry, seed, proto_name]
var _proto_machine := {}  # proto_id -> [MACHINES entry, proto_name] or []
var _timer := 0.0
var _clock := 0.0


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
		_sheets[name] = [mmi, float(spec[2]) / float(spec[1]), int(spec[3]), float(spec[5])]
	_add_lights(MAX_LIGHTS)
	if world != null and world.has_signal("entities_changed"):
		world.entities_changed.connect(_on_entities_changed)


func _add_lights(n: int) -> void:
	while _lights.size() < n:
		var light := OmniLight3D.new()
		light.omni_range = 4.0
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
	_shown.clear()
	_far_glows.clear()
	_chunk_machines.clear()
	_proto_machine.clear()


func count() -> int:
	return _shown.size()


func _process(delta: float) -> void:
	if world == null:
		return
	if protos == null:
		protos = world.protos
	_clock += delta
	_timer += delta
	if _timer >= REFRESH:
		_timer = 0.0
		_refresh()
	if _shown.is_empty():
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
	var buffers := {}
	var lit: Array = []
	var hills := GroundHeight.version()
	var bc: Variant = world.get("behind_cull")
	var check_behind: bool = ViewPriority.tight_cull and not _full_detail and bc != null and is_instance_valid(bc) and bc.is_active()
	for key in _shown.keys():
		var s: Array = _shown[key]
		var on: bool = int(world.working.get(s[0].unit, 0)) == 1 and world.entities.has(key)
		var level: float = move_toward(float(s[2]), 1.0 if on else 0.0, delta / (FADE_IN if on else FADE_OUT))
		s[2] = level
		if level <= 0.0 and not on:
			_shown.erase(key)
			continue
		var entry: Array = s[1]
		var rec = s[0]
		if check_behind and bc.hidden(rec.chunk):
			continue
		var turn := Basis(Vector3.UP, Wire.direction_yaw(rec.dir))
		var offset: Vector3 = entry[1]
		if FACING_SPOTS.has(s[4]):
			offset = FACING_SPOTS[s[4]][(int(rec.dir) >> 2) % 4]
		var at := Vector3(rec.pos.x, 0.0, rec.pos.y) + turn * offset
		var seed: float = s[3]
		var flicker := 1.0 - float(entry[5]) * (0.5 + 0.5 * sin(_clock * 13.0 + seed * 40.0) * sin(_clock * 7.3 + seed * 17.0))
		var sheet := str(entry[0])
		if sheet != "" and _sheets.has(sheet):
			var info: Array = _sheets[sheet]
			if not buffers.has(sheet):
				buffers[sheet] = PackedFloat32Array()
			var w: float = entry[2]
			var h: float = w * float(info[1])
			var frame := fmod(_clock * float(info[3]) + seed * 97.0, float(info[2]))
			# The fire's foot sits in the mouth: the card's centre half its height up.
			var c := at + Vector3(0.0, h * 0.3, 0.0)
			var a := level * flicker
			# Packed arrays are values: append to it, then put it back.
			var buf: PackedFloat32Array = buffers[sheet]
			buf.append_array([w, 0.0, 0.0, c.x, 0.0, h, 0.0, c.y, 0.0, 0.0, 1.0, c.z,
				1.0, 1.0, 1.0, a, frame, 0.0, 0.0, 0.0])
			buffers[sheet] = buf
		var energy: float = float(entry[4]) * level
		if sheet == "":
			energy *= 0.6 + 0.4 * sin((_clock / LAB_LOOP + seed) * TAU)
		else:
			energy *= flicker
		if int(s[6]) != hills:
			# Read again only where the heights changed (--ground-version=field: on every field, as before).
			var rv := GroundHeight.version_at(at.x, at.z)
			if rv != int(s[7]):
				s[5] = GroundHeight.at(at.x, at.z)
				s[7] = rv
			s[6] = hills
		var lp := at + Vector3(0.0, float(s[5]), 0.0)
		lit.append([Vector2(at.x, at.z).distance_squared_to(focus), lp, entry[3], energy, true])
	for sheet in _sheets:
		var mmi := _sheets[sheet][0] as MultiMeshInstance3D
		var mm := mmi.multimesh
		var buf: PackedFloat32Array = buffers.get(sheet, PackedFloat32Array())
		var n := buf.size() / 20
		if mm.instance_count < n:
			mm.instance_count = maxi(n * 2, 16)
		if n > 0:
			buf.resize(mm.instance_count * 20)
			mm.buffer = buf
		mm.visible_instance_count = n
		mmi.visible = n > 0
	var cam := get_viewport().get_camera_3d() if is_inside_tree() and get_viewport() != null else null
	if not legacy_lights and not _full_detail and cam != null:
		var fctx := LampLights.frustum_context(cam)
		var keep_r2 := 36.0 if ViewPriority.tight_cull else 256.0
		if not fctx.is_empty():
			for item in lit:
				var e: Array = item
				e[4] = float(e[0]) <= keep_r2 or LampLights.in_frustum(fctx, e[1] as Vector3, 6.0)
	var sort_glows := func(x: Array, y: Array) -> bool:
		var vx := bool(x[4])
		var vy := bool(y[4])
		if vx != vy:
			return vx
		return float(x[0]) < float(y[0])
	lit.sort_custom(sort_glows)
	var eff_r := _effective_radius()
	var cut_d := eff_r
	if not legacy_lights and not _full_detail and lit.size() > max_lights and max_lights > 0:
		if bool((lit[max_lights - 1] as Array)[4]) and bool((lit[max_lights] as Array)[4]):
			cut_d = minf(eff_r, maxf(sqrt(float((lit[max_lights - 1] as Array)[0])), 16.0))
	_far_glows.clear()
	var real_used := 0
	for i in lit.size():
		var item: Array = lit[i]
		var pos := item[1] as Vector3
		var col := item[2] as Color
		var energy := float(item[3])
		var rw := 0.0
		if i < max_lights and i < _lights.size() and (not ViewPriority.tight_cull or _full_detail or legacy_lights or bool(item[4])):
			if _full_detail or legacy_lights:
				rw = 1.0
			else:
				var d := sqrt(float(item[0]))
				rw = LampLights.smooth_fade(cut_d * (1.0 - FADE_FRAC), cut_d, d)
			var light := _lights[i]
			if rw > 0.01:
				light.visible = true
				light.position = pos + Vector3(0.0, 0.3, 0.25)
				light.light_color = col
				light.light_energy = energy * rw
				real_used = i + 1
			else:
				light.visible = false
				rw = 0.0
		var fw := 1.0 - rw
		if fw > 0.02 and not legacy_lights and not _full_detail:
			_far_glows.append([Vector2(pos.x, pos.z), col, energy * fw, FAR_SPLAT_RANGE])
	for i in range(real_used, _lights.size()):
		_lights[i].visible = false


## Which working machines of these kinds are near the focus.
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
				for rec in cv.entities.values():
					var pid := int(rec.proto_id)
					var spec: Array = _proto_machine.get(pid, [])
					if spec.is_empty() and not _proto_machine.has(pid) and protos != null:
						var proto: ProtoDB.EntityProto = protos.entity(pid)
						if proto != null and MACHINES.has(proto.name):
							spec = [MACHINES[proto.name], proto.name]
						_proto_machine[pid] = spec
					if not spec.is_empty():
						found.append([rec.unit, rec, spec[0], fposmod(rec.pos.x * 0.37 + rec.pos.y * 0.71, 1.0), spec[1]])
				_chunk_machines[c] = found
				list = found
			for item_var in list as Array:
				var item: Array = item_var
				var unit := int(item[0])
				if int(world.working.get(unit, 0)) != 1 or _shown.has(unit):
					continue
				var rec = item[1]
				if not world.entities.has(unit) or rec.pos.distance_squared_to(focus) > r2:
					continue
				_shown[unit] = [rec, item[2], 0.0, float(item[3]), item[4], 0.0, -1, -1]
	if _chunk_machines.size() > world.chunks.size() + 64:
		for c_old in _chunk_machines.keys():
			if not world.chunks.has(c_old):
				_chunk_machines.erase(c_old)
	var drop_r2 := (radius + 8.0) * (radius + 8.0)
	for key in _shown.keys():
		if (_shown[key][0].pos as Vector2).distance_squared_to(focus) > drop_r2:
			_shown.erase(key)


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
