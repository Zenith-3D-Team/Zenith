extends Node3D
## Space Age's travel in 3D: a rocket leaving its silo, cargo pods coming down and going up, and
## asteroid chunks drifting past a platform.
##
## Rockets, as Factorio's silo does it (its prototypes' timings and sprites, from the player's
## install): the silo says where its rocket is (`st`, 2 to 5): the red lights blink and the doors
## open (anim.gd), the rocket rises RISE_DEPTH up the shaft and waits with its nose in the hatch.
## On `rk` (a launch was ordered, ui_model.rocket_launched) the engines start, shaking it, their
## light and steam coming up through the hatch, and at LIFT_AFTER it climbs at the game's pace out
## of the shaft, on the volumetric plume (rocket_vfx.gd), with fire-lit billowing smoke, sparks,
## and rim blast wash (`--rocket-vfx=old` restores legacy sprite cards).
## The rocket mover the mod sends for that silo (rocket-silo-rocket) is hidden meanwhile, so it
## isn't drawn twice. When the character rides that rocket, ride.gd drives it instead (drive()):
## its height comes from the game's own flight.
## Cargo pods: the movers layer draws them where the mod puts them on the ground; this lifts them:
## a pod descending (`cp` state) drops from DESCENT_HEIGHT to the ground over DESCENT_TIME with a
## braking flame, one ascending rises away.
## Asteroid chunks (`ach`): one MultiMesh per chunk kind, each chunk moved on by its velocity
## between messages; one an asteroid collector holds is left to collectors.gd.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
const RocketVfx := preload("res://scripts/world/rocket_vfx.gd")

const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")

static var _shared_native: Variant = null

## A rocket silo's `st`, past 0 (idle) and 1 (building a rocket): movers.lua's silo_phase.
const SILO_OPENING := 2
const SILO_RISING := 3
const SILO_UP := 4
const SILO_CLOSING := 5
## From Factorio's prototypes: door_opening_speed, rising_speed, engine_starting_speed,
## light_blinking_speed.
const DOOR_TIME := 4.25
const RISE_TIME := 7.0
const ENGINE_START := 5.5
const BLINK_TIME := 3.0
## How much further down the rocket is until it rises: its nose under the shut doors.
const RISE_DEPTH := 7.0
const RISE_DEPTH_3D := 10.5
const ELEVATOR_RETURN_TIME := 3.5
const CLAMP_ENGAGE_TIME := 1.1
const CLAMP_RELEASE_TIME := 0.55
## Seconds after the launch order: the engines start, and the rocket lets go (a pod's
## awaiting_launch took about 8 s in 2.1.23: the engine's start and the arms drawing back).
const IGNITE_AFTER := 0.8
const LIFT_AFTER := 8.0
## Its climb after that, fitted to 2.1.23's (7 tiles by 5 s, 200 by 20 s).
const CLIMB_SCALE := 0.143
const CLIMB_POWER := 2.42
const FLIGHT_HEIGHT := 320.0    # then the rocket is gone
## effects_fade_in_start_distance and _end_distance: how far it has climbed as the smoke comes in.
const SMOKE_FROM := 4.5
const SMOKE_FULL := 7.5
const SMOKE_TINT := Color(0.8, 0.8, 1.0, 0.8)
const SMOKE_FPS := 30.0         # animation_speed 0.5
## How far above the rocket's base (its nozzle) the smoke columns start, wrapping its tail.
const SMOKE_TOP := 1.5
const JET_FPS := 30.0
## Round the hatch: x, the column's width, z (rocket_smoke_top1-3 and bottom1-2's places).
const SMOKE_COLUMNS := [Vector3(-2.1, 3.6, -1.3), Vector3(0.5, 3.6, -2.0), Vector3(1.5, 3.6, -1.5), Vector3(-2.2, 3.6, 1.2), Vector3(1.9, 3.6, 1.3)]
## Factorio's red lights round the hole (red_lights_back and _front_sprites), turned to lie round it.
const RED_LIGHTS := [Vector2(1.5, -3.0), Vector2(2.7, -2.0), Vector2(3.3, 0.0), Vector2(-3.3, 0.0), Vector2(-2.7, -2.0), Vector2(-1.5, -3.0),
	Vector2(2.7, 2.0), Vector2(1.5, 3.0), Vector2(0.0, 3.4), Vector2(-1.5, 3.0), Vector2(-2.7, 2.0)]
const RED_LIGHT_HEIGHT := 1.0
## The red blinking beacons round the launch pad in the 3D launch VFX: off (owner); `--silo-red-lights=on` shows
## them again (the pit's own glow and the legacy `--rocket-vfx=old` cards are unchanged).
static var red_lights := Switches.has("--silo-red-lights=on")
## --silo-shaft-skip=off: every watched silo's shaft (rocket_vfx.gd update_shaft: shader values, elevator, clamp arms)
## set every frame, as before; on, only when one of its values changed.
static var silo_shaft_skip := Switches.on("--silo-shaft-skip")
## Shaft updates made (tests).
var shaft_updates := 0
## The shaft's picture lies this high, under the doors, and this wide.
const SHAFT_HEIGHT := 0.06
const SHAFT_WIDTH := 6.4
## How high the engines' light shows while they are down the shaft.
const HATCH_GLOW_HEIGHT := 0.9
## A rocket whose base is this high is out of the shaft: the doors may close.
const CLEAR_OF_SHAFT := 2.0
const HELD_LIFE := 1.0e6
const DESCENT_HEIGHT := 45.0
const DESCENT_TIME := 3.5
const ASCENT_ACCELERATION := 9.0
## A rocket or pod this near a silo's centre is in that silo.
const SILO_REACH := 6.0
const CHUNK_SCALE := 0.45
const CHUNK_HEIGHT := 0.6
const CHUNK_AXIS := Vector3(0.3, 1.0, 0.2)
static var separate_debris := not Switches.has("--space-debris=old")
static var _chunk_names := {}
static var _chunk_revision := -1
## A chunk within this many tiles of where one of its kind was drawn is the same chunk, moved on.
const MATCH_DISTANCE := 1.0
## How fast the gap between a chunk's drawn and sent place closes (per second).
const CHUNK_SETTLE := 6.0
const WIND := Vector3(0.45, 0.0, 0.15)
const PAD := "rocket-silo"
const CARGO := "rocket-silo-rocket"

## One resolved profile per active silo family, independent of GLB load order.
## Arrays follow EnvironmentNative::rkt_step_launch and ::rkt_step_silo.
class LaunchProfile:
	var generation := ModelLibrary.layout_generation
	var version := ModelLibrary.ModelPacks.version
	var enhanced := ModelLibrary.rocket_vfx_enhanced
	var overrides: Dictionary
	var sink: float
	var depth: float
	var door_time: float
	var rise_time: float
	var clearance: float
	var smoke: float
	var plume: float
	var launch: PackedFloat64Array
	var silo: PackedFloat64Array
	var rig: RocketVfx.ShaftRig
	var pad := PAD
	var cargo := CARGO
	var mesh: Mesh
	var resolved := false

	func _init(values: Dictionary, pack := "") -> void:
		if pack != "":
			pad += "@" + pack
			if not ModelLibrary.ModelPacks.find_in(pack, CARGO).is_empty():
				cargo += "@" + pack
				ModelLibrary.ready(cargo)
		_configure(values)

	func _configure(values: Dictionary) -> void:
		overrides = values
		# A launch may explicitly set the offset. Otherwise it belongs to the
		# vehicle mesh, even for a pad from another pack or with motion disabled.
		sink = Visuals.ROCKET_SINK
		if values.has("sink"):
			sink = float(values["sink"])
		elif ModelLibrary.ModelPacks.is_ready():
			var owner := ModelLibrary.ModelPacks.pack_of(ModelLibrary.source_of(cargo))
			sink = float(owner.get("info", {}).get("rocket_sink", sink))
		depth = float(values.get("rise_depth", RISE_DEPTH_3D if enhanced else RISE_DEPTH))
		door_time = float(values.get("door_time", DOOR_TIME))
		rise_time = float(values.get("rise_time", RISE_TIME))
		clearance = float(values.get("clearance", CLEAR_OF_SHAFT))
		smoke = float(values.get("smoke_intensity", 1.0))
		plume = float(values.get("plume_scale", 1.0))
		launch = PackedFloat64Array([sink, values.get("ignite_after", IGNITE_AFTER),
			values.get("engine_start", ENGINE_START), values.get("lift_after", LIFT_AFTER),
			values.get("climb_scale", CLIMB_SCALE), values.get("climb_power", CLIMB_POWER),
			HATCH_GLOW_HEIGHT, 1.0 if enhanced else 0.0, values.get("shake_scale", 1.0)])
		silo = PackedFloat64Array([door_time, rise_time, values.get("blink_time", BLINK_TIME),
			values.get("elevator_return_time", ELEVATOR_RETURN_TIME),
			values.get("clamp_engage_time", CLAMP_ENGAGE_TIME),
			values.get("clamp_release_time", CLAMP_RELEASE_TIME), float(SILO_OPENING)])
		if enhanced:
			rig = RocketVfx.ShaftRig.new(values, sink, depth)

	func load_rocket() -> Mesh:
		if not resolved and ModelLibrary.ready(cargo):
			mesh = ModelLibrary.mesh_for(cargo)
			if mesh == null and cargo != CARGO:
				cargo = CARGO
				_configure(overrides)
				return load_rocket()
			resolved = true
			if cargo != CARGO:
				Creatures.mark_rigid(mesh)
		return mesh


