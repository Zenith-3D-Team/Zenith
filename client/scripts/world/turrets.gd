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
## `--flame-streams=old`: the stream drawn here (no `pj` from the mod) arcs as low as before.
static var flame_streams_old := Switches.has("--flame-streams=old")
## `--turret-ammo-guard=off`: queue ammo-delta shots even when a folded turret has no target.
static var ammo_fire_guard := not (Switches.has("--turret-ammo-guard=off"))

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
	var unit := 0
	var name := ""
	var cfg: Dictionary = {}
	var vehicle := false
	var yaw := 0.0  # turns, as Factorio's orientation (absolute; a vehicle's relative to its body)
	var goal := 0.0
	var seen := false
	var gun := 1
	var fold := 0.0  # 0 folded, 1 prepared
	var target := Vector3.ZERO
	var target_seen := -1000.0
	var shots: Array[float] = []  # clock times of shots still to draw
	var next_shot := 0.0  # the weapon's cooldown
	var since_shot := 100.0
	var launcher := 0
	var muzzle := Vector3.ZERO  # world position, updated with the head
	var at := Vector2.INF  # a chunk turret's centre on the ground plane (its model's origin), once drawn
	var forward := Vector3.FORWARD
	var beam_kind := ""
	var beam_left := 0.0
	var flame_left := 0.0
	var flame_emit := 0.0
	var flame_sound := 0.0
	var light: OmniLight3D
	var light_energy := 0.0
	var flame_light: OmniLight3D  # over where the stream lands
	var beam: MeshInstance3D
	var beam_age := 0.0
	var ground := 0.0  # the hills' height under the muzzle, read at ground_at in GroundHeight.version() ground_v
	var ground_at := Vector2.INF
	var ground_v := -1
	var target_ground := 0.0  # and under the target (or where a flame lands)
	var target_at := Vector2.INF
	var target_v := -1
	var fired := 0  # shots drawn (for the UI test)
	var heard := 0.0  # _clock at its last `ts`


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
var _clock := 0.0
var _muzzles := {}  # model -> muzzle point in model space
var _beam_materials := {}  # kind -> ShaderMaterial (null when the sheet is missing)
## True once a `pj` message has come: the game's beam and stream entities are drawn from it.
var game_beams := false
## How far the railgun's beam runs (the Model packs window's preview keeps it in its picture).
var railgun_length := RAILGUN_LENGTH
## Laser beams from the emitter at the top front of the head; `--laser-origin=old`: from the middle
## of the head's foremost faces, and the game's beams (`pj`) from the turret's centre (weapon_fx.gd).
static var laser_origin_old := Switches.has("--laser-origin=old")


## A new game, or (`keep_beams`) another surface of the same one, whose bridge still sends `pj`.
func reset(keep_beams := false) -> void:
	for st: TurretState in _states.values():
		_free_nodes(st)
	_states.clear()
	CombatLights.clear_shadow_source(get_instance_id())
	if not keep_beams:
		game_beams = false


func _exit_tree() -> void:
	CombatLights.clear_shadow_source(get_instance_id())


func count() -> int:
	return _states.size()


func state_of(unit: int) -> TurretState:
	return _states.get(unit)


## {t: "ts", l: [[unit, orientation (1/1000 turn), shots, gun, target x?, target y?], ...]}
func handle_states(msg: Dictionary) -> void:
	var list = msg.get("l")
	if not (list is Array):
		return
	for rec in list:
		if not (rec is Array) or rec.size() < 4:
			continue
		var st := _state(int(rec[0]))
		st.heard = _clock
		st.goal = int(rec[1]) / 1000.0
		if not st.seen:
			st.yaw = st.goal
			st.seen = true
		st.gun = maxi(1, int(rec[3]))
		var has_target: bool = rec.size() >= 6
		if has_target:
			st.target = Vector3(int(rec[4]) / 256.0, 0.45, int(rec[5]) / 256.0)
			st.target_seen = _clock
		var raw_shots := int(rec[2])
		if ammo_fire_guard and raw_shots > 0 and not has_target:
			var target_recent := _clock - st.target_seen <= TARGET_HOLD + FOLD_DELAY
			var is_vehicle := st.vehicle or int(rec[3]) > 0
			# Artillery never names a target (no shooting_target in 2.1.x) and doesn't fold: the
			# mod only counts its shots with its shell in flight (turrets.lua projectile_near).
			var never_targets := str(st.cfg.get("kind", "")) == "artillery"
			if not target_recent and not never_targets and (not is_vehicle or raw_shots > 4):
				raw_shots = 0
		var n := mini(raw_shots, MAX_QUEUED)
		for i in n:
			if st.shots.size() < MAX_QUEUED:
				st.shots.append(_clock + REPORT_SECONDS * i / maxf(1.0, n))


