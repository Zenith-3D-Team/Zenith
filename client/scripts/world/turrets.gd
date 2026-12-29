extends Node3D
## Turrets and vehicle guns as Factorio animates them, from the mod's turret states (`ts`: where
## each weapon points, its target and the shots it fired; turrets.lua) and firing cues (`tf`):
##
## - heads turn to the game's orientation at the prototype's rotation_speed;
## - turrets raise while they have a target and fold after they lose it (Factorio's folded,
##   preparing, prepared, attacking and folding states, at each one's preparing_speed and
##   folding_speed), each in its own way: the gun turret lifts its barrels, the laser and tesla
##   heads rise out of the base, the flamethrower's nozzle slides out, the rocket pods open, the
##   railgun lowers its barrel from upright;
## - each shot (at most as often as the weapon's cooldown) kicks the barrel back and draws what
##   Factorio draws there, with the player's install's sprites and sounds: muzzle flashes
##   (explosion-gunshot, the artillery's muzzle-flash), the red laser beam, the tesla's lightning,
##   the railgun's beam, the flamethrower's burning stream arcing to its target;
## - vehicles (car, tank, artillery wagon) turn their turret part relative to the body; the
##   spidertron fires from its four launchers in turn.
##
## anim.gd hands each turret head (chunk MultiMesh instances) to head_transform() every frame;
## vehicles are found through movers.gd. Rockets, shells and artillery shells in flight and their
## explosions belong to the projectile drawing (weapons-hand's weapon_fx.gd); this draws their
## launch. Once the mod sends the game's own beams and streams (`pj`), the laser and tesla beams
## and the flame streams are left to that too (they start where the game has them); until then
## (an older mod, the mock) this draws them from the shots.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const FxSettings := preload("res://scripts/fx/fx_settings.gd")
const BeamShader := preload("res://shaders/fx_beam.gdshader")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")
const CombatLights := preload("res://scripts/fx/combat_lights.gd")
const FlameSound := preload("res://scripts/fx/flame_sound.gd")
const Switches := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
## `--flame-streams=old`: the stream drawn here (no `pj` from the mod) arcs as low as before.
static var flame_streams_old := Switches.has("--flame-streams=old")
## `--turret-ammo-guard=off`: queue ammo-delta shots even when a folded turret has no target.
static var ammo_fire_guard := not (Switches.has("--turret-ammo-guard=off"))
## `--turret-light-pool=off`: allocate unbounded OmniLight3Ds per firing turret instead of pooling 6 nearest.
static var light_pool_default := Switches.on("--turret-light-pool")
var light_pool := light_pool_default
const LIGHT_POOL_MAX := 6

## A target counts as current this long after a report names it (reports come every 6 ticks).
const TARGET_HOLD := 0.4
## Seconds a turret stays raised without a target before it folds.
const FOLD_DELAY := 0.5
## Shots reported together are spread over the report's interval (6 ticks).
const REPORT_SECONDS := 0.1
const MAX_QUEUED := 16
## Heads turn a little faster than Factorio's rotation_speed so they catch up with reports.
const CATCH_UP := 1.3

## Per prototype (Factorio 2.1.23's values): rotation speed (turns a tick), preparing and folding
## speeds (of the whole animation a tick; 0 = never folds), cooldown (ticks), weapon kind, the
## folded pose (`drop`, `back` and `squeeze` as fractions of the head's size, `pitch` in radians,
## nose up), recoil (tiles, seconds), the firing, raising and folding sounds.
const TURRETS := {
	"gun-turret": {"rot": 0.015, "prep": 0.08, "fold": 0.08, "cooldown": 6, "kind": "bullet", "omni": true,
		"pose": {"drop": -0.06, "pitch": -0.18}, "recoil": [0.05, 0.08],
		"sound": "base/sound/fight/gun-turret-gunshot", "up": "base/sound/fight/gun-turret-activate",
		"down": "base/sound/fight/gun-turret-deactivate"},
	"laser-turret": {"rot": 0.01, "prep": 0.05, "fold": 0.05, "cooldown": 40, "kind": "laser", "omni": true,
		"pose": {"drop": -0.55}, "recoil": [0.0, 0.1], "sound": "base/sound/fight/laser-beam",
		"up": "base/sound/fight/laser-turret-activate", "down": "base/sound/fight/laser-turret-deactivate"},
	"flamethrower-turret": {"rot": 0.015, "prep": 0.08, "fold": 0.08, "cooldown": 4, "kind": "flame",
		"pose": {"back": 0.35, "drop": -0.12}, "recoil": [0.0, 0.1], "stream": 15.0, "gravity": 10.8,
		"sound": "base/sound/fight/flamethrower-turret-mid", "start": "base/sound/fight/flamethrower-turret-start",
		"end": "base/sound/fight/flamethrower-turret-end",
		"up": "base/sound/fight/flamethrower-turret-activate", "down": "base/sound/fight/flamethrower-turret-deactivate"},
	"rocket-turret": {"rot": 0.005, "prep": 0.08, "fold": 0.08, "cooldown": 120, "kind": "rocket", "omni": true,
		"pose": {"squeeze": 0.55, "drop": -0.2}, "recoil": [0.05, 0.2], "launchers": 6,
		"sound": "space-age/sound/ammo/rocket-turret-launcher",
		"up": "space-age/sound/entity/rocket-turret/rocket-turret-activate",
		"down": "space-age/sound/entity/rocket-turret/rocket-turret-deactivate"},
	"tesla-turret": {"rot": 0.005, "prep": 0.1, "fold": 0.1, "cooldown": 120, "kind": "tesla", "omni": true,
		"pose": {"drop": -0.5}, "recoil": [0.0, 0.1], "sound": "space-age/sound/entity/tesla-turret/tesla-turret-beam",
		"up": "space-age/sound/entity/tesla-turret/tesla-turret-activate",
		"down": "space-age/sound/entity/tesla-turret/tesla-turret-deactivate"},
	"railgun-turret": {"rot": 0.005, "prep": 0.04, "fold": 0.04, "cooldown": 170, "kind": "railgun",
		"pose": {"pitch": 1.0}, "recoil": [0.35, 0.6],
		"sound": "space-age/sound/entity/railgun-turret/railgun-turret-gunshot",
		"up": "space-age/sound/entity/railgun-turret/railgun-turret-activate",
		"down": "space-age/sound/entity/railgun-turret/railgun-turret-deactivate"},
	"artillery-turret": {"rot": 0.001, "prep": 0.0, "fold": 0.0, "cooldown": 200, "kind": "artillery", "omni": true,
		"pose": {}, "recoil": [0.3, 0.7], "sound": "base/sound/fight/artillery-shoots"},
	"artillery-wagon": {"rot": 0.001, "prep": 0.0, "fold": 0.0, "cooldown": 200, "kind": "artillery",
		"pose": {}, "recoil": [0.3, 0.7], "sound": "base/sound/fight/artillery-shoots", "vehicle": true},
	# Vehicles: one weapon per gun slot (selected_gun_index).
	"car": {"rot": 0.0058333, "prep": 0.0, "fold": 0.0, "vehicle": true, "guns": ["vehicle-machine-gun"]},
	"tank": {"rot": 0.0058333, "prep": 0.0, "fold": 0.0, "vehicle": true,
		"guns": ["tank-cannon", "tank-machine-gun", "tank-flamethrower"]},
	"spidertron": {"rot": 0.005, "prep": 0.0, "fold": 0.0, "vehicle": true, "torso": true, "launchers": 4,
		"guns": ["spidertron-rocket-launcher", "spidertron-rocket-launcher", "spidertron-rocket-launcher",
			"spidertron-rocket-launcher"]},
}
## Vehicle guns: cooldown, kind, recoil, sound.
const GUNS := {
	"vehicle-machine-gun": {"cooldown": 4, "kind": "bullet", "recoil": [0.04, 0.06], "casing": "shell-particle",
		"sound": "base/sound/fight/heavy-gunshot"},
	"tank-machine-gun": {"cooldown": 4, "kind": "bullet", "recoil": [0.03, 0.05], "casing": "shell-particle",
		"part": "turret_coax", "sound": "base/sound/fight/heavy-gunshot"},
	"tank-cannon": {"cooldown": 90, "kind": "cannon", "recoil": [0.22, 0.42], "hull_kick": 0.48,
		"part": "turret_barrel", "sound": "base/sound/fight/tank-cannon"},
	"tank-flamethrower": {"cooldown": 1, "kind": "flame", "recoil": [0.0, 0.1], "part": "turret_coax",
		"stream": 27.0, "gravity": 5.4,
		"sound": "base/sound/fight/flamethrower-mid", "start": "base/sound/fight/flamethrower-start",
		"end": "base/sound/fight/flamethrower-end"},
	"spidertron-rocket-launcher": {"cooldown": 60, "kind": "rocket", "recoil": [0.0, 0.1],
		"sound": "base/sound/spidertron/spidertron-rocket-launcher"},
}
## Beams: sheet (under the install's data/), frame size, columns, frames, frames per second,
## tiles one frame covers along the beam, width in tiles, frames along the sheet's height
## instead of its width (the railgun's), colour of its light, how long a shot holds it (s).
const BEAMS := {
	"laser": ["base/graphics/entity/laser-turret/laser-body.png", Vector2(64, 12), 8, 8, 30.0, 1.0, 0.22, false,
		Color(1.0, 0.2, 0.12), 40.0 / 60.0],
	"tesla": ["space-age/graphics/entity/beam/tesla-body-1.png", Vector2(64, 64), 10, 20, 30.0, 1.0, 0.9, false,
		Color(0.4, 0.85, 1.0), 30.0 / 60.0],
	"railgun": ["space-age/graphics/entity/railgun-turret/railgun-beam.png", Vector2(64, 440), 16, 16, 60.0, 13.75, 1.2, true,
		Color(0.55, 0.9, 0.9), 16.0 / 60.0],
}
const RAILGUN_LENGTH := 40.0  # the beam runs out to the turret's range
## A shot's light: how far it reaches (out over the ground round the turret), and how much brighter
## than the energy asked for, as it has that much further to reach.
const FLASH_RANGE := 7.5
const FLASH_GAIN := 1.25
## The flame's own lights: at the nozzle, and over where the stream lands (high enough to spread).
const FLAME_ENERGY := 2.4
const FLAME_LANDING_ENERGY := 2.2
const FLAME_LANDING_RANGE := 7.0
const FLAME_LANDING_HEIGHT := 2.0
## The stronger lights (combat_lights.gd; `--combat-lights=old` the ones above): a shot lights the
## turret and the ground round it brightly for about 0.1-0.2 s (a gun turret's 0.1 s shots keep it lit,
## pulsing), the flame's nozzle and where it lands light the area to be seen from far out.
const FLASH_RANGE_NEW := 11.0
const FLASH_GAIN_NEW := 2.4
const FLASH_FADE_NEW := 22.0  # energy lost a second (14 before)
const FLAME_ENERGY_NEW := 3.4
const FLAME_LANDING_ENERGY_NEW := 4.0
const FLAME_LANDING_RANGE_NEW := 14.0
const FLAME_LANDING_HEIGHT_NEW := 2.6
## Nudge the muzzle light slightly ahead of the barrel tip along `st.forward` so the turret's
## own head/barrel geometry doesn't shadow its own flash.
const MUZZLE_LIGHT_OFFSET := 0.25
## On an add-on's hills (ground_height.gd) the turret's model and its cards are lifted in their
## shaders; its lights and beams are placed here, lifted by the height under the muzzle and under the
## target. Each is read again only when the hills change or its point moves this far (tiles).
const HILL_REREAD := 0.25