## A mover belongs to movers.gd. Keep its normal children so a per-building
## pack change can restore them without rebuilding the mover or its records.
class HeldRocket:
	var owner: Node3D
	var proxy: MeshInstance3D
	var hidden: Array[MeshInstance3D] = []
	var previous: Mesh

	func _init(node: Node3D) -> void:
		owner = node
		if node is MeshInstance3D:
			proxy = node
			previous = node.mesh
		else:
			for child in node.get_children():
				if child is MeshInstance3D and child.visible:
					child.hide()
					hidden.append(child)
			proxy = MeshInstance3D.new()
			node.add_child(proxy)

	func restore() -> void:
		if not is_instance_valid(owner):
			return
		if proxy == owner:
			proxy.mesh = previous
		else:
			proxy.queue_free()
			for child in hidden:
				if is_instance_valid(child):
					child.show()


static var _profile: LaunchProfile
var _applied: LaunchProfile
var _pack_profiles := {}  # pack ID -> LaunchProfile, cleared when source selection changes
var _sites := {}  # only units with per-building overrides
var _held_models := {}  # mover unit -> HeldRocket


static func launch_profile() -> LaunchProfile:
	if _profile == null or _profile.generation != ModelLibrary.layout_generation \
			or _profile.version != ModelLibrary.ModelPacks.version or _profile.enhanced != ModelLibrary.rocket_vfx_enhanced:
		var values := {}
		if ModelLibrary.ModelPacks.is_ready():
			values = ModelLibrary.animation_profile(PAD).get("launch", {})
		_profile = LaunchProfile.new(values)
		Visuals.rocket_sink = _profile.sink  # movers joining before their first silo update
	return _profile


var movers  # movers.gd
## The surface the world shows (main.gd sets it on `surface`): launches elsewhere aren't drawn here
## (H1: a launch on Nauvis drew a rocket at its silo's place on the platform being watched).
var surface := ""
## Where each of the game's own rockets (rocket-silo-rocket movers) was first seen.
var _rocket_start := {}
## Each rocket: whether a silo stands under it, and when to look again (msec).
var _rocket_silo := {}
var _rocket_hidden := {}  # rockets this file hid for standing off a silo
var model   # ui_model.gd
var fx      # fx.gd: its sprites and sounds; set by main.gd
## The cargo pod the character rides in (ride.gd draws it), left alone here.
var ridden := 0

var _launches: Array = []        # [{"node", "light", "at" (Vector2), "t", "cards", "plume"}]
var _silos := {}                 # silo unit -> {"at", "phase", "since", "keep", "glow", "ember", "shock", "steam_t", "cards"}
var _pods := {}                  # unit -> {"state", "t"}
var _chunk_meshes := {}          # chunk name -> MultiMeshInstance3D
var _chunks_msec := 0            # when the chunks drawn now were sent (Time.get_ticks_msec)
var _vfx: RocketVfx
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
	# Asked for now, read on a worker thread: made here at a launch it took 36-48 ms in that frame
	# on the owner's save (its silos launch on their own).
	ModelLibrary.ready("rocket-silo-rocket")
	_ensure_vfx()
	if model != null:
		model.rocket_launched.connect(_on_launch)
		model.asteroid_chunks_changed.connect(_on_chunks)


func _ensure_vfx() -> RocketVfx:
	var profile := launch_profile()
	if _applied != profile:
		_pack_profiles.clear()
		_sites.clear()
		_applied = profile
	if not ModelLibrary.rocket_vfx_enhanced:
		return null
	if _vfx == null:
		_vfx = RocketVfx.new()
		_vfx.name = "RocketVfx"
		add_child(_vfx)
	return _vfx


func _site_profile(unit: int) -> LaunchProfile:
	return _sites.get(unit, _applied) if _applied != null else launch_profile()


func _choose_site(unit: int, entities: Dictionary) -> LaunchProfile:
	var rec: Variant = entities.get(unit)
	if rec != null and rec.extra.has(ModelLibrary.PACK_KEY):
		var pack := ModelLibrary.entity_pack(rec.extra)
		if not pack.is_empty() and ModelLibrary.ModelPacks.is_ready():
			if not _pack_profiles.has(pack):
				var profile := ModelLibrary.animation_profile(PAD + "@" + pack)
				_pack_profiles[pack] = LaunchProfile.new(profile.get("launch", {}), pack)
			_sites[unit] = _pack_profiles[pack]
			return _sites[unit]
	return _applied


func profile_at(at: Vector2) -> LaunchProfile:
	var l := _launch_at(at)
	if not l.is_empty():
		return l.profile
	if not _sites.is_empty() and movers != null and movers.world != null:
		return _site_profile(int(movers.world.unit_near(PAD, at, SILO_REACH)))
	return launch_profile()


func reset() -> void:
	for l in _launches:
		_drop_cards(l["cards"])
		(l["light"] as Node).queue_free()
		(l["node"] as Node3D).queue_free()
	_launches.clear()
	for s: Dictionary in _silos.values():
		_drop_cards(s["cards"])
	_silos.clear()
	_pods.clear()
	_rocket_start.clear()
	_rocket_hidden.clear()
	for held: HeldRocket in _held_models.values():
		held.restore()
	_held_models.clear()
	_sites.clear()
	if _vfx != null:
		_vfx.reset()
	for mm in _chunk_meshes.values():
		(mm as MultiMeshInstance3D).multimesh.visible_instance_count = 0


## Where the rockets climbing now are drawn (add-ons' api.world.rockets()).
func launch_positions() -> Array:
	var out: Array = []
	for l: Dictionary in _launches:
		var n = l.get("node")
		if n is Node3D and is_instance_valid(n) and (n as Node3D).is_inside_tree():
			out.append((n as Node3D).global_position)
	return out


## The ridden rocket at `at` (silo, tiles): `height` above the silo (tiles) and how far its engine
## has lit (0 to 1), from the game's flight (ride.gd). Starts the launch if `rk` hasn't yet. False
## while there is no silo there to start it from: a save loading mid-ride sends the ride before the
## silo's chunk (the last launch in the list was read, an index error with none, or another silo's
## launch driven); ride.gd asks again each frame, and the rocket comes once the silo has.
func drive(at: Vector2, height: float, ignition: float) -> bool:
	var l := _launch_at(at)
	if l.is_empty():
		l = _start_launch(at, "")
		if l.is_empty():
			return false
	l["driven"] = true
	l["h"] = height
	l["ign"] = ignition
	l["seen"] = 0.0
	return true


func _launch_at(at: Vector2) -> Dictionary:
	# A previous flight may still be visible high above a freshly loaded silo.
	for i in range(_launches.size() - 1, -1, -1):
		var l: Dictionary = _launches[i]
		if (l["at"] as Vector2).distance_to(at) < 3.0:
			return l
	return {}


func _hole_pos(at: Vector2, pad := PAD) -> Vector2:
	if not ModelLibrary.rocket_vfx_enhanced:
		return at
	var spec := ModelLibrary.silo_hole_spec(pad)
	return at + Vector2(spec.x, spec.y)


func _hole_radius(pad := PAD) -> float:
	return ModelLibrary.silo_hole_spec(pad).z


# --- rockets ----------------------------------------------------------------------------------