## Any {t: "pj"} (projectiles, streams and beams in flight): the game's beams and streams are
## drawn from those from now on.
func handle_projectiles(_msg: Dictionary) -> void:
	game_beams = true


## {t: "tf", u, x, y}: a turret's hit, where it landed (the target's centre).
func handle_fire(msg: Dictionary) -> void:
	var st: TurretState = _states.get(int(msg.get("u", 0)))
	if st == null:
		return
	st.target = Vector3(int(msg.get("x", 0)) / 256.0, 0.45, int(msg.get("y", 0)) / 256.0)
	st.target_seen = _clock


## A chunk turret's head: its transform in the model (anim.gd draws it at base * this), with the
## turret's state advanced by `delta`. `unit` 0 (no unit number) is drawn folded, facing north.
func head_transform(unit: int, part: ModelLibrary.AnimPart, base: Transform3D, delta: float) -> Transform3D:
	var st: TurretState = _states.get(unit) if unit > 0 else null
	if st == null:
		var cfg0: Dictionary = TURRETS.get(part.model, {})
		return _pose(part, 0.0, 1.0 if float(cfg0.get("prep", 1.0)) == 0.0 else 0.0, cfg0, 100.0)
	var base_turns := -base.basis.get_euler().y / TAU
	if st.cfg.is_empty():
		st.name = part.model
		st.cfg = TURRETS.get(part.model, TURRETS["gun-turret"])
		st.vehicle = bool(st.cfg.get("vehicle", false))
		if float(st.cfg["prep"]) == 0.0:
			st.fold = 1.0
		if bool(st.cfg.get("omni", false)) and _clock - st.target_seen >= TARGET_HOLD and st.shots.is_empty() and absf(wrapf(st.goal, -0.5, 0.5)) < 0.002:
			st.yaw = wrapf(base_turns, 0.0, 1.0)
	_advance(st, delta, base_turns)
	var relative := bool(st.cfg.get("relative", false))
	var local_yaw := -st.yaw * TAU if relative else -(st.yaw - base_turns) * TAU
	var xf := _pose(part, local_yaw, st.fold, st.cfg, st.since_shot)
	var world := base * xf
	st.at = Vector2(base.origin.x, base.origin.z)
	st.muzzle = world * _muzzle_point(part, st)
	st.forward = (world.basis * head_front(part)).normalized()
	_fire_due(st)
	return xf


func _process(delta: float) -> void:
	_clock += delta
	if movers != null:
		for st: TurretState in _states.values():
			if st.cfg.is_empty() and movers.call("node_of", st.unit) != null:
				var name: String = movers.call("proto_name_of", st.unit)
				if TURRETS.has(name) and bool(TURRETS[name].get("vehicle", false)):
					st.name = name
					st.cfg = TURRETS[name]
					st.vehicle = true
					st.fold = 1.0
			if st.vehicle:
				_vehicle(st, delta)
	var shadow_candidates: Array = []
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var eye := cam.global_position if cam != null else Vector3.ZERO
	for st: TurretState in _states.values():
		_update_effects(st, delta)
		if st.light != null and st.light.visible:
			shadow_candidates.append([st.light, CombatLights.light_score(st.light.global_position, eye, st.light.light_energy, st.light.omni_range)])
		elif st.light != null:
			st.light.shadow_enabled = false
		if st.flame_light != null and st.flame_light.visible:
			shadow_candidates.append([st.flame_light, CombatLights.light_score(st.flame_light.global_position, eye, st.flame_light.light_energy, st.flame_light.omni_range)])
		elif st.flame_light != null:
			st.flame_light.shadow_enabled = false
	CombatLights.submit_shadow_candidates(get_instance_id(), shadow_candidates)
	_forget_timer += delta
	if _forget_timer >= FORGET_INTERVAL and world != null:
		_forget_timer = 0.0
		for unit: int in _states.keys():
			var quiet := _clock - (_states[unit] as TurretState).heard > FORGET_AFTER
			if quiet and not world.entities.has(unit) and (movers == null or movers.call("node_of", unit) == null):
				forget(unit)


func _state(unit: int) -> TurretState:
	var st: TurretState = _states.get(unit)
	if st == null:
		st = TurretState.new()
		st.unit = unit
		_states[unit] = st
	return st