class TurretState:
	var _nat: RefCounted
	var unit := 0
	var name := ""
	var cfg: Dictionary = {}:
		set(v):
			cfg = v
			if _nat != null and unit != 0 and not cfg.is_empty():
				var pname := name
				if pname == "":
					for k: String in TURRETS:
						if TURRETS[k] == cfg:
							pname = k
							break
				if pname != "":
					_nat.turret_set_proto(unit, pname, bool(cfg.get("vehicle", false)))
				else:
					var pose: Dictionary = cfg.get("pose", {})
					var rec: Array = cfg.get("recoil", [0.0, 0.1])
					var cname := "__custom_%d" % unit
					_nat.turret_register_cfg(cname, float(cfg.get("rot", 0.015)),
						float(cfg.get("prep", 0.08)), float(cfg.get("fold", 0.08)),
						float(cfg.get("cooldown", 6.0)), bool(cfg.get("omni", false)),
						bool(cfg.get("relative", false)), bool(cfg.get("vehicle", false)),
						bool(cfg.get("torso", false)), str(cfg.get("kind", "")) == "artillery",
						float(pose.get("drop", 0.0)), float(pose.get("back", 0.0)),
						float(pose.get("squeeze", 1.0)), float(pose.get("pitch", 0.0)),
						float(rec[0]), float(rec[1]))
					_nat.turret_set_proto(unit, cname, bool(cfg.get("vehicle", false)))
	var vehicle := false:
		get:
			if _nat != null and unit != 0:
				return bool(_nat.turret_get_snapshot(unit).get("vehicle", vehicle))
			return vehicle
		set(v):
			vehicle = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 11, 1.0 if v else 0.0)
	var yaw := 0.0:  # turns, as Factorio's orientation (absolute; a vehicle's relative to its body)
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("yaw", yaw))
			return yaw
		set(v):
			yaw = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 0, v)
	var goal := 0.0:
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("goal", goal))
			return goal
		set(v):
			goal = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 1, v)
	var seen := false:
		get:
			if _nat != null and unit != 0:
				return bool(_nat.turret_get_snapshot(unit).get("seen", seen))
			return seen
		set(v):
			seen = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 2, 1.0 if v else 0.0)
	var gun := 1:
		get:
			if _nat != null and unit != 0:
				return int(_nat.turret_get_snapshot(unit).get("gun", gun))
			return gun
		set(v):
			gun = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 3, float(v))
	var fold := 0.0:  # 0 folded, 1 prepared
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("fold", fold))
			return fold
		set(v):
			fold = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 4, v)
	var target := Vector3.ZERO:
		get:
			if _nat != null and unit != 0:
				return _nat.turret_get_snapshot(unit).get("target", target)
			return target
		set(v):
			target = v
			if _nat != null and unit != 0:
				_nat.turret_set_vec3(unit, 0, v)
	var target_seen := -1000.0:
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("target_seen", target_seen))
			return target_seen
		set(v):
			target_seen = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 5, v)
	var shots: Array[float]:
		get:
			var out: Array[float] = []
			if _nat != null and unit != 0:
				for s in _nat.turret_get_shots(unit):
					out.append(float(s))
			return out
		set(v):
			if _nat != null and unit != 0:
				_nat.turret_set_shots(unit, PackedFloat64Array(v))
	var next_shot := 0.0:  # the weapon's cooldown
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("next_shot", next_shot))
			return next_shot
		set(v):
			next_shot = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 6, v)
	var since_shot := 100.0:
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("since_shot", since_shot))
			return since_shot
		set(v):
			since_shot = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 7, v)
	var launcher := 0:
		get:
			if _nat != null and unit != 0:
				return int(_nat.turret_get_snapshot(unit).get("launcher", launcher))
			return launcher
		set(v):
			launcher = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 8, float(v))
	var muzzle := Vector3.ZERO:  # world position, updated with the head
		get:
			if _nat != null and unit != 0:
				return _nat.turret_get_snapshot(unit).get("muzzle", muzzle)
			return muzzle
		set(v):
			muzzle = v
			if _nat != null and unit != 0:
				_nat.turret_set_vec3(unit, 1, v)
	var at := Vector2.INF:  # a chunk turret's centre on the ground plane (its model's origin), once drawn
		get:
			if _nat != null and unit != 0:
				return _nat.turret_get_snapshot(unit).get("at", at)
			return at
		set(v):
			at = v
			if _nat != null and unit != 0:
				_nat.turret_set_vec3(unit, 3, Vector3(v.x, 0.0, v.y))
	var forward := Vector3.FORWARD:
		get:
			if _nat != null and unit != 0:
				return _nat.turret_get_snapshot(unit).get("forward", forward)
			return forward
		set(v):
			forward = v
			if _nat != null and unit != 0:
				_nat.turret_set_vec3(unit, 2, v)
	var beam_kind := ""
	var beam_left := 0.0
	var flame_left := 0.0
	var flame_emit := 0.0
	var flame_sound := 0.0
	var light: OmniLight3D
	var light_energy := 0.0
	var light_color := Color.WHITE
	var light_range := FLASH_RANGE
	var flame_light: OmniLight3D  # over where the stream lands
	var flame_pos := Vector3.ZERO
	var flame_energy := 0.0
	var flame_range := FLAME_LANDING_RANGE
	var flame_active := false
	var beam: MeshInstance3D
	var beam_age := 0.0
	var ground := 0.0  # the hills' height under the muzzle, read at ground_at in GroundHeight.version() ground_v
	var ground_at := Vector2.INF
	var ground_v := -1
	var target_ground := 0.0  # and under the target (or where a flame lands)
	var target_at := Vector2.INF
	var target_v := -1
	var fired := 0:  # shots drawn (for the UI test)
		get:
			if _nat != null and unit != 0:
				return int(_nat.turret_get_snapshot(unit).get("fired", fired))
			return fired
		set(v):
			fired = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 10, float(v))
	var heard := 0.0:  # _clock at its last `ts`
		get:
			if _nat != null and unit != 0:
				return float(_nat.turret_get_snapshot(unit).get("heard", heard))
			return heard
		set(v):
			heard = v
			if _nat != null and unit != 0:
				_nat.turret_set_scalar(unit, 9, v)


