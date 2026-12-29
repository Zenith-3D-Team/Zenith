extends Node3D
## High-drama 3D rocket launch pad and launch VFX:
## - Subterranean 26-tile cylindrical launch shaft with structural gantry rings, umbilical rails,
##   elevator cradle, hinged hold-down clamp arms, blast deflector pit floor, firelight & cooling embers
## - Multi-shell volumetric supersonic rocket exhaust plume with pulsating Mach shock diamonds,
##   throat glare, and ground-impingement plasma ring
## - Pooled 3D-lit fire-illuminated cumulus smoke puffs and ballistic velocity-stretched sparks
## - Pulsing crimson rim warning beacons

const GroundHeight := preload("res://scripts/world/ground_height.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const PlainLit := preload("res://scripts/world/plain_lit.gd")

const Switches := preload("res://scripts/switches.gd")

## Factorio's rocket stands in the fire of its silo with no smoke round it, and smoke wraps its tail once it has climbed
## a little. --launch-cloud=old: the white cloud over the pad and the trail behind it as before.
static var launch_cloud := Switches.value("--launch-cloud") == "old"
static var _shared_native: Variant = null

const ShaftShader := preload("res://shaders/silo_shaft.gdshader")
const PlumeShader := preload("res://shaders/rocket_plume.gdshader")
const RingShader := preload("res://shaders/rocket_ring.gdshader")
const SmokeShader := preload("res://shaders/rocket_smoke.gdshader")
const SparkShader := preload("res://shaders/rocket_sparks.gdshader")

const SHAFT_DEPTH := 26.0
const SMOKE_CAPACITY := 480
const SPARK_CAPACITY := 320
const BEACON_CAPACITY := 176  # 16 active silos * 11 beacons

static var _shaft_mesh: ArrayMesh
static var _elevator_mesh: ArrayMesh
static var _elevator_mat: ShaderMaterial
static var _clamp_arm_mesh: ArrayMesh
static var _clamp_mat: ShaderMaterial
static var _plume_core_mesh: ArrayMesh
static var _plume_mantle_mesh: ArrayMesh
static var _side_core_mesh: ArrayMesh
static var _side_mantle_mesh: ArrayMesh
static var _throat_mesh: SphereMesh
static var _ring_mesh: ArrayMesh
static var _quad_mesh: QuadMesh
static var _beacon_mesh: SphereMesh
static var _beacon_mat: StandardMaterial3D


## Resolved once per model pack, shared by every shaft using its geometry.
class ShaftRig:
	var depth: float
	var mesh: ArrayMesh
	var motion: PackedFloat64Array
	var count: int
	var angle: float
	var radius: float
	var height: float
	var elevator_scale: float

	func _init(values: Dictionary, sink: float, rise_depth: float) -> void:
		depth = sink + rise_depth
		motion = PackedFloat64Array([sink, values.get("clamp_open_pitch", -1.48),
			values.get("clamp_closed_pitch", 0.42), values.get("clamp_open_scale", 1.0),
			values.get("clamp_closed_scale", 1.0)])
		count = int(values.get("clamp_count", 3))
		angle = float(values.get("clamp_angle", 0.35))
		radius = float(values.get("clamp_radius", 0.94))
		height = float(values.get("clamp_height", -0.28))
		# Keep the upper guide ring below the deck in shallower shafts.
		elevator_scale = clampf(sink / Visuals.ROCKET_SINK, 0.001, 1.0)

	func arm_position(index: int, shaft_radius: float) -> Vector3:
		var a := float(index) * TAU / count + angle
		return Vector3(cos(a) * shaft_radius * radius, height, sin(a) * shaft_radius * radius)


## One silo's subterranean shaft, elevator cradle, clamp arms, pit light, and rim blast ring.
class SiloShaft:
	var rig: ShaftRig
	var unit := 0
	var center := Vector2.ZERO
	var radius := 2.6
	var root := Node3D.new()
	var shaft := MeshInstance3D.new()
	var shaft_mat := ShaderMaterial.new()
	var elevator := MeshInstance3D.new()
	var clamps_root := Node3D.new()
	var clamp_arms: Array[MeshInstance3D] = []
	var ring := MeshInstance3D.new()
	var ring_mat := ShaderMaterial.new()
	var pit_light := OmniLight3D.new()
	var fire_glow := 0.0
	var ember_glow := 0.0
	var alarm_glow := 0.0
	var shock := 0.0
	var lift := 0.0
	var clamps := 0.0
	var work_glow := 0.0


## Attached to a launching rocket: volumetric Mach-diamond core + turbulent combustion mantle.
class PlumeRig:
	var root := Node3D.new()
	var core := MeshInstance3D.new()
	var core_mat := ShaderMaterial.new()
	var mantle := MeshInstance3D.new()
	var mantle_mat := ShaderMaterial.new()
	var throat := MeshInstance3D.new()
	var throat_mat := ShaderMaterial.new()
	var side_plumes: Array = []  # Array of {"root": Node3D, "core_mat": ShaderMaterial, "mantle_mat": ShaderMaterial, "throat_mat": ShaderMaterial}


class SmokePuff:
	var pos := Vector3.ZERO
	var vel := Vector3.ZERO
	var age := 0.0
	var life := 1.0
	var size0 := 1.0
	var size1 := 4.0
	var color := Color.WHITE
	var heat := 0.0
	var seed := 0.0
	var spin := 0.0
	var spin_rate := 0.0
	var drag := 0.0
	var rise := 0.0


class Spark:
	var pos := Vector3.ZERO
	var vel := Vector3.ZERO
	var age := 0.0
	var life := 1.0
	var color := Color.WHITE
	var width := 0.14
	var drag := 0.7


var _shafts := {}  # unit -> SiloShaft
var _stock_rig := ShaftRig.new({}, Visuals.ROCKET_SINK, SHAFT_DEPTH - Visuals.ROCKET_SINK)
var _beacon_items: Array = []  # [Vector3(x, y, z), Color]
var _beacon_mmi := MultiMeshInstance3D.new()
var _beacon_mm := MultiMesh.new()
var _beacon_buf := PackedFloat32Array()

var _smoke_mmi := MultiMeshInstance3D.new()
var _smoke_mm := MultiMesh.new()
var _smoke_mat := ShaderMaterial.new()
var _smoke_buf := PackedFloat32Array()
var _smoke_puffs: Array[SmokePuff] = []
var _smoke_cursor := 0
var _smoke_shown := 0
var _smoke_brightness := -1.0

var _spark_mmi := MultiMeshInstance3D.new()
var _spark_mm := MultiMesh.new()
var _spark_mat := ShaderMaterial.new()
var _spark_buf := PackedFloat32Array()
var _sparks: Array[Spark] = []
var _spark_cursor := 0
var _spark_shown := 0

var night := 0.0
var _native: Variant = null
var _rig_supported := false


static func _ensure_shared_native() -> Variant:
	if _shared_native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_shared_native = ClassDB.instantiate(&"EnvironmentNative")
	return _shared_native


func _ensure_native() -> Variant:
	if _native == null and NativeLibrary.ensure() and ClassDB.class_exists(&"EnvironmentNative"):
		_native = ClassDB.instantiate(&"EnvironmentNative")
	return _native


func _ready() -> void:
	_init_shared_meshes()
	_rig_supported = int(_ensure_native().get_method_argument_count("rvfx_silo_kinematics")) >= 6
	_setup_smoke_pool()
	_setup_spark_pool()
	_setup_beacon_pool()


func reset() -> void:
	for s: SiloShaft in _shafts.values():
		if is_instance_valid(s.root):
			s.root.queue_free()
	_shafts.clear()
	var nat: Variant = _ensure_native()
	nat.rvfx_reset()
	_smoke_puffs.clear()
	_smoke_cursor = 0
	_smoke_mm.visible_instance_count = 0
	_smoke_shown = 0
	_sparks.clear()
	_spark_cursor = 0
	_spark_mm.visible_instance_count = 0
	_spark_shown = 0
	_beacon_items.clear()
	_beacon_mm.visible_instance_count = 0


func shaft_count() -> int:
	return _shafts.size()


func smoke_count() -> int:
	var nat: Variant = _ensure_native()
	return int(nat.rvfx_smoke_count())


func spark_count() -> int:
	var nat: Variant = _ensure_native()
	return int(nat.rvfx_spark_count())


## Ensures a 3D subterranean launch shaft exists for silo `unit` at `center` with `radius`.
func ensure_shaft(unit: int, center: Vector2, radius: float, rig: ShaftRig = null) -> SiloShaft:
	if rig == null:
		rig = _stock_rig
	var s: SiloShaft = _shafts.get(unit)
	if s != null and s.rig != rig:
		s.root.queue_free()
		s = null
	if s == null:
		s = SiloShaft.new()
		s.rig = rig
		if rig.mesh == null:
			rig.mesh = _build_shaft_mesh(rig.depth) if rig.depth != SHAFT_DEPTH else _shaft_mesh
		s.unit = unit
		s.center = center
		s.radius = radius
		s.root.position = Vector3(center.x, 0.0, center.y)

		s.shaft_mat.shader = ShaftShader
		s.shaft_mat.set_shader_parameter("shaft_depth", rig.depth)
		s.shaft_mat.set_shader_parameter("shaft_radius", radius)
		s.shaft.mesh = rig.mesh
		s.shaft.material_override = s.shaft_mat
		s.shaft.scale = Vector3(radius, 1.0, radius)
		s.shaft.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		s.shaft.custom_aabb = AABB(Vector3(-1.5, -rig.depth - 2.0, -1.5), Vector3(3.0, rig.depth + 4.0, 3.0))
		s.root.add_child(s.shaft)

		s.elevator.mesh = _elevator_mesh
		s.elevator.material_override = _elevator_mat
		s.elevator.scale = Vector3(radius, rig.elevator_scale, radius)
		s.elevator.visible = rig.motion[0] > 0.0
		s.elevator.position = Vector3(0.0, -rig.depth + minf(0.15, (rig.depth - rig.motion[0]) * 0.5), 0.0)
		s.elevator.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		s.elevator.custom_aabb = AABB(Vector3(-1.2, -1.0, -1.2), Vector3(2.4, 16.0, 2.4))
		s.root.add_child(s.elevator)

		s.clamps_root.name = "Clamps"
		for k in rig.count:
			var ang := float(k) * TAU / rig.count + rig.angle
			var arm := MeshInstance3D.new()
			arm.mesh = _clamp_arm_mesh
			arm.material_override = _clamp_mat
			arm.position = rig.arm_position(k, radius)
			arm.rotation = Vector3(rig.motion[1], PI * 0.5 - ang, 0.0)
			arm.scale.z = rig.motion[3]
			arm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			s.clamps_root.add_child(arm)
			s.clamp_arms.append(arm)
		s.root.add_child(s.clamps_root)

		s.ring_mat.shader = RingShader
		s.ring.mesh = _ring_mesh
		s.ring.material_override = s.ring_mat
		s.ring.position = Vector3(0.0, 0.16, 0.0)
		s.ring.scale = Vector3(radius * 2.5, 1.0, radius * 2.5)
		s.ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		s.ring.visible = false
		s.root.add_child(s.ring)

		s.pit_light.light_color = Color(1.0, 0.56, 0.2)
		s.pit_light.omni_range = 28.0
		s.pit_light.omni_attenuation = 1.15
		s.pit_light.light_energy = 0.0
		s.pit_light.position = Vector3(0.0, -1.2, 0.0)
		s.pit_light.visible = false
		s.root.add_child(s.pit_light)

		add_child(s.root)
		_shafts[unit] = s
	elif s.center.distance_squared_to(center) > 0.001 or absf(s.radius - radius) > 0.001:
		s.center = center
		s.radius = radius
		s.root.position = Vector3(center.x, 0.0, center.y)
		s.shaft.scale = Vector3(radius, 1.0, radius)
		s.elevator.scale = Vector3(radius, rig.elevator_scale, radius)
		for k in s.clamp_arms.size():
			s.clamp_arms[k].position = rig.arm_position(k, radius)
		s.shaft_mat.set_shader_parameter("shaft_radius", radius)
		s.ring.scale = Vector3(radius * 2.5, 1.0, radius * 2.5)
	return s


func prune_shafts(wanted: Dictionary) -> void:
	for unit: int in _shafts.keys():
		if not wanted.has(unit):
			var s: SiloShaft = _shafts[unit]
			if is_instance_valid(s.root):
				s.root.queue_free()
			_shafts.erase(unit)


## Legacy callers provide a single radius and stock geometry for all shafts.
func sync_shafts(wanted: Dictionary, radius: float) -> void:
	prune_shafts(wanted)
	for unit: int in wanted:
		ensure_shaft(unit, wanted[unit] as Vector2, radius)


func get_shaft(unit: int) -> SiloShaft:
	return _shafts.get(unit)


func update_shaft(s: SiloShaft, fire_glow: float, ember_glow: float, alarm_glow: float, shock: float,
		pit_energy: float, pit_color: Color, ring_intensity: float,
		lift := 0.0, clamps := 0.0, work_glow := 0.0) -> void:
	s.fire_glow = fire_glow
	s.ember_glow = ember_glow
	s.alarm_glow = alarm_glow
	s.shock = shock
	s.lift = clampf(lift, 0.0, 1.0)
	s.clamps = clampf(clamps, 0.0, 1.0)
	s.work_glow = clampf(work_glow, 0.0, 1.0)
	s.shaft_mat.set_shader_parameter("fire_glow", fire_glow)
	s.shaft_mat.set_shader_parameter("ember_glow", ember_glow)
	s.shaft_mat.set_shader_parameter("alarm_glow", alarm_glow)
	s.shaft_mat.set_shader_parameter("work_glow", s.work_glow)

	var ring_on := ring_intensity > 0.005 or (shock > 0.005 and shock < 0.99)
	s.ring.visible = ring_on
	if ring_on:
		s.ring_mat.set_shader_parameter("intensity", ring_intensity)
		s.ring_mat.set_shader_parameter("shock", shock)

	var gh := GroundHeight.at(s.center.x, s.center.y)
	var nat: Variant = _ensure_native()
	var kin: PackedFloat64Array
	if _rig_supported:
		kin = nat.rvfx_silo_kinematics(s.lift, s.clamps, s.work_glow, gh, s.rig.depth, s.rig.motion)
	else:
		# Older binaries lift to the original rocket's base. Keep their arm
		# pitch and correct the elevator endpoint for the selected vehicle.
		kin = nat.rvfx_silo_kinematics(s.lift, s.clamps, s.work_glow, gh, s.rig.depth)
		kin[0] += (Visuals.ROCKET_SINK - s.rig.motion[0]) * s.lift
	s.elevator.position = Vector3(0.0, float(kin[0]), 0.0)
	s.clamps_root.position.y = gh
	var pitch := float(kin[1])
	for arm: MeshInstance3D in s.clamp_arms:
		arm.rotation.x = pitch
		if _rig_supported and s.rig.motion[3] != s.rig.motion[4]:
			arm.scale.z = float(kin[3])

	s.pit_light.position = Vector3(0.0, float(kin[2]), 0.0)
	s.pit_light.light_color = pit_color
	s.pit_light.light_energy = pit_energy
	s.pit_light.visible = pit_energy > 0.02


## Builds and attaches the 3D volumetric exhaust plume rig (main bell + detected side engines) to a rocket root node.
func attach_plume(rocket_root: Node3D, side_nozzles: Array = [], plume_scale := 1.0) -> PlumeRig:
	var rig := PlumeRig.new()
	var main_length := 28.0 * maxf(1.0, plume_scale)
	var side_length := 14.0 * maxf(1.0, plume_scale)
	rig.root.position = Vector3(0.0, 0.02, 0.0)
	rig.root.visible = false

	rig.core_mat.shader = PlumeShader
	rig.core_mat.set_shader_parameter("is_core", 1.0)
	rig.core.mesh = _plume_core_mesh
	rig.core.material_override = rig.core_mat
	rig.core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rig.core.custom_aabb = AABB(Vector3(-4.0, -main_length, -4.0), Vector3(8.0, main_length + 2.0, 8.0))
	rig.root.add_child(rig.core)

	rig.mantle_mat.shader = PlumeShader
	rig.mantle_mat.set_shader_parameter("is_core", 0.0)
	rig.mantle.mesh = _plume_mantle_mesh
	rig.mantle.material_override = rig.mantle_mat
	rig.mantle.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rig.mantle.custom_aabb = AABB(Vector3(-5.0, -main_length, -5.0), Vector3(10.0, main_length + 2.0, 10.0))
	rig.root.add_child(rig.mantle)

	rig.throat_mat.shader = PlumeShader
	rig.throat_mat.set_shader_parameter("is_core", 2.0)
	rig.throat_mat.set_shader_parameter("plume_length", 1.0)
	rig.throat.mesh = _throat_mesh
	rig.throat.material_override = rig.throat_mat
	rig.throat.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rig.throat.custom_aabb = AABB(Vector3(-2.5, -2.5, -2.5), Vector3(5.0, 5.0, 5.0))
	rig.root.add_child(rig.throat)

	for n_var: Variant in side_nozzles:
		var n: Dictionary = n_var
		var npos: Vector3 = n.get("pos", Vector3.ZERO)
		var ndir: Vector3 = (n.get("dir", Vector3.DOWN) as Vector3).normalized()
		var nrad := float(n.get("radius", 0.36))
		var rad_s := clampf(nrad, 0.18, 0.65) / 0.42

		var sroot := Node3D.new()
		sroot.position = npos - rig.root.position
		var y_ax := -ndir
		var ref := Vector3.BACK if absf(y_ax.dot(Vector3.BACK)) < 0.95 else Vector3.RIGHT
		var x_ax := y_ax.cross(ref).normalized()
		var z_ax := x_ax.cross(y_ax).normalized()
		sroot.basis = Basis(x_ax, y_ax, z_ax)

		var sc_mat := ShaderMaterial.new()
		sc_mat.shader = PlumeShader
		sc_mat.set_shader_parameter("is_core", 1.0)
		var sc_mesh := MeshInstance3D.new()
		sc_mesh.mesh = _side_core_mesh
		sc_mesh.material_override = sc_mat
		sc_mesh.scale = Vector3(rad_s, 1.0, rad_s)
		sc_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		sc_mesh.custom_aabb = AABB(Vector3(-4.0, -side_length, -4.0), Vector3(8.0, side_length + 2.0, 8.0))
		sroot.add_child(sc_mesh)

		var sm_mat := ShaderMaterial.new()
		sm_mat.shader = PlumeShader
		sm_mat.set_shader_parameter("is_core", 0.0)
		var sm_mesh := MeshInstance3D.new()
		sm_mesh.mesh = _side_mantle_mesh
		sm_mesh.material_override = sm_mat
		sm_mesh.scale = Vector3(rad_s, 1.0, rad_s)
		sm_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		sm_mesh.custom_aabb = AABB(Vector3(-4.5, -side_length, -4.5), Vector3(9.0, side_length + 2.0, 9.0))
		sroot.add_child(sm_mesh)

		var st_mat := ShaderMaterial.new()
		st_mat.shader = PlumeShader
		st_mat.set_shader_parameter("is_core", 2.0)
		st_mat.set_shader_parameter("plume_length", 1.0)
		var st_mesh := MeshInstance3D.new()
		st_mesh.mesh = _throat_mesh
		st_mesh.material_override = st_mat
		st_mesh.scale = Vector3(0.40 * rad_s, 0.24 * rad_s, 0.40 * rad_s)
		st_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		st_mesh.custom_aabb = AABB(Vector3(-1.5, -1.5, -1.5), Vector3(3.0, 3.0, 3.0))
		sroot.add_child(st_mesh)

		rig.root.add_child(sroot)
		rig.side_plumes.append({"root": sroot, "core_mat": sc_mat, "mantle_mat": sm_mat, "throat_mat": st_mat})

	rocket_root.add_child(rig.root)
	return rig


func update_plume(rig: PlumeRig, throttle: float, climbed: float, flicker: float, plume_scale: float, launch_time: float) -> void:
	if rig == null or not is_instance_valid(rig.root):
		return
	var nat: Variant = _ensure_native()
	var pp: PackedFloat64Array = nat.rvfx_plume_params(throttle, climbed, flicker)
	var active := float(pp[0]) > 0.5 and plume_scale > 0.0
	rig.root.visible = active
	if not active:
		return
	var eff := float(pp[1])
	# Keep the throat inside the main bell even at peak throttle.
	var ts := float(pp[4]) * 0.58
	var s_eff := float(pp[5])
	rig.core_mat.set_shader_parameter("launch_time", launch_time)
	rig.mantle_mat.set_shader_parameter("launch_time", launch_time)
	rig.core_mat.set_shader_parameter("throttle", eff)
	# Scale the lengths in nozzle space. Scaling the parent would move the
	# outboard jets away from their mesh-derived attachment points.
	rig.core_mat.set_shader_parameter("plume_length", float(pp[2]) * plume_scale)
	rig.mantle_mat.set_shader_parameter("throttle", eff)
	rig.mantle_mat.set_shader_parameter("plume_length", float(pp[3]) * plume_scale)
	rig.throat_mat.set_shader_parameter("throttle", float(pp[8]))
	rig.throat.scale = Vector3(ts, ts * 0.45, ts)
	var jet_time := launch_time
	for sp_var: Variant in rig.side_plumes:
		var sp: Dictionary = sp_var
		# Keep each pair in phase while the individual engines fluctuate independently.
		jet_time += 0.37
		(sp["core_mat"] as ShaderMaterial).set_shader_parameter("launch_time", jet_time)
		(sp["mantle_mat"] as ShaderMaterial).set_shader_parameter("launch_time", jet_time)
		(sp["core_mat"] as ShaderMaterial).set_shader_parameter("throttle", s_eff)
		(sp["core_mat"] as ShaderMaterial).set_shader_parameter("plume_length", float(pp[6]) * plume_scale)
		(sp["mantle_mat"] as ShaderMaterial).set_shader_parameter("throttle", s_eff)
		(sp["mantle_mat"] as ShaderMaterial).set_shader_parameter("plume_length", float(pp[7]) * plume_scale)
		(sp["throat_mat"] as ShaderMaterial).set_shader_parameter("throttle", s_eff * 1.05)


func queue_beacon(pos: Vector3, intensity: float) -> void:
	if intensity <= 0.02 or _beacon_items.size() >= BEACON_CAPACITY:
		return
	_beacon_items.append([pos, Color(2.6 * intensity, 0.14 * intensity, 0.06 * intensity, intensity)])


func emit_smoke(pos: Vector3, vel: Vector3, size0: float, size1: float, life: float,
		color: Color, heat := 0.0, drag := 1.0, rise := 0.6, spin_rate := 0.4) -> void:
	var nat: Variant = _ensure_native()
	nat.rvfx_emit_smoke(pos, vel, size0, size1, life, color, heat, drag, rise, spin_rate,
		randf(), randf() * TAU, randf_range(-spin_rate, spin_rate), SMOKE_CAPACITY)


func emit_spark(pos: Vector3, vel: Vector3, life: float, color: Color, width := 0.14, drag := 0.65) -> void:
	var nat: Variant = _ensure_native()
	nat.rvfx_emit_spark(pos, vel, life, color, width, drag, SPARK_CAPACITY)


func step(delta: float) -> void:
	var step_dt := 0.0 if MomentHold.on else delta
	var b := lerpf(1.0, 0.3, night)
	if not is_equal_approx(_smoke_brightness, b):
		_smoke_brightness = b
		_smoke_mat.set_shader_parameter("brightness", b)
	_step_smoke(step_dt)
	_step_sparks(step_dt)
	_flush_beacons()


func _step_smoke(delta: float) -> void:
	var nat: Variant = _ensure_native()
	var n: int = int(nat.rvfx_step_smoke(delta, SMOKE_CAPACITY))
	if n > 0:
		_smoke_buf = nat.get_rvfx_smoke_buf()
		_smoke_mm.buffer = _smoke_buf
		_smoke_mm.visible_instance_count = n
		_smoke_shown = n
	elif _smoke_shown != 0:
		_smoke_mm.visible_instance_count = 0
		_smoke_shown = 0


func _step_sparks(delta: float) -> void:
	var nat: Variant = _ensure_native()
	var n: int = int(nat.rvfx_step_sparks(delta, SPARK_CAPACITY))
	if n > 0:
		_spark_buf = nat.get_rvfx_spark_buf()
		_spark_mm.buffer = _spark_buf
		_spark_mm.visible_instance_count = n
		_spark_shown = n
	elif _spark_shown != 0:
		_spark_mm.visible_instance_count = 0
		_spark_shown = 0


func _flush_beacons() -> void:
	var n := mini(_beacon_items.size(), BEACON_CAPACITY)
	if n == 0:
		_beacon_mm.visible_instance_count = 0
		return
	var bpos := PackedVector3Array()
	var bcol := PackedColorArray()
	var bgh := PackedFloat32Array()
	bpos.resize(n)
	bcol.resize(n)
	bgh.resize(n)
	for i in n:
		var item: Array = _beacon_items[i]
		var pos: Vector3 = item[0]
		bpos[i] = pos
		bcol[i] = item[1] as Color
		bgh[i] = GroundHeight.at(pos.x, pos.z)
	_beacon_items.clear()
	var nat: Variant = _ensure_native()
	nat.rvfx_pack_beacons(bpos, bcol, bgh, BEACON_CAPACITY)
	_beacon_buf = nat.get_rvfx_beacon_buf()
	_beacon_mm.buffer = _beacon_buf
	_beacon_mm.visible_instance_count = n


func _setup_smoke_pool() -> void:
	_smoke_mat.shader = SmokeShader
	_smoke_mm.transform_format = MultiMesh.TRANSFORM_3D
	_smoke_mm.use_colors = true
	_smoke_mm.use_custom_data = true
	_smoke_mm.mesh = _quad_mesh
	_smoke_mm.instance_count = SMOKE_CAPACITY
	_smoke_mm.visible_instance_count = 0
	_smoke_buf.resize(SMOKE_CAPACITY * 20)
	_smoke_buf.fill(0.0)
	_smoke_mmi.multimesh = _smoke_mm
	_smoke_mmi.material_override = _smoke_mat
	_smoke_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_smoke_mmi.custom_aabb = AABB(Vector3(-1e6, -1e3, -1e6), Vector3(2e6, 2e3, 2e6))
	_smoke_mmi.name = "RocketSmokePool"
	add_child(_smoke_mmi)


func _setup_spark_pool() -> void:
	_spark_mat.shader = SparkShader
	_spark_mm.transform_format = MultiMesh.TRANSFORM_3D
	_spark_mm.use_colors = true
	_spark_mm.use_custom_data = true
	_spark_mm.mesh = _quad_mesh
	_spark_mm.instance_count = SPARK_CAPACITY
	_spark_mm.visible_instance_count = 0
	_spark_buf.resize(SPARK_CAPACITY * 20)
	_spark_buf.fill(0.0)
	_spark_mmi.multimesh = _spark_mm
	_spark_mmi.material_override = _spark_mat
	_spark_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_spark_mmi.custom_aabb = AABB(Vector3(-1e6, -1e3, -1e6), Vector3(2e6, 2e3, 2e6))
	_spark_mmi.name = "RocketSparkPool"
	add_child(_spark_mmi)


func _setup_beacon_pool() -> void:
	_beacon_mm.transform_format = MultiMesh.TRANSFORM_3D
	_beacon_mm.use_colors = true
	_beacon_mm.mesh = _beacon_mesh
	_beacon_mm.instance_count = BEACON_CAPACITY
	_beacon_mm.visible_instance_count = 0
	_beacon_buf.resize(BEACON_CAPACITY * 16)
	_beacon_buf.fill(0.0)
	_beacon_mmi.multimesh = _beacon_mm
	_beacon_mmi.material_override = _beacon_mat
	_beacon_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_beacon_mmi.custom_aabb = AABB(Vector3(-1e6, -1e3, -1e6), Vector3(2e6, 2e3, 2e6))
	_beacon_mmi.name = "SiloBeacons"
	add_child(_beacon_mmi)


static func _init_shared_meshes() -> void:
	if _shaft_mesh != null:
		return
	_quad_mesh = QuadMesh.new()
	_quad_mesh.size = Vector2.ONE
	_shaft_mesh = _build_shaft_mesh()
	_elevator_mesh = _build_elevator_mesh()
	_elevator_mat = PlainLit.make(Color(0.22, 0.24, 0.27), 0.48, 0.65)
	_clamp_arm_mesh = _build_clamp_arm_mesh()
	_clamp_mat = PlainLit.make(Color(0.32, 0.30, 0.26), 0.45, 0.58)
	_plume_core_mesh = _build_plume_mesh(0.66, 0.32)
	_plume_mantle_mesh = _build_plume_mesh(0.82, 2.18)
	_side_core_mesh = _build_plume_mesh(0.28, 0.14)
	_side_mantle_mesh = _build_plume_mesh(0.42, 0.92)
	_throat_mesh = SphereMesh.new()
	_throat_mesh.radius = 1.0
	_throat_mesh.height = 1.6
	_throat_mesh.radial_segments = 16
	_throat_mesh.rings = 8
	_ring_mesh = _build_ring_mesh()
	_beacon_mesh = SphereMesh.new()
	_beacon_mesh.radius = 0.24
	_beacon_mesh.height = 0.48
	_beacon_mesh.radial_segments = 10
	_beacon_mesh.rings = 5
	_beacon_mat = StandardMaterial3D.new()
	_beacon_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_beacon_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_beacon_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	_beacon_mat.vertex_color_use_as_albedo = true
	_beacon_mat.disable_receive_shadows = true
	_beacon_mat.disable_fog = true


static func _mesh_from_parts(parts: Array) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = parts[0]
	arrays[Mesh.ARRAY_NORMAL] = parts[1]
	if parts.size() > 2:
		arrays[Mesh.ARRAY_TEX_UV] = parts[2]
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return out


static func _build_shaft_mesh(depth := SHAFT_DEPTH) -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	return _mesh_from_parts(nat.rvfx_build_shaft_mesh(depth))


static func _build_elevator_mesh() -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	return _mesh_from_parts(nat.rvfx_build_elevator_mesh())


static func _build_clamp_arm_mesh() -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	return _mesh_from_parts(nat.rvfx_build_clamp_arm_mesh())


static func _build_plume_mesh(top_r: float, bottom_r: float) -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	return _mesh_from_parts(nat.rvfx_build_plume_mesh(top_r, bottom_r))


static func _build_ring_mesh() -> ArrayMesh:
	var nat: Variant = _ensure_shared_native()
	return _mesh_from_parts(nat.rvfx_build_ring_mesh())