## How much of the engine's start is done `t` seconds after the launch was ordered, 0 to 1.
static func ignition_at(t: float, profile: LaunchProfile = null) -> float:
	var nat: Variant = _ensure_shared_native()
	var params := launch_profile().launch if profile == null else profile.launch
	return float(nat.rkt_ignition_at(t, params[1], params[2]))


## How far a rocket has climbed `t` seconds after it let go (tiles).
static func climb_at(t: float) -> float:
	var nat: Variant = _ensure_shared_native()
	var params := launch_profile().launch
	return float(nat.rkt_climb_at(t, params[4], params[5]))


## Whether a launch at `at` still has its base inside the shaft: the doors stay open for it, whatever
## the game says (Factorio draws the rocket clear of its silo sooner than a 17-tile model is).
func in_shaft(at: Vector2) -> bool:
	for l in _launches:
		if (l["at"] as Vector2).distance_to(at) < SILO_REACH and (l["node"] as Node3D).position.y < l.profile.clearance:
			return true
	return false


func _on_launch(silo: int, at: Vector2, launch_surface: String) -> void:
	_start_launch(at, launch_surface, silo)


## A launch out of the silo at `at`, or {} when it isn't drawn here.
func _start_launch(at: Vector2, launch_surface: String, unit := 0) -> Dictionary:
	if surface != "" and launch_surface != "" and launch_surface != surface:
		return {}
	# Only out of a silo the world has: `rk` comes for every silo the force has, wherever it stands.
	if movers != null and movers.world != null and not movers.world.has_near("rocket-silo", at, SILO_REACH):
		return {}
	# The rider can create the flight before the matching launch event arrives.
	var active := _launch_at(at)
	if not active.is_empty() and (unit == 0 or active.unit == 0 or unit == active.unit):
		if active.get("driven", false) or (active.node as Node3D).position.y < active.profile.clearance:
			return active
	var vfx := _ensure_vfx()
	if movers != null and movers.world != null:
		if unit == 0:
			unit = int(movers.world.unit_near(PAD, at, SILO_REACH))
		var entities: Variant = movers.world.get("entities")
		if entities is Dictionary:
			_sites.erase(unit)
			_choose_site(unit, entities)
	var profile := _site_profile(unit)
	var hole := _hole_pos(at, profile.pad)
	# A launch packet can overtake the last few frames of the elevator.
	var site: Dictionary = _silos.get(unit, {})
	var start_lift := 1.0
	if profile.enhanced and int(site.get("phase", 0)) in [SILO_RISING, SILO_UP]:
		start_lift = float(site.lift)
	var root := Node3D.new()
	root.position = Vector3(hole.x, -profile.sink - profile.depth * (1.0 - start_lift), hole.y)
	var body := MeshInstance3D.new()
	body.mesh = profile.load_rocket()
	if body.mesh == null:  # no model (or not read yet): a white rocket of the right size
		var c := CylinderMesh.new()
		c.top_radius = 0.9
		c.bottom_radius = 1.0
		c.height = 12.0
		body.mesh = c
		# Its plain material isn't lifted onto an add-on's hills, as the model's is: lifted here.
		body.position.y = 6.0 + GroundHeight.at(hole.x, hole.y)
	root.add_child(body)
	var side_nozzles := ModelLibrary.rocket_side_nozzles(profile.cargo) if profile.mesh != null else []
	var plume: RocketVfx.PlumeRig = vfx.attach_plume(root, side_nozzles, profile.plume) if vfx != null else null
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.68, 0.32)
	light.omni_range = 46.0 if vfx != null else 30.0
	light.light_energy = 0.0
	add_child(root)
	add_child(light)
	var l := {"node": root, "light": light, "plume": plume, "at": at, "t": 0.0, "cards": {},
		"unit": unit, "profile": profile, "bound": profile if profile.resolved else null,
		"steam": 0.0, "billow": 0.0, "trail": 0.0, "sparks": 0.0, "clamps": false, "lifted": false,
		"ground": 0.0, "hills": -1, "side_nozzles": side_nozzles, "side_fumes": 0.0, "side_idx": 0}
	if start_lift < 1.0:
		l["start_lift"] = start_lift
	_launches.append(l)
	# Immediately replace the waiting model. _hide_flying_rockets maintains
	# visibility for all flights together on subsequent frames.
	_hide_rocket_mover(at)
	_sound("base/sound/silo-clamps-off", at, 0.8)
	return l


## A launch can precede an asynchronous model load. Keep rendering its current
## mesh until the replacement and its nozzle anchors can switch together.
func _refresh_rocket(l: Dictionary, profile: LaunchProfile, vfx: RocketVfx) -> void:
	var mesh := profile.load_rocket()
	if not profile.resolved:
		return
	l.bound = profile
	if mesh == null:
		return
	var root: Node3D = l.node
	var body := root.get_child(0) as MeshInstance3D
	body.mesh = mesh
	body.position.y = 0.0
	l.side_nozzles = ModelLibrary.rocket_side_nozzles(profile.cargo)
	if vfx != null:
		if l.plume != null:
			l.plume.root.hide()
			l.plume.root.queue_free()
		l.plume = vfx.attach_plume(root, l.side_nozzles, profile.plume)


## The add-on's hills under a launch's silo (ground_height.gd): the rocket's model and the launch's
## cards are lifted onto them in their shaders, the engines' light is placed here. Read when the
## launch starts and again only when the hills change.
func _ground(l: Dictionary) -> float:
	if int(l["hills"]) != GroundHeight.version():
		var at: Vector2 = l["at"]
		l["hills"] = GroundHeight.version()
		l["ground"] = GroundHeight.at(at.x, at.y)
	return float(l["ground"])


## A card held in place by its launch or silo: it lives until kill(), moved and faded here each frame.
func _held(cards: Dictionary, key: String, sheet: String, pos: Vector3, width: float, alpha: float, color := Color.WHITE, fps := 15.0) -> void:
	var sprites: Node = _sprites()
	if sprites == null:
		return
	var c = cards.get(key)
	if c == null:
		c = sprites.call("emit", sheet, pos, width, HELD_LIFE, color)
		if c == null:
			return
		c.fps = fps
		cards[key] = c
	c.pos = pos
	c.size0 = width
	c.size1 = width
	c.color.a = color.a * alpha


func _drop_cards(cards: Dictionary) -> void:
	var sprites: Node = fx.get("sprites") if fx != null else null
	if sprites != null:
		for c in cards.values():
			sprites.call("kill", c)
	cards.clear()


func _sprites() -> Node:
	if fx == null or not FxSettings.effects_enabled:
		return null
	return fx.get("sprites")


func _sound(prefix: String, at: Vector2, volume: float, reach := 3.0) -> void:
	var sfx = fx.get("sfx") if fx != null else null
	if sfx == null:
		return
	var file := SoundBank.pick(prefix)
	if file != "":
		sfx.call("play_at", file, Vector3(at.x, 1.0, at.y), volume, 0.0, reach)