## movers.gd (vehicles), fx.gd (its sprites and sounds), world.gd (its entities); set by main.gd.
var movers: Node
var fx: Node
var world: Node
## Every FORGET_INTERVAL seconds, states not heard of for FORGET_AFTER whose turret or vehicle is
## in neither the world nor the movers are let go (it was mined, destroyed or left the area).
const FORGET_INTERVAL := 2.0
const FORGET_AFTER := 10.0
var _forget_timer := 0.0

var _states := {}  # unit -> TurretState
## Where the turrets stand, for the searches a fight asks for hundreds of times a second (flame_nozzle for every flame
## stream, turret_near for every beam): going through all of a base's 1200 took frames of 60-240 ms.
const PLACE_CELL := 32.0
const NOZZLE_OUT := 4.0  # a nozzle is this near its turret's centre
var _place_of := {}  # unit -> its centre (Vector2), of the turrets in _places
var _places := {}  # cell -> {unit -> true}
var _flame_places := {}  # the same, flamethrower turrets only
var _roaming := {}  # unit -> true: a vehicle, or its name or place isn't known yet
var _anywhere := PackedInt64Array()  # those of _roaming a search has to look at: all but the never drawn
var _roamed := -1  # the frame _roaming was last gone through
var _forgotten := 0  # turrets let go: with count(), it tells whether a new one has come
var _placed_at := -1  # count() + _forgotten when the new ones were last put in their places
var _looked_at := 0  # turrets whose state a search has read (for the tests)
var _fx_units := {}  # unit -> true (turrets with active light, beam, or flame)
var _clock := 0.0
var _muzzles := {}  # model -> muzzle point in model space
var _muzzles_by_model := {}  # part key -> muzzle point in model space (by prototype)
var _beam_materials := {}  # kind -> ShaderMaterial (null when the sheet is missing)
var _flash_pool: Array[OmniLight3D] = []
var _flash_free: Array[OmniLight3D] = []
var _flame_pool: Array[OmniLight3D] = []
var _flame_free: Array[OmniLight3D] = []
var _pool_cands: Array = []
static var _pool_cmp := func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0])
var _nat: RefCounted = null
## True once a `pj` message has come: the game's beam and stream entities are drawn from it.
var game_beams := false
## How far the railgun's beam runs (the Model packs window's preview keeps it in its picture).
var railgun_length := RAILGUN_LENGTH
## Laser beams from the emitter at the top front of the head; `--laser-origin=old`: from the middle
## of the head's foremost faces, and the game's beams (`pj`) from the turret's centre (weapon_fx.gd).
static var laser_origin_old := Switches.has("--laser-origin=old")
## Main-thread trim step 2 (`--native-main-trim=on|off`, default on): per-part turret metadata cache in step_group.
static var native_main_trim := Switches.on("--native-main-trim")
var _part_step_cache := {}  # part instance id -> [pivot, mesh, model, source, kind, clip, anchor, laser_origin_old, size, muzzle_local, pivot_inv, is_left]


func _init() -> void:
	_ensure_native()


func _ensure_native() -> RefCounted:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_nat = ClassDB.instantiate(&"AnimNative")
		for k: String in TURRETS:
			var cfg: Dictionary = TURRETS[k]
			var pose: Dictionary = cfg.get("pose", {})
			var rec: Array = cfg.get("recoil", [0.0, 0.1])
			_nat.turret_register_cfg(k, float(cfg.get("rot", 0.015)),
				float(cfg.get("prep", 0.08)), float(cfg.get("fold", 0.08)),
				float(cfg.get("cooldown", 6.0)), bool(cfg.get("omni", false)),
				bool(cfg.get("relative", false)), bool(cfg.get("vehicle", false)),
				bool(cfg.get("torso", false)), str(cfg.get("kind", "")) == "artillery",
				float(pose.get("drop", 0.0)), float(pose.get("back", 0.0)),
				float(pose.get("squeeze", 1.0)), float(pose.get("pitch", 0.0)),
				float(rec[0]), float(rec[1]))
	return _nat


## A new game, or (`keep_beams`) another surface of the same one, whose bridge still sends `pj`.
func reset(keep_beams := false) -> void:
	for st: TurretState in _states.values():
		_free_nodes(st)
	_states.clear()
	_place_of.clear()
	_places.clear()
	_flame_places.clear()
	_roaming.clear()
	_anywhere.clear()
	_roamed = -1
	_placed_at = -1
	_fx_units.clear()
	_part_step_cache.clear()
	if _ensure_native() != null:
		_nat.turret_clear()
	CombatLights.clear_shadow_source(get_instance_id())
	if not keep_beams:
		game_beams = false


func _exit_tree() -> void:
	CombatLights.clear_shadow_source(get_instance_id())


func count() -> int:
	return _ensure_native().turret_count()


func state_of(unit: int) -> TurretState:
	var st: TurretState = _states.get(unit)
	if st != null:
		_sync_cfg_from_native(st)
		return st
	if _ensure_native().turret_has(unit):
		return _state(unit)
	return null


func _sync_cfg_from_native(st: TurretState) -> void:
	if not st.cfg.is_empty() or _nat == null:
		return
	var snap: Dictionary = _nat.turret_get_snapshot(st.unit)
	var pname := str(snap.get("name", ""))
	if pname != "" and TURRETS.has(pname):
		st.name = pname
		st.cfg = TURRETS[pname]


## {t: "ts", l: [[unit, orientation (1/1000 turn), shots, gun, target x?, target y?], ...]}
func handle_states(msg: Dictionary) -> void:
	var list = msg.get("l")
	if not (list is Array):
		return
	_ensure_native().turret_handle_states(list, _clock, ammo_fire_guard,
		TARGET_HOLD, FOLD_DELAY, REPORT_SECONDS, MAX_QUEUED)


## Any {t: "pj"} (projectiles, streams and beams in flight): the game's beams and streams are
## drawn from those from now on.
func handle_projectiles(_msg: Dictionary) -> void:
	game_beams = true


## {t: "tf", u, x, y}: a turret's hit, where it landed (the target's centre).
func handle_fire(msg: Dictionary) -> void:
	var u := int(msg.get("u", 0))
	if not _ensure_native().turret_has(u):
		return
	var target := Vector3(int(msg.get("x", 0)) / 256.0, 0.45, int(msg.get("y", 0)) / 256.0)
	_nat.turret_handle_fire(u, target, _clock)


func _muzzle_for_part(part: ModelLibrary.AnimPart, kind: String) -> Vector3:
	if part.bake.has("action_anchor"):
		return part.bake["action_anchor"]
	var key := part.source + ":" + part.model + ":" + part.kind + ":" + kind
	if _muzzles_by_model.has(key):
		return _muzzles_by_model[key]
	var aabb := part.mesh.get_aabb() if part.mesh != null else AABB()
	var point := aabb.get_center()
	if kind == "tesla":
		point = Vector3(aabb.get_center().x, aabb.end.y - 0.1, aabb.get_center().z)
	elif part.mesh != null:
		var faces := _faces(part.mesh)
		var ahead := head_front(part)
		if kind == "laser" and not laser_origin_old:
			point = emitter_point(faces, aabb, ahead)
		elif not faces.is_empty():
			var front := -INF
			for v in faces:
				front = maxf(front, v.dot(ahead))
			var sum := Vector3.ZERO
			var n := 0
			for v in faces:
				if v.dot(ahead) >= front - 0.03:
					sum += v
					n += 1
			if n > 0:
				point = sum / n
	_muzzles_by_model[key] = point
	return point


func _dispatch_events(unit: int, ev: int) -> void:
	if ev == 0:
		return
	var st := _state(unit)
	if (ev & 1) != 0:
		_sound(st, "up")
	if (ev & 2) != 0:
		_sound(st, "down")
	if (ev & 4) != 0:
		_fire_due(st)


