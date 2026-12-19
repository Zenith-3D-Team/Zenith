extends Node3D
## High-performance persistent ground tread tracks and GPU-simulated ballistic dirt/mud clods &
## churning dust plumes for cars and tanks. Uses two single-draw-call MultiMeshInstance3D ring
## buffers (zero per-stamp or per-particle nodes) driven by WeaponFxNative and hides both
## completely when idle or disabled via `--vehicle-tracks=off`.

const Switches := preload("res://scripts/switches.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const WeatherState := preload("res://scripts/world/weather_state.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TRACK_SHADER := preload("res://shaders/vehicle_tracks.gdshader")
const DIRT_SHADER := preload("res://shaders/vehicle_dirt.gdshader")

static var enabled: bool = Switches.on("--vehicle-tracks")

const MAX_TRACKS := 768
const MAX_DIRT := 800
const CLOCK_WRAP := 10000.0
const TELEPORT_DIST := 6.0
const STALE_TIMEOUT := 5.0

const TRACK_STRIDE := 0.42
const TANK_TRACK_X := 0.66
const TANK_TRACK_W := 0.44
const TANK_TRACK_L := 0.72
const TANK_TRACK_LIFE := 14.0
const CAR_TRACK_X := 0.74
const CAR_TRACK_W := 0.24
const CAR_TRACK_L := 0.60
const CAR_TRACK_LIFE := 10.0

const TANK_DIRT_STRIDE := 0.26
const CAR_DIRT_STRIDE := 0.38
const MAX_STAMPS_PER_STEP := 6
const MAX_DIRT_STEPS_PER_FRAME := 4

## Render priority for ground tracks: above terrain/flat decoratives (-128..-33), below contact
## shadows (-1), dust/smoke sprites (0), and ghosts (1..2).
const TRACK_RENDER_PRIORITY := -28


class TrackState:
	var last_pos := Vector2.ZERO
	var last_yaw := 0.0
	var left_dist := 0.0
	var right_dist := 0.0
	var dirt_dist := 0.0
	var last_seen := 0.0
	var initialized := false


var _tracks_mmi: MultiMeshInstance3D = null
var _tracks_mm: MultiMesh = null
var _tracks_mat: ShaderMaterial = null
var _track_cursor := 0
var _track_used := 0
var _track_active_until := 0.0

var _dirt_mmi: MultiMeshInstance3D = null
var _dirt_mm: MultiMesh = null
var _dirt_mat: ShaderMaterial = null
var _dirt_cursor := 0
var _dirt_used := 0
var _dirt_active_until := 0.0

var _vehicles := {}  # unit: int -> TrackState
var _elapsed := 0.0
var _clock := 0.0
var _nat: Object = null


func _ensure_native() -> Object:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"WeaponFxNative"):
		_nat = ClassDB.instantiate(&"WeaponFxNative")
	return _nat


func _ready() -> void:
	_ensure_native()
	if enabled:
		_ensure_meshes()


func _ensure_meshes() -> void:
	if _tracks_mmi != null:
		return
	var track_quad := QuadMesh.new()
	track_quad.size = Vector2.ONE
	_tracks_mm = MultiMesh.new()
	_tracks_mm.transform_format = MultiMesh.TRANSFORM_3D
	_tracks_mm.use_colors = true
	_tracks_mm.use_custom_data = true
	_tracks_mm.mesh = track_quad
	_tracks_mm.instance_count = MAX_TRACKS
	_tracks_mm.visible_instance_count = 0

	_tracks_mat = ShaderMaterial.new()
	_tracks_mat.shader = TRACK_SHADER
	_tracks_mat.render_priority = TRACK_RENDER_PRIORITY
	_tracks_mat.set_shader_parameter("now", _clock)

	_tracks_mmi = MultiMeshInstance3D.new()
	_tracks_mmi.name = "VehicleTracks"
	_tracks_mmi.multimesh = _tracks_mm
	_tracks_mmi.material_override = _tracks_mat
	_tracks_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_tracks_mmi.extra_cull_margin = 96.0
	_tracks_mmi.visible = false
	add_child(_tracks_mmi)

	var dirt_quad := QuadMesh.new()
	dirt_quad.size = Vector2.ONE
	_dirt_mm = MultiMesh.new()
	_dirt_mm.transform_format = MultiMesh.TRANSFORM_3D
	_dirt_mm.use_colors = true
	_dirt_mm.use_custom_data = true
	_dirt_mm.mesh = dirt_quad
	_dirt_mm.instance_count = MAX_DIRT
	_dirt_mm.visible_instance_count = 0

	_dirt_mat = ShaderMaterial.new()
	_dirt_mat.shader = DIRT_SHADER
	_dirt_mat.render_priority = 0
	_dirt_mat.set_shader_parameter("now", _clock)

	_dirt_mmi = MultiMeshInstance3D.new()
	_dirt_mmi.name = "VehicleDirt"
	_dirt_mmi.multimesh = _dirt_mm
	_dirt_mmi.material_override = _dirt_mat
	_dirt_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_dirt_mmi.extra_cull_margin = 64.0
	_dirt_mmi.visible = false
	add_child(_dirt_mmi)


