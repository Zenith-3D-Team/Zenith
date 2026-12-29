extends Node
## Vehicles' and robots' own animations, as Factorio draws them, on the movers' nodes (movers.gd
## makes a MeshInstance3D per moving part, `anim_<kind>` in the model, at rest in model space;
## this sets their transforms and glow every frame). Wheels, tracks' road wheels and turrets are
## moved by movers.gd and turrets.gd; this does the rest:
##
## - spidertron: each leg is an upper and a lower part stretched between hip, knee and foot as
##   Factorio stretches its leg sprites (knee 40% of the way out, as high over the higher of
##   hip and foot as the model has it over its hip). The feet stand where the mod says its
##   spider-leg entities stand (`legs`); a foot that moves steps there in an arc. Without the
##   mod's feet (an older mod, the mock) the legs step by themselves: Factorio's two walking
##   groups in turn, each foot back to its ground_position when it strays. The shell turns
##   with the torso's aim (turrets.gd) and the body bobs, more while it walks. Gleba's strafers
##   and stompers (pentapods) walk the same way on their five legs, each with its own
##   prototype's leg table, knee and step size;
## - logistic robots swing their legs (the thrusters) back and light their tips while they fly,
##   and show the antenna's red ball while they carry cargo (`rc`), white without; construction
##   robots hovering in one place are working: their nozzle light flickers on Factorio's two
##   working frames, the arms reach forward and Factorio's sparks fly; all robots bob a little.
##   Only for robots on nodes (--robot-nodes): otherwise robot_swarm.gd and the robot shader draw
##   them all that way;
## - capture robots sway their hanging cables on the capture animation's 128-tick loop, the tips
##   pulsing;
## - cargo pods open high in the sky (antenna up, then three panels out, pod-opening.png) and
##   close before they come down; their thruster burns while rockets.gd moves them up or down;
## - the tank's treads slide forward by the distance driven.
## Every mover's glowing materials are lit here (f3d_glow), since a single MeshInstance3D has no
## INSTANCE_CUSTOM to carry the buildings' working glow.