## Batch step and MultiMesh transform packing for an entire chunk turret group (called by anim.gd).
func step_group(group, delta: float) -> void:
	var nat := _ensure_native()
	var part: ModelLibrary.AnimPart = group.part
	var size: Vector3
	var muzzle_local: Vector3
	var pivot_inv: Transform3D
	var is_left: bool
	var clip: Vector3
	if native_main_trim:
		var pid := part.get_instance_id()
		var bake_empty := part.bake.is_empty()
		var cur_clip: Vector3 = Vector3.ZERO if bake_empty else part.bake.get("action_clip", Vector3.ZERO)
		var cur_anchor: Variant = null if bake_empty else part.bake.get("action_anchor")
		var cached: Variant = _part_step_cache.get(pid)
		var hit := false
		if cached is Array:
			var ca := cached as Array
			if ca[0] == part.pivot and ca[1] == part.mesh and ca[2] == part.model \
					and ca[3] == part.source and ca[4] == part.kind \
					and ca[5] == cur_clip and ca[6] == cur_anchor and bool(ca[7]) == laser_origin_old:
				size = ca[8] as Vector3
				muzzle_local = ca[9] as Vector3
				pivot_inv = ca[10] as Transform3D
				is_left = bool(ca[11])
				clip = cur_clip
				hit = true
		if not hit:
			size = part.mesh.get_aabb().size if part.mesh != null else Vector3.ONE
			var cfg0: Dictionary = TURRETS.get(part.model, TURRETS["gun-turret"])
			var kind := str(cfg0.get("kind", ""))
			muzzle_local = _muzzle_for_part(part, kind)
			pivot_inv = part.pivot.affine_inverse()
			is_left = head_front(part) == Vector3.LEFT
			clip = cur_clip
			if _part_step_cache.size() > 256:
				_part_step_cache.clear()
			_part_step_cache[pid] = [part.pivot, part.mesh, part.model, part.source, part.kind,
				cur_clip, cur_anchor, laser_origin_old, size, muzzle_local, pivot_inv, is_left]
	else:
		size = part.mesh.get_aabb().size if part.mesh != null else Vector3.ONE
		var cfg0: Dictionary = TURRETS.get(part.model, TURRETS["gun-turret"])
		var kind := str(cfg0.get("kind", ""))
		muzzle_local = _muzzle_for_part(part, kind)
		pivot_inv = part.pivot.affine_inverse()
		is_left = head_front(part) == Vector3.LEFT
		clip = part.bake.get("action_clip", Vector3.ZERO)
	var mm_rid: MultiMesh = group.mm
	if clip != Vector3.ZERO and group.clip_colors.size() != group.units.size():
		group.clip_colors.assign(Array(group.customs))
	var events: PackedInt64Array = nat.turrets_step_group(group.units, group.bases, group.drawn,
		mm_rid, part.model, part.pivot, pivot_inv, size,
		is_left, muzzle_local, delta, _clock, clip, group.clip_colors)
	var i := 0
	while i + 1 < events.size():
		_dispatch_events(int(events[i]), int(events[i + 1]))
		i += 2


## A chunk turret's head: its transform in the model (anim.gd draws it at base * this), with the
## turret's state advanced by `delta`. `unit` 0 (no unit number) is drawn folded, facing north.
func head_transform(unit: int, part: ModelLibrary.AnimPart, base: Transform3D, delta: float) -> Transform3D:
	var nat := _ensure_native()
	var size := part.mesh.get_aabb().size if part.mesh != null else Vector3.ONE
	var cfg0: Dictionary = TURRETS.get(part.model, TURRETS["gun-turret"])
	var kind := str(cfg0.get("kind", ""))
	var muzzle_local := _muzzle_for_part(part, kind)
	var res: Array = nat.turret_step_one(unit, part.model, base, part.pivot, part.pivot.affine_inverse(),
		size, head_front(part) == Vector3.LEFT, muzzle_local, delta, _clock)
	var ev := int(res[1])
	if ev != 0:
		_dispatch_events(unit, ev)
	return res[0] as Transform3D


func _process(delta: float) -> void:
	_clock += delta
	var nat := _ensure_native()
	if movers != null:
		for unit_var in nat.turret_all_units():
			var u := int(unit_var)
			var st: TurretState = _states.get(u)
			if st == null:
				if movers.call("node_of", u) != null:
					st = _state(u)
				else:
					continue
			else:
				_sync_cfg_from_native(st)
			if st.cfg.is_empty() and movers.call("node_of", u) != null:
				var pname: String = movers.call("proto_name_of", u)
				if TURRETS.has(pname) and bool(TURRETS[pname].get("vehicle", false)):
					st.name = pname
					st.cfg = TURRETS[pname]
					st.vehicle = true
					st.fold = 1.0
			if st.vehicle:
				_vehicle(st, delta)
	var shadow_candidates: Array = []
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var eye := cam.global_position if cam != null else (Vector3(world.focus().x, 0.0, world.focus().y) if world != null and world.has_method("focus") else Vector3.ZERO)
	for u_var in _fx_units.keys():
		var u := int(u_var)
		var st: TurretState = _states.get(u)
		if st == null:
			_fx_units.erase(u)
			continue
		_update_effects(st, delta)
	if light_pool:
		_assign_pooled_lights(eye)
	for u_var in _fx_units.keys():
		var u := int(u_var)
		var st: TurretState = _states.get(u)
		if st == null:
			_fx_units.erase(u)
			continue
		if st.light != null and st.light.visible:
			shadow_candidates.append([st.light, CombatLights.light_score(st.light.global_position, eye, st.light.light_energy, st.light.omni_range)])
		elif st.light != null:
			st.light.shadow_enabled = false
		if st.flame_light != null and st.flame_light.visible:
			shadow_candidates.append([st.flame_light, CombatLights.light_score(st.flame_light.global_position, eye, st.flame_light.light_energy, st.flame_light.omni_range)])
		elif st.flame_light != null:
			st.flame_light.shadow_enabled = false
		var light_on := st.light_energy > 0.01 if light_pool else (st.light != null and st.light.visible)
		var flame_light_on := st.flame_active if light_pool else (st.flame_light != null and st.flame_light.visible)
		if not light_on and not flame_light_on and st.beam_left <= 0.0 and st.flame_left <= 0.0:
			_fx_units.erase(u)
	CombatLights.submit_shadow_candidates(get_instance_id(), shadow_candidates)
	_forget_timer += delta
	if _forget_timer >= FORGET_INTERVAL and world != null:
		_forget_timer = 0.0
		for u_var in nat.turret_all_units():
			var unit := int(u_var)
			var snap: Dictionary = nat.turret_get_snapshot(unit)
			var quiet := _clock - float(snap.get("heard", 0.0)) > FORGET_AFTER
			if quiet and not world.entities.has(unit) and (movers == null or movers.call("node_of", unit) == null):
				forget(unit)


func _state(unit: int) -> TurretState:
	var st: TurretState = _states.get(unit)
	if st == null:
		st = TurretState.new()
		st._nat = _ensure_native()
		st.unit = unit
		_states[unit] = st
	_sync_cfg_from_native(st)
	return st


## Turning, raising and folding, the cooldown.
func _advance(st: TurretState, delta: float, base_turns := 0.0) -> void:
	var ev: int = _ensure_native().turret_advance_only(st.unit, delta, _clock, base_turns)
	if (ev & 1) != 0:
		_sound(st, "up")
	if (ev & 2) != 0:
		_sound(st, "down")


## Which way a head's barrels point in its own model. Ours face north; FUE5's gun turret was
## modelled with its barrels to the west.
static func head_front(part: ModelLibrary.AnimPart) -> Vector3:
	if part.model == "gun-turret" and part.source.contains("/assets/models/packs/fue5/"):
		return Vector3.LEFT
	return Vector3.FORWARD


## The head in the model: turned by `yaw` radians about its pivot, posed between folded (0) and
## prepared (1), kicked back by the last shot.
func _pose(part: ModelLibrary.AnimPart, yaw: float, fold: float, cfg: Dictionary, since_shot: float) -> Transform3D:
	var size := part.mesh.get_aabb().size if part.mesh != null else Vector3.ONE
	var pose: Dictionary = cfg.get("pose", {})
	var recoil: Array = cfg.get("recoil", [0.0, 0.1])
	return _ensure_native().turret_pose(yaw, fold, part.pivot, part.pivot.affine_inverse(), size,
		head_front(part) == Vector3.LEFT, float(pose.get("drop", 0.0)), float(pose.get("back", 0.0)),
		float(pose.get("squeeze", 1.0)), float(pose.get("pitch", 0.0)),
		float(recoil[0]), float(recoil[1]), since_shot)