## Turning, raising and folding, the cooldown.
func _advance(st: TurretState, delta: float, base_turns := 0.0) -> void:
	var cfg := st.cfg
	var wants := _clock - st.target_seen < TARGET_HOLD or not st.shots.is_empty()
	var idle_omni := bool(cfg.get("omni", false)) and not wants and absf(wrapf(st.goal, -0.5, 0.5)) < 0.002
	if idle_omni and (st.fold <= 0.001 or float(cfg.get("prep", 0.0)) <= 0.0):
		# Idle 360-degree turret folded at Factorio's default North: keep head aligned with its base facing.
		st.yaw = wrapf(base_turns, 0.0, 1.0)
	else:
		var goal := wrapf(base_turns, 0.0, 1.0) if idle_omni else st.goal
		var rate := float(cfg["rot"]) * 60.0 * delta * CATCH_UP
		var diff := wrapf(goal - st.yaw, -0.5, 0.5)
		st.yaw = wrapf(st.yaw + clampf(diff, -rate, rate), 0.0, 1.0)
	st.since_shot += delta
	var prep := float(cfg["prep"])
	if prep <= 0.0:
		st.fold = 1.0
		return
	if wants:
		if st.fold <= 0.0:
			_sound(st, "up")
		st.fold = minf(1.0, st.fold + prep * 60.0 * delta)
	elif _clock - st.target_seen > TARGET_HOLD + FOLD_DELAY and st.fold > 0.0:
		if st.fold >= 1.0:
			_sound(st, "down")
		st.fold = maxf(0.0, st.fold - float(cfg["fold"]) * 60.0 * delta)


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
	var f := 1.0 - fold  # how folded
	f = f * f * (3.0 - 2.0 * f)
	var offset := Vector3(0.0, float(pose.get("drop", 0.0)) * size.y * f, float(pose.get("back", 0.0)) * size.z * f)
	var recoil: Array = cfg.get("recoil", [0.0, 0.1])
	if float(recoil[0]) > 0.0 and since_shot < float(recoil[1]):
		var k := 1.0 - since_shot / float(recoil[1])
		offset.z += float(recoil[0]) * k * k
	var aim := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, float(pose.get("pitch", 0.0)) * f)
	var squeeze := float(pose.get("squeeze", 1.0))
	if squeeze != 1.0:
		aim *= Basis.from_scale(Vector3(lerpf(1.0, squeeze, f), 1.0, 1.0))
	# A head modelled facing west is brought to north first; its drop and recoil are the aim's.
	var basis := aim * Basis(Vector3.UP, -PI / 2.0) if head_front(part) == Vector3.LEFT else aim
	var moved := Transform3D(basis, aim * offset)
	return part.pivot * moved * part.pivot.affine_inverse()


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
	if st.shots.is_empty():
		return
	if st.fold < 1.0:
		return
	var gcfg := _gun_cfg(st)
	var cooldown := float(gcfg.get("cooldown", st.cfg.get("cooldown", 6))) / 60.0
	while not st.shots.is_empty() and st.shots[0] <= _clock:
		var at: float = st.shots.pop_front()
		if at < _clock - 1.0:
			continue  # stale (a stall): drop it
		if _clock < st.next_shot - 0.5 / 60.0:
			st.shots.push_front(maxf(at, st.next_shot))
			break
		st.next_shot = _clock + cooldown
		_fire(st, gcfg)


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


## The flamethrower (a turret's, a tank's) whose stream lands at `at`: [its nozzle, its unit], or
## [] when none is near enough. Factorio puts a stream entity where it lands (seen in 2.1.24: a
## turret's, a step at a time from its minimum range out to the target, and the character's at its
## aim), so the nozzle is the one within `reach` whose head points the closest to `at`, a firing
## one before an idle one. The nozzle is the head's, turned as it aims (head_transform, _vehicle).
func flame_nozzle(at: Vector2, reach: float) -> Array:
	var best: TurretState = null
	var best_score := INF
	for st: TurretState in _states.values():
		if st.muzzle == Vector3.ZERO or str(_gun_cfg(st).get("kind", st.cfg.get("kind", ""))) != "flame":
			continue
		var to := at - Vector2(st.muzzle.x, st.muzzle.z)
		var d := to.length()
		if d > reach:
			continue
		var ahead := Vector2(st.forward.x, st.forward.z)
		var off := 0.0 if d < 0.5 or ahead.length() < 0.01 else absf(ahead.angle_to(to))
		var score := off + d * 0.002 + (0.0 if st.flame_left > 0.0 or st.since_shot < 1.0 else 1.0)
		if score < best_score:
			best_score = score
			best = st
	if best == null:
		return []
	return [best.muzzle, best.unit]