func _update_launches(delta: float) -> void:
	var done: Array = []
	var vfx := _ensure_vfx()
	var nat: Variant = _ensure_native()
	for l in _launches:
		var t_prev := float(l["t"])
		var t := t_prev + delta
		l["t"] = t
		var root: Node3D = l["node"]
		var light: OmniLight3D = l["light"]
		var at: Vector2 = l["at"]
		var profile := _site_profile(int(l.unit))
		if l.profile != profile:
			l.profile = profile
		if l.bound != profile:
			_refresh_rocket(l, profile, vfx)
		var hole := _hole_pos(at, profile.pad)
		var driven := bool(l.get("driven", false))
		if driven:
			l["seen"] = float(l["seen"]) + delta
		var res: PackedFloat64Array = nat.rkt_step_launch(
			t_prev, delta, driven, float(l.get("h", 0.0)), float(l.get("ign", 0.0)), profile.launch)
		var ignition: float = float(res[0])
		var climbed: float = float(res[1])
		var y: float = float(res[2])
		var sx: float = float(res[3])
		var sz: float = float(res[4])
		var flicker: float = float(res[5])
		var glow_y: float = float(res[6])
		var far: float = float(res[7])
		var energy: float = float(res[8])
		var shaft_heat: float = float(res[9])
		var silo := _silo_at(at)
		var previous := root.position
		if vfx != null:
			if l.has("start_lift"):
				# Finish the handoff before liftoff. A ridden flight owns its height.
				var start := float(l.start_lift)
				var duration := minf(profile.launch[3], profile.rise_time * (1.0 - start))
				var progress := 1.0 if driven or duration <= 0.0 else smoothstep(0.0, duration, t)
				var lift := lerpf(start, 1.0, progress)
				y -= profile.depth * (1.0 - lift)
				if not silo.is_empty():
					silo["launch_lift"] = lift
				if progress >= 1.0:
					l.erase("start_lift")
			var released := smoothstep(0.0, maxf(0.001, profile.silo[5]), t)
			sx *= released
			sz *= released
			ignition = smoothstep(0.0, 1.0, ignition)
			shaft_heat = ignition * (1.0 - smoothstep(0.0, 48.0, climbed))
			energy = lerpf(8.0, 14.0, smoothstep(0.0, 1.6, climbed)) * ignition * far * flicker
			light.light_color = Color(1.0, 0.42, 0.13).lerp(Color(1.0, 0.76, 0.48), ignition)
		root.position = Vector3(hole.x + sx, y, hole.y + sz)
		(root.get_child(0) as MeshInstance3D).set_instance_shader_parameter("f3d_glow", ignition)  # rocket-static-emission
		# Until the engines are out of the shaft their light comes up through the hatch.
		light.position = Vector3(root.position.x, glow_y + _ground(l), root.position.z)
		light.light_energy = energy
		var cards: Dictionary = l["cards"]
		if vfx != null:
			var plume: RocketVfx.PlumeRig = l.get("plume")
			vfx.update_plume(plume, ignition, climbed, flicker, profile.plume, t)
			_held(cards, "glare", "rocket-glare", Vector3(root.position.x, glow_y, root.position.z), lerpf(8.0, 14.0, ignition), 0.42 * ignition * far * flicker)
			_exhaust_vfx(vfx, l, delta, hole, previous, ignition, climbed)
			if not RocketVfx.launch_cloud:
				_smoke_columns(cards, hole, root.position.y, climbed, profile.smoke)
		else:
			_held(cards, "jet", "rocket-jet", Vector3(at.x, y - 2.6 * profile.plume, at.y),
				(6.5 + clampf(climbed / 20.0, 0.0, 2.5)) * profile.plume,
				ignition * flicker if profile.plume > 0.0 else 0.0, Color.WHITE, JET_FPS)
			_held(cards, "glare", "rocket-glare", Vector3(at.x, glow_y, at.y), 15.0, 0.75 * ignition * far * flicker)
			_smoke_columns(cards, at, y, climbed, profile.smoke)
			_exhaust_legacy(l, delta * profile.smoke, at, y, ignition, climbed)
		if not silo.is_empty():
			silo["glow"] = shaft_heat
			silo["ember"] = maxf(float(silo.get("ember", 0.0)), shaft_heat * 0.9)
			silo["keep"] = profile.door_time + 0.5
			if vfx != null and not bool(l.get("lifted", false)) and climbed > 0.05:
				l["lifted"] = true
				silo["shock"] = 0.01
				_liftoff_surge(vfx, hole, y, profile)
		if not bool(l.get("roared", false)) and ignition > 0.4:
			l["roared"] = true
			_sound("base/sound/entity/silo-rocket-takeoff/silo-rocket", at, 1.0, 6.0)  # audible_distance_modifier
		# A driven rocket goes when the ride stops driving it (the pod changed surface).
		if (driven and float(l["seen"]) > 1.5) or (not driven and climbed >= FLIGHT_HEIGHT):
			done.append(l)
	for l in done:
		_drop_cards(l["cards"])
		(l["light"] as Node).queue_free()
		(l["node"] as Node3D).queue_free()
		_launches.erase(l)


## Pad effects stay at the shaft, while airborne exhaust follows the moving bells.
func _exhaust_vfx(vfx: RocketVfx, l: Dictionary, delta: float, hole: Vector2, previous: Vector3, ignition: float, climbed: float) -> void:
	if not FxSettings.effects_enabled:
		return
	var t: float = l["t"]
	var profile: LaunchProfile = l.profile
	var engine := (l.node as Node3D).position
	var y := engine.y
	var smoke_step := delta * profile.smoke if RocketVfx.launch_cloud else 0.0
	# Vent at the pivots as the hold-down arms swing away.
	if not bool(l.clamps) and t >= profile.silo[5] * 0.45:
		l["clamps"] = true
		var r := _hole_radius(profile.pad)
		var count := roundi(14 * profile.smoke) if profile.rig.count > 0 and RocketVfx.launch_cloud else 0
		for k in count:
			var pivot := profile.rig.arm_position(k % profile.rig.count, r)
			var dir := Vector2(pivot.x, pivot.z).normalized().rotated(randf_range(-0.18, 0.18))
			vfx.emit_smoke(
				Vector3(hole.x + pivot.x, 0.55, hole.y + pivot.z),
				Vector3(dir.x, 0.45, dir.y) * randf_range(4.0, 7.0),
				randf_range(0.6, 1.1), randf_range(2.4, 3.8), randf_range(1.3, 2.2),
				Color(0.92, 0.94, 0.98, 0.55), 0.0, 1.3, 0.9, 0.5)
	if ignition <= 0.04:
		return
	# Act 3b: Igniter & engine spark eruption from the shaft and climbing nozzle.
	if y < 90.0:
		var spark_rate := 55.0 * ignition if y < 8.0 else 32.0 * ignition
		l["sparks"] = float(l["sparks"]) + delta * spark_rate
		while float(l["sparks"]) >= 1.0:
			l["sparks"] = float(l["sparks"]) - 1.0
			var ang := randf() * TAU
			var dir := Vector2.from_angle(ang)
			var in_pit := y < 2.0
			var spawn := Vector3(hole.x, 0.35, hole.y) if in_pit else engine + Vector3.DOWN * 0.6
			spawn += Vector3(dir.x, 0.0, dir.y) * (randf_range(1.8, 2.3) if in_pit else randf_range(0.2, 0.75))
			var spd := randf_range(7.0, 19.0)
			var vy := randf_range(9.0, 21.0) if in_pit else randf_range(-16.0, -4.0)
			var col := Color(1.0, randf_range(0.55, 0.92), randf_range(0.15, 0.45), 1.0)
			vfx.emit_spark(spawn, Vector3(dir.x * spd, vy, dir.y * spd), randf_range(0.45, 1.1), col, randf_range(0.12, 0.22), 0.65)
	# Act 3c: Pre-liftoff steam + fire-lit shaft exhaust pushing out of the hatch.
	if y < 0.0:
		var r := _hole_radius(profile.pad)
		l["steam"] = float(l["steam"]) + smoke_step * 28.0 * ignition * (1.0 - smoothstep(-6.0, 0.0, y))
		while float(l["steam"]) >= 1.0:
			l["steam"] = float(l["steam"]) - 1.0
			var dir := Vector2.from_angle(randf() * TAU)
			var off := dir * r * randf_range(0.8, 0.98)
			var heat := clampf((ignition - 0.2) * 1.1, 0.0, 0.95)
			vfx.emit_smoke(
				Vector3(hole.x + off.x, 0.45, hole.y + off.y),
				Vector3(dir.x * 5.5, randf_range(1.8, 4.2), dir.y * 5.5) + WIND,
				randf_range(1.0, 1.6), randf_range(3.8, 6.5), randf_range(2.0, 3.2),
				Color(0.84, 0.82, 0.80, 0.55), heat, 0.9, 0.8, 0.6)
	# The exhaust spreads across the pad, then loses contact as the rocket clears it.
	if y > -10.0 and y < 38.0:
		var billow_rate := 56.0 * ignition * smoothstep(-10.0, 0.0, y) * (1.0 - smoothstep(8.0, 38.0, y))
		l["billow"] = float(l["billow"]) + smoke_step * billow_rate
		while float(l["billow"]) >= 1.0:
			l["billow"] = float(l["billow"]) - 1.0
			var dir := Vector2.from_angle(randf() * TAU)
			var speed := randf_range(7.5, 19.5) * (0.65 + 0.35 * ignition)
			var heat := clampf(ignition * (1.0 - clampf((climbed - 15.0) / 45.0, 0.0, 1.0)), 0.15, 1.0)
			var tint := Color(0.68, 0.65, 0.62, 0.72)
			vfx.emit_smoke(
				Vector3(hole.x + dir.x * 2.1, 0.65, hole.y + dir.y * 2.1),
				Vector3(dir.x * speed, randf_range(0.6, 3.4), dir.y * speed) + WIND * 1.5,
				randf_range(1.8, 2.7), randf_range(6.5, 10.0), randf_range(3.0, 5.0),
				tint, heat, 1.35, 0.45, 0.5)
	# Act 4b: Towering ascending fire-lit smoke contrail behind the climbing rocket.
	if y > -1.0 and climbed < 220.0:
		# Distribute births along the travelled segment even on a slow frame.
		var births := smoke_step * 42.0 * ignition * (1.0 - smoothstep(150.0, 220.0, climbed))
		l["trail"] = float(l["trail"]) + births
		while float(l["trail"]) >= 1.0:
			l["trail"] = float(l["trail"]) - 1.0
			var source := engine.lerp(previous, float(l.trail) / births)
			var jitter := Vector2.from_angle(randf() * TAU) * randf_range(0.0, 1.1)
			var tail_y := maxf(source.y - randf_range(8.0, 13.0) * profile.plume, 0.6)
			var heat := clampf(0.95 - climbed / 190.0, 0.25, 0.95)
			vfx.emit_smoke(
				Vector3(source.x + jitter.x, tail_y, source.z + jitter.y),
				Vector3(jitter.x * 2.2, randf_range(-6.5, -2.5), jitter.y * 2.2) + WIND * 2.5,
				randf_range(2.0, 3.2), randf_range(7.5, 12.0), randf_range(5.5, 9.5),
				Color(0.82, 0.80, 0.78, 0.68), heat, 0.75, 0.35, 0.35)
	# Side jets follow each model's nozzle axis, including canted engines.
	var side_nozzles: Array = l.get("side_nozzles", [])
	if not side_nozzles.is_empty() and y > 0.2 and climbed < 170.0:
		var fade_alt := 1.0 - clampf((climbed - 105.0) / 65.0, 0.0, 1.0)
		var fume_rate := float(side_nozzles.size()) * 24.0 * ignition * fade_alt
		var births := smoke_step * fume_rate
		l["side_fumes"] = float(l.get("side_fumes", 0.0)) + births
		var idx := int(l.get("side_idx", 0))
		while float(l["side_fumes"]) >= 1.0:
			l["side_fumes"] = float(l["side_fumes"]) - 1.0
			var n: Dictionary = side_nozzles[idx % side_nozzles.size()]
			idx += 1
			var npos: Vector3 = n["pos"]
			var ndir: Vector3 = n["dir"]
			var spawn := engine.lerp(previous, float(l.side_fumes) / births) + npos + ndir * randf_range(1.6, 3.2)
			spawn.y = maxf(spawn.y, 0.35)
			var jet_spd := randf_range(9.0, 15.0) * (0.65 + 0.35 * ignition)
			var jvel := ndir * jet_spd + Vector3(randf_range(-1.4, 1.4), randf_range(-1.2, 0.8), randf_range(-1.4, 1.4)) + WIND * 2.0
			var heat := clampf((0.92 - climbed / 150.0) * ignition, 0.20, 0.95)
			vfx.emit_smoke(
				spawn, jvel,
				randf_range(0.55, 0.95), randf_range(2.6, 4.4), randf_range(1.0, 1.9),
				Color(0.88, 0.86, 0.84, 0.62), heat, 1.15, 0.25, 0.5)
			if y < 85.0 and randf() < 0.25:
				vfx.emit_spark(
					spawn, ndir * randf_range(18.0, 30.0) + Vector3(randf_range(-2.2, 2.2), randf_range(-1.5, 1.5), randf_range(-2.2, 2.2)),
					randf_range(0.35, 0.75), Color(1.0, randf_range(0.62, 0.94), randf_range(0.18, 0.45), 1.0),
					randf_range(0.10, 0.16), 0.75)
		l["side_idx"] = idx