## A vehicle's turret: its part under the mover's node turned relative to the body; the
## spidertron's launchers follow the torso.
func _vehicle(st: TurretState, delta: float) -> void:
	var node: Node3D = movers.call("node_of", st.unit)
	if node == null:
		return
	_advance(st, delta)
	var veh: Node = movers.get("vehicles") if movers != null else null
	var chassis := Transform3D.IDENTITY
	if veh != null and VehicleAnim.enhanced:
		chassis = veh.call("chassis_xform", st.unit)
	var head_nodes: Array = []
	var barrel_node: Node3D = null
	var barrel_part: ModelLibrary.AnimPart = null
	var coax_node: Node3D = null
	var coax_part: ModelLibrary.AnimPart = null
	for child in node.get_children():
		if child.has_meta("turret_head"):
			head_nodes.append([child, child.get_meta("turret_head")])
		elif child.has_meta("turret_barrel"):
			barrel_node = child as Node3D
			barrel_part = child.get_meta("turret_barrel")
		elif child.has_meta("turret_coax"):
			coax_node = child as Node3D
			coax_part = child.get_meta("turret_coax")
	var found := not head_nodes.is_empty()
	if found:
		var gcfg := _gun_cfg(st)
		var yaw := -st.yaw * TAU
		var has_barrels := barrel_node != null or coax_node != null
		var active_kind := str(gcfg.get("part", "turret_barrel"))
		var head_shot := st.since_shot if (not VehicleAnim.enhanced or not has_barrels) else 100.0
		var active_part: ModelLibrary.AnimPart = null
		var active_xf := Transform3D.IDENTITY
		for pair in head_nodes:
			var hnode := pair[0] as Node3D
			var hpart: ModelLibrary.AnimPart = pair[1]
			var hxf := chassis * _pose(hpart, yaw, 1.0, gcfg, head_shot)
			hnode.transform = hxf
			if active_part == null:
				active_part = hpart
				active_xf = hxf
		if barrel_node != null:
			var bshot := st.since_shot if (not VehicleAnim.enhanced or active_kind != "turret_coax" or coax_node == null) else 100.0
			var bxf := chassis * _pose(barrel_part, yaw, 1.0, gcfg, bshot)
			barrel_node.transform = bxf
			if active_kind != "turret_coax" or coax_node == null:
				active_part = barrel_part
				active_xf = bxf
		if coax_node != null:
			var cshot := st.since_shot if (not VehicleAnim.enhanced or active_kind == "turret_coax") else 100.0
			var cxf := chassis * _pose(coax_part, yaw, 1.0, gcfg, cshot)
			coax_node.transform = cxf
			if active_kind == "turret_coax":
				active_part = coax_part
				active_xf = cxf
		var world_xf := node.global_transform * active_xf
		st.muzzle = world_xf * _muzzle_point(active_part, st)
		st.forward = (world_xf.basis * Vector3.FORWARD).normalized()
	if not found:
		# No turret part (the spidertron): launchers on top of the body, turned with the torso.
		var top := 1.6
		for child in node.get_children():
			# The body and its torso (the legs reach higher, and step: vehicle_anim.gd).
			var mesh_node := child as MeshInstance3D
			if mesh_node == null or mesh_node.mesh == null:
				continue
			if child.has_meta("part") and (child.get_meta("part") as ModelLibrary.AnimPart).kind != "torso":
				continue
			top = maxf(top, mesh_node.mesh.get_aabb().end.y * mesh_node.scale.y)
		var torso := Basis(Vector3.UP, -st.yaw * TAU) if bool(st.cfg.get("torso", false)) else node.global_transform.basis
		var side := -0.35 if st.launcher % 2 == 0 else 0.35
		var row := 0.15 if (st.launcher / 2) % 2 == 0 else -0.05
		st.muzzle = node.global_position + torso * Vector3(side, top * 0.85 + row, -0.45)
		st.forward = torso * Vector3.FORWARD
	_fire_due(st)


func _gun_cfg(st: TurretState) -> Dictionary:
	var guns: Array = st.cfg.get("guns", [])
	if guns.is_empty():
		return st.cfg
	return GUNS.get(str(guns[clampi(st.gun - 1, 0, guns.size() - 1)]), {})


## Shots whose time has come, once the turret is raised, no faster than its cooldown.
func _fire_due(st: TurretState) -> void:
	var q: Array[float] = st.shots
	if q.is_empty():
		return
	if st.fold < 1.0:
		return
	var gcfg := _gun_cfg(st)
	var cooldown := float(gcfg.get("cooldown", st.cfg.get("cooldown", 6))) / 60.0
	var changed := false
	while not q.is_empty() and q[0] <= _clock:
		var at: float = q.pop_front()
		changed = true
		if at < _clock - 1.0:
			continue  # stale (a stall): drop it
		if _clock < st.next_shot - 0.5 / 60.0:
			q.push_front(maxf(at, st.next_shot))
			break
		st.next_shot = _clock + cooldown
		st.shots = q
		changed = false
		_fire(st, gcfg)
		q = st.shots
	if changed:
		st.shots = q


func _fire(st: TurretState, gcfg: Dictionary) -> void:
	st.since_shot = 0.0
	st.fired += 1
	var kind := str(gcfg.get("kind", "bullet"))
	var target := st.target if _clock - st.target_seen < 1.5 else st.muzzle + st.forward * 10.0
	var dir := (target - st.muzzle).normalized() if target.distance_to(st.muzzle) > 0.05 else st.forward
	var sprites: Node = fx.get("sprites") if fx != null else null
	var plumes: Node = fx.get("plumes") if fx != null else null
	var effects := FxSettings.effects_enabled and sprites != null
	var gpu_muzzle: bool = FxSettings.effects_enabled and plumes != null and plumes.has_method("is_on") and bool(plumes.call("is_on"))
	if effects and gcfg.has("casing") and fx != null:
		var weapons: Node = fx.get("weapons")
		if weapons != null:
			weapons.call("emit_casing", str(gcfg["casing"]), st.muzzle, dir, 0.25, 0.12, 0.06)
	if VehicleAnim.enhanced and movers != null:
		var kick := float(gcfg.get("hull_kick", 0.0))
		if kick > 0.0:
			var veh: Node = movers.get("vehicles")
			if veh != null:
				veh.call("impulse", st.unit, -dir, kick)
	match kind:
		"bullet":
			_flash(st, Color(1.0, 0.75, 0.35), 1.6)
			if gpu_muzzle:
				plumes.call("emit_muzzle_smoke", st.muzzle + dir * 0.16, dir, 0.55, 1)
			if effects:
				var flash = sprites.call("emit", "muzzle", st.muzzle + dir * 0.12, 0.45, 0.07)
				if flash != null:
					flash.spin = atan2(dir.y, Vector2(dir.x, dir.z).length())
				var hit_at := target + Vector3(randf_range(-0.2, 0.2), 0.1, randf_range(-0.2, 0.2))
				var hit = sprites.call("emit", "bullet-hit", hit_at, 0.55, 0.15)
				if hit != null:
					hit.spin = randf() * TAU
			# A tracer from the barrels to the hit (weapon_fx.gd; a look of ours, --bullet-tracers=off).
			# Turrets' ammo isn't reported: a firearm magazine's colour.
			var weapons: Node = fx.get("weapons") if fx != null else null
			if weapons != null:
				weapons.call("tracer", st.muzzle + dir * 0.15, target, "", st.unit)
		"cannon":
			_flash(st, Color(1.0, 0.7, 0.3), 3.0)
			if gpu_muzzle:
				plumes.call("emit_muzzle_smoke", st.muzzle + dir * 0.28, dir, 1.15, 2)
			if effects:
				sprites.call("emit", "muzzle", st.muzzle + dir * 0.2, 1.1, 0.1)
				if not gpu_muzzle:
					_smoke(sprites, st.muzzle + dir * 0.3, 3, 0.7)
		"rocket":
			st.launcher += 1
			_flash(st, Color(1.0, 0.6, 0.25), 2.0)
			if gpu_muzzle:
				var m_at := _launcher_point(st)
				plumes.call("emit_muzzle_smoke", m_at - dir * 0.2, dir, 0.90, 2)
			if effects:
				var at := _launcher_point(st)
				sprites.call("emit", "muzzle", at, 0.7, 0.1)
				if not gpu_muzzle:
					_smoke(sprites, at - dir * 0.3, 2, 0.6)
		"artillery":
			_flash(st, Color(1.0, 0.65, 0.3), 5.0)
			if gpu_muzzle:
				plumes.call("emit_muzzle_smoke", st.muzzle + dir * 0.45, dir, 1.60, 3)
			if effects:
				# Factorio's flash (276x382 px at scale 0.5): 4.3 tiles wide, its base at the muzzle.
				var flash = sprites.call("emit", "artillery-flash", st.muzzle + Vector3(0.0, 2.6, 0.0) + dir * 0.4, 4.3, 28.0 / 60.0)
				if flash != null:
					flash.spin = atan2(-dir.x, 1.0) * 0.3
				if not gpu_muzzle:
					_smoke(sprites, st.muzzle + dir * 0.5, 4, 1.2)
		"railgun":
			_flash(st, Color(0.55, 0.9, 0.9), 6.0)
			_beam_start(st, "railgun")
			if effects:
				sprites.call("emit", "muzzle", st.muzzle + dir * 0.3, 1.2, 0.1)
		"laser", "tesla":
			if not game_beams:
				_beam_start(st, kind)
			_flash(st, BEAMS[kind][8], 1.0)
		"flame":
			_flame_on(st, gcfg)
			return
	_sound_path(st, str(gcfg.get("sound", "")))


## A flamethrower's shot (or a stream of its seen in `pj`): its flame burns on for a little longer.
func _flame_on(st: TurretState, gcfg: Dictionary) -> void:
	if st.flame_left <= 0.0:
		if FlameSound.old:
			_sound_path(st, str(gcfg.get("start", "")))
		st.flame_sound = 0.0
	st.flame_left = maxf(st.flame_left, float(gcfg.get("cooldown", 4)) / 60.0 + 0.12)
	_fx_units[st.unit] = true