const Anim := preload("res://scripts/world/anim.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Switches := preload("res://scripts/switches.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const VehicleClips := preload("res://scripts/world/vehicle_clips.gd")

## `--vehicle-anim=old`: keep static linear track slide and disable chassis suspension/rumble/fan/recoil rock.
static var enhanced := not (Switches.has("--vehicle-anim=old"))

## Factorio's tank closed-loop caterpillar contour in Blender (y_north, z_up, radius) coordinates,
## shared verbatim with tools/models/military.py.
const TANK_CIRCLES := [
	Vector3(-1.06, 0.34, 0.28),
	Vector3(0.82, 0.22, 0.16),
	Vector3(1.24, 0.39, 0.23),
]
const TANK_CLEATS := 32
const TANK_CLEAT_START_Y := 0.85
const TANK_CLEAT_TOP_Z := 0.62

static var _static_nat: RefCounted = null
static var _cleat_cache := {}  # Mesh -> ArrayMesh (extracted top Cleat #0)

## Factorio's spidertron legs (spider_engine.legs, base/prototypes/entity/spidertron.lua, from
## `factorio --dump-data`), in the order the mod sends their feet: mount position, ground
## position (x east, y south, tiles) and walking group.
const SPIDER_LEGS := [
	[Vector2(0.46875, -0.6875), Vector2(2.25, -2.5), 1], [Vector2(0.71875, -0.3125), Vector2(3.0, -1.0), 2],
	[Vector2(0.78125, 0.125), Vector2(3.0, 1.0), 1], [Vector2(0.46875, 0.53125), Vector2(2.25, 2.5), 2],
	[Vector2(-0.46875, -0.6875), Vector2(-2.25, -2.5), 2], [Vector2(-0.71875, -0.3125), Vector2(-3.0, -1.0), 1],
	[Vector2(-0.78125, 0.125), Vector2(-3.0, 1.0), 2], [Vector2(-0.46875, 0.53125), Vector2(-2.25, 2.5), 1],
]
const KNEE_AT := 0.4  # spider-leg knee_distance_factor
## Pentapods' spider_engine.legs, big tiers (`factorio --dump-data`; gleba.py builds the same):
## mount and ground position (x east, y south) and walking group, in the order the mod sends
## their feet. The small and medium tiers are these scaled (PENTAPOD_TIERS).
const STOMPER_LEGS := [
	[Vector2(-1.0345, -1.4239), Vector2(-6.5832, -9.061), 1], [Vector2(-1.6739, 0.5439), Vector2(-10.6518, 3.461), 3],
	[Vector2(0.0, 1.76), Vector2(0.0, 11.2), 5], [Vector2(1.6739, 0.5439), Vector2(10.6518, 3.461), 2],
	[Vector2(1.0345, -1.4239), Vector2(6.5832, -9.061), 4],
]
const STRAFER_LEGS := [
	[Vector2(-0.3236, -0.2351), Vector2(-6.4721, -4.7023), 1], [Vector2(-0.3236, 0.2351), Vector2(-6.4721, 4.7023), 3],
	[Vector2(0.1236, 0.3804), Vector2(2.4721, 7.6085), 5], [Vector2(0.4, 0.0), Vector2(8.0, 0.0), 2],
	[Vector2(0.1236, -0.3804), Vector2(2.4721, -7.6085), 4],
]
const PENTAPOD_TIERS := {"small": 0.5625, "medium": 0.75, "big": 1.0}
## kind -> [legs, the legs' knee_distance_factor, their minimal_step_size (big tier)]
const LEG_TABLES := {"spidertron": [SPIDER_LEGS, KNEE_AT, 1.0], "stomper": [STOMPER_LEGS, 0.55, 1.76],
	"strafer": [STRAFER_LEGS, 0.5, 1.6]}
## Steps: how high a foot lifts, its speed (Factorio's legs accelerate from 0.06 to well over
## a tile a tick; a step of a tile or two takes about a fifth of a second), and when a foot
## steps by itself: more than minimal_step_size from where it should stand while walking, or
## a quarter of that standing still.
const STEP_LIFT := 0.7  # at the spidertron's size; bigger legs lift higher and step faster
const STEP_SPEED := 9.0
const STEP_MIN_TIME := 0.12
const STEP_TRIGGER := 1.0
const STEP_TIDY := 0.25
const FOOT_UP := 0.03  # tiles off the ground: a foot lower than this stands (its sound as it comes down)
const STEP_LEAD := 0.35  # seconds of the body's motion a foot steps ahead
const FEET_STALE := 0.5  # seconds without the mod's feet before the legs step by themselves
## The torso's bob: tiles up and down, standing and walking, and how fast standing.
const BOB_IDLE := 0.04
const BOB_WALK := 0.1
const BOB_RATE := 0.5
## Robots.
const ROBOT_BOB := 0.035
const ROBOT_BOB_RATE := 0.7
const THRUSTER_SWING := -0.5  # radians the legs swing back at full speed
const ROBOT_FULL_SPEED := 2.5  # tiles a second counted as flying flat out
const WORK_STILL := 0.3  # seconds a construction robot hovers in place before it works
const WORK_FRAME := 1.0 / (0.3 * 60.0)  # working animation: 2 frames at 0.3 a tick
const ARMS_REACH := 0.6
const SPARK_EVERY := 0.25
## Capture robots: capture_animation, 32 frames at 0.25 a tick.
const CAPTURE_LOOP := 32.0 / 0.25 / 60.0
const CABLE_SWAY := 0.07
## Cargo pods: open above this height, in this long (pod-opening, 34 frames), flame when moving
## up or down faster than this (tiles a second).
const POD_OPEN_HEIGHT := 18.0
const POD_OPEN_TIME := 34.0 / 30.0
const POD_ANTENNA_RISE := 0.3
const POD_THRUST_SPEED := 0.5
## The tank's treads: their spacing along the track (military.py track(), stretched with the hull).
const TREAD_SPACING := {"tank": (1.38 + 1.42 - 0.08) / 25.0 * 1.071}

const RIG_KINDS := {"spidertron": "spider", "logistic-robot": "logistic", "construction-robot": "construction",
	"capture-robot": "capture", "cargo-pod": "pod", "car": "car", "tank": "tracks"}


class Leg:
	var upper: MeshInstance3D
	var lower: MeshInstance3D
	var hip0 := Vector3.ZERO  # at rest, in the node's space
	var knee0 := Vector3.ZERO
	var foot0 := Vector3.ZERO
	var rest := Vector3.ZERO  # where the foot stands (node space) when the spider is still
	var group := 1
	var knee_rise := 1.25  # the model's knee over its hip at rest
	var foot := Vector3.ZERO  # drawn, world space (y is the lift)
	var from := Vector3.ZERO  # a step's start and end, world space on the ground
	var to := Vector3.ZERO
	var step := -1.0  # progress 0 to 1, or -1 when planted


class Rig:
	var bob := ROBOT_BOB
	var bob_rate := ROBOT_BOB_RATE
	var bob_walk := BOB_WALK
	var panel_angle := PI * 0.5
	var antenna_rise := POD_ANTENNA_RISE
	var antenna_fraction := 0.3
	var open_time := POD_OPEN_TIME
	var open_height := POD_OPEN_HEIGHT
	var thrust_speed := POD_THRUST_SPEED
	var pitch_scale := 1.0
	var roll_scale := 1.0
	var heave_scale := 1.0
	var kind := ""
	var unit := 0
	var node: Node3D
	var body: MeshInstance3D
	var parts := {}  # part kind -> [[MeshInstance3D, AnimPart], ...]
	var meshes: Array[MeshInstance3D] = []
	var last := Vector3.ZERO
	var velocity := Vector3.ZERO  # smoothed, tiles a second
	var phase := 0.0
	var still := 0.0  # seconds hovering in place
	var amount := 0.0  # robots: flying (0-1); pods: open (0-1)
	var travelled := 0.0
	var spark := 0.0
	var legs: Array[Leg] = []
	var native_spider_id := -1
	var stepping_group := 0
	var placed := false
	var knee_at := KNEE_AT
	var step_size := STEP_TRIGGER  # minimal_step_size
	var size := 1.0  # the legs' reach against the spidertron's
	var last_yaw := 0.0
	var prev_speed := 0.0
	var pitch := 0.0
	var pitch_vel := 0.0
	var roll := 0.0
	var roll_vel := 0.0
	var chassis_xf := Transform3D.IDENTITY
	var fan_angle := 0.0
	var fan_turns := 0.0
	var pack_parts: Array = []  # Compiled drives, unique to this rig. See AnimNative.vehicle_step_parts.
	var clips: Array = []  # Its model's glTF clips (vehicle_clips.gd row). See AnimNative.vehicle_step_clips.
	var left_travel := 0.0
	var right_travel := 0.0
	var track_l_mm: MultiMeshInstance3D
	var track_r_mm: MultiMeshInstance3D
	var track_l_x := -0.66
	var track_r_x := 0.66


## ui_model.gd (legs, robot_cargo), turrets.gd (the spidertron's torso), sprite_fx.gd (sparks):
## main.gd sets them.
var model
var turrets: Node
var sprites: Node

var _rigs := {}  # unit -> Rig
var _time := 0.0
var _feet_at := {}  # unit -> time the mod's feet for it last came
var _legs_heard := -1  # ui_model.gd's legs_heard when they were last looked at
var _nat: RefCounted = null
## The last frame's _process time, microseconds (--robot-probe).
var process_usec := 0


func _init() -> void:
	_ensure_native()


func _ensure_native() -> RefCounted:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_nat = ClassDB.instantiate(&"AnimNative")
	return _nat


static func _ensure_static_native() -> RefCounted:
	if _static_nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_static_nat = ClassDB.instantiate(&"AnimNative")
	return _static_nat


func _ready() -> void:
	# After rockets.gd has lifted the cargo pods this frame, so their climb shows here.
	process_priority = 10


## A new mover's node (movers.gd): lights its glowing materials, and rigs it if it animates.
func attach(unit: int, node: Node3D, proto_name: String) -> void:
	var rig := Rig.new()
	rig.unit = unit
	rig.node = node
	rig.kind = RIG_KINDS.get(proto_name, "")
	if rig.kind in ["construction", "logistic", "pod", "car", "tracks"]:
		_apply_profile(rig, ModelLibrary.animation_profile(proto_name))
	rig.last = node.position
	rig.last_yaw = node.rotation.y
	rig.phase = float(posmod(unit * 7919, 1000)) / 1000.0 * TAU
	for child in node.get_children():
		if child.has_meta(VehicleClips.META):
			var clip := child as MultiMeshInstance3D
			clip.set_instance_shader_parameter("f3d_glow", 1.0)
			rig.clips.append(VehicleClips.row(clip, clip.get_meta("part")))
			continue
		var mi := child as MeshInstance3D
		if mi == null:
			continue
		rig.meshes.append(mi)
		if child.has_meta("part"):
			var part: ModelLibrary.AnimPart = child.get_meta("part")
			mi.set_instance_shader_parameter("f3d_glow", 0.0 if part.kind == "headlight" else 1.0)
			if not part.animation.is_empty():
				if part.animation.get("mode") == "still" and part.kind in ["tread", "tread_l", "tread_r"]:
					continue  # Keep the source mesh intact, including nonstandard cleats.
				if _pack_part(rig, mi, part):
					continue
			var list: Array = rig.parts.get(part.kind, [])
			list.append([mi, part])
			rig.parts[part.kind] = list
		else:
			mi.set_instance_shader_parameter("f3d_glow", 1.0)
			rig.body = mi
	if proto_name == "rocket-silo-rocket":
		# Its engines glow only once they start (rockets.gd lights the launching one).
		for mi in rig.meshes:
			mi.set_instance_shader_parameter("f3d_glow", 0.0)
	if rig.kind == "" and proto_name.ends_with("-pentapod") and not proto_name.contains("wriggler"):
		rig.kind = "spider"  # strafers and stompers
	if not rig.pack_parts.is_empty():
		if rig.kind == "":
			rig.kind = "machine"
		_nat.vehicle_step_parts(rig.pack_parts, 0.0, 0.0, Transform3D.IDENTITY)
	if rig.kind == "" and not rig.clips.is_empty():
		rig.kind = "machine"  # a train has no motion of its own here
	if rig.kind == "":
		return
	if rig.kind == "spider":
		_rig_legs(rig, proto_name)
	elif rig.kind == "tracks" and enhanced:
		_attach_tank_tracks(rig)
	_rigs[unit] = rig


## Read profiles once when attaching a model, leaving the per-frame paths numeric.
static func _apply_profile(rig: Rig, profile: Dictionary) -> void:
	match rig.kind:
		"construction", "logistic":
			var robot: Dictionary = profile.get("robot", {})
			rig.bob = float(robot.get("bob", ROBOT_BOB))
			rig.bob_rate = float(robot.get("bob_rate", ROBOT_BOB_RATE))
		"pod":
			var pod: Dictionary = profile.get("pod", {})
			rig.open_height = float(pod.get("open_height", POD_OPEN_HEIGHT))
			rig.open_time = float(pod.get("open_time", POD_OPEN_TIME))
			rig.antenna_rise = float(pod.get("antenna_rise", POD_ANTENNA_RISE))
			rig.antenna_fraction = float(pod.get("antenna_fraction", 0.3))
			rig.panel_angle = float(pod.get("panel_angle", PI * 0.5))
			rig.thrust_speed = float(pod.get("thrust_speed", POD_THRUST_SPEED))
		"spider":
			var walker: Dictionary = profile.get("walker", {})
			rig.bob = float(walker.get("bob_idle", BOB_IDLE))
			rig.bob_walk = float(walker.get("bob_walk", BOB_WALK))
			rig.bob_rate = float(walker.get("bob_rate", BOB_RATE))
			rig.knee_at = float(walker.get("knee_at", rig.knee_at))
			rig.step_size = float(walker.get("step_size", rig.step_size))
		"car", "tracks":
			var chassis: Dictionary = profile.get("chassis", {})
			rig.pitch_scale = float(chassis.get("pitch", 1.0))
			rig.roll_scale = float(chassis.get("roll", 1.0))
			rig.heave_scale = float(chassis.get("heave", 1.0))


## Visual attachments only. Preserve the car's speed-driven fan unless an explicit period
## or reciprocating cycle supplies its own clock. Derive all parameters once on attachment.
func _pack_part(rig: Rig, mi: MeshInstance3D, part: ModelLibrary.AnimPart) -> bool:
	var kind := part.kind
	var custom: bool = part.animation.get("mode") in ["spin", "cycle", "still"]
	# Never run a second driver on a wheel, track, steering linkage or skin.
	if kind.begins_with("wheel") or kind in ["tread", "tread_l", "tread_r", "steer_front", "baked"]:
		return false
	if not custom and kind != "engine_fan" and kind.get_slice("_", 0) not in [
			"spin", "fan", "rotor", "propeller", "impeller", "flywheel", "crank", "slide", "piston", "cycle"]:
		return false
	if _nat == null or not _nat.has_method(&"vehicle_step_parts"):
		return false  # older native library
	var car_fan := rig.kind == "car" and kind == "engine_fan"
	if car_fan and not enhanced:
		return false
	var config := part.animation
	var mode := str(config.get("mode", "default"))
	if mode not in ["default", "spin", "cycle", "still"]:
		return false
	var cycle: Dictionary = ModelLibrary.CYCLES.get(kind, {})
	var cycling := mode == "cycle" or (mode == "default" and not cycle.is_empty())
	var fan := car_fan and not cycling and not config.has("period")
	var wave := 2
	var amount := TAU
	var rate := -1.0 if fan else -Anim._turns(part.model, kind)
	var phase := float(config.get("phase", cycle.get("phase", 0.0) if cycling else 0.0))
	if cycling:
		wave = int(Anim.WAVES.get(config.get("wave", cycle.get("wave", "out")), 0))
		amount = float(config.get("angle", cycle.get("angle", TAU if wave == 2 else 1.0)))
		rate = 1.0 / float(config.get("period", cycle.get("period", 1.0)))
	elif config.has("period"):
		rate = -1.0 / float(config.period)
	rate *= float(config.get("speed", 1.0))
	if mode == "still":
		rate = 0.0
		phase = 0.0
	rig.pack_parts.append([mi.get_instance_id(), part.pivot, part.pivot.affine_inverse(),
		part.axis.normalized(), part.slide, wave, amount, rate, phase, fan])
	return true


func detach(unit: int) -> void:
	var rig: Rig = _rigs.get(unit)
	if rig != null and rig.native_spider_id >= 0 and _nat != null:
		_nat.spider_remove_rig(rig.native_spider_id)
	_rigs.erase(unit)
	_feet_at.erase(unit)


func reset() -> void:
	_rigs.clear()
	_feet_at.clear()
	if _nat != null:
		_nat.spider_clear_rigs()


static func forget_mesh(mesh: Mesh) -> void:
	if mesh != null:
		_cleat_cache.erase(mesh)


func count() -> int:
	return _rigs.size()


## Current smoothed world velocity of `unit`, or Vector3.ZERO if not rigged.
func velocity_of(unit: int) -> Vector3:
	var rig: Rig = _rigs.get(unit)
	return rig.velocity if rig != null else Vector3.ZERO


## Current world transforms of all animated child parts (nodes with `"part"` meta)
## on `unit`, in `ModelLibrary.parts_for` order.
func part_transforms(unit: int) -> Array:
	var rig: Rig = _rigs.get(unit)
	if rig == null or not is_instance_valid(rig.node):
		return []
	var in_tree := rig.node.is_inside_tree()
	var out: Array = []
	for child in rig.node.get_children():
		if child.has_meta("part") and (child is MeshInstance3D or child.has_meta(VehicleClips.META)):
			var part: ModelLibrary.AnimPart = child.get_meta("part") as ModelLibrary.AnimPart
			var xf: Transform3D = (child as Node3D).global_transform if in_tree else (rig.node.transform * (child as Node3D).transform)
			out.append({"kind": part.kind if part != null else "", "xform": xf})
	return out


## Planet data came; only a `legs` makes the feet fresh (`seg`, `pg` and the rest come with the same
## signal, and would keep a spider that left the mod's list on its last feet).
func _on_planet_data() -> void:
	if model == null or model.legs_heard == _legs_heard:
		return
	_legs_heard = model.legs_heard
	for unit in model.legs:
		_feet_at[int(unit)] = _time


func _process(delta: float) -> void:
	var started := Time.get_ticks_usec()
	_animate(delta)
	process_usec = Time.get_ticks_usec() - started


func _animate(delta: float) -> void:
	_time += delta
	if model != null and not model.planet_data_changed.is_connected(_on_planet_data):
		model.planet_data_changed.connect(_on_planet_data)
	if delta <= 0.0:
		return
	for rig: Rig in _rigs.values():
		if not is_instance_valid(rig.node):
			continue
		var moved := rig.node.position - rig.last
		var turned := wrapf(rig.node.rotation.y - rig.last_yaw, -PI, PI)
		rig.last = rig.node.position
		rig.last_yaw = rig.node.rotation.y
		if moved.length() > 4.0:
			moved = Vector3.ZERO  # a teleport
			turned = 0.0
		rig.velocity = rig.velocity.lerp(moved / delta, 1.0 - exp(-delta * 8.0))
		match rig.kind:
			"spider":
				_spider(rig, delta)
			"logistic", "construction":
				_robot(rig, delta)
			"capture":
				_capture(rig, delta)
			"pod":
				_pod(rig, delta)
			"car":
				_car(rig, moved, turned, delta)
			"tracks":
				_tracks(rig, moved, turned, delta)
		if rig.pack_parts.is_empty() and rig.clips.is_empty():
			continue
		var mount := rig.body.transform if is_instance_valid(rig.body) else rig.chassis_xf
		if not rig.pack_parts.is_empty():
			_nat.vehicle_step_parts(rig.pack_parts, delta, rig.fan_turns, mount)
		if not rig.clips.is_empty():
			_nat.vehicle_step_clips(rig.clips, delta, moved.dot(-rig.node.transform.basis.z), mount)


## Current sprung hull offset transform for a rigged vehicle (`car` / `tank`), or IDENTITY.
func chassis_xform(unit: int) -> Transform3D:
	if not enhanced:
		return Transform3D.IDENTITY
	var rig: Rig = _rigs.get(unit)
	return rig.chassis_xf if rig != null else Transform3D.IDENTITY


## Adds a suspension impulse in `world_dir` (e.g. -muzzle_forward for tank cannon recoil).
func impulse(unit: int, world_dir: Vector3, strength: float) -> void:
	if not enhanced or strength == 0.0:
		return
	var rig: Rig = _rigs.get(unit)
	if rig == null or not is_instance_valid(rig.node) or world_dir.length_squared() < 1e-6:
		return
	var local_dir := (rig.node.global_transform.basis.inverse() * world_dir).normalized()
	rig.pitch_vel += local_dir.z * strength
	rig.roll_vel += -local_dir.x * strength


# --- spidertron --------------------------------------------------------------------------------

## Pairs each upper leg with its lower one and with Factorio's leg of the same mount (the
## spidertron's, or a pentapod's at its tier's scale).
func _rig_legs(rig: Rig, proto_name: String) -> void:
	var table: Array = LEG_TABLES["spidertron"]
	var scale := 1.0
	for kind in ["stomper", "strafer"]:
		if proto_name.contains(kind):
			table = LEG_TABLES[kind]
			scale = float(PENTAPOD_TIERS.get(proto_name.get_slice("-", 0), 1.0))
	var legs: Array = table[0]
	rig.knee_at = float(table[1])
	rig.step_size = float(table[2]) * scale
	_apply_profile(rig, ModelLibrary.animation_profile(proto_name))
	var reach := 0.0
	for l in legs:
		reach += (l[1] as Vector2).length() * scale / legs.size()
	rig.size = reach / 2.9  # the spidertron's feet stand about 2.9 tiles out
	var uppers: Array = rig.parts.get("leg_upper", [])
	var lowers: Array = rig.parts.get("leg_lower", [])
	var used := {}
	for pair in uppers:
		var leg := Leg.new()
		leg.upper = pair[0]
		var part: ModelLibrary.AnimPart = pair[1]
		leg.hip0 = part.pivot.origin
		var dir := Vector2(leg.hip0.x, leg.hip0.z).angle()
		var best := -1
		for i in lowers.size():
			var k: Vector3 = (lowers[i][1] as ModelLibrary.AnimPart).pivot.origin
			if not used.has(i) and (best < 0 or _off(Vector2(k.x, k.z).angle(), dir) < _off(_flat_angle(lowers[best][1]), dir)):
				best = i
		if best < 0:
			continue
		used[best] = true
		leg.lower = lowers[best][0]
		leg.knee0 = (lowers[best][1] as ModelLibrary.AnimPart).pivot.origin
		leg.knee_rise = leg.knee0.y - leg.hip0.y
		var index := 0
		for i in legs.size():
			if _off((legs[i][0] as Vector2).angle(), dir) < _off((legs[index][0] as Vector2).angle(), dir):
				index = i
		var g: Vector2 = (legs[index][1] as Vector2) * scale
		leg.foot0 = Vector3(g.x, 0.0, g.y)
		leg.rest = leg.foot0
		leg.group = int(legs[index][2])
		rig.legs.resize(maxi(rig.legs.size(), index + 1))
		rig.legs[index] = leg
	# Legs the model doesn't have (another spider's) are dropped.
	var kept: Array[Leg] = []
	for leg in rig.legs:
		if leg != null:
			kept.append(leg)
	if kept.size() != rig.legs.size():
		rig.legs = kept
	var nat := _ensure_native()
	if nat != null and not rig.legs.is_empty():
		var hip0s := PackedVector3Array()
		var knee0s := PackedVector3Array()
		var foot0s := PackedVector3Array()
		var rests := PackedVector3Array()
		var groups := PackedInt32Array()
		var knee_rises := PackedFloat64Array()
		var upper_ids := PackedInt64Array()
		var lower_ids := PackedInt64Array()
		for leg in rig.legs:
			hip0s.append(leg.hip0)
			knee0s.append(leg.knee0)
			foot0s.append(leg.foot0)
			rests.append(leg.rest)
			groups.append(leg.group)
			knee_rises.append(leg.knee_rise)
			upper_ids.append(leg.upper.get_instance_id())
			lower_ids.append(leg.lower.get_instance_id())
		rig.native_spider_id = nat.spider_add_rig(rig.knee_at, rig.step_size, rig.size,
			hip0s, knee0s, foot0s, rests, groups, knee_rises, upper_ids, lower_ids)


static func _off(a: float, b: float) -> float:
	return absf(angle_difference(a, b))


static func _flat_angle(part: ModelLibrary.AnimPart) -> float:
	return Vector2(part.pivot.origin.x, part.pivot.origin.z).angle()


func _spider(rig: Rig, delta: float) -> void:
	if rig.legs.is_empty():
		return
	var speed := Vector2(rig.velocity.x, rig.velocity.z).length()
	var walking := clampf(speed / 2.0, 0.0, 1.0)
	rig.travelled += speed * delta
	# Bob: slow breathing standing still, a bounce per step walking.
	rig.phase += delta * TAU * rig.bob_rate
	var bob := lerpf(rig.bob * sin(rig.phase), rig.bob_walk * absf(sin(rig.travelled * PI / 1.6)) - rig.bob_walk * 0.5, walking)
	bob *= sqrt(rig.size)
	if rig.body != null:
		rig.body.position.y = bob
	for pair in rig.parts.get("torso", []):
		var mi: MeshInstance3D = pair[0]
		var part: ModelLibrary.AnimPart = pair[1]
		var yaw := 0.0
		var st = turrets.call("state_of", rig.unit) if turrets != null else null
		if st != null:
			yaw = wrapf(-float(st.yaw) * TAU - rig.node.rotation.y, -PI, PI)
		mi.transform = Transform3D(Basis.IDENTITY, Vector3(0.0, bob, 0.0)) * part.turned(yaw)
	var xf := rig.node.global_transform
	var mod_feet = model.legs.get(rig.unit) if model != null else null
	var fresh := mod_feet != null and _time - float(_feet_at.get(rig.unit, -INF)) < FEET_STALE \
		and (mod_feet as PackedVector2Array).size() >= rig.legs.size()
	var feet_in: PackedVector2Array = mod_feet if fresh else PackedVector2Array()
	var feet_out: PackedVector3Array = _ensure_native().spider_step_and_ik(rig.native_spider_id,
		xf, rig.velocity, delta, feet_in, fresh, bob)
	rig.placed = true
	for i in mini(rig.legs.size(), feet_out.size()):
		if rig.legs[i].foot.y > FOOT_UP and feet_out[i].y <= FOOT_UP:
			SoundNotes.mover(rig.unit, "lg", feet_out[i])
		rig.legs[i].foot = feet_out[i]


# --- robots ------------------------------------------------------------------------------------

static func _stopped(pair: Array) -> bool:
	var part: ModelLibrary.AnimPart = pair[1]
	return part.animation.get("mode") == "still"


func _robot(rig: Rig, delta: float) -> void:
	var speed := rig.velocity.length()
	rig.amount = move_toward(rig.amount, clampf(speed / ROBOT_FULL_SPEED, 0.0, 1.0), delta * 3.0)
	rig.still = rig.still + delta if speed < 0.08 else 0.0
	rig.phase += delta * TAU * rig.bob_rate
	var lift := Vector3(0.0, rig.bob * sin(rig.phase), 0.0)
	if rig.body != null:
		rig.body.position = lift
	for pair in rig.parts.get("thrusters", []):
		var mi: MeshInstance3D = pair[0]
		mi.transform = Transform3D(Basis.IDENTITY, lift) * _pitched(pair[1], 0.0 if _stopped(pair) else THRUSTER_SWING * rig.amount)
		mi.set_instance_shader_parameter("f3d_glow", 0.3 + 0.7 * rig.amount)
	var cargo: bool = model != null and model.robot_cargo.has(rig.unit)
	for pair in rig.parts.get("lamp_cargo", []):
		_place(pair, lift, cargo)
	for pair in rig.parts.get("lamp_empty", []):
		_place(pair, lift, not cargo)
	var working := rig.kind == "construction" and rig.still > WORK_STILL
	var frame := int(_time / WORK_FRAME) % 2
	for pair in rig.parts.get("lamp_nozzle", []):
		_place(pair, lift, true)
		(pair[0] as MeshInstance3D).set_instance_shader_parameter("f3d_glow", (1.0 if frame == 0 else 0.3) if working else 0.6)
	for pair in rig.parts.get("arms", []):
		var mi: MeshInstance3D = pair[0]
		var reach: float = float(mi.get_meta("reach", 0.0))
		reach = move_toward(reach, ARMS_REACH if working and not _stopped(pair) else 0.0, delta * 3.0)
		mi.set_meta("reach", reach)
		mi.transform = Transform3D(Basis.IDENTITY, lift) * _pitched(pair[1], reach)
	if working and sprites != null:
		rig.spark -= delta
		if rig.spark <= 0.0:
			rig.spark = SPARK_EVERY * randf_range(0.6, 1.4)
			var at := rig.node.global_transform * Vector3(0.0, 0.0, -0.35)
			sprites.call("emit", "sparks", at, 0.45, 0.35)


## A part tipped about its pivot's east-west axis (+ forward and down, - back).
static func _pitched(part: ModelLibrary.AnimPart, angle: float) -> Transform3D:
	return part.pivot * Transform3D(Basis(Vector3.RIGHT, angle), Vector3.ZERO) * part.pivot.affine_inverse()


static func _place(pair: Array, lift: Vector3, shown: bool) -> void:
	var mi: MeshInstance3D = pair[0]
	mi.visible = shown
	mi.position = lift


# --- capture robots ----------------------------------------------------------------------------

func _capture(rig: Rig, delta: float) -> void:
	rig.phase += delta * TAU / CAPTURE_LOOP
	var k := 0
	for pair in rig.parts.get("cable", []):
		var mi: MeshInstance3D = pair[0]
		var part: ModelLibrary.AnimPart = pair[1]
		var a := rig.phase + k * 2.1
		var sway := Basis(Vector3.RIGHT, CABLE_SWAY * sin(a)) * Basis(Vector3.BACK, CABLE_SWAY * 0.7 * sin(a * 2.0 + k))
		mi.transform = part.pivot * Transform3D(sway, Vector3.ZERO) * part.pivot.affine_inverse()
		mi.set_instance_shader_parameter("f3d_glow", 0.55 + 0.45 * sin(a * 2.0))
		k += 1


# --- cargo pods --------------------------------------------------------------------------------

func _pod(rig: Rig, delta: float) -> void:
	var height := rig.node.position.y
	rig.amount = move_toward(rig.amount, 1.0 if height > rig.open_height else 0.0, delta / rig.open_time)
	# The antenna clears its guide before the panels swing out.
	var antenna := clampf(rig.amount / rig.antenna_fraction, 0.0, 1.0)
	var panels := clampf((rig.amount - rig.antenna_fraction) / (1.0 - rig.antenna_fraction), 0.0, 1.0)
	for pair in rig.parts.get("antenna", []):
		(pair[0] as MeshInstance3D).position = Vector3(0.0, rig.antenna_rise * (antenna - 1.0), 0.0)
	for pair in rig.parts.get("panel", []):
		var mi: MeshInstance3D = pair[0]
		var part: ModelLibrary.AnimPart = pair[1]
		var out := Vector3(part.pivot.origin.x, 0.0, part.pivot.origin.z).normalized()
		var axis := out.cross(Vector3.UP).normalized()
		var turn := Basis(axis, panels * rig.panel_angle)
		mi.transform = part.pivot * Transform3D(part.pivot.basis.inverse() * turn * part.pivot.basis, Vector3.ZERO) \
			* part.pivot.affine_inverse()
	var thrust := clampf(absf(rig.velocity.y) / 6.0, 0.0, 1.0) if absf(rig.velocity.y) > rig.thrust_speed else 0.0
	for pair in rig.parts.get("flame", []):
		var mi: MeshInstance3D = pair[0]
		mi.visible = thrust > 0.0
		if thrust > 0.0:
			var flicker := 0.85 + 0.15 * sin(_time * 41.0 + rig.phase)
			mi.scale = Vector3(1.0, (0.5 + 0.5 * thrust) * flicker, 1.0)


# --- car & tank chassis, closed-loop caterpillar tracks ------------------------------------------

func _car(rig: Rig, moved: Vector3, turned: float, delta: float) -> void:
	if not enhanced:
		rig.chassis_xf = Transform3D.IDENTITY
		_apply_chassis(rig)
		for pair in rig.parts.get("engine_fan", []):
			(pair[0] as MeshInstance3D).transform = Transform3D.IDENTITY
		return
	var forward := -rig.node.global_transform.basis.z
	var dist := moved.dot(forward)
	var speed := dist / delta
	var accel := clampf((speed - rig.prev_speed) / delta, -25.0, 25.0)
	rig.prev_speed = speed
	var lat_accel := clampf(speed * (turned / delta), -25.0, 25.0)
	var rumble := (0.0025 + 0.003 * clampf(absf(speed) / 10.0, 0.0, 1.0)) * sin(_time * 42.0 + rig.phase)
	_step_chassis(rig, accel, lat_accel, delta, 110.0, 13.0, 0.0022, 0.0045, 0.045, 0.055, rumble, 0.36)
	_apply_chassis(rig)
	rig.fan_turns = 1.2 + clampf(absf(speed) * 0.28, 0.0, 3.2)
	rig.fan_angle = fposmod(rig.fan_angle - delta * rig.fan_turns * TAU, TAU)
	for pair in rig.parts.get("engine_fan", []):
		var mi: MeshInstance3D = pair[0]
		var part: ModelLibrary.AnimPart = pair[1]
		mi.transform = rig.chassis_xf * part.pivot * Transform3D(Basis(part.axis, rig.fan_angle), Vector3.ZERO) \
			* part.pivot.affine_inverse()


func _tracks(rig: Rig, moved: Vector3, turned: float, delta: float) -> void:
	var forward := -rig.node.global_transform.basis.z
	var dist := moved.dot(forward)
	rig.travelled += dist
	if not enhanced:
		rig.chassis_xf = Transform3D.IDENTITY
		_apply_chassis(rig)
		var spacing: float = TREAD_SPACING.get("tank", 0.12)
		var slide := fposmod(rig.travelled, spacing)
		for key in ["tread", "tread_l", "tread_r"]:
			for pair in rig.parts.get(key, []):
				(pair[0] as MeshInstance3D).position = Vector3(0.0, 0.0, -slide)
		return
	rig.left_travel += dist + turned * rig.track_l_x
	rig.right_travel += dist + turned * rig.track_r_x
	if absf(dist) > 1e-5 or absf(turned) > 1e-5:
		if rig.track_l_mm != null:
			update_track_mm(rig.track_l_mm, rig.track_l_x, rig.left_travel)
		if rig.track_r_mm != null:
			update_track_mm(rig.track_r_mm, rig.track_r_x, rig.right_travel)
	var speed := dist / delta
	var accel := clampf((speed - rig.prev_speed) / delta, -20.0, 20.0)
	rig.prev_speed = speed
	var lat_accel := clampf(speed * (turned / delta), -20.0, 20.0)
	var move_factor := clampf(absf(speed) / 4.0, 0.0, 1.0)
	var tread_heave := sin(rig.travelled * 7.5) * 0.008 * move_factor
	var clunk := sin(rig.travelled * 17.0 + rig.phase) * 0.0035 * move_factor
	var engine_hum := (0.0016 + 0.0022 * clampf(absf(speed) / 8.0, 0.0, 1.0)) * sin(_time * 24.0 + rig.phase)
	var rumble := engine_hum + tread_heave + clunk
	_step_chassis(rig, accel, lat_accel, delta, 68.0, 8.8, 0.0024, 0.0032, 0.052, 0.042, rumble, 0.48)
	_apply_chassis(rig)


func _step_chassis(rig: Rig, forward_accel: float, lat_accel: float, delta: float,
		stiffness: float, damping: float, pitch_gain: float, roll_gain: float,
		max_pitch: float, max_roll: float, heave: float, pivot_y: float) -> void:
	var res: Array = _ensure_native().vehicle_step_chassis(forward_accel, lat_accel, delta,
		stiffness, damping, pitch_gain * rig.pitch_scale, roll_gain * rig.roll_scale,
		max_pitch * rig.pitch_scale, max_roll * rig.roll_scale, heave * rig.heave_scale, pivot_y,
		rig.pitch, rig.pitch_vel, rig.roll, rig.roll_vel)
	rig.pitch = float(res[0])
	rig.pitch_vel = float(res[1])
	rig.roll = float(res[2])
	rig.roll_vel = float(res[3])
	rig.chassis_xf = res[4] as Transform3D


func _apply_chassis(rig: Rig) -> void:
	if rig.body != null and is_instance_valid(rig.body):
		rig.body.transform = rig.chassis_xf
	for pair in rig.parts.get("headlight", []):
		# A model pack change frees the old headlight meshes before the rig is rebuilt: skip those.
		if is_instance_valid(pair[0]):
			(pair[0] as MeshInstance3D).transform = rig.chassis_xf


func _attach_tank_tracks(rig: Rig) -> void:
	for key in ["tread_l", "tread_r"]:
		for pair in rig.parts.get(key, []):
			var mi: MeshInstance3D = pair[0]
			var part: ModelLibrary.AnimPart = pair[1]
			var mmi := build_track_mm(part)
			if mmi == null:
				continue  # Keep a custom mesh visible when no standard top cleat fits.
			mi.visible = false
			mmi.name = "TrackCleatsL" if key == "tread_l" else "TrackCleatsR"
			rig.node.add_child(mmi)
			if key == "tread_l":
				rig.track_l_mm = mmi
				rig.track_l_x = part.pivot.origin.x
			else:
				rig.track_r_mm = mmi
				rig.track_r_x = part.pivot.origin.x


static func track_perimeter() -> float:
	return _ensure_static_native().track_perimeter()


## Returns Vector3(blender_y_north, blender_z_up, normal_angle_rad) along the CW closed loop.
static func track_sample(s: float) -> Vector3:
	return _ensure_static_native().track_sample(s)


static func extract_top_cleat(part: ModelLibrary.AnimPart) -> ArrayMesh:
	if part == null or part.mesh == null:
		return null
	if _cleat_cache.has(part.mesh):
		return _cleat_cache[part.mesh]
	var out := ArrayMesh.new()
	var origin_shift := Vector3(part.pivot.origin.x, TANK_CLEAT_TOP_Z, -TANK_CLEAT_START_Y)
	for s in part.mesh.get_surface_count():
		var arrays := ModelLibrary.ModelLods.arrays_of(part.mesh, s)
		if arrays.size() <= Mesh.ARRAY_VERTEX or arrays[Mesh.ARRAY_VERTEX] == null:
			continue
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if verts.is_empty():
			continue
		var src_idx_var: Variant = arrays[Mesh.ARRAY_INDEX]
		var kept_order: Array[int] = []
		var remap := {}
		var new_idx := PackedInt32Array()
		var tri_indices: PackedInt32Array
		if src_idx_var is PackedInt32Array and not (src_idx_var as PackedInt32Array).is_empty():
			tri_indices = src_idx_var
		else:
			tri_indices = PackedInt32Array()
			tri_indices.resize(verts.size())
			for v_i in verts.size():
				tri_indices[v_i] = v_i
		var j := 0
		while j + 2 < tri_indices.size():
			var i0 := tri_indices[j]
			var i1 := tri_indices[j + 1]
			var i2 := tri_indices[j + 2]
			j += 3
			var c := (verts[i0] + verts[i1] + verts[i2]) / 3.0
			if absf(c.z - (-TANK_CLEAT_START_Y)) < 0.095 and c.y > 0.58:
				for old_i in [i0, i1, i2]:
					if not remap.has(old_i):
						remap[old_i] = kept_order.size()
						kept_order.append(old_i)
					new_idx.append(int(remap[old_i]))
		if new_idx.is_empty():
			continue
		var new_arrays: Array = []
		new_arrays.resize(Mesh.ARRAY_MAX)
		var v_count := verts.size()
		var kept_count := kept_order.size()
		for k in Mesh.ARRAY_MAX:
			if k == Mesh.ARRAY_INDEX:
				new_arrays[k] = new_idx
				continue
			var src_var: Variant = arrays[k]
			if src_var == null:
				continue
			var total: int = src_var.size()
			if total == 0 or total % v_count != 0:
				continue
			var stride: int = total / v_count
			var dst: Variant = src_var.duplicate()
			dst.resize(kept_count * stride)
			if k == Mesh.ARRAY_VERTEX and stride == 1:
				var dst_v: PackedVector3Array = dst
				for ni in kept_count:
					dst_v[ni] = verts[kept_order[ni]] - origin_shift
				new_arrays[k] = dst_v
			else:
				for ni in kept_count:
					var oi := kept_order[ni]
					for el in stride:
						dst[ni * stride + el] = src_var[oi * stride + el]
				new_arrays[k] = dst
		var fmt := int(part.mesh.surface_get_format(s))
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, new_arrays, [], {},
			fmt & ModelLibrary.ModelLods.CUSTOM_FORMATS)
		var surf_idx := out.get_surface_count() - 1
		out.surface_set_material(surf_idx, part.mesh.surface_get_material(s))
		out.surface_set_name(surf_idx, part.mesh.surface_get_name(s))
	_cleat_cache[part.mesh] = out
	return out