func _liftoff_surge(vfx: RocketVfx, hole: Vector2, y: float, profile: LaunchProfile) -> void:
	if not FxSettings.effects_enabled:
		return
	var r := _hole_radius(profile.pad)
	var count := roundi(28 * profile.smoke) if RocketVfx.launch_cloud else 0
	for k in count:
		var ang := float(k) / count * TAU + randf_range(-0.08, 0.08)
		var dir := Vector2.from_angle(ang)
		var spd := randf_range(12.0, 22.0)
		vfx.emit_smoke(
			Vector3(hole.x + dir.x * r * 0.95, 0.7, hole.y + dir.y * r * 0.95),
			Vector3(dir.x * spd, randf_range(1.2, 4.2), dir.y * spd),
			randf_range(1.8, 2.6), randf_range(6.0, 9.5), randf_range(2.8, 4.5),
			Color(0.75, 0.72, 0.68, 0.68), 0.95, 1.4, 0.55, 0.55)
	for k in 36:
		var ang := randf() * TAU
		var dir := Vector2.from_angle(ang)
		var spd := randf_range(9.0, 24.0)
		vfx.emit_spark(
			Vector3(hole.x + dir.x * 1.4, maxf(y, 0.5), hole.y + dir.y * 1.4),
			Vector3(dir.x * spd, randf_range(8.0, 22.0), dir.y * spd),
			randf_range(0.6, 1.3), Color(1.0, 0.82, 0.38, 1.0), randf_range(0.14, 0.25), 0.55)


## Factorio's smoke columns (rocket_smoke_top1-3, bottom1-2); not with `--launch-cloud=old`.
func _smoke_columns(cards: Dictionary, at: Vector2, y: float, climbed: float, smoke: float) -> void:
	var alpha := clampf((climbed - SMOKE_FROM) / (SMOKE_FULL - SMOKE_FROM), 0.0, 1.0) * (1.0 - clampf((climbed - 90.0) / 110.0, 0.0, 1.0))
	alpha = minf(alpha * smoke, 1.0)
	if alpha <= 0.0 and cards.is_empty():
		return
	for i in SMOKE_COLUMNS.size():
		var spot: Vector3 = SMOKE_COLUMNS[i]
		var width: float = spot.y
		# The sheet's frames are 3.58 times as tall as wide: the card's middle is 1.79 widths down.
		_held(cards, "smoke%d" % i, "rocket-smoke", Vector3(at.x + spot.x, y + SMOKE_TOP - width * 1.79, at.y + spot.z), width, alpha, SMOKE_TINT, SMOKE_FPS)


## Legacy Factorio sprite smoke under `--rocket-vfx=old`.
func _exhaust_legacy(l: Dictionary, delta: float, at: Vector2, y: float, ignition: float, climbed: float) -> void:
	var sprites: Node = _sprites()
	if sprites == null or ignition <= 0.05:
		return
	if y < 0.0:
		l["steam"] = float(l["steam"]) + delta * 22.0 * ignition
		while float(l["steam"]) >= 1.0:
			l["steam"] = float(l["steam"]) - 1.0
			var off := Vector2.from_angle(randf() * TAU) * randf_range(0.2, 2.4)
			var puff = sprites.call("emit", "smoke", Vector3(at.x + off.x, 0.6, at.y + off.y), randf_range(1.4, 2.2), randf_range(1.8, 3.0), Color(0.86, 0.86, 0.95, 0.5))
			if puff != null:
				puff.vel = Vector3(off.x * 0.5, randf_range(2.5, 5.0), off.y * 0.5)
				puff.size1 = randf_range(4.0, 6.0)
				puff.drag = 0.7
	if y > -8.0 and climbed < 70.0:
		l["billow"] = float(l["billow"]) + delta * 45.0
		while float(l["billow"]) >= 1.0:
			l["billow"] = float(l["billow"]) - 1.0
			var dir := Vector2.from_angle(randf() * TAU)
			var puff = sprites.call("emit", "smoke", Vector3(at.x + dir.x * 2.5, 0.8, at.y + dir.y * 2.5), randf_range(2.0, 3.0), randf_range(3.0, 4.8), Color(0.74, 0.72, 0.7, 0.62))
			if puff != null:
				var speed := randf_range(6.0, 15.0)
				puff.vel = Vector3(dir.x * speed, randf_range(0.5, 2.5), dir.y * speed)
				puff.size1 = randf_range(7.0, 11.0)
				puff.drag = 1.4
	if y > 0.0 and y < 110.0:
		l["trail"] = float(l["trail"]) + delta * 24.0
		while float(l["trail"]) >= 1.0:
			l["trail"] = float(l["trail"]) - 1.0
			var puff = sprites.call("emit", "smoke", Vector3(at.x + randf_range(-0.7, 0.7), y - 4.5, at.y + randf_range(-0.7, 0.7)), randf_range(2.0, 3.0), randf_range(2.0, 3.2), Color(0.82, 0.8, 0.78, 0.55))
			if puff != null:
				puff.vel = Vector3(randf_range(-0.6, 0.6), -2.0, randf_range(-0.6, 0.6))
				puff.size1 = randf_range(5.0, 8.0)
				puff.drag = 0.8