## The flamethrower (a turret's, a tank's) whose stream lands at `at`: [its nozzle, its unit], or
## [] when none is near enough. Factorio puts a stream entity where it lands (seen in 2.1.24: a
## turret's, a step at a time from its minimum range out to the target, and the character's at its
## aim), so the nozzle is the one within `reach` whose head points the closest to `at`, a firing
## one before an idle one. The nozzle is the head's, turned as it aims (head_transform, _vehicle).
func flame_nozzle(at: Vector2, reach: float) -> Array:
	var best: TurretState = null
	var best_score := INF
	var best_muzzle := Vector3.ZERO
	var nat := _ensure_native()
	for unit: int in _placed_near(_flame_places, at, reach + NOZZLE_OUT):
		_looked_at += 1
		var snap: Dictionary = nat.turret_get_snapshot(unit)  # (once: each value read from a TurretState makes one)
		var muzzle: Vector3 = snap.get("muzzle", Vector3.ZERO)
		if muzzle == Vector3.ZERO:
			continue
		var to := at - Vector2(muzzle.x, muzzle.z)
		var d := to.length()
		if d > reach:
			continue
		var st := state_of(unit)
		if st == null or str(_gun_cfg(st).get("kind", st.cfg.get("kind", ""))) != "flame":
			continue
		var forward: Vector3 = snap.get("forward", Vector3.FORWARD)
		var ahead := Vector2(forward.x, forward.z)
		var off := 0.0 if d < 0.5 or ahead.length() < 0.01 else absf(ahead.angle_to(to))
		var score := off + d * 0.002 + (0.0 if st.flame_left > 0.0 or float(snap.get("since_shot", 100.0)) < 1.0 else 1.0)
		if score < best_score:
			best_score = score
			best = st
			best_muzzle = muzzle
	if best == null:
		return []
	return [best_muzzle, best.unit]


## The nozzle and unit of flamethrower `unit`, found for a stream before, or [] when it is gone.
func nozzle_of(unit: int) -> Array:
	var muzzle = muzzle_of(unit)
	return [] if muzzle == null else [muzzle, unit]


## The units of `cells` (_places, _flame_places) within `reach` of `at`, and the roaming ones.
func _placed_near(cells: Dictionary, at: Vector2, reach: float) -> PackedInt64Array:
	_place_new()
	var out := PackedInt64Array()
	var lo := Vector2i(((at - Vector2(reach, reach)) / PLACE_CELL).floor())
	var hi := Vector2i(((at + Vector2(reach, reach)) / PLACE_CELL).floor())
	var far := reach * reach
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			var here = cells.get(Vector2i(cx, cy))
			if here == null:
				continue
			for unit: int in here:
				if (_place_of[unit] as Vector2).distance_squared_to(at) <= far:
					out.append(unit)
	out.append_array(_anywhere)
	return out


## Puts turrets that have come since the last search in their places.
func _place_new() -> void:
	var nat := _ensure_native()
	var come := int(nat.turret_count()) + _forgotten
	if come != _placed_at:
		_placed_at = come
		for u_var in nat.turret_all_units():
			if not _place_of.has(u_var):
				_roaming[int(u_var)] = true
	elif _roamed == Engine.get_process_frames():
		return
	_roamed = Engine.get_process_frames()
	_anywhere.clear()
	for unit: int in _roaming.keys():
		var snap: Dictionary = nat.turret_get_snapshot(unit)
		var pname := str(snap.get("name", ""))
		if pname == "":
			continue  # (never drawn: it has no nozzle and no centre yet)
		if bool(snap.get("vehicle", false)):
			_anywhere.append(unit)
			continue
		var place: Vector2 = snap.get("at", Vector2.INF)
		if absf(place.x) > 1e9:  # not drawn yet: where the world has it
			var rec = world.entities.get(unit) if world != null else null
			if rec == null:
				_anywhere.append(unit)
				continue
			place = rec.pos
		_roaming.erase(unit)
		_place_of[unit] = place
		var cell := Vector2i((place / PLACE_CELL).floor())
		for cells: Dictionary in ([_places, _flame_places] if str((TURRETS.get(pname, {}) as Dictionary).get("kind", "")) == "flame" else [_places]):
			if not cells.has(cell):
				cells[cell] = {}
			cells[cell][unit] = true


## Whether `unit`'s shots are lit here (a turret's or vehicle's own flash light), so weapon_fx.gd
## doesn't light them twice.
func lights_shots(unit: int) -> bool:
	var st: TurretState = state_of(unit)
	return st != null and not st.cfg.is_empty()


## Where flamethrower `unit` (a turret, a vehicle) shoots: its last `ts` target (a turret's
## shooting_target, a vehicle gunner's aim) while current, else null (weapon_fx.gd lands its stream there).
func flame_target(unit: int) -> Variant:
	var st: TurretState = state_of(unit)
	if st == null or _clock - st.target_seen >= 1.5:
		return null
	return st.target


## A stream from turret `unit` was seen: it fires now (its flame, light and sound go on).
func flame_fired(unit: int) -> void:
	var st: TurretState = state_of(unit)
	if st != null and not st.cfg.is_empty():
		_flame_on(st, _gun_cfg(st))


func _launcher_point(st: TurretState) -> Vector3:
	if bool(st.cfg.get("torso", false)):
		return st.muzzle
	var count := int(st.cfg.get("launchers", 1))
	if count <= 1:
		return st.muzzle
	# Factorio's six offsets: left, right, a row lower each time.
	var side := 1.0 if st.launcher % 2 == 0 else -1.0
	var row := (st.launcher / 2) % (count / 2)
	var across := st.forward.cross(Vector3.UP).normalized()
	return st.muzzle + across * side * (0.55 - 0.07 * row) + Vector3(0.0, -0.12 * row, 0.0)


func _smoke(sprites: Node, at: Vector3, n: int, size: float) -> void:
	for i in n:
		var puff = sprites.call("emit", "dust", at + Vector3(randf_range(-0.2, 0.2), randf_range(0.0, 0.2), randf_range(-0.2, 0.2)),
			size * randf_range(0.8, 1.2), randf_range(0.5, 0.8), Color(0.75, 0.72, 0.68, 0.7))
		if puff != null:
			puff.vel = Vector3(randf_range(-0.4, 0.4), randf_range(0.3, 0.8), randf_range(-0.4, 0.4))
			puff.size1 = size * 2.0
			puff.drag = 1.5


func _new_pooled_omni(default_range: float) -> OmniLight3D:
	var l := OmniLight3D.new()
	l.omni_range = default_range
	l.shadow_enabled = false
	l.visible = false
	CombatLights.configure_light(l)
	add_child(l)
	return l


func _acquire_flash_light() -> OmniLight3D:
	if not _flash_free.is_empty():
		return _flash_free.pop_back()
	if _flash_pool.size() < LIGHT_POOL_MAX:
		var l := _new_pooled_omni(FLASH_RANGE)
		_flash_pool.append(l)
		return l
	return null


func _release_flash_light(st: TurretState) -> void:
	if st.light == null:
		return
	var l := st.light
	st.light = null
	if is_instance_valid(l):
		l.visible = false
		l.shadow_enabled = false
		if not _flash_free.has(l):
			_flash_free.append(l)


func _acquire_flame_light() -> OmniLight3D:
	if not _flame_free.is_empty():
		return _flame_free.pop_back()
	if _flame_pool.size() < LIGHT_POOL_MAX:
		var l := _new_pooled_omni(FLAME_LANDING_RANGE)
		l.light_color = Color(1.0, 0.48, 0.1)
		_flame_pool.append(l)
		return l
	return null


func _release_flame_light(st: TurretState) -> void:
	if st.flame_light == null:
		return
	var l := st.flame_light
	st.flame_light = null
	if is_instance_valid(l):
		l.visible = false
		l.shadow_enabled = false
		if not _flame_free.has(l):
			_flame_free.append(l)


func _assign_pooled_lights(eye: Vector3) -> void:
	_pool_cands.clear()
	for u_var in _fx_units:
		var st: TurretState = _states.get(int(u_var))
		if st == null:
			continue
		var wants_flash := st.light_energy > 0.01
		var wants_flame := st.flame_active
		if not wants_flash and not wants_flame:
			if st.light != null:
				_release_flash_light(st)
			if st.flame_light != null:
				_release_flame_light(st)
			continue
		var d2 := st.muzzle.distance_squared_to(eye)
		_pool_cands.append([d2, st])
	if _pool_cands.size() > LIGHT_POOL_MAX:
		_pool_cands.sort_custom(_pool_cmp)
	var keep_n := mini(_pool_cands.size(), LIGHT_POOL_MAX)
	for i in range(keep_n, _pool_cands.size()):
		var dropped: TurretState = _pool_cands[i][1]
		if dropped.light != null:
			_release_flash_light(dropped)
		if dropped.flame_light != null:
			_release_flame_light(dropped)
	for i in keep_n:
		var st: TurretState = _pool_cands[i][1]
		if st.light_energy > 0.01:
			if st.light == null:
				st.light = _acquire_flash_light()
			if st.light != null:
				st.light.light_color = st.light_color
				st.light.omni_range = st.light_range
				st.light.global_position = st.muzzle + st.forward * MUZZLE_LIGHT_OFFSET + Vector3(0.0, _muzzle_ground(st), 0.0)
				st.light.light_energy = st.light_energy
				st.light.visible = true
		elif st.light != null:
			_release_flash_light(st)
		if st.flame_active:
			if st.flame_light == null:
				st.flame_light = _acquire_flame_light()
			if st.flame_light != null:
				st.flame_light.light_color = Color(1.0, 0.48, 0.1)
				st.flame_light.omni_range = st.flame_range
				st.flame_light.global_position = st.flame_pos
				st.flame_light.light_energy = st.flame_energy
				st.flame_light.visible = true
		elif st.flame_light != null:
			_release_flame_light(st)