static func build_track_mm(part: ModelLibrary.AnimPart) -> MultiMeshInstance3D:
	var cleat := extract_top_cleat(part)
	if cleat == null or cleat.get_surface_count() == 0:
		return null
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = cleat
	mm.instance_count = TANK_CLEATS
	if not part.animation.is_empty():
		var drive := Vector2(float(part.animation.get("speed", 1.0)), float(part.animation.get("phase", 0.0)))
		mm.set_meta(&"f3d_track_drive", Vector2.ZERO if part.animation.get("mode") == "still" else drive)
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.set_instance_shader_parameter("f3d_glow", 0.0)
	var track_x := part.pivot.origin.x
	mmi.custom_aabb = AABB(Vector3(track_x - 0.35, -0.05, -1.65), Vector3(0.7, 0.85, 3.15))
	update_track_mm(mmi, track_x, 0.0)
	return mmi


static func update_track_mm(mmi: MultiMeshInstance3D, track_x: float, travel: float) -> void:
	if mmi == null or mmi.multimesh == null:
		return
	var mm := mmi.multimesh
	var origin0: Vector3 = _ensure_static_native().track_pack_mm(mm, track_x, travel, mm.instance_count)
	mmi.set_meta("travel", travel)
	mmi.set_meta("cleat0_origin", origin0)