## A soft round puff of smoke facing the camera.
static var _puff: QuadMesh = null
static func _puff_mesh() -> QuadMesh:
	if _puff != null:
		return _puff
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 0.55))
	g.set_color(1, Color(1, 1, 1, 0.0))
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = tex
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	_puff = QuadMesh.new()
	_puff.size = Vector2(2.0, 2.0)
	_puff.material = mat
	return _puff


## The silo a launch or rocket stands in, watched here while it is busy (`_silos`), or {}.
func _silo_at(at: Vector2) -> Dictionary:
	for s: Dictionary in _silos.values():
		if (s["at"] as Vector2).distance_to(at) < SILO_REACH:
			return s
	if movers == null or movers.world == null:
		return {}
	var unit: int = movers.world.unit_near("rocket-silo", at, SILO_REACH)
	return _watch(unit, at) if unit != 0 else {}


func _watch(unit: int, at: Vector2) -> Dictionary:
	var s: Dictionary = _silos.get(unit, {})
	if s.is_empty():
		var cur_phase := int(movers.world.working.get(unit, 0)) if movers != null and movers.world != null else 0
		var up_now := cur_phase == SILO_UP
		var launching := _launch_near(at)
		s = {"unit": unit, "at": at, "phase": cur_phase, "since": 0.0, "keep": _site_profile(unit).door_time + 0.5,
			"glow": 0.0, "ember": 0.0, "shock": 0.0, "steam_t": 0.0,
			"lift": 1.0 if up_now else 0.0, "clamps": 1.0 if (up_now and not launching) else 0.0,
			"work": 0.0, "rise_p": 1.0 if up_now else 0.0, "cards": {}}
		_silos[unit] = s
	return s


func _sync_world_silos() -> void:
	var vfx := _ensure_vfx()
	if movers == null or movers.world == null:
		return
	var pos_map: Variant = movers.world.get("silo_positions")
	if not (pos_map is Dictionary):
		return
	var map_dict: Dictionary = pos_map
	var records: Variant = movers.world.get("entities")
	var entities: Dictionary = records if records is Dictionary else {}
	_sites.clear()
	var spec := ModelLibrary.silo_hole_spec(PAD)
	if vfx != null:
		vfx.prune_shafts(map_dict)
	for unit: int in map_dict:
		var profile := _choose_site(unit, entities)
		if vfx == null:
			continue
		var hole := spec if profile == _applied else ModelLibrary.silo_hole_spec(profile.pad)
		var pos: Vector2 = map_dict[unit]
		vfx.ensure_shaft(unit, pos + Vector2(hole.x, hole.y), hole.z, profile.rig)
		if int(movers.world.working.get(unit, 0)) >= SILO_OPENING and not _silos.has(unit):
			_watch(unit, pos)


## What a busy silo shows besides its doors (anim.gd): the shaft's walls under them, elevator
## cradle & clamp arms during reload, engine firelight, red alarm lights, and post-launch steam.
func _update_silos(delta: float) -> void:
	var vfx := _ensure_vfx()
	var nat: Variant = _ensure_native()
	var gone: Array = []
	for unit: int in _silos:
		var s: Dictionary = _silos[unit]
		var at: Vector2 = s["at"]
		var profile := _site_profile(unit)
		var hole := _hole_pos(at, profile.pad)
		var phase := int(movers.world.working.get(unit, 0)) if movers != null and movers.world != null else 0
		var prev_phase := int(s["phase"])
		if phase != prev_phase:
			if phase >= SILO_OPENING or prev_phase >= SILO_OPENING:
				_phase_sound(phase, at)
			s["phase"] = phase
		var launching := _launch_near(at)
		var res: PackedFloat64Array = nat.rkt_step_silo(
			phase, prev_phase, float(s["since"]), float(s["keep"]), float(s["glow"]),
			float(s.get("ember", 0.0)), float(s.get("shock", 0.0)), float(s.get("lift", 0.0)),
			float(s.get("clamps", 0.0)), float(s.get("work", 0.0)), float(s.get("rise_p", 0.0)),
			launching, delta, profile.silo)
		s["since"] = float(res[0])
		s["keep"] = float(res[1])
		if float(res[14]) > 0.5:
			gone.append(unit)
			continue
		var glow := float(res[2])
		var lift := float(s.get("launch_lift", res[3]))
		s.erase("launch_lift")
		var clamps := float(res[4])
		var work_glow := float(res[5])
		var ember := float(res[7])
		var shock := float(res[8])
		var blink := float(res[9])
		var pit_energy := float(res[10])
		var pit_col := Color(float(res[11]), float(res[12]), float(res[13]))
		s["glow"] = glow
		s["lift"] = lift
		s["clamps"] = clamps
		s["work"] = work_glow
		s["rise_p"] = 1.0 if lift >= 1.0 else float(res[6])
		s["ember"] = ember
		s["shock"] = shock
		if vfx != null:
			var shaft := vfx.ensure_shaft(unit, hole, _hole_radius(profile.pad), profile.rig)
			# A silo standing in one state (a rocket ready, waiting) gives the shaft the same values frame after
			# frame: set only when one changed (--silo-shaft-skip=off: every frame, as before).
			# Three vectors, not an array a silo a frame; pit_energy and pit_col follow from these.
			var key_a := Vector4(glow, ember, blink, shock)
			var key_b := Vector3(lift, clamps, work_glow)
			var key_c := Vector3(hole.x, hole.y, float(GroundHeight.version()))
			if not silo_shaft_skip or s.get("shaft_a") != key_a or s.get("shaft_b") != key_b \
					or s.get("shaft_c") != key_c or shaft != s.get("shaft_of"):
				s["shaft_a"] = key_a
				s["shaft_b"] = key_b
				s["shaft_c"] = key_c
				s["shaft_of"] = shaft
				vfx.update_shaft(shaft, glow, ember, blink, shock, pit_energy, pit_col, glow * 0.95, lift, clamps, work_glow)
				shaft_updates += 1
			if FxSettings.effects_enabled:
				for i in (RED_LIGHTS.size() if red_lights else 0):
					var spot: Vector2 = RED_LIGHTS[i]
					vfx.queue_beacon(Vector3(hole.x + spot.x, RED_LIGHT_HEIGHT, hole.y + spot.y), blink)
				_silo_ambient_steam(vfx, s, delta * profile.smoke, hole, phase, glow, ember)
		else:
			var cards: Dictionary = s["cards"]
			var ground := Vector3(at.x, SHAFT_HEIGHT, at.y)
			_held(cards, "hole", "silo-hole", ground, SHAFT_WIDTH, 1.0)
			_held(cards, "light", "silo-hole-light", ground + Vector3(0.0, 0.01, 0.0), SHAFT_WIDTH, glow)
			for i in RED_LIGHTS.size():
				var spot: Vector2 = RED_LIGHTS[i]
				_held(cards, "red%d" % i, "silo-light", Vector3(at.x + spot.x, RED_LIGHT_HEIGHT, at.y + spot.y), 1.2, blink)
	for unit in gone:
		_drop_cards(_silos[unit]["cards"])
		_silos.erase(unit)
		if vfx != null:
			var s_gone: RocketVfx.SiloShaft = vfx.get_shaft(int(unit))
			if s_gone != null:
				vfx.update_shaft(s_gone, 0.0, 0.0, 0.0, 0.0, 0.0, Color(1.0, 0.55, 0.18), 0.0, 0.0, 0.0, 0.0)