func _flash(st: TurretState, color: Color, energy: float) -> void:
	st.light_color = color
	st.light_range = FLASH_RANGE if CombatLights.old else FLASH_RANGE_NEW
	_fx_units[st.unit] = true
	if not FxSettings.effects_enabled:
		return  # no flash drawn: no light of it
	if CombatLights.old:
		st.light_energy = maxf(st.light_energy, energy * FLASH_GAIN)
	else:
		st.light_energy = maxf(st.light_energy, energy * FLASH_GAIN_NEW * CombatLights.strength)
	if light_pool:
		if st.light == null:
			st.light = _acquire_flash_light()
		if st.light != null:
			st.light.omni_range = st.light_range
			st.light.light_color = color
		return
	if st.light == null:
		st.light = OmniLight3D.new()
		st.light.omni_range = FLASH_RANGE
		st.light.shadow_enabled = false
		CombatLights.configure_light(st.light)
		add_child(st.light)
	st.light.light_color = color
	st.light.omni_range = st.light_range


func _sound(st: TurretState, key: String) -> void:
	_sound_path(st, str(st.cfg.get(key, "")))


func _sound_path(st: TurretState, prefix: String) -> void:
	if prefix == "" or fx == null:
		return
	var sfx: Node = fx.get("sfx")
	if sfx == null:
		return
	sfx.call("play_at", SoundBank.pick(prefix), st.muzzle, 0.6, 0.05, 1.0, "Weapons")


func _beam_start(st: TurretState, kind: String) -> void:
	var spec: Array = BEAMS[kind]
	st.beam_kind = kind
	st.beam_left = float(spec[9])
	st.beam_age = 0.0
	_fx_units[st.unit] = true
	if kind == "railgun":
		st.target = st.muzzle + (st.target - st.muzzle).normalized() * railgun_length if st.target.distance_to(st.muzzle) > 0.1 \
			else st.muzzle + st.forward * railgun_length
		st.target_seen = _clock


## Beams, flame streams and lights, every frame.
func _update_effects(st: TurretState, delta: float) -> void:
	if st.light_energy > 0.0 or st.light != null:
		st.light_energy = maxf(0.0, st.light_energy - delta * (14.0 if CombatLights.old else FLASH_FADE_NEW))
		var on := st.light_energy > 0.01
		if st.light != null:
			st.light.visible = on
			if on:
				st.light.global_position = st.muzzle + st.forward * MUZZLE_LIGHT_OFFSET + Vector3(0.0, _muzzle_ground(st), 0.0)
				st.light.light_energy = st.light_energy
				st.light.light_color = st.light_color
				st.light.omni_range = st.light_range
			else:
				st.light.shadow_enabled = false
				if light_pool:
					_release_flash_light(st)
	if st.beam_left > 0.0:
		st.beam_left -= delta
		st.beam_age += delta
		_draw_beam(st)
	elif st.beam != null and st.beam.visible:
		st.beam.visible = false
	if st.flame_left > 0.0:
		st.flame_left -= delta
		_flame(st, delta)
		if st.flame_left <= 0.0 and FlameSound.old:
			_sound_path(st, str(_gun_cfg(st).get("end", "")))
	else:
		st.flame_active = false
		if st.flame_light != null and st.flame_light.visible:
			st.flame_light.visible = false
			st.flame_light.shadow_enabled = false
		if light_pool and st.flame_light != null:
			_release_flame_light(st)


func _draw_beam(st: TurretState) -> void:
	var cam := get_viewport().get_camera_3d()
	var mat := _beam_material(st.beam_kind)
	if cam == null or mat == null:
		return
	if st.beam == null:
		st.beam = MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2.ONE
		st.beam.mesh = quad
		st.beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(st.beam)
	var spec: Array = BEAMS[st.beam_kind]
	st.beam.material_override = mat
	var ends := beam_ends(st)
	var from: Vector3 = ends[0]
	var to: Vector3 = ends[1]
	var along := to - from
	var length := along.length()
	if length < 0.05:
		st.beam.visible = false
		return
	var x := along / length
	var view := (cam.global_position - (from + to) * 0.5).normalized()
	var y := x.cross(view).normalized()
	if y.length_squared() < 0.001:
		y = Vector3.UP
	var width := float(spec[6])
	var basis := Basis(x * length, y * width, x.cross(y).normalized())
	st.beam.global_transform = Transform3D(basis, (from + to) * 0.5)
	st.beam.visible = true
	st.beam.set_instance_shader_parameter("frame", fmod(st.beam_age * float(spec[4]), float(spec[3])))
	st.beam.set_instance_shader_parameter("tiles", length / float(spec[5]))
	var fade := clampf(st.beam_left / 0.08, 0.0, 1.0)
	st.beam.set_instance_shader_parameter("strength", 1.4 * fade)
	_flash(st, spec[8], 1.2 * fade)


## Where a beam runs, [from, to]: the muzzle to the target, each over the hills under it.
func beam_ends(st: TurretState) -> Array:
	return [st.muzzle + Vector3(0.0, _muzzle_ground(st), 0.0), st.target + Vector3(0.0, _ground_under(st, st.target), 0.0)]


## The hills' height under the muzzle (see HILL_REREAD).
func _muzzle_ground(st: TurretState) -> float:
	var p := Vector2(st.muzzle.x, st.muzzle.z)
	var v := GroundHeight.version_at(p.x, p.y)  # (only where the heights changed; --ground-version=field: every field)
	if st.ground_v != v or p.distance_squared_to(st.ground_at) > HILL_REREAD * HILL_REREAD:
		st.ground_v = v
		st.ground_at = p
		st.ground = GroundHeight.at(p.x, p.y)
	return st.ground


## The hills' height under the target or where the flame lands, `at` (see HILL_REREAD).
func _ground_under(st: TurretState, at: Vector3) -> float:
	var p := Vector2(at.x, at.z)
	var v := GroundHeight.version_at(p.x, p.y)
	if st.target_v != v or p.distance_squared_to(st.target_at) > HILL_REREAD * HILL_REREAD:
		st.target_v = v
		st.target_at = p
		st.target_ground = GroundHeight.at(p.x, p.y)
	return st.target_ground


func _beam_material(kind: String) -> ShaderMaterial:
	if _beam_materials.has(kind):
		return _beam_materials[kind]
	var spec: Array = BEAMS[kind]
	var tex := _load_texture(str(spec[0]))
	var mat: ShaderMaterial = null
	if tex != null:
		mat = ShaderMaterial.new()
		mat.shader = BeamShader
		mat.render_priority = 2
		var frame: Vector2 = spec[1]
		var cols := float(spec[2])
		var rows := ceilf(float(spec[3]) / cols)
		mat.set_shader_parameter("atlas", tex)
		mat.set_shader_parameter("grid", Vector2(cols, rows))
		mat.set_shader_parameter("vertical", bool(spec[7]))
		mat.set_shader_parameter("cell", frame / Vector2(tex.get_width(), tex.get_height()))
	_beam_materials[kind] = mat
	return mat


## The burning stream: a fire particle every 2 ticks arcing from the nozzle to the target
## (flamethrower-fire-stream: 0.25 tiles a tick out, 0.003 down; the tank's 0.45 and 0.0015).
func _flame(st: TurretState, delta: float) -> void:
	var gcfg := _gun_cfg(st)
	var looped = fx.get("flame_sound") if fx != null and not FlameSound.old else null
	if looped != null:
		# flame_sound.gd: Factorio's begin, middle looped and end, from the nozzle, capped.
		looped.call("firing", st.unit, st.muzzle, "tank" if st.vehicle else "turret")
	else:
		st.flame_sound -= delta
		if st.flame_sound <= 0.0:
			st.flame_sound = 0.9
			_sound_path(st, str(gcfg.get("sound", "")))
	_flash(st, Color(1.0, 0.5, 0.0), (FLAME_ENERGY if CombatLights.old else FLAME_ENERGY_NEW) * _flicker(st, 0.0))
	_light_landing(st)
	var sprites: Node = fx.get("sprites") if fx != null else null
	if not FxSettings.effects_enabled or sprites == null:
		return
	st.flame_emit -= delta
	if st.flame_emit > 0.0:
		return
	st.flame_emit = 2.0 / 60.0
	# The fire at the nozzle (muzzle_animation), then the stream unless the game's comes in `pj`.
	var nozzle = sprites.call("emit", "flame-muzzle", st.muzzle, 0.25, 0.1)
	if nozzle != null:
		nozzle.spin = atan2(st.forward.x, 1.0) * 0.2
	if game_beams:
		return
	var target := st.target + Vector3(randf_range(-0.3, 0.3), -0.4, randf_range(-0.3, 0.3))
	var flat := Vector3(target.x - st.muzzle.x, 0.0, target.z - st.muzzle.z)
	var speed := float(gcfg.get("stream", 15.0))
	var g := float(gcfg.get("gravity", 10.8))
	var t := clampf(flat.length() / speed, 0.08, 2.5)
	if not flame_streams_old:
		# The higher arc weapon_fx.gd draws the game's streams in (FLAME_ARC_LIFT, FLAME_ARC_MIN).
		var top := maxf(g * t * t / 8.0 * 1.35, flat.length() * 0.12)
		g = 8.0 * top / (t * t)
	# Factorio's particle starts at 0.2 of its 124 px (at 0.666) and grows on the way.
	var card = sprites.call("emit", "flame-stream", st.muzzle, 0.55, t)
	if card != null:
		card.vel = flat / t + Vector3(0.0, (target.y - st.muzzle.y + 0.5 * g * t * t) / t, 0.0)
		card.rise = -g
		card.size1 = 2.2
		card.spin = randf() * TAU