## Whether `unit`'s shots are lit here (a turret's or vehicle's own flash light), so weapon_fx.gd
## doesn't light them twice.
func lights_shots(unit: int) -> bool:
	var st: TurretState = _states.get(unit)
	return st != null and not st.cfg.is_empty()


## Where flamethrower `unit` (a turret, a vehicle) shoots: its last `ts` target (a turret's
## shooting_target, a vehicle gunner's aim) while current, else null (weapon_fx.gd lands its stream there).
func flame_target(unit: int) -> Variant:
	var st: TurretState = _states.get(unit)
	if st == null or _clock - st.target_seen >= 1.5:
		return null
	return st.target


## A stream from turret `unit` was seen: it fires now (its flame, light and sound go on).
func flame_fired(unit: int) -> void:
	var st: TurretState = _states.get(unit)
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


func _flash(st: TurretState, color: Color, energy: float) -> void:
	if st.light == null:
		st.light = OmniLight3D.new()
		st.light.omni_range = FLASH_RANGE
		st.light.shadow_enabled = false
		CombatLights.configure_light(st.light)
		add_child(st.light)
	st.light.light_color = color
	if CombatLights.old:
		st.light_energy = maxf(st.light_energy, energy * FLASH_GAIN)
	else:
		st.light.omni_range = FLASH_RANGE_NEW
		st.light_energy = maxf(st.light_energy, energy * FLASH_GAIN_NEW * CombatLights.strength)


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
	if kind == "railgun":
		st.target = st.muzzle + (st.target - st.muzzle).normalized() * railgun_length if st.target.distance_to(st.muzzle) > 0.1 \
			else st.muzzle + st.forward * railgun_length
		st.target_seen = _clock


## Beams, flame streams and lights, every frame.
func _update_effects(st: TurretState, delta: float) -> void:
	if st.light != null:
		st.light_energy = maxf(0.0, st.light_energy - delta * (14.0 if CombatLights.old else FLASH_FADE_NEW))
		var on := st.light_energy > 0.01
		st.light.visible = on
		if on:
			st.light.global_position = st.muzzle + st.forward * MUZZLE_LIGHT_OFFSET + Vector3(0.0, _muzzle_ground(st), 0.0)
			st.light.light_energy = st.light_energy
		else:
			st.light.shadow_enabled = false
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
	elif st.flame_light != null and st.flame_light.visible:
		st.flame_light.visible = false
		st.flame_light.shadow_enabled = false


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
	if st.flame_light == null:
		st.flame_light = OmniLight3D.new()
		st.flame_light.omni_range = FLAME_LANDING_RANGE
		st.flame_light.light_color = Color(1.0, 0.48, 0.1)
		st.flame_light.shadow_enabled = false
		CombatLights.configure_light(st.flame_light)
		add_child(st.flame_light)
	var at := st.target if _clock - st.target_seen < 1.5 else st.muzzle + st.forward * 10.0
	if CombatLights.old:
		st.flame_light.global_position = Vector3(at.x, FLAME_LANDING_HEIGHT + _ground_under(st, at), at.z)
		st.flame_light.light_energy = FLAME_LANDING_ENERGY * _flicker(st, 1.7)
		st.flame_light.visible = true
		return
	st.flame_light.omni_range = FLAME_LANDING_RANGE_NEW
	st.flame_light.global_position = Vector3(at.x, FLAME_LANDING_HEIGHT_NEW + _ground_under(st, at), at.z)
	st.flame_light.light_energy = FLAME_LANDING_ENERGY_NEW * CombatLights.strength * _flicker(st, 1.7)
	st.flame_light.visible = CombatLights.strength > 0.0
	if not st.flame_light.visible:
		st.flame_light.shadow_enabled = false


## Where shots leave the head, in model space: the middle of its foremost faces (the barrels'
## ends); the tesla's from the top of its coil; the laser's from its emitter, the foremost faces of
## the head's upper half (`--laser-origin=old`: of the whole head, as before).
func _muzzle_point(part: ModelLibrary.AnimPart, st: TurretState) -> Vector3:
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
	for st: TurretState in _states.values():
		if st.vehicle or st.at == Vector2.INF:
			continue
		var d := st.at.distance_squared_to(at)
		if d <= best_d:
			best_d = d
			best = st.unit
	return best


## A turret's or armed vehicle's muzzle now (world, over flat ground), or null when it is not known.
func muzzle_of(unit: int) -> Variant:
	var st: TurretState = _states.get(unit)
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
	var st: TurretState = _states.get(unit)
	if st != null:
		_free_nodes(st)
		_states.erase(unit)