func _silo_ambient_steam(vfx: RocketVfx, s: Dictionary, delta: float, hole: Vector2, phase: int, glow: float, ember: float) -> void:
	if glow > 0.05:
		return
	if phase == SILO_CLOSING and ember > 0.05:
		s["steam_t"] = float(s.get("steam_t", 0.0)) + delta * 4.5 * ember
		while float(s["steam_t"]) >= 1.0:
			s["steam_t"] = float(s["steam_t"]) - 1.0
			var off := Vector2.from_angle(randf() * TAU) * randf_range(0.2, 1.6)
			vfx.emit_smoke(
				Vector3(hole.x + off.x, 0.4, hole.y + off.y),
				Vector3(off.x * 0.4, randf_range(1.8, 3.4), off.y * 0.4) + WIND,
				randf_range(1.1, 1.7), randf_range(3.4, 5.2), randf_range(2.4, 3.6),
				Color(0.86, 0.85, 0.84, 0.42), ember * 0.35, 0.8, 0.55, 0.35)


func _phase_sound(phase: int, at: Vector2) -> void:
	match phase:
		SILO_OPENING:
			_sound("base/sound/silo-alarm", at, 0.8)
			_sound("base/sound/silo-doors", at, 0.8)
		SILO_RISING:
			_sound("base/sound/silo-raise-rocket", at, 1.0)
		SILO_UP:
			_sound("base/sound/silo-clamps-on", at, 1.0)
		SILO_CLOSING:
			_sound("base/sound/silo-doors", at, 0.8)


## The silo's own rocket mover stays hidden while ours flies.
func _hide_rocket_mover(at: Vector2) -> void:
	if movers == null:
		return
	for pair in movers.units_of_type("rocket-silo-rocket"):
		var node: Node3D = pair[1]
		if Vector2(node.position.x, node.position.z).distance_to(at) < 6.0:
			node.visible = false
			_rocket_hidden[pair[0]] = true


# --- cargo pods -------------------------------------------------------------------------------

func _update_pods(delta: float) -> void:
	if movers == null:
		return
	var seen := {}
	for pair in movers.units_of_type("cargo-pod"):
		var unit: int = pair[0]
		var node: Node3D = pair[1]
		if unit == ridden:
			node.visible = false
			continue
		seen[unit] = true
		var info = model.cargo_pods.get(unit)
		var state := str(info.get("state", "")) if info is Dictionary else ""
		var p: Dictionary = _pods.get(unit, {})
		if p.is_empty() or p["state"] != state:
			p = {"state": state, "t": 0.0}
			_pods[unit] = p
		p["t"] = float(p["t"]) + delta
		var t: float = p["t"]
		var h := 0.0
		var ground: Vector3 = node.position
		if state == "ascending":
			# Factorio has no height: a rising pod moves north across the map. Its climb is that
			# northward travel, from where it set off (H2: it slid across the ground instead).
			if not p.has("from"):
				p["from"] = Vector3(ground.x, 0.0, ground.z)
			var from: Vector3 = p["from"]
			h = maxf(0.0, from.z - ground.z) + 0.5 * ASCENT_ACCELERATION * t * t
			node.position.x = from.x
			node.position.z = from.z
			# A pod a silo launches rides inside its rocket, which our launch draws: Factorio doesn't
			# show it either. Only a pod leaving a hub or a pad is seen climbing.
			# Looked at again while there is none: the silo's chunk can arrive after the pod does.
			if not bool(p.get("in_rocket", false)) and t >= float(p.get("silo_look", 0.0)):
				p["silo_look"] = t + 0.5
				p["in_rocket"] = movers.world != null and movers.world.has_near("rocket-silo", Vector2(from.x, from.z), SILO_REACH)
		elif state == "descending":
			var to = info.get("to") if info is Dictionary else null
			if to is Vector2:
				# Factorio has no height: a falling pod moves south across the map to where it lands.
				# That travel is its height, straight above the landing spot (it slid across the ground).
				h = maxf(0.0, (to as Vector2).y - ground.z)
				node.position.x = (to as Vector2).x
				node.position.z = (to as Vector2).y
			else:
				var f := clampf(1.0 - t / DESCENT_TIME, 0.0, 1.0)
				h = DESCENT_HEIGHT * f * f
		node.position.y = h
		# A pod waiting in its rocket (cargo_pod_state "awaiting_launch") is Factorio's own entity
		# beside the silo's centre; the rocket waiting in the shaft already carries it, so it isn't
		# drawn on the ground beside the silo (owner: "a rocket pod beside it").
		# With no state yet (`cp` comes every 10 ticks) it isn't known where to draw it: a falling pod
		# would stand on the ground out on its route until then.
		node.visible = h < 200.0 and state != "" and state != "awaiting_launch" and not bool(p.get("in_rocket", false))
	for unit in _pods.keys():
		if not seen.has(unit):
			_pods.erase(unit)


# --- asteroid chunks --------------------------------------------------------------------------

func _on_chunks() -> void:
	# Each update (every 10 ticks) is matched to the chunks already drawn, so a chunk keeps its own
	# tumble and eases off the small gap between where it was drawn and where the game has it,
	# instead of snapping (F5).
	var now := Time.get_ticks_msec()
	var since := (now - _chunks_msec) / 1000.0
	var was := {}  # name -> [[drawn position, phase, sent position, measured velocity or null], ...]
	for name in _chunk_meshes:
		var drawn: Array = []
		for c: Dictionary in (_chunk_meshes[name] as MultiMeshInstance3D).get_meta("chunks", []):
			drawn.append([_chunk_at(c, since), float(c.get("phase", 0.0)), c["position"], c.get("measured")])
		was[name] = drawn
	_chunks_msec = now
	var by_name := {}
	for c: Dictionary in model.asteroid_chunks:
		var phase := fposmod(c["position"].x * 1.7 + c["position"].y * 3.1, TAU)
		var offset := Vector2.ZERO
		var best := MATCH_DISTANCE
		var match_d: Array = []
		for d: Array in was.get(c["name"], []):
			var gap: Vector2 = d[0] - c["position"]
			if gap.length() < best:
				best = gap.length()
				phase = d[1]
				offset = gap
				match_d = d
		# G2: the sent movement assumes 60 UPS and leaves out a travelling platform's own drift, so
		# moving a chunk on by it left a gap at every update, closed six times a second (a stutter).
		# A chunk seen before moves on by how far it really went between updates, smoothed.
		if not match_d.is_empty() and since > 0.05:
			var measured: Vector2 = (c["position"] - (match_d[2] as Vector2)) / since
			if match_d[3] != null:
				measured = (match_d[3] as Vector2).lerp(measured, 0.4)
			c["measured"] = measured
			c["velocity"] = measured
		c["phase"] = phase
		c["offset"] = offset
		var list: Array = by_name.get(c["name"], [])
		list.append(c)
		by_name[c["name"]] = list
	for name in _chunk_meshes:
		if not by_name.has(name):
			(_chunk_meshes[name] as MultiMeshInstance3D).multimesh.visible_instance_count = 0
	for name in by_name:
		var mmi := _chunk_mesh(str(name))
		var list: Array = by_name[name]
		if mmi.multimesh.instance_count < list.size():
			mmi.multimesh.instance_count = maxi(list.size(), mmi.multimesh.instance_count * 2)
		mmi.multimesh.visible_instance_count = list.size()
		mmi.set_meta("chunks", list)
		var p_pos := PackedVector2Array()
		var p_vel := PackedVector2Array()
		var p_off := PackedVector2Array()
		var p_phase := PackedFloat32Array()
		p_pos.resize(list.size())
		p_vel.resize(list.size())
		p_off.resize(list.size())
		p_phase.resize(list.size())
		for i in list.size():
			var cd: Dictionary = list[i]
			p_pos[i] = cd["position"] as Vector2
			p_vel[i] = cd["velocity"] as Vector2
			p_off[i] = cd.get("offset", Vector2.ZERO) as Vector2
			p_phase[i] = float(cd.get("phase", 0.0))
		mmi.set_meta("chunks_packed", [p_pos, p_vel, p_off, p_phase])
	_place_chunks()


## Loose pieces and claw contents share a single, origin-centred world model.
## items/<name>.glb is separate, with a flat contact point for belts. A pack
## that previously supplied only a small asteroid keeps its chunk appearance.
static func chunk_model(name: String) -> String:
	if _chunk_revision != ModelLibrary.layout_generation:
		_chunk_revision = ModelLibrary.layout_generation
		_chunk_names.clear()
	if _chunk_names.has(name):
		return _chunk_names[name]
	var small := "small-%s-asteroid" % name.trim_suffix("-asteroid-chunk")
	var selected := small
	if separate_debris and name.ends_with("-asteroid-chunk"):
		var source := ModelLibrary.source_of(name)
		if not source.is_empty():
			var builtin := ModelLibrary.ModelPacks.LAST_ID
			if source != ModelLibrary.source_of(name + "@" + builtin) \
					or ModelLibrary.source_of(small) == ModelLibrary.source_of(small + "@" + builtin):
				selected = name
	_chunk_names[name] = selected
	return selected