## A fire's unsteady brightness, about 0.65 to 1.05, each turret and light (`phase`) out of step.
func _flicker(st: TurretState, phase: float) -> float:
	var t := _clock + phase + float(st.unit % 97) * 0.37
	return 0.85 + 0.12 * sin(t * 23.0) + 0.08 * sin(t * 41.0)


## The light on the ground where the burning stream comes down.
func _light_landing(st: TurretState) -> void:
	_fx_units[st.unit] = true
	var at := st.target if _clock - st.target_seen < 1.5 else st.muzzle + st.forward * 10.0
	if CombatLights.old:
		st.flame_range = FLAME_LANDING_RANGE
		st.flame_pos = Vector3(at.x, FLAME_LANDING_HEIGHT + _ground_under(st, at), at.z)
		st.flame_energy = FLAME_LANDING_ENERGY * _flicker(st, 1.7)
		st.flame_active = true
	else:
		st.flame_range = FLAME_LANDING_RANGE_NEW
		st.flame_pos = Vector3(at.x, FLAME_LANDING_HEIGHT_NEW + _ground_under(st, at), at.z)
		st.flame_energy = FLAME_LANDING_ENERGY_NEW * CombatLights.strength * _flicker(st, 1.7)
		st.flame_active = CombatLights.strength > 0.0
	if not FxSettings.effects_enabled:
		st.flame_active = false
	if light_pool:
		if st.flame_active and st.flame_light == null:
			st.flame_light = _acquire_flame_light()
		if st.flame_light != null:
			if st.flame_active:
				st.flame_light.light_color = Color(1.0, 0.48, 0.1)
				st.flame_light.omni_range = st.flame_range
				st.flame_light.global_position = st.flame_pos
				st.flame_light.light_energy = st.flame_energy
				st.flame_light.visible = true
			else:
				_release_flame_light(st)
		return
	if st.flame_light == null:
		st.flame_light = OmniLight3D.new()
		st.flame_light.omni_range = FLAME_LANDING_RANGE
		st.flame_light.light_color = Color(1.0, 0.48, 0.1)
		st.flame_light.shadow_enabled = false
		CombatLights.configure_light(st.flame_light)
		add_child(st.flame_light)
	st.flame_light.omni_range = st.flame_range
	st.flame_light.global_position = st.flame_pos
	st.flame_light.light_energy = st.flame_energy
	st.flame_light.visible = st.flame_active
	if not st.flame_light.visible:
		st.flame_light.shadow_enabled = false


## Where shots leave the head, in model space: the middle of its foremost faces (the barrels'
## ends); the tesla's from the top of its coil; the laser's from its emitter, the foremost faces of
## the head's upper half (`--laser-origin=old`: of the whole head, as before).
func _muzzle_point(part: ModelLibrary.AnimPart, st: TurretState) -> Vector3:
	if part.bake.has("action_anchor"):
		return part.bake["action_anchor"]
	var key := part.source + ":" + part.model + ":" + part.kind
	if _muzzles.has(key):
		return _muzzles[key]
	var aabb := part.mesh.get_aabb() if part.mesh != null else AABB()
	var point := aabb.get_center()
	var kind := str(st.cfg.get("kind", ""))
	if kind == "tesla":
		point = Vector3(aabb.get_center().x, aabb.end.y - 0.1, aabb.get_center().z)
	elif part.mesh != null:
		var faces := _faces(part.mesh)
		var ahead := head_front(part)
		if kind == "laser" and not laser_origin_old:
			point = emitter_point(faces, aabb, ahead)
		elif not faces.is_empty():
			var front := -INF
			for v in faces:
				front = maxf(front, v.dot(ahead))
			var sum := Vector3.ZERO
			var n := 0
			for v in faces:
				if v.dot(ahead) >= front - 0.03:
					sum += v
					n += 1
			if n > 0:
				point = sum / n
	_muzzles[key] = point
	return point


## A laser head's emitter in model space: the middle of the foremost faces of its upper half (the
## lens at the top front), else the top front of its bounds.
static func emitter_point(faces: PackedVector3Array, aabb: AABB, ahead: Vector3) -> Vector3:
	var mid_y := aabb.position.y + aabb.size.y * 0.5
	var front := -INF
	for v in faces:
		if v.y >= mid_y:
			front = maxf(front, v.dot(ahead))
	var sum := Vector3.ZERO
	var n := 0
	if front > -INF:
		for v in faces:
			if v.y >= mid_y and v.dot(ahead) >= front - 0.03:
				sum += v
				n += 1
	if n > 0:
		return sum / n
	var c := aabb.get_center()
	var reach := absf(aabb.size.dot(ahead.abs())) * 0.5
	return Vector3(c.x, aabb.end.y - aabb.size.y * 0.15, c.z) + ahead * reach


## The chunk turret whose centre is nearest `at` (tiles, ground plane) within `radius`, or 0: where
## the game's laser and tesla beams (`pj`) start, so weapon_fx.gd draws them from its emitter.
func turret_near(at: Vector2, radius: float) -> int:
	var best := 0
	var best_d := radius * radius
	var nat := _ensure_native()
	for unit: int in _placed_near(_places, at, radius + 1.0):
		_looked_at += 1
		var snap: Dictionary = nat.turret_get_snapshot(unit)
		if bool(snap.get("vehicle", false)):
			continue
		var place: Vector2 = snap.get("at", Vector2.INF)
		var d := place.distance_squared_to(at)
		if d <= best_d:
			best_d = d
			best = unit
	return best


## A turret's or armed vehicle's muzzle now (world, over flat ground), or null when it is not known.
func muzzle_of(unit: int) -> Variant:
	var st: TurretState = state_of(unit)
	if st == null or st.muzzle == Vector3.ZERO:
		return null
	return st.muzzle


## Mesh.get_faces() from the mesh's CPU arrays (ModelLods.arrays_of): get_faces reads them from the
## RenderingServer, a wait for the render thread when it runs on its own.
static func _faces(mesh: Mesh) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in mesh.get_surface_count():
		var arrays := ModelLibrary.ModelLods.arrays_of(mesh, i)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var index = arrays[Mesh.ARRAY_INDEX]
		if index is PackedInt32Array and not (index as PackedInt32Array).is_empty():
			for k in (index as PackedInt32Array):
				out.append(verts[k])
		else:
			out.append_array(verts)
	return out


static func _load_texture(file: String) -> Texture2D:
	var dir := SoundBank.data_dir()
	if dir == "":
		return null
	var path := dir.path_join(file)
	if not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null:
		return null
	return ImageTexture.create_from_image(image)


func _free_nodes(st: TurretState) -> void:
	if light_pool:
		_release_flash_light(st)
		_release_flame_light(st)
	else:
		if st.light != null:
			st.light.shadow_enabled = false
			st.light.queue_free()
		if st.flame_light != null:
			st.flame_light.shadow_enabled = false
			st.flame_light.queue_free()
	if st.beam != null:
		st.beam.queue_free()


## Forgets a turret that is gone (anim.gd's cleanup of its own states, and _process).
func forget(unit: int) -> void:
	_fx_units.erase(unit)
	if _nat != null:
		if _nat.turret_has(unit):
			_forgotten += 1
		_nat.turret_forget(unit)
	if _roaming.erase(unit):
		_roamed = -1
	if _place_of.has(unit):
		var cell := Vector2i(((_place_of[unit] as Vector2) / PLACE_CELL).floor())
		_place_of.erase(unit)
		for cells: Dictionary in [_places, _flame_places]:
			if cells.has(cell):
				cells[cell].erase(unit)
	var st: TurretState = _states.get(unit)
	if st != null:
		_free_nodes(st)
		_states.erase(unit)