## Fast pre-check so callers can skip ground lookups for completely parked vehicles.
func needs_step(unit: int, pos: Vector2, yaw: float) -> bool:
	if not enabled:
		return false
	var nat := _ensure_native()
	if nat != null:
		return bool(nat.call("tracks_needs_step", unit, pos.x, pos.y, yaw))
	return false


func step_vehicle(unit: int, pos: Vector2, yaw: float, speed: float, is_tank: bool,
		ground_kind: String, ground_color: Color, delta: float) -> void:
	if not enabled or delta <= 0.0:
		return
	var nat := _ensure_native()
	if nat == null:
		return
	var st: TrackState = _vehicles.get(unit)
	if st == null:
		st = TrackState.new()
		_vehicles[unit] = st
	st.last_seen = _elapsed
	st.last_pos = pos
	st.last_yaw = yaw
	st.initialized = true

	var gy := GroundHeight.at(pos.x, pos.y) if GroundHeight.is_on() else 0.0
	var wet := float(WeatherState.state.get("ground_wetness", 0.0)) if WeatherState.active else 0.0
	var t_rid := _tracks_mm.get_rid() if _tracks_mm != null else RID()
	var d_rid := _dirt_mm.get_rid() if _dirt_mm != null else RID()
	var res: PackedFloat32Array = nat.call("tracks_step_vehicle", unit, pos.x, pos.y, yaw,
		speed, is_tank, ground_kind, ground_color, delta, gy, wet, t_rid, d_rid)
	if res.size() < 11:
		return
	_track_used = int(res[0])
	_track_cursor = int(res[1])
	_dirt_used = int(res[2])
	_dirt_cursor = int(res[3])
	_track_active_until = float(res[4])
	_dirt_active_until = float(res[5])
	st.left_dist = float(res[6])
	st.right_dist = float(res[7])
	st.dirt_dist = float(res[8])

	var tracks_emitted := float(res[9]) > 0.0
	var dirt_emitted := float(res[10]) > 0.0
	if tracks_emitted or dirt_emitted:
		var had_meshes := _tracks_mm != null
		_ensure_meshes()
		if not had_meshes:
			if tracks_emitted:
				var tbuf: PackedFloat32Array = nat.call("tracks_get_track_buffer")
				RenderingServer.multimesh_set_buffer(_tracks_mm.get_rid(), tbuf)
			if dirt_emitted:
				var dbuf: PackedFloat32Array = nat.call("tracks_get_dirt_buffer")
				RenderingServer.multimesh_set_buffer(_dirt_mm.get_rid(), dbuf)
		if tracks_emitted:
			_tracks_mm.visible_instance_count = _track_used
			if not _tracks_mmi.visible:
				_tracks_mmi.visible = true
		if dirt_emitted:
			_dirt_mm.visible_instance_count = _dirt_used
			if not _dirt_mmi.visible:
				_dirt_mmi.visible = true


func tick(delta: float, focus: Vector2) -> void:
	var nat := _ensure_native()
	if nat == null:
		return
	var t_rid := _tracks_mm.get_rid() if _tracks_mm != null else RID()
	var d_rid := _dirt_mm.get_rid() if _dirt_mm != null else RID()
	var res: PackedInt32Array = nat.call("tracks_tick", delta, enabled, t_rid, d_rid)
	_elapsed = float(nat.call("tracks_get_elapsed"))
	_clock = float(nat.call("tracks_get_clock"))
	var pruned: PackedInt64Array = nat.call("tracks_get_pruned_units")
	for u in pruned:
		_vehicles.erase(int(u))

	if res.size() < 6:
		return
	var tracks_live := res[0] != 0
	var dirt_live := res[1] != 0
	_track_used = res[2]
	_track_cursor = res[3]
	_dirt_used = res[4]
	_dirt_cursor = res[5]

	if _tracks_mmi == null:
		return

	if not tracks_live:
		if _tracks_mmi.visible:
			_tracks_mmi.visible = false
			_tracks_mm.visible_instance_count = 0
	else:
		_tracks_mat.set_shader_parameter("now", _clock)
		var fy := GroundHeight.at(focus.x, focus.y)
		_tracks_mmi.custom_aabb = AABB(Vector3(focus.x - 96.0, fy - 32.0, focus.y - 96.0), Vector3(192.0, 64.0, 192.0))

	if not dirt_live:
		if _dirt_mmi.visible:
			_dirt_mmi.visible = false
			_dirt_mm.visible_instance_count = 0
	else:
		_dirt_mat.set_shader_parameter("now", _clock)
		var fy2 := GroundHeight.at(focus.x, focus.y)
		_dirt_mmi.custom_aabb = AABB(Vector3(focus.x - 72.0, fy2 - 24.0, focus.y - 72.0), Vector3(144.0, 56.0, 144.0))


func clear() -> void:
	if _nat != null:
		_nat.call("tracks_clear")
	_vehicles.clear()
	_track_cursor = 0
	_track_used = 0
	_track_active_until = 0.0
	_dirt_cursor = 0
	_dirt_used = 0
	_dirt_active_until = 0.0
	if _tracks_mmi != null:
		_tracks_mmi.visible = false
		_tracks_mm.visible_instance_count = 0
	if _dirt_mmi != null:
		_dirt_mmi.visible = false
		_dirt_mm.visible_instance_count = 0