static func chunk_visual(name: String) -> Mesh:
	if not ModelLibrary.ModelPacks.is_ready():
		return chunk_ball()
	var key := chunk_model(name)
	if ModelLibrary.ready(key):
		var mesh := ModelLibrary.mesh_for(key)
		if mesh != null:
			return mesh
	return chunk_ball()


func _chunk_mesh(name: String) -> MultiMeshInstance3D:
	var mmi: MultiMeshInstance3D = _chunk_meshes.get(name)
	if mmi == null:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = chunk_ball()
		mm.instance_count = 16
		mm.visible_instance_count = 0
		mmi = MultiMeshInstance3D.new()
		mmi.multimesh = mm
		add_child(mmi)
		_chunk_meshes[name] = mmi
	return mmi


## The ball drawn for an asteroid chunk without its model (here and in collectors.gd's claws).
static var _ball: SphereMesh = null
static func chunk_ball() -> SphereMesh:
	if _ball == null:
		_ball = SphereMesh.new()
		_ball.radius = 0.5
		_ball.height = 0.9
	return _ball


## Where a chunk is drawn `dt` seconds after its update: moved on by its velocity, with the gap to
## where it was drawn before fading out over a fraction of a second.
static func _chunk_at(c: Dictionary, dt: float) -> Vector2:
	var offset: Vector2 = c.get("offset", Vector2.ZERO)
	return c["position"] + c["velocity"] * dt + offset * exp(-dt * CHUNK_SETTLE)


func _place_chunks() -> void:
	var dt := (Time.get_ticks_msec() - _chunks_msec) / 1000.0
	var t := Time.get_ticks_msec() / 1000.0
	var nat: Variant = _ensure_native()
	for name in _chunk_meshes:
		var mmi: MultiMeshInstance3D = _chunk_meshes[name]
		var vis_n: int = mmi.multimesh.visible_instance_count
		if vis_n <= 0:
			continue
		# One lookup per visible family. Async loads and pack changes apply
		# even while the bridge is paused with no new list of positions.
		var mesh := chunk_visual(name)
		if mmi.multimesh.mesh != mesh:
			mmi.multimesh.mesh = mesh
		var list: Array = mmi.get_meta("chunks", [])
		var packed: Array = mmi.get_meta("chunks_packed", [])
		if list.is_empty() or packed.size() < 4:
			continue
		var n := mini(list.size(), vis_n)
		var held := PackedByteArray()
		held.resize(n)
		for i in n:
			held[i] = 1 if bool((list[i] as Dictionary).get("held", false)) else 0
		mmi.multimesh.buffer = nat.rkt_pack_asteroid_chunks(
			packed[0] as PackedVector2Array, packed[1] as PackedVector2Array,
			packed[2] as PackedVector2Array, packed[3] as PackedFloat32Array,
			held, dt, t, CHUNK_SCALE, CHUNK_HEIGHT, CHUNK_SETTLE, mmi.multimesh.instance_count)


func _process(delta: float) -> void:
	if MomentHold.on:
		delta = 0.0  # (the Esc menu's pause, a screenshot: a rocket hangs where it is, as rocket_vfx.gd's fire and smoke)
	_sync_world_silos()
	_update_launches(delta)
	_update_silos(delta)
	_update_pods(delta)
	_hide_flying_rockets()
	_place_chunks()
	if _vfx != null:
		var sprites: Variant = fx.get("sprites") if fx != null else null
		if sprites != null:
			_vfx.night = float(sprites.get("night"))
		_vfx.step(delta)


## The game's own rocket moves north across the map once it lifts off (Factorio draws its height
## that way); our launch draws the flight, so a rocket mover that has moved is hidden (H2: rockets
## slid across the ground away from their silos).
func _silo_pos(silo_unit: int, fallback: Vector2) -> Vector2:
	if silo_unit != 0 and movers != null and movers.world != null:
		var pos_map: Variant = movers.world.get("silo_positions")
		if pos_map is Dictionary and (pos_map as Dictionary).has(silo_unit):
			return (pos_map as Dictionary)[silo_unit] as Vector2
	return fallback


## Only an individual building with a matching vehicle mesh overrides its
## mover. If the selected GLB is still loading, keep the global mesh visible.
func _held_model(unit: int, node: Node3D, profile: LaunchProfile) -> void:
	var held: HeldRocket = _held_models.get(unit)
	var mesh := profile.load_rocket() if profile.cargo != CARGO else null
	if held != null and (held.owner != node or mesh == null):
		held.restore()
		_held_models.erase(unit)
		held = null
	if mesh == null:
		return
	if held == null:
		held = HeldRocket.new(node)
		_held_models[unit] = held
	if held.proxy.mesh != mesh:
		held.proxy.mesh = mesh


func _hide_flying_rockets() -> void:
	if movers == null:
		return
	var seen := {}
	for pair in movers.units_of_type("rocket-silo-rocket"):
		var unit: int = pair[0]
		var node: Node3D = pair[1]
		seen[unit] = true
		var at := Vector2(node.position.x, node.position.z)
		if not _rocket_start.has(unit):
			_rocket_start[unit] = at
		var on_silo := _on_silo(unit, at)
		var silo_unit := int((_rocket_silo.get(unit, [0, 0]) as Array)[0])
		var silo_at := _silo_pos(silo_unit, at)
		var flying_away := (not on_silo) or _launch_near(silo_at) or at.distance_to(silo_at) > 4.8 or at.y < silo_at.y - 3.6
		if flying_away:
			node.visible = false
			_rocket_hidden[unit] = true
		elif _rocket_hidden.has(unit) and not movers.is_fogged(unit):
			# Its silo's chunk came after it (or reload brought it back inside the silo).
			_rocket_hidden.erase(unit)
			node.visible = true
		if node.visible:
			var profile := _site_profile(silo_unit)
			if profile.cargo != CARGO or _held_models.has(unit):
				_held_model(unit, node, profile)
			node.position.y = _waiting_height(silo_unit, silo_at)
			if ModelLibrary.rocket_vfx_enhanced:
				var hole := _hole_pos(silo_at, profile.pad)
				node.position.x = hole.x
				node.position.z = hole.y
	for unit in _rocket_start.keys():
		if not seen.has(unit):
			if _held_models.has(unit):
				_held_models[unit].restore()
				_held_models.erase(unit)
			_rocket_start.erase(unit)
			_rocket_silo.erase(unit)
			_rocket_hidden.erase(unit)


func _launch_near(at: Vector2) -> bool:
	for l in _launches:
		if (l["at"] as Vector2).distance_to(at) < 6.0:
			return true
	return false


## How high a rocket in its silo is drawn: down the shaft until the doors are open, then rising
## smoothly on the elevator cradle to its waiting pad position.
func _waiting_height(silo_unit: int, silo_at: Vector2) -> float:
	var profile := _site_profile(silo_unit)
	if silo_unit == 0:
		return -profile.sink
	var s := _watch(silo_unit, silo_at)
	s["keep"] = profile.door_time + 0.5
	if ModelLibrary.rocket_vfx_enhanced:
		return -profile.sink - profile.depth * (1.0 - float(s.get("lift", 0.0)))
	var risen := 1.0
	match int(s["phase"]):
		SILO_OPENING:
			risen = 0.0
		SILO_RISING:
			risen = clampf(float(s["since"]) / profile.rise_time, 0.0, 1.0)
	return -profile.sink - profile.depth * (1.0 - risen)


## A rocket is drawn standing only in a silo. Joining a game with rockets already in flight, the
## first place they were seen is out over the map, so they stood on the ground there, silo-less.
func _on_silo(unit: int, at: Vector2) -> bool:
	var now := Time.get_ticks_msec()
	var known: Array = _rocket_silo.get(unit, [0, 0])
	if now >= int(known[1]):
		known = [int(movers.world.unit_near("rocket-silo", at, SILO_REACH)) if movers.world != null else 0, now + 500]
		_rocket_silo[unit] = known
	return int(known[0]) != 0
